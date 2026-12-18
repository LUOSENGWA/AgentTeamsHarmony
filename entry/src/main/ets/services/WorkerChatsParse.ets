/*
 * Worker 会话消息解析层 —— Web 插件 components/WorkerChatsShared.tsx（273L）纯函数全量移植。
 * ArkTS 化：无 unknown → Object + typeof 收窄；Set → 数组 indexOf；可选字段 → '' 空值哨兵。
 *
 * 渲染口径（QwenPaw 会话台语义，非 Element——Element 无思考/工具调用输出适配）：
 * 按 QwenPaw 会话台语义原生重绘（不是 Element）——
 * - reasoning → thinking（灰底块，150 截断）；TOOL_LIKE 12 类 → 紧凑标签行（160 截断 + failed 红）；
 * - steps pill 收起 = 子内容完全不渲染（懒渲染，Web LazyAccordion destroyOnClose 同款）；
 * - 未知块压单行 ≤120（绝不整段 RAW JSON —— 旧版按 b.name 取错层级时曾整段裸露）。
 *
 * 结构正源（qwenpaw/schemas.py + chats/utils.py）：
 * {type, role, content: [{type:"text",text} | {type:"data",data:{call_id,
 * name|tool_name, arguments|output, state?}} | {type:"image",image_url} | {type:"file"}]
 * | string, status}。
 */

import { WorkerChatMessage } from './WorkerChats';
import { t } from './I18n';

// 通道短名（Web 13.8「会话列表拥挤依旧」：全名 Tag 挤爆 64px 列 → 短名；未知值原样回退）。
// Record 字面量键必须加引号（仓内 STATUS_LABEL/workingCache 同款——裸标识符键
// 触发 arkts-no-untyped-obj-literals）
// 2 项中文名短名（dingtalk/feishu）改运行时 i18n 键（at_chan_name_*，与 teamChannels
// channelLabel 共用键；channelLabelOf 调用期求值，WorkerChatsPanel 为页面按需加载）
export const CHANNEL_LABELS: Record<string, string> = {
  'agentteams_matrix': 'Matrix',
  'matrix': 'Matrix',
  'console': 'Console',
  'qq': 'QQ',
  'discord': 'Discord',
  'telegram': 'Telegram',
  'slack': 'Slack',
  'imessage': 'iMessage',
  'mattermost': 'Mattermost',
  'mqtt': 'MQTT',
  'voice': 'Voice'
};

// QwenPaw console constants/channel.ts CHANNEL_COLORS 逐值抄录（色板名与 QwenPaw 原生
// 会话页一致；ArkUI 侧由 channelColorOf 落到具体色值，未映射回退灰）
export const CHANNEL_COLORS: Record<string, string> = {
  'imessage': 'geekblue',
  'discord': 'blue',
  'dingtalk': 'green',
  'feishu': 'volcano',
  'qq': 'gold',
  'telegram': 'geekblue',
  'slack': 'purple',
  'mattermost': 'purple',
  'mqtt': 'orange',
  'console': 'green',
  'matrix': 'red',
  'voice': 'geekblue',
  'sip': 'cyan',
  'wecom': 'olive',
  'xiaoyi': 'cyan',
  'yuanbao': 'lime'
};

// antd 预设色板名 → ArkUI 具体色（抄录表保留 QwenPaw 原色板名，渲染时解析；
// olive/lime 为 antd v5 扩展色板近似值）
const PALETTE_HEX: Record<string, string> = {
  'geekblue': '#2f54eb',
  'blue': '#1677ff',
  'green': '#52c41a',
  'volcano': '#fa541c',
  'gold': '#faad14',
  'purple': '#722ed1',
  'orange': '#fa8c16',
  'red': '#f5222d',
  'cyan': '#13c2c2',
  'olive': '#8a9a00',
  'lime': '#a0d911'
};

// 未映射通道回退灰（描边标签底色）
const CHANNEL_FALLBACK_HEX: string = '#8a8f99';

