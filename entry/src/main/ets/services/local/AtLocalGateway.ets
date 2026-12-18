// AtLocalGateway.ets —— gateway_api.py 移植（Higress Console 透传域，端口 8001 面）
//
// 七端点：ai-routes / ai-providers 的 列表(GET) 创建(POST) 编辑(PUT /{name}) 删除(DELETE /{name})。
// 消费 config 持久化的 Console 管理员会话（console_session）；
// 无会话/无地址 → available=false（前端优雅降级：模型选择 alias 层隐藏，
// SGLang 列表 + Worker 现值 + 自由输入不受影响）。
// 401 = 会话过期 → consoleTryRelogin 自动重登（持久账密，冷却 60s/并发合并/
// 凭据错即停三闸防风暴）成功则透明重放本次请求；重登未遂 → 判死旗置位（/auth-status 暴露横幅）。
//
// 与插件逐条对齐的口径：
//   - 地址面用 _address_list 语义（配置顺序，不做 working 重排）——familyList；
//     拿到响应（含 4xx/5xx）即 _mark_working("gateway")，传输错误换下一地址。
//   - 401 重放仅 200/201/204 与 401 两种结果回写响应对象，其余保留原 401。
//   - 非 2xx 降级体 {available:false, data:null, reason:"http_<code>", detail?}——
//     detail 优先 JSON 的 message|error|detail，其次原文前 300 字符。
//   - 响应 JSON 解析失败 → {available:false, data:null, reason:"JSONDecodeError"}。

import { http } from '@kit.NetworkKit';
import { AtConnection, AtAddress } from '../ConnectionStore';
import {
  AtResp,
  DialResult,
  DialOpts,
  httpOnce,
  jsonOk,
  familyList,
  nonHole,
  markWorking,
  baseUrlOf,
  quote,
  classifyError,
  setConsoleSessionExpired,
  getCoreContext
} from './AtLocalCore';
import {
  connectionScopeKey,
  loadConnection,
  saveConnection
} from '../ConnectionStore';
import { t } from '../I18n';

// ---------- Console 会话自愈重登（router.console_try_relogin 移植）----------

const RELOGIN_COOLDOWN_MS: number = 60000;
let lastReloginAttemptMs: number = 0;
let reloginInflight: Promise<string | null> | null = null;

// 账号/连接切换：清自愈重登冷却与在飞槽（旧账号管理员凭据发起的重登不得继续/被冷却阻塞）
export function resetGatewayReloginState(): void {
  lastReloginAttemptMs = 0;
  reloginInflight = null;
}

function reloginAllowed(): boolean {
  return Date.now() - lastReloginAttemptMs >= RELOGIN_COOLDOWN_MS;
}

async function doRelogin(conn: AtConnection): Promise<string | null> {
  const username: string = conn.adminUsername.trim();
  const password: string = conn.adminPassword.trim();
  if (username.length === 0 || password.length === 0) {
    return null;
  }
  const gateways: AtAddress[] = nonHole(familyList(conn, 'gateway'));
  if (gateways.length === 0) {
    return null;
  }
  const body: Record<string, Object> = {};
  body['username'] = username;
  body['password'] = password;
  for (const a of gateways) {
    let r: DialResult | null = null;
    try {
      const opts: DialOpts = {
        url: baseUrlOf(a) + '/session/login',
        method: http.RequestMethod.POST,
        body: JSON.stringify(body),
        rawBody: null,
        contentType: 'application/json',
        headers: {},
        connectMs: 8000,
        readMs: 8000,
        binary: false
      };
      r = await httpOnce(opts);
    } catch (e) {
      continue; // 传输错误换下一地址
    }
    if (r === null) {
      continue;
    }
    if (r.code === 400 || r.code === 401 || r.code === 403) {
      // 地址通但凭据错 = 地址无关——停（不逐地址空转、不覆盖已存凭据，
      // 等用户手动重新验证）
      lastReloginAttemptMs = Date.now();
      return null;
    }
    if (r.code !== 200 && r.code !== 201 && r.code !== 204) {
      continue;
    }
    const setCookie: string = r.setCookie;
    const session: string = setCookie.length > 0 ? setCookie.split(';')[0].trim() : '';
    if (session.length === 0) {
      continue;
    }
    // 落盘：取最新连接快照写回（避免覆盖并发配置编辑），失败不阻断（会话内存态仍可用）
    const ctx = getCoreContext();
    if (ctx !== null) {
      let cur: AtConnection | null = null;
      try {
        cur = await loadConnection(ctx);
      } catch (e) {
        cur = null; // 读失败 → 用内存快照（持久化层失败不阻断重登）
      }
      const c: AtConnection = cur !== null ? cur : conn;
      // 落盘前复核作用域：重登期间账号/连接若已切换，旧账号管理员凭据换来的会话
      // 不得写进新账号配置（防跨账号凭据串写）
      if (connectionScopeKey(cur !== null ? cur : conn) === connectionScopeKey(conn)) {
        c.consoleSession = session;
        try {
          await saveConnection(ctx, c);
        } catch (e) {
          // 持久化失败不阻断——本次请求链仍用新会话
        }
      }
    } else {
      conn.consoleSession = session;
    }
    setConsoleSessionExpired(false);
    lastReloginAttemptMs = Date.now();
    return session;
  }
  lastReloginAttemptMs = Date.now();
  return null;
}

