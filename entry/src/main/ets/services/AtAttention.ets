/*
 * Attention 决策数据层（UI 侧）—— 待决策（attention）并入通知中心的数据通道。
 *
 * 端点（本地插件 AtLocalAttention，工作台 attention_api.py 语义移植）：
 *   GET  attention?include_resolved=0&refresh=0/1 → {deployed, items[], count, errors[],
 *        cached, answered_history[]}；controller 404 = 端点未部署 → deployed:false（HTTP 200，
 *        诚实降级）；controller 不可用 → 502（调用方保留旧数据）。
 *   POST attention/answer {room_id, task_id, kind, attempt, answer, text?, basis?}
 *        → {ok, key, room_id, event_id, answered_at}；400/409/502 均带可读 detail。
 *
 * 纯函数（attentionKeyOf / requestedTsOf / parseAttention* / pendingOf）独立导出。
 */

import { http } from '@kit.NetworkKit';
import { AtConnection, connLabel } from './ConnectionStore';
import { storageAcctOf } from './AccountScope';
import { doAtRequest, okOf, jsonOf, AtRequestError } from './ConnectionService';
import { objOf, arrOf, strOf, numOf, boolOf } from './JsonUtil';
import { atcKey, atcGet, atcSet, atcIsFresh, atcCountHit } from './cache/cacheStore';
import { projectKeyOf } from './workflow/wfKeys';

// 单个 attention 决策请求（字段契约对齐：选项=options、推荐=suggested 仅提示、
// 期限=expires_at、依据=basis、兜底=模式切换类选项 human-only）
export interface AttentionOption {
  id: string;
  label: string;
}

export interface AttentionItem {
  taskId: string;
  taskTitle: string;
  taskStatus: string;
  kind: string; // approval | decision | escalation | other
  question: string;
  attempt: number;
  requestedAt: string; // ISO 8601
  resolved: boolean;
  options: AttentionOption[];
  suggested: string; // 推荐 option id（仅提示，绝不自动选中/提交）
  expiresAt: string;
  projectId: string;
  worker: string;
  roomId: string;
  answeredLocally: boolean;
}

// 本地已答记录（answered_history 元素；去重键 = task_id:kind:attempt）
export interface AttentionAnsweredRecord {
  key: string;
  taskId: string;
  kind: string;
  attempt: number;
  answer: string;
  basis: string;
  roomId: string;
  answeredAt: string;
  eventId: string;
}

export interface AttentionData {
  deployed: boolean;
  items: AttentionItem[];
  cached: boolean;
  errors: string[];
  answeredHistory: AttentionAnsweredRecord[];
}

// ---------- 纯函数（node 自测镜像） ----------

// 去重键 = task_id:kind:attempt（attempt 缺省 = 1；kind 空 = other）
export function attentionKeyOf(taskId: string, kind: string, attempt: number | null): string {
  const k: string = kind.length > 0 ? kind : 'other';
  const a: number = attempt !== null ? attempt : 1;
  return `${taskId}:${k}:${a}`;
}

// requested_at → epoch ms（解析失败 → 0，不伪造）
export function requestedTsOf(v: string): number {
  const s: string = v.trim();
  if (s.length === 0) {
    return 0;
  }
  const t: number = Date.parse(s);
  return isNaN(t) ? 0 : t;
}

function parseOptionArr(arr: Object[]): AttentionOption[] {
  const out: AttentionOption[] = [];
  for (const item of arr) {
    const o: Record<string, Object> | null = objOf(item);
    if (o === null) {
      continue;
    }
    out.push({
      id: strOf(o, 'id', ''),
      label: strOf(o, 'label', '')
    });
  }
  return out;
}

export function parseAttentionItem(o: Record<string, Object>): AttentionItem {
  return {
    taskId: strOf(o, 'task_id', ''),
    taskTitle: strOf(o, 'task_title', ''),
    taskStatus: strOf(o, 'task_status', ''),
    kind: strOf(o, 'kind', 'other'),
    question: strOf(o, 'question', ''),
    attempt: numOf(o, 'attempt', 1),
    requestedAt: strOf(o, 'requested_at', ''),
    resolved: boolOf(o, 'resolved', false),
    options: parseOptionArr(arrOf(o, 'options')),
    suggested: strOf(o, 'suggested', ''),
    expiresAt: strOf(o, 'expires_at', ''),
    projectId: projectKeyOf(o),
    worker: strOf(o, 'worker', ''),
    roomId: strOf(o, 'room_id', ''),
    answeredLocally: boolOf(o, 'answered_locally', false)
  };
}

