/*
 * 工作流域 · 状态口径与时间助手
 * 状态归组/着色、看板分列/列色、DAG 节点配色、短 id/失败文案、
 * RFC3339→ms、项目活动时刻、HH:mm 时钟。
 */
import { t } from '../I18n';
import { getRooms } from '../AtLive';
import { TeamRoom } from '../AtData';
import { WorkflowCardItem } from './wfTypes';
// ==================== 状态口径（与 Web STATUS_COLOR / 看板分列 / 聊天卡同集合） ====================

const WF_COMPLETE: string[] = ['completed', 'success', 'done'];
const WF_ERROR: string[] = ['failed', 'error'];
const WF_CANCELLED: string[] = ['cancelled', 'canceled'];

/** 状态归组：pending / complete / cancelled / error / paused / running / other */
export function wfGroup(status: string): string {
  if (status.length === 0) {
    return 'pending';
  }
  const s: string = status.toLowerCase();
  if (WF_COMPLETE.includes(s)) {
    return 'complete';
  }
  if (WF_ERROR.includes(s)) {
    return 'error';
  }
  if (WF_CANCELLED.includes(s)) {
    return 'cancelled';
  }
  if (s === 'paused') {
    return 'paused';
  }
  if (s === 'in_progress' || s === 'running') {
    return 'running';
  }
  return 'other';
}

/** 状态色（卡片色标 / 步骤图标 / 徽章共用） */
export function wfStatusColor(group: string): string {
  if (group === 'complete') {
    return '#52c41a';
  }
  if (group === 'cancelled') {
    return '#cf1322';
  }
  if (group === 'error') {
    return '#ff4d4f';
  }
  if (group === 'pending') {
    return '#8c8c8c';
  }
  return '#722ed1';
}

/** 任务状态逐态色（Web WorkflowBoard STATUS_COLOR 同口径；与归组色 wfStatusColor 区分——
 * running 走蓝 #1677ff 而非紫，blocked 独立橙，merging 紫，未收录态灰 #999） */
export function wfTaskStatusColor(status: string): string {
  const s: string = status.toLowerCase();
  if (s === 'running' || s === 'in_progress' || s === 'in-progress') {
    return '#1677ff';
  }
  if (s === 'completed' || s === 'done' || s === 'success') {
    return '#52c41a';
  }
  if (s === 'failed' || s === 'error') {
    return '#ff4d4f';
  }
  if (s === 'blocked') {
    return '#fa8c16';
  }
  if (s === 'cancelled' || s === 'canceled') {
    return '#cf1322';
  }
  if (s === 'merging') {
    return '#722ed1';
  }
  return '#999999';
}

/** 步骤 / Worker 条目显示名（Web itemLabel 同口径：title > name > id，全缺省 = 空串） */
export function wfItemLabel(it: WorkflowCardItem): string {
  if (it.title !== undefined && it.title.length > 0) {
    return it.title;
  }
  if (it.name !== undefined && it.name.length > 0) {
    return it.name;
  }
  if (it.id !== undefined && it.id.length > 0) {
    return it.id;
  }
  return '';
}

// 看板 8 列（顺序即 Web 列序）
export const BOARD_COLUMNS: string[] = [
  'pending', 'assigned', 'in_progress', 'completed', 'failed', 'blocked', 'cancelled', 'unknown'
];

export function boardColumnOf(status: string): string {
  const s: string = status.toLowerCase();
  if (s === 'pending' || s === 'planned' || s.length === 0) {
    return 'pending';
  }
  if (s === 'delegated' || s === 'assigned') {
    return 'assigned';
  }
  if (s === 'in-progress' || s === 'in_progress' || s === 'submitted') {
    return 'in_progress';
  }
  if (s === 'completed') {
    return 'completed';
  }
  if (s === 'failed' || s === 'error') {
    return 'failed';
  }
  if (s === 'blocked' || s === 'revision') {
    return 'blocked';
  }
  if (s === 'cancelled' || s === 'canceled') {
    return 'cancelled';
  }
  return 'unknown';
}

export function boardColumnColor(col: string): string {
  if (col === 'assigned') {
    return '#1677ff';
  }
  if (col === 'in_progress') {
    return '#722ed1';
  }
  if (col === 'completed') {
    return '#52c41a';
  }
  if (col === 'failed') {
    return '#ff4d4f';
  }
  if (col === 'blocked') {
    return '#fa8c16';
  }
  if (col === 'cancelled') {
    return '#cf1322';
  }
  if (col === 'pending') {
    return '#64748b';
  }
  return '#8c8c8c';
}

// 节点状态终态口径（Web TERMINAL_NODE_STATUSES 逐字：completed/revision/blocked/cancelled 四归一态）。
// failed 不在终态内——失败任务可再取消（幂等收敛，服务端 409 兜底）。
const TERMINAL_NODE_STATUSES: string[] = ['completed', 'revision', 'blocked', 'cancelled'];

/** 节点状态是否终态（看板卡 × 入口 / 任务检查取消区的统一门） */
export function isTerminalNodeStatus(status: string): boolean {
  return TERMINAL_NODE_STATUSES.indexOf(status.toLowerCase()) >= 0;
}

