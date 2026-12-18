/*
 * 首页 —— 工作台总览（对齐 Web HomePage）
 *
 * 未连接：引导进设置页配置各服务地址与凭据（独立直连模型，不再经 QwenPaw 实例）。
 * 已连接：
 *   - 身份行：Matrix 短名 + Controller 授权级别 + 版本号（与 Web 同源：config 取
 *     matrix.user_id / controller_token，L1 = controller_token 在场，恒拼 · v{versionName}）
 *   - 快捷入口：发起任务 / 打开群聊 / 全局搜索 / 通知中心 / 快速配置
 *   - 统计卡：团队（房间/未读/@我 + 未读前二，点卡进聊天）/ 任务进展（点卡进工作流）/
 *     Worker（点卡进团队管理）
 *   - 待审批卡：30s 轮询 + 批准/拒绝（sendApprovalDecision，乐观移除 + 立即单次补拉，
 *     Web HomePage 语义；通知中心侧才是双强刷，两处口径不同不共用出口）
 *   - 最近动态（活跃前四，点行开房间）/ 产物（延迟 4s 首拉 + 30s）/ 集群负载（SGLang 自适应 1s/5s）
 * 实时主路 = AtLive（SSE room_list_update 增量 + 断连兜底），本组件只读 AtLive 缓存 +
 *   各自端点轮询；全部轮询门控 = 已连接 + 前后台 + 首页页签激活。
 *   - 事件流指示（连接分组首行，小圆点 + 文本弱视觉权重）：现有 live API 只给事件不给
 *     状态位 → 最后事件时间推导（<30s=已连接、<2min=重连中、否则=断开；matrix 鉴权
 *     invalid=直接断开），信号 = SyncEngine subscribeSync 帧 + ATLIVE_ROOMS_EVENT，见 liveStateOf
 */

import { emitter } from '@kit.BasicServicesKit';
import { ConfigurationConstant, common, bundleManager } from '@kit.AbilityKit';
import {
  CONN_STORE_EVENT, ATLIVE_ROOMS_EVENT, ATLIVE_NOTIFY_EVENT, ATLIVE_WORKFLOW_EVENT,
  APP_FOREGROUND_EVENT, requestTab, requestChatRoom, requestInboxOpen, StackOnlyParam
} from '../services/AppEvents';
import { AtPoller, isAppForeground } from '../services/AtPoller';
import { t } from '../services/I18n';
import {
  AtAuthStatus,
  describeAtError,
  fetchAuthStatus
} from '../services/ConnectionService';
import { AtConnection, clearConnection, connLabel, connectionScopeKey, isUnifiedEntry, loadConnectionSafe } from '../services/ConnectionStore';
import { AtWorkbenchConfig, fetchWorkbenchConfig } from '../services/AtConfig';
import {
  fetchTeamsStructure, refreshWorkflowEvents, fetchRoomApprovals, sendApprovalDecision,
  fetchArtifacts, fetchSglangLoads, getWorkflowTriage,
  TeamRoom, InviteRoom, WorkerTreeTeam, WorkflowEvent, RoomApproval, Artifact, SglangLoads,
  SglangLoadsResult, TeamsStructureResult, WorkflowTriage
} from '../services/AtData';
import { fetchManagers, ManagerInfo } from '../services/AtTeam';
import { openDm } from '../services/AtChat';
import {
  setConnection as liveSetConnection,
  refreshRooms as liveRefreshRooms,
  getRooms as liveRooms,
  getInvites as liveInvites,
  getUserId as liveUserId
} from '../services/AtLive';
import { wsSetConnection } from '../services/AtWorkerSession';
import { subscribeSync } from '../services/local/SyncEngine';
import { getMatrixAuthStatus } from '../services/local/AtLocalCore';
import { scopeIdentityOf, scopeLevelOf } from '../services/team/teamScope';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW, BP_LG } from '../theme/Breakpoints';
import { NewTaskDialog, NewTaskTarget } from './NewTaskDialog';
import { pushRoute, swapLayerRoute } from '../services/NavPush';
import { AccountCenter } from './account/AccountCenter';
import { SheetGate, moduleDialogOptions } from './SheetGate';
import { SheetDiag } from './SheetDiag';
import {
  identityLevelCodeOf, identityLineOf, inboxPendingCountOf, matrixShortOf,
  sgFingerprintOf, unreadTotalOf, liveStateOf as homeLiveStateOf
} from '../services/home/homeCore';
import {
  alertsOf, HomeAlert, consoleTextOf, controllerTextOf, identityLevelTextOf, matrixTextOf
} from '../services/home/homeText';
import { HomeHeader } from './home/HomeHeader';
import { HomeConnectCard } from './home/HomeConnectCard';
import { HomeQuickEntries } from './home/HomeQuickEntries';
import { HomeStatCards } from './home/HomeStatCards';
import { HomeApprovalCard } from './home/HomeApprovalCard';
import { HomeActivityCard } from './home/HomeActivityCard';
import { HomeArtifactsCard } from './home/HomeArtifactsCard';
import { HomeSglangCard } from './home/HomeSglangCard';
import { HomeConnectionGroup } from './home/HomeConnectionGroup';

