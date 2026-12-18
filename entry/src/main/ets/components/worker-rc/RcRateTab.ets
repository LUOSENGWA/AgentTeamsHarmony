/*
 * RcRateTab.ets —— 运行配置 rate tab（续自
 * WorkerRcPanel.ets 拆出）：LLM 并发限流 5 键
 * （View L1047-1141；边界 = Core rateInts 表逐键）显示辅助纯函数化
 * + 原 builder 逐字搬出。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import { RcDraft, num } from '../../services/WorkerRc';
import {
  rcCfgTextRow, RcTextRowParam, rcCfgNumRow, RcNumRowParam
} from './RcCfgRows';

function rcCfgNum(cfg: Record<string, Object> | null, key: string): number | null {
  if (cfg === null) {
    return null;
  }
  return num(cfg[key]);
}

function rcNumText(v: number | null): string {
  return v === null ? '' : String(v);
}

// LLM 并发上限 llm_max_concurrent 1..10000（View L1053-1080）
function rcLlmMaxConcurrentText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.llmMaxConcurrent !== null ? draft.llmMaxConcurrent : rcNumText(rcCfgNum(cfg, 'llm_max_concurrent'));
}

// LLM QPM llm_max_qpm 0..1000000，0=不限（View L1084-1111）
function rcLlmMaxQpmText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.llmMaxQpm !== null ? draft.llmMaxQpm : rcNumText(rcCfgNum(cfg, 'llm_max_qpm'));
}

// 限速等待 llm_rate_limit_pause 0..3600（View L1115-1124）
function rcRatePauseText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.rateLimitPause !== null ? draft.rateLimitPause : rcNumText(rcCfgNum(cfg, 'llm_rate_limit_pause'));
}

// 限速抖动 llm_rate_limit_jitter 0..3600（View L1127-1136）
function rcRateJitterText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.rateLimitJitter !== null ? draft.rateLimitJitter : rcNumText(rcCfgNum(cfg, 'llm_rate_limit_jitter'));
}

// 槽位获取超时 llm_acquire_timeout 1..3600（View L1139-1141）
function rcAcquireTimeoutText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.acquireTimeout !== null ? draft.acquireTimeout : rcNumText(rcCfgNum(cfg, 'llm_acquire_timeout'));
}

// rate 5 键校验（Core rateInts：整数 + 范围）
function rcRateInvalid(v: string, lo: number, hi: number): boolean {
  const s: string = v.trim();
  if (!/^\d+$/.test(s)) {
    return true;
  }
  const n: number = Number(s);
  return n < lo || n > hi;
}

// 只读形态（l1=false）：并发/QPM 裸值；pause/jitter/acquire 带 秒
function rcRateConcurrentRoText(cfg: Record<string, Object> | null): string {
  const n: number | null = rcCfgNum(cfg, 'llm_max_concurrent');
  return n === null ? '-' : `${n}`;
}

function rcRateQpmRoText(cfg: Record<string, Object> | null): string {
  const n: number | null = rcCfgNum(cfg, 'llm_max_qpm');
  return n === null ? '-' : `${n}`;
}

function rcRateSecsRoText(cfg: Record<string, Object> | null, key: string): string {
  const n: number | null = rcCfgNum(cfg, key);
  return n === null ? '-' : tf($r('app.string.at_rc_rate_secs_ro'), n);
}

// rate tab 参袋
export class RcRateParam {
  l1: boolean = false;
  isDark: boolean = false;
  cfg: Record<string, Object> | null = null;
  draft: RcDraft = new RcDraft();
  onPatch: (f: (d: RcDraft) => void) => void = (_f: (d: RcDraft) => void): void => {};

  constructor(l1: boolean, isDark: boolean, cfg: Record<string, Object> | null,
    draft: RcDraft, onPatch: (f: (d: RcDraft) => void) => void) {
    this.l1 = l1;
    this.isDark = isDark;
    this.cfg = cfg;
    this.draft = draft;
    this.onPatch = onPatch;
  }
}

// ── rate tab（Web L1047-1141 同布局；5 键全 L1-only）──
@Builder
export function rcRateTab(p: RcRateParam) {
  Column({ space: 12 }) {
    if (p.l1) {
      // 边界 = Web Core rateInts 表逐键（整数 + 范围）
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_rate_concurrent')),
        t($r('app.string.at_rc_rate_concurrent_tip')),
        rcLlmMaxConcurrentText(p.draft, p.cfg), '',
        rcRateInvalid(p.draft.llmMaxConcurrent ?? '', 1, 10000), true, 'number',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.llmMaxConcurrent = v;
          });
        }))
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_rate_qpm')),
        t($r('app.string.at_rc_rate_qpm_tip')),
        rcLlmMaxQpmText(p.draft, p.cfg), '',
        rcRateInvalid(p.draft.llmMaxQpm ?? '', 0, 1000000), true, 'number',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.llmMaxQpm = v;
          });
        }))
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_rate_pause')),
        t($r('app.string.at_rc_rate_pause_tip')),
        rcRatePauseText(p.draft, p.cfg), '',
        rcRateInvalid(p.draft.rateLimitPause ?? '', 0, 3600), true, 'number',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.rateLimitPause = v;
          });
        }))
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_rate_jitter')),
        t($r('app.string.at_rc_rate_jitter_tip')),
        rcRateJitterText(p.draft, p.cfg), '',
        rcRateInvalid(p.draft.rateLimitJitter ?? '', 0, 3600), true, 'number',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.rateLimitJitter = v;
          });
        }))
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_rate_acquire')),
        t($r('app.string.at_rc_rate_acquire_tip')),
        rcAcquireTimeoutText(p.draft, p.cfg), '',
        rcRateInvalid(p.draft.acquireTimeout ?? '', 1, 3600), true, 'number',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.acquireTimeout = v;
          });
        }))
    } else {
      // l1=false：L1-only 块提示（Web View L1083-1096 info Alert 同形；
      // 「去设置」按钮不做——App 详情面板无跨页导航能力，文案已指引设置页）
      Text(t($r('app.string.at_rc_l1only_alert')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
        .border({ width: 1, color: $r('app.color.line') })
        .padding(8)
        .width('100%')
      // l1=false 只读分支：并发/QPM 裸值；pause/jitter/acquire 带 秒
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_rate_concurrent')),
        t($r('app.string.at_rc_rate_concurrent_tip')), rcRateConcurrentRoText(p.cfg), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_rate_qpm')),
        t($r('app.string.at_rc_rate_qpm_tip')), rcRateQpmRoText(p.cfg), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_rate_pause')),
        t($r('app.string.at_rc_rate_pause_tip')), rcRateSecsRoText(p.cfg, 'llm_rate_limit_pause'), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_rate_jitter')),
        t($r('app.string.at_rc_rate_jitter_tip')), rcRateSecsRoText(p.cfg, 'llm_rate_limit_jitter'), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_rate_acquire')),
        t($r('app.string.at_rc_rate_acquire_tip')), rcRateSecsRoText(p.cfg, 'llm_acquire_timeout'), true))
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ left: 8, right: 8, top: 8 })
}
