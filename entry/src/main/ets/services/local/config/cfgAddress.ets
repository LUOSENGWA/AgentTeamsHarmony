/*
 * 本地插件 · 配置域 · 地址合并与凭据视图
 * merge_address_entries 位置合并 + 凭据缺口/表单/脱敏视图 + controller token 解析 + GET /config 视图。
 */
import { AtAddress, AtAddressAuth, AtConnection } from '../../ConnectionStore';
import { effectiveUrl, sanitizeToken } from '../AtLocalCore';
import { configPathLabel, CredGap, FAM_LABELS, TokenResolve, WireAuth, isObj, wireStr } from './cfgTypes';
import { t, tf } from '../../I18n';

// 地址列表合并 —— 与上游插件 merge_address_entries（config_entries.py）逐条对齐，
// 语义来源 = 「每个后端两种地址槽 + 每地址凭据」的四条规则（位置配对 = internal/external 双槽）：
//   ① 新条目 = 纯字符串 → **显式丢弃该地址凭据**（降级为服务自身认证）；
//   ② 新条目对象 auth 缺省 / type=none → 同 ①（清除凭据）；字符串/对象 URL 均 trim；
//   ③ 凭据字段留空或 "***"（脱敏回传）→ **保持原值**：继承同位置、同类型旧凭据的
//      同名字段（basic 的 password / bearer 的 token；username 空也继承旧 username）；
//   ④ 按**槽位配对**合并：新条目第 i 项只与旧列表第 i 项配对（旧列表更短的尾部位 =
//      无旧凭据）；无同类型旧凭据可继承 → 降级纯字符串（不装半个凭据）。
// 槽位空洞：空 url 记为空槽占位（不压紧——丢弃会让 WAN 回填跳回 LAN 框；丢弃压紧是
// 上游 merge 的尾部裁剪口径，本端保留空槽以维持旧配置落盘字节逐字节不变）。
export function mergeAddressEntries(oldList: AtAddress[], entries: Object[]): AtAddress[] {
  const out: AtAddress[] = [];
  for (let i = 0; i < entries.length; i++) {
    const entry: Object = entries[i];
    if (typeof entry === 'string') {
      const u: string = (entry as string).trim();
      const a: AtAddress = { url: u, auth: null };
      out.push(a);
      continue;
    }
    if (!isObj(entry)) {
      continue;
    }
    const rec: Record<string, Object> = entry as Record<string, Object>;
    const u: string = wireStr(rec['url']).trim();
    if (u.length === 0) {
      const h: AtAddress = { url: '', auth: null };
      out.push(h);
      continue;
    }
    const old: AtAddress | null = i < oldList.length ? oldList[i] : null;
    const authInRaw: Object | undefined = rec['auth'];
    const atype: string = isObj(authInRaw)
      ? wireStr((authInRaw as Record<string, Object>)['type']).trim().toLowerCase() : '';
    if (atype === '' || atype === 'none') {
      const a0: AtAddress = { url: u, auth: null };
      out.push(a0);
      continue;
    }
    let oldAuth: WireAuth | null =
      old !== null && old.auth !== null ? old.auth as WireAuth : null;
    // 继承只认同类型旧凭据（类型不同=无字段可继承 → 降级）
    if (oldAuth !== null && oldAuth.type !== atype) {
      oldAuth = null;
    }
    if (atype === 'basic') {
      const ar: Record<string, Object> = authInRaw as Record<string, Object>;
      const username: string = wireStr(ar['username']).trim()
        || (oldAuth !== null ? oldAuth.username : '');
      let password: string = wireStr(ar['password']).trim();
      if (password.length === 0 || password === '***') {
        password = oldAuth !== null ? oldAuth.secret : '';
      }
      if (username.length > 0 && password.length > 0 && password !== '***') {
        const auth: AtAddressAuth = { type: 'basic', username: username, secret: password };
        const a1: AtAddress = { url: u, auth: auth };
        out.push(a1);
      } else {
        const a2: AtAddress = { url: u, auth: null };
        out.push(a2);
      }
    } else if (atype === 'bearer') {
      const ar: Record<string, Object> = authInRaw as Record<string, Object>;
      let token: string = wireStr(ar['token']).trim();
      if (token.length === 0 || token === '***') {
        token = oldAuth !== null ? oldAuth.secret : '';
      }
      if (token.length > 0 && token !== '***') {
        const auth: AtAddressAuth = { type: 'bearer', username: '', secret: token };
        const a3: AtAddress = { url: u, auth: auth };
        out.push(a3);
      } else {
        const a4: AtAddress = { url: u, auth: null };
        out.push(a4);
      }
    } else {
      const a5: AtAddress = { url: u, auth: null };
      out.push(a5);
    }
  }
  return out;
}

