/*
 * 房间聊天单一实现（双宿主）：
 *   - pages/ChatRoomPage 的 NavDestination 内（钻取二级页，系统标题栏由宿主渲染）；
 *   - components/ChatPane 宽屏双栏右栏内联（自绘顶栏 + 窗口级对话框）。
 * 宿主参数：roomId / jumpEventId（路由壳解析后经 props 传入）/ sheetWide（兼容属性，节点绑定半模态已停用）/
 *   chromeTopInsetVp（内容顶部 inset vp）/ drillHost（退房后 pop 壳页）/
 *   hostScroller（宿主注入滚动器，null=自持）/ onChrome（标题栏素材上报；房间 ⋮
 *   操作入口由宿主打开 roomdetail 房间详情页承载，Element 同款）。
 *
 * 数据链与钻取时代一致：AtLive rooms 快照 + 按 (roomId, userId) 定位的 SSE 事件流 +
 * 6s 轮询兜底；流式帧引用稳定（避免 markdown 整段闪）；发送回显守卫在 await 之后。
 * 拆分：本壳只保留响应式编排（@State / 事件订阅 / 菜单对话框 /
 * 键盘 bag 接线）与视图壳；纯逻辑在 chatroom/ 模块簇（数据通道 / 连接与菜单动作 /
 * 行窗口发送管线 / 轮询 live / 列表主体 / 输入胶囊 / 浮层 / sheet 体 / 键盘避让）。
 */
import { accentColor } from '../theme/Accent';
import { uiMaterial } from '@kit.ArkUI';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { deviceInfo, emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW, BP_LG } from '../theme/Breakpoints';
import { CONN_STORE_EVENT, ATLIVE_ROOMS_EVENT, ATWORKER_SESSION_EVENT, ROOM_SETTINGS_EVENT, ROOM_JUMP_EVENT, ROOM_PREFILL_EVENT, requestTab, requestWorkerDetail, takeRoomSettingsChanged, takeRoomJump, takeRoomPrefill, RoomJumpRequest, RoomPrefillRequest } from '../services/AppEvents';
import { t, tf } from '../services/I18n';
import { AtConnection } from '../services/ConnectionStore';
import { loadDraft } from '../services/AtDraftPersist';
import { onRoomFrame, offRoomFrame, AtRoomFrame, getStorageAcct } from '../services/AtLive';
import { getStates, wsOnLiveChange, WorkerSessionStates } from '../services/AtWorkerSession';
import { RoomMessage, RoomMessagesPage, emptyRoomMessage, RoomHistory, fetchRoomMessages, senderShortName } from '../services/AtChat';
import { StripMember, draftStore, memStoreKeyOf } from './ChatRoomData';
import { FileRef, teamNameOfRoomName } from '../services/FileRefs';
import { WorkflowEvent } from '../services/AtWorkflow';
import { PendingItem } from '../services/AtPending';
import { ChatSkeleton } from '../components/ChatSkeleton';
import { SheetGate, moduleDialogOptions } from '../components/SheetGate';
import { promptAction } from '@kit.ArkUI';
import { SheetDiag } from './SheetDiag';
import { ActionDialog, ConfirmDialog, DialogOption, dialogWOf } from '../components/OptionDialog';
import { showToast } from './PromptUtil';
import { RoomOpsCtx, setDraftValueCore, capsuleBarHOf, capsuleBarWOf, capsuleTopOf, kbInsetOf, runWithCap, roomStorageAcctOf } from './chatroom/ChatRoomCtx';
import { refreshConnectionCore, applyRoomMetaCore, loadHideToolsCore, initialLoadCore, retryFlowCore, copyTextCore, doMsgActionCore, doRedactCore, memberMentionCore, mentionIndexKeyOf, draftChangedCore, prefillCore, msgMenuOptionsOf, memberMenuDataOf, MemberMenuData, workerNameOfCore, openWorkerChatsCore, headerDotStateOf, onImagePreviewCore, openImageLightboxCore, onFileViewCore, onFileDownloadCore, openLinkCore, onOpenProjectCore, markApprovalResolvedCore, resolvedApprovalOfCore } from './chatroom/ChatRoomOps';
import { commitRowsCore, handleSendCore, filesDroppedEventCore, closeThreadCore, persistThreadCore } from './chatroom/ChatRoomMsgRepo';
import { startWfLiveCore, stopWfLiveCore, stopPollersCore, schedulePollSoonCore, markCurrentReadCore, tickWfLiveCore, setupLoopWorkerCore, startPollerCore, roomFrameArrivedCore, handleDmCore, pushPendingBarCore, pushPendingBarAsyncCore } from './chatroom/ChatRoomWf';
import { chatBodyOf, ListBag, ListLocalState, anchorRowKeyOf, scrollToAnchorCore, scrollBottomCore, landAtBottomCore, handleJumpCore, jumpForCore, jumpToBottomCore, connSafeOf } from './chatroom/ChatRoomList';
import { ComposerTabBarView } from './chatroom/ComposerTabBarView';
import { ComposerLocalState, ComposerBarBag, attachBtnOf, sendBtnOf, refToggleBtnOf, refreshDraftHOf, handleKeyOf, inputPlaceholderOf } from './chatroom/ChatRoomComposerBar';
import { OverlayBag, runtimeRowOf } from './chatroom/ChatRoomComposerOverlay';
import { ChatsBag, ThreadSheetBag, RefPickerBag, RefPreviewBag, MsgSourceBag, stateCardBagOf, stateCardOf, chatsSheetOf, threadSheetOf, refPickerSheetOf, refPreviewSheetOf, msgSourceSheetOf } from './chatroom/ChatRoomSheets';
import { ChatContextUsageButton } from './chatroom/ChatContextUsage';
import { KeyboardBag, setupKeyboardAvoid, teardownKeyboardAvoid } from './chatroom/ChatRoomKeyboard';
import { hostContext } from '../services/HostContext';

// —— 模块常量 ——

// 软键盘回车语义按机型分：手机/平板（触摸输入）= NEW_LINE 换行；2in1 保留 Send
//（官方 FAQ faqs-arkui-679）。外接键盘 Enter=发送一律走 onKeyEvent → handleKey。
const ENTER_SEND_KEY: EnterKeyType = deviceInfo.deviceType === '2in1' ? EnterKeyType.Send : EnterKeyType.NEW_LINE;

@Component
export struct ChatRoomPane {
  // 宿主传入（路由壳解析 / 内联宿主直接绑定）
  roomId: string = ''
  jumpEventId: string = ''
  stack: NavPathStack | null = null
  // 节点绑定半模态已停用（窗口级对话框无居中/底部档位之分），保留属性兼容宿主传参
  @Prop sheetWide: boolean = false
  // 内容顶部 inset（vp）：钻取宿主=平台标题栏 topInset；内联宿主=自绘覆盖头测量高
  //（聊天正文分支穿透标题栏沉浸，状态卡/骨架分支保留外 inset 不穿入）
  chromeTopInsetVp: number = UiTokens.topInset
  // 钻取宿主（NavDestination 内）：退房后 pop 本壳页；内联宿主（pane 内右栏）仅关房
  drillHost: boolean = false
  // 宿主注入的滚动器（钻取宿主=宿主页 Scroller，供平台标题栏 bindToScrollable；null=自持）
  hostScroller: Scroller | null = null
  // 标题栏素材上报（钻取页壳标题栏 / 内联宿主自绘顶栏共用同一数据源）；dotState=Worker 三态会话灯
  onChrome: (name: string, count: number, dotState: string) => void =
    (_n: string, _c: number, _d: string): void => {
    }
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State pageW: number = 0;

