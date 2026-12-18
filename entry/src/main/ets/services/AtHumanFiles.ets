/*
 * 个人文件域（Human Files）—— 网络 I/O。
 *
 * 控制器端点（/controller/api/v1/humans/{name}/…）走本地插件分发
 * （doAtRequest → AtLocalDispatch → dialController 多地址故障切换）：
 *   列表 / 读字节 / 删 / 回收站 / 配额 / presign / commit 用 doAtRequest*；
 *   原始字节写（PUT + If-Match + octet-stream，需自定义头）与 presign 直传
 *   （打绝对 URL、不带鉴权）用 httpOnce 直拨（复刻 kbCtl.ctlJson 的
 *   ordered 地址 failover 语义：2xx 即止，确定性 4xx 立即返回，全传输错 → code 0）。
 *
 * 路径映射：app 侧 /controller/api/… → 控制器 /api/…（分发层剥 controller 前缀）。
 * 查询参数（#1518 path / cursor）二次 percent-encode（对齐插件 URLSearchParams.set）。
 *
 * 领域模型与纯逻辑在 AtHumanFilesModels.ets；本文件不碰 UI。
 */

import { http } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

import { AtConnection } from './ConnectionStore';
import {
  doAtRequest,
  doAtRequestBinary,
  dropInflightGet,
  okOf,
  jsonOf
} from './ConnectionService';
import { sleepMs } from './AtChat';
import {
  DialOpts,
  DialResult,
  RequestRef,
  TIER_SHORT_MS,
  TIER_MID_MS,
  TIER_BIG_MS,
  baseUrlOf,
  headersForUrl,
  httpOnce,
  orderedAddresses,
  quote,
  resolvedCtlToken,
  shouldFailoverStatus,
  utf8ToBytes
} from './local/AtLocalCore';
import { numOf, objOf, strOf } from './JsonUtil';
import { t, tf } from './I18n';
import { fsWriteHook } from './local/FileSyncParts';
import {
  HfEntry,
  HfError,
  HfListOpts,
  HfListResult,
  HfPresignTicket,
  HfQuota,
  HfTrashEntry,
  HfViewState,
  HfWriteResult,
  hfEncPath,
  hfParseListPayload,
  hfNormTrashPath
} from './AtHumanFilesModels';
import { atcGet, atcSet, atcKey, AtcEntry } from './cache/cacheStore';
import { getStorageAcct } from './AtLive';

// ---------- 基础 ----------

// 弱网指数退避基准（对齐 AtChat.RETRY_BACKOFF_MS 口径）
const HF_RETRY_BACKOFF_MS: number = 1000;
// 单次上传读超时（大文件直传）
const HF_UPLOAD_READ_MS: number = 30000;

// 取数请求硬截止：沿用 AtLocalCore 档位（短 5s / 中 10s / 大 20s）。
// 截止包住 hfRetry 的全部重试与多地址 failover——否则 2 次重试 × 6s 读超时
// 会把页面等待时间成倍拉长，正是「35s 仍在加载中」的成因之一。
const HF_FETCH_TIMEOUT_MS: number = TIER_MID_MS;
const HF_BODY_TIMEOUT_MS: number = TIER_BIG_MS;

const HF_LOG_DOMAIN: number = 0xFF00;
const HF_LOG_TAG: string = 'atFiles';
const HF_TIMEOUT_MARK: string = 'atFiles timeout after';

// 请求级硬截止：开始 / 结束 / 超时三态都打 atFiles tag（可按 hilog 的 atFiles 定位挂住的那条）。
// 超时抛 HfError(code='timeout')，页面据此进错误态；原生请求不可取消，晚到结果由
// 页面 reqSeq 丢弃，UI 终态不依赖它返回。
export async function hfDeadline<T>(tag: string, ms: number, task: Promise<T>): Promise<T> {
  const started: number = Date.now();
  hilog.info(HF_LOG_DOMAIN, HF_LOG_TAG, 'req=%{public}s phase=start budget=%{public}d', tag, ms);
  return await new Promise<T>((resolve, reject): void => {
    const timer: number = setTimeout((): void => {
      hilog.warn(HF_LOG_DOMAIN, HF_LOG_TAG,
        'req=%{public}s phase=timeout elapsed=%{public}d budget=%{public}d',
        tag, Date.now() - started, ms);
      reject(new HfError(0, `${HF_TIMEOUT_MARK} ${ms}ms`, 'timeout'));
    }, ms);
    task.then((v: T): void => {
      clearTimeout(timer);
      hilog.info(HF_LOG_DOMAIN, HF_LOG_TAG, 'req=%{public}s phase=done elapsed=%{public}d',
        tag, Date.now() - started);
      resolve(v);
    }, (e: Object): void => {
      clearTimeout(timer);
      const msg: string = e instanceof Error ? (e as Error).message : String(e);
      hilog.error(HF_LOG_DOMAIN, HF_LOG_TAG,
        'req=%{public}s phase=fail elapsed=%{public}d err=%{public}s',
        tag, Date.now() - started, msg);
      reject(e instanceof Error ? e as Error : new Error(String(e)));
    });
  });
}

