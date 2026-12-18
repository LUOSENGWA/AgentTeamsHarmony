/*
 * Worker 插件只读域 —— 1:1 移植 Web api/domains/worker.ts plugins 段
 * （参照源只读；Web 经 workbench 后端代理，App 直连 controller 同款端点）。
 *
 * 端点（controller WorkerPlugins handler，只读代理）：
 *   GET /workers/{n}/plugins → 2xx {plugins:[{id,name,version,enabled,loaded,plugin_type}]}
 *
 * 版本门 / 降级（与 tools / wfiles 同型）：
 *   404 = 当前 controller 未注册该路由 → 入口能力探测隐藏卡（不报错弹窗）
 *   非 2xx 一律抛 AtRequestError('HTTP {code}')，调用方经 httpStatusOf 判别
 *
 * 字段直传：插件条目不含凭据（无 env/headers/command），后端原样透传，无脱敏。
 * 缓存：无（显式交互驱动新鲜度，同 fetchWorkerTools）。
 */
import { http } from '@kit.NetworkKit';
import { AtConnection } from '../ConnectionStore';
import { doAtRequest, okOf, jsonOf, AtRequestError } from '../ConnectionService';
import { objOf, strOf } from '../JsonUtil';
import { AT_CTRL } from './teamTypes';

// 已装插件条目（Web WorkerPluginEntry 同形；展示 4 列 id/name/version/enabled）
export class WorkerPluginInfo {
  id: string = '';
  name: string = '';
  version: string = '';
  // 缺失 = null（Web enabled?: boolean|null 同义 → 面板显「—」）
  enabled: boolean | null = null;
}

// GET /workers/{n}/plugins（只读列表；2xx → 条目数组；非 2xx 抛 AtRequestError，
// 404 由入口能力探测（TeamWorkerDetail loadDetails）判别隐藏卡）
export async function fetchWorkerPlugins(conn: AtConnection, name: string): Promise<WorkerPluginInfo[]> {
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(name)}/plugins`;
  const resp: http.HttpResponse = await doAtRequest(path, http.RequestMethod.GET, null, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const data: Record<string, Object> = jsonOf(resp);
  const out: WorkerPluginInfo[] = [];
  const raw: Object = data['plugins'];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const rec: Record<string, Object> | null = objOf(item);
      if (rec !== null) {
        out.push(parseWorkerPlugin(rec));
      }
    }
  }
  return out;
}

function parseWorkerPlugin(rec: Record<string, Object>): WorkerPluginInfo {
  const o: WorkerPluginInfo = new WorkerPluginInfo();
  o.id = strOf(rec, 'id', '');
  o.name = strOf(rec, 'name', '');
  o.version = strOf(rec, 'version', '');
  const ev: Object = rec['enabled'];
  o.enabled = typeof ev === 'boolean' ? ev as boolean : null;
  return o;
}
