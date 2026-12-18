/*
 * 知识库（Knowledge）数据层 —— 对齐 Web components/KnowledgeBase.tsx 的取数契约：
 *
 * 团队知识库（本地插件模块 /kb/*，需 Controller 管理员 token）：
 *   - GET /kb/agents            挂载探针（401 = 未配置/非 L1 → 远端视图降级）
 *   - GET /kb/{agent}/tree      工作区文件分类树（profile/daily/digest/file + 顶层目录）
 *   - GET /kb/{agent}/ls?dir=   子目录懒加载
 *   - GET /kb/{agent}/file?path= 文件内容
 *   - GET /kb/{agent}/graph     单 Agent 知识图谱（wikilink 引用网络）
 *   - GET /kb/search?q=&agents= 跨 Worker 全文搜索
 *   - GET /kb/graph/merged[?agents=]  团队聚合图谱（agents 空 = 全部团队，后端默认上限 8）
 */

import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { doAtRequest, okOf, jsonOf, AtRequestError } from './ConnectionService';
import { AtConnection, connLabel } from './ConnectionStore';
import { storageAcctOf } from './AccountScope';
import { objOf, strOf, numOf, boolOf } from './JsonUtil';
import { atcKey, atcGet, atcSet, atcIsFresh, atcCountHit } from './cache/cacheStore';
import { getStorageAcct } from './AtLive';

// ---------- 团队知识库模型 ----------

// 远端 Agent 条目（kind=worker|manager；role=leader|worker|critic；runtime 判定字段旧端可缺）
export class KbAgent {
  name: string = '';
  state: string = '';
  kind: string = 'worker';
  team: string = '';
  role: string = '';
  runtime: string = '';
}

function parseKbAgent(o: Record<string, Object>): KbAgent {
  const a: KbAgent = new KbAgent();
  a.name = strOf(o, 'name', '');
  a.state = strOf(o, 'state', '');
  a.kind = strOf(o, 'kind', 'worker');
  a.team = strOf(o, 'team', '');
  a.role = strOf(o, 'role', '');
  a.runtime = strOf(o, 'runtime', '');
  return a;
}

// 工作区文件条目（四分类 profile/daily/digest/file；openable=false 列出但不可点开）
export class KbFileItem {
  path: string = '';
  name: string = '';
  size: number = 0;
  mtime: number = 0;
  category: string = '';
  openable: boolean = true;
}

function parseKbFileItem(o: Record<string, Object>): KbFileItem {
  const f: KbFileItem = new KbFileItem();
  f.path = strOf(o, 'path', '');
  f.name = strOf(o, 'name', '');
  f.size = numOf(o, 'size', 0);
  f.mtime = numOf(o, 'mtime', 0);
  f.category = strOf(o, 'category', '');
  const rawOpenable: Object = o['openable'];
  f.openable = typeof rawOpenable === 'boolean' ? rawOpenable as boolean : true;
  return f;
}

// workspace 顶层目录（只列不展开；懒加载走 /ls）
export class KbDirItem {
  path: string = '';
  name: string = '';
  isdir: boolean = true;
  category: string = '';
  symlink: boolean = false;
}

function parseKbDirItem(o: Record<string, Object>): KbDirItem {
  const d: KbDirItem = new KbDirItem();
  d.path = strOf(o, 'path', '');
  d.name = strOf(o, 'name', '');
  d.isdir = boolOf(o, 'isdir', true);
  d.category = strOf(o, 'category', '');
  d.symlink = boolOf(o, 'symlink', false);
  return d;
}

function fileItemsOf(o: Record<string, Object>, key: string): KbFileItem[] {
  const raw: Object = o[key];
  const out: KbFileItem[] = [];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const rec: Record<string, Object> | null = objOf(item);
      if (rec !== null) {
        out.push(parseKbFileItem(rec));
      }
    }
  }
  return out;
}

