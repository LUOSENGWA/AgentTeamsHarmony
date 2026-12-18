/*
 * 统一二级缓存 —— 所有联网数据面的公共缓存件（
 * 所有联网面都要缓存，按业界做法增量同步，兼顾低带宽）。
 *
 * 二级结构：
 *   L1 内存  Map<string, string>（LRU：插入序即新旧序，touch 挪尾；
 *            上限 128 键 / 2MiB，超限逐出最旧 —— 只逐内存、不动盘）
 *   L2 盘    preferences 库 'atc'，键前缀 `atc:`；单值 > 200KB 分片
 *            （owner 信封键 + `atc:{key}:p0..pN-1` 分片键；分片按字符切，
 *            每片 ≤50000 字符 ≤200KB 字节——UTF-8 单字符至多 4 字节）
 *
 * 信封（owner 键的 JSON 值）：
 *   {v:1, ts, etag, cursor, ttl, acct, cls, list, cap, nf, shards, s}
 *   ts=updatedAt(ms)  etag/lastCursor=增量游标（服务端不支持增量的面
 *   恒为空，取数按整包——各面注释记录）  ttl=TTL(ms)  acct=归属账号
 *   cls=数据类（保留上限分档）  list=载荷内列表字段名（裁剪目标，''=不裁）
 *   cap=列表条数上限  nf=1 列表最新在头 / 0 最新在尾  shards=分片数（0=内联）
 *
 * getOrFetch 语义（mission 口径）：
 *   新鲜（age < ttl 且非 force）→ 直接返回（零网络，stats.hits）
 *   过期 / 无值 → 带 lastCursor/etag 调 fetcher（服务端支持增量则取增量，
 *     经 merge 并入旧值；不支持则 fetcher 自行整包，忽略游标参数）
 *   取数成功 → 落两级缓存（成功才缓存，失败绝不入缓存）
 *   取数失败 → 有旧值：返回旧值 + stale=true（UI 自行标「已缓存」）；
 *     无旧值 / isFatal 判定致命（如 auth 失效、房间 404）→ 原样抛出
 *
 * 单飞去重（N1）：
 *   atcGetOrFetch 入口合并同 key 并发 —— 普通与普通共享 in-flight、
 *   force 与 force 共享 in-flight、force 与普通不共享（force 只跳过新鲜缓存
 *   读取，保证取到最新值，不被普通在飞请求钉住）。
 *   in-flight 条目成功/失败一律清除（finally 语义，失败后允许下次重试）。
 *   统计口径：S_DEDUP 只计「复用 in-flight promise 的那次调用」（N 并发计 N−1 次）；
 *   原请求的 miss/hit/stale 由发起者计一次 —— 不双计。
 *
 * 保留上限（存储不无限增长）：
 *   每键列表 cap：msg 500 / wfev 200 / wf 100（业务 WF_PROJECT_CAP）/ 其余 50
 *   每类键数（pruneAll 按 ts 留最新）：search 50 / msg 64 / wfev 32 / 其余 16
 *   pruneAll() 由首用后 30s 一次性低优先级触发（不碰 UI/入口文件）
 *
 * 降级纪律（同 AtCacheStore/AtSwr）：Context 未就绪 / prefs 读写失败 →
 * 静默 no-op 回落网络路径，不阻 UI；hilog tag 恒 `AtCache`。
 *
 * 纯逻辑段（atcKey / atcIsFresh / atcLruEvict / atcTrimKeep / atcShard /
 * atcUnshard / atcCapOf / atcMaxKeysOf / atcTrimPayload / atcParseEnv /
 * atcBump）函数体仅用 primitives + Record，可被 node 自测抽体验证
 * 体内禁 `as` 转型与带型参构造。
 */

import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { getCoreContext } from '../local/AtLocalCore';
import { AtcKvRow, kvDelete, kvDeleteByPrefix, kvListByPrefix } from '../db/AtcKvIndex';
import { sqlBackendGet, sqlBackendSet, sqlBackendDelete } from './AtcSqlBackend';
import { errMsg } from '../ErrorText';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'AtCache';

// ───────────────────────── 常量 ─────────────────────────
const PREFS_NAME: string = 'atc';
// L2 后端开关：'prefs'（旧，已退役）| 'sqlite'（现役，复用 atcache_v2.db 加密库的 kv 表）。
// 先以 prefs 为默认保证零回归；SQLite 路径验证通过后再改这里并删除分片分支。
let L2_BACKEND: string = 'sqlite';

/** 切换 L2 后端（仅测试/灰度用；生产默认 prefs）。 */
export function atcSetBackend(mode: string): void {
  L2_BACKEND = mode;
}

