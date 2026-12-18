// AtLocalAttention.ets —— attention 决策域本地移植（读聚合 + 人类身份答回）
//
// 工作台插件 attention_api.py 语义移植（字段契约，字段/文案对齐，不新增协议）：
//   GET /attention?include_resolved=0&refresh=0
//        项目列表 → 逐项目 /api/v1/projects/{id}/attention 合并 → 过滤 resolved →
//        requested_at 倒序 → 30s 进程内缓存（refresh=1 绕过；未部署结果缓存 120s）→
//        附本地 answered 状态（answered_locally / count / cached / errors /
//        answered_history）。controller 404 = 端点未部署（旧版本）→ HTTP 200 +
//        {deployed: false}（诚实降级：UI 不显示 badge、不报错）；逐项目失败不致命。
//   POST /attention/answer
//        校验链：task_id/answer 必填 → 400；room 缺失 → 502；本地已答
//        （key = task_id:kind:attempt）→ 409；有 options 时必须是 option id → 400；
//        自由文本 ≤500 → 400；未登录 Matrix → 401；以人类身份（Matrix 登录 token）
//        发 DECISION 行格式消息回任务房间（text 补充行 + basis 依据行）→ 成功写
//        本地记录 + 返回 event_id。
//
// 本地 answered 持久化 = AtCacheStore kv 表（键 attention_answered，等价插件
// <state>/attention-answered.json：去重与 UI 状态同口径，跨账号切换共享——
// 决策归属任务/房间而非 App 账号）。

import { http } from '@kit.NetworkKit';
import { AtConnection } from '../ConnectionStore';
import { storageAcctOf } from '../AccountScope';
import {
  AtResp,
  errorResp,
  jsonOk,
  dialMatrix,
  dialController,
  queryParam,
  effectiveControllerToken,
  orderedAddresses,
  quote,
  classifyError,
  pinnedNote
} from './AtLocalCore';
import { kvGet, kvSet } from '../db/AtCacheStore';
import { objOf, arrOf, strOf, boolOf } from '../JsonUtil';
import { projectKeyOf, ownerTeamIdOf } from '../workflow/wfKeys';
import { t, tf } from '../I18n';

const CACHE_TTL_MS: number = 30000;
const NOT_DEPLOYED_TTL_MS: number = 120000;
const MAX_PROJECTS: number = 100;
const CONCURRENCY: number = 4;
const DIAL_MS: number = 6000;
const SEND_MS: number = 15000;
const MAX_ANSWER_LEN: number = 500;
// 本地 answered 记录：按当前账号隔离（记录含 room_id/answer 文本，跨账号展示会串内容；
// 键尾带 acct，登出时 accountClearAll 的 `%:{acct}%` 也能清到）
const ANSWERED_KV_KEY: string = 'attention_answered';

function answeredKeyOf(acct: string): string {
  return `${ANSWERED_KV_KEY}:${acct}`;
}

// 聚合结果传输错误（code + 可读 detail，端点直接转 errorResp）
class AttentionApiError extends Error {
  code: number = 0;

  constructor(code: number, message: string) {
    super(message);
    this.code = code;
  }
}

// 30s 聚合缓存（key = include_resolved；未部署结果长缓存，防旧 controller 下轮询空转）
interface AttnCacheEntry {
  until: number;
  result: Record<string, Object>;
}

let attnCache: Record<string, AttnCacheEntry> = {};
// 账号/连接代际号：resetAttentionCaches 递增；旧代际在途聚合不得回写缓存
let attnGen: number = 0;

// 账号/连接变更：清 30s 聚合缓存（含未部署长缓存与 answered 快照）
export function resetAttentionCaches(): void {
  attnGen++;
  attnCache = {};
}

// ---------- 纯工具（与插件 attention_api.py 同文移植） ----------

// 去重键 = task_id:kind:attempt（同一请求的重复回答被 409 挡下）
function answerKeyOf(taskId: string, kind: string, attempt: number): string {
  return `${taskId}:${kind.length > 0 ? kind : 'other'}:${attempt}`;
}

// requested_at → epoch ms（排序/展示用；解析失败 → 0 = 排最后，不伪造）
function requestedTsOf(v: string): number {
  const s: string = v.trim();
  if (s.length === 0) {
    return 0;
  }
  const t: number = Date.parse(s);
  return isNaN(t) ? 0 : t;
}

function attemptEq(a: Object | undefined, b: number): boolean {
  if (typeof a === 'number') {
    return (a as number) === b;
  }
  if (typeof a === 'string') {
    const n: number = Number.parseInt(a as string, 10);
    if (!isNaN(n)) {
      return n === b;
    }
    return (a as string) === String(b);
  }
  return false;
}

