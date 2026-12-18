/*
 * 千锻（Millforge）—— 模块更新数据层与纯逻辑（App 侧只做团队面）。
 *
 * 契约以控制器为准（三平面模块更新面，App 只消费团队面两路）：
 *   GET  {AT_CTRL}/teams/{name}/modules                   团队已装汇总（404 = 控制器无该路由）
 *   POST {AT_CTRL}/teams/{name}/modules/{module}/install  安装/更新/降级（仅 admin/manager，403 = 无权限）
 *   GET  {AT_CTRL}/millforge/index?source=&channel=       发布索引（repo/ref 缺省走控制器默认）
 *
 * 索引按 atc 缓存（TTL 10min，键含源与频道）；索引拉取失败只降级
 *（UI 空态 + 重试），不阻塞已装列表。
 * 状态机与版本选项规则对齐工作台前端 moduleUpdatePicker（六态判定顺序、
 * newer 模式、current/unavailable 禁用原因）。
 */
import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from './ConnectionService';
import { AtConnection, connLabel } from './ConnectionStore';
import { storageAcctOf } from './AccountScope';
import { t, tf } from './I18n';
import { AT_CTRL, TeamMutResult, WorkerUpdatePayload } from './team/teamTypes';
import { updateWorker } from './team/teamMutate';
import { objOf, strOf, numOf, boolOf, strArrOf, arrOf, recOf } from './JsonUtil';
import { atcKey, atcGet, atcSet, atcIsFresh, AtcEntry } from './cache/cacheStore';

// 发布索引 TTL：任务书口径 10min（频道/源变化即换键，旧键自然过期）
export const MFX_INDEX_TTL_MS: number = 10 * 60 * 1000;
// 源固定 github（控制器缺省源）；频道三选，默认 beta（与索引缺省一致）
const MFX_SOURCE: string = 'github';
export const MFX_DEFAULT_CHANNEL: string = 'beta';
export const MFX_CHANNELS: string[] = ['stable', 'beta', 'alpha'];

// ── 索引模型 ───────────────────────────────────────────────────────

export class MfxIndexVersion {
  version: string = '';
  // 安装 payload 必填：zip 制品文件名 + sha256（缺一即该版本不可选）
  artifact: string = '';
  sha256: string = '';
}

export class MfxIndexModule {
  module: string = '';
  name: string = '';
  // runner = 不可安装（UI 按钮禁用）
  kind: string = '';
  // 安装/匹配用插件 id（缺省 = 模块名）
  pluginId: string = '';
  latest: string = '';
  note: string = '';
  versions: MfxIndexVersion[] = [];
}

export class MfxIndex {
  channel: string = '';
  modules: MfxIndexModule[] = [];
  fetchedAt: string = '';
}

// 上游 artifacts[] 条目（对象 map 形态规范化时补 artifact/sha256 用）
interface MfxArtifact {
  name: string;
  sha256: string;
}

// ── 团队已装模型 ───────────────────────────────────────────────────

export class MfxTeamMemberRow {
  worker: string = '';
  version: string = '';
  loaded: boolean = false;
}

// 版本号 → 成员数 直方图条目
export class MfxVersionCount {
  version: string = '';
  count: number = 0;
}

export class MfxTeamModuleRow {
  module: string = '';
  name: string = '';
  kind: string = '';
  members: MfxTeamMemberRow[] = [];
  versions: MfxVersionCount[] = [];
  consistent: boolean = true;
}

export class MfxTeamError {
  worker: string = '';
  error: string = '';
}

export class MfxTeamModulesResult {
  // false = 控制器无该路由（404）/ kube 模式受限（503），reason 定位原因
  supported: boolean = true;
  reason: string = '';
  rows: MfxTeamModuleRow[] = [];
  errors: MfxTeamError[] = [];
}

export class MfxInstallResult {
  ok: boolean = false;
  status: number = 0;
  updated: string[] = [];
  targetVersion: string = '';
  error: string = '';
  failedWorker: string = '';
  failedError: string = '';
  // 403 = 仅 admin/manager 可安装（UI 置灰全部安装入口 + 文案）
  forbidden: boolean = false;
}

