/*
 * 聊天 / 文件媒体「缓存落盘 + 系统保存 + 系统预览」—— 对齐 PR #7378 features/chat/mediaActions.ts 落盘口径。
 *
 * 取址与命名同 7378：文件名取 part.name 或 URL 末段，非法字符替换、截断 100；
 * 落盘到应用缓存目录（cacheDir）后再消费。
 *
 * 权限口径：本工程只声明 ohos.permission.INTERNET ——
 *   「保存到…」走官方 picker.DocumentViewPicker 保存对话框（免权限声明）；
 *   非文本文件走 Preview Kit 系统预览（不预览自建渲染器，Office 由系统能力提供）；
 *   文本类文件由调用方页内只读展示。
 */

import { common } from '@kit.AbilityKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { filePreview } from '@kit.PreviewKit';
import { fileUri } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import statfs from '@ohos.file.statvfs';
import { t } from './I18n';

// 与 7378 defaultName 同口径
export function defaultNameOf(type: string): string {
  if (type === 'image') {
    return 'qwenpaw-image.png';
  }
  if (type === 'video') {
    return 'qwenpaw-video.mp4';
  }
  if (type === 'audio') {
    return 'qwenpaw-audio.m4a';
  }
  return 'qwenpaw-file';
}

// 与 7378 safeName 同口径：仅保留字母数字/下划线/点/中横/汉字，取末 100 字符
export function safeNameOf(value: string, type: string): string {
  const cleaned: string = value.replace(/[^\w.\-一-鿿]/g, '-').slice(-100);
  return cleaned.length > 0 ? cleaned : defaultNameOf(type);
}

function cacheDirOf(ctx: common.Context): string {
  return `${ctx.cacheDir}/${Date.now()}-`;
}

// ⑩ 存储管理 规范【应当】：大文件写入前查剩余空间（官方 use-case「文件下载前检查存储空间」，
// @ohos.file.statvfs 官方推荐 API）。阈值 = 待写大小 × 1.5，为页缓存与其他进程留余量。
const SPACE_HEADROOM_X: number = 1.5;

// 存储不足错误（专属文案，调用方用 storageFailText 展示；与其他失败区分开）
export class AtStorageError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'AtStorageError';
  }
}

/** 目录剩余字节数；statvfs 查询失败返回 -1（降级跳过预检，由写失败的 catch 兜底，不阻塞主流程）。 */
function freeBytesOf(dir: string): number {
  try {
    return statfs.getFreeSizeSync(dir);
  } catch (e) {
    return -1;
  }
}

// ⑩ 存储管理 规范【应当】：处理存储空间不足导致的写入失败（catch 后降级提示，不崩溃）—— 错误族：
// 13900025「No space left on device」/ 13900041「Quota exceeded」（本 SDK file 模块文档化错误码）；
// 14000095 为旧 API 版本的 ENOSPC 编号（任务书口径），保留兼容；另兜底 message 文本匹配。
function isNoSpaceError(e: Error): boolean {
  const code: number = (e as BusinessError).code !== undefined ? (e as BusinessError).code : -1;
  if (code === 13900025 || code === 13900041 || code === 14000095) {
    return true;
  }
  const msg: string = (e as BusinessError).message !== undefined ? (e as BusinessError).message : String(e);
  return /no space left|enospc|out of space/i.test(msg);
}

/** saveBytesToCache 失败的展示文案：存储不足 → 专属文案；其他失败 → 调用方原有 fallback。 */
export function storageFailText(e: Error, fallback: string): string {
  if (e instanceof AtStorageError) {
    return e.message;
  }
  return fallback;
}

/**
 * 把内存里的字节落到缓存目录（内联 base64 媒体要交给系统预览时必须先有文件）：
 * 命名规则与下载落盘一致，返回缓存路径；写失败抛错（存储不足抛 AtStorageError）。
 */
