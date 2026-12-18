/*
 * 工作台数据层 —— 首页 / 通知中心 / 聊天 的 REST 取数，与 Web 前端
 * （frontend/src/api.ts）同一契约：全部经本地插件模块分发（doAtRequest）。
 * 纯函数（时间格式化 / 统计派生 / 审批文案解析）与 UI 无关，同文件收口。
 */

import { http } from '@kit.NetworkKit';
import {
  doAtRequest, okOf, jsonOf, AtRequestError
} from './ConnectionService';
import { AtConnection, connLabel } from './ConnectionStore';
import { objOf, strOf, numOf, boolOf, strArrOf } from './JsonUtil';
import { getUserId } from './AtLive';
import { storageAcctOf } from './AccountScope';
import { tf } from './I18n';
import { atcKey, atcGet, atcSet, atcIsFresh, atcCountHit } from './cache/cacheStore';

// ==================== 模型 ====================

// 房间（/teams/sync 的 rooms 项；字段全部可选，缺省按 0/空）
export interface TeamRoom {
  roomId: string;
  name: string;
  nameFallback: boolean;
  memberCount: number;
  unread: number;
  unreadHighlight: number;
  typing: string[];
  lastTs: number;
  lastBody: string;
  lastSender: string;
  members: Record<string, Object>;
}

// 房间展示名（空名回退工程唯一口径：显式名 > 回退标记 + roomId > 空串；
// 显示层若仍为空再各自承载 i18n 回退 at_chat_room_fallback，语义不变）
export function roomDisplayName(r: TeamRoom): string {
  if (r.name.length > 0) {
    return r.name;
  }
  return r.nameFallback ? r.roomId : '';
}

// MXID → localpart（@alice:domain → alice；空段回退原串，Web 同口径）
function mxidLocalpart(mxid: string): string {
  const seg: string = mxid.split(':')[0];
  const lp: string = seg.replace(/^@/, '');
  return lp.length > 0 ? lp : mxid;
}

// DM 对方 mxid（members 首个非自己 key；无 = 空串，Web dmOtherMxid 同口径）
function dmOtherMxidOf(r: TeamRoom): string {
  const self: string = getUserId();
  const keys: string[] = Object.keys(r.members);
  for (const k of keys) {
    if (k !== self) {
      return k;
    }
  }
  return '';
}

// Matrix ID 判定（room_id "!…" / user mxid "@…"，均带 :server）：
// 房名若本身是裸 ID（旧房名 / 外部设名未走命名源），视为无名，不进「真实房名」分支。
function isMatrixId(s: string): boolean {
  if (s.length < 2) {
    return false;
  }
  const c0: string = s.charAt(0);
  return (c0 === '@' || c0 === '!') && s.indexOf(':') > 0;
}

// DM 房间显示名（Web TeamOverviewCards DmCard 同契约 + 裸 ID 加固）：
// 真实房名（非空、非 name_fallback、且非裸 Matrix ID）优先；
// 无名 / 房名是裸 MXID 回退「私聊 · <对方 localpart>」，不再显裸 MXID。
export function dmRoomDisplayName(r: TeamRoom): string {
  if (r.name.length > 0 && !r.nameFallback && !isMatrixId(r.name)) {
    return r.name;
  }
  const other: string = dmOtherMxidOf(r);
  if (other.length === 0) {
    return r.name;
  }
  return tf($r('app.string.at_chat_dm_name'), mxidLocalpart(other));
}

// 待处理邀请
export interface InviteRoom {
  roomId: string;
  name: string;
  nameFallback: boolean;
  inviter: string;
  inviterTs: number;
}

// Worker 派生树（/teams/structure）
export interface SpawnNode {
  sessionId: string;
  name: string;
  status: string; // idle | running | done
  lastActivity: number;
  createdAt: number;
  children: SpawnNode[];
}

export interface WorkerSpawnGroup {
  workerName: string;
  mxid: string;
  role: string; // leader | worker | critic | unknown
  isSelf: boolean;
  spawns: SpawnNode[];
  phase: string;
  roomId: string;
  runtime: string;
}

export interface WorkerTreeTeam {
  teamName: string;
  roomId: string;
  workers: WorkerSpawnGroup[];
}

// /teams/sync 返回
interface TeamsRooms {
  ok: boolean;
  rooms: TeamRoom[];
  invites: InviteRoom[];
  mutedRooms: string[];
  userId: string;
  workerTree: WorkerTreeTeam[];
  elapsed: number;
}

// 房间 @我（/room-mentions）
export interface RoomMention {
  roomId: string;
  roomName: string;
  eventId: string;
  sender: string;
  body: string;
  ts: number; // epoch 秒
  stale?: boolean; // 取数失败回退旧值标记（数据层标记，UI 不消费）
}

// 待审批（/room-approvals）
export interface RoomApproval {
  roomId: string;
  roomName: string;
  eventId: string;
  sender: string;
  body: string;
  ts: number; // epoch 秒
  kind: string;
  approveCmd: string;
  denyCmd: string;
  stale?: boolean; // 取数失败回退旧值标记（数据层标记，UI 不消费）
}

// 工作流事件（/workflow/events 的 events 项，首页统计用子集）
export interface WorkflowEvent {
  runId: string;
  title: string;
  status: string;
  summary: string;
  roomName: string;
  roomId: string;
  ts: number;
}

