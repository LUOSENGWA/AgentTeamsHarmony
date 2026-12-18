/*
 * 本地插件 · 知识库域 · Controller/Docker 拨号面
 * token 解析 + Docker API 代理 + exec 帧解析 + ctl JSON + find/tar 双通道列取 + tar 首文件。
 */
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { AtAddress, AtConnection } from '../../ConnectionStore';
import {
  DialResult,
  TIER_MID_MS,
  baseUrlOf,
  effectiveControllerToken,
  headersForUrl,
  httpOnce,
  orderedAddresses,
  pickAddress,
  quote,
  shouldFailoverStatus
} from '../AtLocalCore';
import { strOf } from '../../JsonUtil';
import {
  CtlJsonResult,
  DockerResult,
  Entry,
  KB_MAX_FILE,
  KB_MAX_TAR,
  KbHttpError,
  KbTokenBase,
  TarEntry,
  TarFirstFile,
  TarMember,
  TarRawEntry
} from './kbTypes';
import { intFloat, isTimeoutError, rsplitLast, splitLines } from './kbUtil';
import { t, tf } from '../../I18n';

// ---------- 拨号基础 ----------

// _kb_require_token 移植（身份优先）：有效 Controller 认证（identity ok → Matrix token；
// 旧控制器/单操作员 → 管理员 token 回退）+ 生效地址。原裸读 controllerToken 在 admin
// token 被清空后会让远端知识库静默 401 —— 改用 effectiveControllerToken。
export function kbRequireToken(conn: AtConnection): KbTokenBase {
  const token: string = effectiveControllerToken(conn);
  if (token.length === 0) {
    throw new KbHttpError(401, t($r('app.string.at_kb_ctl_auth_required')));
  }
  const a: AtAddress | null = pickAddress(conn, 'controller');
  if (a === null) {
    throw new KbHttpError(502, t($r('app.string.at_local_ctl_addr_missing')));
  }
  return { token: token, base: baseUrlOf(a) };
}

// _kb_docker 移植：Controller Docker API（GET/HEAD 恒放行），ordered 地址 failover；
// 200 即止；4xx/5xx/传输错 → 下一地址；全超时 → 502 daemon 诊断；全败 → 最后一个 (st, data)
export async function kbDocker(conn: AtConnection, token: string, base: string, path: string,
  head: boolean, readMs: number): Promise<DockerResult> {
  const addrs: AtAddress[] = orderedAddresses(conn, 'controller');
  let list: AtAddress[] = addrs;
  if (list.length === 0) {
    const fb: AtAddress = { url: base, auth: null };
    list = [fb];
  }
  let last: DockerResult | null = null;
  let allTimeout: boolean = true;
  for (const a of list) {
    const url: string = `${baseUrlOf(a)}/docker/v1.41${path}`;
    const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const ah: Record<string, string> = headersForUrl(a.url, conn);
    for (const k of Object.keys(ah)) {
      h[k] = ah[k];
    }
    try {
      const r: DialResult = await httpOnce({
        url: url,
        method: head ? http.RequestMethod.HEAD : http.RequestMethod.GET,
        body: null,
        rawBody: null,
        contentType: null,
        headers: h,
        // 插件 httpx 单一 _KB_PROXY_TIMEOUT 同时覆盖建连与读取（超时映射规则：connectMs = readMs）
        connectMs: readMs,
        readMs: readMs,
        binary: true
      });
      if (r.code === 200) {
        return { st: 200, data: head ? null : r.bytes };
      }
      last = { st: r.code, data: head ? null : r.bytes };
      allTimeout = false;
    } catch (e) {
      // 超时与传输错误同记 (502, ...)；仅超时时 all_timeout 保持 True
      last = { st: 502, data: null };
      if (!isTimeoutError(e as Error)) {
        allTimeout = false;
      }
    }
  }
  if (allTimeout && last !== null) {
    throw new KbHttpError(502, t($r('app.string.at_kb_container_timeout_advice')));
  }
  if (last === null) {
    return { st: 502, data: null };
  }
  return last;
}

