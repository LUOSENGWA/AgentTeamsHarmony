/*
 * AtModelAccess.ets —— 人员模型授权数据层（插件 #1513 管理面移植）。
 * 参照源（只读）：Web api/domains/modelAccess.ts（509L：端点族 + 纯函数语义）。
 *
 * 端点（controller 相对基 = /controller/api/v1，AT_CTRL 同源）：
 *   GET  /humans/{name}               人 CR（含 spec.modelAccess）
 *   GET  /humans/{name}?resolve=1     生效值 + modelAccess.capabilities
 *                                     （提取失败 → null 降级，主读错误照抛）
 *   PUT  /humans/{name}               读-改-写，只动 modelAccess 一个字段；
 *                                     PUT 404/405 → PATCH merge-patch 兜底
 *   GET  /model-access-tables         共享表清单（404 或 500 且 detail 含
 *                                     "no matches for kind"+"modelaccesstable"
 *                                     → supported=false = CRD 未装，非瞬时失败）
 *   GET  /model-access?worker=        worker 级授权只读视图（404/形状非法
 *                                     → {access:null, unsupported:true} 不抛）
 *
 * wire 契约要点（与插件逐字一致）：
 * - (provider, model) 成对；role 空 = 默认作用域；table 与内联 entries 二选一
 *   （内联优先，写面照原样带两键，由服务端裁决）；
 * - spawn/CLI inherit===true → {inherit:true}（丢 entries，继承优先）；
 * - **codingCli wire 是数组 [{cli, entries?, inherit?}]，不是 map（map → 400）**；
 * - 整 scope 无有效内容 → 过滤；全空 → payload null（清除字段 = fail-closed 全锁）。
 */

import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from './ConnectionService';
import { AtConnection } from './ConnectionStore';
import { AT_CTRL } from './team/teamTypes';
import { objOf, arrVal, strVal } from './JsonUtil';
import { t } from './I18n';

// ---------- 模型 ----------

// 行草稿稳定 id 序列（ForEach key 用；serializeScope 不含 uid，wire 无感）
let maUidSeq: number = 0;

export function nextMaUid(): number {
  maUidSeq++;
  return maUidSeq;
}

// 一条 (provider, model) 对（成对契约）
export class ModelAccessPair {
  uid: number = 0;
  provider: string = '';
  model: string = '';
}

// 单 CLI 授权（读面归一自 CR 数组项；写面再转回数组）
export class MaCliAccess {
  uid: number = 0;
  cli: string = '';
  entries: ModelAccessPair[] = [];
  inherit: boolean = false;
}

// Human spec.modelAccess 的一个 scope（授权轴：role + coding CLI）
export class MaScope {
  uid: number = 0;
  role: string = '';        // 空 = 默认作用域；'*' = 全部 role
  table: string = '';       // 共享表引用（可选）
  mainEntries: ModelAccessPair[] = [];
  spawnEntries: ModelAccessPair[] = [];
  spawnInherit: boolean = false;
  clis: MaCliAccess[] = [];
}

// ?resolve=1 生效值授权摘要（只读；canEdit=false 汇总成 allLocked）
export class MaCaps {
  hasMain: boolean = false;
  mainCanEdit: boolean = true;
  hasSpawn: boolean = false;
  spawnCanEdit: boolean = true;
  cliCanEdit: boolean[] = [];
}

// 读取视图（CR 原样 + 归一化 scopes + 生效值授权摘要）
export class MaView {
  cr: Record<string, Object> = {};
  scopes: MaScope[] = [];
  caps: MaCaps | null = null;
  allLocked: boolean = false;
}

// 共享表清单结果（supported=false → 调用方隐藏表选择器，只留内联 entries）
export class MaTables {
  supported: boolean = false;
  tables: string[] = [];
}

// worker 级授权只读视图（unsupported=true = 旧版 controller 无此端点）
export class MaWorkerView {
  access: Record<string, Object> | null = null;
  unsupported: boolean = false;
}

// ---------- worker 级 payload 解析 + 展示纯函数（#1513 消费面） ----------
// 参照源（只读）：Web api/domains/modelAccess.ts（ModelAccessPayload wire 形状）
// + lib/modelAccess.ts（surfaceBadge/pairAllowed/lockedAll 纯函数，node 可直测）。
//
// wire 契约（api/domains/modelAccess.ts 头注逐字）：
//   { capabilities: { main: {canEdit, inheritedFrom?},
//                    spawn: {canEdit, inherit, ...},
//                    codingCli: { "<cli>": {canEdit, inherit, inheritedFrom?,
//                                           status?: cli_not_granted|byok_unsupported} } },
//     surfaces: { main: {entries:[{provider,model}]}, spawn: {...},
//                codingCli: { "<cli>": {entries:[...]} } },
//     current: {...}, locked: bool, catalogUnavailable?: bool }

