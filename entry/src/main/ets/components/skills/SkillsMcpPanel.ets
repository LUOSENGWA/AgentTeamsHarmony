/*
 * 技能页 · ③ MCP Servers 面板（对齐 Web SkillCenterMcp.tsx）：
 * 卡展示 + 编辑半模态（含写前读门 #1477）+ 行草稿态内聚；
 * 打开编辑器前经 onLoadMcp 回壳懒拉 GET /workers/{name}（失败不开、toast）；
 * 保存只回传清理后的 McpServerInfo[]，写目录/行态由壳 onMcpSaved 完成
 * （true = 成功关面板 + toast，false = 失败留面板由壳弹 toast）。
 */
import { t, tf } from '../../services/I18n';
import { McpServerInfo } from '../../services/AtTeam';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { SheetGate, moduleDialogOptions } from '../SheetGate';
import { SheetDiag } from '../SheetDiag';
import { DialogFrame } from '../DialogFrame';
import { showToast } from '../PromptUtil';
import { WorkerRowState } from './SkillsMatrixCard';
import { skillsEmptyHint } from './SkillsEmpty';

// MCP 编辑面板的行草稿（顺序对齐 Web：name → url → transport）
class McpDraftRow {
  name: string = '';
  url: string = '';
  transport: string = '';
}

