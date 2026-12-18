/*
 * 个人文件页 · 弹窗壳（自 pages/HumanFilesPage.ets 的详情/回收站/同步设置三个 sheet
 * 及其状态袋拆出；行为保持）。
 *
 * 为什么要独立成组件：openCustomDialog 的 builder 闭包必须落在页面 @Builder（裸函数内直接
 * 实例化 @Component 不经组件化转换会崩；旧页注释 7cb9ea5 双设备复现），因此页面仍保留
 * openDetail/openTrash/openSyncSettings 与三个最薄 @Builder；本文件承接 DialogFrame/面板
 * 装配与状态袋构建（详情状态袋改带 ops 引用，避免 7 个透传回调；其余口径与旧袋一致）。
 *
 * 状态袋字段与旧页一一对应：
 *   - HfDetailBag：isDark / entry / rel / childCount / ops（打开时 ensureOps 的活实例，动作点击
 *     语义等价旧页 ensureOps()）/ onClose（关弹窗 + 清 detailRel）；
 *   - HfTrashBag：isDark / humanName / conn / onClose / onCount；
 *   - HfSyncSettingsBag：isDark / canRecursive / onClose。
 * 三个组件均为自持渲染（DialogFrame 内含滚动/动作区口径同旧页），页面重建不影响弹窗内状态。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { DialogFrame } from '../DialogFrame';
import { AtConnection } from '../../services/ConnectionStore';
import { HfEntry } from '../../services/AtHumanFilesModels';
import { HumanFilesOps } from '../humanfiles/HumanFilesOps';
import { hfLoadedChildCount } from '../humanfiles/HumanFilesLogic';
import { HumanFilesDetailPane } from '../humanfiles/HumanFilesDetailPane';
import { HumanFilesTrashPanel } from '../humanfiles/HumanFilesTrashPanel';
import { HumanFilesSyncSettingsSheet } from '../humanfiles/HumanFilesSyncSettingsSheet';

// 详情抽屉状态袋（窄屏「详情」弹窗）
export class HfDetailBag {
  isDark: boolean = false;
  entry: HfEntry | null = null;
  rel: string = '';
  childCount: number = 0;
  // 页面持有的人文件动作编排（打开详情时取活实例；预览/下载/覆盖上传/删除/编辑/重命名/移动）
  ops: HumanFilesOps | null = null;
  onClose: () => void = (): void => {};
}

// 回收站弹窗状态袋
export class HfTrashBag {
  isDark: boolean = false;
  humanName: string = '';
  conn: AtConnection | null = null;
  onClose: () => void = (): void => {};
  onCount: (n: number) => void = (_n: number): void => {};
}

// 同步设置弹窗状态袋（本地引擎数据，不传 conn；「立即同步」无连接时弹窗内提示）
export class HfSyncSettingsBag {
  isDark: boolean = false;
  // 老控制器不支持递归列表 → 同步范围「选择文件夹…」禁用
  canRecursive: boolean = false;
  onClose: () => void = (): void => {};
}

export function hfDetailBagOf(entry: HfEntry, entries: HfEntry[], isDark: boolean,
  ops: HumanFilesOps, onClose: () => void): HfDetailBag {
  const bag: HfDetailBag = new HfDetailBag();
  bag.isDark = isDark;
  bag.entry = entry;
  bag.rel = entry.rel;
  bag.childCount = entry.isDir ? hfLoadedChildCount(entries, entry.rel) : 0;
  bag.ops = ops;
  bag.onClose = onClose;
  return bag;
}

export function hfTrashBagOf(isDark: boolean, humanName: string, conn: AtConnection | null,
  onClose: () => void, onCount: (n: number) => void): HfTrashBag {
  const bag: HfTrashBag = new HfTrashBag();
  bag.isDark = isDark;
  bag.humanName = humanName;
  bag.conn = conn;
  bag.onClose = onClose;
  bag.onCount = onCount;
  return bag;
}

export function hfSyncSettingsBagOf(isDark: boolean, canRecursive: boolean,
  onClose: () => void): HfSyncSettingsBag {
  const bag: HfSyncSettingsBag = new HfSyncSettingsBag();
  bag.isDark = isDark;
  bag.canRecursive = canRecursive;
  bag.onClose = onClose;
  return bag;
}

// 详情抽屉（旧页 detailBody/detailActions/detailSheet；DialogFrame + HumanFilesDetailPane）
@Component
export struct HumanFilesDetailDialog {
  aboutToAppear(): void {
  }

  bag: HfDetailBag = new HfDetailBag();

  // 旧页 detailBody：窄屏抽屉形态（mode='drawer'；预览/下载/覆盖/删除/编辑/重命名/移动由 ops 执行）
  @Builder
  detailBody() {
    HumanFilesDetailPane({
      isDark: this.bag.isDark,
      mode: 'drawer',
      entry: this.bag.entry,
      targetRel: this.bag.rel,
      childCount: this.bag.childCount,
      onPreview: (e: HfEntry): void => {
        if (this.bag.ops !== null) {
          void this.bag.ops.previewEntry(e);
        }
      },
      onDownload: (e: HfEntry): void => {
        if (this.bag.ops !== null) {
          void this.bag.ops.downloadEntry(e);
        }
      },
      onOverwrite: (e: HfEntry): void => {
        if (this.bag.ops !== null) {
          void this.bag.ops.overwriteUpload(e);
        }
      },
      onDelete: (e: HfEntry): void => {
        if (this.bag.ops !== null) {
          void this.bag.ops.deleteEntry(e);
        }
      },
      onEdit: (e: HfEntry): void => {
        if (this.bag.ops !== null) {
          void this.bag.ops.onFileTap(e);
        }
      },
      onRename: (e: HfEntry): void => {
        if (this.bag.ops !== null) {
          this.bag.ops.openRename(e, 'rename');
        }
      },
      onMove: (e: HfEntry): void => {
        if (this.bag.ops !== null) {
          this.bag.ops.openRename(e, 'move');
        }
      }
    })
  }

  // 旧页 detailActions：底部「关闭」真按钮
  @Builder
  detailActions() {
    Row() {
      Button(t($r('app.string.common_close')))
        .height(44)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(10)
        .onClick((): void => {
          this.bag.onClose();
        })
    }
    .width('100%')
    .justifyContent(FlexAlign.End)
  }

  build() {
    DialogFrame({
      title: t($r('app.string.at_files_detail_title')),
      onClose: (): void => {
        this.bag.onClose();
      },
      content: (): void => {
        this.detailBody();
      },
      actions: (): void => {
        this.detailActions();
      }
    })
  }
}

// 回收站弹窗壳（旧页 trashSheet：直连 HumanFilesTrashPanel，自取数/自持状态）
@Component
export struct HumanFilesTrashDialog {
  aboutToAppear(): void {
  }

  bag: HfTrashBag = new HfTrashBag();

  build() {
    HumanFilesTrashPanel({
      isDark: this.bag.isDark,
      humanName: this.bag.humanName,
      conn: this.bag.conn,
      onClose: (): void => {
        this.bag.onClose();
      },
      onCount: (n: number): void => {
        this.bag.onCount(n);
      }
    })
  }
}

// 同步设置弹窗壳（旧页 syncSettingsSheet：直连 HumanFilesSyncSettingsSheet）
@Component
export struct HumanFilesSyncSettingsDialog {
  aboutToAppear(): void {
  }

  bag: HfSyncSettingsBag = new HfSyncSettingsBag();

  build() {
    HumanFilesSyncSettingsSheet({
      isDark: this.bag.isDark,
      canRecursive: this.bag.canRecursive,
      onClose: (): void => {
        this.bag.onClose();
      }
    })
  }
}