// 单 surface 授权能力（main 无 inherit；spawn/codingCli 有 inherit + status）
export class MaSurfaceCap {
  canEdit: boolean = false;
  inherit: boolean = false;
  inheritedFrom: string = '';
  status: string = '';        // 'cli_not_granted' | 'byok_unsupported' | ''
}

// worker 级授权 payload 解析结果（parseWorkerAccess 产物）
export class MaWorkerPayload {
  main: MaSurfaceCap | null = null;
  spawn: MaSurfaceCap | null = null;
  cliCaps: Map<string, MaSurfaceCap> = new Map<string, MaSurfaceCap>();
  mainPairs: ModelAccessPair[] = [];
  spawnPairs: ModelAccessPair[] = [];
  cliPairs: Map<string, ModelAccessPair[]> = new Map<string, ModelAccessPair[]>();
  locked: boolean = false;             // fail-closed：缺 modelAccess → 整弹窗只读
  catalogUnavailable: boolean = false; // 模型目录暂不可用（顶部灰条）
}

// 徽标五态（lib/modelAccess.ts SurfaceBadge 移植；文案/颜色映射在渲染层）
export class MaSurfaceBadge {
  // 'editable' | 'inherited' | 'not_granted' | 'byok' | 'readonly'
  kind: string = 'readonly';
  from: string = '';                  // inherited 的来源
}

// surface 授权 → 徽标五态（lib/modelAccess.ts surfaceBadge 1:1）。判定序：
// ① canEdit && !inherit → editable
// ② status = cli_not_granted / byok_unsupported → not_granted / byok
//    （② 置于 ④ 兜底之前：两态比「只读」更具体，readonly 兜底先行则不可达）
// ③ inherit → inherited（带来源）
// ④ 兜底 → readonly
export function maSurfaceBadge(cap: MaSurfaceCap | null): MaSurfaceBadge {
  const out: MaSurfaceBadge = new MaSurfaceBadge();
  if (cap === null) {
    return out;
  }
  if (cap.canEdit && !cap.inherit) {
    out.kind = 'editable';
    return out;
  }
  if (cap.status === 'cli_not_granted') {
    out.kind = 'not_granted';
    return out;
  }
  if (cap.status === 'byok_unsupported') {
    out.kind = 'byok';
    return out;
  }
  if (cap.inherit) {
    out.kind = 'inherited';
    out.from = cap.inheritedFrom;
    return out;
  }
  out.kind = 'readonly';
  return out;
}

// (provider, model) 是否被允许（lib/modelAccess.ts pairAllowed 1:1）：
// pairs 空 = 无限制（兼容旧控制器 / 未配授予）；否则必须**成对**存在
//（provider 与 model 不能各取各的）
export function maPairAllowed(pairs: ModelAccessPair[], provider: string, model: string): boolean {
  if (pairs.length === 0) {
    return true;
  }
  for (const p of pairs) {
    if (p.provider === provider && p.model === model) {
      return true;
    }
  }
  return false;
}

// fail-closed：locked === true → 整个弹窗只读（lib/modelAccess.ts lockedAll 1:1）
export function maLockedAll(payload: MaWorkerPayload | null): boolean {
  return payload !== null && payload.locked;
}

function parseSurfaceCap(raw: Object | undefined): MaSurfaceCap | null {
  const o: Record<string, Object> | null = raw === undefined ? null : objOf(raw);
  if (o === null || typeof o['canEdit'] !== 'boolean') {
    return null;
  }
  const cap: MaSurfaceCap = new MaSurfaceCap();
  cap.canEdit = o['canEdit'] as boolean;
  cap.inherit = o['inherit'] === true;
  cap.inheritedFrom = strVal(o['inheritedFrom'], '');
  cap.status = strVal(o['status'], '');
  return cap;
}

