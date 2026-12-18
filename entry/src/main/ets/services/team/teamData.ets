/*
 * 团队域 · 共享加载封装（teamdata-127）：入口卡片 / 团队详情 / 人员列表三处（及团队列表、
 * 人员详情两页）共用的唯一取数编排——收口原先五份各自散写的 loadAll，口径不再漂移。
 *
 * 例外（人员列表性能优化）：TeamMemberListPage 只消费 humans 单表，改走本文件末尾的
 * 轻量编排 loadHumansData（/humans 单表 + auth-status 探针），不再拉 structure 与
 * 其余三表；其余四消费方仍走 loadTeamData 全量编排，口径不变。
 *
 * 编排（与原页面 loadAll 同序同语义）：
 *   1) /teams/structure（force = 进页/手动刷新，绕过后端 60s 负缓存）；
 *   2) /auth-status → controller_token !== 'none' 判管理面起点，再经 scopeAdmin 按
 *      /me 身份级别归一（L1 才拨；身份未知 = 旧 token 口径；L2〔含历史 L3 归一〕守卫跳过、不计失败）；
 *   3) fetchTeamAdmin（workers/teams 硬并行，humans/managers 软降级）；
 *   4) spawn 聚合（仅详情页经 onSpawns 回调；controller token 就绪才拨号——原详情页
 *      L2 分支早退不拨，保持同语义；fire-and-forget 与管理面并行，失败静默 → null，
 *      不在关键路径，不阻塞 AtPoller 节拍）。
 *
 * 返回不可变快照（TeamDataLoadResult）：页面按需拷贝进各自 @State 字段驱动重渲
 * （ArkTS @State 只观测页面对象字段级重赋，不深入外部对象）。失败计数（structure/admin）
 * 由页面持有 prev 传入、结果带回，保证「连续 ≥2 次失败显失败卡」口径连续。
 *
 * 双源派生（teamCountOf / readyWorkerCountOf / workerCountOf / entryCountsOf / teamSectionsOf）
 * 与 TeamListPage.rowsOf、人员列表 rowsOf 同口径：L1（admin 在）= 管理面；
 * L2 / admin 缺失 = /teams/structure workerTree（就绪口径 L2 无源 → -1 未知，不造假 0）。
 *
 * cache-inc-125 的缓存/增量钩子挂本文件（唯一入口）。
 */
import { AtConnection, connLabel } from '../ConnectionStore';
import { describeAtError, fetchAuthStatus } from '../ConnectionService';
import {
  fetchTeamAdmin, fetchTeamStructure, fetchWorkerSpawns, fetchHumans, SpawnsResult
} from './teamFetch';
import {
  TeamStructure, TeamAdmin, WorkerTreeTeam, WorkerSpawnGroup, HumanInfo
} from './teamTypes';
import { scopeAdmin, scopeIdentityOf, scopeTeams } from './teamScope';

// 加载结果快照（页面取所需字段拷进 @State）
export class TeamDataLoadResult {
  // 喂 AtPoller 退避：true = 成功或守卫跳过；false = 结构树/管理面拉取失败
  ok: boolean = true;
  // 结构树（null = 本轮拉取失败；是否保留旧值由页面决定）
  structure: TeamStructure | null = null;
  structureOk: boolean = false;
  // 结构树连续失败计数（>0 && 页面 structure===null = 失败态，显错误文案而非假 0）
  structureFailCount: number = 0;
  // 结构拉取失败描述（describeAtError；详情页失败卡 / 入口 toast 用）
  structureFailMsg: string = '';
  hasToken: boolean = false;
  // 管理面（null = L2 无管理面或拉取失败；失败卡判据由页面用 adminFailCount）
  admin: TeamAdmin | null = null;
  adminFailCount: number = 0;
}

