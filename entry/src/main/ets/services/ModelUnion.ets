/*
 * 模型并集共享层 —— 1:1 移植 Web 插件 frontend/src/modelUnion.ts + modelCatalog.ts
 * （参照源只读；语义对齐点在各函数注释标注）。
 *
 * 候选 = SGLang 在服 ∪ 在用模型（Worker/Manager 已用）∪ 网关 alias（configured+builtin），
 * 去重 + 剔除路径形态值（「/models」历史缺陷硬规则：候选列表自身被污染时也必须拦得住）。
 *
 * 数据源（加载器 loadModelUnion）：
 * - SGLang 在服：GET /sglang/models（AtLocalDispatch 分发到 AtLocalOps.handleSglangModels；
 *   404 = 模块未启用 → 空列表，自由输入降级）
 * - 网关 alias：AtModels.fetchGateway（console 源优先，回退 controller 目录；
 *   source=none = 无 Console 会话/版本过旧 → null 正常降级，与 Web 同路径）
 *
 * 纯函数（isPathLikeModel / validateModelValue / mergeModelCandidates /
 * buildModelSelectionOptions / buildModelOptionGroups）无副作用可单测；
 * 加载器失败一律降级不抛（SGLang 失败→空列表；网关失败/无会话→null 平铺）。
 */

import { http } from '@kit.NetworkKit';
import { t, tf } from './I18n';
import { doAtRequest, okOf, jsonOf } from './ConnectionService';
import { AtConnection } from './ConnectionStore';
import { strArrOf } from './JsonUtil';
import { GatewayLoadResult, GatewayRouteRow, GatewayProviderRow, fetchGateway } from './AtModels';

// ---------- 类型（对齐 modelUnion.ts ModelVerdict / modelCatalog.ts ModelBindingLite·ModelSelectionOption） ----------

export class ModelVerdict {
  // 'ok' | 'warn' | 'error'
  level: string = 'ok';
  // warn 细分：'list'=不在在服列表；'nocands'=候选列表不可用（未校验）；''=无
  reason: string = '';
}

// modelCatalog.ts ModelBindingLite（App 侧字段名 alias 对齐 Web requestModelAlias 语义）
export class ModelBindingLite {
  alias: string = '';
  routeName: string = '';
  providerName: string = '';
  targetModel: string = '';
  available: boolean = false;
  conflict: boolean = false;
  passthrough: boolean = false;
}

export class ModelSelectionOption {
  alias: string = '';
  // 'configured' | 'builtin'
  kind: string = 'builtin';
  binding: ModelBindingLite | null = null;
}

// 组内选项（label 空 = 与 value 同显；configured 组带 `alias → routeName/targetModel`）
export class ModelGroupOption {
  value: string = '';
  label: string = '';
}

export class ModelOptionGroup {
  value: string = '';
  label: string = '';
  options: ModelGroupOption[] = [];
}

// modelUnion.ts ModelUnionState（App 侧无 React refetch 回调——页面按需重调 loadModelUnion）。
// options 约定：空数组 = 平铺模式（网关 alias 层不可用，消费方直接渲染 candidates，
// 对齐 Web 平铺列表分支）；非空 = 分组渲染（configured/builtin/local 至多三组）。
export class ModelUnionState {
  // 平铺候选（路径形态已剔除）——validateModelValue 用
  candidates: string[] = [];
  options: ModelOptionGroup[] = [];
  // 网关 alias 层可用（Higress Console 会话持有且解析出 alias）
  gatewayAvailable: boolean = false;
  // 网关 alias 拉取是否完成（false = 仍在加载，校验提示不显示）
  gatewayLoaded: boolean = false;
  // 网关原始选项（含 alias→binding.providerName）——模型候选按 Provider 分组/回填用
  // （Web ModelEditModal pickerProviders / providerForModel 同源数据）
  gatewayOptions: ModelSelectionOption[] = [];
  // 网关 LLM Provider 名列表（顺序 = Console providers 顺序；无会话 = 空）
  providerNames: string[] = [];
  // 网关 LLM Provider 行（.mapping = rawConfigs.modelMapping 已解析）——
  // 统一模型弹窗 Provider 目录数据源（buildLocalProviderOptions 1:1 插件
  // providers 入参；controller 只读目录源无 providers → 空）
  gatewayProviders: GatewayProviderRow[] = [];
}

