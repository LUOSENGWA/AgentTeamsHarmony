/*
 * 本地插件 · 知识库域 · 工作区探测与 #1208/批量读兜底
 * 工作区路径探测（30min 缓存）+ Docker 可用性（30s 缓存）+ workspace-files 兜底族 +
 * K1 单次 exec 分帧批量读（GZB1 gzip+base64 信封）。
 */
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { zlib } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { AtConnection } from '../../ConnectionStore';
import {
  DialResult,
  TIER_MID_MS,
  getCoreContext,
  headersForUrl,
  httpOnce,
  quote,
  utf8FromBytes
} from '../AtLocalCore';
import { boolOf, numOf, objOf, strOf } from '../../JsonUtil';
import {
  BATCH_READ_SCRIPT,
  CAT_ORDER,
  DOCKER_OK_TTL_MS,
  KB_WSF_MAX_DEPTH,
  KB_WSF_MAX_FILES,
  KB_WSF_MAX_READ,
  TEXT_OK,
  WS_CACHE_TTL_MS,
  BatchResult,
  DockerOkSlot,
  DockerResult,
  KbHttpError,
  TakeBytesResult,
  WsSlot,
  WsfReadResult
} from './kbTypes';
import { cloneRec, endsWithAny, kbContainerName, kbIsSensitive, rsplitLast, strCmp } from './kbUtil';
import { kbDocker, kbExecFull } from './kbCtl';
import { t, tf } from '../../I18n';

let wsCache: Record<string, WsSlot> = {};
let dockerOkCache: Record<string, DockerOkSlot> = {};
// 账号/连接代际号：resetWsfCaches 递增；旧代际在途探测不得回写缓存
let wsfGen: number = 0;

// 账号切换/登出：清工作区路径探测缓存 + Docker 可用性缓存（均按账号可见容器探出）
export function resetWsfCaches(): void {
  wsfGen++;
  wsCache = {};
  dockerOkCache = {};
}

// ---------- 工作区探测 / 可用性 ----------

// _kb_workspace 移植：容器 inspect + 候选路径并行 HEAD 探测（30min 缓存）
export async function kbWorkspace(conn: AtConnection, token: string, base: string, agent: string): Promise<string> {
  const gen: number = wsfGen;
  const now: number = Date.now();
  const hit: WsSlot | undefined = wsCache[agent];
  if (hit !== undefined && now - hit.ts < WS_CACHE_TTL_MS) {
    return hit.ws;
  }
  const container: string = kbContainerName(agent);
  const probe: DockerResult = await kbDocker(conn, token, base, `/containers/${container}/json`, false, 40000);
  if (probe.st === 404) {
    throw new KbHttpError(404, tf($r('app.string.at_kbwsf_container_missing'), container));
  }
  const home: string = `/root/agentteams-fs/agents/${agent}`;
  let candidates: string[];
  if (agent === 'manager') {
    candidates = [
      '/root/manager-workspace/.qwenpaw/workspaces/default',
      `${home}/.qwenpaw/workspaces/default`,
      `${home}/.copaw/workspaces/default`,
      home
    ];
  } else {
    candidates = [
      `${home}/.qwenpaw/workspaces/default`,
      `${home}/.copaw/workspaces/default`,
      home
    ];
  }
  const results: number[] = await Promise.all(candidates.map(async (cand: string): Promise<number> => {
    try {
      const r: DockerResult = await kbDocker(conn, token, base,
        `/containers/${container}/archive?path=${quote(cand, '/')}`, true, 40000);
      return r.st;
    } catch (e) {
      return 0;
    }
  }));
  for (let i = 0; i < candidates.length; i++) {
    if (results[i] === 200 || results[i] === 304) {
      if (gen === wsfGen) {
        wsCache[agent] = { ws: candidates[i], ts: now };
      }
      return candidates[i];
    }
  }
  // ArkTS 禁 delete：重建剔键
  const wsNext: Record<string, WsSlot> = {};
  for (const k of Object.keys(wsCache)) {
    if (k !== agent) {
      wsNext[k] = wsCache[k];
    }
  }
  wsCache = wsNext;
  throw new KbHttpError(404, t($r('app.string.at_kbwsf_workspace_missing')));
}

