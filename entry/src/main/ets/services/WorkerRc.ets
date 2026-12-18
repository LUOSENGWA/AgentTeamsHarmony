/*
 * WorkerRc.ets —— per-Worker 运行配置（runtime-config）数据层 + loops 端点族
 * + 纯函数（参照源只读）：
 *   Web components/WorkerRuntimeConfigCore.tsx（951L：加载门/buildDiff/save）
 *   Web components/runtimeCfg/helpers.ts（186L：num/isPosInt/isPosNum/parseLoop/
 *     LOOP_TEMPLATES/LOOP_GATE_DEFS——本文件「纯函数」全量移植）
 *   Web api/domains/worker.ts L319-405（loops 端点族 #1231 契约）
 *
 * 契约（Go agentteams-controller/internal/server/worker_runtime_config.go 实读）：
 *   GET /controller/api/v1/workers/{name}/runtime-config —— 全量运行配置
 *   PUT 同路径 —— read-merge-write：只发 diff（顶层改动键），未发键不动；
 *     L2 越权（白名单外键）→ 403；Worker 执行任务中 → 409（配置锁定）；
 *     loop 变更 → 服务端通知团队 Leader（前端无感知，仅文案提示）。
 *   404 = Controller 版本未含端点 / 无该 Worker 访问权 → 面板 gate（不渲染）。
 * L2 白名单（l2RuntimeConfigWhitelist，L98-118）消费键：
 *   llm_retry_enabled / llm_max_retries / llm_backoff_base / llm_backoff_cap
 *   （retry tab——L1/L2 均可编辑，无 l1 门；Web Core buildDiff 中 4 键在
 *    if(l1) 块外 + View retry tab 无 disabled={!l1}，双重确认）
 *   memory_manager_backend / reme_light_memory_config / adbpg_memory_config
 *   （mem tab）；max_iters/loop = loop 配置；shell/rate/ctx 族 = 扩展配置（L1-only）。
 *
 * Loops 端点族（#1231；loop 配置使用，端点层一次搬齐）：
 *   GET    /workers/{name}/loops             —— 目录（builtin/custom/plugin 三源）
 *   GET    /workers/{name}/loops/custom      —— 已存自定义模式
 *   POST   /workers/{name}/loops/custom      —— 新建（409 重名 / 422 管道校验失败）
 *   PUT    /workers/{name}/loops/custom/{id} —— 整块替换（body.id 须等于路径 id，
 *                                              否则 422；变更由服务端通知 Leader）
 *   DELETE /workers/{name}/loops/custom/{id} —— 204 无 body
 *
 * ArkTS 纪律：无 any/unknown；Rc = Record<string, Object> + 类型化访问器
 * （num 移植 + JsonUtil strOf/numOf/boolOf/recOf/arrOf/strVal/numVal 复用）；
 * 文案 $r（at_rc_*）；Web 对象字面量 → 显式 class 构造。
 */

import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from './ConnectionService';
import { AtConnection } from './ConnectionStore';
import { objOf, recOf, arrOf, strVal } from './JsonUtil';
import { t, tf } from './I18n';
import { httpDetailOf } from './HttpErrorText';

// 与 AtTeam.ets 同款 Controller 前缀（该文件 AT_CTRL 未导出，本文件私持同值常量）
const RC_CTRL: string = '/api/v1';

// ---------- 纯函数（helpers.ts L10-18 全量移植） ----------

// helpers.ts num：有限数字才取，其余（含字符串/bool/null）= null
export function num(v: Object | null): number | null {
  return typeof v === 'number' && Number.isFinite(v) ? v : null;
}

// helpers.ts isPosInt：正整数字符串校验（max_iters / llm_max_retries）
export function isPosInt(s: string): boolean {
  const v: string = s.trim();
  if (!/^\d+$/.test(v)) {
    return false;
  }
  return Number(v) > 0;
}

// helpers.ts isPosNum：正数字符串校验（backoff 秒数，可为小数）
export function isPosNum(s: string): boolean {
  const v: string = s.trim();
  if (v.length === 0) {
    return false;
  }
  const n: number = Number(v);
  return Number.isFinite(n) && n > 0;
}

// ctx 豁免数组拆分（Web Core L599-606 同语义）：
// "a,,b, c " → ["a","b","c"]（trim + 丢空段）
export function splitCsv(s: string): string[] {
  const out: string[] = [];
  for (const part of s.split(',')) {
    const v: string = part.trim();
    if (v.length > 0) {
      out.push(v);
    }
  }
  return out;
}

// Record 一层浅拷（循环赋值）。备选 JSON.parse(JSON.stringify()) 会触发
// codelinter bad-deep-clone-check（新增处用本函数保 ≤35 warn 顶格门）；
// 对「只改顶层键」的块（auto_title_config / light_context_config 两层结构，
// 子键为标量、数组整体替换不改内部）与深拷语义等价
function shallowRec(v: Record<string, Object>): Record<string, Object> {
  const out: Record<string, Object> = {};
  for (const k of Object.keys(v)) {
    out[k] = v[k];
  }
  return out;
}

// ---------- Loop 解析（helpers.ts DoomStageV/LoopGates/parseLoop 移植） ----------

// DoomStageV（helpers.ts L24-28）：doom_loop 重复规则档位
export class DoomStageV {
  after: number | null = null;
  // 'modify_prompt' | 'stop'（Web 联合类型 → string + 枚举值域注释）
  action: string = 'modify_prompt';
  prompt: string = '';
}

// LoopGates（helpers.ts L29-44）：loop 全 gate 解析结果（Agent Loop tab 消费）
export class LoopGates {
  iterationEnabled: boolean = false;
  iterationMax: number | null = null;
  doomEnabled: boolean = false;
  doomWindow: number | null = null;
  doomThreshold: number | null = null;
  doomStages: DoomStageV[] = [];
  rubricEnabled: boolean = false;
  rubricPrompt: string = '';
  rubricInterventions: number | null = null;
  goalMaxIters: number | null = null;
  goalMaxTokens: number | null = null;
  missionMaxIters: number | null = null;
  missionMaxRetries: number | null = null;
  missionVerifyInstructions: string = '';
  missionVerifyCommand: string = '';
}

