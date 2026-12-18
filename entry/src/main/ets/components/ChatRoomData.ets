/*
 * 房间聊天数据管线（与 UI 解耦的纯逻辑层）：
 *   - 行模型（消息行 / 日期分隔条）与 LazyForEach 数据源；
 *   - 行构建（hideTools 过滤 + 日期分隔 + 快捷表情条 + live 指纹进 key）；
 *   - 三路增量提交（尾追加 / 头插 / 仅呈现态变化 / 整体重灌，对齐 Web diff 口径）；
 *   - 成员列表 / @ 提及候选的纯计算；工作流 runId 提取；日期分隔标签。
 * ChatRoomPane 只保留响应式编排（@State / 定时器 / 事件订阅），
 * 上述纯逻辑集中于此，便于测试与复用（线程归组 / 窗口封顶扩展落点）。
 */

import { t, tf } from '../services/I18n';
import {
  RoomMessage,
  emptyRoomMessage,
  isToolMessage,
  toolNameOf,
  senderShortName
} from '../services/AtChat';
import { msgKey } from './ChatRoomRows';
import { Token } from '../vendor/markdown/Index';

// —— 模块常量 ——
export const POLL_MS: number = 30000;        // 轮询兜底周期（SSE 为主通道；非主路降频 12s→30s）
export const LOOP_POLL_MS: number = 15000;   // 循环（goal loop）状态轮询周期
export const POLL_SOON_MS: number = 600;     // SSE 帧无法本地成消息时的即时补轮询
export const WF_LIVE_POLL_MS: number = 15000; // 工作流卡 live overlay 轮询周期（正源 30s 缓存兜底）
const MENTION_MAX: number = 20;       // @ 提及候选上限
const STRIP_PALETTE: string[] = ['#3b82f6', '#52c41a', '#722ed1', '#fa8c16', '#eb2f96', '#13c2c2'];
export const MSG_WINDOW_LIMIT: number = 150; // 顶层消息渲染窗封顶（Web 同款；更早的本地揭示逐步放出）

// 每房间输入草稿（跨页切换保留；发送后清空）
export const draftStore: Map<string, string> = new Map<string, string>();

// 进程内记忆键 = 账号 + 房间：切账号后旧账号草稿/话题状态不随同房 id 复用
export function memStoreKeyOf(acct: string, roomId: string): string {
  return `${acct.length > 0 ? acct : 'anon'}|${roomId}`;
}

// —— 线程（话题）面板状态：进程内按房间记忆（重开页面恢复上次话题；不跨重启）——
export class ThreadPanelState {
  thread: string = '';             // 打开中的话题 root eventId（''=未开）
}
export const threadStateStore: Map<string, ThreadPanelState> = new Map<string, ThreadPanelState>();

// —— 房间 ⋮ 操作窗口行模型（pane 构造、两宿主渲染成 ActionDialog 行）——
// 一行一动作、点行即执行（无勾选）。与 HdsNavigationMenuItemOptions 解耦：
// 窗口行需要破坏性标记 / 行尾文案 / 图标，平台菜单项类型不携带这些呈现字段。
export class RoomMenuItem {
  value: string = '';
  label: string = '';
  detail: string = '';
  trailing: string = '';
  icon: Resource | null = null;
  destructive: boolean = false;
  action: () => void = (): void => {};
}

export function roomMenuItemOf(value: string, label: string, action: () => void): RoomMenuItem {
  const it: RoomMenuItem = new RoomMenuItem();
  it.value = value;
  it.label = label;
  it.action = action;
  return it;
}

