/*
 * CRD 管理（路由 crdmanage）—— CRD 域二级页（工作台插件 CrdSection 1:1）。
 *
 * 本域只保留创建入口：员工入职 / 创建团队 / 新建 Worker 三张入口卡 + 各自记录数；
 * 记录浏览在团队域（团队设置）与人员域（访问与权限），本页不列表、不搜索。
 * 三张入口卡 → 现有表单窗口级大弹窗（TeamHumanSheet / TeamFormSheet / TeamWorkerSheet），
 * 校验在表单内完成（TeamFormSheet.validateTeam / 模型并集校验）。
 * L1 门控与团队域同口径：controller token 就绪才拨管理面。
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
import { TeamAdmin } from '../services/AtTeam';
import { loadTeamData, TeamDataLoadResult } from '../services/team/teamData';
import { scopeAdmin, scopeIdentityOf } from '../services/team/teamScope';
import { ModelUnionState, loadModelUnion } from '../services/ModelUnion';
import { hostContext } from '../services/HostContext';
import { showToast } from '../components/PromptUtil';
import { ManageCrdPane } from '../components/manage/ManageCrdPane';
import { ManageDialogOps } from '../components/manage/ManageDialogs';

const POLL_MS: number = 30000;

@Builder
export function CrdManagePageBuilder(_name: string, param: Object) {
  CrdManagePage({ params: param })
}

@Component
export struct CrdManagePage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State pageW: number = 0;
  @State pageX: string = '0%';
  private stack: NavPathStack | null = null;

  @State conn: AtConnection | null = null;
  @State hasToken: boolean = false;
  @State admin: TeamAdmin | null = null;
  @State loading: boolean = true;
  @State structureFailCount: number = 0;
  @State adminFailCount: number = 0;
  @State modelUnion: ModelUnionState = new ModelUnionState();

  private dialogs: ManageDialogOps = new ManageDialogOps(
    (): UIContext => this.getUIContext(),
    (): AtConnection | null => this.conn,
    (): number => this.pageW,
    (): TeamAdmin | null => this.admin,
    (): ModelUnionState => this.modelUnion,
    (): NavPathStack | null => this.stack,
    // 管理面写权限：身份优先（未知身份 = 旧 hasToken，逐字节不变）
    (): boolean => scopeAdmin(this.hasToken, scopeIdentityOf(this.conn)),
    (): void => {
      void this.loadAll(true);
    },
    (msg: string): void => {
      this.toast(msg);
    }
  );

  private poller: AtPoller | null = null;
  private themeListener: ThemeListener | null = null;
  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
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

  private async loadAll(silent: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.loading = false;
      return true;
    }
    if (!silent) {
      this.loading = true;
    }
    const r: TeamDataLoadResult = await loadTeamData(
      c, !silent, this.structureFailCount, this.adminFailCount, null);
    this.loading = false;
    this.structureFailCount = r.structureFailCount;
    this.hasToken = r.hasToken;
    this.adminFailCount = r.adminFailCount;
    if (r.admin !== null) {
      this.admin = r.admin;
      this.loadModelUnionState();
    }
    return r.ok;
  }

  private loadModelUnionState(): void {
    const c: AtConnection | null = this.conn;
    const a: TeamAdmin | null = this.admin;
    if (c === null || a === null) {
      return;
    }
    const used: string[] = [];
    for (const w of a.workers) {
      const m: string = w.model.trim();
      if (m.length > 0) {
        used.push(m);
      }
    }
    void loadModelUnion(c, used).then((s: ModelUnionState): void => {
      this.modelUnion = s;
    });
  }

  private teamCount(): number {
    const a: TeamAdmin | null = this.admin;
    return a === null ? 0 : a.teams.length;
  }

  private humanCount(): number {
    const a: TeamAdmin | null = this.admin;
    return a === null ? 0 : a.humans.length;
  }

  private workerCount(): number {
    const a: TeamAdmin | null = this.admin;
    return a === null ? 0 : a.workers.length;
  }

  @Builder
  crdBody() {
    ManageCrdPane({
      hasConn: this.conn !== null,
      // L1 门（创建入口）：身份优先，未知身份 = 旧 hasToken
      hasToken: scopeAdmin(this.hasToken, scopeIdentityOf(this.conn)),
      adminOk: this.admin !== null,
      loading: this.loading,
      teamCount: this.teamCount(),
      humanCount: this.humanCount(),
      workerCount: this.workerCount(),
      onHuman: (): void => {
        this.dialogs.openHumanCreate();
      },
      onTeam: (): void => {
        this.dialogs.openTeamCreate();
      },
      onWorker: (): void => {
        this.dialogs.openWorkerCreate();
      }
    })
  }

  @Builder
  customTitleBar() {
    Row() {
      Text(t($r('app.string.at_crd_title')))
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(56)
    .padding({ left: 76, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    HdsNavDestination() {
      Column() {
        Column()
          .width('100%')
          .height(UiTokens.secondaryTopInset)
        Column() {
          this.crdBody()
        }
        .width(wideClampW(this.pageW))
        .layoutWeight(1)
        .padding({ top: 8 })
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Center)
      .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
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
        scrollEffectOpts: {
          enableScrollEffect: false,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        blurStrategy: BlurStrategy.ENABLE,
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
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
        stackBuilder: (): void => {
          this.customTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
