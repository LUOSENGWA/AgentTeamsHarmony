/*
 * 本地插件 · /sync 长轮询引擎（SyncEngine）
 *
 * 1:1 移植插件 sync_watcher.py：常驻 /sync 长轮询循环（IM 式事件流，替代
 * 30s 轮询）。独立模式下插件后端不存在，SSE /events 由本引擎的进程内订阅
 * 取代——AtLive 订阅 broadcast 得到的事件载荷与插件 SSE 帧逐字段同形。
 *
 * 每轮语义（与插件 _run 逐条对齐）：
 *   - 每轮重读配置（loadConnection）；无 Matrix 身份 → 20s 慢循环等配置
 *   - 长轮询 query：timeout=30000（有 since）/ 0（首轮全量）+ 精简 filter
 *   - 多地址 failover：working 优先逐个尝试；<400 即标记 working 结束本轮；
 *     ≥400 记「token 失效确定性检测」（401 + Matrix auth errcode）换下一址
 *   - 全址失败：连续失败计数 +4 且已有 since → 重置游标自愈；
 *     token 已判死 → 180s 低频复核，否则 15s
 *   - 成功：清零计数/失效标记 → processPayload
 *
 * 事件检测（与插件同判据）：
 *   ① @提到我（m.mentions.user_ids 含我 或 正文 @localpart）→ 缓冲 + 广播
 *   ② agentteams.workflow 状态变化（项目级 + steps 任务级，旧态存在且不同才广播）
 *   ③ 工具审批请求（🛡️ Approval Required / ⏳ Waiting for approval）→ 缓冲 + 广播
 *   ④ 审批命令（/approval approve|deny / /approve）→ 移除未决项 + 广播 resolved
 *   ⑤ room_message 帧（触发元数据，内容源=前端收到后拉该房最新消息）
 *   ⑥ 房间列表增量 diff（新房间/改名/成员增减/未读/typing/leave）
 *   邀请：首轮=基线不通知（防存量邀请轰炸），之后每房只通知一次
 *   静音：account_data m.muted_room（首轮全量、增量 diff）→ 该房不产生通知
 *
 * 账号切换（login / 配置身份变更）必须走 syncRestart()——since 游标只对
 * 产生它的账号有效，旧账号游标打新账号会一直 401。
 */

import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Context } from '@kit.AbilityKit';
import { AtConnection, hasMatrixIdentity, loadConnection } from '../ConnectionStore';
import { storageAcctOf } from '../AccountScope';
import {
  DialResult,
  baseUrlOf,
  getCoreContext,
  headersForUrl,
  httpOnce,
  markWorking,
  orderedAddresses,
  quote,
  RequestRef,
  setMatrixAuthStatus,
  sleepMs
} from './AtLocalCore';
import { objOf, strOf, numOf } from '../JsonUtil';
import { kvGet, kvSet, kvDelete, messagesUpsert, MessageCacheRow } from '../db/AtCacheStore';
import { t, tf } from '../I18n';

// 精简 sync filter（插件 _SYNC_FILTER 原样：timeline 只收 m.room.message +
// m.room.member 最新 2 条 + m.muted_room account data；内容按需 /messages 拉）
const SYNC_FILTER_JSON: string =
  '{"presence":{"not_types":["*"]},"account_data":{"types":["m.muted_room"]},' +
  '"room":{"timeline":{"limit":2,"types":["m.room.message","m.room.member"]}}}';

const SYNC_READ_MS: number = 40000;        // 长轮询读超时（插件 client timeout=40s）
const SYNC_TIMEOUT_PARAM: string = '30000'; // 长轮询挂起时长
const NO_IDENTITY_SLEEP_MS: number = 20000; // 未登录慢循环
const FAIL_SLEEP_MS: number = 15000;       // 常规失败重试
const AUTH_INVALID_SLEEP_MS: number = 180000; // token 判死后低频复核
const RECENT_ID_CAP: number = 2000;
const BUFFER_CAP: number = 50;
const EID_CAP: number = 200;
const MAX_STATES: number = 500;
const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atSync';

// ── 载荷取值 helper（JSON.parse → Object，逐字段类型判定） ──

function sObj(v: Object | undefined): Record<string, Object> | null {
  if (v === undefined || v === null) {
    return null;
  }
  return objOf(v);
}

function sArr(v: Object | undefined): Object[] | null {
  if (v === undefined || v === null || !Array.isArray(v)) {
    return null;
  }
  return v as Object[];
}

// events 段（{"events": [...]} 形态取数组）
function sEvents(part: Object | undefined): Object[] {
  const o: Record<string, Object> | null = sObj(part);
  if (o === null) {
    return [];
  }
  const a: Object[] | null = sArr(o['events']);
  return a !== null ? a : [];
}

// ── 事件订阅（进程内 pub/sub，取代插件 SSE hub 的 asyncio.Queue 列表） ──

type SyncListener = (payload: Record<string, Object>) => void;

let listeners: SyncListener[] = [];

export function subscribeSync(cb: SyncListener): void {
  if (!listeners.includes(cb)) {
    listeners.push(cb);
  }
}

// 广播（同步调用全部订阅者；订阅者异常吞掉不阻塞引擎——插件 QueueFull 丢帧语义）
function broadcast(payload: Record<string, Object>): void {
  const snap: SyncListener[] = [];
  for (const l of listeners) {
    snap.push(l);
  }
  for (const cb of snap) {
    try {
      cb(payload);
    } catch (e) {
      // 慢/坏消费者不阻塞引擎
    }
  }
}

// ── 账号级状态（resetState 随账号切换重建） ──

