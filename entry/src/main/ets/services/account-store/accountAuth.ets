/*
 * 账号仓库 —— 按地址鉴权与地址还原。
 *
 * 域划分：每地址认证元数据与账号级按地址凭据 helper（ACC_ADDR_KEYS 六槽别名
 *   accAddrAlias / connSlotAuth/accSlotAuth/authOfStored/authOfSlotSecrets/…）
 *   + 添加账号表单鉴权裁决（resolveAddAuth：none→null / 新凭据直用 / 留空+stored 沿用
 *   当前连接同槽同 URL/类型凭据）+ 连接→档案快照（profileFromConn，authVersion=1）
 *   + 档案+凭据组→连接还原（applyAccountAddresses/buildConnectionForAccount/
 *   buildAddTarget）+ 旧 controller-token 失效判定（staleControllerTokenForIdentity，
 *   非 L1/L2 identity 的旧 token 不恢复）。
 *   不变量：地址鉴权不改 scope；authVersion=0 旧档案同 server 切换沿用当前连接同槽已存
 *   凭据（旧档案兼容行为）；authVersion=1 新档案以档案+vault 为准（none 即清空，不把上一
 *   账号 auth 带给新账号）。
 * 纯逻辑（无 preferences/Context 副作用；accAddrAlias 用 CredentialVault 纯别名构造）；
 *   依赖方向 ./accountProfile + ConnectionStore + AccountScope + settings/accountAddr +
 *   RoleLevel。
 */

import {
  AtAddress,
  AtAddressAuth,
  AtConnection,
  AtMyIdentity,
  controllerAddrSignature,
  deriveEntryAddressesDualWithAuth,
  emptyConnection,
  emptyMyIdentity,
  normalizeAddressMode,
  normalizeEntryUrl,
  EntryAddresses
} from '../ConnectionStore';
import {
  ServerAddressSets,
  accountScopeIdOf,
  addressSetsCompatible,
  addressSetsOfConn,
  addressSetsOfProfile,
  serverKeyOf
} from '../AccountScope';
import { AccountAddrAuthInput, AccountAddrPlan } from '../settings/accountAddr';
import { accountVaultAlias } from '../security/CredentialVault';
import { ROLE_LEVEL_L2, normalizeRoleLevel } from '../RoleLevel';
import {
  StoredAddrAuth,
  StoredAccount,
  AccountSecrets,
  AccountSecretFlags,
  localPartOf,
  slotUrlsOf,
  cleanSlotUrls,
  noneStoredAuth,
  storedAuthOf,
  authListOf
} from './accountProfile';
// 账号级按地址凭据的 key 集合（与 StoredAccount 的 entryAuth*/controllerAuth/matrixAuth 对齐）：
// entry:lan / entry:wan（统一入口双槽）+ controller:0/1（内网/外网）+ matrix:0/1。
export const ACC_ADDR_KEYS: string[] = ['entry:lan', 'entry:wan', 'controller:0', 'controller:1', 'matrix:0', 'matrix:1'];

// 旧 controllerToken 清理：identity 已 ok 且角色非 L1（产品仅 L1/L2；后端 2 或
// 历史 L3 都归一为 L2，L3 已下线）时，controllerToken
// 属旧部署/失效管理员凭据——identity-first 下 Controller API 走 Matrix token，不再需要它；
// 不恢复、不写入、并清掉 vault 账号副本（L1 保留：direct admin 通道如 docker/升级仍可能需要；
// 级别未知时保守保留旧行为）。日志只打 scope/level，绝不打印 token。
export function staleControllerTokenForIdentity(id: AtMyIdentity): boolean {
  if (id.state !== 'ok' || !id.hasPermissionLevel) {
    return false;
  }
  // non-L1（level>=2；历史 3 已归一为 2）即视为旧 controllerToken。
  return normalizeRoleLevel(id.permissionLevel) === ROLE_LEVEL_L2;
}

// 账号级按地址凭据 vault 别名：`at:vault:<scopeId>:account:addr:<key>`（与连接级
// `addr:<family>:<index>` / 4 类账号凭据分开命名空间；空值 = 删除旧别名）
export function accAddrAlias(scopeId: string, key: string): string {
  return accountVaultAlias(scopeId, `addr:${key}`);
}

function authSecretOf(a: AtAddressAuth | null): string {
  if (a === null || (a.type !== 'basic' && a.type !== 'bearer')) {
    return '';
  }
  return a.secret;
}

