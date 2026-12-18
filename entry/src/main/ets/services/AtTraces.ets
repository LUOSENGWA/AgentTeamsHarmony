/*
 * Trace 观测数据面 —— summary 列表 + 分页 timeline + 单步 span（Trace 观测页）。
 * 契约以源码为准（agentteams-controller 正源）：
 *   internal/server/tracing_handler.go     （summary 列表、权限作用域、agent≡worker 同义）
 *   internal/server/trace_browse_view.go   （timeline 分页 / as_of 快照、span 单步）
 * 端点（本地 dispatch 剥 /controller 前缀 → Controller /api/v1/...，与 AtAudit 同链路）：
 *   GET /controller/api/v1/traces?view=summary&team=&worker=&hours=1|24|168&page=&limit=<1..100>
 *       [session=&main_task=] [since/until（RFC3339，存在时优先于 hours）]
 *     → { data: [...], meta: {page,totalItems,totalPages,hasMore,totalExact} }
 *       行字段：id/name/timestamp/userId/sessionId/tags/latency(秒)/totalCost(USD)/
 *       stats {modelCalls,failedModels,toolCalls,failedTools,tokens?,tokenPartial}（只聚合
 *       当前页的模型/工具调用数、失败数与已上报 Tokens，不展开步骤列表）、endTime（可确定时）。
 *   GET /controller/api/v1/traces/{traceId}?view=timeline&page=<n>&as_of=<上一页返回的快照时间戳>
 *     → { trace:{id,timestamp,userId,name,sessionId,tags,upstreamTraceId},
 *         page:{page,total_pages,steps[]}, as_of }
 *       每页 ≤25 步；后续页必须复用返回的 as_of（as_of 晚于当前时刻 → 400）。
 *   GET /controller/api/v1/traces/{traceId}?view=span&span_id=<id>
 *     → 单条 observation 行（含 input/output；Langfuse 仅在 service-to-service 层传内容，
 *       timeline 视图不回传内容，故内容只在 span 视图按需返回）。
 * 错误码语义（页面据此渲染门态）：
 *   400 = 参数错误（含 traceId/span_id 不合法——本地先做字符白名单，不构造畸形路径）；
 *   403 = 当前身份不能读 traces（admin/manager/team-leader/human 可读，worker 被默认拒绝）；
 *   404 = 无此 trace / 无权限（Controller 有意不区分二者，反探测）；
 *   502 = 后端故障（可重试）；
 *   503 = 可观测未配置 → 页面引导态（管理员在 Dashboard 工作台 → Tracing 配置 Collector）。
 * 解析口径（lenient）：可空指针字段缺省 = 未知（UI 显「—」），不得以 0 冒充真实值；
 * 缺 id 的行丢弃，不拖垮整表。
 */
import { http } from '@kit.NetworkKit';
import { AtConnection } from './ConnectionStore';
import { doAtRequest, okOf, jsonOf } from './ConnectionService';
import { quote } from './local/AtLocalCore';
import { objOf, strOf, numOf, arrOf, strArrOf } from './JsonUtil';

// 字符白名单（与服务器 pattern 同形：traceID 正则 [a-f0-9]{32} / span id [a-zA-Z0-9_-]{1,128}）
const TRACE_ID_RE: RegExp = /^[a-fA-F0-9]{32}$/;
const SPAN_ID_RE: RegExp = /^[a-zA-Z0-9_-]{1,128}$/;

export function validTraceIdOf(id: string): boolean {
  return TRACE_ID_RE.test(id);
}

export function validSpanIdOf(id: string): boolean {
  return SPAN_ID_RE.test(id);
}

// HTTP 门错误（携带真实状态码：403=权限门 / 503=未配置门 / 404=反探测态 / 502=可重试）
export class TraceHttpError extends Error {
  code: number = 0;

  constructor(code: number) {
    super(`HTTP ${code}`);
    this.name = 'TraceHttpError';
    this.code = code;
  }
}

// summary 行的 stats：只聚合当前页模型/工具调用数、失败数与已上报 Tokens（不展开步骤列表）
export class TraceStats {
  modelCalls: number = 0;
  failedModels: number = 0;
  toolCalls: number = 0;
  failedTools: number = 0;
  tokens: number | null = null;      // 已上报 Tokens（tokenPartial=true 时为部分值）
  tokenPartial: boolean = false;
}

