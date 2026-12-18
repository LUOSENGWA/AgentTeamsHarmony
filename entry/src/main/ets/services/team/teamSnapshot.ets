/*
 * 团队域 · 入口快照
 *
 * 定位 = 渲染层快路径（只渲染、不合并）：
 *   进页先渲染本地快照（带「已缓存 HH:MM」标记，页面复用 hhmmOf，crdCore.ets:345）；
 *   后台再验证 = 照常 loadTeamData（teamData.ets:51）；取数失败时数据层继续
 *   throw，页面 failCount/失败卡不受影响—— 快照是页面级
 *   渲染便利，不是数据层兜底。本文件纯函数 + atc 读写：无 UI、无
 *   网络、无页面 import（纯函数 AtSwr 风格可单测）。
 *
 * 存储：复用 atc 统一二级缓存（不造第二层缓存）
 *   key      = tm::snap::{acct}::{connLabel} —— acct = serverKey:mxid，按
 *              「服务器 + 账号」隔离（与 CRD 缓存键同口径 crdCacheKey）；
 *              同 mxid 异 server / 同 server 异账号都不共享
 *   信封     = { v:1, hasToken, kinds: { <kind>: { ok, ts, data } } }
 *   data     = 该 kind 模型的 JSON.stringify（structure=TeamStructure，余四类=数组）
 *   acct     = storageAcctOf(conn)（serverKey:mxid）—— 与 clearConnection /
 *              removeAccount 传给 atcClearAccount 同值（cacheStore 按信封 acct
 *              匹配删键），登出/移除清理即带走快照
 *   cls      = 'tm' —— 与其他团队键同受上限/prune 约束
 *   TTL      = 30000 ms —— 与 TM_ST_TTL_MS（teamFetch.ets:114）、CRD_TTL_MS
 *              （crdCore.ets:181）同档；新鲜度只决定「跳不跳取数」，渲染与
 *              年龄无关（陈旧照渲染 + 标记）
 *
 * 逐 kind 诚实 ts（saveCrdCache 先例，crdCore.ets:273）：
 *   ok=true  = 该 kind 本轮取数成功 → data = 新值，ts = now；
 *   ok=false = 该 kind 本轮未取成（拉取失败 / L2 无管理面）→ 保留旧 data 与
 *              旧 ts；不混新旧、不造假新鲜度。
 *
 * 已知口径：TeamDataLoadResult（teamData.ets:34）不携带管理面
 * 四类的逐 kind 错误 —— fetchTeamAdmin 的 humans/managers 软降级吞异常
 * （teamFetch.ets:65-106）—— 故 admin 非空时四类同标 ok=true（软降级空数组与
 * 现网取数同渲染语义）；逐 kind 取数后给精确 per-kind ok。
 *
 * 永不 throw 纪律：任何读/解析/写故障静默降级 ——
 *   损坏 / JSON 故障 / v≠1 / kinds 缺失 → loadTeamSnapshot = null（按冷启动）；
 *   单 kind 缺失或 data 不可解析 → 该 kind 解析结果为空值（structure=null、列表=[]）；
 *   atc 读写失败 → no-op（静默、不打日志 —— 缓存写失败不挡主链路）。
 *
 * 秘密红线：快照只携带 team/worker/human/manager/structure 五个
 *   形状，token/凭据永不入盘。
 */
import { AtConnection, connLabel } from '../ConnectionStore';
import { storageAcctOf } from '../AccountScope';
import { atcKey, atcGet, atcSet, AtcEntry } from '../cache/cacheStore';
import { objOf, strOf, numOf, boolOf, strArrOf, hasBoolField } from '../JsonUtil';
import {
  McpServerInfo, TeamMemberRef, TeamStructure, TeamInfo, WorkerInfo,
  HumanInfo, ManagerInfo, TeamAdmin, SpawnNode, WorkerSpawnGroup, WorkerTreeTeam
} from './teamTypes';
import { TeamDataLoadResult } from './teamData';

// v=1 信封（读端遇其他值一律 null = 自动冷启动，无迁移代码）
const TEAM_SNAP_V: number = 1;
// 新鲜窗口 = 30000 ms（与团队面/CRD 面同档）
const TEAM_SNAP_TTL_MS: number = 30000;
// 五 kind
export const TEAM_SNAP_KINDS: string[] = ['structure', 'teams', 'workers', 'humans', 'managers'];

