/*
 * 房间上下文用量：输入区触发钮（自持探测）+ 窗口级面板（自持取数/动作/轮询）。
 *
 * 为什么是两个自持状态的自定义组件：
 *   - 输入胶囊在 Toggle 内容里，页面 @State 变化不会重刷该子树（ChatRoomPane 既有注释：
 *     TabContent 内容不随外壳 @State 重刷；实测 composerBar 全局 @Builder 的 bag 快照也不刷新）；
 *   - 窗口级对话框是独立渲染树，读不到页面态（HumanFilesTrashPanel 同款结论）→ 面板自取。
 *   因此：触发钮只依赖自己的 @State（+ live 服务 getRooms/getStates 与
 *   CONN_STORE/LIVE/ATWORKER_SESSION 事件），面板只依赖自己的 @State；两者仅通过 open 时
 *   的 props 与 onChanged(rows) 快照回传协作。
 *
 * 契约/降级/阈值口径见 services/AtChatContext.ets（origin/main chat_context.go）与
 * chatroom/ChatRoomContextUi.ets（Web 端同口径纯逻辑）。
 * 入口可见 = 有 agent && 首轮探测已返回 && 至少一行可展示：老控制器 404/405 → 行空 → 隐藏（零变化）。
 */
import { common } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { BP_LG } from '../../theme/Breakpoints';
import { AtConnection, emptyConnection, loadConnectionSafe } from '../../services/ConnectionStore';
import { CONN_STORE_EVENT, ATLIVE_ROOMS_EVENT, ATWORKER_SESSION_EVENT } from '../../services/AppEvents';
import { getStates } from '../../services/AtWorkerSession';
import { hostContext } from '../../services/HostContext';
import {
  ChatContextState,
  ChatContextAgent,
  ChatContextRow,
  ChatContextResult,
  ContextRowBag,
  contextAgentsForRoom,
  contextAgentsSigOf,
  contextRowsOf,
  contextTriggerVisibleOf,
  contextMaxPercentOf,
  contextRowKeyOf,
  contextStateClone,
  contextRowsAfterAction,
  contextAgentByMxid,
  contextActionErrorTextOf,
  contextToneColorOf,
  contextTriggerA11yOf,
  contextRoomMembersOf,
  contextRowOf
} from './ChatRoomContextUi';
import {
  ChatContextUsage,
  fetchChatContext,
  compactChatContext,
  cancelChatContext,
  chatContextErrorKindOf,
  chatContextRingValueOf
} from '../../services/AtChatContext';
import { moduleDialogOptions, SheetGate } from '../SheetGate';
import { SheetDiag } from '../SheetDiag';
import { DialogFrame } from '../DialogFrame';

// ==================== 输入区触发钮 ====================

@Component
export struct ChatContextUsageButton {
  // 宿主房间（面板/请求作用域）；isDark/pageW 供面板样式与宽屏居中档位
  roomId: string = '';
  @Prop isDark: boolean = false;
  @Prop pageW: number = 0;
  // 自身状态（不依赖页面重刷）：探测结果 + 连接
  @State state: ChatContextState = new ChatContextState();
  private conn: AtConnection | null = null;
  private connSavedAt: number = -1;
  private gone: boolean = false;
  private agentsSig: string = '';
  private probeSeq: number = 0;
  private gate: SheetGate = new SheetGate('chat.context');
  private dialogId: number = -1;
  // 打开面板时的入参快照（窗口级对话框内容为独立渲染树，创建时一次性传入）
  private openConn: AtConnection = emptyConnection();
  private openAgents: ChatContextAgent[] = [];
  private openRows: ChatContextRow[] = [];

  private connListener: Callback<emitter.EventData> = (): void => {
    void this.reloadConn();
  };
  private roomsListener: Callback<emitter.EventData> = (): void => {
    this.syncAgents();
  };
  private sessionListener: Callback<emitter.EventData> = (): void => {
    this.syncAgents();
  };

