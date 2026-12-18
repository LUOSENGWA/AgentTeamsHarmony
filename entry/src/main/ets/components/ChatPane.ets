/*
 * 聊天页签（房间列表）—— 对齐 Web 聊天列表（RoomList 段）：
 *   - 数据源 = AtLive 缓存（/teams/sync 落定的 rooms / invites）；
 *   - 30s 轮询（激活门控）+ SSE room_list_update（ATLIVE_ROOMS_EVENT）即时刷新；
 *   - 筛选（全部/团队群/私聊，私聊 = memberCount<=2 的 1:1 房间）与排序（时间/名称，本地持久化）；
 *   - 分区：邀请 → @提及（unreadHighlight>0）→ 收藏（星键，本地持久化）→ 主列表
 *     （置顶分区均从主列表摘出避免重复，Web TeamOverview 同构）；
 *   - 行 ⋯ 菜单（bindMenu）：退出房间 / 退出并删除（AlertDialog 二次确认）；
 *   - 行点击 → 打开房间页（pushRoute 'chatroom'）。
 * 面板本身是 Column（Index 的聊天页签用 Scroll 承载，滚动由根页统一）。
 * 视图拆分：列表/分区/顶栏/长按菜单/宽屏双栏/行渲染/纯派生
 * → components/chatpane/，本壳保留数据/切换类动作 + 宽窄分支骨架与接线。
 */

import { emitter } from '@kit.BasicServicesKit';
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import {
  CONN_STORE_EVENT, ATLIVE_ROOMS_EVENT, CHAT_OPEN_ROOM_INLINE_EVENT, ATWORKER_SESSION_EVENT,
  takeChatOpenRoomInline,
  ChatRoomParam, StackOnlyParam, ChatRoomRequest, RoomDetailParam
} from '../services/AppEvents';
import { t } from '../services/I18n';
import { AtConnection, connectionScopeKey, loadConnectionSafe } from '../services/ConnectionStore';
import { AtPoller } from '../services/AtPoller';
import { pushRoute, swapRoute } from '../services/NavPush';
import { rememberPage } from '../services/LastPage';
import {
  TeamRoom, InviteRoom, WorkflowEvent, RoomPreview,
  refreshWorkflowEvents, buildRoomProjectNames
} from '../services/AtData';
import { acceptInvite, rejectInvite, markAllRoomsRead, setRoomMuted } from '../services/AtChat';
import { WorkerSessionStates, getStates } from '../services/AtWorkerSession';
import {
  getRooms as liveRooms, getInvites as liveInvites, refreshRooms, getUserId, getStorageAcct, clearRoomPreview
} from '../services/AtLive';
import { roomClearMessages } from '../services/db/AtCacheStore';
import { isRoomMuted } from '../services/local/SyncEngine';
import {
  loadFavorites, saveFavorites, loadPinned, savePinned, loadRoomSort, saveRoomSort
} from '../services/AtUiPrefs';
import {
  getChatLayoutMode, setChatLayoutMode,
  CHAT_LAYOUT_AUTO, CHAT_LAYOUT_ON, CHAT_LAYOUT_OFF
} from '../services/AtRoomPrefs';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { areaHeightOf } from '../theme/Breakpoints';
import { ChatPaneRoomList, DmRoleChip, MemberStackItem } from './chatpane/ChatPaneRoomList';
import { ChatPaneRoomHeader, clampChatSplitW } from './chatpane/ChatPaneRoomHeader';
import { ChatPaneDerive } from './chatpane/ChatPaneDerive';

// 轮询节奏（与通知中心同口径）
const CHAT_POLL_MS: number = 30000;

// 宽屏双栏自动判定阈值（vp）：插件 16.x「分屏视图」600px 语义 1:1 换算
// （vp 与 CSS px 同为密度无关逻辑像素）。长宽比优先：横窗（宽 > 高）且
// 宽 ≥ 600 才并排，竖窗一律单栏——纯宽度判定会把窄高窗口误判成横屏
// （插件 12.16 修复项），故替换原「宽度 ≥BP_2COL」判据；BP_2COL 仍服务
// 其余两列布局（看板/工件树等），本壳不再消费。
// 导出供自检页「聊天布局诊断」卡引用同一阈值（诊断行展示 + 同口径判定，
// 禁止第二份 600 硬编码）。
export const CHAT_WIDE_MIN_W: number = 600;