let _since: string = '';
let _firstSyncDone: boolean = false;
let _consecutiveFailures: number = 0;
let _authInvalid: boolean = false;
// 事件去重（sync 重连可能重放）
let _recentIds: string[] = [];
// 逐房最新消息 ts（增量扫描探针，空闲期零额外请求）
let _roomLastTs: Record<string, number> = {};
// 项目级 / 任务级 workflow 状态记忆（首次见到只记录不广播）
let _projectStates: Record<string, string> = {};
let _taskStates: Record<string, string> = {};
// 已静音房间（m.muted_room 全量/增量合并）
let _mutedRooms: string[] = [];
// @我 实时缓冲（新→旧由 getMentionBuffer 反转）
let _mentionBuffer: MentionItem[] = [];
let _mentionEids: string[] = [];
// 工具审批未决缓冲
let _approvalBuffer: ApprovalItem[] = [];
let _approvalEids: string[] = [];
// 已通知邀请房间（每房一次；首轮建基线）
let _invitedRooms: string[] = [];
// 房间列表增量基线（room_id → {name, member_count}）
let _roomMeta: Record<string, RoomMetaBase> = {};

interface MentionItem {
  roomId: string;
  eventId: string;
  sender: string;
  body: string;
  ts: number;
}

export interface ApprovalItem {
  roomId: string;
  eventId: string;
  sender: string;
  body: string;
  ts: number;
  kind: string;
  approveCmd: string;
  denyCmd: string;
}

interface RoomMetaBase {
  name: string;
  memberCount: number;
}

export interface ApprovalParsed {
  kind: string;
  approveCmd: string;
  denyCmd: string;
}

// 最近 @我 事件（新→旧；插件 get_mention_buffer 语义）
export function getMentionBuffer(limit: number = 30): MentionItem[] {
  const items: MentionItem[] = [];
  for (let i = _mentionBuffer.length - 1; i >= 0 && items.length < Math.max(1, Math.min(limit, BUFFER_CAP)); i--) {
    items.push(_mentionBuffer[i]);
  }
  return items;
}

// 最近未决工具审批（新→旧；插件 get_approval_buffer 语义）
export function getApprovalBuffer(limit: number = 30): ApprovalItem[] {
  const items: ApprovalItem[] = [];
  for (let i = _approvalBuffer.length - 1; i >= 0 && items.length < Math.max(1, Math.min(limit, BUFFER_CAP)); i--) {
    items.push(_approvalBuffer[i]);
  }
  return items;
}

// 该房最近消息 ts（0=本进程未见活动；扫描侧按「有变化」保守处理）
export function roomLastTs(roomId: string): number {
  const v: number | undefined = _roomLastTs[roomId];
  return v !== undefined ? v : 0;
}

// 账号切换 → 丢弃旧账号的 sync 游标与账号级状态（插件 reset_state 原样）
function resetState(): void {
  _since = '';
  _firstSyncDone = false;
  _consecutiveFailures = 0;
  _authInvalid = false;
  _recentIds = [];
  // 逐房探针 / 工作流状态记忆 / 静音 / 邀请基线全部账号级：切账号必须清零，
  // 否则旧账号的 roomLastTs 会抑制新账号扫描、旧 workflow 状态会错发任务状态通知。
  _roomLastTs = {};
  _projectStates = {};
  _taskStates = {};
  _mutedRooms = [];
  _mentionBuffer = [];
  _roomMeta = {};
  _mentionEids = [];
  _approvalBuffer = [];
  _approvalEids = [];
  _invitedRooms = [];
}

// 账号/连接变更：废止旧循环（取消在途长轮询 + 代际号推进）+ 清账号级状态。
// 不主动启动新循环：登录/配置保存调用方随后走 syncRestart() 启动；登出态不空转。
export function syncResetForAccountChange(reason: string = ''): void {
  void reason;
  if (syncReqRef.cancel !== null) {
    try {
      syncReqRef.cancel();
    } catch (e) {
      // 已完成的请求重复取消是 no-op
    }
  }
  loopGen++;
  resetState();
}

// ── 审批识别纯函数（插件 parse_approval_request 族；AtLocalLive 扫描复用） ──

// 识别 Worker 审批请求消息；非审批请求 → null
export function parseApprovalRequest(body: string): ApprovalParsed | null {
  if (body.indexOf('\u{1F6E1}\u{FE0F}') >= 0 && body.indexOf('Approval Required') >= 0) {
    const p: ApprovalParsed = { kind: 'approval', approveCmd: '/approval approve', denyCmd: '/approval deny' };
    return p;
  }
  if (body.indexOf('\u23F3') >= 0 && body.indexOf('Waiting for approval') >= 0) {
    const p: ApprovalParsed = { kind: 'legacy', approveCmd: '/approve', denyCmd: '拒绝' };
    return p;
  }
  return null;
}

// 剥掉审批命令的 @Worker 前缀（插件卡路径命令带 @worker 前缀，历史命令可能是裸命令）
function approvalCommandBody(body: string): string {
  let b: string = (body || '').trim();
  if (b.charAt(0) === '@' && b.indexOf(' ') >= 0) {
    b = b.substring(b.indexOf(' ') + 1).trim();
  }
  return b;
}

// 人类发出的审批命令消息（审批解决信号）
export function isApprovalCommand(body: string): boolean {
  const b: string = approvalCommandBody(body);
  return b.startsWith('/approval approve') || b.startsWith('/approval deny') || b.startsWith('/approve');
}

// ── 状态文案（通知 body 用；插件 _STATUS_LABEL 原样） ──
// 值改 i18n 键，通知时惰性解析（避免模块加载期 initI18n 前 t() 返回空串的窗口）

