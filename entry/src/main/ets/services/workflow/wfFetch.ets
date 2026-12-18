/*
 * 工作流域 · 请求通道与干预端点
 * controller 平面 GET/POST 通道、项目摘要/明细/历史/转换事件抓取、房间附件扫描、
 * 干预操作（pause/resume/complete/任务取消/replan）与 replan 载荷解析校验。
 */
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { doAtRequest, okOf } from '../ConnectionService';
import { AtConnection, connLabel } from '../ConnectionStore';
import { objOf, strOf, numOf, boolOf, arrOf, strArrOf } from '../JsonUtil';
import { getStorageAcct } from '../AtLive';
import { tf } from '../I18n';
import { atcKey, atcGet, atcSet, atcIsFresh, atcCountHit } from '../cache/cacheStore';
import { wfProjectsUpsert, wfProjectsLoad, wfEventsUpsert, WfEventCacheRow } from '../db/AtCacheStore';
import {
  ArtifactsFetchResult,
  ArtifactCache,
  ArtifactItem,
  ProjectTransitionEvent,
  ProjectSignalEvent,
  ProjectSignalSourceEvent,
  AtWfError,
  WfEventPage,
  WfSignalPage,
  WorkflowEvent,
  ReplanTask,
  ReplanParse,
  TaskExecutionMeta,
  WF_CACHE_TTL
} from './wfTypes';
import { isoToMs } from './wfBoard';
import { buildWorkflowEvent, taskExecutionOf } from './wfParse';
import { projectKeyOf, ownerTeamIdOf } from './wfKeys';

const WF_LOG_DOMAIN: number = 0xFF00;
const WF_LOG_TAG: string = 'atWorkflow';
// ==================== 请求通道 ====================

function errorDetailOf(resp: http.HttpResponse): string {
  try {
    const result: Object = resp.result;
    if (typeof result !== 'string') {
      return '';
    }
    const parsed: Object = JSON.parse(result as string);
    const rec: Record<string, Object> | null = objOf(parsed);
    if (rec === null) {
      return '';
    }
    return strOf(rec, 'detail', '') !== '' ? strOf(rec, 'detail', '')
      : (strOf(rec, 'error', '') !== '' ? strOf(rec, 'error', '') : strOf(rec, 'message', ''));
  } catch (e) {
    return '';
  }
}

async function wfGetRaw(conn: AtConnection, path: string): Promise<Object> {
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtWfError(resp.responseCode, errorDetailOf(resp));
  }
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    throw new AtWfError(resp.responseCode, 'non-json');
  }
  // 非 JSON 响应就地归一（不裸抛 SyntaxError 依赖调用方自觉）
  try {
    return JSON.parse(result as string);
  } catch (e) {
    throw new AtWfError(resp.responseCode, 'non-json');
  }
}

async function wfGetObject(conn: AtConnection, path: string): Promise<Record<string, Object>> {
  const raw: Object = await wfGetRaw(conn, path);
  const rec: Record<string, Object> | null = objOf(raw);
  if (rec === null) {
    throw new AtWfError(200, 'non-object');
  }
  return rec;
}

async function wfPost(conn: AtConnection, path: string, body: string): Promise<Record<string, Object>> {
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.POST, body, conn);
  if (!okOf(resp)) {
    throw new AtWfError(resp.responseCode, errorDetailOf(resp));
  }
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    throw new AtWfError(resp.responseCode, 'non-json');
  }
  const rec: Record<string, Object> | null = objOf(JSON.parse(result as string));
  if (rec === null) {
    throw new AtWfError(resp.responseCode, 'non-object');
  }
  return rec;
}

// ==================== 端点 ====================

/** 聚合端点（一次拿全 projects + workflows）；force → ?refresh=1 触发后台补扫 */
export async function fetchProjectsWorkflow(conn: AtConnection, force: boolean): Promise<Record<string, Object>> {
  return wfGetObject(conn, `/projects-workflow${force ? '?refresh=1' : ''}`);
}

