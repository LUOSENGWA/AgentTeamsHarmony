/*
 * Worker 详情 · 纯数据派生。
 *
 * 零 ArkUI、零 i18n（文案/颜色见 workerDetailText.ets）；只做「info/group/状态 → 派生值」：
 *   - 头部：头像首字母、相位文案（info.phase 回退 group.phase）、状态矛盾判定、团队/模型/运行时/
 *     容器态回退链、镜像 tag 版本、心跳行可见性、Skill/MCP 摘要与列表；
 *   - 生命周期：休眠/重启判定、拉起就绪门、外部托管/更新中/重试中/失败信号、镜像拉取失败诊断；
 *   - 检查点：前 N 条截取、错误分档（QwenPaw 2.1 不可用 / HTTP 404 需升级 / 其余可读错误）、
 *     条目标题截断；
 *   - loop 预算文案；资源卡弹窗的 runtime/image 透传值。
 *
 * 行为保持（与旧面板 TeamWorkerDetail 同名方法逐条等价）：
 *   - 相位/团队/模型/运行时/容器态回退链与拆分前一致（info 空 → group/team 回退）；
 *   - 状态矛盾：容器非 running 直接矛盾；容器 running 且 CR state 不在 {空,running,ready,active} 才矛盾；
 *   - 拉起就绪门：ensureReadyUnsupported 置位即隐藏；phase 空也隐藏（仅非 Running/Ready 才显）；
 *   - 检查点错误分档按 message 子串（'QwenPaw 2.1' → unavailable；'HTTP 404' → upgrade；其余 error）；
 *   - 资源卡 id 顺序：cfg → cli → wfiles → plugins → env → llm → upgrade → res（与旧 resCards 逐条一致）。
 * 注意：scope/代际门（workerName 比对丢弃迟到响应）、busy 写路径互斥、弹窗打开/关闭与轮询仍留在页面壳。
 */
import {
  CheckpointNode,
  McpServerInfo,
  WorkerInfo,
  WorkerSpawnGroup,
  workerExternallyManaged,
  workerLifecycleFailed,
  workerLifecycleRetrying,
  workerLifecycleUpdating
} from '../AtTeam';
import { imageTag } from '../AtNodeVersion';

// 头像首字母（空名 → '?'）
export function initialOf(name: string): string {
  return name.length > 0 ? name.slice(0, 1).toUpperCase() : '?';
}

// 相位文案：Worker CR 优先，回退拓扑树分组
export function phaseTextOf(info: WorkerInfo | null, groupPhase: string): string {
  return info !== null ? info.phase : groupPhase;
}

// 状态矛盾判定（Web isPhaseInconsistent 同款）：容器 running 而 Worker CR
// 状态不在容差集（空/running/ready/active）才算矛盾；容器非 running 时
// CR 侧任意状态都不矛盾
export function inconsistentOf(info: WorkerInfo | null): boolean {
  const w: WorkerInfo | null = info;
  if (w === null || w.containerState.length === 0) {
    return false;
  }
  const c: string = w.containerState.toLowerCase();
  if (c !== 'running') {
    return true;
  }
  const s: string = (w.state.length > 0 ? w.state : '').toLowerCase();
  return !(s === '' || s === 'running' || s === 'ready' || s === 'active');
}

// 团队回退：info.team 非空优先，否则宿主传入的 team
export function teamOf(info: WorkerInfo | null, fallbackTeam: string): string {
  const w: WorkerInfo | null = info;
  if (w !== null && w.team.length > 0) {
    return w.team;
  }
  return fallbackTeam;
}

export function modelOf(info: WorkerInfo | null): string {
  return info !== null ? info.model : '';
}

// 运行时回退：info.runtime 非空优先，否则拓扑树分组 runtime
export function runtimeOf(info: WorkerInfo | null, fallbackRuntime: string): string {
  const w: WorkerInfo | null = info;
  if (w !== null && w.runtime.length > 0) {
    return w.runtime;
  }
  return fallbackRuntime;
}

export function containerStateOf(info: WorkerInfo | null): string {
  return info !== null ? info.containerState : '';
}

export function imageOf(info: WorkerInfo | null): string {
  return info !== null ? info.image : '';
}

// 资源管理面板 runtime 透传：info.runtime 非空优先，否则 'qwenpaw'（旧 resCardBody 内联三元）
export function resPanelRuntimeOf(info: WorkerInfo | null): string {
  return info !== null
    ? (info.runtime.length > 0 ? info.runtime : 'qwenpaw')
    : 'qwenpaw';
}

