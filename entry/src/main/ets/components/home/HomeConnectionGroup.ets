/*
 * 首页 · 连接管理分组（事件流状态 / 账号与服务器 / 鉴权三态 / 断开；自 components/HomePane.ets 行为保持拆出；
 * 原「配置与自检」行改推 'accounts' 页（自检已并入该页），原「运行自检」行移除）。
 *
 * 状态同步：liveState 为 @Prop（1s 显示钟 + 事件信号推导仍在页面壳，只在状态桶变化时写 @State）；
 * 鉴权三态文案与连接副题由页面壳派生后经 @Prop 传入（homeText.matrixTextOf/consoleTextOf/controllerTextOf）。
 * 断开/跳转回调上抛页面壳：openDetail('accounts'|'settings') 与 doDisconnect（clearConnection + 停止轮询）。
 * 事件流指示行沿用拆分前口径：小圆点 + 文本弱视觉权重；状态推导见页面壳 tickLive。
 */
import { IosGroup, IosRow } from '../IosList';
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { liveStateColorOf, liveStateTextOf } from '../../services/home/homeText';

@Component
export struct HomeConnectionGroup {
  aboutToAppear(): void {
  }

  @Prop liveState: number = 0;
  @Prop connSubtitle: string = '';
  @Prop matrixText: string = '';
  @Prop consoleText: string = '';
  @Prop controllerText: string = '';
  // 统一入口形态：登录只需 Matrix 账号密码（无旧 Console 会话 / Controller token 两行）
  @Prop unified: boolean = false;
  onOpenSettings: () => void = (): void => {};
  // 原「配置与自检」行改「账号与服务器」行（推 'accounts' 页；地址配置 + 自检在该页）
  onOpenAccounts: () => void = (): void => {};
  onDisconnect: () => void = (): void => {};

  // 事件流状态指示行（小圆点 + 文本，弱视觉权重；状态推导见页面壳 liveStateOf）
  @Builder
  liveStatusRow() {
    Column() {
      Row() {
        Circle()
          .width(8)
          .height(8)
          .fill(liveStateColorOf(this.liveState))
        Text(t($r('app.string.at_wf_event_stream')))
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 10 })
        Blank()
        Text(liveStateTextOf(this.liveState))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(liveStateColorOf(this.liveState))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 10, bottom: 10 })
      Divider()
        .color($r('app.color.line'))
        .strokeWidth(0.5)
    }
    .width('100%')
    .backgroundColor($r('app.color.card_surface'))
  }

  build() {
    IosGroup({ title: t($r('app.string.at_home_conn_title')) }) {
      this.liveStatusRow()
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_accounts_title')),
        subtitle: this.connSubtitle,
        tappable: true,
        onPress: (): void => {
          this.onOpenAccounts();
        }
      })
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_home_matrix')),
        trailing: this.matrixText,
        tappable: true,
        onPress: (): void => {
          this.onOpenSettings();
        }
      })
      if (!this.unified) {
        IosRow({
          showIcon: false,
          label: t($r('app.string.at_home_console')),
          trailing: this.consoleText
        })
        IosRow({
          showIcon: false,
          label: t($r('app.string.at_home_controller')),
          trailing: this.controllerText
        })
      }
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_home_disconnect')),
        destructive: true,
        onPress: (): void => {
          this.onDisconnect();
        }
      })
    }
  }
}
