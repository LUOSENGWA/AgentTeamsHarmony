/*
 * 知识库 · 共享小件（1:1 对齐插件 src/kb/parts.tsx）：
 *   kbStatChip = StatusChip（圆点 ok/否 + label + value）
 *   kbErrLine   = 单行错误
 *   KbFileGroup = FileGroup（彩色圆点 + 组名 + 计数 + 文件行：非文本 / 大小 / 日期时刻 / 选中反白）
 * 文件行口径与插件一致：size<=0 不显示；mtime = MM-DD HH:mm；非文本灰显不可点。
 */

import { KbFileItem } from '../../services/AtKnowledge';
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { kgFmtDateShort, kgFmtSize, kgFmtTimeShort } from './KbLayout2d';

/** 状态芯片（插件 StatusChip）：绿点=ok，琥珀点=否。 */
@Builder
export function kbStatChip(label: string, value: string, ok: boolean) {
  Row() {
    Row()
      .width(7)
      .height(7)
      .borderRadius(3.5)
      .backgroundColor(ok ? $r('app.color.status_success') : $r('app.color.status_warning'))
    Text(label)
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_tertiary'))
      .margin({ left: 4 })
    Text(value)
      .fontSize(UiTokens.fsChip)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_primary_strong'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 160 })
      .margin({ left: 4 })
  }
  .alignItems(VerticalAlign.Center)
  .margin({ right: 12, bottom: 6 })
}

/** 单行错误（红色，最多 3 行）。 */
@Builder
export function kbErrLine(msg: string) {
  Text(msg)
    .fontSize(UiTokens.fsCaption)
    .fontColor($r('app.color.status_error'))
    .width('100%')
    .maxLines(3)
    .textOverflow({ overflow: TextOverflow.Ellipsis })
}

@Component
export struct KbFileGroup {
  @Prop groupTitle: string = '';
  @Prop groupColor: ResourceColor = $r('app.color.text_secondary');
  @Prop files: KbFileItem[] = [];
  @Prop selectedPath: string = '';
  @Prop limit: number = 0;
  onSelect: (path: string) => void = (path: string): void => {};

  private shownFiles(): KbFileItem[] {
    if (this.limit > 0 && this.files.length > this.limit) {
      return this.files.slice(0, this.limit);
    }
    return this.files;
  }

  private isActive(f: KbFileItem): boolean {
    return this.selectedPath !== '' && this.selectedPath === f.path;
  }

  build() {
    Column() {
      Row() {
        Row()
          .width(7)
          .height(7)
          .borderRadius(3.5)
          .backgroundColor(this.groupColor)
        Text(this.groupTitle)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 5 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`(${this.files.length})`)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ left: 5 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 4 })
      if (this.shownFiles().length === 0) {
        Text('—')
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .padding({ left: 12, top: 2, bottom: 2 })
          .opacity(0.6)
      } else {
        ForEach(this.shownFiles(), (f: KbFileItem): void => {
          this.fileRow(f)
        }, (f: KbFileItem): string => f.path)
        if (this.limit > 0 && this.files.length > this.limit) {
          Text(`+${this.files.length - this.limit}`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .padding({ left: 12, top: 2, bottom: 2 })
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 10 })
  }

  @Builder
  fileRow(f: KbFileItem) {
    Row() {
      Text(f.name)
        .fontSize(UiTokens.fsSecondary)
        .fontColor(this.isActive(f) ? Color.White : $r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (!f.openable) {
        Text(t($r('app.string.at_knowledge_not_text')))
          .fontSize(9.5)
          .fontColor(this.isActive(f) ? $r('app.color.kb_active_text') : $r('app.color.text_tertiary'))
          .margin({ left: 6 })
      }
      if (f.size > 0) {
        Text(kgFmtSize(f.size))
          .fontSize(10.5)
          .fontColor(this.isActive(f) ? $r('app.color.kb_active_meta') : $r('app.color.text_tertiary'))
          .margin({ left: 6 })
      }
      if (f.mtime > 0) {
        Text(`${kgFmtDateShort(f.mtime * 1000)} ${kgFmtTimeShort(f.mtime * 1000)}`)
          .fontSize(10)
          .fontColor(this.isActive(f) ? $r('app.color.kb_active_meta') : $r('app.color.text_tertiary'))
          .margin({ left: 6 })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 12, right: 8, top: 3, bottom: 3 })
    .borderRadius(UiTokens.chipRadius)
    .backgroundColor(this.isActive(f) ? this.groupColor : Color.Transparent)
    .opacity(f.openable ? 1 : 0.55)
    .onClick((): void => {
      if (f.openable) {
        this.onSelect(f.path);
      }
    })
  }
}
