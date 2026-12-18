// AtLocalDispatch.ets —— 本地插件统一路由（build_router 装配序移植）
//
// 去掉 QwenPaw 实例后，应用服务层的 doAtRequest 路径在此分发到各本地模块，
// 语义与插件 FastAPI 路由表一一对应（含注册顺序：固定端点先于 catch-all）：
//   status → teams → config → gateway → matrix → kb → live → approval(catch-all)。
// 路径语义对齐 Starlette：{path:path} 捕获先做百分号解码，query 串保持编码原样
// 透传（各 handler 内按参数名解码取值，等价 FastAPI Query 的 form-decode）。
// 未命中固定端点的 {target}/{path...} 走 catch-all 代理（matrix / controller / api，
// 其余 target 400——与插件 unknown proxy target 口径一致）。`/api/...` 是 Controller
// 面的直写前缀别名（见文件末尾 catch-all 注释）。
//
// 未移植（无移动端消费方，诚实 501）：
//   /teams/rooms（历史对照端点，现役 /teams/sync）
//   /events（SSE——本地客户端改走 SyncEngine 事件总线）
//   /debug/dial-stats（dial-gate 计数是插件进程侧概念）
//   /approval/list、/approval/set（移动端经 Controller API 直读写审批）

import { http } from '@kit.NetworkKit';
import { AtConnection } from '../ConnectionStore';
import {
  AtResp,
  errorResp,
  dialMatrix,
  dialController,
  queryParam
} from './AtLocalCore';
import {
  handleHealth,
  handleDebugTasks,
  handleProjectsWorkflow,
  handleSglangLoads,
  handleSglangModels
} from './AtLocalOps';
import {
  handleTeamsSync,
  handleTeamsStructure,
  handleWorkflowEvents,
  handleArtifacts
} from './AtLocalTeams';
import {
  handleGetConfig,
  handleAuthStatus,
  handlePutConfig,
  handleLogin,
  handleExport,
  handleImport,
  handleConfigTest,
  handleVerifyHigress,
  handleVerifyController
} from './AtLocalConfig';
import {
  handleGatewayRoutesList,
  handleGatewayProvidersList,
  handleGatewayRoutesCreate,
  handleGatewayProvidersCreate,
  handleGatewayRouteUpdate,
  handleGatewayRouteDelete,
  handleGatewayProviderUpdate,
  handleGatewayProviderDelete
} from './AtLocalGateway';
import {
  handleMatrixUpload,
  handleDockerLogs,
  handleDm,
  handleMemberMessages,
  handleMarkRead,
  handleMatrixSearch,
  handleMediaDownload,
  handleMediaProxy,
  handleNotify
} from './AtLocalMatrix';
import {
  handleSelfcheck
} from './AtLocalSelfcheck';
import {
  handleKbAgents,
  handleKbTree,
  handleKbLs,
  handleKbFile,
  handleKbFilesBatch,
  handleKbGraph,
  handleKbSearch,
  handleKbGraphMerged
} from './AtLocalKb';
import {
  handleRoomMentions,
  handleRoomApprovals,
  handleHostBridgeStatus
} from './AtLocalLive';
import {
  handleTeamFiles,
  handleTeamFile
} from './AtLocalTeamFiles';
import {
  handleAttentionGet,
  handleAttentionAnswer
} from './AtLocalAttention';
import { t } from '../I18n';

// catch-all 代理读超时（插件 _PROXY_TIMEOUT read=6.0s）
const PROXY_READ_MS: number = 6000;

// ---------- 路径 / query 工具 ----------

// Starlette {path:path} 语义：捕获值是百分号解码后的
function safeDecode(s: string): string {
  try {
    return decodeURIComponent(s);
  } catch (e) {
    return s;
  }
}

// query 取值（首个同名参数；无 = 空串）
function queryInt(query: string, key: string, dflt: number): number {
  const raw: string = queryParam(query, key);
  if (raw.length === 0) {
    return dflt;
  }
  const n: number = Number.parseInt(raw, 10);
  return isNaN(n) ? dflt : n;
}

function queryBool(query: string, key: string): boolean {
  const raw: string = queryParam(query, key).toLowerCase();
  return raw === '1' || raw === 'true' || raw === 'yes' || raw === 'on';
}

function notAllowed(): AtResp {
  return errorResp(405, 'Method Not Allowed');
}

// catch-all 放行方法（插件 api_route methods 列表）
function proxyMethodAllowed(method: http.RequestMethod): boolean {
  return method === http.RequestMethod.GET || method === http.RequestMethod.POST ||
    method === http.RequestMethod.PUT || method === http.RequestMethod.PATCH ||
    method === http.RequestMethod.DELETE;
}

