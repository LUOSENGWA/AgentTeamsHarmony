/*
 * 本地插件 · 配置域 · 地址探测与分步诊断
 * 四族探针（matrix/controller/sglang/gateway）+ TCP/TLS/HTTP 三步诊断（插件 diagnose_target 口径）
 * + 质询分诊/重试/同组交叉核对/最快可达选优。
 */
import { http, socket } from '@kit.NetworkKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import atls from 'libatls.so';
import {
  DialResult,
  FamilyKey,
  atlsTlsProbe,
  challengeHint,
  classifyError,
  getWorking,
  httpOnce,
  markWorking,
  sleepMs
} from '../AtLocalCore';
import { AUTH_LOG_DOMAIN, AUTH_LOG_TAG, DiagReport, DiagStep, HostPort, ProbeRow, WireAuth } from './cfgTypes';
import { authHeaderSummary, authHeadersOf, authLabel, authObjSummary } from './cfgAuth';
import { redactUrlForLog } from '../../LogRedact';
import { t, tf } from '../../I18n';

// 探测地址形态固定为 scheme://host[:port]（无 userinfo/查询），手工解析
function urlHostPort(raw: string): HostPort {
  const s: string = raw.trim();
  let tls: boolean = s.startsWith('https://');
  let rest: string = s;
  if (tls) {
    rest = s.slice('https://'.length);
  } else if (s.startsWith('http://')) {
    rest = s.slice('http://'.length);
  }
  const hostFull: string = rest.split('/')[0];
  const ci: number = hostFull.lastIndexOf(':');
  if (ci > 0) {
    const p: number = parseInt(hostFull.slice(ci + 1));
    if (!isNaN(p) && p > 0 && p <= 65535) {
      return { host: hostFull.slice(0, ci), port: p, tls: tls };
    }
  }
  return { host: hostFull, port: tls ? 443 : 80, tls: tls };
}

function diagEnvText(): string {
  return tf($r('app.string.at_probe_env'), deviceInfo.brand, deviceInfo.productModel,
    deviceInfo.osFullName, atls.version());
}

function diagTimestamp(): string {
  const d: Date = new Date();
  const p = (n: number): string => n.toString().padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ` +
    `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
}

function diagFinish(steps: DiagStep[]): DiagReport {
  return { steps: steps, env: diagEnvText(), at: diagTimestamp() };
}

// 裸 TCP 连接（DNS+TCP；连接后 getRemoteAddress 反查实际解析到的 IP——
// 命中 198.18.0.0/15 或 fdfe:dcba:9876::/48 即 fake-ip 劫持，detail 直接标注）
async function diagStepTcp(hp: HostPort, timeoutMs: number): Promise<DiagStep> {
  const name: string = t($r('app.string.at_probe_tcp_name'));
  const sock: socket.TCPSocket = socket.constructTCPSocketInstance();
  const t0: number = Date.now();
  try {
    await sock.connect({ address: { address: hp.host, port: hp.port }, timeout: timeoutMs });
    let detail: string = '';
    try {
      const ra: socket.NetAddress = await sock.getRemoteAddress();
      const ip: string = ra.address;
      detail = tf($r('app.string.at_probe_tcp_resolved'), ip);
      if (ip.indexOf('198.18.') === 0 || ip.indexOf('fdfe:dcba:9876') === 0) {
        detail += t($r('app.string.at_probe_tcp_fake_ip'));
      }
    } catch (e) {
      // getRemoteAddress 失败不影响本步判定（连接已成功）
    }
    return { name: name, ok: true, ms: Date.now() - t0, detail: detail };
  } catch (e) {
    return { name: name, ok: false, ms: Date.now() - t0, detail: classifyError(e as Error) };
  } finally {
    try {
      sock.close();
    } catch (e) {
      // 关闭失败不影响诊断结果
    }
  }
}

// TLS 握手（atls 原生栈完成握手，CA 信任根与主拨号路径同一份内置 Mozilla 包；
// 成功返回协商协议/套件作结案证据；失败文案复用 classifyError 的 TLS 分类）
async function diagStepTls(hp: HostPort, timeoutMs: number): Promise<DiagStep> {
  const name: string = t($r('app.string.at_probe_tls_name'));
  const t0: number = Date.now();
  try {
    const r = await atlsTlsProbe(hp.host, hp.port, timeoutMs);
    return { name: name, ok: true, ms: Date.now() - t0, detail: tf($r('app.string.at_probe_tls_ok'), r.protocol, r.cipher) };
  } catch (e) {
    return { name: name, ok: false, ms: Date.now() - t0, detail: classifyError(e as Error) };
  }
}

