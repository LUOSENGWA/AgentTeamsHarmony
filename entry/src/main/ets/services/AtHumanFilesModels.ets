/*
 * 个人文件域（Human Files）—— 领域模型 + 纯函数（无网络、无 UI）。
 *
 * 对齐 Web 插件 domains/humanFiles.ts 的数据形态：
 *   列表条目双形态——老控制器一层列表 {name,type,size?,updatedAt?}；
 *   #1518 query 端点 {path("files/" 前缀),size,etag,updatedAt} + nextKey 游标。
 * 统一归一化为 HfEntry（rel = 相对文件根全路径，供 API 调用 / 行键 / 钻取用）。
 *
 * 本文件只放可离线验证的纯逻辑（类型 / 归一化 / 排序 / 格式化 / 文本判定 /
 * 树节点），网络 I/O 在 AtHumanFiles.ets，渲染在 components/humanfiles/*。
 */

import { objOf, strOf, numOf, boolOf, arrOf } from './JsonUtil';

// ---------- 统一错误（UI 按 status/code 分支显示文案） ----------

export class HfError extends Error {
  // HTTP 状态码（0 = 非 HTTP / 传输层错误）
  status: number;
  // 响应体错误码（size_exceeded / quota_exceeded / object_missing / checksum_mismatch / ''）
  code: string;

  constructor(status: number, message: string, code: string) {
    super(message);
    this.name = 'HfError';
    this.status = status;
    this.code = code;
  }
}

// ---------- 目录条目（双形态归一化） ----------

export class HfEntry {
  // 显示名（path 末段 / name）
  name: string;
  // 相对文件根全路径（旧形态 = 目录内名拼当前目录；新形态 = 剥 files/ 前缀）
  rel: string;
  isDir: boolean;
  // 仅 file 有；目录 / 未知 = 0
  size: number;
  // '' = 未知
  updatedAt: string;
  // '' = 未知（#1518 文件条目恒有；若-Match 用）
  etag: string;

  constructor(name: string, rel: string, isDir: boolean, size: number, updatedAt: string, etag: string) {
    this.name = name;
    this.rel = rel;
    this.isDir = isDir;
    this.size = size;
    this.updatedAt = updatedAt;
    this.etag = etag;
  }
}

// ---------- 列目录结果 ----------

export class HfListResult {
  entries: HfEntry[];
  // '' = 非分页 / 到底；string = 还有下一页（下页 cursor）
  nextKey: string;
  // true = 响应携带 #1518 形态字段（nextKey 键或条目带 path）
  paginated: boolean;

  constructor(entries: HfEntry[], nextKey: string, paginated: boolean) {
    this.entries = entries;
    this.nextKey = nextKey;
    this.paginated = paginated;
  }
}

// 列目录扩展参数（recursive / limit / cursor；全缺 = 老形态尾斜杠端点）
export class HfListOpts {
  recursive: boolean = false;
  limit: number = 0;
  cursor: string = '';
}

// ---------- 回收站条目 ----------

export class HfTrashEntry {
  id: string;
  // 原始路径（files/ 前缀；展示时剥离）
  path: string;
  size: number;
  deletedAt: string;
  caller: string;
  role: string;

  constructor(id: string, path: string, size: number, deletedAt: string, caller: string, role: string) {
    this.id = id;
    this.path = path;
    this.size = size;
    this.deletedAt = deletedAt;
    this.caller = caller;
    this.role = role;
  }

  // 展示用相对路径（剥 files/ 前缀）
  displayPath(): string {
    return this.path.startsWith('files/') ? this.path.slice(6) : this.path;
  }
}

// ---------- 配额（quotaBytes = null 无限制） ----------

export class HfQuota {
  usedBytes: number;
  // null = 无限制
  quotaBytes: number | null;
  quotaFiles: number | null;

  constructor(usedBytes: number, quotaBytes: number | null, quotaFiles: number | null) {
    this.usedBytes = usedBytes;
    this.quotaBytes = quotaBytes;
    this.quotaFiles = quotaFiles;
  }

  get unlimited(): boolean {
    return this.quotaBytes === null;
  }
}

// ---------- 预签名上传票 ----------

export class HfPresignTicket {
  method: string; // 'PUT' | 'POST'
  url: string;
  fields: Record<string, string>;
  // '' = 无过期信息（乐观，commit 兜底）
  expiresAt: string;
  // 0 = 无上限
  maxBytes: number;