// 产物（/artifacts）
export interface Artifact {
  eventId: string;
  roomId: string;
  roomName: string;
  sender: string;
  ts: number;
  msgtype: string;
  url: string;
  filename: string;
  body: string;
  mimetype: string;
  size: number;
}

// SGLang 集群负载（/sglang/loads；首页统计卡与运维页共用，单一解析源）
export interface SglangRank {
  dpRank: number;
  numRunningReqs: number;
  numWaitingReqs: number;
  numUsedTokens: number;
  poolTotalTokens: number;
  tokenUsage: number;
  utilization: number;
  cacheHitRate: number;
  genThroughput: number;
  maxRunningRequests: number;
  memWeightGb: number;
  memKvGb: number;
  memGraphGb: number;
}

export interface SglangLoads {
  ok: boolean;
  timestamp: number;
  accelerator: string;
  numAccelerators: number;
  version: string;
  ranks: SglangRank[];
}

// SGLang 取数结果：404 → off（模块未启用）；传输/非 2xx → error；成功 → loads
// （首页卡与运维页同一口径，替代 AtOps 里的平行 snake_case 实现）
export interface SglangLoadsResult {
  off: boolean;
  error: string;
  loads: SglangLoads | null;
}

// ==================== 取数 ====================

function parseTeamRoom(o: Record<string, Object>): TeamRoom {
  return {
    roomId: strOf(o, 'room_id', ''),
    name: strOf(o, 'name', ''),
    nameFallback: boolOf(o, 'name_fallback', strOf(o, 'name', '').length === 0),
    memberCount: numOf(o, 'member_count', 0),
    unread: numOf(o, 'unread', 0),
    unreadHighlight: numOf(o, 'unread_highlight', 0),
    typing: strArrOf(o, 'typing'),
    lastTs: numOf(o, 'last_ts', 0),
    lastBody: strOf(o, 'last_body', ''),
    lastSender: strOf(o, 'last_sender', ''),
    members: objOf(o['members']) !== null ? o['members'] as Record<string, Object> : {}
  };
}

function parseInviteRoom(o: Record<string, Object>): InviteRoom {
  return {
    roomId: strOf(o, 'room_id', ''),
    name: strOf(o, 'name', ''),
    nameFallback: boolOf(o, 'name_fallback', strOf(o, 'name', '').length === 0),
    inviter: strOf(o, 'inviter', ''),
    inviterTs: numOf(o, 'inviter_ts', 0)
  };
}

function parseSpawnNode(o: Record<string, Object>): SpawnNode {
  const out: SpawnNode = {
    sessionId: strOf(o, 'session_id', ''),
    name: strOf(o, 'name', ''),
    status: strOf(o, 'status', 'idle'),
    lastActivity: numOf(o, 'last_activity', 0),
    createdAt: numOf(o, 'created_at', 0),
    children: []
  };
  const children: Object = o['children'];
  if (Array.isArray(children)) {
    for (const c of children as Object[]) {
      const co: Record<string, Object> | null = objOf(c);
      if (co !== null) {
        out.children.push(parseSpawnNode(co));
      }
    }
  }
  return out;
}

function parseWorkerGroup(o: Record<string, Object>): WorkerSpawnGroup {
  const out: WorkerSpawnGroup = {
    workerName: strOf(o, 'worker_name', ''),
    mxid: strOf(o, 'mxid', ''),
    role: strOf(o, 'role', 'unknown'),
    isSelf: boolOf(o, 'is_self', false),
    spawns: [],
    phase: strOf(o, 'phase', ''),
    roomId: strOf(o, 'room_id', ''),
    runtime: strOf(o, 'runtime', '')
  };
  const spawns: Object = o['spawns'];
  if (Array.isArray(spawns)) {
    for (const s of spawns as Object[]) {
      const so: Record<string, Object> | null = objOf(s);
      if (so !== null) {
        out.spawns.push(parseSpawnNode(so));
      }
    }
  }
  return out;
}

function parseWorkerTreeTeam(o: Record<string, Object>): WorkerTreeTeam {
  const out: WorkerTreeTeam = {
    teamName: strOf(o, 'team_name', ''),
    roomId: strOf(o, 'room_id', ''),
    workers: []
  };
  const workers: Object = o['workers'];
  if (Array.isArray(workers)) {
    for (const w of workers as Object[]) {
      const wo: Record<string, Object> | null = objOf(w);
      if (wo !== null) {
        out.workers.push(parseWorkerGroup(wo));
      }
    }
  }
  return out;
}

// /teams/sync 结果 + 原始响应 body（解析前留存的字符串）：raw 供本地 RDB 快照
// （冷启动 seed 源）复用；解析逻辑走 parseTeamsSyncPayload（单一解析源）
export interface TeamsSyncData extends TeamsRooms {
  raw: string;
}

// /teams/sync 载荷 → 模型（网络取数与本地快照 seed 两条路共用，解析口径唯一）
export function parseTeamsSyncPayload(data: Record<string, Object>): TeamsSyncData {
  const out: TeamsSyncData = {
    ok: boolOf(data, 'ok', false),
    rooms: [],
    invites: [],
    mutedRooms: strArrOf(data, 'muted_rooms'),
    userId: strOf(data, 'user_id', ''),
    workerTree: [],
    elapsed: numOf(data, 'elapsed', 0),
    raw: ''
  };
  const rooms: Object = data['rooms'];
  if (Array.isArray(rooms)) {
    for (const r of rooms as Object[]) {
      const ro: Record<string, Object> | null = objOf(r);
      if (ro !== null) {
        out.rooms.push(parseTeamRoom(ro));
      }
    }
  }
  const invites: Object = data['invites'];
  if (Array.isArray(invites)) {
    for (const i of invites as Object[]) {
      const io: Record<string, Object> | null = objOf(i);
      if (io !== null) {
        out.invites.push(parseInviteRoom(io));
      }
    }
  }
  const tree: Object = data['worker_tree'];
  if (Array.isArray(tree)) {
    for (const t2 of tree as Object[]) {
      const to: Record<string, Object> | null = objOf(t2);
      if (to !== null) {
        out.workerTree.push(parseWorkerTreeTeam(to));
      }
    }
  }
  return out;
}

