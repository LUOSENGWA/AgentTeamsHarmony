/*
 * 本地插件 · 知识库域 · 端点计算体
 * K2 合并探测切分/档案行解析 + 符号链接批量解析 + agents 计算/兜底 +
 * tree/file/ls 四分类计算（双通道 + WSF 兜底 + 严格 UTF-8）。
 */
import { http } from '@kit.NetworkKit';
import { AtConnection } from '../../ConnectionStore';
import {
  DialResult,
  headersForUrl,
  httpOnce,
  quote,
  utf8FromBytes
} from '../AtLocalCore';
import { boolOf, objOf, strOf } from '../../JsonUtil';
import {
  CAT_ORDER,
  CtlJsonResult,
  DockerResult,
  Entry,
  KB_MAX_FILE,
  KB_MAX_TAR,
  KbHttpError,
  KbTokenBase,
  PROFILE_FILES,
  SYMLINK_RESOLVE_CODE,
  TEXT_OK,
  TarFirstFile,
  WsfReadResult,
  ProfileEntry,
  SubSource,
  treeMergedScript
} from './kbTypes';
import {
  agentCmp,
  endsWithAny,
  intFloat,
  kbContainerName,
  kbIsSensitive,
  rsplitLast,
  splitLines,
  strCmp,
  wsfInAllowlist
} from './kbUtil';
import {
  ctlJson,
  kbDocker,
  kbExecFull,
  kbFindList,
  kbRequireToken,
  kbTarList,
  parseFindLines,
  tarEntries,
  tarFirstFile
} from './kbCtl';
import { kbDockerAvailable, kbLsWsfFallback, kbTreeWsfFallback, kbWorkspace, wsfReadFile } from './kbWsf';
import { t, tf } from '../../I18n';

// ---------- K2 合并探测 ----------

function kbSplitSections(out: string): Record<string, string> {
  const sections: Record<string, string> = {};
  let cur: string | null = null;
  for (const ln of splitLines(out)) {
    if (ln.startsWith('###SECTION:')) {
      cur = ln.slice('###SECTION:'.length).trim();
      if (sections[cur] === undefined) {
        sections[cur] = '';
      }
      continue;
    }
    if (cur === null) {
      continue;
    }
    const prev: string = sections[cur];
    sections[cur] = prev.length > 0 ? `${prev}\n${ln}` : ln;
  }
  return sections;
}

// 六档案 stat 段行解析：`<完整路径> <size> <mtime>`
function parseProfileLines(out: string): ProfileEntry[] {
  const entries: ProfileEntry[] = [];
  for (const ln of splitLines(out)) {
    const i2: number = ln.lastIndexOf(' ');
    if (i2 < 0) {
      continue;
    }
    const i1: number = ln.lastIndexOf(' ', i2 - 1);
    if (i1 < 0) {
      continue;
    }
    const full: string = ln.slice(0, i1);
    const sizeS: string = ln.slice(i1 + 1, i2);
    const mtimeS: string = ln.slice(i2 + 1);
    const name: string = rsplitLast(full);
    let inProfile: boolean = false;
    for (const pf of PROFILE_FILES) {
      if (pf === name) {
        inProfile = true;
        break;
      }
    }
    if (!inProfile) {
      continue;
    }
    entries.push({ path: name, name: name, size: intFloat(sizeS), mtime: intFloat(mtimeS) });
  }
  return entries;
}

// _kb_tree_merged_probe 移植：1 exec 四段探测；成功 → 四段原文；失败 → null
async function kbTreeMergedProbe(conn: AtConnection, token: string, base: string, container: string,
  ws: string): Promise<Record<string, string> | null> {
  const out: string | null = await kbExecFull(conn, token, base, container,
    ['sh', '-c', treeMergedScript(ws)], 90000);
  if (out === null || out.indexOf('###SECTION:end') < 0) {
    return null;
  }
  return kbSplitSections(out);
}

