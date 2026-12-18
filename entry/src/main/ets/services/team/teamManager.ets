/*
 * 团队域 · Manager 详情/更新（任务 A：ManagerDetailPane 1:1 数据层）
 * 完整 spec 读取（列表投影不带 spec 字段，详情端点专属）+ 合并语义更新
 * + 容器重启（#1473 L1-only）。
 */
import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from '../ConnectionService';
import { AtConnection } from '../ConnectionStore';
import { objOf, strOf, strArrOf, boolOf, numOf } from '../JsonUtil';
import { AT_CTRL, McpServerInfo, TeamMutResult } from './teamTypes';
import { mutate } from './teamMutate';
import { httpDetailOf } from '../HttpErrorText';
import { httpStatusOf } from './teamFetch';

/** ManagerSpec.Config（controller types.ManagerConfig）——Manager 独有
 * 运行调参。controller 默认值：heartbeatInterval 15m /
 * workerIdleTimeout 720m / notifyChannel admin-dm。
 * PUT {config} = 整对象替换语义（UpdateManager：req.Config != nil 整体写）。 */
export class ManagerConfigDetail {
  heartbeatInterval: string = '';
  workerIdleTimeout: string = '';
  notifyChannel: string = '';
}

/** Manager 完整 spec（仅详情端点 GET /managers/{name} 返回；
 * 旧 Controller 详情响应缺字段 → 空值，UI 诚实降级显「未配置」）。 */
export class ManagerFullDetail {
  name: string = '';
  model: string = '';
  modelProvider: string = '';
  soul: string = '';
  agents: string = '';
  skills: string[] = [];
  mcpServers: McpServerInfo[] = [];
  env: Record<string, string> = {};
  // null = 响应无 config 字段（旧 Controller）→ 内联卡全占位默认
  config: ManagerConfigDetail | null = null;
}

function mcpOf(rec: Record<string, Object>): McpServerInfo {
  const out: McpServerInfo = new McpServerInfo();
  out.name = strOf(rec, 'name', '');
  out.url = strOf(rec, 'url', '');
  out.transport = strOf(rec, 'transport', '');
  return out;
}

export function parseManagerFull(rec: Record<string, Object>): ManagerFullDetail {
  const out: ManagerFullDetail = new ManagerFullDetail();
  out.name = strOf(rec, 'name', '');
  out.model = strOf(rec, 'model', '');
  out.modelProvider = strOf(rec, 'modelProvider', '');
  out.soul = strOf(rec, 'soul', '');
  out.agents = strOf(rec, 'agents', '');
  out.skills = strArrOf(rec, 'skills');
  const rawMcp: Object | undefined = rec['mcpServers'];
  if (Array.isArray(rawMcp)) {
    for (const item of rawMcp as Object[]) {
      const mrec: Record<string, Object> | null = objOf(item);
      if (mrec !== null) {
        out.mcpServers.push(mcpOf(mrec));
      }
    }
  }
  const envRec: Record<string, Object> | null = objOf(rec['env']);
  if (envRec !== null) {
    const keys: string[] = Object.keys(envRec);
    for (const k of keys) {
      const v: Object | undefined = envRec[k];
      if (typeof v === 'string') {
        out.env[k] = v as string;
      }
    }
  }
  const cfgRec: Record<string, Object> | null = objOf(rec['config']);
  if (cfgRec !== null) {
    const cfg: ManagerConfigDetail = new ManagerConfigDetail();
    cfg.heartbeatInterval = strOf(cfgRec, 'heartbeatInterval', '');
    cfg.workerIdleTimeout = strOf(cfgRec, 'workerIdleTimeout', '');
    cfg.notifyChannel = strOf(cfgRec, 'notifyChannel', '');
    out.config = cfg;
  }
  return out;
}

/** 取 Manager 完整 spec（列表投影不带 spec 字段——详情面板挂载时走本函数）；
 * 非 2xx 抛 AtRequestError。 */
