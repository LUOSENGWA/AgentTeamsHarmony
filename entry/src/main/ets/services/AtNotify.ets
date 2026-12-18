// AtNotify.ets —— 系统通知通道（三段：系统通知按钮 + 快速回复输入框）
//
// 验证结论：
//   ① 统一回调入口 = EntryAbility.onNewWant（前台点通知不重建实例），来源识别
//     want.parameters['ohos.params.launchReasonMessage'] === 'ReasonMessage_Notification'；
//   ② 本体点击 → content.wantAgent 的 parameters 原样回传；actionButton（手机 ≤2）→
//     按钮自身参数回传（与本体参数合并、不触发本体 wantAgent）；
//   ③ actionButton.userInput：输入键回传 want.parameters['key'] + 输入文本回传
//     want.parameters['data'] —— 输入框可回传，不降级；
//   ④ publish 必须显式 notificationContentType = NOTIFICATION_CONTENT_BASIC_TEXT（缺 → 401）；
//     通知总开关关 → 1600004 → requestEnableNotification 引导。
//
// 覆盖范围（诚实边界，报告中说明）：
//   ① 前台非当前房间新消息（SyncEngine 后台停转、后台 live 事件断 → 后台新消息不可达）；
//   ② 轮询侧新待决策（30s 前台轮询三源待办池：attention 决策 / 工作流中断 / 房间 @我，
//      经 AtPending.syncPendingSources 统一 sync；首轮只记基线不补发存量，
//      每轮 ≤3 条防突发；项被回答/解决后离开池，不再重提）。
//
// 合并/去重：
//   - 通知 id = 业务键稳定哈希（同房间消息 → 同 id → 同房间新消息更新替换旧通知；
//     同一条待决策 → 同 id → 重复通知是替换不是新增）；
//   - 前台且目标房间近期已打开/已读（clearRoomUnread ≤15s）→ 不重复弹。
//
// 纯函数（notifyIdOf / truncateText / attnButtonSpecs / inputKeyOf / parseWantParams /
// isRoomSuppressed）。