// helpers.ts parseLoop（L46-87）：宽容解析（缺省/错型一律取缺省值，不抛）。
// 注：Web SOURCE_COLOR（builtin/custom/plugin → antd 色名）是 Web UI 着色映射，
// ArkTS 侧着色走 app.color 资源，UI 直接映射，不搬本表。
export function parseLoop(v: Object | null): LoopGates {
  const out: LoopGates = new LoopGates();
  const o: Record<string, Object> = recOf(v === null ? undefined : v) ?? {};
  const it: Record<string, Object> = recOf(o['iteration']) ?? {};
  const doom: Record<string, Object> = recOf(o['doom_loop']) ?? {};
  const rub: Record<string, Object> = recOf(o['rubric']) ?? {};
  const goal: Record<string, Object> = recOf(o['goal']) ?? {};
  const mis: Record<string, Object> = recOf(o['mission']) ?? {};
  const stagesRaw: Object[] = arrOf(doom, 'stages');
  const stages: DoomStageV[] = [];
  for (const sRaw of stagesRaw) {
    const s: Record<string, Object> | null = recOf(sRaw);
    if (s === null) {
      continue;
    }
    const st: DoomStageV = new DoomStageV();
    st.after = num(s['after']);
    st.action = s['action'] === 'stop' ? 'stop' : 'modify_prompt';
    st.prompt = strVal(s['prompt'], '');
    stages.push(st);
  }
  out.doomStages = stages;
  out.iterationEnabled = it['enabled'] === true;
  out.iterationMax = num(it['max_iterations']);
  out.doomEnabled = doom['enabled'] === true;
  out.doomWindow = num(doom['window_size']);
  out.doomThreshold = num(doom['similarity_threshold']);
  out.rubricEnabled = rub['enabled'] === true;
  out.rubricPrompt = strVal(rub['prompt'], '');
  out.rubricInterventions = num(rub['max_interventions']);
  out.goalMaxIters = num(goal['max_iterations']);
  out.goalMaxTokens = num(goal['max_tokens']);
  out.missionMaxIters = num(mis['max_iterations']);
  out.missionMaxRetries = num(mis['max_retries_per_story']);
  out.missionVerifyInstructions = strVal(mis['default_verification_instructions'], '');
  out.missionVerifyCommand = strVal(mis['default_verify_command'], '');
  return out;
}

// ---------- Loop 模板 + gate 定义（helpers.ts L98-186 全量移植） ----------
// 出处（Web 头注释同款，开源项目礼仪：模板名/gate 定义/默认值逐值保留原作者
// 设计 + 注释保留出处）：QwenPaw console AgentLoopCard.tsx
// （agentscope-ai/QwenPaw，GATE_DEFINITIONS L716-814 / TEMPLATES L1418 /
// makeGate L428 / buildCustomLoopMode L445，@c8eb9fd2 实读）。loop 配置模板创建
// 自定义 loop 模式消费（QwenPaw buildCustomLoopMode 同语义：模板 gate 序列
// → makeGate（id=`${type}-${nonce}` + 默认参数））。

// helpers.ts LOOP_TEMPLATES：模板名 → gate 类型序
export const LOOP_TEMPLATES: Record<string, string[]> = {
  'safe': ['iteration', 'token_budget', 'doom_loop', 'qualitative_rubric'],
  'research': ['iteration', 'timeout', 'tool_call_budget', 'doom_loop'],
  'quality': ['iteration', 'token_budget', 'doom_loop', 'completion_rubric'],
  'blank': []
};

// helpers.ts LOOP_GATE_DEFS 条目（title/desc/defaults；defaults 值域按
// qwenpaw LoopConfig 数据模型，loop 配置校验时逐条对账）
export class LoopGateDef {
  title: string = '';
  desc: string = '';
  defaults: Record<string, Object> = {};
}

function gateDef(title: string, desc: string, defaults: Record<string, Object>): LoopGateDef {
  const d: LoopGateDef = new LoopGateDef();
  d.title = title;
  d.desc = desc;
  d.defaults = defaults;
  return d;
}

function objRec(...pairs: [string, Object][]): Record<string, Object> {
  const out: Record<string, Object> = {};
  for (const p of pairs) {
    out[p[0]] = p[1];
  }
  return out;
}

function doomStageRec(after: number, action: string, prompt: string): Record<string, Object> {
  const out: Record<string, Object> = {};
  out['after'] = after;
  out['action'] = action;
  out['prompt'] = prompt;
  return out;
}

// helpers.ts LOOP_GATE_DEFS（L130-186）：7 种 gate 的定义 + 默认参数。
// title/desc 文案 i18n 键（at_rc_gate_*；iteration/doom_loop/token_budget 三个标题
// 复用既有 at_rc_loop_*_title 键——同文案同语义）。本模块仅被页面组件按需导入
// （EntryAbility 启动图不含本文件），模块级 t($r(...)) 求值时 initI18n 已注入，
// 建表期 ≡ 渲染期（locale 每进程固定）。
export const LOOP_GATE_DEFS: Record<string, LoopGateDef> = {
  'iteration': gateDef(t($r('app.string.at_rc_loop_iter_title')),
    t($r('app.string.at_rc_gate_iteration_desc')), objRec(['max_iterations', 40])),
  'doom_loop': gateDef(t($r('app.string.at_rc_loop_doom_title')),
    t($r('app.string.at_rc_gate_doom_loop_desc')),
    objRec(['window_size', 3],
      ['similarity_threshold', 1],
      ['stages', [
        doomStageRec(3, 'modify_prompt', 'Change strategy instead of repeating the same action.'),
        doomStageRec(5, 'stop', 'Stopped after repeated actions did not make progress.')
      ] as Object[]])),
  'token_budget': gateDef(t($r('app.string.at_rc_loop_goal_tokens')),
    t($r('app.string.at_rc_gate_token_budget_desc')), objRec(['max_total_tokens', 120000])),
  'timeout': gateDef(t($r('app.string.at_rc_gate_timeout_title')),
    t($r('app.string.at_rc_gate_timeout_desc')), objRec(['max_seconds', 1800])),
  'tool_call_budget': gateDef(t($r('app.string.at_rc_gate_tool_call_budget_title')),
    t($r('app.string.at_rc_gate_tool_call_budget_desc')),
    objRec(['max_calls', 30], ['per_tool', {} as Record<string, Object>])),
  'qualitative_rubric': gateDef(t($r('app.string.at_rc_gate_qualitative_rubric_title')),
    t($r('app.string.at_rc_gate_qualitative_rubric_desc')),
    objRec(['rubric', 'Every explicit user requirement must be addressed.'], ['max_evaluations', 1])),
  'completion_rubric': gateDef(t($r('app.string.at_rc_gate_completion_rubric_title')),
    t($r('app.string.at_rc_gate_completion_rubric_desc')),
    objRec(['prompt',
      'Treat the task as complete only when every explicit user requirement has been addressed. ' +
      'If any requirement remains, the task is incomplete and work must continue until it is addressed.'],
      ['completion_signal', 'COMPLETED'],
      ['max_evaluations', 3]))
};

// ---------- runtime-config GET/PUT（Web Core load/save 语义移植） ----------

// 加载结果（Web gate 三分支：'' 正常 / '404' 整面板不渲染 / '400' 占位+detail）
export class WorkerRcLoad {
  cfg: Record<string, Object> | null = null;
  gate: string = '';
  gateMsg: string = '';
  // 乐观锁 token（响应 ETag；PUT 时 If-Match。空 = 老 Controller 无 ETag）
  etag: string = '';
}

// ETag 读取（header 键大小写宽容）
function etagOf(resp: http.HttpResponse): string {
  const h: Record<string, Object> | null = objOf(resp.header);
  if (h === null) {
    return '';
  }
  const raw: Object = h['etag'] !== undefined ? h['etag'] : h['ETag'];
  return typeof raw === 'string' ? raw as string : '';
}

