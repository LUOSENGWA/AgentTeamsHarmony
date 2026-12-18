/*
 * 通知中心（二级页）—— 团队房间事件流聚合的独立页（自旧 InboxPane 半模态迁移升级；
 * 旧实现已清理）
 *
 * 结构（自上而下）：
 *   - 待处理区置顶（三源待办池：attention 决策 / 工作流中断 / 房间 @我，
 *     统一经 AtPending 池 sync + mergePendingSources 合并，计数与首页角标同源）；
 *   - inbox 流：待审批入口条 / 邀请 / 待审批请求 / 任务进展 / 房间通知（原半模态五分区原样迁移）；
 *   - 空态 / 加载态（骨架）/ 离线态（缓存兜底 + 「已缓存 HH:mm」标记）齐全。
 *
 * 四形态自适应（onAreaChange 实时量宽，折叠屏展开/折叠不断档）：
 *   - 窄屏（<BP_MD）：单列堆叠分区（原半模态形态）；
 *   - 宽屏（≥BP_MD 手机横屏/平板/2in1）：分栏 —— 左栏分类（全部/待审批/邀请/进展/通知）
 *     右栏列表，点分类过滤右栏；
 *   - 大屏内容列经 wideClampW 约束居中（单列时）。
 *
 * 缓存兜底首屏：聚合结果（mention/审批/进展）落 AtCacheStore kv 表（键 inbox:{acct}），
 *   首屏先读缓存即时出旧数据 → 后台轮询/事件增量 → 合并重绘；弱网（本次刷新失败且
 *   有缓存数据）显示「已缓存 HH:mm」标记。已读态同表（键 inbox_read:{acct}，行键数组）。
 *
 * 数据节奏（与旧 InboxPane 原口径一致，旧实现已清理；不重复造源）：
 *   - 30s AtPoller（房间 @我 + 审批），门控 = 已连接；
 *   - SSE 事件（ATLIVE_NOTIFY_EVENT）→ 500ms 合并窗，合并窗内多事件 = 一次 load；
 *   - 审批动作后「立即 + 3s」双补拉（两次都 force 直回源）。
 *
 * 行点击深链（与半模态同口径）：mention/审批「去房间」→ requestChatRoom + 切聊天页签；
 *   任务进展 → requestWfProject + 切工作流页签；邀请 → 切聊天页签（接受/拒绝在聊天页）。
 *   切页签 = Index 随换页退栈 → 本页自然出栈，无需自 pop。
 *
 * 拆分结构（行为保持；页面壳 = 本文件）：
 *   - services/notifications/* 纯逻辑：notifCore（缓存往返/已读键/行键/搜索过滤/三源池行模型/
 *     弱网标记/工作流状态桶/已答时间）、notifText（时间/邀请 meta/工作流副标题与状态色/
 *     kind 标签与配色/聚合卡标题）；
 *   - components/notifications/* 展示分区：NotifChrome（标题栏/筛选条/工具条/未连接卡）、
 *     NotifAtoms（标题行/错误/空态/骨架/未读点/kind chip/审批入口条）、
 *     NotifAttentionSection（待决策置顶 + 三源池行 + 已答段）、NotifListSections（邀请/审批/
 *     进展/通知四分区）、NotifFeed（分类装配）、NotifAnswerDialog（回答对话框，自持表单态）；
 *   - 本壳保留全部 @State（连接/分区数据/已读键/待办行/答题弹窗）、作用域与代际门
 *     （connectionScopeKey + scopeKey 变化清空 + loadGen 丢旧响应）、kv 缓存键（按
 *     storageAcctOf 账号作用域）与全部动作/轮询/SSE/深链编排。
 *   - 不跨文件传 @Builder 参数袋：分区用 @Component + @Prop + 回调；行内 @Builder 只接数据参数，
 *     状态经 this.* 读取（旧页 9 处按值传状态调用已随拆分消除，见 scripts/selftest/07-pages-split.mjs）。
 */