function atcSqlMode(): boolean {
  return L2_BACKEND === 'sqlite';
}
const KEY_PREFIX: string = 'atc:';
// 单片字符上限：50000 字符 × UTF-8 至多 4 字节 = 200KB
const SHARD_CHARS: number = 50000;
// L1 内存上限
const MEM_MAX_ENTRIES: number = 128;
const MEM_MAX_BYTES: number = 2 * 1024 * 1024;
// pruneAll 延迟（首用后低优先级）
const PRUNE_DELAY_MS: number = 30000;
// 统计数组下标（atcBump 用；顺序即 AtcStats 字段序前 8 项）
const S_HITS: number = 0;
const S_MISSES: number = 1;
const S_STALE: number = 2;
const S_SETS: number = 3;
const S_EVICT: number = 4;
const S_SETB: number = 5;
const S_GETB: number = 6;
// 单飞命中：复用同 key in-flight promise 的调用次数（N 并发计 N−1，原请求的
// miss/hit/stale 仍由发起者计一次 —— 口径见文件头「单飞去重」段）
const S_DEDUP: number = 7;

// ───────────────────────── 纯逻辑（node 可抽测） ─────────────────────────

/** 缓存键归一化：段内单冒号 → 下划线（acct/roomId 含 : 不歧义），段间双冒号。
 *  纪律：任一段不得恰为 `p<数字>`（与分片键后缀消歧）。 */
export function atcKey(parts: string[]): string {
  const out: string[] = [];
  for (let i = 0; i < parts.length; i++) {
    out.push(String(parts[i]).replace(/:/g, '_'));
  }
  return out.join('::');
}

/** SWR 新鲜度：ts 有效且 age ∈ [0, ttlMs) 才新鲜。ttlMs<=0 = 永不新鲜。 */
export function atcIsFresh(nowMs: number, ts: number, ttlMs: number): boolean {
  if (ts <= 0 || ttlMs <= 0) {
    return false;
  }
  const age: number = nowMs - ts;
  return age >= 0 && age < ttlMs;
}

/** LRU 逐出：order = 最旧→最新 的键序；返回需逐出的最旧键（len−cap 个；
 *  cap 覆盖 = 空；cap<=0 = 逐出全部）。 */
export function atcLruEvict(order: string[], cap: number): string[] {
  if (order.length <= cap) {
    return [];
  }
  return order.slice(0, order.length - cap);
}

/** 列表保留上限裁剪：nf=true 最新在头（留前 cap 条）；false 最新在尾（留后 cap 条）。
 *  cap<=0 或 list 不足 = 原样。 */
export function atcTrimKeep(list: Object[], cap: number, newestFirst: boolean): Object[] {
  if (cap <= 0 || list.length <= cap) {
    return list;
  }
  if (newestFirst) {
    return list.slice(0, cap);
  }
  return list.slice(list.length - cap);
}

/** 分片：按字符切（每片 ≤ chunkChars）；空串 → 空数组（调用方走内联）。 */
export function atcShard(s: string, chunkChars: number): string[] {
  const n: number = s.length;
  if (n === 0 || n <= chunkChars) {
    return [s];
  }
  const out: string[] = [];
  for (let i = 0; i < n; i += chunkChars) {
    out.push(s.slice(i, i + chunkChars));
  }
  return out;
}

/** 合片：分片按序拼回（空数组 → ''）。 */
export function atcUnshard(parts: string[]): string {
  let s: string = '';
  for (let i = 0; i < parts.length; i++) {
    s += parts[i];
  }
  return s;
}

/** 数据类 → 每键列表条数上限（mission：消息每房 ≤500 / 事件 ≤200 / 其余 ≤50；
 *  wf=100 为业务 WF_PROJECT_CAP 同值，防缓存裁剪与列表业务上限打架）。 */
export function atcCapOf(cls: string): number {
  if (cls === 'msg') {
    return 500;
  }
  if (cls === 'wfev') {
    return 200;
  }
  if (cls === 'wf') {
    return 100;
  }
  return 50;
}

/** 数据类 → pruneAll 每类最多保留键数（键空间有界；按 ts 留最新）。 */
export function atcMaxKeysOf(cls: string): number {
  if (cls === 'search') {
    return 50;
  }
  if (cls === 'msg') {
    return 64;
  }
  if (cls === 'wfev') {
    return 32;
  }
  return 16;
}

/** 载荷列表裁剪（纯 JSON 操作）：data 为 JSON 对象串、list 为其数组字段名 →
 *  裁后重新序列化；list='' / 非对象 / 字段缺失或非数组 / JSON 非法 → 原样返回。 */
export function atcTrimPayload(data: string, list: string, cap: number, newestFirst: boolean): string {
  if (list.length === 0 || cap <= 0) {
    return data;
  }
  let obj: Object;
  try {
    obj = JSON.parse(data) as Object;
  } catch (e) {
    return data;
  }
  if (obj === null || obj === undefined || typeof obj !== 'object') {
    return data;
  }
  const rec: Record<string, Object> = obj as Record<string, Object>;
  const field: Object | undefined = rec[list];
  if (field === undefined || !Array.isArray(field)) {
    return data;
  }
  const arr: Object[] = field as Object[];
  if (arr.length <= cap) {
    return data;
  }
  const kept: Object[] = atcTrimKeep(arr, cap, newestFirst);
  rec[list] = kept;
  return JSON.stringify(rec);
}

/** 信封解析（纯）：合法 → {ts,etag,cursor,ttl,acct,cls,list,cap,nf,shards,s} 的
 *  Record；非法（非对象 / v≠1 / s 非字符串）→ null。nf 归一为 0/1 数字。 */
