/*
 * 本地插件 · 实时缓冲域（AtLocalLive）
 *
 * 移植插件 live_api.py 的 2 个端点（房间名懒加载缓存 + 历史 bootstrap 扫描）：
 *   - GET /room-mentions[?limit]   最近 @提到我 的消息
 *                                  = 实时缓冲（SyncEngine /sync 长轮询事件流即时写入，零扫描）
 *                                  + 全量扫描历史（30s 缓存 bootstrap），event_id 去重合并，时间倒序
 *   - GET /room-approvals[?limit]  未决工具审批请求（Worker Tool Guard 不带 @人类）
 *                                  = 实时审批缓冲 + 扫描历史（30s 缓存）
 *                                  状态机：审批请求消息入列，其后同房间审批命令弹最早一条
 *
 * 扫描与 teams 域同构：joined_rooms 前 40 房 × 12/40 条近期消息（并发 8）+
 * 逐房扫描态（无推进复用条目零拨号）+ 600s 全扫兜底。扫描失败不阻断——实时缓冲仍有效。
 * 房间名兜底：房间 60s 缓存 → 懒加载（basic info + m.room.name state 两路，
 * 正缓存永久 / 负缓存 600s）。
 */

import { AtConnection } from '../ConnectionStore';
import {
  AtTransportError,
  DialResult,
  quote,
  matrixGet,
  orderedAddresses,
  errorResp,
  jsonOk,
  AtResp
} from './AtLocalCore';
import {
  getMentionBuffer,
  getApprovalBuffer,
  roomLastTs,
  parseApprovalRequest,
  isApprovalCommand,
  ApprovalItem
} from './SyncEngine';
import {
  scanFullDue,
  scanMarkFull,
  scanSet,
  planRoomScan,
  markRoomScanFailed,
  cachedRoomNames,
  ScanPlan
} from './AtLocalTeams';
import { recOf, arrVal, strVal, numVal } from '../JsonUtil';
import { t, tf } from '../I18n';

const BOOTSTRAP_SCAN_TTL: number = 30000;
const NAME_NEG_TTL: number = 600000;

let mentionsScanCache: number = 0;
let mentionsScanData: Record<string, Object>[] = [];
let approvalsScanCache: number = 0;
let approvalsScanData: Record<string, Object>[] = [];
// 在飞槽（与 AtWorkflow 在飞槽同惯用法：拨号返回即清槽，成功由 30s 缓存接管、
// 失败下轮重拨）。TTL 过期期并发调用共享同一扫描——防 40 房 × /messages 重复拨号风暴
// （插件侧锁只护缓存结构体、扫描本体未单飞；此处为移动网络下的性能加固，行为不变）
let mentionsScanInflight: Promise<Record<string, Object>[]> | null = null;
let approvalsScanInflight: Promise<Record<string, Object>[]> | null = null;
// 账号/连接代际号：resetLocalLiveCaches 递增；旧代际在途扫描结果不得回写缓存
let liveCacheGen: number = 0;

// 房间名懒加载缓存：正缓存永久 / 负缓存 600s（取不到不反复拨号）
let roomNameCache: Record<string, string> = {};
let roomNameNeg: Record<string, number> = {};

// 账号切换/登出：清 mentions/approvals 引导扫描缓存、房间名缓存、在飞槽
export function resetLocalLiveCaches(): void {
  liveCacheGen++;
  mentionsScanCache = 0;
  mentionsScanData = [];
  approvalsScanCache = 0;
  approvalsScanData = [];
  mentionsScanInflight = null;
  approvalsScanInflight = null;
  roomNameCache = {};
  roomNameNeg = {};
}

// 并发扫描池（asyncio.gather + Semaphore(n)：n 车道）
async function gatherScan(rooms: string[],
  fn: (rid: string) => Promise<void>, lanes: number): Promise<void> {
  let next: number = 0;
  const laneCount: number = Math.min(lanes, rooms.length);
  const tasks: Promise<void>[] = [];
  for (let l = 0; l < laneCount; l++) {
    const task: Promise<void> = (async (): Promise<void> => {
      while (true) {
        const i: number = next;
        next = next + 1;
        if (i >= rooms.length) {
          return;
        }
        await fn(rooms[i]);
      }
    })();
    tasks.push(task);
  }
  await Promise.all(tasks);
}