// ── 团队数据面（/teams/sync + /teams/structure）统一缓存 ──
// /teams/sync：键 = tm::sync::{acct}（Matrix 身份快照 → 账号定址；含 user_id /
// 房间 / 邀请 / worker 分组）。/teams/structure：键 = tm::st::{connLabel}
//（controller 平面 → 连接定址，与 teamFetch.fetchTeamStructure 共享，两消费方
// 各按自己解析口径从同一原始 body 重建）。TTL 30s = 页面轮询周期。载荷 = 端点
// 原始 body（可回解析，与 AtLive teams_sync:{acct} kv 的 raw 同形不同库）。
// force=true（冷启动 refreshRooms(true) / 进页手动刷新）绕过 fresh 直回源。
// 仅新鲜命中、失败不兜底：AtLive.refreshRooms 自捕异常保旧值 + teams_sync kv
// seed 冷启动兜底（既有语义不动，连接语义零改动）。
const TM_SYNC_TTL_MS: number = 30000;
const TM_ST_TTL_MS: number = 30000;

// 缓存载荷（/teams/sync 原始 body）→ TeamsSyncData（非法 → null；raw 复用缓存串）
function teamsSyncFromRaw(raw: string): TeamsSyncData | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(raw);
  } catch (e) {
    return null;
  }
  const data: Record<string, Object> | null = objOf(parsed);
  if (data === null) {
    return null;
  }
  const out: TeamsSyncData = parseTeamsSyncPayload(data);
  out.raw = raw;
  return out;
}

// 缓存载荷（/teams/structure 原始 body）→ TeamsStructureResult（非法 → null）
function teamsStructureFromRaw(raw: string): TeamsStructureResult | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(raw);
  } catch (e) {
    return null;
  }
  const data: Record<string, Object> | null = objOf(parsed);
  if (data === null) {
    return null;
  }
  return {
    tree: parseWorkerTreeList(data['tree']),
    source: strOf(data, 'source', '')
  };
}

// GET /teams/sync（Web 侧 15s 缓存；SSE room_list_update 为主通道，轮询为兜底；
// TTL 内新鲜命中零网络，只缓存快照不碰 SSE 连接语义）
export async function fetchTeamsSync(conn: AtConnection, force: boolean): Promise<TeamsSyncData> {
  // 存储作用域（serverKey:mxid）：缓存键/写入归属；同 mxid 异 server 不互通
  const acct: string = storageAcctOf(conn);
  const ckey: string = acct.length > 0 ? atcKey(['tm', 'sync', acct]) : '';
  if (!force && ckey.length > 0) {
    const entry = await atcGet(ckey);
    if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, TM_SYNC_TTL_MS)) {
      const cached: TeamsSyncData | null = teamsSyncFromRaw(entry.data);
      if (cached !== null) {
        atcCountHit();
        return cached;
      }
    }
  }
  const path: string = force ? '/teams/sync?force=true' : '/teams/sync';
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  // 解析前留存原始 body（string 直接用；非 string 结果 stringify 兜底，保证可回解析）
  const raw: Object = resp.result;
  const rawStr: string = typeof raw === 'string' ? raw as string : JSON.stringify(raw);
  const data: Record<string, Object> = jsonOf(resp);
  const out: TeamsSyncData = parseTeamsSyncPayload(data);
  out.raw = rawStr;
  if (ckey.length > 0) {
    void atcSet(ckey, rawStr, { ttlMs: TM_SYNC_TTL_MS, acct: acct, cls: 'tm' });
  }
  return out;
}

// GET /teams/structure —— 返回 tree 与 source（controller-workers | room-fallback）：
// source 决定 Worker 树是否真实（room-fallback 由房间名猜 leader，发起任务等入口须据此禁用）
export interface TeamsStructureResult {
  tree: WorkerTreeTeam[];
  source: string;
}

export async function fetchTeamsStructure(conn: AtConnection, force: boolean): Promise<TeamsStructureResult> {
  // 账号 + 连接双定址：结构树按当前身份/权限裁剪（L1 全量 vs L2 授权范围），
  // 只按 connLabel 会让 L2 读到 L1 同一控制器下的缓存结构（跨账号串数据）。
  const acct: string = storageAcctOf(conn);
  const ckey: string = atcKey(['tm', 'st', acct.length > 0 ? acct : 'anon', connLabel(conn)]);
  if (!force) {
    const entry = await atcGet(ckey);
    if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, TM_ST_TTL_MS)) {
      const cached: TeamsStructureResult | null = teamsStructureFromRaw(entry.data);
      if (cached !== null) {
        atcCountHit();
        return cached;
      }
    }
  }
  const path: string = force ? '/teams/structure?force=true' : '/teams/structure';
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const raw: Object = resp.result;
  const rawStr: string = typeof raw === 'string' ? raw as string : JSON.stringify(raw);
  void atcSet(ckey, rawStr, { ttlMs: TM_ST_TTL_MS, acct: acct, cls: 'tm' });
  return {
    tree: parseWorkerTreeList(data['tree']),
    source: strOf(data, 'source', '')
  };
}

