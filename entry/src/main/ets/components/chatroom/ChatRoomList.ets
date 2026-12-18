/*
 * ChatRoomPane 拆分：域4 列表交互 + chatBody 视图（自 ChatRoomPane.ets 搬出）。
 * 模块文件形态（非 @Component，对齐 ChatRoomData/ChatPane 域簇先例）：
 *   - ListLocalState：列表域非响应式本地态（自持 ListScroller / 触摸冻结 / 4 计时器，壳 aboutToDisappear 统一收）；
 *   - ListBag：视图数据袋（壳 listBagOf 在 build 期构建：视图 @State 快照 + 动作闭包 +
 *     ctx/local 引用 + 三 CustomBuilder；chatBodyOf 按引用只读消费，壳 @State 变更 → 壳 build
 *     重跑 → 新 bag 重渲染，观察点与原件一致）；
 *   - 18 core 函数：翻页/置底/回底/跳转定位簇（原壳私有方法逐字映射 this→ctx/local/bag）；
 *   - chatBodyOf：主分支视图（上下文卡 / 列表+磨砂+回底钮 / Tabs 悬浮胶囊栏 / 线程半模态绑定）。
 * 读口径：@State 活值经 ctx 读闭包（getAtBottom/getOlderLoading/getLoading…），写回经
 * ctx.listSinks（壳 8 个列表交互 @State）；共享数据（messages/history/窗口参数/jumpEventId）直读 ctx 字段。
 * 依赖边：Ctx（几何/ctx 类型）← 本文件 ← 壳；MsgRepo（行提交/走页/扩窗/线程）与 Ops（EMPTY_CONN）。
 */
import { uiMaterial } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { AtConnection } from '../../services/ConnectionStore';
import {
  RoomMessage,
  RoomMessagesPage,
  EventContextPage,
  PAGE_SIZE,
  RoomHistory,
  setCachedMessages,
  fetchRoomMessagesLocal,
  fetchEventContext,
  mergeBackward,
  sleepMs,
  RETRY_BACKOFF_MS
} from '../../services/AtChat';
import { messageExists } from '../../services/db/AtCacheStore';
import { FileRef } from '../../services/FileRefs';
import { ThemeManager, ThemeSnapshot } from '../../theme/ThemeManager';
import { accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { ChatRowItem } from '../../components/ChatRoomData';
import { AtMessageRow, isTextBubbleMsg, rowMdTokensOf } from '../../components/ChatRoomRows';
import { DateSepRow, OlderRow, UnreadLineRow } from '../../components/ChatRowMeta';
import { ChatRoomContextCard } from '../../components/ChatRoomContextCard';
import { RoomPendingBar } from './RoomPendingBar';
import { PendingItem } from '../../services/AtPending';
import {
  RoomOpsCtx,
  capsuleBarWOf,
  listEndInsetOf,
  kbInsetOf,
  capsuleBarHOf,
  capsuleTopOf,
  roomStorageAcctOf
} from './ChatRoomCtx';
import {
  commitRowsCore,
  knownIdsCore,
  revealWindowCore,
  walkLocalOriginalCore,
  expandWindowToCore,
  loadOriginalForCore,
  openThreadCore,
  openRefPreviewCore,
  retrySendCore,
  refreshWindowCore,
  handleDeliverableCore,
  wfLiveOfCore
} from './ChatRoomMsgRepo';
import { EMPTY_CONN } from './ChatRoomOps';

// ==================== List 域本地态与数据袋 ====================

// 列表域非响应式本地态：自持滚动器（宿主注入 scroller 优先）/ 触摸冻结位 / 4 计时器（clearTimers 收）
export class ListLocalState {
  gone: boolean = false;
  userTouching: boolean = false;
  scroller: ListScroller = new ListScroller();
  bottomResyncTimer: number = -1;
  landTimer: number = -1;
  settleTimer: number = -1;
  highlightTimer: number = -1;

  // 退页统一收计时器（自壳 aboutToDisappear 搬运；-1 = 未挂，重复置位无害）
  clearTimers(): void {
    this.highlightTimer = this.clearOne(this.highlightTimer);
    this.bottomResyncTimer = this.clearOne(this.bottomResyncTimer);
    this.landTimer = this.clearOne(this.landTimer);
    this.settleTimer = this.clearOne(this.settleTimer);
  }

  private clearOne(t: number): number {
    if (t >= 0) {
      clearTimeout(t);
    }
    return -1;
  }
}

// 视图数据袋（壳 listBagOf 每次 build 重建）：视图 @State 快照 + 动作闭包 + ctx/local + 三 CustomBuilder
export class ListBag {
  ctx: RoomOpsCtx = new RoomOpsCtx();
  local: ListLocalState = new ListLocalState();
  // —— 视图 @State 快照（壳 build 期逐字段赋值；bag 本体非观察对象）——
  atBottom: boolean = true;
  olderLoading: boolean = false;
  dropOver: boolean = false;
  ctxLoading: boolean = false;
  ctxFailed: boolean = false;
  ctxEvent: RoomMessage | null = null;
  ctxBefore: RoomMessage[] = [];
  ctxAfter: RoomMessage[] = [];
  highlightEventId: string = '';
  isDark: boolean = false;
  theme: ThemeSnapshot = ThemeManager.get().snapshot();
  pageW: number = 0;
  pageH: number = 0;
  inputBlockH: number = 0;
  runtimeOverlayH: number = 0;
  kbBottomVp: number = 0;
  kbFrost: number = 0;
  chromeTopInsetVp: number = 0;
  activeThread: string = '';
  members: Record<string, Object> = {};
  btnMaterial: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN,
    interactive: true,
    lightEffect: {}
  });
  teamName: string = '';
  // —— 房内阻塞条（待决策池 interrupt 投影；壳 @State 快照 + 高度回写 + 刷新闭包）——
  conn: AtConnection = EMPTY_CONN;
  pendingInterrupts: PendingItem[] = [];
  pendingBarH: number = 0;
  setPendingBarH: (h: number) => void = (h: number): void => {};
  onPendingRefresh: () => void = (): void => {};
  // —— 动作闭包（壳方法包装：菜单 / 文件出口 / 链接 / 深链 / 审批已决态）——
  onMsgMenu: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onMemberMenu: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onFileDownload: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onFileView: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onImagePreview: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onLink: (url: string) => void = (url: string): void => {};
  onOpenProject: (runId: string) => void = (runId: string): void => {};
  onApprovalResolved: (eventId: string, verdict: string) => void = (eventId: string, _verdict: string): void => {};
  resolvedApprovalOf: (eventId: string) => string = (eventId: string): string => '';
  onDragEnter: () => void = (): void => {};
  onDragLeave: () => void = (): void => {};
  onDrop: (event: DragEvent) => void = (event: DragEvent): void => {};
  composerBar: CustomBuilder = (): void => {};
  runtimeRow: CustomBuilder = (): void => {};
}

