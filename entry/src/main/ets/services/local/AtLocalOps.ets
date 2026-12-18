/*
 * 本地插件 · 状态/监控域（AtLocalOps）
 *
 * 移植插件 status_api.py 的 4 个端点 + 一个后台聚合器（projects_workflow.py，
 * 骨架 BgTicker）（worker_status 链已移除：移除客户端
 * 会话灯消费后 /workers-status 无消费方，旧控制器 v1.2.6 已 EOL）：
 *   - GET /health              L0 探活（独立模式：应用自身版本，诚实返回）
 *   - GET /debug/tasks         插件 asyncio 任务诊断——独立客户端无对应面，501
 *   - GET /projects-workflow   项目+工作流聚合：/api/v1/projects（按项目键归一去重：
 *      [?refresh=1]              project_uid || project_id，优先带 team 键记录）先行落地 → 逐项目
 *                                /workflow?includeTasks=true[&team=]（并发 4 渐进写入）
 *                                → 收尾清消失项目；同 ensure_fresh 零等待语义
 *   - GET /sglang/loads        集群负载（每 DP rank 核心字段；404 = 模块未启用；
 *                              ordered 地址 failover；该地址覆盖凭据，无基础 Bearer）
 *   - GET /sglang/models       在服模型列表（OpenAI 兼容 /v1/models；source=应答地址）
 *
 * 与插件的差异（均为单客户端适配，语义不变）：
 *   - 30s tick 循环保留（startBgTickers 由 EntryAbility.onCreate 启动，等价插件
 *     register_startup_hook）：projects 启动让行 6s，随后每 30s ensure_fresh
 *     （workers 链已移除）；无 dial_gate inflight 面 → 前台让权/90s 锁
 *     无对应项（保旧值语义由单飞 + TTL 覆盖）；端点侧 ensure_fresh 补扫保留
 *     （refresh=1 语义不变）；
 *   - /debug/tasks 无 asyncio 任务面 → 501；/health 版本 = 应用自身（无宿主插件版本）。
 *
 * 保旧语义（与插件一致）：单项目失败 → 保旧值；名单级失败/空名单 →
 * 整表不动（空名单不轻信）；projects 枚举失败记 projectsStatus/projectsError，
 * scanAt 照常推进（防 ensure_fresh 每次重打）。
 */

import { http } from '@kit.NetworkKit';
import { AtAddress, AtConnection, loadConnectionSafe } from '../ConnectionStore';
import {
  AtResp,
  DialResult,
  httpOnce,
  quote,
  baseUrlOf,
  headersForUrl,
  orderedAddresses,
  markWorking,
  pinnedNote,
  classifyError,
  shouldFailoverStatus,
  TIER_SHORT_MS,
  TIER_MID_MS,
  errorResp,
  jsonOk,
  getCoreContext,
  effectiveControllerToken
} from './AtLocalCore';
import { AtPoller } from '../AtPoller';
import { recOf, arrVal, strVal, numVal } from '../JsonUtil';
import { projectKeyOf, ownerTeamIdOf } from '../workflow/wfKeys';
import { t, tf } from '../I18n';
// 应用自身版本（/health 诚实返回）——单一事实源见 services/AppVersion.ets
import { APP_VERSION } from '../AppVersion';

const SWEEP_TTL_MS: number = 30000;    // 快照新鲜度阈值（ensure_fresh 判据）
const SWEEP_CONCURRENCY: number = 4;   // 扫描并发（与插件/旧前端扇出同档）
const MAX_PROJECTS: number = 100;      // 逐项目扇出安全上限（与插件 slice(0,100) 一致）

// ---------- 聚合状态（projects_workflow._snap） ----------
//（worker_status 聚合链已移除：/workers-status 无客户端消费方。）

let pwProjects: Record<string, Object>[] = [];
let pwWorkflows: Record<string, Object> = {};
let pwProjectsStatus: number = 0;      // 最近一次 /projects 的 HTTP 状态（0=未跑）
let pwProjectsError: string = '';      // 失败 detail（供前端横幅分类）
let pwScanAtMs: number = 0;
let pwScanning: boolean = false;
// 账号/连接代际号：resetOpsCaches 递增；旧代际在途扫描不得回写旧账号数据
let opsGen: number = 0;

