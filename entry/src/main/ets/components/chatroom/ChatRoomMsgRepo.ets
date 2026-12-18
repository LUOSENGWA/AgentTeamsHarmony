/*
 * ChatRoomPane 拆分：消息仓库纯逻辑簇（自原 ChatRoomPane.ets 方法体搬运，
 * 经 ChatRoomOps 过渡）。
 *   - 行构建与增量提交 / 线程（话题）面板 / 渲染窗本地揭示 / 原消息走页（本地 + 网络）/ 扩窗；
 *   - 发送管线（文本 / 编辑 / 产物验收 / 重试 / 乐观行结算）/ 引用工作区文件 / 附件与拖拽文件；
 *   - Worker 三态会话灯与 workflow live 指纹（行级派生，tick 主体在 ChatRoomWf）。
 * 形态对齐 ChatRoomData.ets 模块函数先例：显式 ctx（RoomOpsCtx）+ sinks 回写壳 @State。
 * 依赖：ChatRoomCtx（ctx/sinks 类型，叶）。
 */
import { common } from '@kit.AbilityKit';
import { uniformTypeDescriptor, unifiedDataChannel } from '@kit.ArkData';
import { t } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { bumpRoomActivity } from '../../services/AtLive';
import {
  RoomMessage,
  RoomMessagesPage,
  SendMention,
  emptyRoomMessage,
  PAGE_SIZE,
  RoomHistory,
  setCachedMessages,
  fetchRoomMessages,
  fetchRoomMessagesLocal,
  sendRoomMessage,
  sendRoomMessageEdit,
  deliverableName,
  deliverableAcceptLine,
  deliverableReviseLine,
  sendRoomFile,
  uploadMedia,
  mentionsOf,
  txnId,
  roomReplyOf,
  mergeBackward
} from '../../services/AtChat';
import { messageExists } from '../../services/db/AtCacheStore';
import { msgKey } from '../../components/ChatRoomRows';
import {
  ChatRowItem,
  ChatRowBuildOpts,
  ChatRowsResult,
  MSG_WINDOW_LIMIT,
  ThreadPanelState,
  threadStateStore,
  memStoreKeyOf,
  buildChatRows,
  commitChatRows,
  wfRunIdOf,
  groupChatThreads,
  bodyFingerprint
} from '../../components/ChatRoomData';
import { WfLiveOverlay } from '../../services/AtWorkflow';
import { FileRef, teamNameOfRoomName } from '../../services/FileRefs';
import { fetchTeamFileText } from '../../services/AtTeamFiles';
import { pickFiles, pickFromUris, removeTemp, PickedFile } from '../../services/AttachmentPicker';
import { RoomOpsCtx, setDraftValueCore, runWithCap, roomStorageAcctOf } from './ChatRoomCtx';

// ==================== 行构建与增量提交 ====================

export function knownIdsCore(ctx: RoomOpsCtx): Set<string> {
  const s: Set<string> = new Set<string>();
  for (const m of ctx.messages) {
    s.add(m.eventId);
  }
  return s;
}

export function buildRowsCore(ctx: RoomOpsCtx): ChatRowItem[] {
  const opts: ChatRowBuildOpts = new ChatRowBuildOpts();
  opts.windowLimit = ctx.windowLimit;
  opts.pendingOriginal = ctx.pendingOriginal;
  opts.goneOriginals = ctx.goneOriginals;
  opts.olderAvailable = ctx.olderAvailable;
  opts.olderLoading = ctx.getOlderLoading();
  opts.readTs = ctx.getReadTs();
  const res: ChatRowsResult = buildChatRows(ctx.messages, ctx.getHideTools(), ctx.getHighlight(),
    ctx.getActiveThread(), (m: RoomMessage): string => wfLiveKeyOfCore(ctx, m), opts);
  ctx.hiddenCount = res.hiddenCount;
  ctx.threadRepliesOf = res.repliesOf;
  // 发送者 Worker 会话灯态回填（byMxid 派生）并进 sig：灯态翻转 → 单行 onDataChange 重渲
  for (const it of res.rows) {
    if (it.kind === 'msg') {
      it.workerState = stateOfCore(ctx, it.msg.sender);
      it.sig += ':ws:' + it.workerState;
    }
  }
  return res.rows;
}

