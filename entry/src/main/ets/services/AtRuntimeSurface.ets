/*
 * AtRuntimeSurface.ets —— 成员配置 / 运行时 surface 数据层（#1493 验证契约）。
 * 参照源（只读）：Web api/domains/memberConfig.ts（211L：端点族 + 错误契约）、
 * Web lib/surfaceForm.ts（resolvePath/setNested/deepEqual/normalizeSurface 等纯函数）、
 * Web lib/memberConfigErrors.ts（加载/写入错误分型）。
 *
 * 端点（全部挂 /api/ 下——注意**不带 /v1**，与 WorkerRc.ets 的
 * RC_CTRL='/api/v1' 不同源）：
 *   GET  /runtimes/{runtime}/surface          surface 声明（仅认证）
 *   GET  /members/{name}/config               当前配置（rev = 磁盘 sha256 hex，乐观锁 token）
 *   PUT  /members/{name}/config?if-rev=<rev>  写入（body {patch}，必须嵌套对象；
 *                                             扁平点号键 → 422 unknown_field）
 *   POST /members/{name}/config/rollback?rev=<64hex>  回滚
 *
 * 非 2xx 错误 body（全部 → AtSurfaceError{status, code, detail}）：
 *   409 {error:"stale_rev", current, expected}        乐观锁冲突
 *   409 {error:"runtime_unknown", runtime, supported}
 *   422 {error:"unknown_field", fields}
 *   422 {error:"no_writable_keys", unsupported}
 *   422 {error:"invalid_value", key, detail}
 *   403/404/502 → 纯文本 body
 *
 * surface 端点 404/405 = 该运行时未提供配置面 → 调用方按 isGoneErr 分型
 * （隐藏配置卡，不报错）；网络层错误（AtRequestError）不属 gone，走错误态重试。
 */

import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf } from './ConnectionService';
import { AtConnection } from './ConnectionStore';
import { objOf, arrVal, strVal } from './JsonUtil';

// 端点前缀（Web memberConfig.ts：/controller/api/，不带 /v1）
const SURFACE_CTRL: string = '/api';

// ---------- 模型 ----------

// 单个字段声明（type 归一后成员：string|number|boolean|secret|array|record|object；
// 旧别名 int/float/bool/string-list/enum 由 normalizeSurface 归一）
export class SurfaceField {
  key: string = '';
  label: string = '';
  type: string = 'string';
  hasDefault: boolean = false;
  defaultValue: Object | null = null;
  unit: string = '';
  applies: string = 'hot';    // hot | next-turn | restart
  cls: string = '';           // selection | definition | policy
  sensitive: boolean = false;
  group: string = '';
  enumValues: string[] = [];
}

export class SurfaceFace {
  id: string = '';
  label: string = '';
  fields: SurfaceField[] = [];
}

export class RuntimeSurface {
  runtime: string = '';
  runtimeVersion: string = '';
  surfaceVersion: string = '';
  faces: SurfaceFace[] = [];
}

// 当前配置（rev = 磁盘 sha256 hex，乐观锁 token）
export class ConfigState {
  runtime: string = '';
  rev: string = '';
  // 嵌套文档；sensitive 已脱敏为 "***" 或原样 ref
  values: Record<string, Object> = {};
  applied: string = 'applied';   // applied | pending
  pendingRestart: string[] = [];
  inactive: string[] = [];
}

// 写/回滚 200 body 中「运行时不接受回写的键（含原因）」条目
export class SurfaceUnsupported {
  key: string = '';
  reason: string = '';
}

export class ConfigWriteResult {
  runtime: string = '';
  // 写入后的新 rev（下次写的乐观锁 token）
  rev: string = '';
  applied: string = 'applied';
  pendingRestart: string[] = [];
  unsupported: SurfaceUnsupported[] = [];
  snapshot: Object | null = null;
}

// 域统一错误：code = body.error；detail = 完整 body（JSON 或纯文本）
export class AtSurfaceError extends Error {
  status: number = 0;
  code: string = '';
  detail: string = '';

  constructor(status: number, message: string, code: string, detail: string) {
    super(message);
    this.name = 'AtSurfaceError';
    this.status = status;
    this.code = code;
    this.detail = detail;
  }
}

// ---------- JSON 宽容解析（缺省/错型一律取缺省值，不抛） ----------

function parseField(o: Record<string, Object>): SurfaceField {
  const f: SurfaceField = new SurfaceField();
  f.key = strVal(o['key'], '');
  f.label = strVal(o['label'], '');
  f.type = strVal(o['type'], 'string');
  const dv: Object | undefined = o['default'];
  f.hasDefault = dv !== undefined;
  f.defaultValue = dv === undefined ? null : dv;
  f.unit = strVal(o['unit'], '');
  f.applies = strVal(o['applies'], 'hot');
  f.cls = strVal(o['class'], '');
  f.sensitive = o['sensitive'] === true;
  f.group = strVal(o['group'], '');
  const enumRaw: Object | undefined = o['enum'];
  const enumArr: Object[] | null = arrVal(enumRaw);
  if (enumArr !== null) {
    for (const v of enumArr) {
      f.enumValues.push(String(v));
    }
  }
  return f;
}

