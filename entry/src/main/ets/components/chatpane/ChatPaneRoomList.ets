/*
 * 聊天 Tab 窄列房间列表（自 ChatPane.ets 拆出）：
 * narrowList（Refresh + List 容器）、主列表（角色 chips 行 + 空态两档文案）、
 * 长按系统上下文菜单（见 ChatPaneRoomMenu）；行按压反馈由行组件自管（RoomRow 行内 @State）；
 * 行级渲染（群行/DM 行/预览/成员 chips/星键）在 ChatPaneRowBits。
 *
 * 数据契约：各区房间由壳按筛选/排序派生，@Prop 传入变更即重渲；
 * 长按锚点内聚本组件；行动作与纯派生值经回调函数字段返回壳（构造期设置，
 * 闭包捕获壳实例，调用时读壳活状态）。行 key = 行展示签名（roomKeyOf）：ForEach
 * 同 key 复用旧组件不重跑 itemGenerator，未读/预览/时间等变化必须换 key 才会重建行。
 */
import { uiMaterial, LengthMetrics } from '@kit.ArkUI';
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { TeamRoom, InviteRoom, RoomPreview } from '../../services/AtData';
import { refreshRooms } from '../../services/AtLive';
import { isRoomMuted } from '../../services/local/SyncEngine';
import { wideClampW, areaWidthOf } from '../../theme/Breakpoints';
import { accentColor } from '../../theme/Accent';
import { CHAT_LAYOUT_AUTO, CHAT_LAYOUT_ON, CHAT_LAYOUT_OFF } from '../../services/AtRoomPrefs';
import { roomLpMenu, LpMenuBag } from './ChatPaneRoomMenu';
import { invitesSection, pinnedSection, mentionsSection, favoritesSection } from './ChatPaneSections';
import { topBar, emptyCard, unconnectedCard } from './ChatPaneTopBar';
import { ChatRowItem, RoomRow, roomKeyOf, rowItem } from './ChatPaneRowBits';

export class MemberStackItem {
  mxid: string = '';
  name: string = '';
}

export class DmRoleChip {
  key: string = 'all';
  label: string = '';
  count: number = 0;
}

// 行上下文（列表组件每渲染构建：收藏/成员开态本地读，其余纯派生/动作闭包返回壳，
// 长按菜单 = 无参 CustomBuilder；isDark 为构建期快照，isDarkNow 为活读（行 key 签名用））
export class ChatRoomRowCtx {
  isDark: boolean = false;
  isDarkNow: () => boolean = (): boolean => false;
  isDmRoom: (r: TeamRoom) => boolean = (): boolean => false;
  isFav: (roomId: string) => boolean = (): boolean => false;
  isMembersOpen: (roomId: string) => boolean = (): boolean => false;
  groupRunning: (r: TeamRoom) => boolean = (): boolean => false;
  dmSessionState: (r: TeamRoom) => string = (): string => '';
  projectNamesOf: (r: TeamRoom) => string[] = (): string[] => [];
  memberKeys: (r: TeamRoom) => string[] = (): string[] => [];
  memberChipLabel: (mxid: string, r: TeamRoom) => string = (): string => '';
  isSelfMxid: (mxid: string) => boolean = (): boolean => false;
  memberStackItems: (r: TeamRoom) => MemberStackItem[] = (): MemberStackItem[] => [];
  memberMore: (r: TeamRoom) => number = (): number => 0;
  roomPreview: (r: TeamRoom) => RoomPreview = (): RoomPreview => {
    const v: RoomPreview = { text: '', marker: '' };
    return v;
  };
  onOpenRoom: (roomId: string) => void = (): void => {};
  onToggleFav: (roomId: string) => void = (): void => {};
  onToggleMembers: (roomId: string) => void = (): void => {};
  onTouchRow: (r: TeamRoom, e: TouchEvent) => void = (): void => {};
  lpMenu: CustomBuilder = (): void => {};
}

class DmEmptyParam {
  dmRole: string = 'all';
}

