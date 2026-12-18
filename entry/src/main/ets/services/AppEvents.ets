/*
 * 应用内深链事件总线（跨组件请求导航 + 连接状态广播）。
 * 参数用模块级变量传递，避免 emitter 载荷走无类型对象字面量（ArkTS 限制）。
 */
import { emitter } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const NOTIFY_LOG_DOMAIN: number = 0xFF00;
const NOTIFY_LOG_TAG: string = 'atNotify';
// 「连接存储被别处改写」事件：设置页切换/移除/断开/重连后发一条，会话页据此重取当前连接并复核。
// 与 CONN_CHANGE_EVENT 分开，避免会话页自发自收（它自己也会发 CONN_CHANGE_EVENT）造成重连死循环。
export const CONN_STORE_EVENT: string = 'qp_conn_store_change';
// 请求切到某个底部页签：二级页（设置页「当前 Agent」等行）拿不到 HdsTabsController，
// 由根页（Index）订阅后用控制器切页（走与点击页签同一路径：onChange → enterTab）。
export const TAB_SWITCH_EVENT: string = 'qwenpaw.tab.switch';
// 工作台实时层（AtLive）的广播：
//   房间列表变更（SSE room_list_update / 重连补拉 / 兜底轮询落定）
export const ATLIVE_ROOMS_EVENT: string = 'at_live_rooms';
//   通知类事件（mention / approval_request / approval_resolved / invite / task_status）
export const ATLIVE_NOTIFY_EVENT: string = 'at_live_notify';
//   工作流事件（task_status 落定前先行）
export const ATLIVE_WORKFLOW_EVENT: string = 'at_live_workflow';
//   Worker 会话三态灯派生（AtWorkerSession）：byMxid/workerMxids 值门翻转后广播，
//   聊天页（成员面板 / 房头 / DM 卡）按 mxid 取灯态重渲
export const ATWORKER_SESSION_EVENT: string = 'at_worker_session';
// 请求打开某个房间（首页「最近动态」/ 通知中心跳房间；根页按宽窄分流：
// 窄屏 / 分栏走 pushRoute 二级页，宽屏非分栏改发 INLINE 事件由聊天页右栏内联打开）
export const CHAT_OPEN_ROOM_EVENT: string = 'at_chat_open_room';
// 请求内联打开某个房间（聊天页宽屏双栏消费：右栏直接渲染房间，不压二级页）
export const CHAT_OPEN_ROOM_INLINE_EVENT: string = 'at_chat_open_room_inline';
// 请求打开某个工作流项目（聊天「工作流进行中」卡）：根页弹栈到根 + 切「工作流」页签 + 看板定位该项目
export const WF_OPEN_PROJECT_EVENT: string = 'at_wf_open_project';
// 请求打开团队页并展开指定 Worker（消息行头像菜单「Worker配置（审批模式）」）：
// 根页弹栈到根 + 切「工作台」页签 + pushRoute('team')，团队页落页后展开该 Worker 详情
export const WORKER_DETAIL_EVENT: string = 'at_worker_detail';
// 请求打开通知弹窗（标题栏铃铛 / 首页快捷入口；通知中心以半模态呈现，根页持有面板开关）
export const INBOX_OPEN_EVENT: string = 'at_inbox_open';
// 请求打开通知中心页（系统通知深链：AtNotify 解析 onNewWant 参数后发出，
// 载荷 focusTaskId 定位待决策项 + prefill 预填答题表单；根页 pushRoute('notifycenter')）
export const NOTIFYCENTER_OPEN_EVENT: string = 'at_notifycenter_open';
// 前台通知卡片事件（实时层在前台收到通知类事件时发出；根页在窗口顶部弹出卡片，
// 对齐插件「新审批/新事件前台弹窗」口径——前台走应用内卡片，不再发系统通知）
export const AT_NOTIFY_POPUP_EVENT: string = 'at_notify_popup';
// 前后台翻转广播（AtPoller.atPollerSetForeground 内发出）：非 AtPoller 的自适应轮询链
// （SGLang 1s/5s 单链等）订阅此事件回前台 re-arm；当前前台态经 AtPoller.isAppForeground() 读取
export const APP_FOREGROUND_EVENT: string = 'at_app_foreground';
// 房间详情页 → 房间面板：免打扰 / 隐藏工具消息 / 重命名等设置项变更（载荷 roomId，
// 面板只处理自己所属的房间），面板据此重取房头 / 重读偏好 / 提交窗口
export const ROOM_SETTINGS_EVENT: string = 'at_room_settings_changed';
// 房间详情页房内搜索命中 → 回房间面板定位某条消息（roomId + eventId）
export const ROOM_JUMP_EVENT: string = 'at_room_jump';
// 房间详情页 → 房间面板：向输入框预填文本（「开始任务」模板 / 成员面板 @提及），
// 面板落页（或已在栈中）后消费一次
export const ROOM_PREFILL_EVENT: string = 'at_room_prefill';

