/*
 * 账号仓库（微信/QQ 式「保存账号 + 一键切换」）存储壳（安全加固：账号标识 =
 * (server, account) + 凭据进 CredentialVault，不再明文存 prefs）。
 *
 * 域划分（本文件保留状态宿主 + 对外 API + 再导出块；消费方 import 路径零改动）：
 *   - 档案模型 / 纯变换（StoredAccount 系类型、主机派生、槽位/地址元数据 helper、档案
 *     比较、v2/v1 文档解析与序列化、排序）→ services/account-store/accountProfile.ets
 *   - 按地址鉴权与地址还原（ACC_ADDR_KEYS 六槽别名、profileFromConn、
 *     applyAccountAddresses/buildConnectionForAccount/buildAddTarget）→
 *     services/account-store/accountAuth.ets
 *   - 凭据保险库侧（readSecretsForAccount、migrateV1Doc、findOrMigratePrev）→
 *     services/account-store/accountVault.ets
 *   - 本文件：preferences 读写（agentteams.accounts.v2；旧 v1 键 agentteams.accounts.v1
 *     只读迁移 + 迁移后删除）、当前连接→仓库同步（syncCurrentIntoDoc，幂等 upsert +
 *     缺失令牌写 vault）、对外 API（listAccounts/currentAccountId/saveCurrentAccount/
 *     switchToAccount/addAccount/removeAccount/logoutCurrentAccount）、Matrix 密码直拨
 *     登录（loginMatrix，不落盘、不存密码）、清旧 controller-token 残留。
 *
 * 账号标识 = (server, account)：scopeId = serverKey + ':' + matrixUserId（serverKey =
 *   由统一入口/Matrix 地址集/Controller 地址集派生的短指纹，复用 services/AccountScope.ets；
 *   统一入口双槽（内网 entry_url / 外网 entry_url_wan）都进地址集——旧单入口（仅内网）
 *   的 serverKey 与旧单入口行为逐字节一致（零迁移）；补/删外网入口会换 scopeId，同 server
 *   （地址集兼容 = 相等或包含关系）的旧档案自动迁移（findOrMigratePrev：vault 四类凭据
 *   + 六槽地址凭据随迁 + 去重行）；地址集兼容的切换复用当前连接（保留网关/SGLang/
 *   按地址凭据），只应用目标档案的地址配置。同 server 同 Matrix 账号 = 同一账号；
 *   不同 server 的同名账号 = 不同账号（可并存）。
 * 存储（元数据 / 凭据分离；账号库不落明文）：
 *   元数据 preferences agentteams.accounts / key agentteams.accounts.v2（整份 JSON）：
 *     { version: 2, currentScopeId, accounts: StoredAccount[] }——只含 scopeId/serverKey/
 *     label/matrixUserId/matrixUser/entry 双槽/addressMode/两族地址槽/每地址认证元数据
 *     StoredAddrAuth（type/username/hasSecret）+ *HasSecret 标记，不含任何令牌/密码。
 *   凭据全部进 CredentialVault（ASSET 优先 / HUKS AES-256-GCM 回退）：
 *     at:vault:<scopeId>:account:matrixToken|controllerToken|adminPassword|consoleSession
 *     + :account:addr:<6 槽>（与连接级 addr:<family>:<index> 分开命名空间）。
 *   旧版 v1（agentteams.accounts.v1，含明文 token）首次读取时自动迁移：明文 token 写入
 *     vault → 写 v2 元数据 → 删除 v1 键（清除明文）；迁移失败不写 v2、不删 v1、诚实报错。
 * 切换流程：读档案 + vault 取令牌组（缺失诚实报错）→ 回填 AtConnection（地址集/Matrix
 *   会话/Controller token/管理员账密/Console 会话/identity 缓存）→ saveConnection
 *   （→ AccountScope：同 server 保留各账号 RDB、换 server 整库清、内存 reset + 广播）
 *   → syncRestart 重启同步域 → 更新 lastUsedAt/currentScopeId。切换失败不更新最近使用
 *   时间，原连接保持；切换成功后新账号数据加载失败沿用「空态 + 代际门」。
 * 凭据归属：matrixToken 账号级（必需）；controllerToken/adminPassword/consoleSession/
 *   adminUsername 账号级（可选，属于操作员凭据）；按地址 basic/bearer 凭据
 *   账号级保存——档案只存元数据，密文进 vault 账号级按地址别名。旧档案
 *   （authVersion=0）同 server 切换沿用当前连接同槽已存凭据（旧档案兼容）；新档案
 *   （authVersion=1）以档案 + vault 为准（none 即清空，不把上一账号 auth 带给新账号）。
 * scope 口径：scope = 地址集（统一入口 [内网, 外网]；分地址两族）+ 账号；
 *   地址模式不改 scope、地址鉴权不改 scope；补/删外网入口（地址集变）才换 scope 并迁移
 *   档案 + vault 凭据（不重登/不重复）。
 */

