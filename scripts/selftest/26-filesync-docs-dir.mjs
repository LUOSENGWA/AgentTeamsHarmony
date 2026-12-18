/*
 * 个人文件同步 · 公共「文档 / AgentTeams」目录开关不变量（仓内耐久不变量，可长期复跑）。
 *
 * 背景：该能力原为 HumanFilesPage 顶部「同步目录」行（开启 → ensureUserDirAccess
 * 申请 Documents 权限 → 切换镜像根 + 全量校验）。窄屏顶部压缩时该行被移出页面、组件后在
 * 不可达清理中被删 → ensureUserDirAccess 无调用点、useUserDir 恒 false、权限声明空转。
 * 本批把入口恢复到「同步设置」弹窗的状态卡（平板 / 2in1 等支持设备可见；手机不显示同步入口）：
 *   未开启 →「开启同步到个人目录」→ 申请权限（三分类失败提示并保持沙箱）；
 *   已开启 →「关闭（回沙箱）」→ 偏好落盘 false + 切回沙箱；
 *   切根同时 fsForceFullVerify 清游标触发一次全量校验。
 *
 * 钉点：
 *   键与文案：6 个 at_filesync_dir* 键 base/en 逐字（恢复原语义）；键数 3508
 *   服务端：UserDir 导出 applyMirrorRoot/ensureUserDirAccess/activeUserSyncRoot/userDirSupported
 *   行为：applyMirrorRoot 真执行——偏好关/未授权 → 沙箱（''）；授权且有根 → 切公共根并返回 true
 *   接线：同步设置弹窗挂开关 + 三分类文案 + 落盘 useUserDir + 全量校验；手机不显示同步入口
 */
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { src, ETS, stripTypes, extractFn, makeHolder } from './lib.mjs';

function mustFn(source, name) {
  const f = extractFn(source, name);
  if (f.length === 0) {
    throw new Error(`extractFn: 找不到函数 ${name}`);
  }
  return f;
}

function makeApplyMirrorRoot() {
  const u = src('services/local/UserDir.ets');
  const fn = stripTypes(mustFn(u, 'applyMirrorRoot'));
  return (granted, root, setRoot) => makeHolder(
    ['userDirGranted', 'userSyncRoot', 'fsSetUserMirrorRoot'],
    `${fn}\nreturn applyMirrorRoot;`)(granted, root, setRoot);
}

