/*
 * 团队域 · 抓取通道
 * fetchAdminData 四路并行、/teams/structure 拓扑树、spawn 聚合建树、
 * 检查点图/状态、#1216 审批与回退链（httpStatusOf/approvalUpstreamGone 口径）、技能目录。
 */
import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from '../ConnectionService';
import { AtConnection, connLabel } from '../ConnectionStore';
import { storageAcctOf } from '../AccountScope';
import { objOf, strOf, numOf, boolOf } from '../JsonUtil';
import { atcKey, atcGet, atcSet, atcIsFresh, atcCountHit } from '../cache/cacheStore';
import { projectKeyOf, ownerTeamIdOf } from '../workflow/wfKeys';
import { t } from '../I18n';
import {
  AT_CTRL,
  SPAWN_PROJECT_CAP,
  SpawnNode,
  WorkerTreeTeam,
  TeamStructure,
  CheckpointGraph,
  CheckpointStatus,
  SkillCatalogItem,
  WorkerInfo,
  ManagerInfo,
  HumanInfo,
  TeamAdmin
} from './teamTypes';
import {
  fetchAdminList,
  parseWorker,
  parseTeam,
  parseHuman,
  parseManager,
  parseSpawn,
  parseSpawnGroup,
  parseCheckpointNode,
  parseSkillItem
} from './teamParse';
// Worker 列表（三态灯的心跳字段源：agentStatus/runningTaskCount/lastFinishAt/matrixUserID）。
// 复用 fetchAdminList 的鉴权与列表解析；fetchTeamAdmin 的四路并行不动。
export async function fetchWorkers(conn: AtConnection): Promise<WorkerInfo[]> {
  const raw: Object[] = await fetchAdminList(conn, 'workers');
  const out: WorkerInfo[] = [];
  for (const rec of raw) {
    const o: Record<string, Object> | null = objOf(rec);
    if (o !== null) {
      out.push(parseWorker(o));
    }
  }
  return out;
}

// Manager 列表（发起任务弹窗的跨团队入口：Web newTaskTargets 的 managers[0]）
export async function fetchManagers(conn: AtConnection): Promise<ManagerInfo[]> {
  const raw: Object[] = await fetchAdminList(conn, 'managers');
  const out: ManagerInfo[] = [];
  for (const rec of raw) {
    const o: Record<string, Object> | null = objOf(rec);
    if (o !== null) {
      out.push(parseManager(o));
    }
  }
  return out;
}

// Human 列表（人员管理页唯一数据源：fetchTeamAdmin 四路并行的按需单表变体，
// 不拖 structure 与其余三表；fetchAdminList 自带 30s atc 缓存）
export async function fetchHumans(conn: AtConnection): Promise<HumanInfo[]> {
  const raw: Object[] = await fetchAdminList(conn, 'humans');
  const out: HumanInfo[] = [];
  for (const rec of raw) {
    const o: Record<string, Object> | null = objOf(rec);
    if (o !== null) {
      out.push(parseHuman(o));
    }
  }
  return out;
}

// fetchAdminData 等价（Web 为四路硬并行；移动端拆两批：workers/teams 硬、
// humans/managers 软降级——四表是本页唯一数据源，任一路失败整页空态不可接受）
export async function fetchTeamAdmin(conn: AtConnection): Promise<TeamAdmin> {
  const out: TeamAdmin = new TeamAdmin();
  const hard: Object[][] = await Promise.all([
    fetchAdminList(conn, 'workers'),
    fetchAdminList(conn, 'teams')
  ]);
  for (const rec of hard[0]) {
    const o: Record<string, Object> | null = objOf(rec);
    if (o !== null) {
      out.workers.push(parseWorker(o));
    }
  }
  for (const rec of hard[1]) {
    const o: Record<string, Object> | null = objOf(rec);
    if (o !== null) {
      out.teams.push(parseTeam(o));
    }
  }
  try {
    const humans: Object[] = await fetchAdminList(conn, 'humans');
    for (const rec of humans) {
      const o: Record<string, Object> | null = objOf(rec);
      if (o !== null) {
        out.humans.push(parseHuman(o));
      }
    }
  } catch (e) {
    // 软降级：humans 表空渲染（其余三表照常）
  }
  try {
    const managers: Object[] = await fetchAdminList(conn, 'managers');
    for (const rec of managers) {
      const o: Record<string, Object> | null = objOf(rec);
      if (o !== null) {
        out.managers.push(parseManager(o));
      }
    }
  } catch (e) {
    // 软降级：managers 表空渲染
  }
  return out;
}

