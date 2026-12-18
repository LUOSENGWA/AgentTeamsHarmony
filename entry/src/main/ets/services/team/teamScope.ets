/*
 * 团队域 · 权限口径（入口/详情/人员三页共用）：
 * 当前账号定位 + L1/L2 判定，原 TeamPage 内联 myUser/isL2/isL1 平移为纯函数。
 * 产品仅 L1/L2（只保留 L1/L2）：历史 L3（后端
 * permissionLevel=3 只读档）已下线，统一归一为 L2（见 services/RoleLevel.ets）。
 *
 * L-c 级别来源单点：
 * 级别唯一正源 = conn.identity（GET /api/v1/me 的 permissionLevel）。
 * 身份 ok 时按服务端级别门控（1=L1 管理员 / 非 1 一律 L2 授权范围；后端 3 归一为 2）；
 * 身份未知（none/legacy/denied/unauthorized/error 或账号/地址漂移后作废）时**完全沿用
 * 改造前的 token 启发式**——不做本地猜测、不伪造级别、老部署行为逐字节不变。
 */
import { TeamStructure, TeamAdmin, HumanInfo } from './teamTypes';
import {
  AtConnection, AtMyIdentity, controllerAddrSignature
} from '../ConnectionStore';
import { t } from '../I18n';
import { ROLE_LEVEL_L2, normalizeRoleLevel } from '../RoleLevel';

// 当前账号（structure.userId ↔ humans.matrixUserID；无记录 = null）
export function scopeUser(structure: TeamStructure | null, admin: TeamAdmin | null): HumanInfo | null {
  if (structure === null || admin === null || structure.userId.length === 0) {
    return null;
  }
  for (const h of admin.humans) {
    if (h.matrixUserID === structure.userId) {
      return h;
    }
  }
  return null;
}

// L2 = 有人记录且服务端级别非 L1（2 = 授权范围；历史 3 已下线，归一为 L2）；
// 有 controller token 且非 L2 即 L1（L1 可能没有 human 记录——直接持 token 的管理员）
export function scopeIsL2(user: HumanInfo | null): boolean {
  return user !== null && user.hasPermissionLevel &&
    normalizeRoleLevel(user.permissionLevel) === ROLE_LEVEL_L2;
}

// ── 级别来源单点─────────────────────────────────────────────

// 当前账号 + 当前控制器地址集合下仍然有效的身份；null = 按「未解析」走旧启发式。
// 定界口径与 conn.identity 身份解析结果一致（AtConfig.refreshMyIdentity 写入，
// 持久化于 ConnectionStore）：userId / controllerSignature 任一漂移 = 旧身份作废
//（换账号/换控制器后不得拿上一个账号的级别门控）。
export function scopeIdentityOf(conn: AtConnection | null): AtMyIdentity | null {
  if (conn === null) {
    return null;
  }
  const id: AtMyIdentity = conn.identity;
  if (id.state !== 'ok') {
    return id;
  }
  const userChanged: boolean = id.userId.length > 0 && conn.matrix.userId.length > 0 &&
    id.userId !== conn.matrix.userId;
  const addrChanged: boolean = id.controllerSignature !== controllerAddrSignature(conn);
  return (userChanged || addrChanged) ? null : id;
}

// 服务端声明的权限级（产品归一后：1=L1，2=L2；历史 3 归一为 2）；
// 0 = 级别未知（调用方必须回旧启发式，不得把 0 当级别用）
export function scopeLevelOf(identity: AtMyIdentity | null): number {
  if (identity === null || identity.state !== 'ok' || !identity.hasPermissionLevel) {
    return 0;
  }
  return normalizeRoleLevel(identity.permissionLevel);
}

// 管理面判定（原裸 hasToken 门控消费方）：身份 ok → permissionLevel===1；
// 身份未知 → 逐字节保持旧口径 hasToken。
export function scopeAdmin(hasToken: boolean, identity: AtMyIdentity | null): boolean {
  const level: number = scopeLevelOf(identity);
  return level > 0 ? level === 1 : hasToken;
}

// L1（管理入口）判定：身份优先（level===1；历史 3 已归一为 2 → 非 L1），
// 身份未知回旧启发式 hasToken && !isL2。
export function scopeIsL1(hasToken: boolean, user: HumanInfo | null,
  identity: AtMyIdentity | null): boolean {
  const level: number = scopeLevelOf(identity);
  if (level > 0) {
    return level === 1;
  }
  return hasToken && !scopeIsL2(user);
}

// L2 视角可见团队（structure.workerTree 团队名去重）
export function scopeTeams(structure: TeamStructure | null): string[] {
  const out: string[] = [];
  if (structure === null) {
    return out;
  }
  for (const tm of structure.workerTree) {
    if (tm.team_name.length > 0 && out.indexOf(tm.team_name) < 0) {
      out.push(tm.team_name);
    }
  }
  return out;
}

// ---------- 权限卡显示值（入口页 / 列表页共用，原 TeamPage 内联方法平移） ----------

// 权限卡是否显示（有人记录 / 无 admin token 的 L2 视角）
export function scopeCardVisible(structure: TeamStructure | null, user: HumanInfo | null, hasToken: boolean): boolean {
  if (structure === null) {
    return false;
  }
  return user !== null || !hasToken;
}

export function scopeTeamsText(hasToken: boolean, user: HumanInfo | null, structure: TeamStructure | null): string {
  if (user !== null) {
    return user.accessibleTeams.length > 0 ? user.accessibleTeams.join('、') : t($r('app.string.at_team_scope_all'));
  }
  if (hasToken) {
    return t($r('app.string.at_team_scope_all'));
  }
  const teams: string[] = scopeTeams(structure);
  return teams.length > 0 ? teams.join('、') : '';
}

export function scopeWorkersText(hasToken: boolean, user: HumanInfo | null): string {
  if (!hasToken) {
    return '';
  }
  if (user === null) {
    return t($r('app.string.at_team_scope_all'));
  }
  return user.accessibleWorkers.length > 0 ? user.accessibleWorkers.join('、') : t($r('app.string.at_team_scope_all'));
}
