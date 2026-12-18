/*
 * 个人文件页 —— 纯展示逻辑（排序 / 类型 / 搜索 / 配额表单 / 回收站排序 /
 * 面包屑 / 网格列数）。全部无网络、无 UI，便于与插件同口径对照：
 *   manage/files/sortModel.ts、globalSearch.ts、quotaEdit.ts、TrashDialog.tsx
 *   （trashSortRows / trashFilter）、targetDir.ts、FilesSection.tsx（breadcrumbParts /
 *   sizeCell / fileTypeLabel / maskEtag / loadedChildCount / columnsFor）。
 *
 * 为什么不在 services/AtHumanFilesModels.ets：该文件是数据层（写范围外）；
 * 本文件只做页面派生，不改变 API 形态。
 */

import {
  HfEntry,
  HfQuota,
  HfTrashEntry,
  hfExtOf,
  hfParentDir,
  hfRelBase
} from '../../services/AtHumanFilesModels';
import { t } from '../../services/I18n';

// ---------- 视图模式 ----------

export const HF_VIEW_LIST: string = 'list';
export const HF_VIEW_TREE: string = 'tree';
export const HF_VIEW_GRID: string = 'grid';

export function hfViewIndex(v: string): number {
  if (v === HF_VIEW_TREE) {
    return 1;
  }
  if (v === HF_VIEW_GRID) {
    return 2;
  }
  return 0;
}

export function hfViewOfIndex(i: number): string {
  if (i === 1) {
    return HF_VIEW_TREE;
  }
  if (i === 2) {
    return HF_VIEW_GRID;
  }
  return HF_VIEW_LIST;
}

// ---------- 排序（键 = name / size / type / time；目录恒在前） ----------

function hfTsMs(iso: string): number {
  if (iso.length === 0) {
    return 0;
  }
  const t: number = Date.parse(iso);
  return isNaN(t) ? 0 : t;
}

function hfCollateName(a: string, b: string): number {
  return a.localeCompare(b, undefined, { numeric: true });
}

// 类型键的比较值：文件夹 / 扩展名大写 / 文件（与插件 fileTypeLabel 同源）
export function hfEntryTypeValue(e: HfEntry): string {
  if (e.isDir) {
    return t($r('app.string.at_files_kind_dir'));
  }
  const ext: string = hfExtOf(e.name);
  return ext.length > 0 ? ext.toUpperCase() : t($r('app.string.at_files_kind_file'));
}

export function hfSortEntriesBy(entries: HfEntry[], key: string, asc: boolean): HfEntry[] {
  const arr: HfEntry[] = entries.slice();
  arr.sort((a: HfEntry, b: HfEntry): number => {
    if (a.isDir !== b.isDir) {
      return a.isDir ? -1 : 1;
    }
    let r: number = 0;
    if (key === 'size') {
      r = a.size - b.size;
    } else if (key === 'time') {
      // 缺失时间恒排最后（不随方向翻转）
      const ta: number = hfTsMs(a.updatedAt);
      const tb: number = hfTsMs(b.updatedAt);
      if (ta === 0 && tb !== 0) {
        return 1;
      }
      if (tb === 0 && ta !== 0) {
        return -1;
      }
      r = ta - tb;
    } else if (key === 'type') {
      r = hfCollateName(hfEntryTypeValue(a), hfEntryTypeValue(b));
    } else {
      r = hfCollateName(a.name, b.name);
    }
    if (r === 0) {
      r = hfCollateName(a.name, b.name);
    }
    return asc ? r : -r;
  });
  return arr;
}

// 详情 ETag 脱敏（前 12 位）
export function hfMaskEtag(etag: string): string {
  if (etag.length === 0) {
    return '—';
  }
  return etag.length > 12 ? `${etag.slice(0, 12)}…` : etag;
}

// 目录详情「子项数（已加载）」：只统计当前列表里该目录的直接子项
export function hfLoadedChildCount(entries: HfEntry[], dirRel: string): number {
  const base: string = dirRel.replace(/\/+$/, '');
  let n: number = 0;
  for (const e of entries) {
    if (hfParentDir(e.rel) === base) {
      n += 1;
    }
  }
  return n;
}

