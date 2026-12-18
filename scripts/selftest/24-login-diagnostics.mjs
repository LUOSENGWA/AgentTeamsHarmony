/*
 * 登录诊断不变量（对齐工作台插件 entry_auth.login_admin / probe_me 的登录分支口径）：
 *   429 限流：retry_after_ms → 秒（floor/1000+1）+ 文案「约 N 秒后可重试」/「请稍后再试」
 *   登录 401/403 归因：探公开 GET {hs}/_matrix/client/versions（同槽鉴权头）——
 *      401/403 = 网关/地址层鉴权被拒（按 basic/bearer/服务自身认证给文案）；否则账密错
 *   me 401 三分：网关认证 / 每槽地址鉴权覆盖 Authorization / Matrix 身份被拒绝
 *   verify-controller 探 GET /api/v1/audit（admin-only；L2 也 200 的 /teams 不再使用）
 *      400 = 非管理员 / 401·403 = 凭据被拒 / 404·5xx = 无法验证（≠ 无效）
 *   共享登录：设置页 /login 与添加账号 loginMatrix 同一实现（matrixPasswordLogin）：
 *      有序地址 failover；401/403/429 确定性失败不换地址；5xx/网络换下一地址；
 *      响应坏 JSON / 缺字段定论；成功返回 userId/accessToken/deviceId
 *   i18n 11 新键（at_login_err_*）base/en 逐字 + 占位符配对
 * 行为级断言：stripTypes + 依赖注入真实执行 services/local/AtLoginDiag.ets（同套件 22 口径）。
 */
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { src, ETS, stripTypes, writeGenModule, installI18nStub } from './lib.mjs';

const IMPORT_RE = /^import\s*\{([\s\S]*?)\}\s*from\s*'([^']+)';\s*$/gm;

function replaceImports(code) {
  return code.replace(IMPORT_RE, (_m, names, path) => {
    const list = names.split(',').map((s) => s.trim()).filter(Boolean).map((n) => {
      const p = n.split(/\s+as\s+/);
      return p.length === 2 ? `${p[0]}: ${p[1]}` : p[0];
    });
    return `const { ${list.join(', ')} } = __deps[${JSON.stringify(path)}];`;
  });
}

let loadSeq = 0;

// 加载 AtLoginDiag（实时行为）：httpOnce / orderedAddresses / headersForUrl / baseUrlOf /
// classifyError / markWorking 走注入桩；JsonUtil 真实加载；I18n 用全局 base 值桩。
async function loadLoginDiag(stub) {
  const seq = loadSeq++;
  const jsonUtil = await writeGenModule('ld-jsonutil.mjs', stripTypes(src('services/JsonUtil.ets')));
  const code = 'const __deps = globalThis.__ldDeps;\n'
    + stripTypes(replaceImports(src('services/local/AtLoginDiag.ets')));
  globalThis.__ldDeps = {
    '@kit.NetworkKit': { http: { RequestMethod: { GET: 'GET', POST: 'POST' } } },
    '../ConnectionStore': {},
    './AtLocalCore': {
      httpOnce: stub.httpOnce,
      baseUrlOf: (a) => (typeof a === 'string' ? a : a.url).replace(/\/+$/, ''),
      classifyError: (e) => String(e && e.message ? e.message : e),
      headersForUrl: stub.headersForUrl,
      orderedAddresses: stub.orderedAddresses,
      markWorking: stub.markWorking
    },
    '../I18n': { t: globalThis.t, tf: globalThis.tf },
    '../JsonUtil': {
      objOf: jsonUtil.objOf, strOf: jsonUtil.strOf, numOf: jsonUtil.numOf,
      boolOf: jsonUtil.boolOf, arrOf: jsonUtil.arrOf, strArrOf: jsonUtil.strArrOf
    }
  };
  try {
    return await writeGenModule(`ld-atlogin-${seq}.mjs`, code);
  } finally {
    globalThis.__ldDeps = undefined;
  }
}

const HS = (url, auth = null) => ({ url, auth });
const AUTH_BASIC = { type: 'basic', username: 'gate', secret: 'pw' };
const AUTH_BEARER = { type: 'bearer', username: '', secret: 'key' };

