/*
 * 工作台实时层（AtLive）—— 本地同步引擎（SyncEngine）事件消费端，模块级单例。
 * 独立模式无插件后端：原 SSE /events 长连接由 SyncEngine 的 /sync 长轮询 +
 * 进程内订阅（subscribeSync）取代——广播载荷与插件 SSE 帧逐字段同形
 * （type: mention / task_status / invite / approval_request /
 *   approval_resolved / room_list_update / room_message），本层分派逻辑不变。
 * 生命周期（对齐插件 sync_watcher 的前后台门控）：
 *   - 回前台 = syncStart + 全量 /teams/sync 追平（引擎断连期事件不回放）
 *   - 退后台 = syncStop（不拨号、不驻留长轮询）
 *   - 登录 / 配置身份变更 = AtLocalConfig 侧 syncRestart（游标随账号重建）
 * 缓存：rooms/invites/userId（/teams/sync 落定值；worker_tree 由团队面解析，
 * 本层不再缓存无来源的 worker 组——原空回退已清理），
 * 供首页/聊天页/通知中心共享。
 */

import { emitter } from '@kit.BasicServicesKit';
import { AtConnection, connectionScopeKey } from './ConnectionStore';
import { serverKeyOf, storageAcctOf } from './AccountScope';
import {
  fetchTeamsSync, fetchRoomApprovals, RoomApproval,
  TeamRoom, InviteRoom, parseTeamsSyncPayload, TeamsSyncData
} from './AtData';
import {
  subscribeSync, syncStart, syncStop
} from './local/SyncEngine';
import {
  ATLIVE_ROOMS_EVENT, ATLIVE_NOTIFY_EVENT, ATLIVE_WORKFLOW_EVENT,
  AtNotifyPopup, requestNotifyPopup
} from './AppEvents';
import { objOf, strOf, numOf, strArrOf } from './JsonUtil';
import {
  kvGet, kvSet, roomsUpsertMany, roomsDelete, roomsLoad, RoomCacheRow
} from './db/AtCacheStore';
import { markRoomTouched, onRoomMessage, setNotifyForeground } from './AtNotify';
import { t, tf } from './I18n';

let conn: AtConnection | null = null;
let foreground: boolean = true;
let rooms: TeamRoom[] = [];
let invites: InviteRoom[] = [];
let userId: string = '';
// 存储作用域（serverKey:mxid，= storageAcctOf(conn)）：RDB account 列 / atc 键 / kv 键
// 一律用它；userId 仍只做 Matrix 身份（sender 比对、通知、@提及）。同 mxid 不同
// server 的存储作用域不同 → 数据不互通。
let storageAcct: string = '';
// 静音房间集（权威源 = /teams/sync 快照 muted_rooms；refreshRooms 成功时更新——
// 增量帧落库无快照在手，用本缓存判定 muted 标记，避免把 DB 里的 mute 写丢）
let mutedRooms: string[] = [];
// refreshRooms 在飞序号门（多入口并发拨号时只有最新一发落缓存，见 refreshRooms）
let roomsSeq: number = 0;
// 账号/连接代际号：resetLive 递增；在途 seed / refresh 返回后据此丢弃旧账号结果
let liveGen: number = 0;
// 本轮代际是否已 seed 过（防 setConnection 重复 seed；-1 = 未 seed）
let seedDoneGen: number = -1;

// 房间缓存行映射（全量 / 增量 / 本地操作三路落库共用；字段面以 RoomCacheRow 契约为准）
function roomToRow(r: TeamRoom): RoomCacheRow {
  return {
    roomId: r.roomId,
    name: r.name,
    memberCount: r.memberCount,
    lastBody: r.lastBody,
    lastSender: r.lastSender,
    lastTs: r.lastTs,
    unread: r.unread,
    isInvite: 0,
    muted: mutedRooms.indexOf(r.roomId) >= 0 ? 1 : 0
  };
}

function inviteToRow(inv: InviteRoom): RoomCacheRow {
  return {
    roomId: inv.roomId,
    name: inv.name,
    memberCount: 0,
    lastBody: '',
    lastSender: '',
    lastTs: inv.inviterTs,
    unread: 0,
    isInvite: 1,
    muted: mutedRooms.indexOf(inv.roomId) >= 0 ? 1 : 0
  };
}

