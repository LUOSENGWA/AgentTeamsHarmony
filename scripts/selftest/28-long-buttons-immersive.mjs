/*
 * 连接配置页族「长条按钮统一 + 沉浸光感适配」不变量（2026-12-18）：
 * 长条按钮长度/内外边距不统一；按钮等组件需按官方文档适配沉浸光感。
 *
 * 依据（官方文档《组件适配沉浸光感》《沉浸光感常见问题》《空间化 · 沉浸光感》《点光源效果》）：
 *   - 《组件适配沉浸光感》：Button 等普通组件 systemMaterial 仅 Navigation/NavDestination 标题栏或
 *     barPosition=End 的底部 TabBar 生效；Toggle/Select/Slider、菜单/弹层、弹窗类整页生效。
 *   - 《沉浸光感常见问题》：内容区设置材质不生效（Material inactive: out of scope）。
 *   - 《空间化 · 沉浸光感》/《点光源效果》：按压弹性反馈 + 按压点光源（Button 等正文内容流可用）。
 *   - 项目统一出口：theme/PressFx（pressEffect/pressTouch/PRESS_SCALE）、theme/Immersive
 *     （immersiveControl/immersivePanel/immersiveIf）、theme/MenuMaterial（menuOptions）。
 *
 * 统一口径（LongActionButton）：
 *   长度 = 与卡片同宽（inset: 左右 pageHMargin）；高 42 / 圆角 10 / fsBody / 左右内边距 12；
 *   页面级上下外边距 12；三态 primary/secondary/neutral；busy 屏蔽点按（primary 实底弱化混色 0.55）；
 *   内容区 = 按压弹性 + 点光源 + Material.empty；弹窗类（inDialog）= immersiveControl() 材质。
 *
 * 钉点：
 *   - LongActionButton 组件本体（几何 / 三态 / busy / 内容区 PressFx + Material.empty / 弹窗材质 / inset）
 *   - 连接配置页族 9 文件已无裸 Button（全部 22 处长条按钮改走统一组件，逐文件计数）
 *   - 认证分区按钮已外置到卡片下方（IosGroup marginBottom:0 + LongActionButton，不再卡内缩进）
 *   - IosRow 开关挂 immersiveControl（Toggle 属整页生效组件）；行容器仍不挂材质；菜单仍走 menuOptions
 *   - 内容区不再残留无效的 uiMaterial.ImmersiveMaterial（导出页原 import 按钮）
 */
