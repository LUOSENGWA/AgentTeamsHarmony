/*
 * 聊天 Tab 宽屏双栏（自 ChatPane.ets 拆出）：
 * wideRow（左房间列表 + 1vp 边线 + 5vp 拖柄 + 右内联房间/占位）、
 * roomHeader（右栏覆盖式沉浸头）、roomChromeMenu（⋮ → 房间详情页）、widePlaceholder。
 * 左列 = ChatPaneRoomList（wideList 模式，数据/回调由壳经本组件 @Prop/回调字段转发）；
 * 拖柄宽度经 @Link 回写壳 chatSplitW；右栏房间顶栏素材经 ChatRoomPane onChrome 上报，
 * 头测量高 onAreaChange 回传作 pane 内容 top padding（chromeTopInsetVp）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import { TeamRoom, InviteRoom, RoomPreview } from '../../services/AtData';
import { BP_LG, areaWidthOf } from '../../theme/Breakpoints';
import { CHAT_LAYOUT_AUTO } from '../../services/AtRoomPrefs';
import { WorkerSessionDot } from '../WorkerSessionDot';
import { ChatRoomPane } from '../ChatRoomPane';
import { ChatPaneRoomList, DmRoleChip, MemberStackItem } from './ChatPaneRoomList';

// —— 双栏左列宽度几何（拖柄与壳入栏钳制共用单一出处）——
const SPLIT_MIN_W: number = 160;          // 左列拖柄下限（vp）
const SPLIT_MIN_W_FORCE: number = 120;    // 强制并排（窄屏）时左列下限收紧
const SPLIT_MAX_W: number = 480;          // 左列拖柄上限（vp）
const SPLIT_RIGHT_MIN_W: number = 240;    // 右聊天栏可用宽度下限（vp）
const SPLIT_HANDLE_TOTAL: number = 6;     // 1vp 边线 + 5vp 拖柄

// 左列宽钳制：下限 = 强制并排 120 / 常规 160；上限 = 480 且为右栏保留
// SPLIT_RIGHT_MIN_W（页面过窄时上限退化为下限——右栏被压但整体不超屏）。
// 拖柄 Move 与壳「进入宽屏」两处共用，保证两路写入同一区间。
export function clampChatSplitW(w: number, pageW: number, forceWide: boolean): number {
  const minW: number = forceWide ? SPLIT_MIN_W_FORCE : SPLIT_MIN_W;
  const maxW: number = Math.max(minW, Math.min(SPLIT_MAX_W, pageW - SPLIT_RIGHT_MIN_W - SPLIT_HANDLE_TOTAL));
  return Math.min(maxW, Math.max(minW, w));
}

@Component
export struct ChatPaneRoomHeader {
  // 滚动器由壳转传：左列列表根 List 自管滚动（与窄列共用壳内同一 Scroller 实例）
  scroller: Scroller = new Scroller();
  // 左列宽度（5vp 拖柄写，壳持有 @State 供翻栏/布局复用）
  @Link chatSplitW: number;
  // 导航栈（右栏内联房间钻取用；实例稳定，普通字段）
  stack: NavPathStack = new NavPathStack();
  // 右栏激活房（壳 @State：切房 = id 变化整棵 pane 子树重建）
  @Prop activeRoomId: string = '';
  // 页面宽（≥BP_LG 右栏房间走宽 sheet）
  @Prop pageW: number = 0;
  // 强制并排（壳 chatLayoutMode === 'on' 转发）：左列拖柄下限收紧至 120
  @Prop forceWide: boolean = false;
  // 聊天布局三态（壳 @State 转发；左列行菜单「聊天布局」行当前态文案用）
  @Prop layoutMode: string = CHAT_LAYOUT_AUTO;
  @Prop isDark: boolean = false;
  // 主题强调色（头带半透明底色；壳 theme @State 派生）
  @Prop accent: string = '#1677FF';
  @Prop accentDark: string = '#1677FF';
  // 右栏房间顶栏素材（ChatRoomPane 经 onChrome 上报）
  @State roomChromeName: string = '';
  @State roomChromeCount: number = 0;
  // 房头三态灯（ChatRoomPane 经 onChrome 上报；''=无灯）
  @State roomChromeDot: string = '';
  // 宽屏右栏覆盖头测量高（vp；首帧用一行名估算值，onAreaChange 测量回传）
  @State wideHeaderH: number = 208;
  private dragStartX: number = 0;
  private dragStartW: number = 0;
  // 左列列表数据（壳派生，@Prop 转发 ChatPaneRoomList）
  @Prop connNull: boolean = false;
  @Prop invites: InviteRoom[] = [];
  @Prop inviteBusy: string = '';
  @Prop mainList: TeamRoom[] = [];
  @Prop pinnedList: TeamRoom[] = [];
  @Prop mentionList: TeamRoom[] = [];
  @Prop favList: TeamRoom[] = [];
  @Prop filter: number = 0;
  @Prop dmRole: string = 'all';
  @Prop hasRoleMap: boolean = false;
  @Prop roleChips: DmRoleChip[] = [];
  @Prop favorites: string[] = [];
  @Prop pinned: string[] = [];
  @Prop membersOpenRooms: string[] = [];
  @Prop totalUnread: number = 0;
  @Prop groupCountN: number = 0;
  @Prop dmCountN: number = 0;
  @Prop roomsCount: number = 0;
  @Prop allReadBusy: boolean = false;
  @Prop sortByTime: boolean = true;
  // 左列列表回调（构造期设置，闭包捕获壳实例；原样转发）
  onOpenRoom: (roomId: string) => void = (): void => {};
  onToggleFav: (roomId: string) => void = (): void => {};
  onToggleMembers: (roomId: string) => void = (): void => {};
  onLpPin: (roomId: string) => void = (): void => {};
  onLpFav: (roomId: string) => void = (): void => {};
  onLpMute: (roomId: string) => void = (): void => {};
  onLpDetail: (roomId: string) => void = (): void => {};
  onLpClear: (roomId: string) => void = (): void => {};
  onLayoutMode: () => void = (): void => {};
  onInvAccept: (inv: InviteRoom) => void = (): void => {};
  onInvReject: (inv: InviteRoom) => void = (): void => {};
  onDmRole: (key: string) => void = (): void => {};
  onMarkAll: () => void = (): void => {};
  onRefresh: () => void = (): void => {};
  onSearch: () => void = (): void => {};
  onFilterSet: (f: number) => void = (): void => {};
  onSortSet: (byTime: boolean) => void = (): void => {};
  onPullRefresh: () => void = (): void => {};
  onMeasureW: (w: number) => void = (): void => {};
  onIsDmRoom: (r: TeamRoom) => boolean = (): boolean => false;
  onGroupRunning: (r: TeamRoom) => boolean = (): boolean => false;
  onDmSessionState: (r: TeamRoom) => string = (): string => '';
  onProjectNamesOf: (r: TeamRoom) => string[] = (): string[] => [];
  onMemberKeys: (r: TeamRoom) => string[] = (): string[] => [];
  onMemberChipLabel: (mxid: string, r: TeamRoom) => string = (): string => '';
  onIsSelfMxid: (mxid: string) => boolean = (): boolean => false;
  onMemberStackItems: (r: TeamRoom) => MemberStackItem[] = (): MemberStackItem[] => [];
  onMemberMore: (r: TeamRoom) => number = (): number => 0;
  onRoomPreview: (r: TeamRoom) => RoomPreview = (): RoomPreview => {
    const v: RoomPreview = { text: '', marker: '' };
    return v;
  };
  // ⋮ → 当前激活房详情页（壳 openRoomDetailFor）
  onMenuDetail: () => void = (): void => {};

  build() {
    // 宽屏：左房间列表（chatSplitW，右 1px 边线）+ 5vp 拖柄 + 右内联房间（或占位）
    // 修饰符统一写在体后（体前体后混写是 DSL 解析禁区，工程唯一反例即此处翻车点）
    Row()
      {
        Column() {
          ChatPaneRoomList({
            scroller: this.scroller,
            pageW: this.pageW,
            wideList: true,
            isDark: this.isDark,
            connNull: this.connNull,
            invites: this.invites,
            inviteBusy: this.inviteBusy,
            mainList: this.mainList,
            pinnedList: this.pinnedList,
            mentionList: this.mentionList,
            favList: this.favList,
            filter: this.filter,
            dmRole: this.dmRole,
            hasRoleMap: this.hasRoleMap,
            roleChips: this.roleChips,
            favorites: this.favorites,
            pinned: this.pinned,
            membersOpenRooms: this.membersOpenRooms,
            totalUnread: this.totalUnread,
            groupCountN: this.groupCountN,
            dmCountN: this.dmCountN,
            roomsCount: this.roomsCount,
            allReadBusy: this.allReadBusy,
            sortByTime: this.sortByTime,
            layoutMode: this.layoutMode,
            onOpenRoom: this.onOpenRoom,
            onToggleFav: this.onToggleFav,
            onToggleMembers: this.onToggleMembers,
            onLpPin: this.onLpPin,
            onLpFav: this.onLpFav,
            onLpMute: this.onLpMute,
            onLpDetail: this.onLpDetail,
            onLpClear: this.onLpClear,
            onLayoutMode: this.onLayoutMode,
            onInvAccept: this.onInvAccept,
            onInvReject: this.onInvReject,
            onDmRole: this.onDmRole,
            onMarkAll: this.onMarkAll,
            onRefresh: this.onRefresh,
            onSearch: this.onSearch,
            onFilterSet: this.onFilterSet,
            onSortSet: this.onSortSet,
            onPullRefresh: this.onPullRefresh,
            onMeasureW: this.onMeasureW,
            onIsDmRoom: this.onIsDmRoom,
            onGroupRunning: this.onGroupRunning,
            onDmSessionState: this.onDmSessionState,
            onProjectNamesOf: this.onProjectNamesOf,
            onMemberKeys: this.onMemberKeys,
            onMemberChipLabel: this.onMemberChipLabel,
            onIsSelfMxid: this.onIsSelfMxid,
            onMemberStackItems: this.onMemberStackItems,
            onMemberMore: this.onMemberMore,
            onRoomPreview: this.onRoomPreview
          })
        }
        .width(this.chatSplitW)
        .height('100%')
        .backgroundColor($r('app.color.page_bg'))
        // 1vp 边线（与 Web 的 borderRight 1px 同构）
        Column()
          .width(1)
          .height('100%')
          .backgroundColor($r('app.color.line'))
        Column()
          .width(5)
          .height('100%')
          .backgroundColor(Color.Transparent)
          .onTouch((e: TouchEvent): void => {
            if (e.type === TouchType.Down) {
              this.dragStartX = e.touches[0].x;
              this.dragStartW = this.chatSplitW;
            } else if (e.type === TouchType.Move && e.touches.length > 0) {
              const dx: number = e.touches[0].x - this.dragStartX;
              if (Math.abs(dx) > 0.5) {
                this.chatSplitW = clampChatSplitW(this.dragStartW + dx, this.pageW, this.forceWide);
              }
            }
          })
        Column() {
          if (this.activeRoomId.length > 0) {
            // 覆盖式沉浸头（项 6）：pane 内容穿透头下，头 = 材质 + 半透明 accent + 底边渐隐尾；
            // 测量头高（onAreaChange）经 chromeTopInsetVp 回传 pane 作 List 内容 padding
            Stack({ alignContent: Alignment.Top }) {
              // id 带房间号：切房间 = 整棵 pane 子树重建（aboutToAppear 重跑，与钻取压页语义一致；
              // 普通构造入参不随父状态更新，不能靠 prop 传递切房）
              Column() {
                ChatRoomPane({
                  roomId: this.activeRoomId,
                  jumpEventId: '',
                  stack: this.stack,
                  sheetWide: this.pageW >= BP_LG,
                  chromeTopInsetVp: this.wideHeaderH,
                  onChrome: (name: string, count: number, dot: string): void => {
                    this.roomChromeName = name;
                    this.roomChromeCount = count;
                    this.roomChromeDot = dot;
                  }
                })
              }
              .width('100%')
              .height('100%')
              .id(`at-room-${this.activeRoomId}`)
              this.roomHeader()
            }
            .width('100%')
            .height('100%')
          } else {
            this.widePlaceholder()
          }
        }
        .layoutWeight(1)
        .height('100%')
        .backgroundColor($r('app.color.page_bg'))
      }
      .width('100%')
      .height('100%')
      .onAreaChange((_old: Area, now: Area): void => {
        this.onMeasureW(areaWidthOf(now, this.pageW));
      })
  }

  // 右栏房间顶栏（覆盖式沉浸头）：房间名 + 成员数 + ⋮ 菜单（素材由 pane 上报）
  // 项 6 口径：半透明 accent（内容穿透）+ 14vp 底边渐隐尾；
  // 长群名自动换行不省略（maxLines(2)，无 textOverflow）；
  // 测量头高经 onAreaChange 回传 wideHeaderH（= pane List 内容 top padding）。
  // 内容区自定义组件挂 systemMaterial 静默失效（官方《组件适配沉浸光感》条款）→
  // backgroundBlurStyle 实时磨砂穿透滚动内容，与底部悬浮胶囊同模式
  @Builder
  roomHeader() {
    Column() {
      Row() {
        Row({ space: 6 }) {
          Text(this.roomChromeName.length > 0 ? this.roomChromeName
            : t($r('app.string.at_chat_room_fallback')))
            .fontSize(UiTokens.fsTitle)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.roomChromeDot.length > 0) {
            WorkerSessionDot({ state: this.roomChromeDot, dotSize: 8 })
          }
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)
        if (this.roomChromeCount > 0) {
          Text(tf($r('app.string.at_chat_members'), this.roomChromeCount))
            .fontSize(UiTokens.fsChip)
            .fontColor(Color.White)
            .margin({ left: 8 })
        }
        this.roomChromeMenu()
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      // 顶部留 topInset（非双算）：聊天 tab 为沉浸 pane，内容自屏顶起、可滚入 tab 标题栏之下，
      // 房间名行须让位 topInset 才落在标题栏带之下（与二级页 enableComponentSafeArea 口径无关）
      .padding({ top: UiTokens.topInset, left: UiTokens.pageHMargin + 4, right: UiTokens.pageHMargin + 4, bottom: 10 })
      .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
      .backgroundColor(this.headerBandBg())
      // 底边渐隐尾（半透明 accent → 同色零 alpha；消息流从带下透出；
      // 终点禁用 '#00000000'：黑零 alpha 与 accent 混色会偏灰）
      Column()
        .width('100%')
        .height(14)
        .linearGradient({
          direction: GradientDirection.Bottom,
          colors: [[this.headerBandBg(), 0.0], [this.headerBandBgTrans(), 1.0]]
        })
    }
    .width('100%')
    .onAreaChange((_oldArea: Area, nowArea: Area): void => {
      const h: number = Number(nowArea.height);
      if (h > 0 && h !== this.wideHeaderH) {
        this.wideHeaderH = h;
      }
    })
  }

  // 头带半透明底色（#RRGGBB → #CCRRGGBB；accent 实底保留白字判据，滚动态同款 alpha）
  private headerBandBg(): string {
    return this.bandAlpha('CC');
  }

  // 头带同色零 alpha 版（渐隐尾终点用）
  private headerBandBgTrans(): string {
    return this.bandAlpha('00');
  }

  private bandAlpha(alpha: string): string {
    const hex: string = this.isDark ? this.accentDark : this.accent;
    return hex.startsWith('#') && hex.length === 7 ? alpha + hex.slice(1) : hex;
  }

  @Builder
  roomChromeMenu() {
    // 菜单为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Image($r('app.media.icon_card_more'))
        .width(16)
        .height(16)
        .fillColor(Color.White)
    }
    .width(32)
    .height(32)
    .padding(0)
    .borderRadius(10)
    .backgroundColor($r('app.color.card_bg'))
    .onClick((): void => {
      this.onMenuDetail();
    })
  }

  // 右栏空态
  @Builder
  widePlaceholder() {
    Column() {
      Column({ space: 10 }) {
        Image($r('app.media.message_circle'))
          .width(34)
          .height(34)
          .fillColor($r('app.color.text_tertiary'))
        Text(t($r('app.string.at_chat_select_room')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
      }
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }
}
