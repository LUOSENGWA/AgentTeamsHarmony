/*
 * 团队共享文件列取/单文件读取（#87 聊天引用工作区文件 · 数据面；
 * 插件 team_files_api.py 的 ETS 端口）。
 *
 * 数据通道与 KB 域同源（零新端点、零新凭据、零服务器侧改动）：
 * Controller Docker API 反向代理（GET 恒放行）× Controller 管理员 token
 * （L1）。team→worker 容器（任一成员都是合法的 shared 目标——shared 对
 * 全团队同一 MinIO 路径）→容器内 shared 根（$HOME 三候选探测）。
 *
 * - 列取：kbFindList（find -H <shared>/<prefix> -maxdepth 1，零下载）。
 * - 单文件：kbDocker archive?path=<abs> tar 单条目读 + tarFirstFile。
 * - 敏感过滤复用 kbIsSensitive（credentials/ 等 上游 Web 同款清单）；
 *   隐藏项不入列（KB 惯例）；敏感直读 404（不泄露存在性）。
 * - 作用域 L1/L2 与 KB 同款：L2 token Docker 网关 403 → 诚实 403 透传。
 * - team 名/路径段校验与上游 Web isValidNameSegment 同款（字母数字开头
 *   + [A-Za-z0-9._-]*，禁点段/斜杠）→ 路径穿越结构上不可达。
 */
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { AtConnection } from '../ConnectionStore';
import { AtResp, errorResp, jsonOk, quote } from './AtLocalCore';
import {
  KB_MAX_FILE,
  KbHttpError,
  Entry,
  CtlJsonResult,
  DockerResult,
  TarFirstFile,
  KbTokenBase,
  kbErr,
  kbIsSensitive,
  kbRequireToken,
  kbDocker,
  kbExecFull,
  ctlJson,
  kbFindList,
  tarFirstFile
} from './AtLocalKb';
import { t, tf } from '../I18n';

// ---------- 常量（team_files_api.py 同款取值） ----------

const TF_WORKERS_TTL_MS: number = 60000;      // team→workers 正缓存
const TF_WORKERS_NEG_TTL_MS: number = 10000;  // 负缓存（Controller 抖动不阻塞 60s）
const TF_PROBE_TTL_MS: number = 30000;        // 容器 Docker 通道三态缓存
const TF_SHARED_TTL_MS: number = 1800 * 1000; // shared 根探测缓存（与 KB ws 缓存同 TTL）

// 路径段校验（上游 Web isValidNameSegment 同款）
const TF_SEGMENT_RE: RegExp = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;

// 容器内 shared 根候选（$ 开头=未展开 shell 变量，容器内 sh 展开）
const TF_SHARED_CANDIDATES: string[] = [
  '$HOME/.qwenpaw/workspaces/default/shared',
  '$HOME/.copaw/workspaces/default/shared',
  '$HOME/shared'
];

// i18n 化（at_team_l2_403_detail）；函数化 = 请求时惰性解析
// （模块级 const 会在模块加载期求值——initI18n 前 t() 返回空串，不可用）
function l2403Detail(): string {
  return t($r('app.string.at_team_l2_403_detail'));
}

// ---------- 缓存槽 ----------

interface TfWorkersSlot {
  map: Record<string, string[]> | null;
  ts: number;
}

interface TfProbeSlot {
  state: string;
  ts: number;
}

interface TfSharedSlot {
  path: string;
  ts: number;
}

interface TfWorkersResult {
  map: Record<string, string[]>;
  ok: boolean;
}

let tfWorkers: TfWorkersSlot = { map: null, ts: 0 };
let tfProbeCache: Record<string, TfProbeSlot> = {};
let tfShared: Record<string, TfSharedSlot> = {};
// 账号/连接代际号：resetTeamFilesCaches 递增；旧代际在途探测不得回写缓存
let tfGen: number = 0;

// 账号切换/登出：清 team→workers 映射、容器探针三态、shared 根探测缓存
export function resetTeamFilesCaches(): void {
  tfGen++;
  tfWorkers = { map: null, ts: 0 };
  tfProbeCache = {};
  tfShared = {};
}

// ---------- 校验 ----------

function tfValidSegment(seg: string): boolean {
  if (seg.length === 0 || seg === '.' || seg === '..') {
    return false;
  }
  if (seg.indexOf('/') >= 0 || seg.indexOf('\\') >= 0) {
    return false;
  }
  return TF_SEGMENT_RE.test(seg);
}

// 相对路径（shared 根内）逐段校验；空串=根，合法
function tfValidRelPath(p: string): boolean {
  if (p.length === 0) {
    return true;
  }
  const segs: string[] = p.split('/');
  for (const s of segs) {
    if (!tfValidSegment(s)) {
      return false;
    }
  }
  return true;
}