// GET runtime-config（Web Core load L155-174 同语义：404/400/其他错 → gate；
// App 请求层非 2xx 错误无服务端 detail（AtRequestError 仅 'HTTP {code}'），
// 400 给统一口径文案而非透传裸码；网络类错误同样归 gate '400' + 加载失败文案）
export async function fetchWorkerRuntimeConfig(conn: AtConnection, name: string): Promise<WorkerRcLoad> {
  const path: string = `${RC_CTRL}/workers/${encodeURIComponent(name)}/runtime-config`;
  const out: WorkerRcLoad = new WorkerRcLoad();
  try {
    const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
    if (!okOf(resp)) {
      const code: number = resp.responseCode;
      if (code === 404) {
        out.gate = '404';
      } else if (code === 400) {
        out.gate = '400';
        out.gateMsg = t($r('app.string.at_rc_gate_400'));
      } else {
        out.gate = '400';
        out.gateMsg = t($r('app.string.at_rc_load_failed'));
      }
      return out;
    }
    const data: Record<string, Object> = jsonOf(resp);
    out.cfg = objOf(data);
    out.etag = etagOf(resp);
    // 非对象响应（契约外）= cfg null，gate 空（Web setCfg 同宽容口径）
    return out;
  } catch (e) {
    // 网络/超时/上游 5xx 等 = Web catch 分支：gate '400' + 加载失败占位
    out.gate = '400';
    const err: Error = e instanceof Error ? e : new Error(String(e));
    const code: number = httpStatusOfLocal(err);
    if (code === 404) {
      out.gate = '404';
    } else if (code === 400) {
      out.gateMsg = t($r('app.string.at_rc_gate_400'));
    } else {
      out.gateMsg = t($r('app.string.at_rc_load_failed'));
    }
    return out;
  }
}

// AtTeam.ets httpStatusOf 的同文小函数（私有，避免跨文件导入口径漂移；
// 请求层非 2xx 一律 'HTTP {code}'，裸码无 detail）
function httpStatusOfLocal(e: Error): number {
  const msg: string = e.message;
  if (msg.indexOf('HTTP ') !== 0 || msg.length < 8) {
    return 0;
  }
  const code: number = Number(msg.slice(5, 8));
  return Number.isNaN(code) ? 0 : code;
}

// PUT runtime-config（Web Core save L699-707 同语义）：**只发 diff**
// （read-merge-write 契约：未发键不动）；非 2xx 抛 AtRequestError('HTTP {code}')
// 由调用方按 409 锁定 / 403 越权 / 其他 分流（Web save catch 同款，App 无
// 服务端 detail → 分流文案由调用方按状态码给）。成功后调用方负责 read-back。
export async function updateWorkerRuntimeConfig(conn: AtConnection, name: string,
  diff: Record<string, Object>, etag: string): Promise<void> {
  const path: string = `${RC_CTRL}/workers/${encodeURIComponent(name)}/runtime-config`;
  const headers: Record<string, string> = {};
  if (etag.length > 0) {
    // #1522：PUT 必须带 If-Match，服务端 428 拒绝盲写
    headers['If-Match'] = etag;
  }
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.PUT, JSON.stringify(diff), conn, headers);
  if (!okOf(resp)) {
    const detail: string = httpDetailOf(resp);
    throw new AtRequestError(detail.length > 0
      ? `HTTP ${resp.responseCode}: ${detail}` : `HTTP ${resp.responseCode}`);
  }
}

// ---------- loops 端点族（#1231；api/domains/worker.ts L319-405 契约移植） ----------

// WorkerLoopModeInfo（worker.ts L319-325）：loop 模式目录条目
export class WorkerLoopModeInfo {
  id: string = '';
  name: string = '';
  slashCommand: string = '';
  description: string = '';
  // builtin | custom | plugin
  source: string = '';
}

// WorkerLoopGateConfig（worker.ts L350-355）：自定义模式 gate 条目
export class WorkerLoopGateConfig {
  id: string = '';
  type: string = '';
  enabled: boolean = true;
  hasEnabled: boolean = false;
  params: Record<string, Object> | null = null;
}

// WorkerLoopCustomMode（worker.ts L357-363）：自定义 loop 模式
export class WorkerLoopCustomMode {
  id: string = '';
  name: string = '';
  description: string = '';
  slashCommand: string = '';
  enabled: boolean = true;
  gates: WorkerLoopGateConfig[] = [];
}

// 宽容解析目录响应（非数组/条目缺键 → 空/缺省，不抛）
export function parseLoopModeInfos(v: Object | null): WorkerLoopModeInfo[] {
  const arr: Object[] = arrValOf(v);
  const out: WorkerLoopModeInfo[] = [];
  for (const item of arr) {
    const o: Record<string, Object> | null = recOf(item);
    if (o === null) {
      continue;
    }
    const m: WorkerLoopModeInfo = new WorkerLoopModeInfo();
    m.id = strVal(o['id'], '');
    m.name = strVal(o['name'], '');
    m.slashCommand = strVal(o['slash_command'], '');
    m.description = strVal(o['description'], '');
    m.source = strVal(o['source'], '');
    if (m.id.length > 0 || m.name.length > 0) {
      out.push(m);
    }
  }
  return out;
}

// 宽容解析自定义模式列表响应
export function parseLoopCustomModes(v: Object | null): WorkerLoopCustomMode[] {
  const arr: Object[] = arrValOf(v);
  const out: WorkerLoopCustomMode[] = [];
  for (const item of arr) {
    const o: Record<string, Object> | null = recOf(item);
    if (o === null) {
      continue;
    }
    out.push(parseLoopCustomMode(o));
  }
  return out;
}

// 单条自定义模式解析（gates 内 params 保留原 record；enabled 缺省 true）
export function parseLoopCustomMode(o: Record<string, Object>): WorkerLoopCustomMode {
  const m: WorkerLoopCustomMode = new WorkerLoopCustomMode();
  m.id = strVal(o['id'], '');
  m.name = strVal(o['name'], '');
  m.description = strVal(o['description'], '');
  m.slashCommand = strVal(o['slash_command'], '');
  const en: Object = o['enabled'];
  if (typeof en === 'boolean') {
    m.enabled = en as boolean;
  }
  const gates: WorkerLoopGateConfig[] = [];
  for (const gRaw of arrOf(o, 'gates')) {
    const g: Record<string, Object> | null = recOf(gRaw);
    if (g === null) {
      continue;
    }
    const gc: WorkerLoopGateConfig = new WorkerLoopGateConfig();
    gc.id = strVal(g['id'], '');
    gc.type = strVal(g['type'], '');
    const ge: Object = g['enabled'];
    if (typeof ge === 'boolean') {
      gc.enabled = ge as boolean;
      gc.hasEnabled = true;
    }
    gc.params = recOf(g['params']);
    gates.push(gc);
  }
  m.gates = gates;
  return m;
}

