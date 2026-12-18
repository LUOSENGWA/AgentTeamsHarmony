/*
 * 设置页 · 存储管理分区（自 pages/SettingsPage.ets 原样移出）：
 *   - 分区行（IosGroup「存储管理」→ 打开窗口级对话框）；
 *   - 对话框内容：应用总占用 + 五表/媒体统计（三分法标注）+ 三档清除（全部/会话/工作流/单房间）。
 *
 * 自持状态与动作（原页面壳 @State/方法整体迁入）：storageLoading / storageClearing /
 * storageRoomListOpen / stats / bundleStats / storageGate / storageDialogId；打开方式保持
 * openCustomDialog + moduleDialogOptions(storageGate, wide, …) + DialogFrame 不变。
 * 与页面壳的接口仅两项：@Prop wide（原 this.pageW >= BP_LG，宽屏居中形态）与 confirm 回调
 * （复用页面壳 confirmDialog，保持二次确认弹窗的文案/配色/按钮语义逐字一致）。
 * 统计文案纯格式化在 services/settings/settingsStorage；页面壳不再持有任何存储管理状态。
 */
import { common } from '@kit.AbilityKit';
import { storageStatistics } from '@kit.CoreFileKit';
import { t, tf } from '../../services/I18n';
import { showToast } from '../PromptUtil';
import { hostContext } from '../../services/HostContext';
import { UiTokens } from '../../theme/UiTokens';
import { DialogFrame } from '../DialogFrame';
import { IosGroup, IosRow } from '../IosList';
import { SheetGate, moduleDialogOptions } from '../SheetGate';
import { SheetDiag } from '../SheetDiag';
import { getRooms, getStorageAcct } from '../../services/AtLive';
import { TeamRoom } from '../../services/AtData';
import {
  accountClearAll,
  roomClearMessages,
  storageStats,
  wfClearAll,
  StorageStats
} from '../../services/db/AtCacheStore';
import { fetchBundleStats, bundleTotalBytesOf, clearMediaCache } from '../../services/StorageStats';
import {
  statDbTextOf,
  statMediaTextOf,
  statRoomsTextOf,
  statTotalTextOf,
  statWfTextOf
} from '../../services/settings/settingsStorage';

@Component
export struct SettingsStorageSection {
  @Prop wide: boolean = false;
  confirm: (message: string) => Promise<boolean> = (message: string): Promise<boolean> => Promise.resolve(false);

