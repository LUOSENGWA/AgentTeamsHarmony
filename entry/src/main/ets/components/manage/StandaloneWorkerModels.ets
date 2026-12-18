/*
 * StandaloneWorkerModels.ets —— 未分组（standalone）Worker 模型批量设置弹窗
 *（Web components/StandaloneWorkerModels.tsx 1:1 移植，参照源只读）。
 *
 * 背景（插件头注释同款）：模型编辑原先只存在于「团队配置」弹窗，后端把无 team
 * 的 Worker 归入伪团队「未分组」（teams_api.py；不是真实 Team CR）→ 未分组
 * Worker 无路改模型。本弹窗直接列 admin.workers 里 team 为空的 Worker，逐个
 * 改 model + modelProvider。写路径 = PUT /workers/{name}（Controller 合并语义）：
 * - model 键恒发（hasModel=true；空串 = 显式「跟随集群默认」，插件
 *   updateWorkerModel 同口径）；
 * - modelProvider 只在「改动且非空」时下发（空串永不下发，防列表投影基线
 *   缺失时清空 provider）。
 *
 * provider-first（插件同款）：先 Provider 后模型——模型候选按行当前
 * Provider 过滤（filterModelOptionGroups 1:1，local「在服+在用」组恒保留）；
 * 选 configured alias 时 binding.providerName 仅当 Provider 当前为空才回填
 * （显式 Provider 是用户意图，不覆盖）；model/Provider 失配黄字提示、不阻塞
 * 保存（实际转发以 Provider 为准）。
 *
 * 交互：逐行独立保存（插件无批量动作）——dirty（model 或 provider 偏离基线）
 * 才出保存钮；成功 → 基线推进到提交值 + onSaved 刷新宿主 admin 数据（插件
 * onRefreshAdmin(true) 同意；弹窗不关，多 Worker 连续编辑）。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import { hostContext } from '../../services/HostContext';
import { AtConnection } from '../../services/ConnectionStore';
import {
  WorkerInfo, WorkerUpdatePayload, TeamMutResult, updateWorker
} from '../../services/AtTeam';
import {
  ModelUnionState, ModelVerdict, ModelOptionGroup,
  validateModelValue, modelVerdictText, providerForModel,
  filterModelOptionGroups, providerModelMismatch
} from '../../services/ModelUnion';
import { ModelCandidateField, ModelCandidateGroup } from './ModelCandidateField';
import { DialogFrame } from '../DialogFrame';

// 行草稿态（插件 drafts/provDrafts 双 Record → App 每 Worker 一个行对象；
// 数组重赋触发重渲染，WorkerEnvPanel rows 同款口径）
class StandaloneRowState {
  name: string = '';
  // 草稿（插件 `drafts[name] ?? w.model`）
  model: string = '';
  // 草稿（插件 `provDrafts[name] ?? baselineProv`）
  provider: string = '';
  // 基线（列表投影；旧 Controller 列表丢 modelProvider → alias binding 推导）
  baseModel: string = '';
  baseProvider: string = '';
  busy: boolean = false;
  error: string = '';
  note: string = '';
}

@Component
export struct StandaloneWorkerModels {
  conn: AtConnection | null = null;
  // 全量 Worker（组件自滤 standalone，插件 workers prop = admin.workers 同款口径）
  workers: WorkerInfo[] = [];
  // 模型并集快照（宿主打开时从页面 modelUnion 传入；@Prop 深拷贝同 TeamFormSheet）
  @Prop modelUnion: ModelUnionState = new ModelUnionState();
  onClose: () => void = (): void => {};
  // 行保存成功后刷新宿主 admin 数据（注意：不关弹窗——逐行保存，
  // 多 Worker 批量编辑需保持打开，区别于单表单弹窗的 saved=close+refresh）
  onSaved: () => void = (): void => {};

  @State rows: StandaloneRowState[] = [];
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private themeListener: ThemeListener | null = null;
  private cancelled: boolean = false;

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
    this.rows = this.initRows();
  }

  aboutToDisappear(): void {
    this.cancelled = true;
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // standalone = team 空（插件 `workers.filter((w) => !(w.team || "").trim())` 同款）
  private standaloneWorkers(): WorkerInfo[] {
    const out: WorkerInfo[] = [];
    for (const w of this.workers) {
      if (w.team.trim().length === 0) {
        out.push(w);
      }
    }
    return out;
  }

  private initRows(): StandaloneRowState[] {
    const out: StandaloneRowState[] = [];
    for (const w of this.standaloneWorkers()) {
      const r: StandaloneRowState = new StandaloneRowState();
      r.name = w.name;
      r.model = w.model;
      r.baseModel = w.model;
      // 当前 provider 基线（插件 baselineProv 同源：Controller 值优先；旧
      // Controller 不返回 modelProvider → alias 的 binding.providerName 推导）
      const prov: string = w.modelProvider.length > 0
        ? w.modelProvider
        : providerForModel(this.modelUnion.gatewayOptions, w.model);
      r.provider = prov;
      r.baseProvider = prov;
      out.push(r);
    }
    return out;
  }

  private findRow(name: string): StandaloneRowState | null {
    for (const r of this.rows) {
      if (r.name === name) {
        return r;
      }
    }
    return null;
  }

  // 行内改 + 数组重赋（@State 触发重渲染；ForEach key 按 name 稳定 →
  // 组件原地复用，输入焦点不丢）
  private patchRow(name: string, mutate: (u: StandaloneRowState) => void): void {
    const target: StandaloneRowState | null = this.findRow(name);
    if (target === null) {
      return;
    }
    mutate(target);
    const next: StandaloneRowState[] = [];
    for (const r of this.rows) {
      next.push(r);
    }
    this.rows = next;
  }

  // dirty 门（插件 `draft !== (w.model||"") || prov !== baselineProv` 同款）
  private isDirty(r: StandaloneRowState): boolean {
    return r.model !== r.baseModel || r.provider !== r.baseProvider;
  }

  // 行模型候选（插件 filterModelOptionsByProvider(union.options, union.gatewayOptions,
  // prov) 1:1）：provider 空 = 全组；非空 = 该 provider 的 alias 组 + local 组
  private rowGroups(r: StandaloneRowState): ModelCandidateGroup[] {
    const filtered: ModelOptionGroup[] = filterModelOptionGroups(
      this.modelUnion.options, this.modelUnion.gatewayOptions, r.provider);
    const out: ModelCandidateGroup[] = [];
    for (const g of filtered) {
      const cg: ModelCandidateGroup = new ModelCandidateGroup();
      // Provider 回填走 providerForModel（插件 onChange 同款），不用组归属
      cg.provider = '';
      cg.label = g.label;
      for (const o of g.options) {
        cg.models.push(o.value);
      }
      if (cg.models.length > 0) {
        out.push(cg);
      }
    }
    return out;
  }

  // 保存一行（插件 save 1:1）：verdict error 内联拦截；provider 只在
  // 「与现值不同且非空」时下发；model 键恒发（空 = 跟随集群默认）
  private async saveRow(r: StandaloneRowState): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || r.busy) {
      return;
    }
    const value: string = r.model.trim();
    const verdict: ModelVerdict = validateModelValue(value, this.modelUnion.candidates);
    if (verdict.level === 'error') {
      this.patchRow(r.name, (u: StandaloneRowState): void => {
        u.error = modelVerdictText(verdict, value, this.modelUnion.candidates);
      });
      return;
    }
    this.patchRow(r.name, (u: StandaloneRowState): void => {
      u.busy = true;
      u.error = '';
      u.note = '';
    });
    try {
      // 合并语义（插件同款）：provider 与现值（基线，= target.modelProvider ||
      // providerForModel(gatewayOptions, target.model)）相同 → 不下发
      const providerArg: string = r.provider.trim() !== r.baseProvider ? r.provider.trim() : '';
      const p: WorkerUpdatePayload = new WorkerUpdatePayload();
      p.hasModel = true;
      p.model = value;
      if (providerArg.length > 0) {
        p.provider = providerArg;
        p.hasProvider = true;
      }
      const res: TeamMutResult = await updateWorker(c, r.name, p);
      if (this.cancelled) {
        return;
      }
      if (!res.ok) {
        this.patchRow(r.name, (u: StandaloneRowState): void => {
          u.busy = false;
          u.error = res.failText.length > 0 ? res.failText : t($r('app.string.at_manage_load_fail'));
        });
        return;
      }
      const note: string = verdict.level === 'warn'
        ? tf($r('app.string.at_standalone_saved_warn'),
          modelVerdictText(verdict, value, this.modelUnion.candidates))
        : t($r('app.string.at_manage_model_saved'));
      // 基线推进到提交值（插件 = 清草稿 + onRefreshAdmin(true) 列表刷新同效；
      // 服务端 modelProvider = 下发过则提交值、未下发则原值——baseProvider 同式）
      this.patchRow(r.name, (u: StandaloneRowState): void => {
        u.busy = false;
        u.model = value;
        u.provider = r.provider.trim();
        u.baseModel = value;
        u.baseProvider = providerArg.length > 0 ? providerArg : r.baseProvider;
        u.note = note;
      });
      this.onSaved();
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      this.patchRow(r.name, (u: StandaloneRowState): void => {
        u.busy = false;
        u.error = e instanceof Error ? e.message : String(e);
      });
    }
  }

  // 单 Worker 行（插件 row 同款形态：行1 名+Provider，行2 模型+保存钮，
  // 失配/错误/成功提示按序）
  @Builder
  workerRow(r: StandaloneRowState) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(r.name)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        TextInput({ text: r.provider, placeholder: t($r('app.string.at_standalone_prov_ph')) })
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .layoutWeight(1)
          .height(32)
          .enabled(!r.busy)
          .onChange((v: string): void => {
            this.patchRow(r.name, (u: StandaloneRowState): void => {
              u.provider = v;
              u.error = '';
            });
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Row({ space: 8 }) {
        Text(t($r('app.string.common_model')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
        ModelCandidateField({
          label: '',
          value: r.model,
          placeholder: t($r('app.string.at_standalone_model_ph')),
          groups: this.rowGroups(r),
          isDark: this.isDark,
          loading: !this.modelUnion.gatewayLoaded,
          disabled: r.busy,
          onInput: (v: string): void => {
            this.patchRow(r.name, (u: StandaloneRowState): void => {
              u.model = v;
              u.error = '';
              u.note = '';
            });
          },
          onPick: (model: string, provider: string): void => {
            void provider;
            // configured alias → binding.providerName 仅当 Provider
            // 当前为空才回填（插件 onChange 同款）
            const auto: string = providerForModel(this.modelUnion.gatewayOptions, model);
            this.patchRow(r.name, (u: StandaloneRowState): void => {
              u.model = model;
              u.error = '';
              u.note = '';
              if (auto.length > 0 && u.provider.length === 0) {
                u.provider = auto;
              }
            });
          },
          onClear: (): void => {
            this.patchRow(r.name, (u: StandaloneRowState): void => {
              u.model = '';
              u.error = '';
              u.note = '';
            });
          }
        })
        .layoutWeight(1)
        if (this.isDirty(r)) {
          Button(t($r('app.string.common_save')))
            .fontSize(UiTokens.fsChip)
            .height(30)
            .padding({ left: 14, right: 14 })
            .borderRadius(15)
            .fontColor(Color.White)
            .backgroundColor(accentColor(this.isDark))
            .stateEffect(false)
            .enabled(!r.busy)
            .onClick((): void => {
              void this.saveRow(r);
            })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      // 模型 / Provider 失配（插件同款：黄字提示、不阻塞保存）
      if (providerModelMismatch(this.modelUnion.gatewayOptions, r.model, r.provider)) {
        Text(t($r('app.string.at_standalone_mismatch')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
      }
      if (r.error.length > 0) {
        Text(r.error)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
      }
      if (r.note.length > 0) {
        Text(r.note)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_success'))
          .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(8)
    .borderRadius(8)
    .border({ width: 1, style: BorderStyle.Dashed, color: $r('app.color.line') })
  }

  @Builder
  body() {
    if (this.rows.length === 0) {
      Text(t($r('app.string.at_standalone_empty')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({ top: 24, bottom: 24 })
        .textAlign(TextAlign.Center)
    } else {
      Column({ space: 10 }) {
        ForEach(this.rows, (r: StandaloneRowState) => {
          this.workerRow(r)
        }, (r: StandaloneRowState): string => `srow:${r.name}`)
        Text(t($r('app.string.at_standalone_note')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  build() {
    DialogFrame({
      title: t($r('app.string.at_standalone_title')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.body()
      }
    })
  }
}
