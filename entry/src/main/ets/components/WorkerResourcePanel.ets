/*
 * WorkerResourcePanel.ets —— per-Worker 资源管理五页签容器（Web
 * components/WorkerResourcePanel.tsx（定案架构）移植，参照源只读）。
 *
 * 取代 TeamPage workerDetail 原纵向堆叠四面板（WorkerSkillMatrixPanel /
 * WorkerMcpPanel / WorkerChannelsPanel / WorkerToolsPanel）：可收起卡片 +
 * 五页签（技能 / MCP / 频道 / 工具 / 环境）懒挂载保活容器（Web L174-192
 * 卡片形态同款；App 独立挂载 = 非 sheet 形态，默认收起省宽屏）。
 * 第五页签「环境」：Web WorkerEnvPanel 在 Web 为独立卡片，App 收口
 * 进容器尾部——env 对所有 runtime 可用，无 runtime 门；门 = envEditable
 * 字段驱动：仅显式 false（L2 遮蔽）不渲染，字段缺失照常渲染、
 * 面板内降级（Web WorkerEnvPanel.tsx:373-376 同语义）。
 *
 * 语义对齐（注释逐段指 Web 源行）：
 * - 懒挂载（Web L74-79 showTab+mounted 同语义）：@State mounted:
 *   Record<string, boolean>；子面板首显才渲染（各面板惰性加载首挂才取数），
 *   已挂载页签保活（TabContent 保活，切回不重拉）。
 * - 频道页签 runtime 门（Web L138-150 同语义）：runtime !== 'qwenpaw'
 *   → 该页签禁用（tabBar 置灰 + TabContent.enabled(false)）+ 内容区说明
 *   「频道编辑器仅 QwenPaw 运行时可用」（不渲染频道面板，避免无谓拨号）。
 * - 频道轮询 active 门（Web L146 active={open && tab === "channels"} 同
 *   语义）：active = activeTab === 'channels'（已挂载保活但页签隐藏时停
 *   30s 轮询）。
 *
 * 页签内容滚动（TabContent 官方约束：内容过长不滚动，需页内嵌套滚动容器；
 * Tabs 文档示例 6 同款 100% 高链）：每页 TabContent 内嵌 Scroll（height
 * 100% = 页签区视口），内容在页签区域内自滚；页签条在 Tabs 顶部、不在
 * 滚动流内 → 恒固定。nestedScroll 统一 SELF_FIRST/SELF_FIRST（Scroll 文档
 * 默认 SELF_ONLY 永不传给父）：内层滚到自身尽头后剩余手势交外层弹窗内容区
 * Scroll，防「内层到底、外层接不动」。
 *
 * 单 Worker 上下文（prop：workerName / team / runtime / l1 / onChanged）；
 * l1/team/runtime 透传各子面板走原门（403/版本门/runtime 门在面板内判定，
 * 容器只做布局）。onChanged 转发技能/MCP/频道；工具面板不传（原挂载
 * 语义：工具开关不改 CR，无需页面级刷新）。
 *
 * @Component 口径：有 @State（open/activeTab/mounted/isDark）→ struct 合法
 * （codelinter avoid-overusing-custom-component-check 只标无状态 struct）。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t } from '../services/I18n';
import { WorkerSkillMatrixPanel } from './WorkerSkillMatrixPanel';
import { WorkerMcpPanel } from './WorkerMcpPanel';
import { WorkerChannelsPanel } from './WorkerChannelsPanel';
import { WorkerToolsPanel } from './WorkerToolsPanel';
import { WorkerEnvPanel } from './WorkerEnvPanel';
import { hostContext } from '../services/HostContext';

// 页签键（skills/mcp/channels/tools 同 Web items 序 + env 第五页签：Web
// WorkerEnvPanel 为独立卡片，App 详情区收口进容器尾部页签；index = Tabs 页索引）
const RES_TAB_KEYS: string[] = ['skills', 'mcp', 'channels', 'tools', 'env'];

@Component
export struct WorkerResourcePanel {
  workerName: string = '';
  // 该 worker 所属团队（技能矩阵目录 ?team= 参数；standalone = 空串）
  team: string = '';
  // 运行时（频道页签门：非 qwenpaw → 页签禁用）
  runtime: string = '';
  // L1 账号（controller token）→ 技能/MCP 可编辑；false = 只读
  l1: boolean = false;
  // 子面板保存成功回调（转发技能/MCP/频道；不传工具——见头注释）
  onChanged: () => void = (): void => {};
  // 弹窗承载（Web ResourceCards 卡片弹窗同语义）：打开即展开、隐藏段头
  @Prop sheet: boolean = false;

  // 可收起卡片（Web open 同语义；默认收起 = 宽屏省屏，对齐五子面板默认
  // 收起口径；Web sheet 形态「打开即展开」不适用——App 无竖屏弹窗承载）
  @State open: boolean = false;
  // 激活页签（Web tab 同语义；初始 = skills）
  @State activeTab: string = 'skills';
  // 懒挂载（Web L74-79 mounted 同语义）：首显才渲染子面板，挂载后保活
  @State mounted: Record<string, boolean> = {};
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx);
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    if (this.sheet) {
      this.open = true;
    }
  }

  aboutToDisappear(): void {
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // 频道页签 runtime 门（Web isQwenpawOnlyDisabled 同语义：trim+小写，
  // 空串 = 允许，非空且 ≠ qwenpaw = 门）
  private channelsGated(): boolean {
    const r: string = this.runtime.trim().toLowerCase();
    return r.length > 0 && r !== 'qwenpaw';
  }

  // 切页签（Web showTab L76-79 同语义）：setTab + 首显 setMounted（保活）
  private showTab(key: string): void {
    this.activeTab = key;
    if (this.mounted[key] === true) {
      return;
    }
    // 整体重赋触发重建（ArkTS 无对象 spread 且禁未声明类型对象字面量
    // arkts-no-untyped-obj-literals → Record 走空字面量 + 逐键赋值，仓内
    // 惯例 AtLocalCore headers 同款；5 固定键重建）
    const next: Record<string, boolean> = {};
    next['skills'] = this.mounted['skills'] === true;
    next['mcp'] = this.mounted['mcp'] === true;
    next['channels'] = this.mounted['channels'] === true;
    next['tools'] = this.mounted['tools'] === true;
    next['env'] = this.mounted['env'] === true;
    next[key] = true;
    this.mounted = next;
  }

  // 页签文字（Web icon+文字 → App 纯文字）：激活 = 强调色 + Medium；
  // 门控 = 置灰（禁用态口径）
  @Builder
  tabLabel(key: string, text: string) {
    Text(text)
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(this.activeTab === key ? FontWeight.Medium : FontWeight.Regular)
      .fontColor(key === 'channels' && this.channelsGated()
        ? $r('app.color.text_tertiary')
        : (this.activeTab === key ? accentColor(this.isDark) : $r('app.color.text_secondary')))
      .padding({ top: 4, bottom: 4 })
  }

  // 频道 runtime 门说明（Web L142-145 RuntimeNotice 同位；文案复用
  // at_chan_runtime_gate，不新增键）
  @Builder
  runtimeGateNotice() {
    Text(t($r('app.string.at_chan_runtime_gate')))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .padding({ top: 12, bottom: 12, left: 8 })
  }

  build() {
    Column() {
      if (!this.open && !this.sheet) {
        // 收起 = 段头行（仓内段头家族：▸ + 标题；点击展开）
        Row({ space: 6 }) {
          Text('▸')
            .fontSize(10)
            .fontColor($r('app.color.text_tertiary'))
          Text(t($r('app.string.at_res_title')))
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .padding({ top: 6, bottom: 6, left: 10, right: 10 })
        .borderRadius(8)
        .border({ width: 1, color: $r('app.color.line') })
        .alignItems(VerticalAlign.Center)
        .onClick((): void => {
          this.open = true;
        })
      } else {
        // 展开 = 卡片外框（Web L175-192 border+cardBg+radius 同形）：
        // 段头行（▾ + 标题，点击收起）+ 五页签 Tabs
        Column() {
          if (!this.sheet) {
            Row({ space: 6 }) {
              Text('▾')
                .fontSize(10)
                .fontColor($r('app.color.text_tertiary'))
                .onClick((): void => {
                  this.open = false;
                })
              Text(t($r('app.string.at_res_title')))
                .fontSize(UiTokens.fsSecondary)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary_strong'))
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .padding({ top: 6, bottom: 2, left: 10, right: 10 })
          }

          // 页签内容滚动（TabContent 官方约束：内容过长不滚动，需页内嵌套
          // 滚动容器；Tabs 文档示例 6 同款 100% 高链）：每页 TabContent 内嵌
          // Scroll（height 100% = 页签区视口）包一层 Column，内容页内自滚；
          // 页签条在 Tabs 顶部、不在滚动流内 → 恒固定。nestedScroll 统一
          // SELF_FIRST/SELF_FIRST（Scroll 文档默认 SELF_ONLY 永不传给父）：
          // 内层滚到自身尽头后剩余手势交外层弹窗内容区 Scroll。
          Tabs({ index: RES_TAB_KEYS.indexOf(this.activeTab), barPosition: BarPosition.Start }) {
            // ① 技能 = 技能矩阵（Web L88-99 SkillCenter catalog+matrix 嵌入 →
            // App WorkerSkillMatrixPanel embedded）
            TabContent() {
              Scroll() {
                Column() {
                  if (this.mounted['skills'] === true || this.activeTab === 'skills') {
                    WorkerSkillMatrixPanel({
                      workerName: this.workerName,
                      team: this.team,
                      runtime: this.runtime,
                      l1: this.l1,
                      embedded: true,
                      onChanged: (): void => {
                        this.onChanged();
                      }
                    })
                  }
                }
                .width('100%')
              }
              .width('100%')
              .height('100%')
              .scrollBar(BarState.Auto)
              .nestedScroll({
                scrollForward: NestedScrollMode.SELF_FIRST,
                scrollBackward: NestedScrollMode.SELF_FIRST
              })
            }
            .tabBar(this.tabLabel('skills', t($r('app.string.at_res_tab_skills'))))
            // ② MCP = MCP Servers（Web L101-118 SkillCenter mcp 节嵌入 →
            // App WorkerMcpPanel embedded）
            TabContent() {
              Scroll() {
                Column() {
                  if (this.mounted['mcp'] === true || this.activeTab === 'mcp') {
                    WorkerMcpPanel({
                      workerName: this.workerName,
                      l1: this.l1,
                      embedded: true,
                      onChanged: (): void => {
                        this.onChanged();
                      }
                    })
                  }
                }
                .width('100%')
              }
              .width('100%')
              .height('100%')
              .scrollBar(BarState.Auto)
              .nestedScroll({
                scrollForward: NestedScrollMode.SELF_FIRST,
                scrollBackward: NestedScrollMode.SELF_FIRST
              })
            }
            .tabBar(this.tabLabel('mcp', t($r('app.string.at_res_tab_mcp'))))
            // ③ 频道 = 频道编辑器（Web L120-157）：runtime 门 → 禁用 + 说明，
            // 不渲染频道面板（避免无谓拨号）
            TabContent() {
              Scroll() {
                Column() {
                  if (this.channelsGated()) {
                    this.runtimeGateNotice()
                  } else if (this.mounted['channels'] === true || this.activeTab === 'channels') {
                    WorkerChannelsPanel({
                      workerName: this.workerName,
                      runtime: this.runtime,
                      l1: this.l1,
                      embedded: true,
                      // active 门（Web L146 同语义）：页签隐藏（保活中）停 30s 轮询
                      active: this.activeTab === 'channels',
                      onChanged: (): void => {
                        this.onChanged();
                      }
                    })
                  }
                }
                .width('100%')
              }
              .width('100%')
              .height('100%')
              .scrollBar(BarState.Auto)
              .nestedScroll({
                scrollForward: NestedScrollMode.SELF_FIRST,
                scrollBackward: NestedScrollMode.SELF_FIRST
              })
            }
            .tabBar(this.tabLabel('channels', t($r('app.string.at_res_tab_channels'))))
            .enabled(!this.channelsGated())
            // ④ 工具 = 内置工具（Web L159-170 WorkerTools 嵌入 →
            // App WorkerToolsPanel embedded）
            TabContent() {
              Scroll() {
                Column() {
                  if (this.mounted['tools'] === true || this.activeTab === 'tools') {
                    WorkerToolsPanel({
                      workerName: this.workerName,
                      embedded: true,
                      // onChanged 不传（原挂载语义：工具开关不改 CR，无需页面级刷新）
                    })
                  }
                }
                .width('100%')
              }
              .width('100%')
              .height('100%')
              .scrollBar(BarState.Auto)
              .nestedScroll({
                scrollForward: NestedScrollMode.SELF_FIRST,
                scrollBackward: NestedScrollMode.SELF_FIRST
              })
            }
            .tabBar(this.tabLabel('tools', t($r('app.string.at_res_tab_tools'))))
            // ⑤ 环境 = 环境变量 + 网关探测（Web WorkerEnvPanel 独立卡片 →
            // App 第五页签）：env 对所有 runtime 可用 → 无 runtime 门；
            // 门 = envEditable 字段驱动：仅显式 false（L2 遮蔽）
            // 不渲染；字段缺失照常渲染、面板内降级（Web
            // WorkerEnvPanel.tsx:373-376 同语义）
            TabContent() {
              Scroll() {
                Column() {
                  if (this.mounted['env'] === true || this.activeTab === 'env') {
                    WorkerEnvPanel({
                      workerName: this.workerName,
                      l1: this.l1,
                      runtime: this.runtime,
                      embedded: true,
                      onChanged: (): void => {
                        this.onChanged();
                      }
                    })
                  }
                }
                .width('100%')
              }
              .width('100%')
              .height('100%')
              .scrollBar(BarState.Auto)
              .nestedScroll({
                scrollForward: NestedScrollMode.SELF_FIRST,
                scrollBackward: NestedScrollMode.SELF_FIRST
              })
            }
            .tabBar(this.tabLabel('env', t($r('app.string.at_res_tab_env'))))
          }
          .scrollable(false)
          .width('100%')
          // 弹窗（宿主 noScroll）下吃满剩余高度 → 页签条吸顶、各页签内容
          // 独立滚动（TabContent Scroll height 100% 链）；内联 0 = 不占剩余
          // 空间，维持原内容自高
          .layoutWeight(this.sheet ? 1 : 0)
          .padding({ left: 10, right: 10, bottom: 8 })
          .onChange((index: number): void => {
            const key: string = RES_TAB_KEYS[index];
            // 门控频道页签兜底门（主门 = TabContent.enabled(false)）：仍被
            // 切中时不更新 activeTab/mounted（受控 index 回弹，不渲染面板）
            if (key !== 'channels' || !this.channelsGated()) {
              this.showTab(key);
            }
          })
        }
        .width('100%')
        // 弹窗高度链：sheet 下吃满宿主 noScroll 视口（TabContent Scroll
        // height 100% 才有确定参照）；内联 auto = 原内容自高
        .height(this.sheet ? '100%' : 'auto')
        .alignItems(HorizontalAlign.Start)
        .borderRadius(this.sheet ? 0 : 8)
        .border({ width: this.sheet ? 0 : 1, color: this.sheet ? Color.Transparent : $r('app.color.line') })
        .backgroundColor(this.sheet ? Color.Transparent : $r('app.color.card_bg'))
      }
    }
    .width('100%')
    // 弹窗高度链根（宿主 noScroll 视口 100%）；内联 auto = 原内容自高
    .height(this.sheet ? '100%' : 'auto')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: this.sheet ? 0 : 8, left: this.sheet ? 0 : 22 })
  }
}