// ── /teams/structure 统一缓存（与 AtData.fetchTeamsStructure 共享键）──
// 键 = tm::st::{connLabel}（controller 平面数据 → 连接定址）。TTL 30s = 页面
// 轮询周期。载荷 = 端点原始 body（{ ok, tree, source }），两个消费方各按自己
// 的解析口径重建模型。force=true = 绕过后端 60s 负缓存（进页/手动刷新），
// 同时绕过本地 fresh 直回源。仅新鲜命中、失败不兜底（页面 failCount/失败卡
// 与页侧保旧值语义不动，数据层继续 throw）。
const TM_ST_TTL_MS: number = 30000;

export async function fetchTeamStructure(conn: AtConnection, force: boolean): Promise<TeamStructure> {
  // 账号 + 连接双定址（与 AtData.fetchTeamsStructure 同键；结构按身份/权限裁剪）
  const acct: string = storageAcctOf(conn);
  const ckey: string = atcKey(['tm', 'st', acct.length > 0 ? acct : 'anon', connLabel(conn)]);
  if (!force) {
    const entry = await atcGet(ckey);
    if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, TM_ST_TTL_MS)) {
      const cached: TeamStructure | null = structureFromRaw(conn, entry.data);
      if (cached !== null) {
        atcCountHit();
        return cached;
      }
    }
  }
  const path: string = `/teams/structure${force ? '?force=true' : ''}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  jsonOf(resp); // 2xx 但非 JSON 对象 → AtRequestError（原口径），不入缓存
  const raw: Object = resp.result;
  const rawStr: string = typeof raw === 'string' ? raw as string : JSON.stringify(raw);
  const out: TeamStructure | null = structureFromRaw(conn, rawStr);
  if (out === null) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`); // 2xx 非对象 body（服务端契约违例），不入缓存
  }
  void atcSet(ckey, rawStr, { ttlMs: TM_ST_TTL_MS, acct: acct, cls: 'tm' });
  return out;
}

// /teams/structure 原始 body → TeamStructure（网络成功与缓存新鲜命中共用，
// 解析口径唯一；非法 body → null）。
// 契约（Web 插件 /teams/structure 与本地移植同形）：{ ok, tree, source }
// tree = WorkerTreeTeam[]（controller-workers=真实树 / room-fallback=房间聚合）；
// source 是横幅权威判据（controller-workers→'tree'，其余→'room-fallback'）
function structureFromRaw(conn: AtConnection, raw: string): TeamStructure | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(raw);
  } catch (e) {
    return null;
  }
  const data: Record<string, Object> | null = objOf(parsed);
  if (data === null) {
    return null;
  }
  const out: TeamStructure = new TeamStructure();
  out.ok = boolOf(data, 'ok', false);
  out.userId = conn.matrix.userId.trim();
  const source: string = strOf(data, 'source', 'room-fallback');
  out.treeSource = source === 'controller-workers' ? 'tree' : 'room-fallback';
  const rawTree: Object = data['tree'];
  if (Array.isArray(rawTree)) {
    for (const item of rawTree as Object[]) {
      const rec: Record<string, Object> | null = objOf(item);
      if (rec === null) {
        continue;
      }
      const team: WorkerTreeTeam = new WorkerTreeTeam();
      team.team_name = strOf(rec, 'team_name', '');
      team.room_id = strOf(rec, 'room_id', '');
      const rawWs: Object = rec['workers'];
      if (Array.isArray(rawWs)) {
        for (const witem of rawWs as Object[]) {
          const wrec: Record<string, Object> | null = objOf(witem);
          if (wrec !== null) {
            team.workers.push(parseSpawnGroup(wrec));
          }
        }
      }
      out.workerTree.push(team);
    }
  }
  return out;
}

