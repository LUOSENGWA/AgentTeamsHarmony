/*
 * 连接配置页族（账号与服务器 / 添加账号 / 设置）· 长条按钮统一组件。
 *
 * 背景：同一页里长条按钮长度/内外边距不统一（页面级 100% 通栏 + 内边距 16；卡内按钮 100% 卡宽、
 * 无内边距；外边距 12/12 vs 10/6 vs 0；高度 42 vs 44；busy 态有的把 accent 底换成卡底导致白字不可读）。
 * 现统一口径（所有长条按钮同规格）：
 *   - 长度：与卡片同宽（页面内容宽 − 左右各 pageHMargin）；inset=false 用于卡内/弹窗内由外层控制宽度；
 *   - 高度 42 / 圆角 10 / 字号 fsBody / 内边距左右 12 / 单行省略；
 *   - 外边距：页面级默认上下各 12；弹窗 actions 行内由调用方给 top 0 / bottom 12；
 *   - 三态色：primary（accent 底 + 白字）/ secondary（卡底 + 主题色字）/ neutral（卡底 + 次文字，取消类）；
 *     busy：primary 用实底弱化混色（blendHex 0.55，白字仍可读），其余降不透明度 0.55 并屏蔽点按。
 *
 * 沉浸光感适配（官方《组件适配沉浸光感》《沉浸光感常见问题》）：
 *   - 内容区：普通组件（含 Button）的 systemMaterial 仅在标题栏 / 底部 TabBar 生效 → 不挂材质（Material.empty），
 *     改走官方《空间化 · 沉浸光感》按压反馈：按压弹性收缩（PRESS_SCALE）+ 按压点光源（pressEffect/pressTouch），
 *     与 IosRow / 发送钮同一口径；按压态底色压暗（primary 混色 0.88 / 其余卡面）。
 *   - 弹窗类宿主（openCustomDialog / DialogFrame 内的 ImportDialog / 导出弹窗）：官方口径弹窗类整页生效
 *     → inDialog=true 时挂 immersiveControl()（THIN + interactive）替代按压态（stateEffect(false)）。
 */
import { uiMaterial } from '@kit.ArkUI';
import { accentColor, blendHex } from '../../theme/Accent';
import { immersiveControl } from '../../theme/Immersive';
import { PRESS_SCALE, PressLatch, pressEffect, pressTouch } from '../../theme/PressFx';
import { UiTokens } from '../../theme/UiTokens';

@Component
export struct LongActionButton {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，同 settings 分区口径。
  }

  @Prop label: string = '';
  // busy 时替换的文案（空 = 沿用 label，仅降透明度并屏蔽点按）
  @Prop busyLabel: string = '';
  // primary = accent 底白字（主操作）；secondary = 卡底 + 主题色字；neutral = 卡底 + 次文字（取消类）
  @Prop kind: string = 'primary';
  @Prop busy: boolean = false;
  @Prop isDark: boolean = false;
  // true（页面级）：左右各留 pageHMargin，与卡片同宽；false：由外层容器控制宽度（卡内/弹窗/双钮行）
  @Prop inset: boolean = true;
  // true（弹窗/弹层内）：挂沉浸光感系统材质（THIN + interactive）
  @Prop inDialog: boolean = false;
  @Prop marginTop: number = 12;
  @Prop marginBottom: number = 12;
  onTap: () => void = (): void => {};
  @State pressed: boolean = false;
  private latch: PressLatch = new PressLatch();

  private shownLabel(): string {
    return this.busy && this.busyLabel.length > 0 ? this.busyLabel : this.label;
  }

  private textColor(): ResourceColor {
    if (this.kind === 'primary') {
      return Color.White;
    }
    if (this.kind === 'secondary') {
      return accentColor(this.isDark);
    }
    return $r('app.color.text_secondary');
  }

  private bgColor(): ResourceColor {
    const accent: string = accentColor(this.isDark) as string;
    // 内容区按压态：主操作压暗（实底混色，避免 alpha 发虚）；其余切卡面
    const down: boolean = this.pressed && !this.inDialog;
    if (this.kind === 'primary') {
      if (this.busy) {
        return blendHex(accent, '#000000', 0.55);
      }
      return down ? blendHex(accent, '#000000', 0.88) : accent;
    }
    return down ? $r('app.color.card_surface') : $r('app.color.card_bg');
  }

  private handleTouch(e: TouchEvent): void {
    if (this.busy || this.inDialog) {
      return;
    }
    pressTouch(this.getUIContext(), e, this.latch, (v: boolean): void => {
      this.pressed = v;
    });
  }

  build() {
    Column() {
      Button({ type: ButtonType.Normal, stateEffect: false }) {
        Text(this.shownLabel())
          .fontColor(this.textColor())
          .fontSize(UiTokens.fsBody)
          .fontWeight(this.kind === 'primary' ? FontWeight.Medium : FontWeight.Regular)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.Center)
      }
      .width('100%')
      .height(42)
      .padding({ left: 12, right: 12 })
      .borderRadius(10)
      .backgroundColor(this.bgColor())
      .opacity(this.busy && this.kind !== 'primary' ? 0.55 : 1)
      // 弹窗类宿主：沉浸光感材质（THIN + interactive）；内容区：显式清材质（材质在内容区不生效）
      .systemMaterial(this.inDialog ? immersiveControl() : uiMaterial.Material.empty)
      // 内容区按压反馈：弹性收缩 + 点光源（弹窗内由材质 interactive/lightEffect 接管）
      .scale({
        x: this.pressed && !this.inDialog ? PRESS_SCALE : 1,
        y: this.pressed && !this.inDialog ? PRESS_SCALE : 1
      })
      .visualEffect(pressEffect(this.pressed && !this.inDialog))
      .onTouch((e: TouchEvent): void => {
        this.handleTouch(e);
      })
      .onClick((): void => {
        if (!this.busy) {
          this.onTap();
        }
      })
    }
    .width('100%')
    .padding({ left: this.inset ? UiTokens.pageHMargin : 0, right: this.inset ? UiTokens.pageHMargin : 0 })
    .margin({ top: this.marginTop, bottom: this.marginBottom })
  }
}
