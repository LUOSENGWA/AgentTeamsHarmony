/*
 * 管理三域二级页布局令牌 + 配置类大弹窗选项。
 *
 * 栏模型（对齐插件 ManagePage 宽度档，落到 App 断点 theme/Breakpoints）：
 *   1 栏（<600 手机竖屏）：只出 L1，行 tap → 大弹窗；
 *   2 栏（≥600 手机横屏/折叠 / 平板 / 2in1）：L1 固定宽 + 内联详情列。
 *
 * 大弹窗（配置类详情统一大弹窗；components/SheetGate.ets 不在改动白名单 →
 * 本文件新增按形态定尺寸的 options helper，外观口径与 moduleDialogOptions 一致）：
 *   手机（<840）宽 92% 贴底；平板（840–1439）720vp 居中；2in1（≥1440）960vp 居中
 *   （插件 MillforgeModal 960 同款）；高一律窗口 80%，内容独立滚动由 DialogFrame 承载。
 */
import { promptAction } from '@kit.ArkUI';

import { BP_MD, BP_LG, BP_2IN1 } from '../../theme/Breakpoints';
import { SheetGate } from '../SheetGate';
import { SheetDiag } from '../SheetDiag';

// 2 栏 L1 列表列宽
export const MANAGE_L1_W: number = 300;

// 栏数：1 / 2（断点走 theme/Breakpoints，不硬编码）
//   <600（手机竖屏）：只出 L1，行 tap → 大弹窗；
//   ≥600（手机横屏/折叠 / 平板 / 2in1）：L1 + 内联详情列。
//   840–1439 段原按「平板平台分栏、详情压平台右栏」回到 1 栏；平板 1440×960
//   （页面右栏 1019.5vp）下页面独占总右栏、无平台详情列，1 栏致点人只弹弹窗，
//   ≥600 一律 2 栏。
export function manageCols(pageW: number): number {
  return pageW >= BP_MD ? 2 : 1;
}

// 配置类大弹窗宽度（尺寸口径见文件头）：手机 92% / 平板 720 / 2in1 960
export function manageDialogWidth(pageW: number): Length {
  if (pageW >= BP_2IN1) {
    return 960;
  }
  if (pageW >= BP_LG) {
    return 720;
  }
  return '92%';
}

// 配置类大弹窗选项（ComponentContent 版 openCustomDialog 只接受 BaseDialogOptions：
// 尺寸/圆角/玻璃材质由内容根节点提供，见 ManageDialogs.ets 的 SheetFrame；
// 这里保留对齐形态 + keyboardAvoidMode DEFAULT（键盘弹起压缩保底部钮可见）+
// autoCancel（点窗外/返回键关闭）与生命周期日志）
export function manageDialogBaseOptions(gate: SheetGate, pageW: number): promptAction.BaseDialogOptions {
  const wide: boolean = pageW >= BP_LG;
  return {
    alignment: wide ? DialogAlignment.Center : DialogAlignment.Bottom,
    keyboardAvoidMode: KeyboardAvoidMode.DEFAULT,
    autoCancel: true,
    onWillAppear: (): void => {
      SheetDiag.log('dlg-will-appear', gate.label);
    },
    onWillDisappear: (): void => {
      SheetDiag.log('dlg-will-disappear', gate.label);
    }
  };
}

/*
 * 域内容栏装配：1 栏 = L1 全宽；2 栏 = L1 固定宽 + 详情列（flex）。
 * 详情列的滚动由调用方的 detail builder 自带（列表/详情各管各的滚动）。
 * l1 / detail 必须用箭头函数传入（(): void => { this.xxx() }）：@BuilderParam
 * 传裸方法引用时 this 指向子组件、父组件状态更新失联（DialogFrame 同款口径）。
 */
@Component
export struct ManageTwoPane {
  @Prop l1Width: number = MANAGE_L1_W;
  @Prop showDetail: boolean = false;

  @Builder
  emptyPane() {
  }

  @BuilderParam l1: () => void = this.emptyPane;
  @BuilderParam detail: () => void = this.emptyPane;

  build() {
    Row() {
      Column() {
        this.l1()
      }
      .width(this.showDetail ? this.l1Width : '100%')
      .height('100%')

      if (this.showDetail) {
        Column() {
          this.detail()
        }
        .layoutWeight(1)
        .height('100%')
        .padding({ left: 12 })
      }
    }
    .width('100%')
    .height('100%')
    .alignItems(VerticalAlign.Top)
  }
}