// _kb_docker_available 移植：L2 403 / Docker 挂 502 → 30s 内不重复探
export async function kbDockerAvailable(conn: AtConnection, token: string, base: string,
  container: string): Promise<boolean> {
  const gen: number = wsfGen;
  const now: number = Date.now();
  const cached: DockerOkSlot | undefined = dockerOkCache[container];
  if (cached !== undefined && now - cached.ts < DOCKER_OK_TTL_MS) {
    return cached.ok;
  }
  let ok: boolean = false;
  try {
    const r: DockerResult = await kbDocker(conn, token, base, `/containers/${container}/json`, false, 15000);
    ok = r.st !== 401 && r.st !== 403;
  } catch (e) {
    ok = false;
  }
  if (gen === wsfGen) {
    dockerOkCache[container] = { ok: ok, ts: now };
  }
  return ok;
}

// ---------- #1208 workspace-files 兜底数据面 ----------

interface WsfGetResult {
  st: number;
  json: Record<string, Object> | null;
}

async function wsfGet(conn: AtConnection, token: string, base: string, agent: string,
  sub: string, params: Record<string, string> | null): Promise<WsfGetResult> {
  let url: string = `${base}/api/v1/workers/${agent}/workspace-files/${sub}`;
  if (params !== null) {
    const qs: string[] = [];
    for (const k of Object.keys(params)) {
      qs.push(`${k}=${quote(params[k], '')}`);
    }
    if (qs.length > 0) {
      url += `?${qs.join('&')}`;
    }
  }
  const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
  const ah: Record<string, string> = headersForUrl(base, conn);
  for (const k of Object.keys(ah)) {
    h[k] = ah[k];
  }
  const r: DialResult = await httpOnce({
    url: url,
    method: http.RequestMethod.GET,
    body: null,
    rawBody: null,
    contentType: null,
    headers: h,
    // 插件 httpx 单一 ctl 超时同时覆盖建连与读取（超时映射规则：connectMs = readMs）
    // 超时分级：列表/扫描类中档（原 30s 统一超时降档；轮询端点只降不升）
    connectMs: TIER_MID_MS,
    readMs: TIER_MID_MS,
    binary: false
  });
  let json: Record<string, Object> | null = null;
  try {
    const p: Object = JSON.parse(r.text);
    if (typeof p === 'object' && p !== null && !Array.isArray(p)) {
      json = p as Record<string, Object>;
    }
  } catch (e) {
    json = null;
  }
  return { st: r.code, json: json };
}

// ISO modified_at → epoch 秒（解析失败 → 0）
function wsfMtime(iso: string): number {
  if (iso.length === 0) {
    return 0;
  }
  const t: number = Date.parse(iso.replace('Z', '+00:00'));
  return isNaN(t) ? 0 : Math.floor(t / 1000);
}

// _wsf_tree_files 移植：递归列 root_dir（带界 depth≤2 / ≤300 文件）
async function wsfTreeFiles(conn: AtConnection, token: string, base: string, agent: string,
  dirPath: string, depth: number, out: Record<string, Object>[]): Promise<void> {
  if (depth > KB_WSF_MAX_DEPTH || out.length >= KB_WSF_MAX_FILES) {
    return;
  }
  let cursor: string = '';
  while (true) {
    const params: Record<string, string> = { 'path': dirPath, 'limit': '200' };
    if (cursor.length > 0) {
      params['cursor'] = cursor;
    }
    const r: WsfGetResult = await wsfGet(conn, token, base, agent, 'tree', params);
    if (r.st !== 200 || r.json === null) {
      return;
    }
    const entriesRaw: Object = r.json['entries'];
    const entries: Object[] = Array.isArray(entriesRaw) ? entriesRaw as Object[] : [];
    for (const eo of entries) {
      if (out.length >= KB_WSF_MAX_FILES) {
        return;
      }
      const e: Record<string, Object> | null = objOf(eo);
      if (e === null) {
        continue;
      }
      const kind: string = strOf(e, 'kind', '');
      const p: string = strOf(e, 'path', '');
      const name: string = strOf(e, 'name', p.length > 0 ? rsplitLast(p) : '');
      if (p.length === 0 || kbIsSensitive(name, p)) {
        continue;
      }
      if (kind === 'directory') {
        if (depth < KB_WSF_MAX_DEPTH) {
          await wsfTreeFiles(conn, token, base, agent, p, depth + 1, out);
        }
      } else {
        const item: Record<string, Object> = {
          'path': p,
          'name': name,
          'size': numOf(e, 'size', 0),
          'mtime': wsfMtime(strOf(e, 'modified_at', ''))
        };
        out.push(item);
      }
    }
    if (boolOf(r.json, 'has_more', false) && strOf(r.json, 'next_cursor', '').length > 0) {
      cursor = strOf(r.json, 'next_cursor', '');
    } else {
      break;
    }
  }
}

