/*
 * RcLoopGates.ets —— Loop tab gate 卡族（续自
 * WorkerRcPanel.ets 拆出；自 RcLoopTmpl 分出保各文件
 * ≤800 行）：iteration/doom/rubric 三门卡（Switch 启停 + 展开参数
 * 体；doom stages 行组增删改）。参袋经 RcGateBase 共用 cfg/draft/
 * 写回回调；显示辅助纯函数在 RcLoopTmpl（draft/cfg 显式入参）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { immersivePanel } from '../../theme/Immersive';
import { t } from '../../services/I18n';
import { RcDraft, DoomStageV } from '../../services/WorkerRc';
import {
  rcCfgTip, RcTipParam, rcCfgNumRow, RcNumRowParam
} from './RcCfgRows';
import {
  rcIterValueText, rcIterValueInvalid, rcIterMaxHintShow,
  rcDoomWindowText, rcDoomWindowInvalid, rcDoomThresholdText,
  rcDoomThresholdInvalid, rcDoomStageList, rcStageAfterText,
  rcStageAfterInvalid, rcRubricPromptText, rcRubricPromptInvalid,
  rcRubricInterventionsText, rcRubricInterventionsInvalid
} from './RcLoopTmpl';

// gate 卡共用基（三门卡共 cfg/draft/写回回调；父壳一次构建，节内复用）
export class RcGateBase {
  isDark: boolean = false;
  cfg: Record<string, Object> | null = null;
  draft: RcDraft = new RcDraft();
  onPatch: (f: (d: RcDraft) => void) => void = (_f: (d: RcDraft) => void): void => {};
  onDoomStagePatch: (idx: number, f: (s: DoomStageV) => DoomStageV) => void =
    (_idx: number, _f: (s: DoomStageV) => DoomStageV): void => {};
  onDoomStageRemove: (idx: number) => void = (_idx: number): void => {};
  onDoomStageAdd: () => void = (): void => {};
}

// GateSection 卡（Web GateSection.tsx 同结构：Switch 启停 + 标题 + tip
// 小字 + 展开箭头；enabled && open 才显参数体）
export class RcGateCardParam {
  isDark: boolean = false;
  title: string = '';
  tip: string = '';
  enabled: boolean = false;
  open: boolean = false;
  // 'iter' | 'doom' | 'rubric'（builder 不能透传子 builder 参数 → 卡内分派）
  bodyKind: string = 'iter';
  cfg: Record<string, Object> | null = null;
  draft: RcDraft = new RcDraft();
  onToggle: (v: boolean) => void = (_v: boolean): void => {};
  onOpen: () => void = (): void => {};
  onPatch: (f: (d: RcDraft) => void) => void = (_f: (d: RcDraft) => void): void => {};
  onDoomStagePatch: (idx: number, f: (s: DoomStageV) => DoomStageV) => void =
    (_idx: number, _f: (s: DoomStageV) => DoomStageV): void => {};
  onDoomStageRemove: (idx: number) => void = (_idx: number): void => {};
  onDoomStageAdd: () => void = (): void => {};
}

// gate 卡参袋构造（节 builder 体内调用；单参 @Builder 条款 3 规避）
export function rcMakeGateCardParam(base: RcGateBase, title: string, tip: string,
  enabled: boolean, open: boolean, bodyKind: string,
  onToggle: (v: boolean) => void, onOpen: () => void): RcGateCardParam {
  const p: RcGateCardParam = new RcGateCardParam();
  p.isDark = base.isDark;
  p.title = title;
  p.tip = tip;
  p.enabled = enabled;
  p.open = open;
  p.bodyKind = bodyKind;
  p.cfg = base.cfg;
  p.draft = base.draft;
  p.onToggle = onToggle;
  p.onOpen = onOpen;
  p.onPatch = base.onPatch;
  p.onDoomStagePatch = base.onDoomStagePatch;
  p.onDoomStageRemove = base.onDoomStageRemove;
  p.onDoomStageAdd = base.onDoomStageAdd;
  return p;
}

// stage 行（Web L599-657：after w72 + action Select w112 + prompt flex
// + 移除；wire 值 modify_prompt/stop，UI 枚举锁死值域）
export class RcDoomStageParam {
  st: DoomStageV = new DoomStageV();
  idx: number = 0;
  onPatch: (idx: number, f: (s: DoomStageV) => DoomStageV) => void =
    (_idx: number, _f: (s: DoomStageV) => DoomStageV): void => {};
  onRemove: (idx: number) => void = (_idx: number): void => {};

  constructor(st: DoomStageV, idx: number,
    onPatch: (idx: number, f: (s: DoomStageV) => DoomStageV) => void,
    onRemove: (idx: number) => void) {
    this.st = st;
    this.idx = idx;
    this.onPatch = onPatch;
    this.onRemove = onRemove;
  }
}

@Builder
export function rcGateCard(p: RcGateCardParam) {
  Column({ space: 6 }) {
    Row({ space: 8 }) {
      Toggle({ type: ToggleType.Switch, isOn: p.enabled })
        .selectedColor(accentColor(p.isDark))
        .onChange((on: boolean): void => {
          p.onToggle(on);
        })
      Text(p.title)
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
      if (p.enabled) {
        Text(p.open ? '▲' : '▼')
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .onClick(p.onOpen)
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    rcCfgTip(new RcTipParam(p.tip))
    if (p.enabled && p.open) {
      Column({ space: 8 }) {
        rcGateCardBody(p)
      }
      .width('100%')
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding(8)
  .borderRadius(8)
  .border({ width: 1, color: $r('app.color.line') })
  // gate 卡：弹窗内生效的 THIN 沉浸材质（纯色卡面 → 玻璃卡面；深色随系统材质）
  .systemMaterial(immersivePanel())
}

// gate 卡参数体分派（bodyKind = 三门之一）
@Builder
export function rcGateCardBody(p: RcGateCardParam) {
  if (p.bodyKind === 'iter') {
    rcGateIterBody(p)
  } else if (p.bodyKind === 'doom') {
    rcGateDoomBody(p)
  } else if (p.bodyKind === 'rubric') {
    rcGateRubricBody(p)
  }
}

// iteration 门参数（Web L523-558：最大迭代 1..500 预填现值 ?? 40 +
// 未显式配置 hint）
@Builder
export function rcGateIterBody(p: RcGateCardParam) {
  Column({ space: 6 }) {
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_loop_max_iters')), '',
      rcIterValueText(p.draft, p.cfg), '', rcIterValueInvalid(p.draft), true, 'number',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.iterValue = v;
        });
      }))
    if (rcIterMaxHintShow(p.cfg)) {
      Text(t($r('app.string.at_rc_loop_iter_max_hint')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
}

// doom 门参数（Web L559-672：窗口 ≥2 + 阈值 0..1 + 干预规则 stages
// 行组 + 添加规则）
@Builder
export function rcGateDoomBody(p: RcGateCardParam) {
  Column({ space: 6 }) {
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_loop_doom_window')), '',
      rcDoomWindowText(p.draft, p.cfg), '', rcDoomWindowInvalid(p.draft), true, 'number',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.doomWindow = v;
        });
      }))
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_loop_doom_threshold')), '',
      rcDoomThresholdText(p.draft, p.cfg), '', rcDoomThresholdInvalid(p.draft), true, 'decimal',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.doomThreshold = v;
        });
      }))
    // 干预规则（Web L597-671：after + action Select + prompt + 移除）
    Text(t($r('app.string.at_rc_loop_doom_stages')))
      .fontSize(UiTokens.fsSecondary)
      .fontColor($r('app.color.text_secondary'))
    ForEach(rcDoomStageList(p.draft, p.cfg), (st: DoomStageV, idx: number): void => {
      rcDoomStageRow(new RcDoomStageParam(st, idx,
        (i: number, f: (s: DoomStageV) => DoomStageV): void => {
          p.onDoomStagePatch(i, f);
        }, (i: number): void => {
          p.onDoomStageRemove(i);
        }))
    }, (st: DoomStageV, idx: number): string =>
      `${idx}|${st.after ?? -1}|${st.action}|${st.prompt}`)
    Button(t($r('app.string.at_rc_loop_stage_add')))
      .fontSize(UiTokens.fsChip)
      .height(28)
      .borderRadius(14)
      .fontColor($r('app.color.text_secondary'))
      .backgroundColor(Color.Transparent)
      .border({ width: 1, color: $r('app.color.line') })
      .stateEffect(false)
      .onClick((): void => {
        p.onDoomStageAdd();
      })
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
}

// idx = ForEach 索引，改一项经 onPatch 不可变重建
@Builder
export function rcDoomStageRow(p: RcDoomStageParam) {
  Row({ space: 4 }) {
    TextInput({ text: rcStageAfterText(p.st) })
      .type(InputType.Number)
      .fontSize(UiTokens.fsChip)
      .height(38)
      .width(72)
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .fontFamily('HarmonyOS Sans Mono')
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(6)
      .border({
        width: 1,
        color: rcStageAfterInvalid(p.st) ? $r('app.color.status_error') : $r('app.color.line')
      })
      .fontColor(rcStageAfterInvalid(p.st)
        ? $r('app.color.status_error') : $r('app.color.text_primary_strong'))
      .onChange((v: string): void => {
        p.onPatch(p.idx, (s: DoomStageV): DoomStageV => {
          const n: DoomStageV = new DoomStageV();
          n.after = v.trim().length > 0 ? Number(v.trim()) : null;
          n.action = s.action;
          n.prompt = s.prompt;
          return n;
        });
      })
    Select([
      { value: t($r('app.string.at_rc_loop_stage_action_modify')) },
      { value: t($r('app.string.at_rc_loop_stage_action_stop')) }
    ])
      .value(p.st.action === 'stop'
        ? t($r('app.string.at_rc_loop_stage_action_stop'))
        : t($r('app.string.at_rc_loop_stage_action_modify')))
      .font({ size: UiTokens.fsChip })
      .fontColor($r('app.color.text_secondary'))
      .optionFont({ size: UiTokens.fsChip })
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(8)
      .width(112)
      .onSelect((index: number): void => {
        p.onPatch(p.idx, (s: DoomStageV): DoomStageV => {
          const n: DoomStageV = new DoomStageV();
          n.after = s.after;
          n.action = index === 1 ? 'stop' : 'modify_prompt';
          n.prompt = s.prompt;
          return n;
        });
      })
    TextInput({ text: p.st.prompt, placeholder: t($r('app.string.at_rc_loop_stage_prompt_ph')) })
      .fontSize(UiTokens.fsChip)
      .height(38)
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .fontFamily('HarmonyOS Sans Mono')
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(6)
      .border({ width: 1, color: $r('app.color.line') })
      .fontColor($r('app.color.text_primary_strong'))
      .layoutWeight(1)
      .onChange((v: string): void => {
        p.onPatch(p.idx, (s: DoomStageV): DoomStageV => {
          const n: DoomStageV = new DoomStageV();
          n.after = s.after;
          n.action = s.action;
          n.prompt = v;
          return n;
        });
      })
    Button(t($r('app.string.at_rc_loop_stage_remove')))
      .fontSize(UiTokens.fsChip)
      .height(28)
      .padding({ left: 8, right: 8 })
      .borderRadius(14)
      .fontColor($r('app.color.status_error'))
      .backgroundColor(Color.Transparent)
      .stateEffect(false)
      .onClick((): void => {
        p.onRemove(p.idx);
      })
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
}

// rubric 门参数（Web L673-694：提示词 TextArea 2 行 ≤4000 + 干预 1..10）
@Builder
export function rcGateRubricBody(p: RcGateCardParam) {
  Column({ space: 6 }) {
    Column({ space: 4 }) {
      Row({ space: 8 }) {
        Text(t($r('app.string.at_rc_loop_rubric_prompt')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .width(100)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        TextArea({ text: rcRubricPromptText(p.draft, p.cfg) })
          .fontSize(UiTokens.fsCaption)
          .height(56)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .fontFamily('HarmonyOS Sans Mono')
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .border({
            width: 1,
            color: rcRubricPromptInvalid(p.draft) ? $r('app.color.status_error') : $r('app.color.line')
          })
          .fontColor(rcRubricPromptInvalid(p.draft)
            ? $r('app.color.status_error') : $r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .onChange((v: string): void => {
            p.onPatch((d: RcDraft): void => {
              d.rubricPrompt = v;
            });
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
    }
    .width('100%')
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_loop_rubric_interventions')), '',
      rcRubricInterventionsText(p.draft, p.cfg), '', rcRubricInterventionsInvalid(p.draft),
      true, 'number',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.rubricInterventions = v;
        });
      }))
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
}