function slotAuthOfList(list: AtAddress[], i: number): AtAddressAuth | null {
  return i < list.length ? list[i].auth : null;
}

function slotUrlOfList(list: AtAddress[], i: number): string {
  return i < list.length ? list[i].url.trim() : '';
}

// 连接按 ACC_ADDR_KEYS 取某槽 auth（entry:lan → conn.entryAuthLan；controller:0 → 列表槽 0…）
function connSlotAuth(conn: AtConnection, key: string): AtAddressAuth | null {
  if (key === 'entry:lan') {
    return conn.entryUrl.length > 0 ? conn.entryAuthLan : null;
  }
  if (key === 'entry:wan') {
    return conn.entryUrlWan.length > 0 ? conn.entryAuthWan : null;
  }
  if (key === 'controller:0') {
    return slotAuthOfList(conn.controllerUrls, 0);
  }
  if (key === 'controller:1') {
    return slotAuthOfList(conn.controllerUrls, 1);
  }
  if (key === 'matrix:0') {
    return slotAuthOfList(conn.matrixHomeservers, 0);
  }
  return slotAuthOfList(conn.matrixHomeservers, 1);
}

export function connSlotSecret(conn: AtConnection, key: string): string {
  return authSecretOf(connSlotAuth(conn, key));
}

// 账号档案按 key 读 auth 元数据（越界 = none）
export function accSlotAuth(acc: StoredAccount, key: string): StoredAddrAuth {
  if (key === 'entry:lan') {
    return acc.entryAuthLan;
  }
  if (key === 'entry:wan') {
    return acc.entryAuthWan;
  }
  if (key === 'controller:0') {
    return acc.controllerAuth.length > 0 ? acc.controllerAuth[0] : noneStoredAuth();
  }
  if (key === 'controller:1') {
    return acc.controllerAuth.length > 1 ? acc.controllerAuth[1] : noneStoredAuth();
  }
  if (key === 'matrix:0') {
    return acc.matrixAuth.length > 0 ? acc.matrixAuth[0] : noneStoredAuth();
  }
  return acc.matrixAuth.length > 1 ? acc.matrixAuth[1] : noneStoredAuth();
}

// StoredAddrAuth + secret → AtAddressAuth（basic 需用户名+凭据；bearer 需凭据；否则 null=服务自身认证）
function authOfStored(meta: StoredAddrAuth, secret: string): AtAddressAuth | null {
  if (meta.type === 'basic') {
    const u: string = meta.username.trim();
    if (u.length > 0 && secret.length > 0) {
      const a: AtAddressAuth = { type: 'basic', username: u, secret: secret };
      return a;
    }
    return null;
  }
  if (meta.type === 'bearer' && secret.length > 0) {
    const a: AtAddressAuth = { type: 'bearer', username: '', secret: secret };
    return a;
  }
  return null;
}

function authOfSlotSecrets(acc: StoredAccount, secrets: AccountSecrets, key: string): AtAddressAuth | null {
  const sec: string = secrets.addrSecrets[key] !== undefined ? secrets.addrSecrets[key] : '';
  return authOfStored(accSlotAuth(acc, key), sec);
}

// 槽数组 + 逐槽 auth → 连接地址列表（空槽保留为空 url/auth-null 条目；拨号侧 nonHole 过滤）
function slotsToAddrsWithAuth(slots: string[], auths: Array<AtAddressAuth | null>): AtAddress[] {
  const out: AtAddress[] = [];
  for (let i = 0; i < slots.length; i++) {
    const u: string = slots[i].trim();
    const au: AtAddressAuth | null = u.length > 0 && i < auths.length ? auths[i] : null;
    const a: AtAddress = { url: u, auth: au };
    out.push(a);
  }
  return out;
}

// 槽 URL 等价（trim + 去尾斜杠；不误伤路径里的 /api——与入口归一区分）
function sameSlotUrl(a: string, b: string): boolean {
  const x: string = a.trim().replace(/\/+$/, '');
  const y: string = b.trim().replace(/\/+$/, '');
  return x.length > 0 && x === y;
}

