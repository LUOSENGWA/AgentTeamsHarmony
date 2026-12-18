/*
 * atc 缓存 L2 的 SQLite 后端 —— 纯存储适配器，架在 AtcKvIndex 上
 * （atcache.db kv 表，DDL AtDb.ets:39；store 经 dbStore() AtDb.ets:121 由 AtcKvIndex 持有）。
 *
 * 无分片：SQLite 每条目一行存整值（value TEXT NOT NULL）。cacheStore.ets:53 的
 * 50000 字符分片只因为 preferences 每次 flush 整体重写（atcWriteOwner
 * cacheStore.ets:606-607 put→flush；官方口径「put/delete/clear 操作仅修改内存，
 * 需调用 flush/flushSync 才落盘」）；SQLite 行级替换 upsert（kvUpsertRaw
 * AtcKvIndex.ets:80，INSERT ... ON CONFLICT REPLACE）无此成本。
 *
 * 契约（同 AtcKvIndex.ets:5-12）：无缓存、无 LRU、无信封/JSON 解析 —— value 是
 * cacheStore.atcSet（cacheStore.ets:539）产出的整串信封，由缓存层解析；key 原样
 * 透传（调用方已构造 `atc:{acct}:{cls}:...` 名）；缺库/存储错 → 静默降级
 * （list [] / get '' / 写 no-op），绝不抛（同 cacheStore.atcPrefs cacheStore.ets:375）。
 *
 * 无需显式事务：一条目 = 一行，单条 upsert / 单条 DELETE 自原子；relational_store
 * beginTransaction 只服务多语句序列（官方口径「事务中:beginTransaction 后 commit
 * 前不做额外写操作」）。
 *
 * 已知缺口（本文件不绕）：
 *  1) AtcKvIndex 无点读 kvGet —— sqlBackendGet 用 kvListByPrefix(key) + 精确键
 *     过滤（前缀键集受缓存类上限约束，语义正确）；
 *  2) AtcKvIndex 无点删 kvDelete —— kvDeleteByPrefix(key) 会连带删除以 key 为
 *     严格前缀的兄弟键（foo/foobar），故 sqlBackendDelete 降级 no-op；
 *     AtcKvIndex 补 kvDelete 后方可接缓存层单键删除。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { AtcKvRow, kvDeleteByPrefix, kvListByPrefix, kvUpsertRaw } from '../db/AtcKvIndex';
import { errMsg } from '../ErrorText';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atcSql';

/** 一条 atc 条目：key 原样透传；value = 整串信封（无分片）。 */
export class AtcSqlEntry {
  key: string = '';
  value: string = '';
}

/** 前缀列举（updated_at 升序，序同 kvListByPrefix AtcKvIndex.ets:54）；库未就绪 / 查询失败 → []。 */
export async function sqlBackendListAll(prefix: string): Promise<AtcSqlEntry[]> {
  try {
    const rows: AtcKvRow[] = await kvListByPrefix(prefix);
    const out: AtcSqlEntry[] = [];
    for (let i = 0; i < rows.length; i++) {
      const row: AtcKvRow = rows[i];
      const entry: AtcSqlEntry = new AtcSqlEntry();
      entry.key = row.key;
      entry.value = row.value;
      out.push(entry);
    }
    return out;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'listAll FAIL prefix=%{public}s: %{public}s', prefix, errMsg(e as Error));
    return [];
  }
}

/** 点读：未命中 / 库未就绪 / 查询失败 → ''（静默）。
 *  AtcKvIndex 无点读原语，经前缀列举 + 精确键过滤实现（缺口见文件头）。 */
export async function sqlBackendGet(key: string): Promise<string> {
  try {
    const rows: AtcKvRow[] = await kvListByPrefix(key);
    for (let i = 0; i < rows.length; i++) {
      const row: AtcKvRow = rows[i];
      if (row.key === key) {
        return row.value;
      }
    }
    return '';
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'get FAIL key=%{public}s: %{public}s', key, errMsg(e as Error));
    return '';
  }
}

/** 整值写（一行，无分片）：INSERT ... ON CONFLICT REPLACE + updated_at 戳
 *  （kvUpsertRaw AtcKvIndex.ets:80）；库未就绪 / 失败 → 静默 no-op。 */
export async function sqlBackendSet(key: string, value: string): Promise<void> {
  try {
    await kvUpsertRaw(key, value);
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'set FAIL key=%{public}s: %{public}s', key, errMsg(e as Error));
  }
}

/** 单键删：AtcKvIndex 无点删原语（kvDeleteByPrefix(key) 会误删以 key 为严格
 *  前缀的兄弟键）；AtcKvIndex 补 kvDelete(key) 之前降级 no-op（缺口见文件头）。 */
export async function sqlBackendDelete(key: string): Promise<void> {
  hilog.debug(LOG_DOMAIN, LOG_TAG, 'delete NO-OP (await AtcKvIndex.kvDelete) key=%{public}s', key);
}

/** 账号整清：前缀 `atc:{acct}:`（同 atcClearAccount cacheStore.ets:901）；
 *  空 acct → no-op（同 cacheStore.ets:895）；库未就绪 / 失败 → no-op。 */
export async function sqlBackendDeleteByAccount(acct: string): Promise<void> {
  if (acct.length === 0) {
    return;
  }
  try {
    await kvDeleteByPrefix('atc:' + acct + ':');
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'deleteByAccount FAIL acct=%{public}s: %{public}s', acct, errMsg(e as Error));
  }
}
