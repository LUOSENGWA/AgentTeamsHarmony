/*
 * 残留用户可见文本补迁不变量（终版覆盖；仓内持久不变量；
 * 可长期复跑，不绑定提交号 / git diff）。
 *
 * 覆盖内容：
 *   AtUpgrade.ets（4 条：请求失败 / L1 权限 + 2 条复用既有键）
 *   kbCompute.ets（7 条：文件不存在复用 + tar/预览/二进制/目录×2 新键；函数内局部 t 被
 *      KbTokenBase 遮蔽，全部走 tf）
 *   kbWsf.ets（4 条：目录不存在复用新键 ×3 + gzipInflate context 不可用）
 *   settingsBackup.ets（2 条模板：导入失败前缀 + 分号 join / shape 失败复用既有键）
 *   → base/en string.json 各 +10 键（3515 → 3525；纯新增，无删除）。
 *
 * 口径说明（扫描器盲区，与套件 16/17 同口径）：
 *   scanCjkTotal 是行级朴素块注释状态机（含「斜杠星」的行进入块注释，直到含「星斜杠」的行）。
 *   3 个文件各有一个触发盲区的地雷注释，导致扫描器对目标区域恒盲：AtUpgrade.ets L1 的
 *   `/upgrade/` + 星号（全文件 total 恒 0）、kbWsf.ets L274 `memory/**`（L274–EOF 恒盲，total
 *   恒 0）、kbCompute.ets L492 `（memory/**）`（L492–EOF 恒盲，仅剩 L81 注释字面量，total 恒 1）。
 *   故的扫描器钉是弱信号，真正的回归检测由 （原字面量源码消失钉）+ （zh 行为等价钉）承担。
 *
 * accountAddr.ets 21 字面量 = 豁免（终版决定）：accountAddrProblemTextZh 的防御性
 *   中文文案只在 AccountStore.addAccount() 的服务侧防御分支使用，而 UI 唯一入口
 *   AccountCenter.doAdd() 先跑同一纯函数 accountAddrProblemOf(input) 前置校验并 i18n 映射后
 *   早退，服务侧分支 UI 不可达（钉）。
 *
 * 断言：
 *   总量/键集：base/en 键集一致；
 *      10 个新键全部在 base+en
 *   10 新键 base/en 配对 + base 值逐字中文 + en 值逐字 + en 无 CJK + 占位符序列一致
 *   原 17 条用户可见字面量在 4 个迁移文件中作为字符串字面量消失（源码不含原文）
 *   4 文件迁移后 CJK 字面量总数 = 逐文件豁免数（0/1/0/0）+ accountAddr = 21（豁免不变）
 *   zh 行为等价：settingsBackup 两函数 / AtUpgrade 两条 / KB 错误文本按 base 值复算 =
 *      旧模板逐字输出
     *   终态键集 SHA 双钉（当前 3508 全键 / 当前键集排除新增键的 3477）+
     *      五代历史键集 SHA 钉（被删键还原 + 新键排除）= 原值
  *   accountAddr 豁免钉：21 条字面量仍全在 + 调用链 UI 不可达（AccountAddPage 前置校验
   *      早退 + AccountStore 单调用方 + addAccount 仓内仅定义 1 + 调用 1；自
  *      AccountCenter 内嵌表单迁独立整页 pages/AccountAddPage.ets）
 */
import { readRepo, src, LOCAL_BACKEND_NEW_KEY_NAMES, SERVICES_NEW_KEY_NAMES, UI_NEW_KEY_NAMES, COMMON_NEW_KEY_NAMES, I18N_HYGIENE_REMOVED_KEY_NAMES, RESIDUAL_TEXT_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ACCOUNT_ADD_PAGE_NEW_KEY_NAMES, SETTINGS_READ_FAIL_NEW_KEY_NAMES, EXPORT_V4_NEW_KEY_NAMES, EXPORT_V4_REMOVED_KEY_NAMES, EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES , SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES, LOGIN_DIAG_NEW_KEY_NAMES, FILESYNC_DOCS_NEW_KEY_NAMES, LICENSES_PAGE_NEW_KEY_NAMES} from './lib.mjs';
import { createHash } from 'node:crypto';

// ── 扫描器（套件 16 同款口径移植）──────────────────────────────────────
const CJK_RE = /[\u4e00-\u9fff]/;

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

