/*
 * 账号仓库 —— 账号档案模型与纯变换。
 *
 * 域划分：StoredAccount/AccountsDoc/AccountActionResult/AccountSecrets 等档案类型
 *   + 主机/URL 派生（localPartOf/hostOfUrl/deployHostOf/accountLevelOf/
 *   expectedControllerSig）+ 槽位与每地址认证元数据 helper（slotUrlsOf/
 *   noneStoredAuth/parseStoredAuth/storedAuthToWire/alignAuthList/sameAuthList…）
 *   + 档案等价比较（sameStrList/sameIdentity/sameAccountProfile）+ v2 元数据 wire 互转
 *   （accountToWire/parseAccountV2/docToWire/parseDocV2）+ v1 只读解析
 *   （parseV1Account/parseV1Doc）+ 排序（sortAccounts）。
 *   账号档案绝不含令牌/密码（凭据全在 CredentialVault，见 accountVault.ets）；旧账号文档
 *   缺 entryUrlWan/addressMode → 读回按 ''/auto（零迁移、不重写）。
 * 纯逻辑（仅 parseDocV2 清洗日志用 hilog）；依赖方向仅 JsonUtil / RoleLevel /
 *   ConnectionStore（纯 normalize 函数 + 类型）/ AccountScope（serverKey 派生）。
 */

import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AtAddress,
  AtAddressAuth,
  AtMyIdentity,
  emptyMyIdentity,
  normalizeAddressMode,
  normalizeEntryUrl
} from '../ConnectionStore';
import { accountScopeIdOfProfile, serverKeyOfAddresses } from '../AccountScope';
import {
  objOf,
  strOf,
  numOf,
  boolOf,
  arrOf,
  strArrOf
} from '../JsonUtil';
import { errMsg } from '../ErrorText';
import { normalizeRoleLevel } from '../RoleLevel';
export const LOG_DOMAIN: number = 0xFF00;

export const LOG_TAG: string = 'atAccounts';

const DOC_VERSION: number = 2;

// 账号档案每地址认证元数据（不含密文；密文在 CredentialVault 的账号级按地址别名：
// `at:vault:<scopeId>:account:addr:entry:lan|entry:wan|controller:0|1|matrix:0|1`）。
export interface StoredAddrAuth {
  type: string;        // none | basic | bearer
  username: string;    // basic 用户名（非机密；bearer/none = ''）
  hasSecret: boolean;  // vault 是否有该地址凭据（密文）
}

// 单个已保存账号（元数据；令牌/密码在 CredentialVault，不在本结构里）
export interface StoredAccount {
  scopeId: string;               // serverKey + ':' + matrixUserId（账号唯一标识）
  serverKey: string;             // 服务器短指纹（AccountScope.serverKeyOfAddresses）
  label: string;                 // 显示名（= matrixUser；空则回退 matrixUserId）
  matrixUserId: string;          // @user:domain
  matrixUser: string;            // Matrix 本地名（不含 @ 与域名）
  // 统一入口双槽（entryUrl = 内网入口 / entryUrlWan = 外网入口；两槽皆空 = 旧分地址形态）。
  // 旧账号文档缺 entryUrlWan / addressMode → 读回按 '' / 'auto'（零迁移）。
  entryUrl: string;
  entryUrlWan: string;
  addressMode: string;           // auto | lan | wan（旧文档缺省 = auto）
  // 地址槽（[内网, 外网] 保序；空槽保留 ''，尾部空槽省略；旧文档无 WAN 感知时首项即内网槽）：
  // 统一入口形态下两族 = 由双槽入口派生的非空列表（无空槽）；分地址形态下 = 四族表单的
  // Controller / Matrix 两族槽位（默认压缩的非空列表兼容旧文档）。
  controllerUrls: string[];
  matrixUrls: string[];
  // 每地址认证元数据（旧文档缺省 none；authVersion=0 表示旧档案无元数据 → 同 server 切换
  // 沿用当前连接同槽已存凭据的兼容行为；authVersion=1 = 档案权威）。
  entryAuthLan: StoredAddrAuth;
  entryAuthWan: StoredAddrAuth;
  controllerAuth: StoredAddrAuth[];   // 与 controllerUrls 槽位一一对齐（按槽位回填/补齐 none）
  matrixAuth: StoredAddrAuth[];       // 与 matrixUrls 槽位一一对齐
  authVersion: number;                // 1 = 含每地址认证元数据；旧文档缺省 0
  deviceId: string;              // Matrix device_id（非敏感元数据；token 在 vault）
  adminUsername: string;         // Higress Console 管理员账号名（非敏感元数据；密码在 vault）
  matrixTokenSet: boolean;       // vault 是否有 matrixToken（*HasSecret 标记）
  controllerTokenSet: boolean;   // vault 是否有 controllerToken
  adminPasswordSet: boolean;     // vault 是否有 adminPassword
  consoleSessionSet: boolean;    // vault 是否有 consoleSession
  identity: AtMyIdentity;        // 身份缓存（/me 结论；级别 chip 用）
  lastUsedAt: number;            // 最近使用时刻 ms（排序 + UI）
}

