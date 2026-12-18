/*
 * atcache_v2.db（加密库）五表 CRUD facade —— 数据持久化读写入口
 *
 * 契约：按本文件签名调用，arity 固定 —— kv / rooms / messages /
 * wf_projects / wf_events 读写 + 修剪 + 清除 + 统计。
 *
 * 降级语义：AtDb.dbStore() 为 null（开库失败）→ 全部函数静默 no-op
 * （至多一条 hilog.debug）；写失败 hilog.error 后吞掉（fire-and-forget
 * 不阻塞 UI）。
 *
 * 容量策略：messages 每房保留最近 2000 条、wf_events 每项目
 * 1000 条；修剪 5s 节流 —— sync 风暴下每帧 upsert 都触发修剪查询，
 * 5s 内只做写入、跳过修剪。
 *
 * 运行时纪律（HarmonyOS 已知限制）：INTEGER 列一律 getLong、TEXT 列一律 getString
 * （类型不匹配即读出错误）；ResultSet 必 close（防 WAL 膨胀）；
 * RdbStore 单例永不 close（复用）；querySql 仅接受 SELECT（PRAGMA 报
 * 14800019，库大小改走文件 stat）。
 */

import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { dbStore } from './AtDb';
import { recOf, strOf } from '../JsonUtil';
import { atcGet } from '../cache/cacheStore';
import { projectKeyOf, ownerTeamIdOf } from '../workflow/wfKeys';
import { errMsg } from '../ErrorText';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atCache';

const MSG_KEEP_PER_ROOM: number = 2000;
const WFEV_KEEP_PER_PROJECT: number = 1000;
const TRIM_THROTTLE_MS: number = 5000;
// 盘上库文件名（真机实测：rdb 目录 = StoreConfig.name 同名无后缀文件 + -wal/-shm/-dwr）。
// 统计 stat 目标；旧明文库 atcache* 已在 AtDb.dbInit 删除。
const DB_FILE_NAME: string = 'atcache_v2';

// 修剪节流表（key → 上次修剪时间戳）
const msgTrimAt: Map<string, number> = new Map();
const wfevTrimAt: Map<string, number> = new Map();

// ==================== 模型（契约原样，按字段消费） ====================

export interface RoomCacheRow {
  roomId: string;
  name: string;
  memberCount: number;
  lastBody: string;
  lastSender: string;
  lastTs: number;
  unread: number;
  isInvite: number;
  muted: number;
}

export interface MessageCacheRow {
  eventId: string;
  sender: string;
  ts: number;
  body: string;
  kind: string;
  raw: string;
}

export interface WfEventCacheRow {
  eventId: string;
  ts: number;
  cursor: string;
  raw: string;
}

export interface StorageStats {
  dbBytes: number;
  roomCount: number;
  messageCount: number;
  wfProjectCount: number;
  wfEventCount: number;
  mediaBytes: number;
  mediaFileCount: number;
}

// ==================== 内部工具 ====================

function nowMs(): number {
  return Date.now();
}

// 降级态：store 未就绪 → 静默 no-op（至多一条 debug）
function active(fn: string): relationalStore.RdbStore | null {
  const store: relationalStore.RdbStore | null = dbStore();
  if (store === null) {
    hilog.debug(LOG_DOMAIN, LOG_TAG, 'db not ready, no-op: %{public}s', fn);
  }
  return store;
}

// 单文件 size（不存在/读失败 → 0，不抛）
async function statFileBytes(path: string): Promise<number> {
  try {
    const st = await fileIo.stat(path);
    return st.size;
  } catch (e) {
    return 0;
  }
}

// 库占用 = 库文件 size + WAL 文件 size（WAL 内未 checkpoint 的数据尚未进主文件）。
// querySql 仅接受 SELECT（PRAGMA 报 14800019，HarmonyOS 已知限制）→ 走文件 stat；
// 路径公式（d.ts StoreConfig 无 customDir 情形）= databaseDir + "/rdb/" + 文件名，
// stat 失败回落 databaseDir 根目录，再失败 → 0。
async function dbBytesOf(ctx: common.Context): Promise<number> {
  const candidates: string[] = [
    `${ctx.databaseDir}/rdb/${DB_FILE_NAME}`,
    `${ctx.databaseDir}/${DB_FILE_NAME}`
  ];
  for (const p of candidates) {
    const main: number = await statFileBytes(p);
    if (main > 0) {
      return main + await statFileBytes(p + '-wal');
    }
  }
  return 0;
}