// joined_rooms（前 40 房由调用方切）；失败抛 AtTransportError（调用方不阻断）
async function joinedRoomIds(hsUrl: string, conn: AtConnection, token: string): Promise<string[]> {
  const resp: DialResult | null = await matrixGet(hsUrl, conn, token, '/_matrix/client/v3/joined_rooms', 20000);
  if (resp === null) {
    throw new AtTransportError(0, t($r('app.string.at_live_rooms_transport_fail')));
  }
  if (resp.code !== 200) {
    throw new AtTransportError(resp.code, tf($r('app.string.at_live_rooms_fail'), resp.code));
  }
  const data: Record<string, Object> | null = recOf(JSON.parse(resp.text) as Object);
  const ids: Object[] | null = data !== null ? arrVal(data['joined_rooms']) : null;
  const out: string[] = [];
  if (ids !== null) {
    for (const v of ids) {
      if (typeof v === 'string') {
        out.push(v as string);
      }
    }
  }
  return out;
}

// 单房房间名懒加载（basic info → m.room.name state 两路；正缓存永久 / 负缓存 600s）
async function ensureRoomName(hsUrl: string, conn: AtConnection, token: string,
  names: Record<string, string>, roomId: string): Promise<string> {
  if (roomId.length === 0) {
    return '';
  }
  const gen: number = liveCacheGen;
  const hit: string | undefined = names[roomId];
  if (hit !== undefined && hit.length > 0) {
    return hit;
  }
  const cached: string | undefined = roomNameCache[roomId];
  if (cached !== undefined && cached.length > 0) {
    names[roomId] = cached;
    return cached;
  }
  const negAt: number | undefined = roomNameNeg[roomId];
  if (negAt !== undefined && negAt > Date.now()) {
    return '';
  }
  let nm: string = '';
  // ① basic info（部分房间 name=None）
  const nresp: DialResult | null = await matrixGet(
    hsUrl, conn, token, `/_matrix/client/v3/rooms/${roomId}`, 8000);
  if (nresp !== null && nresp.code === 200) {
    const data: Record<string, Object> | null = recOf(JSON.parse(nresp.text) as Object);
    nm = data !== null ? strVal(data['name'], '') : '';
  }
  // ② state m.room.name
  if (nm.length === 0) {
    const sresp: DialResult | null = await matrixGet(
      hsUrl, conn, token, `/_matrix/client/v3/rooms/${roomId}/state/m.room.name`, 8000);
    if (sresp !== null && sresp.code === 200) {
      const data: Record<string, Object> | null = recOf(JSON.parse(sresp.text) as Object);
      const content: Record<string, Object> | null = data !== null ? recOf(data['content']) : null;
      nm = content !== null ? strVal(content['name'], '') : '';
    }
  }
  if (nm.length > 0) {
    if (gen === liveCacheGen) {
      names[roomId] = nm;
      roomNameCache[roomId] = nm;
    }
  } else {
    if (gen === liveCacheGen) {
      roomNameNeg[roomId] = Date.now() + NAME_NEG_TTL;
    }
  }
  return names[roomId] !== undefined ? names[roomId] : '';
}

// 批量补齐缺失房间名（room-approvals 用；mentions 逐条 ensure）
async function resolveMissingRoomNames(hsUrl: string, conn: AtConnection, token: string,
  names: Record<string, string>, roomIds: string[]): Promise<void> {
  for (const rid of roomIds) {
    if (rid.length === 0) {
      continue;
    }
    const hit: string | undefined = names[rid];
    if (hit !== undefined && hit.length > 0) {
      continue;
    }
    await ensureRoomName(hsUrl, conn, token, names, rid);
  }
}

// ── @我 扫描（全量加入；增量；600s 兜底全扫） ─────────────────────────

