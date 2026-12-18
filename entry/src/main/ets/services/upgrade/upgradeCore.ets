/*
 * 运行时升级 · 纯逻辑。
 *
 * 零 ArkUI、零 i18n（文案/颜色见 upgradeText.ets）；只做「状态 → 派生值」：
 *   - 列表：团队目录 ∩ check-all 探针 → 行；团队分组（未分组恒最后）与行态（可勾选 /
 *     四道门未过原因 / 当前版 / 状态桶 / 状态色桶）；
 *   - 多选簿记：单行切换（首次勾选自动把目标版本钉到 latest）、整组全选/取消、刷新剪枝；
 *   - 批量作业：作业查表、活跃作业名单、克隆换引用、终态汇总（成功数 + 失败项）；
 *   - 单 Worker 紧凑模式：当前版真值、目标版本、兼容性判定（复用 AtUpgrade 纯函数）、
 *     检查更新结果分类、升级禁用判定、失败原因取词；
 *   - 检查更新 / 行态分类的纯判定（check-all 请求与轮询编排仍留在组件壳）。
 *
 * 行为保持（与旧面板 RuntimeUpgradePanel 同名方法/表达式逐条等价）：
 *   - buildUpgradeRows：仅 qwenpaw 运行时入列；目录为空回退 check-all 全行（team=''）；
 *   - groupUpgradeRows：未分组（team=''）恒排最后，其余按 localeCompare；
 *   - gateBlockedReason：PASS / 不可用 / 有 error / 无记录 = 未被门挡；失败项多时用「；」连接，
 *     无失败项回退 raw（>120 截断加省略号）再回退 `exit ${code}`；
 *   - rowStatusKind：探针缺失或 error=unknown、skipped=skip、!supported=nosupport、
 *     current 与 latest 比较（<0 available / 否则 latest）、其余 unknown；
 *   - 单 Worker 检查结果：行 error → unknown（原因取行级）；无 current 或无 latest → unknown
 *     （无 latest 时行级原因取请求级 checkErr）；否则 current<latest=available 其余 latest；
 *   - 目标版本：首次勾选且 targetVersion 为空 → latestAll；latest 变化 → sVersionSel 重置 latest；
 *   - 升级禁用：触发中/作业进行中 → 禁用；!canPick 或 status=unknown → 禁用；compat=same → 禁用。
 *
 * 约束：L1 门（scopeAdmin + identity）与数据层 effectiveControllerToken 仍留在组件壳 /
 * 数据层；本模块不接触连接、凭据、存储或弹窗。
 */
import {
  UpgradeCheckAllWorker,
  UpgradeCheckResult,
  UpgradeWorkerDir,
  UpgradeCompat,
  compareVersions,
  assessUpgradeCompat,
  isPrerelease
} from '../AtUpgrade';

// 列表行（团队目录 ∪ check-all 探针；probe=null = 该 worker 不在 check-all 结果中）
export class UpgradeRow {
  name: string = '';
  team: string = '';
  probe: UpgradeCheckAllWorker | null = null;
}

// 团队分组（team='' = 未分组兜底组，恒排最后）
export class UpgradeTeamGroup {
  team: string = '';
  rows: UpgradeRow[] = [];
}

// 批量作业单 Worker 状态（触发/进度/终态独立，一个失败不阻塞其余）
export class UpgradeJob {
  worker: string = '';
  target: string = '';
  jobId: string = '';
  triggered: boolean = false;
  terminal: boolean = false;
  state: string = '';        // runner 终态/相位 key（'' = 查询中）
  lines: string[] = [];      // state/pending 可读化详情行
  reason: string = '';       // 触发失败或终态失败原因
}

// 终态汇总（旧 finishBatch 循环内的成功数 + 失败项；文案由 upgradeText 组装）
export class UpgradeFailItem {
  name: string = '';
  reason: string = '';
}

export class UpgradeFinishTally {
  ok: number = 0;
  fails: UpgradeFailItem[] = [];
}

// 单 Worker 检查更新结果分类（旧 checkSingle 的 if/else 链）
export class SingleCheckOutcome {
  status: string = '';
  rowErr: string = '';
}

// 团队目录 qwenpaw 行 ∩ check-all 探针；目录为空时降级为 check-all 全行（team=''）
export function buildUpgradeRows(dir: UpgradeWorkerDir[], workers: UpgradeCheckAllWorker[]): UpgradeRow[] {
  const probeMap: Record<string, UpgradeCheckAllWorker> = {};
  for (const w of workers) {
    if (w.name.length > 0) {
      probeMap[w.name] = w;
    }
  }
  const out: UpgradeRow[] = [];
  for (const d of dir) {
    // 与插件同口径：仅 qwenpaw 运行时入升级列表（其他运行时走镜像重建）
    if (d.runtime !== 'qwenpaw') {
      continue;
    }
    const row: UpgradeRow = new UpgradeRow();
    row.name = d.name;
    row.team = d.team;
    const p: UpgradeCheckAllWorker | undefined = probeMap[d.name];
    row.probe = p !== undefined ? p : null;
    out.push(row);
  }
  if (out.length === 0) {
    for (const w of workers) {
      const row: UpgradeRow = new UpgradeRow();
      row.name = w.name;
      row.team = '';
      row.probe = w;
      out.push(row);
    }
  }
  return out;
}

