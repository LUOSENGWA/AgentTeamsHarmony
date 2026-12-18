/*
 * 工作流域 · 事件装配与解析
 * projectSummary + workflow meta → WorkflowEvent 装配（Web mapProjectWorkflow 同字段），
 * tasks_detail / steps / subagents / interrupts / loop / task meta execution 块解析、房间名富化。
 */
import { objOf, strOf, numOf, boolOf, arrOf } from '../JsonUtil';
import { getRooms } from '../AtLive';
import { TeamRoom } from '../AtData';
import {
  WorkflowCardItem,
  WfNode,
  TaskDetail,
  TaskTransition,
  WfInterrupt,
  LoopInfo,
  LoopTask,
  WorkflowEvent,
  TaskExecutionArtifact,
  TaskExecutionOperation,
  TaskExecutionCheckpoint,
  TaskExecutionMeta
} from './wfTypes';
import { isoToMs, projectActivityTs } from './wfBoard';
import { projectKeyOf, ownerTeamIdOf } from './wfKeys';
/** 房间名富化（live 房间缓存零额外请求） */
export function enrichWorkflowRoomNames(events: WorkflowEvent[]): void {
  const rooms: TeamRoom[] = getRooms();
  for (const ev of events) {
    if (ev.roomName.length > 0) {
      continue;
    }
    for (const r of rooms) {
      if (r.roomId === ev.roomId) {
        ev.roomName = r.name;
        break;
      }
    }
  }
}

// ==================== 装配 ====================

function cardItemArr(o: Record<string, Object>, key: string): WorkflowCardItem[] {
  const out: WorkflowCardItem[] = [];
  const list: Object[] = arrOf(o, key);
  for (const item of list) {
    const r: Record<string, Object> | null = objOf(item);
    if (r === null) {
      continue;
    }
    const it: WorkflowCardItem = {};
    const id: string = strOf(r, 'id', '');
    if (id.length > 0) {
      it.id = id;
    }
    const name: string = strOf(r, 'name', '');
    if (name.length > 0) {
      it.name = name;
    }
    const title: string = strOf(r, 'title', '');
    if (title.length > 0) {
      it.title = title;
    }
    const status: string = strOf(r, 'status', '');
    if (status.length > 0) {
      it.status = status;
    }
    out.push(it);
  }
  return out;
}

function nodeOf(r: Record<string, Object>): WfNode {
  const n: WfNode = new WfNode();
  n.id = strOf(r, 'id', '');
  n.name = strOf(r, 'name', '');
  n.status = strOf(r, 'status', '');
  n.subagent = strOf(r, 'subagent', '');
  n.task = strOf(r, 'task', '');
  n.assignee = strOf(r, 'assignee', '');
  return n;
}

/** 字段存在性判定（键存在 ≠ 值非空）：JSON 缺省字段解析后为 undefined。
 *  不并入 strOf/arrOf 的 fallback——那会把「键缺省」与「值为空」抹成同一结果。 */
function hasKeyOf(r: Record<string, Object>, key: string): boolean {
  return r[key] !== undefined;
}

function taskDetailOf(r: Record<string, Object>): TaskDetail {
  const d: TaskDetail = new TaskDetail();
  d.taskId = strOf(r, 'task_id', '');
  // 项目键统一 project_uid || project_id
  d.projectId = projectKeyOf(r);
  // 任务房间号：契约字段 = tasks_detail.room_id（project_handler.go:603-621/1703；
  // 无 room_id 时回退 roomID 的驼峰拼写，仅作跨面防御——任务面实际 tag 为 room_id）。
  // 两键都缺省 → ''（该记录不提供房间号，不伪造；source_room_id 是来源会话，不顶替）。
  const roomId: string = strOf(r, 'room_id', '');
  d.roomId = roomId.length > 0 ? roomId : strOf(r, 'roomID', '');
  d.status = strOf(r, 'status', '');
  // 存在性标志：键缺省（JSON 解析后 undefined）= 该代际不提供；键存在但值空 = 已提供但为空
  // （渲染侧据此区分「不提供」与「无」）
  d.hasSpecPath = hasKeyOf(r, 'spec_path');
  d.specPath = strOf(r, 'spec_path', '');
  d.assignedTo = strOf(r, 'assigned_to', '');
  d.summary = strOf(r, 'summary', '');
  d.resultStatus = strOf(r, 'result_status', '');
  d.hasResultPath = hasKeyOf(r, 'result_path');
  d.resultPath = strOf(r, 'result_path', '');
  d.cancelReason = strOf(r, 'cancel_reason', '');
  d.hasDeliverables = hasKeyOf(r, 'deliverables');
  const dels: Object[] = arrOf(r, 'deliverables');
  for (const item of dels) {
    if (typeof item === 'string') {
      d.deliverables.push(item as string);
    }
  }
  d.hasHistory = hasKeyOf(r, 'history');
  const hist: Object[] = arrOf(r, 'history');
  for (const item of hist) {
    const hr: Record<string, Object> | null = objOf(item);
    if (hr === null) {
      continue;
    }
    const tr: TaskTransition = new TaskTransition();
    tr.ts = strOf(hr, 'ts', '');
    tr.from = strOf(hr, 'from', '');
    tr.to = strOf(hr, 'to', '');
    tr.action = strOf(hr, 'action', '');
    tr.actor = strOf(hr, 'actor', '');
    tr.note = strOf(hr, 'note', '');
    tr.seq = numOf(hr, 'seq', 0);
    d.history.push(tr);
  }
  return d;
}