// 账号仓库文档（prefs 整份 JSON；不含任何令牌/密码）
export interface AccountsDoc {
  version: number;
  currentScopeId: string;        // 活跃账号指针；无连接/已登出时可能滞后，currentAccountId() 以磁盘连接为准
  accounts: StoredAccount[];
}

// 操作结果（切换 / 添加 / 移除 / 退出统一回执；失败带诚实原因）
export interface AccountActionResult {
  ok: boolean;
  switched: boolean;             // true = 本次确实改写了连接（当前账号点击 = already current 时 false）
  scopeId: string;
  label: string;
  error: string;
}

// 账号凭据组（只在内存/vault 之间流转；绝不落账号元数据文档）
export interface AccountSecrets {
  matrixToken: string;
  controllerToken: string;
  adminPassword: string;
  consoleSession: string;
  // 按地址凭据（key = ACC_ADDR_KEYS；空 = 无；只在内存/vault 流转）
  addrSecrets: Record<string, string>;
}

export interface AccountSecretFlags {
  matrixTokenSet: boolean;
  controllerTokenSet: boolean;
  adminPasswordSet: boolean;
  consoleSessionSet: boolean;
}

// 解析中间态（dirty = 文档内容损坏/含坏项/需重算 scopeId，读后已清洗，需要写回修盘）
export interface ParsedAccounts {
  doc: AccountsDoc;
  dirty: boolean;
}

// 旧版 v1 账号记录（只用于迁移；含明文 token，迁移后内存丢弃）
export interface V1AccountRecord {
  legacyId: string;
  label: string;
  matrixUserId: string;
  matrixUser: string;
  entryUrl: string;
  controllerUrls: string[];
  matrixUrls: string[];
  accessToken: string;
  deviceId: string;
  controllerToken: string;
  identity: AtMyIdentity;
  lastUsedAt: number;
}

export interface V1Doc {
  accounts: V1AccountRecord[];
  currentId: string;
}

// v1 → v2 迁移中间记录（去重后写 vault 用）
export interface V1MigratedRecord {
  legacyId: string;
  scopeId: string;
  serverKey: string;
  record: V1AccountRecord;
}

// ── 小工具 ──────────────────────────────────────────────────────────────
export function actionResult(): AccountActionResult {
  const r: AccountActionResult = { ok: false, switched: false, scopeId: '', label: '', error: '' };
  return r;
}

export function emptyDoc(): AccountsDoc {
  const d: AccountsDoc = { version: DOC_VERSION, currentScopeId: '', accounts: [] };
  return d;
}

export function emptySecrets(): AccountSecrets {
  const emptyAddr: Record<string, string> = {};
  const s: AccountSecrets = {
    matrixToken: '', controllerToken: '', adminPassword: '', consoleSession: '', addrSecrets: emptyAddr
  };
  return s;
}

function emptyFlags(): AccountSecretFlags {
  const f: AccountSecretFlags = {
    matrixTokenSet: false,
    controllerTokenSet: false,
    adminPasswordSet: false,
    consoleSessionSet: false
  };
  return f;
}

