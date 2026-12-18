/*
 * 聊天数据层 —— 房间消息面（barrel + 状态宿主 + 请求编排；全部经插件代理
 * /agentteams-proxy，契约逐条对齐 Web 前端 api.ts / roomHistory.ts /
 * WorkbenchPage 的聊天处理段）。
 *
 * 拆分：纯逻辑迁 services/chat/*，本文件保留
 *   - 状态宿主：房间级 LRU 缓存（20 房）+ RoomHistory 窗口状态机（游标 /
 *     预取单槽 / 在飞闸 / 空页走查）+ 消息页二级缓存编排
 *   - 网络编排：取页（网络/本地双通道）/ 发送 / 房间操作 / 搜索 / 上下文 /
 *     Worker 循环 / 二进制通道
 * 域划分：
 *   - chat/chatModels      共享模型 + 构造器
 *   - chat/chatText        纯文本函数（提及 / 工具 / thinking / 审批 / 文件名 /
 *                          文件出口 / 产物验收文案 / SSE 帧）
 *   - chat/chatMerge       消息合并（升序 / 流式 / 头部）+ 页 payload（msg /
 *                          search）+ 上下文映射
 *   - chat/chatParse       chunk 解析（编辑 / 回复 / 反应聚合）+ 房间 state
 *                          字段读取
 *   - chat/chatSendContent 发送内容构建（文本 / 编辑 / 反应 / 文件）
 *
 * 消费方 import 路径零改动：import { ... } from '.../services/AtChat'。
 * 组件层（ChatRoomPane）持有消息数组（乐观回显 / 编辑 / 撤回不经过本层），
 * 每次窗口变更后显式调用 setCachedMessages 落盘 —— 模块不复制消息对象。
 */

import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import {
  doAtRequest, doAtRequestBinary, doAtUpload, okOf, jsonOf, AtRequestError
} from './ConnectionService';
import { AtConnection } from './ConnectionStore';
import { objOf, strOf, numOf, boolOf, strArrOf } from './JsonUtil';
import { kvGet, kvSet, messagesUpsert, messagesLoad, MessageCacheRow } from './db/AtCacheStore';
import { atcKey, atcGet, atcSet, atcIsFresh, atcCountHit } from './cache/cacheStore';
import { PickedFile } from './AttachmentPicker';
import { atlsRequest } from './local/AtLocalCore';
import { storageAcctOf } from './AccountScope';
import { FileRef } from './FileRefs';
import {
  RoomMessage, RoomMessagesPage, SearchPage, SearchResultItem, EventContextPage,
  MarkReadResult, SendMention, MemberMessage, LoopMode, WorkerLoopStatus
} from './chat/chatModels';
import { txnId } from './chat/chatText';
import { parseChunk, stateFieldOf, stateStrOf, stateNumOf } from './chat/chatParse';
import {
  msgPageKeyOf, msgPagePayloadOf, msgPageOfPayload,
  searchPagePayloadOf, searchPageOfPayload, searchPageStaleOf,
  mapContextEvent, contextArrOf
} from './chat/chatMerge';
import {
  buildSendContent, buildEditContent, buildReactionContent, buildFileContent
} from './chat/chatSendContent';

// ==================== 再导出（消费方 import 路径零改动；API 面与旧版逐符号一致） ====================

export {
  RoomMessage,
  emptyRoomMessage,
  roomReplyOf,
  RoomMessagesPage,
  SearchResultItem,
  EventContextPage,
  MarkReadResult,
  SendMention,
  LiveMergeResult,
  ApprovalCmds,
  FileTarget,
  MemberMessage
} from './chat/chatModels';

export {
  txnId,
  senderShortName,
  renderMentionsAsLinks,
  mentionShortNames,
  isToolMessage,
  toolNameOf,
  isThinkingMessage,
  thinkingBodyOf,
  parseApprovalCmds,
  truncateFilename,
  resolveFileTarget,
  mentionsOf,
  deliverableName,
  deliverableAcceptLine,
  deliverableReviseLine,
  sseFrameToMessage
} from './chat/chatText';

export { mergeForward, mergeForwardLive, mergeBackward } from './chat/chatMerge';

interface OpenDmResult {
  ok: boolean;
  target: string;
  roomId: string;
  created: boolean;
}

interface WalkResult {
  page: RoomMessagesPage;
  older: RoomMessage[];
}

// ==================== 房间级 LRU 缓存（状态宿主） ====================

// 房间级 LRU 缓存（cap 20，读命中 / 写均移尾，逐出最久未用）
class CachedWindow {
  messages: RoomMessage[] = [];
  end: string = '';
}

const CACHE_CAP: number = 20;
const cacheOrder: string[] = [];
const cacheMap: Map<string, CachedWindow> = new Map<string, CachedWindow>();

// 账号切换/登出：清空按 roomId 键的内存消息窗口（无账号维度，必须整体清，
// 否则同房 id 在不同账号间会复用上一账号的消息）。
export function resetChatCaches(): void {
  cacheMap.clear();
  cacheOrder.splice(0, cacheOrder.length);
}

export function getCachedMessages(roomId: string): CachedWindow | null {
  const hit: CachedWindow | undefined = cacheMap.get(roomId);
  if (hit === undefined) {
    return null;
  }
  const i: number = cacheOrder.indexOf(roomId);
  if (i >= 0) {
    cacheOrder.splice(i, 1);
  }
  cacheOrder.push(roomId);
  return hit;
}

export function setCachedMessages(roomId: string, end: string, fullList: RoomMessage[]): void {
  const i: number = cacheOrder.indexOf(roomId);
  if (i >= 0) {
    cacheOrder.splice(i, 1);
  }
  const w: CachedWindow = new CachedWindow();
  w.messages = fullList;
  w.end = end;
  cacheMap.set(roomId, w);
  cacheOrder.push(roomId);
  while (cacheOrder.length > CACHE_CAP) {
    const old: string | undefined = cacheOrder.shift();
    if (old !== undefined) {
      cacheMap.delete(old);
    }
  }
}

