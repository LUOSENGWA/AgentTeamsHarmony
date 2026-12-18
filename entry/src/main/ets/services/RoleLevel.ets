/*
 * 产品权限档位归一（「用户只要 L1 和 L2」）。
 *
 * 产品只保留两档；界面 / 账号 chip / 门控不得再出现第三档文案或分支：
 *   L1 = 管理员（全量，可管理入口）
 *   L2 = 授权范围（团队成员 / 只读；一切非 L1 一律按此档）
 * 历史第三档（后端 GET /api/v1/me 的 permissionLevel=3，原「L3 只读」；L3 已下线）：
 *   任何 >= 2 的后端值一律归一为 2（L3 归一 L2），不再存在 L3 专用文案/chip/门控。
 * 级别未知（未解析 / 老控制器 / 无权限）仍返回 0，调用方必须回旧启发式，不得把 0 当档位。
 *
 * 注意：selfcheck 的 L0–L4 探测级别与本档位无关，不走本模块（勿混用）。
 */

export const ROLE_LEVEL_L1: number = 1;
export const ROLE_LEVEL_L2: number = 2;

// 后端 permissionLevel → 产品档位：1→L1；>=2（含历史 3）→L2；其余（0/未知）→0。
export function normalizeRoleLevel(raw: number): number {
  if (raw === ROLE_LEVEL_L1) {
    return ROLE_LEVEL_L1;
  }
  if (raw >= ROLE_LEVEL_L2) {
    return ROLE_LEVEL_L2;
  }
  return 0;
}

// 短档名（账号列表 chip 等）：产品仅 L1 / L2；未知返回 ''（不显示 chip）。
export function roleLevelBadge(raw: number): string {
  const level: number = normalizeRoleLevel(raw);
  if (level === ROLE_LEVEL_L1) {
    return 'L1';
  }
  if (level === ROLE_LEVEL_L2) {
    return 'L2';
  }
  return '';
}