/** tasks_detail 数组 → TaskDetail 列表（产物页项目交付物取数用） */
export function parseTaskDetails(list: Object[]): TaskDetail[] {
  const out: TaskDetail[] = [];
  for (const item of list) {
    const r: Record<string, Object> | null = objOf(item);
    if (r === null) {
      continue;
    }
    const d: TaskDetail = taskDetailOf(r);
    if (d.taskId.length > 0) {
      out.push(d);
    }
  }
  return out;
}

// ==================== 任务执行 / 恢复记录解析（#1651 恢复围栏） ====================
// 契约：GET /tasks/{id}/meta 原文顶层 execution 块（v1.2.8
// internal/server/task_recovery.go:34 taskExecution / :67 taskCheckpoint）。
// 严格形状守卫 = 插件 beta3 frontend/src/api/domains/meta.ts:324-365 同口径：
// 形状不符 → null（整块不显，不半渲染、不臆造字段）。

/** 严格 string[]：null（Go nil 切片 marshal）→ []；非数组 / 含非 string → null（形状不符） */
function execStrArrOf(v: Object): string[] | null {
  if (v === null) {
    return [];
  }
  if (!Array.isArray(v)) {
    return null;
  }
  const out: string[] = [];
  for (const item of v as Object[]) {
    if (typeof item !== 'string') {
      return null;
    }
    out.push(item as string);
  }
  return out;
}

/** taskArtifact 严格形状（key/sha256/size 三字段全必有）；不符 → null */
function execArtifactOf(v: Object): TaskExecutionArtifact | null {
  const r: Record<string, Object> | null = objOf(v);
  if (r === null) {
    return null;
  }
  const key: Object = r['key'];
  const sha: Object = r['sha256'];
  const size: Object = r['size'];
  if (typeof key !== 'string' || typeof sha !== 'string' || typeof size !== 'number') {
    return null;
  }
  const a: TaskExecutionArtifact = new TaskExecutionArtifact();
  a.key = key as string;
  a.sha256 = sha as string;
  a.size = size as number;
  return a;
}

/** taskOperation 形状（state 必有；id / evidence omitempty） */
function execOperationOf(v: Object): TaskExecutionOperation | null {
  const r: Record<string, Object> | null = objOf(v);
  if (r === null) {
    return null;
  }
  const state: Object = r['state'];
  if (typeof state !== 'string') {
    return null;
  }
  const op: TaskExecutionOperation = new TaskExecutionOperation();
  op.state = state as string;
  op.id = strOf(r, 'id', '');
  op.evidence = strOf(r, 'evidence', '');
  return op;
}

