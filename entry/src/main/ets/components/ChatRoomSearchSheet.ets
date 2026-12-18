/*
 * 房内搜索面板（按业界做法重做 —— Element / 微信 / 飞书搜索交互）：
 *   - 顶部固定搜索框（带清除），其下一行分类 tab（全部 / 消息 / 文件 / 成员，横滚不换行）；
 *   - 消息 = Matrix 全文搜索（输入 250ms 防抖、Enter 立即、nextBatch 翻页）——结果卡与
 *     跨房间页共用 SearchResultCard（命中词高亮 + 上下文预览 + 定位到聊天）；
 *   - 文件 = 房间项目任务文件（fetchWorkflowProjects → roomMatchesProject → tasks_detail，
 *     与 ChatProjectFilesPanel 同源取数管线），客户端过滤（文件名 / 路径 / 项目 / 指派人）；
 *   - 成员 = 房内成员列表（memberListFor），客户端过滤（显示名 / mxid / 工作名）；
 *   - 全部 = 三区归并（无命中的分区自动隐藏；三类均空 → 总空态）；
 *   - 手机单列 / 平板·PC 两栏（pageW >= BP_2COL：左分类纵列、右结果区）；
 *   - 点消息 = 定位 + 展开上下文（onJump 复用既有 jump 链）；点文件 = 系统预览
 *     （与产物 tab 同通道）；点成员 = 成员详情卡（宿主 onMemberTap）；
 *   - 重新打开（openSeq 变化）重置全部状态（Web 关闭时重置语义）。
 * 不套 DialogFrame：搜索框需固定顶部、结果区独立滚动，DialogFrame 的整区 Scroll
 * 会把输入框一起滚走；容器尺寸 / 玻璃材质仍由 moduleDialogOptions 提供。
 */