// 序列化（camelCase → snake_case wire 键；缺省键不发——与 Web 发整个对象
// 的 undefined 键被 JSON 序列化丢弃同效；body.id 必须等于路径 id 否则 422，
// update 调用方整体回写 GET 全量对象改 enabled，天然满足）
export function loopCustomToRecord(m: WorkerLoopCustomMode): Record<string, Object> {
  const out: Record<string, Object> = {};
  out['id'] = m.id;
  out['name'] = m.name;
  if (m.description.length > 0) {
    out['description'] = m.description;
  }
  out['slash_command'] = m.slashCommand;
  out['enabled'] = m.enabled;
  if (m.gates.length > 0) {
    const gates: Object[] = [];
    for (const g of m.gates) {
      const go: Record<string, Object> = {};
      go['id'] = g.id;
      go['type'] = g.type;
      if (g.hasEnabled) {
        go['enabled'] = g.enabled;
      }
      if (g.params !== null) {
        go['params'] = g.params;
      }
      gates.push(go);
    }
    out['gates'] = gates;
  }
  return out;
}

// GET /workers/{name}/loops —— 可用 loop 模式目录
export async function fetchWorkerLoops(conn: AtConnection, name: string): Promise<WorkerLoopModeInfo[]> {
  const path: string = `${RC_CTRL}/workers/${encodeURIComponent(name)}/loops`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  return parseLoopModeInfos(jsonOf(resp));
}

// GET /workers/{name}/loops/custom —— 已存自定义 loop 模式
export async function fetchWorkerLoopCustoms(conn: AtConnection, name: string): Promise<WorkerLoopCustomMode[]> {
  const path: string = `${RC_CTRL}/workers/${encodeURIComponent(name)}/loops/custom`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  return parseLoopCustomModes(jsonOf(resp));
}

// POST /workers/{name}/loops/custom —— 新建（409 重名 / 422 管道校验失败）
export async function createWorkerLoopCustom(conn: AtConnection, name: string,
  mode: WorkerLoopCustomMode): Promise<WorkerLoopCustomMode> {
  const path: string = `${RC_CTRL}/workers/${encodeURIComponent(name)}/loops/custom`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.POST, JSON.stringify(loopCustomToRecord(mode)), conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  return parseLoopCustomMode(jsonOf(resp));
}

// PUT /workers/{name}/loops/custom/{id} —— 整块替换（body.id 须等于路径 id，
// 否则 422；循环变更由服务端通知团队 Leader）
export async function updateWorkerLoopCustom(conn: AtConnection, name: string, modeId: string,
  mode: WorkerLoopCustomMode): Promise<WorkerLoopCustomMode> {
  const path: string =
    `${RC_CTRL}/workers/${encodeURIComponent(name)}/loops/custom/${encodeURIComponent(modeId)}`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.PUT, JSON.stringify(loopCustomToRecord(mode)), conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  return parseLoopCustomMode(jsonOf(resp));
}

// DELETE /workers/{name}/loops/custom/{id} —— 204 无 body
export async function deleteWorkerLoopCustom(conn: AtConnection, name: string, modeId: string): Promise<void> {
  const path: string =
    `${RC_CTRL}/workers/${encodeURIComponent(name)}/loops/custom/${encodeURIComponent(modeId)}`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.DELETE, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
}

// ---------- 编辑草稿 + 字段级 diff（Web Core buildDiff 对应段移植） ----------

// 编辑草稿（Web EditVal null=未改动 同口径；字段 = retry 组 4 键 + mem 组
// memory_manager_backend + reme 5 键 + basic/rate/ctx L1-only 组 20 键
// + loop 组 15 键（loop 配置，Web draft L166-180 + loopText 高级整块）。
// Web 各组走 EditMap 动态映射，本端按 ArkTS 纪律展平为显式字段——
// 键集合固定，行为等价）
export class RcDraft {
  // retry tab（L2 白名单 4 键，L1/L2 均可编辑）
  retryOn: boolean | null = null;
  maxRetries: string | null = null;
  backoffBase: string | null = null;
  backoffCap: string | null = null;
  // mem tab（L2 白名单键）
  memBackend: string | null = null;
  remeSummarize: boolean | null = null;
  remeInboxPush: boolean | null = null;
  remeInterval: string | null = null;
  remeDreamEnabled: boolean | null = null;
  remeDreamCron: string | null = null;
  // basic tab（L1-only；max_iters 不进草稿——只读，唯一编辑入口 = loop 门）
  shellTimeout: string | null = null;
  shellExecutable: string | null = null;
  autoTitle: boolean | null = null;
  // rate tab（L1-only 5 键，Core rateInts 表序）
  llmMaxConcurrent: string | null = null;
  llmMaxQpm: string | null = null;
  rateLimitPause: string | null = null;
  rateLimitJitter: string | null = null;
  acquireTimeout: string | null = null;
  // ctx tab（L1-only；context_manager_backend + light_context_config 嵌套 12 字段）
  ctxBackend: string | null = null;
  ctxDivisor: string | null = null;
  ctxDialogPath: string | null = null;
  compactEnabled: boolean | null = null;
  compactRatio: string | null = null;
  reserveRatio: string | null = null;
  pruningEnabled: boolean | null = null;
  pruningRecentN: string | null = null;
  pruningOldMax: string | null = null;
  pruningRecentMax: string | null = null;
  offloadDays: string | null = null;
  exemptExt: string | null = null;
  exemptTool: string | null = null;
  // loop tab（L2 白名单键 loop + max_iters 镜像；Web draft L166-180 同值域，
  // 门启停/参数独立草稿键——Web loopIterationOn 等 11 键 + loopText 高级整块）
  iterEnabled: boolean | null = null;
  iterValue: string | null = null;
  doomEnabled: boolean | null = null;
  doomWindow: string | null = null;
  doomThreshold: string | null = null;
  doomStages: DoomStageV[] | null = null;
  rubricEnabled: boolean | null = null;
  rubricPrompt: string | null = null;
  rubricInterventions: string | null = null;
  goalIters: string | null = null;
  goalTokens: string | null = null;
  missionIters: string | null = null;
  missionRetries: string | null = null;
  missionInstr: string | null = null;
  missionCmd: string | null = null;
  loopText: string | null = null;
}

// mergeLoopGates 结果（Web mergeLoopGates 返回 {merged, changed, invalid} 同形）
export class LoopMergeResult {
  loop: Record<string, Object> = {};
  // 任一草稿键非 null 且通过校验即 true（buildDiff 用它防空 loop 误入 diff）
  changed: boolean = false;
  invalid: string = '';
}

// diff 结果（Web buildDiff 返回 {diff, invalid} 同形）
export class RcDiffResult {
  diff: Record<string, Object> = {};
  // 非空 = 校验失败（调用方红字提示、不发送；Web invalid 同语义）
  invalid: string = '';
}