/** taskCheckpoint 严格形状：version 必有；Go 无 omitempty 的切片字段缺省视为形状不符 */
function execCheckpointOf(v: Object): TaskExecutionCheckpoint | null {
  const r: Record<string, Object> | null = objOf(v);
  if (r === null) {
    return null;
  }
  const version: Object = r['version'];
  if (typeof version !== 'number') {
    return null;
  }
  if (r['completed_steps'] === undefined || r['remaining_steps'] === undefined) {
    return null;
  }
  const cs: string[] | null = execStrArrOf(r['completed_steps']);
  const rs: string[] | null = execStrArrOf(r['remaining_steps']);
  if (cs === null || rs === null) {
    return null;
  }
  const cp: TaskExecutionCheckpoint = new TaskExecutionCheckpoint();
  cp.version = version as number;
  cp.completedSteps = cs;
  cp.remainingSteps = rs;
  // operation / result 为 omitempty 指针：缺省 = 无；出现即必须合法（null = 形状不符）
  if (r['operation'] !== undefined) {
    const op: TaskExecutionOperation | null = execOperationOf(r['operation']);
    if (op === null) {
      return null;
    }
    cp.operation = op;
  }
  // artifacts 无 omitempty（恒下发 null / []）：缺省容错为空，出现非数组 = 形状不符
  const arts: Object = r['artifacts'];
  if (arts !== undefined) {
    if (arts === null) {
      cp.artifacts = [];
    } else if (Array.isArray(arts)) {
      for (const item of arts as Object[]) {
        const a: TaskExecutionArtifact | null = execArtifactOf(item);
        if (a === null) {
          return null;
        }
        cp.artifacts.push(a);
      }
    } else {
      return null;
    }
  }
  if (r['result'] !== undefined) {
    const result: TaskExecutionArtifact | null = execArtifactOf(r['result']);
    if (result === null) {
      return null;
    }
    cp.result = result;
  }
  if (r['delivery'] !== undefined) {
    const delivery: Object = r['delivery'];
    if (typeof delivery !== 'string') {
      return null;
    }
    cp.delivery = delivery as string;
  }
  if (r['saved_at'] !== undefined) {
    const saved: Object = r['saved_at'];
    if (typeof saved !== 'string') {
      return null;
    }
    cp.savedAt = saved as string;
  }
  return cp;
}

/**
 * task meta 原文（GET /api/v1/tasks/{id}/meta 的 JSON 对象）→ execution 块。
 * 无 execution 块（主任务 / 尚未被 worker 认领 / 旧数据）或形状不符 → null；
 * null 的语义 = 无恢复信息，调用方整段不显（不得写成「已恢复」）。
 * 字段名/类型以 handler 直出的 task meta 为准（task_recovery.go:34-79）。
 */
export function taskExecutionOf(meta: Record<string, Object>): TaskExecutionMeta | null {
  const r: Record<string, Object> | null = objOf(meta['execution']);
  if (r === null) {
    return null;
  }
  const generation: Object = r['generation'];
  const instanceId: Object = r['instance_id'];
  const processId: Object = r['process_id'];
  const runtime: Object = r['runtime'];
  const state: Object = r['state'];
  if (typeof generation !== 'number' || typeof instanceId !== 'string' ||
    typeof processId !== 'string' || typeof runtime !== 'string' || typeof state !== 'string') {
    return null;
  }
  const ex: TaskExecutionMeta = new TaskExecutionMeta();
  ex.generation = generation as number;
  ex.instanceId = instanceId as string;
  ex.processId = processId as string;
  ex.runtime = runtime as string;
  ex.state = state as string;
  // handoff_id omitempty：缺省 = 无；出现 null / 非 string = 形状不符
  if (r['handoff_id'] !== undefined) {
    const handoff: Object = r['handoff_id'];
    if (typeof handoff !== 'string') {
      return null;
    }
    ex.handoffId = handoff as string;
  }
  // checkpoint omitempty 指针：缺省 = 无；出现即必须合法
  if (r['checkpoint'] !== undefined) {
    const cp: TaskExecutionCheckpoint | null = execCheckpointOf(r['checkpoint']);
    if (cp === null) {
      return null;
    }
    ex.checkpoint = cp;
  }
  return ex;
}

function interruptOf(r: Record<string, Object>): WfInterrupt {
  const it: WfInterrupt = new WfInterrupt();
  it.id = strOf(r, 'id', '');
  it.value = strOf(r, 'value', '');
  it.description = strOf(r, 'description', '');
  const req: Record<string, Object> | null = objOf(r['action_request']);
  if (req !== null) {
    it.action = strOf(req, 'action', '');
  }
  const cfg: Record<string, Object> | null = objOf(r['config']);
  if (cfg !== null) {
    it.allowAccept = boolOf(cfg, 'allow_accept', false);
  }
  return it;
}

