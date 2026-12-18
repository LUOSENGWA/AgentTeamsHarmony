/*
 * Manager 详情面板 · 纯逻辑。
 *
 * 零 ArkUI、零 i18n（文案/颜色见 managerText.ets）；只做「状态 → 派生值」：
 *   - 头部/状态行基础值：显示名、相位点取值、状态词、运行时、休眠判定；
 *   - 摘要派生：模型 base、SOUL/AGENTS 正文、Skills 列表串、MCP 名串、Env 计数；
 *   - 模型连通性：探测门（防连点 + 状态门）、异步 202 回执 pending 判定、轮询回执匹配；
 *   - 生命周期/配置：状态体（{state}）、配置三值基准/dirty/保存体（{config} 整对象替换）；
 *   - 日志：错误分档（managerLogErrorKind）仍由数据层给，本模块只做 kind → state 映射。
 *
 * 行为保持（与旧面板 TeamManagerPane 同名方法/表达式逐条等价）：
 *   - dispatch/摘要空值回退链（manager.model → full.model → 未配置；loading 文案由 text 层判）；
 *   - 探测最小间隔 2s（MCONN_PROBE_MIN_MS）、2.5s × 8 轮询窗口（MCONN_POLL_MS/MCONN_POLL_TRIES）；
 *   - 回执匹配：requestId 相等，或 checkedAt 变化，或 status 变化（任一命中即取回执）；
 *   - 配置保存体 trim 三值 + 整对象替换 {config:{heartbeatInterval,workerIdleTimeout,notifyChannel}}；
 *   - 状态体 {state: target}。
 *
 * 注：代际语义（managerName 变化复位/迟到按 managerName 丢弃）与写路径互斥（acting/cfgSaving/
 * mconnProbing）留在组件壳；本模块不接触连接、弹窗或存储。
 */
import {
  ManagerInfo,
  ManagerFullDetail,
  ManagerModelHealth,
  ManagerProbeQueued
} from '../AtTeam';

// 模型连通性：gateway-probe 对 Manager model kind 是**异步 202**（上游
// harness_health.go:65-91），回执经 GET /managers/{name}/health 取；
// 2.5s × 8 = 20s 等待窗口，超时保留「已提交，等待 Harness 回执」文案。
export const MCONN_POLL_MS: number = 2500;
export const MCONN_POLL_TRIES: number = 8;
// 探测最小间隔（防连点；与 mconnProbing 重入门双保险）
export const MCONN_PROBE_MIN_MS: number = 2000;

// 状态卡头部：显示名（manager.name → 传入 managerName → '–'）
export function managerHeaderNameOf(m: ManagerInfo | null, managerName: string): string {
  return m !== null ? m.name : (managerName.length > 0 ? managerName : '–');
}

// 状态点色值入参（有 state 取 state，否则 phase；空串 = 数据未到）
export function managerStateDotOf(m: ManagerInfo | null): string {
  return m !== null ? (m.state.length > 0 ? m.state : m.phase) : '';
}

// 状态词（有 state 取 state，否则 '–'）
export function managerStateTextOf(m: ManagerInfo | null): string {
  return m !== null && m.state.length > 0 ? m.state : '–';
}

export function managerRuntimeOf(m: ManagerInfo | null): string {
  return m !== null ? m.runtime : '';
}

// 休眠态（Sleeping / Stopped → 显示「唤醒」，否则显示「休眠」）
export function managerSleepingOf(m: ManagerInfo | null): boolean {
  return m !== null && (m.state === 'Sleeping' || m.state === 'Stopped');
}

// 模型摘要 base：manager.model 优先，空则 full.model（都空 = ''）
export function managerModelBaseOf(m: ManagerInfo | null, f: ManagerFullDetail | null): string {
  let base: string = m !== null ? m.model : '';
  if (base.length === 0 && f !== null) {
    base = f.model;
  }
  return base;
}

// SOUL.md / AGENTS.md 正文（full 未就绪 = ''）
export function managerDocTextOf(f: ManagerFullDetail | null, kind: string): string {
  return f === null ? '' : (kind === 'soul' ? f.soul : f.agents);
}