export class MfxVersionOption {
  value: string = '';
  label: string = '';
  disabled: boolean = false;
  // '' | 'current'（已装版本）| 'unavailable'（缺 artifact/sha256）
  reason: string = '';
}

// ── 版本比较 / 状态机（与工作台 moduleUpdatePicker 同规则）─────────

// semver-lite：逐段数字比数字、非数字比字符串、缺段为小
export function mfxCompareVersions(a: string, b: string): number {
  const pa: string[] = a.split(/[.\-+]/).filter((s: string): boolean => s.length > 0);
  const pb: string[] = b.split(/[.\-+]/).filter((s: string): boolean => s.length > 0);
  const n: number = Math.max(pa.length, pb.length);
  for (let i = 0; i < n; i++) {
    const xa: string = i < pa.length ? pa[i] : '';
    const xb: string = i < pb.length ? pb[i] : '';
    if (xa.length === 0 && xb.length === 0) {
      continue;
    }
    if (xa.length === 0) {
      return -1;
    }
    if (xb.length === 0) {
      return 1;
    }
    const na: number = Number(xa);
    const nb: number = Number(xb);
    if (!isNaN(na) && !isNaN(nb)) {
      if (na !== nb) {
        return na < nb ? -1 : 1;
      }
    } else if (xa !== xb) {
      return xa < xb ? -1 : 1;
    }
  }
  return 0;
}

// runner 不可安装（契约）；其余可装
export function mfxIsInstallable(entry: MfxIndexModule): boolean {
  return entry.kind.toLowerCase() !== 'runner';
}

// 条目安装/匹配用插件 id（缺省 = 模块名）
export function mfxEntryPluginId(entry: MfxIndexModule): string {
  return entry.pluginId.length > 0 ? entry.pluginId : entry.module;
}

// 已装行 → 索引条目（module 名或插件 id 任一命中）
export function mfxEntryFor(row: MfxTeamModuleRow, index: MfxIndex | null): MfxIndexModule | null {
  if (index === null) {
    return null;
  }
  for (const m of index.modules) {
    if (m.module === row.module || mfxEntryPluginId(m) === row.module) {
      return m;
    }
  }
  return null;
}

// 行当前版本：版本直方图单键 → 该版本；多键（版本不一致）→ ''（不可判定）
export function mfxRowCurrentVersion(row: MfxTeamModuleRow): string {
  if (row.versions.length !== 1) {
    return '';
  }
  return row.versions[0].version;
}

// 六态判定，顺序：不可安装 → 无版本 → 已装（有/无更新）→ 不一致 → 未装。
// 「可更新」要求存在可安装（artifact+sha256 齐）的新版本，否则标签会说
// 可更新、下拉却无一项可选。
export function mfxUpdateState(entry: MfxIndexModule | null, current: string,
  hasInstalled: boolean, consistent: boolean): string {
  if (entry === null) {
    // 索引外行不走状态机（UI 虚线卡 + 成员明细）
    return 'out-of-index';
  }
  if (!mfxIsInstallable(entry)) {
    return 'not-installable';
  }
  if (entry.versions.length === 0) {
    return 'no-versions';
  }
  if (current.length > 0) {
    let hasUpdatable: boolean = false;
    for (const v of entry.versions) {
      if (v.artifact.length > 0 && v.sha256.length > 0 && mfxCompareVersions(v.version, current) > 0) {
        hasUpdatable = true;
        break;
      }
    }
    return hasUpdatable ? 'update-available' : 'up-to-date';
  }
  if (hasInstalled || !consistent) {
    return 'inconsistent';
  }
  return 'not-installed';
}

