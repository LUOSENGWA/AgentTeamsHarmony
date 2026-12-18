/*
 * 知识库 · 2D 图谱布局纯函数（1:1 对齐插件 src/kb/layout2d.ts）：
 *   簇 = 连通分量（聚合模式按 agent 字段）；hub = 簇内首个 virtual 根，否则最高度数；
 *   hub 横幅置块顶 + 成员网格（depth 升序 → name 升序）→ 块流式换行 → 视野自适应。
 * 常量与插件 KB2D 逐字一致（勿单端调参）。相对旧版 KnowledgeGraph2d 的修正
 * （旧实现已清理）：
 *   簇块包围盒补上视野偏移（旧版 Canvas 簇框与 chip 错位）、补 sectorOf/hubs
 *   （选中/聚焦淡化按簇判定）、导出 CJK 加权截断（chip 标签与插件同口径）。
 */

export const KB_FIRST_PAINT_NODES: number = 30; // 首屏子集上限（二阶段补齐）

const KB_CHIP_H: number = 26;
const KB_HUB_H: number = 34;
const KB_CHIP_PAD_X: number = 12;
const KB_FONT_W: number = 6.2;
const KB_FONT_W_CJK: number = 11;
const KB_MIN_W: number = 44;
const KB_MAX_W: number = 180;
const KB_GAP_X: number = 16;
const KB_GAP_Y: number = 14;
const KB_HUB_GAP_Y: number = 12;
const KB_BLOCK_GAP_X: number = 88;
const KB_BLOCK_GAP_Y: number = 72;
const KB_ROW_MAX_W: number = 1560;
const KB_PAD: number = 64;

export class KgNode {
  id: string = '';
  name: string = '';
  category: string = '';
  virtual: boolean = false;
  resolved: boolean = true;
  description: string = '';
  agent: string = '';
}

export class KgEdge {
  source: string = '';
  target: string = '';
  target_anchor: string = '';
}

export class KgSource {
  nodes: KgNode[] = [];
  edges: KgEdge[] = [];
  agents: string[] = [];
}

export class KgChip {
  nodeId: string = '';
  label: string = '';
  x: number = 0;
  y: number = 0;
  w: number = 0;
  h: number = 0;
  isHub: boolean = false;
  depth: number = 1;
  agent: string = '';
  agentIdx: number = -1;
}

export class KgEdgeLine {
  x1: number = 0;
  y1: number = 0;
  x2: number = 0;
  y2: number = 0;
  srcId: string = '';
  tgtId: string = '';
}

export class KgBlock {
  hubId: string = '';
  minX: number = 0;
  minY: number = 0;
  w: number = 0;
  h: number = 0;
}

export class KgLinkRef {
  id: string = '';
  anchor: string = '';
}

export class KgView {
  chips: KgChip[] = [];
  lines: KgEdgeLine[] = [];
  blocks: KgBlock[] = [];
  totalW: number = 0;
  totalH: number = 0;
  nodeCount: number = 0;
  edgeCount: number = 0;
  renderedCount: number = 0;
  // 节点 → 所属簇 hub（插件 ClusterLayout.sectorOf；选中/聚焦/跨簇边判定用）
  sectorOf: Record<string, string> = {};
  hubs: string[] = [];
}

export class KgSector {
  hub: KgNode = new KgNode();
  members: KgNode[] = [];
}

class KgPlacedBlock {
  hub: KgNode = new KgNode();
  members: KgNode[] = [];
  w: number = 0;
  h: number = 0;
  hubW: number = 0;
  cellW: number = 0;
  cols: number = 0;
}

function kbCodeIsCjk(code: number): boolean {
  return (code >= 0x2e80 && code <= 0x9fff) || (code >= 0xf900 && code <= 0xfaff)
    || (code >= 0xff00 && code <= 0xffef) || (code >= 0x3000 && code <= 0x303f);
}

