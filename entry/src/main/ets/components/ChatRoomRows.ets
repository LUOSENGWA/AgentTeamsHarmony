/* 聊天消息行（调度器 + 行 key + 快捷反应行）—— 渲染优先级链对齐 Web RoomChat：
 *   已撤回 > 工作流卡 > 审批卡（非本人 m.text）> 图片 > 文件 > 非文本 [msgtype] > 工具消息 > 文本气泡
 *
 * 行 key（msgKey）含事件 id + 状态位 + 反应指纹：ArkUI ForEach/LazyForEach 只在 key 变化时
 * 重跑 itemGenerator，凡是影响呈现的状态（edited/redacted/pending/failed/反应计数）都必须进 key，
 * 否则数据变了行也不重建（同会话列表 ForEach 坑，见 lessons）。
 *
 * 组件间传值：msg/conn 等数据走普通字段（行按 key 重建时整体赋新值），只有「不改 key 也会变」的
 * 呈现态（highlight / showQuick）用 @Prop。
 *
 * 行组件本体按职责拆分：辅助条 ChatRowMeta / 气泡 ChatBubbles / 卡 ChatCards，本文件留调度器。
 */

import { LengthMetrics } from '@kit.ArkUI';
import { t } from '../services/I18n';
import { AtConnection, emptyConnection } from '../services/ConnectionStore';
import {
  RoomMessage, emptyRoomMessage,
  sendReaction, senderShortName, isToolMessage, isThinkingMessage, mentionShortNames,
  renderMentionsAsLinks
} from '../services/AtChat';
import { WfLiveOverlay } from '../services/AtWorkflow';
import { formatChatTime } from '../services/AtData';
import { accentColor } from '../theme/Accent';
import { FileRef } from '../services/FileRefs';
import { UiTokens } from '../theme/UiTokens';
import { WorkerSessionDot } from './WorkerSessionDot';
import { ChatRowItem, stripColor, avatarInitial } from './ChatRoomData';
import { healStreamingMarkdown } from './StreamMarkdownHeal';
import { Token } from '../vendor/markdown/Index';
import { parseMarkdownSync } from '../vendor/markdown/src/main/ets/utils';
import { latexBlock, latexInline } from '../vendor/markdown/src/main/ets/core/plugins/latex';

import { RedactedRow, ReplyBanner, ThreadSummaryBar } from './ChatRowMeta';
import { TextBubble, ImageMsg, FileCard } from './ChatBubbles';
import { ToolBubble, ThinkingBubble, ApprovalCard, WorkflowCard } from './ChatCards';
import { ConfigurationConstant } from '@kit.AbilityKit';
// 快捷表情（Web QUICK_REACTIONS 同款）
const QUICK_REACTIONS: string[] = ['👍', '❤️', '😄', '🎉', '👀', '✅'];

// 行 key：事件 id + 状态位 + 反应指纹（LazyForEach 重建行的唯一判据）
export function msgKey(m: RoomMessage): string {
  let key: string = m.eventId;
  if (m.edited) {
    key += 'e';
  }
  if (m.redacted) {
    key += 'r';
  }
  if (m.pending) {
    key += 'p';
  }
  if (m.failed) {
    key += 'f';
  }
  const parts: string[] = [];
  for (const rk of Object.keys(m.reactions)) {
    parts.push(`${rk}:${m.reactions[rk]}`);
  }
  if (parts.length > 0) {
    key += '|' + parts.join(',');
  }
  return key;
}

/* ==================== Markdown 行级解析缓存 ==================== */

