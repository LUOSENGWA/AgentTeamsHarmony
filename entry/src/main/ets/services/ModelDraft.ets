/*
 * 模型设置草稿纯函数层 —— 1:1 移植 Web 插件（参照源只读）：
 *   - lib/modelDraft.ts（240）：runtime 形态适配 / 回退链去重 / 校验 /
 *     字段开关 / provider 过滤 / patch 构建 / 脏判定；
 *   - crdmanage/modelPanelWiring.ts（107）：团队设置行值 ↔ 弹窗草稿映射
 *     （哨兵组「无 Provider（在服+在用）」/ alias 绑定回填 / 写回映射）；
 *   - lib/modelPickerModel.ts（40）：Provider→Model 两级选择器纯逻辑
 *     （modelOptionsForProvider 空 Provider=全量 / keepModelForProvider
 *     成对不变量）——统一模型弹窗主模型两级选择直接依赖。
 *
 * App 侧适配（其余 1:1）：
 * - runtime 落盘形态 toModelValue 返回 Record<string,string>（ArkTS 无
 *   未标注对象字面量类型；qwenpaw/openclaw={provider,model}，hermes={name,provider}）；
 * - ModelDraft 可选项用 null 哨兵（ArkTS 无 Partial<T>）：fallbacks 空数组
 *   = 无；temperature/maxTokens/stream null = 未设置；
 * - buildLocalProviderOptions 入参 GatewayProviderRow（AtModels 已解析
 *   rawConfigs.modelMapping → .mapping；插件读 LlmProviderLite.rawConfigs?.
 *   modelMapping，同数据）；
 * - 无默认参数（ArkTS 不支持）：features/runtime 由调用方显式传。
 *
 * 纯函数自测留痕（node 跑全过）：
 *   isPathLikeModelName 路径/URL/空格/合法名/空
 *   fromModelValue 字符串/对象/hermes 优先级/跨形兜底/空/非对象
 *   toModelValue qwenpaw/hermes/null 往返
 *   dedupeFallbacks 去重保序/非字符串跳过/上限 3
 *   validateModelDraft 5 错误码 + ok
 *   fieldsFor 三态；filterProviders 空查询同引用/大小写/未命中
 *   modelsForProvider 命中/未选/未知；buildModelPatch 开关关=保留 value
 *     原值、开=取草稿值 + 去重；isDraftDirty trim/去重不产生假脏
 *   providerOfAlias/draftFromRow 三级优先/rowFromDraft 哨兵映射
 *   buildLocalProviderOptions 哨兵首位/通配键剔除/alias 聚合/去重
 *   modelOptionsForProvider 空=全量/未知=全量/命中/空表=全量
 *   keepModelForProvider 保留/清空/空模型
 */

import { objOf } from './JsonUtil';
import { ModelSelectionOption } from './ModelUnion';
import { GatewayProviderRow } from './AtModels';

/** runtime 形态（7 值目录，与插件 WORKER_RUNTIME_OPTIONS 同源；落盘形态差异
 * 仅 hermes = {name,provider}，其余均 {provider,model}）。 */
export type ModelRuntime =
  'qwenpaw' | 'openclaw' | 'hermes' | 'deepseek-harness' | 'openhuman' | 'codex' | 'pi';

/** 归一化模型值（canonical，弹窗内部编辑形态）。 */
export class ModelValue {
  provider: string = '';
  model: string = '';
}

/** Provider 选项（name + 该 provider 下的模型清单）。 */
export class ProviderOption {
  name: string = '';
  models: string[] = [];
}

/** 模型设置草稿（弹窗编辑对象；onSave(patch) 回传同一形状）。 */
export class ModelDraft {
  provider: string = '';
  model: string = '';
  /** 回退模型链（上限 3；未启用回退区 = 空数组）。 */
  fallbacks: string[] = [];
  // null = 未设置（ArkTS 无 Partial/undefined 字段；与插件可选字段同语义）
  temperature: number | null = null;
  maxTokens: number | null = null;
  stream: boolean | null = null;
}