// Matrix 本地名：@alice:example.org → alice（与 HomePane.matrixShort 同口径）
export function localPartOf(matrixUserId: string): string {
  const raw: string = matrixUserId.trim();
  if (raw.length === 0) {
    return '';
  }
  const idx: number = raw.indexOf(':');
  const local: string = idx >= 0 ? raw.substring(0, idx) : raw;
  return local.replace(/^@+/, '');
}

// URL → host[:port]（去 scheme / path / query / fragment / userinfo；无 URL 解析依赖）
export function hostOfUrl(raw: string): string {
  let s: string = raw.trim();
  const scheme: number = s.indexOf('://');
  if (scheme >= 0) {
    s = s.substring(scheme + 3);
  }
  let cut: number = s.length;
  const marks: string[] = ['/', '?', '#'];
  for (const m of marks) {
    const i: number = s.indexOf(m);
    if (i >= 0 && i < cut) {
      cut = i;
    }
  }
  s = s.substring(0, cut);
  const at: number = s.lastIndexOf('@');
  if (at >= 0) {
    s = s.substring(at + 1);
  }
  return s;
}

// 列表里首个非空地址（跳过空槽：分地址两槽允许内网/外网之一为空）
function firstNonEmptyUrl(list: string[]): string {
  for (const raw of list) {
    const u: string = raw.trim();
    if (u.length > 0) {
      return u;
    }
  }
  return '';
}

// 账号的部署 host（内网入口优先 → 外网入口 → 首个非空 Matrix / Controller 地址；空槽跳过）
export function deployHostOf(acc: StoredAccount): string {
  let u: string = acc.entryUrl.trim();
  if (u.length === 0 && acc.entryUrlWan) {
    u = acc.entryUrlWan.trim();
  }
  if (u.length === 0) {
    u = firstNonEmptyUrl(acc.matrixUrls);
  }
  if (u.length === 0) {
    u = firstNonEmptyUrl(acc.controllerUrls);
  }
  return hostOfUrl(u);
}

// 档案地址对应的 Controller 指纹（与 ConnectionStore.controllerAddrSignature 同口径：
// 统一入口（双槽）= 归一后的 [内网, 外网] 非空入口 '|' 连接；旧分地址 = 非空 controller
// 地址去尾斜杠后 '|' 连接）。与派生连接上的 controllerAddrSignature 对表。
function expectedControllerSig(acc: StoredAccount): string {
  const lan: string = normalizeEntryUrl(acc.entryUrl);
  const wan: string = normalizeEntryUrl(acc.entryUrlWan ? acc.entryUrlWan : '');
  if (lan.length > 0 || wan.length > 0) {
    const entryParts: string[] = [];
    if (lan.length > 0) {
      entryParts.push(lan);
    }
    if (wan.length > 0 && wan !== lan) {
      entryParts.push(wan);
    }
    return entryParts.join('|');
  }
  const parts: string[] = [];
  for (const raw of acc.controllerUrls) {
    const u: string = raw.trim().replace(/\/+$/, '');
    if (u.length > 0) {
      parts.push(u);
    }
  }
  return parts.join('|');
}

// 账号级别（0 = 未知；仅 identity ok + hasPermissionLevel + 属于本账号 + 控制器指纹一致才算）。
// 产品仅 L1/L2：后端历史 3 归一为 2（L3 已下线），账号 chip 不得显 L3。
export function accountLevelOf(acc: StoredAccount): number {
  const id: AtMyIdentity = acc.identity;
  if (id.state !== 'ok' || !id.hasPermissionLevel) {
    return 0;
  }
  if (id.userId.length > 0 && acc.matrixUserId.length > 0 && id.userId !== acc.matrixUserId) {
    return 0;
  }
  if (id.controllerSignature !== expectedControllerSig(acc)) {
    return 0;
  }
  return normalizeRoleLevel(id.permissionLevel);
}

// 地址列表 → 槽数组（[内网, 外网] 保序；空槽保留 ''；尾部空槽省略）
export function slotUrlsOf(list: AtAddress[]): string[] {
  const out: string[] = [];
  for (const a of list) {
    out.push(a.url.trim());
  }
  while (out.length > 0 && out[out.length - 1].length === 0) {
    out.pop();
  }
  return out;
}