import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Context } from '@kit.AbilityKit';
import {
  AtConnection,
  AtIdentity,
  clearStaleControllerToken,
  deriveEntryAddressesDual,
  emptyConnection,
  emptyMyIdentity,
  hasMatrixIdentity,
  loadConnection,
  normalizeEntryUrl,
  saveConnection,
  clearConnection,
  EntryAddresses
} from './ConnectionStore';
import { accountScopeIdOf, serverKeyOf } from './AccountScope';
import {
  AccountAddressInput,
  accountAddrPlanOf,
  accountAddrProblemOf,
  accountAddrProblemTextZh
} from './settings/accountAddr';
import {
  getCoreContext,
  pinnedNote,
  setMatrixAuthStatus
} from './local/AtLocalCore';
import { refreshMyIdentity } from './AtConfig';
import { MatrixLoginResult, matrixPasswordLogin } from './local/AtLoginDiag';
import { syncRestart } from './local/SyncEngine';
import { invalidateDataCaches } from './local/AtLocalTeams';
import { accountClearAll } from './db/AtCacheStore';
import { atcClearAccount } from './cache/cacheStore';
import {
  getSecret,
  putSecret,
  removeSecret,
  accountVaultAlias,
  SECRET_KIND_ADMIN_PASSWORD,
  SECRET_KIND_CONSOLE_SESSION,
  SECRET_KIND_CONTROLLER_TOKEN,
  SECRET_KIND_MATRIX_TOKEN
} from './security/CredentialVault';
import { errMsg } from './ErrorText';
import { t, tf } from './I18n';
import { redactUrlForLog } from './LogRedact';
import {
  LOG_DOMAIN,
  LOG_TAG,
  StoredAccount,
  AccountsDoc,
  AccountActionResult,
  AccountSecretFlags,
  ParsedAccounts,
  actionResult,
  emptyDoc,
  localPartOf,
  accountLevelOf,
  findAccount,
  upsertAccount,
  sameAccountProfile,
  docToWire,
  parseDocV2,
  sortAccounts
} from './account-store/accountProfile';
import {
  ACC_ADDR_KEYS,
  staleControllerTokenForIdentity,
  accAddrAlias,
  connSlotSecret,
  accSlotAuth,
  profileFromConn,
  buildConnectionForAccount,
  buildAddTarget
} from './account-store/accountAuth';
import {
  SecretReadResult,
  migrateV1Doc,
  findOrMigratePrev,
  readSecretsForAccount
} from './account-store/accountVault';
// ==================== 再导出（消费方 import 路径零改动；API 面与旧版逐符号一致） ====================
export { StoredAddrAuth, StoredAccount, AccountsDoc, AccountActionResult, AccountSecrets,
  localPartOf, hostOfUrl, deployHostOf, accountLevelOf } from './account-store/accountProfile';

const STORE_NAME: string = 'agentteams.accounts';

const KEY_V2: string = 'agentteams.accounts.v2';

// 旧版（含明文 token）：只读迁移 + 迁移后删除（清明文）
const KEY_V1_LEGACY: string = 'agentteams.accounts.v1';

// Matrix 密码登录结果（addAccount 直拨用；不落盘、不存密码）
interface MatrixLoginOutcome {
  ok: boolean;
  matrix: AtIdentity;
  error: string;
}

// 当前磁盘连接的非 L1（L2，含历史 L3 归一）旧 controllerToken 清理（启动 listAccounts / 打开账号中心时触发）：
// 清连接级 + 账号库副本 + 落盘；身份未知/未 ok 或 L1 不动（旧控制器回退/L1 direct 通道可能用）。
async function clearStaleConnectionControllerToken(ctx: Context): Promise<boolean> {
  try {
    const c: AtConnection | null = await loadConnection(ctx);
    if (c === null || c.controllerToken.length === 0 || !staleControllerTokenForIdentity(c.identity)) {
      return false;
    }
    hilog.info(LOG_DOMAIN, LOG_TAG,
      'clear stale connection controllerToken (identity ok/non-L1) scope=%{public}s (token not logged)',
      accountScopeIdOf(c));
    await clearStaleControllerToken(ctx, c);
    return true;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'clear stale connection controllerToken FAIL: %{public}s', errMsg(e as Error));
    return false;
  }
}

// ── 文档读写 ─────────────────────────────────────────────────────────────
interface RawAccountKeys {
  v2: string;
  v1: string;
}

async function readRawKeys(ctx: Context): Promise<RawAccountKeys> {
  const store: preferences.Preferences = await preferences.getPreferences(ctx, STORE_NAME);
  const v2v: preferences.ValueType = await store.get(KEY_V2, '');
  const v1v: preferences.ValueType = await store.get(KEY_V1_LEGACY, '');
  const out: RawAccountKeys = {
    v2: typeof v2v === 'string' ? v2v : '',
    v1: typeof v1v === 'string' ? v1v : ''
  };
  return out;
}

async function writeDoc(ctx: Context, doc: AccountsDoc): Promise<void> {
  const store: preferences.Preferences = await preferences.getPreferences(ctx, STORE_NAME);
  await store.put(KEY_V2, JSON.stringify(docToWire(doc)));
  await store.flush();
}

async function deleteLegacyV1(ctx: Context): Promise<void> {
  const store: preferences.Preferences = await preferences.getPreferences(ctx, STORE_NAME);
  await store.delete(KEY_V1_LEGACY);
  await store.flush();
}