// 版本下拉选项：过滤 → 版本降序 → 标禁用。
// mode 'newer'（已装且有更新）：只保留比当前新的版本。
export function mfxVersionOptions(entry: MfxIndexModule, current: string, mode: string): MfxVersionOption[] {
  const list: MfxIndexVersion[] = [];
  for (const v of entry.versions) {
    if (v.version.length === 0) {
      continue;
    }
    if (mode === 'newer' && current.length > 0 && mfxCompareVersions(v.version, current) <= 0) {
      continue;
    }
    list.push(v);
  }
  list.sort((a: MfxIndexVersion, b: MfxIndexVersion): number => mfxCompareVersions(b.version, a.version));
  const out: MfxVersionOption[] = [];
  for (const v of list) {
    const opt: MfxVersionOption = new MfxVersionOption();
    opt.value = v.version;
    opt.label = v.version;
    const isCurrent: boolean = current.length > 0 && mfxCompareVersions(v.version, current) === 0;
    const available: boolean = v.artifact.length > 0 && v.sha256.length > 0;
    opt.disabled = isCurrent || !available;
    opt.reason = isCurrent ? 'current' : (available ? '' : 'unavailable');
    out.push(opt);
  }
  return out;
}

// 默认选中 = 最新可安装且非当前（选项已降序）→ 无则 ''
export function mfxPickDefaultVersion(options: MfxVersionOption[]): string {
  for (const o of options) {
    if (!o.disabled) {
      return o.value;
    }
  }
  return '';
}

// 安装方向：未装 → install；低于当前 → downgrade；其余（含同版本）→ update
export function mfxDirectionFor(version: string, current: string): string {
  if (current.length === 0) {
    return 'install';
  }
  return mfxCompareVersions(version, current) < 0 ? 'downgrade' : 'update';
}

// 取版本条目的 artifact/sha256（安装 payload 必填）
export function mfxVersionOf(entry: MfxIndexModule, version: string): MfxIndexVersion | null {
  for (const v of entry.versions) {
    if (v.version === version) {
      return v;
    }
  }
  return null;
}

// ── 展示文案（纯函数；页面渲染与代码级对账共用同一套口径）─────────

// 版本选项标签：当前已装 / 缺制品不可用 各带后缀（下拉里可见原因）
export function mfxOptionLabel(o: MfxVersionOption): string {
  if (o.reason === 'current') {
    return `${o.label}（${t($r('app.string.at_millforge_version_current'))}）`;
  }
  if (o.reason === 'unavailable') {
    return `${o.label}（${t($r('app.string.at_millforge_version_unavailable'))}）`;
  }
  return o.label;
}

// 已装行子题：单键直方图 = 「已装 X」；多键 = 「v×n / v×n」；无 = 「未装」
export function mfxRowSubText(row: MfxTeamModuleRow): string {
  if (row.versions.length === 1) {
    return tf($r('app.string.at_millforge_tag_installed'), row.versions[0].version);
  }
  if (row.versions.length > 1) {
    const parts: string[] = [];
    for (const vc of row.versions) {
      parts.push(`${vc.version}×${vc.count}`);
    }
    return parts.join(' / ');
  }
  return t($r('app.string.at_millforge_tag_not_installed'));
}

// 状态标签文案（六态 + 索引外）
export function mfxStateTagText(state: string): string {
  if (state === 'update-available') {
    return t($r('app.string.at_millforge_tag_update'));
  }
  if (state === 'up-to-date') {
    return t($r('app.string.at_millforge_tag_latest'));
  }
  if (state === 'inconsistent') {
    return t($r('app.string.at_millforge_tag_inconsistent'));
  }
  if (state === 'not-installable') {
    return t($r('app.string.at_millforge_tag_not_installable'));
  }
  if (state === 'no-versions') {
    return t($r('app.string.at_millforge_tag_no_versions'));
  }
  if (state === 'out-of-index') {
    return t($r('app.string.at_millforge_tag_out_of_index'));
  }
  return t($r('app.string.at_millforge_tag_not_installed'));
}

// 动作按钮文案：安装中 > 不一致（统一到此版本）> 方向（安装/降级/更新）
export function mfxActionLabel(state: string, direction: string, installing: boolean): string {
  if (installing) {
    return t($r('app.string.at_millforge_btn_installing'));
  }
  if (state === 'inconsistent') {
    return t($r('app.string.at_millforge_btn_unify'));
  }
  if (direction === 'install') {
    return t($r('app.string.at_millforge_btn_install'));
  }
  if (direction === 'downgrade') {
    return t($r('app.string.at_millforge_btn_downgrade'));
  }
  return t($r('app.string.at_millforge_btn_update'));
}