// 账号文档里的槽数组清洗：逐项 trim、保序、空槽保留、尾部空槽省略（不压紧中间空槽，
// 否则「仅外网槽有值」回填会错位到内网槽）；兼容旧文档的压缩非空列表。
export function cleanSlotUrls(list: string[]): string[] {
  const out: string[] = [];
  for (const raw of list) {
    out.push(raw.trim());
  }
  while (out.length > 0 && out[out.length - 1].length === 0) {
    out.pop();
  }
  return out;
}

// 槽数组 → 连接地址列表（空槽保留为空 url 条目；拨号侧 nonHole 过滤，槽位语义不丢）
function slotsToAddrs(slots: string[]): AtAddress[] {
  const out: AtAddress[] = [];
  for (const raw of slots) {
    const a: AtAddress = { url: raw.trim(), auth: null };
    out.push(a);
  }
  return out;
}

// ── 每地址认证元数据 / 按地址凭据 helper ────────────────────────────
export function noneStoredAuth(): StoredAddrAuth {
  const a: StoredAddrAuth = { type: 'none', username: '', hasSecret: false };
  return a;
}

function copyStoredAuth(a: StoredAddrAuth): StoredAddrAuth {
  const type: string = (a.type === 'basic' || a.type === 'bearer') ? a.type : 'none';
  const out: StoredAddrAuth = {
    type: type,
    username: type === 'basic' ? a.username : '',
    hasSecret: type !== 'none' && a.hasSecret
  };
  return out;
}

export function storedAuthOf(a: AtAddressAuth | null): StoredAddrAuth {
  if (a === null) {
    return noneStoredAuth();
  }
  const type: string = (a.type === 'basic' || a.type === 'bearer') ? a.type : 'none';
  const out: StoredAddrAuth = {
    type: type,
    username: type === 'basic' ? a.username : '',
    hasSecret: type !== 'none' && a.secret.length > 0
  };
  return out;
}

function parseStoredAuth(raw: Object | undefined): StoredAddrAuth {
  if (raw === undefined || raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    return noneStoredAuth();
  }
  const rec: Record<string, Object> = raw as Record<string, Object>;
  const t: string = strOf(rec, 'type', 'none');
  const type: string = (t === 'basic' || t === 'bearer') ? t : 'none';
  const out: StoredAddrAuth = {
    type: type,
    username: type === 'basic' ? strOf(rec, 'username', '') : '',
    hasSecret: type !== 'none' && boolOf(rec, 'hasSecret', false)
  };
  return out;
}

function storedAuthToWire(a: StoredAddrAuth): Record<string, Object> {
  const rec: Record<string, Object> = {
    'type': (a.type === 'basic' || a.type === 'bearer') ? a.type : 'none',
    'username': a.type === 'basic' ? a.username : '',
    'hasSecret': a.type !== 'none' && a.hasSecret
  };
  return rec;
}

function parseStoredAuthList(raw: Object | undefined): StoredAddrAuth[] {
  const out: StoredAddrAuth[] = [];
  if (raw === undefined || raw === null || !Array.isArray(raw)) {
    return out;
  }
  const arr: Object[] = raw as Object[];
  for (const item of arr) {
    out.push(parseStoredAuth(item));
  }
  return out;
}

export function authListOf(list: AtAddress[]): StoredAddrAuth[] {
  const out: StoredAddrAuth[] = [];
  for (const a of list) {
    out.push(storedAuthOf(a.auth));
  }
  return out;
}

function alignAuthList(slots: string[], meta: StoredAddrAuth[]): StoredAddrAuth[] {
  const out: StoredAddrAuth[] = [];
  for (let i = 0; i < slots.length; i++) {
    out.push(i < meta.length ? copyStoredAuth(meta[i]) : noneStoredAuth());
  }
  return out;
}

function sameStoredAuth(a: StoredAddrAuth, b: StoredAddrAuth): boolean {
  return a.type === b.type && a.username === b.username && a.hasSecret === b.hasSecret;
}

