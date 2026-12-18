/*
 * Worker 会话态派生服务（parity #40，对齐插件 workerSessionState.ts）：
 *   roleByMxid（/controller/api/v1/workers + /managers → DM 角色 chips / 上下文用量 agent 识别）；
 *   byRoomId（Worker CR 的 phase/runtime → 房间头徽章）。
 * 数据源（30s 双拉，各自 catch 保旧值；以有效 Controller 认证为门，403 记一次 unsupported）：
 *   /controller/api/v1/workers → 心跳/角色/phase/runtime；
 *   /controller/api/v1/managers → Manager 角色。
 * 值门：派生态指纹未变 → 复用引用不广播（防 15s tick 击穿 @State 下游）。
 * 生命周期：EntryAbility 前后台 + HomePane 连接变更驱动；后台不拨号，回前台补拉。
 *
 * 清理：原 /teams/sync 的 worker 组字段无产出（本地 roomsPayload 只给 rooms / invites /
 * worker_tree，AtData 读取恒空）→ 由它派生的 byMxid / workerMxids / byRoomState / byName
 * 以及会话灯用的 /workers-status 轮询链路一并移除（清理前这些值实际恒空，UI 行为不变）；
 * WorkerSessionStates 字段保留供既有消费者安全读取。/workers 心跳与 /managers 拉取保留。
 */

import { emitter } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AtRequestError } from './ConnectionService';
import { AtPoller } from './AtPoller';
import { AtConnection } from './ConnectionStore';
import { fetchWorkers, fetchManagers, WorkerInfo, ManagerInfo } from './AtTeam';
import { ATWORKER_SESSION_EVENT } from './AppEvents';

const TICK_MS: number = 15 * 1000; // 老化 tick：15s 重派生（值未变不广播）
const POLL_MS: number = 30 * 1000; // 双拉周期（与本地层 30s 扫描 TTL 对齐）
const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atWorker';

// 房间头 Worker phase/runtime 徽章（Worker CR 字段；按 roomID 匹配注入 1:1 聊天头）
export class WorkerRoomBadge {
  phase: string = '';
  runtime: string = '';
}

// 会话态快照：byRoomId 房间头徽章 + roleByMxid DM 角色 chips / 上下文用量 agent 识别源。
// 清理后 byMxid / workerMxids / byRoomState / byName 无数据源 → 恒空；字段保留给既有
// 消费者（ChatPaneDerive / ChatRoomMsgRepo / TeamListPage 等）安全读取，避免大范围改签名。
export class WorkerSessionStates {
  byMxid: Record<string, string> = {};
  workerMxids: string[] = [];
  byRoomId: Record<string, WorkerRoomBadge> = {};
  byRoomState: Record<string, string> = {};
  roleByMxid: Record<string, string> = {};
  byName: Record<string, string> = {};
}

let conn: AtConnection | null = null;
let foreground: boolean = true;
let polling: boolean = false;
let workers: WorkerInfo[] = [];
let managers: ManagerInfo[] = [];
let states: WorkerSessionStates = new WorkerSessionStates();
let statesSig: string = '|';
let tickPoller: AtPoller | null = null;
let dataPoller: AtPoller | null = null;
// 身份优先后的功能门修正：不再以「有 controllerToken」为拉取前提（admin 的
// controllerToken 已被清空 → 原门让 workers/managers 永不拉取，roleByMxid 空 → 聊天
// 「上下文用量」入口识别不到 agent）。改为有效认证即可拉；403 属权限性不支持，记一次
// 日志后跳过（不持续退避告警），连接/身份变化时复位。
let workersDenied: boolean = false;
let managersDenied: boolean = false;
let workersLogged: boolean = false;
let managersLogged: boolean = false;

// 前后台门控（对齐 AtLive 生命周期：后台不拨号、回前台立即补拉）
export function wsSetForeground(fg: boolean): void {
  if (fg === foreground) {
    return;
  }
  foreground = fg;
  if (fg && conn !== null) {
    ensureStarted();
  } else {
    stopTimers();
  }
}

