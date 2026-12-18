/*
 * 技能页 · 空态/占位统一文案（三卡共用，避免每个块各写一份 Text 样式）。
 * 对齐 Web antd.Empty 的「居中 + 次级色」形态；错误态另走 status_error。
 */
import { UiTokens } from '../../theme/UiTokens';

@Builder
export function skillsEmptyHint(text: string) {
  Text(text)
    .fontSize(UiTokens.fsSecondary)
    .fontColor($r('app.color.text_tertiary'))
    .width('100%')
    .textAlign(TextAlign.Center)
    .padding({ top: 24, bottom: 24 })
    .wordBreak(WordBreak.BREAK_ALL)
}
