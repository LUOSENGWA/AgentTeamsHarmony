/*
 * 团队管理拆分模块共享件：
 * 纯函数（状态色 / 角色名 / 运行时名 / 心跳时间）+ chipTag 芯片 builder。
 * 原 TeamPage 内联实现按字面量平移，供 components/team/ 子组件共用。
 */
import { LengthMetrics } from '@kit.ArkUI';
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import {
  WorkerInfo, WorkerPullFailure, shortTimeOf,
  workerExternallyManaged, workerLifecycleUpdating, workerLifecycleRetrying,
  workerLifecycleFailed, workerPullFailureOf
} from '../../services/AtTeam';

// CRD phase → 状态点颜色（error/fail 红、ready/running/active 绿、sleep/stop/off 灰、余黄）
export function phaseColor(phase: string): ResourceColor {
  const p: string = phase.toLowerCase();
  if (p.indexOf('error') >= 0 || p.indexOf('fail') >= 0) {
    return $r('app.color.status_error');
  }
  if (p.indexOf('ready') >= 0 || p.indexOf('running') >= 0 || p.indexOf('active') >= 0) {
    return $r('app.color.status_success');
  }
  if (p.indexOf('sleep') >= 0 || p.indexOf('stop') >= 0 || p.indexOf('off') >= 0) {
    return $r('app.color.status_idle');
  }
  return $r('app.color.status_warning');
}

export function roleTag(role: string): string {
  if (role === 'team_leader' || role === 'leader') {
    return t($r('app.string.at_team_role_leader'));
  }
  if (role === 'critic') {
    return t($r('app.string.at_team_role_critic'));
  }
  if (role === 'worker') {
    return t($r('app.string.at_team_role_worker'));
  }
  return t($r('app.string.at_team_role_unknown'));
}

export function spawnStatusTag(status: string): string {
  if (status === 'running') {
    return t($r('app.string.at_team_spawn_running'));
  }
  if (status === 'done') {
    return t($r('app.string.at_team_spawn_done'));
  }
  return t($r('app.string.at_team_spawn_idle'));
}

export function spawnStatusColor(status: string): ResourceColor {
  if (status === 'running') {
    return $r('app.color.stat_running');
  }
  if (status === 'done') {
    return $r('app.color.status_success');
  }
  return $r('app.color.status_idle');
}

// 运行时显示名（CRD runtime 值 → 产品名；Web RUNTIME_LABELS 同款）
export function runtimeLabel(runtime: string): string {
  if (runtime === 'qwenpaw') {
    return t($r('app.string.at_runtime_qwenpaw'));
  }
  if (runtime === 'copaw') {
    return t($r('app.string.at_runtime_copaw'));
  }
  if (runtime === 'openclaw') {
    return t($r('app.string.at_runtime_openclaw'));
  }
  if (runtime === 'hermes') {
    return t($r('app.string.at_runtime_hermes'));
  }
  if (runtime === 'openhuman') {
    return t($r('app.string.at_runtime_openhuman'));
  }
  if (runtime === 'deepseek-harness') {
    return t($r('app.string.at_runtime_harness'));
  }
  return runtime.length > 0 ? runtime : '–';
}

export function isQwenpawRuntime(runtime: string): boolean {
  return runtime.trim().toLowerCase() === 'qwenpaw';
}

// 插件 runtimeGuard.isQwenpawOnlyDisabled 同判据：runtime 空/未上报 →
// 放行（老 worker 不误伤）；仅明确非 qwenpaw 时隐藏/禁用 QwenPaw-only 能力。
export function runtimeGated(runtime: string): boolean {
  const r: string = runtime.trim().toLowerCase();
  return r.length > 0 && r !== 'qwenpaw';
}

// 心跳时间格式化（Web fmtTime 口径）：空 → ''（不显）；非法 → 原串；
// 合法 → shortTimeOf（MM-DD HH:mm）
export function hbTimeOf(iso: string): string {
  if (iso.length === 0) {
    return '';
  }
  const ms: number = Date.parse(iso);
  if (isNaN(ms)) {
    return iso;
  }
  return shortTimeOf(ms);
}

// 芯片：文本限宽 140vp + 省略（managerRow 长版本/runtime 值窄屏不撑破行）
@Builder
export function chipTag(label: string, bg: ResourceColor, fg: ResourceColor, gap: number = 6) {
  Text(label)
    .fontSize(UiTokens.fsChip)
    .fontColor(fg)
    .backgroundColor(bg)
    .borderRadius(UiTokens.chipRadius)
    .padding({ left: 6, right: 6, top: 1, bottom: 1 })
    .margin({ left: gap })
    .maxLines(1)
    .textOverflow({ overflow: TextOverflow.Ellipsis })
    .constraintSize({ maxWidth: 140 })
}

