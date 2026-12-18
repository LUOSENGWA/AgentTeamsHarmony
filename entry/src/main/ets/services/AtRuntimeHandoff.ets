/*
 * AtRuntimeHandoff.ets —— Worker 运行时切换（Harness handoff）数据层。
 *
 * 端点（controller v1.2.8 worker_runtime_handoff.go，#263/#1655；
 * 老控制器 404/405 无此路由 → 调用方按 isHandoffGoneErr 整卡隐藏，不报错）：
 *   GET  /controller/api/v1/workers/{n}/runtime-handoff   状态快照 + ETag 响应头
 *   POST /controller/api/v1/workers/{n}/runtime-handoff   发起切换
 *
 * 鉴权（服务端）：Manager / platform Admin only（403 = 无权限）。
 *
 * 协议纪律（**禁止裸 PUT spec.runtime**——直改 CRD 绕过 preflight/checkpoint/
 * 恢复状态机，1.2.8 起切换唯一正规入口是本协议）：
 *   1. 先 GET 读当前状态 + 读回 ETag（新 worker 无状态文件 → 无 ETag 头）；
 *   2. POST 必带条件头二选一：
 *        If-Match: "<读回的 ETag>"      （有状态，CAS；过期 → 409 重读后重试）
 *        If-None-Match: *               （无状态，create-if-absent）
 *      两者皆无 → 428；
 *   3. request_id = 幂等重试键 ^[A-Za-z0-9][A-Za-z0-9._-]*$ ≤128；同一 UI
 *      会话内重试复用同一 id（服务端同 id+source+target = 原操作回读，不另起）；
 *   4. POST body 只能 {request_id, target_runtime}（服务端 DisallowUnknownFields，
 *      多一个键都 400）。
 *
 * phase 机（service.WorkerRuntimeState 实读）：
 *   preflight → draining → checkpointed|source_lost → stopped → creating
 *   → recovering → completed（终态）；GET 除 completed 外恒可轮询（2s 节奏）。
 *
 * 状态形状校验（Web mapSnapshot 同款判据）：kind 必须 = WorkerRuntimeState /
 * schema_version = 1，不符抛错（调用方按读失败降级，不渲染半懂不懂的数据）。
 *
 * 错误体（controller httputil.ErrorResponse）：{"message": "..."}；
 * 全部非 2xx → AtHandoffError{status, detail}，调用方按状态码区分。
 *
 * 返回码：400 请求体/ID/目标运行时/条件头非法；403 非 Manager/Admin；
 * 404 老控制器无路由 / worker 不存在；409 已有切换在途 / ETag 冲突 /
 * 源 start 未注册 / 目标 Harness 不支持 workspace prompt；428 未先读；
 * 503 状态存储或源 start 不可用。
 *
 * 缓存：无（显式交互 + 轮询驱动新鲜度；在途 2s 轮询由卡片组件承担）。
 */

import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf } from './ConnectionService';
import { AtConnection } from './ConnectionStore';
import { objOf, strVal, arrVal } from './JsonUtil';
import { t } from './I18n';

// 端点前缀（走 AtLocalDispatch catch-all controller 代理，与 AtTraces/AtAudit 同口径）
const HANDOFF_CTRL: string = '/controller/api/v1';

// ---------- 模型（service.WorkerRuntimeState/WorkerHandoff 字段面） ----------

/** 一次真实后端实例启动（Controller 验证后写入；非进程自称）。 */
export class WorkerRuntimeStart {
  instanceId: string = '';
  processId: string = '';
  runtime: string = '';
}

/** 在途切换操作记录（state.handoff；字段均上游 omitempty 可选）。 */
export class RuntimeHandoffOp {
  id: string = '';
  phase: string = '';
  source: WorkerRuntimeStart = new WorkerRuntimeStart();
  targetRuntime: string = '';
  priorTargets: WorkerRuntimeStart[] = [];
  /** recovering/completed 才出现；completed 时 = 新的 active_start。 */
  target: WorkerRuntimeStart | null = null;
  lostSources: WorkerRuntimeStart[] = [];
  sourceLossReason: string = '';
  sourceStopObservedAt: string = '';
  targetRegisteredAt: string = '';
  completedAt: string = '';
  targetImage: string = '';
}