/**
 * 正源项目列表（信封 {projects,total} 或裸数组）。
 * 去重键 = project_uid || project_id，
 * 同键跨目录重复注册时优先带 team 键（owner_team_id || team_id）的记录。
 */
export async function fetchProjectSummaries(conn: AtConnection, force: boolean): Promise<Record<string, Object>[]> {
  const raw: Object = await wfGetRaw(
    conn, `/controller/api/v1/projects${force ? '?force=true' : ''}`);
  const list: Object[] = Array.isArray(raw) ? raw as Object[] : arrOf(objOf(raw) ?? {}, 'projects');
  const byId: Map<string, Record<string, Object>> = new Map();
  for (const item of list) {
    const p: Record<string, Object> | null = objOf(item);
    if (p === null) {
      continue;
    }
    const pid: string = projectKeyOf(p);
    if (pid.length === 0) {
      continue;
    }
    const cur: Record<string, Object> | undefined = byId.get(pid);
    if (cur === undefined) {
      byId.set(pid, p);
      continue;
    }
    // 同 id 跨目录重复注册 → 留带 team 键的（?team= 寻址有效键）
    if (ownerTeamIdOf(cur).length === 0 && ownerTeamIdOf(p).length > 0) {
      byId.set(pid, p);
    }
  }
  const out: Record<string, Object>[] = [];
  byId.forEach((v: Record<string, Object>): void => {
    out.push(v);
  });
  // 数据持久化：全量项目列表落 RDB（冷启动本地首帧渲染源）；写路径 fire-and-forget，acct 空跳过
  const acct: string = getStorageAcct();
  if (acct.length > 0) {
    void wfProjectsUpsert(acct, out);
  }
  return out;
}

/** 本地项目列表（RDB 读取透传 + 日志）——产物页冷启动首帧本地渲染用；网络返回后权威覆盖 */
export async function loadProjectsLocal(acct: string): Promise<Record<string, Object>[]> {
  if (acct.length === 0) {
    return [];
  }
  try {
    const rows: Record<string, Object>[] = await wfProjectsLoad(acct);
    hilog.info(WF_LOG_DOMAIN, WF_LOG_TAG, 'loadProjectsLocal acct=%{public}s rows=%{public}d', acct, rows.length);
    return rows;
  } catch (e) {
    hilog.error(WF_LOG_DOMAIN, WF_LOG_TAG, 'loadProjectsLocal failed: %{public}s', String(e));
    return [];
  }
}

/** 单项目 workflow 明细（?includeTasks=true；team 参数防跨团队重名 409） */
export async function fetchProjectWorkflowDetail(conn: AtConnection, projectId: string,
  teamId: string): Promise<Record<string, Object>> {
  const teamQ: string = teamId.length > 0 ? `&team=${encodeURIComponent(teamId)}` : '';
  return wfGetObject(
    conn,
    `/controller/api/v1/projects/${encodeURIComponent(projectId)}/workflow?includeTasks=true${teamQ}`);
}

/**
 * 任务恢复状态（只读）：GET /controller/api/v1/tasks/{taskId}/meta 原文里的 execution 块。
 *
 * 契约（AgentTeams @ v1.2.9+）：
 * - 路由：internal/server/http.go:821 `GET /api/v1/tasks/{id}/meta`（RequireAuthz
 *   ActionGet + "task-meta"；L2 Human 放行、handler 内按 team 过滤，跨团队/不存在
 *   一律 404 隐藏）；
 * - handler：internal/server/task_meta_commit.go:313 GetTaskMeta —— task meta.json
 *   原文直出（ETag + X-Workflow-Source）；meta cutover 开时直出 service row 原文；
 * - execution 块：internal/server/task_recovery.go:34 taskExecution（worker 的
 *   claim/checkpoint/release 写版本化 task meta，写侧要求 worker/team-leader 身份；
 *   #1651 恢复围栏）——App 只读，恢复由平台 worker 认领驱动，本函数无 resume 写动作；
 * - 同 id 跨多团队：resolveTaskMetaCommitKey:166 返回 409 ambiguous_task，需 ?team=；
 * - 老控制器（1.2.8 前无该路由）/ TaskMeta 未落盘 → 404/405。
 *
 * 返回 null 的三种语义（调用方整段隐藏，不得造假「已恢复」）：
 * 无 execution 块 / execution 形状不符（严格守卫见 wfParse.taskExecutionOf）/ 404·405。
 * 403 等真错误原样抛 AtWfError，由 UI 诚实透出（带 HTTP 状态）。
 */