export function atcParseEnv(raw: string): Record<string, Object> | null {
  if (raw.length === 0) {
    return null;
  }
  let o: Object;
  try {
    o = JSON.parse(raw) as Object;
  } catch (e) {
    return null;
  }
  if (o === null || o === undefined || typeof o !== 'object' || Array.isArray(o)) {
    return null;
  }
  const r: Record<string, Object> = o as Record<string, Object>;
  if (r['v'] === undefined || Number(r['v']) !== 1) {
    return null;
  }
  const s: Object | undefined = r['s'];
  if (typeof s !== 'string') {
    return null;
  }
  const out: Record<string, Object> = {};
  const numFields: string[] = ['ts', 'ttl', 'cap', 'nf', 'shards'];
  for (let i = 0; i < numFields.length; i++) {
    const k: string = numFields[i];
    const v: Object | undefined = r[k];
    out[k] = typeof v === 'number' ? v as number : 0;
  }
  const strFields: string[] = ['etag', 'cursor', 'acct', 'cls', 'list'];
  for (let j = 0; j < strFields.length; j++) {
    const k: string = strFields[j];
    const v: Object | undefined = r[k];
    out[k] = typeof v === 'string' ? v as string : '';
  }
  out['s'] = s;
  return out;
}

/** 统计计数（纯）：s[i] += d，原数组返回。 */
export function atcBump(s: number[], i: number, d: number): number[] {
  s[i] = s[i] + d;
  return s;
}

// ───────────────────────── 对外类型 ─────────────────────────

export interface AtcMeta {
  ts: number;
  etag: string;
  cursor: string;
  ttlMs: number;
  cls: string;
  acct: string;
}

export interface AtcEntry {
  data: string;
  meta: AtcMeta;
}

export interface AtcResult {
  data: string;
  // true = 取数失败回退的旧值（UI 侧自行显示「已缓存」）
  stale: boolean;
}

export interface AtcFetchOutcome {
  data: string;
  // 增量游标（服务端支持时回填；空 = 沿用旧值）
  cursor: string;
  etag: string;
}

export interface AtcFetchOpts {
  ttlMs: number;
  // 取数器：入参 = 上次成功的 lastCursor/etag（服务端不支持增量的面忽略之，整包取）
  fetcher: (cursor: string, etag: string) => Promise<AtcFetchOutcome>;
  force?: boolean;
  acct?: string;
  cls?: string;
  // 载荷内列表字段名（保留上限裁剪目标；'' = 不裁）
  list?: string;
  // 列表最新在头（默认按 cls：msg/search 在头，wfev 在尾）
  newestFirst?: boolean;
  cap?: number;
  // 从取数结果中提取新 lastCursor（缺省 = outcome.cursor）
  cursorOf?: (data: string) => string;
  // 增量合并：prev 旧值 + next 增量 → 新值（服务端整包面不传）
  merge?: (prev: string, next: string) => string;
  // 致命错误（auth 失效 / 房间 404 等）：不回退旧值，原样抛出
  isFatal?: (err: AtcFetchError) => boolean;
}

export interface AtcSetOpts {
  ttlMs?: number;
  etag?: string;
  cursor?: string;
  acct?: string;
  cls?: string;
  list?: string;
  newestFirst?: boolean;
  cap?: number;
}

export interface AtcStats {
  hits: number;
  misses: number;
  staleHits: number;
  sets: number;
  evictions: number;
  setBytes: number;
  getBytes: number;
  // 单飞命中（复用同 key in-flight 的调用次数；口径见 S_DEDUP 注释）
  dedup: number;
  memKeys: number;
  memBytes: number;
}

export interface AtcPruneReport {
  trimmed: number;
  removed: number;
  removedBytes: number;
}

/** 取数器异常（code 供 isFatal 分档：'auth' / 'not_found' / 'net' / …） */
export class AtcFetchError extends Error {
  code: string = '';

  constructor(code: string, detail: string) {
    super(detail.length > 0 ? detail : code);
    this.name = 'AtcFetchError';
    this.code = code;
  }
}

// pruneAll 内部：owner 键解析结果（模块级声明——ArkTS 函数体内不声明 interface）
interface AtcOwnerInfo {
  key: string;
  env: Record<string, Object>;
  ts: number;
  cls: string;
  shards: number;
}

// ───────────────────────── 模块状态 ─────────────────────────

let prefs: preferences.Preferences | null = null;
let prefsFailed: boolean = false;
let booted: boolean = false;
let pruneArmed: boolean = false;
// L1：插入序 Map（首 = 最旧）
const mem: Map<string, string> = new Map();
let memBytes: number = 0;
let sArr: number[] = [0, 0, 0, 0, 0, 0, 0, 0];

function memBytesOf(v: string): number {
  return v.length;
}

/** 首用即启动（幂等）：boot hilog 一次 + 30s 后低优先级 pruneAll。 */
export function atcEnsure(): void {
  if (booted) {
    return;
  }
  booted = true;
  hilog.info(LOG_DOMAIN, LOG_TAG,
    'cache140 boot: L1 mem cap=128/2MiB L2 prefs(atc) shard<=200KB; caps msg=500 wfev=200 wf=100 other=50; maxKeys search=50 msg=64 wfev=32 other=16');
  armPrune();
}

