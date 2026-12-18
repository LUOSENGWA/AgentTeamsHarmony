/*
 * RuntimeHandoffCard.ets —— Worker 详情 · 运行时切换卡（Web RuntimeHandoffCard.tsx 移植）。
 *
 * 协议 = services/AtRuntimeHandoff（ETag CAS + phase 2s 轮询；**禁止裸 PUT
 * spec.runtime**——1.2.8 起切换唯一正规入口是该协议）。
 *
 * 门控与降级（「数据在才渲染」纪律）：
 * - L1-only（与唤醒/休眠/重启同门控）：非 L1 → 整卡不渲染；
 * - GET 404/405（老控制器无路由）→ unsupported 整卡隐藏，不报错；
 * - 其它读失败 → 卡内错误行 + 重读按钮（诚实显形，不吞错）；
 * - 写路径按服务端鉴权结果诚实透出（403 = 无权限原文），不做本地假判。
 *
 * 交互：
 * - 无在途 handoff：当前运行时 + 目标下拉（7 值，当前值禁选）+ 「开始切换」
 *   （破坏性操作确认：停当前实例、中断进行中的任务）；
 * - 在途：phase 状态标签（语义色）+ source → target + 请求 id +
 *   source_loss_reason / target_failure 红字告警；2s 轮询至 completed；
 * - completed：成功 toast + 写后强读（onChanged → 页面级静默重取）；
 * - POST 409（切换在途 / ETag 冲突 / 目标不支持 workspace prompt）→ 后端文本
 *   原样透出 + 重读刷新（在途展示接管）。
 */

import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { AtConnection } from '../../services/ConnectionStore';
import {
  RuntimeHandoffSnapshot,
  RuntimeHandoffOp,
  fetchRuntimeHandoff,
  startRuntimeHandoff,
  isHandoffInProgress,
  isHandoffGoneErr,
  newHandoffRequestId,
  RUNTIME_HANDOFF_OPTIONS,
  handoffPhaseLabel,
  handoffPhaseColor,
  runtimeDisplayLabel
} from '../../services/AtRuntimeHandoff';
import { showToast } from '../PromptUtil';
import { chipTag } from './TeamHelpers';

@Component
export struct RuntimeHandoffCard {
  // 选中 Worker（切换触发 @Watch 复位 + 重读）
  @Prop @Watch('onWorkerChange') workerName: string = '';
  // 当前运行时回退值（worker CR runtime；正源 = snapshot.active_start.runtime）
  @Prop runtime: string = '';
  // L1 账号（controller token）→ 写路径门控
  @Prop l1: boolean = false;
  @Prop isDark: boolean = false;
  conn: AtConnection | null = null;
  // 写路径成功后的页面级静默重取（写后强读）
  onChanged: () => void = (): void => {};

  @State snap: RuntimeHandoffSnapshot | null = null;
  // GET 404/405 = 老控制器无路由 → 整卡隐藏（能力探测，不报错）
  @State unsupported: boolean = false;
  @State loading: boolean = true;
  @State readError: string = '';
  @State writeError: string = '';
  @State target: string = '';
  @State posting: boolean = false;

  // request_id = 幂等重试键（同会话复用同一 id；服务端同 id+source+target
  // = 原操作回读，不另起）
  private requestId: string = '';
  // 已完成提示去重（同 op id 不重复 toast；轮询重读会反复读到 completed）
  private lastCompletedId: string = '';
  // 代际计数：worker 切换/卸载时 +1，旧在途响应的迟到结果作废
  private loadGen: number = 0;
  private timerId: number = -1;

  aboutToAppear(): void {
    if (this.l1 && this.workerName.length > 0) {
      this.loadGen++;
      void this.read();
    }
  }

  aboutToDisappear(): void {
    this.stopPolling();
    this.loadGen++;
  }