// 符号链接目标类型批量解析（tree/ls 共用）：目标=目录 → 转目录条目
async function resolveSymlinkDirs(conn: AtConnection, token: string, base: string, container: string,
  baseDir: string, names: string[], files: Record<string, Object>[],
  dirs: Record<string, Object>[], withCategory: boolean): Promise<void> {
  try {
    const targets: string[] = [];
    for (const nm of names) {
      targets.push(`${baseDir}/${nm}`);
    }
    const out: string | null = await kbExecFull(conn, token, base, container,
      ['python3', '-c', SYMLINK_RESOLVE_CODE, ...targets], 30000);
    const lines: string[] = out !== null ? splitLines(out) : [];
    const resolved: Record<string, string> = {};
    for (let i = 0; i < names.length && i < lines.length; i++) {
      resolved[names[i]] = lines[i];
    }
    for (let i = files.length - 1; i >= 0; i--) {
      let f: Record<string, Object> = files[i];
      const pending: Object = f['pending'];
      if (pending !== undefined) {
        // ArkTS 禁 delete：重建剔键（f 为 files 内共享引用，须回写槽位）
        const fNext: Record<string, Object> = {};
        for (const k of Object.keys(f)) {
          if (k !== 'pending') {
            fNext[k] = f[k];
          }
        }
        f = fNext;
        files[i] = f;
      }
      if (pending !== true) {
        continue;
      }
      const nm: string = strOf(f, 'name', '');
      const t: string = resolved[nm] !== undefined ? resolved[nm] : '';
      if (t === 'D') {
        const d: Record<string, Object> = {
          'path': strOf(f, 'path', ''),
          'name': nm,
          'isdir': true,
          'symlink': true
        };
        if (withCategory) {
          d['category'] = 'file';
        }
        dirs.push(d);
        files.splice(i, 1);
      }
    }
  } catch (e) {
    for (let i = 0; i < files.length; i++) {
      const f: Record<string, Object> = files[i];
      if (f['pending'] !== undefined) {
        const fNext: Record<string, Object> = {};
        for (const k of Object.keys(f)) {
          if (k !== 'pending') {
            fNext[k] = f[k];
          }
        }
        files[i] = fNext;
      }
    }
  }
}

// _kb_apply_runtime_fields 移植：runtime 判定字段透传（两路径共用唯一实现）
function applyRuntimeFields(found: Record<string, Record<string, Object>>, workers: Object[]): void {
  for (const wo of workers) {
    const w: Record<string, Object> | null = objOf(wo);
    if (w === null) {
      continue;
    }
    const wn: string = strOf(w, 'name', '');
    if (wn.length === 0 || found[wn] === undefined) {
      continue;
    }
    const rt: string = strOf(w, 'runtime', '');
    if (rt.length > 0) {
      found[wn]['runtime'] = rt;
    }
    if (boolOf(w, 'runtimeDeprecated', false)) {
      found[wn]['runtimeDeprecated'] = true;
    }
  }
}

// ---------- 端点计算体 ----------