// Python str.strip('/')：去首尾斜杠
function stripSlashes(p: string): string {
  let s: string = p;
  while (s.length > 0 && s.startsWith('/')) {
    s = s.slice(1);
  }
  while (s.length > 0 && s.endsWith('/')) {
    s = s.slice(0, -1);
  }
  return s;
}

function baseName(p: string): string {
  const i: number = p.lastIndexOf('/');
  return i < 0 ? p : p.slice(i + 1);
}

// ---------- team→workers（GET /api/v1/workers 的 team 字段分组） ----------

async function tfTeamWorkers(conn: AtConnection, token: string, base: string): Promise<TfWorkersResult> {
  const gen: number = tfGen;
  const now: number = Date.now();
  if (tfWorkers.map !== null && now - tfWorkers.ts < TF_WORKERS_TTL_MS) {
    return { map: tfWorkers.map, ok: true };
  }
  if (tfWorkers.map === null && now - tfWorkers.ts < TF_WORKERS_NEG_TTL_MS) {
    return { map: {}, ok: false };
  }
  const map: Record<string, string[]> = {};
  const r: CtlJsonResult = await ctlJson(conn, http.RequestMethod.GET, '/api/v1/workers', token, null, base);
  if (gen !== tfGen) {
    return { map: {}, ok: false };
  }
  let okFlag: boolean = r.st === 200;
  if (okFlag) {
    let ws: Object[] = [];
    if (r.data !== null) {
      // 插件 or 链语义：workers 非空优先，否则 items
      const w: Object = r.data['workers'];
      let wArr: Object[] | null = null;
      if (Array.isArray(w)) {
        wArr = w as Object[];
      }
      if (wArr !== null && wArr.length > 0) {
        ws = wArr;
      } else {
        const it: Object = r.data['items'];
        if (Array.isArray(it)) {
          ws = it as Object[];
        }
      }
    } else {
      // 裸数组响应 ctlJson 只留在 text（data 仅收对象）
      try {
        const p: Object = JSON.parse(r.text.length > 0 ? r.text : '[]');
        if (Array.isArray(p)) {
          ws = p as Object[];
        }
      } catch (e) {
        ws = [];
      }
    }
    for (const wv of ws) {
      if (typeof wv !== 'object' || wv === null) {
        continue;
      }
      const o: Record<string, Object> = wv as Record<string, Object>;
      const name: string = typeof o['name'] === 'string' ? o['name'] as string : '';
      const team: string = typeof o['team'] === 'string' ? o['team'] as string : '';
      if (name.length === 0 || team.length === 0) {
        continue;
      }
      const arr: string[] | undefined = map[team];
      if (arr !== undefined) {
        arr.push(name);
      } else {
        map[team] = [name];
      }
    }
  }
  tfWorkers = { map: okFlag ? map : null, ts: now };
  return { map: okFlag ? map : {}, ok: okFlag };
}

// ---------- 容器 Docker 通道三态探针（ok/forbidden/missing/down） ----------

async function tfProbe(conn: AtConnection, token: string, base: string, container: string): Promise<string> {
  const gen: number = tfGen;
  const now: number = Date.now();
  const cached: TfProbeSlot | undefined = tfProbeCache[container];
  if (cached !== undefined && now - cached.ts < TF_PROBE_TTL_MS) {
    return cached.state;
  }
  let st: number = 502;
  try {
    const r: DockerResult = await kbDocker(conn, token, base, `/containers/${container}/json`, false, 15000);
    st = r.st;
  } catch (e) {
    st = 502;
  }
  let res: string;
  if (st === 401 || st === 403) {
    res = 'forbidden';
  } else if (st === 404) {
    res = 'missing';
  } else if (st === 200) {
    res = 'ok';
  } else {
    res = 'down';
  }
  if (gen === tfGen) {
    tfProbeCache[container] = { state: res, ts: now };
  }
  return res;
}

// ---------- team→可用容器（逐 worker 探，首个 ok 者） ----------

async function tfPickContainer(conn: AtConnection, token: string, base: string, team: string): Promise<string> {
  const wr: TfWorkersResult = await tfTeamWorkers(conn, token, base);
  if (!wr.ok) {
    throw new KbHttpError(502, t($r('app.string.at_team_structure_fetch_fail')));
  }
  const cands: string[] | undefined = wr.map[team];
  if (cands === undefined || cands.length === 0) {
    throw new KbHttpError(404, tf($r('app.string.at_team_not_found'), team));
  }
  let last: string = 'down';
  for (const w of cands) {
    const c: string = `agentteams-worker-${w}`;
    const res: string = await tfProbe(conn, token, base, c);
    if (res === 'ok') {
      return c;
    }
    last = res;
  }
  if (last === 'forbidden') {
    throw new KbHttpError(403, l2403Detail());
  }
  if (last === 'missing') {
    throw new KbHttpError(502, t($r('app.string.at_team_no_workers')));
  }
  throw new KbHttpError(502, t($r('app.string.at_team_container_timeout')));
}

