/*
 * 人员域二级页共享核心（TeamAccessPage ↔ TeamMemberListPage 抽取）。
 *
 * 两页同族（抽取前 TeamAccessPage 有效行 84.6% 与 TeamMemberListPage 逐行相同）：
 * 本组件收口重复的加载/轮询/慢加载/自动重试/六态状态机/ManageDialogOps 弹窗调度/
 * 1 栏-2 栏骨架/StateView/ManageTwoPane/搜索选中态/配额副标题；页面壳只保留各自
 * 路由壳职责（params 解析、系统标题栏、主题、返回与转场）：
 *   - pages/TeamAccessPage.ets（teamaccess）：memberMode=false；
 *   - pages/TeamMemberListPage.ets（teammember）：memberMode=true。
 *
 * 两页差异全部保留（按 memberMode 分派）：
 *   | 差异项 | memberMode=false（团队访问配置） | memberMode=true（人员管理） |
 *   | 数据源 | loadTeamData（structure+auth+admin 全量编排） | 快照先行 + loadHumansData（/auth-status 探针 + /humans 单表） |
 *   | 无 token 探针 | structureOk/structureFailCount/structureFailMsg | authOk/authFailMsg |
 *   | 轮询 | 30s | 60s |
 *   | L1 行 tap（2 栏） | 仅选中 | 选中 + 拉配额副标题 |
 *   | L1 行 tap（1 栏） | 直开「访问与权限」弹窗 | 同左（两页一致） |
 *   | L1 配额回调 | 不接线（沿用 pane 默认 noop） | openQuota |
 *   | 右栏 ManageHumanDetail | showQuota=false / showDelete=false（其余走组件默认：canControl=true、canDelete=false、conn=null、无 wsAccess/quota/delete 回调） | quotaSub/canDelete/canControl/conn + wsAccess/quota/delete 回调 |
 *   | 快照 | 不读不写 | 首屏/静默轮先读快照、成功后 saveHumansSnapshot |
 *
 * 页面 DOM/文案/交互与抽取前逐项一致：HdsNavDestination、标题栏、返回与转场仍留在
 * 页面壳（与 ChatRoomPage → ChatRoomPane 同构；系统路由表目标页的 build() 根仍为
 * HdsNavDestination）；本组件根节点 = 原页面 build() 内层 Column（沉浸占位 / StateView /
 * ManageTwoPane / 两栏 Scroll 均不改编排、边距、颜色与控件属性）。
 *
 * 鸿蒙口径（MCP 实查）：
 *   - HdsNavigation.navDestination 文档：builder 下只能有一个根节点，允许在
 *     HdsNavDestination 外包含一层自定义组件（不允许设置属性和事件）→ 因此不把
 *     HdsNavDestination 抽进本组件（避免页面页 + 核心层叠两层自定义组件），保持
 *     “页面壳（路由 builder 的直接组件）→ HdsNavDestination → 自定义核心”的既有层数。
 *   - HdsNavDestination 子组件支持系统组件与自定义组件；@Prop 单向同步用于页面壳
 *     主题深色态（isDark）下发；stack/memberMode 为初始化常量，普通成员即可。
 */