// 读文档：v2 主键；首次读到 v1 → 迁移（vault 写入 → 写 v2 → 删 v1 明文）；
// v2 + 残留 v1 → 删 v1（清理明文）；损坏/坏项 → 跳过并尽力写回清洗结果。
async function loadDoc(ctx: Context): Promise<AccountsDoc> {
  let raw: RawAccountKeys;
  try {
    raw = await readRawKeys(ctx);
  } catch (e) {
    throw new Error(tf($r('app.string.at_acct_repo_read_fail'), errMsg(e as Error)));
  }
  if (raw.v2.length === 0) {
    if (raw.v1.length > 0) {
      let migrated: AccountsDoc;
      try {
        migrated = await migrateV1Doc(ctx, raw.v1);
      } catch (e) {
        throw new Error(tf($r('app.string.at_acct_v1_migrate_fail'), errMsg(e as Error)));
      }
      try {
        await writeDoc(ctx, migrated);
      } catch (e) {
        throw new Error(tf($r('app.string.at_acct_repo_write_fail'), errMsg(e as Error)));
      }
      try {
        await deleteLegacyV1(ctx);
      } catch (e) {
        throw new Error(tf($r('app.string.at_acct_v1_clean_fail'), errMsg(e as Error)));
      }
      hilog.info(LOG_DOMAIN, LOG_TAG, 'migrated v1 accounts → v2+vault: count=%{public}d current=%{public}s',
        migrated.accounts.length, migrated.currentScopeId);
      return migrated;
    }
    return emptyDoc();
  }
  const parsed: ParsedAccounts = parseDocV2(raw.v2);
  if (parsed.dirty) {
    try {
      await writeDoc(ctx, parsed.doc);
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'clean accounts v2 doc write-back FAIL: %{public}s', errMsg(e as Error));
    }
  }
  if (raw.v1.length > 0) {
    try {
      await deleteLegacyV1(ctx);
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'legacy v1 account file removed (plaintext tokens cleaned)');
    } catch (e) {
      throw new Error(tf($r('app.string.at_acct_v1_clean_fail'), errMsg(e as Error)));
    }
  }
  return parsed.doc;
}

// 把磁盘当前连接 upsert 进 doc（幂等）并把 currentScopeId 指向它；缺失的令牌写入 vault。
// 返回 true = doc 被修改（调用方负责写盘）。vault 写入失败会抛错（诚实，不静默丢凭据）。
async function syncCurrentIntoDoc(ctx: Context, doc: AccountsDoc): Promise<boolean> {
  let conn: AtConnection | null = null;
  try {
    conn = await loadConnection(ctx);
  } catch (e) {
    return false;
  }
  if (conn === null || !hasMatrixIdentity(conn)) {
    return false;
  }
  const scopeId: string = accountScopeIdOf(conn);
  if (scopeId.length === 0) {
    return false;
  }
  // 同 server 补/删外网入口导致 scopeId 变化时先迁移旧档案（不产生重复账号行）
  const prev: StoredAccount | null = await findOrMigratePrev(doc, conn, scopeId);
  const wasCurrent: boolean = doc.currentScopeId === scopeId;
  // 当前账号每次打开/保存都算「最近使用」；仅当它本来就是 current 且档案未变时保留原 lastUsedAt
  const keepLast: number = prev !== null && wasCurrent ? prev.lastUsedAt : Date.now();
  // 非 L1（L2；历史 L3 归一 L2）旧 controllerToken 视为失效凭据：不写 vault、清账号副本（L1/级别未知保留）
  const staleCtl: boolean = staleControllerTokenForIdentity(conn.identity) ||
    (prev !== null && staleControllerTokenForIdentity(prev.identity));
  // 有效标记：连接里有值 → true；连接里空但档案已有（在 vault）→ 保留 true
  const flags: AccountSecretFlags = {
    matrixTokenSet: conn.matrix.accessToken.length > 0,
    controllerTokenSet: !staleCtl &&
      (conn.controllerToken.length > 0 || (prev !== null && prev.controllerTokenSet)),
    adminPasswordSet: conn.adminPassword.length > 0 || (prev !== null && prev.adminPasswordSet),
    consoleSessionSet: conn.consoleSession.length > 0 || (prev !== null && prev.consoleSessionSet)
  };
  // 首次见到 / 档案尚未标记的明文令牌 → 写 vault（旧单账号迁移、登录后失效窗口兜底）
  if (prev === null || !prev.matrixTokenSet) {
    await putSecret(accountVaultAlias(scopeId, SECRET_KIND_MATRIX_TOKEN), conn.matrix.accessToken);
  }
  if (!staleCtl && conn.controllerToken.length > 0 && (prev === null || !prev.controllerTokenSet)) {
    await putSecret(accountVaultAlias(scopeId, SECRET_KIND_CONTROLLER_TOKEN), conn.controllerToken);
  }
  if (staleCtl && prev !== null && prev.controllerTokenSet) {
    try {
      await removeSecret(accountVaultAlias(scopeId, SECRET_KIND_CONTROLLER_TOKEN));
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'drop stale account controllerToken FAIL (best-effort): %{public}s',
        errMsg(e as Error));
    }
  }
  if (staleCtl && (conn.controllerToken.length > 0 || (prev !== null && prev.controllerTokenSet))) {
    hilog.info(LOG_DOMAIN, LOG_TAG,
      'drop stale controllerToken (identity ok/non-L1) scope=%{public}s (token not logged)', scopeId);
  }
  if (conn.adminPassword.length > 0 && (prev === null || !prev.adminPasswordSet)) {
    await putSecret(accountVaultAlias(scopeId, SECRET_KIND_ADMIN_PASSWORD), conn.adminPassword);
  }
  if (conn.consoleSession.length > 0 && (prev === null || !prev.consoleSessionSet)) {
    await putSecret(accountVaultAlias(scopeId, SECRET_KIND_CONSOLE_SESSION), conn.consoleSession);
  }
  // 按地址凭据入 vault（连接有凭据 → 写入/更新；连接已改 none/清空且旧档案仍有 → 清旧别名）
  for (const key of ACC_ADDR_KEYS) {
    const sec: string = connSlotSecret(conn, key);
    if (sec.length > 0) {
      await putSecret(accAddrAlias(scopeId, key), sec);
    } else if (prev !== null && accSlotAuth(prev, key).hasSecret) {
      try {
        await removeSecret(accAddrAlias(scopeId, key));
      } catch (e) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'drop cleared account addr secret FAIL (best-effort): %{public}s',
          errMsg(e as Error));
      }
    }
  }
  const adminUsername: string = conn.adminUsername.length > 0
    ? conn.adminUsername : (prev !== null ? prev.adminUsername : '');
  const acc: StoredAccount = profileFromConn(conn, flags, adminUsername, keepLast);
  let dirty: boolean = false;
  if (prev === null || !sameAccountProfile(prev, acc)) {
    upsertAccount(doc, acc);
    dirty = true;
  }
  if (doc.currentScopeId !== scopeId) {
    doc.currentScopeId = scopeId;
    dirty = true;
  }
  return dirty;
}

