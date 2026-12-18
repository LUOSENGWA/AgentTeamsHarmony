/*
 * 本地插件 · 知识库域 · 八端点 handler
 * agents/tree/ls/file/files-batch/graph/search/graph-merged（FastAPI 形状错误 + agents/merged 短 TTL 门）。
 */
import { AtConnection } from '../../ConnectionStore';
import { AtResp, errorResp, jsonOk } from '../AtLocalCore';
import { numOf, objOf, strOf } from '../../JsonUtil';
import {
  AGENT_RE,
  BatchResult,
  CacheSlot,
  KB_BATCH_MAX_PATHS,
  KbTokenBase,
  TTL_AGENTS_MS,
  TTL_MERGED_MS
} from './kbTypes';
import {
  cloneRec,
  kbContainerName,
  kbErr,
  kbIsSensitive,
  mapConcurrent,
  rsplitLast,
  splitLines,
  strCmp
} from './kbUtil';
import { kbRequireToken } from './kbCtl';
import { kbDockerAvailable, kbFilesBatchRead, kbWorkspace } from './kbWsf';
import { kbAgentsCompute, kbAllAgents, kbLsCompute } from './kbCompute';
import { kbFileCached, kbGraphCached, kbTreeCached } from './kbGraph';
import { t, tf } from '../../I18n';

let agentsCache: Record<string, CacheSlot> = {};
let mergedCache: Record<string, CacheSlot> = {};
// 账号/连接代际号：resetKbHandlerCaches 递增；旧代际在途结果不得回写缓存
let kbHandlerGen: number = 0;

// 账号切换/登出：清 /kb/agents 与聚合图谱缓存（按当前账号可见的 Agent/团队得出）
export function resetKbHandlerCaches(): void {
  kbHandlerGen++;
  agentsCache = {};
  mergedCache = {};
}

// ---------- 端点处理（dispatch 入口；FastAPI 形状错误） ----------

// GET /kb/agents
export async function handleKbAgents(conn: AtConnection): Promise<AtResp> {
  try {
    const gen: number = kbHandlerGen;
    const c: CacheSlot | undefined = agentsCache['agents'];
    if (c !== undefined && Date.now() - c.ts < TTL_AGENTS_MS) {
      return jsonOk(c.payload);
    }
    const payload: Record<string, Object> = await kbAgentsCompute(conn);
    if (gen === kbHandlerGen) {
      agentsCache['agents'] = { ts: Date.now(), payload: payload };
    }
    return jsonOk(payload);
  } catch (e) {
    return kbErr(e as Error);
  }
}

// GET /kb/{agent}/tree
export async function handleKbTree(conn: AtConnection, agent: string): Promise<AtResp> {
  try {
    if (!AGENT_RE.test(agent)) {
      return errorResp(400, t($r('app.string.at_kb_invalid_agent')));
    }
    return jsonOk(await kbTreeCached(conn, agent));
  } catch (e) {
    return kbErr(e as Error);
  }
}

// GET /kb/{agent}/ls?dir=
export async function handleKbLs(conn: AtConnection, agent: string, dirRaw: string): Promise<AtResp> {
  try {
    if (!AGENT_RE.test(agent)) {
      return errorResp(400, t($r('app.string.at_kb_invalid_agent')));
    }
    let dir: string = dirRaw;
    if (dir.length > 0) {
      const segs: string[] = [];
      for (const p of dir.split('/')) {
        if (p.length > 0 && p !== '.') {
          segs.push(p);
        }
      }
      let bad: boolean = segs.length === 0;
      if (!bad) {
        for (const p of segs) {
          if (p === '.' || p === '..' || p.startsWith('.')) {
            bad = true;
            break;
          }
        }
      }
      if (bad) {
        return errorResp(400, t($r('app.string.at_kb_invalid_dir_path')));
      }
      dir = segs.join('/');
    }
    return jsonOk(await kbLsCompute(conn, agent, dir));
  } catch (e) {
    return kbErr(e as Error);
  }
}

// GET /kb/{agent}/file?path=
export async function handleKbFile(conn: AtConnection, agent: string, pathParam: string): Promise<AtResp> {
  try {
    if (!AGENT_RE.test(agent)) {
      return errorResp(400, t($r('app.string.at_kb_invalid_agent')));
    }
    if (pathParam.length === 0 || pathParam.startsWith('/') ||
      pathParam.split('/').indexOf('..') >= 0) {
      return errorResp(400, t($r('app.string.at_local_invalid_file_path')));
    }
    if (kbIsSensitive(rsplitLast(pathParam), pathParam)) {
      // 404 而非 403：不泄露敏感文件存在性（上游 Web 同款过滤）
      return errorResp(404, tf($r('app.string.at_kb_file_not_found_path'), pathParam));
    }
    return jsonOk(await kbFileCached(conn, agent, pathParam));
  } catch (e) {
    return kbErr(e as Error);
  }
}

