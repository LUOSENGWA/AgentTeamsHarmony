/*
 * Worker 详情 · 审批四模式（OFF/AUTO/SMART/STRICT；自 components/team/TeamWorkerDetail.ets 行为保持拆出）。
 *
 * 状态同步：approvalLevel/approvalLoading/approvalNote/busy/runtime/isDark 经 @Prop 传入（取数、写路径
 * busy 互斥、401/403 与 upstreamGone 错误文案、setApproval 后乐观回写与 toast 仍在页面壳）；
 * 非 qwenpaw（runtimeGated）→ 只显运行时提示、不显四模式（与拆分前同口径）。
 * 选中 chip 点按回调上抛 → 页面壳 setApproval(level)（同值不重复提交，与拆分前一致）。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { runtimeGated } from '../team/TeamHelpers';
import { runtimeNoticeTextOf } from '../../services/worker-detail/workerDetailText';

@Component
export struct WorkerDetailApproval {
  aboutToAppear(): void {
  }

  @Prop approvalLevel: string = '';
  @Prop approvalLoading: boolean = false;
  @Prop approvalNote: string = '';
  @Prop busy: string = '';
  @Prop runtime: string = '';
  @Prop isDark: boolean = false;
  onPick: (level: string) => void = (): void => {};

  @Builder
  approvalChip(level: string) {
    // 选中态 = accent 底（Row+onClick 口径，不挂 Toggle 内部开关态）
    Row() {
      Text(level)
        .fontSize(UiTokens.fsSecondary)
        .fontColor(this.approvalLevel === level ? Color.White : $r('app.color.text_secondary'))
    }
    .layoutWeight(1)
    .height(44)
    .padding(0)
    .borderRadius(22)
    .backgroundColor(this.approvalLevel === level
      ? accentColor(this.isDark) : $r('app.color.card_surface'))
    .alignItems(VerticalAlign.Center)
    .justifyContent(FlexAlign.Center)
    .enabled(this.busy.length === 0 && !this.approvalLoading)
    .onClick((): void => {
      if (this.approvalLevel !== level) {
        this.onPick(level);
      }
    })
  }

  build() {
    // 审批四模式
    Column() {
      Row() {
        Text(t($r('app.string.at_team_approval')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
        if (this.approvalLoading) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color($r('app.color.text_tertiary'))
            .margin({ left: 8 })
        }
      }
      .width('100%')
      .margin({ top: 12 })
      if (runtimeGated(this.runtime)) {
        Text(runtimeNoticeTextOf(this.runtime))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
          .margin({ top: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
      } else {
        if (this.approvalNote.length > 0) {
          Text(this.approvalNote)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_warning'))
            .width('100%')
            .margin({ top: 6 })
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        Row({ space: 8 }) {
          this.approvalChip('OFF')
          this.approvalChip('AUTO')
          this.approvalChip('SMART')
          this.approvalChip('STRICT')
        }
        .width('100%')
        .margin({ top: 8 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