// 添加账号表单某槽的鉴权入参 → 实际 AtAddressAuth：
//   - type=none/未填 → null（服务自身认证）；
//   - 新输入凭据 → 直接用；
//   - 留空 + stored → 沿用当前连接同槽已存凭据（仅类型/用户名一致且 curAuth 非空；URL 变更由
//     表单侧清 stored / 校验拦截）；不满足 → null（表单校验已先行拦截）。
function resolveAddAuth(input: AccountAddrAuthInput | undefined | null,
  curAuth: AtAddressAuth | null): AtAddressAuth | null {
  if (input === undefined || input === null) {
    return null;
  }
  if (input.type === 'basic') {
    const user: string = input.username.trim();
    let pw: string = input.secret.trim();
    if (pw.length === 0 && input.stored && curAuth !== null && curAuth.type === 'basic') {
      const su: string = input.storedUser.trim();
      if (su.length === 0 || curAuth.username === su) {
        pw = curAuth.secret;
      }
    }
    if (user.length > 0 && pw.length > 0) {
      const a: AtAddressAuth = { type: 'basic', username: user, secret: pw };
      return a;
    }
    return null;
  }
  if (input.type === 'bearer') {
    let tok: string = input.secret.trim();
    if (tok.length === 0 && input.stored && curAuth !== null && curAuth.type === 'bearer') {
      tok = curAuth.secret;
    }
    if (tok.length > 0) {
      const a: AtAddressAuth = { type: 'bearer', username: '', secret: tok };
      return a;
    }
  }
  return null;
}

// 当前连接里仍有效的身份缓存（userId / controller 地址指纹不匹配 → 按未知处理，不继承旧级别）
function cachedIdentityOf(conn: AtConnection): AtMyIdentity {
  const id: AtMyIdentity = conn.identity;
  if (id.state === 'none') {
    return emptyMyIdentity();
  }
  const userId: string = conn.matrix.userId.trim();
  const userOk: boolean = id.userId.length === 0 || id.userId === userId;
  const sigOk: boolean = id.controllerSignature.length === 0 ||
    id.controllerSignature === controllerAddrSignature(conn);
  if (!userOk || !sigOk) {
    return emptyMyIdentity();
  }
  return id;
}

// 档案身份 → 目标连接可用的身份缓存（账号/控制器地址不匹配 → 置空）
function accountIdentityFor(acc: StoredAccount, conn: AtConnection): AtMyIdentity {
  const id: AtMyIdentity = acc.identity;
  if (id.state === 'none') {
    return emptyMyIdentity();
  }
  const userOk: boolean = id.userId.length === 0 || id.userId === acc.matrixUserId;
  const sigOk: boolean = id.controllerSignature.length === 0 ||
    id.controllerSignature === controllerAddrSignature(conn);
  if (!userOk || !sigOk) {
    return emptyMyIdentity();
  }
  return id;
}

// 档案元数据 + 连接当前值 → 元数据快照（不含任何令牌/密码）
export function profileFromConn(conn: AtConnection, flags: AccountSecretFlags, adminUsername: string,
  lastUsedAt: number): StoredAccount {
  const userId: string = conn.matrix.userId.trim();
  const matrixUser: string = localPartOf(userId);
  const serverKey: string = serverKeyOf(conn);
  const acc: StoredAccount = {
    scopeId: accountScopeIdOf(conn),
    serverKey: serverKey,
    label: matrixUser.length > 0 ? matrixUser : userId,
    matrixUserId: userId,
    matrixUser: matrixUser,
    entryUrl: normalizeEntryUrl(conn.entryUrl),
    entryUrlWan: normalizeEntryUrl(conn.entryUrlWan ? conn.entryUrlWan : ''),
    addressMode: normalizeAddressMode(conn.addressMode ? conn.addressMode : 'auto'),
    controllerUrls: slotUrlsOf(conn.controllerUrls),
    matrixUrls: slotUrlsOf(conn.matrixHomeservers),
    entryAuthLan: storedAuthOf(conn.entryAuthLan),
    entryAuthWan: storedAuthOf(conn.entryAuthWan),
    controllerAuth: authListOf(conn.controllerUrls),
    matrixAuth: authListOf(conn.matrixHomeservers),
    authVersion: 1,
    deviceId: conn.matrix.deviceId,
    adminUsername: adminUsername,
    matrixTokenSet: flags.matrixTokenSet,
    controllerTokenSet: flags.controllerTokenSet,
    adminPasswordSet: flags.adminPasswordSet,
    consoleSessionSet: flags.consoleSessionSet,
    identity: cachedIdentityOf(conn),
    lastUsedAt: lastUsedAt
  };
  return acc;
}

