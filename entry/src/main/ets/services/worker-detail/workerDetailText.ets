/*
 * Worker 详情 · 文案与展示派生。
 *
 * 只做「值 → 文案 / 行模型 / 资源卡定义」：模型摘要行、运行时版本行、非 QwenPaw 提示、
 * 检查点 kind 标签、镜像拉取失败诊断、生命周期失败文案、审批错误提示、资源卡列表与标题。
 *
 * 行为保持（与旧面板 TeamWorkerDetail 同名方法逐条等价）：
 *   - 模型摘要：model 空 → 「未配置」；有 provider → 「model · provider」；
 *   - 运行时版本行：非 L1 → ''；有探测结果 → 「产品名 版本」/ error；探测失败 → 原因；否则「…」；
 *   - 生命周期失败文案：含 'externally managed' → 外部托管说明；否则「动作失败：原文」；
 *   - 资源卡：cfg 非 qwenpaw 时由 surfaceReady 驱动（文案换 surface 卡说明）；wfiles/plugins 仅
 *     qwenpaw 且探针通过出卡；env 仅显式 false（L2 遮蔽）隐藏；llm/upgrade 仅 qwenpaw 出卡；res 恒出。
 * 注意：runtimeGated/isQwenpawRuntime 仍由页面/组件从 TeamHelpers 判定后以布尔传入（服务层不依赖 components）；
 * runtimeLabel 由调用方以 labelOf 回调传入（服务层不依赖 components/team/TeamHelpers）。
 */
import { t, tf } from '../I18n';
import { WorkerInfo, workerPullFailureOf, WorkerPullFailure } from '../AtTeam';
import { NodeVersion } from '../AtNodeVersion';
import { modelOf } from './workerDetailCore';

// 资源卡定义（插件 ResourceCards ResourceCardDef 同形：id / 标题 / 副题）
export class ResCardDef {
  id: string = '';
  title: string = '';
  desc: string = '';

  constructor(id: string, title: string, desc: string) {
    this.id = id;
    this.title = title;
    this.desc = desc;
  }
}

// 模型摘要（插件 WorkerDetailPane：model · provider；缺省显「未配置」）
export function modelLineOf(info: WorkerInfo | null): string {
  const model: string = modelOf(info);
  if (model.length === 0) {
    return t($r('app.string.at_st_none'));
  }
  if (info !== null && info.modelProvider.length > 0) {
    return `${model} · ${info.modelProvider}`;
  }
  return model;
}

// 运行时版本行：非 L1 → 空占位；探测中 → …；成功 → 「产品名 版本」；
// 失败 → 原因文本（无 hover 环境，移动端直接把 tooltip 原因铺出来）。
// runtimeLabel 由调用方以 labelOf 传入（服务层不依赖 components/team/TeamHelpers）。
export function runtimeVersionLineOf(l1: boolean, nodeVer: NodeVersion | null,
  nodeVerErr: string, labelOf: (runtime: string) => string): string {
  if (!l1) {
    return '';
  }
  if (nodeVer !== null) {
    if (nodeVer.runtimeVersion.length > 0) {
      return `${labelOf(nodeVer.runtime)} ${nodeVer.runtimeVersion}`;
    }
    return nodeVer.runtimeVersionError.length > 0 ? nodeVer.runtimeVersionError : '';
  }
  if (nodeVerErr.length > 0) {
    return nodeVerErr;
  }
  return '…';
}

// 非 QwenPaw 运行时提示（插件 WorkerDetailPane 顶部 RuntimeNotice 同款；头与审批段共用）
export function runtimeNoticeTextOf(runtime: string): string {
  return `${t($r('app.string.at_runtime_only_notice'))}（${runtime}）`;
}

// 检查点 kind 标签（auto/snap/safety → i18n；其余原样透出）
export function cpKindLabelOf(kind: string): string {
  if (kind === 'auto') {
    return t($r('app.string.at_team_cp_auto'));
  }
  if (kind === 'snap') {
    return t($r('app.string.at_team_cp_snap'));
  }
  if (kind === 'safety') {
    return t($r('app.string.at_team_cp_safety'));
  }
  return kind;
}