import { uiMaterial } from '@kit.ArkUI';
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot } from '../theme/ThemeManager';
import { accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { BP_2COL } from '../theme/Breakpoints';
import { t, tf } from '../services/I18n';
import { AtConnection, emptyConnection, connLabel } from '../services/ConnectionStore';
import { describeAtError } from '../services/ConnectionService';
import {
  RoomMessage,
  SearchResultItem,
  searchMessages,
  fetchEventContext,
  fetchBinary
} from '../services/AtChat';
import {
  fetchWorkflowProjects,
  fetchProjectWorkflowDetail,
  parseTaskDetails,
  roomMatchesProject,
  artifactApiPath,
  TaskDetail,
  WorkflowEvent,
  WfLoadResult
} from '../services/AtWorkflow';
import {
  safeNameOf,
  defaultNameOf,
  saveBytesToCache,
  canSystemPreview,
  openCachedFilePreview,
  storageFailText
} from '../services/MediaActions';
import {
  RoomFileHit,
  SearchResultCard,
  fileBaseNameOf,
  filterFileHits,
  filterMemberHits,
  tabCountsOf,
  allEmptyOf,
  debounceOnInput,
  debounceDueOf,
  SearchCatState,
  SearchDebounceState,
  SearchTabCounts
} from './ChatSearchShared';
import { memberListFor, MemberListItem } from './ChatRoomData';
import {
  SearchTabChips,
  SearchTabItem,
  SearchFileHitCard,
  SearchMemberHitRow,
  searchSectionTitle
} from './ChatRoomSearchParts';

// 防抖窗口（B 房内口径，与跨房间页一致）
const SEARCH_DEBOUNCE_MS: number = 250;
// 两栏左列宽（vp）：分类纵列
const TWO_COL_TAB_W: number = 180;

@Component
export struct ChatRoomSearchSheet {
  conn: AtConnection = emptyConnection();
  roomId: string = '';
  userId: string = '';
  roomName: string = '';
  roomTopic: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  theme: ThemeSnapshot = ThemeManager.get().snapshot();
  members: Record<string, Object> = {};
  // 宿主页宽（vp）：pageW >= BP_2COL 升两栏（左分类 / 右结果）
  pageW: number = 0;
  // 每次打开自增：面板实例复用时 @Watch 重置（实例重建则初始即干净）
  @Prop @Watch('onOpenSeqChange') openSeq: number = 0;
  // 定位到消息（宿主：关面板 + 房内容器滚动 / 高亮或上下文卡回溯）
  onJump: (eventId: string) => void = (eventId: string): void => {};
  // 点成员命中（宿主：关搜索面板开成员详情卡）
  onMemberTap: (mxid: string) => void = (mxid: string): void => {};

  // —— 输入 / 分类 ——
  @State query: string = '';
  @State tab: string = 'all';
  // —— 消息（Matrix 全文搜索） ——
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
  // —— 文件（项目任务文件，客户端过滤） ——
  @State filesLoading: boolean = false;
  @State filesErr: string = '';
  @State fileAll: RoomFileHit[] = [];
  @State fileLoaded: boolean = false;
  // 取数世代：重置后在途回调拒收
  private fileSeq: number = 0;
  // 预览在途锁（同 ChatProjectFilesPanel busyKey 口径，单条即够）
  private previewBusy: boolean = false;

  private debounceState: SearchDebounceState = new SearchDebounceState();
  private debounceTimer: number = -1;
  private btnMaterial: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN,
    interactive: true,
    lightEffect: {}
  });

  aboutToDisappear(): void {
    this.cancelDebounce();
  }

  private onOpenSeqChange(): void {
    this.resetAll();
  }

  private resetAll(): void {
    this.cancelDebounce();
    this.query = '';
    this.tab = 'all';
    this.searching = false;
    this.searchErr = '';
    this.results = [];
    this.count = -1;
    this.nextBatch = '';
    this.hasMore = false;
    this.expanded = '';
    this.ctxLoading = false;
    this.ctxEvent = null;
    this.ctxBefore = [];
    this.ctxAfter = [];
    this.filesLoading = false;
    this.filesErr = '';
    this.fileAll = [];
    this.fileLoaded = false;
    this.fileSeq++;
    this.debounceState = new SearchDebounceState();
  }

  // ==================== 布局 ====================

  private twoCol(): boolean {
    return this.pageW >= BP_2COL;
  }

  private termNow(): string {
    return this.query.trim();
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    if (this.twoCol()) {
      // 两栏（平板 / PC）：左分类纵列 + 右结果区（搜索框固定在右栏顶）
      Row() {
        Column() {
          SearchTabChips({
            tabs: this.tabItemsOf(),
            active: this.tab,
            isDark: this.isDark,
            vertical: true,
            onSelect: (key: string): void => {
              this.pickTab(key);
            }
          })
        }
        .width(TWO_COL_TAB_W)
        .padding({ left: 16, right: 12, top: 16, bottom: 16 })
        .alignItems(HorizontalAlign.Start)
        Divider()
          .vertical(true)
          .strokeWidth(1)
          .color($r('app.color.line'))
        Column() {
          this.searchInputRow()
          this.resultsArea()
        }
        .layoutWeight(1)
        .padding({ bottom: 12 })
      }
      .width('100%')
      .height('100%')
    } else {
      // 单列（手机）：搜索框 + 横滚 tab 固定顶部，结果区独立滚动
      Column() {
        this.searchInputRow()
        SearchTabChips({
          tabs: this.tabItemsOf(),
          active: this.tab,
          isDark: this.isDark,
          vertical: false,
          onSelect: (key: string): void => {
            this.pickTab(key);
          }
        })
        .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
        .margin({ top: 10, bottom: 4 })
        this.resultsArea()
      }
      .width('100%')
      .height('100%')
      .padding({ bottom: 12 })
    }
  }

  // 顶部固定搜索框（带清除）
  @Builder
  searchInputRow() {
    Row() {
      Image($r('app.media.magnifyingglass'))
        .width(18)
        .height(18)
        .fillColor($r('app.color.text_tertiary'))
      TextInput({ placeholder: t($r('app.string.at_chat_search_ph_full')), text: $$this.query })
        .layoutWeight(1)
        .height(44)
        .fontSize(UiTokens.fsBody)
        .backgroundColor(Color.Transparent)
        .defaultFocus(true)
        .enterKeyType(EnterKeyType.Search)
        .onSubmit((): void => {
          this.submitNow();
        })
        .onChange((v: string): void => {
          this.onQuery(v);
        })
      if (this.query.length > 0) {
        // 清空为瞬时动作（无选中语义）→ 真 Button
        Button() {
          Image($r('app.media.x'))
            .width(14)
            .height(14)
            .fillColor($r('app.color.text_tertiary'))
        }
        .type(ButtonType.Normal)
        .width(28)
        .height(28)
        .padding(0)
        .borderRadius(14)
        .backgroundColor($r('app.color.card_bg'))
        .onClick((): void => {
          this.onQuery('');
        })
        .margin({ right: 4 })
      }
    }
    .width('100%')
    .height(56)
    .alignItems(VerticalAlign.Center)
    .backgroundColor($r('app.color.card_glass'))
    .borderRadius(20)
    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
    .margin({ top: 12, left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
  }

  // ==================== 结果区（独立滚动） ====================

  @Builder
  resultsArea() {
    Scroll() {
      Column() {
        if (this.conn === null) {
          this.stateBlock(t($r('app.string.at_chat_unconnected_title')))
        } else if (this.termNow().length === 0) {
          this.stateBlock(t($r('app.string.at_chat_search_hint_enter')))
        } else if (this.tab === 'all') {
          if (this.allEmptyNow()) {
            this.stateBlock(t($r('app.string.at_chat_search_all_empty')))
          } else {
            // 分区（只显有命中 / 在途 / 出错的区）
            if (this.count > 0) {
              searchSectionTitle(t($r('app.string.at_chat_search_messages')), this.count)
              this.messageCards()
            }
            if (this.fileLoaded && !this.filesErr && this.fileHitsOf().length > 0) {
              searchSectionTitle(t($r('app.string.at_chat_search_tab_files')), this.fileHitsOf().length)
              this.fileCards()
            }
            if (this.memberHitsOf().length > 0) {
              searchSectionTitle(t($r('app.string.at_chat_search_tab_members')), this.memberHitsOf().length)
              this.memberRows()
            }
            // 状态行（加载 / 错误）殿后，保证「全部」tab 任何时刻不空白
            if (this.searching && this.count <= 0) {
              this.loadingLine(t($r('app.string.common_loading')))
            }
            if (this.searchErr.length > 0) {
              this.errorLine(`${t($r('app.string.at_chat_search_failed'))}：${this.searchErr}`)
            }
            if (this.filesLoading) {
              this.loadingLine(t($r('app.string.at_chat_search_files_loading')))
            }
            if (this.filesErr.length > 0) {
              this.errorLine(`${t($r('app.string.at_chat_search_files_failed'))}：${this.filesErr}`)
            }
          }
        } else if (this.tab === 'messages') {
          this.messageSection()
        } else if (this.tab === 'files') {
          this.fileSection()
        } else {
          this.memberSection()
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ bottom: 24 })
    }
    .scrollBar(BarState.Auto)
    .layoutWeight(1)
    .width('100%')
  }

  // —— 消息（独立 tab：错误 / 加载 / 计数 / 卡 / 空 / 加载更多 全态） ——
  @Builder
  messageSection() {
    if (this.searchErr.length > 0) {
      this.errorLine(`${t($r('app.string.at_chat_search_failed'))}：${this.searchErr}`)
    }
    if (this.searching && this.count <= 0) {
      this.loadingLine(t($r('app.string.common_loading')))
    }
    if (this.count > 0) {
      Text(tf($r('app.string.at_chat_search_count'), this.count))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({ top: 8, bottom: 2 })
      this.messageCards()
      this.loadMoreButton()
    }
    if (!this.searching && this.searchErr.length === 0 && this.count === 0) {
      this.stateBlock(t($r('app.string.at_chat_search_empty')))
    }
  }

  // —— 文件（独立 tab：加载 / 错误 / 空 / 卡） ——
  @Builder
  fileSection() {
    if (!this.fileLoaded) {
      this.loadingLine(t($r('app.string.at_chat_search_files_loading')))
    } else if (this.filesErr.length > 0) {
      this.errorLine(`${t($r('app.string.at_chat_search_files_failed'))}：${this.filesErr}`)
    } else if (this.fileHitsOf().length === 0) {
      this.stateBlock(t($r('app.string.at_chat_search_files_empty')))
    } else {
      Text(tf($r('app.string.at_chat_search_hits'), this.fileHitsOf().length))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({ top: 8, bottom: 2 })
      this.fileCards()
    }
  }

  // —— 成员（独立 tab：空 / 行；纯客户端无加载态） ——
  @Builder
  memberSection() {
    if (this.memberHitsOf().length === 0) {
      this.stateBlock(t($r('app.string.at_chat_search_members_empty')))
    } else {
      Text(tf($r('app.string.at_chat_search_hits'), this.memberHitsOf().length))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({ top: 8, bottom: 2 })
      this.memberRows()
    }
  }

  @Builder
  messageCards() {
    ForEach(this.results, (r: SearchResultItem): void => {
      SearchResultCard({
        r: r,
        query: this.query,
        showRoom: false,
        isDark: this.isDark,
        theme: this.theme,
        members: this.members,
        btnMaterial: this.btnMaterial,
        expanded: this.expanded === r.eventId,
        ctxLoading: this.ctxLoading,
        ctxEvent: this.expanded === r.eventId ? this.ctxEvent : null,
        ctxBefore: this.expanded === r.eventId ? this.ctxBefore : [],
        ctxAfter: this.expanded === r.eventId ? this.ctxAfter : [],
        onTap: (): void => {
          this.tapResult(r);
        },
        onGoto: (): void => {
          this.gotoResult(r);
        },
        onToggle: (): void => {
          void this.expandContext(r);
        }
      })
    }, (r: SearchResultItem): string => r.eventId)
  }

  @Builder
  fileCards() {
    ForEach(this.fileHitsOf(), (f: RoomFileHit): void => {
      SearchFileHitCard({
        hit: f,
        query: this.query,
        isDark: this.isDark,
        onTap: (): void => {
          void this.openFilePreview(f);
        }
      })
    }, (f: RoomFileHit): string => `${f.runId}/${f.taskId}/${f.kind}/${f.path}`)
  }

  @Builder
  memberRows() {
    ForEach(this.memberHitsOf(), (m: MemberListItem): void => {
      SearchMemberHitRow({
        item: m,
        query: this.query,
        isDark: this.isDark,
        onTap: (): void => {
          this.onMemberTap(m.mxid);
        }
      })
    }, (m: MemberListItem): string => m.mxid)
  }

  @Builder
  loadMoreButton() {
    if (this.hasMore) {
      // 加载下一页为瞬时动作（无选中语义）→ 真 Button
      Button(t($r('app.string.at_chat_search_more')))
        .type(ButtonType.Normal)
        .width('100%')
        .height(40)
        .borderRadius(12)
        .fontSize(UiTokens.fsBody)
        .fontColor(Color.White)
        .backgroundColor(accentColor(this.isDark))
        .margin({ top: 10 })
        .onClick((): void => {
          if (this.hasMore) {
            void this.runSearch(this.nextBatch);
          }
        })
    }
  }

  // —— 通用状态块 ——
  @Builder
  stateBlock(text: string) {
    Text(text)
      .fontSize(UiTokens.fsSecondary)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .textAlign(TextAlign.Center)
      .padding({ top: 48, bottom: 48 })
  }

  @Builder
  loadingLine(text: string) {
    Row() {
      LoadingProgress()
        .width(16)
        .height(16)
        .color($r('app.color.text_tertiary'))
      Text(text)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ left: 8 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 14, bottom: 14 })
  }

  @Builder
  errorLine(text: string) {
    Text(text)
      .fontSize(UiTokens.fsSecondary)
      .fontColor($r('app.color.status_error'))
      .width('100%')
      .wordBreak(WordBreak.BREAK_ALL)
      .padding({ top: 10, bottom: 4 })
  }

  // ==================== 输入 / 分类编排 ====================

  // 输入变化：记防抖时间戳 + 250ms 调度（判定走 debounceDueOf 纯逻辑）
  private onQuery(v: string): void {
    this.query = v;
    debounceOnInput(this.debounceState, Date.now());
    if (v.trim().length === 0) {
      // 清空即复位全部结果（Web 同语义）
      this.cancelDebounce();
      this.resetResults();
      return;
    }
    this.expanded = '';
    this.ctxLoading = false;
    this.ctxEvent = null;
    this.ctxBefore = [];
    this.ctxAfter = [];
    this.cancelDebounce();
    this.debounceTimer = setTimeout((): void => {
      this.debounceTimer = -1;
      this.fireSearch();
    }, SEARCH_DEBOUNCE_MS);
  }

  // Enter = 立即（不等防抖窗口）
  private submitNow(): void {
    this.cancelDebounce();
    if (this.termNow().length > 0) {
      this.fireSearch();
    }
  }

  private cancelDebounce(): void {
    if (this.debounceTimer >= 0) {
      clearTimeout(this.debounceTimer);
      this.debounceTimer = -1;
    }
  }

  // 按当前分类取数：消息走服务端搜索，文件走项目文件管线，成员纯客户端即时
  private fireSearch(): void {
    if (!debounceDueOf(this.debounceState, Date.now(), SEARCH_DEBOUNCE_MS)) {
      return;
    }
    const term: string = this.termNow();
    if (term.length === 0) {
      return;
    }
    if (this.tab === 'all' || this.tab === 'messages') {
      void this.runSearch('');
    }
    if (this.tab === 'all' || this.tab === 'files') {
      void this.ensureFiles();
    }
  }

  private pickTab(key: string): void {
    if (key === this.tab) {
      return;
    }
    this.tab = key;
    this.expanded = '';
    this.ctxLoading = false;
    this.ctxEvent = null;
    this.ctxBefore = [];
    this.ctxAfter = [];
    // 切到数据未就绪的分类时现取（消息未查过 / 文件未加载过）
    if (this.termNow().length > 0) {
      if ((key === 'all' || key === 'messages') && this.count < 0) {
        void this.runSearch('');
      }
      if (key === 'all' || key === 'files') {
        void this.ensureFiles();
      }
    }
  }

  private resetResults(): void {
    this.searching = false;
    this.searchErr = '';
    this.results = [];
    this.count = -1;
    this.nextBatch = '';
    this.hasMore = false;
    this.filesLoading = false;
    this.filesErr = '';
    this.fileAll = [];
    this.fileLoaded = false;
    this.fileSeq++;
  }

  // ==================== 消息搜索（服务端） ====================

  private async runSearch(batch: string): Promise<void> {
    const c: AtConnection = this.conn;
    const term: string = this.termNow();
    if (c === null || term.length === 0) {
      return;
    }
    this.searching = true;
    this.searchErr = '';
    try {
      const page = await searchMessages(c, term, this.roomId, batch, 15);
      if (!page.ok) {
        // 服务端 detail（502 透传 Matrix 错误原因）优先，缺省才回退泛化提示
        this.searchErr = page.err.length > 0 ? page.err : t($r('app.string.at_chat_action_failed'));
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

  // 上下文展开 / 收起（同一时刻只展开一张卡）
  private async expandContext(r: SearchResultItem): Promise<void> {
    const c: AtConnection = this.conn;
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

  // 卡体点按 = 定位 + 展开上下文预览
  private tapResult(r: SearchResultItem): void {
    this.onJump(r.eventId);
    void this.expandContext(r);
  }

  // 「定位到聊天」按钮 = 只定位（不切换展开态）
  private gotoResult(r: SearchResultItem): void {
    this.onJump(r.eventId);
  }

  // ==================== 文件取数（项目任务文件，与 ChatProjectFilesPanel 同源） ====================

  // 懒加载：首次切到含文件分类时拉一次，之后查询词变化只走客户端过滤
  private async ensureFiles(): Promise<void> {
    const c: AtConnection = this.conn;
    if (c === null || this.fileLoaded || this.filesLoading) {
      return;
    }
    const seq: number = this.fileSeq;
    this.filesLoading = true;
    this.filesErr = '';
    try {
      const hits: RoomFileHit[] = [];
      const res: WfLoadResult = await fetchWorkflowProjects(c, false);
      if (seq !== this.fileSeq) {
        return;
      }
      if (!res.apiOk) {
        this.filesErr = res.failReason.length > 0 ? res.failReason : t($r('app.string.at_chat_action_failed'));
        // 失败也算「已知」：错误行显形，不反复重拉
        this.fileLoaded = true;
        return;
      }
      // 并发 4：逐项目串行 /workflow 在项目多时把文件面板首拉拖长（ArtifactsPage 分片同口径）；
      // 片内结果按项目归桶、片序拼接，hits 顺序与串行版一致；单项目失败容错跳过不变
      const matched: WorkflowEvent[] = [];
      for (const ev of res.events) {
        if (roomMatchesProject(this.roomId, this.roomName, this.roomTopic, ev)) {
          matched.push(ev);
        }
      }
      const CONC: number = 4;
      for (let i = 0; i < matched.length; i += CONC) {
        const chunk: WorkflowEvent[] = matched.slice(i, i + CONC);
        const perEv: RoomFileHit[][] = await Promise.all(
          chunk.map(async (ev: WorkflowEvent): Promise<RoomFileHit[]> => {
            const got: RoomFileHit[] = [];
            try {
              const wf: Record<string, Object> = await fetchProjectWorkflowDetail(c, ev.runId, ev.teamId);
              const v: Object = wf['tasks_detail'];
              const details: TaskDetail[] = parseTaskDetails(Array.isArray(v) ? v as Object[] : []);
              for (const d of details) {
                this.pushFileHit(got, ev, d, d.resultPath, 'result');
                this.pushFileHit(got, ev, d, d.specPath, 'spec');
                for (const p of d.deliverables) {
                  this.pushFileHit(got, ev, d, p, 'deliverable');
                }
              }
            } catch (e) {
              // 搜索聚合容单项目失败（文件面板是逐项目显形，这里聚合口径从简）
            }
            return got;
          }));
        for (const got of perEv) {
          for (const h of got) {
            hits.push(h);
          }
        }
      }
      if (seq !== this.fileSeq) {
        return;
      }
      this.fileAll = hits;
      this.fileLoaded = true;
    } catch (e) {
      if (seq !== this.fileSeq) {
        return;
      }
      this.filesErr = describeAtError(connLabel(c), e as Error);
      this.fileLoaded = true;
    }
    if (seq === this.fileSeq) {
      this.filesLoading = false;
    }
  }

  private pushFileHit(out: RoomFileHit[], ev: WorkflowEvent, d: TaskDetail, path: string,
    kind: string): void {
    if (path.trim().length === 0 || d.taskId.length === 0) {
      return;
    }
    const f: RoomFileHit = new RoomFileHit();
    f.runId = ev.runId;
    f.taskId = d.taskId;
    f.kind = kind;
    f.path = path;
    f.projectTitle = ev.title;
    f.assignee = d.assignedTo;
    out.push(f);
  }

  // 文件点按 = 预览（与产物 tab 同通道：鉴权下载 → 沙箱缓存 → 系统预览）
  private async openFilePreview(f: RoomFileHit): Promise<void> {
    const c: AtConnection = this.conn;
    if (c === null || this.previewBusy) {
      return;
    }
    this.previewBusy = true;
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const bytes: Uint8Array = await fetchBinary(c, artifactApiPath(f.runId, f.taskId, f.path));
      const base: string = fileBaseNameOf(f.path);
      const name: string = safeNameOf(base.length > 0 ? base : defaultNameOf('file'), 'file');
      const saved: string = saveBytesToCache(ctx, bytes, name);
      if (canSystemPreview(name)) {
        await openCachedFilePreview(ctx, saved, name);
      } else {
        this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_no_preview')) });
      }
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({
        message: storageFailText(e as Error, t($r('app.string.at_art_download_failed')))
      });
    }
    this.previewBusy = false;
  }

  // ==================== 派生数据（build 期计算） ====================

  private fileHitsOf(): RoomFileHit[] {
    return filterFileHits(this.fileAll, this.query);
  }

  private memberHitsOf(): MemberListItem[] {
    return filterMemberHits(memberListFor(this.members, this.roomId, this.userId), this.query);
  }

  // 分类 tab 条目（count -1 = 未定不显数字：消息未查 / 文件未加载）
  private tabItemsOf(): SearchTabItem[] {
    const all: SearchTabItem = new SearchTabItem();
    all.key = 'all';
    all.label = t($r('app.string.common_all'));
    const msg: SearchTabItem = new SearchTabItem();
    msg.key = 'messages';
    msg.label = t($r('app.string.at_chat_search_messages'));
    const file: SearchTabItem = new SearchTabItem();
    file.key = 'files';
    file.label = t($r('app.string.at_chat_search_tab_files'));
    const mem: SearchTabItem = new SearchTabItem();
    mem.key = 'members';
    mem.label = t($r('app.string.at_chat_search_tab_members'));
    if (this.termNow().length > 0) {
      msg.count = this.count;
      file.count = this.fileLoaded ? this.fileHitsOf().length : -1;
      mem.count = this.memberHitsOf().length;
      if (this.count >= 0 && this.fileLoaded) {
        const c: SearchTabCounts = tabCountsOf(this.count, this.fileHitsOf().length, this.memberHitsOf().length);
        all.count = c.all;
      }
    }
    const out: SearchTabItem[] = [];
    out.push(all);
    out.push(msg);
    out.push(file);
    out.push(mem);
    return out;
  }

  // 「全部」tab 总空态（纯判定 allEmptyOf：三类均已知 + 零命中 + 无在途 + 无错误）
  private allEmptyNow(): boolean {
    const m: SearchCatState = {
      known: this.count >= 0,
      hits: this.count > 0 ? this.count : 0,
      busy: this.searching,
      err: this.searchErr.length > 0
    };
    const f: SearchCatState = {
      known: this.fileLoaded,
      hits: this.fileHitsOf().length,
      busy: this.filesLoading,
      err: this.filesErr.length > 0
    };
    return allEmptyOf(m, f, this.memberHitsOf().length);
  }
}
