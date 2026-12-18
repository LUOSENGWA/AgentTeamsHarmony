/*
 * 工作台工作流域 UI 构件 · 任务检查分片（WorkflowPanels 按视图拆分）。
 * 兄弟文件：WfPanelsCommon.ets（共享工具 + 状态胶囊/步骤/中断/loop）
 *          WfPanelsTimeline.ets（项目时间线 + 任务事件流）
 *          WfPanelsCard.ets（卡片 + 干预 + 看板卡 + 重规划）
 *          WfPanelsTopo.ets（拓扑详情三区）
 *
 * 本文件：
 *   - WfTaskDetailSheet 任务检查半模态（明细 + 状态转换审计 + 内联取消表单，禁嵌套半模态）
 *     其中「恢复状态」段 = task meta execution 块只读显形（#1651 恢复围栏；
 *     打开详情懒加载一次、无手动续跑动作、老控制器 404/405 整段不显）
 *   - WfTaskCancelDialog 取消任务中心弹窗（看板卡 × 入口；Web TaskCancelModal 同口径）
 * 异步数据一律组件内自取（conn 为普通入参）。
 */

import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { t, tf } from '../services/I18n';
import { AtConnection } from '../services/ConnectionStore';
import { fetchBinary } from '../services/AtChat';
import {
  saveBytesToCache,
  openCachedFilePreview,
  canSystemPreview,
  saveCachedFileWithPicker,
  storageFailText
} from '../services/MediaActions';
import { UiTokens } from '../theme/UiTokens';
import {
  WorkflowEvent,
  WfNode,
  TaskDetail,
  TaskTransition,
  TaskExecutionMeta,
  TaskExecutionCheckpoint,
  AtWfError,
  isTerminalNodeStatus,
  artifactApiPath,
  cancelTask,
  fetchTaskExecution
} from '../services/AtWorkflow';
import { showToast } from './PromptUtil';
import { accentColor } from '../theme/Accent';
import {
  WfStatusChip,
  ArtifactLineSpec,
  wfArtifactLines,
  wfBaseName,
  wfNodeLabel
} from './WfPanelsCommon';
import { DialogFrame } from './DialogFrame';

// ==================== 任务检查（半模态内容） ====================

@Component
export struct WfTaskDetailSheet {
  conn: AtConnection | null = null;
  ev: WorkflowEvent = new WorkflowEvent();
  taskId: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  onClose: () => void = (): void => {};
  // 取消成功后回调（父级重取数据）
  onChange: () => void = (): void => {};
  // 「进入任务群」回调：roomId 非空才渲染入口（data.TaskDetail.roomId 缺省 '' = 该代际/
  // 该记录不提供任务房间号 → 整条不渲染，不显示禁用态、不伪造房间）；本组件只管
  // 先 onClose() 关窗口级半模态、再回调宿主跳 chatroom（顺序不可反：对话框是浮层，
  // 后压的房间页会被残留在上面的对话框盖住）。
  onOpenRoom: (roomId: string) => void = (_roomId: string): void => {};
  @State showCancel: boolean = false;
  @State reason: string = '';
  @State busy: boolean = false;
  @State errText: string = '';
  // 在途产物行（单飞；'' = 空闲）
  @State busyPath: string = '';
  // #1651 恢复围栏：任务 meta execution 块只读段。null = 无数据 / 端点不支持 → 整段隐藏；
  // recoveryErr 非空 = 401/403 鉴权错误（诚实文案带 HTTP 状态）。
  @State recovery: TaskExecutionMeta | null = null;
  @State recoveryErr: string = '';

  aboutToAppear(): void {
    // 打开任务详情时懒加载一次（组件随宿主 openCustomDialog 的 builder 创建，每开一次新建）
    void this.loadRecovery();
  }

  private detail(): TaskDetail | null {
    for (const d of this.ev.taskDetails) {
      if (d.taskId === this.taskId) {
        return d;
      }
    }
    return null;
  }

  /** 任务房间号（tasks_detail.room_id，wfParse.taskDetailOf 已做 roomID 回退；'' = 不提供） */
  private roomIdOf(): string {
    const d: TaskDetail | null = this.detail();
    return d !== null ? d.roomId.trim() : '';
  }

