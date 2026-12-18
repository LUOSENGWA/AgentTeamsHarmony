/*
 * 团队产物宽屏双栏（拆分自 pages/ArtifactsPage.ets，含约束修复）：
 * 左文件树（可拖宽）+ 10vp 拖拽把手 + 右文件列表。
 * 树列宽不再只受持久化/拖拽范围（200-480）约束：
 *   effectiveTreeW = min(treeColW, 内容列宽 − 把手10 − 右列表下限320)，下限 200。
 *   窗口缩到双栏下限 800-840vp / 旋转分屏收窄后，右列表区恒 ≥320vp，卡片按钮区不再被挤压截断。
 * 树列宽状态与持久化收在本组件（进场读 / 拖拽结束 400ms 防抖写 / 退场 flush，
 * AtDraftPersist 同契约；宽→窄布局切换时组件销毁同样走 flush）。
 */
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import {
  ArtProjectNode,
  ArtFileEntry,
  TreeColWPersist,
  TREE_COL_W_DEFAULT,
  TREE_COL_W_MIN,
  TREE_COL_W_MAX,
  PANE_HANDLE_W,
  LIST_PANE_MIN_W
} from './ArtifactsModels';
import { ArtifactsTreePane } from './ArtifactsTreePane';
import { ArtifactsFileListPane } from './ArtifactsFileListPane';
import { hostContext } from '../../services/HostContext';

const TREE_W_FLUSH_MS: number = 400;

@Component
export struct ArtifactsSplitPane {
  // 内容列宽（vp，页面按断点夹宽后传入；树宽钳制用）
  contentW: number = 0;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 树（数据以新引用数组传入）
  selectedKey: string = '';
  expandedKeys: string[] = [];
  projectNodes: ArtProjectNode[] = [];
  projectFilesCount: number = 0;
  attachments: ArtFileEntry[] = [];
  projectsLoadingMark: boolean = false;
  projectsEmptyText: string = '';
  // 列表（断点列数由页面算好传入）
  lanes: number = 1;
  listFiles: ArtFileEntry[] = [];
  listEmptyText: string = '';
  listBusyKey: string = '';
  // 回调
  onSelect: (key: string) => void = (_key: string): void => {};
  onToggleExpand: (key: string) => void = (_key: string): void => {};
  onView: (f: ArtFileEntry) => void = (_f: ArtFileEntry): void => {};
  onDownload: (f: ArtFileEntry) => void = (_f: ArtFileEntry): void => {};

  // 左树列宽（vp，可拖拽 + 持久化）；dragStartW = 拖拽起始宽（-1 = 未在拖）
  @State treeColW: number = TREE_COL_W_DEFAULT;
  private dragStartW: number = -1;
  private saveTimer: number = -1;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.Context = hostContext(this.getUIContext());
    void TreeColWPersist.load(ctx).then((v: number): void => {
      this.treeColW = v;
    });
  }

  aboutToDisappear(): void {
    // 拖拽防抖写尚未落盘 → 组件销毁前立即 flush
    if (this.saveTimer >= 0) {
      clearTimeout(this.saveTimer);
      this.saveTimer = -1;
      const ctx: common.Context = hostContext(this.getUIContext());
      void TreeColWPersist.flush(ctx, this.treeColW);
    }
  }

  // 按当前内容列可用宽钳制树宽 —— 保证右列表区恒 ≥ LIST_PANE_MIN_W
  private effectiveTreeW(): number {
    const avail: number = this.contentW - PANE_HANDLE_W - LIST_PANE_MIN_W;
    if (avail <= TREE_COL_W_MIN) {
      return TREE_COL_W_MIN;
    }
    return Math.min(this.treeColW, Math.max(TREE_COL_W_MIN, avail));
  }

  private saveDebounced(): void {
    if (this.saveTimer >= 0) {
      clearTimeout(this.saveTimer);
    }
    const v: number = this.treeColW;
    this.saveTimer = setTimeout((): void => {
      this.saveTimer = -1;
      const ctx: common.Context = hostContext(this.getUIContext());
      void TreeColWPersist.flush(ctx, v);
    }, TREE_W_FLUSH_MS);
  }

  build() {
    Row() {
      Column() {
        Scroll() {
          Column() {
            ArtifactsTreePane({
              isDark: this.isDark,
              selectedKey: this.selectedKey,
              expandedKeys: this.expandedKeys,
              projectNodes: this.projectNodes,
              projectFilesCount: this.projectFilesCount,
              attachments: this.attachments,
              projectsLoadingMark: this.projectsLoadingMark,
              projectsEmptyText: this.projectsEmptyText,
              onSelect: (key: string): void => {
                this.onSelect(key);
              },
              onToggleExpand: (key: string): void => {
                this.onToggleExpand(key);
              }
            })
          }
          .width('100%')
          .padding({ bottom: 20 })
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
        .align(Alignment.Top)
      }
      .width(this.effectiveTreeW())
      .height('100%')
      .padding({ left: 16, right: 0, top: 14 })
      .alignItems(HorizontalAlign.Start)

      // 拖拽把手（Web 拖拽列同规格：范围 200-480vp，宽度持久化）
      Column() {
        Column()
          .width(3)
          .height(44)
          .borderRadius(1.5)
          .backgroundColor($r('app.color.line'))
      }
      .width(PANE_HANDLE_W)
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)
      .backgroundColor(Color.Transparent)
      .gesture(
        PanGesture({ direction: PanDirection.Horizontal })
          .onActionUpdate((ev: GestureEvent): void => {
            // offsetX = 相对手势起点的累计偏移
            if (this.dragStartW < 0) {
              this.dragStartW = this.treeColW;
            }
            const next: number = this.dragStartW + ev.offsetX;
            this.treeColW = Math.max(TREE_COL_W_MIN, Math.min(TREE_COL_W_MAX, next));
          })
          .onActionEnd((): void => {
            this.dragStartW = -1;
            this.saveDebounced();
          })
          .onActionCancel((): void => {
            this.dragStartW = -1;
          })
      )

      Column() {
        ArtifactsFileListPane({
          isDark: this.isDark,
          lanes: this.lanes,
          files: this.listFiles,
          emptyText: this.listEmptyText,
          busyKey: this.listBusyKey,
          onView: (f: ArtFileEntry): void => {
            this.onView(f);
          },
          onDownload: (f: ArtFileEntry): void => {
            this.onDownload(f);
          }
        })
      }
      .layoutWeight(1)
      .height('100%')
      .padding({ left: 10, right: 16, top: 14 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .layoutWeight(1)
  }
}