function armPrune(): void {
  if (pruneArmed) {
    return;
  }
  pruneArmed = true;
  setTimeout((): void => {
    void atcPruneAll();
  }, PRUNE_DELAY_MS);
}

/** 惰性取 prefs 库；未就绪/失败 → null（静默降级，同 AtCacheStore 纪律）。 */
async function atcPrefs(): Promise<preferences.Preferences | null> {
  if (prefs !== null) {
    return prefs;
  }
  if (prefsFailed) {
    return null;
  }
  const ctx = getCoreContext();
  if (ctx === null) {
    return null;
  }
  try {
    prefs = await preferences.getPreferences(ctx, PREFS_NAME);
    return prefs;
  } catch (e) {
    prefsFailed = true;
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'prefs open FAIL → 降级纯网络: %{public}s', errMsg(e as Error));
    return null;
  }
}

// ───────────────────────── L1 内存（LRU） ─────────────────────────

function memTouch(key: string): void {
  if (mem.has(key)) {
    const v: string | undefined = mem.get(key);
    if (v === undefined) {
      return;
    }
    mem.delete(key);
    mem.set(key, v);
  }
}

function memPut(key: string, v: string): void {
  // 覆盖写（atcSet 热键重写是常态）：旧值字节先扣，否则 memBytes 只增不减、
  // 会提前触发 2MiB 兜底逐出（fullcheck-141 C-4 审计）
  const prev: string | undefined = mem.get(key);
  if (prev !== undefined) {
    memBytes -= memBytesOf(prev);
  }
  memTouch(key);
  mem.set(key, v);
  memBytes += memBytesOf(v);
  // LRU 逐出（键数优先，字节兜底）
  const keys: string[] = [];
  mem.forEach((v: string, k: string): void => {
    keys.push(k);
  });
  const evictKeys: string[] = atcLruEvict(keys, MEM_MAX_ENTRIES);
  for (let i = 0; i < evictKeys.length; i++) {
    const old: string | undefined = mem.get(evictKeys[i]);
    if (old !== undefined) {
      memBytes -= memBytesOf(old);
    }
    mem.delete(evictKeys[i]);
    atcBump(sArr, S_EVICT, 1);
  }
  if (memBytes > MEM_MAX_BYTES) {
    const keys2: string[] = [];
    mem.forEach((v: string, k: string): void => {
      keys2.push(k);
    });
    const evict2: string[] = atcLruEvict(keys2, Math.max(1, Math.floor(MEM_MAX_ENTRIES / 2)));
    for (let j = 0; j < evict2.length; j++) {
      const old2: string | undefined = mem.get(evict2[j]);
      if (old2 !== undefined) {
        memBytes -= memBytesOf(old2);
      }
      mem.delete(evict2[j]);
      atcBump(sArr, S_EVICT, 1);
    }
  }
}

function memDrop(key: string): void {
  const old: string | undefined = mem.get(key);
  if (old !== undefined) {
    memBytes -= memBytesOf(old);
  }
  mem.delete(key);
}

// ───────────────────────── 信封读写（L2） ─────────────────────────

function ownerKey(key: string): string {
  return KEY_PREFIX + key;
}

function shardKey(key: string, i: number): string {
  return ownerKey(key) + ':p' + i;
}

/** 读完整条目：L1 → L2（分片拼回）；任何失败/缺键 → null（静默）。 */
export async function atcGet(key: string): Promise<AtcEntry | null> {
  atcEnsure();
  const mk: string = ownerKey(key);
  const inMem: string | undefined = mem.get(mk);
  let raw: string;
  if (inMem !== undefined) {
    raw = inMem;
  } else {
    raw = await sqlBackendGet(mk);
    if (raw.length === 0) {
      return null;
    }
  }
  const env: Record<string, Object> | null = atcParseEnv(raw);
  if (env === null) {
    return null;
  }
  let s: string = String(env['s']);
  const shards: number = Number(env['shards']);
  if (shards > 0) {
    const store2 = await atcPrefs();
    if (store2 === null) {
      return null;
    }
    const parts: string[] = [];
    let okShards: boolean = true;
    for (let i = 0; i < shards; i++) {
      try {
        const pv: preferences.ValueType = await store2.get(shardKey(key, i), '');
        if (typeof pv !== 'string') {
          okShards = false;
          break;
        }
        parts.push(pv);
      } catch (e) {
        okShards = false;
        break;
      }
    }
    if (!okShards) {
      return null; // 分片残缺 = 视为无缓存（下次取数整包重写）
    }
    s = atcUnshard(parts);
  }
  const meta: AtcMeta = {
    ts: Number(env['ts']),
    etag: String(env['etag']),
    cursor: String(env['cursor']),
    ttlMs: Number(env['ttl']),
    cls: String(env['cls']),
    acct: String(env['acct'])
  };
  const entry: AtcEntry = { data: s, meta: meta };
  // 回填 L1（存原始信封串，touch 挪尾）
  memPut(mk, raw);
  atcBump(sArr, S_GETB, s.length);
  return entry;
}

