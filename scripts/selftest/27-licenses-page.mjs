/*
 * 应用内「开源许可」页 + 备份策略 + vendor 死依赖清理 不变量（仓内耐久不变量，可长期复跑）。
 *
 * 背景/决定（2026-12-18）：
 *   - 应用内只做「开源许可」页（隐私政策页先不做）：设置 → 关于 → 开源许可；
 *     内容 = THIRD_PARTY_NOTICES 组件清单 + 许可全文（由 scripts/gen-licenses.mjs 生成
 *     rawfile/legal/licenses.{zh,en}.txt，按系统语言选择，页面用 Scroll+Text 只读展示、可复制）。
 *   - 备份策略 = A：backup_config.json `allowToBackupRestore:false`（不参与系统备份/克隆/迁移；
 *     换机用导出 v4 密文信封），README/NOTICE 写实。
 *   - vendor/markdown 的 `@cangjie-tpc/formula_hybrid` 依赖声明为死声明（代码用本地占位相对导入）
 *     → 已删，NOTICE 记录本地修改。
 *
 * 钉点：
 *   许可数据：rawfile 两份存在、zh/en 内容各自语言正确、含全部 9 个组件条目与 8 类许可全文标题、
 *             许可全文关键片段齐全（Apache/MPL/MIT/ISC/Pictogrammers）；键数 3508
 *   页面接线：LicensesPage（HdsNavDestination + pageTitleBar + rawfile 读取 + 语言选择 + 复制）、
 *             router_map 注册 licenses（27 条）、设置页「关于 → 开源许可」入口 + 4 个 i18n 键
 *   共享件：components/PageTitleBar.pageTitleBar 收口；PeoplePageCore.peoplePageTitleBar 委托它
 *   备份：backup_config allowToBackupRestore=false；README/NOTICE 记录关闭策略
 *   vendor：oh-package.json5 无 formula_hybrid；NOTICE 记录移除；README 保持公开简洁口径（链 NOTICES / 开源许可）
 */
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { src, ETS, REPO } from './lib.mjs';

const readRepo = (rel) => readFileSync(join(REPO, rel), 'utf8');

