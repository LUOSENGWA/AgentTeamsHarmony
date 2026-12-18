/*
 * 运行诊断数据面 —— 容器指标快照 + 容器日志（运行诊断页）。
 * 契约以源码为准（agentteams-controller）：
 *   internal/server/monitoring.go + internal/backend/docker_monitoring.go
 * 端点（controller 相对基 = /controller/api/v1；/controller 前缀由本地分发剥掉 →
 * Controller /api/v1/...，与 AtAudit 同款链）：
 *   GET /controller/api/v1/monitoring?page=<1..>&limit=<1..50>&search=<substr>
 *     → { mode, sampledAt, items[], total, page, limit, totalPages }
 *     page<1 / limit 越界 → 400 {message}；越界页 clamp 到末页。
 *     仅 Controller 管理员或 Manager 身份可读；普通 L2（含历史 L3 归一）Human → 403。
 *   GET /controller/api/v1/monitoring/{kind}/{name}/logs?tail=<1..1000>&since=<RFC3339>
 *     → { kind, name, tail, since, sampledAt, text, truncated }
 *     tail 默认 300；越界/非法 since → 400；
 *     404 = 资源/容器不存在；501 = 该数据源不支持；502 = 数据源失败。
 *
 * 解析口径（宽容）：可空指针字段缺省 = 未知（UI 显示「—」），不得以 0 冒充真实值；
 * 坏行不拖垮整表（单行缺 kind/name → 该行 localError 本地标记，仍渲染）。
 * CPU 为采样差值：100% = 一个核满载（多核可超 100%）；基线缺失/重置 = null。
 * memoryLimitBytes = null 表示容器无显式限额（不是限额=宿主机可用内存）。
 */

import { http } from '@kit.NetworkKit';
import { AtConnection } from './ConnectionStore';
import { doAtRequest, okOf, jsonOf } from './ConnectionService';
import { quote } from './local/AtLocalCore';
import { objOf, strOf, numOf, arrOf } from './JsonUtil';

// HTTP 门错误（携带真实状态码：403 = 权限门 / 405·501 = 数据源不支持 / 404·502 等日志行内态）
export class MonitoringHttpError extends Error {
  code: number = 0;

  constructor(code: number) {
    super(`HTTP ${code}`);
    this.name = 'MonitoringHttpError';
    this.code = code;
  }
}

// 容器指标（MonitoringItem.metrics；可空指针字段 = null 即未知）
export class ContainerMetrics {
  state: string = '';                    // 容器状态（running/exited/...）
  startedAt: string | null = null;       // 可空指针
  restartCount: number = 0;              // 必填字段（0 = 未重启，是真实值）
  oomKilled: boolean = false;
  exitCode: number = 0;
  cpuPercent: number | null = null;          // 可空指针（null = 未知，不得显 0）
  memoryUsageBytes: number | null = null;    // 可空指针
  memoryLimitBytes: number | null = null;    // 可空指针（null = 无显式限额）
  sampledAt: string | null = null;           // 可空指针
  usageError: string = '';                  // 可缺（stats 失败时保留 inspect 数据并置此）
}

// 快照行（wire 为 camelCase，与 monitoring.go monitoringTarget 同字段）
export class MonitoringItem {
  kind: string = '';          // worker / manager / component
  name: string = '';
  runtime: string = '';
  model: string = '';
  phase: string = '';
  agentStatus: string = '';
  lastActiveAt: string | null = null;
  runningTaskCount: number | null = null;    // 可空指针
  availability: string = 'error';  // available / unsupported / missing / error
  reason: string = '';            // 不可用原因（不展示上游响应体，UI 直接显此串）
  metrics: ContainerMetrics | null = null;
  // 本地解析失败标记（wire 无此字段）：坏行不拖垮整表
  localError: boolean = false;
}

// 快照分页响应
export class MonitoringPageData {
  mode: string = '';        // embedded / k8s
  sampledAt: string = '';   // RFC3339
  items: MonitoringItem[] = [];
  total: number = 0;
  page: number = 1;
  limit: number = 12;
  totalPages: number = 1;
}

// 快照查询参数（page 默认 1；limit 默认 12，最大 50）
export class MonitoringQuery {
  page: number = 1;
  limit: number = 12;
  search: string = '';
}

// 容器日志响应
export class MonitoringLogs {
  kind: string = '';
  name: string = '';
  tail: number = 0;
  since: string = '';
  sampledAt: string = '';
  text: string = '';
  truncated: boolean = false;
}

// 可空指针字符串（缺失 / 非 string = 未知 → null）
function nullableStr(o: Record<string, Object>, key: string): string | null {
  const v: Object = o[key];
  return typeof v === 'string' ? v as string : null;
}

// 可空指针数字（缺失 / 非 number = 未知 → null；缺省不得当 0 冒充真实值）
function nullableNum(o: Record<string, Object>, key: string): number | null {
  const v: Object = o[key];
  return typeof v === 'number' ? v as number : null;
}

