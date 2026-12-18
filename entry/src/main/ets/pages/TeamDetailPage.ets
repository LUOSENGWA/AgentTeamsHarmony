/*
 * 团队详情（teamrefactor-123 IA ①：团队列表 → 团队详情 = 拓扑 + Worker/Manager 详情）。
 *
 * 入参 { stack, team: <团队 id> }（team = TeamInfo.name；结构树 team_name 同源）。
 * 布局（对齐工作台插件 ManagePage 的栏模型，按内容宽度两档）：
 * - 两栏（内容区 ≥ 320 + 12 + 520 = 852vp）：中栏拓扑（320–360vp）+
 *   最右栏详情（≥520vp；Worker / Manager / 团队设置三态）。
 * - 单栏（不足 852vp）：中栏铺满；Worker/Manager/设置 为页内二级层（44vp 返回条）。
 *   不再出现「左列 480 + 右栏 300」的挤压裁切。
 * 中栏行内除名称类单行标题外不使用省略号；右栏表单列宽 ≥220vp。
 *
 * 删队走设置面板危险区 → 横幅 6s 撤销；窗口耗尽 → 自动出栈回团队列表。
 * 数据：结构树 + 管理面 + spawn 聚合 30s 静默轮询（在屏期间）。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, BP_LG, CONTENT_MAX_DETAIL } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition, pushRoute } from '../services/NavPush';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { AtPoller } from '../services/AtPoller';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import {
  WorkerInfo, WorkerSpawnGroup, WorkerTreeTeam, SpawnNode, SpawnsResult,
  TeamInfo, TeamAdmin, TeamStructure, TeamPayload, TeamMemberPayload,
  ManagerInfo, updateTeam, updateManagerModel
} from '../services/AtTeam';
import { scopeUser, scopeIsL1, scopeAdmin, scopeIdentityOf } from '../services/team/teamScope';
import { loadTeamData, TeamDataLoadResult, teamSectionsOf } from '../services/team/teamData';
import { loadTeamSnapshot, saveTeamSnapshot, TeamSnapshot, isSnapshotFresh } from '../services/team/teamSnapshot';
import { mergeTeamSnapshot, TeamMergeResult, shouldPaintStruct, shouldPaintAdmin } from '../services/team/teamMerge';
import { TeamDeleteUndo } from '../services/team/teamUndo';
import { ModelUnionState, loadModelUnion } from '../services/ModelUnion';
import { SheetGate, moduleDialogOptions } from '../components/SheetGate';
import { SheetDiag } from '../components/SheetDiag';
import { DialogFrame } from '../components/DialogFrame';
import {
  TeamUndoBanner, TeamNoConnView, TeamFallbackBanner,
  TeamAdminLoadingView, TeamAdminFailCard
} from '../components/team/TeamStatusViews';
import { TeamTopologyPane } from '../components/team/TeamTopologyPane';
import { TeamManagerPane } from '../components/team/TeamManagerPane';
import { TeamFormSheet } from '../components/team/TeamFormSheet';
import { TeamWorkerDetail } from '../components/team/TeamWorkerDetail';
import { ManageDialogOps } from '../components/manage/ManageDialogs';
import { showToast } from '../components/PromptUtil';
import { hostContext } from '../services/HostContext';

const POLL_MS: number = 30000;
// 两栏最小宽度口径（报告「零裁切判据」）：中栏 ≥320 / 间隙 12 / 右栏 ≥520。
const TEAM_MID_MIN: number = 320;
const TEAM_MID_MAX: number = 360;
const TEAM_RIGHT_MIN: number = 520;
const TEAM_PANE_GAP: number = 12;

@Builder
export function TeamDetailPageBuilder(_name: string, param: Object) {
  TeamDetailPage({ params: param })
}

@Component
export struct TeamDetailPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;

  // 目标团队 id（TeamInfo.name；路由参数 team）
  @State teamId: string = '';
  @State conn: AtConnection | null = null;
  @State hasToken: boolean = false;
  @State structure: TeamStructure | null = null;
  @State admin: TeamAdmin | null = null;
  @State adminLoading: boolean = false;
  @State adminFailCount: number = 0;
  // 结构树连续失败计数 + 最近失败描述（teamdata-127：拓扑区失败卡 + 头计数 '—' 判据）
  @State structureFailCount: number = 0;
  @State structureFailMsg: string = '';
  // spawn 聚合（树 chip + 详情 spawns；失败 = null）
  @State spawnsData: SpawnsResult | null = null;
  // 模型并集（配置 sheet 候选）
  @State modelUnion: ModelUnionState = new ModelUnionState();
  // 详情区状态：topology | worker | manager | settings（宽屏右栏 / 窄屏页内二级层）
  @State view: string = 'topology';
  // 宽屏/窄屏选中（Worker / Manager）
  @State selectedWorker: string = '';
  @State selectedManager: string = '';
  // Manager 模型弹窗草稿
  @State managerModelDraft: string = '';
  @State managerSaving: boolean = false;
  // 写路径互斥（删队 / 加入 Worker）
  @State busy: string = '';
  // 删队 6s 撤销（@State 镜像横幅显隐）
  @State undoName: string = '';
  @State deletedLocal: boolean = false;
  private undo: TeamDeleteUndo = new TeamDeleteUndo();

  // 团队设置内联面板（右栏，取代原窗口对话框）；模型配置大弹窗走共享调度器
  private managerGate: SheetGate = new SheetGate('team.manager.model');
  private managerDialogId: number = -1;
  private dialogOps: ManageDialogOps | null = null;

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
    const tm: Object | undefined = rec['team'];
    this.teamId = (tm === undefined || tm === null) ? '' : String(tm);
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
    this.undo.onChanged = (): void => {
      this.undoName = this.undo.name;
      // 删队后撤销窗耗尽 → 团队已不存在，自动出栈回团队列表
      if (this.deletedLocal && this.undoName.length === 0) {
        this.deletedLocal = false;
        popSelfOnBack(this.stack);
      }
    };
    void this.reload();
  }

  aboutToDisappear(): void {
    this.stopPolling();
    this.undo.clear();
    emitter.off(CONN_STORE_EVENT, this.storeListener);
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
    void this.loadAll(false);
    this.startPolling();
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

  // 返回值喂 AtPoller 退避：守卫跳过 true；结构树/管理面拉取失败 false（silent 保旧）。
  // 取数编排收口 teamData.loadTeamData（teamdata-127 共享封装）；spawn 聚合走 onSpawns 回调
  // PR-1：快照内容填进页面状态（不改加载路径）
  private applySnapshot(snap: TeamSnapshot): void {
    if (snap.structure !== null) {
      this.structure = snap.structure;
    }
    const a: TeamAdmin = new TeamAdmin();
    a.teams = snap.teams;
    a.workers = snap.workers;
    a.humans = snap.humans;
    a.managers = snap.managers;
    if (snap.teams.length > 0 || snap.workers.length > 0) {
      this.admin = a;
    }
  }

  private async loadAll(silent: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return true;
    }
    // 首帧：页面还是空的时先用快照上屏（新鲜度不限——旧快照也好过卡"加载中"），网络只补差异
    if (this.structure === null && this.admin === null) {
      const snap0: TeamSnapshot | null = await loadTeamSnapshot(c);
      if (snap0 !== null) {
        this.applySnapshot(snap0);
      }
    }
    // 上轮 token 态门控：管理面在屏重取期间保留加载视图（首轮 hasToken=false 不显）
    this.adminLoading = this.hasToken;
    if (silent) {
      const snap: TeamSnapshot | null = await loadTeamSnapshot(c);
      if (snap !== null && isSnapshotFresh(snap)) {
        this.applySnapshot(snap);
        return true;
      }
    }
    const r: TeamDataLoadResult = await loadTeamData(
      c, !silent, this.structureFailCount, this.adminFailCount,
      (s: SpawnsResult | null): void => {
        this.spawnsData = s;
      });
    this.adminLoading = false;
    if (r.structureOk) {
      this.structureFailMsg = '';
    } else {
      this.structureFailMsg = r.structureFailMsg;
    }
    this.structureFailCount = r.structureFailCount;
    this.hasToken = r.hasToken;
    void saveTeamSnapshot(c, r);
    // PR-2：与上一次快照按键合并——失败类保持旧值、不裁剪；只把变化的类赋回 @State
    const prevSnap: TeamSnapshot | null = await loadTeamSnapshot(c);
    const merged: TeamMergeResult = mergeTeamSnapshot(prevSnap, r);
    if (shouldPaintStruct(this.structure, merged.outcome) && merged.snapshot.structure !== null) {
      this.structure = merged.snapshot.structure;
    }
    if (shouldPaintAdmin(this.admin, merged.outcome)) {
      const a: TeamAdmin = new TeamAdmin();
      a.teams = merged.snapshot.teams;
      a.workers = merged.snapshot.workers;
      a.humans = merged.snapshot.humans;
      a.managers = merged.snapshot.managers;
      this.admin = a;
    }
    this.adminFailCount = r.adminFailCount;
    if (r.admin !== null) {
      this.loadModelUnionState();
    }
    if (!silent && !r.structureOk) {
      this.toast(r.structureFailMsg.length > 0
        ? r.structureFailMsg : t($r('app.string.at_team_no_data')));
    }
    return r.ok;
  }

  // ---------- 权限口径 / 目标团队 ----------

  private isL1(): boolean {
    // /me 身份 ok → permissionLevel===1；身份未知 → 旧 token 启发式（逐字节不变）
    return scopeIsL1(this.hasToken, scopeUser(this.structure, this.admin),
      scopeIdentityOf(this.conn));
  }

  // 目标团队 CR（管理面按 id 回找；teamName 同值兜底）
  private teamInfo(): TeamInfo | null {
    const a: TeamAdmin | null = this.admin;
    if (a === null) {
      return null;
    }
    const tid: string = this.teamId;
    for (const tm of a.teams) {
      if (tm.name === tid || tm.teamName === tid) {
        return tm;
      }
    }
    return null;
  }

  // 拓扑树中本团队的块（teamdata-127：主源 workerTree 精确匹配；兜底管理面
  // workerMembers 合成——L1 结构树缺该团队块的边缘 case 不空白）
  private teamSections(): WorkerTreeTeam[] {
    return teamSectionsOf(this.structure, this.admin, this.teamId);
  }

  private teamTitle(): string {
    const tm: TeamInfo | null = this.teamInfo();
    if (tm !== null && tm.teamName.length > 0) {
      return tm.teamName;
    }
    const secs: WorkerTreeTeam[] = this.teamSections();
    if (secs.length > 0 && secs[0].team_name.length > 0) {
      return secs[0].team_name;
    }
    return this.teamId;
  }

  private memberCount(): number {
    const tm: TeamInfo | null = this.teamInfo();
    if (tm !== null && tm.workerMembers.length > 0) {
      return tm.workerMembers.length;
    }
    let n: number = 0;
    for (const bt of this.teamSections()) {
      n += bt.workers.length;
    }
    return n;
  }

  // ---------- Worker 回找（详情栏 / 人员详情入参） ----------

  private workerOf(name: string): WorkerInfo | null {
    const a: TeamAdmin | null = this.admin;
    if (a === null) {
      return null;
    }
    for (const w of a.workers) {
      if (w.name === name) {
        return w;
      }
    }
    return null;
  }

  // Worker → 拓扑树分组（workerTree 优先，无主 workerGroups 兜底）
  private groupOf(name: string): WorkerSpawnGroup | null {
    const s: TeamStructure | null = this.structure;
    if (s === null) {
      return null;
    }
    for (const tm of s.workerTree) {
      for (const g of tm.workers) {
        if (g.worker_name === name) {
          return g;
        }
      }
    }
    for (const g of s.workerGroups) {
      if (g.worker_name === name) {
        return g;
      }
    }
    return null;
  }

  // 详情栏「所属团队」回退值（info.team 为空时；workerTree 归属扫描）
  private detailTeamOf(name: string): string {
    const info: WorkerInfo | null = this.workerOf(name);
    if (info !== null && info.team.length > 0) {
      return info.team;
    }
    const s: TeamStructure | null = this.structure;
    if (s !== null) {
      for (const tm of s.workerTree) {
        for (const g of tm.workers) {
          if (g.worker_name === name) {
            return tm.team_name;
          }
        }
      }
    }
    return this.teamId;
  }

  private spawnsOf(name: string): SpawnNode[] {
    const d: SpawnsResult | null = this.spawnsData;
    if (d === null) {
      return [];
    }
    for (const bw of d.byWorker) {
      if (bw.name === name) {
        return bw.roots;
      }
    }
    return [];
  }

  // 选中 Worker 的拓扑分组（无 = 空组，详情栏回退 CR 字段）
  private selectedGroup(): WorkerSpawnGroup {
    const g: WorkerSpawnGroup | null = this.groupOf(this.selectedWorker);
    return g !== null ? g : new WorkerSpawnGroup();
  }

  private treeEmptyText(): string {
    if (this.conn === null) {
      return '';
    }
    if (this.structure === null) {
      // 加载中显「加载中…」；失败态由下方失败卡承接，不重复空白
      return this.structureFailCount > 0 ? '' : t($r('app.string.common_loading'));
    }
    if (this.teamSections().length > 0) {
      return '';
    }
    return t($r('app.string.at_team_detail_no_workers'));
  }

  // ---------- 模型并集（配置 sheet 候选） ----------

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
    void loadModelUnion(c, used).then((s: ModelUnionState): void => {
      this.modelUnion = s;
    });
  }

  // ---------- 交互 ----------

  // 行点击：宽屏（两栏）= 右栏内联切换；手机（单栏）= push 独立 WorkerDetailPage（同团队列表→详情口径）
  private onWorkerTap(name: string): void {
    if (!this.twoPane()) {
      const st: NavPathStack | null = this.stack;
      if (st === null) {
        return;
      }
      const p: Record<string, Object> = {};
      p['stack'] = st;
      p['workerName'] = name;
      pushRoute(st, 'workerdetail', p);
      return;
    }
    this.selectedWorker = name;
    this.view = 'worker';
  }

  private onManagerTap(name: string): void {
    this.selectedManager = name;
    this.view = 'manager';
  }

  private backToTopology(): void {
    this.view = 'topology';
  }

  // 模型配置大弹窗（沿用管理工作台 ManageDialogOps：模型 + SOUL/AGENTS 全屏编辑）
  private openWorkerConfig(): void {
    const w: WorkerInfo | null = this.workerOf(this.selectedWorker);
    if (w === null) {
      return;
    }
    this.dialogOpsInstance().openWorkerConfig(w);
  }

  private dialogOpsInstance(): ManageDialogOps {
    let ops: ManageDialogOps | null = this.dialogOps;
    if (ops === null) {
      ops = new ManageDialogOps(
        (): UIContext => this.getUIContext(),
        (): AtConnection | null => this.conn,
        (): number => this.pageW,
        (): TeamAdmin | null => this.admin,
        (): ModelUnionState => this.modelUnion,
        (): NavPathStack | null => this.stack,
        // 管理面写权限：身份优先（ManageDialogOps 的 isL1/canSet 袋；未知身份 = 旧 hasToken）
        (): boolean => scopeAdmin(this.hasToken, scopeIdentityOf(this.conn)),
        (): void => { void this.loadAll(true); },
        (m: string): void => { this.toast(m); });
      this.dialogOps = ops;
    }
    return ops;
  }

  // ---------- Manager 模型弹窗 ----------

  private managerOf(name: string): ManagerInfo | null {
    const a: TeamAdmin | null = this.admin;
    if (a === null) {
      return null;
    }
    for (const m of a.managers) {
      if (m.name === name) {
        return m;
      }
    }
    return null;
  }

  private openManagerModel(): void {
    const m: ManagerInfo | null = this.managerOf(this.selectedManager);
    if (m === null) {
      return;
    }
    this.managerModelDraft = m.model;
    this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.managerGate, this.pageW >= BP_LG, (): void => { this.managerModelSheet() }
    )).then((id: number): void => {
      this.managerDialogId = id;
      SheetDiag.log('dlg-opened', `${this.managerGate.label} id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, this.managerGate.label);
    });
  }

  private closeManagerDialog(): void {
    if (this.managerDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.managerDialogId);
      this.managerDialogId = -1;
    }
  }

  private async saveManagerModel(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const m: ManagerInfo | null = this.managerOf(this.selectedManager);
    if (c === null || m === null || this.managerSaving) {
      return;
    }
    this.managerSaving = true;
    try {
      await updateManagerModel(c, m.name, this.managerModelDraft.trim());
      this.toast(t($r('app.string.at_team_manager_saved')));
      this.closeManagerDialog();
      void this.loadAll(true);
    } catch (e) {
      this.toast(t($r('app.string.at_team_save_fail')));
    } finally {
      this.managerSaving = false;
    }
  }

  // ---------- 团队设置 / 删队 / 加入 Worker ----------

  // 未归属任何团队的 Worker（成员全量语义的候选源）
  private standaloneWorkersOf(): string[] {
    const a: TeamAdmin | null = this.admin;
    if (a === null) {
      return [];
    }
    const used: string[] = [];
    for (const tm of a.teams) {
      for (const m of tm.workerMembers) {
        used.push(m.name);
      }
    }
    const out: string[] = [];
    for (const w of a.workers) {
      if (used.indexOf(w.name) < 0) {
        out.push(w.name);
      }
    }
    return out;
  }

  private async addStandaloneWorker(name: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    const tm: TeamInfo | null = this.teamInfo();
    if (c === null || tm === null || this.busy.length > 0) {
      return;
    }
    this.busy = `addworker:${name}`;
    try {
      const p: TeamPayload = new TeamPayload();
      p.name = tm.name;
      p.teamName = tm.teamName;
      p.description = tm.description;
      p.admin = tm.admin;
      p.heartbeatEvery = tm.heartbeatEvery;
      p.peerMentions = tm.peerMentions;
      p.subagentModel = tm.subagentModel;
      for (const m of tm.workerMembers) {
        const row: TeamMemberPayload = new TeamMemberPayload();
        row.name = m.name;
        row.role = m.role;
        const w: WorkerInfo | null = this.workerOf(m.name);
        row.model = w !== null ? w.model : '';
        p.members.push(row);
      }
      const added: TeamMemberPayload = new TeamMemberPayload();
      added.name = name;
      added.role = 'worker';
      const wi: WorkerInfo | null = this.workerOf(name);
      added.model = wi !== null ? wi.model : '';
      p.members.push(added);
      await updateTeam(c, p.name, p);
      this.toast(tf($r('app.string.at_team_standalone_added'), name));
      void this.loadAll(true);
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      this.toast(msg.length > 0 ? msg : t($r('app.string.at_team_save_fail')));
    } finally {
      this.busy = '';
    }
  }

  // 删除确认框（与入口页同款口径）
  private confirmDelete(message: string, onConfirm: () => void): void {
    this.getUIContext().showAlertDialog({
      message: message,
      autoCancel: true,
      buttons: [
        {
          value: t($r('app.string.common_cancel')),
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {}
        },
        {
          value: t($r('app.string.at_team_delete')),
          fontColor: $r('app.color.status_error'),
          action: onConfirm
        }
      ]
    });
  }

  private confirmDeleteTeam(): void {
    this.confirmDelete(
      tf($r('app.string.at_team_confirm_delete'), this.teamTitle()),
      (): void => { void this.doDeleteTeam(); });
  }

  private async doDeleteTeam(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const tm: TeamInfo | null = this.teamInfo();
    if (c === null || tm === null || this.busy.length > 0) {
      return;
    }
    this.busy = `delteam:${tm.name}`;
    const okd: boolean = await this.undo.deleteAndSnapshot(c, tm);
    this.busy = '';
    if (!okd) {
      this.toast(this.undo.lastError.length > 0 ? this.undo.lastError : t($r('app.string.at_team_save_fail')));
      return;
    }
    // 6s 撤销窗；耗尽后 undo.onChanged 自动出栈
    this.deletedLocal = true;
    this.view = 'topology';
    this.toast(tf($r('app.string.at_team_team_deleted'), tm.name));
    void this.loadAll(true);
  }

  private async undoTeam(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.deletedLocal = false;
    const name: string = await this.undo.undo(c);
    if (name.length > 0) {
      this.toast(tf($r('app.string.at_team_rebuilt'), name));
    } else {
      this.toast(t($r('app.string.at_team_rebuild_fail')));
    }
    void this.loadAll(true);
  }

  // ---------- Manager 模型大弹窗（DialogFrame 外壳；沿用大弹窗口径） ----------

  @Builder
  managerModelSheet() {
    DialogFrame({
      title: t($r('app.string.at_team_manager_model_title')),
      onClose: (): void => {
        this.closeManagerDialog();
      },
      content: (): void => {
        this.managerModelBody();
      },
      actions: (): void => {
        this.managerModelActions();
      }
    })
  }

  @Builder
  managerModelBody() {
    Column() {
      Text(t($r('app.string.common_model')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ bottom: 6 })
      TextInput({ text: this.managerModelDraft,
        placeholder: t($r('app.string.at_team_model_blank')) })
        .type(InputType.Normal)
        .width('100%')
        .height(50)
        .fontSize(UiTokens.fsBody)
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(UiTokens.cardRadius)
        .onChange((v: string): void => {
          this.managerModelDraft = v;
        })
      Text(t($r('app.string.at_team_manager_model_hint')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: 8 })
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  managerModelActions() {
    Row() {
      Row() {
        Text(t($r('app.string.common_cancel')))
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_secondary'))
      }
      .layoutWeight(1)
      .height(46)
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.card_bg'))
      .onClick((): void => {
        this.closeManagerDialog();
      })
      Row() {
        Text(this.managerSaving
          ? t($r('app.string.common_saving')) : t($r('app.string.common_save')))
          .fontSize(UiTokens.fsBody)
          .fontColor(this.managerSaving ? $r('app.color.text_secondary') : Color.White)
      }
      .layoutWeight(1)
      .height(46)
      .margin({ left: 10 })
      .justifyContent(FlexAlign.Center)
      .backgroundColor(this.managerSaving
        ? $r('app.color.card_bg') : accentColor(this.isDark))
      .enabled(!this.managerSaving)
      .onClick((): void => {
        if (!this.managerSaving) {
          void this.saveManagerModel();
        }
      })
    }
    .width('100%')
  }

  // ---------- 布局 @Builder ----------

  private contentW(): number {
    const w: number = this.pageW - UiTokens.pageHMargin * 2;
    return w > 0 ? Math.min(w, CONTENT_MAX_DETAIL) : 0;
  }

  private twoPane(): boolean {
    return this.contentW() >= TEAM_MID_MIN + TEAM_PANE_GAP + TEAM_RIGHT_MIN;
  }

  private midW(): number {
    const rest: number = this.contentW() - TEAM_PANE_GAP - TEAM_RIGHT_MIN;
    return Math.max(TEAM_MID_MIN, Math.min(TEAM_MID_MAX, rest));
  }

  private teamDesc(): string {
    const tm: TeamInfo | null = this.teamInfo();
    return tm !== null ? tm.description : '';
  }

  private readyText(): string {
    const tm: TeamInfo | null = this.teamInfo();
    if (tm === null || tm.totalWorkers <= 0) {
      return '';
    }
    return tf($r('app.string.at_team_ready_ratio'), tm.readyWorkers, tm.totalWorkers);
  }

  private leaderText(): string {
    const tm: TeamInfo | null = this.teamInfo();
    return tm !== null ? tm.leaderName : '';
  }

  private hbText(): string {
    const tm: TeamInfo | null = this.teamInfo();
    return tm !== null ? tm.heartbeatEvery : '';
  }

  // 成员数：数据未落时 -1（面板不显假 0）
  private memberCountForPane(): number {
    if (this.structure === null && this.admin === null) {
      return -1;
    }
    return this.memberCount();
  }

  private managersOf(): ManagerInfo[] {
    const a: TeamAdmin | null = this.admin;
    return a !== null ? a.managers : [];
  }

  private settingsTitle(): string {
    return `${t($r('app.string.at_manage_team_settings'))} · ${this.teamTitle()}`;
  }

  private openMillforge(): void {
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    const p: Record<string, Object> = {};
    p['stack'] = st;
    p['team'] = this.teamId;
    pushRoute(st, 'millforge', p);
  }

  // 结构树拉取失败卡（teamdata-127：拓扑区禁止空白——显错误描述 + 重试）
  @Builder
  structureFailCard() {
    Column() {
      Text(t($r('app.string.at_team_detail_topology')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 16, bottom: 8 })
      Text(this.structureFailMsg.length > 0
        ? this.structureFailMsg : t($r('app.string.at_team_no_data')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.status_error'))
        .width('100%')
        .wordBreak(WordBreak.BREAK_ALL)
      Row() {
        Text(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsChip)
          .fontColor(Color.White)
      }
      .height(44)
      .padding({ left: 14, right: 14 })
      .borderRadius(22)
      .backgroundColor($r('app.color.status_error'))
      .margin({ top: 10 })
      .justifyContent(FlexAlign.Center)
      .onClick((): void => {
        void this.loadAll(false);
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.danger_bg'))
  }

  // 中栏：拓扑 + 千锻 + Manager 摘要（齿轮 → 设置；节点 → 右栏详情）
  @Builder
  topologyPane() {
    if (this.conn === null) {
      TeamNoConnView()
    } else {
      if (this.undoName.length > 0) {
        TeamUndoBanner({ name: this.undoName, onUndo: (): void => { void this.undoTeam(); } })
      }
      if (this.structure !== null && this.structure.treeSource === 'room-fallback') {
        TeamFallbackBanner()
      }
      if (this.hasToken && this.adminLoading && this.admin === null) {
        TeamAdminLoadingView()
      }
      if (this.hasToken && this.admin === null && this.adminFailCount >= 2 && !this.adminLoading) {
        TeamAdminFailCard({ failCount: this.adminFailCount,
          onRetry: (): void => { void this.loadAll(false); } })
      }
      if (this.structure === null && this.structureFailCount > 0) {
        this.structureFailCard()
      }
      TeamTopologyPane({
        teamName: this.teamTitle(),
        description: this.teamDesc(),
        memberCount: this.memberCountForPane(),
        readyText: this.readyText(),
        leaderText: this.leaderText(),
        heartbeatText: this.hbText(),
        sections: this.teamSections(),
        workers: this.admin !== null ? this.admin.workers : [],
        spawnData: this.spawnsData,
        selectedWorker: this.selectedWorker,
        selectedManager: this.selectedManager,
        managers: this.managersOf(),
        l1: this.isL1(),
        showConfig: this.isL1() && this.teamInfo() !== null,
        emptyText: this.treeEmptyText(),
        onGear: (): void => { this.view = 'settings'; },
        onWorker: (name: string): void => { this.onWorkerTap(name); },
        onManager: (name: string): void => { this.onManagerTap(name); },
        onMillforge: (): void => { this.openMillforge(); }
      })
    }
  }

  @Builder
  midpaneScroll() {
    Scroll() {
      Column() {
        Column()
          .width('100%')
          .height(UiTokens.secondaryTopInset)
        this.topologyPane()
      }
      .width('100%')
      .constraintSize({ minHeight: '100%' })
      .padding({ top: 0, bottom: UiTokens.secondaryEndInset })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Auto)
    .align(Alignment.Top)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
  }

  // 最右栏：Worker 详情 / Manager 详情 / 团队设置 三态
  @Builder
  rightBody() {
    if (this.view === 'worker' && this.selectedWorker.length > 0) {
      TeamWorkerDetail({
        workerName: this.selectedWorker,
        group: this.selectedGroup(),
        info: this.workerOf(this.selectedWorker),
        team: this.detailTeamOf(this.selectedWorker),
        l1: this.isL1(),
        spawns: this.spawnsOf(this.selectedWorker),
        preferCenter: false,
        canConfigModel: this.isL1(),
        pageW: this.pageW,
        onModelConfig: (): void => { this.openWorkerConfig(); },
        conn: this.conn,
        onChanged: (): void => { void this.loadAll(true); }
      })
    } else if (this.view === 'manager') {
      TeamManagerPane({
        manager: this.managerOf(this.selectedManager),
        managerName: this.selectedManager,
        l1: this.isL1(),
        isDark: this.isDark,
        conn: this.conn,
        onModelConfig: (): void => { this.openManagerModel(); },
        onEditConfig: (kind: string): void => {
          this.dialogOpsInstance().openManagerConfig(this.selectedManager, kind);
        },
        onChanged: (): void => { void this.loadAll(true); }
      })
    } else {
      Text(t($r('app.string.at_team_detail_empty')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .textAlign(TextAlign.Center)
        .padding({ top: 48 })
    }
  }

  @Builder
  settingsPane() {
    TeamFormSheet({
      mode: 'config',
      team: this.teamInfo(),
      conn: this.conn,
      workers: this.admin !== null ? this.admin.workers : [],
      humans: this.admin !== null ? this.admin.humans : [],
      modelUnion: this.modelUnion,
      sheetTitle: this.settingsTitle(),
      showDanger: this.isL1(),
      deleteBusy: this.busy.length > 0,
      standaloneWorkers: this.standaloneWorkersOf(),
      onAddWorker: (name: string): void => { void this.addStandaloneWorker(name); },
      onDelete: (): void => { this.confirmDeleteTeam(); },
      onClose: (): void => { this.view = 'topology'; },
      onSaved: (): void => { this.view = 'topology'; void this.loadAll(true); }
    })
  }

  @Builder
  rightPane() {
    if (this.view === 'settings' && this.teamInfo() !== null) {
      Column() {
        Column()
          .width('100%')
          .height(UiTokens.secondaryTopInset)
        Column() {
          this.settingsPane()
        }
        .width('100%')
        .layoutWeight(1)
        .clip(true)
        .borderRadius(16)
        .backgroundColor($r('app.color.card_surface'))
      }
      .width('100%')
      .height('100%')
      // 水平边距不在此处加：外 Row 的 pageHMargin(16) 已给左右 16vp，
      // 中/右卡间距 = Row space(TEAM_PANE_GAP 12vp)，再加左 padding 会成 24vp
      .padding({ bottom: UiTokens.secondaryEndInset })
    } else {
      Scroll() {
        Column() {
          Column()
            .width('100%')
            .height(UiTokens.secondaryTopInset)
          this.rightBody()
        }
        .width('100%')
        .constraintSize({ minHeight: '100%' })
        .padding({ top: 0, bottom: UiTokens.secondaryEndInset })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
    }
  }

  // 单栏页内二级层返回条（44vp）；文案 = 插件 PaneHeader「返回」（≤4 汉字硬约束）
  @Builder
  backBar() {
    Row() {
      Image($r('app.media.chevron_right'))
        .width(16)
        .height(16)
        .fillColor($r('app.color.text_primary_strong'))
        .rotate({ angle: 180 })
      Text(t($r('app.string.common_back')))
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .margin({ left: 4 })
    }
    .width('100%')
    .height(44)
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.backToTopology();
    })
  }

  @Builder
  compactBody() {
    if (this.view === 'topology') {
      this.midpaneScroll()
    } else if (this.view === 'settings' && this.teamInfo() !== null) {
      Column() {
        Column()
          .width('100%')
          .height(UiTokens.secondaryTopInset)
        this.backBar()
        Column() {
          this.settingsPane()
        }
        .width('100%')
        .layoutWeight(1)
        .clip(true)
        .borderRadius(16)
        .backgroundColor($r('app.color.card_surface'))
      }
      .width('100%')
      .height('100%')
      .padding({ bottom: UiTokens.secondaryEndInset })
    } else {
      Scroll() {
        Column() {
          Column()
            .width('100%')
            .height(UiTokens.secondaryTopInset)
          this.backBar()
          this.rightBody()
        }
        .width('100%')
        .constraintSize({ minHeight: '100%' })
        .padding({ top: 0, bottom: UiTokens.secondaryEndInset })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
    }
  }

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(this.teamTitle())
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
        if (this.twoPane()) {
          // 两栏：中栏 320–360vp + 右栏 ≥520vp（内容区 ≥852vp 才进）
          Row({ space: TEAM_PANE_GAP }) {
            Column() {
              this.midpaneScroll()
            }
            .width(this.midW())
            .height('100%')
            Column() {
              this.rightPane()
            }
            .layoutWeight(1)
            .constraintSize({ minWidth: TEAM_RIGHT_MIN })
            .height('100%')
          }
          .width(this.contentW())
          .height('100%')
        } else {
          Column() {
            this.compactBody()
          }
          .width('100%')
          .height('100%')
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .padding({
        left: UiTokens.pageHMargin,
        right: UiTokens.pageHMargin
      })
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
        scrollEffectStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        },
      },
      content: {
        // 背景与模糊交给平台（沉浸 blur）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），返回箭头由 HDS 托管
        stackBuilder: (): void => {
          this.customTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