// ---------- 全局搜索（插件 files/globalSearch.ts 同口径） ----------

export const HF_SEARCH_MIN_CHARS: number = 2;
export const HF_SEARCH_RESULT_CAP: number = 200;
export const HF_SEARCH_FETCH_LIMIT: number = 1000;
export const HF_SEARCH_DEBOUNCE_MS: number = 250;

export class HfSearchQuery {
  raw: string = '';
  // 小写归一匹配串
  term: string = '';
  tooShort: boolean = false;
  active: boolean = false;
}

export function hfParseSearchQuery(raw: string): HfSearchQuery {
  const q: HfSearchQuery = new HfSearchQuery();
  q.raw = raw;
  const display: string = raw.trim();
  q.term = display.toLowerCase();
  q.tooShort = display.length > 0 && display.length < HF_SEARCH_MIN_CHARS;
  q.active = q.term.length >= HF_SEARCH_MIN_CHARS;
  return q;
}

export class HfSearchHits {
  results: HfEntry[] = [];
  matched: number = 0;
  capped: boolean = false;
}

class HfSearchHit {
  entry: HfEntry;
  rank: number;

  constructor(entry: HfEntry, rank: number) {
    this.entry = entry;
    this.rank = rank;
  }
}

function hfSearchRank(e: HfEntry, term: string): number {
  const name: string = e.name.toLowerCase();
  if (name.startsWith(term)) {
    return 0;
  }
  if (name.indexOf(term) >= 0) {
    return 1;
  }
  if (e.rel.toLowerCase().indexOf(term) >= 0) {
    return 2;
  }
  return -1;
}

export function hfRankSearch(entries: HfEntry[], q: HfSearchQuery): HfSearchHits {
  const out: HfSearchHits = new HfSearchHits();
  if (!q.active) {
    return out;
  }
  const hits: HfSearchHit[] = [];
  for (const e of entries) {
    const rank: number = hfSearchRank(e, q.term);
    if (rank >= 0) {
      hits.push(new HfSearchHit(e, rank));
    }
  }
  hits.sort((a: HfSearchHit, b: HfSearchHit): number => {
    if (a.rank !== b.rank) {
      return a.rank - b.rank;
    }
    if (a.entry.isDir !== b.entry.isDir) {
      return a.entry.isDir ? -1 : 1;
    }
    return hfCollateName(a.entry.name, b.entry.name);
  });
  out.matched = hits.length;
  const n: number = hits.length > HF_SEARCH_RESULT_CAP ? HF_SEARCH_RESULT_CAP : hits.length;
  for (let i: number = 0; i < n; i++) {
    out.results.push(hits[i].entry);
  }
  out.capped = hits.length > n;
  return out;
}

// 结果行副行「相对路径的父目录」（根层 = ''）
export function hfResultParent(rel: string): string {
  const trimmed: string = rel.replace(/\/+$/, '');
  const i: number = trimmed.lastIndexOf('/');
  return i < 0 ? '' : trimmed.slice(0, i);
}

// ---------- 配额表单（插件 files/quotaEdit.ts 同口径，十进制） ----------

const HF_QUOTA_MB: number = 1000000;
const HF_QUOTA_GB: number = 1000000000;

export class HfQuotaForm {
  // null = 留空 = 不限；0 = 零额度
  value: number | null = null;
  unit: string = 'MB';
  files: number | null = null;
}

export class HfQuotaFormInit {
  form: HfQuotaForm = new HfQuotaForm();
  // 容量输入框文本（数值 → 文本；空 = 不限）
  capacityText: string = '';
  filesText: string = '';
}

function hfQuotaNumText(v: number): string {
  const rounded: number = Math.round(v * 10) / 10;
  return Number.isInteger(rounded) ? `${rounded}` : rounded.toFixed(1);
}