import { notificationManager } from '@kit.NotificationKit';
import { wantAgent, Want, WantAgent, common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { kvGet, kvSet } from './db/AtCacheStore';
import { AtConnection, loadConnectionSafe } from './ConnectionStore';
import { AtPoller } from './AtPoller';
import {
  AttentionItem,
  AttentionData,
  attentionRowKeyOf
} from './AtAttention';
import { PendingItem, getPendingItems, syncPendingSources } from './AtPending';
import { requestChatRoom, requestNotifyCenter, requestWfProject } from './AppEvents';
import { t } from './I18n';
import { objOf, strOf } from './JsonUtil';

const DOMAIN: number = 0x0000;
const TAG: string = 'atNotify';

const KV_NOTIFIED: string = 'attn_notified_keys';
const KV_PERM_ASKED: string = 'notify_perm_asked';
const POLL_MS: number = 30000;
// 当前房间去重窗：clearRoomUnread 后 15s 内同房间消息不再弹（打开房间 / 每条新消息标已读都会刷新）
const ROOM_RECENT_MS: number = 15000;
const RECENT_PRUNE_MS: number = 60000;
const MAX_NOTIFIED: number = 50;
const MAX_FRESH_PER_TICK: number = 3;
// wantAgent requestCode（同一通道复用，仅标识发起方请求）
const REQ_ROOM: number = 1330001;
const REQ_ATTN: number = 1330002;
const REQ_WF: number = 1330003;
const ERR_NOTIFY_DISABLED: number = 1600004;
const ENTRY_ABILITY: string = 'EntryAbility';

// ==================== 纯函数（自测镜像） ====================

// 业务键 → 稳定正整数通知 id（FNV-1a 32 位折叠；0 是系统缺省值，避开）
export function notifyIdOf(seed: string): number {
  let h: number = 0x811c9dc5;
  for (let i = 0; i < seed.length; i++) {
    h ^= seed.charCodeAt(i);
    h = Math.imul(h, 0x01000193);
  }
  h = h >>> 0;
  return (h % 2147483646) + 1;
}

// 超长截断（通知正文有限长；截断补省略号）
export function truncateText(s: string, max: number): string {
  if (max <= 0) {
    return '';
  }
  if (s.length <= max) {
    return s;
  }
  return s.slice(0, max - 1) + '…';
}

// 待决策通知按钮形态（approval → 批准/拒绝；其余 → 查看 + 快速回复，手机 ≤2 枚）
export interface AttnButtonSpec {
  action: string;   // 'approve' | 'deny' | 'view' | 'reply'
  reply: boolean;   // true → 按钮挂 userInput（系统输入框，回传 data/key）
}

export function attnButtonSpecs(kind: string): AttnButtonSpec[] {
  if (kind === 'approval') {
    return [
      { action: 'approve', reply: false },
      { action: 'deny', reply: false }
    ];
  }
  return [
    { action: 'view', reply: false },
    { action: 'reply', reply: true }
  ];
}

// 快速回复按钮输入键（onNewWant 回传 want.parameters['key'] 用它判归属，防别条误投递）
export function inputKeyOf(taskId: string, kind: string, attempt: number | null): string {
  const k: string = kind.length > 0 ? kind : 'other';
  const a: number = attempt === null ? 1 : attempt;
  return `atn-in:${taskId}:${k}:${a}`;
}

// 房间去重条目（clearRoomUnread 时刻）
export interface RecentRoom {
  roomId: string;
  ts: number;
}

// 前台且目标房间近期已打开/已读 → 抑制系统通知
export function isRoomSuppressed(recent: RecentRoom[], roomId: string, now: number): boolean {
  for (const r of recent) {
    if (r.roomId === roomId && now - r.ts < ROOM_RECENT_MS) {
      return true;
    }
  }
  return false;
}

// onNewWant 参数 → 深链意图（null = 非通知来源 / 不可识别，忽略）
export interface WantIntent {
  channel: string;    // 'room' | 'attn' | 'center' | 'wf'
  roomId: string;     // room 通道
  eventId: string;    // room 通道：非空 → 定位消息（@我 通知）
  runId: string;      // wf 通道：工作流中断通知 → 项目详情
  taskId: string;     // attn 通道
  action: string;     // attn: 'view' | 'approve' | 'deny' | 'reply'
  replyText: string;  // 快速回复输入框回传文本（仅 key 匹配时非空）
}

const LAUNCH_REASON_KEY: string = 'ohos.params.launchReasonMessage';
const LAUNCH_REASON_NOTIFY: string = 'ReasonMessage_Notification';

export function parseWantParams(params: Record<string, Object> | null | undefined): WantIntent | null {
  if (params === null || params === undefined) {
    return null;
  }
  if (strOf(params, LAUNCH_REASON_KEY, '') !== LAUNCH_REASON_NOTIFY) {
    return null;
  }
  const intent: WantIntent = {
    channel: '', roomId: '', eventId: '', runId: '', taskId: '', action: '', replyText: ''
  };
  const ch: string = strOf(params, '__at', '');
  if (ch === 'room') {
    intent.channel = 'room';
    intent.roomId = strOf(params, 'roomId', '');
    intent.eventId = strOf(params, 'eventId', '');
    return intent.roomId.length > 0 ? intent : null;
  }
  if (ch === 'wf') {
    intent.channel = 'wf';
    intent.runId = strOf(params, 'runId', '');
    return intent.runId.length > 0 ? intent : null;
  }
  if (ch === 'center') {
    intent.channel = 'center';
    return intent;
  }
  if (ch !== 'attn') {
    return null;
  }
  intent.channel = 'attn';
  intent.taskId = strOf(params, 'taskId', '');
  if (intent.taskId.length === 0) {
    return null;
  }
  intent.action = strOf(params, 'action', 'view');
  const kind: string = strOf(params, 'kind', '');
  const attemptRaw: string = strOf(params, 'attempt', '');
  const attemptParsed: number = attemptRaw.length > 0 ? parseInt(attemptRaw) : 1;
  const attempt: number = Number.isNaN(attemptParsed) ? 1 : attemptParsed;
  if (intent.action === 'reply') {
    const text: string = strOf(params, 'data', '');
    const key: string = strOf(params, 'key', '');
    // 输入键必须与目标任务匹配（防另一条通知的回复误投到本项）
    if (text.length > 0 && key === inputKeyOf(intent.taskId, kind, attempt)) {
      intent.replyText = text;
    }
  }
  return intent;
}

// ==================== 运行时 ====================

let appCtx: common.UIAbilityContext | null = null;
let enabled: boolean = false;
let fg: boolean = false;
let seenInit: boolean = false;
let notifiedKeys: string[] = [];
let recentRooms: RecentRoom[] = [];
let attentionPoller: AtPoller | null = null;
let coldWantParams: Record<string, Object> | null = null;
// 通知去重/基线代际号：resetNotifyAccountState 递增；旧代际异步加载不得回写
let notifyGen: number = 0;

// 账号切换/登出：清已通知键、近期房间（当前房免弹）、基线标记与冷启动深链。
// 下一轮 tickPending 会以新账号池重建基线（不把新账号存量待办当新通知轰炸）。
export function resetNotifyAccountState(): void {
  notifyGen++;
  notifiedKeys = [];
  recentRooms = [];
  seenInit = false;
  coldWantParams = null;
}

// 订阅入口（EntryAbility.onCreate 一次）：存 context、加载已通知历史、权限检查
export function subscribeNotify(ctx: common.UIAbilityContext): void {
  appCtx = ctx;
  const gen: number = notifyGen;
  void kvGet(KV_NOTIFIED).then((raw: string): void => {
    if (gen === notifyGen) {
      notifiedKeys = parseKeys(raw);
    }
  });
  void ensureNotifyPermission();
}

// 冷启动通知深链暂存（onCreate 时 UI 未就绪不发事件；Index 落页后 drainColdWant 消费）
export function rememberColdWant(params: Record<string, Object> | undefined): void {
  coldWantParams = params === undefined ? null : params;
}

export function drainColdWant(): void {
  if (coldWantParams === null) {
    return;
  }
  const p: Record<string, Object> = coldWantParams;
  coldWantParams = null;
  handleWantParams(p);
}

// 前后台翻转（AtLive.setForeground 调；轮询器自身亦有前台门控，此处供消息钩子用）
export function setNotifyForeground(f: boolean): void {
  fg = f;
  if (f) {
    startPoll();
  } else {
    stopPoll();
  }
}

// 当前房间去重信号（AtLive.clearRoomUnread：打开房间 / 新消息标已读时刷新）
export function markRoomTouched(roomId: string): void {
  const now: number = Date.now();
  const next: RecentRoom[] = [];
  for (const r of recentRooms) {
    if (r.roomId !== roomId && now - r.ts <= RECENT_PRUNE_MS) {
      next.push(r);
    }
  }
  next.push({ roomId: roomId, ts: now });
  recentRooms = next;
}

// AtLive.dispatchRoomMessage 钩子：前台非当前房间新消息 → 系统通知（按房间合并）
export function onRoomMessage(roomId: string, roomName: string,
  event: Record<string, Object>, isOwn: boolean): void {
  if (!fg || !enabled || isOwn || roomId.length === 0) {
    return;
  }
  if (isRoomSuppressed(recentRooms, roomId, Date.now())) {
    return;
  }
  const content: Record<string, Object> | null = objOf(event['content']);
  const body: string = content === null ? '' : truncateText(strOf(content, 'body', ''), 100);
  if (body.length === 0) {
    return;
  }
  const sender: string = shortSender(strOf(event, 'sender', ''));
  const title: string = roomName.length > 0 ? roomName : t($r('app.string.at_notify_sys_room_title'));
  const text: string = sender.length > 0 ? `${sender}: ${body}` : body;
  const p: Record<string, Object> = { '__at': 'room', 'roomId': roomId };
  void doPublish(notifyIdOf(`atn-room:${roomId}`), title, text, p, REQ_ROOM, []);
}

// 待决策新项（轮询 tick 发现 fresh 时调）→ 系统通知（按 kind 按钮 / 快速回复）
export function publishAttentionItem(item: AttentionItem): void {
  if (!enabled) {
    return;
  }
  const key: string = attentionRowKeyOf(item);
  const title: string = item.taskTitle.length > 0
    ? truncateText(item.taskTitle, 60) : t($r('app.string.at_notify_sys_attn_title'));
  const text: string = truncateText(item.question, 100);
  const body: Record<string, Object> = {
    '__at': 'attn', 'taskId': item.taskId, 'kind': item.kind, 'attempt': String(item.attempt)
  };
  const buttons: NotifyButton[] = [];
  for (const spec of attnButtonSpecs(item.kind)) {
    const p: Record<string, Object> = {
      '__at': 'attn', 'taskId': item.taskId, 'kind': item.kind, 'attempt': String(item.attempt),
      'action': spec.action
    };
    buttons.push({
      title: buttonTitleOf(spec.action),
      params: p,
      inputKey: spec.reply ? inputKeyOf(item.taskId, item.kind, item.attempt) : ''
    });
  }
  void doPublish(notifyIdOf(`atn:${key}`), title, text, body, REQ_ATTN, buttons);
}

// 工作流中断新项（tick 发现 fresh 时调）→ 系统通知（无操作按钮；本体点击直达项目详情，
// 介入回复在工作流中断横幅内完成）
export function publishPoolInterrupt(p: PendingItem): void {
  if (!enabled || p.projectId.length === 0) {
    return;
  }
  const title: string = p.projectTitle.length > 0
    ? truncateText(p.projectTitle, 60) : t($r('app.string.at_notify_sys_attn_title'));
  const text: string = truncateText(p.question, 100);
  const body: Record<string, Object> = { '__at': 'wf', 'runId': p.projectId };
  void doPublish(notifyIdOf(`atn-wf:${p.id}`), title, text, body, REQ_WF, []);
}

// 房间 @我新项（tick 发现 fresh 时调）→ 系统通知（room 通道 + eventId 定位消息）
export function publishPoolMention(p: PendingItem): void {
  if (!enabled || p.roomId.length === 0) {
    return;
  }
  const title: string = p.projectTitle.length > 0
    ? truncateText(p.projectTitle, 60) : t($r('app.string.at_notify_sys_room_title'));
  const bodyText: string = truncateText(p.question, 100);
  const text: string = p.sender.length > 0 ? `${shortSender(p.sender)}: ${bodyText}` : bodyText;
  const body: Record<string, Object> = { '__at': 'room', 'roomId': p.roomId, 'eventId': p.eventId };
  void doPublish(notifyIdOf(`atn-mention:${p.id}`), title, text, body, REQ_ROOM, []);
}

// onNewWant / 冷启动深链统一消费（EntryAbility 调）
export function handleWantParams(params: Record<string, Object> | null | undefined): void {
  const intent: WantIntent | null = parseWantParams(params);
  if (intent === null) {
    return;
  }
  hilog.info(DOMAIN, TAG, 'want channel=%{public}s task=%{public}s action=%{public}s',
    intent.channel, intent.taskId, intent.action);
  if (intent.channel === 'room') {
    // eventId 非空 = @我通知，定位到消息；空 = 普通房间消息通知
    requestChatRoom(intent.roomId, intent.eventId);
  } else if (intent.channel === 'wf') {
    requestWfProject(intent.runId);
  } else if (intent.channel === 'center') {
    requestNotifyCenter('');
  } else {
    // 查看 / 批准 / 拒绝按钮与本体点击同路：定位项 + 页内自动开答题弹窗（提交前用户确认）；
    // 快速回复回传文本由页内预填表单（选项项进补充框，自由项进回答框），仍走提交确认
    requestNotifyCenter(intent.taskId, intent.replyText);
  }
}

// ==================== 内部 ====================

interface NotifyButton {
  title: string;
  params: Record<string, Object>;
  inputKey: string;   // 非空 → 按钮挂 userInput（系统输入框）
}

function buttonTitleOf(action: string): string {
  if (action === 'approve') {
    return t($r('app.string.at_notify_sys_btn_approve'));
  }
  if (action === 'deny') {
    return t($r('app.string.at_notify_sys_btn_deny'));
  }
  if (action === 'reply') {
    return t($r('app.string.at_notify_sys_btn_reply'));
  }
  return t($r('app.string.common_view'));
}

function shortSender(mxid: string): string {
  if (mxid.length === 0) {
    return '';
  }
  const s: string = mxid.startsWith('@') ? mxid.substring(1) : mxid;
  const i: number = s.indexOf(':');
  return i > 0 ? s.substring(0, i) : s;
}

function parseKeys(raw: string): string[] {
  if (raw.length === 0) {
    return [];
  }
  try {
    const parsed: Object = JSON.parse(raw);
    if (!Array.isArray(parsed)) {
      return [];
    }
    const out: string[] = [];
    for (const item of parsed as Object[]) {
      if (typeof item === 'string') {
        out.push(item as string);
      }
    }
    return out;
  } catch (e) {
    return [];
  }
}

async function saveNotified(keys: string[]): Promise<void> {
  void await kvSet(KV_NOTIFIED, JSON.stringify(keys));
}

async function makeAgent(params: Record<string, Object>, reqCode: number): Promise<WantAgent | null> {
  if (appCtx === null) {
    return null;
  }
  try {
    // 本 SDK 的 Want 无参构造 + 字段赋值（d.ts 无带参构造器）
    const want: Want = new Want();
    want.bundleName = appCtx.abilityInfo.bundleName;
    want.abilityName = ENTRY_ABILITY;
    want.parameters = params;
    const info: wantAgent.WantAgentInfo = {
      wants: [want],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: reqCode
    };
    return await wantAgent.getWantAgent(info);
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'makeAgent failed: %{public}s', JSON.stringify(e));
    return null;
  }
}