function sameAuthList(a: StoredAddrAuth[], b: StoredAddrAuth[]): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (!sameStoredAuth(a[i], b[i])) {
      return false;
    }
  }
  return true;
}

export function findAccountIndex(doc: AccountsDoc, scopeId: string): number {
  for (let i = 0; i < doc.accounts.length; i++) {
    if (doc.accounts[i].scopeId === scopeId) {
      return i;
    }
  }
  return -1;
}

export function findAccount(doc: AccountsDoc, scopeId: string): StoredAccount | null {
  const idx: number = findAccountIndex(doc, scopeId);
  return idx >= 0 ? doc.accounts[idx] : null;
}

export function upsertAccount(doc: AccountsDoc, acc: StoredAccount): void {
  const idx: number = findAccountIndex(doc, acc.scopeId);
  if (idx >= 0) {
    doc.accounts[idx] = acc;
  } else {
    doc.accounts.push(acc);
  }
}

function sameStrList(a: string[], b: string[]): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) {
      return false;
    }
  }
  return true;
}

// 身份比较（忽略 resolvedAtMs：每次 /me 探测该值都会变，不该触发账号档案重写）
function sameIdentity(a: AtMyIdentity, b: AtMyIdentity): boolean {
  return a.state === b.state && a.name === b.name &&
    a.permissionLevel === b.permissionLevel && a.hasPermissionLevel === b.hasPermissionLevel &&
    a.userId === b.userId && a.controllerSignature === b.controllerSignature &&
    a.error === b.error &&
    sameStrList(a.accessibleTeams, b.accessibleTeams) &&
    sameStrList(a.accessibleWorkers, b.accessibleWorkers) &&
    sameStrList(a.capabilities, b.capabilities);
}

export function sameAccountProfile(a: StoredAccount, b: StoredAccount): boolean {
  return a.scopeId === b.scopeId && a.serverKey === b.serverKey && a.label === b.label &&
    a.matrixUserId === b.matrixUserId && a.matrixUser === b.matrixUser &&
    a.entryUrl === b.entryUrl && a.entryUrlWan === b.entryUrlWan &&
    a.addressMode === b.addressMode &&
    sameStrList(a.controllerUrls, b.controllerUrls) &&
    sameStrList(a.matrixUrls, b.matrixUrls) &&
    sameStoredAuth(a.entryAuthLan, b.entryAuthLan) &&
    sameStoredAuth(a.entryAuthWan, b.entryAuthWan) &&
    sameAuthList(a.controllerAuth, b.controllerAuth) &&
    sameAuthList(a.matrixAuth, b.matrixAuth) &&
    a.authVersion === b.authVersion &&
    a.deviceId === b.deviceId &&
    a.adminUsername === b.adminUsername &&
    a.matrixTokenSet === b.matrixTokenSet &&
    a.controllerTokenSet === b.controllerTokenSet &&
    a.adminPasswordSet === b.adminPasswordSet &&
    a.consoleSessionSet === b.consoleSessionSet &&
    a.lastUsedAt === b.lastUsedAt &&
    sameIdentity(a.identity, b.identity);
}

// ── 序列化（v2 元数据 wire；绝不含令牌/密码）─────────────────────────────
function identityToWire(m: AtMyIdentity): Record<string, Object> {
  const rec: Record<string, Object> = {
    'state': m.state,
    'name': m.name,
    'permissionLevel': m.permissionLevel,
    'hasPermissionLevel': m.hasPermissionLevel,
    'accessibleTeams': m.accessibleTeams,
    'accessibleWorkers': m.accessibleWorkers,
    'capabilities': m.capabilities,
    'userId': m.userId,
    'controllerSignature': m.controllerSignature,
    'error': m.error,
    'resolvedAtMs': m.resolvedAtMs
  };
  return rec;
}

