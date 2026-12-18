/*
 * 通知中心 · 待决策分区（自 pages/NotificationCenterPage.ets 拆出；行为保持）。
 *
 * 置顶区：三源待办池（attention 决策 / 工作流中断 / 房间 @我）经 AtPending 池合并后的行 +
 * 本地已答历史（answered_history）；计数 = 三源 tally（与首页角标同源）。
 * 行形态、图标/色板/文案/间距与旧页逐字节同源；数据派生走 services/notifications/*。
 *
 * 状态同步：分区只收 @Prop（页面壳 @State 唯一事实源）+ 动作回调上抛；
 * 行内 @Builder 只接数据参数 (it/pool/rec)，状态一律经 this.* 读取（不按值传状态）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { formatChatTime } from '../../services/AtData';
import {
  AttentionAnsweredRecord,
  AttentionItem,
  attentionRowKeyOf
} from '../../services/AtAttention';
import { PendingItem } from '../../services/AtPending';
import {
  PendingRowModel,
  fmtFullTimeOf,
  answeredVisibleOf,
  pendingRowsVisibleOf,
  pendingTallyTotalOf
} from '../../services/notifications/notifCore';
import { pendingTitleOf } from '../../services/notifications/notifText';
import {
  NotifEmptyText,
  NotifErrorRow,
  NotifHistoryKindChip,
  NotifPendingKindChip,
  NotifSectionHeader,
  NotifSkeletonRow,
  NotifUnreadDot
} from './NotifAtoms';

@Component
export struct NotifAttentionSection {
  aboutToAppear(): void {
  }

  @Prop isDark: boolean = false;
  @Prop query: string = '';
  @Prop attentionLoading: boolean = true;
  @Prop attentionError: string = '';
  @Prop attentionDeployed: boolean = false;
  @Prop pendingRows: PendingRowModel[] = [];
  @Prop answeredRecords: AttentionAnsweredRecord[] = [];
  @Prop readKeys: string[] = [];
  onAnswer: (it: AttentionItem) => void = (_it: AttentionItem): void => {};
  onAttentionRoom: (it: AttentionItem) => void = (_it: AttentionItem): void => {};
  onProject: (projectId: string) => void = (_projectId: string): void => {};
  onPendingRoom: (roomId: string, eventId: string) => void = (_roomId: string, _eventId: string): void => {};

  private isRead(key: string): boolean {
    return this.readKeys.indexOf(key) >= 0;
  }

  // 待决策分区（置顶：三源待办池 attention 决策 / 工作流中断 / 房间 @我，
  // 对齐工作台插件 PendingPanel 形态；计数 = 三源 tally，与首页角标同源）
  build() {
    Column() {
    NotifSectionHeader({
      icon: $r('app.media.square_pen'),
      title: tf($r('app.string.at_notify_attn_title'), pendingTallyTotalOf()),
      hint: t($r('app.string.at_notify_attn_hint'))
    })
    if (this.attentionLoading) {
      NotifSkeletonRow()
    } else {
      if (this.attentionError.length > 0) {
        NotifErrorRow({
          msg: `${t($r('app.string.at_notify_attn_error'))}：${this.attentionError}`,
          muted: false
        })
      }
      if (pendingRowsVisibleOf(this.pendingRows, this.query).length === 0) {
        NotifEmptyText({
          msg: this.query.trim().length > 0
            ? t($r('app.string.at_search_empty'))
            : (!this.attentionDeployed ? t($r('app.string.at_notify_attn_undeployed'))
              : t($r('app.string.at_notify_attn_empty')))
        })
      } else {
        ForEach(pendingRowsVisibleOf(this.pendingRows, this.query), (row: PendingRowModel) => {
          if (row.attention !== null) {
            this.attentionRow(row.attention as AttentionItem, row.pool)
          } else if (row.pool.source === 'interrupt') {
            this.interruptPendingRow(row.pool)
          } else {
            this.mentionPendingRow(row.pool)
          }
        }, (row: PendingRowModel): string => `p:${row.pool.id}`)
      }
      // 已答段（插件 AttentionHistoryList 1:1：子标题恒显 + 空态「暂无已回答记录」；
      // 本地已答决策 answeredRecords，回答文本可回看；同受搜索词过滤）
      Text(t($r('app.string.at_notify_attn_answered')))
        .fontSize(UiTokens.fsCaption)
        .fontWeight(700)
        .fontColor($r('app.color.text_secondary'))
        .padding({
          left: UiTokens.pageHMargin + 4,
          right: UiTokens.pageHMargin + 4,
          top: 12,
          bottom: 6
        })
      if (answeredVisibleOf(this.answeredRecords, this.query).length === 0) {
        NotifEmptyText({ msg: t($r('app.string.at_notify_attn_history_empty')) })
      } else {
        ForEach(answeredVisibleOf(this.answeredRecords, this.query),
          (rec: AttentionAnsweredRecord, idx: number) => {
            this.answeredRow(rec, idx === 0)
          }, (rec: AttentionAnsweredRecord): string => `a:${rec.key}`)
      }
    }
    }
    .width('100%')
  }

  // 待处理聚合卡（插件 PendingPanel attention 卡 1:1：无边框卡 + kind Tag +
  // 标题 = question || (taskId | projectId||taskId) + 时间 11 次级 +
  // 动作左对齐：回答 primary / 去项目 default / 去房间 text）
  @Builder
  attentionRow(it: AttentionItem, pool: PendingItem) {
    Column() {
      Row() {
        if (!this.isRead(`a:${attentionRowKeyOf(it)}`)) {
          NotifUnreadDot({ isDark: this.isDark })
        }
        NotifPendingKindChip({ kind: pool.kind })
        Text(pendingTitleOf(pool))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 6 })
        Text(formatChatTime(pool.createdAt))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Row() {
        // 回答为瞬时动作 → 真按钮（带按压态）
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.at_notify_attn_answer')))
            .fontColor(Color.White)
            .fontSize(UiTokens.fsCaption)
        }
        .height(28)
        .padding({ left: 14, right: 14 })
        .borderRadius(8)
        .backgroundColor(accentColor(this.isDark))
        .onClick((): void => {
          this.onAnswer(it);
        })
        if (pool.projectId.length > 0) {
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(t($r('app.string.at_notify_pending_goto_project')))
              .fontColor($r('app.color.text_primary_strong'))
              .fontSize(UiTokens.fsCaption)
          }
          .height(28)
          .padding({ left: 14, right: 14 })
          .borderRadius(8)
          .backgroundColor($r('app.color.card_bg'))
          .border({ width: 1, color: $r('app.color.line') })
          .margin({ left: 6 })
          .onClick((): void => {
            this.onProject(pool.projectId);
          })
        }
        if (it.roomId.length > 0) {
          Row() {
            Image($r('app.media.message_circle'))
              .width(12)
              .height(12)
              .fillColor($r('app.color.text_secondary'))
            Text(t($r('app.string.at_notify_attn_goto_room')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: 4 })
          }
          .margin({ left: 6 })
          .onClick((): void => {
            this.onAttentionRoom(it);
          })
        }
      }
      .margin({ top: 6 })
      .alignItems(VerticalAlign.Center)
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
  }

  // 工作流中断行（插件 PendingPanel interrupt 卡 1:1：无边框卡 + interrupt Tag +
  // 标题公式 + 时间 11 次级 + 动作左对齐：去项目 default / 去房间 text；
  // 介入回复在项目中断横幅内完成）
  @Builder
  interruptPendingRow(p: PendingItem) {
    Column() {
      Row() {
        NotifPendingKindChip({ kind: 'interrupt' })
        Text(pendingTitleOf(p))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 6 })
        Text(formatChatTime(p.createdAt))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (p.projectId.length > 0 || p.roomId.length > 0) {
        Row() {
          if (p.projectId.length > 0) {
            Button({ type: ButtonType.Normal, stateEffect: true }) {
              Text(t($r('app.string.at_notify_pending_goto_project')))
                .fontColor($r('app.color.text_primary_strong'))
                .fontSize(UiTokens.fsCaption)
            }
            .height(28)
            .padding({ left: 14, right: 14 })
            .borderRadius(8)
            .backgroundColor($r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line') })
            .onClick((): void => {
              this.onProject(p.projectId);
            })
          }
          if (p.roomId.length > 0) {
            Row() {
              Image($r('app.media.message_circle'))
                .width(12)
                .height(12)
                .fillColor($r('app.color.text_secondary'))
              Text(t($r('app.string.at_notify_attn_goto_room')))
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_secondary'))
                .margin({ left: 4 })
            }
            .margin({ left: p.projectId.length > 0 ? 6 : 0 })
            .onClick((): void => {
              this.onPendingRoom(p.roomId, '');
            })
          }
        }
        .margin({ top: 6 })
        .alignItems(VerticalAlign.Center)
      }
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
  }

  // 房间 @我行（插件 PendingPanel mention 卡 1:1：无边框卡 + @你 Tag +
  // 标题公式 + 时间 11 次级 + 动作左对齐：去房间 text → 房间并定位消息）
  @Builder
  mentionPendingRow(p: PendingItem) {
    Column() {
      Row() {
        NotifPendingKindChip({ kind: 'mention' })
        Text(pendingTitleOf(p))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 6 })
        Text(formatChatTime(p.createdAt))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (p.roomId.length > 0) {
        Row() {
          Image($r('app.media.message_circle'))
            .width(12)
            .height(12)
            .fillColor($r('app.color.text_secondary'))
          Text(t($r('app.string.at_notify_attn_goto_room')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 4 })
        }
        .margin({ top: 6 })
        .onClick((): void => {
          this.onPendingRoom(p.roomId, p.eventId);
        })
      }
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
  }

  // 已答历史行（插件 AttentionHistoryList 行 1:1：卡 r8 / p8·12 / gap6；
  // 首行 = 时间 12 mono 次级 + kind Tag + taskId 12 mono 主色 max260 + 回答 12 主色；
  // 次行 = 依据 11 次级 max320；移动端两行排版为刻意适配；first = 首行免 top 间距）
  @Builder
  answeredRow(rec: AttentionAnsweredRecord, first: boolean) {
    Column() {
      Row() {
        Text(fmtFullTimeOf(rec.answeredAt))
          .fontSize(UiTokens.fsCaption)
          .fontFamily('monospace')
          .fontColor($r('app.color.text_secondary'))
          .flexShrink(0)
        Row() {
          NotifHistoryKindChip({ kind: rec.kind })
        }
        .margin({ left: 6 })
        Text(rec.taskId)
          .fontSize(UiTokens.fsCaption)
          .fontFamily('monospace')
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 6 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Row() {
        Text(rec.answer)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (rec.basis.length > 0) {
          Text(`${t($r('app.string.at_notify_attn_basis_prefix'))}${rec.basis}`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: '50%' })
            .margin({ left: 8 })
        }
      }
      .width('100%')
      .margin({ top: 4 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .backgroundColor($r('app.color.card_glass'))
    .border({ width: 1, color: $r('app.color.line') })
    .borderRadius(8)
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .margin({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: first ? 0 : 6 })
  }
}
