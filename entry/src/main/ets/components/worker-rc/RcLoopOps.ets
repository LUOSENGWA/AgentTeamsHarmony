/*
 * RcLoopOps.ets —— Loop 模式 CRUD 网络操作（续自
 * WorkerRcPanel.ets 拆出）：目录 + 自定义并拉、
 * 新建整块 JSON、按模板创建（slash 占用查重 + nonce + 模板 gates
 * 序列化）、启停整块回写、删除。全部经依赖袋 RcLoopOpsCtx（值 +
 * setter 回调）驱动；父壳保留 refreshConnection、@State 写回与
 * getUIContext 删除确认弹窗。Web Core L132-158 / L729-828 同语义。
 */
import { AtConnection } from '../../services/ConnectionStore';
import {
  WorkerLoopModeInfo, WorkerLoopCustomMode, WorkerLoopGateConfig,
  LoopGateDef, LOOP_GATE_DEFS,
  fetchWorkerLoops, fetchWorkerLoopCustoms,
  createWorkerLoopCustom, updateWorkerLoopCustom, deleteWorkerLoopCustom,
  parseLoopCustomMode, loopCustomToRecord, loopNonce
} from '../../services/WorkerRc';
import { recOf } from '../../services/JsonUtil';
import { t } from '../../services/I18n';

// 错误文案人话化（纪律：错误态人话，禁裸 HTTP 码）：
// 'HTTP {code}: {detail}' → detail 段；裸 'HTTP {code}'（无 detail）→ ''
// （调用方回落人话兜底）；网络 classifyError 文案（无 HTTP 前缀，已人话）→ 原文。
// Web httpErrorDetail 对裸码会回显 'HTTP {code}'，此处按纪律改为回落兜底（偏差注记）。
export function rcHumanize(e: Error, fallback: string): string {
  const m: string = e.message;
  if (m.length === 0) {
    return fallback;
  }
  if (m.indexOf('HTTP ') === 0) {
    const sep: number = m.indexOf(': ', 5);
    if (sep >= 0) {
      const d: string = m.slice(sep + 2);
      return d.length > 0 ? d : fallback;
    }
    return fallback;
  }
  return m;
}

// Loop CRUD 依赖袋（父壳 refreshConnection 后构建；状态写回一律经回调）
export class RcLoopOpsCtx {
  conn: AtConnection | null = null;
  workerName: string = '';
  customs: WorkerLoopCustomMode[] | null = null;
  newJson: string = '';
  tmplName: string = '';
  tmplCmd: string = '';
  tmplDesc: string = '';
  // 管道预览 gate 序列（模板序列 × 勾选，父壳预计算）
  previewGates: string[] = [];
  setLoopsLoading: (v: boolean) => void = (_v: boolean): void => {};
  setLoopsResult: (a: WorkerLoopModeInfo[] | null,
    b: WorkerLoopCustomMode[] | null, err: string) => void =
    (_a: WorkerLoopModeInfo[] | null, _b: WorkerLoopCustomMode[] | null,
      _err: string): void => {};
  setBusy: (id: string) => void = (_id: string): void => {};
  setMsg: (kind: string, text: string) => void =
    (_kind: string, _text: string): void => {};
  setCreating: (v: boolean) => void = (_v: boolean): void => {};
  setNewJson: (v: string) => void = (_v: string): void => {};
  setTmplBusy: (v: boolean) => void = (_v: boolean): void => {};
  // 模板创建成功后清表单（tmplOpen=false + 三字段清空）
  setTmplFormReset: () => void = (): void => {};
}

