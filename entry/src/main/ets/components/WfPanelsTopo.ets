/*
 * 工作台工作流域 UI 构件 · 拓扑详情分片（WorkflowPanels 按视图拆分）。
 * 兄弟文件：WfPanelsCommon.ets（共享工具 + 状态胶囊/步骤/中断/loop）
 *          WfPanelsTimeline.ets（项目时间线 + 任务事件流）
 *          WfPanelsCard.ets（卡片 + 干预 + 看板卡 + 重规划）
 *          WfPanelsTaskSheet.ets（任务检查半模态 + 取消弹窗）
 *
 * 本文件：
 *   - buildTopoDagLayered  DAG 分层布局 O(V+E) 版：BFS/Kahn 拓扑序直接定层，每节点/每条边
 *     各访问一次——替代 wfDagLive.buildWorkflowDag 的迭代松弛（maxPasses=n+1，链式图最坏
 *     O(n²)）；输出契约与旧版严格同构（同常量/落位/居中/bezier 控制点/就绪判定），
 *     自测断言新旧算法 DAG 输入下坐标级一致。
 *   - WfTopoSections 拓扑详情三区（任务分布 / 任务详情(N) / 节点(N)）
 *     任务详情行已弹窗化：原内联展开（产物卡 + 2 行 summary，多任务同展撑爆布局）
 *     改为点按整行弹 WfTaskDetailSheet 半模态（完整 summary / 全部产物 / 状态转换审计）。
 * 状态/标签工具取 WfPanelsCommon 单一实现。
 * 节点/任务详情内容一律弹窗化，本组件不再内联撑开（产物查看/下载在 WfTaskDetailSheet 内）。
 */

import { LengthMetrics } from '@kit.ArkUI';
import { t, tf } from '../services/I18n';
import { AtConnection } from '../services/ConnectionStore';
import { UiTokens } from '../theme/UiTokens';
import { BP_LG, BP_2COL, areaWidthOf } from '../theme/Breakpoints';
import {
  WorkflowEvent,
  WfNode,
  TaskDetail,
  DagLayout,
  DagEdge,
  DagNode,
  DagBadge,
  DagBuildOpts,
  wfTaskStatusColor
} from '../services/AtWorkflow';
import { wfNodeLabel, mxidShort, wfStatusLabel } from './WfPanelsCommon';
import { SheetGate, moduleDialogOptions } from './SheetGate';
import { SheetDiag } from './SheetDiag';
import { WfTaskDetailSheet } from './WfPanelsTaskSheet';
import { ConfigurationConstant } from '@kit.AbilityKit';

// ==================== DAG 分层布局 O(V+E) 版（性能：替代迭代松弛 O(n²) 最坏） ====================

// 布局常量（与 wfDagLive.buildWorkflowDag 同值：节点尺寸/行距/内边距严格对齐旧版，只换定层算法）
const DAG_W: number = 200;
const DAG_H: number = 44;
const DAG_GX: number = 24;
const DAG_GY: number = 64;
const DAG_PAD: number = 12;
const DAG_TERMINAL: string[] = ['completed', 'failed', 'revision', 'blocked', 'cancelled'];
// 「只看未完成」隐藏的终态（其余状态保留：in-progress/blocked/failed 都是待关注项）
const DAG_FILTER_HIDDEN: string[] = ['completed', 'cancelled'];
// 折叠占位徽标尺寸（画布同值；「N 个下游任务」10vp 字宽 ≤92-16）
const DAG_BADGE_W: number = 92;
const DAG_BADGE_H: number = 24;
const DAG_BADGE_GAP: number = 10;

