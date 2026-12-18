/*
 * 房间详情页（二级）：⋮ 直接打开房间详情（其他 IM / Element 口径），
 * 房间头（头像 + 名称 + 成员数）与全部房间动作（ID 复制 / 免打扰 / 隐藏工具消息 /
 * 重命名 / 房内搜索 / 成员 / 项目文件 / 开始任务 / 清除聊天记录 / 退出）同页呈现，
 * 半模态（紧凑重命名弹窗 / 房内搜索 / 成员面板 / 项目文件）仍由本页承载。
 *
 * 与房间面板（ChatRoomPane，双宿主）的状态同步走 AppEvents 三事件：
 *   ROOM_SETTINGS_EVENT —— 本页改免打扰 / 隐藏工具 / 重命名后广播，面板重取房头与偏好；
 *   ROOM_JUMP_EVENT     —— 房内搜索命中，面板定位消息（随后本页 pop）；
 *   ROOM_PREFILL_EVENT  —— 开始任务 / 成员 @提及，面板预填输入框（随后本页 pop）。
 * 隐藏工具消息经 services/AtRoomPrefs 持久化（面板与本页同一键，跨页跨重启一致）。
 *
 * 行为保持拆分：本文件只保留页面壳——路由入口与路由参数（stack/roomId）、
 * @State 唯一事实源、三事件监听/退订（CONN_STORE_EVENT/ATLIVE_ROOMS_EVENT/ATWORKER_SESSION_EVENT）、
 * reloadConnection/任务条 AtPoller/成员与详情取数、重命名/搜索/成员/文件四张窗口级弹窗的
 * openCustomDialog + SheetGate + moduleDialogOptions + closeCustomDialog 栅栏、确认框
 * （ConfirmDialog 控制器）、导航与动作编排、标题栏/转场/安全区。纯逻辑迁
 * services/room-detail/roomDetailCore（成员角色/取值/首个非我成员/搜索分流/任务条/房间命中/
 * 重命名禁用与弹窗宽/页高），文案迁 roomDetailText；展示分区迁 components/room-detail/
 * （房间头+刷新失败 banner、任务/基础/操作/设置/危险/刷新/成员七组、复用行组件）。
 * 凭据/脱敏沿用数据层（loadConnectionSafe + AtChat 直拨），本文件不裸读写 token/凭据；
 * 旧 loadErrorRow 按值传状态（infoErr/memberErr）随行组件化清除。
 * 行为保持对照见 scripts/selftest/10-panels-split.mjs。
 */
