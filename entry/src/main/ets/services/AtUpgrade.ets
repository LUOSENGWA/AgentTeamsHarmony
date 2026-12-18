// AtUpgrade.ets —— 运行时升级服务（/upgrade/* 端点族；插件 frontend/src/api/domains/upgrade.ts 移植）
//
// 数据面：Controller 直拨（不走 doAtRequest）。AtLocalDispatch catch-all 仅放行
// matrix/controller 两 target，且 dialController 仅允许 /api/ 与 /healthz 路径，
// /upgrade/* 无代理路由——遵循仓内既有 AtOps.clusterCtlGet / AtNodeVersion 先例：
//   orderedAddresses(conn, 'controller') 多地址故障切换 + L1 Bearer 门（无 token 即拒）
//   + headersForUrl 地址凭据合并 + connectMs=30s / readMs 逐端点
//   （check-all 60s / versions 30s / run 65s / status 20s，插件 upgrade.ts 逐值）。
// run 后端返回 202（@router.post status_code=202）→ 2xx 判成功。
//
// 404/不支持 语义（插件口径）：读端点（check-all/versions/status）404 = 降级空态
// （Controller 版本不支持升级面 / job_not_found），不透传红错；run 是唯一写操作，
// 非 2xx 必须显式失败（detail 透传）。
//
// 客户端不拨号：/upgrade/latest、/upgrade/check（仅后端域内互调，无前端消费方）；
// 插件 upgrade.ts 前端恰好 4 个 /upgrade/* fetch（check-all/versions/run/status），已逐一移植。

import { http } from '@kit.NetworkKit';
import { AtAddress, AtConnection } from './ConnectionStore';
import {
  DialResult,
  httpOnce,
  quote,
  baseUrlOf,
  effectiveControllerToken,
  headersForUrl,
  orderedAddresses,
  markWorking,
  classifyError
} from './local/AtLocalCore';
import { AtRequestError } from './ConnectionService';
import { objOf, strOf, numOf, boolOf, arrOf, recOf } from './JsonUtil';
// i18n（服务层 t/tf）：错误文案走键——at_local_ctl_addr_missing /
// at_local_no_address 复用既有键（base 值逐字相同），at_upgrade_request_failed /
// at_upgrade_l1_required 新增；l1Token 的 Error message 经升级端点 403 detail 上屏
// （RuntimeUpgradePanel checkErr 渲染 res.error），迁移后 zh 逐字等价、en 本地化。
import { t, tf } from './I18n';

// ---------- 端点契约（插件 upgrade.ts 逐值） ----------
const U_CONNECT_MS: number = 30000;        // 建连超时（仓内直拨口径）
const U_CHECK_ALL_READ_MS: number = 60000; // GET  /upgrade/check-all
const U_VERSIONS_READ_MS: number = 30000;  // GET  /upgrade/versions
const U_RUN_READ_MS: number = 65000;       // POST /upgrade/run
const U_STATUS_READ_MS: number = 20000;    // GET  /upgrade/status

// 终态五值（插件 UPGRADE_TERMINAL_STATES 逐值）：命中 = 停轮询，其余 = 继续轮询
export const UPGRADE_TERMINAL_STATES: string[] =
  ['success', 'rolled_back', 'rollback_failed', 'precheck_failed', 'failed'];

export function isUpgradeTerminal(state: string): boolean {
  return UPGRADE_TERMINAL_STATES.indexOf(state) >= 0;
}

// ---------- 类型（插件 upgrade.ts types 逐值） ----------

export class UpgradeCheckAllWorker {
  name: string = '';
  image: string = '';
  runtime: string = '';
  skipped: boolean = false;
  current: string | null = null;
  checker: string = '';
  upgrader: string = '';
  supported: boolean = false;
  cached: boolean = false;
  error: string = '';
}

export class UpgradeCheckAll {
  workers: UpgradeCheckAllWorker[] = [];
  latest: string | null = null;
  source: string = '';
  cached: boolean = false;
  stale: boolean = false;
  fetchedAt: number = 0;
  error: string = '';
  // App A 扩展：404 = Controller 版本不支持升级面（空态标记，UI 灰字、非红错）
  unsupported: boolean = false;
}

export class UpgradeVersionRow {
  version: string = '';
  uploadTime: string = '';
  size: number = 0;
  prerelease: boolean = false;
  yanked: boolean = false;
  isLatest: boolean = false;
}

