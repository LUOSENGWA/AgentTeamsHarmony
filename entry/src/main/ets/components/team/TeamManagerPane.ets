/*
 * 最右栏 · Manager 详情面板（工作台插件 manage/ManagerDetailPane.tsx 1:1）。
 *
 * 卡片顺序 1:1：头部 → 非 L1 警告卡 → 状态卡（含 L1 生命周期：唤醒/休眠
 * desired-state + 重启 #1473 确认）→ 容器日志卡（L1 门控，默认收起零拨号，
 * 点击才加载）→ 模型连通性卡（懒加载 GET model-status + GET health；探测走
 * POST gateway-probe 异步 202 → 轮询回执；404/405 旧控制器整卡隐藏）→
 * 摘要卡 ×6（模型配置 / SOUL.md / AGENTS.md / Skills /
 * MCP / Env；L1 可点进编辑，非 L1 仅展示）→ Manager 配置内联卡
 * （心跳 / 空闲超时 / 通知频道，三值比对 dirty，整对象替换保存）。
 * 完整 spec 经 fetchManagerFull 挂载即取（失败 = 各卡诚实显「未配置」）。
 * 编辑入口：模型 = 既有 managerModelSheet；其余 5 项 = onEditConfig(kind)
 * 单弹窗 5 页签（移动端形态差异，插件为 5 独立 Modal）。
 *
 * 行为保持拆分：本文件只保留组件壳——对外 props 签名不变、
 * @State 唯一事实源、managerName 代际复位与迟到丢弃（切 Manager 清态）、
 * 取数/探测/轮询/写动作/重启确认框栅栏/错误分档/toast 编排。纯逻辑迁
 * services/team-manager/managerCore（摘要/探测门/回执匹配/配置体/日志状态）、
 * 文案迁 services/team-manager/managerText；展示分区迁 components/team-manager/
 * （头部+警告、状态+生命周期、日志、模型连通性、模型卡+摘要卡+配置内联卡）。
 * 约束保留：kvRow 单参对象字面量（ManagerStatusCard）、cfgField/configCard
 * 单参对象字面量（ManagerConfigSection）；旧 cfgField 三处按值传状态已清除。
 * 行为保持对照见 scripts/selftest/10-panels-split.mjs。
 */
import { t, tf } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import {
  ManagerInfo,
  ManagerFullDetail,
  ManagerConfigDetail,
  fetchManagerFull,
  updateManager,
  restartManager,
  managerLogErrorKind,
  ManagerModelStatus,
  ManagerModelHealth,
  ManagerProbeQueued,
  fetchManagerModelStatus,
  fetchManagerModelHealth,
  probeManagerModel,
  managerConnErrKind
} from '../../services/AtTeam';
import { LogLine, fetchDockerLogs } from '../../services/AtOps';
import { showToast } from '../PromptUtil';
import { ManagerHeader } from '../team-manager/ManagerHeader';
import { ManagerStatusCard } from '../team-manager/ManagerStatusCard';
import { ManagerLogsCard } from '../team-manager/ManagerLogsCard';
import { ManagerModelConnCard } from '../team-manager/ManagerModelConnCard';
import {
  ManagerConfigInlineCard,
  ManagerDocCards,
  ManagerModelCard
} from '../team-manager/ManagerConfigSection';
import {
  MCONN_POLL_MS,
  MCONN_POLL_TRIES,
  managerCfgBodyOf,
  managerCfgDirtyOf,
  managerLogsStateOf,
  managerProbeAllowedOf,
  managerProbeMatchedOf,
  managerProbePendingOf,
  managerStateBodyOf
} from '../../services/team-manager/managerCore';
import {
  managerActFailTextOf,
  managerDocSummaryTextOf,
  managerEnvSummaryTextOf,
  managerMcpSummaryTextOf,
  managerModelSummaryTextOf,
  managerProbeFailNoteOf,
  managerProbeForbiddenNoteOf,
  managerProbeQueuedNoteOf,
  managerRestartSentToastOf,
  managerSavedToastOf,
  managerSkillsSummaryTextOf,
  managerStateToastTextOf
} from '../../services/team-manager/managerText';

function waitMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => {
      resolve();
    }, ms);
  });
}

