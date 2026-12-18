/*
 * 请求层作用域隔离源码级行为自测：
 *   1) ConnectionStore.connectionScopeKey（真实源码块）：账号/入口/地址集变化 → 键变化；
 *   2) ConnectionService.doAtRequest（真实源码 + dispatchAtRequest stub）：
 *        - 同 scope 同 path GET 仍去重（并发共享一次拨号）；
 *        - A 在途 → 切 B：B 不复用 A 的在途 Promise，各自拿回自己响应（旧响应不落 B）；
 *        - 显式 headers 不同的同 path GET 不互相复用（/me Authorization、/config/export 门密码）；
 *        - 失败清槽（下一轮重拨）；dropInflightGet 按 path 丢弃所有 scope；clearInflightGets 清空；
 *        - 旧请求迟到不得误删新槽（身份比较）；
 *   3) AtConfig.refreshMyIdentity（真实函数抽取 + stub）：旧 scope 的迟到 /me 响应不得写进新账号
 *      连接、也不得把已登出的旧连接写回；同 scope 仍正常合并；
 *   4) wfFetch.cancelTask（真实源码 + doAtRequest stub）：EOL 终态只发新路由
 *      （POST /api/v1/tasks/{taskId}/cancel，无探测/无旧端点回退）、403/409/404 原样抛出 +
 *      源码负钉（无旧路径 / 无探针符号）；
 *   5) AccountScope 接线源码断言（clearInflightGets 仍被 scope 变更调用；
 *      resetCancelRouteProbe 已移除、不再 import/调用）。
 */
import { src, stripImports, stripTypes, extractFn, makeHolder, writeGenModule } from './lib.mjs';

const CONN_A = {
  entryUrl: '',
  matrixHomeservers: [{ url: 'http://mx.a:8008', auth: null }],
  controllerUrls: [{ url: 'http://ctl.a:18080', auth: null }],
  matrix: { userId: '@alice:example.org', accessToken: 'tok-a', deviceId: 'd-a' }
};
const CONN_A_SAME = JSON.parse(JSON.stringify(CONN_A));
const CONN_A2 = {
  entryUrl: '',
  matrixHomeservers: [{ url: 'http://mx.a:8008', auth: null }],
  controllerUrls: [{ url: 'http://ctl.a:18080', auth: null }],
  matrix: { userId: '@bob:example.org', accessToken: 'tok-a', deviceId: 'd-a' }
};
const CONN_B_SERVER = {
  entryUrl: '',
  matrixHomeservers: [{ url: 'http://mx.b:8008', auth: null }],
  controllerUrls: [{ url: 'http://ctl.b:18080', auth: null }],
  matrix: { userId: '@alice:example.org', accessToken: 'tok-a', deviceId: 'd-a' }
};

async function loadScopeModule() {
  // controllerAddrSignature/connectionAddrScope/connectionScopeKey 迁至
  // services/connection-store/connectionWire.ets（行为逐字节保持）
  const connStore = src('services/connection-store/connectionWire.ets');
  const start = connStore.indexOf('export function controllerAddrSignature');
  const end = connStore.indexOf('// 连接存储 raw → AtConnection');
  if (start < 0 || end <= start) {
    throw new Error('ConnectionStore 作用域纯函数块定位失败');
  }
  const block = connStore.slice(start, end);
  return writeGenModule('scope.mjs', stripTypes(block));
}

async function loadConnectionService() {
  const connSvc = src('services/ConnectionService.ets');
  const code = stripTypes(`
import { connectionScopeKey } from './scope.mjs';
const $r = (k) => k;
const t = (k) => String(k);
const http = {
  RequestMethod: { GET: 'GET', POST: 'POST', PUT: 'PUT', PATCH: 'PATCH', DELETE: 'DELETE' },
  HttpDataType: { STRING: 0, ARRAY_BUFFER: 1 }
};
const dispatchAtRequest = (path, method, body, rawBody, contentType, binary, conn, headers) =>
  globalThis.__AT_DISPATCH(path, method, body, conn, headers);
const classifyError = (e) => (e && e.message) ? e.message : String(e);
const utf8ToBytes = (s) => new TextEncoder().encode(s);
const errMsg = (e) => (e && e.message) ? e.message : String(e);
${stripImports(connSvc)}
`);
  return writeGenModule('connection-service.mjs', code);
}

