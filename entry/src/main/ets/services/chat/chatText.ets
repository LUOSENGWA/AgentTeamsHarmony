/*
 * 聊天数据层 · 纯文本函数（无模块状态、
 * 无网络——全部函数逐字搬迁，判据/正则/文案口径不变）。
 *
 * 覆盖：
 * - MXID localpart / 显示名归一（senderShortName）
 * - @提及渲染（markdown 链接形态 / 纯文本短名）与提及检测（localpart +
 *   display_name 双匹配、大小写不敏感、后随 [\w.=-] 不命中）
 * - 工具消息 / thinking 消息判据与名称、审批命令对解析
 * - 文件名截断（保扩展名）
 * - 文件/图 URL → 下载出口（mxc:// 代理路径 / http(s) 直连）
 * - 产物验收文案（✅/📝 识别锚点，措辞改动会断 Agent 侧验收流程）
 * - SSE room_message 帧 → 可直合消息（非 m.text / 带 relates_to 返回 null）
 */
import { objOf, strOf, numOf } from '../JsonUtil';
import { t } from '../I18n';
import {
  RoomMessage,
  SendMention,
  ApprovalCmds,
  FileTarget,
  emptyRoomMessage
} from './chatModels';

function escapeHtml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

function escapeRe(s: string): string {
  return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

export function txnId(prefix: string): string {
  return `${prefix}-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
}

// MXID → localpart：@alice:example.org → alice（同时剥 /device 与 :server[:port]）
function localpartOf(mxid: string): string {
  const at: number = mxid.lastIndexOf('@');
  let s: string = at >= 0 ? mxid.substring(at + 1) : mxid;
  const slash: number = s.indexOf('/');
  if (slash >= 0) {
    s = s.substring(0, slash);
  }
  // 首个 ':' 起为 server[:port]：@user:host:6867 → user
  const colon: number = s.indexOf(':');
  return colon >= 0 ? s.substring(0, colon) : s;
}

// 房间内显示名：display_name（非空）否则 localpart
export function senderShortName(mxid: string, members: Record<string, Object>): string {
  const m: Record<string, Object> | null = objOf(members[mxid]);
  if (m !== null) {
    const d: string = strOf(m, 'display_name', '').trim();
    if (d.length > 0) {
      return d;
    }
  }
  return localpartOf(mxid);
}

// 正文里的 MXID 提及（@user:server[:port]）
const MENTION_MXID_RE: RegExp = /@([A-Za-z0-9._=\-/+]+):([A-Za-z0-9.\-]+(?::\d+)?)/g;

/**
 * 渲染侧 @提及归一：把正文里的完整 MXID（@user:matrix-host:6867）换成
 * `[@显示名](mention:@user:matrix-host:6867)` 链接形态——Markdown 用 linkColor
 * 着色、点击由 openLinkCore 分流到成员卡。自己被打点的提及加粗强调。
 * 只影响展示，不改发送内容（m.mentions / formatted_body 仍由发送侧负责）。
 * 无 '@' 或无可解析 MXID 时原样返回（纯文本/流式半帧零成本）。
 */
export function renderMentionsAsLinks(body: string, members: Record<string, Object>,
  myUserId: string): string {
  if (body.length === 0 || body.indexOf('@') < 0) {
    return body;
  }
  return body.replace(MENTION_MXID_RE, (whole: string, lp: string, srv: string): string => {
    const mxid: string = `@${lp}:${srv}`;
    const label: string = senderShortName(mxid, members);
    const md: string = `[@${label}](mention:${mxid})`;
    return myUserId.length > 0 && mxid === myUserId ? `**${md}**` : md;
  });
}

/**
 * 纯文本场景（输入条引用条等，非 markdown）的 @提及归一：
 * 只把完整 MXID 换成 `@显示名`，不加链接、不改其它字符。
 */
export function mentionShortNames(text: string, members: Record<string, Object>): string {
  if (text.length === 0 || text.indexOf('@') < 0) {
    return text;
  }
  return text.replace(MENTION_MXID_RE, (whole: string, lp: string, srv: string): string => {
    return `@${senderShortName(`@${lp}:${srv}`, members)}`;
  });
}

// 工具消息判据（折叠气泡）：行首可选「名称：」前缀 + 🔧/✅/❌ + 工具名
const TOOL_MSG_RE: RegExp = /^\s*(?:[^\n:]{1,80}:\s*)?(?:🔧|✅|❌)\s*(?:\*\*)?[A-Za-z0-9_.-]+/;

export function isToolMessage(body: string): boolean {
  return TOOL_MSG_RE.test(body);
}

// 工具消息名称（🔧/✅/❌ 后首个标识符）
export function toolNameOf(body: string): string {
  const mt: RegExpExecArray | null = /(?:🔧|✅|❌)\s*(?:\*\*)?([A-Za-z0-9_.-]+)/.exec(body);
  return mt !== null ? mt[1] : '';
}

// 房间流 thinking 判据（桥契约：m.notice + 首行 `Thinking:` 前缀，同一 event_id 反复 m.replace 累计全文）
const THINKING_PREFIX_RE: RegExp = /^Thinking:[ \t]*\r?\n/;

export function isThinkingMessage(m: RoomMessage): boolean {
  return m.msgtype === 'm.notice' && THINKING_PREFIX_RE.test(m.body);
}

// 剥 `Thinking:` 前缀行与紧随空行，留思考正文
export function thinkingBodyOf(body: string): string {
  const m: RegExpExecArray | null = THINKING_PREFIX_RE.exec(body);
  if (m === null) {
    return body;
  }
  let rest: string = body.substring(m[0].length);
  while (rest.startsWith('\r\n') || rest.startsWith('\n')) {
    rest = rest.startsWith('\r\n') ? rest.substring(2) : rest.substring(1);
  }
  return rest;
}

// 审批命令对（与 Web parseApproval 同判据）
export function parseApprovalCmds(body: string): ApprovalCmds | null {
  if (body.includes('🛡️') && body.includes('Approval Required')) {
    const c: ApprovalCmds = { approveCmd: '/approval approve', denyCmd: '/approval deny' };
    return c;
  }
  if (body.includes('⏳') && body.includes('Waiting for approval')) {
    const c: ApprovalCmds = { approveCmd: '/approve', denyCmd: '拒绝' };
    return c;
  }
  return null;
}

// 文件名截断（保扩展名；max 默认 19）
export function truncateFilename(name: string, max: number = 19): string {
  if (name.length <= max) {
    return name;
  }
  const dot: number = name.lastIndexOf('.');
  const ext: string = dot > 0 ? name.substring(dot) : '';
  if (ext.length > 0 && name.length - ext.length > max - ext.length - 1) {
    const head: string = name.substring(0, max - ext.length - 1);
    return `${head}…${ext}`;
  }
  return name.substring(0, max - 1) + '…';
}

// mxc://server/mediaId → 插件媒体代理路径（经 urlOf 拼出完整 URL；下载需 Bearer）
function mxcToMediaPath(mxc: string): string {
  const m: RegExpMatchArray | null = mxc.match(/^mxc:\/\/([^/]+)\/(.+)$/);
  if (m === null) {
    return '';
  }
  return `/media/${m[1]}/${encodeURIComponent(m[2])}`;
}

// 消息里的文件/图 URL → 下载出口（代理优先，直连兜底）
export function resolveFileTarget(raw: string): FileTarget {
  if (/^https?:\/\//i.test(raw)) {
    const t: FileTarget = {
      directUrl: raw,
      proxyPath: `/media/proxy?url=${encodeURIComponent(raw)}`,
      raw: raw
    };
    return t;
  }
  if (raw.startsWith('mxc://')) {
    const p: string = mxcToMediaPath(raw);
    const t: FileTarget = {
      directUrl: '',
      proxyPath: p,
      raw: raw
    };
    return t;
  }
  const t: FileTarget = { directUrl: '', proxyPath: '', raw: raw };
  return t;
}

// 提及检测（对齐 Web detectMentions：localpart 与 display_name 双匹配，
// 后随 [\w.=-] 不命中；大小写不敏感）
function detectMentions(text: string, members: Record<string, Object>): string[] {
  const out: string[] = [];
  const keys: string[] = Object.keys(members);
  for (const mxid of keys) {
    const m: Record<string, Object> | null = objOf(members[mxid]);
    const local: string = localpartOf(mxid).toLowerCase();
    if (local.length === 0) {
      continue;
    }
    const disp: string = m !== null ? strOf(m, 'display_name', '').trim().toLowerCase() : '';
    const reLocal: RegExp = new RegExp('@' + escapeRe(local) + '(?![\\w.=-])', 'i');
    if (reLocal.test(text)) {
      out.push(mxid);
      continue;
    }
    if (disp.length > 0) {
      const reDisp: RegExp = new RegExp('@' + escapeRe(disp) + '(?![\\w.=-])', 'i');
      if (reDisp.test(text)) {
        out.push(mxid);
      }
    }
  }
  return out;
}

export function mentionsOf(text: string, members: Record<string, Object>): SendMention[] {
  const found: string[] = detectMentions(text, members);
  const out: SendMention[] = [];
  for (const mxid of found) {
    const s: SendMention = { mxid: mxid, localpart: localpartOf(mxid) };
    out.push(s);
  }
  return out;
}

// 提及富文本（对齐 Web buildMentionHtml：转义后把 @local 换成 matrix.to 链接）
export function buildMentionHtml(body: string, mentions: SendMention[]): string {
  let html: string = escapeHtml(body);
  for (const m of mentions) {
    const re: RegExp = new RegExp('@' + escapeRe(m.localpart) + '(?![\\w.])', 'g');
    const link: string = `<a href="https://matrix.to/#/${encodeURIComponent(m.mxid)}" class="mx-Mention">@${escapeHtml(m.localpart)}</a>`;
    html = html.replace(re, link);
  }
  return html;
}

// 验收消息文案（与 Web RoomChat handleDeliverable 同式）——✅/📝 标记是
// Agent 侧 SOUL「交付 → 等验收」流程的识别锚点，措辞改动会断掉验收识别
export function deliverableName(m: RoomMessage): string {
  if (m.filename.length > 0) {
    return m.filename;
  }
  return m.body.length > 0 ? m.body : t($r('app.string.at_art_attachment'));
}

export function deliverableAcceptLine(name: string): string {
  return `✅ 已验收「${name}」，交付通过，可以收尾。`;
}

export function deliverableReviseLine(name: string, note: string): string {
  return `📝 「${name}」修改意见：${note}`;
}

// SSE 帧 event 段 → 可直合消息；非 m.text / 带 relates_to（回复、线程、回应）
// 返回 null，调用方回落轮询取全量
export function sseFrameToMessage(event: Record<string, Object>): RoomMessage | null {
  const msgtype: string = strOf(event, 'msgtype', 'm.text');
  if (msgtype !== 'm.text') {
    return null;
  }
  const relatesRaw: Object = event['relates_to'];
  if (relatesRaw !== undefined && relatesRaw !== null) {
    return null;
  }
  const eventId: string = strOf(event, 'event_id', '');
  if (eventId.length === 0) {
    return null;
  }
  const m: RoomMessage = emptyRoomMessage();
  m.eventId = eventId;
  m.sender = strOf(event, 'sender', '');
  m.ts = numOf(event, 'ts', Date.now());
  m.body = strOf(event, 'body', '');
  return m;
}