export function parseAttentionData(rec: Record<string, Object> | null): AttentionData {
  const items: AttentionItem[] = [];
  if (rec !== null) {
    for (const item of arrOf(rec, 'items')) {
      const o: Record<string, Object> | null = objOf(item);
      if (o === null) {
        continue;
      }
      items.push(parseAttentionItem(o));
    }
  }
  const history: AttentionAnsweredRecord[] = [];
  if (rec !== null) {
    for (const item of arrOf(rec, 'answered_history')) {
      const o: Record<string, Object> | null = objOf(item);
      if (o === null) {
        continue;
      }
      history.push({
        key: strOf(o, 'key', ''),
        taskId: strOf(o, 'task_id', ''),
        kind: strOf(o, 'kind', ''),
        attempt: numOf(o, 'attempt', 1),
        answer: strOf(o, 'answer', ''),
        basis: strOf(o, 'basis', ''),
        roomId: strOf(o, 'room_id', ''),
        answeredAt: strOf(o, 'answered_at', ''),
        eventId: strOf(o, 'event_id', '')
      });
    }
  }
  return {
    deployed: rec !== null && boolOf(rec, 'deployed', true),
    items: items,
    cached: rec !== null && boolOf(rec, 'cached', false),
    errors: rec !== null ? strArrCopy(arrOf(rec, 'errors')) : [],
    answeredHistory: history
  };
}

function strArrCopy(arr: Object[]): string[] {
  const out: string[] = [];
  for (const item of arr) {
    if (typeof item === 'string') {
      out.push(item as string);
    }
  }
  return out;
}

// 待决策过滤：未 resolved 且本地未答（含 409 前的乐观态）
export function pendingOf(items: AttentionItem[]): AttentionItem[] {
  const out: AttentionItem[] = [];
  for (const it of items) {
    if (!it.resolved && !it.answeredLocally) {
      out.push(it);
    }
  }
  return out;
}

// 通知去重/已读行键（与 apprKeyOf/mentionKeyOf 同风格；无 roomId 回落键）
export function attentionRowKeyOf(it: AttentionItem): string {
  return attentionKeyOf(it.taskId, it.kind, it.attempt);
}

// Item → kv 缓存载荷 Record（通知中心缓存首屏往返用；ArkTS 无 Object 直赋）
export function attentionItemToPayload(it: AttentionItem): Record<string, Object> {
  const opts: Object[] = [];
  for (const o of it.options) {
    const r: Record<string, Object> = {
      'id': o.id,
      'label': o.label
    };
    opts.push(r);
  }
  const out: Record<string, Object> = {
    'task_id': it.taskId,
    'task_title': it.taskTitle,
    'task_status': it.taskStatus,
    'kind': it.kind,
    'question': it.question,
    'attempt': it.attempt,
    'requested_at': it.requestedAt,
    'resolved': it.resolved,
    'options': opts,
    'suggested': it.suggested,
    'expires_at': it.expiresAt,
    'project_id': it.projectId,
    'worker': it.worker,
    'room_id': it.roomId,
    'answered_locally': it.answeredLocally
  };
  return out;
}

// ---------- 网络 ----------

// 错误体 {detail: ...}（本地插件 errorResp 统一口径）→ 可读反馈
function errorDetailOf(resp: http.HttpResponse): string {
  try {
    const rec: Record<string, Object> = jsonOf(resp);
    return strOf(rec, 'detail', '');
  } catch (e) {
    return '';
  }
}

// ---------- 统一缓存 ----------
//
// 缓存 = 端点原始响应 JSON（snake_case raw，parseAttentionData 直接可消费）。
// 键 = attn::{acct}::{connLabel}::0（include_resolved 恒 0；attention 按当前登录身份
// 聚合，L1/L2/不同账号可见项不同 → 账号 + 连接双定址；本地 answered 记录也已按账号键化）。
// TTL 随写入时 deployed 态定档（meta.ttlMs 携带，新鲜判定按条目自带 TTL）：
//   已部署 30s（与插件聚合缓存同档）/ 未部署 120s（防旧 controller 轮询空转）。
// 只缓存成功；401/403（auth）= 致命不回退；其余失败（非 2xx / 网络异常）回退
// 同键最近成功快照 + cached=true（stale 旧值绝不回写缓存，不刷 TTL）。
const ATTN_TTL_MS: number = 30000;
const ATTN_NOT_DEPLOYED_TTL_MS: number = 120000;