function parseWorkerTreeList(value: Object): WorkerTreeTeam[] {
  const out: WorkerTreeTeam[] = [];
  if (Array.isArray(value)) {
    for (const t2 of value as Object[]) {
      const to: Record<string, Object> | null = objOf(t2);
      if (to !== null) {
        out.push(parseWorkerTreeTeam(to));
      }
    }
  }
  return out;
}

function parseMentions(data: Record<string, Object>): RoomMention[] {
  const out: RoomMention[] = [];
  const list: Object = data['mentions'];
  if (Array.isArray(list)) {
    for (const m of list as Object[]) {
      const mo: Record<string, Object> | null = objOf(m);
      if (mo !== null) {
        out.push({
          roomId: strOf(mo, 'room_id', ''),
          roomName: strOf(mo, 'room_name', ''),
          eventId: strOf(mo, 'event_id', ''),
          sender: strOf(mo, 'sender', ''),
          body: strOf(mo, 'body', ''),
          ts: numOf(mo, 'ts', 0)
        });
      }
    }
  }
  return out;
}

function parseApprovals(data: Record<string, Object>): RoomApproval[] {
  const out: RoomApproval[] = [];
  const list: Object = data['approvals'];
  if (Array.isArray(list)) {
    for (const a of list as Object[]) {
      const ao: Record<string, Object> | null = objOf(a);
      if (ao !== null) {
        out.push({
          roomId: strOf(ao, 'room_id', ''),
          roomName: strOf(ao, 'room_name', ''),
          eventId: strOf(ao, 'event_id', ''),
          sender: strOf(ao, 'sender', ''),
          body: strOf(ao, 'body', ''),
          ts: numOf(ao, 'ts', 0),
          kind: strOf(ao, 'kind', ''),
          approveCmd: strOf(ao, 'approve_cmd', ''),
          denyCmd: strOf(ao, 'deny_cmd', '')
        });
      }
    }
  }
  return out;
}

// ── 通知中心 inbox 面（房间 @我 + 待审批）统一缓存 ─────────────────
// 键 = inbox::{acct}::{mn|ap}::{limit}（Matrix 身份数据 → 账号定址；acct 空不写
// atc 防登出清不掉）。TTL 30s = 页面轮询周期（TTL 内重入 = 零网络；30s 轮询到期
// = 现网）。只缓存成功 2xx 载荷；force=true（审批动作后「立即 + 3s」双补拉）绕过
// fresh 直回源，成功后仍回写缓存。401/403（auth）= 致命不回退；其余失败（网络/5xx）
// 回退同键最近成功快照 + stale=true（stale 绝不回写缓存、不刷 TTL）。
// 页面侧 kv 首屏缓存（inbox:{acct}）与 10s 看门狗不动（页内兜底，数据层不越界）。
const INBOX_TTL_MS: number = 30000;

function mentionPayloadOf(rows: RoomMention[]): string {
  const rec: Record<string, Object> = {};
  rec['items'] = rows;
  return JSON.stringify(rec);
}

function approvalPayloadOf(rows: RoomApproval[]): string {
  const rec: Record<string, Object> = {};
  rec['items'] = rows;
  return JSON.stringify(rec);
}

// 缓存载荷（v=1 items 信封，行 = parseMentions 已解析形）→ RoomMention[]（非法 → null）
function mentionRowsOfPayload(data: string): RoomMention[] | null {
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
  const raw: Object = rec['items'];
  if (!Array.isArray(raw)) {
    return null;
  }
  const out: RoomMention[] = [];
  for (const m of raw as Object[]) {
    const mo: Record<string, Object> | null = objOf(m);
    if (mo === null) {
      continue;
    }
    out.push({
      roomId: strOf(mo, 'roomId', ''),
      roomName: strOf(mo, 'roomName', ''),
      eventId: strOf(mo, 'eventId', ''),
      sender: strOf(mo, 'sender', ''),
      body: strOf(mo, 'body', ''),
      ts: numOf(mo, 'ts', 0)
    });
  }
  return out;
}

// 缓存载荷 → RoomApproval[]（非法 → null）
function approvalRowsOfPayload(data: string): RoomApproval[] | null {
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
  const raw: Object = rec['items'];
  if (!Array.isArray(raw)) {
    return null;
  }
  const out: RoomApproval[] = [];
  for (const a of raw as Object[]) {
    const ao: Record<string, Object> | null = objOf(a);
    if (ao === null) {
      continue;
    }
    out.push({
      roomId: strOf(ao, 'roomId', ''),
      roomName: strOf(ao, 'roomName', ''),
      eventId: strOf(ao, 'eventId', ''),
      sender: strOf(ao, 'sender', ''),
      body: strOf(ao, 'body', ''),
      ts: numOf(ao, 'ts', 0),
      kind: strOf(ao, 'kind', ''),
      approveCmd: strOf(ao, 'approveCmd', ''),
      denyCmd: strOf(ao, 'denyCmd', '')
    });
  }
  return out;
}

