/*
 * 添加账号 / 统一入口 内网+外网地址、地址模式保留、http(s) 自动识别
 * （「添加账号那里，哪怕是统一地址，也有内网和外网地址的，固定内外网和自动也不能丢，
 *  还有 http(s) 自动识别」）。
 *
 * 全部读真实源码执行（Node 24 stripTypeScriptTypes；不联网/不碰设备/不绑定 git 提交号）：
 *   1) 地址模型（真实 ConnectionStore 抽取）：entryUrlWan 双槽派生 [内网, 外网]、固定/自动槽位
 *      语义（真实 AtLocalCore pinnedUrl/orderedAddresses）、旧配置 wire 逐字节不变、双槽 roundtrip、
 *      清空外网槽、connectionAddrScope/connectionScopeKey、导入 schema 预校验；
 *   2) 统一入口 PUT /config 合并（真实 cfgHandlers.handlePutConfig + 真实 cfgAddress）：
 *      旧单入口/旧分地址 0 回归、双槽写入/清空/切回分地址、address_mode 快捷写、同 server 补/删
 *      外网槽不登出（Matrix 会话/controller token/identity 保留 + 指纹重签）、换部署仍清旧凭据；
 *   3) AccountScope（真实）：serverKey/scopeId 含外网入口、槽位互换同 scope、同 server 地址集兼容；
 *   4) 添加账号地址纯逻辑（真实 accountAddr）：预填/归一/校验矩阵（统一入口 + 分地址 + 槽位语义）；
 *   5) http(s) 自动识别（真实 AddressDetect）：显式协议保留/非法 scheme/无协议探测矩阵/端口启发/
 *      IP·localhost→http、域名→https 兜底/路径与 /api 后缀保留/空格/超时透传；
 *   6) 设置页纯逻辑（真实 settingsForm + settingsText）：双槽回填/保存体（旧单入口与旧分地址逐字节
 *      对照）/校验/隐藏其它地址/识别提示；
 *   7) AccountStore（真实 AccountStore + 内存 prefs/vault/AtLocalCore stub）：旧账号文档零迁移、
 *      双槽 + 地址模式 + 分地址槽保存/切换/退出还原、补外网入口的同 server 档案迁移（vault 凭据
 *      随迁、不重复行）、损坏容错、addAccount 新旧路径（统一入口/分地址/同 server 复用/固定模式）；
 *   8) 源码/i18n 接线断言 + 无 L3 残留。
 */
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { src, ETS, stripImports, stripTypes, stripComments, extractFn, makeHolder, writeGenModule, installI18nStub } from './lib.mjs';

// ── 公共工具 ────────────────────────────────────────────────────────────

function constDecl(source, name) {
  const re = new RegExp(`^(?:export\\s+)?const ${name}\\b[^=]*=\\s*[\\s\\S]*?;\\s*$`, 'm');
  const m = re.exec(source);
  return m ? m[0].replace(/^export\s+/, '') : '';
}

// 连接族纯函数迁至 services/connection-store/*——源码抽取覆盖「壳 + 子模块」全族
function connFamilySrc() {
  return [src('services/ConnectionStore.ets'),
    src('services/connection-store/connectionWire.ets'),
    src('services/connection-store/connectionVault.ets'),
    src('services/connection-store/connectionImport.ets')].join('\n');
}
function acctFamilySrc() {
  return [src('services/AccountStore.ets'),
    src('services/account-store/accountProfile.ets'),
    src('services/account-store/accountAuth.ets'),
    src('services/account-store/accountVault.ets')].join('\n');
}
// 壳含 `export {...} from './account-store/...';` 再导出行——生成模块无该子模块路径，
// 整行剔除（壳引用的全部名字由拼接源 + stubs 提供）
function stripReexports(s) {
  return s.replace(/^export\s*\{[\s\S]*?\}\s*from\s*'[^']+';\s*\n/gm, '');
}

function mustFn(source, name) {
  const f = extractFn(source, name);
  if (!f) {
    throw new Error(`源码抽取失败：${name}`);
  }
  return f;
}

async function loadPure() {
  const js = (s) => stripTypes(stripImports(s));
  const jsonUtil = await writeGenModule('a8-json-util.mjs', js(src('services/JsonUtil.ets')));
  const roleLevel = await writeGenModule('a8-role-level.mjs', js(src('services/RoleLevel.ets')));
  const logRedact = await writeGenModule('a8-log-redact.mjs', js(src('services/LogRedact.ets')));
  const errorText = await writeGenModule('a8-error-text.mjs', js(src('services/ErrorText.ets')));
  const addrVal = await writeGenModule('a8-addr-validation.mjs', js(src('components/settings/AddrValidation.ets')));
  const cfgTypes = await writeGenModule('a8-cfg-types.mjs', js(src('services/local/config/cfgTypes.ets')));
  return { jsonUtil, roleLevel, logRedact, errorText, addrVal, cfgTypes };
}

// ── 1) 地址模型（真实 ConnectionStore 函数）────────────────────────────────

const MODEL_FNS = ['stripTailSlash', 'normalizeEntryUrl', 'normalizeEntrySlotUrls', 'copyAuth',
  'deriveEntryAddressesDualWithAuth', 'deriveEntryAddressesDual',
  'deriveEntryAddresses', 'normalizeAddressMode', 'controllerAddrSignature', 'connectionAddrScope',
  'connectionScopeKey', 'emptyMyIdentity', 'shiftWanSolo', 'parseAddressAuth', 'parseAddress', 'addrList', 'parseMyIdentity',
  'identityToWire', 'connectionFromWire', 'addressToWire', 'entryAuthToWire', 'addrListToWireOf', 'addrListToWire', 'wireOf',
  'toWire', 'toWireForStorage', 'emptyConnection', 'hasMatrixIdentity', 'connLabel', 'importTypeLabel',
  'importRedactedEntries', 'importRedactedTop', 'validateConfigImportText'];

function loadConnModel(pure) {
  const cs = connFamilySrc();
  const body = [
    constDecl(cs, 'REDACTED'),
    constDecl(cs, 'IMPORT_LIST_KEYS'),
    constDecl(cs, 'IMPORT_STR_KEYS'),
    constDecl(cs, 'IMPORT_OBJ_KEYS'),
    constDecl(cs, 'IMPORT_KNOWN_KEYS'),
    ...MODEL_FNS.map((n) => mustFn(cs, n)),
    `return { ${MODEL_FNS.join(', ')} };`
  ].join('\n');
  return makeHolder(['strOf', 'strArrOf', 'boolOf', 'numOf', 'objOf', 'arrOf', 'normalizeRoleLevel'], body)(
    pure.jsonUtil.strOf, pure.jsonUtil.strArrOf, pure.jsonUtil.boolOf, pure.jsonUtil.numOf,
    pure.jsonUtil.objOf, pure.jsonUtil.arrOf, pure.roleLevel.normalizeRoleLevel);
}

// ── 3) AccountScope（真实纯函数块）──────────────────────────────────────

const SCOPE_PREAMBLE = `
function __stripTail(v) { let s = v; while (s.length > 0 && s.charAt(s.length - 1) === '/') { s = s.substring(0, s.length - 1); } return s; }
function normalizeEntryUrl(raw) {
  let s = __stripTail(String(raw || '').trim());
  const lower = s.toLowerCase();
  if (lower.endsWith('/api/v1')) { s = __stripTail(s.substring(0, s.length - 7)); }
  else if (lower.endsWith('/api')) { s = __stripTail(s.substring(0, s.length - 4)); }
  return s;
}
`;

async function loadScope() {
  const scopeSrc = src('services/AccountScope.ets');
  const start = scopeSrc.indexOf('export interface ServerAddressSets');
  const end = scopeSrc.indexOf('\n/**\n * 连接作用域变化统一处理');
  if (start < 0 || end <= start) {
    throw new Error('AccountScope 纯函数块定位失败');
  }
  return writeGenModule('a8-scope.mjs', stripTypes(SCOPE_PREAMBLE + scopeSrc.slice(start, end)));
}

// ── 固定/自动槽位语义（真实 AtLocalCore pinnedUrl/orderedAddresses）────────

const PINNED_FNS = ['familyList', 'isHole', 'nonHole', 'pinnedUrl', 'pinnedNote', 'orderedAddresses',
  'verifyOrderAddresses', 'markWorking', 'getWorking', 'pickAddress', 'effectiveUrl'];

function loadPinned() {
  const core = src('services/local/AtLocalCore.ets');
  const body = [
    "const workingCache = { 'matrix': '', 'controller': '', 'sglang': '', 'gateway': '' };",
    ...PINNED_FNS.map((n) => mustFn(core, n)),
    `return { ${PINNED_FNS.join(', ')} };`
  ].join('\n');
  return makeHolder([], body)();
}

// ── 5) http(s) 自动识别（真实 AddressDetect + 真实 AddrValidation）──────────

async function loadDetect() {
  const code = 'const http = { RequestMethod: { GET: "GET" } };\n' +
    'async function httpOnce(opts) { throw new Error("offline"); }\n' +
    stripTypes(stripImports(src('components/settings/AddrValidation.ets'))) + '\n' +
    stripTypes(stripImports(src('services/local/config/AddressDetect.ets')));
  return writeGenModule('a8-detect.mjs', code);
}

// ── 4) 添加账号地址纯逻辑（真实 accountAddr + 真实 AddrValidation）──────────

function connAddrFns(cs) {
  return [constDecl(cs, 'REDACTED'), mustFn(cs, 'stripTailSlash'), mustFn(cs, 'normalizeEntryUrl'),
    mustFn(cs, 'normalizeAddressMode')].join('\n');
}

async function loadAccountAddr() {
  const cs = connFamilySrc();
  const code = stripTypes(stripImports(src('components/settings/AddrValidation.ets'))) + '\n' +
    stripTypes(connAddrFns(cs)) + '\n' +
    stripTypes(stripImports(src('services/settings/accountAddr.ets')));
  return writeGenModule('a8-account-addr.mjs', code);
}

// ── 6) 设置页纯逻辑（真实 settingsForm + settingsText + AddressDetect）──────

async function loadSettings(pure) {
  const cs = connFamilySrc();
  const atCfg = src('services/AtConfig.ets');
  const stubs = `
const $r = (k) => String(k);
function t(k) { return String(k); }
function tf(k, ...args) { return String(k) + ':' + args.join('|'); }
const http = { RequestMethod: { GET: 'GET' } };
async function httpOnce(opts) { throw new Error('offline'); }
export class AddrAuthDraft { constructor() { this.type = 'none'; this.username = ''; this.secret = ''; this.stored = false; } }
`;
  const modelPart = stripTypes([
    constDecl(cs, 'REDACTED'), mustFn(cs, 'stripTailSlash'), mustFn(cs, 'normalizeEntryUrl'),
    mustFn(cs, 'normalizeEntrySlotUrls'), mustFn(cs, 'copyAuth'), mustFn(cs, 'deriveEntryAddressesDualWithAuth'),
    mustFn(cs, 'deriveEntryAddressesDual'),
    mustFn(cs, 'deriveEntryAddresses'), mustFn(cs, 'normalizeAddressMode'),
    mustFn(cs, 'addressToWire'), mustFn(cs, 'entryAuthToWire'), mustFn(cs, 'addrListToWireOf'), mustFn(cs, 'addrListToWire')
  ].join('\n'));
  const atCfgPart = stripTypes([
    mustFn(atCfg, 'entryIntentKind'), mustFn(atCfg, 'buildAuthObj'), mustFn(atCfg, 'buildEntry'),
    mustFn(atCfg, 'buildAddrEntries')
  ].join('\n'));
  const code = stubs +
    stripTypes(stripImports(src('services/JsonUtil.ets'))) + '\n' +
    stripTypes(stripImports(src('services/RoleLevel.ets'))) + '\n' +
    stripTypes(stripImports(src('components/settings/AddrValidation.ets'))) + '\n' +
    modelPart + '\n' + atCfgPart + '\n' +
    stripTypes(stripImports(src('services/local/config/AddressDetect.ets'))) + '\n' +
    stripTypes(stripImports(src('services/settings/settingsForm.ets'))) + '\n' +
    stripTypes(stripImports(src('services/settings/settingsText.ets')));
  return writeGenModule('a8-settings.mjs', code);
}

// ── 7) AccountStore（真实 AccountStore + 真实 AccountScope/accountAddr；IO 用内存 stub）──

const ACCOUNT_STUBS = `
const preferences = {
  async getPreferences(ctx, name) {
    const m = globalThis.__A8.prefs;
    if (!m.has(name)) { m.set(name, new Map()); }
    const p = m.get(name);
    return {
      async get(k, d) { return p.has(k) ? p.get(k) : d; },
      async put(k, v) { p.set(k, v); },
      async delete(k) { p.delete(k); },
      async flush() {}
    };
  }
};
const http = { RequestMethod: { POST: 'POST', GET: 'GET', HEAD: 'HEAD' } };
const hilog = {
  info: (...a) => { globalThis.__A8.logs.push(a.map((x) => String(x)).join(' ')); },
  warn: (...a) => { globalThis.__A8.logs.push(a.map((x) => String(x)).join(' ')); },
  error: (...a) => { globalThis.__A8.logs.push(a.map((x) => String(x)).join(' ')); },
  debug: (...a) => { globalThis.__A8.logs.push(a.map((x) => String(x)).join(' ')); }
};
const SECRET_KIND_MATRIX_TOKEN = 'matrixToken';
const SECRET_KIND_CONTROLLER_TOKEN = 'controllerToken';
const SECRET_KIND_ADMIN_PASSWORD = 'adminPassword';
const SECRET_KIND_CONSOLE_SESSION = 'consoleSession';
function accountVaultAlias(scope, kind) { return 'at:vault:' + scope + ':account:' + kind; }
async function putSecret(alias, value) { globalThis.__A8.vault.set(alias, value); }
async function getSecret(alias) { return globalThis.__A8.vault.has(alias) ? globalThis.__A8.vault.get(alias) : null; }
async function removeSecret(alias) { globalThis.__A8.vault.delete(alias); }
function getCoreContext() { return globalThis.__A8.ctx; }
function setMatrixAuthStatus(s) { globalThis.__A8.matrixAuthStatus = s; }
async function dialMatrix(conn, path, query, method, body, rawBody, contentType, binary, readMs) {
  return globalThis.__A8.dialMatrix(conn, path, query, method, body, rawBody, contentType, binary, readMs);
}
function describeAtError(label, e) { return e && e.message ? e.message : String(e); }
// 登录诊断（AtLoginDiag.matrixPasswordLogin 最小桩）：拨号仍走全局 dialMatrix 桩 →
// 既有用例的 dialMatrix 覆写照常生效；结果按新契约（kind/text/status）映射。
async function matrixPasswordLogin(conn, user, password) {
  const payload = { type: 'm.login.password', identifier: { type: 'm.id.user', user: user }, password: password, initial_device_display_name: 'AgentTeams Harmony' };
  let resp;
  try {
    resp = await dialMatrix(conn, '_matrix/client/v3/login', '', 'POST', JSON.stringify(payload), null, 'application/json', false, 20000);
  } catch (e) {
    return { ok: false, kind: 'network', status: 0, text: '', detail: String(e && e.message ? e.message : e), retryAfter: 0, userId: '', accessToken: '', deviceId: '' };
  }
  if (resp.responseCode === 429) {
    return { ok: false, kind: 'rate_limited', status: 429, text: t($r('app.string.at_login_err_rate_limited')), detail: '', retryAfter: 0, userId: '', accessToken: '', deviceId: '' };
  }
  if (resp.responseCode === 401 || resp.responseCode === 403) {
    return { ok: false, kind: 'auth', status: resp.responseCode, text: t($r('app.string.at_login_err_bad_creds')), detail: '', retryAfter: 0, userId: '', accessToken: '', deviceId: '' };
  }
  if (resp.responseCode >= 400) {
    return { ok: false, kind: 'http', status: resp.responseCode, detail: 'HTTP ' + resp.responseCode, text: '', retryAfter: 0, userId: '', accessToken: '', deviceId: '' };
  }
  let data = null;
  try { data = JSON.parse(resp.result); } catch (e) { data = null; }
  if (!data || typeof data !== 'object') {
    return { ok: false, kind: 'bad_json', status: resp.responseCode, detail: String(resp.result || '').slice(0, 200), text: '', retryAfter: 0, userId: '', accessToken: '', deviceId: '' };
  }
  const userId = String(data.user_id || '').trim();
  const accessToken = String(data.access_token || '').trim();
  const deviceId = String(data.device_id || '').trim();
  if (!userId || !accessToken) {
    return { ok: false, kind: 'missing', status: resp.responseCode, detail: '', text: '', retryAfter: 0, userId: '', accessToken: '', deviceId: '' };
  }
  return { ok: true, kind: 'ok', status: 200, text: '', detail: '', retryAfter: 0, userId: userId, accessToken: accessToken, deviceId: deviceId };
}
function syncRestart(reason) { globalThis.__A8.syncRestarts.push(reason); }
function invalidateDataCaches(reason) { globalThis.__A8.invalidations.push(reason); }
async function accountClearAll(scope) { globalThis.__A8.clearedAccounts.push(scope); }
async function atcClearAccount(scope) { globalThis.__A8.clearedAtc.push(scope); }
async function clearStaleControllerToken(ctx, conn) {}
async function loadConnection(ctx) {
  const d = globalThis.__A8.disk;
  return d ? JSON.parse(JSON.stringify(d)) : null;
}
async function saveConnection(ctx, conn, bypass) {
  globalThis.__A8.saves.push(JSON.parse(JSON.stringify(conn)));
  globalThis.__A8.disk = JSON.parse(JSON.stringify(conn));
}
async function clearConnection(ctx) { globalThis.__A8.disk = null; }
async function refreshMyIdentity() {
  const d = globalThis.__A8.disk;
  const base = globalThis.__A8.nextIdentity || { state: 'none' };
  const me = {
    state: 'none', name: '', permissionLevel: 0, hasPermissionLevel: false, accessibleTeams: [],
    accessibleWorkers: [], capabilities: [], userId: '', controllerSignature: '', error: '', resolvedAtMs: 0
  };
  for (const k of Object.keys(base)) { me[k] = base[k]; }
  if (d) {
    me.userId = d.matrix.userId;
    me.controllerSignature = controllerAddrSignature(d);
    d.identity = JSON.parse(JSON.stringify(me));
  }
  return me;
}
`;

async function loadAccountStore() {
  const cs = connFamilySrc();
  const scopeSrc = src('services/AccountScope.ets');
  const scopeStart = scopeSrc.indexOf('export interface ServerAddressSets');
  const scopeEnd = scopeSrc.indexOf('\n/**\n * 连接作用域变化统一处理');
  const scopeBlock = scopeSrc.slice(scopeStart, scopeEnd);
  const modelPart = stripTypes([
    constDecl(cs, 'REDACTED'), mustFn(cs, 'stripTailSlash'), mustFn(cs, 'normalizeEntryUrl'),
    mustFn(cs, 'normalizeEntrySlotUrls'), mustFn(cs, 'copyAuth'), mustFn(cs, 'deriveEntryAddressesDualWithAuth'),
    mustFn(cs, 'deriveEntryAddressesDual'),
    mustFn(cs, 'normalizeAddressMode'), mustFn(cs, 'controllerAddrSignature'),
    mustFn(cs, 'emptyMyIdentity'), mustFn(cs, 'emptyConnection'),
    mustFn(cs, 'hasMatrixIdentity'), mustFn(cs, 'connLabel')
  ].join('\n'));
  const code = ACCOUNT_STUBS +
    stripTypes(stripImports(src('services/JsonUtil.ets'))) + '\n' +
    stripTypes(stripImports(src('services/ErrorText.ets'))) + '\n' +
    stripTypes(stripImports(src('services/LogRedact.ets'))) + '\n' +
    stripTypes(stripImports(src('services/RoleLevel.ets'))) + '\n' +
    stripTypes(stripImports(src('components/settings/AddrValidation.ets'))) + '\n' +
    modelPart + '\n' + stripTypes(scopeBlock) + '\n' +
    stripTypes(stripImports(src('services/settings/accountAddr.ets'))) + '\n' +
    // 嵌入「壳 + account-store 三子模块」全族（原单体已拆分；行为零变化）
    stripTypes(stripReexports(stripImports(acctFamilySrc())));
  return writeGenModule('a8-account-store.mjs', code);
}

// ── 2b) PUT /config 合并（真实 cfgHandlers.handlePutConfig + 真实 cfgAddress；IO 用内存 stub）──

