/*
 * ChatRoomPane 拆分：房间聊天共享上下文与写回通道（自包含，不依赖目录内其他文件）。
 *   - RoomOpsCtx：数据通道（壳单例，引用传递）+ 读闭包（壳/List @State 活值）+ 单写者数据；
 *   - RoomSinks：写回通道（壳在 aboutToAppear 覆写全部字段；未覆写的默认空实现兜底）；
 *   - setDraftValueCore：草稿变更统一出口（内存 Map + 磁盘持久化，空值 = 删键，Ops / MsgRepo / Bar 共用）；
 *   - 几何：胶囊宽 / 栏体高 / 底边距 / 胶囊顶 / List 末占位（公式与原实现一致，壳 / List / Bar / Overlay 共用）。
 * 形态对齐 ChatRoomData.ets 模块函数先例：纯逻辑簇 = 模块函数 + 显式 ctx（RoomOpsCtx）+ sinks 回写。
 * 关联：ChatRoomOps（连接/首载/菜单/@提及/草稿）、ChatRoomMsgRepo（行构建/线程/窗口/发送管线）、
 * ChatRoomWf（轮询/SSE/已读/工作流 live/循环/单聊）；视图簇：ChatRoomList（列表主体）/
 * ChatRoomComposerBar（输入胶囊）/ ChatRoomComposerOverlay（胶囊上方浮层）/ ChatRoomSheets（5 sheet 体）。
 */
import { common } from '@kit.AbilityKit';
import { AtConnection } from '../../services/ConnectionStore';
import { storageAcctOf } from '../../services/AccountScope';
import { getStorageAcct } from '../../services/AtLive';
import { saveDraft } from '../../services/AtDraftPersist';
import { RoomHistory, RoomMessage } from '../../services/AtChat';
import { WorkerSessionStates } from '../../services/AtWorkerSession';
import { AtPoller } from '../../services/AtPoller';
import { SheetGate } from '../../components/SheetGate';
import { FileRef } from '../../services/FileRefs';
import { WfLiveOverlay, WorkflowEvent } from '../../services/AtWorkflow';
import { PendingItem } from '../../services/AtPending';
import {
  ChatDataSource,
  RoomMsgDataSource,
  StripMember,
  MSG_WINDOW_LIMIT,
  draftStore,
  memStoreKeyOf
} from '../../components/ChatRoomData';
import { UiTokens } from '../../theme/UiTokens';
import { CONTENT_MAX } from '../../theme/Breakpoints';

// ==================== 几何（壳 / List / Bar / Overlay 共用，公式与原实现一致） ====================

// 悬浮胶囊宽（与消息列同一限宽口径：min(页宽, 内容列 840) − 双侧边距 16）；
// 首帧 areaChange 之前回落 344
export function capsuleBarWOf(pageW: number): number {
  if (pageW <= 0) {
    return 344;
  }
  const w: number = Math.min(pageW, CONTENT_MAX);
  return Math.max(w - 32, 240);
}

// List 末项占位高 = 胶囊顶（底边距 kbInset + 栏体 capsuleBarH）+ 胶囊上方浮层测量高
//（typing/活动轨/回复条/编辑条/提及/引用/循环 chip）+ 静息留白 71：滚到底时最后一条
// 消息停在胶囊上，其余消息从胶囊下滚过被实时磨砂（沉浸观感核心）。静息留白对齐参照
// chatListEndInset=142 的几何（参照 = 底边距 12 + 胶囊体 59 = 栏顶 71，加同量 71 留白）：
// 底边快滑冲底回弹时内容块下移由该留白吸收，末条消息不被顶入磨砂胶囊
//（留白 8 时快滑必撞，平板 484vp 视口位移更甚）
export function listEndInsetOf(kbBottomVp: number, inputBlockH: number, runtimeOverlayH: number): number {
  return kbInsetOf(kbBottomVp) + capsuleBarHOf(inputBlockH) + runtimeOverlayH + 71;
}