export class TraceSummaryItem {
  id: string = '';
  name: string = '';
  timestamp: string = '';            // RFC3339
  userId: string = '';               // Worker 用户 id
  sessionId: string = '';
  tags: string[] = [];
  latency: number | null = null;     // 秒（未知 = null，不是 0）
  totalCost: number | null = null;   // USD（未知 = null）
  endTime: string = '';
  stats: TraceStats | null = null;
}

export class TracePageMeta {
  page: number = 1;
  totalItems: number = 0;
  totalPages: number = 1;
  hasMore: boolean = false;
}

export class TraceSummaryPageData {
  items: TraceSummaryItem[] = [];
  meta: TracePageMeta = new TracePageMeta();
}

// summary 查询参数（全部可选；hours ∈ {1,24,168}，limit 1..100）
export class TraceQuery {
  team: string = '';
  worker: string = '';
  hours: string = '';
  page: number = 1;
  limit: number = 50;
  session: string = '';
  mainTask: string = '';
}

// timeline 头部（trace 级字段）
export class TraceHead {
  id: string = '';
  timestamp: string = '';
  userId: string = '';
  name: string = '';
  sessionId: string = '';
  tags: string[] = [];
  upstreamTraceId: string = '';
}

// timeline 步骤（wire 字段名按 trace_browse_view.go traceBrowseStep 的 JSON tags）
export class TraceStep {
  id: string = '';
  traceId: string = '';
  parentId: string = '';            // wire = parentObservationId
  name: string = '';
  type: string = '';                // GENERATION / SPAN / EVENT ...
  level: string = '';               // DEBUG / DEFAULT / WARNING / ERROR
  start: string = '';               // wire = startTime（RFC3339）
  end: string = '';                 // wire = endTime（可缺）
  model: string = '';
  tokens: number | null = null;
}

export class TraceTimelineData {
  head: TraceHead = new TraceHead();
  page: number = 1;
  totalPages: number = 1;
  steps: TraceStep[] = [];
  asOf: string = '';                // 快照时间戳（RFC3339Nano）；后续页必须复用
}

// 单步 observation（span view；input/output/metadata/usage 保留原值，
// 截断是展示层职责——不整段塞进内存）
export class TraceSpan {
  id: string = '';
  name: string = '';
  type: string = '';
  level: string = '';
  start: string = '';
  end: string = '';
  model: string = '';
  tokens: number | null = null;
  input: Object | null = null;
  output: Object | null = null;
  metadata: Object | null = null;
  usage: Object | null = null;      // usageDetails ?? usage
}

// ───────────────────────── 解析 ─────────────────────────

function nullableNum(o: Record<string, Object>, key: string): number | null {
  const v: Object = o[key];
  return typeof v === 'number' ? v as number : null;
}

function rawOrNull(v: Object | undefined): Object | null {
  if (v === undefined || v === null) {
    return null;
  }
  return v;
}

function statsOf(raw: Object | undefined): TraceStats | null {
    if (raw === undefined || raw === null) {
      return null;
    }
  const o: Record<string, Object> | null = objOf(raw);
  if (o === null) {
    return null;
  }
  const s: TraceStats = new TraceStats();
  s.modelCalls = numOf(o, 'modelCalls', 0);
  s.failedModels = numOf(o, 'failedModels', 0);
  s.toolCalls = numOf(o, 'toolCalls', 0);
  s.failedTools = numOf(o, 'failedTools', 0);
  s.tokens = nullableNum(o, 'tokens');
  const tp: Object = o['tokenPartial'];
  s.tokenPartial = typeof tp === 'boolean' ? tp as boolean : false;
  return s;
}

function summaryItemOf(raw: Object | undefined): TraceSummaryItem | null {
    if (raw === undefined || raw === null) {
      return null;
    }
  const o: Record<string, Object> | null = objOf(raw);
  if (o === null) {
    return null;
  }
  const it: TraceSummaryItem = new TraceSummaryItem();
  it.id = strOf(o, 'id', '');
  it.name = strOf(o, 'name', '');
  it.timestamp = strOf(o, 'timestamp', '');
  it.userId = strOf(o, 'userId', '');
  it.sessionId = strOf(o, 'sessionId', '');
  it.tags = strArrOf(o, 'tags');
  it.latency = nullableNum(o, 'latency');
  it.totalCost = nullableNum(o, 'totalCost');
  it.endTime = strOf(o, 'endTime', '');
  it.stats = statsOf(o['stats']);
  if (it.id.length === 0) {
    return null; // 缺 id 的行丢弃（无法作为详情入口，也不该占列表行）
  }
  return it;
}