export async function fetchTaskExecution(conn: AtConnection, taskId: string,
  teamId: string): Promise<TaskExecutionMeta | null> {
  const tid: string = taskId.trim();
  if (tid.length === 0) {
    return null;
  }
  const teamQ: string = teamId.trim().length > 0 ? `?team=${encodeURIComponent(teamId.trim())}` : '';
  try {
    const meta: Record<string, Object> = await wfGetObject(conn,
      `/controller/api/v1/tasks/${encodeURIComponent(tid)}/meta${teamQ}`);
    return taskExecutionOf(meta);
  } catch (e) {
    const he: AtWfError | null = e instanceof AtWfError ? e as AtWfError : null;
    if (he !== null && (he.status === 404 || he.status === 405)) {
      return null; // 老控制器无该端点 / 任务 meta 未落盘 → 整段隐藏（不是错误）
    }
    throw e instanceof Error ? e : new Error(String(e));
  }
}

/**
 * 单项目事件按需拉取。
 *
 * 批量取数（loadWorkflowProjectsLegacy）里任一项目明细失败/为空时，该项目的
 * event 就不会出现在批量结果里，详情页只能显示「暂无拓扑数据」——用户退出再进入
 * 恰好赶上下一轮批量成功才恢复（典型的假空态）。详情页应能自取这一条：
 * 用同一份 projects 摘要（含 team_id）+ 单项目 workflow 接口重新构建 event。
 */
export async function fetchWorkflowEventForProject(conn: AtConnection,
  projectId: string, force: boolean = false): Promise<WorkflowEvent | null> {
  if (projectId.length === 0) {
    return null;
  }
  // 单项目事件同样走统一缓存（所有联网数据必须缓存：新鲜命中零网络，失败回退旧值）
  const acct: string = getStorageAcct();
  const ckey: string = acct.length > 0
    ? atcKey(['wf', 'one', acct, connLabel(conn), projectId]) : '';
  if (!force && ckey.length > 0) {
    const entry = await atcGet(ckey);
    if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, WF_CACHE_TTL)) {
      const cached: WorkflowEvent | null = wfEventOfPayload(entry.data);
      if (cached !== null) {
        atcCountHit();
        return cached;
      }
    }
  }
  const summaries: Record<string, Object>[] = await fetchProjectSummaries(conn, true);
  let hit: Record<string, Object> | null = null;
  for (const p of summaries) {
    if (projectKeyOf(p) === projectId) {
      hit = p;
      break;
    }
  }
  if (hit === null) {
    return null;
  }
  const wf: Record<string, Object> = await fetchProjectWorkflowDetail(
    conn, projectId, ownerTeamIdOf(hit));
  const ev: WorkflowEvent | null = buildWorkflowEvent(hit, wf);
  if (ev === null) {
    return null;
  }
  if (ckey.length > 0 && ev.nodes.length > 0) {
    // 只缓存有节点的结果：零节点的瞬时结果入缓存会把假空态钉住
    void atcSet(ckey, JSON.stringify(ev),
      { ttlMs: WF_CACHE_TTL, acct: acct, cls: 'wf', list: 'events' });
  }
  return ev;
}

// 单项目事件缓存反序列化（WorkflowEvent 为无方法纯数据类，JSON 按形消费安全，同 wfResultOfPayload 口径）
function wfEventOfPayload(data: string): WorkflowEvent | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(data);
  } catch (e) {
    return null;
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  if (rec === null) {
    return null;
  }
  const nodes: Object = rec['nodes'];
  if (!Array.isArray(nodes) || nodes.length === 0) {
    return null;
  }
  return parsed as WorkflowEvent;
}

