/*
 * LlmTuning.ets —— LLM 调优 10 字段纯逻辑层（1:1 移植 Web 插件
 * frontend/src/lib/llm-tuning.ts，参照源只读；对齐点在各函数注释标注）。
 *
 * 数据面：AgentTeams Controller WorkerSpec / TeamSpec 的 llm* 字段
 * （agentteams-controller/api/v1beta1/types.go；响应顶层 camelCase，
 * workerToResponse 回显，omitempty=未设置不显）。读=GET /workers/{name}
 * /teams/{name}，写=PUT /workers/{name} 字段级 diff（AtTeam.ets）。
 *
 * 归属层级（lib/llm-tuning.ts 头注释同款）：
 *   Worker 覆盖 → 团队默认 → 运行时 env 实际生效值（stream 组两字段）→
 *   QwenPaw registry 兜底。
 * env 层：stream 组两字段无 registry 固定默认，实际值由
 * worker-entrypoint 的 AGENTTEAMS_LLM_STREAM_TIMEOUT_S 兜底（controller
 * 覆写时 hot-apply 进容器 env）——预填正源 = runtime-env 端点实读。
 * 两组语义（1.2.5 源码实读 resource_handler.go / types.go）：
 *   · startup：QwenPaw 启动期读取，改后需重建容器才生效（spec-hash 驱动）。
 *   · stream ：热更新，运行时每次流式请求重读，无需重启（QwenPaw >= 2.2.1）。
 *
 * 值语义（对齐上游指针语义）：PUT 请求 llm* 为 *string——
 *   不传 = 不动；""（空串）= 清除（回退团队/registry 默认）；非空 = 覆盖。
 *   数值须为非负整数或小数。
 *
 * 权限：llm* 全字段 L1-only（checkScopedWorkerUpdate 明确 forbidden
 * 「LLM tuning is a decision-layer field」；L2（含历史 L3 归一）→ 403）。
 *
 * ArkTS 映射（对齐 llm-tuning.ts 类型口径）：
 *   LlmTuningRecord = Record<string, string>（10 键全在场，未设置=空串）
 *   LlmTuningValues = Record<string, string>（部分键；仅收集变化/实读键）
 *   label/unit/group 文案 = string.json 资源引用（Web 为中文源文本 tr 键，
 *   App 侧 i18n 收口；渲染处 t() 解析）。
 */

import { t, tf } from './I18n';

export const LLM_TUNING_GROUP_STARTUP: string = 'startup';
export const LLM_TUNING_GROUP_STREAM: string = 'stream';

export const LLM_TUNING_GROUP_ORDER: string[] = [LLM_TUNING_GROUP_STARTUP, LLM_TUNING_GROUP_STREAM];

// 组标题（对齐 LLM_TUNING_GROUP_LABELS，tr 键同款文案）
export function llmTuningGroupLabel(group: string): string {
  if (group === LLM_TUNING_GROUP_STREAM) {
    return t($r('app.string.at_llm_group_stream'));
  }
  return t($r('app.string.at_llm_group_startup'));
}

// LlmTuningField（对齐 llm-tuning.ts LlmTuningField 接口；可选字段
// unit/registryDefault/envKey 以空串/空值=缺省表达，stream 组无 registry 固定默认）
export class LlmTuningField {
  key: string = '';
  labelRes: Resource = $r('app.string.at_llm_default');
  group: string = LLM_TUNING_GROUP_STARTUP; // 'startup' | 'stream'
  unitRes: Resource | null = null;          // 单位（可选，tr 键同款）
  registryDefault: string = '';             // QwenPaw registry 默认值（上游字段注释）
  envKey: string = '';                      // 运行时 env 变量名（可选）
}

function makeField(key: string, labelRes: Resource, group: string, unitRes: Resource | null,
  registryDefault: string, envKey: string): LlmTuningField {
  const f: LlmTuningField = new LlmTuningField();
  f.key = key;
  f.labelRes = labelRes;
  f.group = group;
  f.unitRes = unitRes;
  f.registryDefault = registryDefault;
  f.envKey = envKey;
  return f;
}