// ── 统一入口每入口地址鉴权（entry_auth_lan / entry_auth_wan）合并与缺口 ──
// 与列表条目同语义：`***` = 脱敏回传/保持原值；留空 = 保持原值；显式 none / 空串 / 落空 URL =
// 丢弃鉴权（服务自身认证）；basic/bearer 按「旧配置同槽同类型」继承旧密文；类型不同不继承；
// 不完整 → 无鉴权（缺口由 entryAuthGapMessage 在保存前拦截）。
export function mergeEntryAuth(oldAuth: AtAddressAuth | null, raw: Object | undefined): AtAddressAuth | null {
  if (raw === undefined || raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    return null;
  }
  const rec: Record<string, Object> = raw as Record<string, Object>;
  const atype: string = wireStr(rec['type']).trim().toLowerCase();
  if (atype === '' || atype === 'none') {
    return null;
  }
  const old: AtAddressAuth | null = oldAuth !== null && oldAuth.type === atype ? oldAuth : null;
  if (atype === 'basic') {
    const rawUser: string = wireStr(rec['username']).trim();
    const username: string = rawUser.length > 0 ? rawUser : (old !== null ? old.username : '');
    let password: string = wireStr(rec['password']).trim();
    if (password.length === 0 || password === '***') {
      // 仅同用户名才沿用已存密码——改名后留空/`***` 不能把原用户名的密码套到新用户名
      password = old !== null && old.username === username ? old.secret : '';
    }
    if (username.length > 0 && password.length > 0 && password !== '***') {
      const auth: AtAddressAuth = { type: 'basic', username: username, secret: password };
      return auth;
    }
    return null;
  }
  if (atype === 'bearer') {
    let token: string = wireStr(rec['token']).trim();
    if (token.length === 0 || token === '***') {
      token = old !== null ? old.secret : '';
    }
    if (token.length > 0 && token !== '***') {
      const auth: AtAddressAuth = { type: 'bearer', username: '', secret: token };
      return auth;
    }
  }
  return null;
}

// 统一入口槽凭据缺口（与列表 gapMessages 同口径）：patch 显式选 Basic/API Key，但凭据为空/`***`
// 且旧配置同槽无同类型可继承凭据（或 Basic 用户名为空且无可继承用户名）→ 缺口文案。
// patch 为 none/空/非对象 → ''（= 清空或未改，不报缺口）。
export function entryAuthGapMessage(where: string, oldAuth: AtAddressAuth | null,
  raw: Object | undefined): string {
  if (raw === undefined || raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    return '';
  }
  const rec: Record<string, Object> = raw as Record<string, Object>;
  const atype: string = wireStr(rec['type']).trim().toLowerCase();
  if (atype !== 'basic' && atype !== 'bearer') {
    return '';
  }
  const inherit: AtAddressAuth | null = oldAuth !== null && oldAuth.type === atype ? oldAuth : null;
  if (atype === 'basic') {
    const rawUser: string = wireStr(rec['username']).trim();
    const username: string = rawUser.length > 0 ? rawUser : (inherit !== null ? inherit.username : '');
    if (username.length === 0) {
      return tf($r('app.string.at_cfg_gap_basic_no_user'), where);
    }
    // 只有「同用户名」才能沿用已存密码；改名后留空/`***` 需重新输入密码
    const sameUser: boolean = inherit !== null && inherit.username === username;
    const password: string = wireStr(rec['password']).trim();
    if ((password.length === 0 || password === '***') && !sameUser) {
      if (rawUser.length > 0 && inherit !== null && inherit.username !== rawUser) {
        return tf($r('app.string.at_cfg_gap_basic_user_changed'), where);
      }
      return tf($r('app.string.at_cfg_gap_basic_no_creds'), where);
    }
    return '';
  }
  const token: string = wireStr(rec['token']).trim();
  if ((token.length === 0 || token === '***') && inherit === null) {
    return tf($r('app.string.at_cfg_gap_apikey_no_creds'), where);
  }
  return '';
}