// 账号切换/登出：清 projects_workflow 聚合缓存与扫描态
export function resetOpsCaches(): void {
  opsGen++;
  pwProjects = [];
  pwWorkflows = {};
  pwProjectsStatus = 0;
  pwProjectsError = '';
  pwScanAtMs = 0;
  pwScanning = false;
}

// ---------- 小工具 ----------

function intVal(v: Object | undefined, fallback: number): number {
  return Math.trunc(numVal(v, fallback));
}

// n 车道并发池（插件 asyncio.gather + Semaphore(n)；JS 单线程 next++ 安全）
async function gatherPool(items: string[], lanes: number,
  fn: (item: string) => Promise<void>): Promise<void> {
  if (items.length === 0) {
    return;
  }
  let next: number = 0;
  const laneCount: number = Math.min(lanes, items.length);
  const tasks: Promise<void>[] = [];
  for (let l = 0; l < laneCount; l++) {
    const task: Promise<void> = (async (): Promise<void> => {
      while (true) {
        const i: number = next;
        next = next + 1;
        if (i >= items.length) {
          return;
        }
        await fn(items[i]);
      }
    })();
    tasks.push(task);
  }
  await Promise.all(tasks);
}

// ---------- Controller JSON 直拨（ctl_client.ctl_json 语义） ----------

interface CtlOutcome {
  status: number;       // 200 / 4xx / 5xx / 0=传输层失败
  data: Object;         // 解析后的 JSON（任意形态；解析失败 {}）
  text: string;
}

// ordered 地址 failover：200 即止；确定性 4xx 立即返回；其余换下一地址；
// 全传输错 → (0, {}, '请求失败：…')；全败 → 最后一个 (status, data, text)
async function ctlGet(conn: AtConnection, pathAndQuery: string, token: string): Promise<CtlOutcome> {
  const urls: AtAddress[] = orderedAddresses(conn, 'controller');
  if (urls.length === 0) {
    const empty: Record<string, Object> = {};
    return { status: 0, data: empty, text: t($r('app.string.at_local_req_fail_no_addr')) };
  }
  let last: CtlOutcome | null = null;
  for (const a of urls) {
    const u: string = baseUrlOf(a.url) + pathAndQuery;
    const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const authH: Record<string, string> = headersForUrl(a.url, conn);
    for (const k of Object.keys(authH)) {
      h[k] = authH[k];
    }
    let resp: DialResult;
    try {
      resp = await httpOnce({
        url: u,
        method: http.RequestMethod.GET,
        body: null,
        rawBody: null,
        contentType: null,
        headers: h,
        // 超时分级：列表/扫描类中档（原 30s 统一超时降档；轮询端点只降不升）
        connectMs: TIER_MID_MS,
        readMs: TIER_MID_MS,
        binary: false
      });
    } catch (e) {
      const empty: Record<string, Object> = {};
      last = { status: 0, data: empty, text: tf($r('app.string.at_local_req_fail'), classifyError(e as Error)) };
      continue;
    }
    let data: Record<string, Object> = {};
    try {
      const p: Object = JSON.parse(resp.text) as Object;
      if (p !== null) {
        data = p as Record<string, Object>;
      }
    } catch (e) {
      // 非 JSON 体 → {}（调用方按 st/形状判）
    }
    if (resp.code === 200) {
      return { status: 200, data: data, text: resp.text };
    }
    if (!shouldFailoverStatus(resp.code)) {
      // 确定性 4xx 地址无关——立即返回
      return { status: resp.code, data: data, text: resp.text };
    }
    last = { status: resp.code, data: data, text: resp.text };
  }
  if (last === null) {
    const empty: Record<string, Object> = {};
    return { status: 0, data: empty, text: t($r('app.string.at_local_req_fail_no_addr')) };
  }
  return last;
}

