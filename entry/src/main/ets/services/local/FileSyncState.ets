/*
 * 个人文件域离线镜像 —— 本地状态与持久化。
 *
 * App 端为**只读 pull 镜像**（不做双向合并）：本地索引记录每个镜像文件
 * 对应的远端版本 {size, etag, ts}；远端增量游标（控制器 files/changes
 * 契约的 opaque "v1:<id>"）原样推进；连续失败数（退避基准）随索引落盘。
 *
 * 持久化口径 = AtCacheStore 的 kv（atcache.db 'kv' 表单列键；键内不出现
 * '::'，避免被 atc 委托路径截走）。镜像根**二态**：
 *  - 未开启公共目录同步 → 应用 filesDir/mirror/files/（仅本应用可见）
 *  - 已开启且授权有效   → <Documents>/AgentTeams（用户可见，见 services/local/UserDir.ets）
 * 索引/游标/etag 恒留沙箱 kv，用户目录只放文件本体（换根时索引仍在，缺文件的
 * 条目按 etag 对不上本地文件 → 自动重下，见 fsRunFullSnapshot 的命中判定）。
 *
 * 路径键统一用 files 根相对路径（rel，如 'docs/a.md'）：与列表/下载端点
 * 的 path 参数同形；控制器响应里的 "files/" 前缀在边界处剥离。
 */

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { kvGet, kvSet } from '../db/AtCacheStore';
import { boolOf, numOf, objOf, strArrOf, strOf } from '../JsonUtil';
import { errMsg } from '../ErrorText';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atFileSync';

// kv 键（单冒号前缀形；scope 段冒号替换 → 永不出现 '::'）。
// 键按存储作用域（serverKey:mxid）定址，而不是裸 humanName——同 localpart
// 在不同 server / 不同账号下不共享镜像索引与远端游标（旧 `filesync_state:{human}` 键
// 由启动迁移清理；索引可重建）。
function fsKey(scope: string): string {
  return `filesync_state:${scope.replace(/:/g, '_')}`;
}

// ---------- 索引条目 ----------

// 本地镜像文件对应的远端版本。etag = 控制器裸 ETag（MD5 hex；头部为
// 引号形、JSON 为裸形，索引只存裸形）；'' = 未知。ts = 本地同步时刻。
export class FsIndexEntry {
  size: number;
  etag: string;
  ts: number;

  constructor(size: number, etag: string, ts: number) {
    this.size = size;
    this.etag = etag;
    this.ts = ts;
  }
}

// ---------- 状态对象 ----------

export class FileSyncState {
  // 属主（人类名；空 = 未初始化，落盘跳过）
  user: string = '';
  // 存储作用域（serverKey:mxid；空 = 退回 user；仅用于持久化键，不参与 API 路径）
  scope: string = '';
  // 本地镜像索引（rel → 远端版本）
  index: Map<string, FsIndexEntry> = new Map();
  // 远端增量游标（'' = 无 → 需要全量快照；'v1:<id>' = changes 契约）
  cursor: string = '';
  // 连续失败轮数（调度退避基准；成功清零）
  fails: number = 0;
  // 最近一次成功轮时刻（0 = 从未成功）
  lastOkTs: number = 0;
  // 本端写回标记（自写防误判）：rel → 本端 PUT 成功后控制器返回的 etag
  local: Map<string, string> = new Map();
  // 上轮延后的大文件（下轮队首优先直试，防「无速率历史 → 永远延后」）
  deferred: string[] = [];
  // 开关（落盘：App 重启不静默停掉用户已开启的镜像）
  enabled: boolean = false;
  // 镜像根偏好（落盘）：true = 用户选择同步到公共目录 <Documents>/AgentTeams；
  // 实际生效还要求当前授权有效（权限可在系统设置里被撤销 → 回落沙箱）
  useUserDir: boolean = false;
  // 仅内存：本轮是否在跑（UI 状态行用；不落盘）
  syncing: boolean = false;

