/*
 * 连接持久化 —— wire 模型与纯变换。
 *
 * 域划分：AtConnection 系类型（AtAddressAuth/AtAddress/EntryAddresses/AtIdentity/AtMyIdentity/
 *   AtConnection/MigratedSecret/PlaintextMigration）+ 统一入口地址派生（normalizeEntryUrl/
 *   deriveEntryAddressesDual*）+ scope 指纹（connectionAddrScope/connectionScopeKey/revOf）
 *   + wire（snake_case）↔ AtConnection 互转（含 `***` 脱敏/vault 别名推导）。
 *   （导入预校验 validateConfigImportText 在 ./connectionImport.ets。）
 * wire 键序是核心不变量：entry_url → entry_url_wan →
 *   entry_auth_* → config_schema（仅统一入口形态写 config_schema；空槽不落键，旧单入口落盘
 *   字节与旧形态逐字节一致）——见 wireOf。
 * 纯逻辑：无 preferences/hilog/Context 副作用；依赖方向仅 JsonUtil / RoleLevel / LogRedact /
 *   CredentialVault（纯别名构造）。vault 读写侧不在此（scopeOfWire/hydrate/migrate/write/
 *   removeConnectionSecrets 在 ./connectionVault.ets——该文件依赖 AccountScope.vaultScopeOf，
 *   wire 模型不依赖 AccountScope，避免新环）。
 */

import {
  strOf,
  boolOf,
  arrOf,
  numOf,
  objOf,
  strArrOf
} from '../JsonUtil';
import { redactUrlForLog } from '../LogRedact';
import { normalizeRoleLevel } from '../RoleLevel';
import {
  vaultAlias,
  SECRET_KIND_ADMIN_PASSWORD,
  SECRET_KIND_CONSOLE_SESSION,
  SECRET_KIND_CONTROLLER_TOKEN,
  SECRET_KIND_MATRIX_TOKEN
} from '../security/CredentialVault';
// 磁盘 raw 是否可读成合法 v2 配置（空串 = fresh，不算读失败）
export function rawIsReadable(raw: string): boolean {
  if (raw.length === 0) {
    return true;
  }
  try {
    const parsed: Object = JSON.parse(raw) as Object;
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return false;
    }
    return connectionFromWire(parsed as Record<string, Object>) !== null;
  } catch (e) {
    return false;
  }
}

// 覆盖凭据（wire auth 段；basic 的 secret=password / bearer 的 secret=token）
export interface AtAddressAuth {
  type: string;     // basic | bearer
  username: string;
  secret: string;
}

function copyAuth(a: AtAddressAuth | null): AtAddressAuth | null {
  if (a === null) {
    return null;
  }
  const out: AtAddressAuth = { type: a.type, username: a.username, secret: a.secret };
  return out;
}

// 地址条目（wire str | {url, auth?} 的统一归一化；auth=null = 走服务原生认证）
export interface AtAddress {
  url: string;
  auth: AtAddressAuth | null;
}

// ── 统一入口（Core ≥1.2.8，新装默认）地址派生 ─────────
// 契约内容：
//   统一入口部署下**一个 base URL 同时承载 controller API 与 Matrix**：
//        Controller 请求 = <entry>/api/v1/...（AT_CTRL='/api/v1'）
//        Matrix 请求   = <entry>/_matrix/client/v3/...
//   派生规则（实现口径）：输入 entry → controllerUrls=[entry]、matrixHomeservers=[entry]；
//        兼容用户手填带 /api 后缀（规范化去重，避免 /api/api）。
// 与上游插件 config_entries.py 的 normalize_entry_url / derive_entry_addresses 逐条对齐。
// 规则只在这一个函数对里（UI / PUT /config / 落盘回读全部调这里），不在调用方散拼地址。
//
// 统一地址也分内网和外网地址：统一入口拆双槽——
//   entryUrl     = 内网入口（wire entry_url；旧单入口配置的 entry_url 即内网槽，零迁移）
//   entryUrlWan  = 外网入口（wire entry_url_wan；空 = 旧单入口行为）
// 统一入口判定 = 任一非空；派生 controller/matrix 列表 = 按 [内网, 外网] 顺序的非空地址
// （两槽填同一地址只留一个）。固定内网/固定外网/自动直接复用列表槽位语义：
//   pinnedUrl idx0 = 内网入口，idx1 = 外网入口，槽空回退首个非空；auto = 健康缓存优先 → 列表顺序。
// 地址鉴权：每个入口槽可带**地址鉴权**（none 服务自身认证 / basic 用户名+密码 / bearer
// API Key；wire `entry_auth_lan`/`entry_auth_wan`；落盘/导出脱敏 `***`，真值在 vault 的
// `addr:entry:lan`/`addr:entry:wan` 别名）；派生条目的 controller/matrix 各自带上对应入口的
// auth（拨号/探测/verify/login 统一走「每地址 auth」）；auth 不参与 scope（只 URL 进地址集）。
export interface EntryAddresses {
  entryUrl: string;
  entryUrlWan: string;
  entryAuthLan: AtAddressAuth | null;
  entryAuthWan: AtAddressAuth | null;
  controllerUrls: AtAddress[];
  matrixHomeservers: AtAddress[];
}

