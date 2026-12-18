/*
 * 本地插件 · 配置域 · 鉴权头与摘要族
 * Authorization 头生成（basic/bearer）+ 脱敏摘要（请求头/对象/draft/鉴权图）+
 * wire 地址条目 URL 解析 + 探测凭据图（urlsOf/entryUrls/draftAuthMap/authFor）+ rowWire 行序列化。
 */
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AtAddress } from '../../ConnectionStore';
import { base64Encode, utf8ToBytes } from '../AtLocalCore';
import { AUTH_LOG_DOMAIN, AUTH_LOG_TAG, DiagReport, ProbeRow, WireAuth, isObj, wireStr } from './cfgTypes';
import { mergeAddressEntries } from './cfgAddress';
import { redactUrlForLog } from '../../LogRedact';

export function authHeaderSummary(headers: Record<string, string>): string {
  const a: string = headers['Authorization'] !== undefined ? headers['Authorization'] : '';
  if (a.length === 0) {
    return 'auth=none';
  }
  const sp: number = a.indexOf(' ');
  if (sp <= 0) {
    return `auth=malformed:len${a.length}`;
  }
  return `auth=${a.slice(0, sp)}:val${a.length - sp - 1}`;
}

// auth 对象摘要（脱敏）：探测实际使用的凭据字段长度——
// 与头摘要 valN 对表可定位「发出的凭据 ≠ 草稿/存盘凭据」是哪一跳变形
export function authObjSummary(auth: WireAuth | null): string {
  if (auth === null) {
    return 'au=none';
  }
  if (auth.type === 'basic') {
    return `au=basic:u${auth.username.length}/p${auth.secret.length}`;
  }
  return `au=${auth.type}:t${auth.secret.length}`;
}

// 草稿条目摘要（脱敏）：表单提交载荷的逐条凭据字段长度（p* = *** 占位=保持已存）
export function draftEntrySummary(entries: Object[]): string {
  const parts: string[] = [];
  for (const e of entries) {
    if (typeof e === 'string') {
      const s: string = redactUrlForLog((e as string).trim());
      parts.push(s.length > 0 ? `str(${s})` : 'hole');
      continue;
    }
    if (!isObj(e)) {
      parts.push('?');
      continue;
    }
    const rec: Record<string, Object> = e as Record<string, Object>;
    // 日志只打脱敏 URL（剥 userinfo/query；凭据只打长度/占位）
    const u: string = redactUrlForLog(wireStr(rec['url']).trim());
    if (u.length === 0) {
      parts.push('hole');
      continue;
    }
    const aRaw: Object | undefined = rec['auth'];
    if (!isObj(aRaw)) {
      parts.push(`noauth(${u})`);
      continue;
    }
    const a: Record<string, Object> = aRaw as Record<string, Object>;
    const at: string = wireStr(a['type']).trim().toLowerCase();
    if (at === 'basic') {
      const ulen: number = wireStr(a['username']).trim().length;
      const pw: string = wireStr(a['password']).trim();
      parts.push(`basic(${u},u${ulen}/p${pw === '***' ? '*' : pw.length})`);
    } else if (at === 'bearer') {
      const tok: string = wireStr(a['token']).trim();
      parts.push(`bearer(${u},t${tok === '***' ? '*' : tok.length})`);
    } else {
      parts.push(`atype=${at}(${u})`);
    }
  }
  return parts.join(' | ');
}

// auth 图摘要（脱敏）：合并结果 {url: auth} 的逐条字段长度
export function authMapSummary(map: Record<string, WireAuth>): string {
  const keys: string[] = Object.keys(map);
  if (keys.length === 0) {
    return '(empty)';
  }
  const parts: string[] = [];
  for (const k of keys) {
    const a: WireAuth = map[k];
    parts.push(`${redactUrlForLog(k)}→u${a.username.length}/p${a.secret.length}`);
  }
  return parts.join(' | ');
}

// ── wire 地址条目（str | {url, auth?}）解析 ──

