/*
 * 本地插件 · 配置域 · 连通性测试与双验证器
 * POST /config/test（四族并行探测 + 分步诊断 + 列表一致时重排生效地址）+
 * POST /config/verify-higress（账密 → Console 会话）+ POST /config/verify-controller（token → /api/v1/teams）。
 */
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AtAddress, AtConnection, emptyConnection, loadConnection, saveConnection } from '../../ConnectionStore';
import {
  AtResp,
  DialResult,
  baseUrlOf,
  classifyError,
  effectiveControllerToken,
  effectiveUrl,
  errorResp,
  getCoreContext,
  httpOnce,
  jsonOk,
  pinnedUrl,
  sanitizeToken,
  setConsoleSessionExpired,
  sleepMs,
  verifyOrderAddresses
} from '../AtLocalCore';
import { errMsg } from '../../ErrorText';
import { AUTH_LOG_DOMAIN, AUTH_LOG_TAG, DiagReport, ProbeRow, TokenResolve, WireAuth, isObj, wireStr } from './cfgTypes';
import { authFor, authHeadersOf, authMapSummary, draftAuthMap, draftEntrySummary, entryUrls, rowWire, urlsOf } from './cfgAuth';
import { resolveControllerToken } from './cfgAddress';
import { scopeIdentityOf, scopeLevelOf } from '../../team/teamScope';
import { t, tf } from '../../I18n';
import {
  attachDiag,
  crossCheck,
  diagTarget,
  probeController,
  probeGateway,
  probeMatrix,
  probeSglang,
  probeWithRetry,
  selectAndMark
} from './cfgProbe';

