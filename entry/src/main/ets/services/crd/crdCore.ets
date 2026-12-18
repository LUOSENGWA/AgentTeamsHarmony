/*
 * CRD 管理域（teamb-134 团队 B 阶段）· 取数通道 + 纯逻辑
 *
 * 数据源复用团队域 fetchAdminList 通道（controller /api/v1/{kind}，列表信封
 * 归一 listRaw 与插件 normalizeList 同形），不新造 API：
 * - 取数：四类（teams/workers/humans/managers）独立请求，分类失败互不拖垮
 *   （每 tab 各自错误态，与插件 fetchAdminData 软降级语义同）；
 * - 详情：记录原始 JSON（pretty）原样呈现——「CRD 文件」视图，不丢解析模型外的字段；
 * - 导出：全量 = {teams,workers,humans,managers} 四类原始记录（与插件
 *   fetchAdminData 同形）；单条 = 该记录原始 JSON；均走系统保存对话框（picker 免权限）；
 * - 离线兜底：快照落统一缓存 atc（键 crd::{connLabel}），按类合并——
 *   本轮失败的类保留旧值，不混新旧；「已缓存」标记由页面消费 ts 展示；
 *   TTL 内新鲜命中 → 同页二次进入零网络；每类 ≤50 条（超限留服务端序头部）；
 * - 团队访问配置（段2）：人员 × 团队矩阵，本地 overlay（勾选不改服务端）→
 *   排序 diff 出变更集 → 逐人 PUT /humans/{name}（merge 语义，accessibleTeams
 *   全量替换）；404/405/400 = 端点不支持（旧 Controller 无 PUT /humans）→
 *   自动降级生成批量 merge-patch 命令（占位 token + 127.0.0.1 环回，与插件
 *   generateAccessCmd 同形），部分失败保留未成功项、逐人报错。
 */
import { http } from '@kit.NetworkKit';
import { AtConnection, connLabel } from '../ConnectionStore';
import { storageAcctOf } from '../AccountScope';
import { doAtRequest, okOf, jsonOf, describeAtError, AtRequestError } from '../ConnectionService';
import { objOf, strOf, numOf, strArrOf } from '../JsonUtil';
import { fetchAdminList } from '../team/teamParse';
import { AT_CTRL } from '../team/teamTypes';
import { httpStatusOf } from '../team/teamFetch';
import { httpDetailOf } from '../HttpErrorText';
import { atcKey, atcGet, atcSet, atcIsFresh, atcCountHit } from '../cache/cacheStore';

// 四类 kind（顺序 = 顶部 tab 顺序，对齐插件 crdmanage 四类）
export const CRD_KINDS: string[] = ['teams', 'workers', 'humans', 'managers'];

export class CrdItem {
  kind: string = '';
  name: string = '';
  sub: string = '';
  // 控制器响应原始记录（详情 JSON / 单条导出的唯一数据源）
  raw: Record<string, Object> | null = null;

  rawText(): string {
    const r: Record<string, Object> | null = this.raw;
    if (r === null) {
      return '';
    }
    return JSON.stringify(r, null, 2);
  }
}

export class CrdListResult {
  kind: string = '';
  items: CrdItem[] = [];
  // 非空 = 该类本轮拉取失败（文案 = describeAtError）
  error: string = '';
  // true = 本轮失败、items 为缓存快照旧值（页面显「已缓存」标记）
  fromCache: boolean = false;
}

export class CrdSnapshot {
  ts: number = 0;
  results: CrdListResult[] = [];
}

// ---------- 摘要行（纯函数；值域对齐插件 CrdListTables 列：
// teams=phase/就绪/leader，workers=phase/团队/角色/模型，
// humans=显示名/L 级别/可访问团队数，managers=phase/模型/版本） ----------