export function subscribeLive(): void {
  subscribeSync(syncListener);
}

// 前台态（根页通知卡片排队的门控：后台不弹卡片）
export function isLiveForeground(): boolean {
  return foreground;
}

export function setForeground(fg: boolean): void {
  if (fg === foreground) {
    return;
  }
  foreground = fg;
  setNotifyForeground(fg);
  if (fg) {
    // 回前台：引擎重跑（幂等）+ 全量同步追平（断连期事件不回放，watcher 语义）
    syncStart();
    if (conn !== null) {
      void refreshRooms(true);
    }
  } else {
    // 退后台：停长轮询（不驻留、不拨号；回前台再启）
    syncStop();
  }
}

// 账号切变/登出统一清空：rooms/invites/userId/mutedRooms/审批未决缓存
// 全部清零，并推进 roomsSeq/liveGen 作废在途请求（旧账号迟到响应一律丢弃）。
// 调用后聊天页/首页立刻读到空列表；随后（setConnection 非空时）seed 新账号本地快照
// 并网络刷新，失败也保持空态、绝不回落旧账号数据。
export function resetLive(): void {
  liveGen++;
  roomsSeq++;
  seedDoneGen = -1;
  conn = null;
  rooms = [];
  invites = [];
  userId = '';
  storageAcct = '';
  mutedRooms = [];
  apprPendingTs = 0;
  apprPendingIds = null;
  apprPendingInflight = null;
  emitter.emit(ATLIVE_ROOMS_EVENT);
}

// 连接变更（新增/切换/断开）：
//   - 账号/连接指纹（matrix.userId + 地址集）变化 → 先 resetLive 清旧账号缓存，
//     再把 userId 切到新账号（getUserId 立刻生效），随后 seed 新账号 + 全量刷新；
//   - 指纹未变（如仅更新 token/凭据）→ 只换 conn，不重复清缓存/不重复 seed。
export function setConnection(c: AtConnection | null): void {
  const prevKey: string = connectionScopeKey(conn);
  const nextKey: string = connectionScopeKey(c);
  const changed: boolean = prevKey !== nextKey;
  if (changed) {
    resetLive();
  }
  conn = c;
  if (c === null) {
    storageAcct = '';
    return;
  }
  const acct: string = c.matrix.userId.trim();
  if (acct.length > 0) {
    userId = acct;
  }
  storageAcct = storageAcctFor(c, userId);
  if (!foreground) {
    return;
  }
  if (changed || rooms.length === 0) {
    // 冷启动 seed：本地帧先行、网络帧（refreshRooms）随后；
    // seed 内部每个 await 后复查代际，网络帧先落时本地旧值不覆盖
    void seedFromLocal();
  }
  if (changed || rooms.length === 0) {
    void refreshRooms(true);
  }
}

export function getRooms(): TeamRoom[] {
  return rooms;
}

export function getInvites(): InviteRoom[] {
  return invites;
}

export function getUserId(): string {
  return userId;
}

// 存储作用域：serverKey:mxid（RDB account 列 / atc / kv 键统一用它）。
// 与 getUserId()（Matrix 身份，用于 sender 比对/通知/@提及）严格分开：
// 同 mxid 不同 server 时两者不同，数据必须按存储作用域隔离。
export function getStorageAcct(): string {
  if (storageAcct.length > 0) {
    return storageAcct;
  }
  return conn !== null ? storageAcctFor(conn, userId) : '';
}

// 连接 + 身份 → 存储作用域（空 = 无地址/无登录，调用方按不落盘处理）
function storageAcctFor(c: AtConnection | null, uid: string): string {
  if (c === null) {
    return '';
  }
  const scoped: string = storageAcctOf(c);
  if (scoped.length > 0) {
    return scoped;
  }
  const sk: string = serverKeyOf(c);
  return sk.length > 0 && uid.length > 0 ? `${sk}:${uid}` : '';
}

