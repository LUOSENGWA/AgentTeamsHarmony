/*
 * 团队域 · 明细读取与 env/网关探测/内置工具
 * LLM 调优读端点（Worker/Team 单条 + runtime-env）、env 行规则与校验、网关身份探测、
 * #1255 内置工具列表/PATCH 与门纯函数、Manager 模型更新、Worker 生命周期。
 */
import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from '../ConnectionService';
import { AtConnection } from '../ConnectionStore';
import { objOf, strOf, numOf, boolOf } from '../JsonUtil';
import { t } from '../I18n';
import { pickLlmTuning, RuntimeEnvEntry } from '../LlmTuning';
import { AT_CTRL, WorkerInfo, McpServerInfo, TeamMutResult } from './teamTypes';
import { parseWorker } from './teamParse';
import { httpStatusOf } from './teamFetch';
import { mutate } from './teamMutate';
import { httpDetailOf } from '../HttpErrorText';
// ── LLM 调优读端点（Worker/Team 单条 + runtime-env）─────────────────

// GET /workers/{name} 单条记录（LLM 调优面板预填源；顶层 llm* omitempty=
// 未设置不显 → pickLlmTuning 归一为空串）
export class WorkerLlmDetail {
  name: string = '';
  team: string = '';
  // 模型配置基线（ModelEditModal provider/subagent 预填；detail GET 才有，
  // 列表投影可能丢 modelProvider）
  model: string = '';
  modelProvider: string = '';
  subagentModel: string = '';
  runtime: string = '';
  // 10 个 llm* 字段（全键在场，缺省/非字符串→''）
  llm: Record<string, string> = {};
}

export async function fetchWorkerDetail(conn: AtConnection, name: string): Promise<WorkerLlmDetail> {
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: WorkerLlmDetail = new WorkerLlmDetail();
  out.name = strOf(data, 'name', name);
  out.team = strOf(data, 'team', '');
  out.model = strOf(data, 'model', '');
  out.modelProvider = strOf(data, 'modelProvider', '');
  out.subagentModel = strOf(data, 'subagentModel', '');
  out.runtime = strOf(data, 'runtime', '');
  out.llm = pickLlmTuning(data);
  return out;
}

// GET /workers/{name} 单条记录（WorkerMcpPanel 预填源：顶层 mcpServers →
// parseWorker 同款解析；失败抛——面板显错误态 + 重试）
export async function fetchWorkerMcpServers(conn: AtConnection, name: string): Promise<McpServerInfo[]> {
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  return parseWorker(data).mcpServers;
}

// GET /workers/{name} 单条记录（WorkerSkillMatrixPanel 分配层预填源：顶层
// skills → parseWorker 同款解析；失败抛——面板显错误态 + 重试）
export async function fetchWorkerAssignedSkills(conn: AtConnection, name: string): Promise<string[]> {
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  return parseWorker(data).skills;
}

// GET /teams/{name} 单条记录（团队 llm* 默认源；失败抛——调用方降级回
// registry 默认，不阻塞面板）
export class TeamLlmDetail {
  name: string = '';
  // 10 个 llm* 字段（全键在场，缺省/非字符串→''）
  llm: Record<string, string> = {};
}