function statusLabel(status: string): string {
  if (status === 'pending' || status === 'planned') {
    return t($r('app.string.at_sync_status_todo'));
  }
  if (status === 'assigned' || status === 'delegated') {
    return t($r('app.string.at_sync_status_dispatched'));
  }
  if (status === 'in_progress' || status === 'in-progress') {
    return t($r('app.string.at_sync_status_in_progress'));
  }
  if (status === 'submitted') {
    return t($r('app.string.at_sync_status_submitted'));
  }
  if (status === 'completed' || status === 'done' || status === 'success') {
    return t($r('app.string.at_sync_status_done'));
  }
  if (status === 'failed' || status === 'error') {
    return t($r('app.string.at_sync_status_failed'));
  }
  if (status === 'blocked') {
    return t($r('app.string.at_sync_status_blocked'));
  }
  if (status === 'cancelled') {
    return t($r('app.string.at_sync_status_cancelled'));
  }
  if (status === 'revision') {
    return t($r('app.string.at_sync_status_revision'));
  }
  return status.length > 0 ? status : t($r('app.string.at_upgrade_status_unknown'));
}

// MXID 本地名（@user:server → user）
function mxidLocal(mxid: string): string {
  const head: string = mxid.split(':')[0];
  return head.replace(/^@+/, '');
}

// 「{local}：{body 单行截 100}」（@我 / 审批 / 邀请通知共用）
function mentionBody(sender: string, body: string): string {
  const local: string = mxidLocal(sender);
  return `${local}：${(body || '').trim().replace(/\n/g, ' ').slice(0, 100)}`;
}

// 容量控制：超限清最早一半（近似 LRU，插件 _remember 原样）
function rememberPut(d: Record<string, string>, key: string, value: string): Record<string, string> {
  let out: Record<string, string> = d;
  if (Object.keys(d).length >= MAX_STATES) {
    const keys: string[] = Object.keys(d);
    out = {};
    for (let i = Math.floor(keys.length / 2); i < keys.length; i++) {
      out[keys[i]] = d[keys[i]];
    }
  }
  out[key] = value;
  return out;
}

function isMuted(roomId: string): boolean {
  return _mutedRooms.indexOf(roomId) >= 0;
}

// 外部查询出口（会话列表长按菜单「免打扰」现状读取）
export function isRoomMuted(roomId: string): boolean {
  return isMuted(roomId);
}

// ── 通知构造（只广播；系统通知/弹窗由 AtLive 消费侧统一负责） ──

function notifyMention(sender: string, body: string, roomId: string, eventId: string, ts: number): void {
  if (isMuted(roomId)) {
    return;
  }
  if (eventId.length > 0 && _mentionEids.indexOf(eventId) < 0) {
    const item: MentionItem = {
      roomId: roomId,
      eventId: eventId,
      sender: sender,
      body: (body || '').slice(0, 200),
      ts: ts
    };
    _mentionBuffer.push(item);
    while (_mentionBuffer.length > BUFFER_CAP) {
      _mentionBuffer.shift();
    }
    _mentionEids.push(eventId);
    while (_mentionEids.length > EID_CAP) {
      _mentionEids.shift();
    }
  }
  const payload: Record<string, Object> = {
    'type': 'mention',
    'room_id': roomId,
    'sender': sender,
    'body': mentionBody(sender, body)
  };
  broadcast(payload);
}

function notifyApproval(kind: string, approveCmd: string, denyCmd: string,
  sender: string, body: string, roomId: string, eventId: string, ts: number): void {
  if (isMuted(roomId)) {
    return;
  }
  // 缓冲与广播同属「新审批」一单元：event_id 已登记（sync 重放）则两者都不做；
  // 载荷带 event_id，供消费端弹前 pending 校验（Web 侧双保险②）
  const fresh: boolean = eventId.length === 0 || _approvalEids.indexOf(eventId) < 0;
  if (eventId.length > 0 && _approvalEids.indexOf(eventId) < 0) {
    const item: ApprovalItem = {
      roomId: roomId,
      eventId: eventId,
      sender: sender,
      body: (body || '').slice(0, 200),
      ts: ts,
      kind: kind,
      approveCmd: approveCmd,
      denyCmd: denyCmd
    };
    _approvalBuffer.push(item);
    while (_approvalBuffer.length > BUFFER_CAP) {
      _approvalBuffer.shift();
    }
    _approvalEids.push(eventId);
    while (_approvalEids.length > EID_CAP) {
      _approvalEids.shift();
    }
  }
  if (fresh) {
    const payload: Record<string, Object> = {
      'type': 'approval_request',
      'room_id': roomId,
      'event_id': eventId,
      'sender': sender,
      'body': mentionBody(sender, body),
      'kind': kind,
      'approve_cmd': approveCmd,
      'deny_cmd': denyCmd,
      'ts': ts
    };
    broadcast(payload);
  }
}

// 审批已解决（该房出现 /approval 命令）：优先按 reply 链精确匹配删未决项，
// 否则删最早一条；广播 resolved（插件 _resolve_approval，宿主桥传导独立模式无）
function resolveApproval(roomId: string, replyTo: string, threadRoot: string): void {
  let removedIdx: number = -1;
  const targets: string[] = [];
  if (replyTo.length > 0) {
    targets.push(replyTo);
  }
  if (threadRoot.length > 0) {
    targets.push(threadRoot);
  }
  if (targets.length > 0) {
    for (let i = 0; i < _approvalBuffer.length; i++) {
      const it: ApprovalItem = _approvalBuffer[i];
      if (it.roomId === roomId && it.eventId.length > 0 && targets.indexOf(it.eventId) >= 0) {
        removedIdx = i;
        break;
      }
    }
  }
  if (removedIdx < 0) {
    for (let i = 0; i < _approvalBuffer.length; i++) {
      if (_approvalBuffer[i].roomId === roomId) {
        removedIdx = i;
        break;
      }
    }
  }
  if (removedIdx >= 0) {
    const removed: ApprovalItem = _approvalBuffer[removedIdx];
    _approvalBuffer.splice(removedIdx, 1);
    const ei: number = _approvalEids.indexOf(removed.eventId);
    if (ei >= 0) {
      _approvalEids.splice(ei, 1);
    }
  }
  const payload: Record<string, Object> = { 'type': 'approval_resolved', 'room_id': roomId };
  broadcast(payload);
}

