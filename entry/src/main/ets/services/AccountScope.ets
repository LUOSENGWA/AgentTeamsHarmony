/*
 * 账号作用域统一重置（串账号修复）
 *
 * 唯一入口：ConnectionStore.saveConnection / clearConnection 在落盘后、广播
 * CONN_STORE_EVENT 前调用 applyConnectionScopeChange(prevConn, nextConn, reason)。
 * 判定「账号或连接（entry/matrix/controller 地址集）变化」→ 同步清空全部账号级
 * 内存态 + 作废在途请求 + 重启同步域；随后各页面在 CONN_STORE_EVENT 里按新连接重取。
 *
 * 为什么放在 ConnectionStore 边界：
 *   - 所有连接变更（登录 / PUT config / 导入 / 登出 / 断开）都经 saveConnection /
 *     clearConnection，天然覆盖全部入口，避免某个调用方漏调 reset；
 *   - 旧账号 RDB 按 acct 保留（多账号一键切换铺路）；仅当「同一账号换了部署/入口」
 *     时清该账号旧部署缓存（否则新部署 seed 会读到旧部署快照/消息）。
 *
 * 新增账号级缓存时：在下方 reset 列表加一行，或在模块内提供 resetXxx() 并接进来。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  AtConnection,
  connectionAddrScope,
  connectionScopeKey,
  normalizeEntryUrl
} from './ConnectionStore';
import { setConnection } from './AtLive';
import { syncResetForAccountChange } from './local/SyncEngine';
import { resetChatCaches } from './AtChat';
import { resetAttentionCaches } from './local/AtLocalAttention';
import { resetLocalLiveCaches } from './local/AtLocalLive';
import { resetOpsCaches } from './local/AtLocalOps';
import { resetTeamFilesCaches } from './local/AtLocalTeamFiles';
import { invalidateDataCaches } from './local/AtLocalTeams';
import { resetWsfCaches } from './local/kb/kbWsf';
import { resetKbGraphCaches } from './local/kb/kbGraph';
import { resetKbHandlerCaches } from './local/kb/kbHandlers';
import { resetFileSyncForAccountChange } from './local/FileSyncParts';
import { resetGatewayReloginState } from './local/AtLocalGateway';
import { clearWorkflowEventCache } from './AtData';
import { invalidateWorkflowCache } from './workflow/wfCache';
import { clearInflightGets } from './ConnectionService';
import { resetAtOpsCaches } from './AtOps';
import { resetNodeVersionCaches } from './AtNodeVersion';
import { resetNotifyAccountState } from './AtNotify';
import { resetPendingStore } from './AtPending';
import { clearLastPages } from './LastPage';
import { resetPendingNavigation } from './AppEvents';
import { cacheClearAll } from './db/AtCacheStore';
import { atcClearAll } from './cache/cacheStore';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atAccount';

// ── 服务器指纹 / 账号作用域 id（账号标识 = (server, account)；可复用于 RDB/加密键）──
// 与 connectionScopeKey（内存/缓存重置判据：保序、含 entryUrl 原文）分工不同：
//   - connectionScopeKey 回答「这次连接变更是否要清内存/整库清」；
//   - serverKey 回答「这个账号属于哪台服务器」：由统一入口 / Matrix 地址集 / Controller
//     地址集派生短指纹（双 FNV-1a 32 位混合 → 12 hex / 48 bit）。
//     地址集按「去尾斜杠 + 去重 + 排序」规范化，
//     LAN/WAN 槽位顺序、重复地址不影响服务器归属；统一入口（内网/外网任一非空，双槽）时
//     两族地址由 [内网, 外网] 入口派生后参与指纹，因此：
//       - 同一 server 的内网/外网入口组合（含槽位互换/重复）得到同一 serverKey；
//       - unified 与等价分地址配置得到同一 serverKey；
//       - 外网入口（entry_url_wan）参与指纹——不同外网入口视为不同地址集（要求 scopeId 含外网入口）。
//   - scopeId = serverKey + ':' + matrixUserId：同 server 同账号才同一账号；
//     不同 server 的同名账号视为不同账号。
// 注意：serverKey 只用于本机账号/缓存分域，不是安全凭据；不要当密钥或对外身份。
export interface ServerAddressSets {
  matrix: string[];
  controller: string[];
}

function shortHashOf(input: string): string {
  let h1: number = 0x811c9dc5;
  for (let i = 0; i < input.length; i++) {
    h1 ^= input.charCodeAt(i);
    h1 = Math.imul(h1, 0x01000193);
  }
  // 第二路反向混合补足 48 bit（短指纹只做本机分域，不是安全凭据）
  let h2: number = 0x9e3779b9;
  for (let i = input.length - 1; i >= 0; i--) {
    h2 ^= input.charCodeAt(i);
    h2 = Math.imul(h2, 0x85ebca6b);
  }
  const a: string = ('00000000' + (h1 >>> 0).toString(16)).slice(-8);
  const b: string = ('0000' + ((h2 >>> 0) >>> 16).toString(16)).slice(-4);
  return a + b;
}

function canonicalUrlsOf(urls: string[]): string[] {
  const out: string[] = [];
  for (const raw of urls) {
    let u: string = raw.trim();
    while (u.length > 0 && u.charAt(u.length - 1) === '/') {
      u = u.substring(0, u.length - 1);
    }
    if (u.length > 0 && out.indexOf(u) < 0) {
      out.push(u);
    }
  }
  out.sort((a: string, b: string): number => {
    if (a === b) {
      return 0;
    }
    return a < b ? -1 : 1;
  });
  return out;
}

// 地址 → 参与服务器指纹的两族地址集。
// 统一入口（双槽：内网/外网任一非空）= 两族地址由 [内网, 外网] 入口派生
// （与 ConnectionStore.deriveEntryAddressesDual 同口径；同址去重由下方 canonicalUrlsOf 完成）；
// 旧分地址（两槽皆空）= 矩阵/Controller 地址列表原样。外网入口参与指纹。
export function addressSetsOfProfile(entryUrl: string, entryUrlWan: string, matrixUrls: string[],
  controllerUrls: string[]): ServerAddressSets {
  const lan: string = normalizeEntryUrl(entryUrl);
  const wan: string = normalizeEntryUrl(entryUrlWan);
  if (lan.length > 0 || wan.length > 0) {
    const mx: string[] = [];
    const ctl: string[] = [];
    if (lan.length > 0) {
      mx.push(lan);
      ctl.push(lan);
    }
    if (wan.length > 0) {
      mx.push(wan);
      ctl.push(wan);
    }
    const out: ServerAddressSets = { matrix: mx, controller: ctl };
    return out;
  }
  const out: ServerAddressSets = { matrix: matrixUrls, controller: controllerUrls };
  return out;
}

// 连接 → 地址集（统一入口按双槽派生；旧分地址用两族地址列表）
export function addressSetsOfConn(conn: AtConnection | null): ServerAddressSets {
  if (conn === null) {
    const empty: ServerAddressSets = { matrix: [], controller: [] };
    return empty;
  }
  const mx: string[] = [];
  const ctl: string[] = [];
  for (const a of conn.matrixHomeservers) {
    if (a.url.trim().length > 0) {
      mx.push(a.url.trim());
    }
  }
  for (const a of conn.controllerUrls) {
    if (a.url.trim().length > 0) {
      ctl.push(a.url.trim());
    }
  }
  return addressSetsOfProfile(conn.entryUrl, conn.entryUrlWan ? conn.entryUrlWan : '', mx, ctl);
}

// 同 server 地址集兼容判定：相等，或一方为另一方的子集。
// 用途：补/删外网入口槽（旧 LAN-only 档案 ↔ 新增外网后的 LAN+WAN 档案）在 canonical 集合上
// 是包含关系 → 视为「同一 server」；换部署/换入口地址（不重叠）→ 不兼容（按旧口径隔离/作废旧凭据）。
function addressTokensOf(sets: ServerAddressSets): string[] {
  const mx: string[] = canonicalUrlsOf(sets.matrix);
  const ctl: string[] = canonicalUrlsOf(sets.controller);
  const out: string[] = [];
  for (const u of mx) {
    out.push(`m:${u}`);
  }
  for (const u of ctl) {
    out.push(`c:${u}`);
  }
  return out;
}

export function addressSetsCompatible(a: ServerAddressSets, b: ServerAddressSets): boolean {
  const ta: string[] = addressTokensOf(a);
  const tb: string[] = addressTokensOf(b);
  if (ta.length === 0 || tb.length === 0) {
    return false;
  }
  let aInB: boolean = true;
  for (const t of ta) {
    if (tb.indexOf(t) < 0) {
      aInB = false;
      break;
    }
  }
  if (aInB) {
    return true;
  }
  let bInA: boolean = true;
  for (const t of tb) {
    if (ta.indexOf(t) < 0) {
      bInA = false;
      break;
    }
  }
  return bInA;
}

// 地址集 → 服务器短指纹（空地址集 = 无 server，返回空串）
function serverKeyOfSets(sets: ServerAddressSets): string {
  const mx: string[] = canonicalUrlsOf(sets.matrix);
  const ctl: string[] = canonicalUrlsOf(sets.controller);
  if (mx.length === 0 && ctl.length === 0) {
    return '';
  }
  return 's' + shortHashOf(`m:${mx.join('|')}\nc:${ctl.join('|')}`);
}

// 地址集 → 服务器短指纹（entryUrlWan = 外网入口，参与地址集；缺省空 = 旧单入口行为）
export function serverKeyOfAddresses(entryUrl: string, matrixUrls: string[], controllerUrls: string[],
  entryUrlWan: string = ''): string {
  return serverKeyOfSets(addressSetsOfProfile(entryUrl, entryUrlWan, matrixUrls, controllerUrls));
}

// 连接 → 服务器短指纹（统一入口优先由双槽入口派生；旧分地址用两族地址列表）
export function serverKeyOf(conn: AtConnection | null): string {
  if (conn === null) {
    return '';
  }
  return serverKeyOfSets(addressSetsOfConn(conn));
}

// 连接 → 账号作用域 id（serverKey:matrixUserId；任一为空 → 空串）
export function accountScopeIdOf(conn: AtConnection | null): string {
  if (conn === null) {
    return '';
  }
  const userId: string = conn.matrix.userId.trim();
  const serverKey: string = serverKeyOf(conn);
  if (userId.length === 0 || serverKey.length === 0) {
    return '';
  }
  return `${serverKey}:${userId}`;
}

// 命名兼容（存储键可直接调用）：scopeIdOf / storageAcctOf = accountScopeIdOf
export function scopeIdOf(conn: AtConnection | null): string {
  return accountScopeIdOf(conn);
}

export function storageAcctOf(conn: AtConnection | null): string {
  return accountScopeIdOf(conn);
}

// 凭据保险库（CredentialVault）的 scope 段：优先账号作用域（serverKey:mxid）；
// 未登录（无 mxid）但已有部署地址时退回 serverKey:anon（保存/回读同一部署的
// controller token / 地址凭据）；连地址都没有时退回 local:anon。
// 只用于本机 vault 别名分域，不是安全凭据。
export function vaultScopeOf(conn: AtConnection | null): string {
  if (conn === null) {
    return 'local:anon';
  }
  const id: string = storageAcctOf(conn);
  if (id.length > 0) {
    return id;
  }
  const serverKey: string = serverKeyOf(conn);
  return serverKey.length > 0 ? `${serverKey}:anon` : 'local:anon';
}

// 账号档案（entry/地址集/mxid）→ 账号作用域 id（账号仓库解析与迁移用）
export function accountScopeIdOfProfile(entryUrl: string, matrixUrls: string[],
  controllerUrls: string[], matrixUserId: string, entryUrlWan: string = ''): string {
  const userId: string = matrixUserId.trim();
  const serverKey: string = serverKeyOfAddresses(entryUrl, matrixUrls, controllerUrls, entryUrlWan);
  if (userId.length === 0 || serverKey.length === 0) {
    return '';
  }
  return `${serverKey}:${userId}`;
}

/**
 * 连接作用域变化统一处理。
 * prev / next 为变更前后的连接（登出时 next=null）；scope 未变（如仅更新 token /
 * identity）时直接返回，不打扰现有缓存。
 */
