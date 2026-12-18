/*
 * 仓内自测（scripts/selftest）公共工具。
 *
 * 口径：
 *   - 纯 Node 24（`stripTypeScriptTypes`），不联网、不装依赖、不需要设备；
 *   - 直接读仓库源码，必要处把真实源码抽成模块 + 内存 stub 执行（行为级断言）；
 *   - 不绑定 git diff 白名单 / 提交号（可长期复跑）；一次性断言留在 .cache/。
 *   - 生成模块写 repo 的 `.cache/selftest-gen/`（已 gitignore），run.mjs 结束时清理。
 */
import { readFileSync, writeFileSync, mkdirSync, rmSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { stripTypeScriptTypes } from 'node:module';

export const HERE = dirname(fileURLToPath(import.meta.url));
export const REPO = join(HERE, '..', '..');
export const ETS = join(REPO, 'entry/src/main/ets');
export const GEN_DIR = join(REPO, '.cache', 'selftest-gen');

export class Suite {
  constructor(name) {
    this.name = name;
    this.pass = 0;
    this.fail = 0;
    this.failures = [];
  }

  ok(name, cond, detail = '') {
    if (cond) {
      this.pass++;
    } else {
      this.fail++;
      this.failures.push(`${name}${detail ? ' :: ' + detail : ''}`);
    }
    return !!cond;
  }

  eq(name, actual, expected) {
    const a = JSON.stringify(actual);
    const b = JSON.stringify(expected);
    return this.ok(name, a === b, a === b ? '' : `actual=${a} expected=${b}`);
  }

  hasAll(name, text, needles) {
    const miss = needles.filter((n) => !text.includes(n));
    return this.ok(name, miss.length === 0, miss.length ? `missing: ${miss.join(' | ')}` : '');
  }

  notHas(name, text, needle) {
    return this.ok(name, !text.includes(needle), `unexpected: ${needle}`);
  }

  match(name, text, re) {
    return this.ok(name, re.test(text), `pattern=${re}`);
  }
}

export function src(rel) {
  return readFileSync(join(ETS, rel), 'utf8');
}

export function readRepo(rel) {
  return readFileSync(join(REPO, rel), 'utf8');
}

export function stripImports(s) {
  return s.replace(/^import[\s\S]*?from\s+'[^']+';\n/gm, '');
}

// i18n Node 桩——执行服务代码（02/05/06/12/14 套件）的
// run() 开头调用一次。stripImports/makeHolder/loadEts 都把 import 行剥掉，
// `t($r('app.string.<key>'))` / `tf($r(...), args)` 变成自由标识符 → 由 globalThis 解析。
// 桩解析 base(zh) 值（= 用户默认语言看到的文案）：行为断言口径与迁移前逐字一致；
// en 侧（非空/无 CJK/占位符序列）由 14 套件静态断言覆盖。
// $r 原样返回资源名；t 按键查 base 值（未初始化/缺失 → ''，与 I18n.ets 未 init 口径一致）；
// tf 依次把 %s/%d 替换为参数（printf 顺序，与 services/I18n.ets 的 tf 同口径）。
let i18nBaseMap = null;
export function installI18nStub() {
  if (i18nBaseMap === null) {
    const doc = JSON.parse(readRepo('entry/src/main/resources/base/element/string.json'));
    i18nBaseMap = {};
    for (const x of doc.string) {
      i18nBaseMap[x.name] = x.value;
    }
  }
  globalThis.$r = (name) => name;
  globalThis.t = (res) => {
    const k = String(res).replace(/^app\.string\./, '');
    return i18nBaseMap[k] ?? '';
  };
  globalThis.tf = (res, ...args) => {
    const k = String(res).replace(/^app\.string\./, '');
    let s = i18nBaseMap[k] ?? '';
    for (const a of args) {
      s = s.replace(/%[sd]/, String(a));
    }
    return s;
  };
}

export function stripTypes(code) {
  // Node ≥26 的 stripTypeScriptTypes 移除了 mode:'transform'（仅接受 'strip'；
  // 口径原为 Node 24 + transform）。等价复刻：先把 enum（本仓 selftest
  // 目标文件唯一不可擦除语法：LoadState.ets / UserDir.ets）手动转 const 对象，
  // 再走 strip 模式剥类型注解。注意：strip 保留注释（transform 经 SWC 重序列化
  // 丢注释）——受影响断言（suite-05 L3）语义等价调整为「stripComments 后无 L3」。
  const enumRe = /export\s+enum\s+([A-Za-z_$][\w$]*)\s*\{([^{}]*)\}/g;
  const out = code.replace(enumRe, (_m, name, body) => {
    const members = [];
    const memberRe = /^([A-Za-z_$][\w$]*)\s*=\s*('[^']*'|"[^"]*"|-?\d[\d.eE+]*)(,?)/gm;
    let mm;
    while ((mm = memberRe.exec(body)) !== null) {
      members.push(`${mm[1]}: ${mm[2]}`);
    }
    return `export const ${name} = { ${members.join(', ')} }`;
  });
  return stripTypeScriptTypes(out, { mode: 'strip' });
}

// 去注释（保留字符串内 // 的保守处理，与源码扫描同口径）。
export function stripComments(code) {
  return code.replace(/\/\*[\s\S]*?\*\//g, '').replace(/(^|[^:])\/\/.*$/gm, '$1');
}

// maskComments 收口共享——suite-07/08/10 的旧副本
// （朴素版：无正则字面量识别；escapeHtml 的 /"/g、/'/g 内含引号字符会被误判为字符串
// 开始，导致其后行注释漏掩）与 suite-11 的修复版不一致。以 suite-11 修复版语义
// 为唯一口径上提共享（CJK 扫描器同口径）：注释字符替换为空格（保留字符串
// 内容与长度），正则字面量靠 lastChar/lastWord 识别（本仓 service 新模块代码内无
// 除法运算符，误判面极小）。
export function maskComments(text) {
  const out = text.split('');
  let i = 0;
  let inStr = '';
  let inLine = false;
  let inBlock = false;
  let lastChar = '';   // 最近的非空白非注释字符（字符串外）
  let lastWord = '';   // 最近的标识符词（return/typeof 等关键词判定）
  while (i < text.length) {
    const c = text[i];
    const n = text[i + 1];
    if (inLine) {
      if (c === '\n') {
        inLine = false;
        lastChar = '';
      } else {
        out[i] = ' ';
      }
      i++;
      continue;
    }
    if (inBlock) {
      if (c === '*' && n === '/') {
        out[i] = ' ';
        out[i + 1] = ' ';
        inBlock = false;
        i += 2;
      } else {
        if (c !== '\n') {
          out[i] = ' ';
        }
        i++;
      }
      continue;
    }
    if (inStr.length > 0) {
      if (c === '\\') {
        i += 2;
        continue;
      }
      if (c === inStr) {
        inStr = '';
        lastChar = c;
        lastWord = '';
      }
      i++;
      continue;
    }
    if (c === '\n') {
      i++;
      lastChar = '';
      lastWord = '';
      continue;
    }
    if (c === '/' && n === '/') {
      inLine = true;
      out[i] = ' ';
      out[i + 1] = ' ';
      i += 2;
      continue;
    }
    if (c === '/' && n === '*') {
      inBlock = true;
      out[i] = ' ';
      out[i + 1] = ' ';
      i += 2;
      continue;
    }
    if (c === '/' && regexStartOK(lastChar, lastWord)) {
      // 正则字面量：吃到未转义的类外 '/'（不含跨行）
      i++;
      let inClass = false;
      while (i < text.length) {
        const rc = text[i];
        if (rc === '\\') {
          i += 2;
          continue;
        }
        if (rc === '\n') {
          i++;
          break;
        }
        if (inClass) {
          if (rc === ']') {
            inClass = false;
          }
        } else if (rc === '[') {
          inClass = true;
        } else if (rc === '/') {
          i++;
          break;
        }
        i++;
      }
      while (i < text.length && /[a-z]/.test(text[i])) {
        i++; // flags
      }
      lastChar = '/';
      lastWord = '';
      continue;
    }
    if (c === "'" || c === '"' || c === '`') {
      inStr = c;
      lastChar = c;
      lastWord = '';
    } else if (/[A-Za-z_$]/.test(c)) {
      lastChar = c;
      lastWord += c;
    } else if (c !== ' ' && c !== '\t') {
      lastChar = c;
      lastWord = '';
    }
    i++;
  }
  return out.join('');
}

// '/' 是否可能开始正则字面量（依据前一个有意义 token；本仓 service 新模块
// 代码内无除法运算符，误判面极小）——maskComments 的内部判定，供共享复用。
export function regexStartOK(lastChar, lastWord) {
  if (lastChar === '') {
    return true;
  }
  if ('([,=:+-*/%&|!<>?~^;{'.indexOf(lastChar) >= 0) {
    return true;
  }
  if (lastChar === "'" || lastChar === '"' || lastChar === '`'
    || lastChar === ')' || lastChar === ']' || /[0-9]/.test(lastChar)) {
    return false;
  }
  if (/[A-Za-z_$]/.test(lastChar)) {
    return ['return', 'typeof', 'case', 'in', 'of', 'new', 'delete', 'void', 'throw', 'else', 'do']
      .indexOf(lastWord) >= 0;
  }
  return true;
}

export function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

// 从源码里取一个函数（含 async / export 前缀；按花括号配对，跳过字符串/注释）。
export function extractFn(source, name) {
  const re = new RegExp(`(?:export\\s+)?(?:async\\s+)?function\\s+${name}\\s*\\(`);
  const m = re.exec(source);
  if (m === null) {
    return '';
  }
  const brace = source.indexOf('{', m.index);
  if (brace < 0) {
    return '';
  }
  const end = matchBrace(source, brace);
  if (end < 0) {
    return '';
  }
  // 去掉 export 前缀（放进 makeHolder 的 Function body 时不能有 export）；
  // async 必须保留（否则 async 函数体里的 await 会变成非 async 函数内的语法错误）。
  const hasAsync = /async\s+function/.test(m[0]);
  const start = hasAsync ? source.indexOf('async', m.index) : source.indexOf('function', m.index);
  return source.slice(start, end + 1);
}

export function matchBrace(source, braceIdx) {
  let depth = 0;
  let inStr = '';
  let inLine = false;
  let inBlock = false;
  for (let i = braceIdx; i < source.length; i++) {
    const c = source[i];
    const n = source[i + 1];
    if (inLine) {
      if (c === '\n') {
        inLine = false;
      }
      continue;
    }
    if (inBlock) {
      if (c === '*' && n === '/') {
        inBlock = false;
        i++;
      }
      continue;
    }
    if (inStr.length > 0) {
      if (c === '\\') {
        i++;
        continue;
      }
      if (c === inStr) {
        inStr = '';
      }
      continue;
    }
    if (c === '/' && n === '/') {
      inLine = true;
      i++;
      continue;
    }
    if (c === '/' && n === '*') {
      inBlock = true;
      i++;
      continue;
    }
    if (c === "'" || c === '"' || c === '`') {
      inStr = c;
      continue;
    }
    if (c === '{') {
      depth++;
    } else if (c === '}') {
      depth--;
      if (depth === 0) {
        return i;
      }
    }
  }
  return -1;
}

// 把若干函数（ts 源码）+ 依赖参数装进 Function，返回 factory 产出的对象。
export function makeHolder(depNames, tsBody) {
  const jsBody = stripTypes(`function __holder() {\n${tsBody}\n}`);
  const start = jsBody.indexOf('{');
  const end = jsBody.lastIndexOf('}');
  // eslint-disable-next-line no-new-func
  const factory = new Function(...depNames, jsBody.slice(start + 1, end));
  return (...args) => factory(...args);
}

export function ensureGenDir() {
  mkdirSync(GEN_DIR, { recursive: true });
}

export function cleanGenDir() {
  rmSync(GEN_DIR, { recursive: true, force: true });
}

export async function writeGenModule(name, code) {
  ensureGenDir();
  const p = join(GEN_DIR, name);
  writeFileSync(p, code, 'utf8');
  return import(pathToFileURL(p).href);
}

// 执行 01-05 测试模块并汇总；返回 {pass, fail, failures}。
export async function runSuites(moduleNames) {
  cleanGenDir();
  const results = [];
  for (const name of moduleNames) {
    const mod = await import(new URL(`./${name}`, import.meta.url).href);
    const suite = new Suite(name);
    try {
      await mod.run(suite);
    } catch (e) {
      suite.ok(`${name} 执行未抛异常`, false, e && e.stack ? e.stack.split('\n').slice(0, 4).join(' | ') : String(e));
    }
    results.push(suite);
    console.log(`[selftest] ${name}: PASS=${suite.pass} FAIL=${suite.fail}`);
    for (const f of suite.failures) {
      console.log(`FAIL: ${f}`);
    }
  }
  const pass = results.reduce((a, s) => a + s.pass, 0);
  const fail = results.reduce((a, s) => a + s.fail, 0);
  const failures = results.flatMap((s) => s.failures.map((f) => `${s.name}: ${f}`));
  return { pass, fail, failures, results };
}

// 本地后端 162 新增键显式清单。旧套件（06–15）计算「此前键集」
// SHA 钉 / 键数时用以排除——at_team_/at_ops_ 等前缀与此前旧键重叠，不能用前缀正则。
export const LOCAL_BACKEND_NEW_KEY_NAMES = [
  'at_local_matrix_addr_missing', 'at_local_not_logged_in_settings', 'at_local_not_logged_in', 'at_local_body_json_required', 'at_local_body_not_json',
  'at_local_no_address', 'at_local_no_addr_any', 'at_local_transport_fail', 'at_local_resp_parse_fail', 'at_local_req_fail',
  'at_local_req_fail_no_addr', 'at_local_unnamed_task', 'at_local_invalid_file_path', 'at_local_ctl_addr_missing', 'at_local_docker_logs_bad_component',
  'at_local_docker_logs_token_needed', 'at_local_docker_logs_fetch_fail', 'at_local_mx_upload_need_multipart', 'at_local_mx_upload_no_file', 'at_local_mx_upload_empty',
  'at_local_mx_upload_fail', 'at_local_mx_no_content_uri', 'at_local_dm_bad_mxid', 'at_local_dm_user_required', 'at_local_mx_messages_fail',
  'at_local_mx_messages_req_fail', 'at_local_markread_ids_required', 'at_local_search_term_empty', 'at_local_search_term_long', 'at_local_search_limit_range',
  'at_local_mx_search_fail', 'at_local_mx_search_req_fail', 'at_local_media_download_fail', 'at_local_media_dl_detail_prefix', 'at_local_media_dl_errcode_legend',
  'at_local_media_proxy_http_only', 'at_local_media_proxy_fail', 'at_local_notify_unavailable', 'at_local_pinned_note', 'at_local_all_addr_req_fail',
  'at_local_ctl_proxy_path_restricted', 'at_local_err_connect_timeout', 'at_local_err_read_timeout', 'at_local_err_dns', 'at_local_err_refused',
  'at_local_err_tls_verify', 'at_local_err_tls_verify_detail', 'at_local_err_tls_handshake_detail', 'at_local_err_tls_handshake_error_detail', 'at_local_err_cancelled',
  'at_local_err_connect_fail', 'at_local_hint_basic_rejected', 'at_local_hint_basic_needed', 'at_local_hint_key_rejected', 'at_local_hint_key_needed',
  'at_local_hint_token_rejected', 'at_local_hint_forbidden', 'at_local_token_non_ascii', 'at_cfg_read_busy', 'at_cfg_body_must_object',
  'at_cfg_config_must_object', 'at_cfg_save_refused_unreadable', 'at_cfg_gap_entry_lan_auth_no_addr', 'at_cfg_gap_entry_wan_auth_no_addr', 'at_cfg_entry_lan_label',
  'at_cfg_entry_wan_label', 'at_cfg_rev_conflict', 'at_cfg_not_loaded', 'at_cfg_save_fail', 'at_cfg_login_creds_required',
  'at_cfg_login_cfg_unreadable', 'at_cfg_login_matrix_missing', 'at_cfg_login_bad_json', 'at_cfg_login_persist_fail', 'at_cfg_login_all_fail',
  'at_cfg_gap_basic_no_user', 'at_cfg_gap_basic_user_changed', 'at_cfg_gap_basic_no_creds', 'at_cfg_gap_apikey_no_creds', 'at_cfg_gap_auth_basic',
  'at_cfg_gap_pos_template', 'at_cfg_gap_who', 'at_cfg_gap_no_creds_suffix', 'at_cfg_path_label', 'at_sync_status_todo',
  'at_sync_status_dispatched', 'at_sync_status_in_progress', 'at_sync_status_submitted', 'at_sync_status_done', 'at_sync_status_failed',
  'at_sync_status_blocked', 'at_sync_status_cancelled', 'at_sync_status_revision', 'at_sync_invite_unknown_user', 'at_sync_invite_template',
  'at_team_l2_403_detail', 'at_team_structure_fetch_fail', 'at_team_not_found', 'at_team_no_workers', 'at_team_container_timeout',
  'at_team_invalid_name', 'at_team_invalid_path', 'at_team_shared_dir_unreachable', 'at_team_files_list_fail', 'at_team_file_not_found',
  'at_team_file_missing', 'at_team_file_read_fail', 'at_team_file_too_big', 'at_team_file_binary', 'at_team_scan_stale',
  'at_teams_empty_room', 'at_teams_long_report', 'at_att_no_creds', 'at_att_projects_fail', 'at_att_projects_http',
  'at_att_projects_bad_json', 'at_att_fetch_fail', 'at_att_task_id_required', 'at_att_answer_required', 'at_att_no_room',
  'at_att_already_answered', 'at_att_answer_option', 'at_att_answer_too_long', 'at_att_not_logged_in', 'at_att_send_fail',
  'at_att_send_http', 'at_att_record_save_fail', 'at_ops_ctl_token_missing', 'at_ops_ctl_addr_missing', 'at_ops_sglang_parse_fail',
  'at_ops_debug_tasks_unsupported', 'at_ops_sglang_loads_disabled', 'at_ops_sglang_all_failed', 'at_ops_sglang_models_disabled', 'at_live_rooms_transport_fail',
  'at_live_rooms_fail', 'at_live_host_bridge_unavailable', 'at_gw_name_required', 'at_gw_route_name_required', 'at_gw_provider_name_required',
  'at_disp_teams_rooms_unported', 'at_disp_events_unported', 'at_disp_dial_stats_unported', 'at_disp_approval_list_unported', 'at_disp_approval_set_unported',
  'at_kb_ctl_auth_required', 'at_kb_container_timeout_advice', 'at_kb_dir_too_big', 'at_kb_tar_parse_fail', 'at_kb_dir_list_fail',
  'at_kb_tar_extract_fail', 'at_kb_invalid_agent', 'at_kb_invalid_dir_path', 'at_kb_file_not_found_path', 'at_kb_docker_unavailable',
  'at_kb_batch_read_fail', 'at_kb_search_term_missing', 'at_kb_containers_fail', 'at_kb_workers_fail', 'at_kb_docker_unreachable',
  'at_kbwsf_container_missing', 'at_kbwsf_workspace_missing'
];

// 其它服务层 45 新增键显式清单。同上注意——at_rc_gate_*/at_node_*/
// at_chan_name_*/at_home_live_*/at_ccli_registry_* 等前缀下既有此前的旧键
// （at_rc_gate_400 / at_ccli_field_* / at_home_identity_*），不能用前缀正则，
// 旧套件（06–16）计算「此前键集」SHA 钉 / 键数时用以排除。
export const SERVICES_NEW_KEY_NAMES = [
  'at_rc_gate_timeout_title', 'at_rc_gate_tool_call_budget_title', 'at_rc_gate_qualitative_rubric_title',
  'at_rc_gate_completion_rubric_title', 'at_rc_gate_iteration_desc', 'at_rc_gate_doom_loop_desc',
  'at_rc_gate_token_budget_desc', 'at_rc_gate_timeout_desc', 'at_rc_gate_tool_call_budget_desc',
  'at_rc_gate_qualitative_rubric_desc', 'at_rc_gate_completion_rubric_desc',
  'at_node_ver_resp_not_json', 'at_node_req_failed', 'at_node_exec_no_id',
  'at_node_ver_not_found_in_container', 'at_node_probe_output_invalid', 'at_node_probe_failed_fmt',
  'at_node_probe_failed', 'at_node_need_l1', 'at_node_container_not_found', 'at_node_container_name_invalid',
  'at_ops_need_l1',
  'at_live_appr_title_room', 'at_live_mention_title', 'at_live_mention_title_room',
  'at_live_invite_title', 'at_live_task_done_title', 'at_live_task_status_title',
  'at_ccli_registry_resp_not_json', 'at_ccli_registry_no_version', 'at_ccli_registry_unreachable',
  'at_ccli_check_updates_need_l1',
  'at_human_cr_read_invalid',
  'at_chan_name_dingtalk', 'at_chan_name_feishu', 'at_chan_name_wecom', 'at_chan_name_wechat',
  'at_chan_name_console', 'at_chan_name_xiaoyi', 'at_chan_name_yuanbao', 'at_chan_name_voice',
  'at_home_live_connected', 'at_home_live_reconnecting', 'at_home_live_disconnected',
  'at_files_rollback_failed'
];

// UI 层 22 新增键显式清单（pages/** + components/** 硬编码中文 i18n 化）。
// 同上注意：at_ccli_* / at_import_* / at_env_* 等前缀下既有旧键，不能用前缀正则；
// 新套件（18）与旧套件计算「此前键集」SHA 钉 / 键数时用以排除。
export const UI_NEW_KEY_NAMES = [
  'at_ccli_ctrl_unsupported', 'at_ccli_deploy_unsupported', 'at_ccli_worker_unreachable',
  'at_ccli_probe_fmt', 'at_ccli_refreshing', 'at_ccli_conn_not_ready', 'at_ccli_list_timeout',
  'at_backup_done_encrypted', 'at_backup_done_sandbox_fail', 'at_backup_save_fail',
  'at_backup_file_sandbox_title', 'at_backup_sandbox_note', 'at_backup_save_as',
  'at_import_sandbox_read_fail', 'at_import_no_sandbox_export', 'at_import_export_read_fail',
  'at_import_load_latest',
  'at_env_detail_retry',
  'at_files_kind_file',
  'at_chat_me_suffix',
  'at_rc_values_total',
  'at_upgrade_versions_load_fail'
];

// i18n 卫生——新增 14 个 common_* 通用动作/状态键
// （收口 17 组同值通用词重复键：加载中…/刷新/重试/保存/取消/下载/编辑/状态/已保存/复制/
//  名称/全部/收起/查看/Worker/模型/返回）。旧套件计算「此前键集」SHA 钉时须一并排除。
export const COMMON_NEW_KEY_NAMES = [
  'common_all', 'common_collapse', 'common_copy', 'common_download',
  'common_edit', 'common_loading', 'common_model', 'common_name',
  'common_refresh', 'common_retry', 'common_saved', 'common_status',
  'common_view', 'common_worker'
];

// i18n 卫生删除的 338 个键名（183 真未用 + 155 同值合并成员）。
// 全部属于原始基线键集（不属于任何新键族）。旧套件（07/08/10/11/14/15/16/17/18）
// 从「当前键集 − 各代新键」重算历史键集时，须把本清单加回再排序，六代历史 SHA 钉原值不变。
export const I18N_HYGIENE_REMOVED_KEY_NAMES = [
  'at_art_action_download', 'at_art_action_view', 'at_art_preview_retry', 'at_audit_loading', 'at_audit_refresh', 'at_ccli_model_tag',
  'at_ccli_refresh', 'at_ccli_retry', 'at_ccli_saved', 'at_chan_conflict_block', 'at_chan_conflict_cancel', 'at_chan_edit',
  'at_chan_loading', 'at_chan_refresh', 'at_chan_save', 'at_chat_copy', 'at_chat_download', 'at_chat_edit',
  'at_chat_filter_all', 'at_chat_filter_dm', 'at_chat_filter_team', 'at_chat_loading', 'at_chat_no_send_perm', 'at_chat_older_loading',
  'at_chat_pane_title', 'at_chat_rename_done', 'at_chat_retry', 'at_chat_room_name', 'at_chat_search_ctx_off', 'at_chat_search_cur_room',
  'at_chat_search_loading', 'at_chat_search_room_ph', 'at_chat_search_tab_all', 'at_chat_show_tools', 'at_chat_sort_name', 'at_chat_unmute',
  'at_chat_view', 'at_chats_loading', 'at_chats_refresh', 'at_chats_retry', 'at_chats_steps_collapse', 'at_chats_steps_expand',
  'at_chats_view_btn', 'at_chats_worker_label', 'at_cli_loading', 'at_common_cancel', 'at_conn_hint', 'at_conn_need_login',
  'at_diag_err_retry_btn', 'at_diag_kind_worker', 'at_diag_loading', 'at_env_load_failed', 'at_env_loading', 'at_env_rte_group_all',
  'at_env_rte_refresh', 'at_env_save', 'at_files_action_download', 'at_files_action_edit', 'at_files_col_name', 'at_files_conflict',
  'at_files_copy', 'at_files_download', 'at_files_loading', 'at_files_manage_title', 'at_files_move_ph', 'at_files_no_dirs',
  'at_files_overwrite_cancel', 'at_files_quota', 'at_files_quota_set', 'at_files_quota_set_ph', 'at_files_refresh', 'at_files_retry',
  'at_files_saved', 'at_files_sort_name', 'at_files_sort_time', 'at_files_sync_settings', 'at_files_trash', 'at_files_trash_col_path',
  'at_files_trash_err', 'at_files_trash_meta', 'at_files_trash_sort', 'at_files_upl_cancel', 'at_files_upl_retry', 'at_filesync_dir',
  'at_filesync_dir_denied', 'at_filesync_dir_disable', 'at_filesync_dir_enable', 'at_filesync_dir_io', 'at_filesync_dir_unsupported', 'at_filesync_set_add',
  'at_filesync_set_exclude', 'at_filesync_set_glob_ph', 'at_filesync_set_include', 'at_filesync_set_save', 'at_filesync_set_scope_saved_pruned', 'at_filesync_set_status',
  'at_filesync_toggle', 'at_gate_status_label', 'at_home_stat_worker', 'at_knowledge_3d_tip', 'at_knowledge_collapse', 'at_knowledge_desc_remote',
  'at_knowledge_dir_loading', 'at_knowledge_download', 'at_knowledge_graph_loading', 'at_knowledge_merged_team', 'at_knowledge_not_text_tip', 'at_knowledge_refresh',
  'at_knowledge_reprobe', 'at_knowledge_role_worker', 'at_knowledge_search_loading', 'at_knowledge_view_2d', 'at_knowledge_view_3d', 'at_lightbox_save',
  'at_lightbox_save_ok', 'at_llm_retry', 'at_manage_access_hint', 'at_manage_access_sub', 'at_manage_cancel', 'at_manage_caps_section',
  'at_manage_copy', 'at_manage_domain_pending', 'at_manage_empty', 'at_manage_fallback_cmd', 'at_manage_image', 'at_manage_loading',
  'at_manage_matrix_id', 'at_manage_mcp', 'at_manage_model_current', 'at_manage_ops_entries', 'at_manage_people_empty', 'at_manage_perm_level',
  'at_manage_pick_hint', 'at_manage_quota_ph', 'at_manage_quota_sub', 'at_manage_quota_title', 'at_manage_refresh', 'at_manage_retry',
  'at_manage_runtime_section', 'at_manage_save', 'at_manage_save_fail_count', 'at_manage_saved', 'at_manage_search_empty', 'at_manage_skills',
  'at_manage_soul_title', 'at_manage_tab_cluster', 'at_manage_tab_crd', 'at_manage_tab_people', 'at_manage_tab_team', 'at_manage_teams_of',
  'at_manage_title', 'at_manage_worker_detail', 'at_manage_worker_detail_sub', 'at_mcp_cancel', 'at_mcp_edit', 'at_mcp_retry',
  'at_mcp_save', 'at_mgr_loading', 'at_mgr_logs_loading', 'at_model_panel_model', 'at_models_cancel', 'at_models_edit',
  'at_models_loading', 'at_models_name', 'at_models_refresh', 'at_models_save', 'at_models_title', 'at_nav_back',
  'at_notify_attn_cancel', 'at_notify_seg_all', 'at_notify_sys_btn_view', 'at_ops_loading', 'at_ops_logs', 'at_ops_logs_all',
  'at_ops_logs_count', 'at_ops_runs_status', 'at_ops_runs_worker', 'at_ops_ver_controller', 'at_ops_view_log', 'at_people_detail_title',
  'at_people_empty_no_admin', 'at_people_gone', 'at_people_saved', 'at_proj_files_refresh', 'at_pw_copy', 'at_rc_ctx_dialog',
  'at_rc_ctx_dialog_tip', 'at_rc_gate_default', 'at_rc_loading', 'at_rc_loop_catalog', 'at_rc_loop_new_ph', 'at_rc_loop_refresh',
  'at_rc_refresh', 'at_rc_save', 'at_rc_saved', 'at_rc_surface_retry', 'at_refresh_failed', 'at_refresh_loading',
  'at_refresh_offline', 'at_refresh_ok', 'at_refresh_retry', 'at_room_copy', 'at_room_detail', 'at_room_refresh',
  'at_selfcheck_all', 'at_settings_admin_need_fields', 'at_settings_copy', 'at_settings_retry', 'at_skill_f_agents', 'at_skill_f_source',
  'at_skills_collapse', 'at_skills_detail_retry', 'at_skills_download', 'at_skills_edit_mcp', 'at_skills_loading', 'at_skills_refresh',
  'at_skills_save', 'at_skmatrix_cancel', 'at_skmatrix_loading', 'at_skmatrix_refresh', 'at_skmatrix_retry', 'at_skmatrix_save',
  'at_standalone_model', 'at_team_acc_account', 'at_team_acc_changed', 'at_team_acc_changed_n', 'at_team_acc_copy', 'at_team_acc_empty',
  'at_team_acc_hint', 'at_team_acc_status', 'at_team_acc_tap_view', 'at_team_accessible_teams', 'at_team_admin_section', 'at_team_back_topology',
  'at_team_col_worker', 'at_team_confirm_delete_human', 'at_team_crd_export', 'at_team_crd_exported', 'at_team_deleted', 'at_team_detail',
  'at_team_detail_config', 'at_team_edit', 'at_team_export_fail', 'at_team_f_worker_name', 'at_team_heartbeat', 'at_team_image',
  'at_team_loading', 'at_team_manager_scope_note', 'at_team_member_more', 'at_team_members_all', 'at_team_meta_leader', 'at_team_mgr_logs',
  'at_team_mgr_logs_fail', 'at_team_model', 'at_team_model_path', 'at_team_no_rooms', 'at_team_perm_access_hint', 'at_team_perm_copy_cmd',
  'at_team_perm_crd_desc', 'at_team_perm_l1', 'at_team_perm_l2', 'at_team_perm_manage', 'at_team_phase_b_toast', 'at_team_quick_actions',
  'at_team_ready', 'at_team_refresh', 'at_team_retry', 'at_team_save', 'at_team_saved', 'at_team_search_empty',
  'at_team_search_team_ph', 'at_team_search_worker_ph', 'at_team_section_access', 'at_team_section_humans', 'at_team_section_status', 'at_team_self',
  'at_team_state_label', 'at_team_team_room', 'at_team_version', 'at_team_worker_create', 'at_team_worker_create_btn', 'at_team_worker_created',
  'at_team_worker_exists', 'at_team_worker_model_ph', 'at_team_worker_name_ph', 'at_team_worker_soul_ph', 'at_thread_view', 'at_tools_refresh',
  'at_trace_back', 'at_trace_loading', 'at_upgrade_collapse', 'at_upgrade_confirm_container', 'at_upgrade_confirm_target', 'at_upgrade_confirm_worker',
  'at_upgrade_job_target', 'at_upgrade_job_title', 'at_upgrade_refresh', 'at_upgrade_row_cur_latest', 'at_upgrade_row_cur_target', 'at_upgrade_row_current',
  'at_upgrade_row_skip', 'at_upgrade_row_unknown', 'at_upgrade_run', 'at_upgrade_run_fail', 'at_upgrade_running', 'at_wf_dag_btn_collapse',
  'at_wf_list_steps', 'at_wf_loading', 'at_wf_rail_tasks', 'at_wf_refresh', 'at_wf_snap_status', 'at_wf_sort_name',
  'at_wf_task_cancel_back', 'at_wf_th_actions', 'at_wf_th_room', 'at_wf_th_status', 'at_wf_th_steps', 'at_wf_th_task',
  'at_wf_th_time', 'at_wf_topo_accept', 'at_wf_topo_count', 'at_wf_topo_download', 'at_wf_topo_view', 'at_wfs_download',
  'at_wfs_edit', 'at_wfs_loading', 'at_wfs_refresh', 'at_wfs_save', 'at_wfs_saved', 'at_worker_field_model',
  'at_worker_field_name', 'at_wpl_col_name', 'at_wpl_loading', 'at_wpl_refresh', 'at_ws_add_path', 'chat_msg_copy',
  'load_state_loading', 'load_state_retry'
];

// 残留用户可见文本补迁批——新增 10 键显式清单
// （AtUpgrade 2 / kbCompute+kbWsf 5 / settingsBackup 2）。
// 同上注意：at_upgrade_*/at_kb_*/at_impex_* 前缀下既有旧键，
// 不能用前缀正则；旧套件（06–19）计算「此前键集」SHA 钉 / 键数时须一并排除。
export const RESIDUAL_TEXT_NEW_KEY_NAMES = [
  'at_upgrade_request_failed', 'at_upgrade_l1_required',
  'at_kb_file_tar_too_big', 'at_kb_file_too_big_preview', 'at_kb_binary_preview_unsupported',
  'at_kb_dir_not_found', 'at_kb_ws_top', 'at_kb_gzip_ctx_unavailable',
  'at_impex_import_failed_prefix', 'at_impex_errors_sep'
];

// 登录诊断批（429/401-403 归因/me 401 三分/verify audit）新增 i18n 键 11 个：
// 加入「排除新键」历史键集复算清单 → 此前键集 SHA 钉保持不变；
// 当前全键集钉（19 / 20）随键数 3487 → 3508 重算。
export const LOGIN_DIAG_NEW_KEY_NAMES = [
  'at_login_err_rate_limited', 'at_login_err_rate_retry', 'at_login_err_rate_later',
  'at_login_err_gw_basic', 'at_login_err_gw_bearer', 'at_login_err_gw_none',
  'at_login_err_bad_creds', 'at_login_err_me_slot_override', 'at_login_err_me_rejected',
  'at_login_err_vctl_not_admin', 'at_login_err_vctl_unverified'
];

// 个人文件同步·公共「文档/AgentTeams」目录（仅平板/2in1 可开启）新增 6 键：
// 恢复 0c97fdd 时代被清理的同步目录入口（UI 移入「同步设置」弹窗）；加入历史键集排除清单。
export const FILESYNC_DOCS_NEW_KEY_NAMES = [
  'at_filesync_dir', 'at_filesync_dir_enable', 'at_filesync_dir_disable',
  'at_filesync_dir_unsupported', 'at_filesync_dir_denied', 'at_filesync_dir_io'
];

// 应用内「开源许可」页新增 4 键（标题/入口/副标题/读取失败）；加入历史键集排除清单。
export const LICENSES_PAGE_NEW_KEY_NAMES = [
  'at_settings_about_title', 'at_licenses_title', 'at_licenses_sub', 'at_licenses_load_fail'
];

// UI 整合——「设置」页名「配置与自检」→「设置」（at_settings_title 值改，键不变）；
// 首页「配置与自检」行改「账号与服务器」行（推 'accounts' 页）+「运行自检」行移除 →
// 删 2 键（at_home_settings / at_home_selfcheck，代码零引用）；「账号与服务器」页段②标题
// 新增 1 键 at_settings_addr_title。基线键数 3525 → 3524（base/en 同步）。
export const SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES = ['at_home_settings', 'at_home_selfcheck'];
export const SETTINGS_ACCOUNTS_NEW_KEY_NAMES = ['at_settings_addr_title'];

// IA 二批——切换账号 = 对话框 + 添加账号 = 独立整页
// （pages/AccountAddPage.ets）：新增 2 键（at_accountadd_title 页标题 /
// at_accounts_switch_btn 设置页账号行按钮）；at_accounts_add 由 AccountCenter
// 对话框底部「添加账号」行复用（旧 AccountCenter 内嵌表单按钮同值，键不变）。
// 基线键数 3524 → 3526（base/en 同步）。「此前键集」历史钉经本清单排除保持原值。
export const ACCOUNT_ADD_PAGE_NEW_KEY_NAMES = ['at_accountadd_title', 'at_accounts_switch_btn'];

// 配置备份域自「设置」页迁「账号与服务器」页（定案
// 「导入导出属于账号与服务器」）：设置页读失败专卡 = 重试 + 指针行（推 'accounts'）→
// 新增 1 键 at_settings_read_fail_go_accounts（base+en）。基线键数 3526 → 3527
// （base/en 同步）。「此前键集」历史钉经本清单排除保持原值；终态键集 SHA 重算新钉（19 / 20）。
export const SETTINGS_READ_FAIL_NEW_KEY_NAMES = ['at_settings_read_fail_go_accounts'];

// 导出 = 每次导出一把一次性密码的 v4 自包含信封
//（AES-256-GCM 包随机 CEK；密码不落盘；旧 v3/v2/v1 不可导入）+ 删持久导出门
//（GatePwDialog / cfgExportGate 门态族 / export_key.json）+ 删聊天布局诊断（chatdiag）。
// 基线键数 3527 → 3488（−61 +22，base/en 同步）。
// 61 个被删键在历史上均属于「此前键集」→ 必须还原进 19 / 20 的历史 SHA 钉
// 复算，否则钉值漂移。
export const EXPORT_V4_REMOVED_KEY_NAMES = [
  'at_gate_title', 'at_gate_set', 'at_gate_unset', 'at_gate_set_btn', 'at_gate_change_btn',
  'at_gate_sheet_title', 'at_gate_new_ph', 'at_gate_confirm_ph', 'at_gate_too_short', 'at_gate_mismatch',
  'at_gate_set_ok', 'at_gate_set_fail', 'at_gate_verify_ph', 'at_gate_verify_hint', 'at_gate_enter_first',
  'at_gate_wrong', 'at_gate_not_set', 'at_gate_legacy_confirm', 'at_gate_legacy_aborted', 'at_gate_unlock_btn',
  'at_gate_unlocking', 'at_gate_legacy_status', 'at_gate_legacy_reset', 'at_gate_v2_confirm',
  'at_gate_err_v1_no_kek', 'at_gate_err_not_set', 'at_gate_err_missing_pw', 'at_gate_err_wk_len', 'at_gate_err_cek_len',
  'at_gate_err_not_v3', 'at_gate_err_decrypt_fail', 'at_gate_err_env_bad_json', 'at_gate_err_env_not_object',
  'at_gate_err_unsupported_alg', 'at_gate_err_env_missing_iv_ct', 'at_gate_err_env_bad_iv_ct', 'at_gate_err_env_iv_ct_len',
  'at_gate_shape_bad_json', 'at_gate_shape_not_object', 'at_gate_shape_not_v3', 'at_gate_shape_unsupported_alg',
  'at_gate_shape_iv_bad', 'at_gate_shape_ct_bad',
  'at_impex_gate_not_set', 'at_impex_gate_missing_pw', 'at_impex_pw_wrong',
  'at_selfcheck_chatdiag_title', 'at_selfcheck_chatdiag_remeasure', 'at_selfcheck_chatdiag_line_mode',
  'at_selfcheck_chatdiag_wide', 'at_selfcheck_chatdiag_narrow', 'at_selfcheck_chatdiag_line_container',
  'at_selfcheck_chatdiag_landscape', 'at_selfcheck_chatdiag_portrait', 'at_selfcheck_chatdiag_line_pane',
  'at_selfcheck_chatdiag_line_content', 'at_selfcheck_chatdiag_content_over', 'at_selfcheck_chatdiag_content_ok',
  'at_selfcheck_chatdiag_no_sample', 'at_selfcheck_chatdiag_footnote',
  'at_settings_read_fail_gate'
];
// 被删键中属安全/账密代新增的 22 键（19 at_gate_err_*/at_gate_shape_* + 3 at_impex_gate_*）：
// 安全/账密代才加入键集 → 「原始 / 此前」键集不含它们 → 那两个历史钉只还原其余 39 键。
export const EXPORT_V4_REMOVED_ACCOUNT_ERA_KEY_NAMES = [
  'at_gate_err_v1_no_kek', 'at_gate_err_not_set', 'at_gate_err_missing_pw', 'at_gate_err_wk_len', 'at_gate_err_cek_len',
  'at_gate_err_not_v3', 'at_gate_err_decrypt_fail', 'at_gate_err_env_bad_json', 'at_gate_err_env_not_object',
  'at_gate_err_unsupported_alg', 'at_gate_err_env_missing_iv_ct', 'at_gate_err_env_bad_iv_ct', 'at_gate_err_env_iv_ct_len',
  'at_gate_shape_bad_json', 'at_gate_shape_not_object', 'at_gate_shape_not_v3', 'at_gate_shape_unsupported_alg',
  'at_gate_shape_iv_bad', 'at_gate_shape_ct_bad',
  'at_impex_gate_not_set', 'at_impex_gate_missing_pw', 'at_impex_pw_wrong'
];
export const EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES =
  EXPORT_V4_REMOVED_KEY_NAMES.filter((n) => !EXPORT_V4_REMOVED_ACCOUNT_ERA_KEY_NAMES.includes(n));
// 新增 22 导出密码键（文档清单 + 历史键集复算排除）：at_impex_* 3 键在原始/此前钉由 ACCOUNT_NEW_KEY_RE 正则
// 已覆盖，at_selfcheck_run_btn 不匹配 SELFCHECK_NEW_KEY_RE 正则（at_selfcheck_ ≠ at_self_）→ 全部 22 键
// 在每代历史钉的过滤器中显式排除，保持六代钉原值。
export const EXPORT_V4_NEW_KEY_NAMES = [
  'at_export_pw_ph', 'at_export_pw_confirm_ph', 'at_export_pw_hint', 'at_export_pw_mismatch',
  'at_export_pw_too_short', 'at_export_btn', 'at_exporting', 'at_import_pw_ph', 'at_impex_export_pw_missing',
  'at_impex_import_pw_missing', 'at_impex_legacy_format', 'at_export_err_decrypt_fail',
  'at_export_shape_bad_json', 'at_export_shape_not_object', 'at_export_shape_not_v4', 'at_export_shape_unsupported_alg',
  'at_export_shape_salt_bad', 'at_export_shape_iter_bad', 'at_export_shape_wrappedkey_bad', 'at_export_shape_iv_bad',
  'at_export_shape_ct_bad', 'at_selfcheck_run_btn'
];

// 导出/导入域拆分（定案：「导出配置应该在账号与服务器
// 页面，而不是添加账号（还没填怎么导出）；添加账号可以导入」）：SettingsBackupSection
// 拆为 SettingsExportSection（导出钮 + 落盘状态 + 自持导出弹窗，宿主「账号与服务器」页
// 保存钮之后）+ SettingsImportEntry（导入入口，「添加账号与服务器」页表单之前）。
// 拆行后「备份与恢复」IosGroup 组标题键 at_settings_backup_title 零消费 → 删 1 键。
// 该键是原始基线键（原始 3149 键集成员）→ 属于**所有**历史键集
// （原始 … 此前）→ 必须还原进各代历史 SHA 钉复算，否则六代历史钉全部漂移。
// 基线键数 3488 → 3487（base/en 同步）。终态键集 SHA 重算新钉（19 / 20）。
export const SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES = ['at_settings_backup_title'];
