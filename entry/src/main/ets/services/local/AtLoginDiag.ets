/*
 * 登录诊断（对齐工作台插件 entry_auth.login_admin / probe_me 的登录分支口径）：
 *   - 429 限流：读 retry_after_ms → 「Matrix 登录被限流（HTTP 429）……约 N 秒后可重试」
 *     （连续尝试/失败过多触发 homeserver 密码登录限流；不是账号密码错）
 *   - 401/403 归因：用同一槽的请求头探公开端点 GET {hs}/_matrix/client/versions——
 *       401/403 = 网关/地址层鉴权被拒（按该槽 basic / bearer / 服务自身认证给具体文案）；
 *       否则 = Matrix 账号或密码不正确
 *   - /me 401 三分：① 网关认证被拒（versions 探测 401/403）；② 每槽地址鉴权覆盖了
 *     Authorization（Controller 收不到 Matrix Bearer）；③ Matrix 身份被 Controller 拒绝
 *   - 共享登录：matrixPasswordLogin —— 设置页 POST /login 与添加账号 loginMatrix 同一实现
 *     （有序地址 failover / 固定档 pin 生效；401/403/429 确定性失败不换地址；
 *      其它 ≥400（5xx 等）换下一地址；全部失败 → http/network）
 * 文案全走 i18n（at_login_err_*）；token/密码只进请求头，不进日志。
 */
import { http } from '@kit.NetworkKit';
import { AtAddress, AtAddressAuth, AtConnection } from '../ConnectionStore';
import { DialResult, baseUrlOf, classifyError, headersForUrl, httpOnce, markWorking, orderedAddresses } from './AtLocalCore';
import { t, tf } from '../I18n';
import { numOf, objOf } from '../JsonUtil';

// 登录结果（kind：ok / rate_limited / auth / bad_json / missing / http / network）
export class MatrixLoginResult {
  ok: boolean = false;
  kind: string = '';
  status: number = 0;
  // rate_limited / auth：给用户看的定论文案（i18n）
  text: string = '';
  // http / network / bad_json：最后错误细节（HTTP 码 / 传输错误 / 响应片段）
  detail: string = '';
  retryAfter: number = 0;
  userId: string = '';
  accessToken: string = '';
  deviceId: string = '';
}

// retry_after_ms（毫秒）→ 秒：Math.floor(ms/1000)+1（同插件 int(ms // 1000) + 1）；
// 部分实现用 retry_after（秒）兜底；缺失/非法 → 0。
export function retryAfterSecondsOf(rawBody: string): number {
  try {
    const rec: Record<string, Object> | null = objOf(JSON.parse(rawBody) as Object);
    if (rec === null) {
      return 0;
    }
    const ms: number = numOf(rec, 'retry_after_ms', 0);
    if (ms > 0) {
      return Math.floor(ms / 1000) + 1;
    }
    const sec: number = numOf(rec, 'retry_after', 0);
    if (sec > 0) {
      return Math.ceil(sec);
    }
  } catch (e) {
    // 非 JSON 响应 = 无 retry_after
  }
  return 0;
}

// 网关/地址层鉴权被拒文案（按该槽认证类型）：basic / bearer / 服务自身认证（none）
export function gatewayAuthErrorText(base: string, auth: AtAddressAuth | null): string {
  const kind: string = auth !== null ? auth.type : 'none';
  if (kind === 'basic') {
    return tf($r('app.string.at_login_err_gw_basic'), base);
  }
  if (kind === 'bearer') {
    return tf($r('app.string.at_login_err_gw_bearer'), base);
  }
  return tf($r('app.string.at_login_err_gw_none'), base);
}

// 公开端点探测：GET {base}/_matrix/client/versions（带该槽地址鉴权头）。
// 401/403 = 请求在网关/地址层就被拒（不是 Matrix 账号问题）；探测异常/其它状态 → false（不改判）。
export async function versionsProbeDenied(addr: AtAddress, conn: AtConnection): Promise<boolean> {
  const base: string = baseUrlOf(addr.url);
  const headers: Record<string, string> = headersForUrl(addr.url, conn);
  try {
    const r: DialResult = await httpOnce({
      url: `${base}/_matrix/client/versions`,
      method: http.RequestMethod.GET,
      body: null,
      rawBody: null,
      contentType: null,
      headers: headers,
      connectMs: 8000,
      readMs: 8000,
      binary: false
    });
    return r.code === 401 || r.code === 403;
  } catch (e) {
    return false;
  }
}

// 登录 HTTP ≥400 分类（401/403 → versions 探针区分网关鉴权 vs 账密错；429 → 限流文案+秒数；
// 其它 ≥400 → kind=http 由调用方换地址/汇总）。
export async function classifyMatrixLoginFailure(hs: AtAddress, conn: AtConnection,
  code: number, rawBody: string): Promise<MatrixLoginResult> {
  const out: MatrixLoginResult = new MatrixLoginResult();
  out.status = code;
  if (code === 429) {
    out.kind = 'rate_limited';
    out.retryAfter = retryAfterSecondsOf(rawBody);
    const hint: string = out.retryAfter > 0
      ? tf($r('app.string.at_login_err_rate_retry'), out.retryAfter)
      : t($r('app.string.at_login_err_rate_later'));
    out.text = tf($r('app.string.at_login_err_rate_limited'), hint);
    return out;
  }
  if (code === 401 || code === 403) {
    out.kind = 'auth';
    if (await versionsProbeDenied(hs, conn)) {
      out.text = gatewayAuthErrorText(baseUrlOf(hs.url), hs.auth);
    } else {
      out.text = t($r('app.string.at_login_err_bad_creds'));
    }
    return out;
  }
  out.kind = 'http';
  out.detail = `HTTP ${code}`;
  return out;
}

