/*
 * 配置域服务 —— AgentTeams connector 的 /config 族端点（对齐 Web SettingsTab 契约）。
 *
 * 配置 = 4 个地址族（matrix / controller / sglang / gateway=Higress），每族 2 槽列表
 * （index 0 = 内网 lan / 1 = 外网 wan）；地址条目 AddressEntry = 纯字符串（无凭据，走服务
 * 原生认证）| { url, auth? }（显式凭据覆盖：basic | bearer）。
 *
 * 凭据三条铁律（Web SettingsTab 的事故经验，此处全量继承）：
 *   1) 脱敏值 *** 永不进输入框 —— 回显进框、用户不清空直接输入 → 拼接串覆盖真凭据；
 *   2) 空框 = 保持不变：已存同类型凭据时提交发 *** 占位（后端 merge 继承旧值）；
 *      未存且字段不全 = 降级纯 URL（诚实，不装）；
 *   3) controller_token / admin_password 空 = 不覆盖已存（后端字段合并保留旧值）。
 * 凭据合并语义（*** = 脱敏回传/保持原值；留空 = 保持原值；纯字符串 = 显式丢弃该地址
 * 凭据；按 internal/external 槽位配对合并），与上游 merge_address_entries 逐条一致
 * （实现见本地 config 域 cfgAddress）。
 * 统一入口（双槽）：GET /config 的 entry_url（内网入口）/ entry_url_wan
 * （外网入口）任一非空 = 单入口形态，controller/matrix 两族地址由 [内网, 外网] 入口派生
 * （规则单点在 ConnectionStore.deriveEntryAddressesDual）；两槽皆空 = 分地址形态。
 * 保存走 rev 锁：PUT /config 带 config_rev；409 = 页面打开后配置被外部改动。
 */

import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from './ConnectionService';
import {
  AtConnection,
  AtMyIdentity,
  controllerAddrSignature,
  connectionScopeKey,
  emptyConnection,
  emptyMyIdentity,
  loadConnection,
  saveConnection
} from './ConnectionStore';
import { getCoreContext } from './local/AtLocalCore';
import { classifyMeUnauthorized } from './local/AtLoginDiag';
import { EXPORT_PW_HEADER } from './local/cfgExportGate';
import { t, tf } from './I18n';
import { strOf, numOf, boolOf, arrOf, strArrOf, objOf } from './JsonUtil';
import { normalizeRoleLevel } from './RoleLevel';

const IDENT_LOG_DOMAIN: number = 0xFF00;
const IDENT_LOG_TAG: string = 'atIdentity';

// 非 2xx 且带服务端 detail（409 rev 冲突 / 400 凭据缺口 / 401 登录失败 等，UI 逐分支处理）
export class AtHttpError extends AtRequestError {
  status: number = 0;
  detail: string = '';

  constructor(status: number, detail: string) {
    super(detail.length > 0 ? detail : `HTTP ${status}`);
    this.name = 'AtHttpError';
    this.status = status;
    this.detail = detail;
  }
}

// FastAPI 错误体取 detail（{"detail": "…"} 或 {"detail": {"message": "…"}}）。
// 与共享 HttpErrorText.httpDetailOf 语义不等价：本函数额外兼容
// `{"detail":{"message":"…"}}`（FastAPI 422 校验错误形状）；保留本地实现不强行合并，
// 避免改变 team/WorkerRc 调用方对嵌套 detail 的既有行为（它们只认顶层 detail 字符串）。
function detailOf(resp: http.HttpResponse): string {
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    return '';
  }
  try {
    const rec: Record<string, Object> = JSON.parse(result as string) as Record<string, Object>;
    const d: Object | undefined = rec['detail'];
    if (typeof d === 'string') {
      return d as string;
    }
    if (d !== undefined && d !== null && typeof d === 'object') {
      const dd: Record<string, Object> = d as Record<string, Object>;
      const m: Object | undefined = dd['message'];
      if (typeof m === 'string') {
        return m as string;
      }
    }
  } catch (e) {
    // 非 JSON 错误体：无 detail 可取
  }
  return '';
}

// ── 地址条目编辑草稿（对齐 Web AddrAuthDraft）──
// stored = 该类型已有已存凭据；*** 永不回填进框，只记 stored 标记（空框 = 保持不变）
export class AddrAuthDraft {
  type: string = 'none';   // none | basic | bearer
  username: string = '';
  secret: string = '';     // basic=password / bearer=token
  stored: boolean = false;
}

// 条目 URL（字符串 = 本身；对象形态取 url 字段）
function entryUrl(entry: Object | undefined): string {
  if (entry === undefined || entry === null) {
    return '';
  }
  if (typeof entry === 'string') {
    return entry as string;
  }
  if (typeof entry === 'object') {
    const obj: Record<string, Object> = entry as Record<string, Object>;
    return typeof obj['url'] === 'string' ? obj['url'] as string : '';
  }
  return '';
}