// ==================== 请求可靠性（M2r：超时护栏 + 退避重试原语） ====================

// 消息/上下文页请求的客户端超时（传输层另有自己的 connect/read 超时，本护栏是
// 应用侧兜底：代理挂死 / 半开连接下 doAtRequest 迟迟不返回时，首载/翻历史不被卡死）
export const MSG_FETCH_TIMEOUT_MS: number = 15000;
// 瞬时失败（超时 / 网络抖动 / 5xx）后自动重试一次的退避
export const RETRY_BACKOFF_MS: number = 1000;

// Promise 超时护栏：task 先完成则原样透传（含 reject），否则 ms 后以超时错误拒绝；
// 任一结果落地即清定时器（不泄漏 timer）
export function withTimeout<T>(task: Promise<T>, ms: number): Promise<T> {
  return new Promise<T>((resolve, reject): void => {
    const timer: number = setTimeout((): void => {
      reject(new Error(`request timeout after ${ms}ms`));
    }, ms);
    task.then((value: T): void => {
      clearTimeout(timer);
      resolve(value);
    }, (reason: Error): void => {
      clearTimeout(timer);
      reject(reason);
    });
  });
}

// 退避等待（自动重试一次的 ~1s 间隔）
export function sleepMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => {
      resolve();
    }, ms);
  });
}

// ==================== 历史窗口状态机（roomHistory.ts 原语移植，I1–I6） ====================

type PageFetcher = (roomId: string, limit: number, from: string) => Promise<RoomMessagesPage>;

export const PAGE_SIZE: number = 50;
// I4 空页走查上限（防服务端分页异常时无尽空转）
const WALK_CAP: number = 8;

class PrefetchSlot {
  room: string = '';
  end: string = '';
  promise: Promise<RoomMessagesPage> | null = null;
}

export class RoomHistory {
  private room: string = '';
  // I1：窗口游标（只随 loadOlder 沿更早方向推进，或首窗重建）
  private end: string = '';
  // I5：loadOlder 在飞闸
  private inflight: boolean = false;
  // I3：预取单槽
  private pf: PrefetchSlot | null = null;
  private fetchPage: PageFetcher;

  constructor(fetchPage: PageFetcher) {
    this.fetchPage = fetchPage;
  }

  // 当前窗口游标（I1）
  get cursor(): string {
    return this.end;
  }

  get busy(): boolean {
    return this.inflight;
  }

  setBusy(v: boolean): void {
    this.inflight = v;
  }

  // I1 判定：切房（room 不同）或当前窗为空 = 首窗。
  // curCount 必须是调用瞬间的已加载条数（不能是 set 之后的新值）。
  isFresh(roomId: string, curCount: number): boolean {
    return this.room !== roomId || curCount === 0;
  }

  // I1 首窗游标：缓存 end ?? 本页 end（缓存更深则保缓存，防浅页回退）；
  // 非首窗 = 既有游标（缓存被逐出也不回退）
  windowEnd(roomId: string, curCount: number, cachedEnd: string, pageEnd: string): string {
    if (this.isFresh(roomId, curCount)) {
      return cachedEnd.length > 0 ? cachedEnd : pageEnd;
    }
    return this.end.length > 0 ? this.end : pageEnd;
  }

  // 窗口游标落账（I1）
  commit(roomId: string, end: string): void {
    this.room = roomId;
    this.end = end;
  }

  // 账号切换：清掉游标/在飞闸/预取槽（旧账号的 "end" 游标不属于新账号）
  reset(): void {
    this.room = '';
    this.end = '';
    this.inflight = false;
    this.pf = null;
  }

  // I3 单槽预取（(房间, 游标) 双键控）；失败静默，真加载时 consumeOrFetch 直拉兜底
  prefetch(roomId: string, cursor: string): void {
    if (roomId.length === 0 || cursor.length === 0) {
      return;
    }
    const cur: PrefetchSlot | null = this.pf;
    if (cur !== null && cur.room === roomId && cur.end === cursor) {
      return;
    }
    const promise: Promise<RoomMessagesPage> = this.fetchPage(roomId, PAGE_SIZE, cursor);
    const slot: PrefetchSlot = new PrefetchSlot();
    slot.room = roomId;
    slot.end = cursor;
    slot.promise = promise;
    this.pf = slot;
    promise.catch((e: Error): void => {
      if (this.pf !== null && this.pf.promise === promise) {
        this.pf = null;
      }
    });
  }

  // I3 消费：同房同游标在飞 → 零网络取回；预取已失败 → 直拉兜底；槽不符 → 作废直拉
  private async consumeOrFetch(roomId: string, cursor: string): Promise<RoomMessagesPage> {
    const pf: PrefetchSlot | null = this.pf;
    if (pf !== null && pf.room === roomId && pf.end === cursor) {
      this.pf = null;
      if (pf.promise !== null) {
        try {
          return await pf.promise;
        } catch (e) {
          // 预取失败不拖累真实加载
        }
      }
    } else if (pf !== null) {
      this.pf = null;
    }
    return this.fetchPage(roomId, PAGE_SIZE, cursor);
  }

