/*
 * 聊天图片灯箱（全屏浏览）：窗口级全屏对话框（openCustomDialog + moduleLightboxOptions）
 * 内的单组件内容——捏合缩放 / 缩放后平移 / 水平滑动切换 / 双击切换缩放 / 保存（系统 picker）。
 *
 * 入口与数据：图片由调用方经 prepareLightboxImages（既有下载 + 缓存链）预落本地缓存后
 * 构造期传入（普通字段——对话框每次打开都是全新构造，同 SkillsDetailSheet 口径）；
 * 缩略图渲染管线不经过本组件。深浅色：全屏黑底为媒体浏览固定形态（与深浅色主题无关）。
 */
import { t, tf } from '../../services/I18n';
import { fileUri } from '@kit.CoreFileKit';
import { UiTokens } from '../../theme/UiTokens';
import { LightboxImage } from '../ChatRoomActions';

// 捏合缩放上限（2.5 = 双击放大落点，4 = 捏合极限）
const MAX_SCALE: number = 4;
const ZOOM_STEP: number = 2.5;
// 滑动切换位移阈值（vp）：小于它视为点按/误触，回弹不切换
const SWIPE_THRESHOLD_VP: number = 72;

@Component
export struct MediaLightboxView {
  // 构造期数据（普通字段，对话框每次打开全新构造）
  images: LightboxImage[] = [];
  initial: number = 0;
  onSave: (i: number) => void = (i: number): void => {};
  onClose: () => void = (): void => {};

  @State index: number = 0;
  // 缩放系数（字段名避开 CustomComponent 内置 scale 属性）
  @State imgScale: number = 1;
  @State offsetX: number = 0;
  @State offsetY: number = 0;
  // 未缩放时的水平滑动位移（切换反馈；切换/复位时清零）
  @State swipeX: number = 0;

  private baseScale: number = 1;   // 捏合开始时的 scale（增量基准）
  private panBaseX: number = 0;    // 平移开始时的偏移（增量基准）
  private panBaseY: number = 0;

  aboutToAppear(): void {
    this.index = (this.initial >= 0 && this.initial < this.images.length) ? this.initial : 0;
  }

  private entry(): LightboxImage {
    const e: LightboxImage | undefined = this.images[this.index];
    if (e !== undefined) {
      return e;
    }
    const fallback: LightboxImage = new LightboxImage();
    fallback.error = t($r('app.string.at_lightbox_load_fail'));
    return fallback;
  }

  private switchImage(delta: number): void {
    const next: number = this.index + delta;
    if (next < 0 || next >= this.images.length) {
      return;
    }
    this.index = next;
    this.imgScale = 1;
    this.offsetX = 0;
    this.offsetY = 0;
    this.swipeX = 0;
  }

  private toggleZoom(): void {
    if (this.imgScale > 1) {
      this.imgScale = 1;
      this.offsetX = 0;
      this.offsetY = 0;
    } else {
      this.imgScale = ZOOM_STEP;
    }
  }

  private updatePinch(e: GestureEvent): void {
    const s: number = this.baseScale * (e.scale > 0 ? e.scale : 1);
    this.imgScale = Math.min(MAX_SCALE, Math.max(1, s));
    // 捏回 1 = 还原视图（偏移清零，避免缩放复位后留在画外）
    if (this.imgScale === 1) {
      this.offsetX = 0;
      this.offsetY = 0;
    }
  }

  private startPan(e: GestureEvent): void {
    this.panBaseX = this.offsetX;
    this.panBaseY = this.offsetY;
    this.swipeX = 0;
  }

  private updatePan(e: GestureEvent): void {
    if (this.imgScale > 1) {
      // 缩放态：自由平移（跟手）
      this.offsetX = this.panBaseX + e.offsetX;
      this.offsetY = this.panBaseY + e.offsetY;
    } else {
      // 未缩放：只记录水平位移（切换反馈）；垂直分量忽略（不触发滚动/切换）
      this.swipeX = e.offsetX;
    }
  }

  private endPan(e: GestureEvent): void {
    if (this.imgScale <= 1) {
      // 水平位移过阈且水平主导 → 切换（左滑下一张 / 右滑上一张）
      if (Math.abs(e.offsetX) > SWIPE_THRESHOLD_VP && Math.abs(e.offsetX) > Math.abs(e.offsetY)) {
        this.switchImage(e.offsetX < 0 ? 1 : -1);
      }
      this.swipeX = 0;
    }
  }

  build() {
    Column() {
      // 顶栏：计数（多图）/ 文件名（单图）+ 保存 + 关闭（黑底白字，媒体浏览固定形态）
      Row() {
        Text(this.images.length > 1
          ? tf($r('app.string.at_lightbox_count'), this.index + 1, this.images.length)
          : this.entry().name)
          .fontSize(UiTokens.fsCaption)
          .fontColor('rgba(255,255,255,0.75)')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(t($r('app.string.common_save')))
          .fontSize(UiTokens.fsChip)
          .fontColor(Color.White)
          .backgroundColor('#33FFFFFF')
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .onClick((): void => {
            this.onSave(this.index);
          })
        Text('✕')
          .fontSize(16)
          .fontColor(Color.White)
          .padding({ left: 12, right: 4, top: 4, bottom: 4 })
          .onClick((): void => {
            this.onClose();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 8, top: 10, bottom: 10 })

      Stack() {
        this.imageBody()
      }
      .layoutWeight(1)
      .width('100%')
      .alignContent(Alignment.Center)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#FF000000')
  }

  @Builder
  imageBody() {
    if (this.entry().error.length > 0) {
      Text(this.entry().error)
        .fontSize(UiTokens.fsSecondary)
        .fontColor('rgba(255,255,255,0.8)')
    } else {
      Image(fileUri.getUriFromPath(this.entry().path))
        .objectFit(ImageFit.Contain)
        .width('100%')
        .height('100%')
        .scale({ x: this.imgScale, y: this.imgScale })
        .translate({ x: this.offsetX + this.swipeX * 0.25, y: this.offsetY })
        // 手势：Exclusive 互斥组（变参口径，同 WorkflowDagCanvas 先例）——捏合与
        // 全向 pan 二选一识别，回调内按缩放态分流（未缩放=滑动切换，缩放态=平移）
        .gesture(
          GestureGroup(GestureMode.Exclusive,
            PinchGesture({ fingers: 2 })
              .onActionStart((e: GestureEvent): void => {
                this.baseScale = this.imgScale;
              })
              .onActionUpdate((e: GestureEvent): void => {
                this.updatePinch(e);
              }),
            PanGesture({ direction: PanDirection.All })
              .onActionStart((e: GestureEvent): void => {
                this.startPan(e);
              })
              .onActionUpdate((e: GestureEvent): void => {
                this.updatePan(e);
              })
              .onActionEnd((e: GestureEvent): void => {
                this.endPan(e);
              })
          )
        )
        .priorityGesture(
          TapGesture({ count: 2 })
            .onAction((): void => {
              this.toggleZoom();
            })
        )
    }
  }
}