// 控制器 API 用短名（localpart）；Matrix API 用完整 ID。两者不同。
export function getHumanName(): string {
  const raw: string = userId;
  if (raw.length === 0) {
    return '';
  }
  // 提取 localpart: @luo:matrix.example.com → luo
  const noAt: string = raw.replace(/^@+/, '');
  const colon: number = noAt.indexOf(':');
  return colon > 0 ? noAt.slice(0, colon) : noAt;
}

// 全量 /teams/sync → 缓存 → 广播（引擎失效时的兜底 + 手动/追平入口）。
// 回前台 / 连接变更 / 邀请帧 / 页内操作可并发拨号，服务端快照时序与响应到达
// 时序可能倒挂——序号门：只有最新一发写缓存，迟到的旧响应当作过期丢弃。
export async function refreshRooms(force: boolean = false): Promise<void> {
  const c: AtConnection | null = conn;
  if (c === null) {
    return;
  }
  const acct0: string = c.matrix.userId.trim();
  const gen: number = liveGen;
  const seq: number = roomsSeq + 1;
  roomsSeq = seq;
  try {
    const data = await fetchTeamsSync(c, force);
    // 双门：序号门（同代际多入口并发）+ 代际门（账号/连接已切，旧响应作废）
    if (seq !== roomsSeq || gen !== liveGen) {
      return;
    }
    if (!data.ok) {
      return;
    }
    rooms = data.rooms;
    invites = data.invites;
    const acctOut: string = data.userId.length > 0 ? data.userId : (acct0.length > 0 ? acct0 : userId);
    userId = acctOut;
    const storeAcct: string = storageAcctFor(c, acctOut);
    if (storeAcct.length > 0) {
      storageAcct = storeAcct;
    }
    mutedRooms = data.mutedRooms;
    // 落库（与广播同点；fire-and-forget）：房间+邀请行全量 upsert + 原始快照
    // （teams_sync:{acct} = 冷启动 seed 首选源，保留 invites/worker_tree 全保真）
    if (storeAcct.length > 0) {
      const rows: RoomCacheRow[] = [];
      for (const r of rooms) {
        rows.push(roomToRow(r));
      }
      for (const inv of invites) {
        rows.push(inviteToRow(inv));
      }
      if (rows.length > 0) {
        void roomsUpsertMany(storeAcct, rows);
      }
      void kvSet(`teams_sync:${storeAcct}`, data.raw);
    }
    emitter.emit(ATLIVE_ROOMS_EVENT);
  } catch (e) {
    // 静默：网络失败不写缓存（切账号后保持空态，不回落旧账号数据），下轮再试
  }
}

// 冷启动 seed（setConnection 时本地帧先行、网络帧随后）：仅未热才 seed
// （userId 与 rooms 皆空）。首选 /teams/sync 原始快照（invites/worker_tree 全保真）；
// 未命中 → rooms 表兜底（邀请行不进 rooms 缓存，由网络帧补齐）。
// 每个 await 后复查热态——网络帧先落时不用本地旧值覆盖。
export async function seedFromLocal(): Promise<void> {
  const c: AtConnection | null = conn;
  if (c === null) {
    return;
  }
  const uid: string = c.matrix.userId.trim();
  const acct: string = getStorageAcct();
  if (acct.length === 0) {
    return;
  }
  if (rooms.length > 0) {
    return; // 已热（网络帧或 seed 已落）
  }
  const gen: number = liveGen;
  if (seedDoneGen === gen) {
    return; // 本代际只 seed 一次（多个入口调 setConnection 不重复读盘）
  }
  seedDoneGen = gen;
  let found: boolean = false;
  try {
    const raw: string = await kvGet(`teams_sync:${acct}`);
    if (gen !== liveGen || rooms.length > 0) {
      return;
    }
    if (raw.length > 0) {
      let data: Record<string, Object> | null = null;
      try {
        data = objOf(JSON.parse(raw));
      } catch (e) {
        data = null; // 快照损坏 → 走 rooms 表兜底
      }
      if (data !== null) {
        const parsed: TeamsSyncData = parseTeamsSyncPayload(data);
        if (parsed.ok) {
          rooms = parsed.rooms;
          invites = parsed.invites;
          mutedRooms = parsed.mutedRooms;
          userId = parsed.userId.length > 0 ? parsed.userId : (uid.length > 0 ? uid : userId);
          found = true;
          emitter.emit(ATLIVE_ROOMS_EVENT);
          return;
        }
      }
    }
    if (gen !== liveGen || rooms.length > 0) {
      return;
    }
    const rows: RoomCacheRow[] = await roomsLoad(acct);
    if (gen !== liveGen || rooms.length > 0) {
      return;
    }
    const seeded: TeamRoom[] = [];
    for (const row of rows) {
      if (row.isInvite === 1) {
        continue; // 邀请行不进 rooms 缓存（invites 由网络帧补齐）
      }
      seeded.push({
        roomId: row.roomId,
        name: row.name.length > 0 ? row.name : row.roomId,
        nameFallback: row.name.length === 0,
        memberCount: row.memberCount,
        unread: row.unread,
        unreadHighlight: 0,
        typing: [],
        lastTs: row.lastTs,
        lastBody: row.lastBody,
        lastSender: row.lastSender,
        members: {}
      });
    }
    if (seeded.length > 0) {
      rooms = seeded;
      userId = uid.length > 0 ? uid : userId;
      found = true;
      emitter.emit(ATLIVE_ROOMS_EVENT);
    }
  } catch (e) {
    // 静默：DB 未就绪 / 数据异常不影响网络帧（存量行为）
  }
  if (!found && gen === liveGen) {
    seedDoneGen = -1; // 未命中/异常：允许后续再试一次（冷启动 DB 未就绪场景）
  }
}