import { promptAction } from '@kit.ArkUI';
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter, pasteboard } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW, BP_LG } from '../theme/Breakpoints';
import { popSelfOnBack, pushRoute, slideCoverTransition } from '../services/NavPush';
import {
  CONN_STORE_EVENT, ATLIVE_ROOMS_EVENT, ATWORKER_SESSION_EVENT, ChatRoomParam,
  requestRoomSettingsChanged, requestRoomJump, requestRoomPrefill, requestWfProject
} from '../services/AppEvents';
import { t, tf } from '../services/I18n';
import { AtConnection, emptyConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { getRoomHideTools, setRoomHideTools } from '../services/AtRoomPrefs';
import { TeamRoom, fetchTeamsSync, roomDisplayName } from '../services/AtData';
import {
  getRooms as liveRooms,
  getUserId as liveUserId,
  getStorageAcct,
  refreshRooms,
  clearRoomPreview,
  patchRoomMeta
} from '../services/AtLive';
import { getStates, wsOnLiveChange, WorkerSessionStates } from '../services/AtWorkerSession';
import {
  leaveRoom, forgetRoom, renameRoom, fetchRoomPowerInfo, RoomPowerInfo, openDm, setRoomMuted,
  senderShortName, fetchRoomMembers, fetchRoomInfo, RoomInfo
} from '../services/AtChat';
import { fetchWorkflowProjects, WfLoadResult } from '../services/AtWorkflow';
import { AtPoller } from '../services/AtPoller';
import { roomClearMessages } from '../services/db/AtCacheStore';
import { rememberPage } from '../services/LastPage';
import {
  memberListFor, MemberListItem, LOOP_POLL_MS
} from '../components/ChatRoomData';
import { MemberPanel, MemberDetailCard } from '../components/ChatMemberPanel';
import { SheetGate, moduleDialogOptions } from '../components/SheetGate';
import { SheetDiag } from '../components/SheetDiag';
import { ChatRoomSearchSheet } from '../components/ChatRoomSearchSheet';
import { ChatProjectFilesPanel } from '../components/ChatProjectFiles';
import { ConfirmDialog, dialogWOf, dialogHOf } from '../components/OptionDialog';
import { showToast } from '../components/PromptUtil';
import { hostContext } from '../services/HostContext';
import { RoomDetailHeader } from '../components/room-detail/RoomDetailHeader';
import {
  RoomDetailActionsGroup,
  RoomDetailBaseGroup,
  RoomDetailDangerGroup,
  RoomDetailRefreshGroup,
  RoomDetailSettingsGroup,
  RoomDetailTaskGroup
} from '../components/room-detail/RoomDetailGroups';
import { RoomDetailMembersGroup } from '../components/room-detail/RoomDetailMembersGroup';
import { RoomRenameDialog } from '../components/room-detail/RoomRenameDialog';
import { RoomTitleBar } from '../components/room-detail/RoomTitleBar';
import {
  roomFirstOtherLabelOf,
  roomLeaveLabelOf,
  roomMetaHitOf,
  roomMetaNeedsFallbackNameOf,
  roomPageHeightNextOf,
  roomRenameDialogWidthOf,
  roomSearchJumpModeOf,
  roomTaskRunIdOf,
  roomTaskSigChangedOf,
  roomTaskSigOf
} from '../services/room-detail/roomDetailCore';
import { roomLeaveDoneTextOf } from '../services/room-detail/roomDetailText';

@Builder
export function RoomDetailPageBuilder(_name: string, param: Object) {
  RoomDetailPage({ params: param })
}

@Component
export struct RoomDetailPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  private roomId: string = '';
  private userId: string = '';
  @State pageX: string = '0%';
  @State pageW: number = 0;
  @State pageH: number = 0;

  @State conn: AtConnection | null = null;
  @State roomName: string = '';
  @State members: Record<string, Object> = {};
  @State memberCount: number = 0;
  // 成员真实拉取（GET joined_members）：AtLive 缓存 sync 前为空表，进页补拉一次
  @State memberLoading: boolean = false;
  @State memberErr: string = '';
  @State muted: boolean = false;
  @State hideTools: boolean = false;
  @State sessionStates: WorkerSessionStates = new WorkerSessionStates();
  // 房间详情（插件 RoomInfoDrawer 对齐：7 个 state 事件 + 成员 power 角色，客户端聚合）：
  // null = 未取到；infoErr 非空 + null = 加载失败（错误行）；非空 + 有数据 = 刷新失败（banner）
  @State roomInfo: RoomInfo | null = null;
  @State infoLoading: boolean = false;
  @State infoErr: string = '';
  // 重命名 / 房内搜索 / 成员 / 项目文件均为窗口级对话框：节点绑定的半模态在
  // NavDestination 子树内会被框架立即关闭；
  // gate 实例保留仅取日志标签；对话框 id：openCustomDialog 返回、closeCustomDialog 用；-1 = 未打开
  @State powerInfo: RoomPowerInfo | null = null;
  @State memberDetailMxid: string = '';
  @State searchOpenSeq: number = 0;
  // 重命名弹窗（紧凑化）：输入文本/保存中迁入自持组件 RoomRenameDialog；
  // 页面仅持 gate 标签与窗口级对话框 id（弹窗栅栏在壳）
  private renameGate: SheetGate = new SheetGate('roomdetail.rename');
  private renameDialogId: number = -1;
  private memberGate: SheetGate = new SheetGate('roomdetail.member');
  private memberDialogId: number = -1;
  private searchGate: SheetGate = new SheetGate('roomdetail.search');
  private searchDialogId: number = -1;
  private filesGate: SheetGate = new SheetGate('roomdetail.files');
  private filesDialogId: number = -1;
  private mutedLoaded: boolean = false;
  // 任务条（房间任务胶囊自输入区浮层迁到详情页）：
  // loop 状态（单 worker 房才归属）+ 模式名 + 活动项目 runId（入口）；
  // 轮询 / 退避 / 前后台门控走 AtPoller，与 ChatRoomWf 的 loop 轮询同周期同口径
  @State taskLoading: boolean = false;
  @State taskState: string = '';
  @State taskMode: string = '';
  @State taskRunId: string = '';
  private taskPoller: AtPoller | null = null;
  private taskSig: string = '';
  // 危险确认（退出房间 / 退出并删除 / 清除记录）：ConfirmDialog 控制器（替代 AlertDialog.show）
  private leaveCtrl: CustomDialogController | null = null;
  private leaveForgetCtrl: CustomDialogController | null = null;
  private clearCtrl: CustomDialogController | null = null;
  private themeListener: ThemeListener | null = null;

  private connListener: Callback<emitter.EventData> = (): void => {
    void this.reloadConnection();
  };
  private roomsListener: Callback<emitter.EventData> = (): void => {
    this.applyRoomMeta();
    wsOnLiveChange();
  };
  private sessionListener: Callback<emitter.EventData> = (): void => {
    this.sessionStates = getStates();
  };

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
    const h: number = typeof now.height === 'number' ? now.height as number : 0;
    this.pageH = roomPageHeightNextOf(h, this.pageH);
    SheetDiag.log('page-area', `roomdetail w=${this.pageW} h=${this.pageH}`);
  };

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const rec: Record<string, Object> = this.params as Record<string, Object>;
    const st: Object | undefined = rec['stack'];
    this.stack = (st === undefined || st === null) ? null : st as NavPathStack;
    const rid: Object | undefined = rec['roomId'];
    if (typeof rid === 'string') {
      this.roomId = rid as string;
    }
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    // 激活半模态证据链文件通道（files/sheet-diag.log）并记页面生命周期
    SheetDiag.init(ctx);
    SheetDiag.log('page-about-to-appear', 'roomdetail');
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
    emitter.on(ATLIVE_ROOMS_EVENT, this.roomsListener);
    emitter.on(ATWORKER_SESSION_EVENT, this.sessionListener);
    void this.reloadConnection();
  }

  aboutToDisappear(): void {
    SheetDiag.log('page-about-to-disappear', 'roomdetail');
    this.stopTaskPoller();
    emitter.off(CONN_STORE_EVENT, this.connListener);
    emitter.off(ATLIVE_ROOMS_EVENT, this.roomsListener);
    emitter.off(ATWORKER_SESSION_EVENT, this.sessionListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async reloadConnection(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    this.userId = liveUserId();
    this.applyRoomMeta();
    if (this.conn !== null) {
      void this.loadMuted();
      void this.loadHideTools();
      void this.loadMembers();
      void this.loadRoomInfo();
      // 任务条：立即取一轮 + 起周期轮询（连接切换后重建，worker 归属随之重算）
      this.taskLoading = true;
      this.taskSig = '';
      void this.pollTaskOnce();
      this.startTaskPoller();
    } else {
      this.stopTaskPoller();
      this.taskLoading = false;
      this.taskState = '';
      this.taskMode = '';
      this.taskRunId = '';
      this.taskSig = '';
    }
  }

  // ==================== 任务条（loop 状态 + 活动项目入口） ====================

  // 单轮取数：活动项目匹配（fetchWorkflowProjects 30s 模块缓存；仅非终态匹配给 runId，
  // 终态/无匹配 = 无入口）。签名去重防无谓重渲；apiOk=false 计失败喂 AtPoller 退避
  private async pollTaskOnce(): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return true;
    }
    try {
      // loop 状态归属：worker 组无数据源（恒空）→ state/mode 恒空 = 不显 chip
      const state: string = '';
      const mode: string = '';
      const res: WfLoadResult = await fetchWorkflowProjects(c, false);
      const runId: string = roomTaskRunIdOf(res.apiOk, this.roomId, this.roomName, res.events);
      this.taskLoading = false;
      const sig: string = roomTaskSigOf(state, mode, runId);
      if (roomTaskSigChangedOf(this.taskSig, sig)) {
        this.taskSig = sig;
        this.taskState = state;
        this.taskMode = mode;
        this.taskRunId = runId;
      }
      return res.apiOk;
    } catch (e) {
      return false;
    }
  }

  private startTaskPoller(): void {
    if (this.taskPoller !== null) {
      this.taskPoller.stop();
      this.taskPoller = null;
    }
    this.taskPoller = new AtPoller((): Promise<boolean> => {
      return this.pollTaskOnce();
    }, LOOP_POLL_MS);
    this.taskPoller.start();
  }

  private stopTaskPoller(): void {
    if (this.taskPoller !== null) {
      this.taskPoller.stop();
      this.taskPoller = null;
    }
  }

  // 真实成员列表：AtLive 缓存只有全量 /teams/sync 才填 members（冷启动 rooms 表兜底
  // 是空表），进页补拉一次 joined_members 并回填页面 + AtLive（房间列表/面板短名一并受益）。
  // 缓存已有成员表则不重复拨号（sync 落定后 members 齐）。
  private async loadMembers(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    if (Object.keys(this.members).length > 0) {
      return;
    }
    this.memberLoading = true;
    this.memberErr = '';
    try {
      const ms: Record<string, Object> = await fetchRoomMembers(c, this.roomId);
      this.members = ms;
      const n: number = Object.keys(ms).length;
      if (n > 0) {
        this.memberCount = n;
      }
      patchRoomMeta(this.roomId, '', ms, n);
    } catch (e) {
      this.memberErr = e instanceof Error ? e.message : String(e);
    }
    this.memberLoading = false;
  }

  // 房间详情（插件 RoomInfoDrawer 数据源，客户端聚合，见 services/AtChat fetchRoomInfo）：
  // 入口 = 进页 / 重命名成功后 / 底部「刷新」行。刷新失败保留旧数据 + 顶部 banner（与插件同口径）
  private async loadRoomInfo(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.infoLoading = true;
    try {
      const info: RoomInfo = await fetchRoomInfo(c, this.roomId);
      this.roomInfo = info;
      this.infoErr = '';
    } catch (e) {
      this.infoErr = e instanceof Error ? e.message : String(e);
    }
    this.infoLoading = false;
  }

  // 房间列表（AtLive 实时缓存）到达/更新 → 同步名称与成员表
  private applyRoomMeta(): void {
    const hit: TeamRoom | null = roomMetaHitOf(liveRooms(), this.roomId);
    if (hit !== null) {
      this.roomName = roomDisplayName(hit);
      this.members = hit.members;
      this.memberCount = hit.memberCount;
      // 缓存成员表由 sync 落定后，补拉态归位（失败的 err 不再压在列表上）
      if (Object.keys(hit.members).length > 0) {
        this.memberLoading = false;
        this.memberErr = '';
      }
      return;
    }
    if (roomMetaNeedsFallbackNameOf(this.roomName)) {
      this.roomName = t($r('app.string.at_chat_room_fallback'));
    }
  }

  private connSafe(): AtConnection {
    const c: AtConnection | null = this.conn;
    if (c !== null) {
      return c;
    }
    return emptyConnection();
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private copyText(text: string): void {
    const unit: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(unit);
    this.toast(t($r('app.string.at_chat_copied')));
  }

  // 免打扰态首进拉一次（fetchTeamsSync 走缓存，开销可忽略）
  private async loadMuted(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.mutedLoaded) {
      return;
    }
    this.mutedLoaded = true;
    try {
      const data = await fetchTeamsSync(c, false);
      this.muted = data.mutedRooms.indexOf(this.roomId) >= 0;
    } catch (e) {
      // 免打扰态拉取失败不影响详情页
    }
  }

  // 隐藏工具消息：跨页跨重启一致（AtRoomPrefs）
  private async loadHideTools(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.hideTools = await getRoomHideTools(ctx, this.roomId);
  }

  private async toggleMuted(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.userId.length === 0) {
      return;
    }
    try {
      await setRoomMuted(c, this.roomId, this.userId, !this.muted);
      this.muted = !this.muted;
      requestRoomSettingsChanged(this.roomId);
    } catch (e) {
      this.toast(t($r('app.string.at_chat_action_failed')));
    }
  }

  private async toggleTools(): Promise<void> {
    this.hideTools = !this.hideTools;
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    await setRoomHideTools(ctx, this.roomId, this.hideTools);
    requestRoomSettingsChanged(this.roomId);
  }

  // ==================== 重命名 ====================

  private openRename(): void {
    this.powerInfo = null;
    // 紧凑化：单输入框预填当前名，宽 min(屏宽-48, 360)、高自适应
    // （输入文本/保存中由 RoomRenameDialog 自持；预填 = 打开时房名）
    // 窗口级对话框：节点绑定的半模态在 NavDestination 子树内会被框架立即关闭，
    // openCustomDialog 不走节点绑定；关闭用打开时返回的 id
    const opts: promptAction.CustomDialogOptions = moduleDialogOptions(
      this.renameGate, this.pageW >= BP_LG, (): void => { this.renameSheet() }
    );
    // 弹窗宽：min(屏宽-48, 360) / 首帧回退 '92%'（核心函数返回 number|string，收窄为 Dimension）
    opts.width = roomRenameDialogWidthOf(this.pageW) as Dimension;
    // 高度自适应内容（紧凑三行）：不设 height（Dimension 不接受 'auto'，省略即内容撑开）
    this.getUIContext().getPromptAction().openCustomDialog(opts).then((id: number): void => {
      this.renameDialogId = id;
      SheetDiag.log('dlg-opened', `${this.renameGate.label} id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'roomdetail.rename');
    });
    // 打开即预取权限诊断（与面板同序；失败不拦截保存，仅无警告行）
    const c: AtConnection | null = this.conn;
    if (c !== null && this.userId.length > 0) {
      void fetchRoomPowerInfo(c, this.roomId, this.userId)
        .then((pi: RoomPowerInfo): void => {
          this.powerInfo = pi;
        })
        .catch((): void => {
          this.powerInfo = null;
        });
    }
  }

  private async doRename(name: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      await renameRoom(c, this.roomId, name);
      this.roomName = name;
      // 回填 AtLive 缓存（本地 + DB + 房间列表）：否则下一帧 rooms 事件会用旧名覆盖，
      // 呈现「改了没生效」
      patchRoomMeta(this.roomId, name, null, 0);
      requestRoomSettingsChanged(this.roomId);
      // 重命名后重取详情（与插件 rename 后 refreshTick 重拉 info 同口径）
      void this.loadRoomInfo();
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      if (msg.indexOf('403') >= 0) {
        // 权限不足 → 重取权限表，表单警告行即时给出根因
        if (this.userId.length > 0) {
          void fetchRoomPowerInfo(c, this.roomId, this.userId)
            .then((pi: RoomPowerInfo): void => {
              this.powerInfo = pi;
            })
            .catch((): void => {});
        }
        throw new Error(t($r('app.string.at_rename_failed_perm')));
      }
      // 非权限错误（断网 / 代理不可达 / 服务超时）：透传错误分类层的中文提示，
      // 不再吞成泛化「操作失败」
      throw new Error(msg.length > 0 ? msg : t($r('app.string.at_chat_action_failed')));
    }
  }

  // ==================== 房内搜索 / 成员 / 项目文件 ====================

  private openSearch(): void {
    this.searchOpenSeq++;
    this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.searchGate, this.pageW >= BP_LG, (): void => { this.searchSheet() }
    )).then((id: number): void => {
      this.searchDialogId = id;
      SheetDiag.log('dlg-opened', `roomdetail.search id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'roomdetail.search');
    });
  }

  private openMembers(): void {
    this.memberDetailMxid = '';
    // 成员列表是内容最长的窗口弹窗：宽 min(pageW-32, 420)、高 0.7 屏，
    // 列表内容在 DialogFrame 内自滚；moduleDialogOptions 每次返回新对象 → 创建处覆盖安全。
    // 重命名（紧凑宽 min(pageW-48,360)）创建处已覆盖；搜索 / 文件表单走既有 % 宽
    const opts: promptAction.CustomDialogOptions = moduleDialogOptions(
      this.memberGate, this.pageW >= BP_LG, (): void => { this.memberSheet() }
    );
    opts.width = dialogWOf(this.pageW);
    opts.height = dialogHOf(this.pageH);
    this.getUIContext().getPromptAction().openCustomDialog(opts).then((id: number): void => {
      this.memberDialogId = id;
      SheetDiag.log('dlg-opened', `roomdetail.member id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'roomdetail.member');
    });
  }

  private openFiles(): void {
    this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.filesGate, this.pageW >= BP_LG, (): void => { this.filesSheet() }
    )).then((id: number): void => {
      this.filesDialogId = id;
      SheetDiag.log('dlg-opened', `roomdetail.files id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'roomdetail.files');
    });
  }

  // 成员详情卡的成员条目（与面板列表同源派生；成员表缺失时回退短名）
  private memberItemOf(mxid: string): MemberListItem {
    const items: MemberListItem[] = memberListFor(this.members, this.roomId, this.userId);
    for (const it of items) {
      if (it.mxid === mxid) {
        return it;
      }
    }
    const def: MemberListItem = new MemberListItem();
    def.mxid = mxid;
    def.label = senderShortName(mxid, this.members);
    return def;
  }

  // 房内搜索命中 → 定位（两宿主分流）：
  //  ① 栈下一层是同房聊天页（聊天页 ⋮ 进详情）：面板订阅 ROOM_JUMP_EVENT 消费，本页 pop；
  //  ② 房间列表 ⋮ 直接进详情（栈下无聊天页）：跳转事件无人消费、点结果无反应——
  //     pop 后开房间页，落页后由 jumpEventId 自行定位（ChatRoomPage 读参消费）
  private handleSearchJump(eventId: string): void {
    if (this.searchDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.searchDialogId);
      this.searchDialogId = -1;
    }
    SheetDiag.log('state-false', 'roomdetail.search/handleSearchJump');
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    const belowIdx: number = st.size() - 2;
    const names: string[] = st.getAllPathName();
    let belowRoomId: string = '';
    if (belowIdx >= 0 && names[belowIdx] === 'chatroom') {
      const p: Record<string, Object> = st.getParamByIndex(belowIdx) as Record<string, Object>;
      const rid: Object | undefined = p['roomId'];
      if (typeof rid === 'string') {
        belowRoomId = rid as string;
      }
    }
    if (roomSearchJumpModeOf(names, belowIdx, belowRoomId, this.roomId) === 'jump') {
      requestRoomJump(this.roomId, eventId);
      this.popSelf();
      return;
    }
    this.popSelf();
    // 分栏下切走页签再切回来要能放回这个房间（services/LastPage，与单聊入口同口径）
    rememberPage(1, 'chatroom', this.roomId);
    const param: ChatRoomParam = { stack: st, roomId: this.roomId, jumpEventId: eventId };
    pushRoute(st, 'chatroom', param);
  }

  // 成员面板 @ 提及 → 面板预填 + 返回房间
  private memberMention(mxid: string): void {
    const label: string = senderShortName(mxid, this.members);
    if (this.memberDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.memberDialogId);
      this.memberDialogId = -1;
    }
    SheetDiag.log('state-false', 'roomdetail.member/memberMention');
    requestRoomPrefill(this.roomId, '', label);
    this.popSelf();
  }

  // 成员详情「单聊」：worker 走既有 DM 房间，其余 openDm；先返回本页再开/落房间页
  private async handleDm(mxid: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    const st: NavPathStack | null = this.stack;
    if (c === null || st === null) {
      return;
    }
    if (this.memberDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.memberDialogId);
      this.memberDialogId = -1;
    }
    SheetDiag.log('state-false', 'roomdetail.member/handleDm');
    let targetRoom: string = '';
    // 原 worker 组 worker→room 快捷映射无数据源（恒空）→ 统一走 openDm
    try {
      const res = await openDm(c, mxid);
      if (!res.ok || res.roomId.length === 0) {
        this.toast(t($r('app.string.at_chat_action_failed')));
        return;
      }
      targetRoom = res.roomId;
      void refreshRooms(true);
    } catch (e) {
      this.toast(t($r('app.string.at_chat_action_failed')));
      return;
    }
    this.popSelf();
    // 分栏下切走页签再切回来要能放回这个房间（services/LastPage）
    rememberPage(1, 'chatroom', targetRoom);
    const param: ChatRoomParam = { stack: st, roomId: targetRoom, jumpEventId: '' };
    pushRoute(st, 'chatroom', param);
  }

  // ==================== 开始任务 / 退出 ====================

  // 开始任务：模板（含 @ 目标）预填面板输入框 + 返回房间
  private startTask(): void {
    const target: string = roomFirstOtherLabelOf(this.members, this.userId, this.roomName);
    requestRoomPrefill(this.roomId, tf($r('app.string.at_chat_task_template'), target), target);
    this.popSelf();
  }

  // 危险确认：ConfirmDialog 替代 AlertDialog.show —— 宽随屏现算、
  // 正文上限 0.7 屏内现算、确认钮红色（status_error token）。
  // 文案对齐插件 RoomInfoDrawer：标题含房间名、按钮「退出 / 返回」
  private confirmLeave(): void {
    this.leaveCtrl = new CustomDialogController({
      builder: ConfirmDialog({
        title: tf($r('app.string.at_chat_leave_confirm'), roomLeaveLabelOf(this.roomName, this.roomId)),
        message: t($r('app.string.at_chat_leave_msg')),
        confirmLabel: t($r('app.string.at_chat_leave_ok')),
        cancelLabel: t($r('app.string.common_back')),
        danger: true,
        pageH: this.pageH,
        onConfirm: (): void => {
          this.leaveCtrl = null;
          void this.doLeave(false);
        },
        onCancel: (): void => { this.leaveCtrl = null; }
      }),
      width: dialogWOf(this.pageW),
      customStyle: false,
      alignment: DialogAlignment.Center
    });
    this.leaveCtrl.open();
  }

  // 退出并删除（leave + forget，插件 RoomInfoDrawer「退出并删除」同款不可撤销确认）
  private confirmLeaveForget(): void {
    this.leaveForgetCtrl = new CustomDialogController({
      builder: ConfirmDialog({
        title: tf($r('app.string.at_chat_leave_forget_confirm'), roomLeaveLabelOf(this.roomName, this.roomId)),
        message: t($r('app.string.at_chat_leave_forget_detail')),
        confirmLabel: t($r('app.string.at_chat_leave_forget')),
        cancelLabel: t($r('app.string.common_back')),
        danger: true,
        pageH: this.pageH,
        onConfirm: (): void => {
          this.leaveForgetCtrl = null;
          void this.doLeave(true);
        },
        onCancel: (): void => { this.leaveForgetCtrl = null; }
      }),
      width: dialogWOf(this.pageW),
      customStyle: false,
      alignment: DialogAlignment.Center
    });
    this.leaveForgetCtrl.open();
  }

  private async doLeave(forget: boolean): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      await leaveRoom(c, this.roomId);
      if (forget) {
        await forgetRoom(c, this.roomId);
      }
      void refreshRooms(true);
      this.toast(roomLeaveDoneTextOf(forget, roomLeaveLabelOf(this.roomName, this.roomId)));
      this.popSelf();
      // 钻取宿主：栈内下方一层是同房聊天页则一并移除，返回直接回房间列表
      this.popSameRoomBelow();
    } catch (e) {
      this.toast(t($r('app.string.at_chat_leave_failed')));
    }
  }

  // 清除聊天记录：二次确认 → DB 清 + 列表行内存预览归零（与房间行长按菜单同语义，ChatPane lpActClear）
  private confirmClearRecords(): void {
    this.clearCtrl = new CustomDialogController({
      builder: ConfirmDialog({
        title: t($r('app.string.at_chat_menu_clear')),
        message: t($r('app.string.at_chat_menu_clear_confirm')),
        confirmLabel: t($r('app.string.common_confirm')),
        cancelLabel: t($r('app.string.common_cancel')),
        danger: true,
        pageH: this.pageH,
        onConfirm: (): void => {
          this.clearCtrl = null;
          void this.doClearRecords();
        },
        onCancel: (): void => { this.clearCtrl = null; }
      }),
      width: dialogWOf(this.pageW),
      customStyle: false,
      alignment: DialogAlignment.Center
    });
    this.clearCtrl.open();
  }

  private async doClearRecords(): Promise<void> {
    const acct: string = getStorageAcct();
    if (acct.length === 0) {
      this.toast(t($r('app.string.at_chat_action_failed')));
      return;
    }
    try {
      await roomClearMessages(acct, this.roomId);
      clearRoomPreview(this.roomId);
      this.toast(t($r('app.string.at_chat_menu_clear_done')));
    } catch (e) {
      this.toast(t($r('app.string.at_chat_action_failed')));
    }
  }

  private popSelf(): void {
    popSelfOnBack(this.stack);
  }

  private popSameRoomBelow(): void {
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    const idx: number = st.size() - 1;
    if (idx < 0) {
      return;
    }
    const names: string[] = st.getAllPathName();
    if (names[idx] !== 'chatroom') {
      return;
    }
    const p: Record<string, Object> = st.getParamByIndex(idx) as Record<string, Object>;
    const rid: Object | undefined = p['roomId'];
    if (typeof rid === 'string' && (rid as string) === this.roomId) {
      st.pop();
    }
  }

  // ==================== 视图（弹窗内容 + 标题栏；分区组件见 components/room-detail） ====================

  // 紧凑重命名弹窗：内容 = 自持组件 RoomRenameDialog（输入文本/保存中/警告行）；
  // 窗口级弹窗栅栏（openCustomDialog + SheetGate + moduleDialogOptions + closeCustomDialog）仍在壳
  @Builder
  renameSheet() {
    RoomRenameDialog({
      initialName: this.roomName,
      powerInfo: this.powerInfo,
      isDark: this.isDark,
      onCancel: (): void => {
        this.closeRenameDialog('roomdetail.rename/cancel');
      },
      onSaved: (): void => {
        this.closeRenameDialog('roomdetail.rename/saved');
      },
      onError: (msg: string): void => {
        this.toast(msg);
      },
      onSave: (name: string): Promise<void> => this.doRename(name)
    })
  }

  private closeRenameDialog(logLabel: string): void {
    this.getUIContext().getPromptAction().closeCustomDialog(this.renameDialogId);
    this.renameDialogId = -1;
    SheetDiag.log('state-false', logLabel);
  }

  @Builder
  searchSheet() {
    ChatRoomSearchSheet({
      conn: this.connSafe(),
      roomId: this.roomId,
      isDark: this.isDark,
      theme: this.theme,
      members: this.members,
      openSeq: this.searchOpenSeq,
      onJump: (eventId: string): void => {
        this.handleSearchJump(eventId);
      }
    })
  }

  // 成员半模态内容：列表态 ↔ 详情卡（memberDetailMxid 非空=详情）
  @Builder
  memberSheet() {
    if (this.memberDetailMxid.length > 0) {
      MemberDetailCard({
        conn: this.connSafe(),
        mxid: this.memberDetailMxid,
        item: this.memberItemOf(this.memberDetailMxid),
        roomId: this.roomId,
        roomName: this.roomName,
        isDark: this.isDark,
        onDm: (mxid: string): void => {
          void this.handleDm(mxid);
        },
        onMention: (mxid: string): void => {
          this.memberMention(mxid);
        }
      })
    } else {
      MemberPanel({
        roomName: this.roomName,
        memberCount: this.memberCount,
        items: memberListFor(this.members, this.roomId, this.userId),
        loading: this.memberLoading,
        err: this.memberErr,
        onRetry: (): void => {
          void this.loadMembers();
        },
        sessionMap: this.sessionStates.byMxid,
        isDark: this.isDark,
        onMention: (mxid: string): void => {
          this.memberMention(mxid);
        },
        onDetail: (mxid: string): void => {
          this.memberDetailMxid = mxid;
        }
      })
    }
  }

  @Builder
  filesSheet() {
    ChatProjectFilesPanel({
      conn: this.connSafe(),
      roomId: this.roomId,
      roomName: this.roomName,
      roomTopic: '',
      isDark: this.isDark
    })
  }

  build() {
    HdsNavDestination() {
      // 内层普通容器节点承载 4 个半模态（绑定见下方 bind* 链的注释）。
      Stack() {
      Row() {
        Column() {
          if (this.conn === null) {
            Column() {
              // 沉浸：首子占位 = 栏体 106
              Column()
                .width('100%')
                .height(UiTokens.secondaryTopInset)
              Text(t($r('app.string.at_settings_no_conn')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.text_secondary'))
                .padding(20)
                .textAlign(TextAlign.Center)
            }
            .width('100%')
          } else {
            Scroll() {
              Column() {
                // 沉浸：内容从 y=0 起、滚到标题栏之下（平台 blur 罩住）；首占位 = 栏体 106
                Column()
                  .width('100%')
                  .height(UiTokens.secondaryTopInset)
                // 房间头 + 刷新失败 banner
                RoomDetailHeader({
                  roomId: this.roomId,
                  roomName: this.roomName,
                  memberCount: this.memberCount,
                  showRefreshBanner: this.roomInfo !== null && this.infoErr.length > 0,
                  infoErr: this.infoErr
                })
                // 任务条（自输入区胶囊迁入）：loop 状态 + 模式名 + 活动项目入口；
                // 加载 / 无任务均显式给行（不藏组）
                RoomDetailTaskGroup({
                  taskLoading: this.taskLoading,
                  taskState: this.taskState,
                  taskMode: this.taskMode,
                  taskRunId: this.taskRunId,
                  onOpenProject: (runId: string): void => {
                    requestWfProject(runId);
                  }
                })
                // 基础信息组：ID 行 + 主题 + 免打扰 / 隐藏工具开关
                RoomDetailBaseGroup({
                  roomId: this.roomId,
                  isDark: this.isDark,
                  roomInfo: this.roomInfo,
                  muted: this.muted,
                  hideTools: this.hideTools,
                  onCopy: (text: string): void => {
                    this.copyText(text);
                  },
                  onToggleMuted: (): void => {
                    void this.toggleMuted();
                  },
                  onToggleTools: (): void => {
                    void this.toggleTools();
                  }
                })
                // 房间操作组（重命名 / 搜索 / 成员 / 项目文件 / 开始任务）
                RoomDetailActionsGroup({
                  memberCount: this.memberCount,
                  onRename: (): void => {
                    this.openRename();
                  },
                  onSearch: (): void => {
                    this.openSearch();
                  },
                  onMembers: (): void => {
                    this.openMembers();
                  },
                  onFiles: (): void => {
                    this.openFiles();
                  },
                  onStartTask: (): void => {
                    this.startTask();
                  }
                })
                // 设置组（加入规则 / 加密 / 创建者；未取到 roomInfo 时给 加载 / 失败重试 态）
                RoomDetailSettingsGroup({
                  roomInfo: this.roomInfo,
                  infoErr: this.infoErr,
                  onRetry: (): void => {
                    void this.loadRoomInfo();
                  }
                })
                // 危险操作组（清除聊天记录 / 退出房间 / 退出并删除；确认框栅栏在壳）
                RoomDetailDangerGroup({
                  onClear: (): void => {
                    this.confirmClearRecords();
                  },
                  onLeave: (): void => {
                    this.confirmLeave();
                  },
                  onLeaveForget: (): void => {
                    this.confirmLeaveForget();
                  }
                })
                // 成员组常显（对齐插件 RoomInfoDrawer 成员块：标题「成员（N 人）」；空房给
                // 「暂无成员」行，与插件 暂无成员 态同）；加载/失败重试三态与成员面板同口径。
                RoomDetailMembersGroup({
                  members: this.members,
                  roomId: this.roomId,
                  userId: this.userId,
                  memberCount: this.memberCount,
                  memberLoading: this.memberLoading,
                  memberErr: this.memberErr,
                  roomInfo: this.roomInfo,
                  onRetry: (): void => {
                    void this.loadMembers();
                  }
                })
                // 刷新（对齐插件 RoomInfoDrawer footer 刷新钮：重取房间详情；加载中禁用）
                RoomDetailRefreshGroup({
                  infoLoading: this.infoLoading,
                  onRefresh: (): void => {
                    if (!this.infoLoading) {
                      void this.loadRoomInfo();
                    }
                  }
                })
              }
              .width('100%')
              // 顶部不留白（106 占位是首项）；底部只留手势条 inset（二级页不用 bottomInset）
              .padding({
                left: UiTokens.pageHMargin, right: UiTokens.pageHMargin,
                top: 0, bottom: UiTokens.secondaryEndInset
              })
            }
            .width('100%')
            .layoutWeight(1)
            .scrollBar(BarState.Auto)
            .align(Alignment.Top)
          }
        }
        .width(wideClampW(this.pageW))
        .height('100%')
        .backgroundColor($r('app.color.page_bg'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.page_bg'))
      .onAreaChange(this.onPageArea)
      }
      .width('100%')
      .height('100%')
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
          RoomTitleBar({ roomName: this.roomName })
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