async function scanRoomMentions(hsUrl: string, conn: AtConnection, token: string,
  userId: string, localpart: string, out: Record<string, Object>[]): Promise<void> {
  const roomIds: string[] = await joinedRoomIds(hsUrl, conn, token);
  const full: boolean = scanFullDue('mentions');
  // 主机级熔断：同 AtLocalTeams 口径（1 次探针判定主机不可达，其余房跳过拨号）
  let hostDown: boolean = false;
  await gatherScan(roomIds.slice(0, 40), async (roomId: string): Promise<void> => {
    const plan: ScanPlan = planRoomScan('mentions', roomId, full);
    if (plan.mode === 'reuse') {
      // 无推进 → 复用上次条目（零 /messages 拨号）
      for (const e of plan.entries) {
        out.push(e as Record<string, Object>);
      }
      return;
    }
    if (plan.mode === 'negative') {
      return;
    }
    if (hostDown) {
      markRoomScanFailed('mentions', roomId);
      return;
    }
    let entries: Record<string, Object>[] = [];
    try {
      const resp: DialResult | null = await matrixGet(
        hsUrl, conn, token,
        `/_matrix/client/v3/rooms/${quote(roomId, '')}/messages?dir=b&limit=12`, 3000);
      // matrixGet 吞传输层错误返回 null：负缓存 + 主机级熔断
      if (resp === null) {
        markRoomScanFailed('mentions', roomId);
        hostDown = true;
        return;
      }
      if (resp.code === 200) {
        const data: Record<string, Object> | null = recOf(JSON.parse(resp.text) as Object);
        let roomName: string = '';
        if (data !== null) {
          const stateArr: Object[] | null = arrVal(data['state']);
          if (stateArr !== null) {
            for (const evV of stateArr) {
              const ev: Record<string, Object> | null = recOf(evV);
              if (ev !== null && strVal(ev['type'], '') === 'm.room.name') {
                const content: Record<string, Object> | null = recOf(ev['content']);
                roomName = content !== null ? strVal(content['name'], '') : '';
                break;
              }
            }
          }
          const chunk: Object[] | null = arrVal(data['chunk']);
          let newest: number = 0;
          if (chunk !== null) {
            for (const evV of chunk) {
              const ev: Record<string, Object> | null = recOf(evV);
              if (ev === null) {
                continue;
              }
              const evTs: number = numVal(ev['origin_server_ts'], 0);
              if (evTs > newest) {
                newest = evTs;
              }
              if (strVal(ev['type'], '') !== 'm.room.message') {
                continue;
              }
              const content: Record<string, Object> | null = recOf(ev['content']);
              if (content === null) {
                continue;
              }
              const sender: string = strVal(ev['sender'], '');
              if (sender === userId) {
                continue;
              }
              let mentioned: boolean = false;
              const mRec: Record<string, Object> | null = recOf(content['m.mentions']);
              const mUsers: Object[] | null = mRec !== null ? arrVal(mRec['user_ids']) : null;
              if (mUsers !== null) {
                for (const u of mUsers) {
                  if (u === userId) {
                    mentioned = true;
                    break;
                  }
                }
              }
              const body: string = strVal(content['body'], '');
              if (!mentioned && localpart.length > 0) {
                const low: string = body.slice(0, 300).toLowerCase();
                if (low.indexOf(`@${localpart}`) >= 0) {
                  mentioned = true;
                }
              }
              if (!mentioned) {
                continue;
              }
              const tsContent: number = numVal(content['origin_server_ts'], 0);
              const entry: Record<string, Object> = {
                'room_id': roomId,
                'room_name': roomName,
                'event_id': strVal(ev['event_id'], ''),
                'sender': sender,
                'body': body.slice(0, 200),
                'ts': tsContent > 0 ? tsContent : numVal(ev['origin_server_ts'], 0)
              };
              entries.push(entry);
            }
          }
          scanSet('mentions', roomId, { ts: Math.max(newest, roomLastTs(roomId)), entries: entries });
          for (const e of entries) {
            out.push(e);
          }
        }
      }
    } catch (e) {
      // 单房失败不阻断
    }
  }, 8);
  if (full) {
    scanMarkFull('mentions');
  }
}

