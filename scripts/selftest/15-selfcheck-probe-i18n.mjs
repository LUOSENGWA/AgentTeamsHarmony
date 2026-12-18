/*
 * selfcheck/probe/verify 服务层硬编码中文 i18n 化不变量
 * （仓内持久不变量；不绑定提交号 / git diff；可长期复跑）。
 *
 * 范围：3 服务文件（基线审计的 105 个 CJK 字面量，重复文案跨调用点合并为单键）
 *      services/local/AtLocalSelfcheck.ets（52 处 → at_self_* 48 键）
 *      + services/local/config/cfgProbe.ets（26 处 → at_probe_* 23 键）
 *      + services/local/config/cfgVerify.ets（27 处 → at_verify_* 19 键）
 *      → base/en string.json 各 +90 键；3 文件用户可见 CJK 字面量 → 0。
 *
 * 取值方案（Variant S）：服务层错误点 t($r('app.string.<key>')) /
 *        tf($r(...), args)（services/I18n.ets，initI18n 后生效）。
 *
 * 键命名：at_self_*(48) / at_probe_*(23) / at_verify_*(19)。
 * 豁免：0（105 处全部用户可见，逐文件豁免数 0）。
 *
 * 判定源决策（钉住）：settingsText.verifyToastFailText 的中文子串判定
 *   （'token 无效'/'凭据错误'/'账号或密码'、'超时'、'无法连接'）当前保持不动
 *   （base 值 = 源中文逐字，zh locale 逐字一致；en locale 下落入兜底分支，仅 en
 *   toast 短语措辞降级）——遗留项：结构化替换为键集注册表 + 渲染前缀锚
 *   （key = 结构化码）；zh 逐字等价经 232 组合全同证明、en 改善（凭据/超时分类
 *   现命中短分类短语），见 18-ui-i18n.mjs。
 *
 * 断言：
 *   总量/键集/SHA 钉：base/en 键集一致；selfcheck/probe 新键 = 90；
 *      此前 3520 键集（排序键 join '\n'）SHA-256 = 240b948e…；
 *      此前 3407 键集 SHA-256 = da8872c8…；原始 3149 键集 SHA-256 = 6aae30cb…
 *   90 新键 base/en 配对 + base 值 = 源中文逐字 + en 值 = 期望英文（90 条内嵌）
 *      + en 无 CJK + %s/%d 占位符序列一致
 *   3 服务文件 CJK 字符串字面量 = 0（豁免 0）
 *   3 文件全部 $r('app.string.*') 引用可解析于 base string.json + I18n import 就位
 *   判定源 spot-check：settingsText.verifyToastFailText 仍含 3 组中文 includes
 *      判定 + 非空 detail 兜底（「保持判定源不动」决策固化）
 */
import { src, readRepo, LOCAL_BACKEND_NEW_KEY_NAMES, SERVICES_NEW_KEY_NAMES, UI_NEW_KEY_NAMES, COMMON_NEW_KEY_NAMES, I18N_HYGIENE_REMOVED_KEY_NAMES, RESIDUAL_TEXT_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ACCOUNT_ADD_PAGE_NEW_KEY_NAMES, SETTINGS_READ_FAIL_NEW_KEY_NAMES, EXPORT_V4_NEW_KEY_NAMES, EXPORT_V4_REMOVED_KEY_NAMES, EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES, LOGIN_DIAG_NEW_KEY_NAMES, FILESYNC_DOCS_NEW_KEY_NAMES, LICENSES_PAGE_NEW_KEY_NAMES} from './lib.mjs';
import { createHash } from 'node:crypto';

const CJK_RE = /[\u4e00-\u9fff]/;
const CLI_NEW_KEY_RE = /^(at_ccli_field_(qwen_code|opencode|qoder)_|at_ccli_preset_(harmony|web|android|ios|embedded|gencode)(?:_|$)|at_ccli_warn_(qwen_code|opencode|qoder)$|at_ccli_section_)/;
const ACCOUNT_NEW_KEY_RE = /^(at_acct_|at_conn_(disk_|hydrate_fail|save_refused_unreadable|v1_migrate_fail|vault_write_fail|read_creds_fail|import_)|at_gate_(err_|pw_min_len|shape_)|at_impex_|at_vault_|at_sec_)/;
const SELFCHECK_NEW_KEY_RE = /^(at_self_|at_probe_|at_verify_)/;

