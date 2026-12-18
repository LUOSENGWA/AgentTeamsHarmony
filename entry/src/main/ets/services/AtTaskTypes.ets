/*
 * 任务面（/api/v1/tasks 组）· 线协议模型 + 严格解析结果（数据层；页面/组件落位待定）
 *
 * 契约以 AgentTeams 上游源码为准（@ 7975ce891）：
 *
 * 路由（controller 对外面）：
 *   GET /api/v1/tasks                    taskforge_gateway_routes.go:90（仅 TaskForgeTaskListCutover=true）
 *                                        http.go:530（legacy ListTasks，仅切流关闭时注册）
 *   GET /api/v1/tasks/{id}               taskforge_gateway_routes.go:92
 *   GET /api/v1/tasks/{id}/timeline      taskforge_gateway_routes.go:120
 *   GET /api/v1/tasks/{id}/checkpoints   taskforge_gateway_routes.go:121
 *   GET /api/v1/tasks/{id}/artifacts     taskforge_gateway_routes.go:122
 *   GET /api/v1/tasks/{id}/reviews       taskforge_gateway_routes.go:115
 *   转发实现 internal/taskforge/gateway.go:62-98（外部路径 → service /internal/v1/...）；
 *   gateway.go:481-551 proxyWithQuery 原样透传 service 状态码与响应体（只重写错误体缺失场景）。
 *
 * service handler（上游 AgentTeams 服务，路由注册）：
 *   list        —— 200 {"tasks":[taskView...]}
 *               query: limit / project_uid / status / assignee_id / parent_task_id / team_id / roots_only
 *   get         —— 200 taskView（裸对象，无信封）
 *   timeline    —— 200 {"events":[Event...]}，query: limit
 *   checkpoints —— 200 {"checkpoints":[Checkpoint...]}（无 query）
 *   artifacts   —— 200 {"artifacts":[Artifact...]}（无 query）
 *   reviews     getReview —— 200 {"review":null} 或
 *               {"review":{"review_id","verdict","reviewer","note","created_at"}}
 *
 * 线字段（驼峰/下划线以 Go tag 为准，禁止凭记忆）：
 *   taskView  （无 omitempty = 必有键，注释里标 *；其余 omitempty = 可缺省）：
 *     id* project_uid* parent_task_id executing_team_id task_kind* team_id main_task_id
 *     scope_type* scope_id review_status* review_round* max_review_rounds* reviewers
 *     title* description status* result_status priority* assignee_type assignee_id
 *     creator_type creator_id blocked_reason submission_id cancel_reason replacement_task_id
 *     cancelled_at decision_status* lease_holder_type lease_holder_id lease_until
 *     attempt* version* created_at* updated_at* retry_of_task_id source_event_id
 *     final_recipient_type final_recipient_id dispatch_agent_id
 *     - reviewers = json.RawMessage（契约任意 JSON；实际写入形状 = [{"type","id"}]
 *       ReviewTarget，review_gate.go:42-45）；metadata_json 同理为 RawMessage，本层不解析。
 *     - cancelled_at / lease_until 为 time.Time：Go 零值在 wire 上仍会序列化
 *       （"0001-01-01T00:00:00Z"；omitempty 对 struct 无效），本层归一为空串（无值不伪造）。
 *   Event      （无 json tag → 键 = Go 字段名）：
 *     EventID Seq Kind FromStatus ToStatus ActorType ActorID Action CreatedAt
 *   Checkpoint （无 json tag）：CheckpointID Seq Kind Name StateHash Pinned CreatedAt
 *   Artifact   （混合）：
 *     ArtifactID Name ObjectKey（无 tag）/ provider bucket version_id etag snapshot_id（小写 tag+omitempty）
 *     Size Version Sha256 CreatedAt（无 tag）
 *   Review     （map 键）：review_id verdict reviewer note created_at
 *
 * 错误与降级（writeTaskError；gateway.go:606-610 网关自身错误）：
 *   404 not_found / 403 forbidden / 401 unauthenticated / 409 各类冲突 / 503 taskforge_unavailable；
 *   service 错误体 = application/problem+json {"status","code","title","detail"}（上游服务契约）；
 *   controller 通用错误体 = {"message":...}（internal/httputil）；gateway 自身错误 =
 *   {"error":{"code","message"}}。
 *
 * 解析口径（严格；写在 AtTasks.ets 的取数函数里逐条落地）：
 *   - 200 信封不符（非 JSON / 非对象 / 列表键缺失或非数组）→ shapeMismatch=true，不抛错、不伪装空列表；
 *   - 条目级：必需键 = id（非空串）/ title / status（taskView 无 omitempty 且消费方不可缺）；
 *     缺失或类型不符 → 该条计入 dropped*（不造占位条目，不猜值）；
 *     其它键：缺省 → 契约空值（''/0/false/[]，不臆造）；键存在但类型不符 → 同样计入形状不符（整条丢）；
 *   - 全部原样条目都解析失败且原数组非空 → shapeMismatch=true（典型：旧代际 teamTask 条目只有 task_id）；
 *   - 404/405 → unsupported=true（老控制器无任务面；与「空列表」「无数据」区分），不抛；
 *   - 401/403/409/5xx/网络层错误 → 原样抛 AtWfError（带 status）或 AtRequestError，不吞不伪造。
 */