// 轮询节奏（与 Web HomePage/WorkbenchPage 一致）
const AUTH_POLL_MS: number = 30000;
// workflow 事件非 SSE 主路（AtLive 为主），兜底周期 15s→30s 降频（G 波次频度收敛）
const WORKFLOW_POLL_MS: number = 30000;
const STRUCTURE_POLL_MS: number = 30000;
const APPROVALS_POLL_MS: number = 30000;
const ARTIFACTS_POLL_MS: number = 30000;
const ARTIFACTS_FIRST_DELAY_MS: number = 4000; // 冷启动深扫窗口让开
const ROOMS_POLL_MS: number = 30000; // 团队卡计数自恢复（仅 rooms 链，见 pollRooms）
const SG_FAST_MS: number = 1000;
const SG_SLOW_MS: number = 5000;
const SG_STABLE_THRESHOLD: number = 2; // 连续两帧指纹不变 → 降频

// 告警行参数袋：@Builder 以下为单参数 + 调用点对象字面量（按引用传递）：
// ArkUI 按值传递不会随状态变量变化刷新 builder 内 UI（官方《@Builder装饰器》参数传递规则），
// 会把告警条/计数/未读徽标永久钉在首帧值上（实测 0 计数即此因）。
// 快捷入口/数字列的参数袋随卡片迁至 components/home/HomeQuickEntries.ets、HomeStatCards.ets（同口径）。
class AlertRowParam {
  msg: string = '';
  danger: boolean = false;
  dismissible: boolean = false;
}