/** GET 响应（service.WorkerRuntimeStatus）+ 读回的 ETag（已剥引号）。 */
export class RuntimeHandoffSnapshot {
  schemaVersion: number = 0;
  kind: string = '';
  memberPrefix: string = '';
  activeStart: WorkerRuntimeStart | null = null;
  handoff: RuntimeHandoffOp | null = null;
  /** 目标实例启动诊断（仅 GET 返回；非空 = 目标拉起失败）。 */
  targetFailure: string = '';
  /** 未加引号的 ETag（32 hex）；'' = 尚无状态文件（新 worker）。 */
  etag: string = '';
}

// ---------- 错误分型 ----------

/** 域统一错误：status = HTTP 状态码（0 = 本地形状守卫失败）；detail = 错误文本。 */
export class AtHandoffError extends Error {
  status: number = 0;
  detail: string = '';

  constructor(status: number, message: string, detail: string) {
    super(message);
    this.name = 'AtHandoffError';
    this.status = status;
    this.detail = detail;
  }
}

// 非 2xx body → AtHandoffError（{"message": ...} JSON / 纯文本两种形状都解析）
function handoffErrorOf(resp: http.HttpResponse): AtHandoffError {
  const status: number = resp.responseCode;
  const result: Object = resp.result;
  let detail: string = '';
  if (typeof result === 'string') {
    detail = (result as string).trim();
  }
  let text: string = detail;
  if (detail.length > 0) {
    try {
      const rec: Record<string, Object> | null = objOf(JSON.parse(detail));
      if (rec !== null) {
        const msg: string = strVal(rec['message'], '');
        const det: string = strVal(rec['detail'], '');
        text = msg.length > 0 ? msg : (det.length > 0 ? det : detail);
      }
    } catch (e) {
      // 非 JSON 错误体（网关文本/HTML）→ 原样作 detail
    }
  }
  const msg: string = text.length > 0 ? `HTTP ${status}: ${text}` : `HTTP ${status}`;
  return new AtHandoffError(status, msg, text);
}

// 404/405 = 老控制器无此路由（或 worker 不存在）——UI 按「整卡隐藏」处理
export function isHandoffGoneErr(e: Error): boolean {
  if (e instanceof AtHandoffError) {
    const st: number = (e as AtHandoffError).status;
    return st === 404 || st === 405;
  }
  return false;
}

// AtHandoffError 的 status（非本域错误 → 0）
export function handoffErrStatus(e: Error): number {
  return e instanceof AtHandoffError ? (e as AtHandoffError).status : 0;
}

// ---------- 枚举目录 ----------

// phase 全集（9 值，v1.2.8 service 校验分支实读；completed = 终态）
export const RUNTIME_HANDOFF_PHASES: string[] = [
  'preflight', 'draining', 'checkpointed', 'source_lost', 'stopping',
  'stopped', 'creating', 'recovering', 'completed'
];

/** 可切换运行时选项（value = CRD runtime 值；label = 产品名）。 */
export class RuntimeOption {
  value: string = '';
  label: string = '';

  constructor(value: string, label: string) {
    this.value = value;
    this.label = label;
  }
}

// 可切换目标运行时（7 值目录，与插件 WORKER_RUNTIME_OPTIONS 同源；
// 控制器 ValidRuntime 全集更宽——copaw 已退役不作切换目标，
// opencode/qoder/claude-code 等仅供存量 CR 显示）
export const RUNTIME_HANDOFF_OPTIONS: RuntimeOption[] = [
  new RuntimeOption('openclaw', 'OpenClaw'),
  new RuntimeOption('hermes', 'Hermes'),
  new RuntimeOption('qwenpaw', 'QwenPaw'),
  new RuntimeOption('deepseek-harness', 'DeepSeek Harness'),
  new RuntimeOption('openhuman', 'OpenHuman'),
  new RuntimeOption('codex', 'Codex'),
  new RuntimeOption('pi', 'Pi')
];

