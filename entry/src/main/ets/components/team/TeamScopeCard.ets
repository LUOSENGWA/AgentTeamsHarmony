/*
 * 我的权限卡（拆分自 TeamPage scopeCard/scopeBody/scopeRow）：
 * 账号 L1/L2 级别芯片 + 可见团队 / 可见 Worker 两行（文本由页面算好传入）。
 * 产品仅 L1/L2：历史 L3 已下线并归一为 L2，
 * 权限卡不再有 L3 专用档（原 isL3 分支已删）。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { chipTag } from './TeamHelpers';
import { hostContext } from '../../services/HostContext';

@Component
export struct TeamScopeCard {
  // L1 账号（页面 isL1() 口径：/me 身份优先，身份未知回旧 token 启发式）
  @Prop isL1: boolean = false;
  // 可见团队文本（空 = 渲染「全部」占位）
  @Prop teamsText: string = '';
  // 可见 Worker 文本（空 = 渲染「全部」占位）
  @Prop workersText: string = '';
  // Worker 行可见门（hasToken && admin !== null；L2 无管理面不显）
  @Prop showWorkers: boolean = false;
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
    Column() {
      Row() {
        Image($r('app.media.users_round'))
          .width(13)
          .height(13)
          .fillColor(accentColor(this.isDark))
        Text(t($r('app.string.at_team_scope_title')))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 5 })
      }
      .width('100%')
      this.scopeBody()
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: 10 })
  }

  @Builder
  scopeBody() {
    Column() {
      Row() {
        Text(t($r('app.string.at_team_scope_account')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
        Blank()
        if (this.isL1) {
          chipTag(t($r('app.string.at_team_scope_l1')), $r('app.color.success_bg'),
            $r('app.color.status_success'))
        } else {
          // 非 L1 一律 L2（后端历史 3 已由 scopeLevelOf 归一为 L2；L3 已下线不单独成档）。
          chipTag(t($r('app.string.at_team_scope_l2')), $r('app.color.warning_bg'),
            $r('app.color.status_warning'))
        }
      }
      .width('100%')
      .margin({ top: 8 })
      this.scopeRow()
    }
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  scopeRow() {
    Column() {
      Row() {
        Text(t($r('app.string.at_team_scope_teams')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .width(120)
        this.scopeTeamsText()
      }
      .width('100%')
      .margin({ top: 6 })
      if (this.showWorkers) {
        Row() {
          Text(t($r('app.string.at_team_scope_workers')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .width(120)
          this.scopeWorkersText()
        }
        .width('100%')
        .margin({ top: 6 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  scopeTeamsText() {
    if (this.teamsText.length > 0) {
      Text(this.teamsText)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    } else {
      Text(t($r('app.string.at_team_scope_all')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_tertiary'))
        .layoutWeight(1)
    }
  }

  @Builder
  scopeWorkersText() {
    if (this.workersText.length > 0) {
      Text(this.workersText)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    } else {
      Text(t($r('app.string.at_team_scope_all')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_tertiary'))
        .layoutWeight(1)
    }
  }
}
