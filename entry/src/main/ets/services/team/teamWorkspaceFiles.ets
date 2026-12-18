/*
 * 工作区文件（知识库）域 —— 1:1 移植 Web api/domains/workspaceFiles.ts（参照源只读）。
 *
 * 端点（controller worker_workspace_files.go；QwenPaw ≥ 2.1 才有，老控制器 404）：
 *   GET  /workers/{n}/workspace-files/tree?path=&cursor=&limit=        limit ≤ 500
 *   GET  /workers/{n}/workspace-files/file-content?path=&offset=&limit= limit ≤ 1 MiB
 *   GET  /workers/{n}/workspace-files/file-metadata?path=
 *   GET  /workers/{n}/workspace-files/file-download?path=              二进制流
 *   PUT  /workers/{n}/workspace-files/file-content?path=               body {"content"}
 *
 * 允许列表（validateKbPath）：仅 MEMORY.md / memory/** / digest/** 可达；
 * 路径 ≤ 4 段；点路径 / 绝对路径 / ".." 一律拒绝（上游 400 透传）。
 *
 * 版本门 / 降级（与 codingcli / tools 同型）：
 *   404 = 老控制器无该路由 / 越权隐藏 / 文件不存在 → 入口能力探测隐藏，
 *         文件操作层原样抛错由调用方区分（探测已门控）
 *   503 = 新控制器 kube 模式（仅 embedded 支持）→ 能力探测一并隐藏
 *   502 = worker 容器不可达（worker 未就绪）→ 面板层给可读提示
 *
 * 写（PUT）契约：
 *   - body 字段 content（string，非空，≤ 1 MiB，UTF-8 由上游校验）
 *   - 现有文件必须带 If-Match（读回的 ETag）；新建文件必须不带
 *     （controller 先探上游 file-metadata 判定，违例 400）
 *   - 409 = ETag 冲突（读后文件被改）→ 调用方提示重读
 *   - 403 = L2 无 workspaceFileAccess=readwrite / 团队 leader 只读
 *
 * 错误判别复用本仓口径：非 2xx 抛 AtRequestError('HTTP {code}')，
 * 调用方经 httpStatusOf 取状态码（teamFetch 同款）。
 *
 * 缓存：无（显式交互驱动新鲜度，按钮语义 = 立即生效，同 fetchWorkerTools）。
 */
import { http } from '@kit.NetworkKit';
import { AtConnection } from '../ConnectionStore';
import { doAtRequest, doAtRequestBinary, okOf, jsonOf, AtRequestError } from '../ConnectionService';
import { objOf, strOf, numOf, boolOf } from '../JsonUtil';
import { AT_CTRL } from './teamTypes';

// 目录/文件条目（Web WorkspaceFileEntry 同形；preview_kind 缺失 = 按文本处理）
export class WfEntry {
  // file | directory
  kind: string = 'file';
  name: string = '';
  path: string = '';
  // 上游 preview_kind：directory | image | pdf | csv | text | binary
  previewKind: string = '';
  size: number = 0;
  // size 字段在场（Web size?: number|null 同义；缺失不显大小）
  sizeSet: boolean = false;
}

// 根目录条目（本地合成，不发请求）：controller validateKbPath 拒绝空 path
// （"path is required (memory/ or digest/)"）与前导 "/"（"path must be a relative
// POSIX path"）——根即允许列表本身（MEMORY.md 单文件 + memory / digest 两目录），
// 按允许列表本地合成；进子目录才发 tree 请求（path 相对、无前导 "/"）。
// 顺序同 Web 面板注释（MEMORY.md / memory/ / digest/）；目录 path 不带尾 "/"
// （空段上游 400「path contains an invalid segment」）。
export function wfRootEntries(): WfEntry[] {
  const out: WfEntry[] = [];
  const md: WfEntry = new WfEntry();
  md.kind = 'file';
  md.name = 'MEMORY.md';
  md.path = 'MEMORY.md';
  md.previewKind = 'text';
  out.push(md);
  const mem: WfEntry = new WfEntry();
  mem.kind = 'directory';
  mem.name = 'memory';
  mem.path = 'memory';
  mem.previewKind = 'directory';
  out.push(mem);
  const dg: WfEntry = new WfEntry();
  dg.kind = 'directory';
  dg.name = 'digest';
  dg.path = 'digest';
  dg.previewKind = 'directory';
  out.push(dg);
  return out;
}

// tree 分页页（Web WorkspaceTreePage 同形）
export class WfTreePage {
  directory: string = '';
  entries: WfEntry[] = [];
  hasMore: boolean = false;
  nextCursor: string = '';
}

// 文本读结果（Web WorkspaceFileContent 同形；写回 If-Match 用 etag）
export class WfFileContent {
  content: string = '';
  etag: string = '';
  offset: number = 0;
  truncated: boolean = false;
}

// 写结果（Web WorkspaceFileWriteResult 同形；新 etag 接棒连续保存）
export class WfWriteResult {
  etag: string = '';
  path: string = '';
  size: number = 0;
}

