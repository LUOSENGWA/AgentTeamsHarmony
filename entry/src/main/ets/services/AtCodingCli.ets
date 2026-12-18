/*
 * AtCodingCli.ets —— per-Worker Coding CLI 管理面（上游 AgentTeams 1.2.5
 * #1360「manage worker coding CLIs via container exec」；插件消费）。
 *
 * 数据面 = Controller catch-all 透传（/api/ 前缀，与审批/检查点同款通道）：
 *   GET  /workers/{name}/coding-cli              探测（map[cli_id]，惰性加载）
 *   GET|PUT /workers/{name}/coding-cli/{cli}/settings   读=服务端脱敏；
 *        写 = deep-merge，"***" 哨兵 = 保留现有密钥（哨兵无现有值 = 400）
 *   POST /workers/{name}/coding-cli/{cli}/install        {action, version?}
 *        → 202 {task_id}（409 = 该 CLI 已有任务进行中）
 *   GET  /workers/{name}/coding-cli/{cli}/install/{task_id}
 *        → {state: running|done|failed, exit_code?, stderr_tail?}
 *
 * 状态码语义（1.2.5 源码实读口径）：403 = 写拒绝（整面只读）；
 * 404 = 旧 Controller 无端点（整段隐藏）；502 = 容器不可达；
 * 503 = 部署模式不支持容器内管理（embedded 才可）。
 * 探测有容器 exec 成本 → 惰性（展开首拉 + 动作后重拉），无后台轮询。
 */

import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from './ConnectionService';
import { AtConnection } from './ConnectionStore';
import { strOf, objOf, arrVal } from './JsonUtil';
import { resolvedCtlToken } from './local/AtLocalCore';
import { scopeAdmin, scopeIdentityOf } from './team/teamScope';
import { AT_CTRL } from './team/teamTypes';
import { t } from './I18n';

const CLI_BASE: string = `${AT_CTRL}/workers`;

// CLI 固定序（插件 CODING_CLI_IDS 同款；未知 CLI 静默丢弃）
export const CODING_CLI_IDS: string[] = ['qwen-code', 'opencode', 'qoder'];

// settings 脱敏哨兵（写入 = 保留现有密钥）
export const SETTINGS_SENTINEL: string = '***';

export class CodingCliItem {
  cli: string = '';
  installed: boolean = false;
  version: string = '';
  authConfigured: boolean = false;
  error: string = '';
}

export class CodingCliTask {
  taskId: string = '';
  cli: string = '';
  action: string = '';
  version: string = '';
  state: string = '';      // running | done | failed
  exitCode: number = 0;
  hasExitCode: boolean = false;
  stderrTail: string = '';
}

function cliBasePath(worker: string, cli: string): string {
  return `${CLI_BASE}/${encodeURIComponent(worker)}/coding-cli/${encodeURIComponent(cli)}`;
}

export function codingCliLabel(cli: string): string {
  if (cli === 'qwen-code') {
    return 'Qwen Code';
  }
  if (cli === 'opencode') {
    return 'OpenCode';
  }
  if (cli === 'qoder') {
    return 'Qoder';
  }
  return cli;
}

// GET /workers/{name}/coding-cli → 固定序归一（响应 = map[cli_id]）
export async function listCodingCli(conn: AtConnection, worker: string): Promise<CodingCliItem[]> {
  const path: string = `${CLI_BASE}/${encodeURIComponent(worker)}/coding-cli`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const byId: Map<string, Record<string, Object>> = new Map();
  for (const key of Object.keys(data)) {
    const rec: Record<string, Object> | null = objOf(data[key]);
    if (rec !== null) {
      byId.set(key, rec);
    }
  }
  const out: CodingCliItem[] = [];
  for (const id of CODING_CLI_IDS) {
    const rec: Record<string, Object> | undefined = byId.get(id);
    const item: CodingCliItem = new CodingCliItem();
    item.cli = id;
    if (rec !== undefined) {
      item.installed = rec['installed'] === true;
      item.version = strOf(rec, 'version', '');
      const auth: Record<string, Object> | null = objOf(rec['auth']);
      item.authConfigured = auth !== null && auth['configured'] === true;
      item.error = strOf(rec, 'error', '');
    }
    out.push(item);
  }
  return out;
}