// HTTP 全量请求（atls 主拨号路径，收到响应即连通；401/403 同样记 ok——与主探针同口径）
async function diagStepHttp(url: string, timeoutMs: number): Promise<DiagStep> {
  const name: string = t($r('app.string.at_probe_http_name'));
  const t0: number = Date.now();
  try {
    const r: DialResult = await httpOnce({
      url: url,
      method: http.RequestMethod.GET,
      body: null,
      rawBody: null,
      contentType: null,
      headers: {},
      connectMs: timeoutMs,
      readMs: timeoutMs,
      binary: false
    });
    return { name: name, ok: true, ms: Date.now() - t0, detail: tf($r('app.string.at_probe_http_any'), r.code) };
  } catch (e) {
    return { name: name, ok: false, ms: Date.now() - t0, detail: classifyError(e as Error) };
  }
}

export async function diagTarget(url: string, timeoutMs: number): Promise<DiagReport | null> {
  const hp: HostPort = urlHostPort(url);
  if (hp.host.length === 0) {
    return null;
  }
  const steps: DiagStep[] = [];
  const s1: DiagStep = await diagStepTcp(hp, timeoutMs);
  steps.push(s1);
  if (!s1.ok) {
    return diagFinish(steps);
  }
  let s2: DiagStep;
  if (hp.tls) {
    s2 = await diagStepTls(hp, timeoutMs);
  } else {
    s2 = { name: t($r('app.string.at_probe_tls_name')), ok: true, ms: -1, detail: t($r('app.string.at_probe_tls_skip')) };
  }
  steps.push(s2);
  if (!s2.ok) {
    return diagFinish(steps);
  }
  const s3: DiagStep = await diagStepHttp(url.replace(/\/+$/, ''), timeoutMs);
  steps.push(s3);
  return diagFinish(steps);
}

export function attachDiag(rows: ProbeRow[], diags: (DiagReport | null)[]): void {
  const n: number = Math.min(rows.length, diags.length);
  for (let i = 0; i < n; i++) {
    rows[i].diag = diags[i];
  }
}

// 401/403 质询三看分诊（selfcheck 口径：WWW-Authenticate / 空体 vs JSON 体）
function challengeOf(code: number, wwwAuth: string, bodyText: string): string {
  if (code === 403) {
    return 'forbidden';
  }
  if (code !== 401) {
    return '';
  }
  if (wwwAuth.toLowerCase().startsWith('basic')) {
    return 'basic';
  }
  if (bodyText.trim().length === 0) {
    return 'key';
  }
  try {
    JSON.parse(bodyText);
    return 'token';
  } catch (e) {
    return 'key';
  }
}

function failRow(url: string, auth: WireAuth | null, detail: string): ProbeRow {
  const r: ProbeRow = {
    url: url, ok: false, httpOk: false, ms: -1,
    detail: detail, challenge: '', auth: authLabel(auth)
  };
  return r;
}

export async function probeMatrix(url: string, auth: WireAuth | null, timeoutMs: number): Promise<ProbeRow> {
  const base: string = url.replace(/\/+$/, '');
  const t0: number = Date.now();
  try {
    const r: DialResult = await httpOnce({
      url: `${base}/_matrix/client/versions`,
      method: http.RequestMethod.GET,
      body: null,
      rawBody: null,
      contentType: null,
      headers: authHeadersOf(auth),
      connectMs: timeoutMs,
      readMs: timeoutMs,
      binary: false
    });
    const ms: number = Date.now() - t0;
    if (r.code < 400) {
      const row: ProbeRow = {
        url: url, ok: true, httpOk: true, ms: ms,
        detail: tf($r('app.string.at_probe_matrix_ok'), r.code), challenge: '', auth: authLabel(auth)
      };
      return row;
    }
    if (r.code === 401 || r.code === 403) {
      // 401/403 = TLS 已通、服务在响应——连通（需要鉴权），不是失败
      hilog.warn(AUTH_LOG_DOMAIN, AUTH_LOG_TAG, 'probe matrix %{public}s -> %{public}d %{public}s %{public}s www=%{public}s server=%{public}s',
        redactUrlForLog(url), r.code, authHeaderSummary(authHeadersOf(auth)), authObjSummary(auth),
        r.wwwAuthenticate, r.server);
      const ch: string = challengeOf(r.code, r.wwwAuthenticate, r.text);
      const row: ProbeRow = {
        url: url, ok: true, httpOk: false, ms: ms,
        detail: tf($r('app.string.at_probe_connected_auth'), r.code, challengeHint(ch, auth !== null)),
        challenge: ch, auth: authLabel(auth)
      };
      return row;
    }
    const row: ProbeRow = {
      url: url, ok: true, httpOk: false, ms: ms,
      detail: tf($r('app.string.at_probe_connected_bad'), r.code), challenge: '', auth: authLabel(auth)
    };
    return row;
  } catch (e) {
    return failRow(url, auth, classifyError(e as Error));
  }
}

