/*
 * RcCtxTab.ets —— 运行配置 ctx tab（续自
 * WorkerRcPanel.ets 拆出）：上下文管理（View
 * L1142-1330；backend + light_context_config 嵌套：divisor +
 * compact 3 + pruning 7，无 dialog_path，与 View 1:1）显示辅助
 * 纯函数化 + 原 builder 逐字搬出。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { recOf, strVal, arrOf } from '../../services/JsonUtil';
import { RcDraft, num } from '../../services/WorkerRc';
import {
  rcCfgTextRow, RcTextRowParam, rcCfgNumRow, RcNumRowParam,
  rcCfgSwitchRow, RcSwitchRowParam, rcCfgSelectRow, RcSelectRowParam
} from './RcCfgRows';

// ── ctx tab 显示辅助（View L1142-1330；context_manager_backend + 嵌套）──

// 上下文后端（View L1152-1163：light=滚动上下文；现值超范围 = 追加项）
function rcCtxBackendValue(draft: RcDraft, cfg: Record<string, Object> | null): string {
  if (draft.ctxBackend !== null) {
    return draft.ctxBackend;
  }
  const v: string = cfg === null ? '' : strVal(cfg['context_manager_backend'], '');
  return v.length > 0 ? v : 'light';
}

function rcCtxBackendLabelOf(v: string): string {
  return v === 'light' ? t($r('app.string.at_rc_ctx_opt_light')) : v;
}

export function rcCtxBackendOptions(draft: RcDraft, cfg: Record<string, Object> | null): string[] {
  const cur: string = rcCtxBackendValue(draft, cfg);
  return cur === 'light' ? ['light'] : ['light', cur];
}

function rcCtxBackendLabels(draft: RcDraft, cfg: Record<string, Object> | null): string[] {
  return rcCtxBackendOptions(draft, cfg).map((v: string): string => rcCtxBackendLabelOf(v));
}

function rcCtxBackendSelected(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return rcCtxBackendLabelOf(rcCtxBackendValue(draft, cfg));
}

// light_context_config 块（View L1162）
function rcLcCfg(cfg: Record<string, Object> | null): Record<string, Object> {
  if (cfg === null) {
    return {};
  }
  return recOf(cfg['light_context_config']) ?? {};
}

// 嵌套子块（context_compact_config / tool_result_pruning_config）
function rcLcSub(cfg: Record<string, Object> | null, key: string): Record<string, Object> {
  return recOf(rcLcCfg(cfg)[key]) ?? {};
}

function rcLcNum(cfg: Record<string, Object> | null, key: string): number | null {
  return num(rcLcCfg(cfg)[key]);
}

function rcLcSubNum(sub: Record<string, Object>, key: string): number | null {
  return num(sub[key]);
}

// 词元估算除数 token_count_estimate_divisor >0..10000 可小数（View L1166-1176）
function rcCtxDivisorText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.ctxDivisor !== null ? draft.ctxDivisor : rcNumText(rcLcNum(cfg, 'token_count_estimate_divisor'));
}

function rcCtxDivisorInvalid(draft: RcDraft): boolean {
  const v: string | null = draft.ctxDivisor;
  if (v === null) {
    return false;
  }
  const s: string = v.trim();
  if (s.length === 0) {
    return false;
  }
  const n: number = Number(s);
  return !Number.isFinite(n) || n <= 0 || n > 10000;
}

function rcNumText(v: number | null): string {
  return v === null ? '' : String(v);
}

// 压缩启用 context_compact_config.enabled（View L1188-1197）
function rcCompactChecked(draft: RcDraft, cfg: Record<string, Object> | null): boolean {
  if (draft.compactEnabled !== null) {
    return draft.compactEnabled;
  }
  return rcLcSub(cfg, 'context_compact_config')['enabled'] === true;
}

// 比例 (0,1) 开校验（compact/reserve 共用，Core ctxRatio 同语义）
function rcCtxRatioInvalid(v: string | null): boolean {
  if (v === null) {
    return false;
  }
  const s: string = v.trim();
  if (s.length === 0) {
    return false;
  }
  const n: number = Number(s);
  return !Number.isFinite(n) || n <= 0 || n >= 1;
}

// 压缩阈值比例 compact_threshold_ratio (0,1)（View L1200-1208）
function rcCompactRatioText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.compactRatio !== null ? draft.compactRatio
    : rcNumText(rcLcSubNum(rcLcSub(cfg, 'context_compact_config'), 'compact_threshold_ratio'));
}

function rcCompactRatioInvalid(draft: RcDraft): boolean {
  return rcCtxRatioInvalid(draft.compactRatio);
}

// 保留阈值比例 reserve_threshold_ratio (0,1)（View L1211-1219）
function rcReserveRatioText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.reserveRatio !== null ? draft.reserveRatio
    : rcNumText(rcLcSubNum(rcLcSub(cfg, 'context_compact_config'), 'reserve_threshold_ratio'));
}

function rcReserveRatioInvalid(draft: RcDraft): boolean {
  return rcCtxRatioInvalid(draft.reserveRatio);
}

// 裁剪启用 tool_result_pruning_config.enabled（View L1222-1231）
function rcPruningChecked(draft: RcDraft, cfg: Record<string, Object> | null): boolean {
  if (draft.pruningEnabled !== null) {
    return draft.pruningEnabled;
  }
  return rcLcSub(cfg, 'tool_result_pruning_config')['enabled'] === true;
}

// 裁剪整数校验（Core pruneInts：整数 + 范围）
function rcPruningIntInvalid(v: string | null, lo: number, hi: number): boolean {
  if (v === null) {
    return false;
  }
  const s: string = v.trim();
  if (!/^\d+$/.test(s)) {
    return true;
  }
  const n: number = Number(s);
  return n < lo || n > hi;
}

// 近期保留条数 pruning_recent_n 0..100000（View L1234-1243）
function rcPruningRecentNText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.pruningRecentN !== null ? draft.pruningRecentN
    : rcNumText(rcLcSubNum(rcLcSub(cfg, 'tool_result_pruning_config'), 'pruning_recent_n'));
}

// 旧消息上限 pruning_old_msg_max_bytes 0..1e9（View L1246-1255）
function rcPruningOldMaxText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.pruningOldMax !== null ? draft.pruningOldMax
    : rcNumText(rcLcSubNum(rcLcSub(cfg, 'tool_result_pruning_config'), 'pruning_old_msg_max_bytes'));
}

// 近期消息上限 pruning_recent_msg_max_bytes 0..1e9（View L1258-1267）
function rcPruningRecentMaxText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.pruningRecentMax !== null ? draft.pruningRecentMax
    : rcNumText(rcLcSubNum(rcLcSub(cfg, 'tool_result_pruning_config'), 'pruning_recent_msg_max_bytes'));
}

// offload 保留天数 offload_retention_days 1..3650（View L1270-1279）
function rcOffloadDaysText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.offloadDays !== null ? draft.offloadDays
    : rcNumText(rcLcSubNum(rcLcSub(cfg, 'tool_result_pruning_config'), 'offload_retention_days'));
}

// 裁剪豁免扩展名/工具（View L1296-1309 / L1312-1325；逗号串，join(', ')）
function rcExemptExtText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  if (draft.exemptExt !== null) {
    return draft.exemptExt;
  }
  return arrOf(rcLcSub(cfg, 'tool_result_pruning_config'), 'exempt_file_extensions').join(', ');
}

function rcExemptToolText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  if (draft.exemptTool !== null) {
    return draft.exemptTool;
  }
  return arrOf(rcLcSub(cfg, 'tool_result_pruning_config'), 'exempt_tool_names').join(', ');
}

// 只读形态（l1=false）
function rcCtxNumRoText(cfg: Record<string, Object> | null, key: string): string {
  const n: number | null = rcLcNum(cfg, key);
  return n === null ? '-' : `${n}`;
}

function rcCtxSubNumRoText(cfg: Record<string, Object> | null, sub: string, key: string): string {
  const n: number | null = rcLcSubNum(rcLcSub(cfg, sub), key);
  return n === null ? '-' : `${n}`;
}

function rcCtxBoolRoText(sub: Record<string, Object>, key: string): string {
  return sub[key] === true
    ? t($r('app.string.at_rc_val_on')) : t($r('app.string.at_rc_val_off'));
}

function rcExemptRoText(cfg: Record<string, Object> | null, sub: string, key: string): string {
  const a: Object[] = arrOf(rcLcSub(cfg, sub), key);
  return a.length > 0 ? a.join(', ') : '-';
}

// ctx tab 参袋
export class RcCtxParam {
  l1: boolean = false;
  isDark: boolean = false;
  cfg: Record<string, Object> | null = null;
  draft: RcDraft = new RcDraft();
  onPatch: (f: (d: RcDraft) => void) => void = (_f: (d: RcDraft) => void): void => {};
  onCtxBackendSelect: (index: number) => void = (_index: number): void => {};

  constructor(l1: boolean, isDark: boolean, cfg: Record<string, Object> | null,
    draft: RcDraft, onPatch: (f: (d: RcDraft) => void) => void,
    onCtxBackendSelect: (index: number) => void) {
    this.l1 = l1;
    this.isDark = isDark;
    this.cfg = cfg;
    this.draft = draft;
    this.onPatch = onPatch;
    this.onCtxBackendSelect = onCtxBackendSelect;
  }
}

// ── ctx tab（Web L1142-1330 同布局；light_context_config 嵌套 12 字段）──
@Builder
export function rcCtxTab(p: RcCtxParam) {
  Column({ space: 12 }) {
    // l1=false：L1-only 块提示（Web View L1178-1191 info Alert 同形；
    // 「去设置」按钮不做——App 详情面板无跨页导航能力，文案已指引设置页）
    if (!p.l1) {
      Text(t($r('app.string.at_rc_l1only_alert')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
        .border({ width: 1, color: $r('app.color.line') })
        .padding(8)
        .width('100%')
    }
    // 上下文后端（View L1152-1163：L1 可编辑，L2 只读）
    if (p.l1) {
      rcCfgSelectRow(new RcSelectRowParam(t($r('app.string.at_rc_ctx_backend')),
        t($r('app.string.at_rc_ctx_backend_tip')),
        rcCtxBackendLabels(p.draft, p.cfg),
        rcCtxBackendSelected(p.draft, p.cfg),
        (index: number): void => {
          p.onCtxBackendSelect(index);
        }))
    } else {
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_ctx_backend')),
        t($r('app.string.at_rc_ctx_backend_tip')),
        rcCtxBackendSelected(p.draft, p.cfg), true))
    }
    if (p.l1) {
      // 词元估算除数（>0..10000 可小数）
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_ctx_divisor')),
        t($r('app.string.at_rc_ctx_divisor_tip')),
        rcCtxDivisorText(p.draft, p.cfg), '', rcCtxDivisorInvalid(p.draft), true, 'decimal',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.ctxDivisor = v;
          });
        }))
      // 压缩组 3（context_compact_config）
      rcCfgSwitchRow(new RcSwitchRowParam(t($r('app.string.at_rc_ctx_compact')),
        t($r('app.string.at_rc_ctx_compact_tip')), rcCompactChecked(p.draft, p.cfg), p.isDark,
        (on: boolean): void => {
          p.onPatch((d: RcDraft): void => {
            d.compactEnabled = on;
          });
        }))
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_ctx_compact_ratio')),
        t($r('app.string.at_rc_ctx_compact_ratio_tip')),
        rcCompactRatioText(p.draft, p.cfg), '', rcCompactRatioInvalid(p.draft), true, 'decimal',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.compactRatio = v;
          });
        }))
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_ctx_reserve_ratio')),
        t($r('app.string.at_rc_ctx_reserve_ratio_tip')),
        rcReserveRatioText(p.draft, p.cfg), '', rcReserveRatioInvalid(p.draft), true, 'decimal',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.reserveRatio = v;
          });
        }))
      // 裁剪组（tool_result_pruning_config）
      rcCfgSwitchRow(new RcSwitchRowParam(t($r('app.string.at_rc_ctx_pruning')),
        t($r('app.string.at_rc_ctx_pruning_tip')), rcPruningChecked(p.draft, p.cfg), p.isDark,
        (on: boolean): void => {
          p.onPatch((d: RcDraft): void => {
            d.pruningEnabled = on;
          });
        }))
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_ctx_recent_n')),
        t($r('app.string.at_rc_ctx_recent_n_tip')),
        rcPruningRecentNText(p.draft, p.cfg), '',
        rcPruningIntInvalid(p.draft.pruningRecentN, 0, 100000), true, 'number',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.pruningRecentN = v;
          });
        }))
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_ctx_old_max')),
        t($r('app.string.at_rc_ctx_old_max_tip')),
        rcPruningOldMaxText(p.draft, p.cfg), '',
        rcPruningIntInvalid(p.draft.pruningOldMax, 0, 1000000000), true, 'number',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.pruningOldMax = v;
          });
        }))
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_ctx_recent_max')),
        t($r('app.string.at_rc_ctx_recent_max_tip')),
        rcPruningRecentMaxText(p.draft, p.cfg), '',
        rcPruningIntInvalid(p.draft.pruningRecentMax, 0, 1000000000), true, 'number',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.pruningRecentMax = v;
          });
        }))
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_ctx_offload')),
        t($r('app.string.at_rc_ctx_offload_tip')),
        rcOffloadDaysText(p.draft, p.cfg), '',
        rcPruningIntInvalid(p.draft.offloadDays, 1, 3650), true, 'number',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.offloadDays = v;
          });
        }))
      // 豁免两键（逗号分隔输入，保存时拆数组）
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_ctx_exempt_ext')),
        t($r('app.string.at_rc_ctx_exempt_ext_tip')),
        rcExemptExtText(p.draft, p.cfg), t($r('app.string.at_rc_ctx_exempt_ext_ph')),
        false, true, 'normal',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.exemptExt = v;
          });
        }))
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_ctx_exempt_tool')),
        t($r('app.string.at_rc_ctx_exempt_tool_tip')),
        rcExemptToolText(p.draft, p.cfg), t($r('app.string.at_rc_ctx_exempt_tool_ph')),
        false, true, 'normal',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.exemptTool = v;
          });
        }))
    } else {
      // l1=false 只读分支（值文本行；豁免 mono）
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_ctx_divisor')),
        t($r('app.string.at_rc_ctx_divisor_tip')),
        rcCtxNumRoText(p.cfg, 'token_count_estimate_divisor'), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_ctx_compact')),
        t($r('app.string.at_rc_ctx_compact_tip')),
        rcCtxBoolRoText(rcLcSub(p.cfg, 'context_compact_config'), 'enabled'), false))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_ctx_compact_ratio')),
        t($r('app.string.at_rc_ctx_compact_ratio_tip')),
        rcCtxSubNumRoText(p.cfg, 'context_compact_config', 'compact_threshold_ratio'), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_ctx_reserve_ratio')),
        t($r('app.string.at_rc_ctx_reserve_ratio_tip')),
        rcCtxSubNumRoText(p.cfg, 'context_compact_config', 'reserve_threshold_ratio'), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_ctx_pruning')),
        t($r('app.string.at_rc_ctx_pruning_tip')),
        rcCtxBoolRoText(rcLcSub(p.cfg, 'tool_result_pruning_config'), 'enabled'), false))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_ctx_recent_n')),
        t($r('app.string.at_rc_ctx_recent_n_tip')),
        rcCtxSubNumRoText(p.cfg, 'tool_result_pruning_config', 'pruning_recent_n'), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_ctx_old_max')),
        t($r('app.string.at_rc_ctx_old_max_tip')),
        rcCtxSubNumRoText(p.cfg, 'tool_result_pruning_config', 'pruning_old_msg_max_bytes'), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_ctx_recent_max')),
        t($r('app.string.at_rc_ctx_recent_max_tip')),
        rcCtxSubNumRoText(p.cfg, 'tool_result_pruning_config', 'pruning_recent_msg_max_bytes'), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_ctx_offload')),
        t($r('app.string.at_rc_ctx_offload_tip')),
        rcCtxSubNumRoText(p.cfg, 'tool_result_pruning_config', 'offload_retention_days'), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_ctx_exempt_ext')),
        t($r('app.string.at_rc_ctx_exempt_ext_tip')),
        rcExemptRoText(p.cfg, 'tool_result_pruning_config', 'exempt_file_extensions'), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_ctx_exempt_tool')),
        t($r('app.string.at_rc_ctx_exempt_tool_tip')),
        rcExemptRoText(p.cfg, 'tool_result_pruning_config', 'exempt_tool_names'), true))
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ left: 8, right: 8, top: 8 })
}
