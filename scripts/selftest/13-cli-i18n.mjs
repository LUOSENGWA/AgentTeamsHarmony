/*
 * CLI catalog / preset 文案 i18n 化
 * （仓内持久不变量；不绑定提交号 / git diff；可长期复跑）。
 *
 * 范围：services/AtCodingCliCatalog.ets（166 处：164 字段标签 + 2 CJK 提示）
 *      + services/AtCodingCliPresets.ets（94 处：preset 名 / install / tc_note /
 *        mcp_note / artifactNote / mcp.suggested / archNote / 告警 / 分组标签）
 *      → base/en string.json 各 +258 键；
 *        两服务文件 CJK 字符串字面量 → 0。
 *
 * 取值方案（Variant S）：服务层建表时 t($r('app.string.<key>')) 解析（I18n.t
 * 助手，initI18n 后生效）；应用无 locale 切换 → 建表期解析 ≡ 渲染期解析。
 *
 * 键命名（扩展现有 at_ccli_ 前缀）：
 *   field    at_ccli_field_<cli>_<点分路径 snake>[_hint]（qwen-code → qwen_code）
 *   preset   at_ccli_preset_<id>[_install|_tc_note|_mcp_N|_mcp_note|_artifact|_arch]
 *   warning  at_ccli_warn_<cli>     section  at_ccli_section_<键名 snake>
 *
 * 断言：
 *   base/en 键数且键集一致；CLI 新增键数 = 258
 *   258 新键 base/en 配对 + base 值 = 源中文逐字（EXPECTED_ZH，258 条内嵌）
 *   en 值非空且无 CJK
 *   两服务文件 CJK 字符串字面量 = 0（'...' 字面量扫描）
 *   两服务文件全部 at_ccli_* $r 引用 = 258 且逐一可解析于 base string.json
 *   机器值不翻译：5 非中文枚举 hint + 'MCU / Embedded' / 'APK/AAB' /
 *      '.bin/.elf' / 'shell': 'Shell' 仍以字面量留在源码
 */
import { src, readRepo, ACCOUNT_ADD_PAGE_NEW_KEY_NAMES} from './lib.mjs';

const CJK_RE = /[\u4e00-\u9fff]/;
const CLI_NEW_KEY_RE = /^(at_ccli_field_(qwen_code|opencode|qoder)_|at_ccli_preset_(harmony|web|android|ios|embedded|gencode)(?:_|$)|at_ccli_warn_(qwen_code|opencode|qoder)$|at_ccli_section_)/;

const CAT_REL = 'services/AtCodingCliCatalog.ets';
const PRE_REL = 'services/AtCodingCliPresets.ets';

