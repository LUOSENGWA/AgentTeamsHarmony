/*
 * 本地插件 · 配置域 · 导出与导入（改为每次导出密码
 * 自包含 v4 信封，持久门 export_key.json 全链删除）
 *
 * 现行方案（取代旧持久门方案）：
 *   - GET  /config/export（导出密码放私有 header，仅进程内本地派发）→ **v4 自包含信封**
 *     `{v:4,alg:'AES-256-GCM',salt,iter,wrappedKey,iv,ct}`：密码 PBKDF2-SHA256→KEK 包裹
 *     本次随机 CEK；文件自包含 salt/iter/wrappedKey，密码不落盘；导出文件不含明文凭据。
 *     密码缺失/低于最短长度 → 400 可读错误。
 *   - POST /config/import（同 header）：
 *       v4 自包含信封：解密 → schema 校验 → 备份旧值 → 覆盖保存；
 *       其余一切对象（v3/v2/v1/裸配置）→ 旧版格式不再支持，400 可读错误（零落盘）。
 *     导入落盘走 saveConnection：凭据进 CredentialVault，wire 落盘为 `***`（不再明文）。
 *   密码错/密文被篡改/形状不符/旧格式 → 明确 4xx 错误，不落盘。
 */
import { AtConnection, connectionFromWire, connectionScopeKey, emptyConnection, loadConnection, saveConnection, toWire } from '../../ConnectionStore';
import { AtResp, errorResp, getCoreContext, jsonOk } from '../AtLocalCore';
import { syncRestart } from '../SyncEngine';
import { invalidateDataCaches } from '../AtLocalTeams';
import { errMsg } from '../../ErrorText';
import { t, tf } from '../../I18n';
import { isObj, wireStr } from './cfgTypes';
import { configView } from './cfgAddress';
import {
  EXPORT_ENVELOPE_V,
  EXPORT_PW_HEADER,
  EXPORT_PW_MIN_LEN,
  buildSelfContainedEnvelope,
  decryptSelfContainedEnvelope
} from '../cfgExportGate';

// 从本地派发 headers 取导出密码（大小写不敏感；只进内存/不进日志）
function exportPasswordOf(headers: Record<string, string> | null): string {
  if (headers === null) {
    return '';
  }
  const want: string = EXPORT_PW_HEADER.toLowerCase();
  const keys: string[] = Object.keys(headers);
  for (const k of keys) {
    if (k.toLowerCase() === want) {
      const v: string = headers[k];
      return typeof v === 'string' ? v : '';
    }
  }
  return '';
}

// ── GET /config/export（v4 自包含信封：仅密文；每次导出单独设密码，密码不落盘）──

export async function handleExport(headers: Record<string, string> | null = null): Promise<AtResp> {
  // 密码是本次导出的唯一密钥材料：缺失/过短 = 输入错 → 400（不落盘、不做部分加密）
  const pw: string = exportPasswordOf(headers);
  if (pw.length < EXPORT_PW_MIN_LEN) {
    return errorResp(400, t($r('app.string.at_impex_export_pw_missing')));
  }
  const ctx = getCoreContext();
  if (ctx === null) {
    return errorResp(500, t($r('app.string.at_impex_ctx_unavailable')));
  }
  let conn: AtConnection | null = null;
  try {
    conn = await loadConnection(ctx);
  } catch (e) {
    return errorResp(503, t($r('app.string.at_impex_read_unavailable')));
  }
  const c: AtConnection = conn !== null ? conn : emptyConnection();
  // 加密前内存态是完整 wire（含真值凭据，来自 vault）；外层 AES-256-GCM 密文落文件，
  // 明文凭据绝不进入导出文件。空配置也导出（与既有语义一致）。
  let envText: string;
  try {
    envText = await buildSelfContainedEnvelope(pw, JSON.stringify(toWire(c)));
  } catch (e) {
    return errorResp(400, tf($r('app.string.at_impex_encrypt_fail'), errMsg(e as Error)));
  }
  return { responseCode: 200, result: envText, contentType: 'application/json' };
}

// ── POST /config/import（导出密码校验 → v4 自包含信封解密 → 校验 → 备份 → 覆盖）──

// 导入 schema 校验（插件 _validate_config_shape 口径）
function findRedactedEntryErrors(entries: Object | undefined, where: string): string[] {
  const bad: string[] = [];
  if (!Array.isArray(entries)) {
    return bad;
  }
  const arr: Object[] = entries as Object[];
  for (let i = 0; i < arr.length; i++) {
    if (!isObj(arr[i])) {
      continue;
    }
    const auth: Object | undefined = (arr[i] as Record<string, Object>)['auth'];
    if (!isObj(auth)) {
      continue;
    }
    const ar: Record<string, Object> = auth as Record<string, Object>;
    if (ar['password'] === '***') {
      bad.push(`${where}[${i}].auth.password`);
    }
    if (ar['token'] === '***') {
      bad.push(`${where}[${i}].auth.token`);
    }
  }
  return bad;
}