// _kb_agents_compute 移植：Docker 容器列表 + Controller workers API 补 role/team
export async function kbAgentsCompute(conn: AtConnection): Promise<Record<string, Object>> {
  const t: KbTokenBase = kbRequireToken(conn);
  let containersRaw: ArrayBuffer | null = null;
  let st: number = 0;
  try {
    const r: DockerResult = await kbDocker(conn, t.token, t.base, '/containers/json', false, 40000);
    st = r.st;
    containersRaw = r.data;
  } catch (e) {
    return kbAgentsCtlFallback(conn, t.token, t.base);
  }
  if (st === 401 || st === 403 || st === 502) {
    return kbAgentsCtlFallback(conn, t.token, t.base);
  }
  if (st !== 200) {
    throw new KbHttpError(502, tf($r('app.string.at_kb_containers_fail'), st));
  }
  let containers: Object[] = [];
  try {
    const text: string = containersRaw !== null ? utf8FromBytes(containersRaw) : '[]';
    const p: Object = JSON.parse(text.length > 0 ? text : '[]');
    if (Array.isArray(p)) {
      containers = p as Object[];
    }
  } catch (e) {
    containers = [];
  }
  const found: Record<string, Record<string, Object>> = {};
  for (const co of containers) {
    const c: Record<string, Object> | null = objOf(co);
    if (c === null) {
      continue;
    }
    const namesRaw: Object = c['Names'];
    const names: string[] = [];
    if (Array.isArray(namesRaw)) {
      for (const no of namesRaw as Object[]) {
        names.push(typeof no === 'string' ? no as string : '');
      }
    }
    const name: string = (names.length > 0 ? names[0] : '').replace(/^\/+/, '');
    if (name === 'agentteams-manager') {
      found['manager'] = {
        'name': 'manager',
        'container': name,
        'state': strOf(c, 'State', ''),
        'kind': 'manager'
      };
    } else if (name.startsWith('agentteams-worker-')) {
      const wn: string = name.slice('agentteams-worker-'.length);
      if (wn.length > 0) {
        found[wn] = {
          'name': wn,
          'container': name,
          'state': strOf(c, 'State', ''),
          'kind': 'worker'
        };
      }
    }
  }
  // Controller workers API 补 role/team（失败降级 = 只有 name）
  try {
    const h: Record<string, string> = { 'Authorization': `Bearer ${t.token}` };
    const ah: Record<string, string> = headersForUrl(t.base, conn);
    for (const k of Object.keys(ah)) {
      h[k] = ah[k];
    }
    const r: DialResult = await httpOnce({
      url: `${t.base}/api/v1/workers`,
      method: http.RequestMethod.GET,
      body: null,
      rawBody: null,
      contentType: null,
      headers: h,
      // 插件 httpx 单一超时同时覆盖建连与读取（超时映射规则：connectMs = readMs）
      connectMs: 8000,
      readMs: 8000,
      binary: false
    });
    if (r.code === 200) {
      const payload: Object = JSON.parse(r.text);
      let workers: Object[] = [];
      if (Array.isArray(payload)) {
        workers = payload as Object[];
      } else {
        const rec: Record<string, Object> | null = objOf(payload);
        if (rec !== null) {
          const wRaw: Object = rec['workers'];
          if (Array.isArray(wRaw)) {
            workers = wRaw as Object[];
          }
        }
      }
      for (const wo of workers) {
        const w: Record<string, Object> | null = objOf(wo);
        if (w === null) {
          continue;
        }
        const wn: string = strOf(w, 'name', '');
        if (found[wn] !== undefined) {
          found[wn]['team'] = strOf(w, 'team', '');
          const roleRaw: string = strOf(w, 'role', 'worker');
          found[wn]['role'] = roleRaw === 'team_leader' ? 'leader'
            : (wn.toLowerCase().indexOf('critic') >= 0 ? 'critic' : 'worker');
        }
      }
      applyRuntimeFields(found, workers);
    }
  } catch (e) {
    // role/team 补全失败不致命
  }
  const agents: Record<string, Object>[] = Object.values(found).sort(agentCmp);
  return { 'agents': agents, 'count': agents.length };
}

// _kb_agents_ctl_fallback 移植：KB 形状兜底（Docker 通道不可用）
async function kbAgentsCtlFallback(conn: AtConnection, token: string,
  base: string): Promise<Record<string, Object>> {
  const r: CtlJsonResult = await ctlJson(conn, http.RequestMethod.GET, '/api/v1/workers', token, null, base);
  if (r.st !== 200) {
    throw new KbHttpError(502, tf($r('app.string.at_kb_workers_fail'), r.st));
  }
  let workers: Object[] = [];
  if (r.data !== null) {
    const wRaw: Object = r.data['workers'];
    if (Array.isArray(wRaw)) {
      workers = wRaw as Object[];
    }
  }
  const found: Record<string, Record<string, Object>> = {};
  for (const wo of workers) {
    const w: Record<string, Object> | null = objOf(wo);
    if (w === null) {
      continue;
    }
    const wn: string = strOf(w, 'name', '');
    if (wn.length === 0) {
      continue;
    }
    const roleRaw: string = strOf(w, 'role', 'worker');
    // Python `w.get("state") or w.get("phase") or ""` 语义：空串同样走 or 回退
    const stateV: string = strOf(w, 'state', '');
    const stateOut: string = stateV.length > 0 ? stateV : strOf(w, 'phase', '');
    found[wn] = {
      'name': wn,
      'container': `agentteams-worker-${wn}`,
      'state': stateOut,
      'kind': 'worker',
      'team': strOf(w, 'team', ''),
      'role': roleRaw === 'team_leader' ? 'leader'
        : (wn.toLowerCase().indexOf('critic') >= 0 ? 'critic' : 'worker')
    };
  }
  applyRuntimeFields(found, workers);
  found['manager'] = {
    'name': 'manager',
    'container': 'agentteams-manager',
    'state': '',
    'kind': 'manager',
    'team': '',
    'role': 'leader'
  };
  const agents: Record<string, Object>[] = Object.values(found).sort(agentCmp);
  return { 'agents': agents, 'count': agents.length };
}

