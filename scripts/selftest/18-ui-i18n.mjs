/*
 * UI 层（pages/** + components/**）残留硬编码中文 i18n 化不变量
 * + 2 项遗留（5 条死 SHEET_PROBE 探针删除 / settingsText.verifyToastFailText 判定源结构化）。
 * （仓内持久不变量；不绑定提交号 / git diff；可长期复跑。）
 *
 * 范围：8 迁移文件（用户可见 CJK 字面量 → t($r(...)) / tf($r(...), args)，Variant S）
 *      components/CodingCliPanel.ets          （loadErr 三分支 + 探测 toast + 刷新 toast，+tf import）
 *      components/settings/SettingsExportSection.ets（拆分更名：原 SettingsBackupSections 导出域
 *                                             → 导出配置钮 + 落盘状态 + 自持导出弹窗；导出完成×2 / 另存成功·失败 / 沙箱标题·说明·按钮；
 *                                             复用既有 at_wfs_download_ok「已保存到所选位置」）
 *      components/settings/ImportDialog.ets   （沙箱读取失败 / 无导出文件 / 读取失败 toast + 载入按钮）
 *      components/WorkerCodingCliPanel.ets    （连接未就绪 loadError + withTimeout 超时 msg）
 *      components/WorkerEnvPanel.ets          （「读取失败（detail）——请先重试」→ at_env_detail_retry）
 *      components/humanfiles/HumanFilesLogic.ets（文件夹/文件类型标签；「文件夹」复用 at_files_kind_dir，
 *                                             新增 at_files_kind_file 避免与复数 hub tab 键 at_hub_files 耦合）
 *      components/VersionTablePicker.ets      （版本列表加载失败兜底）
 *      components/WfPanelsCommon.ets          （fmtWfTime → 复用 at_art_date_md「%d月%d日 %s」）
 *      components/WorkerSurfaceRcPanel.ets    （值预览「…（共 N 条）」→ at_rc_values_total）
 *      components/chatpane/ChatPaneDerive.ets （成员 chip「（我）」后缀 → at_chat_me_suffix，+tf import）
 *      + 2 页文件探针删除：pages/RoomDetailPage.ets/ pages/SettingsPage.ets
 *      + 2 项遗留：
 *      1) SHEET_PROBE（0.5.0.112 半模态诊断版探针，0.5.1 出厂 const=false）5 条 toast 调用点全删 +
 *         SheetGate.ets 常量与注释移除 + SheetDiag.ets 交叉引用改写为仅指 SHEET_DIAG_ENABLED；
 *      2) services/settings/settingsText.ets verifyToastFailText：原 5 个中文子串字面量判定
 *         （'token 无效'/'凭据错误'/'账号或密码'/'超时'/'无法连接'）→ 结构化键集判定（key = 结构化码）：
 *         凭据类 {at_verify_token_invalid, at_verify_admin_failed} / 超时类 {at_local_err_connect_timeout,
 *         at_local_err_read_timeout, conn_err_timeout} / 不可达类 {at_verify_ctl_unreachable}；
 *         匹配锚 = 键当前 locale 渲染前缀（到第一个 % 占位符为止）。
 *         → base/en string.json 各 +22 键。
 *
 * zh 逐字等价（断言 + docs 论证）：detail 输入 = 产出侧键的当前 locale 渲染 + ASCII 机器消息；
 *   5 个旧子串在 base 值中的键集成员与上述三集合恰好一致 ⇒ 旧/新在同一输入上命中同一分支
 *   ⇒ zh toast 字节相同。边界条件（文档化）：上游 %s 原文若含旧子串但非完整键渲染，旧分类、新落兜底
 *   （实践中不可达：插件响应是键渲染、上游 Controller body 为 JSON/英文）。
 * en 行为改善（断言）：at_verify_token_invalid / at_verify_admin_failed / conn_err_timeout 的
 *   en 渲染在旧判定下恒落兜底（全句 detail），现按同一键集命中短分类短语。
 *
 * 豁免（机器值/内部日志/注释/判定源，逐文件钉住，总 42 = 24 UI 文件 41 + settingsText.ets 1；SettingsPage 豁免 1）：
 *      StreamMarkdownHeal 11（Markdown 解析器注释）；Index 4（注释）；IosList 2（注释）；
 *      SheetGate 2（注释）；WorkerEnvPanel 2（L510 旧 tr() 代码注释×2，陈旧但属注释豁免）；
 *      ManagePaneCommon 2（注释）；SettingsPage 1（注释；地址表单域迁独立整页后原 2 豁免走 1，仅剩 L429「账号 · 部署 host」）；ChatRoomPane 1（注释）；
 *      DialogFrame 1（注释）；WorkerCodingCliPanel 1（注释）；WorkerRcPanel 1（注释）；
 *      WorkerSurfaceRcPanel 1（注释）；WorkflowDagCanvas 1（注释）；
 *      ChatRoomComposerBar 1（textContent '测' = measureTextSize 高度探针机器哨兵，非用户可见）；
 *      ChatRoomList 1（注释）；HomeSglangCard 1（注释）；ManageManagerConfigDialog 1（注释）；
 *      ManageWsAccessDialog 1（注释）；SettingsMiscSections 1（注释）；
 *      CcliModels 1（「响应超时」判定源， 复钉）；RcBasicTab 1（注释）；RcCfgRows 1（注释）；
 *      TeamDetailPage 1（注释）；TeamMemberListPage 1（注释）；
 *      settingsText.ets 1（L199 既有注释反引号字面量「<族>·内网/外网」，既有）。
 *
 * 断言：
 *   总量/键集/PIN：base/en 键集一致；UI 层新键 = 显式 22 名清单；
 *      此前 3817 键集（排序键 join '\n'）SHA-256 钉 + 五代 SHA 钉复钉
 *      （原始 3149 / 3407 / 3520 / 3610 / 3772）
 *   22 新键 base/en 配对 + base 值 = 源中文逐字（22 条内嵌）+ en 值 = 期望英文逐字 +
 *      en 无 CJK + %s/%d 占位符序列一致
 *   UI 文件 CJK 字面量（suite-16 scanCjkTotal 同口径）：9 归零 UI 文件 = 0 +
 *      settingsText.ets = 1（L199 既有注释字面量，既有）+
 *      24 豁免文件 = 逐文件豁免数（总 42）
 *   15 触点文件全部 $r 引用（SettingsBackupSections 32 → SettingsExportSection 31 + SettingsImportEntry 1，
 *      总数不变；文件级变化：SettingsBackupSections 39→32、ImportDialog 18→12、AccountAddPage 45→43；
 *      总数 376 → 361 → 361）可解析于 base string.json + I18n import 就位且深度正确
 *   死探针删除：SHEET_PROBE 在 SheetGate + 4 消费文件零残留； 探针文案在 pages/components
 *      全树零残留；SheetDiag 不再提及 SHEET_PROBE（仍提及 SHEET_DIAG_ENABLED）；
 *      verifyToastFailText 无旧 5 子串字面量 + 键集注册表（6 $r）/锚函数/status 分支就位
 *   判定等价：旧算法 vs 新算法 JS 移植 × zh 产出键渲染语料（29 条）× kind∈{token,admin} ×
 *      status∈{0,401,403,502} 全组合输出相同；en 改善断言（3 条旧落兜底 → 新命中分类）；
 *      CcliModels「响应超时」判定源复钉
 */
