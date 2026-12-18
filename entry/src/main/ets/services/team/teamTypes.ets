/*
 * 团队域 · 模型与共享常量
 * 管理视图四类记录 + 拓扑树 + 检查点 + 技能目录 + 写操作载荷（与 Web 1:1）；
 * AT_CTRL/SPAWN_PROJECT_CAP 为域内请求路径共享常量。
 */
export const AT_CTRL: string = '/api/v1';
// 与 Web loadWorkerSpawnsRaw 一致：spawn 聚合最多取前 20 个项目
export const SPAWN_PROJECT_CAP: number = 20;

// ── 管理视图（fetchAdminData 四路并行的四类记录）─────────────────────

export class McpServerInfo {
  name: string = '';
  url: string = '';
  transport: string = '';
}

export class WorkerInfo {
  name: string = '';
  phase: string = '';
  state: string = '';
  model: string = '';
  // WorkerResponse.modelProvider（spec.modelProvider；列表投影可能丢失）
  modelProvider: string = '';
  // 子代理模型（QwenPaw >= 2.1.1；空 = 与主模型相同）
  subagentModel: string = '';
  runtime: string = '';
  // controller >=#1327 对 copaw 存量 worker 置 true（legacy 角标）
  runtimeDeprecated: boolean = false;
  image: string = '';
  containerState: string = '';
  // 容器是否由控制器管理（WorkerResponse.containerManaged，无 omitempty 恒在；
  // 上游 #1824：显式 false = 外部托管容器，wake/sleep/restart/ensure-ready 被
  // 服务端 409 拒绝）。containerManagedSet = 字段是否实际下发：缺省（更老控制器/
  // 列表投影）→ 不按外部托管处理，行为与改造前一致（不误禁动作）。
  containerManaged: boolean = true;
  containerManagedSet: boolean = false;
  matrixUserID: string = '';
  roomID: string = '';
  team: string = '';
  role: string = '';
  message: string = '';
  // 上游 #1805（AgentTeams origin/main @ bd527fbee）：
  //   updating = ObservedGeneration > 0 && ObservedGeneration < Generation
  //              （新代际已写入、控制器尚未观测到 → 更新中）
  //   retrying = Generation > 0 && RetryingGeneration == Generation
  //              （当前代际 reconcile 失败、控制器正在重试；message 携带安全失败诊断）
  // 两字段 omitempty：老控制器/列表投影缺省 → false（不伪造；无此二字段时详情零回归）。
  updating: boolean = false;
  retrying: boolean = false;
  // 技能热重载能力（上游 #1829；AgentTeams origin/main @ bd527fbee commit 95be2218f）：
  // WorkerResponse / WorkerStatusView / WorkerSpecStatusView 新增
  // `skillHotReload`（omitempty）；resource_handler.go:2055-2057 投影 =
  // phase Running 且 SpecHash 非空并与运行时上报的 SkillHotReloadSpecHash 一致
  // （hermes/openhuman 另需 SkillHotReloadBaseHash 非空）→ 该 Worker 部署支持
  // 技能热重载（改技能无需重启容器）。仅显式 boolean 才算声明（仿
  // containerManagedSet 口径）：skillHotReloadSet=false（缺省 = 更老控制器/
  // 列表投影）→ 技能矩阵面板不渲染能力行，老控制器零变化。注意上游 omitempty
  // 使 false 通常不下发：缺省 ≠ 不支持；只有显式 false 才渲染「不支持」。
  skillHotReload: boolean = false;
  skillHotReloadSet: boolean = false;
  version: string = '';
  skills: string[] = [];
  mcpServers: McpServerInfo[] = [];
  agentStatus: string = '';
  runningTaskCount: number = 0;
  lastRunAt: string = '';
  lastFinishAt: string = '';
  // env（上游 #1306）：L2 被遮蔽（nil）/ 旧 Controller 无字段（undefined）→ {}；
  // 实盘勘误：detail GET 实际不回显 env → {} ≠ 未配置（生效正源 = runtime-env 区）
  env: Record<string, string> = {};
  // env 门（#1306）：L2 = false / 旧 Controller = undefined → false
  envEditable: boolean = false;
  // envEditable presence 标志：仅 Controller 显式下发该字段才为 true。
  // undefined（旧 Controller / 列表投影丢字段）≠ false——缺失时照常出卡、
  // 面板内降级（Web WorkerEnvPanel.tsx:373-376 仅 `=== false` 隐藏同语义）
  envEditableSet: boolean = false;
}