function dirItemsOf(o: Record<string, Object>, key: string): KbDirItem[] {
  const raw: Object = o[key];
  const out: KbDirItem[] = [];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const rec: Record<string, Object> | null = objOf(item);
      if (rec !== null) {
        out.push(parseKbDirItem(rec));
      }
    }
  }
  return out;
}

// 工作区文件分类树
export class KbTree {
  agent: string = '';
  workspace: string = '';
  files: KbFileItem[] = [];
  dirs: KbDirItem[] = [];
  count: number = 0;
}

// 子目录懒加载结果
class KbDirList {
  agent: string = '';
  files: KbFileItem[] = [];
  dirs: KbDirItem[] = [];
}

export class KbFileContent {
  path: string = '';
  size: number = 0;
  content: string = '';
}

// 图谱节点（virtual = 分类根，不可点开；resolved=false = 未解析引用，对应文件不存在）
class KbGraphNode {
  id: string = '';
  name: string = '';
  category: string = '';
  virtual: boolean = false;
  // 文件存在性校验（虚拟根/旧载荷缺省 → 视为已解析；显式 false = 未解析）
  resolved: boolean = true;
  // 文件说明（frontmatter 首行，≤120 字符，仅真实文件有）
  description: string = '';
}

class KbGraphEdge {
  source: string = '';
  target: string = '';
  // 指向目标节点的标题锚点（可为空=文件级引用）
  target_anchor: string = '';
}

export class KbGraphData {
  agent: string = '';
  nodes: KbGraphNode[] = [];
  edges: KbGraphEdge[] = [];
}

class KbSearchMatch {
  agent: string = '';
  path: string = '';
  line: number = 0;
  snippet: string = '';
}

export class KbSearchResult {
  query: string = '';
  matches: KbSearchMatch[] = [];
  count: number = 0;
  agents: string[] = [];
  // 取数失败回退的最近成功快照 = true（数据层标记，UI 不消费）
  stale: boolean = false;
}

export class KbMergedGraph {
  nodes: KbGraphNode[] = [];
  edges: KbGraphEdge[] = [];
  agents: string[] = [];
}

function parseKbGraphNode(o: Record<string, Object>): KbGraphNode {
  const n: KbGraphNode = new KbGraphNode();
  n.id = strOf(o, 'id', '');
  n.name = strOf(o, 'name', '');
  n.category = strOf(o, 'category', '');
  n.virtual = boolOf(o, 'virtual', false);
  // 缺省（虚拟根/旧载荷）按已解析处理，仅显式 false 视为未解析
  const rawResolved: Object = o['resolved'];
  n.resolved = typeof rawResolved === 'boolean' ? rawResolved as boolean : true;
  n.description = strOf(o, 'description', '');
  return n;
}

function graphNodesOf(o: Record<string, Object>): KbGraphNode[] {
  const raw: Object = o['nodes'];
  const out: KbGraphNode[] = [];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const rec: Record<string, Object> | null = objOf(item);
      if (rec !== null) {
        out.push(parseKbGraphNode(rec));
      }
    }
  }
  return out;
}

function graphEdgesOf(o: Record<string, Object>): KbGraphEdge[] {
  const raw: Object = o['edges'];
  const out: KbGraphEdge[] = [];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const rec: Record<string, Object> | null = objOf(item);
      if (rec !== null) {
        const e: KbGraphEdge = new KbGraphEdge();
        e.source = strOf(rec, 'source', '');
        e.target = strOf(rec, 'target', '');
        e.target_anchor = strOf(rec, 'target_anchor', '');
        out.push(e);
      }
    }
  }
  return out;
}

function strListOf(o: Record<string, Object>, key: string): string[] {
  const raw: Object = o[key];
  const out: string[] = [];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      if (typeof item === 'string') {
        out.push(item as string);
      }
    }
  }
  return out;
}