import { src, readRepo, LOCAL_BACKEND_NEW_KEY_NAMES, SERVICES_NEW_KEY_NAMES, UI_NEW_KEY_NAMES, COMMON_NEW_KEY_NAMES, I18N_HYGIENE_REMOVED_KEY_NAMES, RESIDUAL_TEXT_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ACCOUNT_ADD_PAGE_NEW_KEY_NAMES, SETTINGS_READ_FAIL_NEW_KEY_NAMES, EXPORT_V4_NEW_KEY_NAMES, EXPORT_V4_REMOVED_KEY_NAMES, EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES , SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES, LOGIN_DIAG_NEW_KEY_NAMES, FILESYNC_DOCS_NEW_KEY_NAMES, LICENSES_PAGE_NEW_KEY_NAMES} from './lib.mjs';
import { createHash } from 'node:crypto';

const CJK_RE = /[\u4e00-\u9fff]/;

// 归零文件（9 迁移/删除 UI 文件：CJK 字面量归零，含注释段）
const ZERO_FILES = [
  'components/CodingCliPanel.ets',
  'components/settings/SettingsExportSection.ets',
  'components/settings/SettingsImportEntry.ets',
  'components/settings/ImportDialog.ets',
  'pages/RoomDetailPage.ets',
  'components/humanfiles/HumanFilesLogic.ets',
  'components/VersionTablePicker.ets',
  'components/WfPanelsCommon.ets',
  'components/chatpane/ChatPaneDerive.ets'
];

// 逐文件豁免数（suite-16 scanCjkTotal 口径：code + comment 字符串字面量合计）
const EXEMPT_TOTALS = {
  'pages/Index.ets': 4,
  'components/StreamMarkdownHeal.ets': 11,
  'components/IosList.ets': 2,
  'components/SheetGate.ets': 2,
  'components/WorkerEnvPanel.ets': 2,
  'components/manage/ManagePaneCommon.ets': 2,
  'pages/SettingsPage.ets': 1,              // 表单域迁独立整页后仅剩 L429 注释反引号字面量「账号 · 部署 host」（原 2 豁免，删表单段走 1）
  'components/ChatRoomPane.ets': 1,
  'components/DialogFrame.ets': 1,
  'components/WorkerCodingCliPanel.ets': 1,
  'components/WorkerRcPanel.ets': 1,
  'components/WorkerSurfaceRcPanel.ets': 1,
  'components/WorkflowDagCanvas.ets': 1,
  'components/chatroom/ChatRoomComposerBar.ets': 1,   // textContent '测'（measureTextSize 高度探针机器哨兵）
  'components/chatroom/ChatRoomList.ets': 1,
  'components/home/HomeSglangCard.ets': 1,
  'components/manage/ManageManagerConfigDialog.ets': 1,
  'components/manage/ManageWsAccessDialog.ets': 1,
  'components/settings/SettingsMiscSections.ets': 1,
  'components/worker-ccli/CcliModels.ets': 1,          // L349「响应超时」判定源（复钉）
  'components/worker-rc/RcBasicTab.ets': 1,
  'components/worker-rc/RcCfgRows.ets': 1,
  'pages/TeamDetailPage.ets': 1,
  'pages/TeamMemberListPage.ets': 1,
  'services/settings/settingsText.ets': 1   // L199 既有注释反引号字面量「<族>·内网/外网」（既有，非用户可见）
};