// 房间页的路由参数（router_map 里 name = 'chatroom'）：
// jumpEventId 非空 = 打开后定位到该消息（搜索/通知跳转），空 = 直接落底；
// 页面需自行 pop（退出房间）/ push（成员面板开私聊），故随参数带导航栈
export interface ChatRoomParam {
  stack: NavPathStack;
  roomId: string;
  jumpEventId: string;
}

// 只带导航栈的通用页面入参（页面自行 pop / push，如平台部署页）
export interface StackOnlyParam {
  stack: NavPathStack;
}

// 工作流项目详情的路由参数（router_map 里 name = 'wfproject'）：
// runId = 项目 id；view = 详情页形态（card / topo，与看板当前视图一致）。
// 分栏下由看板（左栏）点选项目 swapRoute 到右栏；页面需自行 pop（退出详情），故随参数带导航栈。
export interface WfProjectParam {
  stack: NavPathStack;
  runId: string;
  view: string;
}

// 团队页的路由参数（router_map 里 name = 'team'）：
// workerName 非空 = 落页后展开该 Worker 配置详情（消息行头像菜单深链）；空 = 普通团队页。
// 页面需自行 pop（退出团队页），故随参数带导航栈。
export interface WorkerDetailParam {
  stack: NavPathStack;
  workerName: string;
}

// 前台通知卡片载荷（kind 决定图标与点击去向；roomId 非空 = 点击开对应房间）
export interface AtNotifyPopup {
  kind: string; // 'approval' | 'mention' | 'invite' | 'task'
  title: string;
  text: string;
  roomId: string;
  done: boolean; // task 专用：是否终态（决定图标）
}

// 房间详情页的路由参数（router_map 里 name = 'roomdetail'）：
// 页面自行 pop（返回房间 / 动作完成），故随参数带导航栈
export interface RoomDetailParam {
  stack: NavPathStack;
  roomId: string;
}

// 通知中心页的路由参数（router_map 里 name = 'notifycenter'）：
// focusTaskId 非空 = 系统通知按钮深链落页后定位该待决策项；
// prefill 非空 = 通知快速回复输入框回传文本，预填定位项的答题表单（仍走提交确认）；
// 均空 = 铃铛 / 首页入口普通打开。页面需自行出栈（切页签退栈或返回键），故随参数带导航栈。
export interface NotifyCenterParam {
  stack: NavPathStack;
  focusTaskId: string;
  prefill: string;
}

let pendingTabIndex: number = -1;
let pendingChatRoomId: string = '';
let pendingChatEventId: string = '';
let pendingChatInlineRoomId: string = '';
let pendingChatInlineEventId: string = '';
let pendingWfRunId: string = '';
let pendingWorkerName: string = '';
let pendingNotifyPopup: AtNotifyPopup | null = null;
let pendingNotifyCenterFocus: string = '';
let pendingNotifyCenterPrefill: string = '';
let pendingRoomSettingsId: string = '';
let pendingJumpRoomId: string = '';
let pendingJumpEventId: string = '';
let pendingPrefillRoomId: string = '';
let pendingPrefillText: string = '';
let pendingPrefillLabel: string = '';