// auth 对象（wire {type,username?,password?|token?}）→ 编辑草稿（无效/残缺 = none；
// 脱敏值 `***` 不进框，只标 stored）。列表条目与统一入口每入口鉴权共用。
function authDraftOf(auth: Object | undefined): AddrAuthDraft {
  const d: AddrAuthDraft = new AddrAuthDraft();
  if (auth === undefined || auth === null || typeof auth !== 'object' || Array.isArray(auth)) {
    return d;
  }
  const a: Record<string, Object> = auth as Record<string, Object>;
  const type: string = typeof a['type'] === 'string' ? a['type'] as string : '';
  if (type === 'basic') {
    d.type = 'basic';
    d.username = typeof a['username'] === 'string' ? a['username'] as string : '';
    const pw: string = typeof a['password'] === 'string' ? a['password'] as string : '';
    d.stored = d.username.length > 0 && pw.length > 0;
  } else if (type === 'bearer') {
    d.type = 'bearer';
    const tok: string = typeof a['token'] === 'string' ? a['token'] as string : '';
    d.stored = tok.length > 0;
  }
  return d;
}

// 条目 → 编辑草稿（字符串/无效 = none；脱敏值不进框，只标 stored）
function entryToAuthDraft(entry: Object | undefined): AddrAuthDraft {
  if (entry === undefined || entry === null || typeof entry !== 'object' || Array.isArray(entry)) {
    return new AddrAuthDraft();
  }
  const obj: Record<string, Object> = entry as Record<string, Object>;
  return authDraftOf(obj['auth']);
}

// 表单意图档位（str = 纯 URL / basic / bearer）—— 保存后凭据回读对表用
export function entryIntentKind(entry: Object): string {
  if (typeof entry === 'string') {
    return 'str';
  }
  if (entry !== null && typeof entry === 'object') {
    const obj: Record<string, Object> = entry as Record<string, Object>;
    const auth: Record<string, Object> | null = objOf(obj['auth']);
    if (auth !== null && (strOf(auth, 'type', '') === 'basic' || strOf(auth, 'type', '') === 'bearer')) {
      return strOf(auth, 'type', '');
    }
  }
  return 'str';
}

// 草稿 → 提交 auth 对象（列表条目与统一入口每入口鉴权共用同一套 ***/留空/降级语义）：
// 秘密空 = 保持不变（stored → `***` 占位）；未存且不全 = null（无鉴权 / 降级纯 URL）。
export function buildAuthObj(d: AddrAuthDraft): Object | null {
  if (d.type === 'basic' && d.username.trim().length > 0) {
    const pw: string = d.secret.trim();
    if (pw.length > 0) {
      const auth: Record<string, Object> = { 'type': 'basic', 'username': d.username.trim(), 'password': pw };
      return auth;
    }
    if (d.stored) {
      const auth: Record<string, Object> = { 'type': 'basic', 'username': d.username.trim(), 'password': '***' };
      return auth;
    }
  }
  if (d.type === 'bearer') {
    const tok: string = d.secret.trim();
    if (tok.length > 0) {
      const auth: Record<string, Object> = { 'type': 'bearer', 'token': tok };
      return auth;
    }
    if (d.stored) {
      const auth: Record<string, Object> = { 'type': 'bearer', 'token': '***' };
      return auth;
    }
  }
  return null;
}

// 草稿 + URL → 提交条目（对齐 Web buildAuthEntry）：
// 空 URL = 空串（后端 merge 丢弃）；秘密空 = 保持不变（stored → *** 占位）；
// 未存且不全 = 降级纯 URL
function buildEntry(url: string, d: AddrAuthDraft): Object {
  const u: string = url.trim();
  if (u.length === 0) {
    return '';
  }
  const auth: Object | null = buildAuthObj(d);
  if (auth !== null) {
    const e: Record<string, Object> = { 'url': u, 'auth': auth };
    return e;
  }
  return u;
}

// 双槽族 → 提交列表（index 0 = 内网 / 1 = 外网）
export function buildAddrEntries(lan: string, lanAuth: AddrAuthDraft, wan: string,
  wanAuth: AddrAuthDraft): Object[] {
  const out: Object[] = [];
  out.push(buildEntry(lan, lanAuth));
  out.push(buildEntry(wan, wanAuth));
  return out;
}

// ── GET /config 解析视图（脱敏；表单只从它回填，明文永不进框）──
export interface AtWorkbenchConfig {
  matrixLan: string;
  matrixWan: string;
  controllerLan: string;
  controllerWan: string;
  sglangEnabled: boolean;
  sglangLan: string;
  sglangWan: string;
  gatewayLan: string;
  gatewayWan: string;
  addressMode: string;            // auto | lan | wan
  entryUrl: string;               // 统一入口·内网入口（旧单入口配置即内网槽）
  entryUrlWan: string;            // 统一入口·外网入口（空 = 未填）
  entryAuthLan: AddrAuthDraft;    // 内网入口地址鉴权（none/basic/bearer；stored=已有密文）
  entryAuthWan: AddrAuthDraft;    // 外网入口地址鉴权
  controllerToken: string;        // 可能为脱敏 ***
  controllerTokenSource: string;  // config | invalid | ''（应用内无 env 注入渠道）
  matrixUserId: string;
  adminUsername: string;
  adminPasswordSaved: boolean;
  configRev: string | null;       // 保存 rev 锁
  healthState: string;            // ok | defaults-fallback | restored-from-backup | unknown
  healthPath: string;
  healthWritable: boolean;
  savedAt: number;                // epoch s（0 = 未知）
  matrixAuth: AddrAuthDraft[];    // [内网, 外网]
  controllerAuth: AddrAuthDraft[];
  sglangAuth: AddrAuthDraft[];
  gatewayAuth: AddrAuthDraft[];
}

