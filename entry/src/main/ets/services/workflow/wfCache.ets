/*
 * 工作流域 · 项目列表缓存加载
 * 30s 进程内缓存 + 在飞去重 + 手动刷新穿透（?refresh=1 触发连接器后台补扫）；
 * 正源 /projects-workflow 一次聚合，异常回退逐项目直连（legacy 降级轨）。
 */
import { AtConnection, connLabel } from '../ConnectionStore';
import { objOf, strOf, numOf, arrOf } from '../JsonUtil';
import { getStorageAcct } from '../AtLive';
import { atcKey, atcGet, atcSet, atcIsFresh, atcCountHit, atcDelete } from '../cache/cacheStore';
import { AtWfError, WfLoadResult, WorkflowEvent, WF_CACHE_TTL } from './wfTypes';
import { clearArtifactsCache, fetchProjectSummaries, fetchProjectWorkflowDetail, fetchProjectsWorkflow } from './wfFetch';
import { buildWorkflowEvent, enrichWorkflowRoomNames } from './wfParse';
import { projectKeyOf, ownerTeamIdOf } from './wfKeys';
// ==================== 加载（正源 + 降级 + 30s 缓存） ====================

// 列表上限（Web 口径 ≤100；项目量增长后再议）
const WF_PROJECT_CAP: number = 100;

let wfCache: WfLoadResult | null = null;
let wfCacheAt: number = 0;
let wfInFlight: Promise<WfLoadResult> | null = null;
// 二级缓存：最近一次成功写入的统一缓存键（连接切换时清，防跨连接残留）
let lastWfAtcKey: string = '';
// 账号/连接代际号：invalidateWorkflowCache 递增；旧代际在途结果不得回写缓存
let wfCacheGen: number = 0;

/** 连接切换时清缓存（按连接取值的数据不得跨连接复用） */
export function invalidateWorkflowCache(): void {
  wfCacheGen++;
  wfCache = null;
  wfCacheAt = 0;
  // 在飞槽一并清：切换后新调用不得并入旧连接发起的拨号
  wfInFlight = null;
  if (lastWfAtcKey.length > 0) {
    void atcDelete(lastWfAtcKey);
    lastWfAtcKey = '';
  }
  clearArtifactsCache();
}

// ── 工作流面：项目列表收敛统一二级缓存 ─────────────────────
// 键 = wf:proj:{acct}:{connLabel}（连接 + 账号双定址；登出 atcClearAccount 清）。
// 只缓存成功快照；TTL 30s 内新鲜命中 = 零网络（跨进程）；
// 非 auth 失败 → 回退同键最近成功快照 + stale=true（保留本轮 failReason 供诊断）；
// auth（401/403）= 致命不回退。stale 结果不入缓存（不刷 TTL、不钉住旧值）。
function wfResultPayloadOf(res: WfLoadResult): string {
  const rec: Record<string, Object> = {};
  rec['events'] = res.events;
  rec['source'] = res.source;
  return JSON.stringify(rec);
}

function wfResultOfPayload(data: string): WfLoadResult | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(data);
  } catch (e) {
    return null;
  }
  const rec = objOf(parsed);
  if (rec === null) {
    return null;
  }
  const rawEvents: Object = rec['events'];
  if (!Array.isArray(rawEvents)) {
    return null;
  }
  // WorkflowEvent 及其嵌套模型均为无方法纯数据类，JSON 对象按形消费安全
  const res: WfLoadResult = new WfLoadResult();
  res.events = rawEvents as WorkflowEvent[];
  res.source = strOf(rec, 'source', '');
  return res;
}

/** 统一缓存读取 + 网络取数 + 失败回退（进程内缓存与在飞去重由外层管） */
async function doFetchWorkflowProjects(conn: AtConnection, force: boolean, ckey: string): Promise<WfLoadResult> {
  if (!force && ckey.length > 0) {
    const entry = await atcGet(ckey);
    if (entry !== null && atcIsFresh(Date.now(), entry.meta.ts, WF_CACHE_TTL)) {
      const cached = wfResultOfPayload(entry.data);
      if (cached !== null) {
        atcCountHit();
        return cached; // 跨进程新鲜命中：零网络
      }
    }
  }
  const res: WfLoadResult = await loadWorkflowProjectsRaw(conn, force);
  if (!res.apiOk && ckey.length > 0 && res.failReason !== 'auth') {
    const entry = await atcGet(ckey);
    if (entry !== null) {
      const cached = wfResultOfPayload(entry.data);
      if (cached !== null) {
        res.events = cached.events;
        res.source = cached.source;
        res.apiOk = true;
        res.stale = true; // 失败回退旧值（failReason/failDetail 保留本轮诊断信息）
        return res;
      }
    }
  }
  return res;
}

// legacy 路径逐项目明细并发取数的结果载体（ArkTS 不允许匿名结构/any，显式类；
// 与 ArtifactsPage WfDetailOutcome 同惯用法）
class LegacyDetailOutcome {
  ev: WorkflowEvent | null = null;
  err: Object | null = null;
}