// 挂载探针结果：unauth = 401（远端视图整体降级）；error = 其它失败
class KbAgentsResult {
  unauth: boolean = false;
  error: string = '';
  agents: KbAgent[] = [];
}

// GET /kb/agents（Web 端 30s 缓存；原生侧无客户端缓存，由页面生命周期内手动/静默刷新）
export async function fetchKbAgents(conn: AtConnection): Promise<KbAgentsResult> {
  const out: KbAgentsResult = new KbAgentsResult();
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest('/kb/agents', http.RequestMethod.GET, null, conn);
  } catch (e) {
    out.error = e instanceof Error ? e.message : String(e);
    return out;
  }
  if (resp.responseCode === 401) {
    out.unauth = true;
    return out;
  }
  if (!okOf(resp)) {
    out.error = `HTTP ${resp.responseCode}`;
    return out;
  }
  try {
    const data: Record<string, Object> = jsonOf(resp);
    const raw: Object = data['agents'];
    if (Array.isArray(raw)) {
      for (const item of raw as Object[]) {
        const rec: Record<string, Object> | null = objOf(item);
        if (rec !== null) {
          out.agents.push(parseKbAgent(rec));
        }
      }
    }
  } catch (e) {
    out.error = e instanceof Error ? e.message : String(e);
  }
  return out;
}

