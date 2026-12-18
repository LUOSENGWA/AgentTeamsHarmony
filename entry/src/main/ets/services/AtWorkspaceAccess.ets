/*
 * AtWorkspaceAccess.ets —— 人员工作区访问数据层（插件 #1502 管理面移植）。
 * 参照源（只读）：Web api/domains/workspaceAccess.ts（430L：端点族 + 纯函数校验）。
 *
 * 端点（controller 相对基 = /controller/api/v1，AT_CTRL 同源；与 modelAccess 同族
 * 复用现有 GET/PUT /humans/{name}——App 数据面已有该端点，无需新端点）：
 *   GET  /humans/{name}   人 CR（读 spec.workspaceAccess；flat/spec 双形状防御）
 *   PUT  /humans/{name}   读-改-写，只动 workspaceAccess 一个字段；
 *                         完整 CR 形状 PUT 整体 CR / flat 形状 spec-direct body；
 *                         PUT 404/405（旧 Controller 无 PUT /humans）→ PATCH merge-patch 兜底
 *   GET  /teams           团队清单（候选 + humanMembers 成员关系，供默认访问派生；
 *                         404/403 → unavailable 降级，团队名降级自由输入）
 *
 * wire 契约要点（与插件逐字一致）：
 * - workspaceAccess 键 absent（或 null）= 不变；对象在场 = 整体替换；空对象 {} =
 *   清空两列表——**清空发 {}，绝不发 null**（merge-patch 下 null 会删键，语义不同）；
 * - 合法规则（team trim 非空 + ≥1 路径 + 模式在列表范围内）保留，不合法行静默丢弃
 *   （UI 保存门已拦，这里是二道防线）；
 * - 旧控制器（未重建 #1502）对 PUT/PATCH 的未知字段静默忽略（200 不落库）——
 *   端点本身存在、写入不会报错，只是可能不生效。保存后须 re-GET 验证
 *   （verifyHumanWorkspaceAccessSaved，插件 verifyWorkspaceAccessSaved 1:1）：
 *   回读未含所存内容 = 「当前控制器版本不支持工作区访问（保存未生效）」告警，
 *   不关窗、不断言保存失败（#1502 快照 GET 不回显 workspaceAccess 也是同口径）。
 * - 校验纯函数镜像 server validateHumanWorkspaceAccess / validateWorkspaceAccessPath，
 *   issue 只带结构化信息，文案由 UI 经 t()/tf() 映射。
 */
import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from './ConnectionService';
import { AtConnection } from './ConnectionStore';
import { AT_CTRL, WorkspaceAccess, WorkspaceAccessRule } from './team/teamTypes';
import { objOf, arrVal, strVal, strArrOf } from './JsonUtil';
import { httpStatusOf } from './team/teamFetch';
import { t } from './I18n';

// 模式值域（grants raise only / restrictions 收窄）
export const WS_GRANT_MODES: string[] = ['read', 'readwrite'];
export const WS_RESTRICTION_MODES: string[] = ['none', 'read'];
export const WS_MAX_RULES_PER_LIST: number = 32;
export const WS_MAX_PATHS_PER_RULE: number = 16;
const RESERVED_TOP_LEVEL: string[] = ['.trash', '.sync', '.control'];

// 行草稿稳定 id 序列（ForEach key 用；wire 无感）
let wsUidSeq: number = 0;

export function nextWsUid(): number {
  wsUidSeq++;
  return wsUidSeq;
}

// ---------- 校验（纯函数；镜像 server 校验） ----------

