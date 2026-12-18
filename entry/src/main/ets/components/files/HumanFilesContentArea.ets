/*
 * 个人文件页 · 内容区（自 pages/HumanFilesPage.ets 的 contentArea / listArea / detailPane
 * 三个 @Builder 拆出；行为保持）。
 *
 * 分支与旧页逐字节同源：
 *   - 搜索激活（searchTerm 非空且未标不可用）→ HumanFilesSearchResults（命中/上限/加载更多/重试）；
 *   - 六态 READY → 紧凑刷新/过期横幅 → 宽屏主从分栏（HumanFilesSplitPane：左列表区 + 右详情槽）
 *     或窄屏单列列表区；列表区按 view 分派 树 / 网格 / 列表三 pane；
 *   - 其他状态 → StateView 全态（含空态 CTA / 设置入口 / 取消等待 / 重试）。
 *
 * 状态同步：页面壳 @State 唯一事实源，本组件只收 @Prop + 回调上抛；列表区/详情槽的派生
 * （排序、宽屏门槛、列表可用宽、详情条目反查、搜索命中）走 services/files 与 HumanFilesLogic，
 * 与旧页同口径。行点击/菜单动作/加载更多/重试等全部回调给页面壳执行（确保页面状态唯一）。
 */
import { t } from '../../services/I18n';
import { LoadState } from '../../services/LoadState';
import { HfEntry } from '../../services/AtHumanFilesModels';
import {
  HfSearchHits,
  HF_SEARCH_RESULT_CAP,
  HF_VIEW_GRID,
  HF_VIEW_TREE,
  hfParseSearchQuery,
  hfRankSearch,
  hfSortEntriesBy
} from '../humanfiles/HumanFilesLogic';
import {
  hfDetailEntryOf,
  hfListWOf,
  hfPaneEntryOf,
  hfSearchActiveOf,
  hfWideOf,
  HF_DETAIL_W
} from '../../services/files/humanFilesPageLogic';
import { HumanFilesTreePane } from '../humanfiles/HumanFilesTreePane';
import { HumanFilesGridPane } from '../humanfiles/HumanFilesGridPane';
import { HumanFilesListPane } from '../humanfiles/HumanFilesListPane';
import { HumanFilesSplitPane } from '../humanfiles/HumanFilesSplitPane';
import { HumanFilesSearchResults } from '../humanfiles/HumanFilesSearchResults';
import { HumanFilesDetailPane } from '../humanfiles/HumanFilesDetailPane';
import { StateView } from '../StateView';

@Component
export struct HumanFilesContentArea {
  aboutToAppear(): void {
  }

  @Prop isDark: boolean = false;
  @Prop pageW: number = 0;
  // 列表/排序/分页
  @Prop entries: HfEntry[] = [];
  @Prop selected: string[] = [];
  @Prop multiSelect: boolean = false;
  @Prop view: string = 'list';
  @Prop sortKey: string = 'name';
  @Prop sortAsc: boolean = true;
  @Prop loading: boolean = true;
  @Prop errorText: string = '';
  @Prop nextKey: string = '';
  @Prop loadingMore: boolean = false;
  @Prop currentDir: string = '';
  // 搜索
  @Prop searchRaw: string = '';
  @Prop searchTerm: string = '';
  @Prop searchEntries: HfEntry[] = [];
  @Prop searchLoading: boolean = false;
  @Prop searchLoadingMore: boolean = false;
  @Prop searchError: string = '';
  @Prop searchUnavailable: boolean = false;
  @Prop searchNextKey: string = '';
  // 六态 / 刷新 / 过期 / 慢加载
  @Prop loadState: LoadState = LoadState.LOADING;
  @Prop loadDetail: string = '';
  @Prop refreshSlow: boolean = false;
  @Prop refreshElapsed: number = 0;
  @Prop stale: boolean = false;
  @Prop staleDetail: string = '';
  @Prop slowElapsed: number = 0;
  @Prop slowCancelled: boolean = false;
  @Prop showSettings: boolean = false;
  // 详情槽（宽屏内联）
  @Prop detailRel: string = '';
  @Prop detailIsDir: boolean = false;
  // 动作回调（全部回页面壳执行）
  onActivate: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onMenuAction: (e: HfEntry, action: string) => void = (_e: HfEntry, _action: string): void => {};
  onSearchLoadMore: () => void = (): void => {};
  onSearchRetry: () => void = (): void => {};
  onCancelSlow: () => void = (): void => {};
  onRetry: () => void = (): void => {};
  onSettings: () => void = (): void => {};
  onUploadCta: () => void = (): void => {};
  onReloadCurrent: () => void = (): void => {};
  onEnterDir: (dir: string) => void = (_dir: string): void => {};
  onRowTap: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onToggleSelect: (rel: string) => void = (_rel: string): void => {};
  onSort: (key: string, asc: boolean) => void = (_key: string, _asc: boolean): void => {};
  onSelectAll: () => void = (): void => {};
  onLoadMore: () => void = (): void => {};
  onDetailPreview: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onDetailDownload: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onDetailOverwrite: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onDetailDelete: (e: HfEntry) => void = (_e: HfEntry): void => {};
  fetchDir: (dir: string) => Promise<HfEntry[]> = (_dir: string): Promise<HfEntry[]> => Promise.resolve([]);

