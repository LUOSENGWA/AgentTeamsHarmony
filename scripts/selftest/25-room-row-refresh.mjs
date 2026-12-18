/*
 * 聊天房间行刷新/按压不变量（仓内耐久不变量，可长期复跑）。
 *
 * 背景（缺陷）：聊天 tab 房间列表用 ForEach，行 key 原为 `room-${roomId}`；官方语义下
 * 同 key 复用旧组件、不重跑 itemGenerator → 行内 `i.r.*`（未读/预览/时间/名/成员）与
 * `c.pressRoomId` 快照冻结：未读/预览/时间不刷新、按压缩放与点光源不生效（既有缺陷）。
 *
 * 修法（本批）：
 *   - 行 key = 行展示签名 roomKeyOf(c, r)（房间字段 + 派生 + 收藏/展开/主题状态）；
 *     任一展示输入变化 → key 变 → 重建行（ForEach 语义下唯一可靠的刷新途径）。
 *   - 按压反馈移入行组件 RoomRow 的行内 @State（pressTouch + animateTo 收缩/回弹 + 点光源），
 *     不再依赖父级 pressRoomId 状态；长按锚点仍回父级（系统菜单读 lpTargetRoom）。
 *
 * 钉点：
 *   行组件：RoomRow 为 @Component，行内 @State pressed + pressTouch/animateTo + pressEffect；
 *      行渲染用 i.pressed（不读父级 pressRoomId）
 *   旧态清理：旧 pressRoomId 状态/字段/快照已移除（RowBits/RoomList/Sections）
 *   行 key：主列表 ForEach：item=RoomRow({ item: this.rowItemOf(r) })，key=this.roomKeyOf(r)；
 *      分区三处 key=roomKeyOf(s.rowCtx, r)；无 `room-${r.roomId}` 旧 key
 *   签名：roomKeyOf 真执行：同输入稳定；未读/未读高亮/名/时间/正文/发送者/成员表/私聊/收藏/
 *      成员展开/会话灯/项目名/成员 chips/头像堆叠/+N/预览文本与标记/主题 任一变化 → key 变
 *   指纹：hashText 确定性 + 长度前缀 + 异文敏感
 */
import { src, stripTypes, extractFn, makeHolder } from './lib.mjs';

function mustFn(source, name) {
  const f = extractFn(source, name);
  if (f.length === 0) {
    throw new Error(`extractFn: 找不到函数 ${name}`);
  }
  return f;
}

function makeRoomKeyOf() {
  const bits = src('components/chatpane/ChatPaneRowBits.ets');
  const hash = stripTypes(mustFn(bits, 'hashText'));
  const keyFn = stripTypes(mustFn(bits, 'roomKeyOf'));
  return makeHolder([], `${hash}\n${keyFn}\nreturn { roomKeyOf, hashText };`)();
}

function roomOf(patch) {
  const base = {
    roomId: '!r1:ex', name: 'Team A', nameFallback: false, memberCount: 2,
    unread: 0, unreadHighlight: 0, typing: [], lastTs: 1000,
    lastBody: 'hello world', lastSender: '@a:ex', members: { '@a:ex': {}, '@b:ex': {} }
  };
  const out = {};
  for (const k of Object.keys(base)) {
    out[k] = base[k];
  }
  if (patch) {
    for (const k of Object.keys(patch)) {
      out[k] = patch[k];
    }
  }
  return out;
}

// 行上下文桩：state 驱动各派生闭包（真实 ctx 即同形闭包）
function ctxOf(st) {
  const s = st || {};
  return {
    isDark: s.dark === true,
    isDarkNow: () => s.dark === true,
    isDmRoom: () => s.dm === true,
    isFav: () => s.fav === true,
    isMembersOpen: () => s.open === true,
    groupRunning: () => s.running === true,
    dmSessionState: () => (s.session === undefined ? '' : s.session),
    projectNamesOf: () => (s.projects === undefined ? [] : s.projects),
    memberKeys: () => (s.memberKeys === undefined ? ['@a:ex', '@b:ex'] : s.memberKeys),
    memberChipLabel: (m) => `${m}-L${s.chipSuffix === undefined ? '' : s.chipSuffix}`,
    isSelfMxid: () => s.self === true,
    memberStackItems: () => (s.stack === undefined ? [{ mxid: '@a:ex', name: 'A' }] : s.stack),
    memberMore: () => (s.more === undefined ? 0 : s.more),
    roomPreview: () => (s.preview === undefined ? { text: 'preview', marker: '' } : s.preview),
    onOpenRoom: () => {}, onToggleFav: () => {}, onToggleMembers: () => {}, onTouchRow: () => {},
    lpMenu: () => {}
  };
}