  private onWorkerChange(): void {
    this.loadGen++;
    this.stopPolling();
    this.snap = null;
    this.unsupported = false;
    this.readError = '';
    this.writeError = '';
    this.target = '';
    this.posting = false;
    this.loading = true;
    this.requestId = '';
    this.lastCompletedId = '';
    if (this.l1 && this.workerName.length > 0) {
      void this.read();
    }
  }

  // ---------- 读 + 轮询 ----------

  // 单次读（错误语义见 AtRuntimeHandoff）；completed 检测在 noteCompletion 收口
  private async read(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const name: string = this.workerName;
    if (c === null || name.length === 0 || this.unsupported) {
      return;
    }
    const gen: number = this.loadGen;
    try {
      const s: RuntimeHandoffSnapshot = await fetchRuntimeHandoff(c, name);
      if (gen !== this.loadGen) {
        return;
      }
      this.snap = s;
      this.readError = '';
      this.loading = false;
      this.noteCompletion(s.handoff);
      this.armPolling(isHandoffInProgress(s.handoff));
    } catch (e) {
      if (gen !== this.loadGen) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      if (isHandoffGoneErr(err)) {
        this.unsupported = true;
        this.loading = false;
        return;
      }
      this.loading = false;
      this.readError = err.message.length > 0
        ? err.message : t($r('app.string.at_runtime_handoff_read_fail'));
    }
  }

  // 手动重读（读失败后）：read() 成功且仍在途 → armPolling 自动重入环
  private async reread(): Promise<void> {
    this.readError = '';
    await this.read();
  }

  // 在途 → 2s 后再读（Web RuntimeHandoffCard 同节奏）；终态 → 停环
  private armPolling(inProgress: boolean): void {
    this.stopPolling();
    if (!inProgress) {
      return;
    }
    this.timerId = setTimeout((): void => {
      this.timerId = -1;
      void this.read();
    }, 2000);
  }

  private stopPolling(): void {
    if (this.timerId >= 0) {
      clearTimeout(this.timerId);
      this.timerId = -1;
    }
  }