function entryAt(arr: Object[], i: number): Object | undefined {
  return i < arr.length ? arr[i] : undefined;
}

function draftPair(arr: Object[]): AddrAuthDraft[] {
  const out: AddrAuthDraft[] = [];
  out.push(entryToAuthDraft(entryAt(arr, 0)));
  out.push(entryToAuthDraft(entryAt(arr, 1)));
  return out;
}

export async function fetchWorkbenchConfig(conn: AtConnection): Promise<AtWorkbenchConfig> {
  const resp: http.HttpResponse = await doAtRequest('/config', http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtHttpError(resp.responseCode, detailOf(resp));
  }
  const raw: Record<string, Object> = jsonOf(resp);
  const matrix: Object[] = arrOf(raw, 'matrix_homeservers');
  const controller: Object[] = arrOf(raw, 'controller_urls');
  const sglang: Record<string, Object> | null = objOf(raw['sglang']);
  const sgUrls: Object[] = sglang !== null ? arrOf(sglang, 'urls') : [];
  const gateway: Object[] = arrOf(raw, 'gateway_admin_urls');
  const matrixSub: Record<string, Object> | null = objOf(raw['matrix']);
  const health: Record<string, Object> | null = objOf(raw['config_health']);
  const out: AtWorkbenchConfig = {
    matrixLan: entryUrl(entryAt(matrix, 0)),
    matrixWan: entryUrl(entryAt(matrix, 1)),
    controllerLan: entryUrl(entryAt(controller, 0)),
    controllerWan: entryUrl(entryAt(controller, 1)),
    sglangEnabled: sglang !== null && boolOf(sglang, 'enabled', false),
    // 旧配置单值回退（sglang.url / gateway_admin_url；后端亦会迁移）
    sglangLan: sglang !== null ? (entryUrl(entryAt(sgUrls, 0)) || strOf(sglang, 'url', '')) : '',
    sglangWan: entryUrl(entryAt(sgUrls, 1)),
    gatewayLan: entryUrl(entryAt(gateway, 0)) || strOf(raw, 'gateway_admin_url', ''),
    gatewayWan: entryUrl(entryAt(gateway, 1)),
    addressMode: strOf(raw, 'address_mode', '') || 'auto',
    entryUrl: strOf(raw, 'entry_url', ''),
    entryUrlWan: strOf(raw, 'entry_url_wan', ''),
    entryAuthLan: authDraftOf(raw['entry_auth_lan']),
    entryAuthWan: authDraftOf(raw['entry_auth_wan']),
    controllerToken: strOf(raw, 'controller_token', ''),
    controllerTokenSource: strOf(raw, 'controllerTokenSource', ''),
    matrixUserId: matrixSub !== null ? strOf(matrixSub, 'user_id', '') : '',
    adminUsername: strOf(raw, 'admin_username', ''),
    adminPasswordSaved: strOf(raw, 'admin_password', '') === '***',
    configRev: typeof raw['config_rev'] === 'string' ? raw['config_rev'] as string : null,
    healthState: health !== null ? strOf(health, 'state', '') : 'unknown',
    healthPath: health !== null ? strOf(health, 'path', '') : '',
    healthWritable: health !== null && boolOf(health, 'writable', false),
    savedAt: numOf(raw, 'configSavedAt', 0),
    matrixAuth: draftPair(matrix),
    controllerAuth: draftPair(controller),
    sglangAuth: draftPair(sgUrls),
    gatewayAuth: draftPair(gateway)
  };
  return out;
}

// ── PUT /config（rev 锁 + 损坏态 force_persist 显式放行）──
interface AtSaveResult {
  configRev: string | null;
  credentialCheck: Record<string, string[]>;   // matrix/controller/sglang/gateway → 逐位置 str|basic|bearer
}

export async function saveWorkbenchConfig(conn: AtConnection, configRev: string | null, forcePersist: boolean,
  configBody: Record<string, Object>): Promise<AtSaveResult> {
  const body: Record<string, Object> = { 'config': configBody };
  if (configRev !== null) {
    body['config_rev'] = configRev;
  }
  if (forcePersist) {
    body['force_persist'] = true;
  }
  const resp: http.HttpResponse =
    await doAtRequest('/config', http.RequestMethod.PUT, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    throw new AtHttpError(resp.responseCode, detailOf(resp));
  }
  const raw: Record<string, Object> = jsonOf(resp);
  const out: AtSaveResult = { configRev: null, credentialCheck: {} };
  const rev: Object | undefined = raw['config_rev'];
  if (typeof rev === 'string') {
    out.configRev = rev as string;
  }
  const cc: Record<string, Object> | null = objOf(raw['credential_check']);
  if (cc !== null) {
    const keys: string[] = Object.keys(cc);
    for (let i = 0; i < keys.length; i++) {
      out.credentialCheck[keys[i]] = strArrOf(cc, keys[i]);
    }
  }
  return out;
}

