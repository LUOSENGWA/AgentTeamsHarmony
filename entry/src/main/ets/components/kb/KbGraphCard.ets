/*
 * 知识库 · 图谱卡（1:1 对齐插件 kb/GraphCard.tsx + GraphCardSvg2d.tsx 的 2D 实现）：
 *   卡头 = 标题 + 「N 节点 · M 边」（窄屏隐藏）+ 图例（宽屏）+ 收起/展开；
 *   图体 = 信息行（聚焦退出 + 选中节点说明 / 默认操作提示）+ 缩放钮（+/−/复位）+
 *     簇块虚线框 + 簇内引用边（箭头止于 chip 外沿）+ 跨簇 hub 单线 +
 *     节点 chip（浅色填充 + 语义描边 + CJK 加权截断 + 选中/邻接/聚焦淡化）；
 *   选中面板 = KbGraphPanel（色点 / 类型徽标 / id / 打开 / 出入链）。
 * 渲染：原生 Canvas 画边与簇框，chip 用原生组件（文字清晰、命中即所见）；
 *   无 WebView、无 3D 引擎（插件 3D three.js 视图不移植）。
 * 交互（触屏映射）：点簇根=选中+簇聚焦；点普通节点=选中并打开；双击=聚焦邻域；
 *   点空白=清选中与聚焦；双指缩放；双向 Scroll 平移（原生无滚轮/Esc，写明）。
 * 取数：Agent 模式自取（fetchKbGraph）；团队聚合图归壳（silentPoll 退避依赖结果）。
 */
import { common } from '@kit.AbilityKit';
import { t, tf } from '../../services/I18n';
import { AtConnection, connLabel } from '../../services/ConnectionStore';
import { describeAtError } from '../../services/ConnectionService';
import { KbGraphData, KbMergedGraph, fetchKbGraph } from '../../services/AtKnowledge';
import { UiTokens } from '../../theme/UiTokens';
import { BP_2COL } from '../../theme/Breakpoints';
import { accentColor } from '../../theme/Accent';
import {
  KgNode, KgEdge, KgSource, KgChip, KgView,
  KB_FIRST_PAINT_NODES, kgIsVirtual, kgLayout, kgSectors, kgTruncate
} from './KbLayout2d';
import { kbErrLine } from './KbParts';
import { KbGraphPanel } from './KbGraphPanel';
import { showToast } from '../PromptUtil';

const GRAPH_H: number = 420;
const GRAPH_H_NARROW: number = 280;
const ZOOM_MIN: number = 0.25;
const ZOOM_MAX: number = 8;
const ZOOM_STEP: number = 1.18;
const PHASE2_DELAY_MS: number = 120;

// 三级语义色（插件 GraphCardShared.tsx：QwenPaw --graph-3d-*；值收口 color.json，深色自动生效）
const KB_ROOT_RES: Resource = $r('app.color.kb_graph_root');
const KB_DIRECT_RES: Resource = $r('app.color.kb_graph_direct');
const KB_FILE_RES: Resource = $r('app.color.kb_graph_file');
// 聚合图谱按 Agent 着色（插件 AGENT_PALETTE 逐字；值收口 color.json，深浅同值）
const KB_AGENT_RES: Resource[] = [
  $r('app.color.kb_agent_c1'), $r('app.color.kb_agent_c2'), $r('app.color.kb_agent_c3'),
  $r('app.color.kb_agent_c4'), $r('app.color.kb_agent_c5'), $r('app.color.kb_agent_c6'),
  $r('app.color.kb_agent_c7'), $r('app.color.kb_agent_c8')
];

class KbLegendEntry {
  key: string = '';
  label: string = '';
  color: ResourceColor = $r('app.color.line');
}

@Component
export struct KbGraphCard {
  @Prop conn: AtConnection | null = null;
  @Prop selAgent: string = '';
  @Prop @Watch('onGraphMode') graphMode: string = 'agent';
  @Prop mergedTeam: string = '';
  @Prop @Watch('onThemeChanged') isDark: boolean = false;
  @Prop gated: boolean = false;
  @Prop pageW: number = 0;
  @Prop @Watch('onMerged') merged: KbMergedGraph | null = null;
  @Prop @Watch('onMergedErr') mergedErr: string = '';
  @Prop mergedLoading: boolean = false;
  @Prop @Watch('onAgentSeq') agentSeq: number = 0;
  @Prop @Watch('onBundleSeq') bundleSeq: number = 0;
  @Prop @Watch('onPollSeq') pollSeq: number = 0;
  @Prop @Watch('onTeamSeq') teamSeq: number = 0;
  onOpenFile: (agent: string, path: string) => void = (): void => {};