export function kbTextWidthUnits(label: string): number {
  let units: number = 0;
  for (const ch of label) {
    units += kbCodeIsCjk(ch.charCodeAt(0)) ? KB_FONT_W_CJK : KB_FONT_W;
  }
  return units;
}

export function kbChipWidth(label: string): number {
  const w: number = Math.round(kbTextWidthUnits(label) + 2 * KB_CHIP_PAD_X);
  if (w < KB_MIN_W) {
    return KB_MIN_W;
  }
  if (w > KB_MAX_W) {
    return KB_MAX_W;
  }
  return w;
}

/** chip 标签按估宽截断（与 chipWidth 同一口径，CJK 不再溢出 rect）。 */
export function kgTruncate(label: string, maxW: number): string {
  let used: number = 0;
  let maxChars: number = 0;
  for (let i = 0; i < label.length; i++) {
    const cw: number = kbCodeIsCjk(label.charCodeAt(i)) ? KB_FONT_W_CJK : KB_FONT_W;
    if (used + cw > maxW) {
      break;
    }
    used += cw;
    maxChars = i + 1;
  }
  if (maxChars >= label.length) {
    return label;
  }
  const keep: number = Math.max(3, maxChars);
  if (keep >= label.length) {
    return label;
  }
  return label.substring(0, keep - 1) + '…';
}

function kbColsOf(m: number): number {
  if (m <= 1) {
    return 1;
  }
  if (m <= 3) {
    return 2;
  }
  if (m <= 8) {
    return 3;
  }
  if (m <= 15) {
    return 4;
  }
  if (m <= 24) {
    return 5;
  }
  return 6;
}

export function kgIsVirtual(nd: KgNode): boolean {
  return nd.virtual || nd.id.startsWith('virtual:');
}

function kgAdjOf(nodes: KgNode[], edges: KgEdge[]): string[][] {
  const n: number = nodes.length;
  const hasId: Record<string, boolean> = {};
  const idIdx: Record<string, number> = {};
  for (let i = 0; i < n; i++) {
    hasId[nodes[i].id] = true;
    idIdx[nodes[i].id] = i;
  }
  const adj: string[][] = [];
  for (let i = 0; i < n; i++) {
    adj.push([]);
  }
  for (const e of edges) {
    if (hasId[e.source] !== true || hasId[e.target] !== true || e.source === e.target) {
      continue;
    }
    adj[idIdx[e.source]].push(e.target);
    adj[idIdx[e.target]].push(e.source);
  }
  return adj;
}

function kgPickHub(members: KgNode[], deg: number[], idIdx: Record<string, number>): KgSector {
  const sec: KgSector = new KgSector();
  sec.members = members;
  let hub: KgNode = members[0];
  let found: boolean = false;
  for (const m of members) {
    if (kgIsVirtual(m)) {
      hub = m;
      found = true;
      break;
    }
  }
  if (!found) {
    let best: KgNode = members[0];
    for (const m of members) {
      const dBest: number = deg[idIdx[best.id]];
      const dCand: number = deg[idIdx[m.id]];
      const nameCmp: number = m.name.localeCompare(best.name);
      if (dCand > dBest
        || (dCand === dBest && nameCmp < 0)
        || (dCand === dBest && nameCmp === 0 && idIdx[m.id] < idIdx[best.id])) {
        best = m;
      }
    }
    hub = best;
  }
  sec.hub = hub;
  return sec;
}