// 校验单条路径（镜像 server validateWorkspaceAccessPath；null = 合法）。
// 规则序与 server 一致：空串 → 绝对路径 → 反斜杠 → 控制字符 → files/ 前缀 →
// 尾 / → 段级（空段 / . / ..）→ 顶层保留名（仅顶层；files/reports/.trash/x 合法）。
export function validateWsAccessPath(p: string): string | null {
  if (p.length === 0) {
    return 'empty';
  }
  if (p.startsWith('/')) {
    return 'absolute';
  }
  if (p.includes('\\')) {
    return 'backslash';
  }
  for (let i = 0; i < p.length; i++) {
    const code: number = p.charCodeAt(i);
    if (code < 32 || code === 127) {
      return 'control';
    }
  }
  if (!p.startsWith('files/')) {
    return 'not_files';
  }
  if (p.endsWith('/')) {
    return 'trailing_slash';
  }
  const rel: string = p.slice('files/'.length);
  const segs: string[] = rel.split('/');
  for (const seg of segs) {
    if (seg === '') {
      return 'empty_segment';
    }
    if (seg === '.' || seg === '..') {
      return 'dot_segment';
    }
  }
  for (const reserved of RESERVED_TOP_LEVEL) {
    if (rel === reserved || rel.startsWith(reserved + '/')) {
      return 'reserved';
    }
  }
  return null;
}

// 结构化校验问题（编辑器行内红字 + 保存门；与插件 AccessIssue 同形）
export class WsAccessIssue {
  list: string = 'grants'; // 'grants' | 'restrictions'
  index: number = 0; // 该列表内规则下标（-1 = 列表级问题）
  kind: string = '';
  detail: string = '';
}

function pushIssue(out: WsAccessIssue[], list: string, index: number, kind: string, detail: string): void {
  const it: WsAccessIssue = new WsAccessIssue();
  it.list = list;
  it.index = index;
  it.kind = kind;
  it.detail = detail;
  out.push(it);
}

function validateList(out: WsAccessIssue[], rules: WorkspaceAccessRule[], list: string,
  allowed: string[], teams: string[] | null): void {
  if (rules.length > WS_MAX_RULES_PER_LIST) {
    pushIssue(out, list, -1, 'too_many_rules', String(rules.length));
  }
  const seen: string[] = [];
  for (let i = 0; i < rules.length; i++) {
    const rule: WorkspaceAccessRule = rules[i];
    const team: string = rule.team.trim();
    if (team === '') {
      pushIssue(out, list, i, 'empty_team', '');
    } else {
      if (seen.indexOf(team) >= 0) {
        pushIssue(out, list, i, 'dup_team', team);
      }
      seen.push(team);
      if (teams !== null && teams.indexOf(team) < 0) {
        pushIssue(out, list, i, 'unknown_team', team);
      }
    }
    if (rule.paths.length === 0) {
      pushIssue(out, list, i, 'no_paths', '');
    }
    if (rule.paths.length > WS_MAX_PATHS_PER_RULE) {
      pushIssue(out, list, i, 'too_many_paths', String(rule.paths.length));
    }
    if (allowed.indexOf(rule.mode) < 0) {
      pushIssue(out, list, i, 'bad_mode', rule.mode);
    }
    for (const p of rule.paths) {
      if (validateWsAccessPath(p) !== null) {
        pushIssue(out, list, i, 'bad_path', p);
      }
    }
  }
}

// 纯校验（保存门 + 行内红字同一来源；镜像插件 validateAccess）：
// teams = /teams 候选名单（null = 端点不可用 → 跳过「团队不存在」检查）。
export function validateWsAccess(a: WorkspaceAccess | null, teams: string[] | null): WsAccessIssue[] {
  const issues: WsAccessIssue[] = [];
  if (a === null) {
    return issues;
  }
  validateList(issues, a.grants, 'grants', WS_GRANT_MODES, teams);
  validateList(issues, a.restrictions, 'restrictions', WS_RESTRICTION_MODES, teams);
  return issues;
}

// ---------- 载荷（编辑器值 → wire 对象；恒为对象，永不为 null） ----------

