/*
 * AgentTeams 团队工作台 · 主界面（壳）
 * 底部 4 页签：主页 / 聊天 / 工作流 / 工作台（与 Web 前端 11 页签的 IA 重排 ——
 *   Web 的 workflow 升为底部页签，artifacts/team/knowledge/ops/models
 *   收进「工作台」模块格（selfcheck 无模块格——为账号页内对话框），
 *   通知收进标题栏右上铃铛）。
 * tab 图标 = 纯填充几何（home / message-circle / network / layout-grid），
 *   选中 = 主题色（accent/accentDark），未选中 = faint 灰（tab_faint，深浅色自适应）。
 * 通知不再是页签：HdsNavigation 标题栏右上 menu 铃铛（未读角标，99 封顶）与首页快捷入口
 *   均开通知中心页（notifycenter 路由：待决策区置顶 + inbox 流 + 四形态自适应 + 缓存兜底，
 *   见 pages/NotificationCenterPage.ets）；
 *   未读数 = 待审批请求 + 房间邀请（30s 轮询 + 连接变更即时刷新）。
 * 深链：聊天「工作流进行中」卡 → WF_OPEN_PROJECT_EVENT → 弹栈到根 + 切工作流页签 + 看板定位。
 * 分栏：横屏宽屏（≥BP_LG 且宽>高）四个页签恒 Split —— 左栏整条 HdsTabs，右栏详情/空态占位
 *   （splitPlaceholder 不进路由栈）；左栏 420vp 可拖（320–760）；竖屏/窄屏单栏（见 isSplit）。
 * 标题栏 = HdsNavigation FREE 模式 + 渐变模糊（GRADIENT_BLUR，配 ADAPTIVE 系统材质 = 沉浸光感）：
 *   enableScrollEffect=false（单状态，杜绝"上滑先变黑再回主题色"的插值过渡）、
 *   blurStrategy=ENABLE（ADAPTIVE 只在系统"精美"档生效模糊 → 上滑露未模糊内容）、
 *   maskExtraHeight=0（蒙层不外扩，渐隐在标题栏内完成，内容区不被压灰带）。
 * 标题栏选项 @State 备忘：仅 tab 切换 / 主题变化 / 角标变化时重建；bindToScrollable 只绑当前
 *   tab 的 Scroller（官方 FAQ faqs-arkui-1095：绑多个会让滚动模糊效果丢失）；四个页签均为根
 *   List 自管滚动（占位实盒走 ListItem，标题栏下方内容不被遮挡的既定口径）。
 * 根页不显示返回按钮（hideBackButton(true)）；系统返回键只处理路由栈（有二级页才消费）。
 */

import {
  DividerShowType,
  HdsNavigation,
  HdsNavigationTitleMode,
  HdsTabs,
  HdsTabsController,
  HdsNavigationTitleBarOptions,
  TitleBarContentOptions,
  ScrollEffectType,
  BlurStrategy,
  hdsMaterial,
  HdsNavigationBadgeIconOptions,
  HdsNavigationBadgeOptions
} from '@kit.UIDesignKit';
import { LengthMetrics, ComponentContent } from '@kit.ArkUI';
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, BP_LG, BP_2COL } from '../theme/Breakpoints';
import { HomePane } from '../components/HomePane';
import { ChatPane } from '../components/ChatPane';
import { WorkflowBoard } from '../components/WorkflowBoard';
import { WorkbenchPane } from '../components/WorkbenchPane';
import { splitPlaceholderPane } from '../components/SplitPlaceholder';
import {
  TAB_SWITCH_EVENT,
  CHAT_OPEN_ROOM_EVENT,
  WF_OPEN_PROJECT_EVENT,
  WORKER_DETAIL_EVENT,
  CONN_STORE_EVENT,
  INBOX_OPEN_EVENT,
  AT_NOTIFY_POPUP_EVENT,
  ChatRoomParam,
  WorkerDetailParam,
  WfProjectParam,
  StackOnlyParam,
  AtNotifyPopup,
  NotifyCenterParam,
  NOTIFYCENTER_OPEN_EVENT,
  NotifyCenterRequest,
  takeTabRequest,
  takeChatOpenRoom,
  takeWfOpenProject,
  takeWorkerDetail,
  takeNotifyPopup,
  takeNotifyCenterRequest,
  requestChatOpenRoomInline,
  requestChatRoom,
  requestInboxOpen
} from '../services/AppEvents';
import { AtConnection, connectionScopeKey, loadConnection } from '../services/ConnectionStore';
import { AtPoller } from '../services/AtPoller';
import { isLiveForeground } from '../services/AtLive';
import { drainColdWant } from '../services/AtNotify';
import {
  syncPendingSources, pendingTallyOf, getPendingItems, getPendingResolutions
} from '../services/AtPending';
import { NotifyCardDialog } from '../components/NotifyCard';
import { pushRoute, swapRoute, swapLayerRoute } from '../services/NavPush';
import { recallPage, LastPage } from '../services/LastPage';
import { t } from '../services/I18n';
import { hostContext } from '../services/HostContext';

