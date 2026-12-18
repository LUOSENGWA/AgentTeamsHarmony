/*
 * 团队管理入口卡（拆自 TeamPage entryCard）：图标 + 标题 + 副标题 + 右箭头。
 * 副标题文本由页面算好传入（三态：加载中「—」/ 失败文案 / 「N 团队 · M 就绪」等）。
 *
 * teamcounts-128 口径：必须在页面 build() 体内直接实例化，勿再套无参 @Builder 包一层——
 * @Builder 有独立观测域，经私有方法（teamlistSub/memberSub）间接读 @State 不注册依赖，
 * 旧 cardsSection 包层导致按值传入的 sub 冻结在首屏值（数据到达后永不再求值）。
 * @Prop sub + 父 build() 重执行时重求值，与 TeamScopeCard/TeamHeaderBar 同一已验证模式。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { hostContext } from '../../services/HostContext';

@Component
export struct EntryCard {
  icon: Resource = $r('app.media.chevron_right');
  title: string = '';
  // 副标题（页面每次 build 重算传入；@Prop 使子组件随父更新重渲）
  @Prop sub: string = '';
  onTap: () => void = (): void => {};
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx);
    this.themeListener = (snap: ThemeSnapshot): void => {
      void snap;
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

  build() {
    Row() {
      Image(this.icon)
        .width(18)
        .height(18)
        .fillColor(accentColor(this.isDark))
      Column() {
        Text(this.title)
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.sub)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 2 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 12 })
      Image($r('app.media.chevron_right'))
        .width(14)
        .height(14)
        .fillColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 16, right: 16, top: 16, bottom: 16 })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    // 上边距而非下边距：保证与上一张卡（含 fallback 横幅/权限卡）间距恒为 cardVGap
    .margin({ top: UiTokens.cardVGap })
    .onClick((): void => { this.onTap(); })
  }
}