@Component
export struct HomePane {
  stack: NavPathStack = new NavPathStack();
  // 滚动器由 Index 传入：pane 根 List 自管滚动，标题栏滚动联动绑定同一 Scroller
  scroller: Scroller = new Scroller();
  // 分栏（平板/PC 横屏平台 Split）：右栏 = 单一详情窗口（设置/自检同层换窗）
  inSplit: boolean = false;
  // 首页页签是否激活（Index 按 currentIndex 传入；非激活时停全部轮询）
  @Prop @Watch('onActiveChange') active: boolean = true;
  @State conn: AtConnection | null = null;
  // 当前连接作用域（账号 + 控制器地址）：变化即清空全部账号级首页状态，防旧账号数据残留
  private scopeKey: string = '';
  // 数据代际号：切账号/切控制器递增；旧代际迟到响应一律丢弃（防旧账号数据晚到覆盖）
  private dataGen: number = 0;
  @State auth: AtAuthStatus | null = null;
  @State authDismissed: boolean = false;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  // 大屏（平板/PC）内容列限宽居中（Breakpoints 缩进布局）
  @State pageW: number = 0;
  // 版本号（manifest versionName，身份行恒拼 · v{versionName}，Web 构建期注入同款）
  @State versionName: string = '';
  // 下拉刷新状态（Refresh $$ 双向绑定）
  @State pullRefreshing: boolean = false;
  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
  };
  // 总览数据
  @State cfg: AtWorkbenchConfig | null = null;
  @State rooms: TeamRoom[] = [];
  @State invites: InviteRoom[] = [];
  @State userId: string = '';
  @State workflows: WorkflowEvent[] = [];
  // 工作流扫描分诊（服务端携带）：0 事件时区分「真空」与「扫描失败 N/M 房间」
  @State wfTriage: WorkflowTriage = { scanFailed: false, failedRooms: 0, totalRooms: 0 };
  @State workerTree: WorkerTreeTeam[] = [];
  // /teams/structure 的 source（controller-workers | room-fallback）：
  // 发起任务弹窗据此判断团队 leader 行是否真实
  @State treeSource: string = '';
  @State approvals: RoomApproval[] = [];
  @State approvalBusy: string = '';
  @State artifacts: Artifact[] = [];
  @State sg: SglangLoads | null = null;
  @State sgLocalAt: number = 0;
  // 事件流状态（0=已连接 1=重连中 2=断开）：由最后 live 事件时间推导（见 liveStateOf）
  @State liveState: number = 0;
  // 最后 live 事件时间戳（subscribeSync 帧 / AtLive rooms 事件）；只写普通字段不触发重渲
  private lastLiveAt: number = 0;
  // 事件流显示钟：1s setTimeout 链（纯本地无网络），门控内且状态桶变化才写 @State
  private liveClock: number = -1;
  private syncFrameListener = (payload: Record<string, Object>): void => {
    this.lastLiveAt = Date.now();
  };
  // 五路数据轮询（AtPoller 化：退避×2^n 封顶 120s + 抖动 + 前后台门控；清理语义与 setInterval 期一致）
  private authPoller: AtPoller | null = null;
  private workflowPoller: AtPoller | null = null;
  private structurePoller: AtPoller | null = null;
  private approvalsPoller: AtPoller | null = null;
  private artifactsPoller: AtPoller | null = null;
  private roomsPoller: AtPoller | null = null;
  private sgTimer: number = -1;
  private sgFirstDelay: number = -1;
  private sgLastFp: string = '';
  private sgStable: number = 0;
  private artifactsFirstDone: boolean = false;
  // 首页二级页（设置 / 账号与服务器）统一出口：分栏右栏 = 一个 hub 家族的单一窗口（连点两个入口不叠层），
  // 单栏 = 整页推入（由用户逐层返回）
  private openDetail(name: string): void {
    const p: StackOnlyParam = { stack: this.stack };
    if (this.inSplit) {
      swapLayerRoute(this.stack, name, p);
      return;
    }
    pushRoute(this.stack, name, p);
  }

  // ==================== 账号中心（微信/QQ 式账号列表 + 一键切换） ====================
  // 恢复窗口级对话框。首页身份行「切换」胶囊
  // 开此对话框；「账号与服务器」行 / 未连接卡仍推 accounts 页。

  private accountGate: SheetGate = new SheetGate('home.accounts');
  private accountDialogId: number = -1;

  private openAccountCenter(): void {
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.accountGate, this.pageW >= BP_LG, (): void => { this.accountSheetBuilder(); }
    )).then((id: number): void => {
      this.accountDialogId = id;
      SheetDiag.log('dlg-opened', `home.accounts id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'home.accounts');
    });
  }

  private closeAccountCenter(): void {
    if (this.accountDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.accountDialogId);
      this.accountDialogId = -1;
    }
  }

  @Builder
  accountSheetBuilder() {
    AccountCenter({
      onClose: (): void => {
        this.closeAccountCenter();
      },
      onAddAccount: (): void => {
        // 添加账号 = 先关对话框再推 'accountadd' 整页（先关后推，避免叠层）
        this.closeAccountCenter();
        pushRoute(this.stack, 'accountadd', { stack: this.stack } as StackOnlyParam);
      }
    })
  }

  // ==================== 发起任务（Web HomePage NewTask 弹窗） ====================

  private newTaskCtrl: CustomDialogController | null = null;

  // 候选 = 团队 leader（仅 Controller 结构真实时，room-fallback 的树是房间名推断）
  // + managers[0]（跨团队入口）；取齐后开弹窗（builder 快照语义，不能先开再填）
  private async loadNewTaskTargets(): Promise<NewTaskTarget[]> {
    const out: NewTaskTarget[] = [];
    if (this.treeSource !== 'room-fallback' && this.treeSource.length > 0) {
      for (const team of this.workerTree) {
        for (const w of team.workers) {
          if (w.role !== 'leader') {
            continue;
          }
          const tg: NewTaskTarget = new NewTaskTarget();
          tg.key = `leader:${w.workerName}`;
          tg.label = w.workerName;
          tg.team = team.teamName;
          tg.mxid = w.mxid.length > 0 ? w.mxid : w.workerName;
          out.push(tg);
        }
      }
    }
    if (this.conn !== null) {
      try {
        const mgrs: ManagerInfo[] = await fetchManagers(this.conn);
        if (mgrs.length > 0) {
          const m: ManagerInfo = mgrs[0];
          const tg: NewTaskTarget = new NewTaskTarget();
          tg.key = `manager:${m.name}`;
          tg.label = m.name;
          tg.mxid = m.matrixUserID.length > 0 ? m.matrixUserID : m.name;
          tg.crossTeam = true;
          out.push(tg);
        }
      } catch (e) {
        // Controller 未接入：只留团队 leader 行（或空态文案）
      }
    }
    return out;
  }

  private async openNewTask(): Promise<void> {
    const targets: NewTaskTarget[] = await this.loadNewTaskTargets();
    this.newTaskCtrl = new CustomDialogController({
      builder: NewTaskDialog({
        targets: targets,
        fallback: this.treeSource === 'room-fallback',
        onConfirm: (tg: NewTaskTarget): void => {
          void this.confirmNewTask(tg);
        },
        onCancel: (): void => {
          this.newTaskCtrl = null;
        }
      }),
      customStyle: false,
      alignment: DialogAlignment.Center,
      onWillDismiss: (): void => {
        this.newTaskCtrl = null;
      }
    });
    this.newTaskCtrl.open();
  }

  // Web handleDm 同款：DM 落地（刷新房间缓存）后切聊天页签，防「假成功」
  private async confirmNewTask(tg: NewTaskTarget): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      const r = await openDm(c, tg.mxid);
      if (!r.ok || r.roomId.length === 0) {
        this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_action_failed')) });
        return;
      }
      void liveRefreshRooms(true);
      requestChatRoom(r.roomId);
      requestTab(1);
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_action_failed')) });
    }
  }

  private themeListener: ThemeListener | null = null;
  // 前后台翻转：回前台 re-arm SGLang 自适应链（后台期间链已断，见 pollSg 早退）
  private appFgListener: Callback<emitter.EventData> = (): void => {
    this.scheduleSg(SG_SLOW_MS);
    // 回前台 re-arm 事件流显示钟（后台期间链已断）
    this.tickLive();
  };
  private storeListener: Callback<emitter.EventData> = (): void => {
    this.refreshConnection();
  };
  private roomsListener: Callback<emitter.EventData> = (): void => {
    // AtLive /teams/sync 成功 / 缓存维护帧 → live 通道活跃证据（回前台补拉场景的关键信号）
    this.lastLiveAt = Date.now();
    this.syncLiveCache();
  };
  private notifyListener: Callback<emitter.EventData> = (): void => {
    void this.refreshApprovals();
  };
  private workflowListener: Callback<emitter.EventData> = (): void => {
    void this.refreshWorkflows();
  };

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.isDark = isDarkMode(ctx);
    try {
      const bi = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      this.versionName = bi.versionName;
    } catch (e) {
      this.versionName = '';
    }
    ThemeManager.get().load(ctx);
    this.theme = ThemeManager.get().snapshot();
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.theme = snap;
    };
    ThemeManager.get().subscribe(this.themeListener);
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    emitter.on(ATLIVE_ROOMS_EVENT, this.roomsListener);
    emitter.on(ATLIVE_NOTIFY_EVENT, this.notifyListener);
    emitter.on(ATLIVE_WORKFLOW_EVENT, this.workflowListener);
    emitter.on(APP_FOREGROUND_EVENT, this.appFgListener);
    // SyncEngine 进程内广播帧（/sync 长轮询主路，全事件类型）→ live 通道活跃证据。
    // SyncEngine 无 unsubscribe API（AtLive 同为进程级单次订阅）→ 本 pane 随 Index 根页
    // 存活、订阅一次即进程生命周期；若未来 pane 可重建，需给 SyncEngine 补退订口
    subscribeSync(this.syncFrameListener);
    this.refreshConnection();
  }

  aboutToDisappear(): void {
    this.closeAccountCenter();
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    emitter.off(ATLIVE_ROOMS_EVENT, this.roomsListener);
    emitter.off(ATLIVE_NOTIFY_EVENT, this.notifyListener);
    emitter.off(ATLIVE_WORKFLOW_EVENT, this.workflowListener);
    emitter.off(APP_FOREGROUND_EVENT, this.appFgListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
    this.stopAllPollers();
    this.stopLiveClock();
  }

  onActiveChange(): void {
    if (this.active && this.conn !== null) {
      this.startAllPollers();
      this.loadAll();
      this.tickLive();
    } else {
      this.stopAllPollers();
      this.stopLiveClock();
    }
  }

  // ==================== 数据 ====================

  private pollingAllowed(): boolean {
    return this.active && this.conn !== null;
  }

  private async refreshConnection(): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    const nextScope: string = connectionScopeKey(this.conn);
    const scopeChanged: boolean = nextScope !== this.scopeKey;
    this.scopeKey = nextScope;
    this.stopAllPollers();
    this.stopLiveClock();
    // 连接变更（含断开）→ 重新允许「未登录」提醒条
    this.authDismissed = false;
    if (this.conn === null) {
      this.dataGen++;
      this.liveState = 0;
      this.auth = null;
      this.cfg = null;
      this.rooms = [];
      this.invites = [];
      this.userId = '';
      this.workflows = [];
      this.wfTriage = { scanFailed: false, failedRooms: 0, totalRooms: 0 };
      this.workerTree = [];
      this.treeSource = '';
      this.approvals = [];
      this.artifacts = [];
      this.sg = null;
      liveSetConnection(null);
      wsSetConnection(null);
      return;
    }
    if (scopeChanged) {
      // 切账号/切控制器：先清空首页全部账号级状态（加载期显示空态；失败不回落旧账号数据）
      this.clearAccountScopedState();
    }
    // 实时层（SSE）随连接重启；首拉全量同步
    liveSetConnection(this.conn);
    wsSetConnection(this.conn);
    void liveRefreshRooms(true);
    void this.fetchAuth();
    this.startAllPollers();
    this.loadAll();
    // live 通道随连接重启：以当前时刻起算推导宽限（否则重连窗口内指示恒显「断开」）
    this.lastLiveAt = Date.now();
    this.tickLive();
  }

  // 账号/连接作用域变化：清空全部账号级 @State（rooms/invites/workflows/结构/审批/产物/负载…）
  private clearAccountScopedState(): void {
    this.dataGen++;
    this.rooms = [];
    this.invites = [];
    this.userId = '';
    this.workflows = [];
    this.wfTriage = { scanFailed: false, failedRooms: 0, totalRooms: 0 };
    this.workerTree = [];
    this.treeSource = '';
    this.approvals = [];
    this.approvalBusy = '';
    this.artifacts = [];
    this.artifactsFirstDone = false;
    this.sg = null;
    this.sgLocalAt = 0;
    this.sgLastFp = '';
    this.sgStable = 0;
    this.auth = null;
    this.cfg = null;
    this.liveState = 0;
  }

  // 一次性首拉（连接建立 / 回到首页页签）
  private async loadAll(): Promise<void> {
    if (!this.pollingAllowed()) {
      return;
    }
    void this.refreshCfg();
    this.syncLiveCache();
    void this.refreshWorkflows();
    void this.refreshStructure();
    void this.refreshApprovals();
    // 产物延迟 4s 首拉（避免与冷启动深扫抢窗口）；30s 轮询独立
    if (!this.artifactsFirstDone) {
      this.artifactsFirstDone = true;
      if (this.sgFirstDelay < 0) {
        this.sgFirstDelay = setTimeout((): void => {
          this.sgFirstDelay = -1;
          // 后台期间不拨号（一次性首拉错过即由轮询节拍补）
          if (isAppForeground()) {
            void this.refreshArtifacts();
          }
        }, ARTIFACTS_FIRST_DELAY_MS);
      }
    }
    this.scheduleSg(SG_FAST_MS);
  }

  // AtPoller runFn：true = 成功或守卫跳过（不计失败）；false = 网络失败（计入退避）
  private async fetchAuth(): Promise<boolean> {
    if (this.conn === null) {
      return true;
    }
    const gen: number = this.dataGen;
    try {
      const a: AtAuthStatus = await fetchAuthStatus(this.conn);
      if (gen !== this.dataGen) {
        return true;
      }
      this.auth = a;
      return true;
    } catch (e) {
      // 轮询静默失败（网络抖动）：保留上一份，下轮再试
      if (gen === this.dataGen) {
        this.auth = null;
      }
      return false;
    }
  }

  private async refreshCfg(): Promise<void> {
    if (this.conn === null || !this.active) {
      return;
    }
    const gen: number = this.dataGen;
    try {
      const c: AtWorkbenchConfig = await fetchWorkbenchConfig(this.conn);
      if (gen === this.dataGen) {
        this.cfg = c;
      }
    } catch (e) {
      // 静默：配置取不到不影响其余卡片
    }
  }

  // AtLive 缓存（rooms/invites/userId 由 SSE 增量 + 兜底同步维护）
  private syncLiveCache(): void {
    if (!this.pollingAllowed()) {
      return;
    }
    this.rooms = liveRooms();
    this.invites = liveInvites();
    this.userId = liveUserId();
  }

  // 房间周期刷新（仅团队卡计数链，勿并入最近动态/工作流分诊）：冷启动若首次
  // /teams/sync 失败，AtLive 无新鲜缓存 → 后续非 force 轮询真正回源并回填，
  // 团队卡计数随之自恢复（与聊天页轮询同一口径、同一条 AtLive 缓存）。
  private async pollRooms(): Promise<boolean> {
    if (!this.pollingAllowed()) {
      return true;
    }
    void liveRefreshRooms();
    this.syncLiveCache();
    return true;
  }

  private async refreshWorkflows(): Promise<boolean> {
    if (this.conn === null || !this.active) {
      return true;
    }
    const gen: number = this.dataGen;
    try {
      const wfs: WorkflowEvent[] = await refreshWorkflowEvents(this.conn, false);
      if (gen !== this.dataGen) {
        return true;
      }
      this.workflows = wfs;
      this.wfTriage = getWorkflowTriage();
      return true;
    } catch (e) {
      // 静默（失败计数由 poller 退避承担）
      return false;
    }
  }

  private async refreshStructure(): Promise<boolean> {
    if (this.conn === null || !this.active) {
      return true;
    }
    const gen: number = this.dataGen;
    try {
      const r: TeamsStructureResult = await fetchTeamsStructure(this.conn, false);
      if (gen !== this.dataGen) {
        return true;
      }
      this.workerTree = r.tree;
      this.treeSource = r.source;
      return true;
    } catch (e) {
      // 静默（失败计数由 poller 退避承担）
      return false;
    }
  }

  private async refreshApprovals(): Promise<boolean> {
    if (this.conn === null || !this.active) {
      return true;
    }
    const gen: number = this.dataGen;
    try {
      const aps: RoomApproval[] = await fetchRoomApprovals(this.conn, 30, true);
      if (gen !== this.dataGen) {
        return true;
      }
      this.approvals = aps;
      return true;
    } catch (e) {
      // 静默（失败计数由 poller 退避承担）
      return false;
    }
  }

  private async refreshArtifacts(): Promise<boolean> {
    if (this.conn === null || !this.active) {
      return true;
    }
    const gen: number = this.dataGen;
    try {
      const arts: Artifact[] = await fetchArtifacts(this.conn, false);
      if (gen !== this.dataGen) {
        return true;
      }
      this.artifacts = arts;
      return true;
    } catch (e) {
      // 静默（失败计数由 poller 退避承担）
      return false;
    }
  }

  // SGLang 自适应轮询：指纹连续两帧不变 → 5s，变化 → 1s（对齐 Web 首页卡）
  private clearSgTimer(): void {
    if (this.sgTimer >= 0) {
      clearTimeout(this.sgTimer);
      this.sgTimer = -1;
    }
    if (this.sgFirstDelay >= 0) {
      clearTimeout(this.sgFirstDelay);
      this.sgFirstDelay = -1;
    }
  }

  private scheduleSg(delayMs: number): void {
    this.clearSgTimer();
    // 前后台门控：后台不排程（回前台由 APP_FOREGROUND_EVENT 监听 re-arm）
    if (!isAppForeground() || !this.pollingAllowed() || this.cfg === null || !this.cfg.sglangEnabled) {
      return;
    }
    this.sgTimer = setTimeout((): void => {
      this.sgTimer = -1;
      void this.pollSg();
    }, delayMs);
  }

  private async pollSg(): Promise<void> {
    if (this.conn === null || !this.active || this.cfg === null || !this.cfg.sglangEnabled) {
      return;
    }
    // 后台早退且断链（不重排）：省带宽；回前台 appFgListener 以 SLOW 节奏 re-arm
    if (!isAppForeground()) {
      return;
    }
    const gen: number = this.dataGen;
    // fetchSglangLoads 不抛：off = 模块未启用；error = 非 2xx/传输错误（保旧值慢节奏）
    const r: SglangLoadsResult = await fetchSglangLoads(this.conn);
    if (gen !== this.dataGen) {
      return;
    }
    if (r.off) {
      this.sg = null;
      this.scheduleSg(SG_SLOW_MS);
      return;
    }
    const loads: SglangLoads | null = r.loads;
    if (loads === null) {
      this.scheduleSg(SG_SLOW_MS);
      return;
    }
    const fp: string = sgFingerprintOf(loads);
    if (fp === this.sgLastFp) {
      this.sgStable += 1;
    } else {
      this.sgLastFp = fp;
      this.sgStable = 0;
    }
    this.sg = r.loads;
    this.sgLocalAt = Date.now();
    this.scheduleSg(this.sgStable >= SG_STABLE_THRESHOLD ? SG_SLOW_MS : SG_FAST_MS);
  }

  // ==================== 轮询生命周期 ====================

  private startAllPollers(): void {
    this.stopAllPollers();
    if (!this.pollingAllowed()) {
      return;
    }
    this.authPoller = new AtPoller((): Promise<boolean> => {
      return this.fetchAuth();
    }, AUTH_POLL_MS);
    this.authPoller.start();
    this.workflowPoller = new AtPoller((): Promise<boolean> => {
      return this.refreshWorkflows();
    }, WORKFLOW_POLL_MS);
    this.workflowPoller.start();
    this.structurePoller = new AtPoller((): Promise<boolean> => {
      return this.refreshStructure();
    }, STRUCTURE_POLL_MS);
    this.structurePoller.start();
    this.approvalsPoller = new AtPoller((): Promise<boolean> => {
      return this.refreshApprovals();
    }, APPROVALS_POLL_MS);
    this.approvalsPoller.start();
    this.artifactsPoller = new AtPoller((): Promise<boolean> => {
      return this.refreshArtifacts();
    }, ARTIFACTS_POLL_MS);
    this.artifactsPoller.start();
    this.roomsPoller = new AtPoller((): Promise<boolean> => {
      return this.pollRooms();
    }, ROOMS_POLL_MS);
    this.roomsPoller.start();
  }

  private stopAllPollers(): void {
    if (this.authPoller !== null) {
      this.authPoller.stop();
      this.authPoller = null;
    }
    if (this.workflowPoller !== null) {
      this.workflowPoller.stop();
      this.workflowPoller = null;
    }
    if (this.structurePoller !== null) {
      this.structurePoller.stop();
      this.structurePoller = null;
    }
    if (this.approvalsPoller !== null) {
      this.approvalsPoller.stop();
      this.approvalsPoller = null;
    }
    if (this.artifactsPoller !== null) {
      this.artifactsPoller.stop();
      this.artifactsPoller = null;
    }
    if (this.roomsPoller !== null) {
      this.roomsPoller.stop();
      this.roomsPoller = null;
    }
    this.clearSgTimer();
  }

  // ==================== 动作 ====================

  private async doDisconnect(): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    await clearConnection(ctx);
    // clearConnection 广播 CONN_STORE_EVENT → storeListener 刷新（含 liveSetConnection(null)）
    this.conn = null;
    this.auth = null;
    this.stopAllPollers();
  }

  private async handleApproval(item: RoomApproval, approve: boolean): Promise<void> {
    if (this.conn === null || this.approvalBusy.length > 0) {
      return;
    }
    const key: string = item.eventId.length > 0 ? item.eventId : item.roomId;
    this.approvalBusy = key;
    try {
      await sendApprovalDecision(this.conn, item.roomId, item.sender,
        item.approveCmd, item.denyCmd, item.eventId, item.sender, item.body, approve);
      // 乐观移除 + 立即单次补拉（Web HomePage.handleApproval 语义：无 3s 补拉；
      // 通知中心侧的双强刷是 NotificationCenter 的口径，两处不同不共用出口）
      this.approvals = this.approvals.filter((a: RoomApproval): boolean => a !== item);
      void this.refreshApprovals();
    } catch (e) {
      const c: AtConnection = this.conn;
      this.getUIContext().getPromptAction().showToast({ message: describeAtError(connLabel(c), e as Error) });
    } finally {
      this.approvalBusy = '';
    }
  }

  // ==================== 派生 ====================

  private matrixShort(): string {
    return matrixShortOf(this.cfg !== null ? this.cfg.matrixUserId : null, this.userId);
  }

  private controllerLevelText(): string {
    // 身份 ok（GET /api/v1/me，账号+控制器地址指纹仍有效）时按服务端
    // permissionLevel 展示；身份未知/老控制器/未登录才回退 token 启发式（不再只凭
    // 配置里残留的 controller_token 误显 L1）。产品仅 L1/L2：
    // 后端历史 3（原 L3 只读）已下线，scopeLevelOf 已归一为 2 → 显 L2 授权范围。
    // 级别码/文案分档见 services/home/homeCore.identityLevelCodeOf + homeText.identityLevelTextOf。
    const level: number = scopeLevelOf(scopeIdentityOf(this.conn));
    return identityLevelTextOf(identityLevelCodeOf(level,
      this.cfg !== null && this.cfg.controllerToken.length > 0,
      this.matrixShort().length > 0));
  }

  private identityText(): string {
    return identityLineOf(this.matrixShort(), this.controllerLevelText(), this.versionName);
  }

  // 事件流状态推导（现有 live API 只给事件不给状态位，故按最后事件时间推导）：
  //   matrix 鉴权 invalid（SyncEngine 401 标记，180s 复查循环在跑）→ 直接断开；
  //   elapsed = now - lastLiveAt：<30s=已连接、<2min=重连中、否则=断开
  // 活跃信号均为既有进程内事件（零新增网络）：subscribeSync 帧（SyncEngine /sync 长轮询，
  // 全事件类型）+ ATLIVE_ROOMS_EVENT（AtLive /teams/sync 成功与缓存维护帧）
  // 分档口径见 services/home/homeCore.liveStateOf。
  private liveStateOf(now: number): number {
    return homeLiveStateOf(getMatrixAuthStatus() === 'invalid', this.lastLiveAt, now);
  }

  // 显示钟：1s setTimeout 链（纯本地计时，不发起任何请求）；
  // 门控 = 页签激活 + 已连接 + 前台，且只在状态桶变化时写 @State（避免 1s 重渲）
  private tickLive(): void {
    this.liveClock = -1;
    if (!this.active || this.conn === null || !isAppForeground()) {
      return;
    }
    const st: number = this.liveStateOf(Date.now());
    if (st !== this.liveState) {
      this.liveState = st;
    }
    this.liveClock = setTimeout((): void => {
      this.tickLive();
    }, 1000);
  }

  private stopLiveClock(): void {
    if (this.liveClock >= 0) {
      clearTimeout(this.liveClock);
      this.liveClock = -1;
    }
  }

  // ==================== 视图 ====================

  @Builder
  alertRow(p: AlertRowParam) {
    Row() {
      Text(p.msg)
        .fontSize(UiTokens.fsCaption)
        .fontColor(p.danger ? $r('app.color.status_error') : $r('app.color.text_secondary'))
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (p.dismissible) {
        Text(t($r('app.string.at_home_dismiss')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .padding({ left: 10, right: 4, top: 3, bottom: 3 })
          .onClick((): void => {
            this.authDismissed = true;
          })
      }
    }
    .width('100%')
    .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 10, bottom: 10 })
    .backgroundColor(p.danger ? $r('app.color.danger_bg') : $r('app.color.card_surface'))
    .borderRadius(UiTokens.cardRadius)
    .margin({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: UiTokens.cardVGap })
  }

  build() {
    // 滚动与占位走平台标准 List>ListItem（智能体页同款既定口径：
    // Scroll 内固定高占位被压缩至 2/3 实渲、标题栏压住首卡，List 内实盒 1:1 布局）
    // 下拉刷新走平台 Refresh 容器：顶边拉动转交刷新头（替代顶边 Spring 跟手下压）；
    // alwaysEnabled=true 为官方不满一屏口径（Refresh 组件文档示例 9），内容小于视口
    // 时 List 仍响应手势并经嵌套滚动带动 Refresh
    Stack({ alignContent: Alignment.Top }) {
    Refresh({ refreshing: $$this.pullRefreshing }) {
    List({ scroller: this.scroller }) {
      ListItem() {
        Column().width('100%').height(UiTokens.topInset)
      }
      ListItem() {
      Column() {
        if (this.conn !== null) {
          // 告警行（单参对象字面量按引用传入 alertRow；行模型见 homeText.alertsOf；
          // 状态变化 → 页面重渲 → ForEach 按 kind 增删/重算 → 新对象字面量刷新）
          ForEach(alertsOf(this.auth, this.authDismissed), (a: HomeAlert) => {
            this.alertRow({ msg: a.msg, danger: a.danger, dismissible: a.dismissible })
          }, (a: HomeAlert): string => a.kind)
          HomeHeader({
            identityText: this.identityText(),
            isDark: this.isDark,
            onOpenAccount: (): void => {
              this.openAccountCenter();
            }
          })
          HomeQuickEntries({
            unreadTotal: unreadTotalOf(this.rooms),
            inboxPending: inboxPendingCountOf(this.approvals, this.invites),
            isDark: this.isDark,
            onNewTask: (): void => {
              void this.openNewTask();
            },
            onChat: (): void => {
              requestTab(1);
            },
            onSearch: (): void => {
              pushRoute(this.stack, 'chatsearch', { stack: this.stack } as StackOnlyParam);
            },
            onInbox: (): void => {
              requestInboxOpen();
            },
            onSettings: (): void => {
              this.openDetail('settings');
            }
          })
          HomeStatCards({
            rooms: this.rooms,
            workflows: this.workflows,
            wfTriage: this.wfTriage,
            workerTree: this.workerTree,
            isDark: this.isDark,
            onOpenChat: (): void => {
              requestTab(1);
            },
            onOpenRoom: (roomId: string): void => {
              requestChatRoom(roomId);
              requestTab(1);
            },
            onOpenWorkflow: (): void => {
              requestTab(2);
            },
            onOpenTeam: (): void => {
              this.openDetail('team');
            }
          })
          HomeApprovalCard({
            approvals: this.approvals,
            isDark: this.isDark,
            onDecision: (item: RoomApproval, approve: boolean): void => {
              void this.handleApproval(item, approve);
            }
          })
          HomeActivityCard({
            rooms: this.rooms,
            isDark: this.isDark,
            onOpenRoom: (roomId: string): void => {
              requestChatRoom(roomId);
              requestTab(1);
            }
          })
          HomeArtifactsCard({
            artifacts: this.artifacts,
            onOpen: (): void => {
              this.openDetail('artifacts');
            }
          })
          if (this.cfg !== null && this.cfg.sglangEnabled) {
            HomeSglangCard({
              sg: this.sg,
              sgLocalAt: this.sgLocalAt,
              onOpen: (): void => {
                this.openDetail('ops');
              }
            })
          }
          HomeConnectionGroup({
            liveState: this.liveState,
            connSubtitle: this.conn === null ? '' : connLabel(this.conn),
            matrixText: matrixTextOf(this.auth),
            consoleText: consoleTextOf(this.auth),
            controllerText: controllerTextOf(this.auth),
            unified: isUnifiedEntry(this.conn),
            onOpenSettings: (): void => {
              this.openDetail('settings');
            },
            onOpenAccounts: (): void => {
              this.openDetail('accounts');
            },
            onDisconnect: (): void => {
              this.doDisconnect();
            }
          })
        } else {
          HomeConnectCard({
            isDark: this.isDark,
            onOpenSettings: (): void => {
              this.openDetail('settings');
            },
            onOpenAccount: (): void => {
              this.openDetail('accounts');
            }
          })
        }
      }
      .width(wideClampW(this.pageW))
      .alignItems(HorizontalAlign.Start)
      }
      ListItem() {
        Column().width('100%').height(UiTokens.tabPaneBottomInset)
      }
    }
    .width('100%')
    .height('100%')
    .alignListItem(ListItemAlign.Center)
    // Spring 仅顶边（App B 口径：底边回弹全工程移除；alwaysEnabled：不满一屏也生效，Refresh 文档示例 9）：
    // 顶边手势经嵌套滚动转交 Refresh 头；
    // 尾占位（tabPaneBottomInset = 栏顶 + 28vp 缓冲）防末卡被悬浮 tab 栏遮挡
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
    .scrollBar(BarState.Off)
    .onAreaChange(this.onPageArea)
    }
    .onRefreshing((): void => {
      if (this.conn === null) {
        this.pullRefreshing = false;
        return;
      }
      this.syncLiveCache();
      void Promise.all([
        this.refreshCfg(),
        this.refreshWorkflows(),
        this.refreshStructure(),
        this.refreshApprovals(),
        this.refreshArtifacts()
      ]).then((): void => {
        this.pullRefreshing = false;
      });
    })
    }
    .width('100%')
    .height('100%')
  }
}
