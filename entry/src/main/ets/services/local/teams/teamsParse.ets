/*
 * teamsParse.ets —— 团队聚合域 · 纯解析层。
 *
 * 内容：_parse_sync_rooms 移植（sync 快照 → 类型化房间/Worker 组树/邀请/
 * 静音）+ Worker 组构建（角色推断与排序）+ JSON 形状（snake_case，与插件
 * FastAPI 响应一致）+ Controller /api/v1/workers 的 team 分组纯核
 * （structureTreeOf：分组 + role 映射 + 排序）。
 *
 * 纯函数集合：无网络 / 无模块状态 / 无 console；
 * 缓存与账号代际门留在 AtLocalTeams.ets 壳（状态宿主）。
 */
import { boolOf, recOf, arrVal, strVal, numVal } from '../../JsonUtil';
import { t } from '../../I18n';

// ---------- 类型（原 AtLocalTeams 非导出 interface；跨模块使用改为导出） ----------

export interface MemberProfile {
  displayName: string;
  avatarUrl: string;
}

export interface ParsedRoom {
  roomId: string;
  name: string;
  members: Record<string, MemberProfile>;
  memberCount: number;
  nameFallback: boolean;
  unread: number;
  unreadHighlight: number;
  typing: string[];
  lastTs: number;
  lastBody: string;
  lastSender: string;
}

export interface WorkerGroupRow {
  workerName: string;
  mxid: string;
  role: string;
  isSelf: boolean;
}

export interface WorkerTeam {
  teamName: string;
  roomId: string;
  workers: Record<string, Object>[];
}

export interface ParsedInvite {
  roomId: string;
  name: string;
  nameFallback: boolean;
  inviter: string;
  inviterTs: number;
}

export interface ParsedSync {
  rooms: ParsedRoom[];
  workerTree: WorkerTeam[];
  invites: ParsedInvite[];
  mutedRooms: string[];
}

// ---------- Worker 组（spawn_tree 的 worker 组构建逻辑移植；供 worker_tree 各团队 workers 用） ----------

const ROLE_RANK: Record<string, number> = { 'leader': 0, 'worker': 1, 'critic': 2, 'unknown': 3 };

// 角色推断（名字启发式：lead/coordinator/manager → leader；
// critic/review/audit → critic；其余 worker）
export function inferWorkerRole(displayName: string, mxid: string): string {
  const name: string = (displayName.length > 0 ? displayName : mxid).toLowerCase();
  if (/(lead|coordinator)/.test(name)) {
    return 'leader';
  }
  if (/(critic|review|audit)/.test(name)) {
    return 'critic';
  }
  if (name.indexOf('manager') >= 0) {
    return 'leader';
  }
  return 'worker';
}

// {mxid: {display_name, avatar_url}} → [{worker_name, mxid, role, is_self, spawns:[]}]
// 排序：角色秩（ROLE_RANK）→ 名字小写 localeCompare
export function buildWorkerGroupsJson(members: Record<string, MemberProfile>, userId: string): Record<string, Object>[] {
  const rows: WorkerGroupRow[] = [];
  for (const mxid of Object.keys(members)) {
    const profile: MemberProfile = members[mxid];
    const displayName: string = profile.displayName.length > 0
      ? profile.displayName
      : mxid.split(':')[0].replace(/^@+/, '');
    const row: WorkerGroupRow = {
      workerName: displayName,
      mxid: mxid,
      role: inferWorkerRole(displayName, mxid),
      isSelf: mxid === userId
    };
    rows.push(row);
  }
  rows.sort((a: WorkerGroupRow, b: WorkerGroupRow): number => {
    const ra: number = ROLE_RANK[a.role] !== undefined ? ROLE_RANK[a.role] : 3;
    const rb: number = ROLE_RANK[b.role] !== undefined ? ROLE_RANK[b.role] : 3;
    if (ra !== rb) {
      return ra - rb;
    }
    return a.workerName.toLowerCase().localeCompare(b.workerName.toLowerCase());
  });
  const out: Record<string, Object>[] = [];
  for (const r of rows) {
    const rowJson: Record<string, Object> = {
      'worker_name': r.workerName,
      'mxid': r.mxid,
      'role': r.role,
      'is_self': r.isSelf,
      'spawns': []
    };
    out.push(rowJson);
  }
  return out;
}