// 页面 / 组件统一判超时（HfError.code='timeout' 或旧的 AtChat 文案前缀）
export function hfIsTimeoutError(e: Object): boolean {
  if (e instanceof HfError) {
    const he: HfError = e as HfError;
    return he.code === 'timeout' || he.message.indexOf(HF_TIMEOUT_MARK) === 0;
  }
  return e instanceof Error && (e as Error).message.indexOf(HF_TIMEOUT_MARK) === 0;
}

// 传输层（超时 / 不可达）指数退避重试；HTTP 错误响应不在此重试（由调用方判 status）。
async function hfRetry<T>(fn: () => Promise<T>, attempts: number): Promise<T> {
  let lastErr: Error | null = null;
  for (let i = 0; i < attempts; i++) {
    try {
      return await fn();
    } catch (e) {
      lastErr = e as Error;
      if (i < attempts - 1) {
        await sleepMs(HF_RETRY_BACKOFF_MS * (i + 1));
      }
    }
  }
  throw lastErr !== null ? lastErr : new Error('hf retry exhausted');
}

// controller 端点基础路径（name = 个人文件属主）
function hfCtlBase(name: string, sub: string): string {
  return `/controller/api/v1/humans/${quote(name, '')}/${sub}`;
}

// 直拨鉴权（与 dialController 同口径）
function hfToken(conn: AtConnection): string {
  const ctl: string = resolvedCtlToken(conn);
  return ctl.length > 0 ? ctl : conn.matrix.accessToken;
}

// ---------- 错误构造 ----------

// HTTP 响应 → HfError（status + message/detail/error + code；非 JSON 裸词 → code）
export function hfErrorFromResp(resp: http.HttpResponse): HfError {
  const status: number = resp.responseCode;
  let message: string = '';
  let code: string = '';
  const result: Object = resp.result;
  if (typeof result === 'string') {
    const s: string = result;
    try {
      const j: Record<string, Object> | null = objOf(JSON.parse(s));
      if (j !== null) {
        message = strOf(j, 'message', '') || strOf(j, 'detail', '') || strOf(j, 'error', '');
        code = strOf(j, 'code', '');
      }
    } catch (e) {
      const trimmed: string = s.trim();
      if (/^[A-Za-z][A-Za-z0-9_]{1,63}$/.test(trimmed)) {
        code = trimmed;
      } else if (trimmed.length > 0) {
        message = trimmed;
      }
    }
  }
  if (message.length === 0) {
    message = `HTTP ${status}`;
  }
  return new HfError(status, message, code);
}

