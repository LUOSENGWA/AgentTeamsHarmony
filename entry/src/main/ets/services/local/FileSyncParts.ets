/*
 * 个人文件域离线镜像 —— 引擎配套（流式下载层 + 调度器 + UI 状态层）。
 * 从引擎主文件拆出（单文件 ≤800 行纪律）；本文件只依赖引擎的公开
 * 轮入口与状态单例读取，不反向耦合协议解析。
 *
 * 流式下载：@kit.NetworkKit http requestInStream + @kit.CoreFileKit 分片
 * 落盘，任何时刻内存中只有一片 chunk（大文件内存红线）；直接写最终
 * 路径（截断新建）——索引只在整文件校验通过后更新，半途残留的旧
 * 版本必然 etag 不匹配，下轮自然重下，无临时文件对账负担。
 * 非 2xx 的 HTTP 状态码从 requestInStream 的拒绝错误取（http 套件以
 * BusinessError code=状态码 拒绝），传输层失败归 0。
 */

import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';
import { BusinessError, emitter } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AtConnection, AtAddress, loadConnectionSafe } from '../ConnectionStore';
import {
  TIER_BIG_MS,
  TIER_MID_MS,
  baseUrlOf,
  headersForUrl,
  orderedAddresses,
  resolvedCtlToken,
  shouldFailoverStatus
} from './AtLocalCore';
import { FileSyncState, fsEnsureDir, fsRelSafe, fsWriteMirrorFile } from './FileSyncState';
import { fsPrepareMirror, fsRunRound, fsStateOf, fsStateSet } from './FileSyncEngine';
import { isAppForeground } from '../AtPoller';
import { getHumanName, getStorageAcct } from '../AtLive';
import { APP_FOREGROUND_EVENT } from '../AppEvents';
import { t, tf } from '../I18n';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atFileSync';

// ---------- 流式下载 ----------

// 流中途断兜底：连续无 chunk 的沉默时长（socket 级读超时已覆盖大部分，
// 这里兜「头部已到、流中途断」的悬挂——触发即按传输失败处理，整文件重下）
const FS_STALL_MS: number = 90000;

// 流式下载结果。code: 0 = 传输失败；3 位 = HTTP 状态（200/304/404/…）
export interface FsStreamOutcome {
  code: number;
  bytes: number;
}

function fsStreamToken(conn: AtConnection): string {
  const ctl: string = resolvedCtlToken(conn);
  return ctl.length > 0 ? ctl : conn.matrix.accessToken;
}

// 单地址一次流式 GET。写 destPath（截断新建）；2xx 等 dataEnd 收尾，
// 非 2xx / 传输失败按上述口径归码。
function fsStreamOnce(a: AtAddress, conn: AtConnection, pathAndQuery: string,
  extra: Record<string, string>, destPath: string): Promise<FsStreamOutcome> {
  return new Promise<FsStreamOutcome>((resolve: (o: FsStreamOutcome) => void) => {
    let file: fileIo.File | null = null;
    let bytes: number = 0;
    let settled: boolean = false;
    let statusCode: number = 0;
    let stallTimer: number = -1;
    const req: http.HttpRequest = http.createHttp();

    const clearStall = (): void => {
      if (stallTimer >= 0) {
        clearTimeout(stallTimer);
        stallTimer = -1;
      }
    };

    const finish = (code: number): void => {
      if (settled) {
        return;
      }
      settled = true;
      clearStall();
      const f: fileIo.File | null = file;
      file = null;
      if (f !== null) {
        try {
          fileIo.closeSync(f);
        } catch (e) {
          // 已关闭
        }
      }
      try {
        req.destroy();
      } catch (e) {
        // 已销毁
      }
      resolve({ code: code, bytes: bytes });
    };

    try {
      const slash: number = destPath.lastIndexOf('/');
      if (slash > 0) {
        fsEnsureDir(destPath.slice(0, slash));
      }
      hilog.info(LOG_DOMAIN, LOG_TAG, 'streamGet dest: %{public}s', destPath);
      file = fileIo.openSync(destPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    } catch (e) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'open mirror file fail code=%{public}s msg=%{public}s',
        String((e as BusinessError).code), (e as Error).message);
      finish(0);
      return;
    }

    // 流中途断兜底：连续 FS_STALL_MS 无 chunk → 按传输失败收尾
    const armStall = (): void => {
      clearStall();
      stallTimer = setTimeout((): void => { finish(0); }, FS_STALL_MS);
    };

    req.on('dataReceive', (data: ArrayBuffer): void => {
      const f: fileIo.File | null = file;
      if (f === null) {
        return;
      }
      try {
        // fd 位置随写自动前进（文件已 TRUNC 打开，顺序追加）
        fileIo.writeSync(f.fd, data);
        bytes += data.byteLength;
        armStall();
      } catch (e) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'mirror chunk write fail: %{public}s', (e as Error).message);
        finish(0);
      }
    });
    req.on('dataEnd', (): void => {
      // 头部已到且 2xx（statusCode 在 resolve 回调置位）；非 2xx 走 catch
      finish(statusCode);
    });

    const h: Record<string, string> = { 'Authorization': `Bearer ${fsStreamToken(conn)}` };
    const ah: Record<string, string> = headersForUrl(a.url, conn);
    for (const k of Object.keys(ah)) {
      h[k] = ah[k];
    }
    for (const k of Object.keys(extra)) {
      h[k] = extra[k];
    }

    req.requestInStream(baseUrlOf(a) + pathAndQuery, {
      method: http.RequestMethod.GET,
      header: h,
      connectTimeout: TIER_MID_MS,
      readTimeout: TIER_BIG_MS,
      usingCache: false
    }).then((code: number): void => {
      statusCode = code;
      armStall();
      // 2xx：数据经 dataReceive 分片落盘，dataEnd 收尾
    }).catch((err: BusinessError): void => {
      const c: number = typeof err.code === 'number' ? err.code : 0;
      if (c >= 100 && c < 600) {
        // HTTP 状态（304/404/410/4xx/5xx…）：原样上报，调用方按语义分支
        finish(c);
      } else {
        // 传输层（超时 / 断网 / 非法 URL…）
        finish(0);
      }
    });
  });
}

