/*
 * 工作流项目详情（单一实现）—— 卡片详情 / 拓扑详情 + 任务详情半模态。
 *
 * 两个宿主共用同一份渲染逻辑（勿在宿主里复制）：
 *   · WorkflowBoard 宽屏（非分栏）页内双栏右栏
 *   · WfProjectPage 二级页（窄屏 pushRoute 窗口 + 分栏 swapRoute 右栏（换窗语义））
 *
 * 入参：ev（当前项目事件，宿主刷新数据后重传）+ view（card / topo，非 topo 一律按 card）
 * + conn / isDark + gridWide（任务格宽/窄档兜底）+ pageW（节点格窄屏判定首帧兜底档）
 * + onChanged（干预/巡检成功后的宿主侧刷新回调：宿主各自做失效缓存 + 重取）。
 *
 * 干预操作走 WfPanelsCard 的 WfInterventionActions 共享件（卡片详情经
 * WfEventCard 顶右、拓扑详情标题行内联）——gating/handlers/弹窗全部在共享件自持。
 *
 * 任务详情半模态（卡片任务格 / 拓扑节点点按）由本组件自持（gate + 开关）；
 * 任务卡 × 取消复用 WfTaskCancelDialog 中心 Modal（与看板同一件）。
 */
import { LengthMetrics } from '@kit.ArkUI';
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, BP_LG } from '../theme/Breakpoints';
import { WfStatusChip, WfInterruptsBlock, WfLoopBlock, wfNodeLabel } from './WfPanelsCommon';
import { WfEventStream } from './WfPanelsTimeline';
import { WfEventCard, WfInterventionActions, WfBoardCard } from './WfPanelsCard';
import { WfTaskDetailSheet, WfTaskCancelDialog } from './WfPanelsTaskSheet';
import { WfTopoSections, buildTopoDagLayered } from './WfPanelsTopo';
import { WorkflowDagCanvas } from './WorkflowDagCanvas';
import { SheetGate, moduleDialogOptions } from './SheetGate';
import { SheetDiag } from './SheetDiag';
import { t } from '../services/I18n';
import { AtConnection } from '../services/ConnectionStore';
import {
  WfNode,
  WorkflowEvent,
  LoopInfo,
  DagLayout,
  DagBuildOpts,
  DagPrefs,
  loadDagPrefs,
  rememberDagPrefs,
  invalidateWorkflowCache,
  shortIdOf
} from '../services/AtWorkflow';
import { showToast } from './PromptUtil';

// 任务详情半模态引用（非空持有，避免 @State 可空属性访问）
export class TaskSheetRef {
  runId: string = '';
  taskId: string = '';
  ev: WorkflowEvent = new WorkflowEvent();
}

@Component
export struct WfProjectDetail {
  // 当前项目事件（宿主重取后重传新对象；普通属性，父组件 build 重跑时更新）
  ev: WorkflowEvent = new WorkflowEvent();
  // 详情形态：'topo' = 拓扑，其余 = 卡片
  view: string = 'card';
  conn: AtConnection | null = null;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 任务格宽度档：双栏右栏 31%（更宽）/ 单栏钻取 48%
  gridWide: boolean = false;
  // 窗口宽（节点绑定半模态已停用；保留供节点格窄屏判定首帧未测量时的兜底档）
  pageW: number = 0;
  // 干预成功后的宿主刷新（宿主：失效缓存 + 强制重取）
  onChanged: () => void = (): void => {};
  // 画布 hover 透传给页面（页面据此锁滚动，滚轮只缩放不滚页）
  onCanvasHover: (inside: boolean) => void = (_inside: boolean): void => {};
  // 「进入任务群」回调：任务详情半模态里 roomId 非空时渲染入口，点击经本回调交宿主。
  // 本组件不持导航栈（栈在页面层 / 看板），故只做透传：宿主（WorkflowBoard /
  // WfProjectPage）注入带 stack 的跳转实现；拓扑三区的作业详情行经 WfTopoSections 再传一层。
  onOpenRoom: (roomId: string) => void = (_roomId: string): void => {};

