// 工作流四视图切换状态机（纯函数，无 UI 依赖；自 WorkflowBoard.onBoardView 抽出）。
// 决策与副作用分离：resolveWfViewAction 按（当前视图, 目标视图, 环境）决策 action，
// 调用方（WorkflowBoard.onBoardView）按 action.kind 执行副作用
// （view/rememberView/rememberPage/swapRoute/stack.pop）。
//
// 行为契约 = Web WorkflowBoard.tsx 四视图 Segmented 五条语义（分支注释逐条对应先例）：
//  ① 点已选中段 = no-op（不换视图、不收详情）；
//  ② 分栏 + 详情视图 → 右栏 swapRoute 就地换视图（换窗语义，不叠页）；
//  ③ 分栏 + 非详情视图 → 右栏若是项目详情则 pop（切视图收起详情，与 Web 同语义）；
//  ④ 宽屏（非分栏）+ 非详情视图 = 只换左栏形态（右栏无详情可显，Web 同形态亦不开）；
//  ⑤ 宽屏（非分栏）+ 详情视图 = 右栏就地展示详情（恒显，无开关）。
//  窄屏：钻取已是独立窗口（覆盖本组件），chip 在钻取窗口下不可达
//  （列表在窗口内可见）→ 状态机统一退化 switch-left，无窄屏专属分支。
//
// 自测覆盖：3 env × 2 当前视图 × 2 目标视图 = 12 组合 + detailRunId 回落组。

// 视图名（单一来源；WorkflowBoard 保留同名 const 别名以兼容全部既有引用）
export const WF_VIEW_BOARD: string = 'board';
export const WF_VIEW_TOPO: string = 'topo';

// 右栏栈顶层路径名（仅两值；调用方经 stack.getAllPathName() 顶层解析后传入）
export const WF_SLOT_PROJECT: string = 'wfproject';
export const WF_SLOT_NONE: string = 'none';

// action kind（五态联合）
export const WF_ACT_NOOP: string = 'noop';
export const WF_ACT_SWITCH_LEFT: string = 'switch-left';
export const WF_ACT_SWAP_RIGHT: string = 'swap-right';
export const WF_ACT_POP_RIGHT: string = 'pop-right';
export const WF_ACT_SHOW_DETAIL: string = 'show-detail';

// 切换环境（调用方在 onBoardView 内解析后传入；状态机本身纯决策、零状态）
export class WfViewEnv {
  // 平台分栏（横屏宽屏平台 Split：右栏为独立导航栏，本组件只作左栏）
  isSplit: boolean = false;
  // 宽屏（pageW >= BP_2COL，非分栏 master-detail 恒显双栏）
  isWide: boolean = false;
  // 右栏栈顶层：WF_SLOT_PROJECT | WF_SLOT_NONE（仅分栏有意义）
  slot: string = WF_SLOT_NONE;
  // 详情视图该展示的项目 runId：调用方按 Web topoEvent「find(topoRun) || withNodes[0]」口径解析
  // （选中有效 → 选中，否则回落首个 nodes 非空的项目；'' = 无项目可回落）
  detailRunId: string = '';
}

// 决策结果（kind 五态；runId 仅 swap-right / show-detail 非空）
export class WfViewAction {
  kind: string = WF_ACT_NOOP;
  runId: string = '';
}

// 详情视图 = 卡片 / 拓扑（与 WorkflowBoard.isDetailView 同判据，单一来源在此）
export function isWfDetailView(view: string): boolean {
  return view === WF_VIEW_TOPO;
}

// 视图切换决策（纯函数：同输入恒同输出，副作用全在调用方执行器）。
// 契约见文件头五条语义；分支注释逐条对应 Web 先例。
export function resolveWfViewAction(view: string, nextView: string, env: WfViewEnv): WfViewAction {
  const action: WfViewAction = new WfViewAction();
  // ① 点已选中段 = no-op（不换视图、不收详情——Web Segmented 点 active 段无动作；
  //    此前 App 此处曾误收宽屏双栏，原注释「点已选中段 = no-op」同义）
  if (nextView === view) {
    return action;
  }
  if (isWfDetailView(nextView)) {
    // 目标 = 详情视图（拓扑）
    if (env.isSplit) {
      // ② 分栏 + 详情视图 → 右栏 swapRoute 就地换视图（换窗语义，不叠页）
      if (env.detailRunId.length > 0) {
        action.kind = WF_ACT_SWAP_RIGHT;
        action.runId = env.detailRunId;
      } else {
        // 无项目可回落（刷新后 events 全空）：只换左栏形态，右栏保持原状
        action.kind = WF_ACT_SWITCH_LEFT;
      }
      return action;
    }
    if (env.isWide) {
      // ⑤ 宽屏（非分栏）详情 = 右栏就地展示详情（恒显，无开关）
      if (env.detailRunId.length > 0) {
        action.kind = WF_ACT_SHOW_DETAIL;
        action.runId = env.detailRunId;
      } else {
        // 无项目可回落：只换左栏形态（右栏无详情可显）
        action.kind = WF_ACT_SWITCH_LEFT;
      }
      return action;
    }
    // 窄屏：钻取是独立窗口（覆盖本组件），chip 不可达；只换形态
    action.kind = WF_ACT_SWITCH_LEFT;
    return action;
  }
  // 目标 = 非详情视图（列表 / 看板）
  if (env.isSplit && env.slot === WF_SLOT_PROJECT) {
    // ③ 分栏 + 非详情视图 → 右栏若是项目详情则 pop（切视图收起详情，与 Web 同语义）
    action.kind = WF_ACT_POP_RIGHT;
    return action;
  }
  // ④ 宽屏（非分栏）非详情 = 只换左栏形态（右栏无详情可显，Web 同形态亦不开）；
  // 分栏但右栏非项目详情 / 窄屏不可达 → 同样只换左栏形态
  action.kind = WF_ACT_SWITCH_LEFT;
  return action;
}
