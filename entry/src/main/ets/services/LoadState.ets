/*
 * 加载状态机（页面共用，唯一口径）。
 *
 * 六态（外加成功态 READY，供页面判断是否渲染内容）：
 *   loading —— 正在加载；超过 LOAD_SLOW_MS 页面升级为 slow
 *   slow    —— 长时间 pending（页面显示已用时、可取消、可稍后再来）
 *   network —— 超时 / 不可达 / 断网 / 404 / 5xx（可重试 + 页面自动退避重试）
 *   auth    —— 仅 401/403，或本地确无 token 且接口明确要求（去设置登录）
 *   empty   —— 请求成功但 0 条（与失败严格区分）
 *   stale   —— 有旧数据但本轮刷新失败（保留旧数据 + 过期提示）
 *
 * classifyError 只做“错误 → 状态”的纯映射：不把未知错误说成鉴权错误；
 * 只有 HTTP 401/403（或调用方明确判定 token 缺失）才进 auth。
 */

import { t, tf } from './I18n';

export enum LoadState {
  LOADING = 'loading',
  SLOW = 'slow',
  NETWORK = 'network',
  AUTH = 'auth',
  EMPTY = 'empty',
  STALE = 'stale',
  READY = 'ready'
}

// 超过该时长仍未落定 → 页面显示「加载较慢…」（继续等 / 取消）
export const LOAD_SLOW_MS: number = 3000;
// 单次加载护栏：超时即落 network 态（页面可重试；底层请求由页面序号丢弃）
export const LOAD_TIMEOUT_MS: number = 15000;

export class LoadTimeoutError extends Error {
  timeoutMs: number;

  constructor(ms: number) {
    super(`request timeout after ${ms}ms`);
    this.name = 'LoadTimeoutError';
    this.timeoutMs = ms;
  }
}

// 分类结果（页面直接取 state / detail；detail 已本地化）
export class LoadFailure {
  state: LoadState;
  status: number;
  // 底层原始错误消息（诊断用，不直接当主文案）
  message: string;
  // 面向用户的文案（本地化）
  detail: string;

  constructor(state: LoadState, status: number, message: string, detail: string) {
    this.state = state;
    this.status = status;
    this.message = message;
    this.detail = detail;
  }

  retryable(): boolean {
    return this.state === LoadState.NETWORK;
  }

  needsAuth(): boolean {
    return this.state === LoadState.AUTH;
  }
}

function messageOf(err: Object): string {
  if (err instanceof Error) {
    return (err as Error).message;
  }
  if (typeof err === 'string') {
    return err as string;
  }
  return String(err);
}

// 状态码提取：优先错误对象字段，其次错误消息里的 "HTTP 401"（团队域请求层口径）
function statusOf(err: Object, message: string): number {
  if (err instanceof LoadTimeoutError) {
    return 408;
  }
  const rec: Record<string, Object> = err as Record<string, Object>;
  const direct: Object = rec['status'];
  if (typeof direct === 'number') {
    return direct as number;
  }
  const code: Object = rec['code'];
  if (typeof code === 'number') {
    const n: number = code as number;
    if (n >= 400 && n < 600) {
      return n;
    }
  }
  const rc: Object = rec['responseCode'];
  if (typeof rc === 'number') {
    return rc as number;
  }
  const m: RegExpMatchArray | null = message.match(/HTTP\s+(\d{3})/);
  if (m !== null) {
    const n: number = Number(m[1]);
    if (!Number.isNaN(n)) {
      return n;
    }
  }
  return 0;
}

function isTimeoutMessage(message: string): boolean {
  return /timeout|timed out|超时|ETIMEDOUT|connect-timeout|read-timeout/i.test(message);
}

function isUnreachableMessage(message: string): boolean {
  return /unreachable|refused|ECONNREFUSED|EHOSTUNREACH|ENETUNREACH|no route|network|cannot connect|connect failed|dns|连接失败|不可达|断网/i
    .test(message);
}

function isCancelledMessage(message: string): boolean {
  return /atls:cancelled|请求已取消|cancelled|canceled/i.test(message);
}

export function isCancelledError(err: Object): boolean {
  return isCancelledMessage(messageOf(err));
}

// 错误 → 六态。未知错误归 network（可重试），绝不默认归 auth。
export function classifyError(err: Object): LoadFailure {
  const message: string = messageOf(err);
  const status: number = statusOf(err, message);
  if (status === 401) {
    return new LoadFailure(LoadState.AUTH, status, message, t($r('app.string.load_err_401')));
  }
  if (status === 403) {
    return new LoadFailure(LoadState.AUTH, status, message, t($r('app.string.load_err_403')));
  }
  if (status === 404) {
    return new LoadFailure(LoadState.NETWORK, status, message, t($r('app.string.load_err_404')));
  }
  if (status >= 500) {
    return new LoadFailure(LoadState.NETWORK, status, message,
      tf($r('app.string.load_err_5xx'), status));
  }
  if (isCancelledMessage(message)) {
    return new LoadFailure(LoadState.NETWORK, 499, message, t($r('app.string.load_err_cancelled')));
  }
  if (err instanceof LoadTimeoutError || isTimeoutMessage(message)) {
    return new LoadFailure(LoadState.NETWORK, status, message, t($r('app.string.load_err_timeout')));
  }
  if (isUnreachableMessage(message)) {
    return new LoadFailure(LoadState.NETWORK, status, message, t($r('app.string.load_err_unreachable')));
  }
  return new LoadFailure(LoadState.NETWORK, status, message,
    message.length > 0 ? message : t($r('app.string.load_err_generic')));
}

// Promise 超时护栏：task 先落定则原样透传；否则以 LoadTimeoutError 拒绝。
// 任一结果落地即清定时器（不泄漏 timer）；底层请求的迟到响应由页面 seq 丢弃。
export function withTimeout<T>(task: Promise<T>, ms: number): Promise<T> {
  return new Promise<T>((resolve, reject): void => {
    let settled: boolean = false;
    const timer: number = setTimeout((): void => {
      if (settled) {
        return;
      }
      settled = true;
      reject(new LoadTimeoutError(ms));
    }, ms);
    task.then((value: T): void => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timer);
      resolve(value);
    }, (reason: Object): void => {
      if (settled) {
        return;
      }
      settled = true;
      clearTimeout(timer);
      reject(reason);
    });
  });
}