// GET .../{cli}/settings（服务端脱敏：敏感值 = {redacted:true, has_value}）
export async function getCliSettings(conn: AtConnection, worker: string, cli: string):
  Promise<Record<string, Object>> {
  const path: string = `${cliBasePath(worker, cli)}/settings`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  // 响应 = wrapper {cli, path, exists, settings}；防御式 unwrap 取 settings 本体（无键/非对象 → 空树）
  const body: Record<string, Object> = jsonOf(resp);
  const inner: Record<string, Object> | null = objOf(body['settings']);
  if (inner !== null) {
    return inner;
  }
  const empty: Record<string, Object> = {};
  return empty;
}

// 非 2xx 错误文本：`HTTP {status}`；响应体为 JSON 且带非空 message/detail
// 时附 `: {detail}`（#1514：服务端错误体 {"message":"<code>: <detail>"}，
// 插件传输层 `HTTP {status}: {message}` 同口径——grant code 分类依赖此前缀）
function atErrorDetailText(status: number, resp: http.HttpResponse): string {
  const result: Object = resp.result;
  if (typeof result === 'string' && result.length > 0) {
    try {
      const rec: Record<string, Object> = JSON.parse(result) as Record<string, Object>;
      let d: string = strOf(rec, 'message', '');
      if (d.length === 0) {
        d = strOf(rec, 'detail', '');
      }
      if (d.length > 0) {
        return `HTTP ${status}: ${d}`;
      }
    } catch (e) {
      // 非 JSON 体：只报状态码
    }
  }
  return `HTTP ${status}`;
}

// PUT .../{cli}/settings（deep-merge；"***" 哨兵保留现有密钥）
export async function putCliSettings(conn: AtConnection, worker: string, cli: string,
  patch: Record<string, Object>): Promise<void> {
  const path: string = `${cliBasePath(worker, cli)}/settings`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.PUT, JSON.stringify(patch), conn);
  if (!okOf(resp)) {
    throw new AtRequestError(atErrorDetailText(resp.responseCode, resp));
  }
}

// POST .../{cli}/install → task_id（version 空 = latest）
export async function startCodingCliInstall(conn: AtConnection, worker: string, cli: string,
  action: string, version: string): Promise<string> {
  const path: string = `${cliBasePath(worker, cli)}/install`;
  const body: Record<string, Object> = { 'action': action };
  if (version.length > 0) {
    body['version'] = version;
  }
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.POST, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  return strOf(data, 'task_id', '');
}