// ── 审批状态机扫描（时间升序：dir=b 新→旧先 reverse） ───────────────────

async function scanRoomApprovals(hsUrl: string, conn: AtConnection, token: string,
  out: Record<string, Object>[]): Promise<void> {
  const roomIds: string[] = await joinedRoomIds(hsUrl, conn, token);
  const full: boolean = scanFullDue('approvals');
  // 主机级熔断：同 AtLocalTeams 口径（1 次探针判定主机不可达，其余房跳过拨号）
  let hostDown: boolean = false;
  await gatherScan(roomIds.slice(0, 40), async (roomId: string): Promise<void> => {
    const plan: ScanPlan = planRoomScan('approvals', roomId, full);
    if (plan.mode === 'reuse') {
      for (const e of plan.entries) {
        out.push(e as Record<string, Object>);
      }
      return;
    }
    if (plan.mode === 'negative') {
      return;
    }
    if (hostDown) {
      markRoomScanFailed('approvals', roomId);
      return;
    }
    let pending: Record<string, Object>[] = [];
    try {
      const resp: DialResult | null = await matrixGet(
        hsUrl, conn, token,
        `/_matrix/client/v3/rooms/${quote(roomId, '')}/messages?dir=b&limit=40`, 3000);
      // matrixGet 吞传输层错误返回 null：负缓存 + 主机级熔断
      if (resp === null) {
        markRoomScanFailed('approvals', roomId);
        hostDown = true;
        return;
      }
      if (resp.code === 200) {
        const data: Record<string, Object> | null = recOf(JSON.parse(resp.text) as Object);
        const chunk: Object[] | null = data !== null ? arrVal(data['chunk']) : null;
        if (chunk !== null) {
          // 时间升序执行（dir=b 返回新→旧，先 reverse）
          const evs: Record<string, Object>[] = [];
          for (let i = chunk.length - 1; i >= 0; i--) {
            const ev: Record<string, Object> | null = recOf(chunk[i]);
            if (ev !== null) {
              evs.push(ev);
            }
          }
          let newest: number = 0;
          for (const ev of evs) {
            const evTs: number = numVal(ev['origin_server_ts'], 0);
            if (evTs > newest) {
              newest = evTs;
            }
            if (strVal(ev['type'], '') !== 'm.room.message') {
              continue;
            }
            const content: Record<string, Object> | null = recOf(ev['content']);
            if (content === null || content['m.new_content'] !== undefined) {
              // 修订事件（m.replace）不入状态机
              continue;
            }
            const body: string = strVal(content['body'], '');
            const ap = parseApprovalRequest(body);
            if (ap !== null) {
              const item: Record<string, Object> = {
                'room_id': roomId,
                'event_id': strVal(ev['event_id'], ''),
                'sender': strVal(ev['sender'], ''),
                'body': body.slice(0, 200),
                'ts': numVal(ev['origin_server_ts'], 0),
                'kind': ap.kind,
                'approve_cmd': ap.approveCmd,
                'deny_cmd': ap.denyCmd
              };
              pending.push(item);
            } else if (isApprovalCommand(body)) {
              if (pending.length > 0) {
                pending.splice(0, 1);
              }
            }
          }
          scanSet('approvals', roomId, { ts: Math.max(newest, roomLastTs(roomId)), entries: pending });
          for (const e of pending) {
            out.push(e);
          }
        }
      }
    } catch (e) {
      // 单房失败不阻断
    }
  }, 8);
  if (full) {
    scanMarkFull('approvals');
  }
}

// ── 端点 1：/room-mentions ─────────────────────────────────────────────