function attentionCacheKeyOf(conn: AtConnection): string {
  // 账号 + 连接双定址：attention 按当前登录身份聚合（L1/L2/不同账号可见项不同），
  // 只按 connLabel 会把上一账号的待决事项缓存给下一账号（30s TTL）。
  // acct = 存储作用域（serverKey:mxid）：同 mxid 异 server 也不互通。
  const acct: string = storageAcctOf(conn);
  return atcKey(['attn', acct.length > 0 ? acct : 'anon', connLabel(conn), '0']);
}

function attentionTtlOf(rec: Record<string, Object>): number {
  return boolOf(rec, 'deployed', true) ? ATTN_TTL_MS : ATTN_NOT_DEPLOYED_TTL_MS;
}

// 统一缓存载荷 → AttentionData（非法 JSON / 非对象 → null）
function attentionOfPayload(data: string): AttentionData | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(data) as Object;
  } catch (e) {
    return null;
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  return rec === null ? null : parseAttentionData(rec);
}

// 取数失败 → 回退同键最近成功快照（stale）；无旧值 = 原样抛
async function attentionStaleFallback(ckey: string, err: Error): Promise<AttentionData> {
  const entry = await atcGet(ckey);
  if (entry !== null) {
    const data: AttentionData | null = attentionOfPayload(entry.data);
    if (data !== null) {
      data.cached = true; // stale 标记：最近成功快照复用（数据层标记，UI 不消费）
      return data;
    }
  }
  throw err;
}

// 拉取 attention（refresh = 绕过统一缓存，现网取数）
export async function fetchAttention(conn: AtConnection, refresh: boolean): Promise<AttentionData> {
  const ckey: string = attentionCacheKeyOf(conn);
  if (!refresh) {
    const entry = await atcGet(ckey);
    if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, entry.meta.ttlMs)) {
      const data: AttentionData | null = attentionOfPayload(entry.data);
      if (data !== null) {
        data.cached = true;
        atcCountHit();
        return data;
      }
    }
  }
  const path: string = `attention?include_resolved=0&refresh=${refresh ? 1 : 0}`;
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  } catch (e) {
    return await attentionStaleFallback(ckey, e as Error);
  }
  if (!okOf(resp)) {
    const detail: string = errorDetailOf(resp);
    const err: AtRequestError = new AtRequestError(`HTTP ${resp.responseCode} ${detail}`.trim());
    if (resp.responseCode === 401 || resp.responseCode === 403) {
      throw err; // auth = 致命，不回退
    }
    return await attentionStaleFallback(ckey, err as Error);
  }
  const rec: Record<string, Object> = jsonOf(resp);
  const acct: string = storageAcctOf(conn);
  void atcSet(ckey, JSON.stringify(rec), {
    ttlMs: attentionTtlOf(rec), acct: acct, cls: 'attn', list: 'items', newestFirst: true
  });
  return parseAttentionData(rec);
}

// 答回决策（人类身份发回任务房间）。成功 resolve；400/409/502 抛可读 AtRequestError。
export async function answerAttention(conn: AtConnection, item: AttentionItem, answer: string,
  text: string, basis: string): Promise<string> {
  const body: Record<string, Object> = {
    'room_id': item.roomId,
    'task_id': item.taskId,
    'kind': item.kind.length > 0 ? item.kind : 'other',
    'attempt': item.attempt,
    'answer': answer
  };
  if (text.length > 0) {
    body['text'] = text;
  }
  if (basis.length > 0) {
    body['basis'] = basis;
  }
  const resp: http.HttpResponse = await doAtRequest('attention/answer', http.RequestMethod.POST,
    JSON.stringify(body), conn);
  if (!okOf(resp)) {
    const detail: string = errorDetailOf(resp);
    throw new AtRequestError(`HTTP ${resp.responseCode} ${detail}`.trim());
  }
  const rec: Record<string, Object> = jsonOf(resp);
  return strOf(rec, 'event_id', '');
}