// GET .../{cli}/install/{task_id} → 任务态（轮询 1.5s、5min 封顶在 UI 侧）
export async function getCliInstallTask(conn: AtConnection, worker: string, cli: string,
  taskId: string): Promise<CodingCliTask> {
  const path: string = `${cliBasePath(worker, cli)}/install/${encodeURIComponent(taskId)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: CodingCliTask = new CodingCliTask();
  out.taskId = strOf(data, 'task_id', '');
  out.cli = strOf(data, 'cli', '');
  out.action = strOf(data, 'action', '');
  out.version = strOf(data, 'version', '');
  out.state = strOf(data, 'state', 'running');
  const ec: Object = data['exit_code'];
  if (typeof ec === 'number') {
    out.exitCode = ec as number;
    out.hasExitCode = true;
  }
  out.stderrTail = strOf(data, 'stderr_tail', '');
  return out;
}

// settings 值层判断（任意嵌套 JSON；值 = string/number/boolean/null/对象/数组）
export function isRedactedValue(v: Object): boolean {
  const rec: Record<string, Object> | null = objOf(v);
  return rec !== null && rec['redacted'] === true;
}

export function redactedHasValue(v: Object): boolean {
  const rec: Record<string, Object> | null = objOf(v);
  return rec !== null && rec['has_value'] === true;
}

// 模型名（settings.model = 字符串 或 {name: 字符串}）
export function settingsModelName(settings: Record<string, Object>): string {
  const model: Object = settings['model'];
  if (typeof model === 'string') {
    return model as string;
  }
  const modelRec: Record<string, Object> | null = objOf(model);
  if (modelRec !== null && !isRedactedValue(modelRec)) {
    return strOf(modelRec, 'name', '');
  }
  return '';
}

export class RedactedField {
  path: string[] = [];
  hasValue: boolean = false;
}

// 收集全部脱敏字段（路径 = 点分键序；密钥栏按路径回填/提交）
export function collectRedactedFields(obj: Record<string, Object>, path: string[]): RedactedField[] {
  const out: RedactedField[] = [];
  const keys: string[] = Object.keys(obj);
  for (const key of keys) {
    const next: string[] = [...path, key];
    const value: Object = obj[key];
    if (isRedactedValue(value)) {
      const f: RedactedField = new RedactedField();
      f.path = next;
      f.hasValue = redactedHasValue(value);
      out.push(f);
    } else if (objOf(value) !== null) {
      const sub: RedactedField[] = collectRedactedFields(objOf(value) as Record<string, Object>, next);
      for (const s of sub) {
        out.push(s);
      }
    }
  }
  return out;
}

// 按路径写值（中间层缺失/脱敏占位 → 补空对象；插件 assignPath 同款）。
// 穿过数组的路径（modelProviders.openai[i].field）——数组是合法容器，
// 保留；仅当中间节点缺失/非法时按下一键创建（数字索引→数组，其余→对象）。
// 原实现把 Array 当「非 object」腐蚀成 {}（路由卡编辑 → openai:{"0":{...}}
// 丢数组结构）。
export function assignSettingsPath(target: Record<string, Object>, path: string[], value: Object): void {
  let cursor: Object = target;
  for (let i: number = 0; i < path.length - 1; i++) {
    const key: string = path[i];
    const nextKey: string = path[i + 1];
    const child: Object = (cursor as Record<string, Object>)[key];
    const childIsArr: boolean = Array.isArray(child);
    const childRec: Record<string, Object> | null = childIsArr ? null : objOf(child);
    const isContainer: boolean = childIsArr || (childRec !== null && !isRedactedValue(child));
    if (!isContainer) {
      if (/^\d+$/.test(nextKey)) {
        const freshArr: Object[] = [];
        (cursor as Record<string, Object>)[key] = freshArr;
        cursor = freshArr;
      } else {
        const freshRec: Record<string, Object> = {};
        (cursor as Record<string, Object>)[key] = freshRec;
        cursor = freshRec;
      }
    } else {
      cursor = child;
    }
  }
  const lastKey: string = path[path.length - 1];
  if (Array.isArray(cursor)) {
    (cursor as Object[])[parseInt(lastKey, 10)] = value;
  } else {
    (cursor as Record<string, Object>)[lastKey] = value;
  }
}

// 剥离 patch 里「用户没填的可选字段空串」——base 该处非空=用户
// 主动清空（保留 ""=清除语义）；base 该处无值/空=seed/骨架预填的可选字段留空
// （不写空串，配置保持干净）。对象递归下钻，深度对齐 base。
// 数组在 diff 里是整节点替换（patch 里是全量新数组）→ 逐元素按对应
// base 元素剥离：骨架预填的空串叶子（id/name/baseUrl）无 base 值 → 丢；整条
// 全新且剥空 = 骨架噪音 → 从数组移除；base 有的字段主动清空（""）保留。
// 不递归会把空态路由条目 {id:"",name:"",baseUrl:""} 原样写盘（零脏字段）。
export function stripEmptyLeavesNotInBase(patch: Record<string, Object>, base: Record<string, Object>):
  Record<string, Object> {
  const out: Record<string, Object> = {};
  const keys: string[] = Object.keys(patch);
  for (const k of keys) {
    const v: Object = patch[k];
    if (typeof v === 'string' && v === '') {
      const bv: Object | null = getSettingsAtPath(base, [k]);
      if (typeof bv === 'string' && bv !== '') {
        out[k] = v;
      }
      continue;
    }
    if (Array.isArray(v) && (v as Object[]).length === 0) {
      // 与空串同语义：base 该处是非空数组 → 用户主动清空 → 保留 []；否则丢弃
      const bv: Object | null = getSettingsAtPath(base, [k]);
      if (Array.isArray(bv) && (bv as Object[]).length > 0) {
        out[k] = v;
      }
      continue;
    }
    if (Array.isArray(v)) {
      const arr: Object[] = v as Object[];
      const baseVal: Object | null = getSettingsAtPath(base, [k]);
      const baseArr: Object[] | null = Array.isArray(baseVal) ? baseVal as Object[] : null;
      const strippedArr: Object[] = [];
      for (let i: number = 0; i < arr.length; i++) {
        const el: Object = arr[i];
        const elRec: Record<string, Object> | null = objOf(el);
        if (elRec !== null) {
          const baseEl: Object | undefined = baseArr !== null && i < baseArr.length ? baseArr[i] : undefined;
          const baseElRec: Record<string, Object> | null = baseEl === undefined ? null : objOf(baseEl);
          const stripped: Record<string, Object> =
            stripEmptyLeavesNotInBase(elRec, baseElRec !== null ? baseElRec : {});
          if (baseElRec === null && Object.keys(stripped).length === 0) {
            continue;
          }
          strippedArr.push(stripped);
        } else {
          strippedArr.push(el);
        }
      }
      // 剥空成 [] 且 base 也无此数组 = 骨架噪音 → 连 key 一起丢（零脏字段）
      if (strippedArr.length === 0 && (baseArr === null || baseArr.length === 0)) {
        continue;
      }
      out[k] = strippedArr;
      continue;
    }
    const vRec: Record<string, Object> | null = objOf(v);
    if (vRec !== null) {
      const subBaseVal: Object | null = getSettingsAtPath(base, [k]);
      const subBase: Record<string, Object> | null = subBaseVal === null ? null : objOf(subBaseVal);
      const sub: Record<string, Object> =
        stripEmptyLeavesNotInBase(vRec, subBase !== null ? subBase : {});
      if (Object.keys(sub).length > 0) {
        out[k] = sub;
      }
    } else {
      out[k] = v;
    }
  }
  return out;
}

// 深合并（两侧皆普通对象 → 递归；否则补丁侧覆盖；插件 mergePatch 同款）
export function mergeSettingsPatch(target: Record<string, Object>, patch: Record<string, Object>): void {
  const keys: string[] = Object.keys(patch);
  for (const key of keys) {
    const value: Object = patch[key];
    const current: Record<string, Object> | null = objOf(target[key]);
    const valueRec: Record<string, Object> | null = objOf(value);
    if (current !== null && valueRec !== null && !isRedactedValue(value)) {
      mergeSettingsPatch(current, valueRec);
    } else {
      target[key] = value;
    }
  }
}

// 补丁里不允许带脱敏占位（真密钥走密钥栏；留空由哨兵保留）
export function hasRedactedPlaceholder(v: Object): boolean {
  if (isRedactedValue(v)) {
    return true;
  }
  if (Array.isArray(v)) {
    const arr: Object[] = v as Object[];
    for (const item of arr) {
      if (hasRedactedPlaceholder(item)) {
        return true;
      }
    }
    return false;
  }
  const rec: Record<string, Object> | null = objOf(v);
  if (rec !== null) {
    const keys: string[] = Object.keys(rec);
    for (const key of keys) {
      if (hasRedactedPlaceholder(rec[key])) {
        return true;
      }
    }
  }
  return false;
}

// 只读预览（脱敏占位 → 有值显 ***、无值显 null；插件 previewJson 同款；
// 手工递归序列化——arkts-no-nested-funcs 禁嵌套函数）
function previewNode(value: Object, indent: number): string {
  const pad: string = '  '.repeat(indent);
  const padIn: string = '  '.repeat(indent + 1);
  if (isRedactedValue(value)) {
    return redactedHasValue(value) ? JSON.stringify(SETTINGS_SENTINEL) : 'null';
  }
  if (Array.isArray(value)) {
    const arr: Object[] = value as Object[];
    if (arr.length === 0) {
      return '[]';
    }
    const items: string[] = [];
    for (const item of arr) {
      items.push(`${padIn}${previewNode(item, indent + 1)}`);
    }
    return `[\n${items.join(',\n')}\n${pad}]`;
  }
  const rec: Record<string, Object> | null = objOf(value);
  if (rec !== null) {
    const keys: string[] = Object.keys(rec);
    if (keys.length === 0) {
      return '{}';
    }
    const items: string[] = [];
    for (const key of keys) {
      items.push(`${padIn}${JSON.stringify(key)}: ${previewNode(rec[key], indent + 1)}`);
    }
    return `{\n${items.join(',\n')}\n${pad}}`;
  }
  return JSON.stringify(value);
}

export function previewSettingsJson(settings: Record<string, Object>): string {
  return previewNode(settings, 0);
}

// ---------- 检查更新（客户端直拨 npm registry） ----------
//
// Web 插件面 GET /agentteams-proxy/coding-cli/latest 的客户端等价实现：
// 不经 Controller 代理，直连 registry.npmjs.org/<pkg>/latest 取 JSON.version。
// 逐 CLI 失败降级为该 item.error（不拖累其他 CLI）；5min 模块级缓存 +
// in-flight 去重（AtNodeVersion 同款结构）。

const NPM_LATEST_TTL_MS: number = 5 * 60 * 1000;
const NPM_CONNECT_MS: number = 8000;
const NPM_READ_MS: number = 15000;

export class CodingCliLatestItem {
  cli: string = '';
  npmPackage: string = '';
  latest: string = '';
  error: string = '';
}

// 包名映射（插件 CODING_CLI_LATEST 同款；未知 CLI = 空串 → 直查必失败走 error）
function npmPackageOf(cli: string): string {
  if (cli === 'qwen-code') {
    return '@qwen-code/qwen-code';
  }
  if (cli === 'opencode') {
    return 'opencode-ai';
  }
  if (cli === 'qoder') {
    return '@qoder-ai/qodercli';
  }
  return '';
}

// 宽松版本号解析（Web compareVersions 同款）：取首个 - 段、再取首个 + 段
// 之前的核心，按 . 拆数字段；任一段非数字 → null（解析失败）
function parseVersionParts(v: string): number[] | null {
  const core: string = v.split('-')[0].split('+')[0];
  const out: number[] = [];
  for (const seg of core.split('.')) {
    const n: number = parseInt(seg, 10);
    if (isNaN(n)) {
      return null;
    }
    out.push(n);
  }
  return out;
}

/** 宽松版本号比较（Web L80-103 移植）：数字段逐位比较（缺段按 0）；
 * 同号时 prerelease（含 -）低于正式版；任一侧解析失败 = 0（未知不判）。 */
export function compareVersions(a: string, b: string): number {
  const pa: number[] | null = parseVersionParts(a);
  const pb: number[] | null = parseVersionParts(b);
  if (pa === null || pb === null) {
    return 0;
  }
  const len: number = Math.max(pa.length, pb.length);
  for (let i: number = 0; i < len; i++) {
    const x: number = i < pa.length ? pa[i] : 0;
    const y: number = i < pb.length ? pb[i] : 0;
    if (x !== y) {
      return x < y ? -1 : 1;
    }
  }
  const aPre: number = a.indexOf('-') >= 0 ? 1 : 0;
  const bPre: number = b.indexOf('-') >= 0 ? 1 : 0;
  return bPre - aPre;
}

// 单包 latest（15s 读超时；非 2xx / 无 version 字段 → throw，由上层降级）
async function fetchNpmLatestVersion(pkg: string): Promise<string> {
  const client: http.HttpRequest = http.createHttp();
  try {
    const header: Record<string, Object> = {};
    header['accept'] = 'application/json';
    const resp: http.HttpResponse = await client.request(`https://registry.npmjs.org/${pkg}/latest`, {
      method: http.RequestMethod.GET,
      header: header,
      connectTimeout: NPM_CONNECT_MS,
      readTimeout: NPM_READ_MS
    });
    if (resp.responseCode < 200 || resp.responseCode >= 300) {
      throw new Error(`HTTP ${resp.responseCode}`);
    }
    const result: Object = resp.result;
    if (typeof result !== 'string') {
      throw new Error(t($r('app.string.at_ccli_registry_resp_not_json')));
    }
    const data: Record<string, Object> = JSON.parse(result) as Record<string, Object>;
    const version: Object = data['version'];
    if (typeof version !== 'string' || (version as string).trim().length === 0) {
      throw new Error(t($r('app.string.at_ccli_registry_no_version')));
    }
    return version as string;
  } finally {
    client.destroy();
  }
}

