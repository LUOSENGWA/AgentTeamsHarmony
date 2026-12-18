/*
 * 任务面（/api/v1/tasks 组）· 取数与严格解析（数据层；页面/组件落位待定）
 *
 * ⚠ 勿当死代码删：当前构建暂未接线（UI 消费者后续接入）——
 *   本文件与 AtTaskTypes.ets 暂保留。
 *
 * 契约出处（AgentTeams 上游 @ 7975ce891；模型/字段清单见 AtTaskTypes.ets 头注释）：
 *   controller 路由  agentteams-controller/internal/server/taskforge_gateway_routes.go:90/92/115/120/121/122
 *   controller 转发  agentteams-controller/internal/taskforge/gateway.go:62-98（→ service /internal/v1/tasks*；
 *                    gateway.go:481-551 原样透传 service 状态码/响应体）
 *   service handler  上游 AgentTeams 服务契约
 *   service 存储排序 上游 AgentTeams 服务契约（列表 updated_at 降序）、
 *                    950-1001（timeline/checkpoints seq 降序）、1020-1021（artifacts created_at 降序）
 *
 * 解析口径（严格；缺省不臆造）：
 *   1) 2xx 信封形状不符（非 JSON / 非对象 / 列表键缺失或非数组）→ shapeMismatch=true，
 *      不抛错、不伪装成空列表（空数组合法，与形状不符互斥）。
 *   2) 条目级：必需键 = 身份键（id/EventID/CheckpointID/ArtifactID/review_id；缺失、非串、空串
 *      → 该条计入 dropped*）+ 任务展示/状态协议键（title/status 必须为 string）。
 *      其余契约键：缺省 → 契约空值（''/0/false/[]，不臆造）；键存在但类型不符 → 形状不符（整条丢）。
 *      全部原数组条目都解析失败且原数组非空 → shapeMismatch=true（典型：旧代际 teamTask 只有 task_id）。
 *   3) 404/405 → unsupported=true（老控制器无任务面；与空列表/无数据区分），不抛；
 *      401/403/409/5xx 与网络层错误 → 原样抛 AtWfError(status) / AtRequestError，不吞不伪造。
 *      注意：timeline/checkpoints/artifacts/reviews 的 404 在**新**控制器上也可能来自
 *      「任务不存在」（service authorizeTask → Store.Get → 404），
 *      两种来源仅凭状态码不可区分 → 统一 unsupported=true，UI 不得断言是「旧控制器」。
 *      网络层：doAtRequest→dialController 把传输失败归一为 502（detail 带原因，AtLocalCore
 *      proxyLoop 尾部）后由本层原样抛；doAtRequest 自身抛出的 AtRequestError 不捕获、原样透传。
 *   4) 路径统一用 AT_CTRL（services/team/teamTypes.ets，值 '/api/v1'），不散拼前缀。
 *   5) 任务房间号：task 模型保留 roomId（roomID 优先 / room_id 回退；都缺省 = ''
 *      = 该代际不提供房间号，不伪造）——契约与真实来源见 AtTaskTypes.AtTaskSummary.roomId 注释。
 */
import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf } from './ConnectionService';
import { AtConnection } from './ConnectionStore';
import { objOf, strOf, numOf, boolOf, arrVal } from './JsonUtil';
import { AT_CTRL } from './team/teamTypes';
import { AtWfError } from './workflow/wfTypes';
import {
  AtReviewTarget,
  AtTaskArtifact,
  AtTaskArtifactsResult,
  AtTaskCheckpoint,
  AtTaskCheckpointsResult,
  AtTaskDetailResult,
  AtTaskEvent,
  AtTaskListQuery,
  AtTaskReview,
  AtTaskReviewResult,
  AtTaskSummary,
  AtTaskTimelineResult,
  AtTasksPage
} from './AtTaskTypes';

// ==================== 错误/响应取体 ====================

/** 错误体摘要（只读文案，不改状态码语义）：service problem+json {detail} →
 *  controller {message} → gateway {"error":{"code","message"}}（AtTaskTypes.ets 头注释）。 */