function headOf(o: Record<string, Object>): TraceHead {
  const head: TraceHead = new TraceHead();
  head.id = strOf(o, 'id', '');
  head.timestamp = strOf(o, 'timestamp', '');
  head.userId = strOf(o, 'userId', '');
  head.name = strOf(o, 'name', '');
  head.sessionId = strOf(o, 'sessionId', '');
  head.tags = strArrOf(o, 'tags');
  head.upstreamTraceId = strOf(o, 'upstreamTraceId', '');
  return head;
}

function stepOf(raw: Object | undefined): TraceStep | null {
    if (raw === undefined || raw === null) {
      return null;
    }
  const o: Record<string, Object> | null = objOf(raw);
  if (o === null) {
    return null;
  }
  const s: TraceStep = new TraceStep();
  s.id = strOf(o, 'id', '');
  s.traceId = strOf(o, 'traceId', '');
  s.parentId = strOf(o, 'parentObservationId', '');
  s.name = strOf(o, 'name', '');
  s.type = strOf(o, 'type', '');
  s.level = strOf(o, 'level', '');
  s.start = strOf(o, 'startTime', '');
  s.end = strOf(o, 'endTime', '');
  s.model = strOf(o, 'model', '');
  s.tokens = nullableNum(o, 'tokens');
  if (s.id.length === 0) {
    return null;
  }
  return s;
}

// ───────────────────────── 请求 ─────────────────────────

// GET /controller/api/v1/traces?view=summary...；!okOf 抛 TraceHttpError（携带状态码），
// 传输层失败由 doAtRequest 抛 AtRequestError
export async function fetchTraceSummary(conn: AtConnection, q: TraceQuery): Promise<TraceSummaryPageData> {
  const parts: string[] = ['view=summary'];
  if (q.team.length > 0) {
    parts.push(`team=${quote(q.team, '')}`);
  }
  if (q.worker.length > 0) {
    parts.push(`worker=${quote(q.worker, '')}`);
  }
  if (q.hours.length > 0) {
    parts.push(`hours=${quote(q.hours, '')}`);
  }
  parts.push(`page=${q.page}`);
  parts.push(`limit=${q.limit}`);
  if (q.session.length > 0) {
    parts.push(`session=${quote(q.session, '')}`);
  }
  if (q.mainTask.length > 0) {
    parts.push(`main_task=${quote(q.mainTask, '')}`);
  }
  const path: string = `/controller/api/v1/traces?${parts.join('&')}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new TraceHttpError(resp.responseCode);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: TraceSummaryPageData = new TraceSummaryPageData();
  const rows: Object[] = arrOf(data, 'data');
  for (const raw of rows) {
    const it: TraceSummaryItem | null = summaryItemOf(raw);
    if (it !== null) {
      out.items.push(it);
    }
  }
  const meta: Record<string, Object> | null = objOf(data['meta']);
  if (meta !== null) {
    out.meta.page = numOf(meta, 'page', q.page);
    out.meta.totalItems = numOf(meta, 'totalItems', 0);
    out.meta.totalPages = numOf(meta, 'totalPages', 1);
    const hm: Object = meta['hasMore'];
    out.meta.hasMore = typeof hm === 'boolean' ? hm as boolean : false;
  }
  return out;
}

// GET /controller/api/v1/traces/{id}?view=timeline&page=&as_of=
// page≥2 时 asOf 必传（上一页返回的快照时间戳；as_of 晚于当前时刻 → 400）
export async function fetchTraceTimeline(conn: AtConnection, traceId: string, page: number,
  asOf: string): Promise<TraceTimelineData> {
  let path: string = `/controller/api/v1/traces/${quote(traceId, '')}?view=timeline&page=${page}`;
  if (asOf.length > 0) {
    path += `&as_of=${quote(asOf, '')}`;
  }
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new TraceHttpError(resp.responseCode);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: TraceTimelineData = new TraceTimelineData();
  const headRec: Record<string, Object> | null = objOf(data['trace']);
  if (headRec !== null) {
    out.head = headOf(headRec);
  }
  const pageRec: Record<string, Object> | null = objOf(data['page']);
  if (pageRec !== null) {
    out.page = numOf(pageRec, 'page', page);
    out.totalPages = numOf(pageRec, 'total_pages', 1);
    const raws: Object[] = arrOf(pageRec, 'steps');
    for (const raw of raws) {
      const st: TraceStep | null = stepOf(raw);
      if (st !== null) {
        out.steps.push(st);
      }
    }
  }
  out.asOf = strOf(data, 'as_of', '');
  return out;
}

// GET /controller/api/v1/traces/{id}?view=span&span_id=（span 跨 trace → 404）
export async function fetchTraceSpan(conn: AtConnection, traceId: string, spanId: string): Promise<TraceSpan> {
  const path: string =
    `/controller/api/v1/traces/${quote(traceId, '')}?view=span&span_id=${quote(spanId, '')}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new TraceHttpError(resp.responseCode);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const s: TraceSpan = new TraceSpan();
  s.id = strOf(data, 'id', spanId);
  s.name = strOf(data, 'name', '');
  s.type = strOf(data, 'type', '');
  s.level = strOf(data, 'level', '');
  s.start = strOf(data, 'startTime', '');
  s.end = strOf(data, 'endTime', '');
  s.model = strOf(data, 'model', '');
  s.tokens = nullableNum(data, 'tokens');
  s.input = rawOrNull(data['input']);
  s.output = rawOrNull(data['output']);
  s.metadata = rawOrNull(data['metadata']);
  const usageDetails: Object | null = rawOrNull(data['usageDetails']);
  s.usage = usageDetails !== null ? usageDetails : rawOrNull(data['usage']);
  return s;
}

