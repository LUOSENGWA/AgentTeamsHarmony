/*
 * 运维（Ops）数据层 —— 对齐 Web components/OpsPanel.tsx 的取数契约：
 *   - GET /controller/api/v1/status   集群状态（自由形态对象，逐条渲染键值卡）
 *   - GET /docker-logs/{comp}?tail=300 组件日志（15s 轮询，静默失败保旧内容）
 * SGLang 负载取数不在这里（AtData.fetchSglangLoads 单一源，首页卡与运维页共用）。
 * status/日志经本地插件代理（doAtRequest），与 Web requestJson 同一契约；
 * 集群版本卡（fetchClusterInfo）走客户端直拨 Controller（AtNodeVersion 同款链）。
 */

import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from './ConnectionService';
import { AtAddress, AtConnection } from './ConnectionStore';
import { objOf, strOf, arrOf, boolOf } from './JsonUtil';
import {
  DialResult, httpOnce, quote, baseUrlOf, headersForUrl,
  orderedAddresses, markWorking, classifyError, utf8FromBytes, effectiveControllerToken
} from './local/AtLocalCore';
import { t, tf } from './I18n';

// 组件日志行（Web LogLine；UI 只消费 level 着色 + message）
export class LogLine {
  timestamp: string = '';
  level: string = 'info';
  message: string = '';
}

function pad2(n: number): string {
  return `${n}`.padStart(2, '0');
}