// 信封/裸数组兼容取列表（/api/v1/workers、/api/v1/projects 同款形状）
function listFromPayload(data: Object, envelopeKey: string): Object[] {
  if (Array.isArray(data)) {
    return data as Object[];
  }
  const rec: Record<string, Object> | null = recOf(data);
  const arr: Object[] | null = rec !== null ? arrVal(rec[envelopeKey]) : null;
  return arr !== null ? arr : [];
}

// controller 有效认证（身份优先 + EOL 终态）：Matrix token 全态为主、
// Matrix token 空则 controllerToken（controllerTokenPlan 顺序）；空 = 本轮不拨、保旧表。
// 原实现裸读 conn.controllerToken（admin token 被清空后 sweep 静默停摆 → 改此）。
function resolvedControllerToken(conn: AtConnection): string {
  try {
    return effectiveControllerToken(conn);
  } catch (e) {
    console.info(`[AtLocalOps] sweep: 有效 Controller 凭据解析失败，跳过本轮：${(e as Error).message}`);
    return '';
  }
}

// ---------- projects_workflow 扫描体 ----------

async function projectsSweep(conn: AtConnection): Promise<void> {
  const gen: number = opsGen;
  const token: string = resolvedControllerToken(conn);
  if (token.length === 0) {
    // 不拨号（保旧表），但要把原因说清：前端横幅按「token 未配置或无效（401）」给可操作指引
    // （配置页填 controller_token / L1）；此前保持 status=0 会落到含糊的「正源不可用」。
    pwProjectsStatus = 401;
    pwProjectsError = t($r('app.string.at_ops_ctl_token_missing'));
    pwScanAtMs = Date.now();
    return;
  }
  const baseUrls: AtAddress[] = orderedAddresses(conn, 'controller');
  if (baseUrls.length === 0) {
    pwProjectsStatus = 401;
    pwProjectsError = t($r('app.string.at_ops_ctl_addr_missing'));
    pwScanAtMs = Date.now();
    return;
  }
  // 1) 项目名单（信封 {projects:[...]} 兼容裸数组；按归一项目键（project_uid || project_id）
  //    去重，优先带 team 键的记录——?team= 寻址的有效键）
  const out: CtlOutcome = await ctlGet(conn, '/api/v1/projects', token);
  if (gen !== opsGen) {
    return;
  }
  if (out.status !== 200) {
    console.info(`[AtLocalOps] projects_workflow sweep: 项目名单获取失败（${out.status}），保留旧值`);
    pwProjectsStatus = out.status;
    pwProjectsError = out.text;
    pwScanAtMs = Date.now(); // 照常推进（防 ensure_fresh 每次重打）
    return;
  }
  const byId: Record<string, Record<string, Object>> = {};
  for (const pV of listFromPayload(out.data, 'projects')) {
    const p: Record<string, Object> | null = recOf(pV);
    if (p === null) {
      continue;
    }
    const pid: string = projectKeyOf(p);
    if (pid.length === 0) {
      continue;
    }
    const cur: Record<string, Object> | undefined = byId[pid];
    if (cur === undefined) {
      byId[pid] = p;
    } else if (ownerTeamIdOf(cur).length === 0 && ownerTeamIdOf(p).length > 0) {
      byId[pid] = p;
    }
  }
  const projects: Record<string, Object>[] = [];
  for (const pid of Object.keys(byId)) {
    projects.push(byId[pid]);
  }
  if (projects.length > MAX_PROJECTS) {
    projects.splice(MAX_PROJECTS);
  }
  if (projects.length === 0) {
    // 空名单不轻信；保旧表，scanAt 照常推进
    console.info('[AtLocalOps] projects_workflow sweep: 项目名单为空，保留旧值');
    pwProjectsStatus = 200;
    pwProjectsError = '';
    pwScanAtMs = Date.now();
    return;
  }
  // ① 名单先行——projects 立即落地（首屏只等 1 次 /projects 往返）
  if (gen !== opsGen) {
    return;
  }
  pwProjects = projects;
  pwProjectsStatus = 200;
  pwProjectsError = '';
  pwScanAtMs = Date.now(); // 本轮开始即记新鲜（单飞防 ensure_fresh 重入）
  // 2) 逐项目 /workflow（并发 4 渐进写入：谁先完成谁先落地；失败保旧）
  const pids: string[] = [];
  const byPid: Record<string, Record<string, Object>> = {};
  for (const p of projects) {
    const pid: string = projectKeyOf(p);
    pids.push(pid);
    byPid[pid] = p;
  }
  await gatherPool(pids, SWEEP_CONCURRENCY, async (pid: string): Promise<void> => {
    const proj: Record<string, Object> | undefined = byPid[pid];
    if (proj === undefined) {
      return;
    }
    // teamQ 规则与前端真源一致：仅非空 team 键（owner_team_id || team_id）带 &team=
    const team: string = ownerTeamIdOf(proj);
    const teamQ: string = team.length > 0 ? `&team=${quote(team, '')}` : '';
    const r: CtlOutcome = await ctlGet(
      conn, `/api/v1/projects/${quote(pid, '')}/workflow?includeTasks=true${teamQ}`, token);
    const wRec: Record<string, Object> | null = recOf(r.data);
    if (gen === opsGen && r.status === 200 && wRec !== null) {
      pwWorkflows[pid] = wRec; // 覆盖旧值
    }
    // 失败/非 dict → 不动 pwWorkflows[pid]（保旧值；无旧值则不落）
  });
  if (gen !== opsGen) {
    return;
  }
  // 3) 收尾：清消失项目（新名单里没有的旧 pid）
  const keep: Record<string, boolean> = {};
  for (const pid of pids) {
    keep[pid] = true;
  }
  const next: Record<string, Object> = {};
  for (const k of Object.keys(pwWorkflows)) {
    if (keep[k] !== undefined) {
      next[k] = pwWorkflows[k];
    }
  }
  pwWorkflows = next;
}