const PH_RE = /%[sd]/g;
const phSeq = (s) => (String(s).match(PH_RE) || []).join('');
const cnt = (hay, needle) => hay.split(needle).length - 1;

// 10 新键：[key, base(zh) 逐字, en 逐字]
const RESIDUAL_TEXT_TABLE = [
  ['at_upgrade_request_failed', '请求失败：%s', 'Request failed: %s'],
  ['at_upgrade_l1_required', '需要 Controller 管理员权限（L1）才能执行升级操作', 'Controller admin permission (L1) required to perform upgrade operations'],
  ['at_kb_file_tar_too_big', '文件 tar 超过 20MB', 'File tar exceeds 20MB'],
  ['at_kb_file_too_big_preview', '文件超过 512KB，暂不支持在线预览', 'File exceeds 512KB — online preview is not supported'],
  ['at_kb_binary_preview_unsupported', '二进制文件，无法在线预览', 'Binary file — cannot be previewed online'],
  ['at_kb_dir_not_found', '目录不存在：%s', 'Directory does not exist: %s'],
  ['at_kb_ws_top', '（工作区顶层）', '(workspace top level)'],
  ['at_kb_gzip_ctx_unavailable', 'gzipInflate: context 不可用', 'gzipInflate: context unavailable'],
  ['at_impex_import_failed_prefix', '导入失败：', 'Import failed: '],
  ['at_impex_errors_sep', '；', '; ']
];