// _wsf_read_file 移植：file-content 分块读到 eof（≤512KB）
export async function wsfReadFile(conn: AtConnection, token: string, base: string, agent: string,
  path: string): Promise<WsfReadResult | null> {
  let offset: number = 0;
  const chunks: string[] = [];
  let total: number = 0;
  while (total < KB_WSF_MAX_READ) {
    const params: Record<string, string> = {
      'path': path,
      'offset': String(offset),
      'limit': '262144'
    };
    const r: WsfGetResult = await wsfGet(conn, token, base, agent, 'file-content', params);
    if (r.st !== 200 || r.json === null) {
      return null;
    }
    const chunk: string = strOf(r.json, 'content', '');
    chunks.push(chunk);
    total += chunk.length;
    if (boolOf(r.json, 'eof', false)) {
      break;
    }
    offset = numOf(r.json, 'next_offset', offset);
  }
  return { size: total, text: chunks.join('') };
}

// _kb_tree_wsf_fallback 移植：三分类 = memory/** + digest/** + MEMORY.md
export async function kbTreeWsfFallback(conn: AtConnection, token: string, base: string,
  agent: string): Promise<Record<string, Object>> {
  const files: Record<string, Object>[] = [];
  const mem: Record<string, Object>[] = [];
  const dig: Record<string, Object>[] = [];
  await wsfTreeFiles(conn, token, base, agent, 'memory', 1, mem);
  await wsfTreeFiles(conn, token, base, agent, 'digest', 1, dig);
  for (const e of mem) {
    const f: Record<string, Object> = cloneRec(e);
    f['category'] = 'daily';
    files.push(f);
  }
  for (const e of dig) {
    const f: Record<string, Object> = cloneRec(e);
    f['category'] = 'digest';
    files.push(f);
  }
  const meta: WsfGetResult = await wsfGet(conn, token, base, agent, 'file-metadata', { 'path': 'MEMORY.md' });
  if (meta.st === 200 && meta.json !== null) {
    const f: Record<string, Object> = {
      'path': 'MEMORY.md',
      'name': 'MEMORY.md',
      'size': numOf(meta.json, 'size', 0),
      'mtime': wsfMtime(strOf(meta.json, 'modified_at', '')),
      'category': 'profile'
    };
    files.push(f);
  }
  const keep: Record<string, Object>[] = [];
  for (const f of files) {
    if (endsWithAny(strOf(f, 'path', ''), TEXT_OK)) {
      keep.push(f);
    }
  }
  const capped: Record<string, Object>[] = keep.slice(0, 300);
  capped.sort((a: Record<string, Object>, b: Record<string, Object>): number => {
    const ca: number = CAT_ORDER[strOf(a, 'category', 'file')] !== undefined
      ? CAT_ORDER[strOf(a, 'category', 'file')] : 3;
    const cb: number = CAT_ORDER[strOf(b, 'category', 'file')] !== undefined
      ? CAT_ORDER[strOf(b, 'category', 'file')] : 3;
    if (ca !== cb) {
      return ca - cb;
    }
    return strCmp(strOf(a, 'path', ''), strOf(b, 'path', ''));
  });
  const payload: Record<string, Object> = {
    'agent': agent,
    'workspace': '(controller #1208)',
    'source': 'controller',
    'files': capped,
    'dirs': [],
    'count': capped.length
  };
  return payload;
}

