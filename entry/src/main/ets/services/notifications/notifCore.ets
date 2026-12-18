/*
 * 通知中心 · 纯数据逻辑。
 *
 * 零 ArkUI、零 i18n（文案/颜色见 notifText.ets）；只做「数据 → 行键/缓存/过滤/行模型」：
 *   - 行键 apprKeyOf / mentionKeyOf（判重 / 已读同口径）；
 *   - 首屏缓存 InboxCache 的 JSON 往返（kv 键 inbox:{acct}）与已读键数组（inbox_read:{acct}）；
 *   - 分类索引 catIndexOf、搜索匹配 matchAnyOf、五分区 + 待处理三源池的过滤派生；
 *   - 三源待办池 → 行模型 computePendingRowsOf（mergePendingSources 合并 + attention 原项反查）；
 *   - 弱网缓存标记 showCacheStampOf、工作流状态桶 wfStateBucket、已答时间 fmtFullTimeOf。
 *
 * 行为保持（与旧页 NotificationCenterPage 同名方法逐条等价）：
 *   - 缓存载荷 attention 字段缺省容忍：旧缓存（无 attention）按空数组/未部署重建；
 *   - 行键回退口径与旧页一致（审批 eventId||roomId；@我 eventId||`roomId-ts`）；
 *   - 搜索空查询 = 不过滤；字段为空串不参与匹配（大小写不敏感）。
 * 注意：inbox/inbox_read 的 kv 键仍由页面壳按 storageAcctOf(conn) 拼装（账号作用域约束），
 * 本模块只负责载荷解析/序列化，不接触存储。
 */
import { InviteRoom, RoomApproval, RoomMention, WorkflowEvent, senderShort } from '../AtData';
import {
  AttentionAnsweredRecord,
  AttentionItem,
  attentionRowKeyOf,
  parseAttentionItem,
  attentionItemToPayload
} from '../AtAttention';
import {
  PendingItem,
  getPendingItems,
  getPendingResolutions,
  mergePendingSources,
  pendingTallyOf
} from '../AtPending';
import { objOf, arrOf, strOf, numOf, boolOf } from '../JsonUtil';

// 分类过滤键（标题栏分段器；'all' = 堆叠全分区）
export const CAT_ALL: string = 'all';
export const CAT_ATT: string = 'attention';
export const CAT_APPR: string = 'appr';
export const CAT_INVITES: string = 'invites';
export const CAT_WF: string = 'wf';
export const CAT_MENTIONS: string = 'mentions';

// 分段器顺序（catIndex 按此映射）
export const CATS: string[] = [CAT_ALL, CAT_ATT, CAT_APPR, CAT_INVITES, CAT_WF, CAT_MENTIONS];

// 缓存载荷（kv 表 inbox:{acct}；JSON 往返按 Record 逐字段重建，ArkTS 无 Object 直赋）。
// attention 字段缺省容忍：旧缓存载荷（无 attention）按空数组/未部署重建，不废整份缓存
export interface InboxCache {
  ts: number;
  mentions: RoomMention[];
  approvals: RoomApproval[];
  workflows: WorkflowEvent[];
  attention: AttentionItem[];
  attentionDeployed: boolean;
}

// 待决策行模型（三源池项 + attention 原项反查：回答对话框仍消费 AttentionItem 全字段）
export interface PendingRowModel {
  pool: PendingItem;
  attention: AttentionItem | null;
}

// 行键派生（判重/已读同口径）
export function apprKeyOf(a: RoomApproval): string {
  return a.eventId.length > 0 ? a.eventId : a.roomId;
}

export function mentionKeyOf(m: RoomMention): string {
  return m.eventId.length > 0 ? m.eventId : `${m.roomId}-${m.ts}`;
}

// 缓存时间戳 → HH:mm（「已缓存」标记）
export function hhmmOf(ts: number): string {
  const d: Date = new Date(ts);
  const h: number = d.getHours();
  const m: number = d.getMinutes();
  return `${h < 10 ? '0' + h : h}:${m < 10 ? '0' + m : m}`;
}