const PUT_STUBS = `
const http = { RequestMethod: { GET: 'GET', POST: 'POST' } };
function __p() { return globalThis.__PUT; }
async function loadConnection(ctx) { return __p().disk; }
async function saveConnection(ctx, conn, force) {
  __p().disk = JSON.parse(JSON.stringify(conn));
  __p().saves.push(JSON.parse(JSON.stringify(conn)));
}
function getCoreContext() { return {}; }
function errorResp(code, detail) { return { responseCode: code, result: JSON.stringify({ detail: detail }) }; }
function jsonOk(data) { return { responseCode: 200, result: JSON.stringify(data) }; }
function getConsoleSessionExpired() { return false; }
function getMatrixAuthStatus() { return 'valid'; }
function setMatrixAuthStatus(s) { __p().matrixAuthStatus = s; }
function syncRestart(r) { __p().restarts.push(r); }
function invalidateDataCaches(r) { __p().invalidations.push(r); }
function scopeIdentityOf(c) { return c && c.identity ? c.identity : null; }
function scopeLevelOf(id) { return id && id.state === 'ok' && id.hasPermissionLevel ? id.permissionLevel : 0; }
function authHeadersOf(auth) { return {}; }
function baseUrlOf(a) { return typeof a === 'string' ? a : a.url; }
function classifyError(e) { return 'net'; }
async function httpOnce(o) { return { code: 200, text: '{}' }; }
function markWorking(f, u) {}
function orderedAddresses(c, f) { return []; }
function pinnedNote(c, f) { return ''; }
function effectiveUrl(c, family) {
  const list = family === 'matrix' ? c.matrixHomeservers
    : family === 'controller' ? c.controllerUrls : family === 'sglang' ? c.sglangUrls : c.gatewayAdminUrls;
  const nonEmpty = list.filter((a) => a.url && a.url.trim());
  if (nonEmpty.length === 0) { return ''; }
  if (c.addressMode === 'lan' || c.addressMode === 'wan') {
    const idx = c.addressMode === 'lan' ? 0 : 1;
    if (idx < list.length && list[idx].url && list[idx].url.trim()) { return list[idx].url; }
    return nonEmpty[0].url;
  }
  return nonEmpty[0].url;
}
function sanitizeToken(t) { return typeof t === 'string' ? t.trim() : ''; }
`;

const PUT_MODEL_FNS = ['stripTailSlash', 'normalizeEntryUrl', 'normalizeEntrySlotUrls', 'copyAuth',
  'deriveEntryAddressesDualWithAuth', 'deriveEntryAddressesDual',
  'deriveEntryAddresses', 'normalizeAddressMode', 'controllerAddrSignature', 'connectionAddrScope',
  'connectionScopeKey', 'emptyMyIdentity', 'shiftWanSolo', 'parseAddressAuth', 'parseAddress', 'addrList', 'parseMyIdentity',
  'identityToWire', 'connectionFromWire', 'addressToWire', 'entryAuthToWire', 'addrListToWireOf', 'addrListToWire', 'wireOf',
  'toWire', 'emptyConnection'];

async function loadPutConfig() {
  const cs = connFamilySrc();
  const modelPart = stripTypes([
    constDecl(cs, 'REDACTED'),
    ...PUT_MODEL_FNS.map((n) => mustFn(cs, n))
  ].join('\n'));
  const code = PUT_STUBS +
    stripTypes(stripImports(src('services/JsonUtil.ets'))) + '\n' +
    stripTypes(stripImports(src('services/RoleLevel.ets'))) + '\n' +
    stripTypes(stripImports(src('services/ErrorText.ets'))) + '\n' +
    stripTypes(stripImports(src('services/local/config/cfgTypes.ets'))) + '\n' +
    modelPart + '\n' +
    stripTypes(stripImports(src('services/local/config/cfgAddress.ets'))) + '\n' +
    stripTypes(stripImports(src('services/local/config/cfgHandlers.ets')));
  return writeGenModule('a8-put-config.mjs', code);
}

// ── 1b) 导入 shape 校验（真实 cfgImportExport.validateImportShape）──

function loadImportShape(pure) {
  const srcText = src('services/local/config/cfgImportExport.ets');
  const body = [
    mustFn(srcText, 'findRedactedEntryErrors'),
    mustFn(srcText, 'findRedactedPlaceholders'),
    mustFn(srcText, 'typeLabel'),
    mustFn(srcText, 'validateImportShape'),
    'return { validateImportShape };'
  ].join('\n');
  return makeHolder(['isObj', 'wireStr'], body)(pure.cfgTypes.isObj, pure.cfgTypes.wireStr);
}

function resetA8(overrides = {}) {
  globalThis.__A8 = {
    prefs: new Map(),
    vault: new Map(),
    logs: [],
    disk: null,
    ctx: {},
    saves: [],
    syncRestarts: [],
    invalidations: [],
    clearedAccounts: [],
    clearedAtc: [],
    matrixAuthStatus: '',
    dialMatrix: async () => ({ responseCode: 200, result: '{}' }),
    nextIdentity: null,
    ...overrides
  };
}

function prefsStore(name) {
  const m = globalThis.__A8.prefs;
  if (!m.has(name)) {
    m.set(name, new Map());
  }
  return m.get(name);
}

function seedAccountsDoc(doc) {
  const store = prefsStore('agentteams.accounts');
  store.set('agentteams.accounts.v2', JSON.stringify(doc));
  return store;
}

function readAccountsDoc() {
  const store = prefsStore('agentteams.accounts');
  const raw = store.get('agentteams.accounts.v2');
  return raw ? JSON.parse(raw) : null;
}

function vaultKey(scope, kind) {
  return `at:vault:${scope}:account:${kind}`;
}

function connOf(Model, spec) {
  const c = Model.emptyConnection();
  c.entryUrl = Model.normalizeEntryUrl(spec.entryUrl || '');
  c.entryUrlWan = Model.normalizeEntryUrl(spec.entryUrlWan || '');
  c.addressMode = Model.normalizeAddressMode(spec.addressMode || 'auto');
  if (c.entryUrl.length > 0 || c.entryUrlWan.length > 0) {
    const d = Model.deriveEntryAddressesDual(c.entryUrl, c.entryUrlWan);
    c.matrixHomeservers = d.matrixHomeservers;
    c.controllerUrls = d.controllerUrls;
  } else {
    c.matrixHomeservers = (spec.matrix || []).map((u) => ({ url: u, auth: null }));
    c.controllerUrls = (spec.controller || []).map((u) => ({ url: u, auth: null }));
  }
  c.matrix = { userId: spec.userId || '', accessToken: spec.matrixToken || '', deviceId: 'dev1' };
  c.controllerToken = spec.controllerToken || '';
  c.adminUsername = spec.adminUser || '';
  c.adminPassword = spec.adminPass || '';
  c.consoleSession = spec.consoleSession || '';
  c.gatewayAdminUrls = (spec.gateway || []).map((u) => ({ url: u, auth: null }));
  c.sglangUrls = (spec.sglang || []).map((u) => ({ url: u, auth: null }));
  if (spec.identity) {
    c.identity = spec.identity;
  }
  return c;
}

function identityOf(userId, level, sig, state = 'ok') {
  return {
    state, name: 'viewer', permissionLevel: level, hasPermissionLevel: level > 0,
    accessibleTeams: [], accessibleWorkers: [], capabilities: [], userId,
    controllerSignature: sig, error: '', resolvedAtMs: 1
  };
}

function accountDocEntry(fields) {
  return {
    scopeId: fields.scopeId,
    serverKey: fields.serverKey,
    label: fields.label || 'user',
    matrixUserId: fields.matrixUserId,
    matrixUser: fields.matrixUser || 'user',
    entryUrl: fields.entryUrl || '',
    entryUrlWan: fields.entryUrlWan === undefined ? '' : fields.entryUrlWan,
    addressMode: fields.addressMode || 'auto',
    controllerUrls: fields.controllerUrls || [],
    matrixUrls: fields.matrixUrls || [],
    deviceId: 'dev1',
    adminUsername: '',
    matrixTokenSet: !!fields.matrixTokenSet,
    controllerTokenSet: !!fields.controllerTokenSet,
    adminPasswordSet: !!fields.adminPasswordSet,
    consoleSessionSet: !!fields.consoleSessionSet,
    identity: fields.identity || identityOf(fields.matrixUserId, 0, ''),
    lastUsedAt: fields.lastUsedAt || 1
  };
}

// 旧版账号文档条目：无 entryUrlWan / addressMode 字段（验证零迁移兼容）
function oldDocEntry(fields) {
  const e = accountDocEntry(fields);
  delete e.entryUrlWan;
  delete e.addressMode;
  return e;
}

// ── 测试主体 ────────────────────────────────────────────────────────────