// ── POST /config/test（逐族并行探测延迟；列表与已配置一致时按最快可达重排生效地址）──
export interface AtDiagStep {
  name: string;
  ok: boolean;
  ms: number;               // -1 = 未执行（跳过）
  detail: string;
}

export interface AtAddressTestResult {
  url: string;
  ok: boolean;
  httpOk: boolean | null;   // false = 可达但需鉴权/异常（橙态）
  ms: number;               // -1 = 无测值
  detail: string;
  auth: string;             // none | basic | bearer
  diagSteps: AtDiagStep[];  // 空 = 无分步详情（旧行/未启用诊断）
  diagEnv: string;
  diagAt: string;
}

export interface AtConnTest {
  matrix: AtAddressTestResult[];
  controller: AtAddressTestResult[];
  sglang: AtAddressTestResult[];
  gateway: AtAddressTestResult[];
  effectiveMatrix: string;
  effectiveController: string;
  pinnedMatrix: string;     // 固定地址（null = 未固定 → 空串）
  pinnedController: string;
  applied: boolean;         // 是否顺手重排了生效地址
  // switched 标记本次测试后哪些类型的生效地址变了（测完自动切换可见——插件同字段）
  switchedMatrix: boolean;
  switchedController: boolean;
}

function parseDiagStep(rec: Record<string, Object>): AtDiagStep {
  const out: AtDiagStep = { name: '', ok: false, ms: -1, detail: '' };
  out.name = strOf(rec, 'name', '');
  out.ok = rec['ok'] === true;
  out.ms = numOf(rec, 'ms', 0);
  out.detail = strOf(rec, 'detail', '');
  return out;
}

function parseDiagSteps(rec: Record<string, Object>): AtDiagStep[] {
  const v: Object | undefined = rec['diag'];
  if (!Array.isArray(v)) {
    return [];
  }
  const out: AtDiagStep[] = [];
  for (const it of v as Object[]) {
    if (it !== null && typeof it === 'object') {
      out.push(parseDiagStep(it as Record<string, Object>));
    }
  }
  return out;
}

function parseTestRow(rec: Record<string, Object>): AtAddressTestResult {
  const out: AtAddressTestResult = {
    url: '', ok: false, httpOk: null, ms: -1, detail: '', auth: '',
    diagSteps: [], diagEnv: '', diagAt: ''
  };
  out.url = strOf(rec, 'url', '');
  out.ok = rec['ok'] === true;
  const h: Object | undefined = rec['http_ok'];
  if (h !== undefined && h !== null) {
    out.httpOk = h === true;
  }
  out.ms = numOf(rec, 'ms', 0);
  out.detail = strOf(rec, 'detail', '');
  out.auth = strOf(rec, 'auth', '');
  out.diagSteps = parseDiagSteps(rec);
  out.diagEnv = strOf(rec, 'diag_env', '');
  out.diagAt = strOf(rec, 'diag_at', '');
  return out;
}

function parseTestRows(arr: Object[]): AtAddressTestResult[] {
  const out: AtAddressTestResult[] = [];
  for (let i = 0; i < arr.length; i++) {
    const v: Object = arr[i];
    if (v !== null && typeof v === 'object') {
      out.push(parseTestRow(v as Record<string, Object>));
    }
  }
  return out;
}

export async function testAddresses(conn: AtConnection, matrix: Object[], controller: Object[],
  sglang: Object[], gateway: Object[]): Promise<AtConnTest> {
  const body: Record<string, Object> = {};
  if (matrix.length > 0) {
    body['matrix'] = matrix;
  }
  if (controller.length > 0) {
    body['controller'] = controller;
  }
  if (sglang.length > 0) {
    body['sglang'] = sglang;
  }
  if (gateway.length > 0) {
    body['gateway'] = gateway;
  }
  const resp: http.HttpResponse =
    await doAtRequest('/config/test', http.RequestMethod.POST, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    throw new AtHttpError(resp.responseCode, detailOf(resp));
  }
  const raw: Record<string, Object> = jsonOf(resp);
  const eff: Record<string, Object> | null = objOf(raw['effective']);
  const pin: Record<string, Object> | null = objOf(raw['pinned']);
  const sw: Record<string, Object> | null = objOf(raw['switched']);
  const out: AtConnTest = {
    matrix: parseTestRows(arrOf(raw, 'matrix')),
    controller: parseTestRows(arrOf(raw, 'controller')),
    sglang: parseTestRows(arrOf(raw, 'sglang')),
    gateway: parseTestRows(arrOf(raw, 'gateway')),
    effectiveMatrix: eff !== null ? strOf(eff, 'matrix', '') : '',
    effectiveController: eff !== null ? strOf(eff, 'controller', '') : '',
    pinnedMatrix: pin !== null ? strOf(pin, 'matrix', '') : '',
    pinnedController: pin !== null ? strOf(pin, 'controller', '') : '',
    applied: raw['applied'] === true,
    switchedMatrix: sw !== null && sw['matrix'] === true,
    switchedController: sw !== null && sw['controller'] === true
  };
  return out;
}