export function channelLabelOf(channel: string): string {
  if (channel === 'dingtalk') {
    const zh: string = t($r('app.string.at_chan_name_dingtalk'));
    return zh.length > 0 ? zh : channel;
  }
  if (channel === 'feishu') {
    const zh: string = t($r('app.string.at_chan_name_feishu'));
    return zh.length > 0 ? zh : channel;
  }
  const v: string = CHANNEL_LABELS[channel];
  if (v === undefined || v.length === 0) {
    return channel;
  }
  return v;
}

export function channelColorOf(channel: string): string {
  const palette: string = CHANNEL_COLORS[channel];
  if (palette === undefined || palette.length === 0) {
    return CHANNEL_FALLBACK_HEX;
  }
  const hex: string = PALETTE_HEX[palette];
  if (hex === undefined || hex.length === 0) {
    return CHANNEL_FALLBACK_HEX;
  }
  return hex;
}

// QwenPaw Control/Sessions formatTime 同款：无时区后缀按 UTC 归一化（补 Z），
// 渲染本地时区。格式取 zh-CN 数字样式 YYYY-MM-DD HH:mm（手动补零：
// 不依赖 Intl 区域数据，行为确定、深浅色/机型一致）。
// Web 同款 quirk 保留（零漂移）：偏移正则不认尾部裸 Z → 双 Z → 解析失败
// → 原样透传（如 '2026-10-22T08:30:00Z' 直接原样显示）。
const TZ_SUFFIX_RE: RegExp = /[Z+\-]\d{2}:?\d{2}$/;

function pad2(n: number): string {
  return n < 10 ? `0${n}` : `${n}`;
}