// loop 门参数合并（Web Core mergeLoopGates L176-303 同语义移植）。
// merged = 浅拷现 cfg.loop（recOf/shallowRec，无嵌套对象改写——iteration 等
// 子块经 sub() 取独立副本写回，避 bad-deep-clone-check）。sub(k) 懒拷贝：
// 现值缺失 → 新空记录（Web {...(loop[k]||{})}）；present → 子块独立浅拷。
// changed = Web 同语义：任一草稿键非 null 且通过校验即置 true（标量键
// 无条件置位；stages 仅实际写入时置位）——buildDiff 用它防「loop 现值缺失
// 且无 loop 编辑」时空对象误入 diff。校验失败即返回（invalid 非空）。
// 值域（Web 同款）：iteration 1..500 / doom window 2..100 + threshold 0..1
// + stages after≥1（action 直通 modify_prompt/stop，Web 不校验值域）/
// rubric prompt ≤4000 + interventions 1..10 / goal iters 1..500 +
// tokens 1..10000000 / mission iters 1..100 + retries 0..10 +
// instr ≤4000 + cmd ≤2000。
// sub() 仅在编辑分支内调用（Web L215-330 同款）：未编辑段不写空 {} 子记录，
// 否则浅拷合并后 stringify≠ 现值 → 空段混入 PUT 负载。
function mergeLoopGates(cfg: Record<string, Object>, d: RcDraft): LoopMergeResult {
  const res: LoopMergeResult = new LoopMergeResult();
  const curRaw: Record<string, Object> | null = recOf(cfg['loop']);
  const merged: Record<string, Object> = curRaw !== null ? shallowRec(curRaw) : {};
  const sub: (k: string) => Record<string, Object> = (k: string): Record<string, Object> => {
    const cur: Record<string, Object> | null = recOf(merged[k]);
    const m: Record<string, Object> = cur !== null ? shallowRec(cur) : {};
    merged[k] = m;
    return m;
  };
  const checkInt: (s: string, lo: number, hi: number) => number | null =
    (s: string, lo: number, hi: number): number | null => {
      const n: number = Number(s.trim());
      return (s.trim().length > 0 && Number.isInteger(n) && n >= lo && n <= hi) ? n : null;
    };
  if (d.iterEnabled !== null) {
    const it: Record<string, Object> = sub('iteration');
    it['enabled'] = d.iterEnabled;
    res.changed = true;
  }
  if (d.iterValue !== null) {
    const n: number | null = checkInt(d.iterValue, 1, 500);
    if (n === null) {
      res.invalid = t($r('app.string.at_rc_inv_loop_iter'));
      return res;
    }
    const it: Record<string, Object> = sub('iteration');
    it['max_iterations'] = n;
    res.changed = true;
  }
  if (d.doomEnabled !== null) {
    const doom: Record<string, Object> = sub('doom_loop');
    doom['enabled'] = d.doomEnabled;
    res.changed = true;
  }
  if (d.doomWindow !== null) {
    const n: number | null = checkInt(d.doomWindow, 2, 100);
    if (n === null) {
      res.invalid = t($r('app.string.at_rc_inv_loop_doom_window'));
      return res;
    }
    const doom: Record<string, Object> = sub('doom_loop');
    doom['window_size'] = n;
    res.changed = true;
  }
  if (d.doomThreshold !== null) {
    const s: string = d.doomThreshold.trim();
    const n: number = Number(s);
    if (s.length === 0 || !Number.isFinite(n) || n < 0 || n > 1) {
      res.invalid = t($r('app.string.at_rc_inv_loop_doom_threshold'));
      return res;
    }
    const doom: Record<string, Object> = sub('doom_loop');
    doom['similarity_threshold'] = n;
    res.changed = true;
  }
  if (d.doomStages !== null) {
    const doom: Record<string, Object> = sub('doom_loop');
    // Web 同款：仅校验 after≥1 整数；action 直通（modify_prompt/stop，
    // UI 枚举锁死值域），prompt 不校验
    const arr: Object[] = [];
    for (let i = 0; i < d.doomStages.length; i++) {
      const st: DoomStageV = d.doomStages[i];
      const a: number | null = st.after;
      if (a === null || !Number.isInteger(a) || a < 1) {
        res.invalid = t($r('app.string.at_rc_inv_loop_doom_stages'));
        return res;
      }
      const e: Record<string, Object> = {};
      e['after'] = a;
      e['action'] = st.action;
      e['prompt'] = st.prompt;
      arr.push(e);
    }
    const curStagesRaw: Object | undefined = doom['stages'];
    const curStages: Object[] = Array.isArray(curStagesRaw) ? curStagesRaw as Object[] : [];
    if (JSON.stringify(arr) !== JSON.stringify(curStages)) {
      doom['stages'] = arr;
      res.changed = true;
    }
  }
  if (d.rubricEnabled !== null) {
    const rb: Record<string, Object> = sub('rubric');
    rb['enabled'] = d.rubricEnabled;
    res.changed = true;
  }
  if (d.rubricPrompt !== null) {
    const s: string = d.rubricPrompt;
    if (s.length > 4000) {
      res.invalid = t($r('app.string.at_rc_inv_loop_rubric_prompt'));
      return res;
    }
    const rb: Record<string, Object> = sub('rubric');
    rb['prompt'] = s;
    res.changed = true;
  }
  if (d.rubricInterventions !== null) {
    const n: number | null = checkInt(d.rubricInterventions, 1, 10);
    if (n === null) {
      res.invalid = t($r('app.string.at_rc_inv_loop_rubric_interventions'));
      return res;
    }
    const rb: Record<string, Object> = sub('rubric');
    rb['max_interventions'] = n;
    res.changed = true;
  }
  if (d.goalIters !== null) {
    const n: number | null = checkInt(d.goalIters, 1, 500);
    if (n === null) {
      res.invalid = t($r('app.string.at_rc_inv_loop_goal_iters'));
      return res;
    }
    const goal: Record<string, Object> = sub('goal');
    goal['max_iterations'] = n;
    res.changed = true;
  }
  if (d.goalTokens !== null) {
    const n: number | null = checkInt(d.goalTokens, 1, 10000000);
    if (n === null) {
      res.invalid = t($r('app.string.at_rc_inv_loop_goal_tokens'));
      return res;
    }
    const goal: Record<string, Object> = sub('goal');
    goal['max_tokens'] = n;
    res.changed = true;
  }
  if (d.missionIters !== null) {
    const n: number | null = checkInt(d.missionIters, 1, 100);
    if (n === null) {
      res.invalid = t($r('app.string.at_rc_inv_loop_mission_iters'));
      return res;
    }
    const ms: Record<string, Object> = sub('mission');
    ms['max_iterations'] = n;
    res.changed = true;
  }
  if (d.missionRetries !== null) {
    const n: number | null = checkInt(d.missionRetries, 0, 10);
    if (n === null) {
      res.invalid = t($r('app.string.at_rc_inv_loop_mission_retries'));
      return res;
    }
    const ms: Record<string, Object> = sub('mission');
    ms['max_story_failures'] = n;
    res.changed = true;
  }
  if (d.missionInstr !== null) {
    const s: string = d.missionInstr;
    if (s.length > 4000) {
      res.invalid = t($r('app.string.at_rc_inv_loop_mission_instr'));
      return res;
    }
    const ms: Record<string, Object> = sub('mission');
    ms['verify_instructions'] = s;
    res.changed = true;
  }
  if (d.missionCmd !== null) {
    const s: string = d.missionCmd;
    if (s.length > 2000) {
      res.invalid = t($r('app.string.at_rc_inv_loop_mission_cmd'));
      return res;
    }
    const ms: Record<string, Object> = sub('mission');
    ms['verify_command'] = s;
    res.changed = true;
  }
  res.loop = merged;
  return res;
}