  // 完成检测收口（成功提示一次）：toast + 写后强读（Worker 运行态变更 →
  // 页面级静默重取，对齐 Web invalidateTags + onRefreshAdmin(true, true)）
  private noteCompletion(op: RuntimeHandoffOp | null): void {
    if (op === null || op.phase !== 'completed' || op.id === this.lastCompletedId) {
      return;
    }
    this.lastCompletedId = op.id;
    this.toast(tf($r('app.string.at_runtime_handoff_done'),
      this.workerName, runtimeDisplayLabel(op.targetRuntime)));
    this.onChanged();
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  // ---------- 写路径 ----------

  // 破坏性确认（与 TeamWorkerDetail.confirmRestart 同形）：停旧实例会中断
  // 在途任务，必须二次确认
  private confirmSwitch(target: string): void {
    this.getUIContext().showAlertDialog({
      title: t($r('app.string.at_runtime_handoff_confirm_title')),
      message: t($r('app.string.at_runtime_handoff_confirm_msg')),
      autoCancel: true,
      buttons: [
        {
          value: t($r('app.string.common_cancel')),
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {}
        },
        {
          value: t($r('app.string.at_runtime_handoff_start')),
          fontColor: $r('app.color.status_error'),
          action: (): void => { void this.doStart(target); }
        }
      ]
    });
  }

  private async doStart(target: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    const s: RuntimeHandoffSnapshot | null = this.snap;
    if (c === null || s === null || this.posting || this.target.length === 0) {
      return;
    }
    if (this.requestId.length === 0) {
      this.requestId = newHandoffRequestId();
    }
    this.posting = true;
    this.writeError = '';
    const gen: number = this.loadGen;
    const id: string = this.requestId;
    try {
      const next: RuntimeHandoffSnapshot =
        await startRuntimeHandoff(c, this.workerName, target, s.etag, id);
      if (gen !== this.loadGen) {
        return;
      }
      this.snap = next;
      this.noteCompletion(next.handoff);
      this.armPolling(isHandoffInProgress(next.handoff));
    } catch (e) {
      if (gen !== this.loadGen) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      if (err.message.indexOf('HTTP 409') >= 0) {
        // 切换在途 / ETag 冲突 / 目标不支持 workspace prompt → 重读取最新态
        // （在途展示接管），错误文本仍透出
        void this.read();
      }
      this.writeError = err.message.length > 0
        ? err.message : t($r('app.string.at_runtime_handoff_write_fail'));
    } finally {
      if (gen === this.loadGen) {
        this.posting = false;
      }
    }
  }

  // ---------- 展示辅助 ----------

  // 当前运行时正源：snapshot.active_start →（completed 回看）→ worker CR 回退
  private currentRuntime(): string {
    const s: RuntimeHandoffSnapshot | null = this.snap;
    if (s !== null && s.activeStart !== null && s.activeStart.runtime.length > 0) {
      return s.activeStart.runtime;
    }
    const op: RuntimeHandoffOp | null = s !== null ? s.handoff : null;
    if (op !== null && op.phase === 'completed' && op.targetRuntime.length > 0) {
      return op.targetRuntime;
    }
    return this.runtime;
  }

  private hasInProgress(): boolean {
    const s: RuntimeHandoffSnapshot | null = this.snap;
    return isHandoffInProgress(s !== null ? s.handoff : null);
  }

  private hasCompleted(): boolean {
    const s: RuntimeHandoffSnapshot | null = this.snap;
    const op: RuntimeHandoffOp | null = s !== null ? s.handoff : null;
    return op !== null && op.phase === 'completed';
  }

  // 展示用 op（无 handoff 记录 → 空哨兵实例；哨兵 phase = '' 使
  // hasInProgress/hasCompleted 分支判定为假，调用方先判 has* 再传参）
  private displayOp(): RuntimeHandoffOp {
    const s: RuntimeHandoffSnapshot | null = this.snap;
    if (s !== null && s.handoff !== null) {
      return s.handoff;
    }
    return new RuntimeHandoffOp();
  }

  private targetFailureText(): string {
    const s: RuntimeHandoffSnapshot | null = this.snap;
    return s !== null ? s.targetFailure : '';
  }

  private targetIndex(): number {
    const t: string = this.target;
    if (t.length === 0) {
      return 0;
    }
    for (let i = 0; i < RUNTIME_HANDOFF_OPTIONS.length; i++) {
      if (RUNTIME_HANDOFF_OPTIONS[i].value === t) {
        return i;
      }
    }
    return 0;
  }

  private runtimeOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    for (const opt of RUNTIME_HANDOFF_OPTIONS) {
      out.push({ value: opt.label });
    }
    return out;
  }

  private onTargetPick(index: number): void {
    if (index < 0 || index >= RUNTIME_HANDOFF_OPTIONS.length) {
      return;
    }
    const v: string = RUNTIME_HANDOFF_OPTIONS[index].value;
    // 当前运行时禁选（SelectOption 无 disabled 字段，选中后在此拦截）
    if (v !== this.currentRuntime()) {
      this.target = v;
    }
  }

  // ---------- build ----------

  build() {
    Column() {
      if (this.l1 && !this.unsupported) {
        this.cardBody()
      }
    }
  }