// ── Worker 生命周期徽标（上游 Web #367 列表与拓扑行补齐）──────────────
// 判定一律复用 services/team/teamTypes.ets 的既有 helper（不重复造逻辑）；展示口径对齐
// 上游 Web 端契约：
//   - `worker-phase-summary.tsx:9-16`：failed 优先；`updating && !retrying` 才显 Updating；
//   - `:20-27`：external 显外部标记、`(failed || retrying)` 显失败/重试、imagePullFailure 显拉取失败；
//   - `worker-activity.ts:60-66`：imagePullFailure 只还原 image + HTTP 状态（不透出原始 message）。
// 展示顺序 = 失败 > 重试中 > 更新中 > 镜像拉取失败 > 外部托管。
// 旧控制器（无 updating/retrying/containerManaged 新字段）且 worker 正常态：
// `workerLifecycleBadgeVisible` 恒 false → 调用方不渲染任何节点，行与改造前一致。
export function workerLifecycleBadgeVisible(w: WorkerInfo | null): boolean {
  return workerLifecycleFailed(w) || workerLifecycleUpdating(w) || workerExternallyManaged(w);
}

// 镜像拉取失败短文案（上游 Web imagePullFailure 同口径）；
// 无匹配 → ''（不渲染该 chip）。
export function workerPullBadgeText(w: WorkerInfo | null): string {
  if (w === null) {
    return '';
  }
  const p: WorkerPullFailure = workerPullFailureOf(w.message);
  if (!p.found) {
    return '';
  }
  const target: string = p.status.length > 0 ? `${p.image} · HTTP ${p.status}` : p.image;
  return tf($r('app.string.at_team_worker_pull_failed'), target);
}

// ForEach 关键帧（徽标相关状态）：updating/retrying/失败/外部托管/拉取诊断任一变化 → key 变化
// → 行重建，规避「ForEach 同 key 复用子组件、@Prop 不刷新」（ArkUI ForEach「数据变化不渲染」；
// 与 ChatRoomContextUi.contextRowKeyOf / ChatRoomRows.msgKey 同口径）。
// 无信号（含 workers 尚未加载的 null、旧控制器正常态）恒 `0000` → key 稳定、零重建。
export function workerLifecycleKeyOf(w: WorkerInfo | null): string {
  if (w === null) {
    return '0000';
  }
  const failed: string = workerLifecycleFailed(w) ? '1' : '0';
  const retrying: string = workerLifecycleRetrying(w) ? '1' : '0';
  const updating: string = workerLifecycleUpdating(w) ? '1' : '0';
  const external: string = workerExternallyManaged(w) ? '1' : '0';
  const pull: WorkerPullFailure = workerPullFailureOf(w.message);
  const bits: string = `${failed}${retrying}${updating}${external}`;
  const pullKey: string = pull.found ? `${pull.image}/${pull.status}` : '';
  return pullKey.length > 0 ? `${bits}:${pullKey}` : bits;
}

// 徽标行 builder 入参（单参数对象字面量按引用传递 → 状态变化可刷新，见 @Builder 按引用传参说明；
// 用 @Builder 而非自定义组件：避免新增 @performance/avoid-overusing-custom-component-check 告警，
// 与既有 chipTag/行内 builder 风格一致）。
export class WorkerBadgeParams {
  worker: WorkerInfo | null = null;
}

// 徽标行（成员列表行 + 拓扑行共用）：仅 `workerLifecycleBadgeVisible` 为真时由父级条件渲染。
@Builder
export function workerLifecycleBadges(params: WorkerBadgeParams) {
  Flex({
    wrap: FlexWrap.Wrap,
    alignItems: ItemAlign.Center,
    space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(4) }
  }) {
    if (workerLifecycleFailed(params.worker)) {
      chipTag(t($r('app.string.at_team_worker_lifecycle_failed')),
        $r('app.color.card_bg'), $r('app.color.status_error'), 0)
    }
    if (workerLifecycleRetrying(params.worker)) {
      chipTag(t($r('app.string.at_team_worker_retrying')),
        $r('app.color.card_bg'), $r('app.color.status_warning'), 0)
    }
    if (workerLifecycleUpdating(params.worker)) {
      chipTag(t($r('app.string.at_team_worker_updating')),
        $r('app.color.card_bg'), $r('app.color.status_warning'), 0)
    }
    if (workerPullBadgeText(params.worker).length > 0) {
      chipTag(workerPullBadgeText(params.worker),
        $r('app.color.card_bg'), $r('app.color.status_error'), 0)
    }
    if (workerExternallyManaged(params.worker)) {
      chipTag(t($r('app.string.at_team_worker_external_badge')),
        $r('app.color.card_bg'), $r('app.color.text_secondary'), 0)
    }
  }
  .width('100%')
}