// AgentTeams 版本 = 镜像 tag（CRD image 正源；10/17 口径：发布版本 ≠ 运行时版本）
export function atVersionOf(info: WorkerInfo | null): string {
  const w: WorkerInfo | null = info;
  if (w === null || w.image.length === 0) {
    return '';
  }
  return imageTag(w.image);
}

export function heartbeatVisibleOf(info: WorkerInfo | null): boolean {
  const w: WorkerInfo | null = info;
  if (w === null) {
    return false;
  }
  return w.agentStatus.length > 0 || w.runningTaskCount > 0 ||
    w.lastRunAt.length > 0 || w.lastFinishAt.length > 0;
}

export function agentStatusOf(info: WorkerInfo | null): string {
  return info !== null ? info.agentStatus : '';
}

export function runningCountOf(info: WorkerInfo | null): number {
  return info !== null ? info.runningTaskCount : 0;
}

export function lastRunOf(info: WorkerInfo | null): string {
  return info !== null ? info.lastRunAt : '';
}

export function lastFinishOf(info: WorkerInfo | null): string {
  return info !== null ? info.lastFinishAt : '';
}

export function skillsOf(info: WorkerInfo | null): string {
  const w: WorkerInfo | null = info;
  if (w === null || w.skills.length === 0) {
    return '';
  }
  return w.skills.join(', ');
}

export function skillsListOf(info: WorkerInfo | null): string[] {
  return info !== null ? info.skills : [];
}

export function mcpServersOf(info: WorkerInfo | null): McpServerInfo[] {
  return info !== null ? info.mcpServers : [];
}

export function mcpOf(info: WorkerInfo | null): string {
  const names: string[] = [];
  for (const m of mcpServersOf(info)) {
    names.push(m.name);
  }
  return names.join(', ');
}

// 休眠判定（Web WorkerManage L422 同款）：phase Sleeping/Stopped = 已休眠
export function sleepingOf(phase: string): boolean {
  const p: string = phase.toLowerCase();
  return p === 'sleeping' || p === 'stopped';
}

export function restartingOf(containerState: string): boolean {
  return containerState.toLowerCase() === 'restarting';
}

// 拉起就绪门（插件 shouldShowEnsureReady：phase 非 Running/Ready 才显）
export function showEnsureReadyOf(unsupported: boolean, phase: string): boolean {
  if (unsupported) {
    return false;
  }
  const p: string = phase.toLowerCase();
  return p.length > 0 && p !== 'running' && p !== 'ready';
}

// 外部托管容器（#1824）：containerManaged 显式 false → 生命周期动作禁用 + 说明
export function externallyManagedOf(info: WorkerInfo | null): boolean {
  return workerExternallyManaged(info);
}

// 生命周期状态块可见性（#1805/#367/#1824）：仅更新中/重试中/已观测失败/外部托管有信号时渲染
export function lifecycleSignalVisibleOf(info: WorkerInfo | null): boolean {
  return workerLifecycleUpdating(info) || workerLifecycleRetrying(info) ||
    workerLifecycleFailed(info) || externallyManagedOf(info);
}

// loop 预算行文案：state 空 → ''；有 mode 名 → 「state · mode」
export function loopBudgetOf(state: string, modeName: string): string {
  if (state.length === 0) {
    return '';
  }
  return modeName.length > 0 ? `${state} · ${modeName}` : state;
}

// 检查点条目标题：query 优先回退 subject，超 40 字截断加省略号
export function cpSubjectOf(n: CheckpointNode): string {
  const s: string = n.query.length > 0 ? n.query : n.subject;
  return s.length > 40 ? s.slice(0, 40) + '…' : s;
}

// 检查点图前 N 条（旧 loadCheckpoint 内联循环：最多 5 条）
export function topCheckpointNodesOf(nodes: CheckpointNode[], max: number): CheckpointNode[] {
  const top: CheckpointNode[] = [];
  for (let i = 0; i < nodes.length && i < max; i++) {
    top.push(nodes[i]);
  }
  return top;
}

// 检查点错误分档（旧 loadCheckpoint catch 内联子串判定）
export function cpErrorStateOf(msg: string): string {
  if (msg.indexOf('QwenPaw 2.1') >= 0) {
    return 'unavailable';
  }
  if (msg.indexOf('HTTP 404') >= 0) {
    return 'upgrade';
  }
  return 'error';
}