function errorDetailOf(resp: http.HttpResponse): string {
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    return '';
  }
  try {
    const rec: Record<string, Object> | null = objOf(JSON.parse(result as string) as Object);
    if (rec === null) {
      return '';
    }
    const detail: string = strOf(rec, 'detail', '');
    if (detail.length > 0) {
      return detail;
    }
    const message: string = strOf(rec, 'message', '');
    if (message.length > 0) {
      return message;
    }
    const err: Record<string, Object> | null = objOf(rec['error']);
    if (err !== null) {
      return strOf(err, 'message', '');
    }
    return strOf(rec, 'error', '');
  } catch (e) {
    // 非 JSON 错误体（网关 HTML / 空 body）→ 只留状态码，不造原因
    return '';
  }
}

/** 非 2xx 原样抛（401/403/409/5xx；带 HTTP status，供 UI 分档诚实透出）。 */
function failWith(resp: http.HttpResponse): AtWfError {
  return new AtWfError(resp.responseCode, errorDetailOf(resp));
}

/** 404/405 = 老控制器无任务面（http.go:530 之外的 service 面不存在）→ 可区分「不支持」。 */
function isUnsupportedStatus(code: number): boolean {
  return code === 404 || code === 405;
}

/** 2xx 响应体 → 对象；非 JSON / 非对象 → null（调用方标 shapeMismatch，不抛）。 */
function jsonObjectOf(resp: http.HttpResponse): Record<string, Object> | null {
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    return null;
  }
  try {
    return objOf(JSON.parse(result as string) as Object);
  } catch (e) {
    return null;
  }
}

// ==================== 严格字段判定 ====================

/** 线类型判定：kind = str|num|bool|strarr|raw。
 *  required=true：键必须存在且类型相符；false：键缺省放行（调用方取空值），存在则类型必须相符。
 *  raw = 契约允许任意 JSON（reviewers 为 json.RawMessage），不做类型判定。 */
function wireTypeOk(r: Record<string, Object>, key: string, kind: string, required: boolean): boolean {
  const v: Object = r[key];
  if (v === undefined || v === null) {
    return !required;
  }
  if (kind === 'str') {
    return typeof v === 'string';
  }
  if (kind === 'num') {
    return typeof v === 'number';
  }
  if (kind === 'bool') {
    return typeof v === 'boolean';
  }
  if (kind === 'strarr') {
    if (!Array.isArray(v)) {
      return false;
    }
    for (const it of v as Object[]) {
      if (typeof it !== 'string') {
        return false;
      }
    }
    return true;
  }
  return true;
}

/** time.Time 取值：Go 零值（0001-01-01T00:00:00Z）在 wire 上仍会出现（omitempty 对 struct 无效）
 *  → 归一空串（无值不伪造）；真实时间 RFC3339 原样保留。 */
function timeOf(r: Record<string, Object>, key: string): string {
  const s: string = strOf(r, key, '');
  return s.indexOf('0001-01-01T00:00:00') === 0 ? '' : s;
}

// ==================== 条目解析（严格） ====================