// 取数失败回退：同键最近成功快照 + stale=true（无旧值 → null）
async function mentionStaleOf(ckey: string): Promise<RoomMention[] | null> {
  if (ckey.length === 0) {
    return null;
  }
  const entry = await atcGet(ckey);
  if (entry === null) {
    return null;
  }
  const rows: RoomMention[] | null = mentionRowsOfPayload(entry.data);
  if (rows === null) {
    return null;
  }
  for (const r of rows) {
    r.stale = true;
  }
  return rows;
}

// 取数失败回退：同键最近成功快照 + stale=true（无旧值 → null）
async function approvalStaleOf(ckey: string): Promise<RoomApproval[] | null> {
  if (ckey.length === 0) {
    return null;
  }
  const entry = await atcGet(ckey);
  if (entry === null) {
    return null;
  }
  const rows: RoomApproval[] | null = approvalRowsOfPayload(entry.data);
  if (rows === null) {
    return null;
  }
  for (const r of rows) {
    r.stale = true;
  }
  return rows;
}

// GET /room-mentions?limit=30（TTL 内新鲜命中零网络；瞬时失败回退旧值 + stale）
export async function fetchRoomMentions(conn: AtConnection, limit: number = 30): Promise<RoomMention[]> {
  const acct: string = storageAcctOf(conn);
  const ckey: string = acct.length > 0 ? atcKey(['inbox', acct, 'mn', String(limit)]) : '';
  if (ckey.length > 0) {
    const entry = await atcGet(ckey);
    if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, INBOX_TTL_MS)) {
      const cached: RoomMention[] | null = mentionRowsOfPayload(entry.data);
      if (cached !== null) {
        atcCountHit();
        return cached;
      }
    }
  }
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest(`/room-mentions?limit=${limit}`, http.RequestMethod.GET, null, conn);
  } catch (e) {
    const stale: RoomMention[] | null = await mentionStaleOf(ckey);
    if (stale !== null) {
      return stale;
    }
    throw e instanceof Error ? e : new Error(String(e));
  }
  if (!okOf(resp)) {
    if (resp.responseCode !== 401 && resp.responseCode !== 403) {
      const stale: RoomMention[] | null = await mentionStaleOf(ckey);
      if (stale !== null) {
        return stale;
      }
    }
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const rows: RoomMention[] = parseMentions(jsonOf(resp));
  if (ckey.length > 0) {
    void atcSet(ckey, mentionPayloadOf(rows),
      { ttlMs: INBOX_TTL_MS, acct: acct, cls: 'inbox', list: 'items', newestFirst: true });
  }
  return rows;
}

// GET /room-approvals?limit=30（Web 侧 15s 缓存；force = 审批后双补拉，直回源）
export async function fetchRoomApprovals(conn: AtConnection, limit: number = 30,
  force: boolean = true): Promise<RoomApproval[]> {
  const acct: string = storageAcctOf(conn);
  const ckey: string = acct.length > 0 ? atcKey(['inbox', acct, 'ap', String(limit)]) : '';
  if (!force && ckey.length > 0) {
    const entry = await atcGet(ckey);
    if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, INBOX_TTL_MS)) {
      const cached: RoomApproval[] | null = approvalRowsOfPayload(entry.data);
      if (cached !== null) {
        atcCountHit();
        return cached;
      }
    }
  }
  const path: string = force ? `/room-approvals?limit=${limit}&force=true` : `/room-approvals?limit=${limit}`;
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  } catch (e) {
    const stale: RoomApproval[] | null = await approvalStaleOf(ckey);
    if (stale !== null) {
      return stale;
    }
    throw e instanceof Error ? e : new Error(String(e));
  }
  if (!okOf(resp)) {
    if (resp.responseCode !== 401 && resp.responseCode !== 403) {
      const stale: RoomApproval[] | null = await approvalStaleOf(ckey);
      if (stale !== null) {
        return stale;
      }
    }
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const rows: RoomApproval[] = parseApprovals(jsonOf(resp));
  if (ckey.length > 0) {
    void atcSet(ckey, approvalPayloadOf(rows),
      { ttlMs: INBOX_TTL_MS, acct: acct, cls: 'inbox', list: 'items', newestFirst: true });
  }
  return rows;
}

