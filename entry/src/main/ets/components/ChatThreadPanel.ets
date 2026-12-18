/*
 * 线程（话题）面板：单一实现，形态统一为半模态 sheet（窄屏底部 / 宽屏居中，
 * 宿主经 moduleSheetOptions 的 preferCenter 按页宽选档）。
 * 官方口径：半模态（bindSheet）的沉浸材质 / 系统关闭叉 / 出入场动画由框架承载，
 * 面板自身不铺底色（半模态内铺实底会盖掉材质）；顶部 56vp 让位系统关闭叉。
 *
 * 行形态对齐插件 ThreadPanelView（RoomChat.tsx）：
 *   根消息 = 整宽浅底卡（radius 10 / padding 8·10 / card_glass），头部行 + 正文 + 反应，
 *   点击回主列表定位原消息；
 *   回复行 = 独立轻量行（头部行：头像 20（仅他人）+ 名 12·600 + 时间 11；
 *   气泡宽上限 own 78% / other 92%——文本走 TextBubble，工具/思考走 ToolBubble 折叠气泡，
 *   非文本 [类型]+摘要行），
 *   无引用条 / 无嵌套线程摘要条 / 无发送者双列 gutter——引用语义由根卡承载，
 *   轻量行与主列表整行（AtMessageRow）解耦，避免全量复用带入的版式噪声。
 *
 * 数据通道：行经 RoomMsgDataSource（LazyForEach）供给——宿主 pane 在 commitMessages
 * 内同步该源，SSE/轮询增量到达时行按 key 重渲，不依赖宿主 build 重跑。
 */

import { uiMaterial } from '@kit.ArkUI';
import { Markdown, MarkdownOptions } from '../vendor/markdown/Index';
import { t, tf } from '../services/I18n';
import { AtConnection, emptyConnection } from '../services/ConnectionStore';
import { RoomMessage, senderShortName, isToolMessage } from '../services/AtChat';
import { formatChatTime } from '../services/AtData';
import { ThemeManager, ThemeSnapshot } from '../theme/ThemeManager';
import { accentColor, blendHex } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { PRESS_SCALE, PressLatch, pressEffect, pressTouch } from '../theme/PressFx';
import { FileRef } from '../services/FileRefs';
import { RoomMsgDataSource, stripColor, avatarInitial, bannerSummaryOf } from './ChatRoomData';
import { msgKey, ReactionChips } from './ChatRoomRows';
import { TextBubble } from './ChatBubbles';
import { ToolBubble } from './ChatCards';
import { RedactedRow } from './ChatRowMeta';
import { WorkerSessionDot } from './WorkerSessionDot';
import { ConfigurationConstant } from '@kit.AbilityKit';

@Component
export struct ChatThreadPanel {
  // 宿主参数（宿主 build 重跑时整体重赋：主题/宽度变化可达）
  rootEventId: string = '';
  source: RoomMsgDataSource = new RoomMsgDataSource();
  myUserId: string = '';
  roomId: string = '';
  conn: AtConnection = emptyConnection();
  members: Record<string, Object> = {};
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // Worker 会话灯态表（宿主 @State 快照引用；宿主 build 重跑整体重赋，行按数据源重灌取值）
  sessionMap: Record<string, Object> = {};

  onSend: (text: string) => Promise<boolean> = (text: string): Promise<boolean> => {
    return Promise.resolve(false);
  };
  // 根卡点击 → 回主列表定位原消息（宿主关面板 + jump 链）
  onLocate: (eventId: string) => void = (eventId: string): void => {};
  onLongPress: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onAvatarMenu: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onRetry: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onLink: (url: string) => void = (url: string): void => {};
  // 引用工作区文件（#87）：Team 房才渲染 chip 行，与主列表同门
  refTeam: string = '';
  onRefClick: (ref: FileRef) => void = (_ref: FileRef): void => {};
  // 反应发送成功 → 宿主刷新窗口（聚合计数更新）
  onReacted: () => void = (): void => {};

