/*
 * 工作台（底部页签 4）—— 模块 hub（对齐 Web WorkbenchPage 侧边栏的模块格）
 *
 * 模块行全部已上线：团队产物（Artifacts）/ 个人文件（HumanFilesPage）/ 团队管理（TeamPage）/
 *   技能中心（SkillsPage）/ 知识库（KnowledgePage）/ 运维（OpsPage）/ 模型网关（ModelsPage）/
 *   审计（AuditPage）。
 * 行式 = 首页快捷入口同款（GlassCard 玻璃卡 + 图标 + 标题 + 描述 + 箭头）。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW } from '../theme/Breakpoints';
import { t } from '../services/I18n';
import { pushRoute, swapLayerRoute } from '../services/NavPush';
import { rememberPage } from '../services/LastPage';
import { StackOnlyParam } from '../services/AppEvents';
import { GlassCard } from './GlassCard';

@Component
export struct WorkbenchPane {
  stack: NavPathStack = new NavPathStack();
  // 滚动器由 Index 传入：标题栏滚动联动（bindToScrollable）绑定同一个 Scroller，
  // 与 QwenPaw 智能体页同款（List 接管滚动，页签外层不再套 Scroll）
  scroller: Scroller = new Scroller();
  // 分栏（平板/PC 横屏平台 Split）：右栏 = 单一详情窗口，hub 换模块走 swapLayerRoute
  inSplit: boolean = false;
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 大屏（平板/PC）内容列限宽居中（Breakpoints 缩进布局）
  @State pageW: number = 0;
  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
  };
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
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

  private openPage(name: string): void {
    const p: StackOnlyParam = { stack: this.stack };
    // 分栏下切走页签再切回来要能放回这个模块页（services/LastPage）
    rememberPage(3, name, name);
    if (this.inSplit) {
      // 模块页是独立路由名 → 按名换窗删不掉彼此，用「同层家族」换窗（见 NavPush.swapLayerRoute）
      swapLayerRoute(this.stack, name, p);
      return;
    }
    pushRoute(this.stack, name, p);
  }

  // 模块行：主题色图标 + 标题 + 描述 + 箭头，整卡点按开模块页
  @Builder
  hubRow(icon: Resource, title: string, desc: string, onTap: () => void) {
    GlassCard({ gapTop: 12, gapBottom: 0, padV: 12, onTap: onTap }) {
      Row() {
        Image(icon)
          .width(24)
          .height(24)
          .fillColor(accentColor(this.isDark))
        Column() {
          Text(title)
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
          if (desc.length > 0) {
            Text(desc)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .margin({ top: 2 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 10 })
        Image($r('app.media.chevron_right'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
  }

  build() {
    // 滚动与占位走平台标准 List>ListItem（QwenPaw 智能体页同款，既定口径）：
    // 首项空占位用实盒高度而非 padding —— 内容可滚到标题栏之下，沉浸与渐变模糊生效前提；
    // 此前 Scroll 内裸 Column 占位测量被压缩（130vp 只交付 86vp），标题栏压住首卡，
    // 改用 List 后占位实盒按声明高度布局
    Stack({ alignContent: Alignment.Top }) {
    List({ scroller: this.scroller }) {
      ListItem() {
        Column().width('100%').height(UiTokens.topInset)
      }
      ListItem() {
        Column() {
          this.hubRow($r('app.media.boxes'), t($r('app.string.at_hub_artifacts')),
            t($r('app.string.at_hub_artifacts_desc')), (): void => {
              this.openPage('artifacts');
            })
          this.hubRow($r('app.media.folder'), t($r('app.string.at_hub_files')),
            t($r('app.string.at_hub_files_desc')), (): void => {
              this.openPage('humanfiles');
            })
          this.hubRow($r('app.media.book_open'), t($r('app.string.at_hub_knowledge')),
            t($r('app.string.at_hub_knowledge_desc')), (): void => {
              this.openPage('knowledge');
            })
          this.hubRow($r('app.media.users_round'), t($r('app.string.at_hub_team')),
            t($r('app.string.at_hub_team_desc')), (): void => {
              // 团队管理 = 团队域二级页（列表 + 详情；详情页仍从行内进入）
              this.openPage('teamlist');
            })
          this.hubRow($r('app.media.file_text'), t($r('app.string.at_hub_crd')),
            t($r('app.string.at_hub_crd_desc')), (): void => {
              this.openPage('crdmanage');
            })
          this.hubRow($r('app.media.users'), t($r('app.string.at_hub_member')),
            t($r('app.string.at_hub_member_desc')), (): void => {
              this.openPage('teammember');
            })
          this.hubRow($r('app.media.wrench'), t($r('app.string.at_hub_ops')),
            t($r('app.string.at_hub_ops_desc')), (): void => {
              this.openPage('ops');
            })
          this.hubRow($r('app.media.sparkles'), t($r('app.string.at_hub_skills')),
            t($r('app.string.at_hub_skills_desc')), (): void => {
              this.openPage('skills');
            })
          this.hubRow($r('app.media.gauge'), t($r('app.string.at_hub_models')),
            t($r('app.string.at_hub_models_desc')), (): void => {
              this.openPage('models');
            })
          this.hubRow($r('app.media.history'), t($r('app.string.at_hub_audit')),
            t($r('app.string.at_hub_audit_desc')), (): void => {
              this.openPage('audit');
            })
          this.hubRow($r('app.media.activity'), t($r('app.string.at_hub_traces')),
            t($r('app.string.at_hub_traces_desc')), (): void => {
              this.openPage('traces');
            })
          this.hubRow($r('app.media.gear'), t($r('app.string.at_hub_settings')),
            t($r('app.string.at_hub_settings_desc')), (): void => {
              this.openPage('settings');
            })
        }
        .width(wideClampW(this.pageW))
        .alignItems(HorizontalAlign.Start)
      }
      ListItem() {
        Column().width('100%').height(UiTokens.tabPaneBottomInset)
      }
    }
    .width('100%')
    .height('100%')
    .alignListItem(ListItemAlign.Center)
    // 静态模块格无数据源，不加 Refresh；Spring 仅顶边（App B 口径：底边回弹全工程移除；alwaysEnabled），
    // 尾占位（tabPaneBottomInset）防末行被悬浮 tab 栏遮挡
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
    .scrollBar(BarState.Off)
    .onAreaChange(this.onPageArea)
    }
    .width('100%')
    .height('100%')
  }
}
