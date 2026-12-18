/*
 * WorkerLlmTuningPanel.ets —— per-Worker LLM 调优折叠面板（插件
 * components/WorkerLlmTuningPanel.tsx 移植；消费 AgentTeams 1.2.5
 * WorkerSpec llm* 字段；逻辑正源 services/LlmTuning.ets，字段网格复用
 * LlmTuningFields）。
 *
 * 契约（上游 v1.2.5 源码实读，与 Web 面板头注释同款）：
 * - 读：GET /workers/{name} 顶层回显 10 个 llm* 字段（workerToResponse，
 *   omitempty=未设置不显 → pickLlmTuning 归一为空串）。
 * - 写：PUT /workers/{name} 只发 diff 键（字段级）；llm* 为 *string 指针
 *   语义——不发=不动、""=清除、非空=覆盖。
 * - 归属层级：Worker 覆盖 → 团队默认 → 运行时 env 实际值（stream 组）→
 *   QwenPaw registry 兜底。
 * - 生效：startup 组改后需重建容器（spec-hash 驱动）；stream 组热更新。
 * - 权限：llm* 全字段 L1-only（checkScopedWorkerUpdate forbidden；
 *   L2（含历史 L3 归一）→ 403）。非 L1 → 只读降级（输入禁用 + 保存隐藏 + 提示）。
 *
 * 交互口径（与 Web 同源）：
 * - 惰性加载：宽屏默认收起，首次展开才拉三路（worker detail 硬依赖 +
 *   team detail + runtime-env 并行软依赖）；加载一次后折叠/展开不重拉
 *   （保留编辑态，Web loadedRef 同款）。
 * - 降级：team 读失败 → 空团队记录（回退 registry 默认）；runtime-env
 *   403/404/失败 → null（走原三层链）；worker detail 失败 → 错误态 + 重试。
 * - 保存：findLlmTuningError 拦截 → diffLlmTuningToOverride 空=禁按钮 →
 *   updateWorker(只发 diff 键) → 成功后 override/draft 同步 + 回读
 *   runtime-env(fresh=true) hot-applied 真值；失败显 detail。
 * - 撤销：draft 重置为 resolveEffectiveLlmTuning 现值。
 *
 * @Builder 口径（WorkerCodingCliPanel 同款）：本组件为独立 @Component
 * 经 props 挂载（workerName/l1/onChanged），无两参以上 builder 动态传递。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import {
  WorkerLlmDetail, TeamLlmDetail, WorkerRuntimeEnvInfo, WorkerUpdatePayload,
  fetchWorkerDetail, fetchTeamDetail, fetchWorkerRuntimeEnv, updateWorker,
  httpStatusOf
} from '../services/AtTeam';
import {
  LlmTuningError, emptyLlmTuning, resolveEffectiveLlmTuning, diffLlmTuningToOverride,
  findLlmTuningError, pickEnvEffective
} from '../services/LlmTuning';
import { LlmTuningFields, LlmTuningFieldsParam } from './LlmTuningFields';
import { hostContext } from '../services/HostContext';
import { DialogFrame } from './DialogFrame';

@Component
export struct WorkerLlmTuningPanel {
  workerName: string = '';
  // L1 账号（controller token）→ 可编辑；false = 只读降级（输入禁用+保存隐藏）
  l1: boolean = false;
  // 保存成功后回调（TeamPage loadAll 刷新列表侧）
  onChanged: () => void = (): void => {};
  // 弹窗承载（Web WorkerLlmTuningPanel sheet 同语义）：打开即展开、隐藏收起抓手。
  // sheet=true 时本面板自持 DialogFrame（保存/撤销经 titleAction 进标题栏——
  // diff/saving 在本面板 @State，宿主 build 期读不到子组件状态；
  // HumanFilesTrashPanel 同先例）
  @Prop sheet: boolean = false;
  // sheet=true 时的标题栏文案（宿主卡片标题）
  sheetTitle: string = '';
  // sheet=true 时标题栏 ✕ 的关闭回调（宿主关卡片）
  sheetOnClose: () => void = (): void => {};

  @State open: boolean = false;
  // 'loading' | 'ready' | 'error'
  @State loadState: string = 'loading';
  @State loadError: string = '';
  @State saving: boolean = false;
  @State msgKind: string = '';   // '' | 'ok' | 'err'
  @State msgText: string = '';
  // 用户编辑（预填=生效值 override→team→env→registry；整体重赋触发重渲染）
  @State draft: Record<string, string> = {};
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private conn: AtConnection | null = null;
  // override=worker 显式覆盖（写基线）；team=团队 llm* 默认；
  // envEffective=容器 env 实际值（stream 组预填层，runtime-env 实读）
  private override: Record<string, string> = {};
  private team: Record<string, string> = {};
  private envEffective: Record<string, string> = {};
  // 惰性加载：加载一次后不重拉（保留编辑态；Web loadedRef 同款）
  private loaded: boolean = false;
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
    this.refreshConnection();
  }

  private async refreshConnection(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    if (this.sheet && !this.cancelled) {
      this.expand();
    }
  }

  aboutToDisappear(): void {
    this.cancelled = true;
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // ---------- 加载（惰性，三路） ----------

  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.loadState = 'loading';
    this.loadError = '';
    this.setMsg('', '');
    try {
      const w: WorkerLlmDetail = await fetchWorkerDetail(c, this.workerName);
      if (this.cancelled) {
        return;
      }
      const picked: Record<string, string> = w.llm;
      // 团队默认（AgentTeams 1.2.5+；无团队/旧 Controller/读失败 → 空，
      // 回退 registry 默认）。读团队失败不阻塞面板——生效值退化为
      // worker→registry（Web try/catch 静默降级同款）。
      let teamRec: Record<string, string> = emptyLlmTuning();
      // stream 组预填层：容器 PID 1 env 实际值（entrypoint 默认
      // 300s / controller hot-apply 覆写）。与团队读并行；失败不阻塞
      // （403=L2 只读 / 旧 Controller 404 → 走原三层链）。
      const envPromise: Promise<WorkerRuntimeEnvInfo | null> =
        fetchWorkerRuntimeEnv(c, this.workerName, false);
      if (w.team.length > 0) {
        try {
          const tm: TeamLlmDetail = await fetchTeamDetail(c, w.team);
          teamRec = tm.llm;
        } catch (e) {
          // 团队读取失败 → 回退 registry 默认
        }
      }
      const envRes: WorkerRuntimeEnvInfo | null = await envPromise;
      if (this.cancelled) {
        return;
      }
      const envEff: Record<string, string> = pickEnvEffective(envRes === null ? [] : envRes.env);
      this.override = picked;
      this.team = teamRec;
      this.envEffective = envEff;
      // 预填 draft = 当前生效值（Worker 覆盖 → 团队默认 → env → registry）
      this.draft = resolveEffectiveLlmTuning(picked, teamRec, envEff);
      this.loaded = true;
      this.loadState = 'ready';
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      // 403 = 无该 Worker 读权（需 L1）→ 友好文案（Web httpErrorStatus===403 分支同款）
      const err: Error = e instanceof Error ? e : new Error(String(e));
      this.loadState = 'error';
      this.loadError = httpStatusOf(err) === 403
        ? t($r('app.string.at_llm_no_read_perm')) : err.message;
    }
  }

  private expand(): void {
    this.open = true;
    // 惰性：首次展开才拉（折叠态不发起 GET；Web useEffect+loadedRef 同款）
    if (!this.loaded) {
      void this.load();
    }
  }

  private collapse(): void {
    this.open = false;
  }

  // ---------- 编辑 / 保存 / 撤销 ----------

  private onField(key: string, value: string): void {
    const next: Record<string, string> = {};
    for (const k of Object.keys(this.draft)) {
      next[k] = this.draft[k];
    }
    next[key] = value;
    this.draft = next;
    this.setMsg('', '');
  }

  // 当前写 diff（保存/撤销按钮可用性共用判据；对齐 Web
  // diffLlmTuningToOverride(draft, team, override, envEffective) 调用口径）
  private currentDiff(): Record<string, string> {
    return diffLlmTuningToOverride(this.draft, this.team, this.override, this.envEffective);
  }

  // 首个非法字段（构建期缓存一次，避免同一帧多次调用；文案已 t() 解析）
  private draftError(): LlmTuningError | null {
    return findLlmTuningError(this.draft);
  }

  private async save(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.saving || !this.l1) {
      return;
    }
    if (findLlmTuningError(this.draft) !== null) {
      return;
    }
    const diff: Record<string, string> = this.currentDiff();
    if (Object.keys(diff).length === 0) {
      return;
    }
    this.saving = true;
    this.setMsg('', '');
    try {
      const p: WorkerUpdatePayload = new WorkerUpdatePayload();
      p.llmFields = diff;
      const r = await updateWorker(c, this.workerName, p);
      if (this.cancelled) {
        return;
      }
      if (!r.ok) {
        this.setMsg('err', r.failText.length > 0 ? r.failText : t($r('app.string.at_llm_save_failed')));
        return;
      }
      // 保存后生效值 = 新 override → 继承；同步 draft（字段回到新生效值）
      const nextOverride: Record<string, string> = {};
      for (const k of Object.keys(this.override)) {
        nextOverride[k] = this.override[k];
      }
      for (const k of Object.keys(diff)) {
        nextOverride[k] = diff[k];
      }
      this.override = nextOverride;
      this.draft = resolveEffectiveLlmTuning(nextOverride, this.team, this.envEffective);
      // stream 组保存后 env 会 hot-apply → 回读真值（fresh=true
      // 绕 120s 缓存；首次加载走缓存）。失败不阻塞（静默，Web .catch 同款）。
      void fetchWorkerRuntimeEnv(c, this.workerName, true).then((envRes: WorkerRuntimeEnvInfo | null): void => {
        if (!this.cancelled) {
          this.envEffective = pickEnvEffective(envRes === null ? [] : envRes.env);
        }
      }).catch((): void => {});
      this.setMsg('ok', t($r('app.string.at_llm_saved')));
      this.onChanged();
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      this.setMsg('err', e instanceof Error ? e.message : String(e));
    } finally {
      this.saving = false;
    }
  }

  // 撤销：draft 重置为当前生效值（对齐 Web 撤销按钮 resolveEffectiveLlmTuning）
  private revert(): void {
    this.draft = resolveEffectiveLlmTuning(this.override, this.team, this.envEffective);
    this.setMsg('', '');
  }

  private setMsg(kind: string, text: string): void {
    this.msgKind = kind;
    this.msgText = text;
  }

  // ---------- UI ----------

  @Builder
  collapsedHeader() {
    Row({ space: 6 }) {
      Text('▸')
        .fontSize(10)
        .fontColor($r('app.color.text_tertiary'))
      Text(t($r('app.string.at_llm_title')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
    }
    .width('100%')
    .padding({ top: 6, bottom: 6, left: 10, right: 10 })
    .borderRadius(8)
    .border({ width: 1, color: $r('app.color.line') })
    .onClick((): void => {
      this.expand();
    })
  }

  // 保存/撤销按钮组：内联 = panelBody 尾部页脚；弹窗 = 标题栏 titleAction
  // （插件口径：头部动作按钮在标题栏 ✕ 左边）。可用门控与内联同款——
  // 保存：L1 专属 + diff 非空 + 校验通过 + 非保存中；撤销：diff 非空 + 非保存中
  @Builder
  editActionButtons() {
    if (this.l1) {
      Button(t($r('app.string.at_llm_save')))
        .fontSize(UiTokens.fsChip)
        .height(30)
        .padding({ left: 16, right: 16 })
        .borderRadius(15)
        .fontColor(Color.White)
        .backgroundColor(accentColor(this.isDark))
        .enabled(!this.saving && findLlmTuningError(this.draft) === null
          && Object.keys(this.currentDiff()).length > 0)
        .stateEffect(false)
        .onClick((): void => {
          void this.save();
        })
    }
    Button(t($r('app.string.at_llm_revert')))
      .fontSize(UiTokens.fsChip)
      .height(30)
      .padding({ left: 16, right: 16 })
      .borderRadius(15)
      .fontColor($r('app.color.text_secondary'))
      .backgroundColor($r('app.color.card_bg'))
      .enabled(!this.saving && Object.keys(this.currentDiff()).length > 0)
      .stateEffect(false)
      .onClick((): void => {
        this.revert();
      })
  }

  @Builder
  panelBody() {
    if (this.loadState === 'loading') {
      Text(t($r('app.string.at_llm_loading')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
    }
    if (this.loadState === 'error') {
      Column({ space: 6 }) {
        Text(`${t($r('app.string.at_llm_load_failed'))}：${this.loadError}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
        Button(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsChip)
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(13)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .stateEffect(false)
          .onClick((): void => {
            this.loaded = false;
            void this.load();
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(8)
      .borderRadius(8)
      .backgroundColor($r('app.color.danger_bg'))
    }
    if (this.loadState === 'ready') {
      // 非 L1 → 只读降级提示（输入禁用 + 保存隐藏，Web Alert info 同款）
      if (!this.l1) {
        Text(t($r('app.string.at_llm_readonly')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
      }
      Text(t($r('app.string.at_llm_subtitle')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
      // 顶层 @Builder 调用：每次重渲染新建 param（values 指向当前 draft），
      // 对齐仓内 WorkerCodingCliPanel 参数对象先例
      LlmTuningFields(new LlmTuningFieldsParam(
        this.draft,
        this.saving || !this.l1,
        (key: string, value: string): void => {
          this.onField(key, value);
        }
      ))
      Text(t($r('app.string.at_llm_hint')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
      // 整组校验（首个非法字段，按字段顺序；Web findLlmTuningError 同款）
      if (this.draftError() !== null) {
        Text(`${this.draftError()!.label}：${this.draftError()!.message}`)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
      }
      // 页脚按钮：内联 = 此处；弹窗 = 标题栏 titleAction（sheet 时不显，
      // 避免标题栏与内容区双份）
      if (!this.sheet) {
        Row({ space: 8 }) {
          this.editActionButtons()
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .alignItems(VerticalAlign.Center)
      }
    }
    if (this.msgText.length > 0) {
      Text(this.msgText)
        .fontSize(UiTokens.fsCaption)
        .fontColor(this.msgKind === 'ok' ? $r('app.color.status_success') : $r('app.color.status_error'))
        .width('100%')
    }
  }

  build() {
    if (this.sheet) {
      // 弹窗承载：自持 DialogFrame（状态 dirty/saving 在本面板 @State，
      // 宿主 build 期读不到；HumanFilesTrashPanel 同先例）。保存/撤销
      // 经 titleAction 进标题栏（ready 才显——loading/error 期按钮无意义，
      // error 态重试按钮留在内容区）
      DialogFrame({
        title: this.sheetTitle,
        onClose: (): void => {
          this.sheetOnClose();
        },
        titleAction: (): void => {
          if (this.loadState === 'ready') {
            this.editActionButtons()
          }
        },
        content: (): void => {
          this.panelBody()
        }
      })
    } else {
      Column() {
        if (!this.open) {
          this.collapsedHeader()
        } else {
          Column({ space: 8 }) {
            Row({ space: 6 }) {
              Text('▾')
                .fontSize(10)
                .fontColor($r('app.color.text_tertiary'))
                .onClick((): void => {
                  this.collapse();
                })
              Text(t($r('app.string.at_llm_title')))
                .fontSize(UiTokens.fsSecondary)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary_strong'))
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            this.panelBody()
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(10)
          .borderRadius(8)
          .border({ width: 1, color: $r('app.color.line') })
          .backgroundColor($r('app.color.card_bg'))
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .margin({ top: 8, left: 22 })
    }
  }
}
