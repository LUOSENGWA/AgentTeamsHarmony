/*
 * 团队产物预览半模态内容（拆分自 pages/ArtifactsPage.ets）：
 * 页内文本只读渲染 / 加载态 / 错误面板（Web FilePreview 弹层同口径）。
 * 面板高度由页面按窗口高钳制（min(560, max(360, 窗高×0.8))）后经 moduleSheetOptions
 * 传入 bindSheet，本组件只负责内容布局；失败保留重试与下载出口。
 */
import { t } from '../../services/I18n';
import { accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { DialogFrame } from '../DialogFrame';
import { ConfigurationConstant } from '@kit.AbilityKit';

@Component
export struct ArtifactsPreviewSheet {
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  name: string = '';
  rawUrl: string = '';
  loading: boolean = false;
  error: string = '';
  text: string = '';
  onRetry: () => void = (): void => {};
  onDownload: () => void = (): void => {};

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    // 预览态由页面持有（props 透传）→ frame 下推组件内；
    // 无 onClose 回调 → 不渲染 X；滚动由 frame 的内容区 Scroll 提供
    DialogFrame({
      title: this.name,
      content: (): void => {
        this.previewBody();
      }
    })
  }

  @Builder
  previewBody() {
    Column() {
      if (this.loading) {
        Column({ space: 10 }) {
          LoadingProgress()
            .width(28)
            .height(28)
            .color(accentColor(this.isDark))
          Text(t($r('app.string.common_loading')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
        }
        .width('100%')
        .padding({ top: 48 })
        .justifyContent(FlexAlign.Center)
      } else if (this.error.length > 0) {
        // 错误面板：失败原因 + 原始地址（Web 同口径），保留重试/下载出口
        Column({ space: 8 }) {
          Text(t($r('app.string.at_art_preview_fail')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_primary_strong'))
          Text(this.error + (this.rawUrl.length > 0
            ? `\n${t($r('app.string.at_art_preview_raw'))}：${this.rawUrl.slice(0, 200)}` : ''))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .wordBreak(WordBreak.BREAK_ALL)
            .textAlign(TextAlign.Start)
          Row({ space: 8 }) {
            // 重试/下载为瞬时动作（无选中语义）→ 真 Button
            Button(t($r('app.string.common_retry')))
              .type(ButtonType.Normal)
              .height(32)
              .padding({ left: 14, right: 14 })
              .borderRadius(16)
              .fontSize(UiTokens.fsSecondary)
              .fontColor(Color.White)
              .backgroundColor(accentColor(this.isDark))
              .onClick((): void => {
                this.onRetry();
              })
            Button(t($r('app.string.common_download')))
              .type(ButtonType.Normal)
              .height(32)
              .padding({ left: 14, right: 14 })
              .borderRadius(16)
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_primary_strong'))
              .backgroundColor($r('app.color.card_bg'))
              .onClick((): void => {
                this.onDownload();
              })
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .margin({ top: 6 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({ top: 24, bottom: 12 })
      } else {
        // 文本只读渲染（.md 先按纯文本展示；格式化渲染不在本次范围）；
        // 滚动由 frame 的内容区 Scroll 提供
        Text(this.text)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
          .textAlign(TextAlign.Start)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
