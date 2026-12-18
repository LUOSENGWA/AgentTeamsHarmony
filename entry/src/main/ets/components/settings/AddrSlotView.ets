/*
 * 设置页 · 单地址槽编辑视图（AddrSlotView；自 pages/SettingsPage.ets 原样移出）。
 *
 * 地址/凭据输入的自定义组件（内网/外网各一个实例）：@Prop 接收父组件状态（url/authType/
 * user/secret/stored/err/busy），事件经回调上抛（onUrl/onUser/onSecret/onTypePick）。
 * 取值/校验/保存语义仍由设置页壳与 services/settings 承载，本文件只负责渲染与交互。
 *
 * 注：本文件各分区为 @Component（@Prop 状态同步单位）。保留 aboutToAppear 生命周期入口（当前无本地
 * 初始化）：仅 @Prop 的组件会被 codelinter avoid-overusing-custom-component-check 建议改 @Builder，
 * 而本仓 @Builder 多参/按值传参曾导致整页不刷新（决策：分区用自定义组件 + 单地址槽仍 AddrSlotView）。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { menuOptions } from '../../theme/MenuMaterial';

// 单地址槽编辑视图（内网/外网各一个）。做成自定义组件而非 @Builder：
// 多参数 @Builder 为按值快照语义（官方文档：「参数两个或两个以上且未按回调传递，
// 不会触发动态渲染 UI」）——本表单常驻打开且被外部配置事件持续回写，快照语义下
// 输入框显示与数据失步、焦点组件被重建后漂移。自定义组件是框架状态同步单位：
// @Prop 随父组件每次重渲染可靠同步，实例身份稳定，聚焦中的输入框不会被重建。
@Component
export struct AddrSlotView {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop si: number = 0; // 0=内网 1=外网
  // 标签/宽度/占位可覆盖（统一入口内/外网入口与添加账号表单复用本组件；
  // 空 = 默认 内网/外网 + 地址占位）
  @Prop label: string = '';
  @Prop labelWidth: number = 36;
  @Prop placeholder: string = '';
  @Prop url: string = '';
  @Prop authType: string = 'none';
  @Prop user: string = '';
  @Prop secret: string = '';
  @Prop stored: boolean = false;
  // 校验失败原因（空 = 不渲染）；仅在用户点过保存后由父组件传入
  @Prop err: string = '';
  // http(s) 自动识别提示（空 = 不渲染）：失焦识别后回填的协议/兜底提示
  @Prop hint: string = '';
  // 保存/快速切换进行中：输入框置灰，防止「保存中继续编辑 → 成功后回填把新输入抹掉」
  @Prop busy: boolean = false;
  onUrl: (v: string) => void = (): void => {};
  onUser: (v: string) => void = (): void => {};
  onSecret: (v: string) => void = (): void => {};
  onTypePick: (type: string) => void = (): void => {};
  onUrlBlur: (v: string) => void = (): void => {};

  private authTypeLabel(type: string): string {
    if (type === 'basic') {
      return t($r('app.string.at_settings_auth_basic'));
    }
    if (type === 'bearer') {
      return t($r('app.string.at_settings_auth_bearer'));
    }
    return t($r('app.string.at_settings_auth_none'));
  }

  private authMenu(): MenuElement[] {
    const out: MenuElement[] = [];
    out.push({
      value: t($r('app.string.at_settings_auth_none')),
      action: (): void => {
        this.onTypePick('none');
      }
    });
    out.push({
      value: t($r('app.string.at_settings_auth_basic')),
      action: (): void => {
        this.onTypePick('basic');
      }
    });
    out.push({
      value: t($r('app.string.at_settings_auth_bearer')),
      action: (): void => {
        this.onTypePick('bearer');
      }
    });
    return out;
  }

  build() {
    Column() {
      Row() {
        Text(this.label.length > 0 ? this.label
          : (this.si === 0 ? $r('app.string.at_settings_lan') : $r('app.string.at_settings_wan')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width(this.labelWidth)
        TextInput({
          placeholder: this.placeholder.length > 0 ? this.placeholder : t($r('app.string.at_settings_url_ph')),
          text: this.url
        })
          .onChange((v: string): void => {
            this.onUrl(v);
          })
          .onBlur((): void => {
            this.onUrlBlur(this.url);
          })
          .enabled(!this.busy)
          .layoutWeight(1)
          .height(40)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.input_text'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(8)
          .padding({ left: 12, right: 12 })
      }
      .width('100%')
      .padding({ top: 8, bottom: 8 })

      // 地址鉴权选择（bindMenu：菜单属沉浸光感白名单，全页面生效）
      Row() {
        Text($r('app.string.at_settings_auth_label'))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
        Text(this.authTypeLabel(this.authType))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Image($r('app.media.chevron_right'))
          .width(14)
          .height(14)
          .fillColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      .padding({ top: 8, bottom: 8 })
      .bindMenu(this.authMenu(), menuOptions())

      if (this.authType === 'basic') {
        TextInput({
          placeholder: t($r('app.string.at_settings_username_ph')),
          text: this.user
        })
          .onChange((v: string): void => {
            this.onUser(v);
          })
          .enabled(!this.busy)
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
          placeholder: this.stored
            ? t($r('app.string.at_settings_password_stored_ph'))
            : t($r('app.string.at_settings_password_ph')),
          text: this.secret
        })
          .type(InputType.Password)
          .onChange((v: string): void => {
            this.onSecret(v);
          })
          .enabled(!this.busy)
          .width('100%')
          .height(40)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.input_text'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(8)
          .padding({ left: 12, right: 12 })
          .margin({ top: 6 })
      } else if (this.authType === 'bearer') {
        TextInput({
          placeholder: this.stored
            ? t($r('app.string.at_settings_token_stored_ph'))
            : t($r('app.string.at_settings_token_ph')),
          text: this.secret
        })
          .type(InputType.Password)
          .onChange((v: string): void => {
            this.onSecret(v);
          })
          .enabled(!this.busy)
          .width('100%')
          .height(40)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.input_text'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(8)
          .padding({ left: 12, right: 12 })
          .margin({ top: 6 })
      }
      if (this.err.length > 0) {
        Text(this.err)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .margin({ top: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
      } else if (this.hint.length > 0) {
        Text(this.hint)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
    }
    .width('100%')
    .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 4, bottom: 10 })
  }
}
