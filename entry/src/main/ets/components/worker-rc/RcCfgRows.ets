/*
 * RcCfgRows.ets —— 运行配置面板 CfgRow 行原语库（续自
 * WorkerRcPanel.ets 拆出）：cfgTip / cfgTextRow /
 * cfgSwitchRow / cfgNumRow / cfgSelectRow / cfgDreamRow / cfgInputRow
 * 七个 @Builder。原为 struct 方法（this.isDark/this.patchDraft 依赖）→
 * 顶层全局 builder + 单参数袋；dream 行的 reme 值由调用方（mem tab）
 * 预计算后经参袋传入，回调回壳 patchDraft。
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { immersivePanel } from '../../theme/Immersive';
import { t } from '../../services/I18n';

export class RcTipParam {
  tip: string = '';

  constructor(tip: string) {
    this.tip = tip;
  }
}

// 只读值行（Web `{l1 ? <控件> : <span>值</span>` 只读分支同形）：
// label（定宽 100）+ 值文本（layoutWeight 1，mono 可切）+ tip 行
export class RcTextRowParam {
  label: string = '';
  tip: string = '';
  value: string = '';
  mono: boolean = false;

  constructor(label: string, tip: string, value: string, mono: boolean) {
    this.label = label;
    this.tip = tip;
    this.value = value;
    this.mono = mono;
  }
}

export class RcSwitchRowParam {
  label: string = '';
  tip: string = '';
  checked: boolean = false;
  isDark: boolean = false;
  onToggle: (v: boolean) => void = (_v: boolean): void => {};

  constructor(label: string, tip: string, checked: boolean, isDark: boolean,
    onToggle: (v: boolean) => void) {
    this.label = label;
    this.tip = tip;
    this.checked = checked;
    this.isDark = isDark;
    this.onToggle = onToggle;
  }
}

// keyboardType：'number' 正整面板 / 'decimal' +小数点（backoff 秒数）/
// 'normal' 通用（dream_cron 需空格/星号）
export class RcNumRowParam {
  label: string = '';
  tip: string = '';
  text: string = '';
  placeholder: string = '';
  invalid: boolean = false;
  enabled: boolean = true;
  keyboardType: string = 'number';
  onChange: (v: string) => void = (_v: string): void => {};

  constructor(label: string, tip: string, text: string, placeholder: string,
    invalid: boolean, enabled: boolean, keyboardType: string,
    onChange: (v: string) => void) {
    this.label = label;
    this.tip = tip;
    this.text = text;
    this.placeholder = placeholder;
    this.invalid = invalid;
    this.enabled = enabled;
    this.keyboardType = keyboardType;
    this.onChange = onChange;
  }
}

export class RcSelectRowParam {
  label: string = '';
  tip: string = '';
  labels: string[] = [];
  selected: string = '';
  onSelect: (index: number) => void = (_index: number): void => {};

  constructor(label: string, tip: string, labels: string[], selected: string,
    onSelect: (index: number) => void) {
    this.label = label;
    this.tip = tip;
    this.labels = labels;
    this.selected = selected;
    this.onSelect = onSelect;
  }
}

// dream_cron 行 = label + Switch + mono Input 同行（Web L1400-1420 同排；
// cron 需空格/星号 → 通用面板）。reme 值由 mem tab 预计算传入
export class RcDreamRowParam {
  isDark: boolean = false;
  checked: boolean = false;
  cronText: string = '';
  cronInvalid: boolean = false;
  onDreamToggle: (v: boolean) => void = (_v: boolean): void => {};
  onDreamCron: (v: string) => void = (_v: string): void => {};

  constructor(isDark: boolean, checked: boolean, cronText: string,
    cronInvalid: boolean, onDreamToggle: (v: boolean) => void,
    onDreamCron: (v: string) => void) {
    this.isDark = isDark;
    this.checked = checked;
    this.cronText = cronText;
    this.cronInvalid = cronInvalid;
    this.onDreamToggle = onDreamToggle;
    this.onDreamCron = onDreamCron;
  }
}

// 通用文本行（cfgNumRow 同形非数字版：默认字体；模板表单 3 字段用）
export class RcInputRowParam {
  label: string = '';
  tip: string = '';
  placeholder: string = '';
  text: string = '';
  onChange: (v: string) => void = (_v: string): void => {};

  constructor(label: string, tip: string, placeholder: string, text: string,
    onChange: (v: string) => void) {
    this.label = label;
    this.tip = tip;
    this.placeholder = placeholder;
    this.text = text;
    this.onChange = onChange;
  }
}

@Builder
export function rcCfgTip(p: RcTipParam) {
  Text(p.tip)
    .fontSize(UiTokens.fsChip)
    .fontColor($r('app.color.text_tertiary'))
    .width('100%')
}

@Builder
export function rcCfgTextRow(p: RcTextRowParam) {
  Column({ space: 4 }) {
    Row({ space: 8 }) {
      Text(p.label)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .width(100)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(p.value)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
        .fontFamily(p.mono ? 'HarmonyOS Sans Mono' : 'HarmonyOS Sans')
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    rcCfgTip(new RcTipParam(p.tip))
  }
  .width('100%')
}

@Builder
export function rcCfgSwitchRow(p: RcSwitchRowParam) {
  Column({ space: 4 }) {
    Row({ space: 8 }) {
      Text(p.label)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .width(100)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Toggle({ type: ToggleType.Switch, isOn: p.checked })
        .selectedColor(accentColor(p.isDark))
        .onChange((on: boolean): void => {
          p.onToggle(on);
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    rcCfgTip(new RcTipParam(p.tip))
  }
  .width('100%')
}

@Builder
export function rcCfgNumRow(p: RcNumRowParam) {
  Column({ space: 4 }) {
    Row({ space: 8 }) {
      Text(p.label)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .width(100)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      TextInput({ text: p.text, placeholder: p.placeholder })
        .type(p.keyboardType === 'decimal'
          ? (InputType.Number | InputType.NUMBER_DECIMAL)
          : (p.keyboardType === 'number' ? InputType.Number : InputType.Normal))
        .fontSize(UiTokens.fsCaption)
        .height(40)
        .padding({ left: 16, right: 12, top: 8, bottom: 8 })
        .fontFamily('HarmonyOS Sans Mono')
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
        .border({
          width: 1,
          color: p.invalid ? $r('app.color.status_error') : $r('app.color.line')
        })
        .fontColor(p.invalid
          ? $r('app.color.status_error') : $r('app.color.text_primary_strong'))
        .enabled(p.enabled)
        .layoutWeight(1)
        .onChange((v: string): void => {
          p.onChange(v);
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    rcCfgTip(new RcTipParam(p.tip))
  }
  .width('100%')
}

@Builder
export function rcCfgSelectRow(p: RcSelectRowParam) {
  Column({ space: 4 }) {
    Row({ space: 8 }) {
      Text(p.label)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .width(100)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Select(p.labels.map((lb: string): SelectOption => {
        return { value: lb };
      }))
        .value(p.selected)
        .font({ size: UiTokens.fsCaption })
        .fontColor($r('app.color.text_secondary'))
        .optionFont({ size: UiTokens.fsCaption })
        .backgroundColor($r('app.color.card_bg'))
        .systemMaterial(immersivePanel())
        .borderRadius(8)
        .layoutWeight(1)
        .onSelect((index: number): void => {
          p.onSelect(index);
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    rcCfgTip(new RcTipParam(p.tip))
  }
  .width('100%')
}

@Builder
export function rcCfgDreamRow(p: RcDreamRowParam) {
  Column({ space: 4 }) {
    Row({ space: 8 }) {
      Text(t($r('app.string.at_rc_mem_dream')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .width(100)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Toggle({ type: ToggleType.Switch, isOn: p.checked })
        .selectedColor(accentColor(p.isDark))
        .onChange((on: boolean): void => {
          p.onDreamToggle(on);
        })
      TextInput({ text: p.cronText, placeholder: '0 23 * * *' })
        .type(InputType.Normal)
        .fontSize(UiTokens.fsCaption)
        .height(40)
        .padding({ left: 16, right: 12, top: 8, bottom: 8 })
        .fontFamily('HarmonyOS Sans Mono')
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
        .border({
          width: 1,
          color: p.cronInvalid ? $r('app.color.status_error') : $r('app.color.line')
        })
        .fontColor(p.cronInvalid
          ? $r('app.color.status_error') : $r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .onChange((v: string): void => {
          p.onDreamCron(v);
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    rcCfgTip(new RcTipParam(t($r('app.string.at_rc_mem_dream_tip'))))
  }
  .width('100%')
}

@Builder
export function rcCfgInputRow(p: RcInputRowParam) {
  Column({ space: 4 }) {
    Row({ space: 8 }) {
      Text(p.label)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .width(100)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      TextInput({ text: p.text, placeholder: p.placeholder })
        .fontSize(UiTokens.fsCaption)
        .height(40)
        .padding({ left: 16, right: 12, top: 8, bottom: 8 })
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
        .border({ width: 1, color: $r('app.color.line') })
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .onChange((v: string): void => {
          p.onChange(v);
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    rcCfgTip(new RcTipParam(p.tip))
  }
  .width('100%')
}
