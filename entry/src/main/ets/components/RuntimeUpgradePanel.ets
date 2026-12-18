// RuntimeUpgradePanel.ets —— 运行时升级面板（插件 frontend/src/components/RuntimeUpgradePanel.tsx 移植）
//
// 批量流（对齐插件统一列表 + 团队分组多选；插件单 Worker 模式已退役）：
// 检查更新（/upgrade/check-all + /api/v1/workers 团队目录）→ 团队分组多选列表
// （行内当前运行时版本 = check-all 容器内测量 current）→ 目标版本（VersionTablePicker，
// 全批次共享）→ 四道门预检（/upgrade/check?worker&version，checker --json：
// 版本解析 / 依赖钉定 / 兼容补丁 / 可选依赖；未过者置灰不可选 + 原因，自动取消勾选）
// → **二次确认（升级 = 生产变更操作，确认框展示 Worker 清单/目标版本/两阶段回滚语义）
// → /upgrade/run 批量触发（并发 ≤2，每 Worker 独立失败态，一个失败不阻塞其余）
// → 单个 AtPoller 3s 轮询 /upgrade/status 至全体终态 → 汇总（成功 N / 失败 M + 失败原因列表）。
//
// 两阶段就地升级语义（与插件一致，upgrade_api.py docstring/_run_cmd）：
//   阶段一 pre-restart：安装目标版本后 kill 应用 → 容器退出 → restart policy 拉起；
//   阶段二 post-start：entrypoint 启动自检（health gate），失败自动回滚旧版本。
//   state-file 为落盘事实，终态：success/rolled_back/rollback_failed/precheck_failed/failed。
//
// 数据面：Controller 直拨（AtUpgrade.ets）；读端点 404/不支持 = 降级空态，不透传红错。
// run 是唯一写操作：仅经确认对话框触发，绝不静默发起。
//
// 行为保持拆分：本文件只保留组件壳——@State 唯一事实源、L1 门、
// check-all / 四道门预检 / 批量触发与 3s 轮询 / 单 Worker 探测与轮询 / 确认框栅栏（showAlertDialog）/
// 错误与空态编排。纯逻辑迁 services/upgrade/upgradeCore（行/组/选择簿记/作业汇总/单 Worker 判定）、
// 文案与颜色迁 services/upgrade/upgradeText；展示分区迁 components/upgrade/（批量视图、单 Worker 视图、
// 作业卡）。身份优先门 `scopeAdmin + scopeIdentityOf` 与代际门（disposed / 在途 checking/gateChecking/
// batchRunning/sTriggering）原样保留；数据层 upgrade 端点仍走 effectiveControllerToken（AtUpgrade）。
// 行为保持对照见 scripts/selftest/10-panels-split.mjs。

import { t, tf } from '../services/I18n';
import { AtConnection } from '../services/ConnectionStore';
import { describeAtError } from '../services/ConnectionService';
import { scopeAdmin, scopeIdentityOf } from '../services/team/teamScope';
import { AtPoller } from '../services/AtPoller';
import {
  fetchUpgradeCheckAll,
  fetchUpgradeStatus,
  fetchUpgradeWorkers,
  fetchUpgradeCheck,
  runUpgrade,
  upgradePool,
  U_BATCH_CONCURRENCY,
  UpgradeCheckAll,
  UpgradeCheckAllWorker,
  UpgradeCheckResult,
  UpgradeRunHandle,
  UpgradeStatusResult,
  UpgradeWorkerDir,
  isUpgradeTerminal,
  statePhase,
  stateText
} from '../services/AtUpgrade';
import { fetchNodeVersion, NodeVersion } from '../services/AtNodeVersion';
import { resolvedCtlToken } from '../services/local/AtLocalCore';
import { accentColor } from '../theme/Accent';
import { showToast } from './PromptUtil';
import { ConfigurationConstant } from '@kit.AbilityKit';
import { UpgradeBatchView } from './upgrade/UpgradeBatchView';
import { UpgradeSingleView } from './upgrade/UpgradeSingleView';
import {
  UpgradeJob,
  UpgradeRow,
  activeJobNamesOf,
  buildUpgradeRows,
  cloneJobsOf,
  canPickOf,
  compatAssessOf,
  findCheckRowOf,
  finishTallyOf,
  gateBlockedReasonOf,
  jobOfMap,
  nextSelectionOf,
  nextVersionSelOf,
  pruneSelectionOf,
  rowByNameOf,
  rowEnabledOf,
  singleCurrentOf,
  singleJobActiveOf,
  singleStatusOf,
  singleTargetOf,
  toggleGroupSelectionOf,
  upgradeDisabledOf
} from '../services/upgrade/upgradeCore';
import {
  batchDoneToastOf,
  batchFailLineTextOf,
  singleDoneFailToastOf,
  singleDoneOkToastOf,
  singleProbeFailTextOf,
  upgradeCheckErrOf
} from '../services/upgrade/upgradeText';