export async function run(t) {
  const bits = src('components/chatpane/ChatPaneRowBits.ets');
  const list = src('components/chatpane/ChatPaneRoomList.ets');
  const sections = src('components/chatpane/ChatPaneSections.ets');

  // ── 行组件 RoomRow 行组件（行内按压态） ─────────────────────────
  t.ok('行组件：RoomRow = @Component，行内 @State pressed + pressTouch/animateTo',
    bits.includes('export struct RoomRow') && bits.includes('@State pressed: boolean = false;')
    && bits.includes('pressTouch(this.getUIContext(), e, this.latch, (on: boolean): void => {')
    && bits.includes('this.pressed = on;'));
  t.ok('行组件：行渲染读 i.pressed（缩放/点光源不再依赖父级 pressRoomId）',
    bits.includes('.scale({ x: i.pressed ? PRESS_SCALE : 1, y: i.pressed ? PRESS_SCALE : 1 })')
    && bits.includes('.visualEffect(pressEffect(i.pressed))')
    && !bits.includes('pressRoomId'));
  t.ok('行组件：行触摸：长按锚点回父级 + 按压交行内 handler',
    bits.includes('i.c.onTouchRow(i.r, e);') && bits.includes('i.pressHandler(e);'));
  t.ok('行组件：行条目带按压态与 handler 字段；RoomRow 每次 build 注新条目',
    bits.includes('pressed: boolean = false;')
    && bits.includes('pressHandler: (e: TouchEvent) => void =')
    && bits.includes('it.pressed = this.pressed;') && bits.includes('roomRowView(this.displayItem())'));

  // ── 旧态清理 旧 pressRoomId 状态/字段/快照移除 ─────────────────────
  t.ok('旧态清理：ChatPaneRoomList 无 pressRoomId / pressLatch；行上下文改 isDarkNow 活读',
    !list.includes('pressRoomId') && !list.includes('pressLatch')
    && list.includes('c.isDarkNow = (): boolean => {') && !sections.includes('pressRoomId'));

  // ── 行 key ForEach item/key ──────────────────────────────────────
  t.eq('行 key：主列表两处 ForEach：item=RoomRow({ item: this.rowItemOf(r) })',
    (list.match(/RoomRow\(\{ item: this\.rowItemOf\(r\) \}\)/g) || []).length, 2);
  t.eq('行 key：主列表两处 key = this.roomKeyOf(r)',
    (list.match(/\(r: TeamRoom\): string => this\.roomKeyOf\(r\)/g) || []).length, 2);
  t.ok('行 key：主列表无旧 key（room-${r.roomId}）', !list.includes('room-${r.roomId}'));
  t.eq('行 key：分区三处 ForEach：item=RoomRow({ item: rowItem(s.rowCtx, r) })',
    (sections.match(/RoomRow\(\{ item: rowItem\(s\.rowCtx, r\) \}\)/g) || []).length, 3);
  t.eq('行 key：分区三处 key = roomKeyOf(s.rowCtx, r)（pin/men/fav 前缀保留）',
    [(sections.match(/`pin-\$\{roomKeyOf\(s\.rowCtx, r\)\}`/g) || []).length,
      (sections.match(/`men-\$\{roomKeyOf\(s\.rowCtx, r\)\}`/g) || []).length,
      (sections.match(/`fav-\$\{roomKeyOf\(s\.rowCtx, r\)\}`/g) || []).length].join(','), '1,1,1');
  t.ok('行 key：分区无旧 key（pin-/men-/fav- + roomId）',
    !sections.includes('`pin-${r.roomId}`') && !sections.includes('`men-${r.roomId}`')
    && !sections.includes('`fav-${r.roomId}`'));
  t.ok('行 key：主列表 key 用常驻 keyCtx（闭包活读 @Prop/壳状态）',
    list.includes('private keyCtxOf(): ChatRoomRowCtx') && list.includes('private keyCtx: ChatRoomRowCtx | null = null;')
    && list.includes('return `room-${roomKeyOf(this.keyCtxOf(), r)}`;'));

  // ── 签名 roomKeyOf 真执行 ──────────────────────────────────────
  const { roomKeyOf, hashText } = makeRoomKeyOf();
  const k0 = roomKeyOf(ctxOf({}), roomOf(null));
  t.ok('签名：同输入 key 稳定（两次一致，含 roomId 前缀语义）',
    typeof k0 === 'string' && k0.length > 0 && k0 === roomKeyOf(ctxOf({}), roomOf(null)));
  const muts = [
    ['未读', roomOf({ unread: 3 }), {}],
    ['未读高亮', roomOf({ unreadHighlight: 2 }), {}],
    ['房名', roomOf({ name: 'Team B' }), {}],
    ['时间', roomOf({ lastTs: 2000 }), {}],
    ['末条正文', roomOf({ lastBody: 'changed' }), {}],
    ['末条发送者', roomOf({ lastSender: '@c:ex' }), {}],
    ['成员表', roomOf({ members: { '@a:ex': {}, '@c:ex': {} } }), {}],
    ['成员数', roomOf({ memberCount: 5 }), {}],
    ['私聊判定', roomOf(null), { dm: true }],
    ['收藏', roomOf(null), { fav: true }],
    ['成员展开', roomOf(null), { open: true }],
    ['会话运行灯', roomOf(null), { running: true }],
    ['会话三态', roomOf(null), { session: 'running' }],
    ['项目名', roomOf(null), { projects: ['P1'] }],
    ['成员 chips', roomOf(null), { memberKeys: ['@a:ex'] }],
    ['成员 chip 文案', roomOf(null), { chipSuffix: 'x' }],
    ['头像堆叠', roomOf(null), { stack: [{ mxid: '@a:ex', name: 'A2' }] }],
    ['+N', roomOf(null), { more: 2 }],
    ['预览文本', roomOf(null), { preview: { text: 'preview2', marker: '' } }],
    ['预览媒体标记', roomOf(null), { preview: { text: 'preview', marker: 'img' } }],
    ['主题深浅', roomOf(null), { dark: true }],
    ['名回退标记', roomOf({ nameFallback: true }), {}]
  ];
  const same = muts.filter(([, r, s]) => roomKeyOf(ctxOf(s), r) === k0).map(([n]) => n);
  t.eq('签名：22 个展示输入任一变化 → key 必变（未变项=缺失）', same, []);
  t.ok('签名：签名含全部类别（未读/时间/成员/收藏/展开/灯/预览/主题；≥20 段）',
    k0.split('|').length >= 20);

  // ── 指纹 hashText ──────────────────────────────────────────────
  t.ok('指纹：hashText 确定性 + 长度前缀',
    hashText('abc') === hashText('abc') && hashText('abc').startsWith('3:'));
  t.ok('指纹：hashText 异文敏感（长度同/不同都变）',
    hashText('abc') !== hashText('abd') && hashText('abc') !== hashText('abcd'));
  t.ok('指纹：roomKeyOf 对正文用指纹（不把正文原文拼进 key）',
    !k0.includes('hello world'));

  // ── 行组件与旧 builder 清理 ──────────────────────────────────
  t.ok('行组件：roomRow 旧 @Builder 已改为 roomRowView（非导出）+ RoomRow',
    bits.includes('function roomRowView(i: ChatRowItem)') && !bits.includes('export function roomRow('));
  t.ok('行组件：行渲染仍走 groupRow/dmRow 双形态 + 长按菜单绑定保留',
    bits.includes('if (i.c.isDmRoom(i.r)) {') && bits.includes('.bindContextMenu(i.c.lpMenu, ResponseType.LongPress, contextMenuOptions())'));
}