export async function handleConfigTest(body: string): Promise<AtResp> {
  let bodyRec: Record<string, Object> = {};
  try {
    const parsed: Object = JSON.parse(body);
    if (isObj(parsed)) {
      bodyRec = parsed as Record<string, Object>;
    }
  } catch (e) {
    // 空体 = 测已配置列表
  }
  const ctx = getCoreContext();
  if (ctx === null) {
    return errorResp(500, t($r('app.string.at_verify_ctx_unavailable')));
  }
  let conn: AtConnection | null = null;
  try {
    conn = await loadConnection(ctx);
  } catch (e) {
    return errorResp(503, t($r('app.string.at_verify_cfg_unreadable_test')));
  }
  const c: AtConnection = conn !== null ? conn : emptyConnection();

  const cfgMatrix: string[] = urlsOf(c.matrixHomeservers);
  const cfgCtl: string[] = urlsOf(c.controllerUrls);
  const cfgSg: string[] = urlsOf(c.sglangUrls);
  const cfgGw: string[] = urlsOf(c.gatewayAdminUrls);
  const matrixList: string[] =
    Array.isArray(bodyRec['matrix']) && (bodyRec['matrix'] as Object[]).length > 0
      ? entryUrls(bodyRec['matrix'] as Object[]) : cfgMatrix;
  const ctlList: string[] =
    Array.isArray(bodyRec['controller']) && (bodyRec['controller'] as Object[]).length > 0
      ? entryUrls(bodyRec['controller'] as Object[]) : cfgCtl;
  const sgList: string[] =
    Array.isArray(bodyRec['sglang']) && (bodyRec['sglang'] as Object[]).length > 0
      ? entryUrls(bodyRec['sglang'] as Object[]) : cfgSg;
  const gwList: string[] =
    Array.isArray(bodyRec['gateway']) && (bodyRec['gateway'] as Object[]).length > 0
      ? entryUrls(bodyRec['gateway'] as Object[]) : cfgGw;

  // 草稿凭据随测——auth 图必须按「合并结果」建（见 draftAuthMap：*** 继承已存
  // 真凭据；用草稿原样建图会漏继承凭据，保存后自动测试恒 401）
  const authMaps: Record<string, Record<string, WireAuth>> = {};
  authMaps['matrix'] = draftAuthMap(c.matrixHomeservers, bodyRec['matrix']);
  authMaps['controller'] = draftAuthMap(c.controllerUrls, bodyRec['controller']);
  authMaps['sglang'] = draftAuthMap(c.sglangUrls, bodyRec['sglang']);
  authMaps['gateway'] = draftAuthMap(c.gatewayAdminUrls, bodyRec['gateway']);
  // 载荷级取证（脱敏）：草稿输入 → 合并 auth 图——401「表单发了什么 vs 实际发了什么」
  // 字节级对表（只记字段长度不记值）；草稿与图一致但头摘要 valN 不同 = 后续链路变形
  const famKeys: string[] = ['matrix', 'controller', 'sglang', 'gateway'];
  for (const fk of famKeys) {
    const famRaw: Object | undefined = bodyRec[fk];
    hilog.info(AUTH_LOG_DOMAIN, AUTH_LOG_TAG, 'test draft %{public}s=[%{public}s] map=[%{public}s]',
      fk, draftEntrySummary(Array.isArray(famRaw) ? famRaw as Object[] : []), authMapSummary(authMaps[fk]));
  }
  const token: string = c.controllerToken.trim();
  const sessionCookie: string = c.consoleSession.trim();

  const prevMatrix: string = effectiveUrl(c, 'matrix');
  const prevCtl: string = effectiveUrl(c, 'controller');

  const T_MS: number = 3000;
  // 四族全并行——总时长=最慢单地址（插件同口径：串行 WAN 测量 37.5s → 并行 8.3s）
  const matrixP: Promise<ProbeRow>[] = [];
  for (const u of matrixList) {
    const url: string = u;
    const auth: WireAuth | null = authFor(authMaps['matrix'], u);
    matrixP.push(probeWithRetry((): Promise<ProbeRow> => probeMatrix(url, auth, T_MS), T_MS));
  }
  const ctlP: Promise<ProbeRow>[] = [];
  for (const u of ctlList) {
    const url: string = u;
    const auth: WireAuth | null = authFor(authMaps['controller'], u);
    ctlP.push(probeWithRetry((): Promise<ProbeRow> => probeController(url, token, auth, T_MS), T_MS));
  }
  const sgP: Promise<ProbeRow>[] = [];
  for (const u of sgList) {
    const url: string = u;
    const auth: WireAuth | null = authFor(authMaps['sglang'], u);
    sgP.push(probeWithRetry((): Promise<ProbeRow> => probeSglang(url, auth, T_MS), T_MS));
  }
  const gwP: Promise<ProbeRow>[] = [];
  for (const u of gwList) {
    const url: string = u;
    const auth: WireAuth | null = authFor(authMaps['gateway'], u);
    gwP.push(probeWithRetry((): Promise<ProbeRow> => probeGateway(url, auth, sessionCookie, T_MS), T_MS));
  }
  // 分步诊断与主探针并行发起（插件 with_diag 仅手动测试路径语义；
  // 每地址多 2~3 条独立连接，一次性人工操作可接受，不延长主探测关键路径）
  const diagPM: Promise<DiagReport | null>[] = [];
  for (const u of matrixList) {
    diagPM.push(diagTarget(u, T_MS));
  }
  const diagPC: Promise<DiagReport | null>[] = [];
  for (const u of ctlList) {
    diagPC.push(diagTarget(u, T_MS));
  }
  const diagPS: Promise<DiagReport | null>[] = [];
  for (const u of sgList) {
    diagPS.push(diagTarget(u, T_MS));
  }
  const diagPG: Promise<DiagReport | null>[] = [];
  for (const u of gwList) {
    diagPG.push(diagTarget(u, T_MS));
  }
  // ArkTS 无元组推断：四个组各自建 Promise（全部并行发起）再逐一 await
  const mAll: Promise<ProbeRow[]> = Promise.all(matrixP);
  const cAll: Promise<ProbeRow[]> = Promise.all(ctlP);
  const sAll: Promise<ProbeRow[]> = Promise.all(sgP);
  const gAll: Promise<ProbeRow[]> = Promise.all(gwP);
  const matrixRows: ProbeRow[] = await mAll;
  const ctlRows: ProbeRow[] = await cAll;
  const sgRows: ProbeRow[] = await sAll;
  const gwRows: ProbeRow[] = await gAll;
  const matrixDiags: (DiagReport | null)[] = await Promise.all(diagPM);
  const ctlDiags: (DiagReport | null)[] = await Promise.all(diagPC);
  const sgDiags: (DiagReport | null)[] = await Promise.all(diagPS);
  const gwDiags: (DiagReport | null)[] = await Promise.all(diagPG);
  attachDiag(matrixRows, matrixDiags);
  attachDiag(ctlRows, ctlDiags);
  attachDiag(sgRows, sgDiags);
  attachDiag(gwRows, gwDiags);

  crossCheck(matrixRows);
  crossCheck(ctlRows);
  crossCheck(sgRows);
  crossCheck(gwRows);

  // 仅当传入列表与已配置一致时才更新 working cache（applied）——草稿测试不动生效地址
  let applied: boolean = false;
  const sameLists: boolean =
    matrixList.join('\u0001') === cfgMatrix.join('\u0001') &&
    ctlList.join('\u0001') === cfgCtl.join('\u0001');
  if (sameLists && (matrixList.length > 0 || ctlList.length > 0)) {
    // 插件 refresh_effective 默认 kinds=("matrix","controller")（config_api.py:421 不带
    // kinds 参数）——sglang 不参与此处的生效地址选择（其 working cache 由拨号成功
    // markWorking 维护）；两族并行探测（test_addresses 并行、4s 超时）
    const R_MS: number = 4000;
    const rmP: Promise<ProbeRow>[] = [];
    for (const u of matrixList) {
      const url: string = u;
      rmP.push(probeWithRetry(
        (): Promise<ProbeRow> => probeMatrix(url, authFor(authMaps['matrix'], url), R_MS), R_MS));
    }
    const rcP: Promise<ProbeRow>[] = [];
    for (const u of ctlList) {
      const url: string = u;
      rcP.push(probeWithRetry(
        (): Promise<ProbeRow> => probeController(url, token, authFor(authMaps['controller'], url), R_MS), R_MS));
    }
    const rm: ProbeRow[] = await Promise.all(rmP);
    const rc: ProbeRow[] = await Promise.all(rcP);
    selectAndMark('matrix', rm, pinnedUrl(c, 'matrix'));
    selectAndMark('controller', rc, pinnedUrl(c, 'controller'));
    applied = true;
  }

  const eff: Record<string, Object> = {};
  eff['matrix'] = effectiveUrl(c, 'matrix');
  eff['controller'] = effectiveUrl(c, 'controller');
  const pin: Record<string, Object> = {};
  pin['matrix'] = pinnedUrl(c, 'matrix');
  pin['controller'] = pinnedUrl(c, 'controller');
  pin['sglang'] = pinnedUrl(c, 'sglang');
  pin['gateway'] = pinnedUrl(c, 'gateway');
  const switched: Record<string, Object> = {};
  switched['matrix'] = eff['matrix'] !== undefined && eff['matrix'] !== '' &&
    eff['matrix'] !== prevMatrix;
  switched['controller'] = eff['controller'] !== undefined && eff['controller'] !== '' &&
    eff['controller'] !== prevCtl;

  const resp: Record<string, Object> = {};
  resp['ok'] = true;
  const mw: Record<string, Object>[] = [];
  for (const r of matrixRows) {
    mw.push(rowWire(r));
  }
  const cw: Record<string, Object>[] = [];
  for (const r of ctlRows) {
    cw.push(rowWire(r));
  }
  const sw: Record<string, Object>[] = [];
  for (const r of sgRows) {
    sw.push(rowWire(r));
  }
  const gw: Record<string, Object>[] = [];
  for (const r of gwRows) {
    gw.push(rowWire(r));
  }
  resp['matrix'] = mw;
  resp['controller'] = cw;
  resp['sglang'] = sw;
  resp['gateway'] = gw;
  resp['effective'] = eff;
  resp['pinned'] = pin;
  resp['applied'] = applied;
  resp['switched'] = switched;
  return jsonOk(resp);
}

