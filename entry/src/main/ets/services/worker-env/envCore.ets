/*
 * 环境变量面板 · 纯逻辑核（行为保持；
 * 无组件状态、无网络——全部函数为原面板私有方法的逐字搬迁（去 this. 前缀），
 * 判据/正则/i18n 键口径不变；组件层调用结果与原实现逐值相同）。
 *
 * 覆盖：
 * - 流式快捷编辑 HOT 字段（ENV_HOT_FIELDS：stream 组有 envKey 的两字段，
 *   Web HOT_FIELDS 1:1）+ 预填/dirty/invalid/patch 纯核（selftest 旧 vs 新
 *   双跑对照用；组件私有方法保留原实现不重构）
 * - 运行时环境来源分组（RTE_GROUP_ORDER + rteGroupLabel，Web Select
 *   options 1:1）+ 过滤（group 精确 + key 大小写不敏感子串，Web 1:1）
 * - MCP 选择器标签/索引 + 探测/修复门控纯核
 * - HTTP 错误 detail 段提取（'HTTP {code}: {detail}'）+ 探测显式错误码
 *   呈现（403/409/501/503 i18n 映射 + detail 透传）+ 修复失败 detail
 *   （Web httpErrorDetail 1:1）
 */
import { t } from '../I18n';
import { McpServerInfo, probeErrCodeOf, httpStatusOf } from '../AtTeam';
import {
  RuntimeEnvEntry, LlmTuningField, LLM_TUNING_FIELDS, LLM_TUNING_GROUP_STREAM,
  validateLlmTuningValue
} from '../LlmTuning';

// 流式快捷编辑 HOT 字段（Web HOT_FIELDS 1:1：stream 组有 envKey 的两字段）
export const ENV_HOT_FIELDS: LlmTuningField[] = [];
for (const f of LLM_TUNING_FIELDS) {
  if (f.group === LLM_TUNING_GROUP_STREAM && f.envKey.length > 0) {
    ENV_HOT_FIELDS.push(f);
  }
}

// 运行时环境来源分组过滤序（Web Select options 1:1）
export const RTE_GROUP_ORDER: string[] = ['all', 'qwenpaw', 'platform', 'other'];

// 分组标签（Web options label 1:1）
export function rteGroupLabel(g: string): string {
  if (g === 'qwenpaw') {
    return t($r('app.string.at_env_rte_group_qwenpaw'));
  }
  if (g === 'platform') {
    return t($r('app.string.at_env_rte_group_platform'));
  }
  if (g === 'other') {
    return t($r('app.string.at_env_rte_group_other'));
  }
  return t($r('app.string.common_all'));
}

// 'HTTP {code}: {detail}' 取 detail（mutate/detailOf 归一格式）；无 detail
// = 空（只呈现映射文案）。
// 命名注：由 httpDetailOf 改名 httpDetailMsgOf——
// services/HttpErrorText.ets 既有 httpDetailOf(resp: http.HttpResponse)（FastAPI
// detail 解析族）保持不变，改名消除同形同名双定义。
export function httpDetailMsgOf(e: Error): string {
  const msg: string = e.message;
  const idx: number = msg.indexOf('HTTP ');
  if (idx < 0) {
    return '';
  }
  const rest: string = msg.slice(idx + 5).trim();
  const ci: number = rest.indexOf(':');
  if (ci < 0) {
    return '';
  }
  return rest.slice(ci + 1).trim();
}

// 显式错误码呈现（Web httpErrorStatus + httpErrorDetail 同语义，App 为
// 超集：403/409/501/503 中文映射 + 服务端 detail 照实透传，不吞）
export function probeErrTextOf(e: Error): string {
  const code: number = probeErrCodeOf(e);
  const base: string =
    code === 403 ? t($r('app.string.at_env_probe_403'))
      : code === 409 ? t($r('app.string.at_env_probe_409'))
              : code === 501 ? t($r('app.string.at_env_probe_501'))
              : code === 503 ? t($r('app.string.at_env_probe_503'))
                : t($r('app.string.at_env_probe_failed'));
  const detail: string = httpDetailMsgOf(e);
  return detail.length > 0 ? `${base}：${detail}` : base;
}