// AgentTeams v1.2.0 内置请求模型 alias（16 个，照抄 modelCatalog.ts BUILTIN_MODEL_ALIASES，
// 对齐 controller generator.go）。选择内置 alias 只是命名请求模型；
// 实际转发仍需匹配的路由映射。
export const BUILTIN_MODEL_ALIASES: string[] = [
  'gpt-5.4',
  'gpt-5.3-codex',
  'gpt-5-mini',
  'gpt-5-nano',
  'claude-opus-4-6',
  'claude-sonnet-4-6',
  'claude-haiku-4-5',
  'qwen3.6-plus',
  'qwen3.5-plus',
  'deepseek-chat',
  'deepseek-reasoner',
  'kimi-k2.5',
  'glm-5',
  'MiniMax-M2.7',
  'MiniMax-M2.7-highspeed',
  'MiniMax-M2.5',
];

// ---------- 纯函数（modelUnion.ts 同名函数 1:1） ----------

// 纯函数自测留痕（node 跑 19 断言全过）：
//   isPathLikeModel: '/models'→true、'http://x/y'→true、'my model'→true、
//     'gpt-5.4'→false、'qwen3.6-plus'→false、''→false
//   validateModelValue: ('',[])→ok、('  ',[a])→ok（空白=留空）、('/models',[])→error、
//     ('https://x',[a])→error、('foo',[a,b])→warn:list、('a',[a,b])→ok、('foo',[])→warn:nocands
//   mergeModelCandidates: ([a,b],[b,c],null)→[a,b,c]、([a,/models],[ a ,],null)→[a]、
//     ([s1],[u1],[g1,s1])→[s1,u1,g1]（网关 alias 同值去重）、全路径形态→[]

// 路径/URL/带空格形态 = 模型名不可能是的（models 历史缺陷硬规则，恒生效）
export function isPathLikeModel(v: string): boolean {
  return v.startsWith('/') || v.indexOf('://') >= 0 || /\s/.test(v);
}

// model 字段写前校验（各入口共用）。留空 = 显式「跟随集群默认」（ok）
export function validateModelValue(raw: string, candidates: string[]): ModelVerdict {
  const v: string = (raw || '').trim();
  const out: ModelVerdict = new ModelVerdict();
  if (v.length === 0) {
    out.level = 'ok';
    return out;
  }
  if (isPathLikeModel(v)) {
    out.level = 'error';
    return out;
  }
  if (candidates.length > 0 && candidates.indexOf(v) < 0) {
    out.level = 'warn';
    out.reason = 'list';
    return out;
  }
  if (candidates.length === 0) {
    out.level = 'warn';
    out.reason = 'nocands';
    return out;
  }
  out.level = 'ok';
  return out;
}

// 校验文案（modelUnion.ts modelVerdictText 同文；tr 由本应用 I18n t/tf 承担）
export function modelVerdictText(v: ModelVerdict, value: string, candidates: string[]): string {
  if (v.level === 'error') {
    return t($r('app.string.at_model_verdict_path'));
  }
  if (v.level === 'warn' && v.reason === 'list') {
    const shown: string = candidates.slice(0, 8).join(', ') + (candidates.length > 8 ? '…' : '');
    return tf($r('app.string.at_model_verdict_not_in_list'), shown);
  }
  if (v.level === 'warn' && v.reason === 'nocands') {
    return t($r('app.string.at_model_verdict_no_cands'));
  }
  if ((value || '').trim().length === 0) {
    return t($r('app.string.at_model_verdict_blank_ok'));
  }
  return t($r('app.string.at_model_verdict_hit'));
}

