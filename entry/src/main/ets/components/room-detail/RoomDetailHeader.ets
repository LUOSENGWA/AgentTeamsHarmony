/*
 * 房间详情 · 房间头 + 刷新失败 banner（自 pages/RoomDetailPage.ets 的 build() 房间头
 * Row 与 infoRefreshBanner @Builder 行为保持拆出）。
 *
 * 状态同步：roomId/roomName/memberCount/showRefreshBanner/infoErr 经 @Prop（壳 @State
 * 唯一事实源）。头：色圆头像 + 名称（长名两行）+ 成员数；banner：保留旧数据，只提示最新
 * 一次刷新失败（首次加载失败不显 banner，由「设置」组错误行承载）。样式与旧页逐字节同源。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { avatarInitial, stripColor } from '../ChatRoomData';

@Component
export struct RoomDetailHeader {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop roomId: string = '';
  @Prop roomName: string = '';
  @Prop memberCount: number = 0;
  @Prop showRefreshBanner: boolean = false;
  @Prop infoErr: string = '';

  build() {
    Column() {
      // 房间头：色圆头像 + 名称（长名两行）+ 成员数
      Row({ space: 12 }) {
        Stack() {
          Circle()
            .width(56)
            .height(56)
            .fill(stripColor(this.roomId))
          Text(avatarInitial(this.roomName.length > 0 ? this.roomName : this.roomId))
            .fontSize(20)
            .fontColor(Color.White)
        }
        Column({ space: 4 }) {
          Text(this.roomName.length > 0 ? this.roomName : t($r('app.string.at_chat_room_fallback')))
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary_strong'))
            .width('100%')
            // 群名不截断：长名整段自动换行，不出省略号、不超屏宽。
            // 注意：maxLines(0) 语义不可靠（观察到候选框里塌成 0 高），需要不限行时
            // 直接不设 maxLines（默认不限），只保留 wordBreak。

            .wordBreak(WordBreak.BREAK_ALL)
          if (this.memberCount > 0) {
            Text(tf($r('app.string.at_chat_members'), this.memberCount))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 16 })

      // 刷新失败 banner（对齐插件 RoomInfoDrawer：旧数据保留在页上，banner 只提示
      // 最新一次刷新失败；首次加载失败不显 banner，由「设置」组错误行承载）
      if (this.showRefreshBanner) {
        Text(tf($r('app.string.at_room_refresh_failed'), this.infoErr))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .wordBreak(WordBreak.BREAK_ALL)
          .width('100%')
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
          .backgroundColor($r('app.color.error_soft_bg'))
          .border({ width: 1, color: $r('app.color.error_soft_border') })
          .borderRadius(6)
          .margin({ bottom: 16 })
      }
    }
    .width('100%')
  }
}
