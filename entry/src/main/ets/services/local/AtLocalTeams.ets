/*
 * 本地插件 · 团队聚合域（AtLocalTeams）
 *
 * 移植插件 teams_api.py 的 4 个端点 + router.py 的房间聚合缓存与解析：
 *   - GET /teams/sync[?force]        一次性 /sync 快照：房间 + 成员 + Worker 组 + 邀请 + 静音（60s 缓存）
 *   - GET /teams/structure[?force]   真实团队结构：Controller /api/v1/workers
 *                                    （admin token → matrix token 链 × ordered 地址 failover）按 team 分组；
 *                                    失败回退房间聚合树。成功 60s 正缓存 / 失败 5s 负缓存
 *   - GET /workflow/events[?force]   agentteams.workflow 结构化事件全房扫描
 *                                    （6 并发 + 增量探针 + 600s 全扫兜底）
 *   - GET /artifacts[?force]         跨房间产物聚合（m.file/m.image/长报告，5 页 ×100 深扫）
 *
 * 纯逻辑迁 services/local/teams/*，本文件保留
 *   - 状态宿主：rooms/workflow/artifacts/structure 四缓存 + dataGen 账号
 *     代际门 + workflow/artifacts single-flight 在途标记
 *   - 网络编排：snapshotSync/directRooms 直拨辅助 + dialWorkers failover +
 *     四端点处理 + 逐房扫描闭包（含主机级熔断与 console 分诊日志）
 * 域划分：
 *   - teams/teamsParse     类型 + _parse_sync_rooms 移植 + Worker 组构建 +
 *                          JSON 形状 + Controller workers team 分组纯核
 *   - teams/teamsScan      逐房扫描态/裁决/负缓存 + 并发扫描池 + 事件/产物
 *                          提取纯核
 * 消费方 import 路径零改动：import { ... } from '.../services/local/AtLocalTeams'。
 *
 * 与插件语义逐条对齐：
 *   - _parse_sync_rooms：无名房命名优先级 = m.direct 对方 → 其他成员前 3 个 →「（空房间）」；
 *     树节点只收 member_count>2 的房间
 *   - 逐房扫描态 {rid: {ts, entries}} + roomLastTs 探针：无推进 → 复用条目零拨号；
 *     600s 全扫兜底（watcher 停摆防静默陈旧）
 *   - rooms 缓存在三端点间共享：workflow/artifacts 回退分支回写 partial rooms_data（无 invites/muted）
 */

import { http } from '@kit.NetworkKit';
import { AtAddress, AtConnection } from '../ConnectionStore';
import { redactUrlForLog } from '../LogRedact';
import { recOf, arrVal, strVal, numVal } from '../JsonUtil';
import {
  AtResp,
  AtTransportError,
  DialResult,
  httpOnce,
  quote,
  baseUrlOf,
  headersForUrl,
  orderedAddresses,
  pickAddress,
  nonHole,
  markWorking,
  pinnedNote,
  shouldFailoverStatus,
  classifyError,
  errorResp,
  jsonOk
} from './AtLocalCore';
import { roomLastTs } from './SyncEngine';
import { t } from '../I18n';
import {
  ParsedRoom, ParsedSync, WorkerTeam,
  parseSyncRooms, roomToJson, workerTeamToJson, roomsPayload, structureTreeOf
} from './teams/teamsParse';
import {
  ScanState, ScanPlan, ScanExtractResult,
  scanFullDue, scanMarkFull, scanSet, scanMapOf,
  planRoomScan, markRoomScanFailed, gatherScan,
  teamsInvalidateScanState, workflowEventsOf, artifactItemsOf
} from './teams/teamsScan';

// ==================== 再导出（消费方 import 路径零改动；API 面与旧版逐符号一致） ====================

export {
  ScanState, ScanPlan,
  scanFullDue, scanMarkFull, scanGet, scanSet,
  planRoomScan, markRoomScanFailed
} from './teams/teamsScan';

// ---------- 类型（缓存宿主） ----------

interface RoomsCacheEntry {
  payload: Record<string, Object> | null; // 完整或 partial JSON（缓存命中直接返回）
  parsed: ParsedSync | null;              // 类型化房间列表（供扫描）
  ts: number;
}

