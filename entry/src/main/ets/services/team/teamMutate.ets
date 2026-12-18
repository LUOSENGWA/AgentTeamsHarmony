/*
 * 团队域 · 写操作
 * mutate 统一通道（失败文案 = 归一 HTTP {status}: {detail}）+ 员工/团队/Worker
 * 创建/删除/更新家族 + cleanMcpServers 纯函数。
 */
import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from '../ConnectionService';
import { AtConnection } from '../ConnectionStore';
import { objOf, strOf, strArrOf } from '../JsonUtil';
import { httpDetailOf } from '../HttpErrorText';
import {
  AT_CTRL,
  TeamMutResult,
  ResetPasswordResult,
  RESET_PWD_OK,
  RESET_PWD_INVALID,
  RESET_PWD_FORBIDDEN,
  RESET_PWD_UNAVAILABLE,
  RESET_PWD_FAILED,
  HumanCreatePayload,
  CreateHumanResult,
  TeamPayload,
  WorkerCreatePayload,
  WorkerUpdatePayload,
  McpServerInfo
} from './teamTypes';
import { parseHuman } from './teamParse';
// ── 写操作（CRD 管理）───────────────────────────────────────────────

export async function mutate(conn: AtConnection, path: string, method: http.RequestMethod,
  body: Record<string, Object | null> | null): Promise<TeamMutResult> {
  const out: TeamMutResult = new TeamMutResult();
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest(path, method, body === null ? null : JSON.stringify(body), conn);
  } catch (e) {
    out.failText = e instanceof Error ? e.message : String(e);
    return out;
  }
  if (!okOf(resp)) {
    const detail: string = httpDetailOf(resp);
    out.failText = detail.length > 0 ? `HTTP ${resp.responseCode}: ${detail}` : `HTTP ${resp.responseCode}`;
    return out;
  }
  out.ok = true;
  return out;
}

function humanBody(p: HumanCreatePayload): Record<string, Object> {
  const body: Record<string, Object> = {};
  body['name'] = p.name;
  if (p.displayName.length > 0) {
    body['displayName'] = p.displayName;
  }
  if (p.email.length > 0) {
    body['email'] = p.email;
  }
  body['permissionLevel'] = p.permissionLevel;
  if (p.accessibleTeams.length > 0) {
    body['accessibleTeams'] = p.accessibleTeams.split(',').map((s: string): string => s.trim());
  }
  if (p.accessibleWorkers.length > 0) {
    body['accessibleWorkers'] = p.accessibleWorkers.split(',').map((s: string): string => s.trim());
  }
  if (p.note.length > 0) {
    body['note'] = p.note;
  }
  return body;
}

