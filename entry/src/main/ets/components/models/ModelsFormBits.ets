/*
 * 模型表单共享小件：formLabel / formInput 按字面量平移，
 * 供 providers / routes 两张表单使用。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';

@Builder
export function modelsFormLabel(res: Resource, sub: string) {
  Column() {
    Text(t(res))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_secondary'))
    if (sub.length > 0) {
      Text(sub)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 2 })
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .margin({ top: 12, bottom: 6 })
}

@Builder
export function modelsFormInput(placeholder: string, value: string, onChange: (v: string) => void, mono: boolean) {
  TextInput({ placeholder: placeholder, text: value })
    .fontSize(mono ? 13 : UiTokens.fsBody)
    .fontColor($r('app.color.text_primary_strong'))
    .placeholderColor($r('app.color.placeholder'))
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(10)
    .padding({ left: 12, right: 12 })
    .onChange((v: string): void => {
      onChange(v);
    })
}
