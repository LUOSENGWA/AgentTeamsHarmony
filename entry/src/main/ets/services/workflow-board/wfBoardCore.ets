/*
 * 工作流看板 · 纯逻辑。
 *
 * 零 ArkUI、零 i18n（文案/颜色见 wfBoardText.ets）；只做「状态 → 派生值」：
 *   - 视图记忆回落（退役视图 → 看板；railW 越界不采用）；
 *   - 排序（时间新→旧 / 旧→新 / 状态 / 名称）与看板列聚合（8 列跨项目、列内项目 ts 新→旧 +
 *     登记序）；看板三档形态（stacked/grid2/grid3）、卡区限高、网格行切分；
 *   - 详情视图落点（选中有效 → 选中；否则回落首个有任务项目）、宽屏 master-detail 选中同步、
 *     右栏槽位、页签序号/间距/等宽；
 *   - 首聚合状态机决策（aggregating / timeout / idle、3s 重试、180s 预算）；
 *   - 深链定位目标、打开详情分支（分栏 swap / 窄屏 push / 宽屏页内）、取消入口门、任务群房间号归一。
 *
 * 行为保持（与旧看板 WorkflowBoard 同名方法/表达式逐条等价）：
 *   - 排序：time_asc 升序 / name 用 title||runId localeCompare / status 用 statusRank 升序 + ts 降序 /
 *     默认 ts 降序；colTasks 列内按项目 ts 降序、同项目按登记序（与 sortBy 解耦）；
 *   - boardMode：W<500 stacked、W<950 grid2、否则 grid3；gridCardMaxH：grid2=min(40%vh,320)、
 *     否则 min(30%vh,260)，pageH 未就绪兜 800；
 *   - 首聚合：gate 不成立 → idle + 清 timer；force 或 idle → 重新武装 aggregating 并从 now 计预算；
 *     timeout 停等手动刷新；≥180s → timeout；否则 3s 重试；
 *   - 宽屏同步：仅 !inSplit && wide && 详情视图时把选中同步到回落项目；深链只消费一次；
 *   - 打开详情三分支唯一出口：inSplit → swap；否则 !wide → push；否则页内双栏。
 *
 * 约束：CONN_STORE_EVENT 监听、inFlight 在途去重、AtPoller 30s 兜底、首聚合 timer 的
 * setTimeout/clearTimeout、openCustomDialog 弹窗栅栏、导航与状态写入均留在组件壳 / 视图组件。
 */
import {
  BOARD_COLUMNS,
  WorkflowEvent,
  WfNode,
  boardColumnOf,
  isTerminalNodeStatus,
  statusRank
} from '../AtWorkflow';

// 宽屏 master-detail 左轨：默认 320，拖拽可调 220–520 并记忆（Web startRailDrag 同口径）
export const LEFT_RAIL_W: number = 320;
export const RAIL_MIN_W: number = 220;
export const RAIL_MAX_W: number = 520;

// 看板任务引用（节点 + 所属项目；全局序号供列内同项目稳定排序）
export class BoardTaskRef {
  runId: string = '';
  projectTitle: string = '';
  seq: number = 0;
  node: WfNode = new WfNode();
}

// 首聚合状态机决策（旧 settleAgg 的分支结果；壳负责写 @State / 起停 timer）
export class AggDecision {
  phase: string = 'idle';
  start: number = 0;
  armTimer: boolean = false;
}

// 视图记忆回落：记忆值不在页签名单内（已退役视图 list/card）→ 回落看板
export function viewOfMemoryOf(memView: string, tabViews: string[], viewBoard: string): string {
  return tabViews.indexOf(memView) >= 0 ? memView : viewBoard;
}

// 左轨宽度记忆：仅在 [min,max] 内采用；越界保留当前值
export function railWidthOf(memRailW: number, minW: number, maxW: number, current: number): number {
  return memRailW >= minW && memRailW <= maxW ? memRailW : current;
}

// 排序（作用于拓扑轨道；看板列内序恒为项目 ts 新→旧）
export function sortedEventsOf(events: WorkflowEvent[], sortBy: string): WorkflowEvent[] {
  const out: WorkflowEvent[] = [];
  for (const e of events) {
    out.push(e);
  }
  out.sort((a: WorkflowEvent, b: WorkflowEvent): number => {
    if (sortBy === 'time_asc') {
      return a.ts - b.ts;
    }
    if (sortBy === 'name') {
      return (a.title.length > 0 ? a.title : a.runId).localeCompare(b.title.length > 0 ? b.title : b.runId);
    }
    if (sortBy === 'status') {
      const d: number = statusRank(a.status) - statusRank(b.status);
      if (d !== 0) {
        return d;
      }
      return b.ts - a.ts;
    }
    return b.ts - a.ts;
  });
  return out;
}

export function eventOfRunOf(events: WorkflowEvent[], runId: string): WorkflowEvent | null {
  return events.find((e: WorkflowEvent): boolean => e.runId === runId) ?? null;
}

export function selectedEventOf(events: WorkflowEvent[], selected: string): WorkflowEvent | null {
  return eventOfRunOf(events, selected);
}

