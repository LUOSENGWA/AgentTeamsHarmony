/*
 * 开源许可页（路由 licenses）：设置页「关于 → 开源许可」入口。
 *
 * 内容 = 仓库 THIRD_PARTY_NOTICES.md 的组件清单 + third_party/licenses/ 与 vendor 许可全文，
 * 由 scripts/gen-licenses.mjs 生成 rawfile/legal/licenses.{zh,en}.txt（随仓提交；改许可时重跑脚本）。
 * 语言：按系统语言（zh* → 中文版，其余 → 英文版）；文本只读、可复制（CopyOptions.LocalDevice）。
 * 页面形态与人员域二级页同族：HdsNavDestination + 主题标题栏（components/PageTitleBar）+ 返回/转场壳。
 */
import { HdsNavDestination } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { i18n } from '@kit.LocalizationKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { pageTitleBar } from '../components/PageTitleBar';
import { hostContext } from '../services/HostContext';
import { t } from '../services/I18n';

const LICENSES_ZH: string = 'legal/licenses.zh.txt';
const LICENSES_EN: string = 'legal/licenses.en.txt';

@Builder
export function LicensesPageBuilder(_name: string, param: Object) {
  LicensesPage({ params: param })
}

@Component
export struct LicensesPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State pageX: string = '0%';
  @State pageW: number = 0;
  @State body: string = '';
  @State loadFailed: boolean = false;
  private stack: NavPathStack | null = null;
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
  };

  private ctx(): common.UIAbilityContext {
    return hostContext(this.getUIContext()) as common.UIAbilityContext;
  }

  // 读 rawfile 许可文本：按系统语言选 zh / en；读失败显示错误占位（不空白）
  private loadLicenses(): void {
    try {
      const lang: string = i18n.System.getSystemLanguage().toLowerCase();
      const file: string = lang.startsWith('zh') ? LICENSES_ZH : LICENSES_EN;
      const bytes: Uint8Array = this.ctx().resourceManager.getRawFileContentSync(file);
      this.body = util.TextDecoder.create('utf-8').decodeToString(bytes);
      this.loadFailed = this.body.length === 0;
    } catch (e) {
      this.body = '';
      this.loadFailed = true;
    }
  }

  aboutToAppear(): void {
    const rec: Record<string, Object> = this.params as Record<string, Object>;
    const st: Object | undefined = rec['stack'];
    this.stack = (st === undefined || st === null) ? null : st as NavPathStack;
    const ctx: common.UIAbilityContext = this.ctx();
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx).then((): void => {
      this.theme = ThemeManager.get().snapshot();
    });
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.theme = snap;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    this.loadLicenses();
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
      Text(t($r('app.string.at_licenses_title')))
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
        if (this.loadFailed) {
          Column() {
            Column()
              .width('100%')
              .height(UiTokens.secondaryTopInset)
            Text(t($r('app.string.at_licenses_load_fail')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .textAlign(TextAlign.Center)
          }
          .width(wideClampW(this.pageW))
          .height('100%')
          .padding({
            left: UiTokens.pageHMargin,
            right: UiTokens.pageHMargin,
            bottom: UiTokens.secondaryEndInset
          })
          .backgroundColor($r('app.color.page_bg'))
        } else {
          Scroll() {
            Column() {
              // 沉浸：首项占位 = 标题栏下缘 + 呼吸边距（内容可滚到标题栏下被实时磨砂）
              Column()
                .width('100%')
                .height(UiTokens.secondaryTopInset)
              Text(this.body)
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
                .lineHeight(19)
                .textAlign(TextAlign.Start)
                .width('100%')
                .copyOption(CopyOptions.LocalDevice)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ top: 0, bottom: UiTokens.secondaryEndInset })
          }
          .width(wideClampW(this.pageW))
          .height('100%')
          .scrollBar(BarState.Auto)
          .align(Alignment.Top)
          .backgroundColor($r('app.color.page_bg'))
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.page_bg'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .onAreaChange(this.onPageArea)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_bg'))
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .customTransition((op: NavigationOperation, isEnter: boolean)
      : Array<NavDestinationTransition> | undefined => slideCoverTransition(op, isEnter,
        (v: string): void => { this.pageX = v; }))
    .translate({ x: this.pageX })
    .onBackPressed((): boolean => popSelfOnBack(this.stack))
    .titleBar(pageTitleBar(this.isDark ? this.theme.accentDark : this.theme.accent,
      (): void => { this.customTitleBar() }))
  }
}
