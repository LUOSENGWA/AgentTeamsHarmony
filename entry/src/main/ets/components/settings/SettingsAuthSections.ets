/*
 * 设置页 · 认证与登录分区（自 pages/SettingsPage.ets 原样移出）：
 *   - SettingsLoginSection：Matrix 登录（账号/密码 + 当前身份 + 登录结果行 + 登录按钮）；
 *   - SettingsTokenSection：Controller 管理员 token（说明 + 密码框 + 验证按钮 + 结果/错误行）；
 *   - SettingsAdminSection：Higress 管理员验证（账号/密码 + 验证按钮 + 结果/错误行 + alias 自检绿/橙盒）。
 *
 * 状态归属：输入值 / busy / 验证结果仍由设置页壳持有（doLogin / doVerifyToken / doVerifyAdmin
 * 与 reloadConn 回填共用）；本文件 @Prop 收原始值 + 回调上抛（onUser/onPass/onToken 同时负责
 * 页面 markDirty；onLogin/onVerify 调页面 do*，重入闸仍在页面 do* 内）。文案/颜色与拆分前一致。
 *
 * 注：本文件各分区为 @Component（@Prop 状态同步单位）。保留 aboutToAppear 生命周期入口（当前无本地
 * 初始化）：仅 @Prop 的组件会被 codelinter avoid-overusing-custom-component-check 建议改 @Builder，
 * 而本仓 @Builder 多参/按值传参曾导致整页不刷新（决策：分区用自定义组件 + 单地址槽仍 AddrSlotView）。
 */
import { t, tf } from '../../services/I18n';
import { AtVerifyResult } from '../../services/AtConfig';
import { UiTokens } from '../../theme/UiTokens';
import { IosGroup } from '../IosList';
import { LongActionButton } from './LongActionButton';
import { aliasListSuffix } from '../../services/settings/settingsText';

// Matrix 登录
@Component
export struct SettingsLoginSection {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop loginUser: string = '';
  @Prop loginPass: string = '';
  @Prop loggedInUser: string = '';
  @Prop loginMsg: string = '';
  @Prop loginMsgErr: boolean = false;
  @Prop loginBusy: boolean = false;
  @Prop saving: boolean = false;
  @Prop isDark: boolean = false;
  onUser: (v: string) => void = (v: string): void => {};
  onPass: (v: string) => void = (v: string): void => {};
  onLogin: () => void = (): void => {};

  build() {
    // 卡片（输入/状态）+ 长条按钮外置：按钮与卡片同宽（不再卡内缩进 2×cardPad）
    Column() {
      IosGroup({ title: t($r('app.string.at_settings_login_title')), marginBottom: 0 }) {
      Column() {
        TextInput({ placeholder: t($r('app.string.at_settings_login_user_ph')), text: this.loginUser })
          .onChange((v: string): void => {
            this.onUser(v);
          })
          .enabled(!this.saving && !this.loginBusy)
          .width('100%')
          .height(40)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.input_text'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(8)
          .padding({ left: 12, right: 12 })
          .margin({ top: 6 })
        TextInput({ placeholder: t($r('app.string.at_settings_login_pass_ph')), text: this.loginPass })
          .type(InputType.Password)
          .onChange((v: string): void => {
            this.onPass(v);
          })
          .enabled(!this.saving && !this.loginBusy)
          .width('100%')
          .height(40)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.input_text'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(8)
          .padding({ left: 12, right: 12 })
          .margin({ top: 6 })
        if (this.loggedInUser.length > 0) {
          Text(tf($r('app.string.at_settings_login_loggedin'), this.loggedInUser))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 8 })
        }
        if (this.loginMsg.length > 0) {
          Text(this.loginMsg)
            .fontSize(UiTokens.fsCaption)
            .fontColor(this.loginMsgErr ? $r('app.color.status_error') : $r('app.color.status_success'))
            .margin({ top: 8 })
        }
      }
      .width('100%')
      .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, bottom: 10 })
      }
      LongActionButton({
        label: t($r('app.string.at_settings_login_btn')),
        busyLabel: t($r('app.string.at_settings_verify_running')),
        busy: this.loginBusy,
        isDark: this.isDark,
        onTap: (): void => {
          this.onLogin();
        }
      })
    }
    .width('100%')
  }
}

// Controller 管理员 token
@Component
export struct SettingsTokenSection {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop ctrlToken: string = '';
  @Prop saving: boolean = false;
  @Prop tokenSource: string = '';
  @Prop verifyingToken: boolean = false;
  @Prop tokenVerifyRes: AtVerifyResult | null = null;
  @Prop tokenVerifyErr: string = '';
  @Prop isDark: boolean = false;
  onToken: (v: string) => void = (v: string): void => {};
  onVerify: () => void = (): void => {};

