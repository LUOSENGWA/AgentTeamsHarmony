/*
 * 运维页 · 编码执行记录段（只读）—— 移植 Web components/CodingRunsPanel.tsx 的
 * 数据形态与状态判定（timeFromRunFile / displayTime / statusVariant /
 * runWallSeconds / fmtDuration / fmtBytes 同源）。
 *
 * 数据：services/AtOps fetchCodingRuns / fetchCodingRunDetail
 *   GET /controller/api/v1/coding-runs（列表，30s 轮询）
 *   GET /controller/api/v1/coding-runs/{taskID}/runs/{run}?format=json（详情，按需）
 * 契约 = 控制器 internal/server/coding_runs.go（字段逐一对账，见 AtOps 注释）。
 *
 * 态：loading → ok / notDeployed（列表端点 404 = 旧控制器无此路由，
 * 「升级后自动开放」空态，不报错）/ error（手动刷新失败才显错误行）/
 * noconn（未连接）；空列表 = 空态。
 * 轮询：30s AtPoller（页面在屏 = tab 可见门控；App 前后台门控 + 失败退避内置）。
 * 详情：窗口级对话框（openCustomDialog + moduleDialogOptions，仓内 bindSheet
 * 失效口径）；打开即拉 ?format=json 包络（meta 网格 + 输入 prompt + 输出原始日志）。
 */

import { common } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { describeAtError } from '../services/ConnectionService';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { AtPoller } from '../services/AtPoller';
import {
  CodingRun, CodingRunDetail, CodingRunDetailMeta,
  fetchCodingRuns, fetchCodingRunDetail, isNotFoundErr
} from '../services/AtOps';
import { UiTokens } from '../theme/UiTokens';
import { BP_LG } from '../theme/Breakpoints';
import { WbSection } from './workbench/WbSection';
import { SheetGate, moduleDialogOptions } from './SheetGate';
import { SheetDiag } from './SheetDiag';
import { DialogFrame } from './DialogFrame';
import { hostContext } from '../services/HostContext';

const POLL_MS: number = 30000;   // 30s 静默轮询（与 Web usePoller 节拍一致）
const MONO: string = 'monospace';

// ---------- 纯展示 helper（与 Web 同名函数同源语义） ----------

// run-YYYYMMDD-HHMMSS.log → "YYYY-MM-DD HH:MM:SS"（文件名是容器本地钟、
// 时区不可知——原样展示文件名时间，不做时区假设）
const RUN_FILE_RE: RegExp = /^run-(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})\.log$/;

function timeFromRunFile(run: string): string {
  const m: RegExpExecArray | null = RUN_FILE_RE.exec(run);
  if (m === null) {
    return run;
  }
  return `${m[1]}-${m[2]}-${m[3]} ${m[4]}:${m[5]}:${m[6]}`;
}

// ISO(UTC) → 本地 "YYYY-MM-DD HH:MM:SS"；解析失败原样返回
function timeFromIso(iso: string): string {
  if (iso.length === 0) {
    return '';
  }
  const ms: number = Date.parse(iso);
  if (isNaN(ms)) {
    return iso;
  }
  const d: Date = new Date(ms);
  const p: (x: number) => string = (x: number): string => `${x}`.padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ` +
    `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
}

// 列表行时间：优先 started_at（记录里的 UTC，可转本地）；无则文件名时间
export function displayTime(r: CodingRun): string {
  return r.startedAt.length > 0 ? timeFromIso(r.startedAt) : timeFromRunFile(r.run);
}

// 状态 → 变体（保守映射，未知值回退 default，不臆造；与 Web statusVariant 一致）
function statusVariant(status: string): string {
  if (status.length === 0) {
    return 'default';
  }
  const s: string = status.toLowerCase();
  if (s === 'ok' || s === 'success' || s === 'done' || s === 'completed') {
    return 'success';
  }
  if (s === 'error' || s === 'failed' || s === 'fail' || s === 'execution_denied' || s === 'killed') {
    return 'error';
  }
  if (s === 'failed-budget' || s === 'failed_budget' || s === 'blocked' ||
    s === 'timeout' || s === 'timed_out' || s === 'cancelled' || s === 'canceled') {
    return 'warning';
  }
  return 'default';
}