// 团队分组：按首次出现保序，未分组（team=''）恒排最后，其余 localeCompare
export function groupUpgradeRows(rows: UpgradeRow[]): UpgradeTeamGroup[] {
  const byTeam: Map<string, UpgradeRow[]> = new Map();
  const order: string[] = [];
  for (const r of rows) {
    const key: string = r.team.length > 0 ? r.team : '\u0000';
    const list: UpgradeRow[] | undefined = byTeam.get(key);
    if (list === undefined) {
      byTeam.set(key, [r]);
      order.push(key);
    } else {
      list.push(r);
    }
  }
  order.sort((a: string, b: string): number => {
    if (a === '\u0000') {
      return 1;
    }
    if (b === '\u0000') {
      return -1;
    }
    return a.localeCompare(b);
  });
  const out: UpgradeTeamGroup[] = [];
  for (const key of order) {
    const g: UpgradeTeamGroup = new UpgradeTeamGroup();
    g.team = key === '\u0000' ? '' : key;
    g.rows = byTeam.get(key) ?? [];
    out.push(g);
  }
  return out;
}

export function rowByNameOf(rows: UpgradeRow[], name: string): UpgradeRow | null {
  for (const r of rows) {
    if (r.name === name) {
      return r;
    }
  }
  return null;
}

export function rowSelectableOf(r: UpgradeRow): boolean {
  const p: UpgradeCheckAllWorker | null = r.probe;
  return p !== null && !p.skipped && p.supported && p.error.length === 0 && p.current !== null;
}

// 四道门未过原因（'' = 未被门挡：未预检 / 预检不可用 404 / 请求异常 / PASS）
export function gateBlockedReasonOf(gates: Record<string, UpgradeCheckResult>, name: string): string {
  const g: UpgradeCheckResult | undefined = gates[name];
  if (g === undefined || !g.available || g.error.length > 0 || g.overall === 'PASS') {
    return '';
  }
  const failed: string[] = [];
  for (const gate of g.gates) {
    if (!gate.ok) {
      failed.push(gate.detail.length > 0 ? `${gate.name}：${gate.detail}` : gate.name);
    }
  }
  if (failed.length > 0) {
    return failed.length > 1 ? failed.join('；') : failed[0];
  }
  if (g.raw.length > 0) {
    return g.raw.length > 120 ? `${g.raw.slice(0, 120)}…` : g.raw;
  }
  return `exit ${g.exitCode}`;
}

export function rowEnabledOf(r: UpgradeRow, gates: Record<string, UpgradeCheckResult>,
  batchRunning: boolean): boolean {
  return rowSelectableOf(r) && gateBlockedReasonOf(gates, r.name).length === 0 && !batchRunning;
}

export function rowCurrentOf(r: UpgradeRow): string {
  const p: UpgradeCheckAllWorker | null = r.probe;
  return p !== null && p.current !== null ? `v${p.current}` : '—';
}

// 行状态桶（文案映射见 upgradeText.rowStatusKeyOf）：unknown / skip / nosupport / available / latest
export function rowStatusKindOf(r: UpgradeRow, latestAll: string): string {
  const p: UpgradeCheckAllWorker | null = r.probe;
  if (p === null || p.error.length > 0) {
    return 'unknown';
  }
  if (p.skipped) {
    return 'skip';
  }
  if (!p.supported) {
    return 'nosupport';
  }
  if (latestAll.length > 0 && p.current !== null) {
    return compareVersions(p.current, latestAll) < 0 ? 'available' : 'latest';
  }
  return 'unknown';
}

// 行状态色桶（颜色映射见 upgradeText.rowStatusColorOf）：warning / tertiary / error / success
export function rowStatusColorKindOf(r: UpgradeRow, latestAll: string): string {
  const p: UpgradeCheckAllWorker | null = r.probe;
  if (p === null) {
    return 'warning';
  }
  if (p.skipped || !p.supported) {
    return 'tertiary';
  }
  if (p.error.length > 0) {
    return 'warning';
  }
  if (latestAll.length > 0 && p.current !== null) {
    return compareVersions(p.current, latestAll) < 0 ? 'error' : 'success';
  }
  return 'warning';
}

// ---------- 多选簿记 ----------