// env 卡门控（Web ResourceCards `worker.envEditable !== false` +
// WorkerEnvPanel.tsx:373-376 同语义）：仅显式 false（L2 遮蔽）隐藏；
// 字段缺失（旧 Controller / 列表投影）照常出卡，面板内降级
export function workerEnvHidden(w: WorkerInfo | null): boolean {
  return w !== null && w.envEditableSet && w.envEditable === false;
}

// ── Worker 生命周期状态派生（#1805/#367/#1824；契约见 WorkerInfo 字段注释）────────
// 外部托管（#1824）：仅显式 containerManaged === false 才视为外部托管；字段缺省 =
// 未声明（更老控制器）→ 不误禁动作，服务端若拒绝则按错误如实透出。
export function workerExternallyManaged(w: WorkerInfo | null): boolean {
  return w !== null && w.containerManagedSet && w.containerManaged === false;
}

// 更新中（上游 Web worker-phase-summary 同口径：
// `updating && !retrying ? 'Updating'`——与「重试中」并存时不再显示「更新中」）。
export function workerLifecycleUpdating(w: WorkerInfo | null): boolean {
  return w !== null && w.updating && !w.retrying;
}

// 重试中（#1805 RetryingGeneration == Generation）
export function workerLifecycleRetrying(w: WorkerInfo | null): boolean {
  return w !== null && w.retrying;
}

// 生命周期失败（上游 Web #367 failure 触发条件 `failed || retrying`）：
//   retrying = 当前代际 reconcile 失败重试；phase Failed / containerState
//   create_failed = 创建失败或容器失败（member_reconcile.go:2166-2172 + :804）。
// 老控制器：retrying 缺省 false；phase Failed / create_failed 为既有字段值，
// 仅真实失败态才渲染（Running 等正常态零新增节点）。
export function workerLifecycleFailed(w: WorkerInfo | null): boolean {
  if (w === null) {
    return false;
  }
  if (w.retrying) {
    return true;
  }
  if (w.phase.toLowerCase() === 'failed') {
    return true;
  }
  return w.containerState.toLowerCase() === 'create_failed';
}

// 镜像拉取失败诊断（上游 Web imagePullFailure 同口径）：
// 上游安全文案（backend/docker.go:1046-1057）：
//   "docker image pull <image> failed (status <NNN>)"
//   "failed to pull image <image>"
// 另兼容 K8s ImagePullBackOff 的带引号镜像引用（backend/kubernetes_test.go:412）。
// 只还原 image + HTTP 状态，不展示原始 message（registry 诊断可能含敏感细节）。
export class WorkerPullFailure {
  found: boolean = false;
  image: string = '';
  status: string = '';
}

const PULL_FAILURE_RE: RegExp =
  /(?:docker image pull|failed to pull image) "?([\w./:-]+)"?(?: failed \(status (\d{3})\))?/;

export function workerPullFailureOf(message: string): WorkerPullFailure {
  const out: WorkerPullFailure = new WorkerPullFailure();
  const m: RegExpMatchArray | null = message.match(PULL_FAILURE_RE);
  if (m === null) {
    return out;
  }
  out.found = true;
  out.image = m[1] ?? '';
  out.status = m[2] ?? '';
  return out;
}

export class TeamMemberRef {
  name: string = '';
  role: string = '';
}

export class TeamInfo {
  name: string = '';
  teamName: string = '';
  phase: string = '';
  description: string = '';
  leaderName: string = '';
  // 团队管理员（TeamResponse.admin.name，须为现有 Human 资源名；上游 #1873 起
  // 新建团队必填，PUT 可改）。App 只消费 name（TeamAdminSpec.matrixUserId 不下发）。
  // 老控制器无 admin / 尚未设置 → ''（不伪造）。
  admin: string = '';
  readyWorkers: number = 0;
  totalWorkers: number = 0;
  message: string = '';
  workerMembers: TeamMemberRef[] = [];
  heartbeatEvery: string = '';
  peerMentions: boolean = false;
  subagentModel: string = '';
  teamRoomID: string = '';
}