function attemptNumOf(v: Object | undefined): number {
  if (typeof v === 'number') {
    return v as number;
  }
  if (typeof v === 'string') {
    const n: number = Number.parseInt(v as string, 10);
    if (!isNaN(n)) {
      return n;
    }
  }
  return 1;
}

function respText(r: AtResp): string {
  return typeof r.result === 'string' ? r.result as string : '';
}

function respDetail(r: AtResp): string {
  try {
    const rec: Record<string, Object> | null = objOf(JSON.parse(respText(r)) as Object);
    return rec !== null ? strOf(rec, 'detail', '') : '';
  } catch (e) {
    return '';
  }
}

function queryIntOf(query: string, key: string, dflt: number): number {
  const raw: string = queryParam(query, key);
  if (raw.length === 0) {
    return dflt;
  }
  const n: number = Number.parseInt(raw, 10);
  return isNaN(n) ? dflt : n;
}

function queryBoolOf(query: string, key: string): boolean {
  const raw: string = queryParam(query, key).toLowerCase();
  return raw === '1' || raw === 'true' || raw === 'yes' || raw === 'on';
}

// ---------- 本地 answered 持久化（去重 + UI 状态） ----------

async function loadAnswered(acct: string): Promise<Record<string, Object>> {
  const raw: string = await kvGet(answeredKeyOf(acct));
  if (raw.length === 0) {
    return {};
  }
  try {
    const rec: Record<string, Object> | null = objOf(JSON.parse(raw) as Object);
    return rec !== null ? rec : {};
  } catch (e) {
    return {};
  }
}

// ---------- 读侧：聚合 ----------