export function saveBytesToCache(ctx: common.Context, bytes: Uint8Array, name: string): string {
  // ⑩ 规范【应当】写前预检：剩余空间 < 待写大小 × 1.5 → 抛存储不足（调用方 catch 降级提示，不崩）
  const free: number = freeBytesOf(ctx.cacheDir);
  if (free >= 0 && free < bytes.byteLength * SPACE_HEADROOM_X) {
    throw new AtStorageError(t($r('app.string.storage_space_full')));
  }
  const buf: ArrayBuffer =
    bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength) as ArrayBuffer;
  const path: string = cacheDirOf(ctx) + safeNameOf(name, 'file');
  try {
    const f = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
    fileIo.writeSync(f.fd, buf);
    fileIo.closeSync(f);
  } catch (e) {
    const err: Error = e as Error;
    if (isNoSpaceError(err)) {
      throw new AtStorageError(t($r('app.string.storage_space_full')));
    }
    throw err;
  }
  // 规范【应当】：缓存目录容量上限、超限按淘汰策略清理 —— 落盘成功后 fire-and-forget
  // 触发（文件数 > 阈值才实扫，不阻塞写路径；失败静默）
  return path;
}

// 扩展名 → mimeType（对齐 Preview Kit《filePreview（文件预览）》支持类型表：
// 文本/代码、图片、音视频、Office、pdf 等；未列出的后缀传空串，系统按 uri 后缀自行判断格式）
const PREVIEW_MIME: Record<string, string> = {
  // 文本 / 代码 / 网页：官方支持表里逐项补齐（缺一项该后缀就走不了系统预览）
  'txt': 'text/plain',
  'cpp': 'text/x-c++src',
  'c': 'text/x-csrc',
  'h': 'text/x-chdr',
  'java': 'text/x-java',
  'xhtml': 'application/xhtml+xml',
  'xml': 'text/xml',
  'html': 'text/html',
  'htm': 'text/html',
  'pdf': 'application/pdf',
  'doc': 'application/msword',
  'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xls': 'application/vnd.ms-excel',
  'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'ppt': 'application/vnd.ms-powerpoint',
  'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  'csv': 'text/csv',
  'md': 'text/markdown',
  'markdown': 'text/markdown',
  'log': 'text/plain',
  'rtf': 'application/rtf',
  'json': 'application/json',
  'tsv': 'text/tab-separated-values',
  'yaml': 'application/yaml',
  'yml': 'application/yaml',
  'sql': 'application/sql',
  'hpp': 'text/x-c++hdr',
  'css': 'text/css',
  'scss': 'text/x-scss',
  'toml': 'application/toml',
  'ini': 'text/plain',
  'conf': 'text/plain',
  'ofd': 'general.ofd',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'bmp': 'image/bmp',
  'svg': 'image/svg+xml',
  'mp4': 'video/mp4',
  'mkv': 'video/x-matroska',
  'm4a': 'audio/mp4a-latm',
  'aac': 'audio/aac',
  'mp3': 'audio/mpeg',
  'ogg': 'audio/ogg',
  'wav': 'audio/x-wav'
};

/** 文件名 → 预览用 mimeType（未命中返回空串，交由系统按后缀判断）。 */
function previewMimeOf(name: string): string {
  const dot: number = name.lastIndexOf('.');
  if (dot < 0) {
    return '';
  }
  const mime: string = PREVIEW_MIME[name.slice(dot + 1).toLowerCase()];
  return typeof mime === 'string' ? mime : '';
}

/** 该文件是否落在 Preview Kit 的支持面内（命中才走系统预览；未命中的文本类由调用方给页内预览）。 */
export function canSystemPreview(name: string): boolean {
  return previewMimeOf(name).length > 0;
}

/**
 * 「保存到…」：系统保存对话框选位置后按字节复制缓存文件（官方 picker 免权限声明）。
 * 入参是缓存路径 —— 预览/分享/保存共用同一次下载，调用方自己决定下载时机。
 * 返回 false = 用户取消。
 */
export async function saveCachedFileWithPicker(ctx: common.UIAbilityContext, path: string,
  name: string): Promise<boolean> {
  const saveOptions: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
  saveOptions.newFileNames = [name.length > 0 ? name : 'qwenpaw-file'];
  const view: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
  const uris: string[] = await view.save(saveOptions);
  if (uris.length === 0) {
    return false;
  }
  fileIo.copyFileSync(path, uris[0]);
  return true;
}

/**
 * 用系统预览服务（Preview Kit）打开已落到缓存的文件：不预览自建渲染器，Office 由 WPS 提供能力，
 * 文本/图片/音视频都由系统预览界面渲染；失败时抛错，由调用方决定退路（另存）。
 */
export async function openCachedFilePreview(ctx: common.UIAbilityContext, path: string, name: string): Promise<void> {
  await filePreview.openPreview(ctx, {
    title: name,
    uri: fileUri.getUriFromPath(path),
    mimeType: previewMimeOf(name)
  });
}