  // I4 空页走查：去重后零新增 → 立即续拉下一页（≤ WALK_CAP；游标不前进即停）
  async walkFrom(roomId: string, knownIds: Set<string>): Promise<WalkResult> {
    let page: RoomMessagesPage = await this.consumeOrFetch(roomId, this.end);
    let older: RoomMessage[] = page.messages.filter((m: RoomMessage): boolean => !knownIds.has(m.eventId));
    let walkedEnd: string = '';
    let walk: number = 0;
    while (older.length === 0 && page.end.length > 0 && page.end !== walkedEnd && walk < WALK_CAP) {
      walkedEnd = page.end;
      walk += 1;
      const next: Promise<RoomMessagesPage> = this.fetchPage(roomId, PAGE_SIZE, page.end);
      page = await next;
      older = page.messages.filter((m: RoomMessage): boolean => !knownIds.has(m.eventId));
    }
    const result: WalkResult = { page: page, older: older };
    return result;
  }
}

// ==================== 取页与解析 ====================

// 非 2xx JSON 错误体 → detail 文本（本地代理 {"detail":...} / Matrix {"errcode","error"}），
// 无可用键返回空串（调用方按状态码呈现）
function msgErrDetailOf(resp: http.HttpResponse): string {
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    return '';
  }
  let rec: Record<string, Object> | null = null;
  try {
    rec = objOf(JSON.parse(result) as Object);
  } catch (e) {
    return '';
  }
  if (rec === null) {
    return '';
  }
  const detail: string = strOf(rec, 'detail', '');
  if (detail.length > 0) {
    return `: ${detail}`;
  }
  const error: string = strOf(rec, 'error', '');
  if (error.length > 0) {
    return `: ${error}`;
  }
  const errcode: string = strOf(rec, 'errcode', '');
  if (errcode.length > 0) {
    return `: ${errcode}`;
  }
  return '';
}

// ── 消息面：统一二级缓存（services/cache/cacheStore）─────────────
// 键 = msgs:{acct}:{roomId}:{页锚}（锚 = 翻页 from；'' = 最新页 'latest'）。
// 只缓存成功页；TTL 30s 内同锚重入 = 零网络；
// 瞬时失败（超时 / 5xx / 网络抖动）回退同锚最近成功页 + stale 标记；
// 404（not_found）/ 401/403（auth）= 致命，保留原错误卡不回退。
// RDB upsert / msg_end 锚只在实际网络成功时执行（缓存命中不重复落库）。
const MSG_PAGE_TTL_MS: number = 30000;

/** 取数失败收口：非致命且有旧值 → 旧值 + stale=true；否则原错误页。 */
async function msgFailPageOf(ckey: string, code: string, detail: string): Promise<RoomMessagesPage> {
  const page: RoomMessagesPage = { messages: [], end: '', start: '', error: '' };
  const fatal: boolean = code === 'not_found' || code === 'auth';
  if (!fatal) {
    const entry = await atcGet(ckey);
    if (entry !== null) {
      const cached = msgPageOfPayload(entry.data);
      if (cached !== null) {
        cached.stale = true; // 失败回退旧值（失败本身绝不入缓存）
        return cached;
      }
    }
  }
  page.error = code === 'not_found' ? 'not_found' : detail;
  return page;
}

export async function fetchRoomMessages(conn: AtConnection, roomId: string,
  limit: number = PAGE_SIZE, from: string = '', acct: string = ''): Promise<RoomMessagesPage> {
  const page: RoomMessagesPage = { messages: [], end: '', start: '', error: '' };
  const ckey: string = msgPageKeyOf(acct, roomId, from);
  // ① 新鲜缓存命中 → 零网络（同房间 / 同锚 TTL 内重入）
  const freshEntry = await atcGet(ckey);
  if (freshEntry !== null && atcIsFresh(Date.now(), freshEntry.meta.ts, MSG_PAGE_TTL_MS)) {
    const cached = msgPageOfPayload(freshEntry.data);
    if (cached !== null) {
      cached.stale = false;
      atcCountHit();
      return cached;
    }
  }
  let path: string = `/matrix/rooms/${encodeURIComponent(roomId)}/messages?dir=b&limit=${limit}`;
  if (from.length > 0) {
    path = `${path}&from=${encodeURIComponent(from)}`;
  }
  let data: Record<string, Object>;
  try {
    // 客户端超时护栏（M2r）：代理挂死 / 半开连接下不无限等——超时错误走下方 catch
    // 归一成 page.error（首载/翻历史上层按瞬时失败自动重试一次）
    const resp: http.HttpResponse =
      await withTimeout(doAtRequest(path, http.RequestMethod.GET, null, conn), MSG_FETCH_TIMEOUT_MS);
    // 非 2xx 在传输层同样正常返回（不抛异常）：JSON 错误体（本地代理 {"detail"} /
    // Matrix {"errcode","error"}）若当成功解析会得「空页零错误」——首载静默空、
    // 房间页整页空白且无错误卡。404 归 not_found 分档（房间缺失卡），
    // 401/403 归 auth（致命），其余瞬时失败 → 同锚旧页 stale 回退
    if (!okOf(resp)) {
      const code: string = resp.responseCode === 404 ? 'not_found'
        : (resp.responseCode === 401 || resp.responseCode === 403) ? 'auth' : 'net';
      const detail: string = code === 'net' || code === 'auth'
        ? `HTTP ${resp.responseCode}${msgErrDetailOf(resp)}` : '';
      return await msgFailPageOf(ckey, code, detail);
    }
    data = jsonOf(resp);
  } catch (e) {
    const err = e as Error;
    if (err instanceof AtRequestError && err.message === 'HTTP 404') {
      return await msgFailPageOf(ckey, 'not_found', '');
    }
    const code: string = err instanceof AtRequestError
      && (err.message === 'HTTP 401' || err.message === 'HTTP 403') ? 'auth' : 'net';
    return await msgFailPageOf(ckey, code, err.message);
  }
  const raw: Object = data['chunk'];
  const chunk: Object[] = Array.isArray(raw) ? raw as Object[] : [];
  page.end = strOf(data, 'end', '');
  page.start = strOf(data, 'start', '');
  page.messages = parseChunk(chunk);
  // 落库（双通道 upsert②）：整页事件 → messages 表（event_id 主键幂等；m.replace/m.reaction
  // 等全量进 raw——本地读走 parseChunk 复现同款聚合）；页尾 token 锚 = 本地优先翻页的命中依据
  if (acct.length > 0 && chunk.length > 0) {
    const rows: MessageCacheRow[] = [];
    for (const item of chunk) {
      const e: Record<string, Object> | null = objOf(item);
      if (e === null) {
        continue;
      }
      const eid: string = strOf(e, 'event_id', '');
      if (eid.length === 0) {
        continue;
      }
      const content: Record<string, Object> | null = objOf(e['content']);
      const etype: string = strOf(e, 'type', 'message');
      rows.push({
        eventId: eid,
        sender: strOf(e, 'sender', ''),
        ts: numOf(e, 'origin_server_ts', 0),
        body: content !== null ? strOf(content, 'body', '') : '',
        kind: etype === 'm.room.message' ? 'message' : etype,
        raw: JSON.stringify(e)
      });
    }
    if (rows.length > 0) {
      void messagesUpsert(acct, roomId, rows);
      let oldestTs: number = 0;
      for (const r of rows) {
        if (oldestTs === 0 || r.ts < oldestTs) {
          oldestTs = r.ts;
        }
      }
      if (page.end.length > 0 && oldestTs > 0) {
        void kvSet(`msg_end:${acct}:${roomId}:${oldestTs}`, page.end);
      }
    }
  }
  // ② 成功 → 写统一二级缓存（只缓存成功；acct 空 = 归属不明，不写——防登出清不掉）
  if (acct.length > 0) {
    void atcSet(ckey, msgPagePayloadOf(page),
      { ttlMs: MSG_PAGE_TTL_MS, acct: acct, cls: 'msg', list: 'messages', newestFirst: true });
  }
  return page;
}