import { HdsNavigationTitleBarOptions } from '@kit.UIDesignKit';
import { pageTitleBar } from '../PageTitleBar';
import { common } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { UiTokens } from '../../theme/UiTokens';
import { areaWidthOf, wideDetailClampW } from '../../theme/Breakpoints';
import { pushRoute } from '../../services/NavPush';
import { CONN_STORE_EVENT } from '../../services/AppEvents';
import { AtPoller } from '../../services/AtPoller';
import { t, tf } from '../../services/I18n';
import {
  LoadState, LoadFailure, classifyError, withTimeout, LOAD_SLOW_MS, LOAD_TIMEOUT_MS
} from '../../services/LoadState';
import { StateView } from '../StateView';
import { AtConnection, loadConnectionSafe } from '../../services/ConnectionStore';
import { hfGetQuota } from '../../services/AtHumanFiles';
import { HfQuota, hfFmtBytes1000 } from '../../services/AtHumanFilesModels';
import { TeamAdmin, HumanInfo } from '../../services/AtTeam';
import {
  loadTeamData, TeamDataLoadResult, loadHumansData, HumansLoadResult
} from '../../services/team/teamData';
import {
  loadTeamSnapshot, saveHumansSnapshot,
  TeamSnapshot, TeamSnapshotKind, isSnapshotFresh
} from '../../services/team/teamSnapshot';
import { hhmmOf } from '../../services/crd/crdCore';
import { scopeAdmin, scopeIdentityOf } from '../../services/team/teamScope';
import { ModelUnionState } from '../../services/ModelUnion';
import { ManagePeoplePane } from './ManagePeoplePane';
import { ManageDetailPlaceholder } from './ManagePaneCommon';
import { ManageHumanDetail } from './ManagePeopleDetail';
import { ManageTwoPane, MANAGE_L1_W, manageCols } from './ManageLayout';
import { ManageDialogOps } from './ManageDialogs';
import { humansVisible, selectedHumanOf } from './ManageDerive';
import { showToast } from '../PromptUtil';
import { hostContext } from '../../services/HostContext';

// 轮询周期：团队访问页 30s；人员管理页 60s（humans 单表 + 快照先行，节拍减半省带宽；
// AtPoller 失败自动退避。人员详情 workerdetail 同域沿用 60s，常量留在页面文件）
const POLL_MS_ACCESS: number = 30000;
const POLL_MS_MEMBER: number = 60000;

/*
 * 人员域二级页系统标题栏选项（两页原逐字相同；由页面壳的 @Builder 注入标题内容）。
 * 与 ChatRoomPage.titleBarOpts 同款 typed options：只返回 options 对象，不创建/不包裹
 * HdsNavDestination —— 页面 build() 根仍是 HdsNavDestination。
 * GRADIENT_BLUR + 主题色底 + 平台自适应材质；enableScrollEffect=false（只生效 originalStyle）。
 */
export function peoplePageTitleBar(accentBg: string, titleBuilder: () => void): HdsNavigationTitleBarOptions {
  // 通用标题栏选项收口在 components/PageTitleBar.pageTitleBar（人员域与开源许可页共用）
  return pageTitleBar(accentBg, titleBuilder);
}

@Component
export struct PeoplePageCore {
  // 页面壳传入：主题深色态（@Prop 随页面壳主题监听/@StorageLink 同步）、路由栈（弹窗/去设置用）、
  // 页面族（false=团队访问配置 teamaccess；true=人员管理 teammember）。
  @Prop isDark: boolean = false;
  stack: NavPathStack | null = null;
  memberMode: boolean = false;

  @State pageW: number = 0;

  @State conn: AtConnection | null = null;
  @State hasToken: boolean = false;
  @State admin: TeamAdmin | null = null;
  @State loading: boolean = true;
  @State adminFailCount: number = 0;

  // 加载状态机（六态 + READY；见 services/LoadState.ets）
  @State loadState: LoadState = LoadState.LOADING;
  @State loadDetail: string = '';
  @State slowElapsed: number = 0;
  @State slowCancelled: boolean = false;
  @State refreshSlow: boolean = false;
  @State refreshElapsed: number = 0;
  @State stale: boolean = false;
  @State staleDetail: string = '';
  // 团队访问配置页（memberMode=false）的 structure 探针状态
  @State structureOk: boolean = false;
  @State structureFailCount: number = 0;
  @State structureFailMsg: string = '';
  // 人员管理页（memberMode=true）的 auth-status 探针状态（替代 structure 探针：本页不拉 structure 树）
  @State authOk: boolean = false;
  @State authFailMsg: string = '';