// 目录 + 自定义并拉（Web loadLoops：Promise.all；失败 → null + loopsErr）
export async function rcLoadLoops(ctx: RcLoopOpsCtx): Promise<void> {
  ctx.setLoopsLoading(true);
  const conn: AtConnection | null = ctx.conn;
  if (conn === null) {
    ctx.setLoopsResult(null, null, t($r('app.string.at_rc_loop_load_failed')));
    ctx.setLoopsLoading(false);
    return;
  }
  try {
    const a: WorkerLoopModeInfo[] = await fetchWorkerLoops(conn, ctx.workerName);
    const b: WorkerLoopCustomMode[] = await fetchWorkerLoopCustoms(conn, ctx.workerName);
    ctx.setLoopsResult(a, b, '');
  } catch (e) {
    const err: Error = e instanceof Error ? e : new Error(String(e));
    ctx.setLoopsResult(null, null, rcHumanize(err, t($r('app.string.at_rc_loop_load_failed'))));
  } finally {
    ctx.setLoopsLoading(false);
  }
}

// 新建（Web createCustom：JSON.parse + 非数组对象 + id 非空 + 创建 + 重拉）
export async function rcCreateCustom(ctx: RcLoopOpsCtx): Promise<void> {
  const o: Record<string, Object> | null = recOf(JSON.parse(ctx.newJson));
  if (o === null) {
    ctx.setMsg('err', t($r('app.string.at_rc_inv_loop_json')));
    return;
  }
  const m: WorkerLoopCustomMode = parseLoopCustomMode(o);
  if (m.id.trim().length === 0) {
    ctx.setMsg('err', t($r('app.string.at_rc_loop_new_id_empty')));
    return;
  }
  const conn: AtConnection | null = ctx.conn;
  if (conn === null) {
    ctx.setMsg('err', t($r('app.string.at_rc_loop_save_failed')));
    return;
  }
  ctx.setBusy('__create__');
  ctx.setMsg('', '');
  try {
    await createWorkerLoopCustom(conn, ctx.workerName, m);
    ctx.setNewJson('');
    ctx.setCreating(false);
    ctx.setMsg('ok', t($r('app.string.at_rc_loop_created')));
    void rcLoadLoops(ctx);
  } catch (e) {
    const err: Error = e instanceof Error ? e : new Error(String(e));
    ctx.setMsg('err', rcHumanize(err, t($r('app.string.at_rc_loop_save_failed'))));
  } finally {
    ctx.setBusy('');
  }
}

// 按模板创建（Web createViaTemplate L757-799 同语义：nm 非空 → cmd 归一
// 去前导斜杠 → slash 占用查重 → nonce + 模板 gates 序列化 → 创建）
export async function rcCreateViaTemplate(ctx: RcLoopOpsCtx): Promise<void> {
  const nm: string = ctx.tmplName.trim();
  if (nm.length === 0) {
    ctx.setMsg('err', t($r('app.string.at_rc_loop_name_empty')));
    return;
  }
  let cmd: string = ctx.tmplCmd.trim().length > 0 ? ctx.tmplCmd.trim() : nm;
  cmd = cmd.replace(/^\/+/, '');
  const existing: WorkerLoopCustomMode[] = ctx.customs ?? [];
  for (const m of existing) {
    if (m.slashCommand === cmd) {
      ctx.setMsg('err', t($r('app.string.at_rc_loop_cmd_taken')));
      return;
    }
  }
  const conn: AtConnection | null = ctx.conn;
  if (conn === null) {
    ctx.setMsg('err', t($r('app.string.at_rc_loop_save_failed')));
    return;
  }
  const nonce: string = loopNonce();
  const m: WorkerLoopCustomMode = new WorkerLoopCustomMode();
  m.id = nm;
  m.name = nm;
  m.description = ctx.tmplDesc.trim().length > 0
    ? ctx.tmplDesc.trim() : t($r('app.string.at_rc_loop_desc_default'));
  m.slashCommand = cmd;
  m.enabled = true;
  const gates: WorkerLoopGateConfig[] = [];
  for (const g of ctx.previewGates) {
    const gc: WorkerLoopGateConfig = new WorkerLoopGateConfig();
    const def: LoopGateDef | null = LOOP_GATE_DEFS[g] ?? null;
    if (def === null) {
      continue;
    }
    gc.id = `${g}-${nonce}`;
    gc.type = g;
    gc.enabled = true;
    gc.hasEnabled = true;
    // 入参 Record 分支必返 Record（递归深拷），收窄回字段类型
    gc.params = rcCopyGateDefaults(def.defaults) as Record<string, Object>;
    gates.push(gc);
  }
  m.gates = gates;
  ctx.setTmplBusy(true);
  ctx.setMsg('', '');
  try {
    await createWorkerLoopCustom(conn, ctx.workerName, m);
    ctx.setTmplFormReset();
    ctx.setMsg('ok', t($r('app.string.at_rc_loop_created_tmpl')));
    void rcLoadLoops(ctx);
  } catch (e) {
    const err: Error = e instanceof Error ? e : new Error(String(e));
    ctx.setMsg('err', rcHumanize(err, t($r('app.string.at_rc_loop_save_failed'))));
  } finally {
    ctx.setTmplBusy(false);
  }
}