// LLM_TUNING_FIELDS（照抄 llm-tuning.ts LLM_TUNING_FIELDS 十项：
// 键/分组/单位/registry 默认/envKey 逐字段对齐）
export const LLM_TUNING_FIELDS: LlmTuningField[] = [
  makeField('llmMaxRetries', $r('app.string.at_llm_max_retries'), LLM_TUNING_GROUP_STARTUP, null, '3', ''),
  makeField('llmBackoffBase', $r('app.string.at_llm_backoff_base'), LLM_TUNING_GROUP_STARTUP,
    $r('app.string.at_llm_unit_s'), '1', ''),
  makeField('llmBackoffCap', $r('app.string.at_llm_backoff_cap'), LLM_TUNING_GROUP_STARTUP,
    $r('app.string.at_llm_unit_s'), '10', ''),
  makeField('llmMaxConcurrent', $r('app.string.at_llm_max_concurrent'), LLM_TUNING_GROUP_STARTUP, null, '10', ''),
  makeField('llmMaxQpm', $r('app.string.at_llm_max_qpm'), LLM_TUNING_GROUP_STARTUP, null, '600', ''),
  makeField('llmRateLimitPause', $r('app.string.at_llm_rate_limit_pause'), LLM_TUNING_GROUP_STARTUP,
    $r('app.string.at_llm_unit_s'), '5', ''),
  makeField('llmRateLimitJitter', $r('app.string.at_llm_rate_limit_jitter'), LLM_TUNING_GROUP_STARTUP,
    $r('app.string.at_llm_unit_s'), '1', ''),
  makeField('llmAcquireTimeout', $r('app.string.at_llm_acquire_timeout'), LLM_TUNING_GROUP_STARTUP,
    $r('app.string.at_llm_unit_s'), '300', ''),
  makeField('llmStreamFirstContentTimeout', $r('app.string.at_llm_stream_first_content_timeout'),
    LLM_TUNING_GROUP_STREAM, $r('app.string.at_llm_unit_s'), '', 'QWENPAW_LLM_STREAM_FIRST_CONTENT_TIMEOUT'),
  makeField('llmStreamIdleTimeout', $r('app.string.at_llm_stream_idle_timeout'),
    LLM_TUNING_GROUP_STREAM, $r('app.string.at_llm_unit_s'), '', 'QWENPAW_LLM_STREAM_IDLE_TIMEOUT'),
];

// LlmTuningError（对齐 findLlmTuningError 返回形态；label/message 已 t() 解析）
export class LlmTuningError {
  key: string = '';
  label: string = '';
  message: string = '';
}

// RuntimeEnvEntry（runtime-env 端点 env 条目；对齐 Web WorkerRuntimeEnvEntry
// 全字段——masked=服务端已遮蔽（预填链不可用）；sensitive=敏感键（决定
// 「显示明文」复选框呈现）；group=来源分组（服务端字段
// "qwenpaw"|"platform"|"other"，缺失 → 解析层归一 'other'））
export class RuntimeEnvEntry {
  key: string = '';
  value: string = '';
  masked: boolean = false;
  sensitive: boolean = false;
  group: string = '';
}

const NON_NEGATIVE_NUMBER: RegExp = /^\d+(\.\d+)?$/;

// validateLlmTuningValue（对齐 llm-tuning.ts validateLlmTuningValue）：
// 空串合法（= 回退默认）；否则须为非负整数或小数。返回错误文案或 null。
export function validateLlmTuningValue(value: string): string | null {
  const v: string = value.trim();
  if (v.length === 0) {
    return null;
  }
  if (!NON_NEGATIVE_NUMBER.test(v)) {
    return t($r('app.string.at_llm_err_not_number'));
  }
  return null;
}

// pickLlmTuning（对齐 llm-tuning.ts pickLlmTuning）：从 Worker/Team 记录提取
// 全部字段（缺省 / 非字符串 → 空串；omitempty=未设置不显，归一后与「显式空串」同形）。
export function pickLlmTuning(rec: Record<string, Object> | null): Record<string, string> {
  const out: Record<string, string> = {};
  for (const field of LLM_TUNING_FIELDS) {
    const v: Object | undefined = rec === null ? undefined : rec[field.key];
    out[field.key] = typeof v === 'string' ? v as string : '';
  }
  return out;
}

// diffLlmTuning（对齐 llm-tuning.ts diffLlmTuning）：字段级 diff，仅收集发生
// 变化的键；清空（→ ''）同样计入（= 清除覆盖）。
export function diffLlmTuning(current: Record<string, string>, draft: Record<string, string>): Record<string, string> {
  const diff: Record<string, string> = {};
  for (const field of LLM_TUNING_FIELDS) {
    if (draft[field.key] !== current[field.key]) {
      diff[field.key] = draft[field.key];
    }
  }
  return diff;
}

// emptyLlmTuning（对齐 llm-tuning.ts emptyLlmTuning）：空记录（全字段空串）。
export function emptyLlmTuning(): Record<string, string> {
  const out: Record<string, string> = {};
  for (const field of LLM_TUNING_FIELDS) {
    out[field.key] = '';
  }
  return out;
}

