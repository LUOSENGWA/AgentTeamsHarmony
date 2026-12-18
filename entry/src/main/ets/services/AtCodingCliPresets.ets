/*
 * AtCodingCliPresets.ets —— Coding CLI 场景 preset（插件 codingCliPresets.ts
 * 六场景数据移植）。文案（preset 名 / 工具链 / MCP / 告警 / 分组标签）
 * 已移入 i18n 资源（at_ccli_preset_* / at_ccli_warn_* /
 * at_ccli_section_* 键），服务层 t($r(...)) 解析；机器值
 * （preset.id / 共享卷路径 / 模型名 / 非中文词条）不翻译。
 *
 * preset 语义（与上游 Web 一致）：
 * - settingsPatch：一键 PUT 到该 CLI 的 settings（深合并；模型名等）；
 * - toolchain / mcp / artifacts：仅建议清单——动 CR（env）/绑 MCP
 *   是团队级决策，preset 不自动执行（human_confirm 门）。
 */
import { objOf } from './JsonUtil';
import { t } from './I18n';
import { isRedactedValue } from './AtCodingCli';

export class PresetToolchain {
  sharedVolume: string = '';
  install: string = '';
  env: Record<string, string> = {};
  note: string = '';
}

export class PresetMcp {
  suggested: string[] = [];
  note: string = '';
}

export class CodingCliPreset {
  id: string = '';
  name: string = '';
  settingsPatch: Record<string, Object> = {};
  toolchain: PresetToolchain = new PresetToolchain();
  mcp: PresetMcp = new PresetMcp();
  artifactNote: string = '';
  archNote: string = '';

  constructor(id: string, name: string) {
    this.id = id;
    this.name = name;
  }
}

function modelPatch(modelName: string): Record<string, Object> {
  const model: Record<string, Object> = {};
  model['name'] = modelName;
  const patch: Record<string, Object> = {};
  patch['model'] = model;
  return patch;
}

const COMMON_MODEL: string = 'qwen3.6-27b-fp8';

export const CODING_CLI_PRESETS: CodingCliPreset[] = [
  buildPresetHarmony(),
  buildPresetWeb(),
  buildPresetAndroid(),
  buildPresetIos(),
  buildPresetEmbedded(),
  buildPresetGencode()
];

function buildPresetHarmony(): CodingCliPreset {
  const p: CodingCliPreset = new CodingCliPreset('p-harmony', t($r('app.string.at_ccli_preset_harmony')));
  p.settingsPatch = modelPatch(COMMON_MODEL);
  p.toolchain.sharedVolume = '/mnt/agentteam/toolchains/harmony/';
  p.toolchain.install = t($r('app.string.at_ccli_preset_harmony_install'));
  const env: Record<string, string> = {};
  env['DEVECO_CLI_CLT_PATH'] = '<shared_volume>/clt';
  env['DEVECO_CLI_DATA_DIR'] = '<shared_volume>/data';
  env['JAVA_HOME'] = '<shared_volume>/jdk21';
  env['DEVECO_CLI_DISABLE_TELEMETRY'] = '1';
  p.toolchain.env = env;
  p.toolchain.note = t($r('app.string.at_ccli_preset_harmony_tc_note'));
  p.mcp.suggested = [
    t($r('app.string.at_ccli_preset_harmony_mcp_1')),
    t($r('app.string.at_ccli_preset_harmony_mcp_2'))
  ];
  p.mcp.note = t($r('app.string.at_ccli_preset_harmony_mcp_note'));
  p.artifactNote = t($r('app.string.at_ccli_preset_harmony_artifact'));
  return p;
}

function buildPresetWeb(): CodingCliPreset {
  const p: CodingCliPreset = new CodingCliPreset('p-web', t($r('app.string.at_ccli_preset_web')));
  p.settingsPatch = modelPatch(COMMON_MODEL);
  p.toolchain.sharedVolume = '/mnt/agentteam/toolchains/web/';
  p.toolchain.install = t($r('app.string.at_ccli_preset_web_install'));
  p.toolchain.note = t($r('app.string.at_ccli_preset_web_tc_note'));
  p.mcp.suggested = [t($r('app.string.at_ccli_preset_web_mcp_1')), t($r('app.string.at_ccli_preset_web_mcp_2'))];
  p.mcp.note = t($r('app.string.at_ccli_preset_web_mcp_note'));
  p.artifactNote = t($r('app.string.at_ccli_preset_web_artifact'));
  return p;
}

