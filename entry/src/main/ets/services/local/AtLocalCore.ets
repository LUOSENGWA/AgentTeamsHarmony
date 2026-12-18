/*
 * 本地插件 · 拨号核心库（AtLocalCore）
 *
 * 去掉 QwenPaw 实例后的客户端直拨。1:1 移植 Python 插件的拨号语义，保证多地址故障
 * 切换、按地址凭据覆盖、固定地址模式、错误分类文案与插件行为一致：
 *   - 代理环（approval 代理语义）：每地址 2 次尝试，传输层失败 300ms 退避后重试同址；
 *     首个「确定性错误」（写请求 >=400 / 读请求非可切换码）直接透传；
 *     读请求 401/403/408/429/>=500 继续下一地址；地址穷尽时取首个 HTTP 错误透传，
 *     全无 HTTP 响应则 502「所有地址请求失败：{原因}{固定地址提示}」
 *   - 地址排序：固定内网/外网 = 单地址不切换（lan=第 0 个 / wan=第 1 个，越界回退第 0 个）；
 *     自动 = 健康缓存优先 → 配置顺序
 *   - 按地址凭据：全 URL（去尾部斜杠）精确匹配 → basic（Base64 用户名:密码）/ bearer
 *   - 错误分类：中文诊断文案（连接超时 / 响应超时 / DNS / 拒连 / TLS 证书 / TLS 握手 / 兜底）
 */

import { http } from '@kit.NetworkKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AtAddress,
  AtAddressAuth,
  AtConnection
} from '../ConnectionStore';
import atls, { AtlsProbeResult, AtlsRequestOpts, AtlsResponse } from 'libatls.so';
import { t, tf } from '../I18n';

const CORE_LOG_DOMAIN: number = 0xFF00;
const CORE_LOG_TAG: string = 'atCore';

// 本地拨号统一响应（替代原 QwenPaw 代理的 http.HttpResponse；result = 文本或二进制）
export interface AtResp {
  responseCode: number;
  result: string | ArrayBuffer;
  contentType: string;
  // 响应 ETag（runtime-config 乐观锁 If-Match 用；其余端点空串）
  etag?: string;
}

// 传输层失败（连不上 / 超时 / DNS / TLS），区别于 HTTP 响应
export class AtTransportError extends Error {
  code: number = 0;

  constructor(code: number, message: string) {
    super(message);
    this.code = code;
  }
}

// ---------- 纯函数工具（Python urllib 口径移植） ----------

const ALWAYS_SAFE: string = 'A-Za-z0-9-._~';

// quote(s, safe)：UTF-8 逐字节百分号编码（大写十六进制）；恒安全集 + safe 集不编码
export function quote(s: string, safe: string): string {
  const bytes: Uint8Array = utf8ToBytes(s);
  let out: string = '';
  for (let i = 0; i < bytes.length; i++) {
    const c: number = bytes[i];
    const ch: string = String.fromCharCode(c);
    if (c < 128 && (ALWAYS_SAFE.indexOf(ch) >= 0 || (c >= 48 && c <= 57) ||
      (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || safe.indexOf(ch) >= 0)) {
      out += ch;
    } else {
      out += `%${c.toString(16).toUpperCase().padStart(2, '0')}`;
    }
  }
  return out;
}

// base64（标准字母表 + 填充；24 位 → 4×6 位：c1=b0>>2 / c2=(b0&3)<<4|b1>>4 /
// c3=(b1&0x0F)<<2|b2>>6 / c4=b2&0x3F）——Basic 认证用
export function base64Encode(bytes: Uint8Array): string {
  const ALPHABET: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  let out: string = '';
  const n: number = bytes.length;
  for (let i = 0; i < n; i += 3) {
    const b0: number = bytes[i];
    const has1: boolean = i + 1 < n;
    const has2: boolean = i + 2 < n;
    const b1: number = has1 ? bytes[i + 1] : 0;
    const b2: number = has2 ? bytes[i + 2] : 0;
    out += ALPHABET.charAt(b0 >> 2);
    out += ALPHABET.charAt(((b0 & 3) << 4) | (b1 >> 4));
    out += has1 ? ALPHABET.charAt(((b1 & 0x0F) << 2) | (b2 >> 6)) : '=';
    out += has2 ? ALPHABET.charAt(b2 & 0x3F) : '=';
  }
  return out;
}

// 纯 UTF-8 编码（charCode 遍历 + 代理对合并，1/2/3/4 字节分支）。
// 不用平台 util.TextEncoder：纯实现零平台依赖，非 ASCII 行为确定性可离线验证
// （中文 SKILL.md / multipart 字段等路径依赖其字节级正确）
export function utf8ToBytes(s: string): Uint8Array {
  let len: number = 0;
  for (let i = 0; i < s.length; i++) {
    const c: number = s.charCodeAt(i);
    if (c < 0x80) {
      len += 1;
    } else if (c < 0x800) {
      len += 2;
    } else if (c >= 0xD800 && c < 0xDC00) {
      i++; // 高代理项：低代理项并入同一条 4 字节序列
      len += 4;
    } else {
      len += 3;
    }
  }
  const bytes: Uint8Array = new Uint8Array(len);
  let p: number = 0;
  for (let i = 0; i < s.length; i++) {
    const c: number = s.charCodeAt(i);
    if (c < 0x80) {
      bytes[p++] = c;
    } else if (c < 0x800) {
      bytes[p++] = 0xC0 | (c >> 6);
      bytes[p++] = 0x80 | (c & 0x3F);
    } else if (c >= 0xD800 && c < 0xDC00) {
      let cp: number = 0xFFFD;
      if (i + 1 < s.length) {
        const lo: number = s.charCodeAt(i + 1);
        if (lo >= 0xDC00 && lo < 0xE000) {
          cp = 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00);
          i++;
        }
      }
      bytes[p++] = 0xF0 | (cp >> 18);
      bytes[p++] = 0x80 | ((cp >> 12) & 0x3F);
      bytes[p++] = 0x80 | ((cp >> 6) & 0x3F);
      bytes[p++] = 0x80 | (cp & 0x3F);
    } else {
      bytes[p++] = 0xE0 | (c >> 12);
      bytes[p++] = 0x80 | ((c >> 6) & 0x3F);
      bytes[p++] = 0x80 | (c & 0x3F);
    }
  }
  return bytes;
}