// 单表行数（account 维度；表名为本文件内部常量，非外部输入）
async function countWhere(store: relationalStore.RdbStore, table: string, acct: string): Promise<number> {
  const rs: relationalStore.ResultSet =
    await store.querySql('SELECT COUNT(*) FROM ' + table + ' WHERE account = ?', [acct]);
  let n: number = 0;
  if (rs.goToNextRow()) {
    n = rs.getLong(0);
  }
  rs.close();
  return n;
}

// ==================== kv（key 为完整键含账号后缀；不存在返回 ''） ====================

export async function kvSet(key: string, value: string): Promise<void> {
  const store: relationalStore.RdbStore | null = active('kvSet');
  if (store === null) {
    return;
  }
  try {
    const bucket: relationalStore.ValuesBucket = {
      'key': key,
      'value': value,
      'updated_at': nowMs()
    };
    const p: Promise<number> = store.insert('kv', bucket, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
    await p;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'kvSet FAIL key=%{public}s: %{public}s', key, errMsg(e as Error));
  }
}

export async function kvGet(key: string): Promise<string> {
  // 统一缓存：atc 形键（段间 '::'）= 统一缓存定址 → 透明委托 atcGet，
  // 返回载荷串（CRD 快照等既有页面读调用点免改；其余 kv 键均单冒号形，无碰撞）
  if (key.indexOf('::') >= 0) {
    const entry = await atcGet(key);
    return entry !== null ? entry.data : '';
  }
  const store: relationalStore.RdbStore | null = active('kvGet');
  if (store === null) {
    return '';
  }
  try {
    const rs: relationalStore.ResultSet = await store.querySql('SELECT value FROM kv WHERE key = ?', [key]);
    let out: string = '';
    if (rs.goToNextRow()) {
      out = rs.getString(0);
    }
    rs.close();
    return out;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'kvGet FAIL key=%{public}s: %{public}s', key, errMsg(e as Error));
    return '';
  }
}

export async function kvDelete(key: string): Promise<void> {
  const store: relationalStore.RdbStore | null = active('kvDelete');
  if (store === null) {
    return;
  }
  try {
    await store.executeSql('DELETE FROM kv WHERE key = ?', [key]);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'kvDelete FAIL key=%{public}s: %{public}s', key, errMsg(e as Error));
  }
}

// ==================== rooms（acct = 登录账号 mxid，显式传参） ====================

export async function roomsUpsertMany(acct: string, rows: RoomCacheRow[]): Promise<void> {
  const store: relationalStore.RdbStore | null = active('roomsUpsertMany');
  if (store === null || rows.length === 0) {
    return;
  }
  try {
    const ts: number = nowMs();
    const buckets: relationalStore.ValuesBucket[] = [];
    for (const r of rows) {
      const b: relationalStore.ValuesBucket = {
        'account': acct,
        'room_id': r.roomId,
        'name': r.name,
        'member_count': r.memberCount,
        'last_msg_body': r.lastBody,
        'last_msg_sender': r.lastSender,
        'last_msg_ts': r.lastTs,
        'unread': r.unread,
        'is_invite': r.isInvite,
        'muted': r.muted,
        'updated_at': ts
      };
      buckets.push(b);
    }
    await store.batchInsertWithConflictResolution('rooms', buckets,
      relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'roomsUpsertMany FAIL n=%{public}d: %{public}s',
      rows.length, errMsg(e as Error));
  }
}

export async function roomsDelete(acct: string, roomIds: string[]): Promise<void> {
  const store: relationalStore.RdbStore | null = active('roomsDelete');
  if (store === null || roomIds.length === 0) {
    return;
  }
  try {
    const pred: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates('rooms').equalTo('account', acct).in('room_id', roomIds);
    await store.delete(pred);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'roomsDelete FAIL n=%{public}d: %{public}s',
      roomIds.length, errMsg(e as Error));
  }
}