export async function fetchTeamDetail(conn: AtConnection, name: string): Promise<TeamLlmDetail> {
  const path: string = `${AT_CTRL}/teams/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: TeamLlmDetail = new TeamLlmDetail();
  out.name = strOf(data, 'name', name);
  out.llm = pickLlmTuning(data);
  return out;
}

// GET /workers/{name}/runtime-env[?reveal=1][&fresh=1]（容器 PID 1 env 实际值；
// stream 组预填正源 / 保存后 hot-applied 真值回读 fresh=true
// 绕 120s 缓存；reveal=true 敏感键回明文，默认脱敏）。query 组装与序对齐
// Web fetchWorkerRuntimeEnv（upgrade.ts：reveal 在前、fresh 在后）。
// 403（L2 只读）/ 404（旧 Controller）/ 非 JSON / 超时 = 返回 null（降级走
// 原三层链，不阻塞面板；Web fetchWorkerRuntimeEnv .catch(() => null) 同语义）
export class WorkerRuntimeEnvInfo {
  worker: string = '';
  env: RuntimeEnvEntry[] = [];
}

export async function fetchWorkerRuntimeEnv(conn: AtConnection, name: string,
  fresh: boolean, reveal: boolean = false): Promise<WorkerRuntimeEnvInfo | null> {
  const qs: string[] = [];
  if (reveal) {
    qs.push('reveal=1');
  }
  if (fresh) {
    qs.push('fresh=1');
  }
  const q: string = qs.length > 0 ? `?${qs.join('&')}` : '';
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(name)}/runtime-env${q}`;
  try {
    const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
    if (!okOf(resp)) {
      return null;
    }
    const data: Record<string, Object> = jsonOf(resp);
    const out: WorkerRuntimeEnvInfo = new WorkerRuntimeEnvInfo();
    out.worker = strOf(data, 'worker', name);
    const rawEnv: Object = data['env'];
    if (Array.isArray(rawEnv)) {
      for (const item of rawEnv as Object[]) {
        const rec: Record<string, Object> | null = objOf(item);
        if (rec !== null) {
          const e: RuntimeEnvEntry = new RuntimeEnvEntry();
          e.key = strOf(rec, 'key', '');
          e.value = strOf(rec, 'value', '');
          e.masked = boolOf(rec, 'masked', false);
          e.sensitive = boolOf(rec, 'sensitive', false);
          // group 服务端字段（"qwenpaw"|"platform"|"other"）；旧 Controller
          // 无该字段 → 归一 'other'（Web 类型枚举同款兜底）
          const g: string = strOf(rec, 'group', '');
          e.group = (g === 'qwenpaw' || g === 'platform') ? g : 'other';
          if (e.key.length > 0) {
            out.env.push(e);
          }
        }
      }
    }
    return out;
  } catch (e) {
    return null;
  }
}

// ── env + 网关探测（上游 AgentTeams 1.2.5 #1306）──────────────────

// GET /workers/{name} 单条记录（WorkerEnvPanel 预填源：env + envEditable +
// model + mcpServers → parseWorker 同款解析；失败抛——面板显错误态 + 重试）。
// 实盘勘误（10/17 验证 v1.2.5）：detail GET 实际不回显 env → w.env = {} ≠
// 未配置；生效正源 = fetchWorkerRuntimeEnv（容器 PID 1 /proc/1/environ）。
export async function fetchWorkerRecord(conn: AtConnection, name: string): Promise<WorkerInfo> {
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  return parseWorker(jsonOf(resp));
}

// 网关探测结果（POST /workers/{name}/gateway-probe，#1306；正常恒 200 +
// {success, message, latencyMs, consumer, kind}）
export class GatewayProbeResult {
  success: boolean = false;
  message: string = '';
  latencyMs: number = 0;
  consumer: string = '';
  kind: string = '';
}

// Worker 网关身份探测（L1/manager only）。服务端只用 CRD 已持久化的模型/MCP
// 端点 + worker 持久身份拨号网关（不接受调用方 URL/token——无提权面）；前端
// 不传 URL/token。mcp kind 带 server（探测哪个端点）；model kind 无 server 键
// （Web probeWorkerGateway 同款）。403 无权限 / 409 未设模型或身份不可用 /
// 501 provider 不支持 / 503 gateway 未配置 = 显式错误码（httpStatusOf /
// probeErrCodeOf 可判别，面板照实呈现；detail 透传不吞）。
export async function probeWorkerGateway(conn: AtConnection, name: string, kind: string,
  server: string = ''): Promise<GatewayProbeResult> {
  const body: Record<string, Object> = {};
  body['kind'] = kind;
  if (kind === 'mcp' && server.length > 0) {
    body['server'] = server;
  }
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(name)}/gateway-probe`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.POST, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    const detail: string = httpDetailOf(resp);
    throw new AtRequestError(detail.length > 0
      ? `HTTP ${resp.responseCode}: ${detail}` : `HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: GatewayProbeResult = new GatewayProbeResult();
  out.success = boolOf(data, 'success', false);
  out.message = strOf(data, 'message', '');
  out.latencyMs = numOf(data, 'latencyMs', 0);
  out.consumer = strOf(data, 'consumer', '');
  out.kind = strOf(data, 'kind', kind);
  return out;
}