function loopOf(r: Record<string, Object>): LoopInfo | null {
  const lr: Record<string, Object> | null = objOf(r['loop']);
  if (lr === null) {
    return null;
  }
  const info: LoopInfo = new LoopInfo();
  info.goal = strOf(lr, 'goal', '');
  info.stopCondition = strOf(lr, 'stop_condition', '');
  info.currentIteration = numOf(lr, 'current_iteration', 0);
  info.maxIterations = numOf(lr, 'max_iterations', 0);
  info.status = strOf(lr, 'status', '');
  const tasks: Object[] = arrOf(lr, 'tasks');
  for (const item of tasks) {
    const tr: Record<string, Object> | null = objOf(item);
    if (tr === null) {
      continue;
    }
    const lt: LoopTask = new LoopTask();
    lt.taskId = strOf(tr, 'task_id', '');
    lt.title = strOf(tr, 'title', '');
    lt.assignedTo = strOf(tr, 'assigned_to', '');
    lt.status = strOf(tr, 'status', '');
    info.tasks.push(lt);
  }
  return info;
}

/** proj（projectSummary）+ wf（workflow meta）→ 装配事件（Web mapProjectWorkflow 同字段） */
export function buildWorkflowEvent(proj: Record<string, Object>,
  wf: Record<string, Object>): WorkflowEvent | null {
  // runId = 项目主键，新旧两轨归一；
  // 两键都缺 → ''，下方照旧返回 null（空态/错误路径不变，不伪造）
  const runId: string = projectKeyOf(proj);
  if (runId.length === 0) {
    return null;
  }
  const ev: WorkflowEvent = new WorkflowEvent();
  ev.runId = runId;
  // 标题回退链（插件 _normalize_project：title ← name）：
  //   ① wf.title —— 旧/新 controller 的 workflow 响应恒带 title 键（project_handler.go:498-500
  //      workflowResponse.Title；service 行按 projectMeta.Name → Title 映射）
  //   ② proj.title —— 旧代际 /api/v1/projects 条目（projectSummary.Title）
  //   ③ proj.name —— 新代际 service projectView 只有 name 没有 title（上游 AgentTeams 服务契约），
  //      插件同一归一规则 title ← name
  // 旧行为逐字节不变：①② 任一非空时取值与改造前完全相同，③ 只在两键都缺省时生效。
  let title: string = strOf(wf, 'title', '');
  if (title.length === 0) {
    title = strOf(proj, 'title', '');
  }
  if (title.length === 0) {
    title = strOf(proj, 'name', '');
  }
  ev.title = title;
  const status: string = strOf(wf, 'status', '');
  ev.status = status.length > 0 ? status : (strOf(proj, 'status', '') !== '' ? strOf(proj, 'status', '') : 'unknown');
  ev.summary = strOf(wf, 'summary', '');
  ev.coordinator = strOf(wf, 'requester', '');
  ev.planType = strOf(wf, 'plan_type', '');
  const nodes: Object[] = arrOf(wf, 'nodes');
  for (const item of nodes) {
    const r: Record<string, Object> | null = objOf(item);
    if (r !== null) {
      ev.nodes.push(nodeOf(r));
    }
  }
  // dependsOn 由 edges {source,target} 反查（target 依赖 source）
  const edges: Object[] = arrOf(wf, 'edges');
  for (const item of edges) {
    const er: Record<string, Object> | null = objOf(item);
    if (er === null) {
      continue;
    }
    const source: string = strOf(er, 'source', '');
    const target: string = strOf(er, 'target', '');
    if (source.length === 0 || target.length === 0) {
      continue;
    }
    for (const n of ev.nodes) {
      if (n.id === target) {
        n.dependsOn.push(source);
        break;
      }
    }
  }
  const details: Object[] = arrOf(wf, 'tasks_detail');
  for (const item of details) {
    const r: Record<string, Object> | null = objOf(item);
    if (r !== null) {
      ev.taskDetails.push(taskDetailOf(r));
    }
  }
  const interrupts: Object[] = arrOf(wf, 'interrupts');
  for (const item of interrupts) {
    const r: Record<string, Object> | null = objOf(item);
    if (r !== null) {
      ev.interrupts.push(interruptOf(r));
    }
  }
  ev.pauseReason = strOf(wf, 'pause_reason', '');
  ev.loop = loopOf(wf);
  ev.roomId = strOf(wf, 'source_room_id', '');
  ev.roomName = strOf(wf, 'room_name', '');
  // 团队键归一 owner_team_id || team_id（team_id ← owner_team_id）
  ev.teamId = ownerTeamIdOf(proj);
  ev.steps = cardItemArr(wf, 'steps');
  ev.subagents = cardItemArr(wf, 'subagents');
  ev.ts = projectActivityTs(isoToMs(strOf(wf, 'updated_at', '')), ev.roomId, runId);
  return ev;
}