// status 轮询间隔：进行中 3s、终态停
const U_POLL_MS: number = 3000;
// 单 worker 紧凑模式轮询间隔（插件 SingleWorkerBody usePoller 5000ms 同值）
const U_SINGLE_POLL_MS: number = 5000;

@Component
export struct RuntimeUpgradePanel {
  conn: AtConnection | null = null;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 单 worker 紧凑模式（插件 SingleWorkerBody；给定 = Worker 详情
  // 「运行时升级」卡）：仅检查更新 + 升级，无列表/勾选/批量/多版本选择；
  // '' = 原批量模式（OpsPage 挂载行为不变）
  workerName: string = '';
  // Worker 运行时（Worker 详情上下文透传）——非 qwenpaw → 确定性只读提示，免拨号
  runtime: string = '';
  // Worker 镜像（Worker 详情上下文透传）——节点版本探测的容器名多候选消歧（插件同参）
  image: string = '';

  // 检查更新
  @State checking: boolean = false;
  @State checked: boolean = false;
  @State checkErr: string = '';
  @State unsupported: boolean = false;
  @State rows: UpgradeRow[] = [];
  @State latestAll: string = '';
  @State latestCached: boolean = false;

  // 多选 + 目标版本（全批次共享）+ 四道门预检
  @State selected: string[] = [];
  @State targetVersion: string = '';
  @State gateChecking: boolean = false;
  @State gateVersion: string = '';   // 门结果对应的目标版本（不一致 = 过期）
  @State gates: Record<string, UpgradeCheckResult> = {};
  @State gateNote: string = '';

  // 批量执行 + 轮询 + 汇总
  @State batchRunning: boolean = false;
  @State batchSettled: boolean = false;
  @State jobs: Record<string, UpgradeJob> = {};
  @State batchDone: boolean = false;
  @State okCount: number = 0;
  @State failLines: string[] = [];

  // 单 worker 紧凑模式（插件 SingleWorkerBody 1:1；与批量 state 隔离，作业卡/轮询管线共用 jobs）
  @State sChecking: boolean = false;
  @State sChecked: boolean = false;
  @State sUnsupported: boolean = false;
  @State sCurrent: string = '';   // check-all 行容器内测量 current（'' = 未知）
  @State sLatest: string = '';
  // '' | 'available' | 'latest' | 'unknown'
  @State sStatus: string = '';
  // 检查更新请求级错误（check-all 调用失败；插件 checkError 同位）
  @State sCheckErr: string = '';
  // 行级错误（该 worker 探测失败 / 无 latest；插件 unknown 态原因，进禁用原因行）
  @State sCheckRowErr: string = '';
  @State sTriggering: boolean = false;
  // 节点版本探测（插件 fetchNodeVersion 同端点；current 的首选真值）
  @State sNodeVer: string = '';
  @State sNodeVerErr: string = '';
  // L1 只读门（服务层无 token 不拨号 = 插件 403 l1Denied 同判）
  @State sL1Denied: boolean = false;
  // 目标版本（插件 check?.latest 变化时重置为 latest；VersionTablePicker 可改）
  @State sVersionSel: string = '';