  // ---------- 同步设置（设置弹窗读写；全部落盘，读不到给安全默认） ----------
  // 最近一轮完成时刻（ms；0 = 从未跑）
  lastRunAt: number = 0;
  // 最近一轮结果（'' | ok | partial | failed；'' = 从未跑）
  lastResult: string = '';
  // 失败原因（lastResult=failed 时有值）
  lastError: string = '';
  // 进度阶段（idle | scanning | syncing | done）
  progressPhase: string = 'idle';
  // 本轮已处理文件数（内存逐文件累加；落盘搭既有每文件 save 的便车，不额外写）
  progressScanned: number = 0;
  // 本轮待处理文件总数（0 = 未知）
  progressTotal: number = 0;
  // 本轮已同步字节数
  progressBytes: number = 0;
  // 暂停（只停传输，不动任何本地/远端文件；轮内命中即优雅收尾，不计失败）
  paused: boolean = false;
  // 包含范围（glob 规则，files 根相对路径；空 = 全量同步）
  includeGlobs: string[] = [];
  // 排除范围（优先于 include；空 = 不排除）
  excludeGlobs: string[] = [];
  // 同步范围目录选择（'' = 根，键缺失 = 开；空 Map = 全部默认开）。由范围
  // 弹窗维护，保存时导出为 includeGlobs（引擎权威判定在 fsInScope）
  scopeSelection: Map<string, boolean> = new Map();
  // 递归同步子文件夹（默认 true；旧配置无该键 = 改造前行为）
  scopeRecursive: boolean = true;
  // 冲突记录（新 → 旧，'ts|path|copyPath'，上限 FS_CONFLICTS_CAP）
  conflicts: string[] = [];