function metricsOf(raw: Object | undefined): ContainerMetrics | null {
  if (raw === undefined || raw === null) {
    return null;
  }
  const o: Record<string, Object> | null = objOf(raw);
  if (o === null) {
    return null;
  }
  const m: ContainerMetrics = new ContainerMetrics();
  m.state = strOf(o, 'state', '');
  m.startedAt = nullableStr(o, 'startedAt');
  const rc: Object = o['restartCount'];
  if (typeof rc === 'number') {
    m.restartCount = rc as number;
  }
  const ok: Object = o['oomKilled'];
  if (typeof ok === 'boolean') {
    m.oomKilled = ok as boolean;
  }
  const ec: Object = o['exitCode'];
  if (typeof ec === 'number') {
    m.exitCode = ec as number;
  }
  m.cpuPercent = nullableNum(o, 'cpuPercent');
  m.memoryUsageBytes = nullableNum(o, 'memoryUsageBytes');
  m.memoryLimitBytes = nullableNum(o, 'memoryLimitBytes');
  m.sampledAt = nullableStr(o, 'sampledAt');
  m.usageError = strOf(o, 'usageError', '');
  return m;
}

function itemOf(raw: Object | undefined): MonitoringItem | null {
  if (raw === undefined || raw === null) {
    return null;
  }
  const o: Record<string, Object> | null = objOf(raw);
  if (o === null) {
    return null;
  }
  const it: MonitoringItem = new MonitoringItem();
  it.kind = strOf(o, 'kind', '');
  it.name = strOf(o, 'name', '');
  it.runtime = strOf(o, 'runtime', '');
  it.model = strOf(o, 'model', '');
  it.phase = strOf(o, 'phase', '');
  it.agentStatus = strOf(o, 'agentStatus', '');
  it.lastActiveAt = nullableStr(o, 'lastActiveAt');
  it.runningTaskCount = nullableNum(o, 'runningTaskCount');
  it.availability = strOf(o, 'availability', 'error');
  it.reason = strOf(o, 'reason', '');
  it.metrics = metricsOf(o['metrics']);
  // 坏行不拖垮整表：缺 kind/name 的行标本地错误（UI 仍渲染并给诚实提示）
  if (it.kind.length === 0 || it.name.length === 0) {
    it.localError = true;
  }
  return it;
}

// GET /controller/api/v1/monitoring 单页；!okOf 抛 MonitoringHttpError（携带状态码），
// 传输层失败由 doAtRequest 抛 AtRequestError
export async function fetchMonitoringPage(conn: AtConnection, q: MonitoringQuery): Promise<MonitoringPageData> {
  const parts: string[] = [
    `page=${q.page}`,
    `limit=${q.limit}`
  ];
  const s: string = q.search.trim();
  if (s.length > 0) {
    parts.push(`search=${quote(s, '')}`);
  }
  const path: string = `/controller/api/v1/monitoring?${parts.join('&')}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new MonitoringHttpError(resp.responseCode);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const page: MonitoringPageData = new MonitoringPageData();
  page.mode = strOf(data, 'mode', '');
  page.sampledAt = strOf(data, 'sampledAt', '');
  page.total = numOf(data, 'total', 0);
  page.page = numOf(data, 'page', q.page);
  page.limit = numOf(data, 'limit', q.limit);
  page.totalPages = numOf(data, 'totalPages', 1);
  const raws: Object[] = arrOf(data, 'items');
  for (const raw of raws) {
    const it: MonitoringItem | null = itemOf(raw);
    if (it !== null) {
      page.items.push(it);
    }
  }
  return page;
}

// GET /controller/api/v1/monitoring/{kind}/{name}/logs（tail 默认 300；since 可选 RFC3339）；
// !okOf 抛 MonitoringHttpError（404/501/502 页面侧行内诚实文案）
export async function fetchMonitoringLogs(conn: AtConnection, kind: string, name: string,
  tail: number, since: string): Promise<MonitoringLogs> {
  const parts: string[] = [`tail=${tail}`];
  if (since.length > 0) {
    parts.push(`since=${quote(since, '')}`);
  }
  const path: string =
    `/controller/api/v1/monitoring/${quote(kind, '')}/${quote(name, '')}/logs?${parts.join('&')}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new MonitoringHttpError(resp.responseCode);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const logs: MonitoringLogs = new MonitoringLogs();
  logs.kind = strOf(data, 'kind', kind);
  logs.name = strOf(data, 'name', name);
  logs.tail = numOf(data, 'tail', tail);
  logs.since = strOf(data, 'since', '');
  logs.sampledAt = strOf(data, 'sampledAt', '');
  logs.text = strOf(data, 'text', '');
  const tr: Object = data['truncated'];
  logs.truncated = typeof tr === 'boolean' ? tr as boolean : false;
  return logs;
}

// ---------- 展示格式化（页面侧只消费这三个，单源） ----------

function pad2(n: number): string {
  return `${n}`.padStart(2, '0');
}

// RFC3339 → 本地 HH:MM:SS（采样时间展示；解析失败退原串 11..19 位，与 AtOps.logTimeOf 同口径）
export function timeOfDayOf(iso: string): string {
  const ms: number = Date.parse(iso);
  if (isNaN(ms)) {
    return iso.length >= 19 ? iso.slice(11, 19) : iso;
  }
  const d: Date = new Date(ms);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}`;
}

// CPU% 展示（可空指针 null = 未知 → 「—」）
export function cpuTextOf(pct: number | null): string {
  return pct === null ? '—' : `${pct.toFixed(1)}%`;
}

// 内存展示：limit 存在 → 「used / limit MB」（无显式限额 = 只用量）；null = 未知 → 「—」
export function memTextOf(usage: number | null, limit: number | null): string {
  if (usage === null) {
    return '—';
  }
  const u: string = (usage / (1024 * 1024)).toFixed(1);
  if (limit === null) {
    return `${u} MB`;
  }
  return `${u} / ${(limit / (1024 * 1024)).toFixed(1)} MB`;
}