// 配额域用户错误文案（插件 manage/files/hfError.ts hfErrorText 1:1 裁剪版）：
// 保留配额端点可达分支——400 路径非法 / 403 无权限 / 404 无权限或不存在 /
// 413 + quota_exceeded 配额已满；default 回落 e.message（HfError 经
// hfErrorFromResp 恒带 message，裸 HTTP 时 = "HTTP {status}"，等价插件的
// `e.message || HTTP ${e.status}` 兜底）。文件上传专属分支（max_bytes /
// object_missing / checksum_mismatch / 409 / 412 / 413-size_exceeded）仅
// presign/commit 端点可达，不在此复现——上传路径继续用组件侧 errText。
// 非 HfError（工作区访问域 AtRequestError 抛 'HTTP {code}'）：解析前缀
// 取状态码（同 teamFetch.httpStatusOf 口径）走同一 400/403/404 映射——
// 弹窗错误文案与配额域统一，不向用户甩裸 'HTTP 403'。
export function hfErrorText(e: Error): string {
  if (e instanceof HfError) {
    const he: HfError = e as HfError;
    if (he.status === 400) {
      return t($r('app.string.at_hf_err_400'));
    }
    if (he.status === 403) {
      return t($r('app.string.at_hf_err_403'));
    }
    if (he.status === 404) {
      return t($r('app.string.at_hf_err_404'));
    }
    if (he.status === 413 && he.code === 'quota_exceeded') {
      return t($r('app.string.at_hf_err_413_quota'));
    }
    return e.message.length > 0 ? e.message : String(e);
  }
  const msg: string = e.message;
  if (msg.indexOf('HTTP ') === 0 && msg.length >= 8) {
    const st: number = Number(msg.slice(5, 8));
    if (!isNaN(st)) {
      if (st === 400) {
        return t($r('app.string.at_hf_err_400'));
      }
      if (st === 403) {
        return t($r('app.string.at_hf_err_403'));
      }
      if (st === 404) {
        return t($r('app.string.at_hf_err_404'));
      }
    }
  }
  return e.message.length > 0 ? e.message : String(e);
}

// presign / 直传失败时是否回退直写（插件 shouldFallbackToDirect 同集）
export function hfShouldFallbackToDirect(status: number): boolean {
  return status === 404 || status === 405 || status === 500 || status === 501 ||
    status === 502 || status === 503;
}

// ---------- 列目录（双形态） ----------

// 列目录。recursive / cursor 任一启用 → #1518 query 端点；否则老形态尾斜杠端点。
export async function hfListFiles(conn: AtConnection, name: string, dir: string,
  opts: HfListOpts): Promise<HfListResult> {
  const encDir: string = hfEncPath(dir, quote);
  let pathWithQuery: string;
  if (opts.recursive || opts.cursor.length > 0) {
    const q: string[] = [];
    if (encDir.length > 0) {
      q.push(`path=${quote(encDir, '')}`);
    }
    if (opts.recursive) {
      q.push('recursive=1');
    }
    if (opts.limit > 0) {
      q.push(`limit=${opts.limit}`);
    }
    if (opts.cursor.length > 0) {
      q.push(`cursor=${quote(opts.cursor, '')}`);
    }
    pathWithQuery = `${hfCtlBase(name, 'files')}?${q.join('&')}`;
  } else {
    pathWithQuery = `${hfCtlBase(name, 'files')}${encDir.length > 0 ? '/' + encDir : ''}/`;
  }
  let resp: http.HttpResponse;
  try {
    resp = await hfDeadline<http.HttpResponse>('list', HF_FETCH_TIMEOUT_MS,
      hfRetry(() => doAtRequest(pathWithQuery, http.RequestMethod.GET, null, conn), 2));
  } catch (e) {
    if (hfIsTimeoutError(e)) {
      dropInflightGet(pathWithQuery);
    }
    throw e as Error;
  }
  if (!okOf(resp)) {
    throw hfErrorFromResp(resp);
  }
  return hfParseListPayload(jsonOf(resp), dir);
}

// ---------- 读 / 写 / 删（原始字节） ----------

// 读文件字节（2xx → ArrayBuffer；否则抛 HfError）
export async function hfReadFileBytes(conn: AtConnection, name: string, path: string): Promise<ArrayBuffer> {
  const encPath: string = hfEncPath(path, quote);
  if (encPath.length === 0) {
    throw new HfError(0, 'empty path', '');
  }
  const resp: http.HttpResponse =
    await hfDeadline<http.HttpResponse>('read', HF_BODY_TIMEOUT_MS,
      hfRetry(() => doAtRequestBinary(`${hfCtlBase(name, 'files')}/${encPath}`, conn), 2));
  if (!okOf(resp)) {
    throw hfErrorFromResp(resp);
  }
  const result: Object = resp.result;
  if (result instanceof ArrayBuffer) {
    return result;
  }
  // 文本回退（个别代理按字符串返回）
  return utf8ToBytes(typeof result === 'string' ? result as string : '').buffer;
}

