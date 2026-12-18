/*
 * 模型网关（Models）数据层 —— 对齐 Web ModelsTab.tsx / GatewayCreateModals.tsx / api.ts 契约：
 *   - 统一入口形态（= Higress 网关入口）：Controller 网关 API 全量面（Matrix 身份，L1 可编辑）——
 *     GET/POST /api/v1/gateway/ai/{providers|routes}、PUT/DELETE .../{name}；响应 = Console 同形状
 *     （providers 的 tokens 服务端打码为 tokenCount）；401/403 = 未登录/非 L1；旧控制器缺端点回退只读目录。
 *     （统一入口部署下 Higress Console 只在容器内网，不能直连，故不再走 Console 透传面）
 *   - 分地址形态：GET /gateway/ai-routes、/gateway/ai-providers  Console 透传面（读写；available=false = 无 Console 会话）；
 *     写操作 POST/PUT/DELETE /gateway/ai-routes{,/{name}}、/gateway/ai-providers{,/{name}}（仅 Console 面）
 *   - GET /controller/api/v1/gateway/ai-routes        Controller 只读目录（404 = 版本过旧，403 = 非 L1）
 * 源解析：统一入口 → Controller 网关 API（full=true）→ 回退只读目录；分地址 → Console 双路优先 →
 * 只读目录回退（旧行为不变）；再失败按 401/403/404/5xx 分型给提示（页面侧按 code 取文案）。
 */

import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from './ConnectionService';
import { AtConnection, isUnifiedEntry } from './ConnectionStore';
import { objOf, strOf, numOf, boolOf, strArrOf } from './JsonUtil';

export class GatewayUpstream {
  provider: string = '';
  weight: number = 0;
  mapping: Record<string, string> = {};
}

export class GatewayPredicate {
  matchType: string = 'EQUAL';
  matchValue: string = '';
}

// AI 路由行（console 全字段；controller 目录源只有 name/upstreams/allowedConsumers）
export class GatewayRouteRow {
  name: string = '';
  upstreams: GatewayUpstream[] = [];
  predicates: GatewayPredicate[] = [];
  allowedConsumers: string[] = [];
  // 认证态（Console 记录 authConfig 解析；字段缺失默认 enabled=true，
  // 对齐 Web RouteEditSource 预填 `authConfig?.enabled ?? true`）
  authEnabled: boolean = true;
  // 凭据类型含 key-auth（编辑预填 keyAuth 勾选态用）
  keyAuth: boolean = false;
  // 路径预填值（pathPredicate.matchValue 解析；字段缺失默认 '/'，
  // 对齐 Web RouteEditSource 预填 `initial.pathPredicate?.matchValue || "/"`）
  pathValue: string = '/';
}

// LLM Provider 行（rawConfigs 里取 openaiCustomUrl / pathPrefix / modelMapping 供编辑预填）
export class GatewayProviderRow {
  name: string = '';
  type: string = 'openai';
  protocol: string = 'openai/v1';
  tokens: string[] = [];
  failoverEnabled: boolean = false;
  healthCheckModel: string = '';
  baseUrl: string = '';
  pathPrefix: string = '';
  mapping: Record<string, string> = {};
}

// 源解析结果：source = console / controller / none；full = 全量可写（Console 面，或统一入口下
// Controller 网关 API 全量面）；none 时 code = perm(401/403) / old_version(404/405) / server(5xx)
export class GatewayLoadResult {
  source: string = 'none';
  noteCode: string = '';
  full: boolean = false;
  routes: GatewayRouteRow[] = [];
  providers: GatewayProviderRow[] = [];
}

export class GatewayMutationResult {
  ok: boolean = false;
  // 后端错误文案（detail → reason 优先级，与 Web toast 一致）；空 = 页面用操作级兜底
  failText: string = '';
}

function parseUpstream(item: Object): GatewayUpstream | null {
  const rec: Record<string, Object> | null = objOf(item);
  if (rec === null) {
    return null;
  }
  const u: GatewayUpstream = new GatewayUpstream();
  u.provider = strOf(rec, 'provider', '');
  u.weight = numOf(rec, 'weight', 0);
  const rawMapping: Record<string, Object> | null = objOf(rec['modelMapping']);
  if (rawMapping !== null) {
    for (const k of Object.keys(rawMapping)) {
      const v: Object = rawMapping[k];
      if (typeof v === 'string') {
        u.mapping[k] = v as string;
      }
    }
  }
  return u;
}

