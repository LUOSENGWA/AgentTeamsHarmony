/*
 * 安全/账密/导出/存储硬编码中文 i18n 化不变量
 * （仓内持久不变量；不绑定提交号 / git diff；可长期复跑）。
 *
 * 范围：9 服务文件
 *      services/AccountStore.ets（29 处）+ services/ConnectionStore.ets（8 处）
 *      + services/account-store/accountVault.ets（6）
 *      + services/connection-store/connectionVault.ets（1）
 *      + services/connection-store/connectionImport.ets（10）
 *      + services/local/cfgExportGate.ets（24）
 *      + services/local/config/cfgImportExport.ets（25 处 + L316 判定串随结构化修复移除）
 *      + services/security/CredentialVault.ets（19）
 *      + services/security/SecretBox.ets（8）
 *      → base/en string.json 各 +113 键；
 *        9 文件用户可见 CJK 字面量 → 0。
 *
 * 取值方案（Variant S）：服务层错误点 t($r('app.string.<key>')) /
 *        tf($r(...), args)（services/I18n.ets，initI18n 后生效）。
 *
 * 键命名：at_acct_*(24) / at_conn_*(19) / at_gate_(err_*|pw_min_len|shape_*)(23) /
 *         at_impex_*(20) / at_vault_*(19) / at_sec_*(8)。
 *
 * 豁免（22 处，不动）：ConnectionStore 10 hilog + 6 注释引号中文（含文件头块注释 L28）/
 *   accountProfile 2 hilog / AtDb 2 hilog / connectionWire 1 注释 / SecretBox 1 头块注释
 *   ——控制台输出与注释，不面向用户。
 *
 * 断言：
 *   总量/键集/SHA 钉：base/en 键集一致；安全/账密新键 = 113；
 *      此前 3407 键集（排序键 join '\n'）SHA-256 = da8872c8…（零删改零改名）；
 *      原始 3149 键集 SHA-256 = 6aae30cb…
 *   113 新键 base/en 配对 + base 值 = 源中文逐字 + en 值 = 期望英文（113 条内嵌）
 *      + en 无 CJK + %s/%d 占位符序列一致
 *   文件族 CJK 字符串字面量 = 豁免数（总计 22；逐文件见 EXEMPT_LITERALS）
 *   9 服务文件全部 $r('app.string.*') 引用可解析于 base string.json + I18n import 就位
 *   cfgImportExport 结构化修复：'上下文不可用' 字面量已移除 + ImportUnwrap.errorStatus
 *      + handleImport 判定用 errorStatus（旧判定串 indexOf('上下文不可用') ⇔ ctx 分支
 *      ⇔ errorStatus===500，zh 逐字一致、en 由恒 400 → 正确 500）
 *   迁移点 $r 引用 spot-check（每文件代表键 + import 行）
 */
import { src, readRepo, LOCAL_BACKEND_NEW_KEY_NAMES, SERVICES_NEW_KEY_NAMES, UI_NEW_KEY_NAMES, COMMON_NEW_KEY_NAMES, I18N_HYGIENE_REMOVED_KEY_NAMES, RESIDUAL_TEXT_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ACCOUNT_ADD_PAGE_NEW_KEY_NAMES, SETTINGS_READ_FAIL_NEW_KEY_NAMES, EXPORT_V4_NEW_KEY_NAMES, EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES, LOGIN_DIAG_NEW_KEY_NAMES, FILESYNC_DOCS_NEW_KEY_NAMES, LICENSES_PAGE_NEW_KEY_NAMES} from './lib.mjs';
import { createHash } from 'node:crypto';

const CJK_RE = /[\u4e00-\u9fff]/;
const CLI_NEW_KEY_RE = /^(at_ccli_field_(qwen_code|opencode|qoder)_|at_ccli_preset_(harmony|web|android|ios|embedded|gencode)(?:_|$)|at_ccli_warn_(qwen_code|opencode|qoder)$|at_ccli_section_)/;
const ACCOUNT_NEW_KEY_RE = /^(at_acct_|at_conn_(disk_|hydrate_fail|save_refused_unreadable|v1_migrate_fail|vault_write_fail|read_creds_fail|import_)|at_gate_(err_|pw_min_len|shape_)|at_impex_|at_vault_|at_sec_)/;
const SELFCHECK_NEW_KEY_RE = /^(at_self_|at_probe_|at_verify_)/;

