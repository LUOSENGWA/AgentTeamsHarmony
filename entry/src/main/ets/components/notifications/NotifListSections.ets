/*
 * 通知中心 · 列表分区（邀请 / 待审批请求 / 任务进展 / 房间 @我）（自
 * pages/NotificationCenterPage.ets 拆出；行为保持）。
 *
 * 四分区与旧页逐字节同源：分区标题/空态/错误态/骨架、行形态、图标/色板/文案/间距；
 * 过滤与时间/状态派生走 services/notifications/*。
 *
 * 状态同步：分区只收 @Prop（页面壳 @State 唯一事实源）+ 动作回调上抛；
 * 行内 @Builder 只接数据参数 (inv/item/m/ev)，状态一律经 this.* 读取（不按值传状态）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { GlassCard } from '../GlassCard';
import {
  InviteRoom,
  RoomApproval,
  RoomMention,
  WorkflowEvent,
  formatChatTime,
  senderShort
} from '../../services/AtData';
import {
  apprKeyOf,
  mentionKeyOf,
  approvalsVisibleOf,
  invitesVisibleOf,
  mentionsVisibleOf,
  workflowsVisibleOf
} from '../../services/notifications/notifCore';
import {
  aTimeOf,
  inviteMetaOf,
  mTimeOf,
  wfStateColorOf,
  wfStateSubOf
} from '../../services/notifications/notifText';
import {
  NotifEmptyText,
  NotifErrorRow,
  NotifSectionHeader,
  NotifSkeletonRow,
  NotifUnreadDot
} from './NotifAtoms';

@Component
export struct NotifInvitesSection {
  aboutToAppear(): void {
  }

  @Prop isDark: boolean = false;
  @Prop query: string = '';
  @Prop invites: InviteRoom[] = [];
  @Prop readKeys: string[] = [];
  onInviteTap: (inv: InviteRoom) => void = (_inv: InviteRoom): void => {};

  private isRead(key: string): boolean {
    return this.readKeys.indexOf(key) >= 0;
  }

  // 邀请分区（插件 parity：无邀请 → 整段（含标题）不渲染）
  build() {
    Column() {
      if (this.invites.length > 0) {
        NotifSectionHeader({
          icon: $r('app.media.mail'),
          title: tf($r('app.string.at_inbox_invites'), this.invites.length),
          hint: t($r('app.string.at_inbox_invites_hint'))
        })
        if (invitesVisibleOf(this.invites, this.query).length === 0) {
          NotifEmptyText({ msg: t($r('app.string.at_search_empty')) })
        } else {
          ForEach(invitesVisibleOf(this.invites, this.query), (inv: InviteRoom) => {
            this.inviteRow(inv)
          }, (inv: InviteRoom): string => inv.roomId)
        }
      }
    }
    .width('100%')
  }

  // 邀请行（插件邀请卡 1:1：accent40 边 + accent8 底 / r10 / p8·12 / 名称 13/700 t.text
  // max60% / 邀请人 meta 11.5 次级 / 去处理 12/600 accent；点 → 聊天页签处理，接受/拒绝 UI 在聊天页）
  @Builder
  inviteRow(inv: InviteRoom) {
    Column() {
      Row() {
        if (!this.isRead(`i:${inv.roomId}`)) {
          NotifUnreadDot({ isDark: this.isDark })
        }
        Text(inv.name)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '60%' })
        Text(inviteMetaOf(inv))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .margin({ left: 8 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${t($r('app.string.at_inbox_invite_goto'))} ▸`)
          .fontSize(UiTokens.fsCaption)
          .fontWeight(600)
          .fontColor(accentColor(this.isDark))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .backgroundColor($r('app.color.accent_soft_bg'))
    .border({ width: 1, color: $r('app.color.accent_soft_border') })
    .borderRadius(10)
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .margin({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 12 })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 6 })))
    .animation({ duration: 200, curve: Curve.EaseOut })
    .onClick((): void => {
      this.onInviteTap(inv);
    })
  }
}

@Component
export struct NotifApprovalsSection {
  aboutToAppear(): void {
  }

  @Prop isDark: boolean = false;
  @Prop query: string = '';
  @Prop approvals: RoomApproval[] = [];
  @Prop approvalsError: string = '';
  @Prop approvalBusy: string = '';
  @Prop readKeys: string[] = [];
  onApproval: (item: RoomApproval, approve: boolean) => void =
    (_item: RoomApproval, _approve: boolean): void => {};
  onApprovalGoRoom: (item: RoomApproval) => void = (_item: RoomApproval): void => {};

  private isRead(key: string): boolean {
    return this.readKeys.indexOf(key) >= 0;
  }

  build() {
    Column() {
      NotifSectionHeader({
        icon: $r('app.media.shield_check'),
        title: tf($r('app.string.at_inbox_appr_title'), this.approvals.length),
        hint: t($r('app.string.at_inbox_appr_hint'))
      })
      if (this.approvalsError.length > 0) {
        NotifErrorRow({
          msg: `${t($r('app.string.at_inbox_appr_error'))}：${this.approvalsError}`,
          muted: true
        })
      } else if (approvalsVisibleOf(this.approvals, this.query).length === 0) {
        NotifEmptyText({
          msg: this.query.trim().length > 0
            ? t($r('app.string.at_search_empty'))
            : t($r('app.string.at_inbox_appr_empty'))
        })
      } else {
        ForEach(approvalsVisibleOf(this.approvals, this.query), (item: RoomApproval) => {
          this.approvalRow(item)
        }, (item: RoomApproval): string => apprKeyOf(item))
      }
    }
    .width('100%')
  }

  // 待审批请求行（插件审批卡 1:1：danger35 边 / cardBg 底 / r10 / p8·12 /
  // 房间 600 t.text max50% + 发送人 600 + 时间 11.5 次级 / body 12.5 次级 clamp2 /
  // 批准 primary small（√ 12）+ 拒绝 danger small（× 12）+ 去房间 text 11.5）
  @Builder
  approvalRow(item: RoomApproval) {
    Column() {
      Row() {
        if (!this.isRead(apprKeyOf(item))) {
          NotifUnreadDot({ isDark: this.isDark })
        }
        Text(item.roomName.length > 0 ? item.roomName : item.roomId)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor(accentColor(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '50%' })
        Text(senderShort(item.sender))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 8 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Blank()
        Text(aTimeOf(item))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Text(item.body)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 2 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .wordBreak(WordBreak.BREAK_ALL)
      Row() {
        // 批准/拒绝为瞬时动作 → 真按钮（带按压态）；busy 沿用既有底色降级
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 4 }) {
            Image($r('app.media.check'))
              .width(12)
              .height(12)
              .fillColor(Color.White)
            Text(t($r('app.string.at_home_approve')))
              .fontColor(Color.White)
              .fontSize(UiTokens.fsCaption)
          }
          .alignItems(VerticalAlign.Center)
        }
        .height(30)
        .padding({ left: 14, right: 14 })
        .borderRadius(8)
        .backgroundColor(this.approvalBusy === apprKeyOf(item) ? $r('app.color.card_bg') : accentColor(this.isDark))
        .onClick((): void => {
          this.onApproval(item, true);
        })
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: 4 }) {
            Image($r('app.media.x'))
              .width(12)
              .height(12)
              .fillColor(Color.White)
            Text(t($r('app.string.at_home_deny')))
              .fontColor(Color.White)
              .fontSize(UiTokens.fsCaption)
          }
          .alignItems(VerticalAlign.Center)
        }
        .height(30)
        .padding({ left: 14, right: 14 })
        .borderRadius(8)
        .margin({ left: 6 })
        .backgroundColor(this.approvalBusy === apprKeyOf(item) ? $r('app.color.card_bg') : $r('app.color.status_error'))
        .onClick((): void => {
          this.onApproval(item, false);
        })
        Row() {
          Image($r('app.media.message_circle'))
            .width(12)
            .height(12)
            .fillColor($r('app.color.text_secondary'))
          Text(t($r('app.string.at_inbox_goto_room')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 4 })
        }
        .margin({ left: 6 })
        .onClick((): void => {
          this.onApprovalGoRoom(item);
        })
      }
      .width('100%')
      .margin({ top: 6 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .backgroundColor($r('app.color.card_glass'))
    .border({ width: 1, color: $r('app.color.appr_card_border') })
    .borderRadius(UiTokens.cardRadius)
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .margin({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 12 })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 6 })))
    .animation({ duration: 200, curve: Curve.EaseOut })
  }
}

@Component
export struct NotifWorkflowSection {
  aboutToAppear(): void {
  }

  @Prop isDark: boolean = false;
  @Prop query: string = '';
  @Prop workflows: WorkflowEvent[] = [];
  onWorkflowTap: (ev: WorkflowEvent) => void = (_ev: WorkflowEvent): void => {};

  build() {
    Column() {
      NotifSectionHeader({
        icon: $r('app.media.activity'),
        title: t($r('app.string.at_home_stat_workflow')),
        hint: this.workflows.length > 0 ? tf($r('app.string.at_home_wf_total'), this.workflows.length) : ''
      })
      if (workflowsVisibleOf(this.workflows, this.query).length === 0) {
        NotifEmptyText({
          msg: this.query.trim().length > 0
            ? t($r('app.string.at_search_empty'))
            : t($r('app.string.at_home_wf_empty'))
        })
      } else {
        ForEach(workflowsVisibleOf(this.workflows, this.query), (ev: WorkflowEvent) => {
          this.taskProgressRow(ev)
        }, (ev: WorkflowEvent): string =>
          ev.runId.length > 0 ? ev.runId : `${ev.roomId}-${ev.ts}`)
      }
    }
    .width('100%')
  }

  // 任务进展行（工作流状态变化 → 直达工作流视图）
  @Builder
  taskProgressRow(ev: WorkflowEvent) {
    GlassCard({
      gapTop: 12,
      padV: 8,
      padH: 12,
      onTap: (): void => {
        this.onWorkflowTap(ev);
      }
    }) {
      Column() {
        Row() {
          Circle()
            .width(8)
            .height(8)
            .fill(wfStateColorOf(ev.status))
          Text(ev.title.length > 0 ? ev.title : ev.runId)
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .margin({ left: 8 })
          Text(formatChatTime(ev.ts))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 8 })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        if (wfStateSubOf(ev).length > 0) {
          Text(wfStateSubOf(ev))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')
      .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 6 })))
      .animation({ duration: 200, curve: Curve.EaseOut })
    }
  }
}

@Component
export struct NotifMentionsSection {
  aboutToAppear(): void {
  }

  @Prop isDark: boolean = false;
  @Prop query: string = '';
  @Prop mentions: RoomMention[] = [];
  @Prop mentionsLoading: boolean = true;
  @Prop mentionsError: string = '';
  @Prop readKeys: string[] = [];
  onMentionTap: (m: RoomMention) => void = (_m: RoomMention): void => {};

  private isRead(key: string): boolean {
    return this.readKeys.indexOf(key) >= 0;
  }

  build() {
    Column() {
      NotifSectionHeader({
        icon: $r('app.media.message_circle'),
        title: t($r('app.string.at_inbox_mentions')),
        hint: t($r('app.string.at_inbox_mentions_hint'))
      })
      if (this.mentionsLoading) {
        NotifSkeletonRow()
      } else if (this.mentionsError.length > 0) {
        NotifErrorRow({
          msg: `${t($r('app.string.at_inbox_mentions_error'))}：${this.mentionsError}`,
          muted: true
        })
      } else if (mentionsVisibleOf(this.mentions, this.query).length === 0) {
        NotifEmptyText({
          msg: this.query.trim().length > 0
            ? t($r('app.string.at_search_empty'))
            : t($r('app.string.at_inbox_mentions_empty'))
        })
      } else {
        ForEach(mentionsVisibleOf(this.mentions, this.query), (m: RoomMention) => {
          this.mentionRow(m)
        }, (m: RoomMention, idx: number): string => mentionKeyOf(m) || `${m.roomId}-${idx}`)
      }
    }
    .width('100%')
  }

  // 房间通知行（点 → 跳房间并定位消息）
  @Builder
  mentionRow(m: RoomMention) {
    Column() {
      Row() {
        if (!this.isRead(mentionKeyOf(m))) {
          NotifUnreadDot({ isDark: this.isDark })
        }
        Text(m.roomName.length > 0 ? m.roomName : m.roomId)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor(accentColor(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '55%' })
        Text(senderShort(m.sender))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 8 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Blank()
        Text(mTimeOf(m))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Text(m.body)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 2 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .backgroundColor($r('app.color.card_glass'))
    .border({ width: 1, color: $r('app.color.line') })
    .borderRadius(UiTokens.cardRadius)
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .margin({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 12 })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 6 })))
    .animation({ duration: 200, curve: Curve.EaseOut })
    .onClick((): void => {
      this.onMentionTap(m);
    })
  }
}