export async function run(t) {
  // AccountStore/导入 shape 文案已 i18n 化——Node 桩解析 base(zh) 值，行为断言口径不变
  installI18nStub();

  const pure = await loadPure();
  const Model = loadConnModel(pure);
  const Scope = await loadScope();
  const Pinned = loadPinned();
  const Detect = await loadDetect();
  const Addr = await loadAccountAddr();
  const Settings = await loadSettings(pure);
  const AS = await loadAccountStore();
  const P = await loadPutConfig();
  const ImportShape = loadImportShape(pure);

  // 期望 scopeId 常量（旧算法对 LAN-only / 分地址产出；仅在有外网入口时改变输入）
  const LAN = 'http://192.168.1.10:18080';
  const WAN = 'https://at.example.com';
  const ADMIN = '@test-admin:matrix.local';
  const SCOPE_ADMIN_LAN_ONLY = 'sea231f872e43:@test-admin:matrix.local';
  const SCOPE_ADMIN_DUAL = 's9cdcc5332a60:@test-admin:matrix.local';
  const SCOPE_OPS_LAN_ONLY = 'sea231f872e43:@test-ops:matrix.local';

  // ══════════════════════════════════════════════════════════════════════
  // 1. 地址模型：双槽派生 / 槽位语义 / wire 往返 / 旧配置逐字节不变
  // ══════════════════════════════════════════════════════════════════════
  t.eq('model: normalizeEntryUrl 去尾斜杠与 /api 后缀（旧行为）',
    [Model.normalizeEntryUrl(' http://hub:18080/ '), Model.normalizeEntryUrl('http://hub:18080/api/v1'),
      Model.normalizeEntryUrl('http://hub:18080/api'), Model.normalizeEntryUrl('http://hub/x/api/y')],
    ['http://hub:18080', 'http://hub:18080', 'http://hub:18080', 'http://hub/x/api/y']);
  t.eq('model: normalizeEntrySlotUrls 双槽各自归一',
    Model.normalizeEntrySlotUrls(` ${LAN}/api `, `${WAN}/api/v1/`), [LAN, WAN]);
  t.eq('model: normalizeAddressMode（auto/lan/wan/非法/空）',
    [Model.normalizeAddressMode('auto'), Model.normalizeAddressMode('lan'), Model.normalizeAddressMode('wan'),
      Model.normalizeAddressMode('LAN'), Model.normalizeAddressMode(''), Model.normalizeAddressMode('bogus')],
    ['auto', 'lan', 'wan', 'auto', 'auto', 'auto']);

  const dOld = Model.deriveEntryAddressesDual(LAN, '');
  t.eq('model: 旧单入口（只填内网）派生 = 改造前单入口', [
    dOld.entryUrl, dOld.entryUrlWan,
    dOld.controllerUrls.map((a) => a.url), dOld.matrixHomeservers.map((a) => a.url)
  ], [LAN, '', [LAN], [LAN]]);
  const dDual = Model.deriveEntryAddressesDual(`${LAN}/api`, `${WAN}/api/v1/`);
  t.eq('model: 双槽派生顺序 = [内网, 外网]（两槽都去 /api 后缀）', [
    dDual.entryUrl, dDual.entryUrlWan,
    dDual.controllerUrls.map((a) => a.url), dDual.matrixHomeservers.map((a) => a.url)
  ], [LAN, WAN, [LAN, WAN], [LAN, WAN]]);
  t.ok('model: 派生条目无逐地址凭据（统一入口走服务自身认证）',
    dDual.controllerUrls.every((a) => a.auth === null) && dDual.matrixHomeservers.every((a) => a.auth === null));
  t.eq('model: 仅外网入口（内网空）派生 = [外网]',
    [Model.deriveEntryAddressesDual('', WAN).entryUrl, Model.deriveEntryAddressesDual('', WAN).entryUrlWan,
      Model.deriveEntryAddressesDual('', WAN).matrixHomeservers.map((a) => a.url)], ['', WAN, [WAN]]);
  t.eq('model: 两槽同址去重（只留一个）',
    Model.deriveEntryAddressesDual(`${LAN}/`, LAN).matrixHomeservers.map((a) => a.url), [LAN]);
  t.eq('model: 双槽皆空 = 未启用统一入口（空列表）',
    [Model.deriveEntryAddressesDual('', '').entryUrl, Model.deriveEntryAddressesDual('', '').matrixHomeservers.length],
    ['', 0]);
  t.eq('model: 旧 deriveEntryAddresses(raw) 单入口兼容 = 改造前结果',
    [Model.deriveEntryAddresses(` ${LAN}/api/v1 `).entryUrl,
      Model.deriveEntryAddresses(LAN).matrixHomeservers.map((a) => a.url)], [LAN, [LAN]]);

  // wire 往返：旧单入口配置 = 旧 wire 字节（无 entry_url_wan）
  const oldSingleWire = {
    matrix_homeservers: [LAN], controller_urls: [LAN], controller_token: '', admin_username: '',
    admin_password: '', gateway_admin_urls: [], console_session: '',
    sglang: { enabled: false, urls: [] }, address_mode: 'auto',
    matrix: { user_id: '@u:ex', access_token: '', device_id: '' },
    configSavedAtMs: 0, entry_url: LAN, config_schema: 'single'
  };
  const connOldSingle = Model.connectionFromWire(JSON.parse(JSON.stringify(oldSingleWire)));
  t.eq('model: 旧单入口读盘 → entryUrl=内网槽/entryUrlWan 空/派生列表 [LAN]', [
    connOldSingle.entryUrl, connOldSingle.entryUrlWan,
    connOldSingle.matrixHomeservers.map((a) => a.url), connOldSingle.controllerUrls.map((a) => a.url)
  ], [LAN, '', [LAN], [LAN]]);
  const wireOldSingle = Model.toWire(connOldSingle);
  t.ok('model: 旧单入口回写不含 entry_url_wan（字节与旧版一致）', !('entry_url_wan' in wireOldSingle));
  t.eq('model: 旧单入口回写键序（entry_url/config_schema 仍在末尾）',
    Object.keys(wireOldSingle).slice(-2), ['entry_url', 'config_schema']);
  t.eq('model: 旧单入口 wire 往返逐字节稳定',
    JSON.stringify(Model.toWire(Model.connectionFromWire(JSON.parse(JSON.stringify(wireOldSingle))))),
    JSON.stringify(wireOldSingle));

  // 旧分地址配置：无 entry 键、列表原样（含空槽）
  const oldSplitWire = {
    matrix_homeservers: ['http://mx.lan:8008', 'http://mx.wan:8008'],
    controller_urls: ['http://ctl.lan:18080', ''],
    controller_token: '', admin_username: '', admin_password: '', gateway_admin_urls: ['http://gw:8080'],
    console_session: '', sglang: { enabled: true, urls: ['http://sg:30000'] }, address_mode: 'wan',
    matrix: { user_id: '@u:ex', access_token: '', device_id: 'd' }, configSavedAtMs: 0,
    custom_legacy_key: { keep: true }
  };
  const connOldSplit = Model.connectionFromWire(JSON.parse(JSON.stringify(oldSplitWire)));
  t.eq('model: 旧分地址读盘（无 entry 键 → 列表原样、地址模式保留、空槽保留）', [
    connOldSplit.entryUrl, connOldSplit.entryUrlWan, connOldSplit.addressMode,
    connOldSplit.matrixHomeservers.map((a) => a.url), connOldSplit.controllerUrls.map((a) => a.url)
  ], ['', '', 'wan', ['http://mx.lan:8008', 'http://mx.wan:8008'], ['http://ctl.lan:18080', '']]);
  const wireOldSplit = Model.toWire(connOldSplit);
  t.ok('model: 旧分地址回写无 entry_url/entry_url_wan/config_schema（不凭空多键）',
    !('entry_url' in wireOldSplit) && !('entry_url_wan' in wireOldSplit) && !('config_schema' in wireOldSplit));
  t.eq('model: 旧分地址 wire 往返逐字节稳定（含未建模直通键）',
    JSON.stringify(Model.toWire(Model.connectionFromWire(JSON.parse(JSON.stringify(wireOldSplit))))),
    JSON.stringify(wireOldSplit));

  // 新双槽 wire 往返 / WAN-only / 清空外网
  const dualWire = {
    ...JSON.parse(JSON.stringify(oldSplitWire)),
    matrix_homeservers: ['http://stale:1'], controller_urls: ['http://stale:2'],
    entry_url: `${LAN}/`, entry_url_wan: `${WAN}/api/v1`, config_schema: 'single'
  };
  delete dualWire.custom_legacy_key;
  const connDual = Model.connectionFromWire(dualWire);
  t.eq('model: 双槽 wire 读盘（entry 双槽覆盖旧列表；派生 [内网, 外网]）', [
    connDual.entryUrl, connDual.entryUrlWan, connDual.matrixHomeservers.map((a) => a.url),
    connDual.controllerUrls.map((a) => a.url), connDual.extraKeys['custom_legacy_key']
  ], [LAN, WAN, [LAN, WAN], [LAN, WAN], undefined]);
  const wireDual = Model.toWire(connDual);
  t.eq('model: 双槽回写 entry_url=内网 / entry_url_wan=外网 / config_schema=single',
    [wireDual['entry_url'], wireDual['entry_url_wan'], wireDual['config_schema']], [LAN, WAN, 'single']);
  t.eq('model: 双槽 wire 往返逐字节稳定',
    JSON.stringify(Model.toWire(Model.connectionFromWire(JSON.parse(JSON.stringify(wireDual))))),
    JSON.stringify(wireDual));
  // 清空外网槽（保留内网）：回写不再带 entry_url_wan
  const connLanAfterClear = Model.connectionFromWire(JSON.parse(JSON.stringify(wireDual)));
  connLanAfterClear.entryUrlWan = '';
  connLanAfterClear.matrixHomeservers = [connLanAfterClear.matrixHomeservers[0]];
  connLanAfterClear.controllerUrls = [connLanAfterClear.controllerUrls[0]];
  const wireCleared = Model.toWire(connLanAfterClear);
  t.ok('model: 清空外网槽 → 回写无 entry_url_wan、entry_url 仍在、schema 仍 single',
    !('entry_url_wan' in wireCleared) && wireCleared['entry_url'] === LAN && wireCleared['config_schema'] === 'single');
  // 双槽皆清 → 回分地址形态（无 entry 键）
  const connSplitAgain = Model.connectionFromWire(JSON.parse(JSON.stringify(wireDual)));
  connSplitAgain.entryUrl = '';
  connSplitAgain.entryUrlWan = '';
  const wireSplitAgain = Model.toWire(connSplitAgain);
  t.ok('model: 双槽清空 → 回写无 entry 键（回分地址形态）',
    !('entry_url' in wireSplitAgain) && !('entry_url_wan' in wireSplitAgain) && !('config_schema' in wireSplitAgain));
  // 仅外网入口 wire
  const connWanOnly = Model.connectionFromWire({ entry_url_wan: `${WAN}/`, matrix_homeservers: [], controller_urls: [] });
  t.eq('model: 仅外网入口 wire 读盘 → unified、派生 [WAN]',
    [connWanOnly.entryUrl, connWanOnly.entryUrlWan, connWanOnly.matrixHomeservers.map((a) => a.url)], ['', WAN, [WAN]]);
  const wireWanOnly = Model.toWire(connWanOnly);
  t.eq('model: 仅外网入口回写 entry_url 空 + entry_url_wan + config_schema single',
    [wireWanOnly['entry_url'], wireWanOnly['entry_url_wan'], wireWanOnly['config_schema']], ['', WAN, 'single']);
  t.eq('model: 仅外网入口 wire 往返稳定',
    JSON.stringify(Model.toWire(Model.connectionFromWire(JSON.parse(JSON.stringify(wireWanOnly))))),
    JSON.stringify(wireWanOnly));
  // entry_url_wan 不进 extraKeys（模型承接）
  t.ok('model: entry_url_wan 由模型承接（不进 extraKeys 直通）',
    !('entry_url_wan' in connDual.extraKeys) && !('entry_url' in connDual.extraKeys));
  // 旧 wan 档压紧态归一保持（shiftWanSolo 旧行为不变）
  const connCompressedWan = Model.connectionFromWire({
    matrix_homeservers: ['http://only-wan:8008'], controller_urls: ['http://only-ctl-wan:18080'],
    address_mode: 'wan', gateway_admin_urls: []
  });
  t.eq('model: 旧 wan 档压紧单条 → 移到槽 1（shiftWanSolo 旧行为不变）', [
    connCompressedWan.matrixHomeservers.map((a) => a.url), connCompressedWan.controllerUrls.map((a) => a.url)
  ], [['', 'http://only-wan:8008'], ['', 'http://only-ctl-wan:18080']]);
  // 空配置默认值
  t.eq('model: emptyConnection entryUrlWan 空 / addressMode auto',
    [Model.emptyConnection().entryUrlWan, Model.emptyConnection().addressMode], ['', 'auto']);

  // 连接地址作用域：旧配置拼串不变；外网入口参与
  const scopeConnLan = connOf(Model, { entryUrl: LAN, userId: ADMIN });
  const scopeConnDual = connOf(Model, { entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN });
  t.eq('model: 旧单入口 connectionAddrScope = 旧格式（无外网行）',
    Model.connectionAddrScope(scopeConnLan), `${LAN}\n${LAN}\n${LAN}`);
  t.eq('model: 双槽 connectionAddrScope 追加外网行 + controller 指纹含 [内网, 外网]',
    Model.connectionAddrScope(scopeConnDual), `${LAN}\n${LAN}|${WAN}\n${LAN}|${WAN}\n${WAN}`);
  t.ok('model: 补外网入口 → connectionScopeKey 变化（在途请求/内存态隔离）',
    Model.connectionScopeKey(scopeConnLan) !== Model.connectionScopeKey(scopeConnDual));
  t.ok('model: 槽位互换 → controller 指纹/作用域随顺序变化（保序口径）',
    Model.connectionAddrScope(connOf(Model, { entryUrl: WAN, entryUrlWan: LAN, userId: ADMIN })) !==
    Model.connectionAddrScope(scopeConnDual));
  t.eq('model: 空连接 scope 空串', Model.connectionAddrScope(null), '');

  // 导入 schema 预校验：接受双槽导出、类型错误仍拒
  t.eq('model: validateConfigImportText 接受双槽导出 wire', Model.validateConfigImportText(JSON.stringify(wireDual)), []);
  t.eq('model: validateConfigImportText 接受旧单入口导出 wire',
    Model.validateConfigImportText(JSON.stringify(wireOldSingle)), []);
  const badWanType = JSON.parse(JSON.stringify(wireDual));
  badWanType.entry_url_wan = 123;
  t.ok('model: validateConfigImportText 拒绝 entry_url_wan 非 string',
    Model.validateConfigImportText(JSON.stringify(badWanType)).some((e) => e.includes('entry_url_wan 应为 string')));
  const badEntryType = JSON.parse(JSON.stringify(wireDual));
  badEntryType.entry_url = ['x'];
  t.ok('model: validateConfigImportText 拒绝 entry_url 非 string',
    Model.validateConfigImportText(JSON.stringify(badEntryType)).some((e) => e.includes('entry_url 应为 string')));
  t.ok('model: 导入 schema 已知键包含 entry_url_wan（双槽导出可识别）',
    connFamilySrc().includes("'entry_url_wan'") &&
    src('services/local/config/cfgImportExport.ets').includes("'entry_url_wan'"));
  // 导入 shape 校验（真实 cfgImportExport.validateImportShape）：双槽导出可导入、类型错/脱敏占位仍拒
  t.eq('model: 导入 shape 接受双槽导出 wire（entry_url/entry_url_wan/config_schema）',
    ImportShape.validateImportShape(JSON.parse(JSON.stringify(wireDual))), []);
  t.eq('model: 导入 shape 接受旧单入口导出 wire（0 回归）',
    ImportShape.validateImportShape(JSON.parse(JSON.stringify(wireOldSingle))), []);
  t.eq('model: 导入 shape 接受旧分地址导出 wire（含直通键，0 回归）',
    ImportShape.validateImportShape(JSON.parse(JSON.stringify(wireOldSplit))), []);
  const badShapeWan = JSON.parse(JSON.stringify(wireDual));
  badShapeWan.entry_url_wan = 123;
  t.ok('model: 导入 shape 拒绝 entry_url_wan 非 string',
    ImportShape.validateImportShape(badShapeWan).some((e) => e.includes('entry_url_wan 应为 string')));
  const badShapeEntry = JSON.parse(JSON.stringify(wireDual));
  badShapeEntry.entry_url = ['x'];
  t.ok('model: 导入 shape 拒绝 entry_url 非 string',
    ImportShape.validateImportShape(badShapeEntry).some((e) => e.includes('entry_url 应为 string')));
  const badShapeSchema = JSON.parse(JSON.stringify(wireDual));
  badShapeSchema.config_schema = 1;
  t.ok('model: 导入 shape 拒绝 config_schema 非 string',
    ImportShape.validateImportShape(badShapeSchema).some((e) => e.includes('config_schema 应为 string')));
  t.eq('model: 导入 shape 仅含 entry_url_wan 也识别为已知配置键',
    ImportShape.validateImportShape({ entry_url_wan: WAN }), []);
  const redactedWire = JSON.parse(JSON.stringify(wireDual));
  redactedWire.controller_token = '***';
  t.ok('model: 导入 shape 仍拒绝脱敏占位符（0 回归）',
    ImportShape.validateImportShape(redactedWire).some((e) => e.includes('脱敏占位符')));

  // ══════════════════════════════════════════════════════════════════════
  // 2. 固定内网/固定外网/自动 槽位语义（真实 AtLocalCore 函数）
  // ══════════════════════════════════════════════════════════════════════
  const mkPinnedConn = (mode, urls) => ({
    addressMode: mode,
    matrixHomeservers: urls.map((u) => ({ url: u, auth: null })),
    controllerUrls: [],
    sglangUrls: [],
    gatewayAdminUrls: []
  });
  Pinned.markWorking('matrix', '');
  const connAuto = mkPinnedConn('auto', [LAN, WAN]);
  t.eq('pinned: auto 顺序 = 配置顺序 [内网, 外网]；effective 首个',
    [Pinned.orderedAddresses(connAuto, 'matrix').map((a) => a.url), Pinned.effectiveUrl(connAuto, 'matrix'),
      Pinned.pinnedUrl(connAuto, 'matrix')], [[LAN, WAN], LAN, '']);
  Pinned.markWorking('matrix', WAN);
  t.eq('pinned: auto 健康缓存优先（外网可达 → 外网先试）',
    [Pinned.orderedAddresses(connAuto, 'matrix').map((a) => a.url), Pinned.effectiveUrl(connAuto, 'matrix')],
    [[WAN, LAN], WAN]);
  t.eq('pinned: auto 验证顺序不应用固定档（全列表 + 健康优先）',
    Pinned.verifyOrderAddresses(connAuto, 'matrix').map((a) => a.url), [WAN, LAN]);
  Pinned.markWorking('matrix', '');
  const connLanMode = mkPinnedConn('lan', [LAN, WAN]);
  const connWanMode = mkPinnedConn('wan', [LAN, WAN]);
  t.eq('pinned: 固定内网 = 槽 0（只走内网；失败不静默切外网）',
    [Pinned.pinnedUrl(connLanMode, 'matrix'), Pinned.orderedAddresses(connLanMode, 'matrix').map((a) => a.url),
      Pinned.effectiveUrl(connLanMode, 'matrix')], [LAN, [LAN], LAN]);
  t.eq('pinned: 固定外网 = 槽 1（只走外网）',
    [Pinned.pinnedUrl(connWanMode, 'matrix'), Pinned.orderedAddresses(connWanMode, 'matrix').map((a) => a.url),
      Pinned.effectiveUrl(connWanMode, 'matrix')], [WAN, [WAN], WAN]);
  t.ok('pinned: 固定档失败提示含「失败不自动切换」（内网/外网各自）',
    Pinned.pinnedNote(connLanMode, 'matrix').includes('固定内网') &&
    Pinned.pinnedNote(connLanMode, 'matrix').includes('失败不自动切换') &&
    Pinned.pinnedNote(connWanMode, 'matrix').includes('固定外网') &&
    Pinned.pinnedNote(connAuto, 'matrix') === '');
  // 槽空回退：只填外网 → 固定内网/固定外网都回退到首个非空（外网）
  const connWanOnlyPinned = mkPinnedConn('lan', [WAN]);
  t.eq('pinned: 槽空回退（只填外网 + 固定内网 → 回退外网）',
    [Pinned.pinnedUrl(connWanOnlyPinned, 'matrix'), Pinned.orderedAddresses(connWanOnlyPinned, 'matrix').map((a) => a.url)],
    [WAN, [WAN]]);
  const connLanOnlyWan = mkPinnedConn('wan', [LAN]);
  t.eq('pinned: 槽空回退（只填内网 + 固定外网 → 回退内网）',
    [Pinned.pinnedUrl(connLanOnlyWan, 'matrix'), Pinned.orderedAddresses(connLanOnlyWan, 'matrix').map((a) => a.url)],
    [LAN, [LAN]]);
  // 有空洞的派生列表（分地址槽 WAN-only）
  const connHole = mkPinnedConn('wan', ['', WAN]);
  t.eq('pinned: 槽位空洞 [空, 外网] 固定外网 = 槽 1 = 外网',
    [Pinned.pinnedUrl(connHole, 'matrix'), Pinned.orderedAddresses(connHole, 'matrix').map((a) => a.url)], [WAN, [WAN]]);
  Pinned.markWorking('matrix', '');

  // ══════════════════════════════════════════════════════════════════════
  // 3. AccountScope：外网入口进 serverKey/scopeId；槽位互换同 scope；地址集兼容
  // ══════════════════════════════════════════════════════════════════════
  const scConn = (entry, wan, mx, ctl, user) => ({
    entryUrl: entry,
    entryUrlWan: wan,
    matrixHomeservers: mx.map((u) => ({ url: u, auth: null })),
    controllerUrls: ctl.map((u) => ({ url: u, auth: null })),
    matrix: { userId: user, accessToken: 'x', deviceId: '' }
  });
  t.eq('scope: 旧单入口（LAN-only）scopeId = 旧算法产出（零迁移）',
    Scope.storageAcctOf(scConn(LAN, '', [], [], ADMIN)), SCOPE_ADMIN_LAN_ONLY);
  t.eq('scope: 双槽 scopeId 含外网入口（与 LAN-only 不同）',
    Scope.storageAcctOf(scConn(LAN, WAN, [], [], ADMIN)), SCOPE_ADMIN_DUAL);
  t.ok('scope: 旧单入口 vs 双槽 serverKey 不同（外网入口参与指纹）',
    Scope.serverKeyOf(scConn(LAN, '', [], [], ADMIN)) !== Scope.serverKeyOf(scConn(LAN, WAN, [], [], ADMIN)));
  t.eq('scope: 同一 server 内外网槽互换/重复 → 同 serverKey（槽位顺序无关）',
    [Scope.storageAcctOf(scConn(WAN, LAN, [], [], ADMIN)), Scope.storageAcctOf(scConn(WAN, WAN, [], [], ADMIN))],
    [SCOPE_ADMIN_DUAL, Scope.storageAcctOf(scConn(WAN, '', [], [], ADMIN))]);
  t.eq('scope: unified 双槽与等价分地址（两族含同两址）同 scopeId',
    Scope.storageAcctOf(scConn('', '', [LAN, WAN], [LAN, WAN], ADMIN)),
    Scope.storageAcctOf(scConn(LAN, WAN, [], [], ADMIN)));
  t.eq('scope: 旧分地址 scopeId = 旧算法产出（分地址不受影响）',
    Scope.storageAcctOf(scConn('', '', ['http://mx.lan:8008', 'http://mx.wan:8008'],
      ['http://ctl.lan:18080', 'http://ctl.wan:18080'], '@alice:ex')),
    's9329a2bfd9fb:@alice:ex');
  t.eq('scope: 仅外网入口的 scope 与仅内网入口同址不同（外网槽也进指纹）',
    Scope.storageAcctOf(scConn('', 'https://wan.example.com', [], [], '@u:ex')), 's0433156f83e6:@u:ex');
  t.ok('scope: 坏项（无地址/无 mxid）scopeId 空',
    Scope.storageAcctOf(scConn('', '', [], [], '@u:ex')) === '' && Scope.storageAcctOf(scConn(LAN, '', [], [], '')) === '');
  // 地址集兼容（同 server 判定）
  const setsLanOnly = Scope.addressSetsOfProfile(LAN, '', [], []);
  const setsDual = Scope.addressSetsOfProfile(LAN, WAN, [], []);
  const setsWanOnly = Scope.addressSetsOfProfile('', WAN, [], []);
  const setsOther = Scope.addressSetsOfProfile('http://other:18080', '', [], []);
  const setsSwap = Scope.addressSetsOfProfile(WAN, LAN, [], []);
  const setsSplitEq = Scope.addressSetsOfProfile('', '', [LAN, WAN], [LAN, WAN]);
  t.ok('compat: LAN-only ⊆ LAN+WAN（同 server 补外网入口）',
    Scope.addressSetsCompatible(setsLanOnly, setsDual) && Scope.addressSetsCompatible(setsDual, setsLanOnly));
  t.ok('compat: 槽位互换/等价分地址 = 同 server',
    Scope.addressSetsCompatible(setsDual, setsSwap) && Scope.addressSetsCompatible(setsDual, setsSplitEq));
  t.ok('compat: WAN-only ⊆ LAN+WAN（同 server 只填外网）', Scope.addressSetsCompatible(setsWanOnly, setsDual));
  t.ok('compat: 不同 server / 空地址集不兼容',
    !Scope.addressSetsCompatible(setsDual, setsOther) && !Scope.addressSetsCompatible(setsLanOnly, setsOther) &&
    !Scope.addressSetsCompatible(Scope.addressSetsOfProfile('', '', [], []), setsDual));
  t.eq('compat: accountScopeIdOfProfile 含外网入口',
    Scope.accountScopeIdOfProfile(LAN, [], [], ADMIN, WAN), SCOPE_ADMIN_DUAL);
  t.eq('compat: accountScopeIdOfProfile 旧调用（无外网参数）保持旧产出',
    Scope.accountScopeIdOfProfile(LAN, [], [], ADMIN), SCOPE_ADMIN_LAN_ONLY);
  t.ok('scope: vaultScopeOf 双槽未登录 = 新 serverKey:anon',
    Scope.vaultScopeOf(scConn(LAN, WAN, [], [], '')).startsWith(Scope.serverKeyOf(scConn(LAN, WAN, [], [], '')) + ':anon'));

  // 以上真实函数同时验证了「旧 entry 单地址=旧行为」的 scope 侧（0 回归）

  // ══════════════════════════════════════════════════════════════════════
  // 4. 添加账号地址纯逻辑（真实 accountAddr）
  // ══════════════════════════════════════════════════════════════════════
  const emptyInp = Addr.emptyAccountAddressInput();
  t.eq('accountAddr: 空入参默认 = 统一入口 / auto / 全空',
    [emptyInp.fillMode, emptyInp.addressMode, emptyInp.entryUrlLan, emptyInp.entryUrlWan,
      emptyInp.controllerLan, emptyInp.controllerWan, emptyInp.matrixLan, emptyInp.matrixWan],
    ['unified', 'auto', '', '', '', '', '', '']);
  t.eq('accountAddr: 统一入口校验（都空 → no-entry）', Addr.accountAddrProblemOf(emptyInp), 'no-entry');
  const uni = (lan, wan) => ({ ...emptyInp, entryUrlLan: lan, entryUrlWan: wan });
  t.eq('accountAddr: 统一入口仅内网合法 → 通过', Addr.accountAddrProblemOf(uni(`${LAN}/api`, '')), '');
  t.eq('accountAddr: 统一入口仅外网合法 → 通过', Addr.accountAddrProblemOf(uni('', `${WAN}/`)), '');
  t.eq('accountAddr: 统一入口内外网都合法 → 通过', Addr.accountAddrProblemOf(uni(LAN, WAN)), '');
  t.eq('accountAddr: 统一入口内网非法 → 点名内网入口 + 错误码',
    Addr.accountAddrProblemOf(uni('ftp://x', WAN)), 'entry-lan|scheme');
  t.eq('accountAddr: 统一入口外网非法 → 点名外网入口 + 错误码',
    Addr.accountAddrProblemOf(uni(LAN, 'bad host')), 'entry-wan|space');
  t.eq('accountAddr: 统一入口内网非法优先报（先内后外）',
    Addr.accountAddrProblemOf(uni('http://', 'https://')), 'entry-lan|host');
  t.eq('accountAddr: 端口/空格/userinfo 错误码复用设置页同一套',
    [Addr.accountAddrProblemOf(uni('h:70000', '')), Addr.accountAddrProblemOf(uni('u@h', '')),
      Addr.accountAddrProblemOf(uni('h:abc', ''))], ['entry-lan|port', 'entry-lan|userinfo', 'entry-lan|port']);
  t.eq('accountAddr: 合法规格（大小写协议/IPv6/localhost/路径/query）全部通过',
    [Addr.accountAddrProblemOf(uni('HTTP://192.168.1.10:18080', '')),
      Addr.accountAddrProblemOf(uni('http://[::1]:18080/x', '')),
      Addr.accountAddrProblemOf(uni('localhost:18080', '')),
      Addr.accountAddrProblemOf(uni('https://hub.example.com/at?x=1', ''))], ['', '', '', '']);
  const split = (cLan, cWan, mLan, mWan) => ({
    ...emptyInp, fillMode: 'split', controllerLan: cLan, controllerWan: cWan, matrixLan: mLan, matrixWan: mWan
  });
  t.eq('accountAddr: 分地址 Matrix 全空 → no-matrix（登录与同步依赖 Matrix）',
    Addr.accountAddrProblemOf(split('http://ctl-lan:18080', '', '', '')), 'no-matrix');
  t.eq('accountAddr: 分地址四个槽全空 → no-matrix', Addr.accountAddrProblemOf(split('', '', '', '')), 'no-matrix');
  t.eq('accountAddr: 分地址仅 Matrix 内网合法 → 通过', Addr.accountAddrProblemOf(split('', '', 'http://mx:8008', '')), '');
  t.eq('accountAddr: 分地址仅 Matrix 外网（内网空槽）合法 → 通过',
    Addr.accountAddrProblemOf(split('', '', '', 'http://mx-wan:8008')), '');
  t.eq('accountAddr: 分地址 Controller 非法 → 点名 controller-lan',
    Addr.accountAddrProblemOf(split('ftp://ctl', '', 'http://mx:8008', '')), 'controller-lan|scheme');
  t.eq('accountAddr: 分地址 Matrix 外网非法 → 点名 matrix-wan',
    Addr.accountAddrProblemOf(split('', '', 'http://mx:8008', 'h:70000')), 'matrix-wan|port');
  t.eq('accountAddr: 分地址全合法 → 通过',
    Addr.accountAddrProblemOf(split('http://ctl-lan:18080', 'http://ctl-wan:18080',
      'http://mx-lan:8008', 'http://mx-wan:8008')), '');
  // 归一计划：统一入口去 /api、分地址保序/空槽
  const planUnified = Addr.accountAddrPlanOf({ ...uni(`${LAN}/api`, `${WAN}/api/v1`), addressMode: 'wan' });
  t.eq('accountAddr: 统一入口计划（归一入口 + 模式）',
    [planUnified.unified, planUnified.fillMode, planUnified.lan, planUnified.wan, planUnified.mode], [true, 'unified', LAN, WAN, 'wan']);
  const planSplit = Addr.accountAddrPlanOf({ ...split('', 'http://ctl-wan:18080', 'http://mx-lan:8008', ''),
    addressMode: 'bogus' });
  t.eq('accountAddr: 分地址计划（[内网, 外网] 槽保序 + 非法模式归 auto）',
    [planSplit.unified, planSplit.mode, planSplit.controllerSlots, planSplit.matrixSlots],
    [false, 'auto', ['', 'http://ctl-wan:18080'], ['http://mx-lan:8008']]);
  const planSplitBoth = Addr.accountAddrPlanOf(split('http://c1', 'http://c2', 'http://m1', 'http://m2'));
  t.eq('accountAddr: 分地址双槽计划保序', [planSplitBoth.controllerSlots, planSplitBoth.matrixSlots],
    [['http://c1', 'http://c2'], ['http://m1', 'http://m2']]);
  // 预填
  const prefill = Addr.accountAddressInputOfSlots(LAN, WAN, 'lan',
    ['http://ctl-lan:18080', 'http://ctl-wan:18080'], ['', 'http://mx-wan:8008']);
  t.eq('accountAddr: 预填 = 默认统一入口 + 双槽入口 + 模式 + 分地址槽（含空槽）',
    [prefill.fillMode, prefill.addressMode, prefill.entryUrlLan, prefill.entryUrlWan,
      prefill.controllerLan, prefill.controllerWan, prefill.matrixLan, prefill.matrixWan],
    ['unified', 'lan', LAN, WAN, 'http://ctl-lan:18080', 'http://ctl-wan:18080', '', 'http://mx-wan:8008']);
  const prefillConn = Addr.accountAddressInputOfConn(connOf(Model, {
    entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan', userId: ADMIN
  }));
  t.eq('accountAddr: 连接预填（统一入口双槽 + 模式 + 派生槽）',
    [prefillConn.entryUrlLan, prefillConn.entryUrlWan, prefillConn.addressMode, prefillConn.matrixLan, prefillConn.matrixWan],
    [LAN, WAN, 'wan', LAN, WAN]);
  t.eq('accountAddr: 无连接预填 = 空默认', Addr.accountAddressInputOfConn(null).fillMode, 'unified');
  // 中文兜底错误
  t.ok('accountAddr: 中文兜底错误点名入口/字段',
    Addr.accountAddrProblemTextZh('no-entry').includes('内网入口') &&
    Addr.accountAddrProblemTextZh('no-matrix').includes('Matrix') &&
    Addr.accountAddrProblemTextZh('entry-lan|scheme').includes('内网入口') &&
    Addr.accountAddrProblemTextZh('matrix-wan|port').includes('端口'));

  // ══════════════════════════════════════════════════════════════════════
  // 5. http(s) 自动识别矩阵（真实 AddressDetect，探测函数注入）
  // ══════════════════════════════════════════════════════════════════════
  const probeMock = (reachableList) => {
    const calls = [];
    const fn = async (url, timeoutMs) => {
      calls.push({ url, timeoutMs });
      return reachableList === null ? false : reachableList.includes(url);
    };
    return { fn, calls };
  };
  const det = async (raw, reachable, timeoutMs) => {
    const p = probeMock(reachable);
    const r = timeoutMs === undefined
      ? await Detect.detectAddressWithProbe(raw, p.fn)
      : await Detect.detectAddressWithProbe(raw, p.fn, timeoutMs);
    return { r, calls: p.calls };
  };
  // 显式协议：保留、不探测
  {
    const { r, calls } = await det(LAN, []);
    t.eq('detect: 带 http:// 协议保留原样、不探测', [r.ok, r.url, r.via, r.changed, calls.length],
      [true, LAN, 'explicit', false, 0]);
    const h = await det(`${WAN}/path?x=1`, []);
    t.eq('detect: 带 https:// 协议保留（含路径）', [h.r.url, h.r.via, h.calls.length], [`${WAN}/path?x=1`, 'explicit', 0]);
    const upper = await det('HTTP://Host:18080', []);
    t.eq('detect: 协议大小写保留原样', [upper.r.ok, upper.r.url, upper.r.via], [true, 'HTTP://Host:18080', 'explicit']);
    const bad = await det('http://', []);
    t.eq('detect: 带协议但缺主机 → host 错误且不探测', [bad.r.ok, bad.r.errorCode, bad.calls.length], [false, 'host', 0]);
    const spaced = await det('http://h ost:18080', []);
    t.eq('detect: 带协议但含空格 → space 错误且不探测', [spaced.r.ok, spaced.r.errorCode, spaced.calls.length], [false, 'space', 0]);
    const ui = await det('http://user@host:18080', []);
    t.eq('detect: 带协议但嵌 userinfo → userinfo 错误', [ui.r.ok, ui.r.errorCode], [false, 'userinfo']);
  }
  // 其它 scheme 报错
  for (const badScheme of ['ftp://host/x', 'ws://host:18080', 'ssh://h']) {
    const { r, calls } = await det(badScheme, []);
    t.eq(`detect: 其它 scheme 报错（${badScheme}）不探测`, [r.ok, r.errorCode, r.via, calls.length], [false, 'scheme', 'error', 0]);
  }
  // 空/空白
  {
    const { r, calls } = await det('   ', []);
    t.eq('detect: 空白输入 → empty（不探测）', [r.ok, r.url, r.via, calls.length], [true, '', 'empty', 0]);
  }
  // 无协议 + IP:端口（http 可达）
  {
    const { r, calls } = await det(` 192.168.1.10:18080 `, [`http://192.168.1.10:18080`]);
    t.eq('detect: 无协议 IP:端口 → 探测 http 可达并补全（去空格）', [r.ok, r.url, r.via, r.changed],
      [true, 'http://192.168.1.10:18080', 'http', true]);
    t.eq('detect: 无协议 IP:端口探测顺序 = [http, https] 且只探到可达即停',
      [calls.length, calls[0].url, calls[0].timeoutMs], [1, 'http://192.168.1.10:18080', 1200]);
  }
  // 无协议 + 域名（https 可达）
  {
    const { r, calls } = await det('at.example.com', [`https://at.example.com`]);
    t.eq('detect: 无协议域名 → 先探 https 可达并补全', [r.url, r.via, calls.length], ['https://at.example.com', 'https', 1]);
    t.eq('detect: 无协议域名探测顺序 = [https, http]', calls[0].url, 'https://at.example.com');
  }
  // 无协议 + 域名（仅 http 可达 → 探测校正）
  {
    const { r, calls } = await det('at.example.com', [`http://at.example.com`]);
    t.eq('detect: 无协议域名 https 不可达 → 校正 http 可达', [r.url, r.via], ['http://at.example.com', 'http']);
    t.eq('detect: 域名 http 校正探测序列 = [https, http]', calls.map((c) => c.url),
      ['https://at.example.com', 'http://at.example.com']);
  }
  // 无协议 + IP 无端口（先 http；仅 https 可达 → 校正）
  {
    const { r, calls } = await det('10.0.0.5', [`https://10.0.0.5`]);
    t.eq('detect: 无协议 IP 先探 http，失败校正 https', [r.url, r.via, calls.map((c) => c.url)],
      ['https://10.0.0.5', 'https', ['http://10.0.0.5', 'https://10.0.0.5']]);
  }
  // 显式端口启发：443 → https 优先；80 → http 优先；自定义端口 → http 优先再校正
  {
    const p443 = await det('at.example.com:443', null);
    t.eq('detect: 显式端口 443 → 先探 https', [p443.calls[0].url, p443.calls[1].url, p443.r.via],
      ['https://at.example.com:443', 'http://at.example.com:443', 'fallback-https']);
    const p80 = await det('at.example.com:80', null);
    t.eq('detect: 显式端口 80 → 先探 http', [p80.calls[0].url, p80.calls[1].url], ['http://at.example.com:80', 'https://at.example.com:80']);
    const p8443 = await det('at.example.com:8443', ['https://at.example.com:8443']);
    t.eq('detect: 自定义端口先 http，仅 https 可达 → 校正 https',
      [p8443.r.url, p8443.r.via, p8443.calls.map((c) => c.url)],
      ['https://at.example.com:8443', 'https', ['http://at.example.com:8443', 'https://at.example.com:8443']]);
    const p8443Http = await det('at.example.com:8443', ['http://at.example.com:8443']);
    t.eq('detect: 自定义端口 http 可达 → 直接 http', [p8443Http.r.url, p8443Http.r.via, p8443Http.calls.length],
      ['http://at.example.com:8443', 'http', 1]);
  }
  // 均不可达 → 兜底（IP/localhost/IPv6 → http；域名 → https）并明确 via
  {
    const ip = await det('192.168.1.10:18080', null);
    t.eq('detect: 均不可达 + IP → 兜底 http（via=fallback-http）',
      [ip.r.ok, ip.r.url, ip.r.via, ip.r.changed, ip.calls.length],
      [true, 'http://192.168.1.10:18080', 'fallback-http', true, 2]);
    const local = await det('localhost:18080', null);
    t.eq('detect: 均不可达 + localhost → 兜底 http', [local.r.url, local.r.via], ['http://localhost:18080', 'fallback-http']);
    const v6 = await det('[::1]:18080', null);
    t.eq('detect: 均不可达 + IPv6 字面量 → 兜底 http', [v6.r.url, v6.r.via], ['http://[::1]:18080', 'fallback-http']);
    const domain = await det('at.example.com', null);
    t.eq('detect: 均不可达 + 域名 → 兜底 https（via=fallback-https）',
      [domain.r.url, domain.r.via, domain.r.ok], ['https://at.example.com', 'fallback-https', true]);
    const ipOnly = await det('10.0.0.5', null);
    t.eq('detect: 均不可达 + 无端口 IP → 兜底 http', [ipOnly.r.url, ipOnly.r.via], ['http://10.0.0.5', 'fallback-http']);
  }
  // 路径 / 查询 / /api 后缀保留（不替用户剥 /api；入口归一由 normalizeEntryUrl 负责）
  {
    const path = await det('hub.example.com/at/api', ['https://hub.example.com/at/api']);
    t.eq('detect: 无协议带路径 → 路径原样保留', [path.r.url, path.r.via], ['https://hub.example.com/at/api', 'https']);
    const apiSuffix = await det('hub.example.com/api/v1', ['https://hub.example.com/api/v1']);
    t.eq('detect: 无协议带 /api/v1 → 探测保留原样（不提前剥后缀）',
      [apiSuffix.r.url, Model.normalizeEntryUrl(apiSuffix.r.url)], ['https://hub.example.com/api/v1', 'https://hub.example.com']);
    const bothFail = await det('hub.example.com/at/api', null);
    t.eq('detect: 兜底也保留路径', [bothFail.r.url, bothFail.r.via], ['https://hub.example.com/at/api', 'fallback-https']);
    const customPortPath = await det('192.168.1.9:18080/at', null);
    t.eq('detect: IP:端口+路径兜底 http 保留路径', customPortPath.r.url, 'http://192.168.1.9:18080/at');
  }
  // 非法结构不探测
  for (const [raw, code] of [
    ['bad host', 'space'], ['192.168.1.10:70000', 'port'], ['192.168.1.10:abc', 'port'],
    ['user@host:18080', 'userinfo'], [':18080', 'host'], ['//host', 'host']
  ]) {
    const { r, calls } = await det(raw, ['http://' + raw, 'https://' + raw]);
    t.eq(`detect: 无协议结构非法 → ${code}（${raw}）不探测`, [r.ok, r.errorCode, r.via, calls.length], [false, code, 'error', 0]);
  }
  // 探测抛异常 = 不可达 → 兜底
  {
    const calls = [];
    const r = await Detect.detectAddressWithProbe('at.example.com', async (u) => {
      calls.push(u);
      throw new Error('boom');
    });
    t.eq('detect: 探测抛异常按不可达处理 → 兜底 https', [r.ok, r.url, r.via, calls.length],
      [true, 'https://at.example.com', 'fallback-https', 2]);
  }
  // 自定义超时透传
  {
    const { calls } = await det('at.example.com', null, 300);
    t.eq('detect: 自定义超时透传探测函数', [calls[0].timeoutMs, calls[1].timeoutMs], [300, 300]);
  }
  // 默认入口（httpOnce 离线 stub）→ 兜底，不抛
  {
    const r = await Detect.detectAddressInput('hub.example.com');
    t.eq('detect: detectAddressInput 默认探测离线 → 兜底 https（不抛）', [r.ok, r.url, r.via],
      [true, 'https://hub.example.com', 'fallback-https']);
    const e = await Detect.detectAddressInput('ftp://x');
    t.eq('detect: detectAddressInput 非法 scheme 报错', [e.ok, e.errorCode], [false, 'scheme']);
  }
  // 识别结果与设置页/账号校验兼容：补全后地址合法
  t.ok('detect: 识别结果全部可过 addressProblem（除错误项）',
    [await det('hub.example.com', ['https://hub.example.com']), await det('192.168.1.9:18080', null),
      await det('at.example.com/at', null)].every((x) => pure.addrVal.addressProblem(x.r.url) === ''));

  // ══════════════════════════════════════════════════════════════════════
  // 6. 设置页纯逻辑（真实 settingsForm + settingsText）
  // ══════════════════════════════════════════════════════════════════════
  const D = () => new Settings.AddrAuthDraft();
  const cfgOf = (fields) => ({
    matrixLan: '', matrixWan: '', controllerLan: '', controllerWan: '',
    sglangEnabled: false, sglangLan: '', sglangWan: '', gatewayLan: '', gatewayWan: '',
    addressMode: 'auto', entryUrl: '', entryUrlWan: '',
    entryAuthLan: D(), entryAuthWan: D(),
    controllerToken: '', controllerTokenSource: '', matrixUserId: '', adminUsername: '',
    adminPasswordSaved: false, configRev: null, healthState: 'ok', healthPath: '', healthWritable: true,
    savedAt: 0,
    matrixAuth: [D(), D()], controllerAuth: [D(), D()], sglangAuth: [D(), D()], gatewayAuth: [D(), D()],
    ...fields
  });
  const fillSplit = Settings.formFillOfConfig(cfgOf({}));
  t.eq('settings: 旧分地址回填 → split（旧行为不变）', [fillSplit.entryMode, fillSplit.entryUrl, fillSplit.entryUrlWan],
    ['split', '', '']);
  const fillOldSingle = Settings.formFillOfConfig(cfgOf({ entryUrl: LAN }));
  t.eq('settings: 旧单入口回填 → unified（entry_url 即内网槽；外网空）',
    [fillOldSingle.entryMode, fillOldSingle.entryUrl, fillOldSingle.entryUrlWan], ['unified', LAN, '']);
  const fillDual = Settings.formFillOfConfig(cfgOf({ entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan',
    matrixLan: LAN, matrixWan: WAN, controllerLan: LAN, controllerWan: WAN, matrixAuth: [{ ...D(), type: 'basic', username: 'u', stored: true }, D()] }));
  t.eq('settings: 双槽回填 → unified + 双槽 + 模式 + 派生槽位 + stored 标记',
    [fillDual.entryMode, fillDual.entryUrl, fillDual.entryUrlWan, fillDual.addressMode,
      fillDual.slots[0].url, fillDual.slots[1].url, fillDual.slots[0].stored, fillDual.slots[0].secret],
    ['unified', LAN, WAN, 'wan', LAN, WAN, true, '']);
  t.eq('settings: 仅外网入口回填 → unified（外网槽）',
    [Settings.formFillOfConfig(cfgOf({ entryUrl: '', entryUrlWan: WAN })).entryMode,
      Settings.formFillOfConfig(cfgOf({ entryUrl: '', entryUrlWan: WAN })).entryUrlWan], ['unified', WAN]);

  const slots = Settings.initialFormSlots();
  t.eq('settings: initialFormSlots 8 槽全空', [slots.length, slots.every((s) => s.url === '' && s.type === 'none')], [8, true]);
  const setSlot = (arr, i, url, type = 'none', user = '', secret = '', stored = false) => {
    arr[i].url = url;
    arr[i].type = type;
    arr[i].user = user;
    arr[i].secret = secret;
    arr[i].stored = stored;
  };
  const unifiedEntries = (lan, wan, slotsArr) => [
    Settings.familyEntriesOf(0, slotsArr || slots, 'unified', lan, wan),
    Settings.familyEntriesOf(1, slotsArr || slots, 'unified', lan, wan)];

  // 保存体：旧单入口逐字节 = 旧版
  const bodyOldSingle = Settings.configBodyOf({
    entryMode: 'unified', entryUrl: `${LAN}/api/v1`, entryUrlWan: '', cfgEntryUrl: LAN, cfgEntryUrlWan: '',
    formSlots: Settings.initialFormSlots(), sglangEnabled: false, addressMode: 'auto', ctrlToken: ''
  });
  t.eq('settings: 旧单入口保存体逐字节 = 旧版（无 entry_url_wan）',
    JSON.stringify(bodyOldSingle),
    '{"entry_url":"http://192.168.1.10:18080","sglang":{"enabled":false,"urls":["",""]},"gateway_admin_urls":["",""],"address_mode":"auto"}');
  // 保存体：旧分地址逐字节 = 旧版
  const slotsSplit = Settings.initialFormSlots();
  setSlot(slotsSplit, 0, 'http://mx.lan:8008');
  setSlot(slotsSplit, 1, 'http://mx.wan:8008');
  setSlot(slotsSplit, 2, 'http://ctl.lan:18080');
  setSlot(slotsSplit, 3, 'http://ctl.wan:18080');
  setSlot(slotsSplit, 4, 'http://sg:30000');
  setSlot(slotsSplit, 6, 'http://gw:8080');
  const bodyOldSplit = Settings.configBodyOf({
    entryMode: 'split', entryUrl: '', entryUrlWan: '', cfgEntryUrl: '', cfgEntryUrlWan: '',
    formSlots: slotsSplit, sglangEnabled: false, addressMode: 'lan', ctrlToken: 'tok'
  });
  t.eq('settings: 旧分地址保存体逐字节 = 旧版',
    JSON.stringify(bodyOldSplit),
    '{"matrix_homeservers":["http://mx.lan:8008","http://mx.wan:8008"],"controller_urls":["http://ctl.lan:18080","http://ctl.wan:18080"],"sglang":{"enabled":false,"urls":["http://sg:30000",""]},"gateway_admin_urls":["http://gw:8080",""],"address_mode":"lan","controller_token":"tok"}');
  // 保存体：双槽
  const bodyDual = Settings.configBodyOf({
    entryMode: 'unified', entryUrl: `${LAN}/`, entryUrlWan: `${WAN}/api/v1`, cfgEntryUrl: LAN, cfgEntryUrlWan: '',
    formSlots: Settings.initialFormSlots(), sglangEnabled: false, addressMode: 'wan', ctrlToken: ''
  });
  t.eq('settings: 双槽保存体（entry_url + entry_url_wan + address_mode；键序稳定）',
    [Object.keys(bodyDual), bodyDual['entry_url'], bodyDual['entry_url_wan'], bodyDual['address_mode']],
    [['entry_url', 'entry_url_wan', 'sglang', 'gateway_admin_urls', 'address_mode'], LAN, WAN, 'wan']);
  // 保存体：清空外网槽（磁盘曾有外网槽 → 显式带空串清）
  const bodyClearWan = Settings.configBodyOf({
    entryMode: 'unified', entryUrl: LAN, entryUrlWan: '', cfgEntryUrl: LAN, cfgEntryUrlWan: WAN,
    formSlots: Settings.initialFormSlots(), sglangEnabled: false, addressMode: 'auto', ctrlToken: ''
  });
  t.eq('settings: 清空外网槽 → 保存体显式带 entry_url_wan=""（清键）',
    [bodyClearWan['entry_url'], bodyClearWan['entry_url_wan']], [LAN, '']);
  // 保存体：仅外网入口
  const bodyWanOnly = Settings.configBodyOf({
    entryMode: 'unified', entryUrl: '', entryUrlWan: WAN, cfgEntryUrl: '', cfgEntryUrlWan: '',
    formSlots: Settings.initialFormSlots(), sglangEnabled: false, addressMode: 'auto', ctrlToken: ''
  });
  t.eq('settings: 仅外网入口保存体（entry_url="" + entry_url_wan）',
    [bodyWanOnly['entry_url'], bodyWanOnly['entry_url_wan']], ['', WAN]);
  // 保存体：切回分地址（旧单入口 → 只清 entry_url；双槽 → 两槽都清）
  const bodyUniToSplitOld = Settings.configBodyOf({
    entryMode: 'split', entryUrl: '', entryUrlWan: '', cfgEntryUrl: LAN, cfgEntryUrlWan: '',
    formSlots: slotsSplit, sglangEnabled: false, addressMode: 'auto', ctrlToken: ''
  });
  t.eq('settings: 旧单入口切回分地址 → 只带 entry_url=""（旧行为逐字节）',
    [Object.keys(bodyUniToSplitOld), bodyUniToSplitOld['entry_url']],
    [['matrix_homeservers', 'controller_urls', 'entry_url', 'sglang', 'gateway_admin_urls', 'address_mode'], '']);
  t.ok('settings: 旧单入口切回分地址不带 entry_url_wan', !('entry_url_wan' in bodyUniToSplitOld));
  const bodyDualToSplit = Settings.configBodyOf({
    entryMode: 'split', entryUrl: '', entryUrlWan: '', cfgEntryUrl: LAN, cfgEntryUrlWan: WAN,
    formSlots: slotsSplit, sglangEnabled: false, addressMode: 'auto', ctrlToken: ''
  });
  t.eq('settings: 双槽切回分地址 → entry_url="" + entry_url_wan=""（两槽都清）',
    [Object.keys(bodyDualToSplit), bodyDualToSplit['entry_url'], bodyDualToSplit['entry_url_wan']],
    [['matrix_homeservers', 'controller_urls', 'entry_url', 'entry_url_wan', 'sglang', 'gateway_admin_urls', 'address_mode'], '', '']);
  // 统一入口条目派生：测试（testAddresses）与保存体同源
  const snapshot = Settings.entriesSnapshotOf(Settings.initialFormSlots(), 'unified', LAN, WAN);
  t.eq('settings: 统一入口快照（测试/回读）按双槽派生两族 = [内网, 外网]',
    [snapshot[0], snapshot[1]], [[LAN, WAN], [LAN, WAN]]);
  t.eq('settings: 旧单入口快照 = [LAN]（旧行为不变）',
    Settings.entriesSnapshotOf(Settings.initialFormSlots(), 'unified', LAN, '')[0], [LAN]);
  t.eq('settings: 无协议入口按原样传给服务端（无协议按 http 拨号口径由服务层兜底）',
    Settings.entriesSnapshotOf(Settings.initialFormSlots(), 'unified', 'hub.example.com', '')[0], ['hub.example.com']);

  // 校验：统一入口双槽
  const slotsAllEmpty = Settings.initialFormSlots();
  t.eq('settings: 统一入口双槽都空 → 必填错误', Settings.validateForSaveText(slotsAllEmpty, 'unified', '', ''),
    ['app.string.at_settings_entry_required']);
  t.eq('settings: 仅内网入口合法 → 通过', Settings.validateForSaveText(slotsAllEmpty, 'unified', LAN, ''), []);
  t.eq('settings: 仅外网入口合法 → 通过', Settings.validateForSaveText(slotsAllEmpty, 'unified', '', WAN), []);
  t.eq('settings: 双槽都合法 → 通过', Settings.validateForSaveText(slotsAllEmpty, 'unified', LAN, WAN), []);
  t.eq('settings: 内网入口非法 → 点名内网入口', Settings.validateForSaveText(slotsAllEmpty, 'unified', 'ftp://x', WAN),
    ['app.string.at_settings_entry_lan：app.string.at_settings_v_err_scheme']);
  t.eq('settings: 外网入口非法 → 点名外网入口', Settings.validateForSaveText(slotsAllEmpty, 'unified', LAN, 'https://'),
    ['app.string.at_settings_entry_wan：app.string.at_settings_v_err_host']);
  t.eq('settings: 双槽都非法 → 两条错误（内网在前）', Settings.validateForSaveText(slotsAllEmpty, 'unified', 'bad host', 'h:70000'),
    ['app.string.at_settings_entry_lan：app.string.at_settings_v_err_space',
      'app.string.at_settings_entry_wan：app.string.at_settings_v_err_port']);
  // 统一入口 ON：仍隐藏/不校验分地址槽（口径）；SGLang/Higress 仍校验
  const slotsStale = Settings.initialFormSlots();
  setSlot(slotsStale, 0, 'ftp://stale');           // 旧分地址残留（统一入口下不参与保存/校验）
  setSlot(slotsStale, 1, 'bad host');
  setSlot(slotsStale, 2, 'u@h');
  t.eq('settings: 统一入口 ON 时分地址槽残留不参与校验（隐藏口径）',
    Settings.validateForSaveText(slotsStale, 'unified', LAN, WAN), []);
  setSlot(slotsStale, 4, 'ftp://sg');
  t.eq('settings: 统一入口 ON 时 SGLang 高级槽仍校验',
    Settings.validateForSaveText(slotsStale, 'unified', LAN, WAN),
    ['SGLang·app.string.at_settings_lan：app.string.at_settings_v_err_scheme']);
  // 分地址：沿用旧口径（Matrix 至少一个 + 各槽校验）
  const slotsSplitBase = Settings.initialFormSlots();
  t.eq('settings: 分地址全空 → Matrix 至少一个', Settings.validateForSaveText(slotsSplitBase, 'split', '', ''),
    ['app.string.at_settings_v_err_matrix_required']);
  setSlot(slotsSplitBase, 0, 'http://mx.lan:8008');
  t.eq('settings: 分地址仅 Matrix 内网 → 通过', Settings.validateForSaveText(slotsSplitBase, 'split', '', ''), []);
  setSlot(slotsSplitBase, 2, 'bad host');
  t.eq('settings: 分地址 Controller 槽非法 → 行内文案（含族·内网前缀）',
    Settings.validateForSaveText(slotsSplitBase, 'split', '', ''),
    ['Controller·app.string.at_settings_lan：app.string.at_settings_v_err_space']);
  setSlot(slotsSplitBase, 2, '');
  setSlot(slotsSplitBase, 1, 'ftp://mx-wan');
  t.eq('settings: 分地址 Matrix 外网槽非法 → 行内文案',
    Settings.validateForSaveText(slotsSplitBase, 'split', '', ''),
    ['Matrix·app.string.at_settings_wan：app.string.at_settings_v_err_scheme']);
  t.eq('settings: 分地址下统一入参不参与校验（关闭统一入口）',
    Settings.entryIssueTexts('split', 'bad host', 'ftp://x'), []);
  t.eq('settings: entryIssueTexts 旧单入口（外网缺省）通过', Settings.entryIssueTexts('unified', LAN, ''), []);
  t.eq('settings: entryIssueText 兼容旧签名返回首个问题（通过 = 空）',
    [Settings.entryIssueText('unified', LAN), Settings.entryIssueText('unified', '', '').length > 0], ['', true]);
  t.eq('settings: entryAddressCountOf', [Settings.entryAddressCountOf('', ''), Settings.entryAddressCountOf(LAN, ''),
    Settings.entryAddressCountOf('', WAN), Settings.entryAddressCountOf(LAN, WAN)], [0, 1, 1, 2]);
  // 自动识别提示文案
  const hintOf = (via, url) => {
    const r = new Settings.AddressDetectResult();
    r.via = via;
    r.url = url;
    return Settings.addrDetectHintText(r);
  };
  t.eq('settings: 识别提示（探测成功）', hintOf('https', 'https://at.example.com'),
    'app.string.at_addr_detect_hint_probed:https://at.example.com');
  t.eq('settings: 识别提示（兜底 http 明确提示确认）', hintOf('fallback-http', 'http://192.168.1.9:18080'),
    'app.string.at_addr_detect_hint_fallback_http:http://192.168.1.9:18080');
  t.eq('settings: 识别提示（兜底 https 明确提示确认）', hintOf('fallback-https', 'https://at.example.com'),
    'app.string.at_addr_detect_hint_fallback_https:https://at.example.com');
  t.eq('settings: 识别提示（显式协议/空不打扰）', [hintOf('explicit', 'http://x'), hintOf('empty', '')], ['', '']);

  // ══════════════════════════════════════════════════════════════════════
  // 7. AccountStore：旧文档零迁移 / 双槽保存 / 切换 / 迁移 / 损坏 / addAccount
  // ══════════════════════════════════════════════════════════════════════
  // 7.1 旧账号文档（无 entryUrlWan/addressMode）读取 = 零迁移兼容
  {
    resetA8();
    const oldEntry = oldDocEntry({
      scopeId: SCOPE_ADMIN_LAN_ONLY, serverKey: 'sea231f872e43', label: 'admin',
      matrixUserId: ADMIN, matrixUser: 'admin', entryUrl: LAN, controllerUrls: [LAN], matrixUrls: [LAN],
      matrixTokenSet: true, identity: identityOf(ADMIN, 1, LAN), lastUsedAt: 100
    });
    seedAccountsDoc({ version: 2, currentScopeId: SCOPE_ADMIN_LAN_ONLY, accounts: [oldEntry] });
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_LAN_ONLY, 'matrixToken'), 'tok-admin');
    const list = await AS.listAccounts();
    t.eq('accountStore: 旧账号文档读回 → 缺省 entryUrlWan="" / addressMode="auto"（零迁移）',
      [list.length, list[0].entryUrl, list[0].entryUrlWan, list[0].addressMode, list[0].scopeId, list[0].serverKey],
      [1, LAN, '', 'auto', SCOPE_ADMIN_LAN_ONLY, 'sea231f872e43']);
    t.eq('accountStore: 旧账号 scopeId 重算与旧算法一致（不被当成坏项/不产生脏写）',
      [list[0].controllerUrls, list[0].matrixUrls], [[LAN], [LAN]]);
    t.eq('accountStore: 旧账号 host 摘要', [AS.deployHostOf(list[0]), AS.accountLevelOf(list[0])], ['192.168.1.10:18080', 1]);
  }
  // 7.2 新账号文档（双槽 + 地址模式 + 分地址槽）往返
  {
    resetA8();
    const dualEntry = accountDocEntry({
      scopeId: SCOPE_ADMIN_DUAL, serverKey: 's9cdcc5332a60', label: 'admin', matrixUserId: ADMIN,
      matrixUser: 'admin', entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan',
      controllerUrls: [LAN, WAN], matrixUrls: [LAN, WAN], matrixTokenSet: true,
      identity: identityOf(ADMIN, 2, `${LAN}|${WAN}`), lastUsedAt: 200
    });
    const splitEntry = accountDocEntry({
      scopeId: 's9329a2bfd9fb:@alice:ex', serverKey: 's9329a2bfd9fb', label: 'alice', matrixUserId: '@alice:ex',
      matrixUser: 'alice', controllerUrls: ['', 'http://ctl.wan:18080'], matrixUrls: ['', 'http://mx.wan:8008'],
      addressMode: 'lan', matrixTokenSet: true, identity: identityOf('@alice:ex', 2, 'http://ctl.wan:18080'),
      lastUsedAt: 150
    });
    seedAccountsDoc({ version: 2, currentScopeId: SCOPE_ADMIN_DUAL, accounts: [dualEntry, splitEntry] });
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_DUAL, 'matrixToken'), 'tok-admin');
    globalThis.__A8.vault.set(vaultKey('s9329a2bfd9fb:@alice:ex', 'matrixToken'), 'tok-alice');
    const list = await AS.listAccounts();
    t.eq('accountStore: 双槽+地址模式+分地址槽文档读回字段完整',
      [list.length, list[0].entryUrlWan, list[0].addressMode, list[0].matrixUrls,
        list[1].addressMode, list[1].controllerUrls, list[1].matrixUrls],
      [2, WAN, 'wan', [LAN, WAN], 'lan', ['', 'http://ctl.wan:18080'], ['', 'http://mx.wan:8008']]);
    t.eq('accountStore: 双槽账号级别 chip（identity 指纹 lan|wan 对表）', AS.accountLevelOf(list[0]), 2);
    t.eq('accountStore: 双槽账号 host 摘要取内网入口优先', AS.deployHostOf(list[0]), '192.168.1.10:18080');
    t.eq('accountStore: 分地址仅外网 Controller 槽 / 仅外网 Matrix 槽 host = 首个非空地址（跳过空槽）',
      AS.deployHostOf(list[1]), 'mx.wan:8008');
    // hostOfUrl / deployHostOf WAN-only
    t.eq('accountStore: WAN-only 账号 host 取外网入口',
      AS.deployHostOf(accountDocEntry({ scopeId: 'x', serverKey: 'x', matrixUserId: '@u:ex', entryUrlWan: WAN,
        matrixUrls: [], controllerUrls: [] })), 'at.example.com');
    t.eq('accountStore: 分地址槽 WAN-only Matrix 的回退 host',
      AS.deployHostOf(accountDocEntry({ scopeId: 'x', serverKey: 'x', matrixUserId: '@u:ex', entryUrl: '',
        matrixUrls: ['', 'http://mx-wan:8008'], controllerUrls: [] })), 'mx-wan:8008');
    t.eq('accountStore: 双槽账号 expectedControllerSig 对表（lan|wan）',
      AS.accountLevelOf({ ...list[0], identity: identityOf(ADMIN, 1, LAN) }), 0);
    t.eq('accountStore: 分地址槽 expectedControllerSig 跳过空槽（= 非空 join）',
      AS.accountLevelOf(list[1]), 2);
  }
  // 7.3 损坏容错：非法 JSON → 清空重写；坏项/重复/陈旧 scopeId → 清洗 + 重算
  {
    resetA8();
    const store = prefsStore('agentteams.accounts');
    store.set('agentteams.accounts.v2', '{not-json');
    const list = await AS.listAccounts();
    t.eq('accountStore: 损坏文档（非法 JSON）→ 空列表并重写干净文档',
      [list.length, readAccountsDoc().accounts.length, readAccountsDoc().version], [0, 0, 2]);
  }
  {
    resetA8();
    const expectedOld = Scope.accountScopeIdOfProfile(LAN, [LAN], [LAN], '@old:ex', '');
    const stale = oldDocEntry({
      scopeId: 'sdeadbeef0000:@old:ex', serverKey: 'sdeadbeef0000', label: 'old', matrixUserId: '@old:ex',
      matrixUser: 'old', entryUrl: LAN, controllerUrls: [LAN], matrixUrls: [LAN], matrixTokenSet: true,
      identity: identityOf('@old:ex', 2, LAN), lastUsedAt: 300
    });
    const noUser = { scopeId: 'x', serverKey: 'y', matrixUserId: '', entryUrl: LAN };
    const noAddr = accountDocEntry({ scopeId: 's000000000000:@noaddr:ex', serverKey: 's000000000000',
      matrixUserId: '@noaddr:ex', entryUrl: '', controllerUrls: [], matrixUrls: [] });
    const dup = { ...stale, lastUsedAt: 500 };
    const wanEntry = accountDocEntry({
      scopeId: 'stale-scope', serverKey: 'stale-key', label: 'w', matrixUserId: '@w:ex', matrixUser: 'w',
      entryUrl: LAN, entryUrlWan: WAN, addressMode: 'lan', matrixTokenSet: true,
      controllerUrls: [LAN, WAN], matrixUrls: [LAN, WAN], lastUsedAt: 400
    });
    seedAccountsDoc({ version: 1, currentScopeId: 'sdeadbeef0000:@old:ex', accounts: [noUser, noAddr, stale, dup, wanEntry] });
    globalThis.__A8.vault.set(vaultKey(expectedOld, 'matrixToken'), 'tok-old');
    const list = await AS.listAccounts();
    t.eq('accountStore: 坏项剔除（无 mxid / 无地址）+ 重复合并 + 陈旧 scopeId/serverKey 重算',
      [list.length, list.map((a) => a.scopeId).sort()],
      [2, [expectedOld, Scope.accountScopeIdOfProfile(LAN, [LAN, WAN], [LAN, WAN], '@w:ex', WAN)].sort()]);
    const doc = readAccountsDoc();
    const oldFixed = doc.accounts.find((a) => a.matrixUserId === '@old:ex');
    const wanFixed = doc.accounts.find((a) => a.matrixUserId === '@w:ex');
    t.eq('accountStore: 清洗后写回正确 scopeId/serverKey（旧账号零迁移 + 双槽账号含外网）',
      [oldFixed.scopeId, oldFixed.serverKey, oldFixed.entryUrlWan, oldFixed.addressMode,
        wanFixed.scopeId, wanFixed.entryUrlWan, wanFixed.addressMode, wanFixed.controllerUrls],
      [expectedOld, expectedOld.split(':')[0], '', 'auto',
        Scope.accountScopeIdOfProfile(LAN, [LAN, WAN], [LAN, WAN], '@w:ex', WAN), WAN, 'lan', [LAN, WAN]]);
    t.ok('accountStore: 写回文档无明文凭据（仅 *Set 标记）',
      !JSON.stringify(doc).includes('tok-old') && !('accessToken' in doc.accounts[0]) &&
      doc.accounts.every((a) => typeof a.matrixTokenSet === 'boolean'));
  }
  // 7.4 saveCurrentAccount：双槽 + addressMode + 分地址槽入库；同账号继承
  {
    resetA8();
    const dualConn = connOf(Model, {
      entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan', userId: ADMIN, matrixToken: 'tok-admin',
      controllerToken: 'ctl-admin', adminUser: 'gadmin', gateway: ['http://gw:8080']
    });
    dualConn.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    const saved = await AS.saveCurrentAccount(dualConn);
    const doc = readAccountsDoc();
    t.eq('accountStore: saveCurrentAccount 双槽入库（entryUrlWan/addressMode/列表/scopeId）',
      [saved !== null, doc.accounts.length, doc.accounts[0].entryUrl, doc.accounts[0].entryUrlWan,
        doc.accounts[0].addressMode, doc.accounts[0].controllerUrls, doc.accounts[0].matrixUrls,
        doc.accounts[0].scopeId, doc.currentScopeId],
      [true, 1, LAN, WAN, 'wan', [LAN, WAN], [LAN, WAN], SCOPE_ADMIN_DUAL, SCOPE_ADMIN_DUAL]);
    t.eq('accountStore: 双槽入库 vault 凭据（matrix/controller/admin）',
      [globalThis.__A8.vault.get(vaultKey(SCOPE_ADMIN_DUAL, 'matrixToken')),
        globalThis.__A8.vault.get(vaultKey(SCOPE_ADMIN_DUAL, 'controllerToken')),
        globalThis.__A8.vault.get(vaultKey(SCOPE_ADMIN_DUAL, 'adminPassword'))],
      ['tok-admin', 'ctl-admin', undefined]);
    t.eq('accountStore: 双槽账号级别 L1（identity 指纹 lan|wan 对表）', AS.accountLevelOf(saved), 1);
    t.ok('accountStore: 账号文档不落明文令牌', !JSON.stringify(readAccountsDoc()).includes('tok-admin') &&
      !JSON.stringify(readAccountsDoc()).includes('ctl-admin'));
  }
  // 7.5 同 server 补外网入口：档案迁移（vault 凭据随迁、去重行、不丢可选凭据）
  {
    resetA8();
    const oldEntry = oldDocEntry({
      scopeId: SCOPE_ADMIN_LAN_ONLY, serverKey: 'sea231f872e43', label: 'admin', matrixUserId: ADMIN,
      matrixUser: 'admin', entryUrl: LAN, controllerUrls: [LAN], matrixUrls: [LAN],
      matrixTokenSet: true, controllerTokenSet: true, lastUsedAt: 100,
      identity: identityOf(ADMIN, 1, LAN)
    });
    seedAccountsDoc({ version: 2, currentScopeId: SCOPE_ADMIN_LAN_ONLY, accounts: [oldEntry] });
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_LAN_ONLY, 'matrixToken'), 'tok-admin');
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_LAN_ONLY, 'controllerToken'), 'ctl-admin');
    // 设置页补填外网入口后保存：磁盘连接 = LAN+WAN（identity 已重签 lan|wan）
    globalThis.__A8.disk = connOf(Model, {
      entryUrl: LAN, entryUrlWan: WAN, addressMode: 'auto', userId: ADMIN, matrixToken: 'tok-admin',
      controllerToken: 'ctl-admin', adminUser: 'gadmin', gateway: ['http://gw:8080']
    });
    globalThis.__A8.disk.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    const list = await AS.listAccounts();
    const doc = readAccountsDoc();
    t.eq('migrate: 补外网入口 → 旧档案同 server 迁移为单行（不重复账号）',
      [list.length, list[0].scopeId, list[0].entryUrl, list[0].entryUrlWan, list[0].addressMode,
        list[0].controllerUrls, list[0].matrixUrls, doc.currentScopeId],
      [1, SCOPE_ADMIN_DUAL, LAN, WAN, 'auto', [LAN, WAN], [LAN, WAN], SCOPE_ADMIN_DUAL]);
    t.eq('migrate: vault 凭据从旧 scope 搬到新 scope（旧别名清除）',
      [globalThis.__A8.vault.get(vaultKey(SCOPE_ADMIN_DUAL, 'matrixToken')),
        globalThis.__A8.vault.get(vaultKey(SCOPE_ADMIN_DUAL, 'controllerToken')),
        globalThis.__A8.vault.has(vaultKey(SCOPE_ADMIN_LAN_ONLY, 'matrixToken')),
        globalThis.__A8.vault.has(vaultKey(SCOPE_ADMIN_LAN_ONLY, 'controllerToken'))],
      ['tok-admin', 'ctl-admin', false, false]);
    t.eq('migrate: 迁移后级别 chip 正常（L1，指纹 lan|wan）', AS.accountLevelOf(list[0]), 1);
    t.eq('migrate: currentAccountId = 新 scopeId（与当前连接一致）', await AS.currentAccountId(), SCOPE_ADMIN_DUAL);
  }
  // 7.6 补外网入口走 saveCurrentAccount（设置页保存路径）：继承控制器 token / 管理员账密
  {
    resetA8();
    const oldEntry = oldDocEntry({
      scopeId: SCOPE_ADMIN_LAN_ONLY, serverKey: 'sea231f872e43', label: 'admin', matrixUserId: ADMIN,
      matrixUser: 'admin', entryUrl: LAN, controllerUrls: [LAN], matrixUrls: [LAN],
      matrixTokenSet: true, controllerTokenSet: true, adminPasswordSet: true, lastUsedAt: 100,
      identity: identityOf(ADMIN, 1, LAN)
    });
    seedAccountsDoc({ version: 2, currentScopeId: SCOPE_ADMIN_LAN_ONLY, accounts: [oldEntry] });
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_LAN_ONLY, 'matrixToken'), 'tok-admin');
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_LAN_ONLY, 'controllerToken'), 'ctl-admin');
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_LAN_ONLY, 'adminPassword'), 'gpass');
    // PUT /config 合并后的磁盘连接：保留 Matrix 会话/controllerToken/账密 + 外网入口 + 重签 identity
    globalThis.__A8.disk = connOf(Model, {
      entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan', userId: ADMIN, matrixToken: 'tok-admin',
      controllerToken: 'ctl-admin', adminUser: 'gadmin', adminPass: 'gpass', gateway: ['http://gw:8080']
    });
    globalThis.__A8.disk.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    const saved = await AS.saveCurrentAccount(globalThis.__A8.disk);
    const doc = readAccountsDoc();
    t.eq('save: 补外网入口后 saveCurrentAccount → 单行迁移 + 完整地址配置 + addressMode',
      [doc.accounts.length, saved.scopeId, saved.entryUrlWan, saved.addressMode, doc.currentScopeId],
      [1, SCOPE_ADMIN_DUAL, WAN, 'wan', SCOPE_ADMIN_DUAL]);
    t.eq('save: 同账号可选凭据继承回连接（controller/adminPassword 不丢）',
      [globalThis.__A8.disk.controllerToken, globalThis.__A8.disk.adminPassword,
        globalThis.__A8.vault.get(vaultKey(SCOPE_ADMIN_DUAL, 'controllerToken')),
        globalThis.__A8.vault.get(vaultKey(SCOPE_ADMIN_DUAL, 'adminPassword'))],
      ['ctl-admin', 'gpass', 'ctl-admin', 'gpass']);
    t.eq('save: 旧 scope 别名清理', [
      globalThis.__A8.vault.has(vaultKey(SCOPE_ADMIN_LAN_ONLY, 'matrixToken')),
      globalThis.__A8.vault.has(vaultKey(SCOPE_ADMIN_LAN_ONLY, 'controllerToken')),
      globalThis.__A8.vault.has(vaultKey(SCOPE_ADMIN_LAN_ONLY, 'adminPassword'))], [false, false, false]);
    t.ok('save: gateway 部署级配置保留在连接（未被账号保存覆盖）',
      globalThis.__A8.disk.gatewayAdminUrls.map((a) => a.url).join(',') === 'http://gw:8080');
  }
  // 7.7 切换账号：双槽/地址模式/分地址槽还原 + 同 server 保留部署级配置 + 凭据各自恢复
  {
    resetA8();
    const adminDual = accountDocEntry({
      scopeId: SCOPE_ADMIN_DUAL, serverKey: 's9cdcc5332a60', label: 'admin', matrixUserId: ADMIN,
      matrixUser: 'admin', entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan',
      controllerUrls: [LAN, WAN], matrixUrls: [LAN, WAN], matrixTokenSet: true, controllerTokenSet: true,
      identity: identityOf(ADMIN, 1, `${LAN}|${WAN}`), lastUsedAt: 200
    });
    const opsLan = accountDocEntry({
      scopeId: SCOPE_OPS_LAN_ONLY, serverKey: 'sea231f872e43', label: 'ops',
      matrixUserId: '@test-ops:matrix.local', matrixUser: 'ops', entryUrl: LAN, entryUrlWan: '',
      addressMode: 'auto', controllerUrls: [LAN], matrixUrls: [LAN], matrixTokenSet: true,
      identity: identityOf('@test-ops:matrix.local', 2, LAN), lastUsedAt: 100
    });
    seedAccountsDoc({ version: 2, currentScopeId: SCOPE_ADMIN_DUAL, accounts: [adminDual, opsLan] });
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_DUAL, 'matrixToken'), 'tok-admin');
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_DUAL, 'controllerToken'), 'ctl-admin');
    globalThis.__A8.vault.set(vaultKey(SCOPE_OPS_LAN_ONLY, 'matrixToken'), 'tok-ops');
    globalThis.__A8.disk = connOf(Model, {
      entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan', userId: ADMIN, matrixToken: 'tok-admin',
      controllerToken: 'ctl-admin', adminUser: 'gadmin', gateway: ['http://gw:8080'], sglang: ['http://sg:30000']
    });
    globalThis.__A8.disk.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    globalThis.__A8.disk.sglangEnabled = true;
    // admin(双槽) → ops(仅内网)：还原内网单槽 + auto + 保留网关/SGLang 部署级配置；不继承 admin token
    const r1 = await AS.switchToAccount(SCOPE_OPS_LAN_ONLY);
    t.eq('switch: admin(双槽) → ops(旧单入口) 成功', [r1.ok, r1.switched, r1.scopeId], [true, true, SCOPE_OPS_LAN_ONLY]);
    t.eq('switch: 目标连接 = 旧单入口（外网清空、列表 [LAN]、auto）+ ops 账号',
      [globalThis.__A8.disk.entryUrl, globalThis.__A8.disk.entryUrlWan, globalThis.__A8.disk.addressMode,
        globalThis.__A8.disk.matrixHomeservers.map((a) => a.url), globalThis.__A8.disk.controllerUrls.map((a) => a.url),
        globalThis.__A8.disk.matrix.userId, globalThis.__A8.disk.matrix.accessToken],
      [LAN, '', 'auto', [LAN], [LAN], '@test-ops:matrix.local', 'tok-ops']);
    t.eq('switch: 同 server 保留部署级配置（网关/SGLang）+ 旧账号管理员凭据不继承',
      [globalThis.__A8.disk.gatewayAdminUrls.map((a) => a.url), globalThis.__A8.disk.sglangUrls.map((a) => a.url),
        globalThis.__A8.disk.sglangEnabled, globalThis.__A8.disk.controllerToken, globalThis.__A8.disk.adminUsername],
      [['http://gw:8080'], ['http://sg:30000'], true, '', '']);
    t.eq('switch: ops 身份缓存（L2，指纹 lan）有效', AS.accountLevelOf({
      ...opsLan, identity: globalThis.__A8.disk.identity
    }), 2);
    // ops → admin(双槽)：还原双槽 + wan 模式 + L1 管理员 token
    const r2 = await AS.switchToAccount(SCOPE_ADMIN_DUAL);
    t.eq('switch: ops → admin(双槽) 成功', [r2.ok, r2.switched, r2.scopeId], [true, true, SCOPE_ADMIN_DUAL]);
    t.eq('switch: 目标连接还原双槽入口 + 地址模式 wan + 列表 [内网, 外网]',
      [globalThis.__A8.disk.entryUrl, globalThis.__A8.disk.entryUrlWan, globalThis.__A8.disk.addressMode,
        globalThis.__A8.disk.matrixHomeservers.map((a) => a.url), globalThis.__A8.disk.controllerUrls.map((a) => a.url)],
      [LAN, WAN, 'wan', [LAN, WAN], [LAN, WAN]]);
    t.eq('switch: 双槽账号凭据恢复（Matrix token + L1 controller token）',
      [globalThis.__A8.disk.matrix.userId, globalThis.__A8.disk.matrix.accessToken, globalThis.__A8.disk.controllerToken],
      [ADMIN, 'tok-admin', 'ctl-admin']);
    t.eq('switch: 切回后网关/SGLang 仍在（同 server 复用）+ 身份 L1', [
      globalThis.__A8.disk.gatewayAdminUrls.map((a) => a.url).join(','), globalThis.__A8.disk.sglangEnabled,
      AS.accountLevelOf({ ...adminDual, identity: globalThis.__A8.disk.identity })
    ], ['http://gw:8080', true, 1]);
    const list = await AS.listAccounts();
    t.eq('switch: 切回后账号列表 current 指向双槽 admin',
      [list.length, (await AS.currentAccountId())], [2, SCOPE_ADMIN_DUAL]);
  }
  // 7.8 分地址账号切换还原槽位（含空槽、按地址凭据保留）+ 跨 server 新建连接
  {
    resetA8();
    const splitScope = Scope.accountScopeIdOfProfile('', ['', 'http://mx.wan:8008'], ['', 'http://ctl.wan:18080'],
      '@alice:ex', '');
    const splitEntry = accountDocEntry({
      scopeId: splitScope, serverKey: splitScope.split(':')[0], label: 'alice', matrixUserId: '@alice:ex',
      matrixUser: 'alice', controllerUrls: ['', 'http://ctl.wan:18080'], matrixUrls: ['', 'http://mx.wan:8008'],
      addressMode: 'lan', matrixTokenSet: true, identity: identityOf('@alice:ex', 2, 'http://ctl.wan:18080'),
      lastUsedAt: 50
    });
    const curDual = accountDocEntry({
      scopeId: SCOPE_ADMIN_DUAL, serverKey: 's9cdcc5332a60', label: 'admin', matrixUserId: ADMIN,
      matrixUser: 'admin', entryUrl: LAN, entryUrlWan: WAN, addressMode: 'auto',
      controllerUrls: [LAN, WAN], matrixUrls: [LAN, WAN], matrixTokenSet: true,
      identity: identityOf(ADMIN, 1, `${LAN}|${WAN}`), lastUsedAt: 200
    });
    seedAccountsDoc({ version: 2, currentScopeId: SCOPE_ADMIN_DUAL, accounts: [curDual, splitEntry] });
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_DUAL, 'matrixToken'), 'tok-admin');
    globalThis.__A8.vault.set(vaultKey(splitScope, 'matrixToken'), 'tok-alice');
    globalThis.__A8.disk = connOf(Model, {
      entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN, matrixToken: 'tok-admin', gateway: ['http://gw:8080']
    });
    globalThis.__A8.disk.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    const r = await AS.switchToAccount(splitScope);
    t.eq('switch: 跨 server 分地址账号 → 还原槽位（含空槽）/ 模式 / 不带旧部署网关',
      [r.ok, globalThis.__A8.disk.entryUrl, globalThis.__A8.disk.entryUrlWan, globalThis.__A8.disk.addressMode,
        globalThis.__A8.disk.matrixHomeservers.map((a) => a.url), globalThis.__A8.disk.controllerUrls.map((a) => a.url),
        globalThis.__A8.disk.gatewayAdminUrls.length, globalThis.__A8.disk.matrix.userId, globalThis.__A8.disk.matrix.accessToken],
      [true, '', '', 'lan', ['', 'http://mx.wan:8008'], ['', 'http://ctl.wan:18080'], 0, '@alice:ex', 'tok-alice']);
    t.eq('switch: 分地址槽账号级别 chip（空槽跳过、指纹 = 非空 join）', AS.accountLevelOf(splitEntry), 2);
  }
  // 7.9 退出当前账号：双槽账号保留 + 可再次切回还原
  {
    resetA8();
    const adminDual = accountDocEntry({
      scopeId: SCOPE_ADMIN_DUAL, serverKey: 's9cdcc5332a60', label: 'admin', matrixUserId: ADMIN,
      matrixUser: 'admin', entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan',
      controllerUrls: [LAN, WAN], matrixUrls: [LAN, WAN], matrixTokenSet: true,
      identity: identityOf(ADMIN, 1, `${LAN}|${WAN}`), lastUsedAt: 200
    });
    seedAccountsDoc({ version: 2, currentScopeId: SCOPE_ADMIN_DUAL, accounts: [adminDual] });
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_DUAL, 'matrixToken'), 'tok-admin');
    globalThis.__A8.disk = connOf(Model, {
      entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan', userId: ADMIN, matrixToken: 'tok-admin'
    });
    globalThis.__A8.disk.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    const out = await AS.logoutCurrentAccount();
    t.eq('logout: 退出当前账号成功并清连接；账号列表与 vault 保留',
      [out.ok, globalThis.__A8.disk, readAccountsDoc().accounts.length,
        globalThis.__A8.vault.get(vaultKey(SCOPE_ADMIN_DUAL, 'matrixToken')), readAccountsDoc().currentScopeId],
      [true, null, 1, 'tok-admin', '']);
    const back = await AS.switchToAccount(SCOPE_ADMIN_DUAL);
    t.eq('logout: 退出后切回双槽账号 → 还原双槽 + 模式 wan + token',
      [back.ok, back.switched, globalThis.__A8.disk.entryUrl, globalThis.__A8.disk.entryUrlWan,
        globalThis.__A8.disk.addressMode, globalThis.__A8.disk.matrix.accessToken],
      [true, true, LAN, WAN, 'wan', 'tok-admin']);
  }
  // 7.10 addAccount：旧 3 参调用兼容（空入口 = 当前部署；非空 = 统一入口·内网单槽）
  {
    resetA8();
    globalThis.__A8.disk = connOf(Model, {
      entryUrl: LAN, addressMode: 'auto', userId: ADMIN, matrixToken: 'tok-admin', gateway: ['http://gw:8080']
    });
    globalThis.__A8.disk.identity = identityOf(ADMIN, 1, LAN);
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'bob', permissionLevel: 2, hasPermissionLevel: true };
    const calls = [];
    globalThis.__A8.dialMatrix = async (conn, path, query, method, body) => {
      calls.push({ conn, path, method, body: JSON.parse(body) });
      return { responseCode: 200, result: JSON.stringify({ user_id: '@bob:ex', access_token: 'tok-bob', device_id: 'devB' }) };
    };
    const r = await AS.addAccount('', 'bob', 'pw');
    t.eq('addAccount 旧调用: 空入口 = 当前部署（登录目标沿用当前连接地址，不改地址配置）',
      [r.ok, r.label, calls.length, calls[0].path, calls[0].conn.entryUrl, calls[0].conn.entryUrlWan,
        calls[0].conn.addressMode, globalThis.__A8.disk.entryUrl, globalThis.__A8.disk.entryUrlWan],
      [true, 'bob', 1, '_matrix/client/v3/login', LAN, '', 'auto', LAN, '']);
    t.eq('addAccount 旧调用: 自动入库（新旧账号都在列表；旧账号未丢）',
      [readAccountsDoc().accounts.length, readAccountsDoc().accounts.map((a) => a.label).sort(),
        readAccountsDoc().currentScopeId],
      [2, ['bob', 'test-admin'], Scope.accountScopeIdOfProfile(LAN, [LAN], [LAN], '@bob:ex', '')]);
    t.eq('addAccount 旧调用: 同 server 复用网关配置 + 新账号 token 入库',
      [globalThis.__A8.disk.gatewayAdminUrls.map((a) => a.url).join(','), globalThis.__A8.disk.matrix.accessToken,
        globalThis.__A8.vault.get(vaultKey(Scope.accountScopeIdOfProfile(LAN, [LAN], [LAN], '@bob:ex', ''), 'matrixToken'))],
      ['http://gw:8080', 'tok-bob', 'tok-bob']);
  }
  {
    resetA8();
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'alice', permissionLevel: 2, hasPermissionLevel: true };
    const calls = [];
    globalThis.__A8.dialMatrix = async (conn, path, query, method, body) => {
      calls.push({ conn, path, method, body: JSON.parse(body) });
      return { responseCode: 200, result: JSON.stringify({ user_id: '@alice:ex', access_token: 'tok-alice', device_id: 'devA' }) };
    };
    const r = await AS.addAccount(`${LAN}/api/v1`, 'alice', 'pw');
    t.eq('addAccount 旧调用: 非空入口 = 统一入口·内网单槽（外网空、模式 auto、/[LAN]/）',
      [r.ok, globalThis.__A8.disk.entryUrl, globalThis.__A8.disk.entryUrlWan, globalThis.__A8.disk.addressMode,
        globalThis.__A8.disk.matrixHomeservers.map((a) => a.url), globalThis.__A8.disk.controllerUrls.map((a) => a.url)],
      [true, LAN, '', 'auto', [LAN], [LAN]]);
    const doc = readAccountsDoc();
    t.eq('addAccount 旧调用: 入库地址配置 = 旧单入口（entryUrlWan 空 / auto）',
      [doc.accounts.length, doc.accounts[0].entryUrl, doc.accounts[0].entryUrlWan, doc.accounts[0].addressMode,
        doc.accounts[0].scopeId], [1, LAN, '', 'auto', Scope.accountScopeIdOfProfile(LAN, [LAN], [LAN], '@alice:ex', '')]);
  }
  // 7.11 addAccount 新路径：统一入口双槽 + 固定外网 + 同 server 复用部署级配置
  {
    resetA8();
    globalThis.__A8.disk = connOf(Model, {
      entryUrl: LAN, addressMode: 'auto', userId: ADMIN, matrixToken: 'tok-admin', gateway: ['http://gw:8080']
    });
    globalThis.__A8.disk.identity = identityOf(ADMIN, 1, LAN);
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'bob', permissionLevel: 2, hasPermissionLevel: true };
    const calls = [];
    globalThis.__A8.dialMatrix = async (conn, path, query, method, body) => {
      calls.push({ conn, path, method, body: JSON.parse(body) });
      return { responseCode: 200, result: JSON.stringify({ user_id: '@bob:ex', access_token: 'tok-bob', device_id: 'devB' }) };
    };
    const input = {
      fillMode: 'unified', entryUrlLan: `${LAN}/`, entryUrlWan: `${WAN}/api/v1`, addressMode: 'wan',
      controllerLan: '', controllerWan: '', matrixLan: '', matrixWan: ''
    };
    const r = await AS.addAccount('', 'bob', 'pw', input);
    const bobScope = Scope.accountScopeIdOfProfile(LAN, [LAN, WAN], [LAN, WAN], '@bob:ex', WAN);
    t.eq('addAccount 新路径: 统一入口双槽 + 固定外网 → 目标连接（[内网, 外网] + wan 模式）',
      [r.ok, calls.length, calls[0].conn.entryUrl, calls[0].conn.entryUrlWan, calls[0].conn.addressMode,
        calls[0].conn.matrixHomeservers.map((a) => a.url), calls[0].conn.controllerUrls.map((a) => a.url)],
      [true, 1, LAN, WAN, 'wan', [LAN, WAN], [LAN, WAN]]);
    t.eq('addAccount 新路径: 同 server 复用部署级配置（网关保留）+ 停在新账号 + 完整地址配置入库',
      [globalThis.__A8.disk.gatewayAdminUrls.map((a) => a.url).join(','), globalThis.__A8.disk.matrix.userId,
        globalThis.__A8.disk.matrix.accessToken, r.scopeId, readAccountsDoc().currentScopeId,
        readAccountsDoc().accounts.find((a) => a.matrixUserId === '@bob:ex').entryUrlWan,
        readAccountsDoc().accounts.find((a) => a.matrixUserId === '@bob:ex').addressMode,
        readAccountsDoc().accounts.find((a) => a.matrixUserId === '@bob:ex').scopeId],
      ['http://gw:8080', '@bob:ex', 'tok-bob', bobScope, bobScope, WAN, 'wan', bobScope]);
    t.eq('addAccount 新路径: 旧 admin 账号仍在列表（旧单入口 scope 不变）',
      readAccountsDoc().accounts.map((a) => a.scopeId).sort(), [SCOPE_ADMIN_LAN_ONLY, bobScope].sort());
  }
  // 7.12 addAccount 新路径：仅外网入口（无当前部署）
  {
    resetA8();
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'carol', permissionLevel: 2, hasPermissionLevel: true };
    const calls = [];
    globalThis.__A8.dialMatrix = async (conn, path, query, method, body) => {
      calls.push({ conn, path, method, body: JSON.parse(body) });
      return { responseCode: 200, result: JSON.stringify({ user_id: '@carol:ex', access_token: 'tok-carol', device_id: 'devC' }) };
    };
    const input = {
      fillMode: 'unified', entryUrlLan: '', entryUrlWan: WAN, addressMode: 'auto',
      controllerLan: '', controllerWan: '', matrixLan: '', matrixWan: ''
    };
    const r = await AS.addAccount('', 'carol', 'pw', input);
    t.eq('addAccount 新路径: 仅外网入口 → 连接 entryUrl="" / entryUrlWan=WAN / 列表 [WAN]',
      [r.ok, calls[0].conn.entryUrl, calls[0].conn.entryUrlWan, calls[0].conn.matrixHomeservers.map((a) => a.url),
        calls[0].conn.controllerUrls.map((a) => a.url), globalThis.__A8.disk.entryUrl, globalThis.__A8.disk.entryUrlWan],
      [true, '', WAN, [WAN], [WAN], '', WAN]);
    t.eq('addAccount 新路径: 仅外网入口账号入库 + host 取外网入口',
      [readAccountsDoc().accounts.length, readAccountsDoc().accounts[0].entryUrl,
        readAccountsDoc().accounts[0].entryUrlWan, AS.deployHostOf(readAccountsDoc().accounts[0])],
      [1, '', WAN, 'at.example.com']);
  }
  // 7.13 addAccount 新路径：分地址（高级）含空槽 + 模式 + 保留按地址凭据
  {
    resetA8();
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'dave', permissionLevel: 2, hasPermissionLevel: true };
    const calls = [];
    globalThis.__A8.dialMatrix = async (conn, path, query, method, body) => {
      calls.push({ conn, path, method, body: JSON.parse(body) });
      return { responseCode: 200, result: JSON.stringify({ user_id: '@dave:ex', access_token: 'tok-dave', device_id: 'devD' }) };
    };
    const input = {
      fillMode: 'split', entryUrlLan: '', entryUrlWan: '', addressMode: 'lan',
      controllerLan: 'http://ctl.lan:18080', controllerWan: '',
      matrixLan: '', matrixWan: 'http://mx.wan:8008'
    };
    const r = await AS.addAccount('', 'dave', 'pw', input);
    t.eq('addAccount 新路径: 分地址槽（[空, 外网] 保序）+ 模式 lan',
      [r.ok, calls[0].conn.entryUrl, calls[0].conn.entryUrlWan, calls[0].conn.addressMode,
        calls[0].conn.matrixHomeservers.map((a) => a.url), calls[0].conn.controllerUrls.map((a) => a.url)],
      [true, '', '', 'lan', ['', 'http://mx.wan:8008'], ['http://ctl.lan:18080']]);
    const saved = readAccountsDoc().accounts[0];
    t.eq('addAccount 新路径: 分地址账号入库（槽位/空槽/模式/scope 含地址集）',
      [saved.matrixUrls, saved.controllerUrls, saved.addressMode, saved.entryUrl, saved.entryUrlWan,
        saved.scopeId, Scope.storageAcctOf(globalThis.__A8.disk)],
      [['', 'http://mx.wan:8008'], ['http://ctl.lan:18080'], 'lan', '', '',
        Scope.accountScopeIdOfProfile('', ['', 'http://mx.wan:8008'], ['http://ctl.lan:18080'], '@dave:ex', ''),
        Scope.storageAcctOf(globalThis.__A8.disk)]);
  }
  {
    // 分地址同 server 复用当前连接：保留按地址凭据（槽位一致时）与部署级配置
    resetA8();
    const cur = connOf(Model, {
      matrix: ['http://mx.lan:8008', 'http://mx.wan:8008'], controller: ['http://ctl.lan:18080'],
      userId: ADMIN, matrixToken: 'tok-admin', gateway: ['http://gw:8080'], mode: 'auto'
    });
    cur.matrixHomeservers[0].auth = { type: 'bearer', username: '', secret: 'addr-key' };
    cur.identity = identityOf(ADMIN, 1, 'http://ctl.lan:18080');
    globalThis.__A8.disk = cur;
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'erin', permissionLevel: 2, hasPermissionLevel: true };
    const calls = [];
    globalThis.__A8.dialMatrix = async (conn, path, query, method, body) => {
      calls.push({ conn, path, method, body: JSON.parse(body) });
      return { responseCode: 200, result: JSON.stringify({ user_id: '@erin:ex', access_token: 'tok-erin', device_id: 'devE' }) };
    };
    // 表单 auth 为每地址权威；stored/留空 + 同 URL → 沿用当前连接同槽已存凭据（保留按地址凭据）；
    // 未选鉴权（none）的槽显式清空，不把上一账号 auth 带给新账号
    const input = {
      fillMode: 'split', entryUrlLan: '', entryUrlWan: '', addressMode: 'wan',
      controllerLan: 'http://ctl.lan:18080', controllerWan: '',
      matrixLan: 'http://mx.lan:8008', matrixWan: 'http://mx.wan:8008',
      matrixAuthLan: { type: 'bearer', username: '', secret: '', stored: true, storedUser: '' }
    };
    const r = await AS.addAccount('', 'erin', 'pw', input);
    t.eq('addAccount 新路径: 分地址同 server 复用当前连接（stored 沿用当前连接按地址凭据/网关）',
      [r.ok, calls[0].conn.addressMode, calls[0].conn.gatewayAdminUrls.map((a) => a.url).join(','),
        calls[0].conn.matrixHomeservers[0].auth === null ? 'none' : calls[0].conn.matrixHomeservers[0].auth.type,
        globalThis.__A8.disk.matrixHomeservers.map((a) => a.url), globalThis.__A8.disk.controllerUrls.map((a) => a.url),
        globalThis.__A8.disk.addressMode],
      [true, 'wan', 'http://gw:8080', 'bearer', ['http://mx.lan:8008', 'http://mx.wan:8008'],
        ['http://ctl.lan:18080'], 'wan']);
  }
  // 7.14 addAccount 新路径：非法地址配置拦截（不拨号、不落盘）
  {
    resetA8();
    let dialed = 0;
    globalThis.__A8.dialMatrix = async () => { dialed++; return { responseCode: 200, result: '{}' }; };
    const base = {
      fillMode: 'unified', entryUrlLan: '', entryUrlWan: '', addressMode: 'auto',
      controllerLan: '', controllerWan: '', matrixLan: '', matrixWan: ''
    };
    const r1 = await AS.addAccount('', 'u', 'p', base);
    t.eq('addAccount 校验: 统一入口双槽都空 → 诚实报错且不拨号',
      [r1.ok, dialed, r1.error.includes('内网入口'), globalThis.__A8.disk], [false, 0, true, null]);
    const r2 = await AS.addAccount('', 'u', 'p', { ...base, entryUrlLan: 'ftp://x' });
    t.eq('addAccount 校验: 非法 scheme → 诚实报错且不拨号', [r2.ok, dialed, r2.error.includes('http')], [false, 0, true]);
    const r3 = await AS.addAccount('', 'u', 'p', { ...base, fillMode: 'split', controllerLan: 'http://ctl:18080' });
    t.eq('addAccount 校验: 分地址无 Matrix 地址 → 诚实报错且不拨号',
      [r3.ok, dialed, r3.error.includes('Matrix')], [false, 0, true]);
    const r4 = await AS.addAccount('', '', 'p', base);
    t.eq('addAccount 校验: 账号/密码缺失 → 先拦', [r4.ok, r4.error.includes('账号')], [false, true]);
  }
  // 7.15 addAccount 新路径：登录失败不落盘/不切连接（固定外网不可达 → 内联报错，不静默切换）
  {
    resetA8();
    const cur = connOf(Model, {
      entryUrl: LAN, addressMode: 'auto', userId: ADMIN, matrixToken: 'tok-admin', gateway: ['http://gw:8080']
    });
    cur.identity = identityOf(ADMIN, 1, LAN);
    globalThis.__A8.disk = cur;
    const calls = [];
    globalThis.__A8.dialMatrix = async (conn, path, query, method, body) => {
      calls.push({ conn });
      return { responseCode: 403, result: JSON.stringify({ error: 'Invalid password' }) };
    };
    const input = {
      fillMode: 'unified', entryUrlLan: LAN, entryUrlWan: WAN, addressMode: 'wan',
      controllerLan: '', controllerWan: '', matrixLan: '', matrixWan: ''
    };
    const r = await AS.addAccount('', 'bob', 'wrong', input);
    t.eq('addAccount 失败: 登录失败 → 返回诚实错误（401/403 归类文案），不写连接/不入库（当前账号保持原样）',
      [r.ok, r.error.includes('账号或密码'),
        globalThis.__A8.disk.matrix.userId, globalThis.__A8.disk.entryUrlWan, globalThis.__A8.disk.addressMode,
        readAccountsDoc().accounts.map((a) => a.matrixUserId), globalThis.__A8.saves.length],
      [false, true, ADMIN, '', 'auto', [ADMIN], 0]);
    t.eq('addAccount 失败: 拨号目标仍是固定外网模式（不静默改 auto）',
      [calls.length, calls[0].conn.addressMode, calls[0].conn.matrixHomeservers.map((a) => a.url)],
      [1, 'wan', [LAN, WAN]]);
  }
  // 7.16 旧 v1 明文账号文档迁移：补 entryUrlWan='' / addressMode='auto'（旧密码明文不残留）
  {
    resetA8();
    const v1 = {
      accounts: [{
        id: 'legacy-1', label: 'legacy', matrixUserId: '@legacy:ex', matrixUser: 'legacy',
        entryUrl: LAN, controllerUrls: [LAN], matrixUrls: [LAN],
        matrix: { accessToken: 'tok-legacy', deviceId: 'devL' }, controllerToken: '',
        identity: identityOf('@legacy:ex', 2, LAN), lastUsedAt: 10
      }],
      currentId: 'legacy-1'
    };
    const store = prefsStore('agentteams.accounts');
    store.set('agentteams.accounts.v1', JSON.stringify(v1));
    const list = await AS.listAccounts();
    t.eq('accountStore v1 迁移: 旧明文账号 → v2（entryUrlWan="" / addressMode="auto"）',
      [list.length, list[0].scopeId, list[0].entryUrl, list[0].entryUrlWan, list[0].addressMode],
      [1, Scope.accountScopeIdOfProfile(LAN, [LAN], [LAN], '@legacy:ex', ''), LAN, '', 'auto']);
    t.eq('accountStore v1 迁移: token 进 vault、v1 明文键删除',
      [globalThis.__A8.vault.get(vaultKey(list[0].scopeId, 'matrixToken')), store.has('agentteams.accounts.v1')],
      ['tok-legacy', false]);
    t.ok('accountStore v1 迁移: 写回 v2 无明文 token', !JSON.stringify(readAccountsDoc()).includes('tok-legacy'));
  }

  // ══════════════════════════════════════════════════════════════════════
  // 7b. PUT /config 合并（真实 handlePutConfig）：旧入口 / 双槽 / 清空 / 切回 / 兼容清理 / 指纹重签
  // ══════════════════════════════════════════════════════════════════════
  // 读回磁盘连接（保存后）与真实 configView 返回值；PUT 合并/派生/清理逻辑全部真实执行。
  {
    const seedPutConn = (spec) => {
      const c = connOf(Model, spec);
      c.configRev = 'r1';
      if (!spec.identity) {
        c.identity = identityOf(spec.userId || '', spec.level || 0, Model.controllerAddrSignature(c));
      }
      return c;
    };
    const putReset = (conn) => {
      globalThis.__PUT = { disk: conn, saves: [], restarts: [], invalidations: [], matrixAuthStatus: '' };
    };
    const putCfg = async (patch, rev = 'r1') => {
      const body = { config: patch };
      if (rev !== null) {
        body.config_rev = rev;
      }
      const resp = await P.handlePutConfig(JSON.stringify(body));
      return { code: resp.responseCode, json: JSON.parse(resp.result) };
    };
    const saved = () => globalThis.__PUT.disk;

    // 7b.1 旧单入口保存体（只带 entry_url）→ 旧行为逐字节（外网空、无 entry_url_wan、会话/身份保留）
    {
      putReset(seedPutConn({ entryUrl: LAN, userId: ADMIN, matrixToken: 'tok-admin',
        controllerToken: 'ctl-admin', level: 1 }));
      const r = await putCfg({ entry_url: `${LAN}/api/v1`, address_mode: 'auto' });
      const s = saved();
      t.eq('put: 旧单入口保存体（entry_url only）→ 200 + 旧行为（外网空、无 entry_url_wan）',
        [r.code, s.entryUrl, s.entryUrlWan, s.addressMode, s.matrixHomeservers.map((a) => a.url),
          s.controllerUrls.map((a) => a.url), r.json['entry_url_wan'], r.json['config_schema']],
        [200, LAN, '', 'auto', [LAN], [LAN], '', 'single']);
      t.eq('put: 旧单入口保存仍保留 Matrix 会话/controller token/identity（0 回归）',
        [s.matrix.accessToken, s.controllerToken, s.identity.state, s.identity.permissionLevel,
          s.identity.controllerSignature], ['tok-admin', 'ctl-admin', 'ok', 1, LAN]);
      t.ok('put: 旧单入口回写 wire 无 entry_url_wan 且 entry_url 在',
        !('entry_url_wan' in Model.toWire(s)) && Model.toWire(s)['entry_url'] === LAN);
      t.eq('put: 旧单入口地址集未变 → 不触发 scope 重开日志',
        [globalThis.__PUT.restarts.length, globalThis.__PUT.invalidations.length], [0, 0]);
    }

    // 7b.2 旧分地址保存体（无 entry 键）→ 严格旧口径：地址集变即清旧会话/凭据
    {
      putReset(seedPutConn({
        matrix: ['http://mx.lan:8008', ''], controller: ['http://ctl.lan:18080', ''],
        userId: ADMIN, matrixToken: 'tok-admin', controllerToken: 'ctl-admin', level: 1, mode: 'wan',
        gateway: ['http://gw:8080']
      }));
      const r = await putCfg({
        matrix_homeservers: ['http://mx.lan:8008', 'http://mx.wan:8008'],
        controller_urls: ['http://ctl.lan:18080', 'http://ctl.wan:18080'],
        sglang: { enabled: false, urls: ['http://sg:30000', ''] },
        gateway_admin_urls: ['http://gw:8080', ''],
        address_mode: 'lan'
      });
      const s = saved();
      t.eq('put: 旧分地址保存体 → 地址列表合并 / 模式写入 / entry 双槽保持空',
        [r.code, s.entryUrl, s.entryUrlWan, s.addressMode, s.matrixHomeservers.map((a) => a.url),
          s.controllerUrls.map((a) => a.url), s.sglangUrls.map((a) => a.url),
          s.gatewayAdminUrls.map((a) => a.url), r.json['config_schema']],
        [200, '', '', 'lan', ['http://mx.lan:8008', 'http://mx.wan:8008'],
          ['http://ctl.lan:18080', 'http://ctl.wan:18080'], ['http://sg:30000', ''],
          ['http://gw:8080', ''], 'legacy']);
      t.ok('put: 旧分地址回写 wire 无 entry 键（0 回归）',
        !('entry_url' in Model.toWire(s)) && !('entry_url_wan' in Model.toWire(s)) &&
        !('config_schema' in Model.toWire(s)));
      t.eq('put: 旧分地址地址集变化 → 沿用旧版严格口径清旧会话/controller token/identity',
        [s.matrix.userId, s.matrix.accessToken, s.controllerToken, s.identity.state],
        ['', '', '', 'none']);
    }

    // 7b.3 旧分地址保存体（地址集不变）→ 会话/凭据/身份保留（0 回归）
    {
      putReset(seedPutConn({
        matrix: ['http://mx.lan:8008', 'http://mx.wan:8008'],
        controller: ['http://ctl.lan:18080', ''], userId: ADMIN, matrixToken: 'tok-admin',
        controllerToken: 'ctl-admin', level: 1, mode: 'auto'
      }));
      const r = await putCfg({
        matrix_homeservers: ['http://mx.lan:8008', 'http://mx.wan:8008'],
        controller_urls: ['http://ctl.lan:18080', ''],
        address_mode: 'auto'
      });
      const s = saved();
      t.eq('put: 旧分地址地址集不变 → 会话/凭据/身份保留（0 回归）',
        [r.code, s.matrix.accessToken, s.controllerToken, s.identity.state, s.identity.permissionLevel],
        [200, 'tok-admin', 'ctl-admin', 'ok', 1]);
    }

    // 7b.4 统一入口双槽补丁：旧单入口 → 补外网入口（不登出 / 不清 token / 身份重签）
    {
      putReset(seedPutConn({ entryUrl: LAN, userId: ADMIN, matrixToken: 'tok-admin',
        controllerToken: 'ctl-admin', level: 2 }));
      const r = await putCfg({ entry_url: LAN, entry_url_wan: `${WAN}/api/v1`, address_mode: 'wan' });
      const s = saved();
      t.eq('put: 补外网入口（双槽补丁）→ entryUrlWan / [内网, 外网] / address_mode',
        [r.code, s.entryUrl, s.entryUrlWan, s.addressMode, s.matrixHomeservers.map((a) => a.url),
          s.controllerUrls.map((a) => a.url), r.json['entry_url'], r.json['entry_url_wan'],
          r.json['config_schema'], r.json['address_mode']],
        [200, LAN, WAN, 'wan', [LAN, WAN], [LAN, WAN], LAN, WAN, 'single', 'wan']);
      t.eq('put: 补外网入口 → Matrix 会话/controller token 不丢（不登出）',
        [s.matrix.accessToken, s.matrix.userId, s.controllerToken], ['tok-admin', ADMIN, 'ctl-admin']);
      t.eq('put: 补外网入口 → identity 保留并重签指纹 lan→lan|wan（级别不丢）',
        [s.identity.state, s.identity.permissionLevel, s.identity.controllerSignature],
        ['ok', 2, `${LAN}|${WAN}`]);
      t.ok('put: 补外网入口回写 wire 含 entry_url + entry_url_wan + config_schema',
        Model.toWire(s)['entry_url'] === LAN && Model.toWire(s)['entry_url_wan'] === WAN &&
        Model.toWire(s)['config_schema'] === 'single');
      t.eq('put: 补外网入口 → scope 变化触发数据/同步域重开（但账号未换）',
        [globalThis.__PUT.restarts.length, globalThis.__PUT.invalidations.length,
          globalThis.__PUT.restarts[0], globalThis.__PUT.invalidations[0]],
        [1, 1, 'config.scope', 'config.scope']);
      t.eq('put: configView effective 按固定外网选路（= 外网入口）', r.json['effective']['matrix'], WAN);
    }

    // 7b.5 双槽 → 清空外网槽（保留内网）：外网键消失；会话/身份保留并重签回内网指纹
    {
      const base = seedPutConn({ entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan',
        userId: ADMIN, matrixToken: 'tok-admin', controllerToken: 'ctl-admin', level: 2 });
      putReset(base);
      const r = await putCfg({ entry_url: LAN, entry_url_wan: '' });
      const s = saved();
      t.eq('put: 清空外网槽 → 外网空、列表 [内网]、地址模式沿用（未带 address_mode 不改）',
        [r.code, s.entryUrl, s.entryUrlWan, s.addressMode, s.matrixHomeservers.map((a) => a.url),
          s.controllerUrls.map((a) => a.url), r.json['entry_url_wan'], r.json['config_schema']],
        [200, LAN, '', 'wan', [LAN], [LAN], '', 'single']);
      t.ok('put: 清空外网槽后 wire 无 entry_url_wan', !('entry_url_wan' in Model.toWire(s)));
      t.eq('put: 清空外网槽 → 会话/凭据保留 + identity 重签回 lan',
        [s.matrix.accessToken, s.controllerToken, s.identity.state, s.identity.permissionLevel,
          s.identity.controllerSignature], ['tok-admin', 'ctl-admin', 'ok', 2, LAN]);
      t.eq('put: 清空外网槽 → 固定外网 mode 下 effective 回退首个非空（内网）',
        r.json['effective']['matrix'], LAN);
    }

    // 7b.6 双槽 → 切回分地址（两槽都清 + 列表补丁）：按旧口径清旧会话/身份
    {
      putReset(seedPutConn({ entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan',
        userId: ADMIN, matrixToken: 'tok-admin', controllerToken: 'ctl-admin', level: 1 }));
      const r = await putCfg({
        entry_url: '', entry_url_wan: '',
        matrix_homeservers: ['http://mx:8008'], controller_urls: ['http://ctl:18080'], address_mode: 'auto'
      });
      const s = saved();
      t.eq('put: 双槽切回分地址 → entry 双槽清空 + 列表按补丁重建',
        [r.code, s.entryUrl, s.entryUrlWan, s.matrixHomeservers.map((a) => a.url),
          s.controllerUrls.map((a) => a.url), r.json['config_schema'], r.json['entry_url'], r.json['entry_url_wan']],
        [200, '', '', ['http://mx:8008'], ['http://ctl:18080'], 'legacy', '', '']);
      t.ok('put: 切回分地址后 wire 无 entry 键',
        !('entry_url' in Model.toWire(s)) && !('entry_url_wan' in Model.toWire(s)));
      t.eq('put: 切回分地址（地址不重叠）→ 旧 Matrix 会话/controller token/identity 清理',
        [s.matrix.accessToken, s.controllerToken, s.identity.state], ['', '', 'none']);
    }

    // 7b.7 仅外网入口补丁（内网空）→ unified + 派生 [WAN] + schema single
    {
      putReset(seedPutConn({ matrix: ['http://mx.old:8008'], controller: ['http://ctl.old:18080'],
        userId: ADMIN, matrixToken: 'tok-admin', controllerToken: 'ctl-admin', level: 1 }));
      const r = await putCfg({ entry_url: '', entry_url_wan: `${WAN}/`, address_mode: 'auto' });
      const s = saved();
      t.eq('put: 仅外网入口补丁 → entryUrl 空 / entryUrlWan WAN / 列表 [WAN] / schema single',
        [r.code, s.entryUrl, s.entryUrlWan, s.matrixHomeservers.map((a) => a.url),
          s.controllerUrls.map((a) => a.url), r.json['entry_url'], r.json['entry_url_wan'],
          r.json['config_schema']],
        [200, '', WAN, [WAN], [WAN], '', WAN, 'single']);
      t.ok('put: 仅外网入口回写 wire 含 entry_url="" + entry_url_wan',
        Model.toWire(s)['entry_url'] === '' && Model.toWire(s)['entry_url_wan'] === WAN);
      t.eq('put: 换成不重叠地址 → 旧会话/凭据清理', [s.matrix.accessToken, s.controllerToken, s.identity.state],
        ['', '', 'none']);
    }

    // 7b.8 快捷写 address_mode（无 entry 键）：双槽与列表原样保留；非法值归 auto
    {
      putReset(seedPutConn({ entryUrl: LAN, entryUrlWan: WAN, addressMode: 'auto',
        userId: ADMIN, matrixToken: 'tok-admin', controllerToken: 'ctl-admin', level: 1 }));
      const r1 = await putCfg({ address_mode: 'lan' });
      const s1 = saved();
      t.eq('put: 快捷写 address_mode=lan → 双槽入口/列表原样保留 + 模式生效',
        [r1.code, s1.entryUrl, s1.entryUrlWan, s1.addressMode, s1.matrixHomeservers.map((a) => a.url),
          s1.matrix.accessToken, s1.identity.state, s1.identity.controllerSignature],
        [200, LAN, WAN, 'lan', [LAN, WAN], 'tok-admin', 'ok', `${LAN}|${WAN}`]);
      const r2 = await putCfg({ address_mode: 'bogus' });
      t.eq('put: 非法 address_mode 归一 auto（双槽保留）', [r2.code, saved().addressMode, saved().entryUrlWan],
        [200, 'auto', WAN]);
    }

    // 7b.9 旧调用只带 entry_url（无 entry_url_wan）→ 双槽作为整体提交：外网槽按空清掉
    {
      putReset(seedPutConn({ entryUrl: LAN, entryUrlWan: WAN, addressMode: 'auto',
        userId: ADMIN, matrixToken: 'tok-admin', controllerToken: 'ctl-admin', level: 1 }));
      const r = await putCfg({ entry_url: LAN });
      const s = saved();
      t.eq('put: 旧调用只带 entry_url → 外网槽按空（双槽整体提交语义）；旧地址仍在 → 会话保留',
        [r.code, s.entryUrl, s.entryUrlWan, s.matrixHomeservers.map((a) => a.url),
          s.matrix.accessToken, s.controllerToken, s.identity.controllerSignature],
        [200, LAN, '', [LAN], 'tok-admin', 'ctl-admin', LAN]);
    }

    // 7b.10 换外网入口（WAN → WAN2）：地址集不兼容 → 保守清旧会话/凭据/身份
    {
      putReset(seedPutConn({ entryUrl: LAN, entryUrlWan: WAN, addressMode: 'auto',
        userId: ADMIN, matrixToken: 'tok-admin', controllerToken: 'ctl-admin', level: 1 }));
      const r = await putCfg({ entry_url: LAN, entry_url_wan: 'https://other.example.com', address_mode: 'auto' });
      const s = saved();
      t.eq('put: 换外网入口（不重叠）→ 保守清理旧会话/controller token/identity，新列表 [内网, 新外网]',
        [r.code, s.entryUrlWan, s.matrixHomeservers.map((a) => a.url), s.matrix.accessToken,
          s.controllerToken, s.identity.state],
        [200, 'https://other.example.com', [LAN, 'https://other.example.com'], '', '', 'none']);
    }

    // 7b.11 统一入口双槽相同 → 重复保存幂等（幂等/无变化）
    {
      putReset(seedPutConn({ entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan',
        userId: ADMIN, matrixToken: 'tok-admin', controllerToken: 'ctl-admin', level: 1 }));
      const r = await putCfg({ entry_url: LAN, entry_url_wan: WAN, address_mode: 'wan' });
      const s = saved();
      t.eq('put: 双槽原样重存 → 幂等（会话/凭据/身份/列表不变、不触发 scope 重开）',
        [r.code, s.entryUrl, s.entryUrlWan, s.matrixHomeservers.map((a) => a.url), s.matrix.accessToken,
          s.controllerToken, s.identity.controllerSignature, globalThis.__PUT.restarts.length],
        [200, LAN, WAN, [LAN, WAN], 'tok-admin', 'ctl-admin', `${LAN}|${WAN}`, 0]);
    }

    // 7b.12 统一入口形态跳过列表凭据缺口校验（旧分地址残留 basic 缺密码不误报）；分地址仍拦
    {
      putReset(seedPutConn({ entryUrl: LAN, userId: ADMIN, matrixToken: 'tok-admin', level: 1 }));
      const r1 = await putCfg({
        entry_url: LAN, entry_url_wan: WAN,
        matrix_homeservers: [{ url: LAN, auth: { type: 'basic', username: 'u', password: '' } }]
      });
      t.eq('put: 统一入口形态忽略列表凭据缺口（单一事实源口径）', [r1.code, saved().entryUrlWan], [200, WAN]);
      putReset(seedPutConn({ matrix: ['http://mx:8008', ''], controller: ['http://ctl:18080', ''], userId: '', level: 0 }));
      const r2 = await putCfg({
        matrix_homeservers: [{ url: 'http://mx:8008', auth: { type: 'basic', username: 'u', password: '' } }],
        controller_urls: ['http://ctl:18080', '']
      });
      t.ok('put: 分地址形态仍拦凭据缺口（400 点名 Matrix 第 1 个地址）',
        r2.code === 400 && String(r2.json['detail']).includes('Matrix 第 1 个地址'));
    }

    // 7b.13 读失败拒保存 / rev 锁（旧护栏未改变）
    {
      putReset(seedPutConn({ entryUrl: LAN, userId: ADMIN, matrixToken: 'tok-admin', level: 1 }));
      const stale = await putCfg({ entry_url: LAN, entry_url_wan: WAN }, 'r-old');
      t.ok('put: rev 锁仍生效（旧 rev → 409）', stale.code === 409);
      putReset(null);
      const noRev = await putCfg({ entry_url: LAN }, null);
      t.ok('put: 首写无 rev（无旧配置）→ 允许', noRev.code === 200 && saved().entryUrl === LAN);
    }
  }

  // ══════════════════════════════════════════════════════════════════════
  // 8. 源码接线 / i18n / 旧行为 0 回归断言
  // ══════════════════════════════════════════════════════════════════════
  const csSrc = connFamilySrc();
  const acctSrc = src('services/AccountStore.ets');
  // 账号族源码断言覆盖「壳 + account-store 三子模块」
  const acctSrcAll = acctSrc + '\n' + src('services/account-store/accountProfile.ets')
    + '\n' + src('services/account-store/accountAuth.ets')
    + '\n' + src('services/account-store/accountVault.ets');
  const centerSrc = src('components/account/AccountCenter.ets');
  const addPageSrc = src('pages/AccountAddPage.ets');   // 添加账号表单自 AccountCenter 内嵌迁独立整页
  const spSrc = src('pages/SettingsPage.ets');
  const acctPageSrc = src('pages/AccountCenterPage.ets'); // 地址配置段已迁入整页
  const entrySecSrc = src('components/settings/SettingsAddressSections.ets');
  const slotViewSrc = src('components/settings/AddrSlotView.ets');
  const formSrc = src('services/settings/settingsForm.ets');
  const textSrc = src('services/settings/settingsText.ets');
  const cfgHSrc = src('services/local/config/cfgHandlers.ets');
  const cfgASrc = src('services/local/config/cfgAddress.ets');
  const atCfgSrc = src('services/AtConfig.ets');
  const scopeSrc = src('services/AccountScope.ets');
  const detectSrc = src('services/local/config/AddressDetect.ets');
  const acctAddrSrc = src('services/settings/accountAddr.ets');

  t.hasAll('接线: ConnectionStore 双槽模型/派生/wire/导入', csSrc, [
    'entryUrlWan: string;', "deriveEntryAddressesDual", "'entry_url_wan'", "rec['entry_url_wan'] = conn.entryUrlWan",
    'normalizeEntrySlotUrls', 'normalizeAddressMode', 'entryUrlWan: \'\''
  ]);
  t.hasAll('接线: cfgHandlers PUT 双槽意图 + 兼容清理 + 指纹重签', cfgHSrc, [
    "['entry_url_wan']", 'entryWanIntent', 'addrSetsCompatible',
    'deriveEntryAddressesDualWithAuth(merged.entryUrl, merged.entryUrlWan,',
    'merged.identity.controllerSignature = controllerAddrSignature(merged)', 'normalizeAddressMode(am)',
    "['entry_auth_lan']", "['entry_auth_wan']", 'mergeEntryAuth', 'entryAuthGapMessage'
  ]);
  t.hasAll('接线: cfgAddress configView 透出双槽与 schema', cfgASrc, [
    "out['entry_url_wan'] = c.entryUrlWan", "out['config_schema'] = (c.entryUrl.length > 0 || c.entryUrlWan.length > 0) ? 'single' : 'legacy';"
  ]);
  t.hasAll('接线: AtConfig 读 entry_url_wan', atCfgSrc, ['entryUrlWan: string;', "entryUrlWan: strOf(raw, 'entry_url_wan', '')"]);
  t.hasAll('接线: AccountScope 外网入口参与 serverKey / 兼容判定', scopeSrc, [
    'addressSetsOfProfile', 'addressSetsOfConn', 'addressSetsCompatible', 'entryUrlWan: string = \'\'',
    'entryUrlWan ? conn.entryUrlWan'
  ]);
  t.hasAll('接线: AccountStore 双槽 + 地址模式 + 槽位 + 迁移 + addAccount 扩展', acctSrcAll, [
    'entryUrlWan: string;', 'addressMode: string;', 'findOrMigratePrev', 'applyAccountAddresses', 'sameServerConn',
    'buildAddTarget', 'accountAddrPlanOf', 'accountAddrProblemOf', 'deriveEntryAddressesDualWithAuth(lan, wan,',
    'addr: AccountAddressInput | null = null', 'matrixPasswordLogin(conn, user, password)',
    'entryAuthLan', 'StoredAddrAuth', 'authVersion', 'resolveAddAuth', 'slotsToAddrsWithAuth'
  ]);
  t.hasAll('接线: 统一入口双槽 UI + 隐藏其它地址 + 地址模式行（宿主页 = AccountCenterPage 整页）', entrySecSrc + '\n' + spSrc + '\n' + acctPageSrc, [
    '@Prop entryUrlWan', 'onUrlWan', 'at_settings_entry_lan', 'at_settings_entry_wan', 'at_settings_entry_lan_ph',
    'at_settings_entry_wan_ph', 'onUrlBlur', "@State entryUrlWan", 'if (this.entryMode !== \'unified\')',
    'entryUrlWan: this.entryUrlWan', 'SettingsAddressModeSection'
  ]);
  t.hasAll('接线: 双槽保存/回填/校验/测试/清空（宿主页 = AccountCenterPage 整页）', spSrc + '\n' + formSrc + '\n' + textSrc + '\n' + acctPageSrc, [
    'inp.entryUrlWan = this.entryUrlWan', 'inp.cfgEntryUrlWan = this.cfg !== null ? this.cfg.entryUrlWan : \'\'',
    'inp.entryAuthLan = this.entryAuthLan', 'inp.entryAuthWan = this.entryAuthWan',
    'entriesSnapshotOf(this.formSlots, this.entryMode, this.entryUrl, this.entryUrlWan,',
    'validateForSaveText(this.formSlots, this.entryMode, this.entryUrl,',
    'this.entryAuthLan, this.entryAuthWan', 'this.entryUrlWan = fill.entryUrlWan',
    'familyEntriesOf(f, this.formSlots, this.entryMode, this.entryUrl, this.entryUrlWan,',
    'deriveEntryAddressesDualWithAuth(entryUrl, entryUrlWan,', 'entryIssueTexts', 'entryAddressCountOf',
    'inp.entryUrlWan = this.entryUrlWan'
  ]);
  t.hasAll('接线: http(s) 自动识别（入口失焦 + 分地址槽失焦回填；宿主页 = AccountCenterPage 整页）', spSrc + '\n' + entrySecSrc + '\n' + slotViewSrc + '\n' + acctPageSrc, [
    'detectAddressInput', 'detectEntryField', 'detectSlotField', 'detectBeforeSave', 'addrDetectHintText',
    'entryDetectHint', 'onUrlBlur(this.fi * 2, v)', '.onBlur((): void => {', 'slotDetectIndex',
    'await this.detectBeforeSave();'
  ]);
  t.hasAll('接线: AccountAddPage 添加账号完整地址配置（填法/双槽/四槽/模式/识别/校验/登录；自 AccountCenter 内嵌表单迁独立整页）', addPageSrc, [
    'ACC_FILL_UNIFIED', 'ACC_FILL_SPLIT', 'addFillMode', 'addMode', 'at_accounts_addr_unified',
    'at_accounts_addr_split', 'at_settings_entry_lan_ph', 'at_settings_entry_wan_ph', 'at_settings_addrmode_auto',
    'at_settings_addrmode_lan', 'at_settings_addrmode_wan', 'detectAddField', 'detectAddAddresses',
    'accountAddrProblemOf', 'addAccount(input.entryUrlLan, user, pass, input)', 'at_accounts_split_controller',
    'at_accounts_split_matrix', 'ACC_FIELD_CTRL_LAN', 'ACC_FIELD_MATRIX_WAN', 'addrDetectHintText',
    'currentAddPrefill', 'accountAddrSlotProblemOf', 'addSlotErrText', 'AddrSlotView', 'fillSlotAuth',
    'AccountAddrAuthInput', 'pickAddAuthType', 'setAddAuthField'
  ]);
  t.notHas('接线: AccountCenter 旧单入口变量已移除', centerSrc, 'this.addEntry =');
  t.notHas('接线: AccountCenter 旧入口预检已移除（复用共享校验）', centerSrc, 'entryLooksValid');
  t.hasAll('接线: http(s) 自动识别 helper 策略（显式/非法/探测顺序/兜底/超时）', detectSrc, [
    "DETECT_VIA_EXPLICIT", "DETECT_VIA_FALLBACK_HTTP", "DETECT_VIA_FALLBACK_HTTPS", 'DETECT_PROBE_TIMEOUT_MS',
    "raw.indexOf('://')", 'hp.port === 443', 'isDirectHost', 'detectAddressWithProbe', 'detectAddressInput',
    'addressProblem(`http://${out.raw}`)', 'isDirectHost(hp.host) ? \'http\' : \'https\''
  ]);
  t.hasAll('接线: 添加账号地址纯逻辑（统一/分地址/槽位/错误码）', acctAddrSrc, [
    'ACC_FILL_UNIFIED', 'ACC_FILL_SPLIT', 'ACC_ERR_NO_ENTRY', 'ACC_ERR_NO_MATRIX', 'accountAddrPlanOf',
    'accountAddrProblemOf', 'slotPairOf', 'accountAddressInputOfSlots', 'accountAddressInputOfConn'
  ]);
  t.hasAll('接线: 识别提示/校验文案函数', textSrc, [
    'entryIssueTexts', 'addrDetectHintText', 'at_addr_detect_hint_probed', 'at_addr_detect_hint_fallback_http',
    'at_addr_detect_hint_fallback_https', 'at_settings_entry_lan', 'at_settings_entry_wan'
  ]);
  // Node ≥26 strip 模式保留注释（原 Node 24 transform 经 SWC 重序列化丢注释）→ 先
  // stripComments 再测。语义不变 = L3 只允许出现在注释、不进入代码。
  t.ok('接线: settingsText 仍无 L3 正向门控/文案（产品仅 L1/L2）',
    !/L3/.test(stripComments(stripTypes(textSrc))) || !textSrc.includes('L3'));
  t.hasAll('接线: settingsAccount 部署 host 双槽回退（内网入口 → 外网入口）',
    src('services/settings/settingsAccount.ets'), ['conn.entryUrlWan', 'cfg.entryUrlWan']);
  t.hasAll('接线: AccountStore/AccountCenter 旧 L3 无残留',
    acctSrcAll + '\n' + centerSrc, ['normalizeRoleLevel', 'ROLE_LEVEL_L2']);

  // i18n：新增键 base+en 同步（键集一致由 03 覆盖；此处点名新增键并确认无空值）
  const baseRaw = JSON.parse(readFileSync(join(ETS, '..', 'resources/base/element/string.json'), 'utf8')).string;
  const enRaw = JSON.parse(readFileSync(join(ETS, '..', 'resources/en/element/string.json'), 'utf8')).string;
  const baseMap = new Map(baseRaw.map((s) => [s.name, s.value]));
  const enMap = new Map(enRaw.map((s) => [s.name, s.value]));
  const a8Keys = ['at_settings_entry_lan', 'at_settings_entry_wan', 'at_settings_entry_lan_ph',
    'at_settings_entry_wan_ph', 'at_settings_entry_hint', 'at_settings_entry_required',
    'at_addr_detect_hint_probed', 'at_addr_detect_hint_fallback_http', 'at_addr_detect_hint_fallback_https',
    'at_accounts_addr_fill', 'at_accounts_addr_unified', 'at_accounts_addr_split', 'at_accounts_add_mode_hint',
    'at_accounts_split_controller', 'at_accounts_split_matrix', 'at_accounts_addr_no_entry',
    'at_accounts_addr_no_matrix', 'at_accounts_add_hint', 'at_accounts_sub'];
  for (const k of a8Keys) {
    t.ok(`i18n: 键 ${k} base+en 均有值`, baseMap.has(k) && enMap.has(k) &&
      String(baseMap.get(k)).trim().length > 0 && String(enMap.get(k)).trim().length > 0);
  }
  t.ok('i18n: 双槽/自动识别相关文案 en 无中文', a8Keys.every((k) => !/[\u4e00-\u9fff]/.test(String(enMap.get(k)))));
  t.ok('i18n: 已移除被替代的旧键（at_settings_entry_ph / at_accounts_entry_ph / at_accounts_entry_invalid）',
    !baseMap.has('at_settings_entry_ph') && !baseMap.has('at_accounts_entry_ph') &&
    !baseMap.has('at_accounts_entry_invalid') && !enMap.has('at_settings_entry_ph') &&
    !enMap.has('at_accounts_entry_ph') && !enMap.has('at_accounts_entry_invalid'));
  t.ok('i18n: 全仓无旧键引用', ![/at_settings_entry_ph|at_accounts_entry_ph|at_accounts_entry_invalid/].some(
    (re) => re.test(centerSrc + spSrc + entrySecSrc + textSrc + acctPageSrc)));
  // 旧行为 0 回归：旧键/旧单入口路径仍在
  t.hasAll('回归: 旧单入口行为路径保留（deriveEntryAddresses / 旧保存体 / 旧回填）', csSrc + '\n' + formSrc, [
    'export function deriveEntryAddresses(raw: string): EntryAddresses', "entryMode = (c.entryUrl.length > 0 || c.entryUrlWan.length > 0) ? 'unified' : 'split'",
    'if (inp.cfgEntryUrl.length > 0 || inp.cfgEntryUrlWan.length > 0)', "body['entry_url'] = lan"
  ]);
  t.hasAll('回归: 旧账号文档兼容路径保留（缺省 auto/空）', acctSrcAll, [
    "normalizeAddressMode(strOf(rec, 'addressMode', ''))", "strOf(rec, 'entryUrlWan', '')",
    "entryUrlWan: ''", "addressMode: 'auto'"
  ]);
  // 无 L3 残留（全仓非 selfcheck 扫描与 03 重复，这里只覆盖新增/改动文件）
  const l3Hits = [];
  for (const [name, text] of [['AccountCenter', centerSrc], ['accountAddr', acctAddrSrc], ['AddressDetect', detectSrc],
    ['AccountStore', acctSrc], ['settingsForm', formSrc], ['settingsText', textSrc], ['cfgHandlers', cfgHSrc],
    ['AccountCenterPage', acctPageSrc]]) {
    if (/scopeIsL3|isL3\b|permissionLevel\s*===?\s*3|at_home_identity_l3/.test(text)) {
      l3Hits.push(name);
    }
  }
  t.eq('回归: 改动文件无 L3 残留', l3Hits, []);
}