const MIGRATED_FILES = [
  'services/AccountStore.ets',
  'services/ConnectionStore.ets',
  'services/account-store/accountVault.ets',
  'services/connection-store/connectionVault.ets',
  'services/connection-store/connectionImport.ets',
  'services/local/cfgExportGate.ets',
  'services/local/config/cfgImportExport.ets',
  'services/security/CredentialVault.ets',
  'services/security/SecretBox.ets'
];

// 豁免口径：CJK 字符串字面量数（代码 + 注释引号中文；同 CJK 扫描口径）
const EXEMPT_LITERALS = {
  'services/AccountStore.ets': 0,
  'services/ConnectionStore.ets': 16,
  'services/account-store/accountAuth.ets': 0,
  'services/account-store/accountProfile.ets': 2,
  'services/account-store/accountVault.ets': 0,
  'services/connection-store/connectionImport.ets': 0,
  'services/connection-store/connectionVault.ets': 0,
  'services/connection-store/connectionWire.ets': 1,
  'services/local/cfgExportGate.ets': 0,
  'services/local/config/cfgImportExport.ets': 0,
  'services/security/CredentialVault.ets': 0,
  'services/security/SecretBox.ets': 1,
  'services/db/AtDb.ets': 2
};

// 新增 113 键（name, base_zh, en）——与权威表逐字一致
const NEW_KEYS = [
['at_acct_repo_read_fail', '读取账号仓库失败：%s', 'Failed to read the account store: %s'],
  ['at_acct_v1_migrate_fail', '旧版账号凭据加密迁移失败（已保留旧数据，可重试）：%s', 'Legacy account credential encryption migration failed (old data kept, retryable): %s'],
  ['at_acct_repo_write_fail', '账号仓库写入失败（迁移未完成，旧数据保留）：%s', 'Failed to write the account store (migration incomplete, old data kept): %s'],
  ['at_acct_v1_clean_fail', '旧版明文账号文件清理失败（下次打开会重试清理）：%s', 'Failed to clean the legacy plaintext account file (cleanup will be retried on next launch): %s'],
  ['at_acct_sync_creds_fail', '同步当前账号凭据失败：%s', 'Failed to sync the current account\'s credentials: %s'],
  ['at_acct_ctx_unavailable', '应用上下文不可用', 'App context unavailable'],
  ['at_acct_not_found', '账号不存在或已被移除', 'The account does not exist or has already been removed'],
  ['at_acct_save_current_fail', '保存当前账号失败：%s', 'Failed to save the current account: %s'],
  ['at_acct_need_matrix_creds', '请先填写 Matrix 账号和密码', 'Please fill in the Matrix account and password first'],
  ['at_acct_need_entry_url', '请填写入口地址（http:// 或 https:// 开头）', 'Please provide an entry address (starting with http:// or https://)'],
  ['at_acct_login_reread_fail', '登录成功，但读取新连接失败；请关闭后重试切换账号', 'Login succeeded, but reading the new connection failed; close and retry switching accounts'],
  ['at_acct_login_save_fail', '登录成功，但保存账号失败；请重试或检查应用存储', 'Login succeeded, but saving the account failed; retry or check app storage'],
  ['at_acct_remove_current_denied', '当前账号不能移除，请先切换或退出', 'The current account cannot be removed; switch to another account or log out first'],
  ['at_acct_clean_creds_fail', '清理账号凭据失败：%s', 'Failed to clean up the account\'s credentials: %s'],
  ['at_acct_meta_write_fail', '账号元数据写入失败：%s', 'Failed to write the account metadata: %s'],
  ['at_acct_matrix_http_fail', 'Matrix 登录失败（HTTP %d）：%s', 'Matrix login failed (HTTP %d): %s'],
  ['at_acct_matrix_bad_json', 'Matrix 登录响应不是合法 JSON', 'The Matrix login response is not valid JSON'],
  ['at_acct_matrix_missing_fields', 'Matrix 登录响应缺少 user_id / access_token', 'The Matrix login response is missing user_id / access_token'],
  ['at_acct_read_matrix_token_fail', '读取账号 Matrix 令牌失败：%s', 'Failed to read the account\'s Matrix token: %s'],
  ['at_acct_matrix_token_missing', '账号凭据缺失（Matrix 令牌），请重新登录或重新添加该账号', 'Account credential missing (Matrix token); log in again or re-add the account'],
  ['at_acct_read_controller_token_fail', '读取账号 Controller 令牌失败：%s', 'Failed to read the account\'s Controller token: %s'],
  ['at_acct_read_admin_password_fail', '读取账号管理员密码失败：%s', 'Failed to read the account\'s admin password: %s'],
  ['at_acct_read_console_session_fail', '读取账号 Console 会话失败：%s', 'Failed to read the account\'s Console session: %s'],
  ['at_acct_read_addr_creds_fail', '读取账号按地址凭据失败（%s）：%s', 'Failed to read the account\'s per-address credential (%s): %s'],
  ['at_conn_disk_unreadable', '磁盘配置及其备份/文件镜像均不可读（文件可能损坏，可用导入强制恢复）', 'The on-disk config, its backup and file mirror are all unreadable (the file may be corrupted; an import can force recovery)'],
  ['at_conn_disk_bad_json', '磁盘配置不是合法 JSON（文件可能损坏）', 'The on-disk config is not valid JSON (the file may be corrupted)'],
  ['at_conn_disk_not_object', '磁盘配置不是 JSON 对象', 'The on-disk config is not a JSON object'],
  ['at_conn_hydrate_fail', '已保存的凭据读取失败（%s）——请重新登录或导入备份恢复', 'Failed to read the saved credential (%s) - log in again or restore from an import backup'],
  ['at_conn_disk_unparseable', '磁盘配置结构不可解析', 'The on-disk config structure cannot be parsed'],
  ['at_conn_save_refused_unreadable', '当前磁盘配置不可读——为防止默认值覆盖你的已保存配置，拒绝保存（可用导入强制恢复）', 'The current on-disk config is unreadable - to prevent defaults from overwriting your saved config, the save is refused (an import can force recovery)'],
  ['at_conn_v1_migrate_fail', '旧配置凭据加密迁移失败（已保留旧明文，可重试）：%s', 'Legacy config credential encryption migration failed (old plaintext kept, retryable): %s'],
  ['at_conn_vault_write_fail', '凭据加密存储失败（配置未写入，旧配置保持）：%s', 'Failed to store the credential encrypted (config not written, old config kept): %s'],
  ['at_conn_read_creds_fail', '读取凭据失败：%s', 'Failed to read the credential: %s'],
  ['at_conn_import_bad_json', '不是合法 JSON', 'Not valid JSON'],
  ['at_conn_import_top_not_object', '配置顶层必须是 JSON 对象', 'The top level of the config must be a JSON object'],
  ['at_conn_import_cfg_not_object', 'config 键应为 JSON 对象', 'The config key should be a JSON object'],
  ['at_conn_import_type_array', '%s 应为 Array，实际 %s', '%s should be an Array, but is %s'],
  ['at_conn_import_type_string', '%s 应为 string，实际 %s', '%s should be a string, but is %s'],
  ['at_conn_import_type_calm', 'console_calm 应为 boolean，实际 %s', 'console_calm should be a boolean, but is %s'],
  ['at_conn_import_type_object', '%s 应为 object，实际 %s', '%s should be an object, but is %s'],
  ['at_conn_import_type_savems', 'configSavedAtMs 应为 number，实际 %s', 'configSavedAtMs should be a number, but is %s'],
  ['at_conn_import_no_known_keys', '未识别任何配置键（顶层应是配置对象本身——即「导出完整配置（含凭据）」的原文，不是包裹结构）', 'No config key recognized (the top level should be the config object itself - i.e. the plain text of "Export full config (with credentials)", not a wrapper)'],
  ['at_conn_import_redacted_found', '检测到脱敏占位符 "***"（%s）——误贴了脱敏导出？请改用「导出完整配置（含凭据）」', 'Redacted placeholder "***" detected (%s) - did you paste a redacted export? Use "Export full config (with credentials)" instead'],
  ['at_gate_err_bad_hex', 'hex 格式异常', 'Invalid hex format'],
  ['at_gate_err_gcm_tag', 'AES-GCM 加密未产出认证标签', 'AES-GCM encryption did not produce an authentication tag'],
  ['at_gate_err_ct_len', '密文长度异常', 'The ciphertext length is invalid'],
  ['at_gate_pw_min_len', '导出密码至少 8 位', 'The export password must be at least 8 characters'],
  ['at_impex_ctx_unavailable', '连接存储上下文不可用（应用未就绪）', 'Connection storage context unavailable (app not ready)'],
  ['at_impex_read_unavailable', '配置文件暂不可读（挂载层繁忙或文件瞬时异常）——请重试', 'The config file is temporarily unreadable (mount layer busy or transient file fault) - please retry'],
  ['at_impex_encrypt_fail', '导出加密失败：%s', 'Export encryption failed: %s'],
  ['at_impex_type_array', '%s 应为 Array，实际 %s', '%s should be an Array, but is %s'],
  ['at_impex_type_string', '%s 应为 string，实际 %s', '%s should be a string, but is %s'],
  ['at_impex_type_calm', 'console_calm 应为 boolean，实际 %s', 'console_calm should be a boolean, but is %s'],
  ['at_impex_type_object', '%s 应为 object，实际 %s', '%s should be an object, but is %s'],
  ['at_impex_no_known_keys', '未识别任何配置键（顶层应是配置对象本身——即「导出配置（含凭据）」的原文，不是包裹结构）', 'No config key recognized (the top level should be the config object itself - i.e. the plain text of "Export config (with credentials)", not a wrapper)'],
  ['at_impex_redacted_found', '检测到脱敏占位符 "***"（%s）——误贴了脱敏导出？请改用「导出配置（含凭据）」', 'Redacted placeholder "***" detected (%s) - did you paste a redacted export? Use "Export config (with credentials)" instead'],
  ['at_impex_bad_request_json', '导入失败：请求体不是合法 JSON', 'Import failed: the request body is not valid JSON'],
  ['at_impex_top_not_object', '导入失败：配置顶层必须是 JSON 对象', 'Import failed: the top level of the config must be a JSON object'],
  ['at_impex_decrypt_fail', '导入失败：%s', 'Import failed: %s'],
  ['at_impex_decrypted_bad_json', '导入失败：解密后的配置不是合法 JSON', 'Import failed: the decrypted config is not valid JSON'],
  ['at_impex_decrypted_not_object', '导入失败：解密后的配置顶层必须是 JSON 对象', 'Import failed: the top level of the decrypted config must be a JSON object'],
  ['at_impex_shape_fail', '导入失败：%s', 'Import failed: %s'],
  ['at_impex_parse_fail', '导入失败：配置字段解析失败', 'Import failed: parsing the config fields failed'],
  ['at_impex_write_fail', '配置导入失败（磁盘写入问题）：%s', 'Config import failed (disk write problem): %s'],
  ['at_vault_bad_hex', '密文格式异常（非 hex）', 'Malformed ciphertext (not hex)'],
  ['at_vault_hex_parse_fail', '密文格式异常（hex 解析失败）', 'Malformed ciphertext (hex parsing failed)'],
  ['at_vault_ctx_unavailable', '凭据加密存储上下文不可用（应用未就绪）', 'Credential encryption storage context unavailable (app not ready)'],
  ['at_vault_huks_read_fail', '读取 HUKS 密文存储失败：%s', 'Failed to read the HUKS ciphertext store: %s'],
  ['at_vault_huks_write_fail', '写入 HUKS 密文存储失败：%s', 'Failed to write the HUKS ciphertext store: %s'],
  ['at_vault_gcm_enc_empty', 'HUKS AES-GCM 加密输出为空或格式异常', 'HUKS AES-GCM encryption output is empty or malformed'],
  ['at_vault_ct_len', 'HUKS 密文长度异常', 'The HUKS ciphertext length is invalid'],
  ['at_vault_gcm_dec_empty', 'HUKS AES-GCM 解密输出为空', 'HUKS AES-GCM decryption output is empty'],
  ['at_vault_alias_empty', '凭据别名为空', 'The credential alias is empty'],
  ['at_vault_alias_too_long', '凭据别名超长（%d > %d 字节）', 'Credential alias too long (%d > %d bytes)'],
  ['at_vault_put_huks_fail', '凭据加密存储失败（HUKS）：%s', 'Failed to store the credential encrypted (HUKS): %s'],
  ['at_vault_put_both_fail', '凭据加密存储失败（ASSET: %s；HUKS: %s）', 'Failed to store the credential encrypted (ASSET: %s; HUKS: %s)'],
  ['at_vault_get_both_fail', '凭据读取失败（HUKS: %s；ASSET: %s）', 'Failed to read the credential (HUKS: %s; ASSET: %s)'],
  ['at_vault_get_asset_fail', '凭据读取失败（ASSET）：%s', 'Failed to read the credential (ASSET): %s'],
  ['at_vault_get_huks_fail', '凭据读取失败（HUKS）：%s', 'Failed to read the credential (HUKS): %s'],
  ['at_vault_has_both_fail', '凭据检查失败（HUKS: %s；ASSET: %s）', 'Failed to check the credential (HUKS: %s; ASSET: %s)'],
  ['at_vault_has_asset_fail', '凭据检查失败（ASSET）：%s', 'Failed to check the credential (ASSET): %s'],
  ['at_vault_has_huks_fail', '凭据检查失败（HUKS）：%s', 'Failed to check the credential (HUKS): %s'],
  ['at_vault_remove_huks_fail', '凭据删除失败（HUKS）：%s', 'Failed to delete the credential (HUKS): %s'],
  ['at_sec_bad_hex', '密文格式异常（非 hex）', 'Malformed ciphertext (not hex)'],
  ['at_sec_hex_parse_fail', '密文格式异常（hex 解析失败）', 'Malformed ciphertext (hex parsing failed)'],
  ['at_sec_gcm_enc_empty', 'HUKS AES-GCM 加密输出为空或格式异常', 'HUKS AES-GCM encryption output is empty or malformed'],
  ['at_sec_ct_len', 'HUKS 密文长度异常', 'The HUKS ciphertext length is invalid'],
  ['at_sec_gcm_dec_empty', 'HUKS AES-GCM 解密输出为空', 'HUKS AES-GCM decryption output is empty'],
  ['at_sec_seal_fail', '敏感内容加密失败：%s', 'Failed to encrypt the sensitive content: %s'],
  ['at_sec_prefix_missing', '密文格式不符（缺少 sb1: 版本前缀）', 'Malformed ciphertext (missing the sb1: version prefix)'],
  ['at_sec_open_fail', '敏感内容解密失败：%s', 'Failed to decrypt the sensitive content: %s'],
];