// ── 两套独立验证（与插件「两验证器各自独立」同口径）：
// verifyHigress = Higress 账号+密码 → Console 会话（/config/verify-higress）
// verifyController = Controller 管理员 token → /api/v1/teams（/config/verify-controller）
// 验证通过才持久化凭据。──
export interface AtVerifyResult {
  ok: boolean;
  mode: string;             // password | token
  error: string;
  note: string;
  message: string;
  hasConsoleSession: boolean;
  gatewayRoutes: string[];
  gatewayAliases: string[];
  tokenSource: string;      // config | input | ''
}

function parseVerifyResult(resp: http.HttpResponse): AtVerifyResult {
  if (!okOf(resp)) {
    throw new AtHttpError(resp.responseCode, detailOf(resp));
  }
  const raw: Record<string, Object> = jsonOf(resp);
  const out: AtVerifyResult = {
    ok: raw['ok'] === true,
    mode: strOf(raw, 'mode', ''),
    error: strOf(raw, 'error', ''),
    note: strOf(raw, 'note', ''),
    message: strOf(raw, 'message', ''),
    hasConsoleSession: raw['has_console_session'] === true,
    gatewayRoutes: strArrOf(raw, 'gateway_routes'),
    gatewayAliases: strArrOf(raw, 'gateway_aliases'),
    tokenSource: strOf(raw, 'tokenSource', '')
  };
  return out;
}

export async function verifyHigress(conn: AtConnection, adminUsername: string, adminPassword: string,
  gatewayUrls: string[]): Promise<AtVerifyResult> {
  const body: Record<string, Object> = {};
  // 账号密码路径才发 admin 字段（admin_username 总是发、可为空串；
  // 密码空 = 不发明文沿用已存）。
  const u: string = adminUsername.trim();
  const p: string = adminPassword.trim();
  if (u.length > 0 || p.length > 0) {
    body['admin_username'] = u;
    if (p.length > 0) {
      body['admin_password'] = p;
    }
  }
  const gw: string[] = [];
  for (let i = 0; i < gatewayUrls.length; i++) {
    const s: string = gatewayUrls[i].trim();
    if (s.length > 0) {
      gw.push(s);
    }
  }
  if (gw.length > 0) {
    body['gateway_admin_urls'] = gw;
  }
  const resp: http.HttpResponse =
    await doAtRequest('/config/verify-higress', http.RequestMethod.POST, JSON.stringify(body), conn);
  return parseVerifyResult(resp);
}

export async function verifyController(conn: AtConnection, controllerToken: string):
  Promise<AtVerifyResult> {
  const body: Record<string, Object> = {};
  // token 空 = 服务端验证已存 token（*** 占位符继承语义）
  const tk: string = controllerToken.trim();
  if (tk.length > 0) {
    body['controller_token'] = tk;
  }
  const resp: http.HttpResponse =
    await doAtRequest('/config/verify-controller', http.RequestMethod.POST, JSON.stringify(body), conn);
  return parseVerifyResult(resp);
}

// ── 完整配置导出（v4 自包含信封；每次导出单独设密码，经私有 header 传入，
// 仅进程内本地派发，密码不落盘）──
// 返回 v4 密文 envelope JSON 串 `{v:4,alg,salt,iter,wrappedKey,iv,ct}`（仅密文；
// 明文凭据只在加密前内存态）。
export async function exportFullConfig(conn: AtConnection, exportPassword: string = ''): Promise<string> {
  const headers: Record<string, string> = {};
  if (exportPassword.length > 0) {
    headers[EXPORT_PW_HEADER] = exportPassword;
  }
  const resp: http.HttpResponse =
    await doAtRequest('/config/export', http.RequestMethod.GET, null, conn, headers);
  if (!okOf(resp)) {
    throw new AtHttpError(resp.responseCode, detailOf(resp));
  }
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    throw new AtRequestError(t($r('app.string.at_err_non_json')));
  }
  return result as string;
}

