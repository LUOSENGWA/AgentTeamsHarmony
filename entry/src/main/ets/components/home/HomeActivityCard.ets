/*
 * 首页 · 最近动态卡（活跃前四；自 components/HomePane.ets 行为保持拆出）。
 *
 * 状态同步：rooms 经 @Prop 传入；活跃排序走 services/home/homeCore.roomsByActivityOf，
 * 预览行文案走 homeText.activityPreviewOf（与拆分前内联表达式逐条等价）。
 * 行点按回调上抛 → 页面壳 requestChatRoom + requestTab(1)（与拆分前同序）。
 */
import { TeamRoom, formatChatTime } from '../../services/AtData';
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { GlassCard } from '../GlassCard';
import { roomsByActivityOf } from '../../services/home/homeCore';
import { activityPreviewOf } from '../../services/home/homeText';

@Component
export struct HomeActivityCard {
  aboutToAppear(): void {
  }

  @Prop rooms: TeamRoom[] = [];
  @Prop isDark: boolean = false;
  onOpenRoom: (roomId: string) => void = (): void => {};

  private activity(): TeamRoom[] {
    return roomsByActivityOf(this.rooms);
  }

  build() {
    GlassCard({ gapTop: 12 }) {
      Row() {
        Image($r('app.media.message_circle'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_tertiary'))
        Text(t($r('app.string.at_home_activity')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 6 })
      }
      .width('100%')
      if (this.activity().length === 0) {
        Text(t($r('app.string.at_home_activity_empty')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 8 })
      } else {
        ForEach(this.activity(), (r: TeamRoom) => {
          Row() {
            Text(r.name)
              .fontSize(UiTokens.fsCaption)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary_strong'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: 140 })
            Text(activityPreviewOf(r))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ left: 8 })
            Text(formatChatTime(r.lastTs))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .flexShrink(0)
            if (r.unread > 0) {
              Text(`${r.unread}`)
                .fontSize(UiTokens.fsChip)
                .fontColor(Color.White)
                .backgroundColor(accentColor(this.isDark))
                .borderRadius(8)
                .padding({ left: 6, right: 6, top: 0, bottom: 0 })
                .margin({ left: 6 })
                .flexShrink(0)
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .padding({ left: 8, right: 8, top: 7, bottom: 7 })
          .margin({ top: 8 })
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .onClick((): void => {
            this.onOpenRoom(r.roomId);
          })
        }, (r: TeamRoom): string => r.roomId)
      }
    }
  }
}