// 增量提交（对齐 Web 三路 diff，纯逻辑在 ChatRoomData.commitChatRows）+ 线程面板数据源同步
export function commitRowsCore(ctx: RoomOpsCtx, mode: 'auto' | 'back' = 'auto'): void {
  const rows: ChatRowItem[] = buildRowsCore(ctx);
  commitChatRows(ctx.source, rows, mode);
  // 空态分档写回：行 0 ↔ 非 0 翻转驱动壳空态卡分支（新消息到达 / 首载 0 条均经此提交）
  ctx.sinks.setBodyEmpty(rows.length === 0);
  syncThreadSourceCore(ctx);
}

// ==================== 线程（话题）面板 ====================

// 线程面板数据源：[根] + 该根下的回复；msgKey 逐行 join 做指纹，无变化不重灌（避免无谓整列重渲）
export function syncThreadSourceCore(ctx: RoomOpsCtx): void {
  if (ctx.getActiveThread().length === 0) {
    if (ctx.threadSource.totalCount() > 0) {
      ctx.threadSigLast = '';
      ctx.threadSource.reload([]);
    }
    return;
  }
  const arr: RoomMessage[] = [];
  const root: RoomMessage | null = threadRootCore(ctx);
  if (root !== null) {
    arr.push(root);
  }
  const rs: RoomMessage[] | undefined = ctx.threadRepliesOf.get(ctx.getActiveThread());
  if (rs !== undefined) {
    for (const m of rs) {
      arr.push(m);
    }
  } else {
    for (const m of ctx.messages) {
      if (m.reply !== null && m.reply.eventId === ctx.getActiveThread()) {
        arr.push(m);
      }
    }
  }
  let sig: string = ctx.getActiveThread();
  for (const m of arr) {
    // 灯态进指纹：线程面板内行 workerState 翻转 → 整列重灌（列短，代价可忽略）
    // body 指纹：同 id 内容变化（流式 thinking / 编辑）→ 面板重灌
    sig += `\n${msgKey(m)}:${stateOfCore(ctx, m.sender)}:${bodyFingerprint(m.body)}`;
  }
  if (sig !== ctx.threadSigLast) {
    ctx.threadSigLast = sig;
    ctx.threadSource.reload(arr);
  }
}

export function threadRootCore(ctx: RoomOpsCtx): RoomMessage | null {
  for (const m of ctx.messages) {
    if (m.eventId === ctx.getActiveThread()) {
      return m;
    }
  }
  return null;
}

export function openThreadCore(ctx: RoomOpsCtx, eventId: string): void {
  if (eventId.length === 0) {
    return;
  }
  ctx.sinks.setActiveThread(eventId);
  ctx.threadSigLast = '';
  syncThreadSourceCore(ctx);
  persistThreadCore(ctx);
  // 线程开 →「查看中」行态翻转（sig 变化触发该行 onDataChange + keyGenerator 加 :ta 重建）
  commitRowsCore(ctx);
  // 窄/宽屏同一入口：半模态（窄屏底部形态 / 宽屏居中形态，moduleSheetOptions 按宿主宽选档）
  ctx.sinks.setThreadSheet(true);
}

export function closeThreadCore(ctx: RoomOpsCtx): void {
  ctx.sinks.setActiveThread('');
  ctx.sinks.setThreadSheet(false);
  persistThreadCore(ctx);
  // 线程关 → 行态复位
  commitRowsCore(ctx);
}

export function persistThreadCore(ctx: RoomOpsCtx): void {
  const st: ThreadPanelState = new ThreadPanelState();
  st.thread = ctx.getActiveThread();
  threadStateStore.set(memStoreKeyOf(roomStorageAcctOf(ctx), ctx.roomId), st);
}

// 首载后恢复上次话题（根不在当前窗口 → 丢弃，防鬼影）；只恢复「查看中」行态，不自动弹面板
export function restoreThreadStateCore(ctx: RoomOpsCtx): void {
  const st: ThreadPanelState | undefined = threadStateStore.get(memStoreKeyOf(roomStorageAcctOf(ctx), ctx.roomId));
  if (st === undefined) {
    return;
  }
  if (st.thread.length > 0) {
    ctx.sinks.setActiveThread(st.thread);
  }
  if (ctx.getActiveThread().length > 0 && threadRootCore(ctx) === null) {
    ctx.sinks.setActiveThread('');
  }
  if (ctx.getActiveThread().length > 0) {
    // 首载提交发生在恢复之前 → 恢复出话题时补一次提交翻转「查看中」行态
    commitRowsCore(ctx);
  }
  syncThreadSourceCore(ctx);
}

