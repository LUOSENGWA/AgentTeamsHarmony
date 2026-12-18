/*
 * 团队域 · 增量合并
 *
 * 定位 = 纯函数、无副作用：不写存储、不拨网络、不 import UI、不打日志、不持状态。
 *   输入「当前已显示快照 prev」+「本轮取数结果 incoming」（TeamDataLoadResult，
 *   teamData.ets:34），输出合并后的新快照 + 逐 kind changed 标志（TeamMergeResult）。
 *   页面据 outcome 决定是否重赋 @State（方案：@State 只观察第一层，
 *   页面必须赋新引用；无变化轮询必须跳过赋值，
 *   同内容替换不渲染）。持久化（saveTeamSnapshot 逐 kind
 *   诚实 ts，teamSnapshot.ets）不在本模块。
 *
 * 逐 kind 身份 = name（方案：服务端列表无独立稳定 id）：
 *   team    = TeamInfo.name    teamTypes.ets:52
 *   worker  = WorkerInfo.name  teamTypes.ets:19
 *   human   = HumanInfo.name   teamTypes.ets:68
 *   manager = ManagerInfo.name teamTypes.ets:89
 *   现状 TeamListRow.id 即团队名、ForEach 键 `tl:${row.id}`（TeamListPage.ets:470,493）
 *   —— 身份方案本就 name-based，沿用；键须「唯一且持久」
 *   （ts-rendering-control-foreach.md:29）。
 *
 * 逐 kind 合并规则（方案，复用 services/local/AtSwr.ets 纯函数）：
 *   新增（next 有 prev 无）      → 追加（保持 prev 顺序）   mergeById AtSwr.ets:61
 *   变更（同键不同内容）          → 就地换成新对象           mergeById AtSwr.ets:61
 *   移除（prev 有 next 无）       → 删除，仅限该 kind 本轮以
 *                                  权威全量成功取回         pruneById AtSwr.ets:83
 *
 * prune 闸门（承重规则，方案「不用部分数据 prune」）：
 *   teams/workers = 硬并行对（fetchTeamAdmin Promise.all，teamFetch.ets:67）：
 *     admin !== null → 两列表本轮均权威全量成功 → merge + prune；
 *     admin === null → 硬对任一失败或 L2 无管理面 → 保 prev，changed = false。
 *   humans/managers = 软降级对（异常吞没，teamFetch.ets:92,103）：
 *     admin !== null 不能证明该 kind 本轮取成（软降级空数组与真空不可区分）
 *     → 只 merge、永不 prune（「软降级 kind 永不 prune」）。
 *   structure = 单对象整体（非键控列表）：structureOk && structure !== null
 *     （teamData.ets:38,39）= 权威全量 → 整体替换；否则保 prev。
 *
 * changed 判定（方案「identity + UI 渲染字段的深度相等」）：逐字段比较，
 *   不对整体 JSON.stringify —— prev 行可能来自两条反序列化路径（wire 解析
 *   teamParse.ets / 快照解析 teamSnapshot.ets），字段赋值顺序可能不同 →
 *   序列化键序不是稳定比较基准；逐字段比较与构造路径无关。
 *   mergeById 保 prev 顺序且未变项同引用（命中 = 换 next 新引用、新增 = 追加）
 *   → 列表 changed = 长度不齐，或任一「引用不同」位深度比较不等。
 *
 * 永不 throw：null/缺失 kind = 「该 kind 无 incoming」→ 保 prev、
 *   changed = false。prev === null 按空快照处理（首载 = 全追加）。
 *
 * 本模块不做（页面职责）：@State 赋值（逐 kind 按 outcome，新引用）、
 *   无变化时跳过赋值、cachedAtTs/「已缓存 HH:MM」标记、saveTeamSnapshot
 *   （fire-and-forget 仅成功）、failCount/失败卡、ForEach 键（保持 `tl:${row.id}`）。
 */
import { mergeById, pruneById } from '../local/AtSwr';
import { TeamSnapshot } from './teamSnapshot';
import {
  McpServerInfo, SpawnNode, TeamAdmin, TeamInfo, TeamMemberRef, TeamStructure,
  WorkerInfo, WorkerSpawnGroup, WorkerTreeTeam, HumanInfo, ManagerInfo
} from './teamTypes';
import { TeamDataLoadResult } from './teamData';

