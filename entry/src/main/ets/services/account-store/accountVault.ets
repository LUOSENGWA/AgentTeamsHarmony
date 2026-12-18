/*
 * 账号仓库 —— 凭据保险库侧。
 *
 * 域划分：账号级凭据密文在 CredentialVault 的读写（`at:vault:<scopeId>:account:matrixToken |
 *   :account:controllerToken | :account:adminPassword | :account:consoleSession` 四类 +
 *   `:account:addr:<entry:lan|entry:wan|controller:0|1|matrix:0|1>` 六槽按地址凭据；与连接级
 *   `addr:<family>:<index>` 分开命名空间，绝不落 prefs 明文）：
 *     - readSecretsForAccount：读回 4+6 槽凭据组（缺失诚实报错；标记与 vault 实际不符时
 *       flagsChanged=true 供调用方校正落盘）；
 *     - migrateV1Doc：旧 v1 明文账号文档（含明文 token）→ v2 元数据 + vault 凭据
 *       （去重同 scopeId 取 lastUsedAt 更新者；失败即抛：不写 v2、不删 v1，保留重试机会）；
 *     - findOrMigratePrev：同 server 换 scopeId（补/删外网入口槽）的档案 + 4 类凭据 +
 *       6 槽按地址凭据迁移（不产生重复行、不重登；不匹配 → null 按新账号处理）。
 *   不存明文密码：Matrix 密码只在登录请求里用一次即弃，从不入库。
 * 依赖方向：./accountProfile + ./accountAuth + CredentialVault + AccountScope。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import { Context } from '@kit.AbilityKit';
import { AtConnection } from '../ConnectionStore';
import {
  ServerAddressSets,
  accountScopeIdOfProfile,
  addressSetsCompatible,
  addressSetsOfConn,
  addressSetsOfProfile,
  serverKeyOfAddresses
} from '../AccountScope';
import {
  getSecret,
  putSecret,
  removeSecret,
  accountVaultAlias,
  SECRET_KIND_ADMIN_PASSWORD,
  SECRET_KIND_CONSOLE_SESSION,
  SECRET_KIND_CONTROLLER_TOKEN,
  SECRET_KIND_MATRIX_TOKEN
} from '../security/CredentialVault';
import { errMsg } from '../ErrorText';
import { t, tf } from '../I18n';
import {
  LOG_DOMAIN,
  LOG_TAG,
  StoredAddrAuth,
  StoredAccount,
  AccountsDoc,
  AccountSecrets,
  V1AccountRecord,
  V1Doc,
  V1MigratedRecord,
  emptyDoc,
  emptySecrets,
  noneStoredAuth,
  findAccountIndex,
  findAccount,
  parseV1Doc
} from './accountProfile';
import {
  ACC_ADDR_KEYS,
  staleControllerTokenForIdentity,
  accAddrAlias,
  accSlotAuth
} from './accountAuth';
// 读取账号凭据结果（切换用）
export interface SecretReadResult {
  secrets: AccountSecrets;
  matrixTokenSet: boolean;
  controllerTokenSet: boolean;
  adminPasswordSet: boolean;
  consoleSessionSet: boolean;
  flagsChanged: boolean;
  error: string;
}

// 迁移 v1 明文账号文档 → v2 元数据 + vault 凭据（不写盘，由调用方写 v2 后删 v1）
export async function migrateV1Doc(ctx: Context, raw: string): Promise<AccountsDoc> {
  void ctx;
  const out: AccountsDoc = emptyDoc();
  const v1: V1Doc = parseV1Doc(raw);
  if (v1.accounts.length === 0) {
    return out;
  }
  // 去重（同 scopeId 取 lastUsedAt 更新者）
  const chosen: V1MigratedRecord[] = [];
  let currentScope: string = '';
  for (const rec of v1.accounts) {
    const serverKey: string = serverKeyOfAddresses(rec.entryUrl, rec.matrixUrls, rec.controllerUrls);
    const scopeId: string = accountScopeIdOfProfile(rec.entryUrl, rec.matrixUrls, rec.controllerUrls,
      rec.matrixUserId);
    if (serverKey.length === 0 || scopeId.length === 0) {
      continue;
    }
    if (rec.legacyId === v1.currentId || scopeId === v1.currentId) {
      currentScope = scopeId;
    }
    let replaced: boolean = false;
    for (let i = 0; i < chosen.length; i++) {
      if (chosen[i].scopeId === scopeId) {
        if (rec.lastUsedAt >= chosen[i].record.lastUsedAt) {
          chosen[i] = { legacyId: rec.legacyId, scopeId: scopeId, serverKey: serverKey, record: rec };
        }
        replaced = true;
        break;
      }
    }
    if (!replaced) {
      chosen.push({ legacyId: rec.legacyId, scopeId: scopeId, serverKey: serverKey, record: rec });
    }
  }
  if (chosen.length === 0) {
    return out;
  }
  for (const item of chosen) {
    const rec: V1AccountRecord = item.record;
    // 明文 token → vault（失败即抛：不写 v2、不删 v1，保留重试机会）
    await putSecret(accountVaultAlias(item.scopeId, SECRET_KIND_MATRIX_TOKEN), rec.accessToken);
    // 非 L1（L2；历史 L3 归一 L2）旧 controllerToken 视为失效 admin 凭据：v1 迁移时也不写入 vault
    const staleCtl: boolean = staleControllerTokenForIdentity(rec.identity);
    if (!staleCtl && rec.controllerToken.length > 0) {
      await putSecret(accountVaultAlias(item.scopeId, SECRET_KIND_CONTROLLER_TOKEN), rec.controllerToken);
    }
    const acc: StoredAccount = {
      scopeId: item.scopeId,
      serverKey: item.serverKey,
      label: rec.label,
      matrixUserId: rec.matrixUserId,
      matrixUser: rec.matrixUser,
      entryUrl: rec.entryUrl,
      entryUrlWan: '',
      addressMode: 'auto',
      controllerUrls: rec.controllerUrls,
      matrixUrls: rec.matrixUrls,
      // v1 无每地址认证元数据：缺省 none + authVersion=0（旧档案兼容：同 server 切换沿用当前连接凭据）
      entryAuthLan: noneStoredAuth(),
      entryAuthWan: noneStoredAuth(),
      controllerAuth: rec.controllerUrls.map((): StoredAddrAuth => noneStoredAuth()),
      matrixAuth: rec.matrixUrls.map((): StoredAddrAuth => noneStoredAuth()),
      authVersion: 0,
      deviceId: rec.deviceId,
      adminUsername: '',
      matrixTokenSet: true,
      controllerTokenSet: !staleCtl && rec.controllerToken.length > 0,
      adminPasswordSet: false,
      consoleSessionSet: false,
      identity: rec.identity,
      lastUsedAt: rec.lastUsedAt
    };
    out.accounts.push(acc);
  }
  out.currentScopeId = currentScope.length > 0 && findAccountIndex(out, currentScope) >= 0 ? currentScope : '';
  return out;
}

// ── 当前连接 → 仓库同步（旧单账号迁移 + 令牌入库 + 身份刷新）──────────────

// 同 server 换 scopeId 的账号迁移（外网入口参与 serverKey/scopeId）。
// 给既有账号补/删外网入口槽后，当前连接的 scopeId 会变；若不迁移，旧档案行会留在列表里
// （同一账号重复行），且账号级 vault 凭据（`:account:` 别名按 scopeId 分域）跟不过去。
// 命中条件：同一 matrixUserId + 地址集兼容（相等或一方为另一方的子集 = 同一 server，如
// LAN-only 档案 ↔ LAN+WAN 档案）。迁移动作：vault 四类凭据从旧 scope 搬新 scope → 移除旧行
// → 返回旧档案快照（flags/adminUsername/identity 供调用方做同账号继承与级别判定；
// scopeId 已改写为新值）。不匹配（不同账号/不同 server）→ null（按新账号处理，旧行为不变）。
export async function findOrMigratePrev(doc: AccountsDoc, conn: AtConnection,
  scopeId: string): Promise<StoredAccount | null> {
  const exact: StoredAccount | null = findAccount(doc, scopeId);
  if (exact !== null) {
    return exact;
  }
  const userId: string = conn.matrix.userId.trim();
  const curSets: ServerAddressSets = addressSetsOfConn(conn);
  if (userId.length === 0) {
    return null;
  }
  let hitIdx: number = -1;
  for (let i = 0; i < doc.accounts.length; i++) {
    const a: StoredAccount = doc.accounts[i];
    if (a.matrixUserId !== userId) {
      continue;
    }
    const sets: ServerAddressSets = addressSetsOfProfile(a.entryUrl, a.entryUrlWan ? a.entryUrlWan : '',
      a.matrixUrls, a.controllerUrls);
    if (addressSetsCompatible(sets, curSets)) {
      hitIdx = i;
      break;
    }
  }
  if (hitIdx < 0) {
    return null;
  }
  const old: StoredAccount = doc.accounts[hitIdx];
  const oldScope: string = old.scopeId;
  const kinds: string[] = [SECRET_KIND_MATRIX_TOKEN, SECRET_KIND_CONTROLLER_TOKEN,
    SECRET_KIND_ADMIN_PASSWORD, SECRET_KIND_CONSOLE_SESSION];
  const flags: boolean[] = [old.matrixTokenSet, old.controllerTokenSet,
    old.adminPasswordSet, old.consoleSessionSet];
  for (let i = 0; i < kinds.length; i++) {
    if (!flags[i]) {
      continue;
    }
    const v: string | null = await getSecret(accountVaultAlias(oldScope, kinds[i]));
    if (v === null || v.length === 0) {
      continue;
    }
    await putSecret(accountVaultAlias(scopeId, kinds[i]), v);
    try {
      await removeSecret(accountVaultAlias(oldScope, kinds[i]));
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'migrate old-scope account secret cleanup FAIL (best-effort): %{public}s',
        errMsg(e as Error));
    }
  }
  // 按地址凭据（entry/controller/matrix 六槽）随档案迁移（旧档案无元数据 → 别名不存在则跳过）
  for (const key of ACC_ADDR_KEYS) {
    const v: string | null = await getSecret(accAddrAlias(oldScope, key));
    if (v === null || v.length === 0) {
      continue;
    }
    await putSecret(accAddrAlias(scopeId, key), v);
    try {
      await removeSecret(accAddrAlias(oldScope, key));
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'migrate old-scope addr secret cleanup FAIL (best-effort): %{public}s',
        errMsg(e as Error));
    }
  }
  const next: StoredAccount[] = [];
  for (const a of doc.accounts) {
    if (a.scopeId !== oldScope) {
      next.push(a);
    }
  }
  doc.accounts = next;
  if (doc.currentScopeId === oldScope) {
    doc.currentScopeId = scopeId;
  }
  hilog.info(LOG_DOMAIN, LOG_TAG,
    'migrate same-server account scope on LAN/WAN slot change (old=%{public}s new=%{public}s)',
    oldScope, scopeId);
  const shadow: StoredAccount = {
    scopeId: scopeId,
    serverKey: old.serverKey,
    label: old.label,
    matrixUserId: old.matrixUserId,
    matrixUser: old.matrixUser,
    entryUrl: old.entryUrl,
    entryUrlWan: old.entryUrlWan,
    addressMode: old.addressMode,
    controllerUrls: old.controllerUrls,
    matrixUrls: old.matrixUrls,
    entryAuthLan: old.entryAuthLan,
    entryAuthWan: old.entryAuthWan,
    controllerAuth: old.controllerAuth,
    matrixAuth: old.matrixAuth,
    authVersion: old.authVersion,
    deviceId: old.deviceId,
    adminUsername: old.adminUsername,
    matrixTokenSet: old.matrixTokenSet,
    controllerTokenSet: old.controllerTokenSet,
    adminPasswordSet: old.adminPasswordSet,
    consoleSessionSet: old.consoleSessionSet,
    identity: old.identity,
    lastUsedAt: old.lastUsedAt
  };
  return shadow;
}

// 读取账号令牌组（切换/继承用）：matrixToken 必需；可选凭据按 *HasSecret 标记读，
// 标记为 true 但 vault 缺失 → 清标记（flagsChanged）；vault 读取报错 → error 透出。
export async function readSecretsForAccount(acc: StoredAccount): Promise<SecretReadResult> {
  const out: SecretReadResult = {
    secrets: emptySecrets(),
    matrixTokenSet: false,
    controllerTokenSet: false,
    adminPasswordSet: false,
    consoleSessionSet: false,
    flagsChanged: false,
    error: ''
  };
  let mt: string | null = null;
  try {
    mt = await getSecret(accountVaultAlias(acc.scopeId, SECRET_KIND_MATRIX_TOKEN));
  } catch (e) {
    out.error = tf($r('app.string.at_acct_read_matrix_token_fail'), errMsg(e as Error));
    return out;
  }
  if (mt === null || mt.length === 0) {
    out.error = t($r('app.string.at_acct_matrix_token_missing'));
    return out;
  }
  out.secrets.matrixToken = mt;
  out.matrixTokenSet = true;
  if (!acc.matrixTokenSet) {
    out.flagsChanged = true;
  }
  if (acc.controllerTokenSet) {
    if (staleControllerTokenForIdentity(acc.identity)) {
      // 旧部署/失效 admin token：非 L1（L2；历史 L3 归一 L2）身份 ok 时不恢复，清账号副本并清标记
      out.flagsChanged = true;
      try {
        await removeSecret(accountVaultAlias(acc.scopeId, SECRET_KIND_CONTROLLER_TOKEN));
      } catch (e) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'drop stale account controllerToken FAIL (best-effort): %{public}s',
          errMsg(e as Error));
      }
      hilog.info(LOG_DOMAIN, LOG_TAG,
        'drop stale controllerToken on restore (identity ok/non-L1) scope=%{public}s (token not logged)',
        acc.scopeId);
    } else {
      try {
        const v: string | null = await getSecret(accountVaultAlias(acc.scopeId, SECRET_KIND_CONTROLLER_TOKEN));
        if (v !== null && v.length > 0) {
          out.secrets.controllerToken = v;
          out.controllerTokenSet = true;
        } else {
          out.flagsChanged = true;
        }
      } catch (e) {
        out.error = tf($r('app.string.at_acct_read_controller_token_fail'), errMsg(e as Error));
        return out;
      }
    }
  }
  if (acc.adminPasswordSet) {
    try {
      const v: string | null = await getSecret(accountVaultAlias(acc.scopeId, SECRET_KIND_ADMIN_PASSWORD));
      if (v !== null && v.length > 0) {
        out.secrets.adminPassword = v;
        out.adminPasswordSet = true;
      } else {
        out.flagsChanged = true;
      }
      } catch (e) {
        out.error = tf($r('app.string.at_acct_read_admin_password_fail'), errMsg(e as Error));
        return out;
      }
    }
  if (acc.consoleSessionSet) {
    try {
      const v: string | null = await getSecret(accountVaultAlias(acc.scopeId, SECRET_KIND_CONSOLE_SESSION));
      if (v !== null && v.length > 0) {
        out.secrets.consoleSession = v;
        out.consoleSessionSet = true;
      } else {
        out.flagsChanged = true;
      }
      } catch (e) {
        out.error = tf($r('app.string.at_acct_read_console_session_fail'), errMsg(e as Error));
        return out;
      }
    }
  // 按地址凭据（按档案元数据 hasSecret 逐槽读；缺失 → 清该槽 hasSecret 标记并记 flagsChanged，
  // 不把缺失当已存；vault 读取报错 → 诚实回错）。旧档案（authVersion=0/hasSecret=false）跳过。
  for (const key of ACC_ADDR_KEYS) {
    const meta: StoredAddrAuth = accSlotAuth(acc, key);
    if (!meta.hasSecret) {
      continue;
    }
    try {
      const v: string | null = await getSecret(accAddrAlias(acc.scopeId, key));
      if (v !== null && v.length > 0) {
        out.secrets.addrSecrets[key] = v;
      } else {
        meta.hasSecret = false;
        out.flagsChanged = true;
      }
      } catch (e) {
        out.error = tf($r('app.string.at_acct_read_addr_creds_fail'), key, errMsg(e as Error));
        return out;
      }
    }
  return out;
}
