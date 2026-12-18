/*
 * 聊天数据层 · 消息合并与页 payload（行为保持；
 * 无房间级缓存状态——LRU/二级缓存状态宿主留在 AtChat.ets）。
 *
 * 覆盖：
 * - I2/I5 合并：mergeForward（升序去重追加）/ mergeForwardLive（流式同 id 内容
 *   替换 + changed 标记）/ mergeBackward（头部旧页去重前插）
 * - 消息页 payload（msgPageKeyOf/PayloadOf/OfPayload，键 =
 *   msgs:{acct}:{roomId}:{锚}）
 * - 搜索首页 payload（searchPagePayloadOf/OfPayload/StaleOf）
 * - 上下文事件映射（mapContextEvent/contextArrOf）
 */
import { objOf, strOf, numOf, boolOf } from '../JsonUtil';
import { atcKey, atcGet } from '../cache/cacheStore';
import {
  RoomMessage,
  LiveMergeResult,
  RoomMessagesPage,
  SearchResultItem,
  SearchPage,
  emptyRoomMessage
} from './chatModels';

// I2 合并（升序口径）：prev 空取页；否则 event_id 去重追加（尾部新）
export function mergeForward(prev: RoomMessage[], page: RoomMessage[]): RoomMessage[] {
  if (prev.length === 0) {
    return page;
  }
  const known: Set<string> = new Set<string>();
  for (const m of prev) {
    known.add(m.eventId);
  }
  const fresh: RoomMessage[] = page.filter((m: RoomMessage): boolean => !known.has(m.eventId));
  if (fresh.length === 0) {
    return prev;
  }
  const out: RoomMessage[] = [];
  for (const m of prev) {
    out.push(m);
  }
  for (const m of fresh) {
    out.push(m);
  }
  return out;
}

// 流式合并（轮询路径）：在 mergeForward 之上，同 event_id 且内容字段变化 → 原地取权威页对象
//（流式 thinking 的 m.replace 累计、用户编辑、撤回/改类型；页 = 服务端真相）。
// 反应计数刻意不触发替换——他人反应经轮询改 msgKey 会引发整列重灌，保持「本地动作后刷新」口径。
// changed = 有同 id 内容替换发生（调用方据此决定是否 commit/落缓存）。
function contentDiffers(a: RoomMessage, b: RoomMessage): boolean {
  return a.body !== b.body || a.html !== b.html || a.msgtype !== b.msgtype
    || a.edited !== b.edited || a.redacted !== b.redacted
    || a.filename !== b.filename || a.url !== b.url
    || a.mimetype !== b.mimetype || a.size !== b.size;
}

export function mergeForwardLive(prev: RoomMessage[], page: RoomMessage[]): LiveMergeResult {
  if (prev.length === 0) {
    return { merged: page, changed: page.length > 0 };
  }
  const byId: Map<string, RoomMessage> = new Map<string, RoomMessage>();
  for (const m of page) {
    byId.set(m.eventId, m);
  }
  let changed: boolean = false;
  const out: RoomMessage[] = [];
  const keepIds: Set<string> = new Set<string>();
  for (const m of prev) {
    const p: RoomMessage | undefined = byId.get(m.eventId);
    if (p !== undefined) {
      keepIds.add(m.eventId);
      if (contentDiffers(m, p)) {
        out.push(p);
        changed = true;
      } else {
        out.push(m);
      }
    } else {
      out.push(m);
    }
  }
  for (const m of page) {
    if (!keepIds.has(m.eventId)) {
      out.push(m);
      changed = true;
    }
  }
  return { merged: out, changed: changed };
}

// I2 合并（头部旧）：去重前插
export function mergeBackward(older: RoomMessage[], prev: RoomMessage[]): RoomMessage[] {
  if (prev.length === 0) {
    return older;
  }
  const known: Set<string> = new Set<string>();
  for (const m of prev) {
    known.add(m.eventId);
  }
  const fresh: RoomMessage[] = older.filter((m: RoomMessage): boolean => !known.has(m.eventId));
  if (fresh.length === 0) {
    return prev;
  }
  const out: RoomMessage[] = [];
  for (const m of fresh) {
    out.push(m);
  }
  for (const m of prev) {
    out.push(m);
  }
  return out;
}

// ── 消息面 payload（统一二级缓存 services/cache/cacheStore）──────
// 键 = msgs:{acct}:{roomId}:{页锚}（锚 = 翻页 from；'' = 最新页 'latest'）。
// 只缓存成功页；瞬时失败回退同锚最近成功页 + stale 标记。