export function utf8FromBytes(buf: ArrayBuffer): string {
  return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
}

export function sleepMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => {
      resolve();
    }, ms);
  });
}

// ---------- 低层单次请求 ----------

export interface DialOpts {
  url: string;
  method: http.RequestMethod;
  body: string | null;
  rawBody: ArrayBuffer | null;
  contentType: string | null;
  headers: Record<string, string>;
  connectMs: number;
  readMs: number;
  binary: boolean;
  // 在途请求取消槽（长驻任务如 sync 重启时取消，对齐插件 task.cancel() 语义）
  reqRef?: RequestRef;
}

// 在途请求取消槽（httpOnce 发起后回填取消函数，调用方调用即取消；
// 完成/失败后清空。atls 取消 = C 侧取消位轮询，粒度 ≤200ms）
export interface RequestRef {
  cancel: (() => void) | null;
}

export interface DialResult {
  code: number;
  text: string;
  bytes: ArrayBuffer | null;
  contentType: string;
  // 401/403 挑战分诊用（selfcheck 三看：WWW-Authenticate / 空体 / JSON 体）
  wwwAuthenticate: string;
  // Higress Console /session/login 的会话 Cookie 来源
  setCookie: string;
  // 响应 Server 头（401 时判别真网关 Caddy 还是中间设备应答）
  server: string;
  // 响应 ETag（runtime-config 乐观锁 token；其余构造点可省略）
  etag?: string;
}

// 单次 HTTP（传输层失败抛 AtTransportError；HTTP 响应原样返回，不判 2xx）
// 传输层 = atls 原生栈（OpenSSL 3.5.9，规格见 cpp/atls_http.h 头注释）：
// 3xx 跟跳 ≤20、Set-Cookie 原样捕获、单请求单连接（Connection: close）。
// 系统 http 的 TLS 栈（OpenSSL 3.0 代 + h2 ALPN + CBC/DHE 套件）在部分网络链路
// 上握手会被中断，atls 的 OpenSSL 3.5 代栈可正常建连。
export async function httpOnce(opts: DialOpts): Promise<DialResult> {
  // 网络计数埋点：path 归一化（去 query → 去 origin；url 可为相对或绝对），只记路径不记敏感参数
  const pathNorm: string = (opts.url.split('?')[0]).replace(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/[^/]+/, '');
  hilog.info(CORE_LOG_DOMAIN, 'atNetCount', '%{public}s', pathNorm);
  let slotId: number = -1;
  if (opts.reqRef !== undefined) {
    slotId = atls.beginCancelSlot();
    opts.reqRef.cancel = (): void => {
      atls.cancelRequest(slotId);
    };
  }
  try {
    const header: Record<string, string> = {};
    for (const k of Object.keys(opts.headers)) {
      header[k] = opts.headers[k];
    }
    if (opts.contentType !== null && opts.contentType.length > 0 &&
      (opts.body !== null || opts.rawBody !== null)) {
      header['Content-Type'] = opts.contentType;
    }
    const resp = await atlsRequest({
      url: opts.url,
      method: opts.method as string,
      headers: header,
      bodyText: opts.body,
      bodyBytes: opts.rawBody,
      connectMs: opts.connectMs,
      readMs: opts.readMs,
      cancelId: slotId
    });
    const h: Record<string, string> = resp.headers;
    const out: DialResult = {
      code: resp.status,
      text: '',
      bytes: null,
      contentType: h['content-type'] !== undefined ? h['content-type'] : '',
      wwwAuthenticate: h['www-authenticate'] !== undefined ? h['www-authenticate'] : '',
      setCookie: resp.setCookies.length > 0 ? resp.setCookies[0] : '',
      server: h['server'] !== undefined ? h['server'] : '',
      etag: h['etag'] !== undefined ? h['etag']
        : (h['ETag'] !== undefined ? h['ETag'] : '')
    };
    const body: ArrayBuffer | null = resp.body;
    if (opts.binary) {
      if (body !== null) {
        out.bytes = body;
        // 非 2xx 的二进制响应也要能读出错误详情（JSON detail 等）
        if (out.code >= 400) {
          out.text = utf8FromBytes(body);
        }
      }
    } else {
      if (body !== null) {
        out.text = utf8FromBytes(body);
      }
    }
    return out;
  } catch (e) {
    const be = e as BusinessError;
    const code: number = typeof be.code === 'number' ? be.code : 0;
    const msg: string = typeof be.message === 'string' && be.message.length > 0 ? be.message : String(e);
    throw new AtTransportError(code, msg);
  } finally {
    if (opts.reqRef !== undefined) {
      opts.reqRef.cancel = null;
    }
  }
}