/** 特性开关（入口各自 opt-in；缺省全关 = 不改变入口现状）。 */
export class ModelFeatures {
  advanced: boolean = false;
  fallbacks: boolean = false;
}

/** 回退链硬上限（任务书：最多 3 条）。 */
export const MAX_FALLBACKS: number = 3;

// ── 模型名硬规则 ─────────────────────────────────────────────────
/** 路径 / URL / 含空格 = 不可能是模型名（与 ModelUnion.isPathLikeModel 同口径）。 */
export function isPathLikeModelName(v: string): boolean {
  return v.startsWith('/') || v.indexOf('://') >= 0 || /\s/.test(v);
}

// ── runtime 形态适配（纯函数，入口不感知）────────────────────────
/**
 * 落盘/存储值 → 归一 {provider, model}（canonical）。
 * 兼容 {provider,model}（qwenpaw/openclaw）、{name,provider}（hermes）、
 * 纯字符串（= 仅模型名，provider 空）。空 / 缺字段 → null（不抛）。
 * runtime 仅决定 name/model 字段优先级，跨形兜底（形态漂移仍解析得动）。
 */
export function fromModelValue(value: Object | null, runtime: ModelRuntime): ModelValue | null {
  if (value === null) {
    return null;
  }
  if (typeof value === 'string') {
    const model: string = (value as string).trim();
    if (model.length === 0) {
      return null;
    }
    const out: ModelValue = new ModelValue();
    out.model = model;
    return out;
  }
  if (typeof value !== 'object') {
    return null;
  }
  const o: Record<string, Object> | null = objOf(value);
  if (o === null) {
    return null;
  }
  const rawProvider: Object = o['provider'];
  const provider: string = typeof rawProvider === 'string' ? (rawProvider as string).trim() : '';
  const order: string[] = runtime === 'hermes' ? ['name', 'model'] : ['model', 'name'];
  let model: string = '';
  for (const key of order) {
    const v: Object = o[key];
    if (typeof v === 'string' && (v as string).trim().length > 0) {
      model = (v as string).trim();
      break;
    }
  }
  if (provider.length === 0 && model.length === 0) {
    return null;
  }
  const out: ModelValue = new ModelValue();
  out.provider = provider;
  out.model = model;
  return out;
}

/**
 * 归一值（或任意 fromModelValue 可解析的值）→ runtime 落盘形态。
 * qwenpaw/openclaw → {provider,model}；hermes → {name,provider}。
 * 空 / 缺字段 → null（不抛）。与 fromModelValue 往返一致（见自测）。
 */
export function toModelValue(value: Object | null, runtime: ModelRuntime): Record<string, string> | null {
  const norm: ModelValue | null = fromModelValue(value, 'qwenpaw');
  if (norm === null) {
    return null;
  }
  const out: Record<string, string> = {};
  if (runtime === 'hermes') {
    out['name'] = norm.model;
    out['provider'] = norm.provider;
  } else {
    out['provider'] = norm.provider;
    out['model'] = norm.model;
  }
  return out;
}

// ── 回退链（去重 + 上限，纯函数——可测）──────────────────────────
/** 去重（trim 后按出现序保序）+ 截断到 MAX_FALLBACKS；非字符串项忽略。 */
export function dedupeFallbacks(items: Object[]): string[] {
  const out: string[] = [];
  const seen: Set<string> = new Set<string>();
  for (const it of items) {
    const s: string = typeof it === 'string' ? (it as string).trim() : '';
    if (s.length === 0 || seen.has(s)) {
      continue;
    }
    seen.add(s);
    out.push(s);
    if (out.length >= MAX_FALLBACKS) {
      break;
    }
  }
  return out;
}

