/*
 * 本地插件 · 知识库域 · 图谱计算与 TTL 缓存门
 * ReMe 图谱模型（digest 三虚拟分类根 + wikilink/inlink 边）+
 * tree/graph/file 三路内存短 TTL 门（source:"controller" 不缓存）。
 */
import { AtConnection } from '../../ConnectionStore';
import { strOf } from '../../JsonUtil';
import {
  BUCKETS,
  BatchResult,
  CacheSlot,
  KB_GRAPH_FILE_CAP,
  KB_MAX_GRAPH_FILES,
  KbTokenBase,
  RenameTarget,
  TTL_FILE_MS,
  TTL_GRAPH_MS,
  TTL_TREE_MS
} from './kbTypes';
import { kbContainerName, rsplitLast, splitLines } from './kbUtil';
import { kbRequireToken } from './kbCtl';
import { kbFilesBatchRead } from './kbWsf';
import { kbFileCompute, kbTreeCompute } from './kbCompute';

// 内存短 TTL 门（插件 _store_kb 同款语义；source:"controller" 载荷不缓存）
let treeCache: Record<string, CacheSlot> = {};
let graphCache: Record<string, CacheSlot> = {};
let fileCache: Record<string, CacheSlot> = {};
// 账号/连接代际号：resetKbGraphCaches 递增；旧代际在途结果不得回写缓存
let kbGraphGen: number = 0;

export function resetKbGraphCaches(): void {
  kbGraphGen++;
  treeCache = {};
  graphCache = {};
  fileCache = {};
}

// 图谱分类判定（kb_cat_of 移植；纯函数，kbGraphCompute 使用）
function kbCatOf(p: string): string {
  if (p.startsWith('digest/wiki/')) {
    return 'digest/wiki';
  }
  if (p.startsWith('digest/personal/')) {
    return 'digest/personal';
  }
  if (p.startsWith('digest/procedure/')) {
    return 'digest/procedure';
  }
  if (p.startsWith('digest/')) {
    return 'digest/other';
  }
  if (p.startsWith('memory/')) {
    return 'memory';
  }
  const profileList: string[] = ['MEMORY.md', 'SOUL.md', 'AGENTS.md', 'TEAMS.md', 'PROFILE.md', 'HEARTBEAT.md', 'BOOTSTRAP.md'];
  if (profileList.indexOf(p) >= 0) {
    return 'profile';
  }
  return 'other';
}

// 图边去重追加（seenEdges/edges 由 kbGraphCompute 传入；ArkTS 禁嵌套函数）
function kbAddEdge(edges: Record<string, string>[], seenEdges: Record<string, number>,
  s: string, t: string, anchor: string): void {
  const key: string = `${s}\u0000${t}\u0000${anchor}`;
  if (seenEdges[key] !== undefined) {
    return;
  }
  seenEdges[key] = 1;
  const e: Record<string, string> = { 'source': s, 'target': t };
  if (anchor.length > 0) {
    e['target_anchor'] = anchor;
  }
  edges.push(e);
}

// wikilink 首尾成对引号剥离（kb_strip_quotes 移植；纯函数）
function kbStripQuotes(t: string): string {
  let s: string = t;
  while (s.length > 0 && (s.charAt(0) === '`' || s.charAt(0) === "'" || s.charAt(0) === '"')) {
    s = s.slice(1);
  }
  while (s.length > 0 && (s.charAt(s.length - 1) === '`' || s.charAt(s.length - 1) === "'" || s.charAt(s.length - 1) === '"')) {
    s = s.slice(0, -1);
  }
  return s;
}

