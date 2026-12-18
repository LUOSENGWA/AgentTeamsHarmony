/*
 * 个人文件行长按系统上下文菜单（自定义内容体）。
 * 动作集与列表「更多」菜单一致（插件 FileRow.rowActions）：
 *   详情 / 编辑（仅可编辑文本文件）/ 重命名 / 移动到… / 下载（仅文件）/ 删除（仅文件）。
 * 目录不支持服务端删除 → 不渲染删除项。
 * 机制对齐 ChatPaneRoomMenu：bindContextMenu 第一参须无参 builder，
 * 行由列表组件在触摸落点记入 lpEntry，菜单打开时读取构建 HfRowMenuBag 传入；
 * 长按成菜单后松手不触发行 onClick（框架手势互斥）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { HfEntry } from '../../services/AtHumanFilesModels';
import { hfCanEditText } from './HumanFilesLogic';

// 菜单状态袋（列表组件在菜单读取时构建：当前行 + 分发回调）。
// 动作标识 = 'detail' | 'edit' | 'rename' | 'move' | 'download' | 'delete'
export class HfRowMenuBag {
  entry: HfEntry | null = null;
  onAction: (e: HfEntry, action: string) => void =
    (_e: HfEntry, _action: string): void => {};
}

@Builder
export function hfRowMenu(b: HfRowMenuBag) {
  if (b.entry !== null) {
    Column() {
      hfMenuItem({
        icon: $r('app.media.file_text'),
        label: t($r('app.string.at_files_action_detail')),
        danger: false,
        onTap: (): void => {
          const e: HfEntry | null = b.entry;
          if (e !== null) {
            b.onAction(e, 'detail');
          }
        }
      })
      if (b.entry !== null && !b.entry.isDir && hfCanEditText(b.entry.name, b.entry.size)) {
        hfMenuItem({
          icon: $r('app.media.square_pen'),
          label: t($r('app.string.common_edit')),
          danger: false,
          onTap: (): void => {
            const e: HfEntry | null = b.entry;
            if (e !== null) {
              b.onAction(e, 'edit');
            }
          }
        })
      }
      hfMenuItem({
        icon: $r('app.media.file_text'),
        label: t($r('app.string.at_files_action_rename')),
        danger: false,
        onTap: (): void => {
          const e: HfEntry | null = b.entry;
          if (e !== null) {
            b.onAction(e, 'rename');
          }
        }
      })
      hfMenuItem({
        icon: $r('app.media.folder'),
        label: t($r('app.string.at_files_action_move')),
        danger: false,
        onTap: (): void => {
          const e: HfEntry | null = b.entry;
          if (e !== null) {
            b.onAction(e, 'move');
          }
        }
      })
      if (b.entry !== null && !b.entry.isDir) {
        hfMenuItem({
          icon: $r('app.media.icon_add_file'),
          label: t($r('app.string.common_download')),
          danger: false,
          onTap: (): void => {
            const e: HfEntry | null = b.entry;
            if (e !== null) {
              b.onAction(e, 'download');
            }
          }
        })
        hfMenuItem({
          icon: $r('app.media.trash_2'),
          label: t($r('app.string.at_files_action_delete')),
          danger: true,
          onTap: (): void => {
            const e: HfEntry | null = b.entry;
            if (e !== null) {
              b.onAction(e, 'delete');
            }
          }
        })
      }
    }
    .width(170)
    .padding(6)
  }
}

// 菜单行参（图标 + 文案 + 危险色 + 动作）
export class HfMenuItemParam {
  icon: Resource = $r('app.media.file');
  label: string = '';
  danger: boolean = false;
  onTap: () => void = (): void => {};
}

@Builder
export function hfMenuItem(p: HfMenuItemParam) {
  Row() {
    Image(p.icon)
      .width(15)
      .height(15)
      .fillColor(p.danger ? $r('app.color.status_error') : $r('app.color.text_secondary'))
    Text(p.label)
      .fontSize(UiTokens.fsBody)
      .fontColor(p.danger ? $r('app.color.status_error') : $r('app.color.text_primary_strong'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .layoutWeight(1)
      .margin({ left: 10 })
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
  .padding({ left: 12, right: 12, top: 10, bottom: 10 })
  .borderRadius(10)
  .onClick((): void => {
    p.onTap();
  })
}