// 渲染窗本地揭示（只增不缩）：300ms 限速防 onScroll 高频级联（ChatRoomList 调用）
export function revealWindowCore(ctx: RoomOpsCtx, anchorKey: string): void {
  if (ctx.hiddenCount <= 0) {
    return;
  }
  const now: number = Date.now();
  if (now - ctx.lastRevealTs < 300) {
    return;
  }
  ctx.lastRevealTs = now;
  ctx.windowLimit += MSG_WINDOW_LIMIT;
  commitRowsCore(ctx, 'back');
  ctx.scrollToKey(anchorKey);
}

// 本地缓存走页（原消息按需加载缓存，零网络）：以窗内最旧 ts 为界循环
// fetchRoomMessagesLocal（raw 反序列化走同一 parseChunk 聚合，与网络页渲染同构）→
// mergeBackward 去重前插入窗 → 目标入窗即 true。空页 = 本地穷尽、短页(<PAGE_SIZE) = 无后续
// 本地页，均停；上限 20 页与网络走页同口径。cursor 不推进——本地页非服务端页界，
// 游标只由网络路径 commit（推进错锚会毁后续网络翻页）
export async function walkLocalOriginalCore(ctx: RoomOpsCtx, eventId: string, anchorKey: string): Promise<boolean> {
  const storeAcct: string = roomStorageAcctOf(ctx);
  if (storeAcct.length === 0 || ctx.messages.length === 0) {
    return false;
  }
  const h: RoomHistory | null = ctx.history;
  for (let guard: number = 0; guard < 20; guard++) {
    if (ctx.messages.some((m: RoomMessage): boolean => m.eventId === eventId)) {
      return true;
    }
    const oldest: RoomMessage = ctx.messages[0];
    if (oldest.ts <= 0) {
      return false;
    }
    const local: RoomMessagesPage =
      await fetchRoomMessagesLocal(storeAcct, ctx.roomId, PAGE_SIZE, oldest.ts);
    if (local.messages.length === 0) {
      return false;
    }
    ctx.messages = mergeBackward(local.messages, ctx.messages);
    if (ctx.messages.some((m: RoomMessage): boolean => m.eventId === eventId)) {
      setCachedMessages(ctx.roomId, h !== null ? h.cursor : '', ctx.messages);
      commitRowsCore(ctx, 'back');
      ctx.scrollToKey(anchorKey);
      return true;
    }
    if (local.messages.length < PAGE_SIZE) {
      return false;
    }
    setCachedMessages(ctx.roomId, h !== null ? h.cursor : '', ctx.messages);
    commitRowsCore(ctx, 'back');
    ctx.scrollToKey(anchorKey);
  }
  return ctx.messages.some((m: RoomMessage): boolean => m.eventId === eventId);
}

