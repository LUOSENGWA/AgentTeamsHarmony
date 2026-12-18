/*
 * 工作流域 · 模型类与共享常量
 * 项目工作面模型（controller 平面 + /projects-workflow 聚合），字段契约 1:1 对齐 Web 前端 api.ts。
 */

// 项目列表 / 附件扫描缓存 TTL（30s 进程内；fetch 层与缓存层共用）
export const WF_CACHE_TTL: number = 30000;
// ==================== 模型 ====================

/** 附件扫描结果（items + 扫描分诊信号：客户端据此区分「真空」与「扫描失败」，同 /workflow/events 口径） */
export class ArtifactsFetchResult {
  items: ArtifactItem[] = [];
  scanFailed: boolean = false;
  failedRooms: number = 0;
  totalRooms: number = 0;
}

/** 附件扫描结果缓存（30s 进程内） */
export class ArtifactCache {
  at: number = 0;
  result: ArtifactsFetchResult = new ArtifactsFetchResult();
}

/** 卡片步骤 / Worker 条目（聊天工作流卡与项目页共用；字段可缺省 = 降级轨形状不全） */
export interface WorkflowCardItem {
  id?: string;
  name?: string;
  title?: string;
  status?: string;
}

/** DAG 节点（controller workflow nodes；dependsOn 由 edges 反查装配） */
export class WfNode {
  id: string = '';
  name: string = '';
  status: string = '';
  subagent: string = '';
  task: string = '';
  // 服务端可下发的节点指派（Web WorkflowNode 有索引签名，运行时合法）
  assignee: string = '';
  dependsOn: string[] = [];
}

/** 人工干预中断（paused 项目带 action_request resume + config.allow_accept → 恢复按钮） */
export class WfInterrupt {
  id: string = '';
  value: string = '';
  description: string = '';
  // action_request.action
  action: string = '';
  // config.*
  allowAccept: boolean = false;
}

/** 任务状态转换审计单条（task meta history） */
export class TaskTransition {
  ts: string = '';
  from: string = '';
  to: string = '';
  action: string = '';
  actor: string = '';
  note: string = '';
  seq: number = 0;
}

/** 任务级明细（?includeTasks=true 的 tasks_detail 条目） */
export class TaskDetail {
  taskId: string = '';
  projectId: string = '';
  // 任务房间号（「一个主 Task 对应一个任务房间」）：
  //   契约字段 = tasks_detail 条目的 room_id（agentteams-controller/internal/server/
  //   project_handler.go:603-621 taskDetail.RoomID，取值 :1701-1704 / :1868+ 读 task meta
  //   的 room_id；同一 room_id 也出现在 legacy teamTask task_tracing.go:25 与
  //   task meta 文档 internal_notify.go:131）。
  //   omitempty：缺省 = 该代际/该记录不提供房间号 → ''（不伪造，不拿 source_room_id 顶替；
  //   source_room_id 是接单来源会话，与任务房间是两个房间）。UI「点任务 → 进任务群」用。
  roomId: string = '';
  status: string = '';
  // 存在性标志：上游 1.2.8+ 新代际 task 对象只携带状态协议（status / assignee /
  // description / cancel_reason / title），spec / 产物 / 历史等字段缺省；缺省 ≠ 空
  // （插件 `_task_v1_to_detail` 缺省不造假）。
  // 仅在源记录里「键存在」时置 true——键存在但值为空串/空数组 = 该代际已提供但为空，
  // 渲染仍走旧空态（无节点）；键缺省 = 该代际不提供，渲染「该代际不提供」。
  hasSpecPath: boolean = false;
  hasDeliverables: boolean = false;
  hasResultPath: boolean = false;
  hasHistory: boolean = false;
  specPath: string = '';
  assignedTo: string = '';
  summary: string = '';
  resultStatus: string = '';
  deliverables: string[] = [];
  resultPath: string = '';
  cancelReason: string = '';
  history: TaskTransition[] = [];
}

// ==================== 任务执行 / 恢复记录（#1651 恢复围栏） ====================
// 契约源（AgentTeams @ v1.2.9+）：
//   GET /api/v1/tasks/{id}/meta  → internal/server/http.go:821 注册
//   → internal/server/task_meta_commit.go:313 GetTaskMeta（task meta.json 原文直出；
//     meta cutover 开时直出 service row 原文，X-Workflow-Source 区分来源）
//   execution 块 = internal/server/task_recovery.go:34 taskExecution（worker 的
//   claim/checkpoint/release 写入版本化 task meta；#1651 恢复围栏）。
// 消费者口径 = 插件 beta3 frontend/src/api/domains/meta.ts:200-365 parseTaskExecution
// （形状不符 → null 整块不显，不半渲染）；本仓解析实现见 wfParse.taskExecutionOf。