async function doPublish(id: number, title: string, text: string,
  bodyParams: Record<string, Object>, reqCode: number, buttons: NotifyButton[]): Promise<void> {
  const agent: WantAgent | null = await makeAgent(bodyParams, reqCode);
  if (agent === null) {
    return;
  }
  const content: notificationManager.NotificationContent = {
    notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
    normal: {
      title: title,
      text: text
    }
  };
  const req: notificationManager.NotificationRequest = {
    id: id,
    content: content,
    notificationSlotType: notificationManager.SlotType.SOCIAL_COMMUNICATION,
    tapDismissed: true,
    wantAgent: agent
  };
  if (buttons.length > 0) {
    const arr: Array<notificationManager.NotificationActionButton> = [];
    for (const b of buttons) {
      if (arr.length >= 2) {   // 手机最多 2 枚 actionButton（Step 0 验证口径）
        break;
      }
      const bAgent: WantAgent | null = await makeAgent(b.params, reqCode);
      if (bAgent === null) {
        continue;
      }
      const btn: notificationManager.NotificationActionButton = { title: b.title, wantAgent: bAgent };
      if (b.inputKey.length > 0) {
        btn.userInput = { inputKey: b.inputKey };
      }
      arr.push(btn);
    }
    if (arr.length > 0) {
      req.actionButtons = arr;
    }
  }
  try {
    await notificationManager.publish(req);
  } catch (e) {
    const err: BusinessError = e as BusinessError;
    if (err.code === ERR_NOTIFY_DISABLED) {
      // 通知总开关关 → 引导开启（kv 记一次，不反复打扰）
      void requestEnableNow();
      return;
    }
    hilog.warn(DOMAIN, TAG, 'publish failed code=%{public}d: %{public}s', err.code, JSON.stringify(e));
  }
}