// 合并候选（纯函数——可测）：SGLang ∪ 在用 ∪ 网关 alias，去重 + 剔除路径形态。
// 网关 alias（configured+builtin）同为合法 model 值（经网关路由转发）——
// 入候选，写前校验不误报「不在在服列表」
export function mergeModelCandidates(sglangModels: string[], usedModels: string[],
  gatewayOpts: ModelSelectionOption[] | null): string[] {
  const seen: Set<string> = new Set<string>();
  const out: string[] = [];
  const push = (m: string): void => {
    const v: string = (m || '').trim();
    if (v.length === 0 || isPathLikeModel(v)) {
      return;
    }
    if (!seen.has(v)) {
      seen.add(v);
      out.push(v);
    }
  };
  for (const m of sglangModels) {
    push(m);
  }
  for (const m of usedModels) {
    push(m);
  }
  if (gatewayOpts !== null) {
    for (const o of gatewayOpts) {
      push(o.alias);
    }
  }
  return out;
}

// provider-first：模型 / Provider 失配判定（modelUnion.ts providerModelMismatch 1:1，
// 纯函数——可测（node 跑 6 断言全过）：
// model 是 configured alias 且其 binding 的 Provider ≠ 所选 provider → true
// （UI 仅提示、不阻塞保存——实际转发以 Provider 为准）；
// 在服模型 / builtin alias 不属于任何网关 Provider → false；任一为空 → false。
export function providerModelMismatch(gatewayOptions: ModelSelectionOption[],
  model: string, provider: string): boolean {
  const m: string = (model || '').trim();
  const p: string = (provider || '').trim();
  if (m.length === 0 || p.length === 0) {
    return false;
  }
  const boundProviders: string[] = [];
  for (const o of gatewayOptions) {
    if (o.alias === m && o.kind === 'configured' && o.binding !== null) {
      boundProviders.push(o.binding.providerName);
    }
  }
  if (boundProviders.length === 0) {
    return false;
  }
  return !boundProviders.includes(p);
}

// alias → Higress providerName（modelUnion.ts:179-185 providerForModel 1:1，纯函数）。
// Worker/Manager CR 的 model 是请求 alias，真正转发由 modelProvider（APIG Model API
// 名）决定；列表投影丢 modelProvider 时用它推导基线（StandaloneWorkerModels 同款）。
export function providerForModel(options: ModelSelectionOption[], model: string): string {
  const m: string = (model || '').trim();
  for (const o of options) {
    if (o.alias === m && o.binding !== null) {
      return o.binding.providerName;
    }
  }
  return '';
}

// provider-first：按所选 Provider 过滤模型候选分组（modelUnion.ts:198-243
// filterModelOptionsByProvider 分组分支 1:1，纯函数——可测）。
// App 约定 options 只走分组形态（ModelUnionState.options：空数组 = 平铺模式，
// 此时无组可滤，调用方直接渲染 candidates），故只移植分组分支：
// - provider 为空 → 原样返回（跟随默认，不过滤）；
// - provider 非空 → Higress alias 组只保留 binding.providerName 为该 provider
//   的 alias；「在服+在用」（local，不属于任何网关 Provider）恒保留。
export function filterModelOptionGroups(groups: ModelOptionGroup[],
  gatewayOptions: ModelSelectionOption[], provider: string): ModelOptionGroup[] {
  const p: string = (provider || '').trim();
  if (p.length === 0) {
    return groups;
  }
  const allowed: Set<string> = new Set<string>();
  for (const o of gatewayOptions) {
    if (o.binding !== null && o.binding.providerName === p) {
      allowed.add(o.alias);
    }
  }
  const out: ModelOptionGroup[] = [];
  for (const g of groups) {
    if (g.value === 'local') {
      out.push(g);
      continue;
    }
    const kept: ModelGroupOption[] = [];
    for (const o of g.options) {
      if (allowed.has(o.value)) {
        kept.push(o);
      }
    }
    if (kept.length > 0) {
      const ng: ModelOptionGroup = new ModelOptionGroup();
      ng.value = g.value;
      ng.label = g.label;
      ng.options = kept;
      out.push(ng);
    }
  }
  return out;
}