// 落地判据（安装指令下发后轮询用）：目标版本已出现，且团队一致或
// 目标版本覆盖全部上报成员
export function mfxLanded(row: MfxTeamModuleRow | null, version: string): boolean {
  if (row === null || version.length === 0) {
    return false;
  }
  let c: number = 0;
  for (const vc of row.versions) {
    if (vc.version === version) {
      c = vc.count;
    }
  }
  if (c < 1) {
    return false;
  }
  return row.consistent || c >= row.members.length;
}

// ── 宽容解析 ───────────────────────────────────────────────────────

// 上游 artifacts[] → 优先 pinned（与条目 artifact 同名）/ *.zip / 第一个
//（安装只认 zip）
function mfxPickArtifact(arts: Object[], pinnedName: string): MfxArtifact | null {
  let pinned: MfxArtifact | null = null;
  let zip: MfxArtifact | null = null;
  let first: MfxArtifact | null = null;
  for (const item of arts) {
    const arec: Record<string, Object> | null = recOf(item);
    if (arec === null) {
      continue;
    }
    const name: string = strOf(arec, 'name', '');
    const sha: string = strOf(arec, 'sha256', '');
    if (name.length === 0 || sha.length === 0) {
      continue;
    }
    const a: MfxArtifact = { name: name, sha256: sha };
    if (first === null) {
      first = a;
    }
    if (zip === null && name.endsWith('.zip')) {
      zip = a;
    }
    if (pinned === null && pinnedName.length > 0 && name === pinnedName) {
      pinned = a;
    }
  }
  if (pinned !== null) {
    return pinned;
  }
  return zip !== null ? zip : first;
}

function mfxParseIndexVersion(version: string, rec: Record<string, Object>): MfxIndexVersion {
  const v: MfxIndexVersion = new MfxIndexVersion();
  v.version = version;
  v.artifact = strOf(rec, 'artifact', '');
  v.sha256 = strOf(rec, 'sha256', '');
  // 上游只给 artifacts[] 时按控制器同款规则补 artifact/sha256，
  // 否则版本条目会因字段缺失全部不可选
  if (v.artifact.length === 0 || v.sha256.length === 0) {
    const picked: MfxArtifact | null = mfxPickArtifact(arrOf(rec, 'artifacts'), v.artifact);
    if (picked !== null) {
      if (v.artifact.length === 0) {
        v.artifact = picked.name;
      }
      if (v.sha256.length === 0) {
        v.sha256 = picked.sha256;
      }
    }
  }
  return v;
}

// 版本列表三形态：数组 / 对象 map（key = 版本号）/ 条目自身单 version
function mfxParseIndexVersions(rec: Record<string, Object>): MfxIndexVersion[] {
  const out: MfxIndexVersion[] = [];
  const vraw: Object = rec['versions'];
  if (Array.isArray(vraw)) {
    for (const item of vraw as Object[]) {
      const vrec: Record<string, Object> | null = recOf(item);
      if (vrec === null) {
        continue;
      }
      const ver: string = strOf(vrec, 'version', '');
      if (ver.length > 0) {
        out.push(mfxParseIndexVersion(ver, vrec));
      }
    }
    if (out.length > 0) {
      return out;
    }
  }
  const vmap: Record<string, Object> | null = recOf(vraw);
  if (vmap !== null) {
    const keys: string[] = Object.keys(vmap);
    for (const key of keys) {
      const sub: Record<string, Object> | null = recOf(vmap[key]);
      out.push(mfxParseIndexVersion(key, sub !== null ? sub : {}));
    }
    if (out.length > 0) {
      return out;
    }
  }
  const single: string = strOf(rec, 'version', '');
  if (single.length > 0) {
    out.push(mfxParseIndexVersion(single, rec));
  }
  return out;
}