// Web `httpErrorDetail(e) || String(st ?? "")` 1:1：detail 段，否则状态码
export function repairErrDetailOf(e: Error): string {
  const detail: string = httpDetailMsgOf(e);
  if (detail.length > 0) {
    return detail;
  }
  const st: number = httpStatusOf(e);
  return st > 0 ? String(st) : e.message;
}

// Web sameMap 同款（键排序 + 逐键比；值空串归一）
export function envMapsEqualOf(a: Record<string, string>, b: Record<string, string>): boolean {
  const ka: string[] = Object.keys(a).sort();
  const kb: string[] = Object.keys(b).sort();
  if (ka.length !== kb.length) {
    return false;
  }
  for (let i = 0; i < ka.length; i++) {
    if (ka[i] !== kb[i]) {
      return false;
    }
    if ((a[ka[i]] ?? '') !== (b[kb[i]] ?? '')) {
      return false;
    }
  }
  return true;
}

// Web 过滤 1:1：group 精确 + key 大小写不敏感子串
export function rteFilteredOf(query: string, group: string, entries: RuntimeEnvEntry[]): RuntimeEnvEntry[] {
  const q: string = query.trim().toLowerCase();
  const out: RuntimeEnvEntry[] = [];
  for (const e of entries) {
    if (group !== 'all' && e.group !== group) {
      continue;
    }
    if (q.length > 0 && e.key.toLowerCase().indexOf(q) < 0) {
      continue;
    }
    out.push(e);
  }
  return out;
}

// MCP 选择器选项标签（Web `name + (transport ? ' · ' + transport)` 同款）
export function mcpLabelOf(m: McpServerInfo): string {
  return m.transport.length > 0 ? `${m.name} · ${m.transport}` : m.name;
}

// MCP 选择器当前索引（按 name 命中；未命中 = 0）
export function mcpSelIndexOf(list: McpServerInfo[], sel: string): number {
  for (let i = 0; i < list.length; i++) {
    if (list[i].name === sel) {
      return i;
    }
  }
  return 0;
}

// 模型探测门（Web `!worker.model || (probeBusy 他路 busy)` 1:1）
export function modelProbeEnabledOf(model: string, probeBusy: string): boolean {
  return model.length > 0 && probeBusy !== 'mcp';
}

export function mcpProbeEnabledOf(listLen: number, probeBusy: string): boolean {
  return listLen > 0 && probeBusy !== 'model';
}

// 修复网关授权门（Web `disabled={!worker.model}` 1:1；busy 期标签切换 + 重入门）
export function repairEnabledOf(model: string, authBusy: boolean): boolean {
  return model.length > 0 && !authBusy;
}

// ── 流式超时快捷编辑纯核（组件 StreamTimeoutQuickEdit 私有方法保留原
//    实现；此处供 selftest 11 旧 vs 新真实执行对照）──────────────────────

// Web load 预填 1:1：HOT 字段按 key 取 envEff 值（?? ''）
export function streamPrefillOf(envEff: Record<string, string>): Record<string, string> {
  const next: Record<string, string> = {};
  for (const f of ENV_HOT_FIELDS) {
    next[f.key] = envEff[f.key] ?? '';
  }
  return next;
}

// Web dirty 1:1（任一 HOT 字段 ≠ 基线）
export function streamDirtyOf(values: Record<string, string>, baseline: Record<string, string>): boolean {
  for (const f of ENV_HOT_FIELDS) {
    if ((values[f.key] ?? '') !== (baseline[f.key] ?? '')) {
      return true;
    }
  }
  return false;
}

// Web invalid 1:1（按字段序取首个非法）
export function streamInvalidOf(values: Record<string, string>): string | null {
  for (const f of ENV_HOT_FIELDS) {
    const err: string | null = validateLlmTuningValue(values[f.key] ?? '');
    if (err !== null) {
      return err;
    }
  }
  return null;
}

// Web save patch 1:1（两键 trim）
export function streamPatchOf(values: Record<string, string>): Record<string, string> {
  const patch: Record<string, string> = {};
  for (const f of ENV_HOT_FIELDS) {
    patch[f.key] = (values[f.key] ?? '').trim();
  }
  return patch;
}
