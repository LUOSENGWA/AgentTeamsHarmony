/*
 * CcliOps.ets —— Coding CLI 面板网络写操作（自
 * WorkerCodingCliPanel.ets 拆出）：保存（verdict 门
 * + 实际保存）、场景 preset 套用、检查更新（registry latest；逐 CLI
 * 降级）。全部经依赖袋（值 + 回调）驱动，父组件保留 getUIContext
 * 弹窗与 @State 写回。
 */
import { AtConnection } from '../../services/ConnectionStore';
import { httpStatusOf } from '../../services/AtTeam';
import {
  CodingCliItem, CodingCliLatestItem, RedactedField,
  putCliSettings, getCliSettings, settingsModelName, collectRedactedFields,
  assignSettingsPath,
  mergeSettingsPatch, hasRedactedPlaceholder, SETTINGS_SENTINEL,
  fetchCodingCliLatest, diffSettings, stripEmptyLeavesNotInBase
} from '../../services/AtCodingCli';
import { objOf, strOf } from '../../services/JsonUtil';
import { CodingCliPreset } from '../../services/AtCodingCliPresets';
import {
  ModelUnionState, ModelVerdict, loadModelUnion, modelVerdictText, validateModelValue
} from '../../services/ModelUnion';
import { t } from '../../services/I18n';
import {
  ccliInvalidFieldText, ccliSecretText, LatestInfo,
  ccliClassifyGrantError, ccliGrantErrorText, ccliIsTimeoutError,
  ccliModelOfPatch, ccliPatchReflected
} from './CcliModels';

// 保存依赖袋（父组件每次调用构建；状态写回一律经回调）
export class CcliSaveCtx {
  conn: AtConnection | null = null;
  workerName: string = '';
  selected: string = '';
  base: Record<string, Object> | null = null;
  draft: Record<string, Object> | null = null;
  modelName: string = '';
  candidates: string[] = [];
  fieldTexts: Record<string, string> = {};
  secrets: Record<string, string> = {};
  jsonPatch: string = '';
  busy: boolean = false;
  readOnly: boolean = false;
  // 模型行写盘形态（插件 objectModel：qwen-code 对象 {name} 合并，
  // 其余 CLI 扁平字符串覆盖）
  objectModel: boolean = false;
  setMsg: (kind: string, text: string) => void = (_kind: string, _text: string): void => {};
  setBusy: (busy: boolean) => void = (_busy: boolean): void => {};
  setDirty: (dirty: boolean) => void = (_dirty: boolean): void => {};
  setReadOnly: (readOnly: boolean) => void = (_readOnly: boolean): void => {};
  confirmWarn: (text: string, onOk: () => void) => void =
    (_text: string, _onOk: () => void): void => {};
  onSaved: () => Promise<void> = async (): Promise<void> => {};
}

// 保存入口（verdict 门：模型值未变不进 diff、不门——存量值不校验避免误报
// 二次确认；error=路径形态拦截；warn=不在候选/无候选强写二次确认；ok/空=直接保存）
export async function ccliSaveSettings(ctx: CcliSaveCtx): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  const base: Record<string, Object> | null = ctx.base;
  const dr: Record<string, Object> | null = ctx.draft;
  if (c === null || base === null || dr === null || ctx.busy || ctx.readOnly) {
    return;
  }
  // array/number 原文保存前复核（输入中非法只拦保存、不拦输入）
  const bad: string = ccliInvalidFieldText(dr, ctx.fieldTexts);
  if (bad.length > 0) {
    ctx.setMsg('err', t($r('app.string.at_ccli_field_invalid')).replace('{k}', bad));
    return;
  }
  if (ctx.modelName !== settingsModelName(base)) {
    const mv: ModelVerdict = validateModelValue(ctx.modelName, ctx.candidates);
    const vtext: string = modelVerdictText(mv, ctx.modelName, ctx.candidates);
    if (mv.level === 'error') {
      ctx.setMsg('err', vtext);
      return;
    }
    if (mv.level === 'warn') {
      ctx.confirmWarn(vtext, (): void => {
        void ccliDoSave(ctx, c, base, dr);
      });
      return;
    }
  }
  await ccliDoSave(ctx, c, base, dr);
}

