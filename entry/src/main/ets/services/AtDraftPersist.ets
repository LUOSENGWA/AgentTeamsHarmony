/**
 * 房间输入草稿持久化（parity #60）：进程重启后恢复未发送草稿。
 *
 * 契约对齐 Web RoomChat 的 localStorage `room-draft:${room_id}`：
 *   - 输入变化即写、空值删键、进房恢复（内存优先，本模块兜底跨重启）；
 *   - 发送/编辑成功清，失败保留（成功时机由调用方控制）。
 *
 * 账号隔离：键 = `room-draft:{acct}:{roomId}`，acct = 存储作用域
 * `storageAcctOf(conn)`（serverKey:mxid；未知回 anon）。同 mxid 异 server 也是不同域：
 * 草稿正文属于输入者隐私，不得跨账号/跨部署展示。旧版无账号键 / 裸 mxid 键不再读取，
 * 读取时顺手删除（启动迁移另按前缀批量清旧键）。
 * 静态加密：写入值 = SecretBox（HUKS AES-256-GCM，`sb1:<hex>`）密文，明文绝不落
 * prefs；旧明文值读取时丢弃并删键；加密失败丢弃本次落盘（不回退明文）；解密失败删键。
 * 防抖落盘在调用时锁定 acct（切换账号窗口内，旧账号草稿仍写回旧账号键，不会串写）。
 *
 * 防抖口径：浏览器 localStorage 同步低成本、Web 侧逐键写入；
 * preferences.flush() 是磁盘 I/O，逐键落盘对聊天页是性能风险，
 * 故 400ms 静默窗口合并为一次落盘；切房间时先把上一房末值刷出，防丢。
 */
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Context } from '@kit.AbilityKit';
import { errMsg } from './ErrorText';
import { isSealed, open, seal } from './security/SecretBox';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'atDraft';
const STORE_NAME: string = 'agentteams.drafts';
const KEY_PREFIX: string = 'room-draft:';
const FLUSH_MS: number = 400;

let pendingTimer: number = -1;
let pendingAcct: string = '';
let pendingRoom: string = '';
let pendingText: string = '';

function normAcct(acct: string): string {
  const s: string = acct.trim();
  return s.length > 0 ? s : 'anon';
}

function keyOf(acct: string, roomId: string): string {
  return `${KEY_PREFIX}${normAcct(acct)}:${roomId}`;
}

// 旧版无账号键（只删不读）
function legacyKeyOf(roomId: string): string {
  return KEY_PREFIX + roomId;
}

function cancelPending(): void {
  if (pendingTimer >= 0) {
    clearTimeout(pendingTimer);
    pendingTimer = -1;
  }
  pendingAcct = '';
  pendingRoom = '';
  pendingText = '';
}

async function flushNow(context: Context, acct: string, roomId: string, text: string): Promise<void> {
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    if (text.length === 0) {
      await store.delete(keyOf(acct, roomId));
    } else {
      // 先加密再落盘；加密失败 → 丢弃本次落盘（绝不回退写明文）
      let sealed: string = '';
      try {
        sealed = await seal(text);
      } catch (e) {
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'seal FAIL → drop persist room=%{public}s: %{public}s',
          roomId, errMsg(e as Error));
        return;
      }
      await store.put(keyOf(acct, roomId), sealed);
    }
    await store.flush();
    hilog.info(LOG_DOMAIN, LOG_TAG, 'flush ok room=%{public}s len=%{public}d', roomId, text.length);
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'flush FAIL room=%{public}s: %{public}s', roomId, errMsg(e as Error));
  }
}

// 取消在途防抖并删键（空值写入走这里）
async function clearDraft(context: Context, acct: string, roomId: string): Promise<void> {
  if (pendingTimer >= 0 && pendingRoom === roomId && pendingAcct === normAcct(acct)) {
    cancelPending();
  }
  await flushNow(context, acct, roomId, '');
}

// 输入变化写入（防抖落盘）：同房复用计时器只留最新值；切房先刷出上一房。
export function saveDraft(context: Context, acct: string, roomId: string, text: string): void {
  if (text.length === 0) {
    void clearDraft(context, acct, roomId);
    return;
  }
  const a: string = normAcct(acct);
  if (pendingTimer >= 0) {
    if (pendingRoom === roomId && pendingAcct === a) {
      pendingText = text;
      return;
    }
    const oldAcct: string = pendingAcct;
    const oldRoom: string = pendingRoom;
    const oldText: string = pendingText;
    cancelPending();
    void flushNow(context, oldAcct, oldRoom, oldText);
  }
  pendingAcct = a;
  pendingRoom = roomId;
  pendingText = text;
  pendingTimer = setTimeout((): void => {
    const acctOut: string = pendingAcct;
    const roomOut: string = pendingRoom;
    const textOut: string = pendingText;
    cancelPending();
    void flushNow(context, acctOut, roomOut, textOut);
  }, FLUSH_MS);
}

// 进房恢复：未保存 / 读失败 → ''（降级为空草稿，不抛；旧版无账号键只删不读）
export async function loadDraft(context: Context, acct: string, roomId: string): Promise<string> {
  try {
    const store: preferences.Preferences = await preferences.getPreferences(context, STORE_NAME);
    const raw: preferences.ValueType = await store.get(keyOf(acct, roomId), '');
    const s: string = typeof raw === 'string' ? raw : '';
    // 清理旧版全局键（防上一账号草稿残留在磁盘上被后续版本误读）
    try {
      await store.delete(legacyKeyOf(roomId));
      await store.flush();
    } catch (e) {
      // 清理失败不影响本次读取
    }
    if (s.length === 0) {
      return '';
    }
    if (!isSealed(s)) {
      // 旧版明文草稿 / 损坏值：不展示、删键（首次读取时丢弃旧明文）
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'drop legacy/plaintext draft room=%{public}s', roomId);
      try {
        await store.delete(keyOf(acct, roomId));
        await store.flush();
      } catch (e) {
        // 删键失败不影响返回空草稿
      }
      return '';
    }
    try {
      const plain: string = await open(s);
      if (plain.length > 0) {
        hilog.info(LOG_DOMAIN, LOG_TAG, 'load ok room=%{public}s len=%{public}d', roomId, plain.length);
      }
      return plain;
    } catch (e) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'open draft FAIL → drop key room=%{public}s: %{public}s',
        roomId, errMsg(e as Error));
      try {
        await store.delete(keyOf(acct, roomId));
        await store.flush();
      } catch (e2) {
        // 删键失败不影响返回空草稿
      }
      return '';
    }
  } catch (e) {
    hilog.warn(LOG_DOMAIN, LOG_TAG, 'load FAIL room=%{public}s: %{public}s', roomId, errMsg(e as Error));
    return '';
  }
}
