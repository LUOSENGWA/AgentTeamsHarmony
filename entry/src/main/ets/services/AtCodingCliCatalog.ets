/**
 * AtCodingCliCatalog — Coding CLI 字段目录 + 空配置种子（插件
 * codingCliPresets.ts 1:1 移植：FIELD_CATALOG / CODING_CLI_SEEDS）。
 *
 * 目录驱动编辑器：未列出的键按值类型通用渲染；列出的键给本地化标签
 * （i18n 资源 at_ccli_field_* 键，服务层建表时 t($r(...)) 解析；
 * 应用无 locale 切换，建表期解析 ≡ 渲染期解析）+
 * 类型化控件（bool=开关 / number=数字框 / enum=候选下拉+自由输入 /
 * text·path=文本框）。空分区（目录有子字段但文件未设置）按目录展开为
 * 空态控件，避免落底「null」（插件口径）。
 * 枚举候选 / 机器值（options、种子模板、patchPlaceholder）不翻译。
 */

import { t } from './I18n';

export class CcliFieldSpec {
  label: string = '';
  type: string = 'text';   // bool | number | text | path | enum
  options: string[] = [];  // enum 候选
  hint: string = '';

  constructor(label: string, type: string, options: string[] = [], hint: string = '') {
    this.label = label;
    this.type = type;
    this.options = options;
    this.hint = hint;
  }
}

export class CcliSeed {
  template: Record<string, Object> = {};
  secretPaths: string[] = [];
  patchPlaceholder: string = '';
}

type CatalogMap = Map<string, CcliFieldSpec>;

function spec(label: string, type: string, options: string[] = [], hint: string = ''): CcliFieldSpec {
  return new CcliFieldSpec(label, type, options, hint);
}

/** 字段目录（插件 FIELD_CATALOG 全量；点分键 = 配置文件路径）。 */
const QWEN_CODE_CATALOG: CatalogMap = new Map<string, CcliFieldSpec>();
const OPENCODE_CATALOG: CatalogMap = new Map<string, CcliFieldSpec>();
const QODER_CATALOG: CatalogMap = new Map<string, CcliFieldSpec>();