function parseSurface(o: Record<string, Object>): RuntimeSurface {
  const s: RuntimeSurface = new RuntimeSurface();
  s.runtime = strVal(o['runtime'], '');
  s.runtimeVersion = strVal(o['runtimeVersion'], '');
  s.surfaceVersion = strVal(o['surfaceVersion'], '');
  const facesRaw: Object[] | null = arrVal(o['faces']);
  if (facesRaw !== null) {
    for (const fr of facesRaw) {
      const fo: Record<string, Object> | null = objOf(fr);
      if (fo === null) {
        continue;
      }
      const face: SurfaceFace = new SurfaceFace();
      face.id = strVal(fo['id'], '');
      face.label = strVal(fo['label'], '');
      const fieldsRaw: Object[] | null = arrVal(fo['fields']);
      if (fieldsRaw !== null) {
        for (const fld of fieldsRaw) {
          const fo2: Record<string, Object> | null = objOf(fld);
          if (fo2 !== null) {
            face.fields.push(parseField(fo2));
          }
        }
      }
      s.faces.push(face);
    }
  }
  return s;
}

function parseConfig(o: Record<string, Object>): ConfigState {
  const c: ConfigState = new ConfigState();
  c.runtime = strVal(o['runtime'], '');
  c.rev = strVal(o['rev'], '');
  const values: Record<string, Object> | null = objOf(o['values']);
  if (values !== null) {
    c.values = values;
  }
  c.applied = strVal(o['applied'], 'applied');
  const pr: Object[] | null = arrVal(o['pendingRestart']);
  if (pr !== null) {
    for (const v of pr) {
      c.pendingRestart.push(String(v));
    }
  }
  const inact: Object[] | null = arrVal(o['inactive']);
  if (inact !== null) {
    for (const v of inact) {
      c.inactive.push(String(v));
    }
  }
  return c;
}

function parseWriteResult(o: Record<string, Object>): ConfigWriteResult {
  const r: ConfigWriteResult = new ConfigWriteResult();
  r.runtime = strVal(o['runtime'], '');
  r.rev = strVal(o['rev'], '');
  r.applied = strVal(o['applied'], 'applied');
  const pr: Object[] | null = arrVal(o['pendingRestart']);
  if (pr !== null) {
    for (const v of pr) {
      r.pendingRestart.push(String(v));
    }
  }
  const unsupRaw: Object[] | null = arrVal(o['unsupported']);
  if (unsupRaw !== null) {
    for (const u of unsupRaw) {
      const uo: Record<string, Object> | null = objOf(u);
      if (uo === null) {
        continue;
      }
      const item: SurfaceUnsupported = new SurfaceUnsupported();
      item.key = strVal(uo['key'], '');
      item.reason = strVal(uo['reason'], '');
      r.unsupported.push(item);
    }
  }
  const snap: Object | undefined = o['snapshot'];
  r.snapshot = snap === undefined ? null : snap;
  return r;
}

// ---------- 错误分型 ----------

// 非 2xx body → AtSurfaceError（{error,...} JSON / 纯文本两种形状都解析）
function surfaceErrorOf(resp: http.HttpResponse): AtSurfaceError {
  const status: number = resp.responseCode;
  let detail: string = '';
  if (typeof resp.result === 'string') {
    detail = (resp.result as string).trim();
  }
  let code: string = '';
  if (detail.length > 0) {
    try {
      const body: Object = JSON.parse(detail);
      const rec: Record<string, Object> | null = objOf(body);
      if (rec !== null) {
        code = strVal(rec['error'], '');
      }
    } catch (e) {
      // 非 JSON 纯文本 body → code 留空
    }
  }
  const msg: string = code.length > 0
    ? `HTTP ${status}: ${code}`
    : (detail.length > 0 ? `HTTP ${status}: ${detail}` : `HTTP ${status}`);
  return new AtSurfaceError(status, msg, code, detail);
}

// 404/405 = 端点不存在（旧控制器 / 该 Worker 无配置）——UI 按「隐藏/空态」处理
export function isGoneErr(e: Error): boolean {
  if (e instanceof AtSurfaceError) {
    const st: number = (e as AtSurfaceError).status;
    return st === 404 || st === 405;
  }
  return false;
}

// AtSurfaceError 的 code（非本域错误 → ''）
export function surfaceErrCode(e: Error): string {
  return e instanceof AtSurfaceError ? (e as AtSurfaceError).code : '';
}