  @State conn: AtConnection | null = null;
  @State loading: boolean = true;
  @State loadErr: string = '';
  @State roomMissing: boolean = false;
  // 正文空态（行 0 ↔ 非 0，commitRowsCore 经 sinks 写回）：非 loading、无错误、0 行时
  // 显空态卡 + 重试（兜底任何静默空源，禁止整页空白）
  @State bodyEmpty: boolean = true;
  @State olderLoading: boolean = false;
  @State highlightEventId: string = '';
  @State roomName: string = '';
  @State activityProject: WorkflowEvent | null = null;
  // 房内项目阻塞条（待决策池 interrupt 投影）：当前房间 interrupt 项 + 条测量高
  //（List 首项 spacer 同量补偿，首条消息不被条遮挡）
  @State pendingInterrupts: PendingItem[] = [];
  @State pendingBarH: number = 0;
  @State members: Record<string, Object> = {};
  @State memberCount: number = 0;
  @State hideTools: boolean = false;
  @State readTs: number = 0;
  @State typingLabel: string = '';
  @State draft: string = '';
  @State sendBusy: boolean = false;
  @State attachBusy: boolean = false;
  @State dropOver: boolean = false;
  @State replyTo: RoomMessage | null = null;
  @State editing: RoomMessage | null = null;
  @State mentionCands: StripMember[] = [];
  @State mentionTargets: string[] = [];
  @State mentionIndex: number = 0;
  @State loopState: string = '';
  @State loopModeName: string = '';
  @State ctxLoading: boolean = false;
  @State ctxFailed: boolean = false;
  @State ctxEvent: RoomMessage | null = null;
  @State ctxBefore: RoomMessage[] = [];
  @State ctxAfter: RoomMessage[] = [];
  // 线程（话题）：打开中的 root eventId；页高 pageH（半模态内容高度按它算）
  @State activeThread: string = '';
  @State pageH: number = 0;
  // Worker 三态会话灯（AtWorkerSession 派生，按 mxid 取）
  @State sessionStates: WorkerSessionStates = new WorkerSessionStates();
  // 消息详情半模态（行 ⋯「查看详情」，参照 Element ViewSource：ID 行 + JSON 源）
  @State msgSource: RoomMessage = emptyRoomMessage();
  // 审批已决态表（页面级，Web 同款）：eventId → 'approve'/'deny'；行 key :ra 后缀 +
  // 换整引用 → 行重建显已决态（行内 @State 会随重渲重置，须上提）
  @State resolvedApprovals: Record<string, string> = {};
  // 引用工作区文件（#87，仅 Team 房）：已选引用 / 选择器 sheet / 文本预览 sheet
  @State fileRefs: FileRef[] = [];
  @State refPickerOpenSeq: number = 0;
  @State refPreviewName: string = '';
  @State refPreviewText: string = '';
  @State refPreviewLoading: boolean = false;
  @State refPreviewError: string = '';
  // 是否贴底（isAtEnd 唯一判据）：驱动回底按钮进出场 + 新消息贴底跟随共用同一口径；初值 true
  @State atBottom: boolean = true;
  // 划离底部期间的新消息数（Web useStickToBottom.unread 徽章同款，封顶 99）：
  // appendSettled 非贴底时累计；atBottom 复位 true 即清零（回底/手动滚底）
  @State newMsgCount: number = 0;
  // 悬浮胶囊三件套（ChatDetailPage 口径）：键盘 NONE 自管避让 + 磨砂背板
  // + 胶囊几何（inputBlockH 行高测量 / runtimeOverlayH 浮层测量）
  @State inputBlockH: number = UiTokens.chatComposerBarInner;
  @State runtimeOverlayH: number = 0;
  @State kbFrost: number = 0;
  // 提及候选弹层入场进度（0→1，160ms；配合 ChatRoomComposerOverlay 的 opacity/translate/scale）
  @State mentionAnim: number = 0;