function initCatalogs(): void {
  // ── qwen-code ──
  QWEN_CODE_CATALOG.set('model.reasoningEffort', spec(t($r('app.string.at_ccli_field_qwen_code_model_reasoning_effort')), 'enum', ['low', 'medium', 'high', 'xhigh', 'max']));
  QWEN_CODE_CATALOG.set('model.baseUrl', spec(t($r('app.string.at_ccli_field_qwen_code_model_base_url')), 'text'));
  QWEN_CODE_CATALOG.set('model.sessionTokenLimit', spec(t($r('app.string.at_ccli_field_qwen_code_model_session_token_limit')), 'number'));
  QWEN_CODE_CATALOG.set('model.maxSessionTurns', spec(t($r('app.string.at_ccli_field_qwen_code_model_max_session_turns')), 'number'));
  QWEN_CODE_CATALOG.set('model.maxWallTimeSeconds', spec(t($r('app.string.at_ccli_field_qwen_code_model_max_wall_time_seconds')), 'number'));
  QWEN_CODE_CATALOG.set('model.goalTokenBudget', spec(t($r('app.string.at_ccli_field_qwen_code_model_goal_token_budget')), 'number'));
  QWEN_CODE_CATALOG.set('model.goalCheckpointTimeoutSeconds', spec(t($r('app.string.at_ccli_field_qwen_code_model_goal_checkpoint_timeout_seconds')), 'number'));
  QWEN_CODE_CATALOG.set('model.goalMaxTurns', spec(t($r('app.string.at_ccli_field_qwen_code_model_goal_max_turns')), 'number'));
  QWEN_CODE_CATALOG.set('model.goalMaxActiveMinutes', spec(t($r('app.string.at_ccli_field_qwen_code_model_goal_max_active_minutes')), 'number'));
  QWEN_CODE_CATALOG.set('model.maxToolCalls', spec(t($r('app.string.at_ccli_field_qwen_code_model_max_tool_calls')), 'number'));
  QWEN_CODE_CATALOG.set('model.maxToolCallsPerTurn', spec(t($r('app.string.at_ccli_field_qwen_code_model_max_tool_calls_per_turn')), 'number'));
  QWEN_CODE_CATALOG.set('model.maxSubagentDepth', spec(t($r('app.string.at_ccli_field_qwen_code_model_max_subagent_depth')), 'number'));
  QWEN_CODE_CATALOG.set('model.generationConfig.timeout', spec(t($r('app.string.at_ccli_field_qwen_code_model_generation_config_timeout')), 'number'));
  QWEN_CODE_CATALOG.set('model.generationConfig.contextWindowSize', spec(t($r('app.string.at_ccli_field_qwen_code_model_generation_config_context_window_size')), 'number'));
  QWEN_CODE_CATALOG.set('model.chatCompression.contextPercentageThreshold', spec(t($r('app.string.at_ccli_field_qwen_code_model_chat_compression_context_percentage_threshold')), 'number'));
  QWEN_CODE_CATALOG.set('model.chatCompression.maxRecentFilesToRetain', spec(t($r('app.string.at_ccli_field_qwen_code_model_chat_compression_max_recent_files_to_retain')), 'number'));
  QWEN_CODE_CATALOG.set('model.chatCompression.maxRecentImagesToRetain', spec(t($r('app.string.at_ccli_field_qwen_code_model_chat_compression_max_recent_images_to_retain')), 'number'));
  QWEN_CODE_CATALOG.set('model.chatCompression.enableScreenshotTrigger', spec(t($r('app.string.at_ccli_field_qwen_code_model_chat_compression_enable_screenshot_trigger')), 'bool'));
  QWEN_CODE_CATALOG.set('model.chatCompression.screenshotTriggerThreshold', spec(t($r('app.string.at_ccli_field_qwen_code_model_chat_compression_screenshot_trigger_threshold')), 'number'));
  QWEN_CODE_CATALOG.set('model.skipNextSpeakerCheck', spec(t($r('app.string.at_ccli_field_qwen_code_model_skip_next_speaker_check')), 'bool'));
  QWEN_CODE_CATALOG.set('model.skipLoopDetection', spec(t($r('app.string.at_ccli_field_qwen_code_model_skip_loop_detection')), 'bool'));
  QWEN_CODE_CATALOG.set('model.skipStartupContext', spec(t($r('app.string.at_ccli_field_qwen_code_model_skip_startup_context')), 'bool'));
  QWEN_CODE_CATALOG.set('model.enableOpenAILogging', spec(t($r('app.string.at_ccli_field_qwen_code_model_enable_open_ai_logging')), 'bool'));
  QWEN_CODE_CATALOG.set('model.openAILoggingDir', spec(t($r('app.string.at_ccli_field_qwen_code_model_open_ai_logging_dir')), 'path'));
  QWEN_CODE_CATALOG.set('model.openAILogRetentionDays', spec(t($r('app.string.at_ccli_field_qwen_code_model_open_ai_log_retention_days')), 'number'));
  QWEN_CODE_CATALOG.set('fastModel', spec(t($r('app.string.at_ccli_field_qwen_code_fast_model')), 'text'));
  QWEN_CODE_CATALOG.set('advisorModel', spec(t($r('app.string.at_ccli_field_qwen_code_advisor_model')), 'text'));
  QWEN_CODE_CATALOG.set('visionModel', spec(t($r('app.string.at_ccli_field_qwen_code_vision_model')), 'text'));
  QWEN_CODE_CATALOG.set('compactionModel', spec(t($r('app.string.at_ccli_field_qwen_code_compaction_model')), 'text'));
  QWEN_CODE_CATALOG.set('imageModel', spec(t($r('app.string.at_ccli_field_qwen_code_image_model')), 'text'));
  QWEN_CODE_CATALOG.set('visionBridgeTimeoutMs', spec(t($r('app.string.at_ccli_field_qwen_code_vision_bridge_timeout_ms')), 'number'));
  QWEN_CODE_CATALOG.set('voiceModel', spec(t($r('app.string.at_ccli_field_qwen_code_voice_model')), 'text', [], t($r('app.string.at_ccli_field_qwen_code_voice_model_hint'))));
  QWEN_CODE_CATALOG.set('context.fileName', spec(t($r('app.string.at_ccli_field_qwen_code_context_file_name')), 'text'));
  QWEN_CODE_CATALOG.set('context.autoCompactThreshold', spec(t($r('app.string.at_ccli_field_qwen_code_context_auto_compact_threshold')), 'number'));
  QWEN_CODE_CATALOG.set('context.importFormat', spec(t($r('app.string.at_ccli_field_qwen_code_context_import_format')), 'text'));
  QWEN_CODE_CATALOG.set('context.loadFromIncludeDirectories', spec(t($r('app.string.at_ccli_field_qwen_code_context_load_from_include_directories')), 'bool'));
  QWEN_CODE_CATALOG.set('context.fileFiltering.respectGitIgnore', spec(t($r('app.string.at_ccli_field_qwen_code_context_file_filtering_respect_git_ignore')), 'bool'));
  QWEN_CODE_CATALOG.set('context.fileFiltering.respectQwenIgnore', spec(t($r('app.string.at_ccli_field_qwen_code_context_file_filtering_respect_qwen_ignore')), 'bool'));
  QWEN_CODE_CATALOG.set('context.fileFiltering.enableRecursiveFileSearch', spec(t($r('app.string.at_ccli_field_qwen_code_context_file_filtering_enable_recursive_file_search')), 'bool'));
  QWEN_CODE_CATALOG.set('context.fileFiltering.enableFuzzySearch', spec(t($r('app.string.at_ccli_field_qwen_code_context_file_filtering_enable_fuzzy_search')), 'bool'));
  QWEN_CODE_CATALOG.set('context.clearContextOnIdle.toolResultsThresholdMinutes', spec(t($r('app.string.at_ccli_field_qwen_code_context_clear_context_on_idle_tool_results_threshold_minutes')), 'number'));
  QWEN_CODE_CATALOG.set('context.clearContextOnIdle.toolResultsNumToKeep', spec(t($r('app.string.at_ccli_field_qwen_code_context_clear_context_on_idle_tool_results_num_to_keep')), 'number'));
  QWEN_CODE_CATALOG.set('context.clearContextOnIdle.toolResultsTotalCharsThreshold', spec(t($r('app.string.at_ccli_field_qwen_code_context_clear_context_on_idle_tool_results_total_chars_threshold')), 'number'));
  QWEN_CODE_CATALOG.set('tools.sandboxImage', spec(t($r('app.string.at_ccli_field_qwen_code_tools_sandbox_image')), 'text'));
  QWEN_CODE_CATALOG.set('tools.shell.enableInteractiveShell', spec(t($r('app.string.at_ccli_field_qwen_code_tools_shell_enable_interactive_shell')), 'bool'));
  QWEN_CODE_CATALOG.set('tools.shell.defaultTimeoutMs', spec(t($r('app.string.at_ccli_field_qwen_code_tools_shell_default_timeout_ms')), 'number'));
  QWEN_CODE_CATALOG.set('tools.shell.heartbeatIntervalMs', spec(t($r('app.string.at_ccli_field_qwen_code_tools_shell_heartbeat_interval_ms')), 'number'));
  QWEN_CODE_CATALOG.set('tools.approvalMode', spec(t($r('app.string.at_ccli_field_qwen_code_tools_approval_mode')), 'enum', ['plan', 'default', 'auto-edit', 'auto', 'yolo']));
  QWEN_CODE_CATALOG.set('tools.discoveryCommand', spec(t($r('app.string.at_ccli_field_qwen_code_tools_discovery_command')), 'text'));
  QWEN_CODE_CATALOG.set('tools.callCommand', spec(t($r('app.string.at_ccli_field_qwen_code_tools_call_command')), 'text'));
  QWEN_CODE_CATALOG.set('tools.useRipgrep', spec(t($r('app.string.at_ccli_field_qwen_code_tools_use_ripgrep')), 'bool'));
  QWEN_CODE_CATALOG.set('tools.useBuiltinRipgrep', spec(t($r('app.string.at_ccli_field_qwen_code_tools_use_builtin_ripgrep')), 'bool'));
  QWEN_CODE_CATALOG.set('tools.workflowsEnabled', spec(t($r('app.string.at_ccli_field_qwen_code_tools_workflows_enabled')), 'bool'));
  QWEN_CODE_CATALOG.set('tools.workflowSizeGuideline', spec(t($r('app.string.at_ccli_field_qwen_code_tools_workflow_size_guideline')), 'number'));
  QWEN_CODE_CATALOG.set('tools.workflowNameOnly', spec(t($r('app.string.at_ccli_field_qwen_code_tools_workflow_name_only')), 'bool'));
  QWEN_CODE_CATALOG.set('tools.truncateToolOutputThreshold', spec(t($r('app.string.at_ccli_field_qwen_code_tools_truncate_tool_output_threshold')), 'number'));
  QWEN_CODE_CATALOG.set('tools.truncateToolOutputLines', spec(t($r('app.string.at_ccli_field_qwen_code_tools_truncate_tool_output_lines')), 'number'));
  QWEN_CODE_CATALOG.set('tools.toolSearch.enabled', spec(t($r('app.string.at_ccli_field_qwen_code_tools_tool_search_enabled')), 'bool'));
  QWEN_CODE_CATALOG.set('tools.toolSearch.threshold', spec(t($r('app.string.at_ccli_field_qwen_code_tools_tool_search_threshold')), 'number'));
  QWEN_CODE_CATALOG.set('tools.listDirectory.enabled', spec(t($r('app.string.at_ccli_field_qwen_code_tools_list_directory_enabled')), 'bool'));
  QWEN_CODE_CATALOG.set('tools.todoWrite.enabled', spec(t($r('app.string.at_ccli_field_qwen_code_tools_todo_write_enabled')), 'bool'));
  QWEN_CODE_CATALOG.set('general.language', spec(t($r('app.string.at_ccli_field_qwen_code_general_language')), 'text', [], 'auto / zh-CN / fr …'));
  QWEN_CODE_CATALOG.set('general.outputLanguage', spec(t($r('app.string.at_ccli_field_qwen_code_general_output_language')), 'text', [], t($r('app.string.at_ccli_field_qwen_code_general_output_language_hint'))));
  QWEN_CODE_CATALOG.set('general.outputStyle', spec(t($r('app.string.at_ccli_field_qwen_code_general_output_style')), 'text', [], 'Concise / Proactive / Explanatory / Learning / default'));
  QWEN_CODE_CATALOG.set('general.enableAutoUpdate', spec(t($r('app.string.at_ccli_field_qwen_code_general_enable_auto_update')), 'bool'));
  QWEN_CODE_CATALOG.set('general.chatRecording', spec(t($r('app.string.at_ccli_field_qwen_code_general_chat_recording')), 'bool'));
  QWEN_CODE_CATALOG.set('general.vimMode', spec(t($r('app.string.at_ccli_field_qwen_code_general_vim_mode')), 'bool'));
  QWEN_CODE_CATALOG.set('general.cleanupPeriodDays', spec(t($r('app.string.at_ccli_field_qwen_code_general_cleanup_period_days')), 'number'));
  QWEN_CODE_CATALOG.set('ui.theme', spec(t($r('app.string.at_ccli_field_qwen_code_ui_theme')), 'text', [], 'Qwen Dark / Qwen Light …'));
  QWEN_CODE_CATALOG.set('ui.renderMode', spec(t($r('app.string.at_ccli_field_qwen_code_ui_render_mode')), 'enum', ['render', 'raw']));
  QWEN_CODE_CATALOG.set('ui.showLineNumbers', spec(t($r('app.string.at_ccli_field_qwen_code_ui_show_line_numbers')), 'bool'));
  QWEN_CODE_CATALOG.set('ui.hideBanner', spec(t($r('app.string.at_ccli_field_qwen_code_ui_hide_banner')), 'bool'));
  QWEN_CODE_CATALOG.set('ui.hideTips', spec(t($r('app.string.at_ccli_field_qwen_code_ui_hide_tips')), 'bool'));
  QWEN_CODE_CATALOG.set('ui.showToolCallDetails', spec(t($r('app.string.at_ccli_field_qwen_code_ui_show_tool_call_details')), 'bool'));
  QWEN_CODE_CATALOG.set('ui.shellOutputMaxLines', spec(t($r('app.string.at_ccli_field_qwen_code_ui_shell_output_max_lines')), 'number'));
  QWEN_CODE_CATALOG.set('ui.enableFollowupSuggestions', spec(t($r('app.string.at_ccli_field_qwen_code_ui_enable_followup_suggestions')), 'bool'));
  QWEN_CODE_CATALOG.set('ui.showResponseTokensPerSecond', spec(t($r('app.string.at_ccli_field_qwen_code_ui_show_response_tokens_per_second')), 'bool'));
  QWEN_CODE_CATALOG.set('goals.modelProposed', spec(t($r('app.string.at_ccli_field_qwen_code_goals_model_proposed')), 'bool'));
  QWEN_CODE_CATALOG.set('memory.enableManagedAutoMemory', spec(t($r('app.string.at_ccli_field_qwen_code_memory_enable_managed_auto_memory')), 'bool'));
  QWEN_CODE_CATALOG.set('memory.enableManagedAutoDream', spec(t($r('app.string.at_ccli_field_qwen_code_memory_enable_managed_auto_dream')), 'bool'));
  QWEN_CODE_CATALOG.set('memory.enableAutoSkill', spec(t($r('app.string.at_ccli_field_qwen_code_memory_enable_auto_skill')), 'bool'));
  QWEN_CODE_CATALOG.set('memory.autoSkillConfirm', spec(t($r('app.string.at_ccli_field_qwen_code_memory_auto_skill_confirm')), 'bool'));
  QWEN_CODE_CATALOG.set('memory.enableTeamMemory', spec(t($r('app.string.at_ccli_field_qwen_code_memory_enable_team_memory')), 'bool'));
  QWEN_CODE_CATALOG.set('memory.enableTeamMemorySync', spec(t($r('app.string.at_ccli_field_qwen_code_memory_enable_team_memory_sync')), 'bool'));
  QWEN_CODE_CATALOG.set('memory.enableStructuredRecall', spec(t($r('app.string.at_ccli_field_qwen_code_memory_enable_structured_recall')), 'bool'));
  QWEN_CODE_CATALOG.set('memory.agentTimeoutMinutes', spec(t($r('app.string.at_ccli_field_qwen_code_memory_agent_timeout_minutes')), 'number'));
  QWEN_CODE_CATALOG.set('memory.agentMaxTurns', spec(t($r('app.string.at_ccli_field_qwen_code_memory_agent_max_turns')), 'number'));
  QWEN_CODE_CATALOG.set('agents.builtin.exploreModel', spec(t($r('app.string.at_ccli_field_qwen_code_agents_builtin_explore_model')), 'text'));
  QWEN_CODE_CATALOG.set('agents.crossSessionMessaging', spec(t($r('app.string.at_ccli_field_qwen_code_agents_cross_session_messaging')), 'bool'));
  QWEN_CODE_CATALOG.set('agents.crossSessionInbound', spec(t($r('app.string.at_ccli_field_qwen_code_agents_cross_session_inbound')), 'bool'));
  QWEN_CODE_CATALOG.set('mcp.serverCommand', spec(t($r('app.string.at_ccli_field_qwen_code_mcp_server_command')), 'text'));
  QWEN_CODE_CATALOG.set('mcp.toolIdleTimeoutMs', spec(t($r('app.string.at_ccli_field_qwen_code_mcp_tool_idle_timeout_ms')), 'number'));
  QWEN_CODE_CATALOG.set('security.folderTrust.enabled', spec(t($r('app.string.at_ccli_field_qwen_code_security_folder_trust_enabled')), 'bool'));
  QWEN_CODE_CATALOG.set('serve.maxConcurrentSubSessionsPerCaller', spec(t($r('app.string.at_ccli_field_qwen_code_serve_max_concurrent_sub_sessions_per_caller')), 'number'));
  QWEN_CODE_CATALOG.set('serve.maxConcurrentSubSessionsTotal', spec(t($r('app.string.at_ccli_field_qwen_code_serve_max_concurrent_sub_sessions_total')), 'number'));
  QWEN_CODE_CATALOG.set('advanced.autoConfigureMemory', spec(t($r('app.string.at_ccli_field_qwen_code_advanced_auto_configure_memory')), 'bool'));
  QWEN_CODE_CATALOG.set('advanced.dnsResolutionOrder', spec(t($r('app.string.at_ccli_field_qwen_code_advanced_dns_resolution_order')), 'text'));
  QWEN_CODE_CATALOG.set('advanced.bugCommand', spec(t($r('app.string.at_ccli_field_qwen_code_advanced_bug_command')), 'text'));
  QWEN_CODE_CATALOG.set('plansDirectory', spec(t($r('app.string.at_ccli_field_qwen_code_plans_directory')), 'path'));
  QWEN_CODE_CATALOG.set('experimental.sessionWorkflow', spec(t($r('app.string.at_ccli_field_qwen_code_experimental_session_workflow')), 'bool'));
  QWEN_CODE_CATALOG.set('experimental.cron', spec(t($r('app.string.at_ccli_field_qwen_code_experimental_cron')), 'bool'));
  QWEN_CODE_CATALOG.set('experimental.todoStopGuard', spec(t($r('app.string.at_ccli_field_qwen_code_experimental_todo_stop_guard')), 'bool'));
  QWEN_CODE_CATALOG.set('experimental.sessionWriterLease', spec(t($r('app.string.at_ccli_field_qwen_code_experimental_session_writer_lease')), 'bool'));
  QWEN_CODE_CATALOG.set('experimental.cronRecurringMaxAgeDays', spec(t($r('app.string.at_ccli_field_qwen_code_experimental_cron_recurring_max_age_days')), 'number'));
  QWEN_CODE_CATALOG.set('experimental.agentTeam', spec(t($r('app.string.at_ccli_field_qwen_code_experimental_agent_team')), 'bool'));
  QWEN_CODE_CATALOG.set('experimental.artifact', spec(t($r('app.string.at_ccli_field_qwen_code_experimental_artifact')), 'bool'));
  QWEN_CODE_CATALOG.set('experimental.emitToolUseSummaries', spec(t($r('app.string.at_ccli_field_qwen_code_experimental_emit_tool_use_summaries')), 'bool'));

  // ── opencode ──
  OPENCODE_CATALOG.set('small_model', spec(t($r('app.string.at_ccli_field_opencode_small_model')), 'text'));
  OPENCODE_CATALOG.set('autoupdate', spec(t($r('app.string.at_ccli_field_opencode_autoupdate')), 'text', [], 'true / false / notify'));
  OPENCODE_CATALOG.set('server.port', spec(t($r('app.string.at_ccli_field_opencode_server_port')), 'number'));
  OPENCODE_CATALOG.set('server.hostname', spec(t($r('app.string.at_ccli_field_opencode_server_hostname')), 'text'));
  OPENCODE_CATALOG.set('server.mdns', spec(t($r('app.string.at_ccli_field_opencode_server_mdns')), 'bool'));
  OPENCODE_CATALOG.set('server.mdnsDomain', spec(t($r('app.string.at_ccli_field_opencode_server_mdns_domain')), 'text'));
  OPENCODE_CATALOG.set('shell', spec(t($r('app.string.at_ccli_field_opencode_shell')), 'text'));
  OPENCODE_CATALOG.set('tools.read', spec(t($r('app.string.at_ccli_field_opencode_tools_read')), 'bool'));
  OPENCODE_CATALOG.set('tools.write', spec(t($r('app.string.at_ccli_field_opencode_tools_write')), 'bool'));
  OPENCODE_CATALOG.set('tools.edit', spec(t($r('app.string.at_ccli_field_opencode_tools_edit')), 'bool'));
  OPENCODE_CATALOG.set('tools.glob', spec(t($r('app.string.at_ccli_field_opencode_tools_glob')), 'bool'));
  OPENCODE_CATALOG.set('tools.grep', spec(t($r('app.string.at_ccli_field_opencode_tools_grep')), 'bool'));
  OPENCODE_CATALOG.set('tools.bash', spec(t($r('app.string.at_ccli_field_opencode_tools_bash')), 'bool'));
  OPENCODE_CATALOG.set('tools.webfetch', spec(t($r('app.string.at_ccli_field_opencode_tools_webfetch')), 'bool'));
  OPENCODE_CATALOG.set('tools.websearch', spec(t($r('app.string.at_ccli_field_opencode_tools_websearch')), 'bool'));
  OPENCODE_CATALOG.set('tools.task', spec(t($r('app.string.at_ccli_field_opencode_tools_task')), 'bool'));
  OPENCODE_CATALOG.set('tools.todowrite', spec(t($r('app.string.at_ccli_field_opencode_tools_todowrite')), 'bool'));
  OPENCODE_CATALOG.set('tools.ls', spec(t($r('app.string.at_ccli_field_opencode_tools_ls')), 'bool'));
  OPENCODE_CATALOG.set('tools.patch', spec(t($r('app.string.at_ccli_field_opencode_tools_patch')), 'bool'));
  OPENCODE_CATALOG.set('attachment.image.auto_resize', spec(t($r('app.string.at_ccli_field_opencode_attachment_image_auto_resize')), 'bool'));
  OPENCODE_CATALOG.set('attachment.image.max_width', spec(t($r('app.string.at_ccli_field_opencode_attachment_image_max_width')), 'number'));
  OPENCODE_CATALOG.set('attachment.image.max_height', spec(t($r('app.string.at_ccli_field_opencode_attachment_image_max_height')), 'number'));
  OPENCODE_CATALOG.set('attachment.image.max_base64_bytes', spec(t($r('app.string.at_ccli_field_opencode_attachment_image_max_base64_bytes')), 'number'));
  OPENCODE_CATALOG.set('default_agent', spec(t($r('app.string.at_ccli_field_opencode_default_agent')), 'text'));
  OPENCODE_CATALOG.set('subagent_depth', spec(t($r('app.string.at_ccli_field_opencode_subagent_depth')), 'number'));
  OPENCODE_CATALOG.set('snapshot', spec(t($r('app.string.at_ccli_field_opencode_snapshot')), 'bool'));
  OPENCODE_CATALOG.set('compaction.auto', spec(t($r('app.string.at_ccli_field_opencode_compaction_auto')), 'bool'));
  OPENCODE_CATALOG.set('compaction.prune', spec(t($r('app.string.at_ccli_field_opencode_compaction_prune')), 'bool'));
  OPENCODE_CATALOG.set('compaction.reserved', spec(t($r('app.string.at_ccli_field_opencode_compaction_reserved')), 'number'));
  OPENCODE_CATALOG.set('permission.edit', spec(t($r('app.string.at_ccli_field_opencode_permission_edit')), 'enum', ['allow', 'ask', 'deny']));
  OPENCODE_CATALOG.set('permission.bash', spec(t($r('app.string.at_ccli_field_opencode_permission_bash')), 'enum', ['allow', 'ask', 'deny']));
  OPENCODE_CATALOG.set('permission.webfetch', spec(t($r('app.string.at_ccli_field_opencode_permission_webfetch')), 'enum', ['allow', 'ask', 'deny']));
  OPENCODE_CATALOG.set('permission.websearch', spec(t($r('app.string.at_ccli_field_opencode_permission_websearch')), 'enum', ['allow', 'ask', 'deny']));
  OPENCODE_CATALOG.set('permission.task', spec(t($r('app.string.at_ccli_field_opencode_permission_task')), 'enum', ['allow', 'ask', 'deny']));
  OPENCODE_CATALOG.set('permission.todowrite', spec(t($r('app.string.at_ccli_field_opencode_permission_todowrite')), 'enum', ['allow', 'ask', 'deny']));
  OPENCODE_CATALOG.set('permission.lsp', spec(t($r('app.string.at_ccli_field_opencode_permission_lsp')), 'enum', ['allow', 'ask', 'deny']));

  // ── qoder ──
  QODER_CATALOG.set('outputStyle', spec(t($r('app.string.at_ccli_field_qoder_output_style')), 'enum', ['concise', 'proactive', 'explanatory', 'learning']));
  QODER_CATALOG.set('language', spec(t($r('app.string.at_ccli_field_qoder_language')), 'enum', ['auto', 'zh-CN', 'en']));
  QODER_CATALOG.set('agent', spec(t($r('app.string.at_ccli_field_qoder_agent')), 'text'));
  QODER_CATALOG.set('ui.language', spec(t($r('app.string.at_ccli_field_qoder_ui_language')), 'enum', ['auto', 'zh-CN', 'en']));
  QODER_CATALOG.set('ui.theme', spec(t($r('app.string.at_ccli_field_qoder_ui_theme')), 'text'));
  QODER_CATALOG.set('ui.autoThemeSwitching', spec(t($r('app.string.at_ccli_field_qoder_ui_auto_theme_switching')), 'bool'));
  QODER_CATALOG.set('ui.maxTurns', spec(t($r('app.string.at_ccli_field_qoder_ui_max_turns')), 'text', [], '1000 / 2000 / 3000 / unlimited'));
  QODER_CATALOG.set('ui.hideBanner', spec(t($r('app.string.at_ccli_field_qoder_ui_hide_banner')), 'bool'));
  QODER_CATALOG.set('ui.showLineNumbers', spec(t($r('app.string.at_ccli_field_qoder_ui_show_line_numbers')), 'bool'));
  QODER_CATALOG.set('ui.loadingPhrases', spec(t($r('app.string.at_ccli_field_qoder_ui_loading_phrases')), 'enum', ['tips', 'witty', 'all', 'off']));
  QODER_CATALOG.set('ui.accessibility.screenReader', spec(t($r('app.string.at_ccli_field_qoder_ui_accessibility_screen_reader')), 'bool'));
  QODER_CATALOG.set('model.reasoningEffort', spec(t($r('app.string.at_ccli_field_qoder_model_reasoning_effort')), 'enum', ['low', 'medium', 'high']));
  QODER_CATALOG.set('tools.useRipgrep', spec(t($r('app.string.at_ccli_field_qoder_tools_use_ripgrep')), 'bool'));
  QODER_CATALOG.set('tools.shell.inactivityTimeout', spec(t($r('app.string.at_ccli_field_qoder_tools_shell_inactivity_timeout')), 'number'));
  QODER_CATALOG.set('security.folderTrust.enabled', spec(t($r('app.string.at_ccli_field_qoder_security_folder_trust_enabled')), 'bool'));
  QODER_CATALOG.set('security.disableYoloMode', spec(t($r('app.string.at_ccli_field_qoder_security_disable_yolo_mode')), 'bool'));
  QODER_CATALOG.set('security.blockGitExtensions', spec(t($r('app.string.at_ccli_field_qoder_security_block_git_extensions')), 'bool'));
  QODER_CATALOG.set('security.environmentVariableRedaction.enabled', spec(t($r('app.string.at_ccli_field_qoder_security_environment_variable_redaction_enabled')), 'bool'));
  QODER_CATALOG.set('statusLine.type', spec(t($r('app.string.at_ccli_field_qoder_status_line_type')), 'text'));
  QODER_CATALOG.set('statusLine.command', spec(t($r('app.string.at_ccli_field_qoder_status_line_command')), 'text'));
  QODER_CATALOG.set('statusLine.padding', spec(t($r('app.string.at_ccli_field_qoder_status_line_padding')), 'number'));
}

