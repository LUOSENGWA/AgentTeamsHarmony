/*
 * 个人文件域离线镜像 —— 同步引擎（只读 pull；不做双向合并）。
 *
 * 协议契约（控制器源码为权威）：
 *  - 全量快照 GET files?recursive=1&limit=1000[&cursor=nextKey]：
 *    {entries:[{path:"files/<rel>",size,etag,updatedAt?}], nextKey|null}；
 *    上页 nextKey 原样回传 ?cursor=，页连续不重不漏；目录/tombstone/.keep
 *    不在列表里（控制器已过滤）→ 列表即「现存文件全集」。
 *  - 增量 GET files/changes?since=<cursor>&limit=1000：
 *    {items:[{path,size,etag,op:"put"|"restore"}], deleted:[path], cursor}；
 *    无变更 → items/deleted 空 + 请求 since 原样回（零字节稳态）；
 *    410 {"code":"CursorExpired","latest":"v1:<id>"} → 全量快照 + 从 latest 续；
 *    400 {"code":"InvalidCursor"}（since 缺失/畸形）→ 保守全量；
 *    purge 条目只推进游标、不进 items/deleted；同一路径可同页双现
 *    （删除后又重建）→ 应用序 deleted 先、items 后（后建者不可丢）。
 *  - 下载 GET files/{p}：ETag 重校验 —— If-None-Match 用裸 etag（控制器
 *    BareETag 归一化接受）→ 304 无体跳过；响应 ETag 头为引号形，本引擎
 *    的 etag 一律取列表/变更载荷里的裸形（与索引同形）。
 *  - 游标 opaque，客户端永不解析、只原样回传。
 *
 * 下载 = @kit.NetworkKit http 流式（requestInStream）+ @kit.CoreFileKit
 * 分片落盘：任何时刻内存中只有一片 chunk，不整文件读入（大文件内存红线）。
 * 元数据（列表/变更）走本地 atls 拨号层（多地址故障切换 + 稳定 TLS 指纹），
 * 与个人文件域既有请求同路径同鉴权口径。
 *
 * 弱网口径：每轮 30s/200 文件预算，预算尽即收尾（本轮已按文件落盘的部分
 * 保留，不计失败、不退避）；网络/5xx/429 每请求至多 4 次尝试（等待
 * 0.5s × 2^n × (1±20%)），确定性 4xx/304 不重试；>8MiB 文件队列置底、
 * 当轮只入队，下轮队列置顶（无无限推迟）；调度 = 首轮 60s 后 300s±10%，
 * 失败退避 min(300s×2^n, 120s)，后台暂停、前台补跑（实现在 FileSyncParts）。
 */

import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AtConnection } from '../ConnectionStore';
import {
  DialResult,
  TIER_MID_MS,
  baseUrlOf,
  headersForUrl,
  httpOnce,
  orderedAddresses,
  quote,
  resolvedCtlToken,
  shouldFailoverStatus,
  sleepMs
} from './AtLocalCore';
import { AtAddress } from '../ConnectionStore';
import { arrOf, numOf, objOf, recOf, strArrOf, strOf } from '../JsonUtil';
import { HfListResult, hfEncPath, hfParseListPayload } from '../AtHumanFilesModels';
import {
  FileSyncState,
  FsIndexEntry,
  fsEnsureDir,
  fsFileExists,
  fsMirrorPath,
  fsMirrorRoot,
  fsMoveFile,
  fsRelSafe,
  fsUnlink,
  fsWriteMirrorFile
} from './FileSyncState';
import { FsStreamOutcome, fsStreamGet } from './FileSyncParts';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atFileSync';

// 列表 / 变更分页（控制器 limit 上限即 1000）
const FS_PAGE_LIMIT: number = 1000;

// ---------- 模块级状态单例（页面 / 调度器共享同一实例） ----------

let gState: FileSyncState | null = null;

export function fsStateOf(): FileSyncState | null {
  return gState;
}

export function fsStateSet(s: FileSyncState | null): void {
  gState = s;
}

// 单写者锁（模块级）：调度器与 UI「立即同步」都走 fsRunRound，App 无控制器
// lock 文件可用。置位与检查都在首个 await 之前同步完成 → 不可能并发入轮。
// 不能用 st.syncing 当门：调度器（FileSyncParts）调用前已预置 syncing=true，
// 用它判重会把调度轮次全部 no-op。
let gRoundInFlight: boolean = false;

export function fsRoundInFlight(): boolean {
  return gRoundInFlight;
}

// ---------- 错误 ----------

// code = HTTP 状态（0 = 传输层 / 解析层）。引擎内部信号，不是 UI 错误。
export class FsError extends Error {
  code: number;

  constructor(code: number, message: string) {
    super(message);
    this.name = 'FsError';
    this.code = code;
  }
}

// 远端文件元数据（列表 / 变更条目归一化后）
class FsRemoteMeta {
  size: number;
  etag: string;

  constructor(size: number, etag: string) {
    this.size = size;
    this.etag = etag;
  }
}