/** 评审目标（taskView.reviewers 元素；review_gate.go:42-45 ReviewTarget） */
export class AtReviewTarget {
  type: string = '';
  id: string = '';
}

/** 任务（GET /tasks 列表条目与 GET /tasks/{id} 详情共用 taskView） */
export class AtTaskSummary {
  id: string = '';
  projectUid: string = '';
  // 任务房间号（「一个主 Task 对应一个任务房间」）。
  // 键名两拼写都接受：roomID（controller 面 camelCase 口径）优先，room_id（任务面实际
  // snake 口径）回退；两者都缺省 = ''（该代际不提供房间号，不伪造；不拿 source_room_id
  // 顶替——那是接单来源会话，与任务房间是两个房间）。
  // 当前 service taskView 不下发房间号 → 本字段在 /tasks 列表/详情
  // 路径上通常为 ''；任务房间号的真实来源是 tasks_detail.room_id（controller
  // project_handler.go:603-621/1703，已由 wfTypes.TaskDetail.roomId 承载）、legacy
  // teamTask.room_id（task_tracing.go:25）与 task meta room_id（internal_notify.go:131）。
  roomId: string = '';
  parentTaskId: string = '';
  executingTeamId: string = '';
  // task_kind ∈ main|execution|scope（taskColumns 默认 'main'）
  taskKind: string = '';
  teamId: string = '';
  mainTaskId: string = '';
  scopeType: string = '';
  scopeId: string = '';
  reviewStatus: string = '';
  reviewRound: number = 0;
  maxReviewRounds: number = 0;
  reviewers: AtReviewTarget[] = [];
  title: string = '';
  description: string = '';
  // 9 态状态机（state.go:13-25）：planned/prepared/assigned/in_progress/submitted/
  // completed/revision/blocked/cancelled——原样字符串，不在本层翻译
  status: string = '';
  resultStatus: string = '';
  priority: number = 0;
  assigneeType: string = '';
  assigneeId: string = '';
  creatorType: string = '';
  creatorId: string = '';
  blockedReason: string = '';
  submissionId: string = '';
  cancelReason: string = '';
  replacementTaskId: string = '';
  cancelledAt: string = '';
  decisionStatus: string = '';
  leaseHolderType: string = '';
  leaseHolderId: string = '';
  leaseUntil: string = '';
  attempt: number = 0;
  version: number = 0;
  createdAt: string = '';
  updatedAt: string = '';
  retryOfTaskId: string = '';
  sourceEventId: string = '';
  finalRecipientType: string = '';
  finalRecipientId: string = '';
  dispatchAgentId: string = '';
}

/** 时间线事件（键 = Go 字段名，无 json tag） */
export class AtTaskEvent {
  eventId: string = '';
  seq: number = 0;
  kind: string = '';
  fromStatus: string = '';
  toStatus: string = '';
  actorType: string = '';
  actorId: string = '';
  action: string = '';
  createdAt: string = '';
}

/** 检查点（键 = Go 字段名，无 json tag） */
export class AtTaskCheckpoint {
  checkpointId: string = '';
  seq: number = 0;
  kind: string = '';
  name: string = '';
  stateHash: string = '';
  pinned: boolean = false;
  createdAt: string = '';
}