export async function handleRoomMentions(conn: AtConnection, limitRaw: number): Promise<AtResp> {
  const token: string = conn.matrix.accessToken.trim();
  const userId: string = conn.matrix.userId.trim();
  if (token.length === 0) {
    return errorResp(401, t($r('app.string.at_local_not_logged_in')));
  }
  const base: string[] = [];
  for (const a of orderedAddresses(conn, 'matrix')) {
    base.push(a.url);
  }
  if (base.length === 0) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  const hsUrl: string = base[0];
  // 钳位口径与插件一致：max(1, min(int(limit), 100))——0/负数收敛到 1
  const limitN: number = Math.floor(limitRaw);
  const limit: number = Math.max(1, Math.min(isNaN(limitN) ? 30 : limitN, 100));
  const localpart: string = userId.replace(/^@+/, '').split(':')[0].toLowerCase();
  // 房间名：60s 房间缓存补全 + 冷启动懒加载兜底
  const names: Record<string, string> = cachedRoomNames();
  const results: Record<string, Object>[] = [];
  const seenEids: string[] = [];
  // ① 实时缓冲（sync 事件流，零扫描）
  for (const m of getMentionBuffer(limit)) {
    const rid: string = m.roomId;
    const nm: string = await ensureRoomName(hsUrl, conn, token, names, rid);
    const item: Record<string, Object> = {
      'room_id': rid,
      'room_name': nm,
      'event_id': m.eventId,
      'sender': m.sender,
      'body': m.body,
      'ts': m.ts
    };
    results.push(item);
    if (m.eventId.length > 0 && seenEids.indexOf(m.eventId) < 0) {
      seenEids.push(m.eventId);
    }
  }
  // ② 全量扫描历史（30s 缓存 bootstrap；扫描失败不阻断；在飞槽单飞）
  let scanResults: Record<string, Object>[] | null = null;
  if (Date.now() - mentionsScanCache < BOOTSTRAP_SCAN_TTL) {
    scanResults = mentionsScanData;
  }
  if (scanResults === null) {
    if (mentionsScanInflight === null) {
      const gen: number = liveCacheGen;
      const p: Promise<Record<string, Object>[]> = (async (): Promise<Record<string, Object>[]> => {
        const fresh: Record<string, Object>[] = [];
        try {
          await scanRoomMentions(hsUrl, conn, token, userId, localpart, fresh);
        } catch (e) {
          console.debug(`[AtLocalLive] room-mentions scan failed: ${String(e)}`);
        }
        if (gen === liveCacheGen) {
          mentionsScanData = fresh;
          mentionsScanCache = Date.now();
        }
        return fresh;
      })();
      void p.then((): void => {
        if (gen === liveCacheGen) {
          mentionsScanInflight = null; // 拨号返回即清槽
        }
      }, (e: Error): void => {
        if (gen === liveCacheGen) {
          mentionsScanInflight = null;
        }
        console.debug(`[AtLocalLive] room-mentions scan slot: ${String(e)}`);
      });
      mentionsScanInflight = p;
    }
    const inflight: Promise<Record<string, Object>[]> = mentionsScanInflight as Promise<Record<string, Object>[]>;
    scanResults = await inflight;
  }
  for (const r of scanResults) {
    const eid: string = strVal(r['event_id'], '');
    if (eid.length > 0 && seenEids.indexOf(eid) >= 0) {
      continue;
    }
    if (eid.length > 0) {
      seenEids.push(eid);
    }
    let out: Record<string, Object> = r;
    if (strVal(r['room_name'], '').length === 0) {
      const nm: string = await ensureRoomName(hsUrl, conn, token, names, strVal(r['room_id'], ''));
      out = {};
      for (const k of Object.keys(r)) {
        out[k] = r[k];
      }
      out['room_name'] = nm;
    }
    results.push(out);
  }
  results.sort((a: Record<string, Object>, b: Record<string, Object>): number =>
    numVal(b['ts'], 0) - numVal(a['ts'], 0));
  const payload: Record<string, Object> = {
    'mentions': results.slice(0, limit),
    'count': results.length
  };
  return jsonOk(payload);
}

// ── 端点 2：/room-approvals ────────────────────────────────────────────