function parsePredicates(rec: Record<string, Object>): GatewayPredicate[] {
  const out: GatewayPredicate[] = [];
  const v: Object = rec['modelPredicates'];
  if (Array.isArray(v)) {
    for (const item of v as Object[]) {
      const r: Record<string, Object> | null = objOf(item);
      if (r === null) {
        continue;
      }
      const p: GatewayPredicate = new GatewayPredicate();
      p.matchType = strOf(r, 'matchType', 'EQUAL');
      p.matchValue = strOf(r, 'matchValue', '');
      if (p.matchValue.length > 0) {
        out.push(p);
      }
    }
  }
  return out;
}

function parseRouteRow(item: Object): GatewayRouteRow | null {
  const rec: Record<string, Object> | null = objOf(item);
  if (rec === null) {
    return null;
  }
  const row: GatewayRouteRow = new GatewayRouteRow();
  row.name = strOf(rec, 'name', '');
  const pathPred: Record<string, Object> | null = objOf(rec['pathPredicate']);
  row.pathValue = pathPred !== null ? strOf(pathPred, 'matchValue', '/') : '/';
  const rawUp: Object = rec['upstreams'];
  if (Array.isArray(rawUp)) {
    for (const item2 of rawUp as Object[]) {
      const u: GatewayUpstream | null = parseUpstream(item2);
      if (u !== null) {
        row.upstreams.push(u);
      }
    }
  }
  row.predicates = parsePredicates(rec);
  row.allowedConsumers = strArrOf(rec, 'allowedConsumers');
  // authConfig 仅 Console 源有；controller 只读目录源无该字段 →
  // enabled 缺省 true（Web 预填 `?.enabled ?? true` 同款）
  const authCfg: Record<string, Object> | null = objOf(rec['authConfig']);
  if (authCfg === null) {
    row.authEnabled = true;
    row.keyAuth = false;
  } else {
    row.authEnabled = boolOf(authCfg, 'enabled', true);
    row.keyAuth = strArrOf(authCfg, 'allowedCredentialTypes').indexOf('key-auth') >= 0;
  }
  return row;
}

function parseMappingRecord(raw: Record<string, Object> | null): Record<string, string> {
  const out: Record<string, string> = {};
  if (raw !== null) {
    for (const k of Object.keys(raw)) {
      const v: Object = raw[k];
      if (typeof v === 'string') {
        out[k] = v as string;
      }
    }
  }
  return out;
}

function parseProviderRow(item: Object): GatewayProviderRow | null {
  const rec: Record<string, Object> | null = objOf(item);
  if (rec === null) {
    return null;
  }
  const row: GatewayProviderRow = new GatewayProviderRow();
  row.name = strOf(rec, 'name', '');
  row.type = strOf(rec, 'type', 'openai');
  row.protocol = strOf(rec, 'protocol', 'openai/v1');
  row.tokens = strArrOf(rec, 'tokens');
  const fo: Record<string, Object> | null = objOf(rec['tokenFailoverConfig']);
  if (fo !== null) {
    row.failoverEnabled = boolOf(fo, 'enabled', false);
    row.healthCheckModel = strOf(fo, 'healthCheckModel', '');
  }
  const rawCfg: Record<string, Object> | null = objOf(rec['rawConfigs']);
  if (rawCfg !== null) {
    row.baseUrl = strOf(rawCfg, 'openaiCustomUrl', '');
    row.pathPrefix = strOf(rawCfg, 'pathPrefix', '');
    row.mapping = parseMappingRecord(objOf(rawCfg['modelMapping']));
  }
  return row;
}

// Web extractGatewayLists 解包：data 为数组直接用；对象先看内层 "data" 键，再按 .routes / .providers 取
function extractList(data: Object | null, kind: string): Object[] {
  if (data === null) {
    return [];
  }
  if (Array.isArray(data)) {
    return data as Object[];
  }
  const rec: Record<string, Object> | null = objOf(data);
  if (rec === null) {
    return [];
  }
  const inner: Object = rec['data'];
  if (Array.isArray(inner)) {
    return inner as Object[];
  }
  const innerRec: Record<string, Object> | null = objOf(inner);
  if (innerRec !== null) {
    const innerList: Object = innerRec[kind];
    if (Array.isArray(innerList)) {
      return innerList as Object[];
    }
    return [];
  }
  const top: Object = rec[kind];
  if (Array.isArray(top)) {
    return top as Object[];
  }
  return [];
}

