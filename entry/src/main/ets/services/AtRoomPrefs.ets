/**
 * 房间级偏好持久化：按房间存储的开关项 + 聊天布局全局项（preferences，独立于草稿 store）。
 *
 * 当前键：
 *   room-tools:${roomId} = 隐藏工具消息（面板本地态此前仅进程内存，
 *   切房/重启即丢；房间详情页「隐藏工具消息」行需要跨页、跨重启一致）；
 *   chat_layout_mode = 聊天布局三态（auto=长宽比自动判定 / on=强制并排 /
 *   off=强制单栏；用户手动覆盖自动判定，Web 插件「强制并排聊天布局」同语义扩展）。
 * 读失败降级为默认值，写失败仅告警不抛。
 *
 * 账号隔离：room-tools 键升级为 `room-tools:{scope}:{roomId}`（scope =
 * storageAcctOf(conn)，serverKey:mxid）——同房 id 在不同 server/账号下不互通；
 * 旧版无 scope 键（`room-tools:{roomId}`）只删不读。chat_layout_mode 是设备级
 * 显示偏好（不含账号/房间数据），保留原键。
 */
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Context } from '@kit.AbilityKit';
import { errMsg } from './ErrorText';
import { getStorageAcct } from './AtLive';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atRoomPrefs';
const STORE_NAME: string = 'agentteams.room-prefs';
const KEY_TOOLS_PREFIX: string = 'room-tools:';
const KEY_CHAT_LAYOUT_MODE: string = 'chat_layout_mode';

// 聊天布局三态取值（chat_layout_mode；读到的非法值一律归一为 auto）
export const CHAT_LAYOUT_AUTO: string = 'auto';
export const CHAT_LAYOUT_ON: string = 'on';
export const CHAT_LAYOUT_OFF: string = 'off';

// 读房间的「隐藏工具消息」开关（未存 / 读失败 → false 显示）
export async function getRoomHideTools(context: Context, roomId: string): Promise<boolean> {
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    const scope: string = getStorageAcct();
    const raw: preferences.ValueType = await store.get(scopedToolsKey(scope, roomId), false);
    // 旧版无账号/部署作用域键：只删不读（防上一账号/上一部署的开关串过来）
    try {
      await store.delete(KEY_TOOLS_PREFIX + roomId);
      await store.flush();
    } catch (e) {
      // 清理失败不影响本次读取
    }
    return raw === true;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'get tools FAIL room=%{public}s: %{public}s', roomId, errMsg(e as Error));
    return false;
  }
}

// 写房间的「隐藏工具消息」开关
export async function setRoomHideTools(context: Context, roomId: string, hide: boolean): Promise<void> {
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    const scope: string = getStorageAcct();
    await store.put(scopedToolsKey(scope, roomId), hide);
    // 清旧版无作用域键（若残留）
    await store.delete(KEY_TOOLS_PREFIX + roomId);
    await store.flush();
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'set tools FAIL room=%{public}s: %{public}s', roomId, errMsg(e as Error));
  }
}

// 房间级开关键：room-tools:{scope}:{roomId}（scope 空 → anon；与旧版无 scope 键区分）
function scopedToolsKey(scope: string, roomId: string): string {
  return `${KEY_TOOLS_PREFIX}${scope.length > 0 ? scope : 'anon'}:${roomId}`;
}

// 读全局「聊天布局」三态（未存 / 读失败 / 非法值 → auto 自动判定）
export async function getChatLayoutMode(context: Context): Promise<string> {
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    const raw: preferences.ValueType = await store.get(KEY_CHAT_LAYOUT_MODE, CHAT_LAYOUT_AUTO);
    const v: string = typeof raw === 'string' ? raw as string : CHAT_LAYOUT_AUTO;
    return (v === CHAT_LAYOUT_ON || v === CHAT_LAYOUT_OFF) ? v : CHAT_LAYOUT_AUTO;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'get chat layout FAIL: %{public}s', errMsg(e as Error));
    return CHAT_LAYOUT_AUTO;
  }
}

// 写全局「聊天布局」三态（仅接受 auto/on/off；其他值不写）
export async function setChatLayoutMode(context: Context, mode: string): Promise<void> {
  if (mode !== CHAT_LAYOUT_AUTO && mode !== CHAT_LAYOUT_ON && mode !== CHAT_LAYOUT_OFF) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'set chat layout skip bad mode=%{public}s', mode);
    return;
  }
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    await store.put(KEY_CHAT_LAYOUT_MODE, mode);
    await store.flush();
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'set chat layout FAIL: %{public}s', errMsg(e as Error));
  }
}
