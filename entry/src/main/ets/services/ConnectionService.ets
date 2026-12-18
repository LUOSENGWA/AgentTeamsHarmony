/*
 * 请求层 —— AgentTeams 工作台独立模式（不依赖 QwenPaw 实例）。
 * 原 QwenPaw 插件代理路径（{baseUrl}/api/agentteams-proxy/<path>）全部改由
 * 本地插件模块分发（services/local/AtLocalDispatch）：客户端直拨
 * Matrix / Controller / SGLang / Higress Console，多地址故障切换、按地址凭据、
 * 超时与错误分类语义 1:1 移植自 Python 插件（见 AtLocalCore / AtLocalDispatch）。
 * 错误文案口径与 QwenPaw 鸿蒙版 ConnectionService 一致。
 */

import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { t } from './I18n';
import { AtConnection, connectionScopeKey } from './ConnectionStore';
import { AtResp, classifyError, utf8ToBytes } from './local/AtLocalCore';
import { dispatchAtRequest } from './local/AtLocalDispatch';
import { errMsg } from './ErrorText';

export class AtRequestError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'AtRequestError';
  }
}

// GET /auth-status（本地插件端点、零外发；驱动连接横幅与技能页判权）
export interface AtAuthStatus {
  // none=未登录 / valid=正常 / invalid=/sync 401+auth errcode 判死
  matrix_token: string;
  // none=未验证 / active=正常 / expired=网关面 401 被动判死
  console_session: string;
  // none / config / env / identity（identity = /me ok 且 L1 身份优先）/ invalid
  controller_token: string;
}

// AtResp（本地拨号结果）→ http.HttpResponse 适配（消费方沿用 okOf / jsonOf / result 读取）
function toHttpResponse(r: AtResp): http.HttpResponse {
  const header: Record<string, Object> = {};
  if (r.contentType.length > 0) {
    header['content-type'] = r.contentType;
  }
  // ETag 透传（runtime-config 乐观锁 If-Match 读取正源）
  if (r.etag !== undefined && r.etag.length > 0) {
    header['etag'] = r.etag;
  }
  const rt: http.HttpDataType = r.result instanceof ArrayBuffer
    ? http.HttpDataType.ARRAY_BUFFER : http.HttpDataType.STRING;
  // 本地插件响应非 @ohos.net.http 真实网络跳：cookies 空、performanceTiming 全 0（字段必填）
  const timing: http.PerformanceTiming = {
    dnsTiming: 0, tcpTiming: 0, tlsTiming: 0, firstSendTiming: 0, firstReceiveTiming: 0,
    totalFinishTiming: 0, redirectTiming: 0, responseHeaderTiming: 0,
    responseBodyTiming: 0, totalTiming: 0
  };
  const out: http.HttpResponse = {
    responseCode: r.responseCode,
    result: r.result,
    resultType: rt,
    header: header,
    cookies: '',
    performanceTiming: timing
  };
  return out;
}

// 同端点 GET in-flight 去重（SSE 触发 refresh 与轮询 tick 撞车时共享同一次拨号）。
// 去重键必须含连接作用域（账号 + 入口/地址集）与显式请求头指纹——
// 只按 path 键会让切账号/换服务器后的新调用复用旧账号在途 GET（/teams/sync?force=true、
// /workflow/events、/projects-workflow、/config、/auth-status、/me 等），旧响应会被
// 新账号当成自己的数据落缓存/落盘（rooms/项目/事件/identity 串号）。键形如：
//   <connectionScopeKey>\u0000<headers 指纹>\u0000<path>
// try/finally 清理——不用 .finally，ArkTS 安全；且只清自己那条。
const inflightGets: Map<string, Promise<http.HttpResponse>> = new Map<string, Promise<http.HttpResponse>>();
const INFLIGHT_SEP: string = '\u0000';
const INFLIGHT_HEADER_SEP: string = '\u0001';

