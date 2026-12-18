/*
 * 地址鉴权 / 认证模式 + scope/地址模式口径。
 *
 * 口径：
 *   - scope = 服务器地址集（统一入口 [内网, 外网]；分地址 Controller/Matrix 两族）+ 账号；
 *     **地址模式不改 scope；地址鉴权不改 scope**；只有地址集变（补/删外网入口、换内网入口）才换 scope。
 *   - 地址鉴权 = 每地址槽 AtAddressAuth：none（服务自身认证）/ basic（用户名+密码）/ bearer（API Key）；
 *     统一入口内/外网各一槽（wire entry_auth_lan/entry_auth_wan；vault 别名 addr:entry:lan/wan）；
 *     分地址 Controller/Matrix 各两槽（既有模型）；添加账号统一入口/分地址 6 槽各带鉴权；
 *     账号档案只存元数据（type/username/hasSecret），密文进 vault 账号级按地址别名。
 *
 * 全部读真实源码执行（Node 24 stripTypeScriptTypes；不联网/不碰设备/不绑定提交号）：
 *   1) 入口鉴权模型/wire/派生/脱敏/导入校验/configView 脱敏；
 *   2) 连接层 vault（addr:entry:lan|wan 别名：明文迁移→***、回填、写/删、缺值诚实报错）；
 *   3) PUT /config 每入口鉴权合并（`***` 与留空继承、none/清空、类型切换、缺口/无地址拦截、切分地址清空、
 *      与旧配置逐字节兼容、auth/mode 不改 scope）；
 *   4) 设置页纯逻辑（入口鉴权校验/回填/stored 同步/保存体/派生条目带 auth/识别提示不变）；
 *   5) 选路（真实 AtLocalCore pinned/ordered + headersForUrl/matrixHeaders + cfgAuth.authHeadersOf）：
 *      地址模式 × 鉴权 × 槽空回退下按地址选 Authorization；
 *   6) AccountStore（真实 + 内存 prefs/vault stub）：账号每地址认证元数据/密文、addAccount 6 槽鉴权、
 *      saveCurrentAccount/switchToAccount/removeAccount/迁移、旧文档缺省 none、新档案 auth 权威（不泄漏）；
 *   7) 源码/i18n/no L3 接线。
 */
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { src, ETS, stripImports, stripTypes, extractFn, makeHolder, writeGenModule, installI18nStub } from './lib.mjs';

// ── 公共工具 ────────────────────────────────────────────────────────────

function constDecl(source, name) {
  const re = new RegExp(`^(?:export )?const ${name}\\b[^=]*=\\s*[\\s\\S]*?;\\s*$`, 'm');
  const m = re.exec(source);
  return m ? m[0].replace(/^export /, '') : '';
}

function mustFn(source, name) {
  const f = extractFn(source, name);
  if (!f) {
    throw new Error(`源码抽取失败：${name}`);
  }
  return f;
}

// 连接/账号族纯函数迁至 services/{connection,account}-store/*——源码抽取与接线断言覆盖「壳 + 子模块」全族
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
// 壳含 `export {...} from './account-store/...';` 再导出行——生成模块无该子模块路径，整行剔除
function stripReexports(s) {
  return s.replace(/^export\s*\{[\s\S]*?\}\s*from\s*'[^']+';\s*\n/gm, '');
}

const js = (s) => stripTypes(stripImports(s));

async function loadPure() {
  const jsonUtil = await writeGenModule('a8b-json-util.mjs', js(src('services/JsonUtil.ets')));
  const roleLevel = await writeGenModule('a8b-role-level.mjs', js(src('services/RoleLevel.ets')));
  const logRedact = await writeGenModule('a8b-log-redact.mjs', js(src('services/LogRedact.ets')));
  const errorText = await writeGenModule('a8b-error-text.mjs', js(src('services/ErrorText.ets')));
  const addrVal = await writeGenModule('a8b-addr-validation.mjs', js(src('components/settings/AddrValidation.ets')));
  const cfgTypes = await writeGenModule('a8b-cfg-types.mjs', js(src('services/local/config/cfgTypes.ets')));
  return { jsonUtil, roleLevel, logRedact, errorText, addrVal, cfgTypes };
}

// ── 1) 地址模型（真实 ConnectionStore 函数）────────────────────────────────

const MODEL_FNS = ['stripTailSlash', 'normalizeEntryUrl', 'normalizeEntrySlotUrls', 'copyAuth',
  'deriveEntryAddressesDualWithAuth', 'deriveEntryAddressesDual', 'deriveEntryAddresses',
  'normalizeAddressMode', 'controllerAddrSignature', 'connectionAddrScope', 'connectionScopeKey',
  'emptyMyIdentity', 'shiftWanSolo', 'parseAddressAuth', 'parseAddress', 'addrList', 'parseMyIdentity',
  'identityToWire', 'connectionFromWire', 'addressToWire', 'entryAuthToWire', 'addrListToWireOf',
  'addrListToWire', 'wireOf', 'toWire', 'toWireForStorage', 'emptyConnection', 'hasMatrixIdentity',
  'connLabel', 'importTypeLabel', 'importRedactedEntries', 'importRedactedTop', 'validateConfigImportText'];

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

// ── 2) 连接层 vault（真实 ConnectionStore 凭据迁移/回填/写删函数 + 内存 vault）──

const VAULT_FNS = ['collectAndRedactWire', 'hydrateWireSecrets', 'migratePlaintextWire',
  'writeConnectionSecrets', 'putConnectionSecrets', 'removeStaleConnectionSecrets',
  'removeConnectionSecrets', 'wireFamilyList', 'familyAddressesOf',
  'pushWireSecret', 'addrSecretAlias'];

function loadConnVault(pure) {
  const cs = connFamilySrc();
  const scopeFns = ['stripTailSlash', 'normalizeEntryUrl', 'normalizeEntrySlotUrls', 'copyAuth',
    'deriveEntryAddressesDualWithAuth', 'normalizeAddressMode', 'controllerAddrSignature',
    'connectionAddrScope', 'connectionScopeKey', 'emptyMyIdentity', 'parseAddressAuth'];
  const body = [
    constDecl(cs, 'REDACTED'),
    constDecl(cs, 'FAMILY_KEYS'),
    constDecl(cs, 'ENTRY_AUTH_WIRE_KEYS'),
    constDecl(cs, 'ENTRY_AUTH_KINDS'),
    "const SECRET_KIND_MATRIX_TOKEN = 'matrixToken';",
    "const SECRET_KIND_CONTROLLER_TOKEN = 'controllerToken';",
    "const SECRET_KIND_ADMIN_PASSWORD = 'adminPassword';",
    "const SECRET_KIND_CONSOLE_SESSION = 'consoleSession';",
    ...scopeFns.map((n) => mustFn(cs, n)),
    ...VAULT_FNS.map((n) => mustFn(cs, n)),
    // vault + serverKey 依赖（最小实现；连接作用域直接用 AccountScope 真实函数太重，这里按
    // vaultScopeOf 的语义等价实现：有 mxid 用 serverKey:mxid，未登录但有两族地址用 m/c 指纹）
    `
function shortHashOf(input) {
  let h1 = 0x811c9dc5;
  for (let i = 0; i < input.length; i++) { h1 ^= input.charCodeAt(i); h1 = Math.imul(h1, 0x01000193); }
  let h2 = 0x9e3779b9;
  for (let i = input.length - 1; i >= 0; i--) { h2 ^= input.charCodeAt(i); h2 = Math.imul(h2, 0x85ebca6b); }
  return ('00000000' + (h1 >>> 0).toString(16)).slice(-8) + ('0000' + ((h2 >>> 0) >>> 16).toString(16)).slice(-4);
}
function canonicalUrlsOf(urls) {
  const out = [];
  for (const raw of urls) {
    let u = String(raw || '').trim();
    while (u.length > 0 && u.charAt(u.length - 1) === '/') { u = u.substring(0, u.length - 1); }
    if (u.length > 0 && out.indexOf(u) < 0) { out.push(u); }
  }
  out.sort((a, b) => a === b ? 0 : (a < b ? -1 : 1));
  return out;
}
function serverKeyOf(conn) {
  if (conn === null) { return ''; }
  const mx = []; const ctl = [];
  for (const a of conn.matrixHomeservers) { if (a.url.trim().length > 0) { mx.push(a.url.trim()); } }
  for (const a of conn.controllerUrls) { if (a.url.trim().length > 0) { ctl.push(a.url.trim()); } }
  const e = normalizeEntryUrl(conn.entryUrl ? conn.entryUrl : '');
  const w = normalizeEntryUrl(conn.entryUrlWan ? conn.entryUrlWan : '');
  const sm = e.length > 0 || w.length > 0 ? [e, w] : mx;
  const sc = e.length > 0 || w.length > 0 ? [e, w] : ctl;
  const c1 = canonicalUrlsOf(sm); const c2 = canonicalUrlsOf(sc);
  if (c1.length === 0 && c2.length === 0) { return ''; }
  return 's' + shortHashOf('m:' + c1.join('|') + '\\nc:' + c2.join('|'));
}
function vaultScopeOf(conn) {
  if (conn === null) { return 'local:anon'; }
  const uid = conn.matrix.userId.trim();
  const sk = serverKeyOf(conn);
  if (uid.length > 0 && sk.length > 0) { return sk + ':' + uid; }
  if (sk.length > 0) { return sk + ':anon'; }
  return 'local:anon';
}
function vaultAlias(scope, kind) { return 'at:vault:' + scope + ':' + kind; }
async function getSecret(alias) { return globalThis.__V.vault.has(alias) ? globalThis.__V.vault.get(alias) : null; }
async function putSecret(alias, value) { globalThis.__V.vault.set(alias, value); }
async function removeSecret(alias) { globalThis.__V.vault.delete(alias); }
function __v() { return globalThis.__V; }
async function errMsg(e) { return e && e.message ? e.message : String(e); }
function strOf(o, key, fallback) { const v = o[key]; return typeof v === 'string' ? v : fallback; }
function objOf(value) { return value === undefined || value === null || typeof value !== 'object' || Array.isArray(value) ? null : value; }
function arrOf(o, key) { const v = o[key]; return Array.isArray(v) ? v : []; }
function serverKeyOfWire(rec) {
  const e = normalizeEntryUrl(strOf(rec, 'entry_url', ''));
  const w = normalizeEntryUrl(strOf(rec, 'entry_url_wan', ''));
  const mx = []; const ctl = [];
  for (const x of arrOf(rec, 'matrix_homeservers')) { const r = objOf(x); if (r) { const u = strOf(r, 'url', '').trim(); if (u) { mx.push(u); } } }
  for (const x of arrOf(rec, 'controller_urls')) { const r = objOf(x); if (r) { const u = strOf(r, 'url', '').trim(); if (u) { ctl.push(u); } } }
  const sm = e.length > 0 || w.length > 0 ? [e, w] : mx;
  const sc = e.length > 0 || w.length > 0 ? [e, w] : ctl;
  const c1 = canonicalUrlsOf(sm); const c2 = canonicalUrlsOf(sc);
  if (c1.length === 0 && c2.length === 0) { return ''; }
  return 's' + shortHashOf('m:' + c1.join('|') + '\\nc:' + c2.join('|'));
}
// 等价于 vaultScopeOf(connectionFromWire(rec))（wire 形态；不引入 connectionFromWire 全套依赖）
function scopeOfWire(rec) {
  const m = objOf(rec['matrix']);
  const uid = m ? strOf(m, 'user_id', '').trim() : '';
  const sk = serverKeyOfWire(rec);
  if (uid.length > 0 && sk.length > 0) { return sk + ':' + uid; }
  if (sk.length > 0) { return sk + ':anon'; }
  return 'local:anon';
}
`,
    `return { ${VAULT_FNS.join(', ')}, wireAlias: (scope) => 'at:vault:' + scope + ':', connScope: (c) => vaultScopeOf(c) };`
  ].join('\n');
  return makeHolder([], body)();
}

// ── 3) PUT /config + 真实 cfgAddress（configView / mergeEntryAuth / entryAuthGapMessage）──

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
  'deriveEntryAddressesDualWithAuth', 'deriveEntryAddressesDual', 'deriveEntryAddresses',
  'normalizeAddressMode', 'controllerAddrSignature', 'connectionAddrScope', 'connectionScopeKey',
  'emptyMyIdentity', 'shiftWanSolo', 'parseAddressAuth', 'parseAddress', 'addrList', 'parseMyIdentity',
  'identityToWire', 'connectionFromWire', 'addressToWire', 'entryAuthToWire', 'addrListToWireOf',
  'addrListToWire', 'wireOf', 'toWire', 'emptyConnection'];

async function loadPutConfig() {
  const cs = connFamilySrc();
  const modelPart = stripTypes([
    constDecl(cs, 'REDACTED'),
    ...PUT_MODEL_FNS.map((n) => mustFn(cs, n))
  ].join('\n'));
  const code = PUT_STUBS +
    js(src('services/JsonUtil.ets')) + '\n' +
    js(src('services/RoleLevel.ets')) + '\n' +
    js(src('services/ErrorText.ets')) + '\n' +
    js(src('services/local/config/cfgTypes.ets')) + '\n' +
    modelPart + '\n' +
    js(src('services/local/config/cfgAddress.ets')) + '\n' +
    js(src('services/local/config/cfgHandlers.ets'));
  return writeGenModule('a8b-put-config.mjs', code);
}

// ── 4) 设置页纯逻辑（真实 settingsForm + settingsText + AddressDetect）──

async function loadSettings() {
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
    mustFn(cs, 'deriveEntryAddressesDual'), mustFn(cs, 'deriveEntryAddresses'), mustFn(cs, 'normalizeAddressMode'),
    mustFn(cs, 'addressToWire'), mustFn(cs, 'entryAuthToWire'), mustFn(cs, 'addrListToWireOf'), mustFn(cs, 'addrListToWire')
  ].join('\n'));
  const atCfgPart = stripTypes([
    mustFn(atCfg, 'entryIntentKind'), mustFn(atCfg, 'buildAuthObj'), mustFn(atCfg, 'buildEntry'),
    mustFn(atCfg, 'buildAddrEntries')
  ].join('\n'));
  const code = stubs +
    js(src('services/JsonUtil.ets')) + '\n' +
    js(src('services/RoleLevel.ets')) + '\n' +
    js(src('components/settings/AddrValidation.ets')) + '\n' +
    modelPart + '\n' + atCfgPart + '\n' +
    js(src('services/local/config/AddressDetect.ets')) + '\n' +
    js(src('services/settings/settingsForm.ets')) + '\n' +
    js(src('services/settings/settingsText.ets'));
  return writeGenModule('a8b-settings.mjs', code);
}

// ── 5) 拨号 Authorization（真实 AtLocalCore.headersForUrl/matrixHeaders + cfgAuth.authHeadersOf）──

async function loadAuthHeaders() {
  const core = src('services/local/AtLocalCore.ets');
  const auth = src('services/local/config/cfgAuth.ets');
  const coreBody = [
    'const hilog = { info: () => {}, warn: () => {}, error: () => {}, debug: () => {} };',
    constDecl(core, 'CORE_LOG_DOMAIN'),
    constDecl(core, 'CORE_LOG_TAG'),
    mustFn(core, 'base64Encode'),
    mustFn(core, 'utf8ToBytes'),
    mustFn(core, 'familyList'),
    mustFn(core, 'authForUrl'),
    mustFn(core, 'headersForUrl'),
    mustFn(core, 'matrixHeaders'),
    'return { base64Encode, utf8ToBytes, familyList, authForUrl, headersForUrl, matrixHeaders };'
  ].join('\n');
  const coreHolder = makeHolder([], coreBody)();
  const cfgTypesSrc = src('services/local/config/cfgTypes.ets');
  const authBody = [
    'const hilog = { info: () => {}, warn: () => {}, error: () => {}, debug: () => {} };',
    constDecl(cfgTypesSrc, 'AUTH_LOG_DOMAIN'),
    constDecl(cfgTypesSrc, 'AUTH_LOG_TAG'),
    mustFn(auth, 'authHeadersOf'),
    'return { authHeadersOf };'
  ].join('\n');
  const authHolder = makeHolder(['utf8ToBytes', 'base64Encode'], authBody)(
    coreHolder.utf8ToBytes, coreHolder.base64Encode);
  return {
    core: coreHolder,
    auth: authHolder,
    base64: (s) => coreHolder.base64Encode(coreHolder.utf8ToBytes(s))
  };
}