// ---------- 鉴权 / 基础路径（与个人文件域直拨同口径） ----------

function fsToken(conn: AtConnection): string {
  const ctl: string = resolvedCtlToken(conn);
  return ctl.length > 0 ? ctl : conn.matrix.accessToken;
}

function fsCtlBase(name: string, sub: string): string {
  return `/api/v1/humans/${quote(name, '')}/${sub}`;
}

// ---------- 元数据 GET（atls 拨号；ordered 地址故障切换，2xx 即止） ----------

async function fsCtlGet(conn: AtConnection, pathAndQuery: string): Promise<DialResult> {
  const addrs: AtAddress[] = orderedAddresses(conn, 'controller');
  const token: string = fsToken(conn);
  let last: DialResult | null = null;
  for (const a of addrs) {
    const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const ah: Record<string, string> = headersForUrl(a.url, conn);
    for (const k of Object.keys(ah)) {
      h[k] = ah[k];
    }
    try {
      const r: DialResult = await httpOnce({
        url: baseUrlOf(a) + pathAndQuery,
        method: http.RequestMethod.GET,
        body: null,
        rawBody: null,
        contentType: null,
        headers: h,
        connectMs: TIER_MID_MS,
        readMs: TIER_MID_MS,
        binary: false
      });
      if (r.code < 400 || !shouldFailoverStatus(r.code)) {
        return r;
      }
      last = r;
    } catch (e) {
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

// ---------- 弱网：轮预算 + 每请求重试 + 大文件推迟 ----------

// 轮预算：单轮至多 30s / 200 个文件。预算尽即提前收尾本轮（本轮已按文件
// 落盘的部分保留，下轮断点续）；预算尽不是轮失败（不触发调度器退避）。
const FS_ROUND_BUDGET_MS: number = 30000;
const FS_ROUND_BUDGET_FILES: number = 200;
// 大文件阈值：>8MiB 的文件首次见到只入队不下载（队列置底），下轮队列
// 置顶——小文件先完成、大文件不挤占整轮预算、也永不无限推迟。
const FS_LARGE_BYTES: number = 8 * 1024 * 1024;
// 每请求重试：至多 4 次尝试（仅网络失败 / 429 / 5xx 重试），等待 =
// 0.5s × 2^attempt × (1±20%)；确定性 4xx / 304 / 2xx 不重试。
const FS_RETRY_ATTEMPTS: number = 4;
const FS_RETRY_BASE_MS: number = 500;

// 预算耗尽。区别于 FsError：不是轮失败，只收尾本轮（状态已按文件落盘）。
class FsBudgetAbort extends Error {
  constructor() {
    super('round budget exhausted');
    this.name = 'FsBudgetAbort';
  }
}

// 暂停收尾（轮内用户打开暂停开关）：与预算尽同口径 —— 不是轮失败（不计失败、
// 不退避），本轮已按文件落盘的部分保留，恢复后下轮续。
class FsPausedAbort extends Error {
  constructor() {
    super('round paused');
    this.name = 'FsPausedAbort';
  }
}

// 单轮预算上下文：时间 + 文件数双限（文件数在开始下载时生效；已开始的
// 文件当轮完成，不中途断流）。
class FsRoundCtx {
  startTs: number = Date.now();
  filesStarted: number = 0;

  // 预算检查；越界即抛（重试等待后 / 每页 / 每文件开始前调用）
  budgetAbort(): void {
    if (Date.now() - this.startTs > FS_ROUND_BUDGET_MS ||
      this.filesStarted >= FS_ROUND_BUDGET_FILES) {
      throw new FsBudgetAbort();
    }
  }

  // 声明开始下载一个文件
  beginFile(): void {
    this.budgetAbort();
    this.filesStarted = this.filesStarted + 1;
  }
}

// 可重试 = 传输层（0）/ 限流（429）/ 服务端（5xx）
function fsRetryable(code: number): boolean {
  return code === 0 || code === 429 || code >= 500;
}

// 重试前等待：0.5s × 2^attempt × (1±20%)；睡眠消耗预算，醒来再查
async function fsRetrySleep(attempt: number, rc: FsRoundCtx): Promise<void> {
  const ms: number = Math.round(FS_RETRY_BASE_MS * Math.pow(2, attempt) *
    (1 + (Math.random() * 2 - 1) * 0.2));
  await sleepMs(ms);
  rc.budgetAbort();
}

// 带重试的元数据 GET（地址故障切换在拨号内；这里以整轮切换为单位重试）
async function fsCtlGetRetry(conn: AtConnection, pathAndQuery: string,
  rc: FsRoundCtx): Promise<DialResult> {
  let attempt: number = 0;
  let r: DialResult = await fsCtlGet(conn, pathAndQuery);
  while (fsRetryable(r.code) && attempt < FS_RETRY_ATTEMPTS - 1) {
    await fsRetrySleep(attempt, rc);
    attempt = attempt + 1;
    r = await fsCtlGet(conn, pathAndQuery);
  }
  return r;
}

// 带重试的文件下载（故障切换与状态语义在 fsStreamGet 内）
async function fsStreamGetRetry(conn: AtConnection, pathAndQuery: string,
  extra: Record<string, string>, destPath: string, rc: FsRoundCtx): Promise<FsStreamOutcome> {
  let attempt: number = 0;
  let o: FsStreamOutcome = await fsStreamGet(conn, pathAndQuery, extra, destPath);
  while (fsRetryable(o.code) && attempt < FS_RETRY_ATTEMPTS - 1) {
    await fsRetrySleep(attempt, rc);
    attempt = attempt + 1;
    o = await fsStreamGet(conn, pathAndQuery, extra, destPath);
  }
  return o;
}

// 从推迟队列移除一个文件（落盘由调用方既有的 save 承担）
function fsForgetDeferred(st: FileSyncState, p: string): void {
  const i: number = st.deferred.indexOf(p);
  if (i >= 0) {
    st.deferred.splice(i, 1);
  }
}

// ---------- 同步范围（include / exclude glob 过滤，files 根相对路径） ----------

// glob 语法子集（设置弹窗向用户说明的口径）：
//   ** = 含 '/' 的任意串（'docs/**' 匹配 docs/ 下全部）；
//   *  = 不含 '/' 的任意串（'*.tmp' 只匹配顶层 .tmp 文件）;
//   其余字符按字面量匹配（正则元字符 . + ? ( ) [ ] { } ^ $ | \ 已转义）；
//   整段 pattern 与 rel 全串匹配（非子串、无前缀自动补全）。
function fsGlobToRegExp(pattern: string): RegExp {
  let re: string = '^';
  let i: number = 0;
  while (i < pattern.length) {
    const c: string = pattern.charAt(i);
    if (c === '*') {
      if (i + 1 < pattern.length && pattern.charAt(i + 1) === '*') {
        re += '.*';
        i += 2;
      } else {
        re += '[^/]*';
        i += 1;
      }
      continue;
    }
    if (c === '.' || c === '+' || c === '?' || c === '(' || c === ')' ||
      c === '[' || c === ']' || c === '{' || c === '}' || c === '^' ||
      c === '$' || c === '|' || c === '\\') {
      re += `\\${c}`;
      i += 1;
      continue;
    }
    re += c;
    i += 1;
  }
  return new RegExp(`${re}$`);
}

// 范围判定：exclude 优先；include 非空时只有命中才在范围内（全空 = 全量）。
// 每条规则每次调用现编译：镜像文件量为百~千级，无需缓存。
export function fsInScope(st: FileSyncState, rel: string): boolean {
  for (const g of st.excludeGlobs) {
    if (g.length > 0 && fsGlobToRegExp(g).test(rel)) {
      return false;
    }
  }
  if (st.includeGlobs.length > 0) {
    let hit: boolean = false;
    for (const g of st.includeGlobs) {
      if (g.length > 0 && fsGlobToRegExp(g).test(rel)) {
        hit = true;
        break;
      }
    }
    if (!hit) {
      return false;
    }
  }
  return true;
}

// 把镜像裁剪到当前范围：越界（include/exclude）的索引条目 → 删索引 + 删本地
// 镜像文件 + 清本端写标记 + 出队。返回裁剪条数（0 = 未落盘）。
// 口径差异（vs 插件）：插件「关文件夹」保留本地副本、靠 unsync 显式删除；
// App 镜像 = 派生物（权威数据在远端），越界即删本地。
// 调用点：① 每轮开跑前（防御，默认全量 = no-op）② 设置弹窗「保存范围」后
// （即时生效，不依赖轮类型 —— 既定口径）。
export async function fsPruneToScope(ctx: common.UIAbilityContext, st: FileSyncState): Promise<number> {
  const stale: string[] = [];
  for (const p of st.index.keys()) {
    if (!fsInScope(st, p)) {
      stale.push(p);
    }
  }
  for (const p of stale) {
    st.index.delete(p);
    st.local.delete(p);
    fsForgetDeferred(st, p);
    if (fsRelSafe(p)) {
      fsUnlink(fsMirrorPath(ctx, p));
    }
  }
  if (stale.length > 0) {
    await st.save();
  }
  return stale.length;
}

// 冲突（同名不同 etag：远端版本与本地旧版分叉，即将被远端覆盖）：本地旧副本
// 改名为 <原路径>.conflict-<ts> 保留（原路径随即由下载覆盖），并记一条
// 'ts|rel|copyPath'（上限 50，新 → 旧）。改名失败跳过记录（原文件被覆盖，
// 可容忍）；下载若随后失败，索引 etag 仍不匹配 → 下轮重下，副本不丢。
function fsRecordConflict(ctx: common.UIAbilityContext, st: FileSyncState, rel: string): void {
  const dest: string = fsMirrorPath(ctx, rel);
  if (!fsFileExists(dest)) {
    return;
  }
  const ts: number = Date.now();
  const copy: string = `${dest}.conflict-${ts}`;
  if (fsMoveFile(dest, copy)) {
    st.recordConflict(ts, rel, copy);
  }
}

// ---------- 全量快照 ----------

// 递归列表（分页续传）→ 远端全集。失败抛 FsError（调用方按轮失败处理）。
// 进度：逐页累加 st.progressScanned（仅内存，不逐文件落盘；阶段末由调用方
// 随快照 save 落一次）。
async function fsFetchAll(conn: AtConnection, name: string, st: FileSyncState,
  rc: FsRoundCtx): Promise<Map<string, FsRemoteMeta>> {
  const base: string = fsCtlBase(name, 'files');
  const remote: Map<string, FsRemoteMeta> = new Map();
  let cursor: string = '';
  for (;;) {
    if (st.paused) {
      throw new FsPausedAbort(); // 暂停：每页边界优雅收尾
    }
    rc.budgetAbort(); // 每页开始前查预算（目录过大也收尾，已收的页有效）
    const q: string = `recursive=1&limit=${FS_PAGE_LIMIT}` +
      (cursor.length > 0 ? `&cursor=${quote(cursor, '')}` : '');
    const r: DialResult = await fsCtlGetRetry(conn, `${base}?${q}`, rc);
    if (r.code !== 200) {
      throw new FsError(r.code, `list files HTTP ${r.code}`);
    }
    let payload: Record<string, Object> | null = null;
    try {
      payload = objOf(JSON.parse(r.text));
    } catch (e) {
      payload = null;
    }
    if (payload === null) {
      throw new FsError(0, 'list files bad body');
    }
    const lst: HfListResult = hfParseListPayload(payload, '');
    let added: number = 0;
    for (const e of lst.entries) {
      if (e.isDir || !fsRelSafe(e.rel)) {
        continue;
      }
      remote.set(e.rel, new FsRemoteMeta(e.size, e.etag));
      added += 1;
    }
    st.progressScanned += added;
    if (lst.nextKey.length === 0) {
      return remote;
    }
    // 上页 nextKey 原样回传（key 游标；控制器重断言前缀防越权）
    cursor = lst.nextKey;
  }
}

// 逐文件下载到镜像（etag 命中跳过；304 跳过；写失败/截断 → 清残留，下轮续）。
// 队列序：此前推迟的（大文件/上轮未完成）→ 常规 → 首次见到 >8MiB 的
// （当轮只入队不下载，下轮置顶）。
async function fsDownloadMissing(conn: AtConnection, name: string, st: FileSyncState,
  ctx: common.UIAbilityContext, remote: Map<string, FsRemoteMeta>,
  rc: FsRoundCtx): Promise<number> {
  const base: string = fsCtlBase(name, 'files');
  const deferredQ: string[] = [];
  const normalQ: string[] = [];
  const largeQ: string[] = [];
  for (const p of remote.keys()) {
    const m: FsRemoteMeta | undefined = remote.get(p);
    if (m === undefined) {
      continue;
    }
    if (st.deferred.indexOf(p) >= 0) {
      deferredQ.push(p); // 上轮推迟 → 本轮最优先
    } else if (m.size > FS_LARGE_BYTES) {
      largeQ.push(p); // 首次见到的大文件 → 置底（只入队）
    } else {
      normalQ.push(p);
    }
  }
  const order: string[] = [];
  for (const p of deferredQ) {
    order.push(p);
  }
  for (const p of normalQ) {
    order.push(p);
  }
  for (const p of largeQ) {
    order.push(p);
  }
  let n: number = 0;
  for (const p of order) {
    if (st.paused) {
      throw new FsPausedAbort(); // 暂停：逐文件边界优雅收尾
    }
    const m: FsRemoteMeta | undefined = remote.get(p);
    if (m === undefined) {
      continue;
    }
    const wasDeferred: boolean = st.deferred.indexOf(p) >= 0;
    const cur: FsIndexEntry | undefined = st.index.get(p);
    const dest: string = fsMirrorPath(ctx, p);
    if (cur !== undefined && cur.etag.length > 0 && cur.etag === m.etag && fsFileExists(dest)) {
      if (wasDeferred) {
        // 镜像已是目标版本 → 推迟失去意义，出队
        fsForgetDeferred(st, p);
        await st.save();
      }
      continue; // 本地 etag 命中且文件在 → 零字节跳过
    }
    if (m.size > FS_LARGE_BYTES && !wasDeferred) {
      // 首次见到的大文件：只入队（下轮置顶再下），避免单文件吃光轮预算
      st.deferred.push(p);
      await st.save();
      continue;
    }
    const extra: Record<string, string> = {};
    if (cur !== undefined && cur.etag.length > 0) {
      extra['If-None-Match'] = cur.etag;
    }
    // 冲突（同名不同 etag → 远端将覆盖本地旧版）：先把本地旧副本改名保留
    if (cur !== undefined && cur.etag.length > 0 && cur.etag !== m.etag) {
      fsRecordConflict(ctx, st, p);
    }
    rc.beginFile(); // 文件数预算在此生效；时间预算在每次等待/每页查
    st.progressScanned += 1; // 进度：实际开始处理（含 304/404 分支）
    const o: FsStreamOutcome =
      await fsStreamGetRetry(conn, `${base}/${hfEncPath(p, quote)}`, extra, dest, rc);
    if (o.code === 304) {
      // 未变更：按远端元数据记索引（镜像文件已在）
      st.index.set(p, new FsIndexEntry(m.size, m.etag, Date.now()));
      fsForgetDeferred(st, p);
      await st.save();
      n += 1;
      continue;
    }
    if (o.code === 404) {
      // 列表里有过、下载时 404 = 期间被软删（tombstone）：以控制器为准移除
      st.index.delete(p);
      fsUnlink(dest);
      fsForgetDeferred(st, p);
      await st.save();
      continue;
    }
    if (o.code !== 200) {
      fsUnlink(dest);
      // 409/410/412 等确定结论不重试 → 跳过该文件（下轮若远端仍列出
      // 会因索引缺失再下）；5xx/429/0 = 可重试 → 本轮中止（已同步的
      // 在索引里，下轮从断点续）
      if (o.code >= 400 && o.code < 500 && o.code !== 429 && o.code !== 408) {
        continue;
      }
      throw new FsError(o.code, `download HTTP ${o.code}`);
    }
    if (m.size > 0 && o.bytes !== m.size) {
      // 字节数与列表声明不符 = 截断/损坏 → 清残留，下轮重下
      fsUnlink(dest);
      continue;
    }
    st.index.set(p, new FsIndexEntry(o.bytes > 0 ? o.bytes : m.size, m.etag, Date.now()));
    fsForgetDeferred(st, p);
    st.progressBytes += o.bytes > 0 ? o.bytes : m.size; // 进度：随每文件 save 落盘
    await st.save();
    n += 1;
  }
  return n;
}

// 全量快照一轮：列表全集 → 索引对账（移除远端已无的）→ 下载缺失/过期。
// 返回本轮写入（含 304 记索引）的文件数；可重试错误抛 FsError。
export async function fsRunFullSnapshot(conn: AtConnection, name: string,
  st: FileSyncState, ctx: common.UIAbilityContext,
  rc: FsRoundCtx): Promise<number> {
  const remote: Map<string, FsRemoteMeta> = await fsFetchAll(conn, name, st, rc);
  // 范围（同步设置）：镜像权威集 = 范围内的远端文件；越界（include/exclude）
  // 与远端已无都按「不应在镜像里」做差集移除（插件的「关文件夹保留本地」
  // 差异见 fsPruneToScope 注释）
  const inScope: Map<string, FsRemoteMeta> = new Map();
  for (const p of remote.keys()) {
    const m: FsRemoteMeta | undefined = remote.get(p);
    if (m !== undefined && fsInScope(st, p)) {
      inScope.set(p, m);
    }
  }
  // 进度（scanning → syncing）：total = 范围内文件数；阶段末显式落一次
  // （后续逐文件计数器搭既有每文件 save 的便车，不额外写盘）
  st.progressTotal = inScope.size;
  st.progressPhase = 'syncing';
  await st.save();
  // 对账：索引里不在范围内全集的 → 移除索引 + 镜像文件
  // （tombstone 已被控制器从列表过滤，列表即全集，可安全做差集；
  // 先收集再删，避免迭代 Map 期间改动）
  const stale: string[] = [];
  for (const p of st.index.keys()) {
    if (!inScope.has(p)) {
      stale.push(p);
    }
  }
  for (const p of stale) {
    st.index.delete(p);
    if (fsRelSafe(p)) {
      fsUnlink(fsMirrorPath(ctx, p));
    }
    st.local.delete(p);
    fsForgetDeferred(st, p); // 远端已无/越界 → 出队（防残留无限堆积）
  }
  await st.save();
  return fsDownloadMissing(conn, name, st, ctx, inScope, rc);
}

// ---------- 增量 delta（files/changes） ----------

// epoch-min 探测游标：20 位纳秒时间戳全零 + 6 位 hex 全零（id 格式
// 20 位数字 + 6 位 hex），恒小于任何真实变更 id → 探测必然 410
// （日志为空同样 410），响应 latest = 最新存活游标。用于全量快照后
// 「接管头游标」，避免整日志回放；latest 之前的变更都已包含在刚完成的
// 快照里，latest 之后的由增量回放，两窗口不重叠不遗漏。
const FS_EPOCH_SINCE: string = 'v1:00000000000000000000000000';

// delta 的单个 put/restore 条目（files/ 前缀已剥离）
class FsChangeItem {
  rel: string;
  size: number;
  etag: string;

  constructor(rel: string, size: number, etag: string) {
    this.rel = rel;
    this.size = size;
    this.etag = etag;
  }
}

// changes 一页（控制器保证 items/deleted 恒为数组、不为 null；
// full = 本页条目数达到 limit，后面可能还有页）
class FsChangesPage {
  items: FsChangeItem[] = [];
  deleted: string[] = [];
  cursor: string = '';
  full: boolean = false;
}

// 探测结果。kind: ok = 200（带 page）；expired = 410（latest = 可续游标，
// 日志空 → 'v1:'）；invalid = 400（游标不可用）；fail = 其余（404/5xx/
// 429/传输），code = HTTP 状态（0 = 传输层）
class FsChangesProbe {
  kind: string = 'fail';
  page: FsChangesPage | null = null;
  latest: string = '';
  code: number = 0;
}

function fsParseChangesPage(text: string): FsChangesPage | null {
  let top: Record<string, Object> | null = null;
  try {
    top = objOf(JSON.parse(text));
  } catch (e) {
    return null;
  }
  if (top === null) {
    return null;
  }
  const page: FsChangesPage = new FsChangesPage();
  page.cursor = strOf(top, 'cursor', '');
  for (const it of arrOf(top, 'items')) {
    const o: Record<string, Object> | null = recOf(it);
    if (o === null) {
      continue;
    }
    const rawPath: string = strOf(o, 'path', '');
    const rel: string = rawPath.startsWith('files/') ? rawPath.slice(6) : rawPath;
    if (!fsRelSafe(rel)) {
      continue;
    }
    page.items.push(new FsChangeItem(rel, numOf(o, 'size', 0), strOf(o, 'etag', '')));
  }
  for (const p of strArrOf(top, 'deleted')) {
    const rel: string = p.startsWith('files/') ? p.slice(6) : p;
    if (fsRelSafe(rel)) {
      page.deleted.push(rel);
    }
  }
  page.full = page.items.length + page.deleted.length >= FS_PAGE_LIMIT;
  return page;
}

// 探测当前游标的一页变更。410/400 的响应体解析失败时 latest 保持 ''
// （调用方兜底 'v1:' = 整段存活日志，可再用的保守续点）。
async function fsProbeChanges(conn: AtConnection, name: string, since: string,
  rc: FsRoundCtx): Promise<FsChangesProbe> {
  const probe: FsChangesProbe = new FsChangesProbe();
  const q: string = `since=${quote(since, '')}&limit=${FS_PAGE_LIMIT}`;
  const r: DialResult = await fsCtlGetRetry(conn, `${fsCtlBase(name, 'files/changes')}?${q}`, rc);
  if (r.code === 200) {
    const page: FsChangesPage | null = fsParseChangesPage(r.text);
    if (page === null) {
      // 200 但体不可解析（异常服务端）→ 按传输级失败处理，下轮重试
      probe.kind = 'fail';
      probe.code = 0;
      return probe;
    }
    probe.kind = 'ok';
    probe.page = page;
    return probe;
  }
  if (r.code === 410) {
    probe.kind = 'expired';
    probe.code = 410;
    try {
      const o: Record<string, Object> | null = objOf(JSON.parse(r.text));
      if (o !== null) {
        probe.latest = strOf(o, 'latest', '');
      }
    } catch (e) {
      // 解析失败 → latest 保持 ''
    }
    return probe;
  }
  if (r.code === 400) {
    probe.kind = 'invalid';
    probe.code = 400;
    return probe;
  }
  probe.kind = 'fail';
  probe.code = r.code;
  return probe;
}

// 应用一页 delta。序：deleted 先、items 后 —— 同一路径可在同页双现
// （先删后建），后建者不可丢；反序（先建后删）会残留旧副本，由下一次
// 全量对账自愈（离线镜像可容忍的轻故障）。可重试错误抛 FsError，
// 游标由调用方在本函数正常返回后才推进（失败 → 下轮重放同一页，
// 重放幂等：etag 命中跳过 / 删除幂等）。
async function fsApplyChanges(conn: AtConnection, name: string, st: FileSyncState,
  ctx: common.UIAbilityContext, page: FsChangesPage,
  rc: FsRoundCtx): Promise<void> {
  // 进度：进入条目应用 = syncing（随页内每条目 save 落盘，不额外写）
  if (st.progressPhase === 'scanning') {
    st.progressPhase = 'syncing';
  }
  for (const p of page.deleted) {
    st.index.delete(p);
    st.local.delete(p);
    fsForgetDeferred(st, p); // 远端已删 → 出队
    fsUnlink(fsMirrorPath(ctx, p));
    st.progressScanned += 1; // 进度：删除条目也计入已处理
  }
  await st.save();
  const base: string = fsCtlBase(name, 'files');
  for (const it of page.items) {
    if (st.paused) {
      throw new FsPausedAbort(); // 暂停：逐条目边界优雅收尾
    }
    st.progressScanned += 1; // 进度：开始处理本条目（含命中跳过分支）
    const dest: string = fsMirrorPath(ctx, it.rel);
    const cur: FsIndexEntry | undefined = st.index.get(it.rel);
    const localMark: string | undefined = st.local.get(it.rel);
    const wasDeferred: boolean = st.deferred.indexOf(it.rel) >= 0;
    // 范围（同步设置）：越界条目不下载、不记索引（残留由开轮裁剪 / 全量对账清）
    if (!fsInScope(st, it.rel)) {
      continue;
    }
    // 自写条目：本端 PUT 成功标记与条目 etag 同、镜像文件在 → 条目就是
    // 自己刚写的，记索引即可，不下载
    if (localMark !== undefined && localMark === it.etag && fsFileExists(dest)) {
      st.index.set(it.rel, new FsIndexEntry(it.size, it.etag, Date.now()));
      st.clearLocalWrite(it.rel);
      fsForgetDeferred(st, it.rel);
      await st.save();
      continue;
    }
    if (cur !== undefined && cur.etag.length > 0 && cur.etag === it.etag && fsFileExists(dest)) {
      st.clearLocalWrite(it.rel);
      if (wasDeferred) {
        // 已是目标版本 → 出队（随页末 save 落盘；若本轮后续失败，残留
        // 出队项下轮 etag 命中会再次出队，自愈）
        fsForgetDeferred(st, it.rel);
      }
      continue; // 镜像已是目标版本
    }
    // 冲突（同名不同 etag → 远端将覆盖本地旧版）：先把本地旧副本改名保留
    if (cur !== undefined && cur.etag.length > 0 && cur.etag !== it.etag) {
      fsRecordConflict(ctx, st, it.rel);
    }
    if (it.size > FS_LARGE_BYTES && !wasDeferred) {
      // 首次见到的大文件：只入队（下轮置顶再下），避免单文件吃光轮预算
      st.deferred.push(it.rel);
      await st.save();
      continue;
    }
    const extra: Record<string, string> = {};
    if (cur !== undefined && cur.etag.length > 0) {
      extra['If-None-Match'] = cur.etag;
    }
    rc.beginFile();
    const o: FsStreamOutcome =
      await fsStreamGetRetry(conn, `${base}/${hfEncPath(it.rel, quote)}`, extra, dest, rc);
    if (o.code === 304) {
      st.index.set(it.rel, new FsIndexEntry(it.size, it.etag, Date.now()));
      st.clearLocalWrite(it.rel);
      fsForgetDeferred(st, it.rel);
      await st.save();
      continue;
    }
    if (o.code === 404) {
      // 变更里有、下载时 404 = 期间被软删 → 以控制器为准移除
      st.index.delete(it.rel);
      fsUnlink(dest);
      st.clearLocalWrite(it.rel);
      fsForgetDeferred(st, it.rel);
      await st.save();
      continue;
    }
    if (o.code !== 200) {
      // 409/410/412 = 确定结论，清残留跳过；5xx/429/0 = 可重试 → 整轮中止
      fsUnlink(dest);
      if (o.code >= 400 && o.code < 500 && o.code !== 429 && o.code !== 408) {
        continue;
      }
      throw new FsError(o.code, `download HTTP ${o.code}`);
    }
    if (it.size > 0 && o.bytes !== it.size) {
      // 截断/损坏 → 清残留；游标未过本页前下轮重放，过了则由索引
      // etag 不匹配驱动重下
      fsUnlink(dest);
      continue;
    }
    st.index.set(it.rel, new FsIndexEntry(o.bytes > 0 ? o.bytes : it.size, it.etag, Date.now()));
    st.clearLocalWrite(it.rel);
    fsForgetDeferred(st, it.rel);
    st.progressBytes += o.bytes > 0 ? o.bytes : it.size; // 进度：随每条目 save 落盘
    await st.save();
  }
}

// 全量快照后接管头游标。400/传输失败 → 抛 FsError（游标保持空，下轮
// 重新全量 + 再探测；全量幂等，代价仅是重复带宽）。
async function fsTakeHeadCursor(conn: AtConnection, name: string, st: FileSyncState,
  rc: FsRoundCtx): Promise<void> {
  const probe: FsChangesProbe = await fsProbeChanges(conn, name, FS_EPOCH_SINCE, rc);
  if (probe.kind === 'expired') {
    st.cursor = probe.latest.length > 0 ? probe.latest : 'v1:';
    await st.save();
    return;
  }
  if (probe.kind === 'ok' && probe.page !== null && probe.page.cursor.length > 0) {
    // 防御分支：epoch-min 恒小于 min id，理论不可达；真发生则以响应游标续
    st.cursor = probe.page.cursor;
    await st.save();
    return;
  }
  throw new FsError(probe.code, `head probe HTTP ${probe.code}`);
}

// 增量轮：从当前游标逐页探测 → 应用 → 推进游标（页内失败不推进）。
// 410 → 丢索引 + 全量快照 + 从 latest 续；400 → 丢索引 + 全量 + 重接
// 头游标；其余失败 → 轮失败（游标不动，下轮同页重放）。
async function fsRunDelta(conn: AtConnection, name: string, st: FileSyncState,
  ctx: common.UIAbilityContext, rc: FsRoundCtx): Promise<void> {
  for (;;) {
    if (st.paused) {
      throw new FsPausedAbort(); // 暂停：每页边界优雅收尾
    }
    rc.budgetAbort(); // 每页开始前查预算（变更长尾也收尾）
    const probe: FsChangesProbe = await fsProbeChanges(conn, name, st.cursor, rc);
    if (probe.kind === 'expired') {
      await st.resetIndex();
      await fsRunFullSnapshot(conn, name, st, ctx, rc);
      st.cursor = probe.latest.length > 0 ? probe.latest : 'v1:';
      await st.save();
      return;
    }
    if (probe.kind === 'invalid') {
      await st.resetIndex();
      await fsRunFullSnapshot(conn, name, st, ctx, rc);
      await fsTakeHeadCursor(conn, name, st, rc);
      return;
    }
    if (probe.kind !== 'ok' || probe.page === null) {
      throw new FsError(probe.code, `changes HTTP ${probe.code}`);
    }
    const page: FsChangesPage = probe.page;
    // 进度（delta）：total 按页累加，轮末 = 本轮变更总数（进度条 scanned/total）
    st.progressTotal += page.items.length + page.deleted.length;
    await fsApplyChanges(conn, name, st, ctx, page, rc);
    if (page.cursor.length > 0) {
      st.cursor = page.cursor;
    }
    await st.save();
    if (!page.full) {
      return; // 未满页 = 已到变更末尾
    }
  }
}

// ---------- 轮入口 ----------

// 一轮同步。无游标 → 全量快照 + 接头游标；有游标 → 增量 delta（410/400
// 内部降级全量）。返回 true = 本轮成功；false = 轮失败（失败数已累加，
// 调度器据此退避；游标/索引已尽量推进，下轮断点续）。
//
// 同步设置接线：
//  - 单写者 = gRoundInFlight（见其定义注释；st.syncing 是展示位，调度器
//    预置，不能当门）；
//  - 暂停（paused）：入口直接返回不扫描；轮内命中 → FsPausedAbort 优雅
//    收尾（与预算尽同口径：不计失败、不退避）；
//  - 进度：入口重置 scanning/scanned/total/bytes，快照列表末与成功/收尾
//    时落盘（逐文件计数器搭既有每文件 save 的便车，不额外写）；
//  - 结果：成功 ok / 预算尽·暂停 partial / FsError failed（lastError =
//    错误消息），均记 lastRunAt；
//  - 范围：开轮先裁剪越界条目（默认全量 = no-op）。
export async function fsRunRound(conn: AtConnection, name: string,
  st: FileSyncState, ctx: common.UIAbilityContext): Promise<boolean> {
  if (gRoundInFlight) {
    return true; // 已有轮在跑（调度链 / UI 触发），no-op
  }
  if (st.paused) {
    st.progressPhase = 'idle';
    await st.save();
    return true; // 暂停：直接返回，不扫描
  }
  gRoundInFlight = true;
  st.syncing = true;
  const rc: FsRoundCtx = new FsRoundCtx();
  try {
    await fsPruneToScope(ctx, st);
    st.progressPhase = 'scanning';
    st.progressScanned = 0;
    st.progressTotal = 0;
    st.progressBytes = 0;
    if (!st.hasCursor()) {
      await fsRunFullSnapshot(conn, name, st, ctx, rc);
      await fsTakeHeadCursor(conn, name, st, rc);
    } else {
      await fsRunDelta(conn, name, st, ctx, rc);
    }
    st.fails = 0;
    st.lastOkTs = Date.now();
    st.lastRunAt = Date.now();
    st.lastResult = 'ok';
    st.lastError = '';
    st.progressPhase = 'done';
    await st.save();
    return true;
  } catch (e) {
    if (e instanceof FsBudgetAbort) {
      // 预算收尾：本轮部分成果已按文件落盘；不计失败（不退避），
      // lastOkTs 不动（非完整成功）
      st.lastRunAt = Date.now();
      st.lastResult = 'partial';
      st.lastError = '';
      st.progressPhase = 'done';
      await st.save();
      return true;
    }
    if (e instanceof FsPausedAbort) {
      // 暂停收尾：与预算同口径（不计失败、不退避）；阶段回 idle
      st.lastRunAt = Date.now();
      st.lastResult = 'partial';
      st.lastError = '';
      st.progressPhase = 'idle';
      await st.save();
      return true;
    }
    if (e instanceof FsError) {
      st.fails = st.fails + 1;
      st.lastRunAt = Date.now();
      st.lastResult = 'failed';
      st.lastError = e.message;
      st.progressPhase = 'idle';
      await st.save();
      return false;
    }
    const orig: Error = e instanceof Error ? e : new Error(String(e));
    throw orig;
  } finally {
    st.syncing = false;
    gRoundInFlight = false;
  }
}

// ---------- 镜像根准备 ----------

// 开关打开时确保镜像根存在（关闭 = no-op，不为未开启的用户建目录）
export function fsPrepareMirror(ctx: common.UIAbilityContext, st: FileSyncState): void {
  if (!st.enabled) {
    return;
  }
  try {
    fsEnsureDir(fsMirrorRoot(ctx));
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'ensure mirror root fail: %{public}s', (e as Error).message);
  }
}