// 逐 kind 子对象（JSON 形状 = { ok, ts, data }）
export class TeamSnapshotKind {
  // true = 该 kind 在写入本快照的那一轮取数成功（口径见文件头）
  ok: boolean = false;
  // 该 kind 的成功时间（ms）；失败 kind 保留旧 ts（诚实 ts）
  ts: number = 0;
  // 序列化载荷（JSON 文本）；'' = 缺失/损坏
  data: string = '';
}

// 快照信封（JSON 形状 = { v, hasToken, kinds }）；解析便利值（structure/四列表）
// 由 parseTeamSnapshot 填充：缺失/不可解析 → null/空数组，永不 throw
export class TeamSnapshot {
  v: number = TEAM_SNAP_V;
  // 写入本轮的管理面鉴权态（controller_token !== 'none'）
  hasToken: boolean = false;
  kinds: Record<string, TeamSnapshotKind> = {};
  structure: TeamStructure | null = null;
  teams: TeamInfo[] = [];
  workers: WorkerInfo[] = [];
  humans: HumanInfo[] = [];
  managers: ManagerInfo[] = [];
}

// ---------- 键 / 读 / 写 ----------

/** 快照键 = tm::snap::{connLabel}（按连接隔离；conn 标签段与 CRD 缓存键同源，
 * crdCacheKey，crdCore.ets:184）。 */
export function teamSnapshotKey(conn: AtConnection): string {
  // 账号 + 连接双定址：快照含 humans/teams/workers 管理面数据（L1 可见、L2 不该读到），
  // 只按 connLabel 会让同控制器下切账号后读到上一账号的快照。
  const acct: string = storageAcctOf(conn);
  return atcKey(['tm', 'snap', acct.length > 0 ? acct : 'anon', connLabel(conn)]);
}

/** 读快照（atcGet + v 闸门解析）；无键/损坏/版本不符 → null（冷启动）。永不 throw。 */
export async function loadTeamSnapshot(conn: AtConnection): Promise<TeamSnapshot | null> {
  const entry: AtcEntry | null = await atcGet(teamSnapshotKey(conn));
  if (entry === null) {
    return null;
  }
  return parseTeamSnapshot(entry.data);
}

/**
 * 写快照（成功路径专用；调用方 fire-and-forget）。逐 kind 诚实 ts：本轮未取成
 * 的 kind 保旧值 + 旧 ts（saveCrdCache 先例，crdCore.ets:273）。永不 throw
 * （任何失败 = 静默 no-op，不打日志 —— 缓存写失败不挡主链路）。
 */
export async function saveTeamSnapshot(conn: AtConnection, r: TeamDataLoadResult): Promise<void> {
  try {
    const key: string = teamSnapshotKey(conn);
    const entry: AtcEntry | null = await atcGet(key);
    const prev: TeamSnapshot | null = entry !== null ? parseTeamSnapshot(entry.data) : null;
    const now: number = Date.now();
    const kinds: Record<string, Object> = {};
    // structure：structureOk = 本轮 /teams/structure 成功（loadTeamData 编排，teamData.ets:51）
    if (r.structureOk && r.structure !== null) {
      kinds['structure'] = kindEnvelope(true, now, JSON.stringify(r.structure));
    } else {
      kinds['structure'] = carriedKind(prev, 'structure');
    }
    // 管理面四类：admin 非空 = 本轮取数成功（口径局限见文件头）
    const admin: TeamAdmin | null = r.admin;
    if (admin !== null) {
      kinds['teams'] = kindEnvelope(true, now, JSON.stringify(admin.teams));
      kinds['workers'] = kindEnvelope(true, now, JSON.stringify(admin.workers));
      kinds['humans'] = kindEnvelope(true, now, JSON.stringify(admin.humans));
      kinds['managers'] = kindEnvelope(true, now, JSON.stringify(admin.managers));
    } else {
      kinds['teams'] = carriedKind(prev, 'teams');
      kinds['workers'] = carriedKind(prev, 'workers');
      kinds['humans'] = carriedKind(prev, 'humans');
      kinds['managers'] = carriedKind(prev, 'managers');
    }
    const payload: Record<string, Object> = {};
    payload['v'] = TEAM_SNAP_V;
    payload['hasToken'] = r.hasToken;
    payload['kinds'] = kinds;
    // acct = storageAcctOf(conn)（登出/移除清理同值，AccountScope 统一）；
    // list='' = 不做 atc 级列表裁剪（每 kind 数据是已序列化字符串字段，
    // 与 CRD 缓存同口径，saveCrdCache，crdCore.ets:273）
    await atcSet(key, JSON.stringify(payload),
      { ttlMs: TEAM_SNAP_TTL_MS, cls: 'tm', acct: storageAcctOf(conn), list: '' });
  } catch (e) {
    // 静默：缓存写失败不影响主链路（saveCrdCache 先例）
  }
}

