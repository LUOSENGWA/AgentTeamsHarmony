/*
 * 本地后端（services/local/ 族）服务层硬编码中文 i18n 化不变量
 * （仓内持久不变量；不绑定提交号 / git diff；可长期复跑）。
 *
 * 范围：19 服务文件（基线审计的用户可见 CJK 字面量，重复文案跨调用点合并为单键）
 *      services/local/AtLocalMatrix.ets   （传输层 classifyError / Matrix 上传/搜索/messages/媒体下载）
 *      + services/local/AtLocalCore.ets   （ctlJson / 请求失败 / 未命名任务）
 *      + services/local/SyncEngine.ets   （同步状态文案 / 邀请模板 / STATUS_LABEL const→函数）
 *      + services/local/AtLocalTeamFiles.ets（团队共享文件 Docker 通道 / L2_403 const→函数）
 *      + services/local/AtLocalAttention.ets（attention 拉取 / 人类答回）
 *      + services/local/AtLocalOps.ets   （sglang dial / 控制台日志拉取）
 *      + services/local/AtLocalTeams.ets （团队结构 / 503 账号切换文案）
 *      + services/local/AtLocalLive.ets  （房间列表 / 宿主审批桥状态）
 *      + services/local/AtLocalGateway.ets（AI 路由/提供商 name 必填）
 *      + services/local/AtLocalDispatch.ets（诚实 501 未移植端点）
 *      + services/local/config/cfgHandlers.ets（配置读/存/登录/gap 提示）
 *      + services/local/config/cfgAddress.ets（地址槽 / CONFIG_PATH_LABEL const→函数）
 *      + services/local/config/cfgTypes.ets（configPathLabel() 所在）
 *      + services/local/teams/teamsParse.ets（空房间判定源生产者+消费者同源迁移）
 *      + services/local/teams/teamsScan.ets （团队扫描长报告/附件）
 *      + services/local/kb/kbCtl.ets       （远端团队知识库 HTTP 通道）
 *      + services/local/kb/kbHandlers.ets  （kb 端点参数校验）
 *      + services/local/kb/kbCompute.ets   （容器/worker 列表取数）
 *      + services/local/kb/kbWsf.ets       （工作区定位）
 *      → base/en string.json 各 +162 键。
 *
 * 取值方案（Variant S）：服务层错误点 t($r('app.string.<key>')) /
 *        tf($r(...), args)（services/I18n.ets，initI18n 后生效）。
 *        请求期模块级 const（L2_403_DETAIL / STATUS_LABEL / CONFIG_PATH_LABEL）改为
 *        惰性函数（l2403Detail() / statusLabel() / configPathLabel()）避开 initI18n 前窗口。
 *
 * 键命名：at_local_* / at_cfg_* / at_sync_* / at_team_* / at_teams_* / at_att_* /
 *         at_ops_* / at_live_* / at_gw_* / at_disp_* / at_kb_* / at_kbwsf_*（162 键显式清单，
 *         不用前缀正则——at_team_ 与 at_ops_ 前缀下有此前的旧键）。
 * 豁免（机器值/内部日志/注释，逐文件钉住）：SyncEngine 2（机器命令值「拒绝」+ hilog）；
 *      cfgHandlers 1（注释）；AtLocalOps 4（注释 + 3 行 console 内部日志；
 *      worker_status 链已移除后 6→4）；
 *      AtLocalTeams 1（注释）；teamsScan 1（注释）；kbCtl 1（注释）；kbCompute 1（注释）；
 *      其余 12 文件 0。
 *
 * 判定源决策（钉住）：
 *   1. teamsParse「（空房间）」生产者（L235）+ 消费者比较（L271/272）同源迁移到
 *      t($r('app.string.at_teams_empty_room'))——同进程 locale 固定 → 逐字等价；
 *   2. settingsText.verifyToastFailText 的中文子串判定当前保持不动——遗留项
 *      结构化替换（键集注册表 + 渲染前缀锚；zh 逐字等价见 18-ui-i18n.mjs）；
 *   3. CcliModels.ccliIsTimeoutError 的 '响应超时' + /time\s?out/i 判定保持不动（CLI 路径错误）；
 *   4. SettingsExportSection L396 展示 cfg.healthPath（端点值 = configPathLabel()；
 *      自 SettingsBackupSections 迁出，原 L433）——UI 不直接匹配字面量，故 cfgAddress/cfgTypes
 *      迁移后 UI 无需改动。
 *
 * 断言：
 *   总量/键集/PIN：base/en 键集一致；
 *      本地后端新键 = 显式 162 名清单；此前 3610 键集（排序键 join '\n'）SHA-256 = 8ae1c53e…
 *   162 新键 base/en 配对 + base 值 = 源中文逐字（162 条内嵌）+ en 无 CJK +
 *      %s/%d 占位符序列一致
 *   19 文件 CJK 字符串字面量（scan_cjk2.py 同口径移植）= 逐文件豁免数
 *   19 文件全部 $r('app.string.*') 引用（235 处）可解析于 base string.json +
 *      I18n import 就位且深度正确（local/ 一层 '../I18n'；config/kb/teams 二层 '../../I18n'）
 *   判定源 spot-check：teamsParse 生产者+消费者同源；SyncEngine 机器值「拒绝」原样；
 *      settingsText 判定 = 键集注册表（结构化替换，旧 5 中文字面量已移除）；
 *      CcliModels 超时判定仍在
 *   结构决策 spot-check：L2_403_DETAIL/STATUS_LABEL/CONFIG_PATH_LABEL 常量已移除、
 *      惰性函数就位；AtLocalOps console 行仍含 [AtLocalOps]；AtLocalMatrix 媒体详情三段拼接
 */
