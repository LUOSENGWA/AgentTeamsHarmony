/*
 * 连接持久化 —— AgentTeams 团队工作台的本地配置（自包含，不依赖任何 QwenPaw 实例）。
 *
 * 域划分（本文件保留状态宿主 + 对外 API + 再导出块；消费方 import 路径零改动）：
 *   - wire 模型 / 纯变换（AtConnection 系类型、入口派生、scope 指纹、wire 互转 + `***`
 *     脱敏）→ services/connection-store/connectionWire.ets
 *   - 配置导入预校验（validateConfigImportText）→
 *     services/connection-store/connectionImport.ets
 *   - 凭据保险库接线侧（hydrate/migrate/put・remove 两段式凭据写/removeConnectionSecrets）→
 *     services/connection-store/connectionVault.ets
 *   - 本文件：preferences 读写（agentteams.connection.v2/.v2.backup + 文件镜像
 *     agentteams.connection.mirror.json）、启动自愈（healConfig/writeBackMain）、
 *     读失败态（AtConfigReadError）与旧明文迁移标记（agentteams.security /
 *     security.connection.v1）、变更广播（CONN_STORE_EVENT）、断开/清残留凭据
 *     （clearConnection/clearStaleControllerToken）、uiPrefScopeOf。
 * wire 形状与插件 config（agentteams_config.json）逐字段对齐（snake_case）：
 *   matrix_homeservers / controller_urls / sglang{enabled,urls} / gateway_admin_urls，
 *   条目 = 纯字符串（走服务原生认证）| { url, auth? }（basic/bearer 覆盖凭据）。
 * 应用内以 camelCase 类型视图 AtConnection 持有，存取时做 wire 互转；
 * 凭据（Matrix access_token / controller_token / admin_password / console_session /
 * 按地址 basic·bearer secret）**不再明文落盘**：落盘 wire 一律写
 * `***` 占位，真值存 CredentialVault（ASSET 优先 / HUKS AES-256-GCM 回退，别名
 * `at:vault:<scopeId>:<field>` / `:addr:<family>:<index>`）；loadConnection 组装时
 * 从 vault 取回内存；旧明文 wire（主键/备份键/文件镜像）首次读取时先写 vault 成功
 * 再改写为 `***`（幂等、失败可重试，不丢旧明文）。导出（/config/export）在 v4
 * 自包含密文信封内才带真值（见 cfgImportExport）。
 * rev 锁：configRev = "保存时刻ms:字节长"（对应插件文件的 mtime:size）；
 * PUT /config 携带比对，不一致 409。每次保存把旧 wire 留一份到备份键（导入覆盖前可回滚）。
 * 统一入口（双槽）：wire `entry_url` = 内网入口、`entry_url_wan` = 外网入口（空/缺省 =
 * 旧单入口行为）；两槽任一非空 = 统一入口形态，两族地址由 [内网, 外网] 派生。旧分地址配置
 * 与旧单入口配置落盘字节均与旧单入口行为一致（不凭空多键；仅内网槽时不写 entry_url_wan）。
 * 变更（新增/覆盖/断开）统一广播 CONN_STORE_EVENT：sync 通道与全部取数跟着重开/重取。
 */