function parseIdentity(raw: Object): AtMyIdentity {
  const out: AtMyIdentity = emptyMyIdentity();
  const rec: Record<string, Object> | null = objOf(raw);
  if (rec === null) {
    return out;
  }
  out.state = strOf(rec, 'state', 'none');
  out.name = strOf(rec, 'name', '');
  // 旧账号库可能残留历史 permissionLevel=3 → 读回即按 L2 归一（L3 已下线）。
  out.permissionLevel = normalizeRoleLevel(numOf(rec, 'permissionLevel', 0));
  out.hasPermissionLevel = boolOf(rec, 'hasPermissionLevel', false);
  out.accessibleTeams = strArrOf(rec, 'accessibleTeams');
  out.accessibleWorkers = strArrOf(rec, 'accessibleWorkers');
  out.capabilities = strArrOf(rec, 'capabilities');
  out.userId = strOf(rec, 'userId', '');
  out.controllerSignature = strOf(rec, 'controllerSignature', '');
  out.error = strOf(rec, 'error', '');
  out.resolvedAtMs = numOf(rec, 'resolvedAtMs', 0);
  if (out.state.length === 0) {
    out.state = 'none';
  }
  return out;
}

function accountToWire(a: StoredAccount): Record<string, Object> {
  const rec: Record<string, Object> = {
    'scopeId': a.scopeId,
    'serverKey': a.serverKey,
    'label': a.label,
    'matrixUserId': a.matrixUserId,
    'matrixUser': a.matrixUser,
    'entryUrl': a.entryUrl,
    'entryUrlWan': a.entryUrlWan,
    'addressMode': a.addressMode,
    'controllerUrls': a.controllerUrls,
    'matrixUrls': a.matrixUrls,
    // 每地址认证元数据（type/username/hasSecret；密文在 vault，不进账号文档）
    'entryAuthLan': storedAuthToWire(a.entryAuthLan),
    'entryAuthWan': storedAuthToWire(a.entryAuthWan),
    'controllerAuth': a.controllerAuth.map((x: StoredAddrAuth): Object => storedAuthToWire(x) as Object),
    'matrixAuth': a.matrixAuth.map((x: StoredAddrAuth): Object => storedAuthToWire(x) as Object),
    'authVersion': a.authVersion,
    'deviceId': a.deviceId,
    'adminUsername': a.adminUsername,
    'matrixTokenSet': a.matrixTokenSet,
    'controllerTokenSet': a.controllerTokenSet,
    'adminPasswordSet': a.adminPasswordSet,
    'consoleSessionSet': a.consoleSessionSet,
    'identity': identityToWire(a.identity),
    'lastUsedAt': a.lastUsedAt
  };
  return rec;
}

