/*
 * AtNodeVersion.ets —— per-node 版本面（插件 node_version_api.py + WorkerManage 版本徽章移植）。
 *
 * 三个版本概念（10/17 口径纠偏：镜像 tag 是 AgentTeams 发布版本，不是运行时版本）：
 *   - AgentTeams 版本 = Worker/Manager CRD image 的镜像 tag（imageTag 去 registry 前缀）；
 *   - 运行时版本     = 容器内运行时实际版本——Controller docker 代理 exec 探测
 *                      （qwenpaw 包元数据优先，openclaw --version 兜底）。宿主
 *                      QwenPaw 版本 ≠ worker 内版本，必须 per-node 探测；
 *   - Controller 自报版本（GET /api/v1/version）——源码构建回 "dev"，只作
 *                      页头徽章的兜底参考（无镜像 tag 且非 dev 才用）。
 *
 * 数据面 = 移动端直拨 Controller（与插件进程 GatedAsyncClient 拨 Controller 等价，
 * 不经过 /api/ 前缀代理——docker 代理路径在 /docker/ 下）：
 *   1. GET  /docker/v1.41/containers/json?all=true   容器名清单（60s 缓存）
 *   2. POST /docker/v1.41/containers/{c}/exec        固定探测命令（零用户输入）
 *   3. POST /docker/v1.41/exec/{eid}/start           响应 = docker 流帧（8 字节头+载荷）
 *
 * 缓存口径（插件同款）：探测结果 10min + in-flight 去重；容器名清单 60s
 * （清单不可用 → 仅信候选名，approval 域同款约定）。L1 only：无管理员
 * token 不拨号（页面侧 hasToken 门控；服务侧无 token 直接报错）。
 */

import { http } from '@kit.NetworkKit';
import { AtAddress, AtConnection } from './ConnectionStore';
import {
  DialResult,
  httpOnce,
  quote,
  baseUrlOf,
  headersForUrl,
  orderedAddresses,
  markWorking,
  classifyError,
  utf8FromBytes,
  effectiveControllerToken
} from './local/AtLocalCore';
import { doAtRequest } from './ConnectionService';
import { t, tf } from './I18n';

// ---------- 类型 ----------

export class ControllerVersion {
  controller: string = '';
  kubeMode: string = '';
}

export class NodeVersion {
  kind: string = '';
  name: string = '';
  runtime: string = '';
  agentteamsVersion: string = '';
  image: string = '';
  runtimeVersion: string = '';
  runtimeVersionError: string = '';
  probedAt: number = 0;
}

// ---------- 常量（插件 node_version_api.py 同款） ----------

const RESULT_TTL_MS: number = 600000;    // 探测结果缓存 10min（慢变事实）
const DOCKER_LIST_TTL_MS: number = 60000; // 容器名清单缓存 60s
const VER_TTL_MS: number = 60000;        // /api/v1/version 缓存 60s（Web cachedRequest 60000）
const CTL_READ_MS: number = 20000;       // 清单 / exec 建读超时（插件 GatedAsyncClient 20s）
const EXEC_READ_MS: number = 25000;      // exec start 读超时（插件 GatedAsyncClient 25s）
const CONNECT_MS: number = 30000;

// 容器名合法域（插件 _CONTAINER_RE 同款；exec 路径段拼接前校验）
const CONTAINER_NAME_RE: RegExp = /^[a-zA-Z0-9][a-zA-Z0-9_.\-]{0,127}$/;
// 版本号形态：数字开头 + 常规版本字符（拒绝 exec 吐出的杂散行）
const VERSION_RE: RegExp = /^[0-9][0-9A-Za-z.+\-]{0,63}$/;

// 固定探测命令（零用户输入）：qwenpaw 族优先（/opt/venv 双 venv + 系统 python3），
// openclaw 原生 --version 兜底；与插件 _PROBE_CMD 逐字一致
const PROBE_CMD: string =
  'v=""; ' +
  'for p in /opt/venv/qwenpaw/bin/python3 /opt/venv/copaw/bin/python3 python3; do ' +
  '  v=$("$p" -c \'import importlib.metadata as m; print(m.version("qwenpaw"))\' 2>/dev/null) && break; ' +
  'done; ' +
  'if [ -n "$v" ]; then printf "%s" "$v"; exit 0; fi; ' +
  'if command -v openclaw >/dev/null 2>&1; then openclaw --version 2>/dev/null | head -n1; exit 0; fi; ' +
  "printf ''";