/** 状态排序权重（Web status 排序：failed0 paused1 active2 planning3 completed4 unknown5） */
export function statusRank(status: string): number {
  const s: string = status.toLowerCase();
  if (s === 'failed' || s === 'error') {
    return 0;
  }
  if (s === 'paused') {
    return 1;
  }
  if (s === 'active') {
    return 2;
  }
  if (s === 'planning') {
    return 3;
  }
  if (s === 'completed') {
    return 4;
  }
  return 5;
}

/** 任务 id 短名（末段 "-" 之后，Web shortId 同口径） */
export function shortIdOf(id: string): string {
  const i: number = id.lastIndexOf('-');
  return i >= 0 ? id.substring(i + 1) : id;
}

// 失败原因 → 文案（WfProjectPage / WorkflowBoard 两处同文 private failText 收口）
export function failTextOf(reason: string): string {
  if (reason === 'auth') {
    return t($r('app.string.at_chat_wf_fail_auth'));
  }
  if (reason === 'not_deployed') {
    return t($r('app.string.at_chat_wf_fail_404'));
  }
  return t($r('app.string.at_chat_wf_fail_error'));
}

// DAG 节点配色（dagNodeColors 同值：浅底档 rgba）
export class DagNodeColor {
  fill: string = 'rgba(140,140,140,0.08)';
  stroke: string = '#8c8c8c';
}

export function dagNodeColor(status: string): DagNodeColor {
  const s: string = status.toLowerCase();
  const c: DagNodeColor = new DagNodeColor();
  if (s === 'assigned' || s === 'delegated' || s === 'planned') {
    c.fill = 'rgba(22,119,255,0.10)';
    c.stroke = '#1677ff';
  } else if (s === 'in_progress' || s === 'in-progress' || s === 'submitted' || s === 'running') {
    c.fill = 'rgba(114,46,209,0.10)';
    c.stroke = '#722ed1';
  } else if (s === 'revision') {
    c.fill = 'rgba(250,140,22,0.10)';
    c.stroke = '#fa8c16';
  } else if (s === 'completed' || s === 'done' || s === 'success') {
    c.fill = 'rgba(82,196,26,0.12)';
    c.stroke = '#52c41a';
  } else if (s === 'failed' || s === 'error') {
    c.fill = 'rgba(255,77,79,0.12)';
    c.stroke = '#ff4d4f';
  } else if (s === 'blocked') {
    c.fill = 'rgba(250,140,22,0.10)';
    c.stroke = '#fa8c16';
  } else if (s === 'cancelled' || s === 'canceled') {
    c.fill = 'rgba(207,19,34,0.10)';
    c.stroke = '#cf1322';
  } else if (s === 'pending' || s.length === 0) {
    c.fill = 'rgba(153,153,153,0.12)';
    c.stroke = '#999';
  }
  return c;
}

// ==================== 时间 ====================

/** RFC3339 / 数值时间戳 → ms（解析失败 0） */
export function isoToMs(s: string): number {
  if (s.length === 0) {
    return 0;
  }
  const n: number = Date.parse(s);
  if (!Number.isNaN(n)) {
    return n;
  }
  const num: number = Number(s);
  if (!Number.isNaN(num) && num > 1e9) {
    // unix 秒 / 毫秒
    return num > 1e12 ? num : num * 1000;
  }
  return 0;
}

/** project_id 内嵌日期（20YYYYMMDD）→ ms（0 = 无内嵌日期）。
 * 纯 projectId 派生，模块级缓存避免列表逐行逐帧重复正则与 Date 构造 */
const projectDateMsCache: Map<string, number> = new Map();

function projectEmbeddedDateMs(projectId: string): number {
  const hit: number | undefined = projectDateMsCache.get(projectId);
  if (hit !== undefined) {
    return hit;
  }
  let ts: number = 0;
  const m: RegExpMatchArray | null = projectId.match(/(20\d{6})/);
  if (m !== null) {
    const ymd: string = m[1];
    const y: number = Number(ymd.substring(0, 4));
    const mo: number = Number(ymd.substring(4, 6));
    const d: number = Number(ymd.substring(6, 8));
    if (mo >= 1 && mo <= 12 && d >= 1 && d <= 31) {
      const dt: number = new Date(y, mo - 1, d).getTime();
      if (!Number.isNaN(dt)) {
        ts = dt;
      }
    }
  }
  projectDateMsCache.set(projectId, ts);
  return ts;
}

/** 项目活动时刻（多源取大：真实字段 → 项目房间最后消息 → project_id 内嵌日期 → 0） */
export function projectActivityTs(realTs: number, roomId: string, projectId: string): number {
  let ts: number = realTs;
  if (roomId.length > 0) {
    const rooms: TeamRoom[] = getRooms();
    for (const r of rooms) {
      if (r.roomId === roomId) {
        if (r.lastTs > ts) {
          ts = r.lastTs;
        }
        break;
      }
    }
  }
  const embedded: number = projectEmbeddedDateMs(projectId);
  if (embedded > ts) {
    ts = embedded;
  }
  return ts;
}

/** ms → "HH:mm"（24 小时制，live 徽标用；ts 无效返回空串） */
export function wfClock(ts: number): string {
  if (ts <= 0) {
    return '';
  }
  const d: Date = new Date(ts);
  const hh: string = `${d.getHours()}`.padStart(2, '0');
  const mm: string = `${d.getMinutes()}`.padStart(2, '0');
  return `${hh}:${mm}`;
}
