/*
 * 工作流数据层（barrel）—— 实现位于 services/workflow/，本文件仅再导出。
 *
 * 域划分：
 * - wfTypes   模型类 + 共享缓存 TTL 常量
 * - wfFetch   请求通道（controller 平面）+ 端点抓取 + 干预操作（pause/resume/complete/取消/replan）
 * - wfBoard   状态口径（归组/着色/看板分列/节点配色）+ 时间助手
 * - wfParse   事件装配（Web mapProjectWorkflow 同字段）+ 明细解析 + 房间名富化 + task meta execution 解析
 * - wfCache   30s 进程内缓存 + 在飞去重 + 正源/降级轨加载
 * - wfDagLive 聊天卡 live overlay + 房间↔项目匹配（旧 buildWorkflowDag 已随
 *   死代码清理删除；拓扑布局改由 components/WfPanelsTopo.buildTopoDagLayered 提供）
 *
 * 消费方 import 路径零改动：import ... from '.../services/AtWorkflow'。
 */

export {
  ArtifactsFetchResult,
  WorkflowCardItem,
  WfNode,
  WfInterrupt,
  TaskTransition,
  TaskDetail,
  TaskExecutionArtifact,
  TaskExecutionOperation,
  TaskExecutionCheckpoint,
  TaskExecutionMeta,
  LoopTask,
  LoopInfo,
  ProjectTransitionEvent,
  WorkflowEvent,
  WfLoadResult,
  ArtifactItem,
  DagEdge,
  DagLayout,
  DagNode,
  DagBadge,
  DagBuildOpts,
  WfEventPage,
  AtWfError,
  ProjectSignalSourceEvent,
  ProjectSignalEvent,
  WfSignalPage
} from './workflow/wfTypes';
export {
  DagPrefs,
  dagPrefsCached,
  loadDagPrefs,
  rememberDagPrefs
} from './workflow/wfDagPrefs';
export {
  fetchProjectSummaries,
  loadProjectsLocal,
  fetchProjectWorkflowDetail,
  fetchTaskExecution,
  fetchProjectHistory,
  fetchProjectHistorySnapshot,
  fetchProjectTransitionEvents,
  fetchProjectSignalEvents,
  fetchArtifacts,
  artifactApiPath,
  pauseProject,
  resumeProject,
  completeProject,
  cancelTask,
  replanProject,
  parseReplanTasks,
  replanSeedJson
} from './workflow/wfFetch';
export {
  wfGroup,
  wfStatusColor,
  wfTaskStatusColor,
  wfItemLabel,
  BOARD_COLUMNS,
  boardColumnOf,
  boardColumnColor,
  isTerminalNodeStatus,
  statusRank,
  shortIdOf,
  failTextOf,
  DagNodeColor,
  dagNodeColor,
  isoToMs,
  projectActivityTs,
  wfClock
} from './workflow/wfBoard';
export { parseTaskDetails, taskExecutionOf } from './workflow/wfParse';
export { invalidateWorkflowCache, fetchWorkflowProjects } from './workflow/wfCache';
export { fetchWorkflowEventForProject } from './workflow/wfFetch';
export {
  WfLiveOverlay,
  liveOverlayFromEvent,
  isTerminalRunStatus,
  roomMatchesProject,
  activityProjectFor
} from './workflow/wfDagLive';