// ── spawn 聚合（projects → 每项目 /spawns → root_session_id 建树）────

class SpawnByWorker {
  name: string = '';
  roots: SpawnNode[] = [];
}

export class SpawnsResult {
  byWorker: SpawnByWorker[] = [];
  apiOk: boolean = true;
}

export async function fetchWorkerSpawns(conn: AtConnection): Promise<SpawnsResult> {
  const out: SpawnsResult = new SpawnsResult();
  let projects: Record<string, Object>[] = [];
  try {
    const resp: http.HttpResponse =
      await doAtRequest(`${AT_CTRL}/projects`, http.RequestMethod.GET, null, conn);
    if (!okOf(resp)) {
      out.apiOk = false;
      return out;
    }
    const data: Record<string, Object> = jsonOf(resp);
    const rawProjects: Object = data['projects'];
    if (Array.isArray(rawProjects)) {
      for (const item of rawProjects as Object[]) {
        const rec: Record<string, Object> | null = objOf(item);
        if (rec !== null) {
          projects.push(rec);
        }
      }
    }
  } catch (e) {
    out.apiOk = false;
    return out;
  }
  if (projects.length === 0) {
    return out;
  }
  // 原始 spawn 记录暂存（worker 名 → 记录数组），建树需保留 root_session_id
  const rawByWorker: Map<string, Record<string, Object>[]> = new Map<string, Record<string, Object>[]>();
  const capped: Record<string, Object>[] = projects.slice(0, SPAWN_PROJECT_CAP);
  await Promise.all(capped.map(async (proj: Record<string, Object>): Promise<void> => {
    // 项目键统一 project_uid || project_id
    const pid: string = projectKeyOf(proj);
    if (pid.length === 0) {
      return;
    }
    const team: string = ownerTeamIdOf(proj);
    const path: string =
      `${AT_CTRL}/projects/${encodeURIComponent(pid)}/spawns${team.length > 0 ? `?team=${encodeURIComponent(team)}` : ''}`;
    try {
      const resp: http.HttpResponse =
        await doAtRequest(path, http.RequestMethod.GET, null, conn);
      if (!okOf(resp)) {
        return; // 单项目失败跳过（Web 同款）
      }
      const data: Record<string, Object> = jsonOf(resp);
      const rawWorkers: Object = data['workers'];
      if (!Array.isArray(rawWorkers)) {
        return;
      }
      for (const item of rawWorkers as Object[]) {
        const wrec: Record<string, Object> | null = objOf(item);
        if (wrec === null) {
          continue;
        }
        const name: string = strOf(wrec, 'worker', '');
        if (name.length === 0) {
          continue;
        }
        const rawSpawns: Object = wrec['spawns'];
        if (!Array.isArray(rawSpawns)) {
          continue;
        }
        const arr: Record<string, Object>[] =
          rawByWorker.get(name) ?? [];
        for (const sitem of rawSpawns as Object[]) {
          const srec: Record<string, Object> | null = objOf(sitem);
          if (srec !== null) {
            arr.push(srec);
          }
        }
        rawByWorker.set(name, arr);
      }
    } catch (e) {
      // 单项目失败跳过
    }
  }));
  const names: string[] = Array.from(rawByWorker.keys());
  for (const name of names) {
    const recs: Record<string, Object>[] = rawByWorker.get(name) ?? [];
    const entry: SpawnByWorker = new SpawnByWorker();
    entry.name = name;
    entry.roots = buildSpawnTreeFromRecords(recs);
    out.byWorker.push(entry);
  }
  return out;
}

