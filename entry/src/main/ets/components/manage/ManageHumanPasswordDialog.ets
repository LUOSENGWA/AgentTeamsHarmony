/*
 * 重置人员密码弹窗：
 *   POST /api/v1/humans/{name}/reset-password，body {"newPassword"}，8–128 个字符（rune），
 *   成功 204；403 = 非管理员（诚实透出服务端文案）；400 = 校验失败（透传服务端校验信息）；
 *   404/405 = 老控制器无该路由 → 静默关框（入口本应由列表 passwordResetAvailable 隐藏，
 *   这里只做防御性兜底，不报错）；409/502/503/网络 → 诚实失败文案。
 * 打开前门控在调用侧：非 L1（身份优先的 scopeAdmin）不渲染入口、不打开。
 * 本地校验口径对齐上游 handler（human_password_reset.go:44-49：rune 数 8–128 且非全空白）
 * 与 Dashboard v1.4.4 human-password-reset-dialog.tsx（两次输入一致）。
 */
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { AtConnection } from '../../services/ConnectionStore';
import {
  resetHumanPassword, ResetPasswordResult,
  RESET_PWD_OK, RESET_PWD_INVALID, RESET_PWD_FORBIDDEN, RESET_PWD_FAILED
} from '../../services/AtTeam';
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { DialogFrame } from '../DialogFrame';
import { showToast } from '../PromptUtil';

@Component
export struct ManageHumanPasswordDialog {
  conn: AtConnection | null = null;
  name: string = '';
  onClose: () => void = (): void => {};
  @State pwd: string = '';
  @State confirm: string = '';
  @State issue: string = '';
  @State busy: boolean = false;
  @State dark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private onAppColorMode(): void {
    this.dark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext =
      this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.dark = isDarkMode(ctx);
  }

  // rune 计数（上游 utf8.RuneCountInString 口径；代理对按 1 个字符计）
  private charCount(s: string): number {
    let n: number = 0;
    let i: number = 0;
    while (i < s.length) {
      const code: number = s.charCodeAt(i);
      if (code >= 0xD800 && code <= 0xDBFF && i + 1 < s.length) {
        const next: number = s.charCodeAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          i += 2;
          n++;
          continue;
        }
      }
      i++;
      n++;
    }
    return n;
  }

  private localIssue(): string {
    const len: number = this.charCount(this.pwd);
    if (len < 8 || len > 128 || this.pwd.trim().length === 0) {
      return t($r('app.string.at_people_reset_pwd_invalid'));
    }
    if (this.pwd !== this.confirm) {
      return t($r('app.string.at_people_reset_pwd_mismatch'));
    }
    return '';
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private async submit(): Promise<void> {
    if (this.busy) {
      return;
    }
    const issue: string = this.localIssue();
    this.issue = issue;
    if (issue.length > 0) {
      return;
    }
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.toast(t($r('app.string.at_manage_no_conn')));
      this.onClose();
      return;
    }
    this.busy = true;
    try {
      const r: ResetPasswordResult = await resetHumanPassword(c, this.name, this.pwd);
      if (r.state === RESET_PWD_OK) {
        this.toast(t($r('app.string.at_people_reset_pwd_ok')));
        this.onClose();
        return;
      }
      if (r.state === RESET_PWD_INVALID) {
        // 400：透传服务端校验信息（缺省回本地校验文案）
        this.issue = r.message.length > 0
          ? r.message : t($r('app.string.at_people_reset_pwd_invalid'));
        return;
      }
      if (r.state === RESET_PWD_FORBIDDEN) {
        // 403 诚实透出（服务端文案「仅管理员可以重置用户密码」；无文案回通用失败）
        this.toast(r.message.length > 0
          ? r.message : t($r('app.string.at_people_reset_pwd_failed')));
        return;
      }
      if (r.state !== RESET_PWD_FAILED) {
        // 404/405 老控制器：入口应已隐藏，防御性静默关框（不报错）
        this.onClose();
        return;
      }
      this.toast(r.message.length > 0
        ? r.message : t($r('app.string.at_people_reset_pwd_failed')));
    } finally {
      this.busy = false;
    }
  }

  @Builder
  resetBody() {
    Column({ space: 10 }) {
      Text(tf($r('app.string.at_people_reset_pwd_title'), this.name))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .wordBreak(WordBreak.BREAK_ALL)
      TextInput({ placeholder: t($r('app.string.at_people_reset_pwd_ph')), text: this.pwd })
        .type(InputType.Password)
        .width('100%')
        .height(50)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(UiTokens.cardRadius)
        .onChange((v: string): void => {
          this.pwd = v;
          this.issue = '';
        })
      TextInput({ placeholder: t($r('app.string.at_people_reset_pwd_ph2')), text: this.confirm })
        .type(InputType.Password)
        .width('100%')
        .height(50)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(UiTokens.cardRadius)
        .enterKeyType(EnterKeyType.Done)
        .onSubmit((enterKey: EnterKeyType): void => {
          void this.submit();
        })
        .onChange((v: string): void => {
          this.confirm = v;
          this.issue = '';
        })
      if (this.issue.length > 0) {
        Text(this.issue)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
      }
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
  }

  private actionsOk(): boolean {
    return !this.busy;
  }

  @Builder
  resetActions() {
    Row() {
      Button(t($r('app.string.common_cancel')))
        .layoutWeight(1)
        .height(46)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.btn_gray_text'))
        .backgroundColor(Color.Transparent)
        .onClick((): void => {
          if (!this.busy) {
            this.onClose();
          }
        })
      Button(t($r('app.string.at_people_reset_pwd')))
        .layoutWeight(1)
        .height(46)
        .margin({ left: 10 })
        .fontSize(UiTokens.fsBody)
        .fontColor(Color.White)
        .backgroundColor(accentColor(this.dark))
        .onClick((): void => {
          void this.submit();
        })
    }
    .width('100%')
  }

  build() {
    DialogFrame({
      title: t($r('app.string.at_people_reset_pwd')),
      onClose: (): void => {
        if (!this.busy) {
          this.onClose();
        }
      },
      content: (): void => {
        this.resetBody();
      },
      actions: (): void => {
        this.resetActions();
      }
    })
  }
}