// 审批指令：Matrix 房间内 @worker <cmd>（含 m.mentions 与可选回复引用）
// PUT /matrix/rooms/{roomId}/send/m.room.message/{txn}
export async function sendApprovalCommand(
  conn: AtConnection,
  roomId: string,
  targetMxid: string,
  cmd: string,
  replyToEventId: string,
  replyToSender: string,
  replyToBody: string,
): Promise<void> {
  const txn: string = `wb-apr-${Date.now()}-${Math.floor(Math.random() * 1000000).toString(36)}`;
  const local: string = targetMxid.split(':')[0].replace(/^@/, '');
  // 嵌套对象逐层用 Record 承接（ArkTS 禁无类型对象字面量）
  const mentions: Record<string, Object> = { 'user_ids': [targetMxid] as Object };
  const content: Record<string, Object> = {
    'msgtype': 'm.text',
    'body': `@${local} ${cmd}`,
    'format': 'org.matrix.custom.html',
    'formatted_body': `<a href="https://matrix.to/#/${targetMxid}">@${local}</a> ${cmd}`,
    'm.mentions': mentions
  };
  if (replyToEventId.length > 0) {
    const inReply: Record<string, Object> = {
      'event_id': replyToEventId,
      'fallback': `> <${replyToSender}> ${replyToBody.slice(0, 200)}`
    };
    const relates: Record<string, Object> = { 'm.in_reply_to': inReply };
    content['m.relates_to'] = relates;
  }
  const resp: http.HttpResponse = await doAtRequest(
    `/matrix/rooms/${encodeURIComponent(roomId)}/send/m.room.message/${txn}`,
    http.RequestMethod.PUT, JSON.stringify(content), conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
}

// 审批决策统一出口（Web 前端三处 handleApproval/doApproval/房内卡共用的语义）：
// 批准 → approve_cmd，否则 deny_cmd；调用方各管各的补拉策略（Web 各处本就不同）
export async function sendApprovalDecision(
  conn: AtConnection,
  roomId: string,
  targetMxid: string,
  approveCmd: string,
  denyCmd: string,
  replyToEventId: string,
  replyToSender: string,
  replyToBody: string,
  approve: boolean,
): Promise<void> {
  const cmd: string = approve ? approveCmd : denyCmd;
  await sendApprovalCommand(conn, roomId, targetMxid, cmd, replyToEventId, replyToSender, replyToBody);
}

// 扫描分诊（服务端 /workflow/events payload 携带：逐房扫描失败的房间数）——
// UI 据此区分「真空」与「扫描失败」（0 事件不再一律按空态展示）
export interface WorkflowTriage {
  scanFailed: boolean;
  failedRooms: number;
  totalRooms: number;
}

let wfTriage: WorkflowTriage = { scanFailed: false, failedRooms: 0, totalRooms: 0 };

// 最近一次成功取数的分诊快照（取数失败时保留上一次，与 wfCache 保旧值同口径）
export function getWorkflowTriage(): WorkflowTriage {
  return wfTriage;
}

// 账号/连接代际号：clearWorkflowEventCache 递增；旧代际在途请求不得回写缓存/分诊
let wfEvGen: number = 0;

// GET /workflow/events（Web 侧 15s 缓存）
export async function fetchWorkflowEvents(conn: AtConnection, force: boolean): Promise<WorkflowEvent[]> {
  const gen: number = wfEvGen;
  const path: string = force ? '/workflow/events?force=true' : '/workflow/events';
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  if (gen === wfEvGen) {
    wfTriage = {
      scanFailed: data['scanFailed'] === true,
      failedRooms: numOf(data, 'failedRooms', 0),
      totalRooms: numOf(data, 'totalRooms', 0)
    };
  }
  const out: WorkflowEvent[] = [];
  const list: Object = data['events'];
  if (Array.isArray(list)) {
    for (const w of list as Object[]) {
      const wo: Record<string, Object> | null = objOf(w);
      if (wo !== null) {
        out.push({
          runId: strOf(wo, 'runId', ''),
          title: strOf(wo, 'title', ''),
          status: strOf(wo, 'status', ''),
          summary: strOf(wo, 'summary', ''),
          roomName: strOf(wo, 'room_name', ''),
          roomId: strOf(wo, 'room_id', ''),
          ts: numOf(wo, 'ts', 0)
        });
      }
    }
  }
  return out;
}

// ==================== 工作流事件共享缓存（Web 侧 15s 缓存同口径） ====================
const WF_TTL_MS: number = 15000;
let wfCache: WorkflowEvent[] = [];
let wfCacheAt: number = 0;
// 读侧 single-flight（写侧 AtWorkflow.wfInFlight 同款）：在途取数复用同一 Promise，
// 防多消费方（首页轮询 / 聊天页活动轨）在长扫描期间叠加重复请求
let wfInFlight: Promise<WorkflowEvent[]> | null = null;

// 账号切换/登出：清工作流事件共享缓存 + 分诊 + 在飞槽（旧账号房间名/任务状态立即消失）
export function clearWorkflowEventCache(): void {
  wfEvGen++;
  wfCache = [];
  wfCacheAt = 0;
  wfInFlight = null;
  wfTriage = { scanFailed: false, failedRooms: 0, totalRooms: 0 };
}

// 共享缓存取数：15s 内复用（force 绕过缓存直取服务端 force 口）；
// 失败保旧值（Web 同口径——保留上一次快照，不因瞬时网络错清空列表）
export async function refreshWorkflowEvents(conn: AtConnection, force: boolean): Promise<WorkflowEvent[]> {
  const now: number = Date.now();
  if (!force && wfCacheAt > 0 && now - wfCacheAt < WF_TTL_MS) {
    return wfCache;
  }
  if (wfInFlight !== null) {
    return wfInFlight;
  }
  const gen: number = wfEvGen;
  const flight: Promise<WorkflowEvent[]> = (async (): Promise<WorkflowEvent[]> => {
    try {
      const out: WorkflowEvent[] = await fetchWorkflowEvents(conn, force);
      if (gen === wfEvGen) {
        wfCache = out;
        wfCacheAt = Date.now();
      }
      return out;
    } catch (e) {
      return gen === wfEvGen ? wfCache : [];
    } finally {
      if (gen === wfEvGen) {
        wfInFlight = null;
      }
    }
  })();
  wfInFlight = flight;
  return flight;
}

// GET /artifacts（Web 侧 30s 缓存）
export async function fetchArtifacts(conn: AtConnection, force: boolean): Promise<Artifact[]> {
  const path: string = force ? '/artifacts?force=true' : '/artifacts';
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: Artifact[] = [];
  const list: Object = data['items'];
  if (Array.isArray(list)) {
    for (const a of list as Object[]) {
      const ao: Record<string, Object> | null = objOf(a);
      if (ao !== null) {
        out.push({
          eventId: strOf(ao, 'event_id', ''),
          roomId: strOf(ao, 'room_id', ''),
          roomName: strOf(ao, 'room_name', ''),
          sender: strOf(ao, 'sender', ''),
          ts: numOf(ao, 'ts', 0),
          msgtype: strOf(ao, 'msgtype', ''),
          url: strOf(ao, 'url', ''),
          filename: strOf(ao, 'filename', ''),
          body: strOf(ao, 'body', ''),
          mimetype: strOf(ao, 'mimetype', ''),
          size: numOf(ao, 'size', 0)
        });
      }
    }
  }
  return out;
}

function parseSglangRank(o: Record<string, Object>): SglangRank {
  return {
    dpRank: numOf(o, 'dp_rank', 0),
    numRunningReqs: numOf(o, 'num_running_reqs', 0),
    numWaitingReqs: numOf(o, 'num_waiting_reqs', 0),
    numUsedTokens: numOf(o, 'num_used_tokens', 0),
    poolTotalTokens: numOf(o, 'pool_total_tokens', 0),
    tokenUsage: numOf(o, 'token_usage', 0),
    utilization: numOf(o, 'utilization', 0),
    cacheHitRate: numOf(o, 'cache_hit_rate', 0),
    genThroughput: numOf(o, 'gen_throughput', 0),
    maxRunningRequests: numOf(o, 'max_running_requests', 0),
    memWeightGb: numOf(o, 'mem_weight_gb', 0),
    memKvGb: numOf(o, 'mem_kv_gb', 0),
    memGraphGb: numOf(o, 'mem_graph_gb', 0)
  };
}

// GET /sglang/loads —— 不抛：404 → off（模块未启用）；传输/非 2xx → error
export async function fetchSglangLoads(conn: AtConnection): Promise<SglangLoadsResult> {
  const out: SglangLoadsResult = { off: false, error: '', loads: null };
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest('/sglang/loads', http.RequestMethod.GET, null, conn);
  } catch (e) {
    out.error = `${e}`;
    return out;
  }
  if (resp.responseCode === 404) {
    out.off = true;
    return out;
  }
  if (!okOf(resp)) {
    out.error = `HTTP ${resp.responseCode}`;
    return out;
  }
  try {
    const data: Record<string, Object> = jsonOf(resp);
    const loads: SglangLoads = {
      ok: boolOf(data, 'ok', false),
      timestamp: numOf(data, 'timestamp', 0),
      accelerator: strOf(data, 'accelerator', ''),
      numAccelerators: numOf(data, 'num_accelerators', 0),
      version: strOf(data, 'version', ''),
      ranks: []
    };
    const ranks: Object = data['ranks'];
    if (Array.isArray(ranks)) {
      for (const r of ranks as Object[]) {
        const ro: Record<string, Object> | null = objOf(r);
        if (ro !== null) {
          loads.ranks.push(parseSglangRank(ro));
        }
      }
    }
    out.loads = loads;
  } catch (e) {
    out.error = `${e}`;
  }
  return out;
}