// 探测错误码判别（#1306）：403/409/501/503 = 显式码（面板映射中文提示）；
// 其余 / 无状态码 = 0（通用失败）。纯函数、可镜像自测。
export function probeErrCodeOf(e: Error): number {
  const st: number = httpStatusOf(e);
  if (st === 403 || st === 409 || st === 501 || st === 503) {
    return st;
  }
  return 0;
}

// 修复网关授权（Web bindWorkerGatewayConsumer 同款：crd.ts L352——
// POST /gateway/consumers/worker-{name}/bind，幂等，204 成功无 body）。
// 用途：Consumer 授权丢失 / 探测 403 时把 worker-{name} 重新授权到
// AI 模型 API。403 无权限（仅管理员/负责人）/ 404、501 老控制器无该端点
// = 面板经 failText 前缀判别分支提示（mutate 统一写通道，okOf 2xx 含 204）。
export function bindWorkerGatewayConsumer(conn: AtConnection, workerName: string): Promise<TeamMutResult> {
  return mutate(conn,
    `${AT_CTRL}/gateway/consumers/${encodeURIComponent(`worker-${workerName}`)}/bind`,
    http.RequestMethod.POST, null);
}

// env 行模型（WorkerEnvPanel 持 key+value 行草稿；cleanEnvRows 序列化）
export class EnvRow {
  key: string = '';
  value: string = '';
}

// env 键规则（Web ENV_KEY_RE 同款，镜像服务端 workerEnvName worker_env.go:14）
const ENV_KEY_RE: RegExp = /^[A-Za-z_][A-Za-z0-9_]*$/;

// 系统保留键（Web RESERVED_KEYS 同款，镜像服务端 validateWorkerEnvRequest
// worker_env.go:32-36；全部系统注入 env 为动态集，服务端兜底 → 400）
const ENV_RESERVED_KEYS: string[] = [
  'AGENTTEAMS_WORKER_CR_NAME',
  'AGENTTEAMS_WORKER_ROLE',
  'AGENTTEAMS_AUTH_TOKEN',
  'AGENTTEAMS_AUTH_TOKEN_FILE',
  'AGENTTEAMS_CONTROLLER_URL'
];

// cleanEnvRows（Web mapFromRows 同款）：trim 键、跳过空键、重复键后者胜。
// 纯函数、可镜像自测。
export function cleanEnvRows(rows: EnvRow[]): Record<string, string> {
  const out: Record<string, string> = {};
  for (const r of rows) {
    const k: string = r.key.trim();
    if (k.length > 0) {
      out[k] = r.value;
    }
  }
  return out;
}

// validateEnvKey（Web addRow 校验前三项同款）：返回错误原因码或 null（合法）。
// 'empty' 空键 / 'format' 不匹配规则 / 'reserved' 保留键（重复检测需行上下文，
// 在 UI 层做，不属纯函数职责）。
export function validateEnvKey(key: string): string | null {
  const k: string = key.trim();
  if (k.length === 0) {
    return 'empty';
  }
  if (!ENV_KEY_RE.test(k)) {
    return 'format';
  }
  if (ENV_RESERVED_KEYS.indexOf(k) >= 0) {
    return 'reserved';
  }
  return null;
}

// 更新 Manager 模型（PUT 合并语义：只发 {model}，provider 保持原值）
export function updateManagerModel(conn: AtConnection, name: string, model: string): Promise<TeamMutResult> {
  const body: Record<string, Object> = {};
  body['model'] = model;
  return mutate(conn, `${AT_CTRL}/managers/${encodeURIComponent(name)}`, http.RequestMethod.PUT, body);
}

// 生命周期错误文案：上游统一错误体 `internal/httputil/response.go:24-26` →
// `{"message": "..."}`（如 #1824 `internal/server/lifecycle_handler.go:51-58`
// 外部托管 409 `worker container is externally managed`）。通用 mutate 的
// httpDetailOf 只读 `detail` 键 → 这里补 `message` 回退，保证拒绝原因如实透出。
function lifecycleErrorText(resp: http.HttpResponse): string {
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    return '';
  }
  try {
    const rec: Record<string, Object> | null = objOf(JSON.parse(result) as Object);
    if (rec === null) {
      return '';
    }
    const m: string = strOf(rec, 'message', '');
    if (m.length > 0) {
      return m;
    }
    return strOf(rec, 'detail', '');
  } catch (e) {
    return '';
  }
}

