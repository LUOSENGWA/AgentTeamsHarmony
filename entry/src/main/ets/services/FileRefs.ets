/*
 * 聊天引用工作区文件（Web frontend/src/lib/file-refs.ts 语义逐字对齐）：
 * composer 以结构化引用把团队共享文件挂到出站 Matrix 消息的自定义
 * content 键 com.agentteams.file_refs（与 long_message 信封同款模式）；
 * 收信侧归一为 fileRefs 列表，收发双方渲染同一份引用 chip。纯函数无宿主依赖。
 * 前缀导航两个纯函数（computeRefPrefix / parentRefPrefix）同属 Web
 * FileRefPicker 语义，一并收口在此（选择器 UI 在 components/ChatFileRefPicker）。
 */

export interface FileRef {
  /** 引用文件显示名（basename）。 */
  name: string;
  /** 共享根相对键（teams/{team}/shared 之下）。 */
  key: string;
  /** 已知时的字节大小。 */
  size?: number;
}

export const FILE_REFS_CONTENT_KEY: string = 'com.agentteams.file_refs';

const MAX_REFS: number = 20;
const MAX_NAME_LENGTH: number = 256;

function parseSingleRef(value: Object | null): FileRef | null {
  if (value === null || typeof value !== 'object') {
    return null;
  }
  const candidate: Record<string, Object> = value as Record<string, Object>;
  const key: string = typeof candidate['key'] === 'string' ? candidate['key'] as string : '';
  if (key.length === 0) {
    return null;
  }
  let name: string = typeof candidate['name'] === 'string' ? candidate['name'] as string : '';
  if (name.length > 0) {
    name = name.slice(0, MAX_NAME_LENGTH);
  } else {
    const segs: string[] = key.split('/');
    name = segs.length > 0 ? segs[segs.length - 1] : '';
    if (name.length === 0) {
      name = key.slice(0, MAX_NAME_LENGTH);
    }
  }
  const ref: FileRef = { name: name, key: key };
  const size: Object = candidate['size'];
  if (typeof size === 'number' && isFinite(size)) {
    ref.size = size;
  }
  return ref;
}

/**
 * 解析 com.agentteams.file_refs content 值。兼容信封 {refs:[...]} 与
 * 裸数组（前向兼容），丢弃畸形条目（key 必须非空 string；name 缺省取
 * key 末段；size 仅有限 number），截断数量（恶意事件不可撑爆渲染）。
 */
export function parseFileRefs(value: Object | null): FileRef[] {
  let arr: Object[] = [];
  if (value !== null && Array.isArray(value)) {
    arr = value as Object[];
  } else if (value !== null && typeof value === 'object') {
    const envelope: Record<string, Object> = value as Record<string, Object>;
    const refsVal: Object = envelope['refs'];
    if (Array.isArray(refsVal)) {
      arr = refsVal as Object[];
    }
  }
  const refs: FileRef[] = [];
  for (const entry of arr) {
    const ref: FileRef | null = parseSingleRef(entry);
    if (ref !== null) {
      refs.push(ref);
    }
    if (refs.length >= MAX_REFS) {
      break;
    }
  }
  return refs;
}

/** 出站构造：refs 非空 → { [FILE_REFS_CONTENT_KEY]: {refs} }；空 → null（调用方不并入）。 */
export function buildFileRefsContent(refs: FileRef[] | null): Record<string, Object> | null {
  if (refs === null || refs.length === 0) {
    return null;
  }
  const clean: FileRef[] = [];
  for (const r of refs) {
    if (clean.length >= MAX_REFS) {
      break;
    }
    const out: FileRef = { name: r.name, key: r.key };
    if (r.size !== undefined && isFinite(r.size)) {
      out.size = r.size;
    }
    clean.push(out);
  }
  if (clean.length === 0) {
    return null;
  }
  const env: Record<string, Object> = {};
  env['refs'] = clean;
  const content: Record<string, Object> = {};
  content[FILE_REFS_CONTENT_KEY] = env;
  return content;
}

// 团队房间判据（Web RoomChat 同款）：房间名 "Team: <name>" → 团队名；否则空串
export function teamNameOfRoomName(roomName: string): string {
  const prefix: string = 'Team:';
  if (!roomName.startsWith(prefix)) {
    return '';
  }
  return roomName.slice(prefix.length).trim();
}

/** 进入目录时的下一 prefix（键为相对当前 prefix，拼接而非替换；非法段回原值）。 */
export function computeRefPrefix(current: string, relativeKey: string): string {
  const cleanRel: string = relativeKey.endsWith('/') ? relativeKey.slice(0, -1) : relativeKey;
  if (cleanRel.length === 0 || cleanRel.includes('//')) {
    return current;
  }
  return current.length > 0 ? `${current}${cleanRel}/` : `${cleanRel}/`;
}

/** 上级目录 prefix（根为 ''）。 */
export function parentRefPrefix(current: string): string {
  const trimmed: string = current.endsWith('/') ? current.slice(0, -1) : current;
  const parts: string[] = trimmed.split('/');
  parts.pop();
  return parts.length > 0 ? `${parts.join('/')}/` : '';
}

/** 字节大小显示（Web FileRefPicker fmtSize 同款）。 */
export function fmtFileSize(n: number): string {
  return n < 1024 * 1024
    ? `${Math.max(1, Math.round(n / 1024))} KB`
    : `${(n / 1024 / 1024).toFixed(1)} MB`;
}