// Markdown 文本预处理 + 解析（性能）：
//   - TextBubble 的 Markdown 组件 options/extensions 含函数成员（latex tokenizer / linkClick），
//     vendor Markdown 会判 hasFunctionMember 为真 → 走主线程同步 parseMarkdownSync
//     （无法换 taskpool）；每行首次入屏解析一次不可避免；
//   - 但 LazyForEach 行滑出缓存区会被销毁、滑回时按行模型重建，原实现会重新跑 @提及归一 +
//     流式 heal + 主线程 lexer。此处把最终源文本与其解析 token 缓存在行模型（ChatRowItem）
//     上：行模型随消息刷新换新即自动失效（流式 body 变化 → 文本变 → 重解析），
//     行销毁重建（滑动往返 / 翻页揭示 / 跳转回窗）直接复用 token；
//   - 键是 heal 之后的最终文本，与 TextBubble 原 content 路径等价（token 完全一致）。
export function rowMdTokensOf(item: ChatRowItem, members: Record<string, Object>, myUserId: string): Token[] {
  const body: string = item.msg.body;
  // 一级命中：body / 成员表 / 自己 mxid 都没变 → 连 @提及归一 + 流式 heal 也省掉
  if (item.mdReady && item.mdBody === body && item.mdMembers === members && item.mdSelf === myUserId) {
    return item.mdTokens;
  }
  const content: string = healStreamingMarkdown(renderMentionsAsLinks(item.msg.body, members, myUserId));
  // 二级命中：归一 + heal 后文本相同（如成员表换引用但短名未变）→ 复用 token，不重跑 lexer
  if (item.mdReady && item.mdContent === content) {
    item.mdBody = body;
    item.mdMembers = members;
    item.mdSelf = myUserId;
    return item.mdTokens;
  }
  item.mdBody = body;
  item.mdMembers = members;
  item.mdSelf = myUserId;
  item.mdContent = content;
  // 每次传新 extensions 数组：不依赖 vendor 是否复制入参（历史上 buildMarkedInstance 会向
  // 入参数组 push 上下标扩展），即使该行为回退也不会让扩展逐次增长
  try {
    item.mdTokens = parseMarkdownSync(content, undefined, [latexBlock(), latexInline()]);
  } catch (e) {
    // 解析异常不得冒泡到行创建（UI build）：置空 token，TextBubble 退回自带 content 路径
    //（vendor Markdown 的 watchContent 内部自带 try/catch → onError，行为与原实现一致）
    item.mdTokens = [];
  }
  item.mdReady = true;
  return item.mdTokens;
}

// 审批卡正文判据（AtMessageRow.content 与行级 Markdown 缓存守卫共用同一口径）
export function isApprovalBody(b: string): boolean {
  return b.includes('🛡️') || b.includes('⏳') || /\bSeverity\s*[:：]/i.test(b);
}

// 该消息行最终是否走文本气泡（TextBubble/Markdown）：与 AtMessageRow.content() 优先级链
// 逐条同判据（红撤/工作流/审批/图片/文件/thinking/非文本/工具 都不渲染 Markdown）。
// 宿主只对文本气泡行预解析 token，避免 workflow/approval 等长 body 被无谓 lexer。
export function isTextBubbleMsg(m: RoomMessage, mine: boolean): boolean {
  if (m.redacted || m.workflow !== null || m.msgtype !== 'm.text') {
    return false;
  }
  if (isThinkingMessage(m) || isToolMessage(m.body)) {
    return false;
  }
  if (!mine && !m.pending && isApprovalBody(m.body)) {
    return false;
  }
  return true;
}

/* ==================== 表情回应 ==================== */

@Component
export struct ReactionChips {
  msg: RoomMessage = emptyRoomMessage();
  conn: AtConnection = emptyConnection();
  roomId: string = '';
  @Prop showQuick: boolean = false;
  @State sending: boolean = false;
  // 发送成功后回宿主刷新窗口（聚合计数更新，Web handleReact 同款）
  onChanged: () => void = (): void => {};

  private reactionKeys(): string[] {
    return Object.keys(this.msg.reactions);
  }

  private async add(emoji: string): Promise<void> {
    if (this.sending) {
      return;
    }
    this.sending = true;
    try {
      await sendReaction(this.conn, this.roomId, this.msg.eventId, emoji);
      this.onChanged();
    } catch (e) {
      // 静默：表情是低价值动作，失败不打断阅读
    }
    this.sending = false;
  }

  build() {
    Column()
      {
        if (this.reactionKeys().length > 0) {
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(4), cross: LengthMetrics.vp(4) } })
            {
              ForEach(this.reactionKeys(), (k: string): void => {
                Row()
                  {
                    Text(k)
                      .fontSize(UiTokens.fsCaption)
                    Text(`${this.msg.reactions[k]}`)
                      .fontSize(UiTokens.fsChip)
                      .fontColor($r('app.color.text_secondary'))
                      .margin({ left: 3 })
                  }
                  .alignItems(VerticalAlign.Center)
                  .backgroundColor($r('app.color.card_glass'))
                  .borderRadius(10)
                  .padding({ left: 8, right: 8, top: 1, bottom: 1 })
                  // 点击已有反应 = 再发一次（计数+1，Web ReactionChips 同款）
                  .onClick((): void => {
                    void this.add(k);
                  })
              }, (k: string): string => `react-${k}`)
            }
        }
        if (this.showQuick && !this.msg.pending) {
          Row()
            {
              ForEach(QUICK_REACTIONS, (em: string): void => {
                Text(em)
                  .fontSize(UiTokens.fsSecondary)
                  .padding({ left: 4, right: 4, top: 2, bottom: 2 })
                  .borderRadius(6)
                  .onClick((): void => {
                    void this.add(em);
                  })
              }, (em: string): string => `quick-${em}`)
            }
            .opacity(this.sending ? 0.5 : 1.0)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .margin({ top: 3 })
  }
}