class DmRoleChipsBag {
  chips: DmRoleChip[] = [];
  dmRole: string = 'all';
  isDark: boolean = false;
  onSelect: (key: string) => void = (): void => {};
}

class DmRoleChipParam {
  c: DmRoleChip = new DmRoleChip();
  dmRole: string = 'all';
  isDark: boolean = false;
  onSelect: (key: string) => void = (): void => {};
}

function chipParamOf(d: DmRoleChipsBag, c: DmRoleChip): DmRoleChipParam {
  const p: DmRoleChipParam = new DmRoleChipParam();
  p.c = c;
  p.dmRole = d.dmRole;
  p.isDark = d.isDark;
  p.onSelect = d.onSelect;
  return p;
}

@Component
export struct ChatPaneRoomList {
  // 滚动器由 Index 传入：pane 根 List 自管滚动，标题栏滚动联动绑定同一 Scroller
  scroller: Scroller = new Scroller();
  // 内容列宽与双栏模式（壳派生 chatWide/pageW；宽=跟随左列 / 窄=限宽居中）
  @Prop pageW: number = 0;
  @Prop wideList: boolean = false;
  @Prop isDark: boolean = false;
  // 未连接（壳 conn === null）：显示未连接卡替代分区
  @Prop connNull: boolean = false;
  // 分区数据（壳派生：筛选/排序/摘出 @提及与置顶/收藏）
  @Prop invites: InviteRoom[] = [];
  @Prop inviteBusy: string = '';
  @Prop mainList: TeamRoom[] = [];
  @Prop pinnedList: TeamRoom[] = [];
  @Prop mentionList: TeamRoom[] = [];
  @Prop favList: TeamRoom[] = [];
  // 筛选：0 全部 / 1 团队群 / 2 私聊（角色 chips 行仅私聊视图出现）
  @Prop filter: number = 0;
  @Prop dmRole: string = 'all';
  @Prop hasRoleMap: boolean = false;
  @Prop roleChips: DmRoleChip[] = [];
  // 行渲染依赖（壳 @State，@Prop 变更即重渲）
  @Prop favorites: string[] = [];
  @Prop pinned: string[] = [];
  @Prop membersOpenRooms: string[] = [];
  // 顶栏计数（壳派生）
  @Prop totalUnread: number = 0;
  @Prop groupCountN: number = 0;
  @Prop dmCountN: number = 0;
  @Prop roomsCount: number = 0;
  @Prop allReadBusy: boolean = false;
  @Prop sortByTime: boolean = true;
  // 聊天布局三态（壳 @State 转发；行菜单「聊天布局」行当前态文案用）
  @Prop layoutMode: string = CHAT_LAYOUT_AUTO;
  // 下拉刷新（Refresh $$ 双向绑定，须本地 @State）
  @State pullRefreshing: boolean = false;
  // 长按中的行（onTouch Down 记锚；系统菜单打开时读——菜单显隐/定位/手势排他
  // 全由框架托管，无需 @State 驱动重渲）
  private lpTargetRoom: TeamRoom | null = null;
  // 行 key 签名用的常驻行上下文（闭包均活读本组件 @Prop/壳状态，isDarkNow 活读主题；
  // 不复用给行渲染：行渲染仍每次 rowItemOf 新建上下文，避免按压/主题快照互相串）
  private keyCtx: ChatRoomRowCtx | null = null;
  // 回调（构造期设置，闭包捕获壳实例，调用时读壳活状态）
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
  // 纯派生（壳侧数据：worker 会话灯 / 工作流项目名 / 成员表）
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

  // 列表内容列宽：窄屏限宽居中（Breakpoints）/ 宽屏跟随左栏
  private listW(): Length {
    return this.wideList ? '100%' : wideClampW(this.pageW);
  }

  // 收藏态（Web isFav 同语义；客户端本地偏好，无服务端协议）
  private isFav(roomId: string): boolean {
    return this.favorites.indexOf(roomId) >= 0;
  }

  private isMembersOpen(roomId: string): boolean {
    return this.membersOpenRooms.indexOf(roomId) >= 0;
  }

