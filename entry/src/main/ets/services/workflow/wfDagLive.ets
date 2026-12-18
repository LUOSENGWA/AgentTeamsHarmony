/*
 * 工作流域 · 聊天卡 live overlay + 房间↔项目匹配
 * 原 DAG 构建与分层布局 buildWorkflowDag 及仅其消费的 6 个 DAG_* 常量已随
 * 死代码清理删除（全仓无调用；拓扑布局由 WfPanelsTopo.buildTopoDagLayered 取代）。
 * 本文件保留：聊天卡 live overlay、房间↔项目匹配（活动轨 / 房间卡项目名共用正源）。
 */
import { WorkflowCardItem, WorkflowEvent } from './wfTypes';

// ==================== 聊天卡 live overlay（正源 15s 轮询 → 卡片逐字段回退快照） ====================

export class WfLiveOverlay {
  status: string = '';
  title: string = '';
  ts: number = 0;
  steps: WorkflowCardItem[] = [];
  subagents: WorkflowCardItem[] = [];
}

/** 正源 WorkflowEvent → 卡片 overlay（steps 优先 nodes；subagents 去重） */
export function liveOverlayFromEvent(ev: WorkflowEvent): WfLiveOverlay {
  const ov: WfLiveOverlay = new WfLiveOverlay();
  ov.status = ev.status;
  ov.title = ev.title;
  ov.ts = ev.ts;
  if (ev.nodes.length > 0) {
    for (const n of ev.nodes) {
      const it: WorkflowCardItem = {};
      it.id = n.id;
      if (n.name.length > 0) {
        it.name = n.name;
      }
      if (n.status.length > 0) {
        it.status = n.status;
      }
      ov.steps.push(it);
    }
  } else {
    ov.steps = ev.steps;
  }
  const seen: string[] = [];
  for (const n of ev.nodes) {
    if (n.subagent.length > 0 && !seen.includes(n.subagent)) {
      seen.push(n.subagent);
      const it: WorkflowCardItem = {};
      it.id = n.subagent;
      it.name = n.subagent;
      ov.subagents.push(it);
    }
  }
  if (ov.subagents.length === 0) {
    ov.subagents = ev.subagents;
  }
  return ov;
}

// ==================== 房间↔项目匹配（活动轨 / 房间卡项目名共用正源） ====================

/** 项目（workflow run）终态判据（Web isTerminalRun 同口径） */
export function isTerminalRunStatus(status: string): boolean {
  const s: string = status.toLowerCase();
  return s === 'completed' || s === 'done' || s === 'cancelled' || s === 'canceled';
}

/** 项目↔房间关联三源判据（Web roomMatchesProject 1:1 移植，任一命中即关联）：
 * ① source_room_id 严格匹配（matrix: 前缀归一后比较）——Controller 透传的
 *    meta.source_room_id 只是「发起房间」，与项目群 room_id 严格相等恒 miss 时
 *    靠②③兜底；
 * ② 旧约定项目房：房间名/话题 = `Project: <项目名>`（引号容错）；
 * ③ 新约定任务房：房间名 = `TASK：<projectId>`（全/半角冒号容错）→ 与
 *    runId（= project_id）精确相等——房间名内嵌项目 ID，直连正源。 */
export function roomMatchesProject(roomId: string, roomName: string, roomTopic: string, ev: WorkflowEvent): boolean {
  if (roomId.length === 0) {
    return false;
  }
  const norm: (s: string) => string = (s: string): string => s.trim().replace(/^matrix:/i, '');
  const stripQ: (s: string) => string = (s: string): string =>
    s.trim().replace(/^['"“”‘’\s]+|['"“”‘’\s]+$/g, '');
  const src: string = ev.roomId.trim();
  if (src.length > 0 && norm(src) === norm(roomId)) {
    return true;
  }
  const title: string = ev.title.trim();
  const runId: string = ev.runId.trim();
  const values: string[] = [roomName, roomTopic];
  for (const v of values) {
    const s: string = stripQ(v);
    if (s.length === 0) {
      continue;
    }
    if (title.length > 0 && s === `Project: ${title}`.trim()) {
      return true;
    }
    // 前缀判定（等价 Web /^TASK[:：]\s*(.+)$/：冒号后任意空白，余串非空）
    if (s.startsWith('TASK:') || s.startsWith('TASK：')) {
      const pid: string = stripQ(s.slice(5).trim());
      if (pid.length > 0 && runId.length > 0 && pid === runId) {
        return true;
      }
    }
  }
  return false;
}

/** 当前房间 → 匹配的项目（首个命中为准；终态 → null，活动轨不渲染。
 * Web roomProjectByRoom 取首命中 + 组件侧 isTerminalRun 门 的同式收口） */
export function activityProjectFor(roomId: string, roomName: string, roomTopic: string, events: WorkflowEvent[]): WorkflowEvent | null {
  if (roomId.length === 0) {
    return null;
  }
  for (const ev of events) {
    if (roomMatchesProject(roomId, roomName, roomTopic, ev)) {
      return isTerminalRunStatus(ev.status) ? null : ev;
    }
  }
  return null;
}