// 扇区划分：聚合模式按 Agent（未归属挂末簇），否则连通分量；hub 规则同插件。
export function kgSectors(nodes: KgNode[], edges: KgEdge[], mergedAgents: string[]): KgSector[] {
  const n: number = nodes.length;
  if (n === 0) {
    return [];
  }
  const idIdx: Record<string, number> = {};
  for (let i = 0; i < n; i++) {
    idIdx[nodes[i].id] = i;
  }
  const adj: string[][] = kgAdjOf(nodes, edges);
  const deg: number[] = [];
  for (let i = 0; i < n; i++) {
    deg.push(adj[i].length);
  }
  const sectors: KgSector[] = [];
  if (mergedAgents.length > 0) {
    const bucketOf: Record<string, KgNode[]> = {};
    for (const a of mergedAgents) {
      bucketOf[a] = [];
    }
    const lastKey: string = mergedAgents[mergedAgents.length - 1];
    for (const nd of nodes) {
      const bucket: KgNode[] | undefined = bucketOf[nd.agent];
      if (bucket === undefined) {
        if (lastKey !== '') {
          bucketOf[lastKey].push(nd);
        }
      } else {
        bucket.push(nd);
      }
    }
    for (const a of mergedAgents) {
      const members: KgNode[] = bucketOf[a];
      if (members.length === 0) {
        continue;
      }
      sectors.push(kgPickHub(members, deg, idIdx));
    }
  } else {
    const comp: number[] = [];
    for (let i = 0; i < n; i++) {
      comp.push(-1);
    }
    const compMembers: KgNode[][] = [];
    for (let s = 0; s < n; s++) {
      if (comp[s] !== -1) {
        continue;
      }
      const ci: number = compMembers.length;
      const queue: number[] = [s];
      comp[s] = ci;
      compMembers.push([]);
      compMembers[ci].push(nodes[s]);
      let head: number = 0;
      while (head < queue.length) {
        const u: number = queue[head];
        head += 1;
        for (const v of adj[u]) {
          const vi: number = idIdx[v];
          if (comp[vi] === -1) {
            comp[vi] = ci;
            queue.push(vi);
            compMembers[ci].push(nodes[vi]);
          }
        }
      }
    }
    for (const members of compMembers) {
      sectors.push(kgPickHub(members, deg, idIdx));
    }
  }
  if (sectors.length === 0) {
    const solo: KgSector = new KgSector();
    solo.hub = nodes[0];
    solo.members = [nodes[0]];
    sectors.push(solo);
  }
  return sectors;
}

// 文件路径第二段（parts.length >= 3 取 parts[1]，否则 top；空段过滤）
export function kbPathSeg2(path: string): string {
  const parts: string[] = [];
  for (const seg of path.split('/')) {
    if (seg !== '') {
      parts.push(seg);
    }
  }
  if (parts.length >= 3) {
    return parts[1] !== '' ? parts[1] : 'other';
  }
  return 'top';
}

function kgFirstPaintSubset(nodes: KgNode[], edges: KgEdge[], limit: number): Record<string, boolean> {
  const keep: Record<string, boolean> = {};
  const idIdx: Record<string, number> = {};
  for (let i = 0; i < nodes.length; i++) {
    idIdx[nodes[i].id] = i;
  }
  const adj: string[][] = kgAdjOf(nodes, edges);
  const virtuals: KgNode[] = [];
  const rest: KgNode[] = [];
  for (const nd of nodes) {
    if (kgIsVirtual(nd)) {
      virtuals.push(nd);
    } else {
      rest.push(nd);
    }
  }
  const degOf = (nd: KgNode): number => adj[idIdx[nd.id]].length;
  rest.sort((x: KgNode, y: KgNode): number => {
    const d: number = degOf(y) - degOf(x);
    if (d !== 0) {
      return d;
    }
    const nm: number = x.name.localeCompare(y.name);
    if (nm !== 0) {
      return nm;
    }
    return idIdx[x.id] - idIdx[y.id];
  });
  const cap: number = Math.max(0, limit - virtuals.length);
  for (const nd of virtuals) {
    keep[nd.id] = true;
  }
  for (let i = 0; i < rest.length && i < cap; i++) {
    keep[rest[i].id] = true;
  }
  return keep;
}