// 单次加载编排（各页 loadAll 共用；semantics = 原页面内联实现）
export async function loadTeamData(
  conn: AtConnection,
  force: boolean,
  prevStructureFailCount: number,
  prevAdminFailCount: number,
  onSpawns: ((s: SpawnsResult | null) => void) | null
): Promise<TeamDataLoadResult> {
  const r: TeamDataLoadResult = new TeamDataLoadResult();
  // 1) 结构树（force = 进页/手动刷新，绕过后端 60s 负缓存）
  try {
    r.structure = await fetchTeamStructure(conn, force);
    r.structureOk = true;
  } catch (e) {
    r.structureFailCount = prevStructureFailCount + 1;
    r.structureFailMsg =
      describeAtError(connLabel(conn), e instanceof Error ? e : new Error(String(e)));
    r.ok = false;
  }
  // 2) 鉴权态（controller token 就绪才拨管理面）
  let token: boolean = false;
  try {
    token = (await fetchAuthStatus(conn)).controller_token !== 'none';
  } catch (e) {
    token = false;
  }
  // 级别门控：管理面可见性 =
  // 身份优先的 L1 判定（scopeAdmin：/me ok 时按 permissionLevel===1；身份未知 = 旧 token
  // 口径）。L2（含历史 L3 归一）身份即使本机配了管理员 token 也不拨管理面/不显管理入口；
  // 身份未知时 scopeAdmin 恒等于旧 hasToken，数据面行为逐字节不变。
  r.hasToken = scopeAdmin(token, scopeIdentityOf(conn));
  // 4) spawn 聚合（token 门控；fire-and-forget，与管理面并行，失败静默 → null）
  if (r.hasToken && onSpawns !== null) {
    void fetchWorkerSpawns(conn).then((s: SpawnsResult): void => {
      onSpawns(s);
    }).catch((): void => {
      onSpawns(null);
    });
  }
  // 3) 管理面（L2 守卫跳过，不计失败）
  if (r.hasToken) {
    try {
      r.admin = await fetchTeamAdmin(conn);
    } catch (e) {
      r.adminFailCount = prevAdminFailCount + 1;
      r.ok = false;
    }
  }
  return r;
}

// ---------- 双源派生（与 TeamListPage.rowsOf / 人员列表 rowsOf 同口径） ----------

// 团队数：L1 = admin.teams；L2 / admin 缺失 = /teams/structure workerTree 团队名去重
export function teamCountOf(structure: TeamStructure | null, admin: TeamAdmin | null): number {
  const a: TeamAdmin | null = admin;
  if (a !== null) {
    return a.teams.length;
  }
  return scopeTeams(structure).length;
}

// 就绪 worker 数：仅 L1（admin.teams Σ readyWorkers）有就绪口径；L2 / admin 缺失 = -1（未知）
export function readyWorkerCountOf(admin: TeamAdmin | null): number {
  const a: TeamAdmin | null = admin;
  if (a === null) {
    return -1;
  }
  let n: number = 0;
  for (const tm of a.teams) {
    n += tm.readyWorkers;
  }
  return n;
}

// worker 总数：L1 = admin.workers；L2 / admin 缺失 = workerTree Σ workers
export function workerCountOf(structure: TeamStructure | null, admin: TeamAdmin | null): number {
  const a: TeamAdmin | null = admin;
  if (a !== null) {
    return a.workers.length;
  }
  const s: TeamStructure | null = structure;
  if (s === null) {
    return -1;
  }
  let n: number = 0;
  for (const bt of s.workerTree) {
    n += bt.workers.length;
  }
  return n;
}

// 入口卡片计数三态：'loading' = 结构树首取未落（无失败）/ 'fail' = 结构拉取失败 / 'ready'
export class EntryCounts {
  state: string = 'loading';
  teams: number = 0;
  // -1 = 未知（L2 / admin 缺失无就绪口径）
  ready: number = -1;
  // -1 = 未知（结构树未落）
  workers: number = -1;
}

export function entryCountsOf(structure: TeamStructure | null, admin: TeamAdmin | null,
  structureFailCount: number): EntryCounts {
  const out: EntryCounts = new EntryCounts();
  const s: TeamStructure | null = structure;
  if (s === null) {
    // 结构树未到但管理面已到：计数可直接由管理面得出（入口卡片不应长期停在"—"）
    if (admin !== null) {
      out.state = 'ready';
      out.teams = teamCountOf(s, admin);
      out.ready = readyWorkerCountOf(admin);
      out.workers = workerCountOf(s, admin);
      return out;
    }
    out.state = structureFailCount > 0 ? 'fail' : 'loading';
    return out;
  }
  out.state = 'ready';
  out.teams = teamCountOf(s, admin);
  out.ready = readyWorkerCountOf(admin);
  out.workers = workerCountOf(s, admin);
  return out;
}