// 多地址故障切换的流式 GET（语义同元数据拨号：确定性 4xx/304/2xx 即止，
// 5xx/429/401/403/408 换地址，全传输失败 → code 0）
export async function fsStreamGet(conn: AtConnection, pathAndQuery: string,
  extra: Record<string, string>, destPath: string): Promise<FsStreamOutcome> {
  const addrs: AtAddress[] = orderedAddresses(conn, 'controller');
  let last: FsStreamOutcome = { code: 0, bytes: 0 };
  for (const a of addrs) {
    const o: FsStreamOutcome = await fsStreamOnce(a, conn, pathAndQuery, extra, destPath);
    if (o.code < 100 || o.code >= 600) {
      last = o;
      continue;
    }
    if (o.code < 400 || !shouldFailoverStatus(o.code)) {
      return o;
    }
    last = o;
  }
  return last;
}

// ---------- 调度器（AtPoller 口径的独立单链） ----------

// 首轮延迟：进前台后 60s 首跑（不抢页面初始化 / 用户操作的带宽）
const FS_FIRST_DELAY_MS: number = 60000;
// 常规轮询间隔：300s ± 10% 抖动（防多链同刻打点）
const FS_INTERVAL_MS: number = 300000;
// 失败退避封顶（AtPoller 同值）
const FS_BACKOFF_CAP_MS: number = 120000;

// 单链 setTimeout（非 setInterval）：fn 完成才排下一轮，防请求堆积。
// 首轮 60s；成功 → 300s±10%；失败 → min(300s×2^fails, 120s)×(1±20%)
// （fails 读共享状态，跨进程重启保留）。前后台门控同 AtPoller：后台清
// 定时器暂停，回前台闲置超过 2×间隔立即补跑，否则恢复节拍。
// 不变量：timer 存在 ⇔ started && appForeground && !inFlight。
class FsScheduler {
  private ctx: common.UIAbilityContext;
  // 非 private：属主切换时由 fsSchedulerStart 重绑（轮次每轮现读）
  state: FileSyncState;
  private timer: number = -1;
  private started: boolean = false;
  private inFlight: boolean = false;
  private firstDone: boolean = false;
  // 最近一次轮完成的时刻（补跑闲置判定基准；0 = 从未跑过）
  private lastRunAt: number = 0;

  constructor(ctx: common.UIAbilityContext, state: FileSyncState) {
    this.ctx = ctx;
    this.state = state;
  }

  // 幂等：按当前前后台态恢复调度（后台中则等回前台补跑）
  start(): void {
    if (this.started) {
      return;
    }
    this.started = true;
    this.sync();
  }

  // 幂等：清定时器（in-flight 续程由 started 守卫不再调度）
  stop(): void {
    if (!this.started) {
      return;
    }
    this.started = false;
    this.clearTimer();
  }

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