// ── 5b) 固定/自动槽位语义（真实 AtLocalCore pinnedUrl/orderedAddresses）────────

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

// ── 6) AccountStore（真实模块 + 内存 prefs/vault/AtLocalCore stub）──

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
    mustFn(cs, 'deriveEntryAddressesDual'), mustFn(cs, 'normalizeAddressMode'),
    mustFn(cs, 'controllerAddrSignature'), mustFn(cs, 'emptyMyIdentity'),
    mustFn(cs, 'emptyConnection'), mustFn(cs, 'hasMatrixIdentity'), mustFn(cs, 'connLabel')
  ].join('\n'));
  const code = ACCOUNT_STUBS +
    js(src('services/JsonUtil.ets')) + '\n' +
    js(src('services/ErrorText.ets')) + '\n' +
    js(src('services/LogRedact.ets')) + '\n' +
    js(src('services/RoleLevel.ets')) + '\n' +
    js(src('components/settings/AddrValidation.ets')) + '\n' +
    modelPart + '\n' + stripTypes(scopeBlock) + '\n' +
    js(src('services/settings/accountAddr.ets')) + '\n' +
    // 嵌入「壳 + account-store 三子模块」全族（原单体已拆分；行为零变化）
    stripTypes(stripReexports(stripImports(acctFamilySrc())));
  return writeGenModule('a8b-account-store.mjs', code);
}

