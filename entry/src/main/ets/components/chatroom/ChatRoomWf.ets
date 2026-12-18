/*
 * ChatRoomPane 拆分：房间聊天实时增量与 Worker 态纯逻辑簇（自原 ChatRoomPane.ets 方法体搬运）。
 *   - 轮询 / SSE 双通道实时增量（poller 启停 / 帧到达 / 600ms 即时补轮询 / 结算跟随）；
 *   - 已读标记（他人新消息即已读，eventId 去重，best-effort）；
 *   - 工作流卡 live overlay（周期取正源 + 活动轨匹配，AtPoller 兜底轮询带退避）；
 *   - 房内阻塞条（待决策池 interrupt 源 sync + 当前房间投影推送，AtPending 单一池）；
 *   - goal loop 状态（worker 探测 / 轮询启停 / 状态拉取）；
 *   - 成员单聊（worker 走既有 DM 房间，其余 openDm，换窗入新房间）。
 * 形态对齐 ChatRoomData.ets 模块函数先例：显式 ctx（RoomOpsCtx）+ 写回通道 sinks（RoomSinks）。
 * AtPoller 退避返回值与原实现 1:1：true = 成功或守卫跳过（不计失败），false = 请求失败（下轮间隔 ×2）。
 * 依赖：ChatRoomCtx（ctx/sinks 类型，叶）、ChatRoomMsgRepo（commitRowsCore）、
 * ChatRoomOps（handleNotFoundCore）；壳接线 onConnReady → setupLoopWorkerCore + startPollerCore、
 * onConnLost → stopPollersCore（原 refreshConnection 内 setupLoopWorker/startPoller 位）。
 */
import { t } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import {
  clearRoomUnread,
  refreshRooms,
  AtRoomFrame
} from '../../services/AtLive';
import {
  RoomMessage,
  RoomMessagesPage,
  MarkReadResult,
  fetchRoomMessages,
  markRoomRead,
  openDm,
  fetchWorkerLoopStatus,
  sseFrameToMessage,
  mergeForward,
  mergeForwardLive,
  setCachedMessages
} from '../../services/AtChat';
import {
  fetchWorkflowProjects,
  liveOverlayFromEvent,
  WfLoadResult,
  WfLiveOverlay,
  WorkflowEvent,
  activityProjectFor
} from '../../services/AtWorkflow';
import {
  wfRunIdOf,
  POLL_MS,
  POLL_SOON_MS,
  WF_LIVE_POLL_MS
} from '../../components/ChatRoomData';
import { ChatRoomParam } from '../../services/AppEvents';
import { rememberPage } from '../../services/LastPage';
import { swapRoute } from '../../services/NavPush';
import { AtPoller } from '../../services/AtPoller';
import {
  PendingItem,
  getPendingItems,
  ensurePendingLoaded,
  syncPendingFromWorkflow
} from '../../services/AtPending';
import { RoomOpsCtx, runWithCap, roomStorageAcctOf } from './ChatRoomCtx';
import { commitRowsCore } from './ChatRoomMsgRepo';
import { handleNotFoundCore } from './ChatRoomOps';

// ==================== 轮询（6s 兜底通道，SSE 为主）====================

// 轮询本体复用 pollMessagesCore（schedulePollSoonCore 的 600ms 即时补轮询也走它）
export function startPollerCore(ctx: RoomOpsCtx): void {
  if (ctx.poller !== null) {
    return;
  }
  const p: AtPoller = new AtPoller((): Promise<boolean> => {
    return pollMessagesCore(ctx);
  }, POLL_MS);
  ctx.poller = p;
  p.start();
}

// 轮询族停止统一出口（消息 poller + goal loop poller）：conn 丢失 / 退页时调用
export function stopPollersCore(ctx: RoomOpsCtx): void {
  stopLoopPollCore(ctx);
  if (ctx.poller !== null) {
    ctx.poller.stop();
    ctx.poller = null;
  }
}