/**
 * DAG 构建 + 分层布局（纯函数）。
 * 定层 = Kahn 拓扑序（依赖→被依赖 反向边出度清零入队）：无依赖节点层 0，
 * 被依赖层 = max(直接依赖层)+1——只访问直接邻居，节点/边各 O(1) 次，总 O(V+E)。
 * 无 opts / 空 opts 时与旧版行为严格同构（坐标级一致，selftest-m4-topo.mjs 断言过）。
 * 环残余（工作流按定义是 DAG，理论上不出现）：仅对残余子图做有界松弛
 * （passes ≤ 残余数+1，与旧 maxPasses 防死循环同语义），不参与主路径复杂度。
 *
 * 可见集（折叠/只看未完成）：
 *   - onlyIncomplete：completed/cancelled 节点隐藏；
 *   - collapsed[id]：该节点下游子树（outOf 传递闭包）隐藏，节点自身保留，
 *     画布在其右侧画「N 个下游任务」占位徽标（N = 子树内被折叠隐藏的节点数）；
 *     嵌套折叠根归属最近可见祖先根（内层根自身被隐藏则不画徽标）；
 *   - 隐藏节点不参与落位；边穿透：可见节点的隐藏依赖沿依赖链上溯到最近可见
 *     祖先成边（BFS 逐层，按「祖先|目标」去重；直接可见依赖不去重，与旧版
 *     重复 dependsOn 产生重复边同语义）。
 */
