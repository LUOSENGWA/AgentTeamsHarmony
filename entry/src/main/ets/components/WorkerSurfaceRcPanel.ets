/*
 * WorkerSurfaceRcPanel.ets —— 非 qwenpaw 运行时 surface 驱动的成员配置面板：
 * Web components/WorkerRuntimeConfigSurface.tsx（421L）紧凑移植 +
 * services/AtRuntimeSurface.ets 端点族（/controller/api/，不带 /v1）。
 *
 * 状态机（Web 同款）：
 *   loading → ready（surface + config 双取；config 失败 = 空骨架草稿，不整卡报错）
 *           → err（surface 取数失败：runtime_unknown / 其它，带重试）
 *           → gone（surface 或 config 404/405：端点不存在，整卡不渲染）
 * 写路径：diff（只含变化叶子）→ PUT {patch} + if-rev 乐观锁；
 *   成功 → 重读 config（失败以写结果兜底）+ rev 栈压「被替换的旧 rev」
 *         （回滚目标；去重置顶 cap 5）+ pendingRestart / unsupported 横幅；
 *   stale_rev → 重读 + 「已被他人修改」；unknown_field / no_writable_keys /
 *   invalid_value → 字段错；403 → 只读；404/405 → gone；502 → 保存失败。
 * pendingRestart 非空 → 「立即重启」按钮（POST /workers/{name}/restart，
 * 同 TeamWorkerDetail doRestart 端点；重启后重读，提示随 pendingRestart 清空消失）。
 *
 * 与 Web 的偏差（紧凑形态）：
 *   - 不做搜索 / 「仅看已修改」过滤（字段量级小，整面直铺）；
 *   - 单星通配字段同样只读展示（Web 按条目展开可编辑；补丁键须 concrete，
 *     展开编辑留待后续）；双星字段 v1 即只读（Web 同口径）；
 *   - record/object（含非敏感）统一 JSON 文本编辑，保存时整体解析进 patch
 *     （Web 仅 sensitive+object 走 applySensitiveObjectText，非敏感对象
 *     草稿即对象值——wire 契约一致：整体写、不按子键拆）。
 * 敏感字段红线（后端 #1493）：读回 "***" 掩码或缺失 → 草稿哨，未改动永不回写。
 */

import { common } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { describeAtError } from '../services/ConnectionService';
import { objOf, arrVal } from '../services/JsonUtil';
import {
  RuntimeSurface, SurfaceFace, SurfaceField, ConfigState, ConfigWriteResult,
  AtSurfaceError,
  fetchRuntimeSurface, fetchMemberConfig, putMemberConfig, rollbackMemberConfig,
  resolvePath, deepEqual, setNested, countStarSegments, expandEntries,
  collectConcreteValues, isGoneErr, surfaceErrCode, surfaceErrStatus,
  supportedRuntimeList
} from '../services/AtRuntimeSurface';
import { wakeWorker } from '../services/AtTeam';
import { UiTokens } from '../theme/UiTokens';
import { accentColor } from '../theme/Accent';
import { hostContext } from '../services/HostContext';
import { DialogFrame } from './DialogFrame';

const MONO: string = 'monospace';

// 编辑草稿（扁平点号键 → 值；boolean 单列，enum 存选项下标，其余存文本）。
// 整体重赋触发重渲染（WorkerRcPanel RcDraft 同口径）
class SurfaceDrafts {
  texts: Record<string, string> = {};
  bools: Record<string, boolean> = {};
  enumIdx: Record<string, number> = {};
}

// save 前装配结果（patch + 变更计数 + 字段错；patch 值可为 null = 清空字段）
class SurfacePatchResult {
  patch: Record<string, Object | null> = {};
  changed: number = 0;
  errs: Record<string, string> = {};
}

// rev 历史：去重后置顶、截断到 cap（Web surfaceForm.pushRev 移植）
function pushRevStack(stack: string[], rev: string, cap: number = 5): string[] {
  if (rev.length === 0) {
    return stack;
  }
  const out: string[] = [rev];
  for (const r of stack) {
    if (r !== rev) {
      out.push(r);
    }
  }
  return out.length > cap ? out.slice(0, cap) : out;
}

@Component
export struct WorkerSurfaceRcPanel {
  // 运行时（surface 探测路径）与成员名（config 路径）
  runtime: string = '';
  member: string = '';
  @Prop isDark: boolean = false;
  // 写/重启成功后回调（宿主页面静默重取 worker 详情）
  onChanged: () => void = (): void => {};
  // 弹窗承载：本面板自持 DialogFrame（回滚/重置/保存经 titleAction 进标题
  // 栏，noScroll → 内容区自 Scroll）——dirty/saving/rev 在本面板 @State，
  // 宿主 build 期读不到子组件状态（HumanFilesTrashPanel 同先例）
  @Prop sheet: boolean = false;
  // sheet=true 时的标题栏文案（宿主卡片标题）
  sheetTitle: string = '';
  // sheet=true 时标题栏 ✕ 的关闭回调（宿主关卡片）
  sheetOnClose: () => void = (): void => {};
  // L1 账号（Web noWrite = l1 !== true || readOnly——无 Controller token
  // 不可写；宿主经 WorkerRcPanel 同源透传）
  l1: boolean = true;