// 档案地址集（含外网入口槽；统一入口按 [内网, 外网] 派生；分地址用槽数组原样）
function profileAddressSets(acc: StoredAccount): ServerAddressSets {
  return addressSetsOfProfile(acc.entryUrl, acc.entryUrlWan ? acc.entryUrlWan : '',
    acc.matrixUrls, acc.controllerUrls);
}

// 同 server 判定：地址集相等或一方为另一方的子集（补/删外网入口槽仍是同一 server）；
// 跨 server（不重叠）→ false。用于切换账号时复用当前连接（保留部署级配置/按地址凭据）。
function sameServerConn(acc: StoredAccount, cur: AtConnection | null): boolean {
  if (cur === null) {
    return false;
  }
  return addressSetsCompatible(profileAddressSets(acc), addressSetsOfConn(cur));
}

// 档案地址配置 + 每地址认证 → 连接（原地写）：
//   统一入口（任一入口非空）：entryUrl/entryUrlWan + addressMode + entryAuth*，两族列表由双槽
//     入口 + 各入口鉴权派生；
//   分地址：按 [内网, 外网] 槽回填两族列表与各槽 auth（保留空槽；auth 按档案元数据 + vault 密文）；
//   keepAuthFromCur=true（仅旧档案 authVersion<1）：同槽 URL 与当前连接一致时沿用当前连接该槽
//     已存凭据（旧档案兼容行为：旧档案无认证元数据，同 server 切换沿用当前连接按地址凭据）；
//     新档案 authVersion=1 以档案 + vault 为准——none 即清空（不把上一账号的 auth 带给新账号）；
//   地址模式一律按档案还原（auto/lan/wan 不能丢）。
function applyAccountAddresses(conn: AtConnection, acc: StoredAccount, secrets: AccountSecrets,
  prevConn: AtConnection | null, keepAuthFromCur: boolean): void {
  const lan: string = normalizeEntryUrl(acc.entryUrl);
  const wan: string = normalizeEntryUrl(acc.entryUrlWan ? acc.entryUrlWan : '');
  conn.entryUrl = lan;
  conn.entryUrlWan = wan;
  conn.addressMode = normalizeAddressMode(acc.addressMode ? acc.addressMode : 'auto');
  if (lan.length > 0 || wan.length > 0) {
    let lanAuth: AtAddressAuth | null = authOfSlotSecrets(acc, secrets, 'entry:lan');
    let wanAuth: AtAddressAuth | null = authOfSlotSecrets(acc, secrets, 'entry:wan');
    if (keepAuthFromCur && prevConn !== null) {
      if (lan.length > 0 && sameSlotUrl(prevConn.entryUrl, lan) && prevConn.entryAuthLan !== null) {
        lanAuth = prevConn.entryAuthLan;
      }
      if (wan.length > 0 && sameSlotUrl(prevConn.entryUrlWan ? prevConn.entryUrlWan : '', wan) &&
        prevConn.entryAuthWan !== null) {
        wanAuth = prevConn.entryAuthWan;
      }
    }
    const d: EntryAddresses = deriveEntryAddressesDualWithAuth(lan, wan, lanAuth, wanAuth);
    conn.entryAuthLan = d.entryAuthLan;
    conn.entryAuthWan = d.entryAuthWan;
    conn.matrixHomeservers = d.matrixHomeservers;
    conn.controllerUrls = d.controllerUrls;
    return;
  }
  conn.entryAuthLan = null;
  conn.entryAuthWan = null;
  const mxSlots: string[] = cleanSlotUrls(acc.matrixUrls);
  const ctlSlots: string[] = cleanSlotUrls(acc.controllerUrls);
  const mxAuths: Array<AtAddressAuth | null> = [];
  for (let i = 0; i < mxSlots.length; i++) {
    let au: AtAddressAuth | null = authOfSlotSecrets(acc, secrets, `matrix:${i}`);
    if (keepAuthFromCur && prevConn !== null) {
      const curAu: AtAddressAuth | null = slotAuthOfList(prevConn.matrixHomeservers, i);
      const curUrl: string = slotUrlOfList(prevConn.matrixHomeservers, i);
      if (curAu !== null && sameSlotUrl(curUrl, mxSlots[i])) {
        au = curAu;
      }
    }
    mxAuths.push(au);
  }
  const ctlAuths: Array<AtAddressAuth | null> = [];
  for (let i = 0; i < ctlSlots.length; i++) {
    let au: AtAddressAuth | null = authOfSlotSecrets(acc, secrets, `controller:${i}`);
    if (keepAuthFromCur && prevConn !== null) {
      const curAu: AtAddressAuth | null = slotAuthOfList(prevConn.controllerUrls, i);
      const curUrl: string = slotUrlOfList(prevConn.controllerUrls, i);
      if (curAu !== null && sameSlotUrl(curUrl, ctlSlots[i])) {
        au = curAu;
      }
    }
    ctlAuths.push(au);
  }
  conn.matrixHomeservers = slotsToAddrsWithAuth(mxSlots, mxAuths);
  conn.controllerUrls = slotsToAddrsWithAuth(ctlSlots, ctlAuths);
}