// ───────────────────────── 展示 helper ─────────────────────────

function pad2Of(n: number): string {
  return n.toString().padStart(2, '0');
}

// RFC3339Nano → JS Date 只对 ≤3 位小数秒稳定：截断到毫秒位
function normalizeTsOf(ts: string): string {
  const m: RegExpMatchArray | null =
    ts.match(/^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})\.(\d+)(.*)$/);
  if (m === null) {
    return ts;
  }
  let frac: string = m[2];
  if (frac.length > 3) {
    frac = frac.substring(0, 3);
  } else if (frac.length < 3) {
    frac = frac.padEnd(3, '0');
  }
  return `${m[1]}.${frac}${m[3]}`;
}

// RFC3339 → 本地 MM-DD HH:mm:ss（AtAudit.fmtTsOf 同口径；解析失败回原串）
export function traceTimeOf(ts: string): string {
  const d: Date = new Date(normalizeTsOf(ts));
  if (isNaN(d.getTime())) {
    return ts;
  }
  return `${pad2Of(d.getMonth() + 1)}-${pad2Of(d.getDate())} ${pad2Of(d.getHours())}:${pad2Of(d.getMinutes())}:${pad2Of(d.getSeconds())}`;
}

// latency（秒）：未知 →「—」（Web 口径 `${latency.toFixed(2)} s`）
export function latencyTextOf(v: number | null): string {
  return v === null ? '—' : `${v.toFixed(2)} s`;
}

// totalCost（USD）：未知 →「—」；成本通常 sub-cent → <1 保留 4 位，否则 2 位
export function costTextOf(v: number | null): string {
  if (v === null) {
    return '—';
  }
  return v < 1 ? `$${v.toFixed(4)}` : `$${v.toFixed(2)}`;
}

// session 尾号（列表行只显尾号，长串不占空间）
export function sessionTailOf(id: string): string {
  if (id.length <= 8) {
    return id;
  }
  return `…${id.substring(id.length - 8)}`;
}

// ───────────────────────── 瀑布几何（Web traceRows 移植）─────────────────────────

// 瀑布行几何：startTime 升序、父子缩进深度、时间比例条 left/width（相对 [最早开始, 最晚结束]）
export class WaterfallRow {
  step: TraceStep = new TraceStep();
  depth: number = 0;
  left: number = 0;                // 百分比
  width: number = 0;               // 百分比
  durationMs: number = 0;
}

