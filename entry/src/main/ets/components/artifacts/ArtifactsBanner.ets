/*
 * 团队产物降级横幅（拆分自 pages/ArtifactsPage.ets）：
 * Controller 正源 / 房间附件源取数失败的琥珀提示（Web 横幅分类同口径）。
 * 纯展示：页面算好标题（分类文案）与明细（error 分类才带 detail + MinIO 别名提示）传入；
 * 明细多行 BREAK_ALL 不撑破（既有口径保留）。
 */
import { UiTokens } from '../../theme/UiTokens';

@Component
export struct ArtifactsBanner {
  title: string = '';
  detail: string = '';

  build() {
    Row({ space: 6 }) {
      Text('!')
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.status_warning'))
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_primary_strong'))
          .alignSelf(ItemAlign.Start)
          .wordBreak(WordBreak.BREAK_ALL)
        if (this.detail.length > 0) {
          Text(this.detail)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .alignSelf(ItemAlign.Start)
            .wordBreak(WordBreak.BREAK_ALL)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ top: 8, right: 12, bottom: 8, left: 12 })
    .backgroundColor($r('app.color.warning_bg'))
    .borderRadius(8)
    .margin({ bottom: 4 })
  }
}