// max_iters 镜像值提取（Web L744-749 同防御口径）：合法整数且在 [lo,hi]
// → number，否则 null。正式校验在 mergeLoopGates（loopText 分支的
// iteration.max_iterations 走 num() 直读，此处兜底非整数/越界不写镜像）。
function checkIntLoose(s: string, lo: number, hi: number): number | null {
  const n: number = Number(s.trim());
  return (s.trim().length > 0 && Number.isInteger(n) && n >= lo && n <= hi) ? n : null;
}

// 字段级 diff——只发改动的顶层键（read-merge-write 契约）。
// 移植 Web Core buildDiff：retry 段（L2 白名单，无 l1 门）+ mem 段（L2 白名单）
// + loop 段（loop 配置，Web L710-756：loop 整块替换 + max_iters legacy 镜像，
// L2 白名单，无 l1 门——Go l2RuntimeConfigWhitelist 含 max_iters/loop）
// + shell/rate/ctx 三段（L454-608：basic shell/auto_title + rate 5 键 + ctx 嵌套，
// 全在 if(l1) 块内——L1-only 键，l1=false 不产 diff）。
// 值同当前值不入 diff（num 比对口径 = Web n !== num(cfg.x)）；null 草稿键跳过。
export function buildRcDiff(cfg: Record<string, Object> | null, d: RcDraft, l1: boolean): RcDiffResult {
  const res: RcDiffResult = new RcDiffResult();
  const diff: Record<string, Object> = res.diff;
  if (cfg === null) {
    return res;
  }
  // ── retry tab（Web buildDiff L476-497 同序同值域）──
  if (d.retryOn !== null && d.retryOn !== (cfg['llm_retry_enabled'] === true)) {
    diff['llm_retry_enabled'] = d.retryOn;
  }
  if (d.maxRetries !== null) {
    if (!isPosInt(d.maxRetries)) {
      res.invalid = t($r('app.string.at_rc_inv_max_retries'));
      return res;
    }
    const n: number = Number(d.maxRetries.trim());
    if (n !== num(cfg['llm_max_retries'])) {
      diff['llm_max_retries'] = n;
    }
  }
  if (d.backoffBase !== null) {
    if (!isPosNum(d.backoffBase)) {
      res.invalid = t($r('app.string.at_rc_inv_backoff_base'));
      return res;
    }
    const n: number = Number(d.backoffBase.trim());
    if (n !== num(cfg['llm_backoff_base'])) {
      diff['llm_backoff_base'] = n;
    }
  }
  if (d.backoffCap !== null) {
    if (!isPosNum(d.backoffCap)) {
      res.invalid = t($r('app.string.at_rc_inv_backoff_cap'));
      return res;
    }
    const n: number = Number(d.backoffCap.trim());
    if (n !== num(cfg['llm_backoff_cap'])) {
      diff['llm_backoff_cap'] = n;
    }
  }
  // ── mem tab ──
  // 记忆后端（L2 白名单键；Web L500-505 同口径：trim + 非空 + 变值才入 diff）
  if (d.memBackend !== null) {
    const v: string = d.memBackend.trim();
    if (v.length === 0) {
      res.invalid = t($r('app.string.at_rc_inv_mem_backend'));
      return res;
    }
    if (v !== strVal(cfg['memory_manager_backend'], '')) {
      diff['memory_manager_backend'] = v;
    }
  }
  // 长期记忆 reme_light_memory_config（L2 白名单键；Web L663-705 read-merge-write
  // 整块回写同语义：深拷当前块 → 逐键合并 → 有变才整块入 diff）。
  // setBool/setInt/setStr = Web L669-696 内联闭包的 ArkTS 同款（捕获 rmChanged，
  // 变值才写 + 置 changed；返回 '' 或 invalid 文案）
  const curRemeRaw: Record<string, Object> | null = recOf(cfg['reme_light_memory_config']);
  const curReme: Record<string, Object> = curRemeRaw !== null
    ? shallowRec(curRemeRaw)
    : {};
  let rmChanged: boolean = false;
  const setBool: (k: string, v: boolean | null) => string =
    (k: string, v: boolean | null): string => {
      if (v === null) {
        return '';
      }
      if (v !== (curReme[k] === true)) {
        curReme[k] = v;
        rmChanged = true;
      }
      return '';
    };
  const setInt: (k: string, v: string | null, lo: number, hi: number) => string =
    (k: string, v: string | null, lo: number, hi: number): string => {
      if (v === null) {
        return '';
      }
      const s: string = v.trim();
      if (!/^\d+$/.test(s) || Number(s) < lo || Number(s) > hi) {
        return tf($r('app.string.at_rc_inv_reme_int'), lo, hi);
      }
      const n: number = Number(s);
      if (n !== num(curReme[k])) {
        curReme[k] = n;
        rmChanged = true;
      }
      return '';
    };
  const setStr: (k: string, v: string | null, max: number) => string =
    (k: string, v: string | null, max: number): string => {
      if (v === null) {
        return '';
      }
      const s: string = v.trim();
      if (s.length > max) {
        return tf($r('app.string.at_rc_inv_reme_str'), max);
      }
      if (s !== strVal(curReme[k], '')) {
        curReme[k] = s;
        rmChanged = true;
      }
      return '';
    };
  let bad: string = setBool('summarize_when_compact', d.remeSummarize);
  if (bad.length === 0) {
    bad = setBool('inbox_push_enabled', d.remeInboxPush);
  }
  if (bad.length === 0) {
    bad = setInt('auto_memory_interval', d.remeInterval, 1, 1440);
  }
  if (bad.length === 0) {
    bad = setBool('dream_cron_enabled', d.remeDreamEnabled);
  }
  if (bad.length === 0) {
    bad = setStr('dream_cron', d.remeDreamCron, 200);
  }
  if (bad.length > 0) {
    res.invalid = bad;
    return res;
  }
  if (rmChanged) {
    diff['reme_light_memory_config'] = curReme;
  }
  // ── loop 段（Web buildDiff L710-756；L2 白名单，无 l1 门）──
  // 高级整块 JSON 优先：loopText 非空（trim）→ JSON.parse 整块替换 loop
  // （覆盖门编辑；非法 → invalid 拦截）；否则 mergeLoopGates 门参数合并，
  // 序列化 ≠ 现 loop 才入 diff。max_iters legacy 镜像：编辑了 iteration 门
  // （或整块 JSON 含 iteration.max_iterations）且镜像值 ≠ 现 max_iters →
  // 入 diff（Web L744-753 同口径）。
  const clRaw: Object | undefined = cfg['loop'];
  const curLoopJson: string = clRaw === undefined ? 'null' : JSON.stringify(clRaw);
  let loopObj: Record<string, Object> | null = null;
  let loopChanged: boolean = false;
  let mirrorVal: number | null = null;
  // 高级整块 JSON 分支（Web buildDiff L415-438 同口径）：非空（trim）→
  // parse 整块替换；mirror 仅 loop 实际入 diff 时置位（Web L426-437 在
  // stringify 不等 if 内——用户原样回填现值不产 max_iters 假 diff）
  const textBranch: boolean = d.loopText !== null && d.loopText.trim().length > 0;
  if (textBranch) {
    let parsed: Record<string, Object>;
    // textBranch 蕴含非 null，但 ArkTS 经中间布尔不做属性收窄 → 先绑局部
    const lt: string = d.loopText !== null ? d.loopText : '';
    try {
      const pv: Object = JSON.parse(lt);
      parsed = recOf(pv) ?? {};
    } catch (_e) {
      res.invalid = t($r('app.string.at_rc_inv_loop_json'));
      return res;
    }
    loopObj = parsed;
    loopChanged = true;
  } else {
    const mg: LoopMergeResult = mergeLoopGates(cfg, d);
    if (mg.invalid.length > 0) {
      res.invalid = mg.invalid;
      return res;
    }
    loopObj = mg.loop;
    loopChanged = mg.changed;
    // Web L442-446 同口径：merge 分支 mirror 独立于 diff 入不入
    // （合法 iterValue 1..500 即置）
    if (d.iterValue !== null) {
      mirrorVal = checkIntLoose(d.iterValue, 1, 500);
    }
  }
  if (loopObj !== null) {
    if (loopChanged && JSON.stringify(loopObj) !== curLoopJson) {
      diff['loop'] = loopObj;
      if (textBranch) {
        const iterRec: Record<string, Object> | null = recOf(loopObj['iteration']);
        if (iterRec !== null) {
          mirrorVal = num(iterRec['max_iterations']);
        }
      }
    }
    if (mirrorVal !== null && mirrorVal !== num(cfg['max_iters'])) {
      diff['max_iters'] = mirrorVal;
    }
  }
  // ── shell/rate/ctx：L1-only 三段（Web Core buildDiff L454-608，全在 if(l1) 内）──
  if (l1) {
    // basic 段（Web L454-483）：shell 超时/可执行文件 + auto_title 深拷合并。
    // max_iters 刻意不入 diff（既定：唯一编辑入口 = loop iteration
    // 门；basic tab 只读展示 lv.iterationMax ?? cfg.max_iters）
    if (d.shellTimeout !== null) {
      // Web InputNumber min=1 max=86400（View basic tab 同款）
      if (!isPosInt(d.shellTimeout) || Number(d.shellTimeout.trim()) > 86400) {
        res.invalid = t($r('app.string.at_rc_inv_shell_timeout'));
        return res;
      }
      const n: number = Number(d.shellTimeout.trim());
      if (n !== num(cfg['shell_command_timeout'])) {
        diff['shell_command_timeout'] = n;
      }
    }
    if (d.shellExecutable !== null) {
      const v: string = d.shellExecutable.trim();
      if (v.length === 0) {
        res.invalid = t($r('app.string.at_rc_inv_shell_exec'));
        return res;
      }
      if (v !== strVal(cfg['shell_command_executable'], '')) {
        diff['shell_command_executable'] = v;
      }
    }
    if (d.autoTitle !== null) {
      const curAtRaw: Record<string, Object> | null = recOf(cfg['auto_title_config']);
      // 浅拷即可（只改 enabled 键，余键随块入 diff——避 bad-deep-clone-check）
      const curAt: Record<string, Object> = curAtRaw !== null ? shallowRec(curAtRaw) : {};
      if (d.autoTitle !== (curAt['enabled'] === true)) {
        curAt['enabled'] = d.autoTitle;
        diff['auto_title_config'] = curAt;
      }
    }
    // rate 段（Web L485-505）：5 键表（Core rateInts 同序），整数 + 范围，
    // 变值才入 diff
    const setRate: (k: string, v: string | null, lo: number, hi: number, msg: string) => string =
      (k: string, v: string | null, lo: number, hi: number, msg: string): string => {
        if (v === null) {
          return '';
        }
        const s: string = v.trim();
        if (!/^\d+$/.test(s) || Number(s) < lo || Number(s) > hi) {
          return msg;
        }
        const n: number = Number(s);
        if (n !== num(cfg[k])) {
          diff[k] = n;
        }
        return '';
      };
    let badRate: string = setRate('llm_max_concurrent', d.llmMaxConcurrent, 1, 10000,
      t($r('app.string.at_rc_inv_rate_concurrent')));
    if (badRate.length === 0) {
      badRate = setRate('llm_max_qpm', d.llmMaxQpm, 0, 1000000,
        t($r('app.string.at_rc_inv_rate_qpm')));
    }
    if (badRate.length === 0) {
      badRate = setRate('llm_rate_limit_pause', d.rateLimitPause, 0, 3600,
        t($r('app.string.at_rc_inv_rate_pause')));
    }
    if (badRate.length === 0) {
      badRate = setRate('llm_rate_limit_jitter', d.rateLimitJitter, 0, 3600,
        t($r('app.string.at_rc_inv_rate_jitter')));
    }
    if (badRate.length === 0) {
      badRate = setRate('llm_acquire_timeout', d.acquireTimeout, 1, 3600,
        t($r('app.string.at_rc_inv_rate_acquire')));
    }
    if (badRate.length > 0) {
      res.invalid = badRate;
      return res;
    }
    // ctx 段（Web L508-608）：context_manager_backend 顶层 diff + 其余
    // light_context_config 深拷合并（read-merge-write，与上方 mem reme 段
    // 同语义：深拷现块 → 逐键合并 → 变值才整块入 diff）。
    if (d.ctxBackend !== null) {
      const cb: string = d.ctxBackend.trim();
      if (cb.length === 0) {
        res.invalid = t($r('app.string.at_rc_inv_ctx_backend'));
        return res;
      }
      if (cb !== strVal(cfg['context_manager_backend'], '')) {
        diff['context_manager_backend'] = cb;
      }
    }
    const curLcRaw: Record<string, Object> | null = recOf(cfg['light_context_config']);
    // 两层浅拷（curLc + 两子块独立副本；本段只改这三层自身的键、数组整体
    // 替换不改内部 → 与深拷语义等价，避 bad-deep-clone-check）
    const curLc: Record<string, Object> = curLcRaw !== null ? shallowRec(curLcRaw) : {};
    const compactRaw: Record<string, Object> | null = recOf(curLc['context_compact_config']);
    const compact: Record<string, Object> = compactRaw !== null ? shallowRec(compactRaw) : {};
    const pruningRaw: Record<string, Object> | null = recOf(curLc['tool_result_pruning_config']);
    const pruning: Record<string, Object> = pruningRaw !== null ? shallowRec(pruningRaw) : {};
    let lcChanged: boolean = false;
    const putLc: (obj: Record<string, Object>, k: string, n: Object) => void =
      (obj: Record<string, Object>, k: string, n: Object): void => {
        if (obj[k] !== n) {
          obj[k] = n;
          lcChanged = true;
        }
      };
    const ctxInt: (k: string, v: string | null, lo: number, hi: number) => string =
      (k: string, v: string | null, lo: number, hi: number): string => {
        if (v === null) {
          return '';
        }
        const s: string = v.trim();
        if (!/^\d+$/.test(s) || Number(s) < lo || Number(s) > hi) {
          return tf($r('app.string.at_rc_inv_ctx_int'), lo, hi);
        }
        const n: number = Number(s);
        putLc(pruning, k, n);
        return '';
      };
    const ctxRatio: (k: string, v: string | null) => string =
      (k: string, v: string | null): string => {
        if (v === null) {
          return '';
        }
        const s: string = v.trim();
        const n: number = Number(s);
        if (s.length === 0 || !Number.isFinite(n) || n <= 0 || n >= 1) {
          return t($r('app.string.at_rc_inv_ctx_ratio'));
        }
        putLc(compact, k, n);
        return '';
      };
    let lcBad: string = '';
    // 词元估算除数（实盘 4.0——可为小数，>0..10000；Web L568-577）
    if (d.ctxDivisor !== null) {
      const s: string = d.ctxDivisor.trim();
      const n: number = Number(s);
      if (s.length === 0 || !Number.isFinite(n) || n <= 0 || n > 10000) {
        lcBad = t($r('app.string.at_rc_inv_ctx_divisor'));
      } else {
        putLc(curLc, 'token_count_estimate_divisor', n);
      }
    }
    if (lcBad.length === 0 && d.ctxDialogPath !== null) {
      putLc(curLc, 'dialog_path', d.ctxDialogPath.trim());
    }
    if (lcBad.length === 0 && d.compactEnabled !== null) {
      putLc(compact, 'enabled', d.compactEnabled);
    }
    if (lcBad.length === 0) {
      lcBad = ctxRatio('compact_threshold_ratio', d.compactRatio);
    }
    if (lcBad.length === 0) {
      lcBad = ctxRatio('reserve_threshold_ratio', d.reserveRatio);
    }
    if (lcBad.length === 0 && d.pruningEnabled !== null) {
      putLc(pruning, 'enabled', d.pruningEnabled);
    }
    if (lcBad.length === 0) {
      lcBad = ctxInt('pruning_recent_n', d.pruningRecentN, 0, 100000);
    }
    if (lcBad.length === 0) {
      lcBad = ctxInt('pruning_old_msg_max_bytes', d.pruningOldMax, 0, 1000000000);
    }
    if (lcBad.length === 0) {
      lcBad = ctxInt('pruning_recent_msg_max_bytes', d.pruningRecentMax, 0, 1000000000);
    }
    if (lcBad.length === 0) {
      lcBad = ctxInt('offload_retention_days', d.offloadDays, 1, 3650);
    }
    if (lcBad.length === 0 && d.exemptExt !== null) {
      const arr: string[] = splitCsv(d.exemptExt);
      const curRaw: Object = pruning['exempt_file_extensions'];
      const curArr: Object[] = Array.isArray(curRaw) ? curRaw as Object[] : [];
      if (JSON.stringify(arr) !== JSON.stringify(curArr)) {
        putLc(pruning, 'exempt_file_extensions', arr);
      }
    }
    if (lcBad.length === 0 && d.exemptTool !== null) {
      const arr: string[] = splitCsv(d.exemptTool);
      const curRaw: Object = pruning['exempt_tool_names'];
      const curArr: Object[] = Array.isArray(curRaw) ? curRaw as Object[] : [];
      if (JSON.stringify(arr) !== JSON.stringify(curArr)) {
        putLc(pruning, 'exempt_tool_names', arr);
      }
    }
    if (lcBad.length > 0) {
      res.invalid = lcBad;
      return res;
    }
    if (lcChanged) {
      curLc['context_compact_config'] = compact;
      curLc['tool_result_pruning_config'] = pruning;
      diff['light_context_config'] = curLc;
    }
  }
  return res;
}