// 两段式建树（Web loadWorkerSpawnsRaw 同款）：解析 → root_session_id 链挂子节点
function buildSpawnTreeFromRecords(recs: Record<string, Object>[]): SpawnNode[] {
  const nodes: SpawnNode[] = [];
  const rootKeys: string[] = [];
  for (const rec of recs) {
    const n: SpawnNode = parseSpawn(rec);
    nodes.push(n);
    rootKeys.push(strOf(rec, 'root_session_id', ''));
  }
  const bySession: Map<string, SpawnNode> = new Map<string, SpawnNode>();
  for (const n of nodes) {
    if (n.session_id.length > 0) {
      bySession.set(n.session_id, n);
    }
  }
  const roots: SpawnNode[] = [];
  for (let i = 0; i < nodes.length; i++) {
    const key: string = rootKeys[i];
    const parent: SpawnNode | null = (key.length > 0) ? (bySession.get(key) ?? null) : null;
    if (parent !== null) {
      parent.children.push(nodes[i]);
    } else {
      roots.push(nodes[i]);
    }
  }
  return roots;
}

// ── 检查点 ──────────────────────────────────────────────────────────

export async function fetchCheckpointGraph(conn: AtConnection, worker: string, limit: number): Promise<CheckpointGraph> {
  const path: string =
    `${AT_CTRL}/workers/${encodeURIComponent(worker)}/checkpoints/graph?limit=${limit}`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: CheckpointGraph = new CheckpointGraph();
  const rawNodes: Object = data['nodes'];
  if (Array.isArray(rawNodes)) {
    for (const item of rawNodes as Object[]) {
      const rec: Record<string, Object> | null = objOf(item);
      if (rec !== null) {
        out.nodes.push(parseCheckpointNode(rec));
      }
    }
  }
  const sumRec: Record<string, Object> | null = objOf(data['summary']);
  if (sumRec !== null) {
    out.summary.total = numOf(sumRec, 'total', 0);
    out.summary.auto = numOf(sumRec, 'auto', 0);
    out.summary.snapshots = numOf(sumRec, 'snapshots', 0);
    out.summary.safety = numOf(sumRec, 'safety', 0);
  }
  out.truncated = boolOf(data, 'truncated', false);
  return out;
}

export async function fetchCheckpointStatus(conn: AtConnection, worker: string): Promise<CheckpointStatus> {
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(worker)}/checkpoints/status`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: CheckpointStatus = new CheckpointStatus();
  out.autoEnabled = boolOf(data, 'auto_enabled', false);
  return out;
}

// ── 审批 ────────────────────────────────────────────────────────────

// #1216：Controller 审批端点（L1/L2 统一；旧版 404 = 版本门）
export async function fetchWorkerApproval(conn: AtConnection, worker: string): Promise<string> {
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(worker)}/approval`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  return strOf(data, 'approval_level', '');
}

