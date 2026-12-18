/*
 * 本地插件 · 配置域 · 配置读写与登录
 * GET /config、GET /auth-status、PUT /config（rev 锁 + 凭据缺口 + 位置合并）、POST /login。
 * 统一入口双槽（entry_url = 内网入口 / entry_url_wan = 外网入口）作为整体提交意图；
 * 同 server 仅补/删外网槽（地址集包含关系）保留旧会话/凭据并重签 identity 指纹；换部署/
 * 换入口（不重叠）与分地址列表补丁仍按旧口径清理（0 回归）。
 */
import { http } from '@kit.NetworkKit';
import {
  AtAddress,
  AtAddressAuth,
  AtConnection,
  AtIdentity,
  EntryAddresses,
  controllerAddrSignature,
  deriveEntryAddressesDualWithAuth,
  emptyConnection,
  emptyMyIdentity,
  connectionScopeKey,
  loadConnection,
  normalizeAddressMode,
  normalizeEntryUrl,
  saveConnection
} from '../../ConnectionStore';
import {
  AtResp,
  errorResp,
  getConsoleSessionExpired,
  getCoreContext,
  getMatrixAuthStatus,
  jsonOk,
  orderedAddresses,
  pinnedNote,
  setMatrixAuthStatus
} from '../AtLocalCore';
import { syncRestart } from '../SyncEngine';
import { invalidateDataCaches } from '../AtLocalTeams';
import { scopeIdentityOf, scopeLevelOf } from '../../team/teamScope';
import { errMsg } from '../../ErrorText';
import { isObj, truthyOf, wireStr } from './cfgTypes';
import { MatrixLoginResult, matrixPasswordLogin } from '../AtLoginDiag';
import {
  configView,
  controllerTokenSource,
  entryAuthGapMessage,
  gapMessages,
  mergeAddressEntries,
  mergeEntryAuth,
  persistedCredentialKinds
} from './cfgAddress';
import { t, tf } from '../../I18n';

// 地址列表指纹（去尾斜杠、跳过空槽）：用于判断「换部署/换入口」时清旧凭据
function addrSigOf(list: AtAddress[]): string {
  const parts: string[] = [];
  for (const a of list) {
    const u: string = a.url.trim();
    if (u.length > 0) {
      parts.push(u.replace(/\/+$/, ''));
    }
  }
  return parts.join('|');
}

// 地址条目列表 → 规范化非空地址数组（去尾斜杠、跳过空槽、保序）
function addrPartsOf(list: AtAddress[]): string[] {
  const out: string[] = [];
  for (const a of list) {
    const u: string = a.url.trim().replace(/\/+$/, '');
    if (u.length > 0) {
      out.push(u);
    }
  }
  return out;
}

// 地址集兼容判定（同 server 内/外网槽）：相等，或一方为另一方的子集。
// 统一入口拆双槽后，同一 server 只填内网入口 → 补填外网入口时，两族派生列表 =
// 旧列表 ⊆ 新列表（旧地址仍在集合内）：旧 Matrix 会话 / controller token / identity 仍是
// 发给同一部署合法地址的凭据，不作废（否则用户只是补填一个外网入口就被登出/清 token）；
// 换部署或换入口地址（不重叠）→ 不兼容，按旧口径清旧凭据。空集合不参与兼容（旧行为）。
function addrSetsCompatible(oldList: AtAddress[], newList: AtAddress[]): boolean {
  if (addrSigOf(oldList) === addrSigOf(newList)) {
    return true;
  }
  const oldParts: string[] = addrPartsOf(oldList);
  const newParts: string[] = addrPartsOf(newList);
  if (oldParts.length === 0 || newParts.length === 0) {
    return false;
  }
  let oldInNew: boolean = true;
  for (const u of oldParts) {
    if (newParts.indexOf(u) < 0) {
      oldInNew = false;
      break;
    }
  }
  if (oldInNew) {
    return true;
  }
  let newInOld: boolean = true;
  for (const u of newParts) {
    if (oldParts.indexOf(u) < 0) {
      newInOld = false;
      break;
    }
  }
  return newInOld;
}