// 原生边界包装：静态类型推断链不覆盖原生 d.ts 的方法返回类型，
// 显式 Promise 返回类型是 await-thenable 判定所需
export function atlsRequest(opts: AtlsRequestOpts): Promise<AtlsResponse> {
  return atls.request(opts);
}

export function atlsTlsProbe(host: string, port: number, timeoutMs: number): Promise<AtlsProbeResult> {
  return atls.tlsProbe(host, port, timeoutMs);
}

// DialResult → AtResp（二进制成功取字节，其余取文本）
function toAtResp(r: DialResult, binary: boolean): AtResp {
  const etag: string = r.etag !== undefined ? r.etag : '';
  if (binary && r.bytes !== null && r.code < 400) {
    return { responseCode: r.code, result: r.bytes, contentType: r.contentType, etag: etag };
  }
  return { responseCode: r.code, result: r.text, contentType: r.contentType, etag: etag };
}

// ---------- 响应构造（FastAPI 形状：错误 = {"detail": ...}） ----------

export function errorResp(code: number, detail: string): AtResp {
  const body: Record<string, string> = {};
  body['detail'] = detail;
  return { responseCode: code, result: JSON.stringify(body), contentType: 'application/json' };
}

export function jsonOk(data: Object): AtResp {
  return { responseCode: 200, result: JSON.stringify(data), contentType: 'application/json' };
}

// ---------- 地址排序 / 固定模式 / 健康缓存（router 语义） ----------

export type FamilyKey = 'matrix' | 'controller' | 'sglang' | 'gateway';

const workingCache: Record<string, string> = {
  'matrix': '',
  'controller': '',
  'sglang': '',
  'gateway': ''
};

export function familyList(conn: AtConnection, family: FamilyKey): AtAddress[] {
  if (family === 'matrix') {
    return conn.matrixHomeservers;
  }
  if (family === 'controller') {
    return conn.controllerUrls;
  }
  if (family === 'sglang') {
    return conn.sglangUrls;
  }
  return conn.gatewayAdminUrls;
}

// 空槽（hole）：表单那一行未填写——列表保槽位不压紧，但不可拨号。
// 所有拨号路径一律经 nonHole 过滤，空槽永不发出请求。
export function isHole(a: AtAddress): boolean {
  return a.url.trim().length === 0;
}

export function nonHole(list: AtAddress[]): AtAddress[] {
  const out: AtAddress[] = [];
  for (const a of list) {
    if (a.url.trim().length > 0) {
      out.push(a);
    }
  }
  return out;
}

// 固定模式下实际生效的地址（lan=槽位 0 / wan=槽位 1；槽位空/缺 = 回退首个非空，
// 与插件压紧列表的 idx 语义 1:1；auto = 空串）
export function pinnedUrl(conn: AtConnection, family: FamilyKey): string {
  const slots: AtAddress[] = familyList(conn, family);
  if (conn.addressMode === 'lan' || conn.addressMode === 'wan') {
    const idx: number = conn.addressMode === 'lan' ? 0 : 1;
    if (idx < slots.length && slots[idx].url.trim().length > 0) {
      return slots[idx].url;
    }
    const eff: AtAddress[] = nonHole(slots);
    return eff.length > 0 ? eff[0].url : '';
  }
  return '';
}