function notifyInvite(roomId: string, name: string, inviter: string, ts: number): void {
  if (isMuted(roomId)) {
    return;
  }
  const local: string = inviter.length > 0 ? mxidLocal(inviter) : '';
  const payload: Record<string, Object> = {
    'type': 'invite',
    'room_id': roomId,
    'name': name,
    'inviter': inviter,
    'inviter_text': tf($r('app.string.at_sync_invite_template'),
      local.length > 0 ? local : t($r('app.string.at_sync_invite_unknown_user')), name),
    'ts': ts
  };
  broadcast(payload);
}

function notifyTaskStatus(kind: string, title: string, oldStatus: string,
  newStatus: string, roomId: string, project: string): void {
  if (isMuted(roomId)) {
    return;
  }
  const body: string = `${title}：${statusLabel(oldStatus)} → ${statusLabel(newStatus)}（${project}）`;
  const payload: Record<string, Object> = {
    'type': 'task_status',
    'kind': kind,
    'room_id': roomId,
    'title': title,
    'old_status': oldStatus,
    'new_status': newStatus,
    'project': project,
    'body': body
  };
  broadcast(payload);
}

// 跟踪 agentteams.workflow 状态（项目级 + steps 任务级；旧态存在且不同才广播）
function trackWorkflow(wf: Record<string, Object>, roomId: string): void {
  let runId: string = strOf(wf, 'runId', '');
  if (runId.length === 0) {
    runId = strOf(wf, 'run_id', '');
  }
  let project: string = strOf(wf, 'title', '');
  if (project.length === 0) {
    project = strOf(wf, 'name', '');
  }
  if (project.length === 0) {
    project = runId.length > 0 ? runId : t($r('app.string.at_local_unnamed_task'));
  }
  const projectStatus: string = strOf(wf, 'status', '');

  if (runId.length > 0 && projectStatus.length > 0) {
    const prev: string | undefined = _projectStates[runId];
    if (prev !== undefined && prev !== projectStatus) {
      notifyTaskStatus('project', project, prev, projectStatus, roomId, project);
    }
    _projectStates = rememberPut(_projectStates, runId, projectStatus);
  }

  const steps: Object[] | null = sArr(wf['steps']);
  if (steps === null) {
    return;
  }
  for (const stepRaw of steps) {
    const step: Record<string, Object> | null = sObj(stepRaw);
    if (step === null) {
      continue;
    }
    let stepId: string = strOf(step, 'id', '');
    if (stepId.length === 0) {
      stepId = strOf(step, 'name', '');
    }
    let stepTitle: string = strOf(step, 'name', '');
    if (stepTitle.length === 0) {
      stepTitle = strOf(step, 'title', '');
    }
    if (stepTitle.length === 0) {
      stepTitle = stepId.length > 0 ? stepId : t($r('app.string.at_task_title'));
    }
    const stepStatus: string = strOf(step, 'status', '');
    if (stepId.length === 0 || stepStatus.length === 0) {
      continue;
    }
    const key: string = `${runId}:${stepId}`;
    const prev: string | undefined = _taskStates[key];
    if (prev !== undefined && prev !== stepStatus) {
      notifyTaskStatus('task', stepTitle, prev, stepStatus, roomId, project);
    }
    _taskStates = rememberPut(_taskStates, key, stepStatus);
  }
}

// ── 房间列表增量 diff（插件 build_room_list_diff 原样；_roomMeta 基线除外） ──

interface RoomListDiff {
  items: Record<string, Object>[];
  left: string[];
}