  @State graphData: KbGraphData | null = null;
  @State graphErr: string = '';
  @State graphView: KgView | null = null;
  @State graphFocus: string = ''; // '' | 'sector:{id}' | 'node:{id}'
  @State graphLoadingState: boolean = false;
  @State selNode: string = '';
  @State graphVisible: boolean = true;
  @State zoom: number = 1;
  @State graphAreaW: number = 0;

  private pinchBase: number = 1;
  private canvasReady: boolean = false;
  private canvasCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private disposed: boolean = false;
  private layoutGen: number = 0;
  private layoutTimer: number = -1;
  // 选中邻接集 / 聚焦集（声明式 chip 与命令式 Canvas 共用同一份判定）
  private selNeighbors: Record<string, boolean> = {};
  private focusIds: Record<string, boolean> | null = null;
  // 视野自适应（插件 SVG viewBox 的首屏 fit；换数据/换模式/换团队时重算一次）
  private fitPending: boolean = true;

  aboutToAppear(): void {
    this.onBundleSeq();
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.cancelLayoutTask();
  }

  private cancelLayoutTask(): void {
    this.layoutGen = this.layoutGen + 1;
    if (this.layoutTimer >= 0) {
      clearTimeout(this.layoutTimer);
      this.layoutTimer = -1;
    }
  }

  onAgentSeq(): void {
    this.graphData = null;
    this.graphErr = '';
    this.graphView = null;
    this.graphFocus = '';
    this.focusIds = null;
    this.selNode = '';
    this.selNeighbors = {};
    this.graphLoadingState = false;
    this.fitPending = true;
    this.bundleLoad();
  }

  onBundleSeq(): void {
    if (this.gated) {
      this.graphData = null;
      this.graphErr = '';
      this.graphView = null;
      this.graphLoadingState = false;
      return;
    }
    this.bundleLoad();
  }

  onPollSeq(): void {
    const c: AtConnection | null = this.conn;
    if (c === null || this.selAgent === '') {
      return;
    }
    void this.loadGraph(c, this.selAgent, true);
  }

  onTeamSeq(): void {
    // 换聚合团队：重置选择 / 聚焦（视图保留到新数据，插件同口径）
    this.selNode = '';
    this.selNeighbors = {};
    this.graphFocus = '';
    this.focusIds = null;
    this.fitPending = true;
  }

  onGraphMode(): void {
    this.selNode = '';
    this.selNeighbors = {};
    this.graphFocus = '';
    this.focusIds = null;
    this.fitPending = true;
    // 两种模式都用当前数据重建（merged 数据已在则立即出图；空则空态等壳取数）
    this.rebuildGraphView();
  }

  onMerged(): void {
    if (this.merged !== null) {
      // 团队聚合数据到达（含 30s 静默刷新）：保留选中/聚焦，仅重排
      this.rebuildGraphView();
    }
  }

  onMergedErr(): void {
    if (this.mergedErr !== '') {
      this.graphView = null;
    }
  }

  onThemeChanged(): void {
    this.rgbCache = {};
    this.rebuildGraphView();
  }