// ── 校验（纯函数——可测；错误就地展示，入口不 alert）──────────────
export type ModelDraftErrorCode =
  | 'missing-main'
  | 'invalid-model-name'
  | 'fallback-duplicate'
  | 'too-many-fallbacks'
  | 'fallback-duplicates-main';

export class ModelDraftValidation {
  ok: boolean = true;
  errors: string[] = [];
}

/**
 * 统一校验：主模型必填（missing-main）+ 模型名硬规则（invalid-model-name）+
 * 回退链去重（fallback-duplicate）/ 上限（too-many-fallbacks）/ 不得含主模型
 * （fallback-duplicates-main）。
 */
export function validateModelDraft(draft: ModelDraft): ModelDraftValidation {
  const errors: string[] = [];
  const model: string = draft.model.trim();
  const rawFallbacks: string[] = draft.fallbacks;

  if (model.length === 0) {
    errors.push('missing-main');
  } else if (isPathLikeModelName(model)) {
    errors.push('invalid-model-name');
  }

  const nonEmpty: string[] = [];
  for (const f of rawFallbacks) {
    const s: string = f.trim();
    if (s.length > 0) {
      nonEmpty.push(s);
    }
  }
  const uniqueNonEmpty: string[] = [];
  for (const f of nonEmpty) {
    if (uniqueNonEmpty.indexOf(f) < 0) {
      uniqueNonEmpty.push(f);
    }
  }
  if (uniqueNonEmpty.length !== nonEmpty.length) {
    errors.push('fallback-duplicate');
  }
  if (uniqueNonEmpty.length > MAX_FALLBACKS) {
    errors.push('too-many-fallbacks');
  }
  if (model.length > 0 && nonEmpty.indexOf(model) >= 0) {
    errors.push('fallback-duplicates-main');
  }

  const out: ModelDraftValidation = new ModelDraftValidation();
  out.errors = errors;
  out.ok = errors.length === 0;
  return out;
}

// ── 字段开关（features → 可见区块，纯函数——可测）────────────────
/**
 * features → 可见字段键。主模型恒显；fallbacks / advanced（temperature /
 * maxTokens / stream）按开关。缺省全关（入口未 opt-in 的区块不显示，
 * 不改变入口现状）。
 */
export function fieldsFor(features: ModelFeatures): string[] {
  const fields: string[] = ['main'];
  if (features.fallbacks) {
    fields.push('fallbacks');
  }
  if (features.advanced) {
    fields.push('temperature', 'maxTokens', 'stream');
  }
  return fields;
}

// ── provider 过滤（纯函数——可测）────────────────────────────────
/** 按名字（大小写不敏感子串）过滤 provider 列表；空查询 = 原样返回（同一引用）。 */
export function filterProviders(providers: ProviderOption[], query: string): ProviderOption[] {
  const q: string = (query || '').trim().toLowerCase();
  if (q.length === 0) {
    return providers;
  }
  return providers.filter((p: ProviderOption): boolean => p.name.toLowerCase().includes(q));
}

/** 所选 provider 的模型清单（二级 Select 候选）；未选 / 未知 provider → []。 */
export function modelsForProvider(providers: ProviderOption[], providerName: string): string[] {
  const p: string = (providerName || '').trim();
  if (p.length === 0) {
    return [];
  }
  for (const x of providers) {
    if (x.name === p) {
      return x.models;
    }
  }
  return [];
}

// ── patch 构建（纯函数——可测）───────────────────────────────────
/**
 * 构建回传 onSave 的 patch：主模型 trim、回退链去重；**未启用**的区块
 * （features 未开 = 弹窗没渲染该区块）保留 value 原值——不用弹窗默认值
 * 冲掉入口既有字段（不改变各入口原有行为）。
 */