// AtSurfaceError 的 status（非本域错误 → 0）
export function surfaceErrStatus(e: Error): number {
  return e instanceof AtSurfaceError ? (e as AtSurfaceError).status : 0;
}

// 409 runtime_unknown 的 supported 列表（非本错误 → []）
export function supportedRuntimeList(e: Error): string[] {
  if (!(e instanceof AtSurfaceError) || (e as AtSurfaceError).code !== 'runtime_unknown') {
    return [];
  }
  const detail: string = (e as AtSurfaceError).detail;
  if (detail.length === 0) {
    return [];
  }
  try {
    const body: Record<string, Object> | null = objOf(JSON.parse(detail));
    if (body === null) {
      return [];
    }
    const arr: Object[] | null = arrVal(body['supported']);
    if (arr === null) {
      return [];
    }
    const out: string[] = [];
    for (const v of arr) {
      out.push(String(v));
    }
    return out;
  } catch (err) {
    return [];
  }
}

// ---------- 端点族 ----------

// surface 声明（返回前套 normalizeSurface 归一旧 type 别名）
export async function fetchRuntimeSurface(conn: AtConnection, runtime: string): Promise<RuntimeSurface> {
  const path: string = `${SURFACE_CTRL}/runtimes/${encodeURIComponent(runtime)}/surface`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw surfaceErrorOf(resp);
  }
  return normalizeSurface(parseSurface(jsonOf(resp)));
}

// 当前配置
export async function fetchMemberConfig(conn: AtConnection, name: string): Promise<ConfigState> {
  const path: string = `${SURFACE_CTRL}/members/${encodeURIComponent(name)}/config`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw surfaceErrorOf(resp);
  }
  return parseConfig(jsonOf(resp));
}

// 写入（body {patch} 必须嵌套对象；patch 值可为 null = merge-patch 删字段；
// rev 为空时省略 ?if-rev）
export async function putMemberConfig(conn: AtConnection, name: string,
  patch: Record<string, Object | null>, ifRev: string | null): Promise<ConfigWriteResult> {
  const q: string = ifRev !== null && ifRev.length > 0 ? `?if-rev=${encodeURIComponent(ifRev)}` : '';
  const path: string = `${SURFACE_CTRL}/members/${encodeURIComponent(name)}/config${q}`;
  const body: Record<string, Object> = {};
  body['patch'] = patch;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.PUT, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    throw surfaceErrorOf(resp);
  }
  return parseWriteResult(jsonOf(resp));
}

