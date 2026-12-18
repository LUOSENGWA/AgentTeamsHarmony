/*
 * 首页 · 待审批卡（自 components/HomePane.ets 行为保持拆出）。
 *
 * 状态同步：approvals 经 @Prop 传入（30s 轮询 + 通知事件触发刷新仍由页面壳负责；乐观移除也在壳）；
 * 批准/拒绝回调上抛页面 handleApproval（busy 互斥、sendApprovalDecision、乐观移除、单次补拉均在壳）。
 * 行键/标题/严重度/摘要/meta 走 services/home/homeCore + homeText（与拆分前内联表达式逐条等价）。
 */
import { RoomApproval } from '../../services/AtData';
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { GlassCard } from '../GlassCard';
import {
  approvalKeyOf,
  approvalMetaOf,
  approvalSeverityOf,
  approvalSummaryOf,
  approvalTitleOf
} from '../../services/home/homeCore';
import { approvalBadgeOf, sevColorOf } from '../../services/home/homeText';

@Component
export struct HomeApprovalCard {
  aboutToAppear(): void {
  }

  @Prop approvals: RoomApproval[] = [];
  @Prop isDark: boolean = false;
  onDecision: (item: RoomApproval, approve: boolean) => void = (): void => {};

  build() {
    GlassCard({ gapTop: 12 }) {
      Row() {
        Text(t($r('app.string.at_home_approvals')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
        if (this.approvals.length > 0) {
          Text(approvalBadgeOf(this.approvals))
            .fontSize(UiTokens.fsChip)
            .fontColor(Color.White)
            .backgroundColor($r('app.color.status_warning'))
            .borderRadius(9)
            .height(18)
            .padding({ left: 6, right: 6 })
            .margin({ left: 8 })
        }
      }
      .width('100%')
      if (this.approvals.length === 0) {
        Text(t($r('app.string.at_home_approvals_empty')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 8 })
      } else {
        ForEach(this.approvals, (item: RoomApproval) => {
          Column() {
            Row() {
              Circle()
                .width(8)
                .height(8)
                .fill(sevColorOf(approvalSeverityOf(item)))
              Text(approvalTitleOf(item))
                .fontSize(UiTokens.fsBody)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary_strong'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
                .margin({ left: 6 })
            }
            .width('100%')
            Row() {
              Text(approvalMetaOf(item))
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_tertiary'))
            }
            .width('100%')
            .margin({ top: 3 })
            Text(approvalSummaryOf(item))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 4 })
              .width('100%')
            Row() {
              // 批准/拒绝为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
              Button({ type: ButtonType.Normal, stateEffect: true }) {
                Text(t($r('app.string.at_home_approve')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor(Color.White)
              }
              .padding(0)
              .height(30)
              .borderRadius(8)
              .backgroundColor(accentColor(this.isDark))
              .onClick((): void => {
                this.onDecision(item, true);
              })
              Button({ type: ButtonType.Normal, stateEffect: true }) {
                Text(t($r('app.string.at_home_deny')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor(Color.White)
              }
              .padding(0)
              .height(30)
              .borderRadius(8)
              .margin({ left: 10 })
              .backgroundColor($r('app.color.status_error'))
              .onClick((): void => {
                this.onDecision(item, false);
              })
            }
            .width('100%')
            .justifyContent(FlexAlign.End)
            .margin({ top: 8 })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .margin({ top: 8 })
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(8)
        }, (item: RoomApproval): string => approvalKeyOf(item))
      }
    }
  }
}