// ==================== 事件分派（SyncEngine 广播 → 各页面总线） ====================

function syncListener(payload: Record<string, Object>): void {
  if (!foreground) {
    return;
  }
  const type: string = strOf(payload, 'type', '');
  if (type === 'mention') {
    emitter.emit(ATLIVE_NOTIFY_EVENT);
    requestNotifyPopup(buildMentionPopup(payload));
  } else if (type === 'task_status') {
    emitter.emit(ATLIVE_WORKFLOW_EVENT);
    emitter.emit(ATLIVE_NOTIFY_EVENT);
    requestNotifyPopup(buildTaskStatusPopup(payload));
  } else if (type === 'invite') {
    void refreshRooms(true);
    emitter.emit(ATLIVE_NOTIFY_EVENT);
    requestNotifyPopup(buildInvitePopup(payload));
  } else if (type === 'approval_request') {
    emitter.emit(ATLIVE_NOTIFY_EVENT);
    void approvalGate(strOf(payload, 'event_id', ''), payload);
  } else if (type === 'approval_resolved') {
    emitter.emit(ATLIVE_NOTIFY_EVENT);
  } else if (type === 'room_list_update') {
    mergeRoomListUpdate(payload);
  } else if (type === 'room_message') {
    dispatchRoomMessage(payload);
  }
}

// ==================== 聊天帧总线（room_message → 聊天页） ====================

// room_message 帧（聊天页订阅：当前房间直合消息，非当前房间可驱动未读刷新）
export interface AtRoomFrame {
  roomId: string;
  event: Record<string, Object>;
}

let roomFrameListeners: Array<(f: AtRoomFrame) => void> = [];

export function onRoomFrame(cb: (f: AtRoomFrame) => void): void {
  if (!roomFrameListeners.includes(cb)) {
    roomFrameListeners.push(cb);
  }
}

export function offRoomFrame(cb: (f: AtRoomFrame) => void): void {
  const i: number = roomFrameListeners.indexOf(cb);
  if (i >= 0) {
    roomFrameListeners.splice(i, 1);
  }
}

function dispatchRoomMessage(data: Record<string, Object>): void {
  const roomId: string = strOf(data, 'room_id', '');
  const ev: Record<string, Object> | null = objOf(data['event']);
  if (roomId.length === 0 || ev === null) {
    return;
  }
  const frame: AtRoomFrame = { roomId: roomId, event: ev };
  for (const cb of roomFrameListeners) {
    cb(frame);
  }
  // 系统通知钩子：前台非当前房间新消息（AtNotify 内部再做去重/权限门控）
  const isOwn: boolean = userId.length > 0 && strOf(ev, 'sender', '') === userId;
  onRoomMessage(roomId, roomNameOf(roomId), ev, isOwn);
}