export class UpgradeVersions {
  versions: UpgradeVersionRow[] = [];
  latest: string = '';
  source: string = '';
  cached: boolean = false;
  stale: boolean = false;
  fetchedAt: number = 0;
  error: string = '';
}

export class UpgradeRunHandle {
  jobId: string = '';
  worker: string = '';
  container: string = '';
  version: string = '';
  state: string = 'running';
  detail: string = '';
}

export class UpgradeStatusResult {
  worker: string = '';
  container: string = '';
  jobId: string | null = null;
  // state/pending = worker 镜像内 runner 落盘的任意 JSON（schema 镜像所有），
  // 渲染只取 string 字段可读化，不裸 JSON
  state: Record<string, Object> | null = null;
  pending: Record<string, Object> | null = null;
}

// ---------- Controller 直拨（AtOps.ClusterCtlOutcome 同模式） ----------

// ok=2xx（含 run 的 202）/ code+detail=非 2xx 透传（<500 不故障切换）/ err=全地址 ≥500 或传输失败
class CtlOutcome {
  ok: boolean = false;
  code: number = 0;
  resp: DialResult | null = null;
  detail: string = '';
  err: string = '';
}

async function upgradeCtl(conn: AtConnection, token: string, path: string, query: string,
  method: http.RequestMethod, bodyText: string | null, contentType: string | null,
  readMs: number): Promise<CtlOutcome> {
  const out: CtlOutcome = new CtlOutcome();
  const bases: AtAddress[] = orderedAddresses(conn, 'controller');
  if (bases.length === 0) {
    out.err = t($r('app.string.at_local_ctl_addr_missing'));
    return out;
  }
  let lastErr: string = t($r('app.string.at_local_no_address'));
  for (const base of bases) {
    const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const authH: Record<string, string> = headersForUrl(baseUrlOf(base), conn);
    for (const k of Object.keys(authH)) {
      h[k] = authH[k];
    }
    const q: string = query.length > 0 ? `?${query}` : '';
    try {
      const resp: DialResult = await httpOnce({
        url: `${baseUrlOf(base)}${quote(path, '/._-~')}${q}`,
        method: method,
        body: bodyText,
        rawBody: null,
        contentType: contentType,
        headers: h,
        connectMs: U_CONNECT_MS,
        readMs: readMs,
        binary: false
      });
      if (resp.code >= 200 && resp.code < 300) {
        markWorking('controller', baseUrlOf(base));
        out.ok = true;
        out.code = resp.code;
        out.resp = resp;
        return out;
      }
      if (resp.code < 500) {
        // 4xx：各地址语义相同，不故障切换，detail 原样透传
        out.code = resp.code;
        out.detail = detailOf(resp.text);
        return out;
      }
      lastErr = `Controller ${resp.code}`;
    } catch (e) {
      lastErr = tf($r('app.string.at_upgrade_request_failed'), classifyError(e as Error));
    }
  }
  out.err = lastErr;
  return out;
}

// FastAPI 错误体 {"detail": ...} → detail 文本；非 JSON / 无 detail = 空串。
// 入参是原始响应文本 string（非 HttpResponse），与共享 HttpErrorText.httpDetailOf 不同族，保留。
function detailOf(text: string): string {
  if (text.length === 0) {
    return '';
  }
  try {
    const rec: Record<string, Object> | null = objOf(JSON.parse(text));
    if (rec !== null) {
      return strOf(rec, 'detail', '');
    }
  } catch (e) {
    // 非 JSON 体
  }
  return '';
}

// L1 门（后端四端点统一 403 detail 逐值）：无有效 Controller 认证（identity ok 的
// Matrix token 或管理员 token 回退）即拒；admin 不再依赖 controllerToken。
function l1Token(conn: AtConnection): string {
  const token: string = effectiveControllerToken(conn);
  if (token.length === 0) {
    throw new Error(t($r('app.string.at_upgrade_l1_required')));
  }
  return token;
}

function strOrNull(rec: Record<string, Object> | null, key: string): string | null {
  if (rec === null) {
    return null;
  }
  const v: Object = rec[key];
  return typeof v === 'string' ? (v as string) : null;
}

// ---------- 四端点 ----------

