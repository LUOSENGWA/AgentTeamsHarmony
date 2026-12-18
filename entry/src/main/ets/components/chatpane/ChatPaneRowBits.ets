/*
 * 聊天 Tab 房间行渲染（自 ChatPaneRoomList.ets 拆出）：
 * ChatRowItem 行条目 + RoomRow 行组件（群行/DM 行双形态：成员 tag/chips、头像堆叠、预览行、收藏星键）。
 * 按压反馈（PressFx）在行组件内以 @State 驱动（与父级状态解耦）；长按系统上下文菜单
 * （lpMenu = 无参 CustomBuilder，见 ChatPaneRoomMenu）；行上下文 ChatRoomRowCtx 由
 * ChatPaneRoomList 构建（闭包返回壳活状态）。
 * 数据刷新契约：ForEach 同 key 复用旧组件、不重跑 itemGenerator（行内数据会冻结）→
 * 父级把「行展示签名」（roomKeyOf）编进行 key：未读/预览/时间/成员/收藏/展开/会话灯/主题
 * 任一变化 key 即变 → 重建 RoomRow；按压态属行内瞬时态，不进 key。
 */
import { uiMaterial, LengthMetrics } from '@kit.ArkUI';
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { TeamRoom, RoomPreview, formatChatTime, dmRoomDisplayName } from '../../services/AtData';
import { PRESS_SCALE, pressEffect, PressLatch, pressTouch } from '../../theme/PressFx';
import { contextMenuOptions } from '../../theme/MenuMaterial';
import { WorkerSessionDot } from '../WorkerSessionDot';
import { stripColor, avatarInitial } from '../ChatRoomData';
import { ChatRoomRowCtx, MemberStackItem } from './ChatPaneRoomList';

// 行条目（房间 + 共享行上下文；行 builder 收单参对象 = 按引用传递）
export class ChatRowItem {
  r: TeamRoom;
  c: ChatRoomRowCtx = new ChatRoomRowCtx();
  // 行内按压态 / 按压触摸回调：由 RoomRow 在每次 build 注入（行内 @State 驱动）
  pressed: boolean = false;
  pressHandler: (e: TouchEvent) => void = (e: TouchEvent): void => {};

  constructor(room: TeamRoom, ctx: ChatRoomRowCtx) {
    this.r = room;
    this.c = ctx;
  }
}

// 行组件默认空条目（@Component 字段初值；真实条目由父级 key 重建时传入）
function emptyRowItem(): ChatRowItem {
  const r: TeamRoom = {
    roomId: '', name: '', nameFallback: false, memberCount: 0, unread: 0, unreadHighlight: 0,
    typing: [], lastTs: 0, lastBody: '', lastSender: '', members: {}
  };
  return new ChatRowItem(r, new ChatRoomRowCtx());
}

// 文本指纹（长度 + 31 进制折值）：签名/缓存判定用，不存原文
function hashText(s: string): string {
  let h: number = 0;
  for (let i = 0; i < s.length; i++) {
    h = (h * 31 + s.charCodeAt(i)) | 0;
  }
  return `${s.length}:${h}`;
}

// 行展示签名（编进 ForEach key）：把行内渲染依赖的「房间快照 + 派生/状态」全部纳入——
// 房间字段（名/未读/时间/末条 body 指纹/成员表/成员数）+ 派生（私聊判定/会话灯/项目名/
// 成员 chips/头像堆叠/+N/预览文本与媒体标记）+ 状态（收藏/成员展开/主题深浅）。
// 只读当前值（父级新房间对象 + 活闭包），不读行内旧快照；按压态不进签名。
export function roomKeyOf(c: ChatRoomRowCtx, r: TeamRoom): string {
  const preview: RoomPreview = c.roomPreview(r);
  const stack: MemberStackItem[] = c.memberStackItems(r);
  const stackParts: string[] = [];
  for (const m of stack) {
    stackParts.push(`${m.mxid}:${m.name}`);
  }
  const memberKeys: string[] = c.memberKeys(r);
  const chipParts: string[] = [];
  for (const k of memberKeys) {
    chipParts.push(`${k}:${c.memberChipLabel(k, r)}`);
  }
  const projects: string[] = c.projectNamesOf(r);
  return [
    r.roomId, r.name, r.nameFallback ? '1' : '0', `${r.memberCount}`,
    `${r.unread}`, `${r.unreadHighlight}`, `${r.lastTs}`,
    hashText(r.lastBody), hashText(r.lastSender), Object.keys(r.members).join(','),
    c.isDmRoom(r) ? 'd' : 'g',
    c.isFav(r.roomId) ? 'f' : '-',
    c.isMembersOpen(r.roomId) ? 'o' : '-',
    c.groupRunning(r) ? 'r' : '-',
    c.dmSessionState(r),
    projects.join(','), chipParts.join(','), stackParts.join(','), `${c.memberMore(r)}`,
    hashText(preview.text), preview.marker,
    c.isDarkNow() ? '1' : '0'
  ].join('|');
}