/** taskView → AtTaskSummary；null = 该条形状不符。 */
function taskSummaryOf(raw: Object): AtTaskSummary | null {
  const r: Record<string, Object> | null = objOf(raw);
  if (r === null) {
    return null;
  }
  // 必需键（无 omitempty 且无它不可消费）：id / title / status
  if (!wireTypeOk(r, 'id', 'str', true) ||
      !wireTypeOk(r, 'title', 'str', true) ||
      !wireTypeOk(r, 'status', 'str', true)) {
    return null;
  }
  const id: string = strOf(r, 'id', '');
  if (id.length === 0) {
    return null;
  }
  // 其余键：缺省 → 空值；存在但类型不符 → 形状不符（整条丢，不猜测）
  if (!wireTypeOk(r, 'project_uid', 'str', false) ||
      !wireTypeOk(r, 'parent_task_id', 'str', false) ||
      !wireTypeOk(r, 'executing_team_id', 'str', false) ||
      !wireTypeOk(r, 'task_kind', 'str', false) ||
      !wireTypeOk(r, 'team_id', 'str', false) ||
      !wireTypeOk(r, 'main_task_id', 'str', false) ||
      !wireTypeOk(r, 'scope_type', 'str', false) ||
      !wireTypeOk(r, 'scope_id', 'str', false) ||
      !wireTypeOk(r, 'review_status', 'str', false) ||
      !wireTypeOk(r, 'description', 'str', false) ||
      !wireTypeOk(r, 'result_status', 'str', false) ||
      !wireTypeOk(r, 'assignee_type', 'str', false) ||
      !wireTypeOk(r, 'assignee_id', 'str', false) ||
      !wireTypeOk(r, 'creator_type', 'str', false) ||
      !wireTypeOk(r, 'creator_id', 'str', false) ||
      !wireTypeOk(r, 'blocked_reason', 'str', false) ||
      !wireTypeOk(r, 'submission_id', 'str', false) ||
      !wireTypeOk(r, 'cancel_reason', 'str', false) ||
      !wireTypeOk(r, 'replacement_task_id', 'str', false) ||
      !wireTypeOk(r, 'decision_status', 'str', false) ||
      !wireTypeOk(r, 'lease_holder_type', 'str', false) ||
      !wireTypeOk(r, 'lease_holder_id', 'str', false) ||
      !wireTypeOk(r, 'retry_of_task_id', 'str', false) ||
      !wireTypeOk(r, 'source_event_id', 'str', false) ||
      !wireTypeOk(r, 'final_recipient_type', 'str', false) ||
      !wireTypeOk(r, 'final_recipient_id', 'str', false) ||
      !wireTypeOk(r, 'dispatch_agent_id', 'str', false) ||
      !wireTypeOk(r, 'roomID', 'str', false) ||
      !wireTypeOk(r, 'room_id', 'str', false) ||
      !wireTypeOk(r, 'cancelled_at', 'str', false) ||
      !wireTypeOk(r, 'lease_until', 'str', false) ||
      !wireTypeOk(r, 'created_at', 'str', false) ||
      !wireTypeOk(r, 'updated_at', 'str', false) ||
      !wireTypeOk(r, 'review_round', 'num', false) ||
      !wireTypeOk(r, 'max_review_rounds', 'num', false) ||
      !wireTypeOk(r, 'priority', 'num', false) ||
      !wireTypeOk(r, 'attempt', 'num', false) ||
      !wireTypeOk(r, 'version', 'num', false)) {
    return null;
  }
  const t: AtTaskSummary = new AtTaskSummary();
  t.id = id;
  t.projectUid = strOf(r, 'project_uid', '');
  // 任务房间号（「一个主 Task 对应一个任务房间」契约）：
  // roomID（camel 口径）优先 → room_id（任务面实际 snake 口径）回退；都缺 → ''（该代际不
  // 提供，不伪造）。当前 service taskView 不下发房间号，故本路径通常为 ''；真实来源见
  // AtTaskTypes.AtTaskSummary.roomId 注释（tasks_detail.room_id / task meta room_id）。
  const roomIdCamel: string = strOf(r, 'roomID', '');
  t.roomId = roomIdCamel.length > 0 ? roomIdCamel : strOf(r, 'room_id', '');
  t.parentTaskId = strOf(r, 'parent_task_id', '');
  t.executingTeamId = strOf(r, 'executing_team_id', '');
  t.taskKind = strOf(r, 'task_kind', '');
  t.teamId = strOf(r, 'team_id', '');
  t.mainTaskId = strOf(r, 'main_task_id', '');
  t.scopeType = strOf(r, 'scope_type', '');
  t.scopeId = strOf(r, 'scope_id', '');
  t.reviewStatus = strOf(r, 'review_status', '');
  t.reviewRound = numOf(r, 'review_round', 0);
  t.maxReviewRounds = numOf(r, 'max_review_rounds', 0);
  t.title = strOf(r, 'title', '');
  t.description = strOf(r, 'description', '');
  t.status = strOf(r, 'status', '');
  t.resultStatus = strOf(r, 'result_status', '');
  t.priority = numOf(r, 'priority', 0);
  t.assigneeType = strOf(r, 'assignee_type', '');
  t.assigneeId = strOf(r, 'assignee_id', '');
  t.creatorType = strOf(r, 'creator_type', '');
  t.creatorId = strOf(r, 'creator_id', '');
  t.blockedReason = strOf(r, 'blocked_reason', '');
  t.submissionId = strOf(r, 'submission_id', '');
  t.cancelReason = strOf(r, 'cancel_reason', '');
  t.replacementTaskId = strOf(r, 'replacement_task_id', '');
  t.cancelledAt = timeOf(r, 'cancelled_at');
  t.decisionStatus = strOf(r, 'decision_status', '');
  t.leaseHolderType = strOf(r, 'lease_holder_type', '');
  t.leaseHolderId = strOf(r, 'lease_holder_id', '');
  t.leaseUntil = timeOf(r, 'lease_until');
  t.attempt = numOf(r, 'attempt', 0);
  t.version = numOf(r, 'version', 0);
  t.createdAt = strOf(r, 'created_at', '');
  t.updatedAt = strOf(r, 'updated_at', '');
  t.retryOfTaskId = strOf(r, 'retry_of_task_id', '');
  t.sourceEventId = strOf(r, 'source_event_id', '');
  t.finalRecipientType = strOf(r, 'final_recipient_type', '');
  t.finalRecipientId = strOf(r, 'final_recipient_id', '');
  t.dispatchAgentId = strOf(r, 'dispatch_agent_id', '');
  // reviewers：json.RawMessage（契约任意 JSON；实际形状 [{"type","id"}]）——数组按对象条目解析，
  // 非法元素跳过（契约本身不保证结构，不算形状不符）
  const reviewers: Object[] | null = arrVal(r['reviewers']);
  if (reviewers !== null) {
    for (const item of reviewers) {
      const ro: Record<string, Object> | null = objOf(item);
      if (ro === null) {
        continue;
      }
      const target: AtReviewTarget = new AtReviewTarget();
      target.type = strOf(ro, 'type', '');
      target.id = strOf(ro, 'id', '');
      t.reviewers.push(target);
    }
  }
  return t;
}

