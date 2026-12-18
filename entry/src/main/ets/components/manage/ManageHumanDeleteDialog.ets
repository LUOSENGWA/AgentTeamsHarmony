/*
 * 删除人员确认弹窗（插件 PeopleSection 危险区 1:1）：
 *   两步确认——仅在弹窗内输入 human 名与目标一致时放行（插件 antd.Modal
 *   okButtonProps.disabled = input !== name 同款语义；Enter 键同放行）。
 *   端点 = DELETE /humans/{name}（204）；Controller 侧语义：Matrix 账号停用
 *   + 强离全部房间，文件区对象保留，不可撤销。
 *   成功 = toast + 关框 + onDeleted（宿主清除选中 + 刷新管理面）；
 *   失败 = toast 失败原因（保持打开可重试）。
 *   打开前门控在调用侧：非 L1（无管理员 token）危险区置灰，不会进到这里。
 */
import { AtConnection } from '../../services/ConnectionStore';
import { deleteHuman } from '../../services/AtTeam';
import { TeamMutResult } from '../../services/team/teamTypes';
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { DialogFrame } from '../DialogFrame';
import { showToast } from '../PromptUtil';

@Component
export struct ManageHumanDeleteDialog {
  conn: AtConnection | null = null;
  name: string = '';
  onClose: () => void = (): void => {};
  onDeleted: () => void = (): void => {};
  @State input: string = '';
  @State busy: boolean = false;

  private canConfirm(): boolean {
    return this.name.length > 0 && this.input.trim() === this.name;
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private failTextOf(e: Object): string {
    return e instanceof Error ? e.message : String(e);
  }

  private async confirm(): Promise<void> {
    if (this.busy || !this.canConfirm()) {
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
      const r: TeamMutResult = await deleteHuman(c, this.name);
      if (r.ok) {
        this.toast(tf($r('app.string.at_people_deleted'), this.name));
        this.onDeleted();
        this.onClose();
      } else {
        this.toast(tf($r('app.string.at_people_delete_failed'),
          r.failText.length > 0 ? r.failText : String(r)));
      }
    } catch (e) {
      this.toast(tf($r('app.string.at_people_delete_failed'), this.failTextOf(e as Object)));
    } finally {
      this.busy = false;
    }
  }

  @Builder
  deleteBody() {
    Column({ space: 8 }) {
      Text(tf($r('app.string.at_people_delete_body'), this.name))
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
      Text(tf($r('app.string.at_people_delete_input'), this.name))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      TextInput({ placeholder: this.name })
        .type(InputType.Normal)
        .width('100%')
        .height(50)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(UiTokens.cardRadius)
        .enterKeyType(EnterKeyType.Done)
        .onSubmit((enterKey: EnterKeyType): void => {
          void this.confirm();
        })
        .onChange((v: string): void => {
          this.input = v;
        })
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
  }

  // 视觉禁用 = 名字不匹配或删除中（插件 okButtonProps.disabled 同款）；
  // 不写 .enabled（禁用态会被构建固化），拦截在处理内（同 QuotaSheet 保存钮口径）。
  // @Builder 内不允许局部变量声明，故走方法引用。
  private actionsOk(): boolean {
    return this.canConfirm() && !this.busy;
  }

  @Builder
  deleteActions() {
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
      Button(this.busy ? t($r('app.string.at_people_deleting')) : t($r('app.string.at_people_delete_ok')))
        .layoutWeight(1)
        .height(46)
        .margin({ left: 10 })
        .fontSize(UiTokens.fsBody)
        .fontColor(this.actionsOk() ? $r('app.color.status_error') : $r('app.color.btn_gray_text'))
        .backgroundColor(this.actionsOk() ? $r('app.color.danger_bg') : $r('app.color.card_bg'))
        .onClick((): void => {
          void this.confirm();
        })
    }
    .width('100%')
  }

  build() {
    DialogFrame({
      title: tf($r('app.string.at_people_delete_title'), this.name),
      onClose: (): void => {
        if (!this.busy) {
          this.onClose();
        }
      },
      content: (): void => {
        this.deleteBody();
      },
      actions: (): void => {
        this.deleteActions();
      }
    })
  }
}
