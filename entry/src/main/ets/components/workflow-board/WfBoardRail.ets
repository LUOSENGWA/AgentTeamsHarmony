/*
 * 工作流看板 · 项目轨道（宽屏虚拟化 LazyForEach 列表 / 窄屏平铺卡片；自
 * components/WorkflowBoard.ets 的 railView/railFlowView/railCard + RailDataSource 行为保持拆出）。
 *
 * 状态同步：events/sortBy/selected/wide 经 @Prop（壳 @State 唯一事实源）；railData/railScroller 为
 * 壳持有的稳定对象（LazyForEach 数据源与滚动器，壳在 load/sortBy @Watch 时 reload）。
 * 行点击回调上抛（壳 openDetail 三分支唯一出口）。
 * 宽屏：List + LazyForEach(cachedCount 3) + 尾部占位；窄屏：ForEach 平铺（外层 List 唯一滚动容器）。
 * 相对旧 railView 仅多一层单根包装列（宽 100%；宽屏 layoutWeight 1 撑满受控高）——其余键/样式同源。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { WorkflowEvent, shortIdOf, wfGroup, wfStatusColor } from '../../services/AtWorkflow';
import { fmtWfTime, wfGroupLabelOf } from '../WfPanelsCommon';
import { depsCountOf, sortedEventsOf } from '../../services/workflow-board/wfBoardCore';

// 拓扑轨道数据源（长列表 LazyForEach 虚拟化，ChatDataSource 同款实现）
export class RailDataSource implements IDataSource {
  private rows: WorkflowEvent[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.rows.length;
  }

  getData(index: number): WorkflowEvent {
    return this.rows[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const i: number = this.listeners.indexOf(listener);
    if (i >= 0) {
      this.listeners.splice(i, 1);
    }
  }

  reload(newRows: WorkflowEvent[]): void {
    this.rows = newRows;
    for (const l of this.listeners) {
      l.onDataReloaded();
    }
  }
}

@Component
export struct WfBoardRail {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop wide: boolean = false;
  @Prop events: WorkflowEvent[] = [];
  @Prop sortBy: string = 'time_desc';
  @Prop selected: string = '';

  // 壳持有的稳定对象（LazyForEach 数据源 / 滚动器；同一实例传入）
  railData: RailDataSource = new RailDataSource();
  railScroller: Scroller = new Scroller();

  // 行点击上抛（壳 openDetail，三分支唯一出口）
  onOpen: (ev: WorkflowEvent) => void = (_ev: WorkflowEvent): void => {};

  // 轨道卡（卡化）：常驻左 3px 状态色条 + 标题（两行上限，超出省略）
  // + 状态徽标（组色 10% 底 + 组色字）+ meta 行（N 任务 · M 依赖，at_wf_dag_stats 复用）
  // + 右对齐时间；卡 bg/1px 描边/12 圆角/12 padding 统一 token 化，选中 = 状态色描边。
  // 唯一带行点击的列表入口（看板卡行无点击）→ openDetail（三分支唯一出口）。
  @Builder
  railCard(ev: WorkflowEvent) {
    ListItem() {
      Row({ space: 10 }) {
        Column()
          .width(3)
          .borderRadius(1.5)
          .backgroundColor(wfStatusColor(wfGroup(ev.status)))
        Column({ space: 4 }) {
          Text(ev.title.length > 0 ? ev.title : shortIdOf(ev.runId))
            .fontSize(UiTokens.fsCaption)
            .fontWeight(600)
            .lineHeight(15)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .wordBreak(WordBreak.BREAK_ALL)
            .width('100%')
          Row({ space: 6 }) {
            Text(t(wfGroupLabelOf(wfGroup(ev.status))))
              .fontSize(UiTokens.fsChip)
              .fontColor(wfStatusColor(wfGroup(ev.status)))
              .backgroundColor(`${wfStatusColor(wfGroup(ev.status))}1A`)
              .borderRadius(UiTokens.chipRadius)
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .flexShrink(0)
            Text(tf($r('app.string.at_wf_dag_stats'), ev.nodes.length, depsCountOf(ev)))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (ev.ts > 0) {
              Text(fmtWfTime(ev.ts))
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_secondary'))
                .flexShrink(0)
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .padding(12)
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(12)
      .border({
        width: 1,
        color: this.selected === ev.runId ? wfStatusColor(wfGroup(ev.status)) : $r('app.color.line')
      })
      .onClick((): void => {
        this.onOpen(ev);
      })
    }
    .margin({ bottom: 8 })
  }

  build() {
    Column() {
      if (this.wide) {
        // 项目轨道（Web ProjectRail 口径，卡化 + 虚拟化）：
        // List + LazyForEach（cachedCount 3 长列表虚拟化，ChatRoomList 同款）；行 = railCard 独立卡；
        // List 撑满宿主给的受控高，内部独立滚。
        if (this.events.length > 0) {
          List({ scroller: this.railScroller }) {
            LazyForEach(this.railData, (ev: WorkflowEvent): void => {
              ListItem() {
                this.railCard(ev)
              }
            }, (ev: WorkflowEvent): string => ev.runId)
            // 尾部占位：容器铺到屏幕底边后，靠这段占位让末张卡能滚过悬浮 tab 栏
            ListItem() {
              Column().width('100%').height(UiTokens.bottomInset)
            }
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Auto)
          .cachedCount(3)
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
        }
      } else {
        // 窄屏看板：卡片平铺（不用嵌套 List）——外层页 List 才是唯一滚动容器，
        // 这样 HdsNavigation 标题栏的 bindToScrollable 才能随滚动收缩。
        // 行数 ~40，ForEach 足够；列表尾占位在外层 List 统一处理。
        if (this.events.length > 0) {
          Column({ space: 8 }) {
            ForEach(sortedEventsOf(this.events, this.sortBy), (ev: WorkflowEvent): void => {
              this.railCard(ev)
            }, (ev: WorkflowEvent): string => ev.runId)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(this.wide ? 1 : 0)
  }
}