/* ==================== 行分发器（优先级链） ==================== */

@Component
export struct AtMessageRow {
  msg: RoomMessage = emptyRoomMessage();
  mine: boolean = false;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  roomId: string = '';
  conn: AtConnection = emptyConnection();
  members: Record<string, Object> = {};
  // 自己 mxid：正文 @提及 归一时用于「自己被点名」加粗强调
  myUserId: string = '';
  // 该行 Markdown 已解析 token（宿主按行模型缓存后传入，见 rowMdTokensOf；空数组=退回
  // TextBubble 自带 content 解析路径，兼容线程面板等未接缓存的调用点）
  mdTokens: Token[] = [];
  // 工作流卡 live overlay（正源 15s 轮询；变化时行 key 变、整行重建）
  live: WfLiveOverlay | null = null;
  // 宿主页宽度（vp）：透传给工作流卡决定暂停面板形态
  pageW: number = 0;
  // 线程摘要数据（行按 key 重建时整体赋值）：该顶层下的回复 / 引用条状态 / 引用条摘要
  replies: RoomMessage[] = [];
  replyState: string = '';
  replySummary: string = '';
  replySummaryIcon: string = '';
  // 线程「查看中」态（行按 :ta key 重建时赋值；摘要条显示「查看中 ▸」，点击幂等再开）
  threadActive: boolean = false;
  // 审批已决态（宿主页面级 resolved 表按 eventId 取值；行按 :ra key 重建时赋值）：
  // '' = 未决 / 'approve' / 'deny'；裁决发送成功后经 onApprovalResolved 回写宿主
  resolvedApproval: string = '';
  onApprovalResolved: (eventId: string, verdict: string) => void =
    (eventId: string, verdict: string): void => {};
  // 不改 key 也会变的呈现态：事件定位高亮 / 快捷表情条（仅末几行显示）
  @Prop highlight: boolean = false;
  @Prop showQuick: boolean = false;
  onLongPress: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onDownload: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onView: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onAccept: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onReviseSend: (m: RoomMessage, note: string) => void = (m: RoomMessage, note: string): void => {};
  onPreview: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onOpenProject: (runId: string) => void = (runId: string): void => {};
  onRetry: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onLink: (url: string) => void = (url: string): void => {};
  // 引用工作区文件（#87）：Team 房名称 + chip 点击（透传给 TextBubble）
  refTeam: string = '';
  onRefClick: (ref: FileRef) => void = (_ref: FileRef): void => {};
  // 线程入口与引用条动作
  onThreadOpen: (eventId: string) => void = (eventId: string): void => {};
  onLocateOriginal: (eventId: string) => void = (eventId: string): void => {};
  onLoadOriginal: (eventId: string) => void = (eventId: string): void => {};
  // 反应发送成功 → 宿主刷新窗口（聚合计数更新）
  onReacted: () => void = (): void => {};
  // 发送者分组（B sameSender 口径）：组首显头像+名头，组内延续行走 gutter 占位对齐气泡列
  firstOfGroup: boolean = true;
  // 发送者的 Worker 会话灯态（pane 按 byMxid 派生回填；''=非 worker/无态）
  workerState: string = '';
  // 点头像 → 宿主开成员菜单
  onAvatarMenu: (m: RoomMessage) => void = (m: RoomMessage): void => {};

  private senderLabel(): string {
    return senderShortName(this.msg.sender, this.members);
  }

  // 头像与名头同一显隐条件（B 头像在头行内：pending 行无名头即无头像）
  private showHead(): boolean {
    return this.firstOfGroup && this.msg.sender.length > 0 && !this.msg.pending;
  }

