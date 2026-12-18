/*
 * 聊天数据层 · chunk 解析（纯函数、
 * 无模块状态）。
 *
 * 覆盖：
 * - parseChunk：chunk → 消息数组（编辑 m.replace 聚合 + 回复 m.in_reply_to /
 *   m.thread 聚合 + 表情回应 m.reaction 计数聚合 + origin_server_ts 升序稳定
 *   排序；团队共享文件引用 com.agentteams.file_refs 归一）
 * - 房间 state 事件字段读取（content 包装优先、缺失回退顶层）——
 *   fetchRoomInfo（AtChat.ets）派生 RoomInfo 用
 */
import { objOf, strOf, numOf, boolOf } from '../JsonUtil';
import {
  RoomMessage,
  RoomReply,
  emptyRoomMessage
} from './chatModels';
import { FileRef, parseFileRefs, FILE_REFS_CONTENT_KEY } from '../FileRefs';

class ReplacedContent {
  body: string = '';
  msgtype: string = 'm.text';
}

function isReplaceEvent(e: Record<string, Object>): boolean {
  const content: Record<string, Object> | null = objOf(e['content']);
  if (content === null) {
    return false;
  }
  const relates: Record<string, Object> | null = objOf(content['m.relates_to']);
  return relates !== null && strOf(relates, 'rel_type', '') === 'm.replace';
}

// 工作流载荷判据（agentteams.workflow = 非空普通对象）
function isWorkflowPayload(v: Object | null): boolean {
  if (v === null || v === undefined) {
    return false;
  }
  if (Array.isArray(v)) {
    return false;
  }
  return typeof v === 'object';
}