// Skills 摘要：前 4 个逗号连接，超出追加 ` +N`
export function managerSkillsTextOf(skills: string[]): string {
  if (skills.length === 0) {
    return '';
  }
  let s: string = skills.slice(0, 4).join(', ');
  if (skills.length > 4) {
    s = `${s} +${skills.length - 4}`;
  }
  return s;
}

// MCP 名串（逗号连接；无 server = ''）
export function managerMcpNamesOf(f: ManagerFullDetail | null): string {
  if (f === null || f.mcpServers.length === 0) {
    return '';
  }
  const names: string[] = [];
  for (const m of f.mcpServers) {
    names.push(m.name);
  }
  return names.join(', ');
}

// Env 条目数（Object.keys(env).length）
export function managerEnvCountOf(f: ManagerFullDetail | null): number {
  return f === null ? 0 : Object.keys(f.env).length;
}

// 配置三值基准（full.config 缺失 = 三个空串，旧 Controller 降级）
export function managerCfgBaseOf(f: ManagerFullDetail | null): string[] {
  const b = f === null ? null : f.config;
  if (b === null) {
    return ['', '', ''];
  }
  return [b.heartbeatInterval, b.workerIdleTimeout, b.notifyChannel];
}

// 配置草稿 dirty（三值任一与基准不同）
export function managerCfgDirtyOf(f: ManagerFullDetail | null, heartbeat: string, idle: string,
  channel: string): boolean {
  const b: string[] = managerCfgBaseOf(f);
  return heartbeat !== b[0] || idle !== b[1] || channel !== b[2];
}

// 配置保存体（PUT {config} 整对象替换；三值 trim 后写入）
export function managerCfgBodyOf(heartbeat: string, idle: string, channel: string): Record<string, Object | null> {
  const cfg: Record<string, Object> = {};
  cfg['heartbeatInterval'] = heartbeat.trim();
  cfg['workerIdleTimeout'] = idle.trim();
  cfg['notifyChannel'] = channel.trim();
  const body: Record<string, Object | null> = {};
  body['config'] = cfg;
  return body;
}

// 状态写体（唤醒/休眠 desired-state）
export function managerStateBodyOf(target: string): Record<string, Object | null> {
  const body: Record<string, Object | null> = {};
  body['state'] = target;
  return body;
}

// 探测门：probing 中 / 卡不在 ok / 距上次探测 < 2s → 拒绝（防重入 + 防连点）
export function managerProbeAllowedOf(now: number, probeAtMs: number, probing: boolean, state: string): boolean {
  return !(probing || state !== 'ok' || now - probeAtMs < MCONN_PROBE_MIN_MS);
}

// 202 回执是否异步 pending（queued 或 status==='pending'；否则按同步 200 透出 message）
export function managerProbePendingOf(q: ManagerProbeQueued): boolean {
  return q.queued || q.status === 'pending';
}

// 轮询回执匹配：requestId 相等，或 checkedAt 变化，或 status 变化（任一命中）
export function managerProbeMatchedOf(h: ManagerModelHealth, requestId: string, beforeStatus: string,
  beforeChecked: string): boolean {
  return (requestId.length > 0 && h.requestId === requestId)
    || (h.checkedAt.length > 0 && h.checkedAt !== beforeChecked)
    || (h.status.length > 0 && h.status !== beforeStatus);
}

// 连通状态词桶：'ok' | 'failed' | 'not_probed'（unknown/空 = 尚未探测，绝不呈现为失败）
export function managerStatusKindOf(status: string): string {
  if (status === 'ok') {
    return 'ok';
  }
  if (status === 'failed') {
    return 'failed';
  }
  return 'not_probed';
}

// 日志错误 kind → 日志卡状态（missing/forbidden 保留；其余 error）
export function managerLogsStateOf(kind: string): string {
  if (kind === 'missing') {
    return 'missing';
  }
  if (kind === 'forbidden') {
    return 'forbidden';
  }
  return 'error';
}
