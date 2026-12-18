/*
 * Trace 观测（二级页）—— 执行链路列表（summary）+ 按需分页瀑布（timeline）+ 单步详情（span）。
 * 契约以源码为准（agentteams-controller 正源）：
 *   internal/server/tracing_handler.go + internal/server/trace_browse_view.go
 *   GET /controller/api/v1/traces?view=summary&team=&worker=&hours=1|24|168&page=&limit=<1..100>
 *   GET /controller/api/v1/traces/{id}?view=timeline&page=&as_of=  （≤25 步/页；后续页复用 as_of）
 *   GET /controller/api/v1/traces/{id}?view=span&span_id=          （单条 observation，含 input/output）
 * 按需加载：列表阶段不加载 observations；点行才取 timeline page=1；
 *   点步才取 span；span 输入/输出 JSON 截断显示（spec 明确不整段塞进内存）。
 * 门态渲染（状态码语义）：
 *   503 = 可观测未配置 → 引导态（管理员在 Dashboard 工作台 → Tracing 配置 Collector）；
 *   403 = 当前身份不能读 traces（admin/manager/team-leader/human 可读，worker 被默认拒绝）；
 *   详情 404 = 无此 trace / 无权限（Controller 不区分，反探测）→ 诚实文案；
 *   502 = 后端故障（可重试）→ 错误态。
 * 骨架同 AuditPage（HdsNavDestination + 标题栏渐变模糊 + 深浅色 + 连接变化重取）；
 * 过滤器在内容区（时间分段 + 团队/Worker chips + 高级过滤），不占标题栏 toolbar。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { uiMaterial } from '@kit.ArkUI';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW, BP_LG } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { AtPoller } from '../services/AtPoller';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { describeAtError } from '../services/ConnectionService';
import { hostContext } from '../services/HostContext';
import {
  TraceSummaryItem, TraceQuery, TraceStep, TraceHead, TraceSpan, WaterfallRow,
  TraceHttpError, validTraceIdOf, validSpanIdOf,
  fetchTraceSummary, fetchTraceTimeline, fetchTraceSpan,
  traceTimeOf, sessionTailOf, waterfallRowsOf, jsonViewOf, JsonView
} from '../services/AtTraces';
import { TraceSummaryPageData, TraceTimelineData } from '../services/AtTraces';
import { fetchAuditTeams } from '../services/AtAudit';
import { fetchWorkers } from '../services/team/teamFetch';
import { WorkerInfo } from '../services/team/teamTypes';
import { SheetGate, moduleDialogOptions } from '../components/SheetGate';
import { DialogFrame } from '../components/DialogFrame';
import { SegChips } from '../components/workbench/SegChips';
import { TraceRowCard, WaterfallRowCard, SpanDetailBody } from '../components/traces/TraceWaterfall';

const TRACES_POLL_MS: number = 15000;
const TRACES_LIMIT: number = 50;
const SPAN_JSON_CAP: number = 4000;
const HOURS_VALUES: string[] = ['1', '24', '168'];

@Builder
export function TracesPageBuilder(_name: string, param: Object) {
  TracesPage({ params: param })
}

@Component
export struct TracesPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;

  @State conn: AtConnection | null = null;
  @State tracesRefreshing: boolean = false;

  // 过滤器
  @State hoursKey: string = '24';
  @State team: string = '';
  @State teamOptions: string[] = [];
  @State worker: string = '';
  @State workers: WorkerInfo[] = [];
  @State advancedOpen: boolean = false;
  @State sessionInput: string = '';
  @State mainTaskInput: string = '';
  @State session: string = '';
  @State mainTask: string = '';

  // 列表
  @State items: TraceSummaryItem[] = [];
  @State page: number = 1;
  @State totalItems: number = 0;
  @State hasMore: boolean = false;
  @State loading: boolean = false;
  @State loadingMore: boolean = false;
  @State errText: string = '';
  @State notConfigured: boolean = false;   // 503 未配置门
  @State denied: boolean = false;          // 403 权限门

  // 详情（页内视图切换：'list' | 'detail'）
  @State view: string = 'list';
  @State selectedId: string = '';
  @State detHead: TraceHead = new TraceHead();
  @State steps: TraceStep[] = [];
  @State detPage: number = 0;
  @State detTotalPages: number = 1;
  @State asOf: string = '';
  @State detLoading: boolean = false;
  @State detLoadingMore: boolean = false;
  @State detErrText: string = '';
  @State detNotFound: boolean = false;

  // 单步对话框（窗口级；窄屏贴底 = 半模态形态）
  private spanGate: SheetGate = new SheetGate('traces.span');
  private spanDialogId: number = -1;
  @State spanStepId: string = '';
  @State spanMetaLine: string = '';
  @State spanInputText: string = '';
  @State spanOutputText: string = '';
  @State spanMetaText: string = '';
  @State spanInputTrunc: boolean = false;
  @State spanOutputTrunc: boolean = false;
  @State spanMetaTrunc: boolean = false;
  @State spanErr: string = '';
  @State spanLoading: boolean = false;

  private fetchInFlight: boolean = false;
  private poller: AtPoller | null = null;

  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
  };
  private themeListener: ThemeListener | null = null;

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
  };

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const rec: Record<string, Object> = this.params as Record<string, Object>;
    const st: Object | undefined = rec['stack'];
    this.stack = (st === undefined || st === null) ? null : st as NavPathStack;
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx).then((): void => {
      this.theme = ThemeManager.get().snapshot();
    });
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.theme = snap;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    void this.reload();
  }

  aboutToDisappear(): void {
    this.stopPolling();
    // 离屏时关未决的窗口级对话框（返回键/遮罩关闭由框架托管，这里兜底程序化关闭）
    if (this.spanDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.spanDialogId);
      this.spanDialogId = -1;
    }
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    this.denied = false;
    this.notConfigured = false;
    this.errText = '';
    this.view = 'list';
    this.page = 1;
    this.items = [];
    this.totalItems = 0;
    this.hasMore = false;
    if (this.conn !== null) {
      void this.loadTeams();
      void this.loadWorkers();
    }
    void this.fetchPage(false, false);
    this.startPolling();
  }

  private startPolling(): void {
    this.stopPolling();
    this.poller = new AtPoller((): Promise<boolean> => {
      return this.pollTick();
    }, TRACES_POLL_MS);
    this.poller.start();
  }

  private stopPolling(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  // 轮询单拍：403/503 终态与详情视图短路（守卫跳过 true；其余喂 AtPoller 退避）
  private async pollTick(): Promise<boolean> {
    if (this.denied || this.notConfigured || this.view !== 'list') {
      return true;
    }
    return this.fetchPage(true, false);
  }

  // 团队候选（GET /api/v1/teams → 非空 name；身份作用域内可见 = 「token 即作用域边界」）
  private async loadTeams(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      const names: string[] = await fetchAuditTeams(c);
      this.teamOptions = names;
      if (this.team.length > 0 && !names.includes(this.team)) {
        this.team = '';
      }
    } catch (e) {
      // 候选取数失败不阻塞列表（team 参数缺省 = 身份可见范围）
    }
  }

  // Worker 候选（复用团队域 worker 列表取数；失败不阻塞列表，过滤器单纯不显示）
  private async loadWorkers(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      this.workers = await fetchWorkers(c);
    } catch (e) {
      // 同上：降级 = 不显示 Worker chips
    }
  }

  // 取值（silent = 轮询静默刷新；append = 列表「加载更多」只追加）。返回值喂 AtPoller 退避：
  // 守卫/终态跳过 true；手动触发的失败 → 错误态（true，不退避）；静默失败 → 保留上次数据（false）
  private async fetchPage(silent: boolean, append: boolean): Promise<boolean> {
    if (this.fetchInFlight) {
      return true;
    }
    const c: AtConnection | null = this.conn;
    if (c === null || this.denied || this.notConfigured) {
      return true;
    }
    this.fetchInFlight = true;
    if (!silent) {
      if (append) {
        this.loadingMore = true;
      } else {
        this.loading = true;
        this.errText = '';
      }
    }
    let ok: boolean = true;
    const q: TraceQuery = new TraceQuery();
    q.team = this.team;
    q.worker = this.worker;
    q.hours = this.hoursKey;
    q.page = append ? this.page + 1 : 1;
    q.limit = TRACES_LIMIT;
    q.session = this.session;
    q.mainTask = this.mainTask;
    try {
      const data: TraceSummaryPageData = await fetchTraceSummary(c, q);
      if (append) {
        const known: Set<string> = new Set<string>();
        for (const it of this.items) {
          known.add(it.id);
        }
        for (const it of data.items) {
          if (!known.has(it.id)) {
            this.items.push(it);
          }
        }
      } else {
        this.items = data.items;
      }
      this.page = data.meta.page;
      this.totalItems = data.meta.totalItems;
      this.hasMore = data.meta.hasMore || this.page < data.meta.totalPages;
    } catch (e) {
      const err: Error = e as Error;
      if (err instanceof TraceHttpError) {
        const code: number = err.code;
        if (code === 503) {
          // 未配置门：整页诚实引导（不伪造数据）
          this.notConfigured = true;
          this.items = [];
        } else if (code === 403) {
          // 权限门：整页诚实说明
          this.denied = true;
          this.items = [];
        } else if (!silent) {
          // err 已被 instanceof 收窄为 TraceHttpError；显式按 Error 名义型上转（arkts-no-structural-typing）
          this.errText = describeAtError(t($r('app.string.at_trace_refresh_fail')), err as Error);
        } else {
          ok = false; // 静默失败：保留上次数据
        }
      } else if (!silent) {
        this.errText = describeAtError(t($r('app.string.at_trace_refresh_fail')), err);
      } else {
        ok = false;
      }
    } finally {
      this.fetchInFlight = false;
      this.loading = false;
      this.loadingMore = false;
    }
    return ok;
  }

  private refreshNow(): void {
    this.errText = '';
    void this.fetchPage(false, false);
  }

  private loadMoreList(): void {
    if (this.loadingMore || this.fetchInFlight) {
      return;
    }
    void this.fetchPage(false, true);
  }

  private pickHours(idx: number): void {
    const v: string = HOURS_VALUES[idx];
    if (v === this.hoursKey || idx < 0 || idx >= HOURS_VALUES.length) {
      return;
    }
    this.hoursKey = v;
    this.page = 1;
    this.refreshNow();
  }

  private workerInTeam(name: string, team: string): boolean {
    for (const w of this.workers) {
      if (w.name === name) {
        return team.length === 0 || w.team === team;
      }
    }
    return true; // Worker 未找到（候选取数失败）→ 不干涉用户选择
  }

  private pickTeam(v: string): void {
    if (v === this.team) {
      return;
    }
    this.team = v;
    if (this.worker.length > 0 && !this.workerInTeam(this.worker, v)) {
      this.worker = ''; // 已选 Worker 不在新团队内 → 回到「全部」
    }
    this.page = 1;
    this.refreshNow();
  }

  private pickWorker(v: string): void {
    if (v === this.worker) {
      return;
    }
    this.worker = v;
    this.page = 1;
    this.refreshNow();
  }

  private toggleAdvanced(): void {
    this.advancedOpen = !this.advancedOpen;
  }

  // 高级过滤（session / main_task，服务端 tag 过滤）：回车 / 按钮触发；条件变化 → 回到第一页
  private applyAdvanced(): void {
    const s: string = this.sessionInput.trim();
    const m: string = this.mainTaskInput.trim();
    if (s === this.session && m === this.mainTask) {
      return;
    }
    this.session = s;
    this.mainTask = m;
    this.page = 1;
    this.refreshNow();
  }

  private workerCandidates(): WorkerInfo[] {
    // 循环外取一次（@performance/hp-arkui-no-state-var-access-in-loop；循环内不修改）
    const team: string = this.team;
    const out: WorkerInfo[] = [];
    for (const w of this.workers) {
      if (team.length === 0 || w.team === team) {
        out.push(w);
      }
    }
    return out;
  }

  private teamChipLabels(): string[] {
    const out: string[] = [t($r('app.string.at_trace_team_all'))];
    for (const name of this.teamOptions) {
      out.push(name);
    }
    return out;
  }

  private workerChipLabels(): string[] {
    const out: string[] = [t($r('app.string.at_trace_worker_all'))];
    const cands: WorkerInfo[] = this.workerCandidates();
    for (const w of cands) {
      out.push(w.name);
    }
    return out;
  }

  private hoursIndex(): number {
    const i: number = HOURS_VALUES.indexOf(this.hoursKey);
    return i >= 0 ? i : 1;
  }

  // ───────────────────────── 详情（timeline）─────────────────────────

  private openTrace(item: TraceSummaryItem): void {
    if (!validTraceIdOf(item.id)) {
      return;
    }
    this.view = 'detail';
    this.selectedId = item.id;
    // 列表已知字段先填头（加载期间头部不空白）
    this.detHead = new TraceHead();
    this.detHead.id = item.id;
    this.detHead.name = item.name;
    this.detHead.timestamp = item.timestamp;
    this.detHead.userId = item.userId;
    this.detHead.sessionId = item.sessionId;
    this.steps = [];
    this.detPage = 0;
    this.detTotalPages = 1;
    this.asOf = '';
    this.detErrText = '';
    this.detNotFound = false;
    this.detLoading = true;
    void this.loadTimeline(1, '');
  }

  private async loadTimeline(page: number, asOfStr: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.detLoading = false;
      this.detLoadingMore = false;
      return;
    }
    if (page === 1) {
      this.detLoading = true;
      this.detErrText = '';
    }
    this.detLoadingMore = page > 1;
    try {
      const data: TraceTimelineData = await fetchTraceTimeline(c, this.selectedId, page, asOfStr);
      if (data.head.id.length > 0) {
        this.detHead = data.head;
      }
      // 合并去重（快照边界可能跨页重复）
      const known: Set<string> = new Set<string>();
      for (const s of this.steps) {
        known.add(s.id);
      }
      for (const s of data.steps) {
        if (!known.has(s.id)) {
          this.steps.push(s);
        }
      }
      this.detPage = data.page;
      this.detTotalPages = data.totalPages;
      this.asOf = data.asOf.length > 0 ? data.asOf : asOfStr;
      this.detNotFound = false;
    } catch (e) {
      const err: Error = e as Error;
      if (err instanceof TraceHttpError && err.code === 404) {
        // 无此 trace / 无权限（Controller 不区分，反探测）→ 诚实态，不重试
        this.detNotFound = true;
        this.steps = [];
      } else {
        this.detErrText = describeAtError(t($r('app.string.at_trace_detail_fail')),
          err instanceof TraceHttpError ? err as Error : err);
      }
    } finally {
      this.detLoading = false;
      this.detLoadingMore = false;
    }
  }

  private loadMoreDetail(): void {
    if (this.detLoading || this.detLoadingMore || this.detPage >= this.detTotalPages) {
      return;
    }
    // 后续页必须复用返回的 as_of（快照时间戳；晚于当前时刻 → 400）
    void this.loadTimeline(this.detPage + 1, this.asOf);
  }

  private backToList(): void {
    this.view = 'list';
    this.selectedId = '';
    this.detLoading = false;
    this.detLoadingMore = false;
    this.refreshNow();
  }

  private stepsRows(): WaterfallRow[] {
    return waterfallRowsOf(this.steps);
  }

  // ───────────────────────── 单步（span）─────────────────────────

  private openSpan(step: TraceStep): void {
    if (!validSpanIdOf(step.id)) {
      return;
    }
    this.spanStepId = step.id;
    this.spanMetaLine = '';
    this.spanInputText = '';
    this.spanOutputText = '';
    this.spanMetaText = '';
    this.spanInputTrunc = false;
    this.spanOutputTrunc = false;
    this.spanMetaTrunc = false;
    this.spanErr = '';
    this.spanLoading = true;
    this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.spanGate, this.pageW >= BP_LG, (): void => { this.spanSheetBuilder() }
    )).then((id: number): void => {
      this.spanDialogId = id;
    }).catch((e: Error): void => {
      this.spanDialogId = -1;
    });
    void this.loadSpan();
  }

  private closeSpan(): void {
    if (this.spanDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.spanDialogId);
      this.spanDialogId = -1;
    }
    this.spanLoading = false;
  }

  private async loadSpan(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.spanStepId.length === 0) {
      this.spanLoading = false;
      return;
    }
    try {
      const span: TraceSpan = await fetchTraceSpan(c, this.selectedId, this.spanStepId);
      const iv: JsonView = jsonViewOf(span.input, SPAN_JSON_CAP);
      this.spanInputText = iv.text;
      this.spanInputTrunc = iv.truncated;
      const ov: JsonView = jsonViewOf(span.output, SPAN_JSON_CAP);
      this.spanOutputText = ov.text;
      this.spanOutputTrunc = ov.truncated;
      // 属性与用量合并成一个 JSON 块（metadata + usage）
      const metaRec: Record<string, Object> = {};
      if (span.metadata !== null) {
        metaRec['metadata'] = span.metadata;
      }
      if (span.usage !== null) {
        metaRec['usage'] = span.usage;
      }
      const hasMeta: boolean = Object.keys(metaRec).length > 0;
      const mv: JsonView = jsonViewOf(hasMeta ? metaRec : null, SPAN_JSON_CAP);
      this.spanMetaText = mv.text;
      this.spanMetaTrunc = mv.truncated;
      const parts: string[] = [];
      if (span.type.length > 0) {
        parts.push(span.type);
      }
      if (span.level.length > 0 && span.level !== 'DEFAULT') {
        parts.push(span.level);
      }
      if (span.model.length > 0) {
        parts.push(span.model);
      }
      if (span.tokens !== null) {
        parts.push(tf($r('app.string.at_trace_step_tokens'), span.tokens as number));
      }
      this.spanMetaLine = parts.join(' · ');
      this.spanErr = '';
    } catch (e) {
      const err: Error = e as Error;
      if (err instanceof TraceHttpError && err.code === 404) {
        this.spanErr = t($r('app.string.at_trace_span_fail_404'));
      } else {
        this.spanErr = describeAtError(t($r('app.string.at_trace_span_fail_other')),
          err instanceof TraceHttpError ? err as Error : err);
      }
    } finally {
      this.spanLoading = false;
    }
  }

  // ───────────────────────── 布局 ─────────────────────────

  // 门占位（503 未配置门 / 403 权限门，AuditPage gateCard 同款信息结构）
  @Builder
  gateCard(titleRes: Resource, descRes: Resource, icon: Resource, warn: boolean) {
    Column() {
      Row() {
        Image(icon)
          .width(18)
          .height(18)
          .fillColor(warn ? $r('app.color.status_warning') : $r('app.color.text_tertiary'))
        Text(t(titleRes))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 8 })
      }
      .alignItems(VerticalAlign.Center)
      Text(t(descRes))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 8 })
        .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(8)
  }

  // 过滤条：时间分段 + 刷新 + 团队 chips + Worker chips + 高级过滤（session / main_task）
  @Builder
  filterStrip() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        SegChips({
          labels: [
            $r('app.string.at_trace_range_1h'),
            $r('app.string.at_trace_range_24h'),
            $r('app.string.at_trace_range_7d')
          ],
          selectedIndex: this.hoursIndex(),
          isDark: this.isDark,
          onPick: (idx: number): void => {
            this.pickHours(idx);
          }
        })
        .layoutWeight(1)
        // 刷新为瞬时动作 → 真按钮（带按压态）；busy 沿用既有 .enabled 门
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Image($r('app.media.refresh_cw'))
            .width(16)
            .height(16)
            .fillColor(accentColor(this.isDark))
        }
        .width(30)
        .height(30)
        .padding(7)
        .borderRadius(15)
        .backgroundColor($r('app.color.card_bg'))
        .systemMaterial(new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.THIN, interactive: true }))
        .enabled(!this.loading && !this.loadingMore)
        .accessibilityText(t($r('app.string.at_trace_refresh_a11y')))
        .onClick((): void => {
          this.refreshNow();
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.teamOptions.length > 0) {
        this.chipRow(this.teamChipLabels(), this.teamOptions, this.team, (v: string): void => {
          this.pickTeam(v);
        })
      }
      if (this.workerCandidates().length > 0) {
        this.chipRow(this.workerChipLabels(), this.workerCandidates().map((w: WorkerInfo): string => w.name),
          this.worker, (v: string): void => {
            this.pickWorker(v);
          })
      }

      Row({ space: 8 }) {
        Text(t($r('app.string.at_trace_advanced')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
        Image($r('app.media.chevron_right'))
          .width(12)
          .height(12)
          .fillColor($r('app.color.text_tertiary'))
          .rotate({ angle: this.advancedOpen ? 90 : 0 })
      }
      .width('100%')
      .margin({ top: 4 })
      .onClick((): void => {
        this.toggleAdvanced();
      })

      if (this.advancedOpen) {
        Row({ space: 8 }) {
          TextInput({ placeholder: t($r('app.string.at_trace_session_ph')), text: $$this.sessionInput })
            .fontSize(14)
            .fontColor($r('app.color.input_text'))
            .placeholderColor($r('app.color.placeholder'))
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(18)
            .height(36)
            .layoutWeight(1)
            .caretColor(this.isDark ? this.theme.accentDark : this.theme.accent)
            .onSubmit((): void => {
              this.applyAdvanced();
            })
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(t($r('app.string.at_trace_query')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor(Color.White)
          }
          .height(36)
          .borderRadius(18)
          .padding({ left: 14, right: 14 })
          .backgroundColor(accentColor(this.isDark))
          .onClick((): void => {
            this.applyAdvanced();
          })
        }
        .width('100%')
      }
    }
    .width('100%')
    .margin({ bottom: 12 })
  }

  // chips 行（团队 / Worker 复用；values[i] 与 labels[i] 对齐，「全部」= '' 值）
  @Builder
  chipRow(labels: string[], values: string[], selected: string, onPick: (v: string) => void) {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(values, (v: string, idx: number) => {
          Text(labels[idx])
            .fontSize(UiTokens.fsCaption)
            .fontColor(v === selected ? Color.White : $r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 12, right: 12, top: 7, bottom: 7 })
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor(v === selected ? accentColor(this.isDark) : $r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line') })
            .onClick((): void => {
              onPick(v);
            })
        }, (v: string, idx: number): string => `chip_${idx}_${v}`)
      }
      .padding({ left: 1, right: 1 })
    }
    .width('100%')
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .align(Alignment.Start)
  }

  // 列表区：错误 banner / 加载 / 空态 / 行卡（行可点 → 详情瀑布）+ 加载更多 / 总数
  @Builder
  rowsSection() {
    Column() {
      if (this.errText.length > 0) {
        Text(this.errText)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .backgroundColor($r('app.color.danger_bg'))
          .borderRadius(8)
          .padding(10)
          .width('100%')
          .margin({ bottom: 8 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      if (this.loading && this.items.length === 0) {
        Row() {
          LoadingProgress()
            .width(18)
            .height(18)
            .color($r('app.color.text_tertiary'))
          Text(t($r('app.string.common_loading')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 8 })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 24, bottom: 24 })
      } else if (this.items.length === 0) {
        Text(t($r('app.string.at_trace_empty')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 24, bottom: 24 })
      } else {
        ForEach(this.items, (item: TraceSummaryItem): void => {
          TraceRowCard({
            item: item,
            isDark: this.isDark,
            onTap: (): void => {
              this.openTrace(item);
            }
          })
        }, (item: TraceSummaryItem): string => item.id)
        Row() {
          if (this.hasMore) {
            Button({ type: ButtonType.Normal, stateEffect: true }) {
              Text(this.loadingMore ? t($r('app.string.common_loading'))
                : t($r('app.string.at_trace_load_more')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
            }
            .height(30)
            .padding({ left: 16, right: 16 })
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor($r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line') })
            .enabled(!this.loadingMore)
            .accessibilityText(t($r('app.string.at_trace_load_more')))
            .onClick((): void => {
              this.loadMoreList();
            })
          } else {
            Text(tf($r('app.string.at_trace_list_total'), this.totalItems))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
          }
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 4, bottom: 8 })
      }
    }
    .width('100%')
  }

  // 详情头：返回列表 + name + 时间 / userId / session 尾号 + 快照时间 + 上游 trace
  @Builder
  detailHeader() {
    Column({ space: 6 }) {
      Row() {
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 4 }) {
            Image($r('app.media.chevron_right'))
              .width(14)
              .height(14)
              .fillColor($r('app.color.text_secondary'))
              .rotate({ angle: 180 })
            Text(t($r('app.string.common_back')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
          }
        }
        .height(30)
        .padding({ left: 12, right: 12 })
        .borderRadius(UiTokens.chipRadius)
        .backgroundColor($r('app.color.card_bg'))
        .border({ width: 1, color: $r('app.color.line') })
        .accessibilityText(t($r('app.string.common_back')))
        .onClick((): void => {
          this.backToList();
        })
        Text(this.detHead.name.length > 0 ? this.detHead.name
          : this.selectedId.substring(0, 12))
          .fontSize(UiTokens.fsBody)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 10 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 10 }) {
        if (this.detHead.timestamp.length > 0) {
          Text(traceTimeOf(this.detHead.timestamp))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
        }
        if (this.detHead.userId.length > 0) {
          Text(this.detHead.userId)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.detHead.sessionId.length > 0) {
          Text(sessionTailOf(this.detHead.sessionId))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.asOf.length > 0) {
        Text(tf($r('app.string.at_trace_snapshot_at'), traceTimeOf(this.asOf)))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .maxLines(1)
      }
      if (this.detHead.upstreamTraceId.length > 0) {
        Text(`${t($r('app.string.at_trace_upstream'))} ${this.detHead.upstreamTraceId}`)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 12 })
  }

  // 详情区：门态 / 错误 / 加载 / 空态 / 瀑布行（行可点 → 单步详情）+ 加载更多
  @Builder
  detailSection() {
    Column() {
      if (this.detNotFound) {
        this.gateCard($r('app.string.at_trace_notfound_title'), $r('app.string.at_trace_notfound_desc'),
          $r('app.media.triangle_alert'), true)
      } else if (this.detErrText.length > 0) {
        Text(this.detErrText)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .backgroundColor($r('app.color.danger_bg'))
          .borderRadius(8)
          .padding(10)
          .width('100%')
          .margin({ bottom: 8 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      if (this.detLoading) {
        Row() {
          LoadingProgress()
            .width(18)
            .height(18)
            .color($r('app.color.text_tertiary'))
          Text(t($r('app.string.common_loading')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 8 })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 24, bottom: 24 })
      } else if (this.steps.length === 0 && !this.detNotFound) {
        Text(t($r('app.string.at_trace_detail_empty')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 24, bottom: 24 })
      } else {
        ForEach(this.stepsRows(), (row: WaterfallRow): void => {
          WaterfallRowCard({
            row: row,
            isDark: this.isDark,
            onTap: (): void => {
              this.openSpan(row.step);
            }
          })
        }, (row: WaterfallRow): string => row.step.id)
        if (this.detPage > 0 && this.detPage < this.detTotalPages) {
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(this.detLoadingMore ? t($r('app.string.common_loading'))
              : t($r('app.string.at_trace_load_more')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
          }
          .height(30)
          .padding({ left: 16, right: 16 })
          .borderRadius(UiTokens.chipRadius)
          .backgroundColor($r('app.color.card_bg'))
          .border({ width: 1, color: $r('app.color.line') })
          .enabled(!this.detLoadingMore)
          .accessibilityText(t($r('app.string.at_trace_load_more')))
          .onClick((): void => {
            this.loadMoreDetail();
          })
        }
        Text(tf($r('app.string.at_trace_steps_loaded'), this.steps.length))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 4, bottom: 8 })
      }
    }
    .width('100%')
  }

  @Builder
  spanSheetBuilder() {
    DialogFrame({
      title: t($r('app.string.at_trace_span_title')),
      onClose: (): void => {
        this.closeSpan();
      },
      content: (): void => {
        this.spanBody();
      }
    })
  }

  @Builder
  spanBody() {
    SpanDetailBody({
      metaLine: this.spanMetaLine,
      inputText: this.spanInputText,
      outputText: this.spanOutputText,
      metaText: this.spanMetaText,
      inputTrunc: this.spanInputTrunc,
      outputTrunc: this.spanOutputTrunc,
      metaTrunc: this.spanMetaTrunc,
      isDark: this.isDark,
      loading: this.spanLoading,
      err: this.spanErr
    })
  }

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字，
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键
    Row() {
      Text(t($r('app.string.at_trace_title')))
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(56)
    .padding({ left: 80, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    HdsNavDestination() {
      Row() {
        if (this.conn === null || this.denied || this.notConfigured) {
          Column() {
            // 沉浸：首占位 = 栏体 106（让门卡不被标题栏带遮住）
            Column()
              .width('100%')
              .height(UiTokens.secondaryTopInset)
            if (this.conn === null) {
              Text(t($r('app.string.at_settings_no_conn')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .textAlign(TextAlign.Center)
            } else if (this.denied) {
              this.gateCard($r('app.string.at_trace_denied_title'), $r('app.string.at_trace_denied_desc'),
                $r('app.media.triangle_alert'), true)
            } else {
              this.gateCard($r('app.string.at_trace_no_config_title'), $r('app.string.at_trace_no_config_desc'),
                $r('app.media.triangle_alert'), true)
            }
          }
          .width(wideClampW(this.pageW))
          .height('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({
            left: UiTokens.pageHMargin,
            right: UiTokens.pageHMargin,
            bottom: UiTokens.secondaryEndInset
          })
          .backgroundColor($r('app.color.page_bg'))
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
        } else if (this.view === 'detail') {
          Scroll() {
            Column() {
              // 沉浸：内容从 y=0 起、滚到标题栏之下（平台 blur 罩住）；首占位 = 栏体 106
              Column()
                .width('100%')
                .height(UiTokens.secondaryTopInset)
              this.detailHeader()
              this.detailSection()
            }
            .width('100%')
            .constraintSize({ minHeight: '100%' })
          }
          .width('100%')
          .height('100%')
          .scrollBar(BarState.Auto)
          .align(Alignment.Top)
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
          .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 0,
            bottom: UiTokens.secondaryEndInset })
          .width(wideClampW(this.pageW))
        } else {
          Refresh({ refreshing: $$this.tracesRefreshing }) {
            Scroll() {
              Column() {
                // 沉浸：内容从 y=0 起、滚到标题栏之下（平台 blur 罩住）；首占位 = 栏体 106
                Column()
                  .width('100%')
                  .height(UiTokens.secondaryTopInset)
                this.filterStrip()
                this.rowsSection()
              }
              .width('100%')
              .constraintSize({ minHeight: '100%' })
            }
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Auto)
            .align(Alignment.Top)
            .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
            .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 0,
              bottom: UiTokens.secondaryEndInset })
          }
          .width(wideClampW(this.pageW))
          .height('100%')
          .onRefreshing((): void => {
            this.refreshNow();
            void this.fetchPage(false, false).then((): void => {
              this.tracesRefreshing = false;
            }).catch((): void => {
              this.tracesRefreshing = false;
            });
          })
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.page_bg'))
      .onAreaChange(this.onPageArea)
    }
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .customTransition((op: NavigationOperation, isEnter: boolean)
      : Array<NavDestinationTransition> | undefined => slideCoverTransition(op, isEnter,
        (v: string): void => { this.pageX = v; }))
    .translate({ x: this.pageX })
    .onBackPressed((): boolean => popSelfOnBack(this.stack))
    .titleBar({
      style: {
        // enableScrollEffect=false：只生效 originalStyle（滚动不插值变色）；GRADIENT_BLUR 直接生效模糊，
        // 内容滚过标题栏时被栏底模糊 + 主题色罩住（沉浸光感）
        scrollEffectOpts: {
          enableScrollEffect: false,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        blurStrategy: BlurStrategy.ENABLE,
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            // 蒙层外扩必须落在生效态（enableScrollEffect=false → 只有 originalStyle 生效），
            // 否则平台默认外扩 32 会在栏底留中性灰带
            maskExtraHeight: 0.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        },
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.ADAPTIVE,
          materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
        },
        scrollEffectStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        },
      },
      content: {
        stackBuilder: (): void => {
          this.customTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
