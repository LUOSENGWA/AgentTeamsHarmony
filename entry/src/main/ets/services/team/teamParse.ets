/*
 * 团队域 · JSON 解析
 * 列表信封归一（listRaw）+ 管理视图/spawn/检查点/技能记录解析器 + fetchAdminList 请求通道。
 */
import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, AtRequestError } from '../ConnectionService';
import { AtConnection, connLabel } from '../ConnectionStore';
import { storageAcctOf } from '../AccountScope';
import { objOf, strOf, numOf, boolOf, strArrOf, hasBoolField } from '../JsonUtil';
import { atcKey, atcGet, atcSet, atcIsFresh, atcCountHit } from '../cache/cacheStore';
import {
  AT_CTRL,
  McpServerInfo,
  WorkerInfo,
  TeamMemberRef,
  TeamInfo,
  HumanInfo,
  ManagerInfo,
  SpawnNode,
  WorkerSpawnGroup,
  CheckpointNode,
  SkillCatalogItem
} from './teamTypes';
// ── JSON 解析 ───────────────────────────────────────────────────────

// 顶层可能是数组或包对象（normalizeList 同款防御）
function listRaw(resp: http.HttpResponse): Object[] {
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    return [];
  }
  try {
    const parsed: Object = JSON.parse(result as string);
    if (Array.isArray(parsed)) {
      return parsed as Object[];
    }
    const rec: Record<string, Object> | null = objOf(parsed);
    if (rec !== null) {
      const keys: string[] = ['items', 'workers', 'teams', 'humans', 'managers', 'projects'];
      for (const k of keys) {
        const v: Object = rec[k];
        if (Array.isArray(v)) {
          return v as Object[];
        }
      }
    }
  } catch (e) {
    // 非 JSON → 空
  }
  return [];
}

function mcpOf(rec: Record<string, Object>): McpServerInfo {
  const out: McpServerInfo = new McpServerInfo();
  out.name = strOf(rec, 'name', '');
  out.url = strOf(rec, 'url', '');
  out.transport = strOf(rec, 'transport', '');
  return out;
}

// env record 解析（#1306）：非对象 / 非字符串值跳过 → {}
// （L2 遮蔽 nil / 旧 Controller 无字段 / 实盘不回显 = 同归空 map）
function envMapOf(rec: Record<string, Object>): Record<string, string> {
  const out: Record<string, string> = {};
  const rec2: Record<string, Object> | null = objOf(rec['env']);
  if (rec2 !== null) {
    const keys: string[] = Object.keys(rec2);
    for (const k of keys) {
      const v: Object = rec2[k];
      if (typeof v === 'string') {
        out[k] = v as string;
      }
    }
  }
  return out;
}

export function parseWorker(rec: Record<string, Object>): WorkerInfo {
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
  // #1824 外部托管标志（WorkerResponse.containerManaged，无 omitempty）：仅显式
  // boolean 才算声明；缺省（更老控制器/列表投影）→ containerManagedSet=false，
  // 行为与改造前一致。默认 true 与上游 DesiredContainerMan() 缺省 true 同向。
  w.containerManaged = boolOf(rec, 'containerManaged', true);
  w.containerManagedSet = hasBoolField(rec, 'containerManaged');
  w.matrixUserID = strOf(rec, 'matrixUserID', '');
  w.roomID = strOf(rec, 'roomID', '');
  w.team = strOf(rec, 'team', '');
  w.role = strOf(rec, 'role', '');
  w.message = strOf(rec, 'message', '');
  // #1805 更新中/重试中（omitempty；缺省 false = 老控制器兼容，不伪造）
  w.updating = boolOf(rec, 'updating', false);
  w.retrying = boolOf(rec, 'retrying', false);
  // #1829 技能热重载能力（WorkerResponse.skillHotReload，omitempty）：仅显式
  // boolean 才算声明；缺省（更老控制器/列表投影）→ skillHotReloadSet=false，
  // 不推理为「不支持」（上游 omitempty：true 才下发），面板不渲染能力行。
  w.skillHotReload = boolOf(rec, 'skillHotReload', false);
  w.skillHotReloadSet = hasBoolField(rec, 'skillHotReload');
  w.version = strOf(rec, 'version', '');
  w.skills = strArrOf(rec, 'skills');
  const rawMcp: Object = rec['mcpServers'];
  if (Array.isArray(rawMcp)) {
    for (const item of rawMcp as Object[]) {
      const mrec: Record<string, Object> | null = objOf(item);
      if (mrec !== null) {
        w.mcpServers.push(mcpOf(mrec));
      }
    }
  }
  w.agentStatus = strOf(rec, 'agentStatus', '');
  w.runningTaskCount = numOf(rec, 'runningTaskCount', 0);
  w.lastRunAt = strOf(rec, 'lastRunAt', '');
  w.lastFinishAt = strOf(rec, 'lastFinishAt', '');
  // env（#1306）：envEditable 面板门（L2 false / 旧 Controller undefined → false）；
  // env 读回（实盘勘误：当前 Controller 不回显 → 通常 {}，≠ 未配置）
  w.env = envMapOf(rec);
  w.envEditable = boolOf(rec, 'envEditable', false);
  w.envEditableSet = hasBoolField(rec, 'envEditable');
  return w;
}