// 行条目构建（主列表/分区共用同一行上下文）
export function rowItem(c: ChatRoomRowCtx, r: TeamRoom): ChatRowItem {
  return new ChatRowItem(r, c);
}

// DM 行「最后消息 {时间}」的时间文案：空 ts 显破折号；只格式化一次
// （原模板里 formatChatTime 被调两次：条件判定 + 插值）
function lastMsgTimeText(ts: number): string {
  const label: string = formatChatTime(ts);
  return label.length > 0 ? label : '—';
}

class StarKeyParam {
  roomId: string = '';
  active: boolean = false;
  size: number = 15;
  onTap: () => void = (): void => {};
}

// 房间行组件（Web GroupCard / DmCard 双形态；行尾共享 未读徽标 + ⋯ 菜单）
// 按压反馈 = 行内 @State（pressTouch → animateTo 收缩 90ms / 抬手弹性回弹 + 点光源）；
// 父级不持按压态、不因按压重排整列。数据/派生/主题变化由父级 key（roomKeyOf）重建本组件。
@Component
export struct RoomRow {
  item: ChatRowItem = emptyRowItem();
  @State pressed: boolean = false;
  private latch: PressLatch = new PressLatch();

  private displayItem(): ChatRowItem {
    const it: ChatRowItem = new ChatRowItem(this.item.r, this.item.c);
    it.pressed = this.pressed;
    it.pressHandler = (e: TouchEvent): void => {
      pressTouch(this.getUIContext(), e, this.latch, (on: boolean): void => {
        this.pressed = on;
      });
    };
    return it;
  }

  build() {
    roomRowView(this.displayItem())
  }
}

// 行条目 → 群行 / DM 行分发（Web GroupCard / DmCard 双形态）
@Builder
function roomRowView(i: ChatRowItem) {
  if (i.c.isDmRoom(i.r)) {
    dmRow(i)
  } else {
    groupRow(i)
  }
}

// 群卡行：名称行（名 + worker running 灯 + 时间）/ 预览行（媒体标记 + 72 字）/ 右侧 3+N 头像堆叠
// 行长按 = 置顶/收藏/免打扰/详情 菜单（系统 bindContextMenu）；按压 = PressFx 缩放
@Builder
export function groupRow(i: ChatRowItem) {
  Row() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        Text(avatarInitial(i.r.name))
          .fontSize(16)
          .fontColor(Color.White)
      }
      .width(42)
      .height(42)
      .borderRadius(21)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(stripColor(i.r.roomId))
      // 未读徽标：头像左上角（@提及红 / 普通灰；>99 收 99+）
      if (i.r.unread > 0) {
        Text(i.r.unread > 99 ? '99+' : `${i.r.unread}`)
          .fontSize(10.5)
          .fontColor(Color.White)
          .backgroundColor(i.r.unreadHighlight > 0 ? '#f5222d' : '#bfbfbf')
          .borderRadius(9)
          .height(18)
          .padding({ left: 6, right: 6 })
          .offset({ x: -8, y: -7 })
      }
    }
    Column() {
      Row() {
        Text(i.r.name)
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (i.c.groupRunning(i.r)) {
          WorkerSessionDot({
            state: 'running',
            dotSize: 8,
            ring: i.c.isDark ? '#1a1a1a' : '#ffffff'
          })
            .margin({ left: 6 })
        }
        starKey({
          roomId: i.r.roomId,
          active: i.c.isFav(i.r.roomId),
          size: 15,
          onTap: (): void => {
            i.c.onToggleFav(i.r.roomId);
          }
        })
      }
      .alignItems(VerticalAlign.Center)
      .width('100%')
      // 项目名行（Web 同构：FolderIcon10 + 项目名「、」连排；无项目不占行）
      if (i.c.projectNamesOf(i.r).length > 0) {
        Row() {
          Image($r('app.media.folder'))
            .width(10)
            .height(10)
            .fillColor($r('app.color.text_secondary'))
            .margin({ right: 3 })
          Text(i.c.projectNamesOf(i.r).join('、'))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .alignItems(VerticalAlign.Top)
        .width('100%')
        .margin({ top: 2 })
      }
      // 「N 人 ▾」tag 兼作成员列表开关（Web P8b 同语义，默认收起）
      memberTagRow(i)
      previewRow(i)
      if (i.c.isMembersOpen(i.r.roomId)) {
        memberChipsRow(i)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .margin({ left: 10 })
    .layoutWeight(1)
    // 行尾纵列：时间 + 成员头像堆叠纵向堆叠（右对齐）——群名行让出整行宽度给 2 行换行，
    // 时间不再与群名挤同一行
    Column() {
      Text(formatChatTime(i.r.lastTs))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
      memberStack(i)
    }
    .alignItems(HorizontalAlign.End)
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
  .padding({ left: UiTokens.pageHMargin + 4, right: UiTokens.pageHMargin + 4, top: 5, bottom: 5 })
  .scale({ x: i.pressed ? PRESS_SCALE : 1, y: i.pressed ? PRESS_SCALE : 1 })
  .visualEffect(pressEffect(i.pressed))
  .onTouch((e: TouchEvent): void => {
    // 长按锚点仍回父级（系统菜单打开时读）；按压收缩/回弹由行内 @State 驱动
    i.c.onTouchRow(i.r, e);
    i.pressHandler(e);
  })
  .onClick((): void => {
    i.c.onOpenRoom(i.r.roomId);
  })
  // 长按 = 系统上下文菜单（手指位弹出、沉浸光感材质、框架手势排他：
  // 长按成菜单后抬手不再触发 onClick 进房；短按放行走 onClick）
  .bindContextMenu(i.c.lpMenu, ResponseType.LongPress, contextMenuOptions())
}

// 「N 人 ▾/▴」成员开关 tag（Web antd.Tag 同位；点击展开/收起成员 chips）：
// 展开态由宿主状态派生（isMembersOpen），本 tag 只是瞬时触发 → 真按钮
@Builder
export function memberTagRow(i: ChatRowItem) {
  Row() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 4 }) {
        Text(`${i.r.memberCount} ${t($r('app.string.at_chat_people'))}`)
        Image($r('app.media.chevron_down'))
          .width(12).height(12).fillColor($r('app.color.text_secondary'))
          .rotate({ angle: i.c.isMembersOpen(i.r.roomId) ? 180 : 0 })
      }
    }
    .height(20)
    .padding({ left: 8, right: 8 })
    .borderRadius(10)
    .backgroundColor($r('app.color.card_glass'))
    .onClick((): void => {
      i.c.onToggleMembers(i.r.roomId);
    })
  }
  .width('100%')
  .margin({ top: 4 })
}