  private nodeOf(): WfNode | null {
    for (const n of this.ev.nodes) {
      if (n.task === this.taskId || n.id === this.taskId) {
        return n;
      }
    }
    return null;
  }

  // 状态（Web TaskInspectionDrawer 同口径：节点状态优先、明细状态兜底）
  private statusOf(): string {
    const n: WfNode | null = this.nodeOf();
    if (n !== null && n.status.length > 0) {
      return n.status;
    }
    const d: TaskDetail | null = this.detail();
    return d !== null ? d.status : '';
  }

  /** 可取消（Web 同口径：排除四终态——failed 可取消做幂等收敛，服务端 409 兜底） */
  private canCancel(): boolean {
    const s: string = this.statusOf();
    return this.taskId.length > 0 && s.length > 0 && !isTerminalNodeStatus(s);
  }

  /** 负责人短名（Web 同口径：节点 subagent 优先、明细 assigned_to 兜底；
   * 取 ":" 前段保留 @，即 worker 短名 @name，非全 MXID） */
  private assigneeText(): string {
    const n: WfNode | null = this.nodeOf();
    let s: string = n !== null ? n.subagent.trim() : '';
    if (s.length === 0) {
      const d: TaskDetail | null = this.detail();
      s = d !== null ? d.assignedTo.trim() : '';
    }
    const idx: number = s.indexOf(':');
    return idx > 0 ? s.substring(0, idx) : s;
  }

