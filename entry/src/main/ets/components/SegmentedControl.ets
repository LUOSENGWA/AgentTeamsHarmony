/*
 * 连排分段按钮（N 段等宽）：一个大框 + 框内滑块跟手滑过去 + 沉浸材质。
 * 由 QwenPawHarmony 两段版泛化：滑块位置 = index × (innerW / N)，拖拽落位取滑块
 * 中心所在的段（Math.round），两端钳制。
 *
 * 三条依据（都踩过坑，别再各自实现）：
 *   - 框（材质）：内容区要让沉浸材质真生效，只有 `Toggle(ToggleType.Button)` 外壳这一条路
 *     —— 官方《沉浸光感常见问题》的豁免名单 = 弹窗类 / Slider / Toggle / Select（其余组件仅在
 *     Navigation 标题栏或 barPosition=End 的底部 TabBar 内生效）。外壳透明底 + selectedColor 透明，
 *     只借它的材质与交互形变；框内各段各自处理点击。
 *   - 滑块底色：纯浅色玻璃 `card_glass`（主题色玻璃在主题色底上读不出来，三次取样结论）。
 *   - 跟手：官方配方（FAQ faqs-arkui-577）——`PanGesture` 的 `onActionUpdate` 里按 `event.offsetX`
 *     更新 `translate`，`onActionEnd` 落位；`distance: 1` 让手势立即识别（默认 5vp 起判，
 *     前 5vp 不动 → 观感"不跟手"）。
 *
 * 用法：`labels`（Resource[]，长度 N≥2），`selectedIndex`（@Prop + @Watch 双向同步），
 * `onChange(index)` 点/拖都走它。滑块补间 200ms EaseOut（动效口径 ≤200ms）。
 */
import { uiMaterial } from '@kit.ArkUI';

@Component
export struct SegmentedControl {
  labels: Resource[] = [];
  @Prop @Watch('syncPill') selectedIndex: number = 0;
  // 段高（不能叫 height —— 与 CustomComponent 基类属性同名会报类型冲突）
  segHeight: number = 26;
  pad: number = 3;
  material: SystemUiMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN,
    interactive: true,
    lightEffect: {}
  });
  onChange: (index: number) => void = (index: number): void => {};
  // 滑块位移（vp）：静止 = index × 段宽；拖动中 = 跟手。框内宽度由 onAreaChange 测量
  @State pillX: number = 0;
  @State innerW: number = 0;
  private dragBase: number = 0;

  private n(): number {
    return this.labels.length > 1 ? this.labels.length : 2;
  }

  private segW(): number {
    return this.innerW > 0 ? this.innerW / this.n() : 0;
  }

  private targetX(index: number): number {
    return index * this.segW();
  }

  private clampIndex(i: number): number {
    return i < 0 ? 0 : (i > this.n() - 1 ? this.n() - 1 : i);
  }

  // 选中项变化（外部或内部）→ 滑块补间跑到对应段
  syncPill(): void {
    const target: number = this.targetX(this.clampIndex(this.selectedIndex));
    if (this.pillX === target) {
      return;
    }
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, (): void => {
      this.pillX = target;
    });
  }

  private pick(index: number): void {
    index = this.clampIndex(index);
    if (index === this.selectedIndex) {
      return;
    }
    // 先让滑块补间到位，再报选中变化（父组件改 selectedIndex 后 @Watch 会再同步一次，幂等）
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, (): void => {
      this.pillX = this.targetX(index);
    });
    this.onChange(index);
  }

  build() {
    Toggle({ type: ToggleType.Button, isOn: false }) {
      Stack({ alignContent: Alignment.Start }) {
        Row()
          .width(`${100 / this.n()}%`)
          .height(this.segHeight)
          .borderRadius(this.segHeight / 2)
          .backgroundColor($r('app.color.card_glass'))
          .translate({ x: this.pillX })
        Row() {
          ForEach(this.labels, (_lb: Resource, i: number): void => {
            this.segment(i)
          }, (_lb: Resource, i: number): string => i.toString())
        }
        .width('100%')
        .height(this.segHeight)
      }
      .width('100%')
      .height(this.segHeight)
      .onAreaChange((_old: Area, now: Area): void => {
        const w: number = Number(now.width) as number;
        if (w <= 0 || this.innerW === w) {
          return;
        }
        this.innerW = w;
        // 首次量到宽度：把滑块直接就位（不走进场动画）
        this.pillX = this.targetX(this.clampIndex(this.selectedIndex));
      })
    }
    .width('100%')
    .padding(this.pad)
    .borderRadius((this.segHeight + this.pad * 2) / 2)
    // 透明底：玻璃观感由沉浸材质给（官方按钮示例即「透明底 + ImmersiveMaterial」）
    .backgroundColor(Color.Transparent)
    .systemMaterial(this.material)
    // Toggle 每次点按都会翻转自身开关态 → 抹掉选中底色，选中态只由框内滑块表达
    .selectedColor(Color.Transparent)
    .onChange((isOn: boolean): void => {
      // 外壳只承载材质/形变；点/拖由框内各段与手势决定
    })
    // 跟手拖动：distance 1 立即识别；拖动中滑块跟手指，离手按「滑块中心所在段」落位
    .gesture(
      PanGesture({ direction: PanDirection.Horizontal, distance: 1 })
        .onActionStart((): void => {
          this.dragBase = this.pillX;
        })
        .onActionUpdate((event: GestureEvent): void => {
          const sw: number = this.segW();
          if (sw <= 0) {
            return;
          }
          const next: number = this.dragBase + (event.offsetX as number);
          const max: number = sw * (this.n() - 1);
          this.pillX = next < 0 ? 0 : (next > max ? max : next);
        })
        .onActionEnd((event: GestureEvent): void => {
          const sw: number = this.segW();
          if (sw <= 0) {
            return;
          }
          this.pick(Math.round((this.dragBase + (event.offsetX as number)) / sw));
        })
    )
  }

  @Builder
  segment(index: number) {
    // ForEach 按 labels 生成 → index 恒在范围内
    Text(this.labels[index])
      .fontSize(14)
      .fontWeight(this.selectedIndex === index ? FontWeight.Medium : FontWeight.Normal)
      // 未选中也用正文主色（深色=白、浅色=深），只靠字重与滑块区分选中态：
      // 未选中用 text_tertiary 在深色下是灰字，与浅色玻璃滑块混在一起读不出来。
      .fontColor($r('app.color.text_primary_strong'))
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .height(this.segHeight)
      .onClick((): void => {
        this.pick(index);
      })
  }
}