// 项目列表 → 逐项目 attention 合并（无缓存层，调用方自管）。
// 抛 AttentionApiError(502) = 整体不可用（无 token / 列表 5xx）；
// 404 = 端点未部署 → {deployed: false}（不抛）。
async function fetchAll(conn: AtConnection, inc: number): Promise<Record<string, Object>> {
  // 有效认证（identity ok → Matrix token；旧控制器/单操作员 → 管理员 token 回退）
  const token: string = effectiveControllerToken(conn);
  if (token.length === 0) {
    throw new AttentionApiError(502, t($r('app.string.at_att_no_creds')));
  }
  let listResp: AtResp;
  try {
    listResp = await dialController(conn, 'api/v1/projects', '', http.RequestMethod.GET,
      null, null, null, false, DIAL_MS);
  } catch (e) {
    throw new AttentionApiError(502,
      tf($r('app.string.at_att_projects_fail'), classifyError(e as Error) + pinnedNote(conn, 'controller')));
  }
  if (listResp.responseCode === 404) {
    const emptyItems: Object[] = [];
    const emptyErrs: string[] = [];
    const undeployed: Record<string, Object> = {
      'deployed': false,
      'items': emptyItems,
      'errors': emptyErrs
    };
    return undeployed;
  }
  if (listResp.responseCode !== 200) {
    throw new AttentionApiError(502, tf($r('app.string.at_att_projects_http'), listResp.responseCode));
  }
  let rawList: Object[] = [];
  try {
    const parsed: Object = JSON.parse(respText(listResp)) as Object;
    if (Array.isArray(parsed)) {
      rawList = parsed as Object[];
    } else {
      const rec: Record<string, Object> | null = objOf(parsed);
      if (rec !== null) {
        rawList = arrOf(rec, 'projects');
      }
    }
  } catch (e) {
    throw new AttentionApiError(502, t($r('app.string.at_att_projects_bad_json')));
  }
  // 项目去重（同 fetchProjectSummaries 约定：按归一项目键 project_uid || project_id，
  // 优先带 team 键者）
  const byId: Map<string, Record<string, Object>> = new Map();
  for (const p of rawList) {
    const rec: Record<string, Object> | null = objOf(p);
    if (rec === null) {
      continue;
    }
    const pid: string = projectKeyOf(rec);
    if (pid.length === 0) {
      continue;
    }
    const cur: Record<string, Object> | undefined = byId.get(pid);
    if (cur === undefined) {
      byId.set(pid, rec);
    } else if (ownerTeamIdOf(cur).length === 0 && ownerTeamIdOf(rec).length > 0) {
      byId.set(pid, rec);
    }
  }
  const projects: Record<string, Object>[] = [];
  for (const rec of byId.values()) {
    projects.push(rec);
    if (projects.length >= MAX_PROJECTS) {
      break;
    }
  }
  const errors: string[] = [];
  const items: Object[] = [];
  let notDeployed: boolean = false;
  const one: (proj: Record<string, Object>) => Promise<void> = async (proj: Record<string, Object>): Promise<void> => {
    // 404 一旦出现即整体降级：其余项目不再发请求（旧 controller 下避免全量空扫）
    if (notDeployed) {
      return;
    }
    // 路由项目键归一 project_uid || project_id（旧响应只有 project_id 时不变）
    const pid: string = projectKeyOf(proj);
    const team: string = ownerTeamIdOf(proj);
    let q: string = `include_resolved=${inc}&limit=200`;
    if (team.length > 0) {
      q += `&team=${quote(team, '')}`;
    }
    let r: AtResp;
    try {
      r = await dialController(conn, `api/v1/projects/${quote(pid, '')}/attention`, q,
        http.RequestMethod.GET, null, null, null, false, DIAL_MS);
    } catch (e) {
      errors.push(`${pid}: ${String(e).slice(0, 120)}`);
      return;
    }
    if (r.responseCode === 404) {
      notDeployed = true;
      return;
    }
    if (r.responseCode !== 200) {
      errors.push(`${pid}: ${r.responseCode === 0 ? 'unreachable' : `Controller ${r.responseCode}`}`);
      return;
    }
    try {
      const payload: Record<string, Object> | null = objOf(JSON.parse(respText(r)) as Object);
      if (payload === null) {
        return;
      }
      // payload 若有项目键以归一值为准；两键都缺 → 回退本轮请求键（缺省不伪造）
      const payloadPid: string = projectKeyOf(payload);
      const pid2: string = payloadPid.length > 0 ? payloadPid : pid;
      for (const it of arrOf(payload, 'items')) {
        const itRec: Record<string, Object> | null = objOf(it);
        if (itRec === null) {
          continue;
        }
        if (inc === 0 && boolOf(itRec, 'resolved', false)) {
          continue;
        }
        const it2: Record<string, Object> = {};
        for (const k of Object.keys(itRec)) {
          it2[k] = itRec[k];
        }
        if (it2['project_id'] === undefined) {
          it2['project_id'] = pid2;
        }
        items.push(it2);
      }
    } catch (e) {
      errors.push(`${pid}: ${String(e).slice(0, 120)}`);
    }
  };
  // 并发 4（与插件 asyncio.Semaphore(4) 同口径）
  for (let i: number = 0; i < projects.length && !notDeployed; i += CONCURRENCY) {
    const chunk: Promise<void>[] = [];
    for (let j: number = i; j < i + CONCURRENCY && j < projects.length; j++) {
      chunk.push(one(projects[j]));
    }
    await Promise.all(chunk);
  }
  if (notDeployed) {
    const undeployed: Record<string, Object> = {
      'deployed': false,
      'items': [] as Object,
      'errors': errors
    };
    return undeployed;
  }
  // requested_at 倒序（解析失败的排最后，不伪造）
  items.sort((a: Object, b: Object): number => {
    const ra: Record<string, Object> | null = objOf(a);
    const rb: Record<string, Object> | null = objOf(b);
    const ta: number = ra !== null ? requestedTsOf(strOf(ra, 'requested_at', '')) : 0;
    const tb: number = rb !== null ? requestedTsOf(strOf(rb, 'requested_at', '')) : 0;
    return tb - ta;
  });
  const result: Record<string, Object> = {
    'deployed': true,
    'items': items,
    'errors': errors
  };
  return result;
}

// 聚合结果 + 本地 answered 状态（UI 去重标记 + 历史段）
async function withAnswered(result: Record<string, Object>, acct: string): Promise<Record<string, Object>> {
  const answered: Record<string, Object> = await loadAnswered(acct);
  const outItems: Object[] = [];
  for (const it of arrOf(result, 'items')) {
    const itRec: Record<string, Object> | null = objOf(it);
    if (itRec === null) {
      continue;
    }
    const key: string = answerKeyOf(strOf(itRec, 'task_id', ''), strOf(itRec, 'kind', ''),
      attemptNumOf(itRec['attempt']));
    const out: Record<string, Object> = {};
    for (const k of Object.keys(itRec)) {
      out[k] = itRec[k];
    }
    out['answered_locally'] = answered[key] !== undefined;
    outItems.push(out);
  }
  // answered_history：本地已答记录（answered_at 倒序）
  const entries: Record<string, Object>[] = [];
  for (const k of Object.keys(answered)) {
    const rec: Record<string, Object> | null = objOf(answered[k]);
    if (rec !== null) {
      entries.push(rec);
    }
  }
  entries.sort((a: Record<string, Object>, b: Record<string, Object>): number =>
    strOf(b, 'answered_at', '').localeCompare(strOf(a, 'answered_at', '')));
  const history: Object[] = [];
  for (const rec of entries) {
    history.push(rec);
  }
  const deployed: boolean = boolOf(result, 'deployed', true);
  const out: Record<string, Object> = {
    'deployed': deployed,
    'items': outItems,
    'count': outItems.length,
    'errors': arrOf(result, 'errors'),
    'cached': boolOf(result, 'cached', false),
    'answered_history': history
  };
  return out;
}

