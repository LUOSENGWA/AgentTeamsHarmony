/*
 * teamsScan.ets —— 团队聚合域 · 逐房扫描态与纯核。
 *
 * 内容：
 *   - 逐房扫描态 {rid: {ts, entries}}（mentions/approvals 供 AtLocalLive
 *     消费；workflow/artifacts 供 AtLocalTeams 壳消费）+ 600s 全扫兜底游标
 *     + 60s 负缓存窗口（拨号失败房跳过重拨，主机恢复后自动重扫）
 *   - 单房扫描裁决 planRoomScan（增量语义 + 负缓存语义 + full 全扫豁免）
 *   - 并发扫描池 gatherScan（asyncio.gather + Semaphore(6) 移植：6 车道）
 *   - 事件/产物提取纯核 workflowEventsOf / artifactItemsOf（m.replace
 *     修订 / 长报告 / m.file / m.image；无网络无状态无 console）
 *
 * 语义与原 AtLocalTeams 模块级状态逐条一致（原 L156-241 + L673-701 +
 * L1084-1142 / L1300-1396 提取段）；账号代际门（gen 检查）留在壳的
 * scanSet 调用点——纯核自身不做代际判定。
 */
import { recOf, strVal, numVal } from '../../JsonUtil';
import { roomLastTs } from '../SyncEngine';
import { ParsedRoom } from './teamsParse';
import { t } from '../../I18n';

// 600s 全扫兜底（watcher 停摆防静默陈旧；探针 0 ≤ 0 恒复用）
const ROOM_SCAN_FULL_EVERY_MS: number = 600000;
// 逐房拨号失败后的负缓存窗口：窗口内该房跳过重拨，过期恢复拨号
const SCAN_NEGATIVE_TTL_MS: number = 60000;

// 逐房扫描态（上一轮拨号失败标记：负缓存窗口内跳过重拨，防不可达主机被
// 每轮循环持续拨号）
export interface ScanState {
  ts: number;
  entries: Object[];
  // 上一轮拨号失败标记
  failed?: boolean;
}

// 扫描裁决：'reuse'=无推进复用上次条目（零拨号）；'negative'=负缓存窗口内
// 跳过拨号；'dial'=需拨号
export interface ScanPlan {
  mode: string;
  entries: Object[];
}

let scanState: Record<string, Record<string, ScanState>> = {
  'mentions': {},
  'approvals': {},
  'workflow': {},
  'artifacts': {}
};
let scanFullAt: Record<string, number> = {
  'mentions': 0,
  'approvals': 0,
  'workflow': 0,
  'artifacts': 0
};

// 账号/连接代际号推进（invalidateDataCaches 调用）：旧代际在途扫描不得
// 回写扫描态——逐房"已扫到 ts/entries"与全扫游标同样账号级
export function teamsInvalidateScanState(): void {
  scanState = { 'mentions': {}, 'approvals': {}, 'workflow': {}, 'artifacts': {} };
  scanFullAt = { 'mentions': 0, 'approvals': 0, 'workflow': 0, 'artifacts': 0 };
}

// 扫描态探针（房间无推进 → 复用条目零拨号；600s 全扫兜底）
export function scanFullDue(kind: string): boolean {
  const at: number = scanFullAt[kind] !== undefined ? scanFullAt[kind] : 0;
  return (Date.now() - at) > ROOM_SCAN_FULL_EVERY_MS;
}

export function scanMarkFull(kind: string): void {
  scanFullAt[kind] = Date.now();
}

export function scanGet(kind: string, roomId: string): ScanState | null {
  const m: Record<string, ScanState> = scanState[kind];
  if (m === undefined) {
    return null;
  }
  const st: ScanState = m[roomId];
  return st !== undefined ? st : null;
}

export function scanSet(kind: string, roomId: string, st: ScanState): void {
  const m: Record<string, ScanState> = scanState[kind];
  m[roomId] = st;
}

// 该 kind 的逐房扫描态映射（壳侧分诊用：负缓存态房间计数；引用同一可变
// 对象——scanSet 原地写入；代际门（gen 检查）由壳在读取前保证有效）
export function scanMapOf(kind: string): Record<string, ScanState> {
  const m: Record<string, ScanState> = scanState[kind];
  return m !== undefined ? m : {};
}