function buildPresetAndroid(): CodingCliPreset {
  const p: CodingCliPreset = new CodingCliPreset('p-android', t($r('app.string.at_ccli_preset_android')));
  p.settingsPatch = modelPatch(COMMON_MODEL);
  p.toolchain.sharedVolume = '/mnt/agentteam/toolchains/android/';
  p.toolchain.install = t($r('app.string.at_ccli_preset_android_install'));
  const env: Record<string, string> = {};
  env['ANDROID_HOME'] = '<shared_volume>/android-sdk';
  p.toolchain.env = env;
  p.toolchain.note = t($r('app.string.at_ccli_preset_android_tc_note'));
  p.mcp.suggested = [t($r('app.string.at_ccli_preset_android_mcp_1')), t($r('app.string.at_ccli_preset_android_mcp_2'))];
  p.mcp.note = t($r('app.string.at_ccli_preset_android_mcp_note'));
  p.artifactNote = 'APK/AAB';
  return p;
}

function buildPresetIos(): CodingCliPreset {
  const p: CodingCliPreset = new CodingCliPreset('p-ios', t($r('app.string.at_ccli_preset_ios')));
  p.settingsPatch = modelPatch(COMMON_MODEL);
  p.toolchain.sharedVolume = '/mnt/agentteam/toolchains/ios/';
  p.toolchain.install = t($r('app.string.at_ccli_preset_ios_install'));
  p.toolchain.note = t($r('app.string.at_ccli_preset_ios_tc_note'));
  p.mcp.suggested = [t($r('app.string.at_ccli_preset_ios_mcp_1'))];
  p.mcp.note = t($r('app.string.at_ccli_preset_ios_mcp_note'));
  p.artifactNote = t($r('app.string.at_ccli_preset_ios_artifact'));
  return p;
}

function buildPresetEmbedded(): CodingCliPreset {
  const p: CodingCliPreset = new CodingCliPreset('p-embedded', 'MCU / Embedded');
  p.settingsPatch = modelPatch(COMMON_MODEL);
  p.archNote = t($r('app.string.at_ccli_preset_embedded_arch'));
  p.toolchain.sharedVolume = '/mnt/agentteam/toolchains/embedded/';
  p.toolchain.install = t($r('app.string.at_ccli_preset_embedded_install'));
  p.toolchain.note = t($r('app.string.at_ccli_preset_embedded_tc_note'));
  p.mcp.suggested = [t($r('app.string.at_ccli_preset_embedded_mcp_1')), t($r('app.string.at_ccli_preset_embedded_mcp_2'))];
  p.mcp.note = t($r('app.string.at_ccli_preset_embedded_mcp_note'));
  p.artifactNote = '.bin/.elf';
  return p;
}

function buildPresetGencode(): CodingCliPreset {
  const p: CodingCliPreset = new CodingCliPreset('p-gencode', t($r('app.string.at_ccli_preset_gencode')));
  // 最小 preset：settings 不额外写（= 安装后默认态）
  p.toolchain.install = t($r('app.string.at_ccli_preset_gencode_install'));
  p.artifactNote = t($r('app.string.at_ccli_preset_gencode_artifact'));
  return p;
}

// ---------- CLI 元信息（插件 codingCliPresets.ts 口径移植；
// 单 locale 工程，zh 源文本直取） ----------

// 每 CLI 已知坑告警（插件 CODING_CLI_WARNINGS；选中 CLI 时显示——
// 把「配置写了但不生效」的坑前置）
export const CODING_CLI_WARNINGS: Record<string, string> = {
  'qwen-code':
    t($r('app.string.at_ccli_warn_qwen_code')),
  'opencode':
    t($r('app.string.at_ccli_warn_opencode')),
  'qoder':
    t($r('app.string.at_ccli_warn_qoder'))
};

