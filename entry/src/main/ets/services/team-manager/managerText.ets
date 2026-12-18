/*
 * Manager 详情面板 · 文案与颜色。
 *
 * 只做「原始值/派生结果 → 文案或 Resource」：摘要卡文案（模型/SOUL/AGENTS/Skills/MCP/Env）、
 * 模型连通性卡状态与模型行、日志卡副标题、探测提示、动作 toast 文案。
 * 派生判定在 managerCore.ets；接口请求、轮询、确认框与状态归属仍在组件壳 / 各卡片组件。
 *
 * 行为保持（与旧面板 TeamManagerPane 同名方法/表达式逐条等价）：i18n 键、回退链与旧代码逐字一致；不新增/不删文案。
 * 注意：模型连通性「未探测」与「不通」分开（unknown/缺回报 = 尚未探测，绝不是失败）。
 */
import { t, tf } from '../I18n';
import { ManagerFullDetail, ManagerInfo, ManagerProbeQueued } from '../AtTeam';
import {
  managerEnvCountOf,
  managerMcpNamesOf,
  managerModelBaseOf,
  managerSkillsTextOf,
  managerStatusKindOf
} from './managerCore';

// 摘要卡加载中/未配置占位（full 未就绪/旧版无字段 → 诚实降级「未配置」）
export function managerLoadingTextOf(fullLoading: boolean): string {
  return fullLoading ? t($r('app.string.common_loading')) : t($r('app.string.at_mgr_not_configured'));
}

// 连通性状态词（ok → 连通；failed → 不通；其余 = 尚未探测）
export function managerConnStatusTextOf(status: string): string {
  const kind: string = managerStatusKindOf(status);
  if (kind === 'ok') {
    return t($r('app.string.at_mgr_conn_ok'));
  }
  if (kind === 'failed') {
    return t($r('app.string.at_mgr_conn_failed'));
  }
  return t($r('app.string.at_mgr_conn_not_probed'));
}

// 连通性卡模型行：mconnModel 优先 → manager.model 兜底 → 未配置；
// provider 不在 model-status 契约里（取 Manager spec 的 modelProvider，不臆造）；
// 未配置时追加「 · 未配置」。
export function managerConnModelTextOf(mconnModel: string, managerModel: string, provider: string,
  configured: boolean): string {
  let model: string = mconnModel;
  if (model.length === 0) {
    model = managerModel;
  }
  if (model.length === 0) {
    return t($r('app.string.at_mgr_not_configured'));
  }
  let out: string = provider.length > 0 ? `${model} · ${provider}` : model;
  if (!configured) {
    out = `${out} · ${t($r('app.string.at_mgr_not_configured'))}`;
  }
  return out;
}

// 模型摘要卡：base（manager.model → full.model）→ loading/未配置；有 provider 拼 ` · provider`
export function managerModelSummaryTextOf(manager: ManagerInfo | null, full: ManagerFullDetail | null,
  fullLoading: boolean): string {
  const base: string = managerModelBaseOf(manager, full);
  if (base.length === 0) {
    return managerLoadingTextOf(fullLoading);
  }
  if (full !== null && full.modelProvider.length > 0) {
    return `${base} · ${full.modelProvider}`;
  }
  return base;
}

// SOUL.md / AGENTS.md 摘要卡：非空 → 「N 字符」；空 → loading/未配置
export function managerDocSummaryTextOf(full: ManagerFullDetail | null, kind: string,
  fullLoading: boolean): string {
  const s: string = full === null ? '' : (kind === 'soul' ? full.soul : full.agents);
  if (s.length > 0) {
    return tf($r('app.string.at_mgr_chars'), s.length);
  }
  return managerLoadingTextOf(fullLoading);
}

// Skills 摘要卡：前 4 个 + 溢出计数；空 → loading/未配置
export function managerSkillsSummaryTextOf(full: ManagerFullDetail | null, fullLoading: boolean): string {
  const skills: string[] = full === null ? [] : full.skills;
  if (skills.length > 0) {
    return managerSkillsTextOf(skills);
  }
  return managerLoadingTextOf(fullLoading);
}

// MCP 摘要卡：名串；空 → loading/未配置
export function managerMcpSummaryTextOf(full: ManagerFullDetail | null, fullLoading: boolean): string {
  const names: string = managerMcpNamesOf(full);
  if (names.length > 0) {
    return names;
  }
  return managerLoadingTextOf(fullLoading);
}

// Env 摘要卡：N 项；空 → loading/未配置
export function managerEnvSummaryTextOf(full: ManagerFullDetail | null, fullLoading: boolean): string {
  const n: number = managerEnvCountOf(full);
  if (n > 0) {
    return tf($r('app.string.at_mgr_env_items'), n);
  }
  return managerLoadingTextOf(fullLoading);
}

// 容器日志卡副标题（idle/ok → 副标题；loading/missing/forbidden/error 各给状态键）
export function managerLogsSubtitleKeyOf(state: string): Resource {
  if (state === 'loading') {
    return $r('app.string.common_loading');
  }
  if (state === 'missing') {
    return $r('app.string.at_mgr_logs_missing');
  }
  if (state === 'forbidden') {
    return $r('app.string.at_mgr_logs_forbidden');
  }
  if (state === 'error') {
    return $r('app.string.at_mgr_logs_failed');
  }
  return $r('app.string.at_mgr_logs_sub');
}

// 探测提交后的提示：异步 pending → 「已提交，等待回执」；同步 200 → message 优先，空回退同文案
export function managerProbeQueuedNoteOf(q: ManagerProbeQueued, pending: boolean): string {
  return pending
    ? t($r('app.string.at_mgr_conn_queued'))
    : (q.message.length > 0 ? q.message : t($r('app.string.at_mgr_conn_queued')));
}

// 探测失败提示：400/409/5xx/网络 → 原样透出服务端 message（不伪造成功）
export function managerProbeFailNoteOf(err: Error): string {
  return `${t($r('app.string.at_ops_ver_probe_fail'))}: ${err.message}`;
}

// 探测 403 提示：卡保留、撤掉探测按钮、诚实说明（需管理员/负责人）
export function managerProbeForbiddenNoteOf(): string {
  return t($r('app.string.at_mgr_conn_forbidden'));
}

// 生命周期动作成功 toast（Running → 唤醒已发送；其余 → 休眠已发送）
export function managerStateToastTextOf(target: string): string {
  return target === 'Running'
    ? t($r('app.string.at_mgr_wake_sent'))
    : t($r('app.string.at_mgr_sleep_sent'));
}

// 重启成功 toast
export function managerRestartSentToastOf(): string {
  return t($r('app.string.at_mgr_restart_sent'));
}

// 配置保存成功 toast
export function managerSavedToastOf(): string {
  return t($r('app.string.common_saved'));
}

// 生命周期/配置动作失败文案：服务端 failText 优先，空回退统一失败文案
export function managerActFailTextOf(failText: string): string {
  return failText.length > 0 ? failText : t($r('app.string.at_mgr_act_fail'));
}