let catalogInited: boolean = false;

function ensureCatalog(): void {
  if (!catalogInited) {
    initCatalogs();
    catalogInited = true;
  }
}

function catalogOf(cli: string): CatalogMap {
  ensureCatalog();
  if (cli === 'qwen-code') {
    return QWEN_CODE_CATALOG;
  }
  if (cli === 'opencode') {
    return OPENCODE_CATALOG;
  }
  if (cli === 'qoder') {
    return QODER_CATALOG;
  }
  return QWEN_CODE_CATALOG;
}

/** CLI 字段目录（无目录的 CLI 也回 qwen-code 表——目录只补空态，键不命中即不渲染）。 */
export function ccliCatalogOf(cli: string): CatalogMap {
  return catalogOf(cli);
}

/** 点分键 → 字段 spec（无 → null）。 */
export function ccliCatalogLeafSpec(cli: string, dotted: string): CcliFieldSpec | null {
  return catalogOf(cli).get(dotted) ?? null;
}

/** 目录前缀下是否还有更深字段（空对象展开判据，插件 hasDeeperCatalogEntry）。 */
export function ccliCatalogHasDeeper(cli: string, dotted: string): boolean {
  const c: CatalogMap = catalogOf(cli);
  const prefix: string = dotted + '.';
  let found: boolean = false;
  c.forEach((_spec: CcliFieldSpec, key: string): void => {
    if (key.startsWith(prefix)) {
      found = true;
    }
  });
  return found;
}