import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial, DividerShowType } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW, BP_MD, BP_LG } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import {
  CONN_STORE_EVENT, ATLIVE_ROOMS_EVENT, ATLIVE_NOTIFY_EVENT,
  requestTab, requestChatRoom, requestWfProject
} from '../services/AppEvents';
import { t } from '../services/I18n';
import { describeAtError } from '../services/ConnectionService';
import { AtConnection, connLabel, connectionScopeKey, loadConnectionSafe } from '../services/ConnectionStore';
import { storageAcctOf } from '../services/AccountScope';
import { AtPoller } from '../services/AtPoller';
import {
  fetchRoomApprovals, fetchRoomMentions, sendApprovalDecision,
  refreshWorkflowEvents,
  InviteRoom, RoomApproval, RoomMention, WorkflowEvent
} from '../services/AtData';
import { getInvites as liveInvites } from '../services/AtLive';
import {
  AttentionItem, AttentionAnsweredRecord,
  fetchAttention, answerAttention, attentionRowKeyOf
} from '../services/AtAttention';
import { syncPendingSources } from '../services/AtPending';
import { kvGet, kvSet } from '../services/db/AtCacheStore';
import { strOf } from '../services/JsonUtil';
import { SheetGate, moduleDialogOptions } from '../components/SheetGate';
import { hostContext } from '../services/HostContext';
import {
  CAT_ALL, CAT_ATT, InboxCache, PendingRowModel,
  apprKeyOf, mentionKeyOf, parseInboxCache, buildInboxCachePayload, parseReadKeys,
  computePendingRowsOf
} from '../services/notifications/notifCore';
import {
  NotifTitleBar, NotifFilterStrip, NotifTopBar, NotifUnconnectedCard
} from '../components/notifications/NotifChrome';
import { NotifFeed } from '../components/notifications/NotifFeed';
import { NotifAnswerDialog } from '../components/notifications/NotifAnswerDialog';

// 轮询节奏与合并窗（与旧 InboxPane 原口径一致；旧实现已清理）
const NOTIF_POLL_MS: number = 30000;
const SSE_DEBOUNCE_MS: number = 500;

@Builder
export function NotificationCenterPageBuilder(_name: string, param: Object) {
  NotificationCenterPage({ params: param })
}

