/*
 * Worker 配置大弹窗（模型配置 + SOUL.md / AGENTS.md）。
 *
 * 与插件对齐的两个配置面（ManagerDetailPane 的 ModelEditModal 与 SOUL/AGENTS 全屏 Modal）
 * 在 App 数据层合并为同一个窗口：Controller 只有 worker 的 model / soul 两个可写字段，
 * AGENTS.md 无独立字段（详情 GET 不回显）——该 tab 显式标注「当前 Controller 不提供」，
 * 不做假输入框。
 *
 * 外壳统一 DialogFrame：尺寸/形态由宿主管理弹窗提供（ComponentContent 内容根节点：
 * 手机 92% 宽、平板 720、2in1 960，高 80%），内容区独立滚动、标题吸顶、返回键可关（autoCancel 默认保留）。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import {
  WorkerUpdatePayload, updateWorker, fetchWorkerDetail, WorkerLlmDetail
} from '../../services/AtTeam';
import { fetchMfxWorkerSoul, applyMfxWorkerSoul } from '../../services/AtMillforge';
import {
  ModelUnionState, ModelSelectionOption, loadModelUnion, providerModelMismatch
} from '../../services/ModelUnion';
import {
  MaWorkerPayload, MaSurfaceCap, ModelAccessPair, maLockedAll, maPairAllowed,
  maSurfaceBadge, fetchModelAccess, parseWorkerAccess
} from '../../services/AtModelAccess';
import { DialogFrame } from '../DialogFrame';
import { showToast } from '../PromptUtil';
import { hostContext } from '../../services/HostContext';
import { ModelCandidateField, ModelCandidateGroup } from './ModelCandidateField';
import { WorkerCodingCliSection } from './WorkerCodingCliSection';
import { immersiveControl, immersivePanel } from '../../theme/Immersive';

// 配置面：0 = 模型 / 1 = SOUL.md / 2 = AGENTS.md
const TAB_MODEL: number = 0;
const TAB_SOUL: number = 1;
const TAB_AGENTS: number = 2;

@Component
export struct ManageWorkerConfigDialog {
  conn: AtConnection | null = null;
  workerName: string = '';
  model: string = '';
  provider: string = '';
  subagentModel: string = '';
  runtime: string = '';
  // L1（controller token）——CodingCLI 数据面仅 L1 可用（插件 l1 同判据）
  l1: boolean = false;
  onClose: () => void = (): void => {};
  onSaved: () => void = (): void => {};

  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State tab: number = TAB_MODEL;
  @State modelText: string = '';
  @State providerText: string = '';
  @State subagentSame: boolean = true;
  @State subagentText: string = '';
  // Worker 详情基线（列表投影可能缺 provider/subagent；detail GET 为准）
  @State baselineState: string = 'loading'; // loading | ready | error
  @State soulText: string = '';
  @State soulState: string = 'loading'; // loading | ready | error
  @State saving: boolean = false;
  // 模型候选（SGLang 在服 ∪ 在用 ∪ 网关 alias；按 Provider 分组）
  @State modelUnion: ModelUnionState = new ModelUnionState();
  @State candsLoading: boolean = true;
  // worker 级模型授权（#1513；null = 无授权信息/旧控制器 → 现状行为）
  @State accessView: MaWorkerPayload | null = null;
  private baseModel: string = '';
  private baseProvider: string = '';
  private baseSubagent: string = '';
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    this.themeListener = (snap: ThemeSnapshot): void => {
      void snap;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    this.modelText = this.model;
    this.baseModel = this.model;
    this.baseProvider = this.provider;
    this.baseSubagent = this.subagentModel;
    this.providerText = this.provider;
    this.subagentSame = this.subagentModel.length === 0;
    this.subagentText = this.subagentModel;
    void this.loadBaseline();
    void this.loadSoul();
    void this.loadCandidates();
    void this.loadAccess();
  }

  // worker 级模型授权（插件 ModelEditModal 打开即 fetchModelAccess 同位）。
  // 404（旧控制器）/ 其它错误 → access 保持 null =「无授权信息」
  //（行为与现状完全一致，不显示授权 UI；不炸弹窗）。
  private async loadAccess(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.workerName.length === 0) {
      return;
    }
    try {
      const r = await fetchModelAccess(c, this.workerName);
      this.accessView = parseWorkerAccess(r.access);
    } catch (e) {
      this.accessView = null;
    }
  }

  // fail-closed（插件 locked = lockedAll(access) && !l1 同判据）：
  // L1 管理员豁免——控制器对 SA/管理员返回 locked 占位（stub），不能据此把
  // 管理员挡在「未授予任何模型」后面
  private isLocked(): boolean {
    return maLockedAll(this.accessView) && !this.l1;
  }

  private mainCap(): MaSurfaceCap | null {
    const a: MaWorkerPayload | null = this.accessView;
    return a !== null ? a.main : null;
  }

  private spawnCap(): MaSurfaceCap | null {
    const a: MaWorkerPayload | null = this.accessView;
    return a !== null ? a.spawn : null;
  }

  // main surface 授予集（空 = 无授予集 → 候选/校验均按现状，兼容旧控制器）
  private mainPairs(): ModelAccessPair[] {
    const a: MaWorkerPayload | null = this.accessView;
    return a !== null ? a.mainPairs : [];
  }

  private spawnPairs(): ModelAccessPair[] {
    const a: MaWorkerPayload | null = this.accessView;
    return a !== null ? a.spawnPairs : [];
  }

  // 主模型组合是否在授予集（插件 mainPairOk 1:1：授予集空 = 无限制）
  private mainPairOk(): boolean {
    const pairs: ModelAccessPair[] = this.mainPairs();
    if (pairs.length === 0) {
      return true;
    }
    return maPairAllowed(pairs, this.providerText.trim(), this.modelText.trim());
  }

  // 子代理值是否在 spawn 授予集（插件 subagentPairOk 1:1：空值=跟随主模型，不判）
  private subagentPairOk(): boolean {
    const pairs: ModelAccessPair[] = this.spawnPairs();
    const eff: string = this.effectiveSubagent();
    if (pairs.length === 0 || eff.length === 0) {
      return true;
    }
    return pairs.some((p: ModelAccessPair): boolean => p.model === eff);
  }

  // 主模型 / Provider 失配（插件 providerModelMismatch 同位；仅提示不阻塞）
  private mainMismatch(): boolean {
    return providerModelMismatch(this.modelUnion.gatewayOptions,
      this.modelText, this.providerText);
  }

  // 授权徽标文案（五态；插件 accessBadge 同映射）
  private badgeText(cap: MaSurfaceCap | null): string {
    const b = maSurfaceBadge(cap);
    if (b.kind === 'editable') {
      return t($r('app.string.at_cli_badge_editable'));
    }
    if (b.kind === 'inherited') {
      return tf($r('app.string.at_cli_badge_inherited'), b.from.length > 0 ? b.from : '—');
    }
    if (b.kind === 'not_granted') {
      return t($r('app.string.at_cli_badge_not_granted'));
    }
    if (b.kind === 'byok') {
      return t($r('app.string.at_cli_badge_byok'));
    }
    return t($r('app.string.at_cli_badge_readonly'));
  }

  private badgeColor(cap: MaSurfaceCap | null): ResourceColor {
    const b = maSurfaceBadge(cap);
    if (b.kind === 'editable') {
      return $r('app.color.status_success');
    }
    if (b.kind === 'inherited') {
      return accentColor(this.isDark);
    }
    if (b.kind === 'not_granted') {
      return $r('app.color.status_error');
    }
    if (b.kind === 'byok') {
      return $r('app.color.status_warning');
    }
    return $r('app.color.text_tertiary');
  }

  @Builder
  surfaceBadge(cap: MaSurfaceCap | null) {
    if (cap !== null) {
      Text(this.badgeText(cap))
        .fontSize(UiTokens.fsChip)
        .fontColor(this.badgeColor(cap))
        .backgroundColor(this.isDark ? 'rgba(255,255,255,0.08)' : 'rgba(0,0,0,0.05)')
        .borderRadius(UiTokens.chipRadius)
        .padding({ left: 7, right: 7, top: 2, bottom: 2 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 130 })
    }
  }

  // 模型候选（插件 ModelEditModal 打开即 union.refetchSglang 同位）：失败由
  // loadModelUnion 内部降级（空候选仍可手动输入），不阻塞弹窗
  private async loadCandidates(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.candsLoading = false;
      return;
    }
    const used: string[] = [];
    if (this.model.length > 0) {
      used.push(this.model);
    }
    if (this.modelText.length > 0 && this.modelText.trim() !== this.model) {
      used.push(this.modelText.trim());
    }
    if (this.subagentModel.length > 0) {
      used.push(this.subagentModel);
    }
    try {
      const s: ModelUnionState = await loadModelUnion(c, used);
      this.modelUnion = s;
    } catch (e) {
      this.modelUnion = new ModelUnionState();
    } finally {
      this.candsLoading = false;
    }
  }

  // provider → models 分组。两种模式（插件 pickerProviders 同源）：
  // - main surface 有授予集 → 只列授予的 (provider, model) 对（#1513；
  //   provider 列表 = pairs 的 provider 去重，组内 = 该 provider 的 model 去重）
  // - 无授予集 → 目录模式：configured alias 按 binding.providerName 归属；
  //   无归属的候选归「在服+在用」组
  private candidateGroups(): ModelCandidateGroup[] {
    const pairs: ModelAccessPair[] = this.mainPairs();
    if (pairs.length > 0) {
      const out: ModelCandidateGroup[] = [];
      for (const p of pairs) {
        let hit: ModelCandidateGroup | null = null;
        for (const g of out) {
          if (g.provider === p.provider) {
            hit = g;
            break;
          }
        }
        if (hit === null) {
          const g: ModelCandidateGroup = new ModelCandidateGroup();
          g.provider = p.provider;
          g.label = p.provider;
          out.push(g);
          hit = g;
        }
        if (p.model.length > 0 && !hit.models.includes(p.model)) {
          hit.models.push(p.model);
        }
      }
      return out;
    }
    const opts: ModelSelectionOption[] = this.modelUnion.gatewayOptions;
    const byProvider: ModelCandidateGroup[] = [];
    for (const name of this.modelUnion.providerNames) {
      const g: ModelCandidateGroup = new ModelCandidateGroup();
      g.provider = name;
      g.label = name;
      byProvider.push(g);
    }
    const local: ModelCandidateGroup = new ModelCandidateGroup();
    local.provider = '';
    local.label = t($r('app.string.at_model_group_local'));
    for (const m of this.modelUnion.candidates) {
      let owner: string = '';
      for (const o of opts) {
        if (o.alias === m && o.binding !== null) {
          owner = o.binding.providerName;
          break;
        }
      }
      if (owner.length === 0) {
        local.models.push(m);
        continue;
      }
      let hit: ModelCandidateGroup | null = null;
      for (const g of byProvider) {
        if (g.provider === owner) {
          hit = g;
          break;
        }
      }
      if (hit === null) {
        const g: ModelCandidateGroup = new ModelCandidateGroup();
        g.provider = owner;
        g.label = owner;
        g.models.push(m);
        byProvider.push(g);
      } else {
        hit.models.push(m);
      }
    }
    const out: ModelCandidateGroup[] = [];
    for (const g of byProvider) {
      if (g.models.length > 0) {
        out.push(g);
      }
    }
    if (local.models.length > 0) {
      out.push(local);
    }
    return out;
  }

  // 子代理候选（插件 subagentModelOptions 同口径；App 无子代理 Provider 控件，
  // 等价于插件「未选 Provider」分支）：spawn 授予集非空 → 全部授予 model 去重
  //（单组）；空 → 与主模型同源的目录分组
  private subagentGroups(): ModelCandidateGroup[] {
    const pairs: ModelAccessPair[] = this.spawnPairs();
    if (pairs.length > 0) {
      const g: ModelCandidateGroup = new ModelCandidateGroup();
      g.provider = '';
      g.label = t($r('app.string.at_ma_granted_models'));
      for (const p of pairs) {
        if (p.model.length > 0 && !g.models.includes(p.model)) {
          g.models.push(p.model);
        }
      }
      return [g];
    }
    return this.candidateGroups();
  }

  // 点选回填（插件 ModelPicker onChange 同语义：目录模式按 alias 归属回填 Provider）。
  // App 的 provider 空串语义 =「不修改」（插件 = 跟随默认，可清空），故无归属候选
  // 只回填 model、不动已有 provider，避免产生无法落库的假 dirty。
  private pickMainModel(model: string, provider: string): void {
    this.modelText = model;
    if (provider.length > 0) {
      this.providerText = provider;
    }
  }

  private pickSubagentModel(model: string): void {
    this.subagentText = model;
  }

  // GET /workers/{name} 详情基线（列表投影丢 modelProvider/subagentModel）
  private async loadBaseline(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.baselineState = 'error';
      return;
    }
    try {
      const w: WorkerLlmDetail = await fetchWorkerDetail(c, this.workerName);
      this.baseModel = w.model;
      this.baseProvider = w.modelProvider;
      this.baseSubagent = w.subagentModel;
      if (this.modelText.trim().length === 0) {
        this.modelText = w.model;
      }
      this.providerText = w.modelProvider;
      this.subagentText = w.subagentModel;
      this.subagentSame = w.subagentModel.length === 0;
      this.baselineState = 'ready';
    } catch (e) {
      // 读失败 → 基线不可信：provider 保存时保持原值（空串永不下发）
      this.baselineState = 'error';
    }
  }

  // 子代理模型区仅 QwenPaw 运行时显示（插件 ModelEditModal showSubagent 同判据）
  private showSubagent(): boolean {
    return this.runtime.trim().toLowerCase() === 'qwenpaw';
  }

  private effectiveSubagent(): string {
    return this.subagentSame ? '' : this.subagentText.trim();
  }

  // dirty 门（插件保存钮 disabled：模型/provider/子代理全同 = 不发）
  private modelDirty(): boolean {
    if (this.baselineState === 'loading') {
      return false;
    }
    if (this.modelText.trim() !== this.baseModel.trim()) {
      return true;
    }
    if (this.providerText.trim() !== this.baseProvider.trim()) {
      return true;
    }
    return this.showSubagent() && this.effectiveSubagent() !== this.baseSubagent;
  }

  aboutToDisappear(): void {
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private async loadSoul(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.soulState = 'error';
      return;
    }
    try {
      this.soulText = await fetchMfxWorkerSoul(c, this.workerName);
      this.soulState = 'ready';
    } catch (e) {
      this.soulState = 'error';
    }
  }

  private async saveModel(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const m: string = this.modelText.trim();
    if (c === null || this.saving) {
      return;
    }
    if (m.length === 0) {
      this.toast(t($r('app.string.at_manage_model_empty')));
      return;
    }
    if (!this.modelDirty()) {
      return;
    }
    // 授权门（插件 okButtonProps disabled 同款）：locked / 组合不在授予集 → 不发
    if (this.isLocked() || !this.mainPairOk() || !this.subagentPairOk()) {
      return;
    }
    this.saving = true;
    try {
      const p: WorkerUpdatePayload = new WorkerUpdatePayload();
      p.model = m;
      // 基线可信才带 provider/subagent；空 provider 永不下发（防清空）
      if (this.baselineState === 'ready') {
        const pv: string = this.providerText.trim();
        if (pv.length > 0 && pv !== this.baseProvider) {
          p.provider = pv;
          p.hasProvider = true;
        }
        if (this.showSubagent()) {
          const sv: string = this.effectiveSubagent();
          if (sv !== this.baseSubagent) {
            p.subagentModel = sv;
            p.hasSubagent = true;
          }
        }
      }
      const r = await updateWorker(c, this.workerName, p);
      if (!r.ok) {
        this.toast(r.failText.length > 0 ? r.failText : t($r('app.string.at_manage_load_fail')));
        return;
      }
      this.toast(t($r('app.string.at_manage_model_saved')));
      this.onSaved();
      this.onClose();
    } catch (e) {
      this.toast(String(e));
    } finally {
      this.saving = false;
    }
  }

  private async saveSoul(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.saving) {
      return;
    }
    this.saving = true;
    try {
      const r = await applyMfxWorkerSoul(c, this.workerName, this.soulText);
      if (!r.ok) {
        this.toast(r.failText.length > 0 ? r.failText : t($r('app.string.at_manage_load_fail')));
        return;
      }
      this.toast(t($r('app.string.common_saved')));
      this.onSaved();
      this.onClose();
    } catch (e) {
      this.toast(String(e));
    } finally {
      this.saving = false;
    }
  }

  @Builder
  tabChip(idx: number, label: Resource) {
    Text(t(label))
      .fontSize(UiTokens.fsSecondary)
      .fontColor(this.tab === idx ? Color.White : $r('app.color.text_secondary'))
      .backgroundColor(this.tab === idx ? accentColor(this.isDark) : $r('app.color.card_bg'))
      .systemMaterial(immersiveControl())
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
      .margin({ right: 8 })
      .onClick((): void => {
        this.tab = idx;
      })
  }

  @Builder
  modelPane() {
    Column({ space: 10 }) {
      // 授权 fail-closed（插件 locked 红条同位）
      if (this.isLocked()) {
        Text(t($r('app.string.at_ma_locked_bar')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .backgroundColor(this.isDark ? 'rgba(207,19,34,0.15)' : 'rgba(255,242,240,0.9)')
          .borderRadius(8)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .width('100%')
      }
      // 模型目录暂不可用（插件 catalogUnavailable 灰条同位）
      if (this.accessView !== null && this.accessView.catalogUnavailable) {
        Text(t($r('app.string.at_ma_catalog_unavail')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(8)
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .width('100%')
      }
      // 主模型：可搜索候选下拉（Provider 分组 / 点选回填 / 清空 / 自由输入）
      Row({ space: 8 }) {
        Text(`${t($r('app.string.at_manage_model_label'))}${this.runtime.length > 0 ? ` · ${this.runtime}` : ''}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
        this.surfaceBadge(this.mainCap())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      ModelCandidateField({
        label: '',
        value: this.modelText,
        placeholder: t($r('app.string.at_manage_model_ph')),
        groups: this.candidateGroups(),
        isDark: this.isDark,
        loading: this.candsLoading,
        disabled: this.isLocked(),
        onInput: (v: string): void => {
          this.modelText = v;
        },
        onPick: (model: string, provider: string): void => {
          this.pickMainModel(model, provider);
        },
        onClear: (): void => {
          this.modelText = '';
        }
      })
      // 授予组合校验（插件 mainPairOk 提示同位；保存按钮同门）
      if (!this.mainPairOk()) {
        Text(t($r('app.string.at_cli_pair_not_allowed')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
      }
      // 模型 / Provider 失配（插件 providerModelMismatch 同位：仅提示，可保存）
      if (this.mainMismatch()) {
        Text(t($r('app.string.at_ma_provider_mismatch')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
      }
      // Provider（多 provider 部署下与 model 同时决定路由；空 = 不修改）
      Text(t($r('app.string.at_manage_provider')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      TextInput({ text: this.providerText, placeholder: t($r('app.string.at_manage_provider_ph')) })
        .width('100%')
        .height(46)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(UiTokens.cardRadius)
        .enabled(!this.isLocked())
        .onChange((v: string): void => {
          this.providerText = v;
        })
      if (this.baselineState === 'loading') {
        Text(t($r('app.string.at_manage_loading_baseline')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      } else if (this.baselineState === 'error') {
        Text(t($r('app.string.at_manage_provider_unread')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
      }
      // 子代理模型：仅 QwenPaw 运行时（插件 showSubagent 同判据）
      if (this.showSubagent()) {
        Column({ space: 8 }) {
          Row() {
            Column({ space: 2 }) {
              Row({ space: 6 }) {
                Text(t($r('app.string.at_manage_subagent')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor($r('app.color.text_secondary'))
                this.surfaceBadge(this.spawnCap())
              }
              Text(t($r('app.string.at_manage_subagent_same')))
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_tertiary'))
                .width('100%')
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.subagentSame })
              .selectedColor(accentColor(this.isDark))
              .enabled(!this.isLocked())
              .onChange((on: boolean): void => {
                this.subagentSame = on;
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          if (!this.subagentSame) {
            // 与主模型同源的候选列表（插件 subagent model Select 同数据面；
            // spawn 授予集非空 → 只列授予 model）
            ModelCandidateField({
              label: '',
              value: this.subagentText,
              placeholder: t($r('app.string.at_manage_subagent_ph')),
              groups: this.subagentGroups(),
              isDark: this.isDark,
              loading: this.candsLoading,
              disabled: this.isLocked(),
              onInput: (v: string): void => {
                this.subagentText = v;
              },
              onPick: (model: string, provider: string): void => {
                void provider;
                this.pickSubagentModel(model);
              },
              onClear: (): void => {
                this.subagentText = '';
              }
            })
            if (!this.subagentPairOk()) {
              Text(t($r('app.string.at_cli_pair_not_allowed')))
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.status_warning'))
                .width('100%')
            }
          }
        }
        .width('100%')
        .padding(12)
        .borderRadius(UiTokens.cardRadius)
        .backgroundColor($r('app.color.sheet_card_bg'))
        .systemMaterial(immersivePanel())
      }
      // CodingCLI 模型区块：仅 Worker + L1（插件 workerName && l1 同判据）
      if (this.workerName.length > 0 && this.l1) {
        WorkerCodingCliSection({
          conn: this.conn,
          workerName: this.workerName,
          mainModel: this.baseModel,
          access: this.accessView,
          locked: this.isLocked(),
          isDark: this.isDark
        })
      }
      Text(t($r('app.string.at_ma_provider_note')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  soulPane() {
    Column({ space: 8 }) {
      if (this.soulState === 'loading') {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 24, bottom: 24 })
      } else if (this.soulState === 'error') {
        Text(t($r('app.string.at_manage_soul_load_fail')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .padding({ top: 12 })
        Row() {
          Text(t($r('app.string.common_retry')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor(accentColor(this.isDark))
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .onClick((): void => {
              this.soulState = 'loading';
              void this.loadSoul();
            })
        }
        .width('100%')
      } else {
        TextArea({ text: this.soulText, placeholder: t($r('app.string.at_manage_soul_ph')) })
          .width('100%')
          .height(320)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_primary_strong'))
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(UiTokens.cardRadius)
          .onChange((v: string): void => {
            this.soulText = v;
          })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  agentsPane() {
    Column({ space: 8 }) {
      Text(t($r('app.string.at_manage_agents_unsupported')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      Text(t($r('app.string.at_manage_agents_ph')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 8 })
  }

  @Builder
  contentBuilder() {
    Column({ space: 12 }) {
      Row() {
        this.tabChip(TAB_MODEL, $r('app.string.at_manage_model_label'))
        this.tabChip(TAB_SOUL, $r('app.string.at_manage_soul_tab'))
        this.tabChip(TAB_AGENTS, $r('app.string.at_manage_agents_tab'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.tab === TAB_MODEL) {
        this.modelPane()
      } else if (this.tab === TAB_SOUL) {
        this.soulPane()
      } else {
        this.agentsPane()
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // 保存钮可用性（插件 okButtonProps disabled 同款：
  // !dirty || locked || !mainPairOk || !subagentPairOk）
  private modelSaveOk(): boolean {
    return !this.saving && this.modelDirty() && !this.isLocked() &&
      this.mainPairOk() && this.subagentPairOk();
  }

  @Builder
  actionsBuilder() {
    if (this.tab === TAB_MODEL) {
      Row() {
        Text(this.saving ? t($r('app.string.at_manage_saving')) : t($r('app.string.common_save')))
          .fontSize(UiTokens.fsBody)
          .fontColor(Color.White)
      }
      .width('100%')
      .height(46)
      .borderRadius(23)
      .backgroundColor(accentColor(this.isDark))
      .systemMaterial(immersiveControl())
      .opacity(this.modelSaveOk() ? 1 : 0.5)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => {
        if (this.modelSaveOk()) {
          void this.saveModel();
        }
      })
    } else if (this.tab === TAB_SOUL && this.soulState === 'ready') {
      Row() {
        Text(this.saving ? t($r('app.string.at_manage_saving')) : t($r('app.string.common_save')))
          .fontSize(UiTokens.fsBody)
          .fontColor(Color.White)
      }
      .width('100%')
      .height(46)
      .borderRadius(23)
      .backgroundColor(accentColor(this.isDark))
      .systemMaterial(immersiveControl())
      .opacity(this.saving ? 0.6 : 1)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => {
        if (!this.saving) {
          void this.saveSoul();
        }
      })
    }
  }

  build() {
    DialogFrame({
      title: `${t($r('app.string.at_manage_worker_config'))} · ${this.workerName}`,
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.contentBuilder()
      },
      actions: (): void => {
        this.actionsBuilder()
      }
    })
  }
}