export function buildModelPatch(draft: ModelDraft, value: ModelDraft, features: ModelFeatures): ModelDraft {
  const patch: ModelDraft = new ModelDraft();
  patch.provider = draft.provider.trim();
  patch.model = draft.model.trim();
  if (features.fallbacks) {
    patch.fallbacks = dedupeFallbacks(draft.fallbacks);
  } else if (value.fallbacks.length > 0) {
    patch.fallbacks = dedupeFallbacks(value.fallbacks);
  }
  if (features.advanced) {
    if (draft.temperature !== null) {
      patch.temperature = draft.temperature;
    }
    if (draft.maxTokens !== null) {
      patch.maxTokens = draft.maxTokens;
    }
    if (draft.stream !== null) {
      patch.stream = draft.stream;
    }
  } else {
    if (value.temperature !== null) {
      patch.temperature = value.temperature;
    }
    if (value.maxTokens !== null) {
      patch.maxTokens = value.maxTokens;
    }
    if (value.stream !== null) {
      patch.stream = value.stream;
    }
  }
  return patch;
}

// patch 归一化键（isDraftDirty 比较用）：键序恒为 provider→model→fallbacks→
// temperature→maxTokens→stream（Record 插入序 = JSON.stringify 序），
// 与插件 JSON.stringify(buildModelPatch(...)) 同语义
function patchKey(draft: ModelDraft, value: ModelDraft, features: ModelFeatures): string {
  const p: Record<string, Object> = {};
  p['provider'] = draft.provider.trim();
  p['model'] = draft.model.trim();
  if (features.fallbacks) {
    p['fallbacks'] = dedupeFallbacks(draft.fallbacks);
  } else if (value.fallbacks.length > 0) {
    p['fallbacks'] = dedupeFallbacks(value.fallbacks);
  }
  if (features.advanced) {
    if (draft.temperature !== null) {
      p['temperature'] = draft.temperature;
    }
    if (draft.maxTokens !== null) {
      p['maxTokens'] = draft.maxTokens;
    }
    if (draft.stream !== null) {
      p['stream'] = draft.stream;
    }
  } else {
    if (value.temperature !== null) {
      p['temperature'] = value.temperature;
    }
    if (value.maxTokens !== null) {
      p['maxTokens'] = value.maxTokens;
    }
    if (value.stream !== null) {
      p['stream'] = value.stream;
    }
  }
  return JSON.stringify(p);
}

/** 草稿相对原值是否有实质变化（两侧同形归一后比较，trim/去重不产生假脏）。 */
export function isDraftDirty(draft: ModelDraft, value: ModelDraft, features: ModelFeatures): boolean {
  return patchKey(draft, value, features) !== patchKey(value, value, features);
}

// ── 团队设置行值 ↔ 弹窗草稿映射（modelPanelWiring.ts 1:1）────────

/** 「无 Provider（在服+在用）」哨兵组名（同时是下拉展示文案；
 * 写回时映射为 alias 绑定 / 空）。不与真实 Higress provider 名冲突。 */
export const LOCAL_PROVIDER: string = '无 Provider（在服 + 在用）';

/** alias → Higress providerName（仅 configured binding；builtin/local → ""）。 */
export function providerOfAlias(gateway: ModelSelectionOption[], model: string): string {
  const m: string = (model || '').trim();
  for (const o of gateway) {
    if (o.alias === m) {
      return o.binding !== null ? o.binding.providerName : '';
    }
  }
  return '';
}

/** 行 / 批量当前值 → 弹窗预填草稿。
 * provider 解析序：已刷 provider（画笔值）> alias 绑定 > 哨兵。 */
export function draftFromRow(model: string | null, provider: string | null,
  gateway: ModelSelectionOption[]): ModelDraft {
  const m: string = (model === null ? '' : model).trim();
  const p: string = (provider === null ? '' : provider).trim();
  const out: ModelDraft = new ModelDraft();
  out.model = m;
  if (p.length > 0) {
    out.provider = p;
  } else {
    const bound: string = providerOfAlias(gateway, m);
    out.provider = bound.length > 0 ? bound : LOCAL_PROVIDER;
  }
  return out;
}

export class ModelRowValue {
  model: string = '';
  provider: string = '';
}