import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Context } from '@kit.AbilityKit';
import { notifyConnectionStoreChange } from './AppEvents';
import { objOf } from './JsonUtil';
import { accountClearAll } from './db/AtCacheStore';
import { clearMediaCache } from './StorageStats';
import { atcClearAccount } from './cache/cacheStore';
import { atomicWriteText, readTextOrNull, deleteTextFile } from './db/AtomicFileStore';
import { errMsg } from './ErrorText';
import { t, tf } from './I18n';
import {
  accountScopeIdOf,
  applyConnectionScopeChange,
  serverKeyOf,
  storageAcctOf,
  vaultScopeOf
} from './AccountScope';
import { accountVaultAlias, removeSecret, SECRET_KIND_CONTROLLER_TOKEN } from './security/CredentialVault';
import {
  rawIsReadable,
  connectionFromRaw,
  AtConnection,
  connEntriesSummary,
  PlaintextMigration,
  connectionFromWire,
  toWireForStorage,
  revOf
} from './connection-store/connectionWire';
import {
  scopeOfWire,
  hydrateWireSecrets,
  migratePlaintextWire,
  putConnectionSecrets,
  removeStaleConnectionSecrets,
  removeConnectionSecrets
} from './connection-store/connectionVault';
// ==================== 再导出（消费方 import 路径零改动；API 面与旧版逐符号一致） ====================
export { AtAddressAuth, AtAddress, EntryAddresses, AtIdentity, AtMyIdentity, AtConnection }
  from './connection-store/connectionWire';
export { normalizeEntryUrl, normalizeEntrySlotUrls, deriveEntryAddressesDualWithAuth,
  deriveEntryAddressesDual, deriveEntryAddresses, normalizeAddressMode, emptyMyIdentity,
  controllerAddrSignature, isUnifiedEntry, connectionAddrScope, connectionScopeKey, connectionFromRaw,
  emptyConnection, hasMatrixIdentity, connLabel, connectionFromWire, addrListToWire,
  toWire, toWireForStorage } from './connection-store/connectionWire';
export { validateConfigImportText } from './connection-store/connectionImport';

// 连接存储运维日志（tag=atConn）：读/写/清全事件留痕——
// 连接态在进程内静默翻转时（页面从已连接跌回未配置），靠这里的序列定位是哪次读/写/清触发的。
const CONN_LOG_DOMAIN: number = 0xFF00;

const CONN_LOG_TAG: string = 'atConn';

// 配置「读失败」态（磁盘有值但本次读不到/解不开）——与「从未保存」严格区分：
// 读失败时内存基线只能是默认值，任何据此的落盘都会拿默认值盖真数据
// （对齐插件 config.py 的 _last_load_state=="read-error" 拒绝语义）。
class AtConfigReadError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'AtConfigReadError';
  }
}

// UI 偏好（收藏/置顶/排序等）的账号作用域：= storageAcctOf(conn)（serverKey:mxid）。
// 同 mxid 不同 server 得到不同作用域；未登录回 'anon'（preferences 键可含 ':' '/' '@'）。
export function uiPrefScopeOf(c: AtConnection | null): string {
  if (c === null) {
    return 'anon';
  }
  const scope: string = accountScopeIdOf(c);
  return scope.length > 0 ? scope : 'anon';
}

const STORE_NAME: string = 'agentteams.connection';

const KEY_V2: string = 'agentteams.connection.v2';

const KEY_V2_BACKUP: string = 'agentteams.connection.v2.backup';

// 双写第二份：配置文件镜像（原子 tmp+rename 写，恒整份旧/新；prefs 文件损坏时的启动自愈兜底）
const MIRROR_FILE: string = 'agentteams.connection.mirror.json';

// ── 凭据保险库接线────────────────────────────────────────────────
// 落盘 wire 的凭据位一律 `***` 占位；真值在 CredentialVault：
//   at:vault:<scopeId>:matrixToken | controllerToken | adminPassword | consoleSession
//   at:vault:<scopeId>:addr:<matrix|controller|gateway|sglang>:<index>
// scopeId = vaultScopeOf(conn)（未登录但有地址 → serverKey:anon；无地址 → local:anon）。
// 迁移/回读纪律：先写 vault 成功 → 再改写/删除明文；任一步失败保留旧明文可重试；
// 读取时 `***` 取不到值 → 诚实报读失败（不静默丢凭据、不把读失败当未配置）。
const SEC_STORE: string = 'agentteams.security';

const SEC_KEY_CONN_LEGACY: string = 'security.connection.v1';