  @State draft: string = '';
  @State sending: boolean = false;
  @State replyCount: number = 0;
  // 根卡按压（卡口同 GlassCard：跟手收缩 + 点光源）
  @State rootPressed: boolean = false;
  // 是否贴着底部（isAtEnd 唯一判据，见 syncBottomFab）：同时驱动「一键回到底部」按钮的进出场
  @State atBottom: boolean = true;
  // 发送键按压（沉浸胶囊 PressFx 口径，与主房间 composer 同源）
  @State sendPressed: boolean = false;
  private rootLatch: PressLatch = new PressLatch();
  private sendLatch: PressLatch = new PressLatch();
  // 触摸冻结：用户按住/划动期间不判不拽（Down→Up|Cancel）
  private userTouching: boolean = false;
  private lastCount: number = 0;
  private scrollTimer: number = -1;
  // 置底二次校正计时（settleBottomSoon，主房间列表同口径）：-1 = 无挂起
  private settleTimer: number = -1;
  private scroller: ListScroller = new ListScroller();
  private mdOpts: MarkdownOptions = { darkMode: false };
  private listener: DataChangeListener = {
    onDataReloaded: (): void => {
      this.onDataReloaded();
    },
    onDataAdded: (_index: number): void => {},
    onDataAdd: (_index: number): void => {},
    onDataMoved: (_from: number, _to: number): void => {},
    onDataMove: (_from: number, _to: number): void => {},
    onDataDeleted: (_index: number): void => {},
    onDataDelete: (_index: number): void => {},
    onDataChanged: (_index: number): void => {},
    onDataChange: (_index: number): void => {},
    onDatasetChange: (_operations: DataOperation[]): void => {}
  };

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    this.mdOpts = { darkMode: this.isDark };
    this.lastCount = this.source.totalCount();
    this.replyCount = Math.max(0, this.lastCount - 1);
    this.source.registerDataChangeListener(this.listener);
    this.landAtBottom();
  }

  aboutToDisappear(): void {
    this.source.unregisterDataChangeListener(this.listener);
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
      this.scrollTimer = -1;
    }
    if (this.settleTimer >= 0) {
      clearTimeout(this.settleTimer);
      this.settleTimer = -1;
    }
  }

  private canSend(): boolean {
    return this.draft.trim().length > 0 && !this.sending;
  }

  // 发送者的 Worker 会话灯态（''=非 worker / 无态）
  private stateOf(mxid: string): string {
    const v: Object = this.sessionMap[mxid];
    return typeof v === 'string' ? v as string : '';
  }

  // 数据源整体重灌：首载钉底；「回复数增加且贴底」才跟随滚底——划离底部读旧回复时
  // 不拽阅读位置（置底按钮自动出现）；编辑/反应类不拽
  private onDataReloaded(): void {
    const n: number = this.source.totalCount();
    const first: boolean = this.lastCount === 0;
    const grew: boolean = n > this.lastCount;
    this.lastCount = n;
    this.replyCount = Math.max(0, n - 1);
    if (n === 0) {
      return;
    }
    if (first) {
      this.atBottom = true;
      this.landAtBottom();
    } else if (grew && this.atBottom) {
      this.scrollBottom();
    }
  }

  // ==================== 置底（isAtEnd 唯一判据 + 触摸冻结 + 一键回底按钮，主房间列表同模型）====================

  // 「是否真到底」的唯一判据 = Scroller.isAtEnd（「末项可见」启发式在长行下误判，
  // 且与置底按钮不同源）；结果写 @State atBottom → 回底按钮进出场 + 贴底跟随同一口径
  private syncBottomFab(): void {
    const atEnd: boolean = this.scroller.isAtEnd();
    if (atEnd !== this.atBottom) {
      this.atBottom = atEnd;
    }
  }

  // 新内容到达后的贴底跟随：手指在列表上 / 已划离底部 → 不拽阅读位置；
  // 延迟执行前复核：40ms 窗口内用户落下手指 / 划离底部则放弃本次追底
  private scrollBottom(force: boolean = false): void {
    if (this.userTouching) {
      return;
    }
    if (!force && !this.atBottom) {
      return;
    }
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
    }
    this.scrollTimer = setTimeout((): void => {
      this.scrollTimer = -1;
      if (this.userTouching || (!force && !this.atBottom)) {
        return;
      }
      this.scroller.scrollEdge(Edge.Bottom);
      this.syncBottomFab();
      this.settleBottomSoon(force);
    }, 40);
  }

  // 无守卫的钉底（进页落定 / 发送后）：显式动作，无条件到底并同步判据
  private landAtBottom(): void {
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
    }
    this.scrollTimer = setTimeout((): void => {
      this.scrollTimer = -1;
      this.scroller.scrollEdge(Edge.Bottom);
      this.syncBottomFab();
      this.settleBottomSoon(true);
    }, 60);
  }

  // 置底二次校正（主房间列表同口径）：scrollEdge 落定的内容末端可能过期（markdown 行首帧
  // 布局迟到）→ 150ms 后复核 isAtEnd，未到底且（force 或仍处贴底态）再补滚，最多 3 轮收敛
  private settleBottomSoon(force: boolean, retry: number = 3): void {
    if (this.settleTimer >= 0) {
      clearTimeout(this.settleTimer);
    }
    this.settleTimer = setTimeout((): void => {
      this.settleTimer = -1;
      if (this.userTouching) {
        return;
      }
      if (this.scroller.isAtEnd()) {
        this.syncBottomFab();
        return;
      }
      if (!force && !this.atBottom) {
        return;
      }
      this.scroller.scrollEdge(Edge.Bottom);
      this.syncBottomFab();
      if (retry > 0) {
        this.settleBottomSoon(force, retry - 1);
      }
    }, 150);
  }

  // 「一键回到底部」按钮点击：scrollEdge(Edge.Bottom) 滚到内容真实末端（含 List 底 padding）
  // 并同步判据。旧 scrollToIndex(total-1, END) 对齐末行底边、10vp 底 padding 留屏外 →
  // 「不是真的置底」+ isAtEnd false → 按钮不消失（主房间列表同款根因）；velocity 匀速平滑
  //（List 默认无动画，ScrollEdgeOptions 12+）
  private jumpToBottom(): void {
    if (this.source.totalCount() <= 0) {
      return;
    }
    this.scroller.scrollEdge(Edge.Bottom, { velocity: 12000 });
    this.syncBottomFab();
    this.settleBottomSoon(true);
  }

  // 胶囊材质 lightEffect 主题色（主房间 composer 参照口径：恒取浅色档 accent）
  private barLightColor(): string {
    const snap: ThemeSnapshot = ThemeManager.get().snapshot();
    return snap.accent;
  }

  private doSend(): void {
    const text: string = this.draft.trim();
    if (text.length === 0 || this.sending) {
      return;
    }
    this.sending = true;
    void this.onSend(text).then((ok: boolean): void => {
      this.sending = false;
      if (ok) {
        this.draft = '';
        this.landAtBottom();
      }
    });
  }

  // 头部行（根卡与回复行共用配方）：头像 20（仅他人）+ Worker 灯 + 名 12·600 + 时间 11
  @Builder
  headRow(m: RoomMessage) {
    Row() {
      if (m.sender !== this.myUserId) {
        // 外层 BottomEnd 仅承担 Worker 灯的角标定位；内层（默认 Center）装圈 + 字母——
        // 单层 BottomEnd 会把字母推到圈的右下角（观感偏移）
        Stack({ alignContent: Alignment.BottomEnd }) {
          Stack() {
            Circle()
              .width(20)
              .height(20)
              .fill(stripColor(m.sender))
            Text(avatarInitial(senderShortName(m.sender, this.members)))
              .fontSize(10)
              .fontColor(Color.White)
          }
          if (this.stateOf(m.sender).length > 0) {
            WorkerSessionDot({
              state: this.stateOf(m.sender),
              dotSize: 6,
              ring: this.isDark ? '#1a1a1a' : '#ffffff'
            })
          }
        }
        .onClick((): void => {
          this.onAvatarMenu(m);
        })
      }
      Text(senderShortName(m.sender, this.members))
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 160 })
        .margin({ left: m.sender !== this.myUserId ? 6 : 0 })
      Text(formatChatTime(m.ts))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 6 })
    }
    .alignItems(VerticalAlign.Center)
  }

  // 根卡（LazyForEach 行 0：rootEventId 判定）——整宽浅底卡，点击回主列表定位原消息
  @Builder
  rootCard(m: RoomMessage) {
    Column() {
      this.headRow(m)
      if (m.msgtype === 'm.image' || m.msgtype === 'm.file') {
        // 水平留白挂内容侧：100% 宽子不扣容器水平 padding 的右缘（genericBubble 同款怪癖），
        // 卡壳不挂水平 padding，否则摘要/文本右缘贴卡边
        // 图片/文件消息的摘要=文件名/尺寸：完整展示（不截断/不省略）
        Text(bannerSummaryOf(m))
          .fontSize(12.5)
          .fontColor($r('app.color.text_secondary'))
          .wordBreak(WordBreak.BREAK_WORD)
          .margin({ top: 4 })
          .padding({ left: 10, right: 10 })
          .width('100%')
      } else if (isToolMessage(m.body)) {
        // 工具/思考消息走可折叠气泡（主列表同判据）：折叠行状态 + 名称 + 单行预览，
        // 展开段全量文本进滚动盒——不再以原始 markdown 整段堆出/被省略号截断
        ToolBubble({ msg: m })
          .margin({ top: 4 })
          .padding({ left: 10, right: 10 })
          .width('100%')
      } else {
        Markdown({
          content: m.body,
          options: this.mdOpts
        })
          .margin({ top: 4 })
          .padding({ left: 10, right: 10 })
          .width('100%')
      }
      if (m.msgtype === 'm.text' && !m.pending && !m.redacted) {
        ReactionChips({
          msg: m,
          conn: this.conn,
          roomId: this.roomId,
          showQuick: false,
          onChanged: (): void => {
            this.onReacted();
          }
        })
      }
    }
    .width('100%')
    .backgroundColor($r('app.color.card_glass'))
    .borderRadius(10)
    .padding({ top: 8, bottom: 8 })
    .scale({ x: this.rootPressed ? PRESS_SCALE : 1, y: this.rootPressed ? PRESS_SCALE : 1 })
    .visualEffect(pressEffect(this.rootPressed))
    .onTouch((e: TouchEvent): void => {
      pressTouch(this.getUIContext(), e, this.rootLatch, (v: boolean): void => {
        this.rootPressed = v;
      });
    })
    .onClick((): void => {
      this.onLocate(m.eventId);
    })
  }

  // 回复行（轻量）：头部行 + 气泡（maxWidth 92%）+ 发送态 + 反应；own 右对齐
  @Builder
  replyRow(m: RoomMessage) {
    Column() {
      this.headRow(m)
      if (m.redacted) {
        RedactedRow({ mine: m.sender === this.myUserId })
          .margin({ top: 2 })
      } else if (m.msgtype === 'm.text' && isToolMessage(m.body)) {
        // 工具/思考消息走可折叠气泡（主列表同判据）
        ToolBubble({ msg: m })
          .margin({ top: 2 })
          .constraintSize({ maxWidth: m.sender === this.myUserId ? '78%' : '92%' })
      } else if (m.msgtype === 'm.text') {
        // 气泡宽上限（主列表同口径：own 78% / other 92%）——长文本在气泡内换行，
        // 不再撑穿气泡（长 URL 等不可断字符由 markdown 渲染侧 wordBreak 承接）
        TextBubble({
          msg: m,
          mine: m.sender === this.myUserId,
          isDark: this.isDark,
          onLink: (url: string): void => {
            this.onLink(url);
          },
          refTeam: this.refTeam,
          onRefClick: (ref: FileRef): void => {
            this.onRefClick(ref);
          },
          members: this.members,
          myUserId: this.myUserId
        })
        .margin({ top: 2 })
        .constraintSize({ maxWidth: m.sender === this.myUserId ? '78%' : '92%' })
      } else {
        Row() {
          Text(`[${m.msgtype}]`)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
          if (bannerSummaryOf(m).length > 0) {
            Text(bannerSummaryOf(m))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: 6 })
              // 正文完整展示：不设 maxLines/不省略；layoutWeight 让它在气泡内换行
              .layoutWeight(1)
              .wordBreak(WordBreak.BREAK_WORD)
          }
        }
        // 面板内同样必给宽度约束：否则正文按内容宽撑出气泡背景
        .constraintSize({ maxWidth: '92%' })
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .backgroundColor($r('app.color.card_surface'))
        .borderRadius(UiTokens.cardRadius)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .margin({ top: 2 })
      }
      if (m.pending) {
        Row() {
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
      } else if (m.failed) {
        Row() {
          Text(t($r('app.string.at_chat_send_failed')))
            .fontSize(10.5)
            .fontColor('#f5222d')
          Text(t($r('app.string.common_retry')))
            .fontSize(10.5)
            .fontColor(accentColor(this.isDark))
            .margin({ left: 8 })
            .onClick((): void => {
              this.onRetry(m);
            })
        }
        .alignItems(VerticalAlign.Center)
        .margin({ top: 3 })
      }
      if (m.msgtype === 'm.text' && !m.pending && !m.redacted) {
        ReactionChips({
          msg: m,
          conn: this.conn,
          roomId: this.roomId,
          showQuick: false,
          onChanged: (): void => {
            this.onReacted();
          }
        })
      }
    }
    .width('100%')
    .alignItems(m.sender === this.myUserId ? HorizontalAlign.End : HorizontalAlign.Start)
    .constraintSize({ maxWidth: '100%' })
    .gesture(LongPressGesture({ duration: 450 })
      .onAction((): void => {
        this.onLongPress(m);
      }))
  }

  // 回复列空态（Web ThreadPanelView 同款「暂无回复」）
  @Builder
  emptyState() {
    Column() {
      Text(t($r('app.string.at_thread_empty')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .padding({ top: 48 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Start)
  }

  build() {
    Column() {
      // 头部：话题标题 + 回复数（sheet 形态让位系统关闭叉、不画自带 X）
      Row() {
        Image($r('app.media.at_thread'))
          .width(15)
          .height(15)
          .fillColor(accentColor(this.isDark))
        Text(t($r('app.string.at_thread_topic')))
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 8 })
        Text(tf($r('app.string.at_thread_replies'), this.replyCount))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 8 })
        Blank()
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 12, right: 12, bottom: 10 })
      .border({ width: { bottom: 1 }, color: { bottom: $r('app.color.line') } })
      // 内容区：Stack 锚一键置底按钮；内层左右 10 约束行宽（List 自身 padding
      // 被子项吞，横向留白由外层容器承担）
      Stack({ alignContent: Alignment.BottomEnd }) {
        if (this.replyCount > 0) {
          List({ scroller: this.scroller }) {
            LazyForEach(this.source, (m: RoomMessage, idx: number): void => {
              ListItem() {
                if (m.eventId === this.rootEventId) {
                  this.rootCard(m)
                } else {
                  this.replyRow(m)
                }
              }
              // List 无 space 属性（编译实证）：行距由 ListItem 边距承担
              .margin({ top: idx > 0 ? 10 : 0 })
            }, (m: RoomMessage): string => {
              return msgKey(m);
            })
          }
          .width('100%')
          .height('100%')
          .padding({ top: 10, bottom: 10 })
          // 贴底 = 静态 stackFromEnd(true)（主列表同款）：回复不足一屏整体贴底、
          // 追加/变高时底边锚定；贴底跟随仍由 scrollBottom/landAtBottom 显式驱动
          .stackFromEnd(true)
          .cachedCount(3)
          // 仅顶边（App B 口径：底边回弹移除）；alwaysEnabled=true（主列表同款）：
          // 回复不满一屏时也保留顶边弹簧
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
          // 贴底判定钩子（主房间列表同模型）：isAtEnd 唯一判据；触摸冻结——
          // 用户按住/划动期间（Down→Up|Cancel）不判不拽，松手才重新判定
          .onTouch((e: TouchEvent): void => {
            if (e.type === TouchType.Down) {
              this.userTouching = true;
            } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
              this.userTouching = false;
              this.syncBottomFab();
            }
          })
          .onDidScroll((): void => {
            this.syncBottomFab();
          })
          .onScrollStop((): void => {
            this.syncBottomFab();
          })
          .onReachEnd((): void => {
            if (this.userTouching) {
              return;
            }
            this.syncBottomFab();
          })
        } else {
          this.emptyState()
        }
        // 一键回到底部（主列表同规格：36vp 圆钮 + 沉浸材质 + 进出场动画；
        // 贴底时透明/下移出屏/不响应，划离底部自动出现）
        if (this.replyCount > 0) {
          Column() {
            // 主列表同配方（Row + 沉浸材质，非控件不挂 Toggle 内部开关态）
            Row() {
              SymbolGlyph($r('sys.symbol.arrow_down'))
                .fontSize(20)
                .fontColor([$r('app.color.text_primary_strong')])
            }
            .width(36)
            .height(36)
            .padding(0)
            .borderRadius(18)
            .accessibilityText($r('app.string.at_chat_jump_bottom'))
            .backgroundColor(Color.Transparent)
            .systemMaterial(new uiMaterial.ImmersiveMaterial({
              style: uiMaterial.ImmersiveStyle.THIN,
              interactive: true,
              lightEffect: { color: accentColor(this.isDark) }
            }))
            .shadow({ radius: 12, color: '#40000000', offsetX: 0, offsetY: 2 })
            .opacity(this.atBottom ? 0 : 1)
            .translate({ y: this.atBottom ? 36 : 0 })
            .hitTestBehavior(this.atBottom ? HitTestMode.None : HitTestMode.Default)
            .animation({ duration: 200, curve: Curve.EaseOut })
            .onClick((): void => {
              this.jumpToBottom();
            })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.End)
          .alignItems(HorizontalAlign.End)
          .padding({ right: 16, bottom: 10 })
          .hitTestBehavior(HitTestMode.Transparent)
        }
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 10, right: 10 })
      // 输入区（回复发到该话题：pane 侧 replyTo=根）——沉浸胶囊（主房间 composer 同口径）：
      // THIN 材质 + lightEffect（主题色点光源）；内容控件透明底让材质层透出；
      // 发送键 40 圆 + PressFx（跟手收缩 + 点光源），禁用态用不透明混色表达
      Row() {
        TextInput({ placeholder: t($r('app.string.at_thread_input_ph')), text: $$this.draft })
          .layoutWeight(1)
          .height(36)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .padding({ left: 6, right: 6 })
          .backgroundColor(Color.Transparent)
          .enterKeyType(EnterKeyType.Send)
          .onSubmit((): void => {
            this.doSend();
          })
        Button() {
          Image($r('app.media.send'))
            .width(18)
            .height(18)
            .fillColor(Color.White)
        }
        .type(ButtonType.Normal)
        .width(40)
        .height(40)
        .padding(0)
        .borderRadius(20)
        .backgroundColor(this.canSend()
          ? accentColor(this.isDark)
          : blendHex(accentColor(this.isDark) as string, '#000000', 0.55))
        .systemMaterial(uiMaterial.Material.empty)
        .stateEffect(false)
        .scale({ x: this.sendPressed ? PRESS_SCALE : 1, y: this.sendPressed ? PRESS_SCALE : 1 })
        .visualEffect(pressEffect(this.sendPressed))
        .onTouch((e: TouchEvent): void => {
          pressTouch(this.getUIContext(), e, this.sendLatch, (v: boolean): void => {
            this.sendPressed = v;
          });
        })
        .onClick((): void => {
          if (this.canSend()) {
            this.doSend();
          }
        })
        .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 3, right: 3, top: 4, bottom: 4 })
      .borderRadius(24)
      .systemMaterial(new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.THIN,
        interactive: true,
        lightEffect: { color: this.barLightColor() }
      }))
      .margin({ left: 10, right: 10, top: 8, bottom: 10 })
    }
    .width('100%')
    .height('100%')
    // sheet 顶部让位系统关闭叉（沉浸半模态统一形态；面板不画自带 X）
    .padding({ top: 56 })
  }
}