// 档案 + 令牌组 + 当前连接 → 切换用新连接：
//   同 server（地址集兼容 = 相等或包含关系）复用当前连接，保留部署级配置（网关/SGLang/
//   管理员账号），应用档案的地址配置（内/外网入口、地址模式、分地址槽）/ 每地址认证 / 账号级凭据；
//   跨 server 用档案地址 + 按地址认证新建连接（不携带旧 server 的部署级配置）；
//   管理员账密 / Console 会话 / 按地址凭据按账号从 vault 恢复（同一账号自己的凭据，不跨账号）。
export function buildConnectionForAccount(acc: StoredAccount, secrets: AccountSecrets,
  cur: AtConnection | null): AtConnection {
  // 非 L1（L2；历史 L3 归一 L2）的旧 controllerToken 不恢复（见 staleControllerTokenForIdentity 注释）
  const ctlSecret: string = staleControllerTokenForIdentity(acc.identity) ? '' : secrets.controllerToken;
  const fromProfile: AtConnection = emptyConnection();
  applyAccountAddresses(fromProfile, acc, secrets, null, false);
  fromProfile.matrix = {
    userId: acc.matrixUserId,
    accessToken: secrets.matrixToken,
    deviceId: acc.deviceId
  };
  fromProfile.controllerToken = ctlSecret;
  fromProfile.adminUsername = acc.adminUsername;
  fromProfile.adminPassword = secrets.adminPassword;
  fromProfile.consoleSession = secrets.consoleSession;
  fromProfile.identity = accountIdentityFor(acc, fromProfile);
  const sameServer: boolean = sameServerConn(acc, cur);
  const target: AtConnection = sameServer && cur !== null ? cur : fromProfile;
  if (sameServer && cur !== null) {
    // 同 server 复用当前连接：部署级配置（网关/SGLang/管理员账号）沿用当前连接；地址配置 +
    // 每地址认证 + 地址模式按目标档案应用（旧档案 authVersion<1 同槽沿用当前连接已存凭据）。
    applyAccountAddresses(target, acc, secrets, cur, acc.authVersion < 1);
  }
  target.matrix = {
    userId: acc.matrixUserId,
    accessToken: secrets.matrixToken,
    deviceId: acc.deviceId
  };
  target.controllerToken = ctlSecret;
  target.adminUsername = acc.adminUsername;
  target.adminPassword = secrets.adminPassword;
  target.consoleSession = secrets.consoleSession;
  target.identity = accountIdentityFor(acc, target);
  return target;
}