// 成员 chips（展开态渲染；自绘仅展示——DM 任务发起入口缺失不造半截，
// 非自己成员带消息角标示意，与 Web 行视觉同构）
@Builder
export function memberChipsRow(i: ChatRowItem) {
  Flex({
    direction: FlexDirection.Row,
    wrap: FlexWrap.Wrap,
    space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) }
  }) {
    ForEach(i.c.memberKeys(i.r), (mxid: string): void => {
      Row() {
        Text(i.c.memberChipLabel(mxid, i.r))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
        if (!i.c.isSelfMxid(mxid)) {
          Image($r('app.media.message_square'))
            .width(10)
            .height(10)
            .fillColor($r('app.color.text_tertiary'))
            .margin({ left: 3 })
        }
      }
      .alignItems(VerticalAlign.Center)
      .padding({ left: 8, right: 8, top: 2, bottom: 2 })
      .borderRadius(10)
      .backgroundColor($r('app.color.card_glass'))
    }, (mxid: string): string => mxid)
  }
  .width('100%')
  .margin({ top: 8 })
}

// DM 卡行：名称行（名 + 会话三态灯，无时间）/ 第二行「最后消息 {时间} {标记}{文本}」
// 行长按/按压契约与群行同（见 groupRow）
@Builder
export function dmRow(i: ChatRowItem) {
  Row() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        Text(avatarInitial(i.r.name))
          .fontSize(16)
          .fontColor(Color.White)
      }
      .width(42)
      .height(42)
      .borderRadius(21)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(stripColor(i.r.roomId))
      if (i.r.unread > 0) {
        Text(i.r.unread > 99 ? '99+' : `${i.r.unread}`)
          .fontSize(10.5)
          .fontColor(Color.White)
          .backgroundColor(i.r.unreadHighlight > 0 ? '#f5222d' : '#bfbfbf')
          .borderRadius(9)
          .height(18)
          .padding({ left: 6, right: 6 })
          .offset({ x: -8, y: -7 })
      }
    }
    Column() {
      Row() {
        Text(dmRoomDisplayName(i.r))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (i.c.dmSessionState(i.r).length > 0) {
          WorkerSessionDot({
            state: i.c.dmSessionState(i.r),
            dotSize: 8,
            ring: i.c.isDark ? '#1a1a1a' : '#ffffff'
          })
            .margin({ left: 6 })
        }
        starKey({
          roomId: i.r.roomId,
          active: i.c.isFav(i.r.roomId),
          size: 14,
          onTap: (): void => {
            i.c.onToggleFav(i.r.roomId);
          }
        })
      }
      .alignItems(VerticalAlign.Center)
      .width('100%')
      Row() {
        Text(`${t($r('app.string.at_chat_last_msg'))} ${lastMsgTimeText(i.r.lastTs)}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: '42%' })
          .margin({ right: 4 })
        if (i.c.roomPreview(i.r).marker === 'img') {
          Image($r('app.media.image'))
            .width(11)
            .height(11)
            .fillColor($r('app.color.text_secondary'))
            .margin({ right: 3 })
        } else if (i.c.roomPreview(i.r).marker === 'file') {
          Image($r('app.media.file'))
            .width(11)
            .height(11)
            .fillColor($r('app.color.text_secondary'))
            .margin({ right: 3 })
        }
        Text(i.c.roomPreview(i.r).text)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .alignItems(VerticalAlign.Center)
      .width('100%')
      .margin({ top: 2 })
    }
    .alignItems(HorizontalAlign.Start)
    .margin({ left: 10 })
    .layoutWeight(1)
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
  .padding({ left: UiTokens.pageHMargin + 4, right: UiTokens.pageHMargin + 4, top: 5, bottom: 5 })
  .scale({ x: i.pressed ? PRESS_SCALE : 1, y: i.pressed ? PRESS_SCALE : 1 })
  .visualEffect(pressEffect(i.pressed))
  .onTouch((e: TouchEvent): void => {
    // 长按锚点仍回父级（系统菜单打开时读）；按压收缩/回弹由行内 @State 驱动
    i.c.onTouchRow(i.r, e);
    i.pressHandler(e);
  })
  .onClick((): void => {
    i.c.onOpenRoom(i.r.roomId);
  })
  // 长按 = 系统上下文菜单（契约同群行 groupRow）
  .bindContextMenu(i.c.lpMenu, ResponseType.LongPress, contextMenuOptions())
}

// 预览行（群卡；Web 预览行 = 媒体标记图标 + 72 字单行省略）
@Builder
export function previewRow(i: ChatRowItem) {
  Row() {
    if (i.c.roomPreview(i.r).marker === 'img') {
      Image($r('app.media.image'))
        .width(11)
        .height(11)
        .fillColor($r('app.color.text_secondary'))
        .margin({ right: 4 })
    } else if (i.c.roomPreview(i.r).marker === 'file') {
      Image($r('app.media.file'))
        .width(11)
        .height(11)
        .fillColor($r('app.color.text_secondary'))
        .margin({ right: 4 })
    }
    Text(i.c.roomPreview(i.r).text)
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_secondary'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .layoutWeight(1)
  }
  .alignItems(VerticalAlign.Center)
  .width('100%')
  .margin({ top: 2 })
}

// 群卡成员头像堆叠（前 3 重叠 -8vp + 「+N」；成员表空=不占位）
@Builder
export function memberStack(i: ChatRowItem) {
  if (i.c.memberStackItems(i.r).length > 0) {
    Row() {
      ForEach(i.c.memberStackItems(i.r), (it: MemberStackItem, idx: number): void => {
        Column() {
          Text(avatarInitial(it.name))
            .fontSize(9)
            .fontColor(Color.White)
        }
        .width(18)
        .height(18)
        .borderRadius(9)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(stripColor(it.mxid))
        .border({ width: 2, color: $r('app.color.card_bg') })
        .margin({ left: idx > 0 ? -8 : 0 })
      }, (it: MemberStackItem): string => it.mxid)
      if (i.c.memberMore(i.r) > 0) {
        Column() {
          Text(`+${i.c.memberMore(i.r)}`)
            .fontSize(8)
            .fontColor($r('app.color.text_secondary'))
        }
        .width(18)
        .height(18)
        .borderRadius(9)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.card_glass'))
        .border({ width: 2, color: $r('app.color.card_bg') })
        .margin({ left: -8 })
      }
    }
    .alignItems(VerticalAlign.Center)
    .margin({ left: 6 })
  }
}

// 收藏星键（Web 行名称行星同位：选中 #faad14 / 未选次级色 0.45 透明度；
// 子节点点击优先于行 onClick，不误开房间）
@Builder
export function starKey(p: StarKeyParam) {
  Image($r('app.media.star'))
    .width(p.size)
    .height(p.size)
    .fillColor(p.active ? '#faad14' : $r('app.color.text_secondary'))
    .opacity(p.active ? 1 : 0.45)
    .margin({ left: 6 })
    .onClick((): void => {
      p.onTap();
    })
}
