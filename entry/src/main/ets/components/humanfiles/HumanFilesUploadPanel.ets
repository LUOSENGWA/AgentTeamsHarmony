/*
 * 个人文件上传队列面板（插件 files/UploadQueuePanel 1:1）——
 * 标题「上传队列」+ 总进度条 + 「完成 a/b · 失败 n」+ 清除已完成；
 * 逐项：名称 / 状态（等待·上传中·成功·失败）/ 失败原因 / 重试；
 * 窄屏（compact）默认收起，标题右侧三角展开（进入窄屏自动收起）。
 *
 * 纯展示：items 以 @Prop 传入（页面 @State 变更自动同步重绘；此前 plain prop
 * 不触发 build()，队列状态停旧帧），回调 onCancel / onRetry / onClearFinished 交页面执行。
 */
import { t, tf } from '../../services/I18n';
import { accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { HfUploadItem, hfFmtBytes } from '../../services/AtHumanFilesModels';

// 队列列表最大高度（vp；超出内滚，不挤压文件列表）
const HF_UP_LIST_MAX_H: number = 200;

@Component
export struct HumanFilesUploadPanel {
  @Prop isDark: boolean = false;
  @Prop items: HfUploadItem[] = [];
  // 窄屏（sheet 断点）：默认收起
  @Prop @Watch('onCompactChanged') compact: boolean = false;
  onCancel: (id: number) => void = (_id: number): void => {};
  onRetry: (id: number) => void = (_id: number): void => {};
  onClearFinished: () => void = (): void => {};

  @State private open: boolean = true;
  private lastCompact: boolean = false;

  aboutToAppear(): void {
    this.open = !this.compact;
    this.lastCompact = this.compact;
  }

  // 进入窄屏（旋转/缩窗）→ 自动收起，避免挤占列表
  onCompactChanged(): void {
    if (this.compact !== this.lastCompact) {
      this.lastCompact = this.compact;
      if (this.compact) {
        this.open = false;
      }
    }
  }

  private finishedCount(): number {
    let n: number = 0;
    for (const it of this.items) {
      if (it.status !== 'waiting' && it.status !== 'uploading') {
        n += 1;
      }
    }
    return n;
  }

  private failedCount(): number {
    let n: number = 0;
    for (const it of this.items) {
      if (it.status === 'failed') {
        n += 1;
      }
    }
    return n;
  }

  private successCount(): number {
    let n: number = 0;
    for (const it of this.items) {
      if (it.status === 'success') {
        n += 1;
      }
    }
    return n;
  }

  private percent(): number {
    if (this.items.length === 0) {
      return 0;
    }
    return Math.round((this.finishedCount() / this.items.length) * 100);
  }

  private statusText(it: HfUploadItem): string {
    if (it.status === 'uploading') {
      return t($r('app.string.at_files_upl_uploading'));
    }
    if (it.status === 'success') {
      return t($r('app.string.at_files_upl_success'));
    }
    if (it.status === 'failed') {
      return t($r('app.string.at_files_upl_failed'));
    }
    if (it.status === 'cancelled') {
      return t($r('app.string.at_files_upl_cancelled'));
    }
    return t($r('app.string.at_files_upl_waiting'));
  }

  private statusColor(it: HfUploadItem): ResourceColor {
    if (it.status === 'uploading') {
      return accentColor(this.isDark);
    }
    if (it.status === 'success') {
      return $r('app.color.text_secondary');
    }
    if (it.status === 'failed') {
      return $r('app.color.status_error');
    }
    return $r('app.color.text_tertiary');
  }

  // 动作钮（排队 / 上传中 = 取消；失败 / 已取消 = 重试）
  @Builder
  actionBtn(it: HfUploadItem) {
    if (it.status === 'waiting' || it.status === 'uploading') {
      Text(t($r('app.string.common_cancel')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .padding({ left: 10, right: 10 })
        .height(28)
        .borderRadius(14)
        .backgroundColor($r('app.color.card_bg'))
        .border({ width: 1, color: $r('app.color.line'), radius: 14 })
        .onClick((): void => {
          this.onCancel(it.id);
        })
    } else if (it.status === 'failed' || it.status === 'cancelled') {
      Text(t($r('app.string.common_retry')))
        .fontSize(UiTokens.fsChip)
        .fontColor(accentColor(this.isDark))
        .padding({ left: 10, right: 10 })
        .height(28)
        .borderRadius(14)
        .backgroundColor($r('app.color.card_bg'))
        .border({ width: 1, color: $r('app.color.line'), radius: 14 })
        .onClick((): void => {
          this.onRetry(it.id);
        })
    }
  }

  // 单行：名称 + 副行（大小 · 状态 · 失败原因）+ 动作钮
  @Builder
  itemRow(it: HfUploadItem) {
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text(it.name)
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Row({ space: 6 }) {
          if (it.size > 0) {
            Text(hfFmtBytes(it.size))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
          }
          Text(this.statusText(it))
            .fontSize(UiTokens.fsCaption)
            .fontColor(this.statusColor(it))
          if (it.status === 'failed' && it.errorText.length > 0) {
            Text(it.errorText)
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.status_error'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      this.actionBtn(it)
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .borderRadius(10)
    .backgroundColor($r('app.color.card_bg'))
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(t($r('app.string.at_files_upload_queue')))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
        Text(tf($r('app.string.at_files_upl_done'), this.finishedCount(), this.items.length))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
        if (this.failedCount() > 0) {
          Text(tf($r('app.string.at_files_upl_failed_n'), this.failedCount()))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .maxLines(1)
        }
        Blank()
        if (this.successCount() > 0) {
          Text(t($r('app.string.at_files_upl_clear')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 10, right: 10 })
            .height(28)
            .borderRadius(14)
            .backgroundColor($r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line'), radius: 14 })
            .onClick((): void => {
              this.onClearFinished();
            })
        }
        Image(this.open ? $r('app.media.chevron_down') : $r('app.media.chevron_right'))
          .width(14).height(14)
          .fillColor($r('app.color.text_secondary'))
          .onClick((): void => {
            this.open = !this.open;
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Progress({ value: this.percent(), total: 100, type: ProgressType.Linear })
        .width('100%')
        .color(accentColor(this.isDark))
        .backgroundColor($r('app.color.card_bg'))

      if (this.open) {
        List({ space: 4 }) {
          // key 含 status/size：队列项属性就地变更（bump 换数组引用），
          // 仅凭 id 时 ForEach 复用行、行内状态文本停旧帧
          ForEach(this.items, (it: HfUploadItem): void => {
            ListItem() {
              this.itemRow(it)
            }
          }, (it: HfUploadItem): string => `${it.id}:${it.status}:${it.size}`)
        }
        .width('100%')
        .constraintSize({ maxHeight: HF_UP_LIST_MAX_H })
        .scrollBar(BarState.Auto)
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
    .alignItems(HorizontalAlign.Start)
  }
}