  aboutToAppear(): void {
    emitter.on(CONN_STORE_EVENT, this.connListener);
    emitter.on(ATLIVE_ROOMS_EVENT, this.roomsListener);
    emitter.on(ATWORKER_SESSION_EVENT, this.sessionListener);
    void this.reloadConn();
  }

  aboutToDisappear(): void {
    this.gone = true;
    emitter.off(CONN_STORE_EVENT, this.connListener);
    emitter.off(ATLIVE_ROOMS_EVENT, this.roomsListener);
    emitter.off(ATWORKER_SESSION_EVENT, this.sessionListener);
    this.closePanel();
  }

  // 连接从 ConnectionStore 自取（与 ChatRoomPane.refreshConnectionCore 同源；CONN_STORE_EVENT 变更重取）
  private async reloadConn(): Promise<void> {
    if (this.gone) {
      return;
    }
    let c: AtConnection | null = null;
    try {
      c = await loadConnectionSafe(hostContext(this.getUIContext()) as common.UIAbilityContext);
    } catch (e) {
      c = null;
    }
    if (this.gone) {
      return;
    }
    if (c === null) {
      this.conn = null;
      this.connSavedAt = -1;
      this.resetState();
      return;
    }
    // 配置变更（控制器地址/token 变化会刷新 configSavedAtMs）→ 清旧行重探，避免展示旧控制器用量
    const changed: boolean = this.conn === null || this.connSavedAt !== c.configSavedAtMs;
    this.conn = c;
    this.connSavedAt = c.configSavedAtMs;
    if (changed) {
      this.resetState();
    }
    this.syncAgents();
  }

  private resetState(): void {
    this.probeSeq = this.probeSeq + 1;
    this.agentsSig = '';
    this.state = new ChatContextState();
  }

  // 房间 agent 识别（live rooms 成员表 ∩ Controller 身份表 roleByMxid；无空回退）+ 变化重探
  private syncAgents(): void {
    if (this.gone) {
      return;
    }
    const agents: ChatContextAgent[] =
      contextAgentsForRoom(this.roomId, contextRoomMembersOf(this.roomId), getStates().roleByMxid);
    const sig: string = contextAgentsSigOf(agents);
    if (sig === this.agentsSig) {
      // 同一批 agent：此前因无连接/在飞未完成首探 → 连接就绪后补探一次
      if (agents.length > 0 && !this.state.checked && !this.state.loading && this.conn !== null) {
        void this.refresh();
      }
      return;
    }
    this.agentsSig = sig;
    this.probeSeq = this.probeSeq + 1;
    const next: ChatContextState = new ChatContextState();
    next.agents = agents;
    this.state = next;
    if (agents.length === 0) {
      this.closePanel();
      return;
    }
    void this.refresh();
  }

  private async probeOne(c: AtConnection, agent: ChatContextAgent): Promise<ChatContextResult> {
    const r: ChatContextResult = new ChatContextResult();
    r.agent = agent;
    try {
      r.usage = await fetchChatContext(c, this.roomId, agent.mxid);
    } catch (e) {
      r.errorKind = chatContextErrorKindOf(e as Error);
    }
    return r;
  }

  // 首探/agent 变化重探：404/405 → 行空 → 入口隐藏；非 404 错误行 → 入口可见（面板内诚实展示）
  private async refresh(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const agents: ChatContextAgent[] = this.state.agents;
    if (c === null || agents.length === 0 || this.gone || this.state.loading) {
      return;
    }
    this.probeSeq = this.probeSeq + 1;
    const seq: number = this.probeSeq;
    const starting: ChatContextState = contextStateClone(this.state);
    starting.loading = true;
    this.state = starting;
    const jobs: Promise<ChatContextResult>[] = [];
    for (const a of agents) {
      jobs.push(this.probeOne(c, a));
    }
    let results: ChatContextResult[] = [];
    try {
      results = await Promise.all(jobs);
    } catch (e) {
      results = [];
    }
    if (this.gone || seq !== this.probeSeq) {
      return;
    }
    const next: ChatContextState = contextStateClone(this.state);
    next.loading = false;
    next.checked = true;
    next.rows = contextRowsOf(results);
    this.state = next;
    if (this.dialogId >= 0 && !contextTriggerVisibleOf(next)) {
      this.closePanel();
    }
  }