// HEAD stat（控制器不支持 → 405，回空；调用方可容忍缺省）
export async function hfStatFile(conn: AtConnection, name: string, path: string): Promise<Record<string, Object>> {
  const encPath: string = hfEncPath(path, quote);
  if (encPath.length === 0) {
    return {};
  }
  try {
    const resp: http.HttpResponse =
      await hfDeadline<http.HttpResponse>('stat', TIER_SHORT_MS,
        doAtRequest(`${hfCtlBase(name, 'files')}/${encPath}`, http.RequestMethod.HEAD, null, conn));
    return { 'status': resp.responseCode };
  } catch (e) {
    return {};
  }
}

// atls 取消（reqRef.cancel() 触发的传输错误，消息前缀 atls:cancelled）
function hfIsCancelledError(e: Object): boolean {
  const be = e as BusinessError;
  const msg: string = typeof be.message === 'string' ? be.message : '';
  return msg.indexOf('atls:cancelled') === 0;
}

// 取消结果（499 非 failover 状态 → 调用方直接抛错，不再换地址重试）
function hfCancelledResult(): DialResult {
  return {
    code: 499,
    text: 'cancelled',
    bytes: null,
    contentType: '',
    wwwAuthenticate: '',
    setCookie: '',
    server: ''
  };
}

// 直拨 JSON（ordered 地址 failover；body 可为 null；extraHeaders 透传如 If-Match）。
// reqRef 非空时在途可取消：取消 → 立即 499（不继续 failover，避免「取消后又传到下一地址」）。
async function hfCtlJson(conn: AtConnection, method: http.RequestMethod, pathAndQuery: string,
  body: string | null, rawBody: ArrayBuffer | null, contentType: string | null,
  extraHeaders: Record<string, string>, readMs: number,
  reqRef: RequestRef | null = null): Promise<DialResult> {
  const addrs = orderedAddresses(conn, 'controller');
  const token: string = hfToken(conn);
  let last: DialResult | null = null;
  for (const a of addrs) {
    const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const ah: Record<string, string> = headersForUrl(a.url, conn);
    for (const k of Object.keys(ah)) {
      h[k] = ah[k];
    }
    for (const k of Object.keys(extraHeaders)) {
      h[k] = extraHeaders[k];
    }
    const o: DialOpts = {
      url: baseUrlOf(a) + pathAndQuery,
      method: method,
      body: body,
      rawBody: rawBody,
      contentType: contentType,
      headers: h,
      connectMs: TIER_MID_MS,
      readMs: readMs,
      binary: false
    };
    if (reqRef !== null) {
      o.reqRef = reqRef;
    }
    try {
      const r: DialResult = await httpOnce(o);
      if (r.code < 400 || !shouldFailoverStatus(r.code)) {
        return r;
      }
      last = r;
    } catch (e) {
      if (hfIsCancelledError(e)) {
        return hfCancelledResult();
      }
      // 传输层失败 → 下一地址
      last = null;
    }
  }
  if (last !== null) {
    return last;
  }
  return {
    code: 0,
    text: 'request failed: all addresses unreachable',
    bytes: null,
    contentType: '',
    wwwAuthenticate: '',
    setCookie: '',
    server: ''
  };
}

// 写文件（原始字节 PUT + 可选 If-Match）。ifMatch 空 = 覆盖写。
export async function hfWriteFile(conn: AtConnection, name: string, path: string,
  bytes: Uint8Array, ifMatch: string,
  reqRef: RequestRef | null = null): Promise<HfWriteResult> {
  const encPath: string = hfEncPath(path, quote);
  if (encPath.length === 0) {
    throw new HfError(0, 'empty path', '');
  }
  const extra: Record<string, string> = {};
  if (ifMatch.length > 0) {
    extra['If-Match'] = ifMatch;
  }
  const raw: ArrayBuffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  const r: DialResult =
    await hfCtlJson(conn, http.RequestMethod.PUT, `${hfCtlBase(name, 'files')}/${encPath}`,
      null, raw, 'application/octet-stream', extra, TIER_BIG_MS, reqRef);
  if (r.code < 200 || r.code >= 300) {
    throw new HfError(r.code, r.text.length > 0 ? r.text : `HTTP ${r.code}`, '');
  }
  let j: Record<string, Object> | null = null;
  try {
    j = objOf(JSON.parse(r.text));
  } catch (e) {
    j = null;
  }
  const out: HfWriteResult = j !== null
    ? new HfWriteResult(strOf(j, 'path', path), numOf(j, 'size', bytes.length), strOf(j, 'etag', ''))
    : new HfWriteResult(path, bytes.length, '');
  fsWriteHook(path, bytes, out.etag);
  return out;
}