  // 行触摸：只记录长按锚定行（系统菜单打开时 builder 读 lpTargetRoom）；
  // 按压收缩/点光源由 RoomRow 行内 @State 自管（pressTouch + animateTo）。
  // 长按/抬手/滚动的仲裁全部归 bindContextMenu 框架手势排他
  private touchRoomRow(r: TeamRoom, e: TouchEvent): void {
    if (e.type === TouchType.Down) {
      this.lpTargetRoom = r;
    }
  }

  // 行 key 签名上下文（常驻；闭包捕获本组件实例 → 读 @Prop/壳状态均为当前值）
  private keyCtxOf(): ChatRoomRowCtx {
    if (this.keyCtx === null) {
      this.keyCtx = this.rowCtx();
    }
    return this.keyCtx;
  }

  // ForEach 行 key：key 变 → 行重建（未读/预览/时间/成员/收藏/展开/会话灯/项目名/主题）
  private roomKeyOf(r: TeamRoom): string {
    return `room-${roomKeyOf(this.keyCtxOf(), r)}`;
  }

  // 菜单项动态文案（@Builder 体不依赖 this 属性 null 收窄，一律经方法内联判空）
  private lpPinLabel(): string {
    const r: TeamRoom | null = this.lpTargetRoom;
    return r !== null && this.pinned.indexOf(r.roomId) >= 0
      ? t($r('app.string.at_chat_menu_unpin')) : t($r('app.string.at_chat_menu_pin'));
  }

  private lpFavLabel(): string {
    const r: TeamRoom | null = this.lpTargetRoom;
    return r !== null && this.isFav(r.roomId)
      ? t($r('app.string.at_chat_menu_unfav')) : t($r('app.string.at_chat_menu_fav'));
  }

  private lpMuteLabel(): string {
    const r: TeamRoom | null = this.lpTargetRoom;
    return r !== null && isRoomMuted(r.roomId)
      ? t($r('app.string.at_chat_menu_unmute')) : t($r('app.string.at_chat_menu_mute'));
  }

  // 聊天布局行当前态文案（三态；全局偏好，与当前长按行无关）
  private lpLayoutValue(): string {
    if (this.layoutMode === CHAT_LAYOUT_ON) {
      return t($r('app.string.at_chat_layout_on'));
    }
    if (this.layoutMode === CHAT_LAYOUT_OFF) {
      return t($r('app.string.at_chat_layout_off'));
    }
    return t($r('app.string.at_chat_layout_auto'));
  }

  // 长按菜单状态袋（菜单读取时构建；动作经回调返回壳）
  private lpMenuBag(): LpMenuBag {
    const b: LpMenuBag = new LpMenuBag();
    b.room = this.lpTargetRoom;
    b.pinLabel = this.lpPinLabel();
    b.favLabel = this.lpFavLabel();
    b.muteLabel = this.lpMuteLabel();
    b.layoutModeValue = this.lpLayoutValue();
    b.onPin = (roomId: string): void => {
      this.onLpPin(roomId);
    };
    b.onFav = (roomId: string): void => {
      this.onLpFav(roomId);
    };
    b.onMute = (roomId: string): void => {
      this.onLpMute(roomId);
    };
    b.onDetail = (roomId: string): void => {
      this.onLpDetail(roomId);
    };
    b.onClear = (roomId: string): void => {
      this.onLpClear(roomId);
    };
    b.onLayoutMode = (): void => {
      this.onLayoutMode();
    };
    return b;
  }

  // 无参 builder（SDK CustomBuilder 类型）：系统菜单 bindContextMenu 第一参须无参，
  // 行经 lpTargetRoom 读取（原机制：菜单打开时求值）
  @Builder
  lpMenuBuilder() {
    roomLpMenu(this.lpMenuBag());
  }

