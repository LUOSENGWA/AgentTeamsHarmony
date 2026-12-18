/*
 * 个人文件页 · 离线镜像绑定。
 *
 * 口径（账号隔离约束，与拆分前逐字节等价）：
 *   - 属主 = getHumanName()（页面在调用前已切到新 humanName）；作用域 = getStorageAcct()（serverKey:mxid）；
 *   - 同属主且同作用域（作用域为空视为兼容旧态）→ 复用活实例；否则 FileSyncState.load(humanName, scope)；
 *   - 随后 fsStateSet（注册单例）+ applyMirrorRoot(fs.useUserDir) + fsToggleEnabled(ctx, fs.enabled)。
 *
 * 页面壳保留「何时重绑」的判断（首次 init / CONN_STORE_EVENT reload 发现 humanName 变化 → 清旧列表后
 * 调本函数）与全部 @State 清理；本模块只做绑定动作，不碰页面态。属主校验在数据层
 * （AtHumanFiles* 全部按 humanName 定址）；本函数只负责镜像归属与作用域重绑。
 */
import { common } from '@kit.AbilityKit';
import { FileSyncState } from '../local/FileSyncState';
import { fsStateOf, fsStateSet } from '../local/FileSyncEngine';
import { fsToggleEnabled } from '../local/FileSyncParts';
import { applyMirrorRoot } from '../local/UserDir';
import { getStorageAcct } from '../AtLive';

export async function hfBindMirrorFor(ctx: common.UIAbilityContext,
  humanName: string): Promise<FileSyncState> {
  const live: FileSyncState | null = fsStateOf();
  const scope: string = getStorageAcct();
  const fs: FileSyncState = live !== null && live.user === humanName &&
    (scope.length === 0 || live.scope === scope)
    ? live : await FileSyncState.load(humanName, scope);
  fsStateSet(fs);
  applyMirrorRoot(fs.useUserDir);
  fsToggleEnabled(ctx, fs.enabled);
  return fs;
}