function findRedactedPlaceholders(data: Record<string, Object>): string[] {
  const bad: string[] = [];
  for (const k of ['controller_token', 'admin_password', 'console_session']) {
    if (wireStr(data[k]) === '***') {
      bad.push(k);
    }
  }
  if (isObj(data['matrix']) &&
    wireStr((data['matrix'] as Record<string, Object>)['access_token']) === '***') {
    bad.push('matrix.access_token');
  }
  for (const k of ['matrix_homeservers', 'controller_urls', 'gateway_admin_urls']) {
    for (const s of findRedactedEntryErrors(data[k], k)) {
      bad.push(s);
    }
  }
  if (isObj(data['sglang'])) {
    for (const s of findRedactedEntryErrors((data['sglang'] as Record<string, Object>)['urls'], 'sglang.urls')) {
      bad.push(s);
    }
  }
  // 统一入口每入口鉴权（basic.password / bearer.token）不得是脱敏占位符
  for (const k of ['entry_auth_lan', 'entry_auth_wan']) {
    if (isObj(data[k])) {
      const ar: Record<string, Object> = data[k] as Record<string, Object>;
      if (ar['password'] === '***') {
        bad.push(`${k}.password`);
      }
      if (ar['token'] === '***') {
        bad.push(`${k}.token`);
      }
    }
  }
  return bad;
}

function typeLabel(v: Object): string {
  if (Array.isArray(v)) {
    return 'Array';
  }
  if (v === null || v === undefined) {
    return 'null';
  }
  return typeof v;
}

function validateImportShape(data: Record<string, Object>): string[] {
  const errors: string[] = [];
  for (const k of ['matrix_homeservers', 'controller_urls', 'gateway_admin_urls']) {
    const v: Object | undefined = data[k];
    if (v !== undefined && v !== null && !Array.isArray(v)) {
      errors.push(tf($r('app.string.at_impex_type_array'), k, typeLabel(v)));
    }
  }
  for (const k of ['controller_token', 'admin_username', 'admin_password', 'gateway_admin_url',
    'console_session', 'address_mode', 'console_effects',
    'entry_url', 'entry_url_wan', 'config_schema']) {
    const v: Object | undefined = data[k];
    if (v !== undefined && v !== null && typeof v !== 'string') {
      errors.push(tf($r('app.string.at_impex_type_string'), k, typeLabel(v)));
    }
  }
  const calm: Object | undefined = data['console_calm'];
  if (calm !== undefined && calm !== null && typeof calm !== 'boolean') {
    errors.push(tf($r('app.string.at_impex_type_calm'), typeLabel(calm)));
  }
  for (const k of ['sglang', 'matrix', 'entry_auth_lan', 'entry_auth_wan']) {
    const v: Object | undefined = data[k];
    if (v !== undefined && v !== null && !isObj(v)) {
      errors.push(tf($r('app.string.at_impex_type_object'), k, typeLabel(v)));
    }
  }
  const allKeys: string[] = ['matrix_homeservers', 'controller_urls', 'gateway_admin_urls',
    'controller_token', 'admin_username', 'admin_password', 'gateway_admin_url',
    'console_session', 'address_mode', 'console_effects', 'console_calm', 'sglang', 'matrix',
    'entry_url', 'entry_url_wan', 'entry_auth_lan', 'entry_auth_wan', 'config_schema'];
  let anyKnown: boolean = false;
  for (const k of allKeys) {
    if (data[k] !== undefined) {
      anyKnown = true;
      break;
    }
  }
  if (!anyKnown) {
    errors.push(t($r('app.string.at_impex_no_known_keys')));
  }
  const red: string[] = findRedactedPlaceholders(data);
  if (red.length > 0) {
    const shown: string[] = [];
    for (let i = 0; i < Math.min(5, red.length); i++) {
      shown.push(red[i]);
    }
    errors.push(tf($r('app.string.at_impex_redacted_found'), shown.join(', ')));
  }
  return errors;
}

// 解析导入体 → 配置对象（v4 自包含信封解密；其余旧格式在入口拒绝）；返回 {data} 或 {error}
// errorStatus：结构化错误码——旧版靠 error 文案子串「上下文不可用」
// 判定 500 vs 400（i18n 化后文案随语言变化、判定失效）；改为在 ctx===null 分支直接置 500，
// 其余失败分支保持 0（→ 400）。等价性：旧判定串「上下文不可用」仅出现在 ctx 分支文案中，
// 故 indexOf>=0 ⇔ ctx 分支 ⇔ errorStatus===500（zh 行为逐字一致；en 旧行为恒 400，改后正确 500）。
interface ImportUnwrap {
  data: Record<string, Object> | null;
  error: string;
  errorStatus: number;
}