  // 行上下文（每渲染构建：按压态 + 本地收藏/成员开态 + 壳纯派生/动作闭包 + 长按菜单 builder）
  private rowCtx(): ChatRoomRowCtx {
    const c: ChatRoomRowCtx = new ChatRoomRowCtx();
    c.isDark = this.isDark;
    c.isDarkNow = (): boolean => {
      return this.isDark;
    };
    c.isDmRoom = (r: TeamRoom): boolean => {
      return this.onIsDmRoom(r);
    };
    c.isFav = (roomId: string): boolean => {
      return this.isFav(roomId);
    };
    c.isMembersOpen = (roomId: string): boolean => {
      return this.isMembersOpen(roomId);
    };
    c.groupRunning = (r: TeamRoom): boolean => {
      return this.onGroupRunning(r);
    };
    c.dmSessionState = (r: TeamRoom): string => {
      return this.onDmSessionState(r);
    };
    c.projectNamesOf = (r: TeamRoom): string[] => {
      return this.onProjectNamesOf(r);
    };
    c.memberKeys = (r: TeamRoom): string[] => {
      return this.onMemberKeys(r);
    };
    c.memberChipLabel = (mxid: string, r: TeamRoom): string => {
      return this.onMemberChipLabel(mxid, r);
    };
    c.isSelfMxid = (mxid: string): boolean => {
      return this.onIsSelfMxid(mxid);
    };
    c.memberStackItems = (r: TeamRoom): MemberStackItem[] => {
      return this.onMemberStackItems(r);
    };
    c.memberMore = (r: TeamRoom): number => {
      return this.onMemberMore(r);
    };
    c.roomPreview = (r: TeamRoom): RoomPreview => {
      return this.onRoomPreview(r);
    };
    c.onOpenRoom = (roomId: string): void => {
      this.onOpenRoom(roomId);
    };
    c.onToggleFav = (roomId: string): void => {
      this.onToggleFav(roomId);
    };
    c.onToggleMembers = (roomId: string): void => {
      this.onToggleMembers(roomId);
    };
    c.onTouchRow = (r: TeamRoom, e: TouchEvent): void => {
      this.touchRoomRow(r, e);
    };
    // @Builder 只在 build / 其他 @Builder 的声明式上下文中渲染，普通方法里直接调用只执行
    // 不建 UI（返回 void）——bindContextMenu 收到 void 即空菜单。闭包包装：框架调用时
    // 内部 @Builder 在声明式上下文中执行（内容仍经 lpTargetRoom 在打开时读取，机制不变）
    c.lpMenu = (): void => {
      this.lpMenuBuilder();
    };
    return c;
  }

  private rowItemOf(r: TeamRoom): ChatRowItem {
    return rowItem(this.rowCtx(), r);
  }

  // 角色 chips 行状态袋
  private dmChipsBag(): DmRoleChipsBag {
    const d: DmRoleChipsBag = new DmRoleChipsBag();
    d.chips = this.roleChips;
    d.dmRole = this.dmRole;
    d.isDark = this.isDark;
    d.onSelect = (key: string): void => {
      this.onDmRole(key);
    };
    return d;
  }

  private dmEmptyParam(): DmEmptyParam {
    const d: DmEmptyParam = new DmEmptyParam();
    d.dmRole = this.dmRole;
    return d;
  }