// ORDER BY last_msg_ts DESC（契约里的 lastTs 列，DDL 列名 last_msg_ts）
export async function roomsLoad(acct: string): Promise<RoomCacheRow[]> {
  const store: relationalStore.RdbStore | null = active('roomsLoad');
  if (store === null) {
    return [];
  }
  try {
    const pred: relationalStore.RdbPredicates =
      new relationalStore.RdbPredicates('rooms').equalTo('account', acct).orderByDesc('last_msg_ts');
    const rs: relationalStore.ResultSet = await store.query(pred, [
      'room_id', 'name', 'member_count', 'last_msg_body', 'last_msg_sender',
      'last_msg_ts', 'unread', 'is_invite', 'muted'
    ]);
    const out: RoomCacheRow[] = [];
    while (rs.goToNextRow()) {
      out.push({
        roomId: rs.getString(0),
        name: rs.getString(1),
        memberCount: rs.getLong(2),
        lastBody: rs.getString(3),
        lastSender: rs.getString(4),
        lastTs: rs.getLong(5),
        unread: rs.getLong(6),
        isInvite: rs.getLong(7),
        muted: rs.getLong(8)
      });
    }
    rs.close();
    return out;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'roomsLoad FAIL: %{public}s', errMsg(e as Error));
    return [];
  }
}

// 删 messages + rooms 预览三字段清零（行保留；微信「清除聊天记录」同语义，未读不动）
export async function roomClearMessages(acct: string, roomId: string): Promise<void> {
  const store: relationalStore.RdbStore | null = active('roomClearMessages');
  if (store === null) {
    return;
  }
  try {
    await store.executeSql('DELETE FROM messages WHERE account = ? AND room_id = ?', [acct, roomId]);
    await store.executeSql(
      "UPDATE rooms SET last_msg_body = '', last_msg_sender = '', last_msg_ts = 0 WHERE account = ? AND room_id = ?",
      [acct, roomId]);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'roomClearMessages FAIL room=%{public}s: %{public}s',
      roomId, errMsg(e as Error));
  }
}

// ==================== messages ====================

export async function messagesUpsert(acct: string, roomId: string, rows: MessageCacheRow[]): Promise<void> {
  const store: relationalStore.RdbStore | null = active('messagesUpsert');
  if (store === null || rows.length === 0) {
    return;
  }
  try {
    const buckets: relationalStore.ValuesBucket[] = [];
    for (const m of rows) {
      const b: relationalStore.ValuesBucket = {
        'account': acct,
        'event_id': m.eventId,
        'room_id': roomId,
        'sender': m.sender,
        'ts': m.ts,
        'body': m.body,
        'kind': m.kind,
        'raw': m.raw
      };
      buckets.push(b);
    }
    await store.batchInsertWithConflictResolution('messages', buckets,
      relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
    // 每房修剪 2000（5s 节流：sync 风暴下只写不剪，窗口外补剪）
    const last: number | undefined = msgTrimAt.get(roomId);
    const now: number = nowMs();
    if (last === undefined || now - last >= TRIM_THROTTLE_MS) {
      msgTrimAt.set(roomId, now);
      await store.executeSql(
        'DELETE FROM messages WHERE account = ? AND room_id = ? AND event_id NOT IN ' +
        '(SELECT event_id FROM messages WHERE account = ? AND room_id = ? ORDER BY ts DESC LIMIT ' +
        MSG_KEEP_PER_ROOM + ')',
        [acct, roomId, acct, roomId]);
    }
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'messagesUpsert FAIL room=%{public}s n=%{public}d: %{public}s',
      roomId, rows.length, errMsg(e as Error));
  }
}