// 编辑保存（PUT + If-Match；etag 空 = 无并发保护覆盖写。412 = 远端已变更）。
export async function hfEditFile(conn: AtConnection, name: string, path: string,
  etag: string, text: string): Promise<HfWriteResult> {
  const bytes: Uint8Array = utf8ToBytes(text);
  return await hfWriteFile(conn, name, path, bytes, etag);
}

// 读 + 覆盖写（无 If-Match）。移动 / 复制的拷贝腿。
export async function hfCopyFile(conn: AtConnection, name: string,
  srcRel: string, dstRel: string): Promise<void> {
  const bytes: ArrayBuffer = await hfReadFileBytes(conn, name, srcRel);
  await hfWriteFile(conn, name, dstRel, new Uint8Array(bytes), '');
}

// 删文件（→ 回收站，非物理）。返回 trashId（可能空）。
export async function hfDeleteFile(conn: AtConnection, name: string, path: string): Promise<string> {
  const encPath: string = hfEncPath(path, quote);
  if (encPath.length === 0) {
    throw new HfError(0, 'empty path', '');
  }
  const resp: http.HttpResponse = await hfRetry(
    () => doAtRequest(`${hfCtlBase(name, 'files')}/${encPath}`, http.RequestMethod.DELETE, null, conn), 2);
  if (!okOf(resp)) {
    throw hfErrorFromResp(resp);
  }
  const j: Record<string, Object> = jsonOf(resp);
  return strOf(j, 'trashId', '');
}

// ---------- 重命名 / 移动（控制器无 move 端点 → 客户端 拷贝-删除） ----------

// 删失败 → 尽力回滚已写的新副本，再抛原错（回滚本身失败只追加提示）。
async function hfRollbackCopy(conn: AtConnection, name: string, dstRel: string, orig: Error): Promise<never> {
  try {
    await hfDeleteFile(conn, name, dstRel);
  } catch (e) {
    throw new HfError(orig instanceof HfError ? (orig as HfError).status : 0,
      tf($r('app.string.at_files_rollback_failed'), orig.message), '');
  }
  throw orig;
}

// 移动 / 重命名单文件（同目录改名 = dstRel 换名）。覆盖写（无 If-Match）。
export async function hfMoveFile(conn: AtConnection, name: string,
  srcRel: string, dstRel: string): Promise<void> {
  await hfCopyFile(conn, name, srcRel, dstRel);
  try {
    await hfDeleteFile(conn, name, srcRel);
  } catch (e) {
    await hfRollbackCopy(conn, name, dstRel, e instanceof Error ? e : new Error(String(e)));
  }
}

// 移动目录（递归逐文件：先逐份拷贝，再深→浅删旧，最后删旧目录；
// 任一步失败 → 尽力删掉本次已写的新副本后抛错）。
export async function hfMoveDirectory(conn: AtConnection, name: string,
  srcDir: string, dstDir: string): Promise<void> {
  const src: string = srcDir.replace(/^\/+/, '');
  const dst: string = dstDir.replace(/^\/+/, '');
  if (src.length === 0 || dst.length === 0 || src === dst) {
    return;
  }
  const opts: HfListOpts = new HfListOpts();
  opts.recursive = true;
  const res: HfListResult = await hfListFiles(conn, name, src, opts);
  const files: HfEntry[] = [];
  for (const e of res.entries) {
    if (!e.isDir) {
      files.push(e);
    }
  }
  const created: string[] = [];
  try {
    for (const f of files) {
      const tail: string = f.rel.length > src.length ? f.rel.slice(src.length) : '';
      const to: string = `${dst}${tail}`;
      await hfCopyFile(conn, name, f.rel, to);
      created.push(to);
    }
    // 深 → 浅删旧文件（先删深处，避免先删父目录后子路径失效）
    files.sort((a: HfEntry, b: HfEntry): number =>
      b.rel.split('/').length - a.rel.split('/').length);
    for (const f of files) {
      await hfDeleteFile(conn, name, f.rel);
    }
    await hfDeleteFile(conn, name, src);
  } catch (e) {
    const orig: Error = e instanceof Error ? e : new Error(String(e));
    // 尽力回滚本次已写的新副本（逐个，失败不再追加）
    for (const to of created) {
      try {
        await hfDeleteFile(conn, name, to);
      } catch (e2) {
        // 回滚尽力而为：残留由回收站 / 下次操作清理
      }
    }
    throw orig;
  }
}