// ── 两套独立验证（与插件「两验证器各自独立」同口径）：
// ── POST /config/verify-higress（Higress 账密 → Console 会话）
// ── POST /config/verify-controller（Controller 管理员 token → /api/v1/teams）

function failVerify(msg: string): AtResp {
  const out: Record<string, Object> = {};
  out['ok'] = false;
  out['error'] = msg;
  return jsonOk(out);
}

function aliasList(body: Record<string, Object>, key: string): Record<string, Object>[] {
  const out: Record<string, Object>[] = [];
  const d: Object | undefined = Object.keys(body).length > 0 && body['data'] !== undefined
    ? body['data'] : body;
  const pushObj = (v: Object | undefined): void => {
    if (Array.isArray(v)) {
      const arr: Object[] = v as Object[];
      for (const it of arr) {
        if (isObj(it)) {
          out.push(it as Record<string, Object>);
        }
      }
    }
  };
  if (Array.isArray(d)) {
    pushObj(d);
  } else if (isObj(d)) {
    pushObj((d as Record<string, Object>)[key]);
  }
  return out;
}

interface AliasCount {
  routes: number;
  aliases: string[];
}

// 网关 alias 层自检计数（解包语义与 Console {code,data} 信封一致；
// 谓词只认 EXACT/EQUAL 且 upstream provider 存在）
function countGatewayAliases(routesBody: Record<string, Object>,
  providersBody: Record<string, Object>): AliasCount {
  const routes: Record<string, Object>[] = aliasList(routesBody, 'routes');
  const providerNames: Set<string> = new Set<string>();
  for (const p of aliasList(providersBody, 'providers')) {
    const n: Object | undefined = p['name'];
    if (typeof n === 'string') {
      providerNames.add(n);
    }
  }
  const aliases: Set<string> = new Set<string>();
  for (const rt of routes) {
    const ups: string[] = [];
    const upRaw: Object | undefined = rt['upstreams'];
    if (Array.isArray(upRaw)) {
      for (const u of upRaw as Object[]) {
        if (isObj(u)) {
          const pv: Object | undefined = (u as Record<string, Object>)['provider'];
          if (typeof pv === 'string') {
            ups.push(pv);
          }
        }
      }
    }
    const predRaw: Object | undefined = rt['modelPredicates'];
    if (Array.isArray(predRaw)) {
      for (const pred of predRaw as Object[]) {
        if (!isObj(pred)) {
          continue;
        }
        const pr: Record<string, Object> = pred as Record<string, Object>;
        const matchType: string = wireStr(pr['matchType']).toUpperCase();
        if (matchType !== 'EXACT' && matchType !== 'EQUAL') {
          continue;
        }
        const v: string = wireStr(pr['matchValue']).trim();
        if (v.length === 0 || v.indexOf('*') >= 0 || v.startsWith('~')) {
          continue;
        }
        let hit: boolean = false;
        for (const up of ups) {
          if (providerNames.has(up)) {
            hit = true;
            break;
          }
        }
        if (hit) {
          aliases.add(v);
        }
      }
    }
  }
  const sorted: string[] = [];
  for (const a of aliases) {
    sorted.push(a);
  }
  sorted.sort();
  const out: AliasCount = { routes: routes.length, aliases: sorted };
  return out;
}