  constructor(method: string, url: string, fields: Record<string, string>,
    expiresAt: string, maxBytes: number) {
    this.method = method;
    this.url = url;
    this.fields = fields;
    this.expiresAt = expiresAt;
    this.maxBytes = maxBytes;
  }
}

export class HfWriteResult {
  path: string;
  size: number;
  etag: string;

  constructor(path: string, size: number, etag: string) {
    this.path = path;
    this.size = size;
    this.etag = etag;
  }
}

// ---------- 上传队列项（页面持有队列；状态由页面编排驱动） ----------

// 状态机：waiting → uploading → success / failed / cancelled
export class HfUploadItem {
  id: number;
  // 显示名（用户所选原文件名）
  name: string;
  // 0 = 未读取（读取后回填）
  size: number;
  status: string;
  // 失败原因（服务端 message 直显；空 = 无）
  errorText: string;
  // 沙箱临时文件路径（成功 / 清除时删除；失败保留供重试）
  localPath: string;
  // 目标相对路径（当前目录 + '/' + 文件名）
  remotePath: string;
  // 取消标记（编排用，不参与展示）
  cancelled: boolean = false;

  constructor(id: number, name: string, localPath: string, remotePath: string, size: number) {
    this.id = id;
    this.name = name;
    this.localPath = localPath;
    this.remotePath = remotePath;
    this.size = size;
    this.status = 'waiting';
    this.errorText = '';
  }
}

// ---------- 视图记忆（排序 / 上次目录） ----------

export class HfViewState {
  sortKey: string = 'name'; // 'name' | 'size' | 'time'
  asc: boolean = true;
  lastDir: string = '';

  toJSON(): string {
    const o: Record<string, Object> = {};
    o['sortKey'] = this.sortKey;
    o['asc'] = this.asc;
    o['lastDir'] = this.lastDir;
    return JSON.stringify(o);
  }

  static fromJSON(raw: string): HfViewState {
    const vs: HfViewState = new HfViewState();
    try {
      const p: Object = JSON.parse(raw);
      const j: Record<string, Object> | null =
        typeof p === 'object' && p !== null && !Array.isArray(p) ? p as Record<string, Object> : null;
      if (j !== null) {
        vs.sortKey = strOf(j, 'sortKey', 'name');
        vs.asc = boolOf(j, 'asc', true);
        vs.lastDir = strOf(j, 'lastDir', '');
      }
    } catch (e) {
      // 解析失败 → 默认视图
    }
    return vs;
  }
}

// ---------- 目录树扁平行（懒加载：仅已展开且已加载的目录参与遍历） ----------

export class HfTreeRow {
  // 目录相对路径（'' = 根）
  key: string;
  // 显示名（'' = 根，UI 侧给「根目录」占位）
  name: string;
  depth: number;
  isRoot: boolean;
  // true = 已加载且无子目录（chevron 置灰不响应）
  knownEmpty: boolean;

  constructor(key: string, name: string, depth: number, isRoot: boolean, knownEmpty: boolean) {
    this.key = key;
    this.name = name;
    this.depth = depth;
    this.isRoot = isRoot;
    this.knownEmpty = knownEmpty;
  }
}

// 路径末段（目录显示名）
export function hfBaseName(p: string): string {
  const segs: string[] = p.split('/').filter((s: string): boolean => s.length > 0);
  return segs.length > 0 ? segs[segs.length - 1] : '';
}

// 树行计算（纯函数）：按展开态遍历已加载目录，产出渲染行（含根行）。
// cache = 目录相对路径 → 已加载条目；expanded = 已展开目录路径（'' = 根）。
export function hfComputeTreeRows(cache: Map<string, HfEntry[]>, expanded: string[]): HfTreeRow[] {
  const rows: HfTreeRow[] = [];
  hfWalkTreeRows('', 0, true, cache, expanded, rows);
  return rows;
}

function hfWalkTreeRows(key: string, depth: number, isRoot: boolean, cache: Map<string, HfEntry[]>,
  expanded: string[], rows: HfTreeRow[]): void {
  const entries: HfEntry[] | undefined = cache.get(key);
  const dirs: HfEntry[] = [];
  if (entries !== undefined) {
    for (const e of entries) {
      if (e.isDir) {
        dirs.push(e);
      }
    }
  }
  const knownEmpty: boolean = entries !== undefined && dirs.length === 0;
  rows.push(new HfTreeRow(key, isRoot ? '' : hfBaseName(key), depth, isRoot, knownEmpty));
  if (expanded.indexOf(key) >= 0) {
    for (const e of dirs) {
      hfWalkTreeRows(e.rel, depth + 1, false, cache, expanded, rows);
    }
  }
}

