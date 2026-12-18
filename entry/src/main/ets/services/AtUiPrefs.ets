/**
 * UI 偏好持久化（房间收藏 / 置顶 / 房间排序）：
 *
 * 契约对齐 Web TeamOverview 的 localStorage 同位设置——Element 无房间级
 * 收藏协议（其 pin = 消息固定且需房间写权限），收藏与排序均为客户端
 * 本地偏好，跨设备不共享：
 *   - favorites（JSON string[]）：房间收藏分区，主列表剔除收藏不重复；
 *   - pinned（JSON string[]）：房间置顶分区（行长按「置顶」，优先级高于收藏，主列表剔除不重复）；
 *   - room-sort（'recent' | 'name'）：主列表与各置顶分区共用排序。
 *
 * 账号隔离：这三项写入「账号@controller」作用域键
 * （favorites:{scope} / pinned:{scope} / room-sort:{scope}）。房间 id 跨部署/跨账号
 * 不保证有意义（同 ID 可能属于另一账号可见房），旧版全局键不再读取（首次读取/写入
 * 时顺手清掉遗留全局键），避免上一账号的收藏房间/计数串到新账号。
 *
 * 写频低（星键点击 / 排序切换），直接 flush 落盘，不防抖
 *（防抖是草稿逐键输入的口径，见 AtDraftPersist）。
 */
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Context } from '@kit.AbilityKit';
import { loadConnectionSafe, uiPrefScopeOf } from './ConnectionStore';
import { errMsg } from './ErrorText';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atUiPrefs';
const STORE_NAME: string = 'agentteams.ui-prefs';
// 旧版全局键（无账号维度；只清不读，防止上一账号收藏/置顶串到新账号）
const KEY_FAVORITES_LEGACY: string = 'favorites';
const KEY_PINNED_LEGACY: string = 'pinned';
const KEY_ROOM_SORT_LEGACY: string = 'room-sort';
const KEY_FAVORITES: string = 'favorites';
const KEY_PINNED: string = 'pinned';
const KEY_ROOM_SORT: string = 'room-sort';

// 当前账号 + 连接作用域（未连接/未登录 → anon；不读旧全局键）
async function scopeOf(context: Context): Promise<string> {
  const c = await loadConnectionSafe(context);
  return uiPrefScopeOf(c);
}

function scopedKey(base: string, scope: string): string {
  return `${base}:${scope}`;
}

// 清旧版全局键（一次性 best-effort；删失败不影响读写）
async function dropLegacy(store: preferences.Preferences): Promise<void> {
  try {
    await store.delete(KEY_FAVORITES_LEGACY);
    await store.delete(KEY_PINNED_LEGACY);
    await store.delete(KEY_ROOM_SORT_LEGACY);
    await store.flush();
  } catch (e) {
    // 清理失败静默：不阻塞本次读取
  }
}

// 收藏列表（未存 / 损坏 → 空数组，不抛）
export async function loadFavorites(context: Context): Promise<string[]> {
  try {
    const scope: string = await scopeOf(context);
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    await dropLegacy(store);
    const raw: preferences.ValueType = await store.get(scopedKey(KEY_FAVORITES, scope), '');
    const s: string = typeof raw === 'string' ? raw : '';
    if (s.length === 0) {
      return [];
    }
    const parsed: Object = JSON.parse(s);
    const out: string[] = [];
    if (Array.isArray(parsed)) {
      for (const item of parsed as Object[]) {
        if (typeof item === 'string') {
          out.push(item);
        }
      }
    }
    return out;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'loadFavorites FAIL: %{public}s', errMsg(e as Error));
    return [];
  }
}

export async function saveFavorites(context: Context, list: string[]): Promise<void> {
  try {
    const scope: string = await scopeOf(context);
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    await dropLegacy(store);
    await store.put(scopedKey(KEY_FAVORITES, scope), JSON.stringify(list));
    await store.flush();
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'saveFavorites FAIL: %{public}s', errMsg(e as Error));
  }
}

// 置顶列表（未存 / 损坏 → 空数组，不抛）
export async function loadPinned(context: Context): Promise<string[]> {
  try {
    const scope: string = await scopeOf(context);
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    await dropLegacy(store);
    const raw: preferences.ValueType = await store.get(scopedKey(KEY_PINNED, scope), '');
    const s: string = typeof raw === 'string' ? raw : '';
    if (s.length === 0) {
      return [];
    }
    const parsed: Object = JSON.parse(s);
    const out: string[] = [];
    if (Array.isArray(parsed)) {
      for (const item of parsed as Object[]) {
        if (typeof item === 'string') {
          out.push(item);
        }
      }
    }
    return out;
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'loadPinned FAIL: %{public}s', errMsg(e as Error));
    return [];
  }
}

export async function savePinned(context: Context, list: string[]): Promise<void> {
  try {
    const scope: string = await scopeOf(context);
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    await dropLegacy(store);
    await store.put(scopedKey(KEY_PINNED, scope), JSON.stringify(list));
    await store.flush();
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'savePinned FAIL: %{public}s', errMsg(e as Error));
  }
}

// 排序偏好（true=时间新到旧；未存 / 读失败 → true）
export async function loadRoomSort(context: Context): Promise<boolean> {
  try {
    const scope: string = await scopeOf(context);
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    await dropLegacy(store);
    const raw: preferences.ValueType = await store.get(scopedKey(KEY_ROOM_SORT, scope), 'recent');
    const s: string = typeof raw === 'string' ? raw : 'recent';
    return s !== 'name';
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'loadRoomSort FAIL: %{public}s', errMsg(e as Error));
    return true;
  }
}

export async function saveRoomSort(context: Context, byTime: boolean): Promise<void> {
  try {
    const scope: string = await scopeOf(context);
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    await dropLegacy(store);
    await store.put(scopedKey(KEY_ROOM_SORT, scope), byTime ? 'recent' : 'name');
    await store.flush();
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'saveRoomSort FAIL: %{public}s', errMsg(e as Error));
  }
}