// 连接变更（新增/切换/断开）：清旧连接缓存；前台补拉后重派生
export function wsSetConnection(c: AtConnection | null): void {
  conn = c;
  workers = [];
  managers = [];
  workersDenied = false;
  managersDenied = false;
  workersLogged = false;
  managersLogged = false;
  // 换账号/换连接：旧账号的 worker/manager/会话态先整体作废并广播（防旧名/旧角色灯残留）
  resetStates();
  if (c === null) {
    stopTimers();
    return;
  }
  if (foreground) {
    stopTimers();
    ensureStarted();
  }
}

// AtLive 实时层房间落定（typing/lastSender 增量）→ 立即重派生（纯内存，不拨号）
export function wsOnLiveChange(): void {
  if (foreground) {
    derive();
  }
}

export function getStates(): WorkerSessionStates {
  return states;
}

function ensureStarted(): void {
  if (tickPoller !== null) {
    return;
  }
  tickPoller = new AtPoller(async (): Promise<boolean> => {
    derive(); // 纯内存老化 tick：永不失败
    return true;
  }, TICK_MS);
  tickPoller.start();
  dataPoller = new AtPoller((): Promise<boolean> => {
    return pollOnce();
  }, POLL_MS);
  dataPoller.start();
  void pollOnce();
  derive();
}

function stopTimers(): void {
  if (tickPoller !== null) {
    tickPoller.stop();
    tickPoller = null;
  }
  if (dataPoller !== null) {
    dataPoller.stop();
    dataPoller = null;
  }
}

// ==================== 双拉（30s 周期；两路各自 catch 保旧） ====================

// 返回值喂 AtPoller 退避：守卫跳过 true；任一路拉取失败 false（各自保旧）
async function pollOnce(): Promise<boolean> {
  if (conn === null || !foreground || polling) {
    return true;
  }
  polling = true;
  const c: AtConnection = conn;
  const jobs: Promise<boolean>[] = [];
  if (controllerAuthAvailable(c)) {
    if (!workersDenied) {
      jobs.push(pollHeartbeat(c));
    }
    if (!managersDenied) {
      jobs.push(pollManagers(c));
    }
  }
  const results: boolean[] = await Promise.all(jobs);
  polling = false;
  derive();
  let ok: boolean = true;
  for (const r of results) {
    if (!r) {
      ok = false;
    }
  }
  return ok;
}

// 有效 Controller 认证判定（身份优先）：Matrix 会话在场，或 identity 已知非
// unauthorized（ok/legacy/denied；此时 dialController 走 controllerTokenPlan），或仍有
// 管理员 token 回退。空 = 未登录/无凭据 → 不拨号（保旧）。
function controllerAuthAvailable(c: AtConnection): boolean {
  if (c.matrix.accessToken.trim().length > 0) {
    return true;
  }
  const st: string = c.identity.state;
  if (st === 'ok' || st === 'legacy' || st === 'denied') {
    return true;
  }
  const ctl: string = c.controllerToken.trim();
  return ctl.length > 0 && ctl !== '***';
}

// 权限性拒绝（HTTP 403）：不是瞬时失败，不算退避失败；记一次 unsupported 后跳过
function isForbidden(e: Error): boolean {
  return e instanceof AtRequestError && (e as AtRequestError).message.indexOf('HTTP 403') >= 0;
}

// /controller/api/v1/workers（心跳字段 agentStatus/runningTaskCount/lastFinishAt）
async function pollHeartbeat(c: AtConnection): Promise<boolean> {
  try {
    const next: WorkerInfo[] = await fetchWorkers(c);
    workers = next;
    if (!workersLogged) {
      workersLogged = true;
      hilog.info(LOG_DOMAIN, LOG_TAG, 'workers ok count=%{public}d (heartbeat/role source)', workers.length);
    }
    return true;
  } catch (e) {
    const err: Error = e as Error;
    if (isForbidden(err)) {
      if (!workersDenied) {
        workersDenied = true;
        hilog.info(LOG_DOMAIN, LOG_TAG,
          'workers HTTP 403（当前身份无权限）→ unsupported，跳过后续拉取并保留旧值');
      }
      return true; // 权限性不支持不计失败，避免 30s 轮询持续退避/告警
    }
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'workers 心跳拉取失败保旧: %{public}s', err.message);
    return false;
  }
}