/** Event（键 = Go 字段名）→ AtTaskEvent；null = 该条形状不符。 */
function taskEventOf(raw: Object): AtTaskEvent | null {
  const r: Record<string, Object> | null = objOf(raw);
  if (r === null) {
    return null;
  }
  if (!wireTypeOk(r, 'EventID', 'str', true)) {
    return null;
  }
  const id: string = strOf(r, 'EventID', '');
  if (id.length === 0) {
    return null;
  }
  if (!wireTypeOk(r, 'Seq', 'num', false) ||
      !wireTypeOk(r, 'Kind', 'str', false) ||
      !wireTypeOk(r, 'FromStatus', 'str', false) ||
      !wireTypeOk(r, 'ToStatus', 'str', false) ||
      !wireTypeOk(r, 'ActorType', 'str', false) ||
      !wireTypeOk(r, 'ActorID', 'str', false) ||
      !wireTypeOk(r, 'Action', 'str', false) ||
      !wireTypeOk(r, 'CreatedAt', 'str', false)) {
    return null;
  }
  const e: AtTaskEvent = new AtTaskEvent();
  e.eventId = id;
  e.seq = numOf(r, 'Seq', 0);
  e.kind = strOf(r, 'Kind', '');
  e.fromStatus = strOf(r, 'FromStatus', '');
  e.toStatus = strOf(r, 'ToStatus', '');
  e.actorType = strOf(r, 'ActorType', '');
  e.actorId = strOf(r, 'ActorID', '');
  e.action = strOf(r, 'Action', '');
  e.createdAt = timeOf(r, 'CreatedAt');
  return e;
}