// CLI 新增键期望值（键 → 源中文逐字；内嵌）
const EXPECTED_ZH =
  Object.freeze({
    "at_ccli_field_qwen_code_model_reasoning_effort": "推理强度",
    "at_ccli_field_qwen_code_model_base_url": "模型端点 Base URL",
    "at_ccli_field_qwen_code_model_session_token_limit": "会话 token 上限",
    "at_ccli_field_qwen_code_model_max_session_turns": "最大会话轮数",
    "at_ccli_field_qwen_code_model_max_wall_time_seconds": "单次挂钟预算（秒）",
    "at_ccli_field_qwen_code_model_goal_token_budget": "目标 token 预算",
    "at_ccli_field_qwen_code_model_goal_checkpoint_timeout_seconds": "目标检查点超时（秒，已废弃）",
    "at_ccli_field_qwen_code_model_goal_max_turns": "目标最大轮数",
    "at_ccli_field_qwen_code_model_goal_max_active_minutes": "目标活跃上限（分钟）",
    "at_ccli_field_qwen_code_model_max_tool_calls": "最大工具调用（-1=不限）",
    "at_ccli_field_qwen_code_model_max_tool_calls_per_turn": "每轮工具调用上限",
    "at_ccli_field_qwen_code_model_max_subagent_depth": "子代理深度",
    "at_ccli_field_qwen_code_model_generation_config_timeout": "请求超时（ms，0=禁用）",
    "at_ccli_field_qwen_code_model_generation_config_context_window_size": "上下文窗口大小",
    "at_ccli_field_qwen_code_model_chat_compression_context_percentage_threshold": "压缩触发阈值（0-1）",
    "at_ccli_field_qwen_code_model_chat_compression_max_recent_files_to_retain": "保留最近文件数",
    "at_ccli_field_qwen_code_model_chat_compression_max_recent_images_to_retain": "保留最近图片数",
    "at_ccli_field_qwen_code_model_chat_compression_enable_screenshot_trigger": "截图触发压缩",
    "at_ccli_field_qwen_code_model_chat_compression_screenshot_trigger_threshold": "截图触发阈值",
    "at_ccli_field_qwen_code_model_skip_next_speaker_check": "跳过说话人检查",
    "at_ccli_field_qwen_code_model_skip_loop_detection": "跳过循环检测",
    "at_ccli_field_qwen_code_model_skip_startup_context": "跳过启动上下文",
    "at_ccli_field_qwen_code_model_enable_open_ai_logging": "OpenAI 兼容请求日志",
    "at_ccli_field_qwen_code_model_open_ai_logging_dir": "OpenAI 日志目录",
    "at_ccli_field_qwen_code_model_open_ai_log_retention_days": "OpenAI 日志保留（天）",
    "at_ccli_field_qwen_code_fast_model": "轻量任务模型",
    "at_ccli_field_qwen_code_advisor_model": "顾问模型",
    "at_ccli_field_qwen_code_vision_model": "视觉模型",
    "at_ccli_field_qwen_code_compaction_model": "压缩模型",
    "at_ccli_field_qwen_code_image_model": "图像模型",
    "at_ccli_field_qwen_code_vision_bridge_timeout_ms": "视觉桥超时（ms）",
    "at_ccli_field_qwen_code_voice_model": "语音模型",
    "at_ccli_field_qwen_code_voice_model_hint": "留空使用 CLI 默认",
    "at_ccli_field_qwen_code_context_file_name": "上下文文件名",
    "at_ccli_field_qwen_code_context_auto_compact_threshold": "自动压缩阈值（0-1）",
    "at_ccli_field_qwen_code_context_import_format": "导入格式",
    "at_ccli_field_qwen_code_context_load_from_include_directories": "从包含目录加载",
    "at_ccli_field_qwen_code_context_file_filtering_respect_git_ignore": "遵循 .gitignore",
    "at_ccli_field_qwen_code_context_file_filtering_respect_qwen_ignore": "遵循 .qwenignore",
    "at_ccli_field_qwen_code_context_file_filtering_enable_recursive_file_search": "递归文件搜索",
    "at_ccli_field_qwen_code_context_file_filtering_enable_fuzzy_search": "模糊搜索",
    "at_ccli_field_qwen_code_context_clear_context_on_idle_tool_results_threshold_minutes": "空闲清理阈值（分钟）",
    "at_ccli_field_qwen_code_context_clear_context_on_idle_tool_results_num_to_keep": "保留工具结果条数",
    "at_ccli_field_qwen_code_context_clear_context_on_idle_tool_results_total_chars_threshold": "工具结果总字符阈值",
    "at_ccli_field_qwen_code_tools_sandbox_image": "沙箱镜像",
    "at_ccli_field_qwen_code_tools_shell_enable_interactive_shell": "交互式 shell",
    "at_ccli_field_qwen_code_tools_shell_default_timeout_ms": "Shell 默认超时（ms）",
    "at_ccli_field_qwen_code_tools_shell_heartbeat_interval_ms": "Shell 心跳间隔（ms）",
    "at_ccli_field_qwen_code_tools_approval_mode": "审批模式",
    "at_ccli_field_qwen_code_tools_discovery_command": "工具发现命令",
    "at_ccli_field_qwen_code_tools_call_command": "工具调用命令",
    "at_ccli_field_qwen_code_tools_use_ripgrep": "使用 ripgrep",
    "at_ccli_field_qwen_code_tools_use_builtin_ripgrep": "使用内置 ripgrep",
    "at_ccli_field_qwen_code_tools_workflows_enabled": "启用工作流",
    "at_ccli_field_qwen_code_tools_workflow_size_guideline": "工作流规模指引",
    "at_ccli_field_qwen_code_tools_workflow_name_only": "工作流仅按名匹配",
    "at_ccli_field_qwen_code_tools_truncate_tool_output_threshold": "工具输出截断字符阈值",
    "at_ccli_field_qwen_code_tools_truncate_tool_output_lines": "工具输出截断行数",
    "at_ccli_field_qwen_code_tools_tool_search_enabled": "工具搜索",
    "at_ccli_field_qwen_code_tools_tool_search_threshold": "工具搜索阈值",
    "at_ccli_field_qwen_code_tools_list_directory_enabled": "目录列表工具",
    "at_ccli_field_qwen_code_tools_todo_write_enabled": "待办工具",
    "at_ccli_field_qwen_code_general_language": "界面语言（需重启）",
    "at_ccli_field_qwen_code_general_output_language": "模型输出语言（需重启）",
    "at_ccli_field_qwen_code_general_output_language_hint": "auto / 具体语言",
    "at_ccli_field_qwen_code_general_output_style": "输出风格",
    "at_ccli_field_qwen_code_general_enable_auto_update": "自动更新（需重启）",
    "at_ccli_field_qwen_code_general_chat_recording": "聊天记录落盘（关闭后 --continue/--resume 失效）",
    "at_ccli_field_qwen_code_general_vim_mode": "Vim 键位",
    "at_ccli_field_qwen_code_general_cleanup_period_days": "会话备份保留（天）",
    "at_ccli_field_qwen_code_ui_theme": "主题",
    "at_ccli_field_qwen_code_ui_render_mode": "Markdown 渲染模式",
    "at_ccli_field_qwen_code_ui_show_line_numbers": "代码块行号",
    "at_ccli_field_qwen_code_ui_hide_banner": "隐藏启动 banner",
    "at_ccli_field_qwen_code_ui_hide_tips": "隐藏提示",
    "at_ccli_field_qwen_code_ui_show_tool_call_details": "工具调用详情内联",
    "at_ccli_field_qwen_code_ui_shell_output_max_lines": "Shell 输出最大行数（0=不限）",
    "at_ccli_field_qwen_code_ui_enable_followup_suggestions": "后续建议",
    "at_ccli_field_qwen_code_ui_show_response_tokens_per_second": "显示 tokens/s 估计",
    "at_ccli_field_qwen_code_goals_model_proposed": "目标由模型提议",
    "at_ccli_field_qwen_code_memory_enable_managed_auto_memory": "托管自动记忆",
    "at_ccli_field_qwen_code_memory_enable_managed_auto_dream": "托管自动整理",
    "at_ccli_field_qwen_code_memory_enable_auto_skill": "自动技能",
    "at_ccli_field_qwen_code_memory_auto_skill_confirm": "自动技能需确认",
    "at_ccli_field_qwen_code_memory_enable_team_memory": "团队记忆",
    "at_ccli_field_qwen_code_memory_enable_team_memory_sync": "团队记忆同步",
    "at_ccli_field_qwen_code_memory_enable_structured_recall": "结构化召回",
    "at_ccli_field_qwen_code_memory_agent_timeout_minutes": "记忆代理超时（分钟）",
    "at_ccli_field_qwen_code_memory_agent_max_turns": "记忆代理最大轮数",
    "at_ccli_field_qwen_code_agents_builtin_explore_model": "内置 explore 模型",
    "at_ccli_field_qwen_code_agents_cross_session_messaging": "跨会话消息",
    "at_ccli_field_qwen_code_agents_cross_session_inbound": "跨会话入站",
    "at_ccli_field_qwen_code_mcp_server_command": "MCP 服务器命令",
    "at_ccli_field_qwen_code_mcp_tool_idle_timeout_ms": "MCP 工具空闲超时（ms）",
    "at_ccli_field_qwen_code_security_folder_trust_enabled": "文件夹信任",
    "at_ccli_field_qwen_code_serve_max_concurrent_sub_sessions_per_caller": "每调用方并发子会话",
    "at_ccli_field_qwen_code_serve_max_concurrent_sub_sessions_total": "并发子会话总数",
    "at_ccli_field_qwen_code_advanced_auto_configure_memory": "自动配置内存",
    "at_ccli_field_qwen_code_advanced_dns_resolution_order": "DNS 解析顺序",
    "at_ccli_field_qwen_code_advanced_bug_command": "bug 反馈命令",
    "at_ccli_field_qwen_code_plans_directory": "plans 目录",
    "at_ccli_field_qwen_code_experimental_session_workflow": "会话工作流",
    "at_ccli_field_qwen_code_experimental_cron": "定时任务",
    "at_ccli_field_qwen_code_experimental_todo_stop_guard": "待办停止保护",
    "at_ccli_field_qwen_code_experimental_session_writer_lease": "会话写租约",
    "at_ccli_field_qwen_code_experimental_cron_recurring_max_age_days": "周期任务最大存活（天）",
    "at_ccli_field_qwen_code_experimental_agent_team": "Agent 团队",
    "at_ccli_field_qwen_code_experimental_artifact": "产物管理",
    "at_ccli_field_qwen_code_experimental_emit_tool_use_summaries": "工具使用摘要",
    "at_ccli_field_opencode_small_model": "轻量任务模型（标题/摘要）",
    "at_ccli_field_opencode_autoupdate": "自动更新（true / false / notify）",
    "at_ccli_field_opencode_server_port": "服务端口",
    "at_ccli_field_opencode_server_hostname": "监听主机名",
    "at_ccli_field_opencode_server_mdns": "mDNS 服务发现",
    "at_ccli_field_opencode_server_mdns_domain": "mDNS 域名",
    "at_ccli_field_opencode_shell": "Shell（短名或绝对路径）",
    "at_ccli_field_opencode_tools_read": "工具：read（读文件）",
    "at_ccli_field_opencode_tools_write": "工具：write（写文件）",
    "at_ccli_field_opencode_tools_edit": "工具：edit（编辑文件）",
    "at_ccli_field_opencode_tools_glob": "工具：glob（路径匹配）",
    "at_ccli_field_opencode_tools_grep": "工具：grep（内容搜索）",
    "at_ccli_field_opencode_tools_bash": "工具：bash（执行命令）",
    "at_ccli_field_opencode_tools_webfetch": "工具：webfetch（抓取网页）",
    "at_ccli_field_opencode_tools_websearch": "工具：websearch（网络搜索）",
    "at_ccli_field_opencode_tools_task": "工具：task（派生子 Agent）",
    "at_ccli_field_opencode_tools_todowrite": "工具：todowrite（待办列表）",
    "at_ccli_field_opencode_tools_ls": "工具：ls（列目录）",
    "at_ccli_field_opencode_tools_patch": "工具：patch（打补丁）",
    "at_ccli_field_opencode_attachment_image_auto_resize": "图片自动缩放",
    "at_ccli_field_opencode_attachment_image_max_width": "最大宽度（px）",
    "at_ccli_field_opencode_attachment_image_max_height": "最大高度（px）",
    "at_ccli_field_opencode_attachment_image_max_base64_bytes": "最大 base64 体积（字节）",
    "at_ccli_field_opencode_default_agent": "默认 Agent",
    "at_ccli_field_opencode_subagent_depth": "子代理嵌套深度（0=禁，1=一层，2=两层）",
    "at_ccli_field_opencode_snapshot": "文件快照（关闭后不可回滚）",
    "at_ccli_field_opencode_compaction_auto": "上下文满时自动压缩",
    "at_ccli_field_opencode_compaction_prune": "清理旧工具输出",
    "at_ccli_field_opencode_compaction_reserved": "压缩保留 token 数",
    "at_ccli_field_opencode_permission_edit": "权限：edit（编辑文件）",
    "at_ccli_field_opencode_permission_bash": "权限：bash（执行命令）",
    "at_ccli_field_opencode_permission_webfetch": "权限：webfetch（抓取网页）",
    "at_ccli_field_opencode_permission_websearch": "权限：websearch（网络搜索）",
    "at_ccli_field_opencode_permission_task": "权限：task（派生子 Agent）",
    "at_ccli_field_opencode_permission_todowrite": "权限：todowrite（写待办）",
    "at_ccli_field_opencode_permission_lsp": "权限：lsp（语言服务器）",
    "at_ccli_field_qoder_output_style": "输出风格",
    "at_ccli_field_qoder_language": "AI 响应语言（需重启）",
    "at_ccli_field_qoder_agent": "主线程 Agent（需重启）",
    "at_ccli_field_qoder_ui_language": "界面语言（立即生效）",
    "at_ccli_field_qoder_ui_theme": "主题",
    "at_ccli_field_qoder_ui_auto_theme_switching": "跟随终端背景自动切换明暗",
    "at_ccli_field_qoder_ui_max_turns": "单条 prompt 最大轮数（1000/2000/3000/unlimited）",
    "at_ccli_field_qoder_ui_hide_banner": "隐藏启动 banner",
    "at_ccli_field_qoder_ui_show_line_numbers": "代码块行号",
    "at_ccli_field_qoder_ui_loading_phrases": "加载时显示内容",
    "at_ccli_field_qoder_ui_accessibility_screen_reader": "读屏模式（需重启）",
    "at_ccli_field_qoder_model_reasoning_effort": "推理强度",
    "at_ccli_field_qoder_tools_use_ripgrep": "使用 ripgrep 搜索",
    "at_ccli_field_qoder_tools_shell_inactivity_timeout": "Shell 无输出超时（秒）",
    "at_ccli_field_qoder_security_folder_trust_enabled": "文件夹信任（需重启）",
    "at_ccli_field_qoder_security_disable_yolo_mode": "禁用 YOLO（bypass_permissions）模式",
    "at_ccli_field_qoder_security_block_git_extensions": "阻止从 Git 安装扩展（需重启）",
    "at_ccli_field_qoder_security_environment_variable_redaction_enabled": "环境变量脱敏（需重启）",
    "at_ccli_field_qoder_status_line_type": "状态栏类型（当前仅 command）",
    "at_ccli_field_qoder_status_line_command": "状态栏 Shell 命令（stdin 收会话 JSON）",
    "at_ccli_field_qoder_status_line_padding": "状态栏水平边距（字符）",
    "at_ccli_preset_harmony": "鸿蒙 AI 开发",
    "at_ccli_preset_harmony_install": "CLT 26.0.0（内嵌 NEXT SDK+hdc）+ JDK 21 + Node 22.20+（engines 硬要求 + TLS 指纹代际）",
    "at_ccli_preset_harmony_tc_note": "工具链动 CR（env）= 团队级决策，preset 只生成建议清单，不自动执行",
    "at_ccli_preset_harmony_mcp_1": "devecocli serve（官方 stdio MCP 主锚：ArkTS LSP check/hover/definition + clangd + 文档）",
    "at_ccli_preset_harmony_mcp_2": "devecocli-mcp（可选，capability_search）",
    "at_ccli_preset_harmony_mcp_note": "走现有 McpSelector 链手动绑定，零新接口",
    "at_ccli_preset_harmony_artifact": "HAP 包 → MinIO → 工作台审批",
    "at_ccli_preset_web": "网站开发",
    "at_ccli_preset_web_install": "Node 24.5+（指纹代际；容器不 apt 系统包，走共享卷或 nvm-in-container）；pnpm/corepack 随场景",
    "at_ccli_preset_web_tc_note": "工具链动 CR（env）= 团队级决策，preset 只生成建议清单",
    "at_ccli_preset_web_mcp_1": "浏览器 MCP（playwright 类，UI 验证闭环）",
    "at_ccli_preset_web_mcp_2": "部署目标 MCP（视场景）",
    "at_ccli_preset_web_mcp_note": "走现有 McpSelector 链手动绑定",
    "at_ccli_preset_web_artifact": "dist 包/静态站",
    "at_ccli_preset_android": "Android 开发",
    "at_ccli_preset_android_install": "Android SDK cmdline-tools + JDK 17 → 共享卷（大件）",
    "at_ccli_preset_android_tc_note": "工具链动 CR（env）= 团队级决策，preset 只生成建议清单",
    "at_ccli_preset_android_mcp_1": "SDK 文档库 MCP（API 文档检索）",
    "at_ccli_preset_android_mcp_2": "adb 设备 MCP（可选，物理设备/模拟器）",
    "at_ccli_preset_android_mcp_note": "走现有 McpSelector 链手动绑定",
    "at_ccli_preset_ios": "iOS 开发",
    "at_ccli_preset_ios_install": "Swift 文档库（离线）→ 共享卷；Linux 容器内无 Xcode，明确边界",
    "at_ccli_preset_ios_tc_note": "边界写死不藏着：.ipa 构建/签名必须回 macOS 侧",
    "at_ccli_preset_ios_mcp_1": "Apple 文档检索 MCP",
    "at_ccli_preset_ios_mcp_note": "走现有 McpSelector 链手动绑定",
    "at_ccli_preset_ios_artifact": "工程快照（.ipa 走 macOS 构建侧）",
    "at_ccli_preset_embedded_install": "arm-none-eabi-gcc / ESP-IDF / Zephyr 按 MCU 平台 → 共享卷",
    "at_ccli_preset_embedded_tc_note": "工具链动 CR（env）= 团队级决策，preset 只生成建议清单",
    "at_ccli_preset_embedded_mcp_1": "平台文档库 MCP",
    "at_ccli_preset_embedded_mcp_2": "串口/烧录 MCP（可选）",
    "at_ccli_preset_embedded_mcp_note": "走现有 McpSelector 链手动绑定",
    "at_ccli_preset_gencode": "通用 Coding（最小形态）",
    "at_ccli_preset_gencode_install": "无",
    "at_ccli_preset_gencode_artifact": "任意代码产物",
    "at_ccli_section_model": "模型（Model）",
    "at_ccli_section_fast_model": "快速模型",
    "at_ccli_section_advisor_model": "顾问模型",
    "at_ccli_section_vision_model": "视觉模型",
    "at_ccli_section_compaction_model": "压缩模型",
    "at_ccli_section_image_model": "图像模型",
    "at_ccli_section_voice_model": "语音（Voice）",
    "at_ccli_section_context": "上下文（Context）",
    "at_ccli_section_tools": "工具（Tools）",
    "at_ccli_section_goals": "目标（Goals）",
    "at_ccli_section_memory": "记忆（Memory）",
    "at_ccli_section_agents": "子代理（Agents）",
    "at_ccli_section_permissions": "权限（Permissions）",
    "at_ccli_section_slash_commands": "斜杠命令",
    "at_ccli_section_skills": "技能（Skills）",
    "at_ccli_section_mcp": "MCP 允许列表",
    "at_ccli_section_mcp_servers": "MCP 服务器",
    "at_ccli_section_security": "安全（Security）",
    "at_ccli_section_serve": "服务模式",
    "at_ccli_section_advanced": "高级（Advanced）",
    "at_ccli_section_experimental": "实验性",
    "at_ccli_section_general": "通用（General）",
    "at_ccli_section_output": "输出（Output）",
    "at_ccli_section_review": "代码评审",
    "at_ccli_section_ui": "界面（UI）",
    "at_ccli_section_ide": "IDE 集成",
    "at_ccli_section_privacy": "隐私",
    "at_ccli_section_telemetry": "遥测（Telemetry）",
    "at_ccli_section_outbound_correlation": "出站关联",
    "at_ccli_section_model_fallbacks": "模型回退",
    "at_ccli_section_model_pricing": "模型计价",
    "at_ccli_section_plans_directory": "plans 目录",
    "at_ccli_section_small_model": "轻量任务模型",
    "at_ccli_section_server": "服务器（serve/web）",
    "at_ccli_section_attachment": "图片附件",
    "at_ccli_section_compaction": "上下文压缩",
    "at_ccli_section_permission": "权限（Permission）",
    "at_ccli_section_watcher": "文件监听",
    "at_ccli_section_plugin": "插件",
    "at_ccli_section_instructions": "指令文件",
    "at_ccli_section_disabled_providers": "禁用提供商",
    "at_ccli_section_enabled_providers": "启用提供商（白名单）",
    "at_ccli_section_provider": "提供商（Provider）",
    "at_ccli_section_agent": "自定义 Agent",
    "at_ccli_section_command": "自定义命令",
    "at_ccli_section_default_agent": "默认 Agent",
    "at_ccli_section_subagent_depth": "子代理深度",
    "at_ccli_section_snapshot": "文件快照（可回滚）",
    "at_ccli_section_autoupdate": "自动更新",
    "at_ccli_section_formatter": "代码格式化",
    "at_ccli_section_lsp": "LSP 服务器",
    "at_ccli_section_output_style": "输出风格",
    "at_ccli_section_language": "响应语言",
    "at_ccli_section_status_line": "状态栏",
    "at_ccli_preset_embedded_arch": "arm64 16K 页系统（如 Pi）：qwen-code 0.25.0 的 bundled ripgrep 崩溃后自动优雅降级 built-in grep，无需配置字段。若未来需手动钉死内置搜索，正确字段是 tools.useRipgrep:false（= built-in grep）——不是 tools.useBuiltinRipgrep（那只切 bundled rg → 系统级 rg，且仅 useRipgrep=true 时生效）。",
    "at_ccli_warn_qwen_code": "modelProviders 由 Higress 网关管理（默认跟 Worker）——一般无需在此配置。Qwen Code 0.25.x 已知行为：settings 的 model 可能仍请求默认模型（qwen3.7-max），自定义网关无此模型时报 403——headless 建议 per-run -m <model> 指定。API Key 由网关侧管理；容器内直连场景写 env 块（JSON 补丁）或 ~/.qwen/.env，不要写已废弃的 security.auth.apiKey。",
    "at_ccli_warn_opencode": "OpenCode 1.19.x 只读项目级 <workspace>/.config/opencode/opencode.json；本面板写全局 ~/.config/opencode/，对 opencode run --dir 可能不生效——provider 配置需放项目级（JSON 补丁）。",
    "at_ccli_warn_qoder": "Qoder 账号登录走 QODER_PERSONAL_ACCESS_TOKEN env（非 settings）；BYOK 自定义模型走 /model 向导。本表单管 model / tools / mcp / permissions。",
  })