// ── 完整配置导入（独立端点：用户显式整盘替换；后端覆盖前自动备份当前配置，
// 不受 rev 门控；仅支持 v4 自包含密文信封（导出密码解包）——旧版 v3/v2/v1
// 不再可导入（400 可读错误，提示用新版 App 重新导出）；schema 错/密码错/篡改
// 400 带可读错误回来）──
export async function importFullConfig(conn: AtConnection, jsonText: string,
  exportPassword: string = ''): Promise<string> {
  try {
    JSON.parse(jsonText);
  } catch (e) {
    throw new AtRequestError(t($r('app.string.at_err_import_json')));
  }
  const headers: Record<string, string> = {};
  if (exportPassword.length > 0) {
    headers[EXPORT_PW_HEADER] = exportPassword;
  }
  const resp: http.HttpResponse =
    await doAtRequest('/config/import', http.RequestMethod.POST, jsonText, conn, headers);
  if (!okOf(resp)) {
    throw new AtHttpError(resp.responseCode, detailOf(resp));
  }
  const raw: Record<string, Object> = jsonOf(resp);
  return strOf(raw, 'restart', '') === 'page'
    ? t($r('app.string.at_import_restart'))
    : t($r('app.string.at_import_none'));
}

// ── Matrix 登录（m.login.password；失败在有序 matrix 地址间 failover；
// 后端持久化登录态并重启 sync；401 = 鉴权错误，不重试）──
export async function matrixLogin(conn: AtConnection, user: string, password: string): Promise<void> {
  const body: Record<string, Object> = { 'user': user.trim(), 'password': password };
  const resp: http.HttpResponse =
    await doAtRequest('/login', http.RequestMethod.POST, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    throw new AtHttpError(resp.responseCode, detailOf(resp));
  }
}

// ── 自身身份 GET /api/v1/me──
// 人类身份 = 自己的 Matrix 账号：该端点只认 Authorization: Bearer <Matrix access token>
// （ServiceAccount / 管理员 token 在 /me 上不能冒充 Human，返回 401）。200 响应：
//   {"name":"alice","permissionLevel":1,"accessibleTeams":[],"accessibleWorkers":[],"capabilities":[]}
// 产品只有 L1/L2（「用户只要 L1 和 L2」）：后端 permissionLevel=3
// （历史只读档）一律归一为 2（L3 已下线，归一 L2），见 services/RoleLevel.ets。
// 结果按 state 分档（状态语义见 ConnectionStore.AtMyIdentity）：404/405 = 老控制器没有 /me，
// 明确提示「需管理员 token 或升级 Controller」且**不伪造级别**；401/403 诚实透出（文案不带
// 响应体内部细节）；网络/解析失败只进内存，不覆盖已存的有效身份。

// 构造某档位的身份结果（统一带账号绑定 + 控制器地址指纹，供 AtLocalCore 判定缓存是否有效）
function meFor(conn: AtConnection, state: string, error: string): AtMyIdentity {
  const me: AtMyIdentity = emptyMyIdentity();
  me.state = state;
  me.error = error;
  me.userId = conn.matrix.userId;
  me.controllerSignature = controllerAddrSignature(conn);
  me.resolvedAtMs = Date.now();
  return me;
}

// 解析 /me（只发请求 + 解析，不落盘）。
// 显式 Authorization = Matrix token 锁死凭据：dialController 据此不做管理员 token 回退，
// 否则 401/403 会被回退掩盖、级别可能来自管理员权限而不是本人。
export async function fetchMyIdentity(conn: AtConnection): Promise<AtMyIdentity> {
  const token: string = conn.matrix.accessToken.trim();
  if (token.length === 0) {
    return meFor(conn, 'unauthorized', t($r('app.string.at_identity_need_login')));
  }
  const headers: Record<string, string> = {};
  headers['Authorization'] = `Bearer ${token}`;
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest('/controller/api/v1/me', http.RequestMethod.GET, null, conn, headers);
  } catch (e) {
    // 传输层失败（分类文案由 ConnectionService 统一给出，不含凭据）
    return meFor(conn, 'error', tf($r('app.string.at_identity_me_failed'), (e as Error).message));
  }
  if (!okOf(resp)) {
    const code: number = resp.responseCode;
    if (code === 404 || code === 405) {
      return meFor(conn, 'legacy', t($r('app.string.at_identity_me_legacy')));
    }
    if (code === 401) {
      // 401 三分归因（对齐插件 probe_me）：网关/地址层认证被拒 / 每槽地址鉴权覆盖了
      // Authorization（Controller 收不到 Matrix Bearer）/ Matrix 身份被 Controller 拒绝。
      // 探测失败不改判（落「身份被拒绝」）。
      const why: string = await classifyMeUnauthorized(conn);
      return meFor(conn, 'unauthorized', why);
    }
    if (code === 403) {
      return meFor(conn, 'denied', t($r('app.string.at_identity_me_denied')));
    }
    // 其余状态码只报状态码，不透出响应体（可能含服务端内部细节）
    return meFor(conn, 'error', tf($r('app.string.at_identity_me_http'), code));
  }
  let raw: Record<string, Object>;
  try {
    raw = jsonOf(resp);
  } catch (e) {
    return meFor(conn, 'error', tf($r('app.string.at_identity_me_failed'), (e as Error).message));
  }
  const me: AtMyIdentity = meFor(conn, 'ok', '');
  me.name = strOf(raw, 'name', '');
  const lvl: Object | undefined = raw['permissionLevel'];
  if (typeof lvl === 'number') {
    // 产品仅 L1/L2：后端 3（历史只读档）归一为 2 后再落盘/展示/门控。
    const level: number = normalizeRoleLevel(lvl as number);
    if (level > 0) {
      me.permissionLevel = level;
      me.hasPermissionLevel = true;
    }
  }
  me.accessibleTeams = strArrOf(raw, 'accessibleTeams');
  me.accessibleWorkers = strArrOf(raw, 'accessibleWorkers');
  me.capabilities = strArrOf(raw, 'capabilities');
  return me;
}