class GatewayListRaw {
  available: boolean = false;
  data: Object | null = null;
}

async function fetchListRaw(conn: AtConnection, path: string): Promise<GatewayListRaw> {
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const body: Record<string, Object> = jsonOf(resp);
  const out: GatewayListRaw = new GatewayListRaw();
  out.available = boolOf(body, 'available', false);
  const d: Object = body['data'];
  out.data = d === undefined || d === null ? null : d;
  return out;
}

// 追加解析 routes / providers 列表（全量面响应 = Console 同形状；extractList 兼容数组/{data}/顶层键）
function appendGatewayRows(result: GatewayLoadResult, routesBody: Object | null,
  providersBody: Object | null): void {
  for (const item of extractList(routesBody, 'routes')) {
    const row: GatewayRouteRow | null = parseRouteRow(item);
    if (row !== null) {
      result.routes.push(row);
    }
  }
  for (const item of extractList(providersBody, 'providers')) {
    const row: GatewayProviderRow | null = parseProviderRow(item);
    if (row !== null) {
      result.providers.push(row);
    }
  }
}

// Controller 网关面取数：
// - fullOnly=true（统一入口）：GET /api/v1/gateway/ai/{routes,providers} 全量（Controller 网关 API；
//   响应 = Console 同形状）；401/403 → perm；任一路 404/405/501（旧控制器缺网关管理端点）→ 回退只读目录；
// - 分地址回退：只取只读目录 GET /api/v1/gateway/ai-routes（source=controller, full=false）。
async function fetchGatewayViaController(result: GatewayLoadResult, conn: AtConnection,
  fullOnly: boolean): Promise<void> {
  if (fullOnly) {
    try {
      const routesResp: http.HttpResponse =
        await doAtRequest('/api/v1/gateway/ai/routes', http.RequestMethod.GET, null, conn);
      const providersResp: http.HttpResponse =
        await doAtRequest('/api/v1/gateway/ai/providers', http.RequestMethod.GET, null, conn);
      if (okOf(routesResp) && okOf(providersResp)) {
        result.source = 'controller';
        result.full = true;
        appendGatewayRows(result, jsonOf(routesResp), jsonOf(providersResp));
        return;
      }
      const rc: number = routesResp.responseCode;
      const pc: number = providersResp.responseCode;
      if (rc === 401 || rc === 403 || pc === 401 || pc === 403) {
        result.noteCode = 'perm';
        return;
      }
      const oldRoute: boolean = rc === 404 || rc === 405 || rc === 501;
      const oldProv: boolean = pc === 404 || pc === 405 || pc === 501;
      if (!oldRoute && !oldProv) {
        result.noteCode = 'server';
        return;
      }
      // 旧控制器（缺网关管理端点）→ 回退只读目录（下方）
    } catch (e) {
      result.noteCode = 'server';
      return;
    }
  }
  try {
    const resp: http.HttpResponse = await doAtRequest('/api/v1/gateway/ai-routes', http.RequestMethod.GET, null, conn);
    if (resp.responseCode === 401 || resp.responseCode === 403) {
      result.noteCode = 'perm';
      return;
    }
    if (resp.responseCode === 404 || resp.responseCode === 405) {
      result.noteCode = 'old_version';
      return;
    }
    if (!okOf(resp)) {
      result.noteCode = resp.responseCode >= 500 ? 'server' : 'old_version';
      return;
    }
    result.source = 'controller';
    result.full = false;
    appendGatewayRows(result, jsonOf(resp), null);
  } catch (e) {
    result.noteCode = 'server';
  }
}

