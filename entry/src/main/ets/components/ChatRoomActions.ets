/*
 * 房间聊天无状态动作层：媒体/文件出口（下载 / 图片预览 / 文件查看 / 保存下载 / 外链打开）的
 * 纯函数实现——显式接收连接与 UIContext，不持有组件状态，便于测试与复用。
 *
 * 状态编排（发送 / 回复 / 编辑 / 消息菜单 / 房间管理）留在 ChatRoomPane：
 * 它们与 @State（draft / editing / replyTo / 发送态）深度耦合，按官方口径
 * struct 组件实例不可作普通类字段（faqs-arkui-284），故以「纯函数 + 回调」而非
 * 「back-reference 类」解耦。
 */

import { common, Want } from '@kit.AbilityKit';
import { t } from '../services/I18n';
import { AtConnection } from '../services/ConnectionStore';
import {
  RoomMessage,
  FileTarget,
  fetchBinary,
  fetchDirectUrl,
  resolveFileTarget
} from '../services/AtChat';
import {
  defaultNameOf,
  safeNameOf,
  saveBytesToCache,
  canSystemPreview,
  saveCachedFileWithPicker,
  openCachedFilePreview,
  storageFailText
} from '../services/MediaActions';

type ToastFn = (msg: string) => void;

// 下载出口：代理优先、直连兜底
export async function downloadToBytes(conn: AtConnection | null, m: RoomMessage): Promise<Uint8Array> {
  if (conn === null) {
    throw new Error('no connection');
  }
  const target: FileTarget = resolveFileTarget(m.url);
  try {
    return await fetchBinary(conn, target.proxyPath);
  } catch (e) {
    return await fetchDirectUrl(target.directUrl, 60000);
  }
}

// 图片：下载 → 沙箱 → 系统图片预览
export async function previewRoomImage(ctx: common.UIAbilityContext, conn: AtConnection | null,
  m: RoomMessage, toast: ToastFn): Promise<void> {
  try {
    const bytes: Uint8Array = await downloadToBytes(conn, m);
    const name: string = safeNameOf(m.filename.length > 0 ? m.filename : defaultNameOf('image'), 'image');
    const path: string = saveBytesToCache(ctx, bytes, name);
    await openCachedFilePreview(ctx, path, name);
  } catch (e) {
    toast(storageFailText(e as Error, t($r('app.string.at_chat_action_failed'))));
  }
}

// 灯箱条目（全屏浏览）：保存/展示用名 + 本地缓存路径 + 错误文案（'' = 正常）
export class LightboxImage {
  name: string = '';
  path: string = '';
  error: string = '';
}

// 灯箱下载并发上限（图片多为小量，3 路足够且不挤占消息域信号量）
const LIGHTBOX_CONCURRENCY: number = 3;

// 灯箱取数：一组图片消息并下载落到本地缓存（与 downloadToBytes 同一下载出口），
// 返回与 msgs 1:1 的条目（顺序一致）：
//   - 同一 url 只下载一次（多消息引用同一资源共享）；
//   - 单张失败不阻塞其他张（error 带展示文案，调用方决定退路）；
//   - 缩略图管线不受影响（本函数只在点开灯箱时按需调用）。
export async function prepareLightboxImages(ctx: common.UIAbilityContext, conn: AtConnection | null,
  msgs: RoomMessage[]): Promise<LightboxImage[]> {
  const out: LightboxImage[] = [];
  const urlJobs: Map<string, Promise<string>> = new Map<string, Promise<string>>();
  const pending: Promise<void>[] = [];
  for (const m of msgs) {
    const e: LightboxImage = new LightboxImage();
    e.name = safeNameOf(m.filename.length > 0 ? m.filename : defaultNameOf('image'), 'image');
    out.push(e);
    const job: Promise<void> = (async (): Promise<void> => {
      try {
        let p: Promise<string> | undefined = urlJobs.get(m.url);
        if (p === undefined) {
          p = (async (): Promise<string> => {
            const bytes: Uint8Array = await downloadToBytes(conn, m);
            return saveBytesToCache(ctx, bytes, e.name);
          })();
          urlJobs.set(m.url, p);
        }
        e.path = await p;
      } catch (err) {
        e.error = storageFailText(err as Error, t($r('app.string.at_lightbox_load_fail')));
      }
    })();
    pending.push(job);
    if (pending.length >= LIGHTBOX_CONCURRENCY) {
      await Promise.all(pending);
      pending.length = 0;
    }
  }
  if (pending.length > 0) {
    await Promise.all(pending);
  }
  return out;
}

// 文件：下载 → 沙箱 → 系统文档预览（不支持的类型提示无预览）
export async function viewRoomFile(ctx: common.UIAbilityContext, conn: AtConnection | null,
  m: RoomMessage, toast: ToastFn): Promise<void> {
  try {
    const bytes: Uint8Array = await downloadToBytes(conn, m);
    const name: string = safeNameOf(m.filename.length > 0 ? m.filename : defaultNameOf('file'), 'file');
    const path: string = saveBytesToCache(ctx, bytes, name);
    if (canSystemPreview(name)) {
      await openCachedFilePreview(ctx, path, name);
    } else {
      toast(t($r('app.string.at_chat_no_preview')));
    }
  } catch (e) {
    toast(storageFailText(e as Error, t($r('app.string.at_chat_action_failed'))));
  }
}

// 文件：下载 → 沙箱 → 系统「保存到」picker
export async function downloadRoomFile(ctx: common.UIAbilityContext, conn: AtConnection | null,
  m: RoomMessage, toast: ToastFn): Promise<void> {
  try {
    const bytes: Uint8Array = await downloadToBytes(conn, m);
    const name: string = safeNameOf(m.filename.length > 0 ? m.filename : defaultNameOf('file'), 'file');
    const path: string = saveBytesToCache(ctx, bytes, name);
    await saveCachedFileWithPicker(ctx, path, name);
  } catch (e) {
    toast(storageFailText(e as Error, t($r('app.string.at_chat_action_failed'))));
  }
}

// 外链：隐式 Want 交系统浏览器；失败回退回调（复制等）
export async function openExternalLink(ctx: common.UIAbilityContext, url: string,
  onFail: (url: string) => void): Promise<void> {
  if (url.length === 0) {
    return;
  }
  const want: Want = { action: 'ohos.want.action.viewData', uri: url };
  try {
    await ctx.startAbility(want);
  } catch (e) {
    onFail(url);
  }
}
