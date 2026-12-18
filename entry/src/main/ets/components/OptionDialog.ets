/*
 * 单选紧凑弹窗 —— 聊天页「模型 / 循环 / 审批」三个运行控制面板的统一出口。
 *
 * 设计口径（CustomDialogController 官方规格，API 26）：
 * - systemMaterial：沉浸材质，默认 ULTRA_THICK；开启后弹窗自身 backgroundColor 等背景属性
 *   全部不生效（材质层自带背景）→ 根节点不铺底色，避免与材质层出现色差接缝；
 * - customStyle(false) + width：宽度按栅格自适应、高度随内容（紧凑小弹窗而非通栏面板）；
 * - builder 参数不支持动态刷新 → 宿主每次打开新建 controller 并传入参数快照
 *   （见 SessionRuntimeBar.openDialog），故本组件的入参用普通属性（构造时快照语义）；
 * - 框架注入的 controller 成员属性（属性名固定为 controller）：注入成功后 close() 直接关。
 *
 * 两种形态：
 * - 选项分支：标题 + 副标题 + 选项列表（图标 + 名称 + 描述 + 勾选）+ 取消/确定；
 * - 只读提示分支：循环非 idle 时只出一张只读卡（模式图标 + 模式名与状态词 + 提示），
 *   无选项无按钮（服务端无「结束循环」接口，对齐 console 的 disabled 语义；点遮罩关闭）。
 *
 * 行卡片 / 按压反馈 / 底部按钮与 OptionsSheet 同一配方：内容区沉浸材质不生效，
 * 行用自绘按压（pressEffect + pressTouch），底部按钮用真 Button
 * （SDK 测量 Button 直接挂材质不生效 → stateEffect 按压态 + card_glass 底色）。
 */

import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { UiTokens } from '../theme/UiTokens';
import { PRESS_SCALE, PressLatch, pressEffect, pressTouch } from '../theme/PressFx';
import { isDarkMode, accentColor } from '../theme/Accent';

export class DialogOption {
  value: string = '';
  label: string = '';
  detail: string = '';
  icon: Resource | null = null;
  // 破坏性操作（危险行红字，如「离开房间」）：仅 ActionDialog 使用
  destructive: boolean = false;
  // 行尾次要文案（如「复制」）：仅 ActionDialog 使用
  trailing: string = '';
}

export function dialogOptionOf(value: string, label: string, detail: string, icon: Resource | null): DialogOption {
  const o: DialogOption = new DialogOption();
  o.value = value;
  o.label = label;
  o.detail = detail;
  o.icon = icon;
  return o;
}

/*
 * 弹窗几何纯函数：宿主在每次打开时按 onAreaChange 测量的
 * pageW/pageH 现算现传（不缓存旧值 → 折叠屏展开/折叠切换自动重算）；
 * pageW/pageH 未测量（≤0）时回落百分比，由框架按当前窗口解析。
 */

// 弹窗宽：min(pageW-32, 420)（手机=屏宽-32，平板/PC 封顶 420；2in1 鼠标场景不变形）
// 返回 Dimension（controller/options 的 width 类型）而非 Length：Dimension 的
// 字符串分支是模板字面量（`${number}%` 等），Length 的宽 string 不可赋值给它
export function dialogWOf(pageW: number): Dimension {
  if (pageW <= 0) {
    return '92%';
  }
  return Math.min(pageW - 32, 420);
}

// 窗口级弹窗（openCustomDialog）高：0.7 屏（内容区内部滚动，见 DialogFrame）
export function dialogHOf(pageH: number): Dimension {
  if (pageH <= 0) {
    return '70%';
  }
  return Math.round(pageH * 0.7);
}

// 动作列表区高上限：整窗 ≤ 0.7 屏 → 列表 = 0.7*pageH − 外壳 padding/标题区，
// 再与既有紧凑上限 360 取小（手机短内容不拉高）
export function dialogListMaxHOf(pageH: number, hasTitle: boolean, hasSubtitle: boolean): number {
  const target: number = pageH > 0 ? Math.floor(pageH * 0.7) : 420;
  const chrome: number = 30 + (hasTitle ? 38 : 0) + (hasSubtitle ? 24 : 0);
  return Math.max(160, Math.min(360, target - chrome));
}