// ==================== 纯函数 ====================

// 聊天时间：0/空 → ""，今天 → HH:mm，跨天 → MM-DD HH:mm（本地时间）
export function formatChatTime(ts: number): string {
  if (!ts) {
    return '';
  }
  const d: Date = new Date(ts);
  const now: Date = new Date();
  const hh: string = String(d.getHours()).padStart(2, '0');
  const mm: string = String(d.getMinutes()).padStart(2, '0');
  const sameDay: boolean =
    d.getFullYear() === now.getFullYear() && d.getMonth() === now.getMonth() && d.getDate() === now.getDate();
  if (sameDay) {
    return `${hh}:${mm}`;
  }
  return `${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')} ${hh}:${mm}`;
}

// 短时刻（HH:mm 24h）
export function formatTimeShort(ms: number): string {
  const d: Date = new Date(ms);
  return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
}

// MXID 短名：@alice:example.org → alice
export function senderShort(sender: string): string {
  const local: string = sender.split(':')[0];
  return (local.length > 0 ? local : sender).replace(/^@/, '');
}

// 预览媒体标记（Web lastBodyPreview 同款正则；$ 锚定=正文以扩展名结尾才算媒体）
const PREVIEW_MEDIA_IMG_RE: RegExp = /\.(png|jpe?g|gif|webp|heic|bmp|svg)$/i;
const PREVIEW_MEDIA_FILE_RE: RegExp =
  /\.(pdf|docx?|xlsx?|pptx?|zip|tar|gz|7z|rar|mp4|mov|mkv|avi|mp3|wav|m4a|csv|json|log|txt)$/i;

export interface RoomPreview {
  text: string;
  marker: string; // ''=文本 / 'img' / 'file'
}

// 最后消息预览（Web TeamOverview.lastBodyPreview 同款）：
// 连续空白压空格 → 空→'' → 图像/文件扩展名标记 → 72 字截断 + '…'
export function lastBodyPreview(body: string): RoomPreview {
  let text: string = (body || '').replace(/\s+/g, ' ').trim();
  if (text.length === 0) {
    return { text: '', marker: '' };
  }
  let marker: string = '';
  if (PREVIEW_MEDIA_IMG_RE.test(text)) {
    marker = 'img';
  } else if (PREVIEW_MEDIA_FILE_RE.test(text)) {
    marker = 'file';
  }
  if (text.length > 72) {
    text = `${text.slice(0, 72)}…`;
  }
  return { text, marker };
}