interface DataCache {
  data: Record<string, Object> | null;
  ts: number;
  ttl: number;
}

// ---------- 模块级缓存（router.py 语义） ----------

const ROOMS_CACHE_TTL: number = 60000;
const STRUCTURE_NEGATIVE_TTL: number = 5000;

let roomsCache: RoomsCacheEntry = { payload: null, parsed: null, ts: 0 };
let workflowCache: DataCache = { data: null, ts: 0, ttl: ROOMS_CACHE_TTL };
let artifactsCache: DataCache = { data: null, ts: 0, ttl: ROOMS_CACHE_TTL };
let structureCache: DataCache = { data: null, ts: 0, ttl: ROOMS_CACHE_TTL };

// 账号/连接代际号：invalidateDataCaches 递增；旧代际在途扫描不得回写缓存/扫描态
let dataGen: number = 0;

// 账号切换 → 清空全部聚合数据缓存（登录 / 导入 / 身份变更时由配置域调用）
export function invalidateDataCaches(reason: string): void {
  dataGen++;
  roomsCache = { payload: null, parsed: null, ts: 0 };
  workflowCache = { data: null, ts: 0, ttl: ROOMS_CACHE_TTL };
  artifactsCache = { data: null, ts: 0, ttl: ROOMS_CACHE_TTL };
  structureCache = { data: null, ts: 0, ttl: ROOMS_CACHE_TTL };
  // 逐房扫描态 + 扫描游标同样账号级：旧账号的"已扫到 ts/entries"会抑制新账号扫描
  teamsInvalidateScanState();
  workflowScanInFlight = null;
  artifactsScanInFlight = null;
  console.info(`[AtLocalTeams] data caches invalidated (${reason})`);
}

// 60s 房间缓存的房间名表（{room_id: name}）——AtLocalLive 实时缓冲补全房间名
export function cachedRoomNames(): Record<string, string> {
  const out: Record<string, string> = {};
  if (roomsCache.payload === null) {
    return out;
  }
  const roomsV: Object | undefined = roomsCache.payload['rooms'];
  if (!Array.isArray(roomsV)) {
    return out;
  }
  for (const rV of roomsV as Object[]) {
    if (typeof rV !== 'object' || rV === null || Array.isArray(rV)) {
      continue;
    }
    const r: Record<string, Object> = rV as Record<string, Object>;
    const rid: Object | undefined = r['room_id'];
    const name: Object | undefined = r['name'];
    if (typeof rid === 'string') {
      out[rid] = typeof name === 'string' ? name : '';
    }
  }
  return out;
}

// ---------- Matrix 直拨辅助 ----------

// teams 域快照 filter（router._SYNC_FILTER：名字/成员态 + 1 条 timeline + typing，无 presence）
const TEAMS_SYNC_FILTER: string =
  '{"presence":{"types":[]},"account_data":{"types":["m.muted_room"]},' +
  '"room":{"state":{"types":["m.room.name","m.room.member"]},' +
  '"timeline":{"limit":1},"ephemeral":{"types":["m.typing"]}}}';

// matrix_client.sync：snapshot 同步（timeout=0 立即返回快照；filter 紧凑 JSON）
async function snapshotSync(hsUrl: string, conn: AtConnection, token: string,
  timeoutMs: number, filterJson: string): Promise<Record<string, Object>> {
  const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
  const authH: Record<string, string> = headersForUrl(hsUrl, conn);
  for (const k of Object.keys(authH)) {
    h[k] = authH[k];
  }
  const qs: string = `timeout=${timeoutMs}&filter=${quote(filterJson, '')}`;
  const resp: DialResult = await httpOnce({
    url: `${baseUrlOf(hsUrl)}/_matrix/client/v3/sync?${qs}`,
    method: http.RequestMethod.GET,
    body: null,
    rawBody: null,
    contentType: null,
    headers: h,
    // 插件 matrix_client.sync 标量超时 timeout_ms/1000+10 覆盖建连与读取
    connectMs: timeoutMs + 10000,
    readMs: timeoutMs + 10000,
    binary: false
  });
  if (resp.code >= 400) {
    throw new AtTransportError(0, `Matrix GET /sync -> ${resp.code}: ${resp.text.slice(0, 200)}`);
  }
  return JSON.parse(resp.text) as Record<string, Object>;
}