// 图标 = 纯填充几何（fillColor 只换 fill；stroke 图标染色无效，见 home/bell 同款口径）
const TAB_ICONS: Resource[] = [
  $r('app.media.home'),
  $r('app.media.message_circle'),
  $r('app.media.network'),
  $r('app.media.layout_grid')
];

const TAB_LABELS: Resource[] = [
  $r('app.string.at_tab_home'),
  $r('app.string.at_tab_chat'),
  $r('app.string.at_tab_workflow'),
  $r('app.string.at_tab_workbench')
];

// tab 内容切换动画时长（HdsTabs.animationDuration）
const TABS_ANIM_MS: number = 240;
// 未读角标刷新节奏（与通知中心轮询同口径）
const UNREAD_POLL_MS: number = 30000;
// 分栏左栏宽度：平台默认 240vp 太窄（列表卡放不下标题+次行+菜单），取 420vp
const NAV_BAR_W: number = 420;

@Entry
@Component
struct Index {
  private stack: NavPathStack = new NavPathStack();
  private controller: HdsTabsController = new HdsTabsController();
  private scrollerHome: Scroller = new Scroller();
  private scrollerChat: Scroller = new Scroller();
  private scrollerWf: Scroller = new Scroller();
  private scrollerWorkbench: Scroller = new Scroller();
  @State currentIndex: number = 0;
  @State isDark: boolean = false;
  // 运行时深浅色写入在 EntryAbility.onConfigurationUpdate（struct 层同名方法不在 ArkUI
  // 生命周期内，死代码）；@Watch 初始订阅不触发，冷启动首帧靠 aboutToAppear 的 setOrCreate。
  @StorageLink('atColorMode') @Watch('onColorModeChanged')
  private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  private themeListener: ThemeListener | null = null;
  // 标题栏选项：必须是 @State —— 普通字段赋值不触发重渲染，.titleBar() 永不更新。
  // 仅 tab 切换 / 主题变化 / 角标变化时重建，滚动帧不重建（逐帧新对象重设会重置滚动效果）
  @State titleBarOpts: HdsNavigationTitleBarOptions = {};
  // 深链定位目标（聊天「工作流进行中」卡 → 工作流页签看板；看板消费一次）
  @State pendingWfHighlight: string = '';
  // 未读角标数（标题栏铃铛）
  @State unreadCount: number = 0;
  // 未读角标 30s 兜底轮询（AtPoller 化；CONN_STORE_EVENT 即时刷新不受影响）
  private unreadPoller: AtPoller | null = null;
  // 前台通知卡片：队列（至多 3 张，满则丢最旧）+ 当前显示标记；
  // 每张卡片一个 CustomDialogController（构造参数快照语义，每次 open 全新实例）
  private popupQueue: AtNotifyPopup[] = [];
  private popupShowing: boolean = false;
  private notifyCtl: CustomDialogController | null = null;
  // 当前连接作用域：变化时清掉旧账号未弹完的通知卡片（旧账号房间名不得弹给新账号）
  private connScope: string = '';
  private popupListener: Callback<emitter.EventData> = (): void => {
    const p: AtNotifyPopup | null = takeNotifyPopup();
    if (p !== null) {
      this.enqueuePopup(p);
    }
  };
  // 窗口宽 / 高（vp）：宽 → 通知半模态 ≥BP_LG 用居中形态、窄屏底部（各半模态统一口径）；
  // 高 → 与宽一起判定分栏（横屏宽屏才 Split）
  @State pageW: number = 0;
  @State pageH: number = 0;

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
    const h: number = typeof now.height === 'number' ? now.height as number : 0;
    if (h > 0 && Math.abs(h - this.pageH) > 0.5) {
      this.pageH = h;
    }
  };

  // 平板 / PC / 2in1 横屏宽屏走平台分栏：**四个页签都双栏**（左栏 = 整条 HdsTabs 含底部页签栏，
  // 右栏 = 该页详情 / 空态占位）。宽屏下 Navigation.mode 恒为 Split，切页签不再触发单双栏切换，
  // 平台那套"导航栏 420vp ⇄ 全宽"的形变与切页横滑不再叠加。每页详情仍走同一个 NavPathStack：
  // push 出的详情页在右栏渲染（平台行为），返回回列表。竖屏 / 手机 / 折叠态窄屏保持单栏。
  private isSplit(): boolean {
    return this.pageW >= BP_LG && this.pageW > this.pageH;
  }

  // 分栏右栏空态：平台 splitPlaceholder 指定占位内容（不进路由栈，不占返回，
  // 见 components/SplitPlaceholder.ets）
  private placeholder: ComponentContent<Object> =
    new ComponentContent(this.getUIContext(), wrapBuilder(splitPlaceholderPane));

  // 跨组件页签切换（requestTab 深链，如聊天页「未连接」卡跳首页）
  private tabSwitchListener: Callback<emitter.EventData> = (): void => {
    const i: number = takeTabRequest();
    if (i >= 0 && i <= 3) {
      this.currentIndex = i;
      this.controller.changeIndex(i);
      this.rebuildTitleBarOpts();
    }
  };
  // 深链直达房间（搜索页「定位到聊天」/ 房间卡深链：切聊天页签 + 压入房间页；
  // 宽屏非分栏改由聊天页右栏内联打开，不压二级页）
  private chatOpenRoomListener: Callback<emitter.EventData> = (): void => {
    const req = takeChatOpenRoom();
    if (req.roomId.length === 0) {
      return;
    }
    // 跨页签 = onAnimationStart 里会随换页签退栈（换页签=换一栏内容）→ 须让开切页帧再入栈，
    // 否则刚压进去的房间页会被同帧退掉（同页签内直接入栈）
    const sameTab: boolean = this.currentIndex === 1;
    if (!sameTab) {
      this.currentIndex = 1;
      this.controller.changeIndex(1);
      this.rebuildTitleBarOpts();
    }
    const open = (): void => {
      if (!this.isSplit() && this.pageW >= BP_2COL) {
        requestChatOpenRoomInline(req.roomId, req.eventId);
        return;
      }
      const p: ChatRoomParam = { stack: this.stack, roomId: req.roomId, jumpEventId: req.eventId };
      // 换窗语义同 ChatPane.openRoom：深链直达房间也走 swapRoute（右栏不叠页）
      swapRoute(this.stack, 'chatroom', p);
    };
    if (sameTab) {
      open();
    } else {
      setTimeout(open, TABS_ANIM_MS + 40);
    }
  };
  // 分栏下恢复该页签最后打开的二级页（聊天房间 / 工作流项目 / 工作台模块页）。
  // 只在分栏下做：单栏是整页推入式，「切回列表就该停在列表」。记忆由各入口在打开时写入
  // （services/LastPage，进程内 —— 口径是「打开过、点过才要记忆」，启动不恢复）。
  private restoreLastPage(tab: number): void {
    if (!this.isSplit()) {
      return;
    }
    const rec: LastPage | null = recallPage(tab);
    if (rec === null) {
      return;
    }
    if (rec.route === 'chatroom') {
      const p: ChatRoomParam = { stack: this.stack, roomId: rec.key, jumpEventId: '' };
      swapRoute(this.stack, 'chatroom', p);
    } else if (rec.route === 'wfproject') {
      const p: WfProjectParam = { stack: this.stack, runId: rec.key, view: rec.extra };
      swapRoute(this.stack, 'wfproject', p);
    } else {
      // 工作台模块页：路由名即页面名，参数只带导航栈
      const p: StackOnlyParam = { stack: this.stack };
      swapLayerRoute(this.stack, rec.route, p);
    }
  }

  // 深链工作流项目：弹栈到根 + 切工作流页签 + 看板定位该项目（看板消费一次）
  private wfOpenProjectListener: Callback<emitter.EventData> = (): void => {
    const runId: string = takeWfOpenProject();
    if (runId.length === 0) {
      return;
    }
    if (this.stack.size() > 0) {
      this.stack.clear();
    }
    this.pendingWfHighlight = runId;
    this.currentIndex = 2;
    this.controller.changeIndex(2);
    this.rebuildTitleBarOpts();
  };
  // 深链团队页 Worker 配置（消息行头像菜单）：弹栈到根 + 切工作台页签 + 压团队页（落页展开该 Worker）
  private workerDetailListener: Callback<emitter.EventData> = (): void => {
    const name: string = takeWorkerDetail();
    if (name.length === 0) {
      return;
    }
    const sameTab: boolean = this.currentIndex === 3;
    if (!sameTab) {
      if (this.stack.size() > 0) {
        this.stack.clear();
      }
      this.currentIndex = 3;
      this.controller.changeIndex(3);
      this.rebuildTitleBarOpts();
    }
    const open = (): void => {
      const p: WorkerDetailParam = { stack: this.stack, workerName: name };
      // team 属工作台 hub 家族（6 个模块页之一）：同层换窗，右栏只放一份
      swapLayerRoute(this.stack, 'team', p);
    };
    if (sameTab) {
      open();
    } else {
      // 让开切页帧（onAnimationStart 随换页签退栈），否则同帧被退掉
      setTimeout(open, TABS_ANIM_MS + 40);
    }
  };
  // 「连接存储被改写」（连接/断开/切换）→ 未读角标即时刷新
  private unreadConnListener: Callback<emitter.EventData> = (): void => {
    void this.refreshUnread();
  };
  // 通知中心打开请求（首页快捷入口 / 前台通知卡片无房间兜底；铃铛在 action 里直接开，不走事件）
  private inboxOpenListener: Callback<emitter.EventData> = (): void => {
    this.openNotifyCenter();
  };
  // 通知中心深链打开（系统通知 onNewWant 解析后由 AtNotify 发出：定位待决策项 + 预填答题表单）
  private notifyCenterOpenListener: Callback<emitter.EventData> = (): void => {
    const req: NotifyCenterRequest = takeNotifyCenterRequest();
    this.openNotifyCenter(req.focusTaskId, req.prefill);
  };

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    // 单一写入点：广播给全部消费端 @StorageLink('atColorMode')
    AppStorage.setOrCreate('atColorMode', ctx.config.colorMode);
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.applyTheme(snap);
    };
    ThemeManager.get().subscribe(this.themeListener);
    ThemeManager.get().load(ctx).then((): void => {
      // 启动同步：把上次持久化的控制台主色重新套用（网关无 /config/theme，源 = 本地同步主色）
      void ThemeManager.get().resyncStoredTheme(ctx);
      this.applyTheme(ThemeManager.get().snapshot());
    });
    emitter.on(TAB_SWITCH_EVENT, this.tabSwitchListener);
    emitter.on(CHAT_OPEN_ROOM_EVENT, this.chatOpenRoomListener);
    emitter.on(WF_OPEN_PROJECT_EVENT, this.wfOpenProjectListener);
    emitter.on(WORKER_DETAIL_EVENT, this.workerDetailListener);
    emitter.on(CONN_STORE_EVENT, this.unreadConnListener);
    emitter.on(INBOX_OPEN_EVENT, this.inboxOpenListener);
    emitter.on(NOTIFYCENTER_OPEN_EVENT, this.notifyCenterOpenListener);
    emitter.on(AT_NOTIFY_POPUP_EVENT, this.popupListener);
    // 冷启动通知深链：onCreate 暂存的 want 参数此刻（订阅就绪、页面框架落定后）消费
    void drainColdWant();
    this.unreadPoller = new AtPoller((): Promise<boolean> => {
      return this.refreshUnread();
    }, UNREAD_POLL_MS);
    this.unreadPoller.start();
    void this.refreshUnread();
    this.rebuildTitleBarOpts();
  }

  aboutToDisappear(): void {
    emitter.off(TAB_SWITCH_EVENT, this.tabSwitchListener);
    emitter.off(CHAT_OPEN_ROOM_EVENT, this.chatOpenRoomListener);
    emitter.off(WF_OPEN_PROJECT_EVENT, this.wfOpenProjectListener);
    emitter.off(WORKER_DETAIL_EVENT, this.workerDetailListener);
    emitter.off(CONN_STORE_EVENT, this.unreadConnListener);
    emitter.off(INBOX_OPEN_EVENT, this.inboxOpenListener);
    emitter.off(NOTIFYCENTER_OPEN_EVENT, this.notifyCenterOpenListener);
    emitter.off(AT_NOTIFY_POPUP_EVENT, this.popupListener);
    this.popupQueue = [];
    this.popupShowing = false;
    this.notifyCtl = null;
    if (this.unreadPoller !== null) {
      this.unreadPoller.stop();
      this.unreadPoller = null;
    }
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // atColorMode 写入（EntryAbility.onConfigurationUpdate）→ 同步本页 isDark
  //（标题栏磨砂底色 / tab 色 / 主按钮文字色等 JS 侧取色均走此标记）
  private onColorModeChanged(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  // 系统返回键：只有 @Entry 页面的 onBackPress 能接管（官方 FAQ faqs-arkui-531）。
  // 栈里还有二级页 → 退栈；栈空 → 返回 false 交系统退出。
  onBackPress(): boolean {
    if (this.stack.size() > 0) {
      this.stack.pop(true);
      return true;
    }
    return false;
  }

  // 主题色（深浅各取其一）：标题栏磨砂底色的统一取色口径
  private accentColor(): ResourceColor {
    return this.isDark ? this.theme.accentDark : this.theme.accent;
  }

  private applyTheme(snap: ThemeSnapshot): void {
    this.theme = snap;
    this.rebuildTitleBarOpts();
  }

  // 选中 = 主题色（浅 accent / 深 accentDark），未选中 = faint 灰
  private tabColor(index: number): ResourceColor {
    if (this.currentIndex === index) {
      return this.isDark ? this.theme.accentDark : this.theme.accent;
    }
    return $r('app.color.tab_faint');
  }

  // 未读角标：取数失败保留旧值（网络抖动不把角标抹成 0）
  private setUnreadCount(n: number): void {
    if (n !== this.unreadCount) {
      this.unreadCount = n;
      this.rebuildTitleBarOpts();
    }
  }

  // 打开通知中心页（notifycenter 路由，同目标判重：已在栈则弹回该页；
  // focusTaskId 非空 = 系统通知按钮深链定位待决策项；prefill 非空 = 快速回复预填答题表单）
  private openNotifyCenter(focusTaskId: string = '', prefill: string = ''): void {
    const p: NotifyCenterParam = { stack: this.stack, focusTaskId: focusTaskId, prefill: prefill };
    pushRoute(this.stack, 'notifycenter', p);
  }

  // 前台通知卡片入队（满 3 张丢最旧）；当前没有卡片在显示时立即取一张弹
  private enqueuePopup(p: AtNotifyPopup): void {
    if (this.popupQueue.length >= 3) {
      this.popupQueue.shift();
    }
    this.popupQueue.push(p);
    if (!this.popupShowing) {
      this.showNextPopup();
    }
  }

  private showNextPopup(): void {
    const p: AtNotifyPopup | undefined = this.popupQueue.shift();
    if (p === undefined) {
      this.popupShowing = false;
      return;
    }
    this.popupShowing = true;
    // 顶部对齐 + 下移 12vp（弹窗显示区自身避让状态栏安全区）；
    // 宽屏（分栏）限宽居中，窄屏近满宽
    const ctl = new CustomDialogController({
      builder: NotifyCardDialog({
        popup: p,
        isDark: this.isDark,
        onAction: (): void => this.handlePopupTap(p)
      }),
      alignment: DialogAlignment.Top,
      offset: { dx: 0, dy: 12 },
      cornerRadius: 28,
      width: this.pageW >= BP_LG ? 400 : '92%',
      // 通知不是问询：无遮罩、不拦截页面交互、点外部不关；键盘弹起也不避让顶栏
      isModal: false,
      autoCancel: false,
      keyboardAvoidMode: KeyboardAvoidMode.NONE,
      // 进出场动画时长归零，动效由卡片内容组件状态驱动补间（不挂 .transition）
      openAnimation: { duration: 0 },
      closeAnimation: { duration: 0 },
      // 卡片消失（自消失 / 点按跳转 / 返回键）→ 轮播下一张
      onDidDisappear: (): void => this.onPopupClosed()
    });
    this.notifyCtl = ctl;
    ctl.open();
  }

  // 卡片点击去向：有房间 → 开对应房间（复用既有深链：窄屏/分栏压二级页、宽屏非分栏右栏内联）；
  // 邀请 / 无房间 → 通知中心（邀请分区）
  private handlePopupTap(p: AtNotifyPopup): void {
    if (p.roomId.length > 0) {
      requestChatRoom(p.roomId);
    } else {
      requestInboxOpen();
    }
  }

  private onPopupClosed(): void {
    this.notifyCtl = null;
    this.popupShowing = false;
    // 退后台期间卡片被销毁的收尾路径：不在前台不续弹（回前台由新事件驱动）
    if (this.popupQueue.length > 0 && isLiveForeground()) {
      this.showNextPopup();
    }
  }

  // 返回值喂 AtPoller 退避：未配置连接跳过 true；连接读取失败 false（保留旧角标）
  private async refreshUnread(): Promise<boolean> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    try {
      const c: AtConnection | null = await loadConnection(ctx);
      const nextScope: string = connectionScopeKey(c);
      if (nextScope !== this.connScope) {
        this.connScope = nextScope;
        this.dismissAccountPopups();
        this.setUnreadCount(0);
      }
      if (c === null) {
        this.setUnreadCount(0);
        return true;
      }
      // 角标口径 = 三源待办池 tally.total（attention 决策/工作流中断/房间 @我，
      // 与通知中心待决策计数、系统通知 fresh 检测同一 tally 源）；
      // 邀请不再计入角标（入口 = 通知中心邀请分区）
      await syncPendingSources(c);
      const total: number = pendingTallyOf(getPendingItems(), getPendingResolutions()).total;
      this.setUnreadCount(total);
      return true;
    } catch (e) {
      // 保留旧角标值
      return false;
    }
  }

  // 账号/连接切换：关闭并清空旧账号待弹通知卡片队列
  private dismissAccountPopups(): void {
    this.popupQueue = [];
    const ctl: CustomDialogController | null = this.notifyCtl;
    this.notifyCtl = null;
    this.popupShowing = false;
    if (ctl !== null) {
      try {
        ctl.close();
      } catch (e) {
        // 卡片已自行消失/未打开：忽略
      }
    }
  }

  @Builder
  tabItem(index: number) {
    Column() {
      Image(TAB_ICONS[index])
        .width(24)
        .height(24)
        .fillColor(this.tabColor(index))
      Text(TAB_LABELS[index])
        .fontSize(UiTokens.fsChip)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.tabColor(index))
        .margin({ top: 2 })
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ top: 8, bottom: 14 })
  }

  // 当前 tab 的滚动控制器 —— bindToScrollable 只绑它（官方 faqs-arkui-1095 场景二）
  private currentScroller(): Scroller {
    if (this.currentIndex === 1) {
      return this.scrollerChat;
    }
    if (this.currentIndex === 2) {
      return this.scrollerWf;
    }
    if (this.currentIndex === 3) {
      return this.scrollerWorkbench;
    }
    return this.scrollerHome;
  }

  private titleBarContent(): TitleBarContentOptions {
    const content: TitleBarContentOptions = {
      title: {
        // 主页页签标题栏显示「AgentTeams 工作台」（页头大标题已移除、由标题栏承载）；
        // 其余页签显示页签名
        mainTitle: this.currentIndex === 0 ? $r('app.string.at_home_title') : TAB_LABELS[this.currentIndex]
      },
      // 标题栏分割线默认 AUTO 会沿内容区上下沿画极淡线（"外围方框"观感）——显式关掉
      divider: { showType: DividerShowType.OFF }
    };
    // 通知 = 标题栏右上铃铛（HdsNavigation menu，对齐常见 App 的铃铛位）：
    // 点击开通知中心页，角标 = 未读数（99 封顶）
    const bell: HdsNavigationBadgeIconOptions = {
      content: {
        icon: $r('app.media.bell'),
        label: t($r('app.string.at_tab_inbox')),
        action: (): void => {
          this.openNotifyCenter();
        }
      }
    };
    if (this.unreadCount > 0) {
      const badge: HdsNavigationBadgeOptions = { count: Math.min(99, this.unreadCount) };
      bell.badge = badge;
    }
    content.menu = { value: [bell] };
    return content;
  }

  private rebuildTitleBarOpts(): void {
    this.titleBarOpts = this.buildTitleBarOptions();
  }

  private buildTitleBarOptions(): HdsNavigationTitleBarOptions {
    return {
      padding: {
        start: LengthMetrics.vp(UiTokens.pageHMargin)
      },
      content: this.titleBarContent(),
      style: {
        // 沉浸式渐变模糊：enableScrollEffect=false → 只生效 originalStyle（单状态，
        // 滚动不插值，杜绝"先变暗再回主题色"）；GRADIENT_BLUR 直接生效模糊
        scrollEffectOpts: {
          enableScrollEffect: false,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        // ENABLE 恒生效（ADAPTIVE 只在系统"精美"档生效模糊）
        blurStrategy: BlurStrategy.ENABLE,
        // 标题/铃铛字色不显式指定：根页标题栏是系统材质（ADAPTIVE）渐变模糊栏，深色下
        // 材质会把底色压低到接近页面底色（QwenPaw 参照同款口径）——titleColorOn 按纯
        // accent 算的字色在大标题实际位置（渐变淡出端）对比度崩溃，平台自适应字色才对
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            // 蒙层外扩必须写在生效态（enableScrollEffect=false 时即 originalStyle）；
            // 归零后蒙层与标题栏同底，渐隐在标题栏内完成
            maskExtraHeight: 0.0,
            backgroundColor: this.accentColor()
          }
        },
        scrollEffectStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            backgroundColor: this.accentColor()
          }
        },
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.ADAPTIVE,
          materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    };
  }

  build() {
    HdsNavigation(this.stack) {
      HdsTabs({ controller: this.controller }) {
        TabContent() {
          // 页签内无外层 Scroll：pane 根 List 自管滚动（对齐工作流页签口径），
          // scroller 传入 pane，标题栏滚动联动（bindToScrollable）不变
          HomePane({
            stack: this.stack,
            active: this.currentIndex === 0,
            scroller: this.scrollerHome,
            inSplit: this.isSplit()
          })
        }
        .tabBar(this.tabItem(0))

        TabContent() {
          ChatPane({
            stack: this.stack,
            active: this.currentIndex === 1,
            scroller: this.scrollerChat,
            inSplit: this.isSplit()
          })
        }
        .tabBar(this.tabItem(1))

        TabContent() {
          // 页签内无外层 Scroll：pane 根 List 自管滚动（其余三个页签同款），
          // scrollerWf 传入 pane，标题栏滚动联动（bindToScrollable）不变
          WorkflowBoard({
            active: this.currentIndex === 2,
            highlightRunId: this.pendingWfHighlight,
            scroller: this.scrollerWf,
            stack: this.stack,
            inSplit: this.isSplit()
          })
        }
        .tabBar(this.tabItem(2))

        TabContent() {
          // 页签内无外层 Scroll：pane 根 List 自管滚动（对齐工作流页签口径），
          // scrollerWorkbench 传入 pane，标题栏滚动联动（bindToScrollable）不变
          WorkbenchPane({
            stack: this.stack,
            scroller: this.scrollerWorkbench,
            inSplit: this.isSplit()
          })
        }
        .tabBar(this.tabItem(3))
      }
      .barOverlap(true)
      // 只走点击切换（与 QwenPaw 鸿蒙版同口径：无拖动过程偏移回调，点切 = 动画严格同步）
      .scrollable(false)
      .animationDuration(TABS_ANIM_MS)
      .vertical(false)
      .barPosition(BarPosition.End)
      // 底部悬浮页签栏浮在内容之上，栏下区域属 Tabs 自身 → 铺页面底色 + 扩安全区到窗口四边
      .backgroundColor($r('app.color.page_bg'))
      .expandSafeArea([SafeAreaType.SYSTEM],
        [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
      // 切页落定当前页（onAnimationStart = 切换动画开始时，见官方 faqs-arkui-568）
      .onAnimationStart((from: number, to: number) => {
        this.currentIndex = to;
        // 换页签 = 换一栏内容：右栏不能留着上一个页签的详情页（分栏下会被当成「当前页的详情」，
        // 出现跨页签串页、返回链路错），故与切页同帧退栈；NavPathStack 连续多次操作只渲染最终态，
        // 详情页顺势滑出。参照 App Index.enterTab 同口径。
        if (to !== from && this.stack.size() > 0) {
          for (let i = this.stack.size(); i > 0; i--) {
            this.stack.pop(true);
          }
        }
        // 退栈之后：按该页签的记忆把上次点进去的二级页放回右栏
        // （顺序不能反 —— 先恢复会被上面的退栈弹掉）
        if (to !== from) {
          this.restoreLastPage(to);
        }
        this.rebuildTitleBarOpts();
      })
      .onChange((index: number) => {
        // 安全网：控制器 changeIndex 等路径下与 onAnimationStart 不同步时补一次
        if (index !== this.currentIndex) {
          this.currentIndex = index;
          this.rebuildTitleBarOpts();
        }
      })
      .barFloatingStyle({
        barBottomMargin: 28,
        // 手指跟随光 = 主题色 tint（深浅各取其一）
        lightColor: this.isDark ? this.theme.fingerGlowDark : this.theme.fingerGlow,
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.ADAPTIVE,
          materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
        }
      })
    }
    // 横屏宽屏（lg 档）走平台分栏：左栏 = 整条 HdsTabs（含底部页签栏），右栏 = 详情 / 空态占位；
    // 窄屏 / 竖屏保持 Stack（isSplit 口径见上）。
    .mode(this.isSplit() ? NavigationMode.Split : NavigationMode.Stack)
    // 单双栏切换动画保持平台默认开启：旋转 / 折叠形变由平台做连续过渡，关掉会一帧硬跳位
    .enableModeChangeAnimation(true)
    // 分栏右栏空态内容：官方 splitPlaceholder —— 占位内容不进路由栈（详见 components/SplitPlaceholder.ets）
    .splitPlaceholder(this.placeholder)
    // 左栏宽度：官方默认 240vp 太窄 → 420vp；放开分隔条拖拽，由使用者拖到合适宽度
    .navBarWidth(NAV_BAR_W)
    .enableDragBar(true)
    .navBarWidthRange({ minWidth: 320, maxWidth: 760 })
    .backgroundColor($r('app.color.page_bg'))
    .onAreaChange(this.onPageArea)
    .expandSafeArea([SafeAreaType.SYSTEM],
      [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
    // 选项走备忘录：滚动帧 build() 重跑不重设 → 滚动效果不被逐帧重置
    .titleBar(this.titleBarOpts)
    // FREE：上滚时大标题缩小至 MINI（不消失）
    .titleMode(HdsNavigationTitleMode.FREE)
    // 只绑当前 tab 的 Scroller（官方 faqs-arkui-1095：绑多个滚动模糊丢失）；
    // 四个页签均为根 List 自管滚动
    .bindToScrollable([this.currentScroller()])
    .hideBackButton(true)
    // 通知中心独立页（notifycenter 路由，铃铛 / 首页入口 / 系统通知深链统一入口 openNotifyCenter）
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    // 根因解：SDK 默认 true = bindContentCover 显隐联动 HdsNavigation show/hide，
    // 模态显隐会触发 HdsNavDestination 内层子树重建 → 内层 bind* 指令销毁 → 半模态全灭。
    // 断掉联动；不改变半模态本身功能（RoomDetailPage 上移 4 绑定为防御层，叠加不冲突）
    .enableVisibilityLifecycleWithContentCover(false)
  }
}