export function buildTopoDagLayered(nodes: WfNode[], opts?: DagBuildOpts): DagLayout {
  const layout: DagLayout = new DagLayout();
  const o: DagBuildOpts = opts === undefined ? new DagBuildOpts() : opts;
  // 有效节点：非空 id
  const valid: WfNode[] = [];
  const idSet: Set<string> = new Set();
  for (const n of nodes) {
    if (n.id.length === 0) {
      continue;
    }
    valid.push(n);
    idSet.add(n.id);
  }
  // 边 {source: 依赖, target: 本节点}，仅内部边；外部依赖单列
  const inEdges: Map<string, string[]> = new Map();
  const outOf: Map<string, string[]> = new Map(); // 依赖 → 被依赖者（Kahn 反向边）
  const external: string[] = [];
  for (const n of valid) {
    inEdges.set(n.id, []);
    outOf.set(n.id, []);
  }
  for (const n of valid) {
    for (const dep of n.dependsOn) {
      if (idSet.has(dep)) {
        const arr: string[] = inEdges.get(n.id) ?? [];
        arr.push(dep);
        inEdges.set(n.id, arr);
        const rev: string[] = outOf.get(dep) ?? [];
        rev.push(n.id);
        outOf.set(dep, rev);
      } else if (!external.includes(dep)) {
        external.push(dep);
      }
    }
  }
  // ---- 可见集：过滤隐藏 ∪ 折叠隐藏 ----
  const collapsedSet: Set<string> = new Set(o.collapsed);
  const hiddenByFilter: Set<string> = new Set();
  if (o.onlyIncomplete) {
    for (const n of valid) {
      if (DAG_FILTER_HIDDEN.includes(n.status.toLowerCase())) {
        hiddenByFilter.add(n.id);
      }
    }
  }
  // 折叠隐藏 = 各有效折叠根的下游传递闭包（BFS；根自身被外层根折叠时跳过——
  // 其子树已计入外层闭包，徽标也不画，归属最近可见祖先根）
  const hiddenByCollapse: Set<string> = new Set();
  for (const r of valid) {
    if (!collapsedSet.has(r.id) || hiddenByCollapse.has(r.id)) {
      continue;
    }
    const stack: string[] = [];
    const rev0: string[] = outOf.get(r.id) ?? [];
    for (const d of rev0) {
      if (!hiddenByCollapse.has(d)) {
        hiddenByCollapse.add(d);
        stack.push(d);
      }
    }
    while (stack.length > 0) {
      const cur: string = stack.pop() as string;
      const next: string[] = outOf.get(cur) ?? [];
      for (const d of next) {
        if (!hiddenByCollapse.has(d)) {
          hiddenByCollapse.add(d);
          stack.push(d);
        }
      }
    }
  }
  const hidden: Set<string> = new Set(hiddenByFilter);
  for (const h of hiddenByCollapse) {
    hidden.add(h);
  }
  const visible: Set<string> = new Set();
  for (const n of valid) {
    if (!hidden.has(n.id)) {
      visible.add(n.id);
    }
  }
  // 值得折叠的下游：子树（outOf 传递闭包）内尚有未折叠隐藏节点（可见或仅被过滤隐藏）。
  // 子树全被折叠隐藏再折叠无效果 → 不画 −/+（避免无意义按钮）
  const hasUsefulDown: Map<string, boolean> = new Map();
  for (const n of valid) {
    if (!visible.has(n.id)) {
      continue;
    }
    const seen: Set<string> = new Set();
    const stack: string[] = [];
    const rev0: string[] = outOf.get(n.id) ?? [];
    for (const d of rev0) {
      if (!seen.has(d)) {
        seen.add(d);
        stack.push(d);
      }
    }
    let useful: boolean = false;
    while (stack.length > 0 && !useful) {
      const cur: string = stack.pop() as string;
      if (!hiddenByCollapse.has(cur)) {
        useful = true;
        break;
      }
      const next: string[] = outOf.get(cur) ?? [];
      for (const d of next) {
        if (!seen.has(d)) {
          seen.add(d);
          stack.push(d);
        }
      }
    }
    hasUsefulDown.set(n.id, useful);
  }
  // ---- 有效边（穿透隐藏依赖）：adj = 目标 → [来源...] ----
  const adj: Map<string, string[]> = new Map();
  const seenPass: Set<string> = new Set();
  for (const v of valid) {
    if (!visible.has(v.id)) {
      continue;
    }
    const srcs: string[] = [];
    adj.set(v.id, srcs);
    const deps: string[] = inEdges.get(v.id) ?? [];
    for (const d of deps) {
      if (visible.has(d)) {
        srcs.push(d);
        continue;
      }
      // 穿透：从 d 的依赖层逐层 BFS，找最近可见祖先
      const seen: Set<string> = new Set([d]);
      const queue: string[] = [];
      const q0: string[] = inEdges.get(d) ?? [];
      for (const x of q0) {
        if (!seen.has(x)) {
          seen.add(x);
          queue.push(x);
        }
      }
      let found: string = '';
      let qh: number = 0;
      while (qh < queue.length && found.length === 0) {
        const a: string = queue[qh];
        qh++;
        if (visible.has(a)) {
          found = a;
          break;
        }
        const ax: string[] = inEdges.get(a) ?? [];
        for (const x of ax) {
          if (!seen.has(x)) {
            seen.add(x);
            queue.push(x);
          }
        }
      }
      if (found.length > 0) {
        const key: string = found + '|' + v.id;
        if (!seenPass.has(key)) {
          seenPass.add(key);
          srcs.push(found);
        }
      }
    }
  }
  // 定层：Kahn 拓扑序（indeg = 有效入边数；重复 dependsOn 同旧版语义，计数成对一致）
  const layerOf: Map<string, number> = new Map();
  const indeg: Map<string, number> = new Map();
  const dependentsOf: Map<string, string[]> = new Map(); // 来源 → [目标...]
  for (const v of valid) {
    if (!visible.has(v.id)) {
      continue;
    }
    const srcs: string[] = adj.get(v.id) ?? [];
    layerOf.set(v.id, 0);
    indeg.set(v.id, srcs.length);
    for (const s of srcs) {
      const arr: string[] = dependentsOf.get(s) ?? [];
      arr.push(v.id);
      dependentsOf.set(s, arr);
    }
  }
  const queue: string[] = [];
  for (const v of valid) {
    if (visible.has(v.id) && (indeg.get(v.id) ?? 0) === 0) {
      queue.push(v.id);
    }
  }
  let head: number = 0;
  while (head < queue.length) {
    const cur: string = queue[head];
    head++;
    const cl: number = layerOf.get(cur) ?? 0;
    const dependents: string[] = dependentsOf.get(cur) ?? [];
    for (const m of dependents) {
      if (cl + 1 > (layerOf.get(m) ?? 0)) {
        layerOf.set(m, cl + 1);
      }
      const rest: number = (indeg.get(m) ?? 0) - 1;
      indeg.set(m, rest);
      if (rest === 0) {
        queue.push(m);
      }
    }
  }
  // 环残余：有界松弛（仅残余子图内互看有效邻居；与旧 maxPasses 防死循环同语义）
  const leftover: string[] = [];
  for (const v of valid) {
    if (visible.has(v.id) && (indeg.get(v.id) ?? 0) > 0) {
      leftover.push(v.id);
    }
  }
  const maxPasses: number = leftover.length + 1;
  for (let pass = 0; pass < maxPasses; pass++) {
    let changed: boolean = false;
    for (const id of leftover) {
      const srcs: string[] = adj.get(id) ?? [];
      let maxDep: number = -1;
      for (const d of srcs) {
        const dl: number = layerOf.get(d) ?? 0;
        if (dl > maxDep) {
          maxDep = dl;
        }
      }
      const next: number = maxDep < 0 ? 0 : maxDep + 1;
      if (next > (layerOf.get(id) ?? 0)) {
        layerOf.set(id, next);
        changed = true;
      }
    }
    if (!changed) {
      break;
    }
  }
  // 终态集 + 就绪判定（内部依赖全 completed 且自身非终态；同旧版）
  const completedSet: Set<string> = new Set();
  for (const n of valid) {
    if (n.status.toLowerCase() === 'completed') {
      completedSet.add(n.id);
    }
  }
  // 行宽（仅可见节点参与布局）
  const byLayer: Map<number, WfNode[]> = new Map();
  for (const n of valid) {
    if (!visible.has(n.id)) {
      continue;
    }
    const l: number = layerOf.get(n.id) ?? 0;
    const arr: WfNode[] = byLayer.get(l) ?? [];
    arr.push(n);
    byLayer.set(l, arr);
  }
  const layers: number[] = Array.from(byLayer.keys()).sort((a: number, b: number): number => a - b);
  let maxRowW: number = 0;
  for (const l of layers) {
    const count: number = (byLayer.get(l) ?? []).length;
    const rowW: number = count * DAG_W + (count - 1) * DAG_GX;
    if (rowW > maxRowW) {
      maxRowW = rowW;
    }
  }
  // 落位 + 就绪（同旧版：行内居中，y = 层×行距）
  for (const l of layers) {
    const row: WfNode[] = byLayer.get(l) ?? [];
    const rowW: number = row.length * DAG_W + (row.length - 1) * DAG_GX;
    const x0: number = DAG_PAD + (maxRowW - rowW) / 2;
    row.forEach((n: WfNode, idx: number): void => {
      const dn: DagNode = new DagNode();
      dn.id = n.id;
      dn.title = n.name.trim().length > 0 ? n.name.trim() : n.id;
      dn.subagent = n.subagent;
      dn.status = n.status;
      dn.x = x0 + idx * (DAG_W + DAG_GX);
      dn.y = l * DAG_GY + 8;
      dn.w = DAG_W;
      dn.h = DAG_H;
      dn.terminal = DAG_TERMINAL.includes(n.status.toLowerCase());
      dn.hasDownstream = (hasUsefulDown.get(n.id) ?? false);
      dn.collapsed = collapsedSet.has(n.id);
      const deps: string[] = inEdges.get(n.id) ?? [];
      let allDone: boolean = true;
      for (const d of deps) {
        if (!completedSet.has(d)) {
          allDone = false;
          break;
        }
      }
      dn.ready = allDone && !dn.terminal;
      layout.nodes.push(dn);
    });
  }
  // 边（有效边 adj，仅可见节点；bezier 控制点同 Web：C x1 my, x2 my）
  const nodeById: Map<string, DagNode> = new Map();
  for (const dn of layout.nodes) {
    nodeById.set(dn.id, dn);
  }
  for (const v of valid) {
    if (!visible.has(v.id)) {
      continue;
    }
    const tgt: DagNode | undefined = nodeById.get(v.id);
    if (tgt === undefined) {
      continue;
    }
    const srcs: string[] = adj.get(v.id) ?? [];
    for (const s of srcs) {
      const src: DagNode | undefined = nodeById.get(s);
      if (src === undefined) {
        continue;
      }
      const e: DagEdge = new DagEdge();
      e.x1 = src.x + src.w / 2;
      e.y1 = src.y + src.h;
      e.x2 = tgt.x + tgt.w / 2;
      e.y2 = tgt.y;
      const my: number = (e.y1 + e.y2) / 2;
      e.c1x = e.x1;
      e.c1y = my;
      e.c2x = e.x2;
      e.c2y = my;
      layout.edges.push(e);
    }
  }
  // 折叠徽标：每个「可见且已折叠且子树尚有隐藏」的根，在节点右侧画 pill + 虚线边
  let maxBadgeRight: number = 0;
  for (const v of valid) {
    if (!visible.has(v.id) || !collapsedSet.has(v.id)) {
      continue;
    }
    // 子树 ∩ hiddenByCollapse 计数（BFS outOf，含直接下游）
    let count: number = 0;
    const seen: Set<string> = new Set();
    const stack: string[] = [];
    const rev0: string[] = outOf.get(v.id) ?? [];
    for (const d of rev0) {
      if (!seen.has(d)) {
        seen.add(d);
        if (hiddenByCollapse.has(d)) {
          count++;
        }
        stack.push(d);
      }
    }
    while (stack.length > 0) {
      const cur: string = stack.pop() as string;
      const next: string[] = outOf.get(cur) ?? [];
      for (const d of next) {
        if (!seen.has(d)) {
          seen.add(d);
          if (hiddenByCollapse.has(d)) {
            count++;
          }
          stack.push(d);
        }
      }
    }
    if (count <= 0) {
      continue;
    }
    const rn: DagNode | undefined = nodeById.get(v.id);
    if (rn === undefined) {
      continue;
    }
    const b: DagBadge = new DagBadge();
    b.rootId = v.id;
    b.count = count;
    b.x = rn.x + rn.w + DAG_BADGE_GAP;
    b.y = rn.y + rn.h / 2 - DAG_BADGE_H / 2;
    b.w = DAG_BADGE_W;
    b.h = DAG_BADGE_H;
    b.e.x1 = rn.x + rn.w;
    b.e.y1 = rn.y + rn.h / 2;
    b.e.x2 = b.x;
    b.e.y2 = b.y + b.h / 2;
    b.e.c1x = (b.e.x1 + b.e.x2) / 2;
    b.e.c1y = b.e.y1;
    b.e.c2x = (b.e.x1 + b.e.x2) / 2;
    b.e.c2y = b.e.y2;
    b.e.dashed = true;
    layout.badges.push(b);
    if (b.x + b.w > maxBadgeRight) {
      maxBadgeRight = b.x + b.w;
    }
  }
  layout.width = Math.max(maxRowW, maxBadgeRight) + 2 * DAG_PAD;
  layout.height = layers.length * DAG_GY + DAG_H;
  layout.externalDeps = external;
  return layout;
}