class LatestCacheEntry {
  ts: number = 0;
  item: CodingCliLatestItem = new CodingCliLatestItem();
}

const latestCacheMap: Map<string, LatestCacheEntry> = new Map();
const latestInflight: Map<string, Promise<CodingCliLatestItem>> = new Map();

// 单 CLI 直查（失败降级为 item.error，registry 不可达不抛）
async function fetchCliLatestOnce(cli: string): Promise<CodingCliLatestItem> {
  const item: CodingCliLatestItem = new CodingCliLatestItem();
  item.cli = cli;
  item.npmPackage = npmPackageOf(cli);
  try {
    item.latest = await fetchNpmLatestVersion(item.npmPackage);
  } catch (e) {
    item.error = t($r('app.string.at_ccli_registry_unreachable'));
  }
  return item;
}

// 5min 缓存 + in-flight 去重（同一 CLI 并发检查只拨一次）
async function fetchCliLatestCached(cli: string): Promise<CodingCliLatestItem> {
  const hit: LatestCacheEntry | undefined = latestCacheMap.get(cli);
  if (hit !== undefined && Date.now() - hit.ts < NPM_LATEST_TTL_MS) {
    return hit.item;
  }
  const pending: Promise<CodingCliLatestItem> | undefined = latestInflight.get(cli);
  if (pending !== undefined) {
    return pending;
  }
  const job: Promise<CodingCliLatestItem> = (async (): Promise<CodingCliLatestItem> => {
    try {
      const item: CodingCliLatestItem = await fetchCliLatestOnce(cli);
      const entry: LatestCacheEntry = new LatestCacheEntry();
      entry.ts = Date.now();
      entry.item = item;
      latestCacheMap.set(cli, entry);
      return item;
    } finally {
      latestInflight.delete(cli);
    }
  })();
  latestInflight.set(cli, job);
  return job;
}