async function loadWorkflowProjectsLegacy(conn: AtConnection): Promise<WfLoadResult> {
  const summaries: Record<string, Object>[] = await fetchProjectSummaries(conn, false);
  const events: WorkflowEvent[] = [];
  const cap: number = summaries.length > WF_PROJECT_CAP ? WF_PROJECT_CAP : summaries.length;
  // 并发 4：逐项目串行 /workflow 在项目多时把首页拖到十几秒（ArtifactsPage 分片同口径）；
  // 分片序 + 片内 Promise.all 保序，单项目明细失败不阻断列表（Web allSettled 同语义）
  const CONC: number = 4;
  for (let i = 0; i < cap; i += CONC) {
    const chunk: Record<string, Object>[] = summaries.slice(i, i + CONC);
    const outcomes: LegacyDetailOutcome[] = await Promise.all(
      chunk.map(async (proj: Record<string, Object>): Promise<LegacyDetailOutcome> => {
        const o: LegacyDetailOutcome = new LegacyDetailOutcome();
        // 项目键统一 project_uid || project_id
        const pid: string = projectKeyOf(proj);
        if (pid.length === 0) {
          return o;
        }
        try {
          const wf: Record<string, Object> =
            await fetchProjectWorkflowDetail(conn, pid, ownerTeamIdOf(proj));
          o.ev = buildWorkflowEvent(proj, wf);
        } catch (e) {
          o.err = e as Object;
        }
        return o;
      }));
    for (const o of outcomes) {
      if (o.ev !== null) {
        events.push(o.ev);
      }
    }
  }
  enrichWorkflowRoomNames(events);
  const res: WfLoadResult = new WfLoadResult();
  res.events = events;
  res.apiOk = true;
  res.source = 'legacy';
  return res;
}

async function loadWorkflowProjectsRaw(conn: AtConnection, force: boolean): Promise<WfLoadResult> {
  try {
    const snap: Record<string, Object> = await fetchProjectsWorkflow(conn, force);
    const ps: number = numOf(snap, 'projectsStatus', 200);
    if (ps !== 200) {
      const res: WfLoadResult = new WfLoadResult();
      res.apiOk = false;
      if (ps === 401 || ps === 403) {
        res.failReason = 'auth';
      } else if (ps === 404) {
        res.failReason = 'not_deployed';
      } else {
        res.failReason = 'error';
        res.failDetail = strOf(snap, 'projectsError', '');
      }
      return res;
    }
    const projects: Object[] = arrOf(snap, 'projects');
    const wfRec: Record<string, Object> | null = objOf(snap['workflows']);
    const events: WorkflowEvent[] = [];
    const cap: number = projects.length > WF_PROJECT_CAP ? WF_PROJECT_CAP : projects.length;
    for (let i = 0; i < cap; i++) {
      const proj: Record<string, Object> | null = objOf(projects[i]);
      if (proj === null) {
        continue;
      }
      let wf: Record<string, Object> | null = null;
      if (wfRec !== null) {
        // workflows 映射键与 projects 条目主键同口径（归一后取键）
        wf = objOf(wfRec[projectKeyOf(proj)]);
      }
      const ev: WorkflowEvent | null = buildWorkflowEvent(proj, wf !== null ? wf : {});
      if (ev !== null) {
        events.push(ev);
      }
    }
    enrichWorkflowRoomNames(events);
    const res: WfLoadResult = new WfLoadResult();
    res.events = events;
    res.apiOk = true;
    return res;
  } catch (e) {
    // 聚合端点异常（网络 / 未部署）→ 回退逐项目直连
    try {
      return await loadWorkflowProjectsLegacy(conn);
    } catch (e2) {
      const res: WfLoadResult = new WfLoadResult();
      res.apiOk = false;
      const he: AtWfError | null = e2 instanceof AtWfError ? e2 as AtWfError : null;
      if (he !== null) {
        if (he.status === 401 || he.status === 403) {
          res.failReason = 'auth';
        } else if (he.status === 404) {
          res.failReason = 'not_deployed';
        } else {
          res.failReason = 'error';
          res.failDetail = he.detail;
        }
      } else {
        res.failReason = 'error';
      }
      return res;
    }
  }
}

/** 项目工作流列表（30s 缓存 + 在飞去重；force 穿透 = 手动刷新） */
export function fetchWorkflowProjects(conn: AtConnection, force: boolean = false): Promise<WfLoadResult> {
  if (!force && wfCache !== null && Date.now() - wfCacheAt < WF_CACHE_TTL) {
    return Promise.resolve(wfCache);
  }
  if (!force && wfInFlight !== null) {
    return wfInFlight;
  }
  // acct 空不写统一缓存（防登出清不掉；进程内缓存仍生效）
  const acct: string = getStorageAcct();
  const ckey: string =
    acct.length > 0 ? atcKey(['wf', 'proj', acct, connLabel(conn)]) : '';
  const gen: number = wfCacheGen;
  const p: Promise<WfLoadResult> = doFetchWorkflowProjects(conn, force, ckey).then((res: WfLoadResult): WfLoadResult => {
    // 只缓存成功结果：把 401/超时/未部署的失败也缓存 30s，会让首屏偶发失败被钉住——
    // 轮询一直命中失败缓存 → 页面长期显示「Controller 正源不可用」，用户必须手点刷新
    //（force 穿透）才恢复。失败不入缓存后，下一次轮询就会真正重试并自愈。
    // stale 回退结果同样不入缓存（数据 = 旧快照，入缓存会刷 TTL 让旧值假装新鲜）。
    if (gen === wfCacheGen && res.apiOk && !res.stale) {
      wfCache = res;
      wfCacheAt = Date.now();
      if (ckey.length > 0) {
        lastWfAtcKey = ckey;
        // list 'events' cap 100（= WF_PROJECT_CAP）；取数侧留前 100 → newestFirst 留头
        void atcSet(ckey, wfResultPayloadOf(res),
          { ttlMs: WF_CACHE_TTL, acct: acct, cls: 'wf', list: 'events', newestFirst: true });
      }
    }
    if (gen === wfCacheGen) {
      wfInFlight = null;
    }
    return res;
  }).catch((e: Error): WfLoadResult => {
    if (gen === wfCacheGen) {
      wfInFlight = null;
    }
    const res: WfLoadResult = new WfLoadResult();
    res.apiOk = false;
    res.failReason = 'error';
    res.failDetail = e.message;
    return res;
  });
  wfInFlight = p;
  return p;
}
