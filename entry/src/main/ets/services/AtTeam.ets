/*
 * 团队管理（Team）数据层（barrel）—— 实现位于 services/team/，本文件仅再导出。
 *
 * 域划分：
 * - teamTypes    模型类 + AT_CTRL/SPAWN_PROJECT_CAP 共享常量
 * - teamParse    列表信封归一 + 四类记录/spawn/检查点/技能解析器 + fetchAdminList 通道
 * - teamFetch    管理视图四路并行/拓扑树/spawn 聚合建树/检查点/#1216 审批与回退链/技能目录
 * - teamMutate   mutate 统一写通道 + 员工/团队/Worker 创建/删除/更新家族 + cleanMcpServers
 * - teamDetail   LLM 调优读端点/runtime-env/env 规则/网关探测/#1255 内置工具/生命周期
 * - teamChannels 频道代理端点 + 表单行装配与 schema 合并 + 频道中文标签
 * - teamWorkspaceFiles 工作区文件（知识库）域：tree/读/写/下载 + 版本门能力探测
 * - teamWorkerPlugins Worker 插件只读域：GET /workers/{n}/plugins（404 隐藏卡）
 * - teamManager    Manager 完整 spec 读取/合并更新/容器重启（ManagerDetailPane 1:1）
 *
 * 消费方 import 路径零改动：import ... from '.../services/AtTeam'。
 */

export {
  McpServerInfo,
  WorkerInfo,
  TeamInfo,
  HumanInfo,
  ManagerInfo,
  TeamAdmin,
  SpawnNode,
  WorkerSpawnGroup,
  WorkerTreeTeam,
  TeamStructure,
  CheckpointNode,
  CheckpointGraph,
  SkillCatalogItem,
  HumanCreatePayload,
  TeamMemberPayload,
  TeamPayload,
  WorkerCreatePayload,
  WorkerUpdatePayload,
  TeamMutResult,
  ResetPasswordResult,
  RESET_PWD_OK,
  RESET_PWD_INVALID,
  RESET_PWD_FORBIDDEN,
  RESET_PWD_UNAVAILABLE,
  RESET_PWD_FAILED,
  workerEnvHidden,
  workerExternallyManaged,
  workerLifecycleUpdating,
  workerLifecycleRetrying,
  workerLifecycleFailed,
  workerPullFailureOf,
  WorkerPullFailure
} from './team/teamTypes';
export {
  fetchWorkers,
  fetchManagers,
  fetchHumans,
  fetchTeamAdmin,
  fetchTeamStructure,
  SpawnsResult,
  fetchWorkerSpawns,
  fetchCheckpointGraph,
  fetchCheckpointStatus,
  fetchWorkerApproval,
  setWorkerApproval,
  httpStatusOf,
  httpStatusOfText,
  approvalUpstreamGone,
  approvalLabel,
  fetchWorkerApprovalEffective,
  setWorkerApprovalEffective,
  fetchSkillCatalog
} from './team/teamFetch';
export {
  createHuman,
  deleteHuman,
  createTeam,
  createWorker,
  updateTeam,
  deleteTeam,
  cleanMcpServers,
  updateWorker,
  resetHumanPassword,
  passwordResetUnsupported
} from './team/teamMutate';
export {
  WorkerLlmDetail,
  fetchWorkerDetail,
  fetchWorkerMcpServers,
  fetchWorkerAssignedSkills,
  TeamLlmDetail,
  fetchTeamDetail,
  WorkerRuntimeEnvInfo,
  fetchWorkerRuntimeEnv,
  fetchWorkerRecord,
  GatewayProbeResult,
  probeWorkerGateway,
  probeErrCodeOf,
  bindWorkerGatewayConsumer,
  EnvRow,
  cleanEnvRows,
  validateEnvKey,
  updateManagerModel,
  wakeWorker,
  WorkerToolInfo,
  fetchWorkerTools,
  patchWorkerTool,
  toolsLoadGateOf,
  toolsPatchGateOf,
  toolToggleMessage,
  ToolGroupSection,
  toolsGroupOf,
  toolsGrouped
} from './team/teamDetail';
export {
  WorkerChannelConfig,
  WorkerChannelEntry,
  ChannelSchemaField,
  ChannelSchema,
  ChannelQrcode,
  ChannelQrcodeStatus,
  ChannelFieldRow,
  channelLabel,
  isSecretKey,
  channelInferType,
  channelValueToString,
  channelFieldLabel,
  channelFieldTip,
  channelHiddenKey,
  channelConfigToRows,
  channelMergeSchema,
  channelBuildConfig,
  channelConfigToRecord,
  channelConflictDetected,
  channelPersistedCheck,
  channelQrStatusVerdict,
  fetchWorkerChannels,
  fetchWorkerChannelSchemas,
  fetchWorkerChannel,
  putWorkerChannel,
  fetchWorkerChannelHealth,
  restartWorkerChannel,
  conflictCheckWorkerChannel,
  fetchWorkerChannelQrcode,
  fetchWorkerChannelQrcodeStatus,
  channelLoadGateOf,
  channelWriteGateOf,
  shortTimeOf
} from './team/teamChannels';
export {
  WfEntry,
  WfTreePage,
  WfFileContent,
  WfWriteResult,
  listWorkspaceFiles,
  readWorkspaceFile,
  writeWorkspaceFile,
  downloadWorkspaceFile,
  probeWorkspaceFilesSupported,
  wfRootEntries
} from './team/teamWorkspaceFiles';
export {
  WorkerPluginInfo,
  fetchWorkerPlugins
} from './team/teamWorkerPlugins';
export {
  ManagerConfigDetail,
  ManagerFullDetail,
  parseManagerFull,
  fetchManagerFull,
  updateManager,
  restartManager,
  managerLogErrorKind,
  ManagerModelStatus,
  ManagerModelHealth,
  ManagerProbeQueued,
  fetchManagerModelStatus,
  fetchManagerModelHealth,
  probeManagerModel,
  managerConnErrKind
} from './team/teamManager';