// 401 触发的会话自愈重登：冷却窗 60s 内最多一次；并发请求合并到同一登录；
// 成功 → 落盘 console_session + 清 expired 旗 + 返回新会话；失败 → null
async function consoleTryRelogin(conn: AtConnection): Promise<string | null> {
  if (!reloginAllowed()) {
    return null;
  }
  if (reloginInflight !== null) {
    return reloginInflight;
  }
  reloginInflight = doRelogin(conn).finally(() => {
    reloginInflight = null;
  });
  return reloginInflight;
}

// ---------- 透传核心（_gateway_passthrough 移植）----------

async function gwSend(addr: AtAddress, path: string, method: http.RequestMethod,
  bodyText: string | null, cookie: string): Promise<DialResult> {
  const headers: Record<string, string> = {};
  headers['Cookie'] = cookie;
  let contentType: string | null = null;
  if (method === http.RequestMethod.POST || method === http.RequestMethod.PUT) {
    contentType = 'application/json';
  }
  const opts: DialOpts = {
    url: baseUrlOf(addr) + path,
    method: method,
    body: bodyText,
    rawBody: null,
    contentType: contentType,
    headers: headers,
    connectMs: 8000,
    readMs: 8000,
    binary: false
  };
  return httpOnce(opts);
}

function gwUnavail(reason: string, detail: string): Record<string, Object | null> {
  const out: Record<string, Object | null> = {};
  out['available'] = false;
  out['data'] = null;
  out['reason'] = reason;
  if (detail.length > 0) {
    out['detail'] = detail;
  }
  return out;
}

function gwInvalid(detail: string): Record<string, Object | null> {
  const out: Record<string, Object | null> = {};
  out['available'] = false;
  out['data'] = null;
  out['reason'] = 'invalid';
  out['detail'] = detail;
  return out;
}

function gwOk(data: Object): Record<string, Object> {
  const out: Record<string, Object> = {};
  out['available'] = true;
  out['data'] = data;
  return out;
}

async function gwPassthrough(conn: AtConnection, path: string, method: http.RequestMethod,
  bodyText: string | null): Promise<Record<string, Object | null>> {
  const session: string = conn.consoleSession.trim();
  const gateways: AtAddress[] = nonHole(familyList(conn, 'gateway'));
  if (session.length === 0 || gateways.length === 0) {
    return gwUnavail('no_console_session', '');
  }
  // 逐地址降级——传输错误换下一地址；拿到响应 = 地址可达（working 标记），
  // 状态码由下方逻辑处理（会话 cookie 由 Console 后端校验、跨入口通用）
  let r: DialResult | null = null;
  let lastErr: string = '';
  for (const a of gateways) {
    try {
      r = await gwSend(a, path, method, bodyText, session);
      markWorking('gateway', a.url);
      break;
    } catch (e) {
      r = null;
      lastErr = classifyError(e as Error);
    }
  }
  if (r === null) {
    return gwUnavail('unreachable', lastErr);
  }
  // 带 Cookie 的网关面 401 = 会话过期——自动重登一次，成功透明重放
  if (r.code === 401) {
    const newSession: string | null = await consoleTryRelogin(conn);
    if (newSession !== null) {
      let retryOk: DialResult | null = null;
      for (const a of gateways) {
        try {
          const resp2: DialResult = await gwSend(a, path, method, bodyText, newSession);
          markWorking('gateway', a.url);
          retryOk = resp2;
          break;
        } catch (e) {
          continue;
        }
      }
      if (retryOk !== null &&
        (retryOk.code === 200 || retryOk.code === 201 || retryOk.code === 204)) {
        r = retryOk; // 透明重放成功 → 2xx 路径
      } else if (retryOk !== null && retryOk.code === 401) {
        r = retryOk; // 新会话仍 401 → 判死路径
      }
      // 其余（传输全败/其他状态）：保留原 401 响应
    }
  }
  if (r.code !== 200 && r.code !== 201 && r.code !== 204) {
    const out: Record<string, Object | null> = {};
    out['available'] = false;
    out['data'] = null;
    out['reason'] = `http_${r.code}`;
    if (r.code === 401) {
      // 重登未遂（无凭据/冷却窗/凭据错/网络）→ 判死（前端横幅提示手动重新验证）
      setConsoleSessionExpired(true);
    }
    let detail: string = '';
    try {
      const j: Record<string, Object> = JSON.parse(r.text) as Record<string, Object>;
      let m: Object | undefined = undefined;
      if (j['message'] !== undefined) {
        m = j['message'];
      } else if (j['error'] !== undefined) {
        m = j['error'];
      } else if (j['detail'] !== undefined) {
        m = j['detail'];
      }
      if (m !== undefined && typeof m === 'string' && (m as string).length > 0) {
        detail = m as string;
      }
    } catch (e) {
      // 非 JSON 体——下方原文兜底
    }
    if (detail.length === 0) {
      detail = r.text.length > 300 ? r.text.slice(0, 300) : r.text;
    }
    if (detail.length > 0) {
      out['detail'] = detail;
    }
    return out;
  }
  try {
    const data: Object = JSON.parse(r.text);
    return gwOk(data);
  } catch (e) {
    return gwUnavail('JSONDecodeError', '');
  }
}