export async function probeController(url: string, token: string, auth: WireAuth | null,
  timeoutMs: number): Promise<ProbeRow> {
  const base: string = url.replace(/\/+$/, '');
  const headers: Record<string, string> = {};
  if (token.length > 0) {
    headers['Authorization'] = `Bearer ${token}`;
  }
  // 覆盖凭据整体替换 Authorization（basic 门地址不带 Bearer——首拨必 401）
  const ah: Record<string, string> = authHeadersOf(auth);
  for (const k of Object.keys(ah)) {
    headers[k] = ah[k];
  }
  const t0: number = Date.now();
  try {
    const r: DialResult = await httpOnce({
      url: `${base}/healthz`,
      method: http.RequestMethod.GET,
      body: null,
      rawBody: null,
      contentType: null,
      headers: headers,
      connectMs: timeoutMs,
      readMs: timeoutMs,
      binary: false
    });
    const ms: number = Date.now() - t0;
    if (r.code < 400) {
      const row: ProbeRow = {
        url: url, ok: true, httpOk: true, ms: ms,
        detail: tf($r('app.string.at_probe_ctl_ok'), r.code), challenge: '', auth: authLabel(auth)
      };
      hilog.info(AUTH_LOG_DOMAIN, AUTH_LOG_TAG, 'probe ctl %{public}s -> %{public}d ok %{public}s %{public}s server=%{public}s',
        redactUrlForLog(url), r.code, authHeaderSummary(headers), authObjSummary(auth), r.server);
      return row;
    }
    if (r.code === 401 || r.code === 403) {
      hilog.warn(AUTH_LOG_DOMAIN, AUTH_LOG_TAG, 'probe ctl %{public}s -> %{public}d %{public}s %{public}s www=%{public}s server=%{public}s',
        redactUrlForLog(url), r.code, authHeaderSummary(headers), authObjSummary(auth),
        r.wwwAuthenticate, r.server);
      const ch: string = challengeOf(r.code, r.wwwAuthenticate, r.text);
      const row: ProbeRow = {
        url: url, ok: true, httpOk: false, ms: ms,
        detail: tf($r('app.string.at_probe_connected_auth'), r.code, challengeHint(ch, auth !== null)),
        challenge: ch, auth: authLabel(auth)
      };
      return row;
    }
    const row: ProbeRow = {
      url: url, ok: true, httpOk: false, ms: ms,
      detail: tf($r('app.string.at_probe_gw_body'), r.code, r.text.slice(0, 100)), challenge: '', auth: authLabel(auth)
    };
    return row;
  } catch (e) {
    return failRow(url, auth, classifyError(e as Error));
  }
}

export async function probeSglang(url: string, auth: WireAuth | null, timeoutMs: number): Promise<ProbeRow> {
  if (url.length === 0) {
    return failRow(url, auth, t($r('app.string.at_probe_sglang_missing')));
  }
  const base: string = url.replace(/\/+$/, '');
  const t0: number = Date.now();
  try {
    const r: DialResult = await httpOnce({
      url: `${base}/v1/loads`,
      method: http.RequestMethod.GET,
      body: null,
      rawBody: null,
      contentType: null,
      headers: authHeadersOf(auth),
      connectMs: timeoutMs,
      readMs: timeoutMs,
      binary: false
    });
    const ms: number = Date.now() - t0;
    if (r.code < 400) {
      const row: ProbeRow = {
        url: url, ok: true, httpOk: true, ms: ms,
        detail: `HTTP ${r.code}`, challenge: '', auth: authLabel(auth)
      };
      return row;
    }
    const ch: string = challengeOf(r.code, r.wwwAuthenticate, r.text);
    const row: ProbeRow = {
      url: url, ok: r.code === 401 || r.code === 403, httpOk: false, ms: -1,
      detail: tf($r('app.string.at_probe_gw_connected'), r.code, challengeHint(ch, auth !== null)),
      challenge: ch, auth: authLabel(auth)
    };
    return row;
  } catch (e) {
    return failRow(url, auth, classifyError(e as Error));
  }
}

