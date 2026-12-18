/*
 * 聊天房间上下文用量数据面（上游 Web #365 + AgentTeams /api/v1/chat/context）。
 *
 * 契约以 AgentTeams 上游源码为准（@ bd527fbee）：
 *   agentteams-controller/internal/server/chat_context.go
 *     GET  /api/v1/chat/context?room_id=&agent_id=          （:28 常量；:136-138 参数读取；:127-130 身份门）
 *     POST /api/v1/chat/context/compact | /cancel           （:192-199 动作路由）
 *          body = {"room_id","agent_id"}，DisallowUnknownFields 严格解码（:144-149）
 *     响应 contextUsage（:49-55）：{status, used_tokens?, window_tokens?, run_id?, read_only?}
 *       - status ∈ ready|busy|queued|compacting|unavailable|unsupported|failed（:233-244 valid()）
 *       - used/window 必须成对；used >= 0 且 window > 0；ready 必须带 used（:234-239）
 *       - run_id ≤ 255；read_only 由服务端按调用者只读身份置位（:131,:229）
 *     错误语义（页面据此渲染门态）：
 *       401 = 未认证（Matrix 会话无效）；403 = 未加入房间 / 只读身份写 / 非 Human（:127-130,:140-142,:169-172）；
 *       404 = agent 不存在（:178-180）；405/501/上游 404 由 controller 折成 200 {status:"unsupported"}（:219-222）；
 *       409 = 动作冲突（保留分类，诚实提示）；502 = 上游 agent 响应无效（:225-227）；
 *       503 = 上下文服务不可用 / agent 不可达 / 凭据缺失（:155-157,:173-176,:182-185,:214-216）。
 *   上游 Web #365：context-usage 组件
 *     - 百分比 = used * 100 / window，仅安全整数且 window > 0（:26-32）；
 *     - 阈值色 <50 绿 / <65 黄 / <80 橙 / 其余红（:21-24 usageTone）；
 *     - 403 文案「没有权限操作当前会话」（:70）。
 *
 * App 侧控制器基路径 = `/controller/api/v1/...`（本地 dispatch 剥 /controller 后拨 Controller
 * /api/v1/...，与 AtTraces / AtMonitoring 同款链路）。
 *
 * 严格解析（与 Go valid() 同口径，宁可判无效也不显示假值）：
 *   - status 不在 7 值内 → 无效；used/window 仅一个存在 → 无效；
 *   - 非 number / 非安全整数 / used<0 / window<=0 → 无效（不采用，不显示假 0%）；
 *   - ready 无 used → 无效；run_id/read_only 类型不符 → 无效（Go json.Unmarshal 亦会失败）。
 * 降级口径：
 *   - HTTP 404/405 → 返回 status='unsupported' + endpointMissing=true（**不抛**；老控制器无该端点 →
 *     入口隐藏、房间详情与输入区零变化）；
 *   - 其余非 2xx → 抛 ChatContextError（带 code/kind）；传输层失败由 doAtRequest 抛 AtRequestError，
 *     经 chatContextErrorKindOf 归类为 'network'。
 */
import { http } from '@kit.NetworkKit';
import { AtConnection } from './ConnectionStore';
import { doAtRequest, okOf, jsonOf } from './ConnectionService';
import { quote } from './local/AtLocalCore';
import { objOf } from './JsonUtil';

// 错误分类（UI 只按 kind 出文案，不解析 message）
export const CHAT_CONTEXT_ERR_AUTH: string = 'auth';              // 401
export const CHAT_CONTEXT_ERR_FORBIDDEN: string = 'forbidden';    // 403
export const CHAT_CONTEXT_ERR_CONFLICT: string = 'conflict';      // 409
export const CHAT_CONTEXT_ERR_UNAVAILABLE: string = 'unavailable'; // 503
export const CHAT_CONTEXT_ERR_INVALID: string = 'invalid';        // 502 / 响应形状不符
export const CHAT_CONTEXT_ERR_HTTP: string = 'http';              // 其它非 2xx
export const CHAT_CONTEXT_ERR_NETWORK: string = 'network';        // 传输层失败（AtRequestError）

// 契约状态枚举（chat_context.go:237-243）
const CONTEXT_STATUS_READY: string = 'ready';
const CONTEXT_STATUS_BUSY: string = 'busy';
const CONTEXT_STATUS_QUEUED: string = 'queued';
const CONTEXT_STATUS_COMPACTING: string = 'compacting';
const CONTEXT_STATUS_UNAVAILABLE: string = 'unavailable';
const CONTEXT_STATUS_UNSUPPORTED: string = 'unsupported';
const CONTEXT_STATUS_FAILED: string = 'failed';

// POST 严格两键（chat_context.go:144-149 DisallowUnknownFields：多余键 → 400）
class ChatContextBody {
  room_id: string = '';
  agent_id: string = '';
}

const CHAT_CONTEXT_HEADERS: Record<string, string> = {
  'Content-Type': 'application/json'
};