// matrix_client.direct_rooms：m.direct 账号数据 → {room_id: 对方 mxid}（倒排）。
// 新 DM 对方未 accept 邀请时房间名靠它取对方名（Element 同款命名源）。best-effort：失败返回 {}。
async function directRooms(hsUrl: string, conn: AtConnection, token: string,
  userId: string): Promise<Record<string, string>> {
  const out: Record<string, string> = {};
  try {
    const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const authH: Record<string, string> = headersForUrl(hsUrl, conn);
    for (const k of Object.keys(authH)) {
      h[k] = authH[k];
    }
    const resp: DialResult = await httpOnce({
      url: `${baseUrlOf(hsUrl)}/_matrix/client/v3/user/${quote(userId, '')}/account_data/m.direct`,
      method: http.RequestMethod.GET,
      body: null,
      rawBody: null,
      contentType: null,
      headers: h,
      connectMs: 20000,
      readMs: 20000,
      binary: false
    });
    if (resp.code !== 200) {
      return out;
    }
    const map: Record<string, Object> | null = recOf(JSON.parse(resp.text) as Object);
    if (map === null) {
      return out;
    }
    for (const peer of Object.keys(map)) {
      const roomsArr: Object[] | null = arrVal(map[peer]);
      if (roomsArr !== null && roomsArr.length > 0 && typeof roomsArr[0] === 'string') {
        out[roomsArr[0] as string] = peer;
      }
    }
  } catch (e) {
    // best-effort：查询失败忽略
  }
  return out;
}

// ---------- 端点 1：/teams/sync ----------

export async function handleTeamsSync(conn: AtConnection, force: boolean): Promise<AtResp> {
  const gen: number = dataGen;
  const now: number = Date.now();
  if (!force && roomsCache.payload !== null && now - roomsCache.ts < ROOMS_CACHE_TTL) {
    const hit: Record<string, Object> = {};
    for (const k of Object.keys(roomsCache.payload)) {
      hit[k] = roomsCache.payload[k];
    }
    hit['cached'] = true;
    hit['elapsed'] = 0;
    return jsonOk(hit);
  }
  const token: string = conn.matrix.accessToken.trim();
  const userId: string = conn.matrix.userId.trim();
  const hs: AtAddress | null = pickAddress(conn, 'matrix');
  if (hs === null) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  if (token.length === 0) {
    return errorResp(401, t($r('app.string.at_local_not_logged_in_settings')));
  }
  const started: number = Date.now();
  let syncResp: Record<string, Object>;
  try {
    syncResp = await snapshotSync(hs.url, conn, token, 0, TEAMS_SYNC_FILTER);
  } catch (e) {
    return errorResp(502, `${classifyError(e as Error)}${pinnedNote(conn, 'matrix')}`);
  }
  const dmPeers: Record<string, string> = await directRooms(hs.url, conn, token, userId);
  const parsed: ParsedSync = parseSyncRooms(syncResp, userId, dmPeers);
  const elapsed: number = Math.round((Date.now() - started) / 100) / 10;
  const payload: Record<string, Object> = roomsPayload(parsed, userId, elapsed);
  if (gen === dataGen) {
    roomsCache = { payload: payload, parsed: parsed, ts: now };
  }
  console.info(`[AtLocalTeams] teams/sync: ${parsed.rooms.length} rooms / ${parsed.workerTree.length} teams in ${elapsed}s`);
  return jsonOk(payload);
}

// ---------- 端点 2：/teams/structure ----------