import { src, readRepo, SERVICES_NEW_KEY_NAMES, UI_NEW_KEY_NAMES, COMMON_NEW_KEY_NAMES, I18N_HYGIENE_REMOVED_KEY_NAMES, RESIDUAL_TEXT_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ACCOUNT_ADD_PAGE_NEW_KEY_NAMES, SETTINGS_READ_FAIL_NEW_KEY_NAMES, EXPORT_V4_NEW_KEY_NAMES, EXPORT_V4_REMOVED_KEY_NAMES, SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES, LOGIN_DIAG_NEW_KEY_NAMES, FILESYNC_DOCS_NEW_KEY_NAMES, LICENSES_PAGE_NEW_KEY_NAMES} from './lib.mjs';
import { createHash } from 'node:crypto';

const CJK_RE = /[\u4e00-\u9fff]/;

const MIGRATED_FILES = [
  'services/local/AtLocalMatrix.ets',
  'services/local/AtLocalCore.ets',
  'services/local/SyncEngine.ets',
  'services/local/AtLocalTeamFiles.ets',
  'services/local/AtLocalAttention.ets',
  'services/local/AtLocalOps.ets',
  'services/local/AtLocalTeams.ets',
  'services/local/AtLocalLive.ets',
  'services/local/AtLocalGateway.ets',
  'services/local/AtLocalDispatch.ets',
  'services/local/config/cfgHandlers.ets',
  'services/local/config/cfgAddress.ets',
  'services/local/config/cfgTypes.ets',
  'services/local/teams/teamsParse.ets',
  'services/local/teams/teamsScan.ets',
  'services/local/kb/kbCtl.ets',
  'services/local/kb/kbHandlers.ets',
  'services/local/kb/kbCompute.ets',
  'services/local/kb/kbWsf.ets'
];

// 逐文件豁免数（scan_cjk2.py 口径：code + comment 字符串字面量合计）
const EXEMPT_TOTALS = {
  'services/local/AtLocalMatrix.ets': 0,
  'services/local/AtLocalCore.ets': 0,
  'services/local/SyncEngine.ets': 2,        // L249 机器命令值「拒绝」+ L1187 hilog
  'services/local/AtLocalTeamFiles.ets': 0,
  'services/local/AtLocalAttention.ets': 0,
   'services/local/AtLocalOps.ets': 4,        // 注释 + 3 行 console 内部日志（EOL 后 6→4）
  'services/local/AtLocalTeams.ets': 1,      // 注释
  'services/local/AtLocalLive.ets': 0,
  'services/local/AtLocalGateway.ets': 0,
  'services/local/AtLocalDispatch.ets': 0,
  'services/local/config/cfgHandlers.ets': 1, // 注释
  'services/local/config/cfgAddress.ets': 0,
  'services/local/config/cfgTypes.ets': 0,
  'services/local/teams/teamsParse.ets': 0,
  'services/local/teams/teamsScan.ets': 1,    // 注释
  'services/local/kb/kbCtl.ets': 1,           // 注释
  'services/local/kb/kbHandlers.ets': 0,
  'services/local/kb/kbCompute.ets': 1,       // 注释
  'services/local/kb/kbWsf.ets': 0
};

// 逐文件 I18n import 深度 + 代表性引用键
const FILE_EXPECT = [
  ['services/local/AtLocalMatrix.ets', '../I18n', 'app.string.at_local_err_tls_verify'],
  ['services/local/AtLocalCore.ets', '../I18n', 'app.string.at_local_req_fail'],
  ['services/local/SyncEngine.ets', '../I18n', 'app.string.at_sync_status_todo'],
  ['services/local/AtLocalTeamFiles.ets', '../I18n', 'app.string.at_team_l2_403_detail'],
  ['services/local/AtLocalAttention.ets', '../I18n', 'app.string.at_att_no_creds'],
  ['services/local/AtLocalOps.ets', '../I18n', 'app.string.at_ops_ctl_token_missing'],
  ['services/local/AtLocalTeams.ets', '../I18n', 'app.string.at_team_scan_stale'],
  ['services/local/AtLocalLive.ets', '../I18n', 'app.string.at_live_rooms_fail'],
  ['services/local/AtLocalGateway.ets', '../I18n', 'app.string.at_gw_name_required'],
  ['services/local/AtLocalDispatch.ets', '../I18n', 'app.string.at_disp_events_unported'],
  ['services/local/config/cfgHandlers.ets', '../../I18n', 'app.string.at_cfg_read_busy'],
  ['services/local/config/cfgAddress.ets', '../../I18n', 'app.string.at_cfg_gap_pos_template'],
  ['services/local/config/cfgTypes.ets', '../../I18n', 'app.string.at_cfg_path_label'],
  ['services/local/teams/teamsParse.ets', '../../I18n', 'app.string.at_teams_empty_room'],
  ['services/local/teams/teamsScan.ets', '../../I18n', 'app.string.at_teams_long_report'],
  ['services/local/kb/kbCtl.ets', '../../I18n', 'app.string.at_kb_ctl_auth_required'],
  ['services/local/kb/kbHandlers.ets', '../../I18n', 'app.string.at_kb_invalid_agent'],
  ['services/local/kb/kbCompute.ets', '../../I18n', 'app.string.at_kb_docker_unreachable'],
  ['services/local/kb/kbWsf.ets', '../../I18n', 'app.string.at_kbwsf_container_missing']
];