// 实际保存（ccliSaveSettings 过 verdict 门后执行；逻辑与门引入前逐行一致）
async function ccliDoSave(ctx: CcliSaveCtx, c: AtConnection, base: Record<string, Object>,
  dr: Record<string, Object>): Promise<void> {
  const diff: Record<string, Object> = {};
  mergeSettingsPatch(diff, diffSettings(base, dr));
  if (ctx.modelName !== settingsModelName(base)) {
    if (ctx.objectModel) {
      // qwen-code：model 对象合并设 name（保 seed/base 的 generationConfig 子字段）
      assignSettingsPath(diff, ['model', 'name'], ctx.modelName);
    } else {
      // 扁平串 CLI（opencode/qoder）：model = 字符串覆盖（''=清除，
      // stripEmptyLeavesNotInBase 按 base 有无决定写盘/剥离）
      const mv: Object = ctx.modelName;
      diff['model'] = mv;
    }
  }
  const fields: RedactedField[] = collectRedactedFields(base, []);
  for (const field of fields) {
    const key: string = field.path.join('.');
    const typed: string = ccliSecretText(ctx.secrets, key).trim();
    if (typed.length > 0) {
      assignSettingsPath(diff, field.path, typed);
    } else if (field.hasValue) {
      assignSettingsPath(diff, field.path, SETTINGS_SENTINEL);
    }
  }
  const patchText: string = ctx.jsonPatch.trim();
  if (patchText.length > 0) {
    let parsed: Object;
    try {
      parsed = JSON.parse(patchText);
    } catch (e) {
      ctx.setMsg('err', t($r('app.string.at_ccli_patch_invalid')));
      return;
    }
    if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
      ctx.setMsg('err', t($r('app.string.at_ccli_patch_not_object')));
      return;
    }
    if (hasRedactedPlaceholder(parsed)) {
      ctx.setMsg('err', t($r('app.string.at_ccli_patch_has_redacted')));
      return;
    }
    mergeSettingsPatch(diff, parsed as Record<string, Object>);
  }
  // 发送前剥离 base 无值的空串/空数组/整条剥空的全新条目
  // （路由卡骨架零脏字段；Web handleSave 同款）
  const clean: Record<string, Object> = stripEmptyLeavesNotInBase(diff, base);
  // 空 diff = 无改动：不静默、不发请求（Web saveSettings 同款）
  if (Object.keys(clean).length === 0) {
    ctx.setDirty(false);
    ctx.setMsg('ok', t($r('app.string.at_ccli_no_change')));
    return;
  }
  ctx.setBusy(true);
  ctx.setMsg('', '');
  try {
    await putCliSettings(c, ctx.workerName, ctx.selected, clean);
    // 摘要三态（Web L408-417 同款）：模型变更/清除/普通
    const modelRec: Record<string, Object> | null = objOf(clean['model']);
    if (modelRec !== null) {
      const m: string = strOf(modelRec, 'name', '');
      if (m.length > 0) {
        ctx.setMsg('ok', t($r('app.string.at_ccli_saved_model')).replace('{m}', m));
      } else {
        ctx.setMsg('ok', t($r('app.string.at_ccli_saved_model_cleared')));
      }
    } else {
      ctx.setMsg('ok', t($r('app.string.common_saved')));
    }
    ctx.setDirty(false);
    // codelinter await-thenable 误报规避：参数成员调用改经显式类型局部别名
    const afterSave: () => Promise<void> = ctx.onSaved;
    await afterSave();
  } catch (e) {
    const err: Error = e instanceof Error ? e : new Error(String(e));
    // #1514：grant 分类错误（pair_required/unresolvable/overflow/forbidden）走统一
    // 文案；仅真实权限 403（无 grant code）保留整面板只读——成对/绑定/超限是
    // 数据问题，不锁面板（插件 saveSettings catch 同款顺序）
    const grant: string = ccliClassifyGrantError(err);
    const grantText: string = ccliGrantErrorText(grant);
    if (grantText.length > 0) {
      if (grant === 'forbidden') {
        ctx.setReadOnly(true);
      }
      ctx.setMsg('err', grantText);
    } else if (ccliIsTimeoutError(err)) {
      // 超时≠失败——服务端同步写可能已在客户端放弃后完成 → 读回验证：
      // 已反映 = 按成功处理（重载基线）；未反映 = 如实报错，不假装成功
      ctx.setMsg('ok', t($r('app.string.at_ccli_timeout_verifying')));
      try {
        const rb: Record<string, Object> = await getCliSettings(c, ctx.workerName, ctx.selected);
        if (ccliPatchReflected(clean, rb)) {
          const m: string = ccliModelOfPatch(clean);
          ctx.setDirty(false);
          ctx.setMsg('ok', m.length > 0
            ? t($r('app.string.at_ccli_timeout_ok_model')).replace('{m}', m)
            : t($r('app.string.at_ccli_timeout_ok')));
          const afterSave: () => Promise<void> = ctx.onSaved;
          await afterSave();
        } else {
          ctx.setMsg('err', t($r('app.string.at_ccli_timeout_not_reflected')));
        }
      } catch (e2) {
        const m2: string = e2 instanceof Error ? e2.message : String(e2);
        ctx.setMsg('err', m2.length > 0 ? m2 : t($r('app.string.at_ccli_timeout_reread_failed')));
      }
    } else {
      ctx.setMsg('err', err.message);
    }
  } finally {
    ctx.setBusy(false);
  }
}

// 模型并集懒加载依赖袋（首次展开 settings 触发一次；gatewayLoaded
// 后不再拉取；失败由 loadModelUnion 内部降级，绝不抛）
export class CcliUnionCtx {
  conn: AtConnection | null = null;
  gatewayLoaded: boolean = false;
  used: string[] = [];
  onLoaded: (s: ModelUnionState) => void = (_s: ModelUnionState): void => {};
}

