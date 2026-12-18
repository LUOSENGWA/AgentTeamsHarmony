/*
 * http(s) 自动识别。
 *
 * 口径（共享 helper：添加账号地址输入 + 设置页统一入口/分地址槽，避免各处各写一套）：
 *   1) 带 `http://` / `https://` 协议 → 保留原样（仅去首尾空白），不做网络探测；
 *   2) 其它 scheme（`ftp://`、`ws://` 等）→ 报错（ADDR_ERR_SCHEME），不探测；
 *   3) 无协议 → 先按 `http://<输入>` 做结构化校验（空格 / 主机 / userinfo / 端口，复用
 *      components/settings/AddrValidation.addressProblem），不合法不探测直接报错；
 *      合法则按端口/主机启发探测可达性（短超时、单次 GET，收到任意 HTTP 响应即连通）：
 *        - 显式端口 443 → 先 https 再 http；显式端口 80 / 其它显式端口 → 先 http 再 https；
 *        - 无显式端口 → 按兜底规则顺序（IP/localhost 先 http；域名先 https）；
 *      任一候选可达 → 回填该协议地址（via = https | http）；
 *   4) 两个候选都探测不到 → 兜底补全：IP / localhost（含 IPv6 字面量）→ http，域名 → https
 *      （via = fallback-http | fallback-https，调用方明确提示用户确认，不谎称已探测可达）。
 *   5) 协议补全只补 scheme：原输入的主机/端口/路径/查询原样保留（不替用户去 /api 后缀；
 *      入口归一仍由 ConnectionStore.normalizeEntryUrl 在保存/登录时统一处理）。
 *
 * 探测实现复用 AtLocalCore.httpOnce（atls 原生 TLS 栈，与主拨号同一份 CA/协议栈），
 * 超时短（默认每候选 1200ms）；探测函数可注入（detectAddressWithProbe）供源码级自测矩阵。
 */
import { http } from '@kit.NetworkKit';
import { DialResult, httpOnce } from '../AtLocalCore';
import {
  ADDR_ERR_HOST,
  ADDR_ERR_SCHEME,
  ADDR_OK,
  addressProblem
} from '../../../components/settings/AddrValidation';

// 识别来源（AddressDetectResult.via）
export const DETECT_VIA_EXPLICIT: string = 'explicit';              // 已带 http(s) 协议，原样保留
export const DETECT_VIA_HTTPS: string = 'https';                    // 无协议 → 探测 https 可达
export const DETECT_VIA_HTTP: string = 'http';                      // 无协议 → 探测 http 可达
export const DETECT_VIA_FALLBACK_HTTP: string = 'fallback-http';    // 探测均失败 → IP/localhost 兜底 http
export const DETECT_VIA_FALLBACK_HTTPS: string = 'fallback-https';  // 探测均失败 → 域名兜底 https
export const DETECT_VIA_ERROR: string = 'error';                    // 非法（errorCode 说明原因）
export const DETECT_VIA_EMPTY: string = 'empty';                    // 空输入（不处理）

// 每候选地址探测超时（短：输入失焦/提交前执行，不能长时间卡住表单）
export const DETECT_PROBE_TIMEOUT_MS: number = 1200;

export class AddressDetectResult {
  ok: boolean = true;
  raw: string = '';
  url: string = '';         // 识别后的完整地址（ok=false 时为 trim 后原输入）
  changed: boolean = false; // url !== 原始输入（含去首尾空白）
  via: string = '';
  errorCode: string = '';   // ADDR_OK 或 AddrValidation 错误码（space/scheme/host/userinfo/port）
}

// 可达性探测函数：url 完整地址（带 scheme），timeoutMs 单次预算；true = 收到 HTTP 响应
export type AddressProbeFn = (url: string, timeoutMs: number) => Promise<boolean>;

class HostPortInfo {
  host: string = '';
  port: number = 0; // 0 = 未显式指定
}

// authority = 到路径/查询/片段之前（addressProblem 已校验无 userinfo）
function authorityOf(s: string): string {
  let cut: number = s.length;
  const marks: string[] = ['/', '?', '#'];
  for (const m of marks) {
    const idx: number = s.indexOf(m);
    if (idx >= 0 && idx < cut) {
      cut = idx;
    }
  }
  return s.substring(0, cut);
}

function hostPortOf(authority: string): HostPortInfo {
  const out: HostPortInfo = new HostPortInfo();
  if (authority.startsWith('[')) {
    const close: number = authority.indexOf(']');
    if (close < 0) {
      out.host = authority;
      return out;
    }
    out.host = authority.substring(0, close + 1);
    const tail: string = authority.substring(close + 1);
    if (tail.startsWith(':')) {
      const p: number = parseInt(tail.substring(1));
      if (!isNaN(p)) {
        out.port = p;
      }
    }
    return out;
  }
  const colon: number = authority.lastIndexOf(':');
  if (colon >= 0) {
    out.host = authority.substring(0, colon);
    const p: number = parseInt(authority.substring(colon + 1));
    if (!isNaN(p)) {
      out.port = p;
    }
  } else {
    out.host = authority;
  }
  return out;
}