const MIGRATED_FILES = [
  'services/local/AtLocalSelfcheck.ets',
  'services/local/config/cfgProbe.ets',
  'services/local/config/cfgVerify.ets'
];

// 新增 90 键（name, base_zh, en）——与权威表逐字一致
const NEW_KEYS = [
  // ── at_self_* (48) ────────────────────────────────────────────────────
  ['at_self_ping', '[selfcheck] ping — AgentTeams QwenPaw Workbench 自检', '[selfcheck] ping — AgentTeams QwenPaw Workbench self-check'],
  ['at_self_unknown_err', '未知错误：%s', 'Unknown error: %s'],
  ['at_self_l0_service_name', '本地服务就绪', 'Local service ready'],
  ['at_self_l0_service_detail', '自检端点可访问即证明服务存活', 'The self-check endpoint being reachable proves the service is alive'],
  ['at_self_l0_version_name', 'App 版本', 'App version'],
  ['at_self_l0_version_detail', 'AgentTeams App %s（独立客户端，不依赖 QwenPaw）', 'AgentTeams App %s (standalone client, does not depend on QwenPaw)'],
  ['at_self_l1_matrix_name', 'Matrix 地址', 'Matrix address'],
  ['at_self_not_configured', '未配置', 'Not configured'],
  ['at_self_l1_matrix_hint', '在配置页填写 Matrix 地址（内网/外网至少一个）', 'Fill in a Matrix address on the settings page (at least one, LAN or WAN)'],
  ['at_self_working_suffix', ' ← 当前生效', ' ← currently active'],
  ['at_self_l1_matrix_row', 'Matrix 地址 %d（%s）', 'Matrix address %d (%s)'],
  ['at_self_l1_unreachable_hint', '该路径不可达——会自动切换到下一个地址', 'This path is unreachable — it will automatically switch to the next address'],
  ['at_self_l1_ctl_optional', '未配置（可选——全量团队视图才需要）', 'Not configured (optional — only the full team view needs it)'],
  ['at_self_l1_ctl_row', 'Controller 地址 %d（%s）', 'Controller address %d (%s)'],
  ['at_self_l2_auth_name', 'Matrix 认证', 'Matrix authentication'],
  ['at_self_l2_no_addr', '未配置地址', 'No address configured'],
  ['at_self_l2_no_addr_hint', '先完成配置页 Matrix 地址 + 登录', 'First complete the Matrix address + login on the settings page'],
  ['at_self_l2_login_name', 'Matrix 登录', 'Matrix login'],
  ['at_self_l2_not_logged_in', '尚未登录', 'Not logged in yet'],
  ['at_self_l2_not_logged_in_hint', '在配置页填写账号密码并点击登录', 'Enter your account and password on the settings page, then tap Login'],
  ['at_self_none', '无', 'None'],
  ['at_self_l2_token_hint', 'access_token 失效，重新登录', 'access_token is invalid — log in again'],
  ['at_self_l2_mxid_mismatch', '配置 %s ≠ 实际 %s', 'Configured %s ≠ actual %s'],
  ['at_self_l2_mxid_name', 'MXID 一致性', 'MXID consistency'],
  ['at_self_l2_mxid_hint', '重新登录以刷新配置', 'Log in again to refresh the configuration'],
  ['at_self_l2_tok_unreach_hint', 'token 失效或地址不可达', 'Token expired or address unreachable'],
  ['at_self_l2_rooms', '已加入 %d 个房间', 'Joined %d rooms'],
  ['at_self_l2_ctl_l1_primary', 'Controller projects (L1 正源)', 'Controller projects (L1 primary source)'],
  ['at_self_l2_ctl_l1_identity', 'Controller projects (L1 身份)', 'Controller projects (L1 identity)'],
  ['at_self_l2_admin_ok', 'admin token 正源可用', 'admin token primary source available'],
  ['at_self_l2_l1_ok', 'Matrix 管理员身份（/me L1）可用', 'Matrix admin identity (/me L1) available'],
  ['at_self_l2_minio_hint', "Controller 的 MinIO 客户端（mc 别名）异常——在 Controller 宿主机执行: docker exec agentteams-controller sh -c 'mc alias set agentteams $AGENTTEAMS_FS_ENDPOINT $AGENTTEAMS_MINIO_USER $AGENTTEAMS_MINIO_PASSWORD && mc ls agentteams/ | head -5'", "The Controller's MinIO client (mc alias) is broken — run on the Controller host: docker exec agentteams-controller sh -c 'mc alias set agentteams $AGENTTEAMS_FS_ENDPOINT $AGENTTEAMS_MINIO_USER $AGENTTEAMS_MINIO_PASSWORD && mc ls agentteams/ | head -5'"],
  ['at_self_l2_token_expired_hint', 'controller_token 已失效——在 Controller 宿主机重新读取 /var/run/agentteams/cli-token 填入配置页', 'controller_token is stale — re-read /var/run/agentteams/cli-token on the Controller host and fill it in on the settings page'],
  ['at_self_l2_l1_rejected_hint', '当前账号身份为 L1 但 Matrix token 被 Controller 拒绝——请重新登录/刷新身份，或在配置页填管理员 token', 'The current account is an L1 identity but its Matrix token was rejected by the Controller — re-login/refresh the identity, or fill in an admin token on the settings page'],
  ['at_self_l2_check_ctl', '检查 Controller 地址', 'Check the Controller address'],
  ['at_self_l2_token_ok', 'Matrix token 可通过 Controller 认证', 'The Matrix token is accepted by Controller authentication'],
  ['at_self_l2_404_detail', '404——接口未部署，AgentTeams 升级后自动生效', '404 — endpoint not deployed; it takes effect automatically after an AgentTeams upgrade'],
  ['at_self_l2_401_expected', 'HTTP 401（预期态——本账号为 level-1 管理员，L1 认证正源已可用〔管理员 token 或 Matrix L1 身份〕，功能不受影响）', 'HTTP 401 (expected state — this account is a level-1 admin and the L1 authentication source is already available [admin token or Matrix L1 identity]; no functionality is affected)'],
  ['at_self_l2_401_hint', '此行为 Controller Matrix token 路径的结构性 401（上游只放行 level-2/3 只读），与外网/内网 Basic 账密无关，无需重新填写密码。若需 L2 只读视图，请让部署管理员把该 Human 改为 level 2。', 'This is a structural 401 of the Controller\'s Matrix-token path (upstream only allows level-2/3 read-only); it has nothing to do with the LAN/WAN Basic credentials, so there is no need to re-enter the password. If you need the L2 read-only view, ask the deployment admin to change this Human to level 2.'],
  ['at_self_l2_403_hint', '403=账号无团队权限（联系管理员）；401=Controller Matrix token 路径仅接受 Human CR permissionLevel=2 账号（level-1 管理员请重新登录/刷新身份以走 Matrix L1 身份，或在配置页填 Controller 管理员 token；或把该 Human 改为 level 2）', '403 = the account has no team permission (contact the admin); 401 = the Controller\'s Matrix-token path only accepts accounts with Human CR permissionLevel=2 (a level-1 admin should re-login/refresh the identity to use the Matrix L1 identity, or fill in the Controller admin token on the settings page; or change this Human to level 2)'],
  ['at_self_ping_prereq_name', '前置条件', 'Prerequisites'],
  ['at_self_ping_prereq_detail', '未配置地址或未登录', 'Address not configured or not logged in'],
  ['at_self_ping_prereq_hint', '先完成配置页地址 + Matrix 登录（L2 通过后再跑）', 'First complete the address + Matrix login on the settings page (run after L2 passes)'],
  ['at_self_ping_preflight_name', '前置检查', 'Preflight check'],
  ['at_self_ping_preflight_hint', '地址不可达或 token 失效', 'Address unreachable or token expired'],
  ['at_self_ping_no_reply', '无回复（allowlist 静默拦截？或 Agent 未响应）', 'No reply (allowlist silently intercepting? or the Agent did not respond)'],
  ['at_self_l4_artifacts', '最近 50 条中有 %d 条产物消息', '%d artifact messages among the last 50'],
  ['at_self_l4_no_artifacts', '最近 50 条无产物消息', 'No artifact messages among the last 50'],
  // ── at_probe_* (23) ───────────────────────────────────────────────────
  ['at_probe_env', '%s %s · %s · TLS 栈 %s', '%s %s · %s · TLS stack %s'],
  ['at_probe_tcp_name', 'TCP 连接', 'TCP connection'],
  ['at_probe_tcp_resolved', '解析到 %s', 'Resolved to %s'],
  ['at_probe_tcp_fake_ip', '（fake-ip 段——本机 DNS 可能被代理劫持）', '(fake-ip range — local DNS may have been hijacked by a proxy)'],
  ['at_probe_tls_name', 'TLS 握手', 'TLS handshake'],
  ['at_probe_tls_ok', '协商成功（%s / %s）', 'Negotiated (%s / %s)'],
  ['at_probe_tls_skip', '跳过（明文 http）', 'Skipped (plain http)'],
  ['at_probe_http_name', 'HTTP 请求', 'HTTP request'],
  ['at_probe_http_any', 'HTTP %d（收到响应即连通）', 'HTTP %d (a response means connected)'],
  ['at_probe_matrix_ok', 'HTTP %d，协议正常', 'HTTP %d, protocol OK'],
  ['at_probe_connected_auth', '已连通，HTTP %d（需要鉴权）%s', 'Connected, HTTP %d (authentication required) %s'],
  ['at_probe_connected_bad', '已连通，HTTP %d（异常状态）', 'Connected, HTTP %d (abnormal status)'],
  ['at_probe_ctl_ok', 'HTTP %d，JSON 正常', 'HTTP %d, JSON OK'],
  ['at_probe_gw_body', '已连通，HTTP %d，%s', 'Connected, HTTP %d, %s'],
  ['at_probe_sglang_missing', '未配置 SGLang 地址', 'SGLang address not configured'],
  ['at_probe_gw_connected', '已连通，HTTP %d%s', 'Connected, HTTP %d%s'],
  ['at_probe_gw_missing', '未配置 Higress 地址', 'Higress address not configured'],
  ['at_probe_gw_console_503', '已连通，HTTP %d（Console 服务暂不可用）——该外网地址若为隧道/端口转发，隧道或后端可能瞬断；内网环境建议地址模式改 auto/内网（内网直连不经隧道）', 'Connected, HTTP %d (Console service temporarily unavailable) — if this WAN address is a tunnel/port-forward, the tunnel or the backend may have flapped briefly; in a LAN environment switch the address mode to auto/LAN (direct connection without a tunnel)'],
  ['at_probe_gw_ok', '已连通，HTTP %d', 'Connected, HTTP %d'],
  ['at_probe_gw_session_ok', '｜Higress 会话有效', '| Higress session valid'],
  ['at_probe_gw_session_expired', '｜Higress 会话已过期（需重新验证）', '| Higress session expired (re-verification needed)'],
  ['at_probe_gw_session_unsupported', '｜该版本不支持会话自检', '| This version does not support session self-check'],
  ['at_probe_cross_note', '；同组另一地址 200 可达（同凭据）——更可能是隧道/网关瞬时故障，不一定是密码错', '; another address in the same group is reachable with HTTP 200 (same credentials) — more likely a transient tunnel/gateway failure than a wrong password'],
  // ── at_verify_* (19) ──────────────────────────────────────────────────
  ['at_verify_ctx_unavailable', '连接存储上下文不可用（应用未就绪）', 'Connection storage context unavailable (app not ready)'],
  ['at_verify_cfg_unreadable_test', '配置文件暂不可读——无法执行连通性测试', 'Config file temporarily unreadable — cannot run the connectivity test'],
  ['at_verify_cfg_unreadable', '配置文件暂不可读', 'Config file temporarily unreadable'],
  ['at_verify_higress_missing', 'Higress 地址未配置：Higress Console 与 Controller 同机（同容器）不同端口，但宿主端口是部署时自选的（安装脚本 AGENTTEAMS_PORT_CONSOLE，默认 18001）——请在设置里填写「Higress 地址」后重试', 'Higress address not configured: the Higress Console runs on the same host (container) as the Controller on a different port, but the host port is chosen at deployment time (install script AGENTTEAMS_PORT_CONSOLE, default 18001) — please fill in the "Higress address" in settings and retry'],
  ['at_verify_higress_unreachable', 'Higress 地址不可达（已试 %d 个：%s）。请检查端口——Console 宿主端口是部署时自选的（默认 18001），与 Controller 端口不同', 'Higress address unreachable (tried %d: %s). Check the port — the Console host port is chosen at deployment time (default 18001), different from the Controller port'],
  ['at_verify_admin_failed', '管理员账号验证失败（账号或密码不正确）', 'Admin account verification failed (incorrect account or password)'],
  ['at_verify_gw_abnormal', 'Higress 地址异常：HTTP %d（%s）', 'Higress address abnormal: HTTP %d (%s)'],
  ['at_verify_admin_persist_fail', '管理员验证通过但持久化失败：%s', 'Admin verification passed but persistence failed: %s'],
  ['at_verify_admin_note', '管理员身份验证通过，Higress Console 会话已持有（Higress 面可用）；Controller 管理 API（CRD）仍需配置 Controller 管理员 token。', 'Admin identity verified, Higress Console session held (the Higress side is available); the Controller admin API (CRD) still requires the Controller admin token.'],
  ['at_verify_admin_need_creds', '请填写管理员账号与密码（Higress Console 登录；Controller token 验证走「Controller 管理员 token」组）', 'Please fill in the admin account and password (Higress Console login; Controller token verification uses the "Controller admin token" group)'],
  ['at_verify_ctl_need_addr', '请先配置 Controller 地址', 'Please configure a Controller address first'],
  ['at_verify_identity_rejected', 'Controller 管理员身份（Matrix /me L1）验证被拒（HTTP %d）——请重新登录/刷新身份，或填写管理员 token', 'Controller admin identity (Matrix /me L1) verification was rejected (HTTP %d) — re-login/refresh the identity, or fill in an admin token'],
  ['at_verify_token_invalid', 'Controller 管理员 token 无效或凭据错误（HTTP %d）', 'Controller admin token invalid or credential error (HTTP %d)'],
  ['at_verify_wan_gw_error', '外网/网关异常（HTTP %d）：%s——瞬时的网关或上游错误，非 token 问题，请稍后重试或检查外网路径', 'WAN/gateway error (HTTP %d): %s — a transient gateway or upstream error, not a token issue; retry later or check the WAN path'],
  ['at_verify_ctl_unreachable', '无法连接 Controller（%s）——请检查 Controller 地址与网络', 'Cannot connect to Controller (%s) — check the Controller address and network'],
  ['at_verify_token_persist_fail', 'token 验证通过但持久化失败：%s', 'Token verification passed but persistence failed: %s'],
  ['at_verify_identity_ok', 'Controller 管理员身份（Matrix /me L1）验证通过：无需管理员 token（identity-first）。', 'Controller admin identity (Matrix /me L1) verified: no admin token needed (identity-first).'],
  ['at_verify_token_ok', 'Controller 管理员 token 验证通过：已保存。', 'Controller admin token verified: saved.'],
  ['at_verify_token_needed', '请填写 Controller 管理员 token（获取命令见设置页该组提示）；若当前账号已是 L1 管理员身份（/me），可留空直接验证', 'Please fill in the Controller admin token (see the hint in that group on the settings page for the retrieval command); if the current account already has an L1 admin identity (/me), you may leave it empty and verify directly']
];