// chunk → 消息数组：编辑聚合 + 回复聚合 + 表情回应聚合 + origin_server_ts 升序
export function parseChunk(chunk: Object[]): RoomMessage[] {
  // 第一遍：m.replace 事件建 target → 新内容 映射
  const replaceMap: Map<string, ReplacedContent> = new Map<string, ReplacedContent>();
  for (const item of chunk) {
    const e: Record<string, Object> = item as Record<string, Object>;
    const content: Record<string, Object> | null = objOf(e['content']);
    if (content === null) {
      continue;
    }
    const relates: Record<string, Object> | null = objOf(content['m.relates_to']);
    if (relates === null || strOf(relates, 'rel_type', '') !== 'm.replace') {
      continue;
    }
    const target: string = strOf(relates, 'event_id', '');
    const mrc: Record<string, Object> | null = objOf(relates['m.new_content']);
    if (target.length === 0 || mrc === null) {
      continue;
    }
    const rc: ReplacedContent = new ReplacedContent();
    rc.body = strOf(mrc, 'body', '').replace(/^\[edit\]\s*/, '');
    rc.msgtype = strOf(mrc, 'msgtype', 'm.text');
    replaceMap.set(target, rc);
  }

  // 第二遍：消息事件 → RoomMessage
  const msgs: RoomMessage[] = [];
  for (const item of chunk) {
    const e: Record<string, Object> = item as Record<string, Object>;
    if (strOf(e, 'type', '') !== 'm.room.message') {
      continue;
    }
    if (isReplaceEvent(e)) {
      continue;
    }
    const content: Record<string, Object> | null = objOf(e['content']);
    if (content === null) {
      continue;
    }
    const m: RoomMessage = emptyRoomMessage();
    m.eventId = strOf(e, 'event_id', '');
    m.sender = strOf(e, 'sender', '');
    m.ts = numOf(e, 'origin_server_ts', Date.now());
    const unsigned: Record<string, Object> | null = objOf(e['unsigned']);
    m.redacted = unsigned !== null && boolOf(unsigned, 'redacted_because', false);
    if (m.redacted) {
      m.body = '';
      m.msgtype = 'm.text';
    } else {
      const editedBy: ReplacedContent | undefined = replaceMap.get(m.eventId);
      if (editedBy !== undefined) {
        m.body = editedBy.body;
        m.msgtype = editedBy.msgtype;
        m.edited = true;
      } else {
        m.body = strOf(content, 'body', '');
        m.msgtype = strOf(content, 'msgtype', 'm.text');
        m.html = strOf(content, 'formatted_body', '');
      }
      m.url = strOf(content, 'url', '');
      const info: Record<string, Object> | null = objOf(content['info']);
      if (info !== null) {
        m.mimetype = strOf(info, 'mimetype', '');
        const sz: Object = info['size'];
        if (typeof sz === 'number') {
          m.size = sz as number;
        }
        m.filename = strOf(content, 'filename', strOf(info, 'filename', ''));
      }
      // 回复：m.relates_to（m.in_reply_to / m.thread 两种形态）
      const relates: Record<string, Object> | null = objOf(content['m.relates_to']);
      if (relates !== null) {
        const rt: string = strOf(relates, 'rel_type', '');
        if (rt === 'm.in_reply_to' || rt === 'm.thread') {
          const topId: Object = relates['event_id'];
          let replyEventId: string = '';
          if (typeof topId === 'string' && (topId as string).length > 0) {
            replyEventId = topId as string;
          } else if (typeof e['event_id'] === 'string') {
            replyEventId = e['event_id'] as string;
          }
          const inner: Record<string, Object> | null = objOf(relates['m.in_reply_to']);
          let fallback: string = '';
          if (inner !== null) {
            fallback = strOf(inner, 'fallback', '');
          } else {
            const innerRaw: Object = relates['m.in_reply_to'];
            if (typeof innerRaw === 'string') {
              fallback = innerRaw as string;
            }
          }
          const sm: RegExpMatchArray | null = fallback.match(/>\s*<(@[^>]+)>/);
          const replySender: string = sm !== null ? sm[1] : '';
          const quoted: string[] = [];
          const lines: string[] = fallback.split('\n');
          for (const line of lines) {
            if (line.startsWith('>')) {
              quoted.push(line.replace(/^>\s*/, ''));
            }
          }
          const quotedBody: string = quoted.join('\n').replace(/^<@[^>]+>\s*/, '').trim();
          if (replyEventId.length > 0) {
            const rep: RoomReply = { eventId: replyEventId, sender: replySender, body: quotedBody };
            m.reply = rep;
          }
        }
      }
      const wf: Object | null = content['agentteams.workflow'] === undefined ? null : content['agentteams.workflow'];
      if (isWorkflowPayload(wf)) {
        m.workflow = wf as Record<string, Object>;
      }
      // 团队共享文件引用（com.agentteams.file_refs；畸形条目在 parse 内丢弃）
      const refs: FileRef[] = parseFileRefs(objOf(content[FILE_REFS_CONTENT_KEY]));
      if (refs.length > 0) {
        m.fileRefs = refs;
      }
    }
    msgs.push(m);
  }

  // 第三遍：m.reaction → 计数聚合（rel_type m.annotation）
  for (const item of chunk) {
    const e: Record<string, Object> = item as Record<string, Object>;
    if (strOf(e, 'type', '') !== 'm.reaction') {
      continue;
    }
    const content: Record<string, Object> | null = objOf(e['content']);
    if (content === null) {
      continue;
    }
    const relates: Record<string, Object> | null = objOf(content['m.relates_to']);
    if (relates === null || strOf(relates, 'rel_type', '') !== 'm.annotation') {
      continue;
    }
    const target: string = strOf(relates, 'event_id', '');
    const key: string = strOf(relates, 'key', '');
    if (target.length === 0 || key.length === 0) {
      continue;
    }
    const hit: RoomMessage | undefined = msgs.find((x: RoomMessage): boolean => x.eventId === target);
    if (hit !== undefined) {
      const cur: Object = hit.reactions[key];
      hit.reactions[key] = (cur === undefined ? 0 : cur as number) + 1;
    }
  }

  // origin_server_ts 升序（稳定排序；同 ts 保持服务端 chunk 原序）
  msgs.sort((a: RoomMessage, b: RoomMessage): number => a.ts - b.ts);
  return msgs;
}

// state 事件字段：content 包装（CS API 标准形态）优先，缺失回退顶层
export function stateFieldOf(ev: Record<string, Object>, key: string): Object | undefined {
  const c: Record<string, Object> | null = objOf(ev['content']);
  if (c !== null) {
    return c[key];
  }
  return ev[key];
}

export function stateStrOf(ev: Record<string, Object>, key: string): string {
  const v: Object | undefined = stateFieldOf(ev, key);
  return typeof v === 'string' ? (v as string).trim() : '';
}

export function stateNumOf(ev: Record<string, Object>, key: string, fallback: number): number {
  const v: Object | undefined = stateFieldOf(ev, key);
  return typeof v === 'number' ? v as number : fallback;
}