function cleanRules(rules: WorkspaceAccessRule[], allowed: string[]): Record<string, Object>[] {
  const out: Record<string, Object>[] = [];
  for (const r of rules) {
    const team: string = r.team.trim();
    const paths: string[] = [];
    for (const p of r.paths) {
      if (p.length > 0) {
        paths.push(p);
      }
    }
    if (!team || paths.length === 0) {
      continue;
    }
    if (allowed.indexOf(r.mode) < 0) {
      continue;
    }
    const o: Record<string, Object> = {};
    o['team'] = team;
    o['paths'] = paths;
    o['mode'] = r.mode;
    out.push(o);
  }
  return out;
}

// 编辑器值 → wire 载荷（恒为对象，永不为 null——与 modelAccess 的 null-清除语义不同）：
// 两列表均为空 → {}（server 语义：空对象 = 清空两列表）。
export function buildWsAccessPayload(a: WorkspaceAccess): Record<string, Object> {
  const out: Record<string, Object> = {};
  const grants: Record<string, Object>[] = cleanRules(a.grants, WS_GRANT_MODES);
  if (grants.length > 0) {
    out['grants'] = grants;
  }
  const restrictions: Record<string, Object>[] = cleanRules(a.restrictions, WS_RESTRICTION_MODES);
  if (restrictions.length > 0) {
    out['restrictions'] = restrictions;
  }
  return out; // {} = 清空两列表
}

// ---------- 读取解析（CR 形状宽容：flat cr.workspaceAccess / 完整 CR cr.spec.workspaceAccess） ----------

function parseRules(raw: Object | undefined): WorkspaceAccessRule[] {
  const arr: Object[] | null = arrVal(raw);
  if (arr === null) {
    return [];
  }
  const out: WorkspaceAccessRule[] = [];
  for (const it of arr) {
    const o: Record<string, Object> | null = objOf(it);
    if (o === null) {
      continue;
    }
    if (typeof o['team'] !== 'string' || typeof o['mode'] !== 'string') {
      continue;
    }
    const rule: WorkspaceAccessRule = new WorkspaceAccessRule();
    rule.uid = nextWsUid();
    rule.team = o['team'] as string;
    rule.mode = o['mode'] as string;
    rule.paths = strArrOf(o, 'paths');
    out.push(rule);
  }
  return out;
}

function extractWorkspaceAccess(cr: Record<string, Object>): WorkspaceAccess | null {
  const spec: Record<string, Object> | null = objOf(cr['spec']);
  const holder: Record<string, Object> = spec !== null ? spec : cr;
  const wa: Record<string, Object> | null = objOf(holder['workspaceAccess']);
  if (wa === null) {
    return null;
  }
  const out: WorkspaceAccess = new WorkspaceAccess();
  out.grants = parseRules(wa['grants']);
  out.restrictions = parseRules(wa['restrictions']);
  if (out.grants.length === 0 && out.restrictions.length === 0) {
    return null;
  }
  return out;
}