// 新增 162 键（name, base_zh_verbatim, en）——base 值 = 源中文逐字（占位符 %s/%d 对应插值参数）
const NEW_KEYS = [
  // ── at_local_* (58) ───────────────────────────────────────────────────
  ['at_local_matrix_addr_missing', '未配置 Matrix 地址', 'Matrix address not configured'],
  ['at_local_not_logged_in_settings', '未登录，请先在配置页登录', 'Not logged in — please log in from the Settings page first'],
  ['at_local_not_logged_in', '未登录', 'Not logged in'],
  ['at_local_body_json_required', '请求体需为 JSON', 'Request body must be JSON'],
  ['at_local_body_not_json', '请求体不是合法 JSON', 'Request body is not valid JSON'],
  ['at_local_no_address', '无可用地址', 'No address available'],
  ['at_local_no_addr_any', '未配置任何地址', 'No address configured'],
  ['at_local_transport_fail', '传输层失败', 'Transport layer failure'],
  ['at_local_resp_parse_fail', '响应解析失败', 'Response parsing failed'],
  ['at_local_req_fail', '请求失败：%s', 'Request failed: %s'],
  ['at_local_req_fail_no_addr', '请求失败：无可用地址', 'Request failed: no address available'],
  ['at_local_unnamed_task', '未命名任务', 'Unnamed task'],
  ['at_local_invalid_file_path', '非法文件路径', 'Invalid file path'],
  ['at_local_ctl_addr_missing', '未配置 Controller 地址', 'Controller address not configured'],
  ['at_local_docker_logs_bad_component', '非法组件名', 'Invalid component name'],
  ['at_local_docker_logs_token_needed', '查看日志需要 Controller 管理员 token（配置页填写）', 'Viewing logs requires a Controller admin token (enter it in the Settings page)'],
  ['at_local_docker_logs_fetch_fail', '日志拉取失败：%s', 'Log fetch failed: %s'],
  ['at_local_mx_upload_need_multipart', '需要 multipart 表单（file 字段）', 'A multipart form (file field) is required'],
  ['at_local_mx_upload_no_file', '缺少 file 字段', 'Missing file field'],
  ['at_local_mx_upload_empty', '文件为空', 'File is empty'],
  ['at_local_mx_upload_fail', 'Matrix 上传失败 HTTP %d', 'Matrix upload failed HTTP %d'],
  ['at_local_mx_no_content_uri', 'Matrix 未返回 content_uri', 'Matrix did not return content_uri'],
  ['at_local_dm_bad_mxid', '无法确定 homeserver 域名，请填完整 MXID', 'Cannot determine the homeserver domain — provide a full MXID'],
  ['at_local_dm_user_required', 'user 必填', 'user is required'],
  ['at_local_mx_messages_fail', 'Matrix messages 失败：Matrix GET /messages -> %d: %s', 'Matrix messages failed: Matrix GET /messages -> %d: %s'],
  ['at_local_mx_messages_req_fail', 'messages 请求失败：%s', 'Messages request failed: %s'],
  ['at_local_markread_ids_required', 'room_id 或 room_ids 必填', 'room_id or room_ids is required'],
  ['at_local_search_term_empty', '搜索词不能为空', 'Search term must not be empty'],
  ['at_local_search_term_long', '搜索词过长（上限 200 字符）', 'Search term too long (max 200 characters)'],
  ['at_local_search_limit_range', 'limit 需在 1-50 的整数', 'limit must be an integer between 1 and 50'],
  ['at_local_mx_search_fail', 'Matrix 搜索失败：Matrix POST /search -> %d: %s', 'Matrix search failed: Matrix POST /search -> %d: %s'],
  ['at_local_mx_search_req_fail', '搜索请求失败：%s', 'Search request failed: %s'],
  ['at_local_media_download_fail', '媒体下载失败：%s', 'Media download failed: %s'],
  ['at_local_media_dl_detail_prefix', '媒体下载失败（mxc://%s…）：', 'Media download failed (mxc://%s…):'],
  ['at_local_media_dl_errcode_legend', '——M_NOT_FOUND=媒体不存在或联邦源不可达，M_UNRECOGNIZED=该服务器无此路由', '— M_NOT_FOUND: the media does not exist or the federation source is unreachable; M_UNRECOGNIZED: this server has no such route'],
  ['at_local_media_proxy_http_only', '仅支持 http(s) 直链代抓', 'Only direct http(s) links are supported'],
  ['at_local_media_proxy_fail', '直链代抓失败：%s', 'Direct link fetch failed: %s'],
  ['at_local_notify_unavailable', '宿主收件箱不可用', 'Host inbox unavailable'],
  ['at_local_pinned_note', '｜地址模式=%s：失败不自动切换——请检查该链路或切回自动', '｜Address mode=%s: failures do not switch automatically — check this link or switch back to auto'],
  ['at_local_all_addr_req_fail', '所有地址请求失败：%s', 'All addresses failed: %s'],
  ['at_local_ctl_proxy_path_restricted', 'Controller 代理仅允许 /api/ 与 /healthz 路径', 'The Controller proxy only allows /api/ and /healthz paths'],
  ['at_local_err_connect_timeout', '连接超时（网络慢或地址不可达）', 'Connection timeout (network slow or address unreachable)'],
  ['at_local_err_read_timeout', '响应超时（服务慢或无响应）', 'Response timeout (service slow or no response)'],
  ['at_local_err_dns', 'DNS 解析失败——检查域名拼写或内网 IP', 'DNS resolution failed — check the domain spelling or the LAN IP'],
  ['at_local_err_refused', '连接被拒——端口未开放或服务未启动', 'Connection refused — the port is not open or the service is not running'],
  ['at_local_err_tls_verify', 'TLS 证书校验失败——证书不被信任（自签/过期/链不完整）', 'TLS certificate verification failed — the certificate is not trusted (self-signed/expired/incomplete chain)'],
  ['at_local_err_tls_verify_detail', 'TLS 证书校验失败——证书不被信任（自签/过期/链不完整）｜详情：%s', 'TLS certificate verification failed — the certificate is not trusted (self-signed/expired/incomplete chain) ｜ Details: %s'],
  ['at_local_err_tls_handshake_detail', 'TLS 握手失败（加密协商阶段被中断）——可能：本机代理/中间设备拦截、DNS 解析到非公网地址（fake-ip）、服务器协议不匹配｜详情：%s', 'TLS handshake failed (interrupted during encryption negotiation) — possible causes: local proxy/intermediate device interception, DNS resolving to a non-public address (fake-ip), server protocol mismatch ｜ Details: %s'],
  ['at_local_err_tls_handshake_error_detail', 'TLS 握手失败（加密协商阶段被中断）——可能：本机代理/中间设备拦截、DNS 解析到非公网地址（fake-ip）、服务器协议不匹配｜详情：Error: %s', 'TLS handshake failed (interrupted during encryption negotiation) — possible causes: local proxy/intermediate device interception, DNS resolving to a non-public address (fake-ip), server protocol mismatch ｜ Details: Error: %s'],
  ['at_local_err_cancelled', '请求已取消', 'Request cancelled'],
  ['at_local_err_connect_fail', '连接失败：%s', 'Connection failed: %s'],
  ['at_local_hint_basic_rejected', '｜Basic 凭据被网关拒绝（用户名/密码不符）', '｜Basic credentials rejected by the gateway (username/password mismatch)'],
  ['at_local_hint_basic_needed', '｜公网入口需 Basic 认证——设置页该地址填「公网凭据」', '｜The public entry requires Basic authentication — fill in the public credentials for this address on the Settings page'],
  ['at_local_hint_key_rejected', '｜API key 被网关拒绝（key 不符）', '｜API key rejected by the gateway (key mismatch)'],
  ['at_local_hint_key_needed', '｜入口要求 API key——设置页该地址填「公网凭据」（API Key）', '｜The entry requires an API key — fill in the public credentials (API Key) for this address on the Settings page'],
  ['at_local_hint_token_rejected', '｜token 被服务拒绝（检查该地址对应 token）', '｜Token rejected by the service (check the token for this address)'],
  ['at_local_hint_forbidden', '｜HTTP 403 禁止（权限不足）', '｜HTTP 403 Forbidden (insufficient permissions)'],
  ['at_local_token_non_ascii', "token 含非 ASCII 字符 '%s'（U+%s）——复制时混入了不可见字符或全角字符（检查是否经中文输入法/聊天记录复制）；正确的 cli-token 是纯 ASCII", "Token contains a non-ASCII character '%s' (U+%s) — an invisible or full-width character was mixed in while copying (check whether it was copied via a Chinese IME / chat history); a valid cli-token is pure ASCII"],
  // ── at_cfg_* (26) ─────────────────────────────────────────────────────
  ['at_cfg_read_busy', '配置文件暂不可读（挂载层繁忙或文件瞬时异常）——请重试。为避免你把默认值误当已保存配置，暂不返回配置。', 'Config file temporarily unreadable (storage layer busy or transient file issue) — please retry. To avoid mistaking defaults for your saved configuration, no config is returned for now.'],
  ['at_cfg_body_must_object', '请求体必须是 JSON 对象', 'Request body must be a JSON object'],
  ['at_cfg_config_must_object', 'config 必须是 JSON 对象', 'config must be a JSON object'],
  ['at_cfg_save_refused_unreadable', '配置文件暂不可读（挂载层繁忙）——为防止默认值覆盖你的已保存配置，拒绝保存。请刷新设置页稍后重试。', 'Config file temporarily unreadable (storage layer busy) — to prevent defaults from overwriting your saved configuration, saving is refused. Refresh the Settings page and retry shortly.'],
  ['at_cfg_gap_entry_lan_auth_no_addr', '统一入口·内网入口填了地址鉴权凭据但没有入口地址——请填写内网入口地址，或把地址鉴权改回「服务自身认证」', "Unified entry · LAN entry: address-auth credentials are filled in but there is no entry address — fill in the LAN entry address, or switch address auth back to the service's own authentication"],
  ['at_cfg_gap_entry_wan_auth_no_addr', '统一入口·外网入口填了地址鉴权凭据但没有入口地址——请填写外网入口地址，或把地址鉴权改回「服务自身认证」', "Unified entry · WAN entry: address-auth credentials are filled in but there is no entry address — fill in the WAN entry address, or switch address auth back to the service's own authentication"],
  ['at_cfg_entry_lan_label', '统一入口·内网入口', 'Unified entry · LAN entry'],
  ['at_cfg_entry_wan_label', '统一入口·外网入口', 'Unified entry · WAN entry'],
  ['at_cfg_rev_conflict', '配置已被外部修改（页面打开后磁盘配置变化）——请刷新设置页核对后再保存，避免覆盖新值', 'Config was modified externally (on-disk config changed after the page opened) — refresh the Settings page and review before saving to avoid overwriting the new values'],
  ['at_cfg_not_loaded', '配置未加载（页面首载未完成或为陈旧标签页）——为防止默认值覆盖已保存配置，拒绝保存。请刷新设置页后重试。', 'Configuration was not loaded (initial page load incomplete or stale tab) — to prevent defaults from overwriting the saved configuration, saving is refused. Refresh the Settings page and retry.'],
  ['at_cfg_save_fail', '配置保存失败（磁盘写入问题）：%s', 'Saving the configuration failed (disk write issue): %s'],
  ['at_cfg_login_creds_required', 'user 与 password 必填', 'user and password are required'],
  ['at_cfg_login_cfg_unreadable', '配置文件暂不可读——无法完成登录，请稍后重试', 'The config file is temporarily unreadable — login cannot complete; please retry later'],
  ['at_cfg_login_matrix_missing', '未配置 Matrix 地址，先保存配置', 'Matrix address not configured — save the configuration first'],
  ['at_cfg_login_bad_json', 'Matrix 登录响应不是合法 JSON：%s', 'The Matrix login response is not valid JSON: %s'],
  ['at_cfg_login_persist_fail', '登录成功但身份保存失败：%s', 'Login succeeded but saving the identity failed: %s'],
  ['at_cfg_login_all_fail', '所有地址登录失败：%s', 'Login failed on all addresses: %s'],
  ['at_cfg_gap_basic_no_user', '%s选了 Basic 认证但用户名为空——请填完整凭据再保存', '%s chose Basic authentication but the username is empty — fill in the complete credentials before saving'],
  ['at_cfg_gap_basic_user_changed', '%sBasic 用户名已修改，请重新输入密码（留空/占位不会沿用原用户名的已存密码）——请填完整凭据再保存', "%s: the Basic username was changed — re-enter the password (leaving it empty/placeholder does not reuse the previous username's stored password) — fill in the complete credentials before saving."],
  ['at_cfg_gap_basic_no_creds', '%s选了 Basic 认证但凭据为空，也没有已存凭据可沿用——请填完整凭据再保存', '%s chose Basic authentication but the credentials are empty and there is no stored credential to reuse — fill in the complete credentials before saving'],
  ['at_cfg_gap_apikey_no_creds', '%s选了 API Key 认证但凭据为空，也没有已存凭据可沿用——请填完整凭据再保存', '%s chose API Key authentication but the credential is empty and there is no stored credential to reuse — fill in the complete credentials before saving'],
  ['at_cfg_gap_auth_basic', 'Basic 认证', 'Basic authentication'],
  ['at_cfg_gap_pos_template', '%s 第 %d 个地址选了%s', '%s: the %d-th address chose %s'],
  ['at_cfg_gap_who', '（用户名 %s）', ' (username %s)'],
  ['at_cfg_gap_no_creds_suffix', '但凭据为空，也没有已存凭据可沿用——请填完整凭据再保存', 'but the credential is empty and there is no stored credential to reuse — fill in the complete credentials before saving'],
  ['at_cfg_path_label', 'agentteams.connection（应用沙箱 preferences，v2）', 'agentteams.connection (app sandbox preferences, v2)'],
  // ── at_sync_* (11) ────────────────────────────────────────────────────
  ['at_sync_status_todo', '待办', 'Pending'],
  ['at_sync_status_dispatched', '已派发', 'Dispatched'],
  ['at_sync_status_in_progress', '进行中', 'In progress'],
  ['at_sync_status_submitted', '已提交', 'Submitted'],
  ['at_sync_status_done', '已完成', 'Completed'],
  ['at_sync_status_failed', '失败', 'Failed'],
  ['at_sync_status_blocked', '阻塞', 'Blocked'],
  ['at_sync_status_cancelled', '已取消', 'Cancelled'],
  ['at_sync_status_revision', '需修订', 'Needs revision'],
  ['at_sync_invite_unknown_user', '未知用户', 'Unknown user'],
  ['at_sync_invite_template', '%s 邀请你加入房间：%s', '%s invited you to join the room: %s'],
  // ── at_team_* (15) + at_teams_* (2) ───────────────────────────────────
  ['at_team_l2_403_detail', '团队共享文件需要 Controller 管理员 token（L1）；当前 token 无 Docker 网关权限（L2 无共享文件读取通道）', 'Team shared files require the Controller admin token (L1); the current token has no Docker gateway permission (L2 has no shared-file read channel)'],
  ['at_team_structure_fetch_fail', '团队结构取数失败（Controller API 不可用）', 'Failed to fetch the team structure (Controller API unavailable)'],
  ['at_team_not_found', 'Team「%s」不存在或无 worker 容器', 'Team "%s" does not exist or has no worker containers'],
  ['at_team_no_workers', '该团队 worker 容器均不存在（未部署或已回收）', "None of this team's worker containers exist (not deployed or already reclaimed)"],
  ['at_team_container_timeout', '容器 API 响应超时——Docker daemon 对该容器无响应', 'Container API response timeout — the Docker daemon did not respond for this container'],
  ['at_team_invalid_name', '非法 team 名', 'Invalid team name'],
  ['at_team_invalid_path', '非法路径', 'Invalid path'],
  ['at_team_shared_dir_unreachable', 'worker 容器内团队共享目录不可达', 'The team shared directory inside the worker container is unreachable'],
  ['at_team_files_list_fail', '团队文件列取失败（Docker 通道不可用）', 'Failed to list team files (Docker channel unavailable)'],
  ['at_team_file_not_found', '文件不存在', 'File does not exist'],
  ['at_team_file_missing', '文件不存在或已删除', 'The file does not exist or has been deleted'],
  ['at_team_file_read_fail', '文件读取失败（Docker API %d）', 'File read failed (Docker API %d)'],
  ['at_team_file_too_big', '文件超过 %dKB，无法预览', 'File exceeds %dKB — cannot be previewed'],
  ['at_team_file_binary', '二进制文件不支持文本预览', 'Binary files are not supported for text preview'],
  ['at_team_scan_stale', '账号/连接已切换，本次扫描结果作废', 'The account/connection has switched — this scan result is invalidated'],
  ['at_teams_empty_room', '（空房间）', '(empty room)'],
  ['at_teams_long_report', '长报告', 'Long report'],
  // ── at_att_* (15) ─────────────────────────────────────────────────────
  ['at_att_no_creds', '无可用 Controller 认证凭据（Matrix 会话或管理员 token），无法拉取 attention', 'No available Controller authentication credential (Matrix session or admin token) — cannot fetch attention'],
  ['at_att_projects_fail', '拉取项目列表失败：%s', 'Failed to fetch the project list: %s'],
  ['at_att_projects_http', '拉取项目列表失败（Controller %d）', 'Failed to fetch the project list (Controller %d)'],
  ['at_att_projects_bad_json', 'Controller 项目列表不是合法 JSON', 'The Controller project list is not valid JSON'],
  ['at_att_fetch_fail', '拉取 attention 失败：%s', 'Attention fetch failed: %s'],
  ['at_att_task_id_required', 'task_id 必填', 'task_id is required'],
  ['at_att_answer_required', 'answer 必填', 'answer is required'],
  ['at_att_no_room', '未定位到任务房间（room_id 缺失），无法发送回答', 'The task room could not be located (room_id missing) — cannot send the answer'],
  ['at_att_already_answered', '该决策已回答（本地去重拦截）', 'This decision has already been answered (intercepted by local de-duplication)'],
  ['at_att_answer_option', 'answer 必须是该请求的选项之一：%s', 'answer must be one of the options for this request: %s'],
  ['at_att_answer_too_long', '自由文本回答不得超过 %d 字符', 'A free-text answer must not exceed %d characters'],
  ['at_att_not_logged_in', '未登录 Matrix，无法以人类身份回答', 'Not logged in to Matrix — cannot answer as a human identity'],
  ['at_att_send_fail', '发送回答失败：%s', 'Sending the answer failed: %s'],
  ['at_att_send_http', '发送回答失败：Matrix %d%s', 'Sending the answer failed: Matrix %d%s'],
  ['at_att_record_save_fail', '回答已发送但本地记录保存失败（磁盘写入问题）：%s', 'The answer was sent, but saving the local record failed (disk write issue): %s'],
  // ── at_ops_* (7) ──────────────────────────────────────────────────────
  ['at_ops_ctl_token_missing', 'controller token 未配置', 'controller token not configured'],
  ['at_ops_ctl_addr_missing', 'controller 地址未配置', 'controller address not configured'],
  ['at_ops_sglang_parse_fail', '%s 响应解析失败', '%s response parsing failed'],
  ['at_ops_debug_tasks_unsupported', '独立客户端无后端任务清单（插件 asyncio 诊断不适用）', 'The standalone client has no backend task list (plugin asyncio diagnostics do not apply)'],
  ['at_ops_sglang_loads_disabled', '集群负载模块未启用（配置页开启并填写 SGLang 地址）', 'The cluster-load module is disabled (enable it on the Settings page and fill in the SGLang address)'],
  ['at_ops_sglang_all_failed', 'SGLang 全部地址失败：%s', 'SGLang failed on all addresses: %s'],
  ['at_ops_sglang_models_disabled', 'SGLang 模块未启用（配置页开启并填写地址）', 'The SGLang module is disabled (enable it on the Settings page and fill in the address)'],
  // ── at_live_* (3) ─────────────────────────────────────────────────────
  ['at_live_rooms_transport_fail', '房间列表请求失败（传输层）', 'Room list request failed (transport layer)'],
  ['at_live_rooms_fail', '房间列表获取失败（%d）', 'Room list fetch failed (%d)'],
  ['at_live_host_bridge_unavailable', '独立模式无宿主审批桥', 'Standalone mode has no host approval bridge'],
  // ── at_gw_* (3) ───────────────────────────────────────────────────────
  ['at_gw_name_required', 'name 必填', 'name is required'],
  ['at_gw_route_name_required', '路由名必填', 'Route name is required'],
  ['at_gw_provider_name_required', '提供商名必填', 'Provider name is required'],
  // ── at_disp_* (5) ─────────────────────────────────────────────────────
  ['at_disp_teams_rooms_unported', '历史对照端点（现役 /teams/sync），未移植移动端', 'Legacy counterpart endpoint (the live one is /teams/sync); not ported to the mobile client'],
  ['at_disp_events_unported', 'SSE 通道不可用——本地客户端经 SyncEngine 事件总线订阅', 'The SSE channel is unavailable — the local client subscribes via the SyncEngine event bus'],
  ['at_disp_dial_stats_unported', '未移植——拨号计数为插件进程侧诊断，移动端无消费方', 'Not ported — the dial counters are plugin-process-side diagnostics with no mobile consumer'],
  ['at_disp_approval_list_unported', '未移植——移动端经 Controller API 直读审批', 'Not ported — the mobile client reads approvals directly from the Controller API'],
  ['at_disp_approval_set_unported', '未移植——移动端经 Controller API 直写审批', 'Not ported — the mobile client writes approvals directly from the Controller API'],
  // ── at_kb_* (15) + at_kbwsf_* (2) ─────────────────────────────────────
  ['at_kb_ctl_auth_required', '远端团队知识库需要有效的 Controller 认证（Matrix 管理员身份或管理员 token）', 'The remote team knowledge base requires valid Controller authentication (Matrix admin identity or admin token)'],
  ['at_kb_container_timeout_advice', '容器 API 响应超时——服务器 Docker daemon 对该容器无响应（容器可能 running 但内部挂起）。处置：需管理员在服务器执行 docker restart <容器名>', 'Container API response timeout — the server Docker daemon did not respond for this container (it may be running but internally hung). Remedy: an admin must run docker restart <container-name> on the server'],
  ['at_kb_dir_too_big', '目录过大（tar 超过 20MB），无法列取', 'Directory too large (tar exceeds 20MB) — cannot be listed'],
  ['at_kb_tar_parse_fail', 'tar 解析失败', 'tar parsing failed'],
  ['at_kb_dir_list_fail', '目录列取失败（Docker API %d)', 'Directory listing failed (Docker API %d)'],
  ['at_kb_tar_extract_fail', 'tar 解包失败：%s', 'tar extraction failed: %s'],
  ['at_kb_invalid_agent', '非法 agent 名', 'Invalid agent name'],
  ['at_kb_invalid_dir_path', '非法目录路径', 'Invalid directory path'],
  ['at_kb_file_not_found_path', '文件不存在：%s', 'File does not exist: %s'],
  ['at_kb_docker_unavailable', 'Docker 通道不可用', 'The Docker channel is unavailable'],
  ['at_kb_batch_read_fail', '批量读通道失败，请重试', 'The batch-read channel failed — please retry'],
  ['at_kb_search_term_missing', '缺少搜索词 q', 'The search term q is missing'],
  ['at_kb_containers_fail', '容器列表获取失败（Docker API %d)', 'Failed to fetch the container list (Docker API %d)'],
  ['at_kb_workers_fail', 'Worker 列表获取失败（Controller %d)', 'Failed to fetch the worker list (Controller %d)'],
  ['at_kb_docker_unreachable', 'Docker API 不可达', 'The Docker API is unreachable'],
  ['at_kbwsf_container_missing', '容器 %s 不存在', 'Container %s does not exist'],
  ['at_kbwsf_workspace_missing', '未找到工作区目录（容器可能仍在启动中）', 'The workspace directory was not found (the container may still be starting)']
];

