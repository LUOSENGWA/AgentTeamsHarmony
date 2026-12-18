/*
 * 统一模型设置内联面板 —— 插件 manage/ModelSettingsModal.tsx（410）×
 * components/ModelPicker.tsx（两级选择器）的 App 内联化移植；草稿纯函数
 * 层在 services/ModelDraft.ets（modelDraft.ts 1:1）。
 *
 * 为什么内联：App 窗口弹窗不允许嵌套（ManageDialogOps 单弹窗纪律）→
 * 插件的嵌套 Modal 落为对话框内展开（先例：WorkerCodingCliSection 内联
 * CliModelEdit）。调用方（团队设置 sheet）以 target 状态控制展开/收起；
 * 展开翻转 = 组件重建 = 草稿重置（插件「open 翻转重置」同语义）。
 *
 * 值传入（model/provider/gateway 三个原始入参，构造时冻结基线）：
 * 插件 draft 在 open 翻转重置、不随 value 引用变（避免编辑中被外部
 * 覆盖）；App 侧同语义由「展开 = 组件重建 + 基线为构造期冻结的普通
 * 字段（非 @Prop）」达成。busy 例外 = @Prop 实时同步（整表提交在途
 * 立即禁用编辑区）。
 *
 * 保存语义与插件 11.7 接线一致：onApply(buildModelPatch(draft, base,
 * features)) 只回传 patch，**不发任何请求**——调用方经 rowFromDraft
 * 写回表单本地状态，落盘由 sheet 既有「保存」统一提交（预写校验 +
 * diff 链不变）。因此本组件无 saveErr/回滚（插件那两样只服务直接保存
 * 型入口；11.7 接线 savePanel 恒 resolve）。
 *
 * 区块（features 开关，缺省全关 = 不改变入口现状）：
 * - 主模型：Provider → Model 两级 Select（modelOptionsForProvider 空
 *   Provider=全量；换 Provider 成对不变量 keepModelForProvider）；
 * - 回退链（features.fallbacks）：增删、去重、上限 3；
 * - 高级（features.advanced）：temperature / maxTokens / stream。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { ModelSelectionOption } from '../../services/ModelUnion';
import { ConfigurationConstant } from '@kit.AbilityKit';
import {
  ModelDraft, ModelFeatures, ProviderOption, MAX_FALLBACKS,
  validateModelDraft, fieldsFor, isDraftDirty, buildModelPatch,
  modelOptionsForProvider, keepModelForProvider, draftFromRow
} from '../../services/ModelDraft';

// 校验结果分区（主模型行 / 回退链行就地显错的分组）
class ModelPanelValidation {
  ok: boolean = true;
  main: string[] = [];
  fallback: string[] = [];
}

@Component
export struct ModelSettingsFields {
  // 当前值三入参（构造期快照；插件 draftFromRow 入参同源）
  model: string = '';
  provider: string = '';
  gateway: ModelSelectionOption[] = [];
  // 特性开关（入口各自 opt-in；两入口缺省全关）
  features: ModelFeatures = new ModelFeatures();
  // Provider 目录（buildLocalProviderOptions 产物：哨兵组首位）
  providers: ProviderOption[] = [];
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 调用方保存中（整表提交在途 → 编辑区禁用；@Prop 实时同步）
  @Prop busy: boolean = false;
  // 允许主模型留空（团队设置入口语义「留空 = 继承 / 不改」）：
  // 置 true 后 missing-main 不阻断保存（其余错误码保留）
  allowEmptyMain: boolean = true;
  // 标题（空 = 不显标题行；副标题「落盘形态」随 runtime）
  title: string = '';
  // 'qwenpaw' | 'openclaw' | 'hermes'（副标题落盘形态提示用）
  runtime: string = 'qwenpaw';
  onApply: (patch: ModelDraft) => void = (_patch: ModelDraft): void => {};
  onCancel: () => void = (): void => {};

  // 归一草稿基线（展开时 draftFromRow 归一；脏判定与 patch 的 value 侧）。
  // 普通字段（非 @Prop）：编辑期间不随调用方值变化重同步——插件
  // 「仅随 open 翻转重置，不随 value 引用变」同款
  private base: ModelDraft = new ModelDraft();

  // 两级选择器本地草稿（展开即按基线初始化；组件重建 = 重置）
  @State providerText: string = '';
  @State modelText: string = '';
  @State fallbacks: string[] = [];
  @State temperature: string = '';
  @State maxTokens: string = '';
  @State streamOn: boolean = false;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    this.base = draftFromRow(this.model, this.provider, this.gateway);
    this.providerText = this.base.provider;
    this.modelText = this.base.model;
    const fb: string[] = [];
    for (const f of this.base.fallbacks) {
      fb.push(f);
    }
    this.fallbacks = fb;
    this.temperature = this.base.temperature === null ? '' : String(this.base.temperature);
    this.maxTokens = this.base.maxTokens === null ? '' : String(this.base.maxTokens);
    this.streamOn = this.base.stream === true;
  }

  // ── 草稿归集（state → ModelDraft；null 哨兵语义）────────────────
  private parseTemperature(): number | null {
    const s: string = this.temperature.trim();
    if (s.length === 0) {
      return null;
    }
    const n: number = Number(s);
    if (isNaN(n)) {
      return null;
    }
    // InputNumber min0 max2 同语义：越界钳制
    return Math.min(2, Math.max(0, n));
  }

  private parseMaxTokens(): number | null {
    const s: string = this.maxTokens.trim();
    if (s.length === 0) {
      return null;
    }
    const n: number = Math.floor(Number(s));
    if (isNaN(n) || n < 1) {
      return null;
    }
    return n;
  }

  private draftFromState(): ModelDraft {
    const d: ModelDraft = new ModelDraft();
    d.provider = this.providerText;
    d.model = this.modelText;
    const fb: string[] = [];
    for (const f of this.fallbacks) {
      fb.push(f);
    }
    d.fallbacks = fb;
    d.temperature = this.parseTemperature();
    d.maxTokens = this.parseMaxTokens();
    d.stream = this.streamOn;
    return d;
  }

  // ── 校验 / 脏判定 / 区块开关（纯函数，每帧计算）─────────────────
  private showFallbacks(): boolean {
    return fieldsFor(this.features).indexOf('fallbacks') >= 0;
  }

  private showAdvanced(): boolean {
    return fieldsFor(this.features).indexOf('temperature') >= 0;
  }

  private validation(): ModelPanelValidation {
    const v = validateModelDraft(this.draftFromState());
    const out: ModelPanelValidation = new ModelPanelValidation();
    for (const c of v.errors) {
      if (c === 'missing-main' || c === 'invalid-model-name') {
        // 留空 = 继承 / 不改的入口：missing-main 不阻断（其余错误码保留）
        if (!(this.allowEmptyMain && c === 'missing-main')) {
          out.main.push(c);
        }
      } else {
        out.fallback.push(c);
      }
    }
    out.ok = out.main.length === 0 && out.fallback.length === 0;
    return out;
  }

  private saveDisabled(): boolean {
    if (this.busy) {
      return true;
    }
    if (!this.validation().ok) {
      return true;
    }
    return !isDraftDirty(this.draftFromState(), this.base, this.features);
  }

  private apply(): void {
    if (this.saveDisabled()) {
      return;
    }
    this.onApply(buildModelPatch(this.draftFromState(), this.base, this.features));
  }

  // ── Provider 级（空项 = 跟随默认，插件 allowClear 同语义）────────
  private providerList(): string[] {
    const out: string[] = [''];
    for (const p of this.providers) {
      out.push(p.name);
    }
    return out;
  }

  private providerOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    for (const p of this.providerList()) {
      out.push({ value: p.length > 0 ? p : t($r('app.string.at_model_panel_follow_default')) });
    }
    return out;
  }

  private providerIndex(): number {
    const list: string[] = this.providerList();
    const i: number = list.indexOf(this.providerText);
    return i >= 0 ? i : 0;
  }

  private errorText(c: string): string {
    if (c === 'missing-main') {
      return t($r('app.string.at_model_panel_err_missing_main'));
    }
    if (c === 'invalid-model-name') {
      return t($r('app.string.at_model_panel_err_invalid_name'));
    }
    if (c === 'fallback-duplicate') {
      return t($r('app.string.at_model_panel_err_fb_dup'));
    }
    if (c === 'too-many-fallbacks') {
      return t($r('app.string.at_model_panel_err_fb_too_many'));
    }
    return t($r('app.string.at_model_panel_err_fb_main'));
  }

  // ── Model 级（候选 = modelOptionsForProvider；空 Provider = 全量）──
  private modelList(): string[] {
    const base: string[] = modelOptionsForProvider(this.providers, this.providerText);
    const out: string[] = [];
    // 当前值不在候选（历史在用值已离服）→ 置顶保留可显示（antd Select
    // 显示未匹配原值同款；不改写用户值）
    if (this.modelText.length > 0 && base.indexOf(this.modelText) < 0) {
      out.push(this.modelText);
    }
    for (const m of base) {
      if (out.indexOf(m) < 0) {
        out.push(m);
      }
    }
    return out;
  }

  private modelOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    if (this.allowEmptyMain) {
      out.push({ value: t($r('app.string.at_model_panel_blank')) });
    }
    for (const m of this.modelList()) {
      out.push({ value: m });
    }
    return out;
  }

  private modelIndex(): number {
    const off: number = this.allowEmptyMain ? 1 : 0;
    if (this.modelText.length === 0) {
      return 0;
    }
    const i: number = this.modelList().indexOf(this.modelText);
    return i >= 0 ? off + i : 0;
  }

  private onProviderPick(index: number): void {
    const list: string[] = this.providerList();
    const next: string = index >= 0 && index < list.length ? list[index] : '';
    this.providerText = next;
    // 成对不变量（插件 ModelPicker）：换 Provider 后旧模型若不属于
    // 新 Provider → 清空（不悄悄保留）
    this.modelText = keepModelForProvider(this.providers, next, this.modelText);
  }

  private onModelPick(index: number): void {
    const off: number = this.allowEmptyMain ? 1 : 0;
    const list: string[] = this.modelList();
    const i: number = index - off;
    this.modelText = i >= 0 && i < list.length ? list[i] : '';
  }

  // ── 回退链（上限 3；候选 = 全部 provider 模型并集，trim 去重保序）──
  private fallbackList(): string[] {
    const out: string[] = [];
    for (const p of this.providers) {
      for (const m of p.models) {
        const v: string = m.trim();
        if (v.length > 0 && out.indexOf(v) < 0) {
          out.push(v);
        }
      }
    }
    return out;
  }

  private fallbackOptions(): SelectOption[] {
    const out: SelectOption[] = [{ value: t($r('app.string.at_model_panel_pick_fallback')) }];
    for (const m of this.fallbackList()) {
      out.push({ value: m });
    }
    return out;
  }

  private fallbackIndex(i: number): number {
    const cur: string = i >= 0 && i < this.fallbacks.length ? this.fallbacks[i] : '';
    if (cur.length === 0) {
      return 0;
    }
    const j: number = this.fallbackList().indexOf(cur);
    return j >= 0 ? j + 1 : 0;
  }

  private onFallbackPick(i: number, index: number): void {
    const list: string[] = this.fallbackList();
    const j: number = index - 1;
    const next: string[] = [];
    for (let k = 0; k < this.fallbacks.length; k++) {
      if (k === i) {
        next.push(j >= 0 && j < list.length ? list[j] : '');
      } else {
        next.push(this.fallbacks[k]);
      }
    }
    this.fallbacks = next;
  }

  private removeFallback(i: number): void {
    const next: string[] = [];
    for (let k = 0; k < this.fallbacks.length; k++) {
      if (k !== i) {
        next.push(this.fallbacks[k]);
      }
    }
    this.fallbacks = next;
  }

  private addFallback(): void {
    if (this.fallbacks.length >= MAX_FALLBACKS) {
      return;
    }
    const next: string[] = [];
    for (const f of this.fallbacks) {
      next.push(f);
    }
    next.push('');
    this.fallbacks = next;
  }

  build() {
    Column() {
      // 标题 + 落盘形态副标题（插件 DialogShell title/subtitle 同款）
      if (this.title.length > 0) {
        Text(this.title)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .width('100%')
        Text(tf($r('app.string.at_model_panel_storage'),
          this.runtime === 'hermes' ? '{name, provider}' : '{provider, model}'))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 2 })
      }

      // 主模型：Provider → Model 两级（ModelPicker 语义）
      Column({ space: 8 }) {
        Text(t($r('app.string.at_model_panel_provider')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
        Select(this.providerOptions())
          .value(this.providerText.length > 0
            ? this.providerText
            : t($r('app.string.at_model_panel_follow_default')))
          .selected(this.providerIndex())
          .font({ size: UiTokens.fsBody })
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(10)
          .enabled(!this.busy)
          .onSelect((index: number): void => {
            this.onProviderPick(index);
          })
        Text(t($r('app.string.common_model')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
        Select(this.modelOptions())
          .value(this.modelText.length > 0
            ? this.modelText
            : (this.allowEmptyMain ? t($r('app.string.at_model_panel_blank')) : t($r('app.string.at_model_panel_select_model'))))
          .selected(this.modelIndex())
          .font({ size: UiTokens.fsBody })
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(10)
          .enabled(!this.busy)
          .onSelect((index: number): void => {
            this.onModelPick(index);
          })
        // 主模型校验行（就地红字；missing-main 受 allowEmptyMain 豁免）
        ForEach(this.validation().main, (c: string): void => {
          Text(this.errorText(c))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_error'))
            .width('100%')
        }, (c: string): string => `main:${c}`)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .borderRadius(8)
      .backgroundColor($r('app.color.card_bg'))

      // 回退链（features.fallbacks）
      if (this.showFallbacks()) {
        Column({ space: 8 }) {
          Row() {
            Text(t($r('app.string.at_model_panel_fallbacks')))
              .fontSize(UiTokens.fsSecondary)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary_strong'))
            Text(t($r('app.string.at_model_panel_fallbacks_hint')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ left: 6 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          ForEach(this.fallbacks, (f: string, i: number): void => {
            Row({ space: 8 }) {
              Select(this.fallbackOptions())
                .value(f.length > 0 ? f : t($r('app.string.at_model_panel_pick_fallback')))
                .selected(this.fallbackIndex(i))
                .layoutWeight(1)
                .font({ size: UiTokens.fsBody })
                .backgroundColor($r('app.color.sheet_card_bg'))
                .borderRadius(10)
                .enabled(!this.busy)
                .onSelect((index: number): void => {
                  this.onFallbackPick(i, index);
                })
              Row() {
                Text(t($r('app.string.at_model_panel_delete')))
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.status_error'))
              }
              .height(36)
              .padding({ left: 12, right: 12 })
              .borderRadius(18)
              .backgroundColor($r('app.color.card_bg'))
              .justifyContent(FlexAlign.Center)
              .enabled(!this.busy)
              .onClick((): void => {
                this.removeFallback(i);
              })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          }, (f: string, i: number): string => `fb:${i}:${f}`)
          Row() {
            Text(this.fallbacks.length >= MAX_FALLBACKS
              ? t($r('app.string.at_model_panel_add_fallback'))
              : `＋ ${t($r('app.string.at_model_panel_add_fallback'))}`)
              .fontSize(UiTokens.fsChip)
              .fontColor(this.fallbacks.length >= MAX_FALLBACKS || this.busy
                ? $r('app.color.text_tertiary') : accentColor(this.isDark))
          }
          .height(36)
          .padding({ left: 12, right: 12 })
          .borderRadius(18)
          .backgroundColor($r('app.color.card_bg'))
          .justifyContent(FlexAlign.Center)
          .enabled(this.fallbacks.length < MAX_FALLBACKS && !this.busy)
          .onClick((): void => {
            this.addFallback();
          })
          ForEach(this.validation().fallback, (c: string): void => {
            Text(this.errorText(c))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.status_error'))
              .width('100%')
          }, (c: string): string => `fberr:${c}`)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        .borderRadius(8)
        .backgroundColor($r('app.color.card_bg'))
        .margin({ top: 10 })
      }

      // 高级（features.advanced）
      if (this.showAdvanced()) {
        Column({ space: 10 }) {
          Text(t($r('app.string.at_model_panel_advanced')))
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            .width('100%')
          Column({ space: 4 }) {
            Text(t($r('app.string.at_model_panel_temperature')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
            TextInput({ text: this.temperature, placeholder: t($r('app.string.at_model_panel_follow_default')) })
              .type(InputType.Normal)
              .width('100%')
              .height(44)
              .fontSize(UiTokens.fsBody)
              .backgroundColor($r('app.color.sheet_card_bg'))
              .borderRadius(10)
              .enabled(!this.busy)
              .onChange((v: string): void => {
                this.temperature = v;
              })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          Column({ space: 4 }) {
            Text(t($r('app.string.at_model_panel_max_tokens')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
            TextInput({ text: this.maxTokens, placeholder: t($r('app.string.at_model_panel_follow_default')) })
              .type(InputType.Normal)
              .width('100%')
              .height(44)
              .fontSize(UiTokens.fsBody)
              .backgroundColor($r('app.color.sheet_card_bg'))
              .borderRadius(10)
              .enabled(!this.busy)
              .onChange((v: string): void => {
                this.maxTokens = v;
              })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          Row() {
            Toggle({ type: ToggleType.Switch, isOn: this.streamOn })
              .selectedColor(accentColor(this.isDark))
              .enabled(!this.busy)
              .onChange((on: boolean): void => {
                this.streamOn = on;
              })
            Text(t($r('app.string.at_model_panel_stream')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: 8 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 14, right: 14, top: 12, bottom: 12 })
        .borderRadius(8)
        .backgroundColor($r('app.color.card_bg'))
        .margin({ top: 10 })
      }

      // 操作条：取消 / 保存（保存禁用 = !dirty || 校验不过 || busy）
      Row() {
        Row() {
          Text(t($r('app.string.common_cancel')))
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_secondary'))
        }
        .layoutWeight(1)
        .height(42)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(21)
        .onClick((): void => {
          this.onCancel();
        })
        Row() {
          Text(t($r('app.string.common_save')))
            .fontSize(UiTokens.fsBody)
            .fontColor(this.saveDisabled() ? $r('app.color.text_secondary') : Color.White)
        }
        .layoutWeight(1)
        .height(42)
        .margin({ left: 10 })
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.saveDisabled() ? $r('app.color.card_bg') : accentColor(this.isDark))
        .borderRadius(21)
        .enabled(!this.saveDisabled())
        .onClick((): void => {
          this.apply();
        })
      }
      .width('100%')
      .margin({ top: 12 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 4, right: 4, top: 4 })
  }
}