export function groupSelectableCountOf(g: UpgradeTeamGroup, gates: Record<string, UpgradeCheckResult>,
  batchRunning: boolean): number {
  let n: number = 0;
  for (const r of g.rows) {
    if (rowEnabledOf(r, gates, batchRunning)) {
      n += 1;
    }
  }
  return n;
}

export function groupSelectedCountOf(g: UpgradeTeamGroup, selected: string[]): number {
  let n: number = 0;
  for (const r of g.rows) {
    if (selected.indexOf(r.name) >= 0) {
      n += 1;
    }
  }
  return n;
}

export function groupAllSelectedOf(g: UpgradeTeamGroup, selected: string[],
  gates: Record<string, UpgradeCheckResult>, batchRunning: boolean): boolean {
  const selectable: number = groupSelectableCountOf(g, gates, batchRunning);
  return selectable > 0 && groupSelectedCountOf(g, selected) === selectable;
}

// 单行勾选切换（旧 setSelected 的数组部分；批量运行中 / 行不可选 = 原样返回）
export function nextSelectionOf(selected: string[], rows: UpgradeRow[],
  gates: Record<string, UpgradeCheckResult>, batchRunning: boolean, name: string, on: boolean): string[] {
  if (batchRunning) {
    return selected;
  }
  const row: UpgradeRow | null = rowByNameOf(rows, name);
  if (row === null || !rowEnabledOf(row, gates, batchRunning)) {
    return selected;
  }
  const next: string[] = selected.slice();
  const i: number = next.indexOf(name);
  if (on && i < 0) {
    next.push(name);
  } else if (!on && i >= 0) {
    next.splice(i, 1);
  }
  return next;
}

// 整组全选 / 取消（旧 toggleGroup；批量运行中 = 原样返回；仅改可选项）
export function toggleGroupSelectionOf(selected: string[], rows: UpgradeRow[],
  gates: Record<string, UpgradeCheckResult>, batchRunning: boolean, on: boolean): string[] {
  if (batchRunning) {
    return selected;
  }
  const next: string[] = selected.slice();
  for (const r of rows) {
    if (!rowEnabledOf(r, gates, batchRunning)) {
      continue;
    }
    const i: number = next.indexOf(r.name);
    if (on && i < 0) {
      next.push(r.name);
    } else if (!on && i >= 0) {
      next.splice(i, 1);
    }
  }
  return next;
}

// check-all 刷新后剪掉不再合法的选中（不支持/版本未知/门未过）
export function pruneSelectionOf(selected: string[], rows: UpgradeRow[],
  gates: Record<string, UpgradeCheckResult>, batchRunning: boolean): string[] {
  if (selected.length === 0) {
    return selected;
  }
  const keep: string[] = [];
  for (const n of selected) {
    const row: UpgradeRow | null = rowByNameOf(rows, n);
    if (row !== null && rowEnabledOf(row, gates, batchRunning)) {
      keep.push(n);
    }
  }
  return keep;
}

// ---------- 批量作业派生 ----------

export function jobNamesOf(jobs: Record<string, UpgradeJob>): string[] {
  return Object.keys(jobs);
}

export function jobOfMap(jobs: Record<string, UpgradeJob>, name: string): UpgradeJob | null {
  const j: UpgradeJob | undefined = jobs[name];
  return j !== undefined ? j : null;
}

export function activeJobNamesOf(jobs: Record<string, UpgradeJob>): string[] {
  const out: string[] = [];
  const names: string[] = jobNamesOf(jobs);
  for (const n of names) {
    const j: UpgradeJob | undefined = jobs[n];
    if (j !== undefined && j.triggered && !j.terminal) {
      out.push(n);
    }
  }
  return out;
}

// 换引用克隆（@State 一级可观察；旧 cloneJobs）
export function cloneJobsOf(src: Record<string, UpgradeJob>): Record<string, UpgradeJob> {
  const out: Record<string, UpgradeJob> = {};
  const keys: string[] = Object.keys(src);
  for (const k of keys) {
    out[k] = src[k];
  }
  return out;
}

// 作业卡派生（旧 jobOf/jobTarget/... 的直接字段读取；null 安全的空值）
export function jobTargetOf(j: UpgradeJob | null): string {
  return j !== null ? j.target : '';
}

export function jobJobIdOf(j: UpgradeJob | null): string {
  return j !== null ? j.jobId : '';
}

export function jobTriggeredOf(j: UpgradeJob | null): boolean {
  return j !== null && j.triggered;
}

export function jobTerminalFailedOf(j: UpgradeJob | null): boolean {
  return j !== null && j.terminal && j.state !== 'success';
}

export function jobStateOf(j: UpgradeJob | null): string {
  return j !== null ? j.state : '';
}