  // 任务详情半模态：节点绑定半模态在 NavDestination 子树内会被框架立即关闭，
  // 改窗口级对话框；gate 实例保留仅取日志标签
  @State taskRef: TaskSheetRef = new TaskSheetRef();
  // 详情容器测量宽（vp；根 Column onAreaChange）——节点格窄/宽判定的容器口径（Web useWbViewport narrow 同语义）
  @State contentW: number = 0;
  // 依赖图视图态：折叠节点集 + 只看未完成开关；
  // 按项目（runId）记忆 ui-prefs（wfDagPrefs），换项目重读、变更即记
  @State dagCollapsed: string[] = [];
  private taskGate: SheetGate = new SheetGate('wf.detail.task');
  // 对话框 id（openCustomDialog 返回值，closeCustomDialog 用；-1 = 未打开）
  private taskDialogId: number = -1;
  // 任务卡 × 取消（中心 Modal，与看板同一件；构造时快照，每次打开新建 controller）
  private cancelCtrl: CustomDialogController | null = null;

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  // 必须用箭头函数字段：本方法作为回调传给 .onAreaChange（帧内以函数指针调用，不绑 this），
  // 写成普通方法会在回调里变成 this=undefined → TypeError: Cannot read property contentW of undefined → JS 崩溃退进程
  private onContentArea = (_old: Area, now: Area): void => {
    this.contentW = areaWidthOf(now, this.contentW);
  };

  // 节点格窄屏判定：容器 <800vp 单列 + 名称换行；未测量时退回 pageW / gridWide 档
  private isNarrow(): boolean {
    const w: number = this.contentW > 0 ? this.contentW : this.pageW;
    return w > 0 ? w < 800 : !this.gridWide;
  }

  // 拓扑 DAG 布局 memo（性能）：键 = ev 对象 + ts + 视图态（折叠集/过滤）
  //（宿主重取后重传新对象）。builder 重跑（半模态开关 / 容器测量宽高）不再整图重算——
  // 改造前 buildWorkflowDag 每次 builder 重跑全图重算（迭代松弛定层最坏 O(n²)）；
  // 现每项目每轮询周期只算一次，算法本身也是 O(V+E)（buildTopoDagLayered）。
  private dagEv: WorkflowEvent | null = null;
  private dagTs: number = -1;
  private dagKey: string = '';
  private dagCache: DagLayout = new DagLayout();
  // 已发起 ui-prefs 读取的项目（换项目重置视图态 + 重读记忆）
  private dagPrefsRun: string = '';

  private topoDagOf(ev: WorkflowEvent): DagLayout {
    if (this.dagPrefsRun !== ev.runId) {
      this.dagPrefsRun = ev.runId;
      this.dagCollapsed = [];
      this.dagPrefsLoad(ev.runId);
    }
    const opts: DagBuildOpts = new DagBuildOpts();
    opts.collapsed = this.dagCollapsed;
    const key: string = this.dagCollapsed.join('|');
    if (this.dagEv !== ev || this.dagTs !== ev.ts || this.dagKey !== key) {
      this.dagEv = ev;
      this.dagTs = ev.ts;
      this.dagKey = key;
      this.dagCache = buildTopoDagLayered(ev.nodes, opts);
    }
    return this.dagCache;
  }

  // 依赖图记忆读取（fire-and-forget；到值后写 @State 触发重算重绘；换项目竞态丢弃）
  private dagPrefsLoad(runId: string): void {
    try {
      const ctx: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext;
      void loadDagPrefs(ctx, runId).then((p: DagPrefs): void => {
        if (this.dagPrefsRun !== runId) {
          return;
        }
        this.dagCollapsed = p.collapsed;
      });
    } catch (e) {
      // 首帧 surface 未绑定 → 保持默认（全展开 + 显示全部）
    }
  }

  // 依赖图记忆写入（内存即时、磁盘异步；偏好是体验优化，落盘失败不影响交互）
  private dagRemember(ev: WorkflowEvent): void {
    try {
      const ctx: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext;
      rememberDagPrefs(ctx, ev.runId, this.dagCollapsed, false);
    } catch (e) {
      // 同上：瞬态未绑定忽略
    }
  }

  // 折叠/展开单节点（徽标点按 / 节点右上角 −/+ 同出口）
  private dagToggleCollapse(ev: WorkflowEvent, id: string): void {
    if (id.length === 0) {
      return;
    }
    const next: string[] = [];
    let has: boolean = false;
    for (const c of this.dagCollapsed) {
      if (c === id) {
        has = true;
        continue;
      }
      next.push(c);
    }
    if (!has) {
      next.push(id);
    }
    this.dagCollapsed = next;
    this.dagRemember(ev);
  }