@Component
export struct NotificationCenterPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;

  @State conn: AtConnection | null = null;
  @State notifRefreshing: boolean = false;   // 下拉刷新（Refresh $$ 双向绑定；窄/宽两分支共态）
  // 标题栏分段器当前分类（窄/宽同构；'all' = 堆叠全分区）
  @State category: string = CAT_ALL;
  @State query: string = '';
  // 搜索展开态：默认放大镜按钮，点开横向展开（与审计页同口径）
  @State searchOpen: boolean = false;
  // 房间通知（Matrix 房间 @我）
  @State mentions: RoomMention[] = [];
  @State mentionsLoading: boolean = true;
  @State mentionsError: string = '';
  // 待审批请求（房间级 Worker Tool Guard）
  @State approvals: RoomApproval[] = [];
  @State approvalsError: string = '';
  @State approvalBusy: string = '';
  // 任务进展（工作流事件，与首页统计卡同源 refreshWorkflowEvents：15s 共享缓存 + 单飞）
  @State workflows: WorkflowEvent[] = [];
  // 邀请（AtLive 内存缓存；接受/拒绝 UI 在聊天页，不落首屏缓存）
  @State invites: InviteRoom[] = [];
  // 缓存兜底：首屏缓存时间戳（>0 = 有旧数据）；弱网标记 = 有缓存且本次刷新失败
  @State cacheTs: number = 0;
  // 已读行键（行点击深链时写入；未读行显示角点）
  @State readKeys: string[] = [];
  // 待决策（attention 决策域，controller 聚合；置顶区）
  @State attention: AttentionItem[] = [];
  @State attentionDeployed: boolean = false;
  @State attentionLoading: boolean = true;
  @State attentionError: string = '';
  // 本地已答历史（answered_history；已答段展示 + 回答文本反查）
  @State answeredRecords: AttentionAnsweredRecord[] = [];
  // 三源待办池行（模块级池非观察态；sync 后整组引用替换驱动重绘）
  @State pendingRows: PendingRowModel[] = [];
  // 回答对话框（窗口级 openCustomDialog；表单态在 NotifAnswerDialog 自持，页面只持当前项与前置预填）
  @State answerItem: AttentionItem | null = null;
  private answerPreSupp: string = '';
  private answerPreFree: string = '';
  // focusTaskId 非空 = 系统通知深链定位待决策项（二段 attention 段消费）
  private focusTaskId: string = '';
  // 深链定位落定的行键（宽屏同时把分类钉到「待决策」）
  private focusKey: string = '';
  // 通知快速回复输入框回传文本（路由参数 prefill；定位项落定后预填答题表单一次即清空）
  private prefillText: string = '';
  // 回答对话框 id（openCustomDialog 返回，closeCustomDialog 用；-1 = 未打开）
  private answerGate: SheetGate = new SheetGate('notify.attn-answer');
  private answerDialogId: number = -1;

  private poller: AtPoller | null = null;
  // 连接作用域 + 加载代际：切账号/切控制器后清空旧账号数据，并丢弃旧代际迟到响应
  private scopeKey: string = '';
  private loadGen: number = 0;
  private sseDebounce: number = -1;
  private pendingTick: boolean = false;
  private themeListener: ThemeListener | null = null;
  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.refreshConnection();
  };
  private roomsListener: Callback<emitter.EventData> = (): void => {
    this.syncInvites();
  };
  private notifyListener: Callback<emitter.EventData> = (): void => {
    this.onSseNotify();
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
    this.focusTaskId = strOf(rec, 'focusTaskId', '');
    this.prefillText = strOf(rec, 'prefill', '');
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
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    emitter.on(ATLIVE_ROOMS_EVENT, this.roomsListener);
    emitter.on(ATLIVE_NOTIFY_EVENT, this.notifyListener);
    void this.refreshConnection();
    // 深链定位（focusTaskId）：首屏缓存/首轮刷新后落定（宽屏钉「待决策」分类）
    void this.consumeFocus();
  }

  aboutToDisappear(): void {
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    emitter.off(ATLIVE_ROOMS_EVENT, this.roomsListener);
    emitter.off(ATLIVE_NOTIFY_EVENT, this.notifyListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
    this.stopPoller();
    this.clearSseDebounce();
  }

  // ==================== 数据 ====================

  private accountId(): string {
    const c: AtConnection | null = this.conn;
    // 存储键（inbox/inbox_read）按 serverKey:mxid 作用域（同 mxid 异 server 不串）
    return c !== null ? storageAcctOf(c) : '';
  }

  private async refreshConnection(): Promise<void> {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    const nextScope: string = connectionScopeKey(this.conn);
    const scopeChanged: boolean = nextScope !== this.scopeKey;
    this.scopeKey = nextScope;
    this.stopPoller();
    if (this.conn === null) {
      this.loadGen++;
      this.resetState();
      return;
    }
    if (scopeChanged) {
      // 切账号/切控制器：先清空旧账号通知/审批/待办/缓存标记（加载期空态，失败不回落旧账号）
      this.loadGen++;
      this.resetState();
    }
    this.syncInvites();
    // 缓存兜底首屏：先出旧数据（弱网/冷启动即时可看），后台刷新合并重绘
    void this.loadCache();
    this.startPoller();
    void this.load();
  }

  private resetState(): void {
    this.mentions = [];
    this.mentionsLoading = false;
    this.mentionsError = '';
    this.approvals = [];
    this.approvalsError = '';
    this.approvalBusy = '';
    this.workflows = [];
    this.invites = [];
    this.attention = [];
    this.attentionDeployed = false;
    this.attentionLoading = false;
    this.attentionError = '';
    this.answeredRecords = [];
    this.pendingRows = [];
    this.cacheTs = 0;
    this.readKeys = [];
    this.focusKey = '';
    this.prefillText = '';
    this.answerDialogId = -1;
    this.answerItem = null;
  }

  // kv 首屏（读失败/无缓存 = 空态走网络加载，不阻主链）
  private async loadCache(): Promise<void> {
    const acct: string = this.accountId();
    if (acct.length === 0) {
      return;
    }
    const raw: string = await kvGet(`inbox:${acct}`);
    const cache: InboxCache | null = parseInboxCache(raw);
    if (cache === null) {
      return;
    }
    this.mentions = cache.mentions;
    this.approvals = cache.approvals;
    this.workflows = cache.workflows;
    this.attention = cache.attention;
    this.attentionDeployed = cache.attentionDeployed;
    this.attentionLoading = false;
    this.cacheTs = cache.ts;
    const rawRead: string = await kvGet(`inbox_read:${acct}`);
    this.readKeys = parseReadKeys(rawRead);
  }

  private saveCache(): void {
    const acct: string = this.accountId();
    if (acct.length === 0) {
      return;
    }
    void kvSet(`inbox:${acct}`, buildInboxCachePayload(Date.now(), this.mentions, this.approvals,
      this.workflows, this.attention, this.attentionDeployed));
  }

  private markRead(key: string): void {
    if (key.length === 0 || this.readKeys.indexOf(key) >= 0) {
      return;
    }
    this.readKeys = this.readKeys.concat([key]);
    const acct: string = this.accountId();
    if (acct.length > 0) {
      void kvSet(`inbox_read:${acct}`, JSON.stringify(this.readKeys));
    }
  }

  // AtLive 缓存（邀请随 SSE room_list_update / 重连补拉维护）
  private syncInvites(): void {
    if (this.conn === null) {
      this.invites = [];
      return;
    }
    this.invites = liveInvites();
  }

  // 一次性拉取：房间 @我 + 房间审批（force=true 绕 30s 缓存，下拉刷新用）；await 两路 = AtPoller 单链防叠
  // 返回值喂 AtPoller 退避：任一路网络失败 → false（保留旧数据 + 缓存标记）
  private async load(force: boolean = false): Promise<boolean> {
    if (this.conn === null) {
      return true;
    }
    const gen: number = this.loadGen;
    // 任务进展与审批/mention 两路并行：共享 15s 缓存（首页统计卡同源），不阻塞主链
    void this.loadWorkflows();
    // 待决策：30s 聚合缓存 + kv 兜底，失败保留旧数据（弱网缓存标记口径同 mention/审批）
    void this.loadAttention(force);
    // 三源待办池：与上面三路共享 30s 缓存（同窗口重复调用 = 缓存命中），不阻塞主链
    void this.syncPendingPool();
    const m: boolean = await this.loadMentions();
    const a: boolean = await this.loadApprovals(force);
    if (m && a && gen === this.loadGen) {
      this.saveCache();
    }
    return m && a;
  }

  private async loadWorkflows(): Promise<void> {
    const conn: AtConnection | null = this.conn;
    if (conn === null) {
      return;
    }
    const gen: number = this.loadGen;
    // refreshWorkflowEvents 不抛（失败回上一份缓存）→ 无需错误态
    const wfs: WorkflowEvent[] = await refreshWorkflowEvents(conn, false);
    if (gen === this.loadGen) {
      this.workflows = wfs;
    }
  }

  private async loadMentions(): Promise<boolean> {
    const conn: AtConnection | null = this.conn;
    if (conn === null) {
      return true;
    }
    const gen: number = this.loadGen;
    try {
      const ms: RoomMention[] = await fetchRoomMentions(conn, 30);
      if (gen !== this.loadGen) {
        return true;
      }
      this.mentions = ms;
      this.mentionsError = '';
      return true;
    } catch (e) {
      if (gen !== this.loadGen) {
        return true;
      }
      this.mentionsError = describeAtError(connLabel(conn), e as Error);
      return false;
    } finally {
      if (gen === this.loadGen) {
        this.mentionsLoading = false;
      }
    }
  }

  private async loadApprovals(force: boolean): Promise<boolean> {
    const conn: AtConnection | null = this.conn;
    if (conn === null) {
      return true;
    }
    const gen: number = this.loadGen;
    try {
      const aps: RoomApproval[] = await fetchRoomApprovals(conn, 30, force);
      if (gen !== this.loadGen) {
        return true;
      }
      this.approvals = aps;
      this.approvalsError = '';
      return true;
    } catch (e) {
      if (gen !== this.loadGen) {
        return true;
      }
      this.approvalsError = describeAtError(connLabel(conn), e as Error);
      return false;
    }
  }

  // 待决策拉取（非强刷走本地 30s 聚合缓存；失败保留旧数据 + 错误行，弱网缓存标记兜底）
  private async loadAttention(refresh: boolean): Promise<void> {
    const conn: AtConnection | null = this.conn;
    if (conn === null) {
      this.attentionLoading = false;
      return;
    }
    const gen: number = this.loadGen;
    this.attentionLoading = true;
    // 看门狗：上游请求悬挂时 10s 后落到可读失败态，而不是永远骨架
    const watchdog: number = setTimeout((): void => {
      if (this.attentionLoading) {
        this.attentionLoading = false;
        this.attentionError = t($r('app.string.at_notify_attn_error'));
      }
    }, 10000);
    try {
      const data = await fetchAttention(conn, refresh);
      if (gen !== this.loadGen) {
        clearTimeout(watchdog);
        return;
      }
      this.attention = data.items;
      this.attentionDeployed = data.deployed;
      this.answeredRecords = data.answeredHistory;
      this.attentionError = '';
    } catch (e) {
      if (gen !== this.loadGen) {
        clearTimeout(watchdog);
        return;
      }
      this.attentionError = describeAtError(connLabel(conn), e as Error);
    } finally {
      clearTimeout(watchdog);
      if (gen === this.loadGen) {
        this.attentionLoading = false;
        this.consumeFocus();
      }
    }
  }

  // 深链定位落定：focusTaskId → 定位待决策项（行键 + 宽屏钉「待决策」分类）；
  // 项已答/已解（不在待办列表）→ 清定位回落全部分类
  private consumeFocus(): void {
    if (this.focusTaskId.length === 0 || this.focusKey.length > 0) {
      return;
    }
    const found: AttentionItem | null = this.findAttention(this.focusTaskId);
    if (found !== null) {
      this.focusKey = attentionRowKeyOf(found);
      if (this.pageW >= BP_MD) {
        this.category = CAT_ATT;
      }
      // 系统通知深链：定位后自动开答题弹窗（提交前仍由用户确认，防误触）；
      // 延迟到列表渲染帧之后，避开首屏布局中的弹窗
      setTimeout((): void => {
        // 选项题：回传文本进「补充说明」（answer 必须是 option id，防 400）；自由题：进回答框
        let supp: string = '';
        let free: string = '';
        if (this.prefillText.length > 0) {
          if (found.options.length > 0) {
            supp = this.prefillText;
          } else {
            free = this.prefillText;
          }
          this.prefillText = '';
        }
        this.openAnswerDialog(found, supp, free);
      }, 350);
    } else {
      this.focusKey = '';
      if (this.pageW >= BP_MD) {
        this.category = CAT_ALL;
      }
    }
  }

  private findAttention(taskId: string): AttentionItem | null {
    for (const it of this.attention) {
      if (it.taskId === taskId) {
        return it;
      }
    }
    return null;
  }

  // SSE 事件触发（IM 式）：合并窗内多事件 = 一次 load
  private onSseNotify(): void {
    this.pendingTick = true;
    if (this.sseDebounce >= 0) {
      return;
    }
    this.sseDebounce = setTimeout((): void => {
      this.sseDebounce = -1;
      if (this.pendingTick) {
        this.pendingTick = false;
        void this.load();
      }
    }, SSE_DEBOUNCE_MS);
  }

  private clearSseDebounce(): void {
    if (this.sseDebounce >= 0) {
      clearTimeout(this.sseDebounce);
      this.sseDebounce = -1;
    }
  }

  // ==================== 轮询生命周期 ====================

  private startPoller(): void {
    this.stopPoller();
    if (this.conn === null) {
      return;
    }
    this.poller = new AtPoller((): Promise<boolean> => {
      return this.load();
    }, NOTIF_POLL_MS);
    this.poller.start();
  }

  private stopPoller(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  // ==================== 动作 ====================

  private async handleApproval(item: RoomApproval, approve: boolean): Promise<void> {
    const conn: AtConnection | null = this.conn;
    if (conn === null || this.approvalBusy.length > 0) {
      return;
    }
    if (item.sender.length === 0) {
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_inbox_appr_no_sender')) });
      return;
    }
    const key: string = apprKeyOf(item);
    this.approvalBusy = key;
    try {
      await sendApprovalDecision(conn, item.roomId, item.sender, item.approveCmd, item.denyCmd,
        item.eventId, item.sender, item.body, approve);
      this.getUIContext().getPromptAction().showToast({
        message: approve ? t($r('app.string.at_inbox_appr_ok')) : t($r('app.string.at_inbox_deny_ok'))
      });
      // 乐观移除 + 立即强刷 + 3s 再强刷（后端 resolve 窗口内的非强刷拉取会把卡拉回来）
      this.approvals = this.approvals.filter((x: RoomApproval): boolean => apprKeyOf(x) !== key);
      this.markRead(key);
      void this.loadApprovals(true);
      setTimeout((): void => {
        void this.loadApprovals(true);
      }, 3000);
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: describeAtError(connLabel(conn), e as Error) });
    } finally {
      this.approvalBusy = '';
    }
  }

  // 行点击动作（分区组件回调上抛；已读键/切页签/深链编排留在壳，行为与旧页内联一致）
  private onInviteTap(inv: InviteRoom): void {
    this.markRead(`i:${inv.roomId}`);
    requestTab(1);
  }

  private onApprovalGoRoom(item: RoomApproval): void {
    this.markRead(apprKeyOf(item));
    requestChatRoom(item.roomId, item.eventId);
    requestTab(1);
  }

  private onMentionTap(m: RoomMention): void {
    this.markRead(mentionKeyOf(m));
    requestChatRoom(m.roomId, m.eventId);
    requestTab(1);
  }

  private onWorkflowTap(ev: WorkflowEvent): void {
    this.markRead(`w:${ev.runId}`);
    if (ev.runId.length > 0) {
      requestWfProject(ev.runId);
    }
    requestTab(2);
  }

  private onAnswer(it: AttentionItem): void {
    this.markRead(`a:${attentionRowKeyOf(it)}`);
    this.openAnswerDialog(it, '', '');
  }

  private onAttentionRoom(it: AttentionItem): void {
    this.markRead(`a:${attentionRowKeyOf(it)}`);
    requestChatRoom(it.roomId, '');
    requestTab(1);
  }

  private onProject(projectId: string): void {
    requestWfProject(projectId);
    requestTab(2);
  }

  private onPendingRoom(roomId: string, eventId: string): void {
    requestChatRoom(roomId, eventId);
    requestTab(1);
  }

  // ---------- 待决策：回答对话框（窗口级 openCustomDialog，口径见 SheetGate） ----------

  // 打开回答对话框：先落当前项 + 深链预填，再开（表单态在 NotifAnswerDialog 自持）
  private openAnswerDialog(item: AttentionItem, supp: string, free: string): void {
    if (this.answerDialogId >= 0 || item === null) {
      return;
    }
    this.answerItem = item;
    this.answerPreSupp = supp;
    this.answerPreFree = free;
    const opts: promptAction.CustomDialogOptions = moduleDialogOptions(
      this.answerGate, this.pageW >= BP_LG, (): void => { this.answerSheetBuilder(); });
    // 框架交互式回退（遮罩/返回键）→ 复位 id（内容态下次打开时重置）
    opts.onWillDismiss = (action: DismissDialogAction): void => {
      this.answerDialogId = -1;
      action.dismiss();
    };
    void this.getUIContext().getPromptAction().openCustomDialog(opts).then((id: number): void => {
      this.answerDialogId = id;
    }).catch((e: Error): void => {
      this.answerDialogId = -1;
    });
  }

  private closeAnswerDialog(): void {
    if (this.answerDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.answerDialogId);
      this.answerDialogId = -1;
    }
  }

  // 提交回答编排（页面壳）：answerAttention → 已读键 → 关框 → toast → 立即+3s 双补拉；
  // 返回 '' = 成功；非空 = 可读错误文案（NotifAnswerDialog 内联展示）
  private async submitAnswer(item: AttentionItem, answer: string, supp: string, basis: string): Promise<string> {
    const conn: AtConnection | null = this.conn;
    if (conn === null) {
      return '';
    }
    try {
      await answerAttention(conn, item, answer, supp, basis);
      this.markRead(`a:${attentionRowKeyOf(item)}`);
      this.closeAnswerDialog();
      this.getUIContext().getPromptAction().showToast({
        message: t($r('app.string.at_notify_attn_ok'))
      });
      // 立即强刷 + 3s 再刷（后端 resolve 窗口内 30s 缓存可能仍回旧态，对齐审批双补拉口径）
      void this.loadAttention(true);
      setTimeout((): void => {
        void this.loadAttention(true);
      }, 3000);
      return '';
    } catch (e) {
      // 400/409/502 可读反馈（本地插件 detail 原样展示）
      return describeAtError(connLabel(conn), e as Error);
    }
  }

  // 三源池 sync → @State 行拷贝（池为模块级非观察态，引用替换驱动重绘）
  private async syncPendingPool(): Promise<void> {
    const conn: AtConnection | null = this.conn;
    if (conn === null) {
      return;
    }
    const gen: number = this.loadGen;
    await syncPendingSources(conn);
    if (gen === this.loadGen) {
      this.pendingRows = computePendingRowsOf(this.attention);
    }
  }

  // ==================== 视图 ====================

  // 标题栏内容走本页 @Builder：stackBuilder 闭包是裸函数，其内直接实例化 @Component
  // 不经编译器组件化转换，运行时裸 class 调用即崩（7cb9ea5 双设备复现）。
  @Builder
  customTitleBar() {
    NotifTitleBar()
  }

  // 标题栏工具条：分类分段器（原宽屏左栏轨迁入）+ 搜索；@Link 与页面 query/category 双向绑定
  @Builder
  filterStrip() {
    NotifFilterStrip({
      query: this.query,
      category: this.category,
      isDark: this.isDark
    })
  }

  @Builder
  answerSheetBuilder() {
    NotifAnswerDialog({
      isDark: this.isDark,
      item: this.answerItem,
      prefillSupp: this.answerPreSupp,
      prefillFree: this.answerPreFree,
      onClose: (): void => {
        this.closeAnswerDialog();
      },
      onSubmit: (it: AttentionItem, answer: string, supp: string, basis: string): Promise<string> => {
        return this.submitAnswer(it, answer, supp, basis);
      }
    })
  }

  build() {
    HdsNavDestination() {
      Row() {
        if (this.conn === null) {
          Column() {
            // 沉浸：首子占位 = 栏体 106 + 工具条 52
            Column()
              .width('100%')
              .height(UiTokens.secondaryStripTopInsetTall)
            NotifUnconnectedCard({ isDark: this.isDark })
          }
          .width('100%')
          .height('100%')
          .padding({ bottom: UiTokens.secondaryEndInset })
        } else {
          // 宽屏：分类轨已迁入标题栏分段器；窄屏单列同构，仅夹宽不同
          Refresh({ refreshing: $$this.notifRefreshing }) {
            Scroll() {
              Column() {
                // 沉浸：内容从 y=0 起、滚到标题栏之下（平台 blur 罩住）；首占位 = 栏体 106 + 工具条 52
                Column()
                  .width('100%')
                  .height(UiTokens.secondaryStripTopInsetTall)
                // 内容区工具条（随内容滚动）：弱网缓存标记 + 刷新；页标题已归平台标题栏
                NotifTopBar({
                  isDark: this.isDark,
                  cacheTs: this.cacheTs,
                  mentionsError: this.mentionsError,
                  approvalsError: this.approvalsError,
                  attentionError: this.attentionError,
                  onRefresh: (): void => {
                    void this.load();
                  }
                })
                // 当前分类内容（窄/宽同构；分段器驱动）
                NotifFeed({
                  isDark: this.isDark,
                  category: this.category,
                  query: this.query,
                  mentions: this.mentions,
                  mentionsLoading: this.mentionsLoading,
                  mentionsError: this.mentionsError,
                  approvals: this.approvals,
                  approvalsError: this.approvalsError,
                  approvalBusy: this.approvalBusy,
                  workflows: this.workflows,
                  invites: this.invites,
                  readKeys: this.readKeys,
                  attentionLoading: this.attentionLoading,
                  attentionError: this.attentionError,
                  attentionDeployed: this.attentionDeployed,
                  answeredRecords: this.answeredRecords,
                  pendingRows: this.pendingRows,
                  onInviteTap: (inv: InviteRoom): void => {
                    this.onInviteTap(inv);
                  },
                  onApproval: (item: RoomApproval, approve: boolean): void => {
                    void this.handleApproval(item, approve);
                  },
                  onApprovalGoRoom: (item: RoomApproval): void => {
                    this.onApprovalGoRoom(item);
                  },
                  onMentionTap: (m: RoomMention): void => {
                    this.onMentionTap(m);
                  },
                  onWorkflowTap: (ev: WorkflowEvent): void => {
                    this.onWorkflowTap(ev);
                  },
                  onAnswer: (it: AttentionItem): void => {
                    this.onAnswer(it);
                  },
                  onAttentionRoom: (it: AttentionItem): void => {
                    this.onAttentionRoom(it);
                  },
                  onProject: (projectId: string): void => {
                    this.onProject(projectId);
                  },
                  onPendingRoom: (roomId: string, eventId: string): void => {
                    this.onPendingRoom(roomId, eventId);
                  }
                })
              }
              .width('100%')
              // 顶部不留白（158 占位是首项）；底部只留手势条 inset（二级页不用 bottomInset）
              .padding({ top: 0, bottom: UiTokens.secondaryEndInset })
            }
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Auto)
            .align(Alignment.Top)
            .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
          }
          .width(this.pageW >= BP_MD ? '100%' : wideClampW(this.pageW))
          .height('100%')
          .onRefreshing((): void => {
            void this.load(true).then((): void => {
              this.notifRefreshing = false;
            }).catch((): void => {
              this.notifRefreshing = false;
            });
          })
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      // 沉浸：标题栏（含工具条）悬浮在内容之上（平台 GRADIENT_BLUR 罩住），内容 y=0 起 + 首项占位 158
      .backgroundColor($r('app.color.page_bg'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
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
        // enableScrollEffect=false：只生效 originalStyle（滚动不插值变色）；GRADIENT_BLUR 直接生效模糊，
        // 内容滚过标题栏时被栏底模糊 + 主题色罩住（沉浸光感）
        scrollEffectOpts: {
          enableScrollEffect: false,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        blurStrategy: BlurStrategy.ENABLE,
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            // 蒙层外扩必须落在生效态（enableScrollEffect=false → 只有 originalStyle 生效），
            // 否则平台默认外扩 32 会在栏底留中性灰带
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
        },
      },
      content: {
        // 背景与模糊交给平台（沉浸 blur）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），返回箭头由 HDS 托管
        stackBuilder: (): void => {
          this.customTitleBar()
        },
        bottomBuilder: {
          builder: (): void => {
            this.filterStrip()
          },
          height: 94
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