// 单房扫描裁决（workflow/artifacts/mentions/approvals 四扫描共用）：
// 成功态按增量语义（房间无推进 → 复用上次条目零拨号）；
// 失败态按负缓存语义（窗口内跳过拨号，窗口过期恢复拨号）；
// full 全扫兜底时一律拨号（负缓存不豁免周期性全量探测）
export function planRoomScan(kind: string, roomId: string, full: boolean): ScanPlan {
  if (!full) {
    const st: ScanState | null = scanGet(kind, roomId);
    if (st !== null) {
      if (st.failed === true) {
        if (Date.now() - st.ts < SCAN_NEGATIVE_TTL_MS) {
          return { mode: 'negative', entries: [] };
        }
      } else if (roomLastTs(roomId) <= st.ts) {
        return { mode: 'reuse', entries: st.entries };
      }
    }
  }
  return { mode: 'dial', entries: [] };
}

// 拨号失败落负缓存（entries 置空：该房本轮不贡献任何条目）
export function markRoomScanFailed(kind: string, roomId: string): void {
  scanSet(kind, roomId, { ts: Date.now(), entries: [], failed: true });
}

// ---------- 并发扫描池（asyncio.gather + Semaphore(6)：6 车道） ----------

export async function gatherScan(rooms: ParsedRoom[],
  fn: (r: ParsedRoom) => Promise<Record<string, Object>[]>): Promise<Record<string, Object>[][]> {
  const results: Record<string, Object>[][] = [];
  for (let i = 0; i < rooms.length; i++) {
    results.push([]);
  }
  let next: number = 0;
  const laneCount: number = Math.min(6, rooms.length);
  const lanes: Promise<void>[] = [];
  for (let l = 0; l < laneCount; l++) {
    const lane: Promise<void> = (async (): Promise<void> => {
      while (true) {
        const i: number = next;
        next = next + 1;
        if (i >= rooms.length) {
          return;
        }
        results[i] = await fn(rooms[i]);
      }
    })();
    lanes.push(lane);
  }
  await Promise.all(lanes);
  return results;
}

// ---------- 事件 / 产物提取纯核（原扫描闭包内提取段，行为保持） ----------

// 提取结果：newest = chunk 内最大 origin_server_ts（供壳落扫描态
// ts = Math.max(newest, roomLastTs(rid))）；entries = 结构化事件
export interface ScanExtractResult {
  newest: number;
  entries: Record<string, Object>[];
}

// workflow 事件提取（agentteams.workflow；m.replace 修订：新载荷在
// m.new_content → 优先取新载荷）。纯函数：无网络 / 无状态 / 无 console。
export function workflowEventsOf(chunk: Object[], room: ParsedRoom): ScanExtractResult {
  let newest: number = 0;
  for (const evV of chunk) {
    const ev: Record<string, Object> | null = recOf(evV);
    const evTs: number = ev !== null ? numVal(ev['origin_server_ts'], 0) : 0;
    if (evTs > newest) {
      newest = evTs;
    }
  }
  const events: Record<string, Object>[] = [];
  for (const evV of chunk) {
    const ev: Record<string, Object> | null = recOf(evV);
    if (ev === null || strVal(ev['type'], '') !== 'm.room.message') {
      continue;
    }
    const content: Record<string, Object> | null = recOf(ev['content']);
    let wf: Record<string, Object> | null = content !== null ? recOf(content['agentteams.workflow']) : null;
    // m.replace 修订：新载荷在 m.new_content
    const newContent: Record<string, Object> | null = content !== null ? recOf(content['m.new_content']) : null;
    if (newContent !== null) {
      const wfNew: Record<string, Object> | null = recOf(newContent['agentteams.workflow']);
      if (wfNew !== null) {
        wf = wfNew;
      }
    }
    if (wf === null) {
      continue;
    }
    const runIdRaw: string = strVal(wf['runId'], '');
    const runId: string = runIdRaw.length > 0 ? runIdRaw :
      (strVal(wf['run_id'], '').length > 0 ? strVal(wf['run_id'], '') : strVal(ev['event_id'], ''));
    const titleRaw: string = strVal(wf['title'], '');
    const title: string = titleRaw.length > 0 ? titleRaw :
      (strVal(wf['name'], '').length > 0 ? strVal(wf['name'], '') : t($r('app.string.at_local_unnamed_task')));
    const statusRaw: string = strVal(wf['status'], '');
    const subagentsV: Object | undefined = wf['subagents'];
    const stepsV: Object | undefined = wf['steps'];
    const nodesV: Object | undefined = wf['nodes'];
    const entry: Record<string, Object> = {
      'runId': runId,
      'title': title,
      'status': statusRaw.length > 0 ? statusRaw : 'unknown',
      'summary': strVal(wf['summary'], ''),
      'coordinator': strVal(wf['coordinator'], ''),
      'subagents': Array.isArray(subagentsV) ? subagentsV as Object : [],
      'steps': Array.isArray(stepsV) ? stepsV as Object : [],
      'nodes': Array.isArray(nodesV) ? nodesV as Object : [],
      'room_id': room.roomId,
      'room_name': room.name,
      'sender': strVal(ev['sender'], ''),
      'ts': numVal(ev['origin_server_ts'], 0)
    };
    events.push(entry);
  }
  return { newest: newest, entries: events };
}