/**
 * 写快照 · 人员列表轻量路径（TeamMemberListPage 专用）：只刷新 humans kind，
 * 其余四类 carry 旧值 + 旧 ts（同 saveTeamSnapshot 的诚实 ts 纪律）。键/TTL/acct
 * 与 saveTeamSnapshot 同源（tm::snap::{connLabel}），两页互读同一快照。
 * 永不 throw（调用方 fire-and-forget）。
 */
export async function saveHumansSnapshot(conn: AtConnection, humans: HumanInfo[], hasToken: boolean): Promise<void> {
  try {
    const key: string = teamSnapshotKey(conn);
    const entry: AtcEntry | null = await atcGet(key);
    const prev: TeamSnapshot | null = entry !== null ? parseTeamSnapshot(entry.data) : null;
    const now: number = Date.now();
    const kinds: Record<string, Object> = {};
    kinds['humans'] = kindEnvelope(true, now, JSON.stringify(humans));
    kinds['structure'] = carriedKind(prev, 'structure');
    kinds['teams'] = carriedKind(prev, 'teams');
    kinds['workers'] = carriedKind(prev, 'workers');
    kinds['managers'] = carriedKind(prev, 'managers');
    const payload: Record<string, Object> = {};
    payload['v'] = TEAM_SNAP_V;
    payload['hasToken'] = hasToken;
    payload['kinds'] = kinds;
    await atcSet(key, JSON.stringify(payload),
      { ttlMs: TEAM_SNAP_TTL_MS, cls: 'tm', acct: storageAcctOf(conn), list: '' });
  } catch (e) {
    // 静默：缓存写失败不影响主链路（saveCrdCache 先例）
  }
}

// ---------- 解析（纯函数；AtSwr 风格可单测） ----------

/**
 * 信封解析（纯）。v 闸门（parseCrdCache 同模式，crdCore.ets:210）：
 * 非对象 / v≠1 / kinds 缺失 → null（旧版本快照 = 自动冷启动，无迁移）。
 * 单 kind 缺失或 data 不可解析 → 该 kind 空值（ok=false、data=''），永不 throw。
 */