async function legacyConnCleaned(context: Context): Promise<boolean> {
  try {
    const st: preferences.Preferences = await preferences.getPreferences(context, SEC_STORE);
    const v: preferences.ValueType = await st.get(SEC_KEY_CONN_LEGACY, false);
    return v === true;
  } catch (e) {
    return false;
  }
}

async function markLegacyConnCleaned(context: Context): Promise<void> {
  try {
    const st: preferences.Preferences = await preferences.getPreferences(context, SEC_STORE);
    await st.put(SEC_KEY_CONN_LEGACY, true);
    await st.flush();
  } catch (e) {
    // 标记失败仅意味着下次启动再扫一遍（幂等）
  }
}

// 清理备份键 / 文件镜像里的旧明文凭据（各自独立算 scope；先写 vault 成功再改写）。
// 返回 true = 两份副本均已无明文（可置已完成标记）；false = 至少一份失败/待重试。
async function sanitizeAuxConnCopies(context: Context, store: preferences.Preferences | null): Promise<boolean> {
  let ok: boolean = true;
  try {
    const st: preferences.Preferences = store !== null ? store : await preferences.getPreferences(context, STORE_NAME);
    const bv: preferences.ValueType = await st.get(KEY_V2_BACKUP, '');
    if (typeof bv === 'string' && bv.length > 0) {
      const m: PlaintextMigration = await migratePlaintextWire(bv, false);
      if (m.failed) {
        ok = false;
        hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'backup-key credential migration FAIL (kept plaintext, retry): %{public}s',
          m.error);
      } else if (m.changed) {
        await st.put(KEY_V2_BACKUP, m.raw);
        await st.flush();
        hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'migrated plaintext backup-key credentials → vault');
      }
    }
  } catch (e) {
    ok = false;
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'backup-key credential migration error: %{public}s', errMsg(e as Error));
  }
  try {
    const mir: string | null = readTextOrNull(context.filesDir, MIRROR_FILE);
    if (mir !== null && mir.length > 0) {
      const m: PlaintextMigration = await migratePlaintextWire(mir, false);
      if (m.failed) {
        ok = false;
        hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'mirror-file credential migration FAIL (kept plaintext, retry): %{public}s',
          m.error);
      } else if (m.changed) {
        atomicWriteText(context.filesDir, MIRROR_FILE, m.raw);
        hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'migrated plaintext mirror-file credentials → vault');
      }
    }
  } catch (e) {
    ok = false;
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'mirror-file credential migration error: %{public}s', errMsg(e as Error));
  }
  return ok;
}

// 自愈阶梯的取数结果（raw + 来源标注；null = 各级皆不可用）
interface HealedConfig {
  raw: string;
  source: string; // main | backup | mirror
}

// 把恢复出的 raw 写回 prefs 主键（修好磁盘，下次 save 的 guard 能正常读主键）。
// 写回失败不致命：本次恢复结果仍可用（调用方拿到的是内存态），下次 load 重试自愈。
async function writeBackMain(context: Context, store: preferences.Preferences | null, raw: string): Promise<void> {
  try {
    const st: preferences.Preferences = store !== null ? store : await preferences.getPreferences(context, STORE_NAME);
    await st.put(KEY_V2, raw);
    await st.flush();
  } catch (e) {
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'self-heal: 主键写回失败（本次结果仍可用，下次 load 重试）: %{public}s',
      errMsg(e as Error));
  }
}