export async function run(t) {
  const bm = new Map(JSON.parse(readFileSync(join(ETS, '..', 'resources/base/element/string.json'), 'utf8')).string.map((s) => [s.name, s.value]));
  const em = new Map(JSON.parse(readFileSync(join(ETS, '..', 'resources/en/element/string.json'), 'utf8')).string.map((s) => [s.name, s.value]));
  const sheet = src('components/humanfiles/HumanFilesSyncSettingsSheet.ets');
  const page = src('pages/HumanFilesPage.ets');
  const userDir = src('services/local/UserDir.ets');
  const moduleJson = readFileSync(join(ETS, '..', 'module.json5'), 'utf8');

  // ── 键与文案 ─────────────────────────────────────────────────
  const KEYS = [
    ['at_filesync_dir', '同步目录', 'Sync folder'],
    ['at_filesync_dir_enable', '开启同步到个人目录', 'Sync to my Documents'],
    ['at_filesync_dir_disable', '关闭（回沙箱）', 'Turn off (back to sandbox)'],
    ['at_filesync_dir_unsupported', '本设备不支持公共目录同步，已保持沙箱', 'This device does not support the shared Documents folder; staying in the sandbox'],
    ['at_filesync_dir_denied', '未获得「文档」目录权限，已保持沙箱', 'Documents folder permission was not granted; staying in the sandbox'],
    ['at_filesync_dir_io', '目录创建失败，已保持沙箱', 'Could not create the folder; staying in the sandbox']
  ];
  t.eq('目录开关 6 键 base 逐字', KEYS.map(([k]) => bm.get(k)), KEYS.map(([, b]) => b));
  t.eq('目录开关 6 键 en 逐字', KEYS.map(([k]) => em.get(k)), KEYS.map(([, , e]) => e));
  t.ok('键数 = 3508（3498 + 同步目录 6 键 + 开源许可 4 键）', bm.size === 3508 && em.size === 3508);

  // ── 服务端导出面 ─────────────────────────────────────────────
  t.hasAll('UserDir 导出：申请/切换/当前根/能力', userDir, [
    'export async function ensureUserDirAccess(', 'export function applyMirrorRoot(',
    'export function activeUserSyncRoot(', 'export function userDirSupported(',
    "USER_DIR_PERM: Permissions = 'ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY'"
  ]);
  t.hasAll('module.json5 声明 Documents 权限 + reason 键', moduleJson, [
    'ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY', '$string:reason_user_documents_dir'
  ]);
  t.ok('reason_user_documents_dir 文案存在（base/en）',
    bm.has('reason_user_documents_dir') && em.has('reason_user_documents_dir'));

  // ── applyMirrorRoot 真执行 ───────────────────────────────────
  const applyOf = makeApplyMirrorRoot();
  {
    const calls = [];
    const apply = applyOf(() => false, () => '/storage/Users/currentUser/Documents/AgentTeams', (p) => { calls.push(p); });
    t.eq('偏好关 → 沙箱根（\"\"）且返回 false', [apply(false), calls.slice()], [false, ['']]);
  }
  {
    const calls = [];
    const apply = applyOf(() => false, () => '/storage/Users/currentUser/Documents/AgentTeams', (p) => { calls.push(p); });
    t.eq('偏好开但未授权 → 保持沙箱（\"\"）且返回 false', [apply(true), calls.slice()], [false, ['']]);
  }
  {
    const calls = [];
    const apply = applyOf(() => true, () => '/storage/Users/currentUser/Documents/AgentTeams', (p) => { calls.push(p); });
    t.eq('偏好开且已授权 → 切公共根并返回 true',
      [apply(true), calls.slice()], [true, ['/storage/Users/currentUser/Documents/AgentTeams']]);
  }
  {
    const calls = [];
    const apply = applyOf(() => true, () => '', (p) => { calls.push(p); });
    t.eq('偏好开且授权但根创建失败（\"\"）→ 保持沙箱', [apply(true), calls.slice()], [false, ['']]);
  }
  t.ok('activeUserSyncRoot 透传模块根', userDir.includes('return fsUserMirrorRoot();'));

  // ── 同步设置弹窗接线 ─────────────────────────────────────────
  t.hasAll('同步设置弹窗：申请→切根→落盘→全量校验→广播→刷新', sheet, [
    'await ensureUserDirAccess(this.ctx())', 'applyMirrorRoot(useUserDir)',
    'st.useUserDir = on;', 'void st.save();', 'fsForceFullVerify(ctx, st);', 'fsEmitState();',
    'this.refresh();'
  ]);
  t.hasAll('弹窗三分类文案 + 按钮（开启/关闭）+ 当前根标志', sheet, [
    'at_filesync_dir_unsupported', 'at_filesync_dir_denied', 'at_filesync_dir_io',
    'at_filesync_dir_enable', 'at_filesync_dir_disable', 'at_filesync_dir', 'userRootOn',
    '.enabled(!this.dirBusy)'
  ]);
  t.ok('弹窗显示当前镜像根（沙箱兜底文案仍在）', sheet.includes('at_filesync_dir_sandbox') && sheet.includes('fsUserMirrorRoot()'));

  // ── 设备门：手机不显示同步入口 ───────────────────────────────
  t.ok('文件页同步入口门 = 能力(FolderObtain) && 非 phone',
    page.includes("private syncSupported: boolean = userDirSupported() && deviceInfo.deviceType !== 'phone';"));
  t.ok('同步设置入口受 syncSupported 门（手机不可达）',
    page.includes('private openSyncSettings(): void {') && page.includes('if (!this.syncSupported) {'));

  // ── 文档口径（不再写“未启用”）────────────────────────────────
  const readme = readFileSync(join(ETS, '..', '..', '..', '..', 'README.md'), 'utf8');
  t.ok('README 已描述「同步设置 → 同步目录」开启方式且无「未启用」旧口径',
    readme.includes('同步设置 → 同步目录') && !readme.includes('公共 Documents 同步未启用')
    && !readme.includes('同步**尚未启用**'));
}
