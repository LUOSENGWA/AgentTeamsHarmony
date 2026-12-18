/*
 * 设置页 · 通用分区（自 pages/SettingsPage.ets 原样移出）：
 *   - SettingsAccountSection：账号与服务器分区（当前 `账号 · 部署 host`，点开推「账号与服务器」页）；
 *   - SettingsConnSection：当前连接（副标题 / 断开行）；
 *   - SettingsPathsNote：「聊天页面」卡内/外网两条路径说明；
 *   - SettingsCredOverview + SettingsCredRow：凭据记忆状态总览（6 项；绿点=已保存 / 灰点=未保存）。
 *
 * 纯展示：状态经 @Prop 传入，动作经回调上抛；账号/连接摘要文案在 services/settings/settingsAccount，
 * 凭据开关派生在 services/settings/settingsForm.credFlagsOf（行为与拆分前逐条一致）。
 * 凭据行做成自定义组件（@Prop 动态字段）而非多参 @Builder 按值传状态——规避按值快照不刷新。
 *
 * 注：本文件各分区为 @Component（@Prop 状态同步单位）。保留 aboutToAppear 生命周期入口（当前无本地
 * 初始化）：仅 @Prop 的组件会被 codelinter avoid-overusing-custom-component-check 建议改 @Builder，
 * 而本仓 @Builder 多参/按值传参曾导致整页不刷新（决策：分区用自定义组件 + 单地址槽仍 AddrSlotView）。
 */
import { AtWorkbenchConfig } from '../../services/AtConfig';
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { credFlagsOf } from '../../services/settings/settingsForm';
import { IosGroup, IosRow } from '../IosList';

// 账号与服务器：显示当前 `账号 · 部署 host`，
// 点开推「账号与服务器」页（'accounts' 路由，AccountCenterPage 为整页：该页
// 内一键切换账号 / 添加账号）；切换后本页由 CONN_STORE_EVENT → reloadConn(true)
// 自动刷新账号与当前连接。
@Component
export struct SettingsAccountSection {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop summary: string = '';
  onOpenAccounts: () => void = (): void => {};

  build() {
    IosGroup({ title: t($r('app.string.at_accounts_title')) }) {
      IosRow({
        showIcon: false,
        label: this.summary,
        subtitle: t($r('app.string.at_accounts_settings_sub')),
        trailing: t($r('app.string.at_accounts_switch')),
        tappable: true,
        onPress: (): void => {
          this.onOpenAccounts();
        }
      })
    }
  }
}

// 当前连接（fresh 时副标题显「未配置」；断开行只在已有连接时给）
@Component
export struct SettingsConnSection {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop subtitle: string = '';
  @Prop connected: boolean = false;
  @Prop disconnecting: boolean = false;
  onDisconnect: () => void = (): void => {};

  build() {
    IosGroup({ title: t($r('app.string.at_settings_conn_title')) }) {
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_home_conn_title')),
        subtitle: this.subtitle
      })
      if (this.connected) {
        IosRow({
          showIcon: false,
          label: this.disconnecting
            ? t($r('app.string.at_settings_disconnecting'))
            : t($r('app.string.at_home_disconnect')),
          subtitle: this.disconnecting ? t($r('app.string.at_settings_disconnect_wait')) : '',
          destructive: true,
          onPress: (): void => {
            this.onDisconnect();
          }
        })
      }
    }
  }
}

// 「聊天页面」卡（插件 grid 首张通栏卡）：内/外网两条路径说明
@Component
export struct SettingsPathsNote {
  aboutToAppear(): void {
    // 纯展示组件：状态均经 @Prop 由页面壳同步，无本地初始化（保留生命周期入口供后续扩展）。
  }

  build() {
    Column() {
      Text(t($r('app.string.at_settings_paths_note')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .lineHeight(20)
        .width('100%')
        .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 12, bottom: 12 })
    }
    .width('100%')
    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
    .margin({ bottom: 16 })
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(UiTokens.cardRadius)
  }
}

// 单条凭据记忆状态行（旧 credItem @Builder 的同形自定义组件：@Prop 随父重渲染可靠同步）
@Component
export struct SettingsCredRow {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop label: string = '';
  @Prop on: boolean = false;

  build() {
    Row() {
      Circle()
        .width(7)
        .height(7)
        .fill(this.on ? $r('app.color.cred_dot_on') : $r('app.color.cred_dot_off'))
      Text(this.label)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 6 })
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }
}

// 凭据记忆状态总览（插件「访问地址」卡头部 6 项；绿点=已保存 / 灰点=未保存）
// 统一入口形态下只留 Matrix 登录 + SGLang 地址凭据（旧 Controller token / Higress Console
// 账号与地址凭据不需要——模型网关走 Controller 网关 API，登录只需 Matrix 账号密码）。
@Component
export struct SettingsCredOverview {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop cfg: AtWorkbenchConfig | null = null;
  @Prop tokenSource: string = '';
  @Prop unified: boolean = false;

  private credMatrixOn(): boolean {
    return credFlagsOf(this.cfg, this.tokenSource).matrixLogin;
  }

  private credCtrlTokenOn(): boolean {
    return credFlagsOf(this.cfg, this.tokenSource).ctrlToken;
  }

  private credCtrlAuthOn(): boolean {
    return credFlagsOf(this.cfg, this.tokenSource).ctrlAuth;
  }

  private credHigressAccountOn(): boolean {
    return credFlagsOf(this.cfg, this.tokenSource).higressAccount;
  }

  private credHigressAuthOn(): boolean {
    return credFlagsOf(this.cfg, this.tokenSource).higressAuth;
  }

  private credSglangAuthOn(): boolean {
    return credFlagsOf(this.cfg, this.tokenSource).sglangAuth;
  }

  build() {
    Column({ space: 6 }) {
      SettingsCredRow({
        label: t($r('app.string.at_settings_cred_matrix_login')),
        on: this.credMatrixOn()
      })
      if (!this.unified) {
        SettingsCredRow({
          label: t($r('app.string.at_settings_cred_ctrl_token')),
          on: this.credCtrlTokenOn()
        })
        SettingsCredRow({
          label: t($r('app.string.at_settings_cred_ctrl_auth')),
          on: this.credCtrlAuthOn()
        })
        SettingsCredRow({
          label: t($r('app.string.at_settings_cred_higress_account')),
          on: this.credHigressAccountOn()
        })
        SettingsCredRow({
          label: t($r('app.string.at_settings_cred_higress_auth')),
          on: this.credHigressAuthOn()
        })
      }
      SettingsCredRow({
        label: t($r('app.string.at_settings_cred_sglang_auth')),
        on: this.credSglangAuthOn()
      })
    }
    .width('100%')
    .padding(8)
    .backgroundColor($r('app.color.neutral_faint_bg'))
    .borderRadius(UiTokens.chipRadius)
    .margin({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, bottom: 16 })
  }
}

// 关于：开源许可页入口（内容 = THIRD_PARTY_NOTICES.md 清单 + third_party/licenses 许可全文，
// 由 scripts/gen-licenses.mjs 生成 rawfile/legal/licenses.{zh,en}.txt，页面 pages/LicensesPage.ets）。
@Component
export struct SettingsLegalSection {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：与同文件其它分区一致（@Prop 状态同步单位）
  }

  onOpenLicenses: () => void = (): void => {};

  build() {
    IosGroup({ title: t($r('app.string.at_settings_about_title')) }) {
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_licenses_title')),
        subtitle: t($r('app.string.at_licenses_sub')),
        tappable: true,
        onPress: (): void => {
          this.onOpenLicenses();
        }
      })
    }
  }
}
