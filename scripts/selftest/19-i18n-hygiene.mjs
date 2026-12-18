/*
 * i18n 卫生不变量（仓内持久不变量；不绑定提交号 / git diff；可长期复跑）。
 *
 * 覆盖内容：
 *   1) 删除 183 个真未用键（0 代码引用 / 0 $string 引用 / 0 动态族 / 无引用；
 *      其中 167 键系曾删、后经旧分支 merge 复活的历史键）；
 *   2) 收口 17 组同值通用词重复键（155 成员并入 canonical：14 个新 common_* 键 +
 *      common_save / common_cancel / common_back 三个既有锚点），代码引用全部改指 canonical；
 *   3) 15 条超长 en 值缩短（enLen ≤ baseLen*3+40 阈值，zh 逐字不动；
 *      5 条本地后端 at_cfg_* 新键 en 逐字断言同步更新于套件 16 的键表）；
 *   4) i18n-check.mjs 增加 unused 非致命报告（notes + --json unusedCount/unusedKeys，退出码不变）；
 *   5) 键数 3839 → 3515（−338 +14）→ 3525（+10）→ 3524（−2 +1）→ 3488 → 3508（登录诊断 +11 等）；
 *      终态键集 SHA 双钉（当前 3508 全键 / 排除新增键的 3477）；六代历史键集 SHA 钉经 lib.mjs
 *      I18N_HYGIENE_REMOVED_KEY_NAMES（338 名）还原复算 + RESIDUAL_TEXT_NEW_KEY_NAMES（10 名）排除保持原值。
 *
 * 断言：
 *   总量/键集：base/en 键集一致；14 个 i18n 卫生新键全部在 base
 *   14 common_* 键 base zh / en 值逐字（28 条内嵌）
 *   当前终态键集 SHA 双钉：3508 全键（排序键 join '\n'）SHA-256 钉；
 *      当前键集排除新增键（3477 排序键 join '\n'）SHA-256 钉
 *   未用键 = 0（与 i18n-check 同口径：全部 .ets 文件的 app.string.<key> + module.json5 $string:
 *      + at_chat_week0-6 动态族白名单——ChatRoomData.ets:203 按周动态拼接，无静态引用）
 *   17 组同值通用词收口后每组在 base 中恰对应 1 键
 *   长 en 计数 = 0（阈值 enLen > baseLen*3+40，与 i18n-check 同口径）
 *   全部 app.string/$string 引用可解析于 base（含动态族白名单）
 *   六代历史键集 SHA 钉（原始 3149 / 3407 / 3520 / 3610 /
 *      3772 / 3817）经 I18N_HYGIENE_REMOVED_KEY_NAMES 还原复算 + RESIDUAL_TEXT_NEW_KEY_NAMES 排除 = 原值
 *   COMMON_NEW_KEY_NAMES 与 I18N_HYGIENE_REMOVED_KEY_NAMES 互斥且各 14/338
 *   动态族 at_chat_week0-6 在 base+en 双存在
 */
import { readRepo, ETS, stripComments, LOCAL_BACKEND_NEW_KEY_NAMES, SERVICES_NEW_KEY_NAMES, UI_NEW_KEY_NAMES, COMMON_NEW_KEY_NAMES, I18N_HYGIENE_REMOVED_KEY_NAMES, RESIDUAL_TEXT_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ACCOUNT_ADD_PAGE_NEW_KEY_NAMES, SETTINGS_READ_FAIL_NEW_KEY_NAMES, EXPORT_V4_NEW_KEY_NAMES, EXPORT_V4_REMOVED_KEY_NAMES, EXPORT_V4_REMOVED_ACCOUNT_ERA_KEY_NAMES, EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES , SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES, LOGIN_DIAG_NEW_KEY_NAMES, FILESYNC_DOCS_NEW_KEY_NAMES, LICENSES_PAGE_NEW_KEY_NAMES} from './lib.mjs';
import { createHash } from 'node:crypto';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