// _kb_exec_full 移植：Controller 代理 docker exec（POST /exec → 201 + Id → POST /start
// → 多路复用帧 8 字节头 stream+3×0+4B 大端 len）；输出上限 2MB；传输失败 → null
export async function kbExecFull(conn: AtConnection, token: string, base: string, container: string,
  cmd: string[], readMs: number): Promise<string | null> {
  const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
  const ah: Record<string, string> = headersForUrl(base, conn);
  for (const k of Object.keys(ah)) {
    h[k] = ah[k];
  }
  try {
    const r1: DialResult = await httpOnce({
      url: `${base}/docker/v1.41/containers/${container}/exec`,
      method: http.RequestMethod.POST,
      body: JSON.stringify({ 'AttachStdout': true, 'AttachStderr': true, 'Cmd': cmd }),
      rawBody: null,
      contentType: 'application/json',
      headers: h,
      // 插件 httpx 单一 _KB_PROXY_TIMEOUT 同时覆盖建连与读取（超时映射规则：connectMs = readMs）
      connectMs: readMs,
      readMs: readMs,
      binary: false
    });
    if (r1.code !== 200 && r1.code !== 201) {
      return null;
    }
    let j: Record<string, Object> | null = null;
    try {
      const p: Object = JSON.parse(r1.text);
      j = typeof p === 'object' && p !== null && !Array.isArray(p) ? p as Record<string, Object> : null;
    } catch (e) {
      j = null;
    }
    const eid: string = j !== null ? strOf(j, 'Id', '') : '';
    if (eid.length === 0) {
      return null;
    }
    const r2: DialResult = await httpOnce({
      url: `${base}/docker/v1.41/exec/${eid}/start`,
      method: http.RequestMethod.POST,
      body: JSON.stringify({ 'Detach': false, 'Tty': false }),
      rawBody: null,
      contentType: 'application/json',
      headers: h,
      // 插件 httpx 单一 _KB_PROXY_TIMEOUT 同时覆盖建连与读取（超时映射规则：connectMs = readMs）
      connectMs: readMs,
      readMs: readMs,
      binary: true
    });
    if (r2.code !== 200 || r2.bytes === null) {
      return null;
    }
    const u8: Uint8Array = new Uint8Array(r2.bytes);
    const out: string[] = [];
    let i: number = 0;
    let total: number = 0;
    while (i + 8 <= u8.length && total < 2 * 1024 * 1024) {
      const stream: number = u8[i];
      const ln: number = ((u8[i + 4] << 24) | (u8[i + 5] << 16) | (u8[i + 6] << 8) | u8[i + 7]) >>> 0;
      i += 8;
      if (i + ln > u8.length) {
        break;
      }
      if (stream === 1) {
        out.push(util.TextDecoder.create('utf-8').decodeToString(u8.subarray(i, i + ln)));
        total += ln;
      }
      i += ln;
    }
    return out.join('');
  } catch (e) {
    return null;
  }
}

