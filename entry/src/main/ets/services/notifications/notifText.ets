/*
 * 通知中心 · 文案与展示派生。
 *
 * 只做「值 → 文案 / 颜色 Resource」：时间格式、邀请 meta、工作流状态副标题与状态色、
 * 待处理 / 已答 kind 标签（文案 + 四件套颜色）、聚合卡标题。
 *
 * 行为保持（与旧页 NotificationCenterPage 同名方法逐条等价）：
 *   - 工作流状态桶沿用 notifCore.wfStateBucket（running 族 / blocked / 完成族 / 其他）；
 *   - 已答历史 KIND_META：approval 橙 / decision 蓝 / escalation 红 / other 中性；
 *   - 待处理 PendingPanel：intervention 橙 / approval 蓝 / interrupt 火山红 / @你 紫；
 *   - 聚合卡标题 = question || (attention ? taskId : projectId||taskId) || 「待处理项」。
 */
import { t } from '../I18n';
import {
  InviteRoom,
  RoomApproval,
  RoomMention,
  WorkflowEvent,
  formatChatTime,
  senderShort
} from '../AtData';
import { PendingItem } from '../AtPending';
import { wfStateBucket } from './notifCore';

export function mTimeOf(m: RoomMention): string {
  return formatChatTime(m.ts * 1000);
}

export function aTimeOf(a: RoomApproval): string {
  return formatChatTime(a.ts * 1000);
}

export function inviteMetaOf(inv: InviteRoom): string {
  const who: string = inv.inviter.length > 0 ? senderShort(inv.inviter) : '—';
  let s: string = `${t($r('app.string.at_inbox_inviter'))}${who}`;
  if (inv.inviterTs > 0) {
    s += ` · ${formatChatTime(inv.inviterTs)}`;
  }
  return s;
}

export function wfStateColorOf(st: string): ResourceColor {
  const b: number = wfStateBucket(st);
  if (b === 0) {
    return $r('app.color.stat_running');
  }
  if (b === 1) {
    return $r('app.color.status_warning');
  }
  if (b === 2) {
    return $r('app.color.status_success');
  }
  return $r('app.color.text_tertiary');
}

export function wfStateSubOf(ev: WorkflowEvent): string {
  const b: number = wfStateBucket(ev.status);
  const label: string = b === 0 ? t($r('app.string.at_home_stat_running'))
    : (b === 1 ? t($r('app.string.at_home_stat_blocked'))
      : (b === 2 ? t($r('app.string.at_home_stat_done')) : ''));
  if (ev.roomName.length === 0) {
    return label;
  }
  return label.length > 0 ? `${ev.roomName} · ${label}` : ev.roomName;
}

// 已答历史 kind → 标签色三件套（插件 KIND_META 逐字：approval 橙 / decision 蓝 /
// escalation 红 / other 默认中性；antd Tag 预设色 → chip 三件套口径同 ModelsSrcRwTags）
export function historyKindLabelResource(kind: string): Resource {
  if (kind === 'approval') {
    return $r('app.string.at_notify_attn_kind_approval');
  }
  if (kind === 'escalation') {
    return $r('app.string.at_notify_attn_kind_escalation');
  }
  if (kind === 'decision') {
    return $r('app.string.at_notify_attn_kind_decision');
  }
  return $r('app.string.at_notify_attn_kind_other');
}

export function historyKindTextColor(kind: string): ResourceColor {
  if (kind === 'approval') {
    return $r('app.color.tag_orange_text');
  }
  if (kind === 'escalation') {
    return $r('app.color.tag_red_text');
  }
  if (kind === 'decision') {
    return $r('app.color.tag_blue_text');
  }
  return $r('app.color.text_secondary');
}

export function historyKindBgColor(kind: string): ResourceColor {
  if (kind === 'approval') {
    return $r('app.color.tag_orange_bg');
  }
  if (kind === 'escalation') {
    return $r('app.color.tag_red_bg');
  }
  if (kind === 'decision') {
    return $r('app.color.tag_blue_bg');
  }
  return $r('app.color.card_bg');
}

export function historyKindBorderColor(kind: string): ResourceColor {
  if (kind === 'approval') {
    return $r('app.color.tag_orange_border');
  }
  if (kind === 'escalation') {
    return $r('app.color.tag_red_border');
  }
  if (kind === 'decision') {
    return $r('app.color.tag_blue_border');
  }
  return $r('app.color.line');
}

// 待处理 kind → 标签（插件 PendingPanel 逐字：intervention 人工介入 / approval 审批 /
// interrupt 工作流中断 / 其余 @你）
export function pendingKindLabelResource(kind: string): Resource {
  if (kind === 'intervention') {
    return $r('app.string.at_notify_pending_tag_intervention');
  }
  if (kind === 'approval') {
    return $r('app.string.at_notify_attn_kind_approval');
  }
  if (kind === 'interrupt') {
    return $r('app.string.at_notify_pending_tag_interrupt');
  }
  return $r('app.string.at_notify_pending_tag_mention');
}

// 待处理 kind → 标签色三件套（插件 PendingPanel 逐字：intervention 橙 / approval 蓝 /
// interrupt volcano / 其余紫）
export function pendingKindTextColor(kind: string): ResourceColor {
  if (kind === 'intervention') {
    return $r('app.color.tag_orange_text');
  }
  if (kind === 'approval') {
    return $r('app.color.tag_blue_text');
  }
  if (kind === 'interrupt') {
    return $r('app.color.tag_volcano_text');
  }
  return $r('app.color.tag_purple_text');
}

export function pendingKindBgColor(kind: string): ResourceColor {
  if (kind === 'intervention') {
    return $r('app.color.tag_orange_bg');
  }
  if (kind === 'approval') {
    return $r('app.color.tag_blue_bg');
  }
  if (kind === 'interrupt') {
    return $r('app.color.tag_volcano_bg');
  }
  return $r('app.color.tag_purple_bg');
}

export function pendingKindBorderColor(kind: string): ResourceColor {
  if (kind === 'intervention') {
    return $r('app.color.tag_orange_border');
  }
  if (kind === 'approval') {
    return $r('app.color.tag_blue_border');
  }
  if (kind === 'interrupt') {
    return $r('app.color.tag_volcano_border');
  }
  return $r('app.color.tag_purple_border');
}

// 聚合卡标题（插件逐字口径：question || (attention ? taskId : projectId||taskId) || 待处理项）
export function pendingTitleOf(p: PendingItem): string {
  if (p.question.length > 0) {
    return p.question;
  }
  if (p.source === 'attention') {
    if (p.taskId.length > 0) {
      return p.taskId;
    }
  } else {
    if (p.projectId.length > 0) {
      return p.projectId;
    }
    if (p.taskId.length > 0) {
      return p.taskId;
    }
  }
  return t($r('app.string.at_notify_pending_item'));
}
