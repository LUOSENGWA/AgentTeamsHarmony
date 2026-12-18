/*
 * ChatRoomPane 拆分：房间聊天纯逻辑簇（自原 ChatRoomPane.ets 方法体搬运）。
 *   - 连接 / 首载 / 404 分档（含强刷重拉重试流）；
 *   - 消息 / 成员菜单动作（回复 / 复制 / 详情 / 编辑 / 撤回）与成员菜单 @提及；
 *   - @提及候选与草稿变更 / 房间详情页输入预填（草稿统一出口 setDraftValueCore 在 ChatRoomCtx）。
 * 形态对齐 ChatRoomData.ets 模块函数先例：显式 ctx（RoomOpsCtx）+ 写回通道 sinks
 * （RoomSinks）。壳（ChatRoomPane）持有全部 @State：读走 ctx 读闭包（活值），
 * 写经 sinks 回壳（异步流程中的状态写顺序与原实现一致）。
 * 行构建 / 线程 / 窗口 / 发送管线：ChatRoomMsgRepo；
 * 轮询 / SSE / 已读 / 工作流 live / 循环 / 单聊：ChatRoomWf；
 * 视图簇：ChatRoomList（列表主体）/ ChatRoomComposerBar（输入胶囊）/
 * ChatRoomComposerOverlay（胶囊上方浮层）/ ChatRoomSheets（5 sheet 体）。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { t } from '../../services/I18n';
import { AtConnection, connLabel, connectionScopeKey, emptyConnection, loadConnectionSafe } from '../../services/ConnectionStore';
import { storageAcctOf } from '../../services/AccountScope';
import { getRoomHideTools } from '../../services/AtRoomPrefs';
import { loadDraft } from '../../services/AtDraftPersist';
import { describeAtError } from '../../services/ConnectionService';
import { TeamRoom, roomDisplayName } from '../../services/AtData';
import {
  getRooms as liveRooms,
  getUserId as liveUserId,
  refreshRooms
} from '../../services/AtLive';
import { WorkerSessionStates } from '../../services/AtWorkerSession';
import { requestWfProject, requestWorkerDetail } from '../../services/AppEvents';
import { DialogOption, dialogOptionOf } from '../../components/OptionDialog';
import {
  previewRoomImage, viewRoomFile, downloadRoomFile, openExternalLink,
  LightboxImage, prepareLightboxImages
} from '../../components/ChatRoomActions';
import { saveCachedFileWithPicker, storageFailText } from '../../services/MediaActions';
import { moduleLightboxOptions } from '../../components/SheetGate';
import { MediaLightboxView } from './MediaLightbox';
import {
  RoomMessage,
  RoomMessagesPage,
  PAGE_SIZE,
  RoomHistory,
  getCachedMessages,
  setCachedMessages,
  fetchRoomMessages,
  fetchRoomMessagesLocal,
  redactRoomMessage,
  senderShortName,
  sleepMs,
  RETRY_BACKOFF_MS
} from '../../services/AtChat';
import { StripMember, mentionCandidatesFor } from '../../components/ChatRoomData';
import { SheetDiag } from '../SheetDiag';
import { RoomOpsCtx, setDraftValueCore, runWithCap, roomStorageAcctOf } from './ChatRoomCtx';
import {
  commitRowsCore,
  restoreThreadStateCore,
  refreshWindowCore
} from './ChatRoomMsgRepo';

// —— 模块常量 ——
export const EMPTY_CONN: AtConnection = emptyConnection();

// ==================== 连接与房间元信息 ====================

export async function refreshConnectionCore(ctx: RoomOpsCtx): Promise<void> {
  const ui: common.UIAbilityContext = ctx.sinks.uiCtx();
  const prevConn: AtConnection | null = ctx.conn;
  ctx.conn = await loadConnectionSafe(ui);
  // UI 反应式镜像（壳 @State conn，build() 状态卡门依赖其变更触发重渲）；
  // 原实现 this.conn = await loadConnectionSafe(ctx) 同位
  ctx.sinks.setConn(ctx.conn);
  // 账号从当前连接取（不依赖 AtLive 的事件监听顺序；同一时刻 AtLive.setConnection
  // 已在 AccountScope 里同步切到新账号，此处两源一致）
  const live: string = liveUserId();
  ctx.userId = ctx.conn !== null ? ctx.conn.matrix.userId.trim() : '';
  if (ctx.userId.length === 0 && live.length > 0) {
    ctx.userId = live;
  }
  // 存储作用域（serverKey:mxid）：草稿/消息/RDB 键用它（与身份 userId 分开）
  ctx.storageAcct = ctx.conn !== null ? storageAcctOf(ctx.conn) : '';
  if (ctx.conn === null) {
    // conn 丢失 → 轮询停止（原 refreshConnection null 分支 stopPollers 位；Wf 侧回调）
    ctx.sinks.onConnLost();
    ctx.source.reload([]);
    ctx.messages = [];
    ctx.history?.reset();
    ctx.sinks.setDraft('');
    return;
  }
  // 切账号/切控制器：清空本房消息、线程、草稿、审批/待办投影与历史游标，
  // 再按新账号重载（旧账号消息/草稿不得在新账号同房 id 下继续展示）
  if (connectionScopeKey(prevConn) !== connectionScopeKey(ctx.conn)) {
    resetRoomOnAccountChange(ctx, ui);
  }
  applyRoomMetaCore(ctx);
  void loadHideToolsCore(ctx);
  ctx.sinks.onConnReady();
  void initialLoadCore(ctx);
  // 轮询启动移入 ChatRoomList.aboutToAppear（正文分支存在 = conn 已就绪）
}

// 账号/连接切换：重置房间页全部账号级显示态，并尝试恢复新账号在该房的草稿
export function resetRoomOnAccountChange(ctx: RoomOpsCtx, ui: common.UIAbilityContext): void {
  ctx.messages = [];
  ctx.source.reload([]);
  ctx.olderAvailable = false;
  ctx.hiddenCount = 0;
  ctx.pendingOriginal = '';
  ctx.lastRevealTs = 0;
  ctx.goneOriginals.clear();
  ctx.threadRepliesOf.clear();
  ctx.threadSigLast = '';
  ctx.wfLive.clear();
  ctx.notFoundRetried = false;
  ctx.lastReadKey = '';
  ctx.pollSoonTimer = -1;
  if (ctx.history !== null) {
    ctx.history.reset();
  }
  ctx.sinks.setLoading(false);
  ctx.sinks.setLoadErr('');
  ctx.sinks.setRoomMissing(false);
  ctx.sinks.setBodyEmpty(true);
  ctx.sinks.setReplyTo(null);
  ctx.sinks.setEditing(null);
  ctx.sinks.setFileRefs([]);
  ctx.sinks.setActiveThread('');
  ctx.sinks.setThreadSheet(false);
  ctx.sinks.setResolvedApprovals({});
  ctx.sinks.setPendingInterrupts([]);
  ctx.sinks.setReadTs(0);
  ctx.sinks.setActivityProject(null);
  ctx.sinks.setDraft('');
  ctx.sinks.setMembers({});
  ctx.sinks.setMemberCount(0);
  ctx.sinks.setTypingLabel('');
  ctx.sinks.setMentionCands([]);
  // 新账号同房草稿恢复（读取期间用户已输入则不覆盖）
  const draftAcct: string = roomStorageAcctOf(ctx);
  if (draftAcct.length > 0) {
    void loadDraft(ui, draftAcct, ctx.roomId).then((saved: string): void => {
      if (saved.length > 0 && ctx.getDraft().length === 0) {
        setDraftValueCore(ctx, saved);
      }
    });
  }
  ctx.sinks.rebuildTitleBar();
}

// 房间列表（AtLive 实时缓存）到达/更新 → 同步名称与成员表
export function applyRoomMetaCore(ctx: RoomOpsCtx): void {
  const rooms: TeamRoom[] = liveRooms();
  for (const r of rooms) {
    if (r.roomId === ctx.roomId) {
      const prevName: string = ctx.roomName;
      ctx.roomName = roomDisplayName(r);
      ctx.sinks.setRoomName(ctx.roomName);
      ctx.members = r.members;
      ctx.sinks.setMembers(ctx.members);
      ctx.memberCount = r.memberCount;
      ctx.sinks.setMemberCount(ctx.memberCount);
      const names: string[] = [];
      for (const mx of r.typing) {
        const n: string = senderShortName(mx, r.members);
        if (n.length > 0 && names.indexOf(n) < 0) {
          names.push(n);
        }
      }
      ctx.sinks.setTypingLabel(names.join('、'));
      ctx.sinks.rebuildTitleBar();
      // 房间名是活动轨匹配的命名源（TASK:/Project:）——名字到位即重算，不等下个 tick
      if (prevName !== ctx.roomName) {
        ctx.sinks.onRoomNameChanged();
      }
      return;
    }
  }
  if (ctx.roomName.length === 0) {
    ctx.roomName = t($r('app.string.at_chat_room_fallback'));
    ctx.sinks.setRoomName(ctx.roomName);
    ctx.sinks.rebuildTitleBar();
  }
  // 房间不在 live 列表 → 清 typing 态（防陈旧提示）
  ctx.sinks.setTypingLabel('');
}

// 隐藏工具消息：跨页跨重启一致（AtRoomPrefs；房间详情页开关同一键）
export async function loadHideToolsCore(ctx: RoomOpsCtx): Promise<void> {
  const hide: boolean = await getRoomHideTools(ctx.sinks.uiCtx(), ctx.roomId);
  if (hide === ctx.getHideTools()) {
    return;
  }
  ctx.sinks.setHideTools(hide);
  if (ctx.messages.length > 0) {
    commitRowsCore(ctx);
  }
  ctx.sinks.rebuildTitleBar();
}

// ==================== 首次加载 ====================

// 首窗网络取页（M2r 可靠性）：并发上限护栏（/messages 在飞 ≤4，runWithCap）+
// 瞬时失败（超时 / 网络抖动 / 5xx）~1s 退避后自动重试一次；
// 404（not_found）不重试——直接进 404 分档流（handleNotFoundCore 自有强刷重试档）
async function fetchFirstPageCore(ctx: RoomOpsCtx, c: AtConnection): Promise<RoomMessagesPage> {
  const fetchOnce = (): Promise<RoomMessagesPage> => runWithCap<RoomMessagesPage>((): Promise<RoomMessagesPage> =>
    fetchRoomMessages(c, ctx.roomId, PAGE_SIZE, '', roomStorageAcctOf(ctx)));
  let page: RoomMessagesPage = await fetchOnce();
  if (page.error.length > 0 && page.error !== 'not_found') {
    await sleepMs(RETRY_BACKOFF_MS);
    const again: RoomMessagesPage = await fetchOnce();
    if (again.error.length === 0 || again.error === 'not_found') {
      page = again;
    }
  }
  return page;
}

export async function initialLoadCore(ctx: RoomOpsCtx): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  SheetDiag.log(`initial-load-start room=${ctx.roomId}`, 'initialLoadCore');
  if (c === null) {
    SheetDiag.log(`initial-load-noconn room=${ctx.roomId}`, 'initialLoadCore');
    ctx.sinks.setLoading(false);
    return;
  }
  ctx.sinks.setLoading(true);
  ctx.sinks.setLoadErr('');
  // 跨页缓存命中：直接成形（同房间重入不闪骨架屏）
  const cached = getCachedMessages(ctx.roomId);
  const h: RoomHistory | null = ctx.history;
  if (cached !== null && cached.messages.length > 0 && h !== null) {
    SheetDiag.log(`initial-load-cached room=${ctx.roomId} n=${cached.messages.length}`, 'initialLoadCore');
    ctx.messages = cached.messages.slice();
    h.commit(ctx.roomId, cached.end);
    ctx.olderAvailable = cached.end.length > 0;
    commitRowsCore(ctx);
    ctx.sinks.setLoading(false);
    afterFirstLoadCore(ctx);
    return;
  }
  try {
    let page: RoomMessagesPage = { messages: [], end: '', start: '', error: '' };
    let fromLocal: boolean = false;
    // 首窗本地优先（冷启动零请求首帧）：本地最新页即出；miss（无数据）回落网络路径；
    // 本地命中 end=''（最新页不写锚）可接受——后台校准（refreshWindow，与网络首窗同款
    // /messages?limit=50）upsert 真页 + 回填更早游标
    try {
      const localAcct: string = roomStorageAcctOf(ctx);
      if (localAcct.length > 0) {
        const local: RoomMessagesPage = await fetchRoomMessagesLocal(localAcct, ctx.roomId, PAGE_SIZE, 0);
        if (local.messages.length > 0) {
          page = local;
          fromLocal = true;
        }
      }
      if (!fromLocal) {
        page = await fetchFirstPageCore(ctx, c);
      }
    } catch (e1) {
      // 本地读等意外异常：退避后网络重试一次（fetchFirstPageCore 内部对瞬时
      // page.error 另有同款重试）
      await sleepMs(RETRY_BACKOFF_MS);
      page = await fetchFirstPageCore(ctx, c);
    }
    // 取页结果（n=返回条数 / err=失败原因）：n=0 且 err=none = 静默空源（空态卡兜底）
    SheetDiag.log(`initial-load-fetch room=${ctx.roomId} n=${page.messages.length} ` +
      `src=${fromLocal ? 'local' : 'net'} err=${page.error.length > 0 ? page.error : 'none'}`, 'initialLoadCore');
    if (page.error === 'not_found') {
      SheetDiag.log(`initial-load-notfound room=${ctx.roomId}`, 'initialLoadCore');
      ctx.sinks.setLoading(false);
      handleNotFoundCore(ctx);
      return;
    }
    if (page.error.length > 0) {
      // 重试后仍失败 = 终态：可见错误卡 + 重试入口（壳 loadErr 分支），
      // 重进房间刷新（aboutToAppear → initialLoad）
      ctx.sinks.setLoading(false);
      ctx.sinks.setLoadErr(describeAtError(connLabel(c), new Error(page.error)));
      return;
    }
    applyPageCore(ctx, page, 'first');
    ctx.sinks.setLoading(false);
    afterFirstLoadCore(ctx);
    if (fromLocal) {
      // 本地命中首窗的同流程网络校准（本入口网络路径在命中时不会自然再跑）：
      // 一次 /messages?limit=50（保真基线）upsert 真页 + 回填 older 游标/olderAvailable
      void refreshWindowCore(ctx);
    }
  } catch (e) {
    // 重试路径仍意外失败：终态错误（错误卡 + 重试入口）；loading 无条件复位（骨架不卡死）
    SheetDiag.log(`initial-load-throw room=${ctx.roomId} err=${(e as Error).message}`, 'initialLoadCore');
    ctx.sinks.setLoading(false);
    ctx.sinks.setLoadErr(describeAtError(connLabel(c), e as Error));
  }
}

// 首屏 / 更早页 → 窗口与缓存统一落定
export function applyPageCore(ctx: RoomOpsCtx, page: RoomMessagesPage, mode: 'first' | 'older'): void {
  const h: RoomHistory | null = ctx.history;
  if (h === null) {
    return;
  }
  const end: string = h.windowEnd(ctx.roomId, ctx.messages.length, '', page.end);
  h.commit(ctx.roomId, end);
  if (mode === 'first') {
    ctx.messages = page.messages.slice();
  }
  ctx.olderAvailable = page.end.length > 0;
  setCachedMessages(ctx.roomId, h.cursor, ctx.messages);
  commitRowsCore(ctx, mode === 'first' ? 'auto' : 'back');
}

export function afterFirstLoadCore(ctx: RoomOpsCtx): void {
  restoreThreadStateCore(ctx);
  // 未读分界线一次性初始化（B onEnterRoom 口径）：末条消息 ts；空房取当前时间
  const last: RoomMessage | null = ctx.messages.length > 0 ? ctx.messages[ctx.messages.length - 1] : null;
  ctx.sinks.setReadTs(last !== null && last.ts > 0 ? last.ts : Date.now());
  commitRowsCore(ctx);
  // 落底 + 已读由 ChatRoomList 响应 firstLoadSeq（原同组件内的 landAtBottom/markCurrentRead；
  // landAtBottom 本身 60ms 防抖，落定后滚动，与先落底后提交的时序等价）
  ctx.sinks.bumpFirstLoad();
}

// 404 分档：房间列表可能还没到 → 强刷一次再拉；仍 404 = 真不存在
export function handleNotFoundCore(ctx: RoomOpsCtx): void {
  if (!ctx.notFoundRetried) {
    ctx.notFoundRetried = true;
    void retryFlowCore(ctx);
  } else {
    ctx.sinks.setRoomMissing(true);
  }
}

export async function retryFlowCore(ctx: RoomOpsCtx): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  if (c === null) {
    ctx.sinks.setRoomMissing(true);
    return;
  }
  try {
    await refreshRooms(true);
  } catch (e) {
    // 房间列表强刷失败不阻断直接重拉消息
  }
  applyRoomMetaCore(ctx);
  try {
    const page = await runWithCap<RoomMessagesPage>((): Promise<RoomMessagesPage> =>
      fetchRoomMessages(c, ctx.roomId, PAGE_SIZE, '', roomStorageAcctOf(ctx)));
    if (page.error === 'not_found' || page.error.length > 0) {
      ctx.sinks.setRoomMissing(page.error === 'not_found');
      ctx.sinks.setLoadErr(page.error === 'not_found' ? '' : describeAtError(connLabel(c), new Error(page.error)));
      return;
    }
    ctx.sinks.setRoomMissing(false);
    applyPageCore(ctx, page, 'first');
    afterFirstLoadCore(ctx);
  } catch (e) {
    ctx.sinks.setRoomMissing(true);
  }
}

// ==================== 消息操作菜单 ====================

// 消息详情（参照 Element ViewSource）：目标消息换引用后开 sheet
export function openMsgSourceCore(ctx: RoomOpsCtx, m: RoomMessage): void {
  if (ctx.sourceGate.request()) {
    ctx.sinks.setMsgSource(m);
    ctx.sinks.setMsgSourceShown(true);
  }
}

// 详情 JSON 源（ViewSource 语义：呈现该消息在客户端的完整数据面）
export function msgSourceJsonOf(roomId: string, m: RoomMessage): string {
  const o: Record<string, Object> = {};
  o['roomId'] = roomId;
  o['eventId'] = m.eventId;
  o['sender'] = m.sender;
  o['ts'] = m.ts;
  o['msgtype'] = m.msgtype;
  o['body'] = m.body;
  o['edited'] = m.edited;
  o['redacted'] = m.redacted;
  o['reactions'] = m.reactions;
  if (m.url.length > 0) {
    o['url'] = m.url;
  }
  if (m.filename.length > 0) {
    o['filename'] = m.filename;
  }
  if (m.mimetype.length > 0) {
    o['mimetype'] = m.mimetype;
  }
  if (m.size > 0) {
    o['size'] = m.size;
  }
  if (m.reply !== null) {
    const r: Record<string, Object> = {};
    r['eventId'] = m.reply.eventId;
    r['sender'] = m.reply.sender;
    o['reply'] = r;
  }
  if (m.workflow !== null) {
    o['workflow'] = m.workflow;
  }
  if (m.fileRefs.length > 0) {
    o['fileRefs'] = m.fileRefs;
  }
  return JSON.stringify(o, null, 2);
}

// 剪贴板复制（消息菜单 / 成员菜单 / 详情 sheet 共用出口）
export function copyTextCore(ctx: RoomOpsCtx, text: string): void {
  const unit: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
  pasteboard.getSystemPasteboard().setData(unit);
  ctx.sinks.toast(t($r('app.string.at_chat_copied')));
}

export function doMsgActionCore(ctx: RoomOpsCtx, value: string, m: RoomMessage): void {
  if (value === 'reply') {
    ctx.sinks.setReplyTo(m);
    ctx.sinks.setEditing(null);
  } else if (value === 'copy') {
    copyTextCore(ctx, m.body);
  } else if (value === 'source') {
    openMsgSourceCore(ctx, m);
  } else if (value === 'edit') {
    ctx.sinks.setEditing(m);
    ctx.sinks.setReplyTo(null);
    setDraftValueCore(ctx, m.body);
  } else if (value === 'redact') {
    // 确认对话框在壳（AlertDialog 需组件上下文）；确认回落 doRedactCore
    ctx.sinks.onConfirmRedact(m);
  }
}

export async function doRedactCore(ctx: RoomOpsCtx, m: RoomMessage): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  if (c === null) {
    return;
  }
  try {
    await redactRoomMessage(c, ctx.roomId, m.eventId);
    await refreshWindowCore(ctx);
  } catch (e) {
    ctx.sinks.toast(t($r('app.string.at_chat_action_failed')));
  }
}

// 成员菜单 @ 提及：构造候选插入草稿（confirmMentionCore 补 mentionTargets）
export function memberMentionCore(ctx: RoomOpsCtx, mxid: string): void {
  const sm: StripMember = new StripMember();
  sm.mxid = mxid;
  sm.label = senderShortName(mxid, ctx.members);
  confirmMentionCore(ctx, sm);
}

// ==================== 菜单数据与 Worker 会话（自壳方法体搬运；对话框创建留壳） ====================

// 消息菜单动作行（「回复/复制/详情」+ 自己且可编辑时「编辑/撤回」；行数据 1:1 原 openMsgMenu）
export function msgMenuOptionsOf(ctx: RoomOpsCtx, m: RoomMessage, members: Record<string, Object>): DialogOption[] {
  const mine: boolean = ctx.userId.length > 0 && m.sender === ctx.userId;
  const opts: DialogOption[] = [];
  opts.push(dialogOptionOf('reply', t($r('app.string.at_chat_reply')), '', $r('app.media.message_square')));
  opts.push(dialogOptionOf('copy', t($r('app.string.common_copy')), '', $r('app.media.copy')));
  opts.push(dialogOptionOf('source', t($r('app.string.at_msg_source_view')), '', $r('app.media.at_thread')));
  if (mine && !m.redacted && !m.pending && !m.failed) {
    opts.push(dialogOptionOf('edit', t($r('app.string.common_edit')), '', $r('app.media.square_pen')));
    opts.push(dialogOptionOf('redact', t($r('app.string.at_chat_redact')), '', $r('app.media.trash_2')));
  }
  return opts;
}

// 指定 sender 的 Worker 名（原按 AtLive worker 组匹配；清理后该组无数据源 → 恒 ''。
// 非 Worker/未匹配的成员菜单不出现 Worker 配置/查看会话项——与清理前实际行为一致）
export function workerNameOfCore(_mxid: string): string {
  return '';
}

// 成员菜单数据（B SenderAvatar quick 菜单移植口径；@提及 / Worker配置 / 查看会话 / 私聊 / 复制 MXID）
export class MemberMenuData {
  name: string = '';
  workerName: string = '';
  opts: DialogOption[] = [];
}

export function memberMenuDataOf(ctx: RoomOpsCtx, m: RoomMessage, members: Record<string, Object>): MemberMenuData {
  const d: MemberMenuData = new MemberMenuData();
  d.name = senderShortName(m.sender, members);
  const isMe: boolean = ctx.userId.length > 0 && m.sender === ctx.userId;
  if (!isMe) {
    d.workerName = workerNameOfCore(m.sender);
  }
  const opts: DialogOption[] = [];
  if (!isMe) {
    opts.push(dialogOptionOf('mention', t($r('app.string.at_mention_btn')), d.name, $r('app.media.user')));
  }
  if (d.workerName.length > 0) {
    opts.push(dialogOptionOf('worker', t($r('app.string.at_worker_config')), d.workerName, $r('app.media.gear')));
    opts.push(dialogOptionOf('chats', t($r('app.string.at_chats_view')), d.workerName, $r('app.media.message_circle')));
  }
  if (!isMe) {
    opts.push(dialogOptionOf('dm', t($r('app.string.at_dm_btn')), d.name, $r('app.media.message_circle')));
  }
  opts.push(dialogOptionOf('copymxid', t($r('app.string.at_copy_mxid')), '', $r('app.media.copy')));
  d.opts = opts;
  return d;
}

// 「查看会话」：目标 Worker 落 ctx → 半模态闸门放行则开（开合 @State 留壳经 sink 写）
export function openWorkerChatsCore(ctx: RoomOpsCtx, workerName: string): void {
  if (workerName.length === 0) {
    return;
  }
  ctx.chatsWorker = workerName;
  if (ctx.chatsGate.request()) {
    ctx.sinks.setChatsSheet(true);
  }
}

// ==================== 标题栏灯态（自壳 headerDotState 搬运） ====================

// 房头灯：团队房仅 typing 蓝、否则无灯。
// 原 1:1 worker 房三态灯走 worker 组（无数据源、恒空）→ 已删除；成员列表情态字段恒空。
export function headerDotStateOf(ctx: RoomOpsCtx, _memberCount: number): string {
  const rooms: TeamRoom[] = liveRooms();
  const states: WorkerSessionStates = ctx.getSessionStates();
  for (const r of rooms) {
    if (r.roomId !== ctx.roomId) {
      continue;
    }
    for (const tid of r.typing) {
      if (states.workerMxids.indexOf(tid) >= 0) {
        return 'running';
      }
    }
  }
  return '';
}

// ==================== 文件出口（自壳搬运；纯逻辑在 ChatRoomActions） ====================

export async function onImagePreviewCore(ctx: RoomOpsCtx, m: RoomMessage): Promise<void> {
  await previewRoomImage(ctx.sinks.hostCtx(), ctx.conn, m, (msg: string): void => ctx.sinks.toast(msg));
}

// ==================== 图片灯箱（全屏浏览；openCustomDialog 全屏对话框 + MediaLightboxView） ====================

// 图片点开 → 全屏灯箱（捏合缩放 / 滑动切换 / 保存）：收集窗口内全部图片消息
// （消息顺序、被点者为首屏）→ 并下载落本地缓存（复用既有下载链，不碰缩略图管线）
// → 开全屏对话框。消息不在窗口（翻页竞态）时回退原单图系统预览。
export async function openImageLightboxCore(ctx: RoomOpsCtx, m: RoomMessage, uiCtx: UIContext): Promise<void> {
  const imgs: RoomMessage[] = [];
  let init: number = 0;
  let found: boolean = false;
  const list: RoomMessage[] = ctx.messages;
  for (let i = 0; i < list.length; i++) {
    const x: RoomMessage = list[i];
    if (x.msgtype !== 'm.image') {
      continue;
    }
    if (!found && x.eventId === m.eventId) {
      init = imgs.length;
      found = true;
    }
    imgs.push(x);
  }
  if (imgs.length === 0) {
    await previewRoomImage(ctx.sinks.hostCtx(), ctx.conn, m, (msg: string): void => ctx.sinks.toast(msg));
    return;
  }
  const entries: LightboxImage[] = await prepareLightboxImages(ctx.sinks.hostCtx(), ctx.conn, imgs);
  if (entries[init].error.length > 0) {
    ctx.sinks.toast(t($r('app.string.at_lightbox_load_fail')));
    return;
  }
  let dialogId: number = -1;
  const opts: promptAction.CustomDialogOptions = moduleLightboxOptions(ctx.lightboxGate, (): void => {
    MediaLightboxView({
      images: entries,
      initial: init,
      onSave: (i: number): void => {
        const e: LightboxImage = entries[i];
        if (e.path.length === 0) {
          return;
        }
        void saveCachedFileWithPicker(ctx.sinks.hostCtx(), e.path, e.name)
          .then((saved: boolean): void => {
            if (saved) {
              ctx.sinks.toast(t($r('app.string.common_saved')));
            }
          })
          .catch((err: Error): void => {
            ctx.sinks.toast(storageFailText(err, t($r('app.string.at_lightbox_save_fail'))));
          });
      },
      onClose: (): void => {
        if (dialogId >= 0) {
          void uiCtx.getPromptAction().closeCustomDialog(dialogId);
        }
      }
    });
  });
  await uiCtx.getPromptAction().openCustomDialog(opts)
    .then((id: number): void => {
      dialogId = id;
    })
    .catch((): void => {
      ctx.sinks.toast(t($r('app.string.at_chat_action_failed')));
    });
}

export async function onFileViewCore(ctx: RoomOpsCtx, m: RoomMessage): Promise<void> {
  await viewRoomFile(ctx.sinks.hostCtx(), ctx.conn, m, (msg: string): void => ctx.sinks.toast(msg));
}

export async function onFileDownloadCore(ctx: RoomOpsCtx, m: RoomMessage): Promise<void> {
  await downloadRoomFile(ctx.sinks.hostCtx(), ctx.conn, m, (msg: string): void => ctx.sinks.toast(msg));
}

export async function openLinkCore(ctx: RoomOpsCtx, url: string): Promise<void> {
  // 正文 @提及（Markdown 链接 mention:<mxid>）→ 打开成员卡，不走外部浏览器
  const MENTION_SCHEME: string = 'mention:';
  if (url.startsWith(MENTION_SCHEME)) {
    const mxid: string = url.substring(MENTION_SCHEME.length);
    if (mxid.length > 0) {
      ctx.sinks.openMemberByMxid(mxid);
      return;
    }
    return;
  }
  await openExternalLink(ctx.sinks.hostCtx(), url, (u: string): void => {
    copyTextCore(ctx, u);
    ctx.sinks.toast(t($r('app.string.at_chat_link_copied')));
  });
}

// 工作流卡点击 → 深链总线：根页弹栈到根 + 切「工作流」页签 + 看板定位该项目
export function onOpenProjectCore(runId: string): void {
  if (runId.length === 0) {
    return;
  }
  requestWfProject(runId);
}

// ==================== 审批已决态（自壳搬运；@State 表留壳，读写经 ctx/sinks） ====================

/** 裁决成功后回写（仅成功才调用）：复制重建换整引用 → 主列表/线程 key 变化行重建 */
export function markApprovalResolvedCore(ctx: RoomOpsCtx, eventId: string, verdict: string): void {
  if (eventId.length === 0) {
    return;
  }
  const cur: Record<string, string> = ctx.getResolvedApprovals();
  const next: Record<string, string> = {};
  for (const k of Object.keys(cur)) {
    next[k] = cur[k];
  }
  next[eventId] = verdict;
  ctx.sinks.setResolvedApprovals(next);
}

