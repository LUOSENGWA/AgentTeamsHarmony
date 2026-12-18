/*
 * 模型页统一小件（插件 ModelsTab 1:1）：
 *   - modelsSectionTitle：三段块标题（AI 路由（n）/ 可请求模型（n）/ LLM Provider（n）），
 *     插件同款 strong 文本 + 上下留白；
 *   - modelsEmpty：空态统一出口（整页无数据 / 无路由 / 无 Provider 三处共用），
 *     对齐插件 antd Empty 的居中留白形态（原生 Text，不套 WebView）。
 *
 * 两者均为 @Builder：纯展示、无状态，codelinter @performance/avoid-overusing-custom-component-check
 * 口径优先 @Builder（仓内 SegChips 等组件同款形态）。
 */
import { UiTokens } from '../../theme/UiTokens';

@Builder
export function modelsSectionTitle(text: string, first: boolean) {
  Text(text)
    .fontSize(14)
    .fontWeight(FontWeight.Medium)
    .fontColor($r('app.color.text_primary_strong'))
    .width('100%')
    .margin({ top: first ? 10 : 16, bottom: 6 })
}

@Builder
export function modelsEmpty(text: string) {
  Text(text)
    .fontSize(UiTokens.fsSecondary)
    .fontColor($r('app.color.text_tertiary'))
    .width('100%')
    .textAlign(TextAlign.Center)
    .padding({ top: 28, bottom: 28 })
}