// 上下文用量（wire 字段用 camelCase 承载；endpointMissing 为本地标记，非 wire）
export class ChatContextUsage {
  status: string = '';
  usedTokens: number | null = null;
  windowTokens: number | null = null;
  runId: string = '';
  readOnly: boolean = false;
  // 本地标记：HTTP 404/405 = 老控制器无 /chat/context 端点（入口隐藏，不当作失败）
  endpointMissing: boolean = false;
}

// 带分类的上下文门错误（code = HTTP 状态码；传输层错误为 0）
export class ChatContextError extends Error {
  code: number = 0;
  kind: string = CHAT_CONTEXT_ERR_HTTP;

  constructor(code: number, kind: string, message: string) {
    super(message);
    this.name = 'ChatContextError';
    this.code = code;
    this.kind = kind;
  }
}

// 契约状态白名单（chat_context.go:237-243）
export function chatContextStatusValid(status: string): boolean {
  return status === CONTEXT_STATUS_READY || status === CONTEXT_STATUS_BUSY
    || status === CONTEXT_STATUS_QUEUED || status === CONTEXT_STATUS_COMPACTING
    || status === CONTEXT_STATUS_UNAVAILABLE || status === CONTEXT_STATUS_UNSUPPORTED
    || status === CONTEXT_STATUS_FAILED;
}

// wire → 模型（严格；不合法返回 null，调用方按无效响应处理，绝不伪造 0%）
export function parseChatContextUsage(raw: Object): ChatContextUsage | null {
  const o: Record<string, Object> | null = objOf(raw);
  if (o === null) {
    return null;
  }
  const statusRaw: Object | undefined = o['status'];
  if (typeof statusRaw !== 'string' || !chatContextStatusValid(statusRaw as string)) {
    return null;
  }
  const status: string = statusRaw as string;
  // run_id / read_only：存在即必须是契约类型（Go json.Unmarshal 对类型不符直接失败）
  let runId: string = '';
  const runRaw: Object | undefined = o['run_id'];
  if (runRaw !== undefined && runRaw !== null) {
    if (typeof runRaw !== 'string') {
      return null;
    }
    runId = runRaw as string;
    if (runId.length > 255) {
      return null;
    }
  }
  let readOnly: boolean = false;
  const roRaw: Object | undefined = o['read_only'];
  if (roRaw !== undefined && roRaw !== null) {
    if (typeof roRaw !== 'boolean') {
      return null;
    }
    readOnly = roRaw as boolean;
  }
  // used/window：成对存在；必须是安全整数；used >= 0、window > 0（valid() :234）
  const usedRaw: Object | undefined = o['used_tokens'];
  const windowRaw: Object | undefined = o['window_tokens'];
  const hasUsed: boolean = usedRaw !== undefined && usedRaw !== null;
  const hasWindow: boolean = windowRaw !== undefined && windowRaw !== null;
  if (hasUsed !== hasWindow) {
    return null;
  }
  let used: number | null = null;
  let window: number | null = null;
  if (hasUsed) {
    if (typeof usedRaw !== 'number' || typeof windowRaw !== 'number') {
      return null;
    }
    const u: number = usedRaw as number;
    const w: number = windowRaw as number;
    if (!Number.isSafeInteger(u) || !Number.isSafeInteger(w) || u < 0 || w <= 0) {
      return null;
    }
    used = u;
    window = w;
  }
  // ready 必须带用量（valid() :238-239）
  if (status === CONTEXT_STATUS_READY && used === null) {
    return null;
  }
  const out: ChatContextUsage = new ChatContextUsage();
  out.status = status;
  out.usedTokens = used;
  out.windowTokens = window;
  out.runId = runId;
  out.readOnly = readOnly;
  return out;
}

// 百分比（上游 Web context-usage 同口径）：unavailable/unsupported 不给百分比；
// used/window 缺一或 window<=0 → null（调用方显「—」/状态文案，不显示假 0%）。
export function chatContextPercentOf(usage: ChatContextUsage): number | null {
  if (usage.status === CONTEXT_STATUS_UNAVAILABLE || usage.status === CONTEXT_STATUS_UNSUPPORTED
    || usage.status.length === 0) {
    return null;
  }
  if (usage.usedTokens === null || usage.windowTokens === null || usage.windowTokens <= 0) {
    return null;
  }
  return usage.usedTokens * 100 / usage.windowTokens;
}

// 阈值色（上游 Web usageTone 逐档）：<50 绿 / <65 黄 / <80 橙 / 其余红；先判阈值后取整
export function chatContextToneOf(percent: number): string {
  if (percent < 50) {
    return 'green';
  }
  if (percent < 65) {
    return 'yellow';
  }
  if (percent < 80) {
    return 'orange';
  }
  return 'red';
}

// 百分比文案：向下取整（上游 Web Math.floor(value) 同口径；>100% 原样显示，不截断数值）
export function chatContextPercentTextOf(percent: number): string {
  return `${Math.floor(percent)}%`;
}