// GET /upgrade/check-all（60s）—— 全组件版本检查（name/runtime/current/latest/supported/skipped/error）
export async function fetchUpgradeCheckAll(conn: AtConnection): Promise<UpgradeCheckAll> {
  const out: UpgradeCheckAll = new UpgradeCheckAll();
  const token: string = l1Token(conn);
  const r: CtlOutcome = await upgradeCtl(conn, token, '/upgrade/check-all', '',
    http.RequestMethod.GET, null, null, U_CHECK_ALL_READ_MS);
  if (r.code === 404) {
    out.unsupported = true; // Controller 版本不支持升级面 → 空态
    return out;
  }
  if (!r.ok || r.resp === null) {
    throw new AtRequestError(r.detail.length > 0 ? r.detail : r.err);
  }
  const rec: Record<string, Object> | null = objOf(JSON.parse(r.resp.text));
  if (rec === null) {
    return out;
  }
  out.latest = strOrNull(rec, 'latest');
  out.source = strOf(rec, 'source', '');
  out.cached = boolOf(rec, 'cached', false);
  out.stale = boolOf(rec, 'stale', false);
  out.fetchedAt = numOf(rec, 'fetched_at', 0);
  out.error = strOf(rec, 'error', '');
  const wArr: Object[] = arrOf(rec, 'workers');
  for (const item of wArr) {
    const wRec: Record<string, Object> | null = recOf(item);
    if (wRec === null) {
      continue;
    }
    const w: UpgradeCheckAllWorker = new UpgradeCheckAllWorker();
    w.name = strOf(wRec, 'name', '');
    w.image = strOf(wRec, 'image', '');
    w.runtime = strOf(wRec, 'runtime', '');
    w.skipped = boolOf(wRec, 'skipped', false);
    w.current = strOrNull(wRec, 'current');
    w.checker = strOf(wRec, 'checker', '');
    w.upgrader = strOf(wRec, 'upgrader', '');
    w.supported = boolOf(wRec, 'supported', false);
    w.cached = boolOf(wRec, 'cached', false);
    w.error = strOf(wRec, 'error', '');
    if (w.name.length > 0) {
      out.workers.push(w);
    }
  }
  return out;
}

// GET /upgrade/versions?worker=X（30s）—— PyPI ≤30 版本（后端已按 (upload_time, version) 倒排截断）
export async function fetchUpgradeVersions(conn: AtConnection, worker: string): Promise<UpgradeVersions> {
  const out: UpgradeVersions = new UpgradeVersions();
  const token: string = l1Token(conn);
  const r: CtlOutcome = await upgradeCtl(conn, token, '/upgrade/versions', `worker=${quote(worker, '')}`,
    http.RequestMethod.GET, null, null, U_VERSIONS_READ_MS);
  if (r.code === 404) {
    return out; // 该组件无版本面 → 空态
  }
  if (!r.ok || r.resp === null) {
    throw new AtRequestError(r.detail.length > 0 ? r.detail : r.err);
  }
  const rec: Record<string, Object> | null = objOf(JSON.parse(r.resp.text));
  if (rec === null) {
    return out;
  }
  out.latest = strOf(rec, 'latest', '');
  out.source = strOf(rec, 'source', '');
  out.cached = boolOf(rec, 'cached', false);
  out.stale = boolOf(rec, 'stale', false);
  out.fetchedAt = numOf(rec, 'fetched_at', 0);
  out.error = strOf(rec, 'error', '');
  const vArr: Object[] = arrOf(rec, 'versions');
  for (const item of vArr) {
    const vRec: Record<string, Object> | null = recOf(item);
    if (vRec === null) {
      continue;
    }
    const row: UpgradeVersionRow = new UpgradeVersionRow();
    row.version = strOf(vRec, 'version', '');
    row.uploadTime = strOf(vRec, 'upload_time', '');
    row.size = numOf(vRec, 'size', 0);
    row.prerelease = boolOf(vRec, 'prerelease', false);
    row.yanked = boolOf(vRec, 'yanked', false);
    row.isLatest = boolOf(vRec, 'is_latest', false);
    if (row.version.length > 0) {
      out.versions.push(row);
    }
  }
  return out;
}

