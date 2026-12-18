/*
 * LlmTuningFields.ets —— LLM 调优 10 字段双列网格（按 startup/stream 分组）。
 * 移植 Web 插件 components/LlmTuningFields.tsx（参照源只读）：
 *   · 分组标题行（tr 键同款文案，LlmTuning.llmTuningGroupLabel）；
 *   · 组内双列（Web gridTemplateColumns repeat(2, 1fr) → 12 列栅格每字段占 6）；
 *   · 字段 label 含单位后缀、placeholder「默认 {v}」（stream 组无 registry
 *     固定默认 → 裸「默认」，LlmTuning.llmTuningPlaceholder）；
 *   · 非法值标红（Web antd Input status=error → 文本/边框置 error 色；
 *     输入不拦、保存前由 LlmTuning.findLlmTuningError 复核，同款口径）。
 *
 * 形态 = 顶层 @Builder 函数（HarmonyOS 官方「全局自定义构建函数」形态，
 * 文档 arkts-builder/arkts-builderparam）：纯展示、无本地状态 —— codelinter
 * @performance/avoid-overusing-custom-component-check 对无 @State/生命周期的
 * 自定义组件 struct 报 warn（仓内基线 33 不可新增），故不用 @Component。
 * 参数经 LlmTuningFieldsParam 单对象传入（仓内先例 WorkerCodingCliPanel
 * TreeNodeParam：值 + 回调打包，父组件每次重渲染新建对象驱动刷新）；
 * 变更经 onField 回写父级 draft（父组件 @State 整体重赋，同 Web 受控 Input）。
 */

import { UiTokens } from '../theme/UiTokens';
import {
  LlmTuningField, LLM_TUNING_FIELDS, LLM_TUNING_GROUP_ORDER,
  llmTuningFieldLabel, llmTuningGroupLabel, llmTuningPlaceholder, validateLlmTuningValue
} from '../services/LlmTuning';

// 字段格参数（单格渲染所需；onField 回写父级 draft）
export class LlmTuningFieldCellParam {
  field: LlmTuningField = LLM_TUNING_FIELDS[0];
  values: Record<string, string> = {};
  disabled: boolean = false;
  onField: (key: string, value: string) => void = (): void => {};

  constructor(field: LlmTuningField, values: Record<string, string>,
    disabled: boolean, onField: (key: string, value: string) => void) {
    this.field = field;
    this.values = values;
    this.disabled = disabled;
    this.onField = onField;
  }
}

// 网格参数（调用方每次重渲染新建；values 指向父组件当前 draft）
export class LlmTuningFieldsParam {
  values: Record<string, string> = {};
  disabled: boolean = false;
  onField: (key: string, value: string) => void = (): void => {};

  constructor(values: Record<string, string>, disabled: boolean,
    onField: (key: string, value: string) => void) {
    this.values = values;
    this.disabled = disabled;
    this.onField = onField;
  }
}

// 组内字段（按 LLM_TUNING_FIELDS 声明序过滤，对齐 Web filter(f => f.group === group)）
export function llmTuningFieldsOf(group: string): LlmTuningField[] {
  const out: LlmTuningField[] = [];
  for (const f of LLM_TUNING_FIELDS) {
    if (f.group === group) {
      out.push(f);
    }
  }
  return out;
}

@Builder
export function LlmTuningFieldCell(p: LlmTuningFieldCellParam) {
  Column({ space: 3 }) {
    Text(llmTuningFieldLabel(p.field))
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_secondary'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
    // Web type=number min=0 step=any → InputType.Number（非负数字输入面板）
    TextInput({
      text: p.values[p.field.key] ?? '',
      placeholder: llmTuningPlaceholder(p.field)
    })
      .type(InputType.Number)
      .fontSize(UiTokens.fsCaption)
      .height(30)
      .fontFamily('HarmonyOS Sans Mono')
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(6)
      .border({
        width: 1,
        color: validateLlmTuningValue(p.values[p.field.key] ?? '') !== null
          ? $r('app.color.status_error') : $r('app.color.line')
      })
      .fontColor(validateLlmTuningValue(p.values[p.field.key] ?? '') !== null
        ? $r('app.color.status_error') : $r('app.color.text_primary_strong'))
      .enabled(!p.disabled)
      .onChange((v: string): void => {
        p.onField(p.field.key, v);
      })
  }
  .alignItems(HorizontalAlign.Start)
  .width('100%')
}

@Builder
export function LlmTuningFields(p: LlmTuningFieldsParam) {
  Column({ space: 12 }) {
    ForEach(LLM_TUNING_GROUP_ORDER, (group: string) => {
      Column({ space: 6 }) {
        Text(llmTuningGroupLabel(group))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
        GridRow({ columns: 12, gutter: { x: 8 } }) {
          ForEach(llmTuningFieldsOf(group), (field: LlmTuningField) => {
            GridCol({ span: 6 }) {
              LlmTuningFieldCell(new LlmTuningFieldCellParam(
                field, p.values, p.disabled, p.onField))
            }
          }, (field: LlmTuningField) => `llmf:${field.key}`)
        }
        .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }, (group: string) => `llmg:${group}`)
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
}