/** 写完整条目（成功路径专用）：列表 cap 裁剪 → 信封（分片）→ L1+L2。 */
export async function atcSet(key: string, data: string, opts?: AtcSetOpts): Promise<void> {
  atcEnsure();
  const o: AtcSetOpts = opts !== undefined ? opts : {};
  const cls: string = o.cls !== undefined ? o.cls : 'other';
  const cap: number = o.cap !== undefined ? o.cap : atcCapOf(cls);
  const list: string = o.list !== undefined ? o.list : '';
  const nf: boolean = o.newestFirst !== undefined ? o.newestFirst : (cls === 'msg' || cls === 'search');
  const trimmed: string = atcTrimPayload(data, list, cap, nf);
  const envObj: Record<string, Object> = {
    'v': 1,
    'ts': Date.now(),
    'etag': o.etag !== undefined ? o.etag : '',
    'cursor': o.cursor !== undefined ? o.cursor : '',
    'ttl': o.ttlMs !== undefined ? o.ttlMs : 0,
    'acct': o.acct !== undefined ? o.acct : '',
    'cls': cls,
    'list': list,
    'cap': cap,
    'nf': nf ? 1 : 0,
    'shards': 0,
    's': trimmed
  };
  let envJson: string = JSON.stringify(envObj);
  const payload: string = trimmed;
  // SQLite 单行存完整值：不再分片（分片是 preferences 整文件重写的补丁，已随后端切换退役）
  const mkSet: string = ownerKey(key);
  void sqlBackendSet(mkSet, envJson);
  memPut(mkSet, envJson);
  atcBump(sArr, S_SETS, 1);
  atcBump(sArr, S_SETB, trimmed.length);
}

async function atcWriteOwner(mk: string, envJson: string): Promise<void> {
  const store = await atcPrefs();
  if (store === null) {
    return;
  }
  try {
    await store.put(mk, envJson);
    await store.flush();
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'set FAIL key=%{public}s: %{public}s', mk, errMsg(e as Error));
  }
}

async function atcWriteShards(key: string, parts: string[]): Promise<boolean> {
  const store = await atcPrefs();
  if (store === null) {
    return false;
  }
  try {
    for (let i = 0; i < parts.length; i++) {
      await store.put(shardKey(key, i), parts[i]);
    }
    await store.flush();
    return true;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'shards FAIL key=%{public}s: %{public}s', key, errMsg(e as Error));
    return false;
  }
}

/** 删键（owner + 分片）+ 逐出 L1。 */
export async function atcDelete(key: string): Promise<void> {
  if (atcSqlMode()) {
    await sqlBackendDelete(ownerKey(key));
  }
  atcEnsure();
  const mk: string = ownerKey(key);
  const store = await atcPrefs();
  if (store !== null) {
    let shards: number = 0;
    try {
      const v: preferences.ValueType = await store.get(mk, '');
      if (typeof v === 'string') {
        const env: Record<string, Object> | null = atcParseEnv(v);
        if (env !== null) {
          shards = Number(env['shards']);
        }
      }
    } catch (e) {
      // 读失败按 0 分片处理（owner 照删）
    }
    try {
      await store.delete(mk);
      for (let i = 0; i < shards; i++) {
        await store.delete(shardKey(key, i));
      }
      await store.flush();
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'delete FAIL key=%{public}s: %{public}s', key, errMsg(e as Error));
    }
  }
  memDrop(mk);
}

/** 逐出 L1（连接切换等：盘上保留，仅内存作废）。 */
export function atcInvalidate(key: string): void {
  memDrop(ownerKey(key));
}

// ───────────────────────── getOrFetch（单飞） ─────────────────────────

// 单飞 in-flight 表：普通 / force 各一张（force 不被普通在飞请求钉住，
// force 只跳过新鲜缓存读取；force 与 force 之间合并）。
const inflight: Map<string, Promise<AtcResult>> = new Map();
const inflightForce: Map<string, Promise<AtcResult>> = new Map();

/** 统一取数语义（见文件头）：新鲜直返 / 过期增量取 / 失败回退旧值标 stale。
 *  单飞：同 key 并发直接返回在飞 promise（第 N−1 个起的调用方复用发起者的
 *  请求）；force 不与普通共享 in-flight（force 只与 force 合并）。
 *  in-flight 条目经 finally 清除（成功/失败都清，失败后允许下次重试）。 */
export async function atcGetOrFetch(key: string, opts: AtcFetchOpts): Promise<AtcResult> {
  atcEnsure();
  const force: boolean = opts.force === true;
  const slot: Map<string, Promise<AtcResult>> = force ? inflightForce : inflight;
  const existing: Promise<AtcResult> | undefined = slot.get(key);
  if (existing !== undefined) {
    // 单飞命中：stats 只在此计 S_DEDUP（发起者的 miss/hit/stale 由
    // atcFetchOnce 计一次，不双计）
    atcBump(sArr, S_DEDUP, 1);
    return existing;
  }
  const tracked: Promise<AtcResult> = atcFetchOnce(key, opts).finally((): void => {
    // 成功/失败一律清 in-flight 条目（失败可重试；同 consoleTryRelogin 口径）
    slot.delete(key);
  });
  slot.set(key, tracked);
  return tracked;
}