// 账号列表（按 lastUsedAt 倒序；打开时顺带把当前连接迁入仓库/刷新身份缓存）。
// 迁移失败/vault 不可用 → 抛诚实错误（AccountCenter 显示 errMsg），不谎报空列表。
export async function listAccounts(): Promise<StoredAccount[]> {
  const ctx: Context | null = getCoreContext();
  if (ctx === null) {
    return [];
  }
  const doc: AccountsDoc = await loadDoc(ctx);
  let dirty: boolean = false;
  try {
    dirty = await syncCurrentIntoDoc(ctx, doc);
  } catch (e) {
    throw new Error(tf($r('app.string.at_acct_sync_creds_fail'), errMsg(e as Error)));
  }
  // 非 L1（L2；历史 L3 归一 L2）身份 ok 时清旧 controllerToken（连接级 + 账号库副本；L1/身份未知不动）
  if (await clearStaleConnectionControllerToken(ctx)) {
    dirty = true;
  }
  if (dirty) {
    try {
      await writeDoc(ctx, doc);
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'listAccounts persist current FAIL: %{public}s', errMsg(e as Error));
    }
  }
  return sortAccounts(doc.accounts);
}

// 当前账号 id（= scopeId；以磁盘连接为准：未登录/已登出/连接未入库 → ''；不信任可能滞后的 currentScopeId）
export async function currentAccountId(): Promise<string> {
  const ctx: Context | null = getCoreContext();
  if (ctx === null) {
    return '';
  }
  const list: StoredAccount[] = await listAccounts();
  let conn: AtConnection | null = null;
  try {
    conn = await loadConnection(ctx);
  } catch (e) {
    conn = null;
  }
  if (conn === null || !hasMatrixIdentity(conn)) {
    return '';
  }
  const scopeId: string = accountScopeIdOf(conn);
  for (const a of list) {
    if (a.scopeId === scopeId) {
      return scopeId;
    }
  }
  return '';
}

