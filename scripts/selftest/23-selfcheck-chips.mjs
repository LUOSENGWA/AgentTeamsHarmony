/*
 * 自检档位芯片（六档）「点一下即选中」行为不变量（仓内耐久不变量，可长期复跑）。
 *
 * 依据（官方文档）：
 *   - @Builder 参数传递规则（arkts-builder）：按值传递参数时，状态变量改变不会引起
 *     @Builder 内 UI 刷新（按引用/按回调才支持刷新）→ 旧「@Builder levelChip(lv) + Toggle
 *     isOn/onChange」写法第一次点按只改状态、视觉不刷新（表现：要点两次才像选中）。
 *   - Toggle 参考（ts-basic-components-toggle）：isOn 支持 $$/!! 双向绑定，onChange 在开关
 *     状态切换时触发。芯片改为 @Component + @Prop selected（单向同步：父状态变化即刷新），
 *     外层 Toggle 只作沉浸材质外壳（isOn 固定 false、selectedColor 透明；同 SegmentedControl
 *     模式），点按走内层 onClick → onPick；运行中 .enabled(!busy) 防中途切换。
 *
 * 钉点：
 *   SelfcheckSection：无「@Builder levelChip」/「ForEach(LEVELS)」旧写法；6 个
 *      SelfcheckLevelChip 显式实例（选中态 = this.level === 'l0'..'all'）；
 *      pickLevel：running 守卫 + 置 level + 清 result + SWR seed（切档即切结果区）；
 *   SelfcheckLevelChip：@Component + @Prop selected/isDark/busy + Toggle(Button, isOn:false)
 *      + 内层 onClick → onPick + enabled(!busy) + selected 驱动字色/底色 + 不用 onChange 选档。
 *   字居中：Toggle 的直接子节点必须是容器 Row（不是 Text）——ToggleButtonPattern 会把直接
 *      Text 子节点当按钮 label 处理（注入主题 textMargin、把 textOverflow 改 MARQUEE、按
 *      label 规则覆写字号/颜色），导致 56×36 固定宽芯片里字不居中；Row 双轴居中。
 */
import { src } from './lib.mjs';

export async function run(t) {
  const sec = src('components/selfcheck/SelfcheckSection.ets');

  // ── SelfcheckSection ───────────────────────────────────────
  t.ok('无 @Builder levelChip 旧写法（按值传参不刷新）',
    !/@Builder\s+levelChip/.test(sec) && !sec.includes('this.levelChip('));
  t.ok('无 ForEach(LEVELS) 旧芯片循环（6 个显式实例，@Prop 更新可靠）',
    !sec.includes('ForEach(LEVELS') && !sec.includes('const LEVELS'));
  t.eq('6 个 SelfcheckLevelChip 实例（l0..l4 + all）',
    (sec.match(/SelfcheckLevelChip\(\{/g) || []).length, 6);
  t.ok('选中态分别绑定 this.level === l0..l4/all',
    ['l0', 'l1', 'l2', 'l3', 'l4', 'all']
      .every((lv) => sec.includes(`selected: this.level === '${lv}'`)));
  t.ok('点选回调走 pickLevel（六档）',
    ['l0', 'l1', 'l2', 'l3', 'l4', 'all']
      .every((lv) => sec.includes(`this.pickLevel('${lv}')`)));
  const pickIdx = sec.indexOf('private pickLevel(');
  const pickBody = pickIdx >= 0 ? sec.slice(pickIdx, sec.indexOf('\n  }', pickIdx) + 4) : '';
  t.ok('pickLevel 存在且 running 守卫 + 同档 no-op',
    pickBody.includes('if (this.running || this.level === lv)') && pickBody.includes('this.level = lv;'));
  t.ok('切档即切结果区：清 result + SWR seed（切回档位秒出/无缓存空态）',
    pickBody.includes('this.result = null;') && pickBody.includes('this.seedResult()'));
  t.ok('运行结果仍按当前档位落 SWR（doRun 未破坏）',
    sec.includes('runSelfCheck(this.conn, this.level)') && sec.includes("this.swr.save('selfcheck'"));

  // ── SelfcheckLevelChip ─────────────────────────────────────
  const chipIdx = sec.indexOf('export struct SelfcheckLevelChip');
  // 从 @Component 装饰器起切（@Component 在 export struct 之前）
  const chip = chipIdx >= 0 ? sec.slice(Math.max(0, sec.lastIndexOf('@Component', chipIdx))) : '';
  t.ok('芯片是 @Component + @Prop selected/isDark/busy',
    chip.length > 0 && chip.includes('@Component')
    && chip.includes('@Prop selected: boolean = false;')
    && chip.includes('@Prop isDark: boolean = false;')
    && chip.includes('@Prop busy: boolean = false;'));
  t.ok('Toggle 仅作材质外壳（isOn 固定 false + selectedColor 透明）',
    chip.includes('Toggle({ type: ToggleType.Button, isOn: false })')
    && chip.includes('.selectedColor(Color.Transparent)')
    && chip.includes('.systemMaterial(new uiMaterial.ImmersiveMaterial('));
  t.ok('点按走内层 onClick → onPick（不依赖 Toggle 开关态；无 onChange 选档）',
    chip.includes('.onClick((): void => {') && chip.includes('this.onPick();')
    && !chip.includes('.onChange('));
  t.ok('运行中禁用（busy 守卫 + enabled(!busy)）',
    chip.includes('if (!this.busy)') && chip.includes('.enabled(!this.busy)'));
  t.ok('选中态由 selected 驱动字色/底色（父状态变即刷新）',
    chip.includes('this.selected ? Color.White') && chip.includes('this.selected ? accentColor(this.isDark)'));
  // 字居中（Toggle 直接子节点=容器 Row；Text 不直接挂在 Toggle 下 → ToggleButtonPattern 不介入）
  t.ok('芯片居中：Toggle 直接子节点是 Row 容器（非 Text；避免 ToggleButtonPattern 注入 textMargin/marquee）',
    chip.includes('Toggle({ type: ToggleType.Button, isOn: false }) {\n      Row() {')
    && !/Toggle\(\{ type: ToggleType\.Button, isOn: false \}\)\s*\{\s*Text\(/.test(chip));
  t.ok('芯片居中：Row 双轴居中（justifyContent/alignItems Center）+ Text maxLines(1) 单行',
    chip.includes('.justifyContent(FlexAlign.Center)') && chip.includes('.alignItems(VerticalAlign.Center)')
    && chip.includes('.maxLines(1)') && chip.includes('Text(this.label)'));
}