export function jobLinesOf(j: UpgradeJob | null): string[] {
  return j !== null ? j.lines : [];
}

// 旧 jobReason：reason 非空取 reason，否则取 state（可能为 ''）
export function jobReasonOf(j: UpgradeJob | null): string {
  if (j === null) {
    return '';
  }
  return j.reason.length > 0 ? j.reason : j.state;
}

// 终态/失败展示原因：reason → state → '—'（旧 finishBatch/finishSingle 的 reason 回退链）
export function jobFailReasonOf(j: UpgradeJob | null): string {
  if (j === null) {
    return '—';
  }
  return j.reason.length > 0 ? j.reason : (j.state.length > 0 ? j.state : '—');
}

// 终态汇总（全体终态后：成功 N / 失败项列表；遍历键序 = Object.keys(jobs) 同旧）
export function finishTallyOf(jobs: Record<string, UpgradeJob>): UpgradeFinishTally {
  const out: UpgradeFinishTally = new UpgradeFinishTally();
  let ok: number = 0;
  const names: string[] = jobNamesOf(jobs);
  for (const n of names) {
    const j: UpgradeJob | undefined = jobs[n];
    if (j === undefined) {
      continue;
    }
    if (j.state === 'success') {
      ok += 1;
    } else {
      const item: UpgradeFailItem = new UpgradeFailItem();
      item.name = n;
      item.reason = jobFailReasonOf(j);
      out.fails.push(item);
    }
  }
  out.ok = ok;
  return out;
}

// ---------- 单 Worker 紧凑模式（纯判定） ----------

// 当前版真值（nodeVer 优先，check-all 行 current 兜底）
export function singleCurrentOf(nodeVer: string, current: string): string {
  return nodeVer.length > 0 ? nodeVer : current;
}

// 目标版本可选（检查出 latest 且未判不支持）
export function canPickOf(checked: boolean, unsupported: boolean, latest: string): boolean {
  return checked && !unsupported && latest.length > 0;
}

// 当前目标版本（用户未改 = latest；trim）
export function singleTargetOf(versionSel: string, latest: string): string {
  const v: string = versionSel.length > 0 ? versionSel : latest;
  return v.trim();
}

// 条件编译：目标版本是否预发布（仅用户显式选中时判定，与旧 selPrerelease 同口径）
export function selPrereleaseOf(versionSel: string): boolean {
  return versionSel.length > 0 && isPrerelease(versionSel);
}

// 兼容性判定（目标为空 = unknown；当前版未知传 null）
export function compatAssessOf(target: string, current: string): UpgradeCompat {
  if (target.length === 0) {
    return new UpgradeCompat();
  }
  return assessUpgradeCompat(current.length > 0 ? current : null, target);
}

// 检查更新结果分类（旧 checkSingle 的 if/else 链；current 为 null = 无 current 行）
export function singleStatusOf(current: string | null, latest: string, rowError: string,
  checkErr: string): SingleCheckOutcome {
  const out: SingleCheckOutcome = new SingleCheckOutcome();
  if (rowError.length > 0) {
    // worker 级降级（探测失败）→ unknown；原因走行级（插件 row.error → unknown 同判）
    out.status = 'unknown';
    out.rowErr = rowError;
    return out;
  }
  if (current === null || latest.length === 0) {
    // 无 current / 无 latest → unknown（插件同判）；无 latest 时服务端 error 进行级
    out.status = 'unknown';
    out.rowErr = latest.length === 0 ? checkErr : '';
    return out;
  }
  out.status = compareVersions(current, latest) < 0 ? 'available' : 'latest';
  out.rowErr = '';
  return out;
}

// latest 变化 → 目标版本重置为 latest（插件 useEffect [check?.latest] 同语义）
export function nextVersionSelOf(prevLatest: string, latest: string, versionSel: string): string {
  if (latest.length > 0 && latest !== prevLatest) {
    return latest;
  }
  return versionSel;
}

// 单 Worker 作业是否进行中（用于禁用升级 / 防重入）
export function singleJobActiveOf(j: UpgradeJob | null): boolean {
  return j !== null && j.triggered && !j.terminal;
}

// 升级禁用（触发中 / 作业进行中 / 不可选 / 状态 unknown / 同版本）
export function upgradeDisabledOf(triggering: boolean, jobActive: boolean, canPick: boolean,
  status: string, compatKind: string): boolean {
  if (triggering || jobActive) {
    return true;
  }
  if (!canPick || status === 'unknown') {
    return true;
  }
  return compatKind === 'same';
}

// check-all 行匹配（旧 findCheckRow）
export function findCheckRowOf(workers: UpgradeCheckAllWorker[], name: string): UpgradeCheckAllWorker | null {
  for (const w of workers) {
    if (w.name === name) {
      return w;
    }
  }
  return null;
}