// 固定模式失败时的附加提示（auto 无）
export function pinnedNote(conn: AtConnection, family: FamilyKey): string {
  const pinned: string = pinnedUrl(conn, family);
  if (pinned.length === 0) {
    return '';
  }
  const label: string = conn.addressMode === 'wan'
    ? t($r('app.string.at_settings_addrmode_wan'))
    : t($r('app.string.at_settings_addrmode_lan'));
  return tf($r('app.string.at_local_pinned_note'), label);
}

// 有序地址：固定 = 单地址；自动 = 健康缓存优先 → 配置顺序（空槽经 nonHole 剔除）
export function orderedAddresses(conn: AtConnection, family: FamilyKey): AtAddress[] {
  const list: AtAddress[] = nonHole(familyList(conn, family));
  if (list.length === 0) {
    return [];
  }
  const pinned: string = pinnedUrl(conn, family);
  if (pinned.length > 0) {
    for (const a of list) {
      if (a.url === pinned) {
        return [a];
      }
    }
    return [list[0]];
  }
  const w: string = workingCache[family];
  if (w.length > 0) {
    const out: AtAddress[] = [];
    let hit: boolean = false;
    for (const a of list) {
      if (a.url === w) {
        out.push(a);
        hit = true;
      }
    }
    for (const a of list) {
      if (a.url !== w) {
        out.push(a);
      }
    }
    if (hit) {
      return out;
    }
  }
  return list;
}

// 验证拨号顺序（插件 _ordered_ctl_urls 语义）：全列表、working-cache（最后已知
// 可达）优先——**不应用固定档 pin**：固定地址挂死时验证仍有多条路径可试
// （orderedAddresses 在 lan/wan 档只返回 [pinned]，验证类端点不得用它）。
export function verifyOrderAddresses(conn: AtConnection, family: FamilyKey): AtAddress[] {
  const list: AtAddress[] = nonHole(familyList(conn, family));
  if (list.length === 0) {
    return [];
  }
  const w: string = workingCache[family];
  if (w.length > 0) {
    const out: AtAddress[] = [];
    let hit: boolean = false;
    for (const a of list) {
      if (a.url === w) {
        out.push(a);
        hit = true;
      }
    }
    if (hit) {
      for (const a of list) {
        if (a.url !== w) {
          out.push(a);
        }
      }
      return out;
    }
  }
  return list;
}

export function markWorking(family: FamilyKey, url: string): void {
  workingCache[family] = url;
}

export function getWorking(family: FamilyKey): string {
  return workingCache[family];
}

// 单地址选择（无切换；插件 _pick_address 语义）
export function pickAddress(conn: AtConnection, family: FamilyKey): AtAddress | null {
  const list: AtAddress[] = orderedAddresses(conn, family);
  return list.length > 0 ? list[0] : null;
}

// effective 地址串（/config 展示：固定档=固定值；auto=健康缓存优先、miss 回退首个）
export function effectiveUrl(conn: AtConnection, family: FamilyKey): string {
  const a: AtAddress | null = pickAddress(conn, family);
  return a !== null ? a.url : '';
}

// ---------- 被动鉴权态（对应插件 sync_watcher.auth_status / router._console_session_expired）----------

// Matrix token 登录态：sync 长轮询收到 401+auth errcode 时 SyncEngine 置 invalid
let matrixAuthStatus: string = 'valid';

export function setMatrixAuthStatus(s: string): void {
  matrixAuthStatus = s;
}

export function getMatrixAuthStatus(): string {
  return matrixAuthStatus;
}

// Higress Console 会话被动判死：网关面 401 置位，重新验证/续期清零
let consoleSessionExpired: boolean = false;

export function setConsoleSessionExpired(expired: boolean): void {
  consoleSessionExpired = expired;
}

export function getConsoleSessionExpired(): boolean {
  return consoleSessionExpired;
}

export function baseUrlOf(a: string | AtAddress): string {
  const u: string = (typeof a === 'string' ? a : a.url).replace(/\/+$/, '');
  if (u.length === 0) {
    return '';
  }
  // 地址无协议时补默认 http（用户可输入 host:port）；全部拨号经此单一漏斗
  return /^https?:\/\//i.test(u) ? u : `http://${u}`;
}

// ---------- 按地址凭据（config auth_for_url / headers_with_auth 语义） ----------

// 全 URL 精确匹配（去尾部斜杠）→ 该地址的覆盖凭据；无 = null
function authForUrl(url: string, conn: AtConnection): AtAddressAuth | null {
  const target: string = url.replace(/\/+$/, '');
  const families: FamilyKey[] = ['matrix', 'controller', 'sglang', 'gateway'];
  for (const f of families) {
    for (const a of familyList(conn, f)) {
      if (a.url.replace(/\/+$/, '') === target && a.auth !== null) {
        return a.auth;
      }
    }
  }
  return null;
}