// kv JSON → InboxCache（解析失败/缺字段 → null，调用方回落空态）
export function parseInboxCache(raw: string): InboxCache | null {
  if (raw.length === 0) {
    return null;
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (e) {
    return null;
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  if (rec === null) {
    return null;
  }
  const mentions: RoomMention[] = [];
  for (const item of arrOf(rec, 'mentions')) {
    const o: Record<string, Object> | null = objOf(item);
    if (o === null) {
      continue;
    }
    mentions.push({
      roomId: strOf(o, 'roomId', ''),
      roomName: strOf(o, 'roomName', ''),
      eventId: strOf(o, 'eventId', ''),
      sender: strOf(o, 'sender', ''),
      body: strOf(o, 'body', ''),
      ts: numOf(o, 'ts', 0)
    });
  }
  const approvals: RoomApproval[] = [];
  for (const item of arrOf(rec, 'approvals')) {
    const o: Record<string, Object> | null = objOf(item);
    if (o === null) {
      continue;
    }
    approvals.push({
      roomId: strOf(o, 'roomId', ''),
      roomName: strOf(o, 'roomName', ''),
      eventId: strOf(o, 'eventId', ''),
      sender: strOf(o, 'sender', ''),
      body: strOf(o, 'body', ''),
      ts: numOf(o, 'ts', 0),
      kind: strOf(o, 'kind', ''),
      approveCmd: strOf(o, 'approveCmd', ''),
      denyCmd: strOf(o, 'denyCmd', '')
    });
  }
  const workflows: WorkflowEvent[] = [];
  for (const item of arrOf(rec, 'workflows')) {
    const o: Record<string, Object> | null = objOf(item);
    if (o === null) {
      continue;
    }
    workflows.push({
      runId: strOf(o, 'runId', ''),
      title: strOf(o, 'title', ''),
      status: strOf(o, 'status', ''),
      summary: strOf(o, 'summary', ''),
      roomName: strOf(o, 'roomName', ''),
      roomId: strOf(o, 'roomId', ''),
      ts: numOf(o, 'ts', 0)
    });
  }
  const attention: AttentionItem[] = [];
  for (const item of arrOf(rec, 'attention')) {
    const o: Record<string, Object> | null = objOf(item);
    if (o === null) {
      continue;
    }
    attention.push(parseAttentionItem(o));
  }
  const cache: InboxCache = {
    ts: numOf(rec, 'ts', 0),
    mentions: mentions,
    approvals: approvals,
    workflows: workflows,
    attention: attention,
    attentionDeployed: boolOf(rec, 'attention_deployed', false)
  };
  return cache;
}

export function buildInboxCachePayload(ts: number, mentions: RoomMention[],
  approvals: RoomApproval[], workflows: WorkflowEvent[], attention: AttentionItem[],
  attentionDeployed: boolean): string {
  const mArr: Object[] = [];
  for (const m of mentions) {
    const o: Record<string, Object> = {
      'roomId': m.roomId,
      'roomName': m.roomName,
      'eventId': m.eventId,
      'sender': m.sender,
      'body': m.body,
      'ts': m.ts
    };
    mArr.push(o);
  }
  const aArr: Object[] = [];
  for (const a of approvals) {
    const o: Record<string, Object> = {
      'roomId': a.roomId,
      'roomName': a.roomName,
      'eventId': a.eventId,
      'sender': a.sender,
      'body': a.body,
      'ts': a.ts,
      'kind': a.kind,
      'approveCmd': a.approveCmd,
      'denyCmd': a.denyCmd
    };
    aArr.push(o);
  }
  const wArr: Object[] = [];
  for (const w of workflows) {
    const o: Record<string, Object> = {
      'runId': w.runId,
      'title': w.title,
      'status': w.status,
      'summary': w.summary,
      'roomName': w.roomName,
      'roomId': w.roomId,
      'ts': w.ts
    };
    wArr.push(o);
  }
  const atArr: Object[] = [];
  for (const it of attention) {
    atArr.push(attentionItemToPayload(it));
  }
  const payload: Record<string, Object> = {
    'ts': ts,
    'mentions': mArr,
    'approvals': aArr,
    'workflows': wArr,
    'attention': atArr,
    'attention_deployed': attentionDeployed
  };
  return JSON.stringify(payload);
}

export function parseReadKeys(raw: string): string[] {
  if (raw.length === 0) {
    return [];
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (e) {
    return [];
  }
  if (!Array.isArray(parsed)) {
    return [];
  }
  const out: string[] = [];
  for (const item of parsed as Object[]) {
    if (typeof item === 'string') {
      out.push(item as string);
    }
  }
  return out;
}

// 分段器选中索引（category → CATS 下标；未收录恒 0）
export function catIndexOf(category: string): number {
  const i: number = CATS.indexOf(category);
  return i >= 0 ? i : 0;
}

// 任务进展前 5（源已 ts 降序）
export function topWorkflowsOf(workflows: WorkflowEvent[]): WorkflowEvent[] {
  return workflows.slice(0, 5);
}

// 工作流状态桶（与首页统计卡 workflowStats 同口径：running 族 / blocked / 完成族）
export function wfStateBucket(st: string): number {
  const s: string = st.toLowerCase();
  if (s === 'running' || s === 'in_progress' || s === 'in-progress') {
    return 0;
  }
  if (s === 'blocked') {
    return 1;
  }
  if (s === 'completed' || s === 'done') {
    return 2;
  }
  return 3;
}

// 弱网缓存标记：本次刷新失败且首屏数据来自缓存
export function showCacheStampOf(cacheTs: number, mentionsError: string, approvalsError: string,
  attentionError: string): boolean {
  return cacheTs > 0 && (mentionsError.length > 0 || approvalsError.length > 0 ||
    attentionError.length > 0);
}

// 已答历史时间（插件 fmtTime 逐字口径：YYYY-MM-DD HH:mm:ss；解析失败回原值）
export function fmtFullTimeOf(iso: string): string {
  if (iso.length === 0) {
    return '';
  }
  const ts: number = Date.parse(iso);
  if (isNaN(ts)) {
    return iso;
  }
  const d: Date = new Date(ts);
  const p2 = (n: number): string => n < 10 ? `0${n}` : `${n}`;
  return `${d.getFullYear()}-${p2(d.getMonth() + 1)}-${p2(d.getDate())} ` +
    `${p2(d.getHours())}:${p2(d.getMinutes())}:${p2(d.getSeconds())}`;
}

// ---------- 搜索（本地即时过滤，空查询 = 不过滤） ----------

export function matchAnyOf(query: string, fields: string[]): boolean {
  const q: string = query.trim().toLowerCase();
  if (q.length === 0) {
    return true;
  }
  for (const f of fields) {
    if (f.length > 0 && f.toLowerCase().indexOf(q) >= 0) {
      return true;
    }
  }
  return false;
}

// 三源池 → 行模型：按 source 分三组经 mergePendingSources 合并
// （同 id 去重 + attention 规范源吞同 taskId 同 kind 影子 + createdAt 升序）
export function computePendingRowsOf(attention: AttentionItem[]): PendingRowModel[] {
  const attn: PendingItem[] = [];
  const ints: PendingItem[] = [];
  const mts: PendingItem[] = [];
  for (const p of getPendingItems()) {
    if (p.source === 'attention') {
      attn.push(p);
    } else if (p.source === 'interrupt') {
      ints.push(p);
    } else {
      mts.push(p);
    }
  }
  const merged: PendingItem[] = mergePendingSources(attn, ints, mts);
  const rows: PendingRowModel[] = [];
  for (const p of merged) {
    const row: PendingRowModel = {
      pool: p,
      attention: p.source === 'attention' ? attentionOfPoolOf(attention, p.id) : null
    };
    rows.push(row);
  }
  return rows;
}

// 池 attention 项 → 本页 attention 原项（行键 = 去重键 attentionRowKeyOf）
export function attentionOfPoolOf(attention: AttentionItem[], id: string): AttentionItem | null {
  for (const it of attention) {
    if (attentionRowKeyOf(it) === id) {
      return it;
    }
  }
  return null;
}

// 三源池行 + 搜索过滤（各源字段口径随源）
export function pendingRowsVisibleOf(rows: PendingRowModel[], query: string): PendingRowModel[] {
  const out: PendingRowModel[] = [];
  for (const row of rows) {
    const a: AttentionItem | null = row.attention;
    const p: PendingItem = row.pool;
    const fields: string[] = a !== null
      ? [a.taskTitle, a.worker, a.taskId, a.question]
      : (p.source === 'room_message'
        ? [p.projectTitle, p.roomId, p.sender, p.question]
        : [p.taskTitle, p.projectTitle, p.projectId, p.question]);
    if (matchAnyOf(query, fields)) {
      out.push(row);
    }
  }
  return out;
}

// 待决策计数 = 三源 tally（与首页角标、系统通知 fresh 检测同源；
// total = 未 resolved 的 intervention/approval/interrupt + mention distinct roomId）
export function pendingTallyTotalOf(): number {
  return pendingTallyOf(getPendingItems(), getPendingResolutions()).total;
}

// 已答段 = answered_history（与插件 AttentionHistoryList 同源；搜索按 taskId/answer/basis）
export function answeredVisibleOf(records: AttentionAnsweredRecord[], query: string): AttentionAnsweredRecord[] {
  const out: AttentionAnsweredRecord[] = [];
  for (const rec of records) {
    if (matchAnyOf(query, [rec.taskId, rec.answer, rec.basis])) {
      out.push(rec);
    }
  }
  return out;
}

export function invitesVisibleOf(invites: InviteRoom[], query: string): InviteRoom[] {
  const out: InviteRoom[] = [];
  for (const inv of invites) {
    if (matchAnyOf(query, [inv.name, inv.roomId])) {
      out.push(inv);
    }
  }
  return out;
}

export function approvalsVisibleOf(approvals: RoomApproval[], query: string): RoomApproval[] {
  const out: RoomApproval[] = [];
  for (const a of approvals) {
    if (matchAnyOf(query, [a.roomName, a.roomId, senderShort(a.sender), a.body])) {
      out.push(a);
    }
  }
  return out;
}

export function workflowsVisibleOf(workflows: WorkflowEvent[], query: string): WorkflowEvent[] {
  const out: WorkflowEvent[] = [];
  for (const ev of topWorkflowsOf(workflows)) {
    if (matchAnyOf(query, [ev.title, ev.runId, ev.roomName, ev.summary])) {
      out.push(ev);
    }
  }
  return out;
}

export function mentionsVisibleOf(mentions: RoomMention[], query: string): RoomMention[] {
  const out: RoomMention[] = [];
  for (const m of mentions) {
    if (matchAnyOf(query, [m.roomName, m.roomId, senderShort(m.sender), m.body])) {
      out.push(m);
    }
  }
  return out;
}
