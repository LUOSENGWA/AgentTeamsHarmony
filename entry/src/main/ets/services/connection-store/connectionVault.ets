/*
 * 连接持久化 —— 凭据保险库接线侧。
 *
 * 域划分：连接级凭据的 `***` 占位 ↔ vault 密文（4 类账号凭据 + 按地址 basic·bearer secret +
 *   统一入口每入口鉴权两槽）：
 *     - scopeOfWire / hydrateWireSecrets：读盘 wire 时的密文回填（`***` 取不到值 → 诚实报读
 *       失败，不静默丢凭据、不把读失败当未配置）；
 *     - migratePlaintextWire：旧明文 wire 首次读取时先写 vault 成功再改写 `***`（幂等、
 *       失败保留旧明文可重试；overwriteExisting=false 时已有密文不覆盖）；
 *     - putConnectionSecrets / removeStaleConnectionSecrets（两段式时序：
 *       put 阶段写非空字段，remove 阶段在主键 put+flush 成功后删空值字段旧别名，主键 flush
 *       失败时旧 vault 值完整无损）+ writeConnectionSecrets（两阶段组合形态 = 既有行为）/
 *       removeConnectionSecrets：保存时按 scope 写 / 换 scope 与登出时删（账号库 `:account:`
 *       别名不动）。
 * 别名推导：at:vault:<scopeId>:<field> / :addr:<family>:<index> / :addr:entry:lan|wan
 *   （scopeId = vaultScopeOf(conn)，见 services/AccountScope.ets）。
 * 依赖方向：./connectionWire（纯模型）+ CredentialVault + AccountScope（仅 vaultScopeOf）。
 */

import { strOf, objOf } from '../JsonUtil';
import { errMsg } from '../ErrorText';
import { tf } from '../I18n';
import { vaultScopeOf } from '../AccountScope';
import {
  getSecret,
  putSecret,
  removeSecret,
  vaultAlias,
  SECRET_KIND_ADMIN_PASSWORD,
  SECRET_KIND_CONSOLE_SESSION,
  SECRET_KIND_CONTROLLER_TOKEN,
  SECRET_KIND_MATRIX_TOKEN
} from '../security/CredentialVault';
import {
  AtAddressAuth,
  AtAddress,
  AtConnection,
  FAMILY_KEYS,
  ENTRY_AUTH_WIRE_KEYS,
  ENTRY_AUTH_KINDS,
  REDACTED,
  MigratedSecret,
  PlaintextMigration,
  addrSecretAlias,
  wireFamilyList,
  collectAndRedactWire,
  connectionFromWire
} from './connectionWire';
// wire 的凭据 scope（解析失败 → local:anon；只用于 vault 别名分域）
export function scopeOfWire(rec: Record<string, Object>): string {
  return vaultScopeOf(connectionFromWire(rec));
}

// 读取 vault 回填 wire 里所有 `***` 占位；返回 '' = 成功，否则返回缺失/失败字段说明。
export async function hydrateWireSecrets(rec: Record<string, Object>, scope: string): Promise<string> {
  try {
    const ct: string = strOf(rec, 'controller_token', '');
    if (ct === REDACTED) {
      const v: string | null = await getSecret(vaultAlias(scope, SECRET_KIND_CONTROLLER_TOKEN));
      if (v === null || v.length === 0) {
        return 'controller_token';
      }
      rec['controller_token'] = v;
    }
    const ap: string = strOf(rec, 'admin_password', '');
    if (ap === REDACTED) {
      const v: string | null = await getSecret(vaultAlias(scope, SECRET_KIND_ADMIN_PASSWORD));
      if (v === null || v.length === 0) {
        return 'admin_password';
      }
      rec['admin_password'] = v;
    }
    const cs: string = strOf(rec, 'console_session', '');
    if (cs === REDACTED) {
      const v: string | null = await getSecret(vaultAlias(scope, SECRET_KIND_CONSOLE_SESSION));
      if (v === null || v.length === 0) {
        return 'console_session';
      }
      rec['console_session'] = v;
    }
    const mRec: Record<string, Object> | null = objOf(rec['matrix']);
    if (mRec !== null && strOf(mRec, 'access_token', '') === REDACTED) {
      const v: string | null = await getSecret(vaultAlias(scope, SECRET_KIND_MATRIX_TOKEN));
      if (v === null || v.length === 0) {
        return 'matrix.access_token';
      }
      mRec['access_token'] = v;
    }
    // 统一入口每入口鉴权 `***` 回填（缺值诚实报读失败）
    for (let i = 0; i < ENTRY_AUTH_WIRE_KEYS.length; i++) {
      const auth: Record<string, Object> | null = objOf(rec[ENTRY_AUTH_WIRE_KEYS[i]]);
      if (auth === null) {
        continue;
      }
      const type: string = strOf(auth, 'type', '');
      const alias: string = vaultAlias(scope, ENTRY_AUTH_KINDS[i]);
      if (type === 'basic' && strOf(auth, 'password', '') === REDACTED) {
        const v: string | null = await getSecret(alias);
        if (v === null || v.length === 0) {
          return `${ENTRY_AUTH_WIRE_KEYS[i]}.password`;
        }
        auth['password'] = v;
      } else if (type === 'bearer' && strOf(auth, 'token', '') === REDACTED) {
        const v: string | null = await getSecret(alias);
        if (v === null || v.length === 0) {
          return `${ENTRY_AUTH_WIRE_KEYS[i]}.token`;
        }
        auth['token'] = v;
      }
    }
    for (const fam of FAMILY_KEYS) {
      const list: Object[] = wireFamilyList(rec, fam);
      for (let i = 0; i < list.length; i++) {
        const addrRec: Record<string, Object> | null = objOf(list[i]);
        if (addrRec === null) {
          continue;
        }
        const auth: Record<string, Object> | null = objOf(addrRec['auth']);
        if (auth === null) {
          continue;
        }
        const type: string = strOf(auth, 'type', '');
        if (type === 'basic' && strOf(auth, 'password', '') === REDACTED) {
          const v: string | null = await getSecret(addrSecretAlias(scope, fam, i));
          if (v === null || v.length === 0) {
            return `auth.${fam}[${i}].password`;
          }
          auth['password'] = v;
        } else if (type === 'bearer' && strOf(auth, 'token', '') === REDACTED) {
          const v: string | null = await getSecret(addrSecretAlias(scope, fam, i));
          if (v === null || v.length === 0) {
            return `auth.${fam}[${i}].token`;
          }
          auth['token'] = v;
        }
      }
    }
  } catch (e) {
    return tf($r('app.string.at_conn_read_creds_fail'), errMsg(e as Error));
  }
  return '';
}

