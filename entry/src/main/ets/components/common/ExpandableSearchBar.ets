/*
 * 标题栏可展开搜索条（二级页标题栏 bottomBuilder 工具条共用组件；
 * 自 AuditPage / NotificationCenterPage filterStrip() 同名块抽取，行为中性）。
 *
 * 形态：
 *   收起 = 34x34 放大镜圆形按钮一枚（card_bg 底 + text_secondary 图标，34vp 盒内居中）；
 *   点击 → 放大镜按钮宽度 34→0 并淡出（animateTo 驱动 width + Curve.EaseOut），
 *   SearchPill 淡入占满行（TransitionEffect.OPACITY），行尾出现「✕」按钮：
 *   清空 query（经 @Link 写回调用方）并收起。
 *
 * 口径（property-animation 参考「animateTo 驱动 width + Curve.EaseOut」）：
 *   宽度必须来自可插值的状态——条件渲染没有中间态 → 宽度驱动元素恒为放大镜按钮
 *   （留在树内、展开时 width 0）；条件渲染的 SearchPill /「✕」只挂淡入转场，
 *   其所在行的高度/宽度过渡由按钮驱动。
 *
 * 为什么抽成组件：`$$` 双向绑定必须落在具体状态上，而各页各有自己的查询串；
 * 抽组件后经 @Link 接父组件状态，一处实现多页复用（与 SearchPill 同口径）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { SearchPill } from '../SearchPill';

// 展开/收起转场时长（ms）——与原两处调用点同值
const EXPAND_DURATION: number = 220;
// 圆形按钮直径（vp）；borderRadius = 其半值（正圆）
const BTN_SIZE: number = 34;

@Component
export struct ExpandableSearchBar {
  // 查询串（调用方持有；@Link 双向同步——输入与 ✕ 清空均写回调用方）
  @Link query: string;
  // 占位文案（静态 $r，构造期一次取值；与 SearchPill.placeholder 同款声明口径）
  placeholder: Resource = $r('app.string.at_search_ph');
  // focus/id 键（两页 TextInput id 区分：audit_search / notify_search）
  @Prop inputId: string = '';
  // 深浅档（保留给调用方；本行颜色全走 $r() 自适应资源，渲染不读此值）
  @Prop isDark: boolean = false;
  // 工具条行高（vp）；默认 40 = 原调用点值
  @Prop barHeight: number = 40;
  // 搜索展开态：默认只显示放大镜按钮（标题栏工具条宽度有限）
  @State searchOpen: boolean = false;

  build() {
    Row({ space: 8 }) {
      // 放大镜按钮：宽度驱动元素（34 → 0 + 淡出；条件渲染无法插值）
      Row() {
        Image($r('app.media.magnifyingglass'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_secondary'))
      }
      .width(this.searchOpen ? 0 : BTN_SIZE)
      .height(BTN_SIZE)
      .justifyContent(FlexAlign.Center)
      .opacity(this.searchOpen ? 0 : 1)
      .borderRadius(BTN_SIZE / 2)
      .backgroundColor($r('app.color.card_bg'))
      .onClick((): void => {
        this.getUIContext().animateTo({ duration: EXPAND_DURATION, curve: Curve.EaseOut }, (): void => {
          this.searchOpen = true;
        });
      })

      if (this.searchOpen) {
        SearchPill({
          query: this.query,
          placeholder: this.placeholder,
          inputId: this.inputId
        })
          .layoutWeight(1)
          .transition(TransitionEffect.OPACITY.animation({ duration: EXPAND_DURATION, curve: Curve.EaseOut }))
        Text('✕')
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_secondary'))
          .width(BTN_SIZE)
          .height(BTN_SIZE)
          .textAlign(TextAlign.Center)
          .borderRadius(BTN_SIZE / 2)
          .backgroundColor($r('app.color.card_bg'))
          .onClick((): void => {
            this.getUIContext().animateTo({ duration: EXPAND_DURATION, curve: Curve.EaseOut }, (): void => {
              this.searchOpen = false;
              this.query = '';
            });
          })
      }
    }
    .width('100%')
    .height(this.barHeight)
    .alignItems(VerticalAlign.Center)
  }
}
