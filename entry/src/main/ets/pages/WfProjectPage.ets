/*
 * 工作流项目详情（二级页窗口）—— 单个项目的卡片 / 拓扑详情。
 *
 * 入口（两个宿主，与全 App 二级页同一窗口模型）：
 *   · 窄屏：看板卡片 / 拓扑视图点项目 → pushRoute('wfproject') 窗口入栈（堆叠）；
 *     标题栏返回 / 系统返回键 / 侧滑 = pop（销毁，onBackPressed 挂 popSelfOnBack）。
 *   · 分栏：看板（左栏）点选项目 → swapRoute('wfproject') → 详情渲染在右栏；
 *     再点其它项目 = 换窗（新页先覆盖、转场后删旧页；不叠两层、不做 pop+push 的「旧的先滑走」观感）。
 *
 * 数据：自持 conn + fetchWorkflowProjects（与看板同一份缓存，按 runId 找项目）；
 * 15s 轮询（与看板同节奏）；项目刷新后消失（被删除）→ 空态提示。
 * 标题栏主标题 = 项目名（数据落定后重建 titleBarOpts）。
 *
 * 详情体渲染 = WfProjectDetail（卡片/拓扑 + 干预 + 任务详情半模态，与看板同一实现）。
 */
import {
  HdsNavDestination,
  HdsNavigationTitleBarOptions,
  ScrollEffectType,
  BlurStrategy,
  hdsMaterial
} from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition, swapRoute } from '../services/NavPush';
import { CONN_STORE_EVENT, ChatRoomParam } from '../services/AppEvents';
import { AtPoller } from '../services/AtPoller';
import { rememberPage } from '../services/LastPage';
import { t } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { WfProjectDetail } from '../components/WfProjectDetail';
import {
  WorkflowEvent,
  WfLoadResult,
  fetchWorkflowProjects,
  fetchWorkflowEventForProject,
  shortIdOf,
  failTextOf
} from '../services/AtWorkflow';
import { hostContext } from '../services/HostContext';

// 轮询节奏（与看板一致）
const POLL_MS: number = 15000;

@Builder
export function WfProjectPageBuilder(_name: string, param: Object) {
  WfProjectPage({ params: param })
}