@Component
export struct TeamManagerPane {
  @Prop manager: ManagerInfo | null = null;
  // 切换 manager → 复位草稿/日志/配置并重新取完整 spec（loadedFor 防
  // aboutToAppear 与 @Watch 首帧双触发）
  @Prop @Watch('onManagerNameChange') managerName: string = '';
  @Prop l1: boolean = false;
  @Prop isDark: boolean = false;
  conn: AtConnection | null = null;
  onModelConfig: () => void = (): void => {};
  onEditConfig: (kind: string) => void = (_kind: string): void => {};
  onChanged: () => void = (): void => {};

  @State full: ManagerFullDetail | null = null;
  @State fullLoading: boolean = false;
  // 日志卡（插件 ManagerLogsCard 状态机：idle/loading/ok/missing/forbidden/error）
  @State logsOpen: boolean = false;
  @State logsState: string = 'idle';
  @State logsLines: LogLine[] = [];
  @State logsMsg: string = '';
  // L1 生命周期（'wake' | 'sleep' | 'restart'，进行中全禁）
  @State acting: string = '';
  // Manager 配置内联卡（三值比对 dirty）
  @State cfgHeartbeat: string = '';
  @State cfgIdle: string = '';
  @State cfgChannel: string = '';
  @State cfgSaving: boolean = false;
  // 模型连通性卡（懒加载；'loading' | 'ok' | 'forbidden' | 'error' | 'hidden'）
  // hidden = 404/405（老控制器未注册端点）→ 整卡隐藏，不报错
  @State mconnState: string = 'loading';
  @State mconnConfigured: boolean = false;
  @State mconnModel: string = '';
  // health report 原样字段（status ok|failed|unknown；unknown = 未探测/未知，非失败）
  @State mconnStatus: string = '';
  @State mconnReason: string = '';
  @State mconnCheckedRaw: string = '';
  // 探测 403（无权限）→ 卡保留但无探测按钮 + 诚实文案
  @State mconnProbeForbidden: boolean = false;
  @State mconnProbing: boolean = false;
  @State mconnProbeNote: string = '';
  @State mconnMsg: string = '';
  @State mconnHealthErr: string = '';
  private mconnProbeAtMs: number = 0;
  private loadedFor: string = '';
  private lastResetFor: string = '';

  aboutToAppear(): void {
    this.onManagerNameChange();
  }

  private onManagerNameChange(): void {
    if (this.managerName === this.lastResetFor) {
      return;
    }
    this.lastResetFor = this.managerName;
    this.loadedFor = '';
    this.full = null;
    this.cfgHeartbeat = '';
    this.cfgIdle = '';
    this.cfgChannel = '';
    this.logsOpen = false;
    this.logsState = 'idle';
    this.logsLines = [];
    this.logsMsg = '';
    this.mconnState = 'loading';
    this.mconnConfigured = false;
    this.mconnModel = '';
    this.mconnStatus = '';
    this.mconnReason = '';
    this.mconnCheckedRaw = '';
    this.mconnProbeForbidden = false;
    this.mconnProbing = false;
    this.mconnProbeNote = '';
    this.mconnMsg = '';
    this.mconnHealthErr = '';
    this.mconnProbeAtMs = 0;
    void this.loadFull(false);
    void this.loadModelConn();
  }

  private async loadFull(force: boolean): Promise<void> {
    const c: AtConnection | null = this.conn;
    const name: string = this.managerName;
    if (c === null || name.length === 0) {
      this.fullLoading = false;
      return;
    }
    if (!force && this.loadedFor === name) {
      return;
    }
    this.fullLoading = true;
    try {
      const f: ManagerFullDetail = await fetchManagerFull(c, name);
      if (this.managerName !== name) {
        return;
      }
      this.full = f;
      this.syncCfgFromFull(f);
      this.loadedFor = name;
    } catch (e) {
      // 旧 Controller / 无端点 → full 保持 null，各卡诚实显「未配置」
      if (this.managerName === name) {
        this.full = null;
        this.loadedFor = name;
      }
    }
    if (this.managerName === name) {
      this.fullLoading = false;
    }
  }

  // 配置草稿同步：用户已改（dirty）时不覆盖（保留输入），否则从 full 重置
  private syncCfgFromFull(f: ManagerFullDetail): void {
    if (this.cfgDirty()) {
      return;
    }
    const b: ManagerConfigDetail | null = f.config;
    this.cfgHeartbeat = b !== null ? b.heartbeatInterval : '';
    this.cfgIdle = b !== null ? b.workerIdleTimeout : '';
    this.cfgChannel = b !== null ? b.notifyChannel : '';
  }