// 回滚
export async function rollbackMemberConfig(conn: AtConnection, name: string,
  rev: string): Promise<ConfigWriteResult> {
  const path: string =
    `${SURFACE_CTRL}/members/${encodeURIComponent(name)}/config/rollback?rev=${encodeURIComponent(rev)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.POST, null, conn);
  if (!okOf(resp)) {
    throw surfaceErrorOf(resp);
  }
  return parseWriteResult(jsonOf(resp));
}

// ---------- 纯函数（surfaceForm.ts 移植） ----------

// 点号键取嵌套文档值（段缺失 / 中途非对象 → null）
export function resolvePath(obj: Record<string, Object>, key: string): Object | null {
  let cur: Object = obj;
  const parts: string[] = key.split('.');
  for (let i = 0; i < parts.length; i++) {
    const part: string = parts[i];
    if (part.length === 0) {
      continue;
    }
    const rec: Record<string, Object> | null = objOf(cur);
    if (rec === null) {
      return null;
    }
    const next: Object | undefined = rec[part];
    if (next === undefined) {
      return null;
    }
    cur = next;
  }
  return cur;
}

// 深相等（原始值恒等；对象比键集 + 递归值；数组/对象类型不符 → 不等）
export function deepEqual(a: Object | null, b: Object | null): boolean {
  if (a === b) {
    return true;
  }
  if (a === null || b === null) {
    return false;
  }
  const ta: string = typeof a;
  const tb: string = typeof b;
  if (ta !== tb) {
    return false;
  }
  if (ta === 'object') {
    const aArr: boolean = Array.isArray(a);
    const bArr: boolean = Array.isArray(b);
    if (aArr !== bArr) {
      return false;
    }
    if (aArr) {
      const aA: Object[] = a as Object[];
      const bA: Object[] = b as Object[];
      if (aA.length !== bA.length) {
        return false;
      }
      for (let i = 0; i < aA.length; i++) {
        if (!deepEqual(aA[i], bA[i])) {
          return false;
        }
      }
      return true;
    }
    const aO: Record<string, Object> | null = objOf(a);
    const bO: Record<string, Object> | null = objOf(b);
    if (aO === null || bO === null) {
      return aO === bO;
    }
    const ka: string[] = Object.keys(aO);
    const kb: string[] = Object.keys(bO);
    if (ka.length !== kb.length) {
      return false;
    }
    for (const k of ka) {
      if (!deepEqual(aO[k], bO[k])) {
        return false;
      }
    }
    return true;
  }
  return (a as Object) === (b as Object);
}

// 点号键写入嵌套对象（中间段缺失或非对象时替换为空对象；
// value 可为 null = merge-patch 删字段语义，JSON.stringify 出 null）
export function setNested(target: Record<string, Object | null>, key: string, value: Object | null): void {
  const parts: string[] = key.split('.');
  let cur: Record<string, Object | null> = target;
  for (let i = 0; i < parts.length - 1; i++) {
    const p: string = parts[i];
    const next: Object | null = cur[p] ?? null;
    if (next === null || typeof next !== 'object' || Array.isArray(next)) {
      const fresh: Record<string, Object | null> = {};
      cur[p] = fresh;
      cur = fresh;
    } else {
      const rec: Record<string, Object> | null = objOf(next);
      if (rec === null) {
        const fresh2: Record<string, Object | null> = {};
        cur[p] = fresh2;
        cur = fresh2;
      } else {
        cur = rec;
      }
    }
  }
  if (parts.length > 0) {
    cur[parts[parts.length - 1]] = value;
  }
}

// 键中恰好等于 `*` 的段数（`a*b` 这类非纯通配段不计）
export function countStarSegments(key: string): number {
  let n: number = 0;
  const parts: string[] = key.split('.');
  for (let i = 0; i < parts.length; i++) {
    if (parts[i] === '*') {
      n++;
    }
  }
  return n;
}

// 单星模板 → values 中该通配段的对象键名列表（该段值是对象才计；
// 去重、保持键序；父路径缺失/中途非对象 → []）；双星与非通配模板 → []
export function expandEntries(template: string, values: Record<string, Object>): string[] {
  const parts: string[] = template.split('.');
  const starIdx: number = parts.indexOf('*');
  if (starIdx === -1 || countStarSegments(template) !== 1) {
    return [];
  }
  let cur: Object = values;
  for (let i = 0; i < starIdx; i++) {
    const rec: Record<string, Object> | null = objOf(cur);
    if (rec === null) {
      return [];
    }
    const next: Object | undefined = rec[parts[i]];
    if (next === undefined) {
      return [];
    }
    cur = next;
  }
  const rec2: Record<string, Object> | null = objOf(cur);
  if (rec2 === null) {
    return [];
  }
  const entries: string[] = [];
  for (const k of Object.keys(rec2)) {
    const v: Object = rec2[k];
    if (typeof v === 'object' && v !== null && !Array.isArray(v) && entries.indexOf(k) === -1) {
      entries.push(k);
    }
  }
  return entries;
}

// 模板在 values 下的全部 concrete 值（单星/双星通用；非星段中途缺失 → 空；
// 模板以 `*` 段结尾时标量值也收）——只读字段展示用
export function collectConcreteValues(template: string, values: Record<string, Object>): Object[] {
  const parts: string[] = template.split('.');
  const out: Object[] = [];
  const walk: (obj: Object | null, i: number) => void = (obj: Object | null, i: number): void => {
    if (i === parts.length) {
      if (obj !== null) {
        out.push(obj);
      }
      return;
    }
    if (obj === null || typeof obj !== 'object' || Array.isArray(obj)) {
      return;
    }
    const rec: Record<string, Object> | null = objOf(obj);
    if (rec === null) {
      return;
    }
    if (parts[i] === '*') {
      for (const k of Object.keys(rec)) {
        walk(rec[k], i + 1);
      }
    } else {
      walk(rec[parts[i]], i + 1);
    }
  };
  walk(values, 0);
  return out;
}

// 敏感字段是否应视为「未改」（永不进 patch）：草稿值为掩码 "***" 或空串。
// 非敏感字段恒 false（"" 是它们的合法清空值）
export function isSensitiveUnchanged(field: SurfaceField, draftValue: string): boolean {
  if (!field.sensitive) {
    return false;
  }
  return draftValue === '***' || draftValue === '';
}

// #1493 契约归一：旧 type 别名 → 真实契约成员（int|float→number、
// bool→boolean、string-list→array、enum→string 且保留 enum 属性）。幂等
export function normalizeSurface(surface: RuntimeSurface): RuntimeSurface {
  const norm: (t: string) => string = (t: string): string => {
    if (t === 'int' || t === 'float') {
      return 'number';
    }
    if (t === 'bool') {
      return 'boolean';
    }
    if (t === 'string-list') {
      return 'array';
    }
    if (t === 'enum') {
      return 'string';
    }
    return t;
  };
  for (const face of surface.faces) {
    for (const f of face.fields) {
      f.type = norm(f.type);
    }
  }
  return surface;
}