  build() {
    Column() {
      IosGroup({ title: t($r('app.string.at_settings_token_title')), marginBottom: 0 }) {
      Column() {
        Text(t($r('app.string.at_settings_token_hint')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
        TextInput({ placeholder: t($r('app.string.at_settings_ctrl_token_ph')), text: this.ctrlToken })
          .type(InputType.Password)
          .onChange((v: string): void => {
            this.onToken(v);
          })
          .enabled(!this.saving && !this.verifyingToken)
          .width('100%')
          .height(40)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.input_text'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(8)
          .padding({ left: 12, right: 12 })
          .margin({ top: 6 })
        if (this.tokenSource === 'invalid') {
          Text(t($r('app.string.at_settings_token_invalid_note')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .margin({ top: 8 })
            .wordBreak(WordBreak.BREAK_ALL)
        }
        // 验证中：显式加载指示（按钮变色之外的第二信号）
        if (this.verifyingToken) {
          Row({ space: 8 }) {
            LoadingProgress().width(16).height(16).color($r('app.color.text_secondary'))
            Text(t($r('app.string.at_settings_verify_loading_token')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')
          .margin({ top: 8 })
        }
        // 验证结果（本组专属）
        if (this.tokenVerifyErr.length > 0) {
          Text(this.tokenVerifyErr)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .margin({ top: 8 })
            .wordBreak(WordBreak.BREAK_ALL)
        }
        if (this.tokenVerifyRes !== null && this.tokenVerifyRes.ok) {
          Column({ space: 4 }) {
            Text(t($r('app.string.at_settings_verify_ok_token')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.status_success'))
            if (this.tokenVerifyRes.message.length > 0) {
              Text(this.tokenVerifyRes.message)
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
                .wordBreak(WordBreak.BREAK_ALL)
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .margin({ top: 8 })
        }
      }
      .width('100%')
      .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, bottom: 10 })
      }
      LongActionButton({
        label: t($r('app.string.at_settings_verify_token_btn')),
        busyLabel: t($r('app.string.at_settings_verify_running')),
        busy: this.verifyingToken,
        isDark: this.isDark,
        onTap: (): void => {
          this.onVerify();
        }
      })
    }
    .width('100%')
  }
}

// Higress 管理员验证
@Component
export struct SettingsAdminSection {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop adminUser: string = '';
  @Prop adminPass: string = '';
  @Prop adminPassStored: boolean = false;
  @Prop saving: boolean = false;
  @Prop verifyingAdmin: boolean = false;
  @Prop adminVerifyRes: AtVerifyResult | null = null;
  @Prop adminVerifyErr: string = '';
  @Prop isDark: boolean = false;
  onUser: (v: string) => void = (v: string): void => {};
  onPass: (v: string) => void = (v: string): void => {};
  onVerify: () => void = (): void => {};

  build() {
    Column() {
      IosGroup({ title: t($r('app.string.at_settings_admin_title')), marginBottom: 0 }) {
      Column() {
        Text(t($r('app.string.at_settings_admin_hint')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
        TextInput({ placeholder: t($r('app.string.at_settings_admin_user_ph')), text: this.adminUser })
          .onChange((v: string): void => {
            this.onUser(v);
          })
          .enabled(!this.saving)
          .width('100%')
          .height(40)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.input_text'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(8)
          .padding({ left: 12, right: 12 })
          .margin({ top: 6 })
        TextInput({
          placeholder: this.adminPassStored
            ? t($r('app.string.at_settings_admin_pass_stored_ph'))
            : t($r('app.string.at_settings_admin_pass_ph')),
          text: this.adminPass
        })
          .type(InputType.Password)
          .onChange((v: string): void => {
            this.onPass(v);
          })
          .enabled(!this.saving)
          .width('100%')
          .height(40)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.input_text'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(8)
          .padding({ left: 12, right: 12 })
          .margin({ top: 6 })
        // 验证中：显式加载指示
        if (this.verifyingAdmin) {
          Row({ space: 8 }) {
            LoadingProgress().width(16).height(16).color($r('app.color.text_secondary'))
            Text(t($r('app.string.at_settings_verify_loading_admin')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')
          .margin({ top: 8 })
        }
        // 验证结果（本组专属）
        if (this.adminVerifyErr.length > 0) {
          Text(this.adminVerifyErr)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .margin({ top: 8 })
            .wordBreak(WordBreak.BREAK_ALL)
        }
        if (this.adminVerifyRes !== null && this.adminVerifyRes.ok) {
          Column({ space: 4 }) {
            Text(t($r('app.string.at_settings_verify_ok_password')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.status_success'))
            if (this.adminVerifyRes.note.length > 0) {
              Text(this.adminVerifyRes.note)
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
                .wordBreak(WordBreak.BREAK_ALL)
            }
            // Higress alias 自检（插件：绿=有可解析 alias / 橙=0 个可解析；alias 列表灰尾）
            Column({ space: 4 }) {
              if (this.adminVerifyRes.gatewayAliases.length > 0) {
                Text(tf($r('app.string.at_settings_alias_ok'),
                  this.adminVerifyRes.gatewayRoutes.length, this.adminVerifyRes.gatewayAliases.length))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor($r('app.color.tag_green_text'))
                  .wordBreak(WordBreak.BREAK_ALL)
                Text(aliasListSuffix(this.adminVerifyRes.gatewayAliases))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor($r('app.color.text_tertiary'))
                  .wordBreak(WordBreak.BREAK_ALL)
              } else {
                Text(tf($r('app.string.at_settings_alias_zero'),
                  this.adminVerifyRes.gatewayRoutes.length))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor($r('app.color.tag_orange_text'))
                  .wordBreak(WordBreak.BREAK_ALL)
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .backgroundColor(this.adminVerifyRes.gatewayAliases.length > 0
              ? $r('app.color.ok_soft_bg') : $r('app.color.warn_soft_bg'))
            .borderRadius(UiTokens.chipRadius)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .margin({ top: 8 })
        }
      }
      .width('100%')
      .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, bottom: 10 })
      }
      LongActionButton({
        label: t($r('app.string.at_settings_verify_admin_btn')),
        busyLabel: t($r('app.string.at_settings_verify_running')),
        busy: this.verifyingAdmin,
        isDark: this.isDark,
        onTap: (): void => {
          this.onVerify();
        }
      })
    }
    .width('100%')
  }
}