// ---------- _parse_sync_rooms 移植 ----------

// sync 快照 → 类型化房间列表 + worker_tree + 邀请 + 静音房间。
// 无名房命名优先级 = m.direct 对方（member_count<=2）→ 其他成员前 3 个
// （顿号连接）→「（空房间）」；树节点只收 member_count>2 的房间。
export function parseSyncRooms(syncResp: Record<string, Object>, userId: string,
  dmPeers: Record<string, string> | null): ParsedSync {
  const rooms: ParsedRoom[] = [];
  const workerTree: WorkerTeam[] = [];
  const roomsTop: Record<string, Object> | null = recOf(syncResp['rooms']);
  const joinTop: Record<string, Object> | null = roomsTop !== null ? recOf(roomsTop['join']) : null;
  if (joinTop !== null) {
    for (const roomId of Object.keys(joinTop)) {
      const roomData: Record<string, Object> | null = recOf(joinTop[roomId]);
      const stateRec: Record<string, Object> | null = roomData !== null ? recOf(roomData['state']) : null;
      const stateEvents: Object[] | null = stateRec !== null ? arrVal(stateRec['events']) : null;
      const members: Record<string, MemberProfile> = {};
      let name: string = '';
      if (stateEvents !== null) {
        for (const evV of stateEvents) {
          const ev: Record<string, Object> | null = recOf(evV);
          if (ev === null) {
            continue;
          }
          const evType: string = strVal(ev['type'], '');
          const content: Record<string, Object> | null = recOf(ev['content']);
          if (evType === 'm.room.name') {
            name = strVal(content !== null ? content['name'] : undefined, '').trim();
          } else if (evType === 'm.room.member') {
            const mxid: string = strVal(ev['state_key'], '');
            const membership: string = content !== null ? strVal(content['membership'], '') : '';
            if (mxid.length > 0 && membership === 'join') {
              const prof: MemberProfile = {
                displayName: content !== null ? strVal(content['display_name'], '') : '',
                avatarUrl: content !== null ? strVal(content['avatar_url'], '') : ''
              };
              members[mxid] = prof;
            }
          }
        }
      }
      const memberCount: number = Object.keys(members).length;
      // typing 指示：ephemeral m.typing 的 user_ids（去重、排除自己）
      const typingUsers: string[] = [];
      const ephRec: Record<string, Object> | null = roomData !== null ? recOf(roomData['ephemeral']) : null;
      const ephEvents: Object[] | null = ephRec !== null ? arrVal(ephRec['events']) : null;
      if (ephEvents !== null) {
        for (const ephV of ephEvents) {
          const eph: Record<string, Object> | null = recOf(ephV);
          if (eph === null || strVal(eph['type'], '') !== 'm.typing') {
            continue;
          }
          const ephContent: Record<string, Object> | null = recOf(eph['content']);
          const uids: Object[] | null = ephContent !== null ? arrVal(ephContent['user_ids']) : null;
          if (uids !== null) {
            for (const uidV of uids) {
              if (typeof uidV === 'string') {
                const uid: string = uidV as string;
                if (uid !== userId && typingUsers.indexOf(uid) < 0) {
                  typingUsers.push(uid);
                }
              }
            }
          }
        }
      }
      // 最后一条消息（timeline limit=1 恒为该房最新事件）
      let lastTs: number = 0;
      let lastBody: string = '';
      let lastSender: string = '';
      const tlRec: Record<string, Object> | null = roomData !== null ? recOf(roomData['timeline']) : null;
      const tlEvents: Object[] | null = tlRec !== null ? arrVal(tlRec['events']) : null;
      if (tlEvents !== null && tlEvents.length > 0) {
        const lastEv: Record<string, Object> | null = recOf(tlEvents[tlEvents.length - 1]);
        if (lastEv !== null) {
          lastTs = numVal(lastEv['origin_server_ts'], 0);
          const lc: Record<string, Object> | null = recOf(lastEv['content']);
          const msgtype: string = lc !== null ? strVal(lc['msgtype'], '') : '';
          if (strVal(lastEv['type'], '') === 'm.room.message' &&
            (msgtype === 'm.text' || msgtype === 'm.notice' || msgtype === 'm.file' || msgtype === 'm.image')) {
            lastBody = strVal(lc !== null ? lc['body'] : undefined, '').slice(0, 120);
            lastSender = strVal(lastEv['sender'], '');
          }
        }
      }
      // 未读计数（sync unread_notifications：highlight + notification）
      let unread: number = 0;
      let unreadHigh: number = 0;
      const unRec: Record<string, Object> | null = roomData !== null ? recOf(roomData['unread_notifications']) : null;
      if (unRec !== null) {
        unreadHigh = numVal(unRec['highlight_count'], 0);
        unread = numVal(unRec['notification_count'], 0);
      }
      // 无名房间命名优先级：① m.direct 对方（member_count<=2）② 其他成员前 3 个 ③（空房间）
      let nameFallback: boolean = false;
      if (name.length === 0) {
        const peer: string = dmPeers !== null && dmPeers[roomId] !== undefined ? dmPeers[roomId] : '';
        if (peer.length > 0 && peer !== userId && memberCount <= 2) {
          const peerMember: MemberProfile | null = members[peer] !== undefined ? members[peer] : null;
          const localPart: string = peer.replace(/^@+/, '').split(':')[0];
          name = peerMember !== null && peerMember.displayName.length > 0
            ? peerMember.displayName
            : (localPart.length > 0 ? localPart : peer);
        } else {
          const others: string[] = [];
          for (const uid of Object.keys(members)) {
            if (uid !== userId) {
              const m: MemberProfile = members[uid];
              others.push(m.displayName.length > 0 ? m.displayName : uid);
            }
          }
          name = others.length > 0 ? others.slice(0, 3).join('、') : t($r('app.string.at_teams_empty_room'));
        }
        nameFallback = true;
      }
      const room: ParsedRoom = {
        roomId: roomId,
        name: name,
        members: members,
        memberCount: memberCount,
        nameFallback: nameFallback,
        unread: unread,
        unreadHighlight: unreadHigh,
        typing: typingUsers,
        lastTs: lastTs,
        lastBody: lastBody,
        lastSender: lastSender
      };
      if (memberCount > 2) {
        const team: WorkerTeam = {
          teamName: name,
          roomId: roomId,
          workers: buildWorkerGroupsJson(members, userId)
        };
        workerTree.push(team);
      }
      rooms.push(room);
    }
  }
  // 排序：房间（fallback 名靠后 → 名字）；树（空房间队名最后 → 小写名）
  rooms.sort((a: ParsedRoom, b: ParsedRoom): number => {
    if (a.nameFallback !== b.nameFallback) {
      return a.nameFallback ? 1 : -1;
    }
    return a.name.localeCompare(b.name);
  });
  workerTree.sort((a: WorkerTeam, b: WorkerTeam): number => {
    const aEmpty: boolean = a.teamName.length === 0 || a.teamName === t($r('app.string.at_teams_empty_room'));
    const bEmpty: boolean = b.teamName.length === 0 || b.teamName === t($r('app.string.at_teams_empty_room'));
    if (aEmpty !== bEmpty) {
      return aEmpty ? 1 : -1;
    }
    return a.teamName.toLowerCase().localeCompare(b.teamName.toLowerCase());
  });
  // 邀请房间（rooms.invite 段：invite_state 带名字 + 邀请人）
  const invites: ParsedInvite[] = [];
  const inviteTop: Record<string, Object> | null = roomsTop !== null ? recOf(roomsTop['invite']) : null;
  if (inviteTop !== null) {
    for (const roomId of Object.keys(inviteTop)) {
      const roomData: Record<string, Object> | null = recOf(inviteTop[roomId]);
      const isRec: Record<string, Object> | null = roomData !== null ? recOf(roomData['invite_state']) : null;
      const isEvents: Object[] | null = isRec !== null ? arrVal(isRec['events']) : null;
      let invName: string = '';
      let inviter: string = '';
      let inviterTs: number = 0;
      if (isEvents !== null) {
        for (const evV of isEvents) {
          const ev: Record<string, Object> | null = recOf(evV);
          if (ev === null) {
            continue;
          }
          const evType: string = strVal(ev['type'], '');
          const content: Record<string, Object> | null = recOf(ev['content']);
          if (evType === 'm.room.name') {
            invName = strVal(content !== null ? content['name'] : undefined, '').trim();
          } else if (evType === 'm.room.member' &&
            content !== null && strVal(content['membership'], '') === 'invite') {
            inviter = strVal(ev['sender'], '');
            inviterTs = numVal(ev['origin_server_ts'], 0);
          }
        }
      }
      invName = invName.length > 0 ? invName : roomId;
      const inv: ParsedInvite = {
        roomId: roomId,
        name: invName,
        nameFallback: invName.length === 0 || invName === roomId,
        inviter: inviter,
        inviterTs: inviterTs
      };
      invites.push(inv);
    }
  }
  invites.sort((a: ParsedInvite, b: ParsedInvite): number => b.inviterTs - a.inviterTs);
  // 静音房间（account_data m.muted_room 聚合，Element 同款状态源）
  const mutedRooms: string[] = [];
  const acctRec: Record<string, Object> | null = recOf(syncResp['account_data']);
  const acctEvents: Object[] | null = acctRec !== null ? arrVal(acctRec['events']) : null;
  if (acctEvents !== null) {
    for (const evV of acctEvents) {
      const ev: Record<string, Object> | null = recOf(evV);
      if (ev === null || strVal(ev['type'], '') !== 'm.muted_room') {
        continue;
      }
      const content: Record<string, Object> | null = recOf(ev['content']);
      const rid: string = content !== null ? strVal(content['room_id'], '') : '';
      const muted: boolean = content !== null ? boolOf(content, 'muted', false) : false;
      if (rid.length > 0 && muted && mutedRooms.indexOf(rid) < 0) {
        mutedRooms.push(rid);
      }
    }
  }
  const parsed: ParsedSync = {
    rooms: rooms,
    workerTree: workerTree,
    invites: invites,
    mutedRooms: mutedRooms
  };
  return parsed;
}