// ---------- 镜像 tag ----------

// 镜像引用 → 版本 tag（Web api.ts imageTag 同款）：先切最后一个 '/' 再取最后
// ':' 之后的段（registry:5000 端口不误判）；无 tag → 原样返回仓库名
export function imageTag(image: string): string {
  if (image.length === 0) {
    return '';
  }
  const slash: number = image.lastIndexOf('/');
  const rest: string = image.slice(slash >= 0 ? slash + 1 : 0);
  const i: number = rest.lastIndexOf(':');
  return i > 0 ? rest.slice(i + 1) : rest;
}

// 端点侧 tag 口径（插件 _image_tag 同款）：无 tag → ''，且去 v 前缀
// （仅容器名消歧与 NodeVersion.agentteamsVersion 用，UI 显示用 imageTag）
function imageTagV(image: string): string {
  if (image.length === 0) {
    return '';
  }
  const slash: number = image.lastIndexOf('/');
  const rest: string = image.slice(slash >= 0 ? slash + 1 : 0);
  const i: number = rest.lastIndexOf(':');
  if (i <= 0) {
    return '';
  }
  let tag: string = rest.slice(i + 1);
  while (tag.length > 0 && tag.charAt(0) === 'v') {
    tag = tag.slice(1);
  }
  return tag;
}

// 镜像原始 tag（不切 registry、不去 v；容器名消歧的比对侧）
function rawTag(image: string): string {
  if (image.length === 0) {
    return '';
  }
  const slash: number = image.lastIndexOf('/');
  const rest: string = image.slice(slash >= 0 ? slash + 1 : 0);
  const i: number = rest.lastIndexOf(':');
  return i >= 0 ? rest.slice(i + 1) : rest;
}

// ---------- /api/v1/version（60s 缓存） ----------

class VerCache {
  ts: number = 0;
  data: ControllerVersion = new ControllerVersion();
}

let verCache: VerCache = new VerCache();
// 账号/连接代际号：resetNodeVersionCaches 递增；旧代际在途探测不得回写缓存
let nvGen: number = 0;

// 账号切换/登出：清控制器版本、Docker 容器名清单、节点运行时版本缓存
export function resetNodeVersionCaches(): void {
  nvGen++;
  verCache = new VerCache();
  dockerListCache = new DockerListCache();
  verCacheMap.clear();
  inflight.clear();
}

export async function fetchControllerVersion(conn: AtConnection): Promise<ControllerVersion> {
  const gen: number = nvGen;
  const now: number = Date.now();
  if (now - verCache.ts < VER_TTL_MS) {
    return verCache.data;
  }
  const resp = await doAtRequest('/api/v1/version', http.RequestMethod.GET, null, conn);
  if (resp.responseCode !== 200) {
    throw new Error(`Controller ${resp.responseCode}`);
  }
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    throw new Error(t($r('app.string.at_node_ver_resp_not_json')));
  }
  const data: Record<string, Object> = JSON.parse(result) as Record<string, Object>;
  const out: ControllerVersion = new ControllerVersion();
  out.controller = typeof data['controller'] === 'string' ? data['controller'] as string : '';
  out.kubeMode = typeof data['kubeMode'] === 'string' ? data['kubeMode'] as string : '';
  if (gen === nvGen) {
    verCache.ts = now;
    verCache.data = out;
  }
  return out;
}

// ---------- 容器名清单（60s 缓存） ----------

class DockerNameEntry {
  name: string = '';
  image: string = '';
}

class DockerListCache {
  data: DockerNameEntry[] = [];
  ts: number = 0;
  loaded: boolean = false;
}

let dockerListCache: DockerListCache = new DockerListCache();

class CtlGetOutcome {
  code: number = 0;
  resp: DialResult | null = null;
  err: string = '';
}