async function ensureNotifyPermission(): Promise<void> {
  try {
    const en: boolean = await notificationManager.isNotificationEnabled();
    enabled = en;
    if (!en) {
      void requestEnableNow();
    }
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'isNotificationEnabled failed: %{public}s', JSON.stringify(e));
  }
}

async function requestEnableNow(): Promise<void> {
  const ctx = appCtx;
  if (ctx === null) {
    return;
  }
  const asked: string = await kvGet(KV_PERM_ASKED);
  if (asked === '1') {
    return;
  }
  void kvSet(KV_PERM_ASKED, '1').catch((err: BusinessError) => {
    hilog.warn(DOMAIN, TAG, 'kvSet asked-flag failed: %{public}s', err.message);
  });
  try {
    await new Promise<void>((resolve, reject) => {
      notificationManager.requestEnableNotification(ctx, (err: BusinessError) => {
        if (err) {
          reject(err);
        } else {
          resolve();
        }
      });
    });
    enabled = await notificationManager.isNotificationEnabled();
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'requestEnableNotification failed: %{public}s', JSON.stringify(e));
  }
}

// ==================== 待决策轮询（30s，前台单链；三源池 fresh 检测） ====================

function startPoll(): void {
  if (attentionPoller !== null) {
    return;
  }
  void tickPending();   // 回前台立即补一轮（首轮只记基线，不补发存量）
  attentionPoller = new AtPoller((): Promise<boolean> => {
    return tickPending();
  }, POLL_MS);
  attentionPoller.start();
}