// 32 位 FNV-1a：只给显式请求头做去重指纹（键只活在内存 Map、不落盘/不进日志）。
// 真实头值（Authorization / X-AT-Export-Password 等）不进入 Map 键，只留短指纹；
// 同 path 不同鉴权上下文（如不同 /me token、不同导出密码的 /config/export）不得互相复用。
function headerFingerprintOf(headers: Record<string, string> | null): string {
  if (headers === null) {
    return '';
  }
  const names: string[] = Object.keys(headers);
  names.sort((a: string, b: string): number => {
    if (a === b) {
      return 0;
    }
    return a < b ? -1 : 1;
  });
  let input: string = '';
  for (const name of names) {
    input += `${name.toLowerCase()}=${headers[name]}${INFLIGHT_HEADER_SEP}`;
  }
  let h: number = 0x811c9dc5;
  for (let i = 0; i < input.length; i++) {
    h ^= input.charCodeAt(i);
    h = Math.imul(h, 0x01000193);
  }
  return (h >>> 0).toString(16);
}

// 去重键：连接作用域 + 显式请求头指纹 + path（含 query）。
function inflightKeyOf(path: string, conn: AtConnection, headers: Record<string, string> | null): string {
  return `${connectionScopeKey(conn)}${INFLIGHT_SEP}${headerFingerprintOf(headers)}${INFLIGHT_SEP}${path}`;
}

// 剔除某路径的 in-flight 条目：调用方在页面级截止超时后调用。
// 底层原生请求可能永久 pending（getaddrinfo 无超时），其 finally 永不执行，
// 不剔除的话「重试」会拿回同一个挂死 Promise，永远刷不出来。
// 键化后按 path 后缀匹配：剔除该 path 在所有连接作用域下的条目（页面级超时只关心
// 「同一路径重试能重拨」；旧 scope 条目此时已无复用价值，清掉不影响新 scope 的正确性）。
export function dropInflightGet(path: string): void {
  const suffix: string = `${INFLIGHT_SEP}${path}`;
  const hit: string[] = [];
  inflightGets.forEach((_p: Promise<http.HttpResponse>, key: string): void => {
    if (key === path || key.endsWith(suffix)) {
      hit.push(key);
    }
  });
  for (const key of hit) {
    inflightGets.delete(key);
  }
}

// 连接作用域变更（切账号/换服务器/登出）时作废全部在途 GET 槽：由
// AccountScope.applyConnectionScopeChange 统一调用。键已含 connectionScopeKey，
// 新 scope 本就不会命中旧条目；清空 Map 避免旧请求长期占用槽位（旧请求本身的
// 迟到响应仍由调用方代际门丢弃，比如 /me 见 AtConfig.refreshMyIdentity 的 scope 守卫）。
export function clearInflightGets(): void {
  inflightGets.clear();
}

// 单个请求：路径分发到本地插件模块。各端点超时按插件口径在模块内
// （直拨读超时 / 多地址环）——调用方不再另传超时。GET 走 in-flight 去重。
export async function doAtRequest(path: string, method: http.RequestMethod, body: string | null,
  conn: AtConnection, headers: Record<string, string> | null = null): Promise<http.HttpResponse> {
  if (method === http.RequestMethod.GET) {
    const key: string = inflightKeyOf(path, conn, headers);
    const inflight: Promise<http.HttpResponse> | undefined = inflightGets.get(key);
    if (inflight !== undefined) {
      return inflight;
    }
    const p: Promise<http.HttpResponse> = (async (): Promise<http.HttpResponse> => {
      try {
        const resp: AtResp =
          await dispatchAtRequest(path, method, body, null, null, false, conn, headers);
        return toHttpResponse(resp);
      } catch (e) {
        throw new AtRequestError(classifyError(e as Error));
      }
    })();
    inflightGets.set(key, p);
    try {
      return await p;
    } finally {
      // 只清自己那条：超时剔除后重试已注册新 Promise，旧请求晚到不得误删新条目
      if (inflightGets.get(key) === p) {
        inflightGets.delete(key);
      }
    }
  }
  try {
    const resp: AtResp =
      await dispatchAtRequest(path, method, body, null, null, false, conn, headers);
    return toHttpResponse(resp);
  } catch (e) {
    throw new AtRequestError(classifyError(e as Error));
  }
}