function stepStartMsOf(s: TraceStep): number {
  const ms: number = Date.parse(normalizeTsOf(s.start));
  return isNaN(ms) ? 0 : ms;
}

function stepEndMsOf(s: TraceStep): number {
  if (s.end.length === 0) {
    return stepStartMsOf(s);
  }
  const ms: number = Date.parse(normalizeTsOf(s.end));
  return isNaN(ms) ? stepStartMsOf(s) : ms;
}

// 深度 = 沿 parentObservationId 链上溯计数（visited 集合防环，Web 同口径）
function stepDepthOf(s: TraceStep, byId: Map<string, TraceStep>): number {
  let count: number = 0;
  const seen: Set<string> = new Set<string>();
  seen.add(s.id);
  let parentId: string = s.parentId;
  while (parentId.length > 0 && !seen.has(parentId)) {
    const parent: TraceStep | undefined = byId.get(parentId);
    if (parent === undefined) {
      break; // 父节点不在本页（跨页）→ 深度到此为止
    }
    seen.add(parentId);
    count++;
    parentId = parent.parentId;
  }
  return count;
}

export function waterfallRowsOf(steps: TraceStep[]): WaterfallRow[] {
  const rows: WaterfallRow[] = [];
  if (steps.length === 0) {
    return rows;
  }
  const byId: Map<string, TraceStep> = new Map<string, TraceStep>();
  for (const s of steps) {
    byId.set(s.id, s);
  }
  const depthCache: Map<string, number> = new Map<string, number>();
  const depthOf: (s: TraceStep) => number = (s: TraceStep): number => {
    const hit: number | undefined = depthCache.get(s.id);
    if (hit !== undefined) {
      return hit;
    }
    const d: number = stepDepthOf(s, byId);
    depthCache.set(s.id, d);
    return d;
  };
  const sorted: TraceStep[] = [];
  for (const s of steps) {
    sorted.push(s);
  }
  sorted.sort((a: TraceStep, b: TraceStep): number => {
    const ta: number = stepStartMsOf(a);
    const tb: number = stepStartMsOf(b);
    if (ta !== tb) {
      return ta - tb;
    }
    return depthOf(a) - depthOf(b);
  });
  let minStart: number = Number.MAX_SAFE_INTEGER;
  let maxEnd: number = 0;
  for (const s of sorted) {
    const st: number = stepStartMsOf(s);
    const en: number = stepEndMsOf(s);
    if (st < minStart) {
      minStart = st;
    }
    if (en > maxEnd) {
      maxEnd = en;
    }
  }
  if (minStart > maxEnd) {
    minStart = 0;
    maxEnd = 1;
  }
  const spanMs: number = Math.max(1, maxEnd - minStart);
  for (const s of sorted) {
    const row: WaterfallRow = new WaterfallRow();
    row.step = s;
    row.depth = depthOf(s);
    row.durationMs = Math.max(0, stepEndMsOf(s) - stepStartMsOf(s));
    row.left = 100 * Math.max(0, stepStartMsOf(s) - minStart) / spanMs;
    // Web 同公式：min(width, 100-left) 防越界，min 下限 0.5%（零时长步骤仍可见）
    row.width = Math.max(0.5, Math.min(100 * row.durationMs / spanMs, 100 - row.left));
    rows.push(row);
  }
  return rows;
}

// ───────────────────────── JSON 截断（span 输入/输出/元数据）─────────────────────────

// 单步 input/output/metadata 展示（spec：JSON 截断显示，不整段塞进内存）：
// pretty stringify → cap 截断并标记 truncated；null 输入 = 未采集（UI 显占位文案）
export class JsonView {
  text: string = '';
  truncated: boolean = false;
  empty: boolean = true;
}

export function jsonViewOf(value: Object | null, cap: number): JsonView {
  const out: JsonView = new JsonView();
  if (value === null) {
    return out;
  }
  let s: string = '';
  try {
    const pretty: string = JSON.stringify(value, null, 2);
    s = typeof pretty === 'string' ? pretty : String(value);
  } catch (e) {
    s = String(value);
  }
  out.empty = s.length === 0;
  if (s.length > cap) {
    out.text = s.substring(0, cap);
    out.truncated = true;
  } else {
    out.text = s;
  }
  return out;
}