// 每文件：I18n import 相对路径 + 代表性 $r 引用键
const FILE_EXPECT = [
  ['services/AccountStore.ets', "./I18n", 'app.string.at_acct_ctx_unavailable'],
  ['services/ConnectionStore.ets', "./I18n", 'app.string.at_conn_disk_unreadable'],
  ['services/account-store/accountVault.ets', "../I18n", 'app.string.at_acct_matrix_token_missing'],
  ['services/connection-store/connectionVault.ets', "../I18n", 'app.string.at_conn_read_creds_fail'],
  ['services/connection-store/connectionImport.ets', "../I18n", 'app.string.at_conn_import_bad_json'],
  ['services/local/cfgExportGate.ets', "../I18n", 'app.string.at_gate_pw_min_len'],
  // at_impex_pw_wrong 随持久门退役删除 → 代表键改 at_impex_legacy_format（旧格式拒绝提示）
  ['services/local/config/cfgImportExport.ets', "../../I18n", 'app.string.at_impex_legacy_format'],
  ['services/security/CredentialVault.ets', "../I18n", 'app.string.at_vault_alias_too_long'],
  ['services/security/SecretBox.ets', "../I18n", 'app.string.at_sec_seal_fail']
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
  const r32Keys = baseNames.filter((n) => ACCOUNT_NEW_KEY_RE.test(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n)); // 新增 at_impex_* 2 键与安全/账密前缀正则重叠，排除
  t.eq('安全/账密新增键数 = 94', r32Keys.length, 94);
  const r31Keys = baseNames.filter((n) => CLI_NEW_KEY_RE.test(n));
  t.eq('CLI 键仍在 = 258', r31Keys.length, 258);
  // 此前键集钉还原用 39 键子集（61 被删键中 22 个属安全/账密代，此前键集不含）
  const preAccountHash = createHash('sha256').update([...baseNames.filter((n) => !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort().join('\n')).digest('hex');
  t.eq('此前键集（3407 键）SHA-256 钉（历史键集不变；删除键经 lib.mjs I18N_HYGIENE_REMOVED_KEY_NAMES 还原后再排序）', preAccountHash,
    'da8872c88f778247df8521bd4e1930374bf4be94b360d23e41f61b285eb0e56e');
  const preCliHash = createHash('sha256')
    .update([...baseNames.filter((n) => !CLI_NEW_KEY_RE.test(n) && !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort().join('\n')).digest('hex');
  t.eq('原始键集（3149 键）SHA-256 钉（历史键集不变；删除键经 lib.mjs I18N_HYGIENE_REMOVED_KEY_NAMES 还原后再排序）', preCliHash,
    '6aae30cba2042a5f2f0412339051330e211cb6f62dbd49412a59ceb98a696205');

  // ── 91 键 base/en 配对 + 值逐字 + 占位符序列 ──
  const missingBase = NEW_KEYS.filter(([k]) => !baseMap.has(k)).map(([k]) => k);
  const missingEn = NEW_KEYS.filter(([k]) => !enMap.has(k)).map(([k]) => k);
  t.eq('91 键全部在 base', missingBase, []);
  t.eq('91 键全部在 en', missingEn, []);
  t.eq('表内键唯一 = 91', new Set(NEW_KEYS.map(([k]) => k)).size, 91);
  const baseDrift = NEW_KEYS.filter(([k, zh]) => baseMap.get(k) !== zh).map(([k]) => k);
  t.eq('base 值 = 源中文逐字（91 条）', baseDrift, []);
  const enDrift = NEW_KEYS.filter(([k, , en]) => enMap.get(k) !== en).map(([k]) => k);
  t.eq('en 值 = 期望英文逐字（91 条）', enDrift, []);
  const badEnCjk = NEW_KEYS.filter(([k]) => CJK_RE.test(String(enMap.get(k) ?? ''))).map(([k]) => k);
  t.eq('en 值无 CJK', badEnCjk, []);
  const emptyEn = NEW_KEYS.filter(([k]) => String(enMap.get(k) ?? '').length === 0).map(([k]) => k);
  t.eq('en 值非空', emptyEn, []);
  const phDrift = NEW_KEYS
    .filter(([k]) => phSeq(baseMap.get(k)) !== phSeq(enMap.get(k)))
    .map(([k]) => k);
  t.eq('%s/%d 占位符序列 base==en', phDrift, []);

  // ── 文件族 CJK 字面量 = 豁免数（总计 22）────────────────────────────
  const totalExempt = Object.values(EXEMPT_LITERALS).reduce((a, b) => a + b, 0);
  t.eq('豁免总数 = 22', totalExempt, 22);
  for (const [rel, expected] of Object.entries(EXEMPT_LITERALS)) {
    const got = cjkLiterals(src(rel)).length;
    t.eq(`${rel} CJK 字面量 = ${expected}`, got, expected);
  }

  // ── 迁移文件 $r 引用全部可解析 + I18n import 就位 ───────────────────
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
  t.eq('9 文件 $r 引用全部可解析于 base', unresolvable, []);
  const refCount = MIGRATED_FILES.reduce((a, rel) =>
    a + [...src(rel).matchAll(REF_RE)].length, 0);
  t.eq('$r 引用总数 = 123（30+8+6+1+10+19+22+19+8；AccountStore +1 = 登录失败 all-fail 文案；cfgExportGate 19 / cfgImportExport 22）', refCount, 123);
  const IMPORT_I18N_RE = /import\s+\{\s*(?:t|tf)\s*(?:,\s*(?:t|tf))?\s*\}\s+from\s+'(?:\.\/|\.\.\/)+I18n';/;
  const importMissing = MIGRATED_FILES.filter((rel) => !IMPORT_I18N_RE.test(src(rel)));
  t.eq('9 文件均从 I18n import t/tf', importMissing, []);

  // ── cfgImportExport 结构化修复（L316 判定源）────────────────────────
  const impex = src('services/local/config/cfgImportExport.ets');
  t.eq('无「上下文不可用」字符串字面量残留（注释说明除外）',
    cjkLiterals(impex).filter((s) => s.includes('上下文不可用')), []);
  t.hasAll('ImportUnwrap.errorStatus 结构', impex, [
    'errorStatus: number;',
    'errorStatus = 500',
    'unwrapped.errorStatus > 0 ? unwrapped.errorStatus : 400'
  ]);
  t.notHas('旧判定串 indexOf 已移除', impex, "indexOf('上下文不可用')");

  // ── 迁移点 spot-check（每文件代表键 + import 路径）──────────────────
  for (const [rel, importPath, ref] of FILE_EXPECT) {
    const code = src(rel);
    t.ok(`${rel} 引用 ${ref}`, code.includes(`$r('${ref}')`), ref);
    // import { t[, tf] } from '<path>'（connectionVault 只用 tf）——钉 import...from 子句
    const impRe = new RegExp(`import\\s+\\{[^}]+\\}\\s+from\\s+'${importPath.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}'`);
    t.ok(`${rel} import 路径 ${importPath}`, impRe.test(code), importPath);
  }
}