// 主取数：统一入口 → Controller 网关 API 全量；分地址 → Console 双路优先 → Controller 只读目录 → none
export async function fetchGateway(conn: AtConnection): Promise<GatewayLoadResult> {
  const result: GatewayLoadResult = new GatewayLoadResult();
  if (isUnifiedEntry(conn)) {
    await fetchGatewayViaController(result, conn, true);
    return result;
  }
  try {
    const routesRaw = await fetchListRaw(conn, '/gateway/ai-routes');
    const providersRaw = await fetchListRaw(conn, '/gateway/ai-providers');
    if (routesRaw.available && providersRaw.available) {
      result.source = 'console';
      result.full = true;
      appendGatewayRows(result, routesRaw.data, providersRaw.data);
      return result;
    }
  } catch (e) {
    // console 面失败（网络/无会话）→ 回退 controller 目录（与 Web 一致）
  }
  await fetchGatewayViaController(result, conn, false);
  return result;
}

export class ProviderPayload {
  name: string = '';
  type: string = 'openai';
  protocol: string = 'openai/v1';
  tokens: string[] = [];
  baseUrl: string = '';
  pathPrefix: string = '';
  mapping: Record<string, string> = {};
  failover: boolean = false;
  healthCheckModel: string = '';
}

// 提供商 body 构造 1:1 对齐 Web ProviderCreateModal：tokens 非空才带；pathPrefix 非 /v1 才进 rawConfigs
function providerBody(payload: ProviderPayload, editing: boolean): Record<string, Object> {
  const body: Record<string, Object> = {};
  body['type'] = payload.type;
  body['protocol'] = payload.protocol;
  if (!editing) {
    body['name'] = payload.name;
  }
  if (payload.tokens.length > 0) {
    body['tokens'] = payload.tokens;
  }
  if (payload.failover) {
    const fo: Record<string, Object> = {};
    fo['enabled'] = true;
    fo['failureThreshold'] = 3;
    fo['successThreshold'] = 2;
    fo['healthCheckInterval'] = 3;
    if (payload.healthCheckModel.length > 0) {
      fo['healthCheckModel'] = payload.healthCheckModel;
    }
    body['tokenFailoverConfig'] = fo;
  }
  const rawCfg: Record<string, Object> = {};
  if (payload.baseUrl.trim().length > 0) {
    rawCfg['openaiCustomUrl'] = payload.baseUrl.trim();
  }
  const pp: string = payload.pathPrefix.trim();
  if (pp.length > 0 && pp !== '/v1') {
    rawCfg['pathPrefix'] = pp;
  }
  if (Object.keys(payload.mapping).length > 0) {
    rawCfg['modelMapping'] = payload.mapping;
  }
  if (Object.keys(rawCfg).length > 0) {
    body['rawConfigs'] = rawCfg;
  }
  return body;
}

// 模型网关写路径：统一入口 → Controller 网关 API（/api/v1/gateway/ai/<resource>[/{name}]，
// Matrix 身份，L1 可写）；分地址 → 旧 Console 透传面（/gateway/ai-<...>，Console 会话）。
// kind = 'providers' | 'routes'；name 空 = 集合（POST），非空 = 单资源（PUT/DELETE）。
function gatewayWritePath(conn: AtConnection, kind: string, name: string): string {
  if (isUnifiedEntry(conn)) {
    return name.length > 0
      ? `/api/v1/gateway/ai/${kind}/${encodeURIComponent(name)}`
      : `/api/v1/gateway/ai/${kind}`;
  }
  const consoleKind: string = kind === 'providers' ? 'ai-providers' : 'ai-routes';
  return name.length > 0
    ? `/gateway/${consoleKind}/${encodeURIComponent(name)}`
    : `/gateway/${consoleKind}`;
}

async function runMutation(conn: AtConnection, path: string, method: http.RequestMethod,
  body: Record<string, Object> | null): Promise<GatewayMutationResult> {
  const out: GatewayMutationResult = new GatewayMutationResult();
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest(path, method, body === null ? null : JSON.stringify(body), conn);
  } catch (e) {
    out.failText = e instanceof Error ? e.message : String(e);
    return out;
  }
  if (!okOf(resp)) {
    out.failText = `HTTP ${resp.responseCode}`;
    // 统一入口 Controller 网关 API 错误体 = {"message":"..."}；旧 Console 透传失败体 = {detail}/{reason}
    try {
      const errBody: Record<string, Object> = jsonOf(resp);
      const msg: string = strOf(errBody, 'message', '');
      const det: string = strOf(errBody, 'detail', '');
      if (msg.length > 0) {
        out.failText = msg;
      } else if (det.length > 0) {
        out.failText = det;
      }
    } catch (e) {
      // 错误体非 JSON → 保留 HTTP 状态码文案
    }
    return out;
  }
  try {
    const body2: Record<string, Object> = jsonOf(resp);
    if (!boolOf(body2, 'available', true)) {
      out.failText = strOf(body2, 'detail', '') ;
      if (out.failText.length === 0) {
        out.failText = strOf(body2, 'reason', '');
      }
      return out;
    }
  } catch (e) {
    // 204/空体 = 成功
  }
  out.ok = true;
  return out;
}

