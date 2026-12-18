/*
 * 房间详情页 · 文案。
 *
 * 只做「状态 → 文案/Resource」：房间主题（空回退「—」键）、加密态（是/否）、
 * 重命名权限警告（两套：权限表有内容=级别对比；无内容=落库异常根因）、
 * 成员 power 角色 chip 文案（owner/moderator）、退房成功 toast 文案。
 * 派生判定在 roomDetailCore.ets；其余直接 t/tf 文案仍在页面壳/分区组件。
 *
 * 行为保持（与旧页 RoomDetailPage 同名方法/表达式逐条等价）：i18n 键、回退链与旧代码逐字一致；不新增/不删文案。
 */
import { t, tf } from '../I18n';
import { RoomInfo, RoomPowerInfo } from '../AtChat';

// 房间主题（空 → 「无」键；roomInfo 未取到时不调用）
export function roomTopicTextOf(info: RoomInfo | null): string {
  return info !== null && info.topic.length > 0 ? info.topic : t($r('app.string.at_room_none'));
}

// 加密态文案（roomInfo 未取到 → 否）
export function roomEncryptedTextOf(info: RoomInfo | null): string {
  return info !== null && info.encrypted
    ? t($r('app.string.at_room_encrypted_yes')) : t($r('app.string.at_room_encrypted_no'));
}

// 改名权限警告文案（与面板同款两套：权限表有内容=级别对比；无内容=落库异常根因）
export function roomRenameWarningOf(pi: RoomPowerInfo | null): string {
  if (pi === null || pi.canRename) {
    return '';
  }
  if (pi.content !== null) {
    return tf($r('app.string.at_rename_perm_denied'), pi.myLevel, pi.nameRequired, pi.nameRequired);
  }
  return t($r('app.string.at_rename_perm_no_levels'));
}

// 成员 power 角色 chip 文案（owner 橙 / moderator 蓝；member 不显，调用处门控）
export function roomRoleLabelOf(role: string): string {
  return role === 'owner' ? t($r('app.string.at_role_owner')) : t($r('app.string.at_role_moderator'));
}

// 退出房间成功 toast（退出并删除 / 普通退出；标题含房间名）
export function roomLeaveDoneTextOf(forget: boolean, label: string): string {
  return forget
    ? t($r('app.string.at_chat_leave_done_forget'))
    : tf($r('app.string.at_chat_leave_done'), label);
}