export function formatTime(ts: string): string {
  if (ts.length === 0) {
    return '-';
  }
  const normalized: string = TZ_SUFFIX_RE.test(ts) ? ts : `${ts}Z`;
  const d: Date = new Date(normalized);
  if (Number.isNaN(d.getTime())) {
    return ts;
  }
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ` +
    `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

// QwenPaw console responseMessageTypes.ts TOOL_LIKE 集合 + qwenpaw MessageType 的
// mcp_tool_call 族（双源并集，12 类；大小写归一后比较）
const TOOL_LIKE_TYPES: string[] = [
  'plugin_call', 'plugin_call_output',
  'tool_call', 'tool_call_output',
  'function_call', 'function_call_output',
  'component_call', 'component_call_output',
  'mcp_call', 'mcp_call_output',
  'mcp_tool_call', 'mcp_tool_call_output'
];

function isToolLike(type: string): boolean {
  return TOOL_LIKE_TYPES.indexOf(type) >= 0;
}

// 消息结构化 part（MsgPart 移植；detail/image 用 '' 空值哨兵替代 undefined）
export interface WcMsgPart {
  // 'tool' | 'thinking' | 'text' | 'media'
  kind: string;
  // 工具名 / 文本内容 / 媒体名
  label: string;
  // 工具参数 / 输出 / 错误态（已截断、单行化）；'' = 无
  detail: string;
  failed: boolean;
  // 媒体直链（image_url）；'' = 无
  image: string;
}

export interface WcExtracted {
  role: string;
  type: string;
  parts: WcMsgPart[];
}

// steps pill 子项（消息序号 + 结构化结果）
export interface WcStepRef {
  i: number;
  e: WcExtracted;
}

// 会话转录分组项：user/asst/error/system 单消息 或 steps 折叠段
export interface WcDetailItem {
  // 'user' | 'asst' | 'error' | 'system' | 'steps'
  k: string;
  // 单消息序号；steps 段 = -1
  i: number;
  // steps 段为 null
  e: WcExtracted | null;
  items: WcStepRef[];
}

const SQUASH_MAX: number = 160;

function squash(s: string): string {
  return s.length > SQUASH_MAX ? `${s.slice(0, SQUASH_MAX)}…` : s;
}

function singleLine(s: string): string {
  return s.replace(/\s+/g, ' ').trim();
}

function textPart(kind: string, label: string): WcMsgPart {
  const p: WcMsgPart = { kind: kind, label: label, detail: '', failed: false, image: '' };
  return p;
}

// 工具 data 块 → step part。data = {call_id, name, arguments} 调用 /
// {call_id, name, output, state?} 输出（agentscope_msg_to_message）。
// output 优先：state=error|failed → failed；无 output 退回 arguments（不设 failed）
function dataPart(d: Record<string, Object>): WcMsgPart {
  let name: string = 'tool';
  const n: Object = d['name'];
  if (typeof n === 'string' && (n as string).length > 0) {
    name = n as string;
  } else {
    const tn: Object = d['tool_name'];
    if (typeof tn === 'string') {
      name = tn as string;
    }
  }
  const st: Object = d['state'];
  const state: string = typeof st === 'string' ? st as string : '';
  const outRaw: Object = d['output'];
  if (outRaw !== undefined && outRaw !== null) {
    let out: string;
    if (typeof outRaw === 'string') {
      out = outRaw as string;
    } else {
      try {
        out = JSON.stringify(outRaw);
      } catch (e) {
        out = String(outRaw);
      }
    }
    out = singleLine(out);
    const p: WcMsgPart = {
      kind: 'tool', label: name, detail: out.length > 0 ? squash(out) : '',
      failed: state === 'error' || state === 'failed', image: ''
    };
    return p;
  }
  let args: string = '';
  const argsRaw: Object = d['arguments'];
  if (argsRaw !== undefined && argsRaw !== null) {
    if (typeof argsRaw === 'string') {
      args = argsRaw as string;
    } else {
      try {
        args = JSON.stringify(argsRaw);
      } catch (e) {
        args = '';
      }
    }
    if (args.length > 0) {
      args = squash(singleLine(args));
    }
  }
  const p: WcMsgPart = { kind: 'tool', label: name, detail: args, failed: false, image: '' };
  return p;
}

// 单消息 → 结构化 parts（文本 / 思考 / 工具 / 媒体）
export function extractMsg(m: WorkerChatMessage): WcExtracted {
  const role: string = String(m.role || '').toLowerCase();
  const type: string = String(m.type || '').toLowerCase();
  const rawContent: Object | null = m.content;
  // null content（wire 缺字段）→ 空块列表（Web [null] 循环内跳过，结果等价）
  const blocks: Object[] = Array.isArray(rawContent) ? rawContent as Object[]
    : (rawContent === null ? [] : [rawContent]);
  const parts: WcMsgPart[] = [];
  const textKind: string = type === 'reasoning' ? 'thinking' : 'text';
  for (const raw of blocks) {
    if (raw === null || raw === undefined) {
      continue;
    }
    if (typeof raw === 'string') {
      const s: string = raw as string;
      if (s.trim().length > 0) {
        parts.push(textPart(textKind, s));
      }
      continue;
    }
    if (typeof raw !== 'object') {
      continue;
    }
    const b: Record<string, Object> = raw as Record<string, Object>;
    const tv: Object = b['type'];
    const bt: string = typeof tv === 'string' ? (tv as string).toLowerCase() : '';
    const text: Object = b['text'];
    if (typeof text === 'string' && (text as string).trim().length > 0) {
      parts.push(textPart(textKind, text as string));
      continue;
    }
    const data: Object = b['data'];
    // Web 口径 `b.data && typeof b.data === "object"`：数组也进 dataPart（索引取
    // name/output 均 undefined → 落 'tool' 兜底行）——不加 Array 排除保持零漂移
    if (data !== undefined && data !== null && typeof data === 'object' &&
      (bt === 'data' || bt === '')) {
      parts.push(dataPart(data as Record<string, Object>));
      continue;
    }
    const imgUrl: Object = b['image_url'];
    if (bt === 'image' || typeof imgUrl === 'string') {
      const p: WcMsgPart = {
        kind: 'media', label: t($r('app.string.at_chats_image')), detail: '', failed: false,
        image: typeof imgUrl === 'string' ? imgUrl as string : ''
      };
      parts.push(p);
      continue;
    }
    const refusal: Object = b['refusal'];
    if (bt === 'refusal' && typeof refusal === 'string') {
      parts.push(textPart('text', refusal as string));
      continue;
    }
    const fileUrl: Object = b['file_url'];
    const hasFileUrl: boolean = typeof fileUrl === 'string' ? (fileUrl as string).length > 0
      : (fileUrl !== undefined && fileUrl !== null);
    if (bt === 'file' || hasFileUrl) {
      let label: string = t($r('app.string.at_chats_file'));
      const fn: Object = b['file_name'];
      if (typeof fn === 'string' && (fn as string).length > 0) {
        label = fn as string;
      } else {
        const fn2: Object = b['filename'];
        if (typeof fn2 === 'string' && (fn2 as string).length > 0) {
          label = fn2 as string;
        }
      }
      const p: WcMsgPart = { kind: 'media', label: label, detail: '', failed: false, image: '' };
      parts.push(p);
      continue;
    }
    // 未知块：压单行（绝不整段 RAW JSON —— 避免旧版按 b.name 取错层级时整段裸露）
    let s: string = '';
    try {
      s = JSON.stringify(b).replace(/\s+/g, ' ');
    } catch (e) {
      s = '';
    }
    if (s.length > 0) {
      parts.push(textPart('text', s.length > 120 ? `${s.slice(0, 120)}…` : s));
    }
  }
  const ex: WcExtracted = { role: role, type: type, parts: parts };
  return ex;
}

// 消息分类（QwenPaw 会话台语义）：
// user→用户气泡 / error→恒可见红线 / system→居中提示 /
// assistant 有文本→asst（**每条独立气泡**）/ 其余→step（折叠 pill）/
// heartbeat、progress→skip（QwenPaw renderResponseMessage 对两者均不渲染）
export function msgKind(e: WcExtracted): string {
  if (e.type === 'heartbeat' || e.type === 'progress') {
    return 'skip';
  }
  if (e.type === 'error') {
    return 'error';
  }
  if (e.role === 'user') {
    return 'user';
  }
  if (e.role === 'system') {
    return 'system';
  }
  let hasText: boolean = false;
  for (const p of e.parts) {
    if (p.kind === 'text' || p.kind === 'thinking') {
      hasText = true;
      break;
    }
  }
  if (e.role === 'assistant' || e.type === 'result' || e.type === 'message') {
    return hasText ? 'asst' : 'step';
  }
  if (isToolLike(e.type) || e.type === 'reasoning') {
    return 'step';
  }
  return 'step';
}

// 会话转录分组：user/error/system/asst 切段（每条带文本的 assistant 独立成气泡）；
// 连续的 tool/thinking/无文本消息收进 steps pill（收起不渲染子内容，点开懒渲染）
export function groupTurns(msgs: WorkerChatMessage[]): WcDetailItem[] {
  const out: WcDetailItem[] = [];
  let pending: WcStepRef[] = [];
  for (let i = 0; i < msgs.length; i++) {
    const e: WcExtracted = extractMsg(msgs[i]);
    const k: string = msgKind(e);
    if (k === 'skip') {
      continue;
    }
    if (k === 'user' || k === 'error' || k === 'system' || k === 'asst') {
      if (pending.length > 0) {
        const seg: WcDetailItem = { k: 'steps', i: -1, e: null, items: pending };
        out.push(seg);
        pending = [];
      }
      const item: WcDetailItem = { k: k, i: i, e: e, items: [] };
      out.push(item);
    } else {
      const ref: WcStepRef = { i: i, e: e };
      pending.push(ref);
    }
  }
  if (pending.length > 0) {
    const seg: WcDetailItem = { k: 'steps', i: -1, e: null, items: pending };
    out.push(seg);
  }
  return out;
}