export function saveGatewayProvider(conn: AtConnection, payload: ProviderPayload, editing: boolean): Promise<GatewayMutationResult> {
  const body: Record<string, Object> = providerBody(payload, editing);
  if (editing) {
    return runMutation(conn, gatewayWritePath(conn, 'providers', payload.name), http.RequestMethod.PUT, body);
  }
  return runMutation(conn, gatewayWritePath(conn, 'providers', ''), http.RequestMethod.POST, body);
}

export function deleteGatewayProvider(conn: AtConnection, name: string): Promise<GatewayMutationResult> {
  return runMutation(conn, gatewayWritePath(conn, 'providers', name), http.RequestMethod.DELETE, null);
}

export class RouteUpstreamPayload {
  provider: string = '';
  weight: number = 100;
  mapping: Record<string, string> = {};
}

export class RoutePayload {
  name: string = '';
  pathValue: string = '/';
  predicates: GatewayPredicate[] = [];
  upstreams: RouteUpstreamPayload[] = [];
  authEnabled: boolean = true;
  // key-auth 凭据类型勾选（决定 allowedCredentialTypes 是 ['key-auth'] 还是 []）
  keyAuth: boolean = true;
  consumers: string[] = [];
}

// 路由 body 1:1 对齐 Web RouteCreateModal（编辑同样整表回发，名称不可改）
function routeBody(payload: RoutePayload): Record<string, Object> {
  const body: Record<string, Object> = {};
  body['name'] = payload.name;
  const pathPred: Record<string, Object> = {};
  pathPred['matchType'] = 'PRE';
  pathPred['matchValue'] = payload.pathValue.trim().length > 0 ? payload.pathValue.trim() : '/';
  body['pathPredicate'] = pathPred;
  const ups: Object[] = [];
  for (const u of payload.upstreams) {
    const up: Record<string, Object> = {};
    up['provider'] = u.provider;
    up['weight'] = u.weight > 0 ? u.weight : 100;
    if (Object.keys(u.mapping).length > 0) {
      up['modelMapping'] = u.mapping;
    }
    ups.push(up);
  }
  body['upstreams'] = ups;
  const preds: Object[] = [];
  for (const p of payload.predicates) {
    const pr: Record<string, Object> = {};
    pr['matchType'] = p.matchType;
    pr['matchValue'] = p.matchValue;
    preds.push(pr);
  }
  body['modelPredicates'] = preds;
  // authConfig 对齐 Web RouteCreateModal submit：凭据类型随 keyAuth 勾选
  // （auth 开+勾选=['key-auth']；auth 开未勾选=[]；auth 关=[]）；
  // consumers 可选——非空才进 payload（与 Web 展开运算符同语义，不加 authEnabled 门）
  const credTypes: string[] = (payload.authEnabled && payload.keyAuth) ? ['key-auth'] : [];
  const auth: Record<string, Object> = {};
  auth['enabled'] = payload.authEnabled;
  auth['allowedCredentialTypes'] = credTypes;
  if (payload.consumers.length > 0) {
    auth['allowedConsumers'] = payload.consumers;
  }
  body['authConfig'] = auth;
  return body;
}

export function saveGatewayRoute(conn: AtConnection, payload: RoutePayload, editing: boolean): Promise<GatewayMutationResult> {
  const body: Record<string, Object> = routeBody(payload);
  if (editing) {
    return runMutation(conn, gatewayWritePath(conn, 'routes', payload.name), http.RequestMethod.PUT, body);
  }
  return runMutation(conn, gatewayWritePath(conn, 'routes', ''), http.RequestMethod.POST, body);
}

export function deleteGatewayRoute(conn: AtConnection, name: string): Promise<GatewayMutationResult> {
  return runMutation(conn, gatewayWritePath(conn, 'routes', name), http.RequestMethod.DELETE, null);
}
