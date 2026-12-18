/*
 * 设置页 · 存储管理统计文案。
 *
 * 只做「数值 → 文案」：字节数三档（B/KB/MB）与存储管理弹窗统计行（总占用 / DB / 会话 /
 * 工作流 / 媒体）。null 降级（stats=null → 各字段显 0；bundleStats=null → 不显总值行）
 * 由调用方（SettingsStorageSection）保持原判据，本模块只接收已降级后的数值。
 */
import { t, tf } from '../I18n';

// 字节数 → B/KB/MB 三档（存储管理统计展示用；≤0 显 0 B）
export function fmtBytes(n: number): string {
  if (n <= 0) {
    return '0 B';
  }
  if (n < 1024) {
    return `${n} B`;
  }
  if (n < 1048576) {
    return `${(n / 1024).toFixed(1)} KB`;
  }
  return `${(n / 1048576).toFixed(1)} MB`;
}

// 应用总占用（规范【应当】：getCurrentBundleStats；总 = appSize + dataSize，
// dataSize 已含 cacheSize 不得再叠）；调用方在 bundleStats=null（API 失败）时不渲染该行。
export function statTotalTextOf(totalBytes: number): string {
  return tf($r('app.string.at_storage_stat_total'), fmtBytes(totalBytes));
}

export function statDbTextOf(dbBytes: number): string {
  return tf($r('app.string.at_storage_stat_db'), fmtBytes(dbBytes));
}

export function statRoomsTextOf(roomCount: number, messageCount: number): string {
  return tf($r('app.string.at_storage_stat_rooms'), roomCount, messageCount);
}

export function statWfTextOf(projectCount: number, eventCount: number): string {
  return tf($r('app.string.at_storage_stat_wf'), projectCount, eventCount);
}

export function statMediaTextOf(mediaBytes: number, mediaFileCount: number): string {
  return tf($r('app.string.at_storage_stat_media'), fmtBytes(mediaBytes), mediaFileCount);
}