  @State phase: string = 'loading';   // loading | ready | err | gone
  @State surface: RuntimeSurface | null = null;
  @State cfg: ConfigState | null = null;
  @State loadErr: string = '';
  @State drafts: SurfaceDrafts = new SurfaceDrafts();
  @State initDrafts: SurfaceDrafts = new SurfaceDrafts();
  @State rev: string = '';
  @State revStack: string[] = [];
  @State saving: boolean = false;
  @State rollingBack: boolean = false;
  @State restarting: boolean = false;
  @State readOnly: boolean = false;
  @State bannerKind: string = '';   // '' | ok | warn | err
  @State bannerText: string = '';
  @State fieldErrs: Record<string, string> = {};

  private conn: AtConnection | null = null;
  private cancelled: boolean = false;
  private seq: number = 0;
  private connListener: Callback<emitter.EventData> = (): void => {
    void this.loadConn();
  };

  aboutToAppear(): void {
    this.cancelled = false;
    emitter.on(CONN_STORE_EVENT, this.connListener);
    void this.loadConn();
  }

  aboutToDisappear(): void {
    this.cancelled = true;
    this.seq++;
    emitter.off(CONN_STORE_EVENT, this.connListener);
  }

  private async loadConn(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    void this.loadAll();
  }

  // 取数（Web load 同款：surface 失败分型；config 失败 = 空骨架草稿不整卡报错）
  private async loadAll(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.phase = 'err';
      this.loadErr = t($r('app.string.at_settings_no_conn'));
      return;
    }
    const my: number = ++this.seq;
    this.phase = 'loading';
    this.loadErr = '';
    try {
      const s: RuntimeSurface = await fetchRuntimeSurface(c, this.runtime);
      if (my !== this.seq || this.cancelled) {
        return;
      }
      this.surface = s;
      let values: Record<string, Object> = {};
      try {
        const cfg: ConfigState = await fetchMemberConfig(c, this.member);
        if (my !== this.seq || this.cancelled) {
          return;
        }
        this.cfg = cfg;
        values = cfg.values;
        this.rev = cfg.rev;
      } catch (e) {
        if (my !== this.seq || this.cancelled) {
          return;
        }
        const err: Error = e instanceof Error ? e : new Error(String(e));
        if (isGoneErr(err)) {
          this.phase = 'gone';
          return;
        }
        const sup: string[] = supportedRuntimeList(err);
        if (sup.length > 0) {
          this.phase = 'err';
          this.loadErr = tf($r('app.string.at_rc_surface_runtime_unknown'), sup.join(', '));
          return;
        }
        // surface 在、config 读失败 → 空骨架草稿（Web 同口径，不整卡报错）
        this.cfg = null;
        this.rev = '';
        this.loadErr = describeAtError('', err);
      }
      this.buildDrafts(s, values);
      this.phase = 'ready';
    } catch (e) {
      if (my !== this.seq || this.cancelled) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      if (isGoneErr(err)) {
        this.phase = 'gone';
        return;
      }
      const sup: string[] = supportedRuntimeList(err);
      if (sup.length > 0) {
        this.phase = 'err';
        this.loadErr = tf($r('app.string.at_rc_surface_runtime_unknown'), sup.join(', '));
        return;
      }
      this.phase = 'err';
      this.loadErr = describeAtError('', err);
    }
  }

  // surface 声明 → 草稿（通配键不进草稿；敏感 "***" 掩码 / 缺失 → 原样文本哨，
  // 未改动永不回写；enum 存选项下标，未匹配取 0）
  private buildDrafts(s: RuntimeSurface, values: Record<string, Object>): void {
    const d: SurfaceDrafts = new SurfaceDrafts();
    for (const face of s.faces) {
      for (const f of face.fields) {
        if (countStarSegments(f.key) >= 1) {
          continue;
        }
        const cur: Object | null = resolvePath(values, f.key);
        if (f.type === 'boolean') {
          d.bools[f.key] = cur === true;
        } else if (f.enumValues.length > 0) {
          const idx: number = cur === null ? -1 : f.enumValues.indexOf(String(cur));
          d.enumIdx[f.key] = idx >= 0 ? idx : 0;
        } else {
          d.texts[f.key] = this.valueToText(f, cur);
        }
      }
    }
    this.drafts = d;
    this.initDrafts = d;
    this.fieldErrs = {};
    this.bannerKind = '';
    this.bannerText = '';
  }

  private valueToText(f: SurfaceField, cur: Object | null): string {
    if (cur === null) {
      return '';
    }
    if (f.type === 'array') {
      const arr: Object[] | null = arrVal(cur);
      if (arr === null) {
        return '';
      }
      const parts: string[] = [];
      for (const v of arr) {
        parts.push(String(v));
      }
      return parts.join(', ');
    }
    if (f.type === 'record' || f.type === 'object') {
      try {
        return JSON.stringify(cur);
      } catch (e) {
        return String(cur);
      }
    }
    if (typeof cur === 'string') {
      return cur as string;
    }
    if (typeof cur === 'number') {
      return `${cur as number}`;
    }
    if (typeof cur === 'boolean') {
      return `${cur as boolean}`;
    }
    return String(cur);
  }

  // 「已改 N 项」计数（草稿 vs 加载基线；Web initialDraft diff 同口径）
  private changedCount(): number {
    const s: RuntimeSurface | null = this.surface;
    if (s === null) {
      return 0;
    }
    let n: number = 0;
    for (const face of s.faces) {
      for (const f of face.fields) {
        if (countStarSegments(f.key) >= 1) {
          continue;
        }
        if (f.type === 'boolean') {
          if ((this.drafts.bools[f.key] ?? false) !== (this.initDrafts.bools[f.key] ?? false)) {
            n++;
          }
        } else if (f.enumValues.length > 0) {
          if ((this.drafts.enumIdx[f.key] ?? 0) !== (this.initDrafts.enumIdx[f.key] ?? 0)) {
            n++;
          }
        } else {
          if ((this.drafts.texts[f.key] ?? '') !== (this.initDrafts.texts[f.key] ?? '')) {
            n++;
          }
        }
      }
    }
    return n;
  }

  // 草稿 → 嵌套 patch（只含变化叶子；未改文本（含敏感掩码）永不进 patch）
  private buildPatch(): SurfacePatchResult {
    const out: SurfacePatchResult = new SurfacePatchResult();
    const s: RuntimeSurface | null = this.surface;
    const cfg: ConfigState | null = this.cfg;
    if (s === null) {
      return out;
    }
    const values: Record<string, Object> = cfg !== null ? cfg.values : {};
    for (const face of s.faces) {
      for (const f of face.fields) {
        if (countStarSegments(f.key) >= 1) {
          continue;
        }
        if (f.type === 'boolean') {
          const v: boolean = this.drafts.bools[f.key] ?? false;
          const cur: Object | null = resolvePath(values, f.key);
          if (v !== (cur === true)) {
            setNested(out.patch, f.key, v);
            out.changed++;
          }
          continue;
        }
        if (f.enumValues.length > 0) {
          const idx: number = this.drafts.enumIdx[f.key] ?? 0;
          const v: string = idx >= 0 && idx < f.enumValues.length ? f.enumValues[idx] : '';
          const cur: Object | null = resolvePath(values, f.key);
          if (v !== (cur === null ? '' : String(cur))) {
            setNested(out.patch, f.key, v);
            out.changed++;
          }
          continue;
        }
        const text: string = this.drafts.texts[f.key] ?? '';
        const init: string = this.initDrafts.texts[f.key] ?? '';
        if (text === init) {
          continue;
        }
        let v: Object | null = null;
        if (f.type === 'number') {
          const n: number = Number(text.trim());
          if (!Number.isFinite(n)) {
            out.errs[f.key] = t($r('app.string.at_rc_surface_num_bad'));
            continue;
          }
          v = n;
        } else if (f.type === 'array') {
          const arr: string[] = [];
          for (const part of text.split(',')) {
            const pv: string = part.trim();
            if (pv.length > 0) {
              arr.push(pv);
            }
          }
          v = arr;
        } else if (f.type === 'record' || f.type === 'object') {
          const trimmed: string = text.trim();
          if (trimmed.length === 0) {
            v = null;   // 清空（敏感字段因 text===init 已在上面跳过）
          } else {
            try {
              v = JSON.parse(trimmed);
            } catch (e) {
              out.errs[f.key] = t($r('app.string.at_rc_surface_json_bad'));
              continue;
            }
          }
        } else {
          v = text;
        }
        const cur: Object | null = resolvePath(values, f.key);
        if (!deepEqual(v, cur)) {
          setNested(out.patch, f.key, v);
          out.changed++;
        }
      }
    }
    return out;
  }

  private async save(): Promise<void> {
    if (this.saving || this.rollingBack || this.noWrite() || this.phase !== 'ready') {
      return;
    }
    if (this.surface === null || this.cfg === null) {
      return;
    }
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.bannerKind = 'err';
      this.bannerText = t($r('app.string.at_settings_no_conn'));
      return;
    }
    const res: SurfacePatchResult = this.buildPatch();
    this.fieldErrs = res.errs;
    if (Object.keys(res.errs).length > 0) {
      this.bannerKind = 'err';
      this.bannerText = t($r('app.string.at_rc_surface_invalid_value'));
      return;
    }
    if (res.changed === 0) {
      this.bannerKind = 'warn';
      this.bannerText = t($r('app.string.at_rc_surface_no_change'));
      return;
    }
    this.saving = true;
    this.bannerKind = '';
    this.bannerText = '';
    const prevRev: string = this.rev;
    try {
      const wr: ConfigWriteResult =
        await putMemberConfig(c, this.member, res.patch, prevRev.length > 0 ? prevRev : null);
      await this.afterWrite(wr, prevRev);
    } catch (e) {
      this.onWriteError(e instanceof Error ? e : new Error(String(e)));
    } finally {
      this.saving = false;
    }
  }

  // 写成功（Web afterWrite 同款）：重读拿新 rev/values（失败以写结果兜底）；
  // rev 栈压「被替换的旧 rev」（回滚目标）；pendingRestart / unsupported 横幅
  private async afterWrite(wr: ConfigWriteResult, prevRev: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    let fresh: ConfigState | null = null;
    if (c !== null) {
      try {
        fresh = await fetchMemberConfig(c, this.member);
      } catch (e) {
        // 重读失败 → 以写结果兜底（Web 同口径）
      }
    }
    if (fresh !== null) {
      this.cfg = fresh;
      this.rev = fresh.rev;
      if (this.surface !== null) {
        this.buildDrafts(this.surface, fresh.values);
      }
    } else if (wr.rev.length > 0) {
      this.rev = wr.rev;
    }
    if (prevRev.length > 0) {
      this.revStack = pushRevStack(this.revStack, prevRev);
    }
    const applied: string = fresh !== null ? fresh.applied : wr.applied;
    const pending: string[] = fresh !== null ? fresh.pendingRestart : wr.pendingRestart;
    const notes: string[] = [];
    if (pending.length > 0) {
      notes.push(tf($r('app.string.at_rc_surface_saved_restart'), pending.join(', ')));
    } else if (applied === 'pending') {
      notes.push(t($r('app.string.at_rc_surface_saved_pending')));
    } else {
      notes.push(t($r('app.string.common_saved')));
    }
    if (wr.unsupported.length > 0) {
      const parts: string[] = [];
      for (const u of wr.unsupported) {
        parts.push(`${u.key}（${u.reason}）`);
      }
      notes.push(tf($r('app.string.at_rc_surface_unsupported'), parts.join(', ')));
    }
    this.bannerKind = wr.unsupported.length > 0 ? 'warn' : 'ok';
    this.bannerText = notes.join('　');
    this.onChanged();
  }

  // 写错误分型（Web onWriteError + memberConfigErrors.classifyWriteError 同款）
  private onWriteError(e: Error): void {
    const code: string = surfaceErrCode(e);
    const status: number = surfaceErrStatus(e);
    if (code === 'stale_rev') {
      // 重读新 rev/values（草稿保留；Web 同口径）
      const c: AtConnection | null = this.conn;
      if (c !== null) {
        void fetchMemberConfig(c, this.member).then((fresh: ConfigState): void => {
          if (this.cancelled) {
            return;
          }
          this.cfg = fresh;
          this.rev = fresh.rev;
        }).catch((): void => {
        });
      }
      this.bannerKind = 'warn';
      this.bannerText = t($r('app.string.at_rc_surface_stale'));
      return;
    }
    if (code === 'unknown_field') {
      const body: Record<string, Object> | null = this.errBody(e);
      const fields: Object[] | null = body !== null ? arrVal(body['fields']) : null;
      const parts: string[] = [];
      if (fields !== null) {
        for (const v of fields) {
          parts.push(String(v));
        }
      }
      this.bannerKind = 'err';
      this.bannerText = tf($r('app.string.at_rc_surface_unknown_field'), parts.join(', '));
      return;
    }
    if (code === 'no_writable_keys') {
      const body: Record<string, Object> | null = this.errBody(e);
      const arr: Object[] | null = body !== null ? arrVal(body['unsupported']) : null;
      const parts: string[] = [];
      if (arr !== null) {
        for (const u of arr) {
          const uo: Record<string, Object> | null = objOf(u);
          if (uo === null) {
            continue;
          }
          const key: string = typeof uo['key'] === 'string' ? uo['key'] as string : '';
          const reason: string = typeof uo['reason'] === 'string' ? uo['reason'] as string : '';
          parts.push(`${key}（${reason}）`);
        }
      }
      this.bannerKind = 'err';
      this.bannerText = tf($r('app.string.at_rc_surface_unsupported'), parts.join(', '));
      return;
    }
    if (code === 'invalid_value') {
      const body: Record<string, Object> | null = this.errBody(e);
      const key: string = body !== null && typeof body['key'] === 'string' ? body['key'] as string : '';
      const det: string = body !== null && typeof body['detail'] === 'string' ? body['detail'] as string : '';
      if (key.length > 0) {
        const next: Record<string, string> = {};
        for (const k of Object.keys(this.fieldErrs)) {
          next[k] = this.fieldErrs[k];
        }
        next[key] = det.length > 0 ? det : key;
        this.fieldErrs = next;
      }
      this.bannerKind = 'err';
      this.bannerText = det.length > 0 ? det : t($r('app.string.at_rc_save_failed'));
      return;
    }
    const sup: string[] = supportedRuntimeList(e);
    if (sup.length > 0) {
      this.phase = 'err';
      this.loadErr = tf($r('app.string.at_rc_surface_runtime_unknown'), sup.join(', '));
      this.bannerKind = '';
      this.bannerText = '';
      return;
    }
    if (status === 403) {
      this.readOnly = true;
      this.bannerKind = 'warn';
      this.bannerText = t($r('app.string.at_rc_surface_readonly'));
      return;
    }
    if (isGoneErr(e)) {
      this.phase = 'gone';
      return;
    }
    if (status === 502) {
      this.bannerKind = 'err';
      this.bannerText = `${t($r('app.string.at_rc_save_failed'))}（${describeAtError('', e)}）`;
      return;
    }
    this.bannerKind = 'err';
    this.bannerText = describeAtError('', e);
  }

  private errBody(e: Error): Record<string, Object> | null {
    if (!(e instanceof AtSurfaceError)) {
      return null;
    }
    const detail: string = (e as AtSurfaceError).detail;
    if (detail.length === 0) {
      return null;
    }
    try {
      return objOf(JSON.parse(detail));
    } catch (err) {
      return null;
    }
  }

  private async rollback(): Promise<void> {
    if (this.saving || this.rollingBack || this.noWrite() || this.revStack.length === 0) {
      return;
    }
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.rollingBack = true;
    this.bannerKind = '';
    this.bannerText = '';
    const prevRev: string = this.rev;
    try {
      const wr: ConfigWriteResult = await rollbackMemberConfig(c, this.member, this.revStack[0]);
      await this.afterWrite(wr, prevRev);
    } catch (e) {
      this.onWriteError(e instanceof Error ? e : new Error(String(e)));
    } finally {
      this.rollingBack = false;
    }
  }

  private resetDrafts(): void {
    const s: RuntimeSurface | null = this.surface;
    if (s === null) {
      return;
    }
    const cfg: ConfigState | null = this.cfg;
    this.buildDrafts(s, cfg !== null ? cfg.values : {});
  }

  // Web noWrite = l1 !== true || readOnly（L2/无 token → 写入口全禁用）
  private noWrite(): boolean {
    return this.l1 !== true || this.readOnly;
  }

  // 「立即重启」（pendingRestart 非空才出按钮；Web handleRestartNow 同端点）
  private confirmRestart(): void {
    this.getUIContext().showAlertDialog({
      title: tf($r('app.string.at_team_restart_title'), this.member),
      message: t($r('app.string.at_team_restart_msg')),
      autoCancel: true,
      buttons: [
        {
          value: t($r('app.string.common_cancel')),
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {}
        },
        {
          value: t($r('app.string.at_team_restart')),
          fontColor: $r('app.color.status_error'),
          action: (): void => {
            void this.doRestart();
          }
        }
      ]
    });
  }

  private async doRestart(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.restarting = true;
    try {
      const r: Object = await wakeWorker(c, this.member, 'restart');
      void r;
      await this.loadAll();   // 重读后 pendingRestart 清空，提示与按钮消失
      // Web message.success("已发送重启") → App banner 同效
      this.bannerKind = 'ok';
      this.bannerText = t($r('app.string.at_rc_restart_sent'));
    } catch (e) {
      this.bannerKind = 'err';
      this.bannerText = e instanceof Error ? describeAtError('', e) : t($r('app.string.at_rc_save_failed'));
    } finally {
      this.restarting = false;
    }
  }

  // ---------- 草稿变更 ----------

  private cloneDrafts(s: SurfaceDrafts): SurfaceDrafts {
    const d: SurfaceDrafts = new SurfaceDrafts();
    for (const k of Object.keys(s.texts)) {
      d.texts[k] = s.texts[k];
    }
    for (const k of Object.keys(s.bools)) {
      d.bools[k] = s.bools[k];
    }
    for (const k of Object.keys(s.enumIdx)) {
      d.enumIdx[k] = s.enumIdx[k];
    }
    return d;
  }

  private clearFieldErr(key: string): void {
    if (this.fieldErrs[key] === undefined) {
      return;
    }
    const next: Record<string, string> = {};
    for (const k of Object.keys(this.fieldErrs)) {
      if (k !== key) {
        next[k] = this.fieldErrs[k];
      }
    }
    this.fieldErrs = next;
  }

  private onText(key: string, v: string): void {
    const d: SurfaceDrafts = this.cloneDrafts(this.drafts);
    d.texts[key] = v;
    this.drafts = d;
    this.clearFieldErr(key);
    this.bannerKind = '';
    this.bannerText = '';
  }

  private onBool(key: string, v: boolean): void {
    const d: SurfaceDrafts = this.cloneDrafts(this.drafts);
    d.bools[key] = v;
    this.drafts = d;
    this.bannerKind = '';
    this.bannerText = '';
  }

  private onEnum(key: string, v: number): void {
    const d: SurfaceDrafts = this.cloneDrafts(this.drafts);
    d.enumIdx[key] = v;
    this.drafts = d;
    this.clearFieldErr(key);
    this.bannerKind = '';
    this.bannerText = '';
  }

  // ---------- 展示辅助 ----------

  private isWildcard(f: SurfaceField): boolean {
    return countStarSegments(f.key) >= 1;
  }

  private cfgValues(): Record<string, Object> {
    const cfg: ConfigState | null = this.cfg;
    return cfg !== null ? cfg.values : {};
  }

  // 单星 → 逐条目 concrete 值；双星 → collectConcreteValues 全量（截断 5 条防刷屏）
  private wildcardRows(f: SurfaceField): string[] {
    const values: Record<string, Object> = this.cfgValues();
    const out: string[] = [];
    if (countStarSegments(f.key) === 1) {
      const entries: string[] = expandEntries(f.key, values);
      for (const entry of entries) {
        const parts: string[] = f.key.split('.');
        const idx: number = parts.indexOf('*');
        parts[idx] = entry;
        const concrete: string = parts.join('.');
        const v: Object | null = resolvePath(values, concrete);
        out.push(`${entry} = ${v === null ? '—' : this.jsonOf(v)}`);
      }
    } else {
      const vs: Object[] = collectConcreteValues(f.key, values);
      for (let i = 0; i < vs.length && i < 5; i++) {
        out.push(this.jsonOf(vs[i]));
      }
      if (vs.length > 5) {
        out.push(tf($r('app.string.at_rc_values_total'), vs.length));
      }
    }
    return out;
  }

  private jsonOf(v: Object): string {
    try {
      const s: string = JSON.stringify(v);
      return s.length > 120 ? `${s.substring(0, 120)}…` : s;
    } catch (e) {
      return String(v);
    }
  }

  // ---------- 构建 ----------

  // 面板主体（取数态 / 错误重试 / ready 字段族；内联与弹窗共用）。
  // 底部动作不在此：内联 = actionsRow 收尾，弹窗 = 标题栏 titleAction
  @Builder
  panelBody() {
    if (this.phase === 'loading') {
      Row({ space: 8 }) {
        LoadingProgress()
          .width(16)
          .height(16)
          .color(accentColor(this.isDark))
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .padding({ top: 24, bottom: 24 })
      .justifyContent(FlexAlign.Center)
    } else if (this.phase === 'err') {
      Column() {
        Text(this.loadErr)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .backgroundColor($r('app.color.danger_bg'))
          .borderRadius(8)
          .padding(10)
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
        Button(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .height(32)
          .margin({ top: 10 })
          .onClick((): void => {
            void this.loadAll();
          })
      }
      .width('100%')
      .padding({ top: 12, bottom: 12 })
    } else if (this.phase === 'ready' && this.surface !== null) {
      if (this.bannerText.length > 0) {
        this.bannerRow()
      }
      if (this.readOnly) {
        Text(t($r('app.string.at_rc_surface_readonly')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
          .margin({ top: 4 })
      }
      if (this.cfg !== null && this.cfg.pendingRestart.length > 0 && !this.readOnly) {
        Row() {
          Blank()
          Button(t($r('app.string.at_rc_surface_restart')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.card_bg'))
            .height(32)
            .enabled(!this.noWrite() && !this.restarting && !this.saving && !this.rollingBack)
            .onClick((): void => {
              this.confirmRestart();
            })
        }
        .width('100%')
        .margin({ top: 4 })
      }
      if (this.loadErr.length > 0) {
        Text(this.loadErr)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
          .margin({ top: 4 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      ForEach(this.surface.faces, (face: SurfaceFace): void => {
        this.faceBlock(face)
      }, (face: SurfaceFace, idx: number): string =>
        face.id.length > 0 ? face.id : `face-${idx}`)
    }
  }

  // 弹窗内容（noScroll：frame 不包外层 Scroll）：整面 surface 自滚。
  // 仓内口径：@BuilderParam 箭头内只调 @Builder 方法，不内联裸组件树
  @Builder
  sheetContent() {
    Scroll() {
      Column() {
        this.panelBody()
        if (this.phase === 'ready' && this.surface !== null) {
          this.changedCountText()
          this.revFooterText()
        }
      }
      .width('100%')
      .constraintSize({ minHeight: '100%' })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Auto)
  }

  build() {
    if (this.sheet) {
      // 弹窗承载：面板自持 DialogFrame（HumanFilesTrashPanel 先例）；
      // 回滚/重置/保存经 titleAction 进标题栏（插件口径）；noScroll →
      // 内容区自 Scroll（本面板无页签，整面 surface 滚动）
      DialogFrame({
        title: this.sheetTitle,
        onClose: (): void => {
          this.sheetOnClose();
        },
        noScroll: true,
        titleAction: (): void => {
          if (this.phase === 'ready' && this.surface !== null) {
            this.writeButtons()
          }
        },
        content: (): void => {
          this.sheetContent()
        }
      })
    } else {
    Column() {
      this.panelBody()
      if (this.phase === 'ready' && this.surface !== null) {
        this.actionsRow()
        this.revFooterText()
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  bannerRow() {
    Text(this.bannerText)
      .fontSize(UiTokens.fsCaption)
      .fontColor(this.bannerKind === 'err'
        ? $r('app.color.status_error')
        : (this.bannerKind === 'warn' ? $r('app.color.status_warning') : $r('app.color.status_success')))
      .backgroundColor(this.bannerKind === 'err'
        ? $r('app.color.danger_bg')
        : (this.bannerKind === 'warn' ? $r('app.color.warning_bg') : $r('app.color.success_bg')))
      .borderRadius(8)
      .padding(10)
      .width('100%')
      .wordBreak(WordBreak.BREAK_ALL)
      .margin({ top: 4 })
  }

  @Builder
  faceBlock(face: SurfaceFace) {
    Column() {
      Text(face.label.length > 0 ? face.label : face.id)
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
        .margin({ top: 12, bottom: 4 })
      ForEach(face.fields, (f: SurfaceField): void => {
        this.fieldBlock(f)
      }, (f: SurfaceField): string => f.key)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  fieldBlock(f: SurfaceField) {
    Column() {
      Row({ space: 6 }) {
        Text(f.label.length > 0 ? f.label : f.key)
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (f.unit.length > 0) {
          Text(f.unit)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
        }
        if (f.applies === 'restart' || f.applies === 'next-turn') {
          Text(f.applies)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(UiTokens.chipRadius)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Text(f.key)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .fontFamily(MONO)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 2 })

      if (this.isWildcard(f)) {
        this.wildcardBlock(f)
      } else if (f.type === 'boolean') {
        Row({ space: 8 }) {
          Toggle({ type: ToggleType.Switch, isOn: this.drafts.bools[f.key] ?? false })
            .enabled(!this.noWrite())
            .selectedColor(accentColor(this.isDark))
            .onChange((v: boolean): void => {
              this.onBool(f.key, v);
            })
          Text((this.drafts.bools[f.key] ?? false)
            ? t($r('app.string.at_rc_val_on'))
            : t($r('app.string.at_rc_val_off')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
        }
        .width('100%')
        .margin({ top: 6 })
        .alignItems(VerticalAlign.Center)
      } else if (f.enumValues.length > 0) {
        Row({ space: 6 }) {
          ForEach(f.enumValues, (opt: string, idx: number): void => {
            Text(opt)
              .fontSize(UiTokens.fsChip)
              .fontColor((this.drafts.enumIdx[f.key] ?? 0) === idx
                ? $r('app.color.text_primary_strong')
                : $r('app.color.text_secondary'))
              .backgroundColor((this.drafts.enumIdx[f.key] ?? 0) === idx
                ? accentColor(this.isDark)
                : $r('app.color.card_bg'))
              .borderRadius(UiTokens.chipRadius)
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .constraintSize({ maxWidth: 160 })
              .enabled(!this.noWrite())
              .onClick((): void => {
                this.onEnum(f.key, idx);
              })
          }, (opt: string): string => opt)
        }
        .width('100%')
        .margin({ top: 6 })
      } else {
        this.fieldInput(f)
      }

      if (this.fieldErrs[f.key] !== undefined && (this.fieldErrs[f.key] ?? '').length > 0) {
        Text(this.fieldErrs[f.key] ?? '')
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .margin({ top: 4 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      if (f.sensitive && f.type !== 'boolean' && !this.isWildcard(f)) {
        Text(t($r('app.string.at_rc_surface_secret_hint')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 4 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 10, right: 10, top: 8, bottom: 10 })
    .borderRadius(10)
    .backgroundColor($r('app.color.card_bg'))
    .margin({ bottom: 8 })
  }

  @Builder
  wildcardBlock(f: SurfaceField) {
    Column() {
      Text(t($r('app.string.at_rc_surface_wildcard_ro')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: 6 })
      ForEach(this.wildcardRows(f), (row: string, idx: number): void => {
        Text(row)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .fontFamily(MONO)
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
      }, (row: string, idx: number): string => `w${idx}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  fieldInput(f: SurfaceField) {
    if (f.type === 'record' || f.type === 'object') {
      TextInput({ placeholder: t($r('app.string.at_rc_surface_obj_ph')),
        text: this.drafts.texts[f.key] ?? '' })
        .type(InputType.Normal)
        .height(72)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .fontSize(UiTokens.fsCaption)
        .fontFamily(MONO)
        .enabled(!this.noWrite())
        .width('100%')
        .margin({ top: 6 })
        .onChange((v: string): void => {
          this.onText(f.key, v);
        })
    } else if (f.type === 'secret') {
      TextInput({ placeholder: t($r('app.string.at_rc_surface_secret_ph')),
        text: this.drafts.texts[f.key] ?? '' })
        .type(InputType.Password)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .fontSize(UiTokens.fsBody)
        .enabled(!this.noWrite())
        .width('100%')
        .margin({ top: 6 })
        .onChange((v: string): void => {
          this.onText(f.key, v);
        })
    } else if (f.type === 'number') {
      TextInput({ placeholder: '', text: this.drafts.texts[f.key] ?? '' })
        .type(InputType.Number)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .fontSize(UiTokens.fsBody)
        .enabled(!this.noWrite())
        .width('100%')
        .margin({ top: 6 })
        .onChange((v: string): void => {
          this.onText(f.key, v);
        })
    } else {
      // string / array（CSV）
      TextInput({ placeholder: f.type === 'array' ? t($r('app.string.at_rc_surface_arr_ph')) : '',
        text: this.drafts.texts[f.key] ?? '' })
        .type(InputType.Normal)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .fontSize(UiTokens.fsBody)
        .enabled(!this.noWrite())
        .width('100%')
        .margin({ top: 6 })
        .onChange((v: string): void => {
          this.onText(f.key, v);
        })
    }
  }

  // 变更计数文案（内联 = actionsRow 头部；弹窗 = 内容区底部，按钮已进标题栏）
  @Builder
  changedCountText() {
    Text(tf($r('app.string.at_rc_surface_changed'), this.changedCount()))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .margin({ top: 10, bottom: 6 })
  }

  // rev footer（Web L410-413：rev 前 8 位 · 已生效/待生效）
  @Builder
  revFooterText() {
    if (this.cfg !== null) {
      Text(tf($r('app.string.at_rc_rev_footer'), this.cfg.rev.slice(0, 8),
        this.cfg.applied === 'applied'
          ? t($r('app.string.at_rc_rev_applied')) : t($r('app.string.at_rc_rev_pending'))))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: 2 })
    }
  }

  // 写按钮组（回滚/重置/保存）：内联 = actionsRow 尾部；弹窗 = 标题栏
  // titleAction（插件口径：头部动作按钮在标题栏 ✕ 左边）
  @Builder
  writeButtons() {
    if (this.revStack.length > 0 && !this.noWrite()) {
      Button(t($r('app.string.at_rc_surface_rollback')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .height(32)
        .enabled(!this.saving && !this.rollingBack)
        .onClick((): void => {
          void this.rollback();
        })
    }
    Button(t($r('app.string.at_rc_reset')))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_secondary'))
      .backgroundColor($r('app.color.card_bg'))
      .height(32)
      .margin({ left: 8 })
      .enabled(!this.readOnly && !this.saving && !this.rollingBack)
      .onClick((): void => {
        this.resetDrafts();
      })
    Button(t($r('app.string.common_save')))
      .fontSize(UiTokens.fsCaption)
      .fontColor('#FFFFFFFF')
      .backgroundColor(accentColor(this.isDark))
      .height(32)
      .margin({ left: 8 })
      .enabled(!this.readOnly && !this.saving && !this.rollingBack)
      .onClick((): void => {
        void this.save();
      })
  }

  @Builder
  actionsRow() {
    Row() {
      Text(tf($r('app.string.at_rc_surface_changed'), this.changedCount()))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
      Blank()
      this.writeButtons()
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ top: 10, bottom: 6 })
  }
}
