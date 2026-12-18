/*
 * 房间详情 · 成员组（自 pages/RoomDetailPage.ets 的 build() 成员 IosGroup +
 * detailMemberRow/roleChip 行为保持拆出）。
 *
 * 状态同步：members/roomId/userId/memberCount/memberLoading/memberErr/roomInfo 经 @Prop
 * （壳 @State 唯一事实源）；重试回调上抛给壳。行渲染沿用 memberListFor（成员表缺失回退短名）
 * 与 roomMemberRoleOf（power 角色；roomInfo 未取到 → member 不显 chip）；role chip 走
 * RoomRoleChip 组件。成员组常显（不再以 memberCount>0 门控）；加载/失败重试/空三态与成员面板同口径。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { RoomInfo } from '../../services/AtChat';
import { IosGroup, IosRow } from '../IosList';
import { MemberListItem, avatarInitial, memberListFor, stripColor } from '../ChatRoomData';
import { roomMemberRoleOf } from '../../services/room-detail/roomDetailCore';
import { RoomLoadErrorRow, RoomRoleChip } from './RoomDetailRows';

@Component
export struct RoomDetailMembersGroup {
  aboutToAppear(): void {
  }

  @Prop members: Record<string, Object> = {};
  @Prop roomId: string = '';
  @Prop userId: string = '';
  @Prop memberCount: number = 0;
  @Prop memberLoading: boolean = false;
  @Prop memberErr: string = '';
  @Prop roomInfo: RoomInfo | null = null;

  onRetry: () => void = (): void => {};

  private roleOf(mxid: string): string {
    return roomMemberRoleOf(this.roomInfo, mxid);
  }

  // 成员行（对齐插件 RoomInfoDrawer 成员块：30 色圆头像 + 名 13/600 主色 +
  // power 角色 chip（owner 橙 / moderator 蓝三件套，member 不显）+（我）+ mxid mono 11 次色）
  @Builder
  detailMemberRow(it: MemberListItem) {
    Column() {
      Row({ space: 10 }) {
        Stack() {
          Circle()
            .width(30)
            .height(30)
            .fill(stripColor(it.mxid))
          Text(avatarInitial(it.label))
            .fontSize(12)
            .fontColor(Color.White)
        }
        Column({ space: 2 }) {
          Row() {
            Text(it.label)
              .fontSize(UiTokens.fsSecondary)
              .fontWeight(600)
              .fontColor($r('app.color.text_primary_strong'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (it.isSelf) {
              Text(t($r('app.string.at_me_suffix')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
                .margin({ left: 4 })
                .flexShrink(0)
            }
            if (this.roleOf(it.mxid) !== 'member') {
              RoomRoleChip({ role: this.roleOf(it.mxid) })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          Text(it.mxid)
            .fontFamily('monospace')
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 8, bottom: 8 })
      .backgroundColor($r('app.color.card_surface'))
      Divider()
        .color($r('app.color.line'))
        .strokeWidth(0.5)
    }
    .width('100%')
  }

  build() {
    // 成员组常显（对齐插件 RoomInfoDrawer 成员块：标题「成员（N 人）」；空房给
    // 「暂无成员」行，与插件 暂无成员 态同）；加载/失败重试三态与成员面板同口径。
    // 列表盘点：成员数受团队 worker 数约束（无代码上限），
    // 但本段是页内滚动中的 IosGroup 分组；改 List 会让单个分组独立滚动 = 交互变更，保留 ForEach
    IosGroup({ title: tf($r('app.string.at_room_members_title'), this.memberCount) }) {
      if (this.memberLoading) {
        IosRow({
          showIcon: false,
          label: t($r('app.string.common_loading')),
          tappable: false
        })
      } else if (this.memberErr.length > 0 && Object.keys(this.members).length === 0) {
        RoomLoadErrorRow({
          title: t($r('app.string.at_room_members_failed')),
          msg: this.memberErr
        })
        IosRow({
          showIcon: false,
          label: t($r('app.string.common_retry')),
          tappable: true,
          showChevron: false,
          onPress: (): void => {
            this.onRetry();
          }
        })
      } else if (Object.keys(this.members).length === 0) {
        IosRow({
          showIcon: false,
          label: t($r('app.string.at_room_no_members')),
          tappable: false
        })
      } else {
        ForEach(memberListFor(this.members, this.roomId, this.userId), (it: MemberListItem): void => {
          this.detailMemberRow(it)
        }, (it: MemberListItem): string => it.mxid)
      }
    }
  }
}