// 环形进度值：钳到 [0,100]（Progress 自身也会钳，但显式钳避免依赖实现）
export function chatContextRingValueOf(percent: number | null): number {
  if (percent === null) {
    return 0;
  }
  return Math.min(100, Math.max(0, percent));
}

// Token 千分位（上游 Web toLocaleString 的确定性移植，避免跟随系统 locale）
export function chatContextTokenTextOf(tokens: number): string {
  const n: number = Math.floor(tokens);
  const neg: boolean = n < 0;
  const s: string = `${neg ? -n : n}`;
  let out: string = '';
  for (let i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 === 0) {
      out += ',';
    }
    out += s.charAt(i);
  }
  return neg ? `-${out}` : out;
}

// 错误归类：ChatContextError 取 kind；传输层/未知异常按 network（UI 出通用失败文案）
export function chatContextErrorKindOf(e: Error): string {
  if (e instanceof ChatContextError) {
    return (e as ChatContextError).kind;
  }
  return CHAT_CONTEXT_ERR_NETWORK;
}

// 非 2xx → 分类错误（404/405 已在响应层折成 unsupported，不进入这里）
function chatContextErrorOf(code: number): ChatContextError {
  if (code === 401) {
    return new ChatContextError(code, CHAT_CONTEXT_ERR_AUTH, `HTTP ${code}`);
  }
  if (code === 403) {
    return new ChatContextError(code, CHAT_CONTEXT_ERR_FORBIDDEN, `HTTP ${code}`);
  }
  if (code === 409) {
    return new ChatContextError(code, CHAT_CONTEXT_ERR_CONFLICT, `HTTP ${code}`);
  }
  if (code === 503) {
    return new ChatContextError(code, CHAT_CONTEXT_ERR_UNAVAILABLE, `HTTP ${code}`);
  }
  if (code === 502) {
    return new ChatContextError(code, CHAT_CONTEXT_ERR_INVALID, `HTTP ${code}`);
  }
  return new ChatContextError(code, CHAT_CONTEXT_ERR_HTTP, `HTTP ${code}`);
}

// 响应归一：404/405 → unsupported（endpointMissing=true，不抛）；非 2xx → 抛分类错误；
// 2xx 严格解析（不合法 → invalid）。200 {status:"unsupported"} 保留 endpointMissing=false
//（= 新控制器 + 该 agent 不支持；入口仍可见并诚实展示「不支持上下文用量」）。
function chatContextResponseOf(resp: http.HttpResponse): ChatContextUsage {
  const code: number = resp.responseCode;
  if (code === 404 || code === 405) {
    const legacy: ChatContextUsage = new ChatContextUsage();
    legacy.status = CONTEXT_STATUS_UNSUPPORTED;
    legacy.endpointMissing = true;
    return legacy;
  }
  if (!okOf(resp)) {
    throw chatContextErrorOf(code);
  }
  let raw: Object;
  try {
    raw = jsonOf(resp);
  } catch (e) {
    throw new ChatContextError(0, CHAT_CONTEXT_ERR_INVALID, 'invalid context response');
  }
  const usage: ChatContextUsage | null = parseChatContextUsage(raw);
  if (usage === null) {
    throw new ChatContextError(0, CHAT_CONTEXT_ERR_INVALID, 'invalid context response');
  }
  return usage;
}

// GET /controller/api/v1/chat/context?room_id=&agent_id=
export async function fetchChatContext(conn: AtConnection, roomId: string, agentId: string): Promise<ChatContextUsage> {
  const path: string = `/controller/api/v1/chat/context?room_id=${quote(roomId, '')}&agent_id=${quote(agentId, '')}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  return chatContextResponseOf(resp);
}

// POST /controller/api/v1/chat/context/{compact|cancel}，body 严格 {room_id, agent_id}
async function postChatContextAction(conn: AtConnection, roomId: string, agentId: string,
  action: string): Promise<ChatContextUsage> {
  // 契约两键（chat_context.go:132-149）：键名与顺序无关，只允许 room_id/agent_id
  const body: ChatContextBody = new ChatContextBody();
  body.room_id = roomId;
  body.agent_id = agentId;
  const path: string = `/controller/api/v1/chat/context/${action}`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.POST, JSON.stringify(body), conn, CHAT_CONTEXT_HEADERS);
  return chatContextResponseOf(resp);
}

// 触发压缩（ready 才由 UI 放行；POST 结果即新状态，可能为 queued/compacting/ready）
export function compactChatContext(conn: AtConnection, roomId: string, agentId: string): Promise<ChatContextUsage> {
  return postChatContextAction(conn, roomId, agentId, 'compact');
}

// 取消排队 / 取消压缩（busy/queued/compacting 才由 UI 放行；结果以响应为准，不本地臆断）
export function cancelChatContext(conn: AtConnection, roomId: string, agentId: string): Promise<ChatContextUsage> {
  return postChatContextAction(conn, roomId, agentId, 'cancel');
}
