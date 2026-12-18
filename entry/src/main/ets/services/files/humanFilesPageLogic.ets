/*
 * 个人文件页 · 页面派生逻辑。
 *
 * 零 ArkUI；只做「页面状态 → 派生值 / 动作输入」：
 *   - 宽屏分栏/内容夹宽/列表可用宽（HF_SPLIT_MIN_W / HF_DETAIL_W / HF_HPAD 口径与旧页一致）；
 *   - 批量选择（选中判定/切换/剪除/选中条目/字节数/目录数）与批量下载/删除预分拣；
 *   - 详情槽条目反查（当前目录 → 搜索结果回退）与目录选中占位；
 *   - 搜索激活判据、搜索失败分档（404/403/501 + 超时/网络 → 不可用 vs 可读错误）；
 *   - 列表请求选项（recursive + limit + cursor）、视图记忆（sortKey/asc/lastDir）；
 *   - 目录改名/移动后当前目录引用修正（afterMove 口径）、列表分页/轮询守卫判据。
 *
 * 行为保持（与旧页 HumanFilesPage 同名方法逐条等价）：
 *   - 宽屏门槛 1320vp；内容列夹宽 1200vp；分栏后列表区扣 HF_DETAIL_W(320) + 1vp 分隔线 + 左右内边距；
 *   - 选中条目按 entries 顺序（非 selected 顺序）；剪除只保留当前 entries 仍存在的 rel；
 *   - 搜索 404/403/501 → 不可用（不报错），其余按 classifyError().detail 报错；
 *   - 迁移后目录映射：cur == old → new；cur 以 old+'/' 开头 → new + 后缀；其余不动。
 * 注意：文件/目录实际 API、镜像（FileSyncState/applyMirrorRoot/fsToggleEnabled）、属主 humanName 与
 * 作用域（getHumanName/getStorageAcct）不在此模块；页面壳保留取数/镜像重绑/属主传参，
 * 数据层（AtHumanFiles*）按 humanName 做属主校验。
 */
import { HfEntry, HfError, HfListOpts, HfViewState } from '../AtHumanFilesModels';
import { classifyError } from '../LoadState';
import { wideDetailClampW, BP_LG, CONTENT_MAX_DETAIL } from '../../theme/Breakpoints';

// 详情栏宽（vp）
export const HF_DETAIL_W: number = 320;
// 宽屏主从分栏门槛（插件 SPLIT_MIN_WIDTH=1320；内容列已夹宽 1200，
// 分栏后列表区 = 1200-24-320-1 = 855 ≥ 插件 LIST_MIN_SPLIT_WIDTH=700，无需降档）
export const HF_SPLIT_MIN_W: number = 1320;
// 页面内容水平内边距（build() 内容列实际施加的 L/R padding；listW() 同口径扣减）
export const HF_HPAD: number = 12;

// 宽屏主从分栏（插件 SPLIT_MIN_WIDTH=1320 同口径；原 BP_2COL=800 偏低）
export function hfWideOf(pageW: number): boolean {
  return pageW >= HF_SPLIT_MIN_W;
}

export function hfContentClampWOf(pageW: number): Length {
  // 主从页宽屏放宽（与仓内双栏页同源：CONTENT_MAX_DETAIL=1200）
  return wideDetailClampW(pageW, 0);
}

// 列表区可用宽（vp）——口径与 build() 实际布局一致：
// 内容列（宽 contentClampW）左右各施加 HF_HPAD 内边距；
// 宽屏再扣详情栏 HF_DETAIL_W 与 SplitPane 的 1vp 竖向分隔线。
export function hfListWOf(pageW: number): number {
  const w: number = pageW > 0 ? pageW : 360;
  const contentW: number = w >= BP_LG ? Math.min(w, CONTENT_MAX_DETAIL) : w;
  if (hfWideOf(pageW)) {
    return contentW - HF_HPAD * 2 - HF_DETAIL_W - 1;
  }
  return contentW - HF_HPAD * 2;
}

// ---------- 批量选择 ----------

export function hfIsSelectedOf(selected: string[], rel: string): boolean {
  return selected.indexOf(rel) >= 0;
}

export function hfToggleSelectedOf(selected: string[], rel: string): string[] {
  if (hfIsSelectedOf(selected, rel)) {
    return selected.filter((p: string): boolean => p !== rel);
  }
  return selected.concat([rel]);
}