export class HumanInfo {
  name: string = '';
  phase: string = '';
  displayName: string = '';
  matrixUserID: string = '';
  permissionLevel: number = 0;
  hasPermissionLevel: boolean = false;
  // 服务端是否可为此人员重置密码（HumanResponse.passwordResetAvailable）：
  // 上游仅在「部署启用密码重置 + Matrix 可重置 + 非系统账号 + 有 matrixUserID」时为 true。
  // 老控制器（无 #1665）列表响应没有该字段 → false → 行内入口不渲染（不探测、不报错）。
  passwordResetAvailable: boolean = false;
  accessibleTeams: string[] = [];
  accessibleWorkers: string[] = [];
  note: string = '';
  message: string = '';
}

// 工作区访问（Human CR spec.workspaceAccess，#1502）：files/** 的团队访问
// 授予（grants：模式 read/readwrite，raise only——只能为非成员团队加授，不能低于
// 默认）/ 限制（restrictions：模式 none/read，收窄默认——none=撤销、read=降级，
// 同路径 restriction 优先，fail closed）。成员默认对 files/** 读写由成员关系派生，
// 不写此字段。uid = ForEach 行 key（不随 wire 下发）。
export class WorkspaceAccessRule {
  uid: number = 0;
  team: string = '';
  paths: string[] = [];
  mode: string = 'read'; // grants: read|readwrite；restrictions: none|read
}

export class WorkspaceAccess {
  grants: WorkspaceAccessRule[] = [];
  restrictions: WorkspaceAccessRule[] = [];
}

// 员工入职响应——initialPassword 只在创建时返回一次
export class CreateHumanResult {
  base: HumanInfo = new HumanInfo();
  email: string = '';
  initialPassword: string = '';
  rooms: string[] = [];
}

export class ManagerInfo {
  name: string = '';
  phase: string = '';
  state: string = '';
  model: string = '';
  runtime: string = '';
  image: string = '';
  matrixUserID: string = '';
  roomID: string = '';
  version: string = '';
  message: string = '';
}

export class TeamAdmin {
  workers: WorkerInfo[] = [];
  teams: TeamInfo[] = [];
  humans: HumanInfo[] = [];
  managers: ManagerInfo[] = [];
}

// ── 拓扑树（/teams/structure）───────────────────────────────────────

export class SpawnNode {
  session_id: string = '';
  name: string = '';
  status: string = 'idle'; // idle | running | done
  createdAtMs: number = 0;
  lastActivityMs: number = 0; // 心跳（ISO last_activity 解析），0=无数据
  children: SpawnNode[] = [];
  allowedTools: string[] = [];
  skills: string[] = [];
}

export class WorkerSpawnGroup {
  worker_name: string = '';
  mxid: string = '';
  role: string = 'unknown'; // leader | worker | critic | unknown
  isSelf: boolean = false;
  spawns: SpawnNode[] = [];
  phase: string = '';
  runtime: string = '';
}

export class WorkerTreeTeam {
  team_name: string = '';
  room_id: string = '';
  workers: WorkerSpawnGroup[] = [];
}

// room-fallback 源（团队数据未接通时）的房间行——仅数组长度供空态文案判据
class TeamRoomLite {
}

export class TeamStructure {
  ok: boolean = false;
  userId: string = '';
  // tree = worker_tree 可用；room-fallback = 仅房间聚合（Web 同判据）
  treeSource: string = 'room-fallback';
  rooms: TeamRoomLite[] = [];
  workerGroups: WorkerSpawnGroup[] = [];
  workerTree: WorkerTreeTeam[] = [];
}

// ── 检查点（Checkpoint）─────────────────────────────────────────────

export class CheckpointNode {
  ref: string = '';
  kind: string = ''; // auto | snap | safety
  timestampMs: number = 0;
  subject: string = '';
  query: string = '';
  isHead: boolean = false;
}

class CheckpointSummary {
  total: number = 0;
  auto: number = 0;
  snapshots: number = 0;
  safety: number = 0;
}

export class CheckpointGraph {
  nodes: CheckpointNode[] = [];
  summary: CheckpointSummary = new CheckpointSummary();
  truncated: boolean = false;
}

export class CheckpointStatus {
  autoEnabled: boolean = false;
}

// ── 技能目录（SkillCenter）──────────────────────────────────────────

export class SkillCatalogItem {
  name: string = '';
  description: string = '';
  source: string = ''; // builtin | shared | plugin
  agents: string[] = [];
  runtimes: string[] = [];
  version: string = '';
}

// ── 写操作载荷（与 Web 载荷 1:1；PUT 合并语义只发非空键）──────────────