// 镜像拉取失败诊断（#367 imagePullFailure 同口径）：只还原 image + HTTP 状态，
// 不展示原始 message（可能含 registry 敏感细节）；无匹配 → ''（不渲染行）
export function lifecyclePullTextOf(info: WorkerInfo | null): string {
  const w: WorkerInfo | null = info;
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

// 生命周期动作失败文案：服务端拒绝/网络失败如实透出（不本地假装成功）；
// #1824 外部托管 409（message = "worker container is externally managed"）→ 说明文案
export function lifecycleActionFailTextOf(failText: string): string {
  const raw: string = failText.length > 0 ? failText : t($r('app.string.at_team_action_fail'));
  if (raw.toLowerCase().indexOf('externally managed') >= 0) {
    return t($r('app.string.at_team_worker_external_managed'));
  }
  return tf($r('app.string.at_team_worker_action_failed'), raw);
}

// 审批加载错误提示（401/403 → 权限文案；upstreamGone 404/502 → 精确诊断；其余静默保持空）
export function approvalLoadNoteOf(status: number, gone: boolean, errMsg: string): string {
  if (status === 401 || status === 403) {
    return t($r('app.string.at_appr_perm_error'));
  }
  if (gone) {
    return errMsg;
  }
  return '';
}

// 审批设置失败 toast（非 401/403 分支：动作失败 + 原文）
export function approvalSetFailToastOf(errMsg: string): string {
  return `${t($r('app.string.at_appr_set_failed'))}: ${errMsg}`;
}

// 资源卡列表（顺序/出卡门控与拆分前 resCards 逐条等价；gated/envHidden 由调用方判定）
export function resCardsOf(gated: boolean, surfaceReady: boolean, wfilesSupported: boolean,
  pluginsSupported: boolean, envHidden: boolean): ResCardDef[] {
  const out: ResCardDef[] = [];
  // 插件 ResourceCards：非 qwenpaw 隐藏 QwenPaw-only 卡
  // （LLM 调优；其余通用卡保留）。运行配置卡（cfg）改 surface 驱动：
  // 非 qwenpaw 且有 surface（探针 2xx）时同样出卡，面板换 WorkerSurfaceRcPanel
  if (!gated || surfaceReady) {
    out.push(new ResCardDef('cfg', t($r('app.string.at_rc_title')),
      gated ? t($r('app.string.at_rc_surface_card_desc')) : t($r('app.string.at_team_card_cfg_desc'))));
  }
  out.push(new ResCardDef('cli', t($r('app.string.at_team_card_cli')),
    t($r('app.string.at_team_card_cli_desc'))));
  // 工作区文件（知识库）——版本门：能力探测通过才出卡（Web ResourceCards
  // wfilesSupported 门控同形；卡序紧跟 cli 之后同序）；qwenpawOnly → gated 隐藏
  if (!gated && wfilesSupported) {
    out.push(new ResCardDef('wfiles', t($r('app.string.at_team_card_wfiles')),
      t($r('app.string.at_team_card_wfiles_desc'))));
  }
  // Worker 插件（只读）——版本门同形（探针 2xx 出卡 / 404 隐藏）；
  // qwenpawOnly → gated 隐藏（插件 ResourceCards plugins 卡同门）
  if (!gated && pluginsSupported) {
    out.push(new ResCardDef('plugins', t($r('app.string.at_team_card_plugins')),
      t($r('app.string.at_team_card_plugins_desc'))));
  }
  // env 卡门控 = 字段驱动（Web ResourceCards
  // `worker.envEditable !== false` 同语义）：仅显式 false（L2 遮蔽）隐藏；
  // 字段缺失（旧 Controller / 列表投影）照常出卡，面板内降级
  if (!envHidden) {
    out.push(new ResCardDef('env', t($r('app.string.at_team_card_env')),
      t($r('app.string.at_team_card_env_desc'))));
  }
  if (!gated) {
    out.push(new ResCardDef('llm', t($r('app.string.at_team_card_llm')),
      t($r('app.string.at_team_card_llm_desc'))));
    // 运行时升级（就地）——qwenpawOnly 同 llm 门（Web ResourceCards upgrade
    // 卡同门，无版本探针：L1 门在面板内）；单 worker 紧凑模式（Web
    // SingleWorkerBody 同语义，批量流留 OpsPage）
    out.push(new ResCardDef('upgrade', t($r('app.string.at_team_card_upgrade')),
      t($r('app.string.at_team_card_upgrade_desc'))));
  }
  out.push(new ResCardDef('res', t($r('app.string.at_team_card_res')),
    t($r('app.string.at_team_card_res_desc'))));
  return out;
}

// 资源卡弹窗标题：按 id 反查定义；找不到回退「资源卡」分区标题（旧 cardTitleOf 同口径）
export function resCardTitleOf(gated: boolean, surfaceReady: boolean, wfilesSupported: boolean,
  pluginsSupported: boolean, envHidden: boolean, id: string): string {
  for (const c of resCardsOf(gated, surfaceReady, wfilesSupported, pluginsSupported, envHidden)) {
    if (c.id === id) {
      return c.title;
    }
  }
  return t($r('app.string.at_team_resource_cards'));
}
