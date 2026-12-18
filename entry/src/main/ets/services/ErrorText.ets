/*
 * 错误文案归一（共享 helper）。
 *
 * 复用清理：services/ 下 14 处「错误 → 可读文案」同文实现
 * （12 份 errMsg 私有副本、cfgTypes 导出版、ConnectionService.describeAtError 内联一行）
 * 收口到此，行为逐字节等价：优先 e.message，空则 String(e)。
 * 低层模块（db/cache/prefs）只依赖本文件，不引入网络/JSON 依赖。
 */

/** 错误 → 可读文案：优先 `Error.message`，空串/缺失回退 `String(e)`。 */
export function errMsg(e: Error): string {
  return e.message ? e.message : String(e);
}