// 胶囊底边距唯一来源：键盘隐 = 静息 12；键盘弹 = 键盘让位高（NONE 自管，窗口不压缩，
// 靠它把胶囊栏体与 List 末占位同步抬到键盘上方）
export function kbInsetOf(kbBottomVp: number): number {
  return kbBottomVp > 12 ? kbBottomVp : 12;
}

// 胶囊栏体高（vp）= 输入内容区测量高 + 上下 chrome（基线 59 = 50 + 9，与参照
// UiTokens.chatComposerHeight+1 同式）；输入多行长高时栏体同步长高
export function capsuleBarHOf(inputBlockH: number): number {
  const inner: number = Math.max(inputBlockH, UiTokens.chatComposerBarInner);
  return inner + (UiTokens.chatComposerHeight + 1 - UiTokens.chatComposerBarInner);
}

// 胶囊顶距窗底（vp）= 底边距 + 栏体高：List 末占位 / 回底按钮 / 胶囊上方浮层
// 偏移的共同基准
export function capsuleTopOf(kbBottomVp: number, inputBlockH: number): number {
  return kbInsetOf(kbBottomVp) + capsuleBarHOf(inputBlockH);
}

// ==================== ctx 与写回通道 ====================

// 写回通道（壳在 aboutToAppear 覆写全部字段；未覆写的默认空实现兜底）
export class RoomSinks {
  setConn: (c: AtConnection | null) => void = (c: AtConnection | null): void => {};
  setLoading: (v: boolean) => void = (v: boolean): void => {};
  setLoadErr: (v: string) => void = (v: string): void => {};
  setRoomMissing: (v: boolean) => void = (v: boolean): void => {};
  // 正文空态（行 0 ↔ 非 0）：驱动壳空态卡分支重渲（ctx.messages 非响应式，行变化本身不触发 build）
  setBodyEmpty: (v: boolean) => void = (v: boolean): void => {};
  setRoomName: (v: string) => void = (v: string): void => {};
  setMembers: (m: Record<string, Object>) => void = (m: Record<string, Object>): void => {};
  setMemberCount: (v: number) => void = (v: number): void => {};
  setTypingLabel: (v: string) => void = (v: string): void => {};
  setHideTools: (v: boolean) => void = (v: boolean): void => {};
  setReadTs: (v: number) => void = (v: number): void => {};
  setDraft: (v: string) => void = (v: string): void => {};
  setReplyTo: (m: RoomMessage | null) => void = (m: RoomMessage | null): void => {};
  setEditing: (m: RoomMessage | null) => void = (m: RoomMessage | null): void => {};
  setFileRefs: (r: FileRef[]) => void = (r: FileRef[]): void => {};
  setMentionCands: (c: StripMember[]) => void = (c: StripMember[]): void => {};
  // 正文 @提及点击（mention:<mxid>）→ 打开该成员卡（壳覆写为 openMemberMenuByMxid）
  openMemberByMxid: (mxid: string) => void = (mxid: string): void => {};
  setMentionTargets: (t: string[]) => void = (t: string[]): void => {};
  setMentionIndex: (v: number) => void = (v: number): void => {};
  setSendBusy: (v: boolean) => void = (v: boolean): void => {};
  setAttachBusy: (v: boolean) => void = (v: boolean): void => {};
  setActiveThread: (v: string) => void = (v: string): void => {};
  setThreadSheet: (v: boolean) => void = (v: boolean): void => {};
  // Worker 会话半模态开合写通道（@State 留壳供 bindSheet；成员菜单「查看会话」经此写）
  setChatsSheet: (v: boolean) => void = (v: boolean): void => {};
  // 审批已决态表写通道（@State 留壳；裁决成功后复制重建换整引用 → 行 key 变化重建）
  setResolvedApprovals: (r: Record<string, string>) => void = (r: Record<string, string>): void => {};
  setMsgSource: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  setMsgSourceShown: (v: boolean) => void = (v: boolean): void => {};
  setRefPickerShown: (v: boolean) => void = (v: boolean): void => {};
  bumpRefPickerSeq: () => void = (): void => {};
  setRefPreviewShown: (v: boolean) => void = (v: boolean): void => {};
  setRefPreviewName: (v: string) => void = (v: string): void => {};
  setRefPreviewText: (v: string) => void = (v: string): void => {};
  setRefPreviewLoading: (v: boolean) => void = (v: boolean): void => {};
  setRefPreviewError: (v: string) => void = (v: string): void => {};
  setLoopState: (v: string) => void = (v: string): void => {};
  setLoopModeName: (v: string) => void = (v: string): void => {};
  setActivityProject: (p: WorkflowEvent | null) => void = (p: WorkflowEvent | null): void => {};
  // 房内项目阻塞条：当前房间 interrupt 待办投影写通道（@State 留壳，ChatRoomWf 单写者）
  setPendingInterrupts: (a: PendingItem[]) => void = (a: PendingItem[]): void => {};
  bumpFirstLoad: () => void = (): void => {};
  bumpForceScroll: () => void = (): void => {};
  bumpPollSoon: () => void = (): void => {};
  onJumpCmd: (id: string) => void = (id: string): void => {};
  // 房名变更即重算活动轨（applyRoomMeta 原 tickWfLive 位；Wf 侧回调，避 Ops→Wf 依赖）
  onRoomNameChanged: () => void = (): void => {};
  // conn 就绪 → Worker loop 初始化 + 轮询启动（原 refreshConnection 的
  // setupLoopWorker/startPoller 位；Wf 侧回调）
  onConnReady: () => void = (): void => {};
  // conn 丢失 → 轮询停止（原 refreshConnection null 分支 stopPollers 位；Wf 侧回调）
  onConnLost: () => void = (): void => {};
  toast: (msg: string) => void = (msg: string): void => {};
  rebuildTitleBar: () => void = (): void => {};
  uiCtx: () => common.UIAbilityContext = (): common.UIAbilityContext => {
    throw new Error('no ui ctx');
  };
  // 文件出口 host 上下文（getUIContext().getHostContext() 口径，自壳 uiCtx() 下沉）；
  // 与 uiCtx（getContext(this)，持久化口径）不同源，分别对应原两方法
  hostCtx: () => common.UIAbilityContext = (): common.UIAbilityContext => {
    throw new Error('no host ctx');
  };
  onConfirmRedact: (m: RoomMessage) => void = (m: RoomMessage): void => {};
}