function parseSurfaceEntries(raw: Object | undefined): ModelAccessPair[] {
  const arr: Object[] | null = arrVal(raw);
  if (arr === null) {
    return [];
  }
  const out: ModelAccessPair[] = [];
  for (const it of arr) {
    if (isCompletePair(it)) {
      const o: Record<string, Object> = objOf(it) as Record<string, Object>;
      const p: ModelAccessPair = new ModelAccessPair();
      p.provider = o['provider'] as string;
      p.model = o['model'] as string;
      out.push(p);
    }
  }
  return out;
}

// 纯函数自测留痕（node 跑 22 断言全过）：maSurfaceBadge 五态/判定序、maPairAllowed 成对/无限制、
// maLockedAll fail-closed、parseWorkerAccess 完整/空/非法 cap/不完整对/非布尔 locked
// fetchModelAccess 返回的原始 record → 解析视图（null = 无授权信息，
// 调用方按「无限制 / 现状行为」处理，与插件 fetchModelAccess 404 降级同口径）
export function parseWorkerAccess(access: Record<string, Object> | null): MaWorkerPayload | null {
  if (access === null) {
    return null;
  }
  const out: MaWorkerPayload = new MaWorkerPayload();
  const caps: Record<string, Object> | null = objOf(access['capabilities']);
  if (caps !== null) {
    out.main = parseSurfaceCap(caps['main']);
    out.spawn = parseSurfaceCap(caps['spawn']);
    const cli: Record<string, Object> | null = objOf(caps['codingCli']);
    if (cli !== null) {
      for (const key of Object.keys(cli)) {
        const cap: MaSurfaceCap | null = parseSurfaceCap(cli[key]);
        if (cap !== null) {
          out.cliCaps.set(key, cap);
        }
      }
    }
  }
  const surfaces: Record<string, Object> | null = objOf(access['surfaces']);
  if (surfaces !== null) {
    const main: Record<string, Object> | null = objOf(surfaces['main']);
    if (main !== null) {
      out.mainPairs = parseSurfaceEntries(main['entries']);
    }
    const spawn: Record<string, Object> | null = objOf(surfaces['spawn']);
    if (spawn !== null) {
      out.spawnPairs = parseSurfaceEntries(spawn['entries']);
    }
    const cliSurf: Record<string, Object> | null = objOf(surfaces['codingCli']);
    if (cliSurf !== null) {
      for (const key of Object.keys(cliSurf)) {
        const one: Record<string, Object> | null = objOf(cliSurf[key]);
        if (one !== null) {
          out.cliPairs.set(key, parseSurfaceEntries(one['entries']));
        }
      }
    }
  }
  out.locked = access['locked'] === true;
  out.catalogUnavailable = access['catalogUnavailable'] === true;
  return out;
}

// ---------- 纯函数（modelAccess.ts 移植） ----------

// 成对校验：provider/model 都是非空字符串
export function isCompletePair(p: Object): boolean {
  const o: Record<string, Object> | null = objOf(p);
  if (o === null) {
    return false;
  }
  return typeof o['provider'] === 'string' && (o['provider'] as string).trim().length > 0 &&
    typeof o['model'] === 'string' && (o['model'] as string).trim().length > 0;
}

// 只留完整对（不完整行在 UI 被门住，这里是二道防线，静默丢弃）
export function cleanPairs(entries: ModelAccessPair[]): ModelAccessPair[] {
  const out: ModelAccessPair[] = [];
  for (const e of entries) {
    if (e.provider.trim().length > 0 && e.model.trim().length > 0) {
      out.push(e);
    }
  }
  return out;
}

// 不完整对计数（UI 行内红字 + 保存门）
export function incompletePairCount(entries: ModelAccessPair[]): number {
  let n: number = 0;
  for (const e of entries) {
    if (e.provider.trim().length === 0 || e.model.trim().length === 0) {
      n++;
    }
  }
  return n;
}