// 逐 kind 变更标志（页面据此跳过无谓重渲）
export class MergeOutcome {
  teamsChanged: boolean = false;
  workersChanged: boolean = false;
  humansChanged: boolean = false;
  managersChanged: boolean = false;
  structureChanged: boolean = false;
}

// 合并结果 = 新快照（供页面赋新引用）+ changed 标志
export class TeamMergeResult {
  // 合并后的显示快照（新实例）；未变 kind 共享 prev 引用（页面未变即跳过赋值）。
  // kinds（持久化信封 ok/ts）不填：信封归 saveTeamSnapshot 逐 kind 诚实 ts 写入
  // （teamSnapshot.ets）；本结果只携带解析后的显示态 + hasToken。
  snapshot: TeamSnapshot = new TeamSnapshot();
  outcome: MergeOutcome = new MergeOutcome();
}

/**
 * 增量合并（纯函数，永不 throw）。
 * prev     = 当前已显示快照（null = 空快照，首载全追加语义）；
 * incoming = 本轮 loadTeamData 结果（teamData.ets:34；null 字段 = 该 kind 本轮无数据）。
 * 逐 kind 语义见文件头（prune 闸门 / 软降级永不 prune / structure 整体替换）。
 */
export function mergeTeamSnapshot(prev: TeamSnapshot | null, incoming: TeamDataLoadResult): TeamMergeResult {
  const base: TeamSnapshot = prev !== null ? prev : new TeamSnapshot();
  const merged: TeamSnapshot = new TeamSnapshot();
  merged.hasToken = incoming.hasToken;
  const outcome: MergeOutcome = new MergeOutcome();

  // structure：单对象整体（非键控列表）；本轮取成 = 权威全量 → 整体替换
  let structure: TeamStructure | null = base.structure;
  if (incoming.structureOk && incoming.structure !== null) {
    const inc: TeamStructure = incoming.structure;
    if (base.structure === null || !structureEq(base.structure, inc)) {
      structure = inc;
      outcome.structureChanged = true;
    }
  }
  merged.structure = structure;

  const admin: TeamAdmin | null = incoming.admin;
  if (admin !== null) {
    // 硬并行对：admin !== null = workers/teams 本轮均权威全量成功（Promise.all，
    // teamFetch.ets:67）→ merge + prune
    const mTeams: TeamInfo[] = mergeById(base.teams, admin.teams, teamIdOf);
    const teams: TeamInfo[] = pruneById(mTeams, keyListOf(admin.teams, teamIdOf), teamIdOf);
    outcome.teamsChanged = listChanged(base.teams, teams, teamEq);
    merged.teams = teams;

    const mWorkers: WorkerInfo[] = mergeById(base.workers, admin.workers, workerIdOf);
    const workers: WorkerInfo[] = pruneById(mWorkers, keyListOf(admin.workers, workerIdOf), workerIdOf);
    outcome.workersChanged = listChanged(base.workers, workers, workerEq);
    merged.workers = workers;

    // 软降级对：异常吞没（teamFetch.ets:92,103）→ 不能证明权威全量 → 只 merge、永不 prune
    const humans: HumanInfo[] = mergeById(base.humans, admin.humans, humanIdOf);
    outcome.humansChanged = listChanged(base.humans, humans, humanEq);
    merged.humans = humans;

    const managers: ManagerInfo[] = mergeById(base.managers, admin.managers, managerIdOf);
    outcome.managersChanged = listChanged(base.managers, managers, managerEq);
    merged.managers = managers;
  } else {
    // admin === null（L2 无管理面 / 本轮拉取失败）：四类保 prev 原样，changed = false
    merged.teams = base.teams;
    merged.workers = base.workers;
    merged.humans = base.humans;
    merged.managers = base.managers;
  }

  const result: TeamMergeResult = new TeamMergeResult();
  result.snapshot = merged;
  result.outcome = outcome;
  return result;
}

// ---------- 逐 kind 身份（按 name 为键） ----------

function teamIdOf(tm: TeamInfo): string {
  return tm.name; // teamTypes.ets:52
}