// 字节 → 表单（最大适用单位：≥1GB → GB，否则 MB；0 → 0 回显）
export function hfQuotaFormInit(q: HfQuota | null): HfQuotaFormInit {
  const init: HfQuotaFormInit = new HfQuotaFormInit();
  if (q === null || q.quotaBytes === null) {
    init.form.value = null;
    init.form.unit = 'MB';
  } else if (q.quotaBytes === 0) {
    init.form.value = 0;
    init.form.unit = 'MB';
  } else if (q.quotaBytes >= HF_QUOTA_GB) {
    init.form.value = Math.round((q.quotaBytes / HF_QUOTA_GB) * 10) / 10;
    init.form.unit = 'GB';
  } else if (q.quotaBytes >= HF_QUOTA_MB) {
    init.form.value = Math.round((q.quotaBytes / HF_QUOTA_MB) * 10) / 10;
    init.form.unit = 'MB';
  } else {
    // <1MB 的旧值按 MB 保留 6 位，避免回显成 0
    init.form.value = Math.round((q.quotaBytes / HF_QUOTA_MB) * 1e6) / 1e6;
    init.form.unit = 'MB';
  }
  init.form.files = q !== null && q.quotaFiles !== null && q.quotaFiles >= 0
    ? Math.floor(q.quotaFiles) : null;
  init.capacityText = init.form.value === null ? '' : hfQuotaNumText(init.form.value);
  init.filesText = init.form.files === null ? '' : `${init.form.files}`;
  return init;
}

// 输入文本 → 数值（空 = null；非数字 = NaN）
export function hfQuotaInputValue(text: string): number {
  const s: string = text.trim();
  if (s.length === 0) {
    return NaN;
  }
  if (!/^\d+(\.\d+)?$/.test(s)) {
    return NaN;
  }
  return parseFloat(s);
}

// 容量文本 → 字节（空 = 不限；非法 = NaN）
export function hfQuotaBytesOf(capacityText: string, unit: string): number {
  const s: string = capacityText.trim();
  if (s.length === 0) {
    return NaN;
  }
  const v: number = hfQuotaInputValue(s);
  if (isNaN(v) || v < 0) {
    return NaN;
  }
  return Math.round(v * (unit === 'GB' ? HF_QUOTA_GB : HF_QUOTA_MB));
}

export function hfQuotaFilesOf(filesText: string): number {
  const s: string = filesText.trim();
  if (s.length === 0) {
    return NaN;
  }
  const v: number = hfQuotaInputValue(s);
  if (isNaN(v) || v < 0) {
    return NaN;
  }
  return Math.floor(v);
}

// 千分位（不依赖 locale；插件 quotaExactText 同款）
function hfGroupThousands(n: number): string {
  const s: string = `${Math.trunc(Math.abs(n))}`;
  const sign: string = n < 0 ? '-' : '';
  return sign + s.replace(/\B(?=(\d{3})+(?!\d))/g, ',');
}

// 实时换算提示（1.5 GB = 1,500,000,000 bytes）
export function hfQuotaExactText(capacityText: string, unit: string): string {
  const bytes: number = hfQuotaBytesOf(capacityText, unit);
  if (isNaN(bytes)) {
    return '';
  }
  const v: number = parseFloat(capacityText.trim());
  return `${hfQuotaNumText(v)} ${unit} = ${hfGroupThousands(bytes)} bytes`;
}

// 展示层：≥1GB → GB、≥1MB → MB、其余 bytes
export function hfQuotaFormatValue(bytes: number): string {
  if (bytes < 0 || isNaN(bytes)) {
    return '—';
  }
  if (bytes >= HF_QUOTA_GB) {
    return `${hfQuotaNumText(bytes / HF_QUOTA_GB)} GB`;
  }
  if (bytes >= HF_QUOTA_MB) {
    return `${hfQuotaNumText(bytes / HF_QUOTA_MB)} MB`;
  }
  return `${Math.round(bytes)} B`;
}

// ---------- 回收站（搜索 / 排序，插件 files/TrashDialog.tsx 同口径） ----------