// 顶层分组标签（插件 SECTION_LABELS zh 列；无词条回退裸键名）
// ArkTS 口径：Record 字面量键须字符串字面量（裸标识符键触发 arkts-no-untyped-obj-literals）
export const SECTION_LABELS: Record<string, string> = {
  'model': t($r('app.string.at_ccli_section_model')),
  'fastModel': t($r('app.string.at_ccli_section_fast_model')),
  'advisorModel': t($r('app.string.at_ccli_section_advisor_model')),
  'visionModel': t($r('app.string.at_ccli_section_vision_model')),
  'compactionModel': t($r('app.string.at_ccli_section_compaction_model')),
  'imageModel': t($r('app.string.at_ccli_section_image_model')),
  'voiceModel': t($r('app.string.at_ccli_section_voice_model')),
  'context': t($r('app.string.at_ccli_section_context')),
  'tools': t($r('app.string.at_ccli_section_tools')),
  'goals': t($r('app.string.at_ccli_section_goals')),
  'memory': t($r('app.string.at_ccli_section_memory')),
  'agents': t($r('app.string.at_ccli_section_agents')),
  'permissions': t($r('app.string.at_ccli_section_permissions')),
  'slashCommands': t($r('app.string.at_ccli_section_slash_commands')),
  'skills': t($r('app.string.at_ccli_section_skills')),
  'mcp': t($r('app.string.at_ccli_section_mcp')),
  'mcpServers': t($r('app.string.at_ccli_section_mcp_servers')),
  'security': t($r('app.string.at_ccli_section_security')),
  'serve': t($r('app.string.at_ccli_section_serve')),
  'advanced': t($r('app.string.at_ccli_section_advanced')),
  'experimental': t($r('app.string.at_ccli_section_experimental')),
  'general': t($r('app.string.at_ccli_section_general')),
  'output': t($r('app.string.at_ccli_section_output')),
  'review': t($r('app.string.at_ccli_section_review')),
  'ui': t($r('app.string.at_ccli_section_ui')),
  'ide': t($r('app.string.at_ccli_section_ide')),
  'privacy': t($r('app.string.at_ccli_section_privacy')),
  'telemetry': t($r('app.string.at_ccli_section_telemetry')),
  'outboundCorrelation': t($r('app.string.at_ccli_section_outbound_correlation')),
  'modelFallbacks': t($r('app.string.at_ccli_section_model_fallbacks')),
  'modelPricing': t($r('app.string.at_ccli_section_model_pricing')),
  'plansDirectory': t($r('app.string.at_ccli_section_plans_directory')),
  'small_model': t($r('app.string.at_ccli_section_small_model')),
  'server': t($r('app.string.at_ccli_section_server')),
  'shell': 'Shell',
  'attachment': t($r('app.string.at_ccli_section_attachment')),
  'compaction': t($r('app.string.at_ccli_section_compaction')),
  'permission': t($r('app.string.at_ccli_section_permission')),
  'watcher': t($r('app.string.at_ccli_section_watcher')),
  'plugin': t($r('app.string.at_ccli_section_plugin')),
  'instructions': t($r('app.string.at_ccli_section_instructions')),
  'disabled_providers': t($r('app.string.at_ccli_section_disabled_providers')),
  'enabled_providers': t($r('app.string.at_ccli_section_enabled_providers')),
  'provider': t($r('app.string.at_ccli_section_provider')),
  'agent': t($r('app.string.at_ccli_section_agent')),
  'command': t($r('app.string.at_ccli_section_command')),
  'default_agent': t($r('app.string.at_ccli_section_default_agent')),
  'subagent_depth': t($r('app.string.at_ccli_section_subagent_depth')),
  'snapshot': t($r('app.string.at_ccli_section_snapshot')),
  'autoupdate': t($r('app.string.at_ccli_section_autoupdate')),
  'formatter': t($r('app.string.at_ccli_section_formatter')),
  'lsp': t($r('app.string.at_ccli_section_lsp')),
  'outputStyle': t($r('app.string.at_ccli_section_output_style')),
  'language': t($r('app.string.at_ccli_section_language')),
  'statusLine': t($r('app.string.at_ccli_section_status_line'))
};

// 分组标题（顶层键 → zh 标签；无标签 = 裸键名）
export function ccliSectionLabel(key: string): string {
  const v: string | undefined = SECTION_LABELS[key];
  return v !== undefined ? v : key;
}

// qwen-code 废弃字段检测（插件 qwenDeprecatedAuthFields 1:1）——
// base 里出现非空的 security.auth.apiKey / baseUrl（含 redacted 占位）→ 命中列表
export function qwenDeprecatedAuthFields(settings: Record<string, Object> | null): string[] {
  const out: string[] = [];
  if (settings === null) {
    return out;
  }
  const sec: Record<string, Object> | null = objOf(settings['security']);
  const auth: Record<string, Object> | null = sec === null ? null : objOf(sec['auth']);
  if (auth === null) {
    return out;
  }
  const keys: string[] = ['apiKey', 'baseUrl'];
  for (const k of keys) {
    const v: Object = auth[k];
    if (typeof v === 'string') {
      if ((v as string).length > 0) {
        out.push(`security.auth.${k}`);
      }
    } else if (isRedactedValue(v)) {
      out.push(`security.auth.${k}`);
    }
  }
  return out;
}
