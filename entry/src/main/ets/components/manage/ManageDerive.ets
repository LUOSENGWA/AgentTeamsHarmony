/*
 * 管理工作台 · 行派生纯函数（页面只做状态与布局，派生逻辑集中在此）。
 *
 * 团队域 L1 行 1:1 插件 TeamSection.buildTeamRows：
 *   - 行源恒 = /teams/structure workerTree（插件 data.teams = workerTree；
 *     管理面 admin 在场也不切换行源——admin 只供 isCr 门控/独立 Worker/Managers）；
 *   - name = team_name || 「未分组」；leader = 首个 role==='leader' 成员；
 *   - 状态摘要：休眠 = Sleeping/Stopped；异常 = Failed/Error（插件 SLEEPING/ABNORMAL_PHASES）；
 *   - 待决策 = room_id → attentionByRoom 计数（deployed 门控在调用方）；
 *   - 排序：「未分组」固定置底；其余按 leader 名（无 leader → 首个成员名 → 队名）
 *     toLowerCase + localeCompare "zh"。
 * 搜索口径（插件 matched）：团队名命中 → 整行命中；否则成员名命中 → 行内
 * 「匹配成员」（matched）；描述不参与搜索。
 */
import { t } from '../../services/I18n';
import {
  TeamAdmin, TeamStructure, TeamInfo, HumanInfo, WorkerInfo, WorkerSpawnGroup
} from '../../services/team/teamTypes';
import { ManageTeamRow } from './ManagePaneCommon';

export const KEY_UNGROUPED: string = '__ungrouped__';
// 插件状态摘要口径（SLEEPING_PHASES / ABNORMAL_PHASES，PHASE_COLOR 红色集同源）
const SLEEPING_PHASES: string[] = ['Sleeping', 'Stopped'];
const ABNORMAL_PHASES: string[] = ['Failed', 'Error'];

export function teamRowsAll(structure: TeamStructure | null, admin: TeamAdmin | null,
  attentionByRoom: Record<string, number>): ManageTeamRow[] {
  const out: ManageTeamRow[] = [];
  const s: TeamStructure | null = structure;
  if (s === null) {
    return out;
  }
  const ungroupedTitle: string = t($r('app.string.at_manage_ungrouped'));
  for (const bt of s.workerTree) {
    const name: string = bt.team_name.length > 0 ? bt.team_name : ungroupedTitle;
    const isUngrouped: boolean = name === ungroupedTitle;
    let leader: WorkerSpawnGroup | null = null;
    for (const g of bt.workers) {
      if (g.role === 'leader') {
        leader = g;
        break;
      }
    }
    let sleeping: number = 0;
    let abnormal: number = 0;
    const names: string[] = [];
    for (const g of bt.workers) {
      if (g.worker_name.length > 0) {
        names.push(g.worker_name);
      }
      if (SLEEPING_PHASES.indexOf(g.phase) >= 0) {
        sleeping += 1;
      } else if (ABNORMAL_PHASES.indexOf(g.phase) >= 0) {
        abnormal += 1;
      }
    }
    const row: ManageTeamRow = new ManageTeamRow(
      isUngrouped ? KEY_UNGROUPED : name, name, '', names.length, 0, 0, false,
      isCrOf(admin, name));
    row.isUngrouped = isUngrouped;
    row.roomId = bt.room_id;
    row.sleeping = sleeping;
    row.abnormal = abnormal;
    row.memberNames = names;
    const attn: Object | undefined = attentionByRoom[bt.room_id];
    row.pending = (bt.room_id.length > 0 && typeof attn === 'number') ? attn as number : 0;
    if (leader !== null && leader.worker_name.length > 0) {
      row.leaderName = leader.worker_name;
      row.phase = leader.phase;
    }
    // 排序键（插件：leader 名 → 首个成员名 → 队名，空串逐级回落）
    row.sortName = (leader !== null && leader.worker_name.length > 0 ? leader.worker_name
      : (names.length > 0 ? names[0] : name)).toLowerCase();
    out.push(row);
  }
  out.sort((x: ManageTeamRow, y: ManageTeamRow): number => {
    if (x.isUngrouped !== y.isUngrouped) {
      return x.isUngrouped ? 1 : -1;
    }
    return x.sortName.localeCompare(y.sortName, 'zh');
  });
  return out;
}