/** phase → 文案（未知 phase 原样透出，不吞；空 → '?'）。 */
export function handoffPhaseLabel(phase: string): string {
  if (phase === 'preflight') {
    return t($r('app.string.at_runtime_handoff_phase_preflight'));
  }
  if (phase === 'draining') {
    return t($r('app.string.at_runtime_handoff_phase_draining'));
  }
  if (phase === 'checkpointed') {
    return t($r('app.string.at_runtime_handoff_phase_checkpointed'));
  }
  if (phase === 'source_lost') {
    return t($r('app.string.at_runtime_handoff_phase_source_lost'));
  }
  if (phase === 'stopping') {
    return t($r('app.string.at_runtime_handoff_phase_stopping'));
  }
  if (phase === 'stopped') {
    return t($r('app.string.at_runtime_handoff_phase_stopped'));
  }
  if (phase === 'creating') {
    return t($r('app.string.at_runtime_handoff_phase_creating'));
  }
  if (phase === 'recovering') {
    return t($r('app.string.at_runtime_handoff_phase_recovering'));
  }
  if (phase === 'completed') {
    return t($r('app.string.at_runtime_handoff_phase_completed'));
  }
  if (phase.length > 0) {
    return phase;
  }
  return '?';
}

/** phase → 语义色（进行 = 橙/蓝、完成 = 绿、失联 = 红；Harmony 无 antd
 * Tag 预设色体系 → 映射到既有语义色资源，未知/预检 = 中性灰）。 */
export function handoffPhaseColor(phase: string): ResourceColor {
  if (phase === 'source_lost') {
    return $r('app.color.status_error');
  }
  if (phase === 'completed') {
    return $r('app.color.status_success');
  }
  if (phase === 'draining' || phase === 'checkpointed' || phase === 'stopping') {
    return $r('app.color.status_warning');
  }
  if (phase === 'stopped' || phase === 'creating' || phase === 'recovering') {
    return $r('app.color.stat_running');
  }
  return $r('app.color.text_tertiary');
}

/** 运行时显示名（CRD runtime 值 → 产品名；7 值目录同插件 RUNTIME_LABELS；
 * copaw 存量值带 legacy 标注；未知值原样透出，不崩不吞；空 → '–'）。 */
export function runtimeDisplayLabel(runtime: string): string {
  const r: string = runtime.trim();
  for (const opt of RUNTIME_HANDOFF_OPTIONS) {
    if (opt.value === r) {
      return opt.label;
    }
  }
  if (r === 'copaw') {
    return t($r('app.string.at_runtime_copaw'));
  }
  return r.length > 0 ? r : '–';
}

/** 生成 request_id（幂等重试键）："wb-h<ts36>-<rand36>" 恒满足上游
 * validHandoffID ^[A-Za-z0-9][A-Za-z0-9._-]*$ 且 ≤128。 */
export function newHandoffRequestId(): string {
  return 'wb-h' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 10);
}

/** 切换是否仍在途（completed = 终态）。 */
export function isHandoffInProgress(op: RuntimeHandoffOp | null): boolean {
  return op !== null && op.phase.length > 0 && op.phase !== 'completed';
}

// ---------- 解析 ----------

function handoffPath(name: string): string {
  return `${HANDOFF_CTRL}/workers/${encodeURIComponent(name)}/runtime-handoff`;
}

// ETag 响应头值剥外层引号（controller 设置为 `"32hex"`）
function stripQuotes(s: string): string {
  const v: string = s.trim();
  if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) {
    return v.slice(1, -1);
  }
  return v;
}

function parseStart(rec: Record<string, Object>): WorkerRuntimeStart {
  const s: WorkerRuntimeStart = new WorkerRuntimeStart();
  s.instanceId = strVal(rec['instance_id'], '');
  s.processId = strVal(rec['process_id'], '');
  s.runtime = strVal(rec['runtime'], '');
  return s;
}

function parseStartArr(rec: Record<string, Object>, key: string): WorkerRuntimeStart[] {
  const out: WorkerRuntimeStart[] = [];
  const raw: Object[] | null = arrVal(rec[key]);
  if (raw !== null) {
    for (const item of raw) {
      const itemRec: Record<string, Object> | null = objOf(item);
      if (itemRec !== null) {
        out.push(parseStart(itemRec));
      }
    }
  }
  return out;
}