// 当前配置（从未保存 → null）。
// 磁盘有值但读不到/解不开 → 抛 AtConfigReadError（不再吞成"未配置"）——
// 各调用方按读失败响应分流（GET 503 / PUT 409 / 登录 502），防默认值盖真数据。
// 自愈阶梯（崩溃丢配置）：主键 → 备份键 → 文件镜像（原子写双写份）→ 诚实读失败。
// 每级候选都过同一 rawIsReadable 校验——"恢复"的数据仍必须可读，否则继续降级。
export async function loadConnection(context: Context): Promise<AtConnection | null> {
  let store: preferences.Preferences | null = null;
  let raw: string | null = null; // null = 主键读不到（store 开失败 / 值非字符串 / 未取到）
  try {
    store = await preferences.getPreferences(context, STORE_NAME);
    const v: preferences.ValueType = await store.get(KEY_V2, '');
    if (typeof v === 'string') {
      raw = v;
    } else {
      hilog.error(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'load: 主键值非字符串 type=%{public}s → 走自愈阶梯', typeof v);
    }
  } catch (e) {
    hilog.error(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'load: store 打开/读取失败 → 走自愈阶梯: %{public}s', errMsg(e as Error));
  }

  // 主键空串也进阶梯：prefs 文件被整体重置为空、文件镜像幸存时仍需恢复
  // （用户显式断开走 clearConnection 会把镜像一并删除，故"镜像有值"= 恢复信号而非误判）。
  // 全落空时 raw 仍为空串 → 下方按 fresh 返回 null，首启语义不变。
  const needHeal: boolean = raw === null || raw.length === 0 || !rawIsReadable(raw);
  const healed: HealedConfig | null = needHeal ? await healConfig(context, store, raw) : null;
  if (healed !== null) {
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'load RECOVERED from %{public}s (rawLen=%{public}d, 自愈)',
      healed.source, healed.raw.length);
    raw = healed.raw;
  }

  if (raw === null || !rawIsReadable(raw)) {
    throw new AtConfigReadError(t($r('app.string.at_conn_disk_unreadable')));
  }
  if (raw.length === 0) {
    hilog.info(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'load fresh (never saved)');
    return null;
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (e) {
    // rawIsReadable 已含 JSON.parse 校验，此处理论不可达；保留双保险
    hilog.error(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'load FAIL: JSON.parse: %{public}s (rawLen=%{public}d)',
      errMsg(e as Error), raw.length);
    throw new AtConfigReadError(t($r('app.string.at_conn_disk_bad_json')));
  }
  if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
    hilog.error(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'load FAIL: not a JSON object (rawLen=%{public}d)', raw.length);
    throw new AtConfigReadError(t($r('app.string.at_conn_disk_not_object')));
  }
  let rec: Record<string, Object> = parsed as Record<string, Object>;
  let storedRaw: string = raw;

  // ── 旧明文凭据 → vault（先写 vault 成功，再把落盘 wire 改写为 `***`）────────
  // 失败（vault 不可用）→ 不丢旧明文、不改写主键（下次 load 重试）；本次仍用明文内存态。
  let migratedMain: boolean = false;
  try {
    const migration: PlaintextMigration = await migratePlaintextWire(raw);
    if (migration.failed) {
      hilog.error(CONN_LOG_DOMAIN, CONN_LOG_TAG,
        'credential migration FAIL (旧明文保留，下次 load 重试): %{public}s', migration.error);
    } else if (migration.changed) {
      try {
        const st: preferences.Preferences = store !== null ? store : await preferences.getPreferences(context, STORE_NAME);
        await st.put(KEY_V2, migration.raw);
        await st.flush();
        raw = migration.raw;
        storedRaw = migration.raw;
        const nextRec2: Record<string, Object> | null = objOf(JSON.parse(migration.raw) as Object);
        if (nextRec2 !== null) {
          rec = nextRec2;
        }
        migratedMain = true;
        hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG,
          'migrated plaintext connection credentials → vault (main rewritten with ***)');
      } catch (e) {
        // vault 已写入成功；主键改写失败 → 本次用脱敏内存态（旧明文仍在盘，下次重试改写）
        storedRaw = migration.raw;
        const nextRec: Record<string, Object> | null = objOf(JSON.parse(migration.raw) as Object);
        if (nextRec !== null) {
          rec = nextRec;
        }
        migratedMain = true;
        hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG,
          'credential migration: main rewrite FAIL (vault ok, 下次 load 重试): %{public}s', errMsg(e as Error));
      }
    }
  } catch (e) {
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'credential migration error: %{public}s', errMsg(e as Error));
  }

  // 备份键 / 文件镜像里的旧明文凭据同步清理（首次或主键迁移后执行；幂等、失败待重试）
  try {
    const already: boolean = await legacyConnCleaned(context);
    if (!already || migratedMain) {
      const auxOk: boolean = await sanitizeAuxConnCopies(context, store);
      if (auxOk) {
        await markLegacyConnCleaned(context);
      }
    }
  } catch (e) {
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'aux credential migration error: %{public}s', errMsg(e as Error));
  }

  // ── 从 vault 回填 `***` 占位（缺凭据 → 诚实读失败，不静默丢凭据/不把读失败当未配置）──
  const hydrateErr: string = await hydrateWireSecrets(rec, scopeOfWire(rec));
  if (hydrateErr.length > 0) {
    hilog.error(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'load FAIL: vault hydrate missing/broken: %{public}s', hydrateErr);
    throw new AtConfigReadError(tf($r('app.string.at_conn_hydrate_fail'), hydrateErr));
  }
  const conn: AtConnection | null = connectionFromWire(rec);
  if (conn === null) {
    hilog.error(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'load FAIL: wire shape unparseable (rawLen=%{public}d)', raw.length);
    throw new AtConfigReadError(t($r('app.string.at_conn_disk_unparseable')));
  }
  const msRaw: Object | undefined = rec['configSavedAtMs'];
  conn.configRev = revOf(typeof msRaw === 'number' ? msRaw as number : 0, storedRaw);
  hilog.info(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'load ok rawLen=%{public}d rev=%{public}s', raw.length, conn.configRev);
  hilog.info(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'load entries: %{public}s', connEntriesSummary(conn));
  return conn;
}