// Worker 生命周期（wake/sleep/restart/ensure-ready[/ready]，无 body；POST
// `/api/v1/workers/{name}/{action}`）。与 mutate 同 TCP 通道/超时/鉴权，但错误体
// 兼容 `message`（#1824 等 lifecycle_handler 错误）与 `detail` 两种键；非 2xx 返回
// ok=false + failText（`HTTP {code}[: {detail}]`），调用方必须检查 ok 再报成功。
export async function wakeWorker(conn: AtConnection, name: string, action: string): Promise<TeamMutResult> {
  const out: TeamMutResult = new TeamMutResult();
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest(`${AT_CTRL}/workers/${encodeURIComponent(name)}/${action}`,
      http.RequestMethod.POST, null, conn);
  } catch (e) {
    out.failText = e instanceof Error ? e.message : String(e);
    return out;
  }
  if (!okOf(resp)) {
    const detail: string = lifecycleErrorText(resp);
    out.failText = detail.length > 0 ? `HTTP ${resp.responseCode}: ${detail}` : `HTTP ${resp.responseCode}`;
    return out;
  }
  out.ok = true;
  return out;
}

// ── Worker 内置工具（#1255；Web components/WorkerTools.tsx + api/domains/worker.ts L162-191 移植）──
// GET   /workers/{name}/tools → { tools: WorkerToolInfo[], total }
//       （只含状态；配置值在 Controller 代理边界已剔除，前端永不展示配置内容——fail-closed）
// PATCH /workers/{name}/tools/{tool} 单键 {enabled}|{asyncExecution}（声明式、幂等可重试）
//       → 返回更新后的 WorkerToolInfo（调用方以服务端值覆盖乐观更新）
// 版本门：404 = Controller 无该端点（#1255 未合并）或防探测 → 整节占位（toolsLoadGateOf）；
// 只读门：PATCH 403 = 团队 Leader 只读 / L2 跨团队写 → 整节转只读（toolsPatchGateOf）。
// 错误判别复用本文件口径：非 2xx 抛 AtRequestError('HTTP {code}')，调用方经 httpStatusOf 取状态码。

export class WorkerToolInfo {
  name: string = '';
  enabled: boolean = false;
  description: string = '';
  asyncExecution: boolean = false;
  icon: string = '';
  requiresConfig: boolean = false;
}

function parseToolInfo(rec: Record<string, Object>): WorkerToolInfo {
  const o: WorkerToolInfo = new WorkerToolInfo();
  o.name = strOf(rec, 'name', '');
  o.enabled = boolOf(rec, 'enabled', false);
  o.description = strOf(rec, 'description', '');
  o.asyncExecution = boolOf(rec, 'asyncExecution', false);
  o.icon = strOf(rec, 'icon', '');
  o.requiresConfig = boolOf(rec, 'requiresConfig', false);
  return o;
}