// controller 地址 failover GET（插件 _ctl_get 同款：确定性 4xx 停手、5xx/异常换址）
async function ctlGet(conn: AtConnection, token: string, path: string, query: string,
  readMs: number): Promise<CtlGetOutcome> {
  const out: CtlGetOutcome = new CtlGetOutcome();
  const bases: AtAddress[] = orderedAddresses(conn, 'controller');
  if (bases.length === 0) {
    out.err = t($r('app.string.at_local_ctl_addr_missing'));
    return out;
  }
  let lastErr: string = t($r('app.string.at_local_no_address'));
  for (const base of bases) {
    const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const authH: Record<string, string> = headersForUrl(baseUrlOf(base), conn);
    for (const k of Object.keys(authH)) {
      h[k] = authH[k];
    }
    const q: string = query.length > 0 ? `?${query}` : '';
    try {
      const resp: DialResult = await httpOnce({
        url: `${baseUrlOf(base)}${quote(path, '/._-~')}${q}`,
        method: http.RequestMethod.GET,
        body: null,
        rawBody: null,
        contentType: null,
        headers: h,
        connectMs: CONNECT_MS,
        readMs: readMs,
        binary: false
      });
      if (resp.code === 200) {
        out.code = resp.code;
        out.resp = resp;
        markWorking('controller', baseUrlOf(base));
        return out;
      }
      if (resp.code < 500) {
        out.code = resp.code;
        out.resp = resp;
        return out;
      }
      lastErr = `Controller ${resp.code}`;
    } catch (e) {
      lastErr = tf($r('app.string.at_node_req_failed'), classifyError(e as Error));
    }
  }
  out.err = lastErr;
  return out;
}

