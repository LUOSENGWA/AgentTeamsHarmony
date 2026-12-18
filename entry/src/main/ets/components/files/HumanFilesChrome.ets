/*
 * 个人文件页 · 顶部编排区（自 pages/HumanFilesPage.ets 的 build() 连接态上半段拆出；行为保持）。
 *
 * 顺序（与旧页逐字节同源）：
 *   沉浸占位 → 工具条（HumanFilesToolbar）→ 上传队列（HumanFilesUploadQueue）→
 *   重命名/移动进度 → 搜索头 / 面包屑 → 搜索不可用横幅 → 撤销条 → 批量操作条（HumanFilesBatchBar）。
 *
 * 状态同步：页面壳 @State 唯一事实源，本组件只收 @Prop 原始/数组值 + 回调上抛；
 * 间距/窄屏压缩（pageW < 700 → space 6；< BP_MD → 工具条窄形态）与旧页口径一致；
 * 列表区在 HumanFilesContentArea。不跨文件传 @Builder 参数袋。
 */
import { UiTokens } from '../../theme/UiTokens';
import { HfEntry, HfQuota } from '../../services/AtHumanFilesModels';
import { hfParseSearchQuery, hfRankSearch } from '../humanfiles/HumanFilesLogic';
import { HumanFilesToolbar } from '../humanfiles/HumanFilesToolbar';
import { HumanFilesUploadQueue } from '../humanfiles/HumanFilesUploadQueue';
import { HumanFilesBreadcrumbs } from '../humanfiles/HumanFilesBreadcrumbs';
import { HumanFilesBatchBar } from '../humanfiles/HumanFilesBatchBar';
import {
  HumanFilesOpProgressBar,
  HumanFilesSearchHeader,
  HumanFilesSearchUnavailableBar,
  HumanFilesUndoBar
} from './HumanFilesBars';
import {
  hfSelectedBytesOf,
  hfSelectedDirsOf,
  hfSelectedEntriesOf,
  hfWideOf
} from '../../services/files/humanFilesPageLogic';
import { BP_MD } from '../../theme/Breakpoints';

@Component
export struct HumanFilesChrome {
  aboutToAppear(): void {
  }

  @Prop isDark: boolean = false;
  @Prop pageW: number = 0;
  @Prop view: string = 'list';
  @Prop searchRaw: string = '';
  @Prop quota: HfQuota | null = null;
  @Prop quotaFailed: boolean = false;
  @Prop quotaLoading: boolean = false;
  @Prop canEditQuota: boolean = true;
  @Prop trashCount: number = 0;
  @Prop multiSelect: boolean = false;
  @Prop refreshing: boolean = false;
  @Prop syncSupported: boolean = true;
  @Prop entries: HfEntry[] = [];
  @Prop recursive: boolean = false;
  @Prop canRecursive: boolean = false;
  @Prop currentDir: string = '';
  @Prop searchActive: boolean = false;
  @Prop searchEntries: HfEntry[] = [];
  @Prop searchUnavailable: boolean = false;
  @Prop opName: string = '';
  @Prop opStatus: string = '';
  @Prop undoId: string = '';
  @Prop undoName: string = '';
  @Prop selected: string[] = [];
  @Prop dlDone: number = -1;
  @Prop dlTotal: number = 0;
  @Prop batchBusy: boolean = false;
  @Prop uploadNonce: number = 0;
  onView: (index: number) => void = (_index: number): void => {};
  onSearch: (raw: string) => void = (_raw: string): void => {};
  onSearchClear: () => void = (): void => {};
  onUpload: () => void = (): void => {};
  onNewFolder: () => void = (): void => {};
  onTrash: () => void = (): void => {};
  onSyncSettings: () => void = (): void => {};
  onRefresh: () => void = (): void => {};
  onMultiSelectToggle: () => void = (): void => {};
  onEditQuota: () => void = (): void => {};
  onRecursiveToggle: (v: boolean) => void = (_v: boolean): void => {};
  onOpDismiss: () => void = (): void => {};
  onUndo: () => void = (): void => {};
  onEnterDir: (dir: string) => void = (_dir: string): void => {};
  onBatchDownload: () => void = (): void => {};
  onBatchDelete: () => void = (): void => {};
  onClearSelection: () => void = (): void => {};
  onItemFinished: () => void = (): void => {};
  onSearchHeaderClear: () => void = (): void => {};