// GET /kb/{agent}/tree
export async function fetchKbTree(conn: AtConnection, agent: string): Promise<KbTree> {
  const resp: http.HttpResponse =
    await doAtRequest(`/kb/${encodeURIComponent(agent)}/tree`, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: KbTree = new KbTree();
  out.agent = strOf(data, 'agent', agent);
  out.workspace = strOf(data, 'workspace', '');
  out.files = fileItemsOf(data, 'files');
  out.dirs = dirItemsOf(data, 'dirs');
  out.count = numOf(data, 'count', 0);
  return out;
}

// GET /kb/{agent}/ls?dir=（目录懒加载）
export async function fetchKbDir(conn: AtConnection, agent: string, dir: string): Promise<KbDirList> {
  const path: string = `/kb/${encodeURIComponent(agent)}/ls?dir=${encodeURIComponent(dir)}`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: KbDirList = new KbDirList();
  out.agent = strOf(data, 'agent', agent);
  out.files = fileItemsOf(data, 'files');
  out.dirs = dirItemsOf(data, 'dirs');
  return out;
}

// GET /kb/{agent}/file?path=
export async function fetchKbFile(conn: AtConnection, agent: string,
  path: string): Promise<KbFileContent> {
  const url: string = `/kb/${encodeURIComponent(agent)}/file?path=${encodeURIComponent(path)}`;
  const resp: http.HttpResponse = await doAtRequest(url, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: KbFileContent = new KbFileContent();
  out.path = strOf(data, 'path', path);
  out.size = numOf(data, 'size', 0);
  out.content = strOf(data, 'content', '');
  return out;
}

// GET /kb/{agent}/graph（单 Agent 图谱）
export async function fetchKbGraph(conn: AtConnection, agent: string): Promise<KbGraphData> {
  const resp: http.HttpResponse =
    await doAtRequest(`/kb/${encodeURIComponent(agent)}/graph`, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: KbGraphData = new KbGraphData();
  out.agent = strOf(data, 'agent', agent);
  out.nodes = graphNodesOf(data);
  out.edges = graphEdgesOf(data);
  return out;
}

// KB 搜索结果统一缓存（60s；服务端集群数据 → 连接定址，
// 不含 App 账号）。键 = srch::kb::{connLabel}::{q}::{agentsCsv}（'' = 全集群）。
// 只缓存成功；401/403（auth：未配置 Controller token）= 致命不回退；其余失败
// 回退同键最近成功快照 + stale=true（stale 绝不回写缓存）。
const KB_SEARCH_TTL_MS: number = 60000;

function kbSearchPayloadOf(r: KbSearchResult): string {
  const matches: Object[] = [];
  for (const m of r.matches) {
    const rec: Record<string, Object> = {
      'agent': m.agent,
      'path': m.path,
      'line': m.line,
      'snippet': m.snippet
    };
    matches.push(rec);
  }
  const agents: Object[] = [];
  for (const a of r.agents) {
    agents.push(a);
  }
  const out: Record<string, Object> = {
    'query': r.query,
    'count': r.count,
    'agents': agents,
    'matches': matches
  };
  return JSON.stringify(out);
}

function kbSearchOfPayload(data: string): KbSearchResult | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(data);
  } catch (e) {
    return null;
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  if (rec === null) {
    return null;
  }
  const raw: Object = rec['matches'];
  if (!Array.isArray(raw)) {
    return null;
  }
  const out: KbSearchResult = new KbSearchResult();
  out.query = strOf(rec, 'query', '');
  out.count = numOf(rec, 'count', 0);
  out.agents = strListOf(rec, 'agents');
  for (const item of raw as Object[]) {
    const m: Record<string, Object> | null = objOf(item);
    if (m === null) {
      continue;
    }
    const mm: KbSearchMatch = new KbSearchMatch();
    mm.agent = strOf(m, 'agent', '');
    mm.path = strOf(m, 'path', '');
    mm.line = numOf(m, 'line', 0);
    mm.snippet = strOf(m, 'snippet', '');
    out.matches.push(mm);
  }
  return out;
}

// 取数失败回退：同键最近成功快照 + stale=true（无旧值 → null）
async function kbSearchStaleOf(ckey: string): Promise<KbSearchResult | null> {
  const entry = await atcGet(ckey);
  if (entry === null) {
    return null;
  }
  const res: KbSearchResult | null = kbSearchOfPayload(entry.data);
  if (res === null) {
    return null;
  }
  res.stale = true;
  return res;
}

// GET /kb/search?q=&agents=（跨 Worker 全文搜索；agents 缺省 = 全集群）
export async function fetchKbSearch(conn: AtConnection, q: string,
  agentsCsv: string): Promise<KbSearchResult> {
  // 账号 + 连接双定址：KB 搜索结果按当前账号可见 Agent 集返回，跨账号不得复用
  const acct: string = storageAcctOf(conn);
  const ckey: string = atcKey(['srch', 'kb', acct.length > 0 ? acct : 'anon', connLabel(conn), q, agentsCsv]);
  // ① 新鲜缓存命中 → 零网络（同查询/同 agents TTL 内重入）
  const entry = await atcGet(ckey);
  if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, KB_SEARCH_TTL_MS)) {
    const res: KbSearchResult | null = kbSearchOfPayload(entry.data);
    if (res !== null) {
      res.stale = false;
      atcCountHit();
      return res;
    }
  }
  let path: string = `/kb/search?q=${encodeURIComponent(q)}`;
  if (agentsCsv.length > 0) {
    path += `&agents=${encodeURIComponent(agentsCsv)}`;
  }
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  } catch (e) {
    const stale: KbSearchResult | null = await kbSearchStaleOf(ckey);
    if (stale !== null) {
      return stale;
    }
    throw e instanceof Error ? e : new Error(String(e));
  }
  if (!okOf(resp)) {
    if (resp.responseCode !== 401 && resp.responseCode !== 403) {
      const stale: KbSearchResult | null = await kbSearchStaleOf(ckey);
      if (stale !== null) {
        return stale;
      }
    }
    throw new AtRequestError(`HTTP ${resp.responseCode}`); // auth = 致命，不回退
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: KbSearchResult = new KbSearchResult();
  out.query = strOf(data, 'query', q);
  out.count = numOf(data, 'count', 0);
  out.agents = strListOf(data, 'agents');
  const raw: Object = data['matches'];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const rec: Record<string, Object> | null = objOf(item);
      if (rec !== null) {
        const m: KbSearchMatch = new KbSearchMatch();
        m.agent = strOf(rec, 'agent', '');
        m.path = strOf(rec, 'path', '');
        m.line = numOf(rec, 'line', 0);
        m.snippet = strOf(rec, 'snippet', '');
        out.matches.push(m);
      }
    }
  }
  void atcSet(ckey, kbSearchPayloadOf(out), {
    ttlMs: KB_SEARCH_TTL_MS, acct: acct, cls: 'search', list: 'matches', newestFirst: false
  });
  return out;
}