// _dial_workers：ordered 地址 failover 拨 /api/v1/workers。
// 传输层错误 / 5xx → 下一地址；仅地址相关 4xx（401/403/408/429）换下一地址（留首个）；
// 确定性 4xx 立即返回（外层换 token）；<400 → 标记 working 返回。
async function dialWorkers(conn: AtConnection, ctlUrls: AtAddress[], token: string): Promise<DialResult | null> {
  let last5xx: DialResult | null = null;
  let first4xx: DialResult | null = null;
  for (const addr of ctlUrls) {
    let resp: DialResult | null = null;
    try {
      const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
      const authH: Record<string, string> = headersForUrl(addr.url, conn);
      for (const k of Object.keys(authH)) {
        h[k] = authH[k];
      }
      resp = await httpOnce({
        url: `${baseUrlOf(addr.url)}/api/v1/workers`,
        method: http.RequestMethod.GET,
        body: null,
        rawBody: null,
        contentType: null,
        headers: h,
        connectMs: 10000,
        readMs: 10000,
        binary: false
      });
    } catch (e) {
      console.warn(`[AtLocalTeams] workers API via ${redactUrlForLog(addr.url)} failed: ${classifyError(e as Error)}`);
      continue;
    }
    if (resp.code >= 400 && resp.code < 500) {
      if (!shouldFailoverStatus(resp.code)) {
        return resp;
      }
      if (first4xx === null) {
        first4xx = resp;
      }
      continue;
    }
    if (resp.code >= 500) {
      last5xx = resp;
      continue;
    }
    markWorking('controller', addr.url);
    return resp;
  }
  if (first4xx !== null) {
    return first4xx;
  }
  return last5xx;
}

export async function handleTeamsStructure(conn: AtConnection, force: boolean): Promise<AtResp> {
  const gen: number = dataGen;
  const now: number = Date.now();
  if (!force && structureCache.data !== null && now - structureCache.ts < structureCache.ttl) {
    const hit: Record<string, Object> = {};
    for (const k of Object.keys(structureCache.data)) {
      hit[k] = structureCache.data[k];
    }
    hit['cached'] = true;
    return jsonOk(hit);
  }
  const userId: string = conn.matrix.userId.trim();
  let tree: Record<string, Object>[] = [];
  let source: string = 'room-fallback';
  if (nonHole(conn.controllerUrls).length > 0) {
    // 认证链：admin token 优先 → matrix token（按 accessibleTeams 过滤上游已做）
    const tokens: string[] = [];
    const ctlToken: string = conn.controllerToken.trim();
    if (ctlToken.length > 0 && ctlToken !== '***') {
      tokens.push(ctlToken);
    }
    const matrixToken: string = conn.matrix.accessToken.trim();
    if (matrixToken.length > 0 && tokens.indexOf(matrixToken) < 0) {
      tokens.push(matrixToken);
    }
    const ctlUrls: AtAddress[] = orderedAddresses(conn, 'controller');
    for (const attemptToken of tokens) {
      const resp: DialResult | null = await dialWorkers(conn, ctlUrls, attemptToken);
      if (resp === null || resp.code !== 200) {
        if (resp !== null) {
          console.info(`[AtLocalTeams] structure: workers API ${resp.code} (auth chain next)`);
        }
        continue;
      }
      let parsedBody: Object | null = null;
      try {
        parsedBody = JSON.parse(resp.text) as Object;
      } catch (e) {
        parsedBody = null;
      }
      let workers: Object[] = [];
      if (Array.isArray(parsedBody)) {
        workers = parsedBody as Object[];
      } else {
        const payloadRec: Record<string, Object> | null = recOf(parsedBody === null ? undefined : parsedBody);
        const wArr: Object[] | null = payloadRec !== null ? arrVal(payloadRec['workers']) : null;
        if (wArr !== null) {
          workers = wArr;
        }
      }
      // team 分组 + role 映射 + 排序（纯核迁 teams/teamsParse.structureTreeOf）
      tree = structureTreeOf(workers, userId);
      source = 'controller-workers';
      break;
    }
  }
  if (tree.length === 0) {
    // 回退（无 token / workers API 失败）：自建 sync 构建房间聚合树——不走缓存
    // （挂载期与 teams/sync 竞态可能使缓存为空）。homeserver 走 ordered failover。
    const matrixToken: string = conn.matrix.accessToken.trim();
    const hsUrls: AtAddress[] = orderedAddresses(conn, 'matrix');
    if (hsUrls.length > 0 && matrixToken.length > 0) {
      for (const hs2 of hsUrls) {
        try {
          const syncResp: Record<string, Object> = await snapshotSync(hs2.url, conn, matrixToken, 0, TEAMS_SYNC_FILTER);
          markWorking('matrix', hs2.url);
          const parsed: ParsedSync = parseSyncRooms(syncResp, userId, null);
          const fallbackTree: Record<string, Object>[] = [];
          for (const t of parsed.workerTree) {
            fallbackTree.push(workerTeamToJson(t));
          }
          tree = fallbackTree;
          source = 'room-fallback';
          break;
        } catch (e) {
          console.warn(`[AtLocalTeams] structure fallback sync via ${redactUrlForLog(hs2.url)} failed: ${classifyError(e as Error)}`);
        }
      }
    }
  }
  const payload: Record<string, Object> = {
    'ok': true,
    'tree': tree,
    'source': source
  };
  // 成功（controller-workers 且非空树）60s 正缓存；降级/空树 5s 负缓存
  const structTtl: number = (source === 'controller-workers' && tree.length > 0)
    ? ROOMS_CACHE_TTL : STRUCTURE_NEGATIVE_TTL;
  if (gen === dataGen) {
    structureCache = { data: payload, ts: now, ttl: structTtl };
  }
  console.info(`[AtLocalTeams] structure: ${tree.length} teams via ${source} (cache ttl=${Math.round(structTtl / 1000)}s)`);
  return jsonOk(payload);
}

