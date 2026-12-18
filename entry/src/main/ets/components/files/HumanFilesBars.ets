/*
 * 个人文件页 · 提示条 / 进度条 / 搜索头（自 pages/HumanFilesPage.ets 拆出；行为保持）。
 *   - HumanFilesNoConnBlock：未连接占位；
 *   - HumanFilesUndoBar：软删后 8s 撤销条；
 *   - HumanFilesOpProgressBar：重命名/移动进度条（× 清空由页面回调处理）；
 *   - HumanFilesSearchHeader：搜索结果计数 + 清除；
 *   - HumanFilesSearchUnavailableBar：老控制器/无权限搜索不可用横幅。
 *
 * 纯展示：状态经 @Prop 由页面/Chrome 传入，动作回调上抛；文案/颜色/尺寸与旧页逐字节同源。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';

@Component
export struct HumanFilesNoConnBlock {
  aboutToAppear(): void {
  }

  build() {
    Column() {
      Text(t($r('app.string.at_settings_no_conn')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .padding(20)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .layoutWeight(1)
  }
}

@Component
export struct HumanFilesUndoBar {
  aboutToAppear(): void {
  }

  @Prop undoName: string = '';
  @Prop isDark: boolean = false;
  onUndo: () => void = (): void => {};

  build() {
    Row({ space: 8 }) {
      Image($r('app.media.circle_check'))
        .width(16)
        .height(16)
        .fillColor($r('app.color.status_success'))
      Text(tf($r('app.string.at_files_undo_msg'), this.undoName))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Text(t($r('app.string.at_files_undo')))
        .fontSize(UiTokens.fsCaption)
        .fontColor(accentColor(this.isDark))
        .padding({ left: 10, right: 10 })
        .height(32)
        .borderRadius(8)
        .backgroundColor($r('app.color.card_bg'))
        .border({ width: 1, color: $r('app.color.line'), radius: 8 })
        .onClick((): void => {
          this.onUndo();
        })
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .borderRadius(10)
    .backgroundColor($r('app.color.success_bg'))
    .alignItems(VerticalAlign.Center)
  }
}

@Component
export struct HumanFilesOpProgressBar {
  aboutToAppear(): void {
  }

  @Prop opName: string = '';
  @Prop opStatus: string = '';
  onDismiss: () => void = (): void => {};

  build() {
    Row({ space: 8 }) {
      Text(this.opName)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.opStatus === 'renaming' ? t($r('app.string.at_files_progress_renaming'))
        : t($r('app.string.at_files_progress_copying')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
      Blank()
      Text('×')
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_secondary'))
        .width(32)
        .height(32)
        .textAlign(TextAlign.Center)
        .onClick((): void => {
          this.onDismiss();
        })
    }
    .width('100%')
    .padding({ left: 10, right: 6, top: 4, bottom: 4 })
    .borderRadius(8)
    .backgroundColor($r('app.color.card_bg'))
    .alignItems(VerticalAlign.Center)
  }
}

@Component
export struct HumanFilesSearchHeader {
  aboutToAppear(): void {
  }

  @Prop matched: number = 0;
  @Prop isDark: boolean = false;
  onClear: () => void = (): void => {};

  build() {
    Row({ space: 8 }) {
      Text(tf($r('app.string.at_files_search_results'), this.matched))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .layoutWeight(1)
      Text(t($r('app.string.at_files_clear')))
        .fontSize(UiTokens.fsCaption)
        .fontColor(accentColor(this.isDark))
        .padding({ left: 12, right: 12 })
        .height(34)
        .borderRadius(10)
        .backgroundColor($r('app.color.card_bg'))
        .border({ width: 1, color: $r('app.color.line'), radius: 10 })
        .onClick((): void => {
          this.onClear();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }
}

@Component
export struct HumanFilesSearchUnavailableBar {
  aboutToAppear(): void {
  }

  build() {
    Row({ space: 8 }) {
      Image($r('app.media.exclamation'))
        .width(15)
        .height(15)
        .fillColor($r('app.color.status_warning'))
      Column({ space: 2 }) {
        Text(t($r('app.string.at_files_search_unavailable_title')))
          .fontSize(UiTokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
        Text(t($r('app.string.at_files_search_unavailable_msg')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(10)
    .borderRadius(10)
    .backgroundColor($r('app.color.warning_bg'))
    .alignItems(VerticalAlign.Top)
  }
}