export async function fetchManagerFull(conn: AtConnection, name: string): Promise<ManagerFullDetail> {
  const path: string = `${AT_CTRL}/managers/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    const detail: string = httpDetailOf(resp);
    throw new AtRequestError(
      detail.length > 0 ? `HTTP ${resp.responseCode}: ${detail}` : `HTTP ${resp.responseCode}`);
  }
  return parseManagerFull(jsonOf(resp));
}

/** 通用 Manager 更新——PUT /managers/{name} 合并语义，只发 body 实际携带的
 * 字段（UpdateManagerRequest 各字段 omitempty）：model/soul/agents 非空才
 * 应用；skills/mcpServers 数组=整表替换（空数组=清空）；config 整对象替换；
 * state 覆盖（desired-state）。注：UpdateManagerRequest 无 env 字段——发
 * {env} 旧 controller 静默忽略（无害）。失败文案 = HTTP {st}[: {detail}]。 */
export async function updateManager(conn: AtConnection, name: string,
  body: Record<string, Object | null>): Promise<TeamMutResult> {
  return mutate(conn, `${AT_CTRL}/managers/${encodeURIComponent(name)}`, http.RequestMethod.PUT, body);
}

/** 重启 Manager 容器（#1473，L1-only）——POST /managers/{name}/restart。 */
export async function restartManager(conn: AtConnection, name: string): Promise<TeamMutResult> {
  return mutate(conn, `${AT_CTRL}/managers/${encodeURIComponent(name)}/restart`, http.RequestMethod.POST, null);
}

/** 容器日志端点错误分类（插件 managerLogs 同款）：404 = 无端点 /
 * 403 = 无权限 / 其他（含网络）= error。 */
export function managerLogErrorKind(e: Error): 'missing' | 'forbidden' | 'error' {
  const st: number = httpStatusOf(e);
  if (st === 404) {
    return 'missing';
  }
  if (st === 403) {
    return 'forbidden';
  }
  return 'error';
}

// ── Manager 模型连通性（上游 1.2.8+：model-status / gateway-probe / health）──
/*
 * 契约（对 AgentTeams 上游 @ 915b3932c；禁止凭记忆改字段）：
 * - GET /api/v1/managers/{name}/model-status
 *     route   internal/server/http.go:314  RequireAuthz(ActionGet,"gateway")
 *     handler internal/server/manager_model_status.go:21-39 —— 只读配置发现，
 *             从不拨模型（:13-14）；200 {"configured":bool,"model":string} +
 *             Cache-Control: no-store；404 manager 不存在 / 403 无权限 /
 *             502 网关配置读失败 / 503 gateway 未配置（:23-35）
 * - POST /api/v1/managers/{name}/gateway-probe
 *     route   internal/server/http.go:306  RequireAuthz(ActionUpdate,"gateway")
 *     handler internal/server/worker_gateway_probe.go:34-53 —— body 必须
 *             {"kind":"model"}（manager 仅 model，mcp → 400 :52）；:35-38
 *             非管理员/负责人 → 403；kind=model 转 harnessHealth.Probe
 *     → internal/server/harness_health.go:65-91 **异步 202 Accepted**：
 *       {"status":"pending","queued":true,"request_id","expires_at","message"}
 *       回执不在响应里，必须再读 GET /managers/{name}/health
 * - GET /api/v1/managers/{name}/health
 *     route   internal/server/http.go:311  RequireAuthz(ActionGet,"manager",name)
 *     handler internal/server/harness_health.go:44-63 → modelhealth.Report
 *       {"version","runtime","member","configuration","status","reason",
 *        "checked_at","request_id"}（internal/modelhealth/health.go:24-33）
 *       status ∈ ok|failed|unknown；unknown.reason = missing_report（从未探测）/
 *       stale_report / invalid_report / configuration / disabled / unsupported
 *       （health.go:56-86）。「未探测」= unknown/missing_report，绝不渲染成失败。
 * 字段真实性：model-status 不含 provider / 探测时间 / 错误；这些只来自 health
 * report（provider 仍取既有 Manager spec 的 modelProvider，不臆造）。
 *
 * 运行期核对（controller 直拨）：model-status 200
 * {"configured":true,"model":"qwen3.6-27b-fp8"}；GET health 404（该代际未注册
 * 该路由）→ 按「无回执」呈现未探测、不报错；POST gateway-probe kind=model 501
 * {"message":"provider-specific gateway probing is not available; ..."}（该
 * provider 无探测通道）→ 归 error 原样透出；kind=mcp 400、未知 manager 404
 * {"message":"get manager: not found"}（与 writeK8sError 一致）。即：卡可见性由
 * model-status 决定，health/探测缺失各自独立降级。
 */
export class ManagerModelStatus {
  configured: boolean = false;
  model: string = '';
}

export class ManagerModelHealth {
  version: number = 0;
  runtime: string = '';
  member: string = '';
  configuration: string = '';
  status: string = '';
  reason: string = '';
  checkedAt: string = '';
  requestId: string = '';
}

export class ManagerProbeQueued {
  status: string = '';
  queued: boolean = false;
  requestId: string = '';
  expiresAt: string = '';
  message: string = '';
}

// 服务端标准错误体 = {"message":...}（internal/httputil/response.go:10-14）；
// 兼容旧 detail 键 → 错误文案带真实原因（400/403 不吞、不伪造成功）
function upstreamMsgOf(resp: http.HttpResponse): string {
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    return '';
  }
  try {
    const rec: Record<string, Object> | null = objOf(JSON.parse(result) as Object);
    if (rec !== null) {
      const m: string = strOf(rec, 'message', '');
      if (m.length > 0) {
        return m;
      }
      const d: string = strOf(rec, 'detail', '');
      if (d.length > 0) {
        return d;
      }
    }
  } catch (_) {
    // 非 JSON 错误体（网关 HTML 502 / 空 body 404）→ 调用方按状态码处理
    return '';
  }
  return '';
}

function connFail(resp: http.HttpResponse): AtRequestError {
  const msg: string = upstreamMsgOf(resp);
  return new AtRequestError(msg.length > 0
    ? `HTTP ${resp.responseCode}: ${msg}` : `HTTP ${resp.responseCode}`);
}

/** GET /managers/{name}/model-status（只读配置发现；2xx → configured+model）。 */
export async function fetchManagerModelStatus(conn: AtConnection, name: string): Promise<ManagerModelStatus> {
  const path: string = `${AT_CTRL}/managers/${encodeURIComponent(name)}/model-status`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw connFail(resp);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: ManagerModelStatus = new ManagerModelStatus();
  out.configured = boolOf(data, 'configured', false);
  out.model = strOf(data, 'model', '');
  return out;
}

/** GET /managers/{name}/health —— Harness 模型健康回执（Report 原样字段）。 */
export async function fetchManagerModelHealth(conn: AtConnection, name: string): Promise<ManagerModelHealth> {
  const path: string = `${AT_CTRL}/managers/${encodeURIComponent(name)}/health`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw connFail(resp);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: ManagerModelHealth = new ManagerModelHealth();
  out.version = numOf(data, 'version', 0);
  out.runtime = strOf(data, 'runtime', '');
  out.member = strOf(data, 'member', '');
  out.configuration = strOf(data, 'configuration', '');
  out.status = strOf(data, 'status', '');
  out.reason = strOf(data, 'reason', '');
  out.checkedAt = strOf(data, 'checked_at', '');
  out.requestId = strOf(data, 'request_id', '');
  return out;
}

/** POST /managers/{name}/gateway-probe（body 仅 {"kind":"model"}；异步 202 排队）。 */
export async function probeManagerModel(conn: AtConnection, name: string): Promise<ManagerProbeQueued> {
  const path: string = `${AT_CTRL}/managers/${encodeURIComponent(name)}/gateway-probe`;
  const body: Record<string, Object> = {};
  body['kind'] = 'model';
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.POST, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    throw connFail(resp);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: ManagerProbeQueued = new ManagerProbeQueued();
  out.status = strOf(data, 'status', '');
  out.queued = boolOf(data, 'queued', false);
  out.requestId = strOf(data, 'request_id', '');
  out.expiresAt = strOf(data, 'expires_at', '');
  out.message = strOf(data, 'message', '');
  return out;
}

/** 连通性端点错误分类：404/405 = 当前 controller 未注册该路由（旧代际 →
 * 整卡隐藏）；403 = 无权限（卡可见、无探测按钮）；其余（含网络错误 0）= 错误。 */
export function managerConnErrKind(e: Error): 'missing' | 'forbidden' | 'error' {
  const st: number = httpStatusOf(e);
  if (st === 404 || st === 405) {
    return 'missing';
  }
  if (st === 403) {
    return 'forbidden';
  }
  return 'error';
}
