/*
 * WorkerMcpPanel.ets —— per-Worker MCP Servers 折叠面板（插件
 * components/SkillCenterMcp.tsx McpCard + McpEditDrawer 移植；Web 版是
 * SkillCenter 多 Worker 卡 + 抽屉编辑，本版为 App A 单 Worker 上下文，
 * 抽屉改为面板内行内编辑）。
 *
 * 契约（对齐 Web SkillCenter.tsx saveMcp L464-499 / SkillCenterMcp.tsx）：
 * - 读：Worker CR 顶层 mcpServers 数组（GET /workers/{name}，
 *   fetchWorkerMcpServers → parseWorker 同款解析）。
 * - 写：PUT /workers/{name} mcpServers 整字段替换（声明式全量，非 diff）——
 *   cleanMcpServers(draft)：空 name 行丢弃 / name+url trim / transport
 *   空不发键（updateWorker 序列化对齐 Web spread `...(m.transport ?
 *   { transport } : {})`）。
 * - 权限：L1 可写；L2 只读（编辑入口隐藏 + 标题注「L2 只读」；写权限待
 *   上游 elevated capability 设计）。
 *
 * 交互口径（段头家族，WorkerLlmTuningPanel 同款）：
 * - 惰性加载：宽屏默认收起，首次展开才拉（折叠态不发起 GET）；加载一次
 *   后折叠/展开不重拉（保留编辑态，Web loadedRef 同款）。
 * - 展示态：mcpServers 列表，每行 = name（monospace）+ url（次级文本，
 *   长 url 换行不顶破容器——Web 竖屏修复同款）+ transport 徽章（有则显）；
 *   空列表 → 「无 MCP」占位。
 * - 编辑态（l1 点「编辑」触发）：每行三输入（name/url/transport）+ 删行
 *   钮；底部「添加一行」；「保存」「取消」。（Web Drawer grid
 *   1fr/1.4fr/0.8fr/36px 手机适配为两行。）
 * - 保存：cleanMcpServers → updateWorker(hasMcpServers=true) → 成功内联
 *   提示 + 展示刷新 + onChanged；403 → 无权限提示；其余失败 →
 *   failText/e.message（setMsg 模式，不用真 toast）。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import {
  McpServerInfo, WorkerUpdatePayload,
  fetchWorkerMcpServers, cleanMcpServers, updateWorker
} from '../services/AtTeam';
import { hostContext } from '../services/HostContext';

@Component
export struct WorkerMcpPanel {
  workerName: string = '';
  // L1 账号（controller token）→ 可编辑；false = 只读（编辑入口隐藏+标题注）
  l1: boolean = false;
  // 保存成功后回调（TeamPage loadAll 刷新 worker 详情侧）
  onChanged: () => void = (): void => {};
  // 嵌入模式（Web WorkerResourcePanel 嵌入同语义）：true = 宿主于资源管理
  // 容器页签——隐藏自身段头（容器页签即标题），内容恒展开渲染（open 恒 true、
  // 无收起响应），卡片外框/缩进 margin 由容器接管（避免双框）。默认 false =
  // 原独立挂载行为不变（直接挂载路径退役但保留可用）。
  embedded: boolean = false;

  @State open: boolean = false;
  // 'loading' | 'ready' | 'error'
  @State loadState: string = 'loading';
  @State loadError: string = '';
  // 编辑态（l1 点「编辑」进入；Web McpEditDrawer 抽屉改行内）
  @State editing: boolean = false;
  @State saving: boolean = false;
  // 展示列表（= 服务端实读 mcpServers；保存成功后同步为 clean 值）
  @State list: McpServerInfo[] = [];
  // 编辑草稿（整体重赋触发重渲染，LLM 面板 draft 同款口径）
  @State draft: McpServerInfo[] = [];
  @State msgKind: string = '';   // '' | 'ok' | 'err'
  @State msgText: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private conn: AtConnection | null = null;
  // 惰性加载：加载一次后不重拉（保留编辑态；Web loadedRef 同款）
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

  // ---------- 加载（惰性） ----------

  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.loadState = 'loading';
    this.loadError = '';
    this.setMsg('', '');
    try {
      const res: McpServerInfo[] = await fetchWorkerMcpServers(c, this.workerName);
      if (this.cancelled) {
        return;
      }
      this.list = res;
      this.loaded = true;
      this.loadState = 'ready';
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      this.loadState = 'error';
      this.loadError = e instanceof Error ? e.message : String(e);
    }
  }

  private expand(): void {
    this.open = true;
    // 惰性：首次展开才拉（折叠态不发起 GET；Web loadedRef 同款）
    if (!this.loaded) {
      void this.load();
    }
  }

  private collapse(): void {
    this.open = false;
  }

  // ---------- 编辑 / 保存 / 取消 ----------

  // 标题（Web 卡题同款口径：L2 注只读；写权限待上游 elevated capability 设计）
  private titleText(): string {
    const base: string = t($r('app.string.at_mcp_title'));
    return this.l1 ? base : `${base}${t($r('app.string.at_mcp_l2_note'))}`;
  }

  // 进入编辑：draft = 当前 list 深拷贝（Web openMcpEdit (m) => ({...m}) 同款）
  private startEdit(): void {
    const next: McpServerInfo[] = [];
    for (const m of this.list) {
      const c: McpServerInfo = new McpServerInfo();
      c.name = m.name;
      c.url = m.url;
      c.transport = m.transport;
      next.push(c);
    }
    this.draft = next;
    this.editing = true;
    this.setMsg('', '');
  }

  // 字段回写（整体重赋触发重渲染；LLM 面板 onField 同款口径）
  private onDraftField(index: number, key: string, value: string): void {
    const next: McpServerInfo[] = [];
    for (let i = 0; i < this.draft.length; i++) {
      const m: McpServerInfo = new McpServerInfo();
      m.name = this.draft[i].name;
      m.url = this.draft[i].url;
      m.transport = this.draft[i].transport;
      if (key === 'name') {
        m.name = value;
      } else if (key === 'url') {
        m.url = value;
      } else {
        m.transport = value;
      }
      next.push(m);
    }
    this.draft = next;
    this.setMsg('', '');
  }

  private removeDraftRow(index: number): void {
    const next: McpServerInfo[] = [];
    for (let i = 0; i < this.draft.length; i++) {
      if (i !== index) {
        next.push(this.draft[i]);
      }
    }
    this.draft = next;
    this.setMsg('', '');
  }

  // 添加一行（Web「添加 MCP」{ name: "", url: "" }；App A 键名「添加一行」）
  private addDraftRow(): void {
    const m: McpServerInfo = new McpServerInfo();
    const next: McpServerInfo[] = [];
    for (const d of this.draft) {
      next.push(d);
    }
    next.push(m);
    this.draft = next;
    this.setMsg('', '');
  }

  private cancelEdit(): void {
    this.editing = false;
    this.setMsg('', '');
  }

  private async save(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.saving || !this.l1) {
      return;
    }
    this.saving = true;
    this.setMsg('', '');
    try {
      // clean 规则（Web saveMcp L483-489 同款）：空 name 行丢弃 / trim /
      // transport 空不发键（updateWorker 序列化处）
      const clean: McpServerInfo[] = cleanMcpServers(this.draft);
      const p: WorkerUpdatePayload = new WorkerUpdatePayload();
      p.hasMcpServers = true; // 整字段替换（空数组 = 清空全部）
      p.mcpServers = clean;
      const r = await updateWorker(c, this.workerName, p);
      if (this.cancelled) {
        return;
      }
      if (!r.ok) {
        // 403 = Controller 拒绝当前角色（mutate failText 归一为 'HTTP 403: ...'）
        if (r.failText.startsWith('HTTP 403')) {
          this.setMsg('err', t($r('app.string.at_mcp_perm_denied')));
        } else {
          this.setMsg('err', r.failText.length > 0 ? r.failText : t($r('app.string.at_mcp_save_failed')));
        }
        return;
      }
      // 服务端已接受 = 新值 → 展示刷新 + 退出编辑（Web setMcpMap 同款）
      this.list = clean;
      this.editing = false;
      this.setMsg('ok', tf($r('app.string.at_mcp_saved'), this.workerName));
      this.onChanged();
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      this.setMsg('err', e instanceof Error ? e.message : String(e));
    } finally {
      this.saving = false;
    }
  }

  private setMsg(kind: string, text: string): void {
    this.msgKind = kind;
    this.msgText = text;
  }

  // ---------- UI ----------

  @Builder
  collapsedHeader() {
    Row({ space: 6 }) {
      Text('▸')
        .fontSize(10)
        .fontColor($r('app.color.text_tertiary'))
      Text(this.titleText())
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
      this.expand();
    })
  }

  // 展示态单行（Web 竖屏修复同款：名称可收缩 + 长 url 换行不顶破容器）
  @Builder
  viewRow(m: McpServerInfo) {
    Column({ space: 2 }) {
      Row({ space: 6 }) {
        Text(m.name)
          .fontFamily('HarmonyOS Sans Mono')
          .fontSize(UiTokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        // transport 徽章（有则显；Web cyan Tag → 中性描边徽章）
        if (m.transport.length > 0) {
          Text(m.transport)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            .borderRadius(4)
            .border({ width: 1, color: $r('app.color.line') })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (m.url.length > 0) {
        Text(m.url)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .fontFamily('HarmonyOS Sans Mono')
          .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // 展示态（空列表 → 「无 MCP」占位；编辑入口 L1-only）
  @Builder
  viewSection() {
    if (this.list.length === 0) {
      Text(t($r('app.string.at_mcp_none')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
    } else {
      ForEach(this.list, (m: McpServerInfo) => {
        this.viewRow(m)
      }, (m: McpServerInfo, i: number) => `wmcp:${i}:${m.name}`)
    }
    if (this.l1) {
      Row() {
        Button(t($r('app.string.common_edit')))
          .fontSize(UiTokens.fsChip)
          .height(26)
          .padding({ left: 12, right: 12 })
          .borderRadius(13)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .stateEffect(false)
          .onClick((): void => {
            this.startEdit();
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .alignItems(VerticalAlign.Center)
      .margin({ top: 4 })
    }
  }

  // 编辑态单行（Web Drawer grid 1fr/1.4fr/0.8fr/36px → 手机两行：
  // name+url 一行，transport+删行钮一行）
  @Builder
  draftRow(m: McpServerInfo, i: number) {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        TextInput({ text: m.name, placeholder: t($r('app.string.at_mcp_ph_name')) })
          .fontSize(UiTokens.fsCaption)
          .height(40)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .layoutWeight(1)
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .border({ width: 1, color: $r('app.color.line') })
          .fontColor($r('app.color.text_primary_strong'))
          .onChange((v: string): void => {
            this.onDraftField(i, 'name', v);
          })
        TextInput({ text: m.url, placeholder: t($r('app.string.at_mcp_ph_url')) })
          .fontSize(UiTokens.fsCaption)
          .height(40)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .layoutWeight(1)
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .border({ width: 1, color: $r('app.color.line') })
          .fontColor($r('app.color.text_primary_strong'))
          .onChange((v: string): void => {
            this.onDraftField(i, 'url', v);
          })
      }
      .width('100%')
      Row({ space: 6 }) {
        TextInput({ text: m.transport, placeholder: t($r('app.string.at_mcp_ph_transport')) })
          .fontSize(UiTokens.fsCaption)
          .height(40)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .layoutWeight(1)
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .border({ width: 1, color: $r('app.color.line') })
          .fontColor($r('app.color.text_primary_strong'))
          .onChange((v: string): void => {
            this.onDraftField(i, 'transport', v);
          })
        Button(t($r('app.string.at_mcp_del')))
          .fontSize(UiTokens.fsChip)
          .height(30)
          .padding({ left: 10, right: 10 })
          .borderRadius(15)
          .fontColor($r('app.color.status_error'))
          .backgroundColor($r('app.color.danger_bg'))
          .stateEffect(false)
          .onClick((): void => {
            this.removeDraftRow(i);
          })
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // 编辑态（草稿行 + 添加一行 + 保存/取消）
  @Builder
  editSection() {
    Column({ space: 8 }) {
      ForEach(this.draft, (m: McpServerInfo, i: number) => {
        this.draftRow(m, i)
      }, (m: McpServerInfo, i: number) => `wdraft:${i}`)
      Button(t($r('app.string.at_mcp_add_row')))
        .fontSize(UiTokens.fsChip)
        .height(26)
        .padding({ left: 10, right: 10 })
        .borderRadius(13)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .stateEffect(false)
        .onClick((): void => {
          this.addDraftRow();
        })
      Row({ space: 8 }) {
        Button(t($r('app.string.common_save')))
          .fontSize(UiTokens.fsChip)
          .height(30)
          .padding({ left: 16, right: 16 })
          .borderRadius(15)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .enabled(!this.saving)
          .stateEffect(false)
          .onClick((): void => {
            void this.save();
          })
        Button(t($r('app.string.common_cancel')))
          .fontSize(UiTokens.fsChip)
          .height(30)
          .padding({ left: 16, right: 16 })
          .borderRadius(15)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .enabled(!this.saving)
          .stateEffect(false)
          .onClick((): void => {
            this.cancelEdit();
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  panelBody() {
    if (this.loadState === 'loading') {
      Text(t($r('app.string.at_mcp_loading')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
    }
    if (this.loadState === 'error') {
      Column({ space: 6 }) {
        Text(`${t($r('app.string.at_mcp_load_failed'))}：${this.loadError}`)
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
      // 单 Worker 上下文：定显 worker 名（Web 卡内 w.name 同款，无选择器）
      Text(this.workerName)
        .fontFamily('HarmonyOS Sans Mono')
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      if (this.editing) {
        this.editSection()
      } else {
        this.viewSection()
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
          // embedded：整段头行不渲染（本面板段头只有 ▾+标题，无动作钮；
          // 容器页签即标题；Web sheet 去折叠标题行同语义）
          if (!this.embedded) {
            Row({ space: 6 }) {
              Text('▾')
                .fontSize(10)
                .fontColor($r('app.color.text_tertiary'))
                .onClick((): void => {
                  this.collapse();
                })
              Text(this.titleText())
                .fontSize(UiTokens.fsSecondary)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary_strong'))
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          }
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