// POST /upgrade/run（65s）—— 唯一写操作（后端 202；body {worker, version} 与插件逐字）
export async function runUpgrade(conn: AtConnection, worker: string, version: string): Promise<UpgradeRunHandle> {
  const token: string = l1Token(conn);
  const bodyRec: Record<string, string> = {};
  bodyRec['worker'] = worker;
  bodyRec['version'] = version;
  const r: CtlOutcome = await upgradeCtl(conn, token, '/upgrade/run', '', http.RequestMethod.POST,
    JSON.stringify(bodyRec), 'application/json', U_RUN_READ_MS);
  if (!r.ok || r.resp === null) {
    // 写操作失败必须可见（404/400/5xx 均抛出，detail 透传）
    throw new AtRequestError(r.detail.length > 0 ? r.detail : r.err);
  }
  const out: UpgradeRunHandle = new UpgradeRunHandle();
  const rec: Record<string, Object> | null = objOf(JSON.parse(r.resp.text));
  if (rec !== null) {
    out.jobId = strOf(rec, 'job_id', '');
    out.worker = strOf(rec, 'worker', worker);
    out.container = strOf(rec, 'container', `agentteams-worker-${worker}`);
    out.version = strOf(rec, 'version', version);
    out.state = strOf(rec, 'state', 'running');
    out.detail = strOf(rec, 'detail', '');
  }
  return out;
}

// GET /upgrade/status?worker=X[&job_id=Y]（20s）—— 升级作业状态（state/pending 落盘 JSON）
export async function fetchUpgradeStatus(conn: AtConnection, worker: string, jobId: string): Promise<UpgradeStatusResult> {
  const out: UpgradeStatusResult = new UpgradeStatusResult();
  out.worker = worker;
  out.container = `agentteams-worker-${worker}`;
  const token: string = l1Token(conn);
  let query: string = `worker=${quote(worker, '')}`;
  if (jobId.length > 0) {
    query += `&job_id=${quote(jobId, '')}`;
  }
  const r: CtlOutcome = await upgradeCtl(conn, token, '/upgrade/status', query,
    http.RequestMethod.GET, null, null, U_STATUS_READ_MS);
  if (r.code === 404) {
    return out; // job_not_found → 空态（轮询保留上次状态，下轮再试）
  }
  if (!r.ok || r.resp === null) {
    throw new AtRequestError(r.detail.length > 0 ? r.detail : r.err);
  }
  const rec: Record<string, Object> | null = objOf(JSON.parse(r.resp.text));
  if (rec !== null) {
    out.worker = strOf(rec, 'worker', worker);
    out.container = strOf(rec, 'container', out.container);
    out.jobId = strOrNull(rec, 'job_id');
    out.state = recOf(rec['state']);
    out.pending = recOf(rec['pending']);
  }
  return out;
}

// ---------- 纯函数（插件 RuntimeUpgradePanel.tsx / VersionTablePicker.tsx 移植） ----------

// semver 比较（前 4 段数字；相等时带字母者低——预发布低于正式版）
export function compareVersions(a: string, b: string): number {
  const pa: string[] = a.replace(/^[v=]+/, '').split(/[.+\-]/);
  const pb: string[] = b.replace(/^[v=]+/, '').split(/[.+\-]/);
  for (let i: number = 0; i < 4; i++) {
    const x: number = i < pa.length ? (parseInt(pa[i], 10) || 0) : 0;
    const y: number = i < pb.length ? (parseInt(pb[i], 10) || 0) : 0;
    if (x !== y) {
      return x < y ? -1 : 1;
    }
  }
  const aLetter: boolean = /[A-Za-z]/.test(a);
  const bLetter: boolean = /[A-Za-z]/.test(b);
  if (aLetter !== bLetter) {
    return aLetter ? -1 : 1;
  }
  return 0;
}

// 作业状态 → 消息变体（插件 jobStateVariant：success/error/warning/processing/default）
export function jobStateVariant(state: string): string {
  if (state === 'success') {
    return 'success';
  }
  if (state === 'rolled_back' || state === 'rollback_failed' || state === 'precheck_failed' || state === 'failed') {
    return 'error';
  }
  if (state === 'recovering') {
    return 'warning';
  }
  if (state === 'running' || state === 'installing' || state === 'boot-check-passed') {
    return 'processing';
  }
  return 'default';
}

// 大版本号（第一个数字段；非法→0，插件 majorOf 逐值）
export function majorOf(v: string): number {
  const first: string = v.replace(/^[v=]+/, '').split(/[.+\-]/)[0];
  const n: number = parseInt(first, 10);
  return isNaN(n) ? 0 : n;
}