// 返回值喂 AtPoller 退避：true = 成功或守卫跳过（不计失败），false = 请求失败（下轮间隔 ×2）
export async function pollMessagesCore(ctx: RoomOpsCtx): Promise<boolean> {
  const c: AtConnection | null = ctx.conn;
  if (c === null || ctx.polling || ctx.getLoading()) {
    return true;
  }
  ctx.polling = true;
  try {
    // 增量轮询窗口（limit 10）：只追新消息，end token 不参与翻历史
    // 并发上限护栏（M2r）：补轮询与首载 / 翻历史 / 校准叠发时在飞 ≤4
    const page = await runWithCap<RoomMessagesPage>((): Promise<RoomMessagesPage> =>
      fetchRoomMessages(c, ctx.roomId, 10, '', roomStorageAcctOf(ctx)));
    if (page.error === 'not_found') {
      handleNotFoundCore(ctx);
      return true;
    }
    if (page.error.length > 0) {
      return false;
    }
    ctx.olderAvailable = page.end.length > 0;
    const before: number = ctx.messages.length;
    // 流式合并：同 id 内容变化（thinking 累计 / 编辑 / 撤回）原地替换 + 尾部追加
    const live = mergeForwardLive(ctx.messages, page.messages);
    ctx.messages = live.merged;
    const grew: boolean = ctx.messages.length > before;
    if (grew || live.changed) {
      const n: number = ctx.messages.length - before;
      setCachedMessages(ctx.roomId, ctx.history !== null ? ctx.history.cursor : page.end, ctx.messages);
      commitRowsCore(ctx);
      if (n > 0) {
        appendSettledCore(ctx, n);
        markCurrentReadCore(ctx);
      }
    }
    return true;
  } catch (e) {
    // 轮询失败静默：SSE 主通道兜底（失败计数由 poller 侧承担）
    return false;
  } finally {
    ctx.polling = false;
  }
}

// SSE 主通道：帧到达 → 本地成形消息并入窗；无法成形即时补轮询取权威窗口
export function roomFrameArrivedCore(ctx: RoomOpsCtx, f: AtRoomFrame): void {
  if (f.roomId !== ctx.roomId) {
    return;
  }
  const m = sseFrameToMessage(f.event);
  if (m === null) {
    // 帧无法本地成形（工具事件等）→ 即时补一次轮询取权威窗口
    schedulePollSoonCore(ctx);
    return;
  }
  const before: number = ctx.messages.length;
  ctx.messages = mergeForward(ctx.messages, [m]);
  const grew: boolean = ctx.messages.length > before;
  if (grew) {
    setCachedMessages(ctx.roomId, ctx.history !== null ? ctx.history.cursor : '', ctx.messages);
  }
  commitRowsCore(ctx);
  if (grew) {
    appendSettledCore(ctx, 1);
    markCurrentReadCore(ctx);
  }
}

// 600ms 即时补轮询（SSE 帧无法本地成形后；幂等守卫：已有在途不重排）
export function schedulePollSoonCore(ctx: RoomOpsCtx): void {
  if (ctx.pollSoonTimer >= 0) {
    return;
  }
  ctx.pollSoonTimer = setTimeout((): void => {
    ctx.pollSoonTimer = -1;
    void pollMessagesCore(ctx);
  }, POLL_SOON_MS);
}

// 新消息到达：贴底跟随（List 侧回底滚动自带 atBottom / 触摸冻结双守卫——划离底部时
// 不拽阅读位置，置底按钮自动出现；点按钮 jumpToBottom 平滑回底并恢复跟随）。
// n 透传壳侧：划离底部期间累计「N 条新消息」徽章（Web useStickToBottom.unread 同款）
export function appendSettledCore(ctx: RoomOpsCtx, n: number): void {
  ctx.onSettledScroll(n);
}

// 他人新消息即已读（eventId 去重，best-effort）
export function markCurrentReadCore(ctx: RoomOpsCtx): void {
  const c: AtConnection | null = ctx.conn;
  if (c === null) {
    return;
  }
  const last: RoomMessage | null = ctx.messages.length > 0 ? ctx.messages[ctx.messages.length - 1] : null;
  if (last === null || last.sender === ctx.userId) {
    return;
  }
  const key: string = `${ctx.roomId}:${last.eventId}`;
  if (key === ctx.lastReadKey) {
    return;
  }
  ctx.lastReadKey = key;
  void markRoomRead(c, ctx.roomId, last.eventId).then((res: MarkReadResult | null): void => {
    if (res !== null && res.ok) {
      clearRoomUnread(ctx.roomId);
    }
  });
}