// 容器名清单刷新（60s 缓存；失败留空清单 = 仅信候选名，插件同款）
async function loadDockerList(conn: AtConnection, token: string): Promise<void> {
  const gen: number = nvGen;
  const now: number = Date.now();
  if (dockerListCache.loaded && now - dockerListCache.ts < DOCKER_LIST_TTL_MS) {
    return;
  }
  let ok: boolean = false;
  try {
    const r: CtlGetOutcome = await ctlGet(conn, token, '/docker/v1.41/containers/json', 'all=true', CTL_READ_MS);
    if (r.code === 200 && r.resp !== null) {
      const parsed: Object = JSON.parse(r.resp.text);
      if (Array.isArray(parsed)) {
        const fresh: DockerNameEntry[] = [];
        for (const item of parsed as Object[]) {
          if (item !== null && typeof item === 'object') {
            const rec: Record<string, Object> = item as Record<string, Object>;
            const e: DockerNameEntry = new DockerNameEntry();
            const names: Object = rec['Names'];
            if (Array.isArray(names) && (names as Object[]).length > 0 &&
              typeof (names as Object[])[0] === 'string') {
              e.name = ((names as Object[])[0] as string).replace(/^\//, '');
            }
            e.image = typeof rec['Image'] === 'string' ? rec['Image'] as string : '';
            fresh.push(e);
          }
        }
        if (gen === nvGen) {
          dockerListCache.data = fresh;
        }
        ok = true;
      }
    }
  } catch (e) {
    // 清单不可用 → 仅候选（下方 ok=false 路径）
  }
  if (!ok) {
    if (gen === nvGen) {
      dockerListCache.data = [];
    }
  }
  if (gen === nvGen) {
    dockerListCache.ts = now;
    dockerListCache.loaded = true;
  }
}

// 节点 → 容器名：候选直中 → 清单后缀/镜像 tag 兜底（插件 _docker_container_name 同款；
// 未命中返回 ''）
async function dockerContainerName(conn: AtConnection, token: string, kind: string,
  name: string, image: string): Promise<string> {
  const candidates: string[] = [];
  if (kind === 'manager') {
    candidates.push('agentteams-manager');
    if (name !== 'default') {
      candidates.push(`agentteams-manager-${name}`);
    }
  } else {
    candidates.push(`agentteams-worker-${name}`);
  }
  await loadDockerList(conn, token);
  const names: DockerNameEntry[] = dockerListCache.data;
  const have: Set<string> = new Set();
  for (const e of names) {
    have.add(e.name);
  }
  for (const cand of candidates) {
    if (names.length === 0 || have.has(cand)) {
      // 清单不可用（docker 代理挂）时仍信候选名（approval 域同款约定）
      return cand;
    }
  }
  const tag: string = imageTagV(image);
  const hits: DockerNameEntry[] = [];
  for (const e of names) {
    if (e.name === name || e.name.endsWith(`-${name}`)) {
      hits.push(e);
    }
  }
  if (hits.length === 1) {
    return hits[0].name;
  }
  if (hits.length > 1 && tag.length > 0) {
    const byTag: string[] = [];
    for (const h of hits) {
      const t: string = rawTag(h.image);
      if (t === tag || t === `v${tag}`) {
        byTag.push(h.name);
      }
    }
    if (byTag.length === 1) {
      return byTag[0];
    }
  }
  return '';
}

// ---------- exec 探测 ----------

class ProbeOutcome {
  version: string = '';
  error: string = '';
}

// exec 固定探测命令 → (version, error)（插件 _probe_runtime_version 同款：
// 403/404 确定性停手；docker 流帧 = 8 字节头+载荷，恰好 8 字节 = 空载荷，
// < 8 字节 = 代理裸文本整段即输出）
async function probeRuntimeVersion(conn: AtConnection, token: string,
  container: string): Promise<ProbeOutcome> {
  const out: ProbeOutcome = new ProbeOutcome();
  const bases: AtAddress[] = orderedAddresses(conn, 'controller');
  if (bases.length === 0) {
    out.error = t($r('app.string.at_local_ctl_addr_missing'));
    return out;
  }
  let lastErr: string = '';
  for (const base of bases) {
    const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const authH: Record<string, string> = headersForUrl(baseUrlOf(base), conn);
    for (const k of Object.keys(authH)) {
      h[k] = authH[k];
    }
    try {
      const cmd: string[] = ['sh', '-c', PROBE_CMD];
      const execBody: Record<string, Object> = {
        'Cmd': cmd,
        'AttachStdout': true,
        'AttachStderr': true
      };
      const r1 = await httpOnce({
        url: `${baseUrlOf(base)}/docker/v1.41/containers/${quote(container, '')}/exec`,
        method: http.RequestMethod.POST,
        body: JSON.stringify(execBody),
        rawBody: null,
        contentType: 'application/json',
        headers: h,
        connectMs: CONNECT_MS,
        readMs: CTL_READ_MS,
        binary: false
      });
      if (r1.code === 403 || r1.code === 404) {
        out.error = `Docker API ${r1.code}`;
        return out;
      }
      if (r1.code !== 200 && r1.code !== 201) {
        lastErr = `Docker API ${r1.code}`;
        continue;
      }
      const eidRec: Record<string, Object> = JSON.parse(r1.text) as Record<string, Object>;
      const eid: string = typeof eidRec['Id'] === 'string' ? eidRec['Id'] as string : '';
      if (eid.length === 0) {
        lastErr = t($r('app.string.at_node_exec_no_id'));
        continue;
      }
      const startBody: Record<string, boolean> = { 'Detach': false, 'Tty': false };
      const r2 = await httpOnce({
        url: `${baseUrlOf(base)}/docker/v1.41/exec/${quote(eid, '')}/start`,
        method: http.RequestMethod.POST,
        body: JSON.stringify(startBody),
        rawBody: null,
        contentType: 'application/json',
        headers: h,
        connectMs: CONNECT_MS,
        readMs: EXEC_READ_MS,
        binary: true
      });
      if (r2.code !== 200) {
        lastErr = `exec start ${r2.code}`;
        continue;
      }
      markWorking('controller', baseUrlOf(base));
      const raw: Uint8Array = r2.bytes !== null ? new Uint8Array(r2.bytes) : new Uint8Array(0);
      const payload: Uint8Array = raw.length >= 8 ? raw.subarray(8) : raw;
      // subarray 共享父 buffer（byteOffset≠0）——拷出独立 ArrayBuffer 再解码
      const copyBuf: ArrayBuffer = new ArrayBuffer(payload.length);
      new Uint8Array(copyBuf).set(payload);
      const text: string = utf8FromBytes(copyBuf);
      let line: string = '';
      for (const ln of text.split('\n')) {
        const s: string = ln.trim();
        if (s.length > 0) {
          line = s;
          break;
        }
      }
      // 逐字段取首个版本样 token（qwenpaw 直出 "2.2.1"；openclaw 首行可能带产品名）
      const toks: string[] = line.split(/[\s,;:()]+/);
      for (const tok of toks) {
        if (VERSION_RE.test(tok)) {
          out.version = tok;
          return out;
        }
      }
      if (line.length === 0) {
        out.error = t($r('app.string.at_node_ver_not_found_in_container'));
        return out;
      }
      out.error = t($r('app.string.at_node_probe_output_invalid'));
      return out;
    } catch (e) {
      lastErr = tf($r('app.string.at_node_probe_failed_fmt'), classifyError(e as Error));
    }
  }
  out.error = lastErr.length > 0 ? lastErr : t($r('app.string.at_node_probe_failed'));
  return out;
}

// ---------- 入口（结果 10min 缓存 + in-flight 去重） ----------

class VerCacheEntry {
  ts: number = 0;
  payload: NodeVersion = new NodeVersion();
}

const verCacheMap: Map<string, VerCacheEntry> = new Map();
const inflight: Map<string, Promise<NodeVersion>> = new Map();

/**
 * per-node 运行时版本探测。kind = 'worker' | 'manager'（节点条目由调用方
 * 从 admin 数据取——与插件 _node_entry 同源，免重复拉列表）。
 * 抛错：无 L1 token / 全部地址不可达；探测降级不抛错（runtimeVersion='' +
 * runtimeVersionError 带原因，HTTP 恒成功的插件口径）。
 */
export async function fetchNodeVersion(conn: AtConnection, kind: string, name: string,
  runtime: string, image: string, refresh: boolean): Promise<NodeVersion> {
  const gen: number = nvGen;
  // 有效认证（identity ok → Matrix token；旧控制器/单操作员 → 管理员 token 回退）
  const token: string = effectiveControllerToken(conn);
  if (token.length === 0) {
    throw new Error(t($r('app.string.at_node_need_l1')));
  }
  const key: string = `${kind}:${name}`;
  if (!refresh) {
    const hit: VerCacheEntry | undefined = verCacheMap.get(key);
    if (hit !== undefined && Date.now() - hit.ts < RESULT_TTL_MS) {
      return hit.payload;
    }
  }
  const pending: Promise<NodeVersion> | undefined = inflight.get(key);
  if (pending !== undefined) {
    return pending;
  }
  const job: Promise<NodeVersion> = (async (): Promise<NodeVersion> => {
    try {
      const container: string = await dockerContainerName(conn, token, kind, name, image);
      let ver: string = '';
      let verr: string = '';
      if (container.length === 0) {
        verr = t($r('app.string.at_node_container_not_found'));
      } else if (!CONTAINER_NAME_RE.test(container)) {
        verr = t($r('app.string.at_node_container_name_invalid'));
      } else {
        const pr: ProbeOutcome = await probeRuntimeVersion(conn, token, container);
        ver = pr.version;
        verr = pr.error;
      }
      const out: NodeVersion = new NodeVersion();
      out.kind = kind;
      out.name = name;
      out.runtime = runtime;
      out.agentteamsVersion = imageTagV(image);
      out.image = image;
      out.runtimeVersion = ver;
      out.runtimeVersionError = verr;
      out.probedAt = Date.now() / 1000;
      const entry: VerCacheEntry = new VerCacheEntry();
      entry.ts = Date.now();
      entry.payload = out;
      if (gen === nvGen) {
        verCacheMap.set(key, entry);
      }
      return out;
    } finally {
      if (gen === nvGen) {
        inflight.delete(key);
      }
    }
  })();
  inflight.set(key, job);
  return job;
}