// 一个 scope → wire 载荷（语义见文件头；无有效内容 → null）
export function serializeScope(scope: MaScope): Record<string, Object> | null {
  const out: Record<string, Object> = {};
  const role: string = scope.role.trim();
  if (role.length > 0) {
    out['role'] = role;
  }
  const table: string = scope.table.trim();
  if (table.length > 0) {
    out['table'] = table;
  }
  const me: ModelAccessPair[] = cleanPairs(scope.mainEntries);
  if (me.length > 0) {
    const main: Record<string, Object> = {};
    main['entries'] = me;
    out['main'] = main;
  }
  const sp: Record<string, Object> = {};
  if (scope.spawnInherit) {
    sp['inherit'] = true;
  } else {
    const es: ModelAccessPair[] = cleanPairs(scope.spawnEntries);
    if (es.length > 0) {
      sp['entries'] = es;
    }
  }
  if (Object.keys(sp).length > 0) {
    out['spawn'] = sp;
  }
  // CRD 契约：codingCli 是数组，不是 map
  const cliOut: Record<string, Object>[] = [];
  for (const cli of scope.clis) {
    const key: string = cli.cli.trim();
    if (key.length === 0) {
      continue;
    }
    const one: Record<string, Object> = {};
    one['cli'] = key;
    if (cli.inherit) {
      one['inherit'] = true;
    } else {
      const ces: ModelAccessPair[] = cleanPairs(cli.entries);
      if (ces.length > 0) {
        one['entries'] = ces;
      }
    }
    if (Object.keys(one).length > 1) {
      cliOut.push(one);
    }
  }
  if (cliOut.length > 0) {
    out['codingCli'] = cliOut;
  }
  return Object.keys(out).length > 0 ? out : null;
}

// 编辑器值 → wire 载荷。null = 清除（字段移除 → fail-closed 全锁）
export function buildModelAccessPayload(scopes: MaScope[]): Record<string, Object> | null {
  const out: Record<string, Object>[] = [];
  for (const s of scopes) {
    const w: Record<string, Object> | null = serializeScope(s);
    if (w !== null) {
      out.push(w);
    }
  }
  if (out.length === 0) {
    return null;
  }
  const res: Record<string, Object> = {};
  res['scopes'] = out;
  return res;
}

// 所有 surface 均显式 canEdit=false → 整体只读（保存禁用）
export function allSurfacesLocked(caps: MaCaps | null): boolean {
  if (caps === null) {
    return false;
  }
  if (!caps.hasMain || caps.mainCanEdit !== false) {
    return false;
  }
  if (!caps.hasSpawn || caps.spawnCanEdit !== false) {
    return false;
  }
  if (caps.cliCanEdit.length > 0) {
    for (const c of caps.cliCanEdit) {
      if (c !== false) {
        return false;
      }
    }
  }
  return true;
}

// ---------- 读取解析（CR 形状宽容；codingCli 数组 → map 读归一） ----------

function parsePairs(raw: Object | undefined): ModelAccessPair[] {
  const arr: Object[] | null = arrVal(raw);
  if (arr === null) {
    return [];
  }
  const out: ModelAccessPair[] = [];
  for (const it of arr) {
    if (isCompletePair(it)) {
      const o: Record<string, Object> = objOf(it) as Record<string, Object>;
      const p: ModelAccessPair = new ModelAccessPair();
      p.uid = nextMaUid();
      p.provider = o['provider'] as string;
      p.model = o['model'] as string;
      out.push(p);
    }
  }
  return out;
}

// CR 里的 codingCli 是数组；编辑器内部用对象列表（读归一，写回转回数组）
function normalizeScope(s: Record<string, Object>): MaScope {
  const sc: MaScope = new MaScope();
  sc.uid = nextMaUid();
  sc.role = strVal(s['role'], '');
  sc.table = strVal(s['table'], '');
  const main: Record<string, Object> | null = objOf(s['main']);
  sc.mainEntries = main === null ? [] : parsePairs(main['entries']);
  const spawn: Record<string, Object> | null = objOf(s['spawn']);
  if (spawn !== null) {
    sc.spawnEntries = parsePairs(spawn['entries']);
    sc.spawnInherit = spawn['inherit'] === true;
  }
  const cliArr: Object[] | null = arrVal(s['codingCli']);
  if (cliArr !== null) {
    for (const it of cliArr) {
      const o: Record<string, Object> | null = objOf(it);
      if (o === null) {
        continue;
      }
      const id: string = strVal(o['cli'], '');
      if (id.length === 0) {
        continue;
      }
      const cli: MaCliAccess = new MaCliAccess();
      cli.uid = nextMaUid();
      cli.cli = id;
      cli.entries = parsePairs(o['entries']);
      cli.inherit = o['inherit'] === true;
      sc.clis.push(cli);
    }
  }
  return sc;
}

