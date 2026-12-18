/*
 * 聊天 Tab 列表派生（自 ChatPane.ets 拆出）：
 * 筛选/排序/分区/计数/私聊角色桶/行纯派生（会话灯/预览/成员）。
 * 纯计算无状态写入：壳每次 build 与每次行级回调调用时以当前 state 快照构造
 * （derive() 工厂在壳内），方法体与壳原私有方法逐字一致（字段同名 this.* 不变）。
 */
import { t, tf } from '../../services/I18n';
import { TeamRoom, lastBodyPreview, RoomPreview } from '../../services/AtData';
import { senderShortName } from '../../services/AtChat';
import { WorkerSessionStates, getStates } from '../../services/AtWorkerSession';
import { getUserId } from '../../services/AtLive';
import { DmRoleChip, MemberStackItem } from './ChatPaneRoomList';

export class ChatPaneDerive {
  rooms: TeamRoom[] = [];
  favorites: string[] = [];
  pinned: string[] = [];
  filter: number = 0;
  sortByTime: boolean = true;
  dmRole: string = 'all';
  sessionStates: WorkerSessionStates = getStates();
  projectNames: Record<string, string[]> = {};

  // —— 派生结果缓存（性能）——
  // 壳 ChatPane.derive() 复用一个快照实例（输入换引用才重算），而行业务回调会在
  // 一次列表刷新里反复读同一派生值（如 roomPreview 每行 3~4 次、memberStackItems 2 次）：
  // 结果缓存把 O(n) 过滤/排序与逐行正则/成员遍历压到每个快照各算一次；
  // 输入变更时壳调 invalidateDerived() 整体作废（快照不可变，无脏读窗口）。
  // 缓存键假设（AtLive 现状，不可变更新）：房间对象及其 lastBody / members 字段一经发布
  // 不再就地改写——房间更新（preview/typing/unread/patchRoomMeta）都新建 TeamRoom（新 lastBody
  // 字符串 / 新 members 对象）并替换数组；favorites/pinned/projectNames/sessionStates 同样换引用。
  // 若后续引入就地 mutate（如 members[..]=.. 或改 r.lastBody），必须同时换引用或清缓存，
  // 否则 preview/stack/more 的 (roomId, 字段引用/值) 命中会读到旧值——roomPreview 另以
  // lastBody 字符串相等做第二判据，members 两处仅比较对象引用。
  private mainCache: TeamRoom[] | null = null;
  private baseDmsCache: TeamRoom[] | null = null;
  private pinnedCache: TeamRoom[] | null = null;
  private mentionCache: TeamRoom[] | null = null;
  private favCache: TeamRoom[] | null = null;
  private chipsCache: DmRoleChip[] | null = null;
  private totalUnreadCache: number = -1;
  private groupCountCache: number = -1;
  private dmCountCache: number = -1;
  private roleMapCache: boolean | null = null;
  private previewCache: Map<string, RoomPreview> = new Map<string, RoomPreview>();
  private previewBody: Map<string, string> = new Map<string, string>();
  private stackCache: Map<string, MemberStackItem[]> = new Map<string, MemberStackItem[]>();
  private stackMembers: Map<string, Record<string, Object>> = new Map<string, Record<string, Object>>();
  private moreCache: Map<string, number> = new Map<string, number>();
  private moreMembers: Map<string, Record<string, Object>> = new Map<string, Record<string, Object>>();

  // 输入（rooms/favorites/pinned/filter/sortByTime/dmRole/sessionStates/projectNames）变更后清缓存
  invalidateDerived(): void {
    this.mainCache = null;
    this.baseDmsCache = null;
    this.pinnedCache = null;
    this.mentionCache = null;
    this.favCache = null;
    this.chipsCache = null;
    this.totalUnreadCache = -1;
    this.groupCountCache = -1;
    this.dmCountCache = -1;
    this.roleMapCache = null;
    this.previewCache.clear();
    this.previewBody.clear();
    this.stackCache.clear();
    this.stackMembers.clear();
    this.moreCache.clear();
    this.moreMembers.clear();
  }

  isDmRoom(r: TeamRoom): boolean {
    return r.memberCount <= 2;
  }

  // 筛选徽标计数（Web 筛选段同款：群/私聊计数 = 主列表量，
  // 剔除置顶/收藏与 @提及——它们单列置顶分区，不在主列表重复）
  groupCount(): number {
    if (this.groupCountCache >= 0) {
      return this.groupCountCache;
    }
    const favs: string[] = this.favorites;
    const pins: string[] = this.pinned;
    let n: number = 0;
    for (const r of this.rooms) {
      if (pins.indexOf(r.roomId) < 0 && favs.indexOf(r.roomId) < 0 && r.unreadHighlight <= 0 &&
        !this.isDmRoom(r)) {
        n++;
      }
    }
    this.groupCountCache = n;
    return n;
  }