// 当前连接入库（登录成功 / PUT /config 保存后调用；传 null = 从磁盘读当前连接）
//  - vault 写入非空令牌（matrixToken 必需；controller/admin/console 有则写）；
//  - 同 scopeId 重登：连接里为空的 controller/admin/console 从 vault 继承回连接（只继承
//    同一账号自己的凭据），必要时回写连接（saveConnection，scope 未变 → 不触发 reset）；
//  - 返回入库后的账号档案；无 Matrix 登录态或写盘/vault 失败 → null（调用方不阻断登录/保存）。
export async function saveCurrentAccount(conn: AtConnection | null = null): Promise<StoredAccount | null> {
  const ctx: Context | null = getCoreContext();
  if (ctx === null) {
    return null;
  }
  let c: AtConnection | null = conn;
  if (c === null) {
    try {
      c = await loadConnection(ctx);
    } catch (e) {
      c = null;
    }
  }
  if (c === null || !hasMatrixIdentity(c)) {
    return null;
  }
  const scopeId: string = accountScopeIdOf(c);
  const serverKey: string = serverKeyOf(c);
  if (scopeId.length === 0 || serverKey.length === 0) {
    return null;
  }
  try {
    const doc: AccountsDoc = await loadDoc(ctx);
    // 同 server 补/删外网入口导致 scopeId 变化时先迁移旧档案（vault 凭据随迁 + 去重行）
    const prev: StoredAccount | null = await findOrMigratePrev(doc, c, scopeId);
    // 非 L1（L2；历史 L3 归一 L2）旧 controllerToken 视为失效凭据：不恢复/不写入，连接与账号副本一并清
    const staleCtl: boolean = staleControllerTokenForIdentity(c.identity) ||
      (prev !== null && staleControllerTokenForIdentity(prev.identity));
    // 连接原始值（用于判断继承与写 vault；继承后再改 c 不污染原始值）
    const origController: string = staleCtl ? '' : c.controllerToken;
    const origAdminPass: string = c.adminPassword;
    const origConsole: string = c.consoleSession;
    const origAdminUser: string = c.adminUsername;
    let effController: string = origController;
    let effAdminPass: string = origAdminPass;
    let effConsole: string = origConsole;
    let effAdminUser: string = origAdminUser;
    let connChanged: boolean = false;
    const hadStaleCtl: boolean = staleCtl && (c.controllerToken.length > 0 || (prev !== null && prev.controllerTokenSet));
    if (staleCtl && c.controllerToken.length > 0) {
      c.controllerToken = '';
      connChanged = true;
    }
    // 同账号重登：连接里被登录流程清空的凭据从 vault 继承（只继承本账号自己的）
    if (!staleCtl && effController.length === 0 && prev !== null && prev.controllerTokenSet) {
      const v: string | null = await getSecret(accountVaultAlias(scopeId, SECRET_KIND_CONTROLLER_TOKEN));
      if (v !== null && v.length > 0) {
        effController = v;
        c.controllerToken = v;
        connChanged = true;
      }
    }
    if (effAdminPass.length === 0 && prev !== null && prev.adminPasswordSet) {
      const v: string | null = await getSecret(accountVaultAlias(scopeId, SECRET_KIND_ADMIN_PASSWORD));
      if (v !== null && v.length > 0) {
        effAdminPass = v;
        c.adminPassword = v;
        connChanged = true;
      }
    }
    if (effConsole.length === 0 && prev !== null && prev.consoleSessionSet) {
      const v: string | null = await getSecret(accountVaultAlias(scopeId, SECRET_KIND_CONSOLE_SESSION));
      if (v !== null && v.length > 0) {
        effConsole = v;
        c.consoleSession = v;
        connChanged = true;
      }
    }
    if (effAdminUser.length === 0 && prev !== null && prev.adminUsername.length > 0) {
      effAdminUser = prev.adminUsername;
      c.adminUsername = prev.adminUsername;
      connChanged = true;
    }
    const flags: AccountSecretFlags = {
      matrixTokenSet: c.matrix.accessToken.length > 0,
      controllerTokenSet: effController.length > 0,
      adminPasswordSet: effAdminPass.length > 0,
      consoleSessionSet: effConsole.length > 0
    };
    // 写 vault：矩阵令牌必写；可选凭据只在连接里显式带值时写（继承值已在 vault）
    await putSecret(accountVaultAlias(scopeId, SECRET_KIND_MATRIX_TOKEN), c.matrix.accessToken);
    if (origController.length > 0) {
      await putSecret(accountVaultAlias(scopeId, SECRET_KIND_CONTROLLER_TOKEN), origController);
    }
    if (origAdminPass.length > 0) {
      await putSecret(accountVaultAlias(scopeId, SECRET_KIND_ADMIN_PASSWORD), origAdminPass);
    }
    if (origConsole.length > 0) {
      await putSecret(accountVaultAlias(scopeId, SECRET_KIND_CONSOLE_SESSION), origConsole);
    }
    if (staleCtl && prev !== null && prev.controllerTokenSet) {
      // 清账号库副本（旧部署/失效管理员凭据不留在 vault）
      try {
        await removeSecret(accountVaultAlias(scopeId, SECRET_KIND_CONTROLLER_TOKEN));
      } catch (e) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'drop stale account controllerToken FAIL (best-effort): %{public}s',
          errMsg(e as Error));
      }
    }
    if (hadStaleCtl) {
      const lvl: number = c.identity.state === 'ok' && c.identity.hasPermissionLevel
        ? c.identity.permissionLevel : (prev !== null ? accountLevelOf(prev) : 0);
      hilog.info(LOG_DOMAIN, LOG_TAG,
        'drop stale controllerToken (identity ok/non-L1) scope=%{public}s level=%{public}d (token not logged)',
        scopeId, lvl);
    }
    // 每地址凭据入 vault（连接里有 → 写入/覆盖；连接已清/改为服务自身认证 → 删旧别名；
    // 元数据由 profileFromConn 从连接生成：type/username/hasSecret）。空值清理 best-effort。
    for (const key of ACC_ADDR_KEYS) {
      const sec: string = connSlotSecret(c, key);
      if (sec.length > 0) {
        await putSecret(accAddrAlias(scopeId, key), sec);
      } else {
        try {
          await removeSecret(accAddrAlias(scopeId, key));
        } catch (e) {
          hilog.warn(LOG_DOMAIN, LOG_TAG, 'drop cleared account addr secret FAIL (best-effort): %{public}s',
            errMsg(e as Error));
        }
      }
    }
    const acc: StoredAccount = profileFromConn(c, flags, effAdminUser, Date.now());
    upsertAccount(doc, acc);
    doc.currentScopeId = scopeId;
    await writeDoc(ctx, doc);
    if (connChanged) {
      // 把继承回来的凭据写回连接（scope 未变：不清缓存/不重置；失败不回滚账号入库）
      try {
        await saveConnection(ctx, c);
      } catch (e) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'save account: restore inherited creds to connection FAIL: %{public}s',
          errMsg(e as Error));
      }
    }
    // 只记摘要（长度 + 级别）：scopeId 含 mxid、label 为账号名，不当明文日志
    hilog.info(LOG_DOMAIN, LOG_TAG, 'save account ok scopeLen=%{public}d labelLen=%{public}d level=%{public}d',
      acc.scopeId.length, acc.label.length, accountLevelOf(acc));
    return acc;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'save account FAIL: %{public}s', errMsg(e as Error));
    return null;
  }
}