// 引用条「加载原消息」：本地缓存优先（PK 点查预检 + 本地走页，命中零网络），miss 回落网络走页；
// 找到即扩窗覆盖 + 高亮跳转；走空即「不在可加载历史」
export async function loadOriginalForCore(ctx: RoomOpsCtx, eventId: string): Promise<void> {
  const h: RoomHistory | null = ctx.history;
  if (h === null || ctx.getOlderLoading() || ctx.getLoading() || ctx.locating) {
    return;
  }
  ctx.pendingOriginal = eventId;
  h.setBusy(true);
  const anchorKey: string = ctx.getAnchorKey();
  commitRowsCore(ctx, 'back');
  ctx.scrollToKey(anchorKey);
  let found: RoomMessage | null = null;
  try {
    // 本地缓存优先：PK 点查预检「原消息是否已落本地库」，命中走本地走页——
    // 用户曾上翻过的原消息零网络入窗；miss/本地穷尽 → 回落网络走页（语义不变）
    const storeAcct: string = roomStorageAcctOf(ctx);
    if (storeAcct.length > 0 &&
      await messageExists(storeAcct, ctx.roomId, eventId)) {
      if (await walkLocalOriginalCore(ctx, eventId, anchorKey)) {
        for (const m of ctx.messages) {
          if (m.eventId === eventId) {
            found = m;
            break;
          }
        }
      }
    }
    if (found === null) {
      for (let guard: number = 0; guard < 20 && found === null; guard++) {
        if (ctx.messages.some((m: RoomMessage): boolean => m.eventId === eventId)) {
          for (const m of ctx.messages) {
            if (m.eventId === eventId) {
              found = m;
              break;
            }
          }
          break;
        }
        if (h.cursor.length === 0 || !ctx.olderAvailable) {
          break;
        }
        const res = await h.walkFrom(ctx.roomId, knownIdsCore(ctx));
        ctx.messages = mergeBackward(res.older, ctx.messages);
        const advanced: boolean = res.page.end.length > 0 && res.page.end !== h.cursor;
        if (advanced) {
          h.commit(ctx.roomId, res.page.end);
        }
        ctx.olderAvailable = advanced;
        setCachedMessages(ctx.roomId, h.cursor, ctx.messages);
        commitRowsCore(ctx, 'back');
        ctx.scrollToKey(anchorKey);
      }
    }
  } catch (e) {
    // 走页失败（本地或网络）按未找到处理（banner 转 gone，可重试路径保留在滚动加载）
  }
  ctx.pendingOriginal = '';
  h.setBusy(false);
  // 线程面板内触发：先收面板再定位，否则主列表被 sheet 盖住、跳转无可见变化
  if (ctx.getThreadSheet()) {
    closeThreadCore(ctx);
  }
  if (found !== null) {
    expandWindowToCore(ctx, eventId);
    setTimeout((): void => {
      ctx.sinks.onJumpCmd(eventId);
    }, 60);
  } else {
    ctx.goneOriginals.add(eventId);
    commitRowsCore(ctx);
    ctx.sinks.onJumpCmd(eventId);
  }
}

// 扩窗覆盖目标（窗口只增）：目标在顶层索引 P、共 N 条顶层时，窗口保留最近 windowLimit 条
// → 需 windowLimit ≥ N−P，按 P/N 直算直设（旁路期间 hiddenCount=0 不可依赖）
export function expandWindowToCore(ctx: RoomOpsCtx, eventId: string): void {
  const grouped = groupChatThreads(ctx.messages);
  const tops: RoomMessage[] = grouped.tops;
  const nTops: number = tops.length;
  let pTop: number = -1;
  for (let i = 0; i < nTops; i++) {
    if (tops[i].eventId === eventId) {
      pTop = i;
      break;
    }
  }
  if (pTop >= 0 && nTops - pTop > ctx.windowLimit) {
    ctx.windowLimit = nTops - pTop;
    commitRowsCore(ctx);
  }
}

// ==================== Worker 三态会话灯 ====================

// 指定 Worker 的三态灯（AtWorkerSession 派生；''=非 worker / 无状态）
export function stateOfCore(ctx: RoomOpsCtx, mxid: string): string {
  const v: Object = ctx.getSessionStates().byMxid[mxid];
  return typeof v === 'string' ? v as string : '';
}

// live 指纹进行 key：overlay 的 status/ts 一变，该行 key 变、LazyForEach 重建该行
export function wfLiveKeyOfCore(ctx: RoomOpsCtx, m: RoomMessage): string {
  const rid: string = wfRunIdOf(m);
  if (rid.length === 0) {
    return '';
  }
  const ov: WfLiveOverlay | undefined = ctx.wfLive.get(rid);
  if (ov === undefined) {
    return '';
  }
  return `:L${ov.status}|${ov.ts}`;
}

export function wfLiveOfCore(ctx: RoomOpsCtx, m: RoomMessage): WfLiveOverlay | null {
  const rid: string = wfRunIdOf(m);
  if (rid.length === 0) {
    return null;
  }
  const ov: WfLiveOverlay | undefined = ctx.wfLive.get(rid);
  return ov !== undefined ? ov : null;
}

// ==================== 发送 ====================

