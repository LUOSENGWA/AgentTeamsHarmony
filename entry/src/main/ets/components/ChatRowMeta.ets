/* 聊天辅助条组件（日期分隔 / 未读分界 / 已撤回行 / 引用条 / 历史载入行 / 线程摘要条）——自 ChatRoomRows 拆分 */

import { t, tf } from '../services/I18n';
import { RoomMessage, senderShortName } from '../services/AtChat';
import { accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { ConfigurationConstant } from '@kit.AbilityKit';

/* ==================== 日期分隔条 ==================== */

@Component
export struct DateSepRow {
  @Prop label: string = '';

  build() {
    Row() {
      Text(this.label)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .padding({ left: 12, right: 12, top: 2, bottom: 2 })
        .backgroundColor($r('app.color.card_glass'))
        .border({ width: 1, color: $r('app.color.line') })
        .borderRadius(12)
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ top: 14, bottom: 10 })
  }
}

/* ==================== 未读分界线（进入房间后 / 发送后的新消息；readTs 线同规格） ==================== */

@Component
export struct UnreadLineRow {
  @Prop isDark: boolean = false;

  build() {
    Row() {
      Row()
        .layoutWeight(1)
        .height(1)
        .backgroundColor(accentColor(this.isDark))
        .opacity(0.5)
      Text(t($r('app.string.at_chat_unread_line')))
        .fontSize(UiTokens.fsCaption)
        .fontColor(accentColor(this.isDark))
        .margin({ left: 8, right: 8 })
      Row()
        .layoutWeight(1)
        .height(1)
        .backgroundColor(accentColor(this.isDark))
        .opacity(0.5)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 10, bottom: 10 })
  }
}

/* ==================== 已撤回 ==================== */

@Component
export struct RedactedRow {
  @Prop mine: boolean = false;

  build() {
    Row() {
      Text(t($r('app.string.at_chat_redacted')))
        .fontSize(12.5)
        .fontStyle(FontStyle.Italic)
        .fontColor($r('app.color.text_tertiary'))
        .padding({ left: 4, right: 4 })
    }
    .width('100%')
    .justifyContent(this.mine ? FlexAlign.End : FlexAlign.Start)
  }
}

/* ==================== 引用条（回复的消息头；单行，四态：of 在窗 / idle 可加载 / loading / gone） ==================== */

@Component
export struct ReplyBanner {
  @Prop sender: string = '';
  @Prop summary: string = '';
  // 摘要类型图标（原消息在窗时前缀）：image / file / wrench（文本无图标）
  summaryIcon: string = '';
  @Prop state: string = 'idle';
  @Prop isDark: boolean = false;
  target: string = '';
  onTap: (eventId: string) => void = (eventId: string): void => {};

  private initial(): string {
    return this.sender.length > 0 ? this.sender.substring(0, 1).toUpperCase() : '?';
  }

  build() {
    Row() {
      Stack() {
        Circle()
          .width(16)
          .height(16)
          .fill(accentColor(this.isDark))
        Text(this.initial())
          .fontSize(10)
          .fontColor(Color.White)
      }
      Text(t($r('app.string.at_reply_prefix')))
        .fontSize(11.5)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 6 })
      Text(this.sender)
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Medium)
        .fontColor(accentColor(this.isDark))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 90 })
        .margin({ left: 4 })
      Text('：')
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
      if (this.summaryIcon.length > 0) {
        Image(this.summaryIcon === 'image' ? $r('app.media.image')
          : (this.summaryIcon === 'file' ? $r('app.media.file') : $r('app.media.wrench')))
          .width(12)
          .height(12)
          .fillColor($r('app.color.text_tertiary'))
          .margin({ left: 2 })
      }
      if (this.summary.length > 0) {
        Text(this.summary)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 2 })
      }
      if (this.state === 'of') {
        Image($r('app.media.link'))
          .width(12).height(12)
          .fillColor($r('app.color.text_tertiary'))
          .margin({ left: 4 })
      } else if (this.state === 'loading') {
        Text(t($r('app.string.at_reply_loading')))
          .fontSize(UiTokens.fsChip)
          .fontColor(accentColor(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 4 })
      } else if (this.state === 'gone') {
        Text(t($r('app.string.at_reply_notfound')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 4 })
      } else {
        Text(t($r('app.string.at_reply_load')))
          .fontSize(UiTokens.fsChip)
          .fontColor(accentColor(this.isDark))
          .decoration({ type: TextDecorationType.Underline, color: accentColor(this.isDark) })
          .margin({ left: 4 })
      }
    }
    .alignItems(VerticalAlign.Center)
    .constraintSize({ maxWidth: 560 })
    .backgroundColor($r('app.color.card_glass'))
    .borderRadius({ topLeft: 0, topRight: 8, bottomRight: 8, bottomLeft: 0 })
    .border({ width: { left: 3 }, color: { left: accentColor(this.isDark) } })
    .padding({ left: 10, right: 10, top: 4, bottom: 4 })
    .margin({ bottom: 3 })
    .onClick((): void => {
      if (this.state === 'of' || this.state === 'idle') {
        this.onTap(this.target);
      }
    })
  }
}