  // ── 模型连通性（懒加载：打开 Manager 详情才拨号；只读，不写任何配置）──
  // 契约：GET model-status（configured/model）→ GET health（Report 原生字段）；
  // 404/405 = 旧控制器 → 整卡隐藏；403 = 卡可见无探测按钮；其余 = 卡内错误+重试
  private async loadModelConn(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const name: string = this.managerName;
    if (c === null || name.length === 0) {
      this.mconnState = 'hidden';
      return;
    }
    this.mconnState = 'loading';
    this.mconnMsg = '';
    this.mconnHealthErr = '';
    this.mconnProbeForbidden = false;
    this.mconnProbeNote = '';
    try {
      const ms: ManagerModelStatus = await fetchManagerModelStatus(c, name);
      if (this.managerName !== name) {
        return;
      }
      this.mconnConfigured = ms.configured;
      this.mconnModel = ms.model;
      this.mconnState = 'ok';
    } catch (e) {
      if (this.managerName !== name) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const kind: string = managerConnErrKind(err);
      if (kind === 'missing') {
        // 老控制器无该端点（404/405）→ 整卡隐藏，不报错、不影响其它区块
        this.mconnState = 'hidden';
        return;
      }
      this.mconnMsg = err.message;
      this.mconnState = kind === 'forbidden' ? 'forbidden' : 'error';
      return;
    }
    await this.loadModelHealth();
  }

  private async loadModelHealth(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const name: string = this.managerName;
    if (c === null || name.length === 0) {
      return;
    }
    try {
      const h: ManagerModelHealth = await fetchManagerModelHealth(c, name);
      if (this.managerName !== name) {
        return;
      }
      this.applyHealth(h);
    } catch (e) {
      if (this.managerName !== name) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const kind: string = managerConnErrKind(err);
      if (kind === 'forbidden') {
        this.mconnState = 'forbidden';
        this.mconnMsg = err.message;
      } else if (kind === 'error') {
        // 网络/5xx → 卡内轻量错误 + 重试（不阻塞详情其它区块）
        this.mconnHealthErr = err.message;
      } else {
        // 混合代际：model-status 在、health 路由缺 → 状态留空按「尚未探测」呈现，
        // 不虚构探测记录、也不报错
        this.mconnStatus = '';
        this.mconnReason = '';
        this.mconnCheckedRaw = '';
      }
    }
  }

  private applyHealth(h: ManagerModelHealth): void {
    this.mconnStatus = h.status;
    this.mconnReason = h.reason;
    this.mconnCheckedRaw = h.checkedAt;
  }

  // 探测按钮：异步 202（queued）→ 轮询 health 回执就地刷新；防重入 + 403 只读
  private async doProbe(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const name: string = this.managerName;
    const now: number = Date.now();
    if (c === null || name.length === 0
      || !managerProbeAllowedOf(now, this.mconnProbeAtMs, this.mconnProbing, this.mconnState)) {
      return;
    }
    this.mconnProbeAtMs = now;
    this.mconnProbing = true;
    this.mconnProbeNote = '';
    this.mconnHealthErr = '';
    const beforeStatus: string = this.mconnStatus;
    const beforeChecked: string = this.mconnCheckedRaw;
    try {
      const q: ManagerProbeQueued = await probeManagerModel(c, name);
      if (this.managerName !== name) {
        return;
      }
      // 契约（http.go:306 → worker_gateway_probe.go:47-49 → harness_health.go:65-91）
      // 恒为 202 pending；若上游改成同步 200 则直接透出 message（不臆造）
      const pending: boolean = managerProbePendingOf(q);
      this.mconnProbeNote = managerProbeQueuedNoteOf(q, pending);
      if (pending) {
        await this.pollProbeResult(c, name, q.requestId, beforeStatus, beforeChecked);
      }
    } catch (e) {
      if (this.managerName !== name) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const kind: string = managerConnErrKind(err);
      if (kind === 'missing') {
        // 探测端点 404/405 → 与 model-status 同口径：整卡隐藏
        this.mconnState = 'hidden';
        return;
      }
      if (kind === 'forbidden') {
        // 403 不吞：卡保留、撤掉探测按钮、诚实说明（需管理员/负责人）
        this.mconnProbeForbidden = true;
        this.mconnProbeNote = managerProbeForbiddenNoteOf();
        return;
      }
      // 400/409/5xx/网络 → 原样透出服务端 message（不伪造成功）
      this.mconnProbeNote = managerProbeFailNoteOf(err);
    } finally {
      if (this.managerName === name) {
        this.mconnProbing = false;
      }
    }
  }