// 本地未读清零（打开房间 / markRoomRead 成功后调用；只动列表呈现，不触发网络）
export function clearRoomUnread(roomId: string): void {
  markRoomTouched(roomId);   // 系统通知去重信号（当前房间近期已打开/已读 → 不再弹）
  const idx: number = indexOfRoom(roomId);
  if (idx < 0) {
    return;
  }
  const cur: TeamRoom = rooms[idx];
  if (cur.unread === 0 && cur.unreadHighlight === 0) {
    return;
  }
  const m: TeamRoom = {
    roomId: cur.roomId,
    name: cur.name,
    nameFallback: cur.nameFallback,
    memberCount: cur.memberCount,
    unread: 0,
    unreadHighlight: 0,
    typing: cur.typing,
    lastTs: cur.lastTs,
    lastBody: cur.lastBody,
    lastSender: cur.lastSender,
    members: cur.members
  };
  const next: TeamRoom[] = [];
  for (const r of rooms) {
    next.push(r);
  }
  next[idx] = m;
  rooms = next;
  const storeAcct: string = getStorageAcct();
  if (storeAcct.length > 0) {
    void roomsUpsertMany(storeAcct, [roomToRow(m)]);
  }
  emitter.emit(ATLIVE_ROOMS_EVENT);
}

// 本地预览三字段清零（行菜单「清除聊天记录」后调用；与 DB roomClearMessages 同语义——
// lastBody/lastSender/lastTs 清零、未读保留；列表行即时归零，免等下一轮 sync）
export function clearRoomPreview(roomId: string): void {
  const idx: number = indexOfRoom(roomId);
  if (idx < 0) {
    return;
  }
  const cur: TeamRoom = rooms[idx];
  if (cur.lastBody === '' && cur.lastSender === '' && cur.lastTs === 0) {
    return;
  }
  const m: TeamRoom = {
    roomId: cur.roomId,
    name: cur.name,
    nameFallback: cur.nameFallback,
    memberCount: cur.memberCount,
    unread: cur.unread,
    unreadHighlight: cur.unreadHighlight,
    typing: cur.typing,
    lastTs: 0,
    lastBody: '',
    lastSender: '',
    members: cur.members
  };
  const next: TeamRoom[] = [];
  for (const r of rooms) {
    next.push(r);
  }
  next[idx] = m;
  rooms = next;
  const storeAcct: string = getStorageAcct();
  if (storeAcct.length > 0) {
    void roomsUpsertMany(storeAcct, [roomToRow(m)]);
  }
  emitter.emit(ATLIVE_ROOMS_EVENT);
}

// 本地活动量 bump（本地发送成功后即时更新该房 lastTs/lastBody/lastSender，
// 会话列表免等下一轮同步即重排；后续 /teams/sync 或 room_list_update 帧以权威值覆盖。
// lastTs 单位=毫秒——与 Matrix origin_server_ts（/teams/sync 落定值）同单位）
export function bumpRoomActivity(roomId: string, body: string, sender: string): void {
  const idx: number = indexOfRoom(roomId);
  if (idx < 0) {
    return;
  }
  const cur: TeamRoom = rooms[idx];
  const m: TeamRoom = {
    roomId: cur.roomId,
    name: cur.name,
    nameFallback: cur.nameFallback,
    memberCount: cur.memberCount,
    unread: cur.unread,
    unreadHighlight: cur.unreadHighlight,
    typing: cur.typing,
    lastTs: Date.now(),
    lastBody: body,
    lastSender: sender,
    members: cur.members
  };
  const next: TeamRoom[] = [];
  for (const r of rooms) {
    next.push(r);
  }
  next[idx] = m;
  rooms = next;
  const storeAcct: string = getStorageAcct();
  if (storeAcct.length > 0) {
    void roomsUpsertMany(storeAcct, [roomToRow(m)]);
  }
  emitter.emit(ATLIVE_ROOMS_EVENT);
}