// 自愈阶梯（主键损坏/缺失时）：① 备份键（上次保存前的旧版）② 文件镜像（原子双写份）。
// 任一级命中 → 写回 prefs 主键（修磁盘）→ 返回；全落空 → null（调用方抛诚实读失败）。
// 主键为空串且镜像有内容的场景也在此命中（prefs 文件被整体重置、镜像幸存）。
async function healConfig(context: Context, store: preferences.Preferences | null,
  raw: string | null): Promise<HealedConfig | null> {
  // ① 备份键
  if (store !== null) {
    try {
      const bv: preferences.ValueType = await store.get(KEY_V2_BACKUP, '');
      if (typeof bv === 'string' && bv.length > 0 && rawIsReadable(bv)) {
        await writeBackMain(context, store, bv);
        return { raw: bv, source: 'backup' };
      }
    } catch (e) {
      hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'self-heal: 备份键读取失败: %{public}s', errMsg(e as Error));
    }
  }
  // ② 文件镜像（原子写：要么整份旧内容、要么整份新内容，绝不半写）
  const mir: string | null = readTextOrNull(context.filesDir, MIRROR_FILE);
  if (mir !== null && mir.length > 0 && rawIsReadable(mir)) {
    try {
      const st: preferences.Preferences = store !== null ? store : await preferences.getPreferences(context, STORE_NAME);
      await writeBackMain(context, st, mir);
    } catch (e) {
      hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'self-heal: 镜像恢复后主键写回失败: %{public}s', errMsg(e as Error));
    }
    return { raw: mir, source: 'mirror' };
  }
  hilog.error(CONN_LOG_DOMAIN, CONN_LOG_TAG,
    'self-heal 落空: 主键(len=%{public}d) / 备份 / 文件镜像 均不可用', raw !== null ? raw.length : -1);
  return null;
}

// UI 层读取：读失败 → null（页面降级为"未连接"展示）。
// API 层（services/local）直接用 loadConnection 按读失败分流，不走本包装。
export async function loadConnectionSafe(context: Context): Promise<AtConnection | null> {
  try {
    return await loadConnection(context);
  } catch (e) {
    return null;
  }
}

