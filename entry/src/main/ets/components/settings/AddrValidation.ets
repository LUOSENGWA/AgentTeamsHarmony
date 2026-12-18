/*
 * 地址槽校验（设置页用；纯函数，零 ArkUI / 零 $r 依赖，便于单独核对）。
 *
 * 地址口径：`[http://|https://]host[:port][/path]`；无协议按 http 处理
 * （与 services/local/AtLocalCore.baseUrlOf 的拨号口径一致）。只做「能拨号」的
 * 结构化校验：协议白名单 http/https、主机非空、端口 1–65535、无空白 / userinfo。
 *
 * 凭据口径（与后端 mergeAddressEntries 的 *** 继承语义对表）：
 *   - 填了凭据（用户名 / 密码 / Key）却没地址 → 拒绝（否则提交时凭据被静默丢弃）；
 *   - Basic：用户名必填；密码留空只在「该地址已有同用户名的已存凭据」时合法
 *     （换了用户名却留空 = 后端拿旧密码配新用户名，必错——拦下让用户重填）；
 *   - Bearer：API Key 留空只在「已有已存 Key」时合法。
 * 错误码由页面映射 i18n 文案（本模块不碰资源）。
 */

export const ADDR_OK: string = '';
export const ADDR_ERR_SPACE: string = 'space';
export const ADDR_ERR_SCHEME: string = 'scheme';
export const ADDR_ERR_HOST: string = 'host';
export const ADDR_ERR_USERINFO: string = 'userinfo';
export const ADDR_ERR_PORT: string = 'port';
export const ADDR_ERR_CREDS_NO_URL: string = 'creds-no-url';
export const ADDR_ERR_BASIC_USER: string = 'basic-user';
export const ADDR_ERR_BASIC_PASS: string = 'basic-pass';
export const ADDR_ERR_BASIC_USER_CHANGED: string = 'basic-user-changed';
export const ADDR_ERR_BEARER_TOKEN: string = 'bearer-token';

export class SlotInput {
  url: string = '';
  type: string = 'none';
  user: string = '';
  secret: string = '';
  stored: boolean = false;
  // 已存凭据的用户名（basic 才有）——用来识别「改了用户名却留空密码」
  storedUser: string = '';
}

// 单个地址字符串 → 错误码（'' = 可拨号）。允许空串（空槽由调用方判）。
export function addressProblem(raw: string): string {
  const s: string = raw.trim();
  if (s.length === 0) {
    return ADDR_OK;
  }
  if (/\s/.test(s)) {
    return ADDR_ERR_SPACE;
  }
  let rest: string = s;
  const sep: number = s.indexOf('://');
  if (sep > 0) {
    const scheme: string = s.substring(0, sep);
    if (!/^[A-Za-z][A-Za-z0-9+.-]*$/.test(scheme)) {
      return ADDR_ERR_HOST;
    }
    if (scheme.toLowerCase() !== 'http' && scheme.toLowerCase() !== 'https') {
      return ADDR_ERR_SCHEME;
    }
    rest = s.substring(sep + 3);
  }
  if (rest.length === 0) {
    return ADDR_ERR_HOST;
  }
  // authority = 到路径 / 查询 / 片段之前
  let cut: number = rest.length;
  const marks: string[] = ['/', '?', '#'];
  for (let i = 0; i < marks.length; i++) {
    const idx: number = rest.indexOf(marks[i]);
    if (idx >= 0 && idx < cut) {
      cut = idx;
    }
  }
  const authority: string = rest.substring(0, cut);
  if (authority.length === 0) {
    return ADDR_ERR_HOST;
  }
  if (authority.indexOf('@') >= 0) {
    return ADDR_ERR_USERINFO;
  }
  let host: string = authority;
  let port: string = '';
  if (authority.startsWith('[')) {
    // IPv6 字面量：[addr] 或 [addr]:port
    const close: number = authority.indexOf(']');
    if (close < 0) {
      return ADDR_ERR_HOST;
    }
    host = authority.substring(0, close + 1);
    const tail: string = authority.substring(close + 1);
    if (tail.length > 0) {
      if (!tail.startsWith(':')) {
        return ADDR_ERR_HOST;
      }
      port = tail.substring(1);
    }
    if (!/^\[[0-9A-Fa-f:.]+\]$/.test(host)) {
      return ADDR_ERR_HOST;
    }
  } else {
    const colon: number = authority.lastIndexOf(':');
    if (colon >= 0) {
      host = authority.substring(0, colon);
      port = authority.substring(colon + 1);
      if (port.length === 0) {
        return ADDR_ERR_PORT;
      }
    }
    if (host.length === 0 || /[\[\]]/.test(host)) {
      return ADDR_ERR_HOST;
    }
  }
  if (port.length > 0) {
    if (!/^[0-9]+$/.test(port)) {
      return ADDR_ERR_PORT;
    }
    const n: number = Number(port);
    if (!(n >= 1 && n <= 65535)) {
      return ADDR_ERR_PORT;
    }
  }
  return ADDR_OK;
}

// 凭据意图 → 错误码（'' = 可保存；不含地址校验——统一入口每入口鉴权与列表槽共用本规则）。
//   - Basic：用户名必填；密码留空只在「已存同用户名凭据」时合法；
//   - Bearer：API Key 留空只在「已有已存 Key」时合法。
export function authProblem(s: SlotInput): string {
  const user: string = s.user.trim();
  const secret: string = s.secret.trim();
  if (s.type === 'basic') {
    if (user.length === 0) {
      return ADDR_ERR_BASIC_USER;
    }
    if (secret.length === 0) {
      if (!s.stored) {
        return ADDR_ERR_BASIC_PASS;
      }
      if (user !== s.storedUser.trim()) {
        return ADDR_ERR_BASIC_USER_CHANGED;
      }
    }
  } else if (s.type === 'bearer') {
    if (secret.length === 0 && !s.stored) {
      return ADDR_ERR_BEARER_TOKEN;
    }
  }
  return ADDR_OK;
}

// 整个槽（地址 + 凭据意图）→ 错误码（'' = 可保存）。
export function slotProblem(s: SlotInput): string {
  const url: string = s.url.trim();
  const user: string = s.user.trim();
  const secret: string = s.secret.trim();
  if (url.length === 0) {
    // 空槽 = 合法（提交空串，后端保留空槽位）；只有「填了凭据却没地址」才是问题
    if (user.length > 0 || secret.length > 0) {
      return ADDR_ERR_CREDS_NO_URL;
    }
    return ADDR_OK;
  }
  const urlErr: string = addressProblem(url);
  if (urlErr !== ADDR_OK) {
    return urlErr;
  }
  return authProblem(s);
}
