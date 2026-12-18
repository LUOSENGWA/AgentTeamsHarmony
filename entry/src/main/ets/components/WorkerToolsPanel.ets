/*
 * WorkerToolsPanel.ets —— per-Worker 内置工具开关折叠面板（插件
 * components/WorkerTools.tsx 移植，参照源只读；消费上游 #1255，issue #1254；
 * 端点与门判定/文案纯函数正源 services/AtTeam.ets）。
 *
 * 契约（与 Web 面板头注释同源）：
 * - 读：GET /workers/{name}/tools → { tools, total }；只含状态，配置值在
 *   Controller 代理边界已剔除（fail-closed：前端永不展示配置内容，
 *   requiresConfig 只做「需配置」徽章）。
 * - 写：PATCH /workers/{name}/tools/{tool} 单键 {enabled}|{asyncExecution}
 *   （声明式、幂等可重试）→ 返回更新后的 WorkerToolInfo。
 * - 版本门：404 = Controller 无 #1255 端点（未升级）或防探测 → 整节占位
 *   说明（占位文案覆盖两种情况，不可区分，Web 同口径）。
 * - 只读门：PATCH 403（团队 Leader 只读 / L2 跨团队写）→ 整节转只读
 *   （开关禁用）+ 提示。
 *
 * 交互口径（与 Web 同源）：
 * - 惰性加载：宽屏默认收起，首次展开才拉；加载一次后折叠/展开不重拉
 *   （Web useEffect+loadedRef 同款）；刷新按钮手动重置重拉。
 * - 单 Worker 上下文：worker 详情区天然单 worker，不做选择器
 *   （Web workers.length===1 定显名字同款）。
 * - 开关：乐观更新 + 失败回滚；成功文案 PATCH 确认后才给（不做乐观 toast——
 *   「提示说成功、实际回滚」的错位不允许，Web toast 后置同口径）；busy
 *   期间开关禁用。
 * - 成功文案 = AtTeam.toolToggleMessage 四分支纯函数（与开关终态严格一致）；
 *   成功/失败走内联 msg 行（对齐 WorkerLlmTuningPanel setMsg 模式，仓内
 *   一致，不用真 toast）。
 *
 * @Component 口径：有编辑态（@State tools/busy/readOnly/loadState）→ struct
 * 合法（codelinter avoid-overusing-custom-component-check 只标无状态 struct；
 * 若纯展示应改 LlmTuningFields 的顶层 @Builder+参数对象形态）。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import {
  WorkerToolInfo, fetchWorkerTools, patchWorkerTool,
  httpStatusOf, toolsLoadGateOf, toolsPatchGateOf, toolToggleMessage,
  ToolGroupSection, toolsGrouped
} from '../services/AtTeam';
import { hostContext } from '../services/HostContext';

@Component
export struct WorkerToolsPanel {
  workerName: string = '';
  // L1 账号（保留 prop：Web WorkerTools 无 l1 门——只读门纯由服务端 403
  // 判定、前端转只读；保留与 WorkerLlmTuningPanel 挂载签名对称）
  l1: boolean = false;
  // 开关成功后回调（可选；工具开关不改 CR → TeamPage 不必 loadAll，默认不传）
  onChanged: () => void = (): void => {};
  // 嵌入模式（Web WorkerResourcePanel 嵌入同语义）：true = 宿主于资源管理
  // 容器页签——隐藏自身段头（容器页签即标题），内容恒展开渲染（open 恒 true、
  // 无收起响应），卡片外框/缩进 margin 由容器接管（避免双框）。默认 false =
  // 原独立挂载行为不变（直接挂载路径退役但保留可用）。
  embedded: boolean = false;

  @State open: boolean = false;
  // ''(未加载) | 'loading' | '404'(版本门占位) | 'err'(加载失败) | 'ready'
  @State loadState: string = '';
  @State loadError: string = '';
  @State tools: WorkerToolInfo[] = [];
  // PATCH 403 → 整节只读（开关禁用）
  @State readOnly: boolean = false;
  // '' | 'enabled' | 'asyncExecution'（在途字段；busy 期间两开关全禁）
  @State busy: string = '';
  // 已收起的分组键（Web Collapse defaultActiveKey=全部组展开 → 收起集初始空）
  @State collapsedGroups: string[] = [];
  @State msgKind: string = '';   // '' | 'ok' | 'err'
  @State msgText: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private conn: AtConnection | null = null;
  // 惰性加载：加载一次后不重拉（Web loadedRef 同款；刷新按钮手动重置）
  private loaded: boolean = false;
  private cancelled: boolean = false;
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
    void this.initPanel();
  }

  private async refreshConnection(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
  }

  // 初始化：conn 就绪后（refreshConnection 为 async，aboutToAppear 内同步
  // expand 会取到 null 直接空返回）——embedded 模式页签首挂即显，走原
  // expand 惰性加载路径（Web WorkerResourcePanel 懒挂载首显才取数同语义）
  private async initPanel(): Promise<void> {
    await this.refreshConnection();
    if (this.embedded && !this.cancelled) {
      this.expand();
    }
  }

  aboutToDisappear(): void {
    this.cancelled = true;
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // ---------- 加载（惰性，单 GET） ----------

  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.loadState = 'loading';
    this.loadError = '';
    this.setMsg('', '');
    try {
      const list: WorkerToolInfo[] = await fetchWorkerTools(c, this.workerName);
      if (this.cancelled) {
        return;
      }
      this.tools = list;
      // 刷新成功重置只读（Controller 升级/权限恢复后写权回来；Web sel 变更同款）
      this.readOnly = false;
      this.loadState = 'ready';
      this.loaded = true;
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      // 404 = 版本门（无 #1255 端点 / 防探测）；其他非 2xx/网络错误 = 通用失败
      this.loadState = toolsLoadGateOf(httpStatusOf(err));
      this.loadError = err.message;
      this.tools = [];
    }
  }

  private expand(): void {
    this.open = true;
    // 惰性：首次展开才拉（折叠态不发起 GET；Web useEffect+loadedRef 同款）
    if (!this.loaded) {
      void this.load();
    }
  }

  private collapse(): void {
    this.open = false;
  }

  // ---------- 开关（乐观更新 + 失败回滚 + PATCH 确认后提示） ----------

  private findIndex(tool: string): number {
    for (let i = 0; i < this.tools.length; i++) {
      if (this.tools[i].name === tool) {
        return i;
      }
    }
    return -1;
  }

  // 单字段回写（新数组整体重赋触发重渲染；ForEach key 含终态 → 该行重建）
  private applyField(idx: number, field: string, value: boolean): void {
    const next: WorkerToolInfo[] = [];
    for (let i = 0; i < this.tools.length; i++) {
      const item: WorkerToolInfo = this.tools[i];
      if (i === idx) {
        if (field === 'enabled') {
          item.enabled = value;
        } else {
          item.asyncExecution = value;
        }
      }
      next.push(item);
    }
    this.tools = next;
  }

  // 服务端返回全对象覆盖本地行（Web updated 合并同款；name 域内以 idx 定位）
  private applyUpdated(idx: number, updated: WorkerToolInfo): void {
    const next: WorkerToolInfo[] = [];
    for (let i = 0; i < this.tools.length; i++) {
      next.push(i === idx ? updated : this.tools[i]);
    }
    this.tools = next;
  }

  private async toggle(tool: string, field: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy.length > 0 || this.readOnly || this.loadState !== 'ready') {
      return;
    }
    const idx: number = this.findIndex(tool);
    if (idx < 0) {
      return;
    }
    const cur: WorkerToolInfo = this.tools[idx];
    const value: boolean = field === 'enabled' ? !cur.enabled : !cur.asyncExecution;
    this.busy = field;
    this.setMsg('', '');
    // 乐观更新（Web setTools map 同款）
    this.applyField(idx, field, value);
    try {
      const updated: WorkerToolInfo = await patchWorkerTool(c, this.workerName, tool, field, value);
      if (this.cancelled) {
        return;
      }
      this.applyUpdated(idx, updated);
      // 成功文案 PATCH 确认后才给（Web toast.success 后置同口径；仓内一致：
      // 内联 msg 行，不做乐观 toast）
      this.setMsg('ok', toolToggleMessage(tool, field, value));
      this.onChanged();
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      // 失败回滚
      this.applyField(idx, field, !value);
      const err: Error = e instanceof Error ? e : new Error(String(e));
      if (toolsPatchGateOf(httpStatusOf(err)) === 'readonly') {
        // 403 → 整节只读（开关禁用）+ 提示（Web setReadOnly + Alert 同款）
        this.readOnly = true;
        this.setMsg('err', t($r('app.string.at_tools_readonly')));
      } else {
        this.setMsg('err', `${t($r('app.string.at_tools_modify_failed'))}：${err.message}`);
      }
    } finally {
      this.busy = '';
    }
  }

  private setMsg(kind: string, text: string): void {
    this.msgKind = kind;
    this.msgText = text;
  }

  // ---------- 分组（Web 分类折叠卡片同语义） ----------

  // 组展开态（Web Collapse defaultActiveKey=全组 → 不在收起集内 = 展开）
  private isGroupOpen(g: string): boolean {
    return this.collapsedGroups.indexOf(g) < 0;
  }

  private toggleGroup(g: string): void {
    if (this.collapsedGroups.indexOf(g) >= 0) {
      this.collapsedGroups = this.collapsedGroups.filter((x: string): boolean => x !== g);
    } else {
      this.collapsedGroups = [...this.collapsedGroups, g];
    }
  }

  // 组键 → 组标签 i18n（Web TOOL_GROUP_ZH：文件/网络/媒体/智能体/运行时/迁移/其他）
  private groupLabelOf(g: string): Resource {
    if (g === 'files') {
      return $r('app.string.at_tools_grp_files');
    }
    if (g === 'web') {
      return $r('app.string.at_tools_grp_web');
    }
    if (g === 'media') {
      return $r('app.string.at_tools_grp_media');
    }
    if (g === 'agents') {
      return $r('app.string.at_tools_grp_agents');
    }
    if (g === 'runtime') {
      return $r('app.string.at_tools_grp_runtime');
    }
    if (g === 'migration') {
      return $r('app.string.at_tools_grp_migration');
    }
    return $r('app.string.at_tools_grp_other');
  }

  // 固定组序聚合（build/@Builder 体禁局部变量 → 经方法调用）
  private groupedTools(): ToolGroupSection[] {
    return toolsGrouped(this.tools);
  }

  // ---------- UI ----------

  @Builder
  collapsedHeader() {
    Row({ space: 6 }) {
      Text('▸')
        .fontSize(10)
        .fontColor($r('app.color.text_tertiary'))
      Text(t($r('app.string.at_tools_title')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
    }
    .width('100%')
    .padding({ top: 6, bottom: 6, left: 10, right: 10 })
    .borderRadius(8)
    .border({ width: 1, color: $r('app.color.line') })
    .onClick((): void => {
      this.expand();
    })
  }

  // 单分组节（Web Collapse item：头=组名+(计数)，默认全展开、点头戴收放）
  @Builder
  groupSection(sec: ToolGroupSection) {
    Row({ space: 6 }) {
      Text(this.isGroupOpen(sec.group) ? '▾' : '▸')
        .fontSize(10)
        .fontColor($r('app.color.text_tertiary'))
      Text(t(this.groupLabelOf(sec.group)))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
      Text(`(${sec.tools.length})`)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
      Blank()
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 4, bottom: 4 })
    .onClick((): void => {
      this.toggleGroup(sec.group);
    })
    if (this.isGroupOpen(sec.group)) {
      ForEach(sec.tools, (tool: WorkerToolInfo): void => {
        this.toolRow(tool)
      }, (tool: WorkerToolInfo): string =>
        // key 含开关终态：乐观更新/服务端覆盖后 key 变 → 行重建（防同 key 复用旧行）
        `${tool.name}|${tool.enabled ? 1 : 0}|${tool.asyncExecution ? 1 : 0}`)
    }
  }

  // 单工具行（Web 表格列压行式）：icon（emoji 文本，无=默认扳手）+ name
  // （monospace）+ 需配置徽章（warning 色）+ 描述（单行截断，空=-）
  // + 两开关（启用 / 异步执行，Toggle Switch 小尺寸语义）
  @Builder
  toolRow(tool: WorkerToolInfo) {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Text(tool.icon.length > 0 ? tool.icon : '🔧')
          .fontSize(UiTokens.fsSecondary)
        Text(tool.name)
          .fontSize(UiTokens.fsSecondary)
          .fontFamily('monospace')
          .fontColor($r('app.color.text_primary_strong'))
        if (tool.requiresConfig) {
          // requiresConfig 只做徽章——工具配置值可能含凭据，永不展示（fail-closed）
          Text(t($r('app.string.at_tools_needs_config')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor($r('app.color.warning_bg'))
        }
        Text(tool.description.length > 0 ? tool.description : '-')
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Row({ space: 16 }) {
        Row({ space: 4 }) {
          Text(t($r('app.string.at_tools_col_enabled')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
          Toggle({ type: ToggleType.Switch, isOn: tool.enabled })
            .selectedColor(accentColor(this.isDark))
            .enabled(!this.readOnly && this.busy.length === 0)
            .onChange((on: boolean): void => {
              void this.toggle(tool.name, 'enabled');
            })
        }
        .alignItems(VerticalAlign.Center)
        Row({ space: 4 }) {
          Text(t($r('app.string.at_tools_col_async')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
          Toggle({ type: ToggleType.Switch, isOn: tool.asyncExecution })
            .selectedColor(accentColor(this.isDark))
            .enabled(!this.readOnly && this.busy.length === 0)
            .onChange((on: boolean): void => {
              void this.toggle(tool.name, 'asyncExecution');
            })
        }
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(8)
    .borderRadius(6)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line') })
  }

  @Builder
  panelBody() {
    if (this.loadState.length === 0 || this.loadState === 'loading') {
      Text(t($r('app.string.at_tools_loading')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
    }
    if (this.loadState === '404') {
      // 版本门占位（Web Alert info + description 同形；占位文案覆盖「版本较低」
      // 与「无该 Worker 访问权」两种不可区分情况）
      Column({ space: 4 }) {
        Text(t($r('app.string.at_tools_gate_404')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_primary_strong'))
        Text(t($r('app.string.at_tools_gate_404_sub')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(8)
      .borderRadius(8)
      .backgroundColor($r('app.color.card_surface'))
      .border({ width: 1, color: $r('app.color.line') })
    }
    if (this.loadState === 'err') {
      Column({ space: 6 }) {
        Text(`${t($r('app.string.at_tools_load_failed'))}：${this.loadError}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
        Button(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsChip)
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(13)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .stateEffect(false)
          .onClick((): void => {
            this.loaded = false;
            void this.load();
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(8)
      .borderRadius(8)
      .backgroundColor($r('app.color.danger_bg'))
    }
    if (this.loadState === 'ready') {
      // 只读门提示（Web Alert warning 同形；403 后开关全禁）
      if (this.readOnly) {
        Text(t($r('app.string.at_tools_readonly')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
      }
      if (this.tools.length === 0) {
        // 空态（Web grouped.length===0 → Alert「无内置工具」同形）
        Text(t($r('app.string.at_tools_empty')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      } else {
        // 分类折叠卡片（Web Collapse defaultActiveKey=全展开；组序/计数同源）
        ForEach(this.groupedTools(), (sec: ToolGroupSection): void => {
          this.groupSection(sec)
        }, (sec: ToolGroupSection): string => `grp:${sec.group}`)
      }
    }
    if (this.msgText.length > 0) {
      Text(this.msgText)
        .fontSize(UiTokens.fsCaption)
        .fontColor(this.msgKind === 'ok' ? $r('app.color.status_success') : $r('app.color.status_error'))
        .width('100%')
    }
  }

  build() {
    Column() {
      if (!this.embedded && !this.open) {
        this.collapsedHeader()
      } else {
        Column({ space: 8 }) {
          Row({ space: 6 }) {
            // embedded：隐藏 ▾ + 标题（容器页签即标题；Web sheet 去折叠标题行同语义）
            if (!this.embedded) {
              Text('▾')
                .fontSize(10)
                .fontColor($r('app.color.text_tertiary'))
                .onClick((): void => {
                  this.collapse();
                })
              Text(t($r('app.string.at_tools_title')))
                .fontSize(UiTokens.fsSecondary)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary_strong'))
            }
            // 单 Worker 上下文：定显名字（Web workers.length===1 同款，无选择器）
            Text(this.workerName)
              .fontSize(UiTokens.fsChip)
              .fontFamily('monospace')
              .fontColor($r('app.color.text_secondary'))
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(UiTokens.chipRadius)
              .backgroundColor($r('app.color.card_surface'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Blank()
            Button(t($r('app.string.common_refresh')))
              .fontSize(UiTokens.fsChip)
              .height(26)
              .padding({ left: 10, right: 10 })
              .borderRadius(13)
              .fontColor(Color.White)
              .backgroundColor(accentColor(this.isDark))
              .stateEffect(false)
              .enabled(this.busy.length === 0 && this.loadState !== 'loading')
              .onClick((): void => {
                this.loaded = false;
                void this.load();
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          this.panelBody()
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        // embedded：卡片外框/内 padding 由容器接管（避免双框）
        .padding(this.embedded ? 0 : 10)
        .borderRadius(this.embedded ? 0 : 8)
        .border({ width: this.embedded ? 0 : 1, color: this.embedded ? Color.Transparent : $r('app.color.line') })
        .backgroundColor(this.embedded ? Color.Transparent : $r('app.color.card_bg'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: this.embedded ? 0 : 8, left: this.embedded ? 0 : 22 })
  }
}
