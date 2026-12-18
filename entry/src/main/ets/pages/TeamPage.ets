/*
 * 团队管理（二级页）—— teamrefactor-123 A 阶段入口：4 卡片 IA。
 *
 * ① 团队列表 → 搜索列表（TeamListPage，含创建团队）→ 团队详情（TeamDetailPage：拓扑 + 配置）
 * ② CRD 管理（teamb-134：CrdManagePage，四类列表/详情/导出/离线缓存）
 * ③ 团队访问配置（TeamAccessPage：按人员配置可访问团队，L1）
 * ④ 人员列表 → 搜索列表（TeamMemberListPage，含员工入职）→ 人员详情（复用 TeamWorkerDetail）
 *
 * 深链：params.workerName 非空（Index workerDetailListener）→ 本页落稳后 400ms
 * 再 pushRoute workerdetail 直达该 Worker（落页先完成本页转场，避免双转场同帧冲突）。
 *
 * 顶部保留「刷新 + 自动刷新 N 秒」（TeamHeaderBar）；
 * 原「管理」区（管理三表 + 访问矩阵 + 新建 Worker）已并入各卡片落地页（teamentry-129）。
 *
 * 数据：结构树 + 管理面双源 30s 静默轮询（在屏期间）；进页/手动刷新 force=true（绕 60s 负缓存）。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition, pushRoute } from '../services/NavPush';
import { CONN_STORE_EVENT, WorkerDetailParam } from '../services/AppEvents';
import { AtPoller } from '../services/AtPoller';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import {
  ManagerInfo, HumanInfo, TeamAdmin, TeamStructure
} from '../services/AtTeam';
import {
  scopeUser, scopeIsL1, scopeIdentityOf,
  scopeTeams, scopeCardVisible, scopeTeamsText, scopeWorkersText
} from '../services/team/teamScope';
import {
  loadTeamData, TeamDataLoadResult, EntryCounts, entryCountsOf
} from '../services/team/teamData';
import { loadTeamSnapshot, saveTeamSnapshot, TeamSnapshot, isSnapshotFresh } from '../services/team/teamSnapshot';
import { mergeTeamSnapshot, TeamMergeResult } from '../services/team/teamMerge';
import { ControllerVersion, imageTag, fetchControllerVersion } from '../services/AtNodeVersion';
import { TeamHeaderBar } from '../components/team/TeamHeaderBar';
import { TeamScopeCard } from '../components/team/TeamScopeCard';
import { EntryCard } from '../components/team/EntryCard';

import { TeamNoConnView, TeamFallbackBanner } from '../components/team/TeamStatusViews';
import { showToast } from '../components/PromptUtil';
import { hostContext } from '../services/HostContext';

const POLL_MS: number = 30000;

@Builder
export function TeamPageBuilder(_name: string, param: Object) {
  TeamPage({ params: param })
}

@Component
export struct TeamPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;

  @State conn: AtConnection | null = null;
  @State hasToken: boolean = false;
  @State quickOpen: boolean = true;
  @State teamsOpen: boolean = true;
  @State peopleOpen: boolean = true;
  @State structure: TeamStructure | null = null;
  @State admin: TeamAdmin | null = null;
  @State adminFailCount: number = 0;
  // 结构树连续失败计数（teamdata-127：卡片失败态判据，>0 && structure===null 显错误文案）
  @State structureFailCount: number = 0;
  // 页头版本徽章（镜像 tag 优先 → /api/v1/version 兜底；服务侧 60s 缓存）
  @State ctrlVer: ControllerVersion | null = null;
  // 刷新往返在途（页头刷新钮 spinner；插件 loading = treeLoading||adminLoading，静默轮询同走）
  @State refreshing: boolean = false;

  private poller: AtPoller | null = null;
  // 深链 workerdetail 延迟推送期间本页被销毁（快速返回）→ 回调里丢弃
  private deepLinkTimer: number = -1;
  private closed: boolean = false;
  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
  };
  private themeListener: ThemeListener | null = null;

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
    // 深链：消息行头像菜单「Worker 配置」→ 本页落稳后直达该 Worker 详情
    const wn: Object | undefined = rec['workerName'];
    const workerName: string = (wn === undefined || wn === null) ? '' : String(wn);
    if (workerName.length > 0 && this.stack !== null) {
      const stk: NavPathStack = this.stack;
      this.deepLinkTimer = setTimeout((): void => {
        this.deepLinkTimer = -1;
        if (this.closed) {
          return;
        }
        const p: WorkerDetailParam = { stack: stk, workerName: workerName };
        pushRoute(stk, 'workerdetail', p);
      }, 400);
    }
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
    void this.reload();
  }

  aboutToDisappear(): void {
    this.closed = true;
    if (this.deepLinkTimer !== -1) {
      clearTimeout(this.deepLinkTimer);
      this.deepLinkTimer = -1;
    }
    this.stopPolling();
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    // PR-1：先画本地快照（冷启动也能立刻出内容），再后台校验
    const c0: AtConnection | null = this.conn;
    if (c0 !== null) {
      const snap = await loadTeamSnapshot(c0);
      if (snap !== null) {
        this.applySnapshot(snap);
      }
    }
    void this.loadAll(false);
    this.startPolling();
  }

  private startPolling(): void {
    this.stopPolling();
    this.poller = new AtPoller((): Promise<boolean> => {
      return this.loadAll(true);
    }, POLL_MS);
    this.poller.start();
  }

  private stopPolling(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  // PR-1：把快照内容填进页面状态（不改变既有加载路径，仅提前首屏）
  private applySnapshot(snap: TeamSnapshot): void {
    if (snap.structure !== null) {
      this.structure = snap.structure;
    }
    const a: TeamAdmin = new TeamAdmin();
    a.teams = snap.teams;
    a.workers = snap.workers;
    a.humans = snap.humans;
    a.managers = snap.managers;
    if (snap.teams.length > 0 || snap.workers.length > 0) {
      this.admin = a;
    }
  }

  // 返回值喂 AtPoller 退避：守卫跳过 true；结构树/管理面拉取失败 false（silent 保旧）。
  // 取数编排收口 teamData.loadTeamData（teamdata-127 共享封装，cache-inc-125 挂钩点）
  private async loadAll(silent: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return true;
    }
    // PR-3A：静默轮询时若快照仍在新鲜窗口（30s）内，直接跳过整次网络请求。
    // 进入页面（silent=false）永远校验一次，避免首屏数据陈旧。
    if (silent) {
      const snap: TeamSnapshot | null = await loadTeamSnapshot(c);
      if (snap !== null && isSnapshotFresh(snap)) {
        this.applySnapshot(snap);
        return true;
      }
    }
    // 页头刷新钮 spinner（插件 antd Button loading 口径：覆盖整次取数往返，静默轮询同走）
    this.refreshing = true;
    try {
      const r: TeamDataLoadResult =
        await loadTeamData(c, !silent, this.structureFailCount, this.adminFailCount, null);
      // PR-1：成功路径写快照（fire-and-forget，失败静默）
      void saveTeamSnapshot(c, r);
      // PR-2：与上一次快照按键合并——失败类保持旧值、不裁剪；只把变化的类赋回 @State
      const prevSnap: TeamSnapshot | null = await loadTeamSnapshot(c);
      const merged: TeamMergeResult = mergeTeamSnapshot(prevSnap, r);
      if (merged.outcome.structureChanged && merged.snapshot.structure !== null) {
        this.structure = merged.snapshot.structure;
      }
      this.structureFailCount = r.structureFailCount;
      this.hasToken = r.hasToken;
      if (r.hasToken) {
        // 页头版本徽章（/api/v1/version，服务侧 60s 缓存；失败静默 = 徽章回退镜像 tag）
        void fetchControllerVersion(c).then((v: ControllerVersion): void => {
          this.ctrlVer = v;
        }).catch((): void => {
          this.ctrlVer = null;
        });
      } else {
        this.ctrlVer = null;
      }
      this.admin = r.admin;
      this.adminFailCount = r.adminFailCount;
      if (!silent && !r.structureOk) {
        this.toast(r.structureFailMsg.length > 0
          ? r.structureFailMsg : t($r('app.string.at_team_entry_load_fail')));
      }
      return r.ok;
    } finally {
      this.refreshing = false;
    }
  }

  // ---------- 权限口径（teamScope 共享） ----------

  private myUser(): HumanInfo | null {
    return scopeUser(this.structure, this.admin);
  }

  // L1 判定走 teamScope 单点：/me 身份 ok 时按服务端 permissionLevel，
  // 身份未知回旧 token 启发式
  private isL1(): boolean {
    return scopeIsL1(this.hasToken, this.myUser(), scopeIdentityOf(this.conn));
  }

  private scopeVisible(): boolean {
    return scopeCardVisible(this.structure, this.myUser(), this.hasToken);
  }

  private scopeTeamsValue(): string {
    return scopeTeamsText(this.hasToken, this.myUser(), this.structure);
  }

  private scopeWorkersValue(): string {
    return scopeWorkersText(this.hasToken, this.myUser());
  }

  // ---------- 卡片计数（teamdata-127：与团队列表页同一数据源 + 三态） ----------
  // 加载中 = 结构树首取未落 → '—'；结构拉取失败 → 错误文案（不显 0）；
  // 已加载 = 与 TeamListPage.rowsOf 同口径双源：L1 管理面 / L2 结构树
  //（L2 无就绪口径 → 副标降级为团队数 + 人数，不造假就绪数）。

  private teamlistSub(): string {
    const c: EntryCounts = entryCountsOf(this.structure, this.admin, this.structureFailCount);
    if (c.state === 'fail') {
      return t($r('app.string.at_team_entry_load_fail'));
    }
    if (c.state === 'loading') {
      return t($r('app.string.at_team_entry_loading'));
    }
    if (c.ready >= 0) {
      return tf($r('app.string.at_team_entry_teamlist_sub'), c.teams, c.ready);
    }
    return tf($r('app.string.at_team_entry_teamlist_sub_l2'), c.teams, c.workers >= 0 ? c.workers : 0);
  }

  private memberSub(): string {
    const c: EntryCounts = entryCountsOf(this.structure, this.admin, this.structureFailCount);
    if (c.state === 'fail') {
      return t($r('app.string.at_team_entry_load_fail'));
    }
    if (c.state === 'loading') {
      return t($r('app.string.at_team_entry_loading'));
    }
    return tf($r('app.string.at_team_entry_member_sub'), c.workers >= 0 ? c.workers : 0);
  }

  // ---------- 卡片导航 ----------

  private pushTo(name: string): void {
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    const p: Record<string, Object> = {};
    p['stack'] = st;
    pushRoute(st, name, p);
  }

  // ---------- 展示值 ----------

  // 页头版本徽章（managers[0] → workers[0] → Controller 自报口径）
  private headerVersionText(): string {
    const a: TeamAdmin | null = this.admin;
    let v: string = '';
    if (a !== null) {
      const mgrs: ManagerInfo[] = a.managers;
      if (mgrs.length > 0) {
        v = imageTag(mgrs[0].image);
      }
      if (v.length === 0 && a.workers.length > 0) {
        v = imageTag(a.workers[0].image);
      }
    }
    if (v.length === 0 && this.ctrlVer !== null && this.ctrlVer.controller.length > 0 &&
      this.ctrlVer.controller !== 'dev') {
      v = this.ctrlVer.controller;
    }
    if (v.length === 0) {
      return '';
    }
    let out: string = `AgentTeams ${v}`;
    if (this.ctrlVer !== null && this.ctrlVer.kubeMode.length > 0) {
      out = `${out} · ${this.ctrlVer.kubeMode}`;
    }
    return out;
  }

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(t($r('app.string.at_team_title')))
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(56)
    .padding({ left: 80, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    HdsNavDestination() {
      Row() {
        Scroll() {
          Column() {
            // 沉浸：内容从 y=0 起、滚到标题栏之下（平台 blur 罩住）；首占位 = 栏体 106
            Column()
              .width('100%')
              .height(UiTokens.secondaryTopInset)
            TeamHeaderBar({
              versionText: this.hasToken ? this.headerVersionText() : '',
              refreshing: this.refreshing,
              onRefresh: (): void => { void this.loadAll(false); }
            })
            if (this.conn === null) {
              TeamNoConnView()
            } else {
              if (this.scopeVisible()) {
                TeamScopeCard({
                  isL1: this.isL1(),
                  teamsText: this.scopeTeamsValue(),
                  workersText: this.scopeWorkersValue(),
                  showWorkers: this.hasToken && this.admin !== null
                })
              }
              if (this.structure !== null && this.structure.treeSource === 'room-fallback') {
                TeamFallbackBanner()
              }
              // 4 卡 IA（插件 ManagePage 团队域四入口同口径）；EntryCard 必须在 build 体内
              // 直接实例化（@Builder 包层会冻结 sub 求值，见 EntryCard 头注释）
              EntryCard({
                icon: $r('app.media.users_round'),
                title: t($r('app.string.at_team_entry_teamlist')),
                sub: this.teamlistSub(),
                onTap: (): void => { this.pushTo('teamlist'); }
              })
              EntryCard({
                icon: $r('app.media.file_text'),
                title: t($r('app.string.at_team_entry_crd')),
                sub: t($r('app.string.at_team_entry_crd_sub')),
                onTap: (): void => { this.pushTo('crdmanage'); }
              })
              EntryCard({
                icon: $r('app.media.shield_check'),
                title: t($r('app.string.at_team_entry_access')),
                sub: t($r('app.string.at_team_entry_access_sub')),
                onTap: (): void => { this.pushTo('teamaccess'); }
              })
              EntryCard({
                icon: $r('app.media.user'),
                title: t($r('app.string.at_team_entry_member')),
                sub: this.memberSub(),
                onTap: (): void => { this.pushTo('teammember'); }
              })
            }
          }
          .width('100%')
          .constraintSize({ minHeight: '100%' })
          // 顶部不留白（106 占位是首项）；底部只留手势条 inset（二级页不用 bottomInset）
          .padding({ top: 0, bottom: UiTokens.secondaryEndInset })
        }
        .width(wideClampW(this.pageW))
        .height('100%')
        .scrollBar(BarState.Auto)
        .align(Alignment.Top)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .padding({
        left: UiTokens.pageHMargin,
        right: UiTokens.pageHMargin
      })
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
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