  private dagExpandAll(ev: WorkflowEvent): void {
    if (this.dagCollapsed.length === 0) {
      return;
    }
    this.dagCollapsed = [];
    this.dagRemember(ev);
  }


  // 干预/巡检成功后：失效缓存 + 通知宿主强制重取
  private afterAction(): void {
    invalidateWorkflowCache();
    this.onChanged();
  }

  private openTaskSheet(ev: WorkflowEvent, taskId: string): void {
    if (taskId.length === 0) {
      return;
    }
    this.taskRef.runId = ev.runId;
    this.taskRef.taskId = taskId;
    this.taskRef.ev = ev;
    // WfTaskDetailSheet 自带 DialogFrame
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.taskGate, this.pageW >= BP_LG, (): void => { this.taskSheetBuilder(); }
    )).then((id: number): void => {
      this.taskDialogId = id;
      SheetDiag.log('dlg-opened', `wf.detail.task id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'wf.detail.task');
    });
  }

  // 任务卡 × 取消（Web BoardCard 同门：非空 id + 非终态，可见性由 WfBoardCard 门控）
  private openCancel(node: WfNode, runId: string): void {
    const taskId: string = node.id.trim();
    if (taskId.length === 0) {
      return;
    }
    this.cancelCtrl = new CustomDialogController({
      builder: WfTaskCancelDialog({
        runId: runId,
        taskId: taskId,
        title: wfNodeLabel(node),
        conn: this.conn,
        onDone: (): void => {
          this.cancelCtrl = null;
          this.afterAction();
        }
      }),
      customStyle: false,
      alignment: DialogAlignment.Center
    });
    this.cancelCtrl.open();
  }

  private pickLoop(ev: WorkflowEvent): LoopInfo {
    const l: LoopInfo | null = ev.loop;
    return l === null ? new LoopInfo() : l;
  }

  // ---------- 构建 ----------

  // 卡片详情（Web cardDetail 同口径）：EventCard（顶右含干预共享件）+ 任务网格。
  // 任务网格即看板同款 WfBoardCard（Web 无独立节标题）：窄屏单列全宽 /
  // 宽屏 31% 自适应列（auto-fill minmax(230px,1fr) 近似）；巡检走标题点击，
  // × 取消走宿主中心 Modal。
  @Builder
  cardDetail(ev: WorkflowEvent) {
    Column({ space: 10 }) {
      WfEventCard({
        ev: ev,
        conn: this.conn,
        isDark: this.isDark,
        pageW: this.pageW,
        onChanged: (): void => {
          this.afterAction();
        }
      })
      if (ev.nodes.length > 0) {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(10), cross: LengthMetrics.vp(10) } }) {
          ForEach(ev.nodes, (n: WfNode): void => {
            WfBoardCard({
              node: n,
              runId: ev.runId,
              projectTitle: ev.title,
              cardW: this.isNarrow() ? '100%' : '31%',
              onTitleTap: (taskId: string, _runId: string): void => {
                this.openTaskSheet(ev, taskId);
              },
              onCancel: (node: WfNode, runId: string): void => {
                this.openCancel(node, runId);
              }
            })
          }, (n: WfNode, i: number): string => `${n.id}·${n.name}·${i}`)
        }
        .width('100%')
      } else {
        Text(t($r('app.string.at_wf_tasks_none')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .padding({ left: 14, right: 14, top: 14, bottom: 14 })
          .borderRadius(UiTokens.cardRadius)
          .border({ width: 1, style: BorderStyle.Dashed, color: $r('app.color.line'), radius: UiTokens.cardRadius })
          .wordBreak(WordBreak.BREAK_ALL)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // 拓扑详情：标题行（+ 状态 + 干预内联同行，Web topoDetail 头行口径）
  // + 中断/loop + 画布/三区（自适应：窄竖排 / 宽并排，见 topoBody）+ 事件流
  @Builder
  topoDetail(ev: WorkflowEvent) {
    Column({ space: 10 }) {
      // 标题行：单行不折行（旧 Flex wrap 窄屏标题左右被裁/换行挤乱）
      // ——标题 layoutWeight(1) 单行省略，状态 + 干预按钮恒同行
      Row({ space: 8 }) {
        Text(ev.title.length > 0 ? ev.title : shortIdOf(ev.runId))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        WfStatusChip({ status: ev.status })
        WfInterventionActions({
          ev: ev,
          conn: this.conn,
          isDark: this.isDark,
          pageW: this.pageW,
          onChanged: (): void => {
            this.afterAction();
          }
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      WfInterruptsBlock({
        interrupts: ev.interrupts,
        pauseReason: ev.pauseReason,
        taskDetails: ev.taskDetails,
        isDark: this.isDark,
        taskId: '',
        ev: ev,
        conn: this.conn,
        onChanged: (): void => {
          this.afterAction();
        }
      })
      if (ev.loop !== null) {
        WfLoopBlock({ loop: this.pickLoop(ev), isDark: this.isDark })
      }

      if (ev.nodes.length > 0) {
        // 画布 + 三区（任务分布 / 任务详情 / 节点）：
        // 手机/窄容器 = 竖排（画布上、三区下）；平板/2in1 宽容器 = 并排（画布左、详情右）
        this.topoBody(ev)
      } else {
        Text(t($r('app.string.at_wf_dag_empty')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .padding({ left: 14, right: 14, top: 14, bottom: 14 })
          .borderRadius(UiTokens.cardRadius)
          .border({ width: 1, style: BorderStyle.Dashed, color: $r('app.color.line'), radius: UiTokens.cardRadius })
      }

      // 事件流（Web 拓扑详情同口径：只挂 WorkflowEventsTimeline，无 ProjectTimeline）
      WfEventStream({ conn: this.conn, projectId: ev.runId, teamId: ev.teamId, isDark: this.isDark })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // 画布 + 三区布局体（自适应：窄 = 竖排 / 宽 = 并排。@Builder 调用不可直接链式挂
  // layoutWeight，各包一层 Column 承载权重）
  @Builder
  topoBody(ev: WorkflowEvent) {
    if (this.isNarrow()) {
      Column({ space: 10 }) {
        this.dagCanvasHost(ev)
        this.topoSectionsHost(ev)
      }
      .width('100%')
    } else {
      Row({ space: 10 }) {
        Column() {
          this.dagCanvasHost(ev)
        }
        .layoutWeight(11)
        .alignItems(HorizontalAlign.Start)
        Column() {
          this.topoSectionsHost(ev)
        }
        .layoutWeight(9)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
    }
  }

  // DAG 画布宿主（统计行 + 工具条 + 固定视口画布 + 外部依赖 + 图例内聚；
  // 布局 memo 在 topoDagOf；折叠/过滤态 + ui-prefs 记忆在宿主，画布只消费与回调）
  @Builder
  dagCanvasHost(ev: WorkflowEvent) {
    WorkflowDagCanvas({
      layout: this.topoDagOf(ev),
      isDark: this.isDark,
      sig: `${ev.runId}:${ev.ts}`,
      onHoverChange: (inside: boolean): void => {
        this.onCanvasHover(inside);
      },
      onNodeTap: (id: string): void => {
        this.openTaskSheet(ev, id);
      },
      onToggleCollapse: (id: string): void => {
        this.dagToggleCollapse(ev, id);
      },
      onExpandAll: (): void => {
        this.dagExpandAll(ev);
      },
    })
  }

  // 三区宿主（节点点按复用宿主任务详情半模态，与 DAG 节点同一出口；
  // 任务详情行点按走 WfTopoSections 自持半模态，onChanged 回宿主失效重取）
  @Builder
  topoSectionsHost(ev: WorkflowEvent) {
    WfTopoSections({
      ev: ev,
      conn: this.conn,
      isDark: this.isDark,
      narrow: this.isNarrow(),
      pageW: this.pageW,
      onChanged: (): void => {
        this.afterAction();
      },
      onNodeTap: (id: string): void => {
        this.openTaskSheet(ev, id);
      },
      onOpenRoom: (roomId: string): void => {
        this.onOpenRoom(roomId);
      }
    })
  }

  @Builder
  taskSheetBuilder() {
    WfTaskDetailSheet({
      conn: this.conn,
      ev: this.taskRef.ev,
      taskId: this.taskRef.taskId,
      isDark: this.isDark,
      onClose: (): void => {
        if (this.taskDialogId >= 0) {
          void this.getUIContext().getPromptAction().closeCustomDialog(this.taskDialogId);
          this.taskDialogId = -1;
        }
      },
      onChange: (): void => {
        this.afterAction();
      },
      onOpenRoom: (roomId: string): void => {
        this.onOpenRoom(roomId);
      }
    })
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Column() {
      if (this.view === 'topo') {
        this.topoDetail(this.ev)
      } else {
        this.cardDetail(this.ev)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAreaChange(this.onContentArea)
  }
}