function buildRoomListDiff(payload: Record<string, Object>, baseline: boolean): RoomListDiff {
  const items: Record<string, Object>[] = [];
  const left: string[] = [];
  const roomsObj: Record<string, Object> | null = sObj(payload['rooms']);
  const join: Record<string, Object> | null = roomsObj !== null ? sObj(roomsObj['join']) : null;
  if (join !== null) {
    for (const rid of Object.keys(join)) {
      const rdata: Record<string, Object> | null = sObj(join[rid]);
      if (rdata === null) {
        continue;
      }
      const stateArr: Object[] = sEvents(rdata['state']);
      const tlArr: Object[] = sEvents(rdata['timeline']);
      const ephemeralArr: Object[] = sEvents(rdata['ephemeral']);
      const meta: RoomMetaBase | undefined = _roomMeta[rid];
      if (meta === undefined) {
        // 新房间：建基线（name/member_count）；基线轮不产 diff（首载走全量 /teams/sync）
        let nm: string = '';
        let mc: number = 0;
        for (const sevRaw of stateArr) {
          const sev: Record<string, Object> | null = sObj(sevRaw);
          if (sev === null) {
            continue;
          }
          const st: string = strOf(sev, 'type', '');
          const sc: Record<string, Object> | null = sObj(sev['content']);
          if (st === 'm.room.name') {
            nm = sc !== null ? strOf(sc, 'name', '') : '';
          } else if (st === 'm.room.member' && sc !== null && strOf(sc, 'membership', '') === 'join') {
            mc++;
          }
        }
        const mb: RoomMetaBase = { name: nm, memberCount: mc };
        _roomMeta[rid] = mb;
        if (baseline) {
          continue;
        }
        const item: Record<string, Object> = {
          'room_id': rid,
          'new': true,
          'name': nm,
          'member_count': mc
        };
        let lastTs: number = 0;
        let lastSender: string = '';
        let lastBody: string = '';
        for (const evRaw of tlArr) {
          const ev: Record<string, Object> | null = sObj(evRaw);
          if (ev === null) {
            continue;
          }
          const ts: number = numOf(ev, 'origin_server_ts', 0);
          if (ts > lastTs) {
            lastTs = ts;
          }
          if (strOf(ev, 'type', '') === 'm.room.message') {
            lastSender = strOf(ev, 'sender', '');
            const ec: Record<string, Object> | null = sObj(ev['content']);
            if (ec !== null) {
              lastBody = strOf(ec, 'body', '').slice(0, 120);
            }
          }
        }
        if (lastTs > 0) {
          item['last_ts'] = lastTs;
        }
        if (lastSender.length > 0) {
          item['last_sender'] = lastSender;
        }
        if (lastBody.length > 0) {
          item['last_body'] = lastBody;
        }
        items.push(item);
        continue;
      }
      // 已有房间：收集变更（无变更不广播）
      const item: Record<string, Object> = { 'room_id': rid };
      let changed: boolean = false;
      const colls: Object[][] = [stateArr, tlArr];
      for (const coll of colls) {
        for (const evRaw of coll) {
          const ev: Record<string, Object> | null = sObj(evRaw);
          if (ev === null) {
            continue;
          }
          const st: string = strOf(ev, 'type', '');
          const ec: Record<string, Object> | null = sObj(ev['content']);
          if (st === 'm.room.name') {
            const nn: string = ec !== null ? strOf(ec, 'name', '') : '';
            if (nn !== meta.name) {
              meta.name = nn;
              item['name'] = nn;
              changed = true;
            }
          } else if (st === 'm.room.member') {
            const mship: string = ec !== null ? strOf(ec, 'membership', '') : '';
            if (mship === 'join') {
              meta.memberCount++;
              item['member_count'] = meta.memberCount;
              changed = true;
            } else if (mship === 'leave' || mship === 'kick' || mship === 'ban') {
              meta.memberCount = Math.max(0, meta.memberCount - 1);
              item['member_count'] = meta.memberCount;
              changed = true;
            }
          }
        }
      }
      // 最后活动 = 本批 timeline 最大 ts（增量 /sync 只含新事件，单调前进）
      let lastTs: number = 0;
      for (const evRaw of tlArr) {
        const ev: Record<string, Object> | null = sObj(evRaw);
        if (ev === null) {
          continue;
        }
        const ts: number = numOf(ev, 'origin_server_ts', 0);
        if (ts > lastTs) {
          lastTs = ts;
        }
        if (strOf(ev, 'type', '') === 'm.room.message') {
          item['last_sender'] = strOf(ev, 'sender', '');
          const ec: Record<string, Object> | null = sObj(ev['content']);
          if (ec !== null && sObj(ec['m.new_content']) === null) {
            item['last_body'] = strOf(ec, 'body', '').slice(0, 120);
          }
        }
      }
      if (lastTs > 0) {
        item['last_ts'] = lastTs;
        changed = true;
      }
      // 未读（sync 增量对有新事件的房间带 unread_notifications）
      const un: Record<string, Object> | null = sObj(rdata['unread_notifications']);
      if (un !== null) {
        if (un['notification_count'] !== undefined) {
          item['unread'] = numOf(un, 'notification_count', 0);
          changed = true;
        }
        if (un['highlight_count'] !== undefined) {
          item['unread_highlight'] = numOf(un, 'highlight_count', 0);
          changed = true;
        }
      }
      // typing（ephemeral；驱动群卡蓝灯）
      for (const evRaw of ephemeralArr) {
        const ev: Record<string, Object> | null = sObj(evRaw);
        if (ev === null || strOf(ev, 'type', '') !== 'm.typing') {
          continue;
        }
        const ec: Record<string, Object> | null = sObj(ev['content']);
        const uidRaw: Object[] | null = ec !== null ? sArr(ec['user_ids']) : null;
        const arr: string[] = [];
        if (uidRaw !== null) {
          for (const u of uidRaw) {
            if (typeof u === 'string') {
              arr.push(u as string);
            }
          }
        }
        item['typing'] = arr;
        changed = true;
      }
      if (changed) {
        items.push(item);
      }
    }
  }
  // leave 段 → 房间列表移除
  const leave: Record<string, Object> | null = roomsObj !== null ? sObj(roomsObj['leave']) : null;
  if (leave !== null) {
    for (const lrid of Object.keys(leave)) {
      if (_roomMeta[lrid] !== undefined) {
        const next: Record<string, RoomMetaBase> = {};
        for (const k of Object.keys(_roomMeta)) {
          if (k !== lrid) {
            next[k] = _roomMeta[k];
          }
        }
        _roomMeta = next;
        left.push(lrid);
      }
    }
  }
  const out: RoomListDiff = { items: items, left: left };
  return out;
}

// ── 一轮 payload 处理（插件 _run 循环体后半段原样） ──