// 滚动唯一出口：宿主注入了 scroller（钻取宿主标题栏滚动联动）则用它，否则自持——
// List 绑定与全部程序化滚动（贴底/跳行/边界）必须同一实例，否则程序化滚动落空
export function listScrollerOf(ctx: RoomOpsCtx, local: ListLocalState): Scroller {
  const host: Scroller | null = ctx.scroller;
  return host !== null ? host : local.scroller;
}

// 连接安全取值（视图行组件 conn 入参；null → EMPTY_CONN 占位，行内交互经守卫）
export function connSafeOf(ctx: RoomOpsCtx): AtConnection {
  const c: AtConnection | null = ctx.conn;
  if (c !== null) {
    return c;
  }
  return EMPTY_CONN;
}

// ==================== 更早消息（向上走页）====================

// 窗内最旧消息行 key（翻历史揭示/走页后的锚定回滚目标）
export function anchorRowKeyOf(ctx: RoomOpsCtx): string {
  const rows: ChatRowItem[] = ctx.source.getRows();
  for (const it of rows) {
    if (it.kind === 'msg') {
      return it.key;
    }
  }
  return '';
}

export function scrollToAnchorCore(ctx: RoomOpsCtx, local: ListLocalState, anchorKey: string): void {
  if (anchorKey.length === 0) {
    return;
  }
  const rows: ChatRowItem[] = ctx.source.getRows();
  for (let i = 0; i < rows.length; i++) {
    if (rows[i].key === anchorKey) {
      listScrollerOf(ctx, local).scrollToIndex(i + LIST_HEAD_ITEMS, false);
      return;
    }
  }
}