export async function handleVerifyHigress(body: string): Promise<AtResp> {
  let bodyRec: Record<string, Object> = {};
  try {
    const parsed: Object = JSON.parse(body);
    if (isObj(parsed)) {
      bodyRec = parsed as Record<string, Object>;
    }
  } catch (e) {
    // 空体 = 账密缺失 → 末尾 400
  }
  const ctx = getCoreContext();
  if (ctx === null) {
    return errorResp(500, t($r('app.string.at_verify_ctx_unavailable')));
  }
  let conn: AtConnection | null = null;
  try {
    conn = await loadConnection(ctx);
  } catch (e) {
    return errorResp(503, t($r('app.string.at_verify_cfg_unreadable')));
  }
  const c: AtConnection = conn !== null ? conn : emptyConnection();

  const username: string = wireStr(bodyRec['admin_username']).trim();
  let password: string = wireStr(bodyRec['admin_password']).trim();
  if (password === '***') {
    password = c.adminPassword;
  }
  // Higress 地址——body 列表优先（去重 rstrip），配置次之
  const consoleUrls: string[] = [];
  const gwIn: Object | undefined = bodyRec['gateway_admin_urls'];
  if (Array.isArray(gwIn)) {
    for (const u of gwIn as Object[]) {
      const su: string = wireStr(u).trim().replace(/\/+$/, '');
      if (su.length > 0 && consoleUrls.indexOf(su) < 0) {
        consoleUrls.push(su);
      }
    }
  }
  // body 单值（legacy gateway_admin_url）：insert(0) 最优先（config_api.py:478-481）
  const gwLegacyIn: string = wireStr(bodyRec['gateway_admin_url']).trim().replace(/\/+$/, '');
  if (gwLegacyIn.length > 0 && consoleUrls.indexOf(gwLegacyIn) < 0) {
    consoleUrls.unshift(gwLegacyIn);
  }
  if (consoleUrls.length === 0) {
    for (const a of c.gatewayAdminUrls) {
      const su: string = a.url.trim().replace(/\/+$/, '');
      if (su.length > 0 && consoleUrls.indexOf(su) < 0) {
        consoleUrls.push(su);
      }
    }
  }

  // --- 路径 A：admin 账号密码 → Console /session/login ---
  if (username.length > 0 && password.length > 0) {
    if (consoleUrls.length === 0) {
      return failVerify(t($r('app.string.at_verify_higress_missing')));
    }
    let rr: DialResult | null = null;
    let lastExc: string = '';
    let chosen: string = '';
    for (const cu of consoleUrls) {
      try {
        const payload: Record<string, Object> = {};
        payload['username'] = username;
        payload['password'] = password;
        rr = await httpOnce({
          url: `${cu}/session/login`,
          method: http.RequestMethod.POST,
          body: JSON.stringify(payload),
          rawBody: null,
          contentType: 'application/json',
          headers: {},
          // 插件 GatedAsyncClient(timeout=8.0) 是标量整请求预算——connect 同宽
          connectMs: 8000,
          readMs: 8000,
          binary: false
        });
        chosen = cu;
        break;
      } catch (e) {
        // 逐地址降级（传输错误换下一地址）
        lastExc = classifyError(e as Error);
      }
    }
    if (rr === null) {
      return failVerify(tf($r('app.string.at_verify_higress_unreachable'), consoleUrls.length, lastExc));
    }
    if (rr.code === 400 || rr.code === 401 || rr.code === 403) {
      // 地址通但凭据错 = 直接报（不再换端口试）
      return failVerify(t($r('app.string.at_verify_admin_failed')));
    }
    if (rr.code !== 200 && rr.code !== 201 && rr.code !== 204) {
      return failVerify(tf($r('app.string.at_verify_gw_abnormal'), rr.code, chosen));
    }
    // 会话 cookie：Set-Cookie 首段（cookie 名随 Higress 版本不定，存整值原样回放）
    const setCookie: string = rr.setCookie;
    const sessionCookie: string = setCookie.length > 0 ? setCookie.split(';')[0].trim() : '';
    // 验证通过才持久化
    c.adminUsername = username;
    c.adminPassword = password;
    const gws: AtAddress[] = [];
    for (const u of consoleUrls) {
      const a: AtAddress = { url: u, auth: null };
      gws.push(a);
    }
    c.gatewayAdminUrls = gws;
    // 空 Set-Cookie = 不覆盖旧会话（update_config 的 truthy 门：空串跳过写入）
    if (sessionCookie.length > 0) {
      c.consoleSession = sessionCookie;
    }
    // legacy 单值键同步为本次成功的地址（update_config 写入 cfg["gateway_admin_url"]）
    c.extraKeys['gateway_admin_url'] = chosen;
    try {
      await saveConnection(ctx, c);
    } catch (e) {
      return failVerify(tf($r('app.string.at_verify_admin_persist_fail'), errMsg(e as Error)));
    }
    // 新会话到手 → 过期标记清零
    setConsoleSessionExpired(false);
    // 会话到手立即自检 alias 层（有会话≠有 alias——断点要在验证时暴露）
    let gwRoutes: number = 0;
    let gwAliases: string[] = [];
    if (sessionCookie.length > 0) {
      try {
        const cookieH: Record<string, string> = {};
        cookieH['Cookie'] = sessionCookie;
        const gr: DialResult = await httpOnce({
          url: `${chosen}/v1/ai/routes`,
          method: http.RequestMethod.GET,
          body: null,
          rawBody: null,
          contentType: null,
          headers: cookieH,
          connectMs: 8000,
          readMs: 8000,
          binary: false
        });
        const gp: DialResult = await httpOnce({
          url: `${chosen}/v1/ai/providers`,
          method: http.RequestMethod.GET,
          body: null,
          rawBody: null,
          contentType: null,
          headers: cookieH,
          connectMs: 8000,
          readMs: 8000,
          binary: false
        });
        if (gr.code === 200 && gp.code === 200) {
          let rb: Record<string, Object> = {};
          let pb: Record<string, Object> = {};
          try {
            rb = JSON.parse(gr.text) as Record<string, Object>;
          } catch (e) {
            // 非 JSON → 空对象（计数 0）
          }
          try {
            pb = JSON.parse(gp.text) as Record<string, Object>;
          } catch (e) {
            // 非 JSON → 空对象（计数 0）
          }
          const counted: AliasCount = countGatewayAliases(rb, pb);
          gwRoutes = counted.routes;
          gwAliases = counted.aliases;
        }
      } catch (e) {
        // 自检失败不挡验证主流程
      }
    }
    const respA: Record<string, Object> = {};
    respA['ok'] = true;
    respA['mode'] = 'password';
    respA['console'] = chosen;
    respA['has_console_session'] = sessionCookie.length > 0;
    respA['gateway_routes'] = gwRoutes;
    respA['gateway_aliases'] = gwAliases;
    respA['note'] = t($r('app.string.at_verify_admin_note'));
    return jsonOk(respA);
  }

  return errorResp(400,
    t($r('app.string.at_verify_admin_need_creds')));
}