// 产物条目提取（m.file / m.image + 长报告兼容：m.text +
// com.agentteams.long_message 元数据）。纯函数：无网络 / 无状态 /
// 无 console。
export function artifactItemsOf(collected: Object[], room: ParsedRoom): Record<string, Object>[] {
  const items: Record<string, Object>[] = [];
  for (const evV of collected) {
    const ev: Record<string, Object> | null = recOf(evV);
    if (ev === null || strVal(ev['type'], '') !== 'm.room.message') {
      continue;
    }
    const content: Record<string, Object> | null = recOf(ev['content']);
    if (content === null) {
      continue;
    }
    const msgtype: string = strVal(content['msgtype'], '');
    // 长报告兼容：m.text + com.agentteams.long_message 元数据（超长回复上传附件后挂 url）
    const longMeta: Record<string, Object> | null = recOf(content['com.agentteams.long_message']);
    if (msgtype === 'm.text' && longMeta !== null) {
      const longUrl: string = strVal(longMeta['url'], '');
      if (longUrl.length > 0) {
        const fnRaw: string = strVal(longMeta['filename'], '');
        const item: Record<string, Object | null> = {
          'event_id': strVal(ev['event_id'], ''),
          'room_id': room.roomId,
          'room_name': room.name,
          'sender': strVal(ev['sender'], ''),
          'ts': numVal(ev['origin_server_ts'], 0),
          'msgtype': 'm.file',
          'url': longUrl,
          'filename': fnRaw.length > 0 ? fnRaw :
            (strVal(content['body'], '').length > 0 ? strVal(content['body'], '') : t($r('app.string.at_teams_long_report'))),
          'body': strVal(content['body'], ''),
          'mimetype': strVal(longMeta['mimetype'], ''),
          'size': null
        };
        items.push(item as Record<string, Object>);
      }
      continue;
    }
    if (msgtype !== 'm.file' && msgtype !== 'm.image') {
      continue;
    }
    const urlRaw: string = strVal(content['url'], '');
    if (urlRaw.length === 0) {
      continue;
    }
    const info: Record<string, Object> | null = recOf(content['info']);
    const fnRaw: string = strVal(content['filename'], '');
    const bodyStr: string = strVal(content['body'], '');
    const sizeV: Object | undefined = info !== null ? info['size'] : undefined;
    const item: Record<string, Object | null> = {
      'event_id': strVal(ev['event_id'], ''),
      'room_id': room.roomId,
      'room_name': room.name,
      'sender': strVal(ev['sender'], ''),
      'ts': numVal(ev['origin_server_ts'], 0),
      'msgtype': msgtype,
      'url': urlRaw,
      'filename': fnRaw.length > 0 ? fnRaw : (bodyStr.length > 0 ? bodyStr : t($r('app.string.at_art_attachment'))),
      'body': bodyStr,
      'mimetype': strVal(content['mimetype'], '').length > 0
        ? strVal(content['mimetype'], '')
        : (info !== null ? strVal(info['mimetype'], '') : ''),
      'size': typeof sizeV === 'number' ? sizeV as Object : null
    };
    items.push(item as Record<string, Object>);
  }
  return items;
}
