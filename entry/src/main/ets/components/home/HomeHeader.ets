/*
 * 首页 · 页头（副题 + 身份行/账号与服务器切换入口；自 components/HomePane.ets 行为保持拆出）。
 *
 * 状态同步：身份行文案由页面壳派生后经 @Prop 传入（身份行变化 → 页面重渲 → @Prop 同步）；
 * 「切换」胶囊与整行点按统一回调上抛到页面 openAccountCenter（窗口级对话框栅栏仍留页面壳）。
 * 保留 aboutToAppear：纯 @Prop 组件会被 codelinter avoid-overusing 建议改 @Builder，
 * 而跨组件按值传 @Builder 参数曾导致刷新事故（决策：@Component + @Prop 作状态同步单位）。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';

@Component
export struct HomeHeader {
  aboutToAppear(): void {
  }

  @Prop identityText: string = '';
  @Prop isDark: boolean = false;
  onOpenAccount: () => void = (): void => {};

  build() {
    Column() {
      Text(t($r('app.string.at_home_subtitle')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 2 })
      if (this.identityText.length > 0) {
        // 身份行 = 账号中心入口（微信/QQ 式保存账号 + 一键切换）：可点 + 箭头 + 44vp 触控区。
        // 右侧显式「切换」胶囊——不只靠可点箭头暗示。
        Row() {
          Image($r('app.media.user'))
            .width(14)
            .height(14)
            .fillColor($r('app.color.text_secondary'))
          Text(this.identityText)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 6 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(t($r('app.string.at_accounts_switch')))
            .fontSize(UiTokens.fsChip)
            .fontWeight(FontWeight.Medium)
            .fontColor(accentColor(this.isDark))
            .backgroundColor($r('app.color.accent_soft_bg'))
            .borderRadius(UiTokens.chipRadius)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .margin({ left: 6 })
          Image($r('app.media.chevron_right'))
            .width(14)
            .height(14)
            .fillColor($r('app.color.text_tertiary'))
            .margin({ left: 2 })
        }
        .width('100%')
        .constraintSize({ minHeight: 36 })
        .margin({ top: 6 })
        .padding({ left: 10, right: 8, top: 6, bottom: 6 })
        .borderRadius(18)
        .backgroundColor($r('app.color.card_surface'))
        .onClick((): void => {
          this.onOpenAccount();
        })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: UiTokens.pageHMargin + 4, right: UiTokens.pageHMargin + 4, top: 4 })
  }
}