// ---------- 容器内 shared 根探测（$HOME 三候选，首个存在者） ----------

async function tfSharedOf(conn: AtConnection, token: string, base: string, container: string): Promise<string | null> {
  const gen: number = tfGen;
  const now: number = Date.now();
  const cached: TfSharedSlot | undefined = tfShared[container];
  if (cached !== undefined && now - cached.ts < TF_SHARED_TTL_MS) {
    return cached.path;
  }
  const script: string = 'for c in ' + TF_SHARED_CANDIDATES.join(' ') + '; do [ -e "$c" ] && echo "$c" && break; done';
  const out: string | null = await kbExecFull(conn, token, base, container, ['sh', '-c', script], 60000);
  if (gen !== tfGen) {
    return null;
  }
  if (out === null) {
    return null;
  }
  const lines: string[] = out.split('\n');
  for (const raw of lines) {
    const ln: string = raw.trim();
    // 只认真路径（$ 开头=未展开的 shell 变量行，跳过）
    if (ln.length > 0 && !ln.startsWith('$') && ln.startsWith('/')) {
      tfShared[container] = { path: ln, ts: now };
      return ln;
    }
  }
  return null;
}

// ---------- 文本判定（二进制 415：头部 8KB 含 NUL 或 UTF-8 解码失败） ----------

function hasNul(u8: Uint8Array, limit: number): boolean {
  const n: number = Math.min(limit, u8.length);
  for (let i = 0; i < n; i++) {
    if (u8[i] === 0) {
      return true;
    }
  }
  return false;
}

// 严格 UTF-8 校验（无过短编码 / 无代理区 / ≤ U+10FFFF）——SDK TextDecoder
// 无 fatal 选项，手工判定等价 Python UnicodeDecodeError
function isValidUtf8(u8: Uint8Array): boolean {
  const n: number = u8.length;
  let i: number = 0;
  while (i < n) {
    const c: number = u8[i];
    if (c <= 0x7f) {
      i += 1;
      continue;
    }
    if (c >= 0xc2 && c <= 0xdf) {
      if (i + 1 >= n || (u8[i + 1] & 0xc0) !== 0x80) {
        return false;
      }
      i += 2;
      continue;
    }
    if (c >= 0xe0 && c <= 0xef) {
      if (i + 2 >= n || (u8[i + 1] & 0xc0) !== 0x80 || (u8[i + 2] & 0xc0) !== 0x80) {
        return false;
      }
      if (c === 0xe0 && u8[i + 1] < 0xa0) {
        return false;
      }
      if (c === 0xed && u8[i + 1] >= 0xa0) {
        return false;
      }
      i += 3;
      continue;
    }
    if (c >= 0xf0 && c <= 0xf4) {
      if (i + 3 >= n || (u8[i + 1] & 0xc0) !== 0x80 ||
        (u8[i + 2] & 0xc0) !== 0x80 || (u8[i + 3] & 0xc0) !== 0x80) {
        return false;
      }
      if (c === 0xf0 && u8[i + 1] < 0x90) {
        return false;
      }
      if (c === 0xf4 && u8[i + 1] >= 0x90) {
        return false;
      }
      i += 4;
      continue;
    }
    return false;
  }
  return true;
}

// ---------- 端点处理（dispatch 入口；FastAPI 形状错误） ----------