// 房间元信息局部 patch（重命名成功改 name / 详情页真实拉成员回填 members+memberCount）。
// 与全量 /teams/sync 互补：sync 前的冷启动窗 / DB 兜底行（members={}）也能被局部更新，
// 房间列表 / 房间面板 / 搜索发送者短名随 ATLIVE_ROOMS_EVENT 一并刷新。
// name 传 '' 与 members 传 null = 不动该字段；成员表非空才回算 memberCount（避免把
// 已知的更大值刷小：joined_members 只含已加入者，与 sync 口径一致但允许缺项）。
export function patchRoomMeta(roomId: string, name: string,
  members: Record<string, Object> | null, memberCount: number): void {
  const idx: number = indexOfRoom(roomId);
  if (idx < 0) {
    return;
  }
  const cur: TeamRoom = rooms[idx];
  const next: TeamRoom = {
    roomId: cur.roomId,
    name: name.length > 0 ? name : cur.name,
    nameFallback: cur.nameFallback,
    memberCount: members !== null && memberCount > 0 ? memberCount : cur.memberCount,
    unread: cur.unread,
    unreadHighlight: cur.unreadHighlight,
    typing: cur.typing,
    lastTs: cur.lastTs,
    lastBody: cur.lastBody,
    lastSender: cur.lastSender,
    members: members !== null ? members : cur.members
  };
  const nextRooms: TeamRoom[] = [];
  for (const r of rooms) {
    nextRooms.push(r);
  }
  nextRooms[idx] = next;
  rooms = nextRooms;
  const storeAcct: string = getStorageAcct();
  if (storeAcct.length > 0) {
    void roomsUpsertMany(storeAcct, [roomToRow(next)]);
  }
  emitter.emit(ATLIVE_ROOMS_EVENT);
}

// ==================== 前台通知卡片（载荷构造；文案与旧系统通知一致） ====================
// 审批弹窗双保险（对齐 Web RoomChat 桌面通知口径）：
//   ① 引擎基线轮抑制首轮 sync 重放的历史审批（与邀请/@我基线门同构）；
//   ② 弹前查 /room-approvals pending 集（event_id 在列才弹；已审批/已超时的
//      即使刚进消息流也不弹；查询失败=抑制，宁漏弹不弹陈旧）。
// 其余 kind 引擎侧已按 event_id 去重，只处理新事件帧，不扫历史。

// pending 缓存（5s 窗内多次审批共享一次拨号，Web 侧同款窗口）
let apprPendingTs: number = 0;
let apprPendingIds: string[] | null = null;
// 在飞槽：未返回的拨号也算窗内——否则同窗内连发帧会在响应前重复拨号
let apprPendingInflight: Promise<string[] | null> | null = null;

async function fetchPendingIds(c: AtConnection): Promise<string[] | null> {
  try {
    const list: RoomApproval[] = await fetchRoomApprovals(c, 50, true);
    const ids: string[] = list.map((a: RoomApproval): string => a.eventId);
    apprPendingTs = Date.now();
    apprPendingIds = ids;
    return ids;
  } catch (e) {
    return null; // 查询失败 → null（抑制）
  } finally {
    apprPendingInflight = null;
  }
}

// 审批弹前 pending 门：event_id 在未决集才弹；无 event_id（无法校验）保持原行为
async function approvalGate(eventId: string, data: Record<string, Object>): Promise<void> {
  if (conn === null) {
    // 引擎在跑但本层 conn 未就位（生命周期空窗）：保持原行为，避免弹窗链路整体哑火
    requestNotifyPopup(buildApprovalPopup(data));
    return;
  }
  const c: AtConnection = conn as AtConnection;
  const now: number = Date.now();
  let ids: string[] | null = apprPendingIds;
  if (ids === null || now - apprPendingTs >= 5000) {
    if (apprPendingInflight === null) {
      apprPendingInflight = fetchPendingIds(c);
    }
    // 模块级 let 不可跨函数赋值链窄化（AtLocalLive 在飞槽同款惯用法）
    const inflight: Promise<string[] | null> = apprPendingInflight as Promise<string[] | null>;
    ids = await inflight;
    if (ids === null) {
      return; // 查询失败 → 抑制（宁漏弹不弹陈旧）
    }
  }
  if (eventId.length > 0 && ids.indexOf(eventId) < 0) {
    return; // 不在未决集（已审批/已超时）→ 不弹
  }
  requestNotifyPopup(buildApprovalPopup(data));
}

