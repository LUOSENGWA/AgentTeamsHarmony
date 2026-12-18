/*
 * RcTabStrip —— 运行配置 7 页签的横向可滚动页签条。
 *
 * 为什么不沿用 Tabs 自带 bar：自带 bar 在 Fixed 模式按等分宽度裁字（7 个中文长标签
 * 在手机/平板宽度下必然超宽），Scrollable 模式又没有滚动指示与边缘渐隐，用户无法判断
 * 右侧还有页签。这里改为「Tabs 只承载内容 + 自绘页签条」：
 *   - 每个页签按内容自适应宽度（不裁字），整条放在横向 Scroll 内，任何尺寸下都可滑到；
 *   - 当前页签下方 2vp 指示条（accent），选中态字色/字重联动；
 *   - 左右边缘渐隐（仅在对应方向还有未展示内容时出现），提示可继续滑动；
 *   - 条体挂 immersivePanel（THIN）材质，深浅色随系统材质自适应。
 *
 * 7 个页签全部由 ForEach 构建（非虚拟化），dumpLayout 在任意滚动位置都能列出 7 条文案。
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { immersivePanel } from '../../theme/Immersive';
import { areaWidthOf } from '../../theme/Breakpoints';

export class RcTabItem {
  key: string = '';
  text: string = '';

  constructor(key: string, text: string) {
    this.key = key;
    this.text = text;
  }
}

const FADE_W: number = 22;
const EDGE_EPS: number = 2;

@Component
export struct RcTabStrip {
  tabs: RcTabItem[] = [];
  @Prop activeKey: string = '';
  @Prop isDark: boolean = false;
  onSelect: (key: string) => void = (key: string): void => {
    void key;
  };

  @State canLeft: boolean = false;
  @State canRight: boolean = false;
  @State contentW: number = 0;
  @State viewW: number = 0;
  @State offsetX: number = 0;
  private scroller: Scroller = new Scroller();

  private syncEdges(): void {
    const max: number = this.contentW - this.viewW;
    const nextLeft: boolean = this.offsetX > EDGE_EPS;
    const nextRight: boolean = max > EDGE_EPS && this.offsetX < max - EDGE_EPS;
    if (nextLeft !== this.canLeft) {
      this.canLeft = nextLeft;
    }
    if (nextRight !== this.canRight) {
      this.canRight = nextRight;
    }
  }

  private readOffset(): void {
    const next: number = this.scroller.currentOffset().xOffset;
    if (Math.abs(next - this.offsetX) > 0.5) {
      this.offsetX = next;
    }
    this.syncEdges();
  }

  @Builder
  edgeFade(left: boolean) {
    Column()
      .width(FADE_W)
      .height('100%')
      .linearGradient({
        angle: left ? 90 : 270,
        colors: [[$r('app.color.sheet_card_bg'), 0], [$r('app.color.sheet_card_bg_trans'), 1]]
      })
      .hitTestBehavior(HitTestMode.Transparent)
  }

  @Builder
  tabItem(item: RcTabItem) {
    Column({ space: 3 }) {
      Text(item.text)
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(this.activeKey === item.key ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(this.activeKey === item.key
          ? accentColor(this.isDark) : $r('app.color.text_secondary'))
        .maxLines(1)
        .padding({ left: 12, right: 12 })
      Row()
        .width(this.activeKey === item.key ? 20 : 0)
        .height(2)
        .borderRadius(1)
        .backgroundColor(accentColor(this.isDark))
    }
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .onClick((): void => {
      this.onSelect(item.key);
    })
  }

  build() {
    Stack() {
      Scroll(this.scroller) {
        Row({ space: 2 }) {
          ForEach(this.tabs, (item: RcTabItem): void => {
            this.tabItem(item)
          }, (item: RcTabItem): string => item.key)
        }
        .padding({ left: 6, right: 6 })
        .onAreaChange((_old: Area, now: Area): void => {
          this.contentW = areaWidthOf(now, this.contentW);
          this.syncEdges();
        })
      }
      .width('100%')
      .height('100%')
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.None)
      .align(Alignment.Start)
      .onAreaChange((_old: Area, now: Area): void => {
        this.viewW = areaWidthOf(now, this.viewW);
        this.syncEdges();
      })
      .onDidScroll((): void => {
        this.readOffset();
      })

      Row() {
        if (this.canLeft) {
          this.edgeFade(true)
        }
        Blank()
        if (this.canRight) {
          this.edgeFade(false)
        }
      }
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height(40)
    .borderRadius(10)
    .backgroundColor($r('app.color.sheet_card_bg'))
    .systemMaterial(immersivePanel())
    .clip(true)
  }
}
