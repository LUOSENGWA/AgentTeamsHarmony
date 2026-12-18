/*
 * RcLoopTmpl.ets —— Loop tab 模板区 + 显示辅助纯函数（续自
 * WorkerRcPanel.ets 拆出）：4 模板 chips / gate 勾选 /
 * 按模板创建表单 + gate/迭代/阈值/stage/goal/mission 全部显示辅助
 * （原 struct 方法读 this.draft/this.cfg/tmpl* 状态 → 纯访问器，
 * draft/cfg 显式入参）。gate 卡族 builder 在 RcLoopGates.ets（保
 * 各文件 ≤800 行）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { immersiveControl, immersivePanel } from '../../theme/Immersive';
import { t, tf } from '../../services/I18n';
import {
  RcDraft, LoopGates, DoomStageV, WorkerLoopCustomMode,
  LoopGateDef, LOOP_TEMPLATES, LOOP_GATE_DEFS, parseLoop
} from '../../services/WorkerRc';
import {
  rcCfgSelectRow, RcSelectRowParam, rcCfgInputRow, RcInputRowParam
} from './RcCfgRows';

// 模板 id 序（Web items 序）
export const RC_TMPL_IDS: string[] = ['safe', 'research', 'quality', 'blank'];

// lv = cfg.loop 解析（Web View L171 同款；tab 只在 cfg 非空时渲染）
export function rcLv(cfg: Record<string, Object> | null): LoopGates {
  return parseLoop(cfg === null ? null : cfg['loop']);
}

// 模板名（Web L402-405 同款映射）
export function rcTmplLabelOf(id: string): string {
  if (id === 'safe') {
    return t($r('app.string.at_rc_loop_tmpl_safe'));
  }
  if (id === 'research') {
    return t($r('app.string.at_rc_loop_tmpl_research'));
  }
  if (id === 'quality') {
    return t($r('app.string.at_rc_loop_tmpl_quality'));
  }
  return t($r('app.string.at_rc_loop_tmpl_blank'));
}

// 模板 gate 序列（缺键 → 空）
export function rcTmplSeqOf(id: string): string[] {
  return LOOP_TEMPLATES[id] ?? [];
}

// 管道预览 gate 序列（Web L500-513：模板序列 × gatesOn !== false）
export function rcTmplPreviewGates(sel: string, gates: Record<string, boolean>): string[] {
  const out: string[] = [];
  for (const g of rcTmplSeqOf(sel)) {
    if (gates[g] !== false) {
      out.push(g);
    }
  }
  return out;
}

// iteration 门（Web L520-558）
export function rcIterEnabledChecked(draft: RcDraft, cfg: Record<string, Object> | null): boolean {
  if (draft.iterEnabled !== null) {
    return draft.iterEnabled;
  }
  return rcLv(cfg).iterationEnabled;
}

// 最大迭代文本（Web：草稿有效显草稿，否则 lv.iterationMax ?? 40 运行时默认）
export function rcIterValueText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  if (draft.iterValue !== null && draft.iterValue.trim().length > 0) {
    return draft.iterValue;
  }
  const n: number | null = rcLv(cfg).iterationMax;
  return n === null ? '40' : `${n}`;
}

export function rcIterValueInvalid(draft: RcDraft): boolean {
  return draft.iterValue !== null && !rcPosIntInRange(draft.iterValue, 1, 500);
}

// iteration 未显式配置提示（Web lv.iterationMax == null 才显）
export function rcIterMaxHintShow(cfg: Record<string, Object> | null): boolean {
  return rcLv(cfg).iterationMax === null;
}

// doom 门（Web L559-672）
export function rcDoomEnabledChecked(draft: RcDraft, cfg: Record<string, Object> | null): boolean {
  if (draft.doomEnabled !== null) {
    return draft.doomEnabled;
  }
  return rcLv(cfg).doomEnabled;
}

export function rcDoomWindowText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  if (draft.doomWindow !== null && draft.doomWindow.trim().length > 0) {
    return draft.doomWindow;
  }
  const n: number | null = rcLv(cfg).doomWindow;
  return n === null ? '' : `${n}`;
}

export function rcDoomWindowInvalid(draft: RcDraft): boolean {
  return draft.doomWindow !== null && !rcPosIntInRange(draft.doomWindow, 2, 100);
}

export function rcDoomThresholdText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  if (draft.doomThreshold !== null && draft.doomThreshold.trim().length > 0) {
    return draft.doomThreshold;
  }
  const n: number | null = rcLv(cfg).doomThreshold;
  return n === null ? '' : `${n}`;
}

export function rcDoomThresholdInvalid(draft: RcDraft): boolean {
  if (draft.doomThreshold === null) {
    return false;
  }
  const s: string = draft.doomThreshold.trim();
  const n: number = Number(s);
  return s.length === 0 || !Number.isFinite(n) || n < 0 || n > 1;
}

// stages 草稿 ?? lv（Web (doomStages ?? lv.doomStages) 同语义）
export function rcDoomStageList(draft: RcDraft, cfg: Record<string, Object> | null): DoomStageV[] {
  if (draft.doomStages !== null) {
    return draft.doomStages;
  }
  return rcLv(cfg).doomStages;
}

// stage（Web L599-657）
export function rcStageAfterText(st: DoomStageV): string {
  return st.after === null ? '' : `${st.after}`;
}

export function rcStageAfterInvalid(st: DoomStageV): boolean {
  return st.after === null || !Number.isInteger(st.after) || st.after < 1;
}

// rubric 门（Web L673-694）
export function rcRubricEnabledChecked(draft: RcDraft, cfg: Record<string, Object> | null): boolean {
  if (draft.rubricEnabled !== null) {
    return draft.rubricEnabled;
  }
  return rcLv(cfg).rubricEnabled;
}

export function rcRubricPromptText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.rubricPrompt !== null ? draft.rubricPrompt : rcLv(cfg).rubricPrompt;
}

export function rcRubricPromptInvalid(draft: RcDraft): boolean {
  return draft.rubricPrompt !== null && draft.rubricPrompt.length > 4000;
}

export function rcRubricInterventionsText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  if (draft.rubricInterventions !== null
    && draft.rubricInterventions.trim().length > 0) {
    return draft.rubricInterventions;
  }
  const n: number | null = rcLv(cfg).rubricInterventions;
  return n === null ? '' : `${n}`;
}

export function rcRubricInterventionsInvalid(draft: RcDraft): boolean {
  return draft.rubricInterventions !== null
    && !rcPosIntInRange(draft.rubricInterventions, 1, 10);
}

// goal/mission 内置参数（Web L696-790）
export function rcNumDraftText(draftVal: string | null, cur: number | null): string {
  if (draftVal !== null && draftVal.trim().length > 0) {
    return draftVal;
  }
  return cur === null ? '' : `${cur}`;
}

export function rcGoalItersText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return rcNumDraftText(draft.goalIters, rcLv(cfg).goalMaxIters);
}

export function rcGoalItersInvalid(draft: RcDraft): boolean {
  return draft.goalIters !== null && !rcPosIntInRange(draft.goalIters, 1, 500);
}

export function rcGoalTokensText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return rcNumDraftText(draft.goalTokens, rcLv(cfg).goalMaxTokens);
}

export function rcGoalTokensInvalid(draft: RcDraft): boolean {
  return draft.goalTokens !== null
    && !rcPosIntInRange(draft.goalTokens, 1, 10000000);
}

export function rcMissionItersText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return rcNumDraftText(draft.missionIters, rcLv(cfg).missionMaxIters);
}

export function rcMissionItersInvalid(draft: RcDraft): boolean {
  return draft.missionIters !== null
    && !rcPosIntInRange(draft.missionIters, 1, 100);
}

// mission 重试 0..10（0 合法 → 非负整数口径，Web /^\d+$/ 同款）
export function rcMissionRetriesText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  if (draft.missionRetries !== null && draft.missionRetries.trim().length > 0) {
    return draft.missionRetries;
  }
  const n: number | null = rcLv(cfg).missionMaxRetries;
  return n === null ? '' : `${n}`;
}

export function rcMissionRetriesInvalid(draft: RcDraft): boolean {
  if (draft.missionRetries === null) {
    return false;
  }
  const s: string = draft.missionRetries.trim();
  if (!/^\d+$/.test(s)) {
    return true;
  }
  return Number(s) > 10;
}

export function rcMissionInstrText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.missionInstr !== null ? draft.missionInstr
    : rcLv(cfg).missionVerifyInstructions;
}

export function rcMissionInstrInvalid(draft: RcDraft): boolean {
  return draft.missionInstr !== null && draft.missionInstr.length > 4000;
}

export function rcMissionCmdText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.missionCmd !== null ? draft.missionCmd
    : rcLv(cfg).missionVerifyCommand;
}

export function rcMissionCmdInvalid(draft: RcDraft): boolean {
  return draft.missionCmd !== null && draft.missionCmd.length > 2000;
}

// 正整数 + 范围（草稿红边框校验口径；与 mergeLoopGates 保存校验同源值域）
export function rcPosIntInRange(s: string, lo: number, hi: number): boolean {
  const t2: string = s.trim();
  if (!/^\d+$/.test(t2)) {
    return false;
  }
  const n: number = Number(t2);
  return n >= lo && n <= hi;
}

// gate 定义查表（面板侧本地查——WorkerRc.getGateDef 未导出）
export function rcGateDefOf(g: string): LoopGateDef | null {
  return LOOP_GATE_DEFS[g] ?? null;
}

// gate 标题查表（LOOP_GATE_DEFS 7 gate；缺键 → id 兜底）
export function rcGateTitleOf(g: string): string {
  const def: LoopGateDef | null = rcGateDefOf(g);
  return def === null ? g : def.title;
}

// 自定义模式启用 gate 数（Web L877：gates.filter(g => g.enabled).length）
export function rcGatesOnCount(m: WorkerLoopCustomMode): number {
  let n: number = 0;
  for (const g of m.gates) {
    if (g.enabled) {
      n++;
    }
  }
  return n;
}

// slash 命令占位（Web L452：tmplName.trim() || 'custom-mode'）
export function rcTmplCmdPlaceholder(nm: string): string {
  const trimmed: string = nm.trim();
  return trimmed.length > 0 ? trimmed : 'custom-mode';
}

// 起始模板 Select 选项（Web L473-477：`${id}（${len} gate）`）
export function rcTmplSelOptions(): string[] {
  const out: string[] = [];
  for (const id of RC_TMPL_IDS) {
    out.push(tf($r('app.string.at_rc_loop_tmpl_opt'), id, rcTmplSeqOf(id).length));
  }
  return out;
}

export function rcTmplSelLabel(sel: string): string {
  return tf($r('app.string.at_rc_loop_tmpl_opt'), sel, rcTmplSeqOf(sel).length);
}

// ── 参袋（父壳每渲染构建；状态写回一律经回调回壳）──

// 模板区参袋（Web L392-437：4 chips + gate 勾选 / blank 提示 + 创建表单）
export class RcLoopTmplParam {
  isDark: boolean = false;
  tmplOpen: boolean = false;
  tmplName: string = '';
  tmplCmd: string = '';
  tmplDesc: string = '';
  tmplSel: string = 'safe';
  tmplGates: Record<string, boolean> = {};
  tmplBusy: boolean = false;
  onTmplOpenToggle: () => void = (): void => {};
  onTmplName: (v: string) => void = (_v: string): void => {};
  onTmplCmd: (v: string) => void = (_v: string): void => {};
  onTmplDesc: (v: string) => void = (_v: string): void => {};
  onTmplSel: (index: number) => void = (_index: number): void => {};
  onTmplGate: (g: string, on: boolean) => void = (_g: string, _on: boolean): void => {};
  onSelectTmpl: (id: string) => void = (_id: string): void => {};
  onCreateViaTemplate: () => void = (): void => {};
  onCancelForm: () => void = (): void => {};
}

// 模板 chip（Web antd.Tag：label + id 弱显；选中 = accent 边框）
export class RcTmplChipParam {
  isDark: boolean = false;
  sel: string = '';
  id: string = '';
  onSelect: (id: string) => void = (_id: string): void => {};

  constructor(isDark: boolean, sel: string, id: string, onSelect: (id: string) => void) {
    this.isDark = isDark;
    this.sel = sel;
    this.id = id;
    this.onSelect = onSelect;
  }
}

// 模板 gate 勾选行（Web L421-437：checkbox 行 title + id 弱显；
// blank 模板 → hint 行）
export class RcTmplGatesParam {
  isDark: boolean = false;
  tmplId: string = '';
  gates: Record<string, boolean> = {};
  onGate: (g: string, on: boolean) => void = (_g: string, _on: boolean): void => {};

  constructor(isDark: boolean, tmplId: string, gates: Record<string, boolean>,
    onGate: (g: string, on: boolean) => void) {
    this.isDark = isDark;
    this.tmplId = tmplId;
    this.gates = gates;
    this.onGate = onGate;
  }
}

// 按模板创建表单（Web Modal L438-514 → App 内联展开区；偏差注记）：
// 模式名 / slash 命令 / 描述 + 起始模板 Select + 管道预览 + 确认 / 取消
export class RcTmplFormParam {
  isDark: boolean = false;
  name: string = '';
  cmd: string = '';
  desc: string = '';
  sel: string = 'safe';
  selOptions: string[] = [];
  selLabel: string = '';
  placeholder: string = '';
  previewGates: string[] = [];
  busy: boolean = false;
  onName: (v: string) => void = (_v: string): void => {};
  onCmd: (v: string) => void = (_v: string): void => {};
  onDesc: (v: string) => void = (_v: string): void => {};
  onSel: (index: number) => void = (_index: number): void => {};
  onCreate: () => void = (): void => {};
  onCancel: () => void = (): void => {};

  constructor(isDark: boolean, name: string, cmd: string, desc: string,
    sel: string, selOptions: string[], selLabel: string, placeholder: string,
    previewGates: string[], busy: boolean, onName: (v: string) => void,
    onCmd: (v: string) => void, onDesc: (v: string) => void,
    onSel: (index: number) => void, onCreate: () => void, onCancel: () => void) {
    this.isDark = isDark;
    this.name = name;
    this.cmd = cmd;
    this.desc = desc;
    this.sel = sel;
    this.selOptions = selOptions;
    this.selLabel = selLabel;
    this.placeholder = placeholder;
    this.previewGates = previewGates;
    this.busy = busy;
    this.onName = onName;
    this.onCmd = onCmd;
    this.onDesc = onDesc;
    this.onSel = onSel;
    this.onCreate = onCreate;
    this.onCancel = onCancel;
  }
}

// ── builders ──

// 模板区（Web L392-437：标题 + sub + 4 模板 chips + gate 勾选 / blank
// 提示 + 按模板创建 btn；区底实线分隔）
@Builder
export function rcLoopTmplSection(p: RcLoopTmplParam) {
  Column({ space: 6 }) {
    Text(t($r('app.string.at_rc_loop_tmpl')))
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_primary_strong'))
    Text(t($r('app.string.at_rc_loop_tmpl_sub')))
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
    Row({ space: 6 }) {
      ForEach(RC_TMPL_IDS, (id: string): void => {
        rcTmplChip(new RcTmplChipParam(p.isDark, p.tmplSel, id,
          (x: string): void => {
            p.onSelectTmpl(x);
          }))
      }, (id: string): string => id)
    }
    .width('100%')
    rcLoopTmplGates(new RcTmplGatesParam(p.isDark, p.tmplSel, p.tmplGates,
      (g: string, on: boolean): void => {
        p.onTmplGate(g, on);
      }))
    Button(t($r('app.string.at_rc_loop_tmpl_create_btn')))
      .fontSize(UiTokens.fsChip)
      .height(26)
      .padding({ left: 12, right: 12 })
      .borderRadius(13)
      .fontColor($r('app.color.text_secondary'))
      .backgroundColor($r('app.color.card_bg'))
      .systemMaterial(immersiveControl())
      .stateEffect(false)
      .onClick((): void => {
        p.onTmplOpenToggle();
      })
    if (p.tmplOpen) {
      rcTmplFormSection(new RcTmplFormParam(p.isDark, p.tmplName, p.tmplCmd, p.tmplDesc,
        p.tmplSel, rcTmplSelOptions(), rcTmplSelLabel(p.tmplSel),
        rcTmplCmdPlaceholder(p.tmplName), rcTmplPreviewGates(p.tmplSel, p.tmplGates),
        p.tmplBusy, (v: string): void => {
          p.onTmplName(v);
        }, (v: string): void => {
          p.onTmplCmd(v);
        }, (v: string): void => {
          p.onTmplDesc(v);
        }, (index: number): void => {
          p.onTmplSel(index);
        }, (): void => {
          p.onCreateViaTemplate();
        }, (): void => {
          p.onCancelForm();
        }))
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ bottom: 10 })
  .border({ width: { bottom: 1 }, color: $r('app.color.line') })
}

@Builder
export function rcTmplChip(p: RcTmplChipParam) {
  Row({ space: 4 }) {
    Text(rcTmplLabelOf(p.id))
      .fontSize(UiTokens.fsChip)
      .fontColor(p.sel === p.id ? accentColor(p.isDark) : $r('app.color.text_secondary'))
    Text(p.id)
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_tertiary'))
  }
  .padding({ top: 3, bottom: 3, left: 8, right: 8 })
  .borderRadius(4)
  .border({
    width: 1,
    color: p.sel === p.id ? accentColor(p.isDark) : $r('app.color.line')
  })
  .alignItems(VerticalAlign.Center)
  .onClick((): void => {
    p.onSelect(p.id);
  })
}

@Builder
export function rcLoopTmplGates(p: RcTmplGatesParam) {
  if (rcTmplSeqOf(p.tmplId).length > 0) {
    Row({ space: 12 }) {
      ForEach(rcTmplSeqOf(p.tmplId), (g: string): void => {
        Row({ space: 4 }) {
          Toggle({ type: ToggleType.Checkbox, isOn: p.gates[g] !== false })
            .selectedColor(accentColor(p.isDark))
            .onChange((on: boolean): void => {
              p.onGate(g, on);
            })
          Text(`${rcGateTitleOf(g)} ${g}`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
        }
        .alignItems(VerticalAlign.Center)
      }, (g: string): string => g)
    }
    .width('100%')
  } else {
    Text(t($r('app.string.at_rc_loop_tmpl_blank_hint')))
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
  }
}

@Builder
export function rcTmplFormSection(p: RcTmplFormParam) {
  Column({ space: 8 }) {
    rcCfgInputRow(new RcInputRowParam(t($r('app.string.at_rc_loop_mode_name')), '',
      'my-mode', p.name, (v: string): void => {
        p.onName(v);
      }))
    rcCfgInputRow(new RcInputRowParam(t($r('app.string.at_rc_loop_mode_cmd')), '',
      p.placeholder, p.cmd, (v: string): void => {
        p.onCmd(v);
      }))
    rcCfgInputRow(new RcInputRowParam(t($r('app.string.at_rc_loop_mode_desc')), '',
      t($r('app.string.at_rc_loop_desc_default')), p.desc, (v: string): void => {
        p.onDesc(v);
      }))
    rcCfgSelectRow(new RcSelectRowParam(t($r('app.string.at_rc_loop_tmpl_sel')), '',
      p.selOptions, p.selLabel, (index: number): void => {
        p.onSel(index);
      }))
    // 管道预览（Web L481-497：模板序列 × gatesOn !== false；空 → 占位）
    Column({ space: 4 }) {
      Row({ space: 8 }) {
        Text(t($r('app.string.at_rc_loop_preview')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .width(100)
      }
      .width('100%')
      if (p.previewGates.length > 0) {
        Row({ space: 4 }) {
          ForEach(p.previewGates, (g: string): void => {
            Row({ space: 4 }) {
              Text(`${rcGateTitleOf(g)} ${g}`)
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_secondary'))
            }
            .padding({ top: 2, bottom: 2, left: 6, right: 6 })
            .borderRadius(4)
            .border({ width: 1, color: accentColor(p.isDark) })
          }, (g: string): string => g)
        }
        .width('100%')
      } else {
        Text(t($r('app.string.at_rc_loop_preview_empty')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    Row({ space: 8 }) {
      Button(t($r('app.string.at_rc_loop_create')))
        .fontSize(UiTokens.fsChip)
        .height(28)
        .borderRadius(14)
        .fontColor(Color.White)
        .backgroundColor(accentColor(p.isDark))
        .systemMaterial(immersiveControl())
        .enabled(!p.busy)
        .stateEffect(false)
        .onClick((): void => {
          p.onCreate();
        })
      Button(t($r('app.string.common_cancel')))
        .fontSize(UiTokens.fsChip)
        .height(28)
        .padding({ left: 12, right: 12 })
        .borderRadius(14)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .systemMaterial(immersiveControl())
        .stateEffect(false)
        .onClick((): void => {
          p.onCancel();
        })
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ top: 8 })
  .borderRadius(8)
  .border({ width: 1, color: $r('app.color.line') })
  // 模板表单卡：弹窗内 THIN 沉浸材质
  .systemMaterial(immersivePanel())
}