// 坏项/缺字段容错：mxid 缺失/地址集无法派生 serverKey → 跳过（读后清坏项）；
// scopeId/serverKey 用地址集重算（防旧哈希/手改文档造成串号）。
function parseAccountV2(raw: Object): StoredAccount | null {
  const rec: Record<string, Object> | null = objOf(raw);
  if (rec === null) {
    return null;
  }
  const matrixUserId: string = strOf(rec, 'matrixUserId', '').trim();
  if (matrixUserId.length === 0) {
    return null;
  }
  // 旧账号文档缺 entryUrlWan / addressMode → 按 '' / 'auto' 读入（不迁移、不重写；
  // 旧单入口/分地址档案的 scopeId/serverKey 重算结果与改造前逐字节相同）。
  const entryUrl: string = normalizeEntryUrl(strOf(rec, 'entryUrl', ''));
  const entryUrlWan: string = normalizeEntryUrl(strOf(rec, 'entryUrlWan', ''));
  const addressMode: string = normalizeAddressMode(strOf(rec, 'addressMode', ''));
  // 槽数组：旧文档的压缩非空列表 = 内网槽起排（[A] → [A]、[A,B] → [A,B]）；
  // 新文档保留中间空槽（['', WAN]），尾部空槽省略。
  const controllerUrls: string[] = cleanSlotUrls(strArrOf(rec, 'controllerUrls'));
  const matrixUrls: string[] = cleanSlotUrls(strArrOf(rec, 'matrixUrls'));
  // 每地址认证元数据（旧文档缺省 none / authVersion=0；槽位数组按 URL 槽对齐补 none）
  const authVersion: number = numOf(rec, 'authVersion', 0);
  const entryAuthLan: StoredAddrAuth = parseStoredAuth(rec['entryAuthLan']);
  const entryAuthWan: StoredAddrAuth = parseStoredAuth(rec['entryAuthWan']);
  const controllerAuth: StoredAddrAuth[] = alignAuthList(controllerUrls, parseStoredAuthList(rec['controllerAuth']));
  const matrixAuth: StoredAddrAuth[] = alignAuthList(matrixUrls, parseStoredAuthList(rec['matrixAuth']));
  const serverKey: string = serverKeyOfAddresses(entryUrl, matrixUrls, controllerUrls, entryUrlWan);
  const scopeId: string = accountScopeIdOfProfile(entryUrl, matrixUrls, controllerUrls, matrixUserId, entryUrlWan);
  if (serverKey.length === 0 || scopeId.length === 0) {
    return null;
  }
  const rawUser: string = strOf(rec, 'matrixUser', '').trim();
  const matrixUser: string = rawUser.length > 0 ? rawUser : localPartOf(matrixUserId);
  const rawLabel: string = strOf(rec, 'label', '').trim();
  const label: string = rawLabel.length > 0 ? rawLabel : (matrixUser.length > 0 ? matrixUser : matrixUserId);
  const identity: AtMyIdentity = parseIdentity(rec['identity']);
  const identityOk: boolean = identity.userId.length === 0 || identity.userId === matrixUserId;
  const acc: StoredAccount = {
    scopeId: scopeId,
    serverKey: serverKey,
    label: label,
    matrixUserId: matrixUserId,
    matrixUser: matrixUser,
    entryUrl: entryUrl,
    entryUrlWan: entryUrlWan,
    addressMode: addressMode,
    controllerUrls: controllerUrls,
    matrixUrls: matrixUrls,
    entryAuthLan: entryAuthLan,
    entryAuthWan: entryAuthWan,
    controllerAuth: controllerAuth,
    matrixAuth: matrixAuth,
    authVersion: authVersion,
    deviceId: strOf(rec, 'deviceId', ''),
    adminUsername: strOf(rec, 'adminUsername', ''),
    matrixTokenSet: boolOf(rec, 'matrixTokenSet', false),
    controllerTokenSet: boolOf(rec, 'controllerTokenSet', false),
    adminPasswordSet: boolOf(rec, 'adminPasswordSet', false),
    consoleSessionSet: boolOf(rec, 'consoleSessionSet', false),
    identity: identityOk ? identity : emptyMyIdentity(),
    lastUsedAt: numOf(rec, 'lastUsedAt', 0)
  };
  return acc;
}

export function docToWire(doc: AccountsDoc): Record<string, Object> {
  const list: Object[] = [];
  for (const a of doc.accounts) {
    list.push(accountToWire(a));
  }
  const rec: Record<string, Object> = {
    'version': DOC_VERSION,
    'currentScopeId': doc.currentScopeId,
    'accounts': list
  };
  return rec;
}

export function parseDocV2(raw: string): ParsedAccounts {
  const out: AccountsDoc = emptyDoc();
  if (raw.length === 0) {
    return { doc: out, dirty: false };
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'accounts v2 doc JSON parse FAIL → 清空重来: %{public}s', errMsg(e as Error));
    return { doc: out, dirty: true };
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  if (rec === null) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'accounts v2 doc is not an object → 清空重来');
    return { doc: out, dirty: true };
  }
  const list: Object[] = arrOf(rec, 'accounts');
  let dropped: number = 0;
  let normalized: boolean = false;
  for (const item of list) {
    const acc: StoredAccount | null = parseAccountV2(item);
    if (acc === null) {
      dropped++;
      continue;
    }
    const rawScope: string = strOf(objOf(item) as Record<string, Object>, 'scopeId', '');
    const rawServer: string = strOf(objOf(item) as Record<string, Object>, 'serverKey', '');
    if (rawScope.length > 0 && rawScope !== acc.scopeId) {
      normalized = true;
    }
    if (rawServer.length > 0 && rawServer !== acc.serverKey) {
      normalized = true;
    }
    const existingIdx: number = findAccountIndex(out, acc.scopeId);
    if (existingIdx >= 0) {
      dropped++;
      if (acc.lastUsedAt > out.accounts[existingIdx].lastUsedAt) {
        out.accounts[existingIdx] = acc;
      }
      continue;
    }
    out.accounts.push(acc);
  }
  const storedCurrent: string = strOf(rec, 'currentScopeId', '');
  out.version = DOC_VERSION;
  out.currentScopeId = storedCurrent.length > 0 && findAccountIndex(out, storedCurrent) >= 0 ? storedCurrent : '';
  const currentFixed: boolean = storedCurrent.length > 0 && out.currentScopeId.length === 0;
  if (dropped > 0 || currentFixed || normalized) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'accounts v2 doc cleaned: dropped=%{public}d currentFixed=%{public}d normalized=%{public}d',
      dropped, currentFixed ? 1 : 0, normalized ? 1 : 0);
  }
  const storedVersion: number = numOf(rec, 'version', 0);
  return {
    doc: out,
    dirty: dropped > 0 || currentFixed || normalized || storedVersion !== DOC_VERSION
  };
}