@Component
export struct SkillsMcpPanel {
  @Prop rows: WorkerRowState[] = [];
  @Prop isL2: boolean = false;
  @Prop isDark: boolean = false;
  @Prop loading: boolean = false;
  // 窗口宽（节点绑定半模态已停用，窗口级对话框不消费此值；保留属性兼容宿主传参）
  @Prop pageW: number = 0;
  @State showAllMcp: boolean = false;
  // MCP 编辑半模态：节点绑定半模态在 NavDestination 子树内会被框架立即关闭，
  // 改窗口级对话框；gate 实例保留仅取日志标签
  @State mcpEditName: string = '';
  @State mcpDraft: McpDraftRow[] = [];
  @State mcpSaving: boolean = false;
  @State mcpOpening: string = '';
  private mcpGate: SheetGate = new SheetGate('skills.mcp');
  // 对话框 id（openCustomDialog 返回值，closeCustomDialog 用；-1 = 未打开）
  private mcpDialogId: number = -1;
  // 写前读：返回该 Worker 最新 mcpServers；null = 读取失败（壳已 toast，面板不打开）
  onLoadMcp: (name: string) => Promise<McpServerInfo[] | null> =
    (): Promise<McpServerInfo[] | null> => Promise.resolve(null);
  onMcpSaved: (name: string, clean: McpServerInfo[]) => Promise<boolean> =
    (): Promise<boolean> => Promise.resolve(false);

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private async openMcpEdit(name: string): Promise<void> {
    if (this.mcpOpening.length > 0) {
      return;
    }
    this.mcpOpening = name;
    const list: McpServerInfo[] | null = await this.onLoadMcp(name);
    this.mcpOpening = '';
    if (list === null) {
      return;
    }
    this.mcpEditName = name;
    const draft: McpDraftRow[] = [];
    for (const m of list) {
      const d: McpDraftRow = new McpDraftRow();
      d.name = m.name;
      d.url = m.url;
      d.transport = m.transport;
      draft.push(d);
    }
    this.mcpDraft = draft;
    // 嵌入技能页的组件无 pageW 口径 → 底部形态（92% 宽）
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.mcpGate, false, (): void => { this.mcpSheet(); }
    )).then((id: number): void => {
      this.mcpDialogId = id;
      SheetDiag.log('dlg-opened', `skills.mcp id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'skills.mcp');
    });
  }

  private mcpWithCount(): number {
    let n: number = 0;
    for (const r of this.rows) {
      if (r.mcp.length > 0) {
        n++;
      }
    }
    return n;
  }

  // Web mcpVisible：全部无 MCP → 出全部（逐行「无 MCP」）；否则折叠无 MCP 行
  private visibleRows(): WorkerRowState[] {
    const out: WorkerRowState[] = [];
    const showAll: boolean = this.showAllMcp || this.mcpWithCount() === 0;
    for (const r of this.rows) {
      if (showAll || r.mcp.length > 0) {
        out.push(r);
      }
    }
    return out;
  }

  private noMcpCount(): number {
    let n: number = 0;
    for (const r of this.rows) {
      if (r.mcp.length === 0) {
        n++;
      }
    }
    return n;
  }

  private emptyText(): string {
    return this.loading ? t($r('app.string.common_loading'))
      : t($r('app.string.at_skills_no_workers'));
  }

  private setMcpDraftField(idx: number, field: string, value: string): void {
    const next: McpDraftRow[] = [];
    for (let i = 0; i < this.mcpDraft.length; i++) {
      const d: McpDraftRow = new McpDraftRow();
      d.name = this.mcpDraft[i].name;
      d.url = this.mcpDraft[i].url;
      d.transport = this.mcpDraft[i].transport;
      if (i === idx) {
        if (field === 'name') {
          d.name = value;
        } else if (field === 'url') {
          d.url = value;
        } else {
          d.transport = value;
        }
      }
      next.push(d);
    }
    this.mcpDraft = next;
  }

  private addMcpRow(): void {
    const next: McpDraftRow[] = this.mcpDraft.slice();
    next.push(new McpDraftRow());
    this.mcpDraft = next;
  }

  // 行级删除：整表不可变替换（与 setMcpDraftField 同更新模式）
  private removeMcpRow(idx: number): void {
    const next: McpDraftRow[] = [];
    for (let i = 0; i < this.mcpDraft.length; i++) {
      if (i !== idx) {
        next.push(this.mcpDraft[i]);
      }
    }
    this.mcpDraft = next;
  }

  // 草稿 → 清理后的整字段载荷（空名行剔除；trim）
  private cleanDraft(): McpServerInfo[] {
    const clean: McpServerInfo[] = [];
    for (const d of this.mcpDraft) {
      if (d.name.trim().length === 0) {
        continue;
      }
      const m: McpServerInfo = new McpServerInfo();
      m.name = d.name.trim();
      m.url = d.url.trim();
      m.transport = d.transport.trim();
      clean.push(m);
    }
    return clean;
  }

  private async saveMcp(): Promise<void> {
    if (this.mcpSaving) {
      return;
    }
    const clean: McpServerInfo[] = this.cleanDraft();
    this.mcpSaving = true;
    const ok: boolean = await this.onMcpSaved(this.mcpEditName, clean);
    this.mcpSaving = false;
    if (ok) {
      if (this.mcpDialogId >= 0) {
        void this.getUIContext().getPromptAction().closeCustomDialog(this.mcpDialogId);
        this.mcpDialogId = -1;
      }
      this.toast(tf($r('app.string.at_skills_mcp_saved'), this.mcpEditName));
    }
  }

  // MCP 编辑半模态：页面级 builder → frame 直接包在 builder 内
  // （标题进 frame、行体进内容区 Scroll、保存/取消进底部按钮区）
  @Builder
  mcpSheet() {
    DialogFrame({
      title: tf($r('app.string.at_skills_mcp_edit_title'), this.mcpEditName),
      content: (): void => {
        this.mcpSheetBody();
      },
      actions: (): void => {
        this.mcpSheetActions();
      }
    })
  }

  // 行体：每行 name / url / transport（窄屏三行堆叠，顺序同 Web）+ 行级删除 + 添加行
  @Builder
  mcpSheetBody() {
    Column() {
      ForEach(this.mcpDraft, (d: McpDraftRow, idx: number) => {
        Column() {
          Row() {
            TextInput({ text: d.name, placeholder: t($r('app.string.at_skills_mcp_name')) })
              .width('100%')
              .height(44)
              .fontSize(UiTokens.fsSecondary)
              .backgroundColor($r('app.color.sheet_card_bg'))
              .borderRadius(10)
              .layoutWeight(1)
              .onChange((v: string): void => {
                this.setMcpDraftField(idx, 'name', v);
              })
            // 行级删除（Web MCP 行 CloseIcon → filter 同口径）；删除为瞬时动作 → 真按钮
            Button({ type: ButtonType.Normal, stateEffect: true }) {
              Text('×')
                .fontSize(UiTokens.fsBody)
                .fontColor($r('app.color.status_error'))
            }
            .width(44)
            .height(44)
            .padding(0)
            .borderRadius(10)
            .backgroundColor($r('app.color.sheet_card_bg'))
            .margin({ left: 8 })
            .onClick((): void => {
              this.removeMcpRow(idx);
            })
          }
          .width('100%')
          TextInput({ text: d.url, placeholder: t($r('app.string.at_skills_mcp_url')) })
            .width('100%')
            .height(44)
            .fontSize(UiTokens.fsSecondary)
            .backgroundColor($r('app.color.sheet_card_bg'))
            .borderRadius(10)
            .margin({ top: 8 })
            .onChange((v: string): void => {
              this.setMcpDraftField(idx, 'url', v);
            })
          TextInput({ text: d.transport, placeholder: t($r('app.string.at_skills_mcp_transport')) })
            .width('100%')
            .height(44)
            .fontSize(UiTokens.fsSecondary)
            .backgroundColor($r('app.color.sheet_card_bg'))
            .borderRadius(10)
            .margin({ top: 8 })
            .onChange((v: string): void => {
              this.setMcpDraftField(idx, 'transport', v);
            })
        }
        .width('100%')
        .margin({ bottom: 12 })
      }, (d: McpDraftRow, idx: number) => `${idx}:${d.name}:${d.url}`)
      // 添加行为瞬时动作 → 真按钮
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.at_skills_mcp_add')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_primary_strong'))
      }
      .height(34)
      .padding({ left: 14, right: 14 })
      .borderRadius(17)
      .backgroundColor($r('app.color.card_bg'))
      .margin({ top: 4 })
      .onClick((): void => {
        this.addMcpRow();
      })
    }
    .width('100%')
  }

  // 底部按钮区：frame 固定在内容滚动之外（键盘压缩时依然可见可点）
  @Builder
  mcpSheetActions() {
    Row() {
      // 取消/保存为瞬时动作 → 真按钮（busy 为处理函数守卫 + 底色降级，不写 .enabled）
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.common_cancel')))
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.btn_gray_text'))
      }
      .layoutWeight(1)
      .height(46)
      .padding(0)
      .borderRadius(10)
      .backgroundColor(Color.Transparent)
      .onClick((): void => {
        if (this.mcpDialogId >= 0) {
          void this.getUIContext().getPromptAction().closeCustomDialog(this.mcpDialogId);
          this.mcpDialogId = -1;
        }
      })
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(this.mcpSaving ? t($r('app.string.common_saving')) : t($r('app.string.common_save')))
          .fontSize(UiTokens.fsBody)
          .fontColor(this.mcpSaving ? $r('app.color.btn_gray_text') : Color.White)
      }
      .layoutWeight(1)
      .height(46)
      .margin({ left: 10 })
      .padding(0)
      .borderRadius(10)
      .backgroundColor(this.mcpSaving ? $r('app.color.card_bg') : accentColor(this.isDark))
      .onClick((): void => {
        if (!this.mcpSaving) {
          void this.saveMcp();
        }
      })
    }
    .width('100%')
  }

  build() {
    Column() {
      Text(this.isL2 ? t($r('app.string.at_skills_mcp_title_l2'))
        : t($r('app.string.at_skills_mcp_title_l1')))
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      if (this.rows.length === 0) {
        skillsEmptyHint(this.emptyText())
      } else {
        ForEach(this.visibleRows(), (r: WorkerRowState) => {
          Row() {
            Text(r.name)
              .fontSize(UiTokens.fsBody)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary_strong'))
              .constraintSize({ maxWidth: 150 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Column() {
              if (r.mcp.length === 0) {
                Text(t($r('app.string.at_skills_no_mcp')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor($r('app.color.text_tertiary'))
              } else {
                ForEach(r.mcp, (m: McpServerInfo) => {
                  Text(`${m.name} · ${m.url}${m.transport.length > 0 ? ` · ${m.transport}` : ''}`)
                    .fontSize(UiTokens.fsChip)
                    .fontColor($r('app.color.wf_ready_cyan'))
                    .backgroundColor($r('app.color.card_bg'))
                    .borderRadius(UiTokens.chipRadius)
                    .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .constraintSize({ maxWidth: '100%' })
                    .margin({ bottom: 4 })
                    .width('100%')
                }, (m: McpServerInfo) => `${m.name}:${m.url}`)
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            .margin({ left: 10 })
            if (!this.isL2) {
              // 编辑入口为瞬时动作 → 真按钮
              Button({ type: ButtonType.Normal, stateEffect: true }) {
                Text(this.mcpOpening === r.name ? t($r('app.string.at_skills_reading'))
                  : t($r('app.string.common_edit')))
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.text_primary_strong'))
              }
              .height(28)
              .padding({ left: 10, right: 10 })
              .borderRadius(14)
              .backgroundColor($r('app.color.card_bg'))
              .margin({ left: 8 })
              .onClick((): void => {
                if (this.mcpOpening.length === 0) {
                  void this.openMcpEdit(r.name);
                }
              })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .padding({ top: 8, right: 10, bottom: 8, left: 10 })
          .border({ width: 1, color: $r('app.color.line') })
          .borderRadius(6)
          .margin({ bottom: 6 })
        }, (r: WorkerRowState) => r.name)
        if (this.mcpWithCount() > 0 && this.noMcpCount() > 0) {
          // Web 是 link button：透明底 + 文字色，不是 Toggle
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(this.showAllMcp
              ? tf($r('app.string.at_skills_show_no_mcp'), this.noMcpCount())
              : tf($r('app.string.at_skills_hide_no_mcp'), this.noMcpCount()))
              .fontSize(UiTokens.fsChip)
              .fontColor(this.showAllMcp
                ? $r('app.color.text_primary_strong') : $r('app.color.text_tertiary'))
          }
          .height(28)
          .padding({ left: 4, right: 4 })
          .backgroundColor(Color.Transparent)
          .margin({ top: 6 })
          .onClick((): void => {
            this.showAllMcp = !this.showAllMcp;
          })
        }
      }
    }
    .width('100%')
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: 16, bottom: 8 })
  }
}