// 保存（新增/覆盖）：旧值留备份键，刷新 rev 后广播。
// bypassGuard=true = 显式导入恢复（用户主动覆盖，豁免读失败检查）；
// 否则落盘前复验磁盘可读性（纵深层：堵住 load 与 save 之间磁盘变坏的窗口——
// 此时内存基线是默认值，落盘=拿默认值盖真数据）。
// 崩溃安全写序（vault 两段式修正）：
// ① 新凭据 put 阶段（只写非空字段新值；不删空值字段旧别名）
// → ② 备份键 put + 独立 flush（先落盘：主键 flush 中途被杀，备份仍在）
// → ③ 主键 put + flush → ④ remove 阶段（删空值字段旧别名 + 列表缩短残留——主键 flush
//    成功之后才执行；主键 flush 失败 throw 时旧 vault 值完整无损，磁盘旧配置仍可回填）
// → ⑤ 文件镜像原子写（tmp+rename，prefs 文件损坏时的兜底）。
// 任一步崩溃，磁盘上至少有一份完整可读的配置（旧版或新版），启动自愈阶梯恢复。
export async function saveConnection(context: Context, conn: AtConnection,
  bypassGuard: boolean = false): Promise<void> {
  const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
  const prev: preferences.ValueType = await store.get(KEY_V2, '');
  // 旧连接快照（scope 比对用）：账号/地址变化 → 统一清账号级内存态并重启同步域
  const prevConn: AtConnection | null = typeof prev === 'string' ? connectionFromRaw(prev) : null;
  if (!bypassGuard && typeof prev === 'string' && !rawIsReadable(prev)) {
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'save REFUSED: prev unreadable (prevLen=%{public}d)', prev.length);
    throw new AtConfigReadError(
      t($r('app.string.at_conn_save_refused_unreadable')));
  }
  const scope: string = vaultScopeOf(conn);
  const prevScope: string = prevConn !== null ? vaultScopeOf(prevConn) : '';
  // ① 旧主键里的明文凭据先迁入 vault 并得到可安全落备份键的脱敏 wire（先写后删；
  //    vault 失败则中止保存，旧主键原样保留，可重试）
  let prevForBackup: string = typeof prev === 'string' ? prev : '';
  if (prevForBackup.length > 0) {
    const m: PlaintextMigration = await migratePlaintextWire(prevForBackup);
    if (m.failed) {
      throw new Error(tf($r('app.string.at_conn_v1_migrate_fail'), m.error));
    }
    prevForBackup = m.raw;
  }
  // ② 新凭据 put 阶段（两段式修正：只写非空字段新值；空值字段的旧别名
  //    推迟到主键 flush 成功之后（④ remove 阶段）再删——备份键/主键 put+flush 失败时旧
  //    vault 值完整无损，磁盘旧配置仍可回填，凭据不丢）。put 失败则不落盘，旧配置保持完好
  try {
    await putConnectionSecrets(conn, scope);
  } catch (e) {
    throw new Error(tf($r('app.string.at_conn_vault_write_fail'), errMsg(e as Error)));
  }
  if (prevForBackup.length > 0) {
    await store.put(KEY_V2_BACKUP, prevForBackup);
    // 备份先独立 flush：与主键写入解耦（同文件但两次落盘），崩溃窗口内备份恒为旧版完整内容
    await store.flush();
  }
  const nowMs: number = Date.now();
  conn.configSavedAtMs = nowMs;
  const rec: Record<string, Object> = toWireForStorage(conn);
  const raw: string = JSON.stringify(rec);
  conn.configRev = revOf(nowMs, raw);
  conn.configSavedAt = Math.floor(nowMs / 1000);
  await store.put(KEY_V2, raw);
  await store.flush();
  // ④ remove 阶段（两段式修正）：主键 put+flush 成功后才删空值字段旧别名
  //    + 列表缩短残留。若主键 flush 在上一步失败 throw，本阶段不会执行——旧 vault 值完整
  //    无损，磁盘旧配置（旧 wire 的 `***` 占位）仍可被 vault 回填。本阶段自身失败不回滚已
  //    落盘的新配置（新 wire 空值字段无 `***`，残留别名不会被回填；下次保存 put 覆盖或
  //    换 scope 清理收口）——同文件镜像/旧 scope 清理口径：仅告警不阻塞。
  try {
    await removeStaleConnectionSecrets(conn, scope, prevConn);
  } catch (e) {
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG,
      'save: remove-phase FAIL (new config persisted; stale aliases linger until next put/cleanup): %{public}s',
      errMsg(e as Error));
  }
  // ⑤ 双写第二份（文件镜像）：原子写失败不阻塞保存（prefs 主副本已落盘），
  // 仅损失兜底副本——下次保存会重写镜像
  try {
    atomicWriteText(context.filesDir, MIRROR_FILE, raw);
  } catch (e) {
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG,
      'save: 文件镜像写失败（prefs 主副本已保存，不阻塞）: %{public}s', errMsg(e as Error));
  }
  hilog.info(CONN_LOG_DOMAIN, CONN_LOG_TAG,
    'save ok rawLen=%{public}d prevLen=%{public}d bypassGuard=%{public}d rev=%{public}s',
    raw.length, typeof prev === 'string' ? prev.length : -1, bypassGuard ? 1 : 0, conn.configRev);
  hilog.info(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'save entries: %{public}s', connEntriesSummary(conn));
  // 换 scope（换账号/换部署）：旧连接级凭据从 vault 清掉（账号库 `:account:` 副本保留，
  // 供一键切回；只清失败的 best-effort，不影响本次保存）
  if (prevConn !== null && prevScope.length > 0 && prevScope !== scope) {
    try {
      await removeConnectionSecrets(prevConn, prevScope);
    } catch (e) {
      hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'cleanup old-scope connection secrets FAIL (best-effort): %{public}s',
        errMsg(e as Error));
    }
  }
  // 统一账号变更处理：先清内存态/作废旧账号在途结果（含 AtLive 立刻清空房间），
  // 再广播 CONN_STORE_EVENT 让各页按新连接重取。scope 未变（仅 token/身份落盘）时为空操作。
  try {
    await applyConnectionScopeChange(prevConn, conn, 'save');
  } catch (e) {
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'account scope reset after save FAIL: %{public}s',
      errMsg(e as Error));
  }
  notifyConnectionStoreChange();
}