/** Checkpoint（键 = Go 字段名）→ AtTaskCheckpoint；null = 该条形状不符。 */
function taskCheckpointOf(raw: Object): AtTaskCheckpoint | null {
  const r: Record<string, Object> | null = objOf(raw);
  if (r === null) {
    return null;
  }
  if (!wireTypeOk(r, 'CheckpointID', 'str', true)) {
    return null;
  }
  const id: string = strOf(r, 'CheckpointID', '');
  if (id.length === 0) {
    return null;
  }
  if (!wireTypeOk(r, 'Seq', 'num', false) ||
      !wireTypeOk(r, 'Kind', 'str', false) ||
      !wireTypeOk(r, 'Name', 'str', false) ||
      !wireTypeOk(r, 'StateHash', 'str', false) ||
      !wireTypeOk(r, 'Pinned', 'bool', false) ||
      !wireTypeOk(r, 'CreatedAt', 'str', false)) {
    return null;
  }
  const c: AtTaskCheckpoint = new AtTaskCheckpoint();
  c.checkpointId = id;
  c.seq = numOf(r, 'Seq', 0);
  c.kind = strOf(r, 'Kind', '');
  c.name = strOf(r, 'Name', '');
  c.stateHash = strOf(r, 'StateHash', '');
  c.pinned = boolOf(r, 'Pinned', false);
  c.createdAt = timeOf(r, 'CreatedAt');
  return c;
}

/** Artifact（混合 tag 键）→ AtTaskArtifact；null = 该条形状不符。 */
function taskArtifactOf(raw: Object): AtTaskArtifact | null {
  const r: Record<string, Object> | null = objOf(raw);
  if (r === null) {
    return null;
  }
  if (!wireTypeOk(r, 'ArtifactID', 'str', true)) {
    return null;
  }
  const id: string = strOf(r, 'ArtifactID', '');
  if (id.length === 0) {
    return null;
  }
  if (!wireTypeOk(r, 'Name', 'str', false) ||
      !wireTypeOk(r, 'ObjectKey', 'str', false) ||
      !wireTypeOk(r, 'provider', 'str', false) ||
      !wireTypeOk(r, 'bucket', 'str', false) ||
      !wireTypeOk(r, 'version_id', 'str', false) ||
      !wireTypeOk(r, 'etag', 'str', false) ||
      !wireTypeOk(r, 'snapshot_id', 'str', false) ||
      !wireTypeOk(r, 'Size', 'num', false) ||
      !wireTypeOk(r, 'Version', 'num', false) ||
      !wireTypeOk(r, 'Sha256', 'str', false) ||
      !wireTypeOk(r, 'CreatedAt', 'str', false)) {
    return null;
  }
  const a: AtTaskArtifact = new AtTaskArtifact();
  a.artifactId = id;
  a.name = strOf(r, 'Name', '');
  a.objectKey = strOf(r, 'ObjectKey', '');
  a.provider = strOf(r, 'provider', '');
  a.bucket = strOf(r, 'bucket', '');
  a.versionId = strOf(r, 'version_id', '');
  a.etag = strOf(r, 'etag', '');
  a.snapshotId = strOf(r, 'snapshot_id', '');
  a.size = numOf(r, 'Size', 0);
  a.version = numOf(r, 'Version', 0);
  a.sha256 = strOf(r, 'Sha256', '');
  a.createdAt = timeOf(r, 'CreatedAt');
  return a;
}