// 插件代理路径的二进制 GET（媒体代抓 / 技能包下载）
export async function doAtRequestBinary(path: string, conn: AtConnection): Promise<http.HttpResponse> {
  try {
    const resp: AtResp = await dispatchAtRequest(path, http.RequestMethod.GET, null, null, null, true, conn);
    return toHttpResponse(resp);
  } catch (e) {
    throw new AtRequestError(classifyError(e as Error));
  }
}

// multipart/form-data 上传（技能包 zip / 聊天媒体）：fields 为普通文本字段，
// file 为二进制字段（fileContentType 随 part 转发给 Matrix，决定媒体登记类型）；
// 拼装后交 dispatch 走对应端点的 multipart 解析
export async function doAtUpload(path: string, fields: Record<string, string>, fileName: string,
  fileBytes: Uint8Array, fileContentType: string, conn: AtConnection): Promise<http.HttpResponse> {
  const boundary: string = `----atboundary${Date.now().toString(36)}`;
  const chunks: Uint8Array[] = [];
  const fieldsKeys: string[] = Object.keys(fields);
  for (const key of fieldsKeys) {
    chunks.push(utf8ToBytes(
      `--${boundary}\r\nContent-Disposition: form-data; name="${key}"\r\n\r\n${fields[key]}\r\n`));
  }
  chunks.push(utf8ToBytes(
    `--${boundary}\r\nContent-Disposition: form-data; name="file"; filename="${fileName}"\r\n` +
    `Content-Type: ${fileContentType}\r\n\r\n`));
  chunks.push(fileBytes);
  chunks.push(utf8ToBytes(`\r\n--${boundary}--\r\n`));
  const total: number = chunks.reduce((acc: number, c: Uint8Array): number => acc + c.length, 0);
  const body: Uint8Array = new Uint8Array(total);
  let offset: number = 0;
  for (const c of chunks) {
    body.set(c, offset);
    offset += c.length;
  }
  try {
    const resp: AtResp = await dispatchAtRequest(path, http.RequestMethod.POST, null,
      body.buffer as ArrayBuffer, `multipart/form-data; boundary=${boundary}`, false, conn);
    return toHttpResponse(resp);
  } catch (e) {
    throw new AtRequestError(classifyError(e as Error));
  }
}

// 2xx 判据（插件部分端点 200/201/204 都有）
export function okOf(resp: http.HttpResponse): boolean {
  return resp.responseCode >= 200 && resp.responseCode < 300;
}

export function jsonOf(resp: http.HttpResponse): Record<string, Object> {
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    throw new AtRequestError(t($r('app.string.conn_err_non_json')));
  }
  try {
    return JSON.parse(result) as Record<string, Object>;
  } catch (e) {
    throw new AtRequestError(t($r('app.string.conn_err_non_json')));
  }
}

// 面向用户的错误文案（label = 展示用连接标签；超时/不可达按标签给专项提示）
export function describeAtError(label: string, e: Error): string {
  if (e instanceof AtRequestError) {
    return e.message;
  }
  const msg: string = errMsg(e);
  const code: number = (e as BusinessError).code !== undefined ? (e as BusinessError).code : -1;
  if (code === 2300006 || code === 2300005 || code === 2300004 || code === 2300003 ||
    /time\s?out|timed out/i.test(msg)) {
    return msg.length > 0 ? msg : t($r('app.string.conn_err_timeout'));
  }
  if (code >= 2300000 && code < 2400000) {
    return msg;
  }
  if (/refused|ECONNREFUSED|no route|unreachable|EHOSTUNREACH/i.test(msg) && label.length > 0) {
    return `${msg}（${label}）`;
  }
  return msg.length > 0 ? msg : t($r('app.string.conn_err_failed'));
}

// 连接校验：GET /auth-status（本地插件端点，零外发）。
export async function fetchAuthStatus(conn: AtConnection): Promise<AtAuthStatus> {
  const resp: http.HttpResponse = await doAtRequest('/auth-status', http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: AtAuthStatus = {
    matrix_token: typeof data['matrix_token'] === 'string' ? data['matrix_token'] as string : 'none',
    console_session: typeof data['console_session'] === 'string' ? data['console_session'] as string : 'none',
    controller_token: typeof data['controller_token'] === 'string' ? data['controller_token'] as string : 'none'
  };
  return out;
}