function credentialGaps(oldList: AtAddress[], entries: Object[]): CredGap[] {
  const out: CredGap[] = [];
  for (let i = 0; i < entries.length; i++) {
    const entry: Object = entries[i];
    if (!isObj(entry)) {
      continue;
    }
    const rec: Record<string, Object> = entry as Record<string, Object>;
    const authInRaw: Object | undefined = rec['auth'];
    if (!isObj(authInRaw)) {
      continue;
    }
    const ar: Record<string, Object> = authInRaw as Record<string, Object>;
    const atype: string = wireStr(ar['type']).trim().toLowerCase();
    if (atype !== 'basic' && atype !== 'bearer') {
      continue;
    }
    const old: AtAddress | null = i < oldList.length ? oldList[i] : null;
    let oldAuth: WireAuth | null =
      old !== null && old.auth !== null ? old.auth as WireAuth : null;
    if (oldAuth !== null && oldAuth.type !== atype) {
      oldAuth = null;
    }
    if (atype === 'basic') {
      const username: string = wireStr(ar['username']).trim();
      const password: string = wireStr(ar['password']).trim();
      if ((password.length === 0 || password === '***') && oldAuth === null) {
        const g: CredGap = { index: i, type: 'basic', username: username };
        out.push(g);
      }
    } else {
      const token: string = wireStr(ar['token']).trim();
      if ((token.length === 0 || token === '***') && oldAuth === null) {
        const g: CredGap = { index: i, type: 'bearer', username: '' };
        out.push(g);
      }
    }
  }
  return out;
}

export function gapMessages(famKey: string, oldList: AtAddress[], entries: Object[]): string[] {
  const label: string = FAM_LABELS[famKey] !== undefined ? FAM_LABELS[famKey] : famKey;
  const gaps: CredGap[] = credentialGaps(oldList, entries);
  const out: string[] = [];
  for (const g of gaps) {
    const pos: number = g.index + 1;
    const authName: string = g.type === 'basic' ? t($r('app.string.at_cfg_gap_auth_basic')) : 'API Key';
    const who: string = g.username;
    out.push(tf($r('app.string.at_cfg_gap_pos_template'), label, pos, authName) +
      (who.length > 0 ? tf($r('app.string.at_cfg_gap_who'), who) : '') +
      t($r('app.string.at_cfg_gap_no_creds_suffix')));
  }
  return out;
}

// 逐位置凭据形态回读（str/basic/bearer）——前端与表单意图对表
export function persistedCredentialKinds(list: AtAddress[]): string[] {
  const out: string[] = [];
  for (const a of list) {
    out.push(a.auth !== null ? a.auth.type : 'str');
  }
  return out;
}

// 脱敏：凭据值 ***（username 保留——非机密，前端回显）；条目形态与 auth 类型保留
function redactEntries(list: AtAddress[]): Object[] {
  const out: Object[] = [];
  for (const a of list) {
    if (a.auth === null) {
      out.push(a.url);
      continue;
    }
    const auth: Record<string, Object> = { 'type': a.auth.type, 'username': a.auth.username };
    if (a.auth.type === 'basic') {
      auth['password'] = '***';
    } else {
      auth['token'] = '***';
    }
    const rec: Record<string, Object> = { 'url': a.url, 'auth': auth };
    out.push(rec);
  }
  return out;
}

// 凭据存在态（redact 前对原始态算：saved / username-only / none）
function entryState(a: AtAddress): string {
  if (a.auth === null) {
    return 'none';
  }
  if (a.auth.type === 'basic') {
    if (a.auth.username.length > 0 && a.auth.secret.length > 0) {
      return 'saved';
    }
    return a.auth.username.length > 0 ? 'username-only' : 'none';
  }
  return a.auth.type === 'bearer' && a.auth.secret.length > 0 ? 'saved' : 'none';
}

function credentialStateView(c: AtConnection): Record<string, Object> {
  const out: Record<string, Object> = {};
  const m: string[] = [];
  for (const a of c.matrixHomeservers) {
    m.push(entryState(a));
  }
  const ctl: string[] = [];
  for (const a of c.controllerUrls) {
    ctl.push(entryState(a));
  }
  const gw: string[] = [];
  for (const a of c.gatewayAdminUrls) {
    gw.push(entryState(a));
  }
  const sg: string[] = [];
  for (const a of c.sglangUrls) {
    sg.push(entryState(a));
  }
  out['matrix_homeservers'] = m;
  out['controller_urls'] = ctl;
  out['gateway_admin_urls'] = gw;
  out['sglang_urls'] = sg;
  out['admin_password'] = c.adminPassword.length > 0 ? 'saved' : 'none';
  return out;
}

// 单入口鉴权脱敏视图：null → null（服务自身认证）；basic/bearer → type+username + `***` 凭据位
function entryAuthView(a: AtAddressAuth | null): Object | null {
  if (a === null) {
    return null;
  }
  const auth: Record<string, Object> = { 'type': a.type, 'username': a.type === 'basic' ? a.username : '' };
  if (a.type === 'basic') {
    auth['password'] = '***';
  } else {
    auth['token'] = '***';
  }
  return auth;
}