// 升级兼容性判定结果（插件 assessUpgradeCompat 返回形状逐值）
export class UpgradeCompat {
  // 'same' | 'downgrade' | 'cross-major' | 'upgrade' | 'unknown'
  kind: string = 'unknown';
  fromMajor: number = 0;
  toMajor: number = 0;
}

// 升级兼容性本地判断（插件逐值，单 worker + 批量共用）：
// same=目标与当前同版（禁升）；downgrade=目标低于当前（红警告+确认带警告）；
// cross-major=目标更高但大版本号不同（黄警告）；upgrade=常规升级；
// unknown=当前版未知（不判断）
export function assessUpgradeCompat(current: string | null, target: string): UpgradeCompat {
  const out: UpgradeCompat = new UpgradeCompat();
  const tg: string = target.trim();
  if (current === null || tg.length === 0) {
    return out;
  }
  const c: number = compareVersions(current, tg);
  if (c === 0) {
    out.kind = 'same';
    return out;
  }
  if (c > 0) {
    out.kind = 'downgrade';
    return out;
  }
  const fm: number = majorOf(current);
  const tm: number = majorOf(tg);
  if (fm !== tm) {
    out.kind = 'cross-major';
    out.fromMajor = fm;
    out.toMajor = tm;
    return out;
  }
  out.kind = 'upgrade';
  return out;
}

// 预发布检测（后端 _is_prerelease 逐值：任一分段命中预发布 tag）
const PRE_TAG_RE: RegExp = /^\d*(?:a|alpha|b|beta|c|rc|dev|pre|preview)\d*$/i;

export function isPrerelease(v: string): boolean {
  const segs: string[] = v.split(/[.\-+]/);
  for (const s of segs) {
    if (PRE_TAG_RE.test(s)) {
      return true;
    }
  }
  return false;
}

// 体积人读化（插件 fmtSize 逐值）
export function fmtSize(n: number): string {
  if (n <= 0) {
    return '—';
  }
  if (n < 1024) {
    return `${n} B`;
  }
  if (n < 1048576) {
    return `${(n / 1024).toFixed(0)} KB`;
  }
  return `${(n / 1024 / 1024).toFixed(1)} MB`;
}

// 镜像 tag（repo:tag → tag；无 tag = 仓库名；'' → ''）
export function imageTag(image: string): string {
  if (image.length === 0) {
    return '';
  }
  const slashIdx: number = image.lastIndexOf('/');
  const namePart: string = slashIdx >= 0 ? image.slice(slashIdx + 1) : image;
  const colonIdx: number = namePart.lastIndexOf(':');
  return colonIdx > 0 ? namePart.slice(colonIdx + 1) : namePart;
}

// ---------- 进度相位可读化（state/pending JSON → 标签/颜色/详情行，不裸 JSON） ----------

// state 相位字段（runner 约定 key = 'state'；缺失 = 空串 = 继续轮询）
export function statePhase(state: Record<string, Object> | null): string {
  if (state === null) {
    return '';
  }
  return strOf(state, 'state', '');
}

export function upgradeStateLabel(state: string): Resource {
  if (state === 'success') {
    return $r('app.string.at_upgrade_state_success');
  }
  if (state === 'rolled_back') {
    return $r('app.string.at_upgrade_state_rolled_back');
  }
  if (state === 'rollback_failed') {
    return $r('app.string.at_upgrade_state_rollback_failed');
  }
  if (state === 'precheck_failed') {
    return $r('app.string.at_upgrade_state_precheck_failed');
  }
  if (state === 'failed') {
    return $r('app.string.at_upgrade_state_failed');
  }
  if (state === 'recovering') {
    return $r('app.string.at_upgrade_state_recovering');
  }
  if (state === 'running') {
    return $r('app.string.at_upgrade_state_running');
  }
  if (state === 'installing') {
    return $r('app.string.at_upgrade_state_installing');
  }
  if (state === 'boot-check-passed') {
    return $r('app.string.at_upgrade_state_boot_check');
  }
  return $r('app.string.at_upgrade_state_default');
}

// 终态五值分色：success 绿 / rolled_back 橙 / rollback_failed·precheck_failed·failed 红；
// 进行中蓝；未知灰
export function upgradeStateColor(state: string): Resource {
  if (state === 'success') {
    return $r('app.color.status_success');
  }
  if (state === 'rolled_back' || state === 'recovering') {
    return $r('app.color.status_warning');
  }
  if (state === 'rollback_failed' || state === 'precheck_failed' || state === 'failed') {
    return $r('app.color.status_error');
  }
  if (state === 'running' || state === 'installing' || state === 'boot-check-passed') {
    return $r('app.color.stat_running');
  }
  return $r('app.color.text_tertiary');
}

