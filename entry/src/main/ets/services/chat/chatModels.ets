/*
 * 聊天数据层 · 共享模型（纯类型 + 构造器）。
 *
 * 消息面模型逐条对齐 Web 前端 api.ts / roomHistory.ts 契约：RoomMessage（消息行
 * 全字段）、RoomMessagesPage（分页页）、SearchResultItem/SearchPage（搜索）、
 * EventContextPage（上下文页）、MarkReadResult（已读标记）、SendMention（提及）、
 * LiveMergeResult（流式合并结果）、ApprovalCmds（审批命令对）、FileTarget（文件
 * 下载出口）、MemberMessage（成员详情消息）、LoopMode/WorkerLoopStatus（Worker
 * 循环状态）。RoomReply 不导出——构造统一走 roomReplyOf 出口（与旧 AtChat 口径
 * 一致）。
 */
import { FileRef } from '../FileRefs';

// 导出仅为跨模块（chatParse/chatSendContent）类型引用；AtChat barrel 不再导出
// 它（旧 AtChat.ets 中为私有接口，对外 API 面不变）。
export interface RoomReply {
  eventId: string;
  sender: string;
  body: string;
}

export interface RoomMessage {
  eventId: string;
  sender: string;
  ts: number;
  body: string;
  html: string;
  msgtype: string;
  url: string;
  filename: string;
  mimetype: string;
  size: number;
  edited: boolean;
  redacted: boolean;
  reply: RoomReply | null;
  workflow: Record<string, Object> | null;
  // 团队共享文件引用（com.agentteams.file_refs content 键归一；空=无）
  fileRefs: FileRef[];
  reactions: Record<string, number>;
  pending: boolean;
  failed: boolean;
}

export function emptyRoomMessage(): RoomMessage {
  const m: RoomMessage = {
    eventId: '', sender: '', ts: 0, body: '', html: '', msgtype: 'm.text',
    url: '', filename: '', mimetype: '', size: 0,
    edited: false, redacted: false, reply: null, workflow: null,
    fileRefs: [], reactions: {}, pending: false, failed: false
  };
  return m;
}

// 由消息构造引用（乐观 pending 行带 reply 用；AtChat 对外构造统一走此出口，
// RoomReply 不进 barrel 再导出）
export function roomReplyOf(m: RoomMessage): RoomReply {
  const r: RoomReply = { eventId: m.eventId, sender: m.sender, body: m.body };
  return r;
}

export interface RoomMessagesPage {
  messages: RoomMessage[];
  end: string;
  start: string;
  // 'not_found' = HTTP 404（房间不存在 / 未加入）
  error: string;
  // 二级缓存：取数失败回退的旧缓存页 = true（UI 可标「已缓存」）；缺省/ false = 实取
  stale?: boolean;
}

export interface SearchResultItem {
  roomId: string;
  roomName: string;
  eventId: string;
  sender: string;
  body: string;
  ts: number;
}

// 搜索首页缓存载体（AtChat.searchMessages 与 payload 函数字面量共用）
export interface SearchPage {
  ok: boolean;
  count: number;
  nextBatch: string;
  results: SearchResultItem[];
  // 服务端 detail（!ok 时；502 透传 Matrix 错误原因），供面板展示分类提示
  err: string;
  // 二级缓存：取数失败回退的旧缓存页 = true（数据层标记，UI 不消费）；缺省/ false = 实取
  stale?: boolean;
}

export interface EventContextPage {
  eventsBefore: RoomMessage[];
  event: RoomMessage | null;
  eventsAfter: RoomMessage[];
}

export interface MarkReadResult {
  ok: boolean;
  marked: number;
  skipped: number;
  errors: string[];
}

export interface SendMention {
  mxid: string;
  localpart: string;
}

export interface LiveMergeResult {
  merged: RoomMessage[];
  changed: boolean;
}

// 审批命令对（与 Web parseApproval 同判据）
export interface ApprovalCmds {
  approveCmd: string;
  denyCmd: string;
}

export interface FileTarget {
  // 直连 http(s) 地址（mxc 为空）
  directUrl: string;
  // 插件代理路径（空 = 无可用出口）
  proxyPath: string;
  raw: string;
}

// 成员详情：某成员在房间内的最近消息（与 Web 插件 member/messages 端点同源）
export interface MemberMessage {
  eventId: string;
  sender: string;
  body: string;
  ts: number;
}

export interface LoopMode {
  id: string;
  name: string;
  slashCommand: string;
  description: string;
  source: string;
}

export interface WorkerLoopStatus {
  state: string; // idle | running | awaiting_user
  mode: LoopMode | null;
}