// _kb_all_agents 移植：全部 Agent 名（worker 容器 + manager）
export async function kbAllAgents(conn: AtConnection, token: string, base: string): Promise<string[]> {
  const r: DockerResult = await kbDocker(conn, token, base, '/containers/json', false, 40000);
  if (r.st !== 200) {
    throw new KbHttpError(502, t($r('app.string.at_kb_docker_unreachable')));
  }
  const text: string = r.data !== null ? utf8FromBytes(r.data) : '[]';
  let containers: Object[] = [];
  const p: Object = JSON.parse(text.length > 0 ? text : '[]');
  if (Array.isArray(p)) {
    containers = p as Object[];
  }
  const names: string[] = [];
  for (const co of containers) {
    const c: Record<string, Object> | null = objOf(co);
    if (c === null) {
      continue;
    }
    const namesRaw: Object = c['Names'];
    const first: string = (() => {
      if (Array.isArray(namesRaw) && (namesRaw as Object[]).length > 0) {
        const v: Object = (namesRaw as Object[])[0];
        return typeof v === 'string' ? v as string : '';
      }
      return '';
    })();
    const nm: string = first.replace(/^\/+/, '');
    if (nm === 'agentteams-manager') {
      names.push('manager');
    } else if (nm.startsWith('agentteams-worker-')) {
      names.push(nm.slice('agentteams-worker-'.length));
    }
  }
  return names;
}