/** 项目历史快照列表（timestamp 为 unixNano 字符串） */
export async function fetchProjectHistory(conn: AtConnection, projectId: string,
  teamId: string): Promise<Record<string, Object> | null> {
  const teamQ: string = teamId.length > 0 ? `?team=${encodeURIComponent(teamId)}` : '';
  try {
    return await wfGetObject(
      conn, `/controller/api/v1/projects/${encodeURIComponent(projectId)}/history${teamQ}`);
  } catch (e) {
    const he: AtWfError | null = e instanceof AtWfError ? e as AtWfError : null;
    if (he !== null && he.status === 404) {
      return null;
    }
    throw e instanceof Error ? e : new Error(String(e));
  }
}

/** 单快照明细（原始 meta） */
export async function fetchProjectHistorySnapshot(conn: AtConnection, projectId: string,
  timestampNano: string, teamId: string): Promise<Record<string, Object> | null> {
  const teamQ: string = teamId.length > 0 ? `?team=${encodeURIComponent(teamId)}` : '';
  try {
    return await wfGetObject(conn,
      `/controller/api/v1/projects/${encodeURIComponent(projectId)}/history/${encodeURIComponent(timestampNano)}${teamQ}`);
  } catch (e) {
    const he: AtWfError | null = e instanceof AtWfError ? e as AtWfError : null;
    if (he !== null && he.status === 404) {
      return null;
    }
    throw e instanceof Error ? e : new Error(String(e));
  }
}

// ── 工作流面：事件分页统一缓存 ─────────────────────────────
// 键 = wfev:{acct}:{projectId}:{cursor}（'' = 'latest'）；页序旧→新（最新在尾）。
// TTL 内新鲜命中 = 零网络；瞬时失败（网络/5xx）回退同锚旧页 + stale=true；
// 404（未部署）/ 401/403（auth）= 致命不回退。消费端 mergeWfEvents 按
// ts|taskId|from|to|action|seq 签名去重，旧页叠本地行之上不产生重复行。
function wfevPagePayloadOf(page: WfEventPage): string {
  const rec: Record<string, Object> = {};
  rec['events'] = page.events;
  rec['nextCursor'] = page.nextCursor;
  rec['cursorExpired'] = page.cursorExpired;
  return JSON.stringify(rec);
}

function wfevPageOfPayload(data: string): WfEventPage | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(data);
  } catch (e) {
    return null;
  }
  const rec = objOf(parsed);
  if (rec === null) {
    return null;
  }
  const rawEvents: Object = rec['events'];
  if (!Array.isArray(rawEvents)) {
    return null;
  }
  const page: WfEventPage = new WfEventPage();
  page.events = rawEvents as ProjectTransitionEvent[];
  page.nextCursor = strOf(rec, 'nextCursor', '');
  page.cursorExpired = boolOf(rec, 'cursorExpired', false);
  return page;
}