/** 单飞体（atcGetOrFetch 入口做入口去重）：原取数流程，语义不变。 */
async function atcFetchOnce(key: string, opts: AtcFetchOpts): Promise<AtcResult> {
  const prev: AtcEntry | null = await atcGet(key);
  const force: boolean = opts.force === true;
  if (prev !== null && !force && atcIsFresh(Date.now(), prev.meta.ts, opts.ttlMs)) {
    atcBump(sArr, S_HITS, 1);
    // 字节已在 atcGet 计入 S_GETB，此处只计 hits（同 atcCountHit 口径，防双计）
    const hit: AtcResult = { data: prev.data, stale: false };
    return hit;
  }
  atcBump(sArr, S_MISSES, 1);
  const fetcher = opts.fetcher;
  let outcome: AtcFetchOutcome;
  try {
    outcome = await fetcher(prev !== null ? prev.meta.cursor : '',
      prev !== null ? prev.meta.etag : '');
  } catch (e) {
    const err: AtcFetchError = e instanceof AtcFetchError
      ? e as AtcFetchError : new AtcFetchError('net', e instanceof Error ? (e as Error).message : String(e));
    const fatal: boolean = opts.isFatal !== undefined && opts.isFatal(err);
    if (prev !== null && !fatal) {
      atcBump(sArr, S_STALE, 1);
      // 字节已在 atcGet 计入 S_GETB，此处只计 stale（防双计）
      const stale: AtcResult = { data: prev.data, stale: true };
      return stale;
    }
    throw err;
  }
  let nextData: string = outcome.data;
  if (opts.merge !== undefined && prev !== null) {
    nextData = opts.merge(prev.data, outcome.data);
  }
  let cursor: string = outcome.cursor !== undefined ? outcome.cursor : (prev !== null ? prev.meta.cursor : '');
  if (opts.cursorOf !== undefined) {
    const c2: string = opts.cursorOf(nextData);
    if (c2.length > 0) {
      cursor = c2;
    }
  }
  const setOpts: AtcSetOpts = {
    ttlMs: opts.ttlMs,
    etag: outcome.etag !== undefined ? outcome.etag : (prev !== null ? prev.meta.etag : ''),
    cursor: cursor,
    acct: opts.acct,
    cls: opts.cls,
    list: opts.list,
    newestFirst: opts.newestFirst,
    cap: opts.cap
  };
  await atcSet(key, nextData, setOpts);
  const fresh: AtcResult = { data: nextData, stale: false };
  return fresh;
}

// ───────────────────────── 存储控制 ─────────────────────────

/** 全局裁剪（低优先级）：① 每键列表 cap 复裁；② 每类键数超限按 ts 留最新、
 *  删最旧（owner+分片）；③ L1 复位（重读后自然收敛）。 */