// patch 的入口鉴权是否显式选了 basic/bearer（用于「凭据无地址」拦截；none/空=清除不算）
function entryAuthSelected(raw: Object | undefined): boolean {
  if (!isObj(raw)) {
    return false;
  }
  const rec: Record<string, Object> = raw as Record<string, Object>;
  const t: string = wireStr(rec['type']).trim().toLowerCase();
  return t === 'basic' || t === 'bearer';
}

export async function handleGetConfig(): Promise<AtResp> {
  let conn: AtConnection | null = null;
  try {
    const ctx = getCoreContext();
    if (ctx !== null) {
      conn = await loadConnection(ctx);
    }
  } catch (e) {
    return errorResp(503, t($r('app.string.at_cfg_read_busy')));
  }
  const c: AtConnection = conn !== null ? conn : emptyConnection();
  return jsonOk(configView(c, conn === null ? 'fresh' : 'ok'));
}

// ── GET /auth-status（纯进程内状态，零外发请求）──

export async function handleAuthStatus(): Promise<AtResp> {
  let conn: AtConnection | null = null;
  try {
    const ctx = getCoreContext();
    if (ctx !== null) {
      conn = await loadConnection(ctx);
    }
  } catch (e) {
    // 读取异常 → 全部按未配置报（前端显示"未连接"，不阻塞）
  }
  const c: AtConnection = conn !== null ? conn : emptyConnection();
  const out: Record<string, Object> = {};
  out['matrix_token'] = c.matrix.accessToken.length > 0 ? getMatrixAuthStatus() : 'none';
  out['console_session'] = c.consoleSession.length > 0
    ? (getConsoleSessionExpired() ? 'expired' : 'active') : 'none';
  // 身份优先：admin（L1）不再持有 controllerToken；/auth-status 的 controller_token
  // 字段是页面判断「是否 L1 能力」的既有代理（SkillsPage L1/L2、ModelsPage 权限 note、
  // HomePane 状态卡）→ identity ok 且 permissionLevel===1 时报 'identity'（L2〔含历史 L3 归一〕仍 none，
  // 保持既有 L2 判定）；有配置管理员 token 时维持 config/env 旧语义。
  let src: string = controllerTokenSource(c);
  if (src.length === 0 && scopeLevelOf(scopeIdentityOf(c)) === 1) {
    src = 'identity';
  }
  out['controller_token'] = src.length > 0 ? src : 'none';
  return jsonOk(out);
}

// ── PUT /config（rev 锁 + 凭据缺口拦截 + 位置合并）──