function mfxParseIndexModule(name: string, rec: Record<string, Object>): MfxIndexModule {
  const m: MfxIndexModule = new MfxIndexModule();
  m.module = name;
  m.name = strOf(rec, 'name', '');
  m.kind = strOf(rec, 'kind', '');
  m.pluginId = strOf(rec, 'pluginId', strOf(rec, 'plugin_id', ''));
  m.latest = strOf(rec, 'latest', '');
  m.note = strOf(rec, 'note', '');
  m.versions = mfxParseIndexVersions(rec);
  return m;
}

// GET /millforge/index 载荷宽容解析：modules 对象 map（key = 模块名）或数组
export function mfxParseIndexRecord(rec: Record<string, Object>): MfxIndex {
  const idx: MfxIndex = new MfxIndex();
  idx.channel = strOf(rec, 'channel', '');
  idx.fetchedAt = strOf(rec, 'fetched_at', '');
  const modulesOut: MfxIndexModule[] = [];
  const modsRaw: Object = rec['modules'];
  if (Array.isArray(modsRaw)) {
    for (const item of modsRaw as Object[]) {
      const mrec: Record<string, Object> | null = recOf(item);
      if (mrec === null) {
        continue;
      }
      const name: string = strOf(mrec, 'module', '');
      if (name.length > 0) {
        modulesOut.push(mfxParseIndexModule(name, mrec));
      }
    }
  } else {
    const mrec0: Record<string, Object> | null = recOf(modsRaw);
    if (mrec0 !== null) {
      const keys: string[] = Object.keys(mrec0);
      for (const key of keys) {
        const sub: Record<string, Object> | null = recOf(mrec0[key]);
        if (sub !== null) {
          modulesOut.push(mfxParseIndexModule(key, sub));
        }
      }
    }
  }
  idx.modules = modulesOut;
  return idx;
}

function mfxParseTeamRow(rec: Record<string, Object>): MfxTeamModuleRow {
  const row: MfxTeamModuleRow = new MfxTeamModuleRow();
  row.module = strOf(rec, 'module', '');
  row.name = strOf(rec, 'name', '');
  row.kind = strOf(rec, 'kind', '');
  row.consistent = boolOf(rec, 'consistent', true);
  const members: MfxTeamMemberRow[] = [];
  for (const item of arrOf(rec, 'members')) {
    const mrec: Record<string, Object> | null = recOf(item);
    if (mrec === null) {
      continue;
    }
    const m: MfxTeamMemberRow = new MfxTeamMemberRow();
    m.worker = strOf(mrec, 'worker', '');
    m.version = strOf(mrec, 'version', '');
    m.loaded = boolOf(mrec, 'loaded', false);
    members.push(m);
  }
  row.members = members;
  const versions: MfxVersionCount[] = [];
  const vmap: Record<string, Object> | null = recOf(rec['versions']);
  if (vmap !== null) {
    const keys: string[] = Object.keys(vmap);
    for (const key of keys) {
      const vc: MfxVersionCount = new MfxVersionCount();
      vc.version = key;
      vc.count = numOf(vmap, key, 0);
      versions.push(vc);
    }
  }
  versions.sort((a: MfxVersionCount, b: MfxVersionCount): number => mfxCompareVersions(b.version, a.version));
  row.versions = versions;
  return row;
}

// GET /teams/{name}/modules 载荷解析
export function mfxParseTeamModulesRecord(rec: Record<string, Object>): MfxTeamModulesResult {
  const out: MfxTeamModulesResult = new MfxTeamModulesResult();
  const rows: MfxTeamModuleRow[] = [];
  for (const item of arrOf(rec, 'modules')) {
    const rrec: Record<string, Object> | null = recOf(item);
    if (rrec !== null) {
      rows.push(mfxParseTeamRow(rrec));
    }
  }
  out.rows = rows;
  const errs: MfxTeamError[] = [];
  for (const item of arrOf(rec, 'errors')) {
    const erec: Record<string, Object> | null = recOf(item);
    if (erec === null) {
      continue;
    }
    const e: MfxTeamError = new MfxTeamError();
    e.worker = strOf(erec, 'worker', '');
    e.error = strOf(erec, 'error', '');
    errs.push(e);
  }
  out.errors = errs;
  return out;
}

