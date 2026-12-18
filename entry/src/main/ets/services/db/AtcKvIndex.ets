/*
 * kv 表 atc 前缀索引 —— 缓存层 L2 迁出 preferences('atc') 后的前缀读写原语：
 * 每条目一行，按前缀 列举 / 计数 / 清除（薄层）。
 *
 * 契约：无缓存、无 JSON 解析、无业务逻辑 —— 信封结构、键归一（cacheStore.atcKey
 * cacheStore.ets:71）、保留策略仍归缓存层；本文件只操作 atcache.db 的 kv 表
 * （DDL AtDb.ets:39），经 dbStore()（AtDb.ets:121）取库，不引 AtCacheStore
 * （避免 db→cache→db 环）。
 *
 * 降级语义（复刻 AtCacheStore.active AtCacheStore.ets:94）：dbStore() 为 null
 * （未初始化/开库失败）→ list [] / count 0 / upsert、delete 静默 no-op，绝不抛；
 * 单次读写失败 hilog.warn 吞掉（fire-and-forget，不阻 UI）。
 *
 * LIKE 纪律：key LIKE ? ESCAPE '\' —— 前缀先转义 \ % _（口径同
 * AtCacheStore.accountClearAll AtCacheStore.ets:568，并补转义转义符自身），
 * 含 %/_ 的键不会加宽匹配；末尾 % 为唯一通配（仅匹配后缀）。
 * 读纪律（HarmonyOS 已知限制，同 AtCacheStore 头注）：INTEGER 列 getLong、
 * TEXT 列 getString；ResultSet 必 close。
 */

import { relationalStore } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { dbStore } from './AtDb';
import { errMsg } from '../ErrorText';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atcKv';

/** kv 一行（atc 条目；value 为原始信封/分片串，由缓存层解析）。 */
export class AtcKvRow {
  key: string = '';
  value: string = '';
  updatedAt: number = 0;
}

// 降级态：store 未就绪 → 静默 no-op（至多一条 debug），复刻 AtCacheStore.active
function active(fn: string): relationalStore.RdbStore | null {
  const store: relationalStore.RdbStore | null = dbStore();
  if (store === null) {
    hilog.debug(LOG_DOMAIN, LOG_TAG, 'db not ready, no-op: %{public}s', fn);
  }
  return store;
}

// LIKE 元字符转义：先 \（转义符自身），再 % _；转义后仅调用方追加的末尾 % 作通配。
function escapeLike(s: string): string {
  return s.replace(/\\/g, '\\\\').replace(/%/g, '\\%').replace(/_/g, '\\_');
}

/** 前缀列举（updated_at 升序）；库未就绪 / 查询失败 → []。 */
export async function kvListByPrefix(prefix: string): Promise<AtcKvRow[]> {
  const store: relationalStore.RdbStore | null = active('kvListByPrefix');
  if (store === null) {
    return [];
  }
  try {
    const rs: relationalStore.ResultSet = await store.querySql(
      "SELECT key, value, updated_at FROM kv WHERE key LIKE ? ESCAPE '\\' ORDER BY updated_at ASC",
      [escapeLike(prefix) + '%']);
    const out: AtcKvRow[] = [];
    while (rs.goToNextRow()) {
      const row: AtcKvRow = new AtcKvRow();
      row.key = rs.getString(0);
      row.value = rs.getString(1);
      row.updatedAt = rs.getLong(2);
      out.push(row);
    }
    rs.close();
    return out;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'kvListByPrefix FAIL: %{public}s', errMsg(e as Error));
    return [];
  }
}

/** 插入或整行替换 + updated_at=Date.now() 戳（镜像 AtCacheStore.kvSet :144）；降级态 no-op。 */
export async function kvUpsertRaw(key: string, value: string): Promise<void> {
  const store: relationalStore.RdbStore | null = active('kvUpsertRaw');
  if (store === null) {
    return;
  }
  try {
    const bucket: relationalStore.ValuesBucket = {
      'key': key,
      'value': value,
      'updated_at': Date.now()
    };
    const p: Promise<number> = store.insert('kv', bucket, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
    await p;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'kvUpsertRaw FAIL key=%{public}s: %{public}s', key, errMsg(e as Error));
  }
}

/** 前缀删除；返回删除行数（本 SDK 的 executeSql 无返回值，故用前后计数差）；库未就绪 / 失败 → 0。 */
export async function kvDeleteByPrefix(prefix: string): Promise<number> {
  const store: relationalStore.RdbStore | null = active('kvDeleteByPrefix');
  if (store === null) {
    return 0;
  }
  try {
    // 本 SDK 的 executeSql 返回 void（不返回受影响行数），用前后计数差表达删除行数
    const before: number = await kvCountByPrefix(prefix);
      await store.executeSql("DELETE FROM kv WHERE key LIKE ? ESCAPE '\\'", [escapeLike(prefix) + '%']);
    const after: number = await kvCountByPrefix(prefix);
    return before > after ? before - after : 0;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'kvDeleteByPrefix FAIL: %{public}s', errMsg(e as Error));
    return 0;
  }
}

/** 单键删除（精确键；`DELETE FROM kv WHERE key = ?`）；库未就绪 / 失败 → false。 */
export async function kvDelete(key: string): Promise<boolean> {
  const store: relationalStore.RdbStore | null = active('kvDelete');
  if (store === null) {
    return false;
  }
  try {
    await store.executeSql('DELETE FROM kv WHERE key = ?', [key]);
    return true;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'kvDelete FAIL key=%{public}s: %{public}s', key, errMsg(e as Error));
    return false;
  }
}

/** 前缀行数；库未就绪 / 查询失败 → 0。 */
export async function kvCountByPrefix(prefix: string): Promise<number> {
  const store: relationalStore.RdbStore | null = active('kvCountByPrefix');
  if (store === null) {
    return 0;
  }
  try {
    const rs: relationalStore.ResultSet = await store.querySql(
      "SELECT COUNT(*) FROM kv WHERE key LIKE ? ESCAPE '\\'", [escapeLike(prefix) + '%']);
    let n: number = 0;
    if (rs.goToNextRow()) {
      n = rs.getLong(0);
    }
    rs.close();
    return n;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'kvCountByPrefix FAIL: %{public}s', errMsg(e as Error));
    return 0;
  }
}