function cjkLiteralCount(code) {
  let n = 0;
  for (const line of code.split('\n')) {
    for (const m of line.matchAll(/'([^']*)'/g)) {
      if (CJK_RE.test(m[1])) n++;
    }
  }
  return n;
}

function stringRefSet(code) {
  const out = new Set();
  for (const m of code.matchAll(/\$r\('app\.string\.([a-z0-9_]+)'\)/g)) {
    out.add(m[1]);
  }
  return out;
}

export async function run(t) {
  const baseRes = JSON.parse(readRepo('entry/src/main/resources/base/element/string.json')).string;
  const enRes = JSON.parse(readRepo('entry/src/main/resources/en/element/string.json')).string;
  const baseMap = new Map(baseRes.map((x) => [x.name, x.value]));
  const enMap = new Map(enRes.map((x) => [x.name, x.value]));
  const baseNames = baseRes.map((x) => x.name).sort();
  const enNames = enRes.map((x) => x.name).sort();
  const newKeys = baseNames.filter((n) => CLI_NEW_KEY_RE.test(n));

  // 总量与键集（本套件只钉 258 CLI 键）
  t.eq('base 键数 = 3508（终态）', baseNames.length, 3508);
  t.eq('en 键数 = 3508（与 base 相等）', enNames.length, 3508);
  t.eq('base/en 键集一致', enNames, baseNames);
  t.eq('CLI 新增键数 = 258', newKeys.length, 258);

  // 新键 base/en 配对 + base 值逐字中文
  t.eq('新键全部在 base', newKeys.filter((k) => !baseMap.has(k)), []);
  t.eq('新键全部在 en', newKeys.filter((k) => !enMap.has(k)), []);
  const zhDrift = Object.entries(EXPECTED_ZH)
    .filter(([k, zh]) => baseMap.get(k) !== zh)
    .map(([k]) => k);
  t.eq('base 值 = 源中文逐字（258 条）', zhDrift, []);
  t.eq('EXPECTED_ZH 覆盖 = 258 键', Object.keys(EXPECTED_ZH).length, 258);

  // en 值非空且无 CJK
  const badEn = newKeys.filter((k) => {
    const v = String(enMap.get(k) ?? '');
    return v.length === 0 || CJK_RE.test(v);
  });
  t.eq('en 值非空且无 CJK', badEn, []);

  // 两服务文件 CJK 字符串字面量 = 0
  const catCode = src(CAT_REL);
  const preCode = src(PRE_REL);
  t.eq('AtCodingCliCatalog.ets CJK 字面量 = 0', cjkLiteralCount(catCode), 0);
  t.eq('AtCodingCliPresets.ets CJK 字面量 = 0', cjkLiteralCount(preCode), 0);

  // at_ccli_* $r 引用全部可解析（且恰好 258 个、逐键一次）
  const refs = new Set([...stringRefSet(catCode), ...stringRefSet(preCode)]);
  const ccliRefs = [...refs].filter((n) => n.startsWith('at_ccli_'));
  t.eq('at_ccli_* 引用数 = 258（与新增键一一对应）', ccliRefs.length, 258);
  t.eq('引用全部可解析于 base string.json', ccliRefs.filter((n) => !baseMap.has(n)), []);
  t.eq('每个新增键至少被引用一次', newKeys.filter((k) => !refs.has(k)), []);

  // 机器值不翻译（仍以字面量留在源码）
  t.hasAll('catalog：非中文枚举 hint 保持字面量', catCode, [
    "'auto / zh-CN / fr …'",
    "'Concise / Proactive / Explanatory / Learning / default'",
    "'Qwen Dark / Qwen Light …'",
    "'true / false / notify'",
    "'1000 / 2000 / 3000 / unlimited'",
  ]);
  t.hasAll('presets：机器值保持字面量', preCode, [
    "'MCU / Embedded'",
    "'APK/AAB'",
    "'.bin/.elf'",
    "'shell': 'Shell'",
    "'/mnt/agentteam/toolchains/harmony/'",
  ]);
}