// ==================== 工作流卡 live overlay ====================

// 工作流卡 overlay 兜底轮询：conn 为空时 runFn 守卫跳过（不退避），语义同原 setInterval
export function startWfLiveCore(ctx: RoomOpsCtx): void {
  if (ctx.wfLivePoller !== null) {
    return;
  }
  ctx.wfLivePoller = new AtPoller((): Promise<boolean> => {
    return tickWfLiveCore(ctx);
  }, WF_LIVE_POLL_MS);
  ctx.wfLivePoller.start();
}

// 退页：停兜底轮询并清 overlay（下一房间重建）
export function stopWfLiveCore(ctx: RoomOpsCtx): void {
  if (ctx.wfLivePoller !== null) {
    ctx.wfLivePoller.stop();
    ctx.wfLivePoller = null;
  }
  ctx.wfLive.clear();
}

// ==================== 房内阻塞条（待决策池 interrupt 投影） ====================

// 待决策池 → 当前房间 interrupt 项 → sink 写壳 @State（房内阻塞条数据源）。
// 池为 AtPending 模块单例（KV 持久；tickWfLiveCore 每轮 interrupt 源 sync 保鲜），
// 提交后本地 resolve 的即时刷新也走本函数（重读池）。
export function pushPendingBarCore(ctx: RoomOpsCtx): void {
  const list: PendingItem[] = [];
  const all: PendingItem[] = getPendingItems();
  for (const it of all) {
    if (it.kind === 'interrupt' && it.roomId.length > 0 && it.roomId === ctx.roomId) {
      list.push(it);
    }
  }
  ctx.sinks.setPendingInterrupts(list);
}

// conn 就绪首推：poller 首拍在 ~30s 后，进房间时池内既有项（含跨重启 KV 恢复）须立即可见
export async function pushPendingBarAsyncCore(ctx: RoomOpsCtx): Promise<void> {
  await ensurePendingLoaded();
  pushPendingBarCore(ctx);
}

// 周期取正源（30s 模块缓存兜底，工作流页签与本页签共享同一缓存）：
// ① 屏内工作流卡 overlay 指纹变化 → 行 key 刷新；
// ② 同时算当前房间匹配的活动项目（活动轨）——匹配依赖房间名（TASK:/Project:
//    命名源），须每次取数后重算；查询失败保持上一态防误隐；
// ③ interrupt 源同步进待决策池 + 房内阻塞条投影（取数失败不 sync，保旧待办）
// 返回值喂 AtPoller 退避：守卫跳过 true；apiOk=false（端点失败）计失败 false
export async function tickWfLiveCore(ctx: RoomOpsCtx): Promise<boolean> {
  if (ctx.wfLiveBusy) {
    return true;
  }
  const c: AtConnection | null = ctx.conn;
  if (c === null) {
    return true;
  }
  const runIds: string[] = [];
  for (const m of ctx.messages) {
    const rid: string = wfRunIdOf(m);
    if (rid.length > 0 && !runIds.includes(rid)) {
      runIds.push(rid);
    }
  }
  ctx.wfLiveBusy = true;
  const acct: string = roomStorageAcctOf(ctx);
  try {
    const res: WfLoadResult = await fetchWorkflowProjects(c, false);
    if (!res.apiOk) {
      return false;
    }
    // 切换窗口：旧账号请求迟到 → 不写待办池、不更新当前房间活动轨（防旧项目名/状态串入）
    if (acct !== roomStorageAcctOf(ctx)) {
      return false;
    }
    await syncPendingFromWorkflow(res.events, acct);
    pushPendingBarCore(ctx);
    const proj: WorkflowEvent | null = activityProjectFor(ctx.roomId, ctx.roomName, '', res.events);
    const prev: WorkflowEvent | null = ctx.getActivityProject();
    if ((proj === null) !== (prev === null)
      || (proj !== null && prev !== null && proj.runId !== prev.runId)) {
      ctx.sinks.setActivityProject(proj);
    }
    const next: Map<string, WfLiveOverlay> = new Map();
    if (runIds.length > 0) {
      for (const ev of res.events) {
        if (runIds.includes(ev.runId)) {
          next.set(ev.runId, liveOverlayFromEvent(ev));
        }
      }
    }
    if (next.size !== ctx.wfLive.size) {
      ctx.wfLive = next;
      commitRowsCore(ctx);
      return true;
    }
    let changed: boolean = false;
    next.forEach((ov: WfLiveOverlay, rid: string): void => {
      const cur: WfLiveOverlay | undefined = ctx.wfLive.get(rid);
      if (cur === undefined || cur.status !== ov.status || cur.ts !== ov.ts) {
        changed = true;
      }
    });
    if (changed) {
      ctx.wfLive = next;
      commitRowsCore(ctx);
    }
    return true;
  } finally {
    ctx.wfLiveBusy = false;
  }
}