// 读人员的工作区访问（GET /humans/{name}）；未配置 → null（编辑器显「未配置（继承默认）」）。
export async function getHumanWorkspaceAccess(conn: AtConnection, name: string): Promise<WorkspaceAccess | null> {
  const path: string = `${AT_CTRL}/humans/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const cr: Record<string, Object> = jsonOf(resp);
  if (objOf(cr) === null) {
    throw new AtRequestError(t($r('app.string.at_human_cr_read_invalid')));
  }
  return extractWorkspaceAccess(cr);
}

// 保存 spec.workspaceAccess（读-改-写，任务书强约束：只动 workspaceAccess 一个字段，
// 其余字段原样带回）；完整 CR 形状 PUT 整体 CR，flat 形状 PUT spec-direct body；
// PUT 404/405 → PATCH merge-patch 兜底（只发 workspaceAccess 对象；{} = 清空两列表，
// 绝不发 null）。返回实际使用的 method。
function cloneRecord(o: Record<string, Object>, excludeKey: string): Record<string, Object> {
  const out: Record<string, Object> = {};
  for (const k of Object.keys(o)) {
    if (k !== excludeKey) {
      out[k] = o[k];
    }
  }
  return out;
}

export async function saveHumanWorkspaceAccess(conn: AtConnection, name: string,
  access: WorkspaceAccess): Promise<string> {
  const payload: Record<string, Object> = buildWsAccessPayload(access); // {} = 清空
  const path: string = `${AT_CTRL}/humans/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const cr: Record<string, Object> = jsonOf(resp);
  if (objOf(cr) === null) {
    throw new AtRequestError(t($r('app.string.at_human_cr_read_invalid')));
  }
  const spec: Record<string, Object> | null = objOf(cr['spec']);
  let body: Record<string, Object>;
  if (spec !== null) {
    // 完整 CR 形状：整体 CR PUT（只替换 workspaceAccess）
    body = cloneRecord(cr, 'spec');
    const nextSpec: Record<string, Object> = cloneRecord(spec, 'workspaceAccess');
    nextSpec['workspaceAccess'] = payload;
    body['spec'] = nextSpec;
  } else {
    // flat 形状：spec-direct body（其余键原样带回）
    body = cloneRecord(cr, 'workspaceAccess');
    body['workspaceAccess'] = payload;
  }
  const put: http.HttpResponse = await doAtRequest(path, http.RequestMethod.PUT,
    JSON.stringify(body), conn);
  if (okOf(put)) {
    return 'PUT';
  }
  if (put.responseCode !== 404 && put.responseCode !== 405) {
    throw new AtRequestError(`HTTP ${put.responseCode}`);
  }
  // 旧控制器无 PUT /humans → PATCH merge-patch 兜底（只发 workspaceAccess 对象）
  const patch: Record<string, Object> = {};
  if (spec !== null) {
    const specPatch: Record<string, Object> = {};
    specPatch['workspaceAccess'] = payload;
    patch['spec'] = specPatch;
  } else {
    patch['workspaceAccess'] = payload;
  }
  const p: http.HttpResponse = await doAtRequest(path, http.RequestMethod.PATCH,
    JSON.stringify(patch), conn);
  if (!okOf(p)) {
    throw new AtRequestError(`HTTP ${p.responseCode}`);
  }
  return 'PATCH';
}

// ---------- 保存后 re-GET 验证（#1502 silent-drop 检测，插件 verifyWorkspaceAccessSaved 1:1） ----------

export class WsAccessVerifyResult {
  // true = 回读内容与所存等价（或所存为空且回读亦空）
  verified: boolean = false;
  // 服务端实际回读的 workspaceAccess（null = 响应未含此字段）
  current: WorkspaceAccess | null = null;
}

// 插件 accessIsEmpty：null / 两列表均空 = 空
function wsAccessIsEmpty(a: WorkspaceAccess | null): boolean {
  if (a === null) {
    return true;
  }
  return a.grants.length === 0 && a.restrictions.length === 0;
}

// 插件 rulesEqual 1:1：每规则 → {team: trim, paths: 排序, mode} 序列化后
// 列表内排序，再 {g, r} 整体序列化比较——集合等价、序不敏感。
function wsNormList(list: WorkspaceAccessRule[]): string[] {
  const out: string[] = [];
  for (const r of list) {
    const paths: string[] = r.paths.slice();
    paths.sort();
    const o: Record<string, Object> = {};
    o['team'] = r.team.trim();
    o['paths'] = paths;
    o['mode'] = r.mode;
    out.push(JSON.stringify(o));
  }
  out.sort();
  return out;
}

function wsNormOf(x: WorkspaceAccess | null): string {
  const o: Record<string, Object> = {};
  o['g'] = x !== null ? wsNormList(x.grants) : [];
  o['r'] = x !== null ? wsNormList(x.restrictions) : [];
  return JSON.stringify(o);
}

function wsRulesEqual(a: WorkspaceAccess | null, b: WorkspaceAccess | null): boolean {
  return wsNormOf(a) === wsNormOf(b);
}