// ctl_client.ctl_json 移植：ordered 地址 failover（200 即止；确定性 4xx 立即返回；
// 全传输错 → (0, null, "请求失败：…")）
export async function ctlJson(conn: AtConnection, method: http.RequestMethod, pathAndQuery: string,
  token: string, body: string | null, fallbackBase: string): Promise<CtlJsonResult> {
  const addrs: AtAddress[] = orderedAddresses(conn, 'controller');
  let list: AtAddress[] = addrs;
  if (list.length === 0) {
    const fb: AtAddress = { url: fallbackBase, auth: null };
    list = [fb];
  }
  let last: CtlJsonResult | null = null;
  for (const a of list) {
    const h: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const ah: Record<string, string> = headersForUrl(a.url, conn);
    for (const k of Object.keys(ah)) {
      h[k] = ah[k];
    }
    try {
      const r: DialResult = await httpOnce({
        url: baseUrlOf(a) + pathAndQuery,
        method: method,
        body: body,
        rawBody: null,
        contentType: body !== null ? 'application/json' : null,
        headers: h,
        // 插件 httpx 单一 ctl 超时同时覆盖建连与读取（超时映射规则：connectMs = readMs）
        // 超时分级：列表/扫描类中档（原 30s 统一超时降档；轮询端点只降不升）
        connectMs: TIER_MID_MS,
        readMs: TIER_MID_MS,
        binary: false
      });
      let data: Record<string, Object> | null = null;
      try {
        const p: Object = JSON.parse(r.text);
        if (typeof p === 'object' && p !== null && !Array.isArray(p)) {
          data = p as Record<string, Object>;
        }
      } catch (e) {
        data = null;
      }
      const res: CtlJsonResult = { st: r.code, data: data, text: r.text };
      if (r.code === 200) {
        return res;
      }
      if (!shouldFailoverStatus(r.code)) {
        return res;
      }
      last = res;
    } catch (e) {
      last = { st: 0, data: null, text: tf($r('app.string.at_local_req_fail'), (e as Error).message) };
    }
  }
  if (last === null) {
    return { st: 0, data: null, text: t($r('app.string.at_local_req_fail_no_addr')) };
  }
  return last;
}

// ---------- 目录列取双通道 ----------

// find -printf '%y %s %T@ %P' 行解析
export function parseFindLines(out: string): Entry[] {
  const entries: Entry[] = [];
  for (const ln of splitLines(out)) {
    const i1: number = ln.indexOf(' ');
    if (i1 < 0) {
      continue;
    }
    const i2: number = ln.indexOf(' ', i1 + 1);
    if (i2 < 0) {
      continue;
    }
    const i3: number = ln.indexOf(' ', i2 + 1);
    if (i3 < 0) {
      continue;
    }
    const typ: string = ln.slice(0, i1);
    const sizeS: string = ln.slice(i1 + 1, i2);
    const mtimeS: string = ln.slice(i2 + 1, i3);
    const rel: string = ln.slice(i3 + 1).replace(/\\/g, '/');
    if (rel.length === 0 || rel.startsWith('/')) {
      continue;
    }
    entries.push({ type: typ, size: intFloat(sizeS), mtime: intFloat(mtimeS), rel: rel });
  }
  return entries;
}

// 主通道：exec find 列目录（零下载）；通道失败 → null（调用方切 tar 兜底）
export async function kbFindList(conn: AtConnection, token: string, base: string, container: string,
  target: string, maxdepth: number | null): Promise<Entry[] | null> {
  const cmd: string[] = ['find', '-H', target];
  if (maxdepth !== null) {
    cmd.push('-maxdepth', String(maxdepth));
  }
  cmd.push('-printf', '%y %s %T@ %P\n');
  const out: string | null = await kbExecFull(conn, token, base, container, cmd, 90000);
  if (out === null) {
    return null;
  }
  return parseFindLines(out);
}

// ---------- tar 解析（docker archive） ----------

function cstr(u8: Uint8Array, off: number, len: number): string {
  let s: string = '';
  for (let i = 0; i < len; i++) {
    const c: number = u8[off + i];
    if (c === 0) {
      break;
    }
    s += String.fromCharCode(c);
  }
  return s;
}

function tarNum(u8: Uint8Array, off: number, len: number): number {
  if ((u8[off] & 0x80) !== 0) {
    let v: number = 0;
    for (let i = 0; i < len; i++) {
      v = v * 256 + (u8[off + i] & 0x7f);
    }
    return v;
  }
  let s: string = '';
  for (let i = 0; i < len; i++) {
    const c: number = u8[off + i];
    if (c === 0) {
      break;
    }
    s += String.fromCharCode(c);
  }
  const v: number = parseInt(s.trim(), 8);
  return isNaN(v) ? 0 : v;
}

