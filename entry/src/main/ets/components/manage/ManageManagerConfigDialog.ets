/*
 * Manager 配置编辑弹窗（插件 ManagerDetailPane 5 编辑器 Modal 1:1，
 * 移动端形态差异：5 个独立 Modal → 单弹窗 5 页签，文档化）。
 * 页签 = SOUL.md / AGENTS.md / Skills / MCP / Env（插件卡片顺序）；
 * 打开即 fetchManagerFull 读完整 spec 并初始化草稿（重试保留草稿）。
 * 保存语义 1:1（UpdateManagerRequest omitempty 合并语义）：
 *   - soul/agents：Controller 仅应用非空 → 空内容拦截（有既有值 =
 *     warning 保留原值不发）；
 *   - skills：trim/去重 PUT {skills}（数组 = 整表替换）；
 *   - mcp：未完成行（name/url 一空一非空）拦截；过滤双非空
 *     PUT {mcpServers} 整表替换（清空全部 = 保存空表）；transport
 *     非空才发键（对齐 Web spread 同款）；
 *   - env：未完成行（key 空 && value 非空）拦截；跳空键
 *     PUT {env}（旧 Controller 无 env 字段 → 静默忽略，无害）。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { ManagerFullDetail, fetchManagerFull, updateManager } from '../../services/AtTeam';
import { DialogFrame } from '../DialogFrame';
import { hostContext } from '../../services/HostContext';
import { showToast } from '../PromptUtil';

class McpRowDraft {
  name: string = '';
  url: string = '';
  transport: string = '';
}

class EnvRowDraft {
  key: string = '';
  value: string = '';
}

@Component
export struct ManageManagerConfigDialog {
  conn: AtConnection | null = null;
  @Prop managerName: string = '';
  // 打开时定位的页签（宿主从对应摘要卡进入）
  @Prop initialKind: string = 'soul';
  onClose: () => void = (): void => {};
  onSaved: () => void = (): void => {};

  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 'loading' | 'error' | 'ready'
  @State loadState: string = 'loading';
  @State loadError: string = '';
  @State tab: string = 'soul';
  @State saving: boolean = false;
  // 草稿（首次 ready 初始化；失败重试保留）
  @State soulDraft: string = '';
  @State agentsDraft: string = '';
  @State skillsDraft: string[] = [];
  @State skillsInput: string = '';
  @State mcpRows: McpRowDraft[] = [];
  @State envRows: EnvRowDraft[] = [];
  private draftsInit: boolean = false;
  private full: ManagerFullDetail | null = null;
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    const k: string = this.initialKind;
    this.tab = (k === 'agents' || k === 'skills' || k === 'mcp' || k === 'env') ? k : 'soul';
    void this.loadFull();
  }

  aboutToDisappear(): void {
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async loadFull(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.managerName.length === 0) {
      this.loadState = 'ready';
      return;
    }
    this.loadState = 'loading';
    this.loadError = '';
    try {
      const f: ManagerFullDetail = await fetchManagerFull(c, this.managerName);
      this.full = f;
      if (!this.draftsInit) {
        this.draftsInit = true;
        this.soulDraft = f.soul;
        this.agentsDraft = f.agents;
        this.skillsDraft = f.skills.slice();
        const mrows: McpRowDraft[] = [];
        for (const m of f.mcpServers) {
          const r: McpRowDraft = new McpRowDraft();
          r.name = m.name;
          r.url = m.url;
          r.transport = m.transport;
          mrows.push(r);
        }
        this.mcpRows = mrows;
        const erows: EnvRowDraft[] = [];
        const keys: string[] = Object.keys(f.env);
        for (const k of keys) {
          const r: EnvRowDraft = new EnvRowDraft();
          r.key = k;
          r.value = f.env[k] ?? '';
          erows.push(r);
        }
        this.envRows = erows;
      }
      this.loadState = 'ready';
    } catch (e) {
      const err: Error = e instanceof Error ? e : new Error(String(e));
      this.loadError = err.message;
      // 已有草稿（重取失败）→ 保留可编辑，不退回错误页
      this.loadState = this.draftsInit ? 'ready' : 'error';
    }
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  // ── Skills（自由输入 chip）──
  private addSkill(): void {
    const v: string = this.skillsInput.trim();
    if (v.length === 0) {
      return;
    }
    this.skillsInput = '';
    if (this.skillsDraft.indexOf(v) >= 0) {
      return;
    }
    const next: string[] = this.skillsDraft.slice();
    next.push(v);
    this.skillsDraft = next;
  }

  private removeSkill(i: number): void {
    this.skillsDraft = this.skillsDraft.filter((_s: string, j: number): boolean => j !== i);
  }

  // ── 行草稿不可变更新（每行编辑 → 新实例 + 新数组）──
  private updateMcpRow(i: number, patch: string, value: string): void {
    const next: McpRowDraft[] = [];
    for (let j = 0; j < this.mcpRows.length; j++) {
      const c: McpRowDraft = new McpRowDraft();
      c.name = this.mcpRows[j].name;
      c.url = this.mcpRows[j].url;
      c.transport = this.mcpRows[j].transport;
      if (j === i) {
        if (patch === 'name') {
          c.name = value;
        } else if (patch === 'url') {
          c.url = value;
        } else {
          c.transport = value;
        }
      }
      next.push(c);
    }
    this.mcpRows = next;
  }

  private addMcpRow(): void {
    const r: McpRowDraft = new McpRowDraft();
    const next: McpRowDraft[] = this.mcpRows.slice();
    next.push(r);
    this.mcpRows = next;
  }

  private removeMcpRow(i: number): void {
    this.mcpRows = this.mcpRows.filter((_r: McpRowDraft, j: number): boolean => j !== i);
  }

  private updateEnvRow(i: number, patch: string, value: string): void {
    const next: EnvRowDraft[] = [];
    for (let j = 0; j < this.envRows.length; j++) {
      const c: EnvRowDraft = new EnvRowDraft();
      c.key = this.envRows[j].key;
      c.value = this.envRows[j].value;
      if (j === i) {
        if (patch === 'key') {
          c.key = value;
        } else {
          c.value = value;
        }
      }
      next.push(c);
    }
    this.envRows = next;
  }

  private addEnvRow(): void {
    const r: EnvRowDraft = new EnvRowDraft();
    const next: EnvRowDraft[] = this.envRows.slice();
    next.push(r);
    this.envRows = next;
  }

  private removeEnvRow(i: number): void {
    this.envRows = this.envRows.filter((_r: EnvRowDraft, j: number): boolean => j !== i);
  }

  // ── 保存（按页签 1:1 插件保存语义）──
  private async put(body: Record<string, Object | null>): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.saving = true;
    const r = await updateManager(c, this.managerName, body);
    if (!r.ok) {
      this.toast(r.failText.length > 0 ? r.failText : t($r('app.string.at_manage_load_fail')));
    } else {
      this.toast(t($r('app.string.common_saved')));
      this.onSaved();
      this.onClose();
    }
    this.saving = false;
  }

  private async doSave(): Promise<void> {
    if (this.conn === null || this.managerName.length === 0 || this.saving) {
      return;
    }
    const tab: string = this.tab;
    if (tab === 'soul' || tab === 'agents') {
      const draft: string = tab === 'soul' ? this.soulDraft : this.agentsDraft;
      const f: ManagerFullDetail | null = this.full;
      const base: string = f === null ? '' : (tab === 'soul' ? f.soul : f.agents);
      // Controller 仅非空才应用（UpdateManager：req.Soul != "" 才写）——
      // 空内容无法 clear 既有值，拦下避免"已保存但没变"错觉。
      if (draft.trim() === '' && base.trim() !== '') {
        this.toast(t($r('app.string.at_mgrcfg_empty_block')));
        return;
      }
      const body: Record<string, Object | null> = {};
      body[tab] = draft;
      await this.put(body);
      return;
    }
    if (tab === 'skills') {
      const list: string[] = [];
      for (const s of this.skillsDraft) {
        const v: string = s.trim();
        if (v.length > 0 && list.indexOf(v) < 0) {
          list.push(v);
        }
      }
      const body: Record<string, Object | null> = {};
      body['skills'] = list;
      await this.put(body);
      return;
    }
    if (tab === 'mcp') {
      // 半空行拦截：name/url 只填了一个（两个都空 = 整行未填，保存时丢弃）
      let incomplete: boolean = false;
      for (const r of this.mcpRows) {
        if ((r.name.trim().length > 0) !== (r.url.trim().length > 0)) {
          incomplete = true;
          break;
        }
      }
      if (incomplete) {
        this.toast(t($r('app.string.at_mgrcfg_mcp_incomplete')));
        return;
      }
      // 整表替换：过滤双非空（transport 非空才发键，Record 序列化不带空键）
      const arr: Record<string, Object>[] = [];
      for (const r of this.mcpRows) {
        const nm: string = r.name.trim();
        const url: string = r.url.trim();
        if (nm.length === 0 || url.length === 0) {
          continue;
        }
        const item: Record<string, Object> = {};
        item['name'] = nm;
        item['url'] = url;
        const tr: string = r.transport.trim();
        if (tr.length > 0) {
          item['transport'] = tr;
        }
        arr.push(item);
      }
      const body: Record<string, Object | null> = {};
      body['mcpServers'] = arr;
      await this.put(body);
      return;
    }
    // env
    let incomplete: boolean = false;
    for (const r of this.envRows) {
      if (r.key.trim().length === 0 && r.value.trim().length !== 0) {
        incomplete = true;
        break;
      }
    }
    if (incomplete) {
      this.toast(t($r('app.string.at_mgrcfg_env_incomplete')));
      return;
    }
    // 整表替换：跳空键（{} = 清空全部；旧 Controller 无 env 字段静默忽略）
    const env: Record<string, string> = {};
    for (const r of this.envRows) {
      const k: string = r.key.trim();
      if (k.length > 0) {
        env[k] = r.value;
      }
    }
    const body: Record<string, Object | null> = {};
    body['env'] = env;
    await this.put(body);
  }

  @Builder
  tabChip(key: string, label: Resource) {
    Text(t(label))
      .fontSize(UiTokens.fsChip)
      .fontColor(this.tab === key ? Color.White : $r('app.color.text_secondary'))
      .backgroundColor(this.tab === key ? accentColor(this.isDark) : $r('app.color.card_bg'))
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .margin({ right: 6, bottom: 2 })
      .maxLines(1)
      .onClick((): void => {
        this.tab = key;
      })
  }

  @Builder
  hintRow(key: Resource) {
    Text(t(key))
      .fontSize(11)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .margin({ bottom: 6 })
  }

  @Builder
  addBtn(onTap: () => void) {
    Text(t($r('app.string.at_mgrcfg_add')))
      .fontSize(UiTokens.fsChip)
      .fontColor(accentColor(this.isDark))
      .padding({ left: 14, right: 14, top: 6, bottom: 6 })
      .borderRadius(8)
      .backgroundColor($r('app.color.card_bg'))
      .border({ width: 1, color: $r('app.color.line'), style: BorderStyle.Dashed })
      .margin({ top: 8 })
      .onClick(onTap)
  }

  @Builder
  removeIcon(onTap: () => void) {
    Image($r('app.media.x'))
      .width(14)
      .height(14)
      .fillColor($r('app.color.text_tertiary'))
      .onClick(onTap)
  }

  @Builder
  docEditor(draft: string, ph: Resource, onText: (v: string) => void) {
    TextArea({ text: draft, placeholder: t(ph) })
      .fontSize(12)
      .fontFamily('monospace')
      .lineHeight(19)
      .height(240)
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(8)
      .padding(10)
      .width('100%')
      .onChange(onText)
  }

  @Builder
  skillsTab() {
    Column({ space: 6 }) {
      this.hintRow($r('app.string.at_mgrcfg_skills_hint'))
      Row({ space: 8 }) {
        TextInput({ placeholder: t($r('app.string.at_mgrcfg_skills_ph')) })
          .fontSize(UiTokens.fsSecondary)
          .layoutWeight(1)
          .height(36)
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(8)
          .onChange((v: string): void => {
            this.skillsInput = v;
          })
          .onSubmit((): void => {
            this.addSkill();
          })
        Text(t($r('app.string.at_mgrcfg_add')))
          .fontSize(UiTokens.fsChip)
          .fontColor(Color.White)
          .padding({ left: 14, right: 14 })
          .height(36)
          .borderRadius(8)
          .backgroundColor(accentColor(this.isDark))
          .onClick((): void => {
            this.addSkill();
          })
      }
      .width('100%')
      if (this.skillsDraft.length === 0) {
        Text(t($r('app.string.at_mgrcfg_skills_none')))
          .fontSize(11)
          .fontColor($r('app.color.text_tertiary'))
      } else {
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start, alignContent: FlexAlign.Start }) {
          ForEach(this.skillsDraft, (s: string, idx: number) => {
            Row({ space: 4 }) {
              Text(s)
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_primary_strong'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 160 })
              Image($r('app.media.x'))
                .width(12)
                .height(12)
                .fillColor($r('app.color.text_tertiary'))
                .onClick((): void => {
                  this.removeSkill(idx);
                })
            }
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(UiTokens.chipRadius)
            .padding({ left: 10, right: 8, top: 6, bottom: 6 })
            .margin({ right: 6, bottom: 6 })
            .alignItems(VerticalAlign.Center)
          }, (s: string) => `sk:${s}`)
        }
        .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  mcpTab() {
    Column({ space: 6 }) {
      this.hintRow($r('app.string.at_mgrcfg_mcp_hint'))
      if (this.mcpRows.length === 0) {
        Text(t($r('app.string.at_mgrcfg_mcp_none')))
          .fontSize(11)
          .fontColor($r('app.color.text_tertiary'))
      }
      ForEach(this.mcpRows, (r: McpRowDraft, idx: number) => {
        Row({ space: 6 }) {
          TextInput({ text: r.name, placeholder: 'name' })
            .fontSize(12)
            .width(120)
            .height(34)
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(6)
            .onChange((v: string): void => {
              this.updateMcpRow(idx, 'name', v);
            })
          TextInput({ text: r.url, placeholder: 'http://host/mcp' })
            .fontSize(12)
            .fontFamily('monospace')
            .layoutWeight(1)
            .height(34)
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(6)
            .onChange((v: string): void => {
              this.updateMcpRow(idx, 'url', v);
            })
          TextInput({ text: r.transport, placeholder: t($r('app.string.at_mgrcfg_transport_ph')) })
            .fontSize(12)
            .fontFamily('monospace')
            .width(100)
            .height(34)
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(6)
            .onChange((v: string): void => {
              this.updateMcpRow(idx, 'transport', v);
            })
          this.removeIcon((): void => {
            this.removeMcpRow(idx);
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }, (_r: McpRowDraft, idx: number) => `mcp:${idx}`)
      this.addBtn((): void => {
        this.addMcpRow();
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  envTab() {
    Column({ space: 6 }) {
      this.hintRow($r('app.string.at_mgrcfg_env_hint'))
      if (this.envRows.length === 0) {
        Text(t($r('app.string.at_mgrcfg_env_none')))
          .fontSize(11)
          .fontColor($r('app.color.text_tertiary'))
      }
      ForEach(this.envRows, (r: EnvRowDraft, idx: number) => {
        Row({ space: 6 }) {
          TextInput({ text: r.key, placeholder: 'KEY' })
            .fontSize(12)
            .fontFamily('monospace')
            .width(120)
            .height(34)
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(6)
            .onChange((v: string): void => {
              this.updateEnvRow(idx, 'key', v);
            })
          TextInput({ text: r.value, placeholder: 'value' })
            .fontSize(12)
            .fontFamily('monospace')
            .layoutWeight(1)
            .height(34)
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(6)
            .onChange((v: string): void => {
              this.updateEnvRow(idx, 'value', v);
            })
          this.removeIcon((): void => {
            this.removeEnvRow(idx);
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }, (_r: EnvRowDraft, idx: number) => `env:${idx}`)
      this.addBtn((): void => {
        this.addEnvRow();
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  contentBuilder() {
    Column({ space: 10 }) {
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start, alignContent: FlexAlign.Start }) {
        this.tabChip('soul', $r('app.string.at_mgr_soul'))
        this.tabChip('agents', $r('app.string.at_mgr_agents'))
        this.tabChip('skills', $r('app.string.at_mgr_skills'))
        this.tabChip('mcp', $r('app.string.at_mgr_mcp'))
        this.tabChip('env', $r('app.string.at_mgr_env'))
      }
      .width('100%')

      if (this.loadState === 'loading') {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 24, bottom: 24 })
      } else if (this.loadState === 'error') {
        Column({ space: 8 }) {
          Text(t($r('app.string.at_mgr_load_fail')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.status_error'))
            .width('100%')
            .textAlign(TextAlign.Center)
          if (this.loadError.length > 0) {
            Text(this.loadError)
              .fontSize(11)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .textAlign(TextAlign.Center)
          }
          Text(t($r('app.string.common_retry')))
            .fontSize(UiTokens.fsChip)
            .fontColor(Color.White)
            .padding({ left: 16, right: 16, top: 6, bottom: 6 })
            .borderRadius(8)
            .backgroundColor(accentColor(this.isDark))
            .onClick((): void => {
              void this.loadFull();
            })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .padding({ top: 24, bottom: 24 })
      } else {
        if (this.tab === 'soul') {
          this.docEditor(this.soulDraft, $r('app.string.at_mgrcfg_soul_ph'), (v: string): void => {
            this.soulDraft = v;
          })
        } else if (this.tab === 'agents') {
          this.docEditor(this.agentsDraft, $r('app.string.at_mgrcfg_agents_ph'), (v: string): void => {
            this.agentsDraft = v;
          })
        } else if (this.tab === 'skills') {
          this.skillsTab()
        } else if (this.tab === 'mcp') {
          this.mcpTab()
        } else {
          this.envTab()
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  actionsBuilder() {
    Row() {
      Row() {
        Text(t($r('app.string.common_cancel')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
      }
      .height(44)
      .padding({ left: 16, right: 16 })
      .borderRadius(22)
      .backgroundColor($r('app.color.card_bg'))
      .justifyContent(FlexAlign.Center)
      .margin({ right: 10 })
      .onClick((): void => {
        this.onClose();
      })
      Row() {
        Text(this.saving ? t($r('app.string.at_manage_saving')) : t($r('app.string.common_save')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(Color.White)
      }
      .layoutWeight(1)
      .height(44)
      .borderRadius(22)
      .backgroundColor(accentColor(this.isDark))
      .opacity(this.saving ? 0.5 : 1)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => {
        void this.doSave();
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  build() {
    DialogFrame({
      title: `${this.managerName} · ${t($r('app.string.at_mgr_config'))}`,
      onClose: (): void => { this.onClose(); },
      content: (): void => {
        this.contentBuilder()
      },
      actions: (): void => {
        this.actionsBuilder()
      }
    })
  }
}