export async function loadOlderCore(ctx: RoomOpsCtx, local: ListLocalState): Promise<void> {
  const h: RoomHistory | null = ctx.history;
  if (h === null || ctx.getOlderLoading() || ctx.getLoading()) {
    return;
  }
  ctx.listSinks.setOlderLoading(true);
  h.setBusy(true);
  const anchorKey: string = anchorRowKeyOf(ctx);
  // 单次尝试体（本地优先 + 网络走查），返回值 = 本次是否落地（网络瞬时失败 = false，
  // 外层据此 ~1s 退避后自动重试一次，M2r）
  const loadOnce = async (): Promise<boolean> => {
    // 翻历史本地优先：窗口最旧消息 ts 为界取本地页；命中 = 非空且页锚（msg_end）在
    // ——本地页恰好对齐某次已拉取的服务端页边界，零网络翻一页（落定序列与网络分支同款）；
    // miss（无数据 / 锚未命中 / 页界不齐）回落网络走查
    const oldest: RoomMessage | null = ctx.messages.length > 0 ? ctx.messages[0] : null;
    const storeAcct: string = roomStorageAcctOf(ctx);
    if (oldest !== null && oldest.ts > 0 && storeAcct.length > 0) {
      const lp: RoomMessagesPage =
        await fetchRoomMessagesLocal(storeAcct, ctx.roomId, PAGE_SIZE, oldest.ts);
      if (lp.messages.length > 0 && lp.end.length > 0) {
        ctx.messages = mergeBackward(lp.messages, ctx.messages);
        const advanced: boolean = lp.end.length > 0 && lp.end !== h.cursor;
        if (advanced) {
          h.commit(ctx.roomId, lp.end);
        }
        ctx.olderAvailable = advanced;
        setCachedMessages(ctx.roomId, h.cursor, ctx.messages);
        commitRowsCore(ctx, 'back');
        scrollToAnchorCore(ctx, local, anchorKey);
        return true;
      }
    }
    // walkFrom 对失败不抛（page.error 页），落地判据 = 无错误页
    const res = await h.walkFrom(ctx.roomId, knownIdsCore(ctx));
    if (res.page.error.length > 0) {
      return false;
    }
    ctx.messages = mergeBackward(res.older, ctx.messages);
    const advanced: boolean = res.page.end.length > 0 && res.page.end !== h.cursor;
    if (advanced) {
      h.commit(ctx.roomId, res.page.end);
    }
    ctx.olderAvailable = advanced;
    setCachedMessages(ctx.roomId, h.cursor, ctx.messages);
    commitRowsCore(ctx, 'back');
    scrollToAnchorCore(ctx, local, anchorKey);
    return true;
  };
  try {
    let ok: boolean = await loadOnce();
    if (!ok) {
      // 网络瞬时失败（超时 / 抖动 / 5xx）：退避后自动重试一次（loading 贯穿重试）
      await sleepMs(RETRY_BACKOFF_MS);
      ok = await loadOnce();
    }
  } catch (e) {
    // 重试后仍异常：静默（滚回顶部 / 点入口行可再触发；olderLoading 恒复位）
  } finally {
    ctx.listSinks.setOlderLoading(false);
    h.setBusy(false);
  }
}

export function onScrollCore(ctx: RoomOpsCtx, local: ListLocalState, firstIndex: number, _lastIndex: number): void {
  // 贴底判据不走这里：atBottom 由 Scroller.isAtEnd 驱动（syncBottomFab，四钩子
  // + resyncBottomFabSoon 高度变化复核），「首行距末行几行」的启发式会在长行/
  // 占位项下误判，且与置底按钮不同源。
  // 阈值 3 = 旧 2 + 首项 spacer 静态 ListItem（占 index 0），保持数据行语义
  if (firstIndex <= 3 && !ctx.getOlderLoading() && !ctx.getLoading() && ctx.pendingOriginal.length === 0) {
    if (ctx.hiddenCount > 0) {
      // 本地揭示优先（零网络）；走完才转网络加载
      revealWindowCore(ctx, anchorRowKeyOf(ctx));
    } else {
      const h: RoomHistory | null = ctx.history;
      if (ctx.olderAvailable && h !== null && !h.busy) {
        void loadOlderCore(ctx, local);
      }
    }
  }
}

// ==================== 置底（isAtEnd 唯一判据 + 触摸冻结 + 一键回底按钮 + 高度变化复核）====================

// 「是否真到底」的唯一判据 = Scroller.isAtEnd（不能用「末项可见」：末项是 padding 留白，
// 刚往上划一点它仍可见 → 误判贴底 → 下一次 append 又 scrollEdge 把阅读位置拽回底部）。
// 结果写 @State atBottom → 一键回底按钮的进出场 + 贴底跟随共用同一口径
export function syncBottomFabCore(ctx: RoomOpsCtx, local: ListLocalState): void {
  const atEnd: boolean = listScrollerOf(ctx, local).isAtEnd();
  const shellAtBottom: boolean = ctx.getAtBottom();
  if (atEnd !== shellAtBottom) {
    // 诊断留痕只在翻转时打（hilog -x 可查）：onDidScroll 逐帧触发，逐帧 hilog 本身
    // 会占用主线程（官方《主线程耗时操作优化》：单条日志均值 ~84μs，滑动回调内应避免
    // 日志等耗时操作），故只在 isAtEnd 与壳侧 atBottom 不一致时留一条，仍能定位
    // 「划上去了但按钮不出现」是判据不翻还是渲染不刷
    hilog.info(0x0000, 'BottomFab',
      `flip isAtEnd=${atEnd} shellAtBottom=${shellAtBottom} touching=${local.userTouching}`);
    ctx.listSinks.setAtBottom(atEnd);
  }
}