/** review 对象（map 键）→ AtTaskReview；null = 形状不符。 */
function taskReviewOf(raw: Object): AtTaskReview | null {
  const r: Record<string, Object> | null = objOf(raw);
  if (r === null) {
    return null;
  }
  if (!wireTypeOk(r, 'review_id', 'str', true)) {
    return null;
  }
  const id: string = strOf(r, 'review_id', '');
  if (id.length === 0) {
    return null;
  }
  if (!wireTypeOk(r, 'verdict', 'str', false) ||
      !wireTypeOk(r, 'reviewer', 'str', false) ||
      !wireTypeOk(r, 'note', 'str', false) ||
      !wireTypeOk(r, 'created_at', 'str', false)) {
    return null;
  }
  const rev: AtTaskReview = new AtTaskReview();
  rev.reviewId = id;
  rev.verdict = strOf(r, 'verdict', '');
  rev.reviewer = strOf(r, 'reviewer', '');
  rev.note = strOf(r, 'note', '');
  rev.createdAt = strOf(r, 'created_at', '');
  return rev;
}

// ==================== 路径 ====================

/** 任务子资源路径（id 按 resourceID 规则为 [A-Za-z0-9._-]，encodeURIComponent 仅防御性转义）。 */
function taskPath(id: string): string {
  return `${AT_CTRL}/tasks/${encodeURIComponent(id)}`;
}

/** 分页 limit 归一：0 = 服务端默认（列表 50 / timeline 50）；1..200 原样；>200 收敛到契约上限 200。
 *  列表上限见上游服务契约（>200 截到 200）；timeline/checkpoints 同契约
 *  对 >200 是**回落默认 50** 而非截到 200，本层先收敛避免请求值被静默改成 50。 */
function limitOf(n: number): number {
  if (n <= 0) {
    return 0;
  }
  return n > 200 ? 200 : n;
}

/** 列表 query：只发 service 真实消费的参数（未知参数会被忽略，不发）。 */
function taskListPath(q: AtTaskListQuery): string {
  const parts: string[] = [];
  if (q.projectUid.length > 0) {
    parts.push(`project_uid=${encodeURIComponent(q.projectUid)}`);
  }
  if (q.teamId.length > 0) {
    parts.push(`team_id=${encodeURIComponent(q.teamId)}`);
  }
  if (q.status.length > 0) {
    parts.push(`status=${encodeURIComponent(q.status)}`);
  }
  if (q.assigneeId.length > 0) {
    parts.push(`assignee_id=${encodeURIComponent(q.assigneeId)}`);
  }
  if (q.parentTaskId.length > 0) {
    parts.push(`parent_task_id=${encodeURIComponent(q.parentTaskId)}`);
  }
  if (q.rootsOnly) {
    parts.push('roots_only=1');
  }
  const limit: number = limitOf(q.limit);
  if (limit > 0) {
    parts.push(`limit=${limit}`);
  }
  return parts.length > 0 ? `${AT_CTRL}/tasks?${parts.join('&')}` : `${AT_CTRL}/tasks`;
}

// ==================== 取数 ====================

/**
 * 任务列表。契约：controller taskforge_gateway_routes.go:90（TaskForgeTaskListCutover=true 时的
 * GET /api/v1/tasks）→ gateway.go:62 转发 → 上游服务契约（200 {"tasks":[...]}）。
 * query：limit（默认 50/上限 200）/ project_uid / status / assignee_id /
 * parent_task_id / team_id / roots_only（service 只消费这些；无游标分页契约）。
 * 返回：200 严格解析 → tasks；404/405 → unsupported=true（老控制器无任务面，与空列表区分）；
 * 200 形状不符 → shapeMismatch=true；401/403/409/5xx/网络错误 → 抛 AtWfError/AtRequestError 原样透出。
 */
export async function fetchTasks(conn: AtConnection, q: AtTaskListQuery): Promise<AtTasksPage> {
  const page: AtTasksPage = new AtTasksPage();
  const resp: http.HttpResponse =
    await doAtRequest(taskListPath(q), http.RequestMethod.GET, null, conn);
  if (isUnsupportedStatus(resp.responseCode)) {
    page.unsupported = true;
    return page;
  }
  if (!okOf(resp)) {
    throw failWith(resp);
  }
  const body: Record<string, Object> | null = jsonObjectOf(resp);
  if (body === null) {
    page.shapeMismatch = true;
    return page;
  }
  const raw: Object[] | null = arrVal(body['tasks']);
  if (raw === null) {
    page.shapeMismatch = true;
    return page;
  }
  for (const item of raw) {
    const t: AtTaskSummary | null = taskSummaryOf(item);
    if (t === null) {
      page.droppedTasks += 1;
      continue;
    }
    page.tasks.push(t);
  }
  if (page.tasks.length === 0 && raw.length > 0) {
    page.shapeMismatch = true;
  }
  return page;
}