// 本地优先读（冷启动首窗 / 翻历史）：messages 表最新一页（beforeTs=0）或 ts<beforeTs 降序——
// raw 反序列化后走 parseChunk（与网络页渲染同构，含编辑/回复/表情聚合）。
// end 语义：beforeTs>0 时查 msg_end 锚（本批最旧 ts）——本地页恰好对齐某次已拉取的服务端
// 页边界才命中；查不到或 beforeTs==0 → end=''（调用方必须按 miss 回落网络，不得当作历史尽头）
export async function fetchRoomMessagesLocal(acct: string, roomId: string,
  limit: number, beforeTs: number): Promise<RoomMessagesPage> {
  const page: RoomMessagesPage = { messages: [], end: '', start: '', error: '' };
  if (acct.length === 0 || roomId.length === 0 || limit <= 0) {
    return page;
  }
  let raws: MessageCacheRow[] = [];
  try {
    raws = await messagesLoad(acct, roomId, beforeTs, limit);
  } catch (e) {
    return page; // DB 未就绪 / 查询失败 = miss（调用方回落网络）
  }
  if (raws.length === 0) {
    return page; // 无本地数据 = miss
  }
  const chunk: Object[] = [];
  for (const r of raws) {
    try {
      chunk.push(JSON.parse(r.raw) as Object);
    } catch (e) {
      // 畸形 raw 跳过（不毁整页）
    }
  }
  if (chunk.length === 0) {
    return page;
  }
  page.messages = parseChunk(chunk);
  if (beforeTs > 0) {
    let oldestTs: number = 0;
    for (const r of raws) {
      if (oldestTs === 0 || r.ts < oldestTs) {
        oldestTs = r.ts;
      }
    }
    if (oldestTs > 0) {
      try {
        page.end = await kvGet(`msg_end:${acct}:${roomId}:${oldestTs}`);
      } catch (e) {
        page.end = '';
      }
    }
  }
  return page;
}

// 成员详情：某成员在房间内的最近消息（与 Web 插件 member/messages 端点同源）
export async function fetchMemberMessages(conn: AtConnection, roomId: string,
  sender: string, limit: number = 5): Promise<MemberMessage[]> {
  const out: MemberMessage[] = [];
  const path: string = `/matrix/member/messages?roomId=${encodeURIComponent(roomId)}` +
    `&sender=${encodeURIComponent(sender)}&limit=${limit}`;
  const data: Record<string, Object> =
    jsonOf(await doAtRequest(path, http.RequestMethod.GET, null, conn));
  const raw: Object = data['messages'];
  if (!Array.isArray(raw)) {
    return out;
  }
  for (const o of raw as Object[]) {
    const m: Record<string, Object> | null = objOf(o);
    if (m === null) {
      continue;
    }
    const mm: MemberMessage = { eventId: '', sender: '', body: '', ts: 0 };
    mm.eventId = strOf(m, 'event_id', '');
    mm.sender = strOf(m, 'sender', '');
    mm.body = strOf(m, 'body', '');
    mm.ts = numOf(m, 'origin_server_ts', 0);
    out.push(mm);
  }
  return out;
}

// ==================== 发送 / 编辑 / 撤回 ====================

export async function sendRoomMessage(conn: AtConnection, roomId: string, body: string,
  replyTo: RoomMessage | null, mentions: SendMention[],
  fileRefs: FileRef[] = [], threadRoot: string = ''): Promise<string> {
  const txn: string = txnId('wb');
  const content: Record<string, Object> = buildSendContent(body, replyTo, mentions, fileRefs, threadRoot);
  const data = jsonOf(await doAtRequest(
    `/matrix/rooms/${encodeURIComponent(roomId)}/send/m.room.message/${txn}`,
    http.RequestMethod.PUT, JSON.stringify(content), conn));
  return strOf(data, 'event_id', '');
}