function workerIdOf(w: WorkerInfo): string {
  return w.name; // teamTypes.ets:19
}

function humanIdOf(h: HumanInfo): string {
  return h.name; // teamTypes.ets:68
}

function managerIdOf(m: ManagerInfo): string {
  return m.name; // teamTypes.ets:89
}

function keyListOf<T>(list: T[], idOf: (item: T) => string): string[] {
  const out: string[] = [];
  for (let i = 0; i < list.length; i++) {
    out.push(idOf(list[i]));
  }
  return out;
}

// ---------- changed 判定 ----------

// mergeById 保 prev 顺序、未变项同引用（命中 = 换 next 新引用、新增 = 追加）→
// 列表 changed = 长度不齐，或任一「引用不同」位深度比较不等。
function listChanged<T>(prev: T[], merged: T[], eq: (a: T, b: T) => boolean): boolean {
  if (prev.length !== merged.length) {
    return true;
  }
  for (let i = 0; i < prev.length; i++) {
    if (prev[i] === merged[i]) {
      continue;
    }
    if (!eq(prev[i], merged[i])) {
      return true;
    }
  }
  return false;
}

// ---------- 逐 kind 内容相等（identity + UI 渲染字段，逐字段；
// 不用整体 JSON.stringify 的原因见文件头「changed 判定」） ----------

function strArrEq(a: string[], b: string[]): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) {
      return false;
    }
  }
  return true;
}

function strMapEq(a: Record<string, string>, b: Record<string, string>): boolean {
  const ka: string[] = Object.keys(a);
  const kb: string[] = Object.keys(b);
  if (ka.length !== kb.length) {
    return false;
  }
  for (let i = 0; i < ka.length; i++) {
    if (a[ka[i]] !== b[ka[i]]) {
      return false;
    }
  }
  return true;
}

function memberEq(a: TeamMemberRef, b: TeamMemberRef): boolean {
  return a.name === b.name && a.role === b.role;
}

function teamEq(a: TeamInfo, b: TeamInfo): boolean {
  if (a.name !== b.name || a.teamName !== b.teamName || a.phase !== b.phase ||
    a.description !== b.description || a.leaderName !== b.leaderName ||
    a.admin !== b.admin ||
    a.readyWorkers !== b.readyWorkers || a.totalWorkers !== b.totalWorkers ||
    a.message !== b.message || a.heartbeatEvery !== b.heartbeatEvery ||
    a.peerMentions !== b.peerMentions || a.subagentModel !== b.subagentModel ||
    a.teamRoomID !== b.teamRoomID) {
    return false;
  }
  if (a.workerMembers.length !== b.workerMembers.length) {
    return false;
  }
  for (let i = 0; i < a.workerMembers.length; i++) {
    if (!memberEq(a.workerMembers[i], b.workerMembers[i])) {
      return false;
    }
  }
  return true;
}

function mcpEq(a: McpServerInfo, b: McpServerInfo): boolean {
  return a.name === b.name && a.url === b.url && a.transport === b.transport;
}

function workerEq(a: WorkerInfo, b: WorkerInfo): boolean {
  if (a.name !== b.name || a.phase !== b.phase || a.state !== b.state ||
    a.model !== b.model || a.runtime !== b.runtime || a.image !== b.image ||
    a.containerState !== b.containerState || a.matrixUserID !== b.matrixUserID ||
    a.roomID !== b.roomID || a.team !== b.team || a.role !== b.role ||
    a.message !== b.message || a.version !== b.version ||
    !strArrEq(a.skills, b.skills) || a.agentStatus !== b.agentStatus ||
    a.runningTaskCount !== b.runningTaskCount || a.lastRunAt !== b.lastRunAt ||
    a.lastFinishAt !== b.lastFinishAt || !strMapEq(a.env, b.env) ||
    a.envEditable !== b.envEditable || a.envEditableSet !== b.envEditableSet) {
    return false;
  }
  if (a.mcpServers.length !== b.mcpServers.length) {
    return false;
  }
  for (let i = 0; i < a.mcpServers.length; i++) {
    if (!mcpEq(a.mcpServers[i], b.mcpServers[i])) {
      return false;
    }
  }
  return true;
}