// 下拉分组（纯函数——可测）：网关 alias 层可用时三组
// （configured「Higress alias（路由可解析）」/ builtin「Higress 内置 alias（需配路由映射）」/
// local「在服+在用」= candidates 去掉 alias 集）；不可用 = 空数组（平铺，见 ModelUnionState 约定）
export function buildModelOptionGroups(candidates: string[],
  gatewayOpts: ModelSelectionOption[] | null): ModelOptionGroup[] {
  if (gatewayOpts === null || gatewayOpts.length === 0) {
    return [];
  }
  const aliasSet: Set<string> = new Set<string>();
  for (const o of gatewayOpts) {
    aliasSet.add(o.alias);
  }
  const rest: string[] = [];
  for (const m of candidates) {
    if (!aliasSet.has(m)) {
      rest.push(m);
    }
  }
  const configured: ModelSelectionOption[] = [];
  const builtin: ModelSelectionOption[] = [];
  for (const o of gatewayOpts) {
    if (o.kind === 'configured') {
      configured.push(o);
    } else {
      builtin.push(o);
    }
  }
  const groups: ModelOptionGroup[] = [];
  if (configured.length > 0) {
    const g: ModelOptionGroup = new ModelOptionGroup();
    g.value = 'gateway-configured';
    g.label = t($r('app.string.at_model_group_configured'));
    for (const o of configured) {
      const opt: ModelGroupOption = new ModelGroupOption();
      opt.value = o.alias;
      if (o.binding !== null && o.binding.routeName.length > 0) {
        opt.label = `${o.alias} → ${o.binding.routeName}/${o.binding.targetModel}`;
      } else {
        opt.label = o.alias;
      }
      g.options.push(opt);
    }
    groups.push(g);
  }
  if (builtin.length > 0) {
    const g: ModelOptionGroup = new ModelOptionGroup();
    g.value = 'gateway-builtin';
    g.label = t($r('app.string.at_model_group_builtin'));
    for (const o of builtin) {
      const opt: ModelGroupOption = new ModelGroupOption();
      opt.value = o.alias;
      g.options.push(opt);
    }
    groups.push(g);
  }
  if (rest.length > 0) {
    const g: ModelOptionGroup = new ModelOptionGroup();
    g.value = 'local';
    g.label = t($r('app.string.at_model_group_local'));
    for (const m of rest) {
      const opt: ModelGroupOption = new ModelGroupOption();
      opt.value = m;
      g.options.push(opt);
    }
    groups.push(g);
  }
  return groups;
}

// ---------- 网关 alias 目录（modelCatalog.ts 移植；App 侧数据 = AtModels 已解析行） ----------

// （历史缺陷：Higress Console 建的自定义模型 alias 漏收）精确匹配 predicate 的
// matchType 有两种写法——上游 Web 建路由写 EXACT，Higress Console 原生写 EQUAL；
// 两种都收（严格放宽，PRE=前缀另路），对齐 modelCatalog.ts isExactMatchType
function isExactMatchType(matchType: string): boolean {
  return matchType === 'EXACT' || matchType === 'EQUAL';
}

// 通配 pattern 匹配（modelCatalog.ts matchesPattern 同款：转义正则特殊字符后
// 把 \* 还原为 .*，整串锚定匹配）
function matchesPattern(value: string, pattern: string): boolean {
  if (pattern.indexOf('*') < 0) {
    return value === pattern;
  }
  const escaped: string = pattern.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const expression: string = `^${escaped.replace(/\\\*/g, '.*')}$`;
  return new RegExp(expression).test(value);
}