// 条目 URL（字符串原样 / 对象取 url；trim 后空 = ""——插件 address_url 口径）
function entryUrlOf(entry: Object | undefined): string {
  if (entry === undefined || entry === null) {
    return '';
  }
  if (typeof entry === 'string') {
    return (entry as string).trim();
  }
  if (typeof entry === 'object' && !Array.isArray(entry)) {
    return wireStr((entry as Record<string, Object>)['url']).trim();
  }
  return '';
}

// 覆盖凭据 → Authorization 头（basic 整体替换 / bearer 整体替换；无凭据=原样）
export function authHeadersOf(auth: WireAuth | null): Record<string, string> {
  const out: Record<string, string> = {};
  if (auth !== null) {
    if (auth.type === 'basic') {
      const raw: string = `${auth.username}:${auth.secret}`;
      const b: Uint8Array = utf8ToBytes(raw);
      hilog.info(AUTH_LOG_DOMAIN, AUTH_LOG_TAG, 'basic enc cu=%{public}d bytes=%{public}d', raw.length, b.length);
      out['Authorization'] = `Basic ${base64Encode(b)}`;
    } else {
      out['Authorization'] = `Bearer ${auth.secret}`;
    }
  }
  return out;
}

export function authLabel(auth: WireAuth | null): string {
  return auth !== null ? auth.type : 'none';
}

export function urlsOf(list: AtAddress[]): string[] {
  const out: string[] = [];
  for (const a of list) {
    const u: string = a.url.trim();
    if (u.length > 0) {
      out.push(u);
    }
  }
  return out;
}

export function entryUrls(entries: Object[]): string[] {
  const out: string[] = [];
  for (const e of entries) {
    const u: string = entryUrlOf(e);
    if (u.length > 0) {
      out.push(u);
    }
  }
  return out;
}

// 草稿条目 → {url(rstrip 归一): 有效 auth}，以当前配置为基线走位置合并
// （插件口径：config test 测的是合并后的内存配置——草稿里 *** / 空缺的凭据
// 继承同槽位已存真凭据；直接用草稿原样探测会漏掉继承凭据，basic 门必 401）
export function draftAuthMap(oldList: AtAddress[], raw: Object | undefined): Record<string, WireAuth> {
  const entries: Object[] = (raw !== undefined && Array.isArray(raw)) ? raw as Object[] : [];
  const merged: AtAddress[] = mergeAddressEntries(oldList, entries);
  const out: Record<string, WireAuth> = {};
  for (const a of merged) {
    const u: string = a.url.replace(/\/+$/, '');
    if (u.length > 0 && a.auth !== null) {
      out[u] = a.auth as WireAuth;
    }
  }
  return out;
}

export function authFor(map: Record<string, WireAuth>, url: string): WireAuth | null {
  const a: WireAuth | undefined = map[url.replace(/\/+$/, '')];
  if (a !== undefined) {
    return a;
  }
  const b: WireAuth | undefined = map[url];
  return b !== undefined ? b : null;
}


export function rowWire(r: ProbeRow): Record<string, Object> {
  const out: Record<string, Object> = {};
  out['url'] = r.url;
  out['ok'] = r.ok;
  out['http_ok'] = r.httpOk;
  if (r.ms >= 0) {
    out['ms'] = r.ms;
  }
  out['detail'] = r.detail;
  if (r.challenge.length > 0) {
    out['challenge'] = r.challenge;
  }
  out['auth'] = r.auth;
  const d: DiagReport | null = r.diag !== undefined ? r.diag : null;
  if (d !== null) {
    const stepArr: Object[] = [];
    for (const s of d.steps) {
      const so: Record<string, Object> = {};
      so['name'] = s.name;
      so['ok'] = s.ok;
      so['ms'] = s.ms;
      so['detail'] = s.detail;
      stepArr.push(so);
    }
    out['diag'] = stepArr;
    out['diag_env'] = d.env;
    out['diag_at'] = d.at;
  }
  return out;
}