export async function probeGateway(url: string, auth: WireAuth | null, sessionCookie: string,
  timeoutMs: number): Promise<ProbeRow> {
  if (url.length === 0) {
    return failRow(url, auth, t($r('app.string.at_probe_gw_missing')));
  }
  const base: string = url.replace(/\/+$/, '');
  const t0: number = Date.now();
  try {
    const r: DialResult = await httpOnce({
      url: `${base}/`,
      method: http.RequestMethod.GET,
      body: null,
      rawBody: null,
      contentType: null,
      headers: authHeadersOf(auth),
      connectMs: timeoutMs,
      readMs: timeoutMs,
      binary: false
    });
    const ms: number = Date.now() - t0;
    if (r.code >= 500) {
      // 外网 console 地址多为隧道暴露——503 = 隧道活着但后端 Console 暂不可用
      const row: ProbeRow = {
        url: url, ok: true, httpOk: false, ms: ms,
        detail: tf($r('app.string.at_probe_gw_console_503'), r.code),
        challenge: '', auth: authLabel(auth)
      };
      return row;
    }
    let detail: string = tf($r('app.string.at_probe_gw_ok'), r.code);
    if (sessionCookie.length > 0) {
      // 持有会话 → 顺带自检会话有效性（失败不拖可达判定）
      try {
        const cookieH: Record<string, string> = {};
        cookieH['Cookie'] = sessionCookie;
        const sr: DialResult = await httpOnce({
          url: `${base}/v1/ai/routes`,
          method: http.RequestMethod.GET,
          body: null,
          rawBody: null,
          contentType: null,
          headers: cookieH,
          connectMs: timeoutMs,
          readMs: timeoutMs,
          binary: false
        });
        if (sr.code === 200) {
          detail += t($r('app.string.at_probe_gw_session_ok'));
        } else if (sr.code === 401 || sr.code === 403) {
          detail += t($r('app.string.at_probe_gw_session_expired'));
        } else if (sr.code === 404) {
          detail += t($r('app.string.at_probe_gw_session_unsupported'));
        }
      } catch (e) {
        // 会话自检失败不影响可达判定
      }
    }
    const row: ProbeRow = {
      url: url, ok: true, httpOk: true, ms: ms,
      detail: detail, challenge: '', auth: authLabel(auth)
    };
    return row;
  } catch (e) {
    return failRow(url, auth, classifyError(e as Error));
  }
}

// 探测失败重试一次（300ms 后）——切网瞬间的瞬断不应被判 ❌；
// 超时烧满（≥80% 预算）= 确定性死地址，重试只翻倍成本 → 跳过
export async function probeWithRetry(probe: () => Promise<ProbeRow>, timeoutMs: number): Promise<ProbeRow> {
  const t0: number = Date.now();
  const r1: ProbeRow = await probe();
  if (r1.ok) {
    return r1;
  }
  if (Date.now() - t0 >= timeoutMs * 0.8) {
    return r1;
  }
  await sleepMs(300);
  return probe();
}

// 同组交叉核对（插件 14.34）：同族另一地址 200 可达（同凭据）时，401 行的
// 「凭据被拒」改为「更可能是隧道/网关瞬时故障」——外网隧道瞬断时边缘网关可能直接 401
export function crossCheck(rows: ProbeRow[]): void {
  let anyOk: boolean = false;
  for (const r of rows) {
    if (r.ok && r.httpOk) {
      anyOk = true;
      break;
    }
  }
  if (!anyOk) {
    return;
  }
  for (const r of rows) {
    if (r.httpOk === false && (r.challenge === 'basic' || r.challenge === 'key') &&
      r.detail.indexOf('401') >= 0) {
      r.detail += t($r('app.string.at_probe_cross_note'));
    }
  }
}

// 延迟排序选最优并写 working cache（插件 _select_and_mark：401/403 无资格；
// 固定档显示层跟固定值；防抖滞回=差值 > max(100ms, 当前 30%) 才切换）
export function selectAndMark(family: FamilyKey, rows: ProbeRow[], pinned: string): string {
  const okRows: ProbeRow[] = [];
  for (const r of rows) {
    if (r.ok && r.httpOk && r.ms >= 0) {
      okRows.push(r);
    }
  }
  if (okRows.length === 0) {
    return '';
  }
  if (pinned.length > 0) {
    for (const r of okRows) {
      if (r.url === pinned) {
        markWorking(family, pinned);
        return pinned;
      }
    }
  }
  let best: ProbeRow = okRows[0];
  for (const r of okRows) {
    if (r.ms < best.ms) {
      best = r;
    }
  }
  const current: string = getWorking(family);
  if (current.length > 0) {
    let curRow: ProbeRow | null = null;
    for (const r of okRows) {
      if (r.url === current) {
        curRow = r;
        break;
      }
    }
    if (curRow === null) {
      // 当前生效地址本轮不可达 → 切最快
      markWorking(family, best.url);
      return best.url;
    }
    const cur: ProbeRow = curRow;
    if (best.url !== current) {
      const gap: number = cur.ms - best.ms;
      const threshold: number = Math.max(100, 0.3 * cur.ms);
      if (gap <= threshold) {
        return current;   // 差异不显著，保持（防抖）
      }
    }
  }
  markWorking(family, best.url);
  return best.url;
}