// 路由是否匹配该 alias（无 predicate = 全收；PRE = 前缀；其余 = pattern 匹配）
function routeMatchesAlias(route: GatewayRouteRow, alias: string): boolean {
  if (route.predicates.length === 0) {
    return true;
  }
  for (const predicate of route.predicates) {
    const value: string = predicate.matchValue.trim();
    if (value.length === 0) {
      continue;
    }
    if (predicate.matchType === 'PRE') {
      const prefix: string = value.replace(/\*+$/, '');
      if (prefix.length > 0 && alias.startsWith(prefix)) {
        return true;
      }
      continue;
    }
    if (matchesPattern(alias, value)) {
      return true;
    }
  }
  return false;
}

class ResolvedTarget {
  target: string = '';
  passthrough: boolean = false;
}

// Higress ai-proxy / model-mapper 语义（modelCatalog.ts resolveTargetModel 同款）：
// 精确 key 优先于通配 key；无映射 = 原样转发（passthrough）；目标空串 = passthrough；
// 有映射但无匹配 key = 无目标（请求失败）
function resolveTargetModel(mapping: Record<string, string> | null, alias: string): ResolvedTarget {
  const out: ResolvedTarget = new ResolvedTarget();
  if (mapping === null) {
    out.target = alias;
    out.passthrough = true;
    return out;
  }
  const keys: string[] = Object.keys(mapping);
  if (keys.indexOf(alias) >= 0) {
    const trimmed: string = mapping[alias].trim();
    out.target = trimmed.length > 0 ? trimmed : alias;
    out.passthrough = trimmed.length === 0;
    return out;
  }
  let matched: string | null = null;
  for (const p of keys) {
    if (matchesPattern(alias, p)) {
      matched = p;
      break;
    }
  }
  if (matched !== null) {
    const trimmed: string = mapping[matched].trim();
    out.target = trimmed.length > 0 ? trimmed : alias;
    out.passthrough = trimmed.length === 0;
    return out;
  }
  out.target = '';
  out.passthrough = false;
  return out;
}

// alias 三处并集（modelCatalog.ts collectAllAliases 同源）：
// route predicate（EXACT/EQUAL）∪ route upstream modelMapping 键 ∪ provider mapping 键；
// 含 * 或以 ~ 开头的值不是精确 alias，不收
function collectAllAliases(routes: GatewayRouteRow[], providers: GatewayProviderRow[]): Set<string> {
  const aliases: Set<string> = new Set<string>();
  for (const route of routes) {
    for (const upstream of route.upstreams) {
      for (const key of Object.keys(upstream.mapping)) {
        if (key.length > 0 && key.indexOf('*') < 0 && !key.startsWith('~')) {
          aliases.add(key);
        }
      }
    }
    for (const predicate of route.predicates) {
      if (isExactMatchType(predicate.matchType)) {
        const alias: string = predicate.matchValue.trim();
        if (alias.length > 0 && alias.indexOf('*') < 0 && !alias.startsWith('~')) {
          aliases.add(alias);
        }
      }
    }
  }
  for (const provider of providers) {
    for (const key of Object.keys(provider.mapping)) {
      if (key.length > 0 && key.indexOf('*') < 0 && !key.startsWith('~')) {
        aliases.add(key);
      }
    }
  }
  return aliases;
}

