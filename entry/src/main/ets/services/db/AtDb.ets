/*
 * atcache_v2.db 数据库基础层 —— 数据持久化缓存库的开库与建表唯一入口
 *
 * 契约：dbInit 幂等（同参 getRdbStore 返回同一实例，官方 FAQ-20）；
 * 开库失败不抛错 —— 返回 false 进入降级态，AtCacheStore facade 全函数
 * 静默 no-op（全走网络 = 既有行为，不崩不阻）。
 *
 * DDL 按设计原样（五表 + 两个索引；CREATE ... IF NOT EXISTS 幂等
 * guard 为唯一差异）。结构演进靠 DDL 幂等、无迁移 —— SDK 26 的
 * getRdbStore(context, config) 两参、StoreConfig 无 version 字段，且
 * querySql 仅接受 SELECT（PRAGMA 报 14800019，HarmonyOS 已知限制）不引
 * PRAGMA user_version。
 *
 * 静态加密：
 *   - StoreConfig = { name: 'atcache_v2', securityLevel: S3, encrypt: true }；
 *     系统托管数据库密钥（不传 cryptoParam 时由数据库生成并保存密钥，官方
 *     《数据库加密 (ArkTS)》场景 1；后续如需 HUKS 自定义密钥可走 cryptoParam 强化）；
 *   - 新库名 atcache_v2（旧明文库 atcache 不再打开）：首次启动先删旧明文库文件
 *     （设备实测 rdb 目录下为无后缀 atcache + -wal/-shm/-dwr/-compare；同时兼容
 *     atcache.db* 命名）再开新加密库 → 历史消息/房间/工作流
 *     缓存清空一次（可重取）；旧 `atc` 明文 prefs 由 SecurityMigration 删除；
 *   - atc SQLite kv（cacheStore 的 L2）与五表同库同加密：密文落盘。
 *
 * RDB 官方口径：relationalStore 线程安全、查询为 async 无需子线程
 * （FAQ-42/47）；不支持 Worker。
 */

import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { errMsg } from '../ErrorText';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atDb';

// StoreConfig.name 禁含路径分隔符；框架按 <name>.db 落 rdb 目录（官方 FAQ-5：
// 建库名 database 对应 rdb 目录下同名文件——真机实测为无后缀 `atcache` +
// `atcache-wal/-shm/-dwr/-compare`（不是 atcache.db）。新库名 = atcache_v2（加密库）；
// 旧明文库 atcache 的文件在开新库前删除（见 cleanupLegacyPlaintextDb）。
const DB_NAME: string = 'atcache_v2';
const LEGACY_DB_NAME: string = 'atcache';
// 真机实测文件族（无后缀）+ .db 命名兜底：两套都删，确保旧明文库无残留
const LEGACY_DB_FILES: string[] = [
  'atcache', 'atcache-wal', 'atcache-shm', 'atcache-dwr', 'atcache-journal', 'atcache-compare',
  'atcache.db', 'atcache.db-wal', 'atcache.db-shm', 'atcache.db-journal', 'atcache.db.lock'
];

let _store: relationalStore.RdbStore | null = null;