// 目标团队拓扑块（团队详情页）：
// 主源 = workerTree 精确匹配（team_name = Worker CR team 字段 = Team CR name，与列表行 id 同源）；
// 兜底 = 主源无块且管理面有该团队 workerMembers → 以管理面合成块（L1 结构树缺该团队块的
// 边缘 case；phase/model 由拓扑面板 TeamTopologyPane 的 workers（admin）回退补齐，保证拓扑区
// 不空白；旧 TeamTree 实现已清理）。
export function teamSectionsOf(structure: TeamStructure | null, admin: TeamAdmin | null,
  teamId: string): WorkerTreeTeam[] {
  const out: WorkerTreeTeam[] = [];
  const s: TeamStructure | null = structure;
  if (s !== null) {
    for (const bt of s.workerTree) {
      if (bt.team_name === teamId) {
        out.push(bt);
      }
    }
  }
  if (out.length > 0) {
    return out;
  }
  const a: TeamAdmin | null = admin;
  if (a === null || teamId.length === 0) {
    return out;
  }
  for (const tm of a.teams) {
    if (tm.name !== teamId && tm.teamName !== teamId) {
      continue;
    }
    if (tm.workerMembers.length === 0) {
      return out;
    }
    const bt: WorkerTreeTeam = new WorkerTreeTeam();
    bt.team_name = tm.name.length > 0 ? tm.name : teamId;
    for (const m of tm.workerMembers) {
      if (m.name.length === 0) {
        continue;
      }
      const g: WorkerSpawnGroup = new WorkerSpawnGroup();
      g.worker_name = m.name;
      // role 双词表（team_leader/leader/critic/worker）roleTag 均覆盖
      g.role = m.role;
      bt.workers.push(g);
    }
    out.push(bt);
    return out;
  }
  return out;
}

// ---------- 人员列表轻量编排（TeamMemberListPage 专用，humans 单表） ----------

// 人员列表加载结果（同 TeamDataLoadResult 口径的最小集）
export class HumansLoadResult {
  // 喂 AtPoller 退避：true = 成功或 L2 守卫跳过；false = 鉴权探针/管理面拉取失败
  ok: boolean = true;
  // auth-status 探针本身是否可达（false + authFailMsg 非空 = 连探针都挂了 → 显网络态）
  authOk: boolean = false;
  // 探针失败描述（describeAtError）
  authFailMsg: string = '';
  hasToken: boolean = false;
  // humans 单表（null = 本轮拉取失败；是否保留旧值由页面决定）
  humans: HumanInfo[] | null = null;
  // humans 连续失败计数（页面持有 prev 传入，同 adminFailCount 口径）
  adminFailCount: number = 0;
}

// 人员列表单次加载编排：/auth-status 探针（兼连通性判断）+ /humans 单表。
// 不拉 structure / teams / workers / managers——人员页零消费，省掉四路并行的主要开销。
export async function loadHumansData(conn: AtConnection, prevAdminFailCount: number): Promise<HumansLoadResult> {
  const r: HumansLoadResult = new HumansLoadResult();
  let token: boolean = false;
  try {
    token = (await fetchAuthStatus(conn)).controller_token !== 'none';
    r.authOk = true;
  } catch (e) {
    r.authFailMsg =
      describeAtError(connLabel(conn), e instanceof Error ? e : new Error(String(e)));
    r.ok = false;
  }
  // 同 loadTeamData：身份优先的 L1 门控（身份未知 = 旧 token 口径，逐字节不变）
  r.hasToken = scopeAdmin(token, scopeIdentityOf(conn));
  if (r.hasToken) {
    try {
      r.humans = await fetchHumans(conn);
    } catch (e) {
      r.adminFailCount = prevAdminFailCount + 1;
      r.ok = false;
    }
  }
  return r;
}
