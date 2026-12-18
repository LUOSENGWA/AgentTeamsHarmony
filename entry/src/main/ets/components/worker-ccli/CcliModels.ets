/*
 * CcliModels.ets —— Coding CLI 面板纯模型层（自
 * WorkerCodingCliPanel.ets 拆出）：参袋类
 * （CliTagParam/CliBtnParam/LatestInfo/LatestBadgeParam）+ 纯函数
 * （最新徽标构造、密钥栏现值、array/number 原文保存前复核、模型下拉
 * 五判定、JSON 预览）。零 @State、零组件，可镜像自测。
 */
import { t } from '../../services/I18n';
import { httpStatusOf } from '../../services/AtTeam';
import {
  CodingCliItem, compareVersions, deepCopySettings, getSettingsAtPath, isRedactedValue,
  previewSettingsJson,
  SETTINGS_SENTINEL
} from '../../services/AtCodingCli';
import { objOf } from '../../services/JsonUtil';
import { ModelVerdict, validateModelValue } from '../../services/ModelUnion';

// 参袋（@Builder 条款 3 规避：单参 typed 对象按引用传递才触发动态渲染）
export class CliTagParam {
  label: string = '';
  ok: boolean = false;

  constructor(label: string, ok: boolean) {
    this.label = label;
    this.ok = ok;
  }
}

export class CliBtnParam {
  label: string = '';
  danger: boolean = false;
  primary: boolean = false;
  enabled: boolean = true;
  isDark: boolean = false;
  onTap: () => void = (): void => {};

  constructor(label: string, danger: boolean, primary: boolean, enabled: boolean,
    isDark: boolean, onTap: () => void) {
    this.label = label;
    this.danger = danger;
    this.primary = primary;
    this.enabled = enabled;
    this.isDark = isDark;
    this.onTap = onTap;
  }
}

// 检查更新态（per CLI；行内 LatestBadge 数据源；Web LatestInfo 同款）
export class LatestInfo {
  cli: string = '';
  checking: boolean = false;
  latest: string = '';
  error: string = '';
}

export class LatestBadgeParam {
  text: string = '';
  tone: string = 'dim';   // dim=低调（灰）/ new=有新版（醒目）
}

// 单 CLI 状态更新（整体重赋 @State 数组触发重渲染；同构克隆避免引用别名）
export function ccliWithLatestInfo(infos: LatestInfo[], cli: string,
  mutate: (info: LatestInfo) => void): LatestInfo[] {
  const out: LatestInfo[] = [];
  let found: boolean = false;
  for (const info of infos) {
    const next: LatestInfo = new LatestInfo();
    next.cli = info.cli;
    next.checking = info.checking;
    next.latest = info.latest;
    next.error = info.error;
    if (info.cli === cli) {
      found = true;
      mutate(next);
    }
    out.push(next);
  }
  if (!found) {
    const fresh: LatestInfo = new LatestInfo();
    fresh.cli = cli;
    mutate(fresh);
    out.push(fresh);
  }
  return out;
}

// 行内徽标：未检查 →「—」；检查中 / error / 新版 / 已是最新
export function ccliMakeLatestBadge(item: CodingCliItem, info: LatestInfo | null): LatestBadgeParam {
  const p: LatestBadgeParam = new LatestBadgeParam();
  if (info === null) {
    p.text = '—';
  } else if (info.checking) {
    p.text = t($r('app.string.at_ccli_checking'));
  } else if (info.error.length > 0) {
    p.text = info.error;
  } else if (info.latest.length > 0) {
    const cmp: number = compareVersions(item.version, info.latest);
    if (cmp < 0) {
      p.text = t($r('app.string.at_ccli_new_version')).replace('{v}', info.latest);
      p.tone = 'new';
    } else if (cmp === 0) {
      p.text = t($r('app.string.at_ccli_up_to_date'));
    } else {
      // 已装版本高于 registry（插件 LatestBadge else 分支同口径：
      // 本地领先时不称「已是最新」，如实标注 registry 最新值）
      p.text = t($r('app.string.at_ccli_registry_latest')).replace('{v}', info.latest);
    }
  } else {
    p.text = '—';
  }
  return p;
}

// per CLI 检查更新态查找
export function ccliLatestInfoOf(infos: LatestInfo[], cli: string): LatestInfo | null {
  for (const info of infos) {
    if (info.cli === cli) {
      return info;
    }
  }
  return null;
}

// 密钥栏现值（空 = 哨兵保留语义）
export function ccliSecretText(secrets: Record<string, string>, key: string): string {
  const v: string | undefined = secrets[key];
  return v !== undefined ? v : '';
}