// _kb_graph_compute 移植：ReMe 图谱模型（digest 三虚拟分类根 + wikilink/inlink 边）
async function kbGraphCompute(conn: AtConnection, agent: string): Promise<Record<string, Object>> {
  const tree: Record<string, Object> = await kbTreeCached(conn, agent);
  const filesRaw: Object = tree['files'];
  const files: Record<string, Object>[] = Array.isArray(filesRaw) ? filesRaw as Record<string, Object>[] : [];
  const mdFiles: string[] = [];
  for (const f of files) {
    const p: string = strOf(f, 'path', '');
    if (p.toLowerCase().endsWith('.md') &&
      (p.startsWith('memory/') || p.startsWith('digest/') || p.indexOf('/') < 0)) {
      mdFiles.push(p);
      if (mdFiles.length >= KB_MAX_GRAPH_FILES) {
        break;
      }
    }
  }

  const existing: Record<string, string> = {};
  for (const p of mdFiles) {
    existing[p] = kbCatOf(p);
  }
  // 归一：target（可能缺 .md / 带 .md / 带尾斜杠）→ 现有文件路径
  const normMap: Record<string, string> = {};
  for (const p of mdFiles) {
    normMap[p] = p;
    if (p.toLowerCase().endsWith('.md')) {
      normMap[p.slice(0, -3)] = p;
    }
    const tail: string = rsplitLast(p);
    if (normMap[tail] === undefined) {
      normMap[tail] = p;
    }
    if (tail.toLowerCase().endsWith('.md') && normMap[tail.slice(0, -3)] === undefined) {
      normMap[tail.slice(0, -3)] = p;
    }
  }

  const nodes: Record<string, Record<string, Object>> = {};
  for (const p of mdFiles) {
    nodes[p] = {
      'id': p,
      'name': rsplitLast(p),
      'category': existing[p],
      'virtual': false,
      'resolved': true,
      'path': p
    };
  }
  const edges: Record<string, string>[] = [];
  const seenEdges: Record<string, number> = {};

  // 虚拟分类根（非空才生成）；无 digest 分桶（旧布局）时 MEMORY.md 挂 depth-1 memory 文件
  for (const b of BUCKETS) {
    let any: boolean = false;
    for (const p of mdFiles) {
      if (p.startsWith(`digest/${b}/`)) {
        any = true;
        break;
      }
    }
    if (any) {
      nodes[`virtual:${b}`] = {
        'id': `virtual:${b}`,
        'name': b,
        'category': `digest/${b}`,
        'virtual': true
      };
    }
  }
  for (const p of mdFiles) {
    if (p.startsWith('digest/') && p.split('/').length - 1 >= 2) {
      const first: string = p.split('/')[1];
      if (BUCKETS.indexOf(first) >= 0) {
        kbAddEdge(edges, seenEdges, `virtual:${first}`, p, '');
      }
    }
  }
  let hasDigestBucket: boolean = false;
  for (const b of BUCKETS) {
    for (const p of mdFiles) {
      if (p.startsWith(`digest/${b}/`)) {
        hasDigestBucket = true;
        break;
      }
    }
    if (hasDigestBucket) {
      break;
    }
  }
  if (!hasDigestBucket && existing['MEMORY.md'] !== undefined) {
    for (const p of mdFiles) {
      if (p.startsWith('memory/') && p.split('/').length - 1 === 1) {
        kbAddEdge(edges, seenEdges, 'MEMORY.md', p, '');
      }
    }
  }

  // N 个 md 冷拉：K1 批量读优先，失败/截断 → 并发 8 逐文件
  let fetched: string[] | null = null;
  const treeSource: string = strOf(tree, 'source', '');
  const bws: string = strOf(tree, 'workspace', '');
  if (mdFiles.length > 0 && treeSource !== 'controller') {
    try {
      const tt: KbTokenBase = kbRequireToken(conn);
      const bContainer: string = kbContainerName(agent);
      if (bws.length > 0 && bws !== '(controller #1208)') {
        const batch: BatchResult | null =
          await kbFilesBatchRead(conn, tt.token, tt.base, bContainer, bws, mdFiles);
        if (batch !== null && !batch.truncated) {
          const out: string[] = [];
          for (const p of mdFiles) {
            out.push(batch.files[p] !== undefined ? batch.files[p] : '');
          }
          fetched = out;
        }
      }
    } catch (e) {
      fetched = null;
    }
  }
  if (fetched === null) {
    const out: string[] = [];
    for (let i = 0; i < mdFiles.length; i++) {
      out.push('');
    }
    for (let i = 0; i < mdFiles.length; i += 8) {
      const chunk: string[] = mdFiles.slice(i, i + 8);
      const res: string[] = await Promise.all(chunk.map(async (p: string): Promise<string> => {
        try {
          const fdata: Record<string, Object> = await kbFileCached(conn, agent, p);
          return strOf(fdata, 'content', '');
        } catch (e) {
          return '';
        }
      }));
      for (let j = 0; j < res.length; j++) {
        out[i + j] = res[j];
      }
    }
    fetched = out;
  }

  for (let idx = 0; idx < mdFiles.length; idx++) {
    const p: string = mdFiles[idx];
    let text: string = fetched[idx];
    if (text.length === 0) {
      continue;
    }
    if (text.length > KB_GRAPH_FILE_CAP) {
      text = text.slice(0, KB_GRAPH_FILE_CAP);
    }
    // 节点 description（首个非标题/标记行 = 文件摘要，≤120 字）
    for (const line of splitLines(text)) {
      const s0: string = line.trim();
      if (s0.length === 0 || s0.startsWith('#') || s0.startsWith('---') || s0.startsWith('```') ||
        s0.startsWith('<') || s0.startsWith('!') || s0.startsWith('|')) {
        continue;
      }
      nodes[p]['description'] = s0.slice(0, 120);
      break;
    }
    // [[wiki#anchor]] 锚点捕获 + inlinks/outlinks 路径块
    const targets: RenameTarget[] = [];
    const wikiRe: RegExp = /\[\[([^\]|#\n]+?)(?:#([^\]|]+?))?\]/g;
    let mm: RegExpExecArray | null;
    while ((mm = wikiRe.exec(text)) !== null) {
      targets.push({ t: mm[1].trim(), a: (mm[2] !== undefined ? mm[2] : '').trim() });
    }
    const ioRe: RegExp = /^[ \t]*(?:→|←)\s+(\S+?)(?:[ \t]+name=|[ \t]*$)/gm;
    while ((mm = ioRe.exec(text)) !== null) {
      targets.push({ t: mm[1].trim(), a: '' });
    }
    for (const tg of targets) {
      let t: string = kbStripQuotes(tg.t.trim());
      if (t.length === 0 || t.startsWith('http') || t.startsWith('/')) {
        continue;
      }
      let target: string | null = normMap[t] !== undefined ? normMap[t] : null;
      if (target === null) {
        const rt: string = t.replace(/\/+$/, '');
        if (rt.length > 0 && normMap[rt] !== undefined) {
          target = normMap[rt];
        }
      }
      if (target === null) {
        const tmd: string = t.endsWith('.md') ? t : `${t}.md`;
        if (normMap[tmd] !== undefined) {
          target = normMap[tmd];
        }
      }
      if (target === p) {
        continue;
      }
      let nodeId: string;
      if (target !== null) {
        nodeId = target;
      } else {
        nodeId = t;
        if (nodes[nodeId] === undefined) {
          nodes[nodeId] = {
            'id': nodeId,
            'name': rsplitLast(nodeId),
            'category': 'other',
            'virtual': false,
            'resolved': false
          };
        }
      }
      kbAddEdge(edges, seenEdges, p, nodeId, tg.a);
    }
  }
  return {
    'agent': agent,
    'nodes': Object.values(nodes),
    'edges': edges,
    'file_count': mdFiles.length
  };
}

// ---------- 缓存门（SWR 内存门；source:"controller" 不缓存） ----------

export async function kbTreeCached(conn: AtConnection, agent: string): Promise<Record<string, Object>> {
  const gen: number = kbGraphGen;
  const c: CacheSlot | undefined = treeCache[agent];
  if (c !== undefined && Date.now() - c.ts < TTL_TREE_MS) {
    return c.payload;
  }
  const payload: Record<string, Object> = await kbTreeCompute(conn, agent);
  if (gen === kbGraphGen && strOf(payload, 'source', '') !== 'controller') {
    treeCache[agent] = { ts: Date.now(), payload: payload };
  }
  return payload;
}

export async function kbGraphCached(conn: AtConnection, agent: string): Promise<Record<string, Object>> {
  const gen: number = kbGraphGen;
  const c: CacheSlot | undefined = graphCache[agent];
  if (c !== undefined && Date.now() - c.ts < TTL_GRAPH_MS) {
    return c.payload;
  }
  const payload: Record<string, Object> = await kbGraphCompute(conn, agent);
  if (gen === kbGraphGen) {
    graphCache[agent] = { ts: Date.now(), payload: payload };
  }
  return payload;
}

export async function kbFileCached(conn: AtConnection, agent: string, path: string): Promise<Record<string, Object>> {
  const gen: number = kbGraphGen;
  const fkey: string = `file-${agent}-${path}`;
  const c: CacheSlot | undefined = fileCache[fkey];
  if (c !== undefined && Date.now() - c.ts < TTL_FILE_MS) {
    return c.payload;
  }
  const payload: Record<string, Object> = await kbFileCompute(conn, agent, path);
  if (gen === kbGraphGen && strOf(payload, 'source', '') !== 'controller') {
    fileCache[fkey] = { ts: Date.now(), payload: payload };
  }
  return payload;
}