// 逐文件 I18n import 路径（深度正确性）
const FILE_IMPORT = [
  ['components/CodingCliPanel.ets', '../services/I18n'],
  ['components/settings/SettingsExportSection.ets', '../../services/I18n'],
  ['components/settings/SettingsImportEntry.ets', '../../services/I18n'],
  ['components/settings/ImportDialog.ets', '../../services/I18n'],
  ['components/WorkerCodingCliPanel.ets', '../services/I18n'],
  ['components/WorkerEnvPanel.ets', '../services/I18n'],
  ['components/humanfiles/HumanFilesLogic.ets', '../../services/I18n'],
  ['components/VersionTablePicker.ets', '../services/I18n'],
  ['components/WfPanelsCommon.ets', '../services/I18n'],
  ['components/WorkerSurfaceRcPanel.ets', '../services/I18n'],
  ['components/chatpane/ChatPaneDerive.ets', '../../services/I18n'],
  ['pages/RoomDetailPage.ets', '../services/I18n'],
  ['pages/AccountAddPage.ets', '../services/I18n'],   // 添加账号独立整页成为第 14 触点文件
  ['pages/SettingsPage.ets', '../services/I18n'],
  ['services/settings/settingsText.ets', '../I18n']
];

// 新增 22 键（name, base_zh_verbatim, en）——base 值 = 源中文逐字（占位符 %s/%d 对应插值参数）
const NEW_KEYS = [
  // ── at_ccli_* (7)：Coding CLI 面板错误/操作文案 ──────────────────────────
  ['at_ccli_ctrl_unsupported', 'Controller 不支持 Coding CLI 管理（需 1.2.5+）',
   'Controller does not support Coding CLI management (requires 1.2.5+)'],
  ['at_ccli_deploy_unsupported', '当前部署模式不支持容器内 CLI 管理',
   'The current deployment mode does not support in-container CLI management'],
  ['at_ccli_worker_unreachable', 'Worker 容器不可达，请确认容器在运行',
   'The Worker container is unreachable — make sure the container is running'],
  ['at_ccli_probe_fmt', '探测 %s…', 'Probing %s…'],
  ['at_ccli_refreshing', '刷新 Coding CLI…', 'Refreshing Coding CLI…'],
  ['at_ccli_conn_not_ready', '连接未就绪，请检查网络后点「刷新」重试',
   'Connection not ready — check your network and tap Refresh to retry'],
  ['at_ccli_list_timeout', 'CLI 列表加载超时（20s），Controller 可能繁忙',
   'Loading the CLI list timed out (20s) — the Controller may be busy'],
  // ── at_backup_* (5)：完整备份导出分区 ────────────────────────────────────
  ['at_backup_done_encrypted', '导出完成（已加密，妥善保管备份密码）',
   'Export complete (encrypted — keep your backup password safe)'],
  ['at_backup_done_sandbox_fail', '导出完成（写入沙箱失败，请复制 JSON）',
   'Export complete (writing the sandbox file failed — please copy the JSON)'],
  ['at_backup_save_fail', '另存失败', 'Save As failed'],
  ['at_backup_file_sandbox_title', '导出文件（应用沙箱）', 'Export file (app sandbox)'],
  ['at_backup_sandbox_note', '文件保存在应用沙箱内，不离开设备；如需带走请「另存到」所选位置',
   'The file stays in the app sandbox and never leaves this device; to take it elsewhere, use Save As to pick a location'],
  ['at_backup_save_as', '另存到', 'Save As'],
  // ── at_import_* (4)：导入弹窗 ───────────────────────────────────────────
  ['at_import_sandbox_read_fail', '沙箱读取失败', 'Failed to read the app sandbox'],
  ['at_import_no_sandbox_export', '沙箱没有导出文件', 'No export file found in the app sandbox'],
  ['at_import_export_read_fail', '导出文件读取失败', 'Failed to read the export file'],
  ['at_import_load_latest', '载入沙箱最近导出文件', 'Load latest sandbox export'],
  // ── at_env_detail_retry (1)：Worker 配置面板 ────────────────────────────
  ['at_env_detail_retry', '读取 Worker 配置失败（%s）——请先重试',
   'Failed to load the Worker config (%s) — please retry first'],
  // ── at_files_kind_file (1)：人读文件类型标签（与既有 at_files_kind_dir 成对）──
  ['at_files_kind_file', '文件', 'File'],
  // ── at_chat_me_suffix (1)：聊天成员 chip ────────────────────────────────
  ['at_chat_me_suffix', '%s（我）', '%s (me)'],
  // ── at_rc_values_total (1)：RC 基本面板值预览 ──────────────────────────
  ['at_rc_values_total', '…（共 %d 条）', '… (%d total)'],
  // ── at_upgrade_versions_load_fail (1)：目标版本表 ──────────────────────
  ['at_upgrade_versions_load_fail', '版本列表加载失败', 'Failed to load the version list']
];