export async function handlePutConfig(body: string): Promise<AtResp> {
  let bodyRec: Record<string, Object>;
  try {
    bodyRec = JSON.parse(body) as Record<string, Object>;
  } catch (e) {
    return errorResp(400, t($r('app.string.at_local_body_not_json')));
  }
  if (!isObj(bodyRec)) {
    return errorResp(400, t($r('app.string.at_cfg_body_must_object')));
  }
  const cfgRaw: Object | undefined = (bodyRec as Record<string, Object>)['config'];
  if (!isObj(cfgRaw)) {
    return errorResp(400, t($r('app.string.at_cfg_config_must_object')));
  }
  let incoming: Record<string, Object> = cfgRaw as Record<string, Object>;

  const ctx = getCoreContext();
  if (ctx === null) {
    return errorResp(500, t($r('app.string.at_verify_ctx_unavailable')));
  }
  // force_persist = 用户在 409「覆盖保存」/ 损坏态确认后的显式覆盖
  // （与 /config/import 的 bypassGuard 同语义：旧值留备份键；豁免 rev 锁与读失败拒保存）
  const force: boolean = (bodyRec as Record<string, Object>)['force_persist'] === true;
  let prev: AtConnection | null = null;
  try {
    prev = await loadConnection(ctx);
  } catch (e) {
    // 读失败 = 内存基线不可信 → 拒保存（防默认值盖盘）；
    // force 时按「无基线」继续（用户已显式确认覆盖，落盘走 bypassGuard 留备份键）
    if (!force) {
      return errorResp(409, t($r('app.string.at_cfg_save_refused_unreadable')));
    }
  }
  const base: AtConnection = prev !== null ? prev : emptyConnection();

  // ── 统一入口意图（单一入口；内外网双槽）──────────────
  // 补丁带字符串 entry_url（内网入口）或 entry_url_wan（外网入口）任一 = 本次显式指定
  // 统一入口双槽（同一次保存里两槽作为整体提交：补丁未带的另一槽按空串处理）：
  //   - 两槽任一非空 → 统一入口形态：controller/matrix 两族 canonical 地址由 [内网, 外网]
  //     入口派生（旧分地址列表/逐地址凭据被替换——统一入口走服务自身认证，与上游
  //     derive_entry_addresses 同口径；gateway/sglang 不受影响）；
  //   - 两槽都是空串 → 回退分地址形态（两槽清空，列表走下方按位置合并）。
  // 补丁两键都不带 = 本次不改填法（沿用 base 的形态；快捷写 address_mode 等）。
  // 兼容旧调用：只带 entry_url = 内网槽，外网槽按空处理 → 旧单入口配置行为不变。
  let entryIntent: string | null = null;
  let entryWanIntent: string | null = null;
  const entryRaw: Object | undefined = (incoming as Record<string, Object>)['entry_url'];
  const entryWanRaw: Object | undefined = (incoming as Record<string, Object>)['entry_url_wan'];
  const entryPatch: boolean = typeof entryRaw === 'string' || typeof entryWanRaw === 'string';
  if (entryPatch) {
    entryIntent = typeof entryRaw === 'string' ? normalizeEntryUrl(entryRaw as string) : '';
    entryWanIntent = typeof entryWanRaw === 'string' ? normalizeEntryUrl(entryWanRaw as string) : '';
  }
  const entryAfterLan: string = entryIntent !== null ? entryIntent : base.entryUrl;
  const entryAfterWan: string = entryWanIntent !== null ? entryWanIntent : base.entryUrlWan;
  const unifiedAfter: boolean = entryAfterLan.length > 0 || entryAfterWan.length > 0;

  // ── 统一入口每入口地址鉴权意图 ─────────────────────────────────
  // patch 显式带 entry_auth_lan / entry_auth_wan 才改该槽（缺省 = 沿用 base；null / '' /
  // {type:'none'} = 清除 = 服务自身认证；basic/bearer 走 mergeEntryAuth：`***`/留空继承旧同槽
  // 同类型凭据、类型不同不继承、不完整降级无鉴权（缺口由下方 gap 检查拦截））。
  // 旧配置缺省 → base.entryAuth* 为 null → 回写旧形态（不凭空多键）。
  const inRec: Record<string, Object> = incoming as Record<string, Object>;
  const hasLanAuthPatch: boolean = inRec['entry_auth_lan'] !== undefined;
  const hasWanAuthPatch: boolean = inRec['entry_auth_wan'] !== undefined;
  const authLanAfter: AtAddressAuth | null = hasLanAuthPatch
    ? mergeEntryAuth(base.entryAuthLan, inRec['entry_auth_lan']) : base.entryAuthLan;
  const authWanAfter: AtAddressAuth | null = hasWanAuthPatch
    ? mergeEntryAuth(base.entryAuthWan, inRec['entry_auth_wan']) : base.entryAuthWan;

  // *** 是脱敏占位符——永不接受回传覆盖真实凭据（ArkTS 禁 delete：重建剔键）
  if (wireStr(incoming['controller_token']) === '***') {
    const incNext: Record<string, Object> = {};
    for (const k of Object.keys(incoming)) {
      if (k !== 'controller_token') {
        incNext[k] = incoming[k];
      }
    }
    incoming = incNext;
  }
  if (isObj(incoming['matrix'])) {
    const mr: Record<string, Object> = incoming['matrix'] as Record<string, Object>;
    if (wireStr(mr['access_token']) === '***') {
      const mrNext: Record<string, Object> = {};
      for (const k of Object.keys(mr)) {
        if (k !== 'access_token') {
          mrNext[k] = mr[k];
        }
      }
      incoming['matrix'] = mrNext;
    }
  }

  // 凭据意图检查（保存前拦截，错误文案点名地址位置）
  const gapMsgs: string[] = [];
  // 单入口形态下两族列表由入口派生、不参与合并 → 不校验列表里的凭据意图
  // （否则旧表单残留的 basic/bearer 意图会被误报为「凭据缺口」）。
  if (!unifiedAfter && Array.isArray(incoming['matrix_homeservers'])) {
    for (const s of gapMessages('matrix', base.matrixHomeservers, incoming['matrix_homeservers'] as Object[])) {
      gapMsgs.push(s);
    }
  }
  if (!unifiedAfter && Array.isArray(incoming['controller_urls'])) {
    for (const s of gapMessages('controller', base.controllerUrls, incoming['controller_urls'] as Object[])) {
      gapMsgs.push(s);
    }
  }
  if (isObj(incoming['sglang'])) {
    const sgR: Record<string, Object> = incoming['sglang'] as Record<string, Object>;
    if (Array.isArray(sgR['urls'])) {
      for (const s of gapMessages('sglang', base.sglangUrls, sgR['urls'] as Object[])) {
        gapMsgs.push(s);
      }
    }
  }
  if (Array.isArray(incoming['gateway_admin_urls'])) {
    for (const s of gapMessages('gateway', base.gatewayAdminUrls, incoming['gateway_admin_urls'] as Object[])) {
      gapMsgs.push(s);
    }
  }
  // 统一入口每入口鉴权缺口 / 凭据无地址（仅统一入口形态；分地址下入口鉴权不生效）
  if (unifiedAfter) {
    if (hasLanAuthPatch) {
      if (entryAuthSelected(inRec['entry_auth_lan']) && entryAfterLan.length === 0) {
        gapMsgs.push(t($r('app.string.at_cfg_gap_entry_lan_auth_no_addr')));
      } else {
        const m: string = entryAuthGapMessage(t($r('app.string.at_cfg_entry_lan_label')), base.entryAuthLan, inRec['entry_auth_lan']);
        if (m.length > 0) {
          gapMsgs.push(m);
        }
      }
    }
    if (hasWanAuthPatch) {
      if (entryAuthSelected(inRec['entry_auth_wan']) && entryAfterWan.length === 0) {
        gapMsgs.push(t($r('app.string.at_cfg_gap_entry_wan_auth_no_addr')));
      } else {
        const m: string = entryAuthGapMessage(t($r('app.string.at_cfg_entry_wan_label')), base.entryAuthWan, inRec['entry_auth_wan']);
        if (m.length > 0) {
          gapMsgs.push(m);
        }
      }
    }
  }
  if (gapMsgs.length > 0) {
    return errorResp(400, gapMsgs.join('；'));
  }

  // rev 锁：带 rev 且对不上 = 页面打开后外部改过；无 rev + 已有配置 = 首载失败窗口。
  // force（用户确认覆盖）豁免两闸——显式覆盖是 409 的唯一出口（同 import bypass）。
  if (!force) {
    const revRaw: Object | undefined = (bodyRec as Record<string, Object>)['config_rev'];
    if (typeof revRaw === 'string' && (revRaw as string).length > 0) {
      if (revRaw !== base.configRev) {
        return errorResp(409, t($r('app.string.at_cfg_rev_conflict')));
      }
    } else if (prev !== null) {
      return errorResp(409, t($r('app.string.at_cfg_not_loaded')));
    }
  }

  // 浅合并（未触碰的字段原样保留）
  // 直通键浅拷贝（后续 legacy 镜像只写本次的 extra，不动 base 引用）
  const extra: Record<string, Object> = {};
  for (const k of Object.keys(base.extraKeys)) {
    extra[k] = base.extraKeys[k];
  }
  const merged: AtConnection = {
    version: base.version,
    matrixHomeservers: base.matrixHomeservers,
    controllerUrls: base.controllerUrls,
    controllerToken: base.controllerToken,
    adminUsername: base.adminUsername,
    adminPassword: base.adminPassword,
    gatewayAdminUrls: base.gatewayAdminUrls,
    consoleSession: base.consoleSession,
    sglangEnabled: base.sglangEnabled,
    sglangUrls: base.sglangUrls,
    addressMode: base.addressMode,
    entryUrl: base.entryUrl,
    entryUrlWan: base.entryUrlWan,
    entryAuthLan: base.entryAuthLan,
    entryAuthWan: base.entryAuthWan,
    matrix: { userId: base.matrix.userId, accessToken: base.matrix.accessToken, deviceId: base.matrix.deviceId },
    // 自身身份（登录后 /me 解析结果）随配置文档保留——普通保存不改它；
    // 换控制器地址后由 AtLocalCore 的地址指纹判定作废（见 controllerAddrSignature）
    identity: base.identity,
    extraKeys: extra,
    configRev: base.configRev,
    configSavedAt: base.configSavedAt,
    configSavedAtMs: base.configSavedAtMs
  };
  // 统一入口（派生规则单点在 ConnectionStore.deriveEntryAddressesDual；带每入口鉴权）：
  // 任一入口非空 = 统一入口形态，两族列表由 [内网, 外网] 入口 + 各入口鉴权派生并**忽略列表补丁**
  // （单一事实源，防「入口 + 旧列表」半迁移）；两槽皆空 = 回退分地址（入口鉴权清空），下面照常
  // 按位置合并列表。入口 URL 为空的槽其鉴权丢弃（凭据无地址由上方 gap 拦截显式 patch）。
  if (entryIntent !== null && entryWanIntent !== null) {
    merged.entryUrl = entryIntent;
    merged.entryUrlWan = entryWanIntent;
  }
  // 最终统一入口形态（base + patch 决定；auth 仅在与非空入口 URL 配对时生效）
  if (unifiedAfter) {
    merged.entryAuthLan = merged.entryUrl.length > 0 ? authLanAfter : null;
    merged.entryAuthWan = merged.entryUrlWan.length > 0 ? authWanAfter : null;
    const derived: EntryAddresses = deriveEntryAddressesDualWithAuth(merged.entryUrl, merged.entryUrlWan,
      merged.entryAuthLan, merged.entryAuthWan);
    merged.controllerUrls = derived.controllerUrls;
    merged.matrixHomeservers = derived.matrixHomeservers;
  } else {
    merged.entryAuthLan = null;
    merged.entryAuthWan = null;
  }
  if (!unifiedAfter && Array.isArray(incoming['matrix_homeservers'])) {
    merged.matrixHomeservers =
      mergeAddressEntries(base.matrixHomeservers, incoming['matrix_homeservers'] as Object[]);
  }
  if (!unifiedAfter && Array.isArray(incoming['controller_urls'])) {
    merged.controllerUrls =
      mergeAddressEntries(base.controllerUrls, incoming['controller_urls'] as Object[]);
  }
  if (Array.isArray(incoming['gateway_admin_urls'])) {
    merged.gatewayAdminUrls =
      mergeAddressEntries(base.gatewayAdminUrls, incoming['gateway_admin_urls'] as Object[]);
  }
  // legacy 单值 gateway_admin_url（config.py:763-769）：列表为准；请求未带列表时
  // 镜像为单元素列表；标量本身按 L1 字段语义保留（'***'/空不覆盖）
  const gwLegacyRaw: Object | undefined = incoming['gateway_admin_url'];
  if (typeof gwLegacyRaw === 'string') {
    const gwLegacy: string = (gwLegacyRaw as string).trim();
    if (gwLegacy.length > 0 && gwLegacy !== '***') {
      extra['gateway_admin_url'] = gwLegacy;
      if (!Array.isArray(incoming['gateway_admin_urls'])) {
        const a: AtAddress = { url: gwLegacy, auth: null };
        merged.gatewayAdminUrls = [a];
      }
    }
  }
  const ct: string = wireStr(incoming['controller_token']).trim();
  if (ct.length > 0 && ct !== '***') {
    merged.controllerToken = ct;
  }
  const au: string = wireStr(incoming['admin_username']).trim();
  if (au.length > 0 && au !== '***') {
    merged.adminUsername = au;
  }
  const ap: string = wireStr(incoming['admin_password']).trim();
  if (ap.length > 0 && ap !== '***') {
    merged.adminPassword = ap;
  }
  const cs: string = wireStr(incoming['console_session']).trim();
  if (cs.length > 0 && cs !== '***') {
    merged.consoleSession = cs;
  }
  const am: string = wireStr(incoming['address_mode']).trim();
  if (am.length > 0) {
    merged.addressMode = normalizeAddressMode(am);
  }
  if (isObj(incoming['sglang'])) {
    const sgR: Record<string, Object> = incoming['sglang'] as Record<string, Object>;
    if (Array.isArray(sgR['urls'])) {
      merged.sglangUrls = mergeAddressEntries(base.sglangUrls, sgR['urls'] as Object[]);
    } else {
      // 旧前端单地址兼容 / 空 url = 清空（不清会残留旧值）
      const legacy: string = wireStr(sgR['url']).trim();
      if (legacy.length > 0) {
        const a: AtAddress = { url: legacy, auth: null };
        merged.sglangUrls = [a];
      } else if (sgR['url'] !== undefined) {
        merged.sglangUrls = [];
      }
    }
    // Python truthy 语义（existing.update 直存：字符串 "false" 为 truthy）
    if (sgR['enabled'] !== undefined) {
      merged.sglangEnabled = truthyOf(sgR['enabled']);
    }
  }
  if (isObj(incoming['matrix'])) {
    const mr: Record<string, Object> = incoming['matrix'] as Record<string, Object>;
    const m2: AtIdentity = { userId: base.matrix.userId, accessToken: base.matrix.accessToken, deviceId: base.matrix.deviceId };
    if (typeof mr['user_id'] === 'string') {
      m2.userId = mr['user_id'] as string;
    }
    if (typeof mr['access_token'] === 'string') {
      m2.accessToken = mr['access_token'] as string;
    }
    if (typeof mr['device_id'] === 'string') {
      m2.deviceId = mr['device_id'] as string;
    }
    merged.matrix = m2;
  }

  // ── 换部署/换账号时的旧凭据清理（账号隔离）────────────────────
  // 旧 controller_token / 网关管理员账密 / console 会话属于上一部署或上一操作员；
  // 地址集或账号变化后不得带进新配置（本次请求显式提供了新值才保留）。
  //  - matrix 地址集变：旧 Matrix 会话（user_id/token/device_id）与旧 identity 作废；
  //  - controller 地址集变：旧 controllerToken 作废；
  //  - gateway 地址集变：旧管理员账密 + consoleSession 作废；
  //  - 账号（matrix.user_id）变：旧 controllerToken/管理员账密/consoleSession/identity 作废。
  const inMatrix: Record<string, Object> | null = isObj(incoming['matrix'])
    ? incoming['matrix'] as Record<string, Object> : null;
  const inMatrixToken: boolean = inMatrix !== null
    && typeof inMatrix['access_token'] === 'string'
    && (inMatrix['access_token'] as string).trim().length > 0
    && (inMatrix['access_token'] as string).trim() !== '***';
  const inCtlToken: boolean = ct.length > 0 && ct !== '***';
  const inAdminUser: boolean = au.length > 0 && au !== '***';
  const inAdminPass: boolean = ap.length > 0 && ap !== '***';
  const inConsole: boolean = cs.length > 0 && cs !== '***';
  // 统一入口双槽补丁（entryPatch）下，同 server 仅补/删外网入口槽（两族派生列表为包含关系，
  // 旧地址仍在集合内）不算换部署——旧 Matrix 会话 / controller token / identity 不作废；
  // 换部署/换入口（不重叠）仍按旧口径清理。
  // 分地址列表补丁（无 entry 键）沿用既有严格口径：地址集变（addrSigOf 不等）即清理 0 回归。
  const strictMatrixChanged: boolean = addrSigOf(base.matrixHomeservers) !== addrSigOf(merged.matrixHomeservers);
  const strictCtlChanged: boolean = addrSigOf(base.controllerUrls) !== addrSigOf(merged.controllerUrls);
  const matrixAddrChanged: boolean = entryPatch
    ? !addrSetsCompatible(base.matrixHomeservers, merged.matrixHomeservers) : strictMatrixChanged;
  const controllerAddrChanged: boolean = entryPatch
    ? !addrSetsCompatible(base.controllerUrls, merged.controllerUrls) : strictCtlChanged;
  const gatewayAddrChanged: boolean = addrSigOf(base.gatewayAdminUrls) !== addrSigOf(merged.gatewayAdminUrls);
  const accountChanged: boolean = base.matrix.userId.length > 0 && merged.matrix.userId.length > 0
    && base.matrix.userId !== merged.matrix.userId;
  if (matrixAddrChanged && !inMatrixToken) {
    merged.matrix = { userId: '', accessToken: '', deviceId: '' };
    merged.identity = emptyMyIdentity();
  }
  if ((matrixAddrChanged || controllerAddrChanged || accountChanged) && !inCtlToken) {
    merged.controllerToken = '';
  }
  if ((gatewayAddrChanged || accountChanged) && !inAdminUser) {
    merged.adminUsername = '';
  }
  if ((gatewayAddrChanged || accountChanged) && !inAdminPass) {
    merged.adminPassword = '';
  }
  if ((gatewayAddrChanged || accountChanged) && !inConsole) {
    merged.consoleSession = '';
  }
  if (accountChanged || matrixAddrChanged) {
    merged.identity = emptyMyIdentity();
  } else if (!controllerAddrChanged && merged.identity.state !== 'none' &&
    merged.identity.controllerSignature !== controllerAddrSignature(merged)) {
    // 同一部署扩/缩地址集（如补填外网入口）：地址指纹变了但部署未变——把身份缓存的
    // controllerSignature 重签到新指纹，保留已解析的级别/权限（否则读侧会按指纹不匹配作废）。
    const prevSig: string = controllerAddrSignature(base);
    if (merged.identity.controllerSignature.length === 0 || merged.identity.controllerSignature === prevSig) {
      merged.identity.controllerSignature = controllerAddrSignature(merged);
    }
  }

  try {
    // force = bypassGuard（读失败基线不可信时仍允许显式覆盖落盘，旧值留备份键）
    await saveConnection(ctx, merged, force);
  } catch (e) {
    return errorResp(500, tf($r('app.string.at_cfg_save_fail'), errMsg(e as Error)));
  }
  // 账号或连接（entry/matrix/controller 地址集）变更 = 同步域整体重启。
  // 换控制器/入口即使 matrix.userId 未变也要重开（旧部署游标与会话不得复用）；
  // 账号级内存态清理由 ConnectionStore.saveConnection → AccountScope 统一完成。
  const scopeChanged: boolean = connectionScopeKey(prev) !== connectionScopeKey(merged);
  if (scopeChanged) {
    invalidateDataCaches('config.scope');
    syncRestart('config.scope');
  }
  // 地址探测不随保存同步执行（插件为后台任务）：effective 由后续拨号
  // markWorking 自动刷新，下次 GET /config 可见。

  const resp: Record<string, Object | null> = configView(merged, 'ok');
  const cc: Record<string, Object> = {};
  cc['matrix'] = persistedCredentialKinds(merged.matrixHomeservers);
  cc['controller'] = persistedCredentialKinds(merged.controllerUrls);
  cc['sglang'] = persistedCredentialKinds(merged.sglangUrls);
  cc['gateway'] = persistedCredentialKinds(merged.gatewayAdminUrls);
  resp['credential_check'] = cc;
  return jsonOk(resp);
}