export function headersForUrl(url: string, conn: AtConnection): Record<string, string> {
  const auth: AtAddressAuth | null = authForUrl(url, conn);
  if (auth === null) {
    return {};
  }
  const out: Record<string, string> = {};
  if (auth.type === 'basic') {
    const raw: string = `${auth.username}:${auth.secret}`;
    const b: Uint8Array = utf8ToBytes(raw);
    hilog.info(CORE_LOG_DOMAIN, CORE_LOG_TAG, 'basic enc cu=%{public}d bytes=%{public}d', raw.length, b.length);
    out['Authorization'] = `Basic ${base64Encode(b)}`;
  } else if (auth.type === 'bearer') {
    out['Authorization'] = `Bearer ${auth.secret}`;
  }
  return out;
}

// matrix 拨号头（Bearer + 该地址覆盖凭据替换；原三处同文私拷贝收口）
export function matrixHeaders(hsUrl: string, conn: AtConnection, token: string): Record<string, string> {
  const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
  const authH: Record<string, string> = headersForUrl(hsUrl, conn);
  for (const k of Object.keys(authH)) {
    h[k] = authH[k];
  }
  return h;
}

// ---------- 跨文件同文小工具（local 层各域收口） ----------

// form-decode（等价 starlette QueryParams：'+' 视为空格，再百分号解码）
function formDecode(s: string): string {
  const spaced: string = s.replace(/\+/g, ' ');
  try {
    return decodeURIComponent(spaced);
  } catch (e) {
    return spaced;
  }
}

// 查询串取参（键值均 formDecode；AtLocalDispatch / AtLocalMatrix 两处同文私拷贝收口）
export function queryParam(query: string, key: string): string {
  if (query.length === 0) {
    return '';
  }
  const pairs: string[] = query.split('&');
  for (let i = 0; i < pairs.length; i++) {
    const pair: string = pairs[i];
    const eq: number = pair.indexOf('=');
    const kRaw: string = eq >= 0 ? pair.slice(0, eq) : pair;
    if (formDecode(kRaw) === key) {
      const vRaw: string = eq >= 0 ? pair.slice(eq + 1) : '';
      return formDecode(vRaw);
    }
  }
  return '';
}

// Controller 管理员 token（空 / *** = 未配置 → 空串）。注意它不再是主凭据：
// Controller 请求的凭据选择见 controllerTokenPlan / dialController（Matrix token 为主，
// 本值仅老控制器/单操作员回退）；直拨模块（如 FileSync/AtOps 等显式 admin 通道）仍直接用它。
export function resolvedCtlToken(conn: AtConnection): string {
  const t: string = conn.controllerToken.trim();
  if (t.length === 0 || t === '***') {
    return '';
  }
  return t;
}

// ---------- Controller 主凭据（EOL：Matrix token 全态为主） ----------
// 契约：人类身份 = 自己的 Matrix 账号，Controller 用 Matrix whoami 验证后返回 /api/v1/me。
// EOL 终态（旧控制器 v1.2.6 EOL）：
// Matrix token 为全身份状态（ok/legacy/denied/unauthorized/none/error）的主凭据，
// controllerToken 仅作「Matrix token 为空」的配置异常兜底；旧「管理员 token 优先 /
// 一次性回退」路径（adminTokenFallback 标志 + resetControllerIdentityProbe +
// activeIdentityState 'admin' 映射）已移除。
// 探测结论由 services/AtConfig.refreshMyIdentity 写入 conn.identity（持久化于 ConnectionStore）。

// Controller 请求的凭据序列（EOL 终态，至多 1 个凭据；401/403 原样透出、不换凭据重试）：
//   Matrix token 全身份状态（ok/legacy/denied/unauthorized/none/error）为主：
//     - ok：/me 已确认 Human 身份，403 是真实权限拒绝，不得用管理员 token 掩盖
//       （级别门控的前提）
//     - legacy/denied/unauthorized：目标态：403 = 真实权限拒绝，不得用管理员
//       token 掩盖（旧控制器 v1.2.6 已 EOL）
//     - none/error：未探测态由 /me 探针快速解决（新控制器 /me 恒可达）
//   Matrix token 为空 → controllerToken（配置异常兜底）；两者皆空 → 空序列。
export function controllerTokenPlan(conn: AtConnection): string[] {
  const mtx: string = conn.matrix.accessToken.trim();
  if (mtx.length > 0) {
    return [mtx];
  }
  const ctl: string = resolvedCtlToken(conn);
  if (ctl.length > 0) {
    return [ctl];
  }
  return [];
}