// 账号切换/登出：清空未消费的深链请求（旧账号 roomId/eventId/runId/通知深链不得在
// 新账号里被消费落页）
export function resetPendingNavigation(): void {
  pendingTabIndex = -1;
  pendingChatRoomId = '';
  pendingChatEventId = '';
  pendingChatInlineRoomId = '';
  pendingChatInlineEventId = '';
  pendingWfRunId = '';
  pendingWorkerName = '';
  pendingNotifyPopup = null;
  pendingNotifyCenterFocus = '';
  pendingNotifyCenterPrefill = '';
  pendingRoomSettingsId = '';
  pendingJumpRoomId = '';
  pendingJumpEventId = '';
  pendingPrefillRoomId = '';
  pendingPrefillText = '';
  pendingPrefillLabel = '';
}

// 房间详情页 → 面板：设置项变更（免打扰 / 隐藏工具消息 / 重命名）
export function requestRoomSettingsChanged(roomId: string): void {
  pendingRoomSettingsId = roomId;
  emitter.emit(ROOM_SETTINGS_EVENT);
}

export function takeRoomSettingsChanged(): string {
  const value: string = pendingRoomSettingsId;
  pendingRoomSettingsId = '';
  return value;
}

// 房间详情页房内搜索命中 → 面板定位消息
export function requestRoomJump(roomId: string, eventId: string): void {
  pendingJumpRoomId = roomId;
  pendingJumpEventId = eventId;
  emitter.emit(ROOM_JUMP_EVENT);
}

export interface RoomJumpRequest {
  roomId: string;
  eventId: string;
}

export function takeRoomJump(): RoomJumpRequest {
  const param: RoomJumpRequest = {
    roomId: pendingJumpRoomId,
    eventId: pendingJumpEventId
  };
  pendingJumpRoomId = '';
  pendingJumpEventId = '';
  return param;
}

// 房间详情页 → 面板：输入框预填（label 非空 = 追加 @提及目标）
export function requestRoomPrefill(roomId: string, text: string, label: string = ''): void {
  pendingPrefillRoomId = roomId;
  pendingPrefillText = text;
  pendingPrefillLabel = label;
  emitter.emit(ROOM_PREFILL_EVENT);
}

export interface RoomPrefillRequest {
  roomId: string;
  text: string;
  label: string;
}

export function takeRoomPrefill(): RoomPrefillRequest {
  const param: RoomPrefillRequest = {
    roomId: pendingPrefillRoomId,
    text: pendingPrefillText,
    label: pendingPrefillLabel
  };
  pendingPrefillRoomId = '';
  pendingPrefillText = '';
  pendingPrefillLabel = '';
  return param;
}

// 请求切到某个底部页签（0=主页 / 1=聊天 / 2=工作流 / 3=工作台）
export function requestTab(index: number): void {
  pendingTabIndex = index;
  emitter.emit(TAB_SWITCH_EVENT);
}

export function takeTabRequest(): number {
  const value: number = pendingTabIndex;
  pendingTabIndex = -1;
  return value;
}

// 「连接存储被改写」广播（由设置页/部署页在切换或断开后调用）
export function notifyConnectionStoreChange(): void {
  emitter.emit(CONN_STORE_EVENT);
}

// 请求打开房间（eventId 可空：仅开房间、不定位）
export function requestChatRoom(roomId: string, eventId: string = ''): void {
  pendingChatRoomId = roomId;
  pendingChatEventId = eventId;
  emitter.emit(CHAT_OPEN_ROOM_EVENT);
}

export interface ChatRoomRequest {
  roomId: string;
  eventId: string;
}