function parsePaxPath(payload: string): string | null {
  for (const ln of payload.split('\n')) {
    const sp: number = ln.indexOf(' ');
    if (sp <= 0) {
      continue;
    }
    const kv: string = ln.slice(sp + 1);
    const eq: number = kv.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    if (kv.slice(0, eq) === 'path') {
      return kv.slice(eq + 1);
    }
  }
  return null;
}

// 512 字节头扫描（typeflag：0 文件 / 5 目录 / 2 符号链接；GNU L 长名 / pax x 扩展）
function tarScan(data: ArrayBuffer): TarMember[] {
  const u8: Uint8Array = new Uint8Array(data);
  const members: TarMember[] = [];
  let pos: number = 0;
  let pendingName: string | null = null;
  while (pos + 512 <= u8.length) {
    let allZero: boolean = true;
    for (let i = pos; i < pos + 512; i++) {
      if (u8[i] !== 0) {
        allZero = false;
        break;
      }
    }
    if (allZero) {
      break;
    }
    const nameRaw: string = cstr(u8, pos, 100);
    const size: number = tarNum(u8, pos + 124, 12);
    const mtime: number = tarNum(u8, pos + 136, 12);
    const tfByte: number = u8[pos + 156];
    const typeflag: string = tfByte === 0 ? '0' : String.fromCharCode(tfByte);
    const contentOff: number = pos + 512;
    if (typeflag === 'L' || typeflag === 'x') {
      const raw: string = util.TextDecoder.create('utf-8')
        .decodeToString(u8.subarray(contentOff, contentOff + Math.min(size, 512)));
      if (typeflag === 'L') {
        const nul: number = raw.indexOf('\0');
        pendingName = nul < 0 ? raw : raw.slice(0, nul);
      } else {
        const pp: string | null = parsePaxPath(raw);
        if (pp !== null) {
          pendingName = pp;
        }
      }
      pos = contentOff + Math.ceil(size / 512) * 512;
      continue;
    }
    const name: string = pendingName !== null ? pendingName : nameRaw;
    pendingName = null;
    members.push({ name: name, size: size, mtime: mtime, typeflag: typeflag, off: contentOff });
    pos = contentOff + Math.ceil(size / 512) * 512;
  }
  return members;
}

// _kb_parse_tar_list 移植：统一顶层=所请求目录自身（剥前缀）；不一致=条目已归一
function parseTarList(data: ArrayBuffer, maxdepth: number | null, includeDirs: boolean): Entry[] {
  if (data.byteLength > KB_MAX_TAR) {
    throw new KbHttpError(413, t($r('app.string.at_kb_dir_too_big')));
  }
  const u8: Uint8Array = new Uint8Array(data);
  if (u8.length >= 2 && u8[0] === 0x1f && u8[1] === 0x8b) {
    throw new KbHttpError(502, t($r('app.string.at_kb_tar_parse_fail')));
  }
  let members: TarMember[];
  try {
    members = tarScan(data);
  } catch (e) {
    throw new KbHttpError(502, t($r('app.string.at_kb_tar_parse_fail')));
  }
  const tops: Record<string, number> = {};
  for (const m of members) {
    const parts: string[] = m.name.replace(/\\/g, '/').split('/').filter((p: string): boolean =>
      p.length > 0 && p !== '.');
    if (parts.length > 0) {
      tops[parts[0]] = 1;
    }
  }
  const strip: boolean = Object.keys(tops).length === 1;
  const entries: Entry[] = [];
  for (const m of members) {
    const parts: string[] = m.name.replace(/\\/g, '/').split('/').filter((p: string): boolean =>
      p.length > 0 && p !== '.');
    if (parts.length === 0) {
      continue;
    }
    const relParts: string[] = strip ? parts.slice(1) : parts;
    if (relParts.length === 0) {
      continue;
    }
    const depth: number = relParts.length;
    if (maxdepth !== null && depth > maxdepth) {
      continue;
    }
    const rel: string = relParts.join('/');
    if (m.typeflag === '5') {
      if (includeDirs) {
        entries.push({ type: 'd', size: 0, mtime: m.mtime, rel: rel });
      }
    } else if (m.typeflag === '0') {
      entries.push({ type: 'f', size: m.size, mtime: m.mtime, rel: rel });
    }
  }
  return entries;
}