export async function handleRoomApprovals(conn: AtConnection, limitRaw: number): Promise<AtResp> {
  const token: string = conn.matrix.accessToken.trim();
  if (token.length === 0) {
    return errorResp(401, t($r('app.string.at_local_not_logged_in')));
  }
  const base: string[] = [];
  for (const a of orderedAddresses(conn, 'matrix')) {
    base.push(a.url);
  }
  if (base.length === 0) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  const hsUrl: string = base[0];
  // 钳位口径与插件一致：max(1, min(int(limit), 100))——0/负数收敛到 1
  const limitN: number = Math.floor(limitRaw);
  const limit: number = Math.max(1, Math.min(isNaN(limitN) ? 30 : limitN, 100));
  const names: Record<string, string> = cachedRoomNames();
  const buffer: ApprovalItem[] = getApprovalBuffer(limit);
  const bufferRids: string[] = [];
  for (const a of buffer) {
    bufferRids.push(a.roomId);
  }
  await resolveMissingRoomNames(hsUrl, conn, token, names, bufferRids);
  const results: Record<string, Object>[] = [];
  const seenEids: string[] = [];
  for (const a of buffer) {
    const rid: string = a.roomId;
    const item: Record<string, Object> = {
      'room_id': rid,
      'room_name': names[rid] !== undefined ? names[rid] : '',
      'event_id': a.eventId,
      'sender': a.sender,
      'body': a.body,
      'ts': a.ts,
      'kind': a.kind,
      'approve_cmd': a.approveCmd,
      'deny_cmd': a.denyCmd
    };
    results.push(item);
    if (a.eventId.length > 0 && seenEids.indexOf(a.eventId) < 0) {
      seenEids.push(a.eventId);
    }
  }
  // 全量扫描历史（30s 缓存 bootstrap；扫描失败不阻断；在飞槽单飞）
  let scanResults: Record<string, Object>[] | null = null;
  if (Date.now() - approvalsScanCache < BOOTSTRAP_SCAN_TTL) {
    scanResults = approvalsScanData;
  }
  if (scanResults === null) {
    if (approvalsScanInflight === null) {
      const gen: number = liveCacheGen;
      const p: Promise<Record<string, Object>[]> = (async (): Promise<Record<string, Object>[]> => {
        const fresh: Record<string, Object>[] = [];
        try {
          await scanRoomApprovals(hsUrl, conn, token, fresh);
        } catch (e) {
          console.debug(`[AtLocalLive] room-approvals scan failed: ${String(e)}`);
        }
        if (gen === liveCacheGen) {
          approvalsScanData = fresh;
          approvalsScanCache = Date.now();
        }
        return fresh;
      })();
      void p.then((): void => {
        if (gen === liveCacheGen) {
          approvalsScanInflight = null; // 拨号返回即清槽
        }
      }, (e: Error): void => {
        if (gen === liveCacheGen) {
          approvalsScanInflight = null;
        }
        console.debug(`[AtLocalLive] room-approvals scan slot: ${String(e)}`);
      });
      approvalsScanInflight = p;
    }
    const inflight: Promise<Record<string, Object>[]> = approvalsScanInflight as Promise<Record<string, Object>[]>;
    scanResults = await inflight;
  }
  for (const r of scanResults) {
    const eid: string = strVal(r['event_id'], '');
    if (eid.length > 0 && seenEids.indexOf(eid) >= 0) {
      continue;
    }
    if (eid.length > 0) {
      seenEids.push(eid);
    }
    const rid: string = strVal(r['room_id'], '');
    if (rid.length > 0 && strVal(r['room_name'], '').length === 0 &&
      (names[rid] === undefined || names[rid].length === 0)) {
      await resolveMissingRoomNames(hsUrl, conn, token, names, [rid]);
    }
    const item: Record<string, Object> = {};
    for (const k of Object.keys(r)) {
      item[k] = r[k];
    }
    item['room_name'] = names[rid] !== undefined ? names[rid] : '';
    results.push(item);
  }
  results.sort((a: Record<string, Object>, b: Record<string, Object>): number =>
    numVal(b['ts'], 0) - numVal(a['ts'], 0));
  const payload: Record<string, Object> = {
    'approvals': results.slice(0, limit),
    'count': results.length
  };
  return jsonOk(payload);
}

// 宿主审批桥状态（独立模式：宿主不存在）
export function handleHostBridgeStatus(): AtResp {
  const payload: Record<string, Object> = {
    'available': false,
    'reason': t($r('app.string.at_live_host_bridge_unavailable'))
  };
  return jsonOk(payload);
}
