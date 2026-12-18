/*
 * 工作台工作流域 UI 构件 · 卡片视图分片（WorkflowPanels 按视图拆分）。
 * 兄弟文件：WfPanelsCommon.ets（共享工具 + 状态胶囊/步骤/中断/loop）
 *          WfPanelsTimeline.ets（项目时间线 + 任务事件流）
 *          WfPanelsTaskSheet.ets（任务检查半模态 + 取消弹窗）
 *          WfPanelsTopo.ets（拓扑详情三区）
 *
 * 本文件：
 *   - WfEventCard      卡片视图项目卡（标题/状态/时间 + 干预/loop + 时间线/事件流
 *                      + 摘要/协调者 + 步骤；干预走 WfInterventionActions 共享件）
 *   - WfInterventionActions 事件级干预操作（暂停/恢复/完成/重规划，Web InterventionActions
 *                      同源门控；三宿主共用，弹窗与 busy 自持）
 *   - WfBoardCard      看板任务卡（Web BoardCard 同源：标题可点巡检 + 项目名全文 +
 *                      责任人/依赖标签 + 非终态 × 取消；看板列与卡片详情网格共用）
 *   - WfReplanSheet    重规划半模态（种子 JSON 编辑 + 校验提交）
 * 异步数据一律组件内自取（conn 为普通入参）。
 */

import { uiMaterial, LengthMetrics } from '@kit.ArkUI';
import { t, tf } from '../services/I18n';
import { AtConnection } from '../services/ConnectionStore';
import { UiTokens } from '../theme/UiTokens';
import {
  WorkflowEvent,
  WorkflowCardItem,
  LoopInfo,
  WfNode,
  isTerminalNodeStatus,
  invalidateWorkflowCache,
  pauseProject,
  resumeProject,
  completeProject,
  parseReplanTasks,
  replanProject,
  replanSeedJson
} from '../services/AtWorkflow';
import { SheetGate, moduleDialogOptions } from './SheetGate';
import { SheetDiag } from './SheetDiag';
import { FieldSheet, fieldDef } from './FieldSheet';
import { DialogFrame } from './DialogFrame';
import { showToast } from './PromptUtil';
import {
  clockSec,
  mxidLocalPart,
  mxidShort,
  wfNodeLabel,
  WfStatusChip,
  WfStepsChips,
  WfInterruptsBlock,
  WfLoopBlock
} from './WfPanelsCommon';
import { WfTimeline, WfEventStream } from './WfPanelsTimeline';
import { ConfigurationConstant } from '@kit.AbilityKit';

// ==================== 卡片视图项目卡 ====================

@Component
export struct WfEventCard {
  ev: WorkflowEvent = new WorkflowEvent();
  conn: AtConnection | null = null;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 窗口宽（节点绑定半模态已停用，仅透传给干预操作共享件）
  pageW: number = 0;
  // 干预成功后的宿主刷新（宿主：失效缓存 + 强制重取）
  onChanged: () => void = (): void => {};

  // 可展示的步骤条目（name/title 非空才入 chip；保留原始条目供 chip 取 status 着色）
  private stepItems(): WorkflowCardItem[] {
    const out: WorkflowCardItem[] = [];
    for (const s of this.ev.steps) {
      const name: string = (s.name !== undefined && s.name.length > 0) ? s.name
        : (s.title !== undefined && s.title.length > 0 ? s.title : '');
      if (name.length > 0) {
        out.push(s);
      }
    }
    return out;
  }