// 保存前复核：array/number 原文必须可解析；非法 → 返回点分路径，否则 ''
export function ccliInvalidFieldText(draft: Record<string, Object> | null,
  fieldTexts: Record<string, string>): string {
  if (draft === null) {
    return '';
  }
  for (const key of Object.keys(fieldTexts)) {
    const raw: string = fieldTexts[key];
    const value: Object | null = getSettingsAtPath(draft, key.split('.'));
    if (value === null) {
      continue;
    }
    const trimmed: string = raw.trim();
    if (Array.isArray(value)) {
      if (trimmed.length > 0) {
        let ok: boolean = false;
        try {
          ok = Array.isArray(JSON.parse(trimmed));
        } catch (e) {
          ok = false;
        }
        if (!ok) {
          return key;
        }
      }
    } else if (typeof value === 'number') {
      if (trimmed.length === 0) {
        return key;
      }
      const n: number = Number(trimmed);
      if (isNaN(n) || !Number.isFinite(n)) {
        return key;
      }
    }
  }
  return '';
}

// ---------- 模型并集五判定（候选 = modelUnion.candidates） ----------

// 输入 verdict（ok 不显示——error 红 / warn 琥珀）
export function ccliModelVerdict(value: string, candidates: string[]): ModelVerdict {
  return validateModelValue(value, candidates);
}

export function ccliModelVerdictVisible(value: string, candidates: string[],
  gatewayLoaded: boolean): boolean {
  if (!gatewayLoaded) {
    return false;
  }
  return ccliModelVerdict(value, candidates).level !== 'ok';
}

// 当前值非空且不在候选 → 行尾「自定义」徽章（Web 自定义值同口径）
export function ccliModelIsCustom(value: string, candidates: string[],
  gatewayLoaded: boolean): boolean {
  if (!gatewayLoaded) {
    return false;
  }
  const v: string = value.trim();
  return v.length > 0 && candidates.indexOf(v) < 0;
}

// 候选下拉显示条件：已加载且候选非空（candidates 全空 = 收起纯输入框，Web 同款降级）
export function ccliModelDropdownVisible(candidates: string[], gatewayLoaded: boolean): boolean {
  return gatewayLoaded && candidates.length > 0;
}

// Select 显示文案：当前值在候选 → 值本身；否则占位「选择模型候选」
export function ccliModelSelectValue(value: string, candidates: string[]): string {
  const v: string = value.trim();
  if (v.length > 0 && candidates.indexOf(v) >= 0) {
    return v;
  }
  return t($r('app.string.at_model_select_ph'));
}

// JSON 预览（draft 叠加模型专行当前值；与提交口径一致的所见即所得）。
// objectModel=true（qwen-code）：模型对象深拷后设 name（保 seed/base 的
// generationConfig 等子字段）；扁平串 CLI（opencode/qoder）：model=字符串。
export function ccliPreviewDraftJson(draft: Record<string, Object> | null,
  base: Record<string, Object> | null, modelName: string, objectModel: boolean): string {
  const src: Record<string, Object> | null = draft !== null ? draft : base;
  if (src === null) {
    return '';
  }
  const copy: Record<string, Object> = {};
  for (const k of Object.keys(src)) {
    copy[k] = src[k];
  }
  const m: string = modelName.trim();
  if (m.length > 0) {
    if (objectModel) {
      const cur: Record<string, Object> | null = objOf(src['model']);
      const model: Record<string, Object> = cur !== null ? deepCopySettings(cur) : {};
      model['name'] = m;
      const mv: Object = model;
      copy['model'] = mv;
    } else {
      const mv: Object = m;
      copy['model'] = mv;
    }
  }
  return previewSettingsJson(copy);
}

// 分区是否有内容值（插件 hasContentValue：null→false / 非对象→true /
// 数组→len>0 / 对象→keys>0）——顶层分组默认收放判据
export function ccliHasContentValue(v: Object | null): boolean {
  if (v === null) {
    return false;
  }
  if (typeof v !== 'object') {
    return true;
  }
  if (Array.isArray(v)) {
    return (v as Object[]).length > 0;
  }
  return Object.keys(v as Record<string, Object>).length > 0;
}

// enum 下拉显示文案：当前值在候选 → 值本身；否则占位「选择候选」
export function ccliEnumSelectValue(value: string, candidates: string[]): string {
  const v: string = value.trim();
  if (v.length > 0 && candidates.indexOf(v) >= 0) {
    return v;
  }
  return t($r('app.string.at_ccli_enum_ph'));
}

// ---------- 分区卡头「当前值摘要」（插件 collectLeafPairs 1:1） ----------

// 叶子对遍历：redacted → ••• / null → null / 数组 → [N] / 对象下钻（点分相对路径）
// / 标量原样；skipKey 跳过（model 分区 name 由专行管，与插件同款）
function ccliWalkLeafPairs(value: Object | null, rel: string, skipKey: string, out: string[]): void {
  if (value !== null && isRedactedValue(value)) {
    out.push(rel.length > 0 ? `${rel}=•••` : '•••');
    return;
  }
  if (value === null) {
    out.push(rel.length > 0 ? `${rel}=null` : 'null');
    return;
  }
  if (Array.isArray(value)) {
    const n: number = (value as Object[]).length;
    out.push(rel.length > 0 ? `${rel}=[${n}]` : `[${n}]`);
    return;
  }
  const rec: Record<string, Object> | null = objOf(value);
  if (rec !== null) {
    for (const ck of Object.keys(rec)) {
      if (ck === skipKey) {
        continue;
      }
      ccliWalkLeafPairs(rec[ck], rel.length > 0 ? `${rel}.${ck}` : ck, skipKey, out);
    }
    return;
  }
  const sv: string = String(value);
  out.push(rel.length > 0 ? `${rel}=${sv}` : sv);
}

