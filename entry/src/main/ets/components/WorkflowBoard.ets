/*
 * 工作流看板（共享组件）—— 对齐 Web 工作台 WorkflowBoard（WorkflowBoard.tsx）。
 * 宿主：底部「工作流」页签（active 门控轮询；highlightRunId 定位项目，
 * 聊天「工作流进行中」卡经深链总线切到本页签并置位）。UI 与行为单一实现。
 *
 * 两种视图（页签栏切换；项目列表 / 项目卡片已退役）：
 *   看板      —— 8 列（待处理/已分配/进行中/已完成/失败/受阻/已取消/未知），
 *                列映射 boardColumnOf 与 Web 看板同源；三档断点按容器宽（Web BoardView 同口径，
 *                full-bleed 不钳内容宽）：W<500 纵堆列（列内卡横滚 165vp）/ 500–950 双列网格
 *                （卡区纵滚限高 40vh·320）/ ≥950 三列网格（30vh·260）；
 *                任务卡标题点看任务详情、× 取消（非终态）；默认视图
 *   拓扑      —— 左项目轨道 + 右 DAG 画布（Canvas 2D）+ 干预 + 中断/loop + 事件流
 * 排序（时间新→旧 / 旧→新 / 状态 / 名称）作用于拓扑轨道（看板列内序恒为项目 ts 新→旧）；
 * 15s 轮询（active 门控）+ 手动刷新。
 * 详情宿主共用 WfProjectDetail（拓扑 + 干预，单一实现）：
 *   · 宽屏（≥BP_2COL，非分栏）页签内拓扑 = master-detail 恒显（左项目轨道 + 右详情，
 *     页内双栏非窗口；右栏取选中有效项目，否则回落首个有任务项目——Web topoEvent 同口径）
 *   · 窄屏拓扑 = 轨道前置列表（点行 → push 'wfproject' 窗口钻取，Web drill-in 语义）；
 *     窄屏 = push 'wfproject' 窗口（堆叠）；标题栏返回 / 系统返回键 / 侧滑 = pop（销毁）
 *   · 分栏（横屏宽屏平台 Split）= 本组件只作左栏，点项目 swapRoute
 *     到右栏 'wfproject' 二级页（换项目右栏就地替换；切回看板视图关右栏）
 * 两视图按钮切换统一走 onBoardView（决策 = WfViewSwitch 纯状态机，同段 no-op，
 * 对齐 Web Segmented 语义，五条行为契约注释在状态机文件内），
 * 开详情统一走 openDetail（窄屏窗口 / 宽屏双栏 / 分栏右栏三分支唯一入口）。
 *
 * 入参：active（页签激活门控轮询）+ highlightRunId（非空则定位到该项目：切拓扑视图
 * + 选中该项目——宽屏 master-detail 右栏显示该项目详情、窄屏轨道行选中可点钻取，
 * 不自动开详情；消费一次后不复位，重复深链同一项目不重复定位）
 * + stack（导航栈，分栏下推右栏用）
 * + inSplit（是否平台分栏，Index 按窗口宽高判定后传入）。
 *
 * 降级：正源 404（未部署）/ 401（token 无效）/ 网络错误 → 顶部横幅；
 * 降级到 Matrix 房间扫描时 load.source === 'rooms' → 琥珀提示横幅。
 *
 * 行为保持拆分：本文件只保留组件壳——对外 props（active/highlightRunId/
 * scroller/stack/inSplit）签名不变、@State 唯一事实源、CONN_STORE_EVENT 监听/退订、
 * 视图记忆（WfViewMem）、onActiveChange 轮询门控、在途槽 inFlight、首聚合状态机（aggGate/
 * settleAgg/180s 预算/3s 重试）、深链 applyHighlight、开详情三分支 openDetail、
 * 任务详情窗口栅栏（openCustomDialog + SheetGate + closeCustomDialog）、取消弹窗
 * （WfTaskCancelDialog）与 build() 滚动/刷新/页签装配。纯逻辑迁 services/workflow-board/
 * wfBoardCore（排序/列聚合/形态/详情落点/聚合决策/深链目标/打开分支/取消门/页签几何）、
 * 文案迁 wfBoardText；展示分区迁 components/workflow-board/（顶部工具条+降级横幅、看板列、
 * 项目轨道、宽屏双栏）。行为保持对照见 scripts/selftest/10-panels-split.mjs。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { TopFadeMask, topFadeOpacityOf } from './immersive/TopFade';
import { areaWidthOf, wideClampW, BP_LG, BP_2COL, CONTENT_MAX } from '../theme/Breakpoints';
import { CONN_STORE_EVENT, ChatRoomParam, WfProjectParam } from '../services/AppEvents';
import { AtPoller } from '../services/AtPoller';
import { pushRoute, swapRoute } from '../services/NavPush';
import { rememberPage } from '../services/LastPage';
import { loadWfViewMem, wfViewMem, rememberWfView, rememberWfRailW, WfViewMem } from '../services/WfViewMem';
import {
  WF_VIEW_BOARD, WF_VIEW_TOPO,
  isWfDetailView, WfViewEnv, WfViewAction, resolveWfViewAction,
  WF_ACT_NOOP, WF_ACT_SWITCH_LEFT, WF_ACT_SWAP_RIGHT, WF_ACT_POP_RIGHT, WF_ACT_SHOW_DETAIL
} from '../services/WfViewSwitch';
import { t } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { SheetGate, moduleDialogOptions } from './SheetGate';
import { SheetDiag } from './SheetDiag';
import { wfNodeLabel } from './WfPanelsCommon';
import { WfTaskDetailSheet, WfTaskCancelDialog } from './WfPanelsTaskSheet';
import { TaskSheetRef } from './WfProjectDetail';
import {
  WfNode,
  WorkflowEvent,
  fetchWorkflowProjects,
  invalidateWorkflowCache
} from '../services/AtWorkflow';
import { hostContext } from '../services/HostContext';
import { WfBoardTopBar } from './workflow-board/WfBoardTopBar';
import { WfBoardColumns } from './workflow-board/WfBoardColumns';
import { WfBoardRail, RailDataSource } from './workflow-board/WfBoardRail';
import { WfBoardDetailPanes } from './workflow-board/WfBoardDetailPanes';
import {
  AggDecision,
  LEFT_RAIL_W,
  RAIL_MIN_W,
  RAIL_MAX_W,
  aggGateOf,
  applyHighlightEventOf,
  cancelTaskIdOf,
  detailRunIdOf,
  eventOfRunOf,
  openDetailModeOf,
  railWidthOf,
  rightSlotOf,
  selectedEventOf,
  settleAggDecisionOf,
  sortedEventsOf,
  syncTargetOf,
  tabChipWOf,
  tabGapOf,
  tabIndexOf,
  tabRowGapOf,
  tabsContentWOf,
  taskRoomIdOf,
  viewOfMemoryOf
} from '../services/workflow-board/wfBoardCore';
import { aggEmptyTextOf } from '../services/workflow-board/wfBoardText';

// 兜底轮询周期 15s→30s 降频（G 波次频度收敛：工作流事件 AtLive/SSE 为主路，轮询只兜底）
const POLL_MS: number = 30000;

// 视图名单一来源在 WfViewSwitch（状态机判详情视图用）；此处保留同名 const 兼容全部既有引用
const VIEW_BOARD: string = WF_VIEW_BOARD;
const VIEW_TOPO: string = WF_VIEW_TOPO;

// 两个视图页签（看板为默认与高频首位，拓扑其次）：Tabs onChange 的 index → view 映射
const TAB_VIEWS: string[] = [VIEW_BOARD, VIEW_TOPO];

@Component
export struct WorkflowBoard {
  // 页签激活门控：非激活态停轮询（切回时重取一次并恢复轮询）
  @Prop @Watch('onActiveChange') active: boolean = true;
  // 聊天「工作流进行中」深链定位（非空 → 切拓扑视图 + 选中该项目——宽屏右栏显详情、
  // 窄屏轨道行选中可钻取；不自动开详情；只消费一次）
  @Prop @Watch('onHighlightChange') highlightRunId: string = '';
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State pageW: number = 0;
  // 顶部渐变遮罩透明度：内容滚进沉浸标题栏区时 0→1（updateTopFade 量化写）
  @State topFade: number = 0;
  // List 视口高（看板 grid 档卡区限高 = 视口比例同 Web 40vh/30vh 口径）
  @State pageH: number = 0;
  // 宽屏 master-detail 左轨宽（拖拽条调宽，clamp 220–520；落盘走 WfViewMem）
  @State railW: number = LEFT_RAIL_W;
  // 滚动器由 Index 传入：标题栏滚动联动（bindToScrollable）绑定同一个 Scroller，
  // 与其余三个页签同款（List 接管滚动，页签外层不再套 Scroll）
  scroller: Scroller = new Scroller();
  // 导航栈由 Index 传入：分栏下点项目 swapRoute 到右栏 'wfproject'
  stack: NavPathStack = new NavPathStack();
  // 是否平台分栏（Index 按窗口宽高判定）：分栏下详情去右栏，本组件不钻取
  inSplit: boolean = false;

  @State conn: AtConnection | null = null;
  @State view: string = VIEW_BOARD;
  // 排序变化 → 轨道数据源同步（LazyForEach 重载）
  @State @Watch('railSync') sortBy: string = 'time_desc';
  @State events: WorkflowEvent[] = [];
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State apiOk: boolean = true;
  @State failReason: string = '';
  @State failDetail: string = '';
  @State fromRooms: boolean = false;
  @State selected: string = '';
  // 首聚合态（Web 同语义：正源健康且 events 空 → 3s 自动重试 ≤180s；超时停等手动刷新再武装）
  @State aggPhase: string = 'idle';
  // 看板视图任务芯片的任务详情半模态（详情体内的任务格/节点由 WfProjectDetail 自持）：
  // 节点绑定半模态在 NavDestination 子树内会被框架立即关闭，改窗口级对话框；
  // gate 实例保留仅取日志标签
  @State taskRef: TaskSheetRef = new TaskSheetRef();
  // 已消费过的深链目标：同一项目重复深链不重复定位，新目标仍可再次触发
  private consumedHighlight: string = '';
  private highlightDone: boolean = false;
  // 兜底轮询（AtPoller 化：失败退避 + 前后台门控；在飞去重 load 内已有）
  private poller: AtPoller | null = null;
  // 首聚合：180s 预算起点 + 3s 重试 timer + 在飞去重标志
  private aggStart: number = 0;
  private aggTimerId: number = -1;
  private inFlight: boolean = false;
  private taskGate: SheetGate = new SheetGate('wf.board.task');
  // 对话框 id（openCustomDialog 返回值，closeCustomDialog 用；-1 = 未打开）
  private taskDialogId: number = -1;
  // 看板卡 × 取消弹窗（builder 参数不支持动态刷新，每次打开新建 controller）
  private cancelCtrl: CustomDialogController | null = null;
  // 拓扑轨道 LazyForEach 数据源 + 滚动器（长列表虚拟化 cachedCount 3）
  private railData: RailDataSource = new RailDataSource();
  private railScroller: Scroller = new Scroller();

  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
  };
  private themeListener: ThemeListener | null = null;

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
    const h: number = typeof now.height === 'number' ? now.height as number : 0;
    if (h > 0 && Math.abs(h - this.pageH) > 0.5) {
      this.pageH = h;
    }
  };

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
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
    // 视图记忆（插件 wfView / wfTopo 口径：「点开过的状态」要记住）——落回上次的视图与选中项目
    void loadWfViewMem(ctx).then((): void => {
      const m: WfViewMem = wfViewMem();
      if (m.view.length > 0) {
        // 记忆可能残留已退役视图（list/card）→ 回落看板，view 必须始终在页签名单内
        this.view = viewOfMemoryOf(m.view, TAB_VIEWS, VIEW_BOARD);
      }
      if (m.runId.length > 0) {
        this.selected = m.runId;
      }
      this.railW = railWidthOf(m.railW, RAIL_MIN_W, RAIL_MAX_W, this.railW);
    });
    if (this.active) {
      this.engage();
    }
  }

  // 激活门控：激活 → 重取一次 + 起轮询；失活 → 停轮询（切回再恢复，避免后台空转）
  private onActiveChange(): void {
    if (this.active) {
      this.engage();
    } else {
      this.stopPolling();
    }
  }

  // 深链定位：新目标（与已消费的不同）→ 重取一次；load 内 applyHighlight 完成定位
  private onHighlightChange(): void {
    if (this.highlightRunId.length > 0 && this.highlightRunId !== this.consumedHighlight) {
      void this.load(false);
    }
  }

  private engage(): void {
    void this.reload();
    this.startPolling();
  }

  aboutToDisappear(): void {
    this.stopPolling();
    this.clearAggTimer();
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private startPolling(): void {
    this.stopPolling();
    this.poller = new AtPoller((): Promise<boolean> => {
      return this.load(false);
    }, POLL_MS);
    this.poller.start();
  }

  private stopPolling(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    void this.load(false);
  }

  // 返回值喂 AtPoller 退避：守卫/在飞去重跳过 true；apiOk=false（端点失败）计失败 false
  private async load(force: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.loading = false;
      this.refreshing = false;
      this.events = [];
      return true;
    }
    // 在飞去重：首聚合 3s 重试 timer 与 30s 轮询合并进同一在飞请求（Web fetchWorkflowProjects 同语义）
    if (this.inFlight) {
      return true;
    }
    this.inFlight = true;
    if (force) {
      this.refreshing = true;
    } else if (this.events.length === 0) {
      this.loading = true;
    }
    let ok: boolean = true;
    try {
      const r = await fetchWorkflowProjects(c, force);
      ok = r.apiOk;
      this.apiOk = r.apiOk;
      this.failReason = r.failReason;
      this.failDetail = r.failDetail.length > 160 ? r.failDetail.slice(0, 160) : r.failDetail;
      this.fromRooms = r.source === 'legacy';
      if (r.apiOk) {
        this.events = r.events;
        this.railSync();
      }
      this.applyHighlight();
      // 选中项目刷新后消失 → 清选中，避免详情停在空上回不去
      if (this.selected.length > 0 && this.selectedEvent() === null) {
        this.selected = '';
      }
      this.syncDetailSelected();
    } finally {
      this.loading = false;
      this.refreshing = false;
      this.inFlight = false;
      this.settleAgg(force);
    }
    return ok;
  }

  // ---------- 首聚合状态机（Web WorkflowBoard 同语义） ----------
  // 正源健康（连接在 + apiOk + 非房间扫描降级）且 events 空 → 'aggregating'：
  // 3s 自动重试（非 force，30s 缓存过期后自然穿透后端，与 15s 轮询经在飞去重合并），
  // 预算 180s；超时仍空 → 'timeout'：停自动重试，手动刷新 load(true) 再武装（重置预算）；
  // 数据到达或正源降级 → 'idle'：恢复原渲染。已有内容期间从不触发（gate 要求空）。
  private aggGate(): boolean {
    return aggGateOf(this.conn !== null, this.apiOk, this.fromRooms, this.events.length);
  }

  private clearAggTimer(): void {
    if (this.aggTimerId >= 0) {
      clearTimeout(this.aggTimerId);
      this.aggTimerId = -1;
    }
  }

  private settleAgg(force: boolean): void {
    const d: AggDecision = settleAggDecisionOf(this.aggPhase, force, this.aggGate(), Date.now(), this.aggStart);
    if (d.phase !== this.aggPhase) {
      this.aggPhase = d.phase;
    }
    this.aggStart = d.start;
    if (!d.armTimer) {
      this.clearAggTimer();
      return;
    }
    this.clearAggTimer();
    this.aggTimerId = setTimeout((): void => {
      void this.load(false);
    }, 3000);
  }

  // 聊天入口定位（列表视图退役后的等价语义）：切拓扑视图 + 选中该项目——
  // 宽屏 master-detail 右栏直接显示该项目详情、窄屏轨道行选中可点钻取；不自动开详情
  //（行瞬时高亮 / 滚动到行机制随列表行退役）。本次 load 只执行一次，新深链目标由 Watch 再触发。
  private applyHighlight(): void {
    const ev: WorkflowEvent | null = applyHighlightEventOf(this.highlightDone, this.highlightRunId, this.events);
    if (ev === null) {
      return;
    }
    this.highlightDone = true;
    this.consumedHighlight = this.highlightRunId;
    this.view = VIEW_TOPO;
    this.selected = ev.runId;
    this.rememberView();
  }

  // 右栏详情页入参（路由名 + 基本类型字段 = pushRoute 判重键的同一口径）
  private wfProjectParam(runId: string, view: string): WfProjectParam {
    const p: WfProjectParam = { stack: this.stack, runId: runId, view: view };
    return p;
  }

  // 开详情统一入口（行点击 / 聊天深链共用，三分支唯一出口）：
  //  · 分栏：swapRoute 到右栏（换项目就地换窗，不叠两层、不做 pop+push 的「旧的先滑走」观感）；
  //  · 宽屏（非分栏）：页内双栏（Web master-detail 形态，不是窗口）；
  //  · 窄屏：push 'wfproject' 窗口（堆叠，带同目标判重）——
  //    标题栏返回 / 系统返回键 / 侧滑 = pop（销毁），与全部二级页同一窗口模型。
  // 深链路径 Index 先 stack.clear() 再置位，窄屏此处必然栈空，pushRoute 不会叠窗。
  private openDetail(ev: WorkflowEvent, view: string): void {
    this.selected = ev.runId;
    this.view = view;
    this.rememberView();
    const p: WfProjectParam = this.wfProjectParam(ev.runId, view);
    // 分栏下切走页签再切回来要能放回这个项目详情（含当前视图形态）
    rememberPage(2, 'wfproject', ev.runId, view);
    // 宽屏（非分栏）master-detail 恒显：上面已置 selected/view，双栏自动跟上，无附加标志
    const mode: string = openDetailModeOf(this.inSplit, this.wide());
    if (mode === 'swap') {
      swapRoute(this.stack, 'wfproject', p);
    } else if (mode === 'push') {
      pushRoute(this.stack, 'wfproject', p);
    }
  }

  private wide(): boolean {
    return this.pageW >= BP_2COL;
  }

  // 详情视图判据单一来源 = WfViewSwitch.isWfDetailView（状态机同判据）
  private isDetailView(): boolean {
    return isWfDetailView(this.view);
  }

  private selectedEvent(): WorkflowEvent | null {
    return selectedEventOf(this.events, this.selected);
  }

  // 右栏（详情）实际展示的项目：选中有效 → 选中，否则回落首个有任务的项目
  private detailRunId(): string {
    return detailRunIdOf(this.selected, this.events);
  }

  // 宽屏（非分栏）master-detail 恒显：左栏选中与右栏详情保持同步——
  // 选中项刷新后消失时 load 先清 selected，再在此同步到回落项目（右栏始终落在真实项目上）
  private syncDetailSelected(): void {
    const eff: string = syncTargetOf(this.inSplit, this.wide(), this.isDetailView(), this.selected, this.events);
    if (eff.length > 0 && this.selected !== eff) {
      this.selected = eff;
      this.rememberView();
    }
  }

  private rememberView(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    rememberWfView(ctx, this.view, this.selected);
  }

  // 看板卡 × 取消（Web BoardCard 同门：node.id 非空 && 非终态；failed 可取消——幂等收敛）
  private openCancelOf(runId: string, node: WfNode): void {
    const taskId: string = cancelTaskIdOf(node);
    if (taskId.length === 0) {
      return;
    }
    const ev: WorkflowEvent | null = eventOfRunOf(this.events, runId);
    if (ev === null) {
      return;
    }
    this.cancelCtrl = new CustomDialogController({
      builder: WfTaskCancelDialog({
        runId: runId,
        taskId: taskId,
        title: wfNodeLabel(node),
        conn: this.conn,
        onDone: (): void => {
          this.cancelCtrl = null;
          void this.load(true);
        }
      }),
      customStyle: false,
      alignment: DialogAlignment.Center
    });
    this.cancelCtrl.open();
  }

  // 看板视图任务芯片 / 详情半模态变更成功后：失效缓存 + 强制重取
  private afterAction(): void {
    invalidateWorkflowCache();
    void this.load(true);
  }

  private openTaskSheet(ev: WorkflowEvent, taskId: string): void {
    if (taskId.length === 0) {
      return;
    }
    this.taskRef.runId = ev.runId;
    this.taskRef.taskId = taskId;
    this.taskRef.ev = ev;
    // WfTaskDetailSheet 自带 DialogFrame
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.taskGate, this.pageW >= BP_LG, (): void => { this.taskSheetBuilder(); }
    )).then((id: number): void => {
      this.taskDialogId = id;
      SheetDiag.log('dlg-opened', `wf.board.task id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'wf.board.task');
    });
  }

  /** 「进入任务群」：任务详情半模态的 roomId → chatroom 页（本组件持导航栈 = 根页 Index 的
   * 同一 NavPathStack，故直接 swapRoute；无栈的组件靠 onOpenRoom props 上传到这里）。
   * 记忆口径与 ChatPane.openRoom 一致：分栏下切走页签再切回来能放回该房间（services/LastPage）。 */
  private openTaskRoom(roomId: string): void {
    const rid: string = taskRoomIdOf(roomId);
    if (rid.length === 0) {
      return;
    }
    const param: ChatRoomParam = { stack: this.stack, roomId: rid, jumpEventId: '' };
    rememberPage(1, 'chatroom', rid);
    // 换窗语义同 ChatPane：新房间覆盖进来、转场后删旧房间页（聊天房间家族栈中只留一份）
    swapRoute(this.stack, 'chatroom', param);
  }

  // ---------- 构建 ----------

  // 页签栏 chip（fsSecondary / 高 44 触热区 / 圆角 22 / 激活 accentColor 白字 / 未激活 text_primary_strong）。
  // 激活态单向读 this.view（唯一事实源），chip 自身无用户可变的内部状态。
  // 等宽 + 页签间距：宽度由 tabChipW() 按页签栏内容区口径均分（2 宽 + 1 隙 = 满铺，
  // 窄屏手机竖屏下两枚合计不超屏），首帧 pageW 未测量时回退 76vp。
  @Builder
  tabChip(idx: number, label: string) {
    Row() {
      Text(label)
        .fontSize(UiTokens.fsSecondary)
        .fontColor(this.view === TAB_VIEWS[idx] ? Color.White : $r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width(this.tabChipW())
    .margin({ left: idx === 0 ? 0 : this.tabGap() })
    .height(44)
    .borderRadius(22)
    .justifyContent(FlexAlign.Center)
    // 沉浸玻璃近似：systemMaterial 仅在标题栏/TabBar 等受限范围生效（GlassCard.ets 口径），
    // 内容区按钮走仓库平台属性兜底 = 薄模糊 + 半透明 card_glass；激活态主题实色（不透明，模糊不可见）
    .backgroundBlurStyle(BlurStyle.Thin)
    .backgroundColor(this.view === TAB_VIEWS[idx] ? accentColor(this.isDark) : $r('app.color.card_glass'))
  }

  // ---------- 视图切换 = 原生 Tabs（点击崩溃根修） ----------
  // 旧实现视图按钮是 Toggle({ isOn: this.view === X })：内部 on/off 态用户可变、与 @State view
  // 双源——点当前激活 chip 会把内部态翻成 OFF，onChange(false) 被 if(on) 分支吞掉，状态机从不执行、
  // @State 也不写回，高亮与真实视图脱节；快速连点时 isOn 属性重放到被用户翻过的内部态，即异常路径。
  // 现在：页签 index 单向派生自 this.view（index 参数在属性变化时跳到对应页，openDetail / 深链 /
  // 记忆恢复等外部写 view 后页签自动跟上，无需额外同步）；页签切换只经 onChange → onBoardView
  //（状态机幂等：点当前页 = NOOP），无双源。
  // 页签收敛为看板 + 拓扑（项目列表 / 项目卡片退役）；顺序 = 使用频率（看板为默认视图居首）。
  // height('auto') = 内容自适应高（官方口径：tabBar + 分隔线 + TabContent 高），视图体留在外层 List
  // 滚动流内：List 仍是唯一滚动容器（标题栏联动口径不变）；TabContent 默认懒加载。
  @Builder
  viewTabs() {
    Tabs({ index: this.tabIndexOf() }) {
      TabContent() {
        this.boardBody()
      }
      .tabBar(this.tabChip(0, t($r('app.string.at_wf_view_board'))))
      TabContent() {
        this.detailBody()
      }
      .tabBar(this.tabChip(1, t($r('app.string.at_wf_view_topo'))))
    }
    // 只走点击切换（与 Index / ChatRoomPane 的 Tabs 同口径）；barHeight 44 = chip 本体 44 触热区
    .scrollable(false)
    .barHeight(44)
    .barMode(BarMode.Scrollable, {
      margin: UiTokens.pageHMargin,
      nonScrollableLayoutStyle: LayoutStyle.ALWAYS_CENTER
    })
    .onChange((idx: number): void => {
      this.onBoardView(TAB_VIEWS[idx]);
    })
    .width('100%')
    .height('auto')
  }

  // 看板视图体（内容与重构前 narrowBody 的看板分支同构）
  @Builder
  boardBody() {
    Stack() {
      Column() {
        WfBoardColumns({
          events: this.events,
          pageW: this.pageW,
          pageH: this.pageH,
          onTaskTap: (ev: WorkflowEvent, taskId: string): void => {
            this.openTaskSheet(ev, taskId);
          },
          onCancel: (runId: string, node: WfNode): void => {
            this.openCancelOf(runId, node);
          }
        })
      }
      // 看板 = 全宽不钳 840（Web board 容器 full-bleed 口径）
      .width('100%')
      .padding({ top: this.tabRowGap(), bottom: 20 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
  }

  // 拓扑视图体（宽屏 master-detail 双栏 / 窄屏轨道钻取前置列表）
  @Builder
  detailBody() {
    if (this.wide()) {
      // 宽屏（非分栏）master-detail：内容自适应（height auto）Tabs 内百分比高无法解析，
      // 用 List 视口高 pageH 给显式高（cardAreaH 同口径，未就绪兜 800）；双栏内滚各自不变
      Column() {
        WfBoardDetailPanes({
          railW: this.railW,
          events: this.events,
          selected: this.selected,
          view: this.view,
          conn: this.conn,
          isDark: this.isDark,
          pageW: this.pageW,
          railData: this.railData,
          railScroller: this.railScroller,
          onRailCommit: (w: number): void => {
            const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
            rememberWfRailW(ctx, w);
          },
          onChanged: (): void => {
            void this.load(true);
          },
          onOpenRoom: (roomId: string): void => {
            this.openTaskRoom(roomId);
          },
          onOpenDetail: (ev: WorkflowEvent): void => {
            this.openDetail(ev, this.view);
          }
        })
      }
      .width('100%')
      .height(this.pageH > 0 ? this.pageH : 800)
    } else {
      // 窄屏详情 = 轨道前置列表（点行 → push 'wfproject' 窗口钻取）
      // 看板改卡片平铺、由外层 List 统一滚动：嵌套 List 会让滚动发生在内层，
      // HdsNavigation 标题栏 bindToScrollable 绑的是外层 scroller → 标题永不收缩。
      // 平铺后页面正常滚动、标题栏随滚联动，列表尾部占位也在外层统一处理。
      Column() {
        WfBoardRail({
          wide: false,
          events: this.events,
          sortBy: this.sortBy,
          selected: this.selected,
          railData: this.railData,
          railScroller: this.railScroller,
          onOpen: (ev: WorkflowEvent): void => {
            this.openDetail(ev, this.view);
          }
        })
      }
      .width(wideClampW(this.pageW))
      .padding({ top: this.tabRowGap() })
      .alignItems(HorizontalAlign.Start)
    }
  }

  // 视图切换统一入口（两个 chip 共用）：决策 = WfViewSwitch.resolveWfViewAction 纯状态机
  //（五条行为契约 + Web 先例逐条注释在该文件内）；此处为纯执行器，按 action.kind 落副作用。
  private onBoardView(v: string): void {
    const env: WfViewEnv = new WfViewEnv();
    env.isSplit = this.inSplit;
    env.isWide = this.wide();
    env.slot = this.rightSlotOf();
    env.detailRunId = this.detailRunId();
    const action: WfViewAction = resolveWfViewAction(this.view, v, env);
    if (action.kind === WF_ACT_NOOP) {
      return;
    }
    this.view = v;
    this.rememberView();
    if (action.kind === WF_ACT_SWITCH_LEFT) {
      return;
    }
    if (action.kind === WF_ACT_POP_RIGHT) {
      this.stack.pop();
      return;
    }
    // swap-right / show-detail：选中落到详情项目 + 记忆页（宽屏双栏自动跟上，分栏再 swapRoute）
    this.selected = action.runId;
    this.rememberView();
    rememberPage(2, 'wfproject', action.runId, v);
    if (action.kind === WF_ACT_SWAP_RIGHT) {
      swapRoute(this.stack, 'wfproject', this.wfProjectParam(action.runId, v));
    }
  }

  // 当前视图 → 页签序号（index 参数在组件属性变化时跳转到对应页：openDetail / 深链 / 记忆恢复等
  // 外部写 this.view 后页签栏自动跟上；点当前页经状态机幂等 NOOP，无需 TabsController 回写）
  private tabIndexOf(): number {
    return tabIndexOf(this.view, TAB_VIEWS);
  }

  // ---------- 页签两档间距（手机 12/16 平板 16/24 = level6/8、level8/12 口径） ----------
  // chip 横向间距：手机 12 / 平板 16（wide() = BP_2COL 口径）
  private tabGap(): number {
    return tabGapOf(this.wide());
  }
  // 页签行 → 内容纵向间距：手机 16 / 平板 24（boardBody / detailBody 顶边共用）
  private tabRowGap(): number {
    return tabRowGapOf(this.wide());
  }
  // 页签栏内容区宽 = 页签所在 ListItem 口径（看板全宽 / 其余 wideClampW）减页签栏左右 margin
  private tabsContentW(): number {
    return tabsContentWOf(this.view, VIEW_BOARD, this.pageW, UiTokens.pageHMargin, BP_LG, CONTENT_MAX);
  }
  // 等宽 chip =（内容区宽 − 页签间距）/ 2；首帧 pageW 未测量回退 76
  private tabChipW(): number {
    return tabChipWOf(this.tabsContentW(), this.tabGap());
  }
  // 顶部渐变遮罩透明度：List 距顶绝对偏移 / 标题栏安全区高，0（顶）→ 1（滚满）；
  // 量化 0.01 且变化 <0.005 不写，避免逐帧 @State 触发重渲染
  private updateTopFade(): void {
    const y: number = this.scroller.currentOffset().yOffset;
    const q: number = Math.round(topFadeOpacityOf(y) * 100) / 100;
    if (Math.abs(q - this.topFade) >= 0.005) {
      this.topFade = q;
    }
  }

  // 右栏栈顶层路径名（'wfproject' / 'none' 两值，供状态机 env.slot 判 ③ pop 分支）
  private rightSlotOf(): string {
    return rightSlotOf(this.stack.getAllPathName());
  }

  // 轨道数据源同步（load 数据落定 / sortBy @Watch → LazyForEach 全量重载）
  private railSync(): void {
    this.railData.reload(sortedEventsOf(this.events, this.sortBy));
  }

  // 空态文案两分（timeout 手动重试 / 常规空；aggregating 态走 build 内 spinner 分支）
  @Builder
  aggEmptyText() {
    Text(aggEmptyTextOf(this.aggPhase))
      .fontSize(UiTokens.fsSecondary)
      .fontColor($r('app.color.text_tertiary'))
      .width(wideClampW(this.pageW))
      .textAlign(TextAlign.Center)
      .padding({ top: 60 })
  }

  build() {
    // 滚动与占位走平台标准 List>ListItem（其余三个页签同款，既定口径）：
    // 首项空占位用实盒高度而非 padding —— 内容可滚到标题栏之下，沉浸与渐变模糊生效前提。
    // scroller 由 Index 传入，标题栏滚动联动（bindToScrollable）与页签统一。
    // 下拉刷新复用 load(force)：$$ 绑定 this.refreshing（标题栏刷新按钮同态显示载入），
    // load 完成在 finally 回写收尾
    // Stack 叠顶部渐变遮罩：内容滚进标题栏区渐隐（ChatPane 渐变尾同口径）
    Stack({ alignContent: Alignment.Top }) {
      Refresh({ refreshing: $$this.refreshing }) {
        List({ scroller: this.scroller }) {
          ListItem() {
            Column().width('100%').height(UiTokens.topInset)
          }
          if (this.conn === null) {
            ListItem() {
              Column() {
                Text(t($r('app.string.at_settings_no_conn')))
                  .fontSize(UiTokens.fsSecondary)
                  .fontColor($r('app.color.text_secondary'))
                  .padding(20)
                  .textAlign(TextAlign.Center)
              }
              .width(wideClampW(this.pageW))
              .padding({ top: 80 })
            }
          } else {
            ListItem() {
              Column() {
                WfBoardTopBar({
                  eventsCount: this.events.length,
                  refreshing: this.refreshing,
                  sortBy: this.sortBy,
                  apiOk: this.apiOk,
                  loading: this.loading,
                  fromRooms: this.fromRooms,
                  failReason: this.failReason,
                  failDetail: this.failDetail,
                  onSort: (key: string): void => {
                    this.sortBy = key;
                  },
                  onRefresh: (): void => {
                    void this.load(true);
                  }
                })
              }
              .width(wideClampW(this.pageW))
            }
            if (this.loading) {
              ListItem() {
                Text(t($r('app.string.common_loading')))
                  .fontSize(UiTokens.fsSecondary)
                  .fontColor($r('app.color.text_tertiary'))
                  .width(wideClampW(this.pageW))
                  .textAlign(TextAlign.Center)
                  .padding({ top: 60 })
              }
            } else if (this.apiOk && this.events.length === 0) {
              // 首聚合三态（Web 同结构）：aggregating → spinner+文案；timeout/常规空 → 文案行
              ListItem() {
                if (this.aggGate() && this.aggPhase === 'aggregating') {
                  Column() {
                    LoadingProgress()
                      .width(32)
                      .height(32)
                    Text(t($r('app.string.at_wf_agg_running')))
                      .fontSize(UiTokens.fsSecondary)
                      .fontColor($r('app.color.text_secondary'))
                  }
                  .width('100%')
                  .alignItems(HorizontalAlign.Center)
                  .justifyContent(FlexAlign.Center)
                  .padding({ top: 64, bottom: 64 })
                } else {
                  this.aggEmptyText()
                }
              }
            } else {
              // 视图体统一走页签栏（Tabs，点击崩溃根修见 viewTabs 注释）：两 TabContent 对应
              // 看板/拓扑，List 仍是唯一外层滚动容器；宽屏拓扑的页签体内
              // wideDetailPanes 用 pageH 显式高（见 detailBody），master-detail 双栏独立滚动口径不变
              ListItem() {
                Column() {
                  this.viewTabs()
                }
                // 看板 = 全宽不钳 840（Web board 容器 full-bleed 口径）；其余视图保持内容钳制
                .width(this.view === VIEW_BOARD ? '100%' : wideClampW(this.pageW))
                .padding({ top: 14, bottom: 20 })
                .alignItems(HorizontalAlign.Start)
              }
            }
          }
          // 尾占位（tabPaneBottomInset）防末卡被悬浮 tab 栏遮挡；看板改平铺后同样需要
          ListItem() {
            Column().width('100%').height(UiTokens.tabPaneBottomInset)
          }
        }
        .width('100%')
        .height('100%')
        .alignListItem(ListItemAlign.Center)
        // Spring 仅顶边（App B 口径：底边回弹全工程移除；alwaysEnabled：不满一屏也生效，Refresh 文档示例 9）：
        // 顶边手势经嵌套滚动转交 Refresh 头；
        // 尾占位（tabPaneBottomInset = 栏顶 + 28vp 缓冲）防末行/末卡被悬浮 tab 栏遮挡
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
        .scrollBar(BarState.Off)
        .backgroundColor($r('app.color.page_bg'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
        .onAreaChange(this.onPageArea)
        .onDidScroll((): void => {
          // 顶部渐变遮罩联动（取 scroller 距顶绝对偏移，OpsLogPage 同口径）
          this.updateTopFade();
        })
      }
      .backgroundColor($r('app.color.page_bg'))
      .onRefreshing((): void => {
        void this.load(true);
      })

      // 顶部沉浸遮罩（page_bg → 透明，深浅色自动跟随；共享组件见 components/immersive/TopFade）
      TopFadeMask({ maskOpacity: this.topFade })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  taskSheetBuilder() {
    WfTaskDetailSheet({
      conn: this.conn,
      ev: this.taskRef.ev,
      taskId: this.taskRef.taskId,
      isDark: this.isDark,
      onClose: (): void => {
        if (this.taskDialogId >= 0) {
          void this.getUIContext().getPromptAction().closeCustomDialog(this.taskDialogId);
          this.taskDialogId = -1;
        }
      },
      onChange: (): void => {
        this.afterAction();
      },
      onOpenRoom: (roomId: string): void => {
        this.openTaskRoom(roomId);
      }
    })
  }
}