// ---------- 端点 1：GET /attention ----------

export async function handleAttentionGet(conn: AtConnection, query: string): Promise<AtResp> {
  const gen: number = attnGen;
  const inc: number = queryBoolOf(query, 'include_resolved') ? 1 : 0;
  const refresh: number = queryIntOf(query, 'refresh', 0);
  const acct: string = storageAcctOf(conn);
  const key: string = String(inc);
  if (refresh !== 1) {
    const hit: AttnCacheEntry | undefined = attnCache[key];
    if (hit !== undefined && hit.until > Date.now()) {
      const copy: Record<string, Object> = {};
      for (const k of Object.keys(hit.result)) {
        copy[k] = hit.result[k];
      }
      copy['cached'] = true;
      return jsonOk(await withAnswered(copy, acct));
    }
  }
  let result: Record<string, Object>;
  try {
    result = await fetchAll(conn, inc);
  } catch (e) {
    const err: Error = e as Error;
    if (err instanceof AttentionApiError) {
      return errorResp((err as AttentionApiError).code, err.message);
    }
    return errorResp(502, tf($r('app.string.at_att_fetch_fail'), err.message));
  }
  result['cached'] = false;
  const ttl: number = boolOf(result, 'deployed', true) ? CACHE_TTL_MS : NOT_DEPLOYED_TTL_MS;
  const entry: AttnCacheEntry = {
    until: Date.now() + ttl,
    result: result
  };
  if (gen === attnGen) {
    attnCache[key] = entry;
  }
  return jsonOk(await withAnswered(result, acct));
}

// ---------- 答侧 ----------

// 定位被回答的原请求（options 校验用）：先查 30s 聚合缓存（未答项都在里面），
// 未命中则绕过缓存现扫一次（回答是低频人工动作，成本可接受）。
// 找不到 → null（按无 options 处理：自由文本 ≤500）
async function findItem(conn: AtConnection, taskId: string, kind: string,
  attempt: number): Promise<Record<string, Object> | null> {
  const hit: AttnCacheEntry | undefined = attnCache['0'];
  if (hit !== undefined && hit.until > Date.now()) {
    const found: Record<string, Object> | null = matchItem(arrOf(hit.result, 'items'), taskId, kind, attempt);
    if (found !== null) {
      return found;
    }
  }
  try {
    const result: Record<string, Object> = await fetchAll(conn, 0);
    return matchItem(arrOf(result, 'items'), taskId, kind, attempt);
  } catch (e) {
    return null;
  }
}

function matchItem(items: Object[], taskId: string, kind: string,
  attempt: number): Record<string, Object> | null {
  for (const it of items) {
    const itRec: Record<string, Object> | null = objOf(it);
    if (itRec === null) {
      continue;
    }
    if (strOf(itRec, 'task_id', '') !== taskId) {
      continue;
    }
    const itKind: string = strOf(itRec, 'kind', '');
    if ((itKind.length > 0 ? itKind : 'other') !== kind) {
      continue;
    }
    if (!attemptEq(itRec['attempt'], attempt)) {
      continue;
    }
    return itRec;
  }
  return null;
}

// ---------- 端点 2：POST /attention/answer ----------