// 进度详情行：只取 string 字段（state 2 行 + pending 2 行 + pending.raw 兜底 1 行），
// 每行 ≤120 字符——进度相位可读化，不裸 JSON
export function stateText(result: UpgradeStatusResult): string[] {
  const lines: string[] = [];
  const st: Record<string, Object> | null = result.state;
  if (st !== null) {
    // 'note' 首位=插件 jobNoteOf 口径：预检详情/回滚原因优先于通用 detail 展示
    const stKeys: string[] = ['note', 'detail', 'message', 'error', 'warning'];
    for (const key of stKeys) {
      const v: Object = st[key];
      if (typeof v === 'string' && (v as string).length > 0 && lines.length < 2) {
        lines.push(truncateStr(v as string, 120));
      }
    }
  }
  const pd: Record<string, Object> | null = result.pending;
  if (pd !== null) {
    const pdKeys: string[] = ['stage', 'step', 'phase', 'message', 'detail'];
    for (const key of pdKeys) {
      const v: Object = pd[key];
      if (typeof v === 'string' && (v as string).length > 0 && lines.length < 4) {
        lines.push(truncateStr(v as string, 120));
      }
    }
    if (lines.length < 4) {
      const raw: string = strOf(pd, 'raw', '');
      if (raw.length > 0) {
        lines.push(truncateStr(raw, 120));
      }
    }
  }
  return lines;
}

function truncateStr(s: string, max: number): string {
  return s.length > max ? `${s.slice(0, max)}…` : s;
}

// ---------- 批量升级：worker 目录（团队分组）+ 四道门预检 + n 车道并发池 ----------

// worker 目录条目（来源 Controller /api/v1/workers?limit=200；
// name/team/runtime 字段形状与 AtLocalTeamFiles.tfTeamWorkers 消费的同端点一致）
export class UpgradeWorkerDir {
  name: string = '';
  team: string = '';
  runtime: string = '';
}

// checker 四道门单门结果（版本解析 / 依赖钉定 / 兼容补丁 / 可选依赖）
export class UpgradeCheckGate {
  name: string = '';
  ok: boolean = false;
  detail: string = '';
}

// GET /upgrade/check?worker&version 完整 gate 检查（插件 upgrade_api.py upgrade_check）
// available=false = CHECKER_MISSING 404（镜像 <1.2.5）→ UI 视为「预检不可用」，不判失败
export class UpgradeCheckResult {
  worker: string = '';
  container: string = '';
  version: string = '';
  available: boolean = false;
  overall: string = '';          // PASS / FAIL
  exitCode: number = 0;
  gates: UpgradeCheckGate[] = [];
  raw: string = '';              // checker 输出无法解析 JSON 时的原文兜底
  error: string = '';            // 请求异常消息（空 = 正常或不可用）
}

const U_CHECK_READ_MS: number = 120000;  // 插件 checker timeout=120.0（verify=0 同值）
const U_WORKERS_READ_MS: number = 30000; // worker 目录读（versions 同值）

// 批量执行并发上限（防压容器；任务书口径 ≤2）
export const U_BATCH_CONCURRENCY: number = 2;

// GET /api/v1/workers?limit=200 —— worker 目录（团队分组数据源）。
// 信封形状同 AtLocalTeamFiles.tfTeamWorkers：workers 非空优先，否则 items，裸数组兜底。
export async function fetchUpgradeWorkers(conn: AtConnection): Promise<UpgradeWorkerDir[]> {
  const token: string = l1Token(conn);
  const r: CtlOutcome = await upgradeCtl(conn, token, '/api/v1/workers', 'limit=200',
    http.RequestMethod.GET, null, null, U_WORKERS_READ_MS);
  if (r.code === 404) {
    return [];
  }
  if (!r.ok || r.resp === null) {
    throw new AtRequestError(r.detail.length > 0 ? r.detail : r.err);
  }
  const out: UpgradeWorkerDir[] = [];
  let arr: Object[] = [];
  try {
    const top: Object = JSON.parse(r.resp.text.length > 0 ? r.resp.text : '[]');
    const topRec: Record<string, Object> | null = objOf(top);
    if (topRec !== null) {
      const w: Object[] = arrOf(topRec, 'workers');
      arr = w.length > 0 ? w : arrOf(topRec, 'items');
    } else if (Array.isArray(top)) {
      arr = top as Object[];
    }
  } catch (e) {
    arr = [];
  }
  for (const item of arr) {
    const rec: Record<string, Object> | null = recOf(item);
    if (rec === null) {
      continue;
    }
    const d: UpgradeWorkerDir = new UpgradeWorkerDir();
    d.name = strOf(rec, 'name', '');
    d.team = strOf(rec, 'team', '');
    d.runtime = strOf(rec, 'runtime', '');
    if (d.name.length > 0) {
      out.push(d);
    }
  }
  return out;
}