  private async pollProbeResult(c: AtConnection, name: string, requestId: string,
    beforeStatus: string, beforeChecked: string): Promise<void> {
    // 循环内不写 @State（codelinter hp-arkui-no-state-var-access-in-loop）：
    // 命中回执先落局部变量，循环结束一次性刷新卡片
    let received: ManagerModelHealth | null = null;
    for (let i = 0; i < MCONN_POLL_TRIES; i++) {
      await waitMs(MCONN_POLL_MS);
      if (this.managerName !== name) {
        return;
      }
      let h: ManagerModelHealth | null = null;
      try {
        h = await fetchManagerModelHealth(c, name);
      } catch (e) {
        // 回执读取失败不覆盖已知状态；保留「已提交」提示，下次打开/重试再读
        continue;
      }
      if (this.managerName !== name) {
        return;
      }
      if (h === null) {
        continue;
      }
      if (managerProbeMatchedOf(h, requestId, beforeStatus, beforeChecked)) {
        received = h;
        break;
      }
    }
    if (received === null) {
      return;
    }
    this.mconnHealthErr = '';
    this.applyHealth(received);
    this.mconnProbeNote = '';
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  // ── L1 生命周期（唤醒/休眠 desired-state；重启 #1473）──
  private async doState(target: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    const name: string = this.managerName;
    if (c === null || name.length === 0 || this.acting.length > 0) {
      return;
    }
    this.acting = target === 'Running' ? 'wake' : 'sleep';
    const body: Record<string, Object | null> = managerStateBodyOf(target);
    const r = await updateManager(c, name, body);
    if (this.managerName !== name) {
      return;
    }
    if (!r.ok) {
      this.toast(managerActFailTextOf(r.failText));
    } else {
      this.toast(managerStateToastTextOf(target));
      this.onChanged();
      void this.loadFull(true);
    }
    this.acting = '';
  }

  // 重启二次确认栅栏（窗口级 AlertDialog；确认后才 POST restart）
  private confirmRestart(): void {
    const name: string = this.managerName;
    this.getUIContext().showAlertDialog({
      title: tf($r('app.string.at_mgr_restart_title'), name),
      message: t($r('app.string.at_mgr_restart_msg')),
      autoCancel: true,
      buttons: [
        {
          value: t($r('app.string.common_cancel')),
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {}
        },
        {
          value: t($r('app.string.at_mgr_restart')),
          fontColor: $r('app.color.status_error'),
          action: (): void => {
            void this.doRestart();
          }
        }
      ]
    });
  }

  private async doRestart(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const name: string = this.managerName;
    if (c === null || name.length === 0 || this.acting.length > 0) {
      return;
    }
    this.acting = 'restart';
    const r = await restartManager(c, name);
    if (this.managerName !== name) {
      return;
    }
    if (!r.ok) {
      this.toast(managerActFailTextOf(r.failText));
    } else {
      this.toast(managerRestartSentToastOf());
      this.onChanged();
      void this.loadFull(true);
    }
    this.acting = '';
  }

  // ── 容器日志（默认收起零拨号；点击才加载；刷新 = 展开 + 重取）──
  private toggleLogs(): void {
    this.logsOpen = !this.logsOpen;
    if (this.logsOpen && this.logsState === 'idle') {
      void this.loadLogs();
    }
  }

  private refreshLogs(): void {
    this.logsOpen = true;
    void this.loadLogs();
  }

  private async loadLogs(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const name: string = this.managerName;
    if (c === null || name.length === 0) {
      return;
    }
    this.logsState = 'loading';
    try {
      const lines: LogLine[] = await fetchDockerLogs(c, name);
      if (this.managerName !== name) {
        return;
      }
      this.logsLines = lines;
      this.logsState = 'ok';
    } catch (e) {
      if (this.managerName !== name) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const kind: string = managerLogErrorKind(err);
      this.logsState = managerLogsStateOf(kind);
      if (this.logsState === 'error') {
        this.logsMsg = err.message;
      }
    }
  }

  // ── Manager 配置（三值比对 dirty；整对象替换保存）──
  private cfgDirty(): boolean {
    return managerCfgDirtyOf(this.full, this.cfgHeartbeat, this.cfgIdle, this.cfgChannel);
  }

  private async saveCfg(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const name: string = this.managerName;
    if (c === null || name.length === 0 || this.cfgSaving || !this.cfgDirty()) {
      return;
    }
    this.cfgSaving = true;
    const body: Record<string, Object | null> = managerCfgBodyOf(this.cfgHeartbeat, this.cfgIdle, this.cfgChannel);
    const r = await updateManager(c, name, body);
    this.cfgSaving = false;
    if (this.managerName !== name) {
      return;
    }
    if (!r.ok) {
      this.toast(managerActFailTextOf(r.failText));
      return;
    }
    this.toast(managerSavedToastOf());
    this.onChanged();
    void this.loadFull(true);
  }

  // ── UI（卡序与拆分前 1:1；各分区组件持有 @Prop 快照 + 回调上抛）─────────────

  build() {
    Column() {
      ManagerHeader({
        manager: this.manager,
        managerName: this.managerName,
        l1: this.l1,
        isDark: this.isDark
      })
      ManagerStatusCard({
        manager: this.manager,
        l1: this.l1,
        isDark: this.isDark,
        acting: this.acting,
        onState: (target: string): void => {
          void this.doState(target);
        },
        onRestart: (): void => {
          this.confirmRestart();
        }
      })
      if (this.l1) {
        ManagerLogsCard({
          logsOpen: this.logsOpen,
          logsState: this.logsState,
          logsLines: this.logsLines,
          logsMsg: this.logsMsg,
          isDark: this.isDark,
          onToggle: (): void => {
            this.toggleLogs();
          },
          onRefresh: (): void => {
            this.refreshLogs();
          },
          onRetry: (): void => {
            void this.loadLogs();
          }
        })
      }
      if (this.mconnState !== 'hidden') {
        ManagerModelConnCard({
          mconnState: this.mconnState,
          mconnConfigured: this.mconnConfigured,
          mconnModel: this.mconnModel,
          mconnStatus: this.mconnStatus,
          mconnReason: this.mconnReason,
          mconnCheckedRaw: this.mconnCheckedRaw,
          mconnProbeForbidden: this.mconnProbeForbidden,
          mconnProbing: this.mconnProbing,
          mconnProbeNote: this.mconnProbeNote,
          mconnMsg: this.mconnMsg,
          mconnHealthErr: this.mconnHealthErr,
          manager: this.manager,
          full: this.full,
          isDark: this.isDark,
          onProbe: (): void => {
            void this.doProbe();
          },
          onRetry: (): void => {
            void this.loadModelConn();
          }
        })
      }
      ManagerModelCard({
        l1: this.l1,
        isDark: this.isDark,
        summary: managerModelSummaryTextOf(this.manager, this.full, this.fullLoading),
        onModelConfig: (): void => {
          this.onModelConfig();
        }
      })
      ManagerDocCards({
        l1: this.l1,
        isDark: this.isDark,
        soulSummary: managerDocSummaryTextOf(this.full, 'soul', this.fullLoading),
        agentsSummary: managerDocSummaryTextOf(this.full, 'agents', this.fullLoading),
        skillsSummary: managerSkillsSummaryTextOf(this.full, this.fullLoading),
        mcpSummary: managerMcpSummaryTextOf(this.full, this.fullLoading),
        envSummary: managerEnvSummaryTextOf(this.full, this.fullLoading),
        onEditConfig: (kind: string): void => {
          this.onEditConfig(kind);
        }
      })
      ManagerConfigInlineCard({
        l1: this.l1,
        isDark: this.isDark,
        cfgHeartbeat: this.cfgHeartbeat,
        cfgIdle: this.cfgIdle,
        cfgChannel: this.cfgChannel,
        cfgSaving: this.cfgSaving,
        dirty: this.cfgDirty(),
        onHeartbeat: (v: string): void => {
          this.cfgHeartbeat = v;
        },
        onIdle: (v: string): void => {
          this.cfgIdle = v;
        },
        onChannel: (v: string): void => {
          this.cfgChannel = v;
        },
        onSave: (): void => {
          void this.saveCfg();
        }
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
