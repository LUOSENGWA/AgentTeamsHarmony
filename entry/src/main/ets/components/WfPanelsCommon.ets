/*
 * 工作流面板公共件 —— 时间/标签工具 + 状态胶囊 + 步骤 chip + 干预横幅 + loop 计划。
 *
 * 由 WorkflowPanels.ets（2566 行单体）拆出（单文件 ≤800 行），
 * 本文件承载被多兄弟文件共用的纯工具与基础构件：
 *   - 工具：nanoToMs / wfGroupLabelOf / clockSec / fmtWfTime / mxidLocalPart /
 *     evChipColor / mxidShort / wfNodeLabel / wfStatusLabel / wfArtifactLines /
 *     wfBaseName / ArtifactLineSpec
 *   - 构件：WfStatusChip / WfStepsChips / WfInterruptActions / WfInterruptsBlock / WfLoopBlock
 *
 * 拆分兄弟：WfPanelsTimeline（WfTimeline + WfEventStream）/
 * WfPanelsCard（WfEventCard + WfInterventionActions + WfBoardCard + WfReplanSheet）/
 * WfPanelsTaskSheet（WfTaskDetailSheet + WfTaskCancelDialog）/
 * WfPanelsTopo（WfTopoSections）。
 */
import { LengthMetrics } from '@kit.ArkUI';
import { t, tf } from '../services/I18n';
import { AtConnection } from '../services/ConnectionStore';
import { requestChatRoom } from '../services/AppEvents';
import {
  WfInterrupt, WfNode, TaskDetail, LoopTask, LoopInfo, WorkflowCardItem, WorkflowEvent,
  wfGroup, wfStatusColor, wfTaskStatusColor, shortIdOf, resumeProject
} from '../services/AtWorkflow';
import {
  PendingOption, PendingResolution,
  parseOptions, getPendingResolutions, ensurePendingLoaded, sendInterventionReply
} from '../services/AtPending';
import { accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { showToast } from './PromptUtil';
import { ConfigurationConstant } from '@kit.AbilityKit';

/** unixNano 字符串 → ms（按位数分流，避免 19 位数字溢出 Number） */
export function nanoToMs(s: string): number {
  if (s.length === 0) {
    return 0;
  }
  if (s.length >= 16) {
    return Number(s.slice(0, 13));
  }
  const n: number = Number(s);
  if (Number.isNaN(n)) {
    return 0;
  }
  return s.length <= 12 ? n * 1000 : n;
}

/** 状态胶囊文案（wfGroup → 既有聊天卡键，避免重复造词） */
export function wfGroupLabelOf(group: string): Resource {
  if (group === 'complete') {
    return $r('app.string.at_chat_wf_done');
  }
  if (group === 'cancelled') {
    return $r('app.string.at_chat_wf_cancelled');
  }
  if (group === 'error') {
    return $r('app.string.at_chat_wf_error');
  }
  if (group === 'paused') {
    return $r('app.string.at_chat_wf_paused');
  }
  if (group === 'running') {
    return $r('app.string.at_chat_wf_running');
  }
  return $r('app.string.at_chat_wf_pending');
}

/** ms → "HH:mm:ss"（事件流时间列；ts 无效返回空串） */
export function clockSec(ts: number): string {
  if (ts <= 0) {
    return '';
  }
  const d: Date = new Date(ts);
  const hh: string = `${d.getHours()}`.padStart(2, '0');
  const mm: string = `${d.getMinutes()}`.padStart(2, '0');
  const ss: string = `${d.getSeconds()}`.padStart(2, '0');
  return `${hh}:${mm}:${ss}`;
}

/** ms → "M月D日 HH:mm"（at_art_date_md 的当前 locale 渲染；Web fmtTime 同源：项目列表副行/宽表时间列/轨道行） */
export function fmtWfTime(ts: number): string {
  if (ts <= 0) {
    return '';
  }
  const d: Date = new Date(ts);
  const hh: string = `${d.getHours()}`.padStart(2, '0');
  const mm: string = `${d.getMinutes()}`.padStart(2, '0');
  return tf($r('app.string.at_art_date_md'), d.getMonth() + 1, d.getDate(), `${hh}:${mm}`);
}

/** MXID → 本地部分（首个 ':' 前段、去前导 '@'；普通名原样）。
 * 协调者/责任人展示与 Web `split(":")[0].replace(/^@/,"")` 同源。 */
export function mxidLocalPart(s: string): string {
  let out: string = s;
  const i: number = out.indexOf(':');
  if (i >= 0) {
    out = out.substring(0, i);
  }
  if (out.length > 0 && out.charAt(0) === '@') {
    out = out.substring(1);
  }
  return out;
}

/** 事件流 from/to 状态 chip 配色（Web STATUS_CHIP 同值） */
export function evChipColor(status: string): string {
  const s: string = status.toLowerCase();
  if (s === 'planned') {
    return '#999999';
  }
  if (s === 'prepared') {
    return '#8c8c8c';
  }
  if (s === 'assigned' || s === 'in_progress' || s === 'in-progress') {
    return '#1677ff';
  }
  if (s === 'submitted') {
    return '#722ed1';
  }
  if (s === 'completed' || s === 'done' || s === 'success') {
    return '#52c41a';
  }
  if (s === 'revision') {
    return '#fa8c16';
  }
  if (s === 'blocked') {
    return '#fa541c';
  }
  if (s === 'cancelled' || s === 'canceled') {
    return '#ff4d4f';
  }
  return '#999999';
}

// ==================== 状态胶囊 / 步骤 chip ====================

@Component
export struct WfStatusChip {
  status: string = '';
  @Builder
  chip(label: string, color: string) {
    Text(label)
      .fontSize(10)
      .fontColor(color)
      .backgroundColor(`${color}1A`)
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      .borderRadius(4)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  build() {
    this.chip(t(wfGroupLabelOf(wfGroup(this.status))), wfStatusColor(wfGroup(this.status)))
  }
}

@Component
export struct WfStepsChips {
  items: WorkflowCardItem[] = [];
  max: number = 8;

  // chip 文案（与 WfEventCard.stepsNames 同名口径：name 优先 title）
  private labelOf(it: WorkflowCardItem): string {
    if (it.name !== undefined && it.name.length > 0) {
      return it.name;
    }
    if (it.title !== undefined && it.title.length > 0) {
      return it.title;
    }
    return '';
  }

  // 状态色（Web EventCard steps Tag color=statusMeta 等价）
  private colorOf(it: WorkflowCardItem): string {
    return wfTaskStatusColor(it.status !== undefined ? it.status : '');
  }

  build() {
    if (this.items.length > 0) {
      Flex({ wrap: FlexWrap.Wrap }) {
        // 底色 = 状态色 10% 淡染，同 WfStatusChip 既有 chip 口径
        ForEach(this.items.slice(0, this.max), (item: WorkflowCardItem): void => {
          Text(this.labelOf(item))
            .fontSize(UiTokens.fsChip)
            .fontColor(this.colorOf(item))
            .backgroundColor(`${this.colorOf(item)}1A`)
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(6)
            .margin({ right: 6, bottom: 6 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }, (item: WorkflowCardItem, i: number): string => `step:${i}:${this.labelOf(item)}`)
      }
      .width('100%')
    }
  }
}

// ==================== 人工干预横幅 ====================

// 单条 interrupt 的介入操作区（插件 workflowboard/blocks.tsx InterruptActions 1:1 移植）：
// 有 options → 选项按钮（recommended 强调实底 + 白字）；无 → 单行输入 + 提交；
// action=resume + allowAccept → 额外「恢复项目」（复用 resumeProject，同
// WfInterventionActions.doResume 口径）；「去房间」深链 ev.roomId 存在时恒给
// （requestChatRoom 全局事件，聊天页签订阅打开）。提交走 AtPending
// sendInterventionReply 单一发送链（房间消息【干预答复】前缀 + resolve 记账
// + 同 taskId 跨源同伴清理，与房内阻塞条共用）；已答 → 只读回显不重复提交。
@Component
export struct WfInterruptActions {
  ev: WorkflowEvent = new WorkflowEvent();
  conn: AtConnection | null = null;
  interrupt: WfInterrupt = new WfInterrupt();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 介入成功后的宿主刷新（宿主：失效缓存 + 强制重取）
  onChanged: () => void = (): void => {};

  @State answer: string = '';
  // 单一 busy 同时覆盖提交与恢复（插件 InterruptActions 同口径）
  @State busy: boolean = false;
  // 池 KV 载入完成标志：只读回显依赖 resolutions 记账，载入前的首帧不误判为未答
  @State ready: boolean = false;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    void ensurePendingLoaded().then((): void => {
      this.ready = true;
    });
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  // pending id 口径 = syncPendingFromWorkflow 入池口径 `${runId}:${it.id}:${it.value}`
  private pendingIdOf(): string {
    return `${this.ev.runId}:${this.interrupt.id}:${this.interrupt.value}`;
  }

  private resolutionOf(): PendingResolution | null {
    for (const r of getPendingResolutions()) {
      if (r.id === this.pendingIdOf()) {
        return r;
      }
    }
    return null;
  }

  private optionsOf(): PendingOption[] {
    const src: string = this.interrupt.description.length > 0 ? this.interrupt.description : this.interrupt.value;
    const out: PendingOption[] | null = parseOptions(src);
    return out === null ? [] : out;
  }

  // App 侧 WfInterrupt 已扁平化（action_request.action / config.allow_accept）
  private canResume(): boolean {
    return this.interrupt.action === 'resume' && this.interrupt.allowAccept;
  }

  // 回显文案（插件同口径：sent=已提交等待处理，其余=已介入；answer 非空追加）
  private echoText(): string {
    const res: PendingResolution | null = this.resolutionOf();
    if (res === null) {
      return '';
    }
    const base: string = res.status === 'sent'
      ? t($r('app.string.at_hitl_submitted')) : t($r('app.string.at_hitl_answered'));
    if (res.answer.length > 0) {
      return `${base}：${res.answer}`;
    }
    return base;
  }

  private submit(text: string): void {
    const body: string = text.trim();
    const c: AtConnection | null = this.conn;
    if (body.length === 0 || this.busy || c === null) {
      return;
    }
    // 没有可发送的房间 → 明确报错，绝不静默「已介入」（那只是本地记账）
    if (this.ev.roomId.length === 0) {
      this.toast(t($r('app.string.at_hitl_no_room')));
      return;
    }
    this.busy = true;
    void sendInterventionReply(c, this.ev.roomId, body, this.pendingIdOf())
      .then((): void => {
        this.answer = '';
        this.onChanged();
      })
      .catch((e: Error): void => {
        const msg: string = e.message.length > 0 ? e.message : t($r('app.string.at_hitl_send_failed'));
        this.toast(msg);
      })
      .then((): void => {
        this.busy = false;
      });
  }

  private doResume(): void {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy || this.ev.runId.length === 0) {
      return;
    }
    this.busy = true;
    void resumeProject(c, this.ev.runId)
      .then((): void => {
        this.toast(t($r('app.string.at_wf_resume_ok')));
        this.onChanged();
      })
      .catch((e: Error): void => {
        this.toast(`${t($r('app.string.at_wf_resume_failed'))}：${e.message}`);
      })
      .then((): void => {
        this.busy = false;
      });
  }

  @Builder
  echoRow() {
    Row({ space: 5 }) {
      SymbolGlyph($r('sys.symbol.checkmark'))
        .fontSize(12)
        .fontColor([this.isDark ? '#faad14' : '#d46b08'])
      Text(this.echoText())
        .fontSize(UiTokens.fsChip)
        .fontColor(this.isDark ? '#faad14' : '#d46b08')
        .opacity(0.75)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .margin({ top: 6 })
  }

  @Builder
  actionRow() {
    Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
      space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
      if (this.optionsOf().length > 0) {
        ForEach(this.optionsOf(), (o: PendingOption): void => {
          Button(o.label)
            .fontSize(UiTokens.fsChip)
            .height(28)
            .padding({ left: 12, right: 12 })
            // recommended = 强调实底白字（插件 primary；橙底容器内强调按钮须显式白字）
            .backgroundColor(o.recommended ? accentColor(this.isDark) : $r('app.color.card_bg'))
            .fontColor(o.recommended ? '#ffffff' : $r('app.color.text_primary_strong'))
            .enabled(!this.busy)
            .onClick((): void => {
              this.submit(o.label);
            })
        }, (o: PendingOption): string => o.id)
      } else {
        TextInput({ text: this.answer, placeholder: t($r('app.string.at_hitl_answer_ph')) })
          .fontSize(UiTokens.fsChip)
          .height(38)
          .width(220)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .enterKeyType(EnterKeyType.Done)
          .onSubmit((): void => {
            this.submit(this.answer);
          })
          .enabled(!this.busy)
        Button(t($r('app.string.at_hitl_submit')))
          .fontSize(UiTokens.fsChip)
          .height(38)
          .padding({ left: 12, right: 12 })
          .backgroundColor(accentColor(this.isDark))
          .fontColor('#ffffff')
          .enabled(!this.busy)
          .onClick((): void => {
            this.submit(this.answer);
          })
      }
      if (this.canResume()) {
        Button(t($r('app.string.at_hitl_resume_project')))
          .fontSize(UiTokens.fsChip)
          .height(28)
          .padding({ left: 12, right: 12 })
          .backgroundColor($r('app.color.card_bg'))
          .fontColor($r('app.color.text_primary_strong'))
          .enabled(!this.busy)
          .onClick((): void => {
            this.doResume();
          })
      }
      if (this.ev.roomId.length > 0) {
        Button(t($r('app.string.at_hitl_goto_room')))
          .fontSize(UiTokens.fsChip)
          .height(28)
          .padding({ left: 12, right: 12 })
          .backgroundColor($r('app.color.card_bg'))
          .fontColor($r('app.color.text_primary_strong'))
          .onClick((): void => {
            requestChatRoom(this.ev.roomId);
          })
      }
    }
    .width('100%')
    .margin({ top: 6 })
  }

  build() {
    if (this.ready && this.resolutionOf() !== null) {
      this.echoRow()
    } else {
      this.actionRow()
    }
  }
}

@Component
export struct WfInterruptsBlock {
  interrupts: WfInterrupt[] = [];
  pauseReason: string = '';
  taskDetails: TaskDetail[] = [];
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 当前任务 id（任务检查场景：命中 interrupt.id 时展示任务引用）
  taskId: string = '';
  // 事件非空时每条横幅挂 WfInterruptActions 介入区（缺省 null = 只读横幅，
  // 插件 InterruptsBlock ev 可选参数同口径）
  ev: WorkflowEvent | null = null;
  conn: AtConnection | null = null;
  // 介入成功后的宿主刷新（透传给 WfInterruptActions）
  onChanged: () => void = (): void => {};

  private bannerBg(): string {
    return this.isDark ? 'rgba(250,140,22,0.14)' : 'rgba(250,140,22,0.06)';
  }

  private bannerText(): string {
    return this.isDark ? '#faad14' : '#d46b08';
  }

  private titleOf(int: WfInterrupt): string {
    if (int.value === 'paused') {
      return t($r('app.string.at_wf_interrupt_paused'));
    }
    if (int.value === 'blocked') {
      return t($r('app.string.at_wf_interrupt_blocked'));
    }
    return int.value.length > 0 ? int.value : t($r('app.string.at_wf_interrupt_blocked'));
  }

  /** 标题行图标（Web InterruptsBlock 同口径：paused 双竖条，其余感叹号） */
  private iconOf(int: WfInterrupt): Resource {
    return int.value === 'paused' ? $r('app.media.pause') : $r('app.media.exclamation');
  }

  private detailOf(int: WfInterrupt): TaskDetail | null {
    if (int.id.length === 0) {
      return null;
    }
    for (const d of this.taskDetails) {
      if (d.taskId === int.id) {
        return d;
      }
    }
    return null;
  }

  /** 中断引用的任务行文案（无对应任务 = 空串，UI 不渲染） */
  private interruptTaskText(int: WfInterrupt): string {
    const ref: TaskDetail | null = this.detailOf(int);
    if (ref === null) {
      return '';
    }
    let line: string = `${t($r('app.string.at_wf_interrupt_task'))} ${shortIdOf(int.id)} · ${ref.status}`;
    if (ref.assignedTo.length > 0) {
      line += ` · ${ref.assignedTo}`;
    }
    return line;
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    if (this.interrupts.length > 0) {
      Column({ space: 8 }) {
        ForEach(this.interrupts, (int: WfInterrupt): void => {
          Column({ space: 4 }) {
            Row({ space: 3 }) {
              Image(this.iconOf(int))
                .width(12)
                .height(12)
                .fillColor(this.bannerText())
              Text(this.titleOf(int))
                .fontSize(UiTokens.fsCaption)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.bannerText())
                // 阻塞横幅长词/长 id 换行不撑破（排版乱修复项之一）
                .wordBreak(WordBreak.BREAK_ALL)
            }
            .alignItems(VerticalAlign.Center)
            .width('100%')
            if (this.interruptTaskText(int).length > 0) {
              Text(this.interruptTaskText(int))
                .fontSize(UiTokens.fsChip)
                .fontColor(this.bannerText())
                .opacity(0.85)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            if (int.description.length > 0) {
              Text(int.description)
                .fontSize(UiTokens.fsChip)
                .fontColor(this.bannerText())
                .opacity(0.8)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            if (int.value !== 'paused' && this.pauseReason.length > 0) {
              Text(this.pauseReason)
                .fontSize(UiTokens.fsChip)
                .fontColor(this.bannerText())
                .opacity(0.8)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            if (this.ev !== null) {
              WfInterruptActions({
                ev: this.ev as WorkflowEvent,
                conn: this.conn,
                interrupt: int,
                isDark: this.isDark,
                onChanged: (): void => {
                  this.onChanged();
                }
              })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .border({ width: 1, color: '#fa8c16', radius: 8 })
          .backgroundColor(this.bannerBg())
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
        }, (int: WfInterrupt): string => `int:${int.id}:${int.value}`)
      }
      .width('100%')
    }
  }
}

// ==================== loop 计划 ====================

@Component
export struct WfLoopBlock {
  loop: LoopInfo = new LoopInfo();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  // 任务 tag 文案（Web LoopBlock 同口径：title > task_id > 「步骤 N」1 起）
  private loopTagLabel(task: LoopTask, i: number): string {
    if (task.title.length > 0) {
      return task.title;
    }
    if (task.taskId.length > 0) {
      return task.taskId;
    }
    return tf($r('app.string.at_wf_loop_step'), i + 1);
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Column({ space: 6 }) {
      Row() {
        Image($r('app.media.refresh_cw'))
          .width(12)
          .height(12)
          .fillColor($r('app.color.text_primary_strong'))
          .margin({ right: 3 })
        Text(t($r('app.string.at_wf_loop')))
          .fontSize(UiTokens.fsCaption)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
        if (this.loop.status.length > 0) {
          Text(this.loop.status)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_primary_strong'))
            .opacity(0.7)
            .margin({ left: 8 })
        }
        Blank()
        if (this.loop.maxIterations > 0) {
          Text(`${this.loop.currentIteration}/${this.loop.maxIterations}`)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_primary_strong'))
            .opacity(0.7)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.loop.maxIterations > 0) {
        Progress({
          value: Math.min(this.loop.currentIteration, this.loop.maxIterations),
          total: this.loop.maxIterations,
          type: ProgressType.Linear
        })
          .color('#722ed1')
          .backgroundColor($r('app.color.card_bg'))
          .width('100%')
          .height(6)
      }
      if (this.loop.goal.length > 0) {
        Text(`${t($r('app.string.at_wf_loop_goal'))}${this.loop.goal}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_primary_strong'))
          .opacity(0.8)
          .width('100%')
      }
      if (this.loop.stopCondition.length > 0) {
        Text(`${t($r('app.string.at_wf_loop_stop'))}${this.loop.stopCondition}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_primary_strong'))
          .opacity(0.7)
          .width('100%')
      }
      if (this.loop.tasks.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.loop.tasks, (task: LoopTask, i: number): void => {
            Text(this.loopTagLabel(task, i))
              .fontSize(UiTokens.fsChip)
              .fontColor(wfTaskStatusColor(task.status))
              .backgroundColor(`${wfTaskStatusColor(task.status)}14`)
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .borderRadius(6)
              .margin({ right: 4, bottom: 4 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }, (task: LoopTask, i: number): string =>
            task.taskId.length > 0 ? `loop:${task.taskId}` : `loopidx:${i}`)
        }
        .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .backgroundColor($r('app.color.card_bg'))
    .border({ width: 1, color: $r('app.color.line'), radius: 8 })
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
  }
}

// ==================== 节点/任务标签与产物工具 ====================

// 产物行（spec / 结果产物 / 交付物）：label + 工作区相对路径
export class ArtifactLineSpec {
  label: string = '';
  path: string = '';
}

// 状态标签（Web STATUS_LABEL 同口径：仅 cancelled/canceled 本地化，其余回退原状态值，空 = ?）
export function wfStatusLabel(status: string): string {
  if (status === 'cancelled' || status === 'canceled') {
    return t($r('app.string.at_wf_status_cancelled'));
  }
  return status.length > 0 ? status : '?';
}

// MXID → 显示短名（命名约定：@x:host → x；只认 @ 开头且含 : 的串，普通任务名不误伤）
export function mxidShort(s: string): string {
  const v: string = s.trim();
  if (!v.startsWith('@')) {
    return v;
  }
  const at: number = v.indexOf(':', 1);
  return at > 0 ? v.slice(1, at) : v.slice(1);
}

// 节点显示名（Web nodeLabel 同口径：task > subagent > name > id > 「节点」——恒非空）
export function wfNodeLabel(n: WfNode): string {
  if (n.task.trim().length > 0) {
    return n.task.trim();
  }
  if (n.subagent.trim().length > 0) {
    return n.subagent.trim();
  }
  if (n.name.trim().length > 0) {
    return n.name.trim();
  }
  if (n.id.trim().length > 0) {
    return n.id.trim();
  }
  return t($r('app.string.at_wf_node'));
}

// 任务产物行（spec / 结果产物 / 交付物，保序 = Web ArtifactLines lines 同语义；
// 拓扑详情任务行卡与任务检查半模态共用）
export function wfArtifactLines(d: TaskDetail): ArtifactLineSpec[] {
  const out: ArtifactLineSpec[] = [];
  if (d.specPath.length > 0) {
    const spec: ArtifactLineSpec = new ArtifactLineSpec();
    spec.label = t($r('app.string.at_wf_art_spec'));
    spec.path = d.specPath;
    out.push(spec);
  }
  if (d.resultPath.length > 0) {
    const res: ArtifactLineSpec = new ArtifactLineSpec();
    res.label = t($r('app.string.at_wf_art_result'));
    res.path = d.resultPath;
    out.push(res);
  }
  for (const p of d.deliverables) {
    const dl: ArtifactLineSpec = new ArtifactLineSpec();
    dl.label = t($r('app.string.at_wf_art_deliverable'));
    dl.path = p;
    out.push(dl);
  }
  return out;
}

// 路径末段（Web ArtifactLines name 同口径；空 = 整路径）
export function wfBaseName(path: string): string {
  const segs: string[] = path.split('/').filter((s: string): boolean => s.length > 0);
  return segs.length > 0 ? segs[segs.length - 1] : path;
}