/** 检查点产物（task_recovery.go:49 taskArtifact：key/sha256/size 三字段全必有） */
export class TaskExecutionArtifact {
  key: string = '';
  sha256: string = '';
  size: number = 0;
}

/** 未决操作（task_recovery.go:55 taskOperation；state = started | unknown | verified） */
export class TaskExecutionOperation {
  id: string = '';
  state: string = '';
  evidence: string = '';
}

/** 检查点（task_recovery.go:67 taskCheckpoint；Go nil 切片 marshal 为 null → 归一 []） */
export class TaskExecutionCheckpoint {
  version: number = 0;
  completedSteps: string[] = [];
  remainingSteps: string[] = [];
  // omitempty 指针：缺省 = 无未决操作
  operation: TaskExecutionOperation | null = null;
  artifacts: TaskExecutionArtifact[] = [];
  // omitempty 指针：缺省 = 本次执行尚未保存结果产物
  result: TaskExecutionArtifact | null = null;
  // pending | delivered（omitempty：缺省 = 未进入投递阶段）
  delivery: string = '';
  savedAt: string = '';
}

/** 执行记录（task_recovery.go:34 taskExecution；task meta 顶层 execution 块） */
export class TaskExecutionMeta {
  generation: number = 0;
  instanceId: string = '';
  processId: string = '';
  // Harness 运行时名（如 qwenpaw / codex…；契约不做枚举约束，原样展示）
  runtime: string = '';
  // active | needs_verification | released | cancelled（契约枚举，原样展示）
  state: string = '';
  // omitempty 指针：缺省 = 无检查点
  checkpoint: TaskExecutionCheckpoint | null = null;
  // omitempty：运行时交接恢复发起的执行才携带（handoff request id）
  handoffId: string = '';
}

/** loop 计划任务条目 */
export class LoopTask {
  taskId: string = '';
  title: string = '';
  assignedTo: string = '';
  dependsOn: string[] = [];
  status: string = '';
}

/** loop 计划（plan_type=loop 项目的迭代进度 / 停止条件 / 任务图） */
export class LoopInfo {
  goal: string = '';
  stopCondition: string = '';
  currentIteration: number = 0;
  maxIterations: number = 0;
  status: string = '';
  tasks: LoopTask[] = [];
}

/** 转换引擎事件流单事件（Controller projectEvent） */
export class ProjectTransitionEvent {
  ts: string = '';
  taskId: string = '';
  from: string = '';
  to: string = '';
  actor: string = '';
  action: string = '';
  note: string = '';
  seq: number = 0;
}

/** 装配后的项目工作流事件（UI 单一数据源） */
export class WorkflowEvent {
  runId: string = '';
  title: string = '';
  status: string = '';
  summary: string = '';
  coordinator: string = '';
  planType: string = '';
  nodes: WfNode[] = [];
  taskDetails: TaskDetail[] = [];
  interrupts: WfInterrupt[] = [];
  pauseReason: string = '';
  loop: LoopInfo | null = null;
  roomId: string = '';
  roomName: string = '';
  teamId: string = '';
  ts: number = 0;
  // 降级轨步骤 / Worker（正源以 taskDetails 为准）
  steps: WorkflowCardItem[] = [];
  subagents: WorkflowCardItem[] = [];
}

/** 加载结果（apiOk=false 时 failReason 给降级横幅分类） */
export class WfLoadResult {
  events: WorkflowEvent[] = [];
  apiOk: boolean = true;
  // '' | 'auth' | 'not_deployed' | 'error'
  failReason: string = '';
  failDetail: string = '';
  // 数据轨道：'' = 聚合端点正源，'legacy' = 逐项目直连降级轨
  source: string = '';
  // 二级缓存：取数失败回退的最近成功快照 = true（数据层标记，UI 不消费）
  stale: boolean = false;
}

/** 房间附件条目（产物页 fallback 数据源：跨房间 m.file/m.image 聚合） */
export class ArtifactItem {
  eventId: string = '';
  roomId: string = '';
  roomName: string = '';
  sender: string = '';
  ts: number = 0;
  msgtype: string = '';
  url: string = '';
  filename: string = '';
  body: string = '';
  mimetype: string = '';
  // 0 = 未知
  size: number = 0;
}