function ensureProjectsFresh(conn: AtConnection, force: boolean): void {
  if (pwScanning) {
    return;
  }
  if (!force && Date.now() - pwScanAtMs < SWEEP_TTL_MS) {
    return;
  }
  pwScanning = true;
  const gen: number = opsGen;
  projectsSweep(conn).then((): void => {
    if (gen === opsGen) {
      pwScanning = false;
    }
  }, (e: Error): void => {
    if (gen === opsGen) {
      pwScanning = false;
    }
    console.warn(`[AtLocalOps] projects sweep failed: ${e.message}`);
  });
}

// ---------- SGLang 拨号（enabled 门 + ordered failover；该地址覆盖凭据，无基础 Bearer） ----------

interface SglangDial {
  payload: Record<string, Object> | null;
  base: string;      // 应答地址（/sglang/models 的 source）
  lastErr: string;
}

async function sglangDial(conn: AtConnection, path: string): Promise<SglangDial> {
  const ordered: AtAddress[] = orderedAddresses(conn, 'sglang');
  if (ordered.length === 0) {
    return { payload: null, base: '', lastErr: t($r('app.string.at_local_no_address')) };
  }
  let lastErr: string = t($r('app.string.at_local_no_address'));
  for (const a of ordered) {
    const base: string = baseUrlOf(a.url);
    const h: Record<string, string> = {};
    // WAN 地址 key 门（bearer 覆盖；无则无头）
    const authH: Record<string, string> = headersForUrl(a.url, conn);
    for (const k of Object.keys(authH)) {
      h[k] = authH[k];
    }
    let resp: DialResult;
    try {
      resp = await httpOnce({
        url: `${base}${path}`,
        method: http.RequestMethod.GET,
        body: null,
        rawBody: null,
        contentType: null,
        headers: h,
        // 超时分级：高频 status/poll 短档（原 8s 降档；UI 侧 1-5s 自适应轮询）
        connectMs: TIER_SHORT_MS,
        readMs: TIER_SHORT_MS,
        binary: false
      });
    } catch (e) {
      // 网络错误换下一地址
      lastErr = `${base} ${classifyError(e as Error)}`;
      continue;
    }
    if (resp.code !== 200) {
      lastErr = `${base} HTTP ${resp.code}`;
      continue;
    }
    let rec: Record<string, Object> | null = null;
    try {
      rec = recOf(JSON.parse(resp.text) as Object);
    } catch (e) {
      rec = null;
    }
    if (rec === null) {
      lastErr = tf($r('app.string.at_ops_sglang_parse_fail'), base);
      continue;
    }
    markWorking('sglang', a.url);
    return { payload: rec, base: base, lastErr: '' };
  }
  return { payload: null, base: '', lastErr: lastErr };
}