const DYNAMIC_FAMILY = ['at_chat_week0', 'at_chat_week1', 'at_chat_week2', 'at_chat_week3', 'at_chat_week4', 'at_chat_week5', 'at_chat_week6'];
const CLI_NEW_KEY_RE = /^(at_ccli_field_(qwen_code|opencode|qoder)_|at_ccli_preset_(harmony|web|android|ios|embedded|gencode)(?:_|$)|at_ccli_warn_(qwen_code|opencode|qoder)$|at_ccli_section_)/;
const ACCOUNT_NEW_KEY_RE = /^(at_acct_|at_conn_(disk_|hydrate_fail|save_refused_unreadable|v1_migrate_fail|vault_write_fail|read_creds_fail|import_)|at_gate_(err_|pw_min_len|shape_)|at_impex_|at_vault_|at_sec_)/;
const SELFCHECK_NEW_KEY_RE = /^(at_self_|at_probe_|at_verify_)/;

export async function run(t) {
  const baseDoc = JSON.parse(readRepo('entry/src/main/resources/base/element/string.json'));
  const enDoc = JSON.parse(readRepo('entry/src/main/resources/en/element/string.json'));
  const baseEntries = baseDoc.string;
  const enEntries = enDoc.string;
  const baseMap = new Map(baseEntries.map((x) => [x.name, x.value]));
  const enMap = new Map(enEntries.map((x) => [x.name, x.value]));
  const baseNames = baseEntries.map((x) => x.name).sort();
  const enNames = enEntries.map((x) => x.name).sort();

  // ── 总量 / 键集 ─────────────────────────────────────────────────
  t.eq('base 键数 = 3508（终态）', baseNames.length, 3508);
  t.eq('en 键数 = 3508（与 base 相等）', enNames.length, 3508);
  t.eq('base/en 键集一致', enNames, baseNames);
  t.eq('base 中 i18n 卫生新键数 = 14', baseNames.filter((n) => COMMON_NEW_KEY_NAMES.includes(n)).length, 14);

  // ── 14 common_* 键 zh/en 值逐字 ─────────────────────────────────
  const COMMON_KEYS = [
    ['common_loading', '加载中…', 'Loading…'],
    ['common_refresh', '刷新', 'Refresh'],
    ['common_retry', '重试', 'Retry'],
    ['common_download', '下载', 'Download'],
    ['common_edit', '编辑', 'Edit'],
    ['common_status', '状态', 'Status'],
    ['common_saved', '已保存', 'Saved'],
    ['common_copy', '复制', 'Copy'],
    ['common_name', '名称', 'Name'],
    ['common_all', '全部', 'All'],
    ['common_collapse', '收起', 'Collapse'],
    ['common_view', '查看', 'View'],
    ['common_worker', 'Worker', 'Worker'],
    ['common_model', '模型', 'Model'],
  ];
  for (const [k, zh, en] of COMMON_KEYS) {
    t.eq(`${k} base zh 逐字`, baseMap.get(k), zh);
    t.eq(`${k} en 逐字`, enMap.get(k), en);
  }

  // ── 终态键集 SHA 双钉（i18n 卫生终态保持为历史钉 + 残留文本终态新钉）─────────
  const finalSha = createHash('sha256').update(baseNames.join('\n')).digest('hex');
  t.eq('终态键集（3508 排序键 join）SHA-256 钉（前终态 3488 键集钉 420003… 被删 1 键 at_settings_backup_title 取代）', finalSha,
    'dd4deed57c5159ef8ca8d59530da27843d0b47620f55f81be119e075363f28f7');
  const r37TermSha = createHash('sha256').update(baseNames.filter((n) => !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n)).sort().join('\n')).digest('hex');
  t.eq('当前键集排除残留文本新键（3477 排序键 join）SHA-256 钉（复算；前 3478 键集钉 2f417b… 被删 1 键 at_settings_backup_title 取代）', r37TermSha,
    'ee93a267d4f05352244e4f13cad7f9739a4e8a22cfbfcdd051d154b12d84e400');

  // ── 未用键 = 0（i18n-check 同口径独立复算）────────────────────────
  function walkEts(dir, out) {
    for (const e of readdirSync(dir)) {
      const p = join(dir, e);
      const st = statSync(p);
      if (st.isDirectory()) walkEts(p, out);
      else if (e.endsWith('.ets')) out.push(p);
    }
  }
  const etsFiles = [];
  walkEts(ETS, etsFiles);
  const etsRefs = new Set(DYNAMIC_FAMILY);
  for (const f of etsFiles) {
    const txt = stripComments(readFileSync(f, 'utf8')); // 剥注释：I18n.ets:5 注释占位符 app.string.x 等
    for (const m of txt.matchAll(/app\.string\.([A-Za-z0-9_]+)/g)) etsRefs.add(m[1]);
  }
  const moduleJson = readRepo('entry/src/main/module.json5');
  const moduleRefs = new Set();
  for (const m of moduleJson.matchAll(/\$string:([A-Za-z0-9_]+)/g)) moduleRefs.add(m[1]);
  const refs = new Set([...etsRefs, ...moduleRefs]);
  const unused = baseNames.filter((k) => !refs.has(k));
  t.eq('未用键 = 0（183 真未用已删 + 17 组收口后零悬空）', unused, []);

  // ── 17 组同值通用词每组恰 1 键（zh 侧）───────────────────────────
  const MERGED_VALUES = ['加载中…', '刷新', '重试', '保存', '取消', '下载', '编辑', '状态', '已保存', '复制', '名称', '全部', '收起', '查看', 'Worker', '模型', '返回'];
  const badValues = [];
  for (const v of MERGED_VALUES) {
    const keys = baseNames.filter((k) => baseMap.get(k) === v);
    if (keys.length !== 1) badValues.push(`${v}: ${keys.length} 键 [${keys.join(', ')}]`);
  }
  t.eq('17 组同值通用词各恰对应 1 键', badValues, []);

  // ── 长 en 计数 = 0（阈值 enLen > baseLen*3+40）───────────────────
  const longEn = baseNames.filter((k) => {
    const b = baseMap.get(k);
    const e = enMap.get(k);
    return e !== undefined && e.length > b.length * 3 + 40;
  });
  t.eq('长 en 计数 = 0（15 条缩短后全部过阈值）', longEn, []);

  // ── 全部 $r/$string 引用可解析 ─────────────────────────────────
  // ets 侧 app.string.<key>（含动态族白名单；剔除动态拼接前缀 at_chat_week——
  // ChatRoomData.ets:203 模板串 `app.string.at_chat_week${n}` 的静态部分）
  const unresolvableEts = [...etsRefs].filter((k) => k !== 'at_chat_week' && !baseMap.has(k));
  t.eq('全部 app.string 引用可解析于 base（含动态族白名单）', unresolvableEts, []);
  // module.json5 侧 $string:<key>（entry base ∪ AppScope 应用级资源）
  const appScopeDoc = JSON.parse(readRepo('AppScope/resources/base/element/string.json'));
  const appScopeNames = new Set(appScopeDoc.string.map((x) => x.name));
  const unresolvableModule = [...moduleRefs].filter((k) => !baseMap.has(k) && !appScopeNames.has(k));
  t.eq('module.json5 $string 引用可解析（entry base ∪ AppScope，如 app_name）', unresolvableModule, []);

  // ── 六代历史键集 SHA 钉经 I18N_HYGIENE_REMOVED_KEY_NAMES 还原复算 = 原值 ───
  const H = (ns) => createHash('sha256').update(ns.join('\n')).digest('hex');
  // 61 个被删键还原进历史键集（此前/原始钉不含安全/账密代才新增的 22 键 →
  // 用 EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES 39 键）；新增 22 导出密码键从每代过滤器显式排除。
  const restored = (filtered, r12Removed = EXPORT_V4_REMOVED_KEY_NAMES) =>
    [...filtered, ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...r12Removed, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort();
  t.eq('原始键集（3149）还原复算 = 原钉',
    H(restored(baseNames.filter((n) => !CLI_NEW_KEY_RE.test(n) && !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES)),
    '6aae30cba2042a5f2f0412339051330e211cb6f62dbd49412a59ceb98a696205');
  t.eq('此前键集（3407）还原复算 = 原钉',
    H(restored(baseNames.filter((n) => !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES)),
    'da8872c88f778247df8521bd4e1930374bf4be94b360d23e41f61b285eb0e56e');
  t.eq('此前键集（3520）还原复算 = 原钉',
    H(restored(baseNames.filter((n) => !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)))),
    '240b948e74a0ac40e20068d0264b14b27b83393594cf0f175661e2068983b4d5');
  t.eq('此前键集（3610）还原复算 = 原钉',
    H(restored(baseNames.filter((n) => !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)))),
    '8ae1c53e410bc5599c23bc3505f137feef4443d5edd49c4503c6799aa9457103');
  t.eq('此前键集（3772）还原复算 = 原钉',
    H(restored(baseNames.filter((n) => !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)))),
    '447696a8c1608cc732f21e0c1449a0ef4005e6540fecbc5ba8a25166104b6d7b');
  t.eq('此前键集（3817）还原复算 = 原钉',
    H(restored(baseNames.filter((n) => !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)))),
    'ada3b1dc23c868eadec829769973fdc6d8f56f1bc9f32893bd7c335e90e74bfc');

  // ── 新键清单互斥 / 规模 / 不在各代新键清单 ────────────────────
  t.eq('COMMON_NEW_KEY_NAMES = 14 唯一', new Set(COMMON_NEW_KEY_NAMES).size, 14);
  t.eq('N_HYGIENE_REMOVED_KEY_NAMES = 338 唯一', new Set(I18N_HYGIENE_REMOVED_KEY_NAMES).size, 338);
  t.eq('新/删清单互斥', COMMON_NEW_KEY_NAMES.filter((n) => I18N_HYGIENE_REMOVED_KEY_NAMES.includes(n)), []);
  t.eq('本地后端/服务层/UI 新键均不在删除清单',
    [...LOCAL_BACKEND_NEW_KEY_NAMES, ...SERVICES_NEW_KEY_NAMES, ...UI_NEW_KEY_NAMES].filter((n) => I18N_HYGIENE_REMOVED_KEY_NAMES.includes(n)), []);
  t.eq('RESIDUAL_TEXT_NEW_KEY_NAMES = 10 唯一', new Set(RESIDUAL_TEXT_NEW_KEY_NAMES).size, 10);
  t.eq('残留文本新键与通用新键清单互斥', RESIDUAL_TEXT_NEW_KEY_NAMES.filter((n) => COMMON_NEW_KEY_NAMES.includes(n)), []);
  t.eq('新键不在删除清单（纯新增批）',
    RESIDUAL_TEXT_NEW_KEY_NAMES.filter((n) => I18N_HYGIENE_REMOVED_KEY_NAMES.includes(n)), []);
  t.eq('EXPORT_V4_NEW_KEY_NAMES = 22 唯一', new Set(EXPORT_V4_NEW_KEY_NAMES).size, 22);
  t.eq('EXPORT_V4_REMOVED_KEY_NAMES = 61 唯一', new Set(EXPORT_V4_REMOVED_KEY_NAMES).size, 61);
  t.eq('被删子集 = 22 唯一', new Set(EXPORT_V4_REMOVED_ACCOUNT_ERA_KEY_NAMES).size, 22);
  t.eq('导出 v4 被删键中此前代键 = 39（61 − 22）', EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES.length, 39);
  t.eq('新增/删除清单互斥', EXPORT_V4_NEW_KEY_NAMES.filter((n) => EXPORT_V4_REMOVED_KEY_NAMES.includes(n)), []);

  // ── 动态族 at_chat_week0-6 双存在 ─────────────────────────────
  t.eq('动态族 at_chat_week0-6 在 base+en 双存在',
    DYNAMIC_FAMILY.every((k) => baseMap.has(k) && enMap.has(k)), true);
}