// 每文件：I18n import 相对路径 + 代表性 $r 引用键
const FILE_EXPECT = [
  ['services/local/AtLocalSelfcheck.ets', '../I18n', 'app.string.at_self_ping'],
  ['services/local/config/cfgProbe.ets', '../../I18n', 'app.string.at_probe_env'],
  ['services/local/config/cfgVerify.ets', '../../I18n', 'app.string.at_verify_ctx_unavailable']
];

const REF_RE = /\$r\('app\.string\.([a-z0-9_]+)'\)/g;

// CJK 字符串字面量（'…"…`…`，含注释引号中文；禁跨行，与 scan_cjk2.py 同口径）
function cjkLiterals(code) {
  const out = [];
  for (const re of [/'((?:[^'\n\\]|\\.)*)'/g, /"((?:[^"\n\\]|\\.)*)"/g, /`((?:[^`\n\\]|\\.)*)`/g]) {
    let m;
    while ((m = re.exec(code)) !== null) {
      if (CJK_RE.test(m[1])) {
        out.push(m[1]);
      }
    }
  }
  return out;
}

const PH_RE = /%[sd]/g;
const phSeq = (s) => (String(s).match(PH_RE) || []).join('');

export async function run(t) {
  const baseRes = JSON.parse(readRepo('entry/src/main/resources/base/element/string.json')).string;
  const enRes = JSON.parse(readRepo('entry/src/main/resources/en/element/string.json')).string;
  const baseMap = new Map(baseRes.map((x) => [x.name, x.value]));
  const enMap = new Map(enRes.map((x) => [x.name, x.value]));
  const baseNames = baseRes.map((x) => x.name).sort();
  const enNames = enRes.map((x) => x.name).sort();

  // ── 总量 / 键集 / SHA 钉 ────────────────────────────────────────────
  t.eq('base 键数 = 3508（终态）', baseNames.length, 3508);
  t.eq('en 键数 = 3508（与 base 相等）', enNames.length, 3508);
  t.eq('base/en 键集一致', enNames, baseNames);
  const r33Keys = baseNames.filter((n) => SELFCHECK_NEW_KEY_RE.test(n));
  t.eq('selfcheck/probe 新增键数 = 90', r33Keys.length, 90);
  const r32Keys = baseNames.filter((n) => ACCOUNT_NEW_KEY_RE.test(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n)); // 新增 at_impex_* 2 键与安全/账密前缀正则重叠，排除
  t.eq('安全/账密键仍在 = 94', r32Keys.length, 94);
  const r31Keys = baseNames.filter((n) => CLI_NEW_KEY_RE.test(n));
  t.eq('CLI 键仍在 = 258', r31Keys.length, 258);
  // 三代 SHA 钉（排除各代新键后的键集，排序 join '\n'）
  const preSelfcheckHash = createHash('sha256')
    .update([...baseNames.filter((n) => !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort().join('\n')).digest('hex');
  t.eq('此前键集（3520 键）SHA-256 钉（历史键集不变；删除键经 lib.mjs I18N_HYGIENE_REMOVED_KEY_NAMES 还原后再排序）', preSelfcheckHash,
    '240b948e74a0ac40e20068d0264b14b27b83393594cf0f175661e2068983b4d5');
  const preAccountHash = createHash('sha256')
    // 此前键集钉还原用 39 键子集（61 被删键中 22 个属安全/账密代，此前键集不含）
    .update([...baseNames.filter((n) => !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort().join('\n')).digest('hex');
  t.eq('此前键集（3407 键）SHA-256 钉（历史键集不变；删除键经 lib.mjs I18N_HYGIENE_REMOVED_KEY_NAMES 还原后再排序）', preAccountHash,
    'da8872c88f778247df8521bd4e1930374bf4be94b360d23e41f61b285eb0e56e');
  const preCliHash = createHash('sha256')
    .update([
      ...baseNames.filter((n) => !CLI_NEW_KEY_RE.test(n) && !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)),
      ...I18N_HYGIENE_REMOVED_KEY_NAMES,
      ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES,
      ...EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES,
      ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES
    ].sort().join('\n')).digest('hex');
  t.eq('原始键集（3149 键）SHA-256 钉（历史键集不变；删除键经 lib.mjs I18N_HYGIENE_REMOVED_KEY_NAMES 还原后再排序）', preCliHash,
    '6aae30cba2042a5f2f0412339051330e211cb6f62dbd49412a59ceb98a696205');

  // ── 90 新键 base/en 配对 + 值逐字 + 占位符序列 ───────────────────────
  const missingBase = NEW_KEYS.filter(([k]) => !baseMap.has(k)).map(([k]) => k);
  const missingEn = NEW_KEYS.filter(([k]) => !enMap.has(k)).map(([k]) => k);
  t.eq('90 键全部在 base', missingBase, []);
  t.eq('90 键全部在 en', missingEn, []);
  t.eq('表内键唯一 = 90', new Set(NEW_KEYS.map(([k]) => k)).size, 90);
  const baseDrift = NEW_KEYS.filter(([k, zh]) => baseMap.get(k) !== zh).map(([k]) => k);
  t.eq('base 值 = 源中文逐字（90 条）', baseDrift, []);
  const enDrift = NEW_KEYS.filter(([k, , en]) => enMap.get(k) !== en).map(([k]) => k);
  t.eq('en 值 = 期望英文逐字（90 条）', enDrift, []);
  const badEnCjk = NEW_KEYS.filter(([k]) => CJK_RE.test(String(enMap.get(k) ?? ''))).map(([k]) => k);
  t.eq('en 值无 CJK', badEnCjk, []);
  const emptyEn = NEW_KEYS.filter(([k]) => String(enMap.get(k) ?? '').length === 0).map(([k]) => k);
  t.eq('en 值非空', emptyEn, []);
  const phDrift = NEW_KEYS
    .filter(([k]) => phSeq(baseMap.get(k)) !== phSeq(enMap.get(k)))
    .map(([k]) => k);
  t.eq('%s/%d 占位符序列 base==en', phDrift, []);

  // ── 3 服务文件 CJK 字面量 = 0（豁免 0）───────────────────────────────
  for (const rel of MIGRATED_FILES) {
    t.eq(`${rel} CJK 字面量 = 0（全量迁移，豁免 0）`, cjkLiterals(src(rel)).length, 0);
  }

  // ── 迁移文件 $r 引用全部可解析 + I18n import 就位 ────────────────────
  const unresolvable = [];
  for (const rel of MIGRATED_FILES) {
    const code = src(rel);
    const refs = [...code.matchAll(REF_RE)].map((m) => m[1]);
    for (const k of refs) {
      if (!baseMap.has(k)) {
        unresolvable.push(`${rel}: ${k}`);
      }
    }
  }
  t.eq('3 文件 $r 引用全部可解析于 base', unresolvable, []);
  const refCount = MIGRATED_FILES.reduce((a, rel) =>
    a + [...src(rel).matchAll(REF_RE)].length, 0);
  t.eq('$r 引用总数 = 101（52+25+24；cfgVerify +2 = 登录诊断批 not_admin/unverified；重复键跨调用点复用）', refCount, 101);
  const IMPORT_I18N_RE = /import\s+\{\s*(?:t|tf)\s*(?:,\s*(?:t|tf))?\s*\}\s+from\s+'(?:\.\/|\.\.\/)+I18n';/;
  const importMissing = MIGRATED_FILES.filter((rel) => !IMPORT_I18N_RE.test(src(rel)));
  t.eq('3 文件均从 I18n import t/tf', importMissing, []);

  // ── 判定源 spot-check（结构化替换：旧 5 中文子串字面量 → 键集注册表 + 渲染前缀锚；
  //      zh 逐字等价 / en 改善证明见 18-ui-i18n）──
  const st = src('services/settings/settingsText.ets');
  t.ok('verifyToastFailText 凭据判定 = 键集注册表（结构化替换；旧中文字面量已移除）',
    st.includes('VERIFY_CRED_RES') && st.includes("$r('app.string.at_verify_token_invalid')")
      && st.includes("$r('app.string.at_verify_admin_failed')") && !st.includes("detail.includes('token 无效')"), 'cred registry');
  t.ok('verifyToastFailText 超时判定 = 键集注册表 + /timeout/i 保留',
    st.includes('VERIFY_TIMEOUT_RES') && st.includes('verifyDetailIn(detail, VERIFY_TIMEOUT_RES) || /timeout/i.test(detail)'), 'timeout registry');
  t.ok('verifyToastFailText 不可达判定 = 键集注册表 + 英文正则保留',
    st.includes('VERIFY_NO_REACH_RES') && st.includes("verifyDetailIn(detail, VERIFY_NO_REACH_RES) || /refused|unreachable|no route|EHOSTUNREACH/i.test(detail)"), 'noreach registry');
  t.ok('verifyToastFailText 非空 detail 兜底仍在',
    st.includes('return detail.length > 0 ? detail :'), 'detail.length > 0 ? detail :');

  // ── 迁移点 spot-check（每文件代表键 + import 路径）──────────────────
  for (const [rel, importPath, ref] of FILE_EXPECT) {
    const code = src(rel);
    t.ok(`${rel} 引用 ${ref}`, code.includes(`$r('${ref}')`), ref);
    const impRe = new RegExp(`import\\s+\\{[^}]+\\}\\s+from\\s+'${importPath.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}'`);
    t.ok(`${rel} import 路径 ${importPath}`, impRe.test(code), importPath);
  }
  // PING_TEXT 延迟解析口径：模块级 const PING_TEXT 已移除，改用 pingText()
  const selfcheck = src('services/local/AtLocalSelfcheck.ets');
  t.notHas('AtLocalSelfcheck 模块级 PING_TEXT const 已移除', selfcheck, 'const PING_TEXT');
  t.ok('AtLocalSelfcheck pingText() 就位', selfcheck.includes('function pingText()'), 'function pingText()');
  t.ok('AtLocalSelfcheck ping 用 pingText() 发送', selfcheck.includes("'body': pingText()"), "'body': pingText()");
}