// Matrix 账密登录（共享实现）：有序地址 failover；每地址带该槽地址鉴权头（headersForUrl）；
// 401/403/429 确定性失败（不换地址）；5xx/其它 ≥400 换下一地址；响应体非 JSON / 缺字段 → 定论。
export async function matrixPasswordLogin(conn: AtConnection, user: string, password: string): Promise<MatrixLoginResult> {
  const out: MatrixLoginResult = new MatrixLoginResult();
  const hss: AtAddress[] = orderedAddresses(conn, 'matrix');
  if (hss.length === 0) {
    out.kind = 'network';
    out.detail = t($r('app.string.at_cfg_login_matrix_missing'));
    return out;
  }
  const payload: Record<string, Object> = {};
  const ident: Record<string, Object> = {};
  ident['type'] = 'm.id.user';
  ident['user'] = user;
  payload['type'] = 'm.login.password';
  payload['identifier'] = ident;
  payload['password'] = password;
  payload['initial_device_display_name'] = 'AgentTeams Harmony';
  let lastError: string = t($r('app.string.at_local_no_address'));
  let lastStatus: number = 0;
  for (const hs of hss) {
    const headers: Record<string, string> = headersForUrl(hs.url, conn);
    let resp: DialResult | null = null;
    try {
      resp = await httpOnce({
        url: `${baseUrlOf(hs)}/_matrix/client/v3/login`,
        method: http.RequestMethod.POST,
        body: JSON.stringify(payload),
        rawBody: null,
        contentType: 'application/json',
        headers: headers,
        // 插件 matrix_client.py TIMEOUT=20 是标量（含建连的整请求预算）——
        // 拆 connect+read 两段，connect 同宽 20s 保证慢网络下不提前判死
        connectMs: 20000,
        readMs: 20000,
        binary: false
      });
    } catch (e) {
      // 网络级失败 → 换下一地址
      lastError = classifyError(e as Error);
      continue;
    }
    if (resp.code === 400 || resp.code === 401 || resp.code === 402 || resp.code === 403 ||
      resp.code === 429) {
      // 401/403/429（及 400/402 其它确定性失败）→ 分类定论，不换地址
      if (resp.code === 401 || resp.code === 403 || resp.code === 429) {
        return await classifyMatrixLoginFailure(hs, conn, resp.code, resp.text);
      }
      out.kind = 'http';
      out.status = resp.code;
      out.detail = `HTTP ${resp.code}`;
      return out;
    }
    if (resp.code >= 400) {
      // 5xx 等瞬时/其它：换下一地址
      lastStatus = resp.code;
      lastError = `HTTP ${resp.code}`;
      continue;
    }
    let data: Record<string, Object> | null = null;
    try {
      data = objOf(JSON.parse(resp.text) as Object);
    } catch (e) {
      data = null;
    }
    if (data === null) {
      out.kind = 'bad_json';
      out.detail = resp.text.slice(0, 200);
      return out;
    }
    const userId: string = strField(data, 'user_id');
    const accessToken: string = strField(data, 'access_token');
    const deviceId: string = strField(data, 'device_id');
    if (userId.length === 0 || accessToken.length === 0) {
      out.kind = 'missing';
      return out;
    }
    markWorking('matrix', hs.url);
    out.ok = true;
    out.kind = 'ok';
    out.userId = userId;
    out.accessToken = accessToken;
    out.deviceId = deviceId;
    return out;
  }
  out.kind = lastStatus > 0 ? 'http' : 'network';
  out.status = lastStatus;
  out.detail = lastError;
  return out;
}

// 本地小工具：取字符串字段（JsonUtil.strOf 的 Record 版；避免重复动态取值样板）
function strField(rec: Record<string, Object>, key: string): string {
  const v: Object | undefined = rec[key];
  return typeof v === 'string' ? v.trim() : '';
}

// /me 401 三分归因（对齐插件 probe_me）：
//   ① 网关/地址层鉴权被拒：controller 地址（统一入口 = entry 同址）的公开 versions 探针 401/403；
//   ② 每槽地址鉴权覆盖了 Authorization：该 controller 地址配了 basic / bearer 槽鉴权
//      （登录头与 Matrix Bearer 只能带一个 Authorization → /me 收不到 Bearer）；
//   ③ 其它：Matrix 身份被 Controller 拒绝。
// 返回给用户看的文案（i18n）；探测失败不改判（落 ③）。
export async function classifyMeUnauthorized(conn: AtConnection): Promise<string> {
  const ctl: AtAddress[] = orderedAddresses(conn, 'controller');
  for (const a of ctl) {
    if (await versionsProbeDenied(a, conn)) {
      return gatewayAuthErrorText(baseUrlOf(a.url), a.auth);
    }
  }
  for (const a of ctl) {
    if (a.auth !== null && (a.auth.type === 'basic' || a.auth.type === 'bearer')) {
      return t($r('app.string.at_login_err_me_slot_override'));
    }
  }
  return t($r('app.string.at_login_err_me_rejected'));
}