  private poller: AtPoller | null = null;
  // 组件销毁标记：异步探测落回时不再写 @State（插件 alive 同判）
  private disposed: boolean = false;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    // 单 worker 模式打开即拨节点版本（插件 SingleWorkerBody 挂载 effect 同形；
    // 批量模式被 isSingle 守卫挡住，行为不变）
    void this.probeSingleNode(false);
  }

  aboutToDisappear(): void {
    this.stopPolling();
    this.disposed = true;
  }

  // ---------- L1 门 ----------

  private hasL1(): boolean {
    if (this.conn === null) {
      return false;
    }
    // 身份优先：identity ok → permissionLevel===1；身份未知回旧口径（有管理员 token）。
    // 原裸看 controllerToken 在 admin token 被清空后会把 L1 管理员的升级面板整块隐藏。
    // 门控保留拆分前表达式（scopeAdmin + scopeIdentityOf；无裸 controllerToken 门 / 无 L3）；
    // 升级数据面（AtUpgrade/AtNodeVersion）内部走 effectiveControllerToken。
    return scopeAdmin(resolvedCtlToken(this.conn).length > 0, scopeIdentityOf(this.conn));
  }

  // ---------- 检查更新（check-all + worker 团队目录，目录失败降级不阻塞） ----------

  private async checkAll(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.checking) {
      return;
    }
    this.checking = true;
    this.checkErr = '';
    this.unsupported = false;
    try {
      const pDir: Promise<UpgradeWorkerDir[]> = fetchUpgradeWorkers(c);
      const res: UpgradeCheckAll = await fetchUpgradeCheckAll(c);
      let dir: UpgradeWorkerDir[] = [];
      try {
        dir = await pDir;
      } catch (e) {
        dir = []; // 团队目录取数失败 → 降级为 check-all 行（未分组），不透传红错
      }
      if (res.unsupported) {
        // Controller 版本不支持升级面 → 空态（灰字），不透传红错
        this.unsupported = true;
        this.rows = [];
        this.checked = true;
        return;
      }
      this.latestAll = res.latest !== null ? res.latest : '';
      this.latestCached = res.cached;
      this.checked = true;
      if (res.error.length > 0) {
        this.checkErr = res.error;
      }
      this.rows = buildUpgradeRows(dir, res.workers);
      this.pruneSelection();
    } catch (e) {
      this.checkErr = upgradeCheckErrOf(e as Error);
      this.checked = false;
    } finally {
      this.checking = false;
    }
  }

  // ---------- 多选簿记 ----------

  private setSelected(name: string, on: boolean): void {
    if (this.batchRunning) {
      return;
    }
    const row: UpgradeRow | null = rowByNameOf(this.rows, name);
    if (row === null || !rowEnabledOf(row, this.gates, this.batchRunning)) {
      return;
    }
    const prevCount: number = this.selected.length;
    const next: string[] = nextSelectionOf(this.selected, this.rows, this.gates, this.batchRunning, name, on);
    this.selected = next;
    // 首次勾选 → 目标版本自动取全局 latest（用户可在版本表里改）
    if (prevCount === 0 && next.length > 0 && this.targetVersion.length === 0) {
      this.targetVersion = this.latestAll.length > 0 ? this.latestAll : '';
      this.gateVersion = '';
      this.gateNote = '';
    }
  }

  private toggleGroup(rows: UpgradeRow[], on: boolean): void {
    if (this.batchRunning) {
      return;
    }
    this.selected = toggleGroupSelectionOf(this.selected, rows, this.gates, this.batchRunning, on);
  }

  // check-all 刷新后剪掉不再合法的选中（不支持/版本未知/门未过）
  private pruneSelection(): void {
    this.selected = pruneSelectionOf(this.selected, this.rows, this.gates, this.batchRunning);
  }

  // ---------- 四道门预检（并发 ≤2；未过者自动取消勾选） ----------

  private async precheckSelected(thenConfirm: boolean): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.gateChecking || this.selected.length === 0 || this.targetVersion.length === 0) {
      return;
    }
    this.gateChecking = true;
    this.gateNote = '';
    const ver: string = this.targetVersion;
    const names: string[] = this.selected.slice();
    const found: Record<string, UpgradeCheckResult> = {};
    await upgradePool(names, U_BATCH_CONCURRENCY, (name: string, index: number): Promise<void> => {
      return this.jobPrecheckOne(name, ver, found);
    });
    this.gateChecking = false;
    let passN: number = 0;
    let failN: number = 0;
    for (const n of names) {
      if (gateBlockedReasonOf(found, n).length > 0) {
        failN += 1;
      } else {
        passN += 1;
      }
    }
    // 门结果并入现表（新对象整体换引用，@State 一级可观察）；本轮未过且仍被选中的 worker 自动取消勾选
    const merged: Record<string, UpgradeCheckResult> = {};
    const prevKeys: string[] = Object.keys(this.gates);
    for (const k of prevKeys) {
      merged[k] = this.gates[k];
    }
    for (const n of names) {
      const r: UpgradeCheckResult | undefined = found[n];
      if (r !== undefined) {
        merged[n] = r;
      }
    }
    const next: string[] = [];
    for (const n of this.selected) {
      if (gateBlockedReasonOf(merged, n).length === 0) {
        next.push(n);
      }
    }
    this.gates = merged;
    this.gateVersion = ver;
    this.gateNote = tf($r('app.string.at_upgrade_gate_note'), passN, failN);
    this.selected = next;
    if (thenConfirm && next.length > 0) {
      this.showConfirm();
    }
  }

  private async jobPrecheckOne(name: string, ver: string, found: Record<string, UpgradeCheckResult>): Promise<void> {
    const c: AtConnection | null = this.conn;
    const res: UpgradeCheckResult = new UpgradeCheckResult();
    res.worker = name;
    res.container = `agentteams-worker-${name}`;
    res.version = ver;
    if (c === null) {
      found[name] = res;
      return;
    }
    try {
      found[name] = await fetchUpgradeCheck(c, name, ver);
    } catch (e) {
      res.error = (e as Error).message;
      found[name] = res;
    }
  }

  // ---------- 批量执行（触发并发 ≤2；每 Worker 独立失败态） ----------

  private confirmAndBatch(): void {
    if (this.batchRunning || this.selected.length === 0 || this.targetVersion.length === 0) {
      return;
    }
    // 门结果缺失或过期（版本变更）→ 先跑四道门预检，再进确认框
    if (this.gateVersion !== this.targetVersion) {
      void this.precheckSelected(true);
      return;
    }
    this.showConfirm();
  }

  // 二次确认栅栏（升级 = 生产变更操作：确认框展示 Worker 清单/目标版本/两阶段回滚语义；绝不静默发起）
  private showConfirm(): void {
    const names: string[] = this.selected.slice();
    const version: string = this.targetVersion;
    const shown: string[] = names.slice(0, 5);
    const more: string = names.length > 5 ? ` +${names.length - 5}` : '';
    const message: string = [
      tf($r('app.string.at_upgrade_confirm_batch_workers'), `${shown.join('、')}${more}`),
      tf($r('app.string.at_upgrade_confirm_target_v'), version),
      t($r('app.string.at_upgrade_confirm_warn'))
    ].join('\n\n');
    this.getUIContext().showAlertDialog({
      title: t($r('app.string.at_upgrade_confirm_title')),
      message: message,
      autoCancel: true,
      buttons: [
        {
          value: t($r('app.string.common_cancel')),
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {}
        },
        {
          value: t($r('app.string.at_upgrade_confirm_ok')),
          fontColor: accentColor(this.isDark),
          action: (): void => {
            void this.doBatchRun(names, version);
          }
        }
      ]
    });
  }

  private async doBatchRun(names: string[], version: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.batchRunning) {
      return;
    }
    this.batchRunning = true;
    this.batchSettled = false;
    this.batchDone = false;
    this.okCount = 0;
    this.failLines = [];
    const jobs: Record<string, UpgradeJob> = {};
    for (const n of names) {
      const j: UpgradeJob = new UpgradeJob();
      j.worker = n;
      j.target = version;
      jobs[n] = j;
    }
    this.jobs = jobs;
    await upgradePool(names, U_BATCH_CONCURRENCY, (name: string, index: number): Promise<void> => {
      return this.jobTriggerOne(name, version);
    });
    if (this.activeJobNames().length > 0) {
      this.startPolling();
    } else {
      this.finishBatch();
    }
  }

  private async jobTriggerOne(name: string, version: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    const j: UpgradeJob | undefined = this.jobs[name];
    if (c === null || j === undefined) {
      return;
    }
    try {
      const h: UpgradeRunHandle = await runUpgrade(c, name, version);
      j.triggered = true;
      j.jobId = h.jobId;
      j.state = h.state.length > 0 ? h.state : 'running';
      if (isUpgradeTerminal(j.state)) {
        j.terminal = true;
        if (j.state !== 'success') {
          j.reason = h.detail.length > 0 ? h.detail : j.state;
        }
      }
    } catch (e) {
      // 触发失败 = 该 worker 独立失败态，不阻塞其余
      j.triggered = false;
      j.terminal = true;
      j.reason = describeAtError(name, e as Error);
    }
    this.jobs = cloneJobsOf(this.jobs);
  }

  // ---------- 轮询（单 AtPoller 3s 覆盖全体进行中作业；终态停） ----------

  private activeJobNames(): string[] {
    return activeJobNamesOf(this.jobs);
  }

  private jobOf(name: string): UpgradeJob | null {
    return jobOfMap(this.jobs, name);
  }

  private stopPolling(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  private startPolling(): void {
    this.stopPolling();
    const poll: () => Promise<boolean> = async (): Promise<boolean> => {
      const c: AtConnection | null = this.conn;
      if (c === null) {
        return true; // 守卫跳过
      }
      const active: string[] = this.activeJobNames();
      if (active.length === 0) {
        this.finishBatch();
        return true;
      }
      await upgradePool(active, U_BATCH_CONCURRENCY, (name: string, index: number): Promise<void> => {
        return this.jobStatusOne(name);
      });
      if (this.activeJobNames().length === 0) {
        this.finishBatch();
      }
      return true;
    };
    this.poller = new AtPoller(poll, U_POLL_MS);
    this.poller.start();
  }

  private async jobStatusOne(name: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    const j: UpgradeJob | undefined = this.jobs[name];
    if (c === null || j === undefined || !j.triggered || j.terminal) {
      return;
    }
    try {
      const st: UpgradeStatusResult = await fetchUpgradeStatus(c, j.worker, j.jobId);
      const phase: string = statePhase(st.state);
      if (phase.length > 0) {
        j.state = phase;
      }
      const lines: string[] = stateText(st);
      if (lines.length > 0) {
        j.lines = lines;
      }
      if (isUpgradeTerminal(j.state)) {
        j.terminal = true;
        if (j.state !== 'success') {
          j.reason = j.lines.length > 0 ? j.lines[0] : j.state;
        }
      }
    } catch (e) {
      // 瞬态失败（容器重启中 / 404 job_not_found 已降级空态）：保留上次状态，下一轮再试
    }
    this.jobs = cloneJobsOf(this.jobs);
  }

  // ---------- 汇总（全体终态后：成功 N / 失败 M + 失败原因列表） ----------

  private finishBatch(): void {
    this.stopPolling();
    if (this.batchSettled) {
      return;
    }
    this.batchSettled = true;
    const tally = finishTallyOf(this.jobs);
    const fails: string[] = [];
    for (const f of tally.fails) {
      fails.push(batchFailLineTextOf(f.name, f.reason));
    }
    this.okCount = tally.ok;
    this.failLines = fails;
    this.batchDone = true;
    this.batchRunning = false;
    showToast(this.getUIContext(), batchDoneToastOf(tally.ok, fails.length));
    if (tally.ok > 0) {
      // 成功 → 重查组件表刷新 current（插件 success 清缓存口径）
      void this.checkAll();
    }
  }

  // ---------- 单 worker 紧凑模式（插件 SingleWorkerBody 1:1：检查更新 + 版本选择 + 升级，复用批量作业管线） ----------

  private isSingle(): boolean {
    return this.workerName.length > 0;
  }

  // 非 qwenpaw → 确定性只读提示（插件 SingleWorkerBody nonQwenpaw 同门，免拨号）
  private singleNonQwenpaw(): boolean {
    return this.runtime.length > 0 && this.runtime !== 'qwenpaw';
  }

  // 节点版本探测（插件 SingleWorkerBody 挂载 effect 同形）：
  // 当前版首选容器内测量（nodeVer），check-all 行 current 兜底（插件 current 同口径）。
  // L1 门：服务层无 token 直接 throw（= 插件 403 → l1Denied），此处免拨号直接置位。
  private async probeSingleNode(refresh: boolean): Promise<void> {
    if (this.isSingle() === false || this.singleNonQwenpaw()) {
      return;
    }
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.sNodeVer = '';
    this.sNodeVerErr = '';
    this.sL1Denied = false;
    if (!this.hasL1()) {
      this.sL1Denied = true;
      return;
    }
    try {
      const rt: string = this.runtime.length > 0 ? this.runtime : 'qwenpaw';
      const v: NodeVersion = await fetchNodeVersion(c, 'worker', this.workerName, rt, this.image, refresh);
      if (this.disposed) {
        return;
      }
      if (v.runtimeVersion.length > 0) {
        this.sNodeVer = v.runtimeVersion;
      } else if (v.runtimeVersionError.length > 0) {
        this.sNodeVerErr = v.runtimeVersionError;
      }
    } catch (e) {
      if (this.disposed) {
        return;
      }
      this.sNodeVerErr = singleProbeFailTextOf(e as Error);
    }
  }

  // 当前版真值（插件 current 同口径：nodeVer 优先，check-all 行 current 兜底）
  private singleCurrent(): string {
    return singleCurrentOf(this.sNodeVer, this.sCurrent);
  }

  // 检查更新：check-all（服务端 10min 缓存）取本 worker 行 → 本地匹配
  // （插件 doCheck 同判：current < latest = 可升级；worker 行 error / 无 latest = 降级 unknown）
  private async checkSingle(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.sChecking || this.sL1Denied) {
      return;
    }
    this.sChecking = true;
    this.sCheckErr = '';
    this.sCheckRowErr = '';
    this.sStatus = '';
    const prevLatest: string = this.sLatest;
    try {
      const res: UpgradeCheckAll = await fetchUpgradeCheckAll(c);
      if (this.disposed) {
        return;
      }
      if (res.unsupported) {
        this.sUnsupported = true;
        this.sChecked = true;
        this.sStatus = 'unknown';
        // 不支持升级面 → 检查行黄色 chip 人话说明（插件 checkErr Tag 同位），不渲染整行灰字
        this.sCheckErr = t($r('app.string.at_upgrade_unsupported'));
        return;
      }
      this.sChecked = true;
      this.sLatest = res.latest !== null ? res.latest : '';
      if (res.error.length > 0) {
        this.sCheckErr = res.error;
      }
      const row: UpgradeCheckAllWorker | null = findCheckRowOf(res.workers, this.workerName);
      const cur: string | null = row !== null ? row.current : null;
      this.sCurrent = cur !== null ? cur : '';
      // 行级降级（探测失败）→ unknown；无 current / 无 latest → unknown（无 latest 时行级原因取请求级）
      const outcome = singleStatusOf(cur, this.sLatest, row !== null ? row.error : '', this.sCheckErr);
      this.sStatus = outcome.status;
      this.sCheckRowErr = outcome.rowErr;
      // 插件 useEffect [check?.latest] 同语义：latest 变化 → 目标版本重置为 latest
      this.sVersionSel = nextVersionSelOf(prevLatest, this.sLatest, this.sVersionSel);
    } catch (e) {
      if (this.disposed) {
        return;
      }
      this.sCheckErr = upgradeCheckErrOf(e as Error);
      this.sChecked = false;
    } finally {
      this.sChecking = false;
    }
  }

  // 目标版本可选（插件 canPick 同判：检查出 latest）
  private canPick(): boolean {
    return canPickOf(this.sChecked, this.sUnsupported, this.sLatest);
  }

  // 当前目标版本（用户未改 = latest）
  private targetOf(): string {
    return singleTargetOf(this.sVersionSel, this.sLatest);
  }

  // 兼容性判定（本地计算；当前版未知 = unknown）
  private compatKind(): string {
    return compatAssessOf(this.targetOf(), this.singleCurrent()).kind;
  }

  // 升级禁用（插件 disabled 同判：!canPick / 状态 unknown / 目标=当前 / 触发中 / 作业进行中）
  private upgradeDisabled(): boolean {
    return upgradeDisabledOf(this.sTriggering, singleJobActiveOf(this.jobOf(this.workerName)),
      this.canPick(), this.sStatus, this.compatKind());
  }

  // 二次确认栅栏（插件 Modal 同构：目标版本 + 降级/跨大版本警告复现 + 破坏性操作说明）
  private confirmSingle(): void {
    if (this.upgradeDisabled()) {
      return;
    }
    const version: string = this.targetOf();
    if (version.length === 0) {
      return;
    }
    const compat = compatAssessOf(version, this.singleCurrent());
    const lines: string[] = [tf($r('app.string.at_upgrade_confirm_target_v'), version)];
    if (compat.kind === 'downgrade') {
      lines.push(tf($r('app.string.at_upgrade_compat_downgrade'), version, this.singleCurrent()));
    }
    if (compat.kind === 'cross-major') {
      lines.push(tf($r('app.string.at_upgrade_compat_cross'), compat.fromMajor.toString(),
        compat.toMajor.toString()));
    }
    lines.push(tf($r('app.string.at_upgrade_confirm_destructive'), this.workerName));
    const message: string = lines.join('\n\n');
    this.getUIContext().showAlertDialog({
      title: t($r('app.string.at_upgrade_confirm_title')),
      message: message,
      autoCancel: true,
      buttons: [
        {
          value: t($r('app.string.common_cancel')),
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {}
        },
        {
          // 确认钮=危险操作（插件 danger）：实底不透明，禁用观感不用框架 disabled
          value: t($r('app.string.at_upgrade_confirm_ok')),
          fontColor: $r('app.color.status_error'),
          action: (): void => {
            void this.doSingleRun(version);
          }
        }
      ]
    });
  }

  // 触发 + 跟踪（复用批量 UpgradeJob / jobStatusOne / AtPoller 管线；
  // 无多版本选择 → 目标恒 = latest）
  private async doSingleRun(version: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || singleJobActiveOf(this.jobOf(this.workerName))) {
      return;
    }
    this.sTriggering = true;
    const j: UpgradeJob = new UpgradeJob();
    j.worker = this.workerName;
    j.target = version;
    const jobs: Record<string, UpgradeJob> = {};
    jobs[this.workerName] = j;
    this.jobs = jobs;
    try {
      const h: UpgradeRunHandle = await runUpgrade(c, this.workerName, version);
      j.triggered = true;
      j.jobId = h.jobId;
      j.state = h.state.length > 0 ? h.state : 'running';
      if (isUpgradeTerminal(j.state)) {
        j.terminal = true;
        if (j.state !== 'success') {
          j.reason = h.detail.length > 0 ? h.detail : j.state;
        }
      }
    } catch (e) {
      // 触发失败 = 独立失败态（原因进作业卡）
      j.triggered = false;
      j.terminal = true;
      j.reason = describeAtError(this.workerName, e as Error);
    }
    this.sTriggering = false;
    this.jobs = cloneJobsOf(this.jobs);
    if (this.activeJobNames().length > 0) {
      this.startSinglePolling();
    } else {
      this.finishSingle();
    }
  }

  private startSinglePolling(): void {
    this.stopPolling();
    const poll: () => Promise<boolean> = async (): Promise<boolean> => {
      if (this.conn === null) {
        return true; // 守卫跳过
      }
      const active: string[] = this.activeJobNames();
      if (active.length === 0) {
        this.finishSingle();
        return true;
      }
      await this.jobStatusOne(active[0]);
      if (this.activeJobNames().length === 0) {
        this.finishSingle();
      }
      return true;
    };
    this.poller = new AtPoller(poll, U_SINGLE_POLL_MS);
    this.poller.start();
  }

  private finishSingle(): void {
    this.stopPolling();
    const j: UpgradeJob | null = this.jobOf(this.workerName);
    if (j === null) {
      return;
    }
    if (j.state === 'success') {
      showToast(this.getUIContext(), singleDoneOkToastOf(this.workerName));
      // 成功 → 当前版已变：绕过 10min 缓存重拨节点版本 + 重查（插件 refresh=true 同口径）
      void this.probeSingleNode(true);
      void this.checkSingle();
    } else {
      showToast(this.getUIContext(), singleDoneFailToastOf(this.workerName, j));
    }
  }

  build() {
    if (this.isSingle()) {
      UpgradeSingleView({
        conn: this.conn,
        isDark: this.isDark,
        workerName: this.workerName,
        runtime: this.runtime,
        sChecking: this.sChecking,
        sChecked: this.sChecked,
        sUnsupported: this.sUnsupported,
        sCurrent: this.sCurrent,
        sLatest: this.sLatest,
        sStatus: this.sStatus,
        sCheckErr: this.sCheckErr,
        sCheckRowErr: this.sCheckRowErr,
        sTriggering: this.sTriggering,
        sNodeVer: this.sNodeVer,
        sNodeVerErr: this.sNodeVerErr,
        sL1Denied: this.sL1Denied,
        sVersionSel: this.sVersionSel,
        job: this.jobOf(this.workerName),
        onProbe: (refresh: boolean): void => {
          void this.probeSingleNode(refresh);
        },
        onCheck: (): void => {
          void this.checkSingle();
        },
        onVersionChange: (v: string): void => {
          this.sVersionSel = v;
        },
        onConfirm: (): void => {
          this.confirmSingle();
        }
      })
    } else {
      UpgradeBatchView({
        conn: this.conn,
        isDark: this.isDark,
        hasL1: this.hasL1(),
        checking: this.checking,
        checked: this.checked,
        unsupported: this.unsupported,
        rows: this.rows,
        latestAll: this.latestAll,
        latestCached: this.latestCached,
        checkErr: this.checkErr,
        selected: this.selected,
        targetVersion: this.targetVersion,
        gateChecking: this.gateChecking,
        gates: this.gates,
        gateNote: this.gateNote,
        batchRunning: this.batchRunning,
        batchDone: this.batchDone,
        okCount: this.okCount,
        failLines: this.failLines,
        jobs: this.jobs,
        onCheckAll: (): void => {
          void this.checkAll();
        },
        onPrecheck: (): void => {
          void this.precheckSelected(false);
        },
        onTargetChange: (v: string): void => {
          this.targetVersion = v;
          // 目标版本变更 → 门结果过期（重新预检或批量触发时自动补跑）
          this.gateVersion = '';
          this.gateNote = '';
        },
        onConfirmAndBatch: (): void => {
          this.confirmAndBatch();
        },
        onSetSelected: (name: string, on: boolean): void => {
          this.setSelected(name, on);
        },
        onToggleGroup: (rows: UpgradeRow[], on: boolean): void => {
          this.toggleGroup(rows, on);
        }
      })
    }
  }
}