/** 弹窗保存 patch → 行 / 批量写回值。
 * 哨兵 → 所选模型 alias 绑定（无绑定 = ""，PUT 合并语义：provider
 * 不下发 = 不改）；真实 provider 原样透传（成对刷写，同语义）。 */
export function rowFromDraft(patch: ModelDraft, gateway: ModelSelectionOption[]): ModelRowValue {
  const out: ModelRowValue = new ModelRowValue();
  out.model = patch.model.trim();
  const p: string = patch.provider.trim();
  out.provider = p === LOCAL_PROVIDER ? providerOfAlias(gateway, out.model) : p;
  return out;
}

/** 弹窗 Provider 目录：真实 provider（modelMapping 键 + 路由绑定 alias）
 * + 哨兵组（localModels = 原 AutoComplete 候选并集，保原入口自由选能力）。
 * 入参 GatewayProviderRow：.mapping = 已解析 rawConfigs.modelMapping
 * （插件读 LlmProviderLite.rawConfigs?.modelMapping，同数据）。 */
export function buildLocalProviderOptions(providers: GatewayProviderRow[],
  gateway: ModelSelectionOption[], localModels: string[]): ProviderOption[] {
  const byName: Map<string, string[]> = new Map<string, string[]>();
  const push = (p: string, m: string): void => {
    const v: string = (m || '').trim();
    if (p.length === 0 || v.length === 0) {
      return;
    }
    const arr: string[] | undefined = byName.get(p);
    if (arr === undefined) {
      byName.set(p, [v]);
    } else if (arr.indexOf(v) < 0) {
      arr.push(v);
    }
  };
  for (const p of providers) {
    for (const k of Object.keys(p.mapping)) {
      // 通配 / passthrough 键不是具体模型名（与 modelCatalog 同口径）。
      if (k.indexOf('*') >= 0 || k.startsWith('~')) {
        continue;
      }
      push(p.name, k);
    }
  }
  for (const o of gateway) {
    if (o.binding !== null && o.binding.providerName.length > 0) {
      push(o.binding.providerName, o.alias);
    }
  }
  const local: string[] = [];
  for (const m of localModels) {
    const v: string = (m || '').trim();
    if (v.length > 0 && local.indexOf(v) < 0) {
      local.push(v);
    }
  }
  const out: ProviderOption[] = [];
  const sentinel: ProviderOption = new ProviderOption();
  sentinel.name = LOCAL_PROVIDER;
  sentinel.models = local;
  out.push(sentinel);
  byName.forEach((models: string[], name: string): void => {
    const opt: ProviderOption = new ProviderOption();
    opt.name = name;
    opt.models = models;
    out.push(opt);
  });
  return out;
}

// ── Provider→Model 两级选择器纯逻辑（modelPickerModel.ts 1:1）────

/** 所选 Provider 的模型；provider 为空或该 provider 未声明模型表 → 全量去重。
 * （1:1：不做 trim/空值剔除——上游 buildLocalProviderOptions 推送时已 trim。） */
export function modelOptionsForProvider(providers: ProviderOption[], provider: string): string[] {
  const all: string[] = [];
  const seen: Set<string> = new Set<string>();
  for (const p of providers) {
    for (const m of p.models) {
      if (!seen.has(m)) {
        seen.add(m);
        all.push(m);
      }
    }
  }
  if (provider.length === 0) {
    return all;
  }
  let hit: ProviderOption | null = null;
  for (const p of providers) {
    if (p.name === provider) {
      hit = p;
      break;
    }
  }
  if (hit === null || hit.models.length === 0) {
    return all;
  }
  return hit.models;
}

/** 换 Provider 后应保留的模型：不属于新 Provider 的候选 → 清空。 */
export function keepModelForProvider(providers: ProviderOption[], provider: string, model: string): string {
  if (model.length === 0) {
    return '';
  }
  return modelOptionsForProvider(providers, provider).indexOf(model) >= 0 ? model : '';
}