// _kb_ls_wsf_fallback 移植：#1208 兜底懒加载（worker only）
export async function kbLsWsfFallback(conn: AtConnection, token: string, base: string, agent: string,
  dir: string): Promise<Record<string, Object>> {
  if (dir === '') {
    const dirsOut: Record<string, Object>[] = [];
    const filesOut: Record<string, Object>[] = [];
    for (const root of ['memory', 'digest']) {
      const r: WsfGetResult = await wsfGet(conn, token, base, agent, 'tree',
        { 'path': root, 'limit': '1' });
      if (r.st === 200 && r.json !== null) {
        const d: Record<string, Object> = { 'path': root, 'name': root, 'isdir': true };
        dirsOut.push(d);
      }
    }
    const meta: WsfGetResult = await wsfGet(conn, token, base, agent, 'file-metadata',
      { 'path': 'MEMORY.md' });
    if (meta.st === 200 && meta.json !== null) {
      const f: Record<string, Object> = {
        'path': 'MEMORY.md',
        'name': 'MEMORY.md',
        'size': numOf(meta.json, 'size', 0),
        'mtime': wsfMtime(strOf(meta.json, 'modified_at', '')),
        'category': 'profile'
      };
      filesOut.push(f);
    }
    return { 'agent': agent, 'dir': dir, 'files': filesOut, 'dirs': dirsOut };
  }
  const inAllowlist: boolean = dir === 'memory' || dir === 'digest' ||
    dir.startsWith('memory/') || dir.startsWith('digest/');
  if (!inAllowlist) {
    // at_kb_dir_not_found 键（kbCompute 两处复用同键）
    throw new KbHttpError(404, tf($r('app.string.at_kb_dir_not_found'), dir));
  }
  if (dir.split('/').length > 3) {
    throw new KbHttpError(404, tf($r('app.string.at_kb_dir_not_found'), dir));
  }
  const r: WsfGetResult = await wsfGet(conn, token, base, agent, 'tree',
    { 'path': dir, 'limit': '200' });
  if (r.st !== 200 || r.json === null) {
    throw new KbHttpError(404, tf($r('app.string.at_kb_dir_not_found'), dir));
  }
  const filesOut: Record<string, Object>[] = [];
  const dirsOut: Record<string, Object>[] = [];
  const entriesRaw: Object = r.json['entries'];
  const entries: Object[] = Array.isArray(entriesRaw) ? entriesRaw as Object[] : [];
  for (const eo of entries) {
    const e: Record<string, Object> | null = objOf(eo);
    if (e === null) {
      continue;
    }
    const name: string = strOf(e, 'name', '');
    const p: string = strOf(e, 'path', '');
    if (p.length === 0 || kbIsSensitive(name, p)) {
      continue;
    }
    if (strOf(e, 'kind', '') === 'directory') {
      const d: Record<string, Object> = { 'path': p, 'name': name, 'isdir': true };
      dirsOut.push(d);
    } else if (endsWithAny(name, TEXT_OK)) {
      const f: Record<string, Object> = {
        'path': p,
        'name': name,
        'size': numOf(e, 'size', 0),
        'mtime': wsfMtime(strOf(e, 'modified_at', '')),
        'category': 'file'
      };
      filesOut.push(f);
    }
  }
  filesOut.sort((a: Record<string, Object>, b: Record<string, Object>): number =>
    strCmp(strOf(a, 'path', ''), strOf(b, 'path', '')));
  dirsOut.sort((a: Record<string, Object>, b: Record<string, Object>): number =>
    strCmp(strOf(a, 'path', ''), strOf(b, 'path', '')));
  return {
    'agent': agent,
    'dir': dir,
    'files': filesOut.slice(0, 300),
    'dirs': dirsOut.slice(0, 120)
  };
}

// ---------- K1 批量读（单次 exec 分帧 + GZB1 信封） ----------