// ---------- 端点处理（dispatch 入口；与插件一致：降级也回 200 + available=false）----------

function gwBodyName(body: string): string {
  try {
    const j: Record<string, Object> = JSON.parse(body) as Record<string, Object>;
    const v: Object | undefined = j['name'];
    if (v !== undefined && typeof v === 'string') {
      return v as string;
    }
  } catch (e) {
    // 非法 JSON = name 缺失
  }
  return '';
}

// GET /gateway/ai-routes
export async function handleGatewayRoutesList(conn: AtConnection): Promise<AtResp> {
  return jsonOk(await gwPassthrough(conn, '/v1/ai/routes', http.RequestMethod.GET, null));
}

// GET /gateway/ai-providers
export async function handleGatewayProvidersList(conn: AtConnection): Promise<AtResp> {
  return jsonOk(await gwPassthrough(conn, '/v1/ai/providers', http.RequestMethod.GET, null));
}

// POST /gateway/ai-routes
export async function handleGatewayRoutesCreate(conn: AtConnection, body: string): Promise<AtResp> {
  if (gwBodyName(body).trim().length === 0) {
    return jsonOk(gwInvalid(t($r('app.string.at_gw_name_required'))));
  }
  return jsonOk(await gwPassthrough(conn, '/v1/ai/routes', http.RequestMethod.POST, body));
}

// POST /gateway/ai-providers
export async function handleGatewayProvidersCreate(conn: AtConnection, body: string): Promise<AtResp> {
  if (gwBodyName(body).trim().length === 0) {
    return jsonOk(gwInvalid(t($r('app.string.at_gw_name_required'))));
  }
  return jsonOk(await gwPassthrough(conn, '/v1/ai/providers', http.RequestMethod.POST, body));
}

// PUT /gateway/ai-routes/{name}
export async function handleGatewayRouteUpdate(conn: AtConnection, name: string, body: string): Promise<AtResp> {
  if (name.trim().length === 0) {
    return jsonOk(gwInvalid(t($r('app.string.at_gw_route_name_required'))));
  }
  return jsonOk(await gwPassthrough(conn, `/v1/ai/routes/${quote(name, '')}`,
    http.RequestMethod.PUT, body));
}

// DELETE /gateway/ai-routes/{name}
export async function handleGatewayRouteDelete(conn: AtConnection, name: string): Promise<AtResp> {
  if (name.trim().length === 0) {
    return jsonOk(gwInvalid(t($r('app.string.at_gw_route_name_required'))));
  }
  return jsonOk(await gwPassthrough(conn, `/v1/ai/routes/${quote(name, '')}`,
    http.RequestMethod.DELETE, null));
}

// PUT /gateway/ai-providers/{name}
export async function handleGatewayProviderUpdate(conn: AtConnection, name: string, body: string): Promise<AtResp> {
  if (name.trim().length === 0) {
    return jsonOk(gwInvalid(t($r('app.string.at_gw_provider_name_required'))));
  }
  return jsonOk(await gwPassthrough(conn, `/v1/ai/providers/${quote(name, '')}`,
    http.RequestMethod.PUT, body));
}

// DELETE /gateway/ai-providers/{name}
export async function handleGatewayProviderDelete(conn: AtConnection, name: string): Promise<AtResp> {
  if (name.trim().length === 0) {
    return jsonOk(gwInvalid(t($r('app.string.at_gw_provider_name_required'))));
  }
  return jsonOk(await gwPassthrough(conn, `/v1/ai/providers/${quote(name, '')}`,
    http.RequestMethod.DELETE, null));
}