  @Builder
  avatarBlock() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Stack() {
        Circle({ width: 28, height: 28 })
          .fill(stripColor(this.msg.sender))
        Text(avatarInitial(this.senderLabel()))
          .fontSize(14)
          .fontColor(Color.White)
      }
      if (this.workerState.length > 0) {
        WorkerSessionDot({
          state: this.workerState,
          dotSize: 7,
          ring: this.isDark ? '#1a1a1a' : '#ffffff'
        })
          .offset({ x: 2, y: 2 })
      }
    }
    .width(28)
    .height(28)
    .margin({ left: this.mine ? 4 : 0, right: this.mine ? 0 : 4 })
    .onClick((): void => {
      this.onAvatarMenu(this.msg);
    })
  }

  // 组内延续行的 28vp 占位：与头像列同宽同 margin，气泡列左右对齐（gap 4，对齐 Web 头像行 gap4）
  @Builder
  gutterSlot() {
    Column()
      .width(28)
      .height(28)
      .margin({ left: this.mine ? 4 : 0, right: this.mine ? 0 : 4 })
  }

  @Builder
  msgBlock() {
    // 行头：组首且非 pending 显「名 · 时间」（行内不再有 ⋯——房间操作入口在页面右上菜单，
    // 单条消息操作走长按 openMsgMenu，功能项一致）
    if (this.showHead()) {
      Row() {
        Text(this.senderLabel())
          .fontSize(11.5)
          .fontColor($r('app.color.text_tertiary'))
        Text(formatChatTime(this.msg.ts))
          .fontSize(10.5)
          .fontColor($r('app.color.tab_faint'))
          .margin({ left: 6 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 2 })
    }
    if (this.msg.reply !== null) {
      ReplyBanner({
        sender: senderShortName(this.msg.reply.sender, this.members),
        // 引用摘要同样做 @提及归一（完整 MXID → @短名）
        summary: this.replySummary.length > 0
          ? this.replySummary
          : mentionShortNames(this.msg.reply.body.replace(/\n+/g, ' '), this.members).slice(0, 120),
        summaryIcon: this.replySummaryIcon,
        state: this.replyState,
        isDark: this.isDark,
        target: this.msg.reply.eventId,
        onTap: (eventId: string): void => {
          if (this.replyState === 'of') {
            this.onLocateOriginal(eventId);
          } else {
            this.onLoadOriginal(eventId);
          }
        }
      })
    }
    this.content()
    if (this.msg.pending) {
      Row()
        {
          LoadingProgress()
            .width(11)
            .height(11)
            .color($r('app.color.text_tertiary'))
          Text(t($r('app.string.at_chat_sending')))
            .fontSize(10.5)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 4 })
        }
        .alignItems(VerticalAlign.Center)
        .margin({ top: 3 })
    } else if (this.msg.failed) {
      Row()
        {
          Text(t($r('app.string.at_chat_send_failed')))
            .fontSize(10.5)
            .fontColor('#f5222d')
          Text(t($r('app.string.common_retry')))
            .fontSize(10.5)
            .fontColor(accentColor(this.isDark))
            .margin({ left: 8 })
            .onClick((): void => {
              this.onRetry(this.msg);
            })
        }
        .alignItems(VerticalAlign.Center)
        .margin({ top: 3 })
    }
    if (this.msg.msgtype === 'm.text' && !this.msg.pending && !this.msg.redacted &&
      this.msg.workflow === null && !(this.msg.failed)) {
      ReactionChips({
        msg: this.msg,
        conn: this.conn,
        roomId: this.roomId,
        showQuick: this.showQuick,
        onChanged: (): void => {
          this.onReacted();
        }
      })
    }
    if (this.replies.length > 0) {
      ThreadSummaryBar({
        replies: this.replies,
        members: this.members,
        mine: this.mine,
        isDark: this.isDark,
        active: this.threadActive,
        onOpen: (): void => {
          this.onThreadOpen(this.msg.eventId);
        }
      })
    }
  }

  private isApproval(): boolean {
    return isApprovalBody(this.msg.body);
  }

  @Builder
  genericBubble() {
    Row()
      {
        Text(`[${this.msg.msgtype}]`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
        if (this.msg.body.length > 0) {
          Text(this.msg.body)
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 6, right: 12 })
            // 正文完整展示：不设 maxLines/不省略（系统通知也是正文，截断会丢信息）
            .layoutWeight(1)
            .wordBreak(WordBreak.BREAK_ALL)
        }
      }
      // Row 必给宽度约束 + 正文 layoutWeight(1)：否则 Text 按内容宽撑出气泡背景
      // （历史右缘溢出，官方 faqs-arkui-1295 Row padding 不生效同族）
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .backgroundColor($r('app.color.card_surface'))
      .borderRadius(UiTokens.cardRadius)
      // 换行 Text 子项不扣 Row 右 padding（观察到：文本右缘贴行右边界、溢出气泡背景），
      // 右侧留白改由 Text 自身 margin 承担（margin 恒被 honored）
      .padding({ left: 12, top: 10, bottom: 10 })
  }

  @Builder
  content() {
    // TextBubble 分支前置判据抽到 isTextBubbleMsg（与宿主预解析 Markdown token 的守卫同源），
    // 其余分支顺序/条件与改造前逐条一致
    if (isTextBubbleMsg(this.msg, this.mine)) {
      TextBubble({
        msg: this.msg,
        mine: this.mine,
        isDark: this.isDark,
        onLink: this.onLink,
        refTeam: this.refTeam,
        onRefClick: this.onRefClick,
        members: this.members,
        myUserId: this.myUserId,
        mdTokens: this.mdTokens
      })
    } else if (this.msg.redacted) {
      RedactedRow({ mine: this.mine })
    } else if (this.msg.workflow !== null) {
      WorkflowCard({
        msg: this.msg,
        conn: this.conn,
        isDark: this.isDark,
        pageW: this.pageW,
        live: this.live,
        onOpenProject: this.onOpenProject
      })
    } else if (!this.mine && this.msg.msgtype === 'm.text' && !this.msg.pending && this.isApproval()) {
      ApprovalCard({
        msg: this.msg,
        conn: this.conn,
        roomId: this.roomId,
        isDark: this.isDark,
        resolved: this.resolvedApproval,
        onResolved: (eventId: string, verdict: string): void => {
          this.onApprovalResolved(eventId, verdict);
        }
      })
    } else if (this.msg.msgtype === 'm.image') {
      ImageMsg({ msg: this.msg, conn: this.conn, onPreview: this.onPreview })
    } else if (this.msg.msgtype === 'm.file') {
      FileCard({
        msg: this.msg,
        isDark: this.isDark,
        mine: this.mine,
        onDownload: this.onDownload,
        onView: this.onView,
        onAccept: this.onAccept,
        onReviseSend: this.onReviseSend
      })
    } else if (isThinkingMessage(this.msg)) {
      // 房间流 thinking（桥契约 m.notice `Thinking:` 前缀）：💭 灰块默认折叠；
      // 其余 m.notice 仍走下方通用气泡
      ThinkingBubble({ msg: this.msg })
    } else if (this.msg.msgtype !== 'm.text') {
      this.genericBubble()
    } else if (isToolMessage(this.msg.body)) {
      ToolBubble({ msg: this.msg })
    }
  }

  // 双列布局：头像独立列（other 左 / mine 右，顶对齐头行）+ 气泡列（28+4 gutter 占位对齐）
  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Row()
      {
        if (this.mine) {
          Column()
            {
              this.msgBlock()
            }
            .alignItems(HorizontalAlign.End)
            // 用户气泡右对齐实底卡：78% 宽约束（参照 ChatRows.ets UserRow，参照同值）
            .constraintSize({ maxWidth: '78%' })
          if (this.showHead()) {
            this.avatarBlock()
          } else {
            this.gutterSlot()
          }
        } else {
          if (this.showHead()) {
            this.avatarBlock()
          } else {
            this.gutterSlot()
          }
          Column()
            {
              this.msgBlock()
            }
            .alignItems(HorizontalAlign.Start)
            // 助手消息卡左全宽：Row 内填充宽子项用 layoutWeight(1) 按剩余空间分配——
            // width('100%') 不扣父容器右 padding（官方 FAQ faqs-arkui-1295「Row 设置
            // padding 不生效」同款结构，官方解法即 layoutWeight(1)，参照 FileCard 先例），
            // 会让气泡右缘贴到行右边界、吃掉行右 inset
            .layoutWeight(1)
        }
      }
      .width('100%')
      .padding({ left: 6, right: 6, top: 3, bottom: 3 })
      .justifyContent(this.mine ? FlexAlign.End : FlexAlign.Start)
      .alignItems(VerticalAlign.Top)
      .backgroundColor(this.highlight ? $r('app.color.card_glass') : Color.Transparent)
      .gesture(LongPressGesture({ duration: 450 })
        .onAction((): void => {
          this.onLongPress(this.msg);
        }))
  }
}