// approval（载荷不带房间名——引擎侧只有 roomId，按房间缓存取名，取不到退化为通用标题）
function buildApprovalPopup(data: Record<string, Object>): AtNotifyPopup {
  const roomId: string = strOf(data, 'room_id', '');
  const roomName: string = roomNameOf(roomId);
  const body: string = strOf(data, 'body', '');
  // 审批正文含 markdown 加粗标记，卡片纯文本展示前剥离（Web 侧同款处理）
  const text: string = body.length > 0 ? body.replace(/\*\*/g, '').replace(/\s+/g, ' ').trim().slice(0, 80) : '';
  const title: string = roomName.length > 0
    ? tf($r('app.string.at_live_appr_title_room'), roomName)
    : t($r('app.string.at_chat_approval_title'));
  const popup: AtNotifyPopup = { kind: 'approval', title: title, text: text, roomId: roomId, done: false };
  return popup;
}

// mention（正文 = "发送者 在 内容"，取 80 字）
function buildMentionPopup(data: Record<string, Object>): AtNotifyPopup {
  const roomId: string = strOf(data, 'room_id', '');
  const roomName: string = roomNameOf(roomId);
  const body: string = strOf(data, 'body', '');
  const text: string = body.replace(/\s+/g, ' ').trim().slice(0, 80);
  const title: string = roomName.length > 0
    ? tf($r('app.string.at_live_mention_title_room'), roomName)
    : t($r('app.string.at_live_mention_title'));
  const popup: AtNotifyPopup = { kind: 'mention', title: title, text: text, roomId: roomId, done: false };
  return popup;
}

// invite（引擎广播帧已带格式化 inviter_text）
function buildInvitePopup(data: Record<string, Object>): AtNotifyPopup {
  const text: string = strOf(data, 'inviter_text', '').replace(/\s+/g, ' ').trim().slice(0, 80);
  const popup: AtNotifyPopup = { kind: 'invite', title: t($r('app.string.at_live_invite_title')), text: text, roomId: '', done: false };
  return popup;
}

// task_status（终态标题二选一，对齐插件 _status_severity 的 completed/done/success 口径）
function buildTaskStatusPopup(data: Record<string, Object>): AtNotifyPopup {
  const newStatus: string = strOf(data, 'new_status', '');
  const done: boolean = newStatus === 'completed' || newStatus === 'done' || newStatus === 'success';
  const text: string = strOf(data, 'body', '').replace(/\s+/g, ' ').trim().slice(0, 80);
  const roomId: string = strOf(data, 'room_id', '');
  const popup: AtNotifyPopup = {
    kind: 'task',
    title: done ? t($r('app.string.at_live_task_done_title')) : t($r('app.string.at_live_task_status_title')),
    text: text,
    roomId: roomId,
    done: done
  };
  return popup;
}

function roomNameOf(roomId: string): string {
  for (const r of rooms) {
    if (r.roomId === roomId) {
      return r.name;
    }
  }
  return '';
}