// ── 旧版 v1 迁移（明文 token → vault；迁移后删 v1 键）─────────────────────
function parseV1Account(raw: Object): V1AccountRecord | null {
  const rec: Record<string, Object> | null = objOf(raw);
  if (rec === null) {
    return null;
  }
  const legacyId: string = strOf(rec, 'id', '').trim();
  const matrixUserId: string = strOf(rec, 'matrixUserId', '').trim();
  const mRec: Record<string, Object> | null = objOf(rec['matrix']);
  const accessToken: string = mRec !== null ? strOf(mRec, 'accessToken', '') : '';
  const deviceId: string = mRec !== null ? strOf(mRec, 'deviceId', '') : '';
  if (legacyId.length === 0 || matrixUserId.length === 0 || accessToken.length === 0) {
    return null;
  }
  const rawUser: string = strOf(rec, 'matrixUser', '').trim();
  const matrixUser: string = rawUser.length > 0 ? rawUser : localPartOf(matrixUserId);
  const rawLabel: string = strOf(rec, 'label', '').trim();
  const label: string = rawLabel.length > 0 ? rawLabel : (matrixUser.length > 0 ? matrixUser : matrixUserId);
  const identity: AtMyIdentity = parseIdentity(rec['identity']);
  const identityOk: boolean = identity.userId.length === 0 || identity.userId === matrixUserId;
  const out: V1AccountRecord = {
    legacyId: legacyId,
    label: label,
    matrixUserId: matrixUserId,
    matrixUser: matrixUser,
    entryUrl: normalizeEntryUrl(strOf(rec, 'entryUrl', '')),
    controllerUrls: cleanSlotUrls(strArrOf(rec, 'controllerUrls')),
    matrixUrls: cleanSlotUrls(strArrOf(rec, 'matrixUrls')),
    accessToken: accessToken,
    deviceId: deviceId,
    controllerToken: strOf(rec, 'controllerToken', ''),
    identity: identityOk ? identity : emptyMyIdentity(),
    lastUsedAt: numOf(rec, 'lastUsedAt', 0)
  };
  return out;
}

export function parseV1Doc(raw: string): V1Doc {
  const out: V1Doc = { accounts: [], currentId: '' };
  if (raw.length === 0) {
    return out;
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (e) {
    return out;
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  if (rec === null) {
    return out;
  }
  const list: Object[] = arrOf(rec, 'accounts');
  for (const item of list) {
    const acc: V1AccountRecord | null = parseV1Account(item);
    if (acc !== null) {
      out.accounts.push(acc);
    }
  }
  out.currentId = strOf(rec, 'currentId', '');
  return out;
}

// ── 对外 API ────────────────────────────────────────────────────────────
export function sortAccounts(accounts: StoredAccount[]): StoredAccount[] {
  const out: StoredAccount[] = [];
  for (const a of accounts) {
    out.push(a);
  }
  out.sort((a: StoredAccount, b: StoredAccount): number => {
    if (a.lastUsedAt !== b.lastUsedAt) {
      return b.lastUsedAt - a.lastUsedAt;
    }
    if (a.label === b.label) {
      return 0;
    }
    return a.label < b.label ? -1 : 1;
  });
  return out;
}