  // 协调者展示：取首个 ':' 前段、去首 @（Web 卡详情同口径）
  private coordinatorLabel(): string {
    return mxidLocalPart(this.ev.coordinator);
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(this.ev.title.length > 0 ? this.ev.title : this.ev.runId)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        WfStatusChip({ status: this.ev.status })
        if (this.ev.ts > 0) {
          Text(clockSec(this.ev.ts))
            .fontSize(UiTokens.fsChip)
            .fontFamily('monospace')
            .fontColor($r('app.color.text_tertiary'))
        }
      }
      .width('100%')
      // 干预操作顶右（Web EventCard 同位：flex-end；无可用操作时组件自身不渲染）
      Row() {
        WfInterventionActions({
          ev: this.ev,
          conn: this.conn,
          isDark: this.isDark,
          pageW: this.pageW,
          onChanged: (): void => {
            this.onChanged();
          }
        })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      WfInterruptsBlock({
        interrupts: this.ev.interrupts,
        pauseReason: this.ev.pauseReason,
        taskDetails: this.ev.taskDetails,
        isDark: this.isDark,
        ev: this.ev,
        conn: this.conn,
        onChanged: (): void => {
          this.onChanged();
        }
      })
      if (this.ev.loop !== null) {
        WfLoopBlock({ loop: this.ev.loop as LoopInfo })
      }
      // 时间线 / 事件流（Web 卡详情同口径：runId 非空时挂，位于 LoopBlock 之后）
      if (this.ev.runId.length > 0) {
        WfTimeline({ conn: this.conn, projectId: this.ev.runId, teamId: this.ev.teamId })
        WfEventStream({
          conn: this.conn, projectId: this.ev.runId, teamId: this.ev.teamId, isDark: this.isDark
        })
      }
      if (this.ev.summary.length > 0) {
        Text(this.ev.summary)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      if (this.ev.coordinator.length > 0) {
        Text(`${t($r('app.string.at_wf_coordinator'))}：${this.coordinatorLabel()}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      WfStepsChips({ items: this.stepItems() })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .backgroundColor($r('app.color.card_bg'))
    .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
    .padding(UiTokens.cardPad)
  }
}

// ==================== 事件级干预操作（Web InterventionActions 同源） ====================
//
// 门控语义对齐 Web（与 Controller v1.2.3 同源）：active/planning 可暂停/完成；
// 存在 action=resume + allowAccept 的中断可恢复；active + dag 计划 + 无 in-progress
// 节点可重规划。四者全假且无中断 → 不渲染（Web 早退口径）。
// 三个弹窗（暂停原因 FieldSheet / 完成确认 AlertDialog / 重规划 WfReplanSheet）
// 与 busy 态全部自持——宿主（WfEventCard 顶右 / WfProjectDetail 拓扑标题行 /
// WorkflowBoard 列表行）只传 onChanged（宿主侧失效缓存 + 强制重取）。

@Component
export struct WfInterventionActions {
  ev: WorkflowEvent = new WorkflowEvent();
  conn: AtConnection | null = null;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // pageW 不再被对话框消费（节点绑定半模态已停用），保留属性兼容宿主传参
  pageW: number = 0;
  // 干预成功后的宿主刷新（宿主：失效缓存 + 强制重取）
  onChanged: () => void = (): void => {};

  @State busy: string = '';
  // 暂停 / 重规划均为窗口级对话框：节点绑定的半模态在 NavDestination 子树内
  // 会被框架立即关闭；gate 实例保留仅取日志标签；
  // 对话框 id：openCustomDialog 返回、closeCustomDialog 用；-1 = 未打开
  private pauseDialogId: number = -1;
  private replanDialogId: number = -1;
  private pauseGate: SheetGate = new SheetGate('wf.pause');
  private replanGate: SheetGate = new SheetGate('wf.replan');

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private canPause(): boolean {
    return this.ev.status === 'active' || this.ev.status === 'planning';
  }

  private canComplete(): boolean {
    return this.ev.status === 'active' || this.ev.status === 'planning';
  }

  private canReplan(): boolean {
    if (this.ev.status !== 'active' || (this.ev.planType.length > 0 && this.ev.planType !== 'dag')) {
      return false;
    }
    for (const n of this.ev.nodes) {
      if (n.status === 'in-progress') {
        return false;
      }
    }
    return true;
  }

  private canResume(): boolean {
    for (const it of this.ev.interrupts) {
      if (it.action === 'resume' && it.allowAccept) {
        return true;
      }
    }
    return false;
  }

  // Web 早退口径：四按钮全不可用且无中断 → 不渲染
  private visible(): boolean {
    return this.canPause() || this.canComplete() || this.canReplan() || this.canResume()
      || this.ev.interrupts.length > 0;
  }

  // 干预成功后：关弹窗 + 失效缓存 + 通知宿主重取
  private afterAction(): void {
    if (this.pauseDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.pauseDialogId);
      this.pauseDialogId = -1;
    }
    if (this.replanDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.replanDialogId);
      this.replanDialogId = -1;
    }
    invalidateWorkflowCache();
    this.onChanged();
  }

  private async onPauseSave(values: Record<string, Object>): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.ev.runId.length === 0) {
      return;
    }
    const reasonObj: Object | undefined = values['reason'];
    const reason: string = typeof reasonObj === 'string' ? (reasonObj as string).trim() : '';
    this.busy = 'pause';
    try {
      await pauseProject(c, this.ev.runId, reason.length > 0 ? reason : undefined);
      this.toast(t($r('app.string.at_wf_pause_ok')));
      this.afterAction();
    } catch (e) {
      throw new Error(`${t($r('app.string.at_wf_pause_failed'))}：${(e as Error).message}`);
    } finally {
      this.busy = '';
    }
  }

  private async doResume(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.ev.runId.length === 0 || this.busy !== '') {
      return;
    }
    this.busy = 'resume';
    try {
      await resumeProject(c, this.ev.runId);
      this.toast(t($r('app.string.at_wf_resume_ok')));
      this.afterAction();
    } catch (e) {
      this.toast(`${t($r('app.string.at_wf_resume_failed'))}：${(e as Error).message}`);
    } finally {
      this.busy = '';
    }
  }

  private confirmComplete(): void {
    this.getUIContext().showAlertDialog({
      title: t($r('app.string.at_wf_intervene_complete')),
      message: t($r('app.string.at_wf_complete_confirm')),
      autoCancel: true,
      primaryButton: {
        value: t($r('app.string.common_confirm')),
        action: (): void => {
          void this.doComplete();
        }
      },
      secondaryButton: { value: t($r('app.string.common_cancel')), action: (): void => {} }
    });
  }

  private async doComplete(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.ev.runId.length === 0 || this.busy !== '') {
      return;
    }
    this.busy = 'complete';
    try {
      await completeProject(c, this.ev.runId);
      this.toast(t($r('app.string.at_wf_complete_ok')));
      this.afterAction();
    } catch (e) {
      this.toast(`${t($r('app.string.at_wf_complete_failed'))}：${(e as Error).message}`);
    } finally {
      this.busy = '';
    }
  }

  // 项目动作为瞬时动作 → 真按钮（带按压态）；busy 沿用既有 .enabled 门
  @Builder
  actionChip(label: string, color: string, onTap: () => void) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Text(label)
        .fontSize(UiTokens.fsCaption)
        .fontColor(color)
    }
    .padding({ left: 10, right: 10 })
    .height(30)
    .borderRadius(15)
    .backgroundColor($r('app.color.card_bg'))
    .enabled(this.busy === '')
    .onClick((): void => {
      onTap();
    })
  }

  @Builder
  pauseSheetBuilder() {
    FieldSheet({
      title: t($r('app.string.at_wf_pause_title')),
      defs: [
        // 上限 200 = Web 暂停 Modal TextArea maxLength 同值
        fieldDef('reason', t($r('app.string.at_wf_pause_reason_label')), 'textarea', false,
          t($r('app.string.at_wf_pause_reason_ph')), '', [], 200)
      ],
      onSave: (values: Record<string, Object>): Promise<void> => this.onPauseSave(values),
      onClose: (): void => {
        if (this.pauseDialogId >= 0) {
          void this.getUIContext().getPromptAction().closeCustomDialog(this.pauseDialogId);
          this.pauseDialogId = -1;
        }
      }
    })
  }

  @Builder
  replanSheetBuilder() {
    WfReplanSheet({
      conn: this.conn,
      ev: this.ev,
      isDark: this.isDark,
      onClose: (): void => {
        if (this.replanDialogId >= 0) {
          void this.getUIContext().getPromptAction().closeCustomDialog(this.replanDialogId);
          this.replanDialogId = -1;
        }
      },
      onChange: (): void => {
        this.afterAction();
      }
    })
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    if (this.visible()) {
      // Flex wrap：宽表「操作」列（225vp）放不下 4 个 chip 时折行，不裁切
      // （Flex 的 justifyContent/alignItems 是构造参数，非链式属性）
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.End, alignItems: ItemAlign.Center,
        space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(6) } }) {
        if (this.canPause()) {
          this.actionChip(t($r('app.string.at_wf_intervene_pause')), '#d46b08', (): void => {
            // 面板卡无 pageW 口径 → 底部形态（92% 宽）
            this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
              this.pauseGate, false, (): void => { this.pauseSheetBuilder() }
            )).then((id: number): void => {
              this.pauseDialogId = id;
              SheetDiag.log('dlg-opened', `wf.pause id=${id}`);
            }).catch((e: Error): void => {
              SheetDiag.log('dlg-error:' + e.message, 'wf.pause');
            });
          })
        }
        if (this.canResume()) {
          this.actionChip(t($r('app.string.at_wf_intervene_resume')),
            this.isDark ? '#69b1ff' : '#1677ff', (): void => {
            void this.doResume();
          })
        }
        if (this.canComplete()) {
          this.actionChip(t($r('app.string.at_wf_intervene_complete')),
            this.isDark ? '#95de64' : '#389e0d', (): void => {
            this.confirmComplete();
          })
        }
        if (this.canReplan()) {
          this.actionChip(t($r('app.string.at_wf_intervene_replan')),
            this.isDark ? '#69b1ff' : '#1677ff', (): void => {
            this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
              this.replanGate, false, (): void => { this.replanSheetBuilder() }
            )).then((id: number): void => {
              this.replanDialogId = id;
              SheetDiag.log('dlg-opened', `wf.replan id=${id}`);
            }).catch((e: Error): void => {
              SheetDiag.log('dlg-error:' + e.message, 'wf.replan');
            });
          })
        }
      }
      .width('100%')
    }
  }
}

// ==================== 看板任务卡（Web BoardCard 同源） ====================
//
// 任务标题（节点短名两行封顶，点击 → 任务巡检）+ 项目名（两行封顶省略——
// 长项目名曾撑破卡宽/列宽）+ 责任人标签（subagent 优先其次
// assignee，MXID → 本地部分）+ 依赖 badge（Flex wrap 换行——
// 长 badge 曾把 × 挤出卡外）+ 非终态任务 × 取消。
// 两个消费方：WorkflowBoard 看板列（165px / 100% 两档宽）与 WfProjectDetail
// 卡片详情任务网格——状态/取消/巡检走同一条路。

@Component
export struct WfBoardCard {
  node: WfNode = new WfNode();
  runId: string = '';
  projectTitle: string = '';
  // 卡宽：看板 stacked 列 165px / 其余档 '100%'
  cardW: Length = '100%';
  // 标题点击（node.id 非空才触发；宿主开任务巡检）
  onTitleTap: (taskId: string, runId: string) => void = (_taskId: string, _runId: string): void => {};
  // × 取消（宿主弹取消对话框；可见性由本组件按终态门控）
  onCancel: (node: WfNode, runId: string) => void = (_node: WfNode, _runId: string): void => {};

  private title(): string {
    return mxidShort(wfNodeLabel(this.node));
  }

  // 责任人（Web 同口径）：subagent 优先，其次 assignee；MXID → 本地部分
  private assignee(): string {
    const raw: string = this.node.subagent.trim();
    const src: string = raw.length > 0 ? raw : this.node.assignee.trim();
    return mxidLocalPart(src);
  }

  // Web 同门：node.id 非空 && 非终态（completed/revision/blocked/cancelled）
  private canCancel(): boolean {
    return this.node.id.trim().length > 0 && !isTerminalNodeStatus(this.node.status);
  }

  build() {
    Column({ space: 4 }) {
      Text(this.title())
        .fontSize(12.5)
        .fontWeight(FontWeight.Medium)
        .lineHeight(16)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .onClick(() => {
          if (this.node.id.trim().length > 0) {
            this.onTitleTap(this.node.id.trim(), this.runId);
          }
        })
      if (this.projectTitle.length > 0) {
        Text(this.projectTitle)
          .fontSize(11.5)
          .lineHeight(15)
          .fontColor($r('app.color.text_secondary'))
          .wordBreak(WordBreak.BREAK_ALL)
          // 长项目名两行封顶省略（原无上限，长名撑高卡/溢出列）
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      // tag 行改 Flex wrap（原 Row 不换行，长 badge 把 × 挤出卡外）；
      // Blank 保 × 靠右（badge 折第二行时 × 留在首行尾）
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
        space: { main: LengthMetrics.vp(4), cross: LengthMetrics.vp(4) } }) {
        if (this.assignee().length > 0) {
          Row({ space: 4 }) {
            Image($r('app.media.user'))
              .width(11)
              .height(11)
              .fillColor($r('app.color.text_secondary'))
            Text(this.assignee())
              .fontSize(10.5)
              .fontColor($r('app.color.text_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .borderRadius(4)
          .border({ width: 1, color: $r('app.color.line') })
          .padding({ left: 5, right: 5, top: 2, bottom: 2 })
        }
        if (this.node.dependsOn.length > 0) {
          Text(tf($r('app.string.at_wf_deps_n'), this.node.dependsOn.length))
            .fontSize(10.5)
            // Web BoardCard 依赖 Tag 固定靛蓝（无对应主题 token，Web 同值）
            .fontColor('#2f54eb')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .borderRadius(4)
            .border({ width: 1, color: '#2f54eb' })
            .padding({ left: 5, right: 5, top: 2, bottom: 2 })
        }
        Blank()
        if (this.canCancel()) {
          Row() {
            Image($r('app.media.x'))
              .width(12)
              .height(12)
              .fillColor($r('app.color.status_error'))
          }
          .padding(4)
          .onClick(() => {
            this.onCancel(this.node, this.runId);
          })
        }
      }
      .width('100%')
    }
    .width(this.cardW)
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .backgroundColor($r('app.color.card_bg'))
    .border({ width: 1, color: $r('app.color.line') })
    .borderRadius(8)
  }
}

// ==================== 重规划（半模态内容） ====================

@Component
export struct WfReplanSheet {
  conn: AtConnection | null = null;
  ev: WorkflowEvent = new WorkflowEvent();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  onClose: () => void = (): void => {};
  onChange: () => void = (): void => {};
  @State text: string = '[]';
  @State busy: boolean = false;
  @State errText: string = '';

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    this.text = replanSeedJson(this.ev);
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  // 校验失败文案（Web 三类同口径：解析失败 / 非数组 / 第 N 项缺 taskId）
  private replanErrText(errKind: string, errIndex: number): string {
    if (errKind === 'parse') {
      return t($r('app.string.at_wf_replan_err_parse'));
    }
    if (errKind === 'notArray') {
      return t($r('app.string.at_wf_replan_err_notarray'));
    }
    return tf($r('app.string.at_wf_replan_missing_taskid'), errIndex + 1);
  }

  private async submit(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy) {
      return;
    }
    const parsed = parseReplanTasks(this.text);
    if (!parsed.ok) {
      this.errText = this.replanErrText(parsed.errKind, parsed.errIndex);
      return;
    }
    this.busy = true;
    this.errText = '';
    try {
      await replanProject(c, this.ev.runId, parsed.tasks);
      this.toast(t($r('app.string.at_wf_replan_ok')));
      this.onChange();
      this.onClose();
    } catch (e) {
      const msg: string = e instanceof Error ? (e as Error).message : String(e);
      this.errText = `${t($r('app.string.at_wf_replan_failed'))}${msg.length > 0 ? `：${msg}` : ''}`;
    }
    this.busy = false;
  }

  build() {
    // 草稿（text）与提交路径在本组件 → frame 下推组件内
    DialogFrame({
      title: t($r('app.string.at_wf_replan_title')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.replanBody();
      },
      actions: (): void => {
        this.replanActions();
      }
    })
  }

  @Builder
  replanBody() {
    Column({ space: 10 }) {
      Text(t($r('app.string.at_wf_replan_hint')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
      TextArea({ text: $$this.text })
        .fontSize(UiTokens.fsCaption)
        .fontFamily('monospace')
        .height(260)
        .width('100%')
        .backgroundColor($r('app.color.card_glass'))
        .border({ width: 1, color: $r('app.color.line'), radius: 8 })
      if (this.errText.length > 0) {
        Text(this.errText)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
          .width('100%')
      }
    }
    .width('100%')
  }

  @Builder
  replanActions() {
    Row() {
      Button(this.busy ? t($r('app.string.common_loading')) : t($r('app.string.at_wf_replan_submit')))
        .layoutWeight(1)
        .height(38)
        .borderRadius(8)
        .enabled(!this.busy)
        .onClick(() => {
          void this.submit();
        })
    }
    .width('100%')
  }
}
