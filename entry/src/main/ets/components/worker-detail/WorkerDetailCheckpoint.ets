/*
 * Worker 详情 · 检查点卡（折叠/展开 + 六态：loading / nonsupport / unavailable / upgrade / error / ok；
 * 自 components/team/TeamWorkerDetail.ets 行为保持拆出）。
 *
 * 状态同步：cpOpen/cpState/cpText/cpNodes/cpAutoOn/cpAutoN/cpSnapN/cpSafetyN/cpTotalN 全部经 @Prop
 * 传入（检查点状态仍在页面壳：点开才拨号、workerName 切换复位、非 qwenpaw 直接 nonsupport、代际门
 * `workerName !== name` 丢弃迟到响应均在壳）。点击折叠/展开与首次拨号走 onToggle 回调回壳
 * （壳内 toggleCheckpoint 逐行等价旧 onClick）。kind 标签/标题截断走 workerDetailText/Core。
 */
import { CheckpointNode } from '../../services/AtTeam';
import { shortTimeOf } from '../../services/AtTeam';
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { chipTag } from '../team/TeamHelpers';
import { cpSubjectOf } from '../../services/worker-detail/workerDetailCore';
import { cpKindLabelOf } from '../../services/worker-detail/workerDetailText';

@Component
export struct WorkerDetailCheckpoint {
  aboutToAppear(): void {
  }

  @Prop cpOpen: boolean = false;
  @Prop cpState: string = '';
  @Prop cpText: string = '';
  @Prop cpNodes: CheckpointNode[] = [];
  @Prop cpAutoOn: boolean = false;
  @Prop cpAutoN: number = 0;
  @Prop cpSnapN: number = 0;
  @Prop cpSafetyN: number = 0;
  @Prop cpTotalN: number = 0;
  @Prop isDark: boolean = false;
  onToggle: () => void = (): void => {};

  // 检查点卡
  build() {
    Column() {
      Row() {
        Image(this.cpOpen ? $r('app.media.chevron_down') : $r('app.media.chevron_right'))
          .width(12)
          .height(12)
          .fillColor($r('app.color.text_tertiary'))
        Text(t($r('app.string.at_team_checkpoint')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 4 })
        if (this.cpState === 'ok' && this.cpTotalN > 0) {
          chipTag(tf($r('app.string.at_team_cp_count'), this.cpTotalN),
            $r('app.color.card_surface'), $r('app.color.text_tertiary'))
        }
        if (this.cpState === 'nonsupport') {
          chipTag(t($r('app.string.at_team_cp_qwenpaw_only')), $r('app.color.card_surface'),
            $r('app.color.text_tertiary'))
        }
      }
      .width('100%')
      .padding({ top: 13, bottom: 13 })
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.onToggle();
      })
      if (this.cpOpen && this.cpState.length > 0) {
        this.checkpointBody()
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 12, left: 30 })
  }

  @Builder
  checkpointBody() {
    if (this.cpState === 'loading') {
      Text(t($r('app.string.common_loading')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 8 })
    } else if (this.cpState === 'unavailable' || this.cpState === 'upgrade') {
      Text(this.cpState === 'unavailable'
        ? t($r('app.string.at_team_cp_unavailable'))
        : t($r('app.string.at_team_cp_upgrade')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 8 })
    } else if (this.cpState === 'error') {
      Text(`${t($r('app.string.at_team_cp_fail'))}：${this.cpText}`)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.status_error'))
        .margin({ top: 8 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    } else if (this.cpState === 'ok') {
      this.checkpointOk()
    }
  }

  @Builder
  checkpointOk() {
    Column() {
      Row({ space: 6 }) {
        chipTag(this.cpAutoOn
          ? t($r('app.string.at_team_cp_auto_on'))
          : t($r('app.string.at_team_cp_auto_off')),
          this.cpAutoOn ? $r('app.color.success_bg') : $r('app.color.card_surface'),
          this.cpAutoOn ? $r('app.color.status_success') : $r('app.color.text_tertiary'))
        if (this.cpAutoN + this.cpSnapN + this.cpSafetyN === 0) {
          Text(t($r('app.string.at_team_cp_empty')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
        } else {
          Text(`${t($r('app.string.at_team_cp_auto'))} ${this.cpAutoN}`)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
          Text(`${t($r('app.string.at_team_cp_snap'))} ${this.cpSnapN}`)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
          Text(`${t($r('app.string.at_team_cp_safety'))} ${this.cpSafetyN}`)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
        }
      }
      .width('100%')
      .margin({ top: 4 })
      .alignItems(VerticalAlign.Center)
      ForEach(this.cpNodes, (n: CheckpointNode) => {
        Row() {
          chipTag(cpKindLabelOf(n.kind), $r('app.color.card_surface'),
            $r('app.color.text_tertiary'))
          if (n.timestampMs > 0) {
            Text(shortTimeOf(n.timestampMs))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ left: 6 })
          }
          if (n.isHead) {
            Circle()
              .width(6)
              .height(6)
              .fill(accentColor(this.isDark))
              .margin({ left: 6 })
          }
          Text(cpSubjectOf(n))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 6 })
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .margin({ top: 2 })
        .alignItems(VerticalAlign.Center)
      }, (n: CheckpointNode) => `cp:${n.ref}`)
    }
    .width('100%')
    .padding({ left: 14 })
    .alignItems(HorizontalAlign.Start)
  }
}