// ==================== 循环（goal loop）状态 ====================

export function setupLoopWorkerCore(ctx: RoomOpsCtx): void {
  // 循环（goal loop）状态归属原按 worker 组判断「本房恰好 1 个 worker 才轮询/显 chip」；
  // worker 组无数据源（恒空）→ 无法归属到单一 worker，恒不显/不轮询
  // （与清理前 groups 恒空的实际行为一致）。
  ctx.loopWorkerName = '';
  ctx.lastLoopSig = '';
  stopLoopPollCore(ctx);
}

export function stopLoopPollCore(ctx: RoomOpsCtx): void {
  if (ctx.loopPoller !== null) {
    ctx.loopPoller.stop();
    ctx.loopPoller = null;
  }
}

// 返回值喂 AtPoller 退避：fetchWorkerLoopStatus 内部吞错返 null（守卫跳过语义），
// 仅未预期异常计失败
export async function pollLoopCore(ctx: RoomOpsCtx): Promise<boolean> {
  const c: AtConnection | null = ctx.conn;
  if (c === null || ctx.loopWorkerName.length === 0) {
    return true;
  }
  try {
    const st = await fetchWorkerLoopStatus(c, ctx.loopWorkerName, `matrix:${ctx.roomId}`);
    if (st === null) {
      ctx.sinks.setLoopState('');
      ctx.sinks.setLoopModeName('');
      return true;
    }
    const modeName: string = st.mode !== null ? st.mode.name : '';
    const sig: string = `${st.state}|${modeName}`;
    if (sig === ctx.lastLoopSig) {
      return true;
    }
    ctx.lastLoopSig = sig;
    ctx.sinks.setLoopState(st.state);
    ctx.sinks.setLoopModeName(modeName);
    return true;
  } catch (e) {
    // 状态拉取失败不改变现有展示
    return false;
  }
}

// ==================== 成员单聊 ====================

// 点成员 = 与该成员单聊（worker 走既有 DM 房间，其余走 openDm）
export async function handleDmCore(ctx: RoomOpsCtx, mxid: string): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  const st: NavPathStack | null = ctx.stack;
  if (c === null || st === null) {
    return;
  }
  let targetRoom: string = '';
  // 原 worker 组 worker→room 快捷映射无数据源（恒空）→ 统一走 openDm
  try {
    const res = await openDm(c, mxid);
    if (!res.ok || res.roomId.length === 0) {
      ctx.sinks.toast(t($r('app.string.at_chat_action_failed')));
      return;
    }
    targetRoom = res.roomId;
    void refreshRooms(true);
  } catch (e) {
    ctx.sinks.toast(t($r('app.string.at_chat_action_failed')));
    return;
  }
  const param: ChatRoomParam = { stack: st, roomId: targetRoom, jumpEventId: '' };
  // 分栏下切走页签再切回来要能放回这个房间（services/LastPage）
  rememberPage(1, 'chatroom', targetRoom);
  // 房间内开私聊/跳另一房 = 换窗（同名家族只留一份：右栏不叠页、返回回列表）
  swapRoute(st, 'chatroom', param);
}