// PK 点查（原消息/跳转定位本地优先预检）：event_id 为全局 UUID，
// WHERE (account, event_id) 命中 PK，1 次索引查询毫秒级；false = 未落本地缓存
//（或库未就绪降级态）→ 调用方回落网络路径
export async function messageExists(acct: string, roomId: string, eventId: string): Promise<boolean> {
  const store: relationalStore.RdbStore | null = active('messageExists');
  if (store === null || acct.length === 0 || eventId.length === 0) {
    return false;
  }
  try {
    const rs: relationalStore.ResultSet =
      await store.querySql(
        'SELECT 1 FROM messages WHERE account = ? AND event_id = ?', [acct, eventId]);
    let found: boolean = false;
    if (rs.goToNextRow()) {
      found = true;
    }
    rs.close();
    return found;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'messageExists FAIL room=%{public}s: %{public}s',
      roomId, errMsg(e as Error));
    return false;
  }
}

// beforeTs > 0 → 仅取 ts < beforeTs（向上翻页）；0 = 取最新段
export async function messagesLoad(acct: string, roomId: string, beforeTs: number, limit: number): Promise<MessageCacheRow[]> {
  const store: relationalStore.RdbStore | null = active('messagesLoad');
  if (store === null) {
    return [];
  }
  try {
    let sql: string =
      'SELECT event_id, sender, ts, body, kind, raw FROM messages WHERE account = ? AND room_id = ?';
    const args: relationalStore.ValueType[] = [acct, roomId];
    if (beforeTs > 0) {
      sql += ' AND ts < ?';
      args.push(beforeTs);
    }
    sql += ' ORDER BY ts DESC LIMIT ?';
    args.push(limit);
    const rs: relationalStore.ResultSet = await store.querySql(sql, args);
    const out: MessageCacheRow[] = [];
    while (rs.goToNextRow()) {
      out.push({
        eventId: rs.getString(0),
        sender: rs.getString(1),
        ts: rs.getLong(2),
        body: rs.getString(3),
        kind: rs.getString(4),
        raw: rs.getString(5)
      });
    }
    rs.close();
    return out;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'messagesLoad FAIL room=%{public}s: %{public}s',
      roomId, errMsg(e as Error));
    return [];
  }
}

// ==================== 工作流（projects upsert-only + events 游标分页） ====================

export async function wfProjectsUpsert(acct: string, projects: Record<string, Object>[]): Promise<void> {
  const store: relationalStore.RdbStore | null = active('wfProjectsUpsert');
  if (store === null) {
    return;
  }
  try {
    if (projects.length === 0) {
      // 多加少删：空批（拉取异常/空响应/畸形）只跳过、不清全表 —— 防部分拉取或异常空
      // 响应误清空本账号项目缓存；UI 权威是网络活列表，DB 仅冷启动首帧缓存
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'wfProjectsUpsert: 空批，跳过（不清空）');
      return;
    }
    const ts: number = nowMs();
    const buckets: relationalStore.ValuesBucket[] = [];
    for (const p of projects) {
      // 缓存键 / 列值统一 project_uid || project_id
      const pid: string = projectKeyOf(p);
      if (pid.length === 0) {
        continue;
      }
      const b: relationalStore.ValuesBucket = {
        'account': acct,
        'project_id': pid,
        'name': strOf(p, 'name', ''),
        'team_id': ownerTeamIdOf(p),
        'status': strOf(p, 'status', ''),
        'snapshot': JSON.stringify(p),
        'updated_at': ts
      };
      buckets.push(b);
    }
    if (buckets.length === 0) {
      // 全批无有效 project_id（畸形数据）：不写也不删，避免误清
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'wfProjectsUpsert: 批内无有效 project_id，跳过');
      return;
    }
    // 多加少删：纯 upsert，不做「NOT IN 本批」孤儿删除 —— 服务端已删的项目可能残留
    // 离线缓存（UI 活列表权威），换取部分拉取时的零误删
    await store.batchInsertWithConflictResolution('wf_projects', buckets,
      relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'wfProjectsUpsert FAIL n=%{public}d: %{public}s',
      projects.length, errMsg(e as Error));
  }
}