function humanEq(a: HumanInfo, b: HumanInfo): boolean {
  if (a.name !== b.name || a.phase !== b.phase || a.displayName !== b.displayName ||
    a.matrixUserID !== b.matrixUserID || a.permissionLevel !== b.permissionLevel ||
    a.hasPermissionLevel !== b.hasPermissionLevel ||
    !strArrEq(a.accessibleTeams, b.accessibleTeams) ||
    !strArrEq(a.accessibleWorkers, b.accessibleWorkers) ||
    a.note !== b.note || a.message !== b.message) {
    return false;
  }
  return true;
}

function managerEq(a: ManagerInfo, b: ManagerInfo): boolean {
  return a.name === b.name && a.phase === b.phase && a.state === b.state &&
    a.model === b.model && a.runtime === b.runtime && a.image === b.image &&
    a.matrixUserID === b.matrixUserID && a.roomID === b.roomID &&
    a.version === b.version && a.message === b.message;
}

function spawnEq(a: SpawnNode, b: SpawnNode): boolean {
  if (a.session_id !== b.session_id || a.name !== b.name || a.status !== b.status ||
    a.createdAtMs !== b.createdAtMs || a.lastActivityMs !== b.lastActivityMs ||
    !strArrEq(a.allowedTools, b.allowedTools) || !strArrEq(a.skills, b.skills)) {
    return false;
  }
  if (a.children.length !== b.children.length) {
    return false;
  }
  for (let i = 0; i < a.children.length; i++) {
    if (!spawnEq(a.children[i], b.children[i])) {
      return false;
    }
  }
  return true;
}

function groupEq(a: WorkerSpawnGroup, b: WorkerSpawnGroup): boolean {
  if (a.worker_name !== b.worker_name || a.mxid !== b.mxid || a.role !== b.role ||
    a.isSelf !== b.isSelf || a.phase !== b.phase || a.runtime !== b.runtime) {
    return false;
  }
  if (a.spawns.length !== b.spawns.length) {
    return false;
  }
  for (let i = 0; i < a.spawns.length; i++) {
    if (!spawnEq(a.spawns[i], b.spawns[i])) {
      return false;
    }
  }
  return true;
}

function treeTeamEq(a: WorkerTreeTeam, b: WorkerTreeTeam): boolean {
  if (a.team_name !== b.team_name || a.room_id !== b.room_id) {
    return false;
  }
  if (a.workers.length !== b.workers.length) {
    return false;
  }
  for (let i = 0; i < a.workers.length; i++) {
    if (!groupEq(a.workers[i], b.workers[i])) {
      return false;
    }
  }
  return true;
}

function structureEq(a: TeamStructure, b: TeamStructure): boolean {
  if (a.ok !== b.ok || a.userId !== b.userId || a.treeSource !== b.treeSource) {
    return false;
  }
  // rooms：TeamRoomLite 无字段（teamTypes.ets），页面只用长度 → 比长度
  if (a.rooms.length !== b.rooms.length) {
    return false;
  }
  if (a.workerGroups.length !== b.workerGroups.length) {
    return false;
  }
  for (let i = 0; i < a.workerGroups.length; i++) {
    if (!groupEq(a.workerGroups[i], b.workerGroups[i])) {
      return false;
    }
  }
  if (a.workerTree.length !== b.workerTree.length) {
    return false;
  }
  for (let i = 0; i < a.workerTree.length; i++) {
    if (!treeTeamEq(a.workerTree[i], b.workerTree[i])) {
      return false;
    }
  }
  return true;
}

// ---------- 页面首绘判据 ----------
// 合并只标记"与上次快照相比变化了的类"；但新开的页面实例 @State 是空的，
// "无变化"≠"无需上屏"——空页必须照样把合并结果赋回，否则永远卡在加载中。

export function shouldPaintStruct(pageStruct: TeamStructure | null, outcome: MergeOutcome): boolean {
  return outcome.structureChanged || pageStruct === null;
}

export function shouldPaintAdmin(pageAdmin: TeamAdmin | null, outcome: MergeOutcome): boolean {
  return outcome.teamsChanged || outcome.workersChanged ||
    outcome.humansChanged || outcome.managersChanged || pageAdmin === null;
}