// ---------- JSON 形状（与插件 FastAPI 响应一致，snake_case） ----------

export function roomToJson(r: ParsedRoom): Record<string, Object> {
  const membersJson: Record<string, Object> = {};
  for (const mxid of Object.keys(r.members)) {
    const p: MemberProfile = r.members[mxid];
    const pm: Record<string, Object> = {
      'display_name': p.displayName,
      'avatar_url': p.avatarUrl
    };
    membersJson[mxid] = pm;
  }
  const entry: Record<string, Object> = {
    'room_id': r.roomId,
    'name': r.name,
    'members': membersJson,
    'member_count': r.memberCount,
    'name_fallback': r.nameFallback,
    'unread': r.unread,
    'unread_highlight': r.unreadHighlight,
    'typing': r.typing,
    'last_ts': r.lastTs,
    'last_body': r.lastBody,
    'last_sender': r.lastSender
  };
  return entry;
}

export function workerTeamToJson(t: WorkerTeam): Record<string, Object> {
  const out: Record<string, Object> = {
    'team_name': t.teamName,
    'room_id': t.roomId,
    'workers': t.workers
  };
  return out;
}

export function roomsPayload(parsed: ParsedSync, userId: string, elapsed: number): Record<string, Object> {
  const roomsJson: Object[] = [];
  for (const r of parsed.rooms) {
    roomsJson.push(roomToJson(r));
  }
  const treeJson: Object[] = [];
  for (const t of parsed.workerTree) {
    treeJson.push(workerTeamToJson(t));
  }
  const invitesJson: Object[] = [];
  for (const inv of parsed.invites) {
    const ij: Record<string, Object> = {
      'room_id': inv.roomId,
      'name': inv.name,
      'name_fallback': inv.nameFallback,
      'inviter': inv.inviter,
      'inviter_ts': inv.inviterTs
    };
    invitesJson.push(ij);
  }
  const out: Record<string, Object> = {
    'ok': true,
    'rooms': roomsJson,
    'invites': invitesJson,
    'muted_rooms': parsed.mutedRooms,
    'user_id': userId,
    'worker_tree': treeJson,
    'elapsed': elapsed
  };
  return out;
}

