/*
 * Worker 会话只读面板——Web 插件 WorkerChats 家族
 * （WorkerChats.tsx 列表 / WorkerChatsDetail.tsx 详情 / WorkerChatsSteps.tsx 步骤 pill /
 * WorkerChatsShared.tsx 解析）的 ArkUI 原生移植。渲染按 QwenPaw 会话台语义（不是 Element）：
 *   reasoning → thinking 灰块 / TOOL_LIKE 12 类 → 紧凑标签行（160 截断 + failed 红）/
 *   steps pill 收起 = 子内容完全不渲染（懒渲染，LazyAccordion destroyOnClose 同款）/
 *   未知块单行 ≤120（绝不整段 RAW JSON）。
 * 只读：无发送 UI。404 = 节占位（非空列表，不可探测）。
 *
 * 实时双通道（对齐 Web usePoller 10s + SSE refreshTick 300ms 防抖，本端轮询档取 15s）：
 *   ① SSE 主路径：AtLive room_message 帧（SyncEngine 事件总线）→ 300ms 合并窗 → refreshOpenChat；
 *   ② 15s AtPoller 兜底：仅详情打开时活跃（openDetail start / closeDetail·aboutToDisappear stop，
 *      前后台门控由 AtPoller 内置）。
 *
 * 入口（ChatRoomPane 成员菜单「查看会话」）：群聊点 Worker 头像 → 半模态
 * （窄屏底部 / 宽屏居中，moduleSheetOptions 同线程面板形态）。
 */

