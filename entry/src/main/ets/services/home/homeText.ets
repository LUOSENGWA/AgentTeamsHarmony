/*
 * 首页 · 文案与展示派生。
 *
 * 只做「值 → 文案 / 颜色 Resource」：身份级别文案、鉴权三态文案、事件流状态文案/色、
 * 审批严重度色、SGLang 状态文案/色、统计卡页脚、快捷入口动态描述/徽标、产物最新一行、
 * 最近动态预览行、告警行模型（alertsOf）。
 *
 * 行为保持（与旧页 HomePane 同名方法/表达式逐条等价）：
 *   - 身份文案：l1→at_home_identity_l1、l2→at_home_identity_l2、其余→at_home_identity_none；
 *   - 事件流状态词沿用拆分前字面量（'已连接'/'重连中'/'断开'；仓内无对应 string 资源）；
 *   - 告警行顺序固定：matrix invalid（红）→ console expired（红）→ 未登录（可关闭）；条件互不吞并；
 *   - 审批严重度色：CRITICAL/HIGH 红、LOW 绿、其余橙；产物空名回退「图片」键。
 */
import { t, tf } from '../I18n';
import {
  Artifact,
  RoomApproval,
  SglangRank,
  TeamRoom,
  WorkflowEvent,
  WorkflowTriage,
  formatChatTime
} from '../AtData';
import { AtAuthStatus } from '../ConnectionService';
import { latestArtifactOf, memberNameOf, sgStateOf } from './homeCore';

// 身份授权级别文案（l1/l2/none；产品仅 L1/L2，无 L3）
export function identityLevelTextOf(code: string): string {
  if (code === 'l1') {
    return t($r('app.string.at_home_identity_l1'));
  }
  if (code === 'l2') {
    return t($r('app.string.at_home_identity_l2'));
  }
  return t($r('app.string.at_home_identity_none'));
}

// 事件流状态词（i18n 键 at_home_live_*，调用期求值）
export function liveStateTextOf(state: number): string {
  if (state === 0) {
    return t($r('app.string.at_home_live_connected'));
  }
  return state === 1
    ? t($r('app.string.at_home_live_reconnecting'))
    : t($r('app.string.at_home_live_disconnected'));
}

export function liveStateColorOf(state: number): ResourceColor {
  if (state === 0) {
    return $r('app.color.status_success');
  }
  return state === 1 ? $r('app.color.status_warning') : $r('app.color.status_error');
}

// 审批严重度色（Web：CRITICAL/HIGH 红，LOW 绿，其余橙）
export function sevColorOf(sev: string): ResourceColor {
  const s: string = sev.toUpperCase();
  if (s === 'CRITICAL' || s === 'HIGH') {
    return $r('app.color.status_error');
  }
  if (s === 'LOW') {
    return $r('app.color.status_success');
  }
  return $r('app.color.status_warning');
}

export function matrixTextOf(auth: AtAuthStatus | null): string {
  const v: string = auth === null ? 'none' : auth.matrix_token;
  if (v === 'valid') {
    return t($r('app.string.at_st_valid'));
  }
  if (v === 'invalid') {
    return t($r('app.string.at_st_invalid'));
  }
  return t($r('app.string.at_st_none'));
}

export function consoleTextOf(auth: AtAuthStatus | null): string {
  const v: string = auth === null ? 'none' : auth.console_session;
  if (v === 'active') {
    return t($r('app.string.at_st_active'));
  }
  if (v === 'expired') {
    return t($r('app.string.at_st_expired'));
  }
  return t($r('app.string.at_st_none'));
}

export function controllerTextOf(auth: AtAuthStatus | null): string {
  const v: string = auth === null ? 'none' : auth.controller_token;
  if (v === 'config') {
    return t($r('app.string.at_st_config'));
  }
  if (v === 'env') {
    return t($r('app.string.at_st_env'));
  }
  if (v === 'identity') {
    return t($r('app.string.at_st_identity'));
  }
  if (v === 'invalid') {
    return t($r('app.string.at_st_invalid'));
  }
  return t($r('app.string.at_st_none'));
}

export function sgStateTextOf(r: SglangRank): string {
  const st: number = sgStateOf(r);
  if (st === 0) {
    return t($r('app.string.at_home_sg_idle'));
  }
  return st === 1 ? t($r('app.string.at_home_sg_queued')) : t($r('app.string.at_home_sg_running'));
}