// ---------- Controller /api/v1/workers 的 team 分组纯核 ----------

// handleTeamsStructure 原 byTeam 分组 + role 映射 + 排序段（原 L838-893）
// 行为保持提取：team 空 →「未分组」；role 映射 team_leader→leader、名字含
// critic→critic、其余 worker；is_self = mxid === userId；worker 按角色秩 +
// 名字小写排序；团队按名字 localeCompare 排序。
export function structureTreeOf(workers: Object[], userId: string): Record<string, Object>[] {
  const byTeam: Record<string, Record<string, Object>[]> = {};
  for (const wV of workers) {
    const w: Record<string, Object> | null = recOf(wV);
    if (w === null) {
      continue;
    }
    const teamRaw: string = strVal(w['team'], '');
    const teamName: string = teamRaw.length > 0 ? teamRaw : t($r('app.string.at_manage_ungrouped'));
    const workerName: string = strVal(w['name'], '');
    const roleRaw: string = strVal(w['role'], 'worker');
    let role: string;
    if (roleRaw === 'team_leader') {
      role = 'leader';
    } else if (workerName.toLowerCase().indexOf('critic') >= 0) {
      role = 'critic';
    } else {
      role = 'worker';
    }
    const mxid: string = strVal(w['matrixUserID'], '');
    const row: Record<string, Object> = {
      'worker_name': workerName,
      'mxid': mxid,
      'role': role,
      'is_self': mxid === userId,
      'phase': strVal(w['phase'], ''),
      'room_id': strVal(w['roomID'], ''),
      'runtime': strVal(w['runtime'], ''),
      'spawns': []
    };
    const existing: Record<string, Object>[] | undefined = byTeam[teamName];
    if (existing !== undefined) {
      existing.push(row);
    } else {
      const fresh: Record<string, Object>[] = [row];
      byTeam[teamName] = fresh;
    }
  }
  const roleOrder: Record<string, number> = { 'leader': 0, 'worker': 1, 'critic': 2 };
  const teamNames: string[] = Object.keys(byTeam);
  for (const tn of teamNames) {
    const ws: Record<string, Object>[] = byTeam[tn];
    ws.sort((x: Record<string, Object>, y: Record<string, Object>): number => {
      const rx: number = roleOrder[strVal(x['role'], '')] !== undefined ? roleOrder[strVal(x['role'], '')] : 3;
      const ry: number = roleOrder[strVal(y['role'], '')] !== undefined ? roleOrder[strVal(y['role'], '')] : 3;
      if (rx !== ry) {
        return rx - ry;
      }
      return strVal(x['worker_name'], '').toLowerCase().localeCompare(strVal(y['worker_name'], '').toLowerCase());
    });
  }
  teamNames.sort((a: string, b: string): number => a.localeCompare(b));
  const newTree: Record<string, Object>[] = [];
  for (const tn of teamNames) {
    const entry: Record<string, Object> = {
      'team_name': tn,
      'workers': byTeam[tn]
    };
    newTree.push(entry);
  }
  return newTree;
}