// 绑定解析（modelCatalog.ts buildModelBindings 同款流程）：
// 逐 route × upstream 解析 → 去重（alias⊕route⊕provider）→ 同 alias 已有可用绑定丢不可解析行
// → 冲突标记（同 alias 绑到 >1 不同 route/provider，供 UI 展示不阻断）→ 请求 alias 兜底行
function buildModelBindings(aliases: string[], routes: GatewayRouteRow[],
  providers: GatewayProviderRow[]): ModelBindingLite[] {
  const providersByName: Map<string, GatewayProviderRow> = new Map<string, GatewayProviderRow>();
  for (const p of providers) {
    providersByName.set(p.name, p);
  }
  const allAliases: string[] = [];
  for (const a of collectAllAliases(routes, providers)) {
    allAliases.push(a);
  }
  const seen: Set<string> = new Set<string>();
  let bindings: ModelBindingLite[] = [];
  for (const route of routes) {
    const routeAliases: string[] = [];
    for (const a of allAliases) {
      if (routeMatchesAlias(route, a)) {
        routeAliases.push(a);
      }
    }
    for (const upstream of route.upstreams) {
      const provider: GatewayProviderRow | null = providersByName.has(upstream.provider)
        ? providersByName.get(upstream.provider) as GatewayProviderRow : null;
      for (const requestModelAlias of routeAliases) {
        const hasRouteMapping: boolean = Object.keys(upstream.mapping).length > 0;
        // provider 级 mapping（ai-proxy 用请求模型名做 key，provider-only mapping 也必须可选）
        const providerMapping: Record<string, string> | null =
          provider !== null && Object.keys(provider.mapping).length > 0 ? provider.mapping : null;
        // route 级 mapping 优先，回退 provider 级
        const mapping: Record<string, string> | null =
          hasRouteMapping ? upstream.mapping : providerMapping;
        const resolved: ResolvedTarget = resolveTargetModel(mapping, requestModelAlias);
        const targetModel: string = resolved.passthrough ? requestModelAlias : resolved.target;
        const isPassthrough: boolean = resolved.passthrough && !hasRouteMapping &&
          route.predicates.length === 0;
        const binding: ModelBindingLite = new ModelBindingLite();
        binding.alias = requestModelAlias;
        binding.routeName = route.name;
        binding.providerName = upstream.provider;
        binding.targetModel = targetModel;
        binding.available = !isPassthrough && provider !== null && targetModel.length > 0;
        binding.passthrough = isPassthrough;
        const key: string = `${binding.alias}\u0000${binding.routeName}\u0000${binding.providerName}`;
        if (seen.has(key)) {
          continue;
        }
        seen.add(key);
        bindings.push(binding);
      }
    }
  }
  const availableAliases: Set<string> = new Set<string>();
  for (const b of bindings) {
    if (b.available) {
      availableAliases.add(b.alias);
    }
  }
  const kept: ModelBindingLite[] = [];
  for (const b of bindings) {
    if (b.available || !availableAliases.has(b.alias)) {
      kept.push(b);
    }
  }
  bindings = kept;
  const aliasCount: Map<string, number> = new Map<string, number>();
  for (const b of bindings) {
    if (!b.conflict) {
      const cur: number = aliasCount.has(b.alias) ? aliasCount.get(b.alias) as number : 0;
      aliasCount.set(b.alias, cur + 1);
    }
  }
  for (const b of bindings) {
    const count: number = aliasCount.has(b.alias) ? aliasCount.get(b.alias) as number : 0;
    b.conflict = count > 1;
  }
  const requested: Set<string> = new Set<string>();
  for (const a of aliases) {
    const v: string = a.trim();
    if (v.length > 0) {
      requested.add(v);
    }
  }
  for (const requestModelAlias of requested) {
    let found: boolean = false;
    for (const b of bindings) {
      if (b.alias === requestModelAlias) {
        found = true;
        break;
      }
    }
    if (!found) {
      const b: ModelBindingLite = new ModelBindingLite();
      b.alias = requestModelAlias;
      b.available = false;
      bindings.push(b);
    }
  }
  bindings.sort((l: ModelBindingLite, r: ModelBindingLite): number =>
    l.alias.localeCompare(r.alias) || l.routeName.localeCompare(r.routeName) ||
    l.providerName.localeCompare(r.providerName));
  return bindings;
}