  dmCount(): number {
    if (this.dmCountCache >= 0) {
      return this.dmCountCache;
    }
    const favs: string[] = this.favorites;
    const pins: string[] = this.pinned;
    let n: number = 0;
    for (const r of this.rooms) {
      if (pins.indexOf(r.roomId) < 0 && favs.indexOf(r.roomId) < 0 && r.unreadHighlight <= 0 &&
        this.isDmRoom(r)) {
        n++;
      }
    }
    this.dmCountCache = n;
    return n;
  }

  totalUnread(): number {
    if (this.totalUnreadCache >= 0) {
      return this.totalUnreadCache;
    }
    let n: number = 0;
    for (const r of this.rooms) {
      n += r.unread > r.unreadHighlight ? r.unread : r.unreadHighlight;
    }
    this.totalUnreadCache = n;
    return n;
  }

  // 房间排序（Web sortRooms 同口径：recent=最后消息新到旧 / name=名称 A-Z；
  // 主列表、收藏区、@提及区共用）
  applySort(list: TeamRoom[]): TeamRoom[] {
    const out: TeamRoom[] = [];
    for (const r of list) {
      out.push(r);
    }
    if (this.sortByTime) {
      out.sort((a: TeamRoom, b: TeamRoom): number => b.lastTs - a.lastTs);
    } else {
      out.sort((a: TeamRoom, b: TeamRoom): number => a.name.localeCompare(b.name));
    }
    return out;
  }

  // 主列表（筛选 + 排序 + 摘出 @提及与置顶/收藏；私聊视图叠加角色筛选）
  mainRooms(): TeamRoom[] {
    if (this.mainCache !== null) {
      return this.mainCache;
    }
    const out: TeamRoom[] = this.computeMainRooms();
    this.mainCache = out;
    return out;
  }

  private computeMainRooms(): TeamRoom[] {
    const f: number = this.filter;
    if (f === 2) {
      return this.applyDmRoleFilter(this.baseDms());
    }
    const favs: string[] = this.favorites;
    const pins: string[] = this.pinned;
    const out: TeamRoom[] = [];
    for (const r of this.rooms) {
      if (r.unreadHighlight > 0 || pins.indexOf(r.roomId) >= 0 || favs.indexOf(r.roomId) >= 0) {
        continue;
      }
      if (f === 1 && !this.isDmRoom(r)) {
        out.push(r);
      } else if (f === 0) {
        out.push(r);
      }
    }
    return this.applySort(out);
  }

  // 私聊基底（1:1 房 + 摘出 @提及与置顶/收藏 + 排序；未叠角色筛选——
  // chips 计数与回退判定须用未筛选全量，Web dms 同位）
  baseDms(): TeamRoom[] {
    if (this.baseDmsCache !== null) {
      return this.baseDmsCache;
    }
    const favs: string[] = this.favorites;
    const pins: string[] = this.pinned;
    const out: TeamRoom[] = [];
    for (const r of this.rooms) {
      if (r.unreadHighlight > 0 || pins.indexOf(r.roomId) >= 0 ||
        favs.indexOf(r.roomId) >= 0 || !this.isDmRoom(r)) {
        continue;
      }
      out.push(r);
    }
    const sorted: TeamRoom[] = this.applySort(out);
    this.baseDmsCache = sorted;
    return sorted;
  }

  // 私聊角色筛选（Web dmRoleFiltered 同口径：'all'=全量；所选角色桶=桶内房）
  applyDmRoleFilter(dms: TeamRoom[]): TeamRoom[] {
    const role: string = this.effectiveDmRole(dms);
    if (role === 'all') {
      return dms;
    }
    const roles: Record<string, string> = this.sessionStates.roleByMxid;
    const out: TeamRoom[] = [];
    for (const r of dms) {
      if (this.dmRoleBucketOf(this.dmOtherMxid(r), roles) === role) {
        out.push(r);
      }
    }
    return out;
  }

  // 所选角色桶消失（刷新后该角色无私聊/映射失效）→ 静默回 'all'
  //（ArkTS 无 effect 钩子，等价于 Web 的自动回退 effect，防筛选卡死在空桶）
  effectiveDmRole(dms: TeamRoom[]): string {
    const role: string = this.dmRole;
    if (role === 'all') {
      return 'all';
    }
    const roles: Record<string, string> = this.sessionStates.roleByMxid;
    for (const r of dms) {
      if (this.dmRoleBucketOf(this.dmOtherMxid(r), roles) === role) {
        return role;
      }
    }
    return 'all';
  }

