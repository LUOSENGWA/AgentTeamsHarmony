/*
 * 房间详情 · 紧凑重命名弹窗内容（自 pages/RoomDetailPage.ets 的 renameSheet @Builder +
 * renameText/renameSaving 状态 + renameDisabled/saveRename 行为保持拆出为自持表单组件）。
 *
 * 窗口级弹窗栅栏仍在页面壳：openCustomDialog(moduleDialogOptions(renameGate, ... builder)) 打开，
 * 返回 id 由页面持有；取消/保存成功/错误经回调上抛给壳（壳 closeCustomDialog + 置 -1 + 诊断日志 +
 * toast + doRename 权限 403 重取）。本组件自持输入文本与保存中（与 NotifAnswerDialog /
 * 设置页自持弹窗同先例——每次打开全新实例，aboutToAppear 预填当前房名）。
 * 权限警告随 @Prop powerInfo 到达刷新；禁用判定/弹窗宽走 services/room-detail/roomDetailCore +
 * roomDetailText（与旧页面逐条等价）。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { RoomPowerInfo } from '../../services/AtChat';
import { roomRenameDisabledOf } from '../../services/room-detail/roomDetailCore';
import { roomRenameWarningOf } from '../../services/room-detail/roomDetailText';

@Component
export struct RoomRenameDialog {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
    // 旧 openRename：打开前把输入框预填当前房名、保存中复位
    this.renameText = this.initialName;
    this.renameSaving = false;
  }

  // 打开时的预填房名（壳 openRename 时传入）
  @Prop initialName: string = '';
  // 权限诊断（打开后异步到达；到达后警告行刷新）
  @Prop powerInfo: RoomPowerInfo | null = null;
  @Prop isDark: boolean = false;

  // 动作回调上抛（壳：取消/成功关框 + 诊断 + toast；保存 = 壳 doRename，403 重取权限表）
  onCancel: () => void = (): void => {};
  onSaved: () => void = (): void => {};
  onError: (msg: string) => void = (_msg: string): void => {};
  onSave: (name: string) => Promise<void> = (_name: string): Promise<void> => Promise.resolve();

  @State renameText: string = '';
  @State renameSaving: boolean = false;

  private warning(): string {
    return roomRenameWarningOf(this.powerInfo);
  }

  private disabled(): boolean {
    return roomRenameDisabledOf(this.renameSaving, this.warning(), this.renameText);
  }

  private saveRename(): void {
    if (this.disabled()) {
      return;
    }
    this.renameSaving = true;
    void this.onSave(this.renameText.trim())
      .then((): void => {
        this.onSaved();
      })
      .catch((e: Error): void => {
        this.onError(e.message);
      })
      .finally((): void => {
        this.renameSaving = false;
      });
  }

  build() {
    Column() {
      Text(t($r('app.string.at_chat_rename_room')))
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
      if (this.warning().length > 0) {
        Text(this.warning())
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
          .margin({ top: 8 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      Row() {
        TextInput({ placeholder: t($r('app.string.at_chat_rename_name_ph')), text: $$this.renameText })
          .layoutWeight(1)
          .height(44)
          .fontSize(UiTokens.fsBody)
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(UiTokens.cardRadius)
          .defaultFocus(true)
          .enterKeyType(EnterKeyType.Done)
          .onSubmit((): void => {
            this.saveRename();
          })
        if (this.renameText.length > 0) {
          // 清空为瞬时动作（无选中语义）→ 真 Button
          Button() {
            Image($r('app.media.x'))
              .width(14)
              .height(14)
              .fillColor($r('app.color.text_tertiary'))
          }
          .type(ButtonType.Normal)
          .width(28)
          .height(28)
          .padding(0)
          .borderRadius(14)
          .backgroundColor($r('app.color.sheet_card_bg'))
          .onClick((): void => {
            this.renameText = '';
          })
          .margin({ left: 8 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 14 })
      Row() {
        Button(t($r('app.string.common_cancel')))
          .layoutWeight(1)
          .height(44)
          .borderRadius(12)
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.btn_gray_text'))
          .backgroundColor(Color.Transparent)
          .onClick((): void => {
            this.onCancel();
          })
        // 不写 .enabled：保存中构建会把禁用态固化（FieldSheet 同款口径），按压外观 + 处理内实时拦截
        Button(this.renameSaving ? t($r('app.string.common_saving')) : t($r('app.string.at_common_confirm')))
          .layoutWeight(1)
          .margin({ left: 10 })
          .height(44)
          .borderRadius(12)
          .fontSize(UiTokens.fsBody)
          .fontColor(this.disabled() ? $r('app.color.btn_gray_text') : Color.White)
          .backgroundColor(this.disabled() ? $r('app.color.card_bg') : accentColor(this.isDark))
          .onClick((): void => {
            if (!this.disabled()) {
              this.saveRename();
            }
          })
      }
      .width('100%')
      .margin({ top: 16 })
    }
    .width('100%')
    .padding(20)
  }
}