// ---------- 房间列表复用（workflow / artifacts 共用） ----------

// 新鲜 rooms 缓存直接取；否则 snapshot sync（无 dmPeers）+ 回写 partial rooms_data
// （插件口径：partial 无 invites/muted_rooms/elapsed——后续 teams/sync 命中即返回该形状）
async function ensureRoomList(conn: AtConnection, token: string, userId: string): Promise<ParsedRoom[] | AtResp> {
  const gen: number = dataGen;
  const now: number = Date.now();
  if (roomsCache.payload !== null && now - roomsCache.ts < ROOMS_CACHE_TTL && roomsCache.parsed !== null) {
    return roomsCache.parsed.rooms;
  }
  const hs: AtAddress | null = pickAddress(conn, 'matrix');
  if (hs === null) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  let syncResp: Record<string, Object>;
  try {
    syncResp = await snapshotSync(hs.url, conn, token, 0, TEAMS_SYNC_FILTER);
  } catch (e) {
    return errorResp(502, `${classifyError(e as Error)}${pinnedNote(conn, 'matrix')}`);
  }
  const parsed: ParsedSync = parseSyncRooms(syncResp, userId, null);
  const partial: Record<string, Object> = {
    'ok': true,
    'rooms': parsed.rooms.map((r: ParsedRoom): Object => roomToJson(r)),
    'user_id': userId,
    'worker_tree': parsed.workerTree.map((t: WorkerTeam): Object => workerTeamToJson(t))
  };
  if (gen === dataGen) {
    roomsCache = { payload: partial, parsed: parsed, ts: now };
  }
  return parsed.rooms;
}

// ---------- 端点 3：/workflow/events ----------

let workflowScanInFlight: Promise<AtResp> | null = null;

export async function handleWorkflowEvents(conn: AtConnection, force: boolean): Promise<AtResp> {
  const now: number = Date.now();
  if (!force && workflowCache.data !== null && now - workflowCache.ts < ROOMS_CACHE_TTL) {
    const hit: Record<string, Object> = {};
    for (const k of Object.keys(workflowCache.data)) {
      hit[k] = workflowCache.data[k];
    }
    hit['cached'] = true;
    return jsonOk(hit);
  }
  if (workflowScanInFlight !== null) {
    // single-flight：已有在途全量扫描，复用其结果（防 15s 轮询在长扫描期间叠加新扫描）
    return workflowScanInFlight;
  }
  const flight: Promise<AtResp> = runWorkflowScan(conn);
  workflowScanInFlight = flight;
  try {
    return await flight;
  } finally {
    if (workflowScanInFlight === flight) {
      workflowScanInFlight = null;
    }
  }
}