// GET /kb/{agent}/files-batch?paths=（K1 内部批读通道；前端不直调，保持端点完整）
export async function handleKbFilesBatch(conn: AtConnection, agent: string,
  pathsCsv: string): Promise<AtResp> {
  try {
    if (!AGENT_RE.test(agent)) {
      return errorResp(400, t($r('app.string.at_kb_invalid_agent')));
    }
    const inputMissing: string[] = [];
    const want: string[] = [];
    const seenP: Record<string, number> = {};
    for (const seg of pathsCsv.split(',')) {
      let p: string = seg.trim();
      if (p.length === 0) {
        continue;
      }
      if (p.startsWith('/') || p.split('/').indexOf('..') >= 0 ||
        p.indexOf('\n') >= 0 || p.indexOf('\r') >= 0 || p.indexOf('\t') >= 0 || p.indexOf('\u0000') >= 0) {
        continue;
      }
      while (p.startsWith('./')) {
        p = p.slice(2);
      }
      if (p.length === 0 || seenP[p] !== undefined) {
        continue;
      }
      seenP[p] = 1;
      if (kbIsSensitive(rsplitLast(p), p)) {
        inputMissing.push(p);
        continue;
      }
      want.push(p);
    }
    const capped: string[] = want.slice(0, KB_BATCH_MAX_PATHS);
    if (capped.length === 0) {
      const emptyFiles: Record<string, Object> = {};
      const empty: Record<string, Object> = {
        'agent': agent, 'files': emptyFiles, 'missing': inputMissing, 'truncated': false, 'cached': false
      };
      return jsonOk(empty);
    }
    const tkn: KbTokenBase = kbRequireToken(conn);
    const container: string = kbContainerName(agent);
    if (!(await kbDockerAvailable(conn, tkn.token, tkn.base, container))) {
      return errorResp(409, t($r('app.string.at_kb_docker_unavailable')));
    }
    const ws: string = await kbWorkspace(conn, tkn.token, tkn.base, agent);
    const result: BatchResult | null =
      await kbFilesBatchRead(conn, tkn.token, tkn.base, container, ws, capped);
    if (result === null) {
      return errorResp(502, t($r('app.string.at_kb_batch_read_fail')));
    }
    const resultPayload: Record<string, Object> = {
      'agent': agent,
      'files': result.files,
      'missing': inputMissing.concat(result.missing),
      'truncated': result.truncated,
      'cached': false
    };
    return jsonOk(resultPayload);
  } catch (e) {
    return kbErr(e as Error);
  }
}

// GET /kb/{agent}/graph
export async function handleKbGraph(conn: AtConnection, agent: string): Promise<AtResp> {
  try {
    if (!AGENT_RE.test(agent)) {
      return errorResp(400, t($r('app.string.at_kb_invalid_agent')));
    }
    return jsonOk(await kbGraphCached(conn, agent));
  } catch (e) {
    return kbErr(e as Error);
  }
}

// GET /kb/search?q=&agents=
export async function handleKbSearch(conn: AtConnection, qRaw: string,
  agentsCsv: string): Promise<AtResp> {
  try {
    const query: string = qRaw.trim();
    if (query.length === 0) {
      return errorResp(400, t($r('app.string.at_kb_search_term_missing')));
    }
    const tkn: KbTokenBase = kbRequireToken(conn);
    let agentList: string[];
    if (agentsCsv.trim().length > 0) {
      // 插件顺序：先去空 → 取前 12 → 再 AGENT_RE 过滤（先过滤后截断会漏位）
      const stripped: string[] = [];
      for (const a of agentsCsv.split(',')) {
        const s: string = a.trim();
        if (s.length > 0) {
          stripped.push(s);
        }
      }
      agentList = [];
      for (const a of stripped.slice(0, 12)) {
        if (AGENT_RE.test(a)) {
          agentList.push(a);
        }
      }
    } else {
      agentList = (await kbAllAgents(conn, tkn.token, tkn.base)).slice(0, 12);
    }
    if (agentList.length === 0) {
      const none: Record<string, Object> = { 'query': query, 'matches': [], 'count': 0, 'agents': [] };
      return jsonOk(none);
    }
    const ql: string = query.toLowerCase();
    const matches: Record<string, Object>[] = [];
    const doneAgents: string[] = [];
    await mapConcurrent(agentList, 6, async (a: string): Promise<void> => {
      let tree: Record<string, Object>;
      try {
        tree = await kbTreeCached(conn, a);
      } catch (e) {
        return;
      }
      doneAgents.push(a);
      const filesRaw: Object = tree['files'];
      const files: Record<string, Object>[] =
        Array.isArray(filesRaw) ? filesRaw as Record<string, Object>[] : [];
      const md: string[] = [];
      for (const f of files) {
        const p: string = strOf(f, 'path', '');
        if (p.toLowerCase().endsWith('.md') && numOf(f, 'size', 0) <= 100 * 1024) {
          md.push(p);
          if (md.length >= 60) {
            break;
          }
        }
      }
      await mapConcurrent(md, 4, async (pth: string): Promise<void> => {
        if (matches.length > 150) {
          return;
        }
        let fdata: Record<string, Object>;
        try {
          fdata = await kbFileCached(conn, a, pth);
        } catch (e) {
          return;
        }
        const lines: string[] = splitLines(strOf(fdata, 'content', ''));
        for (let i = 0; i < lines.length; i++) {
          if (lines[i].toLowerCase().indexOf(ql) >= 0) {
            const m: Record<string, Object> = {
              'agent': a,
              'path': pth,
              'line': i + 1,
              'snippet': lines[i].trim().slice(0, 200)
            };
            matches.push(m);
            if (matches.length > 150) {
              return;
            }
          }
        }
      });
    });
    matches.sort((x: Record<string, Object>, y: Record<string, Object>): number => {
      const c: number = strCmp(strOf(x, 'agent', ''), strOf(y, 'agent', ''));
      if (c !== 0) {
        return c;
      }
      const c2: number = strCmp(strOf(x, 'path', ''), strOf(y, 'path', ''));
      if (c2 !== 0) {
        return c2;
      }
      return numOf(x, 'line', 0) - numOf(y, 'line', 0);
    });
    const result: Record<string, Object> = {
      'query': query,
      'matches': matches.slice(0, 100),
      'count': matches.length,
      'agents': doneAgents.slice().sort()
    };
    return jsonOk(result);
  } catch (e) {
    return kbErr(e as Error);
  }
}

