/**
 * 顶部沉浸渐变遮罩。
 *
 * 根页（主页/聊天/工作流/工作台）使用 HdsNavigation 的 FREE 大标题，标题浮在内容之上；
 * 内容滚到标题区时必须被渐变遮住，否则文字与大标题重叠。渐变终点是**页面背景色到透明**，
 * 不是白色——深浅色下都由 page_bg 决定，避免深色下出现一条白雾。
 *
 * 用法：页面自带滚动容器时，在 Stack 里叠一层本遮罩；
 * 滚动回调里把 `topFadeOpacityOf(scroller.currentOffset().yOffset, inset)` 写进 opacity。
 */
import { UiTokens } from '../../theme/UiTokens';

/** 滚动偏移 → 遮罩不透明度（0=未滚，1=已滚过标题栏高度） */
export function topFadeOpacityOf(offsetY: number, inset: number = UiTokens.topInset): number {
  if (inset <= 0) {
    return 0;
  }
  const v: number = offsetY / inset;
  if (v <= 0) {
    return 0;
  }
  return v >= 1 ? 1 : v;
}

@Component
export struct TopFadeMask {
  /** 由页面按滚动偏移写入（0–1） */
  @Prop maskOpacity: number = 0;

  build() {
    Column()
      .width('100%')
      .height(UiTokens.topInset)
      .linearGradient({
        direction: GradientDirection.Bottom,
        // 终点必须用 page_bg 的零 alpha 版：'#00000000' 在深色底上会漏出一条白雾
        colors: [[$r('app.color.page_bg'), 0.0], [$r('app.color.page_bg_trans'), 1.0]]
      })
      .opacity(this.maskOpacity)
      // 遮罩不参与命中，避免挡住下方可点区域
      .hitTestBehavior(HitTestMode.None)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP])
  }
}