  static async load(user: string, scope: string = ''): Promise<FileSyncState> {
    const st: FileSyncState = new FileSyncState();
    st.user = user;
    st.scope = scope.length > 0 ? scope : user;
    if (user.length === 0) {
      return st;
    }
    const raw: string = await kvGet(fsKey(st.scope));
    if (raw.length === 0) {
      return st;
    }
    try {
      const top: Record<string, Object> | null = objOf(JSON.parse(raw));
      if (top === null) {
        return st;
      }
      st.enabled = boolOf(top, 'enabled', false);
      st.useUserDir = boolOf(top, 'useUserDir', false);
      st.cursor = strOf(top, 'cursor', '');
      st.fails = numOf(top, 'fails', 0);
      st.lastOkTs = numOf(top, 'lastOkTs', 0);
      const idxObj: Record<string, Object> | null = objOf(top['index']);
      if (idxObj !== null) {
        for (const k of Object.keys(idxObj)) {
          const e: Record<string, Object> | null = objOf(idxObj[k]);
          if (e === null) {
            continue;
          }
          st.index.set(k, new FsIndexEntry(numOf(e, 's', 0), strOf(e, 'e', ''), numOf(e, 't', 0)));
        }
      }
      const locObj: Record<string, Object> | null = objOf(top['local']);
      if (locObj !== null) {
        for (const k of Object.keys(locObj)) {
          st.local.set(k, strOf(locObj, k, ''));
        }
      }
      st.deferred = strArrOf(top, 'defer');
      // 同步设置字段（旧版本无这些键 → 安全默认：从未跑/空闲/全量/无冲突）
      st.lastRunAt = numOf(top, 'lastRunAt', 0);
      st.lastResult = strOf(top, 'lastResult', '');
      st.lastError = strOf(top, 'lastError', '');
      st.progressPhase = strOf(top, 'progressPhase', 'idle');
      st.progressScanned = numOf(top, 'progressScanned', 0);
      st.progressTotal = numOf(top, 'progressTotal', 0);
      st.progressBytes = numOf(top, 'progressBytes', 0);
      st.paused = boolOf(top, 'paused', false);
      st.includeGlobs = strArrOf(top, 'include');
      st.excludeGlobs = strArrOf(top, 'exclude');
      // 范围选择（旧配置无键 → 全选 + 递归，与改造前行为一致）
      st.scopeRecursive = boolOf(top, 'scopeRec', true);
      const selObj: Record<string, Object> | null = objOf(top['scopeSel']);
      if (selObj !== null) {
        for (const k of Object.keys(selObj)) {
          st.scopeSelection.set(k, boolOf(selObj, k, true));
        }
      }
      st.conflicts = strArrOf(top, 'conflicts');
    } catch (e) {
      // 解析失败 → 空状态（下一轮全量快照重建；不抛，避免打挂页面初始化）
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'state parse fail, reset: %{public}s', errMsg(e as Error));
    }
    return st;
  }

  // 落盘（fire-and-forget 语义由调用方 void；写失败 hilog 后吞掉，kv 口径）
  async save(): Promise<void> {
    if (this.user.length === 0) {
      return;
    }
    const idx: Record<string, Object> = {};
    for (const k of this.index.keys()) {
      const it: FsIndexEntry | undefined = this.index.get(k);
      if (it === undefined) {
        continue;
      }
      const o: Record<string, Object> = {};
      o['s'] = it.size;
      o['e'] = it.etag;
      o['t'] = it.ts;
      idx[k] = o;
    }
    const loc: Record<string, Object> = {};
    for (const k of this.local.keys()) {
      const v: string | undefined = this.local.get(k);
      if (v !== undefined) {
        loc[k] = v;
      }
    }
    const r: Record<string, Object> = {};
    r['v'] = 1;
    r['enabled'] = this.enabled;
    r['useUserDir'] = this.useUserDir;
    r['cursor'] = this.cursor;
    r['fails'] = this.fails;
    r['lastOkTs'] = this.lastOkTs;
    r['index'] = idx;
    r['local'] = loc;
    r['defer'] = this.deferred;
    r['lastRunAt'] = this.lastRunAt;
    r['lastResult'] = this.lastResult;
    r['lastError'] = this.lastError;
    r['progressPhase'] = this.progressPhase;
    r['progressScanned'] = this.progressScanned;
    r['progressTotal'] = this.progressTotal;
    r['progressBytes'] = this.progressBytes;
    r['paused'] = this.paused;
    r['include'] = this.includeGlobs;
    r['exclude'] = this.excludeGlobs;
    // 范围选择回写（Record：'' 键 = 根；JSON 序列化天然支持空串键）
    const sel: Record<string, Object> = {};
    for (const k of this.scopeSelection.keys()) {
      const v: boolean | undefined = this.scopeSelection.get(k);
      if (v !== undefined) {
        sel[k] = v;
      }
    }
    r['scopeSel'] = sel;
    r['scopeRec'] = this.scopeRecursive;
    r['conflicts'] = this.conflicts;
    await kvSet(fsKey(this.scope.length > 0 ? this.scope : this.user), JSON.stringify(r));
  }

  // 游标失效（410/400）：丢索引 + 游标 + 延后队列 → 全量重建
  async resetIndex(): Promise<void> {
    this.index = new Map<string, FsIndexEntry>();
    this.cursor = '';
    this.deferred = [];
    await this.save();
  }

  hasCursor(): boolean {
    return this.cursor.length > 0;
  }

  // 本端 PUT 成功后的写回（自写防误判）：索引记 etag + 追加本端写标记
  markLocalWrite(rel: string, size: number, etag: string): void {
    this.index.set(rel, new FsIndexEntry(size, etag, Date.now()));
    if (etag.length > 0) {
      this.local.set(rel, etag);
    }
  }

  // changes 应用后清理本端写标记（条目已消费）
  clearLocalWrite(rel: string): void {
    this.local.delete(rel);
  }

  // 记录一条冲突（新 → 旧；超出上限丢弃最旧尾部）
  recordConflict(ts: number, rel: string, copyPath: string): void {
    this.conflicts.unshift(`${ts}|${rel}|${copyPath}`);
    if (this.conflicts.length > FS_CONFLICTS_CAP) {
      this.conflicts.splice(FS_CONFLICTS_CAP);
    }
  }

  // 清空冲突记录（设置弹窗「清空记录」）
  clearConflicts(): void {
    this.conflicts = [];
  }
}