// me = Matrix 身份（sender 比对 / @我）；storeAcct = 存储作用域（serverKey:mxid，消息落库归属）
function processPayload(payload: Record<string, Object>, me: string, storeAcct: string): void {
  // 游标前进
  const nb: string = strOf(payload, 'next_batch', '');
  _since = nb.length > 0 ? nb : _since;

  // m.muted_room 增量合并（首轮=全量、增量=diff；muted:false=取消静音）
  const adEvents: Object[] = sEvents(payload['account_data']);
  for (const evRaw of adEvents) {
    const ev: Record<string, Object> | null = sObj(evRaw);
    if (ev === null || strOf(ev, 'type', '') !== 'm.muted_room') {
      continue;
    }
    const c: Record<string, Object> | null = sObj(ev['content']);
    if (c === null) {
      continue;
    }
    const rid: string = strOf(c, 'room_id', '');
    if (rid.length === 0) {
      continue;
    }
    if (c['muted'] === true) {
      if (_mutedRooms.indexOf(rid) < 0) {
        _mutedRooms.push(rid);
      }
    } else {
      const i: number = _mutedRooms.indexOf(rid);
      if (i >= 0) {
        _mutedRooms.splice(i, 1);
      }
    }
  }

  const roomsObj: Record<string, Object> | null = sObj(payload['rooms']);
  const invite: Record<string, Object> | null = roomsObj !== null ? sObj(roomsObj['invite']) : null;
  const baseline: boolean = !_firstSyncDone;
  if (baseline) {
    // 首轮邀请只建基线不通知（防插件启动把存量邀请轰炸成 toast）
    if (invite !== null) {
      for (const rid of Object.keys(invite)) {
        if (_invitedRooms.indexOf(rid) < 0) {
          _invitedRooms.push(rid);
        }
      }
    }
    _firstSyncDone = true;
  }

  // 新房间邀请（每房只通知一次，重连/重放不重复）
  if (invite !== null) {
    for (const rid of Object.keys(invite)) {
      if (_invitedRooms.indexOf(rid) >= 0) {
        continue;
      }
      _invitedRooms.push(rid);
      const invData: Record<string, Object> | null = sObj(invite[rid]);
      let invName: string = '';
      let inviter: string = '';
      let inviterTs: number = 0;
      const stateArr: Object[] = invData !== null ? sEvents(invData['invite_state']) : [];
      for (const evRaw of stateArr) {
        const ev: Record<string, Object> | null = sObj(evRaw);
        if (ev === null) {
          continue;
        }
        const et: string = strOf(ev, 'type', '');
        const ct: Record<string, Object> | null = sObj(ev['content']);
        if (et === 'm.room.name') {
          invName = (ct !== null ? strOf(ct, 'name', '') : '').trim();
        } else if (et === 'm.room.member' && ct !== null && strOf(ct, 'membership', '') === 'invite') {
          inviter = strOf(ev, 'sender', '');
          inviterTs = numOf(ev, 'origin_server_ts', 0);
        }
      }
      notifyInvite(rid, invName.length > 0 ? invName : rid, inviter, inviterTs);
    }
  }

  // 房间列表增量 diff → 广播
  const diff: RoomListDiff = buildRoomListDiff(payload, baseline);
  if (diff.items.length > 0 || diff.left.length > 0) {
    const payloadOut: Record<string, Object> = {
      'type': 'room_list_update',
      'rooms': diff.items,
      'left': diff.left
    };
    broadcast(payloadOut);
  }

  // 逐房 timeline 事件（聚合 → 循环后按房批量落库）
  const tlRows: Map<string, MessageCacheRow[]> = new Map<string, MessageCacheRow[]>();
  const join: Record<string, Object> | null = roomsObj !== null ? sObj(roomsObj['join']) : null;
  if (join !== null) {
    for (const roomId of Object.keys(join)) {
      const roomData: Record<string, Object> | null = sObj(join[roomId]);
      if (roomData === null) {
        continue;
      }
      const tlArr: Object[] = sEvents(roomData['timeline']);
      for (const evRaw of tlArr) {
        const ev: Record<string, Object> | null = sObj(evRaw);
        if (ev === null || strOf(ev, 'type', '') !== 'm.room.message') {
          continue;
        }
        const eid: string = strOf(ev, 'event_id', '');
        if (eid.length > 0 && _recentIds.indexOf(eid) >= 0) {
          continue;
        }
        if (eid.length > 0) {
          _recentIds.push(eid);
          while (_recentIds.length > RECENT_ID_CAP) {
            _recentIds.shift();
          }
        }
        const sender: string = strOf(ev, 'sender', '');
        const content: Record<string, Object> | null = sObj(ev['content']);
        if (content === null) {
          continue;
        }
        // 该房最新消息 ts（增量扫描探针）
        const ts: number = numOf(ev, 'origin_server_ts', 0);
        if (ts > 0 && ts > roomLastTs(roomId)) {
          _roomLastTs[roomId] = ts;
        }
        // 落库（双通道 upsert①）：全量收（含自己消息 / 基线轮 / 编辑事件），
        // 与下方广播抑制门无关；event_id 主键幂等，重放同事件无害
        if (eid.length > 0) {
          const row: MessageCacheRow = {
            eventId: eid,
            sender: sender,
            ts: ts,
            body: strOf(content, 'body', ''),
            kind: 'message',
            raw: JSON.stringify(ev)
          };
          const prev: MessageCacheRow[] | undefined = tlRows.get(roomId);
          if (prev === undefined) {
            tlRows.set(roomId, [row]);
          } else {
            prev.push(row);
          }
        }
        const edited: boolean = sObj(content['m.new_content']) !== null;
        // 房间消息帧（排除：基线轮 / 编辑 / 自己的消息）
        if (!baseline && sender.length > 0 && sender !== me && !edited) {
          const eventOut: Record<string, Object> = {
            'event_id': eid,
            'sender': sender,
            'ts': ts,
            'body': strOf(content, 'body', '').slice(0, 500),
            'msgtype': strOf(content, 'msgtype', ''),
            'relates_to': content['m.relates_to']
          };
          const frame: Record<string, Object> = {
            'type': 'room_message',
            'room_id': roomId,
            'event_id': eid,
            'sender': sender,
            'ts': ts,
            'event': eventOut
          };
          broadcast(frame);
        }
        // 任务状态变化（基线轮跳过——旧事件只产噪音）
        if (!baseline) {
          let wf: Record<string, Object> | null = sObj(content['agentteams.workflow']);
          const nc: Record<string, Object> | null = sObj(content['m.new_content']);
          if (nc !== null) {
            const wf2: Record<string, Object> | null = sObj(nc['agentteams.workflow']);
            if (wf2 !== null) {
              wf = wf2;
            }
          }
          if (wf !== null) {
            trackWorkflow(wf, roomId);
          }
        }
        // 工具审批请求 / 审批命令（编辑消息不算新请求/新命令）
        const body0: string = strOf(content, 'body', '');
        if (!edited) {
          // 基线轮抑制：首轮 sync 重放的近期审批消息不通知（与邀请/@我基线门同构；
          // Web 侧双保险①：首批历史只登记不弹）
          if (!baseline && sender.length > 0 && sender !== me) {
            const ap: ApprovalParsed | null = parseApprovalRequest(body0);
            if (ap !== null) {
              notifyApproval(ap.kind, ap.approveCmd, ap.denyCmd, sender, body0, roomId, eid, ts);
              continue;
            }
          }
          if (isApprovalCommand(body0)) {
            const relates: Record<string, Object> | null = sObj(content['m.relates_to']);
            let replyTo: string = '';
            let threadRoot: string = '';
            if (relates !== null) {
              threadRoot = strOf(relates, 'event_id', '');
              const inReply: Record<string, Object> | null = sObj(relates['m.in_reply_to']);
              if (inReply !== null) {
                replyTo = strOf(inReply, 'event_id', '');
              }
            }
            resolveApproval(roomId, replyTo, threadRoot);
            continue;
          }
        }
        // @提到我（基线轮抑制——旧 @ 记录不通知）
        if (baseline || sender.length === 0 || sender === me) {
          continue;
        }
        const mentions: Record<string, Object> | null = sObj(content['m.mentions']);
        const userIds: string[] = [];
        if (mentions !== null) {
          const raw: Object[] | null = sArr(mentions['user_ids']);
          if (raw !== null) {
            for (const u of raw) {
              if (typeof u === 'string') {
                userIds.push(u as string);
              }
            }
          }
        }
        const body: string = strOf(content, 'body', '');
        const localpart: string = mxidLocal(me);
        if (userIds.indexOf(me) >= 0 || body.indexOf(`@${localpart}`) >= 0) {
          notifyMention(sender, body, roomId, eid, ts);
        }
      }
    }
  }
  // 按房 flush（fire-and-forget：落库失败不影响广播语义；下一通道 /messages 拉取兜底）
  tlRows.forEach((rows: MessageCacheRow[], rid: string): void => {
    if (rows.length > 0) {
      void messagesUpsert(storeAcct, rid, rows);
    }
  });
}