export async function wfProjectsLoad(acct: string): Promise<Record<string, Object>[]> {
  const store: relationalStore.RdbStore | null = active('wfProjectsLoad');
  if (store === null) {
    return [];
  }
  try {
    const rs: relationalStore.ResultSet =
      await store.querySql('SELECT snapshot FROM wf_projects WHERE account = ? ORDER BY updated_at DESC', [acct]);
    const out: Record<string, Object>[] = [];
    while (rs.goToNextRow()) {
      const raw: string = rs.getString(0);
      if (raw.length === 0) {
        continue;
      }
      const rec: Record<string, Object> | null = recOf(JSON.parse(raw));
      if (rec !== null) {
        out.push(rec);
      }
    }
    rs.close();
    return out;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'wfProjectsLoad FAIL: %{public}s', errMsg(e as Error));
    return [];
  }
}

export async function wfEventsUpsert(acct: string, projectId: string, events: WfEventCacheRow[]): Promise<void> {
  const store: relationalStore.RdbStore | null = active('wfEventsUpsert');
  if (store === null || events.length === 0) {
    return;
  }
  try {
    const buckets: relationalStore.ValuesBucket[] = [];
    for (const ev of events) {
      const b: relationalStore.ValuesBucket = {
        'account': acct,
        'project_id': projectId,
        'event_id': ev.eventId,
        'ts': ev.ts,
        'cursor': ev.cursor,
        'raw': ev.raw
      };
      buckets.push(b);
    }
    await store.batchInsertWithConflictResolution('wf_events', buckets,
      relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
    // 每项目修剪 1000（5s 节流，同 messages 模式）
    const last: number | undefined = wfevTrimAt.get(projectId);
    const now: number = nowMs();
    if (last === undefined || now - last >= TRIM_THROTTLE_MS) {
      wfevTrimAt.set(projectId, now);
      await store.executeSql(
        'DELETE FROM wf_events WHERE account = ? AND project_id = ? AND event_id NOT IN ' +
        '(SELECT event_id FROM wf_events WHERE account = ? AND project_id = ? ORDER BY ts DESC LIMIT ' +
        WFEV_KEEP_PER_PROJECT + ')',
        [acct, projectId, acct, projectId]);
    }
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'wfEventsUpsert FAIL project=%{public}s n=%{public}d: %{public}s',
      projectId, events.length, errMsg(e as Error));
  }
}

export async function wfEventsLoad(acct: string, projectId: string, limit: number): Promise<WfEventCacheRow[]> {
  const store: relationalStore.RdbStore | null = active('wfEventsLoad');
  if (store === null) {
    return [];
  }
  try {
    const rs: relationalStore.ResultSet =
      await store.querySql(
        'SELECT event_id, ts, cursor, raw FROM wf_events WHERE account = ? AND project_id = ? ' +
        'ORDER BY ts ASC LIMIT ?',
        [acct, projectId, limit]);
    const out: WfEventCacheRow[] = [];
    while (rs.goToNextRow()) {
      out.push({
        eventId: rs.getString(0),
        ts: rs.getLong(1),
        cursor: rs.getString(2),
        raw: rs.getString(3)
      });
    }
    rs.close();
    return out;
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'wfEventsLoad FAIL project=%{public}s: %{public}s',
      projectId, errMsg(e as Error));
    return [];
  }
}

// ==================== 清除（全部按当前账号） ====================

export async function wfClearAll(acct: string): Promise<void> {
  const store: relationalStore.RdbStore | null = active('wfClearAll');
  if (store === null) {
    return;
  }
  try {
    await store.executeSql('DELETE FROM wf_projects WHERE account = ?', [acct]);
    await store.executeSql('DELETE FROM wf_events WHERE account = ?', [acct]);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'wfClearAll FAIL: %{public}s', errMsg(e as Error));
  }
}

// 五表按存储作用域（acct = serverKey:mxid，= storageAcctOf(conn)）清空。kv 键形态：
//   - 原样嵌 scope：teams_sync:{scope} / wb:{page}:{scope} / inbox:{scope} / pending 等
//   - 经 atcKey / fsKey 归一（段内 ':' → '_'）：atc:...::{scopeNorm}::... / filesync_state:{norm}
// 两种形态都按 LIKE 匹配（raw + norm 各一条）；LIKE 特殊字符（% / _ / \）先转义。
function escapeLikePattern(s: string): string {
  return s.replace(/\\/g, '\\\\').replace(/%/g, '\\%').replace(/_/g, '\\_');
}