// ---------- 列表归一化（双形态 → HfEntry[]） ----------

// #1518 形态判别：nextKey 键存在（即使 null）或任一 entry 带 path 字符串
export function hfIsPaginatedShape(payload: Record<string, Object>): boolean {
  if (Object.keys(payload).indexOf('nextKey') >= 0) {
    return true;
  }
  const raw: Object[] = arrOf(payload, 'entries');
  for (const r of raw) {
    const ro: Record<string, Object> | null = objOf(r);
    if (ro !== null && typeof ro['path'] === 'string') {
      return true;
    }
  }
  return false;
}

// 单条归一化。dir = 请求的目录（旧形态拼 rel 用）。
function hfNormalizeEntry(ro: Record<string, Object>, dir: string): HfEntry {
  const nameF: string = strOf(ro, 'name', '');
  const typeF: string = strOf(ro, 'type', '');
  const pathF: string = strOf(ro, 'path', '');
  const updatedAtF: string = strOf(ro, 'updatedAt', '');
  const etagF: string = strOf(ro, 'etag', '');
  const hasSize: boolean = typeof ro['size'] === 'number';
  const hasEtag: boolean = typeof ro['etag'] === 'string' && (ro['etag'] as string).length > 0;

  if (pathF.length > 0) {
    // 新形态：path 带 files/ 前缀 = 相对存储根全路径
    const stripped: string = pathF.startsWith('files/') ? pathF.slice(6) : pathF;
    const rel: string = stripped;
    const segs: string[] = stripped.split('/');
    const last: string = segs.length > 0 ? segs[segs.length - 1] : '';
    const name: string = last.length > 0 ? last : (nameF.length > 0 ? nameF : pathF);
    // 目录推断：type=directory / path 以 / 结尾 / size 与 etag 均缺省
    const isDir: boolean = typeF === 'directory' || pathF.endsWith('/') || (!hasSize && !hasEtag);
    const size: number = (!isDir && hasSize) ? numOf(ro, 'size', 0) : 0;
    return new HfEntry(name, rel, isDir, size, updatedAtF, etagF);
  }
  // 旧形态：name = 目录内条目名，rel = 当前目录 + '/' + name
  const rel: string = dir.length > 0 ? `${dir}/${nameF}` : nameF;
  const isDir: boolean = typeF === 'directory';
  const size: number = (!isDir && hasSize) ? numOf(ro, 'size', 0) : 0;
  return new HfEntry(nameF, rel, isDir, size, updatedAtF, etagF);
}

// 列表响应归一化（双形态 → HfListResult）
export function hfParseListPayload(payload: Record<string, Object>, requestedDir: string): HfListResult {
  const raw: Object[] = arrOf(payload, 'entries');
  const paginated: boolean = hfIsPaginatedShape(payload);
  const entries: HfEntry[] = [];
  for (const r of raw) {
    const ro: Record<string, Object> | null = objOf(r);
    if (ro !== null) {
      entries.push(hfNormalizeEntry(ro, requestedDir));
    }
  }
  let nextKey: string = '';
  if (paginated) {
    const nk: Object = payload['nextKey'];
    nextKey = typeof nk === 'string' ? nk as string : '';
  }
  return new HfListResult(entries, nextKey, paginated);
}

// ---------- 排序（目录恒在前；键 = name / size / time；同键按名兜底） ----------

function hfCollate(x: string, y: string): number {
  return x.localeCompare(y, undefined, { numeric: true });
}

function hfTsOf(iso: string): number {
  if (iso.length === 0) {
    return 0;
  }
  const t: number = Date.parse(iso);
  return isNaN(t) ? 0 : t;
}

export function hfSortEntries(entries: HfEntry[], sortKey: string, asc: boolean): HfEntry[] {
  const arr: HfEntry[] = entries.slice();
  arr.sort((a: HfEntry, b: HfEntry): number => {
    if (a.isDir !== b.isDir) {
      return a.isDir ? -1 : 1;
    }
    let r: number = 0;
    if (sortKey === 'size') {
      r = a.size - b.size;
    } else if (sortKey === 'time') {
      // 无时间戳的排最后（同组内）
      const ta: number = hfTsOf(a.updatedAt);
      const tb: number = hfTsOf(b.updatedAt);
      if (ta === 0 && tb === 0) {
        r = 0;
      } else if (ta === 0) {
        r = 1;
      } else if (tb === 0) {
        r = -1;
      } else {
        r = ta - tb;
      }
    } else {
      r = hfCollate(a.name, b.name);
    }
    if (r === 0) {
      r = hfCollate(a.name, b.name);
    }
    return asc ? r : -r;
  });
  return arr;
}