// DDL 按设计原样（仅加 IF NOT EXISTS 幂等 guard）
const DDL: string[] = [
  `CREATE TABLE IF NOT EXISTS kv (
    key        TEXT PRIMARY KEY,   -- 带账号前缀：matrix_since:{acct} / wf_cursor:{acct}:{pid} / teams_sync:{acct} / wf_projects:{acct}
    value      TEXT NOT NULL,
    updated_at INTEGER NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS rooms (
    account         TEXT NOT NULL,
    room_id         TEXT NOT NULL,
    name            TEXT NOT NULL DEFAULT '',
    member_count    INTEGER NOT NULL DEFAULT 0,
    last_msg_body   TEXT NOT NULL DEFAULT '',
    last_msg_sender TEXT NOT NULL DEFAULT '',
    last_msg_ts     INTEGER NOT NULL DEFAULT 0,
    unread          INTEGER NOT NULL DEFAULT 0,
    is_invite       INTEGER NOT NULL DEFAULT 0,
    muted           INTEGER NOT NULL DEFAULT 0,
    updated_at      INTEGER NOT NULL,
    PRIMARY KEY (account, room_id)
  )`,
  `CREATE TABLE IF NOT EXISTS messages (
    account  TEXT NOT NULL,
    event_id TEXT NOT NULL,
    room_id  TEXT NOT NULL,
    sender   TEXT NOT NULL DEFAULT '',
    ts       INTEGER NOT NULL DEFAULT 0,
    body     TEXT NOT NULL DEFAULT '',
    kind     TEXT NOT NULL DEFAULT 'message',    -- message/member/file/...（sync timeline types）
    raw      TEXT NOT NULL DEFAULT '{}',
    PRIMARY KEY (account, event_id)
  )`,
  `CREATE INDEX IF NOT EXISTS idx_messages_room ON messages (account, room_id, ts DESC)`, // 每房最近 N 条
  `CREATE TABLE IF NOT EXISTS wf_projects (
    account     TEXT NOT NULL,
    project_id  TEXT NOT NULL,
    name        TEXT NOT NULL DEFAULT '',
    team_id     TEXT NOT NULL DEFAULT '',
    status      TEXT NOT NULL DEFAULT '',
    snapshot    TEXT NOT NULL DEFAULT '{}',      -- 列表项全 JSON
    updated_at  INTEGER NOT NULL,
    PRIMARY KEY (account, project_id)
  )`,
  `CREATE TABLE IF NOT EXISTS wf_events (
    account    TEXT NOT NULL,
    project_id TEXT NOT NULL,
    event_id   TEXT NOT NULL,
    ts         INTEGER NOT NULL DEFAULT 0,
    cursor     TEXT NOT NULL DEFAULT '',          -- 服务端 next_cursor 值
    raw        TEXT NOT NULL DEFAULT '{}',
    PRIMARY KEY (account, project_id, event_id)
  )`,
  `CREATE INDEX IF NOT EXISTS idx_wf_events ON wf_events (account, project_id, ts DESC)`
];

/**
 * 幂等开库：getRdbStore + 五表 DDL（IF NOT EXISTS 幂等，重复调用安全）。
 * common.Context 是 relationalStore 参数类型 BaseContext 的子类，直接可传。
 * @returns true = 就绪；false = 降级态（dbStore() 恒 null，facade 全 no-op）
 */
export async function dbInit(ctx: common.Context): Promise<boolean> {
  if (_store !== null) {
    return true;
  }
  try {
    // ① 先清旧明文库（只删一次；不存在/已删 = no-op），再开新加密库
    await cleanupLegacyPlaintextDb(ctx);
    const config: relationalStore.StoreConfig = {
      name: DB_NAME,
      securityLevel: relationalStore.SecurityLevel.S3,
      encrypt: true
    };
    const store: relationalStore.RdbStore = await relationalStore.getRdbStore(ctx, config);
    for (const sql of DDL) {
      await store.executeSql(sql);
    }
    _store = store;
    hilog.info(LOG_DOMAIN, LOG_TAG, 'open ok name=%{public}s encrypt=1 securityLevel=S3', DB_NAME);
    return true;
  } catch (e) {
    _store = null;
    hilog.error(LOG_DOMAIN, LOG_TAG, 'open FAIL → 降级纯网络: %{public}s', errMsg(e as Error));
    return false;
  }
}

// 删除旧明文库及其 WAL/SHM/journal 残留（升级一次性清空缓存；可重取，不丢用户数据）
async function cleanupLegacyPlaintextDb(ctx: common.Context): Promise<void> {
  // ① 官方删库（连带相关文件）；库不存在/已删会抛，忽略
  try {
    await relationalStore.deleteRdbStore(ctx, LEGACY_DB_NAME);
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'legacy plaintext db deleted via deleteRdbStore: %{public}s', LEGACY_DB_NAME);
  } catch (e) {
    // 旧库不存在（新装/已清）属正常路径，不打 error
  }
  // ② 文件兜底（旧库残留 wal/shm 或 deleteRdbStore 未覆盖的残留 → 逐文件删）
  const dirs: string[] = [`${ctx.databaseDir}/rdb`, `${ctx.databaseDir}`];
  let removed: number = 0;
  for (const dir of dirs) {
    for (const name of LEGACY_DB_FILES) {
      const p: string = `${dir}/${name}`;
      try {
        fileIo.accessSync(p);
        fileIo.unlinkSync(p);
        removed++;
      } catch (e) {
        // 不存在 = 正常（不逐文件打日志，避免噪音）
      }
    }
  }
  if (removed > 0) {
    hilog.warn(LOG_DOMAIN, LOG_TAG,
      'legacy plaintext db files removed: count=%{public}d (历史缓存清空一次，可重取)', removed);
  }
}

/** 已就绪的 store；未就绪返回 null（facade 函数见此静默 no-op）。 */
export function dbStore(): relationalStore.RdbStore | null {
  return _store;
}
