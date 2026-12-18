/*
 * Worker 会话只读数据层（「给无头 QwenPaw Worker 补头」）——移植自 Web 插件
 * api/domains/worker.ts 的 worker chats 端点三件套（L248-305），全部走仓内
 * Controller 代理请求模式（doAtRequest → dispatchAtRequest，零新增后端端点、零第二套 http 栈）。
 *
 * 三个端点（Controller 平面，与 loops/status 同路径族）：
 *   GET /controller/api/v1/workers/{name}/chats                → 会话列表（裸 JSON 数组）
 *   GET /controller/api/v1/workers/{name}/chats/{id}           → 会话详情 {messages?, status?}
 *   GET /controller/api/v1/workers/{name}/chats/{id}/status    → 会话状态灯 {status}
 *
 * 404 语义（统一不可探测）：worker 不存在 / L2 房间边界之外 / Controller 版本未含
 * 会话端点，一律「无可见会话」占位——绝不渲染空列表，调用方不得由响应反推端点存在性。
 * /status 404 = 旧 runtime（QwenPaw < 2.2.1）→ 返回 ''（隐藏状态灯，不算错误）。
 * 详情 = agent 上下文（可能含压缩历史 / 未发送的工具调用输出），UI 侧须常驻提示。
 */

import { http } from '@kit.NetworkKit';
import { doAtRequest, okOf, jsonOf, AtRequestError, describeAtError } from './ConnectionService';
import { AtConnection } from './ConnectionStore';
import { strOf, boolOf, objOf, arrOf } from './JsonUtil';
import { t } from './I18n';
import { AT_CTRL } from './team/teamTypes';

// 会话列表条目（WorkerChatSpec wire snake_case → 本端 camelCase）
export interface WorkerChatSpec {
  id: string;
  name: string;
  sessionId: string;
  userId: string;
  channel: string;
  createdAt: string;
  updatedAt: string;
  pinned: boolean;
  archived: boolean;
  source: string;
  // 'idle' | 'running' | ''（列表内联状态；详情灯走 /status 端点）
  status: string;
}

export function emptyWorkerChatSpec(): WorkerChatSpec {
  const s: WorkerChatSpec = {
    id: '', name: '', sessionId: '', userId: '', channel: '',
    createdAt: '', updatedAt: '', pinned: false, archived: false, source: '', status: ''
  };
  return s;
}

// 单条会话消息（content = 原始 JSON 值：string | Object[] | null，解析在 WorkerChatsParse）
export interface WorkerChatMessage {
  id: string;
  type: string;
  role: string;
  // 原始 JSON 值：string | Object[] | null（ArkTS 无 unknown，null 表示 wire 缺字段）
  content: Object | null;
  status: string;
}

export function emptyWorkerChatMessage(): WorkerChatMessage {
  const m: WorkerChatMessage = { id: '', type: '', role: '', content: null, status: '' };
  return m;
}

// 会话详情（messages + 状态）
export interface WorkerChatDetail {
  messages: WorkerChatMessage[];
  status: string;
}

export function emptyWorkerChatDetail(): WorkerChatDetail {
  const d: WorkerChatDetail = { messages: [], status: '' };
  return d;
}

// wire → 模型
function specOf(rec: Record<string, Object>): WorkerChatSpec {
  const s: WorkerChatSpec = emptyWorkerChatSpec();
  s.id = strOf(rec, 'id', '');
  s.name = strOf(rec, 'name', '');
  s.sessionId = strOf(rec, 'session_id', '');
  s.userId = strOf(rec, 'user_id', '');
  s.channel = strOf(rec, 'channel', '');
  s.createdAt = strOf(rec, 'created_at', '');
  s.updatedAt = strOf(rec, 'updated_at', '');
  s.pinned = boolOf(rec, 'pinned', false);
  s.archived = boolOf(rec, 'archived', false);
  s.source = strOf(rec, 'source', '');
  s.status = strOf(rec, 'status', '');
  return s;
}

