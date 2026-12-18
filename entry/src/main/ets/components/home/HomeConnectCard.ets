/*
 * 首页 · 未连接卡（自 components/HomePane.ets 行为保持拆出）。
 *
 * 未配置：引导进设置页填写各服务地址与凭据（独立直连模型，不再经 QwenPaw 实例）；
 * 账号入口：退出当前账号后连接为空、账号列表仍保留 → 从这里再打开「账号与服务器」中心。
 * 两个动作均回调上抛：页面壳执行 openDetail('settings') / openDetail('accounts')
 *（账号入口推「账号与服务器」页——AccountCenterPage 为整页）。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { GlassCard } from '../GlassCard';

@Component
export struct HomeConnectCard {
  aboutToAppear(): void {
  }

  @Prop isDark: boolean = false;
  onOpenSettings: () => void = (): void => {};
  onOpenAccount: () => void = (): void => {};

  build() {
    GlassCard({ gapTop: 12 }) {
      Column() {
        Text(t($r('app.string.at_home_connect_title')))
          .fontSize(UiTokens.fsTitle)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
        Text(t($r('app.string.at_home_connect_hint')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 6 })
        // 去设置为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
        // （Button 直接挂沉浸材质不生效 → accent 底色 + stateEffect 按压态）
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.at_home_go_settings')))
            .fontColor(Color.White)
            .fontSize(UiTokens.fsBody)
        }
        .width('100%')
        .height(44)
        .margin({ top: 14 })
        .padding(0)
        .borderRadius(10)
        .backgroundColor(accentColor(this.isDark))
        .onClick((): void => {
          this.onOpenSettings();
        })
        // 账号入口：退出当前账号后连接为空，账号列表仍保留 → 从这里再打开
        // 「账号与服务器」中心切回（按钮文案 = at_accounts_title「账号与服务器」）。
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.at_accounts_title')))
            .fontColor(accentColor(this.isDark))
            .fontSize(UiTokens.fsBody)
        }
        .width('100%')
        .height(42)
        .margin({ top: 10 })
        .padding(0)
        .borderRadius(10)
        .backgroundColor($r('app.color.card_bg'))
        .onClick((): void => {
          this.onOpenAccount();
        })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }
}