function stopPoll(): void {
  if (attentionPoller !== null) {
    attentionPoller.stop();
    attentionPoller = null;
  }
}

async function tickPending(): Promise<boolean> {
  if (!enabled) {
    return true;
  }
  const c: AtConnection | null = appCtx === null ? null : await loadConnectionSafe(appCtx);
  if (c === null) {
    return true;
  }
  // 三源池 sync（各源自带 30s 缓存；单源失败保该源旧池，不触发退避）
  const attnData: AttentionData | null = await syncPendingSources(c);
  // fresh 检测 = 三源池未 resolved 项（池内项 resolve 即移出）；
  // 统一 id：attention 项 id 与旧 notified 键同构（task_id:kind:attempt），KV 基线连续
  const pool: PendingItem[] = getPendingItems();
  if (!seenInit) {
    // 首次轮询只记基线：存量待决策不补发系统通知（避免开 App 刷屏）
    const keys: string[] = [];
    for (const p of pool) {
      keys.push(p.id);
    }
    seenInit = true;
    void saveNotified(keys);
    return true;
  }
  const fresh: PendingItem[] = [];
  for (const p of pool) {
    if (notifiedKeys.indexOf(p.id) < 0) {
      fresh.push(p);
    }
  }
  if (fresh.length === 0) {
    return true;
  }
  const n: number = Math.min(fresh.length, MAX_FRESH_PER_TICK);
  const next: string[] = [];
  for (const k of notifiedKeys) {
    next.push(k);
  }
  for (let i = 0; i < n; i++) {
    publishPoolItem(fresh[i], attnData);
    next.push(fresh[i].id);
  }
  notifiedKeys = next.length > MAX_NOTIFIED ? next.slice(next.length - MAX_NOTIFIED) : next;
  void saveNotified(notifiedKeys);
  return true;
}

// 按源分路发布：attention 保留原按钮/快速回复形态；interrupt 直达项目；mention 直达房间
function publishPoolItem(p: PendingItem, attnData: AttentionData | null): void {
  if (p.source === 'attention') {
    if (attnData === null) {
      return;   // attention 源本轮取数失败 → 无法反查原项，下轮重试
    }
    const it: AttentionItem | null = findAttentionByKey(attnData.items, p.id);
    if (it !== null) {
      publishAttentionItem(it);
    }
  } else if (p.source === 'interrupt') {
    publishPoolInterrupt(p);
  } else if (p.source === 'room_message') {
    publishPoolMention(p);
  }
}

function findAttentionByKey(items: AttentionItem[], key: string): AttentionItem | null {
  for (const it of items) {
    if (attentionRowKeyOf(it) === key) {
      return it;
    }
  }
  return null;
}