// ---------- 端点 ----------

// GET /health —— L0 探活（独立模式：应用自身版本）
export function handleHealth(): AtResp {
  const payload: Record<string, Object> = {
    'ok': true,
    'plugin': 'agentteams-mobile-local',
    'version': APP_VERSION
  };
  return jsonOk(payload);
}

// GET /debug/tasks —— 插件 asyncio 任务诊断，独立客户端无对应面
export function handleDebugTasks(): AtResp {
  return errorResp(501, t($r('app.string.at_ops_debug_tasks_unsupported')));
}

// GET /projects-workflow[?refresh=1] —— {projects, workflows} 原始件，装配在前端；
// 零等待返回当前快照，过期/refresh 触发后台补扫（/workers-status 端点
// 已移除：无客户端消费方）
export function handleProjectsWorkflow(conn: AtConnection, refresh: boolean): AtResp {
  ensureProjectsFresh(conn, refresh);
  const payload: Record<string, Object> = {
    'ok': true,
    'projects': pwProjects,
    'workflows': pwWorkflows,
    'projectsStatus': pwProjectsStatus,
    'projectsError': pwProjectsError,
    'scanAt': Math.floor(pwScanAtMs / 1000),
    'scanning': pwScanning
  };
  return jsonOk(payload);
}

// GET /sglang/loads —— 每 DP rank 核心字段（404 = 模块未启用，前端整段隐藏）
export async function handleSglangLoads(conn: AtConnection): Promise<AtResp> {
  if (!conn.sglangEnabled) {
    return errorResp(404, t($r('app.string.at_ops_sglang_loads_disabled')));
  }
  const d: SglangDial = await sglangDial(conn, '/v1/loads');
  if (d.payload === null) {
    return errorResp(502, tf($r('app.string.at_ops_sglang_all_failed'), d.lastErr + pinnedNote(conn, 'sglang')));
  }
  const payload: Record<string, Object> = d.payload;
  const ranks: Record<string, Object>[] = [];
  const loadsArr: Object[] | null = arrVal(payload['loads']);
  if (loadsArr !== null) {
    for (const lV of loadsArr) {
      const l: Record<string, Object> | null = recOf(lV);
      if (l === null) {
        continue;
      }
      // 显存段（memory section）——旧版 /v1/loads 无此段时整组 0
      const mem: Record<string, Object> | null = recOf(l['memory']);
      const memOk: boolean = mem !== null;
      const row: Record<string, Object> = {
        'dp_rank': intVal(l['dp_rank'], 0),
        // 本 rank 快照发布时刻（epoch 秒）——与顶层 timestamp（请求处理时刻）区分
        'snapshot_ts': numVal(l['timestamp'], 0),
        'num_running_reqs': intVal(l['num_running_reqs'], 0),
        'num_waiting_reqs': intVal(l['num_waiting_reqs'], 0),
        'num_used_tokens': intVal(l['num_used_tokens'], 0),
        'num_total_tokens': intVal(l['num_total_tokens'], 0),
        // KV 池容量（max_total_num_tokens）——num_total_tokens 是在途请求 token 总量，
        // 不是池容量，单请求时与 num_used_tokens 相等，当分母显示会假满
        'pool_total_tokens': intVal(l['max_total_num_tokens'], 0),
        // 并发上限（0=旧版无字段，前端隐藏 "/cap"）
        'max_running_requests': intVal(l['max_running_requests'], 0),
        'token_usage': numVal(l['token_usage'], 0),
        'utilization': numVal(l['utilization'], 0),
        'cache_hit_rate': numVal(l['cache_hit_rate'], 0),
        'gen_throughput': numVal(l['gen_throughput'], 0),
        'mem_weight_gb': memOk && mem !== null ? numVal(mem['weight_gb'], 0) : 0,
        'mem_kv_gb': memOk && mem !== null ? numVal(mem['kv_cache_gb'], 0) : 0,
        'mem_graph_gb': memOk && mem !== null ? numVal(mem['graph_gb'], 0) : 0,
        'mem_token_capacity': memOk && mem !== null ? intVal(mem['token_capacity'], 0) : 0
      };
      ranks.push(row);
    }
  }
  // 顶层 timestamp（请求处理时刻；SGLang 给数字 epoch 秒）——原样透传类型，
  // falsy（缺/0/空串）→ ""，对齐插件 `payload.get("timestamp") or ""`
  const tsV: Object | undefined = payload['timestamp'];
  const tsOut: Object = (tsV === undefined || tsV === null || tsV === false ||
    tsV === 0 || tsV === '') ? '' : tsV;
  const out: Record<string, Object> = {
    'ok': true,
    'timestamp': tsOut,
    'accelerator': strVal(payload['accelerator'], ''),
    'num_accelerators': intVal(payload['num_accelerators'], 0),
    'version': strVal(payload['version'], ''),
    'ranks': ranks
  };
  return jsonOk(out);
}