// 完整 2D 布局：limit > 0 且超限时只布局首屏子集（renderedCount < nodeCount）
export function kgLayout(nodes: KgNode[], edges: KgEdge[], mergedAgents: string[],
  limit: number = 0): KgView {
  const view: KgView = new KgView();
  const n: number = nodes.length;
  view.nodeCount = n;
  view.edgeCount = edges.length;
  if (n === 0) {
    view.totalW = 900;
    view.totalH = 420;
    return view;
  }
  let layoutNodes: KgNode[] = nodes;
  let layoutEdges: KgEdge[] = edges;
  if (limit > 0 && n > limit) {
    const keep: Record<string, boolean> = kgFirstPaintSubset(nodes, edges, limit);
    layoutNodes = [];
    layoutEdges = [];
    for (const nd of nodes) {
      if (keep[nd.id] === true) {
        layoutNodes.push(nd);
      }
    }
    for (const e of edges) {
      if (keep[e.source] === true && keep[e.target] === true) {
        layoutEdges.push(e);
      }
    }
  }
  const ms: number = layoutNodes.length;
  const idIdx: Record<string, number> = {};
  for (let i = 0; i < ms; i++) {
    idIdx[layoutNodes[i].id] = i;
  }
  const adj: string[][] = kgAdjOf(layoutNodes, layoutEdges);
  const sectors: KgSector[] = kgSectors(layoutNodes, layoutEdges, mergedAgents);
  const hubIds: Record<string, boolean> = {};
  for (const sec of sectors) {
    hubIds[sec.hub.id] = true;
  }
  let agentIdxOf: Record<string, number> | null = null;
  if (mergedAgents.length > 0) {
    agentIdxOf = {};
    for (let i = 0; i < mergedAgents.length; i++) {
      agentIdxOf[mergedAgents[i]] = i;
    }
  }
  const sectorOf: Record<string, string> = {};
  for (const sec of sectors) {
    for (const m of sec.members) {
      sectorOf[m.id] = sec.hub.id;
    }
  }
  // 多源 BFS 深度（各扇区 hub 为源；未访问 → 1）
  const depth: number[] = [];
  for (let i = 0; i < ms; i++) {
    depth.push(-1);
  }
  const queue: number[] = [];
  for (const sec of sectors) {
    depth[idIdx[sec.hub.id]] = 0;
    queue.push(idIdx[sec.hub.id]);
  }
  let head: number = 0;
  while (head < queue.length) {
    const u: number = queue[head];
    head += 1;
    for (const v of adj[u]) {
      const vi: number = idIdx[v];
      if (depth[vi] === -1) {
        depth[vi] = depth[u] + 1;
        queue.push(vi);
      }
    }
  }
  for (let i = 0; i < ms; i++) {
    if (depth[i] === -1) {
      depth[i] = 1;
    }
  }
  // 逐扇区排块
  const placed: KgPlacedBlock[] = [];
  for (const sec of sectors) {
    const b: KgPlacedBlock = new KgPlacedBlock();
    b.hub = sec.hub;
    for (const m of sec.members) {
      if (m.id !== sec.hub.id) {
        b.members.push(m);
      }
    }
    b.members.sort((x: KgNode, y: KgNode): number => {
      const d: number = depth[idIdx[x.id]] - depth[idIdx[y.id]];
      if (d !== 0) {
        return d;
      }
      const nm: number = x.name.localeCompare(y.name);
      if (nm !== 0) {
        return nm;
      }
      return idIdx[x.id] - idIdx[y.id];
    });
    const m: number = b.members.length;
    b.cols = kbColsOf(m);
    const rows: number = Math.ceil(m / b.cols);
    let cellW: number = 0;
    for (const mnd of b.members) {
      cellW = Math.max(cellW, kbChipWidth(mnd.name));
    }
    b.cellW = cellW;
    b.hubW = kbChipWidth(sec.hub.name);
    const gridW: number = b.cols * cellW + (b.cols - 1) * KB_GAP_X;
    b.w = Math.max(gridW, b.hubW);
    b.h = KB_HUB_H + KB_HUB_GAP_Y + (rows > 0 ? rows * KB_CHIP_H + (rows - 1) * KB_GAP_Y : 0);
    placed.push(b);
  }
  // 行流式（行宽超 ROW_MAX_W 换行）
  const rowBlocks: KgPlacedBlock[][] = [];
  let curRow: KgPlacedBlock[] = [];
  let curRowW: number = 0;
  for (const b of placed) {
    const need: number = curRow.length === 0 ? b.w : curRowW + KB_BLOCK_GAP_X + b.w;
    if (curRow.length > 0 && need > KB_ROW_MAX_W) {
      rowBlocks.push(curRow);
      curRow = [b];
      curRowW = b.w;
    } else {
      curRow.push(b);
      curRowW = need;
    }
  }
  if (curRow.length > 0) {
    rowBlocks.push(curRow);
  }
  // 逐行落地：行内块顶对齐、整体居中；y 累计行高
  const pos: Record<string, number[]> = {};
  const size: Record<string, number[]> = {};
  let yAcc: number = 0;
  for (const row of rowBlocks) {
    let rowW: number = 0;
    for (const b of row) {
      rowW += b.w;
    }
    rowW += (row.length - 1) * KB_BLOCK_GAP_X;
    let x: number = -rowW / 2;
    const yTop: number = yAcc;
    let maxH: number = 0;
    for (const b of row) {
      maxH = Math.max(maxH, b.h);
    }
    yAcc += maxH + KB_BLOCK_GAP_Y;
    for (const b of row) {
      const cx: number = x + b.w / 2;
      const hubY: number = yTop + KB_HUB_H / 2;
      pos[b.hub.id] = [cx, hubY];
      size[b.hub.id] = [b.hubW, KB_HUB_H];
      const cols: number = b.cols;
      const gridW: number = cols * b.cellW + (cols - 1) * KB_GAP_X;
      const gridX0: number = x + (b.w - gridW) / 2;
      const gridY0: number = yTop + KB_HUB_H + KB_HUB_GAP_Y;
      for (let k = 0; k < b.members.length; k++) {
        const r: number = Math.floor(k / cols);
        const c: number = k % cols;
        const nd: KgNode = b.members[k];
        const px: number = gridX0 + c * (b.cellW + KB_GAP_X) + b.cellW / 2;
        const py: number = gridY0 + r * (KB_CHIP_H + KB_GAP_Y) + KB_CHIP_H / 2;
        pos[nd.id] = [px, py];
        size[nd.id] = [kbChipWidth(nd.name), KB_CHIP_H];
      }
      x += b.w + KB_BLOCK_GAP_X;
    }
  }
  // 簇块包围盒（外扩 8；坐标补视野偏移，Canvas 与 chip 同一坐标系）
  let minX: number = Number.MAX_VALUE;
  let minY: number = Number.MAX_VALUE;
  let maxX: number = -Number.MAX_VALUE;
  let maxY: number = -Number.MAX_VALUE;
  const rawBlocks: KgBlock[] = [];
  for (const b of placed) {
    const hb: number[] = pos[b.hub.id];
    const blk: KgBlock = new KgBlock();
    blk.hubId = b.hub.id;
    blk.minX = hb[0] - b.w / 2;
    blk.minY = hb[1] - KB_HUB_H / 2 - 8;
    blk.w = b.w + 16;
    blk.h = b.h + 16;
    rawBlocks.push(blk);
    minX = Math.min(minX, blk.minX);
    minY = Math.min(minY, blk.minY);
    maxX = Math.max(maxX, blk.minX + blk.w);
    maxY = Math.max(maxY, blk.minY + blk.h);
  }
  if (rawBlocks.length === 0) {
    minX = -450;
    minY = -210;
    maxX = 450;
    maxY = 210;
  }
  const ox: number = -(minX - KB_PAD);
  const oy: number = -(minY - KB_PAD);
  view.totalW = maxX - minX + KB_PAD * 2;
  view.totalH = maxY - minY + KB_PAD * 2;
  for (const blk of rawBlocks) {
    const shifted: KgBlock = new KgBlock();
    shifted.hubId = blk.hubId;
    shifted.minX = blk.minX + ox;
    shifted.minY = blk.minY + oy;
    shifted.w = blk.w;
    shifted.h = blk.h;
    view.blocks.push(shifted);
  }
  for (const nd of layoutNodes) {
    const p: number[] | undefined = pos[nd.id];
    if (p === undefined) {
      continue;
    }
    const s: number[] | undefined = size[nd.id];
    if (s === undefined) {
      continue;
    }
    const chip: KgChip = new KgChip();
    chip.nodeId = nd.id;
    chip.label = nd.name;
    chip.x = p[0] + ox - s[0] / 2;
    chip.y = p[1] + oy - s[1] / 2;
    chip.w = s[0];
    chip.h = s[1];
    chip.isHub = hubIds[nd.id] === true;
    chip.depth = depth[idIdx[nd.id]];
    chip.agent = nd.agent;
    if (agentIdxOf !== null) {
      const ai: number | undefined = agentIdxOf[nd.agent];
      chip.agentIdx = ai === undefined ? -1 : ai;
    }
    view.chips.push(chip);
  }
  view.renderedCount = layoutNodes.length;
  for (const key of Object.keys(sectorOf)) {
    view.sectorOf[key] = sectorOf[key];
  }
  for (const sec of sectors) {
    view.hubs.push(sec.hub.id);
  }
  for (const e of layoutEdges) {
    const a: number[] | undefined = pos[e.source];
    const b2: number[] | undefined = pos[e.target];
    if (a === undefined || b2 === undefined || e.source === e.target) {
      continue;
    }
    const line: KgEdgeLine = new KgEdgeLine();
    line.x1 = a[0] + ox;
    line.y1 = a[1] + oy;
    line.x2 = b2[0] + ox;
    line.y2 = b2[1] + oy;
    line.srcId = e.source;
    line.tgtId = e.target;
    view.lines.push(line);
  }
  return view;
}