function isIpv4Host(host: string): boolean {
  return /^\d{1,3}(\.\d{1,3}){3}$/.test(host);
}

// IP / localhost（含 IPv6 字面量）→ 兜底 http；其余按域名 → https
function isDirectHost(host: string): boolean {
  const h: string = host.toLowerCase();
  if (h === 'localhost' || h.endsWith('.localhost')) {
    return true;
  }
  if (h.startsWith('[')) {
    return true;
  }
  return isIpv4Host(h);
}

function errorResult(out: AddressDetectResult, rawInput: string, code: string): AddressDetectResult {
  out.ok = false;
  out.url = out.raw;
  out.changed = out.raw !== rawInput;
  out.via = DETECT_VIA_ERROR;
  out.errorCode = code;
  return out;
}

async function probeSafely(probe: AddressProbeFn, url: string, timeoutMs: number): Promise<boolean> {
  try {
    return await probe(url, timeoutMs);
  } catch (e) {
    return false;
  }
}

// 纯决策入口（探测函数注入；不触网、可自测）：返回识别结果。
export async function detectAddressWithProbe(rawInput: string, probe: AddressProbeFn,
  timeoutMs: number = DETECT_PROBE_TIMEOUT_MS): Promise<AddressDetectResult> {
  const out: AddressDetectResult = new AddressDetectResult();
  out.raw = rawInput.trim();
  out.url = out.raw;
  out.via = DETECT_VIA_EMPTY;
  out.errorCode = ADDR_OK;
  out.ok = true;
  out.changed = out.raw !== rawInput;
  if (out.raw.length === 0) {
    return out;
  }
  // ① 带协议：http(s) 保留；其它 scheme 报错
  const sep: number = out.raw.indexOf('://');
  if (sep >= 0) {
    if (sep === 0) {
      return errorResult(out, rawInput, ADDR_ERR_HOST);
    }
    const scheme: string = out.raw.substring(0, sep).toLowerCase();
    if (scheme !== 'http' && scheme !== 'https') {
      return errorResult(out, rawInput, ADDR_ERR_SCHEME);
    }
    const code: string = addressProblem(out.raw);
    if (code !== ADDR_OK) {
      return errorResult(out, rawInput, code);
    }
    out.url = out.raw;
    out.via = DETECT_VIA_EXPLICIT;
    out.changed = out.url !== rawInput;
    return out;
  }
  // ② 无协议：结构化校验（临时补 http://；不合法不探测）
  const structCode: string = addressProblem(`http://${out.raw}`);
  if (structCode !== ADDR_OK) {
    return errorResult(out, rawInput, structCode);
  }
  // ③ 端口 / 主机启发出的探测顺序与兜底协议
  const hp: HostPortInfo = hostPortOf(authorityOf(out.raw));
  const fallbackScheme: string = isDirectHost(hp.host) ? 'http' : 'https';
  let firstScheme: string = fallbackScheme;
  let secondScheme: string = fallbackScheme === 'https' ? 'http' : 'https';
  if (hp.port === 443) {
    firstScheme = 'https';
    secondScheme = 'http';
  } else if (hp.port === 80) {
    firstScheme = 'http';
    secondScheme = 'https';
  } else if (hp.port > 0) {
    // 自建端口（如 18080）多为明文 http；探测失败再校正 https
    firstScheme = 'http';
    secondScheme = 'https';
  }
  const firstUrl: string = `${firstScheme}://${out.raw}`;
  if (await probeSafely(probe, firstUrl, timeoutMs)) {
    out.url = firstUrl;
    out.via = firstScheme === 'https' ? DETECT_VIA_HTTPS : DETECT_VIA_HTTP;
    out.changed = out.url !== rawInput;
    return out;
  }
  const secondUrl: string = `${secondScheme}://${out.raw}`;
  if (await probeSafely(probe, secondUrl, timeoutMs)) {
    out.url = secondUrl;
    out.via = secondScheme === 'https' ? DETECT_VIA_HTTPS : DETECT_VIA_HTTP;
    out.changed = out.url !== rawInput;
    return out;
  }
  // ④ 均不可达 → 兜底补全（调用方按 via 明确提示用户确认）
  out.url = `${fallbackScheme}://${out.raw}`;
  out.via = fallbackScheme === 'https' ? DETECT_VIA_FALLBACK_HTTPS : DETECT_VIA_FALLBACK_HTTP;
  out.changed = out.url !== rawInput;
  return out;
}

// 默认探测：单次 GET（收到任意 HTTP 响应即连通；401/403/404 都算服务在响应）
async function probeOverHttp(url: string, timeoutMs: number): Promise<boolean> {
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
    return r.code > 0;
  } catch (e) {
    return false;
  }
}

// 对外入口：对用户输入做 http(s) 自动识别（可能触网短探测；带协议/非法输入不探测）。
export async function detectAddressInput(rawInput: string,
  timeoutMs: number = DETECT_PROBE_TIMEOUT_MS): Promise<AddressDetectResult> {
  return detectAddressWithProbe(rawInput, probeOverHttp, timeoutMs);
}