// 联动清理：controller API 返回 401/403 且 identity 已 ok 时，若连接里仍残留
// controllerToken（旧部署/失效管理员 token），清掉连接级 + 账号库副本并重写落盘
// （wire 变空 → vault 别名删除；不打印 token 值）。由 dialController 触发（fire-and-forget）。
// 说明：identity ok 时 controllerTokenPlan 已优先用 Matrix token；此处只做「失效凭据
// 不继续留存在本机」的卫生清理，并避免旧 token 在 identity 变 legacy/unauthorized 时
// 被当成回退凭据使用。清连接级失败仅告警（不阻断请求）。
export async function clearStaleControllerToken(context: Context, conn: AtConnection): Promise<void> {
  const scope: string = vaultScopeOf(conn);
  const hadInMemory: boolean = conn.controllerToken.length > 0;
  if (hadInMemory) {
    conn.controllerToken = '';
  }
  try {
    const disk: AtConnection | null = await loadConnection(context);
    if (disk !== null && vaultScopeOf(disk) === scope && disk.controllerToken.length > 0) {
      disk.controllerToken = '';
      await saveConnection(context, disk);
      hilog.info(CONN_LOG_DOMAIN, CONN_LOG_TAG,
        'stale controllerToken cleared from connection store (scope=%{public}s, token not logged)', scope);
    }
  } catch (e) {
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'clear stale controllerToken (connection) FAIL: %{public}s',
      errMsg(e as Error));
  }
  // 账号库副本（at:vault:<scope>:account:controllerToken）：只删密文；*Set 标记由
  // AccountStore 下次读取时校正（标记 true 但 vault 缺失 → 清标记）。
  try {
    await removeSecret(accountVaultAlias(scope, SECRET_KIND_CONTROLLER_TOKEN));
  } catch (e) {
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'clear stale controllerToken (account copy) FAIL: %{public}s',
      errMsg(e as Error));
  }
}