// ---------- 回收站 ----------

export async function hfListTrash(conn: AtConnection, name: string): Promise<HfTrashEntry[]> {
  const path: string = `${hfCtlBase(name, 'trash')}`;
  let resp: http.HttpResponse;
  try {
    resp = await hfDeadline<http.HttpResponse>('trashList', HF_FETCH_TIMEOUT_MS,
      hfRetry(() => doAtRequest(path, http.RequestMethod.GET, null, conn), 2));
  } catch (e) {
    if (hfIsTimeoutError(e)) {
      dropInflightGet(path);
    }
    throw e as Error;
  }
  if (!okOf(resp)) {
    throw hfErrorFromResp(resp);
  }
  const j: Record<string, Object> = jsonOf(resp);
  const out: HfTrashEntry[] = [];
  const rawArr: Object = j['entries'];
  if (Array.isArray(rawArr)) {
    for (const r of rawArr as Object[]) {
      const ro: Record<string, Object> | null = objOf(r);
      if (ro === null) {
        continue;
      }
      out.push(new HfTrashEntry(
        strOf(ro, 'id', ''),
        strOf(ro, 'path', ''),
        numOf(ro, 'size', 0),
        strOf(ro, 'deletedAt', ''),
        strOf(ro, 'caller', ''),
        strOf(ro, 'role', '')
      ));
    }
  }
  return out;
}

// 恢复。overwrite = 目标已存在时覆盖（admin-only；否则 403 / 409）。
export async function hfRestoreTrash(conn: AtConnection, name: string, id: string,
  overwrite: boolean): Promise<void> {
  const q: string = overwrite ? '?overwrite=1' : '';
  const resp: http.HttpResponse = await hfRetry(
    () => doAtRequest(`${hfCtlBase(name, 'trash')}/${quote(id, '')}/restore${q}`, http.RequestMethod.POST, null, conn), 2);
  if (!okOf(resp)) {
    throw hfErrorFromResp(resp);
  }
}

// 物理删除（admin-only；非 admin 403）。
export async function hfPurgeTrash(conn: AtConnection, name: string, id: string): Promise<void> {
  const resp: http.HttpResponse = await hfRetry(
    () => doAtRequest(`${hfCtlBase(name, 'trash')}/${quote(id, '')}`, http.RequestMethod.DELETE, null, conn), 2);
  if (!okOf(resp)) {
    throw hfErrorFromResp(resp);
  }
}

// ---------- 配额 ----------

export async function hfGetQuota(conn: AtConnection, name: string): Promise<HfQuota> {
  const path: string = `${hfCtlBase(name, 'quota')}`;
  let resp: http.HttpResponse;
  try {
    resp = await hfDeadline<http.HttpResponse>('quota', HF_FETCH_TIMEOUT_MS,
      hfRetry(() => doAtRequest(path, http.RequestMethod.GET, null, conn), 2));
  } catch (e) {
    if (hfIsTimeoutError(e)) {
      dropInflightGet(path);
    }
    throw e as Error;
  }
  if (!okOf(resp)) {
    throw hfErrorFromResp(resp);
  }
  const j: Record<string, Object> = jsonOf(resp);
  const qb: Object = j['quotaBytes'];
  const qf: Object = j['quotaFiles'];
  return new HfQuota(
    numOf(j, 'usedBytes', 0),
    typeof qb === 'number' ? qb as number : null,
    typeof qf === 'number' ? qf as number : null
  );
}