// 编辑 = m.replace（原事件保留，聚合显示编辑后内容 + 编辑标记）
export async function sendRoomMessageEdit(conn: AtConnection, roomId: string,
  originalEventId: string, body: string): Promise<void> {
  const txn: string = txnId('wb-edit');
  const content: Record<string, Object> = buildEditContent(originalEventId, body);
  await doAtRequest(
    `/matrix/rooms/${encodeURIComponent(roomId)}/send/m.room.message/${txn}`,
    http.RequestMethod.PUT, JSON.stringify(content), conn);
}

export async function redactRoomMessage(conn: AtConnection, roomId: string,
  eventId: string, reason: string = ''): Promise<void> {
  const payload: Record<string, Object> = { 'reason': reason };
  await doAtRequest(`/matrix/rooms/${encodeURIComponent(roomId)}/send/${encodeURIComponent(eventId)}`,
    http.RequestMethod.DELETE, JSON.stringify(payload), conn);
}

export async function sendReaction(conn: AtConnection, roomId: string,
  eventId: string, emoji: string): Promise<string> {
  const txn: string = txnId('wb-r');
  const content: Record<string, Object> = buildReactionContent(eventId, emoji);
  const data = jsonOf(await doAtRequest(
    `/matrix/rooms/${encodeURIComponent(roomId)}/send/m.reaction/${txn}`,
    http.RequestMethod.PUT, JSON.stringify(content), conn));
  return strOf(data, 'event_id', '');
}

// 文件 / 图片消息（上传后发 m.file / m.image）
export async function sendRoomFile(conn: AtConnection, roomId: string, mxcUri: string,
  filename: string, msgtype: string, mimetype: string = '', size: number = 0): Promise<void> {
  const txn: string = txnId('wb');
  const content: Record<string, Object> = buildFileContent(mxcUri, filename, msgtype, mimetype, size);
  await doAtRequest(
    `/matrix/rooms/${encodeURIComponent(roomId)}/send/m.room.message/${txn}`,
    http.RequestMethod.PUT, JSON.stringify(content), conn);
}

// ==================== 房间操作 ====================

export async function leaveRoom(conn: AtConnection, roomId: string): Promise<void> {
  await doAtRequest(`/matrix/rooms/${encodeURIComponent(roomId)}/leave`,
    http.RequestMethod.POST, '{}', conn);
}

export async function forgetRoom(conn: AtConnection, roomId: string): Promise<void> {
  await doAtRequest(`/matrix/rooms/${encodeURIComponent(roomId)}/forget`,
    http.RequestMethod.POST, null, conn);
}

export async function acceptInvite(conn: AtConnection, roomId: string): Promise<void> {
  await doAtRequest(`/matrix/rooms/${encodeURIComponent(roomId)}/join`,
    http.RequestMethod.POST, '{}', conn);
}

export async function rejectInvite(conn: AtConnection, roomId: string): Promise<void> {
  await doAtRequest(`/matrix/rooms/${encodeURIComponent(roomId)}/leave`,
    http.RequestMethod.POST, '{}', conn);
}

export async function renameRoom(conn: AtConnection, roomId: string, name: string): Promise<void> {
  const payload: Record<string, Object> = { 'name': name };
  await doAtRequest(`/matrix/rooms/${encodeURIComponent(roomId)}/state/m.room.name/`,
    http.RequestMethod.PUT, JSON.stringify(payload), conn);
}

// 房间权限诊断（改名 403 根因展示；与 Web fetchRoomPowerInfo 同语义）。
// Controller/Manager 创建的房间 m.room.power_levels 状态内容为 null
//（权限表落库异常）→ 按默认严格表执行（m.room.name 需 50）→ 普通成员恒 403。
export class RoomPowerInfo {
  // null = 权限表内容缺失（平台侧已知问题）
  content: Record<string, Object> | null = null;
  myLevel: number = 0;
  nameRequired: number = 50;
  canRename: boolean = false;
}

export async function fetchRoomPowerInfo(conn: AtConnection, roomId: string,
  userId: string): Promise<RoomPowerInfo> {
  const path: string = `/matrix/rooms/${encodeURIComponent(roomId)}/state/m.room.power_levels`;
  const raw: Record<string, Object> =
    jsonOf(await doAtRequest(path, http.RequestMethod.GET, null, conn));
  const out: RoomPowerInfo = new RoomPowerInfo();
  const c: Record<string, Object> | null = objOf(raw['content']);
  if (c === null) {
    return out;
  }
  const users: Record<string, Object> | null = objOf(c['users']);
  const events: Record<string, Object> | null = objOf(c['events']);
  out.content = c;
  out.myLevel = users !== null
    ? numOf(users, userId, numOf(c, 'users_default', 0))
    : numOf(c, 'users_default', 0);
  out.nameRequired = events !== null
    ? numOf(events, 'm.room.name', numOf(c, 'events_default', 0))
    : numOf(c, 'events_default', 0);
  out.canRename = out.myLevel >= out.nameRequired;
  return out;
}