// 直拨通道（docker/升级/集群/attention/KB/ops sweep 等）的统一有效凭据：
// = controllerTokenPlan 首个可用 token（EOL 终态：Matrix token 全态为主、Matrix token
// 空则 controllerToken；各值过 sanitizeToken）。空串 = 无可用凭据。
// 当前 admin 的 controllerToken 被清空，直接读 conn.controllerToken 的门控/直拨
// 会悄悄失效；凡「需要 Controller 认证」的模块一律改用本函数（不要再裸读 controllerToken）。
export function effectiveControllerToken(conn: AtConnection): string {
  const plan: string[] = controllerTokenPlan(conn);
  for (const t of plan) {
    try {
      const s: string = sanitizeToken(t);
      if (s.length > 0 && s !== '***') {
        return s;
      }
    } catch (e) {
      // 非法 token 跳过，试下一个
    }
  }
  return '';
}

// Matrix 标量 GET（live / matrix 两路同文私拷贝收口）；
// 插件 matrix_client 标量超时（TIMEOUT=20 等）同时覆盖建连与读取
export async function matrixGet(hsUrl: string, conn: AtConnection, token: string,
  path: string, readMs: number): Promise<DialResult | null> {
  try {
    return await httpOnce({
      url: `${baseUrlOf(hsUrl)}${path}`,
      method: http.RequestMethod.GET,
      body: null,
      rawBody: null,
      contentType: null,
      headers: matrixHeaders(hsUrl, conn, token),
      connectMs: readMs,
      readMs: readMs,
      binary: false
    });
  } catch (e) {
    return null;
  }
}

// ---------- 代理环（approval 代理解移逐条对齐） ----------

// 读请求可触发换址的状态码（401/403/408/429/>=500）
export function shouldFailoverStatus(code: number): boolean {
  return code === 401 || code === 403 || code === 408 || code === 429 || code >= 500;
}

// 超时分级（轮询端点只降不升；交互类保持插件 1:1 不动）：
//   短档 = 高频 status/poll 拨号；中档 = 列表/扫描类；大档 = 消息批量类
export const TIER_SHORT_MS: number = 5000;
export const TIER_MID_MS: number = 10000;
export const TIER_BIG_MS: number = 20000;

interface LoopArgs {
  conn: AtConnection;
  family: FamilyKey;
  encodedPath: string;
  query: string;
  method: http.RequestMethod;
  body: string | null;
  rawBody: ArrayBuffer | null;
  contentType: string | null;
  // 该目标的统一附加头（如 Accept）；Bearer token 由环内按地址注入
  baseHeaders: Record<string, string>;
  token: string;
  binary: boolean;
  readMs: number;
}

// 多地址故障切换环：幂等 GET/HEAD 每地址 2 次尝试（传输层失败 300ms 退避后重试同址；
// 非幂等方法仅 1 次——read timeout 后重试 POST 可能双执行）；
// <400 → 标记健康 + 透传；首个 HTTP 错误留底；读请求可切换码继续；
// 其余错误（写 >=400 等）立即透传；穷尽 → 首个 HTTP 错误，否则 502
async function proxyLoop(args: LoopArgs): Promise<AtResp> {
  const list: AtAddress[] = orderedAddresses(args.conn, args.family);
  const emptyMsg: string = args.family === 'matrix'
    ? t($r('app.string.at_local_matrix_addr_missing'))
    : t($r('app.string.at_local_no_addr_any'));
  if (list.length === 0) {
    return errorResp(502, emptyMsg);
  }
  const note: string = pinnedNote(args.conn, args.family);
  const querySuffix: string = args.query.length > 0 ? `?${args.query}` : '';
  let firstBad: AtResp | null = null;
  let lastError: string = '';
  for (const a of list) {
    const url: string = baseUrlOf(a) + args.encodedPath + querySuffix;
    const h: Record<string, string> = {};
    for (const k of Object.keys(args.baseHeaders)) {
      h[k] = args.baseHeaders[k];
    }
    const authH: Record<string, string> = headersForUrl(a.url, args.conn);
    for (const k of Object.keys(authH)) {
      h[k] = authH[k];
    }
    if (args.token.length > 0 && h['Authorization'] === undefined) {
      h['Authorization'] = `Bearer ${args.token}`;
    }
    let resp: DialResult | null = null;
    const maxAttempts: number = (args.method === http.RequestMethod.GET ||
      args.method === http.RequestMethod.HEAD) ? 2 : 1;
    for (let attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        resp = await httpOnce({
          url: url,
          method: args.method,
          body: args.body,
          rawBody: args.rawBody,
          contentType: args.contentType,
          headers: h,
          connectMs: 3000,
          readMs: args.readMs,
          binary: args.binary
        });
        break;
      } catch (e) {
        lastError = classifyError(e as Error);
        if (attempt === 0) {
          await sleepMs(300);
        }
      }
    }
    if (resp === null) {
      continue;
    }
    if (resp.code < 400) {
      markWorking(args.family, a.url);
      return toAtResp(resp, args.binary);
    }
    if (firstBad === null) {
      firstBad = toAtResp(resp, args.binary);
    }
    if ((args.method === http.RequestMethod.GET || args.method === http.RequestMethod.HEAD) &&
      shouldFailoverStatus(resp.code)) {
      continue;
    }
    return toAtResp(resp, args.binary);
  }
  if (firstBad !== null) {
    return firstBad;
  }
  return errorResp(502, tf($r('app.string.at_local_all_addr_req_fail'), lastError + note));
}