// —— 列表行模型（消息行 / 日期分隔条 / 更早入口行 / 未读分界线）——
export class ChatRowItem {
  kind: string = 'msg';            // 'msg' | 'sep' | 'older' | 'unread'
  msg: RoomMessage = emptyRoomMessage();
  label: string = '';
  key: string = '';
  quick: boolean = false;          // 末几行显示快捷表情条
  // 呈现指纹（不进 key）：回复数 / 末条回复 / 引用条状态变化 → onDataChange 单行重渲（不闪整列表）
  sig: string = '';
  lastReplyId: string = '';        // 线程末条回复 eventId（sig 参与项）
  replies: RoomMessage[] = [];     // 线程摘要数据源（该顶层下的回复，主列表不单独成行）
  replyState: string = '';         // 引用条状态：'' 无 / 'of' 原消息在窗 / 'idle' 可加载 / 'loading' / 'gone'
  replySummary: string = '';       // 引用条摘要（原消息在窗→富摘要；不在窗→回退引文）
  replySummaryIcon: string = '';   // 引用条摘要类型图标：image / file / wrench（文本无图标）
  // 发送者分组（Element/B sameSender 口径）：同发送者连续消息只有组首显头像+名头，
  // 组内延续行走 gutter 占位对齐气泡列；日期分隔强制断组
  firstOfGroup: boolean = true;
  // 发送者的 Worker 会话灯态（pane 侧按 byMxid 派生后回填；''=非 worker/无态）
  workerState: string = '';
  // Markdown 解析缓存（行级复用，见 ChatRoomRows.rowMdTokensOf）：键 = 归一 + 流式 heal 后
  // 的源文本；行滑出缓存区被销毁后再次入屏时直接复用已解析 token，不重跑主线程 lexer；
  // 行模型随数据刷新换新即自动失效（流式 body 变化 → 文本变 → 重解析）
  mdContent: string = '';
  mdTokens: Token[] = [];
  mdReady: boolean = false;
  // 更上一级缓存键（body + 成员表引用 + 自己 mxid）：命中时连归一/heal 也跳过
  mdBody: string = '';
  mdMembers: Record<string, Object> | null = null;
  mdSelf: string = '';
}

// —— @ 提及候选条目 ——
export class StripMember {
  mxid: string = '';
  label: string = '';
}

// —— 消息数据源（LazyForEach 虚拟滚动）——
export class ChatDataSource implements IDataSource {
  private rows: ChatRowItem[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.rows.length;
  }

  getData(index: number): ChatRowItem {
    return this.rows[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const i: number = this.listeners.indexOf(listener);
    if (i >= 0) {
      this.listeners.splice(i, 1);
    }
  }

  reload(newRows: ChatRowItem[]): void {
    this.rows = newRows;
    for (const l of this.listeners) {
      l.onDataReloaded();
    }
  }

  append(newItems: ChatRowItem[], fromIndex: number): void {
    for (let i = 0; i < newItems.length; i++) {
      this.rows.splice(fromIndex + i, 0, newItems[i]);
    }
    for (const l of this.listeners) {
      for (let i = 0; i < newItems.length; i++) {
        l.onDataAdd(fromIndex + i);
      }
    }
  }

  updateAt(index: number, item: ChatRowItem): void {
    this.rows[index] = item;
    for (const l of this.listeners) {
      l.onDataChange(index);
    }
  }

  getRows(): ChatRowItem[] {
    return this.rows;
  }
}

// —— 消息数据源（线程面板：数据元素即 RoomMessage，与主列表行模型解耦）——
export class RoomMsgDataSource implements IDataSource {
  private rows: RoomMessage[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.rows.length;
  }