function baseMap() {
  const doc = JSON.parse(readFileSync(join(ETS, '..', 'resources/base/element/string.json'), 'utf8'));
  return new Map(doc.string.map((s) => [s.name, s.value]));
}
function enMap() {
  const doc = JSON.parse(readFileSync(join(ETS, '..', 'resources/en/element/string.json'), 'utf8'));
  return new Map(doc.string.map((s) => [s.name, s.value]));
}

export async function run(t) {
  installI18nStub();
  const bm = baseMap();
  const em = enMap();
  const B = (k) => String(bm.get(k));
  const E = (k) => String(em.get(k));

  // ── i18n 11 新键：base/en 逐字 + 占位符配对 ────────────────
  const NEW_KEYS = [
    ['at_login_err_rate_limited', 'Matrix 登录被限流（HTTP 429）%s——这是 Matrix homeserver 的密码登录限流（连续尝试/失败过多），不是账号密码错误',
      'Matrix login is rate limited (HTTP 429)%s — this is the Matrix homeserver\'s password-login rate limit (too many attempts/failures), not a wrong account or password'],
    ['at_login_err_rate_retry', '，约 %d 秒后可重试', ', retry in about %d s'],
    ['at_login_err_rate_later', '，请稍后再试', ', please try again later'],
    ['at_login_err_gw_basic', '入口网关认证被拒（%s）：该槽的 Basic 认证凭据无效——请检查该槽的认证方式/用户名密码（不是 Matrix 账号密码问题）',
      'Entry gateway auth rejected (%s): the Basic credentials for this slot are invalid — check the slot\'s auth type/username/password (this is not a Matrix account/password problem)'],
    ['at_login_err_gw_bearer', '入口网关认证被拒（%s）：该槽的 API Key 无效——请检查该槽的认证方式/令牌（不是 Matrix 账号密码问题）',
      'Entry gateway auth rejected (%s): the API key for this slot is invalid — check the slot\'s auth type/token (this is not a Matrix account/password problem)'],
    ['at_login_err_gw_none', '入口地址要求网关认证（%s）：该槽的认证方式是「服务自身认证」——请选择 Basic 认证/API Key 并填写凭据（不是 Matrix 账号密码问题）',
      'The entry address requires gateway auth (%s): this slot uses service-native auth — choose Basic auth/API key and fill in the credentials (this is not a Matrix account/password problem)'],
    ['at_login_err_bad_creds', 'Matrix 账号或密码不正确', 'Incorrect Matrix account or password'],
    ['at_login_err_me_slot_override',
      '入口地址的每槽认证覆盖了 Authorization，Controller 收不到 Matrix Bearer（/api/v1/me 401）——该地址的网关认证与 Controller Bearer 不能同用一条 Authorization 头：请让该部署的 /api 路由透传 Authorization（不要用 Basic 拦 /api），或取消该槽的地址认证；Matrix 登录本身不受影响',
      'Per-slot auth on the entry overrides Authorization, so the Controller never receives the Matrix Bearer (/api/v1/me returned 401) — gateway auth and the Controller Bearer cannot share one Authorization header: let the deployment\'s /api route pass Authorization through (do not gate /api with Basic), or remove the slot\'s address auth; Matrix login itself is unaffected'],
    ['at_login_err_me_rejected', 'Matrix 身份被 Controller 拒绝（401）', 'Matrix identity rejected by the Controller (401)'],
    ['at_login_err_vctl_not_admin', '该凭据不是管理员（HTTP %d）——管理员接口 GET /api/v1/audit 拒绝了它（只读/L2 账号的 token 不能当管理员 token）',
      'This credential is not an administrator (HTTP %d) — the admin-only endpoint GET /api/v1/audit rejected it (a read-only/L2 account token cannot serve as an admin token)'],
    ['at_login_err_vctl_unverified', '无法验证（HTTP %d：Controller 未提供 /api/v1/audit 端点，或审计后端不可用）——不等于凭据无效',
      'Verification unavailable (HTTP %d: the Controller has no /api/v1/audit endpoint, or the audit backend is unavailable) — this does not mean the credential is invalid']
  ];
  t.eq('i18n: 11 新键在 base 逐字一致', NEW_KEYS.map(([k]) => bm.has(k) && bm.get(k) === NEW_KEYS.find((x) => x[0] === k)[1]), NEW_KEYS.map(() => true));
  t.eq('i18n: 11 新键在 en 逐字一致', NEW_KEYS.map(([k]) => em.has(k) && em.get(k) === NEW_KEYS.find((x) => x[0] === k)[2]), NEW_KEYS.map(() => true));
  const ph = (s) => (String(s).match(/%[sd]/g) || []).join(',');
  t.ok('i18n: 11 新键占位符序列 base==en 且 en 无 CJK',
    NEW_KEYS.every(([k, b, e]) => ph(b) === ph(e) && !/[\u4e00-\u9fff]/.test(e)));
  t.ok('i18n: 键数 = 3508（3487 + 登录诊断 11 键 + 同步目录 6 键 + 开源许可 4 键）',
    bm.size === 3508 && em.size === 3508);

  // ── retryAfterSecondsOf 真执行 ────────────────────────────
  {
    const stub = { httpOnce: async () => ({ code: 200 }), headersForUrl: () => ({}), orderedAddresses: () => [], markWorking: () => {} };
    const mod = await loadLoginDiag(stub);
    t.eq('retry_after_ms=25000 → 26 秒（floor(ms/1000)+1）', mod.retryAfterSecondsOf('{"retry_after_ms":25000}'), 26);
    t.eq('retry_after_ms=999 → 1 秒', mod.retryAfterSecondsOf('{"retry_after_ms":999}'), 1);
    t.eq('retry_after（秒）兜底 → 30', mod.retryAfterSecondsOf('{"retry_after":30}'), 30);
    t.eq('无字段 → 0', mod.retryAfterSecondsOf('{}'), 0);
    t.eq('非 JSON → 0', mod.retryAfterSecondsOf('not-json'), 0);
    t.eq('数组 JSON → 0', mod.retryAfterSecondsOf('[1,2]'), 0);

    // 网关鉴权文案按槽类型选（真实函数）
    t.eq('网关鉴权文案: basic → gw_basic（含 base）',
      mod.gatewayAuthErrorText('http://entry:18080', AUTH_BASIC), B('at_login_err_gw_basic').replace('%s', 'http://entry:18080'));
    t.eq('网关鉴权文案: bearer → gw_bearer',
      mod.gatewayAuthErrorText('http://entry:18080', AUTH_BEARER), B('at_login_err_gw_bearer').replace('%s', 'http://entry:18080'));
    t.eq('网关鉴权文案: null → gw_none',
      mod.gatewayAuthErrorText('http://entry:18080', null), B('at_login_err_gw_none').replace('%s', 'http://entry:18080'));
  }

  // ── 登录 401/403 分类（真执行：classifyMatrixLoginFailure） ──
  {
    let versionsCode = 200;
    const calls = [];
    const stub = {
      httpOnce: async (opts) => { calls.push(opts.url); return { code: versionsCode }; },
      headersForUrl: () => ({ Authorization: 'Basic x' }),
      orderedAddresses: () => [],
      markWorking: () => {}
    };
    const mod = await loadLoginDiag(stub);
    versionsCode = 401;
    const gw = await mod.classifyMatrixLoginFailure(HS('http://entry:18080', AUTH_BASIC), null, 401, '{}');
    t.eq('401 + versions 401 → auth 且文案 = 网关鉴权被拒（basic）',
      [gw.kind, gw.text, calls[calls.length - 1]], ['auth', B('at_login_err_gw_basic').replace('%s', 'http://entry:18080'), 'http://entry:18080/_matrix/client/versions']);
    versionsCode = 403;
    const gw2 = await mod.classifyMatrixLoginFailure(HS('http://entry:18080', null), null, 403, '{}');
    t.eq('403 + versions 403 → auth 且文案 = 网关鉴权（none）',
      [gw2.kind, gw2.text], ['auth', B('at_login_err_gw_none').replace('%s', 'http://entry:18080')]);
    versionsCode = 200;
    const bad = await mod.classifyMatrixLoginFailure(HS('http://entry:18080', AUTH_BASIC), null, 401, '{"error":"Invalid password"}');
    t.eq('401 + versions 200 → auth 且文案 = 账号或密码不正确',
      [bad.kind, bad.text], ['auth', B('at_login_err_bad_creds')]);
    t.eq('429 → rate_limited + 秒数 + 文案（retry_after_ms）',
      [(await mod.classifyMatrixLoginFailure(HS('http://entry:18080', null), null, 429, '{"retry_after_ms":5000}')).kind,
        (await mod.classifyMatrixLoginFailure(HS('http://entry:18080', null), null, 429, '{"retry_after_ms":5000}')).retryAfter,
        (await mod.classifyMatrixLoginFailure(HS('http://entry:18080', null), null, 429, '{"retry_after_ms":5000}')).text.includes('约 6 秒后可重试'),
        (await mod.classifyMatrixLoginFailure(HS('http://entry:18080', null), null, 429, '{"retry_after_ms":5000}')).text.includes('HTTP 429')],
      ['rate_limited', 6, true, true]);
    t.ok('429 无 retry_after → 文案落「请稍后再试」',
      (await mod.classifyMatrixLoginFailure(HS('http://entry:18080', null), null, 429, '{}')).text.includes('请稍后再试'));
    t.eq('5xx → kind=http（由调用方换地址）',
      [(await mod.classifyMatrixLoginFailure(HS('http://entry:18080', null), null, 500, '')).kind,
        (await mod.classifyMatrixLoginFailure(HS('http://entry:18080', null), null, 500, '')).status],
      ['http', 500]);
  }

  // ── /me 401 三分（真执行 classifyMeUnauthorized） ────────
  {
    let versionsCode = 200;
    const stub = {
      httpOnce: async () => ({ code: versionsCode }),
      headersForUrl: () => ({}),
      orderedAddresses: (conn, family) => (family === 'controller' ? conn.controllerUrls : conn.matrixHomeservers),
      markWorking: () => {}
    };
    const mod = await loadLoginDiag(stub);
    const connGw = { controllerUrls: [HS('http://entry:18080', null)], matrixHomeservers: [], matrix: { accessToken: 'mt' } };
    versionsCode = 401;
    t.eq('me 401: versions 401 → 网关鉴权文案',
      await mod.classifyMeUnauthorized(connGw), B('at_login_err_gw_none').replace('%s', 'http://entry:18080'));
    versionsCode = 200;
    const connSlot = { controllerUrls: [HS('http://entry:18080', AUTH_BASIC)], matrixHomeservers: [] };
    t.eq('me 401: versions 200 + 每槽地址鉴权 → 覆盖 Bearer 诊断',
      await mod.classifyMeUnauthorized(connSlot), B('at_login_err_me_slot_override'));
    const connPlain = { controllerUrls: [HS('http://entry:18080', null)], matrixHomeservers: [] };
    t.eq('me 401: versions 200 + 无槽鉴权 → 身份被 Controller 拒绝',
      await mod.classifyMeUnauthorized(connPlain), B('at_login_err_me_rejected'));
  }

  // ── matrixPasswordLogin 真执行（failover / 确定性失败 / 各类返回） ──
  const mkStub = (handler) => {
    const calls = [];
    const marks = [];
    const stub = {
      httpOnce: async (opts) => {
        const url = opts.url;
        calls.push(url);
        const r = handler(url, calls.length, opts);
        if (r instanceof Error) {
          throw r;
        }
        return r;
      },
      headersForUrl: () => ({}),
      orderedAddresses: (conn, family) => (family === 'matrix' ? conn.matrixHomeservers : conn.controllerUrls),
      markWorking: (family, url) => { marks.push(`${family}|${url}`); }
    };
    return { stub, calls, marks };
  };
  const H1 = 'http://mx1:8008';
  const H2 = 'http://mx2:8008';
  const conn2 = { matrixHomeservers: [HS(H1), HS(H2)], controllerUrls: [] };

  {
    // a) 首址网络错误 → 次址成功（failover）+ markWorking
    const { stub, calls, marks } = mkStub((url) => {
      if (url.startsWith(H1)) {
        return new Error('boom');
      }
      return { code: 200, text: JSON.stringify({ user_id: '@u:ex', access_token: 'tok-u', device_id: 'dev-u' }) };
    });
    const mod = await loadLoginDiag(stub);
    const r = await mod.matrixPasswordLogin(conn2, 'u', 'pw');
    t.eq('网络错误 → 换下一地址成功；返回 userId/token/device',
      [r.ok, r.kind, r.userId, r.accessToken, r.deviceId, calls.length, marks], [true, 'ok', '@u:ex', 'tok-u', 'dev-u', 2, [`matrix|${H2}`]]);
  }
  {
    // b) 403 → 确定性失败（不换地址）；versions 200 → 账密错文案
    let versionsCalls = 0;
    const { stub, calls } = mkStub((url) => {
      if (url.includes('/_matrix/client/versions')) {
        versionsCalls++;
        return { code: 200, text: '{}' };
      }
      return { code: 403, text: JSON.stringify({ error: 'Invalid password' }) };
    });
    const mod = await loadLoginDiag(stub);
    const r = await mod.matrixPasswordLogin(conn2, 'u', 'pw');
    t.eq('403 → auth 文案 + 不换地址（仅 1 次登录 + 1 次 versions 探针）',
      [r.ok, r.kind, r.text, calls.filter((u) => u.includes('/login')).length, versionsCalls],
      [false, 'auth', B('at_login_err_bad_creds'), 1, 1]);
  }
  {
    // c) 429 → 限流（不换地址）
    const { stub, calls } = mkStub(() => ({ code: 429, text: '{"retry_after_ms":2000}' }));
    const mod = await loadLoginDiag(stub);
    const r = await mod.matrixPasswordLogin(conn2, 'u', 'pw');
    t.eq('429 → rate_limited + 3 秒 + 不换地址',
      [r.ok, r.kind, r.retryAfter, calls.length], [false, 'rate_limited', 3, 1]);
  }
  {
    // d) 5xx 换下一地址成功
    const { stub, calls } = mkStub((url) => {
      if (url.startsWith(H1)) {
        return { code: 500, text: 'err' };
      }
      return { code: 200, text: JSON.stringify({ user_id: '@u:ex', access_token: 'tok-u', device_id: '' }) };
    });
    const mod = await loadLoginDiag(stub);
    const r = await mod.matrixPasswordLogin(conn2, 'u', 'pw');
    t.eq('首址 500 → 换次址成功', [r.ok, r.userId, calls.length], [true, '@u:ex', 2]);
  }
  {
    // e) 全部失败（网络 / 5xx）
    const { stub } = mkStub((url) => {
      if (url.startsWith(H1)) {
        return new Error('e1');
      }
      return { code: 500, text: '' };
    });
    const mod = await loadLoginDiag(stub);
    const r = await mod.matrixPasswordLogin(conn2, 'u', 'pw');
    t.eq('全败（网络+5xx）→ kind=http status=500 detail=HTTP 500',
      [r.ok, r.kind, r.status, r.detail], [false, 'http', 500, 'HTTP 500']);
  }
  {
    const { stub } = mkStub(() => new Error('net down'));
    const mod = await loadLoginDiag(stub);
    const r = await mod.matrixPasswordLogin(conn2, 'u', 'pw');
    t.eq('全网络失败 → kind=network', [r.ok, r.kind, r.status], [false, 'network', 0]);
  }
  {
    const { stub } = mkStub(() => ({ code: 200, text: 'not-json' }));
    const mod = await loadLoginDiag(stub);
    t.eq('200 坏 JSON → kind=bad_json（不换地址）', [(await mod.matrixPasswordLogin(conn2, 'u', 'pw')).kind], ['bad_json']);
  }
  {
    const { stub } = mkStub(() => ({ code: 200, text: '{"user_id":"@u:ex"}' }));
    const mod = await loadLoginDiag(stub);
    t.eq('200 缺 access_token → kind=missing', [(await mod.matrixPasswordLogin(conn2, 'u', 'pw')).kind], ['missing']);
  }

  // ── 源级接线钉 ─────────────────────────────────────────
  const diagSrc = src('services/local/AtLoginDiag.ets');
  t.hasAll('AtLoginDiag 导出面', diagSrc, [
    'export class MatrixLoginResult', 'export function retryAfterSecondsOf', 'export function gatewayAuthErrorText',
    'export async function versionsProbeDenied', 'export async function classifyMatrixLoginFailure',
    'export async function matrixPasswordLogin', 'export async function classifyMeUnauthorized',
    '/_matrix/client/versions', '/_matrix/client/v3/login', 'markWorking(\'matrix\''
  ]);
  const cfgH = src('services/local/config/cfgHandlers.ets');
  t.ok('设置页 /login 走共享登录（matrixPasswordLogin）+ 429/401 分类回错',
    cfgH.includes('await matrixPasswordLogin(c, user, password)')
    && cfgH.includes('if (res.kind === \'rate_limited\') {') && cfgH.includes('return errorResp(429, res.text);')
    && cfgH.includes('if (res.kind === \'auth\') {') && cfgH.includes('return errorResp(401, res.text);')
    && !cfgH.includes('Matrix POST /_matrix/client/v3/login ->'));
  t.ok('login 成功路径保留：换人清旧凭据 + 保存 + 同步重启 + 返回 user_id',
    cfgH.includes('prevUser.length > 0 && prevUser !== nextUser')
    && cfgH.includes('await saveConnection(ctx, c)') && cfgH.includes('syncRestart(\'login\')')
    && cfgH.includes("ok['user_id'] = c.matrix.userId"));
  const acctS = src('services/AccountStore.ets');
  t.ok('添加账号 loginMatrix 走共享登录；connForLogin/dialMatrix 旧实现已删',
    acctS.includes('await matrixPasswordLogin(conn, user, password)')
    && !acctS.includes('connForLogin') && !acctS.includes('dialMatrix('));
  const atCfg = src('services/AtConfig.ets');
  t.ok('me 401 走三分归因（classifyMeUnauthorized → unauthorized 文案）',
    atCfg.includes('const why: string = await classifyMeUnauthorized(conn);')
    && atCfg.includes("return meFor(conn, 'unauthorized', why);"));
  const st = src('services/settings/settingsText.ets');
  t.ok('登录结果行 unauthorized 优先展示分类文案（无细节回退通用文案）',
    st.includes('return me.error.length > 0 ? me.error : t($r(\'app.string.at_identity_me_unauthorized\'));'));
  const cfgV = src('services/local/config/cfgVerify.ets');
  const vIdx = cfgV.indexOf('export async function handleVerifyController');
  const vBody = vIdx >= 0 ? cfgV.slice(vIdx) : '';
  t.ok('verify-controller 探 /api/v1/audit（admin-only）；不再用 /api/v1/teams 当探针',
    vBody.includes('url: `${b}/api/v1/audit`') && !vBody.includes('url: `${b}/api/v1/teams`'));
  t.ok('verify-controller：400/401/403 确定性定论（立即停）；404/5xx 换地址',
    vBody.includes('rr.code === 400 || rr.code === 401 || rr.code === 403')
    && vBody.includes('lastStatus === 400 || lastStatus === 401 || lastStatus === 403')
    && vBody.includes('rr.code >= 500 && attempt === 1'));
  t.ok('verify-controller 三型文案：400 非管理员 / 401·403 无效 / 404·5xx 无法验证 / 5xx 网关错',
    vBody.includes("at_login_err_vctl_not_admin") && vBody.includes("at_verify_token_invalid")
    && vBody.includes("at_verify_identity_rejected") && vBody.includes("at_login_err_vctl_unverified")
    && vBody.includes("at_verify_wan_gw_error") && vBody.includes("at_verify_ctl_unreachable"));
}