function statusColorOf(v: string): Resource {
  if (v === 'success') {
    return $r('app.color.status_success');
  }
  if (v === 'error') {
    return $r('app.color.status_error');
  }
  if (v === 'warning') {
    return $r('app.color.status_warning');
  }
  return $r('app.color.status_idle');
}

function statusBgOf(v: string): Resource {
  if (v === 'success') {
    return $r('app.color.success_bg');
  }
  if (v === 'error') {
    return $r('app.color.danger_bg');
  }
  if (v === 'warning') {
    return $r('app.color.warning_bg');
  }
  return $r('app.color.card_bg');
}

// exit_code 指针语义：0 合法须显示；null → 占位
function showExit(code: number | null): string {
  return code === null ? '—' : `${code}`;
}

// 时长（started_at → ended_at，秒）；任一缺失/非法 → null（不伪造）
function runWallSeconds(startedAt: string, endedAt: string): number | null {
  if (startedAt.length === 0 || endedAt.length === 0) {
    return null;
  }
  const a: number = Date.parse(startedAt);
  const b: number = Date.parse(endedAt);
  if (isNaN(a) || isNaN(b) || b < a) {
    return null;
  }
  return Math.round((b - a) / 1000);
}

// 秒 → 人类可读（<60s 用 s，<1h 用 m，否则 h）
function fmtDuration(sec: number | null): string {
  if (sec === null) {
    return '—';
  }
  if (sec < 60) {
    return `${sec}s`;
  }
  if (sec < 3600) {
    return `${Math.round(sec / 60)}m`;
  }
  const h: number = Math.floor(sec / 3600);
  const m: number = Math.round((sec % 3600) / 60);
  return m > 0 ? `${h}h${m}m` : `${h}h`;
}

// log_bytes 指针语义：0 合法（空日志）须显示；null → 占位
function fmtBytes(n: number | null): string {
  if (n === null) {
    return '—';
  }
  if (n < 1024) {
    return `${n} B`;
  }
  if (n < 1024 * 1024) {
    return `${(n / 1024).toFixed(1)} KB`;
  }
  return `${(n / (1024 * 1024)).toFixed(1)} MB`;
}

// tokens 显示（与 Web showTokens 同源）：null = 无数据（行内不渲染）；
// <1000 原值，>=1000 一位小数 k
function showTokens(n: number | null): string {
  if (n === null) {
    return '';
  }
  if (n < 1000) {
    return `${n}`;
  }
  return `${(n / 1000).toFixed(1)}k`;
}

// branch/worktree 标签：取路径末段（与 Web 行内 Tag 同源）；两者皆空 = ''
function runTreeTag(r: CodingRun): string {
  const raw: string = r.branch.length > 0 ? r.branch : r.worktree;
  if (raw.length === 0) {
    return '';
  }
  return raw.split('/').slice(-1)[0];
}

// ---------- 段组件 ----------

@Component
export struct CodingRunsPanel {
  @Prop isDark: boolean = false;
  @Prop pageW: number = 0;
  // worker 维度过滤（Web WorkerCodingRuns：listCodingRuns 同源数据客户端按
  // run.worker === worker 过滤）；空 = 运维全量视图
  @Prop workerFilter: string = '';

  // 自持连接（CONN_STORE_EVENT 驱动），壳页不代管
  @State conn: AtConnection | null = null;
  @State expanded: boolean = true;
  @State phase: string = 'loading';   // loading | ok | notDeployed | error | noconn
  @State sorted: CodingRun[] = [];
  @State errorMsg: string = '';
  @State refreshing: boolean = false;
  @State selected: CodingRun | null = null;

