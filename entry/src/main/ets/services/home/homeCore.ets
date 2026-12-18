/*
 * 首页 · 纯数据派生。
 *
 * 零 ArkUI、零 i18n（文案/颜色见 homeText.ets）；只做「状态 → 派生值」：
 *   - 身份：Matrix 短名、授权级别码（身份优先 + 旧 token 启发式回退）、身份行拼接；
 *   - 房间统计：未读/高亮合计、未读前二、活跃前四、成员显示名；
 *   - 产物：最新一条（ts 最大者）；审批：行键/标题/严重度/摘要/meta；
 *   - SGLang：帧指纹（降频判定）、rank 状态桶（0 空闲/1 排队/2 运行中）；
 *   - 事件流状态桶（matrix invalid → 断开；按 lastLiveAt 推导）；账号级计数。
 *
 * 行为保持（与旧页 HomePane 同名方法/表达式逐条等价）：
 *   - 身份级别：身份 ok → scopeLevelOf 归一（L1=1 / 其余=2）；身份未知/老控制器 → 旧启发式
 *     （controller_token 在场=L1，否则 matrix 短名在场=L2，否则 none）；产品仅 L1/L2，无 L3；
 *   - 未读前二排序：未读降序 → 最近活跃降序；活跃前四：last_ts 严格降序；同分保持原序（sort 稳定）；
 *   - 事件流：authInvalid 优先于时间窗；elapsed <30s=0、<2min=1、否则=2；
 *   - SGLang rank：running=0 且 waiting=0=空闲；waiting>0=排队；否则运行中。
 * 注意：scope 判定/清空（connectionScopeKey、clearAccountScopedState）与轮询门控仍留在页面壳
 * （账号作用域约束，本模块不接触连接/存储）。
 */
import {
  Artifact,
  InviteRoom,
  RoomApproval,
  SglangLoads,
  SglangRank,
  TeamRoom,
  formatTimeShort,
  parseApprovalBody,
  senderShort
} from '../AtData';

// SGLang 指纹：只取会影响 UI 的数值（JSON 串，帧间对比）
export function sgFingerprintOf(loads: SglangLoads): string {
  const parts: string[] = [];
  for (const r of loads.ranks) {
    parts.push(`${r.dpRank}:${r.numRunningReqs}:${r.numWaitingReqs}:${r.numUsedTokens}:${r.genThroughput}`);
  }
  return parts.join('|');
}

// Matrix 短名：cfg.matrixUserId 优先（Web 同源），回退 live userId；取冒号前短名并去 @
export function matrixShortOf(cfgMatrixUserId: string | null, userId: string): string {
  const raw: string = cfgMatrixUserId !== null ? cfgMatrixUserId : userId;
  if (raw.length === 0) {
    return '';
  }
  return raw.split(':')[0].replace(/^@/, '');
}

// 身份授权级别码：'l1' | 'l2' | 'none'。身份 unknown 时逐字节保持改造前旧启发式口径。
// 产品仅 L1/L2：后端历史 3（原 L3 只读）已下线，scopeLevelOf 已归一为 2。
export function identityLevelCodeOf(level: number, hasControllerToken: boolean, hasMatrixShort: boolean): string {
  if (level === 1) {
    return 'l1';
  }
  if (level === 2) {
    return 'l2';
  }
  if (hasControllerToken) {
    return 'l1';
  }
  if (hasMatrixShort) {
    return 'l2';
  }
  return 'none';
}

// 身份行：短名 · 级别 · v{versionName}（Web 恒拼版本；versionName 为空不拼）
export function identityLineOf(matrixShort: string, levelText: string, versionName: string): string {
  const base: string = matrixShort.length === 0
    ? levelText
    : `${matrixShort} · ${levelText}`;
  return versionName.length > 0 ? `${base} · v${versionName}` : base;
}

export function unreadTotalOf(rooms: TeamRoom[]): number {
  let n: number = 0;
  for (const r of rooms) {
    n += r.unread;
  }
  return n;
}

export function highlightTotalOf(rooms: TeamRoom[]): number {
  let n: number = 0;
  for (const r of rooms) {
    n += r.unreadHighlight;
  }
  return n;
}