export async function handleAttentionAnswer(conn: AtConnection, body: string): Promise<AtResp> {
  let req: Record<string, Object> | null = null;
  try {
    req = objOf(JSON.parse(body) as Object);
  } catch (e) {
    return errorResp(400, t($r('app.string.at_local_body_not_json')));
  }
  if (req === null) {
    return errorResp(400, t($r('app.string.at_local_body_not_json')));
  }
  const taskId: string = strOf(req, 'task_id', '').trim();
  const answer: string = strOf(req, 'answer', '').trim();
  if (taskId.length === 0) {
    return errorResp(400, t($r('app.string.at_att_task_id_required')));
  }
  if (answer.length === 0) {
    return errorResp(400, t($r('app.string.at_att_answer_required')));
  }
  const roomId: string = strOf(req, 'room_id', '').trim();
  if (roomId.length === 0) {
    return errorResp(502, t($r('app.string.at_att_no_room')));
  }
  const kindRaw: string = strOf(req, 'kind', '');
  const kind: string = kindRaw.length > 0 ? kindRaw : 'other';
  const attempt: number = attemptNumOf(req['attempt']);
  const textSupp: string = strOf(req, 'text', '').trim();
  const basis: string = strOf(req, 'basis', '').trim();
  const key: string = answerKeyOf(taskId, kind, attempt);
  const acct: string = storageAcctOf(conn);
  let answered: Record<string, Object>;
  try {
    answered = await loadAnswered(acct);
  } catch (e) {
    answered = {};
  }
  if (answered[key] !== undefined) {
    return errorResp(409, t($r('app.string.at_att_already_answered')));
  }
  // answer 校验：有 options → option id 之一；无 → 自由文本 ≤500
  const item: Record<string, Object> | null = await findItem(conn, taskId, kind, attempt);
  const optionIds: string[] = [];
  if (item !== null) {
    for (const o of arrOf(item, 'options')) {
      const oRec: Record<string, Object> | null = objOf(o);
      const oid: string = oRec !== null ? strOf(oRec, 'id', '') : '';
      if (oid.length > 0) {
        optionIds.push(oid);
      }
    }
  }
  if (optionIds.length > 0) {
    if (optionIds.indexOf(answer) < 0) {
      return errorResp(400, tf($r('app.string.at_att_answer_option'), optionIds.join(', ')));
    }
  } else if (answer.length > MAX_ANSWER_LEN) {
    return errorResp(400, tf($r('app.string.at_att_answer_too_long'), MAX_ANSWER_LEN));
  }
  // 人类身份发送（Matrix 登录 token = 当前登录人类账号本身）
  const token: string = conn.matrix.accessToken.trim();
  if (token.length === 0) {
    return errorResp(401, t($r('app.string.at_att_not_logged_in')));
  }
  if (orderedAddresses(conn, 'matrix').length === 0) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  const lines: string[] = [`DECISION: ${taskId} → ${answer}`];
  if (textSupp.length > 0) {
    lines.push(textSupp);
  }
  if (basis.length > 0) {
    lines.push(`basis: ${basis}`);
  }
  const content: Record<string, Object> = {
    'msgtype': 'm.text',
    'body': lines.join('\n')
  };
  const txn: string = `wb-attn-${Date.now()}-${Math.floor(Math.random() * 1000000).toString(36)}`;
  let resp: AtResp;
  try {
    resp = await dialMatrix(conn,
      `rooms/${quote(roomId, '')}/send/m.room.message/${txn}`, '',
      http.RequestMethod.PUT, JSON.stringify(content), null, null, false, SEND_MS);
  } catch (e) {
    return errorResp(502, tf($r('app.string.at_att_send_fail'), classifyError(e as Error) + pinnedNote(conn, 'matrix')));
  }
  if (resp.responseCode >= 400) {
    const detail: string = respDetail(resp);
    return errorResp(502,
      tf($r('app.string.at_att_send_http'), resp.responseCode,
        detail.length > 0 ? ` ${detail.slice(0, 200)}` : ''));
  }
  let eventId: string = '';
  try {
    const sendRec: Record<string, Object> | null = objOf(JSON.parse(respText(resp)) as Object);
    eventId = sendRec !== null ? strOf(sendRec, 'event_id', '') : '';
  } catch (e) {
    eventId = '';
  }
  const answeredAt: string = new Date().toISOString().replace(/\.\d+Z$/, 'Z');
  const record: Record<string, Object> = {
    'key': key,
    'task_id': taskId,
    'kind': kind,
    'attempt': attempt,
    'answer': answer,
    'basis': basis,
    'room_id': roomId,
    'answered_at': answeredAt,
    'event_id': eventId
  };
  // 写入前复检（回答是低频人工动作，防双击竞态；与插件 二次 _load_answered 同口径）
  try {
    answered = await loadAnswered(acct);
  } catch (e) {
    answered = {};
  }
  if (answered[key] !== undefined) {
    return errorResp(409, t($r('app.string.at_att_already_answered')));
  }
  answered[key] = record;
  try {
    await kvSet(answeredKeyOf(acct), JSON.stringify(answered));
  } catch (e) {
    return errorResp(500, tf($r('app.string.at_att_record_save_fail'), (e as Error).message));
  }
  const out: Record<string, Object> = {
    'ok': true,
    'key': key,
    'room_id': roomId,
    'event_id': eventId,
    'answered_at': answeredAt
  };
  return jsonOk(out);
}
