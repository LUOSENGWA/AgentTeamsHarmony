/*
 * Worker 展开详情（拆分自 TeamPage workerDetail 全段）：
 * 状态行 / 心跳行 / Skill·MCP / 四资源面板（Coding CLI、LLM 调优、资源五页签、
 * 运行配置）/ 唤醒休眠 / spawn 递归树 / 检查点卡（仅 qwenpaw 运行时拨号）/
 * 审批四模式。
 *
 * 状态内聚：检查点 cp*、审批 approval*、运行时版本 nodeVer、写路径 busy
 * 全部随本组件生命周期；workerName 切换（@Watch）或挂载（aboutToAppear）
 * 时取审批 + 判定检查点可用性 + L1 拨号运行时版本（Web nodeVer effect 同款）。
 * 挂载：管理页 ManageTeamDetail 行内宿主 ManageWorkerDetailHost / 人员详情页整页（TeamMemberListPage）/
 * 团队详情右栏（TeamDetailPage）；旧 TeamTree 行内联实现已清理。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { BP_LG } from '../../theme/Breakpoints';
import { t, tf } from '../../services/I18n';
import {
  WorkerInfo, WorkerSpawnGroup, SpawnNode, McpServerInfo, CheckpointNode, CheckpointGraph,
  fetchCheckpointGraph, fetchCheckpointStatus, fetchWorkerApprovalEffective,
  setWorkerApprovalEffective, httpStatusOf, approvalUpstreamGone, approvalLabel,
  wakeWorker, workerEnvHidden, probeWorkspaceFilesSupported,
  WorkerPluginInfo, fetchWorkerPlugins,
  TeamMutResult, httpStatusOfText, workerExternallyManaged
} from '../../services/AtTeam';
import { fetchWorkerLoopStatus } from '../../services/AtChat';
import { AtConnection } from '../../services/ConnectionStore';
import { NodeVersion, fetchNodeVersion } from '../../services/AtNodeVersion';
import { WorkerCodingCliPanel } from '../WorkerCodingCliPanel';
import { WorkerLlmTuningPanel } from '../WorkerLlmTuningPanel';
import { WorkerResourcePanel } from '../WorkerResourcePanel';
import { WorkerRcPanel } from '../WorkerRcPanel';
import { WorkerSurfaceRcPanel } from '../WorkerSurfaceRcPanel';
import { fetchRuntimeSurface, isGoneErr, RuntimeSurface } from '../../services/AtRuntimeSurface';
import { WorkerEnvPanel } from '../WorkerEnvPanel';
import { WorkerWorkspaceFilesPanel } from '../WorkerWorkspaceFilesPanel';
import { WorkerPluginsPanel } from '../WorkerPluginsPanel';
import { RuntimeUpgradePanel } from '../RuntimeUpgradePanel';
import { CodingRunsPanel } from '../CodingRunsPanel';
import { ModelEditDialog } from '../ModelEditDialog';
import { showToast } from '../PromptUtil';
import { SheetGate, moduleDialogOptions } from '../SheetGate';
import { SheetDiag } from '../SheetDiag';
import { DialogFrame } from '../DialogFrame';
import { chipTag, isQwenpawRuntime, runtimeGated } from './TeamHelpers';
import { RuntimeHandoffCard } from './RuntimeHandoffCard';
import { hostContext } from '../../services/HostContext';
import {
  cpErrorStateOf, imageOf, mcpServersOf, resPanelRuntimeOf, runtimeOf, skillsListOf,
  teamOf, topCheckpointNodesOf
} from '../../services/worker-detail/workerDetailCore';
import {
  approvalLoadNoteOf, approvalSetFailToastOf, lifecycleActionFailTextOf, resCardTitleOf
} from '../../services/worker-detail/workerDetailText';
import { WorkerDetailHeader } from '../worker-detail/WorkerDetailHeader';
import { WorkerDetailModelCard } from '../worker-detail/WorkerDetailModelCard';
import { WorkerDetailInfoRows } from '../worker-detail/WorkerDetailInfoRows';
import { WorkerDetailLifecycle } from '../worker-detail/WorkerDetailLifecycle';
import { WorkerDetailResourceCards } from '../worker-detail/WorkerDetailResourceCards';
import { WorkerDetailSpawns } from '../worker-detail/WorkerDetailSpawns';
import { WorkerDetailCheckpoint } from '../worker-detail/WorkerDetailCheckpoint';
import { WorkerDetailApproval } from '../worker-detail/WorkerDetailApproval';

@Component
export struct TeamWorkerDetail {
  // 选中 Worker（切换触发 @Watch 复位 + 重取）
  @Prop @Watch('onWorkerChange') workerName: string = '';
  // 拓扑树分组（phase/runtime/role 回退源；CR 字段以 info 为准；
  // @Prop：分栏模式详情栏实例不随切换重建，轮询/切换都要重渲）
  @Prop group: WorkerSpawnGroup = new WorkerSpawnGroup();
  // Worker CR（admin.workers 按名回找；null = 仅树侧可见）
  @Prop info: WorkerInfo | null = null;
  // 所属团队回退值（info.team 为空时显示；页面/树按归属算好）
  @Prop team: string = '';
  // L1 账号（controller token）→ 唤醒/审批/运行时版本/CLI·调优面板
  @Prop l1: boolean = false;
  @Prop spawns: SpawnNode[] = [];
  // 节点绑定半模态已停用（窗口级对话框无居中/底部形态之分），保留属性兼容宿主传参
  @Prop preferCenter: boolean = false;
  // 模型配置卡可点（宿主提供 L1 大弹窗入口时为 true；人员详情页未接线时只读）
  @Prop canConfigModel: boolean = false;
  // 宿主页面宽度（资源卡弹窗尺寸分档：手机 92% / 平板 720 / 2in1 960）
  @Prop pageW: number = 0;
  onModelConfig: () => void = (): void => {};
  conn: AtConnection | null = null;
  // 写路径成功后的页面级静默重取
  onChanged: () => void = (): void => {};
  // 长内容半模态（Skill 列表 / MCP 服务器明细：内联截断，点按展开）：节点绑定半模态在
  // NavDestination 子树内会被框架立即关闭，改窗口级对话框；gate 实例保留仅取日志标签
  private skillsGate: SheetGate = new SheetGate('team.worker.skills');
  private mcpGate: SheetGate = new SheetGate('team.worker.mcp');
  // 资源卡大弹窗（运行配置 / Coding CLI / LLM 调优 / 环境变量 / 资源管理）
  private resGate: SheetGate = new SheetGate('team.worker.res');
  private resDialogId: number = -1;
  @State resCard: string = '';
  // 模型配置弹窗（ModelEditDialog 自持 frame；gate 仅取日志标签）
  private modelEditGate: SheetGate = new SheetGate('team.worker.modeledit');
  private modelEditDialogId: number = -1;
  // 对话框 id（openCustomDialog 返回值，closeCustomDialog 用；-1 = 未打开）
  private skillsDialogId: number = -1;
  private mcpDialogId: number = -1;

  // 检查点（点开检查点卡才拨号）
  @State cpOpen: boolean = false;
  @State cpState: string = ''; // '' | loading | nonsupport | unavailable | upgrade | error | ok
  @State cpText: string = '';
  @State cpNodes: CheckpointNode[] = [];
  @State cpAutoOn: boolean = false;
  @State cpAutoN: number = 0;
  @State cpSnapN: number = 0;
  @State cpSafetyN: number = 0;
  @State cpTotalN: number = 0;
  // 审批（#1216 + upstreamGone 判定）
  @State approvalLevel: string = '';
  @State approvalLoading: boolean = false;
  @State approvalNote: string = '';
  // loop 预算（按 1:1 Worker 房间 session 查激活 loop；空 = 无端点/无 session，整行不显）
  @State loopState: string = '';
  @State loopModeName: string = '';
  // 运行时版本（per-node exec 探测；L1 only，服务侧 10min 缓存）
  @State nodeVer: NodeVersion | null = null;
  @State nodeVerErr: string = '';
  // 写路径互斥（审批 / 唤醒休眠 / 重启）
  @State busy: string = '';
  // ensure-ready 双 404 = 旧控制器无该路由 → 隐藏入口（不报错）
  @State ensureReadyUnsupported: boolean = false;
  // surface 探针：非 qwenpaw 运行时按 surface 端点可达性决定是否出运行配置卡
  // （2xx = 出卡；404/405 = 该运行时未提供配置面 → 隐藏；其余错误 = 出卡，面板内报错+重试）
  @State surfaceReady: boolean = false;
  // wfiles 版本门（Web ResourceCards wfilesSupported 同形）：能力探测通过才出
  // 「工作区文件」卡（老控制器 404 / kube 503 / 越权 → 隐藏，不报错；
  // qwenpawOnly 卡 → 非 qwenpaw 运行时不付探测成本）
  @State wfilesSupported: boolean = false;
  // plugins 版本门（wfiles 探针同形；Web ResourceCards plugins 卡 available 字段
  // 同源）：GET /workers/{n}/plugins 2xx 才出只读卡（404 / 其余错误 → 隐藏，
  // 不报错；qwenpawOnly 卡 → 非 qwenpaw 运行时不付探测成本）
  @State pluginsSupported: boolean = false;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx);
    this.themeListener = (snap: ThemeSnapshot): void => {
      void snap;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    void this.loadDetails();
  }

  aboutToDisappear(): void {
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // Worker 切换：复位检查点/审批面后重取（Web alive 守卫同款——
  // 异步落盘前校验 workerName 未再切换）
  private onWorkerChange(): void {
    this.cpOpen = false;
    this.cpState = '';
    this.loopState = '';
    this.loopModeName = '';
    this.surfaceReady = false;
    this.wfilesSupported = false;
    this.pluginsSupported = false;
    void this.loadDetails();
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  // 审批（401/403 换友好文案、404/502 留精确诊断，都渲染进警告行；
  // 其余超时等保持静默不抢详情面）+ 非 qwenpaw 检查点直接标不可用（不拨号）
  // + L1 运行时版本探测（in-flight 去重在服务侧）
  private async loadDetails(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const name: string = this.workerName;
    this.approvalNote = '';
    if (runtimeGated(this.runtimeNow())) {
      // 非 qwenpaw：审批四档不可用（插件 runtimeGuard），不拨号
      this.approvalLoading = false;
    } else {
      this.approvalLoading = true;
      try {
        this.approvalLevel = await fetchWorkerApprovalEffective(c, name);
      } catch (e) {
        const err: Error = e instanceof Error ? e : new Error(String(e));
        const st: number = httpStatusOf(err);
        // 401/403 → 权限文案；upstreamGone（404/502）→ 精确诊断；其余静默（见 workerDetailText）
        this.approvalNote = approvalLoadNoteOf(st, approvalUpstreamGone(err), err.message);
      } finally {
        this.approvalLoading = false;
      }
    }
    if (this.workerName !== name) {
      return;
    }
    // surface 探针：非 qwenpaw 且有 runtime 时探测 GET /runtimes/{rt}/surface
    // （404/405 = 无配置面 → 卡隐藏；网络等其它错误 → 卡仍出，面板内报错+重试）
    const rt: string = this.runtimeNow();
    if (!isQwenpawRuntime(rt) && rt.length > 0) {
      this.surfaceReady = false;
      void fetchRuntimeSurface(c, rt).then((s: RuntimeSurface): void => {
        void s;
        if (this.workerName !== name) {
          return;
        }
        this.surfaceReady = true;
      }).catch((e: Error): void => {
        if (this.workerName !== name) {
          return;
        }
        this.surfaceReady = isGoneErr(e) ? false : true;
      });
    }
    // wfiles 探针（Web ResourceCards wfilesSupported effect 同形）：
    // qwenpaw 运行时（含 runtime 未上报）才探测——卡本身 qwenpawOnly，
    // 非 qwenpaw 不出卡、不付探测成本
    if (!runtimeGated(rt)) {
      this.wfilesSupported = false;
      void probeWorkspaceFilesSupported(c, name).then((ok: boolean): void => {
        if (this.workerName === name) {
          this.wfilesSupported = ok;
        }
      }).catch((e: Error): void => {
        if (this.workerName === name) {
          this.wfilesSupported = false;
        }
      });
      // plugins 探针（同条件同块）：2xx = 出只读卡；404 / 其余错误 = 隐藏。
      // 探针即取数（列表端点无专用 probe 子路由），面板打开后自行重拉保新鲜
      void fetchWorkerPlugins(c, name).then((list: WorkerPluginInfo[]): void => {
        void list;
        if (this.workerName === name) {
          this.pluginsSupported = true;
        }
      }).catch((e: Error): void => {
        if (this.workerName === name) {
          this.pluginsSupported = false;
        }
      });
    }
    if (this.group.runtime.length > 0 && !isQwenpawRuntime(this.group.runtime)) {
      this.cpState = 'nonsupport';
    }
    this.nodeVer = null;
    this.nodeVerErr = '';
    if (this.l1 && this.info !== null) {
      void this.fetchNodeVer(name, this.group.runtime, this.info.image);
    }
    void this.loadLoopStatus(name);
  }

  // loop 预算：session_id = matrix:{roomID}（Web WorkerDetailPane 同口径）；
  // 404 / 无 session / 网络失败 → 两字段留空 = 整行不显（诚实降级）
  private async loadLoopStatus(name: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    const w: WorkerInfo | null = this.info;
    if (c === null || w === null || w.roomID.length === 0) {
      return;
    }
    const s = await fetchWorkerLoopStatus(c, name, `matrix:${w.roomID}`);
    if (this.workerName !== name) {
      return;
    }
    if (s === null) {
      this.loopState = '';
      this.loopModeName = '';
      return;
    }
    this.loopState = s.state;
    this.loopModeName = s.mode !== null ? s.mode.name : '';
  }

  private async fetchNodeVer(name: string, runtime: string, image: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      const v: NodeVersion = await fetchNodeVersion(c, 'worker', name, runtime, image, false);
      if (this.workerName === name) {
        this.nodeVer = v;
        this.nodeVerErr = '';
      }
    } catch (e) {
      if (this.workerName === name) {
        this.nodeVer = null;
        this.nodeVerErr = e instanceof Error ? e.message : String(e);
      }
    }
  }

  private async loadCheckpoint(name: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.cpState = 'loading';
    this.cpNodes = [];
    this.cpAutoN = 0;
    this.cpSnapN = 0;
    this.cpSafetyN = 0;
    this.cpTotalN = 0;
    try {
      const graph: CheckpointGraph = await fetchCheckpointGraph(c, name, 100);
      this.cpNodes = topCheckpointNodesOf(graph.nodes, 5);
      this.cpAutoN = graph.summary.auto;
      this.cpSnapN = graph.summary.snapshots;
      this.cpSafetyN = graph.summary.safety;
      this.cpTotalN = graph.summary.total;
      this.cpState = 'ok';
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      // 错误分档：'QwenPaw 2.1' → unavailable；'HTTP 404' → upgrade；其余 → error（见 workerDetailCore）
      const state: string = cpErrorStateOf(msg);
      if (state === 'error') {
        this.cpState = 'error';
        this.cpText = msg;
      } else {
        this.cpState = state;
      }
    }
    // auto_enabled 走 /status（失败静默）
    try {
      const st = await fetchCheckpointStatus(c, name);
      if (this.workerName === name) {
        this.cpAutoOn = st.autoEnabled;
      }
    } catch (e) {
      // 保持默认 false
    }
  }

  private async setApproval(level: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    const name: string = this.workerName;
    if (c === null || name.length === 0 || this.busy.length > 0 ||
      runtimeGated(this.runtimeNow())) {
      return;
    }
    this.busy = 'approval';
    try {
      const lv: string = await setWorkerApprovalEffective(c, name, level);
      const applied: string = lv.length > 0 ? lv : level;
      this.approvalLevel = applied;
      this.approvalNote = '';
      this.toast(tf($r('app.string.at_appr_set_done'), name, approvalLabel(applied)));
    } catch (e) {
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const st: number = httpStatusOf(err);
      if (st === 401 || st === 403) {
        this.approvalNote = t($r('app.string.at_appr_perm_error'));
      } else {
        this.toast(approvalSetFailToastOf(err.message));
      }
    } finally {
      this.busy = '';
    }
  }

  private async wakeSleep(name: string, action: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy.length > 0) {
      return;
    }
    if (workerExternallyManaged(this.info)) {
      this.toast(t($r('app.string.at_team_worker_external_managed')));
      return;
    }
    this.busy = `lifecycle:${name}`;
    try {
      const r: TeamMutResult = await wakeWorker(c, name, action);
      if (!r.ok) {
        // #1824：服务端拒绝（外部托管 409 / 403 / 5xx / 网络）→ 如实透出，不报成功
        this.toast(lifecycleActionFailTextOf(r.failText));
        this.onChanged();
        return;
      }
      if (action === 'wake') {
        this.toast(tf($r('app.string.at_team_wake_done'), name));
      } else {
        this.toast(tf($r('app.string.at_team_sleep_done'), name));
      }
      this.onChanged();
    } catch (e) {
      this.toast(lifecycleActionFailTextOf(e instanceof Error ? e.message : ''));
    } finally {
      this.busy = '';
    }
  }

  // 重启（#1473）：POST /workers/{name}/restart（authz=wake；停容器失败 502
  // 原样透出；容器不存在仍 Restarting——UI 无需特殊分支）
  private confirmRestart(): void {
    const name: string = this.workerName;
    this.getUIContext().showAlertDialog({
      title: tf($r('app.string.at_team_restart_title'), name),
      message: t($r('app.string.at_team_restart_msg')),
      autoCancel: true,
      buttons: [
        {
          value: t($r('app.string.common_cancel')),
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {}
        },
        {
          value: t($r('app.string.at_team_restart')),
          fontColor: $r('app.color.status_error'),
          action: (): void => { void this.doRestart(name); }
        }
      ]
    });
  }

  private async doRestart(name: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy.length > 0) {
      return;
    }
    if (workerExternallyManaged(this.info)) {
      this.toast(t($r('app.string.at_team_worker_external_managed')));
      return;
    }
    this.busy = 'restart';
    try {
      const r: TeamMutResult = await wakeWorker(c, name, 'restart');
      if (!r.ok) {
        this.toast(lifecycleActionFailTextOf(r.failText));
        this.onChanged();
        return;
      }
      this.toast(tf($r('app.string.at_team_restarted'), name));
      this.onChanged();
    } catch (e) {
      this.toast(lifecycleActionFailTextOf(e instanceof Error ? e.message : ''));
    } finally {
      this.busy = '';
    }
  }

  // 拉起就绪（ensure-ready；旧控制器回落 ready，双 404 = 隐藏入口）
  private async ensureReady(name: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy.length > 0) {
      return;
    }
    if (workerExternallyManaged(this.info)) {
      this.toast(t($r('app.string.at_team_worker_external_managed')));
      return;
    }
    this.busy = 'ensureReady';
    try {
      const r: TeamMutResult = await wakeWorker(c, name, 'ensure-ready');
      if (r.ok) {
        this.toast(tf($r('app.string.at_team_ensure_ready_done'), name));
        this.onChanged();
        return;
      }
      if (httpStatusOfText(r.failText) === 404) {
        // 旧控制器无 ensure-ready → 一次性回退 ready；双 404 = 无该路由 → 隐藏入口（不报错）
        const r2: TeamMutResult = await wakeWorker(c, name, 'ready');
        if (r2.ok) {
          this.toast(tf($r('app.string.at_team_ensure_ready_done'), name));
          this.onChanged();
        } else if (httpStatusOfText(r2.failText) === 404) {
          this.ensureReadyUnsupported = true;
        } else {
          this.toast(lifecycleActionFailTextOf(r2.failText));
          this.onChanged();
        }
        return;
      }
      // 其余拒绝（403 / 409 / 5xx / 网络）如实透出，不本地假装成功
      this.toast(lifecycleActionFailTextOf(r.failText));
      this.onChanged();
    } catch (e) {
      this.toast(lifecycleActionFailTextOf(e instanceof Error ? e.message : ''));
    } finally {
      this.busy = '';
    }
  }

  // ---------- 展示/弹窗辅助（纯派生已迁 services/worker-detail；此处仅留薄包装） ----------

  // 当前运行时（info.runtime 非空优先，回退拓扑树分组；口径见 workerDetailCore.runtimeOf）
  private runtimeNow(): string {
    return runtimeOf(this.info, this.group.runtime);
  }

  // 检查点卡展开/折叠 + 首次拨号（旧 detailCheckpoint onClick 逻辑逐行等价；cp* 状态仍在壳）
  private toggleCheckpoint(): void {
    if (this.cpState === 'nonsupport') {
      return;
    }
    this.cpOpen = !this.cpOpen;
    if (this.cpOpen && this.cpState === '') {
      void this.loadCheckpoint(this.workerName);
    }
  }

  // 资源卡弹窗标题（旧 cardTitleOf 语义；卡定义/顺序见 workerDetailText.resCardsOf）
  private cardTitleOf(id: string): string {
    return resCardTitleOf(runtimeGated(this.runtimeNow()), this.surfaceReady,
      this.wfilesSupported, this.pluginsSupported, workerEnvHidden(this.info), id);
  }

  // ---------- build ----------

  build() {
    Column() {
      WorkerDetailHeader({
        workerName: this.workerName,
        group: this.group,
        info: this.info,
        l1: this.l1,
        nodeVer: this.nodeVer,
        nodeVerErr: this.nodeVerErr
      })
      WorkerDetailModelCard({
        info: this.info,
        canConfigModel: this.canConfigModel,
        l1: this.l1,
        isDark: this.isDark,
        onConfigModel: (): void => {
          this.openModelEditCard();
        }
      })
      Text(t($r('app.string.common_status')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 14, bottom: 2 })
      WorkerDetailInfoRows({
        info: this.info,
        group: this.group,
        team: this.team,
        loopState: this.loopState,
        loopModeName: this.loopModeName,
        onOpenSkills: (): void => {
          this.openSkillsSheet();
        },
        onOpenMcp: (): void => {
          this.openMcpSheet();
        }
      })
      // 资源卡（插件 ResourceCards 一格一卡：运行配置 / Coding CLI / LLM 调优 /
      // 环境变量与网关 / 资源管理；点卡开窗口级大弹窗，内容懒挂载）
      WorkerDetailResourceCards({
        gated: runtimeGated(this.runtimeNow()),
        envHidden: workerEnvHidden(this.info),
        surfaceReady: this.surfaceReady,
        wfilesSupported: this.wfilesSupported,
        pluginsSupported: this.pluginsSupported,
        onOpen: (id: string): void => {
          this.openResCard(id);
        }
      })
      // 生命周期状态（#1805/#367/#1824）：更新中/重试中/生命周期失败/镜像拉取失败/
      // 外部托管说明；无信号时组件内不渲染，节点序列与改造前逐字节一致
      WorkerDetailLifecycle({
        info: this.info,
        group: this.group,
        l1: this.l1,
        busy: this.busy,
        ensureReadyUnsupported: this.ensureReadyUnsupported,
        onLifecycle: (action: string): void => {
          void this.wakeSleep(this.workerName, action);
        },
        onRestart: (): void => {
          this.confirmRestart();
        },
        onEnsureReady: (): void => {
          void this.ensureReady(this.workerName);
        }
      })
      // 运行时切换卡（Web WorkerDetailPane 同位：状态卡之后、检查点卡之前）；
      // L1 门 + 404/405（老控制器无路由）卡内自隐藏
      if (this.l1) {
        RuntimeHandoffCard({
          workerName: this.workerName,
          runtime: this.runtimeNow(),
          l1: true,
          isDark: this.isDark,
          conn: this.conn,
          onChanged: (): void => { this.onChanged(); }
        })
      }
      WorkerDetailSpawns({
        spawns: this.spawns,
        workerName: this.workerName
      })
      WorkerDetailCheckpoint({
        cpOpen: this.cpOpen,
        cpState: this.cpState,
        cpText: this.cpText,
        cpNodes: this.cpNodes,
        cpAutoOn: this.cpAutoOn,
        cpAutoN: this.cpAutoN,
        cpSnapN: this.cpSnapN,
        cpSafetyN: this.cpSafetyN,
        cpTotalN: this.cpTotalN,
        isDark: this.isDark,
        onToggle: (): void => {
          this.toggleCheckpoint();
        }
      })
      WorkerDetailApproval({
        approvalLevel: this.approvalLevel,
        approvalLoading: this.approvalLoading,
        approvalNote: this.approvalNote,
        busy: this.busy,
        runtime: this.runtimeNow(),
        isDark: this.isDark,
        onPick: (level: string): void => {
          void this.setApproval(level);
        }
      })
      // worker 维度编码执行记录（Web WorkerChats「Coding CLI」tab 同数据同源渲染，
      // 客户端按 run.worker 过滤；404 = 旧控制器无此端点，面板自带空态）
      CodingRunsPanel({
        isDark: this.isDark,
        pageW: this.pageW,
        workerFilter: this.workerName
      })
        .margin({ top: 12 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  private openSkillsSheet(): void {
    // 嵌入 TeamPage 的组件无 pageW 口径 → 底部形态（92% 宽）
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.skillsGate, false, (): void => { this.skillsSheetContent(); }
    )).then((id: number): void => {
      this.skillsDialogId = id;
      SheetDiag.log('dlg-opened', `team.worker.skills id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'team.worker.skills');
    });
  }

  private openMcpSheet(): void {
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.mcpGate, false, (): void => { this.mcpSheetContent(); }
    )).then((id: number): void => {
      this.mcpDialogId = id;
      SheetDiag.log('dlg-opened', `team.worker.mcp id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'team.worker.mcp');
    });
  }

  // 页面级 builder → frame 直接包在 builder 内
  @Builder
  skillsSheetContent() {
    DialogFrame({
      title: t($r('app.string.at_team_skills_all')),
      content: (): void => {
        this.skillsSheetBody();
      }
    })
  }

  @Builder
  skillsSheetBody() {
    Flex({ wrap: FlexWrap.Wrap, direction: FlexDirection.Row }) {
      ForEach(skillsListOf(this.info), (s: string) => {
        chipTag(s, $r('app.color.card_bg'), $r('app.color.text_primary_strong'), 8)
      }, (s: string) => `sk:${s}`)
    }
    .width('100%')
  }

  @Builder
  mcpSheetContent() {
    DialogFrame({
      title: t($r('app.string.at_team_mcp_all')),
      content: (): void => {
        this.mcpSheetBody();
      }
    })
  }

  @Builder
  mcpSheetBody() {
    Column() {
      ForEach(mcpServersOf(this.info), (m: McpServerInfo) => {
        Column() {
          Row() {
            Text(m.name)
              .fontSize(UiTokens.fsSecondary)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary_strong'))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (m.transport.length > 0) {
              chipTag(m.transport, $r('app.color.card_bg'), $r('app.color.text_tertiary'), 8)
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          Text(m.url)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ top: 2 })
            .wordBreak(WordBreak.BREAK_ALL)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .margin({ top: 10 })
      }, (m: McpServerInfo) => `mcpsh:${m.name}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // 资源卡大弹窗统一走 moduleDialogOptions 口径（仓内 20+ 窗口级对话框同一出口）：
  // 窄屏 92% 宽贴底 / 宽屏 60% 宽居中、高 = 窗口去安全区 80%。
  // 此前自定 options 用数值 vp 宽（720/960）+ 窄屏 92% 高，与已验证
  // 口径不一致且点卡无反应；插件口径（Modal 宽 720 + maxWidth 100vw-32px、
  // narrow 走 NarrowSheet）映射到本 SDK 即「百分比宽按窗口定、窄屏贴底」，与
  // moduleDialogOptions 一致（d.ts：width/height 百分比参照所在窗口宽高）。
  private openResCard(id: string): void {
    this.resCard = id;
    void this.getUIContext().getPromptAction()
      .openCustomDialog(moduleDialogOptions(
        this.resGate, this.pageW >= BP_LG, (): void => {
          this.resSheet();
        }
      ))
      .then((dialogId: number): void => {
        this.resDialogId = dialogId;
        SheetDiag.log('dlg-opened', `${this.resGate.label}:${id} id=${dialogId}`);
      })
      .catch((e: Error): void => {
        SheetDiag.log('dlg-error:' + e.message, this.resGate.label);
      });
  }

  private closeResCard(): void {
    if (this.resDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.resDialogId);
      this.resDialogId = -1;
    }
    this.resCard = '';
  }

  // 模型配置弹窗（插件 WorkerDetailPane openModelModal → ModelEditModal 同位）：
  // ModelEditDialog 自持 DialogFrame，每次打开新实例（aboutToAppear 复位 + 拉取）
  private openModelEditCard(): void {
    void this.getUIContext().getPromptAction()
      .openCustomDialog(moduleDialogOptions(
        this.modelEditGate, this.pageW >= BP_LG, (): void => {
          this.modelEditSheet();
        }
      ))
      .then((dialogId: number): void => {
        this.modelEditDialogId = dialogId;
        SheetDiag.log('dlg-opened', `${this.modelEditGate.label} id=${dialogId}`);
      })
      .catch((e: Error): void => {
        SheetDiag.log('dlg-error:' + e.message, this.modelEditGate.label);
      });
  }

  private closeModelEditCard(): void {
    if (this.modelEditDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.modelEditDialogId);
      this.modelEditDialogId = -1;
    }
  }

  @Builder
  modelEditSheet() {
    ModelEditDialog({
      workerName: this.workerName,
      runtime: this.runtimeNow(),
      l1: this.l1,
      onClose: (): void => {
        this.closeModelEditCard();
      },
      onChanged: (): void => {
        this.onChanged();
      }
    })
  }

  @Builder
  resSheet() {
    if (this.resCard === 'cfg' || this.resCard === 'llm' || this.resCard === 'env') {
      // 三面板 sheet=true 时自持 DialogFrame（保存/重置的 dirty/saving 态在
      // 面板 @State，宿主 build 期读不到 → 不能宿主包 frame 再传按钮；
      // HumanFilesTrashPanel 同先例）。宿主只出标题与关闭回调
      this.resSheetPanel()
    } else {
      DialogFrame({
        title: this.cardTitleOf(this.resCard),
        onClose: (): void => {
          this.closeResCard();
        },
        // 'res' 资源卡内部自带 5 页签 → noScroll + 面板 sheet 高度链
        // （WorkerResourcePanel 根/内 Column height 100% + Tabs layoutWeight）
        // 让页签条吸顶、各页签内容独立滚动
        noScroll: this.resCard === 'res',
        content: (): void => {
          this.resCardBody()
        }
      })
    }
  }

  // cfg/env/llm 三卡自持 frame 的弹窗分支（见 resSheet 注释）
  @Builder
  resSheetPanel() {
    if (this.resCard === 'cfg') {
      if (isQwenpawRuntime(this.runtimeNow())) {
        WorkerRcPanel({
          workerName: this.workerName,
          l1: this.l1,
          runtime: this.runtimeNow(),
          sheet: true,
          sheetTitle: this.cardTitleOf('cfg'),
          sheetOnClose: (): void => {
            this.closeResCard();
          },
          onChanged: (): void => {
            this.onChanged();
          }
        })
      } else {
        // 非 qwenpaw：surface 驱动配置面（端点族 /controller/api/，不带 /v1）
        WorkerSurfaceRcPanel({
          runtime: this.runtimeNow(),
          member: this.workerName,
          isDark: this.isDark,
          l1: this.l1,
          sheet: true,
          sheetTitle: this.cardTitleOf('cfg'),
          sheetOnClose: (): void => {
            this.closeResCard();
          },
          onChanged: (): void => {
            this.onChanged();
          }
        })
      }
    } else if (this.resCard === 'llm') {
      WorkerLlmTuningPanel({
        workerName: this.workerName,
        l1: this.l1,
        sheet: true,
        sheetTitle: this.cardTitleOf('llm'),
        sheetOnClose: (): void => {
          this.closeResCard();
        },
        onChanged: (): void => {
          this.onChanged();
        }
      })
    } else if (this.resCard === 'env') {
      WorkerEnvPanel({
        workerName: this.workerName,
        l1: this.l1,
        runtime: this.runtimeNow(),
        sheet: true,
        sheetTitle: this.cardTitleOf('env'),
        sheetOnClose: (): void => {
          this.closeResCard();
        },
        onChanged: (): void => {
          this.onChanged();
        }
      })
    }
  }

  @Builder
  resCardBody() {
    if (this.resCard === 'cli') {
      WorkerCodingCliPanel({
        workerName: this.workerName,
        runtime: this.runtimeNow(),
        sheet: true,
        onChanged: (): void => {
          this.onChanged();
        }
      })
    } else if (this.resCard === 'wfiles') {
      WorkerWorkspaceFilesPanel({
        workerName: this.workerName,
        onChanged: (): void => {
          this.onChanged();
        }
      })
    } else if (this.resCard === 'plugins') {
      WorkerPluginsPanel({
        workerName: this.workerName,
        onChanged: (): void => {
          this.onChanged();
        }
      })
    } else if (this.resCard === 'res') {
      WorkerResourcePanel({
        workerName: this.workerName,
        team: teamOf(this.info, this.team),
        runtime: resPanelRuntimeOf(this.info),
        l1: this.l1,
        sheet: true,
        onChanged: (): void => {
          this.onChanged();
        }
      })
    } else if (this.resCard === 'upgrade') {
      // 单 worker 紧凑模式（workerName 给定）；runtime 透传 → 非 qwenpaw 只读提示；
      // image 透传 → 节点版本探测容器名消歧（与页头版本徽章同一取值）
      RuntimeUpgradePanel({
        conn: this.conn,
        isDark: this.isDark,
        workerName: this.workerName,
        runtime: this.runtimeNow(),
        image: imageOf(this.info)
      })
    }
  }

}