// ── 取数（请求层复用 doAtRequest 多地址/凭据/超时语义）─────────────

// GET /millforge/index：atc 缓存 TTL 10min（键含源与频道）；
// force = true 绕过缓存（频道切换 / 手动重试）。非 2xx 抛错 → UI 降级空态。
export async function fetchMfxIndex(conn: AtConnection, channel: string, force: boolean): Promise<MfxIndex> {
  // 账号 + 连接双定址：Millforge 频道内容按账号权限/团队可见性返回
  const acct: string = storageAcctOf(conn);
  const ckey: string = atcKey(['mfx', acct.length > 0 ? acct : 'anon', connLabel(conn), MFX_SOURCE, channel]);
  if (!force) {
    const cached: AtcEntry | null = await atcGet(ckey);
    if (cached !== null && atcIsFresh(Date.now(), cached.meta.ts, cached.meta.ttlMs)) {
      try {
        const rec: Record<string, Object> | null = objOf(JSON.parse(cached.data) as Object);
        if (rec !== null) {
          return mfxParseIndexRecord(rec);
        }
      } catch (_) {
        // 缓存体损坏按未命中处理，走实时拉取
      }
    }
  }
  const resp: http.HttpResponse = await doAtRequest(
    `${AT_CTRL}/millforge/index?source=${MFX_SOURCE}&channel=${encodeURIComponent(channel)}`,
    http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const rec: Record<string, Object> = jsonOf(resp);
  void atcSet(ckey, JSON.stringify(rec),
    { ttlMs: MFX_INDEX_TTL_MS, cls: 'mfx', acct: acct });
  return mfxParseIndexRecord(rec);
}

// GET /teams/{name}/modules：404 = 控制器无该路由（老版本，诚实降级不抛错）；
// 503 = kube 模式受限（控制器仅内嵌 kube 面提供安装/汇总）。
export async function fetchMfxTeamModules(conn: AtConnection, team: string): Promise<MfxTeamModulesResult> {
  const resp: http.HttpResponse = await doAtRequest(
    `${AT_CTRL}/teams/${encodeURIComponent(team)}/modules`, http.RequestMethod.GET, null, conn);
  if (resp.responseCode === 404) {
    const out: MfxTeamModulesResult = new MfxTeamModulesResult();
    out.supported = false;
    out.reason = 'controller_too_old';
    return out;
  }
  if (resp.responseCode === 503) {
    const out: MfxTeamModulesResult = new MfxTeamModulesResult();
    out.supported = false;
    out.reason = 'kube_mode';
    return out;
  }
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  return mfxParseTeamModulesRecord(jsonOf(resp));
}

// POST /teams/{name}/modules/{module}/install：写面不缓存。
// body 只带 source/channel/version/artifact/sha256——repo/ref 省略走控制器
// 默认源仓库。403 只置 forbidden（UI 置灰 + 文案，不当错误 toast 轰炸）。
// 成功与失败体同为 JSON（{updated,target_version,failed?} / {error,...}），
// 逐成员分发、首个失败即停 → failed 如实回报。
export async function mfxInstallTeamModule(conn: AtConnection, team: string, module: string,
  channel: string, version: string, artifact: string, sha256: string): Promise<MfxInstallResult> {
  const out: MfxInstallResult = new MfxInstallResult();
  const body: Record<string, Object> = {};
  body['source'] = MFX_SOURCE;
  body['channel'] = channel;
  body['version'] = version;
  body['artifact'] = artifact;
  body['sha256'] = sha256;
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest(
      `${AT_CTRL}/teams/${encodeURIComponent(team)}/modules/${encodeURIComponent(module)}/install`,
      http.RequestMethod.POST, JSON.stringify(body), conn);
  } catch (e) {
    out.error = e instanceof Error ? e.message : String(e);
    return out;
  }
  out.status = resp.responseCode;
  if (resp.responseCode === 403) {
    out.forbidden = true;
    out.error = 'forbidden';
    return out;
  }
  let rec: Record<string, Object> | null = null;
  const result: Object = resp.result;
  if (typeof result === 'string') {
    try {
      rec = objOf(JSON.parse(result) as Object);
    } catch (_) {
      rec = null;
    }
  }
  if (rec !== null) {
    out.updated = strArrOf(rec, 'updated');
    out.targetVersion = strOf(rec, 'target_version', version);
    out.error = strOf(rec, 'error', '');
    const failed: Record<string, Object> | null = recOf(rec['failed']);
    if (failed !== null) {
      out.failedWorker = strOf(failed, 'worker', '');
      out.failedError = strOf(failed, 'error', '');
    }
  }
  out.ok = resp.responseCode >= 200 && resp.responseCode < 300;
  if (!out.ok && out.error.length === 0) {
    out.error = `HTTP ${resp.responseCode}`;
  }
  return out;
}

