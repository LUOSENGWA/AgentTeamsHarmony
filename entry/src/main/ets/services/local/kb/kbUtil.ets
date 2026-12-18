/*
 * 本地插件 · 知识库域 · 通用小工具
 * 行/字符串解析 + 比较器 + 受限并发 + 超时判定 + 敏感文件过滤 + 容器名映射。
 */
import { AtResp, AtTransportError, errorResp } from '../AtLocalCore';
import { strOf } from '../../JsonUtil';
import { KbHttpError } from './kbTypes';

// 未知异常 → 500（FastAPI 默认 {"detail":"Internal Server Error"}）
export function kbErr(e: Error): AtResp {
  if (e instanceof KbHttpError) {
    const ke: KbHttpError = e as KbHttpError;
    return errorResp(ke.code, ke.message);
  }
  return errorResp(500, 'Internal Server Error');
}

export function rsplitLast(p: string): string {
  const i: number = p.lastIndexOf('/');
  return i < 0 ? p : p.slice(i + 1);
}

// Python str.splitlines() 语义：完整终止符集（CRLF 合并匹配；行内 trim 已抹平 CRLF
// 差异，此处补齐裸 \r / \v / \f / 文件分隔符 / 行分隔符），尾终止符不产空元素
export function splitLines(s: string): string[] {
  const parts: string[] = s.split(/\r\n|\r|\n|\u000b|\u000c|\u001c|\u001d|\u001e|\u0085|\u2028|\u2029/);
  if (parts.length > 0 && parts[parts.length - 1] === '') {
    parts.pop();
  }
  return parts;
}

export function endsWithAny(s: string, exts: string[]): boolean {
  const low: string = s.toLowerCase();
  for (const e of exts) {
    if (low.endsWith(e)) {
      return true;
    }
  }
  return false;
}

export function intFloat(s: string): number {
  const v: number = parseFloat(s);
  return isNaN(v) ? 0 : Math.trunc(v);
}

export function strCmp(a: string, b: string): number {
  return a < b ? -1 : (a > b ? 1 : 0);
}

export function agentCmp(a: Record<string, Object>, b: Record<string, Object>): number {
  const la: number = strOf(a, 'role', '') === 'leader' ? 0 : 1;
  const lb: number = strOf(b, 'role', '') === 'leader' ? 0 : 1;
  if (la !== lb) {
    return la - lb;
  }
  const tc: number = strCmp(strOf(a, 'team', ''), strOf(b, 'team', ''));
  if (tc !== 0) {
    return tc;
  }
  return strCmp(strOf(a, 'name', ''), strOf(b, 'name', ''));
}

export function cloneRec(e: Record<string, Object>): Record<string, Object> {
  const out: Record<string, Object> = {};
  for (const k of Object.keys(e)) {
    out[k] = e[k];
  }
  return out;
}

// httpx TimeoutException 对应：连接/读超时
export function isTimeoutError(e: Error): boolean {
  const code: number = e instanceof AtTransportError ? (e as AtTransportError).code : 0;
  if (code === 2300003 || code === 2300004 || code === 2300005 || code === 2300006) {
    return true;
  }
  return e.message.toLowerCase().indexOf('timeout') >= 0;
}

export function kbContainerName(agent: string): string {
  return agent === 'manager' ? 'agentteams-manager' : `agentteams-worker-${agent}`;
}

// 敏感文件过滤（上游 Web FilesBrowserPanel SENSITIVE_PATTERNS 对齐）
export function kbIsSensitive(name: string, rel: string): boolean {
  if (rel === 'credentials' || rel.startsWith('credentials/')) {
    return true;
  }
  const low: string = name.toLowerCase();
  if (low.endsWith('credentials.yaml') || low.endsWith('credentials.yml')) {
    return true;
  }
  if (rel === 'openclaw.json' || rel === '.hermes/config.yaml') {
    return true;
  }
  return low.endsWith('.lock');
}

// #1208 allowlist：MEMORY.md 单文件 + memory/** + digest/**
export function wsfInAllowlist(path: string): boolean {
  if (path === 'MEMORY.md') {
    return true;
  }
  return path.startsWith('memory/') || path.startsWith('digest/');
}

// 受限并发（sem 语义）：至多 limit 个在飞
export async function mapConcurrent(items: string[], limit: number,
  fn: (item: string, index: number) => Promise<void>): Promise<void> {
  if (items.length === 0) {
    return;
  }
  let next: number = 0;
  const workers: Promise<void>[] = [];
  const count: number = limit < items.length ? limit : items.length;
  for (let w = 0; w < count; w++) {
    const worker: Promise<void> = (async (): Promise<void> => {
      while (true) {
        const i: number = next;
        next = next + 1;
        if (i >= items.length) {
          return;
        }
        await fn(items[i], i);
      }
    })();
    workers.push(worker);
  }
  await Promise.all(workers);
}