  private async fetchArtifact(path: string): Promise<Uint8Array> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      throw new Error('no connection');
    }
    return await fetchBinary(c, artifactApiPath(this.ev.runId, this.taskId, path));
  }

  /** 查看：鉴权下载 → 缓存落盘 → Preview Kit 系统预览（不支持的后缀 toast 退路） */
  private async onArtifactView(path: string): Promise<void> {
    if (this.busyPath !== '' || this.ev.runId.length === 0) {
      return;
    }
    this.busyPath = path;
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const bytes: Uint8Array = await this.fetchArtifact(path);
      const name: string = wfBaseName(path);
      const saved: string = saveBytesToCache(ctx, bytes, name);
      if (canSystemPreview(name)) {
        await openCachedFilePreview(ctx, saved, name);
      } else {
        this.toast(t($r('app.string.at_chat_no_preview')));
      }
    } catch (e) {
      this.toast(storageFailText(e as Error, t($r('app.string.at_art_download_failed'))));
    }
    this.busyPath = '';
  }

  /** 下载：鉴权下载 → 缓存落盘 → 系统保存对话框（用户取消不提示） */
  private async onArtifactDownload(path: string): Promise<void> {
    if (this.busyPath !== '' || this.ev.runId.length === 0) {
      return;
    }
    this.busyPath = path;
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const bytes: Uint8Array = await this.fetchArtifact(path);
      const name: string = wfBaseName(path);
      const saved: string = saveBytesToCache(ctx, bytes, name);
      await saveCachedFileWithPicker(ctx, saved, name);
    } catch (e) {
      this.toast(storageFailText(e as Error, t($r('app.string.at_art_download_failed'))));
    }
    this.busyPath = '';
  }

  /** 标题（Web Drawer title 同口径：节点名优先，无节点回退任务 id） */
  private titleText(): string {
    const n: WfNode | null = this.nodeOf();
    return n !== null ? wfNodeLabel(n) : this.taskId;
  }

  /** 状态转换行尾注（Web 同口径：action + （actor 短名，保留 @，非全 MXID）） */
  private historyTail(h: TaskTransition): string {
    let tail: string = h.action;
    if (h.actor.length > 0) {
      const idx: number = h.actor.indexOf(':');
      const short: string = idx > 0 ? h.actor.substring(0, idx) : h.actor;
      tail = tail.length > 0 ? `${tail}（${short}）` : `（${short}）`;
    }
    return tail;
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  /**
   * #1651 恢复围栏：只读取数 GET /tasks/{taskId}/meta（team 消歧），解析 execution 块。
   * 语义（契约见 wfFetch.fetchTaskExecution 注释）：
   * - null = 无 execution 块 / 404·405（老控制器无端点、TaskMeta 未落盘）→ 整段隐藏，不报错；
   * - 401/403 → 诚实文案带 HTTP 状态（不猜原因）；
   * - 网络/5xx/409 → 整段隐藏（按既定口径「隐藏」）：本段按协议是只读面，不引入
   *   任何可被误读为「手动恢复/重试」的交互控件；每次打开详情都会重新懒加载，
   *   关闭重开即重试，且瞬时失败不打扰详情其它内容（详情宁缺不假）。
   * 本面板只读：不提供任何手动 resume/恢复/重试执行动作（恢复由平台 worker 认领驱动）。
   */
  private async loadRecovery(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const tid: string = this.taskId.trim();
    if (c === null || tid.length === 0) {
      return;
    }
    this.recoveryErr = '';
    try {
      const ex: TaskExecutionMeta | null = await fetchTaskExecution(c, tid, this.ev.teamId);
      this.recovery = ex;
    } catch (e) {
      const he: AtWfError | null = e instanceof AtWfError ? e as AtWfError : null;
      this.recovery = null;
      if (he !== null && (he.status === 404 || he.status === 405)) {
        // 防御兜底：服务层已把 404/405 归一为 null；若代理层仍透出 → 同样整段隐藏
        this.recoveryErr = '';
      } else if (he !== null && (he.status === 401 || he.status === 403)) {
        // 诚实文案：带真实 HTTP 状态，不臆造「无权限的原因」
        this.recoveryErr = tf($r('app.string.at_wf_task_recovery_fail'), `HTTP ${he.status}`);
      } else {
        // 网络/5xx/409：整段隐藏（见方法头注释的理由），不写任何假结论
        this.recoveryErr = '';
      }
    }
  }

  /** execution.state 配色（契约枚举 active | needs_verification | released | cancelled；
   * 未知值中性色，不臆造语义） */
  private recoveryStateText(): string {
    const ex: TaskExecutionMeta | null = this.recovery;
    return ex !== null ? ex.state : '';
  }

  private recoveryColor(): string {
    const ex: TaskExecutionMeta | null = this.recovery;
    const s: string = ex !== null ? ex.state : '';
    if (s === 'active') {
      return '#1677ff';
    }
    if (s === 'needs_verification') {
      return '#fa8c16';
    }
    if (s === 'released') {
      return '#52c41a';
    }
    if (s === 'cancelled') {
      return '#ff4d4f';
    }
    return '#999999';
  }

  /** execution 块的只读文本行（字段名 = handler 直出的 task meta 契约名，不翻译不臆造；
   * 契约源 internal/server/task_recovery.go:34 taskExecution / :67 taskCheckpoint） */
  private recoveryMetaText(): string {
    const ex: TaskExecutionMeta | null = this.recovery;
    if (ex === null) {
      return '';
    }
    const lines: string[] = [];
    lines.push(`runtime=${ex.runtime} · generation=${ex.generation}`);
    lines.push(`instance_id=${ex.instanceId}`);
    lines.push(`process_id=${ex.processId}`);
    if (ex.handoffId.length > 0) {
      lines.push(`handoff_id=${ex.handoffId}`);
    }
    const cp: TaskExecutionCheckpoint | null = ex.checkpoint;
    if (cp !== null) {
      lines.push(`checkpoint=v${cp.version} · completed_steps=${cp.completedSteps.length}`
        + ` · remaining_steps=${cp.remainingSteps.length} · artifacts=${cp.artifacts.length}`);
      if (cp.operation !== null) {
        const opId: string = cp.operation.id.length > 0 ? ` · id=${cp.operation.id}` : '';
        lines.push(`operation=${cp.operation.state}${opId}`);
      }
      if (cp.delivery.length > 0) {
        lines.push(`delivery=${cp.delivery}`);
      }
      if (cp.result !== null) {
        lines.push(`result=${cp.result.key}`);
      }
      if (cp.savedAt.length > 0) {
        lines.push(`saved_at=${cp.savedAt}`);
      }
    }
    return lines.join('\n');
  }

  private async doCancel(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy) {
      return;
    }
    const reason: string = this.reason.trim();
    if (reason.length === 0) {
      this.errText = t($r('app.string.at_wf_task_cancel_reason_required'));
      return;
    }
    if (reason.length > 200) {
      this.errText = t($r('app.string.at_wf_task_cancel_reason_long'));
      return;
    }
    this.busy = true;
    this.errText = '';
    try {
      await cancelTask(c, this.taskId, reason);
      this.toast(t($r('app.string.at_wf_task_cancel_ok')));
      this.showCancel = false;
      this.reason = '';
      this.onChange();
    } catch (e) {
      const msg: string = e instanceof Error ? (e as Error).message : String(e);
      this.errText = `${t($r('app.string.at_wf_task_cancel_failed'))}${msg.length > 0 ? `：${msg}` : ''}`;
    }
    this.busy = false;
  }

  @Builder
  sectionTitle(label: string) {
    Text(label)
      .fontSize(UiTokens.fsCaption)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_primary_strong'))
      .width('100%')
      .margin({ top: 10, bottom: 2 })
  }

  @Builder
  monoLine(text: string) {
    Text(text)
      .fontSize(UiTokens.fsChip)
      .fontFamily('monospace')
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .copyOption(CopyOptions.LocalDevice)
      .maxLines(2)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  // 缺省字段说明行：上游 1.2.8+ 新代际 task 只携带状态协议，spec/产物/历史等字段
  // 缺省——缺省 ≠ 空，显式说明「该代际不提供」而非静默。
  @Builder
  notProvidedNote() {
    Text(t($r('app.string.at_wf_task_field_not_provided')))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .margin({ top: 2 })
  }

  // 「进入任务群」入口：「一个主 Task 对应一个任务房间」。roomId 为空时调用点不渲染
  // 本条（不显示禁用态、不伪造房间）；点击先关半模态再交给宿主跳 chatroom。
  @Builder
  roomEntry() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Text(t($r('app.string.at_wf_task_open_room')))
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Medium)
        .fontColor('#ffffff')
    }
    .width('100%')
    .height(38)
    .borderRadius(8)
    .backgroundColor(accentColor(this.isDark))
    .margin({ top: 10 })
    .onClick((): void => {
      const rid: string = this.roomIdOf();
      if (rid.length === 0) {
        return;
      }
      this.onClose();
      this.onOpenRoom(rid);
    })
  }

  // #1651 恢复围栏：只读「恢复状态」段（task meta execution 块）。
  // 渲染门槛：有 execution 块才显形；无块 / 老控制器 404·405 → 整段不出现（不造假状态；
  // 旧控制器下详情其它部分与改造前逐字节一致）。403/网络错误才出现轻量错误行。
  // 禁止按钮：恢复由平台 worker 认领驱动，本面板无手动 resume/恢复/重试执行动作。
  @Builder
  recoverySection() {
    if (this.recovery !== null) {
      this.sectionTitle(t($r('app.string.at_wf_task_recovery')));
      Text(this.recoveryStateText())
        .fontSize(10)
        .fontFamily('monospace')
        .fontColor(this.recoveryColor())
        .backgroundColor(`${this.recoveryColor()}1A`)
        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        .borderRadius(4)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(this.recoveryMetaText())
        .fontSize(UiTokens.fsChip)
        .fontFamily('monospace')
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .maxLines(12)
        .wordBreak(WordBreak.BREAK_ALL)
        .copyOption(CopyOptions.LocalDevice)
        .margin({ top: 3 })
      Text(t($r('app.string.at_wf_task_recovery_note')))
        .fontSize(10)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: 2 })
    } else if (this.recoveryErr.length > 0) {
      this.sectionTitle(t($r('app.string.at_wf_task_recovery')));
      Text(this.recoveryErr)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
  }

  // 产物行卡（与 WfTopoSections.artifactCard 同一形态：路径完整换行 + 查看/下载独立一行）
  @Builder
  artifactRow(line: ArtifactLineSpec) {
    Column({ space: 0 }) {
      Row({ space: 8 }) {
        Text(line.label)
          .fontSize(UiTokens.fsChip)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_secondary'))
          .flexShrink(0)
        Text(line.path)
          .fontSize(UiTokens.fsChip)
          .fontFamily('monospace')
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .wordBreak(WordBreak.BREAK_ALL)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      Row({ space: 8 }) {
        Button(t($r('app.string.common_view')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_primary_strong'))
          .height(24)
          .padding({ left: 10, right: 10 })
          .borderRadius(6)
          .backgroundColor($r('app.color.card_glass'))
          .enabled(this.busyPath === '')
          .onClick((): void => {
            void this.onArtifactView(line.path);
          })
        Button(t($r('app.string.common_download')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_primary_strong'))
          .height(24)
          .padding({ left: 10, right: 10 })
          .borderRadius(6)
          .backgroundColor($r('app.color.card_glass'))
          .enabled(this.busyPath === '')
          .onClick((): void => {
            void this.onArtifactDownload(line.path);
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .margin({ top: 5 })
    }
    .width('100%')
    .padding({ left: 8, right: 8, top: 6, bottom: 6 })
    .backgroundColor($r('app.color.card_glass'))
    .border({ width: 1, color: $r('app.color.line'), radius: 6 })
    .margin({ top: 4, bottom: 4 })
  }

  // 明细各节（summary / result / 取消原因 / 文件 / 依赖 / 状态转换；入参判空兜底）
  @Builder
  detailSections(d: TaskDetail | null, n: WfNode | null) {
    if (d !== null) {
      if (d.summary.length > 0) {
        this.sectionTitle(t($r('app.string.at_wf_task_summary')));
        Text(d.summary)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (d.resultStatus.length > 0) {
        this.sectionTitle(t($r('app.string.at_wf_task_result')));
        Text(d.resultStatus)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (d.cancelReason.length > 0) {
        this.sectionTitle(t($r('app.string.at_wf_task_cancel_reason')));
        Text(d.cancelReason)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      // 文件区：有产物行 = 现状；无行且任一文件键缺省（新代际）= 「该代际不提供」；
      // 三键都在但值为空（旧代际）→ 与改造前一致：不渲染本节
      if (wfArtifactLines(d).length > 0) {
        this.sectionTitle(t($r('app.string.at_wf_task_files')));
        ForEach(wfArtifactLines(d), (line: ArtifactLineSpec): void => {
          this.artifactRow(line);
        }, (line: ArtifactLineSpec, i: number): string => `art:${this.taskId}:${i}:${line.path}`)
      } else if (!d.hasSpecPath || !d.hasDeliverables || !d.hasResultPath) {
        this.sectionTitle(t($r('app.string.at_wf_task_files')));
        this.notProvidedNote();
      }
      if (n !== null && n.dependsOn.length > 0) {
        this.sectionTitle(t($r('app.string.at_wf_task_deps')));
        // Web 同口径：完整依赖 id 逐条（geekblue Tag mono，与看板卡依赖 Tag 同色值）
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(n.dependsOn.filter((d: string): boolean => d.length > 0), (dep: string): void => {
            Text(dep)
              .fontSize(10.5)
              .fontFamily('monospace')
              .fontColor('#2f54eb')
              .border({ width: 1, color: '#2f54eb', radius: 4 })
              .padding({ left: 5, right: 5, top: 2, bottom: 2 })
              .margin({ right: 6, bottom: 6 })
              .wordBreak(WordBreak.BREAK_ALL)
          }, (dep: string): string => `dep:${dep}`)
        }
        .width('100%')
      }
      // 状态转换区：有记录 = 现状；history 键缺省（新代际）= 「该代际不提供」；
      // 键存在但空数组（旧代际）→ 与改造前一致：不渲染本节
      if (d.history.length > 0) {
        this.sectionTitle(tf($r('app.string.at_wf_task_transitions'), d.history.length));
        // Web 同口径：新→旧（反转展示）；from 空显 ∅；尾注 action（actor 短名）；下行为原始 ts · note
        ForEach(d.history.slice().reverse(), (h: TaskTransition): void => {
          Column({ space: 2 }) {
            Text() {
              Span(`${h.from.length > 0 ? h.from : '∅'} → ${h.to}`)
                .fontWeight(FontWeight.Medium)
              if (this.historyTail(h).length > 0) {
                Span(` ${this.historyTail(h)}`)
                  .fontColor($r('app.color.text_secondary'))
              }
            }
            .fontSize(UiTokens.fsChip)
            .fontFamily('monospace')
            .fontColor($r('app.color.text_primary_strong'))
            .width('100%')
            .wordBreak(WordBreak.BREAK_ALL)
            if (h.ts.length > 0 || h.note.length > 0) {
              Text(`${h.ts}${h.note.length > 0 ? ` · ${h.note}` : ''}`)
                .fontSize(10.5)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .wordBreak(WordBreak.BREAK_ALL)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding({ top: 4, bottom: 4 })
        }, (h: TaskTransition, i: number): string => `tr:${i}:${h.seq}:${h.from}:${h.to}`)
      } else if (!d.hasHistory) {
        this.sectionTitle(t($r('app.string.at_wf_task_transitions_title')));
        this.notProvidedNote();
      }
    }
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    DialogFrame({
      // 标题（Web Drawer title 同口径：节点名优先，无节点回退任务 id）
      title: this.titleText(),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.bodyBuilder();
      }
    })
  }

  // 明细体：状态行 / 各节 / tracing / 取消表单——frame 内容区 Scroll 提供滚动
  // （键盘压缩容器时内容仍可滚），故不自持 Scroll、根不铺底色
  @Builder
  bodyBuilder() {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        if (this.statusOf().length > 0) {
          WfStatusChip({ status: this.statusOf() })
        }
        if (this.assigneeText().length > 0) {
          Image($r('app.media.user'))
            .width(11)
            .height(11)
            .fillColor($r('app.color.text_secondary'))
            .flexShrink(0)
          Text(this.assigneeText())
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        if (this.nodeOf() !== null) {
          Text(this.taskId)
            .fontSize(UiTokens.fsChip)
            .fontFamily('monospace')
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .copyOption(CopyOptions.LocalDevice)
        }
      }
      .width('100%')
      // 任务群入口：该任务有房间号才出现（缺省 = 该记录不提供，不显示）
      if (this.roomIdOf().length > 0) {
        this.roomEntry()
      }
      if (this.detail() === null) {
        Text(t($r('app.string.at_wf_task_nodetail')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 12 })
      } else {
        this.detailSections(this.detail(), this.nodeOf())
      }
      // 恢复状态（只读 execution 块）：独立于任务明细存在性——有 execution 数据才显形
      this.recoverySection()
      // tracing 过滤提示（Web TaskInspectionDrawer 尾部恒显：值供 tracing 后端匹配 worker span 属性）
      Column({ space: 2 }) {
        this.sectionTitle(t($r('app.string.at_wf_task_tracing')))
        Text(`agentteams.project.id=${this.ev.runId} · agentteams.task.id=${this.taskId}`)
          .fontSize(UiTokens.fsChip)
          .fontFamily('monospace')
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
          .copyOption(CopyOptions.LocalDevice)
        Text(t($r('app.string.at_wf_task_tracing_note')))
          .fontSize(10)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 2 })
      }
      .width('100%')
      .margin({ top: 10 })
      // 取消（四终态任务不可取消；内联表单避免嵌套半模态）
      if (this.canCancel()) {
        Divider().color($r('app.color.line')).strokeWidth(0.5).margin({ top: 12 })
        if (!this.showCancel) {
          Button(t($r('app.string.at_wf_task_cancel')))
            .fontColor($r('app.color.status_error'))
            .backgroundColor('rgba(255,77,79,0.08)')
            .borderRadius(8)
            .height(38)
            .width('100%')
            .onClick(() => {
              this.showCancel = true;
            })
        } else {
          Column({ space: 8 }) {
            Text(t($r('app.string.at_wf_task_cancel_hint')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
            TextArea({ text: $$this.reason, placeholder: t($r('app.string.at_wf_task_cancel_reason_ph')) })
              .fontSize(UiTokens.fsCaption)
              .height(80)
              .width('100%')
              .backgroundColor($r('app.color.card_glass'))
              .border({ width: 1, color: $r('app.color.line'), radius: 8 })
            if (this.errText.length > 0) {
              Text(this.errText)
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.status_error'))
                .width('100%')
            }
            Row({ space: 8 }) {
              Button(t($r('app.string.common_back')))
                .layoutWeight(1)
                .height(38)
                .borderRadius(8)
                .backgroundColor($r('app.color.card_glass'))
                .onClick(() => {
                  this.showCancel = false;
                  this.errText = '';
                })
              Button(this.busy ? t($r('app.string.common_loading')) : t($r('app.string.at_wf_task_cancel_confirm')))
                .layoutWeight(1)
                .height(38)
                .borderRadius(8)
                .fontColor('#ff4d4f')
                .backgroundColor('rgba(255,77,79,0.10)')
                .enabled(!this.busy)
                .onClick(() => {
                  void this.doCancel();
                })
            }
            .width('100%')
          }
          .width('100%')
        }
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }
}

// ==================== 取消任务弹窗（看板卡 × 入口） ====================
// Web TaskCancelModal 同口径：原因必填（≤200，通知项目群）；终态门由宿主检查后再打开。
// 中心紧凑 CustomDialog——半模态内不能再套半模态，看板卡上的 × 需要中心 Modal 而非底部面板。
// 入参为构造时快照（builder 参数不支持动态刷新，宿主每次打开新建 controller）。
@CustomDialog
export struct WfTaskCancelDialog {
  // 框架注入的 CustomDialogController（@CustomDialog 必须含此属性，属性名固定 controller）
  controller?: CustomDialogController;
  runId: string = '';
  taskId: string = '';
  title: string = '';
  conn: AtConnection | null = null;
  // 取消成功回调（宿主静默刷新）
  onDone: () => void = (): void => {};
  @State reason: string = '';
  @State busy: boolean = false;
  @State errText: string = '';

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  // 关弹窗：controller 注入成功直接 close()（宿主下次打开会新建 controller，旧引用无副作用）
  private doClose(): void {
    if (this.controller !== undefined) {
      this.controller.close();
    }
  }

  private async doCancel(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy) {
      return;
    }
    const reason: string = this.reason.trim();
    if (reason.length === 0) {
      this.errText = t($r('app.string.at_wf_task_cancel_reason_required'));
      return;
    }
    if (reason.length > 200) {
      this.errText = t($r('app.string.at_wf_task_cancel_reason_long'));
      return;
    }
    this.busy = true;
    this.errText = '';
    try {
      await cancelTask(c, this.taskId, reason);
      this.toast(t($r('app.string.at_wf_task_cancel_ok')));
      this.onDone();
      this.doClose();
    } catch (e) {
      const msg: string = e instanceof Error ? (e as Error).message : String(e);
      this.errText = `${t($r('app.string.at_wf_task_cancel_failed'))}${msg.length > 0 ? `：${msg}` : ''}`;
    }
    this.busy = false;
  }

  build() {
    Column({ space: 12 }) {
      Text(`${t($r('app.string.at_wf_task_cancel'))} — ${this.title}`)
        .fontSize(UiTokens.fsTitle)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(t($r('app.string.at_wf_task_cancel_hint')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .lineHeight(19)
        .width('100%')
      TextArea({ text: $$this.reason, placeholder: t($r('app.string.at_wf_task_cancel_reason_ph')) })
        .fontSize(UiTokens.fsCaption)
        .height(84)
        .width('100%')
        .maxLength(200)
        .backgroundColor($r('app.color.card_glass'))
        .border({ width: 1, color: $r('app.color.line'), radius: 8 })
      if (this.errText.length > 0) {
        Text(this.errText)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
          .width('100%')
      }
      Row({ space: 10 }) {
        // 返回/确认为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.common_back')))
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
        }
        .layoutWeight(1)
        .height(44)
        .borderRadius(10)
        .backgroundColor($r('app.color.card_glass'))
        .onClick((): void => {
          this.doClose();
        })
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(this.busy ? t($r('app.string.common_loading')) : t($r('app.string.at_wf_task_cancel_confirm')))
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.reason.trim().length > 0 ? $r('app.color.status_error') : $r('app.color.text_tertiary'))
        }
        .layoutWeight(1)
        .height(44)
        .borderRadius(10)
        .backgroundColor($r('app.color.card_glass'))
        .enabled(!this.busy && this.reason.trim().length > 0)
        .onClick((): void => {
          void this.doCancel();
        })
      }
      .width('100%')
    }
    // 根不铺底色：customStyle(false) 下弹窗自带系统材质背板，与 OptionDialog 同口径
    .padding({ left: 16, top: 16, right: 16, bottom: 14 })
  }
}
