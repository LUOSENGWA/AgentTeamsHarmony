/*
 * 发起任务弹窗 —— 对齐 Web HomePage 的 NewTask 弹窗：
 * 可点选的 Leader 行（团队 leader，Controller 结构真实时）+ 跨团队 Manager 行，
 * 选中后确认 → openDm 进私聊。
 *
 * 构造参数为快照语义（CustomDialogController builder 参数不动态刷新，宿主每次打开
 * 新建 controller，与 OptionDialog 同一配方）：targets 由宿主在打开前取齐。
 * room-fallback（Controller 未接入）时出 info 横幅；列表为空时出空态文案。
 */

import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { uiMaterial } from '@kit.ArkUI';
import { UiTokens } from '../theme/UiTokens';
import { PRESS_SCALE, PressLatch, pressEffect, pressTouch } from '../theme/PressFx';
import { isDarkMode, accentColor } from '../theme/Accent';
import { t } from '../services/I18n';

// 可发起任务的候选：团队 leader 或跨团队 Manager（mxid 为 openDm 的目标用户）
export class NewTaskTarget {
  key: string = '';
  label: string = '';
  team: string = '';
  mxid: string = '';
  crossTeam: boolean = false;
}

@CustomDialog
export struct NewTaskDialog {
  // 框架注入的 CustomDialogController（属性名固定 controller）
  controller?: CustomDialogController;
  // 快照入参（宿主每次打开新建 controller）
  targets: NewTaskTarget[] = [];
  // room-fallback：团队结构来自房间名推断（Controller 未接入），出 info 横幅
  fallback: boolean = false;
  onConfirm: (target: NewTaskTarget) => void = (): void => {};
  onCancel: () => void = (): void => {};

  @State pickedKey: string = '';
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
  }

  private doClose(): void {
    if (this.controller !== undefined) {
      this.controller.close();
    } else {
      this.onCancel();
    }
  }

  private pickedTarget(): NewTaskTarget | null {
    const key: string = this.pickedKey;
    for (const tg of this.targets) {
      if (tg.key === key) {
        return tg;
      }
    }
    return null;
  }

  @Builder
  targetRow(tg: NewTaskTarget, idx: number) {
    Row() {
      Column() {
        Row({ space: 6 }) {
          Text(tg.label)
            .fontSize(UiTokens.fsBody)
            .fontWeight(this.pickedKey === tg.key ? FontWeight.Medium : FontWeight.Normal)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (tg.crossTeam && tg.team.length > 0) {
            Text(t($r('app.string.at_newtask_cross')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .backgroundColor($r('app.color.card_bg'))
              .borderRadius(6)
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        if (tg.team.length > 0 && !tg.crossTeam) {
          Text(tg.team)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.pickedKey === tg.key) {
        Image($r('app.media.check'))
          .width(18)
          .height(18)
          .fillColor(accentColor(this.dark))
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 52 })
    .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.sheet_card_bg'))
    .border({
      width: this.pickedKey === tg.key ? 1 : 0,
      color: accentColor(this.dark)
    })
    .margin({ bottom: 8 })
    .scale({ x: this.pressed === idx ? PRESS_SCALE : 1, y: this.pressed === idx ? PRESS_SCALE : 1 })
    .visualEffect(pressEffect(this.pressed === idx))
    .onTouch((e: TouchEvent): void => {
      pressTouch(this.getUIContext(), e, this.latch, (v: boolean): void => {
        this.pressed = v ? idx : -1;
      });
    })
    .onClick((): void => {
      this.pickedKey = tg.key;
      this.pickedSet = true;
    })
  }

  build() {
    Column() {
      Text(t($r('app.string.at_newtask_title')))
        .fontSize(UiTokens.fsTitle)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')

      if (this.fallback) {
        Text(t($r('app.string.at_newtask_fallback')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: 6 })
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }

      if (this.targets.length > 0) {
        Scroll() {
          Column() {
            ForEach(this.targets, (tg: NewTaskTarget, i: number) => {
              this.targetRow(tg, i)
            }, (tg: NewTaskTarget) => tg.key)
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
            Text(t($r('app.string.common_cancel')))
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
            Text(t($r('app.string.at_chat_start_task')))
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
            const tg: NewTaskTarget | null = this.pickedTarget();
            if (tg !== null) {
              this.onConfirm(tg);
            }
            this.doClose();
          })
        }
        .width('100%')
        .margin({ top: 4 })
      } else {
        Text(t($r('app.string.at_newtask_empty')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: 16, bottom: 8 })
          .textAlign(TextAlign.Center)
        // 空态也必须能退出：此前「取消」在 targets.length>0 分支内，无 Leader 时弹窗无法关闭
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.common_close')))
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
        }
        .width('100%')
        .height(44)
        .borderRadius(10)
        .backgroundColor($r('app.color.card_glass'))
        .onClick((): void => {
          this.doClose();
        })
      }
    }
    // 根不铺底色：systemMaterial 开启后弹窗自身背景属性不生效，材质层自带背景
    .padding({ left: 16, top: 16, right: 16, bottom: 14 })
  }
}