async function loadWfFetch() {
  const wf = src('services/workflow/wfFetch.ets');
  const jsonUtil = stripTypes(stripImports(src('services/JsonUtil.ets')));
  const code = stripTypes(`
const http = { RequestMethod: { GET: 'GET', POST: 'POST', PUT: 'PUT', PATCH: 'PATCH', DELETE: 'DELETE' } };
const hilog = { info() {}, warn() {}, error() {}, debug() {} };
const doAtRequest = (path, method, body, conn, headers) => globalThis.__WF_DO(path, method, body, conn, headers);
const okOf = (resp) => resp.responseCode >= 200 && resp.responseCode < 300;
const connLabel = () => 'ctl';
const getStorageAcct = () => '';
const tf = (k) => String(k);
const atcKey = (...a) => a.join(':');
const atcGet = async () => null;
const atcSet = async () => {};
const atcIsFresh = () => false;
const atcCountHit = () => 0;
const wfProjectsUpsert = async () => {};
const wfProjectsLoad = async () => [];
const wfEventsUpsert = async () => {};
const isoToMs = () => 0;
const buildWorkflowEvent = () => null;
const taskExecutionOf = () => null;
const projectKeyOf = (p) => (p && (p.project_uid || p.project_id)) || '';
const ownerTeamIdOf = (p) => (p && (p.owner_team_id || p.team_id)) || '';
class AtWfError extends Error {
  constructor(status, detail) {
    super(detail && detail.length > 0 ? detail : 'HTTP ' + status);
    this.name = 'AtWfError';
    this.status = status;
    this.detail = detail;
  }
}
${jsonUtil}
${stripImports(wf)}
`);
  return writeGenModule('wf-fetch.mjs', code);
}

