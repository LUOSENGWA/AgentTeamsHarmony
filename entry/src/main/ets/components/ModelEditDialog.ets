/*
 * ModelEditDialog —— Worker 模型配置弹窗（1:1 对齐插件 ModelEditModal）。
 *
 * 插件参照（frontend/src/manage/ModelEditModal.tsx + components/ModelPicker.tsx）：
 *   - 扁平弹窗无 tab：先 Provider 后 Model（provider-first；模型候选按所选
 *     Provider 过滤，provider 空 = 全量 = 跟随默认）；
 *   - qwenpaw runtime → 子代理模型区：「与主模型相同」Switch（ON = 同步主模型
 *     值 + 选择器禁用；保存发 "" = 显式清除覆盖，回到主模型）+ 子代理 Provider
 *     （只用于候选过滤/回填，不提交）+ Model Select；
 *   - Model Access（#1513）：打开即 fetchModelAccess（404/错误 → null = 无授权
 *     信息，行为不变不显授权 UI）→ main/spawn 五态徽标；maLockedAll && !l1 =
 *     fail-closed 整弹窗只读（L1 管理员豁免，插件 locked 同判据）；授予集空 =
 *     无限制；组合不在授予集 → 允许显示但保存禁用（插件 okButtonProps 同形）；
 *   - 保存 = updateWorker（PUT 合并）：model 键恒发（空 = 显式清除为「跟随
 *     集群默认」，插件 updateWorkerModel 同语义）；provider 仅基线可信（detail
 *     读取成功）且变更且非空才发（空 provider 永不下发，防清空现存路由）；
 *     subagentModel 仅变更才发。
 *
 * 承载形态：openCustomDialog(moduleDialogOptions + DialogFrame)，每次打开新
 * 实例（aboutToAppear = 初始化 + 拉取，无旧态残留）；宿主只持 gate/dialogId
 * （TeamWorkerDetail 模型卡入口，插件 WorkerDetailPane openModelModal 同位）。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { WorkerLlmDetail, fetchWorkerDetail, WorkerUpdatePayload, updateWorker } from '../services/AtTeam';
import {
  ModelUnionState, loadModelUnion, providerForModel, providerModelMismatch,
  validateModelValue, modelVerdictText
} from '../services/ModelUnion';
import {
  MaWorkerPayload, MaSurfaceCap, ModelAccessPair,
  maLockedAll, maPairAllowed, maSurfaceBadge, fetchModelAccess, parseWorkerAccess
} from '../services/AtModelAccess';
import { DialogFrame } from './DialogFrame';
import { isQwenpawRuntime } from './team/TeamHelpers';
import { showToast } from './PromptUtil';
import { hostContext } from '../services/HostContext';

@Component
export struct ModelEditDialog {
  workerName: string = '';
  // Worker 运行时（qwenpaw 才显子代理区；插件 runtime prop 同语义）
  runtime: string = '';
  // L1 账号（controller token）：fail-closed 的豁免位 + 授权 UI 隐藏位
  l1: boolean = false;
  // 标题栏 ✕ / 取消（宿主关弹窗）
  onClose: () => void = (): void => {};
  // 保存成功（宿主页面级静默重取）
  onChanged: () => void = (): void => {};

  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State loading: boolean = false;
  @State saving: boolean = false;
  // detail 基线读取成功 = provider/subagent 基线可信（false = 仅 model 可保存，
  // 插件 provDetail.failed 同路径：弹窗仍可编辑 model）
  @State detailReady: boolean = false;
  @State baselineModel: string = '';
  @State baselineProvider: string = '';
  @State baselineSubagent: string = '';
  // 草稿（打开即复位为基线，插件 open effect 同语义）
  @State provider: string = '';
  @State model: string = '';
  @State subagent: string = '';
  @State subagentSame: boolean = false;
  // 子代理 Provider：只用于候选过滤/回填，不改变提交字段
  @State subagentProvider: string = '';
  @State union: ModelUnionState | null = null;
  @State unionLoaded: boolean = false;
  // worker 级授权视图（null = 无授权信息 → 现状行为）
  @State access: MaWorkerPayload | null = null;

  private conn: AtConnection | null = null;
  private cancelled: boolean = false;
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx);
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    void this.load();
  }

  aboutToDisappear(): void {
    this.cancelled = true;
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // 打开即拉取：detail 基线 → 草稿复位 → union/access 独立降级（互不阻塞）
  private async load(): Promise<void> {
    this.loading = true;
    try {
      const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
      this.conn = await loadConnectionSafe(ctx);
      if (this.cancelled) {
        return;
      }
      const c: AtConnection | null = this.conn;
      if (c === null) {
        return;
      }
      const d: WorkerLlmDetail = await fetchWorkerDetail(c, this.workerName);
      if (this.cancelled) {
        return;
      }
      this.baselineModel = d.model;
      this.baselineProvider = d.modelProvider;
      this.baselineSubagent = d.subagentModel;
      // 插件初始化：无子代理覆盖 → 与主模型相同；有覆盖 → 关 + 预填
      this.provider = d.modelProvider;
      this.model = d.model;
      if (d.subagentModel.length === 0) {
        this.subagentSame = true;
        this.subagent = '';
      } else {
        this.subagentSame = false;
        this.subagent = d.subagentModel;
      }
      this.subagentProvider = '';
      this.detailReady = true;
      void this.loadUnion(c);
      void this.loadAccess(c);
    } catch (e) {
      // detail 读取失败 → 基线不可信（保存时 provider/subagent 不下发）
      this.detailReady = false;
    } finally {
      if (!this.cancelled) {
        this.loading = false;
      }
    }
  }

  // 模型候选（插件打开即 union.refetchSglang 同位）；失败内部降级空候选
  private async loadUnion(c: AtConnection): Promise<void> {
    const used: string[] = [];
    if (this.model.length > 0) {
      used.push(this.model);
    }
    if (this.subagent.length > 0) {
      used.push(this.subagent);
    }
    let s: ModelUnionState;
    try {
      s = await loadModelUnion(c, used);
    } catch (e) {
      s = new ModelUnionState();
    }
    if (!this.cancelled) {
      this.union = s;
      this.unionLoaded = true;
    }
  }

  // worker 级模型授权（插件 ModelEditModal 打开即 fetchModelAccess 同位）。
  // 404（旧控制器）/ 其它错误 → null =「无授权信息」（行为与现状一致，不炸弹窗）
  private async loadAccess(c: AtConnection): Promise<void> {
    try {
      const r = await fetchModelAccess(c, this.workerName);
      if (!this.cancelled) {
        this.access = parseWorkerAccess(r.access);
      }
    } catch (e) {
      if (!this.cancelled) {
        this.access = null;
      }
    }
  }

  // ---------- 派生判定（插件同函数 1:1） ----------

  private showSubagent(): boolean {
    return isQwenpawRuntime(this.runtime);
  }

  // fail-closed（插件 locked = lockedAll(access) && !l1 同判据）：L1 管理员
  // 豁免——控制器对 SA/管理员返回 locked 占位（stub），不能据此把管理员挡在
  // 「未授予任何模型」后面
  private isLocked(): boolean {
    const a: MaWorkerPayload | null = this.access;
    return a !== null && maLockedAll(a) && !this.l1;
  }

  // main surface 授予集（L1 不受人员授权表约束 → 一律空 = 无限制）
  private mainPairs(): ModelAccessPair[] {
    const a: MaWorkerPayload | null = this.access;
    if (this.l1 || a === null) {
      return [];
    }
    return a.mainPairs;
  }

  private spawnPairs(): ModelAccessPair[] {
    const a: MaWorkerPayload | null = this.access;
    if (this.l1 || a === null) {
      return [];
    }
    return a.spawnPairs;
  }

  // 主模型组合是否在授予集（插件 mainPairOk 1:1：授予集空 = 无限制）
  private mainPairOk(): boolean {
    const pairs: ModelAccessPair[] = this.mainPairs();
    if (pairs.length === 0) {
      return true;
    }
    return maPairAllowed(pairs, this.provider.trim(), this.model.trim());
  }

  // 子代理有效值：与主模型相同 = ''（显式清除覆盖）
  private subagentEffective(): string {
    return this.subagentSame ? '' : this.subagent.trim();
  }

  // 子代理值是否在 spawn 授予集（插件 subagentPairOk 1:1：空值 = 跟随主模型，不判）
  private subagentPairOk(): boolean {
    const pairs: ModelAccessPair[] = this.spawnPairs();
    const eff: string = this.subagentEffective();
    if (pairs.length === 0 || eff.length === 0) {
      return true;
    }
    return pairs.some((p: ModelAccessPair): boolean => p.model === eff);
  }

  // 主模型 / Provider 失配（插件 providerModelMismatch 同位；仅提示不阻塞）
  private mismatch(): boolean {
    const u: ModelUnionState | null = this.union;
    if (u === null) {
      return false;
    }
    return providerModelMismatch(u.gatewayOptions, this.model, this.provider);
  }

  // 脏判定（插件 dirty 同语义；子代理项按 showSubagent 门控——非 qwenpaw 无
  // 子代理草稿，不参与比较）
  private dirty(): boolean {
    if (this.model.trim() !== this.baselineModel.trim()) {
      return true;
    }
    if (this.provider.trim() !== this.baselineProvider.trim()) {
      return true;
    }
    if (this.showSubagent() && this.subagentEffective() !== this.baselineSubagent.trim()) {
      return true;
    }
    return false;
  }

  private saveEnabled(): boolean {
    return !this.loading && !this.saving && this.dirty() &&
      !this.isLocked() && this.mainPairOk() && this.subagentPairOk();
  }

  // ---------- 候选列表（插件 pickerProviders / modelOptionsForProvider 口径） ----------

  // Provider 候选：授予模式 = 授予集 provider 去重；目录模式 = 候选 owner
  // （providerForModel）去重；「跟随默认」（value ''）恒首位
  private providerOptions(): string[] {
    const out: string[] = [''];
    const pairs: ModelAccessPair[] = this.mainPairs();
    if (pairs.length > 0) {
      for (const p of pairs) {
        if (p.provider.length > 0 && out.indexOf(p.provider) < 0) {
          out.push(p.provider);
        }
      }
      return out;
    }
    const u: ModelUnionState | null = this.union;
    if (u !== null) {
      for (const m of u.candidates) {
        const owner: string = providerForModel(u.gatewayOptions, m);
        if (owner.length > 0 && out.indexOf(owner) < 0) {
          out.push(owner);
        }
      }
    }
    return out;
  }

  private providerLabel(v: string): string {
    if (v.length === 0) {
      return t($r('app.string.at_model_panel_follow_default'));
    }
    return v;
  }

  // 模型候选：provider 空 = 全量；授予模式 = 该 provider 授予对；目录模式 =
  // owner 为所选 provider（插件 modelOptionsForProvider：无归属不保留）。
  // 当前值不在候选（自定义/历史值）→ 尾部保留可显示（antd Select value 同行为）
  private modelOptions(): string[] {
    const out: string[] = [];
    const p: string = this.provider.trim();
    const pairs: ModelAccessPair[] = this.mainPairs();
    if (pairs.length > 0) {
      for (const pair of pairs) {
        if ((p.length === 0 || pair.provider === p) &&
          pair.model.length > 0 && out.indexOf(pair.model) < 0) {
          out.push(pair.model);
        }
      }
    } else {
      const u: ModelUnionState | null = this.union;
      if (u !== null) {
        for (const m of u.candidates) {
          if (p.length === 0) {
            if (out.indexOf(m) < 0) {
              out.push(m);
            }
          } else {
            const owner: string = providerForModel(u.gatewayOptions, m);
            if (owner === p && out.indexOf(m) < 0) {
              out.push(m);
            }
          }
        }
      }
    }
    const cur: string = this.model.trim();
    if (cur.length > 0 && out.indexOf(cur) < 0) {
      out.push(cur);
    }
    return out;
  }

  // 子代理 Provider 候选（插件 subagentProviderOptions 同位；'' = 不过滤首位）
  private subagentProviderOptions(): string[] {
    const out: string[] = [''];
    const pairs: ModelAccessPair[] = this.spawnPairs();
    if (pairs.length > 0) {
      for (const p of pairs) {
        if (p.provider.length > 0 && out.indexOf(p.provider) < 0) {
          out.push(p.provider);
        }
      }
      return out;
    }
    const u: ModelUnionState | null = this.union;
    if (u !== null) {
      for (const n of u.providerNames) {
        if (out.indexOf(n) < 0) {
          out.push(n);
        }
      }
    }
    return out;
  }

  private subagentProviderLabel(v: string): string {
    if (v.length === 0) {
      return t($r('app.string.at_model_panel_follow_default'));
    }
    return v;
  }

  // 子代理模型候选：授予模式 = 授予对（provider 过滤）；目录模式 = 候选按
  // providerForModel 过滤（无归属恒保留，插件同口径——避免把可自由输入的值藏掉）
  private subagentModelOptions(): string[] {
    const out: string[] = [];
    const p: string = this.subagentProvider.trim();
    const pairs: ModelAccessPair[] = this.spawnPairs();
    if (pairs.length > 0) {
      for (const pair of pairs) {
        if ((p.length === 0 || pair.provider === p) &&
          pair.model.length > 0 && out.indexOf(pair.model) < 0) {
          out.push(pair.model);
        }
      }
    } else {
      const u: ModelUnionState | null = this.union;
      if (u !== null) {
        for (const m of u.candidates) {
          const owner: string = providerForModel(u.gatewayOptions, m);
          if ((p.length === 0 || owner === '' || owner === p) && out.indexOf(m) < 0) {
            out.push(m);
          }
        }
      }
    }
    const cur: string = this.subagentSame ? this.model.trim() : this.subagent.trim();
    if (cur.length > 0 && out.indexOf(cur) < 0) {
      out.push(cur);
    }
    return out;
  }

  // ---------- 交互（插件 ModelPicker onChange 口径） ----------

  // 换 Provider → 旧模型不属于新 Provider 必须清空（成对不变量）
  private pickProvider(index: number): void {
    const opts: string[] = this.providerOptions();
    if (index < 0 || index >= opts.length) {
      return;
    }
    this.provider = opts[index];
    const modelOpts: string[] = this.modelOptions();
    const cur: string = this.model.trim();
    const keep: string = (cur.length > 0 && modelOpts.indexOf(cur) >= 0) ? cur : '';
    this.model = keep;
    if (this.subagentSame) {
      this.subagent = keep;
    }
  }

  private pickModel(index: number): void {
    const opts: string[] = this.modelOptions();
    if (index < 0 || index >= opts.length) {
      return;
    }
    const m: string = opts[index];
    this.model = m;
    // 目录模式回填（插件 onChange auto 同口径）：Provider 未显式选且模型能
    // 反查到归属 → 回填（显式选择是用户意图，不覆盖）
    if (this.provider.trim().length === 0) {
      const u: ModelUnionState | null = this.union;
      if (u !== null) {
        const owner: string = providerForModel(u.gatewayOptions, m);
        if (owner.length > 0) {
          this.provider = owner;
        }
      }
    }
    if (this.subagentSame) {
      this.subagent = m;
    }
  }

  // 与主模型相同 ON → 同步主模型值（插件 useEffect 同位）；OFF → 保留同步值
  // 供用户在此基础上改选
  private setSubagentSame(on: boolean): void {
    this.subagentSame = on;
    if (on) {
      this.subagent = this.model;
      this.subagentProvider = '';
    }
  }

  private pickSubagentProvider(index: number): void {
    const opts: string[] = this.subagentProviderOptions();
    if (index < 0 || index >= opts.length) {
      return;
    }
    this.subagentProvider = opts[index];
  }

  private pickSubagent(index: number): void {
    if (this.subagentSame) {
      return;
    }
    const opts: string[] = this.subagentModelOptions();
    if (index < 0 || index >= opts.length) {
      return;
    }
    this.subagent = opts[index];
  }

  // ---------- 保存（updateWorker PUT 合并；仓内 saveModel / 插件 providerForWrite 口径） ----------

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private save(): void {
    if (!this.saveEnabled()) {
      return;
    }
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const m: string = this.model.trim();
    const u: ModelUnionState | null = this.union;
    const cands: string[] = u !== null ? u.candidates : [];
    const vd = validateModelValue(m, cands);
    if (vd.level === 'error') {
      this.toast(modelVerdictText(vd, m, cands));
      return;
    }
    const p: WorkerUpdatePayload = new WorkerUpdatePayload();
    p.model = m;
    p.hasModel = true;   // model 键恒发（空 = 显式清除为「跟随集群默认」）
    if (this.detailReady) {
      // provider（插件 providerForWrite 同口径）：用户值优先；未选 = 回落基线
      // （重发同值 = no-op）。空 provider 永不下发（防清空现存路由）
      const pv: string = this.provider.trim();
      const pSend: string = pv.length > 0 ? pv : this.baselineProvider;
      if (pSend.length > 0 && pSend !== this.baselineProvider) {
        p.provider = pSend;
        p.hasProvider = true;
      }
      if (this.showSubagent()) {
        // 子代理：与主模型相同 = ''（显式清除覆盖）；仅变更才发
        const sv: string = this.subagentEffective();
        if (sv !== this.baselineSubagent.trim()) {
          p.subagentModel = sv;
          p.hasSubagent = true;
        }
      }
    }
    this.saving = true;
    void (async (): Promise<void> => {
      try {
        const r = await updateWorker(c, this.workerName, p);
        if (!r.ok) {
          this.toast(r.failText.length > 0 ? r.failText : t($r('app.string.at_manage_load_fail')));
          return;
        }
        if (vd.level === 'warn') {
          this.toast(tf($r('app.string.at_model_saved_warn'), modelVerdictText(vd, m, cands)));
        } else {
          this.toast(t($r('app.string.at_manage_model_saved')));
        }
        this.onChanged();
        this.onClose();
      } catch (e) {
        this.toast(e instanceof Error ? e.message : String(e));
      } finally {
        this.saving = false;
      }
    })();
  }

  // ---------- 授权徽标（五态；插件 accessBadge 同映射，tag_* 色板） ----------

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

  private badgeTextColor(cap: MaSurfaceCap | null): ResourceColor {
    const b = maSurfaceBadge(cap);
    if (b.kind === 'editable') {
      return $r('app.color.tag_green_text');
    }
    if (b.kind === 'inherited') {
      return $r('app.color.tag_blue_text');
    }
    if (b.kind === 'not_granted') {
      return $r('app.color.tag_red_text');
    }
    if (b.kind === 'byok') {
      return $r('app.color.tag_orange_text');
    }
    return $r('app.color.text_tertiary');
  }

  private badgeBgColor(cap: MaSurfaceCap | null): ResourceColor {
    const b = maSurfaceBadge(cap);
    if (b.kind === 'editable') {
      return $r('app.color.tag_green_bg');
    }
    if (b.kind === 'inherited') {
      return $r('app.color.tag_blue_bg');
    }
    if (b.kind === 'not_granted') {
      return $r('app.color.tag_red_bg');
    }
    if (b.kind === 'byok') {
      return $r('app.color.tag_orange_bg');
    }
    return $r('app.color.neutral_soft_bg');
  }

  private badgeBorderColor(cap: MaSurfaceCap | null): ResourceColor {
    const b = maSurfaceBadge(cap);
    if (b.kind === 'editable') {
      return $r('app.color.tag_green_border');
    }
    if (b.kind === 'inherited') {
      return $r('app.color.tag_blue_border');
    }
    if (b.kind === 'not_granted') {
      return $r('app.color.tag_red_border');
    }
    if (b.kind === 'byok') {
      return $r('app.color.tag_orange_border');
    }
    return $r('app.color.line');
  }

  @Builder
  badge(cap: MaSurfaceCap | null) {
    Text(this.badgeText(cap))
      .fontSize(UiTokens.fsChip)
      .fontColor(this.badgeTextColor(cap))
      .backgroundColor(this.badgeBgColor(cap))
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 7, right: 7, top: 2, bottom: 2 })
      .border({ width: 1, color: this.badgeBorderColor(cap) })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 150 })
  }

  // options = 原始值数组（onSelect 回 index 后按此取值）；labels = 显示文案
  // （与 options 平行同序，Select 下拉列展示 labels，首位 '' → 「跟随默认」）
  @Builder
  fieldSelect(options: string[], labels: string[], display: string,
    enabled: boolean, onPick: (index: number) => void) {
    Select(labels.map((lb: string): SelectOption => {
      return { value: lb };
    }))
      .value(display)
      .font({ size: UiTokens.fsSecondary })
      .fontColor($r('app.color.text_primary_strong'))
      .optionFont({ size: UiTokens.fsSecondary })
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(8)
      .width('100%')
      .enabled(enabled)
      .onSelect((index: number): void => {
        onPick(index);
      })
  }

  @Builder
  bodyContent() {
    Column({ space: 14 }) {
      if (this.loading) {
        Text(t($r('app.string.at_manage_model_cands_loading')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      } else {
        // fail-closed 顶栏（插件 locked 红条 1:1）
        if (this.isLocked()) {
          Text(t($r('app.string.at_ma_locked_bar')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.banner_danger_text'))
            .backgroundColor($r('app.color.error_soft_bg'))
            .borderRadius(6)
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .width('100%')
            .wordBreak(WordBreak.BREAK_ALL)
        }
        if (this.access !== null && this.access.catalogUnavailable) {
          Text(t($r('app.string.at_ma_catalog_unavail')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.neutral_soft_bg'))
            .borderRadius(6)
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .width('100%')
        }
        // ── 主模型（先 Provider 后 Model；provider-first 同序） ──
        Column({ space: 6 }) {
          // main surface 授权徽标（L1 不受人员授权表约束 → 不显示）
          if (this.l1 === false && this.access !== null) {
            this.badge(this.access.main)
          }
          Text(t($r('app.string.at_manage_provider')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
          this.fieldSelect(
            this.providerOptions(),
            this.providerOptions().map((v: string): string => {
              return this.providerLabel(v);
            }),
            this.provider.length > 0 ? this.provider : this.providerLabel(''),
            !this.isLocked(),
            (index: number): void => {
              this.pickProvider(index);
            }
          )
          Text(t($r('app.string.at_manage_model_label')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
          if (this.modelOptions().length > 0) {
            this.fieldSelect(
              this.modelOptions(),
              this.modelOptions(),
              this.model.length > 0 ? this.model : this.providerLabel(''),
              !this.isLocked(),
              (index: number): void => {
                this.pickModel(index);
              }
            )
          } else if (this.unionLoaded) {
            Text(t($r('app.string.at_manage_model_no_match')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ top: 10, bottom: 10 })
          } else {
            Text(t($r('app.string.at_manage_model_cands_loading')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ top: 10, bottom: 10 })
          }
        }
        .width('100%')
        // 组合不在授予集（插件 amber 提示 1:1；保存钮已挡，此处仅解释）
        if (!this.mainPairOk()) {
          Text(t($r('app.string.at_cli_pair_not_allowed')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
            .width('100%')
        }
        if (this.mismatch()) {
          Text(t($r('app.string.at_ma_provider_mismatch')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
            .width('100%')
            .wordBreak(WordBreak.BREAK_ALL)
        }
        // ── 子代理模型（qwenpaw only；插件 showSubagent 同门） ──
        if (this.showSubagent()) {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Text(t($r('app.string.at_manage_subagent')))
                .fontSize(UiTokens.fsSecondary)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary_strong'))
              // spawn surface 授权徽标（无授权信息 / L1 → 不显示）
              if (this.l1 === false && this.access !== null) {
                this.badge(this.access.spawn)
              }
              Blank()
              Toggle({ type: ToggleType.Switch, isOn: this.subagentSame })
                .selectedColor(accentColor(this.isDark))
                .enabled(!this.isLocked())
                .onChange((on: boolean): void => {
                  this.setSubagentSame(on);
                })
              Text(t($r('app.string.at_manage_subagent_same')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            // 与主模型同一套「先 Provider 再模型」：Provider 只用于过滤候选与
            // 回填，不改变提交字段（子代理只提交 model 名）
            Column({ space: 6 }) {
              Text(t($r('app.string.at_manage_provider')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
              if (this.subagentProviderOptions().length > 1) {
                this.fieldSelect(
                  this.subagentProviderOptions(),
                  this.subagentProviderOptions().map((v: string): string => {
                    return this.subagentProviderLabel(v);
                  }),
                  this.subagentProvider.length > 0
                    ? this.subagentProvider : this.subagentProviderLabel(''),
                  !this.subagentSame && !this.isLocked(),
                  (index: number): void => {
                    this.pickSubagentProvider(index);
                  }
                )
              }
              Text(t($r('app.string.common_model')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
              if (this.subagentModelOptions().length > 0) {
                this.fieldSelect(
                  this.subagentModelOptions(),
                  this.subagentModelOptions(),
                  // ON → 显示主模型值（选择器禁用同插件 disabled 口径）
                  this.subagentSame
                    ? (this.model.length > 0 ? this.model : this.providerLabel(''))
                    : (this.subagent.length > 0 ? this.subagent : this.providerLabel('')),
                  !this.subagentSame && !this.isLocked(),
                  (index: number): void => {
                    this.pickSubagent(index);
                  }
                )
              } else {
                Text(t($r('app.string.at_manage_subagent_ph')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor($r('app.color.text_tertiary'))
                  .width('100%')
                  .padding({ top: 10, bottom: 10 })
              }
            }
            .width('100%')
          }
          .width('100%')
          .padding(12)
          .borderRadius(8)
          .backgroundColor($r('app.color.card_bg'))
          .border({ width: 1, color: $r('app.color.line') })
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  actionBar() {
    Row({ space: 10 }) {
      Blank()
      Text(t($r('app.string.common_cancel')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .padding({ left: 18, right: 18, top: 8, bottom: 8 })
        .borderRadius(UiTokens.chipRadius)
        .backgroundColor($r('app.color.neutral_soft_bg'))
        .onClick((): void => {
          this.onClose();
        })
      Text(this.saving ? t($r('app.string.at_manage_saving')) : t($r('app.string.common_save')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor(Color.White)
        .padding({ left: 18, right: 18, top: 8, bottom: 8 })
        .borderRadius(UiTokens.chipRadius)
        .backgroundColor(accentColor(this.isDark))
        .opacity(this.saveEnabled() ? 1 : 0.5)
        .onClick((): void => {
          this.save();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  build() {
    DialogFrame({
      title: t($r('app.string.at_model_edit_title')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.bodyContent();
      },
      actions: (): void => {
        this.actionBar();
      }
    })
  }
}