// 员工入职（Human CR 创建；上游无 UpdateHuman——改权限级别需删除重建；
// initialPassword 仅创建时返回一次，由调用方一次性展示）
export async function createHuman(conn: AtConnection, p: HumanCreatePayload): Promise<CreateHumanResult> {
  const body: Record<string, Object> = humanBody(p);
  const resp: http.HttpResponse =
    await doAtRequest(`${AT_CTRL}/humans`, http.RequestMethod.POST, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    const detail: string = httpDetailOf(resp);
    throw new AtRequestError(detail.length > 0 ? `HTTP ${resp.responseCode}: ${detail}` : `HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: CreateHumanResult = new CreateHumanResult();
  out.base = parseHuman(data);
  out.email = strOf(data, 'email', '');
  out.initialPassword = strOf(data, 'initialPassword', '');
  out.rooms = strArrOf(data, 'rooms');
  return out;
}

export function deleteHuman(conn: AtConnection, name: string): Promise<TeamMutResult> {
  return mutate(conn, `${AT_CTRL}/humans/${encodeURIComponent(name)}`, http.RequestMethod.DELETE, null);
}

// 团队 body（创建/配置同一形状；PUT 部分更新 = 空字段不覆盖，heartbeatEvery 空串 = null 清空）
function teamBody(p: TeamPayload, withName: boolean): Record<string, Object | null> {
  const body: Record<string, Object | null> = {};
  if (withName) {
    body['name'] = p.name;
  }
  if (p.teamName.length > 0) {
    body['teamName'] = p.teamName;
  }
  if (p.description.length > 0) {
    body['description'] = p.description;
  }
  // 团队管理员（#1873）：非空才发 admin: { name }（TeamAdminSpec；App 只发
  // name）。空 = 不发键（不伪造空对象；旧控制器接受该可选字段，PUT 缺省保留现值）
  const adminName: string = p.admin.trim();
  if (adminName.length > 0) {
    const adminBody: Record<string, Object> = {};
    adminBody['name'] = adminName;
    body['admin'] = adminBody;
  }
  // heartbeatEvery：空串发 null（清空/不改语义与 Web 一致）
  body['heartbeatEvery'] = p.heartbeatEvery.length > 0 ? p.heartbeatEvery : null;
  body['peerMentions'] = p.peerMentions;
  if (p.subagentModel.length > 0) {
    body['subagentModel'] = p.subagentModel;
  }
  // humanMembers 仅创建时生效（Web CrdTeamForm 同款限制）
  if (withName && p.humanMembers.length > 0) {
    body['humanMembers'] = p.humanMembers;
  }
  const members: Record<string, Object>[] = [];
  for (const m of p.members) {
    const mb: Record<string, Object> = {};
    mb['name'] = m.name;
    mb['role'] = m.role;
    if (m.model.length > 0) {
      mb['model'] = m.model;
    }
    if (m.soul.length > 0) {
      mb['soul'] = m.soul;
    }
    members.push(mb);
  }
  if (members.length > 0) {
    body['workerMembers'] = members;
  }
  // llmFields 指针语义（*string）：每键原样写入含空串——""=清除团队默认
  // 覆盖，与 model/soul 非空才发不同（Web doCfg 只发 diff 键同款）
  const llmKeys: string[] = Object.keys(p.llmFields);
  for (const k of llmKeys) {
    const v: string = p.llmFields[k] ?? '';
    body[k] = v;
  }
  return body;
}

// 创建团队——workerMembers 必须引用已存在的 Worker CR，且 ≥1
export function createTeam(conn: AtConnection, p: TeamPayload): Promise<TeamMutResult> {
  return mutate(conn, `${AT_CTRL}/teams`, http.RequestMethod.POST, teamBody(p, true));
}

// 新建 Worker（POST /workers；name 必填，runtime/model/soul 非空才发——Web doCreateWorker 同款；
// runtime = 7 值目录透传，本地不白名单——合法性由控制器 ValidRuntime 裁定）
export function createWorker(conn: AtConnection, p: WorkerCreatePayload): Promise<TeamMutResult> {
  const body: Record<string, Object> = {};
  body['name'] = p.name;
  const runtime: string = p.runtime.length > 0 ? p.runtime : 'qwenpaw';
  body['runtime'] = runtime;
  if (p.model.length > 0) {
    body['model'] = p.model;
  }
  if (p.soul.length > 0) {
    body['soul'] = p.soul;
  }
  return mutate(conn, `${AT_CTRL}/workers`, http.RequestMethod.POST, body);
}

// 配置团队（PUT 部分更新；humanMembers 上游不支持）
export function updateTeam(conn: AtConnection, name: string, p: TeamPayload): Promise<TeamMutResult> {
  return mutate(conn, `${AT_CTRL}/teams/${encodeURIComponent(name)}`, http.RequestMethod.PUT, teamBody(p, false));
}

export function deleteTeam(conn: AtConnection, name: string): Promise<TeamMutResult> {
  return mutate(conn, `${AT_CTRL}/teams/${encodeURIComponent(name)}`, http.RequestMethod.DELETE, null);
}

// clean 规则（Web SkillCenter.saveMcp L483-489 同款）：空 name 行丢弃、
// name/url trim、transport 归一（序列化处空串不发键）。纯函数、可镜像自测。
export function cleanMcpServers(draft: McpServerInfo[]): McpServerInfo[] {
  const out: McpServerInfo[] = [];
  for (const m of draft) {
    const nm: string = (m.name ?? '').trim();
    if (nm.length === 0) {
      continue;
    }
    const c: McpServerInfo = new McpServerInfo();
    c.name = nm;
    c.url = (m.url ?? '').trim();
    c.transport = (m.transport ?? '').trim();
    out.push(c);
  }
  return out;
}

// 通用 Worker spec 合并更新（只发非空字段；skills hasSkills=true = 整字段替换）
export function updateWorker(conn: AtConnection, name: string, p: WorkerUpdatePayload): Promise<TeamMutResult> {
  const body: Record<string, Object | null> = {};
  // hasModel=true 原样发（含空串 = 显式清除，StandaloneWorkerModels「留空=跟随
  // 集群默认」= 插件 updateWorkerModel model 键恒发）；默认保持非空才发
  if (p.hasModel || p.model.length > 0) {
    body['model'] = p.model;
  }
  // provider 空串永不下发（列表投影缺基线时避免清空 worker provider）；
  // 子代理模型 hasSubagent=true 时发键：控制器 UpdateWorkerRequest.SubagentModel
  // 是 *string——缺省/null = 保持现值，显式空串 = 清除覆盖（插件
  // updateWorkerModel 同口径，发 null 不会清除）
  if (p.hasProvider && p.provider.length > 0) {
    body['modelProvider'] = p.provider;
  }
  if (p.hasSubagent) {
    body['subagentModel'] = p.subagentModel;
  }
  if (p.soul.length > 0) {
    body['soul'] = p.soul;
  }
  if (p.hasSkills) {
    body['skills'] = p.skills;
  }
  // mcpServers 整字段替换（声明式全量；空数组=清空）。序列化用 Record 而非
  // class 实例：transport 空串不发键（对齐 Web spread `...(m.transport ?
  // { transport } : {})`——JSON.stringify class 实例会把 "" 键带出去）
  if (p.hasMcpServers) {
    const arr: Record<string, Object>[] = [];
    for (const m of p.mcpServers) {
      // arkts-no-untyped-obj-literals：Record 禁带属性对象字面量 → 空字面量+索引赋值
      const item: Record<string, Object> = {};
      item['name'] = m.name;
      item['url'] = m.url;
      if (m.transport.length > 0) {
        item['transport'] = m.transport;
      }
      arr.push(item);
    }
    body['mcpServers'] = arr;
  }
  // env 整块替换（#1306）：hasEnv=true 发键，{} = 清空全部（Web save
  // `{ env: current }` 同语义；不发键 = 不动）
  if (p.hasEnv) {
    body['env'] = p.env;
  }
  // llmFields 指针语义（*string）：每键原样写入含空串——""=清除覆盖，
  // 与 model/soul 非空才发不同（Web LlmTuningPanel 只发 diff 键同款）
  const llmKeys: string[] = Object.keys(p.llmFields);
  for (const k of llmKeys) {
    const v: string = p.llmFields[k] ?? '';
    body[k] = v;
  }
  if (Object.keys(body).length === 0) {
    const r: TeamMutResult = new TeamMutResult();
    r.ok = true;
    return Promise.resolve(r);
  }
  return mutate(conn, `${AT_CTRL}/workers/${encodeURIComponent(name)}`, http.RequestMethod.PUT, body);
}

// ── 重置人员密码────────
// 上游（AgentTeams @325014386）：
//   路由   internal/server/http.go:333
//          `POST /api/v1/humans/{name}/reset-password`（mw.Authenticate，非 RequireAuthz）
//   handler internal/server/human_password_reset.go:29-88 ResetHumanPassword
//          :32-35 RoleAdmin 才放行（否则 403「仅管理员可以重置用户密码」）；
//          :36-39 部署未启用密码重置 → 503；
//          :41-49 body `{"newPassword": "..."}`，rune 数 8–128 且 TrimSpace 非空（否则 400）；
//          :62-64 系统账号/无 Matrix 身份/账号不可重置 → 409；
//          :66-69 聊天服务确认失败 → 502；成功 :87 → 204（无响应体）。
//   L1 身份即 RoleAdmin：internal/auth/matrix_authenticator.go:118-123
//          （Human permissionLevel 1 的 Matrix token 解析为 RoleAdmin）。
//   错误体 internal/httputil/response.go:12-14 `{"message": "..."}`。
// 路径用 /controller 前缀：本地分发 catch-all 只放行 matrix/controller（AtLocalDispatch:428），
// 与 humans 域既有通道（AtHumanFiles、crdCore 走 AT_CTRL 的写族）同源；旧控制器无此路由
// → 404/405 → 归一 unavailable（调用方隐藏入口、不报错）。
// 本进程探测结论（一旦 404/405 视为老控制器）：避免每次打开人员页都逐行探测。
let resetPwdUnsupported: boolean = false;

export function passwordResetUnsupported(): boolean {
  return resetPwdUnsupported;
}

// 错误体文案（上游 {"message"}；兼容 detail 形态）——400/403/409/5xx 诚实透出用
function resetPwdErrorText(resp: http.HttpResponse): string {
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
    // 非 JSON 错误体（网关 HTML / 空 body）：无文案可取，由调用方按状态码兜底
    return '';
  }
}

export async function resetHumanPassword(conn: AtConnection, name: string,
  newPassword: string): Promise<ResetPasswordResult> {
  const out: ResetPasswordResult = new ResetPasswordResult();
  const body: Record<string, Object> = {};
  body['newPassword'] = newPassword;
  const path: string = `/controller/api/v1/humans/${encodeURIComponent(name)}/reset-password`;
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest(path, http.RequestMethod.POST, JSON.stringify(body), conn);
  } catch (e) {
    out.state = RESET_PWD_FAILED;
    out.message = e instanceof Error ? e.message : String(e);
    return out;
  }
  const code: number = resp.responseCode;
  if (code === 204 || code === 200) {
    out.state = RESET_PWD_OK;
    return out;
  }
  if (code === 400) {
    out.state = RESET_PWD_INVALID;
    out.message = resetPwdErrorText(resp);
    return out;
  }
  if (code === 403) {
    out.state = RESET_PWD_FORBIDDEN;
    out.message = resetPwdErrorText(resp);
    return out;
  }
  if (code === 404 || code === 405) {
    resetPwdUnsupported = true;
    out.state = RESET_PWD_UNAVAILABLE;
    return out;
  }
  out.state = RESET_PWD_FAILED;
  out.message = resetPwdErrorText(resp);
  return out;
}