// GET /upgrade/check?worker=X&version=V（120s，插件同值）—— 四道门预检。
// 404 = CHECKER_MISSING（镜像 <1.2.5）→ available=false；
// check=null（checker 输出无法解析）→ overall=FAIL + raw 兜底（插件 raw=text[:2000]）。
export async function fetchUpgradeCheck(conn: AtConnection, worker: string, version: string): Promise<UpgradeCheckResult> {
  const res: UpgradeCheckResult = new UpgradeCheckResult();
  res.worker = worker;
  res.container = `agentteams-worker-${worker}`;
  res.version = version;
  const token: string = l1Token(conn);
  const query: string = `worker=${quote(worker, '')}&version=${quote(version, '')}`;
  let r: CtlOutcome;
  try {
    r = await upgradeCtl(conn, token, '/upgrade/check', query,
      http.RequestMethod.GET, null, null, U_CHECK_READ_MS);
  } catch (e) {
    res.error = (e as Error).message;
    return res;
  }
  if (r.code === 404) {
    res.available = false;
    return res;
  }
  if (!r.ok || r.resp === null) {
    res.error = r.detail.length > 0 ? r.detail : r.err;
    return res;
  }
  res.available = true;
  let body: Record<string, Object> | null = null;
  try {
    body = objOf(JSON.parse(r.resp.text));
  } catch (e) {
    body = null;
  }
  if (body === null) {
    res.overall = 'FAIL';
    res.raw = r.resp !== null && r.resp.text.length > 0 ? r.resp.text.slice(0, 500) : '';
    return res;
  }
  const chk: Record<string, Object> | null = recOf(body['check']);
  if (chk === null) {
    res.overall = 'FAIL';
    res.raw = strOf(body, 'raw', '');
    return res;
  }
  res.overall = strOf(chk, 'overall', '');
  res.exitCode = numOf(chk, 'exit_code', 0);
  const gateArr: Object[] = arrOf(chk, 'checks');
  for (const gItem of gateArr) {
    const gRec: Record<string, Object> | null = recOf(gItem);
    if (gRec === null) {
      continue;
    }
    const gate: UpgradeCheckGate = new UpgradeCheckGate();
    gate.name = strOf(gRec, 'name', '');
    gate.ok = boolOf(gRec, 'ok', false);
    // 证据文案：checker 字段名不固定，按 detail/message/reason 顺序取首个非空
    gate.detail = strOf(gRec, 'detail', '');
    if (gate.detail.length === 0) {
      gate.detail = strOf(gRec, 'message', '');
    }
    if (gate.detail.length === 0) {
      gate.detail = strOf(gRec, 'reason', '');
    }
    gate.detail = gate.detail.length > 200 ? `${gate.detail.slice(0, 200)}…` : gate.detail;
    res.gates.push(gate);
  }
  return res;
}

// n 车道并发池（AtLocalOps.gatherPool 同构：JS 单线程 next++ 无竞态）。
// cap = 最大并行数；每个目标独立执行，单个失败不影响其余（fn 内自行吞错）。
export async function upgradePool(names: string[], cap: number,
  fn: (name: string, index: number) => Promise<void>): Promise<void> {
  const n: number = names.length;
  if (n === 0) {
    return;
  }
  const laneCount: number = Math.max(1, Math.min(cap, n));
  let next: number = 0;
  const lanes: Promise<void>[] = [];
  for (let l: number = 0; l < laneCount; l++) {
    const lane: Promise<void> = (async (): Promise<void> => {
      for (;;) {
        const i: number = next;
        next = next + 1;
        if (i >= n) {
          return;
        }
        await fn(names[i], i);
      }
    })();
    lanes.push(lane);
  }
  await Promise.all(lanes);
}
