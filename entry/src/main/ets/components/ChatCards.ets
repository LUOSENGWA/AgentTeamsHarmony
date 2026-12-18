/* 聊天卡组件（工具消息 / 审批卡 / 工作流卡）——自 ChatRoomRows 拆分；wf 状态口径 / 颜色 / 干预与项目页共用 services/AtWorkflow */

import { uiMaterial } from '@kit.ArkUI';
import { t, tf } from '../services/I18n';
import { AtConnection, emptyConnection } from '../services/ConnectionStore';
import { objOf } from '../services/JsonUtil';
import {
  RoomMessage, emptyRoomMessage,
  toolNameOf, thinkingBodyOf, parseApprovalCmds, ApprovalCmds
} from '../services/AtChat';
import {
  WorkflowCardItem, wfGroup, wfStatusColor, wfItemLabel,
  wfClock, pauseProject, resumeProject, WfLiveOverlay
} from '../services/AtWorkflow';
import {
  ApprovalParsed,
  parseApprovalBody, sendApprovalDecision
} from '../services/AtData';
import { accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { PRESS_SCALE, PressLatch, pressTouch } from '../theme/PressFx';
import { FieldSheet, FieldDef, fieldDef } from './FieldSheet';
import { SheetGate, moduleDialogOptions } from './SheetGate';
import { SheetDiag } from './SheetDiag';
import { ConfigurationConstant } from '@kit.AbilityKit';

/* ==================== 工作流卡（状态口径 / 颜色 / 干预见 services/AtWorkflow，与项目页共用） ==================== */

interface WorkflowCardPayload {
  title?: string;
  name?: string;
  status?: string;
  runId?: string;
  run_id?: string;
  subagents?: WorkflowCardItem[];
  steps?: WorkflowCardItem[];
}

export function wfStatusLabel(group: string, raw: string): string {
  if (group === 'pending') {
    return t($r('app.string.at_chat_wf_pending'));
  }
  if (group === 'complete') {
    return t($r('app.string.at_chat_wf_done'));
  }
  if (group === 'cancelled') {
    return t($r('app.string.at_chat_wf_cancelled'));
  }
  if (group === 'error') {
    return t($r('app.string.at_chat_wf_error'));
  }
  if (group === 'paused') {
    return t($r('app.string.at_chat_wf_paused'));
  }
  if (group === 'running') {
    return t($r('app.string.at_chat_wf_running'));
  }
  return raw;
}
/* ==================== 工具消息（折叠气泡；三态 call/ok/fail，对齐 Web ToolBubble） ==================== */

@Component
export struct ToolBubble {
  msg: RoomMessage = emptyRoomMessage();
  @State expanded: boolean = false;

  private head(): string {
    const first: string = this.msg.body.split('\n')[0];
    return first.trimStart();
  }

  // 三态判据（Web 同款）：首行 ✅ 开头 → ok / ❌ 开头 → fail / 其余 → call（进行中）
  private status(): string {
    const h: string = this.head();
    if (h.startsWith('✅')) {
      return 'ok';
    }
    if (h.startsWith('❌')) {
      return 'fail';
    }
    return 'call';
  }

  private restLines(): string[] {
    const lines: string[] = this.msg.body.split('\n');
    const rest: string[] = [];
    for (let i = 1; i < lines.length; i++) {
      rest.push(lines[i]);
    }
    return rest;
  }

  // 工具名（🔧/✅/❌ 后首个标识符；回退首行前 40 字）
  private name(): string {
    const n: string = toolNameOf(this.msg.body);
    if (n.length > 0) {
      return n;
    }
    const first: string = this.msg.body.split('\n')[0];
    return first.length > 40 ? first.slice(0, 40) : first;
  }

  // 折叠预览（后续行空格合并、去 ``` 围栏、前 80 字）
  // 展开详情（后续行，保留原始换行）
  private detail(): string {
    return this.restLines().join('\n').trim();
  }

  private statusColor(): ResourceColor {
    const s: string = this.status();
    if (s === 'ok') {
      return $r('app.color.status_success');
    }
    if (s === 'fail') {
      return $r('app.color.status_error');
    }
    return $r('app.color.text_secondary');
  }

  private statusIconRes(): Resource {
    const s: string = this.status();
    if (s === 'ok') {
      return $r('app.media.check');
    }
    if (s === 'fail') {
      return $r('app.media.x');
    }
    return $r('app.media.wrench');
  }

  private label(): string {
    const s: string = this.status();
    if (s === 'ok') {
      return t($r('app.string.at_tool_label_result'));
    }
    if (s === 'fail') {
      return t($r('app.string.at_tool_label_error'));
    }
    return t($r('app.string.at_tool_label_param'));
  }

  build() {
    Column()
      {
        Row()
          {
            Image(this.statusIconRes())
              .width(14)
              .height(14)
              .fillColor(this.statusColor())
            Text(this.name())
              .fontSize(UiTokens.fsCaption)
              .fontWeight(600)
              .fontFamily('monospace')
              .fontColor(this.statusColor())
              // 折叠态只留工具名（不截断、不省略）；完整参数/结果在展开态
              .layoutWeight(1)
              .wordBreak(WordBreak.BREAK_ALL)
              .margin({ left: 6 })
            // 该 Image 仅 rotate 一个属性随展开态变化：单参属性动画即等价「仅旋转动画」
            Image($r('app.media.chevron_down'))
              .width(11)
              .height(11)
              .fillColor($r('app.color.text_tertiary'))
              .rotate({ angle: this.expanded ? 180 : 0 })
              .animation({ duration: 200, curve: Curve.EaseInOut })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        if (this.expanded && this.detail().length > 0) {
          Column()
            {
              Text(this.label())
                .fontSize(10.5)
                .fontColor($r('app.color.text_tertiary'))
              Scroll()
                {
                  Text(this.detail())
                    .fontSize(UiTokens.fsCaption)
                    // 工具输出多为代码/路径：等宽（Web pre 同款）
                    .fontFamily('monospace')
                    .fontColor(this.status() === 'fail' ? $r('app.color.tool_fail_text') : $r('app.color.text_secondary'))
                    .wordBreak(WordBreak.BREAK_ALL)
                    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
                }
                .constraintSize({ maxHeight: 420 })
                .borderRadius(6)
                .backgroundColor(this.status() === 'fail' ? $r('app.color.tool_fail_bg') : $r('app.color.tool_detail_bg'))
                .border({
                  width: 1,
                  color: this.status() === 'fail' ? $r('app.color.tool_fail_border') : $r('app.color.tool_detail_border')
                })
            }
            .width('100%')
            .margin({ top: 6 })
            .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -6 })))
        }
      }
      .constraintSize({ maxWidth: 560 })
      .backgroundColor($r('app.color.card_glass'))
      .borderRadius(UiTokens.cardRadius)
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .onClick((): void => {
        this.expanded = !this.expanded;
      })
  }
}