// 冲突记录上限（设置弹窗展示最近 N 条）
export const FS_CONFLICTS_CAP: number = 50;

// ---------- 镜像路径 / 文件系统工具 ----------

// 生效的用户目录镜像根（'' = 走沙箱）。由 UserDir.applyMirrorRoot 在页面初始化
// 与用户切换时写入（纯内存；偏好与授权态各自持久化，启动时重新推导）。
let gUserMirrorRoot: string = '';

export function fsSetUserMirrorRoot(p: string): void {
  gUserMirrorRoot = p;
}

export function fsUserMirrorRoot(): string {
  return gUserMirrorRoot;
}

// 镜像根二态：已切到公共目录 → 该路径；否则 filesDir/mirror/files（用户数据区，
// 与 cacheDir 分离）。索引/游标仍在沙箱 kv，与根选择无关。
export function fsMirrorRoot(ctx: common.Context): string {
  return gUserMirrorRoot.length > 0 ? gUserMirrorRoot : `${ctx.filesDir}/mirror/files`;
}

// rel → 镜像文件绝对路径（目录结构与 files/ 相对路径一致）
export function fsMirrorPath(ctx: common.Context, rel: string): string {
  return `${fsMirrorRoot(ctx)}/${rel}`;
}

// 路径安全：服务端路径映射到本地文件系统前的最小校验
// （拒绝空 / 绝对 / '..' 段；其余编码语义交给端点）
export function fsRelSafe(rel: string): boolean {
  if (rel.length === 0 || rel.startsWith('/') || rel.indexOf('\\') >= 0) {
    return false;
  }
  const segs: string[] = rel.split('/');
  for (const s of segs) {
    if (s === '..' || s.length === 0) {
      return false;
    }
  }
  return true;
}