/**
 * 检查更新：客户端直拨 npm registry（逐 CLI 失败降级 item.error）。
 * L1 only：身份 ok → permissionLevel===1；身份未知回旧口径（有 controllerToken）；
 * 非 L1 直接 throw（admin 无 controllerToken 也能通过身份判定）。
 * clis 缺省 = 固定序 3 CLI。
 */
export async function fetchCodingCliLatest(conn: AtConnection, clis?: string[]):
  Promise<CodingCliLatestItem[]> {
  const isL1: boolean = scopeAdmin(resolvedCtlToken(conn).length > 0, scopeIdentityOf(conn));
  if (!isL1) {
    throw new Error(t($r('app.string.at_ccli_check_updates_need_l1')));
  }
  const ids: string[] = clis !== undefined && clis.length > 0 ? clis.slice() : CODING_CLI_IDS.slice();
  // 并发 4：逐 CLI 串行打 npm registry（ArtifactsPage 分片同口径）；分片序 + 片内
  // Promise.all 保序，out 与 ids 同序（消费端按索引取用）
  const out: CodingCliLatestItem[] = [];
  const CONC: number = 4;
  for (let i = 0; i < ids.length; i += CONC) {
    const chunk: string[] = ids.slice(i, i + CONC);
    const items: CodingCliLatestItem[] = await Promise.all(
      chunk.map(async (cli: string): Promise<CodingCliLatestItem> => fetchCliLatestCached(cli)));
    for (const item of items) {
      out.push(item);
    }
  }
  return out;
}

