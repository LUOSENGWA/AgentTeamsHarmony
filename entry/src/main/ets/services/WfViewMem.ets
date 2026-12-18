/**
 * 工作流视图记忆（用户偏好）：两个视图页签（看板 / 拓扑）的当前视图 + 详情视图选中的项目。
 *
 * 口径来自插件（WorkbenchPage 的 wfView / wfTopo，注释「工作流页 tab 记忆（用户『点开过的 tab
 * 加上记忆』）」）：视图与「拓扑/卡片选中的项目」都要记忆，下次进工作流页签落回上次状态。
 * 写走 preferences（与会话草稿 / 连接存储同族设施）；读走进程内缓存 —— 视图切换是高频交互，
 * 不能每次 await 磁盘。
 */
import { preferences } from '@kit.ArkData';
import { Context } from '@kit.AbilityKit';

const STORE_NAME: string = 'agentteams.wfview';
const KEY_VIEW: string = 'view';
const KEY_RUN: string = 'runId';
const KEY_RAIL: string = 'railW';

let memView: string = '';
let memRun: string = '';
let memRailW: number = 0;
let loaded: boolean = false;

export interface WfViewMem {
  view: string;
  runId: string;
  // 宽屏 master-detail 左轨宽度（0 = 无记忆，宿主回落默认值）
  railW: number;
}

/** 进程内当前值（未落盘前也能读到刚设的值）。 */
export function wfViewMem(): WfViewMem {
  return { view: memView, runId: memRun, railW: memRailW };
}

/** 进工作流页签时读一次磁盘（幂等）。读失败按「无记忆」处理，视图回落默认值。 */
export async function loadWfViewMem(context: Context): Promise<void> {
  if (loaded) {
    return;
  }
  loaded = true;
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    const v: preferences.ValueType = await store.get(KEY_VIEW, '');
    const r: preferences.ValueType = await store.get(KEY_RUN, '');
    const w: preferences.ValueType = await store.get(KEY_RAIL, 0);
    memView = typeof v === 'string' ? v as string : '';
    memRun = typeof r === 'string' ? r as string : '';
    memRailW = typeof w === 'number' ? w as number : 0;
  } catch (e) {
    memView = '';
    memRun = '';
    memRailW = 0;
  }
}

/** 写记忆（内存即时、磁盘异步；记忆是体验优化，落盘失败不影响交互）。 */
export function rememberWfView(context: Context, view: string, runId: string): void {
  if (view === memView && runId === memRun) {
    return;
  }
  memView = view;
  memRun = runId;
  void persist(context, view, runId);
}

/** 写左轨宽度记忆（拖拽结束才调用；内存即时、磁盘异步）。 */
export function rememberWfRailW(context: Context, w: number): void {
  if (w === memRailW) {
    return;
  }
  memRailW = w;
  void persistRail(context, w);
}

async function persist(context: Context, view: string, runId: string): Promise<void> {
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    await store.put(KEY_VIEW, view);
    await store.put(KEY_RUN, runId);
    await store.flush();
  } catch (e) {
    // 忽略：下次交互再写
  }
}

async function persistRail(context: Context, w: number): Promise<void> {
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    await store.put(KEY_RAIL, w);
    await store.flush();
  } catch (e) {
    // 忽略：下次交互再写
  }
}