/**
 * 顶层目录补键（插件 catTopKeys）：目录键的点分前缀 + 无点键，
 * 首现去重；排除模型键（App 由专行统一管理，插件 hideModel 渲染口径）；
 * 排除文件已有键。
 */
export function ccliCatalogTopKeys(cli: string, draftKeys: string[]): string[] {
  const c: CatalogMap = catalogOf(cli);
  const out: string[] = [];
  const seen: Set<string> = new Set<string>();
  const add = (k: string): void => {
    if (k.length > 0 && k !== 'model' && !seen.has(k) && draftKeys.indexOf(k) < 0) {
      seen.add(k);
      out.push(k);
    }
  };
  const keys: string[] = [];
  c.forEach((_spec: CcliFieldSpec, key: string): void => {
    keys.push(key);
  });
  // 目录键插入序即 Map 序（注册序 = 插件 FIELD_CATALOG 书写序）
  for (const key of keys) {
    if (key.indexOf('.') < 0) {
      add(key);
    } else {
      add(key.split('.')[0]);
    }
  }
  return out;
}

/**
 * 分组子键目录补（插件 renderNode object 分支 catChildren）：点分前缀
 * 下目录键，首现去重、排除该组已有子键（无 spec 的中间前缀键也会进列表
 * ——渲染侧按 hasDeeper 展开为空对象）。
 */