// List 域（域4 列表交互）写回通道（壳 aboutToAppear 覆写；对象为壳 8 个列表交互 @State）
export class ListSinks {
  setAtBottom: (v: boolean) => void = (v: boolean): void => {};
  setOlderLoading: (v: boolean) => void = (v: boolean): void => {};
  setHighlight: (v: string) => void = (v: string): void => {};
  setCtxLoading: (v: boolean) => void = (v: boolean): void => {};
  setCtxFailed: (v: boolean) => void = (v: boolean): void => {};
  setCtxEvent: (m: RoomMessage | null) => void = (m: RoomMessage | null): void => {};
  setCtxBefore: (a: RoomMessage[]) => void = (a: RoomMessage[]): void => {};
  setCtxAfter: (a: RoomMessage[]) => void = (a: RoomMessage[]): void => {};
}

// 草稿变更统一出口：内存 Map + 磁盘持久化（防抖，空值 = 删键）；
// Ops / MsgRepo / Bar 全部草稿写经此，直调 sinks.setDraft 不落盘
export function setDraftValueCore(ctx: RoomOpsCtx, v: string): void {
  ctx.sinks.setDraft(v);
  // 草稿按存储作用域（serverKey:mxid）落库/入内存：同 mxid 异 server 的草稿不互通；
  // ctx.conn 在切换窗口内仍指旧账号 → 旧草稿仍写回旧账号键（不串写新账号）。
  const acct: string = roomStorageAcctOf(ctx);
  draftStore.set(memStoreKeyOf(acct, ctx.roomId), v);
  void saveDraft(ctx.sinks.uiCtx(), acct, ctx.roomId, v);
}