  build() {
    // 滚动与占位走平台标准 List>ListItem（智能体页同款既定口径：
    // Scroll 内固定高占位被压缩至 2/3 实渲、标题栏压住首卡，List 内实盒 1:1 布局）
    // 下拉刷新走平台 Refresh 容器：顶边拉动转交刷新头（替代顶边 Spring 跟手下压）；
    // alwaysEnabled=true 为官方不满一屏口径（Refresh 组件文档示例 9），内容小于视口
    // 时 List 仍响应手势并经嵌套滚动带动 Refresh
    Refresh({ refreshing: $$this.pullRefreshing }) {
      List({ scroller: this.scroller }) {
        ListItem() {
          Column().width('100%').height(UiTokens.topInset)
        }
        ListItem() {
          Column() {
            // 按引用传递（单参数 + 对象字面量）：@Builder 内读数随 @Prop 变化刷新
            //（按值传对象实例不会刷新 → 计数/未读徽标会钉在首帧值）
            topBar({
              isDark: this.isDark,
              totalUnread: this.totalUnread,
              allReadBusy: this.allReadBusy,
              roomsCount: this.roomsCount,
              groupCount: this.groupCountN,
              dmCount: this.dmCountN,
              filter: this.filter,
              sortByTime: this.sortByTime,
              onMarkAll: (): void => {
                this.onMarkAll();
              },
              onRefresh: (): void => {
                this.onRefresh();
              },
              onSearch: (): void => {
                this.onSearch();
              },
              onFilterSet: (f: number): void => {
                this.onFilterSet(f);
              },
              onSortSet: (byTime: boolean): void => {
                this.onSortSet(byTime);
              }
            })
            if (this.connNull) {
              unconnectedCard({ isDark: this.isDark })
            } else {
              // 分区同走按引用传递：切账号/新消息后收藏/置顶/@提及分区才会重建，
              // 否则 ForEach 停留在首次构建时的旧账号房间行
              invitesSection({
                isDark: this.isDark,
                invites: this.invites,
                inviteBusy: this.inviteBusy,
                pinnedList: this.pinnedList,
                mentionList: this.mentionList,
                favList: this.favList,
                rowCtx: this.rowCtx(),
                onInvAccept: (inv: InviteRoom): void => {
                  this.onInvAccept(inv);
                },
                onInvReject: (inv: InviteRoom): void => {
                  this.onInvReject(inv);
                }
              })
              pinnedSection({
                isDark: this.isDark,
                invites: this.invites,
                inviteBusy: this.inviteBusy,
                pinnedList: this.pinnedList,
                mentionList: this.mentionList,
                favList: this.favList,
                rowCtx: this.rowCtx(),
                onInvAccept: (inv: InviteRoom): void => {
                  this.onInvAccept(inv);
                },
                onInvReject: (inv: InviteRoom): void => {
                  this.onInvReject(inv);
                }
              })
              mentionsSection({
                isDark: this.isDark,
                invites: this.invites,
                inviteBusy: this.inviteBusy,
                pinnedList: this.pinnedList,
                mentionList: this.mentionList,
                favList: this.favList,
                rowCtx: this.rowCtx(),
                onInvAccept: (inv: InviteRoom): void => {
                  this.onInvAccept(inv);
                },
                onInvReject: (inv: InviteRoom): void => {
                  this.onInvReject(inv);
                }
              })
              favoritesSection({
                isDark: this.isDark,
                invites: this.invites,
                inviteBusy: this.inviteBusy,
                pinnedList: this.pinnedList,
                mentionList: this.mentionList,
                favList: this.favList,
                rowCtx: this.rowCtx(),
                onInvAccept: (inv: InviteRoom): void => {
                  this.onInvAccept(inv);
                },
                onInvReject: (inv: InviteRoom): void => {
                  this.onInvReject(inv);
                }
              })
            }
          }
          .width(this.listW())
          .alignItems(HorizontalAlign.Start)
        }
        if (!this.connNull) {
          // 主列表行改由 List 级 ListItem 独立承载（性能）：List+ForEach 是一次性创建子组件、
          // 只对可视区（及 cachedCount 预加载范围）内的节点布局渲染（官方《List》懒加载节）；
          // 原先把全部房间行塞进上列同一个 ListItem 的 Column，List 视为单一列表项 →
          // 所有行同帧测量布局，首帧/数据刷新（30s 轮询、会话灯、切筛选）都要全量重排。
          // 行顺序、行 key（room-${roomId}）、空态/chips 分支与宽度约束保持原样。
          this.mainListRows()
        }
        ListItem() {
          Column().width('100%').height(UiTokens.tabPaneBottomInset)
        }
      }
      .width('100%')
      .height('100%')
      .alignListItem(ListItemAlign.Center)
      // Spring 仅底边（effectEdge START；alwaysEnabled：不满一屏也生效，Refresh 文档示例 9）：
      // 顶边回弹已由外层 Refresh 下拉刷新接管，底边硬停（与房页消息列表同口径），
      // 尾占位（tabPaneBottomInset = 栏顶 + 28vp 缓冲）收窄为栏高遮罩，
      // 末卡不被顶入悬浮 tab 栏
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
      .scrollBar(BarState.Off)
      .onAreaChange((_old: Area, now: Area): void => {
        this.onMeasureW(areaWidthOf(now, this.pageW));
      })
    }
    .onRefreshing((): void => {
      void refreshRooms(true).then((): void => {
        this.pullRefreshing = false;
      });
      this.onPullRefresh();
    })
  }