async function runWorkflowScan(conn: AtConnection): Promise<AtResp> {
  const gen: number = dataGen;
  const now: number = Date.now();
  const token: string = conn.matrix.accessToken.trim();
  const userId: string = conn.matrix.userId.trim();
  if (token.length === 0) {
    return errorResp(401, t($r('app.string.at_local_not_logged_in_settings')));
  }
  const roomsOutcome: ParsedRoom[] | AtResp = await ensureRoomList(conn, token, userId);
  if (!Array.isArray(roomsOutcome)) {
    return roomsOutcome;
  }
  const hs: AtAddress | null = pickAddress(conn, 'matrix');
  if (hs === null) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  // 全量扫描：任务流量在群房间，DM/小房间也有产物（长报告经 DM 交付），按成员数降序
  const roomsSorted: ParsedRoom[] = roomsOutcome.slice().sort((a: ParsedRoom, b: ParsedRoom): number =>
    b.memberCount - a.memberCount);
  const stAll: Record<string, ScanState> = scanMapOf('workflow');
  const full: boolean = scanFullDue('workflow');
  const hsUrl: string = hs.url;
  // 主机级熔断：探针房本轮传输层失败 → 主机不可达，其余房本轮跳过拨号
  //（76 次拨号 → 1 次探针；负缓存过期或周期全扫后自动恢复探测）
  let hostDown: boolean = false;
  const scanFn: (r: ParsedRoom) => Promise<Record<string, Object>[]> = async (roomEntry: ParsedRoom): Promise<Record<string, Object>[]> => {
    const rid: string = roomEntry.roomId;
    const plan: ScanPlan = planRoomScan('workflow', rid, full);
    if (plan.mode === 'reuse') {
      // 无推进 → 复用上次事件（零 /messages 拨号）
      return plan.entries as Record<string, Object>[];
    }
    if (plan.mode === 'negative') {
      return [];
    }
    if (hostDown) {
      // 探针房已判主机不可达：其余房视为同样不可达（落负缓存计入分诊，跳过拨号）
      markRoomScanFailed('workflow', rid);
      return [];
    }
    const encoded: string = quote(rid, '/._-~');
    const url: string = `${baseUrlOf(hsUrl)}/_matrix/client/v3/rooms/${encoded}/messages` +
      `?dir=b&limit=30&filter=${quote('{"types":["m.room.message"]}', '')}`;
    const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const authH: Record<string, string> = headersForUrl(hsUrl, conn);
    for (const k of Object.keys(authH)) {
      h[k] = authH[k];
    }
    let chunk: Object[] = [];
    let resp: DialResult;
    try {
      resp = await httpOnce({
        url: url,
        method: http.RequestMethod.GET,
        body: null,
        rawBody: null,
        contentType: null,
        headers: h,
        connectMs: 3000,
        readMs: 3000,
        binary: false
      });
    } catch (e) {
      // 传输层失败：负缓存 + 主机级熔断（其余房本轮跳过拨号）
      console.debug(`[AtLocalTeams] workflow scan failed ${rid}: ${classifyError(e as Error)}`);
      markRoomScanFailed('workflow', rid);
      hostDown = true;
      return [];
    }
    try {
      if (resp.code === 200) {
        const data: Record<string, Object> | null = recOf(JSON.parse(resp.text) as Object);
        const chunkArr: Object[] | null = data !== null ? arrVal(data['chunk']) : null;
        if (chunkArr !== null) {
          chunk = chunkArr;
        }
      }
    } catch (e) {
      // 200 但非 JSON：非主机不可达（不熔断不落负缓存），本轮仅跳过该房事件
      console.debug(`[AtLocalTeams] workflow scan parse failed ${rid}: ${classifyError(e as Error)}`);
      return [];
    }
    // 事件提取（纯核迁 teams/teamsScan.workflowEventsOf；含 m.replace 修订）
    const extracted: ScanExtractResult = workflowEventsOf(chunk, roomEntry);
    if (gen === dataGen) {
      scanSet('workflow', rid, { ts: Math.max(extracted.newest, roomLastTs(rid)), entries: extracted.entries });
    }
    return extracted.entries;
  };
  const scanned: Record<string, Object>[][] = await gatherScan(roomsSorted, scanFn);
  if (gen !== dataGen) {
    return errorResp(503, t($r('app.string.at_team_scan_stale')));
  }
  if (full) {
    scanMarkFull('workflow');
  }
  const flat: Record<string, Object>[] = [];
  for (const group of scanned) {
    for (const ev of group) {
      flat.push(ev);
    }
  }
  // 按 runId upsert：最新时间戳胜出（m.replace 修订）
  const byRun: Record<string, Record<string, Object>> = {};
  for (const ev of flat) {
    const runId: string = strVal(ev['runId'], '');
    const existing: Record<string, Object> | undefined = byRun[runId];
    if (existing === undefined || numVal(ev['ts'], 0) >= numVal(existing['ts'], 0)) {
      byRun[runId] = ev;
    }
  }
  const merged: Record<string, Object>[] = Object.keys(byRun).map((k: string): Object => byRun[k]) as Record<string, Object>[];
  merged.sort((a: Record<string, Object>, b: Record<string, Object>): number =>
    numVal(b['ts'], 0) - numVal(a['ts'], 0));
  // 扫描分诊：负缓存态（传输层失败）房间数——客户端据此区分「真空」与「扫描失败」
  let failedRooms: number = 0;
  for (const r of roomsSorted) {
    const st: ScanState | undefined = stAll[r.roomId];
    if (st !== undefined && st.failed === true) {
      failedRooms += 1;
    }
  }
  const payload: Record<string, Object> = {
    'ok': true,
    'events': merged.slice(0, 100),
    'elapsed': Math.round((Date.now() - now) / 100) / 10,
    'scanFailed': failedRooms > 0,
    'failedRooms': failedRooms,
    'totalRooms': roomsSorted.length
  };
  workflowCache = { data: payload, ts: now, ttl: ROOMS_CACHE_TTL };
  console.info(`[AtLocalTeams] workflow/events: ${merged.length} events from ${roomsSorted.length} rooms (${failedRooms} failed)`);
  return jsonOk(payload);
}