// 房间域统一存储作用域：优先当前连接（serverKey:mxid），无连接时退回 AtLive 当前
// 存储作用域（登录后/切换瞬间两源一致；空 = 未登录 → 下游按 anon 处理）。
export function roomStorageAcctOf(ctx: RoomOpsCtx): string {
  const c: AtConnection | null = ctx.conn;
  if (c !== null) {
    const s: string = storageAcctOf(c);
    if (s.length > 0) {
      return s;
    }
  }
  if (ctx.storageAcct.length > 0) {
    return ctx.storageAcct;
  }
  return getStorageAcct();
}

// 逻辑上下文：数据通道（壳单例，引用传递）+ 读闭包（壳 @State 活值）+ 单写者数据
export class RoomOpsCtx {
  // 壳覆写（aboutToAppear）
  sinks: RoomSinks = new RoomSinks();
  source: ChatDataSource = new ChatDataSource();
  threadSource: RoomMsgDataSource = new RoomMsgDataSource();
  history: RoomHistory | null = null;
  roomId: string = '';
  stack: NavPathStack | null = null;
  // 读闭包（壳/List 覆写；默认值只兜底不参与真实流程）
  getLoading: () => boolean = (): boolean => true;
  getOlderLoading: () => boolean = (): boolean => false;
  getReadTs: () => number = (): number => 0;
  getHighlight: () => string = (): string => '';
  getActiveThread: () => string = (): string => '';
  getThreadSheet: () => boolean = (): boolean => false;
  getDraft: () => string = (): string => '';
  getReplyTo: () => RoomMessage | null = (): RoomMessage | null => null;
  getEditing: () => RoomMessage | null = (): RoomMessage | null => null;
  getFileRefs: () => FileRef[] = (): FileRef[] => [];
  getMentionCands: () => StripMember[] = (): StripMember[] => [];
  getMentionTargets: () => string[] = (): string[] => [];
  getMentionIndex: () => number = (): number => 0;
  getSendBusy: () => boolean = (): boolean => false;
  getAttachBusy: () => boolean = (): boolean => false;
  getJumpCmdId: () => string = (): string => '';
  getHideTools: () => boolean = (): boolean => false;
  getSessionStates: () => WorkerSessionStates = (): WorkerSessionStates => new WorkerSessionStates();
  getActivityProject: () => WorkflowEvent | null = (): WorkflowEvent | null => null;
  // List @State atBottom 活值（壳键盘回调「弹起前是否贴底」判据；List aboutToAppear 覆写，默认 true 对齐初值）
  getAtBottom: () => boolean = (): boolean => true;
  // 审批已决态表活读（自壳 @State resolvedApprovals 读侧下沉；行渲染取已决态）
  getResolvedApprovals: () => Record<string, string> = (): Record<string, string> => { return {}; };
  // 连接 / 身份（单写者 = refreshConnectionCore）
  conn: AtConnection | null = null;
  userId: string = '';
  // 存储作用域（serverKey:mxid；单写者 = refreshConnectionCore；草稿/消息/RDB 键用它）
  storageAcct: string = '';
  // 房间元（单写者 = applyRoomMetaCore）
  roomName: string = '';
  members: Record<string, Object> = {};
  memberCount: number = 0;
  // 加载 404 重试档
  notFoundRetried: boolean = false;
  // 定位中（上下文卡走页 / 原消息走页互斥）
  locating: boolean = false;
  // 权威消息数组（ops 与 List 共用同一引用，替换即整体换）
  messages: RoomMessage[] = [];
  // 窗口 / 翻页（List 与 ops 共享，非响应式）
  windowLimit: number = MSG_WINDOW_LIMIT;
  hiddenCount: number = 0;
  pendingOriginal: string = '';
  lastRevealTs: number = 0;
  goneOriginals: Set<string> = new Set<string>();
  olderAvailable: boolean = false;
  // 线程（话题）纯逻辑态
  threadRepliesOf: Map<string, RoomMessage[]> = new Map<string, RoomMessage[]>();
  threadSigLast: string = '';
  // 工作流卡 live（单写者 = ChatRoomWf.tickWfLiveCore；展示值经 sinks.setActivityProject 回壳 @State）
  wfLive: Map<string, WfLiveOverlay> = new Map();
  wfLiveBusy: boolean = false;
  // goal loop（单写者 = ChatRoomWf）
  loopWorkerName: string = '';
  lastLoopSig: string = '';
  loopPoller: AtPoller | null = null;
  // 工作流卡 overlay 兜底轮询（单写者 = ChatRoomWf；壳 aboutToAppear 启 / aboutToDisappear 收）
  wfLivePoller: AtPoller | null = null;
  // 半模态闸门（壳创建，引用传递）
  refPickerGate: SheetGate = new SheetGate();
  refPreviewGate: SheetGate = new SheetGate();
  sourceGate: SheetGate = new SheetGate();
  threadGate: SheetGate = new SheetGate();
  // 图片灯箱全屏对话框诊断标签（openCustomDialog 不走 bind* 闸门排队，仅用 label 记日志）
  lightboxGate: SheetGate = new SheetGate('chat-image-lightbox');
  // Worker 会话半模态闸门与目标 Worker（自壳字段下沉；开合 @State 留壳，经 setChatsSheet 写）
  chatsGate: SheetGate = new SheetGate();
  chatsWorker: string = '';
  // 轮询 / SSE / 已读（单写者 = ChatRoomWf；壳 aboutToDisappear 收）
  poller: AtPoller | null = null;
  polling: boolean = false;
  lastReadKey: string = '';
  pollSoonTimer: number = -1;
  // List 钩子（List aboutToAppear 覆写）
  getAnchorKey: () => string = (): string => '';
  scrollToKey: (key: string) => void = (key: string): void => {};
  // 新消息落定回底（n = 本次新增条数；壳侧据此累计「N 条新消息」徽章）
  onSettledScroll: (n: number) => void = (n: number): void => {};
  // List 域（域4）写回通道（壳 aboutToAppear 覆写 8 个列表交互 @State）
  listSinks: ListSinks = new ListSinks();
  // 跳转命令 eventId（单写者 = ChatRoomList.jumpForCore；handleJumpCore/fetchCtxCore 读）
  jumpEventId: string = '';
  // 宿主注入的 List 滚动器（null = List 用自持 ListScroller，见 ChatRoomList.ListLocalState）
  scroller: Scroller | null = null;
}