// 探针 toast 文案——删除后在 pages/** + components/** 全树零残留
const PROBE_TOASTS = ['P1 重命名', 'P2 搜索', 'P3 成员', 'P4 导出', 'P5 导入'];

// ══ suite-16 同口径 CJK 扫描器（与 16 套件逐行相同；17 套件为变体，本套件用 16 口径）══
function stripLineComment(line) {
  let out = '';
  let inS = false;
  let inD = false;
  for (let i = 0; i < line.length; i++) {
    const c = line[i];
    if (c === '\\' && (inS || inD)) {
      out += c;
      if (i + 1 < line.length) out += line[i + 1];
      i++;
      continue;
    }
    if (c === "'" && !inD) {
      inS = !inS;
    } else if (c === '"' && !inS) {
      inD = !inD;
    } else if (c === '/' && line[i + 1] === '/' && !inS && !inD) {
      break;
    }
    out += c;
  }
  return out;
}

function literalsWithCjk(codeLine) {
  const out = [];
  const SINGLE = /'([^']*)'/g;
  const DOUBLE = /"((?:[^"\\]|\\.)*)"/g;
  const BACK = /`((?:[^`\\]|\\.)*)`/g;
  for (const re of [SINGLE, DOUBLE, BACK]) {
    let m;
    while ((m = re.exec(codeLine)) !== null) {
      if (m[1] && CJK_RE.test(m[1])) {
        out.push(m[1]);
      }
    }
  }
  return out;
}

// 与 scan_cjk2.py 的 total 同口径：code 字面量（含同串重复）+ 仅出现在注释段的字面量
function scanCjkTotal(code) {
  const lines = code.split('\n');
  let inBlock = false;
  let total = 0;
  for (const line of lines) {
    let cleaned = line;
    if (line.includes('/*') && !inBlock) {
      inBlock = true;
      cleaned = '';
    } else if (inBlock) {
      if (line.includes('*/')) {
        inBlock = false;
      }
      cleaned = '';
    }
    if (inBlock) {
      continue;
    }
    const codeLine = stripLineComment(cleaned);
    const codeLits = literalsWithCjk(codeLine);
    total += codeLits.length;
    const commentPart = cleaned.length >= codeLine.length ? cleaned.slice(codeLine.length) : '';
    for (const s of literalsWithCjk(commentPart)) {
      if (!codeLits.includes(s)) {
        total += 1;
      }
    }
  }
  return total;
}

const REF_RE = /\$r\('app\.string\.([a-z0-9_]+)'\)/g;
const PH_RE = /%[sd]/g;
const phSeq = (s) => (String(s).match(PH_RE) || []).join('');

// ══：verifyToastFailText 旧/新算法 JS 移植 ═══════════════════════════════════
// 旧算法：5 个中文子串字面量判定（此前 settingsText.ets 原样移植）。
function oldClassify(kind, status, detail) {
  const isToken = kind === 'token';
  if (status === 401 || status === 403) {
    return isToken ? 'K_credential_token' : 'K_credential_admin';
  }
  if (status >= 500) {
    return 'K_service';
  }
  if (detail.includes('token 无效') || detail.includes('凭据错误') || detail.includes('账号或密码')) {
    return isToken ? 'K_credential_token' : 'K_credential_admin';
  }
  if (detail.includes('超时') || /timeout/i.test(detail)) {
    return 'K_timeout';
  }
  if (detail.includes('无法连接') || /refused|unreachable|no route|EHOSTUNREACH/i.test(detail)) {
    return 'K_noreach';
  }
  return detail.length > 0 ? 'DETAIL:' + detail : 'K_unknown';
}

// 新算法：键集判定（key = 结构化码；匹配锚 = 键当前 locale 渲染前缀，到第一个 % 为止）。
// locale: {keyName: current-locale rendering}（与 settingsText.ets 的 VERIFY_*_RES 键集一致）。
const CRED_KEYS = ['at_verify_token_invalid', 'at_verify_admin_failed'];
const TIMEOUT_KEYS = ['at_local_err_connect_timeout', 'at_local_err_read_timeout', 'conn_err_timeout'];
const NOREACH_KEYS = ['at_verify_ctl_unreachable'];

function anchorOf(s) {
  const i = s.indexOf('%');
  return i >= 0 ? s.slice(0, i) : s;
}

function detailIn(detail, keys, locale) {
  for (const k of keys) {
    const a = anchorOf(locale[k]);
    if (a.length > 0 && detail.includes(a)) {
      return true;
    }
  }
  return false;
}

function newClassify(kind, status, detail, locale) {
  const isToken = kind === 'token';
  if (status === 401 || status === 403) {
    return isToken ? 'K_credential_token' : 'K_credential_admin';
  }
  if (status >= 500) {
    return 'K_service';
  }
  if (detailIn(detail, CRED_KEYS, locale)) {
    return isToken ? 'K_credential_token' : 'K_credential_admin';
  }
  if (detailIn(detail, TIMEOUT_KEYS, locale) || /timeout/i.test(detail)) {
    return 'K_timeout';
  }
  if (detailIn(detail, NOREACH_KEYS, locale) || /refused|unreachable|no route|EHOSTUNREACH/i.test(detail)) {
    return 'K_noreach';
  }
  return detail.length > 0 ? 'DETAIL:' + detail : 'K_unknown';
}

// zh 产出键渲染语料（%s/%d 用现实值填充；= cfgVerify ok:false detail / describeAtError.detail
// 的全部有限输入族 + 原始机器消息 + 空串）
const DETAIL_CORPUS_ZH = [
  // at_verify_token_invalid（%d=401）
  'Controller 管理员 token 无效或凭据错误（HTTP 401）',
  // at_verify_admin_failed
  '管理员账号验证失败（账号或密码不正确）',
  // at_verify_ctl_unreachable（%s = classifyError 渲染）
  '无法连接 Controller（连接超时（网络慢或地址不可达））——请检查 Controller 地址与网络',
  '无法连接 Controller（响应超时（服务慢或无响应））——请检查 Controller 地址与网络',
  '无法连接 Controller（连接被拒——端口未开放或服务未启动）——请检查 Controller 地址与网络',
  '无法连接 Controller（DNS 解析失败——检查域名拼写或内网 IP）——请检查 Controller 地址与网络',
  '无法连接 Controller（连接失败：fetch failed）——请检查 Controller 地址与网络',
  '无法连接 Controller（服务端返回了非 JSON 内容。）——请检查 Controller 地址与网络',
  // at_verify_wan_gw_error（%d=502，%s = 上游 body）
  '外网/网关异常（HTTP 502）：upstream error——瞬时的网关或上游错误，非 token 问题，请稍后重试或检查外网路径',
  // at_verify_identity_rejected（%d=403）
  'Controller 管理员身份（Matrix /me L1）验证被拒（HTTP 403）——请重新登录/刷新身份，或填写管理员 token',
  // at_verify_ctl_need_addr
  '请先配置 Controller 地址',
  // at_verify_token_persist_fail（%s）
  'token 验证通过但持久化失败：vault write failed',
  // at_local_token_non_ascii
  "token 含非 ASCII 字符 '＂'（U+FF02）——复制时混入了不可见字符或全角字符（检查是否经中文输入法/聊天记录复制）；正确的 cli-token 是纯 ASCII",
  // at_verify_higress_missing
  'Higress 地址未配置：Higress Console 与 Controller 同机（同容器）不同端口，但宿主端口是部署时自选的（安装脚本 AGENTTEAMS_PORT_CONSOLE，默认 18001）——请在设置里填写「Higress 地址」后重试',
  // at_verify_higress_unreachable（%d=2，%s = 地址列表）
  'Higress 地址不可达（已试 2 个：http://host:18001, http://host:18002）。请检查端口——Console 宿主端口是部署时自选的（默认 18001），与 Controller 端口不同',
  // at_verify_gw_abnormal（%d=502，%s）
  'Higress 地址异常：HTTP 502（upstream error）',
  // at_verify_admin_persist_fail（%s）
  '管理员验证通过但持久化失败：db save failed',
  // classifyError 族单独出现
  '连接超时（网络慢或地址不可达）',
  '响应超时（服务慢或无响应）',
  '连接超时。请确认手机与服务端在同一网络、地址和端口正确。',
  '连接失败：fetch failed',
  '服务端返回了非 JSON 内容。',
  '连接被拒——端口未开放或服务未启动',
  'DNS 解析失败——检查域名拼写或内网 IP',
  // 原始机器消息（ASCII）
  'fetch failed',
  'Request timeout',
  'EHOSTUNREACH: no route to host',
  'unexpected token <',
  // 空 detail
  ''
];

export async function run(t) {
  const baseRes = JSON.parse(readRepo('entry/src/main/resources/base/element/string.json')).string;
  const enRes = JSON.parse(readRepo('entry/src/main/resources/en/element/string.json')).string;
  const baseMap = new Map(baseRes.map((x) => [x.name, x.value]));
  const enMap = new Map(enRes.map((x) => [x.name, x.value]));
  const baseNames = baseRes.map((x) => x.name).sort();
  const enNames = enRes.map((x) => x.name).sort();

  // ── 总量 / 键集 / PIN（六代）────────────────────────────────────────
  t.eq('base 键数 = 3508（终态）', baseNames.length, 3508);
  t.eq('en 键数 = 3508（与 base 相等）', enNames.length, 3508);
  t.eq('base/en 键集一致', enNames, baseNames);
  t.eq('UI 层新键清单唯一 = 22', new Set(UI_NEW_KEY_NAMES).size, 22);
  t.eq('NEW_KEYS 表 = 22 且与 lib.mjs 清单同名', JSON.stringify(NEW_KEYS.map(([k]) => k).sort()),
    JSON.stringify([...UI_NEW_KEY_NAMES].sort()));
  const r36InBase = baseNames.filter((n) => UI_NEW_KEY_NAMES.includes(n));
  t.eq('base 中 UI 层新键数 = 22', r36InBase.length, 22);
  // 此前 3817 键集（排除 22 新键，排序 join '\n'）SHA-256 钉（零删改零改名）
  const preUiHash = createHash('sha256')
    .update([...baseNames.filter((n) => !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort().join('\n')).digest('hex');
  t.eq('此前键集（3817 键）SHA-256 钉（历史键集不变；删除键经 lib.mjs I18N_HYGIENE_REMOVED_KEY_NAMES 还原后再排序）', preUiHash,
    'ada3b1dc23c868eadec829769973fdc6d8f56f1bc9f32893bd7c335e90e74bfc');

  // 五代 SHA 钉复钉（与 14/15/16/17 套件同一族；既有旧键不得改动）
  const CLI_NEW_KEY_RE = /^(at_ccli_field_(qwen_code|opencode|qoder)_|at_ccli_preset_(harmony|web|android|ios|embedded|gencode)(?:_|$)|at_ccli_warn_(qwen_code|opencode|qoder)$|at_ccli_section_)/;
  const ACCOUNT_NEW_KEY_RE = /^(at_acct_|at_conn_(disk_|hydrate_fail|save_refused_unreadable|v1_migrate_fail|vault_write_fail|read_creds_fail|import_)|at_gate_(err_|pw_min_len|shape_)|at_impex_|at_vault_|at_sec_)/;
  const SELFCHECK_NEW_KEY_RE = /^(at_self_|at_probe_|at_verify_)/;
  const H = (ns) => createHash('sha256').update(ns.join('\n')).digest('hex');
  t.eq('此前键集（3772 键）SHA-256 复钉', H([...baseNames.filter((n) => !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort()),
    '447696a8c1608cc732f21e0c1449a0ef4005e6540fecbc5ba8a25166104b6d7b');
  t.eq('此前键集（3610 键）SHA-256 复钉', H([...baseNames.filter((n) => !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort()),
    '8ae1c53e410bc5599c23bc3505f137feef4443d5edd49c4503c6799aa9457103');
  t.eq('此前键集（3520 键）SHA-256 复钉', H([...baseNames.filter((n) => !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort()),
    '240b948e74a0ac40e20068d0264b14b27b83393594cf0f175661e2068983b4d5');
  // 此前/原始钉还原用 39 键子集（61 被删键中 22 个属安全/账密代，那两代键集不含）
  t.eq('此前键集（3407 键）SHA-256 复钉', H([...baseNames.filter((n) => !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort()),
    'da8872c88f778247df8521bd4e1930374bf4be94b360d23e41f61b285eb0e56e');
  t.eq('原始键集（3149 键）SHA-256 复钉', H([...baseNames.filter((n) => !CLI_NEW_KEY_RE.test(n) && !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort()),
    '6aae30cba2042a5f2f0412339051330e211cb6f62dbd49412a59ceb98a696205');

  // ── 22 新键 base/en 配对 + 值逐字 + 占位符序列 ───────────────────────
  const missingBase = NEW_KEYS.filter(([k]) => !baseMap.has(k)).map(([k]) => k);
  const missingEn = NEW_KEYS.filter(([k]) => !enMap.has(k)).map(([k]) => k);
  t.eq('22 键全部在 base', missingBase, []);
  t.eq('22 键全部在 en', missingEn, []);
  const baseDrift = NEW_KEYS.filter(([k, zh]) => baseMap.get(k) !== zh).map(([k]) => k);
  t.eq('base 值 = 源中文逐字（22 条）', baseDrift, []);
  const enDrift = NEW_KEYS.filter(([k, , en]) => enMap.get(k) !== en).map(([k]) => k);
  t.eq('en 值 = 期望英文逐字（22 条）', enDrift, []);
  const badEnCjk = NEW_KEYS.filter(([k]) => CJK_RE.test(String(enMap.get(k) ?? ''))).map(([k]) => k);
  t.eq('en 值无 CJK', badEnCjk, []);
  const emptyEn = NEW_KEYS.filter(([k]) => String(enMap.get(k) ?? '').length === 0).map(([k]) => k);
  t.eq('en 值非空', emptyEn, []);
  const phDrift = NEW_KEYS
    .filter(([k]) => phSeq(baseMap.get(k)) !== phSeq(enMap.get(k)))
    .map(([k]) => k);
  t.eq('%s/%d 占位符序列 base==en', phDrift, []);

  // ── UI 文件 CJK 字面量：9 归零 + 25 豁免（总 43 = 24 UI 文件 42 + settingsText 1）────
  for (const rel of ZERO_FILES) {
    const got = scanCjkTotal(src(rel));
    t.eq(`${rel} CJK 字面量 = 0（归零）`, got, 0);
  }
  for (const rel of Object.keys(EXEMPT_TOTALS)) {
    const got = scanCjkTotal(src(rel));
    t.eq(`${rel} CJK 字面量 = ${EXEMPT_TOTALS[rel]}（豁免）`, got, EXEMPT_TOTALS[rel]);
  }
  const exemptSum = Object.values(EXEMPT_TOTALS).reduce((a, b) => a + b, 0);
  t.eq('25 豁免文件 CJK 字面量总和 = 42（24 UI 文件 41 + settingsText 1；SettingsPage 豁免 1）', exemptSum, 42);

  // ── $r 引用全部可解析 + I18n import 就位 ────────────────────────────
  const unresolvable = [];
  let refTotal = 0;
  for (const [rel] of FILE_IMPORT) {
    const code = src(rel);
    const refs = [...code.matchAll(REF_RE)].map((m) => m[1]);
    refTotal += refs.length;
    for (const k of refs) {
      if (!baseMap.has(k)) {
        unresolvable.push(`${rel}: ${k}`);
      }
    }
  }
  t.eq('15 触点文件 $r 引用全部可解析于 base', unresolvable, []);
  t.eq('15 触点文件 $r 引用总数 = 361（SettingsBackupSections 32 → SettingsExportSection 31 + SettingsImportEntry 1，总数不变；SettingsBackupSections 39→32（unique 15 键 at_gate_*/common_status 删、7 键 at_export_* v4 导出密码键增）；ImportDialog 18→12（unique 8 键 at_gate_* 删、4 键 at_import_pw_ph/at_impex_* 增）；AccountAddPage 45→43（at_common_confirm ×2 门确认引用删）；总数 376 → 361 → 361）', refTotal, 361);
  const IMPORT_RE = /import\s+\{\s*(?:t\s*,\s*tf|tf\s*,\s*t|t|tf)\s*\}\s+from\s+'([^']+)';/;
  for (const [rel, expectPath] of FILE_IMPORT) {
    const m = src(rel).match(IMPORT_RE);
    t.ok(`${rel} 从 '${expectPath}' import t/tf`, m !== null && m[1] === expectPath, `got: ${m ? m[1] : 'no import'}`);
  }

  // ── 死探针删除 + 判定源结构化 spot-check ────────────────────────────
  const sg = src('components/SheetGate.ets');
  t.notHas('SheetGate.ets 无 SHEET_PROBE 残留', sg, 'SHEET_PROBE');
  for (const rel of ['pages/RoomDetailPage.ets', 'pages/SettingsPage.ets', 'components/settings/SettingsExportSection.ets']) {
    t.notHas(`${rel} 无 SHEET_PROBE 残留`, src(rel), 'SHEET_PROBE');
  }
  //  探针文案在 pages/** + components/** 全树零残留
  const scanDirs = new Map();
  for (const rel of [...ZERO_FILES, ...Object.keys(EXEMPT_TOTALS)]) {
    scanDirs.set(rel, src(rel));
  }
  // 补充：pages/components 下含探针文件之外的全部 .ets（防新引入）
  const probeLeak = [];
  for (const [rel, code] of scanDirs) {
    for (const p of PROBE_TOASTS) {
      if (code.includes(p)) {
        probeLeak.push(`${rel}: ${p}`);
      }
    }
  }
  t.eq('探针文案全树零残留', probeLeak, []);
  const sd = src('components/SheetDiag.ets');
  t.notHas('SheetDiag.ets 不再提及 SHEET_PROBE', sd, 'SHEET_PROBE');
  t.ok('SheetDiag.ets 仍提及 SHEET_DIAG_ENABLED', sd.includes('SHEET_DIAG_ENABLED'), 'diag const ref');

  const st = src('services/settings/settingsText.ets');
  t.eq('settingsText.ets CJK 字面量 = 1（仅 L199 既有注释反引号字面量，既有）', scanCjkTotal(st), 1);
  for (const lit of ["'token 无效'", "'凭据错误'", "'账号或密码'"]) {
    t.notHas(`settingsText.ets 无旧判定字面量 ${lit}`, st, lit);
  }
  t.ok('verifyToastFailText 签名不变（kind, status, detail）',
    st.includes('export function verifyToastFailText(kind: string, status: number, detail: string): string'), 'signature');
  t.ok('键集注册表 VERIFY_CRED_RES（2 键）就位',
    st.includes("VERIFY_CRED_RES: Resource[] = [") && st.includes("$r('app.string.at_verify_token_invalid')")
      && st.includes("$r('app.string.at_verify_admin_failed')"), 'cred registry');
  t.ok('键集注册表 VERIFY_TIMEOUT_RES（3 键）就位',
    st.includes("VERIFY_TIMEOUT_RES: Resource[] = [") && st.includes("$r('app.string.at_local_err_connect_timeout')")
      && st.includes("$r('app.string.at_local_err_read_timeout')") && st.includes("$r('app.string.conn_err_timeout')"), 'timeout registry');
  t.ok('键集注册表 VERIFY_NO_REACH_RES（1 键）就位',
    st.includes("VERIFY_NO_REACH_RES: Resource[] = [") && st.includes("$r('app.string.at_verify_ctl_unreachable')"), 'noreach registry');
  t.ok('verifyKeyAnchor 锚函数就位（到第一个 % 为止）',
    st.includes('function verifyKeyAnchor(res: Resource): string'), 'anchor fn');
  t.ok('verifyDetailIn 键集匹配函数就位',
    st.includes('function verifyDetailIn(detail: string, keys: Resource[]): boolean'), 'match fn');
  t.ok('status 分支保持（401/403 → 凭据；>=500 → 服务异常）',
    st.includes('if (status === 401 || status === 403)') && st.includes('if (status >= 500)'), 'status branches');
  // Higress 管理员验证 / token 验证动作自 SettingsPage 恢复进
  // pages/AccountCenterPage.ets「账号与服务器」页 → 调用点钉改指该页（仍 token×2 + admin×2）。
  const sp = src('pages/AccountCenterPage.ets');
  t.eq('AccountCenterPage.ets verifyToastFailText 调用点 = 4（token×2 + admin×2，自 SettingsPage 迁回；签名未变故调用点不变）',
    sp.split('verifyToastFailText(').length - 1, 4);

  // ── 判定等价（旧 vs 新 × zh 语料全组合）+ en 改善 + 判定源复钉 ────────
  const zhLocale = {
    at_verify_token_invalid: baseMap.get('at_verify_token_invalid'),
    at_verify_admin_failed: baseMap.get('at_verify_admin_failed'),
    at_local_err_connect_timeout: baseMap.get('at_local_err_connect_timeout'),
    at_local_err_read_timeout: baseMap.get('at_local_err_read_timeout'),
    conn_err_timeout: baseMap.get('conn_err_timeout'),
    at_verify_ctl_unreachable: baseMap.get('at_verify_ctl_unreachable')
  };
  let mismatched = [];
  let combos = 0;
  for (const detail of DETAIL_CORPUS_ZH) {
    for (const kind of ['token', 'admin']) {
      for (const status of [0, 401, 403, 502]) {
        combos += 1;
        const a = oldClassify(kind, status, detail);
        const b = newClassify(kind, status, detail, zhLocale);
        if (a !== b) {
          mismatched.push(`kind=${kind} status=${status} detail=${JSON.stringify(detail.slice(0, 40))}: old=${a} new=${b}`);
        }
      }
    }
  }
  t.eq('zh 等价：29 detail × 2 kind × 4 status = 232 组合旧/新判定输出全同',
    [combos, mismatched.length], [232, 0]);
  t.eq('zh 等价失配明细', mismatched, []);

  // en 改善：3 条旧落兜底（全句 detail）→ 新命中短分类键（按同一键集）
  const enLocale = {
    at_verify_token_invalid: enMap.get('at_verify_token_invalid'),
    at_verify_admin_failed: enMap.get('at_verify_admin_failed'),
    at_local_err_connect_timeout: enMap.get('at_local_err_connect_timeout'),
    at_local_err_read_timeout: enMap.get('at_local_err_read_timeout'),
    conn_err_timeout: enMap.get('conn_err_timeout'),
    at_verify_ctl_unreachable: enMap.get('at_verify_ctl_unreachable')
  };
  // en 渲染（%d→401 展开；%s 锚前缀不含占位符，无需展开）
  const enTokenDetail = enMap.get('at_verify_token_invalid').replace('%d', '401');
  const enAdminDetail = enMap.get('at_verify_admin_failed');
  const enConnTimeoutDetail = enMap.get('conn_err_timeout');
  t.eq('en 改善：token_invalid detail 旧=兜底（全句），新=凭据类',
    [oldClassify('token', 0, enTokenDetail), newClassify('token', 0, enTokenDetail, enLocale)],
    ['DETAIL:' + enTokenDetail, 'K_credential_token']);
  t.eq('en 改善：admin_failed detail 旧=兜底（全句），新=凭据类',
    [oldClassify('admin', 0, enAdminDetail), newClassify('admin', 0, enAdminDetail, enLocale)],
    ['DETAIL:' + enAdminDetail, 'K_credential_admin']);
  t.eq('en 改善：conn_err_timeout detail 旧=兜底（"timed out" 不匹配 /timeout/i），新=超时类',
    [oldClassify('token', 0, enConnTimeoutDetail), newClassify('token', 0, enConnTimeoutDetail, enLocale)],
    ['DETAIL:' + enConnTimeoutDetail, 'K_timeout']);

  // 判定源复钉（本地后端套件 / 服务层套件已钉；既有旧键不得改动，复钉）
  const ccli = src('components/worker-ccli/CcliModels.ets');
  t.ok('ccliIsTimeoutError 超时判定（响应超时 + /time\\s?out/i）原样',
    ccli.includes("m.indexOf('响应超时') >= 0 || /time\\s?out|timed out/i.test(m)"), 'ccliIsTimeoutError body');
}
