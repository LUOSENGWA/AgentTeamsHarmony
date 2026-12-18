/*
 * 房间顶部「跳转上下文预览卡」（深链定位：源消息 ± 前后各几条的预览）。
 * 纯展示组件：数据（源消息 / 前后消息 / 加载态）由父组件传入，
 * 动作（定位到跳转位 / 收起卡片）以回调返回；状态编排留在 ChatRoomPane。
 */
import { ThemeManager, ThemeSnapshot } from '../theme/ThemeManager';
import { accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t } from '../services/I18n';
import { RoomMessage, senderShortName } from '../services/AtChat';
import { GlassCard } from './GlassCard';
import { ConfigurationConstant } from '@kit.AbilityKit';

@Component
export struct ChatRoomContextCard {
  loading: boolean = false;
  failed: boolean = false;
  event: RoomMessage | null = null;
  before: RoomMessage[] = [];
  after: RoomMessage[] = [];
  members: Record<string, Object> = {};
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  theme: ThemeSnapshot = ThemeManager.get().snapshot();
  onLocate: () => void = (): void => {};
  onClose: () => void = (): void => {};

  @Builder
  miniRow(m: RoomMessage, target: boolean) {
    Row() {
      Column() {
        Text(senderShortName(m.sender, this.members))
          .fontSize(UiTokens.fsChip)
          .fontColor(target ? accentColor(this.isDark) : $r('app.color.text_tertiary'))
        Text(m.body)
          .fontSize(UiTokens.fsSecondary)
          .fontColor(target ? $r('app.color.text_primary_strong') : $r('app.color.text_secondary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .wordBreak(WordBreak.BREAK_ALL)
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start).layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .margin({ top: 4 })
    .borderRadius(8)
    .backgroundColor(target ? (this.isDark ? this.theme.accentBgDark : this.theme.accentBg) : $r('app.color.card_bg'))
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    GlassCard() {
      Column() {
        Row() {
          Text(t($r('app.string.at_chat_ctx_preview')))
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary_strong'))
          Blank()
          if (this.loading) {
            LoadingProgress()
              .width(14)
              .height(14)
              .color(accentColor(this.isDark))
          }
          if (!this.loading && (this.event !== null || this.failed)) {
            // 定位/关闭为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
            Button({ type: ButtonType.Normal, stateEffect: true }) {
              Text(t($r('app.string.at_chat_goto_chat')))
                .fontSize(UiTokens.fsCaption)
                .fontColor(accentColor(this.isDark))
            }
            .height(26)
            .padding({ left: 10, right: 10 })
            .borderRadius(8)
            .backgroundColor($r('app.color.card_bg'))
            .onClick((): void => {
              this.onLocate();
            })
            .margin({ right: 6 })
          }
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Image($r('app.media.x'))
              .width(12)
              .height(12)
              .fillColor($r('app.color.text_tertiary'))
          }
          .width(26)
          .height(26)
          .padding(0)
          .borderRadius(8)
          .backgroundColor($r('app.color.card_bg'))
          .onClick((): void => {
            this.onClose();
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        if (this.failed && this.event === null) {
          Text(t($r('app.string.at_chat_ctx_unavailable')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 8 })
        }
        if (this.event !== null) {
          ForEach(this.before, (m: RoomMessage): void => {
            this.miniRow(m, false)
          }, (m: RoomMessage): string => `b-${m.eventId}`)
          this.miniRow(this.event, true)
          ForEach(this.after, (m: RoomMessage): void => {
            this.miniRow(m, false)
          }, (m: RoomMessage): string => `a-${m.eventId}`)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
    }
  }
}
