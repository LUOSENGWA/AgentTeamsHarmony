/*
 * 连接持久化 —— 配置导入预校验。
 *
 * 域划分：导入 JSON 文本 schema 预校验（页面级第一道门；最终落盘门仍是本地路由的
 *   shape 校验，两表同源）：parse → 顶层对象 → {"config":{...}} 包裹拆包（与本地路由/
 *   插件同口径，仅当包裹独占顶层键时拆）→ 键类型表（IMPORT_LIST_KEYS/IMPORT_STR_KEYS/
 *   IMPORT_OBJ_KEYS，对齐插件 _validate_config_shape：关键键类型 + 至少一个已知键 +
 *   无 "***" 脱敏占位符 + configSavedAtMs 版本标记）→ 占位符扫描（导入 = 整盘替换，
 *   无「*** 继承旧值」合并语义——占位符落盘会顶掉真凭据，故拒收）。
 * 纯函数零 IO：页面在触发导入前调用（失败不产生任何写盘/网络动作）。
 * 无外部依赖（只用 JSON.parse + 本文件常量表）。
 */
import { t, tf } from '../I18n';

// ── 导入预校验（页面级第一道门；最终落盘门仍是本地路由的 shape 校验，两表同源）──
// 口径对齐插件 _validate_config_shape：关键键类型 + 至少一个已知键 + 无 "***" 脱敏占位符。
// 额外检查版本/时间戳元数据键 configSavedAtMs（epoch ms，number）：wire 形状与插件逐字段
// 对齐、无独立 version 键，configSavedAtMs 是本端导出写入的版本标记，非 number = 非本形状。
// 返回错误列表（空 = 通过）；页面直接作为导入失败原因展示，校验失败零落盘。
const IMPORT_LIST_KEYS: string[] = ['matrix_homeservers', 'controller_urls', 'gateway_admin_urls'];

const IMPORT_STR_KEYS: string[] = ['controller_token', 'admin_username', 'admin_password',
  'gateway_admin_url', 'console_session', 'address_mode', 'console_effects',
  'entry_url', 'entry_url_wan', 'config_schema'];

const IMPORT_OBJ_KEYS: string[] = ['sglang', 'matrix', 'entry_auth_lan', 'entry_auth_wan'];

const IMPORT_KNOWN_KEYS: string[] = [
  'matrix_homeservers', 'controller_urls', 'gateway_admin_urls', 'controller_token',
  'admin_username', 'admin_password', 'gateway_admin_url', 'console_session',
  'address_mode', 'console_effects', 'console_calm', 'sglang', 'matrix',
  'entry_url', 'entry_url_wan', 'entry_auth_lan', 'entry_auth_wan', 'config_schema'
];

function importTypeLabel(v: Object): string {
  if (Array.isArray(v)) {
    return 'Array';
  }
  if (v === null || v === undefined) {
    return 'null';
  }
  return typeof v;
}

