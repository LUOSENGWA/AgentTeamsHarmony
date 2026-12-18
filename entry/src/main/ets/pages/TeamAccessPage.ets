/*
 * 团队访问配置（路由 teamaccess）—— 1:1 对齐插件 PeopleSection 团队访问区块。
 *
 * 插件口径（frontend/src/manage/PeopleSection.tsx + crdmanage/HumanAccessModal.tsx）：
 * 旧「人员 × 团队」访问矩阵（useAccessMatrix）已在插件退役，对应区块现为
 * per-person 流：PeopleList（搜索 / MXID、可访问团队数）→ PeopleDetail 头卡 +
 * 「访问与权限」入口卡 → HumanAccessModal（per-person 可访问团队 chips 勾选 +
 * 保存；404/405 端点不支持回落生成命令）。
 *
 * 页面形态（与 TeamMemberListPage 同族同配方；共享件 =
 * components/manage/PeoplePageCore.ets，本文件只保留路由壳：params / 系统标题栏 /
 * 主题 / 返回与转场）：
 *   L1 = ManagePeoplePane（PeopleList 1:1）；
 *   2 栏（manageCols>=2）右列 = ManageHumanDetail（头卡 + 访问与权限 / 模型授权入口卡，
 *     showQuota/showDelete = false——配额与删除归人员列表页所有）；
 *   1 栏行 tap 直开「访问与权限」大弹窗（ManageHumanAccessDialog，已 1:1）；
 *   「模型授权」入口卡开 ManageModelAccessDialog（保留本页 per-person 模型授权能力）。
 * 脏态 / 保存 / 命令降级 / 二次确认全部在弹窗内（插件弹窗同款），页面无保存栏。
 *
 * 数据与加载机 = teamData.loadTeamData（admin.humans，与插件 data.admin 同口径）+
 * 共享核心（PeoplePageCore）内的六态状态机 / 慢加载 / 自动重试 / 旧数据横幅 / 30s 轮询。
 * 本页差异（相对 TeamMemberListPage；memberMode=false）：loadTeamData + structure 探针、
 *   右栏 showQuota/showDelete=false、2 栏行 tap 仅选中、不接 L1 配额回传、无快照。
 */
import { HdsNavDestination } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { t } from '../services/I18n';
import { PeoplePageCore, peoplePageTitleBar } from '../components/manage/PeoplePageCore';
import { hostContext } from '../services/HostContext';

@Builder
export function TeamAccessPageBuilder(_name: string, param: Object) {
  TeamAccessPage({ params: param })
}

@Component
export struct TeamAccessPage {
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
      Text(t($r('app.string.at_access_title')))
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
      // memberMode=false = 团队访问配置页（loadTeamData + structure 探针 + 访问/模型授权详情）
      PeoplePageCore({
        isDark: this.isDark,
        stack: this.stack,
        memberMode: false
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