// 复核钩子：列表总高变了但没有滚动事件（胶囊体 / 胶囊上方浮层 / 键盘避让三个测量高
// 都汇入末项占位高）→ isAtEnd 会过期——内容收缩把阅读位置 clamp 到底时 atBottom 仍为
// false → 按钮不消失、跟随不恢复。尾随防抖 60ms：动画期连续高度变化持续顺延、落定后
// 复核一次；贴底态下框架重锚把 offset 钉在新 max，复核后 atBottom 保持 true，无副作用
export function resyncBottomFabSoonCore(ctx: RoomOpsCtx, local: ListLocalState): void {
  if (local.bottomResyncTimer >= 0) {
    clearTimeout(local.bottomResyncTimer);
  }
  local.bottomResyncTimer = setTimeout((): void => {
    local.bottomResyncTimer = -1;
    if (local.gone) {
      return;
    }
    syncBottomFabCore(ctx, local);
  }, 60);
}

// 新内容到达后的贴底跟随：手指在列表上 / 已划离底部 → 直接返回（按钮出现，不拽阅读位置）；
// 延迟执行前复核：40ms 窗口内用户落下手指 / 划离底部则放弃本次追底
export function scrollBottomCore(ctx: RoomOpsCtx, local: ListLocalState, force: boolean = false): void {
  if (local.userTouching) {
    return;
  }
  if (!force && !ctx.getAtBottom()) {
    return;
  }
  setTimeout((): void => {
    if (local.userTouching || (!force && !ctx.getAtBottom())) {
      return;
    }
    listScrollerOf(ctx, local).scrollEdge(Edge.Bottom);
    syncBottomFabCore(ctx, local);
    settleBottomSoonCore(ctx, local, force);
  }, 40);
}

// 无守卫的钉底（进页落定 / 发送后 / 定位后 / 键盘弹起贴底重落）：显式动作，无条件到底并同步判据。
// 防抖 60ms：键盘弹簧期 avoidAreaChange 逐帧触发，尾随去重只保留最后一次
export function landAtBottomCore(ctx: RoomOpsCtx, local: ListLocalState): void {
  if (local.landTimer >= 0) {
    clearTimeout(local.landTimer);
  }
  local.landTimer = setTimeout((): void => {
    local.landTimer = -1;
    listScrollerOf(ctx, local).scrollEdge(Edge.Bottom);
    syncBottomFabCore(ctx, local);
    settleBottomSoonCore(ctx, local, true);
  }, 60);
}

// 置底二次校正：scrollEdge 落在的内容末端可能过期（markdown 行首帧布局可高于预估、
// 键盘弹簧期末占位仍在增高）→ 150ms 后复核 isAtEnd，未到底且（force 或仍处贴底态）再补滚，
// 最多 3 轮收敛。触摸冻结期不拽阅读位置；贴底态中途被划走（atBottom 变 false）即停
export function settleBottomSoonCore(ctx: RoomOpsCtx, local: ListLocalState, force: boolean, retry: number = 3): void {
  if (local.settleTimer >= 0) {
    clearTimeout(local.settleTimer);
  }
  local.settleTimer = setTimeout((): void => {
    local.settleTimer = -1;
    if (local.gone || local.userTouching) {
      return;
    }
    if (listScrollerOf(ctx, local).isAtEnd()) {
      syncBottomFabCore(ctx, local);
      return;
    }
    if (!force && !ctx.getAtBottom()) {
      return;
    }
    listScrollerOf(ctx, local).scrollEdge(Edge.Bottom);
    syncBottomFabCore(ctx, local);
    if (retry > 0) {
      settleBottomSoonCore(ctx, local, force, retry - 1);
    }
  }, 150);
}

// 「一键回到底部」按钮点击：scrollEdge(Edge.Bottom) 滚到内容真实末端（含末项占位）并同步判据
// （落地 isAtEnd 复位 atBottom true → 跟随恢复）。末占位是 LazyForEach 外的静态 ListItem 但
// 同属 List 索引空间（index total+1）——scrollToIndex(total) 只对齐最后数据行底边，把 ≈150vp
// 末占位留在屏外（「按了不是真的置底」根因），故不用索引滚；List 默认无动画，velocity 匀速平滑
//（ScrollEdgeOptions 12+，ts-container-scroll.md），落定后再经 settleBottomSoon 二次校正
export function jumpToBottomCore(ctx: RoomOpsCtx, local: ListLocalState): void {
  if (ctx.source.totalCount() <= 0) {
    return;
  }
  listScrollerOf(ctx, local).scrollEdge(Edge.Bottom, { velocity: 12000 });
  syncBottomFabCore(ctx, local);
  settleBottomSoonCore(ctx, local, true);
}

// ==================== 跳转定位与上下文 ====================

// List 首项是静态顶部 spacer（见 chatBodyOf 的 ListItem() 占位），数据行从 index 1 起。
// 任何「数据行下标 → scrollToIndex」的换算都必须加这个偏移，否则整体错一行
//（跳转高亮落在目标上一条、锚点恢复也偏一行）。
const LIST_HEAD_ITEMS: number = 1;