export function sgStateColorOf(r: SglangRank): ResourceColor {
  const st: number = sgStateOf(r);
  if (st === 0) {
    return $r('app.color.status_success');
  }
  return st === 1 ? $r('app.color.status_warning') : $r('app.color.stat_running');
}

// 工作流卡分诊页脚：全扫成且 0 事件 → 真空态；有失败房间 → 降级态（橙色警示，与灰字空态区分）
export function wfFooterTextOf(workflows: WorkflowEvent[], triage: WorkflowTriage): string {
  if (triage.scanFailed && workflows.length === 0) {
    return tf($r('app.string.at_home_wf_scan_failed'), triage.failedRooms, triage.totalRooms);
  }
  return workflows.length > 0
    ? tf($r('app.string.at_home_wf_total'), workflows.length)
    : t($r('app.string.at_home_wf_empty'));
}

export function wfFooterColorOf(triage: WorkflowTriage): ResourceColor {
  return triage.scanFailed ? $r('app.color.status_warning') : $r('app.color.text_tertiary');
}

export function workerFooterTextOf(teamCount: number): string {
  return teamCount > 0
    ? tf($r('app.string.at_home_worker_total'), teamCount)
    : t($r('app.string.at_home_worker_empty'));
}

// 快捷入口「打开群聊」动态描述/徽标与「通知中心」徽标（拆分前 build 内联三元）
export function quickChatDescOf(unreadTotal: number): string {
  return unreadTotal > 0
    ? tf($r('app.string.at_home_qc_chat_unread'), unreadTotal)
    : t($r('app.string.at_home_qc_chat_desc'));
}

export function quickChatBadgeOf(unreadTotal: number): string {
  return unreadTotal > 0 ? `${unreadTotal}` : '';
}

export function quickInboxBadgeOf(inboxPending: number): string {
  return inboxPending > 0 ? `${inboxPending}` : '';
}

// 产物卡最新一行（空名回退「图片」键；副题 = 房间名 · 时间）
export function latestArtifactNameOf(artifacts: Artifact[]): string {
  const a: Artifact | null = latestArtifactOf(artifacts);
  if (a === null) {
    return '';
  }
  return a.filename.length > 0 ? a.filename : t($r('app.string.at_home_artifact_image'));
}

export function latestArtifactSubOf(artifacts: Artifact[]): string {
  const a: Artifact | null = latestArtifactOf(artifacts);
  if (a === null) {
    return '';
  }
  return `${a.roomName} · ${formatChatTime(a.ts)}`;
}

// 最近动态预览：有 sender/body → 「成员: 正文/无文本」；否则「暂无消息」
export function activityPreviewOf(r: TeamRoom): string {
  if (r.lastSender.length > 0 || r.lastBody.length > 0) {
    return `${memberNameOf(r, r.lastSender)}: ${r.lastBody.length > 0 ? r.lastBody : t($r('app.string.at_home_activity_notext'))}`;
  }
  return t($r('app.string.at_home_activity_nomsg'));
}

// 告警行模型（首页顶部三条警示，顺序/可关闭性/严重度与拆分前 build 内联 if 逐条等价）
export interface HomeAlert {
  kind: string;
  msg: string;
  danger: boolean;
  dismissible: boolean;
}

export function alertsOf(auth: AtAuthStatus | null, dismissed: boolean): HomeAlert[] {
  const out: HomeAlert[] = [];
  if (auth === null) {
    return out;
  }
  if (auth.matrix_token === 'invalid') {
    out.push({
      kind: 'matrix_invalid',
      msg: t($r('app.string.at_home_matrix_invalid')),
      danger: true,
      dismissible: false
    });
  }
  if (auth.console_session === 'expired') {
    out.push({
      kind: 'console_expired',
      msg: t($r('app.string.at_home_console_expired')),
      danger: true,
      dismissible: false
    });
  }
  if (auth.matrix_token === 'none' && !dismissed) {
    out.push({
      kind: 'not_logged',
      msg: t($r('app.string.at_home_not_logged')),
      danger: false,
      dismissible: true
    });
  }
  return out;
}

// 审批列表行数（供卡片 badge 复用；与 approvals 数组长度同源）
export function approvalBadgeOf(approvals: RoomApproval[]): string {
  return approvals.length > 0 ? `${approvals.length}` : '';
}