export function hfFilterTrashExt(entries: HfTrashEntry[], query: string): HfTrashEntry[] {
  const q: string = query.trim().toLowerCase();
  if (q.length === 0) {
    return entries.slice();
  }
  const out: HfTrashEntry[] = [];
  for (const e of entries) {
    const dp: string = e.displayPath().toLowerCase();
    const caller: string = e.caller.toLowerCase();
    if (dp.indexOf(q) >= 0 || caller.indexOf(q) >= 0) {
      out.push(e);
    }
  }
  return out;
}

function hfTrashTime(e: HfTrashEntry): number | null {
  if (e.deletedAt.length === 0) {
    return null;
  }
  const t: number = Date.parse(e.deletedAt);
  return isNaN(t) ? null : t;
}

// key = time / size / name；缺失值恒排尾；同值按 id 稳定
export function hfSortTrashExt(entries: HfTrashEntry[], key: string, asc: boolean): HfTrashEntry[] {
  const arr: HfTrashEntry[] = entries.slice();
  arr.sort((a: HfTrashEntry, b: HfTrashEntry): number => {
    let r: number = 0;
    if (key === 'size') {
      r = a.size - b.size;
    } else if (key === 'name') {
      r = hfCollateName(hfRelBase(a.displayPath()).toLowerCase(),
        hfRelBase(b.displayPath()).toLowerCase());
    } else {
      const ta: number | null = hfTrashTime(a);
      const tb: number | null = hfTrashTime(b);
      if (ta === null && tb !== null) {
        return 1;
      }
      if (tb === null && ta !== null) {
        return -1;
      }
      r = (ta === null || tb === null) ? 0 : (ta as number) - (tb as number);
    }
    if (r === 0) {
      r = a.id.localeCompare(b.id);
    }
    return asc ? r : -r;
  });
  return arr;
}

// ---------- 面包屑 / 目标目录 / 网格列 ----------

export function hfBreadcrumbParts(dirRel: string): string[] {
  const clean: string = dirRel.replace(/^\/+/, '').replace(/\/+$/, '');
  if (clean.length === 0) {
    return [];
  }
  return clean.split('/').filter((s: string): boolean => s.length > 0);
}

// 上传 / 新建目标（树选中目录优先；尾斜杠归一）
export function hfResolveTargetDir(uploadDir: string, dirPath: string): string {
  const s: string = uploadDir.length > 0 ? uploadDir : dirPath;
  return s.replace(/\/+$/, '');
}

export function hfTargetDirLabel(target: string, rootLabel: string): string {
  const clean: string = target.replace(/\/+$/, '');
  return clean.length === 0 ? rootLabel : `${clean}/`;
}

// 移动目标候选 = 根 + 当前目录下已加载的子目录
export function hfDirOptions(entries: HfEntry[], dirPath: string): string[] {
  const base: string = dirPath.replace(/^\/+|\/+$/g, '');
  const out: string[] = [base];
  for (const e of entries) {
    if (e.isDir && out.indexOf(e.rel) < 0) {
      out.push(e.rel);
    }
  }
  return out;
}

// 网格列数（插件 minmax(180px,1fr) 的等价：按可用宽定列）
export function hfGridColumns(w: number): number {
  if (w >= 840) {
    return 4;
  }
  if (w >= 600) {
    return 3;
  }
  return 2;
}

// 在线编辑可用性：文本后缀 + 大小 ≤1 MiB（插件 files/textEdit.ts:isEditableText）
export const HF_TEXT_EDIT_MAX_BYTES: number = 1024 * 1024;

export function hfCanEditText(name: string, size: number): boolean {
  if (size > HF_TEXT_EDIT_MAX_BYTES) {
    return false;
  }
  const ext: string = hfExtOf(name);
  return ext.length > 0 && ['md', 'markdown', 'txt', 'json', 'yaml', 'yml', 'csv', 'log', 'tsv',
    'xml', 'sql', 'ini', 'conf', 'toml'].indexOf(ext) >= 0;
}