export async function setWorkerApproval(conn: AtConnection, worker: string, level: string): Promise<string> {
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(worker)}/approval`;
  const body: Record<string, Object> = {};
  body['approval_level'] = level;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.PUT, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  return strOf(data, 'approval_level', level);
}

// ── 审批回退链（Web ApprovalControl.tsx load/apply 判定语义移植）────
// Web 的「旧端点」= 插件进程经 Controller Docker API 直读/直写容器
// agent.json（archive 读 + exec 写，L1 宿主机专属）：
//   · catch-all 代理 1:1 只放行 /api/ 与 /healthz（插件 CONTROLLER_ALLOWED_PREFIXES
//     同款安全边界），/approval/list、/approval/set 在 dispatch 层诚实 501；
//   · 插件自身的 L2 兜底（_approval_list_wsf / _approval_set_wsf）拨的也是
//     同一个 #1216 端点——L2 类消费方无额外数据面。
// 故移动端回退链 = Web upstreamGone 判定 + 精确诊断文案（不把裸 404/502 甩给
// 用户）；不搬 docker 直读机制（tar 流/exec/轮询数百行机制，换 L2 用不到的兜底）。

// 错误文案提取状态码：mutate/wakeWorker 归一形 = 'HTTP {code}' 或 'HTTP {code}: {detail}'；
// 非 HTTP 前缀（网络/超时等）→ 0。供 failText 字符串消费方判别 404/405/409/403。
export function httpStatusOfText(text: string): number {
  if (text.indexOf('HTTP ') !== 0) {
    return 0;
  }
  const rest: string = text.slice(5);
  const sp: number = rest.indexOf(' ');
  const numText: string = sp >= 0 ? rest.slice(0, sp) : rest;
  const n: number = parseInt(numText, 10);
  return isNaN(n) ? 0 : n;
}

// 错误消息提取状态码（请求层非 2xx 一律 'HTTP {code}'，裸码无 detail）；不适用 = 0
export function httpStatusOf(e: Error): number {
  return httpStatusOfText(e.message);
}

// Web approvalUpstreamGone 口径：404 = 旧 Controller（无 #1216 端点）；
// 502 = 上游路径缺陷（worker_approval.go 拨号漏 /api 前缀 → Worker SPA 回退
// 200 HTML → 解析失败）。偏差说明：Web 另要求 detail 匹配 unparsable running
// config 以区分其他 502；本端点 502 的唯一来源即该缺陷且我方错误消息无
// detail，故 502 一律判不可用（语义意图一致：不向用户甩裸 502）。
export function approvalUpstreamGone(e: Error): boolean {
  const st: number = httpStatusOf(e);
  return st === 404 || st === 502;
}

// 审批档位中文标签（单一正源；成员面板卡格与团队管理成功提示共用）
export function approvalLabel(lv: string): string {
  if (lv === 'STRICT') {
    return t($r('app.string.at_appr_card_strict'));
  }
  if (lv === 'SMART') {
    return t($r('app.string.at_appr_card_smart'));
  }
  if (lv === 'AUTO') {
    return t($r('app.string.at_appr_card_auto'));
  }
  if (lv === 'OFF') {
    return t($r('app.string.at_appr_card_off'));
  }
  return lv;
}

// 读审批（带回退判定）：404/502 换精确诊断；其余错误（401/403/超时等）原样透传
export async function fetchWorkerApprovalEffective(conn: AtConnection, worker: string): Promise<string> {
  try {
    return await fetchWorkerApproval(conn, worker);
  } catch (e) {
    const err: Error = e instanceof Error ? e : new Error(String(e));
    if (!approvalUpstreamGone(err)) {
      throw err;
    }
    throw new Error(httpStatusOf(err) === 502
      ? t($r('app.string.at_appr_upstream_502'))
      : t($r('app.string.at_appr_upstream_404')));
  }
}

// 写审批（带回退判定）：404/502 换精确诊断；其余错误（403/400 等）原样透传由调用方处理
export async function setWorkerApprovalEffective(conn: AtConnection, worker: string, level: string): Promise<string> {
  try {
    return await setWorkerApproval(conn, worker, level);
  } catch (e) {
    const err: Error = e instanceof Error ? e : new Error(String(e));
    if (!approvalUpstreamGone(err)) {
      throw err;
    }
    throw new Error(httpStatusOf(err) === 502
      ? t($r('app.string.at_appr_upstream_502_apply'))
      : t($r('app.string.at_appr_upstream_404')));
  }
}

// ── 技能目录 ────────────────────────────────────────────────────────

// L2 必须带 team（上游防探测：cross-team/unknown → 404）
export async function fetchSkillCatalog(conn: AtConnection, team: string): Promise<SkillCatalogItem[]> {
  const path: string = `${AT_CTRL}/skills${team.length > 0 ? `?team=${encodeURIComponent(team)}` : ''}`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: SkillCatalogItem[] = [];
  const raw: Object = data['skills'];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const rec: Record<string, Object> | null = objOf(item);
      if (rec !== null) {
        out.push(parseSkillItem(rec));
      }
    }
  }
  return out;
}