export function tsOfRunOf(events: WorkflowEvent[], runId: string): number {
  const ev: WorkflowEvent | null = eventOfRunOf(events, runId);
  return ev === null ? 0 : ev.ts;
}

// 看板：某列的任务（跨全部项目）。列内序 = 项目 ts 新→旧、同项目按登记序（seq）——
// 与列表级 sortBy 解耦（Web 同口径：sortBy 是列表/轨道语义，不扰看板列内序）
export function colTasksOf(events: WorkflowEvent[], col: string): BoardTaskRef[] {
  const out: BoardTaskRef[] = [];
  let seq: number = 0;
  for (const e of events) {
    for (const n of e.nodes) {
      if (boardColumnOf(n.status) === col) {
        const r: BoardTaskRef = new BoardTaskRef();
        r.runId = e.runId;
        r.projectTitle = e.title.length > 0 ? e.title : e.runId;
        r.seq = seq;
        r.node = n;
        out.push(r);
        seq++;
      }
    }
  }
  const tsOf = (runId: string): number => tsOfRunOf(events, runId);
  out.sort((a: BoardTaskRef, b: BoardTaskRef): number => {
    const ta: number = tsOf(a.runId);
    const tb: number = tsOf(b.runId);
    if (tb !== ta) {
      return tb - ta;
    }
    return a.seq - b.seq;
  });
  return out;
}

// 看板总任务数（Σ 各项目 nodes；0 = 全项目无任务图，空态不渲染 8 空列）
export function boardTaskCountOf(events: WorkflowEvent[]): number {
  let n: number = 0;
  for (const e of events) {
    n += e.nodes.length;
  }
  return n;
}

// 看板三档形态（Web BoardView 断点按容器宽——看板全宽不钳 840，full-bleed）：
//  stacked（W<500）：8 列纵堆全宽，列内卡横滚（165vp）；
//  grid2（500≤W<950）：2 列网格，卡区 maxHeight min(40vh, 320)；
//  grid3（W≥950）：3 列网格，卡区 maxHeight min(30vh, 260)。
export function boardModeOf(pageW: number): string {
  if (pageW > 0 && pageW < 500) {
    return 'stacked';
  }
  if (pageW < 950) {
    return 'grid2';
  }
  return 'grid3';
}

// 卡区限高（grid2: min(40vh, 320) / grid3: min(30vh, 260)；vh 取 List 视口高 pageH，未就绪兜 800vp）
export function gridCardMaxHOf(mode: string, pageH: number): number {
  const ph: number = pageH > 0 ? pageH : 800;
  if (mode === 'grid2') {
    return Math.min(0.4 * ph, 320);
  }
  return Math.min(0.3 * ph, 260);
}

// 8 列按档切视觉行（grid2: 4×2 / grid3: 3+3+2；行内列等宽 layoutWeight）
export function boardGridRowsOf(mode: string): string[][] {
  const per: number = mode === 'grid2' ? 2 : 3;
  const rows: string[][] = [];
  for (let i = 0; i < BOARD_COLUMNS.length; i += per) {
    rows.push(BOARD_COLUMNS.slice(i, i + per));
  }
  return rows;
}

// 项目依赖数（各节点 dependsOn 条数之和；DAG 统计行 at_wf_dag_stats 第二值同语义）
export function depsCountOf(ev: WorkflowEvent): number {
  let n: number = 0;
  for (const node of ev.nodes) {
    n += node.dependsOn.length;
  }
  return n;
}

// 详情视图（拓扑）该展示哪个项目：无选中（或选中项已消失）时回落首个有任务的项目 ——
// 对齐插件 topoEvent 的「find(topoRun) || withNodes[0]」口径（withNodes[0] = nodes 非空的首个，
// 不是 this.events[0]）；否则可能停在无任务的空项目上。
export function detailRunIdOf(selected: string, events: WorkflowEvent[]): string {
  if (selected.length > 0 && selectedEventOf(events, selected) !== null) {
    return selected;
  }
  for (const e of events) {
    if (e.nodes.length > 0) {
      return e.runId;
    }
  }
  return '';
}

// 右栏（详情）实际展示的项目：选中有效 → 选中，否则回落首个有任务的项目
export function effEventOf(selected: string, events: WorkflowEvent[]): WorkflowEvent | null {
  const runId: string = detailRunIdOf(selected, events);
  if (runId.length === 0) {
    return null;
  }
  return eventOfRunOf(events, runId);
}

// 宽屏（非分栏）master-detail 恒显：选中项刷新后消失时 load 先清 selected，再同步到回落项目。
// 返回 '' = 无需改选中；否则为应写回的 runId。
export function syncTargetOf(inSplit: boolean, wide: boolean, isDetail: boolean, selected: string,
  events: WorkflowEvent[]): string {
  if (inSplit || !wide || !isDetail) {
    return '';
  }
  const eff: string = detailRunIdOf(selected, events);
  return eff.length > 0 && selected !== eff ? eff : '';
}