// 未读前二（未读降序 → 最近活跃降序）
export function topUnreadRoomsOf(rooms: TeamRoom[]): TeamRoom[] {
  const list: TeamRoom[] = [];
  for (const r of rooms) {
    if (r.unread > 0) {
      list.push(r);
    }
  }
  list.sort((a: TeamRoom, b: TeamRoom): number => {
    if (a.unread !== b.unread) {
      return b.unread - a.unread;
    }
    return b.lastTs - a.lastTs;
  });
  return list.slice(0, 2);
}

// 活跃前四（last_ts 严格降序）
export function roomsByActivityOf(rooms: TeamRoom[]): TeamRoom[] {
  const list: TeamRoom[] = [];
  for (const r of rooms) {
    list.push(r);
  }
  list.sort((a: TeamRoom, b: TeamRoom): number => b.lastTs - a.lastTs);
  return list.slice(0, 4);
}

// 成员显示名：members[mxid].display_name 优先，回退 senderShort（空 mxid → ''）
export function memberNameOf(r: TeamRoom, mxid: string): string {
  if (mxid.length === 0) {
    return '';
  }
  const v: Object | undefined = r.members[mxid];
  if (typeof v === 'object' && v !== null) {
    const dn: Object = (v as Record<string, Object>)['display_name'];
    if (typeof dn === 'string' && (dn as string).length > 0) {
      return dn as string;
    }
  }
  return senderShort(mxid);
}

// 最新产物（ts 最大；同 ts 保留先出现者）
export function latestArtifactOf(artifacts: Artifact[]): Artifact | null {
  let acc: Artifact | null = null;
  for (const a of artifacts) {
    const prev: Artifact | null = acc;
    if (prev === null || (a.ts || 0) > (prev.ts || 0)) {
      acc = a;
    }
  }
  return acc;
}

// 未读/待审批入口计数 = 待审批 + 邀请
export function inboxPendingCountOf(approvals: RoomApproval[], invites: InviteRoom[]): number {
  return approvals.length + invites.length;
}

// SGLang rank 状态桶：0=空闲 1=排队 2=运行中
export function sgStateOf(r: SglangRank): number {
  if (r.numRunningReqs === 0 && r.numWaitingReqs === 0) {
    return 0;
  }
  return r.numWaitingReqs > 0 ? 1 : 2;
}

// 事件流状态桶：0=已连接 1=重连中 2=断开
// matrix 鉴权 invalid（SyncEngine 401 标记）→ 直接断开；否则按 now - lastLiveAt 分档。
export function liveStateOf(authInvalid: boolean, lastLiveAt: number, now: number): number {
  if (authInvalid) {
    return 2;
  }
  const el: number = now - lastLiveAt;
  if (el < 30000) {
    return 0;
  }
  return el < 120000 ? 1 : 2;
}

// 审批行键（ForEach key）：eventId 优先，回退 roomId-ts
export function approvalKeyOf(item: RoomApproval): string {
  return item.eventId.length > 0 ? item.eventId : `${item.roomId}-${item.ts}`;
}

// 审批标题：Tool 名优先，缺省回退房间名
export function approvalTitleOf(item: RoomApproval): string {
  const toolName: string = parseApprovalBody(item.body).toolName;
  return toolName.length > 0 ? toolName : item.roomName;
}

export function approvalSeverityOf(item: RoomApproval): string {
  return parseApprovalBody(item.body).severity;
}

export function approvalSummaryOf(item: RoomApproval): string {
  return parseApprovalBody(item.body).summary;
}

// 审批 meta 行：@发送者短名 · 短时间（ts 为 epoch 秒 → ×1000）
export function approvalMetaOf(item: RoomApproval): string {
  return `@${senderShort(item.sender)} · ${formatTimeShort(item.ts * 1000)}`;
}

// 房间统计卡三元组（团队数/未读/@我）
export interface RoomStat {
  rooms: number;
  unread: number;
  mention: number;
}

export function roomStatOf(rooms: TeamRoom[]): RoomStat {
  return {
    rooms: rooms.length,
    unread: unreadTotalOf(rooms),
    mention: highlightTotalOf(rooms)
  };
}