// 线程面板发送（乐观行带 reply=根）：成功返回 true 清草稿
export async function sendThreadMessageCore(ctx: RoomOpsCtx, text: string): Promise<boolean> {
  const c: AtConnection | null = ctx.conn;
  if (c === null || ctx.getSendBusy() || ctx.getAttachBusy()) {
    return false;
  }
  const body: string = text.trim();
  const root: RoomMessage | null = threadRootCore(ctx);
  if (body.length === 0 || root === null) {
    return false;
  }
  const pm: RoomMessage = emptyRoomMessage();
  pm.eventId = 'pending-' + txnId('me');
  pm.sender = ctx.userId;
  pm.ts = Date.now();
  pm.body = body;
  pm.pending = true;
  pm.reply = roomReplyOf(root);
  ctx.messages = ctx.messages.concat([pm]);
  commitRowsCore(ctx);
  // 刚发送的消息必须可见 → 强制置底（force 绕过 atBottom 守卫，对齐参照发送路径）
  ctx.sinks.bumpForceScroll();
  // 发送即时 bump：房间列表按 lastTs 重排须即时生效（不等 settle 回执，观感「排序不生效」）
  bumpRoomActivity(ctx.roomId, pm.body, pm.sender);
  ctx.sinks.setSendBusy(true);
  let ok: boolean = false;
  try {
    // 线程回复走 m.thread（优先于 m.in_reply_to）：服务端按线程归线，
    // 乐观行 reply=根 只供本地呈现，Web 端 sendRoomMessage 同序
    const eid: string = await sendRoomMessage(c, ctx.roomId, body, null, mentionsOf(body, ctx.members), [], root.eventId);
    settlePendingCore(ctx, pm, eid);
    commitRowsCore(ctx);
    await refreshWindowCore(ctx);
    ok = true;
  } catch (e) {
    pm.pending = false;
    pm.failed = true;
    ctx.messages = ctx.messages.slice();
    commitRowsCore(ctx);
    ctx.sinks.toast(t($r('app.string.at_chat_send_failed')));
  }
  ctx.sinks.setSendBusy(false);
  return ok;
}

// 乐观 pending 行结算：权威同 id 已入窗 → 删乐观行（refreshWindow 再合权威内容）；
// 权威行尚未入窗 → 乐观行原地换 id 并撤 pending 位（后续 merge 按同 id 原地换，不残留双气泡）
export function settlePendingCore(ctx: RoomOpsCtx, pm: RoomMessage, eventId: string): void {
  if (eventId.length === 0) {
    return;
  }
  // 发送成功咽喉（三条文本路径共用）：本地 bump 房间活动量，会话列表即时重排
  bumpRoomActivity(ctx.roomId, pm.body, pm.sender);
  let hasAuth: boolean = false;
  for (const m of ctx.messages) {
    if (m.eventId === eventId) {
      hasAuth = true;
      break;
    }
  }
  if (hasAuth) {
    const out: RoomMessage[] = [];
    for (const m of ctx.messages) {
      if (m.eventId !== pm.eventId) {
        out.push(m);
      }
    }
    ctx.messages = out;
  } else {
    pm.eventId = eventId;
    pm.pending = false;
    ctx.messages = ctx.messages.slice();
  }
}