// ==================== 房间↔项目匹配（Web api.ts roomMatchesProject 同款三源） ====================
// ① ev.room_id 精确（matrix: 前缀归一化）；② 房间名/话题 `Project: <标题>`；
// ③ 房间名 `TASK:|TASK：<projectId>`（全/半角冒号）= ev.runId 精确相等。
// 本侧 TeamRoom 无 topic 字段，调用方传 ''（Web 调用方传 undefined，同义）。
function stripQuotes(s: string): string {
  return s.trim().replace(/^['"“”‘’\s]+|['"“”‘’\s]+$/g, '');
}

function normMatrixId(s: string): string {
  return s.trim().replace(/^matrix:/i, '');
}

export function roomMatchesProject(roomId: string, roomName: string, roomTopic: string, ev: WorkflowEvent): boolean {
  if (roomId.length === 0) {
    return false;
  }
  const src: string = normMatrixId(ev.roomId);
  if (src.length > 0 && src === normMatrixId(roomId)) {
    return true;
  }
  const title: string = ev.title.trim();
  const runId: string = ev.runId.trim();
  const vals: string[] = [roomName, roomTopic];
  for (const v of vals) {
    const s: string = stripQuotes(v);
    if (s.length === 0) {
      continue;
    }
    if (title.length > 0 && s === `Project: ${title}`.trim()) {
      return true;
    }
    const m: RegExpExecArray | null = /^TASK[:：]\s*(.+)$/.exec(s);
    if (m !== null) {
      const pid: string = stripQuotes(m[1]);
      if (pid.length > 0 && runId.length > 0 && pid === runId) {
        return true;
      }
    }
  }
  return false;
}

// 房间卡项目名（Web WorkbenchPage.roomProjectNames 同口径：rooms × events，
// title = ev.title||ev.runId，去重保序；无项目匹配的房间不出项=卡上不占行）
export function buildRoomProjectNames(rooms: TeamRoom[], events: WorkflowEvent[]): Record<string, string[]> {
  const out: Record<string, string[]> = {};
  for (const room of rooms) {
    for (const ev of events) {
      if (!roomMatchesProject(room.roomId, room.name, '', ev)) {
        continue;
      }
      let list: string[] | undefined = out[room.roomId];
      if (list === undefined) {
        list = [];
      }
      const title: string = ev.title.length > 0 ? ev.title : ev.runId;
      if (list.indexOf(title) < 0) {
        list.push(title);
      }
      out[room.roomId] = list;
    }
  }
  return out;
}

// 文件大小：0/空 → ""，<1KB → B，<1MB → KB，否则 MB（1 位小数）
export function formatSize(bytes: number): string {
  const n: number = bytes || 0;
  if (!n) {
    return '';
  }
  if (n < 1024) {
    return `${n}B`;
  }
  if (n < 1024 * 1024) {
    return `${(n / 1024).toFixed(1)}KB`;
  }
  return `${(n / 1024 / 1024).toFixed(1)}MB`;
}

// 工作流统计（首页卡）：running/blocked/done
export interface WorkflowStats {
  running: number;
  blocked: number;
  done: number;
  total: number;
}

export function workflowStats(events: WorkflowEvent[]): WorkflowStats {
  const out: WorkflowStats = { running: 0, blocked: 0, done: 0, total: events.length };
  for (const e of events) {
    const s: string = e.status.toLowerCase();
    if (s === 'running' || s === 'in_progress' || s === 'in-progress') {
      out.running += 1;
    } else if (s === 'blocked') {
      out.blocked += 1;
    } else if (s === 'completed' || s === 'done') {
      out.done += 1;
    }
  }
  return out;
}

// Worker 统计（首页卡）：领/工/审 + 团队数
export interface WorkerStats {
  leaders: number;
  workers: number;
  critics: number;
  teams: number;
}

export function workerStats(tree: WorkerTreeTeam[]): WorkerStats {
  const out: WorkerStats = { leaders: 0, workers: 0, critics: 0, teams: tree.length };
  for (const team of tree) {
    for (const w of team.workers) {
      if (w.role === 'leader') {
        out.leaders += 1;
      } else if (w.role === 'critic') {
        out.critics += 1;
      } else if (w.role === 'worker') {
        out.workers += 1;
      }
    }
  }
  return out;
}

// 审批文案解析：Severity / Tool 两行正则（Web 端同式），摘要压空白截 80
export interface ApprovalParsed {
  severity: string; // CRITICAL/HIGH/MEDIUM/LOW
  toolName: string;
  summary: string;
}

const SEVERITY_RE: RegExp = /Severity\s*[:：]\s*(?:🔴|🟡|🟢|🟠)?\s*([A-Za-z]+)/i;
const TOOL_RE: RegExp = /Tool\s*[:：]\s*`?([^`\n*]+?)`?[\s*]*(?:$|\n)/i;

export function parseApprovalBody(body: string): ApprovalParsed {
  let severity: string = 'MEDIUM';
  const sevMatch: RegExpMatchArray | null = body.match(SEVERITY_RE);
  if (sevMatch !== null && sevMatch.length > 1) {
    severity = sevMatch[1].toUpperCase();
  }
  let toolName: string = '';
  const toolMatch: RegExpMatchArray | null = body.match(TOOL_RE);
  if (toolMatch !== null && toolMatch.length > 1) {
    toolName = toolMatch[1].trim();
  }
  const summary: string = body.replace(/\*\*/g, '').replace(/\s+/g, ' ').trim();
  return { severity: severity, toolName: toolName, summary: summary.slice(0, 80) };
}
