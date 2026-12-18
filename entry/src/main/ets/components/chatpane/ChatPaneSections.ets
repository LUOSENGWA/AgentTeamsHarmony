/*
 * 聊天 Tab 分区区（自 ChatPane.ets 拆出）：
 * 邀请 / 置顶 / @提及 / 收藏 四个分区 + sectionHeader（图标 + 标题 + 计数）。
 * 各区房间由壳按筛选/排序派生（置顶与收藏从主列表摘出避免重复，Web TeamOverview 同构），
 * 经 ChatSectionBag 传入；行渲染复用窄列列表族的 RoomRow（与主列表同行型；
 * 行 key = 展示签名 roomKeyOf + 前缀，签名变即重建行）；
 * 邀请动作经袋内回调返回壳。
 */
import { uiMaterial } from '@kit.ArkUI';
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import { accentColor } from '../../theme/Accent';
import { TeamRoom, InviteRoom } from '../../services/AtData';
import { stripColor, avatarInitial } from '../ChatRoomData';
import { ChatRoomRowCtx } from './ChatPaneRoomList';
import { RoomRow, roomKeyOf, rowItem } from './ChatPaneRowBits';

class SectionHeaderParam {
  icon: Resource = $r('app.media.folder');
  title: string = '';
  hint: string = '';
}

// 分区状态袋（各区房间由壳派生，行上下文共享，邀请动作经回调返回壳）
export class ChatSectionBag {
  isDark: boolean = false;
  invites: InviteRoom[] = [];
  inviteBusy: string = '';
  pinnedList: TeamRoom[] = [];
  mentionList: TeamRoom[] = [];
  favList: TeamRoom[] = [];
  rowCtx: ChatRoomRowCtx = new ChatRoomRowCtx();
  onInvAccept: (inv: InviteRoom) => void = (): void => {};
  onInvReject: (inv: InviteRoom) => void = (): void => {};
}

// 邀请分区
@Builder
export function invitesSection(s: ChatSectionBag) {
  if (s.invites.length > 0) {
    sectionHeader({
      icon: $r('app.media.mail'),
      title: t($r('app.string.at_chat_section_invites')),
      hint: tf($r('app.string.at_chat_section_count'), s.invites.length)
    })
    ForEach(s.invites, (inv: InviteRoom): void => {
      Row() {
        Column() {
          Text(avatarInitial(inv.name))
            .fontSize(UiTokens.fsBody)
            .fontColor(Color.White)
        }
        .width(38)
        .height(38)
        .borderRadius(19)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(stripColor(inv.roomId))
        Column() {
          Text(inv.name)
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(tf($r('app.string.at_chat_invite_hint'), inv.inviter))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 10 })
        .layoutWeight(1)
        // 拒绝/接受为瞬时动作 → 真按钮（带按压态）；busy 沿用既有底色降级
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.at_chat_reject')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
        }
        .height(30)
        .padding({ left: 12, right: 12 })
        .borderRadius(8)
        .backgroundColor(s.inviteBusy === inv.roomId ? $r('app.color.card_bg') : $r('app.color.card_glass'))
        .onClick((): void => {
          s.onInvReject(inv);
        })
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.at_chat_accept')))
            .fontSize(UiTokens.fsCaption)
            .fontColor(Color.White)
        }
        .height(30)
        .padding({ left: 12, right: 12 })
        .borderRadius(8)
        .margin({ left: 8 })
        .backgroundColor(s.inviteBusy === inv.roomId ? $r('app.color.card_bg') : accentColor(s.isDark))
        .onClick((): void => {
          s.onInvAccept(inv);
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: UiTokens.pageHMargin + 4, right: UiTokens.pageHMargin + 4, top: 4, bottom: 4 })
    }, (inv: InviteRoom): string => `inv-${inv.roomId}`)
  }
}

// 置顶分区（行长按「置顶」；优先级高于收藏，主列表剔除不重复）
@Builder
export function pinnedSection(s: ChatSectionBag) {
  if (s.pinnedList.length > 0) {
    sectionHeader({
      icon: $r('app.media.pin'),
      title: t($r('app.string.at_chat_section_pinned')),
      hint: tf($r('app.string.at_chat_section_count'), s.pinnedList.length)
    })
    ForEach(s.pinnedList, (r: TeamRoom): void => {
      RoomRow({ item: rowItem(s.rowCtx, r) })
    }, (r: TeamRoom): string => `pin-${roomKeyOf(s.rowCtx, r)}`)
  }
}

// @提及分区
@Builder
export function mentionsSection(s: ChatSectionBag) {
  if (s.mentionList.length > 0) {
    sectionHeader({
      icon: $r('app.media.message_square'),
      title: t($r('app.string.at_chat_section_mentions')),
      hint: ''
    })
    ForEach(s.mentionList, (r: TeamRoom): void => {
      RoomRow({ item: rowItem(s.rowCtx, r) })
    }, (r: TeamRoom): string => `men-${roomKeyOf(s.rowCtx, r)}`)
  }
}

// 收藏分区（置顶；主列表剔除收藏不重复——Element Favourites 分区语义）
@Builder
export function favoritesSection(s: ChatSectionBag) {
  if (s.favList.length > 0) {
    sectionHeader({
      icon: $r('app.media.star'),
      title: t($r('app.string.at_chat_section_favorites')),
      hint: tf($r('app.string.at_chat_section_count'), s.favList.length)
    })
    ForEach(s.favList, (r: TeamRoom): void => {
      RoomRow({ item: rowItem(s.rowCtx, r) })
    }, (r: TeamRoom): string => `fav-${roomKeyOf(s.rowCtx, r)}`)
  }
}

@Builder
export function sectionHeader(p: SectionHeaderParam) {
  Row() {
    Image(p.icon)
      .width(14)
      .height(14)
      .fillColor($r('app.color.text_secondary'))
    Text(p.title)
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(FontWeight.Bold)
      .fontColor($r('app.color.text_primary_strong'))
      .margin({ left: 6 })
    if (p.hint.length > 0) {
      Text(p.hint)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ left: 6 })
    }
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
  .padding({ left: UiTokens.pageHMargin + 4, right: UiTokens.pageHMargin + 4, top: 14 })
}
