/**
 * 依赖图视图偏好：按项目（runId）记忆折叠节点集 + 只看未完成开关。
 *
 * 口径同 WfViewMem / AtUiPrefs 同族：preferences 落盘（store 复用 agentteams.ui-prefs，
 * 键前缀区分）+ 进程内 Map 缓存——依赖图开关/折叠是高频交互，读走缓存不 await 磁盘，
 * 写内存即时、落盘异步 fire-and-forget（偏好是体验优化，落盘失败不影响交互）。
 */
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Context } from '@kit.AbilityKit';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'wfDagPrefs';
const STORE_NAME: string = 'agentteams.ui-prefs';
const KEY_COLLAPSE: string = 'dag-collapse:';
const KEY_ONLY_INCOMPLETE: string = 'dag-only-incomplete:';

/** 单个项目的依赖图偏好（缺省 = 全展开 + 显示全部） */
export class DagPrefs {
  collapsed: string[] = [];
  onlyIncomplete: boolean = false;
}

// 进程内缓存（runId → 偏好；load 完成或 remember 写入后即时可读）
const mem: Map<string, DagPrefs> = new Map();

/** 进程内当前值（未落盘前也能读到刚设的值；无记录 = 缺省全展开）。 */
export function dagPrefsCached(runId: string): DagPrefs {
  const hit: DagPrefs | undefined = mem.get(runId);
  if (hit !== undefined) {
    return hit;
  }
  const def: DagPrefs = new DagPrefs();
  mem.set(runId, def);
  return def;
}

/** 打开拓扑详情时读一次磁盘（幂等优先内存）。读失败按缺省处理。 */
export async function loadDagPrefs(context: Context, runId: string): Promise<DagPrefs> {
  const cached: DagPrefs | undefined = mem.get(runId);
  if (cached !== undefined) {
    return cached;
  }
  const out: DagPrefs = new DagPrefs();
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    const raw: preferences.ValueType = await store.get(KEY_COLLAPSE + runId, '');
    const s: string = typeof raw === 'string' ? raw : '';
    if (s.length > 0) {
      const parsed: Object = JSON.parse(s);
      if (Array.isArray(parsed)) {
        for (const item of parsed as Object[]) {
          if (typeof item === 'string') {
            out.collapsed.push(item);
          }
        }
      }
    }
    const raw2: preferences.ValueType = await store.get(KEY_ONLY_INCOMPLETE + runId, '0');
    out.onlyIncomplete = (typeof raw2 === 'string' ? raw2 : '0') === '1';
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'loadDagPrefs FAIL: %{public}s', e instanceof Error ? e.message : String(e));
    out.collapsed = [];
    out.onlyIncomplete = false;
  }
  mem.set(runId, out);
  return out;
}

/** 写偏好（内存即时、磁盘异步；与当前内存值相同则跳过）。 */
export function rememberDagPrefs(context: Context, runId: string, collapsed: string[], onlyIncomplete: boolean): void {
  const cur: DagPrefs | undefined = mem.get(runId);
  if (cur !== undefined
    && cur.onlyIncomplete === onlyIncomplete
    && sameCollapsed(cur.collapsed, collapsed)) {
    return;
  }
  const next: DagPrefs = new DagPrefs();
  next.collapsed = collapsed.slice();
  next.onlyIncomplete = onlyIncomplete;
  mem.set(runId, next);
  void persist(context, runId, collapsed, onlyIncomplete);
}

function sameCollapsed(a: string[], b: string[]): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) {
      return false;
    }
  }
  return true;
}

async function persist(context: Context, runId: string, collapsed: string[], onlyIncomplete: boolean): Promise<void> {
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    await store.put(KEY_COLLAPSE + runId, JSON.stringify(collapsed));
    await store.put(KEY_ONLY_INCOMPLETE + runId, onlyIncomplete ? '1' : '0');
    await store.flush();
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'persist FAIL: %{public}s', e instanceof Error ? e.message : String(e));
  }
}
