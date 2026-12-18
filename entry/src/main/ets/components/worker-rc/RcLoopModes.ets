/*
 * RcLoopModes.ets —— Loop tab 主体区（续自
 * WorkerRcPanel.ets 拆出）：默认 gate 区（3 gate 卡 +
 * goal/mission 6 行）+ raw JSON 区 + 模式区（目录 chips / 自定义列表 /
 * 新建 JSON 块）。原 struct builder 读 this.* @State → 顶层单参
 * builder（RcLoopBodyParam / RcLoopTabParam 参袋），写回一律经回调
 * 回壳；gate 卡族与模板区见 RcLoopTmpl.ets。
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { immersiveControl, immersivePanel } from '../../theme/Immersive';
import { t, tf } from '../../services/I18n';
import {
  RcDraft, WorkerLoopModeInfo, WorkerLoopCustomMode
} from '../../services/WorkerRc';
import { rcCfgNumRow, RcNumRowParam } from './RcCfgRows';
import { RcLoopTmplParam, rcLoopTmplSection,
  rcIterEnabledChecked, rcDoomEnabledChecked, rcRubricEnabledChecked,
  rcGoalItersText, rcGoalItersInvalid, rcGoalTokensText, rcGoalTokensInvalid,
  rcMissionItersText, rcMissionItersInvalid, rcMissionRetriesText,
  rcMissionRetriesInvalid, rcMissionInstrText, rcMissionInstrInvalid,
  rcMissionCmdText, rcMissionCmdInvalid, rcGatesOnCount
} from './RcLoopTmpl';
import {
  rcMakeGateCardParam, rcGateCard, RcGateBase
} from './RcLoopGates';

// 目录 chip 来源色（Web SOURCE_COLOR：builtin 蓝 / custom 橙 / plugin 紫——
// antd 预设色名；App 近似 = accent / status_warning / 紫 hex）
function rcLoopChipBorder(source: string, isDark: boolean): ResourceColor {
  const s: string = source.length > 0 ? source : 'builtin';
  if (s === 'custom') {
    return $r('app.color.status_warning');
  }
  if (s === 'plugin') {
    return isDark ? '#B37FEB' : '#722ED1';
  }
  return accentColor(isDark);
}

// JSON 块校验（Web isValid：JSON.parse + 非数组对象；空 = 合法）
function rcLoopTextInvalid(init: boolean, text: string): boolean {
  if (!init) {
    return false;
  }
  const s: string = text.trim();
  if (s.length === 0) {
    return false;
  }
  try {
    const v: Object = JSON.parse(s);
    return Array.isArray(v) || typeof v !== 'object';
  } catch (e) {
    return true;
  }
}

// loop tab 主体参袋（默认 gate 区 + JSON 区 + 模式区；父壳每渲染构建）
export class RcLoopBodyParam {
  isDark: boolean = false;
  cfg: Record<string, Object> | null = null;
  draft: RcDraft = new RcDraft();
  gateBase: RcGateBase = new RcGateBase();
  gateIterOpen: boolean = false;
  gateDoomOpen: boolean = false;
  gateRubricOpen: boolean = false;
  loopOpen: boolean = false;
  loopText: string = '';
  loopTextInit: boolean = false;
  loops: WorkerLoopModeInfo[] | null = null;
  customs: WorkerLoopCustomMode[] | null = null;
  loopsErr: string = '';
  loopsLoading: boolean = false;
  creating: boolean = false;
  newJson: string = '';
  busyId: string = '';
  loopMsgKind: string = '';
  loopMsgText: string = '';
  onPatch: (f: (d: RcDraft) => void) => void = (_f: (d: RcDraft) => void): void => {};
  onGateIterOpen: () => void = (): void => {};
  onGateDoomOpen: () => void = (): void => {};
  onGateRubricOpen: () => void = (): void => {};
  onLoopJsonOpen: () => void = (): void => {};
  onLoopText: (v: string) => void = (_v: string): void => {};
  onRefresh: () => void = (): void => {};
  onNewToggle: () => void = (): void => {};
  onNewJson: (v: string) => void = (_v: string): void => {};
  onCreate: () => void = (): void => {};
  onToggleCustom: (m: WorkerLoopCustomMode, on: boolean) => void =
    (_m: WorkerLoopCustomMode, _on: boolean): void => {};
  onDeleteCustom: (m: WorkerLoopCustomMode) => void = (_m: WorkerLoopCustomMode): void => {};
}

// loop tab 参袋（模板区 + 主体区两级参袋）
export class RcLoopTabParam {
  tmpl: RcLoopTmplParam = new RcLoopTmplParam();
  body: RcLoopBodyParam = new RcLoopBodyParam();

  constructor(tmpl: RcLoopTmplParam, body: RcLoopBodyParam) {
    this.tmpl = tmpl;
    this.body = body;
  }
}

// 默认 gate 区（Web L176-305：iteration/doom/rubric 3 gate 卡 +
// goal 2 行 + mission 4 行；态 = draft 覆盖 + lv 回读）
@Builder
export function rcLoopGatesSection(p: RcLoopBodyParam) {
  Column({ space: 8 }) {
    Text(t($r('app.string.at_rc_loop_default')))
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_primary_strong'))
    rcGateCard(rcMakeGateCardParam(p.gateBase, t($r('app.string.at_rc_loop_iter_title')),
      t($r('app.string.at_rc_loop_iter_tip')), rcIterEnabledChecked(p.draft, p.cfg),
      p.gateIterOpen, 'iter', (on: boolean): void => {
        p.onPatch((d: RcDraft): void => {
          d.iterEnabled = on;
        });
      }, (): void => {
        p.onGateIterOpen();
      }))
    rcGateCard(rcMakeGateCardParam(p.gateBase, t($r('app.string.at_rc_loop_doom_title')),
      t($r('app.string.at_rc_loop_doom_tip')), rcDoomEnabledChecked(p.draft, p.cfg),
      p.gateDoomOpen, 'doom', (on: boolean): void => {
        p.onPatch((d: RcDraft): void => {
          d.doomEnabled = on;
        });
      }, (): void => {
        p.onGateDoomOpen();
      }))
    rcGateCard(rcMakeGateCardParam(p.gateBase, t($r('app.string.at_rc_loop_rubric_title')),
      t($r('app.string.at_rc_loop_rubric_tip')), rcRubricEnabledChecked(p.draft, p.cfg),
      p.gateRubricOpen, 'rubric', (on: boolean): void => {
        p.onPatch((d: RcDraft): void => {
          d.rubricEnabled = on;
        });
      }, (): void => {
        p.onGateRubricOpen();
      }))
    // goal/mission 内置参数（Web L696-790；越界红边，保存时
    // buildRcDiff 拦截无效值）
    // Goal 节标签（Web L735：11px 灰小标签）
    Text(t($r('app.string.at_rc_loop_goal')))
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .margin({ top: 4, bottom: 2 })
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_loop_max_iters')), '',
      rcGoalItersText(p.draft, p.cfg), '', rcGoalItersInvalid(p.draft), true, 'number',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.goalIters = v;
        });
      }))
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_loop_goal_tokens')), '',
      rcGoalTokensText(p.draft, p.cfg), '', rcGoalTokensInvalid(p.draft), true, 'number',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.goalTokens = v;
        });
      }))
    // Mission 节标签（Web L770：11px 灰小标签）
    Text(t($r('app.string.at_rc_loop_mission')))
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .margin({ top: 4, bottom: 2 })
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_loop_max_iters')), '',
      rcMissionItersText(p.draft, p.cfg), '', rcMissionItersInvalid(p.draft), true, 'number',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.missionIters = v;
        });
      }))
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_loop_mission_retries')), '',
      rcMissionRetriesText(p.draft, p.cfg), '', rcMissionRetriesInvalid(p.draft), true,
      'number',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.missionRetries = v;
        });
      }))
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_loop_mission_instr')), '',
      rcMissionInstrText(p.draft, p.cfg), '', rcMissionInstrInvalid(p.draft), true, 'normal',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.missionInstr = v;
        });
      }))
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_loop_mission_cmd')), '',
      rcMissionCmdText(p.draft, p.cfg), '', rcMissionCmdInvalid(p.draft), true, 'normal',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.missionCmd = v;
        });
      }))
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ bottom: 10 })
  .border({ width: { bottom: 1 }, color: $r('app.color.line') })
}

// raw JSON 区（Web L306-367：textarea 10 行 + 校验提示 + 展开/收起）
@Builder
export function rcLoopJsonSection(p: RcLoopBodyParam) {
  Column({ space: 6 }) {
    Button(t($r('app.string.at_rc_loop_json_btn')))
      .fontSize(UiTokens.fsChip)
      .height(26)
      .padding({ left: 12, right: 12 })
      .borderRadius(13)
      .fontColor($r('app.color.text_secondary'))
      .backgroundColor($r('app.color.card_bg'))
      .stateEffect(false)
      .onClick((): void => {
        p.onLoopJsonOpen();
      })
    if (p.loopOpen) {
      TextArea({ text: p.loopTextInit ? p.loopText : '' })
        .fontSize(UiTokens.fsCaption)
        .height(220)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .fontFamily('HarmonyOS Sans Mono')
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
        .border({
          width: 1,
          color: rcLoopTextInvalid(p.loopTextInit, p.loopText)
            ? $r('app.color.status_error') : $r('app.color.line')
        })
        .fontColor($r('app.color.text_primary_strong'))
        .onChange((v: string): void => {
          p.onLoopText(v);
        })
      if (rcLoopTextInvalid(p.loopTextInit, p.loopText)) {
        Text(t($r('app.string.at_rc_inv_loop_json')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
          .width('100%')
      }
      Text(t($r('app.string.at_rc_loop_json_hint')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
}

// 自定义模式行（Web L854-880：Toggle + id mono + name + /命令 chip
// + N gate 启用；删除经父壳确认弹窗）
export class RcLoopCustomRowParam {
  isDark: boolean = false;
  m: WorkerLoopCustomMode = new WorkerLoopCustomMode();
  busyId: string = '';
  onToggle: (m: WorkerLoopCustomMode, on: boolean) => void =
    (_m: WorkerLoopCustomMode, _on: boolean): void => {};
  onDelete: (m: WorkerLoopCustomMode) => void = (_m: WorkerLoopCustomMode): void => {};

  constructor(isDark: boolean, m: WorkerLoopCustomMode, busyId: string,
    onToggle: (m: WorkerLoopCustomMode, on: boolean) => void,
    onDelete: (m: WorkerLoopCustomMode) => void) {
    this.isDark = isDark;
    this.m = m;
    this.busyId = busyId;
    this.onToggle = onToggle;
    this.onDelete = onDelete;
  }
}

@Builder
export function rcLoopCustomRow(p: RcLoopCustomRowParam) {
  Row({ space: 8 }) {
    Toggle({ type: ToggleType.Switch, isOn: p.m.enabled === true })
      .selectedColor(accentColor(p.isDark))
      .enabled(p.busyId !== p.m.id)
      .onChange((on: boolean): void => {
        p.onToggle(p.m, on);
      })
    Text(p.m.id)
      .fontSize(UiTokens.fsSecondary)
      .fontColor($r('app.color.text_primary_strong'))
      .fontFamily('HarmonyOS Sans Mono')
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 120 })
    Text(p.m.name)
      .fontSize(UiTokens.fsSecondary)
      .fontColor($r('app.color.text_secondary'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .layoutWeight(1)
    if (p.m.slashCommand.length > 0) {
      Text(`/${p.m.slashCommand}`)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .fontFamily('HarmonyOS Sans Mono')
    }
    Text(tf($r('app.string.at_rc_loop_gates_n'), p.m.gates.length, rcGatesOnCount(p.m)))
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_tertiary'))
    Blank()
    Button(t($r('app.string.at_rc_loop_delete')))
      .fontSize(UiTokens.fsChip)
      .height(24)
      .padding({ left: 8, right: 8 })
      .borderRadius(12)
      .fontColor($r('app.color.status_error'))
      .backgroundColor(Color.Transparent)
      .stateEffect(false)
      .enabled(p.busyId !== p.m.id)
      .onClick((): void => {
        p.onDelete(p.m);
      })
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
  .padding(8)
  .borderRadius(8)
  .border({ width: 1, color: $r('app.color.line') })
  // 自定义模式行卡：弹窗内 THIN 沉浸材质
  .systemMaterial(immersivePanel())
}

// 模式区（Web L368-391 + L829-910：头行 + 目录 chips + 自定义列表 +
// 新建 JSON 块；网络态经父壳回调驱动）
@Builder
export function rcLoopModesSection(p: RcLoopBodyParam) {
  Column({ space: 8 }) {
    Row({ space: 8 }) {
      Text(t($r('app.string.at_rc_loop_modes')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
      Button(t($r('app.string.common_refresh')))
        .fontSize(UiTokens.fsChip)
        .height(26)
        .padding({ left: 12, right: 12 })
        .borderRadius(13)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .systemMaterial(immersiveControl())
        .stateEffect(false)
        .enabled(!p.loopsLoading)
        .onClick((): void => {
          p.onRefresh();
        })
      Button(t($r('app.string.at_rc_loop_new')))
        .fontSize(UiTokens.fsChip)
        .height(26)
        .padding({ left: 12, right: 12 })
        .borderRadius(13)
        .fontColor(accentColor(p.isDark))
        .backgroundColor($r('app.color.card_bg'))
        .systemMaterial(immersiveControl())
        .stateEffect(false)
        .onClick((): void => {
          p.onNewToggle();
        })
    }
    .width('100%')
    if (p.loopMsgText.length > 0) {
      Text(p.loopMsgText)
        .fontSize(UiTokens.fsChip)
        .fontColor(p.loopMsgKind === 'ok' ? $r('app.color.status_success')
          : $r('app.color.status_error'))
        .width('100%')
    }
    if (p.loopsErr.length > 0) {
      Column({ space: 4 }) {
        Text(t($r('app.string.at_rc_loop_unavailable')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
        Text(p.loopsErr)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
      }
      .width('100%')
      .padding(8)
      .borderRadius(6)
      .border({ width: 1, color: $r('app.color.status_error') })
    } else {
      // 目录 chips（Web L829-843：name + /command，无 id；ForEach key 仍带 id）
      if (p.loops !== null) {
        Row({ space: 6 }) {
          ForEach(p.loops, (m: WorkerLoopModeInfo): void => {
            Row({ space: 4 }) {
              Text(m.name)
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_primary_strong'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              if (m.slashCommand.length > 0) {
                Text(`/${m.slashCommand}`)
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.text_tertiary'))
                  .fontFamily('HarmonyOS Sans Mono')
              }
            }
            .padding({ top: 2, bottom: 2, left: 8, right: 8 })
            .borderRadius(12)
            .border({ width: 1, color: rcLoopChipBorder(m.source, p.isDark) })
          }, (m: WorkerLoopModeInfo): string => `${m.id}|${m.slashCommand}`)
        }
        .width('100%')
      }
      // 自定义（Web L854-910）
      Text(t($r('app.string.at_rc_loop_custom')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
      if (p.customs !== null && p.customs.length === 0) {
        Text(t($r('app.string.at_rc_loop_custom_empty')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      }
      if (p.customs !== null) {
        Column({ space: 8 }) {
          ForEach(p.customs, (m: WorkerLoopCustomMode): void => {
            rcLoopCustomRow(new RcLoopCustomRowParam(p.isDark, m, p.busyId,
              (mm: WorkerLoopCustomMode, on: boolean): void => {
                p.onToggleCustom(mm, on);
              }, (mm: WorkerLoopCustomMode): void => {
                p.onDeleteCustom(mm);
              }))
          }, (m: WorkerLoopCustomMode): string =>
            `${m.id}|${m.enabled ? 1 : 0}|${m.gates.length}`)
        }
        .width('100%')
      }
      // 新建（Web L911-973：textarea + 校验提示 + 创建按钮）
      if (p.creating) {
        TextArea({ text: p.newJson })
          .fontSize(UiTokens.fsCaption)
          .height(160)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .fontFamily('HarmonyOS Sans Mono')
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .border({ width: 1, color: $r('app.color.line') })
          .fontColor($r('app.color.text_primary_strong'))
          .onChange((v: string): void => {
            p.onNewJson(v);
          })
        Text(t($r('app.string.at_rc_loop_new_hint')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
        Button(t($r('app.string.at_rc_loop_create')))
          .fontSize(UiTokens.fsChip)
          .height(28)
          .borderRadius(14)
          .fontColor(Color.White)
          .backgroundColor(accentColor(p.isDark))
          .systemMaterial(immersiveControl())
          .enabled(p.busyId !== '__create__')
          .stateEffect(false)
          .onClick((): void => {
            p.onCreate();
          })
      }
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
}

// loop tab（Web L160-1016：模板区 / 默认 gate 区 / JSON 区 / 模式区）
@Builder
export function rcLoopTab(p: RcLoopTabParam) {
  Column({ space: 12 }) {
    rcLoopTmplSection(p.tmpl)
    rcLoopGatesSection(p.body)
    rcLoopJsonSection(p.body)
    rcLoopModesSection(p.body)
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ left: 8, right: 8, top: 8 })
}