// 一键切换：读档案 + vault 令牌组 → 回填 AtConnection（地址集 + 账号 + 各自凭据）→
// saveConnection（AccountScope 统一 reset / 换部署整库清 / 广播）→ syncRestart → 更新最近使用。
// 失败：不更新 lastUsedAt/currentScopeId，原连接保持；成功后新账号数据加载失败沿用空态+代际门。
export async function switchToAccount(scopeIdInput: string): Promise<AccountActionResult> {
  const res: AccountActionResult = actionResult();
  const ctx: Context | null = getCoreContext();
  if (ctx === null) {
    res.error = t($r('app.string.at_acct_ctx_unavailable'));
    return res;
  }
  const targetScope: string = scopeIdInput.trim();
  if (targetScope.length === 0) {
    res.error = t($r('app.string.at_acct_not_found'));
    return res;
  }
  let doc: AccountsDoc;
  try {
    doc = await loadDoc(ctx);
  } catch (e) {
    res.error = errMsg(e as Error);
    return res;
  }
  // 切走前把当前连接保存进仓库（老单账号首次入库；缺失令牌写 vault）
  try {
    if (await syncCurrentIntoDoc(ctx, doc)) {
      await writeDoc(ctx, doc);
    }
  } catch (e) {
    res.error = tf($r('app.string.at_acct_save_current_fail'), errMsg(e as Error));
    return res;
  }
  const acc: StoredAccount | null = findAccount(doc, targetScope);
  if (acc === null) {
    res.error = t($r('app.string.at_acct_not_found'));
    return res;
  }
  res.scopeId = acc.scopeId;
  res.label = acc.label;
  let cur: AtConnection | null = null;
  try {
    cur = await loadConnection(ctx);
  } catch (e) {
    cur = null;
  }
  const curScope: string = cur !== null && hasMatrixIdentity(cur) ? accountScopeIdOf(cur) : '';
  if (curScope === acc.scopeId) {
    // 当前项不切：幂等返回（不重写连接、不打断当前数据）
    res.ok = true;
    res.switched = false;
    return res;
  }
  // 从 vault 取令牌组（缺失/读取失败 → 诚实回错，不回落当前账号数据）
  const sec: SecretReadResult = await readSecretsForAccount(acc);
  if (sec.error.length > 0) {
    res.error = sec.error;
    return res;
  }
  let target: AtConnection;
  try {
    target = buildConnectionForAccount(acc, sec.secrets, cur);
  } catch (e) {
    res.error = errMsg(e as Error);
    return res;
  }
  try {
    await saveConnection(ctx, target);
  } catch (e) {
    // 写盘失败：连接未切换，保持原账号；诚实回错
    res.error = errMsg(e as Error);
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'switch FAIL: %{public}s', res.error);
    return res;
  }
  // 连接已切换：AccountScope 已清内存/按部署清库并 reset 同步；这里重启同步域
  try {
    syncRestart('account.switch');
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'switch syncRestart FAIL: %{public}s', errMsg(e as Error));
  }
  try {
    acc.lastUsedAt = Date.now();
    doc.currentScopeId = acc.scopeId;
    acc.matrixTokenSet = sec.matrixTokenSet;
    acc.controllerTokenSet = sec.controllerTokenSet;
    acc.adminPasswordSet = sec.adminPasswordSet;
    acc.consoleSessionSet = sec.consoleSessionSet;
    await writeDoc(ctx, doc);
  } catch (e) {
    // 连接已切成功；元数据写盘失败不影响本次切换，下次 listAccounts 会自动补
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'switch: metadata save FAIL: %{public}s', errMsg(e as Error));
  }
  res.ok = true;
  res.switched = true;
  hilog.info(LOG_DOMAIN, LOG_TAG, 'switch ok scopeLen=%{public}d labelLen=%{public}d',
    acc.scopeId.length, acc.label.length);
  return res;
}

