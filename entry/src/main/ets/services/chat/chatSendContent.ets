/*
 * 聊天数据层 · 发送内容构建（纯函数、
 * 无网络——原 sendRoomMessage/sendRoomMessageEdit/sendReaction/sendRoomFile
 * 内联的 content 构造逐条抽出，输入 → content 对象映射不变；AtChat.ets 用
 * 返回的 content 走 PUT/DELETE）。
 *
 * 覆盖：
 * - buildSendContent：m.text body + 团队共享文件引用（envelope 键透传）+
 *   提及（format/formatted_body + m.mentions.user_ids 去重）+ 线程根
 *   （m.thread rel_type）/ 引用回复（m.in_reply_to + fallback 前 200 字）
 * - buildEditContent：m.replace（[edit] body + m.new_content）
 * - buildReactionContent：m.annotation（rel_type + key）
 * - buildFileContent：m.file / m.image（info.mimetype/size + url/filename）
 */
import { RoomMessage, SendMention } from './chatModels';
import { buildMentionHtml } from './chatText';
import { FileRef, buildFileRefsContent } from '../FileRefs';

// 文本消息 content（与旧 sendRoomMessage 内联构造逐条等价）
export function buildSendContent(body: string, replyTo: RoomMessage | null,
  mentions: SendMention[], fileRefs: FileRef[], threadRoot: string): Record<string, Object> {
  const content: Record<string, Object> = {
    'msgtype': 'm.text',
    'body': body
  };
  // 团队共享文件引用并入 content（envelope 键，服务端透传；无引用=不并入）
  const refsEnv: Record<string, Object> | null = buildFileRefsContent(fileRefs);
  if (refsEnv !== null) {
    for (const k of Object.keys(refsEnv)) {
      content[k] = refsEnv[k];
    }
  }
  if (mentions.length > 0) {
    content['format'] = 'org.matrix.custom.html';
    content['formatted_body'] = buildMentionHtml(body, mentions);
    const user_ids: string[] = [];
    for (const m of mentions) {
      if (!user_ids.includes(m.mxid)) {
        user_ids.push(m.mxid);
      }
    }
    const mentionsObj: Record<string, Object> = { 'user_ids': user_ids };
    content['m.mentions'] = mentionsObj;
  }
  if (threadRoot.length > 0) {
    // 线程回复：m.thread rel_type（Agent 线程协议，agentteams-matrix-channel 同款，
    // 比 m.in_reply_to 更适合 Agent 场景）——优先于普通引用回复，与 Web 端 sendRoomMessage 同序
    const relates: Record<string, Object> = {
      'rel_type': 'm.thread',
      'event_id': threadRoot
    };
    content['m.relates_to'] = relates;
  } else if (replyTo !== null && replyTo.eventId.length > 0) {
    const senderPart: string = replyTo.sender.length > 0 ? replyTo.sender : '@unknown';
    const fb: string = `> <${senderPart}> ${body.slice(0, 200)}`;
    const inner: Record<string, Object> = {
      'event_id': replyTo.eventId,
      'fallback': fb
    };
    const relates: Record<string, Object> = {
      'm.in_reply_to': inner
    };
    content['m.relates_to'] = relates;
  }
  return content;
}

// 编辑 = m.replace（原事件保留，聚合显示编辑后内容 + 编辑标记）
export function buildEditContent(originalEventId: string, body: string): Record<string, Object> {
  const newContent: Record<string, Object> = {
    'msgtype': 'm.text',
    'body': body
  };
  const relates: Record<string, Object> = {
    'rel_type': 'm.replace',
    'event_id': originalEventId
  };
  const content: Record<string, Object> = {
    'msgtype': 'm.text',
    'body': `[edit] ${body}`,
    'm.new_content': newContent,
    'm.relates_to': relates
  };
  return content;
}

export function buildReactionContent(eventId: string, emoji: string): Record<string, Object> {
  const relates: Record<string, Object> = {
    'rel_type': 'm.annotation',
    'event_id': eventId,
    'key': emoji
  };
  const content: Record<string, Object> = {
    'm.relates_to': relates
  };
  return content;
}

// 文件 / 图片消息 content（上传后发 m.file / m.image）
export function buildFileContent(mxcUri: string, filename: string, msgtype: string,
  mimetype: string, size: number): Record<string, Object> {
  const info: Record<string, Object> = {
    'mimetype': mimetype.length > 0 ? mimetype : 'application/octet-stream',
    'size': size
  };
  const content: Record<string, Object> = {
    'msgtype': msgtype,
    'body': filename,
    'url': mxcUri,
    'filename': filename,
    'info': info
  };
  return content;
}