// 确认弹窗正文区高上限：整窗 ≤ 0.7 屏 → 正文 = 0.7*pageH − 标题/按钮区
export function confirmMsgMaxHOf(pageH: number): number {
  const target: number = pageH > 0 ? Math.floor(pageH * 0.7) : 420;
  return Math.max(60, Math.min(240, target - 124));
}

@CustomDialog
export struct OptionDialog {
  // 框架注入的 CustomDialogController（@CustomDialog 必须含此属性，属性名固定 controller）：
  // 注入成功时 doClose() 直接 close()；万一注入失败则回落宿主回调
  controller?: CustomDialogController;
  // 以下均为构造时快照（builder 参数不支持动态刷新，宿主每次打开新建 controller）
  title: string = '';
  subtitle: string = '';
  options: DialogOption[] = [];
  // 当前选中值（空串合法：审批「跟随 Agent」就是空值选项）
  current: string = '';
  // 只读提示分支（循环非 idle）
  noticeTitle: string = '';
  noticeSub: string = '';
  noticeIcon: Resource | null = null;
  onConfirm: (value: string) => void = (): void => {};
  onCancel: () => void = (): void => {};
  @State picked: string = '';
  // 「确定」可用性不能用 picked.length>0 判 —— 空值选项（跟随 Agent）会永远禁用（OptionsSheet 同坑）
  @State pickedSet: boolean = false;
  @State pressed: number = -1;
  private latch: PressLatch = new PressLatch();
  @State dark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private onAppColorMode(): void {
    this.dark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.dark = isDarkMode(ctx);
    this.picked = this.current;
    this.pickedSet = false;
  }

  private isPicked(value: string): boolean {
    return this.picked === value;
  }

  // 关弹窗：controller 注入成功则直接 close()（宿主 onWillDismiss 清引用）；
  // 注入失败时回落 onCancel（宿主同样清引用），保证不会关不掉
  private doClose(): void {
    if (this.controller !== undefined) {
      this.controller.close();
    } else {
      this.onCancel();
    }
  }

  @Builder
  dialogOptionRow(o: DialogOption, idx: number) {
    Row() {
      if (o.icon !== null) {
        Image(o.icon)
          .width(18).height(18)
          .fillColor($r('app.color.text_secondary'))
          .margin({ right: 10 })
      } else {
        Column().width(18).height(18).margin({ right: 10 })
      }
      Column() {
        Text(o.label)
          .fontSize(UiTokens.fsBody)
          .fontWeight(this.isPicked(o.value) ? FontWeight.Medium : FontWeight.Normal)
          .fontColor($r('app.color.text_primary_strong'))
        if (o.detail.length > 0) {
          Text(o.detail)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 2 })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.isPicked(o.value)) {
        Image($r('app.media.check'))
          .width(18).height(18)
          .fillColor(accentColor(this.dark))
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 52 })
    .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.sheet_card_bg'))
    .margin({ bottom: 8 })
    .scale({ x: this.pressed === idx ? PRESS_SCALE : 1, y: this.pressed === idx ? PRESS_SCALE : 1 })
    .visualEffect(pressEffect(this.pressed === idx))
    .onTouch((e: TouchEvent): void => {
      pressTouch(this.getUIContext(), e, this.latch, (v: boolean): void => {
        this.pressed = v ? idx : -1;
      });
    })
    .onClick((): void => {
      this.picked = o.value;
      this.pickedSet = true;
    })
  }

  @Builder
  noticeCard() {
    Row() {
      if (this.noticeIcon !== null) {
        Image(this.noticeIcon)
          .width(18).height(18)
          .fillColor($r('app.color.text_secondary'))
          .margin({ right: 10 })
      }
      Column() {
        Text(this.noticeTitle)
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
        if (this.noticeSub.length > 0) {
          Text(this.noticeSub)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 2 })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .constraintSize({ minHeight: 52 })
    .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.sheet_card_bg'))
    .margin({ top: 12 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column() {
      Text(this.title)
        .fontSize(UiTokens.fsTitle)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
      if (this.subtitle.length > 0) {
        Text(this.subtitle)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: 4 })
      }
      if (this.options.length > 0) {
        Scroll() {
          Column() {
            ForEach(this.options, (o: DialogOption, i: number) => {
              this.dialogOptionRow(o, i)
            }, (o: DialogOption) => o.value)
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxHeight: 360 })
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
        .margin({ top: 12 })

        Row({ space: 10 }) {
          // 取消/确认为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text($r('app.string.common_cancel'))
              .fontSize(UiTokens.fsBody)
              .fontColor($r('app.color.text_primary_strong'))
          }
          .layoutWeight(1)
          .height(44)
          .borderRadius(10)
          .backgroundColor($r('app.color.card_glass'))
          .onClick((): void => {
            this.doClose();
          })

          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text($r('app.string.common_confirm'))
              .fontSize(UiTokens.fsBody)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.pickedSet
                ? $r('app.color.text_primary_strong') : $r('app.color.text_tertiary'))
          }
          .layoutWeight(1)
          .height(44)
          .borderRadius(10)
          .backgroundColor($r('app.color.card_glass'))
          .enabled(this.pickedSet)
          .onClick((): void => {
            this.onConfirm(this.picked);
            this.doClose();
          })
        }
        .width('100%')
        .margin({ top: 4 })
      } else {
        this.noticeCard()
      }
    }
    // 根不铺底色：systemMaterial 开启后弹窗自身背景属性不生效，材质层自带背景
    .padding({ left: 16, top: 16, right: 16, bottom: 14 })
  }
}