// 启停（Web toggleCustom：PUT 整块回写 {…m, enabled}）
export async function rcToggleCustom(ctx: RcLoopOpsCtx, m: WorkerLoopCustomMode,
  enabled: boolean): Promise<void> {
  const conn: AtConnection | null = ctx.conn;
  if (conn === null) {
    ctx.setMsg('err', t($r('app.string.at_rc_loop_save_failed')));
    return;
  }
  const next: WorkerLoopCustomMode = parseLoopCustomMode(loopCustomToRecord(m));
  next.enabled = enabled;
  ctx.setBusy(m.id);
  ctx.setMsg('', '');
  try {
    await updateWorkerLoopCustom(conn, ctx.workerName, m.id, next);
    ctx.setMsg('ok', t($r('app.string.at_rc_loop_updated')));
    void rcLoadLoops(ctx);
  } catch (e) {
    const err: Error = e instanceof Error ? e : new Error(String(e));
    ctx.setMsg('err', rcHumanize(err, t($r('app.string.at_rc_loop_save_failed'))));
  } finally {
    ctx.setBusy('');
  }
}

// 删除（网络执行；确认弹窗留父壳 getUIContext）
export async function rcRemoveCustom(ctx: RcLoopOpsCtx, m: WorkerLoopCustomMode): Promise<void> {
  const conn: AtConnection | null = ctx.conn;
  if (conn === null) {
    ctx.setMsg('err', t($r('app.string.at_rc_loop_save_failed')));
    return;
  }
  ctx.setBusy(m.id);
  ctx.setMsg('', '');
  try {
    await deleteWorkerLoopCustom(conn, ctx.workerName, m.id);
    ctx.setMsg('ok', t($r('app.string.at_rc_loop_deleted')));
    void rcLoadLoops(ctx);
  } catch (e) {
    const err: Error = e instanceof Error ? e : new Error(String(e));
    ctx.setMsg('err', rcHumanize(err, t($r('app.string.at_rc_loop_save_failed'))));
  } finally {
    ctx.setBusy('');
  }
}

// gate 默认参数深拷（面板侧本地版——WorkerRc.copyGateDefaults 未导出；
// record/数组逐层浅拷即深，避 bad-deep-clone-check）
function rcCopyGateDefaults(v: Object): Object {
  if (Array.isArray(v)) {
    const arr: Object[] = [];
    // 索引循环（Array.isArray 收窄后 for-of 元素推 any → arkts-no-any-unknown）
    for (let i = 0; i < v.length; i++) {
      arr.push(rcCopyGateDefaults(v[i]));
    }
    return arr;
  }
  const rec: Record<string, Object> | null = recOf(v);
  if (rec !== null) {
    const out: Record<string, Object> = {};
    for (const k of Object.keys(rec)) {
      out[k] = rcCopyGateDefaults(rec[k]);
    }
    return out;
  }
  return v;
}