  // 搜索串与选中态（页面持有 → 轮询重取不丢）
  @State queryPeople: string = '';
  @State selectedHumanName: string = '';
  // 配额副标题（memberMode=true：选中人员才拉一次 getQuota，无 N+1；
  // '' = 读取中；失败 = 「配额读取失败（可点开重试）」）
  @State quotaSub: string = '';
  private quotaReq: number = 0;

  // 访问与权限 / 工作区配额等大弹窗调度（components/manage/ManageDialogs）
  private dialogs: ManageDialogOps = new ManageDialogOps(
    (): UIContext => this.getUIContext(),
    (): AtConnection | null => this.conn,
    (): number => this.pageW,
    (): TeamAdmin | null => this.admin,
    (): ModelUnionState => new ModelUnionState(),
    (): NavPathStack | null => this.stack,
    // 管理面写权限：身份优先（未知身份 = 旧 hasToken，逐字节不变）
    (): boolean => scopeAdmin(this.hasToken, scopeIdentityOf(this.conn)),
    (): void => {
      void this.loadAll(true);
    },
    (msg: string): void => {
      this.toast(msg);
    }
  );

  private poller: AtPoller | null = null;
  private slowTimer: number = -1;
  private slowTicker: number = -1;
  private retryTimer: number = -1;
  private retryAttempt: number = 0;
  private loadEpoch: number = 0;
  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
  };

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
  };

  aboutToAppear(): void {
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    void this.reload();
  }

  aboutToDisappear(): void {
    this.stopPolling();
    this.stopSlowWatch();
    this.clearRetryTimer();
    emitter.off(CONN_STORE_EVENT, this.storeListener);
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    void this.loadAll(false);
    this.startPolling();
  }

  private startPolling(): void {
    this.stopPolling();
    const period: number = this.memberMode ? POLL_MS_MEMBER : POLL_MS_ACCESS;
    this.poller = new AtPoller((): Promise<boolean> => {
      return this.loadAll(true);
    }, period);
    this.poller.start();
  }

  private stopPolling(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  // 数据源按页面族分派：teamaccess = loadTeamData 全量编排；teammember = 快照先行 +
  // loadHumansData 单表。两分支保持抽取前逐行语义（epoch/静默/慢加载/重试/旧数据横幅）。
  private async loadAll(silent: boolean): Promise<boolean> {
    if (this.memberMode) {
      return this.loadAllHumans(silent);
    }
    return this.loadAllTeam(silent);
  }

  // 团队访问配置页：访问配置只吃管理面（admin.humans）；结构树仅随共享编排拉取，本页不消费
  private async loadAllTeam(silent: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.loading = false;
      this.stopSlowWatch();
      this.applyLoadState();
      return true;
    }
    const epoch: number = ++this.loadEpoch;
    if (!silent) {
      this.loading = true;
      this.slowCancelled = false;
      if (this.admin === null) {
        this.loadState = LoadState.LOADING;
        this.loadDetail = '';
      }
    }
    if (!silent || this.admin === null) {
      this.startSlowWatch(epoch);
    }
    let r: TeamDataLoadResult;
    try {
      r = await withTimeout(loadTeamData(c, !silent, 0, this.adminFailCount, null), LOAD_TIMEOUT_MS);
    } catch (e) {
      if (epoch !== this.loadEpoch) {
        return false;
      }
      this.stopSlowWatch();
      this.loading = false;
      const f: LoadFailure = classifyError(e as Object);
      this.refreshSlow = false;
      if (this.admin !== null) {
        this.stale = true;
        this.staleDetail = f.detail;
        this.loadState = LoadState.READY;
      } else {
        this.loadState = f.state;
        this.loadDetail = f.detail;
      }
      this.scheduleAutoRetry(f.state);
      return false;
    }
    if (epoch !== this.loadEpoch) {
      return r.ok;
    }
    this.stopSlowWatch();
    this.loading = false;
    this.hasToken = r.hasToken;
    this.adminFailCount = r.adminFailCount;
    this.structureOk = r.structureOk;
    this.structureFailCount = r.structureFailCount;
    this.structureFailMsg = r.structureFailMsg;
    if (r.admin !== null) {
      this.admin = r.admin;
    } else if (r.adminFailCount > 0 && this.admin !== null) {
      this.stale = true;
      this.staleDetail = t($r('app.string.load_state_stale_hint'));
    }
    if (r.ok) {
      this.stale = false;
      this.staleDetail = '';
      this.resetRetry();
    }
    this.applyLoadState();
    if (this.loadState === LoadState.NETWORK) {
      this.scheduleAutoRetry(LoadState.NETWORK);
    }
    return r.ok;
  }

  // 人员管理页：人员域只吃管理面 humans 单表：按需 loadHumansData（不拉 structure 与其余三表）
  private async loadAllHumans(silent: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.loading = false;
      this.stopSlowWatch();
      this.applyLoadState();
      return true;
    }
    const epoch: number = ++this.loadEpoch;
    // 快照先行（同 worker 详情页口径）：本地快照有 humans 先上屏
    // （陈旧照渲染，好过卡「加载中」）——立即转 READY 让 build() 渲染 l1Body
    // （含「已缓存 HH:MM」stale 横幅）；新鲜窗（30s）命中 = 热启动，跳首轮网络
    if (this.admin === null) {
      const snap0: TeamSnapshot | null = await loadTeamSnapshot(c);
      if (snap0 !== null && this.applyHumansSnapshot(snap0)) {
        if (epoch !== this.loadEpoch) {
          return false;
        }
        this.loading = false;
        this.applyLoadState();
        if (isSnapshotFresh(snap0)) {
          return true;
        }
      }
    }
    if (!silent) {
      this.slowCancelled = false;
      if (this.admin === null) {
        // 无数据（无快照）才显整块加载态；已有数据（快照/旧值）保持列表在屏，
        // 后台刷新走 refreshSlow 慢横幅（loading 恒 false，pane 不切加载视图）
        this.loading = true;
        this.loadState = LoadState.LOADING;
        this.loadDetail = '';
      }
    }
    if (!silent || this.admin === null) {
      this.startSlowWatch(epoch);
    }
    // 静默轮：快照仍新鲜则跳取数（防 CONN_STORE_EVENT 与轮询 tick 撞车双发）
    if (silent) {
      const snap: TeamSnapshot | null = await loadTeamSnapshot(c);
      if (snap !== null && isSnapshotFresh(snap)) {
        return true;
      }
    }
    let r: HumansLoadResult;
    try {
      r = await withTimeout(loadHumansData(c, this.adminFailCount), LOAD_TIMEOUT_MS);
    } catch (e) {
      if (epoch !== this.loadEpoch) {
        return false;
      }
      this.stopSlowWatch();
      this.loading = false;
      const f: LoadFailure = classifyError(e as Object);
      this.refreshSlow = false;
      if (this.admin !== null) {
        this.stale = true;
        this.staleDetail = f.detail;
        this.loadState = LoadState.READY;
      } else {
        this.loadState = f.state;
        this.loadDetail = f.detail;
      }
      this.scheduleAutoRetry(f.state);
      return false;
    }
    if (epoch !== this.loadEpoch) {
      return r.ok;
    }
    this.stopSlowWatch();
    this.loading = false;
    this.authOk = r.authOk;
    this.authFailMsg = r.authFailMsg;
    this.hasToken = r.hasToken;
    if (r.humans !== null) {
      const a: TeamAdmin = new TeamAdmin();
      a.humans = r.humans;
      this.admin = a;
      this.adminFailCount = 0;
      this.stale = false;
      this.staleDetail = '';
      this.resetRetry();
      // 快照更新（fire-and-forget；其余四类 carry 旧值，teamSnapshot 诚实 ts）
      void saveHumansSnapshot(c, r.humans, r.hasToken);
    } else {
      this.adminFailCount = r.adminFailCount;
      if (this.admin !== null) {
        this.stale = true;
        this.staleDetail = t($r('app.string.load_state_stale_hint'));
      }
    }
    this.applyLoadState();
    if (this.loadState === LoadState.NETWORK) {
      this.scheduleAutoRetry(LoadState.NETWORK);
    }
    return r.ok;
  }

  // 快照先上屏（PR-1 口径，同 worker 详情页 applySnapshot）：humans kind ok 且有
  // 载荷才渲染；teams/workers/managers 随快照照搬（弹窗兜底，列表不消费）。
  // 「已缓存 HH:MM」进 stale 横幅，后台验证成功后由 loadAll 清掉。
  private applyHumansSnapshot(snap: TeamSnapshot): boolean {
    const hk: TeamSnapshotKind | undefined = snap.kinds['humans'];
    if (hk === undefined || !hk.ok || hk.data.length === 0) {
      return false;
    }
    const a: TeamAdmin = new TeamAdmin();
    a.humans = snap.humans;
    a.teams = snap.teams;
    a.workers = snap.workers;
    a.managers = snap.managers;
    this.admin = a;
    this.stale = true;
    this.staleDetail = tf($r('app.string.at_notify_cached'), hhmmOf(hk.ts));
    return true;
  }

  // ── 状态机：loading / slow / network / auth / empty / stale ──

  private hasData(): boolean {
    return this.admin !== null;
  }

  private applyLoadState(): void {
    if (this.conn === null) {
      this.loadState = LoadState.NETWORK;
      this.loadDetail = t($r('app.string.at_manage_no_conn'));
      return;
    }
    if (this.admin !== null) {
      this.refreshSlow = false;
      this.loadState = this.totalHumans() === 0 ? LoadState.EMPTY : LoadState.READY;
      return;
    }
    if (this.loading) {
      return;
    }
    if (!this.hasToken) {
      if (this.memberMode) {
        // 无 token：auth-status 探针能通 = 确属「人员接口要求管理员 token」；
        // 探针也不通 = 按错误分类（本页不再拉 structure 树，改以探针兼连通性判断）
        if (!this.authOk && this.authFailMsg.length > 0) {
          const f: LoadFailure = classifyError(new Error(this.authFailMsg));
          this.loadState = f.state;
          this.loadDetail = f.detail;
        } else {
          this.loadState = LoadState.AUTH;
          this.loadDetail = t($r('app.string.load_state_auth_team'));
        }
      } else {
        // 无 token：结构树能通 = 确属「人员接口要求管理员 token」；结构树也不通 = 按错误分类
        if (!this.structureOk && this.structureFailCount > 0) {
          const f: LoadFailure = classifyError(new Error(this.structureFailMsg));
          this.loadState = f.state;
          this.loadDetail = f.detail;
        } else {
          this.loadState = LoadState.AUTH;
          this.loadDetail = t($r('app.string.load_state_auth_team'));
        }
      }
      return;
    }
    if (this.peopleLoadFailed()) {
      this.loadState = LoadState.NETWORK;
      // 共享加载器不暴露管理面 HTTP 状态，这里不做 401/403 断言（只有无 token 分支才判鉴权）
      this.loadDetail = t($r('app.string.load_err_generic'));
      return;
    }
    this.loadState = LoadState.NETWORK;
    this.loadDetail = t($r('app.string.load_err_generic'));
  }

  private startSlowWatch(epoch: number): void {
    this.stopSlowWatch();
    const hadData: boolean = this.hasData();
    this.slowElapsed = 0;
    this.refreshElapsed = 0;
    this.slowTimer = setTimeout((): void => {
      this.slowTimer = -1;
      if (epoch !== this.loadEpoch) {
        return;
      }
      if (hadData) {
        this.refreshSlow = true;
        this.refreshElapsed = LOAD_SLOW_MS / 1000;
      } else {
        this.loadState = LoadState.SLOW;
        this.slowElapsed = LOAD_SLOW_MS / 1000;
      }
      this.slowTicker = setInterval((): void => {
        if (epoch !== this.loadEpoch) {
          this.stopSlowWatch();
          return;
        }
        if (hadData) {
          this.refreshElapsed += 1;
        } else {
          this.slowElapsed += 1;
        }
      }, 1000);
    }, LOAD_SLOW_MS);
  }

  private stopSlowWatch(): void {
    if (this.slowTimer >= 0) {
      clearTimeout(this.slowTimer);
      this.slowTimer = -1;
    }
    if (this.slowTicker >= 0) {
      clearInterval(this.slowTicker);
      this.slowTicker = -1;
    }
  }

  private cancelSlow(): void {
    this.loadEpoch += 1;
    this.stopSlowWatch();
    this.loading = false;
    this.refreshSlow = false;
    this.slowCancelled = true;
    this.loadState = this.admin !== null ? LoadState.READY : LoadState.SLOW;
  }

  private scheduleAutoRetry(state: LoadState): void {
    if (state !== LoadState.NETWORK) {
      return;
    }
    this.clearRetryTimer();
    const delay: number = Math.min(2000 * Math.pow(2, this.retryAttempt), 30000);
    this.retryAttempt += 1;
    this.retryTimer = setTimeout((): void => {
      this.retryTimer = -1;
      void this.loadAll(true);
    }, delay);
  }

  private clearRetryTimer(): void {
    if (this.retryTimer >= 0) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
  }

  private resetRetry(): void {
    this.clearRetryTimer();
    this.retryAttempt = 0;
  }

  private openSettings(): void {
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    const p: Record<string, Object> = {};
    p['stack'] = st;
    pushRoute(st, 'settings', p);
  }

  // ── 断点 / 失败态 ──────────────────────────────────────────

  private inlineDetail(): boolean {
    return manageCols(this.pageW) >= 2;
  }

  private peopleLoadFailed(): boolean {
    if (this.conn === null || !this.hasToken) {
      return false;
    }
    return this.admin === null && this.adminFailCount > 0;
  }

  // 管理面写权限（原裸 hasToken 门控）：身份优先（未知身份 = 旧 hasToken，逐字节不变）
  private adminAllowed(): boolean {
    return scopeAdmin(this.hasToken, scopeIdentityOf(this.conn));
  }

  private retryLoad(): void {
    this.slowCancelled = false;
    this.stale = false;
    this.staleDetail = '';
    this.refreshSlow = false;
    this.resetRetry();
    void this.reload();
  }

  private totalHumans(): number {
    const a: TeamAdmin | null = this.admin;
    return a === null ? 0 : a.humans.length;
  }

  private selectedHuman(): HumanInfo | null {
    return selectedHumanOf(this.admin, this.selectedHumanName);
  }

  // 配额副标题取数（memberMode=true；插件 refreshQuota 同款：序号令牌防竞态，人员已切换的过期响应丢弃）
  private loadQuotaSub(h: HumanInfo): void {
    const req: number = ++this.quotaReq;
    this.quotaSub = '';
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.quotaSub = t($r('app.string.at_people_quota_failed'));
      return;
    }
    void hfGetQuota(c, h.name).then((q: HfQuota): void => {
      if (req !== this.quotaReq) {
        return;
      }
      this.quotaSub = q.unlimited
        ? tf($r('app.string.at_people_quota_unlimited'), hfFmtBytes1000(q.usedBytes))
        : tf($r('app.string.at_people_quota_used_of'),
          hfFmtBytes1000(q.usedBytes), hfFmtBytes1000(q.quotaBytes as number));
    }).catch((): void => {
      if (req !== this.quotaReq) {
        return;
      }
      this.quotaSub = t($r('app.string.at_people_quota_failed'));
    });
  }

  // ── 列表 / 详情 @Builder ───────────────────────────────────

  @Builder
  peopleL1() {
    ManagePeoplePane({
      humans: humansVisible(this.admin, this.queryPeople),
      total: this.totalHumans(),
      query: this.queryPeople,
      selectedName: this.selectedHumanName,
      isDark: this.isDark,
      loading: this.loading,
      hasConn: this.conn !== null,
      // 鉴权由页面状态机处理；READY 时管理面数据已在，pane 不再走 token 分支
      hasToken: this.admin !== null,
      // 「重置密码」行内动作：L1 门 + 服务端列表 passwordResetAvailable（见行渲染）
      canResetPwd: this.adminAllowed(),
      failed: this.peopleLoadFailed(),
      emptyHint: this.peopleLoadFailed() ? t($r('app.string.at_manage_load_failed')) : '',
      onSelectHuman: (h: HumanInfo): void => {
        if (this.inlineDetail()) {
          this.selectedHumanName = h.name;
          // 人员管理页：选中即拉配额副标题；团队访问配置页只选中（原两页差异）
          if (this.memberMode) {
            this.loadQuotaSub(h);
          }
        } else {
          // 1 栏：直开「访问与权限」弹窗（两页同口径）
          this.dialogs.openAccess(h);
        }
      },
      onQuota: (h: HumanInfo): void => {
        // 人员管理页：配额入口归本页；团队访问配置页不接线（保持原默认 noop 语义）
        if (this.memberMode) {
          void this.dialogs.openQuota(h);
        }
      },
      onResetPassword: (h: HumanInfo): void => {
        this.dialogs.openResetPassword(h);
      },
      onRetry: (): void => {
        this.retryLoad();
      }
    })
  }

  // READY 时的左栏（统一沉浸配方，WfProjectPage 同款）：全高 Scroll，首项 = 106 占位
  // （静止首项 top 正好压住标题栏 bottom，滚动后列表钻到栏下被平台 blur 罩住）；
  // 慢加载 / 旧数据横幅随内容一起滚（不遮挡、不悬浮）。
  @Builder
  l1Body() {
    Scroll() {
      Column() {
        Column()
          .width('100%')
          .height(UiTokens.secondaryTopInset)
        if (this.refreshSlow) {
          StateView({
            state: LoadState.SLOW,
            compact: true,
            isDark: this.isDark,
            elapsedSec: this.refreshElapsed,
            onCancel: (): void => {
              this.cancelSlow();
            },
            onRetry: (): void => {
              this.retryLoad();
            }
          })
            .margin({ bottom: 8 })
        } else if (this.stale) {
          StateView({
            state: LoadState.STALE,
            compact: true,
            isDark: this.isDark,
            detail: this.staleDetail,
            onRetry: (): void => {
              this.retryLoad();
            }
          })
            .margin({ bottom: 8 })
        }
        Column() {
          this.peopleL1()
        }
        .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .constraintSize({ minHeight: '100%' })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.Top)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
  }

  // 右栏（统一沉浸配方同款）：全高 Scroll，首项 = 106 占位；尾部 24vp 占位
  // 保证末项距屏底 ≤ 40vp。两页差异按 memberMode 分派：
  //   memberMode=true  → 人员管理页完整详情（配额 / 删除 / 工作区访问 / 初始密码卡 conn）；
  //   memberMode=false → 团队访问配置页只承载「访问与权限 / 模型授权」（showQuota/showDelete=false）。
  @Builder
  peopleDetailBody() {
    Scroll() {
      Column() {
        Column()
          .width('100%')
          .height(UiTokens.secondaryTopInset)
        if (this.selectedHuman() === null) {
          ManageDetailPlaceholder({})
        } else if (this.memberMode) {
          ManageHumanDetail({
            human: this.selectedHuman(),
            isDark: this.isDark,
            quotaSub: this.quotaSub,
            // 管理动作（删除/访问与权限）同 L1 门：身份优先，未知身份 = 旧 hasToken
            canDelete: this.adminAllowed(),
            canControl: this.adminAllowed(),
            conn: this.conn,
            onAccess: (): void => {
              const h: HumanInfo | null = this.selectedHuman();
              if (h !== null) {
                this.dialogs.openAccess(h);
              }
            },
            onModelAccess: (): void => {
              const h: HumanInfo | null = this.selectedHuman();
              if (h !== null) {
                this.dialogs.openModelAccess(h);
              }
            },
            onWsAccess: (): void => {
              const h: HumanInfo | null = this.selectedHuman();
              if (h !== null) {
                this.dialogs.openWsAccess(h);
              }
            },
            onQuota: (): void => {
              const h: HumanInfo | null = this.selectedHuman();
              if (h !== null) {
                void this.dialogs.openQuota(h);
              }
            },
            onDelete: (): void => {
              const h: HumanInfo | null = this.selectedHuman();
              if (h !== null) {
                this.dialogs.openHumanDelete(h, (): void => {
                  this.selectedHumanName = '';
                  this.quotaSub = '';
                });
              }
            }
          })
        } else {
          // 团队访问配置页：只传 human/isDark/showQuota=false/showDelete=false/onAccess/onModelAccess；
          // 其余（canDelete/canControl/conn/onWsAccess/onQuota/onDelete）沿用组件默认值，
          // 保持原 TeamAccessPage 逐项一致（canControl 默认 true 保护其既有口径）
          ManageHumanDetail({
            human: this.selectedHuman(),
            isDark: this.isDark,
            // 本页只承载团队访问区块：配额入口与删除危险区归人员列表页
            showQuota: false,
            showDelete: false,
            onAccess: (): void => {
              const h: HumanInfo | null = this.selectedHuman();
              if (h !== null) {
                this.dialogs.openAccess(h);
              }
            },
            onModelAccess: (): void => {
              const h: HumanInfo | null = this.selectedHuman();
              if (h !== null) {
                this.dialogs.openModelAccess(h);
              }
            }
          })
        }
        Column().height(UiTokens.secondaryEndInset)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .constraintSize({ minHeight: '100%' })
      .padding({ top: 4 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.Top)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
  }

  build() {
    Column() {
      // 非 READY：整页状态视图不滚动，固定顶占位防遮挡；
      // READY：两栏 Scroll 各带 106 首项占位（统一沉浸配方，滚动穿透）
      if (this.loadState !== LoadState.READY) {
        Column()
          .width('100%')
          .height(UiTokens.secondaryTopInset)
      }
      Row() {
        if (this.loadState === LoadState.READY) {
          ManageTwoPane({
            l1Width: MANAGE_L1_W,
            showDetail: this.inlineDetail(),
            l1: (): void => {
              this.l1Body()
            },
            detail: (): void => {
              this.peopleDetailBody()
            }
          })
        } else {
          StateView({
            state: this.loadState,
            isDark: this.isDark,
            detail: this.loadDetail,
            elapsedSec: this.slowElapsed,
            skeleton: this.loadState === LoadState.LOADING,
            cancelled: this.slowCancelled,
            emptyTitle: t($r('app.string.load_state_empty_people_title')),
            emptyHint: t($r('app.string.load_state_empty_people_hint')),
            showSettings: this.conn === null,
            onRetry: (): void => {
              this.retryLoad();
            },
            onCancel: (): void => {
              this.cancelSlow();
            },
            onSettings: (): void => {
              this.openSettings();
            }
          })
            .layoutWeight(1)
        }
      }
      .width(wideDetailClampW(this.pageW, UiTokens.pageHMargin))
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
    .backgroundColor($r('app.color.page_bg'))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .onAreaChange(this.onPageArea)
  }
}