/* ==================== 更早入口行（列表首行：本地揭示 / 网络加载 / 加载中 / 已到最早） ==================== */

@Component
export struct OlderRow {
  @Prop label: string = '';
  @Prop loading: boolean = false;

  onTap: () => void = (): void => {};

  build() {
    Row() {
      Row() {
        if (this.loading) {
          LoadingProgress()
            .width(12)
            .height(12)
            .color($r('app.color.text_tertiary'))
            .margin({ right: 4 })
        }
        Text(this.label)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
      }
      .alignItems(VerticalAlign.Center)
      .backgroundColor($r('app.color.card_glass'))
      .borderRadius(9)
      .padding({ top: 2, right: 12, bottom: 2, left: 12 })
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ top: 14, bottom: 10 })
    .onClick((): void => {
      this.onTap();
    })
  }
}

/* ==================== 线程摘要条（顶层消息下方：N 条回复 + 末位回复者头像/名字/预览） ==================== */

@Component
export struct ThreadSummaryBar {
  replies: RoomMessage[] = [];
  members: Record<string, Object> = {};
  mine: boolean = false;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  active: boolean = false;

  onOpen: () => void = (): void => {};

  private lastReply(): RoomMessage | null {
    return this.replies.length > 0 ? this.replies[this.replies.length - 1] : null;
  }

  private lastName(): string {
    const lr: RoomMessage | null = this.lastReply();
    return lr === null ? '' : senderShortName(lr.sender, this.members);
  }

  private lastInitial(): string {
    const n: string = this.lastName();
    return n.length > 0 ? n.substring(0, 1).toUpperCase() : '?';
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    // 外层占满整行、缩进走 padding：宽 100% + margin-left 会让总宽超父容器（历史溢出同族）
    Row() {
      Row() {
        Row() {
          Image($r('app.media.at_thread'))
            .width(13)
            .height(13)
            .fillColor(accentColor(this.isDark))
          Text(tf($r('app.string.at_thread_replies'), this.replies.length))
            .fontSize(UiTokens.fsCaption)
            .fontWeight(FontWeight.Medium)
            .fontColor(accentColor(this.isDark))
            .flexShrink(0)
            .margin({ left: 4 })
        }
        .alignItems(VerticalAlign.Center)
        if (this.lastReply() !== null) {
          Stack() {
            Circle()
              .width(18)
              .height(18)
              .fill(accentColor(this.isDark))
            Text(this.lastInitial())
              .fontSize(10)
              .fontColor(Color.White)
          }
          .margin({ left: 6 })
          // 摘要条只放末位回复者短名：不展示回复正文预览——
          // 用 maxLines+省略号会截断（用户明确不要省略号），不截断又会把它撑成高块。
          // 正文在话题面板里完整可读。
          Text(this.lastName())
            .fontSize(UiTokens.fsCaption)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            // 名字按宽换行、不裁剪不省略（短名实践上单行；超长 display name 最多折两行）
            .constraintSize({ maxWidth: 160 })
            .wordBreak(WordBreak.BREAK_WORD)
            .flexShrink(1)
            .margin({ left: 4 })
        }
        Blank()
        Text((this.active ? t($r('app.string.at_thread_viewing')) : t($r('app.string.common_view'))) + ' ▸')
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .flexShrink(0)
          .margin({ left: 8 })
      }
      .alignItems(VerticalAlign.Center)
      // 480 只作宽屏上限；窄屏由外层可用宽自动收，不会超屏
      .constraintSize({ maxWidth: 480 })
      .backgroundColor($r('app.color.card_glass'))
      .borderRadius(6)
      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
      .onClick((): void => {
        this.onOpen();
      })
    }
    .width('100%')
    .padding({ left: this.mine ? 0 : 44, top: 3 })
    .justifyContent(FlexAlign.Start)
  }
}