export function msgPageKeyOf(acct: string, roomId: string, from: string): string {
  return atcKey(['msgs', acct, roomId, from.length > 0 ? from : 'latest']);
}

export function msgPagePayloadOf(page: RoomMessagesPage): string {
  const rec: Record<string, Object> = {};
  rec['messages'] = page.messages;
  rec['end'] = page.end;
  rec['start'] = page.start;
  return JSON.stringify(rec);
}

export function msgPageOfPayload(data: string): RoomMessagesPage | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(data);
  } catch (e) {
    return null;
  }
  const rec = objOf(parsed);
  if (rec === null) {
    return null;
  }
  const rawMsgs: Object = rec['messages'];
  if (!Array.isArray(rawMsgs)) {
    return null;
  }
  const page: RoomMessagesPage = {
    messages: rawMsgs as RoomMessage[],
    end: strOf(rec, 'end', ''),
    start: strOf(rec, 'start', ''),
    error: ''
  };
  return page;
}

// ── 搜索首页 payload ─────────────────────────────────────────
// 键 = srch::mx::{acct}::{term}::{roomId}::{limit}（搜索依赖账号可见房间 →
// 账号定址，登出可清；acct 空不写）。只缓存成功；失败回退同键首页 + stale。

export function searchPagePayloadOf(page: SearchPage): string {
  const items: Object[] = [];
  for (const it of page.results) {
    const r: Record<string, Object> = {
      'roomId': it.roomId,
      'roomName': it.roomName,
      'eventId': it.eventId,
      'sender': it.sender,
      'body': it.body,
      'ts': it.ts
    };
    items.push(r);
  }
  const out: Record<string, Object> = {
    'ok': page.ok,
    'count': page.count,
    'nextBatch': page.nextBatch,
    'err': page.err,
    'results': items
  };
  return JSON.stringify(out);
}

export function searchPageOfPayload(data: string): SearchPage | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(data);
  } catch (e) {
    return null;
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  if (rec === null) {
    return null;
  }
  const raw: Object = rec['results'];
  if (!Array.isArray(raw)) {
    return null;
  }
  const page: SearchPage = {
    ok: boolOf(rec, 'ok', false),
    count: numOf(rec, 'count', 0),
    nextBatch: strOf(rec, 'nextBatch', ''),
    results: [],
    err: strOf(rec, 'err', '')
  };
  for (const item of raw as Object[]) {
    const it: Record<string, Object> | null = objOf(item);
    if (it === null) {
      continue;
    }
    page.results.push({
      roomId: strOf(it, 'roomId', ''),
      roomName: strOf(it, 'roomName', ''),
      eventId: strOf(it, 'eventId', ''),
      sender: strOf(it, 'sender', ''),
      body: strOf(it, 'body', ''),
      ts: numOf(it, 'ts', 0)
    });
  }
  return page;
}

// 取数失败回退：同键首页旧值 + stale=true（无旧值 → null）
export async function searchPageStaleOf(ckey: string): Promise<SearchPage | null> {
  const entry = await atcGet(ckey);
  if (entry === null) {
    return null;
  }
  const page: SearchPage | null = searchPageOfPayload(entry.data);
  if (page === null) {
    return null;
  }
  page.stale = true;
  return page;
}

// ── 上下文事件映射（Matrix /context 响应 → RoomMessage）────────────────────

export function mapContextEvent(e: Record<string, Object>): RoomMessage | null {
  if (strOf(e, 'type', '') !== 'm.room.message') {
    return null;
  }
  const content: Record<string, Object> | null = objOf(e['content']);
  if (content === null) {
    return null;
  }
  const m: RoomMessage = emptyRoomMessage();
  m.eventId = strOf(e, 'event_id', '');
  m.sender = strOf(e, 'sender', '');
  m.ts = numOf(e, 'origin_server_ts', 0);
  m.body = strOf(content, 'body', '');
  m.msgtype = strOf(content, 'msgtype', 'm.text');
  m.url = strOf(content, 'url', '');
  m.filename = strOf(content, 'filename', '');
  return m;
}

export function contextArrOf(raw: Object): RoomMessage[] {
  const out: RoomMessage[] = [];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const e: Record<string, Object> = item as Record<string, Object>;
      const m: RoomMessage | null = mapContextEvent(e);
      if (m !== null) {
        out.push(m);
      }
    }
  }
  return out;
}