// 刷新 / 切目录后剔除已消失的路径
export function hfPrunedSelectedOf(selected: string[], entries: HfEntry[]): string[] {
  if (selected.length === 0) {
    return selected;
  }
  const keep: string[] = [];
  for (const p of selected) {
    for (const e of entries) {
      if (e.rel === p) {
        keep.push(p);
        break;
      }
    }
  }
  return keep.length !== selected.length ? keep : selected;
}

// 选中条目按 entries 顺序（与旧页 selectedEntries 口径一致）
export function hfSelectedEntriesOf(entries: HfEntry[], selected: string[]): HfEntry[] {
  const out: HfEntry[] = [];
  for (const e of entries) {
    if (hfIsSelectedOf(selected, e.rel)) {
      out.push(e);
    }
  }
  return out;
}

export function hfSelectedBytesOf(items: HfEntry[]): number {
  let n: number = 0;
  for (const e of items) {
    n += e.size;
  }
  return n;
}

export function hfSelectedDirsOf(items: HfEntry[]): number {
  let n: number = 0;
  for (const e of items) {
    if (e.isDir) {
      n += 1;
    }
  }
  return n;
}

// 批量下载：只取选中项里的文件；批量删除：文件走删除，目录只计数（沿用旧页 toast 提示口径）
export function hfBatchFilesOf(items: HfEntry[]): HfEntry[] {
  return items.filter((e: HfEntry): boolean => !e.isDir);
}

// ---------- 详情槽 ----------

// 详情槽内容：目录选中（或已失效）→ 占位（插件 focusedIsDir 同口径）
export function hfPaneEntryOf(detailIsDir: boolean, entry: HfEntry | null): HfEntry | null {
  if (detailIsDir) {
    return null;
  }
  return entry;
}

// 详情条目反查：当前目录 entries 优先，搜索结果回退（循环外取一次 rel；
// @performance/hp-arkui-no-state-var-access-in-loop 口径同旧页）
export function hfDetailEntryOf(entries: HfEntry[], searchEntries: HfEntry[], rel: string): HfEntry | null {
  if (rel.length === 0) {
    return null;
  }
  for (const e of entries) {
    if (e.rel === rel) {
      return e;
    }
  }
  for (const e of searchEntries) {
    if (e.rel === rel) {
      return e;
    }
  }
  return null;
}

// ---------- 搜索 ----------

export function hfSearchActiveOf(searchTerm: string, unavailable: boolean): boolean {
  return searchTerm.length > 0 && !unavailable;
}

export class HfSearchFailure {
  // true = 老控制器/无权限（404/403/501）→ 搜索不可用横幅（不报错）；false = 可读错误
  unavailable: boolean = false;
  detail: string = '';
}

export function hfSearchFailureOf(e: Object): HfSearchFailure {
  const out: HfSearchFailure = new HfSearchFailure();
  const he: HfError | null = e instanceof HfError ? e as HfError : null;
  if (he !== null && (he.status === 404 || he.status === 403 || he.status === 501)) {
    out.unavailable = true;
    return out;
  }
  out.detail = classifyError(e as Object).detail;
  return out;
}

// ---------- 请求选项 / 视图记忆 ----------

// 列表请求选项（当前目录递归 1000 / 否则单层；游标由分页/搜索追加）
export function hfListOptsOf(recursive: boolean, cursor: string): HfListOpts {
  const o: HfListOpts = new HfListOpts();
  o.recursive = recursive;
  o.limit = recursive ? 1000 : 0;
  o.cursor = cursor;
  return o;
}

export function hfViewStateOf(sortKey: string, asc: boolean, lastDir: string): HfViewState {
  const v: HfViewState = new HfViewState();
  v.sortKey = sortKey;
  v.asc = asc;
  v.lastDir = lastDir;
  return v;
}

// ---------- 目录迁移 / 轮询守卫 ----------

// 目录改名/移动成功后当前目录引用修正（afterMove 口径；其余文件由 ops 刷新）
export function hfAfterMoveDirOf(currentDir: string, oldRel: string, newRel: string): string {
  if (currentDir === oldRel) {
    return newRel;
  }
  if (currentDir.startsWith(`${oldRel}/`)) {
    return newRel + currentDir.slice(oldRel.length);
  }
  return currentDir;
}

// 30s 轮询守卫（插件 shouldPoll 同口径）：未连接 / 加载更多中 / 搜索态 / 错误态 → 不打扰
export function hfShouldPollOf(connected: boolean, loadingMore: boolean, searchActive: boolean,
  errorText: string): boolean {
  if (!connected || loadingMore || searchActive) {
    return false;
  }
  return errorText.length === 0;
}