// GET /kb/graph/merged[?agents=]（团队聚合图谱；agentsCsv 空 = 全部团队，后端默认上限 8）
export async function fetchKbGraphMerged(conn: AtConnection,
  agentsCsv: string): Promise<KbMergedGraph> {
  const path: string = agentsCsv.length > 0
    ? `/kb/graph/merged?agents=${encodeURIComponent(agentsCsv)}` : '/kb/graph/merged';
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: KbMergedGraph = new KbMergedGraph();
  out.nodes = graphNodesOf(data);
  out.edges = graphEdgesOf(data);
  out.agents = strListOf(data, 'agents');
  return out;
}

// ---------- 知识库选择态持久化（冷启动默认=记忆→leader→首个，手动选择持久化） ----------

const KB_PERSIST_STORE: string = 'agentteams.kb';
const KB_PERSIST_KEY: string = 'kb-state-v1';
const KB_FLUSH_MS: number = 400;
let kbPendingTimer: number = -1;

// 选择态（当前 Agent / 聚合团队 / 图谱模式）按账号隔离；未登录回 anon
function kbStateKeyOf(): string {
  const acct: string = getStorageAcct().trim();
  return `${KB_PERSIST_KEY}:${acct.length > 0 ? acct : 'anon'}`;
}

/** 持久化选择态：当前 Agent / 聚合团队（''=全部团队）/ 图谱模式（''=未选过，默认 agent） */
export class KbPersistState {
  agent: string = '';
  mergedTeam: string = '';
  graphMode: string = '';
}

/** 读回选择态（失败返回空态，不抛） */
export async function loadKbState(ctx: common.Context): Promise<KbPersistState> {
  const s: KbPersistState = new KbPersistState();
  try {
    const prefs: preferences.Preferences = await preferences.getPreferences(ctx, KB_PERSIST_STORE);
    const raw: string = await prefs.get(kbStateKeyOf(), '') as string;
    if (raw.length > 0) {
      const o: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
      s.agent = strOf(o, 'agent', '');
      s.mergedTeam = strOf(o, 'mergedTeam', '');
      const g: string = strOf(o, 'graphMode', '');
      s.graphMode = (g === 'merged' || g === 'agent') ? g : '';
    }
  } catch (e) {
    // 读失败按空态处理
  }
  return s;
}

/** 保存选择态（400ms 防抖，与草稿持久化同节奏；写失败静默） */
export function saveKbState(ctx: common.Context, agent: string, mergedTeam: string, graphMode: string): void {
  if (kbPendingTimer >= 0) {
    clearTimeout(kbPendingTimer);
    kbPendingTimer = -1;
  }
  // 键在调用时锁定：防账号切换窗口内把上一账号选择态写进新账号命名空间
  const acctKey: string = kbStateKeyOf();
  kbPendingTimer = setTimeout((): void => {
    kbPendingTimer = -1;
    const s: KbPersistState = new KbPersistState();
    s.agent = agent;
    s.mergedTeam = mergedTeam;
    s.graphMode = graphMode;
    void (async (): Promise<void> => {
      try {
        const prefs: preferences.Preferences = await preferences.getPreferences(ctx, KB_PERSIST_STORE);
        await prefs.put(acctKey, JSON.stringify(s));
        await prefs.flush();
      } catch (e) {
        // 写失败静默
      }
    })();
  }, KB_FLUSH_MS);
}