// 添加账号目标连接（地址配置计划 + 每地址鉴权 → 目标连接，仅内存、不落盘）：
// 表单地址配置进连接（统一入口双槽 + 各入口鉴权；或分地址 Controller/Matrix 四槽 + 各槽鉴权；
// 含地址模式）；同 server（地址集兼容 = 相等或包含关系）复用当前连接——保留网关/SGLang/
// 管理员账号等部署级配置，地址配置/每地址鉴权/地址模式按表单应用（stored 留空 → 沿用当前
// 连接同槽已存凭据）；异 server 新建连接（不继承旧部署配置/凭据）。
// 登录成功后才由 addAccount 覆盖账号级凭据；登录失败时内存当前连接不被改（同 server 分支用副本）。
export function buildAddTarget(cur: AtConnection | null, plan: AccountAddrPlan): AtConnection {
  const probe: AtConnection = emptyConnection();
  probe.addressMode = plan.mode;
  if (plan.unified) {
    const curLanAuth: AtAddressAuth | null = cur !== null && sameSlotUrl(cur.entryUrl, plan.lan)
      ? cur.entryAuthLan : null;
    const curWanAuth: AtAddressAuth | null = cur !== null && cur.entryUrlWan.length > 0 &&
      sameSlotUrl(cur.entryUrlWan, plan.wan) ? cur.entryAuthWan : null;
    const lanAuth: AtAddressAuth | null = resolveAddAuth(plan.entryAuthLan, curLanAuth);
    const wanAuth: AtAddressAuth | null = resolveAddAuth(plan.entryAuthWan, curWanAuth);
    probe.entryUrl = plan.lan;
    probe.entryUrlWan = plan.wan;
    const d: EntryAddresses = deriveEntryAddressesDualWithAuth(plan.lan, plan.wan, lanAuth, wanAuth);
    probe.entryAuthLan = d.entryAuthLan;
    probe.entryAuthWan = d.entryAuthWan;
    probe.matrixHomeservers = d.matrixHomeservers;
    probe.controllerUrls = d.controllerUrls;
  } else {
    const mxAuths: Array<AtAddressAuth | null> = [];
    for (let i = 0; i < plan.matrixSlots.length; i++) {
      const curAuth: AtAddressAuth | null = cur !== null &&
        sameSlotUrl(slotUrlOfList(cur.matrixHomeservers, i), plan.matrixSlots[i])
        ? slotAuthOfList(cur.matrixHomeservers, i) : null;
      mxAuths.push(resolveAddAuth(i < plan.matrixAuth.length ? plan.matrixAuth[i] : undefined, curAuth));
    }
    const ctlAuths: Array<AtAddressAuth | null> = [];
    for (let i = 0; i < plan.controllerSlots.length; i++) {
      const curAuth: AtAddressAuth | null = cur !== null &&
        sameSlotUrl(slotUrlOfList(cur.controllerUrls, i), plan.controllerSlots[i])
        ? slotAuthOfList(cur.controllerUrls, i) : null;
      ctlAuths.push(resolveAddAuth(i < plan.controllerAuth.length ? plan.controllerAuth[i] : undefined, curAuth));
    }
    probe.entryUrl = '';
    probe.entryUrlWan = '';
    probe.entryAuthLan = null;
    probe.entryAuthWan = null;
    probe.matrixHomeservers = slotsToAddrsWithAuth(plan.matrixSlots, mxAuths);
    probe.controllerUrls = slotsToAddrsWithAuth(plan.controllerSlots, ctlAuths);
  }
  if (cur === null) {
    return probe;
  }
  const probeSets: ServerAddressSets = addressSetsOfProfile(probe.entryUrl, probe.entryUrlWan,
    plan.matrixSlots, plan.controllerSlots);
  if (!addressSetsCompatible(probeSets, addressSetsOfConn(cur))) {
    return probe;
  }
  // 同 server：复制当前连接（保留网关/SGLang/管理员账号等部署级配置），地址配置 + 每地址鉴权 +
  // 地址模式按表单应用（列表/入口鉴权均以 probe 为准；显式 none 即清空，不继承上一账号 auth）
  const next: AtConnection = emptyConnection();
  next.version = cur.version;
  next.matrixHomeservers = probe.matrixHomeservers;
  next.controllerUrls = probe.controllerUrls;
  next.controllerToken = cur.controllerToken;
  next.adminUsername = cur.adminUsername;
  next.adminPassword = cur.adminPassword;
  next.gatewayAdminUrls = cur.gatewayAdminUrls;
  next.consoleSession = cur.consoleSession;
  next.sglangEnabled = cur.sglangEnabled;
  next.sglangUrls = cur.sglangUrls;
  next.addressMode = probe.addressMode;
  next.entryUrl = probe.entryUrl;
  next.entryUrlWan = probe.entryUrlWan;
  next.entryAuthLan = probe.entryAuthLan;
  next.entryAuthWan = probe.entryAuthWan;
  next.matrix = { userId: cur.matrix.userId, accessToken: cur.matrix.accessToken, deviceId: cur.matrix.deviceId };
  next.identity = cur.identity;
  next.extraKeys = cur.extraKeys;
  next.configRev = cur.configRev;
  next.configSavedAt = cur.configSavedAt;
  next.configSavedAtMs = cur.configSavedAtMs;
  return next;
}