// ── POST /login（m.login.password；有序地址 failover，鉴权错不重试）──

export async function handleLogin(body: string): Promise<AtResp> {
  let bodyRec: Record<string, Object>;
  try {
    bodyRec = JSON.parse(body) as Record<string, Object>;
  } catch (e) {
    return errorResp(400, t($r('app.string.at_local_body_not_json')));
  }
  const user: string = wireStr(bodyRec['user']).trim();
  const password: string = wireStr(bodyRec['password']);
  if (user.length === 0 || password.length === 0) {
    return errorResp(400, t($r('app.string.at_cfg_login_creds_required')));
  }
  const ctx = getCoreContext();
  if (ctx === null) {
    return errorResp(500, t($r('app.string.at_verify_ctx_unavailable')));
  }
  let conn: AtConnection | null = null;
  try {
    conn = await loadConnection(ctx);
  } catch (e) {
    return errorResp(502, t($r('app.string.at_cfg_login_cfg_unreadable')));
  }
  const c: AtConnection = conn !== null ? conn : emptyConnection();
  const hss: AtAddress[] = orderedAddresses(c, 'matrix');
  if (hss.length === 0) {
    return errorResp(400, t($r('app.string.at_cfg_login_matrix_missing')));
  }
  const note: string = pinnedNote(c, 'matrix');
  // 账密登录走共享实现（AtLoginDiag.matrixPasswordLogin）：429 限流文案 / 401-403 网关鉴权与
  // 账密错归因 / 有序地址 failover；401·403·429 确定性失败不换地址。
  const res: MatrixLoginResult = await matrixPasswordLogin(c, user, password);
  if (!res.ok) {
    if (res.kind === 'rate_limited') {
      return errorResp(429, res.text);
    }
    if (res.kind === 'auth') {
      return errorResp(401, res.text);
    }
    if (res.kind === 'bad_json') {
      return errorResp(502, tf($r('app.string.at_cfg_login_bad_json'), res.detail));
    }
    if (res.kind === 'missing') {
      return errorResp(502, tf($r('app.string.at_cfg_login_bad_json'), 'user_id / access_token'));
    }
    return errorResp(502, tf($r('app.string.at_cfg_login_all_fail'), res.detail + note));
  }
  {
    const prevUser: string = conn !== null ? conn.matrix.userId.trim() : '';
    const prevCtl: string = conn !== null ? conn.controllerToken.trim() : '';
    const prevSession: string = conn !== null ? conn.consoleSession.trim() : '';
    c.matrix = {
      userId: res.userId,
      accessToken: res.accessToken,
      deviceId: res.deviceId
    };
    // 切账号（换 Matrix 用户）：上一账号/操作员遗留的 controller 管理员 token、网关
    // 管理员账密与 console 会话不得被新账号继承（否则 L2 可能借旧 L1 凭据提权/串数据）；
    // 同时作废旧 identity（登录后由设置页 refreshMyIdentity 重新探测）。
    const nextUser: string = c.matrix.userId.trim();
    if (prevUser.length > 0 && prevUser !== nextUser) {
      if (prevCtl.length > 0) {
        c.controllerToken = '';
      }
      if (prevSession.length > 0) {
        c.consoleSession = '';
      }
      if (c.adminUsername.length > 0 || c.adminPassword.length > 0) {
        c.adminUsername = '';
        c.adminPassword = '';
      }
    }
    c.identity = emptyMyIdentity();
    try {
      // 保存即广播 CONN_STORE_EVENT——sync 通道与全部取数跟着重开
      await saveConnection(ctx, c);
    } catch (e) {
      return errorResp(500, tf($r('app.string.at_cfg_login_persist_fail'), errMsg(e as Error)));
    }
    setMatrixAuthStatus('valid');
    // 登录即新身份——同步域整体重启（插件 login 成功后无条件 restart）
    invalidateDataCaches('login');
    syncRestart('login');
    const ok: Record<string, Object> = {};
    ok['ok'] = true;
    ok['user_id'] = c.matrix.userId;
    return jsonOk(ok);
  }
}