/*
 * 动作弹窗 —— 一行一动作、点行即执行并关闭（无勾选、无取消/确定）。
 *
 * 与 OptionDialog 同材质/同几何配方（THICK 沉浸材质、紧凑宽、圆角行卡），
 * 区别只在交互语义：OptionDialog 是「单选后确定」，ActionDialog 是「一按即执行」。
 * 用于聊天页长按消息操作菜单与房间 ⋮ 操作窗口——两者都是「列动作、点行做」。
 *
 * 入参同 OptionDialog：构造时快照（builder 参数不支持动态刷新，宿主每次打开新建 controller）。
 */
@CustomDialog
export struct ActionDialog {
  // 框架注入的 CustomDialogController（属性名固定 controller）：注入成功 close() 直接关
  controller?: CustomDialogController;
  title: string = '';
  subtitle: string = '';
  options: DialogOption[] = [];
  // 宿主页面测量高（onAreaChange）：列表区上限按 0.7 屏扣外壳现算
  pageH: number = 0;
  // 行被点 → 执行该动作（宿主自行决定是否再弹确认）；随后本弹窗自动关闭
  onAction: (value: string) => void = (): void => {};
  onCancel: () => void = (): void => {};
  @State pressed: number = -1;
  private latch: PressLatch = new PressLatch();
  @State dark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private onAppColorMode(): void {
    this.dark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.dark = isDarkMode(ctx);
  }

  private doClose(): void {
    if (this.controller !== undefined) {
      this.controller.close();
    } else {
      this.onCancel();
    }
  }

  @Builder
  actionRow(o: DialogOption, idx: number) {
    Row() {
      if (o.icon !== null) {
        Image(o.icon)
          .width(18)
          .height(18)
          .fillColor(o.destructive ? $r('app.color.status_error') : $r('app.color.text_secondary'))
          .margin({ right: 10 })
      }
      Column() {
        // 动作名不省略号（长名换行至 2 行，超 2 行裁切）；危险行红字走 token（深浅色各解析）
        Text(o.label)
          .fontSize(UiTokens.fsBody)
          .maxLines(2)
          .fontColor(o.destructive ? $r('app.color.status_error') : $r('app.color.text_primary_strong'))
        if (o.detail.length > 0) {
          Text(o.detail)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 2 })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (o.trailing.length > 0) {
        Text(o.trailing)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 52 })
    .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.sheet_card_bg'))
    .margin({ bottom: 8 })
    .scale({ x: this.pressed === idx ? PRESS_SCALE : 1, y: this.pressed === idx ? PRESS_SCALE : 1 })
    .visualEffect(pressEffect(this.pressed === idx))
    .onTouch((e: TouchEvent): void => {
      pressTouch(this.getUIContext(), e, this.latch, (v: boolean): void => {
        this.pressed = v ? idx : -1;
      });
    })
    .onClick((): void => {
      this.onAction(o.value);
      this.doClose();
    })
  }

