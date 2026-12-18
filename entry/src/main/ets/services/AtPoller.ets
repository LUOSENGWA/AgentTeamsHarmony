/*
 * 统一轮询调度器——Web usePoller.ts createPoller 核心的移动端移植（聊天轮询收口）：
 *   - 单链 setTimeout（非 setInterval）：fn 完成才排下一轮，防请求堆积；
 *   - 失败退避：下一轮间隔 = min(interval × 2^失败数, 120s)，成功清零；
 *   - 抖动：每轮间隔 ±10%，防多个 poller 同刻同步打点；
 *   - 前后台门控：App 后台清定时器暂停；回前台闲置超过 catchUp（interval×2）
 *     立即补跑一次，否则恢复正常节拍。
 *
 * 移动端变体（Web 的 document.hidden / isActive / poke 无对应消费方）：
 *   - 前后台由模块级旗标驱动：EntryAbility onForeground/onBackground 调 atPollerSetForeground；
 *   - fn 返回 Promise<boolean>：true = 成功或守卫跳过（不计失败），false = 失败（计入退避）；
 *   - 不搬 poke：用户动作后的即时补轮询由 ChatRoomPane 自有 schedulePollSoon 承担，
 *     不降级为 poller 节拍内的节流判定。
 *
 * 不变量：timer 存在 ⇔ started && appForeground && !inFlight
 * （后台/停用时定时器必不存在；in-flight 期间让渡给 run 续程统一调度，无重建竞态链）。
 */

import { notifyAppForeground } from './AppEvents';

let appForeground: boolean = true;
const pollers: Set<AtPoller> = new Set();

/** 当前前台态（非 AtPoller 的自适应轮询链做前后台门控读取）。 */
export function isAppForeground(): boolean {
  return appForeground;
}

/** EntryAbility 前后台回调：全体在册 poller 批量暂停/恢复（含补跑判定）。
 *  翻转时广播 APP_FOREGROUND_EVENT：SGLang 1s/5s 自适应单链等非 AtPoller 链据此回前台 re-arm。 */
export function atPollerSetForeground(fg: boolean): void {
  if (fg === appForeground) {
    return;
  }
  appForeground = fg;
  notifyAppForeground();
  pollers.forEach((p: AtPoller): void => {
    p.onForegroundChanged(fg);
  });
}

export class AtPoller {
  private runFn: () => Promise<boolean>;
  private intervalMs: number;
  private timer: number = -1;
  private started: boolean = false;
  private inFlight: boolean = false;
  private failures: number = 0;
  // 最近一次 fn 完成的时刻（catch-up 闲置判定基准；0 = 从未跑过）
  private lastRunAt: number = 0;

  constructor(runFn: () => Promise<boolean>, intervalMs: number) {
    this.runFn = runFn;
    this.intervalMs = intervalMs;
  }

  // 幂等：入册并按当前前后台态恢复调度（后台中则等回前台补跑）
  start(): void {
    if (this.started) {
      return;
    }
    this.started = true;
    pollers.add(this);
    this.sync();
  }

  // 幂等：出册并清定时器（in-flight 续程由 started 守卫不再调度）
  stop(): void {
    if (!this.started) {
      return;
    }
    this.started = false;
    pollers.delete(this);
    this.clearTimer();
  }

  /** 前后台翻转：bg → 清定时器暂停；fg → 恢复调度（闲置超 catchUp 立即补跑）。 */
  onForegroundChanged(fg: boolean): void {
    if (!this.started) {
      return;
    }
    if (!fg) {
      this.clearTimer();
      return;
    }
    this.sync();
  }

  /** 恢复调度：in-flight 让渡给 run 续程；闲置超 catchUp 立即补跑；否则正常排程。 */
  private sync(): void {
    if (!this.started || !appForeground || this.inFlight) {
      return;
    }
    if (this.lastRunAt > 0 && Date.now() - this.lastRunAt > this.intervalMs * 2) {
      void this.runOnce();
      return;
    }
    this.schedule(this.jittered());
  }

  private clearTimer(): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  private schedule(delay: number): void {
    this.clearTimer();
    if (!this.started || !appForeground || this.inFlight) {
      return;
    }
    this.timer = setTimeout((): void => {
      this.timer = -1;
      void this.tick();
    }, delay);
  }

  /** 抖动间隔：interval × (1 + (rand×2−1) × 0.1) */
  private jittered(): number {
    return this.intervalMs * (1 + (Math.random() * 2 - 1) * 0.1);
  }

  /** 下一轮间隔：有失败走退避（×2^失败数封顶 120s），否则基础抖动间隔 */
  private nextDelay(): number {
    if (this.failures > 0) {
      return Math.min(this.intervalMs * Math.pow(2, this.failures), 120000);
    }
    return this.jittered();
  }

  private async tick(): Promise<void> {
    if (!this.started || !appForeground || this.inFlight) {
      return;
    }
    await this.runOnce();
  }

  /** 执行 fn 并 await 完成（防堆积）；成功清零失败计数、失败 +1；随后排下一轮。 */
  private async runOnce(): Promise<void> {
    this.inFlight = true;
    let ok: boolean = true;
    try {
      ok = await this.runFn();
    } catch (e) {
      ok = false;
    }
    this.inFlight = false;
    this.lastRunAt = Date.now();
    this.failures = ok ? 0 : this.failures + 1;
    // 续程统一调度：in-flight 期间 App 退后台 / 房间已停用时守卫自然挡掉排程
    if (this.started && appForeground) {
      this.schedule(this.nextDelay());
    }
  }
}