import { t, tf } from '../services/I18n';
import { AtConnection } from '../services/ConnectionStore';
import {
  WorkerChatSpec, WorkerChatMessage, WorkerChatDetail, WcGate,
  fetchWorkerChats, fetchWorkerChat, fetchWorkerChatStatus, gateOf
} from '../services/WorkerChats';
import {
  WcExtracted, WcDetailItem, WcMsgPart, WcStepRef,
  channelColorOf, channelLabelOf, formatTime, groupTurns
} from '../services/WorkerChatsParse';
import { onRoomFrame, offRoomFrame, AtRoomFrame } from '../services/AtLive';
import { AtPoller } from '../services/AtPoller';
import { Markdown, MarkdownOptions } from '../vendor/markdown/Index';
import { WorkerSessionDot } from './WorkerSessionDot';
import { accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { ConfigurationConstant } from '@kit.AbilityKit';

// SSE 合并窗（Web refreshTick debounce 300ms 同款：高频帧合并成一次请求）
const SSE_DEBOUNCE_MS: number = 300;
// 轮询兜底间隔（任务口径 15s；Web usePoller 10s 为本端档位的放宽）
const POLL_MS: number = 15000;
// assistant 气泡 markdown 正文截断（Web MdText maxLength 4000 同款）
const MD_MAX_LEN: number = 4000;
// 步骤行 thinking/文本截断（Web StepLine 150 截断同款）
const STEP_TEXT_MAX: number = 150;

@Component
export struct WorkerChatsPanel {
  // 宿主参数（只读面板：无发送 UI）
  workerName: string = '';
  conn: AtConnection | null = null;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  // 列表态
  @State gate: string = '';           // '' | '404' | 'notoken' | 'denied' | 'err'
  @State gateMsg: string = '';
  @State chats: WorkerChatSpec[] = [];
  @State loading: boolean = false;
  @State tab: string = 'active';      // 'active' | 'archived'
  @State sortKey: string = 'updated'; // 'updated' | 'created' | 'name'
  // 详情态（spec 字段拆开存 @State 字符串：build 内免 null 收窄，对齐仓内行模型口径）
  @State openId: string = '';
  @State detailName: string = '';
  @State detailChannel: string = '';
  @State detailSessionId: string = '';
  @State detailUserId: string = '';
  @State detailCreatedAt: string = '';
  @State detailUpdatedAt: string = '';
  @State msgs: WorkerChatMessage[] = [];
  @State turns: WcDetailItem[] = [];
  @State detailLoading: boolean = false;
  @State detailErr: string = '';
  // 会话状态灯（/status 端点；'' = 404 旧 runtime → 隐藏）
  @State status: string = '';
  // steps pill 展开态（key = 段首消息序号；默认收起，收起不渲染子内容）
  @State pillStates: Record<string, boolean> = {};
  // 实时双通道（aboutToDisappear 全清）
  private poller: AtPoller | null = null;
  private sseTimer: number = -1;
  // 贴底跟随（isAtEnd 唯一判据，ChatRoomPane syncBottomFab 同款口径）
  private scroller: Scroller = new Scroller();
  private nearBottom: boolean = true;
  // Markdown options 一次性构造（每次渲染新建会让 Markdown 反复重解析 → 流式渲染卡顿）
  private mdOpts: MarkdownOptions = { darkMode: false };
  private roomFrameCb: (f: AtRoomFrame) => void = (f: AtRoomFrame): void => {
    this.onRoomFrameArrived();
  };

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    this.mdOpts = { darkMode: this.isDark };
    onRoomFrame(this.roomFrameCb);
    void this.loadChats();
  }

  aboutToDisappear(): void {
    offRoomFrame(this.roomFrameCb);
    this.clearSseTimer();
    this.stopPoller();
  }

  // ==================== 实时双通道 ====================

  // ① SSE 主路径：room_message 帧（SyncEngine 总线，替代插件 SSE）→ 详情打开时
  // 300ms 合并窗后刷新一轮（合并窗内后续帧不再重排定时器）
  private onRoomFrameArrived(): void {
    if (this.openId.length === 0) {
      return;
    }
    if (this.sseTimer >= 0) {
      return;
    }
    this.sseTimer = setTimeout((): void => {
      this.sseTimer = -1;
      void this.refreshOpenChat();
    }, SSE_DEBOUNCE_MS);
  }

  private clearSseTimer(): void {
    if (this.sseTimer >= 0) {
      clearTimeout(this.sseTimer);
      this.sseTimer = -1;
    }
  }

  // ② 15s 轮询兜底（仅详情打开时活跃；前后台门控 AtPoller 内置）
  private startPoller(): void {
    if (this.poller === null) {
      this.poller = new AtPoller((): Promise<boolean> => {
        return this.refreshOpenChat();
      }, POLL_MS);
    }
    this.poller.start();
  }

  private stopPoller(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  // 双通道共享刷新主路径：详情 + 状态灯。单端点失败不拖累另一端
  // （Web Promise.allSettled 同款语义）；非 404 详情失败返回 false 计入轮询退避
  private async refreshOpenChat(): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    const oid: string = this.openId;
    if (c === null || oid.length === 0 || this.workerName.length === 0) {
      return true;
    }
    let ok: boolean = true;
    try {
      const d: WorkerChatDetail = await fetchWorkerChat(c, this.workerName, oid);
      if (oid === this.openId) {
        this.applyDetail(d);
      }
    } catch (e) {
      const g: WcGate = gateOf(e as Error);
      if (g.code === '404') {
        if (oid === this.openId) {
          this.detailErr = t($r('app.string.at_chats_detail_404'));
        }
      } else {
        ok = false; // 既有展示保留，仅计失败退避
      }
    }
    try {
      const st: string = await fetchWorkerChatStatus(c, this.workerName, oid);
      if (oid === this.openId && (st === 'running' || st === 'idle')) {
        this.status = st;
      }
    } catch (e) {
      // /status 仅 QwenPaw ≥2.2.1：404 = 旧 runtime → 隐藏灯（不视为失败）
    }
    return ok;
  }

  // 变更检测（Web 同款：长度 + 末行 JSON 相等 → 跳过，避免无变化整面板重渲）
  private applyDetail(d: WorkerChatDetail): void {
    const next: WorkerChatMessage[] = d.messages;
    const prev: WorkerChatMessage[] = this.msgs;
    if (prev.length === next.length && (next.length === 0 ||
      JSON.stringify(prev[prev.length - 1]) === JSON.stringify(next[next.length - 1]))) {
      return;
    }
    this.msgs = next;
    this.turns = groupTurns(next);
    this.scheduleBottomFollow();
  }

  // 贴底跟随：仅在用户本就在底部时拽回（一帧后落位，等 List 布局完成）
  private scheduleBottomFollow(): void {
    if (!this.nearBottom) {
      return;
    }
    setTimeout((): void => {
      this.scroller.scrollEdge(Edge.Bottom);
    }, 32);
  }

  // isAtEnd 唯一判据（ChatRoomPane syncBottomFab 同款：不用「末项可见」）
  private syncNearBottom(): void {
    this.nearBottom = this.scroller.isAtEnd();
  }

  // ==================== 列表加载 ====================

  private async loadChats(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.workerName.length === 0) {
      return;
    }
    this.loading = true;
    this.gate = '';
    this.gateMsg = '';
    try {
      const list: WorkerChatSpec[] = await fetchWorkerChats(c, this.workerName);
      this.chats = list;
    } catch (e) {
      const g: WcGate = gateOf(e as Error);
      this.gate = g.code;
      this.gateMsg = g.msg;
      this.chats = [];
    } finally {
      this.loading = false;
    }
  }

  private visibleChats(): WorkerChatSpec[] {
    const arr: WorkerChatSpec[] = [];
    const tab: string = this.tab; // 循环外取状态（lint：循环内勿读状态变量）
    const key: string = this.sortKey;
    for (const c of this.chats) {
      if (tab === 'archived' ? c.archived : !c.archived) {
        arr.push(c);
      }
    }
    arr.sort((a: WorkerChatSpec, b: WorkerChatSpec): number => {
      if (key === 'name') {
        const an: string = a.name.length > 0 ? a.name : a.id;
        const bn: string = b.name.length > 0 ? b.name : b.id;
        return an.localeCompare(bn);
      }
      const av: string = key === 'created' ? a.createdAt : a.updatedAt;
      const bv: string = key === 'created' ? b.createdAt : b.updatedAt;
      return bv.localeCompare(av); // 时间倒序（ISO 串字典序即时序）
    });
    return arr;
  }

  private countOf(tab: string): number {
    let n: number = 0;
    for (const c of this.chats) {
      if (tab === 'archived' ? c.archived : !c.archived) {
        n++;
      }
    }
    return n;
  }

  private cycleSort(): void {
    if (this.sortKey === 'updated') {
      this.sortKey = 'created';
    } else if (this.sortKey === 'created') {
      this.sortKey = 'name';
    } else {
      this.sortKey = 'updated';
    }
  }

  private sortLabel(): string {
    if (this.sortKey === 'updated') {
      return t($r('app.string.at_chats_sort_updated'));
    }
    if (this.sortKey === 'created') {
      return t($r('app.string.at_chats_sort_created'));
    }
    return t($r('app.string.at_chats_sort_name'));
  }

  private gateTitle(): string {
    if (this.gate === '404') {
      return t($r('app.string.at_chats_g404_title'));
    }
    if (this.gate === 'notoken') {
      return t($r('app.string.at_chats_notoken_title'));
    }
    if (this.gate === 'denied') {
      return t($r('app.string.at_chats_denied'));
    }
    return t($r('app.string.at_chats_err_title'));
  }

  private gateDesc(): string {
    if (this.gate === '404') {
      return t($r('app.string.at_chats_g404_desc'));
    }
    if (this.gate === 'notoken') {
      return t($r('app.string.at_chats_notoken_desc'));
    }
    return this.gateMsg.length > 0 ? this.gateMsg : '';
  }

  // ==================== 详情打开 / 关闭 ====================

  private findChat(id: string): WorkerChatSpec | null {
    for (const c of this.chats) {
      if (c.id === id) {
        return c;
      }
    }
    return null;
  }

  private openDetail(id: string): void {
    const c: WorkerChatSpec | null = this.findChat(id);
    if (c === null) {
      return;
    }
    this.openId = id;
    this.detailName = c.name;
    this.detailChannel = c.channel;
    this.detailSessionId = c.sessionId;
    this.detailUserId = c.userId;
    this.detailCreatedAt = c.createdAt;
    this.detailUpdatedAt = c.updatedAt;
    this.msgs = [];
    this.turns = [];
    this.detailErr = '';
    // 列表内联状态先点亮，/status 端点随后精化（404 旧 runtime → 回落隐藏）
    this.status = c.status === 'running' ? 'running' : '';
    this.nearBottom = true;
    this.detailLoading = true;
    this.startPoller();
    void this.refreshStatus();
    void this.loadDetail();
  }

  private closeDetail(): void {
    this.openId = '';
    this.detailName = '';
    this.detailChannel = '';
    this.detailSessionId = '';
    this.detailUserId = '';
    this.detailCreatedAt = '';
    this.detailUpdatedAt = '';
    this.msgs = [];
    this.turns = [];
    this.detailErr = '';
    this.status = '';
    this.pillStates = {};
    this.stopPoller();
    this.clearSseTimer();
  }

  private async refreshStatus(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const oid: string = this.openId;
    if (c === null || oid.length === 0) {
      return;
    }
    try {
      const st: string = await fetchWorkerChatStatus(c, this.workerName, oid);
      if (oid === this.openId && (st === 'running' || st === 'idle')) {
        this.status = st;
      }
    } catch (e) {
      // 404 = 旧 runtime → 保持隐藏（版本兼容门控）
    }
  }

  private async loadDetail(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const oid: string = this.openId;
    if (c === null || oid.length === 0) {
      this.detailLoading = false;
      return;
    }
    try {
      const d: WorkerChatDetail = await fetchWorkerChat(c, this.workerName, oid);
      if (oid !== this.openId) {
        return; // 打开期间切了会话，丢弃旧响应
      }
      this.msgs = d.messages;
      this.turns = groupTurns(d.messages);
      this.scheduleBottomFollow();
    } catch (e) {
      if (oid !== this.openId) {
        return;
      }
      const g: WcGate = gateOf(e as Error);
      this.detailErr = g.code === '404'
        ? t($r('app.string.at_chats_detail_404'))
        : (g.msg.length > 0 ? g.msg : t($r('app.string.at_chats_load_failed')));
    } finally {
      if (oid === this.openId) {
        this.detailLoading = false;
      }
    }
  }

  // ==================== 转录渲染纯逻辑 ====================

  private partsOf(item: WcDetailItem): WcMsgPart[] {
    const e: WcExtracted | null = item.e;
    return e !== null ? e.parts : [];
  }

  private errorText(item: WcDetailItem): string {
    const e: WcExtracted | null = item.e;
    if (e !== null) {
      const labels: string[] = [];
      for (const p of e.parts) {
        labels.push(p.label);
      }
      const joined: string = labels.join('\n');
      if (joined.length > 0) {
        return joined;
      }
      if (e.type.length > 0) {
        return e.type;
      }
    }
    return t($r('app.string.at_chats_load_failed'));
  }

  private systemText(item: WcDetailItem): string {
    const e: WcExtracted | null = item.e;
    if (e !== null) {
      const labels: string[] = [];
      for (const p of e.parts) {
        labels.push(p.label);
      }
      const joined: string = labels.join('\n');
      if (joined.length > 0) {
        return joined;
      }
      if (e.type.length > 0) {
        return e.type;
      }
    }
    return '…';
  }

  private pillKey(item: WcDetailItem): string {
    if (item.items.length > 0) {
      return `p${item.items[0].i}`; // 段首消息序号 = 段稳定身份
    }
    return 'p';
  }

  private isPillOpen(item: WcDetailItem): boolean {
    return this.pillStates[this.pillKey(item)] === true;
  }

  private togglePill(item: WcDetailItem): void {
    const key: string = this.pillKey(item);
    const cur: boolean = this.pillStates[key] === true;
    const next: Record<string, boolean> = {};
    const keys: string[] = Object.keys(this.pillStates);
    for (const k of keys) {
      next[k] = this.pillStates[k] === true;
    }
    next[key] = !cur;
    this.pillStates = next;
  }

  private truncStep(s: string): string {
    return s.length > STEP_TEXT_MAX ? `${s.slice(0, STEP_TEXT_MAX)}…` : s;
  }

  private mdContent(s: string): string {
    return s.length > MD_MAX_LEN ? s.slice(0, MD_MAX_LEN) : s;
  }

  // ==================== 视图 ====================

  build() {
    Column() {
      if (this.openId.length > 0) {
        this.detailView();
      } else {
        this.listView();
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_bg'))
  }

  @Builder
  listView() {
    Column() {
      Row() {
        Text(`${t($r('app.string.common_worker'))}：${this.workerName}`)
          .fontSize(UiTokens.fsTitle)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.sortLabel())
          .fontSize(UiTokens.fsCaption)
          .fontColor(accentColor(this.isDark))
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .margin({ right: 6 })
          .onClick((): void => {
            this.cycleSort();
          })
        Text('↻')
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .onClick((): void => {
            void this.loadChats();
          })
      }
      .width('100%')
      .margin({ bottom: 10 })

      Row() {
        this.tabPill('active', tf($r('app.string.at_chats_tab_active'), this.countOf('active')))
        this.tabPill('archived', tf($r('app.string.at_chats_tab_archived'), this.countOf('archived')))
      }
      .width('100%')
      .margin({ bottom: 10 })

      if (this.gate.length > 0) {
        // 404 = 节占位（不可探测：端点缺失与越权同面，绝不渲染空列表）
        this.gateCard();
      } else if (this.loading && this.chats.length === 0) {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ top: 48 })
      } else if (this.visibleChats().length === 0) {
        Text(this.tab === 'archived'
          ? t($r('app.string.at_chats_empty_archived'))
          : t($r('app.string.at_chats_empty_active')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ top: 48 })
      } else {
        List() {
          ForEach(this.visibleChats(), (c: WorkerChatSpec): void => {
            ListItem() {
              this.chatCard(c);
            }
          }, (c: WorkerChatSpec): string => c.id)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
    .padding({
      left: UiTokens.pageHMargin, right: UiTokens.pageHMargin,
      top: UiTokens.pageHMargin, bottom: UiTokens.pageHMargin
    })
  }

  @Builder
  tabPill(key: string, label: string) {
    Text(label)
      .fontSize(UiTokens.fsCaption)
      .fontColor(this.tab === key ? '#FFFFFF' : $r('app.color.text_secondary'))
      .backgroundColor(this.tab === key ? accentColor(this.isDark) : $r('app.color.card_glass'))
      .padding({ left: 12, right: 12, top: 5, bottom: 5 })
      .borderRadius(999)
      .margin({ right: 8 })
      .onClick((): void => {
        this.tab = key;
      })
  }

  @Builder
  gateCard() {
    Column() {
      Text(this.gateTitle())
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
      if (this.gateDesc().length > 0) {
        Text(this.gateDesc())
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 6 })
      }
      if (this.gate === 'err' || this.gate === 'notoken') {
        Text(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsCaption)
          .fontColor(accentColor(this.isDark))
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .borderRadius(999)
          .margin({ top: 10 })
          .alignSelf(ItemAlign.Start)
          .onClick((): void => {
            void this.loadChats();
          })
      }
    }
    .width('100%')
    .padding(UiTokens.cardPad)
    .backgroundColor($r('app.color.card_glass'))
    .borderRadius(UiTokens.cardRadius)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  chatCard(c: WorkerChatSpec) {
    Column() {
      Row() {
        WorkerSessionDot({ state: c.status === 'running' ? 'running' : 'idle', dotSize: 8 })
        Text(c.name.length > 0 ? c.name : c.id.slice(0, 10))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 8 })
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (c.pinned) {
          Text(t($r('app.string.at_chats_pinned')))
            .fontSize(UiTokens.fsChip)
            .fontColor(accentColor(this.isDark))
            .margin({ right: 8 })
        }
        if (c.archived) {
          Text(t($r('app.string.at_chats_archived_tag')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ right: 8 })
        }
        Text(t($r('app.string.common_view')))
          .fontSize(UiTokens.fsCaption)
          .fontColor(accentColor(this.isDark))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row() {
        Text(c.sessionId.length > 0 ? c.sessionId : c.id)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .fontFamily('monospace')
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (c.channel.length > 0) {
          this.channelTag(c.channel);
        }
        Text(formatTime(c.updatedAt))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ left: 8 })
      }
      .width('100%')
      .margin({ top: 6 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(UiTokens.cardPad)
    .backgroundColor($r('app.color.card_glass'))
    .borderRadius(UiTokens.cardRadius)
    .margin({ bottom: UiTokens.cardVGap })
    .onClick((): void => {
      this.openDetail(c.id);
    })
  }

  // 通道描边标签（色板名逐值抄录自 QwenPaw，渲染时解析为具体色；未知回退灰）
  @Builder
  channelTag(channel: string) {
    Text(channelLabelOf(channel))
      .fontSize(UiTokens.fsChip)
      .fontColor(channelColorOf(channel))
      .border({ width: 1, color: channelColorOf(channel) })
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 6, right: 6, top: 1, bottom: 1 })
      .margin({ left: 8 })
  }

  @Builder
  detailView() {
    Column() {
      // 返回行：回列表 + 名称 + 状态灯（/status：running 运行中 / idle 无任务 / 404 隐藏）+ 通道
      Row() {
        Row() {
          Text('← ')
            .fontSize(UiTokens.fsBody)
            .fontColor(accentColor(this.isDark))
          Text(t($r('app.string.at_chats_back')))
            .fontSize(UiTokens.fsCaption)
            .fontColor(accentColor(this.isDark))
        }
        .padding({ left: 4, right: 8, top: 4, bottom: 4 })
        .onClick((): void => {
          this.closeDetail();
        })
        Text(this.detailName.length > 0 ? this.detailName : this.openId.slice(0, 12))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 8 })
        if (this.status.length > 0) {
          WorkerSessionDot({ state: this.status === 'running' ? 'running' : 'idle', dotSize: 8 })
          Text(this.status === 'running'
            ? t($r('app.string.at_chats_running'))
            : t($r('app.string.at_chats_idle')))
            .fontSize(UiTokens.fsChip)
            .fontColor(this.status === 'running' ? accentColor(this.isDark) : $r('app.color.text_tertiary'))
            .margin({ left: 6 })
        }
        if (this.detailChannel.length > 0) {
          this.channelTag(this.detailChannel);
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ bottom: 8 })

      // 会话元信息行
      Column() {
        Text(`ID: ${this.detailSessionId.length > 0 ? this.detailSessionId : this.openId}`)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .fontFamily('monospace')
        if (this.detailUserId.length > 0) {
          Text(`User: ${this.detailUserId}`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 2 })
        }
        Text(`Created: ${formatTime(this.detailCreatedAt)}`)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 2 })
        Text(`Updated: ${formatTime(this.detailUpdatedAt)}`)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 2 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .margin({ bottom: 8 })

      // 蓝色常驻提示（Web 蓝色 Alert 同款：agent 上下文 ≠ 实发房间消息）
      Text(t($r('app.string.at_chats_agent_ctx')))
        .fontSize(UiTokens.fsChip)
        .fontColor(this.isDark ? '#9EC9FF' : '#1D4ED8')
        .backgroundColor(this.isDark ? 'rgba(64,150,255,0.16)' : 'rgba(22,119,255,0.08)')
        .padding({ left: 10, right: 10, top: 8, bottom: 8 })
        .borderRadius(UiTokens.chipRadius)
        .width('100%')
        .margin({ bottom: 10 })

      if (this.detailErr.length > 0) {
        Text(this.detailErr)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .margin({ bottom: 8 })
      }

      // 消息流（只读；无发送 UI）
      List({ scroller: this.scroller }) {
        if (this.detailLoading && this.turns.length === 0) {
          ListItem() {
            Text(t($r('app.string.common_loading')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 40 })
          }
        } else if (this.turns.length === 0) {
          ListItem() {
            Text(t($r('app.string.at_chats_empty_msgs')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 40 })
          }
        } else {
          ForEach(this.turns, (item: WcDetailItem): void => {
            ListItem() {
              this.turnItem(item);
            }
          }, (item: WcDetailItem, idx: number): string => `${item.k}:${item.i}:${idx}`)
        }
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .onScrollIndex((first: number, last: number): void => {
        this.syncNearBottom();
      })
    }
    .width('100%')
    .height('100%')
    .padding({
      left: UiTokens.pageHMargin, right: UiTokens.pageHMargin,
      top: UiTokens.pageHMargin, bottom: UiTokens.pageHMargin
    })
  }

  @Builder
  turnItem(item: WcDetailItem) {
    if (item.k === 'user') {
      this.userTurn(item);
    } else if (item.k === 'asst') {
      this.asstTurn(item);
    } else if (item.k === 'error') {
      this.errorTurn(item);
    } else if (item.k === 'system') {
      this.systemTurn(item);
    } else {
      this.stepsPill(item);
    }
  }

  // 用户右气泡（accent 底白字；媒体占位行）
  @Builder
  userTurn(item: WcDetailItem) {
    Row() {
      Column() {
        ForEach(this.partsOf(item), (p: WcMsgPart): void => {
          if (p.kind === 'media') {
            this.mediaLine(p);
          } else {
            Text(p.label)
              .fontSize(UiTokens.fsBody)
              .fontColor('#FFFFFF')
              .margin({ top: 4 })
              .constraintSize({ maxWidth: 280 })
          }
        }, (p: WcMsgPart, idx: number): string => `u${item.i}-${idx}`)
      }
      .alignItems(HorizontalAlign.End)
      .backgroundColor(accentColor(this.isDark))
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(UiTokens.cardRadius)
    }
    .width('100%')
    .justifyContent(FlexAlign.End)
    .margin({ bottom: 8 })
  }

  // assistant 左气泡（卡底；文本 → Markdown，thinking/tool → 步骤行，媒体 → 占位）
  @Builder
  asstTurn(item: WcDetailItem) {
    Row() {
      Column() {
        ForEach(this.partsOf(item), (p: WcMsgPart): void => {
          if (p.kind === 'text') {
            Markdown({ content: this.mdContent(p.label), options: this.mdOpts })
          } else if (p.kind === 'media') {
            this.mediaLine(p);
          } else {
            this.stepLine(p);
          }
        }, (p: WcMsgPart, idx: number): string => `a${item.i}-${idx}`)
      }
      .alignItems(HorizontalAlign.Start)
      .backgroundColor($r('app.color.card_surface'))
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(UiTokens.cardRadius)
    }
    .width('100%')
    .margin({ bottom: 8 })
  }

  // 错误恒可见红线（result-only 下错误也不折叠）
  @Builder
  errorTurn(item: WcDetailItem) {
    Text(this.errorText(item))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.status_error'))
      .width('100%')
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .border({ width: 1, color: $r('app.color.status_error') })
      .borderRadius(UiTokens.chipRadius)
      .margin({ bottom: 8 })
  }

  // 系统提示居中灰
  @Builder
  systemTurn(item: WcDetailItem) {
    Text(this.systemText(item))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .textAlign(TextAlign.Center)
      .margin({ bottom: 8 })
  }

  // steps pill：整行头（点击展开/收起，默认收起）+ 懒渲染子内容
  // （收起 = 子内容完全不渲染，Web LazyAccordion destroyOnClose 同款语义）
  @Builder
  stepsPill(item: WcDetailItem) {
    Column() {
      Row() {
        Text('🛠')
          .fontSize(UiTokens.fsCaption)
        Text(tf($r('app.string.at_chats_steps'), item.items.length))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 6 })
        Blank()
        Text(this.isPillOpen(item) ? '▲' : '▼')
          .fontSize(10)
          .fontColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .backgroundColor($r('app.color.card_glass'))
      .borderRadius(UiTokens.chipRadius)
      .onClick((): void => {
        this.togglePill(item);
      })

      if (this.isPillOpen(item)) {
        Column() {
          ForEach(item.items, (ref: WcStepRef): void => {
            this.stepBlock(ref.e);
          }, (ref: WcStepRef): string => `s${ref.i}`)
        }
        .width('100%')
        .padding({ left: 6 })
        .border({
          width: { left: 2 },
          color: $r('app.color.line')
        })
        .margin({ top: 4 })
      }
    }
    .width('100%')
    .margin({ bottom: 8 })
  }

  // 单个 step 消息（空 parts → type/role 兜底行）
  @Builder
  stepBlock(e: WcExtracted) {
    Column() {
      ForEach(e.parts, (p: WcMsgPart): void => {
        this.stepLine(p);
      }, (p: WcMsgPart, idx: number): string => `e${e.type}-${idx}`)
      if (e.parts.length === 0) {
        Text(e.type.length > 0 ? e.type : (e.role.length > 0 ? e.role : '…'))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
      }
    }
    .width('100%')
  }

  // 步骤行（Web StepLine 移植：fs 11.5 / radius 6 / pad 3-8）：
  // tool = 图标 + mono 粗体标签（1 行省略）+ 紧凑标签行 detail（1 行省略，failed 红）；
  // thinking = 💭 + 灰底块（150 截断）；text = 💬 + 150 截断；media = 🖼 + 名称
  @Builder
  stepLine(p: WcMsgPart) {
    Row() {
      if (p.kind === 'tool') {
        Text(p.failed ? '❌' : '🛠')
          .fontSize(UiTokens.fsChip)
        Text(p.label)
          .fontSize(UiTokens.fsChip)
          .fontWeight(FontWeight.Bold)
          .fontFamily('monospace')
          .fontColor(p.failed ? $r('app.color.tool_fail_text') : $r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 110 })
          .margin({ left: 4 })
        if (p.detail.length > 0) {
          Text(p.detail)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .margin({ left: 6 })
        }
      } else if (p.kind === 'thinking') {
        Text('💭')
          .fontSize(UiTokens.fsChip)
        Text(this.truncStep(p.label))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .layoutWeight(1)
          .margin({ left: 4 })
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      } else if (p.kind === 'media') {
        Text('🖼')
          .fontSize(UiTokens.fsChip)
        Text(p.label)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 4 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      } else {
        Text('💬')
          .fontSize(UiTokens.fsChip)
        Text(this.truncStep(p.label))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .margin({ left: 4 })
      }
    }
    .width('100%')
    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
    .backgroundColor(p.kind === 'tool' && p.failed ? $r('app.color.tool_fail_bg')
      : (p.kind === 'thinking' ? $r('app.color.tool_detail_bg') : $r('app.color.card_glass')))
    .border({
      width: 1,
      color: p.kind === 'tool' && p.failed ? $r('app.color.tool_fail_border') : Color.Transparent
    })
    .borderRadius(6)
    .margin({ top: 4 })
    .alignItems(VerticalAlign.Top)
  }

  // 媒体占位行（本端不渲染图片，保留直链于 part.image）
  @Builder
  mediaLine(p: WcMsgPart) {
    Row() {
      Text('🖼')
        .fontSize(UiTokens.fsCaption)
      Text(p.label)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 4 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .padding({ left: 8, right: 8, top: 4, bottom: 4 })
    .backgroundColor($r('app.color.card_glass'))
    .borderRadius(UiTokens.chipRadius)
    .margin({ top: 4 })
  }
}