export async function handleSendCore(ctx: RoomOpsCtx): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  if (c === null || ctx.getSendBusy() || ctx.getAttachBusy()) {
    return;
  }
  const text: string = ctx.getDraft().trim();
  if (text.length === 0 && ctx.getFileRefs().length === 0) {
    return;
  }
  // 编辑分支（m.replace）：成功才退编辑态清草稿，失败保留草稿与编辑态（Web 同款）
  if (ctx.getEditing() !== null) {
    const target: RoomMessage = ctx.getEditing() as RoomMessage;
    ctx.sinks.setSendBusy(true);
    try {
      await sendRoomMessageEdit(c, ctx.roomId, target.eventId, text);
      ctx.sinks.setEditing(null);
      setDraftValueCore(ctx, '');
      await refreshWindowCore(ctx);
    } catch (e) {
      ctx.sinks.toast(t($r('app.string.at_chat_action_failed')));
    }
    ctx.sinks.setSendBusy(false);
    return;
  }
  const reply: RoomMessage | null = ctx.getReplyTo();
  const mentions: SendMention[] = mentionsOf(text, ctx.members);
  const refs: FileRef[] = ctx.getFileRefs();
  // 乐观回显（pending 行带 reply——与 Web 口径一致；成功后 settle 结算、失败转 failed 行）；
  // 成功才清草稿/回复/引用，失败保留可重发（Web 同款）
  const pm: RoomMessage = emptyRoomMessage();
  pm.eventId = 'pending-' + txnId('me');
  pm.sender = ctx.userId;
  pm.ts = Date.now();
  pm.body = text;
  pm.pending = true;
  if (refs.length > 0) {
    pm.fileRefs = refs;
  }
  if (reply !== null) {
    pm.reply = roomReplyOf(reply);
  }
  ctx.messages = ctx.messages.concat([pm]);
  commitRowsCore(ctx);
  // 刚发送的消息必须可见 → 强制置底（force 绕过 atBottom 守卫，对齐参照发送路径）
  ctx.sinks.bumpForceScroll();
  // 发送即时 bump：房间列表按 lastTs 重排须即时生效（不等 settle 回执，观感「排序不生效」）
  bumpRoomActivity(ctx.roomId, pm.body, pm.sender);
  ctx.sinks.setSendBusy(true);
  try {
    const eid: string = await sendRoomMessage(c, ctx.roomId, text, reply, mentions, refs);
    ctx.sinks.setReplyTo(null);
    ctx.sinks.setMentionCands([]);
    ctx.sinks.setMentionTargets([]);
    setDraftValueCore(ctx, '');
    ctx.sinks.setFileRefs([]);
    settlePendingCore(ctx, pm, eid);
    ctx.sinks.setReadTs(Date.now());
    commitRowsCore(ctx);
    await refreshWindowCore(ctx);
  } catch (e) {
    pm.pending = false;
    pm.failed = true;
    ctx.messages = ctx.messages.slice();
    commitRowsCore(ctx);
    ctx.sinks.toast(t($r('app.string.at_chat_send_failed')));
  }
  ctx.sinks.setSendBusy(false);
}

// 产物验收（对齐 Web RoomChat handleDeliverable）：
// 接受 → 确认消息；修改意见 → 意见消息（文案含 Agent 侧识别锚点，见 AtChat）
export async function handleDeliverableCore(ctx: RoomOpsCtx, m: RoomMessage, action: string, note: string): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  if (c === null || ctx.getSendBusy() || ctx.getAttachBusy()) {
    return;
  }
  const name: string = deliverableName(m);
  const line: string = action === 'accept'
    ? deliverableAcceptLine(name)
    : deliverableReviseLine(name, note.length > 0 ? note : t($r('app.string.at_chat_dlv_redeliver')));
  // 乐观回显 + 真实发送（与发送键同路径：settle 结算 / 失败转 failed 行可重试）
  const pm: RoomMessage = emptyRoomMessage();
  pm.eventId = 'pending-' + txnId('me');
  pm.sender = ctx.userId;
  pm.ts = Date.now();
  pm.body = line;
  pm.pending = true;
  ctx.messages = ctx.messages.concat([pm]);
  commitRowsCore(ctx);
  // 验收消息同样强制置底（刚发出的确认/意见必须可见）
  ctx.sinks.bumpForceScroll();
  // 发送即时 bump（同文本发送路径口径）
  bumpRoomActivity(ctx.roomId, pm.body, pm.sender);
  ctx.sinks.setSendBusy(true);
  try {
    const eid: string = await sendRoomMessage(c, ctx.roomId, line, null, mentionsOf(line, ctx.members));
    settlePendingCore(ctx, pm, eid);
    ctx.sinks.setReadTs(Date.now());
    commitRowsCore(ctx);
    await refreshWindowCore(ctx);
  } catch (e) {
    pm.pending = false;
    pm.failed = true;
    ctx.messages = ctx.messages.slice();
    commitRowsCore(ctx);
    ctx.sinks.toast(t($r('app.string.at_chat_send_failed')));
  }
  ctx.sinks.setSendBusy(false);
}