/** 任务状态转换事件流（游标分页；null = 端点 404 未部署，UI 诚实占位） */
export async function fetchProjectTransitionEvents(conn: AtConnection, projectId: string, teamId: string,
  limit: number, cursor: string): Promise<WfEventPage | null> {
  // acct 空不写统一缓存（防登出清不掉；进程内行为不变）
  const acct: string = getStorageAcct();
  const ckey: string =
    acct.length > 0 ? atcKey(['wfev', acct, projectId, cursor.length > 0 ? cursor : 'latest']) : '';
  // ① 新鲜缓存命中 → 零网络（TTL 内同锚重入，如 20s 轮询打同尾页）
  if (ckey.length > 0) {
    const entry = await atcGet(ckey);
    if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, WF_CACHE_TTL)) {
      const cached = wfevPageOfPayload(entry.data);
      if (cached !== null) {
        cached.stale = false;
        atcCountHit();
        return cached;
      }
    }
  }
  const params: string[] = [];
  if (teamId.length > 0) {
    params.push(`team=${encodeURIComponent(teamId)}`);
  }
  params.push(`limit=${limit}`);
  if (cursor.length > 0) {
    params.push(`cursor=${encodeURIComponent(cursor)}`);
  }
  try {
    const raw: Object = await wfGetRaw(
      conn,
      `/controller/api/v1/projects/${encodeURIComponent(projectId)}/events?${params.join('&')}`);
    const rec: Record<string, Object> | null = objOf(raw);
    if (rec === null) {
      throw new AtWfError(200, 'non-object');
    }
    const page: WfEventPage = new WfEventPage();
    page.nextCursor = strOf(rec, 'next_cursor', '');
    page.cursorExpired = boolOf(rec, 'cursor_expired', false);
    const list: Object[] = arrOf(rec, 'events');
    const rows: WfEventCacheRow[] = [];
    for (const item of list) {
      const r: Record<string, Object> | null = objOf(item);
      if (r === null) {
        continue;
      }
      const ev: ProjectTransitionEvent = new ProjectTransitionEvent();
      ev.ts = strOf(r, 'ts', '');
      ev.taskId = strOf(r, 'task_id', '');
      ev.from = strOf(r, 'from', '');
      ev.to = strOf(r, 'to', '');
      ev.actor = strOf(r, 'actor', '');
      ev.action = strOf(r, 'action', '');
      ev.note = strOf(r, 'note', '');
      ev.seq = numOf(r, 'seq', 0);
      page.events.push(ev);
      // 数据持久化：controller 未下发稳定 event id，用转换身份字段合成复合键
      //（seq/taskId/from/to/ts）作 eventId；raw 存原始记录供消费端反序列化保全字段
      const row: WfEventCacheRow = {
        eventId: `${ev.seq}:${ev.taskId}:${ev.from}:${ev.to}:${ev.ts}`,
        ts: isoToMs(ev.ts),
        cursor: page.nextCursor,
        raw: JSON.stringify(r)
      };
      rows.push(row);
    }
    // 本页事件落 RDB（详情页冷启动本地首帧源）；每行 cursor = 本页 nextCursor；写路径 fire-and-forget
    if (acct.length > 0 && rows.length > 0) {
      void wfEventsUpsert(acct, projectId, rows);
    }
    // 成功页写统一缓存（只缓存成功）：cap 200 = 页大小，页序最新在尾
    if (ckey.length > 0) {
      void atcSet(ckey, wfevPagePayloadOf(page),
        { ttlMs: WF_CACHE_TTL, acct: acct, cls: 'wfev', list: 'events', newestFirst: false });
    }
    return page;
  } catch (e) {
    const he: AtWfError | null = e instanceof AtWfError ? e as AtWfError : null;
    if (he !== null && he.status === 404) {
      return null; // 端点未部署 = 致命，UI 诚实占位（有本地首帧则保留），不回退
    }
    if (he !== null && (he.status === 401 || he.status === 403)) {
      throw e instanceof Error ? e : new Error(String(e)); // auth = 致命，不回退
    }
    // 瞬时失败（网络/5xx）→ 回退同锚旧页 + stale 标记；无旧页 → 重抛给 UI 报错
    if (ckey.length > 0) {
      const entry = await atcGet(ckey);
      if (entry !== null) {
        const cached = wfevPageOfPayload(entry.data);
        if (cached !== null) {
          cached.stale = true;
          return cached;
        }
      }
    }
    throw e instanceof Error ? e : new Error(String(e));
  }
}

/** 信号事件流（#1405 SIG-* 契约；待补的 Controller 只读端点，只写不读期 404）
 * 与插件同口径：数据面小、不做缓存层（无 atc、无 RDB）；null = 端点 404 未部署，UI 诚实占位。 */