// 添加账号：用 Matrix 账号密码登录指定 server。
// 扩展：第 4 参 addr 传完整地址配置（默认统一入口内/外网双槽；可切分地址四槽；含地址模式）；
// 旧 3 参调用保持旧语义（rawEntryUrl = 统一入口·内网单槽，空 = 当前部署，地址模式 auto）。
// 登录成功 → 写连接（saveConnection → AccountScope）→ 置鉴权态/重启同步 → 探测身份 →
// 读回最新连接 → saveCurrentAccount（vault 写入新令牌 + 同账号继承的凭据回填 + 入库并停在
// 该账号；完整地址配置 + addressMode 一并入库）。登录失败：不落盘、不切连接、不清缓存
// （当前账号与数据保持原样；固定地址模式不可达时诚实报错，不静默切换）。
export async function addAccount(rawEntryUrl: string, username: string, password: string,
  addr: AccountAddressInput | null = null): Promise<AccountActionResult> {
  const res: AccountActionResult = actionResult();
  const ctx: Context | null = getCoreContext();
  if (ctx === null) {
    res.error = t($r('app.string.at_acct_ctx_unavailable'));
    return res;
  }
  const user: string = username.trim();
  if (user.length === 0 || password.length === 0) {
    res.error = t($r('app.string.at_acct_need_matrix_creds'));
    return res;
  }
  // 地址配置校验（防御性；AccountCenter 已按 i18n 先校验并做 http(s) 自动识别）
  if (addr !== null) {
    const problem: string = accountAddrProblemOf(addr);
    if (problem.length > 0) {
      res.error = accountAddrProblemTextZh(problem);
      return res;
    }
  }
  let cur: AtConnection | null = null;
  try {
    cur = await loadConnection(ctx);
  } catch (e) {
    cur = null;
  }
  // 先把当前连接（若已登录）保存进仓库 + vault，避免加新账号/换 server 后老账号/凭据丢失
  try {
    const doc: AccountsDoc = await loadDoc(ctx);
    if (await syncCurrentIntoDoc(ctx, doc)) {
      await writeDoc(ctx, doc);
    }
  } catch (e) {
    res.error = tf($r('app.string.at_acct_save_current_fail'), errMsg(e as Error));
    return res;
  }
  // 目标 server（仅内存，不落盘）：同 server 复用当前连接（保留部署级配置/按地址凭据），
  // 异 server 用地址配置派生。登录成功后才清旧账号凭据并写连接。
  let target: AtConnection;
  if (addr !== null) {
    target = buildAddTarget(cur, accountAddrPlanOf(addr));
  } else {
    // 旧调用兼容（3 参）：语义与旧行为逐条一致——空入口 = 当前部署；非空 = 统一入口·内网单槽
    const entry: string = normalizeEntryUrl(rawEntryUrl);
    if (entry.length === 0) {
      if (cur === null) {
        res.error = t($r('app.string.at_acct_need_entry_url'));
        return res;
      }
      target = cur;
    } else {
      const probe: AtConnection = emptyConnection();
      probe.entryUrl = entry;
      const d: EntryAddresses = deriveEntryAddressesDual(entry, '');
      probe.matrixHomeservers = d.matrixHomeservers;
      probe.controllerUrls = d.controllerUrls;
      const curServer: string = serverKeyOf(cur);
      const probeServer: string = serverKeyOf(probe);
      const sameServer: boolean = cur !== null && curServer.length > 0 && probeServer.length > 0 &&
        curServer === probeServer;
      target = sameServer && cur !== null ? cur : probe;
    }
  }
  // Matrix 登录（不落盘）：失败 → 原连接/缓存不动，直接回错
  const auth: MatrixLoginOutcome = await loginMatrix(target, user, password);
  if (!auth.ok) {
    res.error = auth.error;
    return res;
  }
  // 登录成功：目标连接 = 目标 server 地址 + 新账号 Matrix 会话；旧账号的 Controller token /
  // 管理员账密 / Console 会话 / identity 一律不继承（旧凭据清理口径 + 不存明文密码）。
  // 若该账号档案已存在（同 scopeId），saveCurrentAccount 会从 vault 把其自己的可选凭据继承回连接。
  target.matrix = auth.matrix;
  target.controllerToken = '';
  target.adminUsername = '';
  target.adminPassword = '';
  target.consoleSession = '';
  target.identity = emptyMyIdentity();
  try {
    // saveConnection → AccountScope：同 server 保留各账号 RDB、换 server 整库清、内存 reset + 广播
    await saveConnection(ctx, target);
  } catch (e) {
    res.error = errMsg(e as Error);
    return res;
  }
  // 与本地 POST /login 收尾一致：置 Matrix 鉴权态 valid、失效数据缓存、重启同步域
  try {
    setMatrixAuthStatus('valid');
  } catch (e) {
    // 状态旗标非关键路径
  }
  invalidateDataCaches('login');
  syncRestart('login');
  // 解析自身身份（失败不阻断登录；沿用 refreshMyIdentity 语义：不抛 / 不伪造级别）
  try {
    await refreshMyIdentity();
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'add: identity probe FAIL: %{public}s', errMsg(e as Error));
  }
  // 读回最新连接（含刚解析的 identity）→ saveCurrentAccount：写 vault + 继承同账号凭据 + 入库
  let latest: AtConnection | null = null;
  try {
    latest = await loadConnection(ctx);
  } catch (e) {
    latest = null;
  }
  if (latest === null) {
    res.error = t($r('app.string.at_acct_login_reread_fail'));
    return res;
  }
  const saved: StoredAccount | null = await saveCurrentAccount(latest);
  if (saved === null) {
    res.error = t($r('app.string.at_acct_login_save_fail'));
    return res;
  }
  res.ok = true;
  res.switched = true;
  res.scopeId = saved.scopeId;
  res.label = saved.label;
  hilog.info(LOG_DOMAIN, LOG_TAG,
    'add ok scope=%{public}s label=%{public}s entry=%{public}s entryWan=%{public}s mode=%{public}s',
    saved.scopeId, saved.label, redactUrlForLog(saved.entryUrl),
    saved.entryUrlWan.length > 0 ? redactUrlForLog(saved.entryUrlWan) : '-', saved.addressMode);
  return res;
}

// 移除账号（仅非当前；当前账号拒绝并回错）。先删 vault 中该账号 4 类凭据，再删元数据；
// 清该账号 scopeId 的 RDB/atc 缓存（若与当前连接同 scopeId 则不清，防误清当前账号缓存；
// 同 mxid 异 server 的两个账号 scopeId 不同，互不误清）。
export async function removeAccount(scopeIdInput: string): Promise<AccountActionResult> {
  const res: AccountActionResult = actionResult();
  const ctx: Context | null = getCoreContext();
  if (ctx === null) {
    res.error = t($r('app.string.at_acct_ctx_unavailable'));
    return res;
  }
  const targetScope: string = scopeIdInput.trim();
  if (targetScope.length === 0) {
    res.error = t($r('app.string.at_acct_not_found'));
    return res;
  }
  let doc: AccountsDoc;
  try {
    doc = await loadDoc(ctx);
  } catch (e) {
    res.error = errMsg(e as Error);
    return res;
  }
  try {
    await syncCurrentIntoDoc(ctx, doc);
  } catch (e) {
    res.error = tf($r('app.string.at_acct_save_current_fail'), errMsg(e as Error));
    return res;
  }
  const acc: StoredAccount | null = findAccount(doc, targetScope);
  if (acc === null) {
    res.error = t($r('app.string.at_acct_not_found'));
    return res;
  }
  res.scopeId = acc.scopeId;
  res.label = acc.label;
  let cur: AtConnection | null = null;
  try {
    cur = await loadConnection(ctx);
  } catch (e) {
    cur = null;
  }
  const curScope: string = cur !== null && hasMatrixIdentity(cur) ? accountScopeIdOf(cur) : '';
  if (curScope === acc.scopeId) {
    res.error = t($r('app.string.at_acct_remove_current_denied'));
    return res;
  }
  // 删 vault 凭据（4 类）；失败（HUKS 清理失败）则保留元数据，允许重试
  try {
    await removeSecret(accountVaultAlias(acc.scopeId, SECRET_KIND_MATRIX_TOKEN));
    await removeSecret(accountVaultAlias(acc.scopeId, SECRET_KIND_CONTROLLER_TOKEN));
    await removeSecret(accountVaultAlias(acc.scopeId, SECRET_KIND_ADMIN_PASSWORD));
    await removeSecret(accountVaultAlias(acc.scopeId, SECRET_KIND_CONSOLE_SESSION));
    // 按地址凭据（entry/controller/matrix 六槽；不存在也删，幂等）
    for (const key of ACC_ADDR_KEYS) {
      await removeSecret(accAddrAlias(acc.scopeId, key));
    }
  } catch (e) {
    res.error = tf($r('app.string.at_acct_clean_creds_fail'), errMsg(e as Error));
    return res;
  }
  // 删元数据
  const next: StoredAccount[] = [];
  for (const a of doc.accounts) {
    if (a.scopeId !== acc.scopeId) {
      next.push(a);
    }
  }
  if (next.length === doc.accounts.length) {
    res.error = t($r('app.string.at_acct_not_found'));
    return res;
  }
  doc.accounts = next;
  if (doc.currentScopeId === acc.scopeId) {
    doc.currentScopeId = curScope;
  }
  try {
    await writeDoc(ctx, doc);
  } catch (e) {
    res.error = tf($r('app.string.at_acct_meta_write_fail'), errMsg(e as Error));
    return res;
  }
  // 清该账号本地缓存（RDB/atc）：按 scopeId（serverKey:mxid）而非裸 mxid——同 mxid
  // 异 server 的两个账号存储域不同，必须只清被移除账号自己的域。
  if (acc.scopeId.length > 0 && acc.scopeId !== curScope) {
    void accountClearAll(acc.scopeId);
    void atcClearAccount(acc.scopeId);
  }
  res.ok = true;
  hilog.info(LOG_DOMAIN, LOG_TAG, 'remove ok scopeLen=%{public}d labelLen=%{public}d',
    acc.scopeId.length, acc.label.length);
  return res;
}