function sameStrList(a: string[], b: string[]): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) {
      return false;
    }
  }
  return true;
}

// 两次解析结果是否等价（忽略 resolvedAtMs）：等价则不落盘，避免设置页每次打开都
// 触发配置 rev 变化（rev 抖动会让 409 乐观锁误报「配置已被外部修改」）。
function sameIdentityProfile(a: AtMyIdentity, b: AtMyIdentity): boolean {
  return a.state === b.state && a.name === b.name &&
    a.permissionLevel === b.permissionLevel && a.hasPermissionLevel === b.hasPermissionLevel &&
    a.userId === b.userId && a.controllerSignature === b.controllerSignature &&
    a.error === b.error &&
    sameStrList(a.accessibleTeams, b.accessibleTeams) &&
    sameStrList(a.accessibleWorkers, b.accessibleWorkers) &&
    sameStrList(a.capabilities, b.capabilities);
}

// 登录后解析自身身份并持久化，返回诚实身份档：
//  - 永不抛异常——Matrix 登录已成功，身份解析失败不得回滚登录；
//  - 持久化沿用 ConnectionStore 的配置文档（conn.identity 随 saveConnection 落盘，
//    读取方用 loadConnection(ctx).identity）；瞬时 error 档不落盘；
//  - /me 探测结论同时驱动 AtLocalCore 的 Controller 凭据优先级。
export async function refreshMyIdentity(): Promise<AtMyIdentity> {
  const ctx = getCoreContext();
  if (ctx === null) {
    const me: AtMyIdentity = emptyMyIdentity();
    me.state = 'error';
    me.error = t($r('app.string.at_identity_no_context'));
    return me;
  }
  let conn: AtConnection | null = null;
  try {
    conn = await loadConnection(ctx);
  } catch (e) {
    const me: AtMyIdentity = emptyMyIdentity();
    me.state = 'error';
    me.error = (e as Error).message;
    return me;
  }
  if (conn === null) {
    return meFor(emptyConnection(), 'unauthorized', t($r('app.string.at_identity_need_login')));
  }
  const me: AtMyIdentity = await fetchMyIdentity(conn);
  if (me.state === 'error') {
    return me;
  }
  // 解析期间磁盘配置可能被其它动作更新：重新读盘再合并 identity，不覆盖别人的写入。
  // 只有「当前磁盘连接仍是发起 /me 时的同一连接作用域（账号 + 入口/地址集）」
  // 才允许合并——切账号/换服务器/登出后，旧 scope 的迟到 /me 响应必须丢弃：既不能把
  // 旧账号的 name/permissionLevel/accessibleTeams 写进新账号的连接，也不能把已登出的
  // 旧连接写回磁盘。
  let fresh: AtConnection | null = null;
  let freshReadable: boolean = false;
  try {
    fresh = await loadConnection(ctx);
    freshReadable = true;
  } catch (e) {
    fresh = null;
  }
  if (!freshReadable || fresh === null || connectionScopeKey(fresh) !== connectionScopeKey(conn)) {
    return me;
  }
  const target: AtConnection = fresh;
  if (sameIdentityProfile(target.identity, me)) {
    return me;
  }
  target.identity = me;
  try {
    await saveConnection(ctx, target);
  } catch (e) {
    // 身份只是派生缓存：落盘失败不回滚登录，本次结果仍在内存/界面可用
    hilog.warn(IDENT_LOG_DOMAIN, IDENT_LOG_TAG, 'identity 保存失败（本次结果仅内存可用）: %{public}s',
      (e as Error).message);
  }
  return me;
}

// ── 自检 POST /selfcheck/{level}（l0-l4 / all；L3 逐房间发 [selfcheck] ping
// 检测权限墙静默拦截，每房间约 45s → 长超时）──
export interface AtSelfCheckItem {
  name: string;
  ok: boolean;
  warn: boolean;            // 琥珀 = 预期态（不是失败）
  detail: string;
  hint: string;
}

export interface AtSelfCheckRoom {
  roomId: string;
  members: number;          // -1 = 取成员失败
  membersError: string;
  pingOk: boolean;
  pingEventId: string;
  pingError: string;
  hasReply: boolean;
  replyOk: boolean;
  replySender: string;
  replyDetail: string;
  hasArtifact: boolean;
  artifactOk: boolean;
  artifactDetail: string;
}

export interface AtSelfCheckLevel {
  level: string;
  ok: boolean;
  checks: AtSelfCheckItem[];
  rooms: AtSelfCheckRoom[];
}