// 发送后权威窗口回刷：同 eventId 原地替换（编辑/撤回/表情），新事件追加
export async function refreshWindowCore(ctx: RoomOpsCtx): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  if (c === null) {
    return;
  }
  try {
    // 并发上限护栏（M2r）：校准回刷与首载/翻历史/补轮询同源叠发时在飞 ≤4
    const page = await runWithCap<RoomMessagesPage>((): Promise<RoomMessagesPage> =>
      fetchRoomMessages(c, ctx.roomId, PAGE_SIZE, '', roomStorageAcctOf(ctx)));
    if (page.error.length > 0) {
      return;
    }
    const out: RoomMessage[] = [];
    const idxOf: Map<string, number> = new Map<string, number>();
    for (let i = 0; i < ctx.messages.length; i++) {
      out.push(ctx.messages[i]);
      idxOf.set(ctx.messages[i].eventId, i);
    }
    for (const m of page.messages) {
      const idx: number | undefined = idxOf.get(m.eventId);
      if (idx !== undefined) {
        out[idx] = m;
      } else {
        out.push(m);
        idxOf.set(m.eventId, out.length - 1);
      }
    }
    // 网络页为准 + 本地独有事件保留（同 id 原地替换、新事件追加）；ts 稳定排序
    // （parseChunk 同款口径）：常规窗口本已升序为 no-op，仅修正本地页缺口场景的尾部乱序
    out.sort((a: RoomMessage, b: RoomMessage): number => a.ts - b.ts);
    ctx.messages = out;
    // 首窗走本地命中（无更早游标）→ 校准回填游标（commit 的「首窗重建」语义）；
    // 非空游标不覆盖（游标只沿更早推进）
    const h: RoomHistory | null = ctx.history;
    if (h !== null && h.cursor.length === 0 && page.end.length > 0) {
      h.commit(ctx.roomId, page.end);
    }
    ctx.olderAvailable = page.end.length > 0;
    setCachedMessages(ctx.roomId, ctx.history !== null ? ctx.history.cursor : page.end, out);
    commitRowsCore(ctx);
  } catch (e) {
    // 回刷失败静默：下次轮询/帧到达再合
  }
}

export async function retrySendCore(ctx: RoomOpsCtx, m: RoomMessage): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  if (c === null || !m.failed) {
    return;
  }
  const text: string = m.body;
  const list: RoomMessage[] = [];
  for (const x of ctx.messages) {
    if (x.eventId !== m.eventId) {
      list.push(x);
    }
  }
  ctx.messages = list;
  commitRowsCore(ctx);
  try {
    const mentions: SendMention[] = mentionsOf(text, ctx.members);
    await sendRoomMessage(c, ctx.roomId, text, null, mentions, m.fileRefs);
    ctx.sinks.setReadTs(Date.now());
    await refreshWindowCore(ctx);
  } catch (e) {
    const fm: RoomMessage = emptyRoomMessage();
    fm.eventId = m.eventId;
    fm.sender = m.sender;
    fm.ts = m.ts;
    fm.body = text;
    fm.msgtype = m.msgtype;
    fm.filename = m.filename;
    fm.url = m.url;
    fm.fileRefs = m.fileRefs;
    fm.pending = false;
    fm.failed = true;
    ctx.messages = ctx.messages.concat([fm]);
    commitRowsCore(ctx);
    ctx.sinks.toast(t($r('app.string.at_chat_send_failed')));
  }
}

// ==================== 引用工作区文件（#87，仅 Team 房） ====================

// 打开文件选择器（openSeq 自增：面板实例复用时重置导航与勾选）
export function openRefPickerCore(ctx: RoomOpsCtx): void {
  if (teamNameOfRoomName(ctx.roomName).length === 0) {
    return;
  }
  if (!ctx.refPickerGate.request()) {
    return;
  }
  ctx.sinks.bumpRefPickerSeq();
  ctx.sinks.setRefPickerShown(true);
}

// 消息 chip 点击 → 拉取文本开预览（512KB / 二进制由服务端 413/415 拒绝）
export async function openRefPreviewCore(ctx: RoomOpsCtx, ref: FileRef): Promise<void> {
  if (!ctx.refPreviewGate.request()) {
    return;
  }
  ctx.sinks.setRefPreviewName(ref.name);
  ctx.sinks.setRefPreviewText('');
  ctx.sinks.setRefPreviewError('');
  ctx.sinks.setRefPreviewLoading(true);
  ctx.sinks.setRefPreviewShown(true);
  const c: AtConnection | null = ctx.conn;
  const team: string = teamNameOfRoomName(ctx.roomName);
  if (c === null || team.length === 0) {
    ctx.sinks.setRefPreviewLoading(false);
    ctx.sinks.setRefPreviewError(t($r('app.string.at_filerefs_preview_unavailable')));
    return;
  }
  try {
    ctx.sinks.setRefPreviewText(await fetchTeamFileText(c, team, ref.key));
  } catch (e) {
    ctx.sinks.setRefPreviewError((e as Error).message);
  }
  ctx.sinks.setRefPreviewLoading(false);
}