// 递归建目录（fileIo.mkdir 非递归；沿缺失段逐级创建，EEXIST 忽略）。
// 脏状态自愈合：非目录对象占位目录路径时，open CREATE 在非叶子段永远
// ENOENT（历史脏状态死循环）——入口/行走均 statSync 判 isDirectory；
// 现场发现 accessSync 对悬空链接类对象通过而 statSync 抛错（行走误判 missing=0），
// 故行走与自愈均按 statSync 三态处理。
export function fsEnsureDir(p: string): void {
  hilog.info(LOG_DOMAIN, LOG_TAG, 'ensureDir in: %{public}s', p);
  try {
    const st: fileIo.Stat = fileIo.statSync(p);
    if (st.isDirectory()) {
      return;
    }
    // 文件占位 → 自愈合：删掉后落入逐级建目录流程重建
    hilog.error(LOG_DOMAIN, LOG_TAG, 'ensureDir conflict file at dir path, unlink: %{public}s', p);
    try {
      fileIo.unlinkSync(p);
    } catch (e) {
      // 删除失败不阻塞，由下方 mkdir / 终验暴露
      hilog.error(LOG_DOMAIN, LOG_TAG, 'ensureDir unlink fail: %{public}s', errMsg(e as Error));
    }
  } catch (e) {
    // 不存在 → 向下建
  }
  // 向上找到已存在的最短前缀，再逐级 mkdir
  let dir: string = p;
  const missing: string[] = [];
  while (dir.length > 1) {
    try {
      const stAnce: fileIo.Stat = fileIo.statSync(dir);
      if (stAnce.isDirectory()) {
        break;
      }
      // 祖先是文件 = 更深的脏状态/用户误配；不自动删（可能含数据），只暴露
      hilog.error(LOG_DOMAIN, LOG_TAG, 'ensureDir ancestor not a dir, abort: %{public}s', dir);
      return;
    } catch (e) {
      const i: number = dir.lastIndexOf('/');
      if (i <= 0) {
        break;
      }
      missing.unshift(dir.slice(i + 1));
      dir = dir.slice(0, i);
    }
  }
  hilog.info(LOG_DOMAIN, LOG_TAG, 'ensureDir prefix: %{public}s missing=%{public}d', dir, missing.length);
  for (const seg of missing) {
    dir = `${dir}/${seg}`;
    try {
      fileIo.mkdir(dir);
    } catch (e) {
      // 自愈合：路径被非目录对象占用（文件 / 悬空链接 / stat 失败对象）→ 删除后重建
      let removed: boolean = false;
      try {
        const stSeg: fileIo.Stat = fileIo.statSync(dir);
        if (!stSeg.isDirectory()) {
          fileIo.unlinkSync(dir);
          removed = true;
        }
      } catch (e2) {
        // stat 失败（不存在 / 悬空符号链接等）→ 尝试 unlink（链接/脏对象可删）后重建
        try {
          fileIo.unlinkSync(dir);
          removed = true;
        } catch (e4) {
          // 无对象可删也非目录 → 下方通用失败日志
        }
      }
      if (removed) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'ensureDir segment conflict, removed: %{public}s', dir);
        try {
          fileIo.mkdir(dir);
        } catch (e3) {
          hilog.error(LOG_DOMAIN, LOG_TAG, 'ensureDir mkdir fail: %{public}s %{public}s', dir, errMsg(e3 as Error));
        }
      } else {
        // EEXIST 竞态（另一线程刚建了目录）可忽略；真失败由后续 open 暴露
        hilog.error(LOG_DOMAIN, LOG_TAG, 'ensureDir mkdir fail: %{public}s %{public}s', dir, errMsg(e as Error));
      }
    }
  }
  try {
    const stFinal: fileIo.Stat = fileIo.statSync(p);
    if (stFinal.isDirectory()) {
      hilog.info(LOG_DOMAIN, LOG_TAG, 'ensureDir ok: %{public}s', p);
    } else {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'ensureDir not a dir: %{public}s', p);
    }
  } catch (e) {
    hilog.error(LOG_DOMAIN, LOG_TAG, 'ensureDir still missing: %{public}s', p);
  }
}

// 普通文件存在性（不存在 / 是目录 → false）
export function fsFileExists(p: string): boolean {
  try {
    const st = fileIo.statSync(p);
    return st.isFile();
  } catch (e) {
    return false;
  }
}

// 删除单文件（不存在静默；镜像「只增」纪律下的唯一删除入口 = 远端
// 已删 / 已 tombstone / 写失败残留，由引擎在对应分支调用）
export function fsUnlink(p: string): void {
  try {
    fileIo.unlinkSync(p);
  } catch (e) {
    // 已不存在 = 目标态
  }
}

// 移动/重命名文件（冲突副本改名用；同目录内）。失败返回 false，
// 调用方按「未记录」处理（原文件会被本轮下载覆盖，可容忍）
export function fsMoveFile(from: string, to: string): boolean {
  try {
    fileIo.renameSync(from, to);
    return true;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'rename mirror file fail: %{public}s', errMsg(e as Error));
    return false;
  }
}

// 写回镜像文件（本端 PUT 成功后同步本地镜像，供离线浏览）。父目录
// 自动创建；整段 buffer 写入（写回路径文件已在内存，非流式下载）。
// 失败返回 false（调用方不落写回标记 → 下轮索引缺失会重下，自愈）。
export function fsWriteMirrorFile(ctx: common.Context, rel: string, data: ArrayBuffer): boolean {
  if (!fsRelSafe(rel)) {
    return false;
  }
  const p: string = fsMirrorPath(ctx, rel);
  try {
    const i: number = p.lastIndexOf('/');
    if (i > 0) {
      fsEnsureDir(p.slice(0, i));
    }
    const f = fileIo.openSync(p,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(f.fd, data);
      return true;
    } finally {
      fileIo.closeSync(f);
    }
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'write mirror file fail: %{public}s', errMsg(e as Error));
    return false;
  }
}