function extractModelAccess(cr: Record<string, Object>): MaScope[] {
  const holder: Record<string, Object> | null = objOf(cr['spec']) ?? cr;
  const ma: Record<string, Object> | null = objOf(holder['modelAccess']);
  if (ma === null) {
    return [];
  }
  const scopes: Object[] | null = arrVal(ma['scopes']);
  if (scopes === null) {
    return [];
  }
  const out: MaScope[] = [];
  for (const it of scopes) {
    const o: Record<string, Object> | null = objOf(it);
    if (o !== null) {
      out.push(normalizeScope(o));
    }
  }
  return out;
}

function capabilityOf(rec: Record<string, Object>): boolean {
  return typeof rec['canEdit'] === 'boolean';
}

function extractCapabilities(cr: Record<string, Object>): MaCaps | null {
  const spec: Record<string, Object> | null = objOf(cr['spec']);
  const holder: Record<string, Object> | null =
    (spec !== null ? objOf(spec['modelAccess']) : null) ?? objOf(cr['modelAccess']);
  if (holder === null) {
    return null;
  }
  const caps: Record<string, Object> | null = objOf(holder['capabilities']);
  if (caps === null) {
    return null;
  }
  const out: MaCaps = new MaCaps();
  const m: Record<string, Object> | null = objOf(caps['main']);
  if (m !== null && capabilityOf(m)) {
    out.hasMain = true;
    out.mainCanEdit = m['canEdit'] as boolean;
  }
  const sp: Record<string, Object> | null = objOf(caps['spawn']);
  if (sp !== null && capabilityOf(sp)) {
    out.hasSpawn = true;
    out.spawnCanEdit = sp['canEdit'] as boolean;
  }
  const cli: Record<string, Object> | null = objOf(caps['codingCli']);
  if (cli !== null) {
    for (const k of Object.keys(cli)) {
      const c: Record<string, Object> | null = objOf(cli[k]);
      if (c !== null && capabilityOf(c)) {
        out.cliCanEdit.push(c['canEdit'] as boolean);
      }
    }
  }
  return out.hasMain || out.hasSpawn || out.cliCanEdit.length > 0 ? out : null;
}

function cloneRecord(o: Record<string, Object>, excludeKey: string): Record<string, Object> {
  const out: Record<string, Object> = {};
  for (const k of Object.keys(o)) {
    if (k !== excludeKey) {
      out[k] = o[k];
    }
  }
  return out;
}

// 控制器带 handler 但 ModelAccessTable CRD 未装：kubectl 式 500
function missingModelAccessCRD(status: number, detail: string): boolean {
  if (status !== 500) {
    return false;
  }
  const low: string = detail.toLowerCase();
  return low.indexOf('no matches for kind') >= 0 && low.indexOf('modelaccesstable') >= 0;
}

function bodyText(resp: http.HttpResponse): string {
  const r: Object = resp.result;
  return typeof r === 'string' ? (r as string) : '';
}

// ---------- 端点族 ----------