// 引用文件选择半模态确认：refs[] 按 key 去重合并进已选
export function refPickerConfirmCore(ctx: RoomOpsCtx, refs: FileRef[]): void {
  const prev: FileRef[] = ctx.getFileRefs();
  const merged: FileRef[] = [];
  for (const r of prev) {
    merged.push(r);
  }
  for (const r of refs) {
    let dup: boolean = false;
    for (const p of prev) {
      if (p.key === r.key) {
        dup = true;
        break;
      }
    }
    if (!dup) {
      merged.push(r);
    }
  }
  ctx.sinks.setFileRefs(merged);
}

// ==================== 附件与文件 ====================

// 附件统一出口（picker 选择与拖拽落点共用）：逐文件上传 → 发送 → 清临时文件
export async function sendPickedFilesCore(ctx: RoomOpsCtx, files: PickedFile[]): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  if (c === null || files.length === 0) {
    return;
  }
  ctx.sinks.setAttachBusy(true);
  let failed: boolean = false;
  for (const f of files) {
    try {
      const mxcUri: string = await uploadMedia(c, f);
      const msgtype: string = f.mime.startsWith('image/') ? 'm.image' : 'm.file';
      await sendRoomFile(c, ctx.roomId, mxcUri, f.name, msgtype, f.mime, 0);
      // 文件发送成功：本地 bump（body=文件名，与服务端文件帧 last_body 口径一致）
      bumpRoomActivity(ctx.roomId, f.name, ctx.userId);
      removeTemp(f.path);
    } catch (e) {
      failed = true;
    }
  }
  ctx.sinks.setAttachBusy(false);
  if (failed) {
    ctx.sinks.toast(t($r('app.string.at_chat_action_failed')));
  }
  ctx.sinks.bumpPollSoon();
}

export async function handleAttachCore(ctx: RoomOpsCtx): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  if (c === null || ctx.getAttachBusy() || ctx.getSendBusy()) {
    return;
  }
  const ui: common.UIAbilityContext = ctx.sinks.uiCtx();
  let files: PickedFile[] = [];
  try {
    files = await pickFiles(ui);
  } catch (e) {
    return;
  }
  if (files.length === 0) {
    return;
  }
  void sendPickedFilesCore(ctx, files);
}

// 拖拽 drop 事件 → records（自壳 onFilesDropped 搬运；getData 可能抛 190001 按无文件；
// dropOver 复位留壳 @State 闭包）
export function filesDroppedEventCore(ctx: RoomOpsCtx, event: DragEvent): void {
  let records: Array<unifiedDataChannel.UnifiedRecord> = [];
  try {
    records = event.getData().getRecords();
  } catch (e) {
    records = [];
  }
  filesDroppedCore(ctx, records);
}

// 拖拽文件落定（parity #47）：系统只在 drop 保证数据可用，enter/leave 只切高亮；
// getData 可能抛 190001（数据不存在），按无文件处理（dropOver 复位在 ChatRoomList 落点前）
export function filesDroppedCore(ctx: RoomOpsCtx, records: Array<unifiedDataChannel.UnifiedRecord>): void {
  if (ctx.getAttachBusy() || ctx.getSendBusy()) {
    return;
  }
  const uris: string[] = [];
  for (const rec of records) {
    if (rec.getType() === uniformTypeDescriptor.UniformDataType.FILE) {
      const f: unifiedDataChannel.File = rec as unifiedDataChannel.File;
      if (f.uri.length > 0) {
        uris.push(f.uri);
      }
    }
  }
  if (uris.length === 0) {
    return;
  }
  void sendPickedFilesCore(ctx, pickFromUris(ctx.sinks.uiCtx() as common.Context, uris));
}
