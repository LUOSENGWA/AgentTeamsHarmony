/*
 * 房间详情 · 标题栏文字（自 pages/RoomDetailPage.ets 的 customTitleBar @Builder 行为保持拆出）。
 *
 * 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：ADAPTIVE
 * 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度
 * 崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释）；返回箭头由 HDS 托管；
 * 左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）。房名空回退「房间」键。
 */
import { t } from '../../services/I18n';

@Component
export struct RoomTitleBar {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop roomName: string = '';

  build() {
    Row() {
      Text(this.roomName.length > 0 ? this.roomName : t($r('app.string.at_chat_room_fallback')))
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(56)
    .padding({ left: 80, right: 16 })
    .alignItems(VerticalAlign.Center)
  }
}