export async function run(t) {
  const baseDoc = JSON.parse(readRepo('entry/src/main/resources/base/element/string.json'));
  const enDoc = JSON.parse(readRepo('entry/src/main/resources/en/element/string.json'));
  const baseEntries = baseDoc.string;
  const enEntries = enDoc.string;
  const baseMap = new Map(baseEntries.map((x) => [x.name, x.value]));
  const enMap = new Map(enEntries.map((x) => [x.name, x.value]));
  const baseNames = baseEntries.map((x) => x.name).sort();
  const enNames = enEntries.map((x) => x.name).sort();

  const srcAtUpgrade = src('services/AtUpgrade.ets');
  const srcKbCompute = src('services/local/kb/kbCompute.ets');
  const srcKbWsf = src('services/local/kb/kbWsf.ets');
  const srcSettingsBackup = src('services/settings/settingsBackup.ets');
  const srcAccountAddr = src('services/settings/accountAddr.ets');
  const srcAccountStore = src('services/AccountStore.ets');
  // 添加账号表单整段迁 pages/AccountAddPage.ets（独立整页）→
  // 前置校验 / addAccount 调用点钉改指该页（AccountCenter 对话框不再有添加表单）。
  const srcAccountCenter = src('pages/AccountAddPage.ets');

  // ── 总量 / 键集 / 新键存在 ──────────────────────────────────────
  t.eq('base 键数 = 3508（终态）', baseNames.length, 3508);
  t.eq('en 键数 = 3508（与 base 相等）', enNames.length, 3508);
  t.eq('base/en 键集一致', enNames, baseNames);
  t.eq('RESIDUAL_TEXT_NEW_KEY_NAMES = 10 唯一', new Set(RESIDUAL_TEXT_NEW_KEY_NAMES).size, 10);
  t.eq('10 个新键全部在 base', RESIDUAL_TEXT_NEW_KEY_NAMES.filter((n) => !baseMap.has(n)), []);
  t.eq('10 个新键全部在 en', RESIDUAL_TEXT_NEW_KEY_NAMES.filter((n) => !enMap.has(n)), []);

  // ── 10 新键 base/en 配对 + 值逐字 + 占位符序列 ─────────────────
  for (const [k, zh, en] of RESIDUAL_TEXT_TABLE) {
    t.eq(`${k} base 值逐字`, baseMap.get(k), zh);
    t.eq(`${k} en 值逐字`, enMap.get(k), en);
    t.ok(`${k} en 无 CJK`, !CJK_RE.test(enMap.get(k) || ''));
    t.eq(`${k} 占位符序列 base/en 一致`, phSeq(baseMap.get(k)), phSeq(enMap.get(k)));
  }

  // ── 原 17 条用户可见字面量源码消失钉 ───────────────────────────
  // 每条 = 迁移前的完整字面量文本（含模板插值形式）；断言 4 个迁移文件源码不再包含。
  const ABSENT = [
    // AtUpgrade.ets（4 条）
    ['AtUpgrade', srcAtUpgrade, '未配置 Controller 地址', '复用键 at_local_ctl_addr_missing 的旧内联字面量'],
    ['AtUpgrade', srcAtUpgrade, '无可用地址', '复用键 at_local_no_address 的旧内联字面量'],
    ['AtUpgrade', srcAtUpgrade, '请求失败：${classifyError(e as Error)}', '旧模板字面量（新键 at_upgrade_request_failed）'],
    ['AtUpgrade', srcAtUpgrade, '需要 Controller 管理员权限（L1）才能执行升级操作', '旧字面量（新键 at_upgrade_l1_required）'],
    // kbCompute.ets（7 条，2 对重复 → 7 处字面量 = 6 种文本）
    ['kbCompute', srcKbCompute, '文件不存在：${path}', '旧模板字面量 ×2（复用键 at_kb_file_not_found_path）'],
    ['kbCompute', srcKbCompute, '文件 tar 超过 20MB', '旧字面量（新键 at_kb_file_tar_too_big）'],
    ['kbCompute', srcKbCompute, '文件超过 512KB，暂不支持在线预览', '旧字面量（新键 at_kb_file_too_big_preview）'],
    ['kbCompute', srcKbCompute, '二进制文件，无法在线预览', '旧字面量（新键 at_kb_binary_preview_unsupported）'],
    ['kbCompute', srcKbCompute, '目录不存在：${dir.length', '旧模板字面量 ×2（新键 at_kb_dir_not_found）'],
    ['kbCompute', srcKbCompute, '（工作区顶层）\'', '旧内嵌兜底字面量 ×2（新键 at_kb_ws_top；带引号形式，注释中的书名号引用不算）'],
    // kbWsf.ets（4 处字面量）
    ['kbWsf', srcKbWsf, '目录不存在：${dir}', '旧模板字面量 ×3（复用新键 at_kb_dir_not_found）'],
    ['kbWsf', srcKbWsf, 'gzipInflate: context 不可用', '旧字面量（新键 at_kb_gzip_ctx_unavailable）'],
    // settingsBackup.ets（2 条模板）
    ['settingsBackup', srcSettingsBackup, '导入失败：${errs.join(', '旧模板字面量（新键 at_impex_import_failed_prefix + at_impex_errors_sep）'],
    ['settingsBackup', srcSettingsBackup, '导入失败：${shapeErr}', '旧模板字面量（复用既有键 at_impex_shape_fail）']
  ];
  for (const [name, src, lit, why] of ABSENT) {
    t.ok(`${name} 不含原字面量（${why}）：「${lit}」`, !src.includes(lit));
  }

  // ── 迁移后逐文件 CJK 字面量总数 = 豁免数（扫描器口径，弱信号）──
  t.eq('AtUpgrade.ets CJK 字面量总数 = 0（扫描器对 L1 注释起全文件盲，恒 0；真实检测见相关断言）',
    scanCjkTotal(srcAtUpgrade), 0);
  t.eq('kbCompute.ets CJK 字面量总数 = 1（仅 L81 注释字面量 <完整路径> <size> <mtime>；L492 注释起盲）',
    scanCjkTotal(srcKbCompute), 1);
  t.eq('kbWsf.ets CJK 字面量总数 = 0（L274 memory/** 注释起 L274–EOF 恒盲）',
    scanCjkTotal(srcKbWsf), 0);
  t.eq('settingsBackup.ets CJK 字面量总数 = 0（迁移 + 注释改写后归零）',
    scanCjkTotal(srcSettingsBackup), 0);
  t.eq('accountAddr.ets CJK 字面量总数 = 21（豁免：防御路径，未迁移）',
    scanCjkTotal(srcAccountAddr), 21);

  // ── zh 行为等价钉（按 base 值复算 = 旧模板逐字输出）─────────────
  const V = (k) => baseMap.get(k) || '';
  const fmt = (s, v) => s.replace('%s', () => v);
  // settingsBackup.importFailedText：prefix + errs.join(sep) ≡ 旧 `导入失败：${errs.join('；')}`
  t.eq('settingsBackup 导入失败 join 等价（zh 字节等价）',
    V('at_impex_import_failed_prefix') + ['地址不合法', '端口超范围'].join(V('at_impex_errors_sep')),
    '导入失败：地址不合法；端口超范围');
  // settingsBackup.v3ShapeFailedText 已删（函数随 v3 信封退役）；at_impex_shape_fail
  // 现由 ImportDialog.runImport 对 'bad-v4' 分类直接 tf → 键值语义不变
  t.eq('at_impex_shape_fail shape 失败等价（由 ImportDialog 直接复用）', fmt(V('at_impex_shape_fail'), '缺少 fields'), '导入失败：缺少 fields');
  // AtUpgrade L169：「请求失败：%s」 ≡ 旧 `请求失败：${classifyError(...)}`
  t.eq('AtUpgrade 请求失败等价', fmt(V('at_upgrade_request_failed'), 'transport fail'), '请求失败：transport fail');
  // AtUpgrade L198：整串等价
  t.eq('AtUpgrade L1 权限整串等价', V('at_upgrade_l1_required'), '需要 Controller 管理员权限（L1）才能执行升级操作');
  // kbCompute L606/L618：「文件不存在：%s」 ≡ 旧 `文件不存在：${path}`
  t.eq('kbCompute 文件不存在等价', fmt(V('at_kb_file_not_found_path'), 'p/x.txt'), '文件不存在：p/x.txt');
  // kbCompute L621/L625/L634：整串等价
  t.eq('kbCompute tar 超限整串等价', V('at_kb_file_tar_too_big'), '文件 tar 超过 20MB');
  t.eq('kbCompute 预览超限整串等价', V('at_kb_file_too_big_preview'), '文件超过 512KB，暂不支持在线预览');
  t.eq('kbCompute 二进制整串等价', V('at_kb_binary_preview_unsupported'), '二进制文件，无法在线预览');
  // kbCompute L693/L700 + kbWsf L362/L365/L370：「目录不存在：%s」 ≡ 旧 `目录不存在：${dir}`（兜底键）
  t.eq('KB 目录不存在等价（有 dir）', fmt(V('at_kb_dir_not_found'), 'sub'), '目录不存在：sub');
  t.eq('KB 目录不存在等价（顶层兜底）', fmt(V('at_kb_dir_not_found'), V('at_kb_ws_top')), '目录不存在：（工作区顶层）');
  // kbWsf L419：整串等价
  t.eq('kbWsf gzip context 整串等价', V('at_kb_gzip_ctx_unavailable'), 'gzipInflate: context 不可用');

  // ── 终态键集 SHA 双钉 + 五代历史键集 SHA 钉 ─────────────────────
  const H = (ns) => createHash('sha256').update(ns.join('\n')).digest('hex');
  t.eq('终态键集（3508 排序键 join）SHA-256 钉（前终态 3488 键集钉 420003… 被删 1 键 at_settings_backup_title 取代）', H(baseNames),
    'dd4deed57c5159ef8ca8d59530da27843d0b47620f55f81be119e075363f28f7');
  t.eq('当前键集排除新增键（3477 排序键 join）SHA-256 钉（复算；前 3478 键集钉 2f417b… 被删 1 键 at_settings_backup_title 取代）',
    H(baseNames.filter((n) => !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n)).sort()),
    'ee93a267d4f05352244e4f13cad7f9739a4e8a22cfbfcdd051d154b12d84e400');

  const CLI_NEW_KEY_RE = /^(at_ccli_field_(qwen_code|opencode|qoder)_|at_ccli_preset_(harmony|web|android|ios|embedded|gencode)(?:_|$)|at_ccli_warn_(qwen_code|opencode|qoder)$|at_ccli_section_)/;
  const ACCOUNT_NEW_KEY_RE = /^(at_acct_|at_conn_(disk_|hydrate_fail|save_refused_unreadable|v1_migrate_fail|vault_write_fail|read_creds_fail|import_)|at_gate_(err_|pw_min_len|shape_)|at_impex_|at_vault_|at_sec_)/;
  const SELFCHECK_NEW_KEY_RE = /^(at_self_|at_probe_|at_verify_)/;
  const exResidualAndSettings = (n) => !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n); // 历史键集复算排除当轮新键
  // 61 个被删键还原进历史键集（此前/原始钉不含安全/账密代才新增的 22 键 → 39 键子集）
  const restored = (f, r12Removed = EXPORT_V4_REMOVED_KEY_NAMES) =>
    H([...f, ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...r12Removed, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort());
  t.eq('原始键集（3149 键）SHA-256 钉（被删键还原 + 新键排除）',
    restored(baseNames.filter((n) => !CLI_NEW_KEY_RE.test(n) && !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && exResidualAndSettings(n)), EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES),
    '6aae30cba2042a5f2f0412339051330e211cb6f62dbd49412a59ceb98a696205');
  t.eq('此前键集（3407 键）SHA-256 钉（被删键还原 + 新键排除）',
    restored(baseNames.filter((n) => !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && exResidualAndSettings(n)), EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES),
    'da8872c88f778247df8521bd4e1930374bf4be94b360d23e41f61b285eb0e56e');
  t.eq('此前键集（3520 键）SHA-256 钉（被删键还原 + 新键排除）',
    restored(baseNames.filter((n) => !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && exResidualAndSettings(n))),
    '240b948e74a0ac40e20068d0264b14b27b83393594cf0f175661e2068983b4d5');
  t.eq('此前键集（3610 键）SHA-256 钉（被删键还原 + 新键排除）',
    restored(baseNames.filter((n) => !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && exResidualAndSettings(n))),
    '8ae1c53e410bc5599c23bc3505f137feef4443d5edd49c4503c6799aa9457103');
  t.eq('此前键集（3772 键）SHA-256 钉（被删键还原 + 新键排除）',
    restored(baseNames.filter((n) => !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && exResidualAndSettings(n))),
    '447696a8c1608cc732f21e0c1449a0ef4005e6540fecbc5ba8a25166104b6d7b');

  // ── accountAddr 21 字面量防御路径豁免钉 ────────────────────────
  const ACCOUNT_ADDR_21 = [
    '统一入口至少填写内网入口或外网入口地址',
    '分地址至少填写一个 Matrix 地址（内网或外网）',
    '地址配置不合法',
    '地址',
    '内网入口',
    '外网入口',
    'Controller 内网地址',
    'Controller 外网地址',
    'Matrix 内网地址',
    'Matrix 外网地址',
    '格式不合法',
    '不能包含空格',
    '协议只支持 http:// 或 https://',
    '缺少主机名',
    '不能内嵌账号密码（user@host）',
    '端口必须是 1–65535 的数字',
    '填了凭据但没有地址——请填地址，或把地址鉴权改回「服务自身认证」',
    'Basic 认证需要用户名',
    'Basic 认证需要密码（该地址还没有已存密码）',
    '用户名已修改，请重新输入密码（留空只会沿用原用户名的已存密码）',
    'API Key 不能为空（该地址还没有已存 Key）'
  ];
  for (const s of ACCOUNT_ADDR_21) {
    t.ok(`accountAddr.ets 仍含豁免字面量「${s}」`, srcAccountAddr.includes(`'${s}'`));
  }
   // 调用链 UI 不可达：AccountAddPage.doAdd() 先跑 accountAddrProblemOf(input) 前置校验
   // （i18n 映射后早退）→ 服务侧 AccountStore.addAccount() 的防御分支不可达。
   // 该前置校验 + addAccount 调用自 AccountCenter 内嵌表单迁独立整页 pages/AccountAddPage.ets。
  t.eq('AccountAddPage.ets 前置校验调用恰 1 处', cnt(srcAccountCenter, 'accountAddrProblemOf('), 1);
  t.eq('AccountAddPage.ets addAccount( 调用恰 1 处', cnt(srcAccountCenter, 'addAccount('), 1);
  const preIdx = srcAccountCenter.indexOf('accountAddrProblemOf(');
  const addIdx = srcAccountCenter.indexOf('addAccount(');
  t.ok('AccountAddPage.ets 前置校验先于 addAccount(', preIdx > -1 && addIdx > preIdx);
  t.eq('AccountStore.ets accountAddrProblemTextZh( 调用恰 1 处（唯一调用方）', cnt(srcAccountStore, 'accountAddrProblemTextZh('), 1);
  t.eq('AccountStore.ets addAccount 定义恰 1 处', cnt(srcAccountStore, 'export async function addAccount('), 1);
}