/**
 * 任务详情。契约：controller taskforge_gateway_routes.go:92 → gateway.go:63 →
 * 上游服务契约（200 裸 taskView，无信封）。
 * 返回：200 → task；404 → notFound=true（详情路由两代际都已注册，404 = 服务端无此任务；
 * 旧控制器 legacy GetTaskResource 返回 200 {"version","task"} 走 shapeMismatch）；405 → unsupported；
 * 其它非 2xx/网络错误 → 原样抛。
 */
export async function fetchTask(conn: AtConnection, id: string): Promise<AtTaskDetailResult> {
  const out: AtTaskDetailResult = new AtTaskDetailResult();
  const resp: http.HttpResponse =
    await doAtRequest(taskPath(id), http.RequestMethod.GET, null, conn);
  if (resp.responseCode === 404) {
    out.notFound = true;
    return out;
  }
  if (resp.responseCode === 405) {
    out.unsupported = true;
    return out;
  }
  if (!okOf(resp)) {
    throw failWith(resp);
  }
  const body: Record<string, Object> | null = jsonObjectOf(resp);
  if (body === null) {
    out.shapeMismatch = true;
    return out;
  }
  const task: AtTaskSummary | null = taskSummaryOf(body);
  if (task === null) {
    out.shapeMismatch = true;
    return out;
  }
  out.task = task;
  return out;
}

/**
 * 任务时间线。契约：taskforge_gateway_routes.go:120 → gateway.go:96 →
 * 上游服务契约（200 {"events":[Event...]}，seq 降序 = 最新在前）。
 * limit 0 = 服务端默认 50（上限 200）。
 * 返回：200 → events；404/405 → unsupported（旧控制器无该路由）；200 形状不符 → shapeMismatch；
 * 其它非 2xx/网络错误 → 原样抛。
 */
export async function fetchTaskTimeline(conn: AtConnection, id: string,
  limit: number = 0): Promise<AtTaskTimelineResult> {
  const out: AtTaskTimelineResult = new AtTaskTimelineResult();
  const n: number = limitOf(limit);
  const q: string = n > 0 ? `?limit=${n}` : '';
  const resp: http.HttpResponse =
    await doAtRequest(`${taskPath(id)}/timeline${q}`, http.RequestMethod.GET, null, conn);
  if (isUnsupportedStatus(resp.responseCode)) {
    out.unsupported = true;
    return out;
  }
  if (!okOf(resp)) {
    throw failWith(resp);
  }
  const body: Record<string, Object> | null = jsonObjectOf(resp);
  if (body === null) {
    out.shapeMismatch = true;
    return out;
  }
  const raw: Object[] | null = arrVal(body['events']);
  if (raw === null) {
    out.shapeMismatch = true;
    return out;
  }
  for (const item of raw) {
    const e: AtTaskEvent | null = taskEventOf(item);
    if (e === null) {
      out.droppedEvents += 1;
      continue;
    }
    out.events.push(e);
  }
  if (out.events.length === 0 && raw.length > 0) {
    out.shapeMismatch = true;
  }
  return out;
}

/**
 * 任务检查点。契约：taskforge_gateway_routes.go:121 → gateway.go:97 →
 * 上游服务契约（200 {"checkpoints":[Checkpoint...]}；无 query；seq 降序）。
 * 返回语义同 timeline（404/405 → unsupported）。
 */
