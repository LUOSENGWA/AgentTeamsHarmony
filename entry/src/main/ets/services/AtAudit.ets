/*
 * 审计日志数据面 —— 读取 Controller 治理审计事件（审计页）。
 * 端点（正源 Web 参照面 api.ts + 插件 cluster 面同款数据面）：
 *   GET /controller/api/v1/audit?team=&kind=&from=&cursor=&limit=50
 *     → { events: AuditEvent[], cursor? }  —— keyset 分页（键=timestamp+seq），
 *        cursor 仅当页满（恰 limit 条）时返回，存在即还有更多；时间倒序。
 *        依赖上游 #1270（MinIO 持久审计存储）；旧版 Controller 无此端点 → 404（版本门）。
 *   GET /controller/api/v1/teams
 *     → { teams: [{name, ...}] }  —— 团队过滤候选；「token 即作用域边界」：
 *        L1 返回全部团队、L2 返回其团队（含跨团队 worker 的成员团队）。
 * 权限门（状态码语义，页面据此渲染双门占位）：
 *   404 = 当前 Controller 版本暂无审计端点（升级 Controller 后自动可用，无需插件改动）；
 *   403 = 当前身份无权读取（审计要求 L1 admin/manager 或 L2 团队负责人/本团队 human，
 *         worker 身份被 Controller 默认拒绝）；
 *   L2 且指定其他团队 → 404 反探测（按不存在处理，不暴露团队名）。
 * 请求路径走 doAtRequest（本地插件 dispatch catch-all → dialController 直拨，
 * token 取 resolvedCtlToken），query 逐值百分号编码。
 */

import { http } from '@kit.NetworkKit';
import { AtConnection } from './ConnectionStore';
import { doAtRequest, okOf, jsonOf } from './ConnectionService';
import { quote } from './local/AtLocalCore';

// 审计事件（wire 为 camelCase，与 Web AuditEvent 同字段）
export class AuditEvent {
  ts: string = '';            // 事件时间（ISO 字符串）
  kind: string = '';          // 事件类型：capability / approval_level / channel / source
  actor: string = '';         // 操作者（Matrix user id）
  target: string = '';        // 对象（worker/团队等）
  targetTeam: string = '';    // 对象所在团队（可空）
  capability: string = '';    // capability 类变更的能力名（可空）
  before: string[] = [];      // 变更前值（capability 类为字符串数组，其余可空）
  after: string[] = [];       // 变更后值
  detail: string = '';        // 详情（可空）
  action: string = '';        // 动作名（如 capability-granted / approval-level-changed / denied）
}

// 审计分页响应（cursor 可缺 = 无更多）；命名 AuditPageData 避开页面 struct AuditPage
export class AuditPageData {
  events: AuditEvent[] = [];
  cursor: string = '';
}

// 审计查询参数（全部可选；from 为 RFC3339）
export class AuditQuery {
  team: string = '';
  kind: string = '';
  from: string = '';
  cursor: string = '';
  limit: number = 50;
}

// HTTP 门错误（携带真实状态码：404=版本门 / 403=权限门 / 其他=未知门）
export class AuditHttpError extends Error {
  code: number = 0;

  constructor(code: number) {
    super(`HTTP ${code}`);
    this.name = 'AuditHttpError';
    this.code = code;
  }
}

export function auditEventOf(raw: Object | null | undefined): AuditEvent {
  const ev: AuditEvent = new AuditEvent();
  if (raw === null || raw === undefined) {
    return ev;
  }
  const obj: Record<string, Object> = raw as Record<string, Object>;
  const ts: Object | undefined = obj['ts'];
  if (typeof ts === 'string') {
    ev.ts = ts;
  }
  const kind: Object | undefined = obj['kind'];
  if (typeof kind === 'string') {
    ev.kind = kind;
  }
  const actor: Object | undefined = obj['actor'];
  if (typeof actor === 'string') {
    ev.actor = actor;
  }
  const target: Object | undefined = obj['target'];
  if (typeof target === 'string') {
    ev.target = target;
  }
  const team: Object | undefined = obj['targetTeam'];
  if (typeof team === 'string') {
    ev.targetTeam = team;
  }
  const cap: Object | undefined = obj['capability'];
  if (typeof cap === 'string') {
    ev.capability = cap;
  }
  const before: Object | undefined = obj['before'];
  if (Array.isArray(before)) {
    const arr: string[] = [];
    for (const item of before as Object[]) {
      if (typeof item === 'string') {
        arr.push(item);
      }
    }
    ev.before = arr;
  }
  const after: Object | undefined = obj['after'];
  if (Array.isArray(after)) {
    const arr: string[] = [];
    for (const item of after as Object[]) {
      if (typeof item === 'string') {
        arr.push(item);
      }
    }
    ev.after = arr;
  }
  const detail: Object | undefined = obj['detail'];
  if (typeof detail === 'string') {
    ev.detail = detail;
  }
  const action: Object | undefined = obj['action'];
  if (typeof action === 'string') {
    ev.action = action;
  }
  return ev;
}