function resetA8(overrides = {}) {
  globalThis.__A8 = {
    prefs: new Map(), vault: new Map(), logs: [], disk: null, ctx: {}, saves: [],
    syncRestarts: [], invalidations: [], clearedAccounts: [], clearedAtc: [], matrixAuthStatus: '',
    dialMatrix: async () => ({ responseCode: 200, result: '{}' }), nextIdentity: null, ...overrides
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

function accAddrKey(scope, key) {
  return `at:vault:${scope}:account:addr:${key}`;
}

function authBasic(u, p) {
  return { type: 'basic', username: u, secret: p };
}

function authBearer(t) {
  return { type: 'bearer', username: '', secret: t };
}

function authMeta(type, username, hasSecret) {
  return { type: type, username: type === 'basic' ? username : '', hasSecret: !!hasSecret };
}

function noneMeta() {
  return { type: 'none', username: '', hasSecret: false };
}

function identityOf(userId, level, sig) {
  return {
    state: 'ok', name: 'u', permissionLevel: level, hasPermissionLevel: level > 0,
    accessibleTeams: [], accessibleWorkers: [], capabilities: [], userId,
    controllerSignature: sig, error: '', resolvedAtMs: 1
  };
}

function connOf(Model, spec) {
  const c = Model.emptyConnection();
  c.entryUrl = Model.normalizeEntryUrl(spec.entryUrl || '');
  c.entryUrlWan = Model.normalizeEntryUrl(spec.entryUrlWan || '');
  c.addressMode = Model.normalizeAddressMode(spec.addressMode || 'auto');
  if (c.entryUrl.length > 0 || c.entryUrlWan.length > 0) {
    const d = Model.deriveEntryAddressesDualWithAuth(c.entryUrl, c.entryUrlWan,
      spec.entryAuthLan || null, spec.entryAuthWan || null);
    c.entryAuthLan = d.entryAuthLan;
    c.entryAuthWan = d.entryAuthWan;
    c.matrixHomeservers = d.matrixHomeservers;
    c.controllerUrls = d.controllerUrls;
  } else {
    const mxAuth = spec.matrixAuth || [];
    const ctlAuth = spec.controllerAuth || [];
    c.matrixHomeservers = (spec.matrix || []).map((u, i) => ({
      url: u, auth: u.trim().length > 0 && i < mxAuth.length ? mxAuth[i] : null
    }));
    c.controllerUrls = (spec.controller || []).map((u, i) => ({
      url: u, auth: u.trim().length > 0 && i < ctlAuth.length ? ctlAuth[i] : null
    }));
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

function accountDocEntry(fields) {
  const urls = fields.controllerUrls || [];
  const mxUrls = fields.matrixUrls || [];
  const cAuth = fields.controllerAuth || [];
  const mAuth = fields.matrixAuth || [];
  return {
    scopeId: fields.scopeId,
    serverKey: fields.serverKey || String(fields.scopeId || '').split(':')[0],
    label: fields.label || 'user',
    matrixUserId: fields.matrixUserId,
    matrixUser: fields.matrixUser || 'user',
    entryUrl: fields.entryUrl || '',
    entryUrlWan: fields.entryUrlWan || '',
    addressMode: fields.addressMode || 'auto',
    controllerUrls: urls,
    matrixUrls: mxUrls,
    entryAuthLan: fields.entryAuthLan || noneMeta(),
    entryAuthWan: fields.entryAuthWan || noneMeta(),
    controllerAuth: cAuth.length > 0 ? cAuth : urls.map(() => noneMeta()),
    matrixAuth: mAuth.length > 0 ? mAuth : mxUrls.map(() => noneMeta()),
    authVersion: fields.authVersion === undefined ? 1 : fields.authVersion,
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

// 旧档：无 entryAuth*/controllerAuth/matrixAuth/authVersion 字段
function oldAuthDocEntry(fields) {
  const e = accountDocEntry(fields);
  delete e.entryAuthLan;
  delete e.entryAuthWan;
  delete e.controllerAuth;
  delete e.matrixAuth;
  delete e.authVersion;
  return e;
}

const W = (list) => list.map((a) => ({ url: a.url, auth: a.auth === null ? null : { type: a.auth.type, username: a.auth.username, secret: a.auth.secret } }));

// ── 测试主体 ────────────────────────────────────────────────────────────

export async function run(t) {
  // connectionImport/connectionVault/AccountStore 文案已 i18n 化——Node 桩解析 base(zh) 值
  installI18nStub();

  const pure = await loadPure();
  const Model = loadConnModel(pure);
  const V = loadConnVault(pure);
  const P = await loadPutConfig();
  const Settings = await loadSettings();
  const AH = await loadAuthHeaders();
  const Pinned = loadPinned();
  const AS = await loadAccountStore();

  const bLan = authBasic('gate', 'pw-lan');
  const bWan = authBearer('tok-wan');
  // 连接构造器（入口鉴权/分地址按槽 auth 均可指定）
  const mkConn = (spec) => connOf(Model, spec);

  const LAN = 'http://192.168.1.10:18080';
  const WAN = 'https://at.example.com';
  const ADMIN = '@test-admin:matrix.local';
  const OPS = '@test-ops:matrix.local';
  const SCOPE_ADMIN_LAN = 'sea231f872e43:@test-admin:matrix.local';
  const SCOPE_ADMIN_DUAL = 's9cdcc5332a60:@test-admin:matrix.local';
  // 真实 scopeId 计算（V.connScope = 与 AccountScope.vaultScopeOf 同口径：serverKey:mxid）
  const scopeOf = (spec) => V.connScope(mkConn(spec));
  const SCOPE_ADMIN_WANONLY = scopeOf({ entryUrl: '', entryUrlWan: WAN, userId: ADMIN });
  // 旧算法常量对照（验证 scopeOf/V 与旧版一致）
  t.eq('scope: 旧 LAN-only scopeId = 旧算法常量', scopeOf({ entryUrl: LAN, userId: ADMIN }), SCOPE_ADMIN_LAN);
  t.eq('scope: 双槽（LAN+WAN）scopeId = 旧算法（含外网入口）', scopeOf({ entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN }), SCOPE_ADMIN_DUAL);
  t.ok('scope: WAN-only scopeId 与 LAN+WAN 不同（外网-only ↔ 加内网才换 scope）',
    SCOPE_ADMIN_WANONLY !== SCOPE_ADMIN_DUAL && SCOPE_ADMIN_WANONLY !== SCOPE_ADMIN_LAN);
  t.eq('scope: auth/地址模式不改 scopeId（带鉴权/固定模式与无鉴权同地址同 scope）',
    [scopeOf({ entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN, entryAuthLan: bLan, entryAuthWan: bWan, addressMode: 'wan' }),
      scopeOf({ entryUrl: LAN, userId: ADMIN, entryAuthLan: bLan, addressMode: 'lan' })],
    [SCOPE_ADMIN_DUAL, SCOPE_ADMIN_LAN]);

  // ══════════════════════════════════════════════════════════════════════
  // 1. 入口鉴权模型 / wire / 派生 / 脱敏 / 导入校验
  // ══════════════════════════════════════════════════════════════════════
  const dBoth = Model.deriveEntryAddressesDualWithAuth(LAN, WAN, bLan, bWan);
  t.eq('model: 双槽派生带每入口鉴权（controller/matrix 各自带对应 auth）', [
    dBoth.entryUrl, dBoth.entryUrlWan, dBoth.entryAuthLan.type, dBoth.entryAuthLan.username,
    dBoth.entryAuthWan.type, dBoth.matrixHomeservers.map((a) => `${a.url}:${a.auth ? a.auth.type : 'none'}`),
    dBoth.controllerUrls.map((a) => `${a.url}:${a.auth ? a.auth.type : 'none'}`)
  ], [LAN, WAN, 'basic', 'gate', 'bearer',
    [`${LAN}:basic`, `${WAN}:bearer`], [`${LAN}:basic`, `${WAN}:bearer`]]);
  t.ok('model: 派生条目 auth 为拷贝（改派生条目不污染入口 auth 源）',
    (() => {
      const src = authBasic('u', 'p');
      const d = Model.deriveEntryAddressesDualWithAuth(LAN, '', src, null);
      d.matrixHomeservers[0].auth.secret = 'changed';
      return src.secret === 'p' && d.entryAuthLan.secret === 'p';
    })());
  const dNone = Model.deriveEntryAddressesDualWithAuth(LAN, WAN, null, null);
  t.eq('model: 无入口鉴权 → 派生条目 auth=null（旧行为）',
    [dNone.matrixHomeservers.map((a) => a.auth === null), dNone.entryAuthLan === null, dNone.entryAuthWan === null],
    [[true, true], true, true]);
  t.eq('model: 入口 URL 为空时该槽 auth 丢弃（仅 WAN 有 auth）', [
    Model.deriveEntryAddressesDualWithAuth('', WAN, bLan, bWan).entryAuthLan === null,
    Model.deriveEntryAddressesDualWithAuth('', WAN, bLan, bWan).entryAuthWan.type,
    Model.deriveEntryAddressesDualWithAuth('', WAN, bLan, bWan).matrixHomeservers[0].auth.type
  ], [true, 'bearer', 'bearer']);
  t.eq('model: 两槽同址去重保留内网槽 auth',
    Model.deriveEntryAddressesDualWithAuth(LAN, LAN, bLan, bWan).matrixHomeservers.map((a) => a.auth.type),
    ['basic']);
  t.eq('model: 带鉴权派生仍保持 [内网, 外网] 顺序（鉴权不参与排序/取址）',
    dBoth.matrixHomeservers.map((a) => a.url), [LAN, WAN]);

  // wire：双槽 + 双鉴权 → toWire 明文 / toWireForStorage `***`
  const connAuth = mkConn({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
    userId: ADMIN, matrixToken: 'tok-admin' });
  const wirePlain = Model.toWire(connAuth);
  t.eq('wire: toWire 导出明文入口鉴权（basic 用户名+密码 / bearer token；加密信封内才带真值）', [
    wirePlain['entry_auth_lan']['type'], wirePlain['entry_auth_lan']['username'], wirePlain['entry_auth_lan']['password'],
    wirePlain['entry_auth_wan']['type'], wirePlain['entry_auth_wan']['token'], 'username' in wirePlain['entry_auth_wan']
  ], ['basic', 'gate', 'pw-lan', 'bearer', 'tok-wan', false]);
  t.eq('wire: 入口鉴权键序（entry_url → entry_url_wan → entry_auth_lan → entry_auth_wan → config_schema）',
    Object.keys(wirePlain).filter((k) => k.indexOf('entry_') === 0 || k === 'config_schema'),
    ['entry_url', 'entry_url_wan', 'entry_auth_lan', 'entry_auth_wan', 'config_schema']);
  const wireStore = Model.toWireForStorage(connAuth);
  t.eq('wire: 落盘 wire 入口鉴权脱敏 `***`（basic.password / bearer.token）', [
    wireStore['entry_auth_lan']['password'], wireStore['entry_auth_wan']['token'],
    wireStore['entry_auth_lan']['username'], wireStore['entry_auth_wan']['type']
  ], ['***', '***', 'gate', 'bearer']);
  t.ok('wire: 落盘 wire 不泄漏入口鉴权明文（不含 pw-lan/tok-wan）',
    !JSON.stringify(wireStore).includes('pw-lan') && !JSON.stringify(wireStore).includes('tok-wan'));
  const backAuth = Model.connectionFromWire(JSON.parse(JSON.stringify(wirePlain)));
  t.eq('wire: 双槽鉴权 roundtrip（read→write 逐字节稳定；派生列表带 auth）', [
    JSON.stringify(Model.toWire(backAuth)), backAuth.entryAuthLan.secret, backAuth.entryAuthWan.secret,
    backAuth.matrixHomeservers.map((a) => a.auth ? a.auth.type : 'none')
  ], [JSON.stringify(wirePlain), 'pw-lan', 'tok-wan', ['basic', 'bearer']]);
  // 旧配置：无 entry_auth 字段 → 不写、不解析
  const connNoAuth = mkConn({ entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN });
  const wireNoAuth = Model.toWire(connNoAuth);
  t.ok('wire: 无入口鉴权不写 entry_auth_lan/entry_auth_wan（配置字节兼容）',
    !('entry_auth_lan' in wireNoAuth) && !('entry_auth_wan' in wireNoAuth));
  t.eq('wire: 旧单入口（旧配置）回写与旧版字节一致（仅 entry_url + config_schema）',
    Object.keys(wireNoAuth).filter((k) => k.indexOf('entry_') === 0 || k === 'config_schema'),
    ['entry_url', 'entry_url_wan', 'config_schema']);
  const connOldSingle = Model.connectionFromWire({
    matrix_homeservers: [LAN], controller_urls: [LAN], controller_token: '', admin_username: '',
    admin_password: '', gateway_admin_urls: [], console_session: '', sglang: { enabled: false, urls: [] },
    address_mode: 'auto', matrix: { user_id: '', access_token: '', device_id: '' }, configSavedAtMs: 0,
    entry_url: LAN, config_schema: 'single'
  });
  t.ok('wire: 旧单入口读盘 → entryAuth* null（服务自身认证）且回写无 auth 键',
    connOldSingle.entryAuthLan === null && connOldSingle.entryAuthWan === null &&
    !('entry_auth_lan' in Model.toWire(connOldSingle)));
  // 解析容错：none / 非法 type / 残缺 basic / `***` → null；空 URL 槽 auth 丢弃
  for (const rawAuth of [{ type: 'none' }, { type: 'bogus' }, { type: 'basic', username: 'u', password: '' },
    { type: 'basic', username: 'u', password: '***' }, { type: 'bearer', token: '***' }, null, 'str']) {
    const w = { entry_url: LAN, entry_auth_lan: rawAuth };
    const c = Model.connectionFromWire(w);
    t.eq(`wire: 无效/残缺入口鉴权按服务自身认证（${JSON.stringify(rawAuth)}）`, c.entryAuthLan === null, true);
  }
  const connStray = Model.connectionFromWire({
    entry_url: LAN, entry_url_wan: '', entry_auth_wan: { type: 'bearer', token: 't' }
  });
  t.eq('wire: 入口 URL 为空时残留 entry_auth_* 被丢弃（不落回写、不派发）', [
    connStray.entryAuthWan === null, 'entry_auth_wan' in Model.toWire(connStray)
  ], [true, false]);
  t.ok('wire: entry_auth_lan/wan 由模型承接（不进 extraKeys）',
    !('entry_auth_lan' in connAuth.extraKeys) && !('entry_auth_wan' in connAuth.extraKeys));
  // 导入预校验（ConnectionStore.validateConfigImportText + cfgImportExport.validateImportShape）
  t.eq('import: validateConfigImportText 接受入口鉴权 wire', Model.validateConfigImportText(JSON.stringify(wirePlain)), []);
  t.eq('import: 旧无鉴权 wire 仍通过（0 回归）', Model.validateConfigImportText(JSON.stringify(wireNoAuth)), []);
  const badTypeAuth = JSON.parse(JSON.stringify(wirePlain));
  badTypeAuth.entry_auth_lan = 'x';
  t.ok('import: entry_auth_lan 非对象被拒', Model.validateConfigImportText(JSON.stringify(badTypeAuth)).some((e) => e.includes('entry_auth_lan')));
  const badRedact = JSON.parse(JSON.stringify(wirePlain));
  badRedact.entry_auth_lan = { type: 'basic', username: 'u', password: '***' };
  t.ok('import: 入口鉴权含 `***` 占位被拒（导入需真值）',
    Model.validateConfigImportText(JSON.stringify(badRedact)).some((e) => e.includes('entry_auth_lan.password')));
  const badRedactWan = JSON.parse(JSON.stringify(wirePlain));
  badRedactWan.entry_auth_wan = { type: 'bearer', token: '***' };
  t.ok('import: 入口鉴权 bearer `***` 占位被拒',
    Model.validateConfigImportText(JSON.stringify(badRedactWan)).some((e) => e.includes('entry_auth_wan.token')));
  // cfgImportExport.validateImportShape 同口径
  {
    const srcText = src('services/local/config/cfgImportExport.ets');
    const holder = makeHolder(['isObj', 'wireStr'], [
      mustFn(srcText, 'findRedactedEntryErrors'), mustFn(srcText, 'findRedactedPlaceholders'),
      mustFn(srcText, 'typeLabel'), mustFn(srcText, 'validateImportShape'),
      'return { validateImportShape };'
    ].join('\n'))(pure.cfgTypes.isObj, pure.cfgTypes.wireStr);
    t.eq('import: validateImportShape 接受入口鉴权线形', holder.validateImportShape(JSON.parse(JSON.stringify(wirePlain))), []);
    t.ok('import: validateImportShape 拒绝入口鉴权 `***`',
      holder.validateImportShape(JSON.parse(JSON.stringify(badRedact))).some((e) => e.includes('entry_auth_lan.password')));
    t.ok('import: validateImportShape 拒绝 entry_auth_wan 非对象',
      holder.validateImportShape({ entry_url: LAN, entry_auth_wan: 1 }).some((e) => e.includes('entry_auth_wan')));
    t.eq('import: validateImportShape 旧无鉴权 wire 仍通过', holder.validateImportShape(JSON.parse(JSON.stringify(wireNoAuth))), []);
  }
  // configView 脱敏（真实 cfgAddress.configView）
  {
    const view = P.configView(connAuth, 'ok');
    t.eq('view: entry_auth_lan 脱敏（type/username/***）', [
      view['entry_auth_lan']['type'], view['entry_auth_lan']['username'], view['entry_auth_lan']['password']
    ], ['basic', 'gate', '***']);
    t.eq('view: entry_auth_wan 脱敏（bearer token `***`；username 恒空，与列表 authView 同形）', [
      view['entry_auth_wan']['type'], view['entry_auth_wan']['token'], view['entry_auth_wan']['username']
    ], ['bearer', '***', '']);
    t.ok('view: configView 不含入口鉴权明文', !JSON.stringify(view).includes('pw-lan') && !JSON.stringify(view).includes('tok-wan'));
    const viewNoAuth = P.configView(connNoAuth, 'ok');
    t.eq('view: 无入口鉴权 → entry_auth_lan/wan 为 null（旧配置字段补齐 null，不误报）',
      [viewNoAuth['entry_auth_lan'], viewNoAuth['entry_auth_wan']], [null, null]);
    const viewOld = P.configView(connOldSingle, 'ok');
    t.eq('view: 旧单入口 config_schema=single / entry_auth* null', [
      viewOld['config_schema'], viewOld['entry_auth_lan'], viewOld['entry_url_wan']
    ], ['single', null, '']);
  }

  // ══════════════════════════════════════════════════════════════════════
  // 2. 连接层 vault：addr:entry:lan/wan 别名（明文迁移→*** / 回填 / 写删 / 缺值诚实）
  // ══════════════════════════════════════════════════════════════════════
  {
    globalThis.__V = { vault: new Map() };
    const scope = scopeOf({ entryUrl: LAN, entryUrlWan: WAN, userId: '@u:ex' });
    const plainWire = JSON.stringify({
      entry_url: LAN, entry_url_wan: WAN,
      entry_auth_lan: { type: 'basic', username: 'gate', password: 'pw-lan' },
      entry_auth_wan: { type: 'bearer', token: 'tok-wan' },
      matrix_homeservers: [LAN, WAN], controller_urls: [LAN, WAN],
      controller_token: '', admin_username: '', admin_password: '',
      gateway_admin_urls: [], console_session: '', sglang: { enabled: false, urls: [] },
      address_mode: 'auto', matrix: { user_id: '@u:ex', access_token: 'tok-mx', device_id: 'd' },
      configSavedAtMs: 0, entry_url: LAN
    });
    const mig = await V.migratePlaintextWire(plainWire, false);
    t.eq('vault: 明文入口鉴权迁移 → 落盘 wire `***` + vault 别名 addr:entry:lan/wan', [
      mig.changed, mig.failed,
      JSON.parse(mig.raw)['entry_auth_lan']['password'], JSON.parse(mig.raw)['entry_auth_wan']['token'],
      globalThis.__V.vault.get(`at:vault:${scope}:addr:entry:lan`),
      globalThis.__V.vault.get(`at:vault:${scope}:addr:entry:wan`),
      globalThis.__V.vault.get(`at:vault:${scope}:matrixToken`)
    ], [true, false, '***', '***', 'pw-lan', 'tok-wan', 'tok-mx']);
    t.ok('vault: 迁移后 raw 不含入口鉴权明文', !mig.raw.includes('pw-lan') && !mig.raw.includes('tok-wan'));
    const mig2 = await V.migratePlaintextWire(mig.raw, false);
    t.eq('vault: 已脱敏 wire 二次迁移幂等（changed=false）', [mig2.changed, mig2.failed], [false, false]);
    const rec = JSON.parse(mig.raw);
    const hid = await V.hydrateWireSecrets(rec, scope);
    t.eq('vault: hydrate 回填入口鉴权真值（basic.password / bearer.token）', [
      hid, rec['entry_auth_lan']['password'], rec['entry_auth_wan']['token']
    ], ['', 'pw-lan', 'tok-wan']);
    // 缺值 → 诚实报读失败（点名 entry_auth_lan.password / entry_auth_wan.token）
    const missLan = JSON.parse(mig.raw);
    globalThis.__V.vault.delete(`at:vault:${scope}:addr:entry:lan`);
    t.eq('vault: 入口鉴权密文缺失 → hydrate 报读失败（点名 entry_auth_lan.password）',
      await V.hydrateWireSecrets(missLan, scope), 'entry_auth_lan.password');
    // 恢复内网密文，仅删外网 → 报错点名外网槽
    globalThis.__V.vault.set(`at:vault:${scope}:addr:entry:lan`, 'pw-lan');
    const missWan = JSON.parse(mig.raw);
    globalThis.__V.vault.delete(`at:vault:${scope}:addr:entry:wan`);
    t.eq('vault: 入口鉴权密文缺失 → hydrate 报错（点名 entry_auth_wan.token）',
      await V.hydrateWireSecrets(missWan, scope), 'entry_auth_wan.token');
  }
  {
    // writeConnectionSecrets / removeConnectionSecrets（连接保存/清理）
    globalThis.__V = { vault: new Map() };
    const scope = scopeOf({ entryUrl: LAN, entryUrlWan: WAN, userId: '@u:ex' });
    const conn = mkConn({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
      userId: '@u:ex', matrixToken: 'tok-mx' });
    conn.matrix.accessToken = 'tok-mx';
    const conf = { entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: { type: 'basic', username: 'gate', secret: 'pw-lan' },
      entryAuthWan: { type: 'bearer', username: '', secret: 'tok-wan' } };
    // writeConnectionSecrets 需要完整 conn：用真实 connectionFromWire 构造（带 auth）
    const c = Model.connectionFromWire(Model.toWire(conn));
    await V.writeConnectionSecrets(c, scope, null);
    t.eq('vault: writeConnectionSecrets 写入口鉴权别名', [
      globalThis.__V.vault.get(`at:vault:${scope}:addr:entry:lan`),
      globalThis.__V.vault.get(`at:vault:${scope}:addr:entry:wan`)
    ], ['pw-lan', 'tok-wan']);
    // 清空入口鉴权（改为服务自身认证）→ 删旧别名
    const c2 = Model.connectionFromWire(Model.toWire(conn));
    c2.entryAuthLan = null;
    c2.entryAuthWan = null;
    await V.writeConnectionSecrets(c2, scope, c);
    t.eq('vault: 清空入口鉴权 → 删除旧别名（不留明文残值）',
      [globalThis.__V.vault.has(`at:vault:${scope}:addr:entry:lan`),
        globalThis.__V.vault.has(`at:vault:${scope}:addr:entry:wan`)], [false, false]);
    // removeConnectionSecrets → 兜底清入口别名（登出/换 scope）
    await V.writeConnectionSecrets(c, scope, null);
    await V.removeConnectionSecrets(c, scope);
    t.eq('vault: removeConnectionSecrets 清入口鉴权别名',
      [globalThis.__V.vault.has(`at:vault:${scope}:addr:entry:lan`),
        globalThis.__V.vault.has(`at:vault:${scope}:addr:entry:wan`)], [false, false]);
  }

  // ══════════════════════════════════════════════════════════════════════
  // 3. PUT /config：每入口鉴权合并 / `***` / 留空 / 清空 / 缺口 / 切分地址 / scope 不变
  // ══════════════════════════════════════════════════════════════════════
  {
    const seedPut = (spec) => {
      const c = mkConn(spec);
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

    // 3.1 设置入口鉴权（basic LAN + bearer WAN）：派生列表带 auth；scope/会话/身份不变
    {
      putReset(seedPut({ entryUrl: LAN, userId: ADMIN, matrixToken: 'tok-admin', controllerToken: 'ctl-admin', level: 1 }));
      const r = await putCfg({
        entry_url: LAN, entry_url_wan: WAN,
        entry_auth_lan: { type: 'basic', username: 'gate', password: 'pw-lan' },
        entry_auth_wan: { type: 'bearer', token: 'tok-wan' }
      });
      const s = saved();
      t.eq('put: 设置入口鉴权 → 200 + conn entryAuth* + 派生列表带 auth',
        [r.code, s.entryAuthLan.type, s.entryAuthLan.username, s.entryAuthLan.secret,
          s.entryAuthWan.type, s.entryAuthWan.secret,
          s.matrixHomeservers.map((a) => `${a.url}:${a.auth ? a.auth.type : 'none'}`),
          s.controllerUrls.map((a) => `${a.url}:${a.auth ? a.auth.type : 'none'}`)],
        [200, 'basic', 'gate', 'pw-lan', 'bearer', 'tok-wan',
          [`${LAN}:basic`, `${WAN}:bearer`], [`${LAN}:basic`, `${WAN}:bearer`]]);
      t.ok('put: 回写 wire 含 entry_auth_lan/entry_auth_wan（明文真值；落盘由 saveConnection 脱敏）',
        Model.toWire(s)['entry_auth_lan']['password'] === 'pw-lan' && Model.toWire(s)['entry_auth_wan']['token'] === 'tok-wan');
      t.ok('put: 回传 configView 入口鉴权脱敏 `***`（不把真值回显给 UI）',
        r.json['entry_auth_lan']['password'] === '***' && r.json['entry_auth_wan']['token'] === '***' &&
        !JSON.stringify(r.json).includes('pw-lan') && !JSON.stringify(r.json).includes('tok-wan'));
      t.eq('put: 只改鉴权（地址集不变）→ scope 不变（会话/凭据/identity 保留；不触发换 scope 清理）',
        [Model.connectionScopeKey(s), Model.connectionScopeKey(seedPut({ entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN })),
          s.matrix.accessToken, s.controllerToken, s.identity.controllerSignature, s.identity.permissionLevel],
        [Model.connectionScopeKey(mkConn({ entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN })),
          Model.connectionScopeKey(mkConn({ entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN })),
          'tok-admin', 'ctl-admin', `${LAN}|${WAN}`, 1]);
      t.eq('put: 鉴权不进 connectionAddrScope / serverKey（与无鉴权同连接一致）',
        [Model.connectionAddrScope(s), Model.connectionAddrScope(mkConn({ entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN }))],
        [Model.connectionAddrScope(mkConn({ entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN })),
          Model.connectionAddrScope(mkConn({ entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN }))]);
    }
    // 3.2 `***` / 留空保持已存入口鉴权（同槽同类型继承）
    {
      putReset(seedPut({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
        userId: ADMIN, matrixToken: 'tok-admin', level: 1 }));
      const r1 = await putCfg({
        entry_url: LAN, entry_url_wan: WAN,
        entry_auth_lan: { type: 'basic', username: 'gate', password: '***' },
        entry_auth_wan: { type: 'bearer', token: '***' }
      });
      t.eq('put: 入口鉴权 `***` 脱敏回传 → 保持已存真值（不覆盖成 `***`）',
        [r1.code, saved().entryAuthLan.secret, saved().entryAuthWan.secret], [200, 'pw-lan', 'tok-wan']);
      const r2 = await putCfg({
        entry_url: LAN, entry_url_wan: WAN,
        entry_auth_lan: { type: 'basic', username: 'gate', password: '' },
        entry_auth_wan: { type: 'bearer', token: '' }
      });
      t.eq('put: 入口鉴权留空 → 保持已存真值', [r2.code, saved().entryAuthLan.secret, saved().entryAuthWan.secret],
        [200, 'pw-lan', 'tok-wan']);
      const r3 = await putCfg({ entry_url: LAN, entry_url_wan: WAN, entry_auth_lan: { type: 'basic', username: 'gate', password: 'new-pw' } });
      t.eq('put: 入口鉴权改密码 → 覆盖；未带的外网鉴权保持不变',
        [r3.code, saved().entryAuthLan.secret, saved().entryAuthWan.secret], [200, 'new-pw', 'tok-wan']);
    }
    // 3.3 清空入口鉴权（none / null / 未选）→ 服务自身认证；不影响 URL/模式/scope
    {
      putReset(seedPut({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
        addressMode: 'wan', userId: ADMIN, matrixToken: 'tok-admin', level: 1 }));
      const r1 = await putCfg({ entry_url: LAN, entry_url_wan: WAN, entry_auth_lan: { type: 'none' } });
      t.eq('put: entry_auth_lan={type:none} → 清内网鉴权、保留外网鉴权/URL/模式/schema',
        [r1.code, saved().entryAuthLan, saved().entryAuthWan.type, saved().entryUrlWan, saved().addressMode,
          r1.json['config_schema']], [200, null, 'bearer', WAN, 'wan', 'single']);
      const r2 = await putCfg({ entry_url: LAN, entry_url_wan: WAN, entry_auth_wan: null });
      t.eq('put: entry_auth_wan=null → 清外网鉴权；wire 不再写 entry_auth 键',
        [r2.code, saved().entryAuthWan, 'entry_auth_lan' in Model.toWire(saved()), 'entry_auth_wan' in Model.toWire(saved())],
        [200, null, false, false]);
      t.eq('put: 清鉴权后派生列表 auth=null（拨号回服务自身认证）',
        saved().matrixHomeservers.map((a) => a.auth === null), [true, true]);
    }
    // 3.4 缺口 / 凭据无地址拦截（400；点名内网/外网入口）
    {
      putReset(seedPut({ entryUrl: LAN, userId: ADMIN, matrixToken: 'tok-admin', level: 1 }));
      const g1 = await putCfg({ entry_url: LAN, entry_auth_lan: { type: 'basic', username: 'gate', password: '' } });
      t.ok('put: Basic 缺密码且无已存 → 400 点名内网入口/Basic',
        g1.code === 400 && String(g1.json['detail']).includes('统一入口·内网入口') &&
        String(g1.json['detail']).includes('Basic') && saved().entryAuthLan === null && globalThis.__PUT.saves.length === 0);
      const g2 = await putCfg({ entry_url: LAN, entry_auth_lan: { type: 'basic', username: '', password: 'pw' } });
      t.ok('put: Basic 缺用户名 → 400', g2.code === 400 && String(g2.json['detail']).includes('用户名'));
      const g3 = await putCfg({ entry_url: LAN, entry_auth_lan: { type: 'bearer', token: '' } });
      t.ok('put: Bearer 缺 token → 400 点名内网入口/API Key',
        g3.code === 400 && String(g3.json['detail']).includes('API Key') && String(g3.json['detail']).includes('内网入口'));
      // 外网缺凭据（内网合法）
      const g4 = await putCfg({ entry_url: LAN, entry_url_wan: WAN, entry_auth_wan: { type: 'bearer', token: '' } });
      t.ok('put: 外网入口 Bearer 缺 token → 400 点名外网入口',
        g4.code === 400 && String(g4.json['detail']).includes('统一入口·外网入口'));
      // Basic 改名 + 留空/`***` → 不能沿用原用户名密码（必须重填）；同用户名占位可继承
      putReset(seedPut({ entryUrl: LAN, entryAuthLan: bLan, userId: ADMIN, matrixToken: 'tok-admin', level: 1 }));
      const g5a = await putCfg({ entry_url: LAN, entry_auth_lan: { type: 'basic', username: 'other', password: '***' } });
      t.ok('put: Basic 改用户名 + password `***` → 400 不许沿用原用户名密码',
        g5a.code === 400 && String(g5a.json['detail']).includes('用户名已修改') &&
        saved().entryAuthLan !== null && saved().entryAuthLan.username === 'gate');
      const g5b = await putCfg({ entry_url: LAN, entry_auth_lan: { type: 'basic', username: 'other', password: '' } });
      t.ok('put: Basic 改用户名 + password 留空 → 400', g5b.code === 400 && String(g5b.json['detail']).includes('用户名已修改'));
      const g5c = await putCfg({ entry_url: LAN, entry_auth_lan: { type: 'basic', username: '', password: '***' } });
      t.eq('put: Basic 未传用户名 + password `***` → 沿用原用户名+密码', [
        g5c.code, saved().entryAuthLan ? saved().entryAuthLan.username : 'none',
        saved().entryAuthLan ? saved().entryAuthLan.secret : ''
      ], [200, 'gate', 'pw-lan']);
      // 类型切换：旧 basic 不能给新 bearer 继承 `***`
      putReset(seedPut({ entryUrl: LAN, entryAuthLan: bLan, userId: ADMIN, matrixToken: 'tok-admin', level: 1 }));
      const g5 = await putCfg({ entry_url: LAN, entry_auth_lan: { type: 'bearer', token: '***' } });
      t.ok('put: 类型切换 basic→bearer 且 token `***` → 无同类型旧凭据可继承 → 400（不串用旧密码）',
        g5.code === 400 && String(g5.json['detail']).includes('API Key'));
      // 凭据无地址：WAN-only 基础 + 只改内网鉴权（内网 URL 空）→ 400
      putReset(seedPut({ entryUrl: '', entryUrlWan: WAN, userId: ADMIN, matrixToken: 'tok-admin', level: 1 }));
      const g6 = await putCfg({ entry_auth_lan: { type: 'basic', username: 'gate', password: 'pw' } });
      t.ok('put: 内网 URL 为空却提交内网鉴权 → 400「填了地址鉴权凭据但没有入口地址」',
        g6.code === 400 && String(g6.json['detail']).includes('没有入口地址') && saved().entryAuthLan === null);
      // 显式清空 URL 且无鉴权 patch → 该槽 auth 自动清（不报缺口）
      putReset(seedPut({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
        userId: ADMIN, matrixToken: 'tok-admin', level: 1 }));
      const c1 = await putCfg({ entry_url: LAN, entry_url_wan: '' });
      t.eq('put: 清空外网 URL（无 auth patch）→ 外网鉴权自动清、内网鉴权保留（不报缺口）',
        [c1.code, saved().entryAuthLan.type, saved().entryAuthWan, saved().entryUrlWan], [200, 'basic', null, '']);
    }
    // 3.5 类型切换（带新凭据）：basic→bearer 生效
    {
      putReset(seedPut({ entryUrl: LAN, entryAuthLan: bLan, userId: ADMIN, matrixToken: 'tok-admin', level: 1 }));
      const r = await putCfg({ entry_url: LAN, entry_auth_lan: { type: 'bearer', token: 'new-tok' } });
      t.eq('put: 入口鉴权 basic→bearer（带新 token）→ 切换成功；旧 basic 不残留',
        [r.code, saved().entryAuthLan.type, saved().entryAuthLan.secret, saved().matrixHomeservers[0].auth.type],
        [200, 'bearer', 'new-tok', 'bearer']);
    }
    // 3.6 统一入口 → 分地址：入口鉴权清空（wire 无 entry_auth 键）
    {
      putReset(seedPut({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
        userId: ADMIN, matrixToken: 'tok-admin', level: 1 }));
      const r = await putCfg({
        entry_url: '', entry_url_wan: '',
        matrix_homeservers: ['http://mx:8008'], controller_urls: ['http://ctl:18080'], address_mode: 'auto'
      });
      const w = Model.toWire(saved());
      t.eq('put: 切回分地址 → 入口鉴权清空、wire 无 entry_auth 键、列表合并',
        [r.code, saved().entryAuthLan, saved().entryAuthWan, 'entry_auth_lan' in w, 'entry_auth_wan' in w,
          saved().matrixHomeservers.map((a) => a.url), r.json['config_schema']],
        [200, null, null, false, false, ['http://mx:8008'], 'legacy']);
    }
    // 3.7 快捷写 address_mode：入口鉴权原样保留（mode 不改 scope/auth）
    {
      putReset(seedPut({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
        addressMode: 'auto', userId: ADMIN, matrixToken: 'tok-admin', level: 1 }));
      const r = await putCfg({ address_mode: 'lan' });
      t.eq('put: 快捷写 address_mode → 入口鉴权/URL 原样保留（模式不改 scope/auth）',
        [r.code, saved().addressMode, saved().entryAuthLan.secret, saved().entryAuthWan.secret,
          globalThis.__PUT.restarts.length], [200, 'lan', 'pw-lan', 'tok-wan', 0]);
    }
    // 3.8 真实 scope/身份判定：auth 变不变 scope；地址集变才换 scope
    {
      const base = seedPut({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
        userId: ADMIN, matrixToken: 'tok-admin', level: 1 });
      putReset(base);
      const r1 = await putCfg({ entry_url: LAN, entry_url_wan: WAN, entry_auth_lan: { type: 'basic', username: 'gate', password: 'pw2' } });
      t.eq('scope: 只改 auth 密码 → connectionScopeKey 不变、不触发重开',
        [r1.code, Model.connectionScopeKey(base), Model.connectionScopeKey(saved()), globalThis.__PUT.restarts.length],
        [200, Model.connectionScopeKey(base), Model.connectionScopeKey(base), 0]);
      const r2 = await putCfg({ entry_url: LAN, entry_url_wan: WAN, address_mode: 'wan' });
      t.eq('scope: 只改地址模式 → connectionScopeKey 不变、不触发重开',
        [r2.code, Model.connectionScopeKey(saved()), globalThis.__PUT.restarts.length],
        [200, Model.connectionScopeKey(base), 0]);
      const r3 = await putCfg({ entry_url: LAN, entry_url_wan: '' });
      t.ok('scope: 地址集变（删外网入口）→ connectionScopeKey 变化（换 scope）',
        r3.code === 200 && Model.connectionScopeKey(saved()) !== Model.connectionScopeKey(base));
    }
  }

  // ══════════════════════════════════════════════════════════════════════
  // 4. 设置页纯逻辑（真实 settingsForm + settingsText）
  // ══════════════════════════════════════════════════════════════════════
  {
    const D = () => new Settings.AddrAuthDraft();
    const FS = () => new Settings.FormSlot();
    const mkSlot = (url, auth) => {
      const s = new Settings.FormSlot();
      s.url = url;
      s.type = auth && auth.type ? auth.type : 'none';
      s.user = auth && auth.username ? auth.username : '';
      s.secret = auth && auth.secret ? auth.secret : '';
      s.stored = auth ? !!auth.stored : false;
      s.storedUser = auth && auth.storedUser ? auth.storedUser : '';
      return s;
    };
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
    const authDraft = (type, username, stored) => {
      const d = D();
      d.type = type;
      d.username = username || '';
      d.stored = !!stored;
      return d;
    };

    // 4.1 回填：入口鉴权草稿 → FormSlot（secret 恒空、stored 标记）
    const fill = Settings.formFillOfConfig(cfgOf({
      entryUrl: LAN, entryUrlWan: WAN,
      entryAuthLan: authDraft('basic', 'gate', true), entryAuthWan: authDraft('bearer', '', true)
    }));
    t.eq('settings: 回填入口鉴权（basic 用户名/stored/storedUser；secret 恒空；bearer stored）', [
      fill.entryAuthLan.type, fill.entryAuthLan.user, fill.entryAuthLan.stored, fill.entryAuthLan.storedUser,
      fill.entryAuthLan.secret, fill.entryAuthWan.type, fill.entryAuthWan.stored, fill.entryAuthWan.user
    ], ['basic', 'gate', true, 'gate', '', 'bearer', true, '']);
    const fillNoAuth = Settings.formFillOfConfig(cfgOf({ entryUrl: LAN }));
    t.eq('settings: 旧无入口鉴权配置回填 → 两槽 none（不显示鉴权）', [
      fillNoAuth.entryAuthLan.type, fillNoAuth.entryAuthWan.type, fillNoAuth.entryAuthLan.stored
    ], ['none', 'none', false]);
    // stored 标记同步：只改 stored，不碰 type/user/secret
    const syncIn = [mkSlot('', { type: 'basic', username: 'typed-user', secret: 'typed-pw', stored: true, storedUser: 'old-user' }), FS()];
    const synced = Settings.syncEntryAuthStoredFlags(syncIn[0], syncIn[1], cfgOf({
      entryUrl: LAN, entryAuthLan: authDraft('basic', 'gate', false)
    }));
    t.eq('settings: 入口鉴权 stored 同步只动 stored/storedUser（保留用户输入 type/user/secret）', [
      synced[0].type, synced[0].user, synced[0].secret, synced[0].stored, synced[0].storedUser
    ], ['basic', 'typed-user', 'typed-pw', false, '']);

    // 4.2 入口鉴权校验（entryAuthProblemCodeOf + entryAuthIssueTexts）
    const basicIn = (u, p, stored, storedUser) => ({ type: 'basic', username: u, secret: p, stored: stored ? true : false, storedUser: storedUser || '' });
    const bareStored = mkSlot('', { type: 'basic', username: 'gate', stored: true, storedUser: 'gate' });
    t.eq('settings: 入口鉴权 Basic 缺密码 → basic-pass',
      Settings.entryAuthProblemCodeOf(LAN, mkSlot('', basicIn('gate', '', false))), 'basic-pass');
    t.eq('settings: 入口鉴权 Basic 缺用户名 → basic-user',
      Settings.entryAuthProblemCodeOf(LAN, mkSlot('', basicIn('', 'pw', false))), 'basic-user');
    t.eq('settings: 入口鉴权 Basic 已存+同用户名+留空 → 通过',
      Settings.entryAuthProblemCodeOf(LAN, mkSlot('', basicIn('gate', '', true, 'gate'))), '');
    t.eq('settings: 入口鉴权 Basic 改用户名+留空（stored）→ basic-user-changed',
      Settings.entryAuthProblemCodeOf(LAN, mkSlot('', basicIn('other', '', true, 'gate'))), 'basic-user-changed');
    t.eq('settings: 入口鉴权 Bearer 缺 token → bearer-token',
      Settings.entryAuthProblemCodeOf(WAN, mkSlot('', { type: 'bearer', stored: false })), 'bearer-token');
    t.eq('settings: 入口鉴权 Bearer 已存+留空 → 通过',
      Settings.entryAuthProblemCodeOf(WAN, mkSlot('', { type: 'bearer', stored: true })), '');
    t.eq('settings: 入口 URL 为空但填了凭据（stored 用户名非空）→ creds-no-url', [
      Settings.entryAuthProblemCodeOf('', bareStored), Settings.entryAuthProblemCodeOf('', mkSlot('', { type: 'basic' }))
    ], ['creds-no-url', '']);
    t.eq('settings: 入口 URL 格式错误 → 鉴权不重复报错（由 entryIssueTexts 报 URL）',
      Settings.entryAuthProblemCodeOf('bad host', mkSlot('', basicIn('gate', '', false))), '');
    t.eq('settings: entryAuthIssueTexts 文案点名内网/外网入口', [
      Settings.entryAuthIssueTexts('unified', LAN, WAN, mkSlot('', basicIn('gate', '', false)), mkSlot('', { type: 'bearer' })),
      Settings.entryAuthIssueTexts('split', LAN, WAN, mkSlot('', basicIn('gate', '', false)), mkSlot('', { type: 'bearer' }))
    ], [
      ['app.string.at_settings_entry_lan：app.string.at_settings_v_err_basic_pass',
        'app.string.at_settings_entry_wan：app.string.at_settings_v_err_bearer_token'],
      []
    ]);
    t.eq('settings: entryAuthSlotIssueText（行内，不带位置前缀）', [
      Settings.entryAuthSlotIssueText(false, LAN, mkSlot('', basicIn('gate', '', false))),
      Settings.entryAuthSlotIssueText(true, WAN, mkSlot('', { type: 'bearer', stored: true }))
    ], ['app.string.at_settings_v_err_basic_pass', '']);

    // 4.3 validateForSaveText：入口 URL 合法但鉴权错 → 鉴权问题；URL 错时不重复报鉴权
    const emptySlots = Settings.initialFormSlots();
    t.eq('settings: 保存校验（入口 URL 合法 + 外网 Basic 缺密码）→ 鉴权问题（内网已存合法不报）',
      Settings.validateForSaveText(emptySlots, 'unified', LAN, WAN, bareStored, mkSlot('', basicIn('gate', '', false))),
      ['app.string.at_settings_entry_wan：app.string.at_settings_v_err_basic_pass']);
    t.eq('settings: 保存校验（入口鉴权合法/stored）→ 通过',
      Settings.validateForSaveText(emptySlots, 'unified', LAN, WAN, mkSlot('', basicIn('gate', '', true, 'gate')),
        mkSlot('', { type: 'bearer', stored: true })), []);
    t.eq('settings: 保存校验（入口 URL 非法 + 鉴权也错）→ 只报 URL（不重复报鉴权）',
      Settings.validateForSaveText(emptySlots, 'unified', 'ftp://x', WAN, mkSlot('', basicIn('gate', '', false)), FS()),
      ['app.string.at_settings_entry_lan：app.string.at_settings_v_err_scheme']);
    t.eq('settings: 保存校验（入口 URL 都空 + 鉴权有凭据）→ 必填错误 + 凭据无地址（先必填）',
      Settings.validateForSaveText(emptySlots, 'unified', '', '', bareStored, FS()),
      ['app.string.at_settings_entry_required', 'app.string.at_settings_entry_lan：app.string.at_settings_v_err_creds_no_url']);
    t.eq('settings: 保存校验（分地址形态不校验入口鉴权）',
      Settings.validateForSaveText(emptySlots, 'split', LAN, WAN, mkSlot('', basicIn('gate', '', false)), FS()),
      ['app.string.at_settings_v_err_matrix_required']);

    // 4.4 保存体：旧形态无 auth 键逐字节不变；带鉴权写 entry_auth_*；stored/留空 `***`；清空显式 none
    const bodyOld = Settings.configBodyOf({
      entryMode: 'unified', entryUrl: `${LAN}/api/v1`, entryUrlWan: '', cfgEntryUrl: LAN, cfgEntryUrlWan: '',
      formSlots: emptySlots, sglangEnabled: false, addressMode: 'auto', ctrlToken: ''
    });
    t.eq('settings: 旧单入口（无入口鉴权）保存体逐字节 = 旧版（无 entry_auth 键）', JSON.stringify(bodyOld),
      '{"entry_url":"http://192.168.1.10:18080","sglang":{"enabled":false,"urls":["",""]},"gateway_admin_urls":["",""],"address_mode":"auto"}');
    const bodyAuth = Settings.configBodyOf({
      entryMode: 'unified', entryUrl: LAN, entryUrlWan: WAN, cfgEntryUrl: LAN, cfgEntryUrlWan: '',
      entryAuthLan: mkSlot('', basicIn('gate', 'pw-lan', false)),
      entryAuthWan: mkSlot('', { type: 'bearer', secret: 'tok-wan' }),
      formSlots: emptySlots, sglangEnabled: false, addressMode: 'wan', ctrlToken: ''
    });
    t.eq('settings: 入口鉴权保存体（basic 明文密码 + bearer 明文 token；键序 entry_url→wan→auth×2→sglang…）', [
      Object.keys(bodyAuth).slice(0, 6),
      bodyAuth['entry_auth_lan'], bodyAuth['entry_auth_wan'], bodyAuth['address_mode']
    ], [
      ['entry_url', 'entry_url_wan', 'entry_auth_lan', 'entry_auth_wan', 'sglang', 'gateway_admin_urls'],
      { type: 'basic', username: 'gate', password: 'pw-lan' },
      { type: 'bearer', token: 'tok-wan' }, 'wan'
    ]);
    const bodyStored = Settings.configBodyOf({
      entryMode: 'unified', entryUrl: LAN, entryUrlWan: '', cfgEntryUrl: LAN, cfgEntryUrlWan: '',
      entryAuthLan: mkSlot('', basicIn('gate', '', true, 'gate')), formSlots: emptySlots,
      sglangEnabled: false, addressMode: 'auto', ctrlToken: ''
    });
    t.eq('settings: 已存入口鉴权留空 → 保存体带 `***` 占位（后端继承旧密文）',
      bodyStored['entry_auth_lan'], { type: 'basic', username: 'gate', password: '***' });
    const bodyClear = Settings.configBodyOf({
      entryMode: 'unified', entryUrl: LAN, entryUrlWan: '', cfgEntryUrl: LAN, cfgEntryUrlWan: '',
      cfgEntryAuthLan: 'basic', entryAuthLan: mkSlot('', { type: 'none' }), formSlots: emptySlots,
      sglangEnabled: false, addressMode: 'auto', ctrlToken: ''
    });
    t.eq('settings: 磁盘曾有入口鉴权、用户改回服务自身认证 → 显式带 {type:none}',
      bodyClear['entry_auth_lan'], { type: 'none' });
    t.ok('settings: 旧无鉴权清空/未选 → 不写 entry_auth 键（不凭空多键）',
      !('entry_auth_lan' in Settings.configBodyOf({
        entryMode: 'unified', entryUrl: LAN, entryUrlWan: '', cfgEntryUrl: LAN, cfgEntryUrlWan: '',
        formSlots: emptySlots, sglangEnabled: false, addressMode: 'auto', ctrlToken: ''
      })));
    const bodyToSplit = Settings.configBodyOf({
      entryMode: 'split', entryUrl: '', entryUrlWan: '', cfgEntryUrl: LAN, cfgEntryUrlWan: WAN,
      cfgEntryAuthLan: 'basic', cfgEntryAuthWan: 'bearer', formSlots: emptySlots,
      sglangEnabled: false, addressMode: 'auto', ctrlToken: ''
    });
    t.eq('settings: 入口带鉴权时切回分地址 → 入口鉴权显式清空（{type:none} ×2）', [
      bodyToSplit['entry_auth_lan'], bodyToSplit['entry_auth_wan'], 'entry_url' in bodyToSplit, 'entry_url_wan' in bodyToSplit
    ], [{ type: 'none' }, { type: 'none' }, true, true]);
    const bodyToSplitOld = Settings.configBodyOf({
      entryMode: 'split', entryUrl: '', entryUrlWan: '', cfgEntryUrl: LAN, cfgEntryUrlWan: '',
      formSlots: emptySlots, sglangEnabled: false, addressMode: 'auto', ctrlToken: ''
    });
    t.ok('settings: 旧单入口切分地址（无鉴权）→ 保存体不带 entry_auth 键（旧形态逐字节）',
      !('entry_auth_lan' in bodyToSplitOld) && !('entry_auth_wan' in bodyToSplitOld));

    // 4.5 派生条目带 auth（测试/凭据回读对表同源）
    const entries = Settings.familyEntriesOf(0, emptySlots, 'unified', LAN, WAN,
      mkSlot('', basicIn('gate', 'pw-lan', false)), mkSlot('', { type: 'bearer', secret: 'tok-wan' }));
    t.eq('settings: 统一入口派生条目带每入口鉴权（matrix 族；bearer 与列表条目同形带 username:""）', entries, [
      { url: LAN, auth: { type: 'basic', username: 'gate', password: 'pw-lan' } },
      { url: WAN, auth: { type: 'bearer', username: '', token: 'tok-wan' } }
    ]);
    t.eq('settings: 已存入口鉴权派生条目用 `***` 占位（测试合并继承旧密文）',
      Settings.familyEntriesOf(1, emptySlots, 'unified', LAN, '', mkSlot('', basicIn('gate', '', true, 'gate')), null),
      [{ url: LAN, auth: { type: 'basic', username: 'gate', password: '***' } }]);
    t.eq('settings: 无入口鉴权派生条目 = 纯 URL 串（旧形态）',
      Settings.familyEntriesOf(0, emptySlots, 'unified', LAN, WAN, null, null), [LAN, WAN]);
    t.eq('settings: 仅外网入口带鉴权（内网空）→ 派生条目只 WAN 带 auth',
      Settings.familyEntriesOf(0, emptySlots, 'unified', '', WAN, null, mkSlot('', { type: 'bearer', secret: 't' })),
      [{ url: WAN, auth: { type: 'bearer', username: '', token: 't' } }]);
    t.eq('settings: 缓存快照（entriesSnapshotOf）统一入口带 auth（未配鉴权的槽保持纯 URL）', [
      Settings.entriesSnapshotOf(emptySlots, 'unified', LAN, WAN, mkSlot('', basicIn('u', 'p', false)), null)[0],
      Settings.entriesSnapshotOf(emptySlots, 'unified', LAN, WAN, mkSlot('', basicIn('u', 'p', false)), null)[1]
    ], [[{ url: LAN, auth: { type: 'basic', username: 'u', password: 'p' } }, WAN],
      [{ url: LAN, auth: { type: 'basic', username: 'u', password: 'p' } }, WAN]]);
    // entryAuthOfSlot（FormSlot → AtAddressAuth）
    t.eq('settings: entryAuthOfSlot 语义（明文/已存 `***`/不完整 null/无）', [
      Settings.entryAuthOfSlot(mkSlot('', basicIn('u', 'p', false))),
      Settings.entryAuthOfSlot(mkSlot('', basicIn('u', '', true, 'u'))),
      Settings.entryAuthOfSlot(mkSlot('', basicIn('u', '', false))),
      Settings.entryAuthOfSlot(mkSlot('', { type: 'none' })),
      Settings.entryAuthOfSlot(null)
    ], [authBasic('u', 'p'), authBasic('u', '***'), null, null, null]);
  }

  // ══════════════════════════════════════════════════════════════════════
  // 5. 拨号 Authorization 选择 + 地址模式 × 鉴权 × 槽空回退
  // ══════════════════════════════════════════════════════════════════════
  {
    const conn = mkConn({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
      userId: ADMIN, matrixToken: 'tok-mx', addressMode: 'auto' });
    const basicHdr = 'Basic ' + AH.base64('gate:pw-lan');
    t.eq('dial: headersForUrl 按地址选 Authorization（内网 Basic / 外网 Bearer）', [
      AH.core.headersForUrl(LAN, conn)['Authorization'],
      AH.core.headersForUrl(`${LAN}/`, conn)['Authorization'],
      AH.core.headersForUrl(WAN, conn)['Authorization'],
      Object.keys(AH.core.headersForUrl('http://other:1', conn)).length
    ], [basicHdr, basicHdr, 'Bearer tok-wan', 0]);
    t.eq('dial: matrixHeaders 内网被按地址 Basic 覆盖 / 外网用 Bearer 覆盖 Matrix token', [
      AH.core.matrixHeaders(LAN, conn, 'mxtok')['Authorization'],
      AH.core.matrixHeaders(WAN, conn, 'mxtok')['Authorization']
    ], [basicHdr, 'Bearer tok-wan']);
    t.eq('dial: 无按地址鉴权 → matrixHeaders 用 Matrix Bearer token（旧行为）',
      AH.core.matrixHeaders(LAN, mkConn({ entryUrl: LAN, userId: ADMIN }), 'mxtok')['Authorization'], 'Bearer mxtok');
    t.eq('dial: cfgAuth.authHeadersOf（探测/verify 用）basic/bearer/none', [
      AH.auth.authHeadersOf({ type: 'basic', username: 'gate', secret: 'pw-lan' })['Authorization'],
      AH.auth.authHeadersOf({ type: 'bearer', username: '', secret: 'tok-wan' })['Authorization'],
      Object.keys(AH.auth.authHeadersOf(null)).length
    ], [basicHdr, 'Bearer tok-wan', 0]);
    // 地址模式 × 鉴权 × 槽空回退：真实 pinnedUrl/orderedAddresses —— auth 不改变选路顺序，固定档
    // 按槽位取对应地址及其 Authorization；槽空回退首个非空（auth 随地址走，不按位置乱配）
    const pinOf = (mode, spec) => {
      const cm = mkConn({ ...spec, addressMode: mode });
      return Pinned.orderedAddresses(cm, 'matrix').map((a) => `${a.url}:${a.auth ? a.auth.type : 'none'}`);
    };
    Pinned.markWorking('matrix', '');
    const baseDual = { entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan, userId: ADMIN };
    t.eq('dial: auto × 入口鉴权 → 顺序 [LAN, WAN]，effective 内网（Basic）',
      [pinOf('auto', baseDual), Pinned.effectiveUrl(mkConn({ ...baseDual, addressMode: 'auto' }), 'matrix')],
      [[`${LAN}:basic`, `${WAN}:bearer`], LAN]);
    t.eq('dial: 固定内网 × 鉴权 → 只走内网（Basic）；固定外网 → 只走外网（Bearer）',
      [pinOf('lan', baseDual), pinOf('wan', baseDual)], [[`${LAN}:basic`], [`${WAN}:bearer`]]);
    // auto 健康缓存：外网可达 → 外网先试（仍带 WAN 的 Bearer；auth 不参与排序）
    Pinned.markWorking('matrix', WAN);
    t.eq('dial: auto 健康缓存优先（WAN 可达 → 外网先试，Bearer 随地址）', pinOf('auto', baseDual),
      [`${WAN}:bearer`, `${LAN}:basic`]);
    Pinned.markWorking('matrix', '');
    // 槽空回退：只填外网（带 bearer）+ 固定内网/固定外网/auto → 都落到外网并带 bearer
    const wanOnlySpec = { entryUrl: '', entryUrlWan: WAN, entryAuthWan: bWan, userId: ADMIN };
    t.eq('dial: 仅外网入口 + 固定内网/固定外网/auto → 槽空回退外网且带 Bearer auth',
      [pinOf('lan', wanOnlySpec), pinOf('wan', wanOnlySpec), pinOf('auto', wanOnlySpec)],
      [[`${WAN}:bearer`], [`${WAN}:bearer`], [`${WAN}:bearer`]]);
    // 只填内网（带 basic）+ 固定外网 → 回退内网并带 basic
    const lanOnlySpec = { entryUrl: LAN, entryAuthLan: bLan, userId: ADMIN };
    t.eq('dial: 仅内网入口 + 固定外网 → 槽空回退内网且带 Basic auth', pinOf('wan', lanOnlySpec), [`${LAN}:basic`]);
    // 分地址槽位空洞 [空, 外网(带 auth)] + 固定外网 → 槽 1 外网，auth 跟随槽位
    const holeConn = mkConn({ matrix: ['', 'http://mx.wan:8008'], matrixAuth: [null, bWan], userId: '@u:ex', addressMode: 'wan' });
    t.eq('dial: 分地址槽位空洞 [空, 外网] + 固定外网 → 取槽 1 外网及其 Bearer auth', [
      Pinned.pinnedUrl(holeConn, 'matrix'),
      Pinned.orderedAddresses(holeConn, 'matrix').map((a) => `${a.url}:${a.auth ? a.auth.type : 'none'}`)
    ], ['http://mx.wan:8008', ['http://mx.wan:8008:bearer']]);
    // 分地址 LAN 槽 Basic / WAN 槽 Bearer：固定档各自 Authorization
    const splitConn = mkConn({ matrix: ['http://mx.lan:8008', 'http://mx.wan:8008'], matrixAuth: [bLan, bWan],
      controller: ['http://ctl.lan:18080', 'http://ctl.wan:18080'], controllerAuth: [bLan, bWan],
      userId: ADMIN });
    for (const mode of ['lan', 'wan']) {
      const cm = mkConn({ matrix: ['http://mx.lan:8008', 'http://mx.wan:8008'], matrixAuth: [bLan, bWan],
        controller: ['http://ctl.lan:18080', 'http://ctl.wan:18080'], controllerAuth: [bLan, bWan],
        userId: ADMIN, addressMode: mode });
      const expectUrl = mode === 'lan' ? 'http://mx.lan:8008' : 'http://mx.wan:8008';
      const expectAuth = mode === 'lan' ? 'Basic ' + AH.base64('gate:pw-lan') : 'Bearer tok-wan';
      t.eq(`dial: 分地址 + 固定${mode === 'lan' ? '内网' : '外网'} → 取对应槽 URL 与 Authorization`, [
        Pinned.effectiveUrl(cm, 'matrix'), AH.core.headersForUrl(expectUrl, cm)['Authorization']
      ], [expectUrl, expectAuth]);
    }
    t.eq('dial: 仅外网入口构造（直接赋值入口）派生列表带 auth（entryAuthLan=null）', [
      mkConn(wanOnlySpec).entryAuthLan === null, mkConn(wanOnlySpec).entryAuthWan.type,
      mkConn(wanOnlySpec).matrixHomeservers.map((a) => `${a.url}:${a.auth ? a.auth.type : 'none'}`)
    ], [true, 'bearer', [`${WAN}:bearer`]]);
    Pinned.markWorking('matrix', '');
  }

  // ══════════════════════════════════════════════════════════════════════
  // 6. AccountStore：账号档案每地址认证元数据 + 凭据 vault + 添加/保存/切换/移除/迁移
  // ══════════════════════════════════════════════════════════════════════
  // 6.1 addAccount 统一入口带双鉴权 → 连接/档案/vault
  {
    resetA8();
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'admin', permissionLevel: 1, hasPermissionLevel: true };
    const calls = [];
    globalThis.__A8.dialMatrix = async (conn, path, query, method, body) => {
      calls.push({ conn, path });
      return { responseCode: 200, result: JSON.stringify({ user_id: ADMIN, access_token: 'tok-admin', device_id: 'dA' }) };
    };
    const input = {
      fillMode: 'unified', entryUrlLan: LAN, entryUrlWan: WAN, addressMode: 'auto',
      controllerLan: '', controllerWan: '', matrixLan: '', matrixWan: '',
      entryAuthLan: { type: 'basic', username: 'gate', secret: 'pw-lan', stored: false, storedUser: '' },
      entryAuthWan: { type: 'bearer', username: '', secret: 'tok-wan', stored: false, storedUser: '' }
    };
    const r = await AS.addAccount('', 'admin', 'pw', input);
    const disk = globalThis.__A8.disk;
    t.eq('account: addAccount 统一入口双鉴权 → 登录目标连接带 entryAuth + 派生列表 auth',
      [r.ok, calls.length, disk.entryAuthLan.type, disk.entryAuthLan.secret, disk.entryAuthWan.type,
        disk.entryAuthWan.secret, disk.matrixHomeservers.map((a) => `${a.url}:${a.auth ? a.auth.type : 'none'}`)],
      [true, 1, 'basic', 'pw-lan', 'bearer', 'tok-wan', [`${LAN}:basic`, `${WAN}:bearer`]]);
    const doc = readAccountsDoc();
    const acc = doc.accounts[0];
    t.eq('account: 入库每地址认证元数据（type/username/hasSecret；无明文）', [
      acc.entryAuthLan, acc.entryAuthWan, acc.controllerAuth, acc.matrixAuth, acc.authVersion
    ], [
      authMeta('basic', 'gate', true), authMeta('bearer', '', true),
      [authMeta('basic', 'gate', true), authMeta('bearer', '', true)],
      [authMeta('basic', 'gate', true), authMeta('bearer', '', true)], 1
    ]);
    t.eq('account: 账号 vault 按地址别名存密文（addr:entry:lan/wan）', [
      globalThis.__A8.vault.get(accAddrKey(acc.scopeId, 'entry:lan')),
      globalThis.__A8.vault.get(accAddrKey(acc.scopeId, 'entry:wan')),
      globalThis.__A8.vault.get(vaultKey(acc.scopeId, 'matrixToken'))
    ], ['pw-lan', 'tok-wan', 'tok-admin']);
    t.ok('account: 账号文档无明文（只有 hasSecret 标记）', !JSON.stringify(doc).includes('pw-lan') && !JSON.stringify(doc).includes('tok-wan'));
    t.eq('account: scopeId 不受鉴权影响（与同地址无鉴权账号同 scope）', acc.scopeId, SCOPE_ADMIN_DUAL);
  }
  // 6.2 addAccount 分地址 4 槽带鉴权（controller LAN basic + matrix WAN bearer；其余 none）
  {
    resetA8();
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'dave', permissionLevel: 2, hasPermissionLevel: true };
    const calls = [];
    globalThis.__A8.dialMatrix = async (conn) => {
      calls.push({ conn });
      return { responseCode: 200, result: JSON.stringify({ user_id: '@dave:ex', access_token: 'tok-dave', device_id: 'dD' }) };
    };
    const input = {
      fillMode: 'split', entryUrlLan: '', entryUrlWan: '', addressMode: 'lan',
      controllerLan: 'http://ctl.lan:18080', controllerWan: '',
      matrixLan: '', matrixWan: 'http://mx.wan:8008',
      controllerAuthLan: { type: 'basic', username: 'cw', secret: 'ctl-pw', stored: false, storedUser: '' },
      matrixAuthWan: { type: 'bearer', username: '', secret: 'mx-tok', stored: false, storedUser: '' }
    };
    const r = await AS.addAccount('', 'dave', 'pw', input);
    const c = calls[0].conn;
    t.eq('account: addAccount 分地址槽带鉴权 → 连接列表按槽带 auth（空槽 auth=null）', [
      r.ok, c.matrixHomeservers.map((a) => `${a.url === '' ? 'EMPTY' : a.url}:${a.auth ? a.auth.type : 'none'}`),
      c.controllerUrls.map((a) => `${a.url}:${a.auth ? a.auth.type : 'none'}`),
      c.entryAuthLan, c.entryAuthWan
    ], [true, ['EMPTY:none', 'http://mx.wan:8008:bearer'], ['http://ctl.lan:18080:basic'], null, null]);
    t.eq('account: 分地址连接列表 auth 结构', [
      c.matrixHomeservers[0].auth === null, c.matrixHomeservers[1].auth.type,
      c.controllerUrls[0].auth.type, c.controllerUrls[0].auth.username
    ], [true, 'bearer', 'basic', 'cw']);
    const acc = readAccountsDoc().accounts[0];
    t.eq('account: 分地址账号档案元数据按槽对齐（controller[LAN] basic / matrix[WAN] bearer）', [
      acc.controllerAuth, acc.matrixAuth, acc.controllerUrls, acc.matrixUrls
    ], [[authMeta('basic', 'cw', true)], [noneMeta(), authMeta('bearer', '', true)], ['http://ctl.lan:18080'], ['', 'http://mx.wan:8008']]);
    t.eq('account: 分地址 vault 按槽别名（controller:0 / matrix:1；未用槽无别名）', [
      globalThis.__A8.vault.get(accAddrKey(acc.scopeId, 'controller:0')),
      globalThis.__A8.vault.get(accAddrKey(acc.scopeId, 'matrix:1')),
      globalThis.__A8.vault.has(accAddrKey(acc.scopeId, 'matrix:0')),
      globalThis.__A8.vault.has(accAddrKey(acc.scopeId, 'entry:lan'))
    ], ['ctl-pw', 'mx-tok', false, false]);
  }
  // 6.3 同 server 添加：显式 none 不继承上一账号 auth；stored 沿用；新密码覆盖
  {
    resetA8();
    const cur = mkConn({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
      userId: ADMIN, matrixToken: 'tok-admin', addressMode: 'auto' });
    cur.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    globalThis.__A8.disk = cur;
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'bob', permissionLevel: 2, hasPermissionLevel: true };
    const calls = [];
    globalThis.__A8.dialMatrix = async (conn) => {
      calls.push({ conn });
      return { responseCode: 200, result: JSON.stringify({ user_id: '@bob:ex', access_token: 'tok-bob', device_id: 'dB' }) };
    };
    // B：显式服务自身认证（none）——不继承 A 的入口鉴权
    const b = await AS.addAccount('', 'bob', 'pw', {
      fillMode: 'unified', entryUrlLan: LAN, entryUrlWan: WAN, addressMode: 'auto',
      controllerLan: '', controllerWan: '', matrixLan: '', matrixWan: ''
    });
    t.eq('account: 同 server 添加（未选鉴权）→ 不继承上一账号入口鉴权（显式 none 清空）', [
      b.ok, calls[0].conn.entryAuthLan, calls[0].conn.entryAuthWan,
      calls[0].conn.matrixHomeservers.map((a) => a.auth === null), calls[0].conn.gatewayAdminUrls.length
    ], [true, null, null, [true, true], 0]);
    // C：stored 沿用当前连接（bob 现在无 auth → 需先恢复 admin 为当前）
    resetA8();
    const cur2 = mkConn({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
      userId: ADMIN, matrixToken: 'tok-admin', addressMode: 'auto' });
    cur2.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    globalThis.__A8.disk = cur2;
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'carol', permissionLevel: 2, hasPermissionLevel: true };
    const calls2 = [];
    globalThis.__A8.dialMatrix = async (conn) => {
      calls2.push({ conn });
      return { responseCode: 200, result: JSON.stringify({ user_id: '@carol:ex', access_token: 'tok-carol', device_id: 'dC' }) };
    };
    const c = await AS.addAccount('', 'carol', 'pw', {
      fillMode: 'unified', entryUrlLan: LAN, entryUrlWan: WAN, addressMode: 'wan',
      controllerLan: '', controllerWan: '', matrixLan: '', matrixWan: '',
      entryAuthLan: { type: 'basic', username: 'gate', secret: '', stored: true, storedUser: 'gate' },
      entryAuthWan: { type: 'bearer', username: '', secret: '', stored: true, storedUser: '' }
    });
    t.eq('account: 同 server 添加（stored/留空）→ 沿用当前连接同槽已存凭据（basic+basic 密码/token）', [
      c.ok, calls2[0].conn.entryAuthLan.type, calls2[0].conn.entryAuthLan.secret,
      calls2[0].conn.entryAuthWan.type, calls2[0].conn.entryAuthWan.secret, calls2[0].conn.addressMode
    ], [true, 'basic', 'pw-lan', 'bearer', 'tok-wan', 'wan']);
    // D：新密码覆盖
    resetA8();
    const cur3 = mkConn({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
      userId: ADMIN, matrixToken: 'tok-admin' });
    cur3.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    globalThis.__A8.disk = cur3;
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'dan', permissionLevel: 2, hasPermissionLevel: true };
    const calls3 = [];
    globalThis.__A8.dialMatrix = async (conn) => {
      calls3.push({ conn });
      return { responseCode: 200, result: JSON.stringify({ user_id: '@dan:ex', access_token: 'tok-dan', device_id: 'dD' }) };
    };
    const d = await AS.addAccount('', 'dan', 'pw', {
      fillMode: 'unified', entryUrlLan: LAN, entryUrlWan: WAN, addressMode: 'auto',
      controllerLan: '', controllerWan: '', matrixLan: '', matrixWan: '',
      entryAuthLan: { type: 'basic', username: 'newgate', secret: 'new-pw', stored: false, storedUser: '' }
    });
    t.eq('account: 同 server 添加（新凭据覆盖 + 外网未选鉴权清空）', [
      d.ok, calls3[0].conn.entryAuthLan.username, calls3[0].conn.entryAuthLan.secret, calls3[0].conn.entryAuthWan
    ], [true, 'newgate', 'new-pw', null]);
  }
  // 6.4 saveCurrentAccount：每地址元数据/密文写入、变更、清空
  {
    resetA8();
    const c = mkConn({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
      userId: ADMIN, matrixToken: 'tok-admin', addressMode: 'wan' });
    c.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    const saved1 = await AS.saveCurrentAccount(c);
    t.eq('save: 入口鉴权入库（元数据 + vault 密文）', [
      saved1.entryAuthLan, saved1.entryAuthWan,
      globalThis.__A8.vault.get(accAddrKey(saved1.scopeId, 'entry:lan')),
      globalThis.__A8.vault.get(accAddrKey(saved1.scopeId, 'entry:wan'))
    ], [authMeta('basic', 'gate', true), authMeta('bearer', '', true), 'pw-lan', 'tok-wan']);
    // 清空入口鉴权 → 元数据 none、hasSecret false、旧别名删除
    const c2 = mkConn({ entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN, matrixToken: 'tok-admin' });
    c2.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    const saved2 = await AS.saveCurrentAccount(c2);
    t.eq('save: 清空入口鉴权 → 元数据 none / 旧密文别名删除', [
      saved2.entryAuthLan, saved2.entryAuthWan,
      globalThis.__A8.vault.has(accAddrKey(saved2.scopeId, 'entry:lan')),
      globalThis.__A8.vault.has(accAddrKey(saved2.scopeId, 'entry:wan'))
    ], [noneMeta(), noneMeta(), false, false]);
  }
  // 6.5 切换账号：跨 server 恢复每地址鉴权；同 server 各账号 auth 独立不泄漏
  {
    resetA8();
    const aScope = scopeOf({ entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN });
    const bScope = scopeOf({ entryUrl: 'http://other:18080', userId: '@bob:ex' });
    const aDual = accountDocEntry({
      scopeId: aScope, label: 'admin', matrixUserId: ADMIN, matrixUser: 'admin',
      entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan',
      entryAuthLan: authMeta('basic', 'gate', true), entryAuthWan: authMeta('bearer', '', true),
      matrixTokenSet: true, controllerTokenSet: true,
      identity: identityOf(ADMIN, 1, `${LAN}|${WAN}`), lastUsedAt: 200
    });
    const bOther = accountDocEntry({
      scopeId: bScope, label: 'bob', matrixUserId: '@bob:ex', matrixUser: 'bob',
      entryUrl: 'http://other:18080', matrixTokenSet: true,
      identity: identityOf('@bob:ex', 2, 'http://other:18080'), lastUsedAt: 100
    });
    seedAccountsDoc({ version: 2, currentScopeId: bScope, accounts: [aDual, bOther] });
    globalThis.__A8.vault.set(vaultKey(aScope, 'matrixToken'), 'tok-admin');
    globalThis.__A8.vault.set(vaultKey(aScope, 'controllerToken'), 'ctl-admin');
    globalThis.__A8.vault.set(accAddrKey(aScope, 'entry:lan'), 'pw-lan');
    globalThis.__A8.vault.set(accAddrKey(aScope, 'entry:wan'), 'tok-wan');
    globalThis.__A8.vault.set(vaultKey(bScope, 'matrixToken'), 'tok-bob');
    globalThis.__A8.disk = mkConn({ entryUrl: 'http://other:18080', userId: '@bob:ex', matrixToken: 'tok-bob' });
    globalThis.__A8.disk.identity = identityOf('@bob:ex', 2, 'http://other:18080');
    const r = await AS.switchToAccount(aScope);
    const d = globalThis.__A8.disk;
    t.eq('switch: 跨 server 切到带入口鉴权账号 → 还原 entryAuth/列表 auth/模式',
      [r.ok, d.entryUrl, d.entryUrlWan, d.addressMode, d.entryAuthLan.type, d.entryAuthLan.username,
        d.entryAuthLan.secret, d.entryAuthWan.type, d.entryAuthWan.secret],
      [true, LAN, WAN, 'wan', 'basic', 'gate', 'pw-lan', 'bearer', 'tok-wan']);
    t.eq('switch: 跨 server 还原后 headersForUrl 内/外网各自带正确 Authorization', [
      AH.core.headersForUrl(LAN, d)['Authorization'],
      AH.core.headersForUrl(WAN, d)['Authorization']
    ], ['Basic ' + AH.base64('gate:pw-lan'), 'Bearer tok-wan']);
    // 切回无鉴权 bob → 不残留 admin 的入口鉴权
    const r2 = await AS.switchToAccount(bScope);
    t.eq('switch: 切回无鉴权账号 → 入口鉴权清空（不泄漏上一账号 auth）', [
      r2.ok, globalThis.__A8.disk.entryAuthLan, globalThis.__A8.disk.entryAuthWan,
      globalThis.__A8.disk.matrixHomeservers.every((x) => x.auth === null)
    ], [true, null, null, true]);
  }
  {
    // 同 server 两账号不同 auth：A 有 basic；B 服务自身认证（同 LAN+WAN 地址）→ 切换互不泄漏
    resetA8();
    const scopeA = SCOPE_ADMIN_DUAL;
    const scopeB = scopeOf({ entryUrl: LAN, entryUrlWan: WAN, userId: OPS });
    const accA = accountDocEntry({
      scopeId: scopeA, label: 'admin', matrixUserId: ADMIN, matrixUser: 'admin',
      entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: authMeta('basic', 'gate', true),
      matrixTokenSet: true, identity: identityOf(ADMIN, 1, `${LAN}|${WAN}`), lastUsedAt: 200
    });
    const accB = accountDocEntry({
      scopeId: scopeB, label: 'ops', matrixUserId: OPS, matrixUser: 'ops',
      entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: noneMeta(),
      matrixTokenSet: true, identity: identityOf(OPS, 2, `${LAN}|${WAN}`), lastUsedAt: 100
    });
    seedAccountsDoc({ version: 2, currentScopeId: scopeA, accounts: [accA, accB] });
    globalThis.__A8.vault.set(vaultKey(scopeA, 'matrixToken'), 'tok-admin');
    globalThis.__A8.vault.set(accAddrKey(scopeA, 'entry:lan'), 'pw-lan');
    globalThis.__A8.vault.set(vaultKey(scopeB, 'matrixToken'), 'tok-ops');
    globalThis.__A8.disk = mkConn({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, userId: ADMIN,
      matrixToken: 'tok-admin', addressMode: 'auto' });
    globalThis.__A8.disk.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    const r1 = await AS.switchToAccount(scopeB);
    t.eq('switch: 同 server A(basic) → B(none) → B 连接不带 A 的入口鉴权（各账号 auth 独立）', [
      r1.ok, globalThis.__A8.disk.matrix.userId, globalThis.__A8.disk.entryAuthLan,
      globalThis.__A8.disk.matrixHomeservers.map((x) => x.auth === null), globalThis.__A8.disk.gatewayAdminUrls.length
    ], [true, OPS, null, [true, true], 0]);
    const r2 = await AS.switchToAccount(scopeA);
    t.eq('switch: 同 server B → A → 从 vault 还原 A 的入口鉴权', [
      r2.ok, globalThis.__A8.disk.entryAuthLan.type, globalThis.__A8.disk.entryAuthLan.secret,
      globalThis.__A8.disk.entryAuthWan
    ], [true, 'basic', 'pw-lan', null]);
  }
  // 6.6 旧档案兼容（authVersion=0）：同 server 切换沿用当前连接同槽已存凭据（旧行为）
  {
    resetA8();
    const scopeB = scopeOf({ entryUrl: LAN, userId: OPS });
    const oldB = oldAuthDocEntry({
      scopeId: scopeB, label: 'ops', matrixUserId: OPS, matrixUser: 'ops',
      entryUrl: LAN, matrixTokenSet: true, identity: identityOf(OPS, 2, LAN), lastUsedAt: 100
    });
    const accA = accountDocEntry({
      scopeId: SCOPE_ADMIN_DUAL, label: 'admin', matrixUserId: ADMIN, matrixUser: 'admin',
      entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: authMeta('basic', 'gate', true),
      matrixTokenSet: true, identity: identityOf(ADMIN, 1, `${LAN}|${WAN}`), lastUsedAt: 200
    });
    seedAccountsDoc({ version: 2, currentScopeId: SCOPE_ADMIN_DUAL, accounts: [accA, oldB] });
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_DUAL, 'matrixToken'), 'tok-admin');
    globalThis.__A8.vault.set(vaultKey(scopeB, 'matrixToken'), 'tok-ops');
    globalThis.__A8.disk = mkConn({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan,
      userId: ADMIN, matrixToken: 'tok-admin' });
    globalThis.__A8.disk.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    const r = await AS.switchToAccount(scopeB);
    t.eq('switch: 旧档案（无认证元数据）同 server 切换 → 沿用当前连接同槽已存 entrance 鉴权（兼容）', [
      r.ok, globalThis.__A8.disk.matrix.userId, globalThis.__A8.disk.entryUrl, globalThis.__A8.disk.entryUrlWan,
      globalThis.__A8.disk.entryAuthLan ? globalThis.__A8.disk.entryAuthLan.type : 'none',
      globalThis.__A8.disk.entryAuthLan ? globalThis.__A8.disk.entryAuthLan.secret : ''
    ], [true, OPS, LAN, '', 'basic', 'pw-lan']);
    const doc = readAccountsDoc();
    const afterB = doc.accounts.find((x) => x.matrixUserId === OPS);
    t.eq('switch: 旧档案 authVersion 保持 0（未被误升为权威空 auth）', afterB.authVersion, 0);
  }
  // 6.7 removeAccount：清理账号 4 类 + 按地址凭据别名；其它账号不受影响
  {
    resetA8();
    const scopeA = scopeOf({ entryUrl: LAN, entryUrlWan: WAN, userId: ADMIN });
    const scopeB = scopeOf({ entryUrl: 'http://other:18080', userId: OPS });
    const accA = accountDocEntry({
      scopeId: scopeA, label: 'admin', matrixUserId: ADMIN, matrixUser: 'admin',
      entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: authMeta('basic', 'gate', true),
      entryAuthWan: authMeta('bearer', '', true), matrixTokenSet: true,
      identity: identityOf(ADMIN, 1, `${LAN}|${WAN}`), lastUsedAt: 200
    });
    const accB = accountDocEntry({
      scopeId: scopeB, label: 'ops', matrixUserId: OPS, matrixUser: 'ops',
      entryUrl: 'http://other:18080', matrixTokenSet: true,
      identity: identityOf(OPS, 2, 'http://other:18080'), lastUsedAt: 100
    });
    seedAccountsDoc({ version: 2, currentScopeId: scopeB, accounts: [accA, accB] });
    globalThis.__A8.vault.set(vaultKey(scopeA, 'matrixToken'), 'tok-admin');
    globalThis.__A8.vault.set(accAddrKey(scopeA, 'entry:lan'), 'pw-lan');
    globalThis.__A8.vault.set(accAddrKey(scopeA, 'entry:wan'), 'tok-wan');
    globalThis.__A8.vault.set(vaultKey(scopeB, 'matrixToken'), 'tok-ops');
    globalThis.__A8.vault.set(accAddrKey(scopeB, 'entry:lan'), 'ops-pw');
    globalThis.__A8.disk = mkConn({ entryUrl: 'http://other:18080', userId: OPS, matrixToken: 'tok-ops' });
    globalThis.__A8.disk.identity = identityOf(OPS, 2, 'http://other:18080');
    const r = await AS.removeAccount(scopeA);
    t.eq('remove: 移除账号清 4 类 + 按地址凭据别名；当前账号凭据保留', [
      r.ok, globalThis.__A8.vault.has(vaultKey(scopeA, 'matrixToken')),
      globalThis.__A8.vault.has(accAddrKey(scopeA, 'entry:lan')),
      globalThis.__A8.vault.has(accAddrKey(scopeA, 'entry:wan')),
      globalThis.__A8.vault.get(vaultKey(scopeB, 'matrixToken')),
      globalThis.__A8.vault.get(accAddrKey(scopeB, 'entry:lan')),
      readAccountsDoc().accounts.length
    ], [true, false, false, false, 'tok-ops', 'ops-pw', 1]);
  }
  // 6.8 迁移（WAN-only → 加内网）：账号行 + 4 类 + 按地址凭据随迁；旧别名清
  {
    resetA8();
    // 旧：WAN-only（entryUrl='', entryUrlWan=WAN）+ 入口鉴权 basic（hasSecret）
    const oldScope = SCOPE_ADMIN_WANONLY;
    const oldAcc = accountDocEntry({
      scopeId: oldScope, label: 'admin', matrixUserId: ADMIN, matrixUser: 'admin',
      entryUrl: '', entryUrlWan: WAN, addressMode: 'auto',
      entryAuthLan: noneMeta(), entryAuthWan: authMeta('basic', 'gate', true),
      controllerUrls: [WAN], matrixUrls: [WAN],
      controllerAuth: [authMeta('basic', 'gate', true)], matrixAuth: [authMeta('basic', 'gate', true)],
      matrixTokenSet: true, controllerTokenSet: true,
      identity: identityOf(ADMIN, 1, WAN), lastUsedAt: 100
    });
    seedAccountsDoc({ version: 2, currentScopeId: oldScope, accounts: [oldAcc] });
    globalThis.__A8.vault.set(vaultKey(oldScope, 'matrixToken'), 'tok-admin');
    globalThis.__A8.vault.set(vaultKey(oldScope, 'controllerToken'), 'ctl-admin');
    globalThis.__A8.vault.set(accAddrKey(oldScope, 'entry:wan'), 'pw-wan');
    globalThis.__A8.vault.set(accAddrKey(oldScope, 'matrix:1'), 'pw-wan');
    // 新：磁盘连接 = LAN+WAN（加内网入口；identity 重签 lan|wan）
    globalThis.__A8.disk = mkConn({ entryUrl: LAN, entryUrlWan: WAN,
      entryAuthLan: bLan, entryAuthWan: bWan, userId: ADMIN, matrixToken: 'tok-admin',
      controllerToken: 'ctl-admin', addressMode: 'auto' });
    globalThis.__A8.disk.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    const list = await AS.listAccounts();
    const doc = readAccountsDoc();
    t.eq('migrate: WAN-only → 加内网入口 → 同 server 旧档案迁移为新 scope 单行（不重复）', [
      list.length, list[0].scopeId, SCOPE_ADMIN_DUAL, doc.currentScopeId,
      list[0].entryUrl, list[0].entryUrlWan, list[0].entryAuthLan, list[0].entryAuthWan,
      list[0].authVersion
    ], [1, SCOPE_ADMIN_DUAL, SCOPE_ADMIN_DUAL, SCOPE_ADMIN_DUAL,
      LAN, WAN, authMeta('basic', 'gate', true), authMeta('bearer', '', true), 1]);
    t.eq('migrate: 4 类 + 按地址凭据随迁到新 scope（旧别名清除）', [
      globalThis.__A8.vault.get(vaultKey(SCOPE_ADMIN_DUAL, 'matrixToken')),
      globalThis.__A8.vault.get(vaultKey(SCOPE_ADMIN_DUAL, 'controllerToken')),
      globalThis.__A8.vault.get(accAddrKey(SCOPE_ADMIN_DUAL, 'entry:lan')),
      globalThis.__A8.vault.get(accAddrKey(SCOPE_ADMIN_DUAL, 'entry:wan')),
      globalThis.__A8.vault.has(vaultKey(oldScope, 'matrixToken')),
      globalThis.__A8.vault.has(accAddrKey(oldScope, 'entry:wan')),
      globalThis.__A8.vault.has(accAddrKey(oldScope, 'matrix:1'))
    ], ['tok-admin', 'ctl-admin', 'pw-lan', 'tok-wan', false, false, false]);
    t.eq('migrate: 迁移后级别 chip 正常（L1，指纹 lan|wan）', AS.accountLevelOf(list[0]), 1);
  }
  // 6.9 旧账号文档迁移默认值 + wire 形状
  {
    resetA8();
    const oldEntry = oldAuthDocEntry({
      scopeId: SCOPE_ADMIN_LAN, label: 'admin', matrixUserId: ADMIN, matrixUser: 'admin',
      entryUrl: LAN, controllerUrls: [LAN], matrixUrls: [LAN],
      matrixTokenSet: true, identity: identityOf(ADMIN, 1, LAN), lastUsedAt: 100
    });
    seedAccountsDoc({ version: 2, currentScopeId: SCOPE_ADMIN_LAN, accounts: [oldEntry] });
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_LAN, 'matrixToken'), 'tok-admin');
    const list = await AS.listAccounts();
    t.eq('account: 旧账号文档（无认证字段）→ 缺省 none / authVersion=0（零迁移）', [
      list.length, list[0].entryAuthLan, list[0].entryAuthWan, list[0].controllerAuth, list[0].matrixAuth,
      list[0].authVersion
    ], [1, noneMeta(), noneMeta(), [noneMeta()], [noneMeta()], 0]);
    const accNew = accountDocEntry({
      scopeId: SCOPE_ADMIN_DUAL, label: 'admin', matrixUserId: ADMIN, matrixUser: 'admin',
      entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan',
      entryAuthLan: authMeta('basic', 'gate', true), entryAuthWan: authMeta('bearer', '', true),
      controllerUrls: [LAN, WAN], matrixUrls: [LAN, WAN],
      controllerAuth: [authMeta('basic', 'gate', true), authMeta('bearer', '', true)],
      matrixAuth: [authMeta('basic', 'gate', true), authMeta('bearer', '', true)],
      matrixTokenSet: true, identity: identityOf(ADMIN, 1, `${LAN}|${WAN}`), lastUsedAt: 200
    });
    seedAccountsDoc({ version: 2, currentScopeId: SCOPE_ADMIN_DUAL, accounts: [accNew] });
    globalThis.__A8.vault.set(vaultKey(SCOPE_ADMIN_DUAL, 'matrixToken'), 'tok-admin');
    const list2 = await AS.listAccounts();
    t.eq('account: 新账号文档（含每地址认证元数据）读回完整 + 写回无明文', [
      list2[0].entryAuthLan, list2[0].entryAuthWan, list2[0].controllerAuth, list2[0].matrixAuth,
      list2[0].authVersion, JSON.stringify(readAccountsDoc()).includes('pw-lan')
    ], [authMeta('basic', 'gate', true), authMeta('bearer', '', true),
      [authMeta('basic', 'gate', true), authMeta('bearer', '', true)],
      [authMeta('basic', 'gate', true), authMeta('bearer', '', true)], 1, false]);
    // 落盘 wire 形状：含 authVersion + 每地址元数据（hasSecret），绝无 secret/password/token 字段
    const wireAcc = JSON.stringify(readAccountsDoc());
    t.ok('account: 账号 wire 形状（authVersion/entryAuth*/controllerAuth/matrixAuth；无 secret/token 明文字段）',
      wireAcc.includes('"authVersion":1') && wireAcc.includes('"hasSecret":true') &&
      wireAcc.includes('"entryAuthLan"') && wireAcc.includes('"matrixAuth"') &&
      !wireAcc.includes('"secret"') && !wireAcc.includes('"password"'));
  }

  // 6.10 旧 3 参 addAccount 兼容：同 server 保留当前入口鉴权入档；新 server 无鉴权
  {
    resetA8();
    const cur = mkConn({ entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: bLan, entryAuthWan: bWan,
      userId: ADMIN, matrixToken: 'tok-admin', addressMode: 'auto' });
    cur.identity = identityOf(ADMIN, 1, `${LAN}|${WAN}`);
    globalThis.__A8.disk = cur;
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'eve', permissionLevel: 2, hasPermissionLevel: true };
    const calls = [];
    globalThis.__A8.dialMatrix = async (conn) => {
      calls.push({ conn });
      return { responseCode: 200, result: JSON.stringify({ user_id: '@eve:ex', access_token: 'tok-eve', device_id: 'dE' }) };
    };
    const r = await AS.addAccount('', 'eve', 'pw');
    const disk = globalThis.__A8.disk;
    const eve = readAccountsDoc().accounts.find((x) => x.matrixUserId === '@eve:ex');
    t.eq('compat: 旧 3 参 addAccount 同 server（空入口=当前部署）→ 保留当前入口鉴权并入库', [
      r.ok, calls[0].conn.entryAuthLan ? calls[0].conn.entryAuthLan.type : 'none',
      disk.entryAuthLan ? disk.entryAuthLan.secret : '', disk.entryAuthWan ? disk.entryAuthWan.secret : '',
      eve.entryAuthLan, eve.entryAuthWan,
      globalThis.__A8.vault.get(accAddrKey(eve.scopeId, 'entry:lan')),
      globalThis.__A8.vault.get(accAddrKey(eve.scopeId, 'entry:wan'))
    ], [true, 'basic', 'pw-lan', 'tok-wan', authMeta('basic', 'gate', true), authMeta('bearer', '', true),
      'pw-lan', 'tok-wan']);
    // 新 server（非空入口）：新建连接，无入口鉴权
    resetA8();
    globalThis.__A8.nextIdentity = { state: 'ok', name: 'frank', permissionLevel: 2, hasPermissionLevel: true };
    const calls2 = [];
    globalThis.__A8.dialMatrix = async (conn) => {
      calls2.push({ conn });
      return { responseCode: 200, result: JSON.stringify({ user_id: '@frank:ex', access_token: 'tok-frank', device_id: 'dF' }) };
    };
    const r2 = await AS.addAccount('http://new.example.com:18080', 'frank', 'pw');
    const doc2 = readAccountsDoc();
    const frank = doc2.accounts.find((x) => x.matrixUserId === '@frank:ex');
    t.eq('compat: 旧 3 参 addAccount 新 server → 无入口鉴权（服务自身认证）', [
      r2.ok, calls2[0].conn.entryAuthLan, calls2[0].conn.entryAuthWan,
      calls2[0].conn.entryUrl, calls2[0].conn.matrixHomeservers.map((a) => a.auth === null),
      frank.entryAuthLan, frank.entryAuthWan,
      globalThis.__A8.vault.has(accAddrKey(frank.scopeId, 'entry:lan'))
    ], [true, null, null, 'http://new.example.com:18080', [true], noneMeta(), noneMeta(), false]);
  }
  // 6.11 saveCurrentAccount：鉴权密码改写/用户名改写 → vault 覆盖 + 元数据更新
  {
    resetA8();
    const c1 = mkConn({ entryUrl: LAN, entryAuthLan: bLan, userId: ADMIN, matrixToken: 'tok-admin' });
    c1.identity = identityOf(ADMIN, 1, LAN);
    const a1 = await AS.saveCurrentAccount(c1);
    const c2 = mkConn({ entryUrl: LAN, entryAuthLan: authBasic('gate2', 'pw2'), userId: ADMIN, matrixToken: 'tok-admin' });
    c2.identity = identityOf(ADMIN, 1, LAN);
    const a2 = await AS.saveCurrentAccount(c2);
    const c3 = mkConn({ entryUrl: LAN, entryAuthLan: authBasic('gate2', 'pw3'), userId: ADMIN, matrixToken: 'tok-admin' });
    c3.identity = identityOf(ADMIN, 1, LAN);
    const a3 = await AS.saveCurrentAccount(c3);
    t.eq('save: 入口鉴权改用户名/密码 → vault 覆盖 + 元数据更新（hasSecret 保持 true）', [
      a1.entryAuthLan, a2.entryAuthLan, a3.entryAuthLan,
      globalThis.__A8.vault.get(accAddrKey(a3.scopeId, 'entry:lan'))
    ], [authMeta('basic', 'gate', true), authMeta('basic', 'gate2', true), authMeta('basic', 'gate2', true), 'pw3']);
  }
  // 6.12 v1 明文账号迁移 → v2：无每地址认证元数据（authVersion 0 / none 对齐；零别名）
  {
    resetA8();
    const v1 = {
      accounts: [{
        id: 'legacy-1', label: 'legacy', matrixUserId: '@legacy:ex', matrixUser: 'legacy',
        entryUrl: LAN, controllerUrls: [LAN], matrixUrls: [LAN],
        matrix: { accessToken: 'tok-legacy', deviceId: 'dL' }, controllerToken: '',
        identity: identityOf('@legacy:ex', 2, LAN), lastUsedAt: 1
      }],
      currentId: 'legacy-1'
    };
    prefsStore('agentteams.accounts').set('agentteams.accounts.v1', JSON.stringify(v1));
    const list = await AS.listAccounts();
    const acc = list[0];
    t.eq('migrate: v1 明文账号 → v2 缺省每地址认证元数据（none/[]/authVersion=0；无 addr 别名）', [
      list.length, acc.entryUrl, acc.entryAuthLan, acc.entryAuthWan, acc.controllerAuth, acc.matrixAuth,
      acc.authVersion, globalThis.__A8.vault.get(vaultKey(acc.scopeId, 'matrixToken')),
      globalThis.__A8.vault.has(accAddrKey(acc.scopeId, 'entry:lan'))
    ], [1, LAN, noneMeta(), noneMeta(), [noneMeta()], [noneMeta()], 0, 'tok-legacy', false]);
    t.eq('migrate: v1 迁移行 scopeId 仍按旧 LAN-only 算法（无外网槽）', acc.scopeId, 'sea231f872e43:@legacy:ex');
  }
  // 6.13 deployHostOf / accountLevelOf 不受每地址认证影响
  {
    resetA8();
    const withAuth = accountDocEntry({
      scopeId: SCOPE_ADMIN_DUAL, label: 'admin', matrixUserId: ADMIN, matrixUser: 'admin',
      entryUrl: LAN, entryUrlWan: WAN, entryAuthLan: authMeta('basic', 'gate', true),
      entryAuthWan: authMeta('bearer', '', true),
      identity: identityOf(ADMIN, 1, `${LAN}|${WAN}`), lastUsedAt: 1
    });
    const noAuth = accountDocEntry({
      scopeId: SCOPE_ADMIN_DUAL, label: 'admin', matrixUserId: ADMIN, matrixUser: 'admin',
      entryUrl: LAN, entryUrlWan: WAN,
      identity: identityOf(ADMIN, 1, `${LAN}|${WAN}`), lastUsedAt: 1
    });
    t.eq('account: deployHostOf/accountLevelOf 不受每地址认证影响', [
      AS.deployHostOf(withAuth) === AS.deployHostOf(noAuth), AS.accountLevelOf(withAuth), AS.accountLevelOf(noAuth)
    ], [true, 1, 1]);
    t.eq('account: 列表排序/显示（label/最近使用）不受认证影响', [
      withAuth.label, withAuth.lastUsedAt, AS.deployHostOf(withAuth)
    ], ['admin', 1, AS.deployHostOf(noAuth)]);
  }

  // ══════════════════════════════════════════════════════════════════════
  // 7. 源码接线 / i18n / scope 恒等 / 无 L3
  // ══════════════════════════════════════════════════════════════════════
  const csSrc = connFamilySrc();
  const scopeSrc = src('services/AccountScope.ets');
  const cfgASrc = src('services/local/config/cfgAddress.ets');
  const cfgHSrc = src('services/local/config/cfgHandlers.ets');
  const atCfgSrc = src('services/AtConfig.ets');
  const formSrc = src('services/settings/settingsForm.ets');
  const textSrc = src('services/settings/settingsText.ets');
  const spSrc = src('pages/SettingsPage.ets');
  const acctPageSrc = src('pages/AccountCenterPage.ets'); // 入口鉴权表单宿主迁整页
  const entrySecSrc = src('components/settings/SettingsAddressSections.ets');
  const slotViewSrc = src('components/settings/AddrSlotView.ets');
  const centerSrc = src('components/account/AccountCenter.ets');
  const addPageSrc = src('pages/AccountAddPage.ets');   // 添加账号 6 槽表单宿主 = 独立整页
  const acctSrc = acctFamilySrc();
  const acctAddrSrc = src('services/settings/accountAddr.ets');
  const importSrc = src('services/local/config/cfgImportExport.ets');

  t.hasAll('接线: ConnectionStore 入口鉴权模型/wire/派生/vault/导入', csSrc, [
    'entryAuthLan: AtAddressAuth | null;', 'entryAuthWan: AtAddressAuth | null;',
    'deriveEntryAddressesDualWithAuth', 'parseAddressAuth', 'entryAuthToWire',
    "'entry_auth_lan'", "'entry_auth_wan'", "'addr:entry:lan'", "'addr:entry:wan'",
    'ENTRY_AUTH_WIRE_KEYS', 'ENTRY_AUTH_KINDS', "'entry_auth_lan', 'entry_auth_wan'",
    'entryAuthLan: parseAddressAuth', 'rec[\'entry_auth_lan\'] = lanAuth'
  ]);
  t.hasAll('接线: cfgAddress 入口鉴权合并/缺口/configView 脱敏', cfgASrc, [
    'mergeEntryAuth', 'entryAuthGapMessage', 'entryAuthView',
    "out['entry_auth_lan'] = entryAuthView(c.entryAuthLan)", "out['entry_auth_wan'] = entryAuthView(c.entryAuthWan)"
  ]);
  t.hasAll('接线: cfgHandlers PUT 入口鉴权意图/缺口/清空/派生带 auth', cfgHSrc, [
    "inRec['entry_auth_lan']", "inRec['entry_auth_wan']", 'mergeEntryAuth(base.entryAuthLan',
    // 入口标签/缺口文案迁 i18n（base(zh) 值逐字同迁移前字面量）
    "entryAuthGapMessage(t($r('app.string.at_cfg_entry_lan_label'))", "entryAuthGapMessage(t($r('app.string.at_cfg_entry_wan_label'))",
    'deriveEntryAddressesDualWithAuth(merged.entryUrl, merged.entryUrlWan,', 'merged.entryAuthLan = null',
    'entryAuthSelected', "$r('app.string.at_cfg_gap_entry_lan_auth_no_addr')"
  ]);
  t.hasAll('接线: AtConfig 入口鉴权回填草稿/buildAuthObj 共享', atCfgSrc, [
    'entryAuthLan: AddrAuthDraft;', 'entryAuthWan: AddrAuthDraft;',
    "entryAuthLan: authDraftOf(raw['entry_auth_lan'])", "entryAuthWan: authDraftOf(raw['entry_auth_wan'])",
    'export function buildAuthObj'
  ]);
  t.hasAll('接线: 入口鉴权 UI/保存/回填/校验/测试（宿主页 = AccountCenterPage 整页）', entrySecSrc + '\n' + spSrc + '\n' + slotViewSrc + '\n' + acctPageSrc, [
    'lanAuthType', 'wanAuthType', 'onLanAuthType', 'onWanAuthType', 'lanAuthErr', 'wanAuthErr',
    'AddrSlotView({', 'labelWidth: 64', '@State entryAuthLan: FormSlot', '@State entryAuthWan: FormSlot',
    'pickEntryAuthType', 'setEntryAuthField', 'entryAuthErrOf', 'inp.entryAuthLan = this.entryAuthLan',
    'inp.cfgEntryAuthLan', 'syncEntryAuthStoredFlags', 'entryAuthSlotIssueText',
    'this.entryAuthLan, this.entryAuthWan'
  ]);
  t.hasAll('接线: 设置页纯逻辑（回填/保存体/校验/派生带 auth）', formSrc + '\n' + textSrc, [
    'entryAuthOfSlot', 'entryAuthPatchOf', 'entryAuthProblemCodeOf', 'entryAuthIssueTexts',
    'entryAuthSlotIssueText', 'syncEntryAuthStoredFlags', 'deriveEntryAddressesDualWithAuth(entryUrl, entryUrlWan,',
    'entryAuthLan: FormSlot = new FormSlot()', 'cfgEntryAuthLan', '{ \'type\': \'none\' }'
  ]);
  t.hasAll('接线: 添加账号 6 槽（URL+地址鉴权）复用 AddrSlotView + 每槽校验（宿主页 = AccountAddPage 独立整页）', addPageSrc + '\n' + slotViewSrc, [
    'ADD_SLOT_ENTRY_LAN', 'ADD_SLOT_MATRIX_WAN', 'initialAddSlots', 'currentAddPrefill', 'fillSlotAuth',
    'addSlotErrText', 'accountAddrSlotProblemOf', 'pickAddAuthType', 'setAddAuthField', 'authInputOf',
    'setAddSlotUrl', 'addValidateShown', 'out.entryAuthLan = this.authInputOf(this.addSlots[ADD_SLOT_ENTRY_LAN])',
    'out.matrixAuthWan = this.authInputOf(this.addSlots[ADD_SLOT_MATRIX_WAN])', 'AddrSlotView({',
    'accountAddrProblemOf', 'at_settings_auth_label'
  ]);
  t.hasAll('接线: accountAddr 每槽鉴权入参/校验/中文兜底', acctAddrSrc, [
    'AccountAddrAuthInput', 'entryAuthLan?:', 'entryAuthWan?:', 'controllerAuthLan?:', 'matrixAuthWan?:',
    'normAuthInput', 'authPairOf', 'accountAddrSlotProblemOf', 'authProblem(s)',
    'ADDR_ERR_BASIC_PASS', 'ADDR_ERR_BEARER_TOKEN', 'ADDR_ERR_CREDS_NO_URL'
  ]);
  t.hasAll('接线: AccountStore 账号档案/按地址 vault/添加/切换/移除/迁移', acctSrc, [
    'StoredAddrAuth', 'authVersion', 'ACC_ADDR_KEYS', 'entryAuthLan: StoredAddrAuth', 'controllerAuth: StoredAddrAuth[]',
    "accountVaultAlias(scopeId, `addr:${key}`)", 'storedAuthOf', 'authOfStored', 'resolveAddAuth',
    'slotsToAddrsWithAuth', 'authOfSlotSecrets', 'keepAuthFromCur', 'acc.authVersion < 1',
    'connSlotSecret(c, key)', 'accSlotAuth(prev, key)', 'removeSecret(accAddrAlias(acc.scopeId, key))',
    'connSlotSecret(conn, key)', 'authOfSlotSecrets(acc, secrets,', 'deriveEntryAddressesDualWithAuth(plan.lan, plan.wan,'
  ]);
  t.hasAll('接线: 既有按地址鉴权/拨号路径复用（不另造轮子）', src('services/local/AtLocalCore.ets') + '\n' + src('services/local/config/cfgAuth.ets'), [
    'authForUrl', 'headersForUrl', 'matrixHeaders', 'authHeadersOf'
  ]);
  // scope 不受 auth/mode 影响（源码级）：serverKey/connectionAddrScope 只读 URL/地址集
  const serverKeyFn = mustFn(scopeSrc, 'serverKeyOfAddresses');
  const addrSetsFn = mustFn(scopeSrc, 'addressSetsOfProfile');
  const scopeFn = mustFn(csSrc, 'connectionAddrScope');
  t.ok('scope: serverKey/地址集/connectionAddrScope 不读取 auth/addressMode 字段（auth/mode 不改 scope）',
    !/entryAuth|\.auth\b|addressMode/.test(serverKeyFn) && !/entryAuth|\.auth\b|addressMode/.test(addrSetsFn) &&
    !/entryAuth|\.auth\b|addressMode/.test(scopeFn));
  t.hasAll('scope: applyConnectionScopeChange 仍以 connectionScopeKey 变化为唯一重置闸门', scopeSrc + '\n' + csSrc, [
    'if (prevKey === nextKey) {', 'const addrChanged: boolean = connectionAddrScope(prev) !== connectionAddrScope(next);',
    'connectionScopeKey(prev)', 'connectionScopeKey(next)'
  ]);
  // i18n：入口/添加账号 hint 已说明地址鉴权；base/en 同步（既有键，无新增键）
  const baseRaw = JSON.parse(readFileSync(join(ETS, '..', 'resources/base/element/string.json'), 'utf8')).string;
  const enRaw = JSON.parse(readFileSync(join(ETS, '..', 'resources/en/element/string.json'), 'utf8')).string;
  const baseMap = new Map(baseRaw.map((s) => [s.name, s.value]));
  const enMap = new Map(enRaw.map((s) => [s.name, s.value]));
  t.ok('i18n: 设置页入口 hint 说明地址鉴权（base+en）',
    String(baseMap.get('at_settings_entry_hint')).includes('地址鉴权') &&
    String(enMap.get('at_settings_entry_hint')).includes('address auth'));
  t.ok('i18n: 添加账号 hint 说明地址鉴权/认证（base+en）',
    String(baseMap.get('at_accounts_add_hint')).includes('地址鉴权') &&
    String(enMap.get('at_accounts_add_hint')).includes('address auth') &&
    String(baseMap.get('at_accounts_sub')).includes('地址鉴权') &&
    String(enMap.get('at_accounts_sub')).includes('per-address auth'));
  t.ok('i18n: base/en 键集一致（3508）',
    baseRaw.length === enRaw.length && baseRaw.length === 3508);
  t.ok('i18n: 地址鉴权文案复用既有键（auth_label/none/basic/bearer/密码/Token/校验错误码），无缺失',
    ['at_settings_auth_label', 'at_settings_auth_none', 'at_settings_auth_basic', 'at_settings_auth_bearer',
      'at_settings_username_ph', 'at_settings_password_ph', 'at_settings_password_stored_ph',
      'at_settings_token_ph', 'at_settings_token_stored_ph',
      'at_settings_v_err_basic_user', 'at_settings_v_err_basic_pass', 'at_settings_v_err_basic_user_changed',
      'at_settings_v_err_bearer_token', 'at_settings_v_err_creds_no_url'].every((k) => baseMap.has(k) && enMap.has(k)));
  // 无 L3 残留（改动文件）
  const l3Hits = [];
  for (const [name, text] of [['ConnectionStore', csSrc], ['AccountStore', acctSrc], ['AccountCenter', centerSrc],
    ['accountAddr', acctAddrSrc], ['settingsForm', formSrc], ['settingsText', textSrc],
    ['SettingsPage', spSrc], ['cfgHandlers', cfgHSrc], ['cfgAddress', cfgASrc], ['AtConfig', atCfgSrc],
    ['AccountCenterPage', acctPageSrc]]) {
    if (/scopeIsL3|permissionLevel\s*===?\s*3|at_home_identity_l3/.test(text)) {
      l3Hits.push(name);
    }
  }
  t.eq('回归: 改动文件无 L3 残留', l3Hits, []);
  // 旧配置逐字节兼容（含无鉴权单入口/分地址保存体已在 05 覆盖；此处再断言旧 wire 无 entry_auth 键）
  t.ok('回归: 旧单入口/旧分地址 wire 无 entry_auth 键（逐字节兼容）',
    !('entry_auth_lan' in Model.toWire(connOldSingle)) &&
    !('entry_auth_lan' in Model.toWire(mkConn({ matrix: ['http://mx:8080'], controller: ['http://ctl:8080'], userId: '@u:ex' }))));

}