// 退出当前账号（沿用 clearConnection 语义：清当前连接 + 当前 acct 缓存 + 内存 reset），
// 但保留账号列表与 vault 凭据（可再次点账号切回）；先把当前连接入库，保证未入库的老账号
// 退出后仍在列表。入库失败（如 vault 不可用）→ 中止退出并诚实回错，避免丢账号。
export async function logoutCurrentAccount(): Promise<AccountActionResult> {
  const res: AccountActionResult = actionResult();
  const ctx: Context | null = getCoreContext();
  if (ctx === null) {
    res.error = t($r('app.string.at_acct_ctx_unavailable'));
    return res;
  }
  let cur: AtConnection | null = null;
  try {
    cur = await loadConnection(ctx);
  } catch (e) {
    cur = null;
  }
  if (cur !== null && hasMatrixIdentity(cur)) {
    res.scopeId = accountScopeIdOf(cur);
    res.label = localPartOf(cur.matrix.userId);
  }
  // 退出前把当前连接入库 + 令牌进 vault（老单账号首次入库；账号列表保留供切回）
  try {
    const doc: AccountsDoc = await loadDoc(ctx);
    if (await syncCurrentIntoDoc(ctx, doc)) {
      await writeDoc(ctx, doc);
    }
  } catch (e) {
    res.error = tf($r('app.string.at_acct_save_current_fail'), errMsg(e as Error));
    return res;
  }
  try {
    await clearConnection(ctx);
  } catch (e) {
    res.error = errMsg(e as Error);
    return res;
  }
  // 清除活跃指针（账号列表本身不动）
  try {
    const doc: AccountsDoc = await loadDoc(ctx);
    if (doc.currentScopeId.length > 0) {
      doc.currentScopeId = '';
      await writeDoc(ctx, doc);
    }
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'logout: clear currentScopeId FAIL: %{public}s', errMsg(e as Error));
  }
  res.ok = true;
  hilog.info(LOG_DOMAIN, LOG_TAG, 'logout ok (accounts + vault kept)');
  return res;
}

// ── 添加账号：Matrix m.login.password 直拨（与本地 POST /login 同协议/地址环/凭据）──

// ── 添加账号：Matrix m.login.password 登录（共享实现 AtLoginDiag.matrixPasswordLogin：
//    与本地 POST /login 同协议/地址环/凭据；429 限流 / 401-403 网关鉴权与账密错归因同口径）──

async function loginMatrix(conn: AtConnection, user: string, password: string): Promise<MatrixLoginOutcome> {
  const out: MatrixLoginOutcome = {
    ok: false,
    matrix: { userId: '', accessToken: '', deviceId: '' },
    error: ''
  };
  const res: MatrixLoginResult = await matrixPasswordLogin(conn, user, password);
  if (res.ok) {
    out.matrix = { userId: res.userId, accessToken: res.accessToken, deviceId: res.deviceId };
    out.ok = true;
    return out;
  }
  if (res.kind === 'rate_limited' || res.kind === 'auth') {
    out.error = res.text;
    return out;
  }
  if (res.kind === 'bad_json') {
    out.error = t($r('app.string.at_acct_matrix_bad_json'));
    return out;
  }
  if (res.kind === 'missing') {
    out.error = t($r('app.string.at_acct_matrix_missing_fields'));
    return out;
  }
  if (res.kind === 'http' && res.status >= 400) {
    out.error = tf($r('app.string.at_acct_matrix_http_fail'), res.status, res.detail);
    return out;
  }
  out.error = tf($r('app.string.at_cfg_login_all_fail'), res.detail + pinnedNote(conn, 'matrix'));
  return out;
}