export function parseTeamSnapshot(raw: string): TeamSnapshot | null {
  if (raw.length === 0) {
    return null;
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (e) {
    return null;
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  if (rec === null) {
    return null;
  }
  if (numOf(rec, 'v', 0) !== TEAM_SNAP_V) {
    return null;
  }
  const kindsRec: Record<string, Object> | null = objOf(rec['kinds']);
  if (kindsRec === null) {
    return null;
  }
  const out: TeamSnapshot = new TeamSnapshot();
  out.hasToken = boolOf(rec, 'hasToken', false);
  for (const kind of TEAM_SNAP_KINDS) {
    out.kinds[kind] = kindFromJson(objOf(kindsRec[kind]));
  }
  out.structure = structureOf(out.kinds['structure']);
  out.teams = teamsOf(out.kinds['teams']);
  out.workers = workersOf(out.kinds['workers']);
  out.humans = humansOf(out.kinds['humans']);
  out.managers = managersOf(out.kinds['managers']);
  return out;
}

/** kind 子对象解析；缺失 → 默认空 kind（ok=false、ts=0、data=''）。 */
function kindFromJson(rec: Record<string, Object> | null): TeamSnapshotKind {
  const k: TeamSnapshotKind = new TeamSnapshotKind();
  if (rec === null) {
    return k;
  }
  k.ok = boolOf(rec, 'ok', false);
  k.ts = numOf(rec, 'ts', 0);
  const dataVal: Object = rec['data'];
  if (typeof dataVal === 'string') {
    const dataStr: string = dataVal as string;
    // data 不可解析 → 置空（解析便利值随之空值；永不 throw）
    let valid: boolean = true;
    try {
      JSON.parse(dataStr);
    } catch (e) {
      valid = false;
    }
    if (valid) {
      k.data = dataStr;
    }
  }
  return k;
}

/** 逐 kind 最新 ts（ms）；空快照（无有效 ts）= 0。 */
function latestKindTs(s: TeamSnapshot): number {
  let latest: number = 0;
  const names: string[] = Object.keys(s.kinds);
  for (let i = 0; i < names.length; i++) {
    const k: TeamSnapshotKind = s.kinds[names[i]];
    if (k.ts > latest) {
      latest = k.ts;
    }
  }
  return latest;
}

/** 快照年龄 = now − 逐 kind 最新 ts（「已缓存 HH:MM」标记取最新 kind ts）。 */
export function snapshotAgeMs(s: TeamSnapshot): number {
  return Date.now() - latestKindTs(s);
}

/** 新鲜判定（30000 ms 窗口）；age>=0 守卫同 atcIsFresh 口径（cacheStore.ets:80）。 */
export function isSnapshotFresh(s: TeamSnapshot): boolean {
  const age: number = snapshotAgeMs(s);
  return age >= 0 && age <= TEAM_SNAP_TTL_MS;
}

// ---------- 写端内部 helper ----------

function kindEnvelope(ok: boolean, ts: number, data: string): Record<string, Object> {
  const o: Record<string, Object> = {};
  o['ok'] = ok;
  o['ts'] = ts;
  o['data'] = data;
  return o;
}

/** 本轮未取成的 kind → 保旧值 + 旧 ts（ok=false）；无旧值 → 空。 */
function carriedKind(prev: TeamSnapshot | null, kind: string): Record<string, Object> {
  const k: TeamSnapshotKind | undefined = prev !== null ? prev.kinds[kind] : undefined;
  if (k !== undefined && k.data.length > 0) {
    return kindEnvelope(false, k.ts, k.data);
  }
  return kindEnvelope(false, 0, '');
}

// ---------- 读端 model 反序列化（字段名 = 模型字段名，JSON.stringify 往返同形；
// 注意与 teamParse.ets 的 wire 解析器（snake_case 控制器键）不同源，不可复用） ----------

/** kind data（JSON 数组文本）→ Object[]；空/不可解析/非数组 → []。 */
function jsonListOf(k: TeamSnapshotKind): Object[] {
  if (k.data.length === 0) {
    return [];
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(k.data) as Object;
  } catch (e) {
    return [];
  }
  return Array.isArray(parsed) ? parsed as Object[] : [];
}

/** Record 内 string→string 映射（WorkerInfo.env）；缺失/非对象 → {}。 */
function strMapOf(rec: Record<string, Object>, key: string): Record<string, string> {
  const out: Record<string, string> = {};
  const v: Object = rec[key];
  if (typeof v === 'object' && v !== null && !Array.isArray(v)) {
    const m: Record<string, Object> = v as Record<string, Object>;
    const names: string[] = Object.keys(m);
    for (let i = 0; i < names.length; i++) {
      const k: string = names[i];
      const val: Object = m[k];
      if (typeof val === 'string') {
        out[k] = val as string;
      }
    }
  }
  return out;
}

function workerFromJson(rec: Record<string, Object>): WorkerInfo {
  const w: WorkerInfo = new WorkerInfo();
  w.name = strOf(rec, 'name', '');
  w.phase = strOf(rec, 'phase', '');
  w.state = strOf(rec, 'state', '');
  w.model = strOf(rec, 'model', '');
  w.modelProvider = strOf(rec, 'modelProvider', '');
  w.subagentModel = strOf(rec, 'subagentModel', '');
  w.runtime = strOf(rec, 'runtime', '');
  w.runtimeDeprecated = boolOf(rec, 'runtimeDeprecated', false);
  w.image = strOf(rec, 'image', '');
  w.containerState = strOf(rec, 'containerState', '');
  w.matrixUserID = strOf(rec, 'matrixUserID', '');
  w.roomID = strOf(rec, 'roomID', '');
  w.team = strOf(rec, 'team', '');
  w.role = strOf(rec, 'role', '');
  w.message = strOf(rec, 'message', '');
  w.version = strOf(rec, 'version', '');
  w.skills = strArrOf(rec, 'skills');
  const rawMcps: Object = rec['mcpServers'];
  if (Array.isArray(rawMcps)) {
    for (const item of rawMcps as Object[]) {
      const mrec: Record<string, Object> | null = objOf(item);
      if (mrec !== null) {
        const m: McpServerInfo = new McpServerInfo();
        m.name = strOf(mrec, 'name', '');
        m.url = strOf(mrec, 'url', '');
        m.transport = strOf(mrec, 'transport', '');
        w.mcpServers.push(m);
      }
    }
  }
  w.agentStatus = strOf(rec, 'agentStatus', '');
  w.runningTaskCount = numOf(rec, 'runningTaskCount', 0);
  w.lastRunAt = strOf(rec, 'lastRunAt', '');
  w.lastFinishAt = strOf(rec, 'lastFinishAt', '');
  w.env = strMapOf(rec, 'env');
  w.envEditable = boolOf(rec, 'envEditable', false);
  w.envEditableSet = hasBoolField(rec, 'envEditable');
  return w;
}

function teamFromJson(rec: Record<string, Object>): TeamInfo {
  const tm: TeamInfo = new TeamInfo();
  tm.name = strOf(rec, 'name', '');
  tm.teamName = strOf(rec, 'teamName', '');
  tm.phase = strOf(rec, 'phase', '');
  tm.description = strOf(rec, 'description', '');
  tm.leaderName = strOf(rec, 'leaderName', '');
  // admin 同 parseTeam（快照命中路径也须回填管理员；缺省/旧快照 → ''）
  const adminRec: Record<string, Object> | null = objOf(rec['admin']);
  tm.admin = adminRec !== null ? strOf(adminRec, 'name', '') : '';
  tm.readyWorkers = numOf(rec, 'readyWorkers', 0);
  tm.totalWorkers = numOf(rec, 'totalWorkers', 0);
  tm.message = strOf(rec, 'message', '');
  const rawMembers: Object = rec['workerMembers'];
  if (Array.isArray(rawMembers)) {
    for (const item of rawMembers as Object[]) {
      const mrec: Record<string, Object> | null = objOf(item);
      if (mrec !== null) {
        const m: TeamMemberRef = new TeamMemberRef();
        m.name = strOf(mrec, 'name', '');
        m.role = strOf(mrec, 'role', '');
        tm.workerMembers.push(m);
      }
    }
  }
  tm.heartbeatEvery = strOf(rec, 'heartbeatEvery', '');
  tm.peerMentions = boolOf(rec, 'peerMentions', false);
  tm.subagentModel = strOf(rec, 'subagentModel', '');
  tm.teamRoomID = strOf(rec, 'teamRoomID', '');
  return tm;
}

function humanFromJson(rec: Record<string, Object>): HumanInfo {
  const h: HumanInfo = new HumanInfo();
  h.name = strOf(rec, 'name', '');
  h.phase = strOf(rec, 'phase', '');
  h.displayName = strOf(rec, 'displayName', '');
  h.matrixUserID = strOf(rec, 'matrixUserID', '');
  h.permissionLevel = numOf(rec, 'permissionLevel', 0);
  h.hasPermissionLevel = boolOf(rec, 'hasPermissionLevel', false);
  h.accessibleTeams = strArrOf(rec, 'accessibleTeams');
  h.accessibleWorkers = strArrOf(rec, 'accessibleWorkers');
  h.note = strOf(rec, 'note', '');
  h.message = strOf(rec, 'message', '');
  return h;
}

function managerFromJson(rec: Record<string, Object>): ManagerInfo {
  const m: ManagerInfo = new ManagerInfo();
  m.name = strOf(rec, 'name', '');
  m.phase = strOf(rec, 'phase', '');
  m.state = strOf(rec, 'state', '');
  m.model = strOf(rec, 'model', '');
  m.runtime = strOf(rec, 'runtime', '');
  m.image = strOf(rec, 'image', '');
  m.matrixUserID = strOf(rec, 'matrixUserID', '');
  m.roomID = strOf(rec, 'roomID', '');
  m.version = strOf(rec, 'version', '');
  m.message = strOf(rec, 'message', '');
  return m;
}

function teamsOf(k: TeamSnapshotKind): TeamInfo[] {
  const out: TeamInfo[] = [];
  for (const item of jsonListOf(k)) {
    const rec: Record<string, Object> | null = objOf(item);
    if (rec !== null) {
      out.push(teamFromJson(rec));
    }
  }
  return out;
}

function workersOf(k: TeamSnapshotKind): WorkerInfo[] {
  const out: WorkerInfo[] = [];
  for (const item of jsonListOf(k)) {
    const rec: Record<string, Object> | null = objOf(item);
    if (rec !== null) {
      out.push(workerFromJson(rec));
    }
  }
  return out;
}

function humansOf(k: TeamSnapshotKind): HumanInfo[] {
  const out: HumanInfo[] = [];
  for (const item of jsonListOf(k)) {
    const rec: Record<string, Object> | null = objOf(item);
    if (rec !== null) {
      out.push(humanFromJson(rec));
    }
  }
  return out;
}

function managersOf(k: TeamSnapshotKind): ManagerInfo[] {
  const out: ManagerInfo[] = [];
  for (const item of jsonListOf(k)) {
    const rec: Record<string, Object> | null = objOf(item);
    if (rec !== null) {
      out.push(managerFromJson(rec));
    }
  }
  return out;
}

/** SpawnNode（模型字段名；children 递归）。 */
function spawnFromJson(rec: Record<string, Object>): SpawnNode {
  const n: SpawnNode = new SpawnNode();
  n.session_id = strOf(rec, 'session_id', '');
  n.name = strOf(rec, 'name', '');
  const st: string = strOf(rec, 'status', 'idle');
  n.status = st === 'running' || st === 'done' ? st : 'idle';
  n.createdAtMs = numOf(rec, 'createdAtMs', 0);
  n.lastActivityMs = numOf(rec, 'lastActivityMs', 0);
  n.allowedTools = strArrOf(rec, 'allowedTools');
  n.skills = strArrOf(rec, 'skills');
  const rawChildren: Object = rec['children'];
  if (Array.isArray(rawChildren)) {
    for (const item of rawChildren as Object[]) {
      const crec: Record<string, Object> | null = objOf(item);
      if (crec !== null) {
        n.children.push(spawnFromJson(crec));
      }
    }
  }
  return n;
}

/** WorkerSpawnGroup（模型字段名；spawns 经 spawnFromJson）。 */
function groupFromJson(rec: Record<string, Object>): WorkerSpawnGroup {
  const g: WorkerSpawnGroup = new WorkerSpawnGroup();
  g.worker_name = strOf(rec, 'worker_name', '');
  g.mxid = strOf(rec, 'mxid', '');
  g.role = strOf(rec, 'role', 'unknown');
  g.isSelf = boolOf(rec, 'isSelf', false);
  g.phase = strOf(rec, 'phase', '');
  g.runtime = strOf(rec, 'runtime', '');
  const rawSpawns: Object = rec['spawns'];
  if (Array.isArray(rawSpawns)) {
    for (const item of rawSpawns as Object[]) {
      const srec: Record<string, Object> | null = objOf(item);
      if (srec !== null) {
        g.spawns.push(spawnFromJson(srec));
      }
    }
  }
  return g;
}

/**
 * TeamStructure 反序列化（模型字段名）。只恢复 /teams/structure 路径实际填充的
 * 字段（ok/userId/treeSource/workerTree —— structureFromRaw，teamFetch.ets）；
 * rooms/workerGroups 该路径恒空（TeamRoomLite 无字段、页面只用 rooms.length），
 * 保持默认 []。
 */
function structureFromJson(rec: Record<string, Object>): TeamStructure {
  const out: TeamStructure = new TeamStructure();
  out.ok = boolOf(rec, 'ok', false);
  out.userId = strOf(rec, 'userId', '');
  out.treeSource = strOf(rec, 'treeSource', 'room-fallback');
  const rawTree: Object = rec['workerTree'];
  if (Array.isArray(rawTree)) {
    for (const item of rawTree as Object[]) {
      const trec: Record<string, Object> | null = objOf(item);
      if (trec === null) {
        continue;
      }
      const team: WorkerTreeTeam = new WorkerTreeTeam();
      team.team_name = strOf(trec, 'team_name', '');
      team.room_id = strOf(trec, 'room_id', '');
      const rawWs: Object = trec['workers'];
      if (Array.isArray(rawWs)) {
        for (const witem of rawWs as Object[]) {
          const wrec: Record<string, Object> | null = objOf(witem);
          if (wrec !== null) {
            team.workers.push(groupFromJson(wrec));
          }
        }
      }
      out.workerTree.push(team);
    }
  }
  return out;
}

function structureOf(k: TeamSnapshotKind): TeamStructure | null {
  if (k.data.length === 0) {
    return null;
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(k.data) as Object;
  } catch (e) {
    return null;
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  if (rec === null) {
    return null;
  }
  return structureFromJson(rec);
}