export async function fetchProjectSignalEvents(conn: AtConnection, projectId: string, teamId: string,
  limit: number, cursor: string): Promise<WfSignalPage | null> {
  const params: string[] = [];
  if (teamId.length > 0) {
    params.push(`team=${encodeURIComponent(teamId)}`);
  }
  params.push(`limit=${limit}`);
  if (cursor.length > 0) {
    params.push(`cursor=${encodeURIComponent(cursor)}`);
  }
  try {
    const raw: Object = await wfGetRaw(
      conn,
      `/controller/api/v1/projects/${encodeURIComponent(projectId)}/signal-events?${params.join('&')}`);
    const rec: Record<string, Object> | null = objOf(raw);
    if (rec === null) {
      throw new AtWfError(200, 'non-object');
    }
    const page: WfSignalPage = new WfSignalPage();
    page.nextCursor = strOf(rec, 'next_cursor', '');
    page.cursorExpired = boolOf(rec, 'cursor_expired', false);
    const list: Object[] = arrOf(rec, 'events');
    for (const item of list) {
      const r: Record<string, Object> | null = objOf(item);
      if (r === null) {
        continue;
      }
      const ev: ProjectSignalEvent = new ProjectSignalEvent();
      ev.eventId = strOf(r, 'event_id', '');
      ev.taskId = strOf(r, 'task_id', '');
      ev.loopId = strOf(r, 'loop_id', '');
      ev.eventType = strOf(r, 'event_type', '');
      ev.isSignal = boolOf(r, 'is_signal', false);
      ev.ref = strOf(r, 'ref', '');
      ev.fingerprint = strOf(r, 'fingerprint', '');
      // 契约 number|null → -1 哨兵（UI 不显示 #iteration）
      ev.iterationIndex = numOf(r, 'iteration_index', -1);
      ev.occurredAt = strOf(r, 'occurred_at', '');
      const se: Record<string, Object> | null = objOf(r['source_event']);
      if (se !== null) {
        const src: ProjectSignalSourceEvent = new ProjectSignalSourceEvent();
        src.origin = strOf(se, 'origin', '');
        src.requestId = strOf(se, 'request_id', '');
        ev.sourceEvent = src;
      }
      const payload: Record<string, Object> | null = objOf(r['payload']);
      if (payload !== null) {
        ev.payload = payload;
      }
      page.events.push(ev);
    }
    return page;
  } catch (e) {
    const he: AtWfError | null = e instanceof AtWfError ? e as AtWfError : null;
    if (he !== null && he.status === 404) {
      return null; // 端点未部署 = 诚实降级（#1405 只写不读，读端点待补），UI 占位
    }
    throw e instanceof Error ? e : new Error(String(e)); // auth/网络/5xx 重抛，UI 静默吞（信号面独立）
  }
}

/** 房间附件扫描（产物页 fallback）；30s 进程内缓存 */
export async function fetchArtifacts(conn: AtConnection, force: boolean = false): Promise<ArtifactsFetchResult> {
  if (!force && artifactsCache !== null && Date.now() - artifactsCache.at < WF_CACHE_TTL) {
    return artifactsCache.result;
  }
  if (!force && artifactsInFlight !== null) {
    return artifactsInFlight;
  }
  const p: Promise<ArtifactsFetchResult> = doFetchArtifacts(conn, force);
  if (!force) {
    artifactsInFlight = p;
  }
  return p;
}