export async function run(t) {
  // ── 1. connectionScopeKey（真实源码块）────────────────────────────────
  const S = await loadScopeModule();
  const kA = S.connectionScopeKey(CONN_A);
  t.eq('scopeKey: 同连接同键', S.connectionScopeKey(CONN_A_SAME), kA);
  t.ok('scopeKey: 切账号 → 键不同', S.connectionScopeKey(CONN_A2) !== kA);
  t.ok('scopeKey: 换服务器 → 键不同', S.connectionScopeKey(CONN_B_SERVER) !== kA);
  t.eq('scopeKey: null → 空串', S.connectionScopeKey(null), '');
  t.ok('scopeKey: 键含 userId 与地址集', kA.includes('@alice:example.org') && kA.includes('http://ctl.a:18080'));
  t.notHas('ConnectionService: 不再只按 path 建 in-flight 键', src('services/ConnectionService.ets'),
    'inflightGets.get(path)');
  t.hasAll('ConnectionService: 去重键含 connectionScopeKey + headers 指纹 + path', src('services/ConnectionService.ets'), [
    'connectionScopeKey(conn)',
    'inflightKeyOf(path, conn, headers)',
    'headerFingerprintOf(headers)',
    'INFLIGHT_SEP'
  ]);

  // ── 2. doAtRequest in-flight 去重行为（真实源码 + dispatch stub）────────
  const svc = await loadConnectionService();
  const dispatched = [];
  let dispatchImpl = null;
  globalThis.__AT_DISPATCH = (path, method, body, conn, headers) => {
    dispatched.push({ path, method, body, user: conn.matrix.userId, headers });
    return dispatchImpl(path, method, body, conn, headers);
  };
  const respOf = (text) => ({ responseCode: 200, result: text, contentType: 'application/json', etag: '' });
  const pending = () => {
    let resolve;
    let reject;
    const p = new Promise((res, rej) => { resolve = res; reject = rej; });
    return { p, resolve, reject };
  };
  const reset = () => {
    dispatched.length = 0;
    svc.clearInflightGets();
  };

  // 2.1 同 scope 同 path 去重：并发共享一次拨号
  reset();
  {
    const d = pending();
    dispatchImpl = () => d.p;
    const p1 = svc.doAtRequest('/teams/sync?force=true', 'GET', null, CONN_A);
    const p2 = svc.doAtRequest('/teams/sync?force=true', 'GET', null, CONN_A_SAME);
    t.eq('inflight: 同 scope 同 path 并发 → 只拨号一次', dispatched.length, 1);
    d.resolve(respOf('{"rooms":[1]}'));
    const [r1, r2] = await Promise.all([p1, p2]);
    t.eq('inflight: 两个调用方拿到同一响应', [r1.result, r2.result], ['{"rooms":[1]}', '{"rooms":[1]}']);
    // 槽已清：下一轮重新拨号
    dispatchImpl = async () => respOf('{"rooms":[2]}');
    const r3 = await svc.doAtRequest('/teams/sync?force=true', 'GET', null, CONN_A);
    t.eq('inflight: 完成后槽已清（下一轮重拨）', [dispatched.length, r3.result], [2, '{"rooms":[2]}']);
  }

  // 2.2 A 在途 → 切 B：B 不复用 A 的在途 GET（旧响应不落 B）
  reset();
  {
    const dA = pending();
    const dB = pending();
    dispatchImpl = (path, method, body, conn) => (conn.matrix.userId === '@alice:example.org' ? dA.p : dB.p);
    const pA = svc.doAtRequest('/workflow/events', 'GET', null, CONN_A);
    const pB = svc.doAtRequest('/workflow/events', 'GET', null, CONN_A2);
    t.eq('cross-scope: 切账号后同 path 各自拨号（A/B 两条在途）', dispatched.length, 2);
    t.eq('cross-scope: 第二次拨号用的是 B 的 conn', dispatched[1].user, '@bob:example.org');
    // B 先返回（B 的新代际接受自己的响应）
    dB.resolve(respOf('{"events":["B"]}'));
    const rB = await pB;
    t.eq('cross-scope: B 拿到 B 自己的响应', rB.result, '{"events":["B"]}');
    // A 的旧请求随后才返回；它只能回给 A 的旧调用方，B 不受影响
    dA.resolve(respOf('{"events":["A"]}'));
    const rA = await pA;
    t.eq('cross-scope: A 迟到响应回给 A（旧代际门自行丢弃）', rA.result, '{"events":["A"]}');
    t.eq('cross-scope: B 的响应从未被 A 覆盖', rB.result, '{"events":["B"]}');
    // 换服务器（同 userId 不同 controller 地址）同样隔离
    reset();
    const dA2 = pending();
    const dS = pending();
    dispatchImpl = (path, method, body, conn) => (conn.controllerUrls[0].url.includes('ctl.a') ? dA2.p : dS.p);
    const pA2 = svc.doAtRequest('/projects-workflow', 'GET', null, CONN_A);
    const pS = svc.doAtRequest('/projects-workflow', 'GET', null, CONN_B_SERVER);
    t.eq('cross-server: 换服务器同 path 各自拨号', dispatched.length, 2);
    dS.resolve(respOf('{"projects":["new"]}'));
    dA2.resolve(respOf('{"projects":["old"]}'));
    t.eq('cross-server: 新服务器拿到新响应', (await pS).result, '{"projects":["new"]}');
    t.eq('cross-server: 旧服务器迟到响应不落新服务器', (await pA2).result, '{"projects":["old"]}');
  }

  // 2.3 显式 headers 参与去重键（/me Authorization、/config/export 门密码）
  reset();
  {
    const calls = [];
    dispatchImpl = async (path, method, body, conn, headers) => {
      calls.push({ auth: headers && headers['Authorization'] });
      return respOf(`{"who":"${headers && headers['Authorization']}"}`);
    };
    const hA = { Authorization: 'Bearer tok-A' };
    const hB = { Authorization: 'Bearer tok-B' };
    const [m1, m2, m3] = await Promise.all([
      svc.doAtRequest('/controller/api/v1/me', 'GET', null, CONN_A, hA),
      svc.doAtRequest('/controller/api/v1/me', 'GET', null, CONN_A, hB),
      svc.doAtRequest('/controller/api/v1/me', 'GET', null, CONN_A, { Authorization: 'Bearer tok-A' })
    ]);
    t.eq('headers: 同 path 不同 Authorization → 不互相复用', calls.length, 2);
    t.eq('headers: 同 path 同 Authorization → 仍去重', [m1.result, m3.result], ['{"who":"Bearer tok-A"}', '{"who":"Bearer tok-A"}']);
    t.eq('headers: 不同 Authorization 各拿各的', m2.result, '{"who":"Bearer tok-B"}');
  }

  // 2.4 失败清槽：失败后可重试（下一次重新拨号）
  reset();
  {
    let n = 0;
    dispatchImpl = async () => {
      n++;
      if (n === 1) {
        throw new Error('network down');
      }
      return respOf('{"ok":true}');
    };
    let err = null;
    try {
      await svc.doAtRequest('/auth-status', 'GET', null, CONN_A);
    } catch (e) {
      err = e;
    }
    t.ok('failure: 首次失败抛 AtRequestError', err !== null && err.name === 'AtRequestError');
    const r = await svc.doAtRequest('/auth-status', 'GET', null, CONN_A);
    t.eq('failure: 失败清槽后重试成功（重拨）', [n, r.result], [2, '{"ok":true}']);
  }

  // 2.5 dropInflightGet 按 path 丢全部 scope；同 path 新槽不被旧请求晚到误删
  reset();
  {
    const d1 = pending();
    const d2 = pending();
    const dOther = pending();
    let n = 0;
    dispatchImpl = (path) => {
      n++;
      if (path === '/files/a') {
        return n <= 2 ? (n === 1 ? d1.p : d2.p) : Promise.resolve(respOf('{"files":"retry"}'));
      }
      return dOther.p;
    };
    const pOld = svc.doAtRequest('/files/a', 'GET', null, CONN_A);
    const pNew = svc.doAtRequest('/files/a', 'GET', null, CONN_A2);
    const pOther = svc.doAtRequest('/quota', 'GET', null, CONN_A);
    t.eq('drop: 初始 3 条在途（2 scope 的 /files/a + 1 条 /quota）', n, 3);
    svc.dropInflightGet('/files/a');
    const pRetryA = svc.doAtRequest('/files/a', 'GET', null, CONN_A);
    const pRetryB = svc.doAtRequest('/files/a', 'GET', null, CONN_A2);
    t.eq('drop: dropInflightGet 后重试会重新拨号（两 scope 各一条）', n, 5);
    // 其它 path 的在途槽不受影响：/quota 仍复用原 Promise（不再拨号）
    const nBeforeQuota = n;
    const pQuota2 = svc.doAtRequest('/quota', 'GET', null, CONN_A);
    t.eq('drop: 其它 path 在途槽不受影响（/quota 仍复用）', n, nBeforeQuota);
    // 旧请求晚到：不得删掉重试后的新槽（身份比较）
    d1.resolve(respOf('{"files":"old"}'));
    d2.resolve(respOf('{"files":"old2"}'));
    await Promise.all([pOld, pNew]);
    const nBeforeExtra = n;
    const pQuota3 = svc.doAtRequest('/quota', 'GET', null, CONN_A);
    t.eq('drop: 旧请求 finally 不误删新槽', [n, nBeforeExtra], [nBeforeExtra, nBeforeExtra]);
    dOther.resolve(respOf('{"quota":1}'));
    const quotaResults = await Promise.all([pOther, pQuota2, pQuota3]);
    t.eq('drop: 重试结果正常 + /quota 共享结果', [(await pRetryA).result, (await pRetryB).result, quotaResults[2].result], ['{"files":"retry"}', '{"files":"retry"}', '{"quota":1}']);
  }

  // 2.6 clearInflightGets：清空后重拨；旧请求晚到不误删新槽
  reset();
  {
    const dOld = pending();
    const dNew = pending();
    let n = 0;
    dispatchImpl = () => {
      n++;
      return n === 1 ? dOld.p : dNew.p;
    };
    const p1 = svc.doAtRequest('/config', 'GET', null, CONN_A);
    svc.clearInflightGets();
    const p2 = svc.doAtRequest('/config', 'GET', null, CONN_A);
    t.eq('clear: 清空后同 scope 重拨（旧槽作废）', n, 2);
    dOld.resolve(respOf('{"cfg":"old"}'));
    await p1;
    // 旧 Promise 的 finally 执行后，新槽仍在：第三次调用应复用 p2（不再拨号）
    const p3 = svc.doAtRequest('/config', 'GET', null, CONN_A);
    t.eq('clear: 旧请求 finally 不误删新槽（仍复用新请求）', n, 2);
    dNew.resolve(respOf('{"cfg":"new"}'));
    t.eq('clear: 新请求结果正确', [(await p2).result, (await p3).result], ['{"cfg":"new"}', '{"cfg":"new"}']);
  }

  // ── 3. AtConfig.refreshMyIdentity：旧 scope /me 迟到响应不落新账号 ──────
  const atConfigSrc = src('services/AtConfig.ets');
  // controllerAddrSignature 迁至 connection-store/connectionWire.ets
  const connStoreSrc = src('services/connection-store/connectionWire.ets');
  const ctrlSigFn = extractFn(connStoreSrc, 'controllerAddrSignature');
  const refreshFnCode = [
    ctrlSigFn,
    extractFn(atConfigSrc, 'sameStrList'),
    extractFn(atConfigSrc, 'sameIdentityProfile'),
    extractFn(atConfigSrc, 'meFor'),
    extractFn(atConfigSrc, 'refreshMyIdentity'),
    'return { refreshMyIdentity };'
  ].join('\n');
  t.hasAll('AtConfig: refreshMyIdentity 有 scope 守卫（丢旧 scope / 登出后迟到 /me）', atConfigSrc, [
    'connectionScopeKey(fresh) !== connectionScopeKey(conn)',
    'if (!freshReadable || fresh === null ||',
    '// 只有「当前磁盘连接仍是发起 /me 时的同一连接作用域'
  ]);
  const emptyId = () => ({
    state: 'none', name: '', permissionLevel: 0, hasPermissionLevel: false,
    accessibleTeams: [], accessibleWorkers: [], capabilities: [],
    userId: '', controllerSignature: '', error: '', resolvedAtMs: 0
  });
  const emptyConn = () => ({
    version: 2, matrixHomeservers: [], controllerUrls: [], controllerToken: '',
    adminUsername: '', adminPassword: '', gatewayAdminUrls: [], consoleSession: '',
    sglangEnabled: false, sglangUrls: [], addressMode: 'auto', entryUrl: '',
    matrix: { userId: '', accessToken: '', deviceId: '' }, identity: emptyId(),
    extraKeys: {}, configRev: '', configSavedAt: 0, configSavedAtMs: 0
  });
  const mkConn = (user, ctl, identity) => {
    const c = emptyConn();
    c.matrix = { userId: user, accessToken: 'tok', deviceId: 'd' };
    c.controllerUrls = [{ url: ctl, auth: null }];
    c.identity = identity || emptyId();
    return c;
  };
  const meOf = (user, name, level) => ({
    state: 'ok', name, permissionLevel: level, hasPermissionLevel: true,
    accessibleTeams: ['t1'], accessibleWorkers: [], capabilities: [],
    userId: user, controllerSignature: '', error: '', resolvedAtMs: 1
  });
  async function runRefresh(ctxRef, fetchImpl) {
    const state = { disk: null, saves: [] };
    const deps = {
      connectionScopeKey: S.connectionScopeKey,
      emptyMyIdentity: emptyId,
      emptyConnection: emptyConn,
      getCoreContext: () => ({ filesDir: '/files' }),
      loadConnection: async () => (state.disk === null ? null : JSON.parse(JSON.stringify(state.disk))),
      fetchMyIdentity: fetchImpl,
      saveConnection: async (_ctx, conn) => {
        state.saves.push(JSON.parse(JSON.stringify(conn)));
        state.disk = JSON.parse(JSON.stringify(conn));
      },
      t: (k) => String(k),
      $r: (k) => k,
      hilog: { warn() {}, info() {}, error() {} }
    };
    const api = makeHolder(Object.keys(deps), `const IDENT_LOG_DOMAIN = 0;\nconst IDENT_LOG_TAG = 'atIdentity';\n${refreshFnCode}`)(...Object.values(deps));
    return { api, state };
  }
  // 3.1 旧 scope 的 /me 迟到（期间切到 B）→ 不写 B 的连接
  {
    const ctxRef = { disk: null };
    const connA = mkConn('@alice:example.org', 'http://ctl.a:18080');
    const connB = mkConn('@bob:example.org', 'http://ctl.a:18080');
    let resolveMe;
    const meP = new Promise((r) => { resolveMe = r; });
    const { api, state } = await runRefresh(ctxRef, () => meP);
    state.disk = connA;
    const p = api.refreshMyIdentity();
    await new Promise((r) => setTimeout(r, 5));
    state.disk = connB; // 期间切到 B
    resolveMe(meOf('@alice:example.org', 'alice', 1));
    const me = await p;
    t.eq('me-race: 旧 scope 响应仍返回给旧调用方', [me.userId, me.name], ['@alice:example.org', 'alice']);
    t.eq('me-race: 旧 scope 响应不写进新账号（不 save）', state.saves.length, 0);
    t.eq('me-race: B 连接 identity 未被 A 覆盖', state.disk.identity.state, 'none');
    t.eq('me-race: B 连接未被改写', state.disk.matrix.userId, '@bob:example.org');
  }
  // 3.2 同 scope：正常合并落盘
  {
    const ctxRef = { disk: null };
    const connA = mkConn('@alice:example.org', 'http://ctl.a:18080');
    const { api, state } = await runRefresh(ctxRef, async () => meOf('@alice:example.org', 'alice', 1));
    state.disk = connA;
    const me = await api.refreshMyIdentity();
    t.eq('me-same: 同 scope 正常返回', [me.state, me.name], ['ok', 'alice']);
    t.eq('me-same: 同 scope 合并落盘一次', [state.saves.length, state.saves[0].identity.name], [1, 'alice']);
    t.eq('me-same: 落盘后磁盘连接属主仍是 A', state.disk.matrix.userId, '@alice:example.org');
    // 再跑一次同样结果：不重复落盘（避免 rev 抖动）
    const me2 = await api.refreshMyIdentity();
    t.eq('me-same: 等价身份不重复落盘', [me2.name, state.saves.length], ['alice', 1]);
  }
  // 3.3 期间登出（磁盘连接被清）→ 旧 /me 不得把旧连接写回
  {
    const ctxRef = { disk: null };
    let resolveMe;
    const meP = new Promise((r) => { resolveMe = r; });
    const { api, state } = await runRefresh(ctxRef, () => meP);
    state.disk = mkConn('@alice:example.org', 'http://ctl.a:18080');
    const p = api.refreshMyIdentity();
    await new Promise((r) => setTimeout(r, 5));
    state.disk = null; // 登出
    resolveMe(meOf('@alice:example.org', 'alice', 1));
    await p;
    t.eq('me-logout: 登出后迟到 /me 不写回（不 save）', state.saves.length, 0);
    t.eq('me-logout: 磁盘保持未连接', state.disk, null);
  }

  // ── 4. wfFetch.cancelTask：EOL 终态只发新路由 + 源码负钉 ─────────────────
  const wf = await loadWfFetch();
  const wfCalls = [];
  let newRouteStatus = 'ok';
  globalThis.__WF_DO = async (path, method, body, conn) => {
    wfCalls.push({ path, method, body, user: conn.matrix.userId, ctl: conn.controllerUrls[0].url });
    const isNew = /\/controller\/api\/v1\/tasks\/[^/]+\/cancel$/.test(path);
    if (!isNew) {
      // 旧路由绝不应被拨（EOL 终态）；若被拨到这里，断言会因 path 不符而失败
      return { responseCode: 404, result: '{"detail":"old route must not be dialed"}', contentType: 'application/json' };
    }
    if (newRouteStatus === 'ok') {
      return { responseCode: 200, result: '{"ok":true,"route":"new"}', contentType: 'application/json' };
    }
    return { responseCode: Number(newRouteStatus), result: `{"detail":"status ${newRouteStatus}"}`, contentType: 'application/json' };
  };
  const wfConn = (user, ctl) => ({ matrix: { userId: user, accessToken: 't', deviceId: 'd' }, entryUrl: '', matrixHomeservers: [{ url: ctl, auth: null }], controllerUrls: [{ url: ctl, auth: null }] });
  const A = wfConn('@alice:example.org', 'http://ctl.a:18080');
  const B = wfConn('@bob:example.org', 'http://ctl.new:18080');
  const resetWf = (status) => {
    wfCalls.length = 0;
    newRouteStatus = status || 'ok';
  };
  const rejectStatus = async (p) => {
    try {
      await p;
      return -1;
    } catch (e) {
      return e.status;
    }
  };

  // 4.1 新路由直发：path/method/body 精确 + 只拨一次 + 切号后仍直发（无探针状态）
  resetWf();
  {
    const r1 = await wf.cancelTask(A, 'task1', 'why');
    t.eq('cancel-eol: 新路由发送成功', [r1.route, wfCalls.length], ['new', 1]);
    t.eq('cancel-eol: path = /tasks/{id}/cancel（无 runId 参数）', wfCalls[0].path, '/controller/api/v1/tasks/task1/cancel');
    t.eq('cancel-eol: method = POST', wfCalls[0].method, 'POST');
    t.hasAll('cancel-eol: body 透传 reason', wfCalls[0].body, ['"reason":"why"']);
    await wf.cancelTask(B, 'task2', '');
    t.eq('cancel-eol: 切账号后仍直发新路由（无探测/无缓存态）', [wfCalls.length, wfCalls[1].path.includes('/tasks/task2/cancel')], [2, true]);
  }
  // 4.2 新路由 403/409/404 → 原样抛出、只拨一次、无回退路由
  resetWf('403');
  {
    const st = await rejectStatus(wf.cancelTask(A, 'task1', ''));
    t.eq('cancel-eol: 新路由 403 原样抛（不回退旧路由）', [st, wfCalls.length, wfCalls[0].path.includes('/tasks/task1/cancel')], [403, 1, true]);
  }
  resetWf('409');
  {
    const st = await rejectStatus(wf.cancelTask(A, 'task1', ''));
    t.eq('cancel-eol: 新路由 409 原样抛', [st, wfCalls.length], [409, 1]);
  }
  resetWf('404');
  {
    const st = await rejectStatus(wf.cancelTask(A, 'task1', ''));
    t.eq('cancel-eol: 新路由 404 原样抛（EOL 终态不回退旧路由）', [st, wfCalls.length], [404, 1]);
  }
  // 4.3 源码负钉：wfFetch 无旧端点路径 / 无探针符号 / 新签名
  {
    const wfSrc = src('services/workflow/wfFetch.ets');
    t.notHas('wfFetch-eol: 源码无旧取消端点回退路径', wfSrc,
      '/projects/${encodeURIComponent(runId)}/tasks/${encodeURIComponent(taskId)}/cancel');
    t.notHas('wfFetch-eol: 无探针符号残留（cancelRouteProbe 族）', wfSrc, 'cancelRouteProbe');
    t.notHas('wfFetch-eol: 不再 import connectionScopeKey（探针机制移除）', wfSrc, 'connectionScopeKey');
    t.hasAll('wfFetch-eol: cancelTask 新签名（无 runId）+ 新路由直发', wfSrc, [
      'export async function cancelTask(conn: AtConnection, taskId: string,',
      '/controller/api/v1/tasks/${encodeURIComponent(taskId)}/cancel'
    ]);
  }

  // ── 5. AccountScope 接线 / 源码级不变量 ────────────────────────────────
  const scopeSrc = src('services/AccountScope.ets');
  t.hasAll('AccountScope: scope 变更仍调 clearInflightGets', scopeSrc, [
    "import { clearInflightGets } from './ConnectionService';",
    'clearInflightGets();'
  ]);
  t.notHas('AccountScope-eol: 不再 import/调用 resetCancelRouteProbe', scopeSrc, 'resetCancelRouteProbe');
  const acctBody = extractFn(scopeSrc, 'applyConnectionScopeChange');
  t.ok('AccountScope: clearInflightGets 位于 scope 变更函数体内（scope 未变早退之后）', acctBody.includes('clearInflightGets();') &&
    acctBody.indexOf('prevKey === nextKey') >= 0 &&
    acctBody.indexOf('clearInflightGets();') > acctBody.indexOf('prevKey === nextKey'));
  t.hasAll('ConnectionService: 导出 clearInflightGets；dropInflightGet 按 path 后缀匹配', src('services/ConnectionService.ets'), [
    'export function clearInflightGets(): void',
    'export function dropInflightGet(path: string): void',
    'key.endsWith(suffix)'
  ]);
  t.notHas('wfFetch-eol: 不再导出 resetCancelRouteProbe', src('services/workflow/wfFetch.ets'), 'export function resetCancelRouteProbe');
}