export function findRowByEventOf(ctx: RoomOpsCtx, eventId: string): number {
  const rows: ChatRowItem[] = ctx.source.getRows();
  for (let i = 0; i < rows.length; i++) {
    if (rows[i].kind === 'msg' && rows[i].msg.eventId === eventId) {
      return i;
    }
  }
  return -1;
}

export function jumpToRowCore(ctx: RoomOpsCtx, local: ListLocalState, rowIdx: number): void {
  // 数据行下标 + 顶部静态占位 = List 索引
  listScrollerOf(ctx, local).scrollToIndex(rowIdx + LIST_HEAD_ITEMS, true);
  ctx.listSinks.setHighlight(ctx.jumpEventId);
  commitRowsCore(ctx, 'auto');
  if (local.highlightTimer >= 0) {
    clearTimeout(local.highlightTimer);
  }
  local.highlightTimer = setTimeout((): void => {
    local.highlightTimer = -1;
    ctx.listSinks.setHighlight('');
    commitRowsCore(ctx, 'auto');
  }, 2000);
}

export function handleJumpCore(ctx: RoomOpsCtx, local: ListLocalState): void {
  if (ctx.jumpEventId.length === 0) {
    return;
  }
  const rowIdx: number = findRowByEventOf(ctx, ctx.jumpEventId);
  if (rowIdx >= 0) {
    jumpToRowCore(ctx, local, rowIdx);
    return;
  }
  const c: AtConnection | null = ctx.conn;
  if (c === null) {
    return;
  }
  ctx.listSinks.setCtxLoading(true);
  ctx.listSinks.setCtxFailed(false);
  // 本地缓存优先：不在窗但已落本地库 → PK 点查预检 + 本地走页零网络拉入窗、
  // 扩窗后直接高亮跳转（不出现上下文卡）；不在本地缓存 → 回落网络 /context 卡
  //（locate 语义不变）。与 loadOriginalFor/loadOlder 并发互斥（走页双写窗口竞态）
  const storeAcct: string = roomStorageAcctOf(ctx);
  if (storeAcct.length > 0 && ctx.history !== null && !ctx.getOlderLoading() &&
    !ctx.getLoading() && ctx.pendingOriginal.length === 0 && !ctx.locating) {
    const anchorKey: string = anchorRowKeyOf(ctx);
    void (async (): Promise<void> => {
      const cached: boolean = await messageExists(storeAcct, ctx.roomId, ctx.jumpEventId);
      if (cached) {
        const ok: boolean = await walkLocalOriginalCore(ctx, ctx.jumpEventId, anchorKey);
        if (ok) {
          expandWindowToCore(ctx, ctx.jumpEventId);
          const idx: number = findRowByEventOf(ctx, ctx.jumpEventId);
          if (idx >= 0) {
            ctx.listSinks.setCtxLoading(false);
            jumpToRowCore(ctx, local, idx);
            return;
          }
        }
      }
      fetchCtxCore(ctx, c);
    })();
    return;
  }
  fetchCtxCore(ctx, c);
}

// 网络上下文卡（handleJump 的 miss 回落）：源消息 ±3 条预览；瞬时失败（超时 / 抖动）
// ~1s 退避后自动重试一次（M2r），仍失败转 ctxFailed（可见失败态）
export function fetchCtxCore(ctx: RoomOpsCtx, c: AtConnection): void {
  const fetchOnce = (): Promise<EventContextPage> =>
    fetchEventContext(c, ctx.roomId, ctx.jumpEventId, 6);
  void (async (): Promise<void> => {
    let cp: EventContextPage;
    try {
      cp = await fetchOnce();
    } catch (e1) {
      await sleepMs(RETRY_BACKOFF_MS);
      cp = await fetchOnce();
    }
    ctx.listSinks.setCtxLoading(false);
    ctx.listSinks.setCtxEvent(cp.event);
    ctx.listSinks.setCtxBefore(cp.eventsBefore);
    ctx.listSinks.setCtxAfter(cp.eventsAfter);
  })().catch((): void => {
    ctx.listSinks.setCtxLoading(false);
    ctx.listSinks.setCtxFailed(true);
  });
}

// 上下文卡「定位」：从窗口尾继续走页，找到即高亮跳转
export async function locateJumpCore(ctx: RoomOpsCtx, local: ListLocalState): Promise<void> {
  const h: RoomHistory | null = ctx.history;
  if (ctx.locating || h === null || ctx.jumpEventId.length === 0) {
    return;
  }
  ctx.locating = true;
  let lastCursor: string = h.cursor;
  try {
    for (let i = 0; i < 3; i++) {
      const rowIdx: number = findRowByEventOf(ctx, ctx.jumpEventId);
      if (rowIdx >= 0) {
        jumpToRowCore(ctx, local, rowIdx);
        clearCtxCore(ctx);
        ctx.locating = false;
        return;
      }
      const res = await h.walkFrom(ctx.roomId, knownIdsCore(ctx));
      ctx.messages = mergeBackward(res.older, ctx.messages);
      if (res.page.end === lastCursor || res.page.end.length === 0) {
        break;
      }
      lastCursor = res.page.end;
      h.commit(ctx.roomId, res.page.end);
      ctx.olderAvailable = res.page.end.length > 0;
      setCachedMessages(ctx.roomId, res.page.end, ctx.messages);
      commitRowsCore(ctx, 'back');
    }
    const rowIdx: number = findRowByEventOf(ctx, ctx.jumpEventId);
    if (rowIdx >= 0) {
      jumpToRowCore(ctx, local, rowIdx);
      clearCtxCore(ctx);
    } else {
      ctx.listSinks.setCtxFailed(true);
    }
  } catch (e) {
    ctx.listSinks.setCtxFailed(true);
  }
  ctx.locating = false;
}

