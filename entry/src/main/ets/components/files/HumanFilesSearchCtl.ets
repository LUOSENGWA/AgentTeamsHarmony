/*
 * 个人文件页 · 全局搜索编排控制器（自 pages/HumanFilesPage.ets 的 onSearch /
 * clearSearch / query / applySearch / searchLoadMore 行为保持拆出；非组件类，页面持有）。
 *
 * 与旧页逐条等价（见 scripts/selftest/07-pages-split.mjs）：
 *   - onSearch：记 raw + 清旧防抖定时器 + HF_SEARCH_DEBOUNCE_MS 后 apply；
 *   - apply：解析查询（hfParseSearchQuery）；未激活（空/不足 2 字符）→ 清结果/游标/错误；
 *     激活 → 递增序号 ++seq、loading=true、清 error/entries/nextKey、recursive+limit 拉取；
 *     响应按 seq 门丢弃过期；!paginated → 不可用（老控制器/无权限）；404/403/501 → 不可用；
 *     其余 → classifyError().detail 写入 error；finally 仅当前 seq 清 loading；
 *   - loadMore：无 nextKey / 正在加载更多 → 忽略；seq 递增后按 cursor 追加；
 *     失败 toast classifyError().detail；finally 仅当前 seq 清 loadingMore；
 *   - clear：seq 递增（作废在途）+ 清 raw/term/entries/nextKey/loading/loadingMore/error/unavailable；
 *   - dispose：离开页面清防抖定时器（与旧 aboutToDisappear 一致）。
 *
 * 状态归属：@State 仍在页面壳（唯一事实源）；控制器通过 HfSearchHost 读写，异步回调期间
 * 页面状态读写行为与旧页 this.* 逐行等价。不联网/不碰设备，便于源码级自测。
 */
import { AtConnection } from '../../services/ConnectionStore';
import { HfEntry, HfListOpts, HfListResult } from '../../services/AtHumanFilesModels';
import { hfListFiles } from '../../services/AtHumanFiles';
import { withTimeout, classifyError, LOAD_TIMEOUT_MS } from '../../services/LoadState';
import {
  HfSearchQuery,
  HF_SEARCH_DEBOUNCE_MS,
  HF_SEARCH_FETCH_LIMIT,
  hfParseSearchQuery
} from '../humanfiles/HumanFilesLogic';
import { HfSearchFailure, hfSearchFailureOf } from '../../services/files/humanFilesPageLogic';

// 页面宿主绑定（页面壳以箭头闭包接线；字段语义 = 旧页同名 @State / 方法）
export class HfSearchHost {
  getConn: () => AtConnection | null = (): AtConnection | null => null;
  getHuman: () => string = (): string => '';
  getRaw: () => string = (): string => '';
  getEntries: () => HfEntry[] = (): HfEntry[] => [];
  getNextKey: () => string = (): string => '';
  getLoadingMore: () => boolean = (): boolean => false;
  setRaw: (v: string) => void = (_v: string): void => {};
  setTerm: (v: string) => void = (_v: string): void => {};
  setEntries: (v: HfEntry[]) => void = (_v: HfEntry[]): void => {};
  setNextKey: (v: string) => void = (_v: string): void => {};
  setLoading: (v: boolean) => void = (_v: boolean): void => {};
  setLoadingMore: (v: boolean) => void = (_v: boolean): void => {};
  setError: (v: string) => void = (_v: string): void => {};
  setUnavailable: (v: boolean) => void = (_v: boolean): void => {};
  toast: (msg: string) => void = (_msg: string): void => {};
}

export class HumanFilesSearchCtl {
  private host: HfSearchHost;
  private timer: number = -1;
  // 搜索序号：清空 / 新搜索 / 加载更多均递增，过期响应不落（旧页 searchSeq 同口径）
  private seq: number = 0;

  constructor(host: HfSearchHost) {
    this.host = host;
  }

  // 输入防抖：清旧定时器 → HF_SEARCH_DEBOUNCE_MS 后 apply（旧页 onSearch 同口径）
  schedule(): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
    }
    this.timer = setTimeout((): void => {
      this.timer = -1;
      this.apply();
    }, HF_SEARCH_DEBOUNCE_MS);
  }

  clear(): void {
    this.seq += 1;
    this.host.setRaw('');
    this.host.setTerm('');
    this.host.setEntries([]);
    this.host.setNextKey('');
    this.host.setLoading(false);
    this.host.setLoadingMore(false);
    this.host.setError('');
    this.host.setUnavailable(false);
  }

  dispose(): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  apply(): void {
    const q: HfSearchQuery = hfParseSearchQuery(this.host.getRaw());
    this.host.setTerm(q.active ? q.term : '');
    if (!q.active) {
      this.host.setEntries([]);
      this.host.setNextKey('');
      this.host.setError('');
      return;
    }
    const c: AtConnection | null = this.host.getConn();
    if (c === null) {
      return;
    }
    const seq: number = ++this.seq;
    this.host.setLoading(true);
    this.host.setError('');
    this.host.setUnavailable(false);
    this.host.setEntries([]);
    this.host.setNextKey('');
    const opts: HfListOpts = new HfListOpts();
    opts.recursive = true;
    opts.limit = HF_SEARCH_FETCH_LIMIT;
    withTimeout(hfListFiles(c, this.host.getHuman(), '', opts), LOAD_TIMEOUT_MS)
      .then((r: HfListResult): void => {
        if (seq !== this.seq) {
          return;
        }
        if (!r.paginated) {
          this.host.setUnavailable(true);
          return;
        }
        this.host.setEntries(r.entries);
        this.host.setNextKey(r.nextKey);
      }).catch((e: Object): void => {
        if (seq !== this.seq) {
          return;
        }
        const f: HfSearchFailure = hfSearchFailureOf(e);
        if (f.unavailable) {
          this.host.setUnavailable(true);
          return;
        }
        this.host.setError(f.detail);
      }).finally((): void => {
        if (seq === this.seq) {
          this.host.setLoading(false);
        }
      });
  }

  loadMore(): void {
    const c: AtConnection | null = this.host.getConn();
    if (c === null || this.host.getNextKey().length === 0 || this.host.getLoadingMore()) {
      return;
    }
    const seq: number = ++this.seq;
    this.host.setLoadingMore(true);
    const opts: HfListOpts = new HfListOpts();
    opts.recursive = true;
    opts.limit = HF_SEARCH_FETCH_LIMIT;
    opts.cursor = this.host.getNextKey();
    withTimeout(hfListFiles(c, this.host.getHuman(), '', opts), LOAD_TIMEOUT_MS)
      .then((r: HfListResult): void => {
        if (seq !== this.seq) {
          return;
        }
        this.host.setEntries(this.host.getEntries().concat(r.entries));
        this.host.setNextKey(r.nextKey);
      }).catch((e: Object): void => {
        if (seq === this.seq) {
          this.host.toast(classifyError(e as Object).detail);
        }
      }).finally((): void => {
        if (seq === this.seq) {
          this.host.setLoadingMore(false);
        }
      });
  }
}