export function parseTeam(rec: Record<string, Object>): TeamInfo {
  const t: TeamInfo = new TeamInfo();
  t.name = strOf(rec, 'name', '');
  t.teamName = strOf(rec, 'teamName', '');
  t.phase = strOf(rec, 'phase', '');
  t.description = strOf(rec, 'description', '');
  t.leaderName = strOf(rec, 'leaderName', '');
  // admin = TeamAdminSpec { name, matrixUserId? }（#1873）；缺省/类型不符 → ''
  // （老控制器响应无 admin 或团队未设管理员：不误判、不伪造）
  const adminRec: Record<string, Object> | null = objOf(rec['admin']);
  t.admin = adminRec !== null ? strOf(adminRec, 'name', '') : '';
  t.readyWorkers = numOf(rec, 'readyWorkers', 0);
  t.totalWorkers = numOf(rec, 'totalWorkers', 0);
  t.message = strOf(rec, 'message', '');
  const rawMembers: Object = rec['workerMembers'];
  if (Array.isArray(rawMembers)) {
    for (const item of rawMembers as Object[]) {
      const mrec: Record<string, Object> | null = objOf(item);
      if (mrec !== null) {
        const ref: TeamMemberRef = new TeamMemberRef();
        ref.name = strOf(mrec, 'name', '');
        ref.role = strOf(mrec, 'role', '');
        if (ref.name.length > 0) {
          t.workerMembers.push(ref);
        }
      }
    }
  }
  t.heartbeatEvery = strOf(rec, 'heartbeatEvery', '');
  t.peerMentions = boolOf(rec, 'peerMentions', false);
  t.subagentModel = strOf(rec, 'subagentModel', '');
  t.teamRoomID = strOf(rec, 'teamRoomID', '');
  return t;
}

export function parseHuman(rec: Record<string, Object>): HumanInfo {
  const h: HumanInfo = new HumanInfo();
  h.name = strOf(rec, 'name', '');
  h.phase = strOf(rec, 'phase', '');
  h.displayName = strOf(rec, 'displayName', '');
  h.matrixUserID = strOf(rec, 'matrixUserID', '');
  const v: Object = rec['permissionLevel'];
  if (typeof v === 'number') {
    h.permissionLevel = v as number;
    h.hasPermissionLevel = true;
  }
  h.accessibleTeams = strArrOf(rec, 'accessibleTeams');
  h.accessibleWorkers = strArrOf(rec, 'accessibleWorkers');
  // 服务端「可重置密码」标记（老控制器无此键 → false，入口不渲染）
  h.passwordResetAvailable = boolOf(rec, 'passwordResetAvailable', false);
  h.note = strOf(rec, 'note', '');
  h.message = strOf(rec, 'message', '');
  return h;
}