  @Builder
  cardBody() {
    Column() {
      Text(t($r('app.string.at_runtime_handoff_title')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
      if (this.loading && this.snap === null) {
        Text(t($r('app.string.at_runtime_handoff_loading')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 8 })
      } else if (this.readError.length > 0) {
        this.readErrorBody()
      } else {
        this.stateBody()
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: UiTokens.cardVGap })
  }

  @Builder
  readErrorBody() {
    Text(this.readError)
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.status_error'))
      .width('100%')
      .margin({ top: 8 })
      .wordBreak(WordBreak.BREAK_ALL)
    Row() {
      Text(t($r('app.string.at_runtime_handoff_reread')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
    }
    .height(36)
    .padding({ left: 12, right: 12 })
    .borderRadius(18)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: 18 })
    .margin({ top: 8 })
    .alignItems(VerticalAlign.Center)
    .justifyContent(FlexAlign.Center)
    .onClick((): void => {
      void this.reread();
    })
  }

  @Builder
  stateBody() {
    Row() {
      Text(t($r('app.string.at_runtime_handoff_current')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ right: 6 })
      chipTag(runtimeDisplayLabel(this.currentRuntime()), $r('app.color.card_bg'),
        $r('app.color.text_secondary'))
    }
    .width('100%')
    .margin({ top: 8 })
    .alignItems(VerticalAlign.Center)

    if (this.hasInProgress()) {
      this.inProgressBody(this.displayOp())
    } else if (this.hasCompleted()) {
      this.completedBody(this.displayOp())
    } else {
      this.idleBody()
    }

    if (this.writeError.length > 0) {
      Text(this.writeError)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.status_error'))
        .width('100%')
        .margin({ top: 8 })
        .wordBreak(WordBreak.BREAK_ALL)
    }
  }

  @Builder
  inProgressBody(op: RuntimeHandoffOp) {
    Row() {
      chipTag(handoffPhaseLabel(op.phase), $r('app.color.card_bg'),
        handoffPhaseColor(op.phase))
      Text(`${runtimeDisplayLabel(op.source.runtime)} → ${runtimeDisplayLabel(op.targetRuntime)}`)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 6 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .margin({ top: 8 })
    .alignItems(VerticalAlign.Center)
    Text(`${t($r('app.string.at_runtime_handoff_request'))}：${op.id}`)
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .margin({ top: 6 })
      .wordBreak(WordBreak.BREAK_ALL)
    if (op.sourceLossReason.length > 0) {
      Text(op.sourceLossReason)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.status_error'))
        .width('100%')
        .margin({ top: 6 })
        .wordBreak(WordBreak.BREAK_ALL)
    }
    if (this.targetFailureText().length > 0) {
      Column() {
        Text(t($r('app.string.at_runtime_handoff_target_failure')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
        Text(this.targetFailureText())
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .margin({ top: 2 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .margin({ top: 6 })
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(8)
      .backgroundColor($r('app.color.error_soft_bg'))
      .border({ width: 1, color: $r('app.color.error_soft_border') })
    }
  }

  @Builder
  completedBody(op: RuntimeHandoffOp) {
    Text(`${runtimeDisplayLabel(op.source.runtime)} → ${runtimeDisplayLabel(op.targetRuntime)}` +
      ` · ${t($r('app.string.at_runtime_handoff_phase_completed'))}`)
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.status_success'))
      .width('100%')
      .margin({ top: 8 })
      .wordBreak(WordBreak.BREAK_ALL)
  }

  @Builder
  idleBody() {
    Row() {
      Select(this.runtimeOptions())
        .value(this.target.length > 0
          ? runtimeDisplayLabel(this.target)
          : t($r('app.string.at_runtime_handoff_select_target')))
        .selected(this.targetIndex())
        .layoutWeight(1)
        .font({ size: UiTokens.fsBody })
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(10)
        .enabled(!this.posting)
        .onSelect((index: number): void => {
          this.onTargetPick(index);
        })
      Row() {
        Text(t($r('app.string.at_runtime_handoff_start')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.card_surface'))
      }
      .height(36)
      .padding({ left: 12, right: 12 })
      .borderRadius(18)
      .backgroundColor(accentColor(this.isDark))
      .margin({ left: 8 })
      .alignItems(VerticalAlign.Center)
      .justifyContent(FlexAlign.Center)
      .enabled(this.target.length > 0 && !this.posting &&
        this.target !== this.currentRuntime())
      .opacity(this.target.length > 0 && !this.posting ? 1 : 0.5)
      .onClick((): void => {
        this.confirmSwitch(this.target);
      })
    }
    .width('100%')
    .margin({ top: 8 })
    .alignItems(VerticalAlign.Center)
  }
}