// inheritedLlmTuning（对齐 llm-tuning.ts inheritedLlmTuning，Web 为模块私有函数）：
// worker 无覆盖时逐级继承到的值（团队默认 → 运行时 env 实际值 → registry 兜底）。
// envEffective=按字段 key 映射的容器 env 实际值（runtime-env 端点实读；
// 空对象=拉取失败走原三层链）。
function inheritedLlmTuning(team: Record<string, string>, envEffective: Record<string, string>): Record<string, string> {
  const out: Record<string, string> = {};
  for (const field of LLM_TUNING_FIELDS) {
    const env: string = envEffective[field.key] ?? '';
    const reg: string = field.registryDefault;
    out[field.key] = team[field.key] || env || reg || '';
  }
  return out;
}

// resolveEffectiveLlmTuning（对齐 llm-tuning.ts resolveEffectiveLlmTuning）：
// 当前生效值（Worker 覆盖 → 团队默认 → env 实际值 → registry 兜底）=
// worker 此刻实际在用。
export function resolveEffectiveLlmTuning(override: Record<string, string>, team: Record<string, string>,
  envEffective: Record<string, string>): Record<string, string> {
  const inherited: Record<string, string> = inheritedLlmTuning(team, envEffective);
  const out: Record<string, string> = {};
  for (const field of LLM_TUNING_FIELDS) {
    out[field.key] = override[field.key] || inherited[field.key];
  }
  return out;
}

// diffLlmTuningToOverride（对齐 llm-tuning.ts diffLlmTuningToOverride，字段级写 diff）：
//  desired=用户编辑后的显示值；newOverride=(desired===继承值 ? "" : desired)
//  （改回继承值=清除覆盖，不写冗余）；仅收集 newOverride≠当前 worker 覆盖的键。
//  返回键即 PUT body 键（空串=清除；调用方对每键原样写入，见 AtTeam.updateWorker）。
export function diffLlmTuningToOverride(draft: Record<string, string>, team: Record<string, string>,
  override: Record<string, string>, envEffective: Record<string, string>): Record<string, string> {
  const inherited: Record<string, string> = inheritedLlmTuning(team, envEffective);
  const diff: Record<string, string> = {};
  for (const field of LLM_TUNING_FIELDS) {
    const desired: string = draft[field.key] ?? '';
    const newOverride: string = desired === inherited[field.key] ? '' : desired;
    if (newOverride !== (override[field.key] ?? '')) {
      diff[field.key] = newOverride;
    }
  }
  return diff;
}

// findLlmTuningError（对齐 llm-tuning.ts findLlmTuningError）：校验整组，返回
// 第一个非法字段（按字段顺序）；label/message 均已解析为展示文案。
export function findLlmTuningError(draft: Record<string, string>): LlmTuningError | null {
  for (const field of LLM_TUNING_FIELDS) {
    const message: string | null = validateLlmTuningValue(draft[field.key] ?? '');
    if (message !== null) {
      const err: LlmTuningError = new LlmTuningError();
      err.key = field.key;
      err.label = t(field.labelRes);
      err.message = message;
      return err;
    }
  }
  return null;
}

// 字段 label 展示（含单位后缀，对齐 LlmTuningFields.tsx label+unit 拼接）
export function llmTuningFieldLabel(field: LlmTuningField): string {
  const base: string = t(field.labelRes);
  if (field.unitRes !== null) {
    return `${base}（${t(field.unitRes as Resource)}）`;
  }
  return base;
}

// placeholder「默认 {v}」（对齐 LlmTuningFields.tsx tr("默认 {v}")；
// 无 registry 固定默认的 stream 组 = 裸「默认」）
export function llmTuningPlaceholder(field: LlmTuningField): string {
  if (field.registryDefault.length > 0) {
    return tf($r('app.string.at_llm_default_v'), field.registryDefault);
  }
  return t($r('app.string.at_llm_default'));
}

// pickEnvEffective（对齐 WorkerLlmTuningPanel.tsx load 内 envEff 收集逻辑）：
// 按字段 envKey 映射容器 env 实际值；仅取 key 命中、value 非空、未 masked 的条目
// （stream 组预填层；无 envKey 的字段不收集）。
export function pickEnvEffective(entries: RuntimeEnvEntry[]): Record<string, string> {
  const out: Record<string, string> = {};
  for (const field of LLM_TUNING_FIELDS) {
    if (field.envKey.length === 0) {
      continue;
    }
    for (const e of entries) {
      if (e.key === field.envKey && e.value.length > 0 && !e.masked) {
        out[field.key] = e.value;
        break;
      }
    }
  }
  return out;
}
