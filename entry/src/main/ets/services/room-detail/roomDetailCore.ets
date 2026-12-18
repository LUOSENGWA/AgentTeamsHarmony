/*
 * 房间详情页 · 纯逻辑。
 *
 * 零 ArkUI、零 i18n（文案见 roomDetailText.ets）；只做「状态 → 派生值」：
 *   - 房间信息派生：成员 power 角色（roomInfo 未取到 → member）、加入规则/创建者取值、
 *     退房确认房间名（有显示名用名，无名回退 roomId）；
 *   - 成员：首个非我成员显示名（与面板同款目标推导：本房 worker 组无数据源 → 首个非我成员 →
 *     房间名）、成员详情卡的条目（成员列表同源派生）；
 *   - 重命名弹窗：权限警告由 text 层给，这里给禁用判定（保存中/警告/空名）与弹窗宽；
 *   - 房内搜索命中分流：栈下一层是同房聊天页 → 'jump'（面板消费 ROOM_JUMP_EVENT 后本页 pop），
 *     否则 'push'（pop 后开 chatroom 页由 jumpEventId 自行定位）；
 *   - 任务条：活动项目 runId 匹配（fetchWorkflowProjects 结果 → activityProjectFor；仅非终态匹配）、
 *     签名 `${state}|${mode}|${runId}` 去重变更判定；
 *   - 房间列表命中（AtLive 缓存 → 名称/成员表）与页高变化量（>0 且相对差 >0.5vp 才写）。
 *
 * 行为保持（与旧页 RoomDetailPage 同名方法/表达式逐条等价）：
 *   - memberRole 默认 'member'；topic 空回退文案由 text 层给；
 *   - 成员条目派生与 memberListFor 同源（key 序 + senderShortName 短名 + isSelf）；
 *   - 搜索分流：only 栈下一层为 chatroom 且其 roomId 严格等于本房 → jump；
 *   - 任务条：非终态活动项目才给 runId（终态/无匹配 = 无入口）；sig 不变不写 @State；
 *   - 重命名禁用：saving || warning 非空 || trim 后空；弹窗宽 min(屏宽-48, 360)，pageW 未测回退 '92%'。
 *
 * 约束：开放弹窗栅栏（openCustomDialog/openMembers 等 + SheetGate + moduleDialogOptions +
 * closeCustomDialog）、CONN_STORE_EVENT/ATLIVE_ROOMS_EVENT/ATWORKER_SESSION_EVENT 监听、
 * 任务轮询 AtPoller、导航与状态写入均留在页面壳；凭据/脱敏走数据层（loadConnectionSafe /
 * AtChat 直拨），本模块不接触 token/凭据/存储。
 */
import {
  RoomInfo,
  RoomPowerInfo,
  senderShortName
} from '../AtChat';
import { TeamRoom } from '../AtData';
import { WorkflowEvent, activityProjectFor } from '../AtWorkflow';

// 成员行的 power level 角色（roomInfo 未取到 → member；spawn 角色是另一体系）
export function roomMemberRoleOf(info: RoomInfo | null, mxid: string): string {
  if (info === null) {
    return 'member';
  }
  for (const m of info.members) {
    if (m.userId === mxid) {
      return m.role;
    }
  }
  return 'member';
}

// 加入规则（roomInfo 未取到 → ''）
export function roomJoinRuleOf(info: RoomInfo | null): string {
  return info !== null ? info.joinRule : '';
}

// 创建者（roomInfo 未取到 → ''）
export function roomCreatorOf(info: RoomInfo | null): string {
  return info !== null ? info.creator : '';
}

// 退出确认框的房间名（有显示名用名，无名回退 roomId；与插件同口径）
export function roomLeaveLabelOf(roomName: string, roomId: string): string {
  return roomName.length > 0 ? roomName : roomId;
}

// 与面板同款目标推导：本房 worker（非我）→ 首个非我成员 → 房间名
// （原「本房 worker 组优先」无数据源恒空 → 直接按首个非我成员推导，行为与清理前一致）
export function roomFirstOtherLabelOf(members: Record<string, Object>, userId: string,
  roomName: string): string {
  for (const mxidKey of Object.keys(members)) {
    if (mxidKey !== userId) {
      return senderShortName(mxidKey, members);
    }
  }
  return roomName.length > 0 ? roomName : '';
}

// 重命名确定禁用：保存中 / 权限警告非空 / 空名（trim 后）
export function roomRenameDisabledOf(saving: boolean, warning: string, text: string): boolean {
  return saving || warning.length > 0 || text.trim().length === 0;
}

// 紧凑重命名弹窗宽：min(屏宽-48, 360)；首帧 pageW 未测量回退 '92%'
export function roomRenameDialogWidthOf(pageW: number): number | string {
  return pageW > 0 ? Math.min(pageW - 48, 360) : '92%';
}

// 房内搜索命中分流判定：栈下一层（belowIdx）为 chatroom 且其 roomId 严格等于本房 → 'jump'，否则 'push'
export function roomSearchJumpModeOf(names: string[], belowIdx: number, belowRoomId: string,
  roomId: string): string {
  if (belowIdx >= 0 && belowIdx < names.length && names[belowIdx] === 'chatroom'
    && belowRoomId === roomId) {
    return 'jump';
  }
  return 'push';
}

// 任务条：活动项目 runId（fetchWorkflowProjects apiOk 时取 activityProjectFor；仅非终态匹配给 runId）
export function roomTaskRunIdOf(apiOk: boolean, roomId: string, roomName: string,
  events: WorkflowEvent[]): string {
  if (!apiOk) {
    return '';
  }
  const proj: WorkflowEvent | null = activityProjectFor(roomId, roomName, '', events);
  return proj !== null ? proj.runId : '';
}

// 任务条签名：`${state}|${mode}|${runId}`（state/mode 恒空）
export function roomTaskSigOf(state: string, mode: string, runId: string): string {
  return `${state}|${mode}|${runId}`;
}

// 任务条签名是否变化（不变则不写 @State，防无谓重渲）
export function roomTaskSigChangedOf(prevSig: string, nextSig: string): boolean {
  return nextSig !== prevSig;
}

// 房间列表命中（AtLive 缓存；按 roomId 顺序首个命中）
export function roomMetaHitOf(rooms: TeamRoom[], roomId: string): TeamRoom | null {
  for (const r of rooms) {
    if (r.roomId === roomId) {
      return r;
    }
  }
  return null;
}

// 房间列表无命中且当前名称为空 → 需要回退占位名
export function roomMetaNeedsFallbackNameOf(roomName: string): boolean {
  return roomName.length === 0;
}

// 页高变化量（onPageArea）：raw 高度 >0 且与当前 pageH 差 >0.5 才采用（非 number 调用方传 0）
export function roomPageHeightNextOf(rawHeight: number, pageH: number): number {
  if (rawHeight > 0 && Math.abs(rawHeight - pageH) > 0.5) {
    return rawHeight;
  }
  return pageH;
}
