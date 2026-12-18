/*
 * 房间上下文用量：输入区入口 + 窗口级面板（Web 端同口径；契约见 services/AtChatContext.ets）。
 *
 * 入口位置对齐 Web 端（chat-composer.tsx:654 的 contextUsage 槽位在输入工具栏内；
 * ChatRoom.tsx:1219 由房间状态派生 contextAgents 后传入）：App 放在输入胶囊一行内，
 * 两个宿主（ChatPane 宽屏右栏 / ChatRoomPage 钻取页）共用同一 ChatRoomPane → 一处接线两处生效。
 * 面板沿用聊天空房间既有窗口级对话框 + DialogFrame 风格（同 refPreview / msgSource 半模态）。
 *
 * 状态单源 = ChatRoomPane 的 @State ChatContextState（探测/刷新/动作结果都回写它）；
 * 本模块只做纯逻辑（agent 识别 / 行投影 / 动作门 / 关键帧 / 文案）+ 视图 builder。
 *
 * 状态机口径：
 *   - 入口可见 = 有 agent && 首轮探测已返回 && 有可展示行；404/405（老控制器无端点）行被丢弃
 *     → 行空 → 入口隐藏（输入区与房间详情零变化，不显示假 0%）；
 *   - 动作门：ready → compact（先确认）；busy/queued/compacting → cancel；read_only 或其它状态无动作；
 *   - 诚实文案：unavailable/unsupported/failed 原样；403「没有权限操作当前会话」不静默；
 *   - 百分比 = used*100/window，仅安全整数且 window>0（services/AtChatContext 严格解析）；
 *     阈值色 <50 绿 / <65 黄 / <80 橙 / 其余红（Web 端 usageTone 逐档）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { senderShortName } from '../../services/AtChat';
import { TeamRoom } from '../../services/AtData';
import { getRooms, getUserId } from '../../services/AtLive';
import {
  ChatContextUsage,
  CHAT_CONTEXT_ERR_AUTH,
  CHAT_CONTEXT_ERR_FORBIDDEN,
  chatContextPercentOf,
  chatContextToneOf,
  chatContextPercentTextOf,
  chatContextTokenTextOf
} from '../../services/AtChatContext';

// ==================== 纯逻辑（可源码抽取自测） ====================

// 房间内可查询上下文的 agent（mxid + 展示名）
export class ChatContextAgent {
  mxid: string = '';
  label: string = '';
}

// 面板行：agent + 一次查询结果（usage 或分类错误，二选一）
export class ChatContextRow {
  agent: ChatContextAgent = new ChatContextAgent();
  usage: ChatContextUsage = new ChatContextUsage();
  errorKind: string = '';
}

// 单 agent 探测结果（fetch 成功 → usage；失败 → errorKind）
export class ChatContextResult {
  agent: ChatContextAgent = new ChatContextAgent();
  usage: ChatContextUsage | null = null;
  errorKind: string = '';
}

// 页面级状态（ChatRoomPane @State 单对象；每次变更整体替换以触发 V1 刷新）
export class ChatContextState {
  agents: ChatContextAgent[] = [];
  // 首轮探测是否已返回（未返回前入口隐藏：老控制器不闪出假入口）
  checked: boolean = false;
  loading: boolean = false;
  // 仅保留可展示行（404/405 端点缺失的行在 contextRowsOf 丢弃）
  rows: ChatContextRow[] = [];
  // 动作失败提示（403 / 通用失败；开窗/手动刷新/确认时清空，失败后自动重拉保留）
  notice: string = '';
  // 动作提交中的 agent（防重入 + 按钮禁用）
  busyAgent: string = '';
  // 待确认 compact 的 agent（行内确认视图）
  confirmAgent: string = '';
}

function contextAgentOf(mxid: string, members: Record<string, Object>): ChatContextAgent {
  const a: ChatContextAgent = new ChatContextAgent();
  a.mxid = mxid;
  a.label = senderShortName(mxid, members);
  return a;
}

// 本房间 agent 识别（Web 端 contextAgents 同口径：房间成员 ∩ Controller Worker/Manager 身份表）：
//   1) 唯一来源：成员表 mxid ∩ roleByMxid（AtWorkerSession 由 /workers + /managers 派生的 roleByMxid）；
//   2) 无 agent（成员表未落定 / 普通人类房 / 旧控制器 / 无权限见 workers）→ 空数组（入口隐藏）。
// 排除自己；只认 @ 开头的 Matrix 用户 id。
// 原第 2 步回退（/teams/sync 的 worker 组 room→mxid 映射）无产出（本地 roomsPayload 只有
// rooms / invites / worker_tree），恒空 → 已删除；不再用恒空回退伪装可用路径。
export function contextAgentsForRoom(_roomId: string, members: Record<string, Object>,
  roleByMxid: Record<string, string>): ChatContextAgent[] {
  const userId: string = getUserId();
  const out: ChatContextAgent[] = [];
  const seen: string[] = [];
  const memberKeys: string[] = Object.keys(members);
  const roleKeys: string[] = Object.keys(roleByMxid);
  for (const mxid of memberKeys) {
    if (mxid.length === 0 || mxid === userId || mxid.charAt(0) !== '@') {
      continue;
    }
    if (roleKeys.indexOf(mxid) < 0 || seen.indexOf(mxid) >= 0) {
      continue;
    }
    seen.push(mxid);
    out.push(contextAgentOf(mxid, members));
  }
  return out;
}

// agent 列表指纹（mxid + label）：变化才重置状态并重探
export function contextAgentsSigOf(agents: ChatContextAgent[]): string {
  const parts: string[] = [];
  for (const a of agents) {
    parts.push(`${a.mxid}:${a.label}`);
  }
  return parts.join('|');
}

// 探测结果 → 可展示行：错误行保留（403/401/503 诚实展示）；端点缺失（404/405）行丢弃
export function contextRowsOf(results: ChatContextResult[]): ChatContextRow[] {
  const rows: ChatContextRow[] = [];
  for (const r of results) {
    if (r.errorKind.length > 0) {
      const row: ChatContextRow = new ChatContextRow();
      row.agent = r.agent;
      row.errorKind = r.errorKind;
      rows.push(row);
      continue;
    }
    if (r.usage === null || r.usage.endpointMissing) {
      continue;
    }
    const row: ChatContextRow = new ChatContextRow();
    row.agent = r.agent;
    row.usage = r.usage;
    rows.push(row);
  }
  return rows;
}

// 动作门：ready → compact；busy/queued/compacting → cancel；
// read_only（显式只读）与 error/unavailable/unsupported/failed 一律无动作。
export function contextActionOf(row: ChatContextRow): string {
  if (row.errorKind.length > 0 || row.usage.readOnly) {
    return '';
  }
  if (row.usage.status === 'ready') {
    return 'compact';
  }
  if (row.usage.status === 'busy' || row.usage.status === 'queued'
    || row.usage.status === 'compacting') {
    return 'cancel';
  }
  return '';
}

// 入口可见：有 agent + 首轮探测已返回 + 至少一行可展示（全 404/405 → 行空 → 隐藏）
export function contextTriggerVisibleOf(state: ChatContextState): boolean {
  return state.agents.length > 0 && state.checked && state.rows.length > 0;
}

// 多 agent 时的入口环值 = 最高百分比（Web 端触发钮同理：取最大用量行）；无有效百分比 → null
export function contextMaxPercentOf(rows: ChatContextRow[]): number | null {
  let max: number | null = null;
  for (const row of rows) {
    if (row.errorKind.length > 0) {
      continue;
    }
    const p: number | null = chatContextPercentOf(row.usage);
    if (p !== null && (max === null || p > max)) {
      max = p;
    }
  }
  return max;
}

// ForEach 关键帧：把行内所有可见字段 + 确认/提交态编进 key。
// 任一状态变化 → key 变化 → 行重建（规避 ForEach 同 key 不刷新 + @Builder 按值参数不刷新）。
export function contextRowKeyOf(state: ChatContextState, row: ChatContextRow): string {
  const u: ChatContextUsage = row.usage;
  const used: string = u.usedTokens === null ? '-' : `${u.usedTokens}`;
  const win: string = u.windowTokens === null ? '-' : `${u.windowTokens}`;
  const confirm: string = state.confirmAgent === row.agent.mxid ? 'c' : '';
  const busy: string = state.busyAgent === row.agent.mxid ? 'b' : '';
  return `${row.agent.mxid}|${row.agent.label}|${row.errorKind}|${u.status}|${used}|${win}|`
    + `${u.readOnly ? '1' : '0'}|${confirm}${busy}`;
}

// 状态浅拷贝（@State 整体替换用；rows/agents 引用共享，行更新走新数组）
export function contextStateClone(prev: ChatContextState): ChatContextState {
  const next: ChatContextState = new ChatContextState();
  next.agents = prev.agents;
  next.checked = prev.checked;
  next.loading = prev.loading;
  next.rows = prev.rows;
  next.notice = prev.notice;
  next.busyAgent = prev.busyAgent;
  next.confirmAgent = prev.confirmAgent;
  return next;
}

// 动作响应 → 行更新：响应即该 agent 最新状态；端点缺失（404/405）→ 该行移除
export function contextRowsAfterAction(rows: ChatContextRow[], mxid: string,
  usage: ChatContextUsage): ChatContextRow[] {
  const out: ChatContextRow[] = [];
  for (const row of rows) {
    if (row.agent.mxid !== mxid) {
      out.push(row);
      continue;
    }
    if (usage.endpointMissing) {
      continue;
    }
    const nr: ChatContextRow = new ChatContextRow();
    nr.agent = row.agent;
    nr.usage = usage;
    out.push(nr);
  }
  return out;
}

// 按 mxid 取当前行 agent（动作回调守卫：行已不在列表则不提交）
export function contextAgentByMxid(rows: ChatContextRow[], mxid: string): ChatContextAgent | null {
  for (const row of rows) {
    if (row.agent.mxid === mxid) {
      return row.agent;
    }
  }
  return null;
}

// ==================== 文案 / 视图（依赖 i18n 与 ArkUI） ====================

// 阈值色（Web 端 context-usage.tsx:21 colors 常量逐值；null → 中性灰）
const CTX_TONE_GREEN: string = '#32835e';
const CTX_TONE_YELLOW: string = '#d5ad05';
const CTX_TONE_ORANGE: string = '#e77c17';
const CTX_TONE_RED: string = '#d33d3d';

export function contextToneColorOf(percent: number | null): ResourceColor {
  if (percent === null) {
    return $r('app.color.text_tertiary');
  }
  const tone: string = chatContextToneOf(percent);
  if (tone === 'green') {
    return CTX_TONE_GREEN;
  }
  if (tone === 'yellow') {
    return CTX_TONE_YELLOW;
  }
  if (tone === 'orange') {
    return CTX_TONE_ORANGE;
  }
  return CTX_TONE_RED;
}

// 动作失败提示：403 用 Web 端原文「没有权限操作当前会话」；401 复用既有凭据失效提示；
// 其余（409/503/502/网络）通用失败（同时自动重拉，不臆断成功）。
export function contextActionErrorTextOf(kind: string): string {
  if (kind === CHAT_CONTEXT_ERR_FORBIDDEN) {
    return t($r('app.string.at_chat_usage_forbidden'));
  }
  if (kind === CHAT_CONTEXT_ERR_AUTH) {
    return t($r('app.string.load_state_auth_hint'));
  }
  return t($r('app.string.at_chat_action_failed'));
}

// 入口无障碍文案：标题（+ 最高百分比）
export function contextTriggerA11yOf(state: ChatContextState): string {
  const p: number | null = contextMaxPercentOf(state.rows);
  const title: string = t($r('app.string.at_chat_usage_title'));
  return p === null ? title : `${title} · ${chatContextPercentTextOf(p)}`;
}

// 本房间当前成员表（live rooms 快照；冷启动 seed / 同步未到 → 空表 → agent 识别为空、入口隐藏）
export function contextRoomMembersOf(roomId: string): Record<string, Object> {
  const rooms: TeamRoom[] = getRooms();
  for (const r of rooms) {
    if (r.roomId === roomId) {
      return r.members;
    }
  }
  return {};
}

// 行内状态 chip 文案（compacting 另有 spinner，不走此函数）：busy / queued / failed
function contextRowChipTextOf(row: ChatContextRow): string {
  if (row.errorKind.length > 0) {
    return '';
  }
  if (row.usage.status === 'busy') {
    return t($r('app.string.at_upgrade_state_running'));
  }
  if (row.usage.status === 'queued') {
    return t($r('app.string.at_home_sg_queued'));
  }
  if (row.usage.status === 'failed') {
    return t($r('app.string.at_chat_usage_failed'));
  }
  return '';
}

function contextRowCompactingOf(row: ChatContextRow): boolean {
  return row.errorKind.length === 0 && row.usage.status === 'compacting';
}

// 只读 chip：显式 read_only（历史 L3/worker 调用者；L3 已下线归一 L2）或服务端按 caller 置位；错误/unsupported 不显
function contextRowReadOnlyOf(row: ChatContextRow): boolean {
  return row.errorKind.length === 0 && row.usage.readOnly && row.usage.status !== 'unsupported';
}

// 行详情文案：错误 → 诚实分类文案；有百分比 → 「72% · 1,234 / 100,000 Token」；
// 无百分比 → unavailable/unsupported 状态文案；busy/queued/compacting/failed 无用量时由 chip 承载。
function contextRowDetailTextOf(row: ChatContextRow): string {
  if (row.errorKind === CHAT_CONTEXT_ERR_FORBIDDEN) {
    return t($r('app.string.at_chat_usage_forbidden'));
  }
  if (row.errorKind === CHAT_CONTEXT_ERR_AUTH) {
    return t($r('app.string.load_state_auth_hint'));
  }
  if (row.errorKind.length > 0) {
    return t($r('app.string.at_chat_usage_unavailable'));
  }
  const p: number | null = chatContextPercentOf(row.usage);
  if (p !== null) {
    const used: number = row.usage.usedTokens === null ? 0 : row.usage.usedTokens;
    const win: number = row.usage.windowTokens === null ? 0 : row.usage.windowTokens;
    return tf($r('app.string.at_chat_usage_hint'), chatContextPercentTextOf(p),
      chatContextTokenTextOf(used), chatContextTokenTextOf(win));
  }
  if (row.usage.status === 'unavailable') {
    return t($r('app.string.at_chat_usage_unavailable'));
  }
  if (row.usage.status === 'unsupported') {
    return t($r('app.string.at_chat_usage_unsupported'));
  }
  return '';
}

// 行视图袋（面板组件 build 期重建）：状态快照 + 动作闭包。
// 行由 ForEach 关键帧（contextRowKeyOf，含确认/提交态）触发重建，规避 @Builder 按值参数不刷新。
export class ContextRowBag {
  state: ChatContextState = new ChatContextState();
  isDark: boolean = false;
  onAskCompact: (mxid: string) => void = (_mxid: string): void => {};
  onConfirmCompact: (mxid: string) => void = (_mxid: string): void => {};
  onCancelConfirm: () => void = (): void => {};
  onCancelCompaction: (mxid: string) => void = (_mxid: string): void => {};
}

@Builder
export function contextRowOf(bag: ContextRowBag, row: ChatContextRow) {
  Column() {
    contextRowHeadOf(row)
    if (bag.state.confirmAgent === row.agent.mxid) {
      contextRowConfirmOf(bag, row)
    } else {
      contextRowBodyOf(bag, row)
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ left: 12, right: 12, top: 10, bottom: 10 })
  .margin({ bottom: 8 })
  .borderRadius(12)
  .backgroundColor($r('app.color.card_bg'))
}

// 行头：agent 名 + 状态 chip（执行中/排队/优化中/优化失败）+ 只读 chip
@Builder
function contextRowHeadOf(row: ChatContextRow) {
  Row() {
    Text(row.agent.label)
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_primary_strong'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .layoutWeight(1)
    if (contextRowCompactingOf(row)) {
      Row({ space: 4 }) {
        LoadingProgress()
          .width(12)
          .height(12)
          .color($r('app.color.text_secondary'))
        Text(t($r('app.string.at_chat_usage_compacting')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .alignItems(VerticalAlign.Center)
      .margin({ left: 8 })
    } else if (contextRowChipTextOf(row).length > 0) {
      Text(contextRowChipTextOf(row))
        .fontSize(UiTokens.fsChip)
        .fontColor(row.usage.status === 'failed' ? $r('app.color.status_error') : $r('app.color.text_secondary'))
        .margin({ left: 8 })
    }
    if (contextRowReadOnlyOf(row)) {
      Text(t($r('app.string.at_models_ro')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ left: 8 })
    }
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
}

// 行体：用量/状态文案 + 动作按钮（ready 优化上下文 / busy·queued·compacting 取消优化）
@Builder
function contextRowBodyOf(bag: ContextRowBag, row: ChatContextRow) {
  Row() {
    if (contextRowDetailTextOf(row).length > 0) {
      Text(contextRowDetailTextOf(row))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .layoutWeight(1)
        .wordBreak(WordBreak.BREAK_WORD)
        .margin({ right: 8 })
    }
    if (contextActionOf(row) === 'compact') {
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.at_chat_usage_compact')))
          .fontSize(UiTokens.fsChip)
          .fontColor(Color.White)
      }
      .height(30)
      .padding({ left: 10, right: 10 })
      .borderRadius(8)
      .backgroundColor(accentColor(bag.isDark))
      .enabled(bag.state.busyAgent.length === 0)
      .onClick((): void => {
        bag.onAskCompact(row.agent.mxid);
      })
    } else if (contextActionOf(row) === 'cancel') {
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.at_chat_usage_cancel')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_primary_strong'))
      }
      .height(30)
      .padding({ left: 10, right: 10 })
      .borderRadius(8)
      .backgroundColor($r('app.color.card_surface'))
      .border({ width: 1, color: $r('app.color.line') })
      .enabled(bag.state.busyAgent.length === 0)
      .onClick((): void => {
        bag.onCancelCompaction(row.agent.mxid);
      })
    }
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
  .margin({ top: 6 })
}

// 行内确认（compact 前置确认；说明摘要语义与预计耗时，取消=不改动）
@Builder
function contextRowConfirmOf(bag: ContextRowBag, row: ChatContextRow) {
  Column() {
    Text(t($r('app.string.at_chat_usage_confirm_hint')))
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_secondary'))
      .wordBreak(WordBreak.BREAK_WORD)
      .width('100%')
    Row({ space: 8 }) {
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.common_cancel')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_primary_strong'))
      }
      .height(30)
      .padding({ left: 10, right: 10 })
      .borderRadius(8)
      .backgroundColor($r('app.color.card_surface'))
      .border({ width: 1, color: $r('app.color.line') })
      .enabled(bag.state.busyAgent.length === 0)
      .onClick((): void => {
        bag.onCancelConfirm();
      })
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.common_confirm')))
          .fontSize(UiTokens.fsChip)
          .fontColor(Color.White)
      }
      .height(30)
      .padding({ left: 10, right: 10 })
      .borderRadius(8)
      .backgroundColor(accentColor(bag.isDark))
      .enabled(bag.state.busyAgent.length === 0)
      .onClick((): void => {
        bag.onConfirmCompact(row.agent.mxid);
      })
    }
    .width('100%')
    .justifyContent(FlexAlign.End)
    .margin({ top: 8 })
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .margin({ top: 8 })
}
