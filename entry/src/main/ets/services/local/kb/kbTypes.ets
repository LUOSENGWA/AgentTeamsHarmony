/*
 * 本地插件 · 知识库域 · 共享常量与基础类型
 * 上限/TTL 常量 + K1/K2 python 脚本 + KbHttpError + 17 个域内接口。
 * KB_MAX_FILE/KbHttpError/Entry/CtlJsonResult/DockerResult/TarFirstFile/KbTokenBase 经 barrel 公开；
 * 其余为域内共享（不再导出）。
 */

// ---------- 常量（kb_api.py 同款取值） ----------

export const AGENT_RE: RegExp = /^[a-z0-9][a-z0-9-]{0,63}$/;
export const KB_MAX_TAR: number = 20 * 1024 * 1024;        // 单次 archive 拉取上限 20MB
export const KB_MAX_FILE: number = 512 * 1024;      // 单文件返回上限 512KB
export const KB_MAX_GRAPH_FILES: number = 150;             // 图谱解析文件数上限
export const KB_GRAPH_FILE_CAP: number = 200 * 1024;       // 图谱单文件 200KB
export const KB_BATCH_MAX_PATHS: number = 200;             // 批量读路径上限
export const KB_WSF_MAX_DEPTH: number = 2;                 // #1208：memory/ 或 digest/ 下最多再下探 2 层
export const KB_WSF_MAX_FILES: number = 300;               // #1208：单分类文件数上限
export const KB_WSF_MAX_READ: number = 512 * 1024;         // #1208：单文件返回上限（与 Docker 通道一致）
export const DOCKER_OK_TTL_MS: number = 30000;             // Docker 通道可用性缓存（per 容器）
export const WS_CACHE_TTL_MS: number = 1800 * 1000;        // 工作区路径缓存（容器挂载决定、实际不变）
export const TTL_TREE_MS: number = 30000;
export const TTL_GRAPH_MS: number = 60000;
export const TTL_AGENTS_MS: number = 60000;
export const TTL_MERGED_MS: number = 30000;
export const TTL_FILE_MS: number = 30000;

export const TEXT_OK: string[] = ['.md', '.txt', '.yaml', '.yml', '.json'];
export const PROFILE_FILES: string[] = ['MEMORY.md', 'SOUL.md', 'AGENTS.md', 'PROFILE.md', 'HEARTBEAT.md', 'BOOTSTRAP.md'];
export const BUCKETS: string[] = ['wiki', 'personal', 'procedure'];
export const CAT_ORDER: Record<string, number> = { 'profile': 0, 'daily': 1, 'digest': 2, 'file': 3 };

// 符号链接目标类型批量解析（python3 argv 传路径，不经 shell 解析）
export const SYMLINK_RESOLVE_CODE: string =
  "import os,sys;print('\\n'.join('D' if os.path.isdir(p) else 'F' for p in sys.argv[1:]))";

// K1 批量读容器内脚本（逐字移植 _KB_BATCH_READ_SCRIPT；输出 GZB1 信封）
export const BATCH_READ_SCRIPT: string = `import os, sys
import gzip, base64
ws = sys.argv[1]
paths = sys.argv[2:]
budget = 1887436
out = []
for p in paths:
 if not p or "\\n" in p or "\\r" in p:
  continue
 full = os.path.normpath(os.path.join(ws, p))
 if full == ws or not full.startswith(ws + os.sep):
  out.append("===MISSING:" + p)
  continue
 try:
  st = os.stat(full)
 except OSError:
  out.append("===MISSING:" + p)
  continue
 if st.st_size > budget:
  out.append("===TRUNC")
  break
 budget -= st.st_size
 try:
  with open(full, "rb") as f:
   data = f.read()
 except OSError:
  out.append("===MISSING:" + p)
  continue
 text = data.decode("utf-8", "ignore")
 enc = text.encode("utf-8")
 if enc:
  out.append("===FRAME:%d:%s" % (len(enc), p))
  out.append(text)
 else:
  out.append("===FRAME:0:" + p)
out.append("===END")
payload = ("\\n".join(out) + "\\n").encode("utf-8")
blob = base64.b64encode(gzip.compress(payload, 9)).decode("ascii")
sys.stdout.buffer.write(b"===GZB1===\\n" + blob.encode("ascii")
                        + b"\\n===END\\n")
`;

// K2 合并探测脚本模板（1 exec = 三个 find + 六档案 stat；###SECTION: 切分）
export function treeMergedScript(ws: string): string {
  return "echo '###SECTION:top';" +
    `find -H ${ws} -maxdepth 1 -printf '%y %s %T@ %P\\n' 2>/dev/null;` +
    "echo '###SECTION:memory';" +
    `find -H ${ws}/memory -printf '%y %s %T@ %P\\n' 2>/dev/null;` +
    "echo '###SECTION:digest';" +
    `find -H ${ws}/digest -printf '%y %s %T@ %P\\n' 2>/dev/null;` +
    "echo '###SECTION:profile';" +
    "for f in MEMORY.md SOUL.md AGENTS.md PROFILE.md HEARTBEAT.md BOOTSTRAP.md; do" +
    ` [ -e ${ws}/$f ] && stat -c '%n %s %Y' ${ws}/$f;` +
    "done 2>/dev/null;" +
    "echo '###SECTION:end'";
}

// ---------- 基础类型与工具 ----------

export class KbHttpError extends Error {
  code: number = 0;

  constructor(code: number, detail: string) {
    super(detail);
    this.code = code;
  }
}

export interface CacheSlot {
  ts: number;
  payload: Record<string, Object>;
}

export interface Entry {
  type: string;
  size: number;
  mtime: number;
  rel: string;
}

export interface ProfileEntry {
  path: string;
  name: string;
  size: number;
  mtime: number;
}

export interface TarMember {
  name: string;
  size: number;
  mtime: number;
  typeflag: string;
  off: number;
}

export interface BatchResult {
  files: Record<string, string>;
  missing: string[];
  truncated: boolean;
}

export interface CtlJsonResult {
  st: number;
  data: Record<string, Object> | null;
  text: string;
}

export interface DockerResult {
  st: number;
  data: ArrayBuffer | null;
}

export interface WsfReadResult {
  size: number;
  text: string;
}

export interface TakeBytesResult {
  taken: string;
  pos: number;
}

// kb_scan 内部分组来源
export interface SubSource {
  sub: string;
  cat: string;
  src: Entry[] | null;
}

// kb_wiki_index 锚点/链捕获目标
export interface RenameTarget {
  t: string;
  a: string;
}

export interface WsSlot {
  ws: string;
  ts: number;
}

export interface DockerOkSlot {
  ok: boolean;
  ts: number;
}

export interface TarEntry {
  path: string;
  name: string;
  size: number;
  mtime: number;
}

export interface TarRawEntry {
  top: string;
  rel: string;
  size: number;
  mtime: number;
  isdir: boolean;
}

export interface TarFirstFile {
  content: ArrayBuffer | null;
  size: number;
}

export interface KbTokenBase {
  token: string;
  base: string;
}