/* ==================== 思考块（💭 灰块，默认折叠；对齐 WorkerChatsPanel 灰块 + Web ToolBubble 骨架） ==================== */

@Component
export struct ThinkingBubble {
  msg: RoomMessage = emptyRoomMessage();
  @State expanded: boolean = false;

  // 剥 `Thinking:` 前缀行与空行后的正文
  private body(): string {
    return thinkingBodyOf(this.msg.body);
  }

  build() {
    Column() {
      Row() {
        Text('💭')
          .fontSize(13)
        Text(t($r('app.string.at_thinking_label')))
          .fontSize(UiTokens.fsCaption)
          .fontWeight(600)
          .fontColor($r('app.color.text_secondary'))
          // 折叠态只留标签（不截断、不省略）；全文在展开态
          .layoutWeight(1)
          .margin({ left: 6 })
        // 仅 rotate 随展开态变化：单参属性动画即等价「仅旋转动画」
        Image($r('app.media.chevron_down'))
          .width(11)
          .height(11)
          .fillColor($r('app.color.text_tertiary'))
          .rotate({ angle: this.expanded ? 180 : 0 })
          .animation({ duration: 200, curve: Curve.EaseInOut })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.expanded && this.body().length > 0) {
        Scroll() {
          Text(this.body())
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .wordBreak(WordBreak.BREAK_ALL)
            .padding({ left: 10, right: 10, top: 8, bottom: 8 })
        }
        .constraintSize({ maxHeight: 420 })
        .borderRadius(6)
        .backgroundColor($r('app.color.tool_detail_bg'))
        .border({ width: 1, color: $r('app.color.tool_detail_border') })
        .margin({ top: 6 })
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -6 })))
      }
    }
    .constraintSize({ maxWidth: 560 })
    .backgroundColor($r('app.color.card_glass'))
    .borderRadius(UiTokens.cardRadius)
    .padding({ left: 10, right: 10, top: 4, bottom: 4 })
    .onClick((): void => {
      this.expanded = !this.expanded;
    })
  }
}