export class HumanCreatePayload {
  name: string = '';
  displayName: string = '';
  email: string = '';
  permissionLevel: number = 1;
  accessibleTeams: string = '';
  accessibleWorkers: string = '';
  note: string = '';
}

export class TeamMemberPayload {
  name: string = '';
  role: string = 'worker'; // team_leader | worker | critic
  model: string = '';
  soul: string = '';
}

export class TeamPayload {
  name: string = '';
  teamName: string = '';
  description: string = '';
  // 团队管理员 Human 资源名（TeamAdminSpec.name；仅非空时由 teamBody 发
  // admin: { name }；空 = 不发该键，兼容旧控制器与 PUT 不改 admin 语义）
  admin: string = '';
  heartbeatEvery: string = '';
  peerMentions: boolean = false;
  subagentModel: string = '';
  members: TeamMemberPayload[] = [];
  humanMembers: string[] = [];
  // 团队默认层 LLM 调优字段级 diff（双层口径）：指针语义同款
  // WorkerUpdatePayload.llmFields——""=清除团队默认覆盖；键即 PUT body 键
  // （llm*），调用方只放 diff 键；一次配置全团队生效（成员未单独设置时
  // 继承）。Web doCfg 同款：nR(base, cur) diff 键并入同一 updateTeam body。
  llmFields: Record<string, string> = {};
}

export class WorkerCreatePayload {
  name: string = '';
  // 7 值目录（openclaw | hermes | qwenpaw | deepseek-harness | openhuman |
  // codex | pi，与插件 WORKER_RUNTIME_OPTIONS 同源）；空 = 默认 qwenpaw，
  // 合法性由控制器 ValidRuntime 校验（非法 → 400）
  runtime: string = 'qwenpaw';
  model: string = '';
  soul: string = '';
}

export class WorkerUpdatePayload {
  model: string = '';
  // hasModel=true → model 键原样下发（含空串 = 显式清除为「跟随集群默认」；
  // 插件 updateWorkerModel 的 model 键恒发同语义）；false（默认）= 非空才发，
  // 保留各入口既有「只发非空」合并语义
  hasModel: boolean = false;
  // modelProvider 只在非空时下发（空 = 不改；避免列表投影基线缺失时清空 provider）
  provider: string = '';
  hasProvider: boolean = false;
  // 子代理模型：hasSubagent=true 时发键；空串 = 显式清除覆盖（控制器
  // *string 语义：缺省/null 保持现值，空串才清除）
  subagentModel: string = '';
  hasSubagent: boolean = false;
  soul: string = '';
  skills: string[] = [];
  hasSkills: boolean = false; // true = 整字段替换（即使空数组）
  // MCP Servers 整字段替换（对齐 Web SkillCenter.saveMcp updateWorker(name,
  // { mcpServers: clean })：声明式全量，非 diff；true = 整字段替换，即使空数组）
  mcpServers: McpServerInfo[] = [];
  hasMcpServers: boolean = false;
  // LLM 调优字段级 diff（Web LlmTuningPanel updateWorker diff 同款）：
  // 显式 map、允许空串——"" = 清除覆盖（指针语义），与 model/soul 的
  // 「非空才发」语义不同；键即 PUT body 键（llm*），调用方只放 diff 键。
  llmFields: Record<string, string> = {};
  // env 整块替换（Web WorkerEnvPanel save `updateWorker(name, { env: current })`
  // 同语义）：hasEnv=true = 发 env 键（即使 {} = 清空全部）；false = 不发键 = 不动
  env: Record<string, string> = {};
  hasEnv: boolean = false;
}

// 写操作结果（失败文案 = 归一后的 HTTP {status}: {detail}）
export class TeamMutResult {
  ok: boolean = false;
  failText: string = '';
}

// ── 重置人员密码─────────
// 上游状态码 → 归一档位（见 teamMutate.resetHumanPassword 注释与源码行号）。
export const RESET_PWD_OK: string = 'ok';                 // 204 成功
export const RESET_PWD_INVALID: string = 'invalid';       // 400 校验失败（透传服务端文案）
export const RESET_PWD_FORBIDDEN: string = 'forbidden';   // 403 非管理员（诚实透出）
export const RESET_PWD_UNAVAILABLE: string = 'unavailable'; // 404/405 老控制器无该路由（隐藏、不报错）
export const RESET_PWD_FAILED: string = 'failed';         // 409/502/503/网络等（诚实文案）

export class ResetPasswordResult {
  state: string = RESET_PWD_FAILED;
  message: string = '';
}