// 可解析的请求模型 alias 列表（EXACT predicate + 精确 mapping 键，含 provider 级 mapping）
function listAvailableRequestModelAliases(routes: GatewayRouteRow[],
  providers: GatewayProviderRow[]): ModelBindingLite[] {
  const aliases: Set<string> = new Set<string>();
  for (const route of routes) {
    for (const predicate of route.predicates) {
      const alias: string = predicate.matchValue.trim();
      if (isExactMatchType(predicate.matchType) && alias.length > 0 &&
        alias.indexOf('*') < 0 && !alias.startsWith('~')) {
        aliases.add(alias);
      }
    }
    for (const upstream of route.upstreams) {
      for (const alias of Object.keys(upstream.mapping)) {
        if (alias.length > 0 && alias.indexOf('*') < 0 && !alias.startsWith('~')) {
          aliases.add(alias);
        }
      }
    }
  }
  for (const provider of providers) {
    for (const alias of Object.keys(provider.mapping)) {
      if (alias.length > 0 && alias.indexOf('*') < 0 && !alias.startsWith('~')) {
        aliases.add(alias);
      }
    }
  }
  const list: string[] = [];
  for (const a of aliases) {
    list.push(a);
  }
  const bindings: ModelBindingLite[] = buildModelBindings(list, routes, providers);
  const out: ModelBindingLite[] = [];
  for (const b of bindings) {
    if (b.available) {
      out.push(b);
    }
  }
  return out;
}

// 选择器选项 = configured（route 可解析，带绑定详情）∪ builtin（官方 16 个，从
// configured 已出现的 alias 中剔除），按 alias localeCompare 排序
export function buildModelSelectionOptions(routes: GatewayRouteRow[],
  providers: GatewayProviderRow[]): ModelSelectionOption[] {
  const available: ModelBindingLite[] = listAvailableRequestModelAliases(routes, providers);
  const configuredAliases: Set<string> = new Set<string>();
  for (const b of available) {
    configuredAliases.add(b.alias);
  }
  const options: ModelSelectionOption[] = [];
  for (const b of available) {
    const o: ModelSelectionOption = new ModelSelectionOption();
    o.alias = b.alias;
    o.kind = 'configured';
    o.binding = b;
    options.push(o);
  }
  for (const alias of BUILTIN_MODEL_ALIASES) {
    if (!configuredAliases.has(alias)) {
      const o: ModelSelectionOption = new ModelSelectionOption();
      o.alias = alias;
      o.kind = 'builtin';
      o.binding = null;
      options.push(o);
    }
  }
  options.sort((l: ModelSelectionOption, r: ModelSelectionOption): number => l.alias.localeCompare(r.alias));
  return options;
}

// ---------- 加载器（async，带降级；失败一律不抛） ----------

export async function loadModelUnion(conn: AtConnection, usedModels: string[]): Promise<ModelUnionState> {
  const state: ModelUnionState = new ModelUnionState();
  // SGLang 在服（经 dispatch 到 AtLocalOps.handleSglangModels；
  // 404 = 模块未启用 / 全部地址失败 → 空列表，自由输入降级）
  let sglang: string[] = [];
  try {
    const resp: http.HttpResponse = await doAtRequest('/sglang/models', http.RequestMethod.GET, null, conn);
    if (okOf(resp)) {
      sglang = strArrOf(jsonOf(resp), 'models');
    }
  } catch (e) {
    sglang = [];
  }
  // 网关 alias（console 优先，回退 controller 目录；source=none = 无会话/403/404 →
  // null 正常降级，与 Web「无 Higress Console 会话」同路径）
  let gatewayOpts: ModelSelectionOption[] | null = null;
  const providerNames: string[] = [];
  let gwProviders: GatewayProviderRow[] = [];
  try {
    const gw: GatewayLoadResult = await fetchGateway(conn);
    if (gw.source !== 'none') {
      gatewayOpts = buildModelSelectionOptions(gw.routes, gw.providers);
      gwProviders = gw.providers;
      for (const p of gw.providers) {
        providerNames.push(p.name);
      }
    }
  } catch (e) {
    gatewayOpts = null;
  }
  state.candidates = mergeModelCandidates(sglang, usedModels, gatewayOpts);
  state.options = buildModelOptionGroups(state.candidates, gatewayOpts);
  state.gatewayAvailable = gatewayOpts !== null && gatewayOpts.length > 0;
  state.gatewayLoaded = true;
  state.gatewayOptions = gatewayOpts === null ? [] : gatewayOpts;
  state.providerNames = providerNames;
  state.gatewayProviders = gatewayOpts === null ? [] : gwProviders;
  return state;
}