export function takeChatOpenRoom(): ChatRoomRequest {
  const param: ChatRoomRequest = {
    roomId: pendingChatRoomId,
    eventId: pendingChatEventId
  };
  pendingChatRoomId = '';
  pendingChatEventId = '';
  return param;
}

// 请求打开通知中心（focusTaskId / prefill 可空，见 NOTIFYCENTER_OPEN_EVENT）
export function requestNotifyCenter(focusTaskId: string = '', prefill: string = ''): void {
  pendingNotifyCenterFocus = focusTaskId;
  pendingNotifyCenterPrefill = prefill;
  emitter.emit(NOTIFYCENTER_OPEN_EVENT);
}

export interface NotifyCenterRequest {
  focusTaskId: string;
  prefill: string;
}

export function takeNotifyCenterRequest(): NotifyCenterRequest {
  const param: NotifyCenterRequest = {
    focusTaskId: pendingNotifyCenterFocus,
    prefill: pendingNotifyCenterPrefill
  };
  pendingNotifyCenterFocus = '';
  pendingNotifyCenterPrefill = '';
  return param;
}

// 请求内联打开房间（宽屏双栏右栏；ChatPane 消费一次）
export function requestChatOpenRoomInline(roomId: string, eventId: string = ''): void {
  pendingChatInlineRoomId = roomId;
  pendingChatInlineEventId = eventId;
  emitter.emit(CHAT_OPEN_ROOM_INLINE_EVENT);
}

export function takeChatOpenRoomInline(): ChatRoomRequest {
  const param: ChatRoomRequest = {
    roomId: pendingChatInlineRoomId,
    eventId: pendingChatInlineEventId
  };
  pendingChatInlineRoomId = '';
  pendingChatInlineEventId = '';
  return param;
}

// 请求打开工作流项目（runId 非空才派发；根页 takeWfOpenProject 消费一次）
export function requestWfProject(runId: string): void {
  if (runId.length === 0) {
    return;
  }
  pendingWfRunId = runId;
  emitter.emit(WF_OPEN_PROJECT_EVENT);
}

export function takeWfOpenProject(): string {
  const value: string = pendingWfRunId;
  pendingWfRunId = '';
  return value;
}

// 请求打开团队页并展开指定 Worker（workerName 非空才派发；根页 takeWorkerDetail 消费一次）
export function requestWorkerDetail(workerName: string): void {
  if (workerName.length === 0) {
    return;
  }
  pendingWorkerName = workerName;
  emitter.emit(WORKER_DETAIL_EVENT);
}

export function takeWorkerDetail(): string {
  const value: string = pendingWorkerName;
  pendingWorkerName = '';
  return value;
}

// 请求打开通知弹窗（无载荷；根页开面板，面板内容自带数据轮询）
export function requestInboxOpen(): void {
  emitter.emit(INBOX_OPEN_EVENT);
}

// 前后台翻转广播（无载荷；订阅方回前台后自行 re-arm 自适应轮询链，
// 当前前台态读 AtPoller.isAppForeground()，避免 emitter 载荷传布尔的兼容问题）
export function notifyAppForeground(): void {
  emitter.emit(APP_FOREGROUND_EVENT);
}

// 请求前台通知卡片（根页收到后排队显示；同一时刻只显示一张）
export function requestNotifyPopup(popup: AtNotifyPopup): void {
  pendingNotifyPopup = popup;
  // 只记摘要（类型 + 长度）：标题/房间号属会话内容，不进日志
  hilog.info(NOTIFY_LOG_DOMAIN, NOTIFY_LOG_TAG, 'popup kind=%{public}s titleLen=%{public}d roomLen=%{public}d',
    popup.kind, popup.title.length, popup.roomId.length);
  emitter.emit(AT_NOTIFY_POPUP_EVENT);
}

export function takeNotifyPopup(): AtNotifyPopup | null {
  const value: AtNotifyPopup | null = pendingNotifyPopup;
  pendingNotifyPopup = null;
  return value;
}