function messageOf(rec: Record<string, Object>): WorkerChatMessage {
  const m: WorkerChatMessage = emptyWorkerChatMessage();
  m.id = strOf(rec, 'id', '');
  m.type = strOf(rec, 'type', '');
  m.role = strOf(rec, 'role', '');
  const c: Object = rec['content'];
  m.content = c !== undefined ? c : null;
  m.status = strOf(rec, 'status', '');
  return m;
}

// /chats 返回**裸 JSON 数组**（AtLocalOps 同端点扫描已实证 Array.isArray 判定），
// jsonOf 的 Record 强转不适用 —— 独立解析（非数组 = 空列表）
function jsonArrOf(resp: http.HttpResponse): Object[] {
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    throw new AtRequestError(t($r('app.string.conn_err_non_json')));
  }
  try {
    const parsed: Object = JSON.parse(result) as Object;
    if (Array.isArray(parsed)) {
      return parsed as Object[];
    }
    return [];
  } catch (e) {
    throw new AtRequestError(t($r('app.string.conn_err_non_json')));
  }
}

// 列表加载的门控码（Web WorkerChats.load 分支语义收口）：
//   '' = 成功 / '404' = 无可见会话占位（端点缺失与越权同面，不可探测）/
//   'notoken' = 401|502 Controller 管理员 token 缺失或不可达 /
//   'denied' = 403 跨团队或 scope 不含该 Worker / 'err' = 其余（带 msg）
export interface WcGate {
  code: string;
  msg: string;
}

export function gateOf(e: Error): WcGate {
  if (e instanceof AtRequestError) {
    const m: string = e.message;
    if (m === 'HTTP 404') {
      const g: WcGate = { code: '404', msg: '' };
      return g;
    }
    if (m === 'HTTP 401' || m === 'HTTP 502') {
      const g: WcGate = { code: 'notoken', msg: '' };
      return g;
    }
    if (m === 'HTTP 403') {
      const g: WcGate = { code: 'denied', msg: t($r('app.string.at_chats_denied')) };
      return g;
    }
  }
  const g: WcGate = { code: 'err', msg: describeAtError('', e) };
  return g;
}

// GET /workers/{name}/chats —— 会话列表（Active/Archived 全量，UI 侧分 tab）
export async function fetchWorkerChats(conn: AtConnection, workerName: string): Promise<WorkerChatSpec[]> {
  const resp: http.HttpResponse = await doAtRequest(
    `${AT_CTRL}/workers/${encodeURIComponent(workerName)}/chats`,
    http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const arr: Object[] = jsonArrOf(resp);
  const out: WorkerChatSpec[] = [];
  for (const item of arr) {
    const rec: Record<string, Object> | null = objOf(item);
    if (rec !== null) {
      out.push(specOf(rec));
    }
  }
  return out;
}

// GET /workers/{name}/chats/{id} —— 会话详情（agent 上下文，只读）
export async function fetchWorkerChat(conn: AtConnection, workerName: string, chatId: string): Promise<WorkerChatDetail> {
  const resp: http.HttpResponse = await doAtRequest(
    `${AT_CTRL}/workers/${encodeURIComponent(workerName)}/chats/${encodeURIComponent(chatId)}`,
    http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: WorkerChatDetail = emptyWorkerChatDetail();
  out.status = strOf(data, 'status', '');
  const arr: Object[] = arrOf(data, 'messages');
  for (const item of arr) {
    const rec: Record<string, Object> | null = objOf(item);
    if (rec !== null) {
      out.messages.push(messageOf(rec));
    }
  }
  return out;
}

// GET /workers/{name}/chats/{id}/status —— 会话状态灯（QwenPaw ≥2.2.1）
// 404 = 旧 runtime 无此端点 → ''（隐藏灯，版本兼容门控）；其余非 2xx 抛错由调用方判
export async function fetchWorkerChatStatus(conn: AtConnection, workerName: string, chatId: string): Promise<string> {
  const resp: http.HttpResponse = await doAtRequest(
    `${AT_CTRL}/workers/${encodeURIComponent(workerName)}/chats/${encodeURIComponent(chatId)}/status`,
    http.RequestMethod.GET, null, conn);
  if (resp.responseCode === 404) {
    return '';
  }
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  return strOf(data, 'status', '');
}
