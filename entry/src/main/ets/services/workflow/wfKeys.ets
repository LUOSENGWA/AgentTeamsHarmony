/*
 * 工作流域 · 项目键归一（task/v1 双轨兼容）
 *
 *   - 新代际 /api/v1/projects 条目主键可能为 project_uid（ULID），旧代际为 project_id；
 *   - 插件归一 projects_workflow.py::_normalize_project = project_id ← project_uid、
 *     team_id ← owner_team_id、title ← name；
 *   - App 需要在所有项目键（workflow 路由、缓存键、深链、房间映射）统一
 *     project_uid || project_id。
 *
 * 口径（缺省不伪造）：
 *   - project_uid 非空优先（新代际主键），否则回退 project_id（旧代际）；
 *   - 两键都缺 → ''：调用方既有空态/错误路径保持不变，不拿标题/房间号等别名兜底；
 *   - 只有 project_id 的旧响应行为与改造前完全一致（逐字节相同）。
 *
 * 唯一收口：所有「从响应对象解析项目主键」的入口都必须调用本文件，禁止再手写
 * strOf(rec, 'project_id', '')，否则新旧两轨的键会在路由/缓存/深链之间错位。
 */

import { strOf } from '../JsonUtil';

/** 项目主键：project_uid 非空优先，回退 project_id；都缺 → ''（不伪造） */
export function projectKeyOf(rec: Record<string, Object>): string {
  const uid: string = strOf(rec, 'project_uid', '');
  return uid.length > 0 ? uid : strOf(rec, 'project_id', '');
}

/** 团队键：owner_team_id 非空优先，回退 team_id（team_id ← owner_team_id）；都缺 → '' */
export function ownerTeamIdOf(rec: Record<string, Object>): string {
  const owner: string = strOf(rec, 'owner_team_id', '');
  return owner.length > 0 ? owner : strOf(rec, 'team_id', '');
}