// /matrix/... → Matrix homeserver（lstrip('/')；无 _matrix/client/ 前缀自动补 /_matrix/client/v3/）
export async function dialMatrix(conn: AtConnection, path: string, query: string,
  method: http.RequestMethod, body: string | null, rawBody: ArrayBuffer | null,
  contentType: string | null, binary: boolean, readMs: number): Promise<AtResp> {
  const rawPath: string = path.replace(/^\/+/, '');
  const fullPath: string = rawPath.startsWith('_matrix/client/')
    ? `/${rawPath}` : `/_matrix/client/v3/${rawPath}`;
  let q: string = query;
  // 房间消息流自动过滤（插件口径：仅 /rooms/{id}/messages 且未显式带 filter）
  if (method === http.RequestMethod.GET && fullPath.endsWith('/messages') &&
    fullPath.indexOf('/_matrix/client/v3/rooms/') >= 0 && q.indexOf('filter=') < 0) {
    const filter: string = quote('{"types":["m.room.message"]}', '');
    q = q.length > 0 ? `${q}&filter=${filter}` : `filter=${filter}`;
  }
  return proxyLoop({
    conn: conn,
    family: 'matrix',
    encodedPath: quote(fullPath, '/._-~'),
    query: q,
    method: method,
    body: body,
    rawBody: rawBody,
    contentType: contentType,
    baseHeaders: {},
    token: conn.matrix.accessToken,
    binary: binary,
    readMs: readMs
  });
}

// /controller/... → Controller（双斜杠压缩；仅放行 /api/ 与 /healthz）。
// 凭据 = controllerTokenPlan（EOL 终态：Matrix token 全态为主，序列至多 1 个元素）；
// 显式传入 Authorization 的调用方（如 /me 锁定 Matrix token）优先且不参与凭据选择。
export async function dialController(conn: AtConnection, path: string, query: string,
  method: http.RequestMethod, body: string | null, rawBody: ArrayBuffer | null,
  contentType: string | null, binary: boolean, readMs: number,
  headers: Record<string, string> | null = null): Promise<AtResp> {
  const rawPath: string = path.replace(/^\/+/, '');
  if (!rawPath.startsWith('api/') && rawPath !== 'healthz') {
    return errorResp(400, t($r('app.string.at_local_ctl_proxy_path_restricted')));
  }
  const fullPath: string = `/${rawPath.replace(/\/\//g, '/')}`;
  const plan: string[] = controllerTokenPlan(conn);
  const args: LoopArgs = {
    conn: conn,
    family: 'controller',
    encodedPath: quote(fullPath, '/._-~'),
    query: query,
    method: method,
    body: body,
    rawBody: rawBody,
    contentType: contentType,
    baseHeaders: headers === null ? {} : headers,
    token: plan.length > 0 ? plan[0] : '',
    binary: binary,
    readMs: readMs
  };
  // EOL 终态：plan 至多 1 个凭据，无「401/403 换下一个 token 重试一次」路径
  // （已移除；旧控制器 v1.2.6 已 EOL）。401/403 原样透出
  // （真实凭据被拒/权限拒绝，不得用管理员 token 掩盖）；传输层异常语义不变（proxyLoop 抛出）。
  return await proxyLoop(args);
}

// ---------- 错误分类 / 挑战分类（selfcheck 文案逐条移植） ----------