// ---------- settings 树编辑（结构化树编辑器数据面 helper） ----------

// 深拷贝（settings = 纯 JSON，含 redacted 哨兵对象；手工递归避免 JSON 往返
// 的性能告警——@performance/bad-deep-clone-check）
function deepCopyValue(v: Object): Object {
  if (Array.isArray(v)) {
    const arr: Object[] = v as Object[];
    const out: Object[] = [];
    for (const item of arr) {
      out.push(deepCopyValue(item));
    }
    return out;
  }
  const rec: Record<string, Object> | null = objOf(v);
  if (rec !== null) {
    const out: Record<string, Object> = {};
    for (const k of Object.keys(rec)) {
      out[k] = deepCopyValue(rec[k]);
    }
    return out;
  }
  return v;
}

export function deepCopySettings(obj: Record<string, Object>): Record<string, Object> {
  return deepCopyValue(obj) as Record<string, Object>;
}

// 按路径读值（assignSettingsPath 的对称只读版；路径缺失或 JSON null → null）
export function getSettingsAtPath(root: Record<string, Object> | null, path: string[]): Object | null {
  let cur: Object | null = root;
  for (const seg of path) {
    const rec: Record<string, Object> | null = cur !== null ? objOf(cur) : null;
    if (rec === null) {
      return null;
    }
    const v: Object = rec[seg];
    if (v === undefined || v === null) {
      return null;
    }
    cur = v;
  }
  return cur;
}