// 真实成员列表（GET /rooms/{id}/joined_members）：详情页成员面板/房头成员数的正源。
// AtLive 缓存的 members 只有全量 /teams/sync 才填充（冷启动 rooms 表兜底为空表），
// 本函数让详情页不依赖 sync 也能给出成员行；返回值与 TeamRoom.members 同形
// （mxid → {display_name, avatar_url}），可直接回填页面与 AtLive patch。
export async function fetchRoomMembers(conn: AtConnection, roomId: string): Promise<Record<string, Object>> {
  const path: string = `/matrix/rooms/${encodeURIComponent(roomId)}/joined_members`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    // 非 2xx（403 无权限 / 404 房间不在）：带服务端 detail 抛出，页面给分类提示 + 重试，
    // 不把权限失败静默成「无成员」
    let detail: string = '';
    try {
      detail = strOf(jsonOf(resp), 'detail', '');
    } catch (e) {
      detail = '';
    }
    throw new AtRequestError(detail.length > 0 ? detail : `HTTP ${resp.responseCode}`);
  }
  const raw: Record<string, Object> = jsonOf(resp);
  const out: Record<string, Object> = {};
  const joined: Record<string, Object> | null = objOf(raw['joined']);
  if (joined !== null) {
    for (const mxid of Object.keys(joined)) {
      const prof: Record<string, Object> | null = objOf(joined[mxid]);
      const m: Record<string, Object> = {
        'display_name': prof !== null ? strOf(prof, 'display_name', '') : '',
        'avatar_url': prof !== null ? strOf(prof, 'avatar_url', '') : ''
      };
      out[mxid] = m;
    }
  }
  return out;
}

// ==================== 房间详情（插件 RoomInfoDrawer 数据源） ====================

// 房间详情成员（Element 同款角色映射）：power level >= 100 → owner，
// >= 50 → moderator，其余 member。
export class RoomInfoMember {
  userId: string = '';
  displayName: string = '';
  avatarUrl: string = '';
  powerLevel: number = 0;
  role: string = 'member';
}

// 房间详情：7 个房间 state 事件（name/topic/canonical_alias/create/
// join_rules/encryption/power_levels）+ joined_members 的聚合结果。
// 插件原实现为服务端聚合端点（/rooms/{id}/info）；Harmony 独立模式无后端
// 聚合端点（AtLocalDispatch 直拨 Matrix CS API）→ 客户端侧同法聚合。
// 字段读取优先 content 包装（Matrix CS API 标准形态），缺失回退顶层
// （兼容插件 mock 断言的扁平形态）。
export class RoomInfo {
  roomId: string = '';
  name: string = '';
  topic: string = '';
  canonicalAlias: string = '';
  creator: string = '';
  joinRule: string = 'public';
  encrypted: boolean = false;
  memberCount: number = 0;
  members: RoomInfoMember[] = [];
}