// GET /sglang/models —— 在服模型列表（创建 Worker 表单候选；404 = 模块未启用降级自由输入）
export async function handleSglangModels(conn: AtConnection): Promise<AtResp> {
  if (!conn.sglangEnabled) {
    return errorResp(404, t($r('app.string.at_ops_sglang_models_disabled')));
  }
  const d: SglangDial = await sglangDial(conn, '/v1/models');
  if (d.payload === null) {
    return errorResp(502, tf($r('app.string.at_ops_sglang_all_failed'), d.lastErr + pinnedNote(conn, 'sglang')));
  }
  const models: string[] = [];
  const dataArr: Object[] | null = arrVal(d.payload['data']);
  if (dataArr !== null) {
    for (const mV of dataArr) {
      const m: Record<string, Object> | null = recOf(mV);
      if (m === null) {
        continue;
      }
      const id: string = strVal(m['id'], '');
      if (id.length > 0) {
        models.push(id);
      }
    }
  }
  const payload: Record<string, Object> = {
    'ok': true,
    'models': models,
    'source': d.base
  };
  return jsonOk(payload);
}

// ---------- 后台 30s ticker（bg_aggregator.BgTicker._run 语义） ----------
// 插件由 register_startup_hook 起 tick 循环（projects 启动让行 6s，随后每 30s
// ensure_fresh；TTL 门 + 单飞 + 异常不杀循环）。单客户端适配：
// AtPoller 常驻（退避 + 前后台门控；进程生命周期 = 插件生命周期，无 stop hook）；
// TTL 门与单飞在 ensureProjectsFresh 内；未配置 → loadConnectionSafe null 静默跳过。
//（workers 链已移除：/workers-status 无客户端消费方。）

let bgTickersStarted: boolean = false;
let bgPoller: AtPoller | null = null;

export function startBgTickers(): void {
  if (bgTickersStarted) {
    return;
  }
  bgTickersStarted = true;
  setTimeout((): void => {
    void bgTickOnce();
  }, 6000);
  bgPoller = new AtPoller(async (): Promise<boolean> => {
    const ok: boolean = await bgTickOnce();
    return ok;
  }, 30000);
  bgPoller.start();
}

// 一轮 ensure_fresh（非阻塞；ensureProjectsFresh 自带 TTL 门 + 单飞，重复触发自动跳过）
// 返回值喂 AtPoller 退避：无上下文 / 未配置 = 守卫跳过 true；取连接异常 false
async function bgTickOnce(): Promise<boolean> {
  const ctx = getCoreContext();
  if (ctx === null) {
    return true; // 上下文未就绪 = 守卫跳过
  }
  try {
    const conn: AtConnection | null = await loadConnectionSafe(ctx);
    if (conn === null) {
      return true; // 未配置 → 本轮跳过
    }
    ensureProjectsFresh(conn, false);
    return true;
  } catch (e) {
    return false;
  }
}