// /controller/api/v1/managers（DM 角色 chips：Manager 桶；与 workers 同门控）
async function pollManagers(c: AtConnection): Promise<boolean> {
  try {
    const next: ManagerInfo[] = await fetchManagers(c);
    managers = next;
    if (!managersLogged) {
      managersLogged = true;
      hilog.info(LOG_DOMAIN, LOG_TAG, 'managers ok count=%{public}d (DM role chips)', managers.length);
    }
    return true;
  } catch (e) {
    const err: Error = e as Error;
    if (isForbidden(err)) {
      if (!managersDenied) {
        managersDenied = true;
        hilog.info(LOG_DOMAIN, LOG_TAG,
          'managers HTTP 403（当前身份无权限）→ unsupported，跳过后续拉取并保留旧值');
      }
      return true; // 权限性不支持不计失败
    }
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'managers 拉取失败保旧: %{public}s', err.message);
    return false;
  }
}

// ==================== 派生（纯内存；句级对齐插件 deriveWorkerSessionState） ====================

function derive(): void {
  if (conn === null) {
    return;
  }
  // 会话灯 byMxid / byName / byRoomState / workerMxids 的数据源（原 /teams/sync worker 组）
  // 无产出，清理后恒空；字段保留供既有消费者读取（与清理前实际行为一致）。
  const byMxid: Record<string, string> = {};
  const byRoomState: Record<string, string> = {};
  const byName: Record<string, string> = {};
  const mxids: string[] = [];
  // DM 角色映射（Web workerRoleByMxid：team_leader→Leader 余 Worker；managers→Manager；空=不出 chips）
  const roleByMxid: Record<string, string> = {};
  for (const w of workers) {
    if (w.matrixUserID.length > 0) {
      roleByMxid[w.matrixUserID] = w.role === 'team_leader' ? 'Leader' : 'Worker';
    }
  }
  for (const m of managers) {
    if (m.matrixUserID.length > 0) {
      roleByMxid[m.matrixUserID] = 'Manager';
    }
  }
  // 房间头徽章：Worker CR 的 phase+runtime（按 roomID 匹配）
  const byRoomId: Record<string, WorkerRoomBadge> = {};
  let roomSig: string = '';
  for (const w of workers) {
    if (w.roomID.length === 0) {
      continue;
    }
    const b: WorkerRoomBadge = new WorkerRoomBadge();
    b.phase = w.phase;
    b.runtime = w.runtime;
    byRoomId[w.roomID] = b;
    roomSig += `${w.roomID}:${w.phase}|${w.runtime};`;
  }
  const sig: string = sigOf(byMxid) + '|' + sigOf(byName) + '|' + mxids.join(',') + '|' + roomSig
    + '|' + sigOf(byRoomState) + '|' + sigOf(roleByMxid);
  if (sig === statesSig) {
    return; // 值未变 → 复用引用不广播（防 tick 击穿 @State 下游）
  }
  statesSig = sig;
  const next: WorkerSessionStates = new WorkerSessionStates();
  next.byMxid = byMxid;
  next.byName = byName;
  next.workerMxids = mxids;
  next.byRoomId = byRoomId;
  next.byRoomState = byRoomState;
  next.roleByMxid = roleByMxid;
  states = next;
  emitter.emit(ATWORKER_SESSION_EVENT);
}

function sigOf(rec: Record<string, string>): string {
  const keys: string[] = Object.keys(rec).sort();
  let out: string = '';
  for (const k of keys) {
    out += `${k}:${rec[k]};`;
  }
  return out;
}

function resetStates(): void {
  if (statesSig === '|') {
    return; // 已空（幂等）
  }
  const next: WorkerSessionStates = new WorkerSessionStates();
  states = next;
  statesSig = '|';
  emitter.emit(ATWORKER_SESSION_EVENT);
}
