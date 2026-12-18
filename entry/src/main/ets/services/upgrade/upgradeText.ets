/*
 * 运行时升级 · 文案与颜色。
 *
 * 只做「派生桶/作业状态 → 文案或 Resource」：行状态 chip 文案/色、作业状态标签/色、
 * 升级禁用原因、检查更新错误与单 Worker 探测失败文案、批量/单 Worker 完成 toast 文案、
 * 批量失败行文案。状态判定在 upgradeCore.ets；请求/轮询/确认框仍留在组件壳。
 *
 * 行为保持（与旧面板 RuntimeUpgradePanel 同名方法/表达式逐条等价）：i18n 键、回退链与旧代码逐字一致；不新增/不删文案。
 */
import { t, tf } from '../I18n';
import { describeAtError } from '../ConnectionService';
import { UpgradeJob, UpgradeRow, jobFailReasonOf, rowStatusColorKindOf, rowStatusKindOf } from './upgradeCore';
import { upgradeStateColor, upgradeStateLabel } from '../AtUpgrade';

// 行状态 chip 文案（旧 rowStatusKey）
export function rowStatusKeyOf(r: UpgradeRow, latestAll: string): Resource {
  const kind: string = rowStatusKindOf(r, latestAll);
  if (kind === 'skip') {
    return $r('app.string.at_upgrade_status_skip');
  }
  if (kind === 'nosupport') {
    return $r('app.string.at_upgrade_status_nosupport');
  }
  if (kind === 'available') {
    return $r('app.string.at_upgrade_status_available');
  }
  if (kind === 'latest') {
    return $r('app.string.at_upgrade_status_latest');
  }
  return $r('app.string.at_upgrade_status_unknown');
}

// 行状态 chip 颜色（旧 rowStatusColor）
export function rowStatusColorOf(r: UpgradeRow, latestAll: string): Resource {
  const kind: string = rowStatusColorKindOf(r, latestAll);
  if (kind === 'tertiary') {
    return $r('app.color.text_tertiary');
  }
  if (kind === 'error') {
    return $r('app.color.status_error');
  }
  if (kind === 'success') {
    return $r('app.color.status_success');
  }
  return $r('app.color.status_warning');
}

// 作业状态标签（旧 jobStateLabel：有 state 走 AtUpgrade 映射，否则「查询中」）
export function jobStateLabelOf(j: UpgradeJob | null): Resource {
  const s: string = j !== null ? j.state : '';
  return s.length > 0 ? upgradeStateLabel(s) : $r('app.string.at_upgrade_job_querying');
}

// 作业状态标签色（旧 jobStateColor：有 state 走 AtUpgrade 映射，否则三级文字色）
export function jobStateColorOf(j: UpgradeJob | null): Resource {
  const s: string = j !== null ? j.state : '';
  return s.length > 0 ? upgradeStateColor(s) : $r('app.color.text_tertiary');
}

// 升级禁用原因（旧 upgradeDisabledReason；任务书口径：禁用必须给原因）
export function upgradeDisabledReasonOf(triggering: boolean, jobActive: boolean, canPick: boolean,
  status: string, checkRowErr: string): string {
  if (triggering || jobActive) {
    return t($r('app.string.at_upgrade_single_disabled_running'));
  }
  if (!canPick) {
    return t($r('app.string.at_upgrade_single_disabled_check'));
  }
  if (status === 'unknown') {
    return checkRowErr.length > 0
      ? tf($r('app.string.at_upgrade_single_disabled_unknown_err'), checkRowErr)
      : t($r('app.string.at_upgrade_single_disabled_unknown'));
  }
  return t($r('app.string.at_upgrade_single_disabled_same'));
}

// 检查更新请求级错误（旧 checkAll / checkSingle catch：describeAtError(检查更新, e)）
export function upgradeCheckErrOf(e: Error): string {
  return describeAtError(t($r('app.string.at_upgrade_check')), e);
}

// 单 Worker 节点版本探测失败原因（旧 probeSingleNode catch：message 优先，空回退统一文案）
export function singleProbeFailTextOf(e: Error): string {
  return e.message.length > 0 ? e.message : t($r('app.string.at_upgrade_probe_fail'));
}

// 批量失败行（旧 finishBatch：tf(at_upgrade_batch_fail_line, name, reason)）
export function batchFailLineTextOf(name: string, reason: string): string {
  return tf($r('app.string.at_upgrade_batch_fail_line'), name, reason);
}

// 批量完成 toast（旧 finishBatch：成功 N / 失败 M）
export function batchDoneToastOf(ok: number, failCount: number): string {
  return tf($r('app.string.at_upgrade_batch_done'), ok, failCount);
}

// 单 Worker 成功 toast（旧 finishSingle）
export function singleDoneOkToastOf(worker: string): string {
  return tf($r('app.string.at_upgrade_single_done_ok'), worker);
}

// 单 Worker 失败 toast（旧 finishSingle：reason 取 reason → state → '—'）
export function singleDoneFailToastOf(worker: string, j: UpgradeJob | null): string {
  return tf($r('app.string.at_upgrade_single_done_fail'), worker, jobFailReasonOf(j));
}