const NEW_KEY_NAMES = NEW_KEYS.map(([k]) => k);

// ── scan_cjk2.py 同口径移植（行级：// 注释剥离 + 块注释近似 + 三种引号字面量）──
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

export async function run(t) {
  const baseRes = JSON.parse(readRepo('entry/src/main/resources/base/element/string.json')).string;
  const enRes = JSON.parse(readRepo('entry/src/main/resources/en/element/string.json')).string;
  const baseMap = new Map(baseRes.map((x) => [x.name, x.value]));
  const enMap = new Map(enRes.map((x) => [x.name, x.value]));
  const baseNames = baseRes.map((x) => x.name).sort();
  const enNames = enRes.map((x) => x.name).sort();

  // ── 总量 / 键集 / PIN ──────────────────────────────────────────────
  t.eq('base 键数 = 3508（终态）', baseNames.length, 3508);
  t.eq('en 键数 = 3508（与 base 相等）', enNames.length, 3508);
  t.eq('base/en 键集一致', enNames, baseNames);
  t.eq('清单键唯一 = 162', new Set(NEW_KEY_NAMES).size, 162);
  const r34InBase = baseNames.filter((n) => NEW_KEY_NAMES.includes(n));
  t.eq('base 中本地后端新键数 = 162', r34InBase.length, 162);
  // 此前 3610 键集（排除 162 新键，排序 join '\n'）SHA-256 钉（零删改零改名）
  const preLocalBackendHash = createHash('sha256')
    // 61 个被删键全部属于此前历史键集 → 全量还原；新增 22 导出密码键显式排除
    .update([...baseNames.filter((n) => !NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort().join('\n')).digest('hex');
  t.eq('此前键集（3610 键）SHA-256 钉（历史键集不变；删除键经 lib.mjs I18N_HYGIENE_REMOVED_KEY_NAMES 还原后再排序）', preLocalBackendHash,
    '8ae1c53e410bc5599c23bc3505f137feef4443d5edd49c4503c6799aa9457103');

  // ── 162 新键 base/en 配对 + 值逐字 + 占位符序列 ──────────────────────
  const missingBase = NEW_KEYS.filter(([k]) => !baseMap.has(k)).map(([k]) => k);
  const missingEn = NEW_KEYS.filter(([k]) => !enMap.has(k)).map(([k]) => k);
  t.eq('162 键全部在 base', missingBase, []);
  t.eq('162 键全部在 en', missingEn, []);
  const baseDrift = NEW_KEYS.filter(([k, zh]) => baseMap.get(k) !== zh).map(([k]) => k);
  t.eq('base 值 = 源中文逐字（162 条）', baseDrift, []);
  const enDrift = NEW_KEYS.filter(([k, , en]) => enMap.get(k) !== en).map(([k]) => k);
  t.eq('en 值 = 期望英文逐字（162 条）', enDrift, []);
  const badEnCjk = NEW_KEYS.filter(([k]) => CJK_RE.test(String(enMap.get(k) ?? ''))).map(([k]) => k);
  t.eq('en 值无 CJK', badEnCjk, []);
  const emptyEn = NEW_KEYS.filter(([k]) => String(enMap.get(k) ?? '').length === 0).map(([k]) => k);
  t.eq('en 值非空', emptyEn, []);
  const phDrift = NEW_KEYS
    .filter(([k]) => phSeq(baseMap.get(k)) !== phSeq(enMap.get(k)))
    .map(([k]) => k);
  t.eq('%s/%d 占位符序列 base==en', phDrift, []);

  // ── 19 文件 CJK 字面量 = 逐文件豁免数 ────────────────────────────────
  for (const rel of MIGRATED_FILES) {
    const got = scanCjkTotal(src(rel));
    t.eq(`${rel} CJK 字面量 = ${EXEMPT_TOTALS[rel]}（豁免）`, got, EXEMPT_TOTALS[rel]);
  }

  // ── $r 引用全部可解析 + I18n import 就位（深度正确）──────────────────
  const unresolvable = [];
  let refTotal = 0;
  for (const rel of MIGRATED_FILES) {
    const code = src(rel);
    const refs = [...code.matchAll(REF_RE)].map((m) => m[1]);
    refTotal += refs.length;
    for (const k of refs) {
      if (!baseMap.has(k)) {
        unresolvable.push(`${rel}: ${k}`);
      }
    }
  }
  t.eq('19 文件 $r 引用全部可解析于 base', unresolvable, []);
  t.eq('$r 引用总数 = 248（基线 235 + 新增 13：kbCompute 9 + kbWsf 4）', refTotal, 248);
  const IMPORT_I18N_RE = /import\s+\{\s*(?:t|tf)\s*(?:,\s*(?:t|tf))?\s*\}\s+from\s+'(?:\.\/|\.\.\/)+I18n';/;
  const importMissing = MIGRATED_FILES.filter((rel) => !IMPORT_I18N_RE.test(src(rel)));
  t.eq('19 文件均从 I18n import t/tf', importMissing, []);
  const depthWrong = FILE_EXPECT
    .filter(([rel, importPath]) => !src(rel).includes(`from '${importPath}';`))
    .map(([rel]) => rel);
  t.eq('I18n import 深度逐文件正确（local/ → ../I18n；config/kb/teams/ → ../../I18n）', depthWrong, []);

  // ── 判定源 spot-check ───────────────────────────────────────────────
  const tp = src('services/local/teams/teamsParse.ets');
  const tpUses = [...tp.matchAll(/\$r\('app\.string\.at_teams_empty_room'\)/g)].length;
  t.eq('teamsParse「（空房间）」生产者+消费者共 3 处同源引用', tpUses, 3);
  t.ok('teamsParse 消费者用 t() 结果比较（locale 固定逐字等价）',
    tp.includes("a.teamName === t($r('app.string.at_teams_empty_room'))"), 'consumer compare');
  const sync = src('services/local/SyncEngine.ets');
  t.ok('SyncEngine 机器命令值「拒绝」原样（legacy 审批 denyCmd）', sync.includes("denyCmd: '拒绝'"), "denyCmd: '拒绝'");
  const st = src('services/settings/settingsText.ets');
  t.ok('verifyToastFailText 凭据判定 = 键集注册表（结构化替换；旧子串复钉作废）',
    st.includes('VERIFY_CRED_RES') && st.includes("$r('app.string.at_verify_token_invalid')")
      && st.includes("$r('app.string.at_verify_admin_failed')") && !st.includes("detail.includes('token 无效')"), 'cred registry');
  t.ok('verifyToastFailText 超时判定 = 键集注册表 + /timeout/i 保留',
    st.includes('VERIFY_TIMEOUT_RES') && st.includes('verifyDetailIn(detail, VERIFY_TIMEOUT_RES) || /timeout/i.test(detail)'), 'timeout registry');
  t.ok('verifyToastFailText 不可达判定 = 键集注册表 + 英文正则保留',
    st.includes('VERIFY_NO_REACH_RES') && st.includes("verifyDetailIn(detail, VERIFY_NO_REACH_RES) || /refused|unreachable|no route|EHOSTUNREACH/i.test(detail)"), 'noreach registry');

  const ccli = src('components/worker-ccli/CcliModels.ets');
  t.ok('ccliIsTimeoutError 超时判定（响应超时 + /time\\s?out/i）原样',
    ccli.includes("m.indexOf('响应超时') >= 0 || /time\\s?out|timed out/i.test(m)"), 'ccliIsTimeoutError body');

  // ── 结构决策 spot-check（const → 惰性函数 / console 保留 / 拼接形态）──
  const tf_ets = src('services/local/AtLocalTeamFiles.ets');
  t.notHas('AtLocalTeamFiles L2_403_DETAIL const 已移除', tf_ets, 'L2_403_DETAIL');
  t.ok('AtLocalTeamFiles function l2403Detail() 就位', tf_ets.includes('function l2403Detail()'), 'function l2403Detail()');
  t.ok('AtLocalTeamFiles 403 抛出走 l2403Detail()', tf_ets.includes('throw new KbHttpError(403, l2403Detail())'), '403 throw');
  t.notHas('SyncEngine STATUS_LABEL 模块级 const 已移除', sync, 'const STATUS_LABEL');
  t.ok('SyncEngine function statusLabel() 就位', sync.includes('function statusLabel(status: string): string'), 'statusLabel fn');
  const ops = src('services/local/AtLocalOps.ets');
   // 3 行 console 内部日志含中文：2 行模板字符串 + 1 行单引号（含 [AtLocalOps] + 中文）
   const opsConsoleCjk = (ops.match(/console\.(info|warn)\(['`]\[AtLocalOps\][^\n]*[\u4e00-\u9fff]/g) || []).length;
   t.eq('AtLocalOps 3 行 console 内部日志含中文原样（含 [AtLocalOps] + 中文）', opsConsoleCjk, 3);
  const mx = src('services/local/AtLocalMatrix.ets');
  t.hasAll('AtLocalMatrix 媒体详情三段拼接（tf prefix + join + legend）', mx, [
    "tf($r('app.string.at_local_media_dl_detail_prefix')",
    "attempts.join('；')",
    "t($r('app.string.at_local_media_dl_errcode_legend'))"
  ]);
  const cfgT = src('services/local/config/cfgTypes.ets');
  t.notHas('cfgTypes CONFIG_PATH_LABEL const 已移除', cfgT, 'CONFIG_PATH_LABEL');
  t.ok('cfgTypes function configPathLabel() 就位', cfgT.includes('export function configPathLabel(): string'), 'configPathLabel fn');
  const cfgA = src('services/local/config/cfgAddress.ets');
  t.eq('cfgAddress configPathLabel() 调用点 = 2（configPath + health.path）',
    (cfgA.match(/configPathLabel\(\)/g) || []).length, 2);
}