export function clearCtxCore(ctx: RoomOpsCtx): void {
  ctx.listSinks.setCtxEvent(null);
  ctx.listSinks.setCtxBefore([]);
  ctx.listSinks.setCtxAfter([]);
  ctx.listSinks.setCtxFailed(false);
  ctx.listSinks.setCtxLoading(false);
}

// 引用条「原消息在窗」：直接高亮定位（单写者 = 跳转命令 eventId → handleJump 链）
export function jumpForCore(ctx: RoomOpsCtx, local: ListLocalState, eventId: string): void {
  ctx.jumpEventId = eventId;
  handleJumpCore(ctx, local);
}

// ==================== 视图：主分支（上下文卡 / 列表+浮标 / 输入区） ====================

@Builder
export function chatBodyOf(bag: ListBag) {
  if (bag.ctxLoading || bag.ctxEvent !== null || bag.ctxFailed) {
    ChatRoomContextCard({
      loading: bag.ctxLoading,
      failed: bag.ctxFailed,
      event: bag.ctxEvent,
      before: bag.ctxBefore,
      after: bag.ctxAfter,
      members: bag.members,
      isDark: bag.isDark,
      theme: bag.theme,
      onLocate: (): void => {
        void locateJumpCore(bag.ctx, bag.local);
      },
      onClose: (): void => {
        clearCtxCore(bag.ctx);
      }
    })
      .padding({ top: bag.chromeTopInsetVp })
      .margin({ bottom: 8 })
  }
  Stack({ alignContent: Alignment.Top }) {
    // 房内项目阻塞条（待决策池 interrupt 投影）：贴聊天顶部（chrome inset 之下），
    // List 首项 spacer 加 bag.pendingBarH（条测量高）补偿，首条消息不被遮挡
    if (bag.pendingInterrupts.length > 0) {
      RoomPendingBar({
        items: bag.pendingInterrupts,
        conn: bag.conn,
        isDark: bag.isDark,
        setBarH: (h: number): void => {
          bag.setPendingBarH(h);
        },
        onOpenProject: (runId: string): void => {
          bag.onOpenProject(runId);
        },
        onRefresh: (): void => {
          bag.onPendingRefresh();
        },
        toast: (m: string): void => {
          bag.ctx.sinks.toast(m);
        }
      })
        .margin({ top: bag.chromeTopInsetVp + 4, left: 12, right: 12 })
    }
    // 输入胶囊 = 单页签悬浮页签栏（结构口径照搬参照 ChatDetailPage）：
    // barFloatingStyle 真材质栏体承载沉浸光感与按压光（官方口径：内容区材质不生效，
    // 栏体材质才是真源）；barOverlap = 消息区延伸到胶囊之下被实时磨砂；栏体高
    // capsuleBarH()（输入内容测量高联动）、底边距 kbInset()（键盘自管让位）；
    // 胶囊上方浮层走 Tabs.overlay 不占布局（见 runtimeRow）
    // barPosition 必须显式 End（构造器参数，官方默认 Top）：漏掉时栏体内容渲染到
    // 内容区顶部（dumpLayout 实证：输入行压在房头带、底部为空）
    Stack({ alignContent: Alignment.Top }) {
        Stack({ alignContent: Alignment.Bottom }) {
          List({ scroller: listScrollerOf(bag.ctx, bag.local) }) {
            // 首项 spacer = 与末项占位（listEndInset）对称：顶部留白放进滚动内容，
            // 内容才能滚到宿主标题栏/覆盖头之下被实时磨砂（List 自身 padding 是裁切
            // 反模式，内容滚不进头下）。onScrollIndex 的 firstIndex 含此静态项（占
            // index 0），顶部阈值 2→3 同步（见 onScroll）
            ListItem() {
              Column().width('100%').height(bag.chromeTopInsetVp + 16 + bag.pendingBarH)
            }
            LazyForEach(bag.ctx.source, (item: ChatRowItem): void => {
              ListItem() {
                if (item.kind === 'sep') {
                  DateSepRow({ label: item.label })
                } else if (item.kind === 'older') {
                  OlderRow({
                    label: item.label,
                    loading: bag.olderLoading,
                    onTap: (): void => {
                      if (bag.ctx.hiddenCount > 0) {
                        revealWindowCore(bag.ctx, anchorRowKeyOf(bag.ctx));
                      } else {
                        void loadOlderCore(bag.ctx, bag.local);
                      }
                    }
                  })
                } else if (item.kind === 'unread') {
                  UnreadLineRow({ isDark: bag.isDark })
                } else {
                  AtMessageRow({
                    msg: item.msg,
                    mine: bag.ctx.userId.length > 0 && item.msg.sender === bag.ctx.userId,
                    isDark: bag.isDark,
                    roomId: bag.ctx.roomId,
                    conn: connSafeOf(bag.ctx),
                    members: bag.members,
                    myUserId: bag.ctx.userId,
                    // Markdown 行级解析缓存：行模型随数据刷新换新即失效；行销毁重建直接复用 token。
                    // 仅文本气泡行走 Markdown（与 AtMessageRow.content 同一守卫）：工作流/审批/
                    // 图片/文件/工具/thinking 等长 body 不预解析
                    mdTokens: isTextBubbleMsg(item.msg, bag.ctx.userId.length > 0 && item.msg.sender === bag.ctx.userId)
                      ? rowMdTokensOf(item, bag.members, bag.ctx.userId) : [],
                    highlight: bag.highlightEventId === item.msg.eventId,
                    showQuick: item.quick,
                    replies: item.replies,
                    replyState: item.replyState,
                    replySummary: item.replySummary,
                    replySummaryIcon: item.replySummaryIcon,
                    firstOfGroup: item.firstOfGroup,
                    workerState: item.workerState,
                    onLongPress: (m: RoomMessage): void => {
                      bag.onMsgMenu(m);
                    },
                    onAvatarMenu: (m: RoomMessage): void => {
                      bag.onMemberMenu(m);
                    },
                    onDownload: (m: RoomMessage): void => {
                      bag.onFileDownload(m);
                    },
                    onView: (m: RoomMessage): void => {
                      bag.onFileView(m);
                    },
                    onAccept: (m: RoomMessage): void => {
                      void handleDeliverableCore(bag.ctx, m, 'accept', '');
                    },
                    onReviseSend: (m: RoomMessage, note: string): void => {
                      void handleDeliverableCore(bag.ctx, m, 'revise', note);
                    },
                    onPreview: (m: RoomMessage): void => {
                      bag.onImagePreview(m);
                    },
                    live: wfLiveOfCore(bag.ctx, item.msg),
                    pageW: bag.pageW,
                    onOpenProject: (runId: string): void => {
                      bag.onOpenProject(runId);
                    },
                    onRetry: (m: RoomMessage): void => {
                      void retrySendCore(bag.ctx, m);
                    },
                    onLink: (url: string): void => {
                      bag.onLink(url);
                    },
                    refTeam: bag.teamName,
                    onRefClick: (ref: FileRef): void => {
                      void openRefPreviewCore(bag.ctx, ref);
                    },
                    onThreadOpen: (eventId: string): void => {
                      openThreadCore(bag.ctx, eventId);
                    },
                    onLocateOriginal: (eventId: string): void => {
                      jumpForCore(bag.ctx, bag.local, eventId);
                    },
                    onLoadOriginal: (eventId: string): void => {
                      void loadOriginalForCore(bag.ctx, eventId);
                    },
                    onReacted: (): void => {
                      void refreshWindowCore(bag.ctx);
                    },
                    threadActive: bag.activeThread.length > 0 && bag.activeThread === item.msg.eventId,
                    resolvedApproval: bag.resolvedApprovalOf(item.msg.eventId),
                    onApprovalResolved: (eventId: string, verdict: string): void => {
                      bag.onApprovalResolved(eventId, verdict);
                    }
                  })
                }
              }
            }, (item: ChatRowItem): string =>
              item.key +
              (item.kind === 'msg' && bag.activeThread === item.msg.eventId ? ':ta' : '') +
              (item.kind === 'msg' && bag.resolvedApprovalOf(item.msg.eventId).length > 0 ? ':ra' : ''))
            // 末项占位 = 悬浮胶囊 + 其上 typing/活动轨（测量高，胶囊长高同量加高）+ 回弹留白：
            // 滚到底时最后一条消息停在胶囊上，其余消息从胶囊下滚过被实时磨砂
            // 占位高变化 = 列表总高变了但无滚动事件 → 防抖复核 isAtEnd（resyncBottomFabSoon）
            ListItem() {
              Column()
                .width('100%')
                .height(listEndInsetOf(bag.kbBottomVp, bag.inputBlockH, bag.runtimeOverlayH))
                .onAreaChange((_old: Area, _now: Area): void => {
                  resyncBottomFabSoonCore(bag.ctx, bag.local);
                })
            }
          }
          .width('100%')
          .height('100%')
          // 水平留白由行级 padding 承担（AtMessageRow 根 6）——List 自身横向 padding
          // 测量被 ListItem 的 100% 宽子项吞掉（dumpLayout 取证：行缘 = List 缘），
          // 顶部留白已移入首项 spacer ListItem（见上），内容得以滚动穿透标题栏/覆盖头被实时磨砂
          // 预加载（官方《List》预加载节 + 长列表丢帧优化 n/2）：空闲时隙预布局显示区外
          // 上下各 3 行——markdown 行首次布局最重，滚动时新入屏行不再现场首布局
          .cachedCount(3)
          // 贴底 = 静态 stackFromEnd(true)（对齐参照 ChatDetailPage）：内容不足一屏整体贴底、
          // 显示区条目变高/追加时底边锚定；贴底跟随仍由 scrollBottom/landAtBottom 显式驱动
          // （新消息钩子带 atBottom + 触摸冻结双守卫）。动态 atBottom 绑定在穿越贴底边界时
          // 翻转锚点（end↔start 重锚），平板大视口快滑触发跳变/回弹断裂（24668d1 后复发）
          .stackFromEnd(true)
          .scrollBar(BarState.Off)
          // 单边边缘效果（官方《List》edgeEffect 示例：effectEdge 指定生效边，EffectEdge 仅 START/END）：
          // 顶边保留弹簧回弹；底边硬停——官方弹簧幅度无调参 API（onScrollFrameBegin 明确不触发
          // 越界回弹帧），双边弹簧在平板大视口快滑冲底时会把末条消息顶进悬浮磨砂胶囊区（遮挡），
          // 底边硬停后末条恒停在胶囊上方（末项占位 listEndInset 保证贴底留白），不遮挡
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
          .onScrollIndex((first: number, last: number): void => {
            onScrollCore(bag.ctx, bag.local, first, last);
          })
          // 贴底判定钩子（参照 QwenPaw ChatDetailPage 口径）：isAtEnd 是唯一判据。
          // 触摸冻结：用户按住/划动期间（Down→Up|Cancel）不判不拽，松手才重新判定
          .onTouch((e: TouchEvent): void => {
            if (e.type === TouchType.Down) {
              bag.local.userTouching = true;
            } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
              bag.local.userTouching = false;
              syncBottomFabCore(bag.ctx, bag.local);
            }
          })
          .onDidScroll((): void => {
            syncBottomFabCore(bag.ctx, bag.local);
          })
          .onScrollStop((): void => {
            syncBottomFabCore(bag.ctx, bag.local);
          })
          .onReachEnd((): void => {
            if (bag.local.userTouching) {
              return;
            }
            syncBottomFabCore(bag.ctx, bag.local);
          })
        }
          // 照抄 0.5.107（第 2830-2841 行）：磨砂背板（键盘态）——
          // 系统材质之下、消息列表之上；悬浮页签栏是框架层（天然在 TabContent 之上），
          // 背板作本 Stack 的 List 之后子件即「盖住列表、让位栏体」。
          // 键盘弹起 260ms 交叉淡入（材质档位切换无动画接口，基础材质常驻、背板底色淡变）；
          // 随 capsuleBarH()/capsuleBarW() 同量长大；hitTest None 不挡滚动。
          // 注意：本 Stack 是 alignContent: Top（列表需要顶部对齐），而 0.5.107 的
          // TabContent Stack 是 Bottom——背板带 margin(bottom) 在 Top 栈里会被顶到上方，
          // 根本不盖胶囊（观察到：胶囊里内容直接透出、看着"没有磨砂"）。
          // 这里用一层满屏、justifyContent End 的容器把背板钉在底部，等价于 0.5.107 的 Bottom 对齐。
          Column() {
            Column()
              .width(capsuleBarWOf(bag.pageW))
              .height(capsuleBarHOf(bag.inputBlockH))
              .borderRadius(capsuleBarHOf(bag.inputBlockH) / 2)
              .backgroundColor($r('app.color.composer_frost_bg'))
              .margin({ bottom: kbInsetOf(bag.kbBottomVp) })
              .opacity(bag.kbFrost)
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.End)
          .hitTestBehavior(HitTestMode.None)
      }
    .width('100%')
    .height('100%')
  }
  .width('100%')
  .layoutWeight(1)
  // 拖拽发文件（parity #47）：整个消息区为 drop zone，拖入显虚线框，落定走统一附件出口
  .allowDrop([uniformTypeDescriptor.UniformDataType.FILE])
  .onDragEnter((): void => {
    bag.onDragEnter();
  })
  .onDragLeave((): void => {
    bag.onDragLeave();
  })
  .onDrop((event: DragEvent): void => {
    bag.onDrop(event);
  })
  .border({
    width: bag.dropOver ? 2 : 0,
    color: accentColor(bag.isDark),
    style: BorderStyle.Dashed,
    radius: 8
  })
}