  private bundleLoad(): void {
    const c: AtConnection | null = this.conn;
    if (c === null || this.selAgent === '' || this.gated) {
      return;
    }
    void this.loadGraph(c, this.selAgent, false);
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private errText(c: AtConnection | null, e: Error): string {
    if (c === null) {
      return String(e);
    }
    return describeAtError(connLabel(c), e instanceof Error ? e : new Error(String(e)));
  }

  private async loadGraph(c: AtConnection, agent: string, silent: boolean): Promise<void> {
    if (!silent) {
      this.graphLoadingState = true;
    }
    try {
      const g: KbGraphData = await fetchKbGraph(c, agent);
      if (this.disposed || agent !== this.selAgent) {
        return;
      }
      this.graphData = g;
      this.graphErr = '';
      // 静默刷新不清选中/聚焦（插件 loadAll 同口径）；选中节点消失由 commit 全量阶段清理
      this.graphLoadingState = false;
      this.rebuildGraphView();
    } catch (e) {
      if (this.disposed || agent !== this.selAgent) {
        return;
      }
      this.graphData = null;
      this.graphErr = this.errText(c, e as Error);
      this.graphView = null;
      this.graphLoadingState = false;
    }
  }

  // ---------- 数据源 / 聚焦 / 布局 ----------

  private currentGraphSource(): KgSource {
    const src: KgSource = new KgSource();
    if (this.graphMode === 'merged' && this.merged !== null) {
      for (const nd of this.merged.nodes) {
        const g: KgNode = new KgNode();
        g.id = nd.id;
        g.name = nd.name;
        g.category = nd.category;
        g.virtual = nd.virtual;
        g.resolved = nd.resolved;
        g.description = nd.description;
        const i: number = nd.id.indexOf('::');
        if (i >= 0) {
          g.agent = nd.id.substring(0, i);
        }
        src.nodes.push(g);
      }
      src.agents = this.merged.agents.slice();
      for (const e of this.merged.edges) {
        const ge: KgEdge = new KgEdge();
        ge.source = e.source;
        ge.target = e.target;
        ge.target_anchor = e.target_anchor;
        src.edges.push(ge);
      }
    } else if (this.graphMode === 'agent' && this.graphData !== null) {
      for (const nd of this.graphData.nodes) {
        const g: KgNode = new KgNode();
        g.id = nd.id;
        g.name = nd.name;
        g.category = nd.category;
        g.virtual = nd.virtual;
        g.resolved = nd.resolved;
        g.description = nd.description;
        src.nodes.push(g);
      }
      for (const e of this.graphData.edges) {
        const ge: KgEdge = new KgEdge();
        ge.source = e.source;
        ge.target = e.target;
        ge.target_anchor = e.target_anchor;
        src.edges.push(ge);
      }
    }
    return src;
  }

  private fullNodes(): KgNode[] {
    return this.currentGraphSource().nodes;
  }

  private fullEdges(): KgEdge[] {
    return this.currentGraphSource().edges;
  }

  private nodeOf(id: string): KgNode | null {
    if (id === '') {
      return null;
    }
    for (const nd of this.currentGraphSource().nodes) {
      if (nd.id === id) {
        return nd;
      }
    }
    return null;
  }

  private rebuildGraphView(): void {
    if (this.disposed) {
      return;
    }
    const src: KgSource = this.currentGraphSource();
    const total: number = src.nodes.length;
    const limited: boolean = total > KB_FIRST_PAINT_NODES;
    this.cancelLayoutTask();
    const gen: number = this.layoutGen;
    this.layoutTimer = setTimeout((): void => {
      this.layoutTimer = -1;
      if (this.disposed || gen !== this.layoutGen) {
        return;
      }
      this.commitGraphView(src, limited ? KB_FIRST_PAINT_NODES : 0);
      if (limited) {
        this.layoutTimer = setTimeout((): void => {
          this.layoutTimer = -1;
          if (this.disposed || gen !== this.layoutGen) {
            return;
          }
          this.commitGraphView(src, 0);
        }, PHASE2_DELAY_MS);
      }
    }, 0);
  }

  private commitGraphView(src: KgSource, limit: number): void {
    this.graphView = kgLayout(src.nodes, src.edges, src.agents, limit);
    if (limit === 0 && this.fitPending) {
      this.applyFit();
      this.fitPending = false;
    }
    // 全量阶段：选中节点已不在新数据里 → 清选中/聚焦（插件 GraphCard 同语义）
    if (limit === 0 && this.selNode !== '' && this.nodeOf(this.selNode) === null) {
      this.selNode = '';
      this.selNeighbors = {};
      this.graphFocus = '';
      this.focusIds = null;
    } else if (this.selNode !== '') {
      this.selNeighbors = this.neighborSet(this.selNode);
    }
    this.drawGraphCanvas();
  }

  /** 首屏 fit（插件 viewBox 自适应）：按容器宽/图高把整图缩进视野，只做一次。 */
  private applyFit(): void {
    const v: KgView | null = this.graphView;
    if (v === null || v.totalW <= 0 || this.graphAreaW <= 0) {
      return;
    }
    const zx: number = (this.graphAreaW - 8) / v.totalW;
    const zy: number = (this.graphHeight() - 8) / v.totalH;
    this.zoom = this.clampZoom(Math.min(zx, zy, 1));
  }

  private neighborSet(id: string): Record<string, boolean> {
    const out: Record<string, boolean> = {};
    if (id === '') {
      return out;
    }
    for (const e of this.currentGraphSource().edges) {
      if (e.source === id) {
        out[e.target] = true;
      }
      if (e.target === id) {
        out[e.source] = true;
      }
    }
    return out;
  }

  private markSelection(id: string): void {
    this.selNode = id;
    this.selNeighbors = this.neighborSet(id);
    this.drawGraphCanvas();
  }

  private focusSector(id: string): void {
    const src: KgSource = this.currentGraphSource();
    const ids: Record<string, boolean> = {};
    for (const sec of kgSectors(src.nodes, src.edges, src.agents)) {
      if (sec.hub.id === id) {
        for (const m of sec.members) {
          ids[m.id] = true;
        }
        break;
      }
    }
    if (Object.keys(ids).length === 0) {
      ids[id] = true;
    }
    this.graphFocus = `sector:${id}`;
    this.focusIds = ids;
    this.zoom = 1;
    this.drawGraphCanvas();
  }

  private focusNode(id: string): void {
    const ids: Record<string, boolean> = {};
    ids[id] = true;
    const nb: Record<string, boolean> = this.neighborSet(id);
    for (const k of Object.keys(nb)) {
      ids[k] = true;
    }
    this.graphFocus = `node:${id}`;
    this.focusIds = ids;
    this.zoom = 1;
    this.drawGraphCanvas();
  }

  private clearFocus(): void {
    this.graphFocus = '';
    this.focusIds = null;
    this.zoom = 1;
    this.drawGraphCanvas();
  }

  private clearAll(): void {
    this.markSelection('');
    this.clearFocus();
  }

  private focusName(): string {
    const sep: number = this.graphFocus.indexOf(':');
    if (sep < 0) {
      return '';
    }
    const id: string = this.graphFocus.substring(sep + 1);
    const nd: KgNode | null = this.nodeOf(id);
    return nd === null ? id : nd.name;
  }

  private infoText(): string {
    const nd: KgNode | null = this.nodeOf(this.selNode);
    if (nd !== null) {
      return nd.description !== '' ? `${nd.name} — ${nd.description}` : nd.name;
    }
    return t($r('app.string.at_knowledge_2d_tip'));
  }

  private openSelectedNode(): void {
    const nd: KgNode | null = this.nodeOf(this.selNode);
    if (nd === null) {
      this.markSelection('');
      return;
    }
    if (kgIsVirtual(nd)) {
      this.toast(t($r('app.string.at_knowledge_virtual_root')));
      return;
    }
    if (!nd.resolved) {
      this.toast(t($r('app.string.at_knowledge_unresolved')));
      return;
    }
    if (this.graphMode === 'merged') {
      const i: number = nd.id.indexOf('::');
      if (i < 0) {
        this.toast(t($r('app.string.at_knowledge_node_no_path')));
        return;
      }
      this.onOpenFile(nd.id.substring(0, i), nd.id.substring(i + 2));
    } else {
      if (nd.id === '') {
        this.toast(t($r('app.string.at_knowledge_node_no_path')));
        return;
      }
      this.onOpenFile(this.selAgent, nd.id);
    }
  }

  // ---------- chip 取色 / 判别 ----------

  private chipRes(chip: KgChip): Resource {
    if (this.graphMode === 'merged' && chip.agentIdx >= 0) {
      return KB_AGENT_RES[chip.agentIdx % KB_AGENT_RES.length];
    }
    if (chip.isHub || chip.depth === 0) {
      return KB_ROOT_RES;
    }
    if (chip.depth === 1) {
      return KB_DIRECT_RES;
    }
    return KB_FILE_RES;
  }

  private chipFill(chip: KgChip): string {
    const alpha: number = this.selNode === chip.nodeId ? 0.32 : (chip.isHub ? 0.22 : 0.13);
    return this.rgbaOf(this.chipRes(chip), alpha);
  }

  private chipDim(chip: KgChip): boolean {
    if (this.selNode === '') {
      return false;
    }
    return chip.nodeId !== this.selNode && this.selNeighbors[chip.nodeId] !== true;
  }

  private chipFocusAlpha(chip: KgChip): number {
    const ids: Record<string, boolean> | null = this.focusIds;
    if (ids === null) {
      return 1;
    }
    return ids[chip.nodeId] === true ? 1 : 0.1;
  }

  private chipOpacity(chip: KgChip): number {
    const dim: boolean = this.chipDim(chip);
    return dim ? 0.24 : this.chipFocusAlpha(chip);
  }

  private chipLabel(chip: KgChip): string {
    return kgTruncate(chip.label, chip.w - 14);
  }

  private isDirectChip(chip: KgChip): boolean {
    return !chip.isHub && chip.depth === 1;
  }

  private legendEntries(): KbLegendEntry[] {
    const out: KbLegendEntry[] = [];
    if (this.graphMode === 'merged' && this.merged !== null) {
      for (let i = 0; i < this.merged.agents.length; i++) {
        const e: KbLegendEntry = new KbLegendEntry();
        e.key = this.merged.agents[i];
        e.label = this.merged.agents[i];
        e.color = KB_AGENT_RES[i % KB_AGENT_RES.length];
        out.push(e);
      }
      return out;
    }
    const root: KbLegendEntry = new KbLegendEntry();
    root.key = 'root';
    root.label = t($r('app.string.at_knowledge_legend_category'));
    root.color = KB_ROOT_RES;
    out.push(root);
    const direct: KbLegendEntry = new KbLegendEntry();
    direct.key = 'direct';
    direct.label = t($r('app.string.at_knowledge_legend_adjacent'));
    direct.color = KB_DIRECT_RES;
    out.push(direct);
    const file: KbLegendEntry = new KbLegendEntry();
    file.key = 'file';
    file.label = t($r('app.string.at_knowledge_legend_file'));
    file.color = KB_FILE_RES;
    out.push(file);
    return out;
  }

  private isNarrow(): boolean {
    return this.pageW > 0 && this.pageW < BP_2COL;
  }

  private graphHeight(): number {
    return this.isNarrow() ? GRAPH_H_NARROW : GRAPH_H;
  }

  private graphErrText(): string {
    return this.graphMode === 'merged' ? this.mergedErr : this.graphErr;
  }

  private isLoading(): boolean {
    return this.graphLoadingState || this.mergedLoading;
  }

  private graphEmpty(): boolean {
    return this.graphView === null || this.graphView.chips.length === 0;
  }

  private chipsOf(): KgChip[] {
    return this.graphView !== null ? this.graphView.chips : [];
  }

  // ---------- Canvas ----------

  // Canvas 绘制上下文不吃 $r：getColorSync 解析出已套主题的 ARGB 值 → "r,g,b"
  // （按资源 id 缓存；深浅切换在 onThemeChanged 清空重建）
  private rgbCache: Record<string, string> = {};

  private rgbOf(res: Resource): string {
    const key: string = res.id.toString();
    const hit: string | undefined = this.rgbCache[key];
    if (hit !== undefined) {
      return hit;
    }
    const host: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const argb: number = host.resourceManager.getColorSync(res.id);
    const out: string = `${(argb >> 16) & 0xff},${(argb >> 8) & 0xff},${argb & 0xff}`;
    this.rgbCache[key] = out;
    return out;
  }

  private rgbaOf(res: Resource, alpha: number): string {
    return `rgba(${this.rgbOf(res)},${alpha})`;
  }

  private drawGraphCanvas(): void {
    const view: KgView | null = this.graphView;
    if (view === null || !this.canvasReady) {
      return;
    }
    const ctx: CanvasRenderingContext2D = this.canvasCtx;
    ctx.clearRect(0, 0, view.totalW, view.totalH);
    const chipOf: Record<string, KgChip> = {};
    for (const c of view.chips) {
      chipOf[c.nodeId] = c;
    }
    // 簇块虚线框（填充 + 描边都取 hub 语义色）
    ctx.lineWidth = 1;
    ctx.setLineDash([4, 5]);
    for (const b of view.blocks) {
      const hub: KgChip | undefined = chipOf[b.hubId];
      const res: Resource = hub !== undefined ? this.chipRes(hub) : KB_FILE_RES;
      ctx.fillStyle = this.rgbaOf(res, 0.045);
      ctx.strokeStyle = this.rgbaOf(res, 0.3);
      ctx.fillRect(b.minX, b.minY, b.w, b.h);
      ctx.strokeRect(b.minX, b.minY, b.w, b.h);
    }
    ctx.setLineDash([]);
    const lineRgb: string = this.rgbOf($r('app.color.line'));
    const seenCross: Record<string, boolean> = {};
    for (const l of view.lines) {
      const sa: string = view.sectorOf[l.srcId] !== undefined ? view.sectorOf[l.srcId] : l.srcId;
      const sb: string = view.sectorOf[l.tgtId] !== undefined ? view.sectorOf[l.tgtId] : l.tgtId;
      const cross: boolean = sa !== sb;
      const active: boolean = this.selNode !== '' && (l.srcId === this.selNode || l.tgtId === this.selNode);
      const dim: boolean = this.selNode !== '' && !active;
      const ids: Record<string, boolean> | null = this.focusIds;
      const fdim: number = ids === null ? 1 : ((ids[l.srcId] === true && ids[l.tgtId] === true) ? 1 : 0.12);
      if (cross) {
        const key: string = sa < sb ? `${sa}|${sb}` : `${sb}|${sa}`;
        if (seenCross[key] === true) {
          continue;
        }
        seenCross[key] = true;
        const ca: KgChip | undefined = chipOf[sa];
        const cb: KgChip | undefined = chipOf[sb];
        if (ca === undefined || cb === undefined) {
          continue;
        }
        ctx.strokeStyle = this.rgbaOf(this.chipRes(ca), 0.22 * fdim);
        ctx.lineWidth = 1.4;
        ctx.beginPath();
        ctx.moveTo(ca.x + ca.w / 2, ca.y + ca.h / 2);
        ctx.lineTo(cb.x + cb.w / 2, cb.y + cb.h / 2);
        ctx.stroke();
        continue;
      }
      const a: KgChip | undefined = chipOf[l.srcId];
      const b: KgChip | undefined = chipOf[l.tgtId];
      if (a === undefined || b === undefined) {
        continue;
      }
      const ax: number = a.x + a.w / 2;
      const ay: number = a.y + a.h / 2;
      const bx: number = b.x + b.w / 2;
      const by: number = b.y + b.h / 2;
      const dx: number = bx - ax;
      const dy: number = by - ay;
      const d: number = Math.max(Math.sqrt(dx * dx + dy * dy), 0.1);
      const ux: number = dx / d;
      const uy: number = dy / d;
      const tx: number = Math.abs(ux) > 1e-6 ? (b.w / 2 + 3) / Math.abs(ux) : Number.MAX_VALUE;
      const ty: number = Math.abs(uy) > 1e-6 ? (b.h / 2 + 3) / Math.abs(uy) : Number.MAX_VALUE;
      const tEnd: number = Math.min(tx, ty, d);
      const x2: number = bx - ux * tEnd;
      const y2: number = by - uy * tEnd;
      const stroke: string = active
        ? this.rgbaOf(KB_ROOT_RES, 0.9 * fdim)
        : `rgba(${lineRgb},${(dim ? 0.08 : 0.5) * fdim})`;
      ctx.strokeStyle = stroke;
      ctx.lineWidth = active ? 1.6 : 1;
      ctx.beginPath();
      ctx.moveTo(ax, ay);
      ctx.lineTo(x2, y2);
      ctx.stroke();
      // 箭头（止于 chip 外沿，不埋进 chip）
      ctx.fillStyle = stroke;
      const ah: number = 6;
      const aw: number = 2.5;
      const bx2: number = x2 - ux * ah;
      const by2: number = y2 - uy * ah;
      ctx.beginPath();
      ctx.moveTo(x2, y2);
      ctx.lineTo(bx2 - uy * aw, by2 + ux * aw);
      ctx.lineTo(bx2 + uy * aw, by2 - ux * aw);
      ctx.closePath();
      ctx.fill();
    }
  }

  private clampZoom(z: number): number {
    if (z < ZOOM_MIN) {
      return ZOOM_MIN;
    }
    if (z > ZOOM_MAX) {
      return ZOOM_MAX;
    }
    return z;
  }

  private zoomBy(factor: number): void {
    this.getUIContext().animateTo({ duration: 320, curve: Curve.EaseOut }, (): void => {
      this.zoom = this.clampZoom(this.zoom * factor);
    });
  }

  // ---------- UI ----------

  build() {
    Column() {
      Row() {
        Text(t($r('app.string.at_knowledge_graph_title')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.graphView !== null && !this.isNarrow()) {
          Text(tf($r('app.string.at_knowledge_graph_stats'),
            `${this.graphView.nodeCount}`, `${this.graphView.edgeCount}`))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 8 })
        }
        if (!this.isNarrow()) {
          this.legendItems()
        }
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(this.graphVisible
            ? t($r('app.string.common_collapse'))
            : t($r('app.string.at_knowledge_expand')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
        }
        .height(28)
        .padding({ left: 10, right: 10 })
        .borderRadius(14)
        .backgroundColor($r('app.color.card_bg'))
        .margin({ left: 8 })
        .onClick((): void => {
          this.graphVisible = !this.graphVisible;
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.graphVisible) {
        if (this.isNarrow()) {
          Row() {
            this.legendItems()
          }
          .width('100%')
          .margin({ top: 6 })
        }
        // 信息行 + 缩放钮（插件绝对定位缩放钮的原生等价：同一行右对齐）
        Row() {
          if (this.graphFocus !== '') {
            Button({ type: ButtonType.Normal, stateEffect: true }) {
              Text(tf($r('app.string.at_knowledge_focus_exit'), this.focusName()))
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_primary_strong'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 160 })
            }
            .height(28)
            .padding({ left: 10, right: 10 })
            .borderRadius(14)
            .backgroundColor($r('app.color.card_bg'))
            .onClick((): void => {
              this.clearFocus();
            })
          }
          Text(this.infoText())
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .margin({ left: this.graphFocus !== '' ? 8 : 0 })
          this.zoomButton('+', $r('app.string.at_knowledge_zoom_in'), 1 / ZOOM_STEP)
          this.zoomButton('−', $r('app.string.at_knowledge_zoom_out'), ZOOM_STEP)
          this.resetButton()
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 8 })
        if (this.graphEmpty() && this.isLoading() && this.graphErrText() === '') {
          Row() {
            LoadingProgress()
              .width(28)
              .height(28)
              .color(accentColor(this.isDark))
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .padding({ top: 40, bottom: 40 })
        } else if (this.graphEmpty()) {
          Column() {
            if (this.graphErrText() !== '') {
              kbErrLine(this.graphErrText())
            }
            Text(t($r('app.string.at_knowledge_graph_empty')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
          }
          .width('100%')
          .alignItems(HorizontalAlign.Center)
          .padding({ top: 40, bottom: 40 })
        } else {
          Scroll() {
            Scroll() {
              Stack() {
                Canvas(this.canvasCtx)
                  .width(this.graphView !== null ? this.graphView.totalW : 0)
                  .height(this.graphView !== null ? this.graphView.totalH : 0)
                  .onReady((): void => {
                    this.canvasReady = true;
                    this.drawGraphCanvas();
                  })
                ForEach(this.chipsOf(), (chip: KgChip): void => {
                  this.chipView(chip)
                }, (chip: KgChip): string => `${chip.nodeId}#${chip.w}`)
              }
              .width(this.graphView !== null ? this.graphView.totalW : 0)
              .height(this.graphView !== null ? this.graphView.totalH : 0)
              .alignContent(Alignment.TopStart)
              .scale({ x: this.zoom, y: this.zoom, centerX: 0, centerY: 0 })
            }
            .width(this.graphView !== null ? this.graphView.totalW * this.zoom : 0)
            .height(this.graphView !== null ? this.graphView.totalH * this.zoom : 0)
            .gesture(
              PinchGesture({ fingers: 2 })
                .onActionStart((): void => {
                  this.pinchBase = this.zoom;
                })
                .onActionUpdate((e: GestureEvent): void => {
                  this.zoom = this.clampZoom(this.pinchBase * e.scale);
                })
            )
            .onClick((): void => {
              this.clearAll();
            })
            .scrollable(ScrollDirection.Horizontal)
          }
          .scrollable(ScrollDirection.Vertical)
          .width('100%')
          .height(this.graphHeight())
          .align(Alignment.TopStart)
          .scrollBar(BarState.Auto)
          .edgeEffect(EdgeEffect.None)
          .onAreaChange((_old: Area, now: Area): void => {
            const w: number = typeof now.width === 'number' ? now.width as number : 0;
            if (w <= 0 || w === this.graphAreaW) {
              return;
            }
            this.graphAreaW = w;
            if (this.fitPending) {
              this.applyFit();
              this.fitPending = false;
            }
          })
        }
        // 选中面板
        if (this.selNode !== '' && this.nodeOf(this.selNode) !== null) {
          KbGraphPanel({
            selNode: this.nodeOf(this.selNode) as KgNode,
            nodes: this.fullNodes(),
            edges: this.fullEdges(),
            isDark: this.isDark,
            onPick: (id: string): void => {
              this.markSelection(id);
            },
            onOpenSelected: (): void => {
              this.openSelectedNode();
            }
          })
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
  }

  @Builder
  zoomButton(label: string, a11y: Resource, factor: number) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Text(label)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
    }
    .height(28)
    .width(30)
    .padding(0)
    .borderRadius(14)
    .backgroundColor($r('app.color.card_bg'))
    .margin({ left: 6 })
    .accessibilityText(a11y)
    .onClick((): void => {
      this.zoomBy(factor);
    })
  }

  @Builder
  resetButton() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Text('⟳')
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
    }
    .height(28)
    .width(30)
    .padding(0)
    .borderRadius(14)
    .backgroundColor($r('app.color.card_bg'))
    .margin({ left: 6 })
    .accessibilityText($r('app.string.at_knowledge_zoom_reset'))
    .onClick((): void => {
      this.clearFocus();
    })
  }

  @Builder
  legendItems() {
    Flex({ wrap: FlexWrap.Wrap, direction: FlexDirection.Row }) {
      ForEach(this.legendEntries(), (l: KbLegendEntry): void => {
        Row() {
          Row()
            .width(8)
            .height(8)
            .borderRadius(4)
            .backgroundColor(l.color)
          Text(l.label)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 3 })
            .maxLines(1)
            .constraintSize({ maxWidth: 90 })
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(VerticalAlign.Center)
        .margin({ right: 8 })
      }, (l: KbLegendEntry): string => l.key)
      if (this.graphMode !== 'merged') {
        Text(t($r('app.string.at_knowledge_legend_dir')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
    }
    .margin({ left: 10 })
  }

  @Builder
  chipView(chip: KgChip) {
    Row() {
      Text(this.chipLabel(chip))
        .fontSize(chip.isHub ? 11.5 : 11)
        .fontWeight(chip.isHub || this.isDirectChip(chip) ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.selNode === chip.nodeId ? KB_ROOT_RES : $r('app.color.text_primary_strong'))
        .maxLines(1)
        .textAlign(TextAlign.Center)
        .width('100%')
        .padding({ left: 6, right: 6 })
    }
    .width(chip.w)
    .height(chip.h)
    .borderRadius(chip.h / 2)
    .border({
      width: this.selNode === chip.nodeId ? 2 : (chip.isHub ? 1.4 : 1),
      color: this.selNode === chip.nodeId ? KB_ROOT_RES : this.chipRes(chip)
    })
    .backgroundColor(this.chipFill(chip))
    .opacity(this.chipOpacity(chip))
    .justifyContent(FlexAlign.Center)
    .position({ x: chip.x, y: chip.y })
    .gesture(this.chipGesture(chip))
  }

  private chipGesture(chip: KgChip): GestureType {
    if (chip.isHub) {
      return TapGesture({ count: 1 })
        .onAction((): void => {
          this.markSelection(chip.nodeId);
          this.focusSector(chip.nodeId);
        });
    }
    const single: TapGestureInterface = TapGesture({ count: 1 })
      .onAction((): void => {
        this.markSelection(chip.nodeId);
        this.openSelectedNode();
      });
    const double: TapGestureInterface = TapGesture({ count: 2 })
      .onAction((): void => {
        this.focusNode(chip.nodeId);
      });
    return GestureGroup(GestureMode.Exclusive, double, single);
  }
}