/* ==================== 审批卡 ==================== */

@Component
export struct ApprovalCard {
  msg: RoomMessage = emptyRoomMessage();
  conn: AtConnection = emptyConnection();
  roomId: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State busy: boolean = false;
  // 已决态（宿主页面级 resolved 表传入，发送成功后回写）：'' = 未决 / 'approve' / 'deny'
  // ——Web RoomChat 页面级 Record<event_id, 'approve'|'deny'> 同款：卡片本地 @State 在行重建
  // 后丢失，上提页面级后切页/线程往返不丢；行经 :ra key 重建取值
  resolved: string = '';
  onResolved: (eventId: string, verdict: string) => void = (eventId: string, verdict: string): void => {};
  // 批准/拒绝跟手收缩（参照 ApprovalCard：按钮按压走 PressFx；小并排键不挂点光源）
  @State btnPressed: number = -1;
  private btnLatch: PressLatch = new PressLatch();
  private parsed: ApprovalParsed = { severity: 'MEDIUM', toolName: '', summary: '' };
  private cmds: ApprovalCmds | null = null;

  // 0 批准 / 1 拒绝
  private onBtnTouch(idx: number, e: TouchEvent): void {
    pressTouch(this.getUIContext(), e, this.btnLatch, (v: boolean): void => {
      this.btnPressed = v ? idx : -1;
    });
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    this.parsed = parseApprovalBody(this.msg.body);
    this.cmds = parseApprovalCmds(this.msg.body);
  }

  private sevColor(): string {
    const s: string = this.parsed.severity;
    if (s === 'CRITICAL' || s === 'HIGH') {
      return '#f5222d';
    }
    if (s === 'MEDIUM') {
      return '#fa8c16';
    }
    if (s === 'LOW') {
      return '#52c41a';
    }
    return '#fa8c16';
  }

  private localpart(): string {
    return this.msg.sender.split(':')[0].replace(/^@/, '');
  }

  private async act(approve: boolean): Promise<void> {
    if (this.busy || this.resolved.length > 0) {
      return;
    }
    const c: ApprovalCmds | null = this.cmds;
    if (c === null) {
      return;
    }
    this.busy = true;
    try {
      await sendApprovalDecision(this.conn, this.roomId, this.msg.sender,
        c.approveCmd, c.denyCmd, this.msg.eventId, this.msg.sender, this.msg.body, approve);
      // 仅在发送成功后回写宿主页面级表（Web 同款语义：失败保留按钮可重试）
      this.onResolved(this.msg.eventId, approve ? 'approve' : 'deny');
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_action_failed')) });
    }
    this.busy = false;
  }

