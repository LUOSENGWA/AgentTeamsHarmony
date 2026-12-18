/*
 * 团队共享文件数据面服务层（Web api.ts fetchTeamFiles/fetchTeamFileText 对齐）：
 * 本地插件端点 /team-files | /team-file（connector team_files_api.py 的 ETS
 * 端口，见 services/local/AtLocalTeamFiles）——Controller Docker 代理 ×
 * 管理员 token，team→worker 容器→shared 根。
 */
import { http } from '@kit.NetworkKit';
import { AtConnection } from './ConnectionStore';
import { doAtRequest } from './ConnectionService';

export interface TeamFileEntry {
  /** 裸名（目录/文件）。 */
  name: string;
  /** shared 根相对键（目录导航用）。 */
  key: string;
  /** true=目录（或符号链接目录），可进入。 */
  isPrefix: boolean;
  /** 文件字节数（目录恒 0）。 */
  size: number;
}

// 非 2xx 错误体 detail 提取（FastAPI 形状 {"detail": ...}）。
// 与共享 HttpErrorText.httpDetailOf 语义不等价：无 detail 时回退 `HTTP {code}`，
// 调用方 `throw new Error(detailOf(resp))` 依赖非空文案；保留本地实现，不强行合并。
function detailOf(resp: http.HttpResponse): string {
  const r: Object = resp.result;
  if (typeof r === 'string') {
    try {
      const p: Object = JSON.parse(r as string);
      if (typeof p === 'object' && p !== null) {
        const d: Object = (p as Record<string, Object>)['detail'];
        if (typeof d === 'string') {
          return d as string;
        }
      }
    } catch (e) {
      // 非 JSON 错误体——仅带状态码
    }
  }
  return `HTTP ${resp.responseCode}`;
}

/** 列取团队共享目录一层（非递归）；prefix 为空=根。 */
export async function fetchTeamFiles(conn: AtConnection, team: string, prefix: string): Promise<TeamFileEntry[]> {
  const q: string = `team=${encodeURIComponent(team)}` +
    (prefix.length > 0 ? `&prefix=${encodeURIComponent(prefix)}` : '');
  const resp: http.HttpResponse = await doAtRequest(`/team-files?${q}`, http.RequestMethod.GET, null, conn);
  if (resp.responseCode !== 200) {
    throw new Error(detailOf(resp));
  }
  const raw: Object = resp.result as Object;
  if (!Array.isArray(raw)) {
    return [];
  }
  const out: TeamFileEntry[] = [];
  for (const e of raw as Object[]) {
    if (typeof e !== 'object' || e === null) {
      continue;
    }
    const o: Record<string, Object> = e as Record<string, Object>;
    const name: string = typeof o['name'] === 'string' ? o['name'] as string : '';
    const key: string = typeof o['key'] === 'string' ? o['key'] as string : '';
    if (name.length === 0 || key.length === 0) {
      continue;
    }
    const ent: TeamFileEntry = {
      name: name,
      key: key,
      isPrefix: o['isPrefix'] === true,
      size: typeof o['size'] === 'number' ? o['size'] as number : 0
    };
    out.push(ent);
  }
  return out;
}

/** 读团队共享单文件文本预览（后端 415 二进制 / 413 超限 / 404 缺失）。 */
export async function fetchTeamFileText(conn: AtConnection, team: string, key: string): Promise<string> {
  const q: string = `team=${encodeURIComponent(team)}&key=${encodeURIComponent(key)}`;
  const resp: http.HttpResponse = await doAtRequest(`/team-file?${q}`, http.RequestMethod.GET, null, conn);
  if (resp.responseCode !== 200) {
    throw new Error(detailOf(resp));
  }
  return typeof resp.result === 'string' ? resp.result as string : '';
}