// 保存后 re-GET 验证（任务书强制降级：控制器未重建 #1502 时 PUT/PATCH
// 静默丢弃未知字段，200 但不落库）：
// - 所存为空（清空）→ 回读空 / 无字段 = 相符；
// - 所存非空 → 回读必须含等价规则（team/paths/mode 集合等价，序不敏感）。
// #1502 快照 GET /humans/{name} 不回显 workspaceAccess（write-only）→
// 即便新控制器保存成功，回读仍可能为 null → verified = false（UI 按
// 「版本不支持 / 未回显」告警展示，不断言保存一定失败）。
export async function verifyHumanWorkspaceAccessSaved(conn: AtConnection, name: string,
  saved: WorkspaceAccess): Promise<WsAccessVerifyResult> {
  const path: string = `${AT_CTRL}/humans/${encodeURIComponent(name)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const cr: Record<string, Object> = jsonOf(resp);
  if (objOf(cr) === null) {
    throw new AtRequestError(t($r('app.string.at_human_cr_read_invalid')));
  }
  const out: WsAccessVerifyResult = new WsAccessVerifyResult();
  out.current = extractWorkspaceAccess(cr);
  out.verified = wsAccessIsEmpty(saved)
    ? wsAccessIsEmpty(out.current)
    : out.current !== null && wsRulesEqual(out.current, saved);
  return out;
}

// ---------- 团队清单（候选 + 默认访问派生） ----------

export class WsTeams {
  teams: string[] = [];
  // 团队名 → humanMembers 人名（TeamMemberSpec 对象 {name,...} 与纯字符串均接受）
  membership: Record<string, string[]> = {};
  // true = /teams 端点 404/403 → 团队名降级自由输入 + 跳过不存在校验
  unavailable: boolean = false;
}

// 拉团队清单（GET /teams）：响应 { teams:[...] } / { items:[...] } / 裸数组；
// 团队名 = item.name（metadata.name 兜底）；404/403 → unavailable（不抛——降级项）。
export async function fetchWsTeams(conn: AtConnection): Promise<WsTeams> {
  const out: WsTeams = new WsTeams();
  try {
    const resp: http.HttpResponse = await doAtRequest(`${AT_CTRL}/teams`, http.RequestMethod.GET, null, conn);
    if (!okOf(resp)) {
      throw new AtRequestError(`HTTP ${resp.responseCode}`);
    }
    const body: Object = resp.result;
    let list: Object[] = [];
    if (typeof body === 'string') {
      const parsed: Object = JSON.parse(body as string);
      if (Array.isArray(parsed)) {
        list = parsed as Object[];
      } else {
        const rec: Record<string, Object> | null = objOf(parsed);
        if (rec !== null) {
          list = arrVal(rec['items']) ?? arrVal(rec['teams']) ?? [];
        }
      }
    }
    for (const it of list) {
      const o: Record<string, Object> | null = objOf(it);
      if (o === null) {
        continue;
      }
      const meta: Record<string, Object> | null = objOf(o['metadata']);
      let name: string = strVal(o['name'], '');
      if (name.length === 0) {
        name = meta !== null ? strVal(meta['name'], '') : '';
      }
      name = name.trim();
      if (name.length === 0 || out.teams.indexOf(name) >= 0) {
        continue;
      }
      out.teams.push(name);
      const members: string[] = [];
      const hm: Object[] | null = arrVal(o['humanMembers']);
      if (hm !== null) {
        for (const m of hm) {
          if (typeof m === 'string') {
            const nm: string = (m as string).trim();
            if (nm.length > 0) {
              members.push(nm);
            }
          } else {
            const mo: Record<string, Object> | null = objOf(m);
            if (mo !== null) {
              const nm: string = strVal(mo['name'], '').trim();
              if (nm.length > 0) {
                members.push(nm);
              }
            }
          }
        }
      }
      if (members.length > 0) {
        out.membership[name] = members;
      }
    }
    return out;
  } catch (e) {
    const st: number = httpStatusOf(e instanceof Error ? e : new Error(String(e)));
    if (st === 404 || st === 403) {
      out.unavailable = true;
      return out;
    }
    throw e instanceof Error ? e : new Error(String(e));
  }
}