export async function fetchTaskCheckpoints(conn: AtConnection, id: string): Promise<AtTaskCheckpointsResult> {
  const out: AtTaskCheckpointsResult = new AtTaskCheckpointsResult();
  const resp: http.HttpResponse =
    await doAtRequest(`${taskPath(id)}/checkpoints`, http.RequestMethod.GET, null, conn);
  if (isUnsupportedStatus(resp.responseCode)) {
    out.unsupported = true;
    return out;
  }
  if (!okOf(resp)) {
    throw failWith(resp);
  }
  const body: Record<string, Object> | null = jsonObjectOf(resp);
  if (body === null) {
    out.shapeMismatch = true;
    return out;
  }
  const raw: Object[] | null = arrVal(body['checkpoints']);
  if (raw === null) {
    out.shapeMismatch = true;
    return out;
  }
  for (const item of raw) {
    const c: AtTaskCheckpoint | null = taskCheckpointOf(item);
    if (c === null) {
      out.droppedCheckpoints += 1;
      continue;
    }
    out.checkpoints.push(c);
  }
  if (out.checkpoints.length === 0 && raw.length > 0) {
    out.shapeMismatch = true;
  }
  return out;
}

/**
 * 任务产物。契约：taskforge_gateway_routes.go:122 → gateway.go:98 →
 * 上游服务契约（200 {"artifacts":[Artifact...]}；无 query；created_at 降序）。
 * 返回语义同 timeline（404/405 → unsupported）。
 */
export async function fetchTaskArtifacts(conn: AtConnection, id: string): Promise<AtTaskArtifactsResult> {
  const out: AtTaskArtifactsResult = new AtTaskArtifactsResult();
  const resp: http.HttpResponse =
    await doAtRequest(`${taskPath(id)}/artifacts`, http.RequestMethod.GET, null, conn);
  if (isUnsupportedStatus(resp.responseCode)) {
    out.unsupported = true;
    return out;
  }
  if (!okOf(resp)) {
    throw failWith(resp);
  }
  const body: Record<string, Object> | null = jsonObjectOf(resp);
  if (body === null) {
    out.shapeMismatch = true;
    return out;
  }
  const raw: Object[] | null = arrVal(body['artifacts']);
  if (raw === null) {
    out.shapeMismatch = true;
    return out;
  }
  for (const item of raw) {
    const a: AtTaskArtifact | null = taskArtifactOf(item);
    if (a === null) {
      out.droppedArtifacts += 1;
      continue;
    }
    out.artifacts.push(a);
  }
  if (out.artifacts.length === 0 && raw.length > 0) {
    out.shapeMismatch = true;
  }
  return out;
}

/**
 * 任务评审（单条）。契约：taskforge_gateway_routes.go:115 → gateway.go:94 →
 * 上游服务契约（200 {"review":null} = 尚无评审；{"review":{...}} = 最近一条）。
 * 返回：hasReview=false + review=null = 明确「尚无评审」（不是不支持，不是形状不符）；
 * 404/405 → unsupported；`review` 键缺失/非 null 非对象/条目形状不符 → shapeMismatch；
 * 其它非 2xx/网络错误 → 原样抛。
 */
export async function fetchTaskReviews(conn: AtConnection, id: string): Promise<AtTaskReviewResult> {
  const out: AtTaskReviewResult = new AtTaskReviewResult();
  const resp: http.HttpResponse =
    await doAtRequest(`${taskPath(id)}/reviews`, http.RequestMethod.GET, null, conn);
  if (isUnsupportedStatus(resp.responseCode)) {
    out.unsupported = true;
    return out;
  }
  if (!okOf(resp)) {
    throw failWith(resp);
  }
  const body: Record<string, Object> | null = jsonObjectOf(resp);
  if (body === null) {
    out.shapeMismatch = true;
    return out;
  }
  const raw: Object = body['review'];
  if (raw === undefined) {
    out.shapeMismatch = true;
    return out;
  }
  if (raw === null) {
    // 契约明确「无评审」：hasReview=false，不伪造评审对象
    return out;
  }
  const review: AtTaskReview | null = taskReviewOf(raw);
  if (review === null) {
    out.shapeMismatch = true;
    return out;
  }
  out.review = review;
  out.hasReview = true;
  return out;
}