  // 面板回传最新行（动作/刷新后）：入口环与可见性随快照更新
  private onPanelChanged(rows: ChatContextRow[]): void {
    if (this.gone) {
      return;
    }
    const next: ChatContextState = contextStateClone(this.state);
    next.rows = rows;
    next.checked = true;
    next.loading = false;
    this.state = next;
  }

  private openPanel(): void {
    if (this.dialogId >= 0 || this.conn === null || !contextTriggerVisibleOf(this.state)) {
      return;
    }
    this.openConn = this.conn;
    this.openAgents = this.state.agents;
    this.openRows = this.state.rows;
    const wide: boolean = this.pageW >= BP_LG;
    const opts: promptAction.CustomDialogOptions = moduleDialogOptions(
      this.gate, wide, (): void => { this.panelBuilder(); });
    opts.onWillDismiss = (action: DismissDialogAction): void => {
      this.dialogId = -1;
      action.dismiss();
    };
    void this.getUIContext().getPromptAction().openCustomDialog(opts).then((id: number): void => {
      this.dialogId = id;
      SheetDiag.log('dlg-opened', `chat.context id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'chat.context');
    });
  }

  private closePanel(): void {
    const id: number = this.dialogId;
    this.dialogId = -1;
    if (id >= 0) {
      try {
        void this.getUIContext().getPromptAction().closeCustomDialog(id);
      } catch (e) {
        // 关闭失败不影响入口状态（已按关闭处理；对话框由框架回收）
      }
    }
  }

  // 窗口级对话框内容（独立渲染树；面板自持取数/动作/轮询）
  @Builder
  panelBuilder() {
    ChatContextPanel({
      conn: this.openConn,
      roomId: this.roomId,
      agents: this.openAgents,
      initialRows: this.openRows,
      isDark: this.isDark,
      onClose: (): void => {
        this.closePanel();
      },
      onChanged: (rows: ChatContextRow[]): void => {
        this.onPanelChanged(rows);
      }
    })
  }

  build() {
    if (contextTriggerVisibleOf(this.state)) {
      // 环形用量 + 阈值色（<50 绿 / <65 黄 / <80 橙 / 其余红）；无有效用量显「—」（不显示假 0%）
      Button() {
        Stack({ alignContent: Alignment.Center }) {
          Progress({
            value: chatContextRingValueOf(contextMaxPercentOf(this.state.rows)),
            total: 100,
            type: ProgressType.Ring
          })
            .width(22)
            .height(22)
            .color(contextToneColorOf(contextMaxPercentOf(this.state.rows)))
            .backgroundColor($r('app.color.line'))
            .style({ strokeWidth: 2.5, enableSmoothEffect: true })
          if (contextMaxPercentOf(this.state.rows) === null) {
            Text('—')
              .fontSize(10)
              .fontColor($r('app.color.text_tertiary'))
          }
        }
        .width(22)
        .height(22)
      }
      .type(ButtonType.Normal)
      .width(36)
      .height(36)
      .padding(0)
      .borderRadius(18)
      .backgroundColor(Color.Transparent)
      .stateEffect(true)
      .accessibilityText(contextTriggerA11yOf(this.state))
      .onClick((): void => {
        this.openPanel();
      })
      .margin({ left: 4 })
    }
  }
}

// ==================== 上下文用量面板（对话框内容） ====================

@Component
export struct ChatContextPanel {
  // 打开时快照（独立渲染树，不随页面更新；agents/roomId/conn 在面板生命周期内不变）
  conn: AtConnection = emptyConnection();
  roomId: string = '';
  agents: ChatContextAgent[] = [];
  initialRows: ChatContextRow[] = [];
  isDark: boolean = false;
  onClose: () => void = (): void => {};
  onChanged: (rows: ChatContextRow[]) => void = (_rows: ChatContextRow[]): void => {};
  // 面板自身状态（取数/动作/轮询全在组件内，@State 变化驱动 build 重刷）
  @State state: ChatContextState = new ChatContextState();
  private gone: boolean = false;
  private probeSeq: number = 0;
  private pollTimer: number = -1;

  aboutToAppear(): void {
    const st: ChatContextState = new ChatContextState();
    st.agents = this.agents;
    st.rows = this.initialRows;
    st.checked = this.initialRows.length > 0;
    this.state = st;
    void this.refresh(true);
  }

  aboutToDisappear(): void {
    this.gone = true;
    this.stopPoll();
  }

  private async probeOne(c: AtConnection, agent: ChatContextAgent): Promise<ChatContextResult> {
    const r: ChatContextResult = new ChatContextResult();
    r.agent = agent;
    try {
      r.usage = await fetchChatContext(c, this.roomId, agent.mxid);
    } catch (e) {
      r.errorKind = chatContextErrorKindOf(e as Error);
    }
    return r;
  }

  private report(rows: ChatContextRow[]): void {
    if (!this.gone) {
      this.onChanged(rows);
    }
  }

  // 手动刷新（clearNotice=true 清提示/确认）与动作失败后/轮询重拉（保留 notice 供对照）
  private async refresh(clearNotice: boolean): Promise<void> {
    const c: AtConnection = this.conn;
    const agents: ChatContextAgent[] = this.agents;
    if (agents.length === 0 || this.gone || this.state.loading || this.state.busyAgent.length > 0) {
      return;
    }
    this.probeSeq = this.probeSeq + 1;
    const seq: number = this.probeSeq;
    const starting: ChatContextState = contextStateClone(this.state);
    starting.loading = true;
    if (clearNotice) {
      starting.notice = '';
      starting.confirmAgent = '';
    }
    this.state = starting;
    const jobs: Promise<ChatContextResult>[] = [];
    for (const a of agents) {
      jobs.push(this.probeOne(c, a));
    }
    let results: ChatContextResult[] = [];
    try {
      results = await Promise.all(jobs);
    } catch (e) {
      results = [];
    }
    if (this.gone || seq !== this.probeSeq) {
      return;
    }
    const next: ChatContextState = contextStateClone(this.state);
    next.loading = false;
    next.checked = true;
    next.rows = contextRowsOf(results);
    this.state = next;
    this.report(next.rows);
    if (next.rows.length === 0) {
      // 全部 404/405（老控制器 / agent 已不在）：收口入口与面板（不显示空面板）
      this.onClose();
      return;
    }
    this.schedulePoll();
  }

  // queued → 5s / compacting → 2s（Web 端 refetchInterval 同档）；关闭/其它状态停表
  private schedulePoll(): void {
    this.stopPoll();
    if (this.gone) {
      return;
    }
    let delay: number = 0;
    for (const row of this.state.rows) {
      if (row.errorKind.length > 0) {
        continue;
      }
      const st: string = row.usage.status;
      if (st === 'compacting') {
        delay = delay === 0 ? 2000 : Math.min(delay, 2000);
      } else if (st === 'queued') {
        delay = delay === 0 ? 5000 : Math.min(delay, 5000);
      }
    }
    if (delay <= 0) {
      return;
    }
    this.pollTimer = setTimeout((): void => {
      this.pollTimer = -1;
      if (this.gone) {
        return;
      }
      if (this.state.loading || this.state.busyAgent.length > 0) {
        this.schedulePoll();
        return;
      }
      void this.refresh(false);
    }, delay);
  }

  private stopPoll(): void {
    if (this.pollTimer >= 0) {
      clearTimeout(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private askCompact(mxid: string): void {
    if (this.state.busyAgent.length > 0) {
      return;
    }
    const next: ChatContextState = contextStateClone(this.state);
    next.confirmAgent = mxid;
    next.notice = '';
    this.state = next;
  }

  private cancelConfirm(): void {
    const next: ChatContextState = contextStateClone(this.state);
    next.confirmAgent = '';
    next.notice = '';
    this.state = next;
  }

  // compact / cancel 提交：响应即新状态；失败诚实提示并重拉；403 文案不静默。
  private async submit(mxid: string, action: string): Promise<void> {
    const c: AtConnection = this.conn;
    if (this.gone || this.state.busyAgent.length > 0) {
      return;
    }
    if (contextAgentByMxid(this.state.rows, mxid) === null) {
      return;
    }
    // 动作响应为准：作废在飞刷新；失败后显式重拉
    this.probeSeq = this.probeSeq + 1;
    const starting: ChatContextState = contextStateClone(this.state);
    starting.busyAgent = mxid;
    starting.confirmAgent = '';
    starting.notice = '';
    this.state = starting;
    let usage: ChatContextUsage | null = null;
    try {
      usage = action === 'compact'
        ? await compactChatContext(c, this.roomId, mxid)
        : await cancelChatContext(c, this.roomId, mxid);
    } catch (e) {
      if (this.gone) {
        return;
      }
      const kind: string = chatContextErrorKindOf(e as Error);
      const failed: ChatContextState = contextStateClone(this.state);
      failed.busyAgent = '';
      failed.confirmAgent = '';
      failed.notice = contextActionErrorTextOf(kind);
      this.state = failed;
      // 失败后按正源重拉（保留 notice；不本地臆断动作是否已生效）
      void this.refresh(false);
      return;
    }
    if (this.gone || usage === null) {
      return;
    }
    const next: ChatContextState = contextStateClone(this.state);
    next.busyAgent = '';
    next.confirmAgent = '';
    next.rows = contextRowsAfterAction(this.state.rows, mxid, usage);
    this.state = next;
    this.report(next.rows);
    if (next.rows.length === 0) {
      this.onClose();
      return;
    }
    this.schedulePoll();
  }

  private rowBagOf(): ContextRowBag {
    const b: ContextRowBag = new ContextRowBag();
    b.state = this.state;
    b.isDark = this.isDark;
    b.onAskCompact = (mxid: string): void => { this.askCompact(mxid); };
    b.onConfirmCompact = (mxid: string): void => { void this.submit(mxid, 'compact'); };
    b.onCancelConfirm = (): void => { this.cancelConfirm(); };
    b.onCancelCompaction = (mxid: string): void => { void this.submit(mxid, 'cancel'); };
    return b;
  }

  build() {
    DialogFrame({
      title: t($r('app.string.at_chat_usage_title')),
      onClose: (): void => {
        this.onClose();
      },
      titleAction: (): void => {
        this.refreshAction();
      },
      content: (): void => {
        this.body();
      }
    })
  }

  @Builder
  refreshAction() {
    Button() {
      Image($r('app.media.refresh_cw'))
        .width(16)
        .height(16)
        .fillColor($r('app.color.text_secondary'))
    }
    .type(ButtonType.Normal)
    .width(40)
    .height(40)
    .padding(0)
    .borderRadius(12)
    .backgroundColor(Color.Transparent)
    .enabled(!this.state.loading)
    .accessibilityText(t($r('app.string.common_refresh')))
    .onClick((): void => {
      void this.refresh(true);
    })
  }

  @Builder
  body() {
    Column() {
      if (this.state.rows.length === 0) {
        if (this.state.loading) {
          Row() {
            LoadingProgress()
              .width(18)
              .height(18)
              .color($r('app.color.text_tertiary'))
            Text(t($r('app.string.common_loading')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ left: 8 })
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .padding({ top: 36, bottom: 36 })
        } else {
          Text(t($r('app.string.at_chat_usage_unavailable')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 32, bottom: 32 })
        }
      } else {
        ForEach(this.state.rows, (row: ChatContextRow): void => {
          contextRowOf(this.rowBagOf(), row)
        }, (row: ChatContextRow): string => contextRowKeyOf(this.state, row))
      }
      if (this.state.notice.length > 0) {
        Text(this.state.notice)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_WORD)
          .textAlign(TextAlign.Center)
          .padding({ left: 12, right: 12, top: 8 })
      }
    }
    .width('100%')
    .padding({ left: 8, right: 8, top: 4, bottom: 12 })
  }
}