export function resolvedApprovalOfCore(ctx: RoomOpsCtx, eventId: string): string {
  const v: string = ctx.getResolvedApprovals()[eventId] || '';
  return v;
}

// ==================== @ 提及 ====================

// 当前高亮提及候选的 mxid（候选缩小时防越界；空表返回 ''）
export function mentionIndexKeyOf(cands: StripMember[], index: number): string {
  if (cands.length === 0) {
    return '';
  }
  return cands[Math.min(index, cands.length - 1)].mxid;
}

export function draftChangedCore(ctx: RoomOpsCtx, v: string): void {
  setDraftValueCore(ctx, v);
  const m: RegExpMatchArray | null = v.match(/@([^@\s]*)$/);
  if (m !== null) {
    ctx.sinks.setMentionCands(mentionCandidatesFor(ctx.members, ctx.roomId, ctx.userId, m[1]));
    ctx.sinks.setMentionIndex(0);
  } else if (ctx.getMentionCands().length > 0) {
    ctx.sinks.setMentionCands([]);
  }
}

// 键盘 Esc：关提及弹层（B 侧 Esc→setMentionQuery(null)）
export function closeMentionCore(ctx: RoomOpsCtx): void {
  ctx.sinks.setMentionCands([]);
}

// 键盘 ↑/↓：切换提及候选（环回）
export function moveMentionCore(ctx: RoomOpsCtx, delta: number): void {
  const n: number = ctx.getMentionCands().length;
  if (n === 0) {
    return;
  }
  ctx.sinks.setMentionIndex((ctx.getMentionIndex() + delta + n) % n);
}

