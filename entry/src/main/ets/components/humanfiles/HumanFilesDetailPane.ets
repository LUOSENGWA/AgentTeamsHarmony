/*
 * 个人文件详情（插件 FileDetail / FileDetailDrawer 1:1）——
 * 两种形态：
 *   mode='pane'  ：宽屏主从的右侧详情槽（选中行 → 名称/大小·更新/路径/ETag +
 *                  预览 / 下载 / 覆盖上传 / 删除）；
 *   mode='drawer'：行「详情」抽屉（路径可复制 / 大小 / 类型 / 修改 / ETag 或
 *                  子项数（已加载）；文件：编辑/重命名/移动到…/预览/下载/删除；
 *                  目录：重命名/移动到…/同步设置）。
 * 四态占位（pane）：未选中 / 加载中 / 此目录为空 / 所选已不在最新数据。
 * 纯展示：动作经回调交页面（页面持 ops 与连接）。
 */
import { pasteboard } from '@kit.BasicServicesKit';
import { LengthMetrics } from '@kit.ArkUI';
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { HfEntry, hfFmtBytes, hfFmtTs } from '../../services/AtHumanFilesModels';
import { canSystemPreview } from '../../services/MediaActions';
import { hfCanEditText, hfEntryTypeValue, hfMaskEtag } from './HumanFilesLogic';

@Component
export struct HumanFilesDetailPane {
  @Prop isDark: boolean = false;
  // 'pane' | 'drawer'（每实例固定形态：页面常量传参，非运行期状态）
  mode: string = 'pane';
  @Prop entry: HfEntry | null = null;
  // 详情目标相对路径（抽屉目标可能不在当前列表里）
  @Prop targetRel: string = '';
  // 目录子项数（已加载；文件忽略）
  @Prop childCount: number = 0;
  // pane 四态：页面加载中 / 当前目录条目数 / 列表取数失败（可重试）
  @Prop loading: boolean = false;
  @Prop errorText: string = '';
  @Prop dirEmpty: boolean = false;
  onClose: () => void = (): void => {};
  onRetry: () => void = (): void => {};
  onPreview: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onDownload: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onOverwrite: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onDelete: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onEdit: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onRename: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onMove: (e: HfEntry) => void = (_e: HfEntry): void => {};