// ==================== 请求并发上限（M2r：N+1 护栏） ====================

// 聊天域房间消息类请求并发上限（首载 / 翻历史 / 校准 / 补轮询同源叠发时，
// 在飞 /messages 不超过 cap；Worker 会话逐 chat 取数、搜索逐命中取上下文等
// N+1 点共用此上限——最小信号量，FIFO 排队，release 恒配对 acquire）
export const CHAT_FETCH_CONCURRENCY_CAP: number = 4;

export class FetchSemaphore {
  private cap: number;
  private active: number = 0;
  private queue: (() => void)[] = [];

  constructor(cap: number) {
    this.cap = cap;
  }

  async acquire(): Promise<void> {
    if (this.active < this.cap) {
      this.active++;
      return;
    }
    await new Promise<void>((resolve): void => {
      this.queue.push((): void => {
        resolve();
      });
    });
  }

  release(): void {
    const next: (() => void) | undefined = this.queue.shift();
    if (next !== undefined) {
      next();
      return;
    }
    if (this.active > 0) {
      this.active--;
    }
  }
}

// 聊天域共享信号量（进程级单例：跨房间页签的在飞请求也计入同一上限）
export const roomFetchSemaphore: FetchSemaphore = new FetchSemaphore(CHAT_FETCH_CONCURRENCY_CAP);

// 带并发上限的异步任务：acquire → 执行 → finally release（异常也必释放，不堵队列）
export function runWithCap<T>(task: () => Promise<T>): Promise<T> {
  return (async (): Promise<T> => {
    await roomFetchSemaphore.acquire();
    try {
      return await task();
    } finally {
      roomFetchSemaphore.release();
    }
  })();
}
