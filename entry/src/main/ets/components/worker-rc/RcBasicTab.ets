/*
 * RcBasicTab.ets —— 运行配置 basic / retry tab（续自
 * WorkerRcPanel.ets 拆出）：basic 显示辅助（最大迭代
 * 只读 / shell 2 键 / 自动标题 / l1=false 只读形态）+ retry 显示辅助
 * （4 键，Web L966-1046）纯函数化（this.cfg/this.draft → 参袋值），
 * 原 builder 逐字搬出。basicTab 末尾记忆后端只读引用跨域引
 * RcMemTab.rcMemBackendValue（唯一编辑入口 = mem tab，避免双写）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import { recOf, strVal } from '../../services/JsonUtil';
import {
  RcDraft, LoopGates, parseLoop, num, isPosInt, isPosNum
} from '../../services/WorkerRc';
import {
  rcMemBackendValue, rcMemBackendLabels, rcMemBackendSelectedLabel
} from './RcMemTab';
import {
  rcCfgTextRow, RcTextRowParam, rcCfgNumRow, RcNumRowParam,
  rcCfgSwitchRow, RcSwitchRowParam, rcCfgSelectRow, RcSelectRowParam
} from './RcCfgRows';

// 显示辅助（草稿 ?? cfg；TextInput 恒显草稿文本 + 无效红边框——Web
// InputNumber 草稿无效回退显 cfg 值，App 受控重驱会抢用户输入 → 偏差注记）

function rcCfgNum(cfg: Record<string, Object> | null, key: string): number | null {
  if (cfg === null) {
    return null;
  }
  return num(cfg[key]);
}

function rcNumText(v: number | null): string {
  return v === null ? '' : String(v);
}

// 最大迭代（View L289-292 lv.iterationMax ?? num(cfg.max_iters) ?? '-'）：
// 唯一编辑入口 = loop iteration 门，此处只读展示
function rcMaxItersText(cfg: Record<string, Object> | null): string {
  if (cfg === null) {
    return '-';
  }
  const lv: LoopGates = parseLoop(cfg['loop']);
  if (lv.iterationMax !== null) {
    return `${lv.iterationMax}`;
  }
  const n: number | null = num(cfg['max_iters']);
  return n === null ? '-' : `${n}`;
}

// Shell 超时（View L296-310；Core /^\d+$/ 正整数秒，App 无 86400 上限）
function rcShellTimeoutText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.shellTimeout !== null ? draft.shellTimeout : rcNumText(rcCfgNum(cfg, 'shell_command_timeout'));
}

function rcShellTimeoutInvalid(draft: RcDraft): boolean {
  return draft.shellTimeout !== null && !isPosInt(draft.shellTimeout);
}

// Shell 可执行文件（View L314-328；Core trim 非空）
function rcShellExecText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.shellExecutable !== null ? draft.shellExecutable
    : strVal(cfg === null ? undefined : cfg['shell_command_executable'], '');
}

function rcShellExecInvalid(draft: RcDraft): boolean {
  return draft.shellExecutable !== null && draft.shellExecutable.trim().length === 0;
}

// 自动标题（View L333-344；草稿 ?? auto_title_config.enabled === true）
function rcAutoTitleChecked(draft: RcDraft, cfg: Record<string, Object> | null): boolean {
  if (draft.autoTitle !== null) {
    return draft.autoTitle;
  }
  const at: Record<string, Object> | null =
    recOf(cfg === null ? undefined : cfg['auto_title_config']);
  return at !== null && at['enabled'] === true;
}

// 只读形态（l1=false）：Web 各 `{l1 ? <控件> : <span>值</span>` 分支
function rcShellTimeoutRoText(cfg: Record<string, Object> | null): string {
  const n: number | null = rcCfgNum(cfg, 'shell_command_timeout');
  return n === null ? '-' : tf($r('app.string.at_rc_basic_timeout_ro'), n);
}

function rcShellExecRoText(cfg: Record<string, Object> | null): string {
  const s: string = strVal(cfg === null ? undefined : cfg['shell_command_executable'], '');
  return s.length > 0 ? s : t($r('app.string.at_rc_basic_exec_ro'));
}

function rcAutoTitleRoText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return rcAutoTitleChecked(draft, cfg) ? t($r('app.string.at_rc_val_on')) : t($r('app.string.at_rc_val_off'));
}

// ── retry tab 显示辅助 ──

// retryOn Switch 态（草稿 ?? cfg.llm_retry_enabled === true）
function rcRetryOnChecked(draft: RcDraft, cfg: Record<string, Object> | null): boolean {
  if (draft.retryOn !== null) {
    return draft.retryOn;
  }
  return cfg !== null && cfg['llm_retry_enabled'] === true;
}

// Web disabled={retryOn === false}：retryOn = DRAFT 态（null=未动 → 启用，
// 即便 cfg.llm_retry_enabled=false；1:1 对齐 Web，不回退 cfg）
function rcRetryOff(draft: RcDraft): boolean {
  return draft.retryOn === false;
}

function rcMaxRetriesText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.maxRetries !== null ? draft.maxRetries : rcNumText(rcCfgNum(cfg, 'llm_max_retries'));
}

function rcBackoffBaseText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.backoffBase !== null ? draft.backoffBase : rcNumText(rcCfgNum(cfg, 'llm_backoff_base'));
}

function rcBackoffCapText(draft: RcDraft, cfg: Record<string, Object> | null): string {
  return draft.backoffCap !== null ? draft.backoffCap : rcNumText(rcCfgNum(cfg, 'llm_backoff_cap'));
}

// 红边框（仅草稿参与校验；cfg 回退文本天然合法）
function rcMaxRetriesInvalid(draft: RcDraft): boolean {
  return draft.maxRetries !== null && !isPosInt(draft.maxRetries);
}

function rcBackoffBaseInvalid(draft: RcDraft): boolean {
  return draft.backoffBase !== null && !isPosNum(draft.backoffBase);
}

function rcBackoffCapInvalid(draft: RcDraft): boolean {
  return draft.backoffCap !== null && !isPosNum(draft.backoffCap);
}

// basic tab 参袋（l1 门 + 显示值源 + patch 回壳）
export class RcBasicParam {
  l1: boolean = false;
  isDark: boolean = false;
  cfg: Record<string, Object> | null = null;
  draft: RcDraft = new RcDraft();
  onPatch: (f: (d: RcDraft) => void) => void = (_f: (d: RcDraft) => void): void => {};
  // 记忆后端与 mem tab 共用选择器（插件 basic tab 同款可编辑，L2 键）
  onMemBackendSelect: (index: number) => void = (_index: number): void => {};

  constructor(l1: boolean, isDark: boolean, cfg: Record<string, Object> | null,
    draft: RcDraft, onPatch: (f: (d: RcDraft) => void) => void,
    onMemBackendSelect: (index: number) => void) {
    this.l1 = l1;
    this.isDark = isDark;
    this.cfg = cfg;
    this.draft = draft;
    this.onPatch = onPatch;
    this.onMemBackendSelect = onMemBackendSelect;
  }
}

// ── basic tab（Web L274-373 同布局；全 L1-only 键，l1=false 渲染只读值）──
@Builder
export function rcBasicTab(p: RcBasicParam) {
  Column({ space: 12 }) {
    // 最大迭代（只读行；唯一编辑入口 = loop iteration 门）
    rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_basic_iters')),
      t($r('app.string.at_rc_basic_iters_tip')), rcMaxItersText(p.cfg), true))
    if (p.l1) {
      // Shell 超时（1..86400 整数秒，同插件 InputNumber min/max）
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_basic_timeout')),
        t($r('app.string.at_rc_basic_timeout_tip')),
        rcShellTimeoutText(p.draft, p.cfg), '', rcShellTimeoutInvalid(p.draft), true, 'number',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.shellTimeout = v;
          });
        }))
      // Shell 可执行文件（占位「默认（/bin/sh）」）
      rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_basic_exec')),
        t($r('app.string.at_rc_basic_exec_tip')),
        rcShellExecText(p.draft, p.cfg), t($r('app.string.at_rc_basic_exec_ph')),
        rcShellExecInvalid(p.draft), true, 'normal',
        (v: string): void => {
          p.onPatch((d: RcDraft): void => {
            d.shellExecutable = v;
          });
        }))
      // 自动标题
      rcCfgSwitchRow(new RcSwitchRowParam(t($r('app.string.at_rc_basic_title')),
        t($r('app.string.at_rc_basic_title_tip')), rcAutoTitleChecked(p.draft, p.cfg), p.isDark,
        (on: boolean): void => {
          p.onPatch((d: RcDraft): void => {
            d.autoTitle = on;
          });
        }))
    } else {
      // l1=false 只读分支（Web {l1 ? 控件 : 值} 同款）
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_basic_timeout')),
        t($r('app.string.at_rc_basic_timeout_tip')), rcShellTimeoutRoText(p.cfg), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_basic_exec')),
        t($r('app.string.at_rc_basic_exec_tip')), rcShellExecRoText(p.cfg), true))
      rcCfgTextRow(new RcTextRowParam(t($r('app.string.at_rc_basic_title')),
        t($r('app.string.at_rc_basic_title_tip')), rcAutoTitleRoText(p.draft, p.cfg), false))
    }
    // 记忆后端（L2 白名单键；插件 basic tab 为可编辑 Select，与 mem tab 同源）
    rcCfgSelectRow(new RcSelectRowParam(t($r('app.string.at_rc_basic_memref')),
      t($r('app.string.at_rc_basic_memref_tip')),
      rcMemBackendLabels(p.draft, p.cfg),
      rcMemBackendSelectedLabel(p.draft, p.cfg),
      (index: number): void => {
        p.onMemBackendSelect(index);
      }))
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ left: 8, right: 8, top: 8 })
}

// retry tab 参袋（4 键全 L2 白名单，无 l1 门）
export class RcRetryParam {
  isDark: boolean = false;
  cfg: Record<string, Object> | null = null;
  draft: RcDraft = new RcDraft();
  onPatch: (f: (d: RcDraft) => void) => void = (_f: (d: RcDraft) => void): void => {};

  constructor(isDark: boolean, cfg: Record<string, Object> | null,
    draft: RcDraft, onPatch: (f: (d: RcDraft) => void) => void) {
    this.isDark = isDark;
    this.cfg = cfg;
    this.draft = draft;
    this.onPatch = onPatch;
  }
}

// ── retry tab（Web L966-1046 同布局；4 键全 L2 白名单，无 l1 门）──
@Builder
export function rcRetryTab(p: RcRetryParam) {
  Column({ space: 12 }) {
    rcCfgSwitchRow(new RcSwitchRowParam(t($r('app.string.at_rc_retry_on')),
      t($r('app.string.at_rc_retry_on_tip')), rcRetryOnChecked(p.draft, p.cfg), p.isDark,
      (on: boolean): void => {
        p.onPatch((d: RcDraft): void => {
          d.retryOn = on;
        });
      }))
    // 3 输入均 disabled={retryOn === false}（Web 同款；retryOff 同语义）
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_retry_max')),
      t($r('app.string.at_rc_retry_max_tip')),
      rcMaxRetriesText(p.draft, p.cfg), '', rcMaxRetriesInvalid(p.draft), !rcRetryOff(p.draft), 'number',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.maxRetries = v;
        });
      }))
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_retry_base')),
      t($r('app.string.at_rc_retry_base_tip')),
      rcBackoffBaseText(p.draft, p.cfg), '', rcBackoffBaseInvalid(p.draft), !rcRetryOff(p.draft), 'decimal',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.backoffBase = v;
        });
      }))
    rcCfgNumRow(new RcNumRowParam(t($r('app.string.at_rc_retry_cap')),
      t($r('app.string.at_rc_retry_cap_tip')),
      rcBackoffCapText(p.draft, p.cfg), '', rcBackoffCapInvalid(p.draft), !rcRetryOff(p.draft), 'decimal',
      (v: string): void => {
        p.onPatch((d: RcDraft): void => {
          d.backoffCap = v;
        });
      }))
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ left: 8, right: 8, top: 8 })
}