// 把一份 wire 里的明文凭据写入 vault 并返回脱敏后的 wire（幂等；vault 失败 → failed 保留原明文）。
// overwriteExisting=false 用于备份键/镜像副本：当前 vault 里的值（= 主键最新权威）优先，
// 副本里的旧明文只负责「脱敏」——别名已存在就不覆盖（否则旧备份会把当前新 token 盖回去）。
export async function migratePlaintextWire(raw: string, overwriteExisting: boolean = true): Promise<PlaintextMigration> {
  const res: PlaintextMigration = { raw: raw, changed: false, failed: false, error: '' };
  if (raw.length === 0) {
    return res;
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (e) {
    return res;
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  if (rec === null) {
    return res;
  }
  const scope: string = scopeOfWire(rec);
  let work: Record<string, Object>;
  try {
    const clone: Record<string, Object> | null = objOf(JSON.parse(raw) as Object);
    if (clone === null) {
      return res;
    }
    work = clone;
  } catch (e) {
    return res;
  }
  const secrets: MigratedSecret[] = collectAndRedactWire(work, scope);
  if (secrets.length === 0) {
    return res;
  }
  try {
    // 先写 vault 成功（任一失败 → 不返回脱敏 raw，调用方保留旧明文，下次重试）
    for (const s of secrets) {
      if (overwriteExisting) {
        await putSecret(s.alias, s.value);
      } else {
        const existing: string | null = await getSecret(s.alias);
        if (existing === null || existing.length === 0) {
          await putSecret(s.alias, s.value);
        }
      }
    }
  } catch (e) {
    res.failed = true;
    res.error = errMsg(e as Error);
    return res;
  }
  res.raw = JSON.stringify(work);
  res.changed = true;
  return res;
}

// put 阶段（saveConnection 时序修正）：只把非空字段的新值写入 vault；
// 空值字段不在此动（其旧别名由 remove 阶段在主键 put+flush 成功之后删除——备份键/主键
// put+flush 失败时旧 vault 值完整无损，磁盘旧配置仍可回填，凭据不丢）。put 失败抛错由
// saveConnection 中止落盘。
export async function putConnectionSecrets(conn: AtConnection, scope: string): Promise<void> {
  const top: string[] = [
    SECRET_KIND_MATRIX_TOKEN, SECRET_KIND_CONTROLLER_TOKEN,
    SECRET_KIND_ADMIN_PASSWORD, SECRET_KIND_CONSOLE_SESSION
  ];
  const topValues: string[] = [
    conn.matrix.accessToken, conn.controllerToken, conn.adminPassword, conn.consoleSession
  ];
  for (let i = 0; i < top.length; i++) {
    if (topValues[i].length > 0) {
      await putSecret(vaultAlias(scope, top[i]), topValues[i]);
    }
  }
  for (const fam of FAMILY_KEYS) {
    const list: AtAddress[] = familyAddressesOf(conn, fam);
    for (let i = 0; i < list.length; i++) {
      const auth: AtAddressAuth | null = list[i].auth;
      const sec: string = auth !== null ? auth.secret : '';
      if (sec.length > 0) {
        await putSecret(addrSecretAlias(scope, fam, i), sec);
      }
    }
  }
  // 统一入口每入口鉴权（固定两槽别名；非空才写；换 scope 时旧 scope 由
  // removeConnectionSecrets 清理）
  for (let i = 0; i < ENTRY_AUTH_KINDS.length; i++) {
    const auth: AtAddressAuth | null = i === 0 ? conn.entryAuthLan : conn.entryAuthWan;
    const hasUrl: boolean = i === 0 ? conn.entryUrl.length > 0 : conn.entryUrlWan.length > 0;
    const sec: string = hasUrl && auth !== null ? auth.secret : '';
    if (sec.length > 0) {
      await putSecret(vaultAlias(scope, ENTRY_AUTH_KINDS[i]), sec);
    }
  }
}

// remove 阶段（saveConnection 时序修正）：删空值字段的旧别名 + 列表缩短后的残留别名
//（prevConn 仅用于清掉缩短索引的旧别名）。必须在主键 put+flush 成功之后调用
//（saveConnection 调用序：put 阶段 → 备份键 put+flush → 主键 put+flush → remove 阶段 →
// 文件镜像）；主键 flush 失败 throw 时本阶段不会执行，旧 vault 值完整无损。
export async function removeStaleConnectionSecrets(conn: AtConnection, scope: string,
  prevConn: AtConnection | null): Promise<void> {
  const top: string[] = [
    SECRET_KIND_MATRIX_TOKEN, SECRET_KIND_CONTROLLER_TOKEN,
    SECRET_KIND_ADMIN_PASSWORD, SECRET_KIND_CONSOLE_SESSION
  ];
  const topValues: string[] = [
    conn.matrix.accessToken, conn.controllerToken, conn.adminPassword, conn.consoleSession
  ];
  for (let i = 0; i < top.length; i++) {
    if (topValues[i].length === 0) {
      await removeSecret(vaultAlias(scope, top[i]));
    }
  }
  for (const fam of FAMILY_KEYS) {
    const list: AtAddress[] = familyAddressesOf(conn, fam);
    const prevList: AtAddress[] = prevConn !== null ? familyAddressesOf(prevConn, fam) : [];
    const maxLen: number = Math.max(list.length, prevList.length);
    for (let i = 0; i < maxLen; i++) {
      let sec: string = '';
      if (i < list.length) {
        const auth: AtAddressAuth | null = list[i].auth;
        if (auth !== null) {
          sec = auth.secret;
        }
      }
      if (sec.length === 0) {
        await removeSecret(addrSecretAlias(scope, fam, i));
      }
    }
  }
  // 统一入口每入口鉴权（固定两槽别名；空/无 auth = 删除旧别名；换 scope 时旧 scope 由
  // removeConnectionSecrets 清理）
  for (let i = 0; i < ENTRY_AUTH_KINDS.length; i++) {
    const auth: AtAddressAuth | null = i === 0 ? conn.entryAuthLan : conn.entryAuthWan;
    const hasUrl: boolean = i === 0 ? conn.entryUrl.length > 0 : conn.entryUrlWan.length > 0;
    const sec: string = hasUrl && auth !== null ? auth.secret : '';
    if (sec.length === 0) {
      await removeSecret(vaultAlias(scope, ENTRY_AUTH_KINDS[i]));
    }
  }
}

// 组合形态（put 阶段 + remove 阶段依次执行）= 既有行为。供无需 flush 窗口保护的调用方
// / 自测镜像执行使用；saveConnection 本身不用本函数（它用两段式调用序收窄崩溃窗口，见
// ConnectionStore.saveConnection 注释）。
export async function writeConnectionSecrets(conn: AtConnection, scope: string,
  prevConn: AtConnection | null): Promise<void> {
  await putConnectionSecrets(conn, scope);
  await removeStaleConnectionSecrets(conn, scope, prevConn);
}

// 删除某连接 scope 的连接级凭据（登出 / 换 scope 清理；账号库 `:account:` 别名不动）
export async function removeConnectionSecrets(conn: AtConnection | null, scope: string): Promise<void> {
  if (scope.length === 0) {
    return;
  }
  const kinds: string[] = [
    SECRET_KIND_MATRIX_TOKEN, SECRET_KIND_CONTROLLER_TOKEN,
    SECRET_KIND_ADMIN_PASSWORD, SECRET_KIND_CONSOLE_SESSION
  ];
  for (const k of kinds) {
    await removeSecret(vaultAlias(scope, k));
  }
  for (const fam of FAMILY_KEYS) {
    const list: AtAddress[] = conn !== null ? familyAddressesOf(conn, fam) : [];
    for (let i = 0; i < list.length; i++) {
      await removeSecret(addrSecretAlias(scope, fam, i));
    }
  }
  // 统一入口每入口鉴权别名（固定两槽；无 conn 也清，防换 scope/登出残留）
  for (const kind of ENTRY_AUTH_KINDS) {
    await removeSecret(vaultAlias(scope, kind));
  }
}

function familyAddressesOf(conn: AtConnection, family: string): AtAddress[] {
  if (family === 'matrix') {
    return conn.matrixHomeservers;
  }
  if (family === 'controller') {
    return conn.controllerUrls;
  }
  if (family === 'gateway') {
    return conn.gatewayAdminUrls;
  }
  return conn.sglangUrls;
}