  // DM 房对方 mxid（Web dmOtherMxid：members 里首个非自己 key；空=''）
  dmOtherMxid(r: TeamRoom): string {
    const self: string = getUserId();
    const keys: string[] = Object.keys(r.members);
    for (const k of keys) {
      if (k !== self) {
        return k;
      }
    }
    return '';
  }

  // 对方角色桶（Web 同判据：映射值 Leader/Worker/Manager 原样，其余归 other；
  // 映射表由调用方提局部传入——循环内不读 state 变量）
  dmRoleBucketOf(mxid: string, roles: Record<string, string>): string {
    if (mxid.length === 0) {
      return 'other';
    }
    const role: string | undefined = roles[mxid];
    if (role === 'Leader' || role === 'Worker' || role === 'Manager') {
      return role;
    }
    return 'other';
  }

  // 有角色映射才出 chips（Web：无 L1 管理数据自动退扁平列表）
  hasRoleMapping(): boolean {
    if (this.roleMapCache !== null) {
      return this.roleMapCache;
    }
    const has: boolean = Object.keys(this.sessionStates.roleByMxid).length > 0;
    this.roleMapCache = has;
    return has;
  }

  // chips 行数据（Web 同序：全部（n）恒在 + Leader/Worker/Manager/其他 非空桶）
  dmRoleChips(): DmRoleChip[] {
    if (this.chipsCache !== null) {
      return this.chipsCache;
    }
    const dms: TeamRoom[] = this.baseDms();
    const roles: Record<string, string> = this.sessionStates.roleByMxid;
    const all: DmRoleChip = new DmRoleChip();
    all.key = 'all';
    all.label = t($r('app.string.common_all'));
    all.count = dms.length;
    const chips: DmRoleChip[] = [all];
    const order: string[] = ['Leader', 'Worker', 'Manager', 'other'];
    for (const k of order) {
      let n: number = 0;
      for (const r of dms) {
        if (this.dmRoleBucketOf(this.dmOtherMxid(r), roles) === k) {
          n++;
        }
      }
      if (n > 0) {
        const c: DmRoleChip = new DmRoleChip();
        c.key = k;
        c.label = this.dmRoleLabel(k);
        c.count = n;
        chips.push(c);
      }
    }
    this.chipsCache = chips;
    return chips;
  }

  // Leader/Worker/Manager Web 亦不翻译；other=其他
  dmRoleLabel(key: string): string {
    return key === 'other' ? t($r('app.string.at_chat_role_other')) : key;
  }

  // @提及区（Web mentionRoomsForFilter：unreadHighlight>0 且未置顶/收藏；
  // 随群/私聊筛选；排序与主列表共用；无高亮整体隐藏不占位）
  mentionRooms(): TeamRoom[] {
    if (this.mentionCache !== null) {
      return this.mentionCache;
    }
    const f: number = this.filter;
    const favs: string[] = this.favorites;
    const pins: string[] = this.pinned;
    const out: TeamRoom[] = [];
    for (const r of this.rooms) {
      if (r.unreadHighlight <= 0 || pins.indexOf(r.roomId) >= 0 || favs.indexOf(r.roomId) >= 0) {
        continue;
      }
      if (f === 1 && this.isDmRoom(r)) {
        continue;
      }
      if (f === 2 && !this.isDmRoom(r)) {
        continue;
      }
      out.push(r);
    }
    const sorted: TeamRoom[] = this.applySort(out);
    this.mentionCache = sorted;
    return sorted;
  }

  // 置顶区（置顶房随群/私聊筛选；排序与主列表共用；客户端本地偏好）
  pinnedRoomsForFilter(): TeamRoom[] {
    if (this.pinnedCache !== null) {
      return this.pinnedCache;
    }
    const f: number = this.filter;
    const pins: string[] = this.pinned;
    const out: TeamRoom[] = [];
    for (const r of this.rooms) {
      if (pins.indexOf(r.roomId) < 0) {
        continue;
      }
      if (f === 1 && this.isDmRoom(r)) {
        continue;
      }
      if (f === 2 && !this.isDmRoom(r)) {
        continue;
      }
      out.push(r);
    }
    const sorted: TeamRoom[] = this.applySort(out);
    this.pinnedCache = sorted;
    return sorted;
  }