export async function atcPruneAll(): Promise<AtcPruneReport> {
  atcEnsure();
  const report: AtcPruneReport = { trimmed: 0, removed: 0, removedBytes: 0 };
  const store = await atcPrefs();
  if (store === null) {
    return report;
  }
  let all: Record<string, preferences.ValueType>;
  try {
    all = await store.getAll() as Record<string, preferences.ValueType>;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'pruneAll getAll FAIL: %{public}s', errMsg(e as Error));
    return report;
  }
  // 第一遍：解析所有 `atc:` 键的信封（分片键的载荷切片通常解析不出合法信封，
  // 但为严谨起见第二遍按 owner 的 shards 数显式排除）
  const parsed: AtcOwnerInfo[] = [];
  const names: string[] = Object.keys(all);
  for (let i = 0; i < names.length; i++) {
    const n: string = names[i];
    if (n.indexOf(KEY_PREFIX) !== 0) {
      continue;
    }
    const v: preferences.ValueType = all[n];
    if (typeof v !== 'string') {
      continue;
    }
    const env: Record<string, Object> | null = atcParseEnv(v);
    if (env === null) {
      continue;
    }
    const info: AtcOwnerInfo = {
      key: n,
      env: env,
      ts: Number(env['ts']),
      cls: String(env['cls']),
      shards: Number(env['shards'])
    };
    parsed.push(info);
  }
  // 第二遍：owner = 解析成功且不被任何 owner 声明为分片
  const shardSet: Record<string, boolean> = {};
  for (let q = 0; q < parsed.length; q++) {
    for (let sIdx = 0; sIdx < parsed[q].shards; sIdx++) {
      shardSet[parsed[q].key + ':p' + sIdx] = true;
    }
  }
  const owners: AtcOwnerInfo[] = [];
  for (let r = 0; r < parsed.length; r++) {
    if (shardSet[parsed[r].key] === undefined) {
      owners.push(parsed[r]);
    }
  }
  // ① 每键列表 cap 复裁（ts 不变——裁剪不改新鲜度）
  for (let a = 0; a < owners.length; a++) {
    const oi: AtcOwnerInfo = owners[a];
    const list: string = String(oi.env['list']);
    const cap: number = Number(oi.env['cap']);
    const nf: boolean = Number(oi.env['nf']) === 1;
    if (list.length === 0) {
      continue;
    }
    let s: string = String(oi.env['s']);
    if (oi.shards > 0) {
      const parts: string[] = [];
      let okAll: boolean = true;
      for (let p = 0; p < oi.shards; p++) {
        try {
          const pv: preferences.ValueType = await store.get(oi.key + ':p' + p, '');
          if (typeof pv !== 'string') {
            okAll = false;
            break;
          }
          parts.push(pv);
        } catch (e) {
          okAll = false;
          break;
        }
      }
      if (!okAll) {
        continue; // 分片残缺：复裁跳过（下次成功写入整包重写）
      }
      s = atcUnshard(parts);
    }
    const trimmed: string = atcTrimPayload(s, list, cap, nf);
    if (trimmed === s) {
      continue;
    }
    // 清旧分片（若有）
    for (let d = 0; d < oi.shards; d++) {
      try {
        await store.delete(oi.key + ':p' + d);
      } catch (e) {
        // 残留分片删除失败不阻断
      }
    }
    oi.env['list'] = list;
    oi.env['cap'] = cap;
    oi.env['nf'] = nf ? 1 : 0;
    if (trimmed.length > SHARD_CHARS) {
      const parts2: string[] = atcShard(trimmed, SHARD_CHARS);
      oi.env['s'] = '';
      oi.env['shards'] = parts2.length;
      const envJson: string = JSON.stringify(oi.env);
      if (await atcWriteShards(oi.key.slice(KEY_PREFIX.length), parts2)) {
        await atcWriteOwner(oi.key, envJson);
        memDrop(oi.key);
        report.trimmed++;
      } else {
        // 分片写失败：owner 未改盘（内存态回滚）
        oi.env['s'] = s;
        oi.env['shards'] = 0;
      }
    } else {
      oi.env['s'] = trimmed;
      oi.env['shards'] = 0;
      const envJson: string = JSON.stringify(oi.env);
      await atcWriteOwner(oi.key, envJson);
      memDrop(oi.key);
      report.trimmed++;
    }
  }
  // ② 每类键数上限（按 ts 升序删最旧；owner + 分片同删）
  const byCls: Record<string, AtcOwnerInfo[]> = {};
  for (let b = 0; b < owners.length; b++) {
    const cls2: string = owners[b].cls.length > 0 ? owners[b].cls : 'other';
    const bucket: AtcOwnerInfo[] | undefined = byCls[cls2];
    if (bucket === undefined) {
      byCls[cls2] = [owners[b]];
    } else {
      bucket.push(owners[b]);
    }
  }
  const clsNames: string[] = Object.keys(byCls);
  for (let c = 0; c < clsNames.length; c++) {
    const cls3: string = clsNames[c];
    const bucket2: AtcOwnerInfo[] = byCls[cls3];
    const maxK: number = atcMaxKeysOf(cls3);
    if (bucket2.length <= maxK) {
      continue;
    }
    bucket2.sort((x: AtcOwnerInfo, y: AtcOwnerInfo): number => x.ts - y.ts);
    const dropN: number = bucket2.length - maxK;
    for (let d2 = 0; d2 < dropN; d2++) {
      const victim: AtcOwnerInfo = bucket2[d2];
      try {
        await store.delete(victim.key);
        for (let sd = 0; sd < victim.shards; sd++) {
          await store.delete(victim.key + ':p' + sd);
        }
        await store.flush();
        memDrop(victim.key);
        report.removed++;
        report.removedBytes += String(victim.env['s']).length;
      } catch (e) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'pruneAll remove FAIL key=%{public}s: %{public}s',
          victim.key, errMsg(e as Error));
      }
    }
  }
  hilog.info(LOG_DOMAIN, LOG_TAG, 'pruneAll done: trimmed=%{public}d removed=%{public}d bytes=%{public}d',
    report.trimmed, report.removed, report.removedBytes);
  return report;
}

/** 登出/移除账号清理（ConnectionStore.clearConnection / AccountStore.removeAccount 钩子）：
 *  acct = 存储作用域（serverKey:mxid）；删 envelope.acct 归属的全部键（SQLite kv + 旧 prefs），
 *  并同步清 L1 内存（否则登出后同会话仍可从内存读到旧账号数据）。 */