function wfBase(name: string): string {
  return `${AT_CTRL}/workers/${encodeURIComponent(name)}/workspace-files`;
}

function parseWfEntry(rec: Record<string, Object>): WfEntry {
  const o: WfEntry = new WfEntry();
  o.kind = strOf(rec, 'kind', 'file');
  o.name = strOf(rec, 'name', '');
  o.path = strOf(rec, 'path', '');
  o.previewKind = strOf(rec, 'preview_kind', '');
  const sv: Object = rec['size'];
  if (typeof sv === 'number') {
    o.size = sv as number;
    o.sizeSet = true;
  }
  return o;
}

// GET tree（目录分页列表；limit 上限 500，超限由 controller 400）
export async function listWorkspaceFiles(conn: AtConnection, name: string, path: string,
  cursor: string, limit: number): Promise<WfTreePage> {
  let q: string = `path=${encodeURIComponent(path)}`;
  if (cursor.length > 0) {
    q += `&cursor=${encodeURIComponent(cursor)}`;
  }
  if (limit > 0) {
    q += `&limit=${Math.min(limit, 500)}`;
  }
  const resp: http.HttpResponse = await doAtRequest(`${wfBase(name)}/tree?${q}`, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const page: WfTreePage = new WfTreePage();
  page.directory = strOf(data, 'directory', '');
  const raw: Object = data['entries'];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const rec: Record<string, Object> | null = objOf(item);
      if (rec !== null) {
        page.entries.push(parseWfEntry(rec));
      }
    }
  }
  page.hasMore = boolOf(data, 'has_more', false);
  page.nextCursor = strOf(data, 'next_cursor', '');
  return page;
}

// GET file-content（文本读；limit 上限 1 MiB，offset ≥ 0）
export async function readWorkspaceFile(conn: AtConnection, name: string, path: string): Promise<WfFileContent> {
  const q: string = `path=${encodeURIComponent(path)}`;
  const resp: http.HttpResponse =
    await doAtRequest(`${wfBase(name)}/file-content?${q}`, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: WfFileContent = new WfFileContent();
  out.content = strOf(data, 'content', '');
  out.etag = strOf(data, 'etag', '');
  out.offset = numOf(data, 'offset', 0);
  out.truncated = boolOf(data, 'truncated', false);
  return out;
}

// PUT file-content（写文本）。If-Match 走 doAtRequest 自定义头参数
// （dialController baseHeaders 透传，Web requestJson 直连同语义）：
// 现有文件必传读回的 etag，新建文件传空串（不带，controller 校验，违例 400）
export async function writeWorkspaceFile(conn: AtConnection, name: string, path: string,
  content: string, ifMatch: string): Promise<WfWriteResult> {
  const q: string = `path=${encodeURIComponent(path)}`;
  const headers: Record<string, string> | null =
    ifMatch.length > 0 ? { 'If-Match': ifMatch } : null;
  const body: Record<string, Object> = {};
  body['content'] = content;
  const resp: http.HttpResponse = await doAtRequest(
    `${wfBase(name)}/file-content?${q}`, http.RequestMethod.PUT, JSON.stringify(body), conn, headers);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: WfWriteResult = new WfWriteResult();
  out.etag = strOf(data, 'etag', '');
  out.path = strOf(data, 'path', '');
  out.size = numOf(data, 'size', 0);
  return out;
}

// GET file-download（二进制/不可预览文件的下载）→ 字节流
// （面板层落盘 + picker 保存，先例 ArtifactsPage onFileDownload 同形）
export async function downloadWorkspaceFile(conn: AtConnection, name: string, path: string): Promise<Uint8Array> {
  const q: string = `path=${encodeURIComponent(path)}`;
  const resp: http.HttpResponse =
    await doAtRequestBinary(`${wfBase(name)}/file-download?${q}`, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const raw: Object = resp.result;
  if (typeof raw !== 'object' || raw === null) {
    return new Uint8Array(0);
  }
  return new Uint8Array(raw as ArrayBuffer);
}

// 能力探测（版本门，Web probeWorkspaceFilesSupported 同形）：
// file-metadata 子路由 + 5 段路径（上游允许列表最多 4 段）——校验在拨号
// worker 前执行：
//   - 新控制器（worker 存在 + qwenpaw + embedded）→ 400「path is too deep」
//     → 支持（400 = 路由存在且校验先于 dial）
//   - 老控制器（无路由）→ 404 → 不支持（隐藏入口）
//   - 新控制器 kube 模式 → 503 → 不支持（路由存在但模式不可用，一并隐藏）
//   - 越权（worker 不在调用者 scope）→ 404 → 隐藏（与详情页可见范围一致，
//     不产生错误提示）
// 200 不可能（防御：真返回 200 视为支持）；网络失败等异常 → 不支持
export async function probeWorkspaceFilesSupported(conn: AtConnection, name: string): Promise<boolean> {
  const path: string = `${wfBase(name)}/file-metadata?path=memory%2Fa%2Fb%2Fc%2Fd`;
  try {
    const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
    return resp.responseCode === 400 || okOf(resp);
  } catch (e) {
    void e;
    return false;
  }
}
