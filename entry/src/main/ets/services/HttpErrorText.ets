/*
 * HTTP 非 2xx 响应体 detail 提取（共享 helper）。
 *
 * 复用清理：teamMutate.detailOf 与 WorkerRc.detailOfResp
 * 逐语句等价（result 只接受 string → objOf(JSON.parse) → 取 `detail` 非空字符串；
 * 非字符串/非 JSON/无 detail 一律 ''），收口到此，调用方不再各自持副本。
 *
 * 同族但**未合并**（语义不同，保留在各自文件并注释差异）：
 * - AtConfig.detailOf：额外兼容 FastAPI 校验错误 `{"detail":{"message":"…"}}`；
 * - AtSkills.detailOf：`detail` 之外还回退顶层 `message` / `error` 键；
 * - AtTeamFiles.detailOf：无 detail 时回退 `HTTP {responseCode}`（调用方 `throw new Error(...)`
 *   依赖非空文案）；
 * - AtUpgrade.detailOf：入参是原始响应文本 string（非 HttpResponse）。
 */
import { http } from '@kit.NetworkKit';
import { objOf, strOf } from './JsonUtil';

/** 非 2xx 响应体 `detail` 文本（FastAPI `{"detail":"…"}`）；非字符串/非 JSON/无 detail → ''。 */
export function httpDetailOf(resp: http.HttpResponse): string {
  const result: Object = resp.result;
  if (typeof result !== 'string') {
    return '';
  }
  try {
    const rec: Record<string, Object> | null = objOf(JSON.parse(result) as Object);
    if (rec !== null) {
      const d: string = strOf(rec, 'detail', '');
      if (d.length > 0) {
        return d;
      }
    }
  } catch (e) {
    // 非 JSON 错误体：无 detail 可取
  }
  return '';
}