// 编辑配额（admin-only）。quotaBytes = null 表无限制。
export async function hfSetQuota(conn: AtConnection, name: string, quotaBytes: number | null,
  quotaFiles: number | null): Promise<void> {
  let body: string;
  if (quotaBytes === null) {
    body = '{"quotaBytes":null}';
  } else {
    const o: Record<string, Object> = {};
    o['quotaBytes'] = quotaBytes;
    if (quotaFiles !== null) {
      o['quotaFiles'] = quotaFiles;
    }
    body = JSON.stringify(o);
  }
  const resp: http.HttpResponse = await hfRetry(
    () => doAtRequest(`${hfCtlBase(name, 'quota')}`, http.RequestMethod.PUT, body, conn), 2);
  if (!okOf(resp)) {
    throw hfErrorFromResp(resp);
  }
}

// ---------- 上传（presign 直传 → commit；失败回退直写） ----------

function hfParseTicket(j: Record<string, Object>): HfPresignTicket | null {
  const url: string = strOf(j, 'url', '');
  if (url.length === 0) {
    return null;
  }
  const method: string = strOf(j, 'method', 'PUT');
  const fields: Record<string, string> = {};
  const rawFields: Object = j['fields'];
  if (typeof rawFields === 'object' && rawFields !== null && !Array.isArray(rawFields)) {
    const rf: Record<string, Object> = rawFields as Record<string, Object>;
    for (const k of Object.keys(rf)) {
      const v: Object = rf[k];
      fields[k] = typeof v === 'string' ? v as string : String(v);
    }
  }
  const expiresAt: string = strOf(j, 'expiresAt', '');
  let maxBytes: number = 0;
  const mb: Object = j['maxBytes'];
  if (typeof mb === 'number') {
    maxBytes = mb as number;
  }
  return new HfPresignTicket(method, url, fields, expiresAt, maxBytes);
}

// presign 票是否过期（无过期信息 → 乐观未过期，commit 兜底）
export function hfIsTicketExpired(ticket: HfPresignTicket): boolean {
  if (ticket.expiresAt.length === 0) {
    return false;
  }
  const t: number = Date.parse(ticket.expiresAt);
  if (isNaN(t)) {
    return false;
  }
  return t <= Date.now();
}

// presign 直传（打绝对 URL；PUT 裸字节 / POST multipart；不带鉴权头）。
async function hfPutPresigned(ticket: HfPresignTicket, bytes: Uint8Array,
  fileName: string, reqRef: RequestRef | null = null): Promise<DialResult> {
  const methodUp: string = ticket.method.toUpperCase();
  if (methodUp === 'POST') {
    const mp: ArrayBuffer = hfMultipartBody(ticket.fields, fileName, bytes, 'application/octet-stream');
    const ct: string = `multipart/form-data; boundary=${hfBoundary}`;
    const o: DialOpts = {
      url: ticket.url,
      method: http.RequestMethod.POST,
      body: null,
      rawBody: mp,
      contentType: ct,
      headers: {},
      connectMs: TIER_MID_MS,
      readMs: HF_UPLOAD_READ_MS,
      binary: false
    };
    if (reqRef !== null) {
      o.reqRef = reqRef;
    }
    return await httpOnce(o);
  }
  const raw: ArrayBuffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  const o: DialOpts = {
    url: ticket.url,
    method: http.RequestMethod.PUT,
    body: null,
    rawBody: raw,
    contentType: null,
    headers: {},
    connectMs: TIER_MID_MS,
    readMs: HF_UPLOAD_READ_MS,
    binary: false
  };
  if (reqRef !== null) {
    o.reqRef = reqRef;
  }
  return await httpOnce(o);
}

const hfBoundary: string = `----hfboundary${Date.now().toString(36)}`;