// room_list_update 增量合并（Element 式就地更新；left[] 移除；new:true 插入）
function mergeRoomListUpdate(data: Record<string, Object>): void {
  const leftArr: string[] = strArrOf(data, 'left');
  const rawRooms: Object = data['rooms'];
  if (!Array.isArray(rawRooms)) {
    return;
  }
  let changed: boolean = false;
  const upsertRows: TeamRoom[] = [];
  if (leftArr.length > 0) {
    const next: TeamRoom[] = [];
    for (const r of rooms) {
      if (!leftArr.includes(r.roomId)) {
        next.push(r);
      }
    }
    if (next.length !== rooms.length) {
      rooms = next;
      changed = true;
    }
  }
  const list: Object[] = rawRooms as Object[];
  for (const item of list) {
    const it: Record<string, Object> | null = objOf(item);
    if (it === null) {
      continue;
    }
    const roomId: string = strOf(it, 'room_id', '');
    if (roomId.length === 0) {
      continue;
    }
    const idx: number = indexOfRoom(roomId);
    if (idx >= 0) {
      const cur: TeamRoom = rooms[idx];
      const m: TeamRoom = {
        roomId: cur.roomId,
        name: cur.name,
        nameFallback: cur.nameFallback,
        memberCount: cur.memberCount,
        unread: cur.unread,
        unreadHighlight: cur.unreadHighlight,
        typing: cur.typing,
        lastTs: cur.lastTs,
        lastBody: cur.lastBody,
        lastSender: cur.lastSender,
        members: cur.members
      };
      let touched: boolean = false;
      const name: Object = it['name'];
      if (typeof name === 'string' && name !== cur.name) {
        m.name = name as string;
        touched = true;
      }
      const mc: Object = it['member_count'];
      if (typeof mc === 'number' && (mc as number) !== cur.memberCount) {
        m.memberCount = mc as number;
        touched = true;
      }
      const un: Object = it['unread'];
      if (typeof un === 'number' && (un as number) !== cur.unread) {
        m.unread = un as number;
        touched = true;
      }
      const uh: Object = it['unread_highlight'];
      if (typeof uh === 'number' && (uh as number) !== cur.unreadHighlight) {
        m.unreadHighlight = uh as number;
        touched = true;
      }
      const lts: Object = it['last_ts'];
      if (typeof lts === 'number' && (lts as number) !== cur.lastTs) {
        m.lastTs = lts as number;
        touched = true;
      }
      const ls: Object = it['last_sender'];
      if (typeof ls === 'string' && ls !== cur.lastSender) {
        m.lastSender = ls as string;
        touched = true;
      }
      const lb: Object = it['last_body'];
      if (typeof lb === 'string' && lb !== cur.lastBody) {
        m.lastBody = lb as string;
        touched = true;
      }
      const typing: Object = it['typing'];
      if (Array.isArray(typing)) {
        const curTyping: string[] = cur.typing;
        const nextTyping: string[] = strArrOf(it, 'typing');
        const same: boolean = nextTyping.length === curTyping.length &&
          nextTyping.every((u: string, i: number): boolean => curTyping[i] === u);
        if (!same) {
          m.typing = nextTyping;
          touched = true;
        }
      }
      if (touched) {
        const next: TeamRoom[] = [];
        for (const r of rooms) {
          next.push(r);
        }
        next[idx] = m;
        rooms = next;
        changed = true;
        upsertRows.push(m);
      }
    } else {
      const isNew: boolean = it['new'] === true;
      if (isNew) {
        const r: TeamRoom = {
          roomId: roomId,
          name: typeof it['name'] === 'string' && (it['name'] as string).length > 0 ? it['name'] as string : roomId,
          nameFallback: typeof it['name'] !== 'string' || (it['name'] as string).length === 0,
          memberCount: numOf(it, 'member_count', 0),
          unread: numOf(it, 'unread', 0),
          unreadHighlight: numOf(it, 'unread_highlight', 0),
          typing: strArrOf(it, 'typing'),
          lastTs: numOf(it, 'last_ts', 0),
          lastBody: strOf(it, 'last_body', ''),
          lastSender: strOf(it, 'last_sender', ''),
          members: {}
        };
        const next: TeamRoom[] = [];
        for (const rr of rooms) {
          next.push(rr);
        }
        next.push(r);
        rooms = next;
        changed = true;
        upsertRows.push(r);
      }
    }
  }
  if (changed) {
    // 落库随合并（与广播同点；fire-and-forget）：被改/新增行 upsert + left[] 删除
    const storeAcct: string = getStorageAcct();
    if (storeAcct.length > 0) {
      if (upsertRows.length > 0) {
        const rows: RoomCacheRow[] = [];
        for (const r of upsertRows) {
          rows.push(roomToRow(r));
        }
        void roomsUpsertMany(storeAcct, rows);
      }
      if (leftArr.length > 0) {
        void roomsDelete(storeAcct, leftArr);
      }
    }
    emitter.emit(ATLIVE_ROOMS_EVENT);
  }
}

function indexOfRoom(roomId: string): number {
  for (let i = 0; i < rooms.length; i++) {
    if (rooms[i].roomId === roomId) {
      return i;
    }
  }
  return -1;
}