// ---------- 端点 4：/artifacts ----------

let artifactsScanInFlight: Promise<AtResp> | null = null;

export async function handleArtifacts(conn: AtConnection, force: boolean): Promise<AtResp> {
  const now: number = Date.now();
  if (!force && artifactsCache.data !== null && now - artifactsCache.ts < ROOMS_CACHE_TTL) {
    const hit: Record<string, Object> = {};
    for (const k of Object.keys(artifactsCache.data)) {
      hit[k] = artifactsCache.data[k];
    }
    hit['cached'] = true;
    return jsonOk(hit);
  }
  if (artifactsScanInFlight !== null) {
    // single-flight：已有在途全量扫描，复用其结果（同 /workflow/events 口径）
    return artifactsScanInFlight;
  }
  const flight: Promise<AtResp> = runArtifactsScan(conn);
  artifactsScanInFlight = flight;
  try {
    return await flight;
  } finally {
    if (artifactsScanInFlight === flight) {
      artifactsScanInFlight = null;
    }
  }
}

async function runArtifactsScan(conn: AtConnection): Promise<AtResp> {
  const gen: number = dataGen;
  const now: number = Date.now();
  const token: string = conn.matrix.accessToken.trim();
  const userId: string = conn.matrix.userId.trim();
  if (token.length === 0) {
    return errorResp(401, t($r('app.string.at_local_not_logged_in_settings')));
  }
  const roomsOutcome: ParsedRoom[] | AtResp = await ensureRoomList(conn, token, userId);
  if (!Array.isArray(roomsOutcome)) {
    return roomsOutcome;
  }
  const hs: AtAddress | null = pickAddress(conn, 'matrix');
  if (hs === null) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  const roomsSorted: ParsedRoom[] = roomsOutcome.slice().sort((a: ParsedRoom, b: ParsedRoom): number =>
    b.memberCount - a.memberCount);
  const stAll: Record<string, ScanState> = scanMapOf('artifacts');
  const full: boolean = scanFullDue('artifacts');
  const hsUrl: string = hs.url;
  // 主机级熔断：同 workflow 扫描口径（1 次探针判定主机不可达，其余房跳过拨号）
  let hostDown: boolean = false;
  const scanFn: (r: ParsedRoom) => Promise<Record<string, Object>[]> = async (roomEntry: ParsedRoom): Promise<Record<string, Object>[]> => {
    const rid: string = roomEntry.roomId;
    const plan: ScanPlan = planRoomScan('artifacts', rid, full);
    if (plan.mode === 'reuse') {
      // 增量：无推进 → 复用上次产物条目（零拨号）
      return plan.entries as Record<string, Object>[];
    }
    if (plan.mode === 'negative') {
      return [];
    }
    if (hostDown) {
      markRoomScanFailed('artifacts', rid);
      return [];
    }
    const encoded: string = quote(rid, '/._-~');
    const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const authH: Record<string, string> = headersForUrl(hsUrl, conn);
    for (const k of Object.keys(authH)) {
      h[k] = authH[k];
    }
    // 产物是稀疏事件（文档埋在大量对话里）：分页深扫最多 5 页 ×100 条（dir=b + end token 向更早翻页）
    const collected: Object[] = [];
    let pageToken: string = '';
    for (let page = 0; page < 5; page++) {
      let url: string = `${baseUrlOf(hsUrl)}/_matrix/client/v3/rooms/${encoded}/messages` +
        `?dir=b&limit=100&filter=${quote('{"types":["m.room.message"]}', '')}`;
      if (pageToken.length > 0) {
        url += `&from=${quote(pageToken, '')}`;
      }
      let resp: DialResult;
      try {
        resp = await httpOnce({
          url: url,
          method: http.RequestMethod.GET,
          body: null,
          rawBody: null,
          contentType: null,
          headers: h,
          connectMs: 3000,
          readMs: 3000,
          binary: false
        });
      } catch (e) {
        // 传输层失败：负缓存 + 主机级熔断
        console.debug(`[AtLocalTeams] artifacts scan failed ${rid}: ${classifyError(e as Error)}`);
        markRoomScanFailed('artifacts', rid);
        hostDown = true;
        return [];
      }
      if (resp.code !== 200) {
        break;
      }
      let data: Record<string, Object> | null = null;
      try {
        data = recOf(JSON.parse(resp.text) as Object);
      } catch (e) {
        // 200 但非 JSON：非主机不可达（不熔断不落负缓存），终止该房深扫
        console.debug(`[AtLocalTeams] artifacts scan parse failed ${rid}: ${classifyError(e as Error)}`);
        break;
      }
      const chunkArr: Object[] | null = data !== null ? arrVal(data['chunk']) : null;
      if (chunkArr === null || chunkArr.length === 0) {
        break;
      }
      for (const evV of chunkArr) {
        collected.push(evV);
      }
      pageToken = data !== null ? strVal(data['end'], '') : '';
      if (pageToken.length === 0) {
        break;
      }
    }
    // 产物条目提取（纯核迁 teams/teamsScan.artifactItemsOf；含长报告兼容）
    const items: Record<string, Object>[] = artifactItemsOf(collected, roomEntry);
    // 增量：落逐房扫描态（无产物房 ts 兜 0，探针 0 ≤ 0 恒复用）
    let newest: number = 0;
    for (const it of items) {
      const itTs: number = numVal(it['ts'], 0);
      if (itTs > newest) {
        newest = itTs;
      }
    }
    if (gen === dataGen) {
      scanSet('artifacts', rid, { ts: Math.max(newest, roomLastTs(rid)), entries: items });
    }
    return items;
  };
  const scanned: Record<string, Object>[][] = await gatherScan(roomsSorted, scanFn);
  if (gen !== dataGen) {
    return errorResp(503, t($r('app.string.at_team_scan_stale')));
  }
  if (full) {
    scanMarkFull('artifacts');
  }
  const flat: Record<string, Object>[] = [];
  for (const group of scanned) {
    for (const it of group) {
      flat.push(it);
    }
  }
  flat.sort((a: Record<string, Object>, b: Record<string, Object>): number =>
    numVal(b['ts'], 0) - numVal(a['ts'], 0));
  // 扫描分诊：同 /workflow/events 口径（负缓存态房间数）
  let failedRooms: number = 0;
  for (const r of roomsSorted) {
    const st: ScanState | undefined = stAll[r.roomId];
    if (st !== undefined && st.failed === true) {
      failedRooms += 1;
    }
  }
  const payload: Record<string, Object> = {
    'ok': true,
    'items': flat.slice(0, 150),
    'elapsed': Math.round((Date.now() - now) / 100) / 10,
    'scanFailed': failedRooms > 0,
    'failedRooms': failedRooms,
    'totalRooms': roomsSorted.length
  };
  artifactsCache = { data: payload, ts: now, ttl: ROOMS_CACHE_TTL };
  console.info(`[AtLocalTeams] artifacts: ${flat.length} items from ${roomsSorted.length} rooms (${failedRooms} failed)`);
  return jsonOk(payload);
}