// 深链定位目标：已消费过 / 目标空 / 当前 events 未见该项目 → null（不消费）
export function applyHighlightEventOf(highlightDone: boolean, highlightRunId: string,
  events: WorkflowEvent[]): WorkflowEvent | null {
  if (highlightDone || highlightRunId.length === 0) {
    return null;
  }
  return events.find((e: WorkflowEvent): boolean => e.runId === highlightRunId) ?? null;
}

// 右栏栈顶层路径名（'wfproject' / 'none' 两值，供状态机 env.slot 判 ③ pop 分支）
export function rightSlotOf(names: string[]): string {
  if (names.length > 0 && names[names.length - 1] === 'wfproject') {
    return 'wfproject';
  }
  return 'none';
}

// 视图 → 页签序号（不在名单内回落 0 = 看板）
export function tabIndexOf(view: string, tabViews: string[]): number {
  const i: number = tabViews.indexOf(view);
  return i >= 0 ? i : 0;
}

// 页签横向间距：手机 12 / 平板 16（wide = BP_2COL 口径）
export function tabGapOf(wide: boolean): number {
  return wide ? 16 : 12;
}

// 页签行 → 内容纵向间距：手机 16 / 平板 24
export function tabRowGapOf(wide: boolean): number {
  return wide ? 24 : 16;
}

// 页签栏内容区宽 = 页签所在 ListItem 口径（看板全宽 / 其余 wideClampW）减页签栏左右 margin
export function tabsContentWOf(view: string, viewBoard: string, pageW: number, pageHMargin: number,
  bpLg: number, contentMax: number): number {
  const w: number = view === viewBoard ? pageW : (pageW >= bpLg ? contentMax : pageW);
  return w - 2 * pageHMargin;
}

// 等宽 chip =（内容区宽 − 页签间距）/ 2；首帧 pageW 未测量回退 76
export function tabChipWOf(contentW: number, gap: number): number {
  return contentW > 0 ? (contentW - gap) / 2 : 76;
}

// 排序选项下标：time_desc=0 / time_asc=1 / status=2 / name=3
export function sortIndexKeyOf(sortBy: string): number {
  if (sortBy === 'time_asc') {
    return 1;
  }
  if (sortBy === 'status') {
    return 2;
  }
  if (sortBy === 'name') {
    return 3;
  }
  return 0;
}

// 首聚合门：正源健康（连接在 + apiOk + 非房间扫描降级）且 events 空
export function aggGateOf(connPresent: boolean, apiOk: boolean, fromRooms: boolean,
  eventCount: number): boolean {
  return connPresent && apiOk && !fromRooms && eventCount === 0;
}

// 首聚合状态机决策（旧 settleAgg 纯逻辑）：时间基准由调用方传 now（旧 Date.now()）。
export function settleAggDecisionOf(aggPhase: string, force: boolean, gate: boolean, now: number,
  aggStart: number): AggDecision {
  const d: AggDecision = new AggDecision();
  d.start = aggStart;
  if (!gate) {
    d.phase = 'idle';
    d.armTimer = false;
    return d;
  }
  let phase: string = aggPhase;
  let start: number = aggStart;
  if (force) {
    start = now;
    phase = 'aggregating';
  }
  if (phase === 'idle') {
    start = now;
    phase = 'aggregating';
  }
  if (phase !== 'aggregating') {
    // timeout：停等手动刷新再武装（不重新起 timer）
    d.phase = phase;
    d.start = start;
    d.armTimer = false;
    return d;
  }
  if (now - start >= 180000) {
    d.phase = 'timeout';
    d.start = start;
    d.armTimer = false;
    return d;
  }
  d.phase = phase;
  d.start = start;
  d.armTimer = true;
  return d;
}

// 打开详情三分支（唯一出口）：'swap'（分栏右栏）/ 'push'（窄屏窗口）/ 'inline'（宽屏页内双栏）
export function openDetailModeOf(inSplit: boolean, wide: boolean): string {
  if (inSplit) {
    return 'swap';
  }
  return wide ? 'inline' : 'push';
}

// 看板卡 × 取消入口门：taskId 非空且节点非终态（failed 可取消——幂等收敛）；否则 ''
export function cancelTaskIdOf(node: WfNode): string {
  const taskId: string = node.id.trim();
  if (taskId.length === 0 || isTerminalNodeStatus(node.status)) {
    return '';
  }
  return taskId;
}

// 任务群跳转房间号归一（空/空白 = 不跳）
export function taskRoomIdOf(roomId: string): string {
  return roomId.trim();
}

// 空态文案桶：'timeout'（首聚合超时手动重试）/ 'empty'（常规空）
export function aggEmptyKindOf(aggPhase: string): string {
  return aggPhase === 'timeout' ? 'timeout' : 'empty';
}

// 看板空态文案桶：'nodes'（有项目无任务图）/ 'data'（无项目数据）
export function boardEmptyKindOf(eventsLength: number, boardTaskCount: number): string {
  if (boardTaskCount !== 0) {
    return '';
  }
  return eventsLength > 0 ? 'nodes' : 'data';
}