export function ccliCatalogChildKeys(cli: string, dottedPrefix: string, draftChildKeys: string[]): string[] {
  const c: CatalogMap = catalogOf(cli);
  const out: string[] = [];
  const seen: Set<string> = new Set<string>();
  const prefix: string = dottedPrefix + '.';
  c.forEach((_spec: CcliFieldSpec, key: string): void => {
    if (!key.startsWith(prefix)) {
      return;
    }
    const rest: string = key.substring(prefix.length);
    const k: string = rest.indexOf('.') >= 0 ? rest.split('.')[0] : rest;
    if (k.length === 0 || seen.has(k) || draftChildKeys.indexOf(k) >= 0) {
      return;
    }
    seen.add(k);
    out.push(k);
  });
  return out;
}

// ── 空配置种子（插件 CODING_CLI_SEEDS 全量）────────────────────────
const QWEN_CODE_SEED: CcliSeed = new CcliSeed();
const OPENCODE_SEED: CcliSeed = new CcliSeed();
const QODER_SEED: CcliSeed = new CcliSeed();

function initSeeds(): void {
  const qModel: Record<string, Object> = {};
  const qGen: Record<string, Object> = {};
  const qTimeout: Object = 120000;
  qGen['timeout'] = qTimeout;
  const qModelGc: Object = qGen;
  qModel['generationConfig'] = qModelGc;
  const qModelObj: Object = qModel;
  const qTools: Record<string, Object> = {};
  const qApproval: Object = 'auto';
  qTools['approvalMode'] = qApproval;
  const qContext: Record<string, Object> = {};
  const qCompact: Object = 0.85;
  qContext['autoCompactThreshold'] = qCompact;
  const qUi: Record<string, Object> = {};
  const qTheme: Object = 'Qwen Dark';
  qUi['theme'] = qTheme;
  const qGeneral: Record<string, Object> = {};
  const qAutoUpdate: Object = false;
  qGeneral['enableAutoUpdate'] = qAutoUpdate;
  const qTpl: Record<string, Object> = {};
  qTpl['model'] = qModelObj;
  qTpl['tools'] = qTools;
  qTpl['context'] = qContext;
  qTpl['ui'] = qUi;
  qTpl['general'] = qGeneral;
  QWEN_CODE_SEED.template = qTpl;
  QWEN_CODE_SEED.secretPaths = [];
  QWEN_CODE_SEED.patchPlaceholder = '{"env": {"OPENAI_API_KEY": "sk-..."}, "model": {"generationConfig": {"contextWindowSize": 131072}}}';

  const oPerm: Record<string, Object> = {};
  const oPermEdit: Object = 'ask';
  oPerm['edit'] = oPermEdit;
  const oPermBash: Object = 'ask';
  oPerm['bash'] = oPermBash;
  const oPermFetch: Object = 'ask';
  oPerm['webfetch'] = oPermFetch;
  const oSchema: Object = 'https://opencode.ai/config.json';
  const oTpl: Record<string, Object> = {};
  oTpl['$schema'] = oSchema;
  oTpl['permission'] = oPerm;
  OPENCODE_SEED.template = oTpl;
  OPENCODE_SEED.secretPaths = [];
  OPENCODE_SEED.patchPlaceholder = '{"provider": {"local": {"npm": "@ai-sdk/openai-compatible", "options": {"baseURL": "http://host:30000/v1", "apiKey": "not-needed"}}}}';

  const qdUi: Record<string, Object> = {};
  const qdSwitch: Object = true;
  qdUi['autoThemeSwitching'] = qdSwitch;
  const qdTurns: Object = 1000;
  qdUi['maxTurns'] = qdTurns;
  const qdShell: Record<string, Object> = {};
  const qdTimeout: Object = 300;
  qdShell['inactivityTimeout'] = qdTimeout;
  const qdShellObj: Object = qdShell;
  const qdTools: Record<string, Object> = {};
  const qdRipgrep: Object = true;
  qdTools['useRipgrep'] = qdRipgrep;
  qdTools['shell'] = qdShellObj;
  const qdTrust: Record<string, Object> = {};
  const qdTrustOn: Object = true;
  qdTrust['enabled'] = qdTrustOn;
  const qdTrustObj: Object = qdTrust;
  const qdSecurity: Record<string, Object> = {};
  qdSecurity['folderTrust'] = qdTrustObj;
  const qdYolo: Object = false;
  qdSecurity['disableYoloMode'] = qdYolo;
  const qdTpl: Record<string, Object> = {};
  qdTpl['ui'] = qdUi;
  qdTpl['tools'] = qdTools;
  qdTpl['security'] = qdSecurity;
  QODER_SEED.template = qdTpl;
  QODER_SEED.secretPaths = [];
  QODER_SEED.patchPlaceholder = '{"mcpServers": {"demo": {"command": "npx", "args": ["-y", "@modelcontextprotocol/server-everything"]}}}';
}

let seedInited: boolean = false;

/** 空配置种子（插件 CODING_CLI_SEEDS；无种子 CLI → null）。 */
export function ccliSeedOf(cli: string): CcliSeed | null {
  if (!seedInited) {
    initSeeds();
    seedInited = true;
  }
  if (cli === 'qwen-code') {
    return QWEN_CODE_SEED;
  }
  if (cli === 'opencode') {
    return OPENCODE_SEED;
  }
  if (cli === 'qoder') {
    return QODER_SEED;
  }
  return null;
}