// 工具列表（Web fetchWorkerTools 同形；404/其他非 2xx 抛错，调用方经 httpStatusOf 判别）
export async function fetchWorkerTools(conn: AtConnection, name: string): Promise<WorkerToolInfo[]> {
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(name)}/tools`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: WorkerToolInfo[] = [];
  const raw: Object = data['tools'];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const rec: Record<string, Object> | null = objOf(item);
      if (rec !== null && strOf(rec, 'name', '').length > 0) {
        out.push(parseToolInfo(rec));
      }
    }
  }
  return out;
}

// 声明式单字段更新（Web patchWorkerTool 同形：body 单键、幂等可重试）；
// field 域 = 'enabled' | 'asyncExecution'（ArkTS 无联合类型，调用方限定）
export async function patchWorkerTool(conn: AtConnection, name: string, tool: string,
  field: string, value: boolean): Promise<WorkerToolInfo> {
  const path: string =
    `${AT_CTRL}/workers/${encodeURIComponent(name)}/tools/${encodeURIComponent(tool)}`;
  const body: Record<string, Object> = {};
  body[field] = value;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.PATCH, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  return parseToolInfo(jsonOf(resp));
}

// 加载门纯函数（Web WorkerTools gate 状态机）：404 = 版本门占位；
// 其他非 2xx/网络错误（httpStatusOf 回 0）= 通用失败（可重试）
export function toolsLoadGateOf(status: number): string {
  return status === 404 ? '404' : 'err';
}

// PATCH 门纯函数：403 = 整节转只读（Leader 只读 / L2 跨团队写）；其余按通用失败展示
export function toolsPatchGateOf(status: number): string {
  return status === 403 ? 'readonly' : 'err';
}

// 成功文案四分支纯函数（Web util.toolToggleMessage 移植：field × 终态严格一致，
// F3 口径「关工具不得显示已启用」）。ArkTS t() 不做 {w} 替换 → 改
// `${tool} ${suffix}` 合成，终稿文案与 Web 1:1
export function toolToggleMessage(tool: string, field: string, enabled: boolean): string {
  if (field === 'enabled') {
    return `${tool} ${t(enabled ? $r('app.string.at_tools_msg_enabled_on') : $r('app.string.at_tools_msg_enabled_off'))}`;
  }
  return `${tool} ${t(enabled ? $r('app.string.at_tools_msg_async_on') : $r('app.string.at_tools_msg_async_off'))}`;
}

// ── 工具分组（Web WorkerTools.tsx TOOL_GROUPS/TOOL_GROUP_OF 移植：
// 分组/组序口径 = QwenPaw console toolPresentation.ts 的 TOOL_GROUPS；
// 表外工具名归「其他」；组标签 i18n 在面板侧）──

// 组序（Web TOOL_GROUPS 7 组固定序）
export const TOOL_GROUPS: string[] = ['files', 'web', 'media', 'agents', 'runtime', 'migration', 'other'];

const GROUP_FILES: string[] =
  ['read_file', 'write_file', 'edit_file', 'append_file', 'grep_search', 'glob_search', 'ast_search', 'send_file_to_user'];
const GROUP_WEB: string[] = ['web_search', 'web_fetch', 'browser'];
const GROUP_MEDIA: string[] = ['desktop_screenshot', 'view_image', 'view_video', 'enhance_and_generate_image'];
const GROUP_AGENTS: string[] =
  ['list_agents', 'chat_with_agent', 'submit_to_agent', 'check_agent_task', 'spawn_subagent', 'delegate_external_agent'];
const GROUP_RUNTIME: string[] =
  ['execute_shell_command', 'get_current_time', 'set_user_timezone', 'get_token_usage', 'materialize_skill',
    'run_tool_batch', 'activate_f1_exploration_mode'];
const GROUP_MIGRATION: string[] =
  ['migration_compat_inspect', 'migration_compat_read_file', 'migration_compat_write_file',
    'migration_compat_update', 'migration_compat_finalize'];

// name → group（Web TOOL_GROUP_OF 同表；表外名字归 'other'）
export function toolsGroupOf(name: string): string {
  if (GROUP_FILES.indexOf(name) >= 0) {
    return 'files';
  }
  if (GROUP_WEB.indexOf(name) >= 0) {
    return 'web';
  }
  if (GROUP_MEDIA.indexOf(name) >= 0) {
    return 'media';
  }
  if (GROUP_AGENTS.indexOf(name) >= 0) {
    return 'agents';
  }
  if (GROUP_RUNTIME.indexOf(name) >= 0) {
    return 'runtime';
  }
  if (GROUP_MIGRATION.indexOf(name) >= 0) {
    return 'migration';
  }
  return 'other';
}

// 单分组节（组键 + 组内工具；空组不产生）
export class ToolGroupSection {
  group: string = '';
  tools: WorkerToolInfo[] = [];
}

// 按固定组序聚合（Web grouped useMemo 同口径：空组不渲染）
export function toolsGrouped(list: WorkerToolInfo[]): ToolGroupSection[] {
  const out: ToolGroupSection[] = [];
  for (const g of TOOL_GROUPS) {
    const bucket: WorkerToolInfo[] = [];
    for (const tool of list) {
      if (toolsGroupOf(tool.name) === g) {
        bucket.push(tool);
      }
    }
    if (bucket.length > 0) {
      const sec: ToolGroupSection = new ToolGroupSection();
      sec.group = g;
      sec.tools = bucket;
      out.push(sec);
    }
  }
  return out;
}