export function crdSubOf(kind: string, rec: Record<string, Object>): string {
  const parts: string[] = [];
  if (kind === 'teams') {
    const ph: string = strOf(rec, 'phase', '');
    if (ph.length > 0) {
      parts.push(ph);
    }
    const total: number = numOf(rec, 'totalWorkers', 0);
    if (total > 0) {
      parts.push(`${numOf(rec, 'readyWorkers', 0)}/${total} ready`);
    }
    const ld: string = strOf(rec, 'leaderName', '');
    if (ld.length > 0) {
      parts.push(ld);
    }
  } else if (kind === 'workers') {
    const ph: string = strOf(rec, 'phase', '');
    if (ph.length > 0) {
      parts.push(ph);
    }
    const tm: string = strOf(rec, 'team', '');
    if (tm.length > 0) {
      parts.push(tm);
    }
    const rl: string = strOf(rec, 'role', '');
    if (rl.length > 0) {
      parts.push(rl);
    }
    const md: string = strOf(rec, 'model', '');
    if (md.length > 0) {
      parts.push(md);
    }
  } else if (kind === 'humans') {
    const dn: string = strOf(rec, 'displayName', '');
    if (dn.length > 0) {
      parts.push(dn);
    }
    const pl: Object = rec['permissionLevel'];
    if (typeof pl === 'number') {
      parts.push(`L${pl}`);
    }
    const teams: string[] = strArrOf(rec, 'accessibleTeams');
    if (teams.length > 0) {
      parts.push(`${teams.length} teams`);
    }
  } else if (kind === 'managers') {
    const ph: string = strOf(rec, 'phase', '');
    if (ph.length > 0) {
      parts.push(ph);
    }
    const md: string = strOf(rec, 'model', '');
    if (md.length > 0) {
      parts.push(md);
    }
    const vs: string = strOf(rec, 'version', '');
    if (vs.length > 0) {
      parts.push(vs);
    }
  }
  return parts.join(' · ');
}

// ---------- 取数 ----------

export async function fetchCrdList(conn: AtConnection, kind: string): Promise<CrdListResult> {
  const out: CrdListResult = new CrdListResult();
  out.kind = kind;
  try {
    const raws: Object[] = await fetchAdminList(conn, kind);
    let i: number = 0;
    for (const rec of raws) {
      const o: Record<string, Object> | null = objOf(rec);
      if (o === null) {
        continue;
      }
      const it: CrdItem = new CrdItem();
      it.kind = kind;
      it.name = strOf(o, 'name', '');
      if (it.name.length === 0) {
        it.name = `${kind}-${i}`;
      }
      it.raw = o;
      it.sub = crdSubOf(kind, o);
      out.items.push(it);
      i++;
    }
  } catch (e) {
    out.error = describeAtError(connLabel(conn), e instanceof Error ? e : new Error(String(e)));
  }
  return out;
}

// 四类并行（与插件 fetchAdminData 同并发度；分类错误在结果内，不 reject）
export async function fetchCrdAll(conn: AtConnection): Promise<CrdListResult[]> {
  // 统一缓存：新鲜缓存命中 → 同页二次进入零网络（TTL 内）；
  // 无值/过期/损坏 → 现网四类并行（失败类兜底由页面读快照合并，语义不变）
  const entry = await atcGet(crdCacheKey(conn));
  if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, CRD_TTL_MS)) {
    const snap: CrdSnapshot | null = parseCrdCache(entry.data);
    if (snap !== null) {
      atcCountHit();
      return snap.results;
    }
  }
  const jobs: Promise<CrdListResult>[] = [];
  for (const kind of CRD_KINDS) {
    jobs.push(fetchCrdList(conn, kind));
  }
  return Promise.all(jobs);
}

// ---------- 离线缓存（统一缓存 atc；按类合并，失败类保旧值） ----------

// 统一缓存：TTL 30s（与页面轮询同档：TTL 内重入零网络，轮询到期即现网）；
// 每类 ≤50（mission「其余 ≤50」；服务端序留头部，超限淘汰尾部）
const CRD_TTL_MS: number = 30000;
const CRD_KIND_CAP: number = 50;

export function crdCacheKey(conn: AtConnection): string {
  // 统一缓存：atc 定址 = crd::{acct}::{connLabel}（CRD 快照含 teams/workers/humans
  // 管理面数据，按账号权限裁剪；只按连接定址会让同控制器下账号间互读旧快照）
  const acct: string = storageAcctOf(conn);
  return atcKey(['crd', acct.length > 0 ? acct : 'anon', connLabel(conn)]);
}

function itemToCache(it: CrdItem): Record<string, Object> {
  const o: Record<string, Object> = {};
  o['name'] = it.name;
  o['sub'] = it.sub;
  o['raw'] = it.raw !== null ? it.raw : new Object();
  return o;
}