// DAG 绘制模型（布局纯函数产出，Canvas 直接消费）
export class DagNode {
  id: string = '';
  title: string = '';
  subagent: string = '';
  status: string = '';
  x: number = 0;
  y: number = 0;
  w: number = 0;
  h: number = 0;
  ready: boolean = false;
  terminal: boolean = false;
  // 存在值得折叠的下游（子树内尚有未折叠隐藏节点）→ 画布右上角画 −/+ 切换钮
  hasDownstream: boolean = false;
  // 下游子树当前已折叠（画布画「+」；点按/点徽标展开）
  collapsed: boolean = false;
}

export class DagEdge {
  x1: number = 0;
  y1: number = 0;
  x2: number = 0;
  y2: number = 0;
  c1x: number = 0;
  c1y: number = 0;
  c2x: number = 0;
  c2y: number = 0;
  // 虚线边（折叠节点 → 下游占位徽标）
  dashed: boolean = false;
}

// 折叠后的下游占位徽标（画布画 pill +「N 个下游任务」；e = 连回根节点的虚线边）
export class DagBadge {
  rootId: string = '';
  count: number = 0;
  x: number = 0;
  y: number = 0;
  w: number = 0;
  h: number = 0;
  e: DagEdge = new DagEdge();
}

export class DagLayout {
  nodes: DagNode[] = [];
  edges: DagEdge[] = [];
  width: number = 0;
  height: number = 0;
  externalDeps: string[] = [];
  badges: DagBadge[] = [];
}

// DAG 构建选项（可见集计算：折叠子树 / 只看未完成）
export class DagBuildOpts {
  // 已折叠节点 id 列表：其下游子树折叠，画布在节点右侧画占位徽标
  collapsed: string[] = [];
  // 隐藏 completed/cancelled 节点，边穿透连到最近可见祖先
  onlyIncomplete: boolean = false;
}

/** replan 载荷单任务（既有 taskId 缺省字段由服务端沿用） */
export interface ReplanTask {
  taskId: string;
  title?: string;
  assignedTo?: string;
  dependsOn?: string[];
  status?: string;
}

export class ReplanParse {
  ok: boolean = false;
  tasks: ReplanTask[] = [];
  // 首个不合法项下标（-1 = 未定位到）
  errIndex: number = -1;
  // 错误种类（Web 三类报错同口径）：'' = 成功 / 'parse' = JSON 解析失败 /
  // 'notArray' = 非数组 / 'missingTaskId' = 某项缺非空 string taskId
  errKind: string = '';
}

export class WfEventPage {
  events: ProjectTransitionEvent[] = [];
  nextCursor: string = '';
  cursorExpired: boolean = false;
  // 二级缓存：取数失败回退的同锚旧页 = true（数据层标记，UI 不消费）
  stale: boolean = false;
}

/** 非 2xx 结构化错误（状态码 + 上游 detail，降级横幅分类用） */
export class AtWfError extends Error {
  status: number = 0;
  detail: string = '';

  constructor(status: number, detail: string) {
    super(detail.length > 0 ? detail : `HTTP ${status}`);
    this.name = 'AtWfError';
    this.status = status;
    this.detail = detail;
  }
}

// ==================== 信号事件（#1405 契约：SIG-* 事件流，只写不读端点） ====================

/** 信号事件来源引用（source_event；转换事件引用时的原事件出处） */
export class ProjectSignalSourceEvent {
  origin: string = '';
  requestId: string = '';
}

/** 信号事件单事件（#1405 契约 11 字段；iterationIndex -1 = 契约 null） */
export class ProjectSignalEvent {
  eventId: string = '';
  taskId: string = '';
  loopId: string = '';
  eventType: string = '';
  isSignal: boolean = false;
  ref: string = '';
  fingerprint: string = '';
  iterationIndex: number = -1;
  payload: Record<string, Object> = {};
  occurredAt: string = '';
  sourceEvent: ProjectSignalSourceEvent | null = null;
}

/** 信号事件列表页（端点未部署 → fetch 返回 null；插件同口径不做缓存层） */
export class WfSignalPage {
  events: ProjectSignalEvent[] = [];
  nextCursor: string = '';
  cursorExpired: boolean = false;
}