@Component
export struct ChatPane {
  stack: NavPathStack = new NavPathStack();
  // 滚动器由 Index 传入：pane 根 List 自管滚动，标题栏滚动联动绑定同一 Scroller
  scroller: Scroller = new Scroller();
  // 本页签是否激活（Index 按 currentIndex 传入；非激活时停轮询）
  @Prop @Watch('onActiveChange') active: boolean = true;
  @State conn: AtConnection | null = null;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  // 大屏（平板/PC）内容列限宽居中（Breakpoints 缩进布局）
  @State @Watch('onPageSizeChange') pageW: number = 0;
  // 页高（根节点 onAreaChange 测量；长宽比优先判定与 pageW 成对使用）
  @State @Watch('onPageSizeChange') pageH: number = 0;
  // 宽屏双栏（Web WorkbenchPage isWideLayout 同构：左列表 + 拖柄 + 右内联房间；
  // 仅非分栏时启用——分栏下根页已是两栏；auto 态按长宽比判定，三态覆盖见 chatWide）
  inSplit: boolean = false;
  // 聊天布局三态（AtRoomPrefs chat_layout_mode：auto 自动 / on 强制并排 / off 强制单栏）
  @State chatLayoutMode: string = CHAT_LAYOUT_AUTO;
  @State chatSplitW: number = 300;
  @State activeRoomId: string = '';
  private inlineRoomListener: Callback<emitter.EventData> = (): void => {
    const req: ChatRoomRequest = takeChatOpenRoomInline();
    if (req.roomId.length > 0) {
      this.activeRoomId = req.roomId;
    }
  };
  @State rooms: TeamRoom[] = [];
  @State invites: InviteRoom[] = [];
  // 筛选：0 全部 / 1 团队群 / 2 私聊
  @State filter: number = 0;
  // 排序：true 按时间 / false 按名称
  @State sortByTime: boolean = true;
  @State allReadBusy: boolean = false;
  @State inviteBusy: string = '';
  // Worker 会话灯快照（AtWorkerSession 派生广播；群行 running 判定 + DM 行三态灯）
  @State sessionStates: WorkerSessionStates = getStates();
  // 工作流事件快照（15s TTL 共享缓存；群卡项目名行数据源）
  @State wfEvents: WorkflowEvent[] = [];
  // roomId → 项目名列表（rooms × wfEvents 派生；Web roomProjectNames 同口径）
  @State projectNames: Record<string, string[]> = {};
  // 展开成员 chips 的群房（roomId 列表；Web membersOpen 同语义，默认收起）
  @State membersOpenRooms: string[] = [];
  // 私聊角色筛选（Web dmRole 同口径：'all'=扁平；桶消失自动回 all）
  @State dmRole: string = 'all';
  // 收藏房间（roomId 列表；客户端本地偏好，Web FAV_KEY 同语义，主列表剔除）
  @State favorites: string[] = [];
  // 置顶房间（roomId 列表；客户端本地偏好，优先级高于收藏，主列表剔除）
  @State pinned: string[] = [];
  // 当前连接作用域（账号 + 控制器地址）：变化即清空列表/偏好并重载本账号偏好
  private prefScope: string = '';
  // 数据代际号：切账号/切控制器递增；旧代际迟到响应（工作流事件等）不得回写
  private dataGen: number = 0;
  // 聊天列表 30s 兜底轮询（AtPoller 化；SSE 主路 AtLive 不受影响）
  private poller: AtPoller | null = null;
  private themeListener: ThemeListener | null = null;
  private connListener: Callback<emitter.EventData> = (): void => {
    void this.refreshConnection();
  };
  private roomsListener: Callback<emitter.EventData> = (): void => {
    this.syncRooms();
  };
  private sessionListener: Callback<emitter.EventData> = (): void => {
    this.sessionStates = getStates();
  };

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.isDark = isDarkMode(ctx);
    ThemeManager.get().load(ctx);
    this.theme = ThemeManager.get().snapshot();
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.theme = snap;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    emitter.on(CONN_STORE_EVENT, this.connListener);
    emitter.on(ATLIVE_ROOMS_EVENT, this.roomsListener);
    emitter.on(CHAT_OPEN_ROOM_INLINE_EVENT, this.inlineRoomListener);
    emitter.on(ATWORKER_SESSION_EVENT, this.sessionListener);
    // 补消费：请求发出时本页尚未构建（pending 仍在 AppEvents 模块变量里）
    const pending: ChatRoomRequest = takeChatOpenRoomInline();
    if (pending.roomId.length > 0) {
      this.activeRoomId = pending.roomId;
    }
    void this.refreshConnection();
    void this.loadUiPrefs();
  }

  // 恢复收藏 / 置顶 / 排序偏好（客户端本地，Web localStorage 同语义）
  private async loadUiPrefs(): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.favorites = await loadFavorites(ctx);
    this.pinned = await loadPinned(ctx);
    this.sortByTime = await loadRoomSort(ctx);
    // 聊天布局三态：读一次；落定后跑一次翻转收敛（首帧按 auto 默认渲染，
    // 持久态为 on/off 时把栈顶钻取房间 / 内联房间迁到对应形态）
    this.chatLayoutMode = await getChatLayoutMode(ctx);
    this.applyLayoutFlip();
  }

  aboutToDisappear(): void {
    emitter.off(CONN_STORE_EVENT, this.connListener);
    emitter.off(ATLIVE_ROOMS_EVENT, this.roomsListener);
    emitter.off(CHAT_OPEN_ROOM_INLINE_EVENT, this.inlineRoomListener);
    emitter.off(ATWORKER_SESSION_EVENT, this.sessionListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
    this.stopPoller();
  }

  onActiveChange(): void {
    if (this.active && this.conn !== null) {
      this.startPoller();
      this.syncRooms();
    } else {
      this.stopPoller();
    }
  }

  // ==================== 数据 ====================

  private async refreshConnection(): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    const nextScope: string = connectionScopeKey(this.conn);
    const scopeChanged: boolean = nextScope !== this.prefScope;
    this.prefScope = nextScope;
    this.stopPoller();
    if (this.conn === null) {
      this.dataGen++;
      this.rooms = [];
      this.invites = [];
      this.activeRoomId = '';
      this.wfEvents = [];
      this.projectNames = {};
      this.membersOpenRooms = [];
      this.favorites = [];
      this.pinned = [];
      return;
    }
    if (scopeChanged) {
      this.dataGen++;
      // 切账号/切控制器：先清空列表与账号级展示态（加载期空态；失败不回落旧账号）
      this.rooms = [];
      this.invites = [];
      this.activeRoomId = '';
      this.wfEvents = [];
      this.projectNames = {};
      this.membersOpenRooms = [];
      this.favorites = [];
      this.pinned = [];
      this.filter = 0;
      this.dmRole = 'all';
      // 偏好按账号键读：重载收藏/置顶/排序，避免把 A 的收藏房间/计数带入 B
      void this.loadUiPrefs();
    }
    this.syncRooms();
    this.startPoller();
    void this.loadWfEvents(false);
  }

  private syncRooms(): void {
    this.rooms = liveRooms();
    this.invites = liveInvites();
    this.projectNames = buildRoomProjectNames(this.rooms, this.wfEvents);
  }

  // 工作流事件（15s TTL 共享缓存；TTL 内重复调用直接复用引用）
  // 返回值喂 AtPoller 退避：守卫跳过 true；拉取失败 false（保旧 wfEvents）
  private async loadWfEvents(force: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return true;
    }
    const gen: number = this.dataGen;
    try {
      const evs: WorkflowEvent[] = await refreshWorkflowEvents(c, force);
      if (gen !== this.dataGen) {
        return true;
      }
      this.wfEvents = evs;
      this.projectNames = buildRoomProjectNames(this.rooms, this.wfEvents);
      return true;
    } catch (e) {
      // 轮询失败静默：SSE 主通道兜底（失败计数由 poller 退避承担）
      return false;
    }
  }

  // 轮询单拍：SSE 层重同步 + 本地缓存装配 + 工作流事件（返回值喂 AtPoller 退避）
  private async pollTick(): Promise<boolean> {
    void refreshRooms();
    this.syncRooms();
    return this.loadWfEvents(false);
  }

  private startPoller(): void {
    this.stopPoller();
    this.poller = new AtPoller((): Promise<boolean> => {
      return this.pollTick();
    }, CHAT_POLL_MS);
    this.poller.start();
  }

  private stopPoller(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  // ==================== 派生（纯计算在 ChatPaneDerive；壳只留状态切换） ====================

  // 派生快照缓存（性能）：上次同步进快照的输入引用 + 快照实例。
  // 一次 build 里 mainRooms/pinnedRoomsForFilter/mentionRooms/favRoomsForFilter/dmRoleChips/
  // 计数会被各调用一次，而每个房间行的回调（projectNamesOf/roomPreview/memberStackItems/
  // memberMore/groupRunning/dmSessionState…）还会反复调 derive()：原实现每次 new 一个
  // ChatPaneDerive 并重算过滤/排序（行数 × 每行十余次）。改为同一组输入复用同一快照实例
  // （输入任一项换引用即重建并作废内部派生缓存），行回调 O(1) 命中。
  // 附带收益（期望/实测、非正确性前提）：输入数组引用稳定时，父组件重渲把同引用数组传给
  // 子组件 @Prop 可少做一次深拷贝（官方 arkts-prop 只声明 @Prop 深拷贝/数据源变更新，未承诺
  // 同引用跳过；具体是否跳过属框架实现细节，不依赖它保证正确性）。
  // 正确性由本方法的输入引用比较 + d.invalidateDerived() 全量作废内部缓存保证：输入任一
  // 换引用（rooms/favorites/pinned/filter/sortByTime/dmRole/sessionStates/projectNames）即重建。
  private deriveCache: ChatPaneDerive = new ChatPaneDerive();
  private deriveRooms: TeamRoom[] | null = null;
  private deriveFavorites: string[] | null = null;
  private derivePinned: string[] | null = null;
  private deriveFilter: number = -1;
  private deriveSort: boolean = false;
  private deriveDmRole: string = '';
  private deriveSession: WorkerSessionStates | null = null;
  private deriveProjects: Record<string, string[]> | null = null;

  // 派生快照工厂（build 与行级回调调用时取当前 state 快照；纯计算体见 ChatPaneDerive）
  private derive(): ChatPaneDerive {
    const d: ChatPaneDerive = this.deriveCache;
    if (this.deriveRooms === this.rooms && this.deriveFavorites === this.favorites &&
      this.derivePinned === this.pinned && this.deriveFilter === this.filter &&
      this.deriveSort === this.sortByTime && this.deriveDmRole === this.dmRole &&
      this.deriveSession === this.sessionStates && this.deriveProjects === this.projectNames) {
      return d;
    }
    d.rooms = this.rooms;
    d.favorites = this.favorites;
    d.pinned = this.pinned;
    d.filter = this.filter;
    d.sortByTime = this.sortByTime;
    d.dmRole = this.dmRole;
    d.sessionStates = this.sessionStates;
    d.projectNames = this.projectNames;
    d.invalidateDerived();
    this.deriveRooms = this.rooms;
    this.deriveFavorites = this.favorites;
    this.derivePinned = this.pinned;
    this.deriveFilter = this.filter;
    this.deriveSort = this.sortByTime;
    this.deriveDmRole = this.dmRole;
    this.deriveSession = this.sessionStates;
    this.deriveProjects = this.projectNames;
    return d;
  }

  // build() 数据 prop 透传（build 顶层不允许局部声明，逐值经方法求值——
  // 每次渲染现构 ChatPaneDerive 读当前 state，与原壳内直接派生同语义）
  private mainRooms(): TeamRoom[] {
    return this.derive().mainRooms();
  }

  private pinnedRoomsForFilter(): TeamRoom[] {
    return this.derive().pinnedRoomsForFilter();
  }

  private mentionRooms(): TeamRoom[] {
    return this.derive().mentionRooms();
  }

  private favRoomsForFilter(): TeamRoom[] {
    return this.derive().favRoomsForFilter();
  }

  private hasRoleMapping(): boolean {
    return this.derive().hasRoleMapping();
  }

  private dmRoleChips(): DmRoleChip[] {
    return this.derive().dmRoleChips();
  }

  private totalUnread(): number {
    return this.derive().totalUnread();
  }

  private groupCount(): number {
    return this.derive().groupCount();
  }

  private dmCount(): number {
    return this.derive().dmCount();
  }

  // 收藏切换（Web toggleFavorite：插入/移除 + 本地持久化）
  private toggleFavorite(roomId: string): void {
    const cur: string[] = this.favorites;
    const next: string[] = [];
    for (const id of cur) {
      if (id !== roomId) {
        next.push(id);
      }
    }
    if (cur.indexOf(roomId) < 0) {
      next.push(roomId);
    }
    this.favorites = next;
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    void saveFavorites(ctx, next);
  }

  // 置顶切换（同收藏模式：插入/移除 + 本地持久化）
  private togglePinned(roomId: string): void {
    const cur: string[] = this.pinned;
    const next: string[] = [];
    for (const id of cur) {
      if (id !== roomId) {
        next.push(id);
      }
    }
    if (cur.indexOf(roomId) < 0) {
      next.push(roomId);
    }
    this.pinned = next;
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    void savePinned(ctx, next);
  }

  private toggleMembersOpen(roomId: string): void {
    const idx: number = this.membersOpenRooms.indexOf(roomId);
    if (idx >= 0) {
      this.membersOpenRooms.splice(idx, 1);
    } else {
      this.membersOpenRooms.push(roomId);
    }
  }

  // ==================== 动作 ====================

  private openRoom(roomId: string): void {
    if (this.chatWide()) {
      this.activeRoomId = roomId;
      return;
    }
    const param: ChatRoomParam = { stack: this.stack, roomId: roomId, jumpEventId: '' };
    // 分栏下切走页签再切回来要能放回这个房间（services/LastPage）
    rememberPage(1, 'chatroom', roomId);
    // 换窗语义（对齐参照 App 聊天详情）：新房间先覆盖进来、转场结束后删旧房间页——
    // 分栏右栏不叠页、返回直接回空态；单栏下同名家族也只保留一份。
    swapRoute(this.stack, 'chatroom', param);
  }

  // 宽屏双栏判定：分栏下恒单栏；三态覆盖优先（on=强制并排 / off=强制单栏），
  // auto = 长宽比优先自动判定（横窗 宽>高 且 宽≥CHAT_WIDE_MIN_W）
  private chatWide(): boolean {
    if (this.inSplit) {
      return false;
    }
    if (this.chatLayoutMode === CHAT_LAYOUT_ON) {
      return true;
    }
    if (this.chatLayoutMode === CHAT_LAYOUT_OFF) {
      return false;
    }
    return this.pageW > this.pageH && this.pageW >= CHAT_WIDE_MIN_W;
  }

  // 宽↔窄翻转（旋转 / 窗口缩放 / 布局三态变化）：栈顶钻取房间收进右栏 / 内联房间重新压二级页
  onPageSizeChange(): void {
    this.applyLayoutFlip();
  }

  // 翻转收敛：进宽屏先钳左列宽（右栏保底 SPLIT_RIGHT_MIN_W，强制态下限 120），
  // 再把栈顶钻取房间收进右栏 / 退窄屏把内联房间压回二级页
  private applyLayoutFlip(): void {
    if (this.chatWide()) {
      // 未测量（pageW=0）不钳：避免首帧把左列提前钉到强制态下限
      if (this.pageW > 0) {
        this.chatSplitW = clampChatSplitW(this.chatSplitW, this.pageW, this.chatLayoutMode === CHAT_LAYOUT_ON);
      }
      const names: string[] = this.stack.getAllPathName();
      if (names.length > 0 && names[names.length - 1] === 'chatroom') {
        const id: string = this.topChatRoomId();
        if (id.length > 0) {
          this.stack.pop();
          this.activeRoomId = id;
        }
      }
    } else if (this.activeRoomId.length > 0) {
      const id: string = this.activeRoomId;
      this.activeRoomId = '';
      this.openRoom(id);
    }
  }

  // 聊天布局三态循环（行菜单点按）：自动 → 并排 → 单栏 → 自动；
  // 壳内即时生效 + 持久化（写失败仅 hilog warn，下轮重读回落 auto 不阻塞）
  cycleLayoutMode(): void {
    let next: string;
    if (this.chatLayoutMode === CHAT_LAYOUT_AUTO) {
      next = CHAT_LAYOUT_ON;
    } else if (this.chatLayoutMode === CHAT_LAYOUT_ON) {
      next = CHAT_LAYOUT_OFF;
    } else {
      next = CHAT_LAYOUT_AUTO;
    }
    this.chatLayoutMode = next;
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    void setChatLayoutMode(ctx, next);
    this.applyLayoutFlip();
  }

  private topChatRoomId(): string {
    try {
      const raw: Object | undefined = this.stack.getParamByIndex(this.stack.size() - 1) as Object | undefined;
      if (raw === undefined) {
        return '';
      }
      const rec: Record<string, Object> = raw as Record<string, Object>;
      const rid: Object | undefined = rec['roomId'];
      return typeof rid === 'string' ? rid as string : '';
    } catch (e) {
      return '';
    }
  }

  private async markAll(): Promise<void> {
    if (this.allReadBusy) {
      return;
    }
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const ids: string[] = [];
    for (const r of this.rooms) {
      if (r.unread > 0 || r.unreadHighlight > 0) {
        ids.push(r.roomId);
      }
    }
    if (ids.length === 0) {
      return;
    }
    this.allReadBusy = true;
    try {
      const res = await markAllRoomsRead(c, ids);
      if (res !== null && res.ok) {
        this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_mark_all_done')) });
      }
      void refreshRooms(true);
      this.syncRooms();
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_mark_all_failed')) });
    }
    this.allReadBusy = false;
  }

  private async acceptInv(item: InviteRoom): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.inviteBusy.length > 0) {
      return;
    }
    this.inviteBusy = item.roomId;
    try {
      await acceptInvite(c, item.roomId);
      void refreshRooms(true);
      this.syncRooms();
      this.openRoom(item.roomId);
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_action_failed')) });
    }
    this.inviteBusy = '';
  }

  private confirmReject(item: InviteRoom): void {
    this.getUIContext().showAlertDialog({
      title: t($r('app.string.at_chat_reject')),
      message: `${item.name}\n${t($r('app.string.at_chat_leave_detail'))}`,
      autoCancel: true,
      primaryButton: {
        value: t($r('app.string.common_confirm')),
        action: (): void => {
          void this.doReject(item);
        }
      },
      secondaryButton: {
        value: t($r('app.string.common_cancel')),
        action: (): void => {}
      }
    });
  }

  private async doReject(item: InviteRoom): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.inviteBusy = item.roomId;
    try {
      await rejectInvite(c, item.roomId);
      void refreshRooms(true);
      this.syncRooms();
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_action_failed')) });
    }
    this.inviteBusy = '';
  }

  // ⋮ / 长按「详情」统一入口 → 房间详情页（roomdetail 二级页；房间操作全部页内承载）。
  // 以 roomId 入参：宽屏 ⋮ 传当前激活房、列表长按传被按房，同一入口同一语义。
  // pushRoute 按 (name, 参) 去重，重复点详情不叠页。
  private openRoomDetailFor(roomId: string): void {
    const st: NavPathStack | null = this.stack;
    if (st === null || roomId.length === 0) {
      return;
    }
    const p: RoomDetailParam = { stack: st, roomId: roomId };
    pushRoute(st, 'roomdetail', p);
  }

  // 长按「置顶」→ 壳内置顶切换（客户端本地偏好，同 Web）
  private lpActPin(roomId: string): void {
    this.togglePinned(roomId);
  }

  // 长按「收藏」→ 壳内收藏切换
  private lpActFav(roomId: string): void {
    this.toggleFavorite(roomId);
  }

  private async lpActMute(roomId: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      await setRoomMuted(c, roomId, getUserId(), !isRoomMuted(roomId));
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_action_failed')) });
    }
  }

  // 长按「详情」= 打开房间详情页（与 ⋮ 同一入口），不再误入房
  private lpActDetail(roomId: string): void {
    this.openRoomDetailFor(roomId);
  }

  // 清除聊天记录：二次确认 → DB 清（roomClearMessages）；acct 空则失败提示
  private lpActClear(roomId: string): void {
    this.getUIContext().showAlertDialog({
      title: t($r('app.string.at_chat_menu_clear')),
      message: t($r('app.string.at_chat_menu_clear_confirm')),
      autoCancel: true,
      primaryButton: {
        value: t($r('app.string.common_confirm')),
        action: (): void => {
          void this.doClearChat(roomId);
        }
      },
      secondaryButton: {
        value: t($r('app.string.common_cancel')),
        action: (): void => {}
      }
    });
  }

  private async doClearChat(roomId: string): Promise<void> {
    const acct: string = getStorageAcct();
    if (acct.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_action_failed')) });
      return;
    }
    // DB 清 + 列表行内存预览即时归零（clearRoomPreview 与 roomClearMessages 同语义：
    // 预览三字段清零、未读保留），免等下一轮 sync
    void roomClearMessages(acct, roomId);
    clearRoomPreview(roomId);
    this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_menu_clear_done')) });
  }

  // ==================== 视图 ====================

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.chatWide()) {
        ChatPaneRoomHeader({
          chatSplitW: this.chatSplitW,
          scroller: this.scroller,
          stack: this.stack,
          activeRoomId: this.activeRoomId,
          pageW: this.pageW,
          forceWide: this.chatLayoutMode === CHAT_LAYOUT_ON,
          layoutMode: this.chatLayoutMode,
          isDark: this.isDark,
          accent: this.theme.accent,
          accentDark: this.theme.accentDark,
          connNull: this.conn === null,
          invites: this.invites,
          inviteBusy: this.inviteBusy,
          mainList: this.mainRooms(),
          pinnedList: this.pinnedRoomsForFilter(),
          mentionList: this.mentionRooms(),
          favList: this.favRoomsForFilter(),
          filter: this.filter,
          dmRole: this.dmRole,
          hasRoleMap: this.hasRoleMapping(),
          roleChips: this.dmRoleChips(),
          favorites: this.favorites,
          pinned: this.pinned,
          membersOpenRooms: this.membersOpenRooms,
          totalUnread: this.totalUnread(),
          groupCountN: this.groupCount(),
          dmCountN: this.dmCount(),
          roomsCount: this.rooms.length,
          allReadBusy: this.allReadBusy,
          sortByTime: this.sortByTime,
          onMenuDetail: (): void => this.openRoomDetailFor(this.activeRoomId),
          onOpenRoom: (id: string): void => this.openRoom(id),
          onToggleFav: (id: string): void => this.toggleFavorite(id),
          onToggleMembers: (id: string): void => this.toggleMembersOpen(id),
          onLpPin: (id: string): void => this.lpActPin(id),
          onLpFav: (id: string): void => this.lpActFav(id),
          onLpMute: (id: string): void => { void this.lpActMute(id); },
          onLpDetail: (id: string): void => this.lpActDetail(id),
          onLpClear: (id: string): void => this.lpActClear(id),
          onLayoutMode: (): void => { this.cycleLayoutMode(); },
          onInvAccept: (inv: InviteRoom): void => { void this.acceptInv(inv); },
          onInvReject: (inv: InviteRoom): void => this.confirmReject(inv),
          onDmRole: (key: string): void => { this.dmRole = key; },
          onMarkAll: (): void => { void this.markAll(); },
          onRefresh: (): void => { void refreshRooms(true); this.syncRooms(); void this.loadWfEvents(true); },
          onSearch: (): void => { const param: StackOnlyParam = { stack: this.stack }; pushRoute(this.stack, 'chatsearch', param); },
          onFilterSet: (f: number): void => { this.filter = f; if (f !== 2) { this.dmRole = 'all'; } },
          onSortSet: (byTime: boolean): void => {
            this.sortByTime = byTime;
            const ctx: common.UIAbilityContext =
              this.getUIContext().getHostContext() as common.UIAbilityContext;
            void saveRoomSort(ctx, byTime);
          },
          onPullRefresh: (): void => { void this.loadWfEvents(true); },
          onMeasureW: (w: number): void => { this.pageW = w; },
          onIsDmRoom: (r: TeamRoom): boolean => this.derive().isDmRoom(r),
          onGroupRunning: (r: TeamRoom): boolean => this.derive().groupRunning(r),
          onDmSessionState: (r: TeamRoom): string => this.derive().dmSessionState(r),
          onProjectNamesOf: (r: TeamRoom): string[] => this.derive().projectNamesOf(r),
          onMemberKeys: (r: TeamRoom): string[] => this.derive().memberKeys(r),
          onMemberChipLabel: (mxid: string, r: TeamRoom): string => this.derive().memberChipLabel(mxid, r),
          onIsSelfMxid: (mxid: string): boolean => this.derive().isSelfMxid(mxid),
          onMemberStackItems: (r: TeamRoom): MemberStackItem[] => this.derive().memberStackItems(r),
          onMemberMore: (r: TeamRoom): number => this.derive().memberMore(r),
          onRoomPreview: (r: TeamRoom): RoomPreview => this.derive().roomPreview(r)
        })
      } else {
        ChatPaneRoomList({
          scroller: this.scroller,
          pageW: this.pageW,
          wideList: false,
          layoutMode: this.chatLayoutMode,
          isDark: this.isDark,
          connNull: this.conn === null,
          invites: this.invites,
          inviteBusy: this.inviteBusy,
          mainList: this.mainRooms(),
          pinnedList: this.pinnedRoomsForFilter(),
          mentionList: this.mentionRooms(),
          favList: this.favRoomsForFilter(),
          filter: this.filter,
          dmRole: this.dmRole,
          hasRoleMap: this.hasRoleMapping(),
          roleChips: this.dmRoleChips(),
          favorites: this.favorites,
          pinned: this.pinned,
          membersOpenRooms: this.membersOpenRooms,
          totalUnread: this.totalUnread(),
          groupCountN: this.groupCount(),
          dmCountN: this.dmCount(),
          roomsCount: this.rooms.length,
          allReadBusy: this.allReadBusy,
          sortByTime: this.sortByTime,
          onOpenRoom: (id: string): void => this.openRoom(id),
          onToggleFav: (id: string): void => this.toggleFavorite(id),
          onToggleMembers: (id: string): void => this.toggleMembersOpen(id),
          onLpPin: (id: string): void => this.lpActPin(id),
          onLpFav: (id: string): void => this.lpActFav(id),
          onLpMute: (id: string): void => { void this.lpActMute(id); },
          onLpDetail: (id: string): void => this.lpActDetail(id),
          onLpClear: (id: string): void => this.lpActClear(id),
          onLayoutMode: (): void => { this.cycleLayoutMode(); },
          onInvAccept: (inv: InviteRoom): void => { void this.acceptInv(inv); },
          onInvReject: (inv: InviteRoom): void => this.confirmReject(inv),
          onDmRole: (key: string): void => { this.dmRole = key; },
          onMarkAll: (): void => { void this.markAll(); },
          onRefresh: (): void => { void refreshRooms(true); this.syncRooms(); void this.loadWfEvents(true); },
          onSearch: (): void => { const param: StackOnlyParam = { stack: this.stack }; pushRoute(this.stack, 'chatsearch', param); },
          onFilterSet: (f: number): void => { this.filter = f; if (f !== 2) { this.dmRole = 'all'; } },
          onSortSet: (byTime: boolean): void => {
            this.sortByTime = byTime;
            const ctx: common.UIAbilityContext =
              this.getUIContext().getHostContext() as common.UIAbilityContext;
            void saveRoomSort(ctx, byTime);
          },
          onPullRefresh: (): void => { void this.loadWfEvents(true); },
          onMeasureW: (w: number): void => { this.pageW = w; },
          onIsDmRoom: (r: TeamRoom): boolean => this.derive().isDmRoom(r),
          onGroupRunning: (r: TeamRoom): boolean => this.derive().groupRunning(r),
          onDmSessionState: (r: TeamRoom): string => this.derive().dmSessionState(r),
          onProjectNamesOf: (r: TeamRoom): string[] => this.derive().projectNamesOf(r),
          onMemberKeys: (r: TeamRoom): string[] => this.derive().memberKeys(r),
          onMemberChipLabel: (mxid: string, r: TeamRoom): string => this.derive().memberChipLabel(mxid, r),
          onIsSelfMxid: (mxid: string): boolean => this.derive().isSelfMxid(mxid),
          onMemberStackItems: (r: TeamRoom): MemberStackItem[] => this.derive().memberStackItems(r),
          onMemberMore: (r: TeamRoom): number => this.derive().memberMore(r),
          onRoomPreview: (r: TeamRoom): RoomPreview => this.derive().roomPreview(r)
        })
      }
    }
    .width('100%')
    .height('100%')
    // 页高测量（长宽比优先判定）：宽仍由子组件 onMeasureW 上报，此处只补高
    .onAreaChange((_old: Area, now: Area): void => {
      this.pageH = areaHeightOf(now, this.pageH);
    })
  }
}
