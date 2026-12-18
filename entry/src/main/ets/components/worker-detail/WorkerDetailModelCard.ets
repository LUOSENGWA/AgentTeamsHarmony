/*
 * Worker 详情 · 模型配置卡（自 components/team/TeamWorkerDetail.ets 行为保持拆出）。
 *
 * 模型配置卡（插件 WorkerDetailPane.tsx:543-587）：摘要 + 点击编辑；
 * 编辑面沿用管理工作台的大弹窗（模型 + SOUL/AGENTS 全屏编辑）。
 * 点击栅栏不变：L1 + 宿主授权可配（canConfigModel）才回调打开弹窗（openModelEditCard 仍在页面壳）。
 */
import { WorkerInfo } from '../../services/AtTeam';
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { modelLineOf } from '../../services/worker-detail/workerDetailText';

@Component
export struct WorkerDetailModelCard {
  aboutToAppear(): void {
  }

  @Prop info: WorkerInfo | null = null;
  @Prop canConfigModel: boolean = false;
  @Prop l1: boolean = false;
  @Prop isDark: boolean = false;
  onConfigModel: () => void = (): void => {};

  build() {
    Column() {
      Row() {
        Text(t($r('app.string.at_manage_model_section')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
        if (this.canConfigModel) {
          Text(t($r('app.string.common_edit')))
            .fontSize(UiTokens.fsChip)
            .fontColor(accentColor(this.isDark))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Text(modelLineOf(this.info))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 6 })
        .wordBreak(WordBreak.BREAK_ALL)
      if (!this.l1) {
        Text(t($r('app.string.at_team_model_l1_hint')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 4 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: UiTokens.cardVGap })
    .onClick((): void => {
      // 模型配置弹窗（插件 openModelModal 同位）：L1 + 宿主授权可配才开
      if (this.canConfigModel && this.l1) {
        this.onConfigModel();
      }
    })
  }
}
