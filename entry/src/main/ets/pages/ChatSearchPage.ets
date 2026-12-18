/*
 * 消息搜索页（二级）—— 对齐 Web 工作台 MessageSearch（agentteams-qwenpaw-workbench）。
 *
 * 两路结果：
 *   会话模糊匹配（本地即时，无网络）：房间名子串 / 有序子序列 / 编辑距离，点按直达房间；
 *   消息全文搜索（POST /matrix/search，250ms 防抖 + nextBatch 翻页）：命中词高亮 +
 *   上下文预览（前后各 N 条，展开单张）+ 定位到聊天（弹回房间页高亮跳转）。
 * 「定位到聊天 / 直达房间」= 本页 pop 回导航栈 + requestChatRoom 深链（Index 收到事件
 * 后切聊天页签并压入房间页），两页共用同一套 ChatRoomParam。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial, DividerShowType } from '@kit.UIDesignKit';
import { uiMaterial } from '@kit.ArkUI';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor, markBgColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { CONN_STORE_EVENT, requestChatRoom, requestTab } from '../services/AppEvents';
import { t, tf } from '../services/I18n';
import { AtConnection, connLabel, loadConnectionSafe } from '../services/ConnectionStore';
import { describeAtError } from '../services/ConnectionService';
import { TeamRoom, formatChatTime, roomDisplayName } from '../services/AtData';
import { stripColor } from '../components/ChatRoomData';
import { getRooms as liveRooms } from '../services/AtLive';
import {
  RoomMessage,
  SearchResultItem,
  searchMessages,
  fetchEventContext
} from '../services/AtChat';
import { GlassCard } from '../components/GlassCard';
import { SearchResultCard, hlPartsOf, HlPart } from '../components/ChatSearchShared';
import { hostContext } from '../services/HostContext';

// 模糊匹配房间（得分 + 房间）
interface FuzzyRoom {
  room: TeamRoom;
  score: number;
}

// 编辑距离（长度差 > 2 直接判 3，截断 DP 规模）
function levDistance(a: string, b: string): number {
  const la: number = a.length;
  const lb: number = b.length;
  if (Math.abs(la - lb) > 2) {
    return 3;
  }
  let prev: number[] = [];
  for (let i = 0; i <= la; i++) {
    prev.push(i);
  }
  for (let i = 1; i <= lb; i++) {
    const cur: number[] = [i];
    for (let j = 1; j <= la; j++) {
      const cost: number = a.charAt(j - 1) === b.charAt(i - 1) ? 0 : 1;
      cur.push(Math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost));
    }
    prev = cur;
  }
  return prev[la];
}

// 房间名模糊得分：子串（越早越高）> 有序子序列 > 近似（编辑距离 ≤ 2）
function fuzzyRoomScore(name: string, q: string): number {
  const n: string = name.toLowerCase();
  const ql: string = q.toLowerCase();
  if (ql.length === 0) {
    return 0;
  }
  const pos: number = n.indexOf(ql);
  if (pos >= 0) {
    return 100 - Math.min(pos, 50);
  }
  let k: number = 0;
  for (let i = 0; i < n.length && k < ql.length; i++) {
    if (n.charAt(i) === ql.charAt(k)) {
      k++;
    }
  }
  if (k === ql.length) {
    return 50;
  }
  if (n.length <= 12 && ql.length >= 3 && ql.length <= 12 && levDistance(n, ql) <= 2) {
    return 30;
  }
  return 0;
}

@Builder
export function ChatSearchPageBuilder(_name: string, param: Object) {
  ChatSearchPage({ params: param })
}

@Component
export struct ChatSearchPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;

  @State conn: AtConnection | null = null;
  @State query: string = '';
  @State searching: boolean = false;
  @State searchErr: string = '';
  @State results: SearchResultItem[] = [];
  @State count: number = -1;
  @State nextBatch: string = '';
  @State hasMore: boolean = false;
  @State expanded: string = '';
  @State ctxLoading: boolean = false;
  @State ctxEvent: RoomMessage | null = null;
  @State ctxBefore: RoomMessage[] = [];
  @State ctxAfter: RoomMessage[] = [];
  @State roomResults: TeamRoom[] = [];

  private debounceTimer: number = -1;
  private themeListener: ThemeListener | null = null;
  private btnMaterial: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN,
    interactive: true,
    lightEffect: {}
  });

  private connListener: Callback<emitter.EventData> = (): void => {
    void this.refreshConnection();
  };

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
  };

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const rec: Record<string, Object> = this.params as Record<string, Object>;
    const st: Object | undefined = rec['stack'];
    this.stack = (st === undefined || st === null) ? null : st as NavPathStack;
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx).then((): void => {
      this.theme = ThemeManager.get().snapshot();
    });
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.theme = snap;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    emitter.on(CONN_STORE_EVENT, this.connListener);
    void this.refreshConnection();
  }

  aboutToDisappear(): void {
    emitter.off(CONN_STORE_EVENT, this.connListener);
    if (this.debounceTimer >= 0) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async refreshConnection(): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    if (this.conn === null) {
      this.roomResults = [];
      this.results = [];
      return;
    }
    if (this.query.trim().length > 0) {
      void this.runSearch('');
    }
  }

  // 输入变化：房间即时模糊匹配 + 消息搜索 250ms 防抖（对齐 Web MessageSearch DEBOUNCE_MS）
  private onQuery(v: string): void {
    this.query = v;
    this.expanded = '';
    this.ctxLoading = false;
    this.ctxEvent = null;
    this.ctxBefore = [];
    this.ctxAfter = [];
    const rooms: TeamRoom[] = liveRooms();
    const scored: FuzzyRoom[] = [];
    for (const r of rooms) {
      const name: string = roomDisplayName(r);
      const s: number = fuzzyRoomScore(name, v);
      if (s > 0) {
        scored.push({ room: r, score: s });
      }
    }
    scored.sort((a: FuzzyRoom, b: FuzzyRoom): number => {
      if (a.score !== b.score) {
        return b.score - a.score;
      }
      return b.room.lastTs - a.room.lastTs;
    });
    const top: TeamRoom[] = [];
    for (let i = 0; i < scored.length && i < 10; i++) {
      top.push(scored[i].room);
    }
    this.roomResults = top;
    if (this.debounceTimer >= 0) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
    if (v.trim().length === 0) {
      this.results = [];
      this.count = -1;
      this.nextBatch = '';
      this.hasMore = false;
      this.searchErr = '';
      this.searching = false;
      return;
    }
    this.debounceTimer = setTimeout((): void => {
      this.debounceTimer = -1;
      void this.runSearch('');
    }, 250);
  }

  private async runSearch(batch: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    const term: string = this.query.trim();
    if (c === null || term.length === 0) {
      return;
    }
    this.searching = true;
    this.searchErr = '';
    try {
      const page = await searchMessages(c, term, '', batch, 15);
      if (!page.ok) {
        this.searchErr = t($r('app.string.at_chat_action_failed'));
        this.searching = false;
        return;
      }
      if (batch.length === 0) {
        this.results = page.results.slice();
      } else {
        this.results = this.results.concat(page.results);
      }
      this.count = page.count;
      this.nextBatch = page.nextBatch;
      this.hasMore = page.nextBatch.length > 0;
    } catch (e) {
      this.searchErr = describeAtError(connLabel(c), e as Error);
    }
    this.searching = false;
  }

  // 上下文展开/收起（同一时刻只展开一张卡）
  private async expandContext(r: SearchResultItem): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    if (this.expanded === r.eventId) {
      this.expanded = '';
      this.ctxEvent = null;
      this.ctxBefore = [];
      this.ctxAfter = [];
      return;
    }
    this.expanded = r.eventId;
    this.ctxLoading = true;
    this.ctxEvent = null;
    this.ctxBefore = [];
    this.ctxAfter = [];
    try {
      const ctx = await fetchEventContext(c, r.roomId, r.eventId, 4);
      this.ctxEvent = ctx.event;
      this.ctxBefore = ctx.eventsBefore;
      this.ctxAfter = ctx.eventsAfter;
    } catch (e) {
      // 上下文拉取失败：展开区显示「暂无上下文」
    }
    this.ctxLoading = false;
  }

  // 直达房间 / 定位到聊天：pop 本页 + 深链（Index 收事件后切页签并压入房间页）
  private openRoom(r: TeamRoom): void {
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    st.pop(true);
    requestChatRoom(r.roomId, '');
  }

  private openResult(r: SearchResultItem): void {
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    st.pop(true);
    requestChatRoom(r.roomId, r.eventId);
  }

  private roomNameOf(r: TeamRoom): string {
    const n: string = roomDisplayName(r);
    return n.length > 0 ? n : r.roomId;
  }

  // ==================== 视图 ====================

  @Builder
  searchBox() {
    Row() {
      Image($r('app.media.magnifyingglass'))
        .width(18)
        .height(18)
        .fillColor($r('app.color.text_tertiary'))
        .margin({ left: 14 })
      TextInput({ placeholder: t($r('app.string.at_chat_search_ph')), text: $$this.query })
        .layoutWeight(1)
        .height(40)
        .fontSize(UiTokens.fsBody)
        .backgroundColor(Color.Transparent)
        .defaultFocus(true)
        .enterKeyType(EnterKeyType.Search)
        .onSubmit((): void => {
          void this.runSearch('');
        })
        .onChange((v: string): void => {
          this.onQuery(v);
        })
      if (this.query.length > 0) {
        // 清空为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Image($r('app.media.x'))
            .width(14)
            .height(14)
            .fillColor($r('app.color.text_tertiary'))
        }
        .width(28)
        .height(28)
        .padding(0)
        .borderRadius(14)
        .backgroundColor($r('app.color.card_bg'))
        .onClick((): void => {
          this.query = '';
          this.onQuery('');
        })
        .margin({ right: 6 })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .height(56)
    .backgroundColor($r('app.color.card_glass'))
    .borderRadius(20)
    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
    .margin({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 4 })
  }

  @Builder
  sectionHeader(title: string, sub: string) {
    Row() {
      Text(title)
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary_strong'))
      if (sub.length > 0) {
        Text(sub)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ left: 8 })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 4 })
    .margin({ top: 10, bottom: 8 })
  }

  @Builder
  roomRow(r: TeamRoom) {
    GlassCard({ onTap: (): void => { this.openRoom(r); } }) {
      Row() {
        // 头像 + 未读徽标（头像左上角；@ 我红 / 普通灰，>99 折叠 99+，同 ChatPaneRowBits 口径）
        Stack({ alignContent: Alignment.TopStart }) {
          Stack() {
            Circle()
              .width(42)
              .height(42)
              .fill(stripColor(r.roomId))
            Text(this.roomNameOf(r).substring(0, 1).toUpperCase())
              .fontSize(16)
              .fontColor(Color.White)
          }
          if (r.unread > 0) {
            Text(r.unread > 99 ? '99+' : `${r.unread}`)
              .fontSize(10.5)
              .fontColor(Color.White)
              .backgroundColor(r.unreadHighlight > 0 ? '#f5222d' : '#bfbfbf')
              .borderRadius(9)
              .height(18)
              .padding({ left: 6, right: 6 })
              .offset({ x: -8, y: -7 })
          }
        }
        Column() {
          // 房间名命中词 mark 高亮（Web MessageSearch 会话行 highlightParts(r.name) 同构）
          Text() {
            ForEach(hlPartsOf(this.roomNameOf(r), this.query.trim()), (p: HlPart): void => {
              Span(p.s)
                .fontColor($r('app.color.text_primary_strong'))
                .fontWeight(FontWeight.Medium)
                .textBackgroundStyle(p.hit
                  ? { color: markBgColor(this.isDark), radius: 3 }
                  : { color: Color.Transparent, radius: 0 })
            }, (p: HlPart): string => `r-${p.pos}`)
          }
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(formatChatTime(r.lastTs))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start).layoutWeight(1).margin({ left: 8 })
        Image($r('app.media.chevron_right'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
  }

  // 结果卡：与房内搜索面板共用（ChatSearchShared.SearchResultCard）
  @Builder
  resultCard(r: SearchResultItem) {
    SearchResultCard({
      r: r,
      query: this.query,
      showRoom: true,
      isDark: this.isDark,
      theme: this.theme,
      btnMaterial: this.btnMaterial,
      expanded: this.expanded === r.eventId,
      ctxLoading: this.ctxLoading,
      ctxEvent: this.expanded === r.eventId ? this.ctxEvent : null,
      ctxBefore: this.expanded === r.eventId ? this.ctxBefore : [],
      ctxAfter: this.expanded === r.eventId ? this.ctxAfter : [],
      onTap: (): void => {
        this.openResult(r);
      },
      onGoto: (): void => {
        this.openResult(r);
      },
      onToggle: (): void => {
        void this.expandContext(r);
      }
    })
  }

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：
    // ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在
    // 标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      // Web 抽屉标题同位：「搜索消息 · 全部房间」（后缀次要 0.7 透明度；
      // 后缀用独立 Text 而非 Span——SDK 明确 Span 不支持通用属性，opacity 会失效）
      Text(t($r('app.string.at_chat_search_title')))
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(` · ${t($r('app.string.at_chat_search_all_rooms'))}`)
        .fontSize(14)
        .opacity(0.7)
        .margin({ left: 2 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .height(56)
    .padding({ left: 80, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    HdsNavDestination() {
      Row() {
        Column() {
          // 沉浸：首子占位 = 栏体 106；searchBox 固定不滚，List 内容从其下滚入标题栏（平台 blur 罩住）
          Column()
            .width('100%')
            .height(UiTokens.secondaryTopInset)
          if (this.conn === null) {
            GlassCard({ gapTop: 48 }) {
              Column({ space: 10 }) {
                Image($r('app.media.magnifyingglass'))
                  .width(40)
                  .height(40)
                  .fillColor($r('app.color.text_tertiary'))
                Text(t($r('app.string.at_chat_unconnected_title')))
                  .fontSize(UiTokens.fsTitle)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary_strong'))
                Text(t($r('app.string.at_chat_unconnected_hint')))
                  .fontSize(UiTokens.fsSecondary)
                  .fontColor($r('app.color.text_secondary'))
                  .textAlign(TextAlign.Center)
                // 返回主页为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
                Button({ type: ButtonType.Normal, stateEffect: true }) {
                  Text(t($r('app.string.at_chat_goto_home')))
                    .fontColor(Color.White)
                    .fontSize(UiTokens.fsBody)
                }
                .width(160)
                .height(40)
                .borderRadius(12)
                .backgroundColor(accentColor(this.isDark))
                .onClick((): void => {
                  requestTab(0);
                })
              }
            }
          } else {
            this.searchBox()
            // 长列表虚拟化：消息搜索结果分页累积（15/页、加载更多无上限），
            // 旧版 Scroll+ForEach 全量实体化卡片；List 视口外条目不构建
            List() {
              if (this.query.trim().length > 0) {
                if (this.roomResults.length > 0) {
                  ListItem() {
                    this.sectionHeader(t($r('app.string.at_chat_search_sessions')),
                      t($r('app.string.at_chat_search_goto')))
                  }
                  ForEach(this.roomResults, (r: TeamRoom): void => {
                    ListItem() {
                      this.roomRow(r)
                    }
                  }, (r: TeamRoom): string => r.roomId)
                }
                ListItem() {
                  this.sectionHeader(t($r('app.string.at_chat_search_messages')),
                    this.count >= 0 ? tf($r('app.string.at_chat_search_count'), this.count) : '')
                }
                if (this.searching && this.results.length === 0) {
                  ListItem() {
                    Row() {
                      LoadingProgress()
                        .width(16)
                        .height(16)
                        .color($r('app.color.text_tertiary'))
                      Text(t($r('app.string.common_loading')))
                        .fontSize(UiTokens.fsSecondary)
                        .fontColor($r('app.color.text_tertiary'))
                        .margin({ left: 8 })
                    }
                    .width('100%')
                    .alignItems(VerticalAlign.Center)
                    .padding({ top: 18, bottom: 18 })
                  }
                }
                if (this.searchErr.length > 0) {
                  ListItem() {
                    Column({ space: 8 }) {
                      // Web MessageSearch 错误行：WarnIcon + 「搜索失败：」+ 原因（#ff4d4f 语义红）
                      Row() {
                        Image($r('app.media.triangle_alert'))
                          .width(12)
                          .height(12)
                          .fillColor($r('app.color.status_error'))
                        Text(`${t($r('app.string.at_chat_search_failed'))}：${this.searchErr}`)
                          .fontSize(UiTokens.fsSecondary)
                          .fontColor($r('app.color.status_error'))
                          .layoutWeight(1)
                          .margin({ left: 4 })
                          .wordBreak(WordBreak.BREAK_ALL)
                      }
                      .width('100%')
                      .alignItems(VerticalAlign.Center)
                      // 重试为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
                      Button({ type: ButtonType.Normal, stateEffect: true }) {
                        Text(t($r('app.string.common_retry')))
                          .fontColor(Color.White)
                          .fontSize(UiTokens.fsBody)
                      }
                      .width(120)
                      .height(36)
                      .borderRadius(12)
                      .backgroundColor(accentColor(this.isDark))
                      .onClick((): void => {
                        void this.runSearch('');
                      })
                    }
                    .width('100%')
                    .alignItems(HorizontalAlign.Start)
                    .padding({ top: 18, bottom: 18 })
                  }
                }
                ForEach(this.results, (r: SearchResultItem): void => {
                  ListItem() {
                    this.resultCard(r)
                  }
                }, (r: SearchResultItem): string => r.eventId)
                if (!this.searching && this.searchErr.length === 0 && this.results.length === 0) {
                  ListItem() {
                    Text(t($r('app.string.at_chat_search_empty')))
                      .fontSize(UiTokens.fsSecondary)
                      .fontColor($r('app.color.text_tertiary'))
                      .width('100%')
                      .textAlign(TextAlign.Center)
                      .padding({ top: 18, bottom: 18 })
                  }
                }
                if (this.hasMore) {
                  ListItem() {
                    // 加载更多为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
                    Button({ type: ButtonType.Normal, stateEffect: true }) {
                      Text(t($r('app.string.at_chat_search_more')))
                        .fontColor(Color.White)
                        .fontSize(UiTokens.fsBody)
                    }
                    .width('100%')
                    .height(40)
                    .borderRadius(12)
                    .backgroundColor(accentColor(this.isDark))
                    .margin({ top: 10 })
                    .onClick((): void => {
                      if (this.hasMore) {
                        void this.runSearch(this.nextBatch);
                      }
                    })
                  }
                }
              }
            }
            .width('100%')
            .layoutWeight(1)
            .scrollBar(BarState.Auto)
            .align(Alignment.Top)
            .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
            .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
          }
        }
        .width(wideClampW(this.pageW))
        .height('100%')
        // 二级页底部只留手势条占位（A 项口径）；顶部让位交给首子占位
        .padding({ bottom: UiTokens.secondaryEndInset })
        .backgroundColor($r('app.color.page_bg'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.page_bg'))
      .onAreaChange(this.onPageArea)
    }
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .customTransition((op: NavigationOperation, isEnter: boolean)
      : Array<NavDestinationTransition> | undefined => slideCoverTransition(op, isEnter,
        (v: string): void => { this.pageX = v; }))
    .translate({ x: this.pageX })
    .onBackPressed((): boolean => popSelfOnBack(this.stack))
    .titleBar({
      style: {
        scrollEffectOpts: {
          // enableScrollEffect=false：只生效 originalStyle，避免滚动时切到 scrollEffectStyle 丢失模糊
          enableScrollEffect: false,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        blurStrategy: BlurStrategy.ENABLE,
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            // 蒙层外扩必须落在生效态（originalStyle），否则静止态穿透范围不足
            maskExtraHeight: 0.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        },
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.ADAPTIVE,
          materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
        },
        scrollEffectStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        }
      },
      content: {
        // 自绘标题栏：栏高/安全区仍由 HDS 托管，配色跟随页面（深浅色一致）
        stackBuilder: (): void => {
          this.customTitleBar()
        },
        divider: {
          showType: DividerShowType.OFF
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