/** 产物（ArtifactID/Name/ObjectKey/Size/Version/Sha256/CreatedAt 无 tag） */
export class AtTaskArtifact {
  artifactId: string = '';
  name: string = '';
  objectKey: string = '';
  provider: string = '';
  bucket: string = '';
  versionId: string = '';
  etag: string = '';
  snapshotId: string = '';
  size: number = 0;
  version: number = 0;
  sha256: string = '';
  createdAt: string = '';
}

/** 评审（GET /tasks/{id}/reviews 的 review 对象） */
export class AtTaskReview {
  reviewId: string = '';
  verdict: string = '';
  reviewer: string = '';
  note: string = '';
  createdAt: string = '';
}

// ==================== 取数入参 / 结果信封 ====================

/** 列表过滤参数（真实消费的 query；网关 queryWhitelist 允许但 service 忽略的
 *  before/after/include 等不暴露——不新增无用 API）。
 *  分页：只有 limit（service 端默认 50、上限 200；无游标/offset 契约），
 *  0 = 用服务端默认。project_uid / team_id 是 ACL 寻址键（非 admin 无 project_uid 时必须给 team_id，
 *  否则 service 直接 403）。 */
export class AtTaskListQuery {
  projectUid: string = '';
  teamId: string = '';
  // 9 态枚举原样透传（state.go:13-25）；空 = 不过滤
  status: string = '';
  assigneeId: string = '';
  parentTaskId: string = '';
  rootsOnly: boolean = false;
  limit: number = 0;
}

/** 列表结果：tasks 为严格解析后的条目；unsupported/shapeMismatch 见文件头口径。 */
export class AtTasksPage {
  tasks: AtTaskSummary[] = [];
  // 404/405：老控制器无任务面（http.go:530 legacy 面之外没有 service 任务列表）——与空列表互斥
  unsupported: boolean = false;
  // 200 但信封/条目形状不符（典型：旧代际 {tasks:[teamTask...],total,complete}）
  shapeMismatch: boolean = false;
  droppedTasks: number = 0;
}

/** 详情结果（GET /tasks/{id} 裸 taskView）。 */
export class AtTaskDetailResult {
  task: AtTaskSummary | null = null;
  // 404：service 无此任务（详情路由两代际都已注册：gateway.go:63 / http.go:807 legacy 200 走 shapeMismatch）
  notFound: boolean = false;
  // 405：方法/路由错配（极旧部署的兜底归类）
  unsupported: boolean = false;
  shapeMismatch: boolean = false;
}

/** 时间线结果（{"events":[...]}；seq 降序 = 最新在前）。 */
export class AtTaskTimelineResult {
  events: AtTaskEvent[] = [];
  // 404/405：路由不可用（旧控制器）或任务不存在（新控制器 service authorizeTask → 404，
  // 两者状态码同形不可区分，UI 文案不得断言「旧控制器」
  unsupported: boolean = false;
  shapeMismatch: boolean = false;
  droppedEvents: number = 0;
}

/** 检查点结果（{"checkpoints":[...]}；seq 降序）。 */
export class AtTaskCheckpointsResult {
  checkpoints: AtTaskCheckpoint[] = [];
  // 404/405 语义同 AtTaskTimelineResult.unsupported（旧控制器无路由 / 任务不存在）
  unsupported: boolean = false;
  shapeMismatch: boolean = false;
  droppedCheckpoints: number = 0;
}

/** 产物结果（{"artifacts":[...]}；created_at 降序）。 */
export class AtTaskArtifactsResult {
  artifacts: AtTaskArtifact[] = [];
  // 404/405 语义同 AtTaskTimelineResult.unsupported（旧控制器无路由 / 任务不存在）
  unsupported: boolean = false;
  shapeMismatch: boolean = false;
  droppedArtifacts: number = 0;
}

/** 评审结果（单条 review；{"review":null} = 明确「尚无评审」，与 unsupported 区分）。 */
export class AtTaskReviewResult {
  review: AtTaskReview | null = null;
  hasReview: boolean = false;
  // 404/405 语义同 AtTaskTimelineResult.unsupported（旧控制器无路由 / 任务不存在）
  unsupported: boolean = false;
  shapeMismatch: boolean = false;
}