  // 半模态：存储管理（五表 + 媒体缓存统计 + 三档清除；未登录 → 0 值占位 + 清按钮不可点）
  @State storageLoading: boolean = false;
  // 清理执行中（规范：清理应等完成后再刷新统计，并展示进度）
  @State storageClearing: boolean = false;
  @State storageRoomListOpen: boolean = false;
  @State stats: StorageStats | null = null;
  // 应用总占用（getCurrentBundleStats）；API 失败 → null → 不显总值行（诚实降级，明细照显）
  @State bundleStats: storageStatistics.BundleStats | null = null;
  private storageGate: SheetGate = new SheetGate('settings.storage');
  private storageDialogId: number = -1;

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  build() {
    // 存储管理（五表 + 媒体缓存统计；未登录显 0 值占位）
    IosGroup({ title: t($r('app.string.at_storage_section')) }) {
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_storage_mgmt')),
        subtitle: t($r('app.string.at_storage_mgmt_sub')),
        tappable: true,
        onPress: (): void => {
          this.openStorageSheet();
        }
      })
    }
  }

  private closeStorageSheet(): void {
    if (this.storageDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.storageDialogId);
      this.storageDialogId = -1;
    }
  }

  // ===== 存储管理 =====
  private openStorageSheet(): void {
    this.storageRoomListOpen = false;
    this.getUIContext().getPromptAction().openCustomDialog(
      moduleDialogOptions(this.storageGate, this.wide, (): void => { this.storageSheetContent() })
    ).then((id: number): void => {
      this.storageDialogId = id;
      SheetDiag.log('dlg-opened', `settings.storage id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'settings.storage');
    });
    void this.loadStats();
  }

  private async loadStats(): Promise<void> {
    this.storageLoading = true;
    this.bundleStats = null;
    try {
      // 应用总占用是应用级（不依赖登录）；API 失败 → null → 不显总值行（诚实降级）
      this.bundleStats = await fetchBundleStats();
      const acct: string = getStorageAcct();
      if (acct.length === 0) {
        this.stats = null;
        return;
      }
      const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
      this.stats = await storageStats(ctx, acct);
    } catch (e) {
      this.stats = null;
    } finally {
      this.storageLoading = false;
    }
  }

  // IosRow 无 disabled 属性：未登录靠 tappable 收 chevron + do* 内 toast 兜底
  private storageEnabled(): boolean {
    return getStorageAcct().length > 0;
  }

  // 应用总占用（规范【应当】：getCurrentBundleStats；总 = appSize + dataSize，
  // dataSize 已含 cacheSize 不得再叠）；bundleStats = null（API 失败）→ 不显该行
  private statTotal(): string {
    const bs: storageStatistics.BundleStats | null = this.bundleStats;
    if (bs === null) {
      return '';
    }
    return statTotalTextOf(bundleTotalBytesOf(bs));
  }

  private statDb(): string {
    const s: StorageStats | null = this.stats;
    return statDbTextOf(s !== null ? s.dbBytes : 0);
  }

  private statRooms(): string {
    const s: StorageStats | null = this.stats;
    return statRoomsTextOf(s !== null ? s.roomCount : 0, s !== null ? s.messageCount : 0);
  }

  private statWf(): string {
    const s: StorageStats | null = this.stats;
    return statWfTextOf(s !== null ? s.wfProjectCount : 0, s !== null ? s.wfEventCount : 0);
  }

  private statMedia(): string {
    const s: StorageStats | null = this.stats;
    return statMediaTextOf(s !== null ? s.mediaBytes : 0, s !== null ? s.mediaFileCount : 0);
  }

  // 清除全部缓存 = 五表当前账号数据（accountClearAll）+ 媒体 cacheDir 文件（clearCacheDir）
  private async doClearAll(): Promise<void> {
    const acct: string = getStorageAcct();
    if (acct.length === 0) {
      this.toast(t($r('app.string.at_storage_need_login')));
      return;
    }
    const ok: boolean = await this.confirm(t($r('app.string.at_storage_clear_all_confirm')));
    if (!ok) {
      return;
    }
    this.storageClearing = true;
    try {
      // 规范【应当】：清理完成后才更新占用展示——必须等 DB 与目录清理真正落地
      await accountClearAll(acct);
      const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
      await clearMediaCache(ctx);
      this.toast(t($r('app.string.at_storage_cleared')));
    } catch (e) {
      this.toast(tf($r('app.string.at_storage_clear_failed'),
        e instanceof Error ? e.message : String(e)));
    } finally {
      this.storageClearing = false;
      void this.loadStats();
    }
  }

  private async doClearWf(): Promise<void> {
    const acct: string = getStorageAcct();
    if (acct.length === 0) {
      this.toast(t($r('app.string.at_storage_need_login')));
      return;
    }
    const ok: boolean = await this.confirm(t($r('app.string.at_storage_clear_wf_confirm')));
    if (!ok) {
      return;
    }
    this.storageClearing = true;
    try {
      await wfClearAll(acct);
      this.toast(t($r('app.string.at_storage_cleared')));
    } catch (e) {
      this.toast(tf($r('app.string.at_storage_clear_failed'),
        e instanceof Error ? e.message : String(e)));
    } finally {
      this.storageClearing = false;
      void this.loadStats();
    }
  }

  private async doClearRoom(roomId: string): Promise<void> {
    const acct: string = getStorageAcct();
    if (acct.length === 0) {
      this.toast(t($r('app.string.at_storage_need_login')));
      return;
    }
    const ok: boolean = await this.confirm(t($r('app.string.at_storage_clear_room_confirm')));
    if (!ok) {
      return;
    }
    this.storageClearing = true;
    try {
      await roomClearMessages(acct, roomId);
      this.toast(t($r('app.string.at_storage_cleared')));
    } catch (e) {
      this.toast(tf($r('app.string.at_storage_clear_failed'),
        e instanceof Error ? e.message : String(e)));
    } finally {
      this.storageClearing = false;
      void this.loadStats();
    }
  }

  @Builder
  storageSheetContent() {
    DialogFrame({
      title: t($r('app.string.at_storage_mgmt')),
      onClose: (): void => {
        this.closeStorageSheet();
      },
      content: (): void => {
        this.storageBody()
      }
    })
  }

  @Builder
  storageBody() {
    Column({ space: 12 }) {
      if (this.storageClearing) {
        Row({ space: 8 }) {
          LoadingProgress().width(16).height(16)
          Text(t($r('app.string.at_storage_clearing')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
      } else if (this.storageLoading) {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      } else {
        // 统计区（无参 builder 方法调用读 @State，stats 变更即重渲染；未登录/读失败 → 各字段显 0）
        // 三分法分类标注（规范：可清理缓存/可清理数据/必要数据，互斥）—— 归属判定：
        //   可清理缓存 = 媒体 cacheDir（可再生，OS 配额自动回收兜底）；
        //   可清理数据 = 会话/工作流缓存（服务端长期存储，可重下）；
        //   必要数据 = DB + preferences（kv 地址槽等本地配置无服务端等价物；
        //   DB 文件整体计入必要数据，其中可清理的表数据已在会话/工作流行单列）。
        // 「清除全部缓存」只清 可清理缓存 + 可清理数据（五表当前账号 + 媒体目录），不碰必要数据
        // —— 清理范围与统计范围一致（规范【应当】）。
        Column({ space: 8 }) {
          // 应用总占用 = appSize + dataSize（dataSize 已含 cacheSize 不得再叠）；
          // API 失败降级 → bundleStats = null → 不显该行，自扫明细照显（诚实降级不崩）
          if (this.bundleStats !== null) {
            Text(this.statTotal())
              .fontSize(UiTokens.fsBody)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary_strong'))
              .width('100%')
          }
          Row() {
            Text(this.statDb())
              .fontSize(UiTokens.fsBody)
              .fontColor($r('app.color.text_primary_strong'))
              .layoutWeight(1)
            Text(t($r('app.string.at_storage_cls_required')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
          }
          .width('100%')
          Row() {
            Text(this.statRooms())
              .fontSize(UiTokens.fsBody)
              .fontColor($r('app.color.text_primary_strong'))
              .layoutWeight(1)
            Text(t($r('app.string.at_storage_cls_data')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
          }
          .width('100%')
          Row() {
            Text(this.statWf())
              .fontSize(UiTokens.fsBody)
              .fontColor($r('app.color.text_primary_strong'))
              .layoutWeight(1)
            Text(t($r('app.string.at_storage_cls_data')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
          }
          .width('100%')
          Row() {
            Text(this.statMedia())
              .fontSize(UiTokens.fsBody)
              .fontColor($r('app.color.text_primary_strong'))
              .layoutWeight(1)
            Text(t($r('app.string.at_storage_cls_cache')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
          }
          .width('100%')
        }
        .width('100%')
        .padding(12)
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(UiTokens.cardRadius)

        // 清除区（三档；未登录 → 不可点，do* 内 toast 兜底）
        Text(t($r('app.string.at_storage_clear_title')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
        Column() {
          IosRow({
            showIcon: false,
            label: t($r('app.string.at_storage_clear_all')),
            destructive: true,
            tappable: this.storageEnabled(),
            showChevron: false,
            onPress: (): void => {
              void this.doClearAll();
            }
          })
          IosRow({
            showIcon: false,
            label: t($r('app.string.at_storage_clear_rooms')),
            tappable: this.storageEnabled(),
            showChevron: true,
            onPress: (): void => {
              this.storageRoomListOpen = !this.storageRoomListOpen;
            }
          })
          if (this.storageRoomListOpen) {
            // 列表盘点：房间数无代码上限（本地缓存），但本页是页内滚动中
            // 的折叠子面板；Scroll 内嵌 List 会撑满高度、需独立滚动区 = 交互变更，保留 ForEach
            ForEach(getRooms(), (r: TeamRoom): void => {
              IosRow({
                showIcon: false,
                label: r.name.length > 0 ? r.name : r.roomId,
                subtitle: r.lastBody.length > 0 ? r.lastBody.slice(0, 40) : '',
                destructive: true,
                tappable: this.storageEnabled(),
                showChevron: false,
                onPress: (): void => {
                  void this.doClearRoom(r.roomId);
                }
              })
            }, (r: TeamRoom): string => `stroom:${r.roomId}`)
          }
          IosRow({
            showIcon: false,
            label: t($r('app.string.at_storage_clear_wf')),
            destructive: true,
            tappable: this.storageEnabled(),
            showChevron: false,
            onPress: (): void => {
              void this.doClearWf();
            }
          })
        }
        .width('100%')
        .borderRadius(UiTokens.cardRadius)
        .clip(true)
      }
    }
    .width('100%')
  }
}