  private sync(): void {
    if (!this.started || !isAppForeground() || this.inFlight) {
      return;
    }
    if (!this.firstDone) {
      this.schedule(FS_FIRST_DELAY_MS);
      return;
    }
    if (this.lastRunAt > 0 && Date.now() - this.lastRunAt > FS_INTERVAL_MS * 2) {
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
    if (!this.started || !isAppForeground() || this.inFlight) {
      return;
    }
    this.timer = setTimeout((): void => {
      this.timer = -1;
      void this.tick();
    }, delay);
  }

  /** 抖动间隔：300s × (1 + (rand×2−1) × 0.1) */
  private jittered(): number {
    return FS_INTERVAL_MS * (1 + (Math.random() * 2 - 1) * 0.1);
  }

  /** 下一轮间隔：有失败走退避（×2^fails 封顶 120s）±20% 抖动，否则基础抖动间隔 */
  private nextDelay(): number {
    const fails: number = this.state.fails;
    if (fails > 0) {
      const base: number = Math.min(FS_INTERVAL_MS * Math.pow(2, fails), FS_BACKOFF_CAP_MS);
      return base * (1 + (Math.random() * 2 - 1) * 0.2);
    }
    return this.jittered();
  }

  private async tick(): Promise<void> {
    if (!this.started || !isAppForeground() || this.inFlight) {
      return;
    }
    this.firstDone = true;
    await this.runOnce();
  }

  /** 立即跑一轮（切换镜像根后的全量校验用）：清定时器；后台 / 在飞轮则不动 */
  runNow(): void {
    if (!this.started || !isAppForeground() || this.inFlight) {
      return;
    }
    this.firstDone = true;
    this.clearTimer();
    void this.runOnce();
  }

  /** 执行一轮并 await 完成（防堆积）；轮函数自行落盘失败数；随后排下一轮。 */
  private async runOnce(): Promise<void> {
    this.inFlight = true;
    this.state.syncing = true;
    fsEmitState(); // 状态行切「同步中」
    try {
      // 每轮重取连接（重连 / 切换后凭证与地址集可能已变）
      const c: AtConnection | null = await loadConnectionSafe(this.ctx);
      // 账号切换窗口：当前连接账号必须与镜像属主一致（旧账号属主不得借新账号连接继续同步）
      const curHuman: string = getHumanName();
      const curScope: string = getStorageAcct();
      const ownerOk: boolean = curScope.length > 0 && this.state.scope.length > 0
        ? curScope === this.state.scope
        : curHuman === this.state.user;
      if (c === null || !this.state.enabled || this.state.user.length === 0 ||
        curHuman.length === 0 || curHuman !== this.state.user || !ownerOk) {
        // 守卫跳过：未连接 / 开关关闭 / 属主缺失 / 属主已切换，不计失败
      } else {
        await fsRunRound(c, this.state.user, this.state, this.ctx);
      }
    } catch (e) {
      // 轮内部已把可预期错误收敛为 false 返回；这里兜底未预期异常
      hilog.error(LOG_DOMAIN, LOG_TAG, 'round fail: %{public}s', e instanceof Error ? e.message : String(e));
    }
    this.inFlight = false;
    this.lastRunAt = Date.now();
    this.state.syncing = false;
    fsEmitState(); // 状态行回「N 个文件 · 上次同步」
    if (this.started && isAppForeground()) {
      this.schedule(this.nextDelay());
    }
  }
}

// ---------- 调度器单例（开关 / 页面生命周期驱动） ----------

let gScheduler: FsScheduler | null = null;
let gFgSubscribed: boolean = false;
const gFgListener: Callback<emitter.EventData> = (): void => {
  const s: FsScheduler | null = gScheduler;
  if (s !== null) {
    s.onForegroundChanged(isAppForeground());
  }
};

// 启动（幂等）：首启建单例并订阅前后台广播（AppEvents 无载荷，前台态
// 经 isAppForeground() 读）。ctx/state 只在首启绑定；状态实例由页面
// 初始化时经引擎单例注入，全生命周期同一份。
export function fsSchedulerStart(ctx: common.UIAbilityContext, st: FileSyncState): void {
  if (gScheduler === null) {
    gScheduler = new FsScheduler(ctx, st);
    if (!gFgSubscribed) {
      emitter.on(APP_FOREGROUND_EVENT, gFgListener);
      gFgSubscribed = true;
    }
  }
  gScheduler.state = st; // 重绑状态实例（属主切换后下一轮即用新属主状态）
  gScheduler.start();
}

// 停止（幂等）：清定时器暂停；订阅保留（模块级单订阅，无泄漏增量）
export function fsSchedulerStop(): void {
  const s: FsScheduler | null = gScheduler;
  if (s !== null) {
    s.stop();
  }
}

// 账号切换/登出：停调度 + 摘掉当前账号的 FileSyncState 单例。
// 旧账号的索引/游标仍在各自 kv 键（filesync_state:{user}）下，但不得继续以新账号
// 连接跑旧属主同步；文件页下次进入会按新 humanName 重新 load 并重启调度。
export function resetFileSyncForAccountChange(): void {
  fsSchedulerStop();
  fsStateSet(null);
}

// 切换镜像根后对齐：清游标 → 下一轮走全量快照（索引保留，只重下新根里
// 缺失的文件）；镜像已开启则立即跑一轮，否则留给下次开开关时的自然全量。
export function fsForceFullVerify(ctx: common.UIAbilityContext, st: FileSyncState): void {
  st.cursor = '';
  void st.save();
  fsPrepareMirror(ctx, st);
  if (st.enabled) {
    fsSchedulerStart(ctx, st);
    const s: FsScheduler | null = gScheduler;
    if (s !== null) {
      s.runNow();
    }
  }
}

// ---------- UI 状态行 / 开关 / 本端写回 ----------

// UI 上下文缓存（本端写回取镜像路径用；页面注册 / 切换开关时传入）
let gCtx: common.UIAbilityContext | null = null;

// UI 刷新事件（无 payload 口径：订阅者经 fsSyncInfo 读模块状态）
export const FS_SYNC_EVENT: string = 'at_filesync_state';

// 状态行快照（新引用驱动页面 @State 重渲）
export class FsSyncInfo {
  enabled: boolean = false;
  count: number = 0;
  lastOkTs: number = 0;
  syncing: boolean = false;
}

// 当前状态快照（纯读、无 I/O；未注册 = 全零）
export function fsSyncInfo(): FsSyncInfo {
  const info: FsSyncInfo = new FsSyncInfo();
  const s: FileSyncState | null = fsStateOf();
  if (s === null) {
    return info;
  }
  info.enabled = s.enabled;
  info.count = s.index.size;
  info.lastOkTs = s.lastOkTs;
  info.syncing = s.syncing;
  return info;
}

// 通知 UI 刷新（调度轮次起止、开关切换、本端写回后调用）
export function fsEmitState(): void {
  emitter.emit(FS_SYNC_EVENT);
}

// 状态行文案（未开启 / 同步中 / 尚未同步 / N 个文件 · 上次同步 HH:MM）
export function fsStatusText(): string {
  const info: FsSyncInfo = fsSyncInfo();
  if (!info.enabled) {
    return t($r('app.string.at_filesync_off'));
  }
  if (info.syncing) {
    return t($r('app.string.at_filesync_syncing'));
  }
  if (info.count <= 0) {
    return t($r('app.string.at_filesync_never'));
  }
  const hm: string = new Date(info.lastOkTs).toTimeString().slice(0, 5);
  return hm.length > 0
    ? `${tf($r('app.string.at_filesync_synced'), info.count)} · ${tf($r('app.string.at_filesync_last'), hm)}`
    : tf($r('app.string.at_filesync_synced'), info.count);
}

// 开关切换（页面 Toggle 回调唯一入口）：落盘 + 镜像根 + 调度启停 + 刷新
export function fsToggleEnabled(ctx: common.UIAbilityContext, v: boolean): void {
  const s: FileSyncState | null = fsStateOf();
  if (s === null) {
    return;
  }
  s.enabled = v;
  gCtx = ctx;
  void s.save();
  if (v) {
    fsPrepareMirror(ctx, s);
    fsSchedulerStart(ctx, s);
  } else {
    fsSchedulerStop();
  }
  fsEmitState();
}

// 本端写回钩子（文件域 PUT / presign commit 成功后调用）：镜像文件写回
// + 索引记 etag + 本端写标记——下轮 changes 探测跳过同路径同 etag 条目
// （自写条目就是自己刚写的，防误判为远端变更触发重下）。镜像写失败
// 不落标记（索引 etag 仍记本端版本；文件缺失下轮重下自愈）。
export function fsWriteHook(rel: string, bytes: Uint8Array, etag: string): void {
  const s: FileSyncState | null = fsStateOf();
  const c: common.UIAbilityContext | null = gCtx;
  if (s === null || c === null || !s.enabled || etag.length === 0 || !fsRelSafe(rel)) {
    return;
  }
  const raw: ArrayBuffer = bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
  if (!fsWriteMirrorFile(c, rel, raw)) {
    return;
  }
  s.markLocalWrite(rel, bytes.byteLength, etag);
  void s.save();
  fsEmitState();
}