// ---------- 格式化（纯展示） ----------

const HF_BYTE_UNITS: string[] = ['B', 'KB', 'MB', 'GB', 'TB'];

// 二进制 1024 基、1 位小数
export function hfFmtBytes(n: number): string {
  if (n <= 0) {
    return '0 B';
  }
  let v: number = n;
  let i: number = 0;
  while (v >= 1024 && i < HF_BYTE_UNITS.length - 1) {
    v = v / 1024;
    i += 1;
  }
  if (i === 0) {
    return `${Math.round(v)} B`;
  }
  return `${v.toFixed(1)} ${HF_BYTE_UNITS[i]}`;
}

const p2: (x: number) => string = (x: number): string => (x < 10 ? `0${x}` : `${x}`);

// YYYY-MM-DD HH:mm（本地时区）；解析失败回原始串
export function hfFmtTs(iso: string): string {
  if (iso.length === 0) {
    return '';
  }
  const t: number = Date.parse(iso);
  if (isNaN(t)) {
    return iso;
  }
  const d: Date = new Date(t);
  return `${d.getFullYear()}-${p2(d.getMonth() + 1)}-${p2(d.getDate())} ${p2(d.getHours())}:${p2(d.getMinutes())}`;
}

// ---------- 文本判定（在线编辑可用性） ----------

// 可编辑后缀白名单（与插件 textEdit 同口径）
export const HF_EDITABLE_EXT: string[] =
  ['md', 'markdown', 'txt', 'json', 'yaml', 'yml', 'csv', 'log', 'tsv', 'xml', 'sql', 'ini', 'conf', 'toml'];

export function hfExtOf(name: string): string {
  const i: number = name.lastIndexOf('.');
  return i >= 0 ? name.slice(i + 1).toLowerCase() : '';
}

export function hfIsEditableExt(name: string): boolean {
  return HF_EDITABLE_EXT.indexOf(hfExtOf(name)) >= 0;
}

// 前 8KB 无 NUL = 疑似文本
export function hfLooksLikeText(bytes: Uint8Array): boolean {
  const n: number = Math.min(bytes.length, 8192);
  for (let i = 0; i < n; i++) {
    if (bytes[i] === 0) {
      return false;
    }
  }
  return true;
}

// 后缀白名单命中（字节不可用时只按后缀）；bytes 非空则叠加 NUL 判定
export function hfIsTextFile(name: string, bytes: Uint8Array | null): boolean {
  if (!hfIsEditableExt(name)) {
    return false;
  }
  if (bytes === null) {
    return true;
  }
  return hfLooksLikeText(bytes);
}

// ---------- 路径工具 ----------

// 相对文件路径 → URL 路径（逐段 percent-encode、保留 /、去首尾斜杠）
export function hfEncPath(p: string, quoteFn: (s: string, safe: string) => string): string {
  const clean: string = p.replace(/^\/+/, '').replace(/\/+$/, '');
  if (clean.length === 0) {
    return '';
  }
  const parts: string[] = clean.split('/').filter((s: string): boolean => s.length > 0);
  const enc: string[] = [];
  for (const seg of parts) {
    enc.push(quoteFn(seg, ''));
  }
  return enc.join('/');
}

// 回收站展示路径（剥 files/ 前缀）
export function hfNormTrashPath(p: string): string {
  return p.startsWith('files/') ? p.slice(6) : p;
}

// ---------- 名称 / 路径校验（重命名 / 移动目标；纯函数） ----------

// 合法路径段：非空、非 . / ..、不含 /（其余字符交给服务端编码语义）
function hfValidSeg(s: string): boolean {
  if (s.length === 0 || s === '.' || s === '..') {
    return false;
  }
  return s.indexOf('/') < 0;
}

// 重命名（单段名）。返回 '' = 合法，否则 = 非法原因码（UI 映射文案）。
export function hfValidateName(name: string): string {
  const n: string = name.trim();
  if (n.length === 0) {
    return 'empty';
  }
  return hfValidSeg(n) ? '' : 'char';
}

