/*
 * 升级安全迁移 —— 首次启动一次性清理「旧格式」明文/无作用域数据。
 *
 * 背景：
 *   - 旧 RDB 是明文库（atcache.db，S1、encrypt 未开）→ 新库 atcache_v2（S3 + encrypt），
 *     旧库文件由 AtDb.dbInit 在开新库前删除（历史缓存清空一次，可重取）；
 *   - 旧 atc L2 是 preferences 库 `atc`（明文、键按裸 mxid）→ 直接删除整库（新 atc 走
 *     加密 RDB 的 kv 表）；
 *   - 旧账号偏好/草稿/选择态键按裸 mxid 或全局（favorites:{mxid}@ctl、room-draft:{mxid}:{room}、
 *     room-tools:{room}、kb-state-v1:{mxid}）→ 新键按存储作用域 `s<serverKey>:<mxid>`；
 *     旧键**不迁移**（避免把上一部署内容带进新作用域），按「不是新作用域形态」精确删除；
 *     新作用域键不受影响（幂等，重复执行安全）。
 *   - 旧明文账号文档 `agentteams.accounts.v1` / 连接明文凭据：分别由 AccountStore
 *     （listAccounts 首次读取）与 ConnectionStore（loadConnection 首次读取）迁移；
 *     启动时顺带触发一次 listAccounts，让旧账号明文在升级后不必等用户打开账号中心才清。
 *
 * 完成标记：preferences `agentteams.security` / key `security.storage.v1`；标记失败下次重跑
 * （本模块所有清理都是幂等且只命中旧格式键）。失败不阻断启动（不抛）。
 */
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { errMsg } from '../ErrorText';
import { listAccounts } from '../AccountStore';
import {
  isLegacyDraftKey,
  isLegacyKbStateKey,
  isLegacyRoomToolsKey,
  isLegacyUiPrefKey
} from './ScopeKeyRules';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atSecMig';
const SEC_STORE: string = 'agentteams.security';
const SEC_KEY_STORAGE: string = 'security.storage.v1';
const LEGACY_ATC_PREFS: string = 'atc';

interface CleanReport {
  removed: number;
  failed: boolean;
}

// 通用：对某 prefs store 逐个键评估（removeIf 返回 true = 删除；只删旧格式键）
async function cleanStore(ctx: common.UIAbilityContext, name: string,
  removeIf: (key: string) => boolean): Promise<CleanReport> {
  const out: CleanReport = { removed: 0, failed: false };
  try {
    const store: preferences.Preferences = await preferences.getPreferences(ctx, name);
    const all: Record<string, preferences.ValueType> = await store.getAll() as Record<string, preferences.ValueType>;
    const keys: string[] = Object.keys(all);
    let touched: boolean = false;
    for (const key of keys) {
      if (!removeIf(key)) {
        continue;
      }
      try {
        await store.delete(key);
        out.removed++;
        touched = true;
      } catch (e) {
        out.failed = true;
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'clean key FAIL store=%{public}s key=%{public}s: %{public}s',
          name, key, errMsg(e as Error));
      }
    }
    if (touched) {
      await store.flush();
    }
  } catch (e) {
    out.failed = true;
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'clean store FAIL store=%{public}s: %{public}s', name, errMsg(e as Error));
  }
  return out;
}

// 删除旧 atc preferences 库（明文 L2 缓存；新 atc 用加密 RDB kv 表）
async function dropLegacyAtcPrefs(ctx: common.UIAbilityContext): Promise<boolean> {
  try {
    await preferences.deletePreferences(ctx, LEGACY_ATC_PREFS);
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'legacy atc preferences store deleted (plaintext cache)');
    return true;
  } catch (e) {
    // 删除失败（不存在/占用）→ 退化为逐键清空（同样幂等）
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'deletePreferences(atc) FAIL → clear keys: %{public}s', errMsg(e as Error));
    try {
      const store: preferences.Preferences = await preferences.getPreferences(ctx, LEGACY_ATC_PREFS);
      const all: Record<string, preferences.ValueType> = await store.getAll() as Record<string, preferences.ValueType>;
      const keys: string[] = Object.keys(all);
      for (const k of keys) {
        await store.delete(k);
      }
      if (keys.length > 0) {
        await store.flush();
      }
      return true;
    } catch (e2) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'clear legacy atc prefs FAIL (retry next launch): %{public}s',
        errMsg(e2 as Error));
      return false;
    }
  }
}

async function markStorageCleaned(ctx: common.UIAbilityContext): Promise<void> {
  try {
    const st: preferences.Preferences = await preferences.getPreferences(ctx, SEC_STORE);
    await st.put(SEC_KEY_STORAGE, true);
    await st.flush();
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'mark storage cleaned FAIL (retry next launch): %{public}s', errMsg(e as Error));
  }
}

async function storageCleaned(ctx: common.UIAbilityContext): Promise<boolean> {
  try {
    const st: preferences.Preferences = await preferences.getPreferences(ctx, SEC_STORE);
    const v: preferences.ValueType = await st.get(SEC_KEY_STORAGE, false);
    return v === true;
  } catch (e) {
    return false;
  }
}

// 启动一次性迁移（幂等；不抛；失败保留旧键下次重试）
export async function runSecurityMigration(ctx: common.UIAbilityContext): Promise<void> {
  try {
    if (await storageCleaned(ctx)) {
      return;
    }
    let ok: boolean = true;
    // ① 旧 atc 明文 prefs 整库删
    if (!(await dropLegacyAtcPrefs(ctx))) {
      ok = false;
    }
    // ② 旧格式账号作用域 prefs 键（不迁移；只删非新作用域形态）
    const ui: CleanReport = await cleanStore(ctx, 'agentteams.ui-prefs', isLegacyUiPrefKey);
    const drafts: CleanReport = await cleanStore(ctx, 'agentteams.drafts', isLegacyDraftKey);
    const roomPrefs: CleanReport = await cleanStore(ctx, 'agentteams.room-prefs', isLegacyRoomToolsKey);
    const kb: CleanReport = await cleanStore(ctx, 'agentteams.kb', isLegacyKbStateKey);
    if (ui.failed || drafts.failed || roomPrefs.failed || kb.failed) {
      ok = false;
    }
    if (ok) {
      await markStorageCleaned(ctx);
    }
    hilog.info(LOG_DOMAIN, LOG_TAG,
      'security migration: atc=%{public}s ui=%{public}d drafts=%{public}d roomPrefs=%{public}d kb=%{public}d ok=%{public}d',
      ok ? 'done' : 'partial', ui.removed, drafts.removed, roomPrefs.removed, kb.removed, ok ? 1 : 0);
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'security migration FAIL (retry next launch): %{public}s', errMsg(e as Error));
  }
}

// 启动触发旧明文账号文档迁移（v1 → v2 + vault；幂等；失败不抛，等用户打开账号中心重试）
export async function migrateLegacyAccountsAtStartup(): Promise<void> {
  try {
    await listAccounts();
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'legacy accounts migration deferred: %{public}s', errMsg(e as Error));
  }
}