  // 主列表（私聊视图顶部叠角色筛选 chips 行；空态两档文案）
  @Builder
  mainListRows() {
    if (this.filter === 2) {
      if (this.hasRoleMap) {
        ListItem() {
          this.dmRoleChipsRow(this.dmChipsBag())
        }
        .width(this.listW())
      }
      if (this.mainList.length === 0) {
        ListItem() {
          this.dmEmpty(this.dmEmptyParam())
        }
        .width(this.listW())
      } else {
        ForEach(this.mainList, (r: TeamRoom): void => {
          ListItem() {
            RoomRow({ item: this.rowItemOf(r) })
          }
          .width(this.listW())
        }, (r: TeamRoom): string => this.roomKeyOf(r))
      }
    } else if (this.mainList.length === 0 && this.invites.length === 0) {
      ListItem() {
        emptyCard()
      }
      .width(this.listW())
    } else {
      ForEach(this.mainList, (r: TeamRoom): void => {
        ListItem() {
          RoomRow({ item: this.rowItemOf(r) })
        }
        .width(this.listW())
      }, (r: TeamRoom): string => this.roomKeyOf(r))
    }
  }

  // 角色筛选 chips 行（Web 同位：私聊区顶部，有角色映射才出）
  @Builder
  dmRoleChipsRow(d: DmRoleChipsBag) {
    Flex({
      direction: FlexDirection.Row,
      wrap: FlexWrap.Wrap,
      space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) }
    }) {
      ForEach(d.chips, (c: DmRoleChip): void => {
        this.dmRoleChip(chipParamOf(d, c))
      }, (c: DmRoleChip): string => c.key)
    }
    .width('100%')
    .padding({ left: UiTokens.pageHMargin + 4, right: UiTokens.pageHMargin + 4, top: 10 })
  }

  // 单个角色 chip（Web pill：r14 全圆 / padding 2×12 / fs12；
  // 选中=accent 描边 + accent 底 + accent 字，未选=描边 + 卡底 + 次级字）
  @Builder
  dmRoleChip(p: DmRoleChipParam) {
    Toggle({ type: ToggleType.Button, isOn: p.dmRole === p.c.key }) {
      Text(`${p.c.label}（${p.c.count}）`)
        .fontSize(UiTokens.fsCaption)
        .fontColor(p.dmRole === p.c.key ? accentColor(p.isDark) : $r('app.color.text_secondary'))
    }
    .height(22)
    .padding({ left: 12, right: 12 })
    .borderRadius(11)
    .systemMaterial(new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.THIN, interactive: true }))
    .backgroundColor(p.dmRole === p.c.key ? $r('app.color.card_bg') : $r('app.color.card_glass'))
    .border({
      width: 1,
      color: p.dmRole === p.c.key ? accentColor(p.isDark) : $r('app.color.line')
    })
    .selectedColor(Color.Transparent)
    .onChange((on: boolean): void => {
      if (on) {
        p.onSelect(p.c.key);
      }
    })
  }

  // 私聊空态（Web 两档文案：全部=还没有私聊房间 / 角色=该角色暂无私聊）
  @Builder
  dmEmpty(d: DmEmptyParam) {
    Column() {
      Text(d.dmRole === 'all' ? t($r('app.string.at_chat_dm_empty')) : t($r('app.string.at_chat_dm_role_empty')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ top: 12, bottom: 12 })
  }
}