  private searchHits(): HfSearchHits {
    return hfRankSearch(this.searchEntries, hfParseSearchQuery(this.searchRaw));
  }

  private sortedEntries(): HfEntry[] {
    return hfSortEntriesBy(this.entries, this.sortKey, this.sortAsc);
  }

  // 空态文案（旧页 emptyText 口径；三视图共用同一 $r 键，引用多重集保持不变）
  private emptyText(): string {
    return t($r('app.string.at_files_empty'));
  }

  // 三视图切换转场（if/else 分支替换触发 enter/exit）：进场 = 淡入 + 自下方 4vp
  // 上浮，200ms EaseOut；退场 = 瞬时（IDENTITY）——切换瞬间新旧 pane 同处一个
  // Column 且均 layoutWeight(1)，退场带转场则并存期各占半高、动画收尾跳变，
  // 故只保留进场（新视图淡入覆盖，无闪烁）。三 pane 随分支销毁重建，各自滚动
  // 位置不保留（插件同口径：视图切换容器 unmount，滚动位同样重置）。
  private viewSwitchFx: TransitionEffect = TransitionEffect.asymmetric(
    TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 4 }))
      .animation({ duration: 200, curve: Curve.EaseOut }),
    TransitionEffect.IDENTITY)

  // 列表区（按视图分派）
  @Builder
  listArea() {
    if (this.view === HF_VIEW_TREE) {
      HumanFilesTreePane({
        isDark: this.isDark,
        rootDir: this.currentDir,
        rootEntries: this.sortedEntries(),
        loading: this.loading,
        errorText: this.errorText,
        emptyText: this.emptyText(),
        multiSelect: this.multiSelect,
        selected: this.selected,
        fetchDir: (dir: string): Promise<HfEntry[]> => {
          return this.fetchDir(dir);
        },
        onEnterDir: (dir: string): void => {
          this.onEnterDir(dir);
        },
        onRowTap: (e: HfEntry): void => {
          this.onRowTap(e);
        },
        onToggleSelect: (rel: string): void => {
          this.onToggleSelect(rel);
        },
        onMenuAction: (e: HfEntry, action: string): void => {
          this.onMenuAction(e, action);
        },
        onRetryRoot: (): void => {
          this.onReloadCurrent();
        },
        onUploadCta: (): void => {
          this.onUploadCta();
        }
      })
      .transition(this.viewSwitchFx)
    } else if (this.view === HF_VIEW_GRID) {
      HumanFilesGridPane({
        isDark: this.isDark,
        listW: hfListWOf(this.pageW),
        entries: this.sortedEntries(),
        loading: this.loading,
        errorText: this.errorText,
        emptyText: this.emptyText(),
        multiSelect: this.multiSelect,
        selected: this.selected,
        canLoadMore: this.nextKey.length > 0,
        loadingMore: this.loadingMore,
        onToggleSelect: (rel: string): void => {
          this.onToggleSelect(rel);
        },
        onRowTap: (e: HfEntry): void => {
          this.onRowTap(e);
        },
        onMenuAction: (e: HfEntry, action: string): void => {
          this.onMenuAction(e, action);
        },
        onLoadMore: (): void => {
          this.onLoadMore();
        },
        onRetry: (): void => {
          this.onReloadCurrent();
        },
        onUploadCta: (): void => {
          this.onUploadCta();
        }
      })
      .transition(this.viewSwitchFx)
    } else {
      HumanFilesListPane({
        isDark: this.isDark,
        listW: hfListWOf(this.pageW),
        entries: this.sortedEntries(),
        loading: this.loading,
        errorText: this.errorText,
        emptyText: this.emptyText(),
        sortKey: this.sortKey,
        asc: this.sortAsc,
        multiSelect: this.multiSelect,
        selected: this.selected,
        canLoadMore: this.nextKey.length > 0,
        loadingMore: this.loadingMore,
        onSort: (key: string, asc: boolean): void => {
          this.onSort(key, asc);
        },
        onSelectAll: (): void => {
          this.onSelectAll();
        },
        onToggleSelect: (rel: string): void => {
          this.onToggleSelect(rel);
        },
        onRowTap: (e: HfEntry): void => {
          this.onRowTap(e);
        },
        onMenuAction: (e: HfEntry, action: string): void => {
          this.onMenuAction(e, action);
        },
        onLoadMore: (): void => {
          this.onLoadMore();
        },
        onRetry: (): void => {
          this.onReloadCurrent();
        },
        onUploadCta: (): void => {
          this.onUploadCta();
        }
      })
      .transition(this.viewSwitchFx)
    }
  }

  // 宽屏右侧详情槽（目录选中/失效 → 占位；动作回页面壳 ensureOps）
  @Builder
  detailPane() {
    HumanFilesDetailPane({
      isDark: this.isDark,
      mode: 'pane',
      entry: hfPaneEntryOf(this.detailIsDir, hfDetailEntryOf(this.entries, this.searchEntries, this.detailRel)),
      targetRel: this.detailRel,
      childCount: 0,
      loading: this.loading,
      dirEmpty: this.entries.length === 0,
      onPreview: (e: HfEntry): void => {
        this.onDetailPreview(e);
      },
      onDownload: (e: HfEntry): void => {
        this.onDetailDownload(e);
      },
      onOverwrite: (e: HfEntry): void => {
        this.onDetailOverwrite(e);
      },
      onDelete: (e: HfEntry): void => {
        this.onDetailDelete(e);
      }
    })
  }

  build() {
    if (hfSearchActiveOf(this.searchTerm, this.searchUnavailable)) {
      HumanFilesSearchResults({
        isDark: this.isDark,
        entries: this.searchHits().results,
        matched: this.searchHits().matched,
        capped: this.searchHits().capped,
        capN: HF_SEARCH_RESULT_CAP,
        loading: this.searchLoading || this.searchTerm.length === 0,
        errorText: this.searchError,
        hasMore: this.searchNextKey.length > 0,
        loaded: this.searchEntries.length,
        loadingMore: this.searchLoadingMore,
        onActivate: (e: HfEntry): void => {
          this.onActivate(e);
        },
        onMenuAction: (e: HfEntry, action: string): void => {
          this.onMenuAction(e, action);
        },
        onLoadMore: (): void => {
          this.onSearchLoadMore();
        },
        onRetry: (): void => {
          this.onSearchRetry();
        }
      })
    } else if (this.loadState === LoadState.READY) {
      Column() {
        if (this.refreshSlow) {
          StateView({
            state: LoadState.SLOW,
            compact: true,
            isDark: this.isDark,
            elapsedSec: this.refreshElapsed,
            onCancel: (): void => {
              this.onCancelSlow();
            },
            onRetry: (): void => {
              this.onRetry();
            }
          })
            .margin({ bottom: 8 })
        } else if (this.stale) {
          StateView({
            state: LoadState.STALE,
            compact: true,
            isDark: this.isDark,
            detail: this.staleDetail,
            onRetry: (): void => {
              this.onRetry();
            }
          })
            .margin({ bottom: 8 })
        }
        if (hfWideOf(this.pageW)) {
          HumanFilesSplitPane({
            isDark: this.isDark,
            detailW: HF_DETAIL_W,
            showDetail: true,
            listArea: (): void => {
              this.listArea();
            },
            detailArea: (): void => {
              this.detailPane();
            }
          })
            .layoutWeight(1)
        } else {
          this.listArea()
        }
      }
      .width('100%')
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    } else {
      StateView({
        state: this.loadState,
        isDark: this.isDark,
        detail: this.loadDetail,
        elapsedSec: this.slowElapsed,
        skeleton: this.loadState === LoadState.LOADING,
        cancelled: this.slowCancelled,
        emptyTitle: t($r('app.string.load_state_empty_files_title')),
        emptyHint: t($r('app.string.load_state_empty_files_hint')),
        actionLabel: t($r('app.string.at_files_upload')),
        showSettings: this.showSettings,
        onRetry: (): void => {
          this.onRetry();
        },
        onCancel: (): void => {
          this.onCancelSlow();
        },
        onSettings: (): void => {
          this.onSettings();
        },
        onAction: (): void => {
          this.onUploadCta();
        }
      })
        .layoutWeight(1)
    }
  }
}