export async function applyConnectionScopeChange(prev: AtConnection | null, next: AtConnection | null,
  reason: string): Promise<void> {
  const prevKey: string = connectionScopeKey(prev);
  const nextKey: string = connectionScopeKey(next);
  if (prevKey === nextKey) {
    return;
  }
  const prevAcct: string = prev !== null ? prev.matrix.userId.trim() : '';
  const nextAcct: string = next !== null ? next.matrix.userId.trim() : '';
  const addrChanged: boolean = connectionAddrScope(prev) !== connectionAddrScope(next);
  // 登出（next=null）不算换部署：只清当前账号（clearConnection 已按 acct 清 RDB），
  // 其它账号的 RDB 保留供多账号一键切换；仅「旧连接 → 新连接且地址集变了」才整库清。
  const deploymentChanged: boolean = prev !== null && next !== null && addrChanged;
  hilog.warn(LOG_DOMAIN, LOG_TAG,
    'scope change (%{public}s): acct %{public}s -> %{public}s addrChanged=%{public}d',
    reason, prevAcct.length > 0 ? prevAcct : '-', nextAcct.length > 0 ? nextAcct : '-',
    addrChanged ? 1 : 0);

  // ⓪ 作废旧 scope 的请求层在途态：
  //    inflightGets 已按 connectionScopeKey 键化（新 scope 不会命中旧账号在途 GET；
  //    迟到旧响应由调用方代际门丢弃，/me 另有 scope 守卫），这里再清空 Map，
  //    避免旧请求长期占用槽位。（cancelRouteProbe 机制已移除。）
  clearInflightGets();

  // ① 换部署/入口：旧部署的 RDB/atc 缓存对任何账号都不再有效 → 整库清（避免新部署
  //    下同 mxid 登录时 seed 读到旧部署的 rooms/teams_sync/消息）。同部署下切账号
  //    （地址未变）保留旧账号 RDB，供后续多账号一键切换。
  if (deploymentChanged) {
    try {
      await cacheClearAll();
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'clear rdb on addr change FAIL: %{public}s', (e as Error).message);
    }
    try {
      await atcClearAll();
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'clear atc on addr change FAIL: %{public}s', (e as Error).message);
    }
  }

  // ② AtLive 同步切到新连接：userId 立刻更新、旧 rooms 立刻清空并广播 ATLIVE_ROOMS_EVENT；
  //    非空时随即 seed 新账号本地快照 + 全量刷新（失败保持空态，不回落旧账号）。
  setConnection(next);

  // ③ 同步引擎：废止旧循环/取消在途长轮询 + 清全部账号级状态（含 _roomLastTs 等）。
  //    登录/配置保存调用方随后会走 syncRestart() 启动新循环。
  syncResetForAccountChange(reason);

  // ④ 其它账号级内存缓存（RDB/atc 已按 acct 定址 + 登出/换部署清理，这里清进程内态）
  resetChatCaches();
  resetAttentionCaches();
  resetLocalLiveCaches();
  resetOpsCaches();
  resetTeamFilesCaches();
  resetWsfCaches();
  resetKbGraphCaches();
  resetKbHandlerCaches();
  resetAtOpsCaches();
  resetNodeVersionCaches();
  resetNotifyAccountState();
  resetPendingStore();
  clearLastPages();
  resetPendingNavigation();
  resetGatewayReloginState();
  resetFileSyncForAccountChange();
  invalidateDataCaches(reason);
  invalidateWorkflowCache();
  clearWorkflowEventCache();
}