// 去尾部斜杠（逐字符替换，避免依赖正则回溯行为）
function stripTailSlash(v: string): string {
  let s: string = v;
  while (s.length > 0 && s.charAt(s.length - 1) === '/') {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

// 入口归一：去首尾空白 + 去尾部斜杠；兼容误填的 /api、/api/v1 后缀
// （AT_CTRL 自带 '/api/v1'，原样拼接会变成 /api/api ——「规范化去重」口径）。
// 只去尾部：路径中间出现的 /api 不误伤。
export function normalizeEntryUrl(raw: string): string {
  let s: string = stripTailSlash(raw.trim());
  const lower: string = s.toLowerCase();
  if (lower.endsWith('/api/v1')) {
    s = stripTailSlash(s.substring(0, s.length - 7));
  } else if (lower.endsWith('/api')) {
    s = stripTailSlash(s.substring(0, s.length - 4));
  }
  return s;
}

// 统一入口双槽归一：两槽各自去首尾空白/尾部斜杠/误填 /api 后缀；返回 [内网, 外网]
// 归一结果（空槽 = ''）。调用方据此判定「统一入口 = 任一非空」。
export function normalizeEntrySlotUrls(rawLan: string, rawWan: string): string[] {
  const out: string[] = [];
  out.push(normalizeEntryUrl(rawLan));
  out.push(normalizeEntryUrl(rawWan));
  return out;
}

// entry 双槽 + 每入口鉴权 → 两族 canonical 地址列表（双槽 + 地址鉴权）：
// 两槽都空 = 未启用统一入口（空列表）。派生条目 = [内网, 外网] 顺序的非空地址（同址去重）；
// 每个派生条目带对应入口的 auth（auth=null = 服务自身认证；空 URL 的入口 auth 忽略；
// 两槽同址去重时保留内网槽 auth）。
export function deriveEntryAddressesDualWithAuth(rawLan: string, rawWan: string,
  authLan: AtAddressAuth | null, authWan: AtAddressAuth | null): EntryAddresses {
  const slots: string[] = normalizeEntrySlotUrls(rawLan, rawWan);
  const lan: string = slots[0];
  const wan: string = slots[1];
  const lanAuth: AtAddressAuth | null = lan.length > 0 ? copyAuth(authLan) : null;
  const wanAuth: AtAddressAuth | null = wan.length > 0 ? copyAuth(authWan) : null;
  const out: EntryAddresses = {
    entryUrl: lan, entryUrlWan: wan,
    entryAuthLan: lanAuth, entryAuthWan: wanAuth,
    controllerUrls: [], matrixHomeservers: []
  };
  if (lan.length === 0 && wan.length === 0) {
    return out;
  }
  const items: AtAddress[] = [];
  if (lan.length > 0) {
    const a: AtAddress = { url: lan, auth: copyAuth(lanAuth) };
    items.push(a);
  }
  if (wan.length > 0 && wan !== lan) {
    const a: AtAddress = { url: wan, auth: copyAuth(wanAuth) };
    items.push(a);
  }
  for (const it of items) {
    const ctl: AtAddress = { url: it.url, auth: copyAuth(it.auth) };
    const matrix: AtAddress = { url: it.url, auth: copyAuth(it.auth) };
    out.controllerUrls.push(ctl);
    out.matrixHomeservers.push(matrix);
  }
  return out;
}

// entry 双槽 → 两族 canonical 地址列表（无地址鉴权；行为逐字节兼容 = 服务自身认证）
export function deriveEntryAddressesDual(rawLan: string, rawWan: string): EntryAddresses {
  return deriveEntryAddressesDualWithAuth(rawLan, rawWan, null, null);
}

// 旧单入口归一调用方（设置页校验/测试、分地址兼容路径）：外网槽空 = 改造前单入口行为逐字节一致。
export function deriveEntryAddresses(raw: string): EntryAddresses {
  return deriveEntryAddressesDual(raw, '');
}

// 地址模式归一（auto | lan | wan；其余/空 → auto）。单点收口（PUT 合并/账号档案/表单同源）。
export function normalizeAddressMode(raw: string): string {
  const m: string = raw.trim();
  return (m === 'lan' || m === 'wan') ? m : 'auto';
}

// Matrix 登录态（m.login.password → user_id / access_token / device_id）
export interface AtIdentity {
  userId: string;
  accessToken: string;
  deviceId: string;
}

// 自身身份（GET /api/v1/me 的持久化视图）。
// state 状态机（任何降级路径都不得伪造级别——服务端没给就是没给）：
//   ok           = /me 200，permissionLevel 为服务端原值（产品仅 L1/L2：>=2 归一为 2，
//                  历史 L3 只读档已下线，L3 归一 L2；见 services/RoleLevel.ets）
//   legacy       = 404/405 老控制器无 /me（可切管理员 token 模式，提示升级 Controller）
//   denied       = 403 Matrix 账号无 Controller 权限（诚实透出）
//   unauthorized = 401 Controller 不接受该 Matrix 会话 / 未登录
//   error        = 网络或响应解析失败（瞬时，只进内存不回写盘）
//   none         = 尚未解析（含换账号 / 换控制器地址后作废）
// userId + controllerSignature 用于给缓存定界：换账号或控制器地址集合变了 = 旧身份作废。
export interface AtMyIdentity {
  state: string;
  name: string;
  permissionLevel: number;
  hasPermissionLevel: boolean;
  accessibleTeams: string[];
  accessibleWorkers: string[];
  capabilities: string[];
  userId: string;
  controllerSignature: string;
  error: string;
  resolvedAtMs: number;
}

export function emptyMyIdentity(): AtMyIdentity {
  const m: AtMyIdentity = {
    state: 'none',
    name: '',
    permissionLevel: 0,
    hasPermissionLevel: false,
    accessibleTeams: [],
    accessibleWorkers: [],
    capabilities: [],
    userId: '',
    controllerSignature: '',
    error: '',
    resolvedAtMs: 0
  };
  return m;
}

// 控制器地址指纹（去尾部斜杠、跳过空槽、保持顺序）：/me 身份缓存的定界依据——
// 地址集合变化（换控制器/换统一入口）后旧级别不可信，按未解析处理。
export function controllerAddrSignature(c: AtConnection): string {
  const parts: string[] = [];
  for (const a of c.controllerUrls) {
    const u: string = a.url.trim();
    if (u.length > 0) {
      parts.push(u.replace(/\/+$/, ''));
    }
  }
  return parts.join('|');
}

// 统一入口形态（= GET /config 的 config_schema 'single' 同判据）：内网或外网入口任一非空。
// 统一入口部署 = Higress 网关入口：一个地址同时承载 Controller（/api）、Matrix（/_matrix）
// 与模型网关（经 Controller 网关 API /api/v1/gateway/ai/...），Console 只在容器内网。
// 两槽皆空 = 分地址高级形态（旧行为：四族地址 + 旧 Console 路径 + Controller token）。
export function isUnifiedEntry(c: AtConnection | null): boolean {
  return c !== null && (c.entryUrl.trim().length > 0 || c.entryUrlWan.trim().length > 0);
}

// 连接地址指纹（entry + matrix 地址集 + controller 地址集）：地址变了 = 换了部署/入口，
// 旧部署的会话/队列/缓存不得再被当成本部署数据复用。
export function connectionAddrScope(c: AtConnection | null): string {
  if (c === null) {
    return '';
  }
  const mx: string[] = [];
  for (const a of c.matrixHomeservers) {
    const u: string = a.url.trim();
    if (u.length > 0) {
      mx.push(u.replace(/\/+$/, ''));
    }
  }
  // 外网入口参与连接地址指纹（换/改外网入口 = 地址作用域变化）；旧配置（外网空）拼串
  // 与改造前逐字节一致（不额外追加空行）。
  const base: string = `${c.entryUrl}\n${mx.join('|')}\n${controllerAddrSignature(c)}`;
  const wan: string = c.entryUrlWan ? c.entryUrlWan : '';
  return wan.length > 0 ? `${base}\n${wan}` : base;
}

// 账号 + 连接作用域指纹：账号级内存态/缓存的唯一分界（切账号或切控制器/入口都算变更）。
export function connectionScopeKey(c: AtConnection | null): string {
  if (c === null) {
    return '';
  }
  return `${c.matrix.userId.trim()}\n${connectionAddrScope(c)}`;
}

// 连接存储 raw → AtConnection（宽容解析：损坏/空 → null；只用于前后 scope 比对）
export function connectionFromRaw(raw: string | null): AtConnection | null {
  if (raw === null || raw.length === 0) {
    return null;
  }
  try {
    const parsed: Object = JSON.parse(raw) as Object;
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return null;
    }
    return connectionFromWire(parsed as Record<string, Object>);
  } catch (e) {
    return null;
  }
}

export interface AtConnection {
  version: number;              // 2 = 本地配置（v1 QwenPaw baseUrl+token 不可映射，读得 null）
  matrixHomeservers: AtAddress[];
  controllerUrls: AtAddress[];
  controllerToken: string;      // Controller 管理员 token（空 = 用 Matrix token 兜底）
  adminUsername: string;        // Higress Console 管理员账号
  adminPassword: string;        // Higress Console 管理员密码
  gatewayAdminUrls: AtAddress[];
  consoleSession: string;       // Higress Console 会话 Cookie（/session/login 换取）
  sglangEnabled: boolean;
  sglangUrls: AtAddress[];
  addressMode: string;          // auto | lan | wan（lan/wan = 固定内网/外网，失败不静默切换）
  // 统一入口（Core ≥1.2.8）：非空 = 单入口形态——controllerUrls /
  // matrixHomeservers 恒由 entryUrl 派生（读盘与保存都归一，避免半迁移态）；
  // 空 = 旧分地址形态（列表原样，行为与改造前逐字节一致）。
  // entryUrl = 内网入口（旧单入口配置的 entry_url 即内网槽，零迁移）；
  // entryUrlWan = 外网入口（wire entry_url_wan；空 = 旧单入口行为）。
  // entryAuthLan/entryAuthWan = 每入口地址鉴权（null = 服务自身认证；wire
  // entry_auth_lan/entry_auth_wan；仅对应入口 URL 非空时有效）。
  entryUrl: string;
  entryUrlWan: string;
  entryAuthLan: AtAddressAuth | null;
  entryAuthWan: AtAddressAuth | null;
  matrix: AtIdentity;
  // 自身身份（登录后 GET /api/v1/me 的结果）。随配置文档持久化，读取方直接
  // loadConnection(ctx).identity——不另建存储。
  identity: AtMyIdentity;
  // 顶层未建模键原样直通（legacy gateway_admin_url / console_calm / console_effects 等）：
  // 插件配置全键落盘，导入→保存→导出往返不得丢键（toWire 原样回写）
  extraKeys: Record<string, Object>;
  configRev: string;
  configSavedAt: number;        // epoch s（0 = 未知）
  configSavedAtMs: number;      // epoch ms（rev 用，对应插件 mtime_ns 口径）
}

// 空配置（连接卡片「未配置」占位；页面不得再各自拼空对象）
export function emptyConnection(): AtConnection {
  const m: AtIdentity = { userId: '', accessToken: '', deviceId: '' };
  const c: AtConnection = {
    version: 2,
    matrixHomeservers: [],
    controllerUrls: [],
    controllerToken: '',
    adminUsername: '',
    adminPassword: '',
    gatewayAdminUrls: [],
    consoleSession: '',
    sglangEnabled: false,
    sglangUrls: [],
    addressMode: 'auto',
    entryUrl: '',
    entryUrlWan: '',
    entryAuthLan: null,
    entryAuthWan: null,
    matrix: m,
    identity: emptyMyIdentity(),
    extraKeys: {},
    configRev: '',
    configSavedAt: 0,
    configSavedAtMs: 0
  };
  return c;
}

// 是否已有可用 Matrix 身份（登录态齐全才算「已连接」）
export function hasMatrixIdentity(c: AtConnection): boolean {
  return c.matrix.userId.length > 0 && c.matrix.accessToken.length > 0;
}

// 连接标签（首页/设置页副标题）：首个非空 Matrix 地址，未配置回退占位
export function connLabel(c: AtConnection): string {
  for (const a of c.matrixHomeservers) {
    if (a.url.trim().length > 0) {
      return a.url;
    }
  }
  return '';
}

// 条目凭据摘要（脱敏）：url + 凭据类型 + 字段长度——401 诊断与"存了什么"对表用
function entriesSummary(list: AtAddress[]): string {
  const parts: string[] = [];
  for (let i = 0; i < list.length; i++) {
    const a: AtAddress = list[i];
    if (a.url.trim().length === 0) {
      parts.push('-');
      continue;
    }
    // 地址只打脱敏 URL（剥 userinfo/query；凭据只打类型+长度，绝不打值）
    const u: string = redactUrlForLog(a.url);
    if (a.auth === null) {
      parts.push(`${u}#none`);
    } else if (a.auth.type === 'basic') {
      parts.push(`${u}#basic:u${a.auth.username.length}/p${a.auth.secret.length}`);
    } else {
      parts.push(`${u}#${a.auth.type}:${a.auth.secret.length}`);
    }
  }
  return parts.join(' | ');
}

export function connEntriesSummary(conn: AtConnection): string {
  return `mode=${conn.addressMode} matrix=[${entriesSummary(conn.matrixHomeservers)}] ` +
    `controller=[${entriesSummary(conn.controllerUrls)}] sglang=[${entriesSummary(conn.sglangUrls)}] ` +
    `gateway=[${entriesSummary(conn.gatewayAdminUrls)}]`;
}

export const FAMILY_KEYS: string[] = ['matrix', 'controller', 'gateway', 'sglang'];

// 统一入口每入口地址鉴权的 wire 键 / vault 别名 kind（内网/外网两槽；与按地址别名并列）
export const ENTRY_AUTH_WIRE_KEYS: string[] = ['entry_auth_lan', 'entry_auth_wan'];

export const ENTRY_AUTH_KINDS: string[] = ['addr:entry:lan', 'addr:entry:wan'];

export const REDACTED: string = '***';

// 单条待迁入 vault 的明文凭据（alias + value；只在内存流转，不落日志）
export interface MigratedSecret {
  alias: string;
  value: string;
}

// 明文迁移结果（raw = 改写为 `***` 后的 wire；failed = vault 写入失败，旧明文保留）
export interface PlaintextMigration {
  raw: string;
  changed: boolean;
  failed: boolean;
  error: string;
}

export function addrSecretAlias(scope: string, family: string, index: number): string {
  return vaultAlias(scope, `addr:${family}:${index}`);
}

// wire 里某地址族的列表（matrix/controller/gateway/sglang）
export function wireFamilyList(rec: Record<string, Object>, family: string): Object[] {
  if (family === 'sglang') {
    const sg: Record<string, Object> | null = objOf(rec['sglang']);
    return sg !== null ? arrOf(sg, 'urls') : [];
  }
  if (family === 'matrix') {
    return arrOf(rec, 'matrix_homeservers');
  }
  if (family === 'controller') {
    return arrOf(rec, 'controller_urls');
  }
  return arrOf(rec, 'gateway_admin_urls');
}

function pushWireSecret(out: MigratedSecret[], alias: string, value: string): void {
  if (value.length > 0 && value !== REDACTED) {
    const s: MigratedSecret = { alias: alias, value: value };
    out.push(s);
  }
}

// 收集并就地脱敏 wire 里的明文凭据（顶层 4 项 + 4 族按地址 auth；占位 `***` 跳过）。
// 返回待写 vault 的明文列表；changed 由调用方以列表非空 + 已写盘判断。
export function collectAndRedactWire(rec: Record<string, Object>, scope: string): MigratedSecret[] {
  const out: MigratedSecret[] = [];
  const ct: string = strOf(rec, 'controller_token', '');
  pushWireSecret(out, vaultAlias(scope, SECRET_KIND_CONTROLLER_TOKEN), ct);
  if (ct.length > 0) {
    rec['controller_token'] = REDACTED;
  }
  const ap: string = strOf(rec, 'admin_password', '');
  pushWireSecret(out, vaultAlias(scope, SECRET_KIND_ADMIN_PASSWORD), ap);
  if (ap.length > 0) {
    rec['admin_password'] = REDACTED;
  }
  const cs: string = strOf(rec, 'console_session', '');
  pushWireSecret(out, vaultAlias(scope, SECRET_KIND_CONSOLE_SESSION), cs);
  if (cs.length > 0) {
    rec['console_session'] = REDACTED;
  }
  const mRec: Record<string, Object> | null = objOf(rec['matrix']);
  if (mRec !== null) {
    const at: string = strOf(mRec, 'access_token', '');
    pushWireSecret(out, vaultAlias(scope, SECRET_KIND_MATRIX_TOKEN), at);
    if (at.length > 0) {
      mRec['access_token'] = REDACTED;
    }
  }
  // 统一入口内/外网入口鉴权凭据（basic.password / bearer.token，别名 addr:entry:lan|wan）
  for (let i = 0; i < ENTRY_AUTH_WIRE_KEYS.length; i++) {
    const auth: Record<string, Object> | null = objOf(rec[ENTRY_AUTH_WIRE_KEYS[i]]);
    if (auth === null) {
      continue;
    }
    const alias: string = vaultAlias(scope, ENTRY_AUTH_KINDS[i]);
    const type: string = strOf(auth, 'type', '');
    if (type === 'basic') {
      const pw: string = strOf(auth, 'password', '');
      pushWireSecret(out, alias, pw);
      if (pw.length > 0) {
        auth['password'] = REDACTED;
      }
    } else if (type === 'bearer') {
      const tk: string = strOf(auth, 'token', '');
      pushWireSecret(out, alias, tk);
      if (tk.length > 0) {
        auth['token'] = REDACTED;
      }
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
      if (type === 'basic') {
        const pw: string = strOf(auth, 'password', '');
        pushWireSecret(out, addrSecretAlias(scope, fam, i), pw);
        if (pw.length > 0) {
          auth['password'] = REDACTED;
        }
      } else if (type === 'bearer') {
        const tk: string = strOf(auth, 'token', '');
        pushWireSecret(out, addrSecretAlias(scope, fam, i), tk);
        if (tk.length > 0) {
          auth['token'] = REDACTED;
        }
      }
    }
  }
  return out;
}

// wire auth 段 → AtAddressAuth（basic 需 username+password；bearer 需 token；`***` 占位/残缺
// 一律按无凭据（服务自身认证）；其它 type/`none`/非对象 → null）。列表条目与入口鉴权共用。
function parseAddressAuth(raw: Object | undefined): AtAddressAuth | null {
  if (raw === undefined || raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    return null;
  }
  const ar: Record<string, Object> = raw as Record<string, Object>;
  const type: string = strOf(ar, 'type', '').trim().toLowerCase();
  if (type === 'basic') {
    const username: string = strOf(ar, 'username', '');
    const password: string = strOf(ar, 'password', '');
    if (username.length > 0 && password.length > 0 && password !== '***') {
      const auth: AtAddressAuth = { type: 'basic', username: username, secret: password };
      return auth;
    }
    return null;
  }
  if (type === 'bearer') {
    const token: string = strOf(ar, 'token', '');
    if (token.length > 0 && token !== '***') {
      const auth: AtAddressAuth = { type: 'bearer', username: '', secret: token };
      return auth;
    }
  }
  return null;
}

// wire 条目 → AtAddress（字符串 = auth null；auth 段不全 = 丢弃该段，诚实不装）。
// 空串/空 url = 空槽标记（hole，保槽位）——不丢弃：丢弃会让列表压紧，
// 槽位化表单（第 N 行=列表第 N 项）回填时 WAN 会错位跳回 LAN 框。
function parseAddress(raw: Object): AtAddress | null {
  if (typeof raw === 'string') {
    const s: string = (raw as string).trim();
    const a: AtAddress = { url: s, auth: null };
    return a;
  }
  if (raw === null || raw === undefined || typeof raw !== 'object' || Array.isArray(raw)) {
    return null;
  }
  const rec: Record<string, Object> = raw as Record<string, Object>;
  const url: string = strOf(rec, 'url', '').trim();
  if (url.length === 0) {
    return { url: '', auth: null };
  }
  const out: AtAddress = { url: url, auth: parseAddressAuth(rec['auth']) };
  return out;
}

function addrList(raw: Object[]): AtAddress[] {
  const out: AtAddress[] = [];
  for (let i = 0; i < raw.length; i++) {
    const a: AtAddress | null = parseAddress(raw[i]);
    if (a !== null) {
      out.push(a);
    }
  }
  return out;
}

// wire identity 段 → AtMyIdentity（字段缺失/类型不符一律按空值——不猜级别）。
// wire 字段用 /me 契约的 camelCase（该段是本端派生数据，不跟插件 snake_case 配置键混用）。
function parseMyIdentity(raw: Object | undefined): AtMyIdentity {
  const out: AtMyIdentity = emptyMyIdentity();
  if (raw === undefined) {
    return out;
  }
  const rec: Record<string, Object> | null = objOf(raw);
  if (rec === null) {
    return out;
  }
  out.state = strOf(rec, 'state', 'none');
  out.name = strOf(rec, 'name', '');
  // 旧盘里可能还有历史 permissionLevel=3（L3 已下线）→ 读盘即归一为 L2。
  out.permissionLevel = normalizeRoleLevel(numOf(rec, 'permissionLevel', 0));
  out.hasPermissionLevel = boolOf(rec, 'hasPermissionLevel', false);
  out.accessibleTeams = strArrOf(rec, 'accessibleTeams');
  out.accessibleWorkers = strArrOf(rec, 'accessibleWorkers');
  out.capabilities = strArrOf(rec, 'capabilities');
  out.userId = strOf(rec, 'userId', '');
  out.controllerSignature = strOf(rec, 'controllerSignature', '');
  out.error = strOf(rec, 'error', '');
  out.resolvedAtMs = numOf(rec, 'resolvedAtMs', 0);
  return out;
}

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

// 旧版压紧态归一（旧 merge 丢弃空槽 → 单条目列表槽位不可分辨）：
// 固定外网档下唯一非空条目只可能是外网地址 → 移到槽位 1（槽位 0 留空槽）。
// 固定内网/自动档单条目 = 位置已正确，不动；归一后落盘即双槽列表，不再触发。
function shiftWanSolo(list: AtAddress[]): AtAddress[] {
  if (list.length === 1 && list[0].url.trim().length > 0) {
    const hole: AtAddress = { url: '', auth: null };
    return [hole, list[0]];
  }
  return list;
}

// wire（snake_case）→ AtConnection；解析失败返回 null（v1 形状 baseUrl+token 不可映射，同样 null）
export function connectionFromWire(raw: Record<string, Object>): AtConnection | null {
  try {
    const mRaw: Object | undefined = raw['matrix'];
    const m: Record<string, Object> = (mRaw !== undefined && mRaw !== null &&
      typeof mRaw === 'object' && !Array.isArray(mRaw)) ? mRaw as Record<string, Object> : {};
    const sgRaw: Object | undefined = raw['sglang'];
    const sg: Record<string, Object> = (sgRaw !== undefined && sgRaw !== null &&
      typeof sgRaw === 'object' && !Array.isArray(sgRaw)) ? sgRaw as Record<string, Object> : {};
    const conn: AtConnection = {
      version: 2,
      matrixHomeservers: addrList(arrOf(raw, 'matrix_homeservers')),
      controllerUrls: addrList(arrOf(raw, 'controller_urls')),
      controllerToken: strOf(raw, 'controller_token', ''),
      adminUsername: strOf(raw, 'admin_username', ''),
      adminPassword: strOf(raw, 'admin_password', ''),
      gatewayAdminUrls: addrList(arrOf(raw, 'gateway_admin_urls')),
      consoleSession: strOf(raw, 'console_session', ''),
      sglangEnabled: boolOf(sg, 'enabled', false),
      sglangUrls: addrList(arrOf(sg, 'urls')),
      addressMode: strOf(raw, 'address_mode', '') || 'auto',
      // 统一入口（双槽）：wire 的 entry_url = 内网入口、entry_url_wan = 外网入口，
      // 读入即归一；任一非空 = 统一入口形态。
      // 两族 canonical 列表在下方（wan 归一之后）由入口派生覆盖——同一份落盘配置
      // 可能被旧前端写成「entry_url + 分地址列表」的半迁移态，读取时以 entry 为准。
      entryUrl: normalizeEntryUrl(strOf(raw, 'entry_url', '')),
      entryUrlWan: normalizeEntryUrl(strOf(raw, 'entry_url_wan', '')),
      // 每入口地址鉴权（旧配置缺省/`***`/残缺 → null = 服务自身认证）
      entryAuthLan: parseAddressAuth(raw['entry_auth_lan']),
      entryAuthWan: parseAddressAuth(raw['entry_auth_wan']),
      matrix: {
        userId: strOf(m, 'user_id', ''),
        accessToken: strOf(m, 'access_token', ''),
        deviceId: strOf(m, 'device_id', '')
      },
      identity: parseMyIdentity(raw['identity']),
      extraKeys: {},
      configRev: '',
      configSavedAt: 0,
      configSavedAtMs: 0
    };
    const savedMsRaw: Object | undefined = raw['configSavedAtMs'];
    if (typeof savedMsRaw === 'number') {
      conn.configSavedAtMs = savedMsRaw as number;
      conn.configSavedAt = Math.floor((savedMsRaw as number) / 1000);
    }
    // 旧配置单地址迁移（sglang.url → urls 首元素；urls 已存在时以列表为准，
    // 与 update_config 的 legacy 分支同口径）。读入即迁移，toWire 不再写旧键。
    if (conn.sglangUrls.length === 0) {
      const legacySg: string = strOf(sg, 'url', '').trim();
      if (legacySg.length > 0) {
        conn.sglangUrls = [{ url: legacySg, auth: null }];
      }
    }
    // 未建模顶层键直通（见 AtConnection.extraKeys 注释）
    const modeled: string[] = [
      'matrix_homeservers', 'controller_urls', 'controller_token', 'admin_username',
      'admin_password', 'gateway_admin_urls', 'console_session', 'sglang',
      'address_mode', 'matrix', 'identity', 'configSavedAtMs',
      // 统一入口元数据由模型承接（不再走 extraKeys 直通，见 toWire 的条件写）
      'entry_url', 'entry_url_wan', 'entry_auth_lan', 'entry_auth_wan', 'config_schema'
    ];
    for (const k of Object.keys(raw)) {
      if (modeled.indexOf(k) < 0) {
        conn.extraKeys[k] = raw[k];
      }
    }
    // 旧版压紧态归一（见 shiftWanSolo 注释）
    if (conn.addressMode === 'wan') {
      conn.matrixHomeservers = shiftWanSolo(conn.matrixHomeservers);
      conn.controllerUrls = shiftWanSolo(conn.controllerUrls);
      conn.sglangUrls = shiftWanSolo(conn.sglangUrls);
      conn.gatewayAdminUrls = shiftWanSolo(conn.gatewayAdminUrls);
    }
    // 统一入口形态（双槽：任一非空）：canonical 列表恒由 [内网, 外网] 入口派生
    // （上游 load_config 的归一；放在 wan 归一之后，单入口下固定档槽位语义不再改写地址集合）。
    // 入口鉴权随派生条目下传（每地址鉴权；空 URL 的入口 auth 丢弃）。
    if (conn.entryUrl.length > 0 || conn.entryUrlWan.length > 0) {
      const d: EntryAddresses = deriveEntryAddressesDualWithAuth(conn.entryUrl, conn.entryUrlWan,
        conn.entryAuthLan, conn.entryAuthWan);
      conn.entryAuthLan = d.entryAuthLan;
      conn.entryAuthWan = d.entryAuthWan;
      conn.matrixHomeservers = d.matrixHomeservers;
      conn.controllerUrls = d.controllerUrls;
    } else {
      // 分地址形态：旧配置无入口鉴权；即使 wire 残留 entry_auth_* 也不生效（不写回）
      conn.entryAuthLan = null;
      conn.entryAuthWan = null;
    }
    return conn;
  } catch (e) {
    return null;
  }
}

// AtConnection → wire（snake_case；空列表/空串照写，形状稳定）
// redactSecrets=true = 落盘形态：凭据位写 `***`（真值在 CredentialVault）；导出/内存完整
// wire 仍用 redactSecrets=false（导出外层是 v4 自包含密文信封）。
function addressToWire(a: AtAddress, redactSecrets: boolean): Object {
  if (a.auth === null) {
    return a.url;
  }
  const auth: Record<string, Object> = { 'type': a.auth.type, 'username': a.auth.username };
  if (a.auth.type === 'basic') {
    auth['password'] = redactSecrets && a.auth.secret.length > 0 ? REDACTED : a.auth.secret;
  } else {
    auth['token'] = redactSecrets && a.auth.secret.length > 0 ? REDACTED : a.auth.secret;
  }
  const rec: Record<string, Object> = { 'url': a.url, 'auth': auth };
  return rec;
}

// 入口鉴权 → wire 对象（basic:{type,username,password}；bearer:{type,token}；null → null）。
// 落盘/导出按 redactSecrets 脱敏；与列表条目 auth 同一套密码/token 字段名与 `***` 语义。
function entryAuthToWire(a: AtAddressAuth | null, redactSecrets: boolean): Record<string, Object> | null {
  if (a === null) {
    return null;
  }
  if (a.type === 'basic') {
    const auth: Record<string, Object> = { 'type': 'basic', 'username': a.username,
      'password': redactSecrets && a.secret.length > 0 ? REDACTED : a.secret };
    return auth;
  }
  const auth: Record<string, Object> = { 'type': 'bearer',
    'token': redactSecrets && a.secret.length > 0 ? REDACTED : a.secret };
  return auth;
}

function addrListToWireOf(list: AtAddress[], redactSecrets: boolean): Object[] {
  const out: Object[] = [];
  for (let i = 0; i < list.length; i++) {
    out.push(addressToWire(list[i], redactSecrets));
  }
  return out;
}

// wire 列表构造（导出：统一入口派生结果在设置页测试/凭据回读快照里需要同源转换）
export function addrListToWire(list: AtAddress[]): Object[] {
  return addrListToWireOf(list, false);
}

// 完整 wire（真值；仅导出 v4 自包含密文信封 / 导入/内存互转用，绝不直接落盘）
export function toWire(conn: AtConnection): Record<string, Object> {
  return wireOf(conn, false);
}

// 落盘 wire（凭据位 `***`；saveConnection 专用）
export function toWireForStorage(conn: AtConnection): Record<string, Object> {
  return wireOf(conn, true);
}

function wireOf(conn: AtConnection, redactSecrets: boolean): Record<string, Object> {
  const redact = (v: string): string => redactSecrets && v.length > 0 ? REDACTED : v;
  const sg: Record<string, Object> = {
    'enabled': conn.sglangEnabled,
    'urls': addrListToWireOf(conn.sglangUrls, redactSecrets)
  };
  const m: Record<string, Object> = {
    'user_id': conn.matrix.userId,
    'access_token': redact(conn.matrix.accessToken),
    'device_id': conn.matrix.deviceId
  };
  const rec: Record<string, Object> = {
    'matrix_homeservers': addrListToWireOf(conn.matrixHomeservers, redactSecrets),
    'controller_urls': addrListToWireOf(conn.controllerUrls, redactSecrets),
    'controller_token': redact(conn.controllerToken),
    'admin_username': conn.adminUsername,
    'admin_password': redact(conn.adminPassword),
    'gateway_admin_urls': addrListToWireOf(conn.gatewayAdminUrls, redactSecrets),
    'console_session': redact(conn.consoleSession),
    'sglang': sg,
    'address_mode': conn.addressMode,
    'matrix': m,
    'identity': identityToWire(conn.identity),
    'configSavedAtMs': conn.configSavedAtMs
  };
  // 统一入口（双槽）：**只在统一入口形态写 entry_url / entry_url_wan /
  // config_schema**——旧分地址配置（两槽皆空）落盘字节与改造前逐字节一致（不凭空多键）；
  // 旧单入口（仅内网槽）不写 entry_url_wan，落盘字节同样与改造前逐字节一致；
  // 从统一入口切回分地址时三键随整份重写消失，读盘即回旧形态。
  if (conn.entryUrl.length > 0 || conn.entryUrlWan.length > 0) {
    rec['entry_url'] = conn.entryUrl;
    if (conn.entryUrlWan.length > 0) {
      rec['entry_url_wan'] = conn.entryUrlWan;
    }
    // 每入口地址鉴权只在该入口 URL 非空且 auth 非 null 时写（无鉴权 = 旧形态不多键，
    // 旧单入口/旧分地址落盘字节与旧形态逐字节一致）；落盘/导出按 redactSecrets 脱敏。
    const lanAuth: Record<string, Object> | null =
      conn.entryUrl.length > 0 ? entryAuthToWire(conn.entryAuthLan, redactSecrets) : null;
    if (lanAuth !== null) {
      rec['entry_auth_lan'] = lanAuth;
    }
    const wanAuth: Record<string, Object> | null =
      conn.entryUrlWan.length > 0 ? entryAuthToWire(conn.entryAuthWan, redactSecrets) : null;
    if (wanAuth !== null) {
      rec['entry_auth_wan'] = wanAuth;
    }
    rec['config_schema'] = 'single';
  }
  // 未建模顶层键原样回写（导入→保存→导出往返无损）
  for (const k of Object.keys(conn.extraKeys)) {
    rec[k] = conn.extraKeys[k];
  }
  return rec;
}

// rev = 保存时刻 ms + 字节长（对应插件 config_rev() 的 mtime_ns:size 口径）
export function revOf(savedAtMs: number, raw: string): string {
  return `${savedAtMs}:${raw.length}`;
}
