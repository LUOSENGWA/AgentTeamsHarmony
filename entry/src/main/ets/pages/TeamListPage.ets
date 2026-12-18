/*
 * 团队管理（路由 teamlist）—— 团队域二级页（工作台插件 TeamSection 1:1）。
 *
 * 形态：L1 列表（1:1 插件 TeamSection.listPane：Managers 段 / 团队-成员搜索 /
 *   匹配成员 / 未分组置底 / 休眠·异常·待决策徽章 / 独立 Worker 折叠行）+ 详情列
 *   （团队概要、团队设置齿轮、千锻入口卡、Leader 置顶的节点列表）；
 *   1 栏（手机竖屏 <600）行点击 → 现有 teamdetail 页；
 *   2 栏（≥600 手机横屏 / 平板 / 2in1）右列内联详情（L1 管理面）；L2（含历史 L3 归一）无管理面 admin，
 *   行点击同窄屏走 teamdetail 页（不再留空白右栏，见 ManageDerive.teamRowTapOf）。
 * 点节点 → 现有 workerdetail 页（平板分栏下落在右栏）；节点编辑钮 → 模型配置 /
 *   SOUL-AGENTS 大弹窗。
 * 数据与弹窗调度统一走 teamData.loadTeamData + components/manage 复用件；
 *   本页不再保留旧的列表派生 / 取数副本。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideDetailClampW } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition, pushRoute } from '../services/NavPush';
import { CONN_STORE_EVENT, ATWORKER_SESSION_EVENT } from '../services/AppEvents';
import { AtPoller } from '../services/AtPoller';
import { t, tf } from '../services/I18n';
import {
  LoadState, LoadFailure, classifyError, withTimeout, LOAD_SLOW_MS, LOAD_TIMEOUT_MS
} from '../services/LoadState';
import { StateView } from '../components/StateView';
import { AtConnection, connectionScopeKey, loadConnectionSafe } from '../services/ConnectionStore';
import { TeamAdmin, TeamStructure, TeamInfo, WorkerInfo } from '../services/AtTeam';
import { getStates, WorkerSessionStates } from '../services/AtWorkerSession';
import { fetchAttention, pendingOf, AttentionData, AttentionItem } from '../services/AtAttention';
import { getRooms } from '../services/AtLive';
import { TeamRoom } from '../services/AtData';
import { loadTeamData, TeamDataLoadResult } from '../services/team/teamData';
import { scopeAdmin, scopeIdentityOf } from '../services/team/teamScope';
import { ModelUnionState, loadModelUnion } from '../services/ModelUnion';
import { hostContext } from '../services/HostContext';
import { showToast } from '../components/PromptUtil';
import { ManageTeamPane } from '../components/manage/ManageTeamPane';
import { ManageDetailPlaceholder, ManageTeamRow } from '../components/manage/ManagePaneCommon';
import { ManageTeamBrief } from '../components/manage/ManageTeamDetail';
import { ManageWorkerRowCard } from '../components/manage/ManageRowCards';
import { ManageTwoPane, MANAGE_L1_W, manageCols } from '../components/manage/ManageLayout';
import { ManageDialogOps } from '../components/manage/ManageDialogs';
import {
  KEY_UNGROUPED, teamRowsAll, teamRowsVisible, selectedTeamOf, selectedTeamMembersOf,
  teamRowTapOf, TEAM_TAP_INLINE
} from '../components/manage/ManageDerive';

const POLL_MS: number = 30000;

@Builder
export function TeamListPageBuilder(_name: string, param: Object) {
  TeamListPage({ params: param })
}

@Component
export struct TeamListPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State pageW: number = 0;
  @State pageX: string = '0%';
  private stack: NavPathStack | null = null;

  @State conn: AtConnection | null = null;
  @State hasToken: boolean = false;
  @State structure: TeamStructure | null = null;
  @State admin: TeamAdmin | null = null;
  @State loading: boolean = true;
  @State structureFailCount: number = 0;
  @State structureFailMsg: string = '';
  @State adminFailCount: number = 0;
  @State modelUnion: ModelUnionState = new ModelUnionState();

  // 加载状态机（六态 + READY；见 services/LoadState.ets）
  @State loadState: LoadState = LoadState.LOADING;
  @State loadDetail: string = '';
  @State slowElapsed: number = 0;
  @State slowCancelled: boolean = false;
  @State refreshSlow: boolean = false;
  @State refreshElapsed: number = 0;
  @State stale: boolean = false;
  @State staleDetail: string = '';

  // 搜索串与选中态（页面持有 → 轮询重取不丢）
  @State queryTeam: string = '';
  @State selectedTeamKey: string = '';

  // Worker 会话灯（团队行取 leader 名 / 独立行取自身名；订阅模式同 RoomDetailPage）
  @State sessionStates: WorkerSessionStates = new WorkerSessionStates();
  // attention 待决策：room_id → 计数（仅 deployed 时传给行；聚合口径镜像插件
  // WorkbenchPage attentionPendingByRoom：pending 过滤 + resolveAttentionRoom 归房）
  @State attentionByRoom: Record<string, number> = {};
  @State attentionDeployed: boolean = false;

  // 配置类大弹窗调度（状态袋 + 顶层 @Builder，见 components/manage/ManageDialogs）
  private dialogs: ManageDialogOps = new ManageDialogOps(
    (): UIContext => this.getUIContext(),
    (): AtConnection | null => this.conn,
    (): number => this.pageW,
    (): TeamAdmin | null => this.admin,
    (): ModelUnionState => this.modelUnion,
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
  // 账号/连接作用域（connectionScopeKey）：变化 → 清账号级页面态（含 selectedTeamKey）
  private scopeKey: string = '';
  private themeListener: ThemeListener | null = null;
  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
  };
  private sessionListener: Callback<emitter.EventData> = (): void => {
    this.sessionStates = getStates();
  };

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
    this.sessionStates = getStates();
    emitter.on(ATWORKER_SESSION_EVENT, this.sessionListener);
    void this.reload();
  }

  aboutToDisappear(): void {
    this.stopPolling();
    this.stopSlowWatch();
    this.clearRetryTimer();
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    emitter.off(ATWORKER_SESSION_EVENT, this.sessionListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    // 切账号/换部署/登出（scope 变化）：先清账号级页面态，再按新账号加载（同口径）；
    // 加载期空态，失败不回落旧账号数据。
    const nextScope: string = connectionScopeKey(this.conn);
    const scopeChanged: boolean = nextScope !== this.scopeKey;
    this.scopeKey = nextScope;
    if (scopeChanged) {
      this.clearAccountScopedState();
    }
    void this.loadAll(false);
    this.startPolling();
  }

  // 账号级页面态清空（切账号/换部署/断开）：旧账号的 admin/structure/选中项/待决策计数/
  // 模型并集/搜索串不带到新账号（与 ChatPane/HomePane 的 scope 清理同口径）。
  private clearAccountScopedState(): void {
    this.admin = null;
    this.structure = null;
    this.hasToken = false;
    this.structureFailCount = 0;
    this.structureFailMsg = '';
    this.adminFailCount = 0;
    this.selectedTeamKey = '';
    this.queryTeam = '';
    this.attentionByRoom = {};
    this.attentionDeployed = false;
    this.modelUnion = new ModelUnionState();
    this.stale = false;
    this.staleDetail = '';
    this.refreshSlow = false;
  }

  private startPolling(): void {
    this.stopPolling();
    this.poller = new AtPoller((): Promise<boolean> => {
      return this.loadAll(true);
    }, POLL_MS);
    this.poller.start();
  }

  private stopPolling(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  private async loadAll(silent: boolean): Promise<boolean> {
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
      if (!this.hasData()) {
        this.loadState = LoadState.LOADING;
        this.loadDetail = '';
      }
    }
    if (!silent || !this.hasData()) {
      this.startSlowWatch(epoch);
    }
    let r: TeamDataLoadResult;
    try {
      r = await withTimeout(loadTeamData(
        c, !silent, this.structureFailCount, this.adminFailCount, null), LOAD_TIMEOUT_MS);
    } catch (e) {
      if (epoch !== this.loadEpoch) {
        return false;
      }
      this.stopSlowWatch();
      this.loading = false;
      const f: LoadFailure = classifyError(e as Object);
      if (this.hasData()) {
        this.stale = true;
        this.staleDetail = f.detail;
        this.applyLoadState();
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
    if (r.structure !== null) {
      this.structure = r.structure;
    }
    this.structureFailCount = r.structureFailCount;
    this.structureFailMsg = r.structureFailMsg;
    this.hasToken = r.hasToken;
    this.adminFailCount = r.adminFailCount;
    if (r.admin !== null) {
      this.admin = r.admin;
      this.loadModelUnionState();
    }
    this.sanitizeSelection();
    if (r.ok) {
      this.stale = false;
      this.staleDetail = '';
      this.resetRetry();
    } else if (this.hasData()) {
      this.stale = true;
      this.staleDetail = r.structureFailMsg.length > 0
        ? classifyError(new Error(r.structureFailMsg)).detail
        : t($r('app.string.load_state_stale_hint'));
    }
    this.applyLoadState();
    // attention 待决策聚合（30s 节拍随 loadAll；失败保旧值不冒泡）
    void this.loadAttention(silent, epoch);
    if (this.loadState === LoadState.NETWORK) {
      this.scheduleAutoRetry(LoadState.NETWORK);
    }
    return r.ok;
  }

  // ── attention 待决策（插件 WorkbenchPage 聚合镜像）────────────────

  // attention 房间解析（插件 resolveAttentionRoom 镜像：payload roomId 优先；
  // 否则房间名 TASK[:：]<projectId>（全/半角冒号容错）+ 引号 strip 匹配）
  private resolveAttentionRoomOf(it: AttentionItem): string {
    if (it.roomId.length > 0) {
      return it.roomId;
    }
    const want: string = it.projectId.trim();
    if (want.length === 0) {
      return '';
    }
    const rooms: TeamRoom[] = getRooms();
    for (const r of rooms) {
      const m: RegExpExecArray | null = /^TASK[:：]\s*(.+)$/.exec(r.name.trim());
      if (m !== null) {
        const stripped: string = m[1].trim()
          .replace(/^['"“”‘’\s]+/, '')
          .replace(/['"“”‘’\s]+$/, '');
        if (stripped === want) {
          return r.roomId;
        }
      }
    }
    return '';
  }

  private async loadAttention(silent: boolean, epoch: number): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      const d: AttentionData = await fetchAttention(c, !silent);
      // 代际门：等待期间切账号/重载（loadEpoch 变化）→ 旧账号 attention 结果作废
      if (epoch !== this.loadEpoch) {
        return;
      }
      this.attentionDeployed = d.deployed;
      const byRoom: Record<string, number> = {};
      if (d.deployed) {
        const pending: AttentionItem[] = pendingOf(d.items);
        for (const it of pending) {
          const rid: string = this.resolveAttentionRoomOf(it);
          if (rid.length > 0) {
            const prev: Object | undefined = byRoom[rid];
            byRoom[rid] = (typeof prev === 'number' ? prev as number : 0) + 1;
          }
        }
      }
      this.attentionByRoom = byRoom;
    } catch (e) {
      // attention 辅助面：拉取失败（含 401/403）保旧值，不冒泡到页面状态
    }
  }

  // ── 状态机：loading / slow / network / empty / stale ────────

  private hasData(): boolean {
    return this.admin !== null || this.structure !== null;
  }

  private applyLoadState(): void {
    if (this.conn === null) {
      this.loadState = LoadState.NETWORK;
      this.loadDetail = t($r('app.string.at_manage_no_conn'));
      return;
    }
    if (this.hasData()) {
      this.refreshSlow = false;
      this.loadState = this.teamRowsVisibleAll() === 0 ? LoadState.EMPTY : LoadState.READY;
      return;
    }
    if (this.loading) {
      return;
    }
    if (this.teamLoadFailed()) {
      const f: LoadFailure = classifyError(new Error(this.structureFailMsg));
      this.loadState = f.state;
      this.loadDetail = f.detail;
      return;
    }
    // 无 token 且结构树也空：不是鉴权错误，而是没有数据（L2 账号正常口径）
    this.loadState = this.structureFailCount > 0 ? LoadState.NETWORK : LoadState.EMPTY;
    this.loadDetail = this.structureFailCount > 0
      ? t($r('app.string.load_err_unreachable')) : '';
  }

  private teamRowsVisibleAll(): number {
    return teamRowsVisible(this.structure, this.admin, {}, '').length;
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
    this.loadState = this.hasData() ? LoadState.READY : LoadState.SLOW;
    if (this.hasData()) {
      this.applyLoadState();
    }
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

  private loadModelUnionState(): void {
    const c: AtConnection | null = this.conn;
    const a: TeamAdmin | null = this.admin;
    if (c === null || a === null) {
      return;
    }
    const used: string[] = [];
    for (const w of a.workers) {
      const m: string = w.model.trim();
      if (m.length > 0) {
        used.push(m);
      }
    }
    const scope: string = this.scopeKey;
    void loadModelUnion(c, used).then((s: ModelUnionState): void => {
      // 代际门：切账号后旧账号回包不落新账号页面态
      if (scope === this.scopeKey) {
        this.modelUnion = s;
      }
    });
  }

  // ── 断点 / 行装配 ───────────────────────────────────────────

  private inlineDetail(): boolean {
    return manageCols(this.pageW) >= 2;
  }

  private teamLoadFailed(): boolean {
    if (this.conn === null) {
      return false;
    }
    return this.admin === null && this.structure === null
      && (this.adminFailCount > 0 || this.structureFailCount > 0);
  }

  private retryLoad(): void {
    this.slowCancelled = false;
    this.stale = false;
    this.staleDetail = '';
    this.refreshSlow = false;
    this.resetRetry();
    void this.reload();
  }

  private teamRows(): ManageTeamRow[] {
    return teamRowsVisible(this.structure, this.admin,
      this.attentionDeployed ? this.attentionByRoom : {}, this.queryTeam);
  }

  private selectedTeam(): TeamInfo | null {
    return selectedTeamOf(this.admin, this.selectedTeamKey);
  }

  // 节点列表：Leader 置顶（插件 ordered 同口径），其余保序
  private selectedTeamMembers(): WorkerInfo[] {
    const out: WorkerInfo[] = selectedTeamMembersOf(this.admin, this.selectedTeamKey);
    out.sort((x: WorkerInfo, y: WorkerInfo): number => {
      const xl: number = x.role === 'leader' ? 0 : 1;
      const yl: number = y.role === 'leader' ? 0 : 1;
      return xl - yl;
    });
    return out;
  }

  // 选中态守卫：内联右栏详情依赖 admin.teams（selectedTeamOf）。数据刷新后若选中项已
  // 不可解析（团队被删 / 管理面不可用 / 切账号），清空选中回到占位——不留空白右栏。
  // 未分组伪团队不按 selectedTeamOf 判定（由 admin 派生独立 Worker），但无管理面时也不可渲染。
  private sanitizeSelection(): void {
    const key: string = this.selectedTeamKey;
    if (key.length === 0) {
      return;
    }
    if (key === KEY_UNGROUPED) {
      if (this.admin === null) {
        this.selectedTeamKey = '';
      }
      return;
    }
    if (selectedTeamOf(this.admin, key) === null) {
      this.selectedTeamKey = '';
    }
  }

  // ── 导航 ───────────────────────────────────────────────────

  private navTo(name: string, param?: Record<string, Object>): void {
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    const p: Record<string, Object> = param === undefined ? {} : param;
    p['stack'] = st;
    pushRoute(st, name, p);
  }

  private openTeamDetail(key: string): void {
    const p: Record<string, Object> = {};
    p['team'] = key;
    this.navTo('teamdetail', p);
  }

  private onTeamRow(row: ManageTeamRow): void {
    // 分栏内联右栏只对 L1 管理面可解析的行生效（既有内联详情不变）；L2（含历史 L3 归一；admin=null →
    // selectedTeamOf 恒 null）与 L1 非 CR 行若走内联会留空白右栏（ManageTeamBrief
    // team=null 不渲染），与窄屏一致改走 teamdetail 页（结构树渲染，见 teamRowTapOf）。
    if (teamRowTapOf(this.inlineDetail(), this.admin, row) === TEAM_TAP_INLINE) {
      this.selectedTeamKey = row.key;
      return;
    }
    if (row.isUngrouped) {
      return;
    }
    this.selectedTeamKey = '';
    this.openTeamDetail(row.key);
  }

  private openTeamGear(row: ManageTeamRow): void {
    if (!row.isCr) {
      this.toast(t($r('app.string.at_manage_team_needs_cr')));
      return;
    }
    const a: TeamAdmin | null = this.admin;
    if (a === null) {
      return;
    }
    for (const tm of a.teams) {
      if (tm.name === row.key) {
        this.dialogs.openTeamSettings(tm);
        return;
      }
    }
  }

  private openSelectedTeamSettings(): void {
    const tm: TeamInfo | null = this.selectedTeam();
    if (tm === null) {
      this.toast(t($r('app.string.at_manage_team_needs_cr')));
      return;
    }
    this.dialogs.openTeamSettings(tm);
  }

  private openMillforge(): void {
    const key: string = this.selectedTeamKey === KEY_UNGROUPED ? '' : this.selectedTeamKey;
    this.dialogs.openMillforge(key);
  }

  // 点节点 → 现有人员详情页（平板分栏落右栏）
  private openWorkerDetail(name: string): void {
    const p: Record<string, Object> = {};
    p['workerName'] = name;
    this.navTo('workerdetail', p);
  }

  // 未归属团队的 Worker（插件 computeStandaloneWorkers 镜像：未被任何 Team 的
  // workerMembers 引用的 Worker；App TeamInfo 无 workerNames 字段，口径收敛到
  // workerMembers。独立 Worker 段在 L1 列表底部可展开）
  private standaloneNames(): string[] {
    const out: string[] = [];
    const a: TeamAdmin | null = this.admin;
    if (a === null) {
      return out;
    }
    const inTeam: Record<string, boolean> = {};
    for (const tm of a.teams) {
      for (const m of tm.workerMembers) {
        if (m.name.length > 0) {
          inTeam[m.name] = true;
        }
      }
    }
    for (const w of a.workers) {
      if (w.name.length > 0 && !inTeam[w.name]) {
        out.push(w.name);
      }
    }
    return out;
  }

  // 节点编辑钮 → 模型配置 / SOUL-AGENTS 大弹窗；无 CR 时回退详情页
  private openWorkerConfig(name: string): void {
    const a: TeamAdmin | null = this.admin;
    if (a !== null) {
      for (const w of a.workers) {
        if (w.name === name) {
          this.dialogs.openWorkerConfig(w);
          return;
        }
      }
    }
    this.openWorkerDetail(name);
  }

  // ── 详情 @Builder ─────────────────────────────────────────

  @Builder
  teamL1() {
    ManageTeamPane({
      rows: this.teamRows(),
      query: this.queryTeam,
      selectedKey: this.selectedTeamKey,
      isDark: this.isDark,
      loading: this.loading,
      hasConn: this.conn !== null,
      // L1 门（空态「创建团队」入口）：身份优先，未知身份 = 旧 hasToken
      hasToken: scopeAdmin(this.hasToken, scopeIdentityOf(this.conn)),
      failed: this.teamLoadFailed(),
      emptyHint: this.teamLoadFailed() ? t($r('app.string.at_manage_load_failed')) : '',
      showMillforge: !this.inlineDetail(),
      managers: this.admin !== null ? this.admin.managers : [],
      sessionByName: this.sessionStates.byName,
      treeSource: this.structure !== null ? this.structure.treeSource : '',
      totalTeams: teamRowsAll(this.structure, this.admin, {}).length,
      standalone: this.standaloneNames(),
      onSelectRow: (row: ManageTeamRow): void => {
        this.onTeamRow(row);
      },
      onGear: (row: ManageTeamRow): void => {
        this.openTeamGear(row);
      },
      onWorkerTap: (name: string): void => {
        this.openWorkerDetail(name);
      },
      onMillforge: (): void => {
        this.openMillforge();
      },
      onRetry: (): void => {
        this.retryLoad();
      },
      // 空态「创建团队」→ CRD 管理（CrdManagePage 无 view 深链参数 → 落入口列表，
      // 用户再点「创建团队」入口；差异已文档化）
      onGotoCrdCreate: (): void => {
        this.navTo('crdmanage');
      }
    })
  }

  // READY 时的左栏：旧数据横幅 + 团队列表（横幅不遮挡内容）
  @Builder
  l1Body() {
    Column() {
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
        this.teamL1()
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  teamDetailBody() {
    Scroll() {
      Column() {
        if (this.selectedTeamKey.length === 0) {
          ManageDetailPlaceholder({})
        } else if (this.selectedTeamKey === KEY_UNGROUPED) {
          Text(t($r('app.string.at_manage_ungrouped_sub')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .padding({ top: 16, bottom: 8 })
          // 未分组 = 伪团队（无 Team CR）→ 无团队级设置入口（齿轮保持
          // at_manage_team_needs_cr 提示）；Worker 级模型批量编辑走
          // StandaloneWorkerModels（插件 TeamSettingsPane.tsx StandaloneEntry
          // L412-464 同口径）
          Column({ space: 6 }) {
            Text(t($r('app.string.at_manage_ungrouped_intro')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
            Text(tf($r('app.string.at_manage_ungrouped_count'), this.standaloneNames().length))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
            Button(t($r('app.string.at_manage_ungrouped_open')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor(Color.White)
              .backgroundColor(accentColor(this.isDark))
              .borderRadius(UiTokens.chipRadius)
              .height(44)
              .width('100%')
              .stateEffect(false)
              .onClick((): void => {
                this.dialogs.openStandaloneWorkerModels();
              })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(10)
          .borderRadius(UiTokens.cardRadius)
          .backgroundColor($r('app.color.card_surface'))
          .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
          .margin({ bottom: 8 })
          ForEach(this.selectedTeamMembers(), (w: WorkerInfo) => {
            ManageWorkerRowCard({
              name: w.name,
              role: w.role,
              model: w.model,
              team: w.team,
              runtime: w.runtime,
              phase: w.phase.length > 0 ? w.phase : w.state,
              wide: true,
              showEdit: true,
              isDark: this.isDark,
              onEdit: (): void => {
                this.openWorkerConfig(w.name);
              },
              onTap: (): void => {
                this.openWorkerDetail(w.name);
              }
            })
          }, (w: WorkerInfo) => `ug:${w.name}`)
        } else if (this.selectedTeam() !== null) {
          ManageTeamBrief({
            team: this.selectedTeam(),
            members: this.selectedTeamMembers(),
            isDark: this.isDark,
            onGear: (): void => {
              this.openSelectedTeamSettings();
            },
            onMillforge: (): void => {
              this.openMillforge();
            },
            onFullDetail: (): void => {
              this.openTeamDetail(this.selectedTeamKey);
            },
            onWorker: (name: string): void => {
              this.openWorkerDetail(name);
            },
            onWorkerEdit: (name: string): void => {
              this.openWorkerConfig(name);
            }
          })
        } else {
          // 防御：selectedTeamKey 非空但 team 不可解析（删除/刷新竞态）→ 占位而非空白右栏
          ManageDetailPlaceholder({})
        }
        Column().height(UiTokens.secondaryEndInset)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ top: 4 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.Top)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
  }

  @Builder
  customTitleBar() {
    Row() {
      Text(t($r('app.string.at_team_title')))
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

  // 页头行（插件 ManagePage 页头口径：「自动刷新 30 秒」+ 刷新按钮；
  // loading → 0.4 透明 + 禁点，同插件 loading 禁用。不复用 TeamHeaderBar——
  // 其「30s」文案属 TeamPage 自身口径）
  @Builder
  pageHeader() {
    Row() {
      Text(t($r('app.string.at_manage_autorefresh')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
      Blank()
      Row({ space: 4 }) {
        Image($r('app.media.refresh_cw'))
          .width(14)
          .height(14)
          .fillColor($r('app.color.text_secondary'))
        Text(t($r('app.string.common_refresh')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .height(32)
      .padding({ left: 10, right: 10 })
      .borderRadius(8)
      .onClick((): void => {
        if (!this.loading) {
          this.retryLoad();
        }
      })
    }
    .width('100%')
    .height(40)
    .alignItems(VerticalAlign.Center)
    .opacity(this.loading ? 0.4 : 1)
  }

  build() {
    HdsNavDestination() {
      Column() {
        Column()
          .width('100%')
          .height(UiTokens.secondaryTopInset)
        Column() {
          this.pageHeader()
          Row() {
            if (this.loadState === LoadState.READY) {
              ManageTwoPane({
                l1Width: MANAGE_L1_W,
                showDetail: this.inlineDetail(),
                l1: (): void => {
                  this.l1Body()
                },
                detail: (): void => {
                  this.teamDetailBody()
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
                emptyTitle: t($r('app.string.load_state_empty_teams_title')),
                emptyHint: t($r('app.string.load_state_empty_teams_hint')),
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
          .width('100%')
          .layoutWeight(1)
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
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .customTransition((op: NavigationOperation, isEnter: boolean)
      : Array<NavDestinationTransition> | undefined => slideCoverTransition(op, isEnter,
        (v: string): void => { this.pageX = v; }))
    .translate({ x: this.pageX })
    .onBackPressed((): boolean => popSelfOnBack(this.stack))
    .titleBar({
      style: {
        scrollEffectOpts: {
          enableScrollEffect: false,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        blurStrategy: BlurStrategy.ENABLE,
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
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
        }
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