// 叶子级 diff（draft vs base）→ merge-patch（Web diffSettings 移植）：
// redacted 两侧跳过（密钥走密钥补丁另行提交）；双侧普通对象递归下钻；
// array/标量按 JSON 串比较，变更则整节点替换
export function diffSettings(base: Record<string, Object>, draft: Record<string, Object>):
  Record<string, Object> {
  const patch: Record<string, Object> = {};
  const keySet: Set<string> = new Set<string>();
  for (const k of Object.keys(base)) {
    keySet.add(k);
  }
  for (const k of Object.keys(draft)) {
    keySet.add(k);
  }
  for (const key of keySet) {
    const b: Object = base[key];
    const d: Object = draft[key];
    if (isRedactedValue(b) || isRedactedValue(d)) {
      continue;
    }
    const bRec: Record<string, Object> | null = objOf(b);
    const dRec: Record<string, Object> | null = objOf(d);
    if (bRec !== null && dRec !== null) {
      const sub: Record<string, Object> = diffSettings(bRec, dRec);
      if (Object.keys(sub).length > 0) {
        patch[key] = sub;
      }
    } else if (JSON.stringify(b) !== JSON.stringify(d)) {
      patch[key] = d;
    }
  }
  return patch;
}

// ---------- CodingCLI 模型配置纯函数（lib/codingCliModel.ts 1:1 移植） ----------
//
// 上游契约（qwen-code 源码，插件头注原引）：`findModelConfig` 把 model.name 与
// model.baseUrl 成对解析——有 baseUrl 按 id+baseUrl 精确命中，无 baseUrl 取第一个
// 同 id 条目 → 多 provider 同模型名时选择被静默忽略。「选 Provider」= 把对应条目
// baseUrl 写进 model.baseUrl（消歧键）。
// 形态：settings.modelProviders = { providerId: ModelConfig[] }，
// 每条目 {id, name?, envKey?, baseUrl?, wireApi?}。
// 纯函数自测留痕（node 跑 15 断言全过）：cliModelEntries 非法跳过/去重/首个非空 baseUrl、
// cliCurrentModel 字符串/对象/孤儿 baseUrl、buildCliModelPatch 扁平/对象/空 baseUrl 不写键