// ── token 失效确定性检测（插件 is_auth_invalid_401 原样） ──

const AUTH_INVALID_ERRCODES: string[] = ['M_UNKNOWN_TOKEN', 'M_MISSING_TOKEN', 'M_FORBIDDEN'];

function isAuthInvalid401(statusCode: number, body: string): boolean {
  if (statusCode !== 401) {
    return false;
  }
  let parsed: Record<string, Object> | null = null;
  try {
    parsed = objOf(JSON.parse(body));
  } catch (e) {
    return false; // 非 JSON = 网关门/截断，不判 token 死
  }
  if (parsed === null) {
    return false;
  }
  const errcode: string = strOf(parsed, 'errcode', '');
  return AUTH_INVALID_ERRCODES.indexOf(errcode) >= 0;
}

// ── 循环控制（代际号使 restart/stop 可中断旧循环；被废止的循环自动交接） ──

let loopGen: number = 0;
let aliveGen: number = -1;
let stopRequested: boolean = false;

// 启动（幂等：已有活循环不重复起）
export function syncStart(): void {
  if (aliveGen >= 0) {
    return;
  }
  stopRequested = false;
  loopGen++;
  const gen: number = loopGen;
  aliveGen = gen;
  void runLoop(gen);
}

// 停止（退后台 / 断开连接；不自动交接）
export function syncStop(): void {
  stopRequested = true;
  loopGen++;
}

// 在途 sync 长轮询请求取消槽（重启时立即作废旧长轮询，对齐插件 task.cancel()）
const syncReqRef: RequestRef = { cancel: null };

// 账号切换重启（login / 配置身份变更）：废止旧循环 + 重置游标与账号级状态
export function syncRestart(reason: string = ''): void {
  void reason;
  if (syncReqRef.cancel !== null) {
    try {
      // 置位 atls 取消位（C 侧轮询粒度 ≤200ms）取消在途长轮询
      syncReqRef.cancel();
    } catch (e) {
      // 已完成的请求重复取消是 no-op，不影响交接
    }
  }
  loopGen++;
  resetState();
  if (aliveGen < 0) {
    syncStart();
  }
  // 活循环存在时：其在下一检查点退出，runLoop 收尾处自动交接新代
}

async function runLoop(gen: number): Promise<void> {
  try {
    while (gen === loopGen) {
      await oneRound(gen);
    }
  } finally {
    if (aliveGen === gen) {
      aliveGen = -1;
      // 被 restart 废止（非主动停止）→ 立即交接新代，重启不留空窗
      if (gen < loopGen && !stopRequested) {
        syncStart();
      }
    }
  }
}