  // 收藏区（Web favRoomsForFilter：收藏房随群/私聊筛选；排序与主列表共用）
  favRoomsForFilter(): TeamRoom[] {
    if (this.favCache !== null) {
      return this.favCache;
    }
    const f: number = this.filter;
    const favs: string[] = this.favorites;
    const pins: string[] = this.pinned;
    const out: TeamRoom[] = [];
    for (const r of this.rooms) {
      if (favs.indexOf(r.roomId) < 0 || pins.indexOf(r.roomId) >= 0) {
        continue;
      }
      if (f === 1 && this.isDmRoom(r)) {
        continue;
      }
      if (f === 2 && !this.isDmRoom(r)) {
        continue;
      }
      out.push(r);
    }
    const sorted: TeamRoom[] = this.applySort(out);
    this.favCache = sorted;
    return sorted;
  }

  // 群卡会话灯（Web GroupCard 同判据：房内 worker 在打字 ⇒ running；人类打字不显）
  groupRunning(r: TeamRoom): boolean {
    const mxids: string[] = this.sessionStates.workerMxids;
    for (const w of mxids) {
      if (r.typing.indexOf(w) >= 0) {
        return true;
      }
    }
    return false;
  }

  // DM 卡会话灯（Web DmCard：workerSessionByRoom[roomId]；''=无灯）
  dmSessionState(r: TeamRoom): string {
    const v: string | undefined = this.sessionStates.byRoomState[r.roomId];
    return v !== undefined && v !== null ? v : '';
  }

  // 最后消息预览（Web lastBodyPreview：空白压缩 + 媒体标记 + 72 字截断）
  roomPreview(r: TeamRoom): RoomPreview {
    // 每行会多次取预览（媒体标记 + 文本各读一次）：按 roomId + lastBody 缓存，
    // 避免同一行更新时重复跑空白压缩/媒体正则
    const body: string = r.lastBody;
    const prevBody: string | undefined = this.previewBody.get(r.roomId);
    if (prevBody !== undefined && prevBody === body) {
      const hit: RoomPreview | undefined = this.previewCache.get(r.roomId);
      if (hit !== undefined) {
        return hit;
      }
    }
    const out: RoomPreview = lastBodyPreview(body);
    this.previewBody.set(r.roomId, body);
    this.previewCache.set(r.roomId, out);
    return out;
  }

  // 群卡成员头像堆叠（Web GroupCard 右侧：前 3 + N；成员表空=不显）
  memberStackItems(r: TeamRoom): MemberStackItem[] {
    const prevMembers: Record<string, Object> | undefined = this.stackMembers.get(r.roomId);
    if (prevMembers !== undefined && prevMembers === r.members) {
      const hit: MemberStackItem[] | undefined = this.stackCache.get(r.roomId);
      if (hit !== undefined) {
        return hit;
      }
    }
    const out: MemberStackItem[] = [];
    const keys: string[] = Object.keys(r.members);
    for (let i = 0; i < keys.length && out.length < 3; i++) {
      const k: string = keys[i];
      const it: MemberStackItem = new MemberStackItem();
      it.mxid = k;
      it.name = senderShortName(k, r.members);
      out.push(it);
    }
    this.stackMembers.set(r.roomId, r.members);
    this.stackCache.set(r.roomId, out);
    return out;
  }

  memberMore(r: TeamRoom): number {
    const prevMembers: Record<string, Object> | undefined = this.moreMembers.get(r.roomId);
    if (prevMembers !== undefined && prevMembers === r.members) {
      const hit: number | undefined = this.moreCache.get(r.roomId);
      if (hit !== undefined) {
        return hit;
      }
    }
    const n: number = Object.keys(r.members).length;
    const more: number = n > 3 ? n - 3 : 0;
    this.moreMembers.set(r.roomId, r.members);
    this.moreCache.set(r.roomId, more);
    return more;
  }

  // 房间卡项目名（无匹配=空数组=不占行）
  projectNamesOf(r: TeamRoom): string[] {
    const v: string[] | undefined = this.projectNames[r.roomId];
    return v !== undefined ? v : [];
  }

  memberKeys(r: TeamRoom): string[] {
    return Object.keys(r.members);
  }

  // 自己判定（chips（我）/ DM 对方 mxid 同源 getUserId）
  isSelfMxid(mxid: string): boolean {
    return mxid.length > 0 && mxid === getUserId();
  }

  // 成员 chip 文案（显示名 + 自己带（我）；senderShortName 与成员面板同源）
  memberChipLabel(mxid: string, r: TeamRoom): string {
    const base: string = senderShortName(mxid, r.members);
    return this.isSelfMxid(mxid) ? tf($r('app.string.at_chat_me_suffix'), base) : base;
  }
}