// GET /controller/api/v1/audit 单页；!okOf 抛 AuditHttpError（携带状态码），
// 传输层失败由 doAtRequest 抛 AtRequestError
export async function fetchAuditEvents(conn: AtConnection, params: AuditQuery): Promise<AuditPageData> {
  const parts: string[] = [];
  if (params.team.length > 0) {
    parts.push(`team=${quote(params.team, '')}`);
  }
  if (params.kind.length > 0) {
    parts.push(`kind=${quote(params.kind, '')}`);
  }
  if (params.from.length > 0) {
    parts.push(`from=${quote(params.from, '')}`);
  }
  if (params.cursor.length > 0) {
    parts.push(`cursor=${quote(params.cursor, '')}`);
  }
  parts.push(`limit=${params.limit}`);
  const path: string = `/controller/api/v1/audit?${parts.join('&')}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AuditHttpError(resp.responseCode);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const page: AuditPageData = new AuditPageData();
  const events: Object | undefined = data['events'];
  if (Array.isArray(events)) {
    for (const item of events as Object[]) {
      page.events.push(auditEventOf(item));
    }
  }
  const cursor: Object | undefined = data['cursor'];
  if (typeof cursor === 'string') {
    page.cursor = cursor;
  }
  return page;
}

// 团队过滤候选（GET /controller/api/v1/teams → data.teams[].name，非空）；
// 取数失败抛错由调用方降级（团队候选为空即「全部」，不阻塞事件流）
export async function fetchAuditTeams(conn: AtConnection): Promise<string[]> {
  const resp: http.HttpResponse = await doAtRequest('/api/v1/teams', http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AuditHttpError(resp.responseCode);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const names: string[] = [];
  const teams: Object | undefined = data['teams'];
  if (Array.isArray(teams)) {
    for (const item of teams as Object[]) {
      const team: Record<string, Object> = item as Record<string, Object>;
      const name: Object | undefined = team['name'];
      if (typeof name === 'string' && name.length > 0) {
        names.push(name);
      }
    }
  }
  return names;
}

// 时间范围 → RFC3339 起点（Web RANGE_OPTIONS 同口径）：
// '1d'/'7d'/'30d' → 当前时间减对应毫秒的 UTC ISO 串；'all'/未知 → ''（不带 from）
export function rangeFromOf(range: string): string {
  if (range === '1d') {
    return new Date(Date.now() - 86400000).toISOString();
  }
  if (range === '7d') {
    return new Date(Date.now() - 604800000).toISOString();
  }
  if (range === '30d') {
    return new Date(Date.now() - 2592000000).toISOString();
  }
  return '';
}

function pad2Of(n: number): string {
  return n.toString().padStart(2, '0');
}

// 事件时间展示（Web fmtTs 同口径）：解析失败回原串；成功取本地 MM-DD HH:mm:ss
export function fmtTsOf(ts: string): string {
  const d: Date = new Date(ts);
  if (isNaN(d.getTime())) {
    return ts;
  }
  return `${pad2Of(d.getMonth() + 1)}-${pad2Of(d.getDate())} ${pad2Of(d.getHours())}:${pad2Of(d.getMinutes())}:${pad2Of(d.getSeconds())}`;
}

// 严重度（Web severityOf 逐字口径）：
// 动作以 -failed 结尾，或含 deny/revoke/delete/remove → error；
// 含 grant/add/change/set/update/create/write/edit → warning；否则 info
export function severityOf(ev: AuditEvent): string {
  const a: string = ev.action.toLowerCase();
  if (a.endsWith('-failed') || a.includes('deny') || a.includes('revoke') ||
    a.includes('delete') || a.includes('remove')) {
    return 'error';
  }
  if (a.includes('grant') || a.includes('add') || a.includes('change') || a.includes('set') ||
    a.includes('update') || a.includes('create') || a.includes('write') || a.includes('edit')) {
    return 'warning';
  }
  return 'info';
}

// 变更列文案（Web 变更列逐字口径）：capability 名（若有）+ 前值 ∅ 占位 → 后值 ∅ 占位；
// 每组取全部成员以 ", " 连接（Web `(ev.before ?? []).join(", ")`），空侧 ∅ 占位；
// 前后均空 → ''（页面显 —）
export function diffTextOf(ev: AuditEvent): string {
  if (ev.before.length === 0 && ev.after.length === 0) {
    return '';
  }
  const b: string = ev.before.join(', ');
  const a: string = ev.after.join(', ');
  const cap: string = ev.capability.length > 0 ? `${ev.capability}：` : '';
  return `${cap}${b.length > 0 ? b : '∅'} → ${a.length > 0 ? a : '∅'}`;
}

// 事件行 key（Web rowKey 同口径）
export function auditRowKey(ev: AuditEvent): string {
  return `${ev.ts}-${ev.actor}-${ev.action}-${ev.target}`;
}