export async function accountClearAll(acct: string): Promise<void> {
  const store: relationalStore.RdbStore | null = active('accountClearAll');
  if (store === null) {
    return;
  }
  try {
    const rawPat: string = '%:' + escapeLikePattern(acct) + '%';
    const normPat: string = '%:' + escapeLikePattern(acct.replace(/:/g, '_')) + '%';
    await store.executeSql("DELETE FROM kv WHERE key LIKE ? ESCAPE '\\' OR key LIKE ? ESCAPE '\\'",
      [rawPat, normPat]);
    await store.executeSql('DELETE FROM rooms WHERE account = ?', [acct]);
    await store.executeSql('DELETE FROM messages WHERE account = ?', [acct]);
    await store.executeSql('DELETE FROM wf_projects WHERE account = ?', [acct]);
    await store.executeSql('DELETE FROM wf_events WHERE account = ?', [acct]);
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'accountClearAll FAIL: %{public}s', errMsg(e as Error));
  }
}

// 换部署/换控制器（连接地址集变化）：清全部账号的 RDB 缓存（rooms/messages/wf/kv）。
// 旧部署的会话/项目/消息/游标对任何账号都不再有效；保留设备级偏好键 notify_perm_asked。
// 同部署下切账号不走这里（旧账号数据按 acct 保留，供后续多账号一键切换）。
export async function cacheClearAll(): Promise<void> {
  const store: relationalStore.RdbStore | null = active('cacheClearAll');
  if (store === null) {
    return;
  }
  try {
    await store.executeSql("DELETE FROM kv WHERE key <> 'notify_perm_asked'");
    await store.executeSql('DELETE FROM rooms');
    await store.executeSql('DELETE FROM messages');
    await store.executeSql('DELETE FROM wf_projects');
    await store.executeSql('DELETE FROM wf_events');
    msgTrimAt.clear();
    wfevTrimAt.clear();
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'cacheClearAll FAIL: %{public}s', errMsg(e as Error));
  }
}

// ==================== 统计（微信式存储管理） ====================

export async function storageStats(ctx: common.Context, acct: string): Promise<StorageStats> {
  const stats: StorageStats = {
    dbBytes: 0, roomCount: 0, messageCount: 0, wfProjectCount: 0, wfEventCount: 0,
    mediaBytes: 0, mediaFileCount: 0
  };
  // 库文件体积（独立于 store 就绪态：降级态下文件可能仍存在，统计照给）
  stats.dbBytes = await dbBytesOf(ctx);
  // 四表行数（kv 不计入）
  const store: relationalStore.RdbStore | null = dbStore();
  if (store !== null) {
    try {
      stats.roomCount = await countWhere(store, 'rooms', acct);
      stats.messageCount = await countWhere(store, 'messages', acct);
      stats.wfProjectCount = await countWhere(store, 'wf_projects', acct);
      stats.wfEventCount = await countWhere(store, 'wf_events', acct);
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'storageStats count FAIL（置 0）: %{public}s', errMsg(e as Error));
    }
  }
  // 媒体缓存：mxc 下载经 saveBytesToCache 直接落 cacheDir（MediaActions.ets，无子目录、
  // 时间戳文件名）；单层 list + stat（设计红线：只 stat 本目录，不递归扫全树）。
  // 该目录同时承载 KB 临时 gz / 附件临时件等缓存，与媒体同生共死（OS cacheDir 自动回收），
  // 按「cacheDir 媒体目录总大小」口径一并计入。
  try {
    const dir: string = ctx.cacheDir;
    const names: string[] = await fileIo.listFile(dir);
    let bytes: number = 0;
    let count: number = 0;
    for (const n of names) {
      try {
        const st = await fileIo.stat(`${dir}/${n}`);
        if (st.isFile()) {
          bytes += st.size;
          count += 1;
        }
      } catch (e) {
        // 单文件 stat 失败（并发删除等）跳过，不影响整体
      }
    }
    stats.mediaBytes = bytes;
    stats.mediaFileCount = count;
  } catch (e) {
    // 目录不存在/读失败 → 置 0
    stats.mediaBytes = 0;
    stats.mediaFileCount = 0;
  }
  return stats;
}