function parseOp(rec: Record<string, Object>): RuntimeHandoffOp {
  const op: RuntimeHandoffOp = new RuntimeHandoffOp();
  op.id = strVal(rec['id'], '');
  op.phase = strVal(rec['phase'], '');
  const src: Record<string, Object> | null = objOf(rec['source']);
  if (src !== null) {
    op.source = parseStart(src);
  }
  op.targetRuntime = strVal(rec['target_runtime'], '');
  op.priorTargets = parseStartArr(rec, 'prior_targets');
  const tgt: Record<string, Object> | null = objOf(rec['target']);
  op.target = tgt === null ? null : parseStart(tgt);
  op.lostSources = parseStartArr(rec, 'lost_sources');
  op.sourceLossReason = strVal(rec['source_loss_reason'], '');
  op.sourceStopObservedAt = strVal(rec['source_stop_observed_at'], '');
  op.targetRegisteredAt = strVal(rec['target_registered_at'], '');
  op.completedAt = strVal(rec['completed_at'], '');
  op.targetImage = strVal(rec['target_image'], '');
  return op;
}

// 状态形状守卫（Web mapSnapshot 同判据）：kind/schema_version 不符 = 不支持
// 的状态格式 → 显式抛错（status=0；调用方按读失败降级，不渲染半懂不懂的数据）
function mapSnapshot(payload: Object, resp: http.HttpResponse): RuntimeHandoffSnapshot {
  const rec: Record<string, Object> | null = objOf(payload);
  const body: Record<string, Object> = rec !== null ? rec : {};
  const snap: RuntimeHandoffSnapshot = new RuntimeHandoffSnapshot();
  const kindRaw: Object | undefined = body['kind'];
  if (kindRaw !== undefined && typeof kindRaw === 'string' && (kindRaw as string) !== 'WorkerRuntimeState') {
    throw new AtHandoffError(0, `unsupported handoff state kind: ${kindRaw as string}`, '');
  }
  const svRaw: Object | undefined = body['schema_version'];
  if (svRaw !== undefined && typeof svRaw === 'number' && (svRaw as number) !== 1) {
    throw new AtHandoffError(0, `unsupported handoff schema_version: ${svRaw as number}`, '');
  }
  snap.schemaVersion = typeof svRaw === 'number' ? (svRaw as number) : 0;
  snap.kind = strVal(body['kind'], '');
  snap.memberPrefix = strVal(body['member_prefix'], '');
  const active: Record<string, Object> | null = objOf(body['active_start']);
  snap.activeStart = active === null ? null : parseStart(active);
  const handoffRec: Record<string, Object> | null = objOf(body['handoff']);
  snap.handoff = handoffRec === null ? null : parseOp(handoffRec);
  snap.targetFailure = strVal(body['target_failure'], '');
  const etagV: Object | undefined = resp.header['etag'];
  snap.etag = (typeof etagV === 'string') ? stripQuotes(etagV as string) : '';
  return snap;
}

// ---------- 端点族 ----------

/**
 * 读当前交接状态（GET，读回 ETag）。
 * 404 = 老控制器无此路由 / worker 不存在 → 调用方整卡隐藏（能力探测）；
 * 403 = 无权限；503 = 状态存储不可用（读失败显形）。
 */
export async function fetchRuntimeHandoff(conn: AtConnection, name: string): Promise<RuntimeHandoffSnapshot> {
  const resp: http.HttpResponse = await doAtRequest(handoffPath(name), http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw handoffErrorOf(resp);
  }
  return mapSnapshot(jsonOf(resp), resp);
}

/**
 * 发起切换（POST）：body 仅 {request_id, target_runtime}（服务端
 * DisallowUnknownFields）；条件头按读回 ETag 二选一：
 *   etag 非空 → If-Match: "<etag>"（CAS；过期 → 409 重读后重试）
 *   etag 为空 → If-None-Match: *（尚无状态文件，create-if-absent）
 * 返回发起后的最新状态（含新 ETag）。
 */
export async function startRuntimeHandoff(conn: AtConnection, name: string, target: string,
  etag: string, requestId: string): Promise<RuntimeHandoffSnapshot> {
  const body: Record<string, Object> = {};
  body['request_id'] = requestId;
  body['target_runtime'] = target;
  const headers: Record<string, string> = {};
  if (etag.length > 0) {
    headers['If-Match'] = `"` + etag + `"`;
  } else {
    headers['If-None-Match'] = '*';
  }
  const resp: http.HttpResponse =
    await doAtRequest(handoffPath(name), http.RequestMethod.POST, JSON.stringify(body), conn, headers);
  if (!okOf(resp)) {
    throw handoffErrorOf(resp);
  }
  return mapSnapshot(jsonOf(resp), resp);
}