// _kb_tree_compute 移植：四分类（档案/日记/知识库/文件）+ 双通道 + K2 合并探测
export async function kbTreeCompute(conn: AtConnection, agent: string): Promise<Record<string, Object>> {
  const t: KbTokenBase = kbRequireToken(conn);
  const token: string = t.token;
  const base: string = t.base;
  const container: string = kbContainerName(agent);
  if (agent !== 'manager' && !(await kbDockerAvailable(conn, token, base, container))) {
    return kbTreeWsfFallback(conn, token, base, agent);
  }
  const ws: string = await kbWorkspace(conn, token, base, agent);
  const files: Record<string, Object>[] = [];
  const dirs: Record<string, Object>[] = [];
  const seen: Record<string, number> = {};

  // K2 合并探测（1 exec）；通道挂/无收尾标记 → 下方双通道 fallback 整段照跑
  let entries: Entry[] | null = null;
  let memEntries: Entry[] | null = null;
  let digEntries: Entry[] | null = null;
  let profileEntries: ProfileEntry[] | null = null;
  const merged: Record<string, string> | null =
    await kbTreeMergedProbe(conn, token, base, container, ws);
  if (merged !== null) {
    entries = parseFindLines(merged['top'] !== undefined ? merged['top'] : '');
    memEntries = parseFindLines(merged['memory'] !== undefined ? merged['memory'] : '');
    digEntries = parseFindLines(merged['digest'] !== undefined ? merged['digest'] : '');
    profileEntries = parseProfileLines(merged['profile'] !== undefined ? merged['profile'] : '');
  }
  if (entries === null) {
    entries = await kbFindList(conn, token, base, container, ws, 1);
    if (entries === null) {
      entries = await kbTarList(conn, token, base, container, ws, 1, true);
    }
    memEntries = await kbFindList(conn, token, base, container, `${ws}/memory`, null);
    if (memEntries === null) {
      memEntries = await kbTarList(conn, token, base, container, `${ws}/memory`, null, false);
    }
    digEntries = await kbFindList(conn, token, base, container, `${ws}/digest`, null);
    if (digEntries === null) {
      digEntries = await kbTarList(conn, token, base, container, `${ws}/digest`, null, false);
    }
  }

  // ① 顶层：档案（6 默认 md）+ 文件（其余文件 + 目录条目）
  const symlinkNames: string[] = [];
  for (const e of entries !== null ? entries : []) {
    const name: string = e.rel;
    if (name.startsWith('.') || name === 'memory' || name === 'digest' || kbIsSensitive(name, name)) {
      continue;
    }
    if (seen[name] !== undefined) {
      continue;
    }
    seen[name] = 1;
    if (e.type === 'd') {
      const d: Record<string, Object> = {
        'path': name, 'name': name, 'isdir': true, 'category': 'file'
      };
      dirs.push(d);
    } else if (e.type === 'l') {
      const f: Record<string, Object> = {
        'path': name, 'name': name, 'size': e.size, 'mtime': e.mtime,
        'category': 'file', 'openable': false, 'symlink': true, 'pending': true
      };
      symlinkNames.push(name);
      files.push(f);
    } else {
      const f: Record<string, Object> = {
        'path': name, 'name': name, 'size': e.size, 'mtime': e.mtime,
        'category': PROFILE_FILES.indexOf(name) >= 0 ? 'profile' : 'file',
        'openable': endsWithAny(name, TEXT_OK)
      };
      files.push(f);
    }
  }
  if (symlinkNames.length > 0) {
    await resolveSymlinkDirs(conn, token, base, container, ws, symlinkNames, files, dirs, true);
  }

  // ②③ 日记（memory/**）+ 知识库（digest/**）：只列文件（目录不单独成条目）
  const subs: SubSource[] = [
    { sub: 'memory', cat: 'daily', src: memEntries },
    { sub: 'digest', cat: 'digest', src: digEntries }
  ];
  for (const s of subs) {
    for (const e of s.src !== null ? s.src : []) {
      if (e.type !== 'f' && e.type !== 'l') {
        continue;
      }
      const rel: string = `${s.sub}/${e.rel}`;
      const nm: string = rsplitLast(e.rel);
      let hidden: boolean = false;
      for (const q of e.rel.split('/')) {
        if (q.startsWith('.')) {
          hidden = true;
          break;
        }
      }
      if (kbIsSensitive(nm, rel) || hidden) {
        continue;
      }
      if (seen[rel] !== undefined) {
        continue;
      }
      seen[rel] = 1;
      const f: Record<string, Object> = {
        'path': rel, 'name': nm, 'size': e.size, 'mtime': e.mtime,
        'category': s.cat,
        'openable': e.type === 'f' && endsWithAny(nm, TEXT_OK)
      };
      files.push(f);
    }
  }

  // ④ 兼容旧逻辑：六档案未随顶层出现者（布局差异兜底）
  if (profileEntries === null) {
    for (const sub of PROFILE_FILES) {
      if (seen[sub] !== undefined) {
        continue;
      }
      const r: DockerResult = await kbDocker(conn, token, base,
        `/containers/${container}/archive?path=${quote(ws + '/' + sub, '/')}`, false, 60000);
      if ((r.st !== 200 && r.st !== 304) || r.data === null || r.data.byteLength === 0) {
        continue;
      }
      for (const te of tarEntries(r.data)) {
        const rel: string = te.path;
        const p: string = rel.length > 0 ? `${sub}/${rel}` : sub;
        const nm: string = te.name.length > 0 ? te.name : rsplitLast(p);
        if (kbIsSensitive(nm, p)) {
          continue;
        }
        if (seen[p] !== undefined) {
          continue;
        }
        seen[p] = 1;
        const f: Record<string, Object> = {
          'path': p, 'name': te.name, 'size': te.size, 'mtime': te.mtime,
          'category': 'profile', 'openable': true
        };
        files.push(f);
      }
    }
  } else {
    for (const e of profileEntries) {
      if (seen[e.path] !== undefined) {
        continue;
      }
      seen[e.path] = 1;
      const f: Record<string, Object> = {
        'path': e.path, 'name': e.name, 'size': e.size, 'mtime': e.mtime,
        'category': 'profile', 'openable': true
      };
      files.push(f);
    }
  }

  // 排序：分类优先 → 可打开优先 → 路径
  files.sort((a: Record<string, Object>, b: Record<string, Object>): number => {
    const ca: number = CAT_ORDER[strOf(a, 'category', 'file')] !== undefined
      ? CAT_ORDER[strOf(a, 'category', 'file')] : 3;
    const cb: number = CAT_ORDER[strOf(b, 'category', 'file')] !== undefined
      ? CAT_ORDER[strOf(b, 'category', 'file')] : 3;
    if (ca !== cb) {
      return ca - cb;
    }
    const oa: number = boolOf(a, 'openable', false) ? 0 : 1;
    const ob: number = boolOf(b, 'openable', false) ? 0 : 1;
    if (oa !== ob) {
      return oa - ob;
    }
    return strCmp(strOf(a, 'path', ''), strOf(b, 'path', ''));
  });
  const keep: Record<string, Object>[] = files.slice(0, 300);
  const keepDirs: Record<string, Object>[] = dirs.slice(0, 60);
  return {
    'agent': agent,
    'workspace': ws,
    'files': keep,
    'dirs': keepDirs,
    'count': keep.length
  };
}