// token 内容非法 → 抛 Error（调用方报 invalid / 明确错误）
export function resolveControllerToken(c: AtConnection): TokenResolve {
  const t: string = sanitizeToken(c.controllerToken);
  if (t.length > 0 && t !== '***') {
    const r: TokenResolve = { token: t, source: 'config' };
    return r;
  }
  const r: TokenResolve = { token: '', source: '' };
  return r;
}

export function controllerTokenSource(c: AtConnection): string {
  try {
    const r: TokenResolve = resolveControllerToken(c);
    return r.token.length > 0 ? r.source : '';
  } catch (e) {
    return 'invalid';
  }
}

// ── GET /config 视图（脱敏 + 诊断面）──

function revSize(rev: string): number {
  const idx: number = rev.lastIndexOf(':');
  if (idx < 0 || idx + 1 >= rev.length) {
    return 0;
  }
  const n: number = parseInt(rev.slice(idx + 1));
  return isNaN(n) ? 0 : n;
}

export function configView(c: AtConnection, state: string): Record<string, Object | null> {
  const out: Record<string, Object | null> = {};
  out['matrix_homeservers'] = redactEntries(c.matrixHomeservers);
  out['controller_urls'] = redactEntries(c.controllerUrls);
  out['controller_token'] = c.controllerToken.length > 0 ? '***' : '';
  out['admin_username'] = c.adminUsername;
  out['admin_password'] = c.adminPassword.length > 0 ? '***' : '';
  out['gateway_admin_urls'] = redactEntries(c.gatewayAdminUrls);
  out['console_session'] = c.consoleSession.length > 0 ? '***' : '';
  const sg: Record<string, Object> = { 'enabled': c.sglangEnabled, 'urls': redactEntries(c.sglangUrls) };
  out['sglang'] = sg;
  out['address_mode'] = c.addressMode;
  // 统一入口（双槽）：脱敏面只透出 mode 标记与入口本身（入口非秘密）；
  // entry_url = 内网入口、entry_url_wan = 外网入口；统一入口形态下列表就是派生值，
  // 前端据 config_schema/entry_url/entry_url_wan 决定填法。
  out['entry_url'] = c.entryUrl;
  out['entry_url_wan'] = c.entryUrlWan;
  // 每入口地址鉴权（脱敏：type/username + `***`；null = 服务自身认证；旧配置为 null）
  out['entry_auth_lan'] = entryAuthView(c.entryAuthLan);
  out['entry_auth_wan'] = entryAuthView(c.entryAuthWan);
  out['config_schema'] = (c.entryUrl.length > 0 || c.entryUrlWan.length > 0) ? 'single' : 'legacy';
  const m: Record<string, Object> = {
    'user_id': c.matrix.userId,
    'access_token': c.matrix.accessToken.length > 0 ? '***' : '',
    'device_id': c.matrix.deviceId
  };
  out['matrix'] = m;
  // 未建模顶层键透出（legacy gateway_admin_url / console_calm / console_effects 等）——
  // 视图是脱敏面：凭据形键不放出（本地存储仍保留，导出含凭据通道才给原文）
  for (const k of Object.keys(c.extraKeys)) {
    const lk: string = k.toLowerCase();
    if (lk.indexOf('token') >= 0 || lk.indexOf('password') >= 0 ||
      lk.indexOf('secret') >= 0 || lk.indexOf('session') >= 0) {
      continue;
    }
    out[k] = c.extraKeys[k];
  }
  out['credential_state'] = credentialStateView(c);
  out['controllerTokenSource'] = controllerTokenSource(c);
  const eff: Record<string, Object> = {};
  eff['matrix'] = effectiveUrl(c, 'matrix');
  eff['controller'] = effectiveUrl(c, 'controller');
  eff['gateway'] = effectiveUrl(c, 'gateway');
  out['effective'] = eff;
  out['configPath'] = configPathLabel();
  out['configSavedAt'] = c.configSavedAt;
  out['configWritable'] = true;
  // fresh（从未保存）= 无 rev（前端据此首写不带锁）
  out['config_rev'] = c.configRev.length > 0 ? c.configRev : null;
  const health: Record<string, Object> = {};
  health['state'] = state;
  health['path'] = configPathLabel();
  health['mtime'] = Math.floor(c.configSavedAtMs / 1000);
  health['size'] = revSize(c.configRev);
  health['writable'] = true;
  out['config_health'] = health;
  return out;
}