function itemFromCache(kind: string, io: Record<string, Object>): CrdItem | null {
  const it: CrdItem = new CrdItem();
  it.kind = kind;
  it.name = strOf(io, 'name', '');
  it.sub = strOf(io, 'sub', '');
  it.raw = objOf(io['raw']);
  if (it.name.length === 0 && it.raw === null) {
    return null;
  }
  return it;
}

export function parseCrdCache(raw: string): CrdSnapshot | null {
  if (raw.length === 0) {
    return null;
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (e) {
    return null;
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  if (rec === null) {
    return null;
  }
  if (numOf(rec, 'v', 0) !== 1) {
    return null;
  }
  const kinds: Record<string, Object> | null = objOf(rec['kinds']);
  if (kinds === null) {
    return null;
  }
  const out: CrdSnapshot = new CrdSnapshot();
  out.ts = numOf(rec, 'ts', 0);
  for (const kind of CRD_KINDS) {
    const res: CrdListResult = new CrdListResult();
    res.kind = kind;
    const arr: Object | undefined = kinds[kind];
    if (Array.isArray(arr)) {
      for (const item of arr as Object[]) {
        const io: Record<string, Object> | null = objOf(item);
        if (io === null) {
          continue;
        }
        const it: CrdItem | null = itemFromCache(kind, io);
        if (it !== null) {
          res.items.push(it);
        }
      }
    }
    out.results.push(res);
  }
  return out;
}

// 读旧快照的 kinds 层（作合并基底；旧值损坏 → 空基底全量覆盖）
function cachedKindsBase(snap: CrdSnapshot | null): Record<string, Object> {
  const out: Record<string, Object> = {};
  if (snap === null) {
    return out;
  }
  for (const res of snap.results) {
    if (res.items.length === 0) {
      continue;
    }
    const arr: Object[] = [];
    for (const it of res.items) {
      arr.push(itemToCache(it));
    }
    out[res.kind] = arr;
  }
  return out;
}

export async function saveCrdCache(conn: AtConnection, results: CrdListResult[]): Promise<void> {
  const key: string = crdCacheKey(conn);
  const entry = await atcGet(key);
  const oldSnap: CrdSnapshot | null = entry !== null ? parseCrdCache(entry.data) : null;
  const kinds: Record<string, Object> = cachedKindsBase(oldSnap);
  let wrote: boolean = false;
  for (const r of results) {
    if (r.error.length > 0 || r.fromCache) {
      continue; // 失败/缓存兜底类保留旧值（不刷新 ts，诚实不造假）
    }
    // 统一缓存：每类 ≤50（超限淘汰尾部 = 留服务端序头部；旧基底类写入时已裁）
    const src: CrdItem[] = r.items.length > CRD_KIND_CAP ? r.items.slice(0, CRD_KIND_CAP) : r.items;
    const arr: Object[] = [];
    for (const it of src) {
      arr.push(itemToCache(it));
    }
    kinds[r.kind] = arr;
    wrote = true;
  }
  const payload: Record<string, Object> = {};
  payload['v'] = 1;
  // 无任何新值写入 → 保留旧 ts（不刷新鲜度）
  payload['ts'] = wrote ? Date.now() : (oldSnap !== null ? oldSnap.ts : Date.now());
  payload['kinds'] = kinds;
  try {
    // list='' = 不做 atc 级裁剪（v=1 信封无单一列表字段，每类 cap 已在上完成）
    await atcSet(key, JSON.stringify(payload),
      { ttlMs: CRD_TTL_MS, acct: storageAcctOf(conn), cls: 'crd', list: '' });
  } catch (e) {
    // 缓存写失败静默（主链路不受影响）
  }
}

// ---------- 导出（纯函数） ----------

// 全量导出 = 插件 fetchAdminData 同形 {teams,workers,humans,managers}（原始记录原样）
export function buildExportJson(results: CrdListResult[]): string {
  const out: Record<string, Object> = {};
  for (const kind of CRD_KINDS) {
    out[kind] = [];
  }
  for (const r of results) {
    const target: Object | undefined = out[r.kind];
    if (!Array.isArray(target)) {
      continue;
    }
    for (const it of r.items) {
      if (it.raw !== null) {
        (target as Object[]).push(it.raw);
      }
    }
  }
  return JSON.stringify(out, null, 2);
}

// 文件名（插件口径 agentteams-crd-YYYY-MM-DD.json）
export function ymdOf(ts: number): string {
  const d: Date = new Date(ts);
  const p = (n: number): string => n.toString().padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
}

export function exportFileName(ts: number): string {
  return `agentteams-crd-${ymdOf(ts)}.json`;
}

// 单条导出文件名（name 非安全字符归一为 _）
export function itemFileName(kind: string, name: string): string {
  const safe: string = name.replace(/[^a-zA-Z0-9._-]/g, '_');
  return `agentteams-crd-${kind}-${safe}.json`;
}

// 已缓存标记时间（HH:MM 本地时）
export function hhmmOf(ts: number): string {
  const d: Date = new Date(ts);
  const p = (n: number): string => n.toString().padStart(2, '0');
  return `${p(d.getHours())}:${p(d.getMinutes())}`;
}

// ==================== 团队访问配置（段2：人员 × 团队矩阵） ====================
// 语义 1:1 对齐插件 crdmanage/useAccessMatrix.ts：
// 勾选只改本地 overlay（不直写）→ 排序 diff 出变更集 → 逐人 PUT；
// 端点不支持自动降级「生成命令」；部分失败保留未成功项、逐人报错。

// 矩阵行（人员）：name + 显示名 + 当前 accessibleTeams（CRD 原值）
export class AccessHuman {
  name: string = '';
  displayName: string = '';
  accessibleTeams: string[] = [];
}

export function parseAccessHuman(rec: Record<string, Object>): AccessHuman {
  const h: AccessHuman = new AccessHuman();
  h.name = strOf(rec, 'name', '');
  h.displayName = strOf(rec, 'displayName', '');
  h.accessibleTeams = strArrOf(rec, 'accessibleTeams');
  return h;
}

// 矩阵行：humans 列表结果 → 人员行（无原始记录 / 无名跳过）
export function accessHumansOf(r: CrdListResult): AccessHuman[] {
  const out: AccessHuman[] = [];
  for (const it of r.items) {
    if (it.raw === null) {
      continue;
    }
    const h: AccessHuman = parseAccessHuman(it.raw);
    if (h.name.length === 0) {
      continue;
    }
    out.push(h);
  }
  return out;
}

// 矩阵列：teams 列表结果 → 团队名（顺序 = Controller 列表顺序）
export function teamNamesOf(r: CrdListResult): string[] {
  const out: string[] = [];
  for (const it of r.items) {
    if (it.name.length > 0) {
      out.push(it.name);
    }
  }
  return out;
}

// overlay 取值：overlay 覆盖层，未覆盖 = CRD 原值
export function accessOf(overlay: Record<string, string[]>, name: string, original: string[]): string[] {
  const v: string[] | undefined = overlay[name];
  return v !== undefined ? v : original;
}

// 勾选切换（返回新数组，不原地改；on=true 且已含 = 幂等去重）
export function toggleAccess(current: string[], team: string, on: boolean): string[] {
  if (on) {
    if (current.indexOf(team) >= 0) {
      return current.slice();
    }
    const next: string[] = current.slice();
    next.push(team);
    return next;
  }
  return current.filter((x: string): boolean => x !== team);
}

// 有变更的人员：name → 目标 accessibleTeams（排序后与原值不等即变更）
export function accessChangedMap(humans: AccessHuman[], overlay: Record<string, string[]>): Record<string, string[]> {
  const out: Record<string, string[]> = {};
  for (const h of humans) {
    const cur: string[] = accessOf(overlay, h.name, h.accessibleTeams);
    const orig: string[] = h.accessibleTeams;
    if (JSON.stringify(cur.slice().sort()) !== JSON.stringify(orig.slice().sort())) {
      out[h.name] = cur.slice();
    }
  }
  return out;
}

// PUT 请求体（merge 语义：accessibleTeams 全量替换；省略字段 = 不变）
export function buildHumanPutBody(teams: string[]): string {
  const o: Record<string, Object> = {};
  o['accessibleTeams'] = teams.slice();
  return JSON.stringify(o);
}

// 端点不支持判定：404/405/400 = 无 PUT /humans 端点（旧 Controller）→ 降级生成命令
export function accessPutUnsupported(st: number): boolean {
  return st === 404 || st === 405 || st === 400;
}

// 批量 merge-patch 命令（每变更员工一行 patch 调用，Controller 宿主机执行）。
// token 走容器内 token.csv 占位（运行期取值），curl 拨 127.0.0.1 环回——
// 与插件 generateAccessCmd 同形，命令模板内无真实 IP/token（敏感扫安全）。
export function generateAccessCmd(targets: Record<string, string[]>): string {
  const names: string[] = Object.keys(targets);
  if (names.length === 0) {
    return '';
  }
  const patchLines: string[] = [];
  for (const n of names) {
    const inner: Record<string, Object> = {};
    inner['accessibleTeams'] = targets[n].slice();
    const spec: Record<string, Object> = {};
    spec['spec'] = inner;
    const json: string = JSON.stringify(spec).replace(/"/g, '\\"');
    patchLines.push(`patch "${n}" "${json}"`);
  }
  const lines: string[] = [];
  lines.push('# 在运行 agentteams-controller 的宿主机执行');
  lines.push(`# 团队访问变更：${names.length} 名员工（reconcile 周期约 5 分钟生效）`);
  lines.push("docker exec agentteams-controller sh -c '");
  lines.push('TOKEN=$(cut -d, -f1 /data/agentteams-controller/pki/token.csv)');
  lines.push('patch() {');
  lines.push('  curl -sk -X PATCH "https://127.0.0.1:6443/apis/agentteams.io/v1beta1/namespaces/default/humans/$1" \\');
  lines.push('    -H "Authorization: Bearer $TOKEN" \\');
  lines.push('    -H "Content-Type: application/merge-patch+json" \\');
  lines.push('    -d "$2" && echo "  OK $1" || echo "  FAIL $1"');
  lines.push('}');
  for (const l of patchLines) {
    lines.push(l);
  }
  lines.push("'");
  return lines.join('\n');
}

// 保存一人：PUT /api/v1/humans/{name}（merge 语义）。2xx = 成功；
// 404/405/400 = 端点不支持（由调用方 saveAccess 判定降级）；其余非 2xx 抛错。
export async function putHumanTeams(conn: AtConnection, name: string, teams: string[]): Promise<void> {
  const path: string = `${AT_CTRL}/humans/${name}`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.PUT, buildHumanPutBody(teams), conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
}

export class AccessSaveFail {
  name: string = '';
  error: string = '';
}

export class AccessSaveResult {
  ok: string[] = [];
  failed: AccessSaveFail[] = [];
  // 端点不支持（404/405/400）→ 降级生成命令；true 时 cmd 非空、failed 不再累积
  unsupported: boolean = false;
  cmd: string = '';
}

// 保存编排：逐人 PUT（串行，与插件同）。端点不支持即停 + 生成全量命令；
// 其余失败累积进 failed（overlay 由页面保留未成功项，避免"看起来全成功"）。
export async function saveAccess(conn: AtConnection, targets: Record<string, string[]>): Promise<AccessSaveResult> {
  const out: AccessSaveResult = new AccessSaveResult();
  const names: string[] = Object.keys(targets);
  for (const n of names) {
    try {
      await putHumanTeams(conn, n, targets[n]);
      out.ok.push(n);
    } catch (e) {
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const st: number = httpStatusOf(err);
      if (accessPutUnsupported(st)) {
        out.unsupported = true;
        // 全量变更（含已成功后又遇到不支持的极端情形）→ 一条批量命令
        out.cmd = generateAccessCmd(targets);
        return out;
      }
      const f: AccessSaveFail = new AccessSaveFail();
      f.name = n;
      f.error = describeAtError(connLabel(conn), err);
      out.failed.push(f);
    }
  }
  return out;
}

// ==================== 人员访问与权限（插件 crdmanage/HumanAccessModal 1:1） ====================
// 一键保存：PUT /humans/{name} 三字段全发（permissionLevel + accessibleTeams +
// accessibleWorkers，merge 语义：accessibleTeams/accessibleWorkers 传数组 =
// 整表替换）；404/405 = 旧 Controller 无 PUT /humans 端点 → 调用方回落
// buildHumanMergePatchCmd（内嵌 apiserver merge-patch 单人全字段命令）。

export class HumanAccessDraft {
  // 列表行无 permissionLevel 字段时基线 = 2（插件 toDraft `h?.permissionLevel ?? 2` 同款）
  permissionLevel: number = 2;
  accessibleTeams: string[] = [];
  accessibleWorkers: string[] = [];
}

// 一键保存（插件 updateHumanAccess 同端点/同 merge 语义）；非 2xx 抛
// AtRequestError（消息含 HTTP {status}[: {detail}]，调用方经 httpStatusOf 判别 404/405）。
export async function updateHumanAccess(conn: AtConnection, name: string, d: HumanAccessDraft): Promise<void> {
  const body: Record<string, Object> = {};
  body['permissionLevel'] = d.permissionLevel;
  body['accessibleTeams'] = d.accessibleTeams.slice();
  body['accessibleWorkers'] = d.accessibleWorkers.slice();
  const path: string = `${AT_CTRL}/humans/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.PUT, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    const detail: string = httpDetailOf(resp);
    throw new AtRequestError(
      detail.length > 0 ? `HTTP ${resp.responseCode}: ${detail}` : `HTTP ${resp.responseCode}`);
  }
}

// 单人全字段 merge-patch 命令（插件 buildMergePatchCmd 逐行同形）：token.csv
// 第一列运行期取值 + 127.0.0.1:6443 环回 + application/merge-patch+json；
// 命令模板内无真实 IP/token（敏感扫安全）。
export function buildHumanMergePatchCmd(name: string, d: HumanAccessDraft): string {
  const spec: Record<string, Object> = {};
  spec['permissionLevel'] = d.permissionLevel;
  spec['accessibleTeams'] = d.accessibleTeams.slice();
  spec['accessibleWorkers'] = d.accessibleWorkers.slice();
  const o: Record<string, Object> = {};
  o['spec'] = spec;
  const json: string = JSON.stringify(o).replace(/"/g, '\\"');
  const lines: string[] = [];
  lines.push('# 在运行 agentteams-controller 的宿主机执行');
  lines.push('# 生效：reconcile 周期（约 5 分钟）内把此人拉入/移出团队房间');
  lines.push("docker exec agentteams-controller sh -c '");
  lines.push('TOKEN=$(cut -d, -f1 /data/agentteams-controller/pki/token.csv)');
  lines.push(`curl -sk -X PATCH "https://127.0.0.1:6443/apis/agentteams.io/v1beta1/namespaces/default/humans/${name}" \\`);
  lines.push('  -H "Authorization: Bearer $TOKEN" \\');
  lines.push('  -H "Content-Type: application/merge-patch+json" \\');
  lines.push(`  -d "${json}"`);
  lines.push("'");
  return lines.join('\n');
}

// 独立 Worker（插件 crdmanage/standalone.ts 单一实现移植）：全部 Worker −
// 任意团队成员。团队归属名读 Team CRD 两源 workerNames（必填）∪
// workerMembers[].name（TeamResponse 透传）——两源并集，Controller 版本
// 差异下任一字段在即判「已入团队」。
export function computeStandaloneWorkers(teamRaws: Record<string, Object>[], workerNames: string[]): string[] {
  const inTeam: string[] = [];
  for (const rec of teamRaws) {
    for (const n of strArrOf(rec, 'workerNames')) {
      if (inTeam.indexOf(n) < 0) {
        inTeam.push(n);
      }
    }
    const members: Object | undefined = rec['workerMembers'];
    if (Array.isArray(members)) {
      for (const item of members as Object[]) {
        const m: Record<string, Object> | null = objOf(item);
        if (m === null) {
          continue;
        }
        const n: string = strOf(m, 'name', '');
        if (n.length > 0 && inTeam.indexOf(n) < 0) {
          inTeam.push(n);
        }
      }
    }
  }
  const out: string[] = [];
  for (const n of workerNames) {
    if (inTeam.indexOf(n) < 0) {
      out.push(n);
    }
  }
  return out;
}

// Human 详情（插件 fetchHumanDetail：GET /humans/{name}）——列表响应剥离
// initialPassword（#1481），只有详情端点返回；选中人员时按需调用（一次）。
export class HumanDetail {
  name: string = '';
  initialPassword: string = '';
}

export async function fetchHumanDetail(conn: AtConnection, name: string): Promise<HumanDetail> {
  const path: string = `${AT_CTRL}/humans/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    const detail: string = httpDetailOf(resp);
    throw new AtRequestError(
      detail.length > 0 ? `HTTP ${resp.responseCode}: ${detail}` : `HTTP ${resp.responseCode}`);
  }
  const rec: Record<string, Object> = jsonOf(resp);
  const out: HumanDetail = new HumanDetail();
  out.name = strOf(rec, 'name', name);
  out.initialPassword = strOf(rec, 'initialPassword', '');
  return out;
}