// 摘要单行文本：至多 2 对 + 「+N」（收起状态一瞥可知现状）；'' = 无内容
export function ccliLeafSummary(value: Object | null, skipKey: string): string {
  const out: string[] = [];
  ccliWalkLeafPairs(value, '', skipKey, out);
  if (out.length === 0) {
    return '';
  }
  const head: string = out.slice(0, 2).join(' · ');
  return out.length > 2 ? `${head} · +${out.length - 2}` : head;
}

// ---------- #1514 模型授权错误五分类 + 超时读回验证
// （插件 modelGrantErrors.ts / WorkerCodingCliPanelShared.tsx 1:1） ----------

// 五分类（插件 classifyModelGrantError）：pair_required / unresolvable /
// overflow / forbidden / other。App 错误消息口径 = `HTTP {status}[: {detail}]`
// （detail = 服务端错误体 message，grant code 以 snake_case 前缀嵌在开头）
export function ccliClassifyGrantError(e: Error): string {
  const msg: string = e.message !== undefined ? e.message : String(e);
  const sep: number = msg.indexOf(': ');
  const detail: string = sep >= 0 ? msg.substring(sep + 2) : '';
  if (/^model_pair_required:/.test(detail)) {
    return 'pair_required';
  }
  if (/^model_pair_unresolvable:/.test(detail)) {
    return 'unresolvable';
  }
  if (/^model_grant_overflow:/.test(detail)) {
    return 'overflow';
  }
  if (httpStatusOf(e) === 403) {
    return 'forbidden';
  }
  return 'other';
}

// 分类 → 统一文案（插件 modelGrantErrorText 四条；'other' = '' → 调用方回退原文）
export function ccliGrantErrorText(kind: string): string {
  switch (kind) {
    case 'pair_required':
      return t($r('app.string.at_ccli_grant_pair'));
    case 'unresolvable':
      return t($r('app.string.at_ccli_grant_unresolvable'));
    case 'overflow':
      return t($r('app.string.at_ccli_grant_overflow'));
    case 'forbidden':
      return t($r('app.string.at_ccli_grant_forbidden'));
    default:
      return '';
  }
}

// 超时错误识别（插件 e.isTimeout 标记口径；App 无该标记 → 消息匹配。
// 读超时 = 客户端放弃但服务端写可能已完成 → 读回验证；连接超时 = 未达服务端
// （消息「连接超时…」）→ 不读回，走原文报错
export function ccliIsTimeoutError(e: Error): boolean {
  const m: string = e.message !== undefined ? e.message : String(e);
  return m.indexOf('响应超时') >= 0 || /time\s?out|timed out/i.test(m);
}

// patch 的 model 值（字符串格式 / 兼容旧 {name} 对象；插件 modelOfPatch）
export function ccliModelOfPatch(patch: Record<string, Object>): string {
  const m: Object = patch['model'];
  if (typeof m === 'string') {
    return m;
  }
  const rec: Record<string, Object> | null = objOf(m);
  if (rec !== null) {
    const n: Object = rec['name'];
    if (typeof n === 'string') {
      return n;
    }
  }
  return '';
}

// 读回侧模型名（settings.model = 字符串或 {name}；'' = 无）
function ccliReadModelName(v: Object): string {
  if (typeof v === 'string') {
    return v;
  }
  const rec: Record<string, Object> | null = objOf(v);
  if (rec !== null) {
    const n: Object = rec['name'];
    if (typeof n === 'string') {
      return n;
    }
  }
  return '';
}

// 读回验证——patch 各顶层键是否已反映在回读 settings 中
// （插件 patchReflectedInSettings 同款：哨兵跳过 / model 按 name 比 / JSON 深比；
// 回读脱敏值与写明文不可比 → 跳过，插件注释同口径；宁可报「未反映」不假成功）
export function ccliPatchReflected(patch: Record<string, Object>,
  settings: Record<string, Object> | null): boolean {
  if (settings === null) {
    return false;
  }
  const pm: string = ccliModelOfPatch(patch);
  for (const k of Object.keys(patch)) {
    const v: Object = patch[k];
    if (typeof v === 'string' && v === SETTINGS_SENTINEL) {
      continue;   // 保留哨兵
    }
    const cur: Object = settings[k];
    if (k === 'model') {
      if (ccliReadModelName(cur) !== pm) {
        return false;
      }
      continue;
    }
    if (isRedactedValue(cur)) {
      continue;   // 回读掩码
    }
    if (JSON.stringify(cur) !== JSON.stringify(v)) {
      return false;
    }
  }
  return true;
}