// ==================== 拓扑详情三区（Web DagTopo 段：任务分布 / 任务详情(N) / 节点(N)） ====================

// 状态分布条目（Map 保序转数组供 ForEach；status 保留精确态值，展示时再映射）
class StatusCount {
  status: string = '';
  count: number = 0;
}

@Component
export struct WfTopoSections {
  ev: WorkflowEvent = new WorkflowEvent();
  conn: AtConnection | null = null;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 窄容器（宿主按 contentW<800vp 判定）：节点格单列 + 名称换行；宽容器多列 + ellipsis
  narrow: boolean = false;
  // 窗口宽（节点绑定半模态已停用，窗口级对话框不消费此值；保留属性兼容宿主传参）
  pageW: number = 0;
  // 详情半模态内取消成功后 → 宿主失效缓存 + 重取
  onChanged: () => void = (): void => {};
  // 「进入任务群」回调（任务详情半模态的 roomId → chatroom）：本组件无导航栈，
  // 只透传最外层有 stack 的宿主（WfProjectPage / WorkflowBoard）注入的同形回调。
  onOpenRoom: (roomId: string) => void = (_roomId: string): void => {};
  // 自测量宽（vp；节点格列数判定：<BP_2COL 单列 / <BP_LG 双列 / ≥BP_LG 三列）
  @State selfW: number = 0;
  // 任务详情半模态（行点按弹出）：节点绑定半模态在 NavDestination 子树内会被框架立即关闭，
  // 改窗口级对话框；gate 实例保留仅取日志标签
  @State detailTaskId: string = '';
  private detailGate: SheetGate = new SheetGate('wf.topo.detail');
  // 对话框 id（openCustomDialog 返回值，closeCustomDialog 用；-1 = 未打开）
  private detailDialogId: number = -1;