  private copyPath(): void {
    try {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.targetRel);
      pasteboard.getSystemPasteboard().setDataSync(data);
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_files_copied')) });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_files_copy_fail')) });
    }
  }

  @Builder
  fieldRow(label: string, value: string, showCopy: boolean) {
    Row({ space: 8 }) {
      Text(label)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .width(88)
      Text(value)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (showCopy) {
        Text(t($r('app.string.common_copy')))
          .fontSize(UiTokens.fsChip)
          .fontColor(accentColor(this.isDark))
          .padding({ left: 8, right: 8, top: 6, bottom: 6 })
          .onClick((): void => {
            this.copyPath();
          })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  actionChip(label: string, primary: boolean, danger: boolean, onTap: () => void) {
    Text(label)
      .fontSize(UiTokens.fsCaption)
      .fontColor(danger ? $r('app.color.status_error')
        : (primary ? Color.White : $r('app.color.text_primary_strong')))
      .padding({ left: 12, right: 12 })
      .height(34)
      .borderRadius(10)
      .backgroundColor(primary ? accentColor(this.isDark) : $r('app.color.card_bg'))
      .border({ width: 1, color: $r('app.color.line'), radius: 10 })
      .onClick((): void => {
        onTap();
      })
  }

  @Builder
  emptyBlock() {
    Column({ space: 4 }) {
      if (this.errorText.length > 0) {
        Text(this.errorText)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .textAlign(TextAlign.Center)
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.common_retry')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_primary_strong'))
        }
        .height(34)
        .padding({ left: 22, right: 22 })
        .borderRadius(17)
        .backgroundColor($r('app.color.card_bg'))
        .border({ width: 1, color: $r('app.color.line'), radius: 17 })
        .margin({ top: 8 })
        .onClick((): void => {
          this.onRetry();
        })
      } else {
        Image($r('app.media.file'))
          .width(22)
          .height(22)
          .fillColor($r('app.color.text_tertiary'))
          .margin({ bottom: 4 })
        Text(this.loading ? t($r('app.string.common_loading'))
          : (this.dirEmpty ? t($r('app.string.at_files_detail_empty'))
            : t($r('app.string.at_files_detail_select'))))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
        Text(this.loading ? '' : (this.dirEmpty
          ? t($r('app.string.at_files_detail_empty_sub'))
          : t($r('app.string.at_files_detail_select_sub'))))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .textAlign(TextAlign.Center)
        if (!this.loading) {
          Text(t($r('app.string.at_files_detail_upload_hint')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 6 })
        }
      }
    }
    .width('100%')
    .padding({ top: 24, bottom: 24 })
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  paneBody(e: HfEntry) {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Image(e.isDir ? $r('app.media.folder') : $r('app.media.file'))
          .width(20)
          .height(20)
          .fillColor($r('app.color.text_secondary'))
        Column({ space: 2 }) {
          Text(e.name)
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(tf($r('app.string.at_files_meta_size_updated'), hfFmtBytes(e.size), hfFmtTs(e.updatedAt)))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
          Text(e.rel)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (!e.isDir && e.etag.length > 0) {
            Text(e.etag)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      if (!e.isDir) {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
          if (canSystemPreview(e.name)) {
            this.actionChip(t($r('app.string.at_files_preview')), true, false, (): void => {
              this.onPreview(e);
            })
          }
          this.actionChip(t($r('app.string.common_download')), canSystemPreview(e.name) ? false : true,
            false, (): void => {
              this.onDownload(e);
            })
          this.actionChip(t($r('app.string.at_files_overwrite_upload')), false, false, (): void => {
            this.onOverwrite(e);
          })
          this.actionChip(t($r('app.string.at_files_action_delete')), false, true, (): void => {
            this.onDelete(e);
          })
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  drawerBody(e: HfEntry) {
    Column({ space: 10 }) {
      this.fieldRow(t($r('app.string.at_files_field_path')), this.targetRel, true)
      this.fieldRow(t($r('app.string.at_files_field_size')), e.isDir ? '—' : hfFmtBytes(e.size), false)
      this.fieldRow(t($r('app.string.at_files_field_type')),
        e.isDir ? t($r('app.string.at_files_kind_dir')) : hfEntryTypeValue(e), false)
      this.fieldRow(t($r('app.string.at_files_field_modified')),
        hfFmtTs(e.updatedAt).length > 0 ? hfFmtTs(e.updatedAt) : '—', false)
      if (e.isDir) {
        this.fieldRow(t($r('app.string.at_files_field_children')), `${this.childCount}`, false)
      } else {
        this.fieldRow(t($r('app.string.at_files_field_etag')), hfMaskEtag(e.etag), false)
      }
      Divider().strokeWidth(1).color($r('app.color.line'))
      if (e.isDir) {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
          this.actionChip(t($r('app.string.at_files_action_rename')), false, false, (): void => {
            this.onRename(e);
          })
          this.actionChip(t($r('app.string.at_files_action_move')), false, false, (): void => {
            this.onMove(e);
          })
        }
        .width('100%')
      } else {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
          if (hfCanEditText(e.name, e.size)) {
            this.actionChip(t($r('app.string.common_edit')), false, false, (): void => {
              this.onEdit(e);
            })
          }
          this.actionChip(t($r('app.string.at_files_action_rename')), false, false, (): void => {
            this.onRename(e);
          })
          this.actionChip(t($r('app.string.at_files_action_move')), false, false, (): void => {
            this.onMove(e);
          })
          if (canSystemPreview(e.name)) {
            this.actionChip(t($r('app.string.at_files_preview')), true, false, (): void => {
              this.onPreview(e);
            })
          }
          this.actionChip(t($r('app.string.common_download')),
            canSystemPreview(e.name) ? false : true, false, (): void => {
              this.onDownload(e);
            })
          this.actionChip(t($r('app.string.at_files_action_delete')), false, true, (): void => {
            this.onDelete(e);
          })
        }
        .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      if (this.entry === null) {
        if (this.mode === 'drawer') {
          Column({ space: 6 }) {
            Text(t($r('app.string.at_files_detail_gone')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .padding(16)
          .borderRadius(UiTokens.cardRadius)
          .backgroundColor($r('app.color.card_surface'))
          .alignItems(HorizontalAlign.Center)
        } else {
          Column() {
            this.emptyBlock()
          }
          .width('100%')
          .borderRadius(UiTokens.cardRadius)
          .backgroundColor($r('app.color.card_surface'))
          .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
        }
      } else if (this.mode === 'drawer') {
        this.drawerBody(this.entry)
      } else {
        this.paneBody(this.entry)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