// _kb_file_compute 移植：tar 解包 → UTF-8 文本（二进制/超限拒）
export async function kbFileCompute(conn: AtConnection, agent: string, path: string): Promise<Record<string, Object>> {
  const t: KbTokenBase = kbRequireToken(conn);
  const container: string = kbContainerName(agent);
  // #1208 兜底（worker only）：Docker 不可用且 path 在 allowlist
  if (agent !== 'manager' && wsfInAllowlist(path)) {
    if (!(await kbDockerAvailable(conn, t.token, t.base, container))) {
      const res: WsfReadResult | null = await wsfReadFile(conn, t.token, t.base, agent, path);
      if (res === null) {
        // 复用既有 i18n 键 at_kb_file_not_found_path（base 值逐字相同）；
        // 本函数内 const t: KbTokenBase 遮蔽 i18n t，故用 tf。
        throw new KbHttpError(404, tf($r('app.string.at_kb_file_not_found_path'), path));
      }
      const payload: Record<string, Object> = {
        'path': path, 'size': res.size, 'content': res.text, 'source': 'controller'
      };
      return payload;
    }
  }
  const ws: string = await kbWorkspace(conn, t.token, t.base, agent);
  const r: DockerResult = await kbDocker(conn, t.token, t.base,
    `/containers/${container}/archive?path=${quote(ws + '/' + path, '/')}`, false, 60000);
  if ((r.st !== 200 && r.st !== 304) || r.data === null || r.data.byteLength === 0) {
    throw new KbHttpError(404, tf($r('app.string.at_kb_file_not_found_path'), path));
  }
  if (r.data.byteLength > KB_MAX_TAR) {
    throw new KbHttpError(413, tf($r('app.string.at_kb_file_tar_too_big')));
  }
  const ff: TarFirstFile = tarFirstFile(r.data);
  if (ff.size > KB_MAX_FILE) {
    throw new KbHttpError(413, tf($r('app.string.at_kb_file_too_big_preview')));
  }
  let text: string;
  if (ff.content === null) {
    text = '';
  } else {
    try {
      text = utf8Strict(ff.content);
    } catch (e) {
      throw new KbHttpError(415, tf($r('app.string.at_kb_binary_preview_unsupported')));
    }
  }
  return { 'path': path, 'size': ff.size, 'content': text };
}

// 严格 UTF-8 校验（插件 content.decode("utf-8") 语义：非法序列 → 415）
function utf8Strict(buf: ArrayBuffer): string {
  const u8: Uint8Array = new Uint8Array(buf);
  const n: number = u8.length;
  let i: number = 0;
  while (i < n) {
    const c: number = u8[i];
    if (c < 0x80) {
      i += 1;
      continue;
    }
    let need: number;
    let cp: number;
    if (c >= 0xc2 && c <= 0xdf) {
      need = 1;
      cp = c & 0x1f;
    } else if (c >= 0xe0 && c <= 0xef) {
      need = 2;
      cp = c & 0x0f;
    } else if (c >= 0xf0 && c <= 0xf4) {
      need = 3;
      cp = c & 0x07;
    } else {
      throw new Error('invalid utf-8 lead byte');
    }
    if (i + need >= n) {
      throw new Error('truncated utf-8 sequence');
    }
    for (let j = 1; j <= need; j++) {
      const tr: number = u8[i + j];
      if ((tr & 0xc0) !== 0x80) {
        throw new Error('invalid utf-8 continuation');
      }
      cp = (cp << 6) | (tr & 0x3f);
    }
    i += 1 + need;
  }
  return utf8FromBytes(buf);
}