export async function run(t) {
  const bm = new Map(JSON.parse(readFileSync(join(ETS, '..', 'resources/base/element/string.json'), 'utf8')).string.map((s) => [s.name, s.value]));
  const em = new Map(JSON.parse(readFileSync(join(ETS, '..', 'resources/en/element/string.json'), 'utf8')).string.map((s) => [s.name, s.value]));
  const zhTxt = readRepo('entry/src/main/resources/rawfile/legal/licenses.zh.txt');
  const enTxt = readRepo('entry/src/main/resources/rawfile/legal/licenses.en.txt');
  const gen = readRepo('scripts/gen-licenses.mjs');
  const page = src('pages/LicensesPage.ets');
  const routeMap = JSON.parse(readRepo('entry/src/main/resources/base/profile/router_map.json'));
  const settingsPage = src('pages/SettingsPage.ets');
  const misc = src('components/settings/SettingsMiscSections.ets');
  const titleBar = src('components/PageTitleBar.ets');
  const peopleCore = src('components/manage/PeoplePageCore.ets');
  const backup = JSON.parse(readRepo('entry/src/main/resources/base/profile/backup_config.json'));
  const vendorPkg = readRepo('entry/src/main/ets/vendor/markdown/oh-package.json5');
  const readme = readRepo('README.md');
  const notices = readRepo('THIRD_PARTY_NOTICES.md');

  // ── 许可数据（rawfile）──────────────────────────────────────
  const projectsZh = ['OpenSSL 3.5.9', 'Mozilla 根证书包', 'HMarkdown', 'marked', 'Lucide 图标', 'Feather 图标',
    'GitHub Octicons', 'Material Design Icons', 'DevEco Studio 工程模板'];
  const projectsEn = ['OpenSSL 3.5.9', 'Mozilla CA bundle', 'HMarkdown', 'marked', 'Lucide icons', 'Feather icons',
    'GitHub Octicons', 'Material Design Icons', 'DevEco Studio project template'];
  t.eq('zh 许可文本含全部 9 个组件条目（无缺项=[]）',
    projectsZh.filter((n) => !zhTxt.includes(n)), []);
  t.eq('en 许可文本含全部 9 个组件条目（无缺项=[]）',
    projectsEn.filter((n) => !enTxt.includes(n)), []);
  const licenseTitles = ['Apache License 2.0', 'Mozilla Public License Version 2.0', 'MIT — marked', 'ISC — Lucide',
    'MIT — Feather', 'MIT — GitHub Octicons', 'Pictogrammers Free License', 'MIT — HMarkdown'];
  t.eq('两份文本均含 8 类许可全文标题（zh 缺项=[]）', licenseTitles.filter((n) => !zhTxt.includes(n)), []);
  t.eq('两份文本均含 8 类许可全文标题（en 缺项=[]）', licenseTitles.filter((n) => !enTxt.includes(n)), []);
  t.hasAll('许可全文关键片段齐全（原文照录）', zhTxt, [
    'Apache License', 'Version 2.0, January 2004', 'TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION',
    'Mozilla Public License Version 2.0', 'Permission is hereby granted, free of charge',
    'Pictogrammers', 'Copyright (c) 2024 lidary-byte', 'Copyright (c) 2013-present Cole Bemis'
  ]);
  t.ok('en 文本无中日韩字符（纯英文）', !/[\u4e00-\u9fff]/.test(enTxt));
  t.ok('zh 文本含中文摘要 + 同一许可原文（含 English 许可正文）',
    zhTxt.includes('开源许可') && zhTxt.includes('一、开源组件与资源') && zhTxt.includes('TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION'));
  t.ok('两份文本体量合理（含完整许可全文，>30KB）', zhTxt.length > 30000 && enTxt.length > 30000);
  t.ok('生成器脚本存在且覆盖全部许可来源文件',
    ['Apache-2.0.txt', 'MPL-2.0.txt', 'MIT-marked.txt', 'ISC-Lucide.txt', 'MIT-Feather.txt', 'MIT-Octicons.txt',
      'Pictogrammers-Free-License.txt', 'vendor/markdown/LICENSE'].every((f) => gen.includes(f)));

  // ── 页面 + 路由 + 设置入口 ──────────────────────────────────
  t.hasAll('LicensesPage：系统标题栏 + rawfile 读取 + 语言选择 + 只读可复制', page, [
    'export function LicensesPageBuilder(', 'HdsNavDestination()', 'pageTitleBar(',
    'getRawFileContentSync(file)', 'i18n.System.getSystemLanguage()', "util.TextDecoder.create('utf-8')",
    "'legal/licenses.zh.txt'", "'legal/licenses.en.txt'", '.copyOption(CopyOptions.LocalDevice)',
    '.onBackPressed((): boolean => popSelfOnBack(this.stack))'
  ]);
  const routes = routeMap.routerMap || [];
  const licRoute = routes.find((x) => x.name === 'licenses');
  t.eq('router_map 注册 licenses（27 条；页面/构建函数一致）',
    [routes.length, licRoute ? licRoute.pageSourceFile : '', licRoute ? licRoute.buildFunction : ''],
    [27, 'src/main/ets/pages/LicensesPage.ets', 'LicensesPageBuilder']);
  t.hasAll('设置页接入「关于 → 开源许可」', settingsPage, [
    'SettingsLegalSection({', 'openLicensesPage(): void', "pushRoute(this.stack, 'licenses', p)"
  ]);
  t.hasAll('SettingsLegalSection 分区（IosGroup/IosRow + 入口文案）', misc, [
    'export struct SettingsLegalSection', 'at_settings_about_title', 'at_licenses_title', 'at_licenses_sub',
    'tappable: true', 'this.onOpenLicenses()'
  ]);
  t.eq('4 个新 i18n 键 base 逐字', ['at_settings_about_title', 'at_licenses_title', 'at_licenses_sub', 'at_licenses_load_fail'].map((k) => bm.get(k)),
    ['关于', '开源许可', '第三方组件与许可文本', '许可文本读取失败（请重新进入本页）']);
  t.eq('4 个新 i18n 键 en 逐字', ['at_settings_about_title', 'at_licenses_title', 'at_licenses_sub', 'at_licenses_load_fail'].map((k) => em.get(k)),
    ['About', 'Open Source Licenses', 'Third-party components and license texts', 'Failed to load the license texts (please reopen this page)']);
  t.ok('键数 = 3508（3504 + 开源许可 4 键）', bm.size === 3508 && em.size === 3508);

  // ── 标题栏共享件 ─────────────────────────────────────────────
  t.hasAll('PageTitleBar：通用 titleBar options（GRADIENT_BLUR + 主题底 + 自适应材质）', titleBar, [
    'export function pageTitleBar(', 'ScrollEffectType.GRADIENT_BLUR', 'BlurStrategy.ENABLE',
    'hdsMaterial.MaterialType.ADAPTIVE', 'stackBuilder: titleBuilder'
  ]);
  t.ok('PeoplePageCore.peoplePageTitleBar 委托 pageTitleBar（不再自持一份 options）',
    peopleCore.includes("import { pageTitleBar } from '../PageTitleBar';")
    && peopleCore.includes('return pageTitleBar(accentBg, titleBuilder);')
    && !peopleCore.includes('ScrollEffectType.GRADIENT_BLUR'));

  // ── 备份策略 A ──────────────────────────────────────────────
  t.eq('backup_config：allowToBackupRestore=false（不参与系统备份/迁移）', backup.allowToBackupRestore, false);
  t.ok('README 记录备份关闭 + 换机用导出 v4；NOTICE 同步',
    readme.includes('allowToBackupRestore=false') && readme.includes('v4 密文信封')
    && notices.includes('allowToBackupRestore: false'));

  // ── vendor 死依赖清理 ───────────────────────────────────────
  t.ok('vendor/markdown/oh-package.json5 无 formula_hybrid 死声明（元数据仍完整）',
    !vendorPkg.includes('formula_hybrid') && vendorPkg.includes('"name": "@lidary/markdown"')
    && vendorPkg.includes('"license": "MIT"'));
  t.ok('NOTICE 记录「移除 formula_hybrid 依赖声明」本地修改',
    notices.includes('移除未使用的 `@cangjie-tpc/formula_hybrid` 依赖声明'));

  // ── README（公开首页：简洁，不写内部工程口径）─────────────────
  t.ok('README：链接 THIRD_PARTY_NOTICES + 提到应用内开源许可页',
    readme.includes('THIRD_PARTY_NOTICES.md') && readme.includes('开源许可'));
}