function importRedactedEntries(entries: Object | undefined, where: string): string[] {
  const bad: string[] = [];
  if (!Array.isArray(entries)) {
    return bad;
  }
  const arr: Object[] = entries as Object[];
  for (let i = 0; i < arr.length; i++) {
    if (arr[i] === null || arr[i] === undefined || typeof arr[i] !== 'object' || Array.isArray(arr[i])) {
      continue;
    }
    const auth: Object | undefined = (arr[i] as Record<string, Object>)['auth'];
    if (auth === null || auth === undefined || typeof auth !== 'object' || Array.isArray(auth)) {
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

// 脱敏占位符检测（导入 = 整盘替换，无「*** 继承旧值」合并语义——占位符落盘会顶掉真凭据）
function importRedactedTop(data: Record<string, Object>): string[] {
  const bad: string[] = [];
  for (const k of ['controller_token', 'admin_password', 'console_session']) {
    const v: Object | undefined = data[k];
    if (typeof v === 'string' && (v as string) === '***') {
      bad.push(k);
    }
  }
  const m: Object | undefined = data['matrix'];
  if (m !== null && m !== undefined && typeof m === 'object' && !Array.isArray(m)) {
    const at: Object | undefined = (m as Record<string, Object>)['access_token'];
    if (typeof at === 'string' && (at as string) === '***') {
      bad.push('matrix.access_token');
    }
  }
  for (const k of IMPORT_LIST_KEYS) {
    const list: string[] = importRedactedEntries(data[k], k);
    for (const s of list) {
      bad.push(s);
    }
  }
  const sg: Object | undefined = data['sglang'];
  if (sg !== null && sg !== undefined && typeof sg === 'object' && !Array.isArray(sg)) {
    const list: string[] = importRedactedEntries((sg as Record<string, Object>)['urls'], 'sglang.urls');
    for (const s of list) {
      bad.push(s);
    }
  }
  // 统一入口每入口鉴权里的 `***`（导入需真值；入口鉴权无「继承旧值」合并语义）
  for (const k of ['entry_auth_lan', 'entry_auth_wan']) {
    const auth: Object | undefined = data[k];
    if (auth !== null && auth !== undefined && typeof auth === 'object' && !Array.isArray(auth)) {
      const ar: Record<string, Object> = auth as Record<string, Object>;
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

// 导入 JSON 文本 schema 预校验：parse → 顶层对象 → {"config":{...}} 包裹拆包（与本地路由/
// 插件同口径，仅当包裹独占顶层键时拆）→ 键类型表 → 至少一个已知键 → 占位符。
// 纯函数零 IO，页面在触发导入前调用（失败不产生任何写盘/网络动作）。
export function validateConfigImportText(text: string): string[] {
  const errors: string[] = [];
  let parsed: Object;
  try {
    parsed = JSON.parse(text) as Object;
  } catch (e) {
    errors.push(t($r('app.string.at_conn_import_bad_json')));
    return errors;
  }
  if (parsed === null || parsed === undefined || typeof parsed !== 'object' || Array.isArray(parsed)) {
    errors.push(t($r('app.string.at_conn_import_top_not_object')));
    return errors;
  }
  let data: Record<string, Object> = parsed as Record<string, Object>;
  const topKeys: string[] = Object.keys(data);
  if (topKeys.length === 1 && topKeys[0] === 'config') {
    const inner: Object | undefined = data['config'];
    if (inner === null || inner === undefined || typeof inner !== 'object' || Array.isArray(inner)) {
      errors.push(t($r('app.string.at_conn_import_cfg_not_object')));
      return errors;
    }
    data = inner as Record<string, Object>;
  }
  for (const k of IMPORT_LIST_KEYS) {
    const v: Object | undefined = data[k];
    if (v !== undefined && v !== null && !Array.isArray(v)) {
      errors.push(tf($r('app.string.at_conn_import_type_array'), k, importTypeLabel(v)));
    }
  }
  for (const k of IMPORT_STR_KEYS) {
    const v: Object | undefined = data[k];
    if (v !== undefined && v !== null && typeof v !== 'string') {
      errors.push(tf($r('app.string.at_conn_import_type_string'), k, importTypeLabel(v)));
    }
  }
  const calm: Object | undefined = data['console_calm'];
  if (calm !== undefined && calm !== null && typeof calm !== 'boolean') {
    errors.push(tf($r('app.string.at_conn_import_type_calm'), importTypeLabel(calm)));
  }
  for (const k of IMPORT_OBJ_KEYS) {
    const v: Object | undefined = data[k];
    if (v !== undefined && v !== null && (typeof v !== 'object' || Array.isArray(v))) {
      errors.push(tf($r('app.string.at_conn_import_type_object'), k, importTypeLabel(v)));
    }
  }
  const ms: Object | undefined = data['configSavedAtMs'];
  if (ms !== undefined && ms !== null && typeof ms !== 'number') {
    errors.push(tf($r('app.string.at_conn_import_type_savems'), importTypeLabel(ms)));
  }
  let anyKnown: boolean = false;
  for (const k of IMPORT_KNOWN_KEYS) {
    if (data[k] !== undefined) {
      anyKnown = true;
      break;
    }
  }
  if (!anyKnown) {
    errors.push(t($r('app.string.at_conn_import_no_known_keys')));
  }
  const red: string[] = importRedactedTop(data);
  if (red.length > 0) {
    const shown: string[] = [];
    for (let i = 0; i < Math.min(5, red.length); i++) {
      shown.push(red[i]);
    }
    errors.push(tf($r('app.string.at_conn_import_redacted_found'), shown.join(', ')));
  }
  return errors;
}