export function ccliLoadModelUnion(ctx: CcliUnionCtx): void {
  const c: AtConnection | null = ctx.conn;
  if (c === null || ctx.gatewayLoaded) {
    return;
  }
  void loadModelUnion(c, ctx.used).then((s: ModelUnionState): void => {
    ctx.onLoaded(s);
  });
}

// 场景 preset 套用依赖袋（套用只写 settings patch；工具链/环境变量/MCP
// 只生成建议清单，绝不自动执行）
export class CcliApplyCtx {
  conn: AtConnection | null = null;
  workerName: string = '';
  selected: string = '';
  settingsOpen: boolean = false;
  busy: boolean = false;
  readOnly: boolean = false;
  setMsg: (kind: string, text: string) => void = (_kind: string, _text: string): void => {};
  setBusy: (busy: boolean) => void = (_busy: boolean): void => {};
  setReadOnly: (readOnly: boolean) => void = (_readOnly: boolean): void => {};
  setAppliedPreset: (id: string) => void = (_id: string): void => {};
  setSuggestion: (preset: CodingCliPreset | null) => void =
    (_preset: CodingCliPreset | null): void => {};
  onLoaded: () => Promise<void> = async (): Promise<void> => {};
  onChanged: () => void = (): void => {};
}

export async function ccliApplyPreset(ctx: CcliApplyCtx, preset: CodingCliPreset): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  if (c === null || ctx.busy || ctx.readOnly) {
    return;
  }
  const patch: Record<string, Object> = preset.settingsPatch;
  if (Object.keys(patch).length === 0) {
    ctx.setAppliedPreset(preset.id);
    ctx.setSuggestion(preset);
    ctx.setMsg('ok', t($r('app.string.at_ccli_preset_applied')).replace('{n}', preset.name));
    return;
  }
  ctx.setBusy(true);
  ctx.setMsg('', '');
  try {
    const copy: Record<string, Object> = {};
    for (const k of Object.keys(patch)) {
      copy[k] = patch[k];
    }
    await putCliSettings(c, ctx.workerName, ctx.selected, copy);
    ctx.setAppliedPreset(preset.id);
    ctx.setSuggestion(preset);
    ctx.setMsg('ok', t($r('app.string.at_ccli_preset_applied')).replace('{n}', preset.name));
    if (ctx.settingsOpen) {
      // 同上：codelinter await-thenable 误报规避，经显式类型局部别名 await
      const reloadSettings: () => Promise<void> = ctx.onLoaded;
      await reloadSettings();
    }
    ctx.onChanged();
  } catch (e) {
    const st: number = httpStatusOf(e instanceof Error ? e : new Error(String(e)));
    if (st === 403) {
      ctx.setReadOnly(true);
    }
    ctx.setMsg('err', e instanceof Error ? e.message : String(e));
  } finally {
    ctx.setBusy(false);
  }
}

// 检查更新依赖袋（registry latest；逐 CLI 失败降级）
export class CcliCheckCtx {
  conn: AtConnection | null = null;
  busy: boolean = false;
  items: CodingCliItem[] = [];
  isCancelled: () => boolean = (): boolean => true;
  updateLatest: (cli: string, mutate: (info: LatestInfo) => void) => void =
    (_cli: string, _mutate: (info: LatestInfo) => void): void => {};
}

export async function ccliCheckUpdates(ctx: CcliCheckCtx): Promise<void> {
  const c: AtConnection | null = ctx.conn;
  if (c === null || ctx.busy) {
    return;
  }
  const installed: CodingCliItem[] = [];
  for (const it of ctx.items) {
    if (it.installed) {
      installed.push(it);
    }
  }
  if (installed.length === 0) {
    return;
  }
  for (const it of installed) {
    const cli: string = it.cli;
    ctx.updateLatest(cli, (info: LatestInfo): void => {
      info.checking = true;
      info.latest = '';
      info.error = '';
    });
  }
  try {
    const ids: string[] = [];
    for (const it of installed) {
      ids.push(it.cli);
    }
    const result: CodingCliLatestItem[] = await fetchCodingCliLatest(c, ids);
    if (ctx.isCancelled()) {
      return;
    }
    for (const r of result) {
      const cli: string = r.cli;
      ctx.updateLatest(cli, (info: LatestInfo): void => {
        info.checking = false;
        if (r.latest.length > 0) {
          info.latest = r.latest;
          info.error = '';
        } else {
          info.latest = '';
          info.error = r.error.length > 0 ? r.error : t($r('app.string.at_ccli_registry_unreachable'));
        }
      });
    }
  } catch (e) {
    if (ctx.isCancelled()) {
      return;
    }
    const msg: string = e instanceof Error ? e.message : String(e);
    for (const it of installed) {
      const cli: string = it.cli;
      ctx.updateLatest(cli, (info: LatestInfo): void => {
        info.checking = false;
        info.latest = '';
        info.error = msg;
      });
    }
  }
}