// GET /team-files?team=<name>&prefix=<p>
// 列取 teams/{team}/shared/<p> 一层（非递归）→ [{name, key, isPrefix, size}]
export async function handleTeamFiles(conn: AtConnection, teamRaw: string, prefixRaw: string): Promise<AtResp> {
  try {
    if (!tfValidSegment(teamRaw)) {
      return errorResp(400, t($r('app.string.at_team_invalid_name')));
    }
    const normPrefix: string = stripSlashes(prefixRaw);
    if (!tfValidRelPath(normPrefix)) {
      return errorResp(400, t($r('app.string.at_team_invalid_path')));
    }
    const tkn: KbTokenBase = kbRequireToken(conn);
    const container: string = await tfPickContainer(conn, tkn.token, tkn.base, teamRaw);
    const shared: string | null = await tfSharedOf(conn, tkn.token, tkn.base, container);
    if (shared === null) {
      return errorResp(502, t($r('app.string.at_team_shared_dir_unreachable')));
    }
    const target: string = normPrefix.length > 0 ? `${shared}/${normPrefix}` : shared;
    const entries: Entry[] | null = await kbFindList(conn, tkn.token, tkn.base, container, target, 1);
    if (entries === null) {
      // find 通道失败：容器 404 已被前置探针挡下，此处=
      // Docker 执行通道异常（exec 403/502 或超时）
      if (await tfProbe(conn, tkn.token, tkn.base, container) === 'forbidden') {
        return errorResp(403, l2403Detail());
      }
      return errorResp(502, t($r('app.string.at_team_files_list_fail')));
    }
    const out: Record<string, Object>[] = [];
    const seen: Record<string, number> = {};
    for (const e of entries) {
      const rel: string = e.rel;
      if (rel.length === 0 || rel.startsWith('.')) {
        continue; // 目标目录自身行 + 隐藏项（KB 惯例）
      }
      const key: string = normPrefix.length > 0 ? `${normPrefix}/${rel}` : rel;
      const name: string = baseName(rel);
      if (seen[key] !== undefined || kbIsSensitive(name, key)) {
        continue;
      }
      seen[key] = 1;
      const item: Record<string, Object> = {
        'name': name,
        'key': key,
        'isPrefix': e.type === 'd' || e.type === 'l',
        'size': e.type === 'f' ? e.size : 0
      };
      out.push(item);
    }
    out.sort((a: Record<string, Object>, b: Record<string, Object>): number => {
      const pa: number = a['isPrefix'] === true ? 0 : 1;
      const pb: number = b['isPrefix'] === true ? 0 : 1;
      if (pa !== pb) {
        return pa - pb;
      }
      const na: string = (a['name'] as string).toLowerCase();
      const nb: string = (b['name'] as string).toLowerCase();
      return na < nb ? -1 : (na > nb ? 1 : 0);
    });
    return jsonOk(out);
  } catch (e) {
    return kbErr(e as Error);
  }
}

// GET /team-file?team=<name>&key=<k>
// 单文件文本预览；敏感 404（反探测）/ 不存在 404 / 二进制 415 / 超 512KB 413
export async function handleTeamFile(conn: AtConnection, teamRaw: string, keyRaw: string): Promise<AtResp> {
  try {
    if (!tfValidSegment(teamRaw)) {
      return errorResp(400, t($r('app.string.at_team_invalid_name')));
    }
    const normKey: string = stripSlashes(keyRaw);
    if (normKey.length === 0 || !tfValidRelPath(normKey)) {
      return errorResp(400, t($r('app.string.at_local_invalid_file_path')));
    }
    const name: string = baseName(normKey);
    if (kbIsSensitive(name, normKey)) {
      // 敏感直读 404（不泄露存在性，KB 同款）
      return errorResp(404, t($r('app.string.at_team_file_not_found')));
    }
    const tkn: KbTokenBase = kbRequireToken(conn);
    const container: string = await tfPickContainer(conn, tkn.token, tkn.base, teamRaw);
    if (await tfProbe(conn, tkn.token, tkn.base, container) === 'forbidden') {
      return errorResp(403, l2403Detail());
    }
    const shared: string | null = await tfSharedOf(conn, tkn.token, tkn.base, container);
    if (shared === null) {
      return errorResp(502, t($r('app.string.at_team_shared_dir_unreachable')));
    }
    const target: string = `${shared}/${normKey}`;
    const r: DockerResult = await kbDocker(conn, tkn.token, tkn.base,
      `/containers/${container}/archive?path=${quote(target, '/')}`, false, 60000);
    if (r.st === 400 || r.st === 404) {
      return errorResp(404, t($r('app.string.at_team_file_missing')));
    }
    if (r.st === 401 || r.st === 403) {
      return errorResp(403, l2403Detail());
    }
    if (r.st !== 200 && r.st !== 304) {
      return errorResp(502, tf($r('app.string.at_team_file_read_fail'), r.st));
    }
    if (r.data === null) {
      return errorResp(404, t($r('app.string.at_team_file_missing')));
    }
    const ff: TarFirstFile = tarFirstFile(r.data);
    if (ff.content === null) {
      if (ff.size > KB_MAX_FILE) {
        return errorResp(413, tf($r('app.string.at_team_file_too_big'), KB_MAX_FILE / 1024));
      }
      return errorResp(404, t($r('app.string.at_team_file_missing')));
    }
    if (ff.size > KB_MAX_FILE) {
      return errorResp(413, tf($r('app.string.at_team_file_too_big'), KB_MAX_FILE / 1024));
    }
    const u8: Uint8Array = new Uint8Array(ff.content);
    if (hasNul(u8, 8192) || !isValidUtf8(u8)) {
      return errorResp(415, t($r('app.string.at_team_file_binary')));
    }
    const text: string = util.TextDecoder.create('utf-8').decodeToString(u8);
    return { responseCode: 200, result: text, contentType: 'text/plain; charset=utf-8' };
  } catch (e) {
    return kbErr(e as Error);
  }
}
