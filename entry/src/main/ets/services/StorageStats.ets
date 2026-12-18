/*
 * 存储管理 —— 鸿蒙《存储空间使用与文件生命周期管理》规范落点。
 *
 * 保留的合规项：
 *  - 【应当】总占用取 storageStatistics.getCurrentBundleStats()
 *    （总 = appSize + dataSize；dataSize 已含 cacheSize，不得再叠）→ fetchBundleStats / bundleTotalBytesOf
 *  - 【推荐】账号切换 / 登出清理非当前账号的可清理缓存 → clearMediaCache
 *    （媒体缓存按时间戳命名、无账号归属，无法按账号筛选，故整体清空；可再生，代价仅为重新下载）
 *
 * 暂不启用的合规项（明确决策，非遗漏）：
 *  - 缓存容量上限（128MB）/ 保留期限（7 天）/ 启动清扫三件套已移除。
 *    原因：本阶段优先保证「近期看过的媒体本地常驻」以节省带宽，自动淘汰会删除仍在使用的
 *    媒体并触发重复下载；缓存目录仍由系统按 cacheDir 配额回收作为最终兜底。
 *    启用时机：出现缓存无限增长的实际反馈，或需要按规范补齐容量管控时。
 *  - DB VACUUM：relationalStore 无 vacuum API（facade 层发出 PRAGMA 报 14800019，
 *    见 AtDb.ets 头注释），技术上不可行。
 *
 * 目录语义（规范）：媒体缓存放 cacheDir = 可清理缓存；
 * 用户主动保存内容禁放 cacheDir（保存走 picker 落用户可见目录，见 MediaActions）。
 */

import { common } from '@kit.AbilityKit';
import { fileIo, storageStatistics } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { errMsg } from './ErrorText';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'storageStats';

/**
 * 应用总占用（规范公式）：总 = appSize + dataSize。
 * dataSize（SDK 定义「应用其他文件」）已含 cacheSize，不得再叠 —— 规范明示。
 */
export function bundleTotalBytesOf(bs: storageStatistics.BundleStats): number {
  return bs.appSize + bs.dataSize;
}

/**
 * 应用占用统计（规范【应当】：总占用取 getCurrentBundleStats()，不自扫目录冒充）。
 * SDK：@ohos.file.storageStatistics.getCurrentBundleStats(): Promise<BundleStats>
 * （无参，@since 9，syscap SystemCapability.FileManagement.StorageService.SpatialStatistics）。
 * 失败（syscap 缺失 / IPC 13600001 等）→ null，调用方诚实降级（显自扫明细不显总值、不崩）。
 */
export async function fetchBundleStats(): Promise<storageStatistics.BundleStats | null> {
  try {
    return await storageStatistics.getCurrentBundleStats();
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'getCurrentBundleStats FAIL（降级：不显总值）: %{public}s',
      errMsg(e as Error));
    return null;
  }
}

/**
 * 清理媒体缓存目录（cacheDir 单层文件）。
 *
 * 只由用户主动操作触发：设置页「清除全部缓存」，以及登出 / 切换账号
 * （规范【推荐】账号切换时清理非当前账号的可清理缓存）。
 * 单层 listFile + stat，不递归、不扫全树；单文件失败跳过，不中断整体清理。
 */
export async function clearMediaCache(ctx: common.Context): Promise<void> {
  const dir: string = ctx.cacheDir;
  let names: string[] = [];
  try {
    names = await fileIo.listFile(dir);
  } catch (e) {
    return; // 目录不存在/不可读 → 无缓存可清
  }
  for (const n of names) {
    const full: string = `${dir}/${n}`;
    try {
      const st = await fileIo.stat(full);
      if (st.isFile()) {
        await fileIo.unlink(full);
      }
    } catch (e) {
      // 单文件失败跳过，不中断整体清理
    }
  }
}