// 读人员的模型授权：GET /humans/{name} + ?resolve=1（resolve 失败 → caps null 降级，
// 主读错误照抛）
export async function getHumanModelAccess(conn: AtConnection, name: string): Promise<MaView> {
  const path: string = `${AT_CTRL}/humans/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const cr: Record<string, Object> = jsonOf(resp);
  if (objOf(cr) === null) {
    throw new AtRequestError(t($r('app.string.at_human_cr_read_invalid')));
  }
  let caps: MaCaps | null = null;
  try {
    const resp2: http.HttpResponse =
      await doAtRequest(`${path}?resolve=1`, http.RequestMethod.GET, null, conn);
    if (okOf(resp2)) {
      caps = extractCapabilities(jsonOf(resp2));
    }
  } catch (e) {
    // resolve=1 不支持或瞬断 → 「无生效值授权」降级（编辑面照常可用）
  }
  const view: MaView = new MaView();
  view.cr = cr;
  view.scopes = extractModelAccess(cr);
  view.caps = caps;
  view.allLocked = allSurfacesLocked(caps);
  return view;
}

// 保存 spec.modelAccess（读-改-写，任务书强约束：只动 modelAccess 一个字段，
// 其余字段原样带回）；完整 CR 形状（有 spec 键）PUT 整体 CR，flat 形状
// PUT spec-direct body；PUT 404/405 → PATCH merge-patch（null 移除字段）。
// 返回实际使用的 method。
export async function saveHumanModelAccess(conn: AtConnection, name: string,
  payload: Record<string, Object> | null): Promise<string> {
  const path: string = `${AT_CTRL}/humans/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const cr: Record<string, Object> = jsonOf(resp);
  if (objOf(cr) === null) {
    throw new AtRequestError(t($r('app.string.at_human_cr_read_invalid')));
  }
  const spec: Record<string, Object> | null = objOf(cr['spec']);
  let body: Record<string, Object>;
  if (spec !== null) {
    // 完整 CR 形状：整体 CR PUT（只替换/移除 modelAccess）
    body = cloneRecord(cr, 'spec');
    const nextSpec: Record<string, Object> = cloneRecord(spec, 'modelAccess');
    if (payload !== null) {
      nextSpec['modelAccess'] = payload;
    }
    body['spec'] = nextSpec;
  } else {
    // flat 形状：spec-direct body（省略键 = 不变，merge 语义）
    body = cloneRecord(cr, 'modelAccess');
    if (payload !== null) {
      body['modelAccess'] = payload;
    }
  }
  const put: http.HttpResponse = await doAtRequest(path, http.RequestMethod.PUT,
    JSON.stringify(body), conn);
  if (okOf(put)) {
    return 'PUT';
  }
  if (put.responseCode !== 404 && put.responseCode !== 405) {
    throw new AtRequestError(`HTTP ${put.responseCode}`);
  }
  // 旧控制器无 PUT /humans → PATCH merge-patch 兜底（只发 modelAccess，
  // 值为 null 时 JSON 出 null = merge-patch 移除字段语义）
  const patch: Record<string, Object | null> = {};
  const ma: Object | null = payload;
  if (spec !== null) {
    const specPatch: Record<string, Object | null> = {};
    specPatch['modelAccess'] = ma;
    patch['spec'] = specPatch;
  } else {
    patch['modelAccess'] = ma;
  }
  const p: http.HttpResponse = await doAtRequest(path, http.RequestMethod.PATCH,
    JSON.stringify(patch), conn);
  if (!okOf(p)) {
    throw new AtRequestError(`HTTP ${p.responseCode}`);
  }
  return 'PATCH';
}

// 共享表清单（404 / CRD 未装的 500 → supported=false，隐藏表选择器）
export async function listModelAccessTables(conn: AtConnection): Promise<MaTables> {
  const resp: http.HttpResponse =
    await doAtRequest(`${AT_CTRL}/model-access-tables`, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    const detail: string = bodyText(resp);
    if (resp.responseCode === 404 || missingModelAccessCRD(resp.responseCode, detail)) {
      return new MaTables();
    }
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const body: Record<string, Object> = jsonOf(resp);
  let list: Object[] | null = null;
  if (Array.isArray(body)) {
    list = body as Object[];
  } else {
    list = arrVal(body['items']) ?? arrVal(body['tables']) ?? arrVal(body['names']);
  }
  const out: MaTables = new MaTables();
  out.supported = true;
  if (list !== null) {
    for (const it of list) {
      let nm: string = '';
      if (typeof it === 'string') {
        nm = it as string;
      } else {
        const o: Record<string, Object> | null = objOf(it);
        if (o !== null) {
          const meta: Record<string, Object> | null = objOf(o['metadata']);
          nm = strVal(meta !== null ? meta['name'] : undefined, '') ;
          if (nm.length === 0) {
            nm = strVal(o['name'], '');
          }
        }
      }
      nm = nm.trim();
      if (nm.length > 0 && out.tables.indexOf(nm) === -1) {
        out.tables.push(nm);
      }
    }
  }
  return out;
}

// worker 级授权只读视图：404（旧版 controller 无此端点）或形状非法 →
// {access:null, unsupported:true} 降级（不抛；调用方按「无授权信息」处理）
export async function fetchModelAccess(conn: AtConnection, worker: string): Promise<MaWorkerView> {
  const path: string = `${AT_CTRL}/model-access?worker=${encodeURIComponent(worker)}`;
  const out: MaWorkerView = new MaWorkerView();
  try {
    const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
    if (!okOf(resp)) {
      if (resp.responseCode === 404) {
        out.unsupported = true;
        return out;
      }
      throw new AtRequestError(`HTTP ${resp.responseCode}`);
    }
    const body: Object = resp.result;
    if (typeof body === 'string') {
      const parsed: Object = JSON.parse(body);
      if (objOf(parsed) !== null) {
        out.access = parsed as Record<string, Object>;
      }
      out.unsupported = out.access === null;
      return out;
    }
    out.unsupported = true;
    return out;
  } catch (e) {
    throw e instanceof Error ? e : new Error(String(e));
  }
}