// 响应数组宽容取值（loops 端点响应体 = 数组，jsonOf 只收对象 → 此处直取）
function arrValOf(v: Object | null): Object[] {
  return Array.isArray(v) ? v as Object[] : [];
}

// ---------- loop 模板 → gate 序列化（Web createViaTemplate L620-648） ----------

// 模板 nonce（Web Math.random().toString(36).slice(2,8) 同款短随机）
export function loopNonce(): string {
  return `${Date.now()}-${Math.random().toString(36).slice(2, 6)}`;
}

// LOOP_GATE_DEFS 查表（7 种 gate 固定集合，未知 id 返回 null 跳过）
function getGateDef(g: string): LoopGateDef | null {
  if (g === 'iteration') {
    return LOOP_GATE_DEFS.iteration;
  }
  if (g === 'doom_loop') {
    return LOOP_GATE_DEFS.doom_loop;
  }
  if (g === 'token_budget') {
    return LOOP_GATE_DEFS.token_budget;
  }
  if (g === 'timeout') {
    return LOOP_GATE_DEFS.timeout;
  }
  if (g === 'tool_call_budget') {
    return LOOP_GATE_DEFS.tool_call_budget;
  }
  if (g === 'qualitative_rubric') {
    return LOOP_GATE_DEFS.qualitative_rubric;
  }
  if (g === 'completion_rubric') {
    return LOOP_GATE_DEFS.completion_rubric;
  }
  return null;
}

