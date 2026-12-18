/*
 * CcliSettingsEditor.ets —— settings 编辑区 @Builder（自
 * WorkerCodingCliPanel.ets 拆出）：模型专行（自由输入
 * + 候选下拉 + verdict 提示）+ 结构化树 + 「高级」折叠区（JSON 预览
 * / 补丁）+ 保存行。CcliEditorParam 由父壳每渲染构建（模型预计算值
 * 在壳内算好传入；树经 CcliTreeCtx 递归重建）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { t } from '../../services/I18n';
import { codingCliLabel } from '../../services/AtCodingCli';
import { CcliTreeCtx, ccliMakeTreeNode, ccliTreeNode } from './CcliTreeEditor';

// 顶层条目（present=true = draft 已有键；false = 字段目录补键空态，
// 插件 topEntries = draftTopEntries + catTopKeys 口径）
export class CcliTopEntry {
  key: string = '';
  present: boolean = false;
  constructor(key: string, present: boolean) {
    this.key = key;
    this.present = present;
  }
}

// settings 编辑区参袋（值 + 回调；模型判定/文案由壳预计算）
export class CcliEditorParam {
  selected: string = '';
  // 选中 CLI 已知坑告警 + 废弃字段告警（壳预计算；'' = 不显示）
  warningText: string = '';
  deprecatedAuth: string = '';
  readOnly: boolean = false;
  isDark: boolean = false;
  modelName: string = '';
  modelIsCustom: boolean = false;
  modelOptions: SelectOption[] = [];     // 空 = 下拉收起（未加载/候选全空，纯输入框）
  modelSelectValue: string = '';
  modelVerdictVisible: boolean = false;
  modelVerdictText: string = '';
  modelVerdictIsError: boolean = false;
  draft: Record<string, Object> | null = null;
  // 顶层条目（draft 键排 model + 目录补键；壳预计算）
  topEntries: CcliTopEntry[] = [];
  // 空配置引导（base 空：seed 预填表单 / 无 seed 提示；'' = 不显示）
  emptyHint: string = '';
  ctx: CcliTreeCtx = new CcliTreeCtx();  // 含 treeGen（根级 ForEach key 逐字保留）
  previewJson: string = '';
  advOpen: boolean = false;
  jsonPatch: string = '';
  // 补丁占位（CLI 种子 patchPlaceholder；'' = 通用占位）
  patchPlaceholder: string = '';
  busy: boolean = false;
  dirty: boolean = false;
  onModelText: (v: string) => void = (_v: string): void => {};
  onSelectCandidate: (index: number) => void = (_index: number): void => {};
  onToggleAdv: () => void = (): void => {};
  onPatchText: (v: string) => void = (_v: string): void => {};
  onSave: () => void = (): void => {};
}

@Builder
export function ccliSettingsEditor(p: CcliEditorParam) {
  Column({ space: 6 }) {
    Text(`${codingCliLabel(p.selected)} settings`)
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_secondary'))
    // 已知坑告警（选中 CLI 时显示；插件 antd.Alert warning 同语义）
    if (p.warningText.length > 0) {
      Text(p.warningText)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.status_warning'))
        .padding(6)
        .borderRadius(6)
        .backgroundColor($r('app.color.warning_bg'))
        .width('100%')
    }
    // 废弃字段检测（qwen-code；插件 antd.Alert error 同语义）
    if (p.deprecatedAuth.length > 0) {
      Text(p.deprecatedAuth)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.status_error'))
        .padding(6)
        .borderRadius(6)
        .backgroundColor($r('app.color.danger_bg'))
        .width('100%')
    }
    // 空配置引导（插件两分支文案：seed 预填表单 / 无配置文件提示）
    if (p.emptyHint.length > 0) {
      Text(p.emptyHint)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
    }
    Text(t($r('app.string.at_ccli_model_name')))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_secondary'))
    // 模型名行（Web ModelSelector 组合件等价：自由输入 + 候选下拉 + verdict 提示）
    Row({ space: 6 }) {
      TextInput({ text: p.modelName })
        .fontSize(UiTokens.fsSecondary)
        .height(34)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .fontFamily('HarmonyOS Sans Mono')
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(8)
        .enabled(!p.readOnly)
        .layoutWeight(1)
        .onChange((v: string): void => {
          p.onModelText(v);
        })
      if (p.modelIsCustom) {
        Text(t($r('app.string.at_model_custom')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_warning'))
          .padding({ left: 6, right: 6, top: 1, bottom: 1 })
          .borderRadius(8)
          .backgroundColor($r('app.color.card_bg'))
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    // 候选下拉（Select 无原生分组 → 分组模式「组名：value」前缀；
    // 网关不可用=平铺候选；candidates 全空=收起，纯输入框自由输入——Web 同款降级）
    if (p.modelOptions.length > 0) {
      Select(p.modelOptions)
        .value(p.modelSelectValue)
        .font({ size: UiTokens.fsCaption })
        .fontColor($r('app.color.text_secondary'))
        .optionFont({ size: UiTokens.fsCaption })
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(8)
        .enabled(!p.readOnly)
        .onSelect((index: number, _v: string): void => {
          p.onSelectCandidate(index);
        })
    }
    // 输入 verdict 行（error 红 / warn 琥珀；ok 不显；候选未加载不显）
    if (p.modelVerdictVisible) {
      Text(p.modelVerdictText)
        .fontSize(UiTokens.fsChip)
        .fontColor(p.modelVerdictIsError
          ? $r('app.color.status_error') : $r('app.color.status_warning'))
        .width('100%')
    }
    // 结构化树（topEntries：draft 键排 model + 目录补键空态；
    // redacted 密钥栏已并入树内原位；空树给引导文案）
    if (p.draft !== null) {
      if (p.topEntries.length === 0) {
        Text(t($r('app.string.at_ccli_tree_empty')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
      } else {
        Column({ space: 4 }) {
          ForEach(p.topEntries, (e: CcliTopEntry) => {
            // modelProviders 由 Higress 网关托管（默认跟 Worker）——
            // 提示行；下方路由卡片保留可编辑（网关行为以实际部署为准）
            if (e.key === 'modelProviders') {
              Text(t($r('app.string.at_ccli_route_higress')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
            }
            ccliTreeNode(ccliMakeTreeNode(p.ctx,
              e.present ? (p.draft as Record<string, Object>)[e.key] : null,
              [e.key], e.present))
          }, (e: CcliTopEntry) => `g${p.ctx.treeGen}:root:${e.key}`)
        }
        .width('100%')
      }
    }
    // 高级（JSON 预览 / 补丁）——默认收起，与树编辑互为等价出口
    Row({ space: 4 }) {
      Text(p.advOpen ? '▾' : '▸')
        .fontSize(9)
        .fontColor($r('app.color.text_tertiary'))
      Text(t($r('app.string.at_ccli_advanced_json')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 2 })
    .onClick((): void => {
      p.onToggleAdv();
    })
    if (p.advOpen) {
      Text(t($r('app.string.at_ccli_current_json')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
      Scroll() {
        Text(p.previewJson)
          .fontSize(UiTokens.fsCaption)
          .fontFamily('HarmonyOS Sans Mono')
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .padding(6)
      }
      .height(140)
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(6)
      Text(t($r('app.string.at_ccli_json_patch')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
      TextArea({ text: p.jsonPatch,
        placeholder: p.patchPlaceholder.length > 0
          ? p.patchPlaceholder
          : '{"mcp": {"enabled": true}}' })
        .fontSize(UiTokens.fsCaption)
        .fontFamily('HarmonyOS Sans Mono')
        .height(88)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(8)
        .enabled(!p.readOnly)
        .onChange((v: string): void => {
          p.onPatchText(v);
        })
    }
    Row({ space: 8 }) {
      Button(t($r('app.string.at_ccli_save')))
        .fontSize(UiTokens.fsChip)
        .height(30)
        .padding({ left: 16, right: 16 })
        .borderRadius(15)
        .fontColor(Color.White)
        .backgroundColor(accentColor(p.isDark))
        .enabled(!p.busy && !p.readOnly && p.dirty)
        .stateEffect(false)
        .onClick((): void => {
          p.onSave();
        })
      Text(p.dirty
        ? t($r('app.string.at_ccli_dirty_hint'))
        : t($r('app.string.at_ccli_no_change')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .justifyContent(FlexAlign.End)
    .alignItems(VerticalAlign.Center)
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding(10)
  .borderRadius(8)
  .border({ width: 1, color: $r('app.color.line') })
}