export interface AtSelfCheckResult {
  ok: boolean;
  levels: AtSelfCheckLevel[];
  summary: Record<string, string>;
  rooms: AtSelfCheckRoom[];
}

function parseSelfCheckItem(rec: Record<string, Object>): AtSelfCheckItem {
  const out: AtSelfCheckItem = { name: '', ok: false, warn: false, detail: '', hint: '' };
  out.name = strOf(rec, 'name', '');
  out.ok = rec['ok'] === true;
  out.warn = rec['warn'] === true;
  out.detail = strOf(rec, 'detail', '');
  out.hint = strOf(rec, 'hint', '');
  return out;
}

function parseSelfCheckRooms(arr: Object[]): AtSelfCheckRoom[] {
  const out: AtSelfCheckRoom[] = [];
  for (let i = 0; i < arr.length; i++) {
    const v: Object = arr[i];
    if (v === null || typeof v !== 'object') {
      continue;
    }
    const rec: Record<string, Object> = v as Record<string, Object>;
    const outRoom: AtSelfCheckRoom = {
      roomId: strOf(rec, 'room_id', ''),
      members: numOf(rec, 'members', 0),
      membersError: strOf(rec, 'members_error', ''),
      pingOk: rec['ping_ok'] === true,
      pingEventId: strOf(rec, 'ping_event_id', ''),
      pingError: strOf(rec, 'ping_error', ''),
      hasReply: false,
      replyOk: false,
      replySender: '',
      replyDetail: '',
      hasArtifact: false,
      artifactOk: false,
      artifactDetail: ''
    };
    const members: Object | undefined = rec['members'];
    if (typeof members !== 'number') {
      outRoom.members = -1;
    }
    const reply: Record<string, Object> | null = objOf(rec['reply']);
    if (reply !== null) {
      outRoom.hasReply = true;
      outRoom.replyOk = reply['ok'] === true;
      outRoom.replySender = strOf(reply, 'sender', '');
      outRoom.replyDetail = strOf(reply, 'detail', '');
    }
    const artifact: Record<string, Object> | null = objOf(rec['artifact']);
    if (artifact !== null) {
      outRoom.hasArtifact = true;
      outRoom.artifactOk = artifact['ok'] === true;
      outRoom.artifactDetail = strOf(artifact, 'detail', '');
    }
    out.push(outRoom);
  }
  return out;
}

function parseSelfCheckLevel(rec: Record<string, Object>): AtSelfCheckLevel {
  const list: AtSelfCheckItem[] = [];
  const checks: Object | undefined = rec['checks'];
  if (Array.isArray(checks)) {
    const arr: Object[] = checks as Object[];
    for (let i = 0; i < arr.length; i++) {
      if (arr[i] !== null && typeof arr[i] === 'object') {
        list.push(parseSelfCheckItem(arr[i] as Record<string, Object>));
      }
    }
  }
  const out: AtSelfCheckLevel = {
    level: strOf(rec, 'level', ''),
    ok: rec['ok'] === true,
    checks: list,
    rooms: parseSelfCheckRooms(arrOf(rec, 'rooms'))
  };
  return out;
}

export async function runSelfCheck(conn: AtConnection, level: string): Promise<AtSelfCheckResult> {
  const resp: http.HttpResponse =
    await doAtRequest(`/selfcheck/${level}`, http.RequestMethod.POST, null, conn);
  if (!okOf(resp)) {
    throw new AtHttpError(resp.responseCode, detailOf(resp));
  }
  const raw: Record<string, Object> = jsonOf(resp);
  const out: AtSelfCheckResult = { ok: raw['ok'] === true, levels: [], summary: {}, rooms: [] };
  const levels: Object | undefined = raw['levels'];
  if (Array.isArray(levels)) {
    const arr: Object[] = levels as Object[];
    for (let i = 0; i < arr.length; i++) {
      if (arr[i] !== null && typeof arr[i] === 'object') {
        out.levels.push(parseSelfCheckLevel(arr[i] as Record<string, Object>));
      }
    }
  }
  // 单级形态（无 levels，checks 直接在顶层）
  if (out.levels.length === 0 && Array.isArray(raw['checks'])) {
    out.levels.push(parseSelfCheckLevel(raw));
  }
  const summary: Record<string, Object> | null = objOf(raw['summary']);
  if (summary !== null) {
    const keys: string[] = Object.keys(summary);
    for (let i = 0; i < keys.length; i++) {
      out.summary[keys[i]] = strOf(summary, keys[i], '');
    }
  }
  out.rooms = parseSelfCheckRooms(arrOf(raw, 'rooms'));
  return out;
}

// epoch s → 'yyyy-MM-dd HH:mm'（本地时区；0/未知返回空串）
export function formatEpochSeconds(epochSec: number): string {
  if (epochSec <= 0) {
    return '';
  }
  const d: Date = new Date(epochSec * 1000);
  const p = (n: number): string => (n < 10 ? `0${n}` : `${n}`);
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}`;
}