// 本地时间 HH:MM:SS（Web formatTimeOfDay 等价）
export function timeOfDay(ms: number): string {
  const d: Date = new Date(ms);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}`;
}

// 日志行时间：ISO → 本地 MM-DD HH:MM:SS；解析失败退 ISO 原串 11..19 位（与 Web fmtLogTime 一致）
export function logTimeOf(iso: string): string {
  const ms: number = Date.parse(iso);
  if (isNaN(ms)) {
    return iso.length >= 19 ? iso.slice(11, 19) : iso;
  }
  const d: Date = new Date(ms);
  return `${pad2(d.getMonth() + 1)}-${pad2(d.getDate())} ${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}`;
}

// 集群状态：自由形态顶层对象（键值卡逐条渲染）；空响应返回 null
export async function fetchClusterStatus(conn: AtConnection): Promise<Record<string, Object> | null> {
  const resp: http.HttpResponse = await doAtRequest('/api/v1/status', http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  if (Object.keys(data).length === 0) {
    return null;
  }
  return data;
}

// 组件日志（tail=300，与 Web 一致）；失败抛错由页面区分静默/手动
export async function fetchDockerLogs(conn: AtConnection, component: string): Promise<LogLine[]> {
  const path: string = `/docker-logs/${encodeURIComponent(component)}?tail=300`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const rawLines: Object = data['lines'];
  const out: LogLine[] = [];
  if (Array.isArray(rawLines)) {
    for (const item of rawLines as Object[]) {
      const rec: Record<string, Object> | null = objOf(item);
      if (rec === null) {
        continue;
      }
      const line: LogLine = new LogLine();
      line.timestamp = strOf(rec, 'timestamp', '');
      line.level = strOf(rec, 'level', 'info');
      line.message = strOf(rec, 'message', '');
      out.push(line);
    }
  }
  return out;
}

// ---------- 集群版本卡（正源插件 cluster_info_api.py，客户端直拨移植） ----------
//
// 两个版本概念（与插件 payload 同字段）：
//   - AgentTeams 版本 = agentteams-controller 容器镜像 tag（GET /docker/v1.41/containers/json
//     ?all=true，Names lstrip('/') 后精确匹配容器名；tag = 最后 '/' 后段再取 ':' 后段，去 v 前缀）。
//     不在此卡取 GET /api/v1/version——控制器版本行由 fetchControllerVersion
//     单独展示（状态卡）；本卡展示镜像 tag，/api/v1/version 不提供该信息（源码构建恒 "dev"）。
//   - Higress 版本 = Controller 容器内 exec 探测（/etc/higress_version 文件优先，
//     $HIGRESS_VERSION 环境变量兜底）；探测输出首行=来源(file|env)、次行=版本。
// 直拨口径与 AtNodeVersion 同款（orderedAddresses failover 环、Bearer token、
// 200/<500 停手透传、>=500 换址、markWorking）。降级不抛错（插件「HTTP 恒 200，
// 失败字段 null」口径）：拿不到 → 对应版本 null（Higress 附 error 原因）。
// L1 only：无管理员 token 直接抛错（页面侧 catch 后静默降级 cluster=null）。
// 结果 10min 缓存 + in-flight 去重（慢变事实，页面不进轮询，仅进页 + 手动刷新）。

const CLUSTER_TTL_MS: number = 600000;   // 集群版本缓存 10min（插件 _CACHE_TTL=600s 同款）
const CCT_READ_MS: number = 20000;       // 容器清单 / exec 建读超时
const CEXEC_READ_MS: number = 25000;     // exec start 读超时
const CCONNECT_MS: number = 30000;

// Higress 探测命令（插件 _HIGRESS_PROBE_CMD 逐字一致）：文件优先，env 兜底；
// 输出两行 = 来源(file|env) + 版本
const HIGRESS_PROBE_CMD: string =
  "if [ -f /etc/higress_version ]; then printf 'file\\n'; " +
  "cat /etc/higress_version; " +
  "else v=${HIGRESS_VERSION:-}; " +
  "[ -n \"$v\" ] && printf 'env\\n%s\\n' \"$v\"; fi";

// 集群版本载荷（版本拿不到 = null，UI 显「—」）
export class ClusterInfo {
  agentteamsVersion: string | null = null;
  higressVersion: string | null = null;
  higressSource: string = '';    // 'file' | 'env'（版本非 null 时有值）
  higressError: string = '';     // 版本 null 时的原因（成功时 ''）
  probedAt: number = 0;          // epoch 秒
}

class ClusterCtlOutcome {
  code: number = 0;
  resp: DialResult | null = null;
  err: string = '';
}

class HigressProbeOutcome {
  version: string | null = null;
  source: string = '';
  error: string = '';
}

class ClusterCacheEntry {
  ts: number = 0;
  payload: ClusterInfo = new ClusterInfo();
}

let clusterCache: ClusterCacheEntry | null = null;
let clusterInflight: Promise<ClusterInfo> | null = null;
// 账号/连接代际号：resetAtOpsCaches 递增；旧代际在途探测不得回写缓存
let atOpsGen: number = 0;

// 账号切换/登出：清集群版本 / 控制器版本缓存（部署相关，切控制器后不得复用）
export function resetAtOpsCaches(): void {
  atOpsGen++;
  clusterCache = null;
  clusterInflight = null;
  ctlVersionCache = null;
  ctlVersionInflight = null;
}

// controller 地址 failover GET（AtNodeVersion ctlGet 同款：200/<500 停手、5xx 换址）
async function clusterCtlGet(conn: AtConnection, token: string, path: string, query: string,
  readMs: number): Promise<ClusterCtlOutcome> {
  const out: ClusterCtlOutcome = new ClusterCtlOutcome();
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
        method: http.RequestMethod.GET,
        body: null,
        rawBody: null,
        contentType: null,
        headers: h,
        connectMs: CCONNECT_MS,
        readMs: readMs,
        binary: false
      });
      if (resp.code === 200) {
        out.code = resp.code;
        out.resp = resp;
        markWorking('controller', baseUrlOf(base));
        return out;
      }
      if (resp.code < 500) {
        out.code = resp.code;
        out.resp = resp;
        return out;
      }
      lastErr = `Controller ${resp.code}`;
    } catch (e) {
      lastErr = tf($r('app.string.at_node_req_failed'), classifyError(e as Error));
    }
  }
  out.err = lastErr;
  return out;
}

// 镜像引用 → 版本 tag（AtNodeVersion imageTagV 同款：无 tag → ''，去 v 前缀）
function clusterImageTagV(image: string): string {
  if (image.length === 0) {
    return '';
  }
  const slash: number = image.lastIndexOf('/');
  const rest: string = image.slice(slash >= 0 ? slash + 1 : 0);
  const i: number = rest.lastIndexOf(':');
  if (i <= 0) {
    return '';
  }
  let tag: string = rest.slice(i + 1);
  while (tag.length > 0 && tag.charAt(0) === 'v') {
    tag = tag.slice(1);
  }
  return tag;
}

// AgentTeams 版本 = agentteams-controller 容器镜像 tag（插件 _controller_image_tag 同款；
// 未找到容器 → null）
async function controllerImageTag(conn: AtConnection, token: string): Promise<string | null> {
  const r: ClusterCtlOutcome = await clusterCtlGet(conn, token, '/docker/v1.41/containers/json', 'all=true', CCT_READ_MS);
  if (r.code !== 200 || r.resp === null) {
    return null;
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(r.resp.text);
  } catch (e) {
    return null;
  }
  if (!Array.isArray(parsed)) {
    return null;
  }
  for (const item of parsed as Object[]) {
    if (item === null || typeof item !== 'object') {
      continue;
    }
    const rec: Record<string, Object> = item as Record<string, Object>;
    const namesRaw: Object = rec['Names'];
    if (!Array.isArray(namesRaw)) {
      continue;
    }
    const names: string[] = [];
    for (const n of namesRaw as Object[]) {
      if (typeof n === 'string') {
        names.push(n.replace(/^\//, ''));
      }
    }
    if (names.indexOf('agentteams-controller') < 0) {
      continue;
    }
    const img: Object = rec['Image'];
    if (typeof img !== 'string') {
      continue;
    }
    const tag: string = clusterImageTagV(img);
    return tag.length > 0 ? tag : null;
  }
  return null;
}

// docker exec 流解码（插件 _parse_exec_stream 完整多帧版）：
//   < 8 字节 = 代理裸文本，整段即输出；
//   8 字节帧头（byte0=流类型，bytes4-7=载荷长度 big-endian）+ 载荷，逐帧拼接；
//   恰好 8 字节 = 头后无载荷（空输出）；帧后残余字节按裸文本追加
function parseExecStream(raw: Uint8Array): string {
  if (raw.length < 8) {
    const copyBuf: ArrayBuffer = new ArrayBuffer(raw.length);
    new Uint8Array(copyBuf).set(raw);
    return utf8FromBytes(copyBuf);
  }
  const parts: Uint8Array[] = [];
  let i: number = 0;
  while (i + 8 <= raw.length) {
    const ln: number = ((raw[i + 4] << 24) | (raw[i + 5] << 16) | (raw[i + 6] << 8) | raw[i + 7]) >>> 0;
    i += 8;
    if (ln === 0) {
      continue;
    }
    parts.push(raw.subarray(i, i + ln));
    i += ln;
  }
  if (i < raw.length) {
    parts.push(raw.subarray(i));
  }
  let total: number = 0;
  for (const p of parts) {
    total += p.length;
  }
  // subarray 共享父 buffer（byteOffset≠0）——拷出独立 ArrayBuffer 再解码
  const copyBuf: ArrayBuffer = new ArrayBuffer(total);
  let off: number = 0;
  for (const p of parts) {
    new Uint8Array(copyBuf).set(p, off);
    off += p.length;
  }
  return utf8FromBytes(copyBuf);
}

// Higress 版本 exec 探测（插件 _higress_version 同款：403/404 确定性停手，
// 其余失败换址；输出首行=来源、次行=版本，非法 → (null,'','')）
async function probeHigressVersion(conn: AtConnection, token: string): Promise<HigressProbeOutcome> {
  const out: HigressProbeOutcome = new HigressProbeOutcome();
  const bases: AtAddress[] = orderedAddresses(conn, 'controller');
  if (bases.length === 0) {
    out.error = t($r('app.string.at_local_ctl_addr_missing'));
    return out;
  }
  let lastErr: string = '';
  for (const base of bases) {
    const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const authH: Record<string, string> = headersForUrl(baseUrlOf(base), conn);
    for (const k of Object.keys(authH)) {
      h[k] = authH[k];
    }
    try {
      const cmd: string[] = ['sh', '-c', HIGRESS_PROBE_CMD];
      const execBody: Record<string, Object> = {
        'Cmd': cmd,
        'AttachStdout': true,
        'AttachStderr': true
      };
      const r1 = await httpOnce({
        url: `${baseUrlOf(base)}/docker/v1.41/containers/agentteams-controller/exec`,
        method: http.RequestMethod.POST,
        body: JSON.stringify(execBody),
        rawBody: null,
        contentType: 'application/json',
        headers: h,
        connectMs: CCONNECT_MS,
        readMs: CCT_READ_MS,
        binary: false
      });
      if (r1.code === 403 || r1.code === 404) {
        out.error = `Docker API ${r1.code}`;
        return out;
      }
      if (r1.code !== 200 && r1.code !== 201) {
        lastErr = `Docker API ${r1.code}`;
        continue;
      }
      const eidRec: Record<string, Object> = JSON.parse(r1.text) as Record<string, Object>;
      const eid: string = typeof eidRec['Id'] === 'string' ? eidRec['Id'] as string : '';
      if (eid.length === 0) {
        lastErr = t($r('app.string.at_node_exec_no_id'));
        continue;
      }
      const startBody: Record<string, boolean> = { 'Detach': false, 'Tty': false };
      const r2 = await httpOnce({
        url: `${baseUrlOf(base)}/docker/v1.41/exec/${quote(eid, '')}/start`,
        method: http.RequestMethod.POST,
        body: JSON.stringify(startBody),
        rawBody: null,
        contentType: 'application/json',
        headers: h,
        connectMs: CCONNECT_MS,
        readMs: CEXEC_READ_MS,
        binary: true
      });
      if (r2.code !== 200) {
        lastErr = `exec start ${r2.code}`;
        continue;
      }
      markWorking('controller', baseUrlOf(base));
      const raw: Uint8Array = r2.bytes !== null ? new Uint8Array(r2.bytes) : new Uint8Array(0);
      const text: string = parseExecStream(raw);
      const lines: string[] = [];
      for (const ln of text.split('\n')) {
        const s: string = ln.trim();
        if (s.length > 0) {
          lines.push(s);
        }
      }
      if (lines.length === 0) {
        return out;
      }
      const source: string = lines[0];
      const version: string = lines.length > 1 ? lines[1] : '';
      if (source !== 'file' && source !== 'env') {
        return out;
      }
      if (version.length === 0) {
        return out;
      }
      out.version = version;
      out.source = source;
      return out;
    } catch (e) {
      lastErr = tf($r('app.string.at_node_probe_failed_fmt'), classifyError(e as Error));
    }
  }
  out.error = lastErr.length > 0 ? lastErr : t($r('app.string.at_node_probe_failed'));
  return out;
}

/**
 * 集群版本（AgentTeams 镜像 tag + Higress 探测）。
 * 抛错：无 L1 token（页面 catch 静默降级）；探测失败不抛（版本 null + 原因）。
 * refresh=false 且 10min 内有缓存 → 直接返回缓存。
 */
export async function fetchClusterInfo(conn: AtConnection, refresh: boolean): Promise<ClusterInfo> {
  // 有效认证（identity ok → Matrix token；旧控制器/单操作员 → 管理员 token 回退）
  const token: string = effectiveControllerToken(conn);
  if (token.length === 0) {
    throw new Error(t($r('app.string.at_ops_need_l1')));
  }
  if (!refresh && clusterCache !== null && Date.now() - clusterCache.ts < CLUSTER_TTL_MS) {
    return clusterCache.payload;
  }
  if (clusterInflight !== null) {
    return clusterInflight;
  }
  const gen: number = atOpsGen;
  const job: Promise<ClusterInfo> = (async (): Promise<ClusterInfo> => {
    try {
      const atVersion: string | null = await controllerImageTag(conn, token);
      const hg: HigressProbeOutcome = await probeHigressVersion(conn, token);
      const out: ClusterInfo = new ClusterInfo();
      out.agentteamsVersion = atVersion;
      out.higressVersion = hg.version;
      out.higressSource = hg.version !== null ? hg.source : '';
      out.higressError = hg.version !== null ? '' : hg.error;
      out.probedAt = Date.now() / 1000;
      const entry: ClusterCacheEntry = new ClusterCacheEntry();
      entry.ts = Date.now();
      entry.payload = out;
      if (gen === atOpsGen) {
        clusterCache = entry;
      }
      return out;
    } finally {
      if (gen === atOpsGen) {
        clusterInflight = null;
      }
    }
  })();
  clusterInflight = job;
  return job;
}

// ---------- 编码执行记录（只读；契约 = 控制器 internal/server/coding_runs.go） ----------
//
// GET /controller/api/v1/coding-runs
//   → JSON 数组（控制器侧 cap 200），行字段与 codingRun 结构体 1:1：
//   task_id / run 必有；team / cli / worker / status / started_at / ended_at
//   为 omitempty；exit_code / log_bytes 为指针字段（0 是合法值须显示，键缺 = 未知）。
//   新控制器 List 恒回 200（空数组合法）；404 = 旧控制器无此路由 → UI 按
//   「升级后自动开放」空态处理（无需探知 404：只可能出现在详情端点）。
// GET /controller/api/v1/coding-runs/{taskID}/runs/{run}?format=json[&team=]
//   → codingRunDetail 包络（meta / input / output）；详情按需拉取、不缓存
//   （transcript 可能较大，缓存收益为负）。
// 时间口径（与控制器注释一致）：started_at 为 wrapper 写入的 UTC，仅当记录
// 携带时才出现；run 文件名是容器本地钟、时区不可知——原样展示，不转义不伪造。

// 指针字段（exit_code / log_bytes）：键缺 = null（未知），0 是合法值须保留
function intOrNull(o: Record<string, Object>, key: string): number | null {
  const v: Object = o[key];
  return typeof v === 'number' ? v as number : null;
}

// 列表行（codingRun 结构体；字段 tokens/receipt/worktree/branch
// 与 Web api/domains/upgrade.ts CodingRun 接口逐一对账，旧控制器无键 = 零值降级）
export class CodingRun {
  taskID: string = '';
  run: string = '';
  team: string = '';
  cli: string = '';
  worker: string = '';
  status: string = '';
  startedAt: string = '';
  endedAt: string = '';
  exitCode: number | null = null;
  logBytes: number | null = null;
  tokens: number | null = null;
  receipt: string = '';
  worktree: string = '';
  branch: string = '';
}

export class CodingRunDetailMeta {
  cli: string = '';
  worker: string = '';
  runner: string = '';
  status: string = '';
  reason: string = '';
  exitCode: number | null = null;
  startedAt: string = '';
  endedAt: string = '';
  logBytes: number | null = null;
  tokens: number | null = null;
  receipt: string = '';
  worktree: string = '';
  branch: string = '';
}

export class CodingRunDetailInput {
  promptSummary: string = '';
  prompt: string = '';
  promptAvailable: boolean = false;
}

export class CodingRunDetailOutput {
  transcript: string = '';
  status: string = '';
  exitCode: number | null = null;
}

// ?format=json 详情包络（codingRunDetail 结构体）
export class CodingRunDetail {
  taskID: string = '';
  run: string = '';
  team: string = '';
  meta: CodingRunDetailMeta = new CodingRunDetailMeta();
  input: CodingRunDetailInput = new CodingRunDetailInput();
  output: CodingRunDetailOutput = new CodingRunDetailOutput();
}

// 404 判定：本模块非 2xx 统一抛 "HTTP {code}"，列表端点 404 = 旧控制器无路由
export function isNotFoundErr(e: Error): boolean {
  return e instanceof AtRequestError && e.message === 'HTTP 404';
}

export async function fetchCodingRuns(conn: AtConnection): Promise<CodingRun[]> {
  const resp: http.HttpResponse = await doAtRequest('/api/v1/coding-runs', http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const raw: Object = resp.result;
  let items: Object[] = [];
  if (Array.isArray(raw)) {
    items = raw as Object[];
  } else {
    // 宽容 {runs: [...]} 包络形态（Web list 端同样兼容两种形态）
    const rec: Record<string, Object> | null = objOf(raw);
    if (rec !== null) {
      items = arrOf(rec, 'runs');
    }
  }
  const out: CodingRun[] = [];
  for (const item of items) {
    const rec: Record<string, Object> | null = objOf(item);
    if (rec === null) {
      continue;
    }
    const r: CodingRun = new CodingRun();
    r.taskID = strOf(rec, 'task_id', '');
    r.run = strOf(rec, 'run', '');
    if (r.taskID.length === 0 || r.run.length === 0) {
      continue;   // 基础字段缺失 = 畸形行（控制器侧同样跳过无 run 名的索引行）
    }
    r.team = strOf(rec, 'team', '');
    r.cli = strOf(rec, 'cli', '');
    r.worker = strOf(rec, 'worker', '');
    r.status = strOf(rec, 'status', '');
    r.startedAt = strOf(rec, 'started_at', '');
    r.endedAt = strOf(rec, 'ended_at', '');
    r.exitCode = intOrNull(rec, 'exit_code');
    r.logBytes = intOrNull(rec, 'log_bytes');
    r.tokens = intOrNull(rec, 'tokens');
    r.receipt = strOf(rec, 'receipt', '');
    r.worktree = strOf(rec, 'worktree', '');
    r.branch = strOf(rec, 'branch', '');
    out.push(r);
  }
  return out;
}

export async function fetchCodingRunDetail(conn: AtConnection, taskID: string, run: string,
  team: string): Promise<CodingRunDetail> {
  let path: string =
    `/controller/api/v1/coding-runs/${encodeURIComponent(taskID)}/runs/${encodeURIComponent(run)}?format=json`;
  if (team.length > 0) {
    path += `&team=${encodeURIComponent(team)}`;
  }
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: CodingRunDetail = new CodingRunDetail();
  out.taskID = strOf(data, 'task_id', taskID);
  out.run = strOf(data, 'run', run);
  out.team = strOf(data, 'team', '');
  // meta 无记录时是空对象（降级，不是错误）→ 缺字段由 UI 回退列表行字段
  const meta: Record<string, Object> | null = objOf(data['meta']);
  if (meta !== null) {
    out.meta.cli = strOf(meta, 'cli', '');
    out.meta.worker = strOf(meta, 'worker', '');
    out.meta.runner = strOf(meta, 'runner', '');
    out.meta.status = strOf(meta, 'status', '');
    out.meta.reason = strOf(meta, 'reason', '');
    out.meta.exitCode = intOrNull(meta, 'exit_code');
    out.meta.startedAt = strOf(meta, 'started_at', '');
    out.meta.endedAt = strOf(meta, 'ended_at', '');
    out.meta.logBytes = intOrNull(meta, 'log_bytes');
    out.meta.tokens = intOrNull(meta, 'tokens');
    out.meta.receipt = strOf(meta, 'receipt', '');
    out.meta.worktree = strOf(meta, 'worktree', '');
    out.meta.branch = strOf(meta, 'branch', '');
  }
  const input: Record<string, Object> | null = objOf(data['input']);
  if (input !== null) {
    out.input.promptSummary = strOf(input, 'prompt_summary', '');
    out.input.prompt = strOf(input, 'prompt', '');
    out.input.promptAvailable = boolOf(input, 'prompt_available', false);
  }
  const output: Record<string, Object> | null = objOf(data['output']);
  if (output !== null) {
    out.output.transcript = strOf(output, 'transcript', '');
    out.output.status = strOf(output, 'status', '');
    out.output.exitCode = intOrNull(output, 'exit_code');
  }
  return out;
}

// ---------- 控制器服务版本（GET /api/v1/version） ----------
//
// 控制器 http.go 对 /api/v1/version 与 /status 挂同一鉴权（标准 Bearer，
// 不要求 L1 管理员 token）→ 走本地代理 doAtRequest（与 /status 同链路），
// 无需客户端直拨。响应 {controller, kubeMode}（status_handler.go 的
// VersionResponse 结构）：controller 为控制器二进制自报版本
// （源码构建恒为 "dev"，照实展示）。
// 慢变事实：10min 缓存 + in-flight 去重（与 fetchClusterInfo 同口径，
// 但不设 L1 门、不并入其取数链）；页面仅进页 + 手动刷新，不进轮询。
// 失败抛错由页面静默降级（版本行显「—」）。

const CVER_TTL_MS: number = 600000;   // 控制器服务版本缓存 10min（与集群版本同口径）

export class ControllerVersion {
  controller: string = '';
  kubeMode: string = '';
}

class ControllerVersionEntry {
  ts: number = 0;
  payload: ControllerVersion = new ControllerVersion();
}

let ctlVersionCache: ControllerVersionEntry | null = null;
let ctlVersionInflight: Promise<ControllerVersion> | null = null;

export async function fetchControllerVersion(conn: AtConnection, refresh: boolean): Promise<ControllerVersion> {
  if (!refresh && ctlVersionCache !== null && Date.now() - ctlVersionCache.ts < CVER_TTL_MS) {
    return ctlVersionCache.payload;
  }
  if (ctlVersionInflight !== null) {
    return ctlVersionInflight;
  }
  const gen: number = atOpsGen;
  const job: Promise<ControllerVersion> = (async (): Promise<ControllerVersion> => {
    try {
      const resp: http.HttpResponse = await doAtRequest('/api/v1/version', http.RequestMethod.GET, null, conn);
      if (!okOf(resp)) {
        throw new AtRequestError(`HTTP ${resp.responseCode}`);
      }
      const data: Record<string, Object> = jsonOf(resp);
      const out: ControllerVersion = new ControllerVersion();
      out.controller = strOf(data, 'controller', '');
      out.kubeMode = strOf(data, 'kubeMode', '');
      const entry: ControllerVersionEntry = new ControllerVersionEntry();
      entry.ts = Date.now();
      entry.payload = out;
      if (gen === atOpsGen) {
        ctlVersionCache = entry;
      }
      return out;
    } finally {
      if (gen === atOpsGen) {
        ctlVersionInflight = null;
      }
    }
  })();
  ctlVersionInflight = job;
  return job;
}