  // 必须用箭头函数字段：本方法作为回调传给 .onAreaChange（帧内以函数指针调用，不绑 this）
  private onSelfArea = (_old: Area, now: Area): void => {
    this.selfW = areaWidthOf(now, this.selfW);
  };

  // 有效窄判定：宿主参数（contentW<800）或自测量宽 <800——宽屏并排模式下本列实际比窗口窄，
  // 按列宽而非窗口宽决定单列/换行（手机竖屏恒单列）
  private effNarrow(): boolean {
    if (this.narrow) {
      return true;
    }
    return this.selfW > 0 && this.selfW < BP_2COL;
  }

  // 节点格列数：窄单列；宽双列（平板）；≥BP_LG 三列（2in1/PC）
  private nodeCols(): number {
    if (this.effNarrow()) {
      return 1;
    }
    return this.selfW >= BP_LG ? 3 : 2;
  }

  private nodeCardW(): string {
    const c: number = this.nodeCols();
    if (c >= 3) {
      return '31%';
    }
    return c === 2 ? '48%' : '100%';
  }

  /** 任务详情行点按 → 半模态（弹窗化：原内联展开区产物卡+summary 同展多任务撑爆布局；
   * WfTaskDetailSheet 含完整 summary / 全部产物 / 状态转换审计 / 取消表单） */
  private openDetail(taskId: string): void {
    if (taskId.length === 0) {
      return;
    }
    this.detailTaskId = taskId;
    // 拓扑节测量宽口径（节点格列数同一 BP_LG 先例）；WfTaskDetailSheet 自带 DialogFrame
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.detailGate, this.selfW >= BP_LG, (): void => { this.detailSheetBuilder(); }
    )).then((id: number): void => {
      this.detailDialogId = id;
      SheetDiag.log('dlg-opened', `wf.topo.detail id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'wf.topo.detail');
    });
  }

  /** 任务分布：节点按精确状态计数（Map 保序 = Web statuses useMemo 同语义） */
  private statusCounts(): StatusCount[] {
    const m: Map<string, number> = new Map<string, number>();
    for (const n of this.ev.nodes) {
      const st: string = n.status.length > 0 ? n.status : 'unknown';
      m.set(st, (m.get(st) ?? 0) + 1);
    }
    const out: StatusCount[] = [];
    m.forEach((v: number, k: string): void => {
      const it: StatusCount = new StatusCount();
      it.status = k;
      it.count = v;
      out.push(it);
    });
    return out;
  }

  // 状态 Tag（antd.Tag 同款：边框 + 文字 = 状态色、透明底）
  @Builder
  statusTag(label: string, color: string) {
    Text(label)
      .fontSize(10)
      .fontColor(color)
      .backgroundColor(Color.Transparent)
      .border({ width: 1, color: color, radius: 4 })
      .padding({ left: 5, right: 5, top: 2, bottom: 2 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  @Builder
  secTitle(label: string) {
    Text(label)
      .fontSize(UiTokens.fsChip)
      .fontWeight(600)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .margin({ bottom: 6 })
  }

  // 任务详情行（弹窗化后无内联展开：整行点按弹 WfTaskDetailSheet 半模态）
  @Builder
  taskRow(d: TaskDetail) {
    Row({ space: 8 }) {
      Text(d.taskId)
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (d.assignedTo.length > 0) {
        Text(d.assignedTo)
          .fontSize(10)
          .fontColor($r('app.color.text_secondary'))
          .flexShrink(0)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      this.statusTag(wfStatusLabel(d.status), wfTaskStatusColor(d.status))
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: 6 })
    .onClick((): void => {
      this.openDetail(d.taskId);
    })
  }

  // 节点卡（name 12 Medium + id 10 mono + 状态 Tag；窄屏换行 / 宽屏 ellipsis）
  @Builder
  nodeCard(n: WfNode) {
    Row({ space: 8 }) {
      Column({ space: 0 }) {
        Text(mxidShort(wfNodeLabel(n)))
          .fontSize(UiTokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .width('100%')
          .maxLines(this.effNarrow() ? 2 : 1)
          .wordBreak(this.effNarrow() ? WordBreak.BREAK_ALL : WordBreak.NORMAL)
          .textOverflow({ overflow: this.effNarrow() ? TextOverflow.Clip : TextOverflow.Ellipsis })
        Text(n.id)
          .fontSize(10)
          .fontFamily('monospace')
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .maxLines(this.effNarrow() ? 2 : 1)
          .wordBreak(this.effNarrow() ? WordBreak.BREAK_ALL : WordBreak.NORMAL)
          .textOverflow({ overflow: this.effNarrow() ? TextOverflow.Clip : TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      this.statusTag(wfStatusLabel(n.status), wfTaskStatusColor(n.status))
    }
    .width(this.nodeCardW())
    .alignItems(VerticalAlign.Center)
    .padding({ left: 8, right: 8, top: 6, bottom: 6 })
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: 6 })
    .onClick((): void => {
      if (n.id.length > 0) {
        this.onNodeTap(n.id);
      }
    })
  }

  // 节点点按 → 复用宿主任务详情半模态（与 DAG 节点点按同一出口）
  onNodeTap: (id: string) => void = (): void => {};

  // 任务详情半模态内容（与宿主 / 看板同一 WfTaskDetailSheet 件）
  @Builder
  detailSheetBuilder() {
    WfTaskDetailSheet({
      conn: this.conn,
      ev: this.ev,
      taskId: this.detailTaskId,
      isDark: this.isDark,
      onClose: (): void => {
        if (this.detailDialogId >= 0) {
          void this.getUIContext().getPromptAction().closeCustomDialog(this.detailDialogId);
          this.detailDialogId = -1;
        }
      },
      onChange: (): void => {
        this.onChanged();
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
      if (this.statusCounts().length > 0) {
        Column({ space: 0 }) {
          this.secTitle(t($r('app.string.at_wf_topo_dist')))
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
            ForEach(this.statusCounts(), (sc: StatusCount): void => {
              Text(`${wfStatusLabel(sc.status)}: ${sc.count}`)
                .fontSize(UiTokens.fsChip)
                .fontColor(wfTaskStatusColor(sc.status))
                .backgroundColor(Color.Transparent)
                .border({ width: 1, color: wfTaskStatusColor(sc.status), radius: 4 })
                .padding({ left: 5, right: 5, top: 2, bottom: 2 })
            }, (sc: StatusCount, i: number): string => `dist:${i}:${sc.status}`)
          }
          .width('100%')
        }
        .width('100%')
        .margin({ top: 10 })
      }

      if (this.ev.taskDetails.length > 0) {
        Column({ space: 0 }) {
          this.secTitle(tf($r('app.string.at_wf_topo_details'), this.ev.taskDetails.length))
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
            ForEach(this.ev.taskDetails, (d: TaskDetail): void => {
              this.taskRow(d)
            }, (d: TaskDetail, i: number): string => `td:${i}:${d.taskId}`)
          }
          .width('100%')
        }
        .width('100%')
        .margin({ top: 10 })
      }

      Column({ space: 0 }) {
        this.secTitle(tf($r('app.string.at_wf_topo_nodes'), this.ev.nodes.length))
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
          ForEach(this.ev.nodes, (n: WfNode): void => {
            this.nodeCard(n)
          }, (n: WfNode, i: number): string => `node:${i}:${n.id}:${n.name}`)
        }
        .width('100%')
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAreaChange(this.onSelfArea)
  }
}