@Component
export struct WfProjectPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 标题栏选项必须 @State：项目名要等数据落定才知，落定后整体重建
  @State titleBarOpts: HdsNavigationTitleBarOptions = {};
  private stack: NavPathStack | null = null;
  private runId: string = '';
  private view: string = 'topo';
  @State pageX: string = '0%';
  @State pageW: number = 0;
  @State conn: AtConnection | null = null;
  @State ev: WorkflowEvent | null = null;
  // [10/27] 鼠标悬停在依赖图画布上时为 true：期间禁用页面滚动，
  // 使滚轮只缩放画布（平板 / PC / 2in1 关键；触摸不受影响，无 hover 态）
  @State canvasHover: boolean = false;
  @State loading: boolean = true;
  @State apiOk: boolean = true;
  @State failReason: string = '';
  // 首次取数完成标记：之后项目消失不再刷「载入中」，直接空态
  private everLoaded: boolean = false;
  private poller: AtPoller | null = null;
  // 首载失败的一次性快重试（3s）：失败不入缓存后虽会自愈，但轮询退避首跳 30s，
  // 首屏仍会「先看到 Controller 正源不可用」——这里补一次快速重试，用户无需手点刷新
  private firstRetryTimer: number = -1;
  private firstRetried: boolean = false;
  private themeListener: ThemeListener | null = null;

  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
  };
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
    const rid: Object | undefined = rec['runId'];
    this.runId = typeof rid === 'string' ? (rid as string) : '';
    const v: Object | undefined = rec['view'];
    this.view = (v === 'card') ? 'card' : 'topo';
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx).then((): void => {
      this.theme = ThemeManager.get().snapshot();
    });
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.theme = snap;
      this.isDark = isDarkMode(ctx);
      // 标题栏底色随深浅色重建（options 是快照对象，不走 build 重取）
      this.rebuildTitleBar();
    };
    ThemeManager.get().subscribe(this.themeListener);
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    this.rebuildTitleBar();
    void this.reload();
    this.startPolling();
  }

  aboutToDisappear(): void {
    this.stopPolling();
    if (this.firstRetryTimer >= 0) {
      clearTimeout(this.firstRetryTimer);
      this.firstRetryTimer = -1;
    }
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private startPolling(): void {
    this.stopPolling();
    this.poller = new AtPoller((): Promise<boolean> => {
      return this.load(false);
    }, POLL_MS);
    this.poller.start();
  }

  /** 「进入任务群」：任务详情半模态的 roomId → chatroom 页。栈在页面层（aboutToAppear 从
   * 路由参数取），与 ChatPane.openRoom 同口径：先记 LastPage（分栏切页签可放回）再 swapRoute。 */
  private openTaskRoom(roomId: string): void {
    const st: NavPathStack | null = this.stack;
    const rid: string = roomId.trim();
    if (st === null || rid.length === 0) {
      return;
    }
    const param: ChatRoomParam = { stack: st, roomId: rid, jumpEventId: '' };
    rememberPage(1, 'chatroom', rid);
    swapRoute(st, 'chatroom', param);
  }

  private stopPolling(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    void this.load(false);
  }

  // 返回值喂 AtPoller 退避：守卫跳过 true；API 失败 false（保旧 ev）
  private async load(force: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.loading = false;
      this.ev = null;
      this.rebuildTitleBar();
      return true;
    }
    if (this.ev === null) {
      this.loading = true;
    }
    let ok: boolean = true;
    try {
      const r: WfLoadResult = await fetchWorkflowProjects(c, force);
      ok = r.apiOk;
      this.apiOk = r.apiOk;
      this.failReason = r.failReason;
      if (r.apiOk) {
        let found: WorkflowEvent | null =
          r.events.find((e: WorkflowEvent): boolean => e.runId === this.runId) ?? null;
        // 批量结果里缺失或节点为空 → 详情页自取这一条（批量单项目失败会造成假空态，
        // 用户退出再进才恢复；见 fetchWorkflowEventForProject 注释）
        if (found === null || found.nodes.length === 0) {
          try {
            const one: WorkflowEvent | null = await fetchWorkflowEventForProject(c, this.runId);
            if (one !== null && (found === null || one.nodes.length > found.nodes.length)) {
              found = one;
            }
          } catch (e) {
            // 单项目补拉失败沿用批量结果，不阻断页面
          }
        }
        this.ev = found;
      }
    } finally {
      this.loading = false;
      this.everLoaded = true;
      this.rebuildTitleBar();
    }
    // 首次就失败：3s 后强制重试一次（最多一次），避免首屏长期停在「正源不可用」
    if (!ok && !this.firstRetried && this.firstRetryTimer < 0) {
      this.firstRetried = true;
      this.firstRetryTimer = setTimeout((): void => {
        this.firstRetryTimer = -1;
        void this.load(true);
      }, 3000);
    }
    return ok;
  }

  private failText(): string {
    return failTextOf(this.failReason);
  }

  private emptyText(): string {
    if (this.loading && !this.everLoaded) {
      return t($r('app.string.common_loading'));
    }
    if (this.apiOk === false) {
      return this.failText();
    }
    return t($r('app.string.at_wf_project_gone'));
  }

  // 主标题 = 项目名（未落定用短 id 兜底）
  private title(): string {
    const e: WorkflowEvent | null = this.ev;
    if (e !== null && e.title.length > 0) {
      return e.title;
    }
    return this.runId.length > 0 ? shortIdOf(this.runId) : '';
  }

  private rebuildTitleBar(): void {
    this.titleBarOpts = {
      style: {
        // enableScrollEffect=false：只生效 originalStyle（滚动不插值变色）；GRADIENT_BLUR 直接生效模糊，
        // 内容滚过标题栏时被栏底模糊 + 主题色罩住（沉浸光感）
        scrollEffectOpts: {
          enableScrollEffect: false,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        blurStrategy: BlurStrategy.ENABLE,
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            // 蒙层外扩必须落在生效态（enableScrollEffect=false → 只有 originalStyle 生效），
            // 否则平台默认外扩 32 会在栏底留中性灰带
            maskExtraHeight: 0.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        },
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.ADAPTIVE,
          materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
        },
        scrollEffectStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        },
      },
      content: {
        // 背景与模糊交给平台（沉浸 blur）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），返回箭头由 HDS 托管
        stackBuilder: (): void => {
          this.customTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      // 统一口径：标题栏不占位、悬浮在内容之上（内容首项 106 占位让位栏体）
      enableComponentSafeArea: false
    };
  }

  // 非空取当前项目（空态兜底新对象，渲染前须先判 this.ev !== null）
  private pickEv(): WorkflowEvent {
    const e: WorkflowEvent | null = this.ev;
    return e === null ? new WorkflowEvent() : e;
  }

  @Builder
  emptyState() {
    Column() {
      Text(this.emptyText())
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding(20)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  // 上下沉浸（统一配方，团队 4 页同款）：
  // ① HdsNavDestination ignoreLayoutSafeArea ② 内容容器 expandSafeArea(SYSTEM, TOP/BOTTOM)
  // ③ 滚动体占满全高、内容首项 106 占位（栏体之下）——内容可滚到标题栏之下被平台 blur 罩住
  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(this.title())
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(56)
    .padding({ left: 80, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    HdsNavDestination() {
      Row() {
        Column() {
          if (this.conn === null) {
            Column() {
              Text(t($r('app.string.at_settings_no_conn')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.text_secondary'))
                .padding(20)
                .textAlign(TextAlign.Center)
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .layoutWeight(1)
          } else if (this.ev === null) {
            this.emptyState()
          } else {
            // 沉浸：标题栏悬浮在内容之上（平台 GRADIENT_BLUR 罩住滚动内容），内容 y=0 起 + 首项占位 106
            Scroll() {
              Column() {
                // 沉浸：首子占位 = 栏体 106
                Column()
                  .width('100%')
                  .height(UiTokens.secondaryTopInset)
                WfProjectDetail({
                  ev: this.pickEv(),
                  view: this.view,
                  conn: this.conn,
                  isDark: this.isDark,
                  gridWide: false,
                  pageW: this.pageW,
                  onChanged: (): void => {
                    void this.load(true);
                  },
                  onOpenRoom: (roomId: string): void => {
                    this.openTaskRoom(roomId);
                  },
                  onCanvasHover: (inside: boolean): void => {
                    this.canvasHover = inside;
                  }
                })
              }
              .width('100%')
              .constraintSize({ minHeight: '100%' })
              // 顶部不留白（106 占位是首项）；底部只留手势条 inset（二级页不用 bottomInset）
              .padding({
                left: UiTokens.pageHMargin, right: UiTokens.pageHMargin,
                top: 0, bottom: UiTokens.secondaryEndInset
              })
            }
            .width('100%')
            .layoutWeight(1)
            .enableScrollInteraction(!this.canvasHover)
            .scrollBar(BarState.Auto)
            .align(Alignment.Top)
            .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
          }
        }
        .width(wideClampW(this.pageW))
        .height('100%')
        .backgroundColor($r('app.color.page_bg'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.page_bg'))
      .onAreaChange(this.onPageArea)
    }
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .customTransition((op: NavigationOperation, isEnter: boolean)
      : Array<NavDestinationTransition> | undefined => slideCoverTransition(op, isEnter,
        (v: string): void => { this.pageX = v; }))
    .translate({ x: this.pageX })
    .onBackPressed((): boolean => {
      return popSelfOnBack(this.stack);
    })
    .titleBar(this.titleBarOpts)
  }
}