  build() {
    Column() {
      if (this.title.length > 0) {
        Text(this.title)
          .fontSize(UiTokens.fsTitle)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (this.subtitle.length > 0) {
        Text(this.subtitle)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: 4 })
      }
      if (this.options.length > 0) {
        Scroll() {
          Column() {
            ForEach(this.options, (o: DialogOption, i: number) => {
              // 危险行与普通动作分隔：红线 + 加高间隔
              if (o.destructive && i > 0) {
                Divider()
                  .color($r('app.color.line'))
                  .strokeWidth(0.5)
                  .margin({ top: 10, bottom: 2 })
              }
              this.actionRow(o, i)
            }, (o: DialogOption) => o.value)
          }
          .width('100%')
        }
        .width('100%')
        // 列表高上限随屏高现算（整窗 ≤ 0.7 屏），超长内部滚动不整页滚
        .constraintSize({ maxHeight: dialogListMaxHOf(this.pageH, this.title.length > 0,
          this.subtitle.length > 0) })
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
        .margin({ top: this.title.length > 0 ? 12 : 0 })
      }
    }
    // 根不铺底色：systemMaterial 开启后弹窗自身背景属性不生效，材质层自带背景
    .padding({ left: 16, top: 16, right: 16, bottom: 14 })
  }
}

/*
 * 确认弹窗 —— 标题 + 正文 + 取消/确定双按钮（替代 AlertDialog.show 的
 * 固定形态，宽高随屏动态：宿主按 onAreaChange 测量值传 width / pageH）。
 * 与 ActionDialog 同配方：根不铺底色（controller 侧材质自带背景）、按钮真 Button
 * 带按压态、命中区 ≥44vp；危险确认（撤回/退房/清除记录）确认钮红字走 status_error token。
 * 入参同 ActionDialog：构造时快照（宿主每次打开新建 controller）。
 */
@CustomDialog
export struct ConfirmDialog {
  // 框架注入的 CustomDialogController（属性名固定 controller）：注入成功 close() 直接关
  controller?: CustomDialogController;
  title: string = '';
  message: string = '';
  confirmLabel: string = '';
  cancelLabel: string = '';
  // 危险确认：确认钮用 status_error（红）而非主题强调色
  danger: boolean = false;
  // 宿主页面测量高（onAreaChange）：正文区上限按 0.7 屏扣标题/按钮区现算
  pageH: number = 0;
  onConfirm: () => void = (): void => {};
  onCancel: () => void = (): void => {};
  @State dark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private onAppColorMode(): void {
    this.dark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.dark = isDarkMode(ctx);
  }

  private doClose(): void {
    if (this.controller !== undefined) {
      this.controller.close();
    } else {
      this.onCancel();
    }
  }

  build() {
    Column() {
      Text(this.title)
        .fontSize(UiTokens.fsTitle)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      // 正文超长内部滚动（不整页滚）；短正文自然高
      Scroll() {
        Text(this.message)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_WORD)
          .margin({ top: 8 })
      }
      .width('100%')
      .constraintSize({ maxHeight: confirmMsgMaxHOf(this.pageH) })
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
      Row({ space: 10 }) {
        // 取消/确认为瞬时动作 → 真按钮（带按压态）；命中区 44vp
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(this.cancelLabel)
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
        }
        .layoutWeight(1)
        .height(44)
        .borderRadius(10)
        .backgroundColor($r('app.color.card_glass'))
        .onClick((): void => {
          this.onCancel();
          this.doClose();
        })

        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(this.confirmLabel)
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
        }
        .layoutWeight(1)
        .height(44)
        .borderRadius(10)
        .backgroundColor(this.danger ? $r('app.color.status_error') : accentColor(this.dark))
        .onClick((): void => {
          this.onConfirm();
          this.doClose();
        })
      }
      .width('100%')
      .margin({ top: 16 })
    }
    // 根不铺底色：controller 侧背景/材质由宿主 options 承载
    .padding({ left: 16, top: 16, right: 16, bottom: 14 })
  }
}