// GET /kb/graph/merged[?agents=]
export async function handleKbGraphMerged(conn: AtConnection, agentsCsv: string): Promise<AtResp> {
  try {
    const gen: number = kbHandlerGen;
    const t: KbTokenBase = kbRequireToken(conn);
    let agentList: string[];
    if (agentsCsv.trim().length > 0) {
      // 插件顺序：先去空 → 取前 8 → 再 AGENT_RE 过滤（先过滤后截断会漏位）
      const stripped: string[] = [];
      for (const a of agentsCsv.split(',')) {
        const s: string = a.trim();
        if (s.length > 0) {
          stripped.push(s);
        }
      }
      agentList = [];
      for (const a of stripped.slice(0, 8)) {
        if (AGENT_RE.test(a)) {
          agentList.push(a);
        }
      }
    } else {
      agentList = (await kbAllAgents(conn, t.token, t.base)).slice(0, 8);
    }
    if (agentList.length === 0) {
      const none: Record<string, Object> = { 'nodes': [], 'edges': [], 'agents': [] };
      return jsonOk(none);
    }
    const csv: string = agentList.slice().sort().join(',');
    const c: CacheSlot | undefined = mergedCache[csv];
    if (c !== undefined && Date.now() - c.ts < TTL_MERGED_MS) {
      return jsonOk(c.payload);
    }
    const graphs: Array<Record<string, Object> | null> = [];
    for (let i = 0; i < agentList.length; i++) {
      graphs.push(null);
    }
    await mapConcurrent(agentList, 4, async (a: string, i: number): Promise<void> => {
      try {
        graphs[i] = await kbGraphCached(conn, a);
      } catch (e) {
        graphs[i] = null;
      }
    });
    const nodes: Record<string, Object>[] = [];
    const edges: Record<string, string>[] = [];
    const okAgents: string[] = [];
    for (const g of graphs) {
      if (g === null) {
        continue;
      }
      const a: string = strOf(g, 'agent', '');
      okAgents.push(a);
      const nodesRaw: Object = g['nodes'];
      if (Array.isArray(nodesRaw)) {
        for (const no of nodesRaw as Object[]) {
          const n: Record<string, Object> | null = objOf(no);
          if (n === null) {
            continue;
          }
          const nid: string = strOf(n, 'id', '');
          const m: Record<string, Object> = cloneRec(n);
          m['id'] = `${a}::${nid}`;
          m['agent'] = a;
          const nm: string = strOf(n, 'name', '');
          m['name'] = nm.length > 0 ? nm : rsplitLast(nid);
          nodes.push(m);
        }
      }
      const edgesRaw: Object = g['edges'];
      if (Array.isArray(edgesRaw)) {
        for (const eo of edgesRaw as Object[]) {
          const e: Record<string, Object> | null = objOf(eo);
          if (e === null) {
            continue;
          }
          const edge: Record<string, string> = {
            'source': `${a}::${strOf(e, 'source', '')}`,
            'target': `${a}::${strOf(e, 'target', '')}`
          };
          edges.push(edge);
        }
      }
    }
    const payload: Record<string, Object> = {
      'nodes': nodes.slice(0, 400),
      'edges': edges.slice(0, 800),
      'agents': okAgents
    };
    if (gen === kbHandlerGen) {
      mergedCache[csv] = { ts: Date.now(), payload: payload };
    }
    return jsonOk(payload);
  } catch (e) {
    return kbErr(e as Error);
  }
}