  private poller: AtPoller | null = null;
  private detailGate: SheetGate = new SheetGate('ops.coding-run-detail');
  private dialogId: number = -1;
  // 异步竞态守卫：手动刷新与轮询 tick 并发时，只认最后一次
  private seq: number = 0;
  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.onConnChanged();
  };

  aboutToAppear(): void {
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    this.startPoller();
    void this.loadConn();
  }

  aboutToDisappear(): void {
    this.stopPoller();
    emitter.off(CONN_STORE_EVENT, this.storeListener);
  }

  private async loadConn(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    const c: AtConnection | null = await loadConnectionSafe(ctx);
    this.conn = c;
    if (c === null) {
      this.phase = 'noconn';
      this.sorted = [];
      return;
    }
    // 已有成功数据（ok）时不重复拉；其余态（含首次 loading）都拉
    if (this.phase !== 'ok') {
      void this.loadList(false);
    }
  }

  private async onConnChanged(): Promise<void> {
    await this.loadConn();
  }

  private startPoller(): void {
    this.stopPoller();
    const p: AtPoller = new AtPoller((): Promise<boolean> => {
      return this.loadList(true);
    }, POLL_MS);
    this.poller = p;
    p.start();
  }

  private stopPoller(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  private async loadList(silent: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      if (!silent) {
        this.phase = 'noconn';
        this.errorMsg = '';
      }
      return true;   // 守卫跳过（未连接）不计失败
    }
    const my: number = ++this.seq;
    if (!silent) {
      this.refreshing = true;
    }
    try {
      const data: CodingRun[] = await fetchCodingRuns(c);
      if (my !== this.seq) {
        return true;
      }
      this.sorted = this.sortRuns(data);
      this.phase = 'ok';
      this.errorMsg = '';
      return true;
    } catch (e) {
      if (my !== this.seq) {
        return true;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      if (isNotFoundErr(err)) {
        // 列表端点 404 = 旧控制器无此路由（新控制器 List 恒 200）→ 空态不报错
        this.phase = 'notDeployed';
        this.sorted = [];
        this.errorMsg = '';
        return true;
      }
      if (!silent) {
        this.phase = 'error';
        this.errorMsg = describeAtError('', err);
      }
      return false;   // 失败 → AtPoller 退避
    } finally {
      if (!silent) {
        this.refreshing = false;
      }
    }
  }

  private sortRuns(runs: CodingRun[]): CodingRun[] {
    // 循环外取一次（@performance/hp-arkui-no-state-var-access-in-loop；循环内不修改）
    const filter: string = this.workerFilter;
    const copy: CodingRun[] = [];
    for (const r of runs) {
      if (filter.length > 0 && r.worker !== filter) {
        continue;
      }
      copy.push(r);
    }
    copy.sort((a: CodingRun, b: CodingRun): number => displayTime(b).localeCompare(displayTime(a)));
    return copy;
  }

  private manualRefresh(): void {
    if (this.refreshing) {
      return;
    }
    void this.loadList(false);
  }

  // ---------- 详情对话框 ----------

  private openDetail(run: CodingRun): void {
    this.selected = run;
    this.getUIContext().getPromptAction().openCustomDialog(
      moduleDialogOptions(this.detailGate, this.pageW >= BP_LG, (): void => {
        this.detailBuilder();
      })
    ).then((id: number): void => {
      this.dialogId = id;
      SheetDiag.log('dlg-opened', `${this.detailGate.label} id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, this.detailGate.label);
    });
  }

  private closeDetail(): void {
    this.getUIContext().getPromptAction().closeCustomDialog(this.dialogId);
    this.selected = null;
  }

  @Builder
  detailBuilder() {
    if (this.selected !== null) {
      CodingRunDetailSheet({
        run: this.selected as CodingRun,
        onClose: (): void => {
          this.closeDetail();
        }
      })
    }
  }

  // ---------- 行与态 ----------

  @Builder
  statusChip(status: string) {
    Text(status)
      .fontSize(UiTokens.fsChip)
      .fontColor(statusColorOf(statusVariant(status)))
      .backgroundColor(statusBgOf(statusVariant(status)))
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 120 })
  }

  @Builder
  tagChip(label: string) {
    Text(label)
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_secondary'))
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 120 })
  }

  @Builder
  runRow(r: CodingRun, last: boolean) {
    Column() {
      Row() {
        Text(displayTime(r))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .fontFamily(MONO)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (r.status.length > 0) {
          this.statusChip(r.status)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 6 }) {
        if (r.cli.length > 0) {
          this.tagChip(r.cli)
        }
        if (r.worker.length > 0) {
          this.tagChip(r.worker)
        }
        if (r.team.length > 0) {
          this.tagChip(r.team)
        }
        Text(`${t($r('app.string.at_ops_runs_exit'))} ${showExit(r.exitCode)}`)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
        Text(this.durText(r))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
        if (showTokens(r.tokens).length > 0) {
          Text(`${showTokens(r.tokens)} tok`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
        }
        if (runTreeTag(r).length > 0) {
          Text(runTreeTag(r))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .fontFamily(MONO)
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(UiTokens.chipRadius)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 120 })
        }
        Blank()
        Text('›')
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      .margin({ top: 4 })

      if (!last) {
        Divider()
          .strokeWidth(0.5)
          .color($r('app.color.line'))
          .margin({ top: 8 })
      }
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: last ? 2 : 8 })
    .borderRadius(8)
    .backgroundColor($r('app.color.card_surface'))
    .onClick((): void => {
      this.openDetail(r);
    })
  }

  private durText(r: CodingRun): string {
    return fmtDuration(runWallSeconds(r.startedAt, r.endedAt));
  }

  private sectionSummary(): string {
    if (this.phase === 'ok') {
      return tf($r('app.string.at_ops_runs_count'), this.sorted.length);
    }
    return '';
  }

  build() {
    WbSection({
      title: t($r('app.string.at_ops_runs')),
      summary: this.sectionSummary(),
      expanded: this.expanded,
      isDark: this.isDark,
      trailingText: this.refreshing ? t($r('app.string.common_loading')) : t($r('app.string.common_refresh')),
      onToggle: (): void => {
        this.expanded = !this.expanded;
      },
      onTrailingTap: (): void => {
        this.manualRefresh();
      }
    }) {
      Column() {
        if (this.workerFilter.length > 0) {
          Text(t($r('app.string.at_ops_runs_worker_desc')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ bottom: 8 })
        }
        if (this.phase === 'loading') {
          Text(t($r('app.string.common_loading')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .padding({ top: 16, bottom: 16 })
        } else if (this.phase === 'noconn') {
          Text(t($r('app.string.at_settings_no_conn')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .padding({ top: 16, bottom: 16 })
        } else if (this.phase === 'notDeployed') {
          Text(t($r('app.string.at_ops_runs_notdeployed')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(8)
            .padding(12)
            .width('100%')
        } else if (this.phase === 'error') {
          Text(`${t($r('app.string.at_ops_runs_fail'))}：${this.errorMsg}`)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .backgroundColor($r('app.color.danger_bg'))
            .borderRadius(8)
            .padding(10)
            .width('100%')
            .wordBreak(WordBreak.BREAK_ALL)
        } else if (this.sorted.length === 0) {
          Text(t(this.workerFilter.length > 0
            ? $r('app.string.at_ops_runs_worker_empty')
            : $r('app.string.at_ops_runs_empty')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .padding({ top: 16, bottom: 16 })
        } else {
          Column() {
            ForEach(this.sorted, (r: CodingRun, idx: number): void => {
              this.runRow(r, idx === this.sorted.length - 1)
            }, (r: CodingRun): string => `${r.taskID}/${r.run}`)
          }
          .width('100%')
        }
      }
      .width('100%')
    }
  }
}

// ---------- 详情对话框内容 ----------

// meta 网格行（label / value；mono = 等宽字体；variant = 状态芯片变体，空 = 纯文本）
class RunMetaRow {
  label: string = '';
  value: string = '';
  mono: boolean = false;
  variant: string = '';

  constructor(label: string, value: string, mono: boolean = false, variant: string = '') {
    this.label = label;
    this.value = value;
    this.mono = mono;
    this.variant = variant;
  }
}

@Component
struct CodingRunDetailSheet {
  // 普通字段：对话框每次打开都是全新构造（openCustomDialog 语义），构造期传入即可
  run: CodingRun = new CodingRun();
  onClose: () => void = (): void => {};

  @State detail: CodingRunDetail | null = null;
  @State loading: boolean = true;
  @State errorMsg: string = '';

  aboutToAppear(): void {
    void this.loadDetail();
  }

  private async loadDetail(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    const c: AtConnection | null = await loadConnectionSafe(ctx);
    if (c === null) {
      this.loading = false;
      this.errorMsg = t($r('app.string.at_settings_no_conn'));
      return;
    }
    try {
      this.detail = await fetchCodingRunDetail(c, this.run.taskID, this.run.run, this.run.team);
    } catch (e) {
      const err: Error = e instanceof Error ? e : new Error(String(e));
      this.errorMsg = describeAtError('', err);
    } finally {
      this.loading = false;
    }
  }

  // meta 行装配（Web metaRows 同源：meta 字段优先，回退列表行字段，未知显「—」）
  private metaRows(): RunMetaRow[] {
    const d: CodingRunDetail | null = this.detail;
    const m: CodingRunDetailMeta | null = d !== null ? d.meta : null;
    const rows: RunMetaRow[] = [];
    rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_task')), this.run.taskID, true));
    const team: string = this.run.team.length > 0 ? this.run.team
      : (d !== null && d.team.length > 0 ? d.team : '');
    rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_team')), team.length > 0 ? team : '—'));
    const cli: string = (m !== null && m.cli.length > 0 ? m.cli : this.run.cli);
    rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_cli')), cli.length > 0 ? cli : '—'));
    const worker: string = (m !== null && m.worker.length > 0 ? m.worker : this.run.worker);
    rows.push(new RunMetaRow(t($r('app.string.common_worker')), worker.length > 0 ? worker : '—', true));
    rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_runner')),
      m !== null && m.runner.length > 0 ? m.runner : '—', true));
    const status: string = (m !== null && m.status.length > 0 ? m.status : this.run.status);
    rows.push(new RunMetaRow(t($r('app.string.common_status')),
      status.length > 0 ? status : '—', false, status.length > 0 ? statusVariant(status) : ''));
    const exit: number | null = m !== null && m.exitCode !== null ? m.exitCode : this.run.exitCode;
    rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_exit')), showExit(exit)));
    rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_started')),
      m !== null && m.startedAt.length > 0 ? timeFromIso(m.startedAt) : '—'));
    rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_ended')),
      m !== null && m.endedAt.length > 0 ? timeFromIso(m.endedAt) : '—'));
    const logBytes: number | null = m !== null && m.logBytes !== null ? m.logBytes : this.run.logBytes;
    rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_log')), fmtBytes(logBytes)));
    const dur: number | null = m !== null ? runWallSeconds(m.startedAt, m.endedAt) : null;
    rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_duration')), fmtDuration(dur)));
    // Web metaRows 同源：meta 优先、回退列表行；无数据不占行
    const tokens: number | null = m !== null && m.tokens !== null ? m.tokens : this.run.tokens;
    if (tokens !== null) {
      rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_tokens')), showTokens(tokens), true));
    }
    const receipt: string = (m !== null && m.receipt.length > 0 ? m.receipt : this.run.receipt);
    if (receipt.length > 0) {
      rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_receipt')), receipt, true));
    }
    const worktree: string = (m !== null && m.worktree.length > 0 ? m.worktree : this.run.worktree);
    if (worktree.length > 0) {
      rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_worktree')), worktree, true));
    }
    const branch: string = (m !== null && m.branch.length > 0 ? m.branch : this.run.branch);
    if (branch.length > 0) {
      rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_branch')), branch, true));
    }
    if (m !== null && m.reason.length > 0) {
      rows.push(new RunMetaRow(t($r('app.string.at_ops_runs_reason')), m.reason));
    }
    return rows;
  }

  private promptText(): string {
    const d: CodingRunDetail | null = this.detail;
    if (d !== null && d.input.promptAvailable && d.input.prompt.length > 0) {
      return d.input.prompt;
    }
    if (d !== null && d.input.promptSummary.length > 0) {
      return d.input.promptSummary;
    }
    return t($r('app.string.at_ops_runs_input_missing'));
  }

  private hasFullPrompt(): boolean {
    const d: CodingRunDetail | null = this.detail;
    return d !== null && d.input.promptAvailable && d.input.prompt.length > 0;
  }

  private transcriptText(): string {
    const d: CodingRunDetail | null = this.detail;
    if (d !== null && d.output.transcript.length > 0) {
      return d.output.transcript;
    }
    return t($r('app.string.at_ops_runs_output_empty'));
  }

  private hasTranscript(): boolean {
    const d: CodingRunDetail | null = this.detail;
    return d !== null && d.output.transcript.length > 0;
  }

  @Builder
  metaCell(row: RunMetaRow) {
    Column() {
      Text(row.label)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      if (row.variant.length > 0 && row.value !== '—') {
        Text(row.value)
          .fontSize(UiTokens.fsChip)
          .fontColor(statusColorOf(row.variant))
          .backgroundColor(statusBgOf(row.variant))
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '90%' })
          .margin({ top: 2 })
      } else {
        Text(row.value)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .fontFamily(row.mono ? MONO : '')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 2 })
      }
    }
    .width('100%')
    .backgroundColor($r('app.color.card_bg'))
    .borderRadius(8)
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
  }

  @Builder
  logBlock(text: string, maxHeight: number) {
    Scroll() {
      Text(text)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_primary_strong'))
        .fontFamily(MONO)
        .lineHeight(1.6)
        .width('100%')
        .padding(10)
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .scrollBar(BarState.Auto)
    .constraintSize({ maxHeight: maxHeight })
    .width('100%')
    .backgroundColor($r('app.color.card_bg'))
    .borderRadius(8)
  }

  build() {
    DialogFrame({
      title: this.run.run,
      onClose: this.onClose,
      content: (): void => {
        this.body()
      }
    })
  }

  @Builder
  body() {
    if (this.loading) {
      Text(t($r('app.string.at_ops_runs_detail_loading')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .padding({ top: 24, bottom: 24 })
        .width('100%')
        .textAlign(TextAlign.Center)
    } else if (this.errorMsg.length > 0) {
      Text(`${t($r('app.string.at_ops_runs_detail_fail'))}：${this.errorMsg}`)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.status_error'))
        .backgroundColor($r('app.color.danger_bg'))
        .borderRadius(8)
        .padding(10)
        .width('100%')
        .wordBreak(WordBreak.BREAK_ALL)
    } else {
      Column() {
        Grid() {
          ForEach(this.metaRows(), (row: RunMetaRow): void => {
            GridItem() {
              this.metaCell(row)
            }
          }, (row: RunMetaRow): string => row.label)
        }
        .columnsTemplate('1fr 1fr')
        .rowsGap(8)
        .columnsGap(8)
        .width('100%')

        Column() {
          Text(t($r('app.string.at_ops_runs_input')))
            .fontSize(UiTokens.fsCaption)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ top: 14, bottom: 6 })
          if (this.hasFullPrompt()) {
            this.logBlock(this.promptText(), 180)
          } else {
            Text(this.promptText())
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .wordBreak(WordBreak.BREAK_ALL)
          }
        }
        .width('100%')

        Column() {
          Text(t($r('app.string.at_ops_runs_output')))
            .fontSize(UiTokens.fsCaption)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ top: 14, bottom: 6 })
          if (this.hasTranscript()) {
            this.logBlock(this.transcriptText(), 480)
          } else {
            Text(this.transcriptText())
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
          }
        }
        .width('100%')
      }
      .width('100%')
    }
  }
}