export function confirmMentionCore(ctx: RoomOpsCtx, sm: StripMember): void {
  const v: string = ctx.getDraft();
  const atPos: number = v.lastIndexOf('@');
  if (atPos >= 0) {
    ctx.sinks.setDraft(v.substring(0, atPos) + '@' + sm.label + ' ');
  } else {
    ctx.sinks.setDraft(v + '@' + sm.label + ' ');
  }
  ctx.sinks.setMentionCands([]);
  const targets: string[] = ctx.getMentionTargets().slice();
  if (targets.indexOf(sm.label) < 0) {
    targets.push(sm.label);
  }
  ctx.sinks.setMentionTargets(targets);
  draftChangedCore(ctx, ctx.getDraft());
}

export function removeMentionCore(ctx: RoomOpsCtx, label: string): void {
  const targets: string[] = ctx.getMentionTargets().slice();
  const idx: number = targets.indexOf(label);
  if (idx >= 0) {
    targets.splice(idx, 1);
  }
  ctx.sinks.setMentionTargets(targets);
  const v: string = ctx.getDraft();
  const pos: number = v.indexOf('@' + label + ' ');
  if (pos >= 0) {
    const nv: string = v.substring(0, pos) + v.substring(pos + label.length + 2);
    draftChangedCore(ctx, nv);
  }
}

export function confirmMentionAtIndexCore(ctx: RoomOpsCtx): void {
  const c: StripMember[] = ctx.getMentionCands();
  if (c.length === 0) {
    return;
  }
  confirmMentionCore(ctx, c[Math.min(ctx.getMentionIndex(), c.length - 1)]);
}

// 房间详情页输入预填（开始任务模板 / 成员 @提及）：替换草稿 + 补提及目标
export function prefillCore(ctx: RoomOpsCtx, text: string, label: string): void {
  ctx.sinks.setEditing(null);
  ctx.sinks.setReplyTo(null);
  if (text.length > 0) {
    setDraftValueCore(ctx, text);
  }
  if (label.length > 0) {
    const targets: string[] = ctx.getMentionTargets().slice();
    if (targets.indexOf(label) < 0) {
      targets.push(label);
    }
    ctx.sinks.setMentionTargets(targets);
    if (ctx.getDraft().indexOf('@' + label + ' ') < 0) {
      setDraftValueCore(ctx, ctx.getDraft() + '@' + label + ' ');
    }
  }
  ctx.sinks.bumpForceScroll();
}
