/*
 * 前台通知卡片（窗口顶部 in-app 弹窗）—— 审批 / 提到你 / 新房间邀请 / 任务状态变化。
 *
 * 为什么用 CustomDialog 而不是树内普通组件：官方《组件适配沉浸光感》——普通组件的
 * systemMaterial 生效区域仅为 Navigation/NavDestination 标题栏或 End 底部 TabBar；
 * 本应用标题栏是 FREE 模式（大标题随滚动收缩为 MINI），固定卡片会随滚动穿出材质区
 * 留下无材质接缝。弹窗类（Dialog）材质全页面生效，且卡片位置与标题栏高度无关。
 *
 * 控制器参数口径（CustomDialogControllerOptions，根页按张创建）：
 *   - alignment: Top + offset → 窗口顶部（弹窗显示区自身避让安全区，落在状态栏下方）；
 *   - isModal: false + autoCancel: false → 无遮罩、不拦截页面交互、点外部不关闭
 *     （卡片是通知不是问询：用户可继续操作，卡片自消失或点按跳转）；
 *   - customStyle: false → 对话框自带圆角与系统材质（应用级开关已 enable，
 *     弹窗类默认 ULTRA_THICK 厚档；半模态按材质统一口径走主题卡色不设材质）；内容不自设底色（会盖住材质）；
 *   - openAnimation / closeAnimation 时长 = 0 → 进出场全部由内容组件状态驱动补间
 *     （出现/消失动画不挂 .transition 的既有口径）；
 *   - cornerRadius 与内容根 .borderRadius 成对（官方口径）。
 *
 * 每张卡片新建一个控制器（构造参数快照语义：每次 open 都是全新组件实例，
 * 载荷不会残留上一张的旧值）；队列与轮播由根页持有。
 */
import { ThemeManager, ThemeSnapshot } from '../theme/ThemeManager';
import { PRESS_SCALE, PressLatch, pressEffect, pressTouch } from '../theme/PressFx';
import { AtNotifyPopup } from '../services/AppEvents';
import { UiTokens } from '../theme/UiTokens';
import { ConfigurationConstant } from '@kit.AbilityKit';

// 展示时长（ms）：无人点按则自动消失
const POPUP_TTL_MS: number = 5000;
// 入场位移（vp）：卡片从上方滑入（负值 = 起点在终态上方）
const POPUP_SLIDE_VP: number = -16;
// 入场 / 出场补间时长
const POPUP_IN_MS: number = 220;
const POPUP_OUT_MS: number = 180;

// 图标按 kind 取（lucide 同款填充几何，fillColor 染主题色）
function popupIcon(kind: string, done: boolean): Resource {
  if (kind === 'approval') {
    return $r('app.media.shield_check');
  }
  if (kind === 'mention') {
    return $r('app.media.message_circle');
  }
  if (kind === 'invite') {
    return $r('app.media.user');
  }
  return done ? $r('app.media.circle_check') : $r('app.media.circle_dot');
}

@CustomDialog
export struct NotifyCardDialog {
  controller: CustomDialogController;
  popup: AtNotifyPopup | null = null;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  onAction: (() => void) | null = null;
  @State cardOpacity: number = 0;
  @State cardY: number = POPUP_SLIDE_VP;
  @State pressed: boolean = false;
  private latch: PressLatch = new PressLatch();
  private timer: number = -1;
  private closeTimer: number = -1;
  private closing: boolean = false;
  private accent: string = '#ff7f16';

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const snap: ThemeSnapshot = ThemeManager.get().snapshot();
    this.accent = this.isDark ? snap.accentDark : snap.accent;
    this.timer = setTimeout((): void => {
      this.dismiss();
    }, POPUP_TTL_MS);
  }

  aboutToDisappear(): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
    if (this.closeTimer >= 0) {
      clearTimeout(this.closeTimer);
      this.closeTimer = -1;
    }
  }

  // 出场：先补间淡出上滑，完成后再 close（close 自身动画时长为 0，不叠加第二套动效）。
  // UIContext.animateTo 无完成回调 → 同时长定时器收口
  private dismiss(): void {
    if (this.closing) {
      return;
    }
    this.closing = true;
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
    this.getUIContext().animateTo(
      { duration: POPUP_OUT_MS, curve: Curve.EaseIn },
      (): void => {
        this.cardOpacity = 0;
        this.cardY = POPUP_SLIDE_VP;
      }
    );
    this.closeTimer = setTimeout((): void => {
      this.closeTimer = -1;
      this.controller.close();
    }, POPUP_OUT_MS);
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        Image(popupIcon(this.popup !== null ? this.popup.kind : 'task',
          this.popup !== null && this.popup.done))
          .width(18)
          .height(18)
          .fillColor(this.accent)
        if (this.popup !== null) {
          Text(this.popup.title)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
      }
      .width('100%')
      if (this.popup !== null && this.popup.text.length > 0) {
        Text(this.popup.text)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 4 })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    // 圆角与控制器 cornerRadius 成对（官方口径）；不设 border（会覆盖点光源）
    .borderRadius(28)
    .opacity(this.cardOpacity)
    .translate({ y: this.cardY })
    .scale({ x: this.pressed ? PRESS_SCALE : 1, y: this.pressed ? PRESS_SCALE : 1 })
    .visualEffect(pressEffect(this.pressed))
    .onTouch((event: TouchEvent): void => {
      pressTouch(this.getUIContext(), event, this.latch, (p: boolean): void => {
        this.pressed = p;
      });
    })
    .onAppear((): void => {
      this.getUIContext().animateTo(
        { duration: POPUP_IN_MS, curve: Curve.EaseOut },
        (): void => {
          this.cardOpacity = 1;
          this.cardY = 0;
        }
      );
    })
    .onClick((): void => {
      if (this.onAction !== null) {
        this.onAction();
      }
      this.dismiss();
    })
  }
}