// 手工 multipart（字段在前、file 在后；对齐 doAtUpload 拼装）
function hfMultipartBody(fields: Record<string, string>, fileName: string,
  fileBytes: Uint8Array, fileContentType: string): ArrayBuffer {
  const boundary: string = hfBoundary;
  const chunks: Uint8Array[] = [];
  for (const key of Object.keys(fields)) {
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
  return body.buffer;
}

// 读沙箱临时文件全量字节（picker 落盘路径；调用方负责 removeTemp）
export function hfReadLocalFile(path: string): Uint8Array {
  const stat: fileIo.Stat = fileIo.statSync(path);
  const f: fileIo.File = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
  try {
    const buf: ArrayBuffer = new ArrayBuffer(stat.size);
    const read: number = fileIo.readSync(f.fd, buf);
    return new Uint8Array(buf, 0, read);
  } finally {
    fileIo.closeSync(f);
  }
}

// 上传编排：presign → （过期重签一次）→ 直传 → commit；任一回退点 → 直写。
// reqRef 非空 = 在途可取消（取消 → 抛 HfError(499, 'cancelled')，不回退直写）。
export async function hfUploadFile(conn: AtConnection, name: string, path: string,
  bytes: Uint8Array, fileName: string,
  reqRef: RequestRef | null = null): Promise<HfWriteResult> {
  const encPath: string = hfEncPath(path, quote);
  if (encPath.length === 0) {
    throw new HfError(0, 'empty path', '');
  }
  const size: number = bytes.length;
  const presignPath: string = `${hfCtlBase(name, 'files')}/${encPath}?presign=1`;
  const commitPath: string = `${hfCtlBase(name, 'files')}/${encPath}/commit`;

  let ticket: HfPresignTicket | null = null;
  try {
    const pr: http.HttpResponse =
      await hfRetry(() => doAtRequest(presignPath, http.RequestMethod.POST, null, conn), 2);
    if (okOf(pr)) {
      ticket = hfParseTicket(jsonOf(pr));
    } else if (!hfShouldFallbackToDirect(pr.responseCode)) {
      throw hfErrorFromResp(pr);
    }
  } catch (e) {
    const he: HfError | null = e instanceof HfError ? e as HfError : null;
    if (he !== null) {
      throw he; // 确定性 HTTP 错误（401/403/409/412/413）直接抛
    }
    // 传输层失败 → 回退直写
  }

  if (ticket !== null && hfIsTicketExpired(ticket)) {
    ticket = null; // 过期 → 走直写（commit 语义由直写等价覆盖）
  }

  if (ticket === null) {
    return await hfWriteFile(conn, name, path, bytes, '', reqRef);
  }

  if (ticket.maxBytes > 0 && size > ticket.maxBytes) {
    throw new HfError(413, `size_exceeded: ${size} > ${ticket.maxBytes}`, 'size_exceeded');
  }

  let put: DialResult;
  try {
    put = await hfPutPresigned(ticket, bytes, fileName, reqRef);
  } catch (e) {
    if (hfIsCancelledError(e)) {
      throw new HfError(499, 'cancelled', 'cancelled'); // 取消不回退直写
    }
    return await hfWriteFile(conn, name, path, bytes, '', reqRef); // 直传传输失败 → 回退直写
  }
  if (put.code < 200 || put.code >= 300) {
    if (put.code === 499) {
      throw new HfError(499, 'cancelled', 'cancelled');
    }
    if (hfShouldFallbackToDirect(put.code)) {
      return await hfWriteFile(conn, name, path, bytes, '', reqRef);
    }
    throw new HfError(put.code, put.text.length > 0 ? put.text : `HTTP ${put.code}`, '');
  }

  const cr: http.HttpResponse =
    await hfRetry(() => doAtRequest(commitPath, http.RequestMethod.POST, null, conn), 2);
  if (!okOf(cr)) {
    throw hfErrorFromResp(cr);
  }
  const cj: Record<string, Object> = jsonOf(cr);
  const out: HfWriteResult =
    new HfWriteResult(strOf(cj, 'path', path), numOf(cj, 'size', size), strOf(cj, 'etag', ''));
  fsWriteHook(path, bytes, out.etag);
  return out;
}

// ---------- 视图记忆（atc 持久化排序 / 上次目录） ----------

// 视图记忆含 lastDir（上一账号的目录路径），按账号隔离；未登录回 anon
function hfViewKey(): string {
  const acct: string = getStorageAcct().trim();
  return atcKey(['files', 'view', acct.length > 0 ? acct : 'anon']);
}

export async function hfLoadView(): Promise<HfViewState> {
  const entry: AtcEntry | null = await atcGet(hfViewKey());
  if (entry === null) {
    return new HfViewState();
  }
  return HfViewState.fromJSON(entry.data);
}

export function hfSaveView(view: HfViewState): void {
  void atcSet(hfViewKey(), view.toJSON(), { cls: 'hf', acct: getStorageAcct() });
}

// 展示用回收站路径（剥 files/ 前缀）—— 透传模型工具，供 UI 直接引用
export function hfDisplayTrashPath(p: string): string {
  return hfNormTrashPath(p);
}