async function doFetchArtifacts(conn: AtConnection, force: boolean): Promise<ArtifactsFetchResult> {
  const gen: number = artifactsGen;
  try {
    const rec: Record<string, Object> = await wfGetObject(
      conn, `/artifacts${force ? '?force=true' : ''}`);
    const res: ArtifactsFetchResult = new ArtifactsFetchResult();
    const list: Object[] = arrOf(rec, 'items');
    for (const item of list) {
      const r: Record<string, Object> | null = objOf(item);
      if (r === null) {
        continue;
      }
      const a: ArtifactItem = new ArtifactItem();
      a.eventId = strOf(r, 'event_id', '');
      a.roomId = strOf(r, 'room_id', '');
      a.roomName = strOf(r, 'room_name', '');
      a.sender = strOf(r, 'sender', '');
      a.ts = numOf(r, 'ts', 0);
      a.msgtype = strOf(r, 'msgtype', '');
      a.url = strOf(r, 'url', '');
      a.filename = strOf(r, 'filename', '');
      a.body = strOf(r, 'body', '');
      a.mimetype = strOf(r, 'mimetype', '');
      a.size = numOf(r, 'size', 0);
      res.items.push(a);
    }
    // 扫描分诊信号（同 /workflow/events 口径）：全房负缓存/主机熔断时端点回 200 + 空 items + scanFailed——
    // 全量扫描失败按取数失败抛出，不得当「真空」空态
    res.scanFailed = boolOf(rec, 'scanFailed', false);
    res.failedRooms = numOf(rec, 'failedRooms', 0);
    res.totalRooms = numOf(rec, 'totalRooms', 0);
    if (res.scanFailed && res.items.length === 0) {
      throw new AtWfError(502, tf($r('app.string.at_art_scan_fail'), res.failedRooms, res.totalRooms));
    }
    const c: ArtifactCache = new ArtifactCache();
    c.at = Date.now();
    c.result = res;
    if (gen === artifactsGen) {
      artifactsCache = c;
    }
    return res;
  } finally {
    // 拨号返回即清槽（与 wfInFlight 同惯用法）：成功由 30s 缓存接管，失败下轮调用重拨
    if (gen === artifactsGen && artifactsInFlight !== null) {
      artifactsInFlight = null;
    }
  }
}

let artifactsCache: ArtifactCache | null = null;
// 在飞槽（与 wfInFlight 同惯用法）：TTL 未命中期的并发调用共享一次拨号
let artifactsInFlight: Promise<ArtifactsFetchResult> | null = null;
// 账号/连接代际号：clearArtifactsCache 递增；旧代际在途结果不得回写缓存
let artifactsGen: number = 0;

// 产物下载 URL 路径（query path 透传；经 urlOf 拼完整 URL 后下载须带 Bearer）
export function artifactApiPath(projectId: string, taskId: string, path: string): string {
  return `/controller/api/v1/projects/${encodeURIComponent(projectId)}`
    + `/tasks/${encodeURIComponent(taskId)}/artifact?path=${encodeURIComponent(path)}`;
}

// ==================== 干预（controller 平面，均返回刷新后的 workflow） ====================

export async function pauseProject(conn: AtConnection, projectId: string,
  reason: string = ''): Promise<Record<string, Object>> {
  const payload: Record<string, Object> = { 'reason': reason };
  return wfPost(conn,
    `/controller/api/v1/projects/${encodeURIComponent(projectId)}/pause`,
    JSON.stringify(payload));
}

export async function resumeProject(conn: AtConnection, projectId: string): Promise<Record<string, Object>> {
  return wfPost(conn,
    `/controller/api/v1/projects/${encodeURIComponent(projectId)}/resume`,
    '{}');
}

export async function completeProject(conn: AtConnection, projectId: string): Promise<Record<string, Object>> {
  return wfPost(conn,
    `/controller/api/v1/projects/${encodeURIComponent(projectId)}/complete`,
    '{}');
}

// 取消任务端点（EOL 终态）：旧端点
// POST /api/v1/projects/{runId}/tasks/{taskId}/cancel 仅老控制器（v1.2.6，已 EOL）存在；
// 旧端点回退与连接作用域探测机制已移除，只发新路由
// POST /api/v1/tasks/{taskId}/cancel（wfPost 直发；403/409 等业务错误原样抛出，
// 不吞、不换路由重试）。
export async function cancelTask(conn: AtConnection, taskId: string,
  reason: string): Promise<Record<string, Object>> {
  const payload: Record<string, Object> = { 'reason': reason };
  const body: string = JSON.stringify(payload);
  const path: string = `/controller/api/v1/tasks/${encodeURIComponent(taskId)}/cancel`;
  return wfPost(conn, path, body);
}