// gate 默认参数深拷（Web structuredClone 同款——ArkTS 无 structuredClone，
// record/数组逐层递归深拷，避 bad-deep-clone-check）。doom_loop.defaults.stages
// 是嵌套 record 数组：值必须递归，否则与 LOOP_GATE_DEFS 共享引用可被回灌。
function copyGateDefaults(v: Object): Object {
  if (Array.isArray(v)) {
    const arr: Object[] = [];
    for (let i = 0; i < v.length; i++) {
      arr.push(copyGateDefaults(v[i]));
    }
    return arr;
  }
  const rec: Record<string, Object> | null = recOf(v);
  if (rec !== null) {
    const out: Record<string, Object> = {};
    const keys: string[] = Object.keys(rec);
    for (let i = 0; i < keys.length; i++) {
      const val: Object | undefined = rec[keys[i]];
      if (val !== undefined) {
        out[keys[i]] = copyGateDefaults(val);
      }
    }
    return out;
  }
  return v;
}

// 按模板建 gate 序列（Web createViaTemplate：模板 gate 序列 × gatesOn 勾选
// （!== false = 未点掉即保留）× id 加 nonce 去重，enabled 全 true）。
// 面板模板区与「按模板创建自定义模式」共用。
export function loopTemplateToGates(
  tmplId: string,
  gatesOn: Record<string, boolean>,
  nonce: string
): Record<string, Object>[] {
  const seq: string[] | undefined = LOOP_TEMPLATES[tmplId];
  const out: Record<string, Object>[] = [];
  if (seq === undefined) {
    return out;
  }
  for (let i = 0; i < seq.length; i++) {
    const g: string = seq[i];
    if (gatesOn[g] === false) {
      continue;
    }
    const def: LoopGateDef | null = getGateDef(g);
    if (def === null) {
      continue;
    }
    const e: Record<string, Object> = {};
    e['id'] = `${g}-${nonce}`;
    e['type'] = g;
    e['enabled'] = true;
    e['hasEnabled'] = true;
    e['params'] = copyGateDefaults(def.defaults);
    out.push(e);
  }
  return out;
}