import { src } from './lib.mjs';
const BTN_RE = /(^|[^A-Za-z])Button\(/gm;

function countBtn(code) {
  return [...code.matchAll(BTN_RE)].length;
}

export async function run(t) {
  const lab = src('components/settings/LongActionButton.ets');
  const ios = src('components/IosList.ets');

  // ── LongActionButton 本体 ────────────────────────────────────────────
  t.hasAll('LongActionButton：统一几何（高 42 / 圆角 10 / 内边距 12 / fsBody / 单行省略）', lab, [
    '.height(42)', '.borderRadius(10)', '.padding({ left: 12, right: 12 })', '.fontSize(UiTokens.fsBody)',
    '.maxLines(1)', '.textOverflow({ overflow: TextOverflow.Ellipsis })', '.width(\'100%\')',
    '.padding({ left: this.inset ? UiTokens.pageHMargin : 0, right: this.inset ? UiTokens.pageHMargin : 0 })',
    '.margin({ top: this.marginTop, bottom: this.marginBottom })'
  ]);
  t.hasAll('LongActionButton：三态（primary 白字 / secondary 主题色字 / neutral 次文字）与实底弱化', lab, [
    "this.kind === 'primary'", "this.kind === 'secondary'", 'return Color.White;',
    'return accentColor(this.isDark);', "return $r('app.color.text_secondary');",
    'blendHex(accent, \'#000000\', 0.55)', 'this.busy && this.kind !== \'primary\' ? 0.55 : 1'
  ]);
  t.hasAll('LongActionButton：内容区 PressFx（弹性收缩 + 点光源）+ 显式清材质；弹窗类 immersiveControl', lab, [
    'PRESS_SCALE', 'pressEffect(this.pressed && !this.inDialog)', 'pressTouch(this.getUIContext(), e, this.latch',
    'this.inDialog ? immersiveControl() : uiMaterial.Material.empty', 'stateEffect: false',
    'if (this.busy || this.inDialog) {', 'if (!this.busy) {'
  ]);
  t.ok('LongActionButton：busy 屏蔽点按（onClick 守卫）且 busy 文案/按压守卫齐备',
    lab.includes('if (!this.busy) {\n          this.onTap();') && lab.includes('return this.busy && this.busyLabel.length > 0 ? this.busyLabel : this.label;'));

  // ── 连接配置页族：无裸 Button，全部走统一组件 ──────────────────────────
  const flow = [
    ['pages/AccountCenterPage.ets', 5],
    ['pages/AccountAddPage.ets', 2],
    ['pages/SettingsPage.ets', 1],
    ['components/settings/SettingsAuthSections.ets', 3],
    ['components/settings/SettingsExportSection.ets', 4],
    ['components/settings/SettingsImportEntry.ets', 1],
    ['components/settings/SettingsStateViews.ets', 3],
    ['components/settings/ImportDialog.ets', 2],
    ['components/selfcheck/SelfcheckSection.ets', 1]
  ];
  for (const [rel, n] of flow) {
    const code = src(rel);
    t.eq(`${rel}：无裸 Button（长条按钮全部走 LongActionButton）`, countBtn(code), 0);
    t.eq(`${rel}：LongActionButton 用量 = ${n}`, code.split('LongActionButton({').length - 1, n);
  }
  t.eq('连接配置页族长条按钮合计 22 处（5+2+1+3+4+1+3+2+1）',
    flow.reduce((a, [, n]) => a + n, 0), 22);
  const acct = src('pages/AccountCenterPage.ets');
  t.hasAll('AccountCenterPage：5 处按钮保留原键（重试/切换账号/测试/保存/自检）与 busy 语义', acct, [
    "t($r('app.string.common_retry'))", "t($r('app.string.at_accounts_switch_btn'))",
    "busyLabel: t($r('app.string.at_settings_test_testing'))", "busyLabel: t($r('app.string.at_settings_saving'))",
    "t($r('app.string.at_settings_save_btn_fallback'))", "t($r('app.string.at_selfcheck_run_btn'))",
    'this.reloadConn(true);', 'this.openAccountCenter();', 'this.doTest();', 'this.doSave();', 'this.openSelfcheck();'
  ]);

  // ── 认证分区：按钮外置到卡片下方（长度 = 卡片宽）────────────────────────
  const auth = src('components/settings/SettingsAuthSections.ets');
  t.eq('SettingsAuthSections：3 个卡片 marginBottom: 0（按钮外置后由按钮 12 上边距接续）',
    auth.split('marginBottom: 0') .length - 1, 3);
  t.hasAll('SettingsAuthSections：3 个按钮均 LongActionButton（登录 / 验证 token / 验证管理员；busy 文案统一）', auth, [
    "label: t($r('app.string.at_settings_login_btn'))",
    "label: t($r('app.string.at_settings_verify_token_btn'))",
    "label: t($r('app.string.at_settings_verify_admin_btn'))",
    "busyLabel: t($r('app.string.at_settings_verify_running'))",
    'busy: this.loginBusy,', 'busy: this.verifyingToken,', 'busy: this.verifyingAdmin,'
  ]);
  t.ok('SettingsAuthSections：按钮不再位于 IosGroup 卡内（IosGroup 之后紧跟 LongActionButton）',
    auth.includes("      IosGroup({ title: t($r('app.string.at_settings_login_title')), marginBottom: 0 }) {")
    && auth.includes("      LongActionButton({\n        label: t($r('app.string.at_settings_login_btn')),")
    && !auth.includes('.backgroundColor(this.loginBusy ? $r(\'app.color.card_bg\') : accentColor(this.isDark))'));

  // ── IosRow / IosGroup：开关沉浸材质、行仍不挂材质、菜单材质 ──────────────
  t.hasAll('IosGroup：支持 marginBottom（默认 16，长条按钮外置分区传 0）', ios, [
    'marginBottom: number = 16;', '.margin({ bottom: this.marginBottom })'
  ]);
  t.hasAll('IosRow 开关：Toggle 挂 immersiveControl（官方整页生效组件；材质参数作开启标记）', ios, [
    'Toggle({ type: ToggleType.Switch, isOn: this.switchOn })', '.selectedColor(accentColor(this.dark))',
    '.systemMaterial(immersiveControl())', "import { immersiveControl } from '../theme/Immersive';"
  ]);
  t.ok('IosRow：行容器仍不挂 systemMaterial（内容区不生效）；按压反馈仍为点光源',
    !/Row\(\) \{[\s\S]{0,1200}systemMaterial/.test(ios)
    && ios.includes('.visualEffect(pressEffect(this.pressed))'));
  t.hasAll('地址鉴权 / 地址模式 / 外观模式菜单仍走 menuOptions()（菜单属整页生效）', src('components/settings/AddrSlotView.ets'), [
    '.bindMenu(this.authMenu(), menuOptions())'
  ]);
  t.hasAll('地址模式菜单走 menuOptions()', src('components/settings/SettingsAddressSections.ets'), [
    '.bindMenu(this.addressModeMenu(), menuOptions())'
  ]);
  t.hasAll('外观模式菜单走 menuOptions()', src('components/settings/SettingsAppearanceSection.ets'), [
    '.bindMenu(this.appearanceMenu(), menuOptions())'
  ]);

  // ── 弹窗类按钮挂材质；内容区不残留无效材质 ──────────────────────────────
  const exp = src('components/settings/SettingsExportSection.ets');
  const imp = src('components/settings/ImportDialog.ets');
  const self = src('components/selfcheck/SelfcheckSection.ets');
  t.eq('导出弹窗：3 处弹窗按钮 inDialog（复制 / 另存到 / 导出执行）', exp.split('inDialog: true').length - 1, 3);
  t.eq('导入弹窗：2 处弹窗按钮 inDialog（载入最近导出 / 确认导入）', imp.split('inDialog: true').length - 1, 2);
  t.eq('自检对话框：运行自检按钮 inDialog（弹窗类 → 沉浸材质）', self.split('inDialog: true').length - 1, 1);
  t.ok('内容区不再残留无效材质：导出页无 uiMaterial/ImmersiveMaterial（原 import 钮的失效 systemMaterial 已清）',
    !exp.includes('uiMaterial') && !exp.includes('ImmersiveMaterial'));
  t.ok('弹窗长按钮 inset:false（宽度跟随弹窗内容；不再被页面级 16 内缩二次收窄）',
    exp.split('inset: false').length - 1 === 3 && imp.split('inset: false').length - 1 === 2);

  // ── 错误态对齐：文案与按钮统一左右内缩 ──────────────────────────────────
  t.ok('账号页/设置页读失败卡：容器 padding 左右 pageHMargin + 按钮 inset:false（文案与按钮同宽）',
    acct.includes('.padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 80 })')
    && src('pages/SettingsPage.ets').includes('.padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 80 })')
    && acct.includes('inset: false,\n                      marginTop: 0,'));
  t.ok('SettingsStateViews：三张态视图容器 padding 左右 pageHMargin + 按钮 inset:false',
    src('components/settings/SettingsStateViews.ets').split('.padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 80 })').length - 1 === 3
    && src('components/settings/SettingsStateViews.ets').split('inset: false').length - 1 === 3);

}