  // 键盘态磨砂淡入/淡出（260ms，0.5.107 同档）；由输入框焦点驱动，
  // 不依赖 window AvoidArea 回调（该回调在本机不触发）
  private frostTo(v: number): void {
    if (this.kbFrost === v) {
      return;
    }
    this.getUIContext().animateTo({ duration: 260, curve: Curve.EaseInOut }, (): void => {
      this.kbFrost = v;
    });
  }
  @State btnPressed: number = -1;
  // 自管键盘让位高（vp）：NONE 模式窗口不随键盘压缩，胶囊三件套与 List 末占位同量上抬
  @State kbBottomVp: number = 0;
  // 键盘域本地态（非响应式，详见 ChatRoomKeyboard）
  private kbLocal: KeyboardBag = new KeyboardBag();
  // 输入域本地态（非响应式，详见 ComposerLocalState；$$this.draft 双向绑定要求 inputField 留壳）
  private composerLocal: ComposerLocalState = new ComposerLocalState();
  // 页面已销毁（aboutToDisappear 后置位）：异步回调（草稿恢复等）落地前复查
  private gone: boolean = false;
  private themeListener: ThemeListener | null = null;
  // 聊天正文分支是否激活（状态卡/骨架分支内容不穿透标题栏，保留外 inset）
  private chromeBodyActive(): boolean {
    return this.conn !== null && !this.roomMissing && this.loadErr.length === 0 && !this.loading &&
      !this.bodyEmpty;
  }
  private msgMenuCtrl: CustomDialogController | null = null;
  private memberMenuCtrl: CustomDialogController | null = null;
  private redactCtrl: CustomDialogController | null = null;
  // Worker 会话半模态（成员菜单「查看会话」）：闸门实例经 wireCtx 共享给 ctx
  private chatsGate: SheetGate = new SheetGate('chat.chats');
  private threadGate: SheetGate = new SheetGate('chat.thread');
  private msgSourceGate: SheetGate = new SheetGate('chat.msgsource');
  private refPickerGate: SheetGate = new SheetGate('chat.refpicker');
  private refPreviewGate: SheetGate = new SheetGate('chat.refpreview');
  // 五件半模态改窗口级对话框的 id（openCustomDialog 返回值，closeCustomDialog 用；-1 = 未打开）。
  // 原节点绑定半模态在 NavDestination 子树内会被框架立即关闭；gate 实例保留仅取日志标签。
  // id 须落壳字段：ListBag 每次 build 重建、非观察对象，不能持有跨构建状态
  private threadDialogId: number = -1;
  private refPickerDialogId: number = -1;
  private refPreviewDialogId: number = -1;
  private msgSourceDialogId: number = -1;
  private chatsDialogId: number = -1;
  private btnMaterial: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN, interactive: true, lightEffect: {}
  });
  // 拆分数据通道（壳单例；wireCtx 在 aboutToAppear 接线：读闭包 / 写回 / 轮询态全在此）
  private ctx: RoomOpsCtx = new RoomOpsCtx();
  // List 域本地态（非响应式：自持 scroller / 触摸态 / 4 计时器）
  private listLocal: ListLocalState = new ListLocalState();

  private connListener: Callback<emitter.EventData> = (): void => {
    void refreshConnectionCore(this.ctx);
  };
  private roomsListener: Callback<emitter.EventData> = (): void => {
    applyRoomMetaCore(this.ctx);
    wsOnLiveChange();
  };
  // Worker 三态灯：派生值门翻转后重渲（服务侧引用复用，值未变不触发）；行灯随 sig 单行跟进
  private sessionListener: Callback<emitter.EventData> = (): void => {
    this.sessionStates = getStates();
    this.rebuildTitleBar();
    commitRowsCore(this.ctx);
  };
  // 房间详情页 → 面板：设置项变更（隐藏工具 / 重命名等）→ 重取房头与偏好
  private roomSettingsListener: Callback<emitter.EventData> = (): void => {
    if (takeRoomSettingsChanged() !== this.roomId) {
      return;
    }
    applyRoomMetaCore(this.ctx);
    this.hideTools = false;
    void loadHideToolsCore(this.ctx);
  };
  // 房间详情页房内搜索命中 → 定位消息（详情页随后 pop 回本面板）
  private roomJumpListener: Callback<emitter.EventData> = (): void => {
    const req: RoomJumpRequest = takeRoomJump();
    if (req.roomId !== this.roomId) {
      return;
    }
    jumpForCore(this.ctx, this.listLocal, req.eventId);
  };
  // 房间详情页输入预填（开始任务模板 / 成员 @提及）：替换草稿 + 补提及目标
  private roomPrefillListener: Callback<emitter.EventData> = (): void => {
    const req: RoomPrefillRequest = takeRoomPrefill();
    if (req.roomId !== this.roomId) {
      return;
    }
    prefillCore(this.ctx, req.text, req.label);
  };
  private roomFrameCb: (f: AtRoomFrame) => void = (f: AtRoomFrame): void => {
    roomFrameArrivedCore(this.ctx, f);
  };

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
    const h: number = typeof now.height === 'number' ? now.height as number : 0;
    if (h > 0 && Math.abs(h - this.pageH) > 0.5) {
      this.pageH = h;
    }
    SheetDiag.log('page-area', `chatpane w=${this.pageW} h=${this.pageH}`);
  };
  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx).then((): void => {
      this.theme = ThemeManager.get().snapshot();
      this.rebuildTitleBar();
    });
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.theme = snap;
      this.isDark = isDarkMode(ctx);
      this.rebuildTitleBar();
    };
    ThemeManager.get().subscribe(this.themeListener);
    // 拆分数据通道接线（读闭包 / 写回 / 轮询态；history 闭包与 List 钩子在此挂上）
    this.wireCtx();
    // 草稿恢复：内存 Map 优先（会话内切房）；无内存值=重启/首进→磁盘恢复（draft 非空不覆盖）
    const draftAcct: string = getStorageAcct();
    const mem: string | undefined = draftStore.get(memStoreKeyOf(draftAcct, this.roomId));
    if (mem !== undefined) {
      this.draft = mem;
    } else {
      void loadDraft(ctx, draftAcct, this.roomId).then((saved: string): void => {
        if (!this.gone && this.draft.length === 0 && saved.length > 0) {
          setDraftValueCore(this.ctx, saved);
        }
      });
    }
    this.rebuildTitleBar();
    // 键盘 NONE 自管避让 + 输入态磨砂监听（bag 接线后委托 ChatRoomKeyboard；退页恢复）
    const kb: KeyboardBag = this.kbLocal;
    kb.hostCtx = (): common.UIAbilityContext => this.uiContext();
    kb.uiCtx = (): UIContext => this.getUIContext();
    kb.isGone = (): boolean => this.gone;
    kb.getAtBottom = (): boolean => this.atBottom;
    kb.landAtBottom = (): void => { landAtBottomCore(this.ctx, this.listLocal); };
    kb.setKbBottomVp = (v: number): void => {
      // 键盘让位高护栏（M2r-C）：NONE 自管下 avoidArea 读数无上界——全屏 IME /
      // 窗口变更后的陈旧键盘矩形可报出 ≈ 视口高的值 → barBottomMargin 把 End 栏体
      // 顶出屏顶（"输入框 tab 跑顶"）。真实软键盘 ≤ 视口高 ~30%，45% 上限只钳异常值
      this.kbBottomVp = this.pageH > 0 ? Math.min(v, this.pageH * 0.45) : v;
    };
    kb.setKbFrost = (v: number): void => { this.kbFrost = v; };
    setupKeyboardAvoid(kb);
    emitter.on(CONN_STORE_EVENT, this.connListener);
    emitter.on(ATLIVE_ROOMS_EVENT, this.roomsListener);
    emitter.on(ATWORKER_SESSION_EVENT, this.sessionListener);
    emitter.on(ROOM_SETTINGS_EVENT, this.roomSettingsListener);
    emitter.on(ROOM_JUMP_EVENT, this.roomJumpListener);
    emitter.on(ROOM_PREFILL_EVENT, this.roomPrefillListener);
    onRoomFrame(this.roomFrameCb);
    // 工作流卡 overlay 兜底轮询：conn 为空时 runFn 守卫跳过（不退避），语义同原 setInterval
    startWfLiveCore(this.ctx);
    void refreshConnectionCore(this.ctx);
  }

  aboutToDisappear(): void {
    this.gone = true;
    this.listLocal.gone = true;
    teardownKeyboardAvoid(this.kbLocal);
    emitter.off(CONN_STORE_EVENT, this.connListener);
    emitter.off(ATLIVE_ROOMS_EVENT, this.roomsListener);
    emitter.off(ATWORKER_SESSION_EVENT, this.sessionListener);
    emitter.off(ROOM_SETTINGS_EVENT, this.roomSettingsListener);
    emitter.off(ROOM_JUMP_EVENT, this.roomJumpListener);
    emitter.off(ROOM_PREFILL_EVENT, this.roomPrefillListener);
    offRoomFrame(this.roomFrameCb);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
    stopPollersCore(this.ctx);
    if (this.ctx.pollSoonTimer >= 0) {
      clearTimeout(this.ctx.pollSoonTimer);
      this.ctx.pollSoonTimer = -1;
    }
    this.listLocal.clearTimers();
    stopWfLiveCore(this.ctx);
  }

  // preferences 上下文（进程生命周期内稳定的 UIAbilityContext）
  private uiContext(): common.UIAbilityContext {
    return hostContext(this.getUIContext()) as common.UIAbilityContext;
  }

  // 拆分数据通道接线（aboutToAppear 首调）：直接闭包接线（读闭包取壳 @State 活值，
  // 写经 sinks 回壳，List 钩子挂滚动锚 / 落底 / 落定）
  private wireCtx(): void {
    const c: RoomOpsCtx = this.ctx;
    c.roomId = this.roomId;
    c.jumpEventId = this.jumpEventId;
    c.stack = this.stack;
    c.scroller = this.hostScroller;
    c.chatsGate = this.chatsGate;
    // 取页闭包（conn/userId 活读；翻历史本地优先在 loadOlder 层）；acct 顺带透传落库；
    // 并发上限护栏（M2r）：walkFrom / 预取槽与首载 / 校准 / 补轮询共享在飞 ≤4
    c.history = new RoomHistory((rid: string, limit: number, from: string): Promise<RoomMessagesPage> => {
      const cc: AtConnection | null = c.conn;
      if (cc === null) {
        return Promise.reject(new Error('no connection'));
      }
      return runWithCap<RoomMessagesPage>((): Promise<RoomMessagesPage> =>
        fetchRoomMessages(cc, rid, limit, from, roomStorageAcctOf(c)));
    });
    // 读闭包（壳 @State 活值）
    c.getLoading = (): boolean => this.loading;
    c.getOlderLoading = (): boolean => this.olderLoading;
    c.getReadTs = (): number => this.readTs;
    c.getHighlight = (): string => this.highlightEventId;
    c.getActiveThread = (): string => this.activeThread;
    // 线程面板是否打开：窗口级对话框口径 = 壳 dialogId 已置位（-1 = 未打开）
    c.getThreadSheet = (): boolean => this.threadDialogId >= 0;
    c.getDraft = (): string => this.draft;
    c.getReplyTo = (): RoomMessage | null => this.replyTo;
    c.getEditing = (): RoomMessage | null => this.editing;
    c.getFileRefs = (): FileRef[] => this.fileRefs;
    c.getMentionCands = (): StripMember[] => this.mentionCands;
    c.getMentionTargets = (): string[] => this.mentionTargets;
    c.getMentionIndex = (): number => this.mentionIndex;
    c.getSendBusy = (): boolean => this.sendBusy;
    c.getAttachBusy = (): boolean => this.attachBusy;
    c.getJumpCmdId = (): string => c.jumpEventId;
    c.getHideTools = (): boolean => this.hideTools;
    c.getSessionStates = (): WorkerSessionStates => this.sessionStates;
    c.getActivityProject = (): WorkflowEvent | null => this.activityProject;
    c.getAtBottom = (): boolean => this.atBottom;
    c.getResolvedApprovals = (): Record<string, string> => this.resolvedApprovals;
    // List 钩子（锚点 / 锚点滚动 / 落定后落底）
    c.getAnchorKey = (): string => anchorRowKeyOf(c);
    c.scrollToKey = (key: string): void => { scrollToAnchorCore(c, this.listLocal, key); };
    c.onSettledScroll = (n: number): void => {
      // 「N 条新消息」徽章：仅划离底部期间累计；回底（atBottom sink）清零
      if (n > 0 && !this.atBottom) {
        this.newMsgCount = Math.min(this.newMsgCount + n, 99);
      }
      scrollBottomCore(c, this.listLocal);
    };
    // 写回通道（壳 @State；conn 为 UI 反应式镜像，数据面为 c.conn）
    c.sinks.setConn = (v: AtConnection | null): void => { this.conn = v; };
    c.sinks.setLoading = (v: boolean): void => { this.loading = v; };
    c.sinks.setLoadErr = (v: string): void => { this.loadErr = v; };
    c.sinks.setRoomMissing = (v: boolean): void => { this.roomMissing = v; };
    c.sinks.setBodyEmpty = (v: boolean): void => { this.bodyEmpty = v; };
    c.sinks.setRoomName = (v: string): void => { this.roomName = v; };
    c.sinks.setMembers = (m: Record<string, Object>): void => { this.members = m; };
    c.sinks.setMemberCount = (v: number): void => { this.memberCount = v; };
    c.sinks.setTypingLabel = (v: string): void => { this.typingLabel = v; };
    c.sinks.setHideTools = (v: boolean): void => { this.hideTools = v; };
    c.sinks.setReadTs = (v: number): void => { this.readTs = v; };
    c.sinks.setDraft = (v: string): void => { this.draft = v; };
    c.sinks.setReplyTo = (m: RoomMessage | null): void => { this.replyTo = m; };
    c.sinks.setEditing = (m: RoomMessage | null): void => { this.editing = m; };
    c.sinks.setFileRefs = (r: FileRef[]): void => { this.fileRefs = r; };
    c.sinks.setMentionCands = (m: StripMember[]): void => {
      const show: number = m.length > 0 ? 1 : 0;
      if (show !== this.mentionAnim) {
        this.getUIContext().animateTo({ duration: 160, curve: Curve.EaseOut }, (): void => {
          this.mentionAnim = show;
        });
      }
      this.mentionCands = m;
    };
    // 正文 @提及点击 → 成员卡（与点头像同一套菜单）
    c.sinks.openMemberByMxid = (mxid: string): void => { this.openMemberMenuByMxid(mxid); };
    c.sinks.setMentionTargets = (t: string[]): void => { this.mentionTargets = t; };
    c.sinks.setMentionIndex = (v: number): void => { this.mentionIndex = v; };
    c.sinks.setSendBusy = (v: boolean): void => { this.sendBusy = v; };
    c.sinks.setAttachBusy = (v: boolean): void => { this.attachBusy = v; };
    c.sinks.setActiveThread = (v: string): void => { this.activeThread = v; };
    // 半模态开合 sink：原写 @State 驱动 bindSheet，现直接开关窗口级对话框（core 层调用点不变）
    c.sinks.setThreadSheet = (v: boolean): void => {
      if (v) {
        this.openThreadDialog();
      } else {
        this.closeThreadDialog();
      }
    };
    c.sinks.setChatsSheet = (v: boolean): void => {
      if (v) {
        this.openChatsDialog();
      } else {
        this.closeChatsDialog();
      }
    };
    c.sinks.setResolvedApprovals = (r: Record<string, string>): void => { this.resolvedApprovals = r; };
    c.sinks.setMsgSource = (m: RoomMessage): void => { this.msgSource = m; };
    c.sinks.setMsgSourceShown = (v: boolean): void => {
      if (v) {
        this.openMsgSourceDialog();
      } else {
        this.closeMsgSourceDialog();
      }
    };
    c.sinks.setRefPickerShown = (v: boolean): void => {
      if (v) {
        this.openRefPickerDialog();
      } else {
        this.closeRefPickerDialog();
      }
    };
    c.sinks.bumpRefPickerSeq = (): void => { this.refPickerOpenSeq = this.refPickerOpenSeq + 1; };
    c.sinks.setRefPreviewShown = (v: boolean): void => {
      if (v) {
        this.openRefPreviewDialog();
      } else {
        this.closeRefPreviewDialog();
      }
    };
    c.sinks.setRefPreviewName = (v: string): void => { this.refPreviewName = v; };
    c.sinks.setRefPreviewText = (v: string): void => { this.refPreviewText = v; };
    c.sinks.setRefPreviewLoading = (v: boolean): void => { this.refPreviewLoading = v; };
    c.sinks.setRefPreviewError = (v: string): void => { this.refPreviewError = v; };
    c.sinks.setLoopState = (v: string): void => { this.loopState = v; };
    c.sinks.setLoopModeName = (v: string): void => { this.loopModeName = v; };
    c.sinks.setActivityProject = (p: WorkflowEvent | null): void => { this.activityProject = p; };
    // 房内阻塞条：项清空时条高同步清零（组件离场不触 onAreaChange，防 spacer 残留）
    c.sinks.setPendingInterrupts = (a: PendingItem[]): void => {
      this.pendingInterrupts = a;
      if (a.length === 0) {
        this.pendingBarH = 0;
      }
    };
    c.sinks.bumpFirstLoad = (): void => {
      landAtBottomCore(c, this.listLocal);
      markCurrentReadCore(c);
      if (c.jumpEventId.length > 0) {
        handleJumpCore(c, this.listLocal);
      }
    };
    c.sinks.bumpForceScroll = (): void => { scrollBottomCore(c, this.listLocal, true); };
    c.sinks.bumpPollSoon = (): void => { schedulePollSoonCore(c); };
    c.sinks.onJumpCmd = (id: string): void => {
      c.jumpEventId = id;
      handleJumpCore(c, this.listLocal);
    };
    c.sinks.onRoomNameChanged = (): void => { void tickWfLiveCore(c); };
    c.sinks.onConnReady = (): void => {
      setupLoopWorkerCore(c);
      startPollerCore(c);
      // 进房间首推房内阻塞条（poller 首拍在 ~30s 后，池内既有项须立即可见）
      void pushPendingBarAsyncCore(c);
    };
    c.sinks.onConnLost = (): void => { stopPollersCore(c); };
    c.sinks.toast = (msg: string): void => { this.toast(msg); };
    c.sinks.rebuildTitleBar = (): void => { this.rebuildTitleBar(); };
    c.sinks.uiCtx = (): common.UIAbilityContext => this.uiContext();
    c.sinks.hostCtx = (): common.UIAbilityContext => this.getUIContext().getHostContext() as common.UIAbilityContext;
    c.sinks.onConfirmRedact = (m: RoomMessage): void => { this.confirmRedact(m); };
    // List 域写回（壳 8 个列表交互 @State）
    c.listSinks.setAtBottom = (v: boolean): void => {
      this.atBottom = v;
      // 回底（手动滚底 / 一键回底 / 贴底跟随恢复）→ 新消息徽章清零
      if (v) {
        this.newMsgCount = 0;
      }
    };
    c.listSinks.setOlderLoading = (v: boolean): void => { this.olderLoading = v; };
    c.listSinks.setHighlight = (v: string): void => { this.highlightEventId = v; };
    c.listSinks.setCtxLoading = (v: boolean): void => { this.ctxLoading = v; };
    c.listSinks.setCtxFailed = (v: boolean): void => { this.ctxFailed = v; };
    c.listSinks.setCtxEvent = (m: RoomMessage | null): void => { this.ctxEvent = m; };
    c.listSinks.setCtxBefore = (a: RoomMessage[]): void => { this.ctxBefore = a; };
    c.listSinks.setCtxAfter = (a: RoomMessage[]): void => { this.ctxAfter = a; };
  }

  // 列表视图数据袋（每次 build 重建）：视图 @State 快照 + 动作闭包 + 三 CustomBuilder
  //（与 chatBodyOf 消费 1:1 对齐；bag 本体非观察对象，快照语义）
  private listBagOf(): ListBag {
    const b: ListBag = new ListBag();
    b.ctx = this.ctx;
    b.local = this.listLocal;
    // 列表交互 @State 快照
    b.atBottom = this.atBottom;
    b.olderLoading = this.olderLoading;
    b.dropOver = this.dropOver;
    b.ctxLoading = this.ctxLoading;
    b.ctxFailed = this.ctxFailed;
    b.ctxEvent = this.ctxEvent;
    b.ctxBefore = this.ctxBefore;
    b.ctxAfter = this.ctxAfter;
    b.highlightEventId = this.highlightEventId;
    // 视图 @State
    b.isDark = this.isDark;
    b.theme = this.theme;
    b.pageW = this.pageW;
    b.pageH = this.pageH;
    b.inputBlockH = this.inputBlockH;
    b.runtimeOverlayH = this.runtimeOverlayH;
    b.kbBottomVp = this.kbBottomVp;
    b.kbFrost = this.kbFrost;
    b.chromeTopInsetVp = this.chromeTopInsetVp;
    b.activeThread = this.activeThread;
    b.members = this.members;
    b.btnMaterial = this.btnMaterial;
    b.teamName = this.teamName();
    // 房内阻塞条（interrupt 投影）：项快照 + 条测量高 + 刷新 / 高度回写
    b.conn = connSafeOf(this.ctx);
    b.pendingInterrupts = this.pendingInterrupts;
    b.pendingBarH = this.pendingBarH;
    b.setPendingBarH = (h: number): void => { this.pendingBarH = h; };
    b.onPendingRefresh = (): void => { pushPendingBarCore(this.ctx); };
    // 视图 @Builder 产物（胶囊栏 / 胶囊上方浮层行）：@Builder 只在 build / 其他 @Builder
    // 的声明式上下文中渲染，普通方法里直接调用只执行不建 UI（返回 void）——CustomBuilder
    // 字段收到 void 即空内容（tabBar/overlay 渲染空栏）。闭包包装：框架在构建期调用闭包时
    // 内部 @Builder 在声明式上下文中执行（SDK CustomBuilder = () => any）
    // 胶囊栏交给 @Component 承载（@Builder 经字段传递只剩外壳，观察到空胶囊）
    // @Builder 方法引用（不调用、不包闭包）：CustomBuilder 形参要求 builder 本身
    b.composerBar = this.composerBar;
    b.runtimeRow = (): void => {
      this.runtimeRow();
    };
    // 动作闭包（菜单对话框留壳；文件出口 / 审批读写 / 拖放走模块 core）
    b.onMsgMenu = (m: RoomMessage): void => { this.openMsgMenu(m); };
    b.onMemberMenu = (m: RoomMessage): void => { this.openMemberMenu(m); };
    b.onFileDownload = (m: RoomMessage): void => { void onFileDownloadCore(this.ctx, m); };
    b.onFileView = (m: RoomMessage): void => { void onFileViewCore(this.ctx, m); };
    b.onImagePreview = (m: RoomMessage): void => { void openImageLightboxCore(this.ctx, m, this.getUIContext()); };
    b.onLink = (url: string): void => { void openLinkCore(this.ctx, url); };
    b.onOpenProject = (runId: string): void => { onOpenProjectCore(runId); };
    b.onApprovalResolved = (eventId: string, verdict: string): void => { markApprovalResolvedCore(this.ctx, eventId, verdict); };
    b.resolvedApprovalOf = (eventId: string): string => resolvedApprovalOfCore(this.ctx, eventId);
    b.onDragEnter = (): void => { this.dropOver = true; };
    b.onDragLeave = (): void => { this.dropOver = false; };
    b.onDrop = (event: DragEvent): void => { this.dropOver = false; filesDroppedEventCore(this.ctx, event); };
    return b;
  }

  private composerBagOf(): ComposerBarBag {
    const b: ComposerBarBag = new ComposerBarBag();
    b.ctx = this.ctx;
    b.local = this.composerLocal;
    b.isDark = this.isDark;
    b.btnPressed = this.btnPressed;
    b.inputBlockH = this.inputBlockH;
    b.attachBusy = this.attachBusy;
    b.sendBusy = this.sendBusy;
    b.teamName = this.teamName();
    b.canSend = this.canSend();
    b.uiCtx = (): UIContext => this.getUIContext();
    b.getBlockH = (): number => this.inputBlockH;
    b.setBlockH = (h: number): void => { this.inputBlockH = h; };
    b.setBtnPressed = (idx: number): void => { this.btnPressed = idx; };
    b.draft = this.draft;
    b.setDraft = (v: string): void => { this.draft = v; };
    b.editing = this.editing;
    b.replyTo = this.replyTo;
    return b;
  }

  private overlayBagOf(): OverlayBag {
    const b: OverlayBag = new OverlayBag();
    b.ctx = this.ctx;
    b.isDark = this.isDark;
    b.pageW = this.pageW;
    b.typingLabel = this.typingLabel;
    b.activityProject = this.activityProject;
    b.replyTo = this.replyTo;
    b.editing = this.editing;
    b.mentionCands = this.mentionCands;
    b.mentionAnim = this.mentionAnim;
    b.mentionTargets = this.mentionTargets;
    b.mentionIndexKey = mentionIndexKeyOf(this.mentionCands, this.mentionIndex);
    b.fileRefs = this.fileRefs;
    b.loopState = this.loopState;
    b.loopModeName = this.loopModeName;
    b.members = this.members;
    b.btnMaterial = this.btnMaterial;
    b.onOpenProject = (runId: string): void => { onOpenProjectCore(runId); };
    b.getOverlayH = (): number => this.runtimeOverlayH;
    b.setOverlayH = (h: number): void => { this.runtimeOverlayH = h; };
    return b;
  }

  private threadSheetBagOf(): ThreadSheetBag {
    const b: ThreadSheetBag = new ThreadSheetBag();
    b.ctx = this.ctx;
    b.activeThread = this.activeThread;
    b.members = this.members;
    b.isDark = this.isDark;
    b.sessionMap = this.sessionStates.byMxid;
    b.teamName = this.teamName();
    b.onLocate = (eventId: string): void => { closeThreadCore(this.ctx); jumpForCore(this.ctx, this.listLocal, eventId); };
    b.onMsgMenu = (m: RoomMessage): void => { this.openMsgMenu(m); };
    b.onMemberMenu = (m: RoomMessage): void => { this.openMemberMenu(m); };
    b.onLink = (url: string): void => { void openLinkCore(this.ctx, url); };
    return b;
  }

  private refPickerBagOf(): RefPickerBag {
    const b: RefPickerBag = new RefPickerBag();
    b.ctx = this.ctx;
    b.teamName = this.teamName();
    b.isDark = this.isDark;
    b.openSeq = this.refPickerOpenSeq;
    return b;
  }

  private refPreviewBagOf(): RefPreviewBag {
    const b: RefPreviewBag = new RefPreviewBag();
    b.name = this.refPreviewName;
    b.text = this.refPreviewText;
    b.loading = this.refPreviewLoading;
    b.error = this.refPreviewError;
    return b;
  }

  private msgSourceBagOf(): MsgSourceBag {
    const b: MsgSourceBag = new MsgSourceBag();
    b.ctx = this.ctx;
    b.roomId = this.roomId;
    b.msgSource = this.msgSource;
    b.members = this.members;
    b.isDark = this.isDark;
    return b;
  }

  private chatsBagOf(): ChatsBag {
    const b: ChatsBag = new ChatsBag();
    b.workerName = this.ctx.chatsWorker;
    b.conn = this.conn;
    b.isDark = this.isDark;
    return b;
  }

  // Team 房名（「Team: xxx」→ xxx；非 Team 房返回 ''——引用工作区文件入口仅 Team 房开放）
  private teamName(): string {
    return teamNameOfRoomName(this.roomName);
  }

  private canSend(): boolean {
    return (this.draft.trim().length > 0 || this.fileRefs.length > 0) &&
      !this.sendBusy && !this.attachBusy && this.conn !== null;
  }

  private openMsgMenu(m: RoomMessage): void {
    const mine: boolean = this.ctx.userId.length > 0 && m.sender === this.ctx.userId;
    const opts: DialogOption[] = msgMenuOptionsOf(this.ctx, m, this.members);
    // 撤回为危险动作 → 红字 + 分隔；标记在本文件内做（选项源在 ChatRoomOps）
    for (const o of opts) {
      if (o.value === 'redact') {
        o.destructive = true;
      }
    }
    const subtitle: string = mine ? '' : senderShortName(m.sender, this.members);
    // 一按即执行（无勾选、无取消/确定）：点行直接做动作并关窗；宽随屏现算、列表上限随屏高现算
    this.msgMenuCtrl = new CustomDialogController({
      builder: ActionDialog({
        title: t($r('app.string.at_chat_msg_menu')),
        subtitle: subtitle,
        options: opts,
        pageH: this.pageH,
        onAction: (value: string): void => {
          this.msgMenuCtrl = null;
          doMsgActionCore(this.ctx, value, m);
        },
        onCancel: (): void => { this.msgMenuCtrl = null; }
      }),
      width: dialogWOf(this.pageW),
      customStyle: false,
      alignment: DialogAlignment.Center
    });
    this.msgMenuCtrl.open();
  }

  // 正文 @提及点击：用 mxid 合成一条「只有 sender」的消息进同一成员菜单
  private openMemberMenuByMxid(mxid: string): void {
    if (mxid.length === 0) {
      return;
    }
    const m: RoomMessage = emptyRoomMessage();
    m.sender = mxid;
    this.openMemberMenu(m);
  }

  // 发送者成员菜单（B SenderAvatar quick 移植）：@提及 / Worker配置 / 查看会话 / 私聊 / 复制 MXID
  private openMemberMenu(m: RoomMessage): void {
    const d: MemberMenuData = memberMenuDataOf(this.ctx, m, this.members);
    // 成员菜单同为「列动作、点行做」→ 与消息菜单同一 ActionDialog 形态（一按即执行）
    this.memberMenuCtrl = new CustomDialogController({
      builder: ActionDialog({
        title: d.name,
        subtitle: '',
        options: d.opts,
        pageH: this.pageH,
        onAction: (value: string): void => {
          this.memberMenuCtrl = null;
          this.doMemberAction(value, m);
        },
        onCancel: (): void => { this.memberMenuCtrl = null; }
      }),
      width: dialogWOf(this.pageW),
      customStyle: false,
      alignment: DialogAlignment.Center
    });
    this.memberMenuCtrl.open();
  }

  private doMemberAction(value: string, m: RoomMessage): void {
    if (value === 'mention') {
      memberMentionCore(this.ctx, m.sender);
    } else if (value === 'worker') {
      requestWorkerDetail(workerNameOfCore(m.sender));
    } else if (value === 'chats') {
      openWorkerChatsCore(this.ctx, workerNameOfCore(m.sender));
    } else if (value === 'dm') {
      void handleDmCore(this.ctx, m.sender);
    } else if (value === 'copymxid') {
      copyTextCore(this.ctx, m.sender);
    }
  }

  // 撤回确认（ConfirmDialog 危险形态替代 AlertDialog.show，宽/正文上限随屏现算）；确认回落 doRedactCore
  private confirmRedact(m: RoomMessage): void {
    this.redactCtrl = new CustomDialogController({
      builder: ConfirmDialog({
        title: t($r('app.string.at_chat_redact_title')),
        message: t($r('app.string.at_chat_redact_confirm')),
        confirmLabel: t($r('app.string.common_confirm')),
        cancelLabel: t($r('app.string.common_cancel')),
        danger: true,
        pageH: this.pageH,
        onConfirm: (): void => {
          this.redactCtrl = null;
          void doRedactCore(this.ctx, m);
        },
        onCancel: (): void => { this.redactCtrl = null; }
      }),
      width: dialogWOf(this.pageW),
      customStyle: false,
      alignment: DialogAlignment.Center
    });
    this.redactCtrl.open();
  }

  // 房名 / 成员数 / Worker 三态灯 → 宿主 chrome（钻取标题栏 / 内联自绘顶栏共用）
  private rebuildTitleBar(): void {
    this.onChrome(this.roomName, this.memberCount, headerDotStateOf(this.ctx, this.memberCount));
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  build() {
      Row() {
        Column() {
          if (this.conn === null) {
            stateCardOf(stateCardBagOf(
              t($r('app.string.at_chat_unconnected_title')), t($r('app.string.at_chat_unconnected_hint')),
              t($r('app.string.at_chat_goto_home')), this.isDark, (): void => { requestTab(0); }
            ))
          } else if (this.roomMissing) {
            stateCardOf(stateCardBagOf(
              t($r('app.string.at_chat_room_missing')), '', t($r('app.string.common_retry')), this.isDark,
              (): void => { this.ctx.notFoundRetried = false; this.roomMissing = false; void retryFlowCore(this.ctx); }
            ))
          } else if (this.loadErr.length > 0) {
            stateCardOf(stateCardBagOf(
              t($r('app.string.at_chat_load_failed')), this.loadErr, t($r('app.string.common_retry')), this.isDark,
              (): void => { this.loadErr = ''; void initialLoadCore(this.ctx); }
            ))
          } else if (this.loading) {
            Column() {
              ChatSkeleton()
            }
            .width('100%')
            .layoutWeight(1)
          } else if (this.bodyEmpty) {
            // 空态分档（非 loading、无错误、0 行）：空态卡 + 重试——任何静默空源不得整页空白
            stateCardOf(stateCardBagOf(
              t($r('app.string.at_chat_msgs_empty')), '', t($r('app.string.common_retry')), this.isDark,
              (): void => { void initialLoadCore(this.ctx); }
            ))
          } else {
            // 输入胶囊 = 单页签悬浮页签栏（0.5.107 口径：@Builder 必须在声明式上下文里直接调用）
            // 置底按钮必须画在这一层（外壳 Stack）：TabContent 里的内容不随外壳 @State 重刷，
            // 放进 chatBodyOf 会一直读到首次构建时的 atBottom=true → 按钮永远 opacity 0
            Stack({ alignContent: Alignment.Bottom }) {
            // 结构照 QwenPawHarmony：全屏 Stack 里 列表 / 磨砂背板 / 浮层 / 自绘胶囊 四层同坐标系。
            // 不放在 tabBar 内：框架把 tabBar 内容钳在胶囊内容区（左右 12vp / 上下 4vp inset）,
            // 栏内叠层永远贴不到胶囊边（参考源码注释的原话）。自绘胶囊的材质由 Toggle 载体承载
            // （内容区里普通 Column 挂 systemMaterial 不生效，Toggle 在「全页面生效」名单内）。
            Stack({ alignContent: Alignment.Bottom }) {
              chatBodyOf(this.listBagOf())
              Column()
                .width(capsuleBarWOf(this.pageW))
                .height(capsuleBarHOf(this.inputBlockH))
                .borderRadius(capsuleBarHOf(this.inputBlockH) / 2)
                .backgroundColor($r('app.color.composer_frost_bg'))
                .opacity(this.kbFrost)
                .margin({ bottom: kbInsetOf(this.kbBottomVp) })
                .hitTestBehavior(HitTestMode.None)
              Toggle({ type: ToggleType.Button, isOn: false }) {
                this.composerBar()
              }
              .width(capsuleBarWOf(this.pageW))
              .height(capsuleBarHOf(this.inputBlockH))
              .borderRadius(capsuleBarHOf(this.inputBlockH) / 2)
              .backgroundColor(Color.Transparent)
              .selectedColor(Color.Transparent)
              .padding(0)
              .systemMaterial(new uiMaterial.ImmersiveMaterial({
                style: uiMaterial.ImmersiveStyle.THIN,
                interactive: true,
                lightEffect: { color: accentColor(this.isDark) }
              }))
              .margin({ bottom: kbInsetOf(this.kbBottomVp) })
              .onChange((_on: boolean): void => {})
            }
            .width('100%')
            .height('100%')
            // 浮层按原实现挂 overlay（根容器是 width/height 100% + justifyContent End 的全屏层）：
            // 之前塞进自适应 Column 会拿到 0 高度 → @候选/回复条整层塌掉
            .overlay(this.runtimeRow(), {
              align: Alignment.Bottom,
              offset: {
                x: 0,
                y: -(capsuleTopOf(this.kbBottomVp, this.inputBlockH) + UiTokens.chatRuntimeRowGap)
              }
            })
            // 一键回到底部：44vp 圆钮、贴底居中、沉浸材质（Toggle 载体才吃组件级材质）
            if (!this.atBottom) {
              Column() {
                // 「N 条新消息」徽章（Web useStickToBottom 置底钮徽章同款，封顶 99）：
                // 划离底部期间新消息累计（onSettledScroll），回底即清零（atBottom sink）
                if (this.newMsgCount > 0) {
                  Text(tf($r('app.string.at_chat_new_msgs'), this.newMsgCount))
                    .fontSize(10.5)
                    .fontColor(Color.White)
                    .backgroundColor(accentColor(this.isDark))
                    .borderRadius(9)
                    .height(18)
                    .padding({ left: 6, right: 6 })
                    .margin({ bottom: 4 })
                }
                Toggle({ type: ToggleType.Button, isOn: false }) {
                  SymbolGlyph($r('sys.symbol.arrow_down'))
                    .fontSize(22)
                    .fontColor([$r('app.color.text_primary_strong')])
                }
                .width(44)
                .height(44)
                .borderRadius(22)
                .accessibilityText($r('app.string.at_chat_jump_bottom'))
                // 玻璃质感手绘（模拟器上 systemMaterial 不生效，只靠它会是一块半透明实底）：
                // 对角渐变（左上亮 → 右下暗）+ 1px 高光描边 + 柔和投影 + 背景模糊；
                // 物理设备上再叠 systemMaterial 光感，模拟器上也有明确玻璃观感
                // 照搬 0.5.107 / QwenPawHarmony ChatDetailPage：透明底 + 系统沉浸材质，
                // 观感（含按压缩放光效）由 systemMaterial 自己给，不做手绘底色
                .backgroundColor(Color.Transparent)
                .systemMaterial(new uiMaterial.ImmersiveMaterial({
                  style: uiMaterial.ImmersiveStyle.THIN,
                  interactive: true,
                  lightEffect: { color: accentColor(this.isDark) }
                }))
                .selectedColor(Color.Transparent)
                .shadow({ radius: 12, color: '#40000000', offsetX: 0, offsetY: 2 })
                .onChange((_isOn: boolean): void => {
                  jumpToBottomCore(this.ctx, this.listLocal);
                })
              }
              .margin({ bottom: capsuleTopOf(this.kbBottomVp, this.inputBlockH) + 12 })
              .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 12 }))
                .animation({ duration: 200, curve: Curve.EaseOut }))
            }
            }
            .width('100%')
            .height('100%')
          }
        }
        .width(wideClampW(this.pageW))
        .height('100%')
        // 聊天正文分支内容铺到屏顶（穿透标题栏沉浸，inset 移入 List 内容 padding）；
        // 状态卡/骨架分支保留外 inset 不穿入
        .padding({ top: this.chromeBodyActive() ? 0 : this.chromeTopInsetVp })
        .backgroundColor($r('app.color.page_bg'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.page_bg'))
      .onAreaChange(this.onPageArea)
  }

  // 页签栏内容 = 输入胶囊一行（0.5.107 口径照搬：Row 必须显式 height(inputBlockH)，
  // 底内边距 8vp 抵消栏内容区 chrome → 控件居中胶囊中心）
  @Builder
  composerBar() {
    Stack({ alignContent: Alignment.Center }) {
      Row() {
        attachBtnOf(this.composerBagOf())
        this.inputField()
        refToggleBtnOf(this.composerBagOf())
        // 上下文用量入口（/chat/context，Web 端同口径）：自持状态组件——
        // 输入胶囊在 Toggle 内容里不随页面 @State 重刷，故探测/面板都在组件内（见 ChatContextUsage.ets）。
        // 老控制器 404/405 或房间无 agent → 组件不渲染入口（零变化）。
        ChatContextUsageButton({ roomId: this.roomId, isDark: this.isDark, pageW: this.pageW })
        sendBtnOf(this.composerBagOf())
      }
      .width('100%')
      // 自绘胶囊后不再需要 8vp 的栏 chrome 补偿（那是框架栏体的底内边距），
      // 去掉后行内容在胶囊内垂直居中
      // 左右两侧按钮各留一点边距（3 -> 9），胶囊圆角处不再贴边
      .padding({ left: 9, right: 9 })
      .alignItems(VerticalAlign.Center)
      .height(this.inputBlockH)
    }
    .width('100%')
    .height(capsuleBarHOf(this.inputBlockH))
  }

  // 输入框（0.5.107 口径 verbatim；行高由 measure 驱动，回车语义见 ENTER_SEND_KEY）
  @Builder
  inputField() {
    TextArea({ placeholder: inputPlaceholderOf(this.editing, this.replyTo), text: $$this.draft, controller: this.composerLocal.inputCtrl })
      .layoutWeight(1)
      .minLines(1)
      .textOverflow(TextOverflow.None)
      .maxLines(5, { overflowMode: MaxLinesMode.SCROLL })
      .copyOption(CopyOptions.LocalDevice)
      .fontSize(UiTokens.fsBody)
      .fontColor($r('app.color.text_primary_strong'))
      .backgroundColor(Color.Transparent)
      .borderRadius(21)
      .enterKeyType(ENTER_SEND_KEY)
      // 磨砂驱动改绑焦点：聚焦=键盘弹出→淡入磨砂；失焦→淡出。
      // 窗口 AvoidArea 回调在本机不触发，kbFrost 长期为 0（背板 opacity 0）→ 观感“没有磨砂”。
      .onFocus((): void => {
        this.frostTo(1);
      })
      .onBlur((): void => {
        this.frostTo(0);
      })
      .onChange((v: string): void => {
        draftChangedCore(this.ctx, v);
        refreshDraftHOf(this.composerBagOf(), v);
      })
      .onSubmit((): void => { void handleSendCore(this.ctx); })
      .onKeyEvent((e: KeyEvent): boolean => { return handleKeyOf(this.composerBagOf(), e); })
      .onTextSelectionChange((start: number, end: number): void => {
        if (end >= start) { this.composerLocal.taSelEnd = end; }
      })
      .onCopy((): void => { this.composerLocal.inputCtrl.caretPosition(this.composerLocal.taSelEnd); })
      .onAreaChange((_old: Area, now: Area): void => {
        const w: number = Number(now.width);
        if (w > 0 && w !== this.composerLocal.inputFieldW) {
          this.composerLocal.inputFieldW = w;
          refreshDraftHOf(this.composerBagOf(), this.draft);
        }
      })
  }

  // 胶囊上方浮层整体（Tabs.overlay 承载；体见 ChatRoomComposerOverlay.runtimeRowOf）
  @Builder
  runtimeRow() {
    runtimeRowOf(this.overlayBagOf());
  }

  // ---------- 窗口级对话框（原节点绑定半模态：NavDestination 子树内被框架立即关闭） ----------

  private openThreadDialog(): void {
    const opts: promptAction.CustomDialogOptions = moduleDialogOptions(
      this.threadGate, this.pageW >= BP_LG, (): void => { this.threadSheetBuilder(); });
    // 框架交互式回退（遮罩/返回键）等价承接原 bindSheet settled 回调的关闭副作用
    opts.onWillDismiss = (action: DismissDialogAction): void => {
      this.ctx.sinks.setActiveThread('');
      persistThreadCore(this.ctx);
      this.threadDialogId = -1;
      action.dismiss();
    };
    void this.getUIContext().getPromptAction().openCustomDialog(opts).then((id: number): void => {
      this.threadDialogId = id;
      SheetDiag.log('dlg-opened', `chat.thread id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'chat.thread');
    });
  }

  private closeThreadDialog(): void {
    if (this.threadDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.threadDialogId);
      this.threadDialogId = -1;
      this.ctx.sinks.setActiveThread('');
      persistThreadCore(this.ctx);
    }
  }

  private openChatsDialog(): void {
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.chatsGate, this.pageW >= BP_LG, (): void => { this.chatsSheetBuilder(); }
    )).then((id: number): void => {
      this.chatsDialogId = id;
      SheetDiag.log('dlg-opened', `chat.chats id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'chat.chats');
    });
  }

  private closeChatsDialog(): void {
    if (this.chatsDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.chatsDialogId);
      this.chatsDialogId = -1;
    }
  }

  private openMsgSourceDialog(): void {
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.msgSourceGate, this.pageW >= BP_LG, (): void => { this.msgSourceSheet(); }
    )).then((id: number): void => {
      this.msgSourceDialogId = id;
      SheetDiag.log('dlg-opened', `chat.msgsource id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'chat.msgsource');
    });
  }

  private closeMsgSourceDialog(): void {
    if (this.msgSourceDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.msgSourceDialogId);
      this.msgSourceDialogId = -1;
    }
  }

  private openRefPickerDialog(): void {
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.refPickerGate, this.pageW >= BP_LG, (): void => { this.refPickerSheet(); }
    )).then((id: number): void => {
      this.refPickerDialogId = id;
      SheetDiag.log('dlg-opened', `chat.refpicker id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'chat.refpicker');
    });
  }

  private closeRefPickerDialog(): void {
    if (this.refPickerDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.refPickerDialogId);
      this.refPickerDialogId = -1;
    }
  }

  private openRefPreviewDialog(): void {
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.refPreviewGate, this.pageW >= BP_LG, (): void => { this.refPreviewSheet(); }
    )).then((id: number): void => {
      this.refPreviewDialogId = id;
      SheetDiag.log('dlg-opened', `chat.refpreview id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'chat.refpreview');
    });
  }

  private closeRefPreviewDialog(): void {
    if (this.refPreviewDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.refPreviewDialogId);
      this.refPreviewDialogId = -1;
    }
  }

  // Worker 会话半模态内容（体见 ChatRoomSheets.chatsSheetOf）
  @Builder
  chatsSheetBuilder() {
    chatsSheetOf(this.chatsBagOf());
  }

  // 线程半模态内容（体见 ChatRoomSheets.threadSheetOf）
  @Builder
  threadSheetBuilder() {
    threadSheetOf(this.threadSheetBagOf());
  }

  // 引用文件选择半模态（按 key 去重合并进已选；体见 ChatRoomSheets.refPickerSheetOf）
  @Builder
  refPickerSheet() {
    refPickerSheetOf(this.refPickerBagOf());
  }

  // 引用文本预览半模态（加载/错误/正文三态；体见 ChatRoomSheets.refPreviewSheetOf）
  @Builder
  refPreviewSheet() {
    refPreviewSheetOf(this.refPreviewBagOf());
  }

  // 消息详情（ID 行点行复制 + 原始 JSON；体见 ChatRoomSheets.msgSourceSheetOf）
  @Builder
  msgSourceSheet() {
    msgSourceSheetOf(this.msgSourceBagOf());
  }

}