// gzip 内存流解压：SDK zlib 只有文件流 API（GZip.gzopen），无内存 inflate——
// 落沙箱临时文件 → GZip 读流 → 清理，失败抛错由调用方降级
async function gzipInflate(data: Uint8Array): Promise<ArrayBuffer> {
  const ctx = getCoreContext();
  if (ctx === null) {
    // at_kb_gzip_ctx_unavailable 键；gzipInflate: 前缀两 locale 保留
    // （调用方 batchDecode catch 后吞掉 message，永不达用户，迁移仅为口径一致）。
    throw new Error(t($r('app.string.at_kb_gzip_ctx_unavailable')));
  }
  const tmp: string = `${ctx.cacheDir}/at_gzb_${Date.now()}_${Math.floor(Math.random() * 1000000)}.gz`;
  const fin = fileIo.openSync(tmp, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  try {
    fileIo.writeSync(fin.fd, data);
    fileIo.closeSync(fin);
    const gz = zlib.createGZipSync();
    await gz.gzopen(tmp, 'r');
    const CHUNK: number = 65536;
    const chunks: ArrayBuffer[] = [];
    const buf = new ArrayBuffer(CHUNK);
    while (true) {
      const got: number = await gz.gzfread(buf, 1, CHUNK);
      if (got <= 0) {
        break;
      }
      chunks.push(buf.slice(0, got));
      if (got < CHUNK) {
        break;
      }
    }
    let total: number = 0;
    for (const c of chunks) {
      total += c.byteLength;
    }
    const out = new ArrayBuffer(total);
    const uout = new Uint8Array(out);
    let off: number = 0;
    for (const c of chunks) {
      uout.set(new Uint8Array(c), off);
      off += c.byteLength;
    }
    await gz.gzclose();
    return out;
  } finally {
    try {
      fileIo.unlinkSync(tmp);
    } catch (e) {
      // 临时文件清理失败不阻断（系统缓存目录会回收）
    }
  }
}

// _kb_batch_decode 移植：GZB1 信封解码（无 magic 前缀 → 原样返回；损坏 → null）
async function batchDecode(text: string): Promise<string | null> {
  const firstNl: number = text.indexOf('\n');
  const firstLine: string = firstNl < 0 ? text : text.slice(0, firstNl);
  if (firstLine !== '===GZB1===') {
    return text;
  }
  const rest: string = text.slice('===GZB1==='.length + 1);
  const end: number = rest.lastIndexOf('\n===END');
  if (end < 0) {
    return null;
  }
  const blob: string = rest.slice(0, end).trim();
  try {
    const bytes: Uint8Array = new util.Base64Helper().decodeSync(blob, util.Type.BASIC);
    const gz: ArrayBuffer = await gzipInflate(bytes);
    return utf8FromBytes(gz);
  } catch (e) {
    return null;
  }
}

// _kb_take_bytes 移植：恰好消费 nbytes 字节（UTF-8 宽度感知）
function takeBytes(s: string, pos: number, nbytes: number): TakeBytesResult {
  let taken: string = '';
  let i: number = pos;
  const n: number = s.length;
  let used: number = 0;
  while (i < n && used < nbytes) {
    // Python ord() 按码点取值（增补面字符宽度 3）；charCodeAt 返回 UTF-16 代理项会双重计数
    const cp: number = s.codePointAt(i) as number;
    const w: number = cp < 0x80 ? 1 : (cp < 0x800 ? 2 : (cp < 0x110000 ? 3 : 4));
    const len: number = cp > 0xFFFF ? 2 : 1;
    taken += s.substring(i, i + len);
    used += w;
    i += len;
  }
  return { taken: taken, pos: i };
}

// _kb_parse_batch 移植：分帧输出 → {files, missing, truncated}
function parseBatch(text: string | null): BatchResult | null {
  if (text === null) {
    return null;
  }
  const files: Record<string, string> = {};
  const missing: string[] = [];
  let truncated: boolean = false;
  let i: number = 0;
  const n: number = text.length;
  const markerRe: RegExp = /\n(?====FRAME:|===MISSING:|===TRUNC|===END)/;
  while (i < n) {
    const lineEnd0: number = text.indexOf('\n', i);
    const lineEnd: number = lineEnd0 < 0 ? n : lineEnd0;
    const line: string = text.slice(i, lineEnd);
    i = lineEnd + 1;
    if (line.startsWith('===FRAME:')) {
      const restLine: string = line.slice('===FRAME:'.length);
      const m: number = restLine.indexOf(':');
      if (m < 0) {
        continue;
      }
      const size: number = parseInt(restLine.slice(0, m), 10);
      if (isNaN(size)) {
        continue;
      }
      const pth: string = restLine.slice(m + 1);
      if (size === 0) {
        if (files[pth] === undefined) {
          files[pth] = '';
        }
        continue;
      }
      const tb: TakeBytesResult = takeBytes(text, i, size);
      files[pth] = tb.taken;
      i = tb.pos;
      if (i < n && text.charAt(i) === '\n') {
        i += 1;
      } else {
        const mm: RegExpExecArray | null = markerRe.exec(text.slice(i));
        if (mm === null) {
          break;
        }
        i = i + mm.index + 1;
      }
    } else if (line.startsWith('===MISSING:')) {
      missing.push(line.slice('===MISSING:'.length));
    } else if (line === '===TRUNC') {
      truncated = true;
      break;
    } else if (line === '===END') {
      break;
    }
  }
  return { files: files, missing: missing, truncated: truncated };
}

// _kb_files_batch_read 移植：单次 exec 批量读；通道挂 → null
export async function kbFilesBatchRead(conn: AtConnection, token: string, base: string, container: string,
  ws: string, paths: string[]): Promise<BatchResult | null> {
  if (paths.length === 0) {
    return { files: {}, missing: [], truncated: false };
  }
  const cmd: string[] = ['python3', '-c', BATCH_READ_SCRIPT, ws];
  for (const p of paths) {
    cmd.push(p);
  }
  const out: string | null = await kbExecFull(conn, token, base, container, cmd, 60000);
  if (out === null) {
    return null;
  }
  const text: string | null = await batchDecode(out);
  if (text === null) {
    return null;
  }
  return parseBatch(text);
}
