/*
 * 运行时升级 · 作业跟踪卡（自 components/RuntimeUpgradePanel.ets 的 @Builder jobCard 行为保持拆出）。
 *
 * 状态同步：作业对象经 @Prop 传入（父壳 @State jobs 唯一事实源；轮询换引用 → @Prop 更新 → 重渲）。
 * 派生走 services/upgrade/upgradeCore + upgradeText（状态标签/色/原因/失败行）；样式与旧 jobCard 逐字节同源。
 * 批量与单 Worker 两种形态共用本卡（旧 shell 同一 @Builder）。
 * 注意：旧 @Builder 按值传 name 与 job 状态，本组件改 @Prop + 核心派生，刷新语义不回退。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import {
  UpgradeJob,
  jobJobIdOf,
  jobLinesOf,
  jobReasonOf,
  jobStateOf,
  jobTargetOf,
  jobTerminalFailedOf,
  jobTriggeredOf
} from '../../services/upgrade/upgradeCore';
import { jobStateColorOf, jobStateLabelOf } from '../../services/upgrade/upgradeText';

@Component
export struct UpgradeJobCard {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop name: string = '';
  @Prop job: UpgradeJob | null = null;

  private stateLabel(): Resource {
    return jobStateLabelOf(this.job);
  }

  private stateColor(): Resource {
    return jobStateColorOf(this.job);
  }

  build() {
    Column() {
      Row() {
        Text(this.name)
          .fontSize(UiTokens.fsSecondary)
          .fontFamily('monospace')
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`→ ${jobTargetOf(this.job)}`)
          .fontSize(UiTokens.fsChip)
          .fontFamily('monospace')
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 6 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(t(this.stateLabel()))
          .fontSize(UiTokens.fsChip)
          .fontColor(Color.White)
          .backgroundColor(this.stateColor())
          .padding({ left: 4, right: 4, top: 1, bottom: 1 })
          .borderRadius(4)
          .margin({ left: 6 })
      }
      .width('100%')
      Row() {
        Text(`${t($r('app.string.at_upgrade_job_id'))} ${jobJobIdOf(this.job)}`)
          .fontSize(UiTokens.fsChip)
          .fontFamily('monospace')
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      .margin({ top: 2 })
      // 触发失败（独立失败态，原因可见）
      if (!jobTriggeredOf(this.job)) {
        Text(jobReasonOf(this.job))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
          .margin({ top: 2 })
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      // 进度相位详情行（state/pending 可读化，不裸 JSON）
      ForEach(jobLinesOf(this.job), (line: string, idx: number) => {
        Text(line)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 2 })
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }, (line: string, idx: number) => `${idx}:${line.slice(0, 24)}`)
      // 终态失败原因（precheck_failed = 插件「兼容性检查失败」红警告，note 优先展示）
      if (jobTerminalFailedOf(this.job)) {
        Text(jobStateOf(this.job) === 'precheck_failed'
          ? tf($r('app.string.at_upgrade_precheck_fail'),
            jobReasonOf(this.job).length > 0 ? jobReasonOf(this.job) : '—')
          : jobReasonOf(this.job))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
          .margin({ top: 4 })
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .wordBreak(WordBreak.BREAK_ALL)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: 8 })
  }
}
