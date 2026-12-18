/*
 * 人员管理（路由 teammember）+ 人员详情（路由 workerdetail）。
 *
 * 人员列表 = 人员域二级页（工作台插件 PeopleSection 1:1）：
 *   L1 列表（名字 / MXID 搜索、可访问团队数 chip）+ 详情列（访问与权限 / 工作区配额入口）；
 *   1 栏（手机竖屏 <600）点行 → 访问与权限大弹窗，行内配额钮仍可开配额；
 *   2 栏（≥600 手机横屏 / 平板 / 2in1）右列内联人员详情。
 * 人员详情 = 整页 TeamWorkerDetail（复用组件，模型 / 资源 / 审批 / spawn 树不重复实现）。
 * 数据与弹窗调度统一走 teamData 编排 + components/manage 复用件；
 *   本页不再保留旧的人员行组装副本。
 * 人员列表性能优化（只消费 humans 单表）：
 *   - 取数走 teamData.loadHumansData（/auth-status 探针 + /humans 单表，
 *     不再拉 structure 与其余三表）；
 *   - 快照先行（teamSnapshot，同 worker 详情页口径）：空页先上屏本地
 *     快照（「已缓存 HH:MM」标记），后台验证 = 真实取数，成功后更新快照清标记；
 *     快照新鲜（30s）则跳首轮网络；
 *   - 轮询 30s → 60s（POLL_MS，与人员详情页共享）；
 *   人员详情（workerdetail）仍走 loadTeamData 全量编排，不受影响。
 *
 * 上述人员列表的加载/轮询/六态/弹窗调度/1-2 栏骨架/右栏详情已抽到
 * components/manage/PeoplePageCore.ets；本文件 TeamMemberListPage 只保留路由壳
 * （params / 系统标题栏 / 主题 / 返回与转场），memberMode=true 选人员管理页差异：
 *   loadHumansData + 快照、authOk/authFailMsg 探针、60s 轮询、2 栏行 tap 拉配额、
 *   L1 配额回传、右栏完整详情（quotaSub/canDelete/canControl/conn/wsAccess/quota/delete）。
 * WorkerDetailPage 仍在同文件（workerdetail 路由）。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { AtPoller } from '../services/AtPoller';
import { t } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import {
  WorkerInfo, WorkerSpawnGroup, SpawnNode, SpawnsResult,
  TeamAdmin, TeamStructure
} from '../services/AtTeam';
import { scopeUser, scopeIsL1, scopeIdentityOf } from '../services/team/teamScope';
import { loadTeamData, TeamDataLoadResult } from '../services/team/teamData';
import {
  loadTeamSnapshot, saveTeamSnapshot,
  TeamSnapshot, isSnapshotFresh
} from '../services/team/teamSnapshot';
import { mergeTeamSnapshot, TeamMergeResult, shouldPaintStruct, shouldPaintAdmin } from '../services/team/teamMerge';
import { TeamNoConnView } from '../components/team/TeamStatusViews';
import { TeamWorkerDetail } from '../components/team/TeamWorkerDetail';
import { showToast } from '../components/PromptUtil';
import { hostContext } from '../services/HostContext';
import { PeoplePageCore, peoplePageTitleBar } from '../components/manage/PeoplePageCore';

// 人员域轮询周期（30s → 60s 降频：人员列表已按需 /humans 单表 + 快照先行，
// 节拍减半省带宽；AtPoller 失败自动退避。人员列表的 60s 周期随核心在
// PeoplePageCore；本常量供人员详情（workerdetail）同域共享）
const POLL_MS: number = 60000;

// ============================ 人员列表 ============================

@Builder
export function TeamMemberListPageBuilder(_name: string, param: Object) {
  TeamMemberListPage({ params: param })
}

@Component
export struct TeamMemberListPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State pageX: string = '0%';
  private stack: NavPathStack | null = null;
  private themeListener: ThemeListener | null = null;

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
  }

  aboutToDisappear(): void {
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  @Builder
  customTitleBar() {
    Row() {
      Text(t($r('app.string.at_hub_member')))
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
      // 共享核心：加载/轮询/六态/弹窗调度/1-2 栏骨架/右栏详情
      // memberMode=true = 人员管理页（快照 + loadHumansData + auth 探针 + 完整详情）
      PeoplePageCore({
        isDark: this.isDark,
        stack: this.stack,
        memberMode: true
      })
    }
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .customTransition((op: NavigationOperation, isEnter: boolean)
      : Array<NavDestinationTransition> | undefined => slideCoverTransition(op, isEnter,
        (v: string): void => { this.pageX = v; }))
    .translate({ x: this.pageX })
    .onBackPressed((): boolean => popSelfOnBack(this.stack))
    .titleBar(peoplePageTitleBar(this.isDark ? this.theme.accentDark : this.theme.accent,
      (): void => { this.customTitleBar() }))
  }
}

// ============================ 人员详情 ============================

@Builder
export function WorkerDetailPageBuilder(_name: string, param: Object) {
  WorkerDetailPage({ params: param })
}

@Component
export struct WorkerDetailPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;

  // 目标 Worker（路由参数 workerName）
  @State workerName: string = '';
  @State conn: AtConnection | null = null;
  @State hasToken: boolean = false;
  @State structure: TeamStructure | null = null;
  @State admin: TeamAdmin | null = null;
  @State spawnsData: SpawnsResult | null = null;
  // 管理面连续失败计数（teamdata-127：失败计数连续性；本页 UI 不消费）
  private adminFailCount: number = 0;

  private poller: AtPoller | null = null;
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
    const wn: Object | undefined = rec['workerName'];
    this.workerName = (wn === undefined || wn === null) ? '' : String(wn);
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

  // 返回值喂 AtPoller 退避：守卫跳过 true；结构树/管理面拉取失败 false（silent 保旧）
  // 取数编排收口 teamData.loadTeamData（teamdata-127 共享封装）；spawn 聚合走 onSpawns 回调
  // PR-1：快照内容填进页面状态（不改加载路径）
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

  private async loadAll(silent: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return true;
    }
    // 首帧：页面还是空的时先用快照上屏（新鲜度不限——旧快照也好过卡"加载中"），网络只补差异
    if (this.structure === null && this.admin === null) {
      const snap0: TeamSnapshot | null = await loadTeamSnapshot(c);
      if (snap0 !== null) {
        this.applySnapshot(snap0);
      }
    }
    if (silent) {
      const snap: TeamSnapshot | null = await loadTeamSnapshot(c);
      if (snap !== null && isSnapshotFresh(snap)) {
        this.applySnapshot(snap);
        return true;
      }
    }
    const r: TeamDataLoadResult = await loadTeamData(
      c, !silent, 0, this.adminFailCount,
      (s: SpawnsResult | null): void => {
        this.spawnsData = s;
      });
    this.hasToken = r.hasToken;
    void saveTeamSnapshot(c, r);
    // PR-2：与上一次快照按键合并——失败类保持旧值、不裁剪；只把变化的类赋回 @State
    const prevSnap: TeamSnapshot | null = await loadTeamSnapshot(c);
    const merged: TeamMergeResult = mergeTeamSnapshot(prevSnap, r);
    if (shouldPaintStruct(this.structure, merged.outcome) && merged.snapshot.structure !== null) {
      this.structure = merged.snapshot.structure;
    }
    if (shouldPaintAdmin(this.admin, merged.outcome)) {
      const a: TeamAdmin = new TeamAdmin();
      a.teams = merged.snapshot.teams;
      a.workers = merged.snapshot.workers;
      a.humans = merged.snapshot.humans;
      a.managers = merged.snapshot.managers;
      this.admin = a;
    }
    this.adminFailCount = r.adminFailCount;
    if (!silent && !r.structureOk) {
      this.toast(r.structureFailMsg.length > 0
        ? r.structureFailMsg : t($r('app.string.at_team_no_data')));
    }
    return r.ok;
  }

  // ---------- Worker 回找 ----------

  // L1 判定（teamScope 单点）：/me 身份 ok 按 permissionLevel；未知身份回旧启发式
  private isL1(): boolean {
    return scopeIsL1(this.hasToken, scopeUser(this.structure, this.admin),
      scopeIdentityOf(this.conn));
  }

  private workerOf(name: string): WorkerInfo | null {
    const a: TeamAdmin | null = this.admin;
    if (a === null) {
      return null;
    }
    for (const w of a.workers) {
      if (w.name === name) {
        return w;
      }
    }
    return null;
  }

  // Worker → 拓扑树分组（workerTree 优先，无主 workerGroups 兜底）
  private groupOf(name: string): WorkerSpawnGroup | null {
    const s: TeamStructure | null = this.structure;
    if (s === null) {
      return null;
    }
    for (const tm of s.workerTree) {
      for (const g of tm.workers) {
        if (g.worker_name === name) {
          return g;
        }
      }
    }
    for (const g of s.workerGroups) {
      if (g.worker_name === name) {
        return g;
      }
    }
    return null;
  }

  private selectedGroup(): WorkerSpawnGroup {
    const g: WorkerSpawnGroup | null = this.groupOf(this.workerName);
    return g !== null ? g : new WorkerSpawnGroup();
  }

  // 「所属团队」回退值（info.team 为空时；workerTree 归属扫描）
  private detailTeamOf(): string {
    const info: WorkerInfo | null = this.workerOf(this.workerName);
    if (info !== null && info.team.length > 0) {
      return info.team;
    }
    const s: TeamStructure | null = this.structure;
    if (s !== null) {
      const wn: string = this.workerName;
      for (const tm of s.workerTree) {
        for (const g of tm.workers) {
          if (g.worker_name === wn) {
            return tm.team_name;
          }
        }
      }
    }
    return '';
  }

  private spawnsOf(): SpawnNode[] {
    const d: SpawnsResult | null = this.spawnsData;
    if (d === null) {
      return [];
    }
    const wn: string = this.workerName;
    for (const bw of d.byWorker) {
      if (bw.name === wn) {
        return bw.roots;
      }
    }
    return [];
  }

  @Builder
  detailTitleBar() {
    // 动态标题 = 目标 worker 名；字色平台自适应（根 tab 同款口径），左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(this.workerName)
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
            if (this.conn === null) {
              TeamNoConnView()
            } else {
              TeamWorkerDetail({
                workerName: this.workerName,
                group: this.selectedGroup(),
                info: this.workerOf(this.workerName),
                team: this.detailTeamOf(),
                l1: this.isL1(),
                spawns: this.spawnsOf(),
                preferCenter: false,
                conn: this.conn,
                onChanged: (): void => { void this.loadAll(true); }
              })
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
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
        // 背景与模糊交给平台（沉浸 blur）；标题 = 动态 worker 名（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），返回箭头由 HDS 托管
        stackBuilder: (): void => {
          this.detailTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