// kb_ls 计算体（懒加载：一级目录）
export async function kbLsCompute(conn: AtConnection, agent: string, dir: string): Promise<Record<string, Object>> {
  const t: KbTokenBase = kbRequireToken(conn);
  const container: string = kbContainerName(agent);
  if (agent !== 'manager' && !(await kbDockerAvailable(conn, t.token, t.base, container))) {
    return kbLsWsfFallback(conn, t.token, t.base, agent, dir);
  }
  const ws: string = await kbWorkspace(conn, t.token, t.base, agent);
  const target: string = dir.length > 0 ? `${ws}/${dir}` : ws;
  let entries: Entry[] | null = await kbFindList(conn, t.token, t.base, container, target, 1);
  if (entries === null) {
    entries = await kbTarList(conn, t.token, t.base, container, target, 1, true);
    if (entries === null) {
      // at_kb_dir_not_found 键（kbWsf 三处复用同键）；内嵌兜底「（工作区顶层）」
      // 单独成键 at_kb_ws_top。本函数内 const t: KbTokenBase 遮蔽 i18n t，故用 tf。
      throw new KbHttpError(404, tf($r('app.string.at_kb_dir_not_found'),
        dir.length > 0 ? dir : tf($r('app.string.at_kb_ws_top'))));
    }
  } else if (entries.length === 0) {
    // 「通道正常但输出空」以 HEAD 探针区分空目录（200/304）与不存在（404）
    const head: DockerResult = await kbDocker(conn, t.token, t.base,
      `/containers/${container}/archive?path=${quote(target, '/')}`, true, 20000);
    if (head.st !== 200 && head.st !== 304) {
      throw new KbHttpError(404, tf($r('app.string.at_kb_dir_not_found'),
        dir.length > 0 ? dir : tf($r('app.string.at_kb_ws_top'))));
    }
  }
  const own: string = rsplitLast(target.replace(/\/+$/, ''));
  const files: Record<string, Object>[] = [];
  const dirsMap: Record<string, Record<string, Object>> = {};
  const symlinkNames: string[] = [];
  for (const e of entries !== null ? entries : []) {
    const name: string = e.rel;
    if (name.length === 0 || name.startsWith('.') ||
      kbIsSensitive(name, dir.length > 0 ? `${dir}/${name}` : name)) {
      continue;
    }
    if (e.type === 'd' && name === own) {
      continue;
    }
    const rel: string = dir.length > 0 ? `${dir}/${name}` : name;
    if (e.type === 'd') {
      if (dirsMap[name] === undefined) {
        dirsMap[name] = { 'path': rel, 'name': name, 'isdir': true };
      }
    } else if (e.type === 'l') {
      symlinkNames.push(name);
      const f: Record<string, Object> = {
        'path': rel, 'name': name, 'size': e.size, 'mtime': e.mtime,
        'category': 'file', 'openable': false, 'symlink': true, 'pending': true
      };
      files.push(f);
    } else {
      const f: Record<string, Object> = {
        'path': rel, 'name': name, 'size': e.size, 'mtime': e.mtime,
        'category': 'file',
        'openable': endsWithAny(name, TEXT_OK)
      };
      files.push(f);
    }
  }
  if (symlinkNames.length > 0) {
    const dirsArr: Record<string, Object>[] = Object.values(dirsMap);
    await resolveSymlinkDirs(conn, t.token, t.base, container, target.replace(/\/+$/, ''),
      symlinkNames, files, dirsArr, false);
    for (const d of dirsArr) {
      dirsMap[strOf(d, 'name', '')] = d;
    }
  }
  files.sort((a: Record<string, Object>, b: Record<string, Object>): number => {
    const oa: number = boolOf(a, 'openable', false) ? 0 : 1;
    const ob: number = boolOf(b, 'openable', false) ? 0 : 1;
    if (oa !== ob) {
      return oa - ob;
    }
    return strCmp(strOf(a, 'path', ''), strOf(b, 'path', ''));
  });
  const dirList: Record<string, Object>[] = Object.values(dirsMap)
    .sort((a: Record<string, Object>, b: Record<string, Object>): number =>
      strCmp(strOf(a, 'path', ''), strOf(b, 'path', '')));
  return {
    'agent': agent,
    'dir': dir,
    'files': files.slice(0, 300),
    'dirs': dirList.slice(0, 120)
  };
}
