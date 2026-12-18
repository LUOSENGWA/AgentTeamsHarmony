/*
 * 工作流看板 · 宽屏 master-detail 双栏（左项目轨道 + 拖拽条 + 右详情；自
 * components/WorkflowBoard.ets 的 wideDetailPanes/railDragBar 行为保持拆出）。
 *
 * 状态同步：railW 经 @Link 与壳双向同步（拖拽调宽即时生效；松手回调壳落盘 WfViewMem）；
 * events/selected/view/conn/isDark/pageW 经 @Prop；railData/railScroller 为壳持有稳定对象。
 * 右栏：选中有效 → 选中项目；否则回落首个有任务项目（effEventOf 同旧 detailRunId 口径）；
 * 无项目 → 「选择项目」占位。WfProjectDetail 的 onChanged（重取）/ onOpenRoom（进入任务群）回调上抛。
 * 拖拽几何、24vp 命中区/3vp 竖线、windowX 绝对坐标与旧 railDragBar 逐字节同源。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { AtConnection } from '../../services/ConnectionStore';
import { WorkflowEvent } from '../../services/AtWorkflow';
import { WfProjectDetail } from '../WfProjectDetail';
import { WfBoardRail, RailDataSource } from './WfBoardRail';
import { RAIL_MAX_W, RAIL_MIN_W, effEventOf } from '../../services/workflow-board/wfBoardCore';

@Component
export struct WfBoardDetailPanes {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  // 左轨宽（壳 @State；拖拽即时双向同步，松手由壳落盘 WfViewMem）
  @Link railW: number;
  @Prop events: WorkflowEvent[] = [];
  @Prop selected: string = '';
  @Prop view: string = '';
  @Prop conn: AtConnection | null = null;
  @Prop isDark: boolean = false;
  @Prop pageW: number = 0;

  // 壳持有的稳定对象（LazyForEach 数据源 / 滚动器；同一实例传入）
  railData: RailDataSource = new RailDataSource();
  railScroller: Scroller = new Scroller();

  // 动作回调上抛（壳落盘左轨宽 / 重取 / 任务群跳转 / 开详情）
  onRailCommit: (w: number) => void = (_w: number): void => {};
  onChanged: () => void = (): void => {};
  onOpenRoom: (roomId: string) => void = (_roomId: string): void => {};
  onOpenDetail: (ev: WorkflowEvent) => void = (_ev: WorkflowEvent): void => {};

  // 左轨拖拽基线（窗口坐标系 px：拖拽中左栏宽度变化会平移拖拽条自身，
  // 用组件相对坐标会形成反馈环，故取 windowX 绝对坐标算增量）
  private railDragging: boolean = false;
  private railDragStartW: number = 320;   // 初始值 = LEFT_RAIL_W（壳记忆恢复后以 @Link 为准）
  private railDragStartX: number = 0;

  private effEvent(): WorkflowEvent | null {
    return effEventOf(this.selected, this.events);
  }

  // 非空取右栏实际展示项目（空态兜底新对象，调用前须先判 effEvent() !== null）
  private pickEff(): WorkflowEvent {
    const ev: WorkflowEvent | null = this.effEvent();
    return ev === null ? new WorkflowEvent() : ev;
  }

  // 拖拽条 = Web startRailDrag 等价落法：24vp 命中区（触屏最小可触口径）内嵌 3vp 竖线
  // （Web 6px 列内 3px 线同几何），按住横移即调左栏宽，松手落盘（WfViewMem）。
  @Builder
  railDragBar() {
    Column() {
      Column()
        .width(3)
        .height('60%')
        .borderRadius(1.5)
        .backgroundColor($r('app.color.line'))
    }
    .width(24)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .onTouch((ev: TouchEvent): void => {
      // Up/Cancel 阶段 touches 恒为空：判空守卫（裸取 [0] 在后续分支引用 t0 时直接 TypeError）
      const t0: TouchObject | undefined = ev.touches.length > 0 ? ev.touches[0] : undefined;
      if (ev.type === TouchType.Down) {
        if (t0 === undefined) {
          return;
        }
        this.railDragging = true;
        this.railDragStartW = this.railW;
        this.railDragStartX = t0.windowX;
      } else if (ev.type === TouchType.Move) {
        if (this.railDragging && t0 !== undefined) {
          // windowX 为窗口坐标系 px（组件相对坐标会随拖拽条自身平移形成反馈环）
          const dw: number = this.getUIContext().px2vp(t0.windowX - this.railDragStartX);
          this.railW = Math.max(RAIL_MIN_W, Math.min(RAIL_MAX_W, this.railDragStartW + dw));
        }
      } else if (ev.type === TouchType.Up || ev.type === TouchType.Cancel) {
        if (this.railDragging) {
          this.railDragging = false;
          this.onRailCommit(this.railW);
        }
      }
    })
  }

  build() {
    Row() {
      Column() {
        WfBoardRail({
          wide: true,
          events: this.events,
          sortBy: '',
          selected: this.selected,
          railData: this.railData,
          railScroller: this.railScroller,
          onOpen: (ev: WorkflowEvent): void => {
            this.onOpenDetail(ev);
          }
        })
      }
      .width(this.railW)
      .height('100%')
      .padding({ left: UiTokens.pageHMargin, right: 8, top: 14 })
      .alignItems(HorizontalAlign.Start)

      this.railDragBar()

      Column() {
        Scroll() {
          Column() {
            if (this.effEvent() === null) {
              Text(t($r('app.string.at_wf_select_project')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.text_tertiary'))
                .width('100%')
                .textAlign(TextAlign.Center)
                .padding({ top: 60 })
            } else {
              WfProjectDetail({
                ev: this.pickEff(),
                view: this.view,
                conn: this.conn,
                isDark: this.isDark,
                gridWide: true,
                pageW: this.pageW,
                onChanged: (): void => {
                  this.onChanged();
                },
                onOpenRoom: (roomId: string): void => {
                  this.onOpenRoom(roomId);
                }
              })
            }
          }
          .width('100%')
          .padding({ bottom: 20 })
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
        .align(Alignment.Top)
      }
      .layoutWeight(1)
      .height('100%')
      .padding({ left: 8, right: UiTokens.pageHMargin, top: 14 })
      .alignItems(HorizontalAlign.Start)
    }
    // List 上下文中 layoutWeight 不生效：双栏占满视口高用平台百分比约束
    .width('100%')
    .height('100%')
  }
}