// ---------- 统一入口 ----------

// 分发一个插件代理路径请求（pathWithQuery 以 / 开头，query 保持编码）。
// body = JSON 文本（可空）；rawBody = multipart 等原始字节（与 contentType 成对）；
// binary = true 时二进制响应保留字节（媒体下载/技能包下载）。
export async function dispatchAtRequest(pathWithQuery: string, method: http.RequestMethod,
  body: string | null, rawBody: ArrayBuffer | null, contentType: string | null,
  binary: boolean, conn: AtConnection,
  headers: Record<string, string> | null = null): Promise<AtResp> {
  const qIdx: number = pathWithQuery.indexOf('?');
  const pathPart: string = qIdx >= 0 ? pathWithQuery.slice(0, qIdx) : pathWithQuery;
  const query: string = qIdx >= 0 ? pathWithQuery.slice(qIdx + 1) : '';
  const norm: string = pathPart.startsWith('/') ? pathPart : `/${pathPart}`;
  const path: string = safeDecode(norm);
  const segs: string[] = path.split('/');
  const n: number = segs.length;
  const b: string = body !== null ? body : '';

  // ── status 域 ────────────────────────────────────────────────
  if (n === 2) {
    if (segs[1] === 'health') {
      return method === http.RequestMethod.GET ? handleHealth() : notAllowed();
    }
    if (segs[1] === 'projects-workflow') {
      if (method !== http.RequestMethod.GET) {
        return notAllowed();
      }
      return handleProjectsWorkflow(conn, queryInt(query, 'refresh', 0) >= 1);
    }
  }
  if (n === 3 && segs[1] === 'debug' && segs[2] === 'tasks') {
    return method === http.RequestMethod.GET ? handleDebugTasks() : notAllowed();
  }
  if (n === 3 && segs[1] === 'sglang') {
    if (segs[2] === 'loads') {
      return method === http.RequestMethod.GET ? handleSglangLoads(conn) : notAllowed();
    }
    if (segs[2] === 'models') {
      return method === http.RequestMethod.GET ? handleSglangModels(conn) : notAllowed();
    }
  }

  // ── teams 域 ─────────────────────────────────────────────────
  if (n === 3 && segs[1] === 'teams' && segs[2] === 'sync') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    return handleTeamsSync(conn, queryBool(query, 'force'));
  }
  if (n === 3 && segs[1] === 'workflow' && segs[2] === 'events') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    return handleWorkflowEvents(conn, queryBool(query, 'force'));
  }
  if (n === 2 && segs[1] === 'artifacts') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    return handleArtifacts(conn, queryBool(query, 'force'));
  }
  if (n === 3 && segs[1] === 'teams' && segs[2] === 'structure') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    return handleTeamsStructure(conn, queryBool(query, 'force'));
  }

  // ── config 域 ────────────────────────────────────────────────
  if (n === 2 && segs[1] === 'config') {
    if (method === http.RequestMethod.GET) {
      return handleGetConfig();
    }
    if (method === http.RequestMethod.PUT) {
      return handlePutConfig(b);
    }
    return notAllowed();
  }
  if (n === 2 && segs[1] === 'auth-status') {
    return method === http.RequestMethod.GET ? handleAuthStatus() : notAllowed();
  }
    if (n === 3 && segs[1] === 'config' && segs[2] === 'export') {
    // 导出密码经私有 header X-AT-Export-Password 传入（仅进程内本地派发；v4 自包含密文信封）
    return method === http.RequestMethod.GET ? handleExport(headers) : notAllowed();
  }
  if (n === 3 && segs[1] === 'config' && segs[2] === 'import') {
    return method === http.RequestMethod.POST ? handleImport(b, headers) : notAllowed();
  }
  if (n === 3 && segs[1] === 'config' && segs[2] === 'test') {
    return method === http.RequestMethod.POST ? handleConfigTest(b) : notAllowed();
  }
  if (n === 3 && segs[1] === 'config' && segs[2] === 'verify-higress') {
    return method === http.RequestMethod.POST ? handleVerifyHigress(b) : notAllowed();
  }
  if (n === 3 && segs[1] === 'config' && segs[2] === 'verify-controller') {
    return method === http.RequestMethod.POST ? handleVerifyController(b) : notAllowed();
  }

  // ── gateway 域 ───────────────────────────────────────────────
  if (n === 3 && segs[1] === 'gateway' && segs[2] === 'ai-routes') {
    if (method === http.RequestMethod.GET) {
      return handleGatewayRoutesList(conn);
    }
    if (method === http.RequestMethod.POST) {
      return handleGatewayRoutesCreate(conn, b);
    }
    return notAllowed();
  }
  if (n === 3 && segs[1] === 'gateway' && segs[2] === 'ai-providers') {
    if (method === http.RequestMethod.GET) {
      return handleGatewayProvidersList(conn);
    }
    if (method === http.RequestMethod.POST) {
      return handleGatewayProvidersCreate(conn, b);
    }
    return notAllowed();
  }
  if (n === 4 && segs[1] === 'gateway' && segs[2] === 'ai-routes') {
    if (method === http.RequestMethod.PUT) {
      return handleGatewayRouteUpdate(conn, segs[3], b);
    }
    if (method === http.RequestMethod.DELETE) {
      return handleGatewayRouteDelete(conn, segs[3]);
    }
    return notAllowed();
  }
  if (n === 4 && segs[1] === 'gateway' && segs[2] === 'ai-providers') {
    if (method === http.RequestMethod.PUT) {
      return handleGatewayProviderUpdate(conn, segs[3], b);
    }
    if (method === http.RequestMethod.DELETE) {
      return handleGatewayProviderDelete(conn, segs[3]);
    }
    return notAllowed();
  }

  // ── matrix 域 ────────────────────────────────────────────────
  if (n === 3 && segs[1] === 'teams' && segs[2] === 'rooms') {
    return errorResp(501, t($r('app.string.at_disp_teams_rooms_unported')));
  }
  if (n === 3 && segs[1] === 'matrix' && segs[2] === 'upload') {
    if (method !== http.RequestMethod.POST) {
      return notAllowed();
    }
    return handleMatrixUpload(conn, rawBody, contentType !== null ? contentType : '');
  }
  if (n === 3 && segs[1] === 'docker-logs') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    return handleDockerLogs(conn, segs[2], query);
  }
  if (n === 2 && segs[1] === 'dm') {
    return method === http.RequestMethod.POST ? handleDm(conn, b) : notAllowed();
  }
  if (n === 4 && segs[1] === 'matrix' && segs[2] === 'member' && segs[3] === 'messages') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    return handleMemberMessages(conn, queryParam(query, 'roomId'), queryParam(query, 'sender'),
      queryInt(query, 'limit', 5), queryInt(query, 'maxPages', 6));
  }
  if (n === 2 && segs[1] === 'events') {
    return errorResp(501, t($r('app.string.at_disp_events_unported')));
  }
  if (n === 2 && segs[1] === 'notify') {
    return method === http.RequestMethod.POST ? handleNotify() : notAllowed();
  }
  if (n === 3 && segs[1] === 'matrix' && segs[2] === 'mark-read') {
    return method === http.RequestMethod.POST ? handleMarkRead(conn, b) : notAllowed();
  }
  if (n === 3 && segs[1] === 'matrix' && segs[2] === 'search') {
    return method === http.RequestMethod.POST ? handleMatrixSearch(conn, b) : notAllowed();
  }
  if (n === 2 && segs[1] === 'login') {
    return method === http.RequestMethod.POST ? handleLogin(b) : notAllowed();
  }
  if (n === 3 && segs[1] === 'selfcheck') {
    return method === http.RequestMethod.POST ? handleSelfcheck(conn, segs[2]) : notAllowed();
  }
  if (n === 3 && segs[1] === 'media' && segs[2] === 'proxy') {
    return method === http.RequestMethod.GET ? handleMediaProxy(conn, query) : notAllowed();
  }
  if (n >= 4 && segs[1] === 'media') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    const mediaId: string = segs.slice(3).join('/');
    return handleMediaDownload(conn, segs[2], mediaId);
  }

  // ── kb 域（字面路由先于 /kb/{agent}/{sub} 泛段）────────────────
  if (n === 3 && segs[1] === 'kb' && segs[2] === 'agents') {
    return method === http.RequestMethod.GET ? handleKbAgents(conn) : notAllowed();
  }
  if (n === 3 && segs[1] === 'kb' && segs[2] === 'search') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    return handleKbSearch(conn, queryParam(query, 'q'), queryParam(query, 'agents'));
  }
  if (n === 4 && segs[1] === 'kb' && segs[2] === 'graph' && segs[3] === 'merged') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    return handleKbGraphMerged(conn, queryParam(query, 'agents'));
  }
  if (n === 4 && segs[1] === 'kb') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    const agent: string = segs[2];
    const sub: string = segs[3];
    if (sub === 'tree') {
      return handleKbTree(conn, agent);
    }
    if (sub === 'file') {
      return handleKbFile(conn, agent, queryParam(query, 'path'));
    }
    if (sub === 'files-batch') {
      return handleKbFilesBatch(conn, agent, queryParam(query, 'paths'));
    }
    if (sub === 'ls') {
      return handleKbLs(conn, agent, queryParam(query, 'dir'));
    }
    if (sub === 'graph') {
      return handleKbGraph(conn, agent);
    }
    // 其余 /kb/{agent}/{未知} 落到 catch-all（target=kb → 400，与插件一致）
  }

  // ── team-files 域（聊天引用工作区文件；KB 同源通道）────────────
  if (n === 2 && segs[1] === 'team-files') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    return handleTeamFiles(conn, queryParam(query, 'team'), queryParam(query, 'prefix'));
  }
  if (n === 2 && segs[1] === 'team-file') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    return handleTeamFile(conn, queryParam(query, 'team'), queryParam(query, 'key'));
  }

  // ── live 域 ──────────────────────────────────────────────────
  if (n === 2 && segs[1] === 'room-mentions') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    return handleRoomMentions(conn, queryInt(query, 'limit', 30));
  }
  if (n === 2 && segs[1] === 'room-approvals') {
    if (method !== http.RequestMethod.GET) {
      return notAllowed();
    }
    return handleRoomApprovals(conn, queryInt(query, 'limit', 30));
  }
  if (n === 3 && segs[1] === 'host-bridge' && segs[2] === 'status') {
    return method === http.RequestMethod.GET ? handleHostBridgeStatus() : notAllowed();
  }

  // ── approval 域固定端点（移动端无消费方，诚实 501）──────────────
  if (n === 3 && segs[1] === 'debug' && segs[2] === 'dial-stats') {
    return errorResp(501, t($r('app.string.at_disp_dial_stats_unported')));
  }
  if (n === 3 && segs[1] === 'approval' && segs[2] === 'list') {
    return errorResp(501, t($r('app.string.at_disp_approval_list_unported')));
  }
  if (n === 3 && segs[1] === 'approval' && segs[2] === 'set') {
    return errorResp(501, t($r('app.string.at_disp_approval_set_unported')));
  }

  // ── attention 域（决策聚合 + 人类身份答回；固定路径必须排在 catch-all 前，
  //    对齐插件 build_router 装配序）────────────────────────────────
  if (n === 2 && segs[1] === 'attention') {
    return method === http.RequestMethod.GET ? handleAttentionGet(conn, query) : notAllowed();
  }
  if (n === 3 && segs[1] === 'attention' && segs[2] === 'answer') {
    return method === http.RequestMethod.POST ? handleAttentionAnswer(conn, b) : notAllowed();
  }

  // ── catch-all /{target}/{path:path}（装配序最后）────────────────
  // Controller 面有两种等价前缀，必须都放行（历史缺陷：多处调用从
  // `/controller/api/v1/...` 直写到 `/api/v1/...`，但分发器只认 `/controller`，
  // 导致团队域 fetchAdminList/写操作、审计团队候选、网关路由、版本号等全部本地 400）：
  //   `/controller/api/...` → 删掉 controller 段后交 dialController（既有通道）
  //   `/api/...`            → 原样交 dialController（其要求 path 以 `api/` 开头，
  //                           AtLocalCore.ets dialController 的路径守卫；这是统一入口
  //                           Core≥1.2.8 的上游路径形态，controller 请求 =
  //                           `<entry>/api/v1/...`）
  // 鉴权（controllerTokenPlan / 显式 Authorization）、超时、地址故障切换全部沿用
  // dialController，本别名只补前缀、不改其余语义。
  const target: string = n >= 2 ? segs[1] : '';
  if (target === 'matrix' || target === 'controller' || target === 'api') {
    if (!proxyMethodAllowed(method)) {
      return notAllowed();
    }
    const rest: string = n > 2 ? segs.slice(2).join('/') : '';
    if (target === 'matrix') {
      return dialMatrix(conn, rest, query, method, body, rawBody, contentType, binary, PROXY_READ_MS);
    }
    // /api 别名：把 api/ 前缀补回去（segs 已剥掉首斜杠与 target 段，避免双斜杠）
    const ctlRest: string = target === 'api'
      ? (rest.length > 0 ? `api/${rest}` : 'api/') : rest;
    return dialController(conn, ctlRest, query, method, body, rawBody, contentType, binary,
      PROXY_READ_MS, headers);
  }
  return errorResp(400, 'unknown proxy target (matrix/controller)');
}