export async function atcClearAccount(acct: string): Promise<void> {
  atcEnsure();
  if (acct.length === 0) {
    return;
  }
  // SQLite kv（atcache_v2.db 加密库）：按 envelope.acct 精确匹配（键里 acct 经 atcKey 归一，
  // 不能再用前缀拼；逐行解析 envelope 精确删除并清 L1）。
  try {
    const rows: AtcKvRow[] = await kvListByPrefix('atc:');
    for (const row of rows) {
      const env: Record<string, Object> | null = atcParseEnv(row.value);
      if (env !== null && String(env['acct']) === acct) {
        await kvDelete(row.key);
        memDrop(row.key);
      }
    }
  } catch (e) {
    // 缓存清理失败不阻塞登出（与 AtCacheStore 静默降级同纪律）
  }
  const store = await atcPrefs();
  if (store === null) {
    return;
  }
  let all: Record<string, preferences.ValueType>;
  try {
    all = await store.getAll() as Record<string, preferences.ValueType>;
  } catch (e) {
    return;
  }
  const names: string[] = Object.keys(all);
  for (let i = 0; i < names.length; i++) {
    const n: string = names[i];
    const v: preferences.ValueType = all[n];
    if (typeof v !== 'string') {
      continue;
    }
    const env: Record<string, Object> | null = atcParseEnv(v);
    if (env === null || String(env['acct']) !== acct) {
      continue;
    }
    const shards: number = Number(env['shards']);
    try {
      await store.delete(n);
      for (let sIdx = 0; sIdx < shards; sIdx++) {
        await store.delete(n + ':p' + sIdx);
      }
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'clearAccount FAIL key=%{public}s: %{public}s', n, errMsg(e as Error));
    }
    memDrop(n);
  }
  try {
    await store.flush();
  } catch (e) {
    // flush 失败不阻断登出
  }
}

/** 换部署/换控制器（连接地址集变化）：清全部 atc 缓存（SQLite 键 + preferences 旧键）。
 *  同部署切账号不走这里（旧账号缓存按 acct 保留，供多账号切换铺路）。 */
export async function atcClearAll(): Promise<void> {
  atcEnsure();
  try {
    await kvDeleteByPrefix('atc:');
  } catch (e) {
    // 缓存清理失败不阻塞切换（与 atcClearAccount 同纪律）
  }
  const store = await atcPrefs();
  if (store === null) {
    mem.clear();
    return;
  }
  let all: Record<string, preferences.ValueType>;
  try {
    all = await store.getAll() as Record<string, preferences.ValueType>;
  } catch (e) {
    mem.clear();
    return;
  }
  const names: string[] = Object.keys(all);
  for (let i = 0; i < names.length; i++) {
    const n: string = names[i];
    if (!n.startsWith(KEY_PREFIX)) {
      continue;
    }
    const v: preferences.ValueType = all[n];
    let shards: number = 0;
    if (typeof v === 'string') {
      const env: Record<string, Object> | null = atcParseEnv(v);
      if (env !== null) {
        const sh: Object = env['shards'];
        shards = typeof sh === 'number' ? sh as number : 0;
      }
    }
    try {
      await store.delete(n);
      for (let sIdx = 0; sIdx < shards; sIdx++) {
        await store.delete(n + ':p' + sIdx);
      }
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'clearAll FAIL key=%{public}s: %{public}s', n, errMsg(e as Error));
    }
    memDrop(n);
  }
  mem.clear();
  try {
    await store.flush();
  } catch (e) {
    // flush 失败不阻塞
  }
}

// ───────────────────────── 可观测 ─────────────────────────

export function atcStats(): AtcStats {
  let mb: number = 0;
  mem.forEach((v: string): void => {
    mb += v.length;
  });
  const st: AtcStats = {
    hits: sArr[S_HITS],
    misses: sArr[S_MISSES],
    staleHits: sArr[S_STALE],
    sets: sArr[S_SETS],
    evictions: sArr[S_EVICT],
    setBytes: sArr[S_SETB],
    getBytes: sArr[S_GETB],
    dedup: sArr[S_DEDUP],
    memKeys: mem.size,
    memBytes: mb
  };
  return st;
}

/** 新鲜命中计数（atcGet+atcIsFresh 直读面用）：新鲜命中实际向调用方交回时各调一次。
 *  字节已由 atcGet 计入 S_GETB，此处只计 hits，避免双计字节。 */
export function atcCountHit(): void {
  atcBump(sArr, S_HITS, 1);
}

// ── 启动后 housekeeping（EntryAbility.onCreate 调一次）──
// pruneAll（每类保留上限：msg ≤500/房、wfev ≤200、wf ≤100、其余 ≤50，
// 按 ts 保最新）低优先级 fire-and-forget，不阻启动；内部失败自带 hilog
// warn 静默（启动期清理纪律一致）。与 atcEnsure 首用 arm 的
// 30s prune 不冲突（pruneAll 幂等，重复跑只多扫一遍）。
// hilog 一次（tag AtCache）输出 cacheStats（命中/未命中/陈旧命中/单飞/
// 写入/驱逐/字节/键数）。计数器是进程内的，冷启动 onCreate 时点为零基线
// （本会话起点）；atcEnsure 的 boot 行是能力声明，此行是数据。
let startupHousekeepingDone: boolean = false;

export function atcStartupHousekeeping(): void {
  if (startupHousekeepingDone) {
    return;
  }
  startupHousekeepingDone = true;
  try {
    const st: AtcStats = atcStats();
    hilog.info(LOG_DOMAIN, LOG_TAG,
      'startup stats: hits=%{public}d misses=%{public}d stale=%{public}d dedup=%{public}d sets=%{public}d evict=%{public}d setB=%{public}d getB=%{public}d keys=%{public}d memB=%{public}d',
      st.hits, st.misses, st.staleHits, st.dedup, st.sets, st.evictions, st.setBytes, st.getBytes, st.memKeys, st.memBytes);
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'startup stats FAIL: %{public}s', errMsg(e as Error));
  }
  void atcPruneAll();
}