// 一条可选择的 Provider 条目（modelProviders 的 record 键 → 条目摘要）
export class CliModelEntry {
  id: string = '';            // providerId（record 键）
  baseUrl: string = '';        // 该 provider 路由条目的第一个非空 baseUrl
  models: string[] = [];       // 该 provider 声明的 model id（按声明序去重）
}

// 从 settings.modelProviders 提取 provider 条目（形状非法一律跳过，不炸）
export function cliModelEntries(settings: Record<string, Object> | null): CliModelEntry[] {
  const mp: Object | null = settings !== null ? settings['modelProviders'] : null;
  const mpRec: Record<string, Object> | null = mp === null ? null : objOf(mp);
  if (mpRec === null) {
    return [];
  }
  const out: CliModelEntry[] = [];
  for (const providerId of Object.keys(mpRec)) {
    const routes: Object[] | null = arrVal(mpRec[providerId]);
    if (routes === null) {
      continue;   // 非法条目（非数组）→ 跳过
    }
    const models: string[] = [];
    let baseUrl: string = '';
    for (const route of routes) {
      const r: Record<string, Object> | null = objOf(route);
      if (r === null) {
        continue;
      }
      const rid: string = strOf(r, 'id', '');
      if (rid.length > 0 && !models.includes(rid)) {
        models.push(rid);
      }
      if (baseUrl === '') {
        baseUrl = strOf(r, 'baseUrl', '');
      }
    }
    const entry: CliModelEntry = new CliModelEntry();
    entry.id = providerId;
    entry.baseUrl = baseUrl;
    entry.models = models;
    out.push(entry);
  }
  return out;
}

// settings 的当前模型（双向兼容：qwen-code 对象 {name, baseUrl} / 扁平字符串）
export class CliCurrentModel {
  name: string = '';
  baseUrl: string = '';
  // 按 baseUrl 反查 provider 条目；无 baseUrl / 无匹配（孤儿）→ null
  providerId: string | null = null;
}

export function cliCurrentModel(settings: Record<string, Object> | null): CliCurrentModel {
  const out: CliCurrentModel = new CliCurrentModel();
  const m: Object | null = settings !== null ? settings['model'] : null;
  if (typeof m === 'string') {
    out.name = m;
  } else {
    const mo: Record<string, Object> | null = m === null ? null : objOf(m);
    if (mo !== null) {
      out.name = strOf(mo, 'name', '');
      out.baseUrl = strOf(mo, 'baseUrl', '');
    }
  }
  if (out.baseUrl.length > 0) {
    for (const e of cliModelEntries(settings)) {
      if (e.baseUrl === out.baseUrl) {
        out.providerId = e.id;
        break;
      }
    }
  }
  return out;
}

// 形态映射（与插件 codingcli.objectModel 一致：仅 qwen-code 为对象形态）
export function cliObjectModel(cli: string): boolean {
  return cli === 'qwen-code';
}

// 构造 settings 端点补丁（controller 对真树 deep-merge）：
// - qwen-code（对象形态）→ { model: { ...existingModel, name, baseUrl } }：
//   保留原 model 对象其余键（如 envKey）；baseUrl 空 → 不写该键（不写空值）。
// - opencode / qoder（扁平形态）→ { model: name }（无 provider 维度）。
export function buildCliModelPatch(cli: string, existingModel: Object | null,
  name: string, baseUrl: string): Record<string, Object> {
  if (!cliObjectModel(cli)) {
    const flat: Record<string, Object> = { 'model': name };
    return flat;
  }
  const base: Record<string, Object> | null = existingModel === null ? null : objOf(existingModel);
  const next: Record<string, Object> = {};
  if (base !== null) {
    for (const k of Object.keys(base)) {
      // baseUrl 一律以本次入参为准（空 = 清除旧值，不保留）
      if (k !== 'baseUrl') {
        next[k] = base[k];
      }
    }
  }
  next['name'] = name;
  if (baseUrl.length > 0) {
    next['baseUrl'] = baseUrl;
  }
  const patch: Record<string, Object> = { 'model': next };
  return patch;
}