// 一轮：重读配置 → 长轮询 failover → 成功处理 / 失败退避
async function oneRound(gen: number): Promise<void> {
  const ctx: Context | null = getCoreContext();
  if (ctx === null) {
    await sleepMs(NO_IDENTITY_SLEEP_MS);
    return;
  }
  let c: AtConnection | null = null;
  try {
    c = await loadConnection(ctx);
  } catch (e) {
    c = null; // 瞬时读失败 → 按未配置慢循环等待（不杀循环；读恢复即自愈）
  }
  if (gen !== loopGen) {
    return;
  }
  if (c === null || !hasMatrixIdentity(c) || c.matrixHomeservers.length === 0) {
    // 未配置/未登录：等配置页填写
    await sleepMs(NO_IDENTITY_SLEEP_MS);
    return;
  }
  // 与插件一致：access_token/user_id 读配置后 strip（sync_watcher 读配置即 strip）
  const token: string = c.matrix.accessToken.trim();
  const me: string = c.matrix.userId.trim();
  // 存储作用域（serverKey:mxid）：matrix_since 游标按 server+account 隔离
  const storeAcct: string = storageAcctOf(c);

  // 首启读回：内存游标空但本地 DB 留有本账号上次游标 → 直接增量轮
  // （跳过冷启动全量 dump；读失败静默 = 按存量全量首轮降级）
  if (_since.length === 0 && storeAcct.length > 0) {
    try {
      const saved: string = await kvGet(`matrix_since:${storeAcct}`);
      if (saved.length > 0) {
        _since = saved;
      }
    } catch (e) {
      // 读失败 = 未命中（保持全量首轮）
    }
  }

  // 长轮询 query（timeout=30000 有 since / 0 首轮全量 + 精简 filter）
  let qs: string = `timeout=${_since.length > 0 ? SYNC_TIMEOUT_PARAM : '0'}&filter=${quote(SYNC_FILTER_JSON, '')}`;
  if (_since.length > 0) {
    qs = `since=${quote(_since, '')}&${qs}`;
  }

  let synced: boolean = false;
  let payload: Record<string, Object> | null = null;
  for (const a of orderedAddresses(c, 'matrix')) {
    if (gen !== loopGen) {
      return; // 拨号前检代：restart 取消在途请求后不再浪费下一地址的长轮询
    }
    const url: string = `${baseUrlOf(a)}/_matrix/client/v3/sync?${qs}`;
    const h: Record<string, string> = headersForUrl(a.url, c);
    if (h['Authorization'] === undefined && token.length > 0) {
      h['Authorization'] = `Bearer ${token}`;
    }
    let resp: DialResult;
    try {
      resp = await httpOnce({
        url: url,
        method: http.RequestMethod.GET,
        body: null,
        rawBody: null,
        contentType: null,
        headers: h,
        // 插件 GatedAsyncClient 标量 40.0s 同时覆盖建连与读取（超时映射规则：connectMs = readMs）
        connectMs: SYNC_READ_MS,
        readMs: SYNC_READ_MS,
        binary: false,
        reqRef: syncReqRef
      });
    } catch (e) {
      // 网络抖动换下一地址
      continue;
    }
    if (gen !== loopGen) {
      return;
    }
    if (resp.code >= 400) {
      // 该地址拒绝（token 失效/服务异常）→ 换下一个
      if (isAuthInvalid401(resp.code, resp.text)) {
        // 标记判死 → 本地址耗尽后走 180s 低频复核（与插件 backoff 口径一致）
        _authInvalid = true;
        setMatrixAuthStatus('invalid');
      }
      continue;
    }
    try {
      payload = objOf(JSON.parse(resp.text));
    } catch (e) {
      continue;
    }
    markWorking('matrix', a.url);
    synced = true;
    break;
  }

  if (gen !== loopGen) {
    return;
  }
  if (!synced || payload === null) {
    // 自愈：连续失败达到阈值且已有游标 → 重置游标重建基线
    _consecutiveFailures++;
    if (_consecutiveFailures >= 4 && _since.length > 0) {
      resetState();
      // 本地游标同零：不清则下轮首启读回会把废游标复活
      void kvDelete(`matrix_since:${storeAcct}`);
    }
    // token 已判死 → 低频复核（等用户重登；login→restart 清标记并立即重建）
    await sleepMs(_authInvalid ? AUTH_INVALID_SLEEP_MS : FAIL_SLEEP_MS);
    return;
  }
  // 复核成功（配置被修复/换账号）→ 失效标记清零
  _authInvalid = false;
  setMatrixAuthStatus('valid');
  _consecutiveFailures = 0;
  const cursorBefore: string = _since;
  try {
    processPayload(payload, me, storeAcct);
  } catch (e) {
    // 畸形载荷不得击穿循环（异常逃逸 = 引擎永久停摆、无看门狗）：
    // 游标回滚到本批之前，下轮重放——各通知路径均有 eventId 去重（_mentionEids /
    // _approvalEids / _recentIds / _roomMeta 基线 / _invitedRooms），重放幂等
    _since = cursorBefore;
    hilog.error(LOG_DOMAIN, LOG_TAG, 'processPayload 异常回滚游标: %{public}s', (e as Error).message);
  }
  // 成功后持久化游标（try/catch 之外：回滚路径写入的恰是 cursorBefore = 上次成功值，
  // kv 天然保持「最后一次成功游标」语义，无需单独清理）
  void kvSet(`matrix_since:${storeAcct}`, _since);
}