export function kgLastSegment(path: string): string {
  const i: number = path.lastIndexOf('/');
  if (i < 0 || i === path.length - 1) {
    return path;
  }
  return path.substring(i + 1);
}

/** 文件大小（插件 util.formatSize 口径：0/空 → ''，无空格）。 */
export function kgFmtSize(bytes: number): string {
  const n: number = bytes > 0 ? bytes : 0;
  if (n === 0) {
    return '';
  }
  if (n < 1024) {
    return `${n}B`;
  }
  if (n < 1024 * 1024) {
    return `${(n / 1024).toFixed(1)}KB`;
  }
  return `${(n / 1024 / 1024).toFixed(1)}MB`;
}

/** 日期+时间（YYYY-MM-DD HH:mm）。 */
export function kgFmtDateTime(ms: number): string {
  if (ms <= 0) {
    return '';
  }
  const d: Date = new Date(ms);
  const p2 = (v: number): string => v < 10 ? `0${v}` : `${v}`;
  return `${d.getFullYear()}-${p2(d.getMonth() + 1)}-${p2(d.getDate())} ${p2(d.getHours())}:${p2(d.getMinutes())}`;
}

/** 短日期 MM-DD（插件 formatDateShort）。 */
export function kgFmtDateShort(ms: number): string {
  if (ms <= 0) {
    return '';
  }
  const d: Date = new Date(ms);
  const p2 = (v: number): string => v < 10 ? `0${v}` : `${v}`;
  return `${p2(d.getMonth() + 1)}-${p2(d.getDate())}`;
}

/** 短时刻 HH:mm（插件 formatTimeShort）。 */
export function kgFmtTimeShort(ms: number): string {
  if (ms <= 0) {
    return '';
  }
  const d: Date = new Date(ms);
  const p2 = (v: number): string => v < 10 ? `0${v}` : `${v}`;
  return `${p2(d.getHours())}:${p2(d.getMinutes())}`;
}
