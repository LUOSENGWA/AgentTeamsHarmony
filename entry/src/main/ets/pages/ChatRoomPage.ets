/*
 * 房间聊天钻取壳（二级页）：路由入口，只负责 params 解析、系统标题栏（沉浸材质 + ⋮ 打开房间详情页，
 * 名称 / 成员数素材由 pane 经 onChrome 上报）、返回与转场。
 * 房间实际 UI = components/ChatRoomPane（与宽屏双栏内联宿主共用同一实现），本壳不重复任何房间逻辑；
 * 房间操作（改名 / 免打扰 / 成员 / 搜索 / 退房……）全部由 roomdetail 房间详情页承载（Element 同款）。
 */
import {
  HdsNavDestination,
  HdsNavigationTitle,
  HdsNavigationTitleBarOptions,
  ScrollEffectType,
  BlurStrategy,
  hdsMaterial
} from '@kit.UIDesignKit';
import { LengthMetrics } from '@kit.ArkUI';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { areaWidthOf, BP_LG } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition, pushRoute } from '../services/NavPush';
import { t, tf } from '../services/I18n';
import { RoomDetailParam } from '../services/AppEvents';
import { ChatRoomPane } from '../components/ChatRoomPane';
import { hostContext } from '../services/HostContext';

// 长群名阈值（vp 字宽估算）：超过则去掉副标题——官方 mainTitle 条款：
// 不设副标题时超长先缩小再两行换行（最后截断）；设副标题只缩小省略
const TITLE_WRAP_CHARS: number = 12;

@Builder
export function ChatRoomPageBuilder(_name: string, param: Object) {
  ChatRoomPage({ params: param })
}

@Component
export struct ChatRoomPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  // 页面级滚动器：注入 pane 作 List 滚动器，标题栏 bindToScrollable 绑定同一实例
  //（官方 scrollEffect 示例同构：HdsNavDestination.bindToScrollable([scroller])）
  private scroller: Scroller = new Scroller();
  private roomId: string = '';
  private jumpEventId: string = '';
  // 标题栏素材（由 pane 经 onChrome 上报；初值兜底为回退名）
  @State roomName: string = '';
  @State memberCount: number = 0;
  @State pageX: string = '0%';
  @State pageW: number = 0;
  private themeListener: ThemeListener | null = null;

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
  };

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const rec: Record<string, Object> = this.params as Record<string, Object>;
    const st: Object | undefined = rec['stack'];
    this.stack = (st === undefined || st === null) ? null : st as NavPathStack;
    const rid: Object | undefined = rec['roomId'];
    if (typeof rid === 'string') {
      this.roomId = rid as string;
    }
    const je: Object | undefined = rec['jumpEventId'];
    if (typeof je === 'string') {
      this.jumpEventId = je as string;
    }
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx).then((): void => {
      this.theme = ThemeManager.get().snapshot();
    });
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.theme = snap;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
  }

  aboutToDisappear(): void {
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // ⋮ → 房间详情页（roomdetail 二级页；房间操作全部页内承载，Element 同款）
  private openRoomDetail(): void {
    const st: NavPathStack | null = this.stack;
    if (st === null || this.roomId.length === 0) {
      return;
    }
    const p: RoomDetailParam = { stack: st, roomId: this.roomId };
    pushRoute(st, 'roomdetail', p);
  }

  private titleBarOpts(): HdsNavigationTitleBarOptions {
    const name: string = this.roomName.length > 0 ? this.roomName
      : t($r('app.string.at_chat_room_fallback'));
    const title: HdsNavigationTitle = { mainTitle: name };
    // 长名去副标题 → 平台 mainTitle 自动缩小 + 两行换行（官方条款）
    if (this.memberCount > 0 && name.length <= TITLE_WRAP_CHARS) {
      title.subTitle = tf($r('app.string.at_chat_members'), this.memberCount);
    }
    const bg: string = this.isDark ? this.theme.accentDark : this.theme.accent;
    // 滚动态半透明（#RRGGBB → #CCRRGGBB）：内容从标题栏下透出 + 渐变模糊
    const bgScroll: string = bg.startsWith('#') && bg.length === 7 ? 'CC' + bg.slice(1) : bg;
    const opts: HdsNavigationTitleBarOptions = {
      style: {
        // 滚动联动模糊（官方示例同构：0→20vp 偏移内渐变生效；内容穿透标题栏）
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR,
          blurEffectiveStartOffset: LengthMetrics.vp(0),
          blurEffectiveEndOffset: LengthMetrics.vp(20)
        },
        blurStrategy: BlurStrategy.ENABLE,
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            maskExtraHeight: 0.0,
            backgroundColor: bg
          }
        },
        scrollEffectStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            backgroundColor: bgScroll
          }
        },
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.ADAPTIVE,
          materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
        }
      },
      content: {
        title: title,
        // 平台标题栏菜单项是「图标型」：icon 不配置时显示空白（官方 HdsNavigationIconOptions
        // 条款），且 ⋮ 更多图标只在项数超 maxCount 时自动生成——落法 = 单一 ⋮ 图标项，
        // 点击推房间详情页（roomdetail），全部房间操作页内承载
        menu: {
          value: [
            {
              content: {
                label: t($r('app.string.at_room_more')),
                icon: $r('sys.symbol.ellipsis_circle'),
                isEnabled: true,
                action: (): void => {
                  this.openRoomDetail();
                }
              }
            }
          ],
          maxCount: 1
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    };
    return opts;
  }

  build() {
    HdsNavDestination() {
      ChatRoomPane({
        roomId: this.roomId,
        jumpEventId: this.jumpEventId,
        stack: this.stack,
        sheetWide: this.pageW >= BP_LG,
        drillHost: true,
        hostScroller: this.scroller,
        // 平台 HdsNavigationTitleBar 文本面 mainTitle/subTitle 为纯串、无样式旋钮：
        // 第 3 参（房头 Worker 会话灯态）钻取宿主不渲染——平台标题栏文本面无灯位控件
        onChrome: (name: string, count: number, _dot: string): void => {
          this.roomName = name;
          this.memberCount = count;
        }
      })
    }
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .onAreaChange(this.onPageArea)
    .customTransition((op: NavigationOperation, isEnter: boolean)
      : Array<NavDestinationTransition> | undefined => slideCoverTransition(op, isEnter,
        (v: string): void => { this.pageX = v; }))
    .translate({ x: this.pageX })
    .onBackPressed((): boolean => popSelfOnBack(this.stack))
    .titleBar(this.titleBarOpts())
    // 标题栏滚动联动：绑定页面滚动器（= pane 消息列表滚动器），滚动触发渐变模糊
    .bindToScrollable([this.scroller])
  }
}