  getData(index: number): RoomMessage {
    return this.rows[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const i: number = this.listeners.indexOf(listener);
    if (i >= 0) {
      this.listeners.splice(i, 1);
    }
  }

  reload(newRows: RoomMessage[]): void {
    this.rows = newRows;
    for (const l of this.listeners) {
      l.onDataReloaded();
    }
  }

  getRows(): RoomMessage[] {
    return this.rows.slice();
  }
}

// 消息 ts → 日期分隔标签（今天 / 昨天 / 周几 / X 月 X 日）——对齐插件 dateLabel 口径：
// 本地 startOfDay 整数天差 0=今天 / 1=昨天 / 2–5=周几 / 否则完整日期
export function dateLabel(ts: number): string {
  if (ts <= 0) {
    return '';
  }
  const now: Date = new Date();
  const d: Date = new Date(ts);
  const startOf = (x: Date): number => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
  const diffDays: number = Math.round((startOf(now) - startOf(d)) / 86400000);
  if (diffDays === 0) {
    return t($r('app.string.at_chat_today'));
  }
  if (diffDays === 1) {
    return t($r('app.string.at_chat_yesterday'));
  }
  if (diffDays >= 2 && diffDays <= 5) {
    return t($r(`app.string.at_chat_week${d.getDay()}`));
  }
  return tf($r('app.string.at_chat_date'), d.getFullYear(), d.getMonth() + 1, d.getDate());
}

// 消息里的项目 runId（workflow 载荷 runId / run_id）
export function wfRunIdOf(m: RoomMessage): string {
  const w: Record<string, Object> | null = m.workflow;
  if (w === null) {
    return '';
  }
  const a: Object = w['runId'];
  if (typeof a === 'string' && (a as string).length > 0) {
    return a as string;
  }
  const b: Object = w['run_id'];
  if (typeof b === 'string') {
    return b as string;
  }
  return '';
}

// —— 线程分组与窗口封顶（镜像插件 threadWindow.ts 语义，纯逻辑无宿主依赖）——

export interface ThreadGroupResult {
  tops: RoomMessage[];
  repliesOf: Map<string, RoomMessage[]>;
}

// 线程分组（Element/Discord 式）：回复消息归入被回复消息的线程、不再顶层重复显示。
// O(n)：先建 id Set 再单次遍历归属（目标在已载窗口内即归线程，否则降级顶层）。
export function groupChatThreads(messages: RoomMessage[]): ThreadGroupResult {
  const tops: RoomMessage[] = [];
  const repliesOf: Map<string, RoomMessage[]> = new Map<string, RoomMessage[]>();
  const idSet: Set<string> = new Set<string>();
  for (const m of messages) {
    idSet.add(m.eventId);
  }
  for (const m of messages) {
    const target: string = m.reply !== null ? m.reply.eventId : '';
    if (target.length > 0 && idSet.has(target)) {
      const arr: RoomMessage[] | undefined = repliesOf.get(target);
      if (arr !== undefined) {
        arr.push(m);
      } else {
        repliesOf.set(target, [m]);
      }
    } else {
      tops.push(m);
    }
  }
  return { tops: tops, repliesOf: repliesOf };
}

export interface ChatWindowResult {
  tops: RoomMessage[];
  hiddenCount: number;
}

// 窗口封顶：只保留最近 windowLimit 条顶层消息，返回被藏起数。
// pendingOriginal 非空时旁路（「加载原消息」定位要求目标必在渲染窗）。
// 被藏顶层的回复孤儿置顶（与「目标不在已载窗口」的降级行为一致，消息序保持连续）；
// 会就地删除 repliesOf 中被藏顶层的键（调用方每次传 groupChatThreads 的新鲜结果，无共享）。
export function applyChatWindow(tops: RoomMessage[], repliesOf: Map<string, RoomMessage[]>,
  windowLimit: number, pendingOriginal: string): ChatWindowResult {
  if (pendingOriginal.length > 0 || tops.length <= windowLimit) {
    return { tops: tops, hiddenCount: 0 };
  }
  const hidden: number = tops.length - windowLimit;
  const rendered: RoomMessage[] = [];
  const orphaned: RoomMessage[] = [];
  for (let i = 0; i < hidden; i++) {
    const rs: RoomMessage[] | undefined = repliesOf.get(tops[i].eventId);
    if (rs !== undefined) {
      for (const r of rs) {
        orphaned.push(r);
      }
      repliesOf.delete(tops[i].eventId);
    }
  }
  for (let i = hidden; i < tops.length; i++) {
    rendered.push(tops[i]);
  }
  if (orphaned.length > 0) {
    const out: RoomMessage[] = [];
    for (const r of orphaned) {
      out.push(r);
    }
    for (const m of rendered) {
      out.push(m);
    }
    return { tops: out, hiddenCount: hidden };
  }
  return { tops: rendered, hiddenCount: hidden };
}

// 行构建附加输入：窗口参数 + 「原消息不在可加载历史」判定集合（按房间、换房清空）
export class ChatRowBuildOpts {
  windowLimit: number = MSG_WINDOW_LIMIT;
  pendingOriginal: string = '';
  goneOriginals: Set<string> = new Set<string>();
  olderAvailable: boolean = false;
  olderLoading: boolean = false;
  // 未读分界线（B readTs 口径）：进入房间时最新消息 ts；ts > readTs 的首条顶层消息前插「以下为新消息」行
  readTs: number = 0;
}

// 行构建结果：行 + 窗口被藏数 + 分组表（宿主线程面板直查）
export class ChatRowsResult {
  rows: ChatRowItem[] = [];
  hiddenCount: number = 0;
  repliesOf: Map<string, RoomMessage[]> = new Map<string, RoomMessage[]>();
}

// 引用条摘要：原消息数据可得 → 按类型富摘要；否则回退到引文（B getReplySummary 口径）
function bannerSummaryFor(msgMap: Map<string, RoomMessage>, eventId: string, fallbackBody: string): string {
  const orig: RoomMessage | undefined = msgMap.get(eventId);
  if (orig !== undefined) {
    return bannerSummaryOf(orig);
  }
  return fallbackBody.replace(/\n+/g, ' ').slice(0, 120);
}

// 原消息摘要按类型（图片→「图片」；文件→文件名；工具消息→工具名；文本→前 120 字符）
export function bannerSummaryOf(m: RoomMessage): string {
  if (m.msgtype === 'm.image') {
    return t($r('app.string.at_reply_image'));
  }
  if (m.msgtype === 'm.file') {
    if (m.filename.length > 0) {
      return m.filename;
    }
    return m.body.length > 0 ? m.body : t($r('app.string.at_reply_file'));
  }
  if (isToolMessage(m.body)) {
    const name: string = toolNameOf(m.body);
    if (name.length > 0) {
      return name;
    }
  }
  return m.body.replace(/\n+/g, ' ').slice(0, 120);
}

// 引用条摘要类型图标（B：原消息在窗时前缀 PictureIcon/ClipIcon/WrenchIcon；文本无图标）
export function bannerSummaryIconFor(msgMap: Map<string, RoomMessage>, eventId: string): string {
  const orig: RoomMessage | undefined = msgMap.get(eventId);
  if (orig === undefined) {
    return '';
  }
  if (orig.msgtype === 'm.image') {
    return 'image';
  }
  if (orig.msgtype === 'm.file') {
    return 'file';
  }
  if (isToolMessage(orig.body)) {
    return 'wrench';
  }
  return '';
}

// 行构建：hideTools 过滤 + 线程分组 + 窗口封顶 + 日期分隔 + 更早入口行 +
// 线程摘要/引用条数据（sig 指纹驱动单行重渲）+ 高亮/live 指纹进 key +
// 线程「查看中」进 sig（行键 :ta 由宿主 keyGenerator 附加，单行呈现态翻转不闪整列）
// + 末 3 条快捷表情条
export function buildChatRows(messages: RoomMessage[], hideTools: boolean,
  highlightEventId: string, activeThread: string, wfLiveKeyOf: (m: RoomMessage) => string,
  opts: ChatRowBuildOpts): ChatRowsResult {
  const visible: RoomMessage[] = [];
  for (const m of messages) {
    if (hideTools && isToolMessage(m.body)) {
      continue;
    }
    visible.push(m);
  }
  const grouped = groupChatThreads(visible);
  const win = applyChatWindow(grouped.tops, grouped.repliesOf, opts.windowLimit, opts.pendingOriginal);
  const res: ChatRowsResult = new ChatRowsResult();
  res.hiddenCount = win.hiddenCount;
  res.repliesOf = grouped.repliesOf;
  const renderedIds: Set<string> = new Set<string>();
  for (const m of win.tops) {
    renderedIds.add(m.eventId);
  }
  const msgMap: Map<string, RoomMessage> = new Map<string, RoomMessage>();
  for (const m of messages) {
    if (!msgMap.has(m.eventId)) {
      msgMap.set(m.eventId, m);
    }
  }
  const out: ChatRowItem[] = [];
  // 更早入口行（列表首行）：本地揭示 / 网络加载 / 已到最早 三态
  if (visible.length > 0) {
    const older: ChatRowItem = new ChatRowItem();
    older.kind = 'older';
    older.key = `older:${win.hiddenCount}:${opts.olderAvailable ? 1 : 0}`;
    if (win.hiddenCount > 0) {
      older.label = t($r('app.string.at_chat_older_reveal'));
    } else if (opts.olderAvailable) {
      older.label = opts.olderLoading ? t($r('app.string.common_loading'))
        : t($r('app.string.at_chat_older_load'));
    } else {
      older.label = t($r('app.string.at_chat_older_done'));
    }
    older.sig = older.label;
    out.push(older);
  }
  let lastLabel: string = '';
  let prevTop: RoomMessage | null = null;
  let prevSender: string = '';
  for (const m of win.tops) {
    const label: string = dateLabel(m.ts);
    if (label !== lastLabel) {
      lastLabel = label;
      const sep: ChatRowItem = new ChatRowItem();
      sep.kind = 'sep';
      sep.label = label;
      sep.key = `sep:${label}:${m.eventId}`;
      out.push(sep);
      prevSender = '';
    }
    // 未读分界线：越过 readTs 的首条顶层消息前（B :3364 渲染条件同构；仅主列表）
    if (opts.readTs > 0 && m.ts > opts.readTs && (prevTop === null || prevTop.ts <= opts.readTs)) {
      const un: ChatRowItem = new ChatRowItem();
      un.kind = 'unread';
      un.key = `unread:${m.eventId}`;
      out.push(un);
    }
    const it: ChatRowItem = new ChatRowItem();
    it.msg = m;
    it.firstOfGroup = prevSender.length === 0 || prevSender !== m.sender;
    it.key = msgKey(m) + (highlightEventId === m.eventId ? ':h' : '') + wfLiveKeyOf(m);
    const rs: RoomMessage[] | undefined = grouped.repliesOf.get(m.eventId);
    if (rs !== undefined && rs.length > 0) {
      it.replies = rs;
      it.lastReplyId = rs[rs.length - 1].eventId;
    }
    // 引用条只在主列表出现于孤儿回复行（目标在窗的回复已归线程、不进主列表）
    if (m.reply !== null) {
      const target: string = m.reply.eventId;
      if (renderedIds.has(target)) {
        it.replyState = 'of';
      } else if (target === opts.pendingOriginal) {
        it.replyState = 'loading';
      } else if (opts.goneOriginals.has(target)) {
        it.replyState = 'gone';
      } else {
        it.replyState = 'idle';
      }
      it.replySummary = bannerSummaryFor(msgMap, target, m.reply.body);
      it.replySummaryIcon = bannerSummaryIconFor(msgMap, target);
    }
    // 末位 body 指纹：同 id 内容变化（流式 thinking / 编辑）→ sig 变 → 单行重渲不闪整列
    it.sig = `${it.replies.length}:${it.lastReplyId}:${it.replyState}:${it.replySummary}:${activeThread === m.eventId ? 1 : 0}:${it.firstOfGroup ? 1 : 0}:${bodyFingerprint(m.body)}`;
    out.push(it);
    prevTop = m;
    prevSender = m.sender;
  }
  // 快捷表情条：仅末 3 条消息行
  let msgSeen: number = 0;
  let msgTotal: number = 0;
  for (const it of out) {
    if (it.kind === 'msg') {
      msgTotal++;
    }
  }
  for (let i = 0; i < out.length; i++) {
    if (out[i].kind !== 'msg') {
      continue;
    }
    msgSeen++;
    if (msgTotal > 3 && msgSeen > msgTotal - 3) {
      out[i].quick = true;
    }
  }
  res.rows = out;
  return res;
}

// 既有行的呈现态（quick 快捷表情条 / sig 线程摘要·引用条）变化 → onDataChange（不改 key，不闪）
function syncSigRows(source: ChatDataSource, oldRows: ChatRowItem[], newRows: ChatRowItem[], offset: number): void {
  for (let i = 0; i < oldRows.length; i++) {
    if (newRows[offset + i].quick !== oldRows[i].quick || newRows[offset + i].sig !== oldRows[i].sig) {
      source.updateAt(offset + i, newRows[offset + i]);
    }
  }
}

// 增量提交（对齐 Web 三路 diff）：尾追加 / 头插 / 仅呈现态变化 / 整体重灌
export function commitChatRows(source: ChatDataSource, newRows: ChatRowItem[], mode: 'auto' | 'back'): void {
  const oldRows: ChatRowItem[] = source.getRows();
  if (oldRows.length === 0) {
    source.reload(newRows);
    return;
  }
  if (mode === 'back') {
    // 更早消息：旧行整体下移、尾部不变 → 头插
    if (newRows.length >= oldRows.length) {
      const offset: number = newRows.length - oldRows.length;
      let sameTail: boolean = true;
      for (let i = 0; i < oldRows.length; i++) {
        if (newRows[offset + i].key !== oldRows[i].key) {
          sameTail = false;
          break;
        }
      }
      if (sameTail) {
        source.append(newRows.slice(0, offset), 0);
        syncSigRows(source, oldRows, newRows, offset);
        return;
      }
    }
    source.reload(newRows);
    return;
  }
  // auto：新消息尾部追加（前缀 key 全同）
  if (newRows.length >= oldRows.length) {
    let samePrefix: boolean = true;
    for (let i = 0; i < oldRows.length; i++) {
      if (newRows[i].key !== oldRows[i].key) {
        samePrefix = false;
        break;
      }
    }
    if (samePrefix) {
      source.append(newRows.slice(oldRows.length), oldRows.length);
      syncSigRows(source, oldRows, newRows, 0);
      return;
    }
  }
  // 长度与 kind 全同 → 逐行比对 key/quick/sig，任一变即单行 onDataChange（不整列重灌）：
  // 呈现态（quick/sig）变化走老路；key 变化（流式首编辑的 `e` 位翻转、高亮 :h 位）也单行换，
  // 不落入整列 reload 闪屏分支
  if (newRows.length === oldRows.length) {
    let sameKind: boolean = true;
    for (let i = 0; i < newRows.length; i++) {
      if (newRows[i].kind !== oldRows[i].kind) {
        sameKind = false;
        break;
      }
    }
    if (sameKind) {
      for (let i = 0; i < newRows.length; i++) {
        if (newRows[i].key !== oldRows[i].key || newRows[i].quick !== oldRows[i].quick
          || newRows[i].sig !== oldRows[i].sig) {
          source.updateAt(i, newRows[i]);
        }
      }
      return;
    }
  }
  source.reload(newRows);
}

// —— 成员面板条目：全量成员（无上限）——
// 原 worker 组派生（isWorker/role/workerName）无数据源（恒空）→ 成员一律按普通条目输出；
// MemberListItem 字段保留（恒为 false/''）供既有 UI 安全读取。
export class MemberListItem {
  mxid: string = '';
  label: string = '';
  isSelf: boolean = false;
  isWorker: boolean = false;
  role: string = '';
  workerName: string = '';
}

export function memberListFor(members: Record<string, Object>, _roomId: string,
  userId: string): MemberListItem[] {
  const out: MemberListItem[] = [];
  for (const mxidKey of Object.keys(members)) {
    const mi: MemberListItem = new MemberListItem();
    mi.mxid = mxidKey;
    mi.label = senderShortName(mxidKey, members);
    mi.isSelf = mxidKey === userId;
    out.push(mi);
  }
  return out;
}

export function stripColor(mxid: string): string {
  let h: number = 0;
  for (let i = 0; i < mxid.length; i++) {
    h = (h * 31 + mxid.charCodeAt(i)) % 997;
  }
  return STRIP_PALETTE[h % STRIP_PALETTE.length];
}

// body 内容指纹（len + 31 进制折值，O(n)）：同 id 消息 body 变化（流式 thinking 累计 /
// 编辑）时行 sig 随之变化 → 单行 updateAt 重渲（body 不在 msgKey，key 不变不闪）
export function bodyFingerprint(body: string): string {
  if (body.length === 0) {
    return '0:0';
  }
  let h: number = 0;
  for (let i = 0; i < body.length; i++) {
    h = (h * 31 + body.charCodeAt(i)) % 104729;
  }
  return `${body.length}:${h}`;
}

export function avatarInitial(label: string): string {
  return label.length > 0 ? label.substring(0, 1).toUpperCase() : '?';
}

// @ 提及候选：前缀过滤（按短名），上限 20。
// 原「worker 优先两轮」的 worker 组无数据源（恒空）→ 清理为单轮，输出顺序/上限/过滤
// 与清理前（第一轮恒空、全部走第二轮）一致。
export function mentionCandidatesFor(members: Record<string, Object>, _roomId: string, userId: string,
  q: string): StripMember[] {
  const ql: string = q.toLowerCase();
  const out: StripMember[] = [];
  for (const mxidKey of Object.keys(members)) {
    if (out.length >= MENTION_MAX) {
      break;
    }
    if (mxidKey === userId) {
      continue;
    }
    const label: string = senderShortName(mxidKey, members);
    if (ql.length > 0 && label.toLowerCase().indexOf(ql) < 0) {
      continue;
    }
    const sm: StripMember = new StripMember();
    sm.mxid = mxidKey;
    sm.label = label;
    out.push(sm);
  }
  return out;
}