// ── 注入 MVP：worker SOUL 注入 / 技能包上传（回写先读后合并）────────

// GET /teams/{name} → 当前团队 worker roster（注入 tab 选人列表）
export async function fetchMfxWorkerRoster(conn: AtConnection, team: string): Promise<string[]> {
  const resp: http.HttpResponse = await doAtRequest(
    `${AT_CTRL}/teams/${encodeURIComponent(team)}`, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const members: Object[] = arrOf(jsonOf(resp), 'workerMembers');
  const out: string[] = [];
  for (const m of members) {
    const rec: Record<string, Object> | null = objOf(m);
    if (rec !== null) {
      const n: string = strOf(rec, 'name', '');
      if (n.length > 0) {
        out.push(n);
      }
    }
  }
  return out;
}

// GET /workers/{name} → soul 原文（WorkerInfo 无 soul 字段，控制器明细回显；
// SOUL 编辑预填源——应用时文本框即合并结果，PUT 只带 soul 键不覆盖其它字段）
export async function fetchMfxWorkerSoul(conn: AtConnection, name: string): Promise<string> {
  const resp: http.HttpResponse = await doAtRequest(
    `${AT_CTRL}/workers/${encodeURIComponent(name)}`, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  return strOf(jsonOf(resp), 'soul', '');
}

// 应用 SOUL：PUT /workers/{name} 只发 soul 键（空串 = 服务端语义不覆盖，
// 与 updateWorker「soul 非空才发」一致；model/skills/env 等未触及字段不动）
export function applyMfxWorkerSoul(conn: AtConnection, name: string, soul: string): Promise<TeamMutResult> {
  const p: WorkerUpdatePayload = new WorkerUpdatePayload();
  p.soul = soul;
  return updateWorker(conn, name, p);
}

// SKILL.md frontmatter 的 name（首个 `---` 块内的 name: 行；引号剥离）
export function mfxSkillNameFromMd(md: string): string {
  const lines: string[] = md.split(/\r?\n/);
  let inFm: boolean = false;
  for (const raw of lines) {
    const line: string = raw.trim();
    if (!inFm) {
      if (line === '---') {
        inFm = true;
      }
      continue;
    }
    if (line === '---') {
      break;
    }
    if (line.startsWith('name:')) {
      let v: string = line.substring(5).trim();
      if (v.length >= 2 && (v.startsWith('"') || v.startsWith("'")) &&
        (v.endsWith('"') || v.endsWith("'"))) {
        v = v.substring(1, v.length - 1);
      }
      return v.trim();
    }
  }
  return '';
}

// 控制器技能名规则（skills_handler.go skillNameRe 同款）
export function mfxSkillNameOk(name: string): boolean {
  return /^[a-z0-9][a-z0-9-]{0,63}$/.test(name);
}

// 技能追加去重合并（保留现有顺序；重复技能名不重复挂）
export function mergeMfxSkills(existing: string[], add: string): string[] {
  const out: string[] = [];
  for (const s of existing) {
    if (!out.includes(s)) {
      out.push(s);
    }
  }
  if (add.length > 0 && !out.includes(add)) {
    out.push(add);
  }
  return out;
}
