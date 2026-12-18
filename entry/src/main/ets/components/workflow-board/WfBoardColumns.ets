/*
 * 工作流看板 · 看板视图（8 列三档布局 + 列壳 + 任务卡；自 components/WorkflowBoard.ets 的
 * boardView/boardColumn/boardColumnInner/boardCard 行为保持拆出）。
 *
 * 状态同步：events/pageW/pageH 经 @Prop（壳 @State 唯一事实源）；任务标题点按（开任务详情）与
 * × 取消（WfTaskCancelDialog）回调上抛（壳统一开窗/确认框栅栏）。
 * 派生走 services/workflow-board/wfBoardCore + wfBoardText（列聚合 / 三档形态 / 卡区限高 /
 * 网格行切分 / 列标签 / 空态文案）。UI 相对旧 boardView 仅多一层单根包装列（宽 100%），
 * 三档布局/间距/限高/键与旧代码逐字节同源。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { BOARD_COLUMNS, WfNode, WorkflowEvent, boardColumnColor } from '../../services/AtWorkflow';
import { WfBoardCard } from '../WfPanelsCard';
import {
  BoardTaskRef,
  boardEmptyKindOf,
  boardGridRowsOf,
  boardModeOf,
  boardTaskCountOf,
  colTasksOf,
  eventOfRunOf,
  gridCardMaxHOf
} from '../../services/workflow-board/wfBoardCore';
import { boardEmptyTextOf, colLabelOf } from '../../services/workflow-board/wfBoardText';

@Component
export struct WfBoardColumns {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop events: WorkflowEvent[] = [];
  @Prop pageW: number = 0;
  @Prop pageH: number = 0;

  // 动作回调上抛（壳开任务详情窗口 / 取消确认框）
  onTaskTap: (ev: WorkflowEvent, taskId: string) => void = (_ev: WorkflowEvent, _taskId: string): void => {};
  onCancel: (runId: string, node: WfNode) => void = (_runId: string, _node: WfNode): void => {};

  private mode(): string {
    return boardModeOf(this.pageW);
  }

  private emptyKind(): string {
    return boardEmptyKindOf(this.events.length, boardTaskCountOf(this.events));
  }

  // 看板任务卡（Web BoardCard 对齐）——委派 WfPanelsCard 的 WfBoardCard 共享件
  // （卡片详情任务格同一件；标题→任务详情 / × 取消经本类出口）。
  @Builder
  boardCard(task: BoardTaskRef, cardW: Length) {
    WfBoardCard({
      node: task.node,
      runId: task.runId,
      projectTitle: task.projectTitle,
      cardW: cardW,
      onTitleTap: (taskId: string, runId: string): void => {
        const ev: WorkflowEvent | null = eventOfRunOf(this.events, runId);
        if (ev !== null) {
          this.onTaskTap(ev, taskId);
        }
      },
      onCancel: (node: WfNode, runId: string): void => {
        this.onCancel(runId, node);
      }
    })
  }

  // 列壳（三档共用：1px 描边 + 圆角 10 + cardBg + 8 padding）：
  //  stacked → 全宽；grid → 视觉行内等宽（layoutWeight 1，Web minmax(0,1fr) 同口径）
  @Builder
  boardColumn(col: string, stacked: boolean) {
    if (stacked) {
      Column() {
        this.boardColumnInner(col)
      }
      .width('100%')
      .padding(8)
      .backgroundColor($r('app.color.card_bg'))
      .border({ width: 1, color: $r('app.color.line') })
      .borderRadius(10)
    } else {
      Column() {
        this.boardColumnInner(col)
      }
      .layoutWeight(1)
      // 网格列防溢出：layoutWeight 子项默认 min 宽 = 内容宽，长标题/长 tag 会把列撑爆
      //（minmax(0,1fr) 同口径，constraintSize.minWidth 0 等效 flexShrink 防御）
      .constraintSize({ minWidth: 0 })
      .padding(8)
      .backgroundColor($r('app.color.card_bg'))
      .border({ width: 1, color: $r('app.color.line') })
      .borderRadius(10)
    }
  }

  // 列内（共用列头：色点 + 「标签（n）」同色 Bold；卡区随档切换）：
  //  stacked → 卡横滚（165vp、gap 8、底 2vp 让位横滚条，Web 同值）；
  //  grid2/grid3 → 卡纵堆全宽（gap 8），卡区 maxHeight = gridCardMaxH()（Web 40vh/30vh 同口径）
  @Builder
  boardColumnInner(col: string) {
    Row({ space: 6 }) {
      Row()
        .width(8)
        .height(8)
        .borderRadius(4)
        .flexShrink(0)
        .backgroundColor(boardColumnColor(col))
      Text(`${t(colLabelOf(col))}（${colTasksOf(this.events, col).length}）`)
        .fontSize(12.5)
        .fontWeight(FontWeight.Bold)
        .fontColor(boardColumnColor(col))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ bottom: colTasksOf(this.events, col).length > 0 ? 8 : 0 })

    if (colTasksOf(this.events, col).length > 0) {
      if (this.mode() === 'stacked') {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(colTasksOf(this.events, col), (task: BoardTaskRef): void => {
              this.boardCard(task, 165)
            }, (task: BoardTaskRef, i: number): string =>
              `st${col}·${task.runId}·${task.node.id}·${task.node.status}·${task.node.name}·${i}`)
          }
          .alignItems(VerticalAlign.Top)
          // 行底 2vp 让位横滚条（Web 同值 paddingBottom: 2）
          .padding({ bottom: 2 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        // 横滚限位吸附 = Web scrollSnapType 'x proximity' + snapAlign start 等价：
        // 分页点 173 = 卡宽 165 + gap 8（末卡无尾 gap，尾位由 Spring 回弹兜底）
        .scrollSnap({ snapAlign: ScrollSnapAlign.START, snapPagination: 173 })
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
        .width('100%')
      } else {
        Scroll() {
          Column({ space: 8 }) {
            ForEach(colTasksOf(this.events, col), (task: BoardTaskRef): void => {
              this.boardCard(task, '100%')
            }, (task: BoardTaskRef, i: number): string =>
              `gd${col}·${task.runId}·${task.node.id}·${task.node.status}·${task.node.name}·${i}`)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .scrollable(ScrollDirection.Vertical)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
        .width('100%')
        .constraintSize({ maxHeight: gridCardMaxHOf(this.mode(), this.pageH) })
      }
    } else {
      // 空列占位（空列原为 0 高，grid 行塌成一条线）——纯视觉虚线框；
      // 现有 board-empty i18n 是整板空态句不复用，且不加新 key（string.json 多会话争用）
      Column()
        .width('100%')
        .height(56)
        .borderRadius(8)
        .border({ width: 1, style: BorderStyle.Dashed, color: $r('app.color.line') })
    }
  }

  build() {
    Column() {
      if (this.emptyKind().length > 0) {
        Text(boardEmptyTextOf(this.events.length))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 60, bottom: 60 })
          .wordBreak(WordBreak.BREAK_ALL)
      } else if (this.mode() === 'stacked') {
        Column({ space: 8 }) {
          ForEach(BOARD_COLUMNS, (col: string): void => {
            this.boardColumn(col, true)
          }, (col: string): string => `st:${col}`)
        }
        .width('100%')
      } else {
        Column({ space: 8 }) {
          ForEach(boardGridRowsOf(this.mode()), (row: string[]): void => {
            Row({ space: 8 }) {
              ForEach(row, (col: string): void => {
                this.boardColumn(col, false)
              }, (col: string): string => `c:${col}`)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
          }, (row: string[], ri: number): string => `row:${ri}:${row.join('|')}`)
        }
        .width('100%')
      }
    }
    .width('100%')
  }
}
