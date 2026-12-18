/*
 * RcMemTab.ets —— 运行配置 mem tab（续自
 * WorkerRcPanel.ets 拆出）：memory_manager_backend
 * 选择 + reme_light_memory_config 5 键 + JSON 查看（View
 * L1331-1437）显示辅助纯函数化 + 原 builder 逐字搬出。
 * rcMemBackendValue 被 RcBasicTab 只读引用行跨域引用（唯一编辑
 * 入口 = 本 tab，避免双写）；rcMemBackendOptions 被壳
 * onMemBackendSelect 引用。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { recOf } from '../../services/JsonUtil';
import { RcDraft, num } from '../../services/WorkerRc';
import {
  rcCfgSelectRow, RcSelectRowParam, rcCfgSwitchRow, RcSwitchRowParam,
  rcCfgNumRow, RcNumRowParam, rcCfgDreamRow, RcDreamRowParam
} from './RcCfgRows';

// ── mem tab 显示辅助（View L1331-1437）──

export function rcMemBackendValue(draft: RcDraft, cfg: Record<string, Object> | null): string {
  if (draft.memBackend !== null) {
    return draft.memBackend;
  }
  if (cfg !== null) {
    const v: Object = cfg['memory_manager_backend'];
    if (typeof v === 'string' && (v as string).length > 0) {
      return v as string;
    }
  }
  return 'remelight';
}

// Web L1335-1343：选项 = remelight/adbpg + 现值去重（现值超范围 = 第三项，
// Select 不空白）
export function rcMemBackendOptions(draft: RcDraft, cfg: Record<string, Object> | null): string[] {
  const out: string[] = ['remelight', 'adbpg'];
  const cur: string = rcMemBackendValue(draft, cfg);
  if (out.indexOf(cur) < 0) {
    out.push(cur);
  }
  return out;
}

function rcMemBackendLabelOf(v: string): string {
  if (v === 'remelight') {
    return t($r('app.string.at_rc_mem_opt_remelight'));
  }
  if (v === 'adbpg') {
    return t($r('app.string.at_rc_mem_opt_adbpg'));
  }
  return v;
}

// Select 选项 label 列表（basic tab 只读引用行的可编辑形态复用）
export function rcMemBackendLabels(draft: RcDraft, cfg: Record<string, Object> | null): string[] {
  return rcMemBackendOptions(draft, cfg).map((v: string): string => rcMemBackendLabelOf(v));
}

// Select 选中显示（.value = 显示 label）
export function rcMemBackendSelectedLabel(draft: RcDraft, cfg: Record<string, Object> | null): string {
  const values: string[] = rcMemBackendOptions(draft, cfg);
  const idx: number = values.indexOf(rcMemBackendValue(draft, cfg));
  return idx >= 0 ? rcMemBackendLabelOf(values[idx]) : rcMemBackendValue(draft, cfg);
}

function rcRemeCfg(cfg: Record<string, Object> | null): Record<string, Object> | null {
  if (cfg === null) {
    return null;
  }
  return recOf(cfg['reme_light_memory_config']);
}

function rcAdbpgCfg(cfg: Record<string, Object> | null): Record<string, Object> | null {
  if (cfg === null) {
    return null;
  }
  return recOf(cfg['adbpg_memory_config']);
}

// JSON 查看（Web memOpen 两块；ArkTS Record 槽位不可放 null → 手动模板串
// 拼接，同 WorkerRc.ets 定案口径）
function rcMemJsonText(cfg: Record<string, Object> | null): string {
  const r: Record<string, Object> | null = rcRemeCfg(cfg);
  const a: Record<string, Object> | null = rcAdbpgCfg(cfg);
  const pretty: (v: Record<string, Object>) => string =
    (v: Record<string, Object>): string => JSON.stringify(v, null, 2);
  return '{\n  "reme_light_memory_config": ' + (r === null ? 'null' : pretty(r)) +
    ',\n  "adbpg_memory_config": ' + (a === null ? 'null' : pretty(a)) + '\n}';
}

// reme bool（草稿 ?? reme 块键 === true）
function rcRemeBool(key: string, draftVal: boolean | null,
  cfg: Record<string, Object> | null): boolean {
  if (draftVal !== null) {
    return draftVal;
  }
  const r: Record<string, Object> | null = rcRemeCfg(cfg);
  return r !== null && r[key] === true;
}

function rcRemeIntervalText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  if (draft.remeInterval !== null) {
    return draft.remeInterval;
  }
  const r: Record<string, Object> | null = rcRemeCfg(cfg);
  const v: number | null = r === null ? null : num(r['auto_memory_interval']);
  return v === null ? '' : String(v);
}

function rcRemeCronText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  if (draft.remeDreamCron !== null) {
    return draft.remeDreamCron;
  }
  const r: Record<string, Object> | null = rcRemeCfg(cfg);
  if (r === null) {
    return '';
  }
  const v: Object = r['dream_cron'];
  return typeof v === 'string' ? v as string : '';
}

function rcRemeIntervalInvalid(draft: RcDraft): boolean {
  const v: string | null = draft.remeInterval;
  if (v === null) {
    return false;
  }
  const s: string = v.trim();
  return !/^\d+$/.test(s) || Number(s) < 1 || Number(s) > 1440;
}

function rcRemeCronInvalid(draft: RcDraft): boolean {
  const v: string | null = draft.remeDreamCron;
  return v !== null && v.trim().length > 200;
}

// mem tab 参袋（memJsonOpen 态留壳；选中/展开均回调回壳）
export class RcMemParam {
  isDark: boolean = false;
  cfg: Record<string, Object> | null = null;
  draft: RcDraft = new RcDraft();
  memJsonOpen: boolean = false;
  onPatch: (f: (d: RcDraft) => void) => void = (_f: (d: RcDraft) => void): void => {};
  onMemBackendSelect: (index: number) => void = (_index: number): void => {};
  onMemJsonToggle: () => void = (): void => {};

  constructor(isDark: boolean, cfg: Record<string, Object> | null,
    draft: RcDraft, memJsonOpen: boolean,
    onPatch: (f: (d: RcDraft) => void) => void,
    onMemBackendSelect: (index: number) => void,
    onMemJsonToggle: () => void) {
    this.isDark = isDark;
    this.cfg = cfg;
    this.draft = draft;
    this.memJsonOpen = memJsonOpen;
    this.onPatch = onPatch;
    this.onMemBackendSelect = onMemBackendSelect;
    this.onMemJsonToggle = onMemJsonToggle;
  }
}

// ── mem tab（Web L1331-1437 同布局）──
@Builder
export function rcMemTab(p: RcMemParam) {
  Column({ space: 12 }) {
    // memory_manager_backend（L2 白名单键；remelight/adbpg + 现值去重）
    rcCfgSelectRow(new RcSelectRowParam(t($r('app.string.at_rc_mem_backend')),
      t($r('app.string.at_rc_mem_backend_tip')),
      rcMemBackendOptions(p.draft, p.cfg).map((v: string): string => rcMemBackendLabelOf(v)),
      rcMemBackendSelectedLabel(p.draft, p.cfg),
      (index: number): void => {
        p.onMemBackendSelect(index);
      }))
    // reme_light_memory_config 5 键（Web L1350-1420 同序）
    rcCfgSwitchRow(new RcSwitchRowParam(t($r('app.string.at_rc_mem_summarize')),
      t($r('app.string.at_rc_mem_summarize_tip')),
      rcRemeBool('summarize_when_compact', p.draft.remeSummarize, p.cfg), p.isDark,
      (on: boolean): void => {
        p.onPatch((d: RcDraft): void => {
          d.remeSummarize = on;
        });
      }))
    rcCfgSwitchRow(new RcSwitchRowParam(t($r('app.string.at_rc_mem_inbox')),
      t($r('app.string.at_rc_mem_inbox_tip')),
      rcRemeBool('inbox_push_enabled', p.draft.remeInboxPush, p.cfg), p.isDark,
      (on: boolean): void => {
        p.onPatch((d: RcDraft): void => {
          d.remeInboxPush = on;
        });
      }))
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_mem_interval')),
      t($r('app.string.at_rc_mem_interval_tip')),
      rcRemeIntervalText(p.draft, p.cfg), '', rcRemeIntervalInvalid(p.draft), true, 'number',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.remeInterval = v;
        });
      }))
    rcCfgDreamRow(new RcDreamRowParam(p.isDark,
      rcRemeBool('dream_cron_enabled', p.draft.remeDreamEnabled, p.cfg),
      rcRemeCronText(p.draft, p.cfg), rcRemeCronInvalid(p.draft),
      (on: boolean): void => {
        p.onPatch((d: RcDraft): void => {
          d.remeDreamEnabled = on;
        });
      },
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.remeDreamCron = v;
        });
      }))
    // JSON 查看（Web memOpen；两块 = reme + adbpg，只读）
    Button(p.memJsonOpen ? t($r('app.string.at_rc_mem_json_hide')) : t($r('app.string.at_rc_mem_json')))
      .fontSize(UiTokens.fsChip)
      .height(26)
      .padding({ left: 12, right: 12 })
      .borderRadius(13)
      .fontColor($r('app.color.text_secondary'))
      .backgroundColor($r('app.color.card_bg'))
      .stateEffect(false)
      .onClick((): void => {
        p.onMemJsonToggle();
      })
    if (p.memJsonOpen) {
      Scroll() {
        Text(rcMemJsonText(p.cfg))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .fontFamily('HarmonyOS Sans Mono')
          .width('100%')
          .padding(8)
      }
      .constraintSize({ maxHeight: 180 })
      .scrollable(ScrollDirection.Vertical)
      .edgeEffect(EdgeEffect.Spring)
      .width('100%')
      .borderRadius(6)
      .border({ width: 1, color: $r('app.color.line') })
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ left: 8, right: 8, top: 8 })
}