export function parseManager(rec: Record<string, Object>): ManagerInfo {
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

export function parseSpawn(rec: Record<string, Object>): SpawnNode {
  const n: SpawnNode = new SpawnNode();
  n.session_id = strOf(rec, 'session_id', '');
  n.name = strOf(rec, 'name', '');
  const st: string = strOf(rec, 'status', 'idle');
  n.status = st === 'running' || st === 'done' ? st : 'idle';
  // 后端 created_at 为 ISO 串（Web mapSpawnInfo 同款映射）
  const createdIso: string = strOf(rec, 'created_at', '');
  n.createdAtMs = createdIso.length > 0 ? (Date.parse(createdIso) || 0) : 0;
  const actIso: string = strOf(rec, 'last_activity', '');
  n.lastActivityMs = actIso.length > 0 ? (Date.parse(actIso) || 0) : 0;
  n.allowedTools = strArrOf(rec, 'subagent_allowed_tools');
  n.skills = strArrOf(rec, 'subagent_skills');
  return n;
}

export function parseSpawnGroup(rec: Record<string, Object>): WorkerSpawnGroup {
  const g: WorkerSpawnGroup = new WorkerSpawnGroup();
  g.worker_name = strOf(rec, 'worker_name', '');
  g.mxid = strOf(rec, 'mxid', '');
  g.role = strOf(rec, 'role', 'unknown');
  g.isSelf = boolOf(rec, 'is_self', false);
  g.phase = strOf(rec, 'phase', '');
  g.runtime = strOf(rec, 'runtime', '');
  const rawSpawns: Object = rec['spawns'];
  if (Array.isArray(rawSpawns)) {
    for (const item of rawSpawns as Object[]) {
      const srec: Record<string, Object> | null = objOf(item);
      if (srec !== null) {
        g.spawns.push(parseSpawn(srec));
      }
    }
  }
  return g;
}

export function parseCheckpointNode(rec: Record<string, Object>): CheckpointNode {
  const n: CheckpointNode = new CheckpointNode();
  n.ref = strOf(rec, 'ref', '');
  n.kind = strOf(rec, 'kind', '');
  n.timestampMs = numOf(rec, 'timestamp_ms', 0);
  n.subject = strOf(rec, 'subject', '');
  n.query = strOf(rec, 'query', '');
  n.isHead = boolOf(rec, 'is_head', false);
  return n;
}

export function parseSkillItem(rec: Record<string, Object>): SkillCatalogItem {
  const s: SkillCatalogItem = new SkillCatalogItem();
  s.name = strOf(rec, 'name', '');
  s.description = strOf(rec, 'description', '');
  s.source = strOf(rec, 'source', '');
  s.agents = strArrOf(rec, 'agents');
  s.runtimes = strArrOf(rec, 'runtimes');
  s.version = strOf(rec, 'version', '');
  return s;
}

// ── 管理视图与拓扑树 ────────────────────────────────────────────────

// ── 管理视图列表统一缓存 ─────────────────────────────────
// 键 = tm::{path}::{connLabel}（controller 平面数据 → 连接定址）。TTL 30s =
// 页面轮询周期（新鲜命中零网络；30s 轮询到期 = 现网）。只缓存成功 2xx 列表。
// 仅新鲜命中、失败不兜底：页面靠 failCount 显失败卡 + 页侧保旧值
// （loadTeamData 契约），数据层继续 throw 保住该语义（401/403 同 throw）。
const TM_LIST_TTL_MS: number = 30000;

export async function fetchAdminList(conn: AtConnection, path: string): Promise<Object[]> {
  // 账号 + 连接双定址：管理面列表（teams/workers/humans/managers）按身份裁剪，
  // 同控制器下 L1/L2 不可互读缓存。
  const acct: string = storageAcctOf(conn);
  const ckey: string = atcKey(['tm', acct.length > 0 ? acct : 'anon', path, connLabel(conn)]);
  const entry = await atcGet(ckey);
  if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, TM_LIST_TTL_MS)) {
    const cached: Object[] | null = listItemsOfPayload(entry.data);
    if (cached !== null) {
      atcCountHit();
      return cached;
    }
  }
  const resp: http.HttpResponse =
    await doAtRequest(`${AT_CTRL}/${path}`, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const items: Object[] = listRaw(resp);
  void atcSet(ckey, JSON.stringify(items), { ttlMs: TM_LIST_TTL_MS, acct: acct, cls: 'tm' });
  return items;
}

// 缓存载荷（JSON 数组，listRaw 结果形）→ Object[]（非法 → null）
function listItemsOfPayload(data: string): Object[] | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(data);
  } catch (e) {
    return null;
  }
  if (!Array.isArray(parsed)) {
    return null;
  }
  return parsed as Object[];
}
