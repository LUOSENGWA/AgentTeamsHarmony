/*
 * 工作台二级页「缓存 + 增量」公共件（不打地鼠：一个模块 + 六页统一接线）。
 *
 * 设计口径：
 *   1) 首屏先出本地缓存，再后台刷新（stale-while-revalidate / SWR）；
 *   2) 按游标 / updated_since 增量拉取，无服务端增量能力的做「局部合并 + 差分」(mergeById)；
 *   3) 删除项同步移除不残留（减量 / pruneById）；
 *   4) 请求去重 / 合并 + 失败退避重试（in-flight 去重 + backoffMs，复用各页既有 AtPoller）；
 *   5) 低带宽：保留既有列表分页（Audit cursor）/ 按需懒加载。
 *
 * 分两层：
 *   - 纯逻辑（swrKey / backoffMs / isFresh / mergeById / pruneById）：无 ArkUI/OS import、
 *     函数体仅用 primitives + Record，可被 node 自测抽出行为验证。
 *   - SwrBlob：kv 后端持久化（复用 AtCacheStore.kv，键 wb:{page}:{acct}[:{sub}]，登出经
 *     accountClearAll 的 `LIKE %:{acct}%` 按账号清）+ 内存 in-flight 去重 + 每键退避计数。
 *
 * 降级纪律（同 AtCacheStore）：库未就绪 / 读写失败 → 静默 no-op，回落网络路径，不阻 UI。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { kvGet, kvSet, kvDelete } from '../db/AtCacheStore';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atSwr';

// ───────────────────────── 纯逻辑（node 可抽测） ─────────────────────────
// 约定：函数体只用 primitives + Record<string,...>，局部标注限定在可正则剥离的形态
//（: T[] / : Record<string, number> / : string[] / : number / : string / : boolean / : Object），
// 便于自测抽函数体 new Function 验证；勿在体内用 new X<T>() 带型参的集合（会破坏 JS 可执行性）。
// mergeById/pruneById 走泛型 + idOf 取键回调：对任意对象数组（AuditEvent[] 等）按业务键做增量合并/减量移除。

// 去重 / 缓存键归一化：parts 用双冒号连接，段内单冒号转下划线（消歧，acct/子键含冒号也不撞）
export function swrKey(parts: string[]): string {
  const out: string[] = [];
  for (const p of parts) {
    out.push(String(p).replace(/:/g, '_'));
  }
  return out.join('::');
}

// 失败退避：baseMs * 2^(attempt-1)，封顶 maxMs；attempt<=0 返回 baseMs
export function backoffMs(attempt: number, baseMs: number, maxMs: number): number {
  if (attempt <= 0) {
    return baseMs;
  }
  const v: number = baseMs * Math.pow(2, attempt - 1);
  return v < maxMs ? v : maxMs;
}

// SWR 新鲜度：ts 有效且 age 落在 [0, maxAgeMs) 内才新鲜（缓存未过期可跳过重取）
export function isFresh(nowMs: number, ts: number, maxAgeMs: number): boolean {
  if (ts <= 0) {
    return false;
  }
  const age: number = nowMs - ts;
  return age >= 0 && age < maxAgeMs;
}

// 增量合并（局部合并 + 差分）：以 idOf(item) 为键，prev 保序为底；next 命中则原位更新、未命中则追加。
// 语义 = 「多加少改」，不做删除（删除走 pruneById，仅在权威全量时调用）→ 部分拉取零误删。
export function mergeById<T>(prev: T[], next: T[], idOf: (item: T) => string): T[] {
  const out: T[] = [];
  const idxOf: Record<string, number> = {};
  for (let i = 0; i < prev.length; i++) {
    out[i] = prev[i];
    idxOf[idOf(prev[i])] = i;
  }
  for (let j = 0; j < next.length; j++) {
    const key: string = idOf(next[j]);
    const at: number = idxOf[key];
    if (at !== undefined) {
      out[at] = next[j];
    } else {
      out.push(next[j]);
      idxOf[key] = out.length - 1;
    }
  }
  return out;
}

// 减量移除：仅当权威全量（非分页 append）到手时调用——list 中 idOf 不在 present 内的行移除，
// 避免服务端已删项在本地缓存残留。present = 本批权威全量里出现过的键集合。
export function pruneById<T>(list: T[], present: string[], idOf: (item: T) => string): T[] {
  const keep: Record<string, number> = {};
  for (let i = 0; i < present.length; i++) {
    keep[present[i]] = 1;
  }
  const out: T[] = [];
  for (let j = 0; j < list.length; j++) {
    if (keep[idOf(list[j])] !== undefined) {
      out.push(list[j]);
    }
  }
  return out;
}

// ───────────────────────── SwrBlob（kv 后端 + 去重 + 退避） ─────────────────────────

export interface SwrBlobEntry {
  ts: number;   // 写入时间戳（ms），喂 isFresh 判新鲜
  s: string;    // 页面主 payload 的 JSON 串（各页按 JsonUtil 口径自行重建 typed 状态）
}

const DEFAULT_BASE_MS: number = 1000;
const DEFAULT_MAX_MS: number = 30000;

export class SwrBlob {
  // 每实例 = 每页一份；in-flight 去重 + 每键退避计数（内存态，进页建、离页弃）
  private inFlight: Record<string, boolean> = {};
  private attempts: Record<string, number> = {};

  // kv 键：含 `:{acct}` 段，登出 accountClearAll 的 LIKE %:{acct}% 可清
  private kkey(page: string, acct: string, sub: string): string {
    return 'wb:' + page + ':' + acct + (sub ? ':' + sub : '');
  }

  // 读缓存：返回 {ts, s}；键缺 / 库未就绪 / 解析失败 → null（页面据此回落网络路径）
  async load(page: string, acct: string, sub: string): Promise<SwrBlobEntry | null> {
    try {
      const raw: string = await kvGet(this.kkey(page, acct, sub));
      if (raw.length === 0) {
        return null;
      }
      const o: Object = JSON.parse(raw) as Object;
      if (o === null || o === undefined || typeof o !== 'object') {
        return null;
      }
      const rec: Record<string, Object> = o as Record<string, Object>;
      const s: Object = rec['s'];
      if (typeof s !== 'string') {
        return null;
      }
      const ts: Object = rec['ts'];
      return { ts: typeof ts === 'number' ? ts as number : 0, s: s as string };
    } catch (e) {
      hilog.debug(LOG_DOMAIN, LOG_TAG, 'swr load no-op: %{public}s', (e as Error).message);
      return null;
    }
  }

  // 写缓存：存 {ts, s} 信封；写失败静默（不阻 UI）。成功即复位该键退避计数。
  async save(page: string, acct: string, sub: string, payloadJson: string): Promise<void> {
    if (payloadJson.length === 0) {
      return;
    }
    const env: string = JSON.stringify({ ts: Date.now(), s: payloadJson });
    await kvSet(this.kkey(page, acct, sub), env);
    this.attempts[this.kkey(page, acct, sub)] = 0;
  }

  // 本账号本组清缓存（如手动「清除缓存」/ 登出前）：仅删 wb:{page}:{acct} 前缀已知子键
  async clear(page: string, acct: string, subs: string[]): Promise<void> {
    for (const sub of subs) {
      try {
        await kvDelete(this.kkey(page, acct, sub));
      } catch (e) {
        hilog.debug(LOG_DOMAIN, LOG_TAG, 'swr clear no-op: %{public}s', (e as Error).message);
      }
    }
  }

  // ── 去重：beginDedupe 返回 true = 本键当前无在途请求（应发请求）；false = 已有在途（合并，跳过）──
  beginDedupe(key: string): boolean {
    if (this.inFlight[key] === true) {
      return false;
    }
    this.inFlight[key] = true;
    return true;
  }

  endDedupe(key: string): void {
    this.inFlight[key] = false;
  }

  // ── 退避：失败累加计数并返回本次等待 ms；成功复位 ──
  nextBackoffMs(key: string, baseMs: number, maxMs: number): number {
    const cur: number = this.attempts[key] !== undefined ? this.attempts[key] : 0;
    this.attempts[key] = cur + 1;
    return backoffMs(cur + 1, baseMs > 0 ? baseMs : DEFAULT_BASE_MS, maxMs > 0 ? maxMs : DEFAULT_MAX_MS);
  }

  resetBackoff(key: string): void {
    this.attempts[key] = 0;
  }
}