// 兜底通道：Docker archive tar 列目录；路径不存在 → null；超 20MB → 413；其余非 200/304 → 502
export async function kbTarList(conn: AtConnection, token: string, base: string, container: string,
  target: string, maxdepth: number | null, includeDirs: boolean): Promise<Entry[] | null> {
  const r: DockerResult = await kbDocker(conn, token, base,
    `/containers/${container}/archive?path=${quote(target, '/')}`, false, 60000);
  if (r.st === 400 || r.st === 404) {
    return null;
  }
  if (r.st !== 200 && r.st !== 304) {
    throw new KbHttpError(502, tf($r('app.string.at_kb_dir_list_fail'), r.st));
  }
  if (r.data === null || r.data.byteLength === 0) {
    return [];
  }
  return parseTarList(r.data, maxdepth, includeDirs);
}

// _kb_tar_entries 移植：tar → 相对条目列表（文件读 / 档案兜底共用）
export function tarEntries(data: ArrayBuffer): TarEntry[] {
  if (data.byteLength > KB_MAX_TAR) {
    throw new KbHttpError(413, t($r('app.string.at_kb_dir_too_big')));
  }
  let members: TarMember[];
  try {
    members = tarScan(data);
  } catch (e) {
    return [];
  }
  const raw: TarRawEntry[] = [];
  for (const m of members) {
    const parts: string[] = m.name.replace(/\\/g, '/').split('/').filter((p: string): boolean =>
      p.length > 0 && p !== '.');
    if (parts.length === 0) {
      continue;
    }
    raw.push({
      top: parts[0],
      rel: parts.slice(1).join('/'),
      size: m.size,
      mtime: m.mtime,
      isdir: m.typeflag === '5'
    });
  }
  if (raw.length === 0) {
    return [];
  }
  const tops: Record<string, number> = {};
  for (const e of raw) {
    tops[e.top] = 1;
  }
  const uniform: boolean = Object.keys(tops).length === 1;
  const top: string = raw[0].top;
  const out: TarEntry[] = [];
  for (const e of raw) {
    if (uniform && e.top !== top) {
      continue;
    }
    if (e.rel === '') {
      if (e.isdir) {
        continue;
      }
      if (uniform) {
        out.push({ path: '', name: top, size: e.size, mtime: e.mtime });
      } else {
        out.push({ path: e.top, name: e.top, size: e.size, mtime: e.mtime });
      }
    } else if (!e.isdir) {
      const rel: string = uniform ? e.rel : (e.rel === '' ? e.top : `${e.top}/${e.rel}`);
      out.push({ path: rel, name: rsplitLast(rel), size: e.size, mtime: e.mtime });
    }
  }
  return out;
}

// _kb_file_first_member 移植：tar → 首个普通文件的 (content, size)；tar 损坏 → 502
export function tarFirstFile(data: ArrayBuffer): TarFirstFile {
  let members: TarMember[];
  try {
    members = tarScan(data);
  } catch (e) {
    throw new KbHttpError(502, tf($r('app.string.at_kb_tar_extract_fail'), (e as Error).message));
  }
  const u8: Uint8Array = new Uint8Array(data);
  for (const m of members) {
    if (m.typeflag !== '0') {
      continue;
    }
    if (m.size > KB_MAX_FILE) {
      // 调用方按 size 走 413——超限不读内容（结果等价）
      return { content: null, size: m.size };
    }
    const copy: Uint8Array = u8.slice(m.off, m.off + m.size);
    return { content: copy.buffer as ArrayBuffer, size: m.size };
  }
  return { content: null, size: 0 };
}