  private selectedItems(): HfEntry[] {
    return hfSelectedEntriesOf(this.entries, this.selected);
  }

  build() {
    Column({ space: (this.pageW > 0 && this.pageW < 700) ? 6 : 10 }) {
      // 真沉浸：内容紧贴标题栏下沿开始（占位=栏高）
      Column()
        .width('100%')
        .height(UiTokens.secondaryTopInset)
      // 工具条（插件 FilesToolbar）
      HumanFilesToolbar({
        isDark: this.isDark,
        narrow: this.pageW > 0 && this.pageW < BP_MD,
        compactActions: this.pageW > 0 && this.pageW < 700,
        view: this.view,
        searchRaw: this.searchRaw,
        searchTooShort: hfParseSearchQuery(this.searchRaw).tooShort,
        quota: this.quota,
        quotaFailed: this.quotaFailed,
        quotaLoading: this.quotaLoading,
        canEditQuota: this.canEditQuota,
        trashCount: this.trashCount,
        multiSelect: this.multiSelect,
        refreshing: this.refreshing,
        syncSupported: this.syncSupported,
        onView: (index: number): void => {
          this.onView(index);
        },
        onSearch: (raw: string): void => {
          this.onSearch(raw);
        },
        onSearchClear: (): void => {
          this.onSearchClear();
        },
        onUpload: (): void => {
          this.onUpload();
        },
        onNewFolder: (): void => {
          this.onNewFolder();
        },
        onTrash: (): void => {
          this.onTrash();
        },
        onSyncSettings: (): void => {
          this.onSyncSettings();
        },
        onRefresh: (): void => {
          this.onRefresh();
        },
        onMultiSelectToggle: (): void => {
          this.onMultiSelectToggle();
        },
        onEditQuota: (): void => {
          this.onEditQuota();
        },
        // 窄屏细行数据（配额/计数/递归；页面 @State → @Prop 保响应式）
        entryCount: this.entries.length,
        recursive: this.recursive,
        canRecursive: this.canRecursive,
        onRecursiveToggle: (v: boolean): void => {
          this.onRecursiveToggle(v);
        }
      })
      // 上传队列（空队列不渲染）
      HumanFilesUploadQueue({
        isDark: this.isDark,
        targetDir: this.currentDir,
        targetEntries: this.entries,
        pickerNonce: this.uploadNonce,
        compact: !hfWideOf(this.pageW),
        onItemFinished: (): void => {
          this.onItemFinished();
        }
      })
      // 重命名 / 移动进度
      if (this.opName.length > 0) {
        HumanFilesOpProgressBar({
          opName: this.opName,
          opStatus: this.opStatus,
          onDismiss: (): void => {
            this.onOpDismiss();
          }
        })
      }
      if (this.searchActive) {
        HumanFilesSearchHeader({
          matched: hfRankSearch(this.searchEntries, hfParseSearchQuery(this.searchRaw)).matched,
          isDark: this.isDark,
          onClear: (): void => {
            this.onSearchHeaderClear();
          }
        })
      } else if (this.currentDir.length > 0) {
        // 根目录面包屑本就 0 高不渲染内容，直接跳过占位（省一段列间距）
        HumanFilesBreadcrumbs({
          isDark: this.isDark,
          dirRel: this.currentDir,
          onEnter: (dir: string): void => {
            this.onEnterDir(dir);
          }
        })
      }
      if (this.searchUnavailable) {
        HumanFilesSearchUnavailableBar()
      }
      if (this.undoId.length > 0) {
        HumanFilesUndoBar({
          undoName: this.undoName,
          isDark: this.isDark,
          onUndo: (): void => {
            this.onUndo();
          }
        })
      }
      if (this.selected.length > 0) {
        HumanFilesBatchBar({
          isDark: this.isDark,
          count: this.selected.length,
          bytes: hfSelectedBytesOf(this.selectedItems()),
          dirCount: hfSelectedDirsOf(this.selectedItems()),
          dlDone: this.dlDone,
          dlTotal: this.dlTotal,
          busy: this.batchBusy,
          onDownload: (): void => {
            this.onBatchDownload();
          },
          onDelete: (): void => {
            this.onBatchDelete();
          },
          onCancel: (): void => {
            this.onClearSelection();
          }
        })
      }
    }
    .width('100%')
  }
}