// 读单个房间 state 事件：404 = 无该事件（返回 null，best-effort）；
// 其余非 2xx 带服务端 detail 抛 AtRequestError（401 token 失效同样上抛）。
async function roomStateEvent(conn: AtConnection, roomId: string,
  eventType: string): Promise<Record<string, Object> | null> {
  const path: string = `/matrix/rooms/${encodeURIComponent(roomId)}/state/${eventType}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (resp.responseCode === 404) {
    return null;
  }
  if (!okOf(resp)) {
    let detail: string = '';
    try {
      detail = strOf(jsonOf(resp), 'detail', '');
    } catch (e) {
      detail = '';
    }
    throw new AtRequestError(detail.length > 0 ? detail : `HTTP ${resp.responseCode}`);
  }
  return jsonOf(resp);
}

export async function fetchRoomInfo(conn: AtConnection, roomId: string): Promise<RoomInfo> {
  const nameEv: Record<string, Object> | null = await roomStateEvent(conn, roomId, 'm.room.name');
  const topicEv: Record<string, Object> | null = await roomStateEvent(conn, roomId, 'm.room.topic');
  const aliasEv: Record<string, Object> | null = await roomStateEvent(conn, roomId, 'm.room.canonical_alias');
  const createEv: Record<string, Object> | null = await roomStateEvent(conn, roomId, 'm.room.create');
  const joinEv: Record<string, Object> | null = await roomStateEvent(conn, roomId, 'm.room.join_rules');
  const encryptionEv: Record<string, Object> | null = await roomStateEvent(conn, roomId, 'm.room.encryption');
  const powerEv: Record<string, Object> | null = await roomStateEvent(conn, roomId, 'm.room.power_levels');

  // 权限表：content 为 null（平台房间 null 权限表）或缺失 → 全员默认 0
  let users: Record<string, Object> = {};
  let usersDefault: number = 0;
  if (powerEv !== null) {
    const usersRaw: Object | undefined = stateFieldOf(powerEv, 'users');
    if (usersRaw !== undefined) {
      const usersObj: Record<string, Object> | null = objOf(usersRaw);
      if (usersObj !== null) {
        users = usersObj;
      }
    }
    usersDefault = stateNumOf(powerEv, 'users_default', 0);
  }

  const joined: Record<string, Object> = await fetchRoomMembers(conn, roomId);
  const members: RoomInfoMember[] = [];
  for (const mxid of Object.keys(joined)) {
    const prof: Record<string, Object> | null = objOf(joined[mxid]);
    const level: number = numOf(users, mxid, usersDefault);
    const m: RoomInfoMember = new RoomInfoMember();
    m.userId = mxid;
    m.displayName = prof !== null ? strOf(prof, 'display_name', '') : '';
    m.avatarUrl = prof !== null ? strOf(prof, 'avatar_url', '') : '';
    m.powerLevel = level;
    m.role = level >= 100 ? 'owner' : (level >= 50 ? 'moderator' : 'member');
    members.push(m);
  }
  // 与插件同序：power level 降序、名字升序、mxid 升序（owner 在前）
  members.sort((a: RoomInfoMember, b: RoomInfoMember): number => {
    if (a.powerLevel !== b.powerLevel) {
      return b.powerLevel - a.powerLevel;
    }
    if (a.displayName !== b.displayName) {
      return a.displayName < b.displayName ? -1 : 1;
    }
    return a.userId < b.userId ? -1 : (a.userId > b.userId ? 1 : 0);
  });

  const out: RoomInfo = new RoomInfo();
  out.roomId = roomId;
  out.name = nameEv !== null ? stateStrOf(nameEv, 'name') : '';
  out.topic = topicEv !== null ? stateStrOf(topicEv, 'topic') : '';
  out.canonicalAlias = aliasEv !== null ? stateStrOf(aliasEv, 'alias') : '';
  out.creator = createEv !== null ? stateStrOf(createEv, 'creator') : '';
  const joinRule: string = joinEv !== null ? stateStrOf(joinEv, 'join_rule') : '';
  out.joinRule = joinRule.length > 0 ? joinRule : 'public';
  // m.room.encryption 事件存在且 content 非 null 才是加密（content=null = 关闭加密事件）
  out.encrypted = encryptionEv !== null && objOf(encryptionEv['content']) !== null;
  out.memberCount = members.length;
  out.members = members;
  return out;
}

export async function openDm(conn: AtConnection, user: string): Promise<OpenDmResult> {
  const payload: Record<string, Object> = { 'user': user };
  const data = jsonOf(await doAtRequest('/dm', http.RequestMethod.POST, JSON.stringify(payload), conn));
  const r: OpenDmResult = {
    ok: boolOf(data, 'ok', true),
    target: strOf(data, 'target', ''),
    roomId: strOf(data, 'room_id', ''),
    created: boolOf(data, 'created', false)
  };
  return r;
}

export async function markRoomRead(conn: AtConnection, roomId: string,
  eventId: string = ''): Promise<MarkReadResult | null> {
  try {
    const payload: Record<string, Object> = {
      'room_id': roomId,
      'event_id': eventId
    };
    const data = jsonOf(await doAtRequest('/matrix/mark-read', http.RequestMethod.POST,
      JSON.stringify(payload), conn));
    const r: MarkReadResult = {
      ok: boolOf(data, 'ok', false),
      marked: numOf(data, 'marked', 0),
      skipped: numOf(data, 'skipped', 0),
      errors: strArrOf(data, 'errors')
    };
    return r;
  } catch (e) {
    return null; // 已读标记 best-effort
  }
}

export async function markAllRoomsRead(conn: AtConnection, roomIds: string[]): Promise<MarkReadResult | null> {
  try {
    const payload: Record<string, Object> = { 'room_ids': roomIds };
    const data = jsonOf(await doAtRequest('/matrix/mark-read', http.RequestMethod.POST,
      JSON.stringify(payload), conn));
    const r: MarkReadResult = {
      ok: boolOf(data, 'ok', false),
      marked: numOf(data, 'marked', 0),
      skipped: numOf(data, 'skipped', 0),
      errors: strArrOf(data, 'errors')
    };
    return r;
  } catch (e) {
    return null;
  }
}

export async function setRoomMuted(conn: AtConnection, roomId: string, userId: string,
  muted: boolean): Promise<void> {
  const payload: Record<string, Object> = {
    'room_id': roomId,
    'muted': muted
  };
  await doAtRequest(`/matrix/user/${encodeURIComponent(userId)}/account_data/m.muted_room`,
    http.RequestMethod.PUT, JSON.stringify(payload), conn);
}

// ==================== 搜索 / 上下文 ====================

// Matrix 搜索首页统一缓存（60s；仅首页 nextBatch=='' 入缓存，
// 翻页照旧走网）。键 = srch::mx::{acct}::{term}::{roomId}::{limit}（搜索结果
// 依赖账号可见房间 → 账号定址，登出可清；acct 空不写）。结果 order_by=recent
// 最新在前 → list 留头。只缓存成功；401/403（auth）= 致命不回退；其余失败
// 回退同键首页 + stale=true（stale 绝不回写缓存）。
const SEARCH_TTL_MS: number = 60000;

export async function searchMessages(conn: AtConnection, term: string, roomId: string = '',
  nextBatch: string = '', limit: number = 15): Promise<SearchPage> {
  // ① 首页新鲜缓存命中 → 零网络（同 term/room/limit；nextBatch 保留可续翻）
  const acct: string = storageAcctOf(conn);
  const ckey: string = (nextBatch.length === 0 && acct.length > 0)
    ? atcKey(['srch', 'mx', acct, term.trim(), roomId, String(limit)]) : '';
  if (ckey.length > 0) {
    const entry = await atcGet(ckey);
    if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, SEARCH_TTL_MS)) {
      const page: SearchPage | null = searchPageOfPayload(entry.data);
      if (page !== null) {
        page.stale = false;
        atcCountHit();
        return page;
      }
    }
  }
  const payload: Record<string, Object> = { 'term': term.trim() };
  if (roomId.length > 0) {
    payload['roomId'] = roomId;
  }
  if (nextBatch.length > 0) {
    payload['nextBatch'] = nextBatch;
  }
  if (limit > 0) {
    payload['limit'] = limit;
  }
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest('/matrix/search', http.RequestMethod.POST, JSON.stringify(payload), conn);
  } catch (e) {
    if (ckey.length > 0) {
      const stale: SearchPage | null = await searchPageStaleOf(ckey);
      if (stale !== null) {
        return stale;
      }
    }
    throw e instanceof Error ? e : new Error(String(e));
  }
  const data = jsonOf(resp);
  const out: SearchPage = {
    ok: boolOf(data, 'ok', false),
    count: numOf(data, 'count', 0),
    nextBatch: strOf(data, 'next_batch', ''),
    results: [],
    err: strOf(data, 'detail', '')
  };
  const raw: Object = data['results'];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const it: Record<string, Object> | null = objOf(item);
      if (it === null) {
        continue;
      }
      const r: SearchResultItem = {
        roomId: strOf(it, 'room_id', ''),
        roomName: strOf(it, 'room_name', ''),
        eventId: strOf(it, 'event_id', ''),
        sender: strOf(it, 'sender', ''),
        body: strOf(it, 'body', ''),
        ts: numOf(it, 'origin_server_ts', 0)
      };
      out.results.push(r);
    }
  }
  if (!out.ok) {
    if (resp.responseCode === 401 || resp.responseCode === 403) {
      return out; // auth = 致命，不回退（保留原 err 展示）
    }
    if (ckey.length > 0) {
      const stale: SearchPage | null = await searchPageStaleOf(ckey);
      if (stale !== null) {
        return stale;
      }
    }
    return out;
  }
  if (ckey.length > 0) {
    void atcSet(ckey, searchPagePayloadOf(out), {
      ttlMs: SEARCH_TTL_MS, acct: acct, cls: 'search', list: 'results', newestFirst: true
    });
  }
  return out;
}

export async function fetchEventContext(conn: AtConnection, roomId: string,
  eventId: string, limit: number = 5): Promise<EventContextPage> {
  const out: EventContextPage = { eventsBefore: [], event: null, eventsAfter: [] };
  // 客户端超时护栏（M2r）：逐命中取上下文的 N+1 点不允许单发挂死整条预览链
  const data = jsonOf(await withTimeout(doAtRequest(
    `/matrix/rooms/${encodeURIComponent(roomId)}/context/${encodeURIComponent(eventId)}?limit=${limit}`,
    http.RequestMethod.GET, null, conn), MSG_FETCH_TIMEOUT_MS));
  out.eventsBefore = contextArrOf(data['events_before']);
  const center: Record<string, Object> | null = objOf(data['event']);
  if (center !== null) {
    out.event = mapContextEvent(center);
  }
  out.eventsAfter = contextArrOf(data['events_after']);
  return out;
}

// ==================== Worker 循环状态（controller 平面） ====================

export async function fetchWorkerLoopStatus(conn: AtConnection, workerName: string,
  sessionId: string): Promise<WorkerLoopStatus | null> {
  try {
    const data = jsonOf(await doAtRequest(
      `/controller/api/v1/workers/${encodeURIComponent(workerName)}/loops/status?session_id=${encodeURIComponent(sessionId)}`,
      http.RequestMethod.GET, null, conn));
    const modeRaw: Record<string, Object> | null = objOf(data['mode']);
    let mode: LoopMode | null = null;
    if (modeRaw !== null) {
      const lm: LoopMode = {
        id: strOf(modeRaw, 'id', ''),
        name: strOf(modeRaw, 'name', ''),
        slashCommand: strOf(modeRaw, 'slash_command', ''),
        description: strOf(modeRaw, 'description', ''),
        source: strOf(modeRaw, 'source', '')
      };
      mode = lm;
    }
    const s: WorkerLoopStatus = {
      state: strOf(data, 'state', 'idle'),
      mode: mode
    };
    return s;
  } catch (e) {
    return null; // 非 2xx / 网络错 = 无状态（隐藏 chip）
  }
}

// ==================== 二进制通道（atls 传输层按标志取字节） ====================

// 外部 http(s) 直链下载（无鉴权头；3xx 跟跳 ≤20 与主拨号路径同一 atls 栈）
async function httpArrayBuffer(url: string, timeoutMs: number): Promise<Uint8Array> {
  const emptyHeaders: Record<string, string> = {};
  const resp = await atlsRequest({
    url: url,
    method: 'GET',
    headers: emptyHeaders,
    connectMs: 10000,
    readMs: timeoutMs,
    cancelId: -1
  });
  if (resp.status < 200 || resp.status >= 300) {
    throw new AtRequestError(`HTTP ${resp.status}`);
  }
  if (resp.body === null) {
    return new Uint8Array(0);
  }
  return new Uint8Array(resp.body);
}

// 鉴权二进制下载（媒体代抓 / 产物下载）——本地分发器 binary GET
// （/media/proxy、/media/{server}/{id}、controller artifact 路径按插件路由直拨）
export async function fetchBinary(conn: AtConnection, path: string): Promise<Uint8Array> {
  const resp: http.HttpResponse = await doAtRequestBinary(path, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const raw: Object = resp.result;
  if (typeof raw !== 'object' || raw === null) {
    return new Uint8Array(0);
  }
  return new Uint8Array(raw as ArrayBuffer);
}

// 直连 http(s) 下载（无鉴权头；外部直链兜底）
export async function fetchDirectUrl(url: string, timeoutMs: number = 60000): Promise<Uint8Array> {
  return httpArrayBuffer(url, timeoutMs);
}

// 媒体上传（multipart/form-data；分发器拼装 part 并直拨 Matrix /media/upload）
export async function uploadMedia(conn: AtConnection,
  file: PickedFile): Promise<string> {
  const stat: fs.Stat = fs.statSync(file.path);
  const f: fs.File = fs.openSync(file.path, fs.OpenMode.READ_ONLY);
  let fileBytes: Uint8Array = new Uint8Array(0);
  try {
    const buf: ArrayBuffer = new ArrayBuffer(stat.size);
    const read: number = fs.readSync(f.fd, buf);
    fileBytes = new Uint8Array(buf, 0, read);
  } finally {
    fs.closeSync(f);
  }
  const mime: string = file.mime.length > 0 ? file.mime : 'application/octet-stream';
  const resp: http.HttpResponse =
    await doAtUpload('/matrix/upload', {}, file.name, fileBytes, mime, conn);
  let data: Record<string, Object> = {};
  try {
    data = jsonOf(resp);
  } catch (e) {
    // 非 JSON 错误体 → 落到下面的 detail 缺失分支
  }
  const uri: string = strOf(data, 'content_uri', '');
  if (!okOf(resp) || uri.length === 0) {
    const detail: string = strOf(data, 'detail', '');
    throw new AtRequestError(detail.length > 0 ? detail : `HTTP ${resp.responseCode}`);
  }
  return uri;
}