async function unwrapImportBody(body: string, headers: Record<string, string> | null): Promise<ImportUnwrap> {
  const out: ImportUnwrap = { data: null, error: '', errorStatus: 0 };
  const ctx = getCoreContext();
  if (ctx === null) {
    out.error = t($r('app.string.at_impex_ctx_unavailable'));
    out.errorStatus = 500;
    return out;
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(body) as Object;
  } catch (e) {
    out.error = t($r('app.string.at_impex_bad_request_json'));
    return out;
  }
  if (!isObj(parsed)) {
    out.error = t($r('app.string.at_impex_top_not_object'));
    return out;
  }
  const rec: Record<string, Object> = parsed as Record<string, Object>;
  const pw: string = exportPasswordOf(headers);
  const v: Object | undefined = rec['v'];
  // ① v4 自包含信封：导出密码 → KEK 解包 CEK → AES-256-GCM 解密（tag 校验失败/错密码/
  //    篡改/形状不符 → 400）
  if (v === EXPORT_ENVELOPE_V) {
    if (pw.length === 0) {
      out.error = t($r('app.string.at_impex_import_pw_missing'));
      return out;
    }
    let plain: string;
    try {
      plain = await decryptSelfContainedEnvelope(pw, body);
    } catch (e) {
      out.error = tf($r('app.string.at_impex_decrypt_fail'), errMsg(e as Error));
      return out;
    }
    let dp: Object;
    try {
      dp = JSON.parse(plain) as Object;
    } catch (e) {
      out.error = t($r('app.string.at_impex_decrypted_bad_json'));
      return out;
    }
    if (!isObj(dp)) {
      out.error = t($r('app.string.at_impex_decrypted_not_object'));
      return out;
    }
    out.data = dp as Record<string, Object>;
    return out;
  }
  // ② 其余一切对象（v3/v2/v1/裸配置）：旧版导出格式不再支持 → 可读错误（零落盘），
  //    提示用新版 App 重新导出
  out.error = t($r('app.string.at_impex_legacy_format'));
  return out;
}

export async function handleImport(body: string,
  headers: Record<string, string> | null = null): Promise<AtResp> {
  const unwrapped: ImportUnwrap = await unwrapImportBody(body, headers);
  if (unwrapped.data === null) {
    // 密码缺失/密码错/密文篡改/形状错/旧格式：400（可读原因；零落盘）；ctx 不可用：500
    const code: number = unwrapped.errorStatus > 0 ? unwrapped.errorStatus : 400;
    return errorResp(code, unwrapped.error);
  }
  const data: Record<string, Object> = unwrapped.data;
  const errors: string[] = validateImportShape(data);
  if (errors.length > 0) {
    return errorResp(400, tf($r('app.string.at_impex_shape_fail'), errors.join('；')));
  }
  const ctx = getCoreContext();
  if (ctx === null) {
    return errorResp(500, t($r('app.string.at_impex_ctx_unavailable')));
  }
  let prev: AtConnection | null = null;
  try {
    prev = await loadConnection(ctx);
  } catch (e) {
    // 当前配置不可读 → 导入正是恢复路径（插件 import 直写 save_config 同语义），
    // 继续覆盖；旧 raw 仍由 saveConnection 留备份键
    prev = null;
  }
  const imported: AtConnection | null = connectionFromWire(data);
  if (imported === null) {
    return errorResp(400, t($r('app.string.at_impex_parse_fail')));
  }
  try {
    // saveConnection 先把旧值写入备份键（覆盖前恢复点）再覆盖；凭据进 vault、wire 落 `***`。
    // 与插件「先备份再覆盖、备份失败即中止」同契约；
    // bypassGuard=true：显式恢复动作豁免读失败检查（wipe 链的出口）
    await saveConnection(ctx, imported, true);
  } catch (e) {
    return errorResp(500, tf($r('app.string.at_impex_write_fail'), errMsg(e as Error)));
  }
  // 账号或连接（地址集）变更 = 同步域整体重启；账号级内存态清理由
  // ConnectionStore.saveConnection → AccountScope 统一完成。
  const scopeChanged: boolean = connectionScopeKey(prev) !== connectionScopeKey(imported);
  if (scopeChanged) {
    invalidateDataCaches('config.import');
    syncRestart('config.import');
  }
  const resp: Record<string, Object> = {};
  resp['ok'] = true;
  // 身份变更 = 同步自动重启（应用内保存即广播）→ 无需刷页；否则建议刷新确认
  resp['restart'] = scopeChanged ? 'none' : 'page';
  resp['config'] = configView(imported, 'ok');
  return jsonOk(resp);
}
