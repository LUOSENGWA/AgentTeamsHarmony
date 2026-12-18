/*
 * 统一对话框框架 —— 窗口级对话框（promptAction.openCustomDialog）的内容外壳。
 *
 * 为什么需要（三个设备上问题）：
 *   ① 键盘遮挡：此前各对话框内容是自持高度的 Column，键盘弹起时整框被推上或直接盖住，
 *      底部主按钮失去可见与可点。这里内容区固定为 Scroll + layoutWeight(1)：
 *      键盘弹起、对话框被压缩（moduleDialogOptions 的 keyboardAvoidMode）时内容区
 *      收缩并在内部滚动，底部按钮区不随内容滚动，始终可见；
 *   ② 假按钮：底部按钮区由调用方经 actions 参数传入，统一用真按钮（Button 或
 *      Row + onClick，带按压态），禁止 Toggle 冒充按钮的旧写法（点一下亮、点一下灭）；
 *   ③ 沉浸光感：玻璃材质与统一圆角由 moduleDialogOptions 的容器字段提供（本 SDK 的
 *      CustomDialogOptions 无 customStyle，外观在 options 上定：blur 组件超厚材质 +
 *      20vp 圆角），本组件只做布局与留白，不再自绘背景；
 *      窄屏 92% 宽贴底、宽屏 60% 宽居中（同 moduleDialogOptions 的 width / alignment）。
 *
 * 用法：openCustomDialog(moduleDialogOptions(gate, pageW >= BP_LG, builder))，
 * builder 内容根节点为本组件：标题进 title 属性，可滚动主体进 content 参数，
 * 底部按钮区进 actions 参数（没有底部按钮的对话框省略 actions）。
 * 可选 titleAction：标题栏 ✕ 左边的标题栏动作（插件口径：刷新/重置/保存等
 * 头部动作按钮放标题栏，不进内容区）；默认空 builder = 不渲染，存量调用方
 * 零感知。noScroll=true：content 不包外层 Scroll、直接以剩余高渲染（调用方
 * 内容自管滚动，如页签面板——页签条随之外壳 Scroll 滚走的问题即由此解决）；
 * 默认 false = 现状 Scroll 包裹，20+ 存量对话框行为不变。
 * content / actions / titleAction 必须用箭头函数传递
 * （(): void => { this.xxxBuilder() }）：@BuilderParam 传裸方法引用时
 * this 指向子组件、父组件状态更新失联（官方 v1 语义）。
 */

import { UiTokens } from '../theme/UiTokens';
import { immersivePanel } from '../theme/Immersive';

// 未接线哨兵：宿主未传 onClose 时与默认值引用相同，据此判断"不渲染关闭按钮"
const ON_CLOSE_UNWIRED: () => void = (): void => {};

// 同型哨兵（titleAction 专用）：@BuilderParam 默认值只接受 @Builder 函数 /
// struct @LocalBuilder 方法（编译器口径），故用模块级空 @Builder 函数——
// 模块级函数引用恒定，未传 titleAction 时 this.titleAction === emptyTitleAction
// 成立 → 不渲染标题栏动作、✕ 不额外加左距（存量对话框布局零变化）
@Builder
function emptyTitleAction() {
}

// 同型哨兵（actions 专用）：未传 actions 时 this.actions === emptyActions
// → 底部按钮区整栏不渲染（含 12vp 顶部间距），「关闭」类冗余 footer 可整体省掉
@Builder
function emptyActions() {
}

@Component
export struct DialogFrame {
  // 标题为空时不渲染标题行
  @Prop title: string = '';
  onClose: () => void = ON_CLOSE_UNWIRED;
  // true = content 不包外层 Scroll、直接以剩余高渲染（调用方自管滚动；
  // 页签面板用此让页签条吸顶）。默认 false = 现状 Scroll 包裹
  @Prop noScroll: boolean = false;

  @Builder
  emptyContent() {
  }

  @BuilderParam content: () => void = this.emptyContent;
  // 默认哨兵 = 不渲染底部按钮区（模块级函数引用恒定，可引用比较）
  @BuilderParam actions: () => void = emptyActions;
  // 标题栏动作（✕ 左边，间隔 8vp）；默认哨兵 = 不渲染，存量零感知
  @BuilderParam titleAction: () => void = emptyTitleAction;

  build() {
    Column() {
      if (this.title.length > 0) {
        Row() {
          Text(this.title)
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary_strong'))
            .layoutWeight(1)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          // 标题栏动作（插件口径：刷新/重置/保存等头部按钮在标题栏 ✕ 左边）
          if (this.titleAction !== emptyTitleAction) {
            this.titleAction()
          }
          if (this.onClose !== ON_CLOSE_UNWIRED) {
            // 触控目标 44vp（组件自身命中区域，视觉图标 18vp）；
            // 有标题栏动作时与 ✕ 间隔 8vp（无 = 存量布局不变）
            Button() {
              Image($r('app.media.x'))
                .width(18)
                .height(18)
                .fillColor($r('app.color.text_secondary'))
            }
            .type(ButtonType.Normal)
            .width(44)
            .height(44)
            .padding(0)
            .margin({ left: this.titleAction !== emptyTitleAction ? 8 : 0 })
            .backgroundColor(Color.Transparent)
            .onClick((): void => {
              this.onClose();
            })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        // 弹窗头：THIN 沉浸材质条（弹窗类组件内全页生效）；圆角/底色作深色兜底
        .padding({ left: 10, right: 4, top: 6, bottom: 6 })
        .borderRadius(12)
        .backgroundColor($r('app.color.sheet_card_bg'))
        .systemMaterial(immersivePanel())
      }
      if (this.noScroll) {
        // noScroll：调用方内容自管高度/滚动（页签面板 = Tabs 撑满 + 各页内
        // Scroll）→ 不包外层 Scroll，直接以剩余高渲染；页签条因此恒吸顶
        Column() {
          this.content()
        }
        .width('100%')
        .layoutWeight(1)
        .margin({ top: this.title.length > 0 ? 8 : 0 })
      } else {
        // 内容区：高度 = 容器剩余空间（layoutWeight），超出时内部滚动；
        // 键盘压缩容器时这里被挤小、内容仍可滚，按钮区不受影响
        Scroll() {
          Column() {
            this.content()
          }
          .width('100%')
          // 内容至少撑满视口高：短内容顶对齐（否则 ArkUI 把短子树垂直居中，
          // 测量 265vp 内容被居中到 1222vp 视口中 → 上下各 ~478vp 空白）
          // 长内容仍可超出滚动（minHeight 不封顶）
          .constraintSize({ minHeight: '100%' })
        }
        .scrollBar(BarState.Auto)
        .layoutWeight(1)
        .margin({ top: this.title.length > 0 ? 8 : 0 })
      }
      // 底部按钮区固定不随内容滚动：键盘压缩时依然可见可点；
      // 未传 actions（= 模块级空哨兵）时整栏不渲染（含 12vp 顶部间距）
      if (this.actions !== emptyActions) {
        Row() {
          this.actions()
        }
        .width('100%')
        .padding({ top: 12 })
      }
    }
    // 容器尺寸由 moduleDialogOptions 的 width/height 定死（92% 或 60% 宽 × 80% 高），
    // 这里撑满容器；根节点百分比相对对话框容器（d.ts 口径）
    .width('100%')
    .height('100%')
    .padding(20)
  }
}