// 断开：清空连接并广播（prefs 主键 + 备份键 + 文件镜像三份全清——
// 镜像残留会让下次启动的"主键空 + 镜像有值"误判为需要自愈，复活已断开配置）
export async function clearConnection(context: Context): Promise<void> {
  // 登出清理链：先清本账号 RDB 五表缓存（rooms/messages/wf/kv），再清连接键
  let cur: AtConnection | null = null;
  try {
    cur = await loadConnection(context);
  } catch (e) {
    // 配置损坏也允许断开（清连接键 + 清内存态；磁盘损坏走导入恢复）
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'CLEAR: load before clear failed: %{public}s',
      errMsg(e as Error));
    cur = null;
  }
  // 读失败（vault 暂不可用/凭据缺失）时仍要能清理：只解析落盘 wire（不 hydrate）即可
  // 算出 serverKey:mxid scope。优先主键，其次文件镜像。
  let fallback: AtConnection | null = null;
  let store: preferences.Preferences | null = null;
  try {
    store = await preferences.getPreferences(context, STORE_NAME);
    if (cur === null) {
      const rawV: preferences.ValueType = await store.get(KEY_V2, '');
      fallback = typeof rawV === 'string' ? connectionFromRaw(rawV) : null;
      if (fallback === null) {
        fallback = connectionFromRaw(readTextOrNull(context.filesDir, MIRROR_FILE));
      }
    }
  } catch (e) {
    fallback = null;
  }
  const targetConn: AtConnection | null = cur !== null ? cur : fallback;
  const curScope: string = targetConn !== null ? storageAcctOf(targetConn) : '';
  if (targetConn !== null && curScope.length > 0) {
    // RDB/atc 按 server+account 存储作用域清（同 mxid 异 server 不误清别人）
    void accountClearAll(curScope);
    void atcClearAccount(curScope);
    // 规范【推荐】账号切换时清理非当前账号的可清理缓存：媒体缓存无账号标记，整体清空
    //（可再生下载缓存，代价仅为重新下载）
    void clearMediaCache(context);
  }
  const st: preferences.Preferences = store !== null ? store : await preferences.getPreferences(context, STORE_NAME);
  await st.delete(KEY_V2);
  await st.delete(KEY_V2_BACKUP);
  await st.flush();
  deleteTextFile(context.filesDir, MIRROR_FILE);
  // 连接级凭据从 vault 清掉（账号库 `:account:` 副本保留供切回；HUKS 清理失败只告警，
  // 不阻断登出）。同时清未登录窗口可能留下的 `serverKey:anon` 别名。
  if (targetConn !== null) {
    try {
      const scope: string = vaultScopeOf(targetConn);
      await removeConnectionSecrets(targetConn, scope);
      const sk: string = serverKeyOf(targetConn);
      if (sk.length > 0 && `${sk}:anon` !== scope) {
        await removeConnectionSecrets(targetConn, `${sk}:anon`);
      }
    } catch (e) {
      hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'CLEAR: vault connection secrets cleanup FAIL (best-effort): %{public}s',
        errMsg(e as Error));
    }
  }
  hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'CLEAR connection store (both keys + file mirror deleted)');
  // 断开 = 所有账号级内存态立即清空（AtLive/同步引擎/本地缓存/草稿内存…）
  try {
    await applyConnectionScopeChange(targetConn, null, 'logout');
  } catch (e) {
    hilog.warn(CONN_LOG_DOMAIN, CONN_LOG_TAG, 'account scope reset after clear FAIL: %{public}s',
      errMsg(e as Error));
  }
  notifyConnectionStoreChange();
}