export async function replanProject(conn: AtConnection, runId: string,
  tasks: ReplanTask[]): Promise<Record<string, Object>> {
  const arr: Object[] = [];
  for (const task of tasks) {
    const r: Record<string, Object> = {};
    r['taskId'] = task.taskId;
    if (task.title !== undefined) {
      r['title'] = task.title;
    }
    if (task.assignedTo !== undefined) {
      r['assignedTo'] = task.assignedTo;
    }
    if (task.dependsOn !== undefined) {
      r['dependsOn'] = task.dependsOn;
    }
    if (task.status !== undefined) {
      r['status'] = task.status;
    }
    arr.push(r);
  }
  const payload: Record<string, Object> = { 'tasks': arr };
  return wfPost(conn,
    `/controller/api/v1/projects/${encodeURIComponent(runId)}/replan`,
    JSON.stringify(payload));
}

/** replan 载荷解析校验（JSON 数组、每项非空 string taskId；失败给出种类 + 首个不合法项下标） */
export function parseReplanTasks(json: string): ReplanParse {
  const out: ReplanParse = new ReplanParse();
  let parsed: Object | null = null;
  let parseFailed: boolean = false;
  try {
    parsed = JSON.parse(json);
  } catch (e) {
    parseFailed = true;
  }
  if (parseFailed) {
    out.errKind = 'parse';
    return out;
  }
  if (!Array.isArray(parsed)) {
    out.errKind = 'notArray';
    return out;
  }
  const arr: Object[] = parsed as Object[];
  const tasks: ReplanTask[] = [];
  for (let i = 0; i < arr.length; i++) {
    const r: Record<string, Object> | null = objOf(arr[i]);
    if (r === null) {
      out.errKind = 'missingTaskId';
      out.errIndex = i;
      return out;
    }
    const tid: string = strOf(r, 'taskId', '');
    if (tid.length === 0) {
      out.errKind = 'missingTaskId';
      out.errIndex = i;
      return out;
    }
    const task: ReplanTask = { taskId: tid };
    const title: string = strOf(r, 'title', '');
    if (title.length > 0) {
      task.title = title;
    }
    const at: string = strOf(r, 'assignedTo', '');
    if (at.length > 0) {
      task.assignedTo = at;
    }
    const deps: string[] = strArrOf(r, 'dependsOn');
    if (deps.length > 0) {
      task.dependsOn = deps;
    }
    const st: string = strOf(r, 'status', '');
    if (st.length > 0) {
      task.status = st;
    }
    tasks.push(task);
  }
  out.ok = true;
  out.tasks = tasks;
  return out;
}

/** replan 种子载荷（Web replanSeedJson 同口径：nodes → 任务数组，仅带非空键——
 * taskId=节点 id（空 id 跳过）/ title=name / assignedTo=assignee 优先 subagent /
 * dependsOn；省略 status——服务端 normalizeReplanTasks 对既有 taskId 沿用旧值） */
export function replanSeedJson(ev: WorkflowEvent): string {
  const arr: Object[] = [];
  for (const n of ev.nodes) {
    const id: string = n.id.trim();
    if (id.length === 0) {
      continue;
    }
    const r: Record<string, Object> = {};
    r['taskId'] = id;
    if (n.name.trim().length > 0) {
      r['title'] = n.name;
    }
    const who: string = n.assignee.length > 0 ? n.assignee : n.subagent;
    if (who.length > 0) {
      r['assignedTo'] = who;
    }
    if (n.dependsOn.length > 0) {
      r['dependsOn'] = n.dependsOn;
    }
    arr.push(r);
  }
  return JSON.stringify(arr, null, 2);
}

/** 域内缓存清理钩子（供 wfCache.invalidateWorkflowCache 调用；非公共 API） */
export function clearArtifactsCache(): void {
  artifactsGen++;
  artifactsCache = null;
  artifactsInFlight = null;
}