export function classifyError(e: Error): string {
  const msg: string = e.message;
  // atls 原生传输层错误："atls:<kind>: <detail>"，kind 为稳定契约
  // （C 侧 atls_kind_name 与本分支共用一份定义，见 cpp/atls_http.h）
  if (msg.indexOf('atls:') === 0) {
    const end: number = msg.indexOf(':', 5);
    const kind: string = end < 0 ? msg.slice(5) : msg.slice(5, end);
    if (kind === 'connect-timeout') {
      return t($r('app.string.at_local_err_connect_timeout'));
    }
    if (kind === 'read-timeout') {
      return t($r('app.string.at_local_err_read_timeout'));
    }
    if (kind === 'dns') {
      return t($r('app.string.at_local_err_dns'));
    }
    if (kind === 'refused') {
      return t($r('app.string.at_local_err_refused'));
    }
    if (kind === 'tls-verify') {
      return tf($r('app.string.at_local_err_tls_verify_detail'), msg.slice(0, 240));
    }
    if (kind === 'tls') {
      return tf($r('app.string.at_local_err_tls_handshake_detail'), msg.slice(0, 240));
    }
    if (kind === 'cancelled') {
      return t($r('app.string.at_local_err_cancelled'));
    }
    return tf($r('app.string.at_local_err_connect_fail'), msg.slice(0, 160));
  }
  const code: number = e instanceof AtTransportError ? (e as AtTransportError).code : 0;
  const low: string = msg.toLowerCase();
  if (code === 2300004 || low.indexOf('connecttimeout') >= 0 || low.indexOf('connect timeout') >= 0 ||
    low.indexOf('connection timed out') >= 0) {
    return t($r('app.string.at_local_err_connect_timeout'));
  }
  if (code === 2300003 || code === 2300005 || code === 2300006 || low.indexOf('readtimeout') >= 0 ||
    low.indexOf('read timeout') >= 0 || low.indexOf('response timeout') >= 0 ||
    low.indexOf('timed out') >= 0) {
    return t($r('app.string.at_local_err_read_timeout'));
  }
  if (code === 2301007 || low.indexOf('getaddrinfo') >= 0 || low.indexOf('service not known') >= 0 ||
    low.indexOf('name or service') >= 0 || low.indexOf('no address') >= 0) {
    return t($r('app.string.at_local_err_dns'));
  }
  if (low.indexOf('refused') >= 0 || low.indexOf('econnrefused') >= 0 || low.indexOf('errno 111') >= 0) {
    return t($r('app.string.at_local_err_refused'));
  }
  if (low.indexOf('certificate') >= 0 || low.indexOf('cert_verify') >= 0 || low.indexOf('expired') >= 0 ||
    low.indexOf('self-signed') >= 0 || low.indexOf('self signed') >= 0 || low.indexOf('issuer') >= 0) {
    return t($r('app.string.at_local_err_tls_verify'));
  }
  if (low.indexOf('tls') >= 0 || low.indexOf('ssl') >= 0 || low.indexOf('eof') >= 0) {
    return tf($r('app.string.at_local_err_tls_handshake_error_detail'), msg.slice(0, 220));
  }
  return tf($r('app.string.at_local_err_connect_fail'), msg.slice(0, 120));
}

// 挑战 → 面向用户的处置提示（hasAuth = 该地址已配置覆盖凭据）
export function challengeHint(kind: string, hasAuth: boolean): string {
  if (kind === 'basic') {
    return hasAuth
      ? t($r('app.string.at_local_hint_basic_rejected'))
      : t($r('app.string.at_local_hint_basic_needed'));
  }
  if (kind === 'key') {
    return hasAuth
      ? t($r('app.string.at_local_hint_key_rejected'))
      : t($r('app.string.at_local_hint_key_needed'));
  }
  if (kind === 'token') {
    return t($r('app.string.at_local_hint_token_rejected'));
  }
  if (kind === 'forbidden') {
    return t($r('app.string.at_local_hint_forbidden'));
  }
  // 未识别质询（404/5xx 等）不给提示——「403 禁止」会把非 403 状态误标
  return '';
}

// token 归一（插件 _sanitize_token 语义）：去 BOM/全部空白 + ASCII 校验
// （HTTP header 约束）；非法内容抛 Error（调用方按语义分流：400 带诊断 /
// 后台扫描跳过本轮）。Ops/Config 共用同一份，避免 trim 口径漂移。
export function sanitizeToken(raw: string): string {
  let t: string = raw.trim();
  if (t.charCodeAt(0) === 0xFEFF) {
    t = t.slice(1);
  }
  t = t.replace(/\s+/g, '');
  if (t.length === 0) {
    return '';
  }
  for (let i = 0; i < t.length; i++) {
    const code: number = t.charCodeAt(i);
    if (code > 255) {
      const hex: string = code.toString(16).toUpperCase().padStart(4, '0');
      throw new Error(tf($r('app.string.at_local_token_non_ascii'), t.charAt(i), hex));
    }
  }
  return t;
}

// ---------- 核心上下文（配置持久化入口；EntryAbility 启动时注入） ----------

let coreContext: common.UIAbilityContext | null = null;

export function initCoreContext(ctx: common.UIAbilityContext): void {
  coreContext = ctx;
}

export function getCoreContext(): common.UIAbilityContext | null {
  return coreContext;
}