// POST /config/verify-controller —— 两套独立验证之二：Controller 管理员 token
//（→ 各 Controller 地址 /api/v1/teams；空 token = 验证已存 token；通过才持久化）
export async function handleVerifyController(body: string): Promise<AtResp> {
  let bodyRec: Record<string, Object> = {};
  try {
    const parsed: Object = JSON.parse(body);
    if (isObj(parsed)) {
      bodyRec = parsed as Record<string, Object>;
    }
  } catch (e) {
    // 空体 = 未提交 token → 走已存 token，无已存则末尾 400
  }
  const ctx = getCoreContext();
  if (ctx === null) {
    return errorResp(500, t($r('app.string.at_verify_ctx_unavailable')));
  }
  let conn: AtConnection | null = null;
  try {
    conn = await loadConnection(ctx);
  } catch (e) {
    return errorResp(503, t($r('app.string.at_verify_cfg_unreadable')));
  }
  const c: AtConnection = conn !== null ? conn : emptyConnection();

  // Controller 管理员 token——两套验证各自独立（与插件 config_api.py N1 注释一致：
  // Higress 账密验证不触碰 token，token 解析只在本验证内做）
  let token: string = wireStr(bodyRec['controller_token']).trim();
  let tokenSource: string = '';
  if (token === '***' || token.length === 0) {
    try {
      const r: TokenResolve = resolveControllerToken(c);
      token = r.token;
      tokenSource = r.source;
    } catch (e) {
      return failVerify((e as Error).message);
    }
  } else {
    try {
      token = sanitizeToken(token);
    } catch (e) {
      return failVerify((e as Error).message);
    }
    tokenSource = 'input';
  }
  // 身份优先：L1 身份（/me permissionLevel=1）无需管理员 token；token 为空时用
  // 有效凭据（Matrix token）做连通/权限验证，且不把 Matrix token 写回 controllerToken。
  let identityMode: boolean = false;
  if (token.length === 0 && scopeLevelOf(scopeIdentityOf(c)) === 1) {
    const eff: string = effectiveControllerToken(c);
    if (eff.length > 0) {
      token = eff;
      tokenSource = 'identity';
      identityMode = true;
    }
  }
  if (token.length > 0) {
    // 验证拨号顺序 = 插件 _ordered_ctl_urls：全列表 + working-cache 优先，
    // 不应用固定档 pin（固定地址挂死时验证仍有多条路径可试）
    // 探针端点 = GET /api/v1/audit（管理员专属）：200 = 管理员凭据有效；
    // 400/401/403 = 确定性无效（400 = 非管理员：/audit 无团队作用域读取被 handler 拒；
    // 401/403 = 凭据被拒）；404/5xx/不可达 = 换下一地址，全败 = 无法验证。
    // 不用 /api/v1/teams 判管理员：L2 也返回 200（只过滤可见团队）→ 会把只读账号
    // 谎报成管理员 token。
    const ctlList: AtAddress[] = verifyOrderAddresses(c, 'controller');
    if (ctlList.length === 0) {
      return failVerify(t($r('app.string.at_verify_ctl_need_addr')));
    }
    let ok: boolean = false;
    let lastErr: string = '';
    let lastStatus: number = 0;
    let lastBody: string = '';
    for (const base of ctlList) {
      const b: string = baseUrlOf(base);
      for (let attempt = 1; attempt <= 2; attempt++) {
        const headers: Record<string, string> = {};
        const ah: Record<string, string> =
          authHeadersOf(base.auth !== null ? base.auth as WireAuth : null);
        for (const k of Object.keys(ah)) {
          headers[k] = ah[k];
        }
        if (headers['Authorization'] === undefined) {
          headers['Authorization'] = `Bearer ${token}`;
        }
        try {
          const rr: DialResult = await httpOnce({
            url: `${b}/api/v1/audit`,
            method: http.RequestMethod.GET,
            body: null,
            rawBody: null,
            contentType: null,
            headers: headers,
            // 插件 GatedAsyncClient(timeout=5.0) 是标量整请求预算——connect 同宽
            connectMs: 5000,
            readMs: 5000,
            binary: false
          });
          if (rr.code === 200) {
            ok = true;
            break;
          }
          lastStatus = rr.code;
          lastErr = `HTTP ${rr.code}`;
          lastBody = rr.text.slice(0, 300);
          if (rr.code === 400 || rr.code === 401 || rr.code === 403) {
            break;   // 确定性判定（非管理员/凭据被拒）：地址无关，立即定论
          }
          // 5xx 瞬时：退避后重试一次（同地址）；404 等其它 → 换下一地址（旧控制器无 /audit）
          if (rr.code >= 500 && attempt === 1) {
            await sleepMs(1000);
            continue;
          }
          break;
        } catch (e) {
          // 超时/连接错 = 地址级 → 换下一地址（不重试）
          lastErr = classifyError(e as Error);
          lastStatus = 0;
          break;
        }
      }
      if (ok || lastStatus === 400 || lastStatus === 401 || lastStatus === 403) {
        break;
      }
    }
    if (!ok) {
      if (lastStatus === 400) {
        // 非管理员（L2/只读凭据）：/audit 无团队作用域读取被拒（≠ token 无效）
        return failVerify(tf($r('app.string.at_login_err_vctl_not_admin'), lastStatus));
      }
      if (lastStatus === 401 || lastStatus === 403) {
        return failVerify(identityMode
          ? tf($r('app.string.at_verify_identity_rejected'), lastStatus)
          : tf($r('app.string.at_verify_token_invalid'), lastStatus));
      }
      if (lastStatus >= 500) {
        return failVerify(tf($r('app.string.at_verify_wan_gw_error'), lastStatus, lastBody));
      }
      if (lastStatus > 0) {
        // 404 等：旧控制器无 /api/v1/audit 端点或审计后端不可用 → 无法验证（≠ 凭据无效）
        return failVerify(tf($r('app.string.at_login_err_vctl_unverified'), lastStatus));
      }
      return failVerify(tf($r('app.string.at_verify_ctl_unreachable'), lastErr));
    }
    if (!identityMode) {
      c.controllerToken = token;
      try {
        await saveConnection(ctx, c);
      } catch (e) {
        return failVerify(tf($r('app.string.at_verify_token_persist_fail'), errMsg(e as Error)));
      }
    }
    const respB: Record<string, Object> = {};
    respB['ok'] = true;
    respB['mode'] = identityMode ? 'identity' : 'token';
    respB['tokenSource'] = tokenSource;
    respB['message'] = identityMode
      ? t($r('app.string.at_verify_identity_ok'))
      : t($r('app.string.at_verify_token_ok'));
    return jsonOk(respB);
  }

  return errorResp(400,
    t($r('app.string.at_verify_token_needed')));
}