// 移动目标目录（多段路径）。返回 '' = 合法，否则 = 非法原因码。
export function hfValidateDestDir(dir: string): string {
  const d: string = dir.trim().replace(/^\/+/, '').replace(/\/+$/, '');
  if (d.length === 0) {
    return 'empty';
  }
  const segs: string[] = d.split('/');
  for (const s of segs) {
    if (!hfValidSeg(s)) {
      return 'char';
    }
  }
  return '';
}

// 父目录（rel 的目录部分；根下 = ''）
export function hfParentDir(rel: string): string {
  const i: number = rel.lastIndexOf('/');
  return i > 0 ? rel.slice(0, i) : '';
}

// 相对路径末段名
export function hfRelBase(rel: string): string {
  const i: number = rel.lastIndexOf('/');
  return i >= 0 ? rel.slice(i + 1) : rel;
}

// ---------- 配额（十进制 1000 基格式化 + 输入解析） ----------

// 十进制 1000 基（配额口径，区别于列表的 1024 基）、1 位小数
export function hfFmtBytes1000(n: number): string {
  if (n <= 0) {
    return '0 B';
  }
  let v: number = n;
  let i: number = 0;
  while (v >= 1000 && i < HF_BYTE_UNITS.length - 1) {
    v = v / 1000;
    i += 1;
  }
  if (i === 0) {
    return `${Math.round(v)} B`;
  }
  return `${v.toFixed(1)} ${HF_BYTE_UNITS[i]}`;
}

// 配额输入解析结果（ok=false = 格式不合法；bytes null = 无限制）
export class HfQuotaParse {
  ok: boolean;
  bytes: number | null;

  constructor(ok: boolean, bytes: number | null) {
    this.ok = ok;
    this.bytes = bytes;
  }
}

// 「5 GB / 512 MB / 1024 / 空」→ 字节数（空 = 无限制）；十进制单位
export function hfParseQuotaInput(raw: string): HfQuotaParse {
  const s: string = raw.trim().toUpperCase();
  if (s.length === 0) {
    return new HfQuotaParse(true, null);
  }
  const units: string[] = ['TB', 'GB', 'MB', 'KB'];
  let unit: string = '';
  let numPart: string = s;
  for (const u of units) {
    if (s.endsWith(u)) {
      unit = u;
      numPart = s.slice(0, s.length - u.length).trim();
      break;
    }
  }
  if (numPart.length === 0 || !/^\d+(\.\d+)?$/.test(numPart)) {
    return new HfQuotaParse(false, null);
  }
  const num: number = parseFloat(numPart);
  if (isNaN(num) || num < 0) {
    return new HfQuotaParse(false, null);
  }
  const mult: number = unit === 'KB' ? 1e3 : unit === 'MB' ? 1e6 : unit === 'GB' ? 1e9 : unit === 'TB' ? 1e12 : 1;
  return new HfQuotaParse(true, Math.round(num * mult));
}

// ---------- 回收站（纯函数：客户端搜索 / 排序） ----------

// 搜索（名称或原路径，大小写不敏感）
export function hfFilterTrash(entries: HfTrashEntry[], query: string): HfTrashEntry[] {
  const q: string = query.trim().toLowerCase();
  if (q.length === 0) {
    return entries.slice();
  }
  const out: HfTrashEntry[] = [];
  for (const e of entries) {
    const dp: string = e.displayPath().toLowerCase();
    if (dp.indexOf(q) >= 0 || hfRelBase(dp).toLowerCase().indexOf(q) >= 0) {
      out.push(e);
    }
  }
  return out;
}

// 排序：'time'（删除时间，默认）/ 'name' / 'size；同键按名兜底
export function hfSortTrash(entries: HfTrashEntry[], sortKey: string, asc: boolean): HfTrashEntry[] {
  const arr: HfTrashEntry[] = entries.slice();
  arr.sort((a: HfTrashEntry, b: HfTrashEntry): number => {
    let r: number = 0;
    if (sortKey === 'size') {
      r = a.size - b.size;
    } else if (sortKey === 'name') {
      r = hfCollate(hfRelBase(a.displayPath()), hfRelBase(b.displayPath()));
    } else {
      const ta: number = hfTsOf(a.deletedAt);
      const tb: number = hfTsOf(b.deletedAt);
      if (ta === 0 && tb === 0) {
        r = 0;
      } else if (ta === 0) {
        r = 1;
      } else if (tb === 0) {
        r = -1;
      } else {
        r = ta - tb;
      }
    }
    if (r === 0) {
      r = hfCollate(hfRelBase(a.displayPath()), hfRelBase(b.displayPath()));
    }
    return asc ? r : -r;
  });
  return arr;
}