  @Builder
  hint() {
    if (this.cmds !== null) {
      Text(tf($r('app.string.at_chat_approval_hint'), this.localpart(), this.cmds.approveCmd))
        .fontSize(10.5)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 5 })
        // 命令是审批依据，完整展示（不截断/不省略）
        .wordBreak(WordBreak.BREAK_ALL)
    }
  }

  build() {
    Column()
      {
        Row()
          {
            Image($r('app.media.shield_check'))
              .width(20)
              .height(20)
              .fillColor(this.sevColor())
            Column()
              {
                Row()
                  {
                    Text(t($r('app.string.at_chat_approval_title')))
                      .fontSize(13.5)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.text_primary_strong'))
                    Text(this.parsed.severity)
                      .fontSize(10)
                      .fontColor(this.sevColor())
                      .margin({ left: 8 })
                  }
                  .alignItems(VerticalAlign.Center)
                if (this.parsed.toolName.length > 0) {
                  Text(`Tool: ${this.parsed.toolName}`)
                    .fontSize(UiTokens.fsChip)
                    .fontFamily('monospace')
                    .fontColor($r('app.color.text_tertiary'))
                    .margin({ top: 3 })
                    .wordBreak(WordBreak.BREAK_ALL)
                }
                if (this.parsed.summary.length > 0) {
                  Text(this.parsed.summary)
                    .fontSize(UiTokens.fsCaption)
                    .fontColor($r('app.color.text_secondary'))
                    .margin({ top: 3 })
                    // 审批摘要即正文：完整展示（不截断/不省略）
                    .wordBreak(WordBreak.BREAK_ALL)
                }
                this.hint()
              }
              .alignItems(HorizontalAlign.Start)
              .margin({ left: 8 })
              .layoutWeight(1)
          }
          .alignItems(VerticalAlign.Top)
          .padding({ left: 14, right: 14, top: 10, bottom: 10 })
        if (this.resolved.length > 0) {
          // 已决态（Web 同款：按裁决显「已批准/已拒绝」、无按钮、整卡降透明度）
          Row()
            {
              Image(this.resolved === 'approve' ? $r('app.media.circle_check') : $r('app.media.circle_x'))
                .width(13)
                .height(13)
                .fillColor(this.resolved === 'approve' ? $r('app.color.status_success') : $r('app.color.status_error'))
              Text(this.resolved === 'approve'
                ? t($r('app.string.at_chat_approval_approved'))
                : t($r('app.string.at_chat_approval_denied')))
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_tertiary'))
                .margin({ left: 4 })
            }
            .alignItems(VerticalAlign.Center)
            .padding({ left: 14, bottom: 10 })
        } else if (this.cmds !== null) {
          Row()
            {
              // 批准/拒绝为瞬时动作 → 真按钮（保留 PressFx 自绘按压态，不挂 Toggle 开关态）
              Button({ type: ButtonType.Normal, stateEffect: false }) {
                Text(t($r('app.string.at_home_approve')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor(Color.White)
              }
              .height(30)
              .padding({ left: 16, right: 16 })
              .borderRadius(8)
              .backgroundColor(this.busy ? $r('app.color.card_bg') : accentColor(this.isDark))
              .scale({ x: this.btnPressed === 0 ? PRESS_SCALE : 1, y: this.btnPressed === 0 ? PRESS_SCALE : 1 })
              .onTouch((e: TouchEvent): void => {
                this.onBtnTouch(0, e);
              })
              .onClick((): void => {
                void this.act(true);
              })
              Button({ type: ButtonType.Normal, stateEffect: false }) {
                Text(t($r('app.string.at_home_deny')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor(Color.White)
              }
              .height(30)
              .padding({ left: 16, right: 16 })
              .borderRadius(8)
              .margin({ left: 8 })
              .backgroundColor(this.busy ? $r('app.color.card_bg') : $r('app.color.status_error'))
              .scale({ x: this.btnPressed === 1 ? PRESS_SCALE : 1, y: this.btnPressed === 1 ? PRESS_SCALE : 1 })
              .onTouch((e: TouchEvent): void => {
                this.onBtnTouch(1, e);
              })
              .onClick((): void => {
                void this.act(false);
              })
            }
            .padding({ left: 14, right: 14, bottom: 10 })
        }
      }
      .constraintSize({ maxWidth: 440 })
      .backgroundColor($r('app.color.card_surface'))
      .borderRadius(UiTokens.cardRadius)
      .border({ width: { left: 3 }, color: { left: this.sevColor() } })
      .opacity(this.resolved.length > 0 ? 0.7 : 1)
  }
}

/* ==================== 工作流卡（payload 快照 + 暂停/恢复） ==================== */

@Component
export struct WorkflowCard {
  msg: RoomMessage = emptyRoomMessage();
  conn: AtConnection = emptyConnection();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 窗口宽（节点绑定半模态已停用，窗口级对话框不消费此值；保留属性兼容宿主传参）
  pageW: number = 0;
  // 正源 live overlay（逐字段 live-first、回退消息快照；null = 尚未取到 / 无该项目）
  live: WfLiveOverlay | null = null;
  onOpenProject: (runId: string) => void = (runId: string): void => {};
  // 暂停原因半模态：节点绑定半模态在 NavDestination 子树内会被框架立即关闭，
  // 改窗口级对话框；gate 实例保留仅取日志标签
  @State pausing: boolean = false;
  // 暂停/恢复跟手收缩（小并排键不挂点光源，光由材质 lightEffect 承载）
  @State btnPressed: number = -1;
  private btnLatch: PressLatch = new PressLatch();
  private payload: WorkflowCardPayload = {};
  private pauseGate: SheetGate = new SheetGate('chat.pause');
  // 对话框 id（openCustomDialog 返回值，closeCustomDialog 用；-1 = 未打开）
  private pauseDialogId: number = -1;
  private pauseDefs: FieldDef[] = [];

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    this.payload = this.parsePayload();
  }

  // 0 暂停 / 1 恢复
  private onBtnTouch(idx: number, e: TouchEvent): void {
    pressTouch(this.getUIContext(), e, this.btnLatch, (v: boolean): void => {
      this.btnPressed = v ? idx : -1;
    });
  }

  private strField(w: Record<string, Object>, k: string): string | undefined {
    const v: Object = w[k];
    return typeof v === 'string' ? v as string : undefined;
  }

  private itemArr(w: Record<string, Object>, k: string): WorkflowCardItem[] {
    const v: Object = w[k];
    const out: WorkflowCardItem[] = [];
    if (Array.isArray(v)) {
      for (const it of v as Object[]) {
        const r: Record<string, Object> | null = objOf(it);
        if (r !== null) {
          const item: WorkflowCardItem = {};
          item.id = this.strField(r, 'id');
          item.name = this.strField(r, 'name');
          item.title = this.strField(r, 'title');
          item.status = this.strField(r, 'status');
          out.push(item);
        }
      }
    }
    return out;
  }

  private parsePayload(): WorkflowCardPayload {
    const p: WorkflowCardPayload = {};
    const w: Record<string, Object> | null = this.msg.workflow;
    if (w === null) {
      return p;
    }
    p.title = this.strField(w, 'title');
    p.name = this.strField(w, 'name');
    p.status = this.strField(w, 'status');
    p.runId = this.strField(w, 'runId');
    p.run_id = this.strField(w, 'run_id');
    p.subagents = this.itemArr(w, 'subagents');
    p.steps = this.itemArr(w, 'steps');
    return p;
  }

  private runId(): string {
    const p: WorkflowCardPayload = this.payload;
    if (p.runId !== undefined && p.runId.length > 0) {
      return p.runId;
    }
    if (p.run_id !== undefined && p.run_id.length > 0) {
      return p.run_id;
    }
    return '';
  }

  // 逐字段 live-first、回退消息快照（正源 15s 轮询到的项目状态优先）
  private status(): string {
    const l: WfLiveOverlay | null = this.live;
    if (l !== null && l.status.length > 0) {
      return l.status;
    }
    const p: WorkflowCardPayload = this.payload;
    return p.status !== undefined ? p.status : '';
  }

  private title(): string {
    const l: WfLiveOverlay | null = this.live;
    if (l !== null && l.title.length > 0) {
      return l.title;
    }
    const p: WorkflowCardPayload = this.payload;
    if (p.title !== undefined && p.title.length > 0) {
      return p.title;
    }
    if (p.name !== undefined && p.name.length > 0) {
      return p.name;
    }
    return t($r('app.string.at_chat_wf_title'));
  }

  private stepsArr(): WorkflowCardItem[] {
    const l: WfLiveOverlay | null = this.live;
    if (l !== null && l.steps.length > 0) {
      return l.steps;
    }
    return this.payload.steps !== undefined ? this.payload.steps : [];
  }

  private workersArr(): WorkflowCardItem[] {
    const l: WfLiveOverlay | null = this.live;
    if (l !== null && l.subagents.length > 0) {
      return l.subagents;
    }
    return this.payload.subagents !== undefined ? this.payload.subagents : [];
  }

  private canPause(): boolean {
    if (this.runId().length === 0) {
      return false;
    }
    const s: string = this.status().toLowerCase();
    return s === 'active' || s === 'planning' || s === 'in_progress' || s === 'running';
  }

  private canResume(): boolean {
    return this.runId().length > 0 && this.status().toLowerCase() === 'paused';
  }

  private doneCount(): number {
    const steps: WorkflowCardItem[] = this.stepsArr();
    let n: number = 0;
    for (const s of steps) {
      if (wfGroup(s.status !== undefined ? s.status : '') === 'complete') {
        n++;
      }
    }
    return n;
  }

  private stepsTotal(): number {
    return this.stepsArr().length;
  }

  private barColor(): string {
    const g: string = wfGroup(this.status());
    if (g === 'complete') {
      return '#52c41a';
    }
    if (g === 'error') {
      return '#ff4d4f';
    }
    return '#722ed1';
  }

  // live 徽标文案（正源在途时显示：live + 快照时刻）
  private liveBadgeText(): string {
    const l: WfLiveOverlay | null = this.live;
    if (l === null) {
      return '';
    }
    const clock: string = wfClock(l.ts);
    return clock.length > 0 ? `${t($r('app.string.at_wf_live'))} ${clock}` : t($r('app.string.at_wf_live'));
  }

  // 下一步 = 第一个非完成非失败的步骤
  private isNext(it: WorkflowCardItem): boolean {
    const steps: WorkflowCardItem[] = this.stepsArr();
    for (const s of steps) {
      const g: string = wfGroup(s.status !== undefined ? s.status : '');
      if (g !== 'complete' && g !== 'error') {
        return s === it;
      }
    }
    return false;
  }

  private stepGroup(it: WorkflowCardItem): string {
    return wfGroup(it.status !== undefined ? it.status : '');
  }

  private openPauseSheet(): void {
    this.pauseDefs = [
      fieldDef('reason', t($r('app.string.at_chat_wf_pause_reason')), 'textarea', false,
        t($r('app.string.at_chat_wf_pause_reason')))
    ];
    // 聊天卡无 pageW 口径 → 底部形态（92% 宽）
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.pauseGate, false, (): void => { this.pauseSheet(); }
    )).then((id: number): void => {
      this.pauseDialogId = id;
      SheetDiag.log('dlg-opened', `chat.pause id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'chat.pause');
    });
  }

  private async doPause(reason: string): Promise<void> {
    if (this.pausing) {
      return;
    }
    this.pausing = true;
    try {
      await pauseProject(this.conn, this.runId(), reason);
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_wf_paused_ok')) });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_wf_pause_failed')) });
    }
    this.pausing = false;
  }

  private async doResume(): Promise<void> {
    if (this.pausing) {
      return;
    }
    this.pausing = true;
    try {
      await resumeProject(this.conn, this.runId());
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_wf_resumed_ok')) });
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_wf_resume_failed')) });
    }
    this.pausing = false;
  }

  @Builder
  pauseSheet() {
    FieldSheet({
      title: t($r('app.string.at_chat_wf_pause_title')),
      defs: this.pauseDefs,
      initial: {},
      onSave: async (values: Record<string, Object>): Promise<void> => {
        const reason: string = typeof values['reason'] === 'string' ? values['reason'] as string : '';
        if (this.pauseDialogId >= 0) {
          void this.getUIContext().getPromptAction().closeCustomDialog(this.pauseDialogId);
          this.pauseDialogId = -1;
        }
        await this.doPause(reason);
      },
      onClose: (): void => {
        if (this.pauseDialogId >= 0) {
          void this.getUIContext().getPromptAction().closeCustomDialog(this.pauseDialogId);
          this.pauseDialogId = -1;
        }
      }
    })
  }

  @Builder
  stepIcon(it: WorkflowCardItem) {
    if (this.stepGroup(it) === 'complete') {
      Image($r('app.media.check'))
        .width(14)
        .height(14)
        .fillColor('#52c41a')
    } else if (this.stepGroup(it) === 'error') {
      Image($r('app.media.circle_x'))
        .width(14)
        .height(14)
        .fillColor('#ff4d4f')
    } else if (this.isNext(it)) {
      Image($r('app.media.circle_dot'))
        .width(14)
        .height(14)
        .fillColor('#722ed1')
    } else {
      Image($r('app.media.circle_dot'))
        .width(14)
        .height(14)
        .fillColor($r('app.color.text_tertiary'))
    }
  }

  build() {
    Column({ space: 8 })
      {
        // 头部：图标 + 标题 + 状态徽标
        Row()
          {
            Row()
              {
                Image($r('app.media.gear'))
                  .width(15)
                  .height(15)
                  .fillColor('#722ed1')
                // 项目名属消息内容：完整展示（不截断/不省略）
                Text(this.title())
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary_strong'))
                  .margin({ left: 6 })
                  .layoutWeight(1)
                  .wordBreak(WordBreak.BREAK_ALL)
              }
              .alignItems(VerticalAlign.Center)
              .layoutWeight(1)
            if (this.live !== null) {
              Row()
                {
                  Circle()
                    .fill('#10b981')
                    .width(6)
                    .height(6)
                  Text(this.liveBadgeText())
                    .fontSize(10)
                    .fontColor('#10b981')
                    .margin({ left: 4 })
                }
                .alignItems(VerticalAlign.Center)
                .margin({ left: 8 })
            }
            Text(wfStatusLabel(wfGroup(this.status()), this.status()))
              .fontSize(UiTokens.fsChip)
              .fontColor(wfStatusColor(wfGroup(this.status())))
              .padding({ left: 8, right: 8, top: 1, bottom: 1 })
              .borderRadius(9)
              .border({ width: 1, color: wfStatusColor(wfGroup(this.status())) })
          }
          .alignItems(VerticalAlign.Center)
        if (this.runId().length > 0) {
          Row()
            {
              Text(t($r('app.string.at_chat_wf_run_id')))
                .fontSize(10.5)
                .fontColor($r('app.color.text_tertiary'))
              Text(this.runId())
                .fontSize(10.5)
                .fontFamily('monospace')
                .fontColor($r('app.color.text_tertiary'))
                .margin({ left: 6 })
                .layoutWeight(1)
                .wordBreak(WordBreak.BREAK_ALL)
            }
            .alignItems(VerticalAlign.Center)
        }
        // 参与 Worker（live-first）
        if (this.workersArr().length > 0) {
          Column()
            {
              Text(t($r('app.string.at_chat_wf_workers')))
                .fontSize(UiTokens.fsCaption)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_secondary'))
              ForEach(this.workersArr(), (it: WorkflowCardItem): void => {
                Row()
                  {
                    // 任务/成员名属消息内容：完整展示、按宽换行
                    Text(wfItemLabel(it))
                      .fontSize(12.5)
                      .fontColor($r('app.color.text_primary_strong'))
                      .wordBreak(WordBreak.BREAK_ALL)
                      .layoutWeight(1)
                    Text(wfStatusLabel(wfGroup(it.status !== undefined ? it.status : ''),
                      it.status !== undefined ? it.status : ''))
                      .fontSize(UiTokens.fsChip)
                      .fontColor(wfStatusColor(wfGroup(it.status !== undefined ? it.status : '')))
                  }
                  .alignItems(VerticalAlign.Center)
                  .padding({ top: 3, right: 6, bottom: 2, left: 6 })
              }, (it: WorkflowCardItem, idx: number): string => `wf-worker-${idx}-${it.name ?? ''}`)
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
        }
        // 执行步骤（live-first）
        if (this.stepsArr().length > 0) {
          Column()
            {
              Row()
                {
                  Text(t($r('app.string.at_chat_wf_steps')))
                    .fontSize(UiTokens.fsCaption)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_secondary'))
                  Text(`${this.doneCount()}/${this.stepsTotal()}`)
                    .fontSize(UiTokens.fsChip)
                    .fontColor($r('app.color.text_tertiary'))
                }
                .width('100%')
                .justifyContent(FlexAlign.SpaceBetween)
                .alignItems(VerticalAlign.Center)
              Row()
                {
                  Row()
                    .width(`${this.stepsTotal() > 0 ? Math.round(this.doneCount() * 100 / this.stepsTotal()) : 0}%`)
                    .height(6)
                    .borderRadius(3)
                    .backgroundColor(this.barColor())
                }
                .width('100%')
                .height(6)
                .borderRadius(3)
                .backgroundColor($r('app.color.line'))
                .margin({ top: 4 })
              ForEach(this.stepsArr(), (it: WorkflowCardItem): void => {
                Row()
                  {
                    this.stepIcon(it)
                    Text(wfItemLabel(it))
                      .fontSize(12.5)
                      .fontColor(this.isNext(it) ? '#722ed1' : $r('app.color.text_primary_strong'))
                      .margin({ left: 6 })
                      .layoutWeight(1)
                      .wordBreak(WordBreak.BREAK_ALL)
                  }
                  .alignItems(VerticalAlign.Center)
                  .width('100%')
                  .borderRadius(8)
                  .padding({ top: 2, right: 6, bottom: 2, left: 6 })
                  .margin({ top: 3 })
                  .backgroundColor(this.isNext(it) ? 'rgba(114,46,209,0.08)' : Color.Transparent)
                  .border(this.isNext(it)
                    ? { width: 1, color: '#722ed1', style: BorderStyle.Dashed }
                    : { width: 0, color: Color.Transparent })
              }, (it: WorkflowCardItem, idx: number): string => `wf-step-${idx}-${it.status ?? ''}`)
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
        }
        // 暂停 / 恢复
        if (this.canPause()) {
          Row()
            {
              // 暂停为瞬时动作 → 真按钮（保留 PressFx 自绘按压态，不挂 Toggle 开关态）
              Button({ type: ButtonType.Normal, stateEffect: false }) {
                Text(t($r('app.string.at_chat_wf_pause')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor($r('app.color.text_primary_strong'))
              }
              .height(28)
              .padding({ left: 14, right: 14 })
              .borderRadius(8)
              .backgroundColor(this.pausing ? $r('app.color.card_bg') : $r('app.color.card_glass'))
              .scale({ x: this.btnPressed === 0 ? PRESS_SCALE : 1, y: this.btnPressed === 0 ? PRESS_SCALE : 1 })
              .onTouch((e: TouchEvent): void => {
                this.onBtnTouch(0, e);
              })
              .onClick((): void => {
                this.openPauseSheet();
              })
            }
            .width('100%')
        }
        if (this.canResume()) {
          Row()
            {
              // 恢复为瞬时动作 → 真按钮（保留 PressFx 自绘按压态，不挂 Toggle 开关态）
              Button({ type: ButtonType.Normal, stateEffect: false }) {
                Text(t($r('app.string.at_chat_wf_resume')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor(Color.White)
              }
              .height(28)
              .padding({ left: 14, right: 14 })
              .borderRadius(8)
              .backgroundColor(this.pausing ? $r('app.color.card_bg') : accentColor(this.isDark))
              .scale({ x: this.btnPressed === 1 ? PRESS_SCALE : 1, y: this.btnPressed === 1 ? PRESS_SCALE : 1 })
              .onTouch((e: TouchEvent): void => {
                this.onBtnTouch(1, e);
              })
              .onClick((): void => {
                void this.doResume();
              })
            }
            .width('100%')
        }
        // body 即消息内容：完整展示、按宽换行（不截断/不省略）
        if (this.msg.body.length > 0) {
          Text(this.msg.body)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .wordBreak(WordBreak.BREAK_ALL)
        }
      }
      .constraintSize({ maxWidth: 560 })
      .backgroundColor($r('app.color.card_surface'))
      .borderRadius(UiTokens.cardRadius)
      .border({
        width: { left: 4, top: 1, right: 1, bottom: 1 },
        color: {
          left: '#722ed1',
          top: $r('app.color.line'),
          right: $r('app.color.line'),
          bottom: $r('app.color.line')
        }
      })
      .padding({ top: 10, right: 12, bottom: 10, left: 12 })
      .margin({ top: 4 })
      .onClick((): void => {
        const rid: string = this.runId();
        if (rid.length > 0) {
          this.onOpenProject(rid);
        }
      })
  }
}
