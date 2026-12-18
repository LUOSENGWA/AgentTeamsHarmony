/*
 * 批量操作条（插件 BatchBar 1:1）——
 * 「已选 n 项 · 字节」+ 目录跳过提示 + 下载（串行进度「下载中 a/b」）/
 * 删除（恒软删进回收站）/ 取消选择。窄屏贴底（sticky 等价：页面把它放在列表上方
 * 的固定区内，始终可见）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { hfFmtBytes } from '../../services/AtHumanFilesModels';

@Component
export struct HumanFilesBatchBar {
  @Prop isDark: boolean = false;
  @Prop count: number = 0;
  @Prop bytes: number = 0;
  @Prop dirCount: number = 0;
  // null = 未在批量下载
  @Prop dlDone: number = -1;
  @Prop dlTotal: number = 0;
  @Prop busy: boolean = false;
  onDownload: () => void = (): void => {};
  onDelete: () => void = (): void => {};
  onCancel: () => void = (): void => {};

  private fileCount(): number {
    return this.count - this.dirCount;
  }

  build() {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(tf($r('app.string.at_files_batch_selected'), this.count))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
        Text(hfFmtBytes(this.bytes))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
        Blank()
        Text(this.dlDone >= 0
          ? tf($r('app.string.at_files_batch_downloading'), this.dlDone, this.dlTotal)
          : t($r('app.string.common_download')))
          .fontSize(UiTokens.fsCaption)
          .fontColor(this.dlDone >= 0 || this.busy || this.fileCount() === 0
            ? $r('app.color.text_tertiary') : accentColor(this.isDark))
          .padding({ left: 10, right: 10 })
          .height(32)
          .borderRadius(8)
          .backgroundColor($r('app.color.card_bg'))
          .border({ width: 1, color: $r('app.color.line'), radius: 8 })
          .onClick((): void => {
            if (!this.busy && this.dlDone < 0 && this.fileCount() > 0) {
              this.onDownload();
            }
          })
        Text(t($r('app.string.at_files_action_delete')))
          .fontSize(UiTokens.fsCaption)
          .fontColor(this.busy ? $r('app.color.text_tertiary') : $r('app.color.status_error'))
          .padding({ left: 10, right: 10 })
          .height(32)
          .borderRadius(8)
          .backgroundColor($r('app.color.card_bg'))
          .border({ width: 1, color: $r('app.color.line'), radius: 8 })
          .onClick((): void => {
            if (!this.busy) {
              this.onDelete();
            }
          })
        Text(t($r('app.string.at_files_batch_cancel')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 10, right: 10 })
          .height(32)
          .borderRadius(8)
          .backgroundColor($r('app.color.card_bg'))
          .border({ width: 1, color: $r('app.color.line'), radius: 8 })
          .onClick((): void => {
            if (!this.busy) {
              this.onCancel();
            }
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.dirCount > 0) {
        Text(tf($r('app.string.at_files_batch_dir_skip'), this.dirCount))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      }
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .borderRadius(10)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: 10 })
    .alignItems(HorizontalAlign.Start)
  }
}