// 团队设置齿轮门控（App IA）：行对应真 Team CR → 齿轮可开设置弹窗
function isCrOf(admin: TeamAdmin | null, name: string): boolean {
  const a: TeamAdmin | null = admin;
  if (a === null || name.length === 0) {
    return false;
  }
  for (const tm of a.teams) {
    if (tm.name === name || tm.teamName === name) {
      return true;
    }
  }
  return false;
}

export function teamRowsVisible(structure: TeamStructure | null, admin: TeamAdmin | null,
  attentionByRoom: Record<string, number>, query: string): ManageTeamRow[] {
  const rows: ManageTeamRow[] = teamRowsAll(structure, admin, attentionByRoom);
  const q: string = query.trim().toLowerCase();
  if (q.length === 0) {
    return rows;
  }
  const out: ManageTeamRow[] = [];
  for (const r of rows) {
    if (r.title.toLowerCase().indexOf(q) >= 0) {
      out.push(r);
      continue;
    }
    const matched: string[] = [];
    for (const n of r.memberNames) {
      if (n.toLowerCase().indexOf(q) >= 0) {
        matched.push(n);
      }
    }
    if (matched.length > 0) {
      r.matched = matched;
      out.push(r);
    }
  }
  return out;
}

export function humansVisible(admin: TeamAdmin | null, query: string): HumanInfo[] {
  if (admin === null) {
    return [];
  }
  const q: string = query.trim().toLowerCase();
  if (q.length === 0) {
    return admin.humans;
  }
  const out: HumanInfo[] = [];
  for (const h of admin.humans) {
    if (h.name.toLowerCase().indexOf(q) >= 0
      || h.displayName.toLowerCase().indexOf(q) >= 0
      || h.matrixUserID.toLowerCase().indexOf(q) >= 0) {
      out.push(h);
    }
  }
  return out;
}

export function selectedTeamOf(admin: TeamAdmin | null, key: string): TeamInfo | null {
  if (admin === null || key.length === 0 || key === KEY_UNGROUPED) {
    return null;
  }
  for (const tm of admin.teams) {
    if (tm.name === key) {
      return tm;
    }
  }
  return null;
}

export function selectedTeamMembersOf(admin: TeamAdmin | null, key: string): WorkerInfo[] {
  if (admin === null) {
    return [];
  }
  const out: WorkerInfo[] = [];
  for (const w of admin.workers) {
    if (key === KEY_UNGROUPED) {
      if (w.team.length === 0) {
        out.push(w);
      }
    } else if (w.team === key) {
      out.push(w);
    }
  }
  return out;
}

// 团队行点击去向（分栏内联右栏 vs 现有 teamdetail 页）——修 L2（含历史 L3 归一）分栏空白右栏：
//   inline：分栏 + L1 管理面在场 + 行能解析为内联详情（真 Team CR 或「未分组」伪团队）
//           → 页面设 selectedTeamKey，右栏渲染 ManageTeamBrief / 未分组面板（L1 行为不变）。
//   detail：其余真团队行（窄屏；或分栏但 selectedTeamOf 为 null——L2 无管理面 admin，
//           或 L1 的非 CR 行）→ push teamdetail 页（用 structure.workerTree 渲染，窄屏同源）。
//           分栏下若仍走内联，ManageTeamBrief 的 `team === null` 分支整块不渲染 → 空白右栏。
//   none  ：未分组伪团队没有 teamdetail 页；窄屏及无管理面（L2，含历史 L3 归一）下点击无动作（既有行为）。
export const TEAM_TAP_INLINE: string = 'inline';
export const TEAM_TAP_DETAIL: string = 'detail';
export const TEAM_TAP_NONE: string = 'none';

export function teamRowTapOf(inline: boolean, admin: TeamAdmin | null, row: ManageTeamRow): string {
  const canInline: boolean = admin !== null
    && (row.isUngrouped || selectedTeamOf(admin, row.key) !== null);
  if (inline && canInline) {
    return TEAM_TAP_INLINE;
  }
  return row.isUngrouped ? TEAM_TAP_NONE : TEAM_TAP_DETAIL;
}

export function selectedHumanOf(admin: TeamAdmin | null, name: string): HumanInfo | null {
  if (admin === null || name.length === 0) {
    return null;
  }
  for (const h of admin.humans) {
    if (h.name === name) {
      return h;
    }
  }
  return null;
}
