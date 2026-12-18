/*
 * 工作流看板 · 顶部工具条 + 失败/降级横幅（自 components/WorkflowBoard.ets 的
 * topBar/infoTipBuilder/failBanner/roomsBanner 行为保持拆出）。
 *
 * 状态同步：项目数/刷新中/排序/加载与降级标记经 @Prop 由组件壳传入；排序变更与手动刷新
 * 回调上抛（壳写 @State 并触发 load / 轮询）。ⓘ 说明弹层为组件内局部状态（同旧页局部
 * @State infoTip）；排序选项/标签走 services/workflow-board/wfBoardText。
 * 失败横幅条件与旧 build 一致：apiOk=false 且 events 空且非 loading → 失败横幅；否则
 * fromRooms → 降级房间扫描横幅。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { popupMaterial } from '../../theme/MenuMaterial';
import { failTextOf } from '../../services/AtWorkflow';
import { sortIndexKeyOf } from '../../services/workflow-board/wfBoardCore';
import { sortLabelOf, sortOptionsOf } from '../../services/workflow-board/wfBoardText';

@Component
export struct WfBoardTopBar {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop eventsCount: number = 0;
  @Prop refreshing: boolean = false;
  @Prop sortBy: string = 'time_desc';
  @Prop apiOk: boolean = true;
  @Prop loading: boolean = true;
  @Prop fromRooms: boolean = false;
  @Prop failReason: string = '';
  @Prop failDetail: string = '';

  // 动作回调上抛（壳写 @State / 触发 load）
  onSort: (key: string) => void = (_key: string): void => {};
  onRefresh: () => void = (): void => {};

  // topBar ⓘ 说明弹层（长按唤起，外部点按经 onWillDismiss 收）
  @State infoTip: boolean = false;

  // topBar ⓘ 说明弹层内容（文案与 Web WbTooltip 逐字一致）
  @Builder
  infoTipBuilder() {
    Text($r('app.string.at_wf_view_tooltip'))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_primary_strong'))
      .lineHeight(18)
      .padding(12)
      .constraintSize({ maxWidth: 320 })
      .wordBreak(WordBreak.BREAK_ALL)
  }

  @Builder
  failBanner() {
    Row({ space: 6 }) {
      Text('!')
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.status_warning'))
      Column({ space: 2 }) {
        Text(failTextOf(this.failReason))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_primary_strong'))
          .alignSelf(ItemAlign.Start)
          .wordBreak(WordBreak.BREAK_ALL)
        if (this.failDetail.length > 0) {
          Text(this.failDetail)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .alignSelf(ItemAlign.Start)
            .wordBreak(WordBreak.BREAK_ALL)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .backgroundColor($r('app.color.warning_bg'))
    .borderRadius(UiTokens.cardRadius)
    .margin({ bottom: 10 })
  }

  @Builder
  roomsBanner() {
    Text(t($r('app.string.at_chat_wf_banner_rooms')))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.status_warning'))
      .width('100%')
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .backgroundColor($r('app.color.warning_bg'))
      .borderRadius(UiTokens.cardRadius)
      .margin({ bottom: 10 })
      .wordBreak(WordBreak.BREAK_ALL)
  }

  build() {
    Column() {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          // 计数标签可压缩（layoutWeight + 省略）：窄屏下优先保住右侧按钮行不超屏
          Text(tf($r('app.string.at_wf_projects'), this.eventsCount))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          // ⓘ 视图说明（Web WbTooltip 悬停说明的触屏等价：长按唤起弹层，外部点按收）
          Text('ⓘ')
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .gesture(LongPressGesture().onAction((): void => {
              this.infoTip = true;
            }))
            .bindPopup(this.infoTip, {
              builder: this.infoTipBuilder(),
              placement: Placement.Bottom,
              // 材质统一：弹层属弹窗类 → 系统材质（THIN+interactive，统一出口 theme/MenuMaterial）
              systemMaterial: popupMaterial(),
              onWillDismiss: (): void => {
                this.infoTip = false;
              }
            })
          Blank()
          // 排序：Select（Web antd.Select width 128 1:1；4 选项同序同文案）
          Select(sortOptionsOf())
            .selected(sortIndexKeyOf(this.sortBy))
            .value(sortLabelOf(this.sortBy))
            .font({ size: UiTokens.fsSecondary })
            .fontColor($r('app.color.text_primary_strong'))
            .width(128)
            .onSelect((index: number): void => {
              const keys: string[] = ['time_desc', 'time_asc', 'status', 'name'];
              if (index >= 0 && index < keys.length) {
                this.onSort(keys[index]);
              }
            })
          // 刷新：纯动作按钮 → Row + onClick（不该有开/关态，不用 Select/Toggle）
          Row() {
            Text(this.refreshing ? t($r('app.string.common_loading')) : t($r('app.string.common_refresh')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_primary_strong'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .height(44)
          .padding({ left: 12, right: 12 })
          .borderRadius(22)
          .backgroundBlurStyle(BlurStyle.Thin)
          .backgroundColor($r('app.color.card_glass'))
          .onClick((): void => {
            this.onRefresh();
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        // 视图切换 chip 已上收为正文区 viewTabs 的 Tabs 页签栏（崩溃根修见该处注释）
      }
      .width('100%')
      .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })

      if (!this.apiOk && this.eventsCount === 0 && !this.loading) {
        this.failBanner()
      } else if (this.fromRooms) {
        this.roomsBanner()
      }
    }
    .width('100%')
  }
}
