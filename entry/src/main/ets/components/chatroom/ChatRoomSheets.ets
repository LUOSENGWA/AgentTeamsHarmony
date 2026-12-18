/*
 * ChatRoomPane 拆分：5 个半模态 sheet 体（自原 ChatRoomPane.ets 方法体搬运，
 * 壳 build() 的 4 个 bindSheet 不变，仅 builder 体改调本模块 *Of）：
 *   - chatsSheetOf（Worker 会话列表）/ threadSheetOf（话题回复线程）/
 *     refPickerSheetOf（Team 工作区文件引用选择）/ refPreviewSheetOf（文件预览，内联体）/
 *     msgSourceSheetOf（消息 JSON 原始数据，内联体）。
 * 形态对齐 ChatRoomList 模块 builder 先例：各 *Bag 持 ctx + build 期 @State 快照 + 动作闭包；
 * 面板组件（ChatThreadPanel / WorkerChatsPanel / ChatFileRefPicker）经 bag 构造，
 * 回调经 ctx 读闭包 / sinks / 模块 core 函数回写（1:1 时序与原实现一致）。
 * 关联：ChatRoomCtx（数据通道）、ChatRoomOps（菜单动作 copyTextCore / JSON 序列化）、
 * ChatRoomMsgRepo（线程发送/重试/窗口刷新/引用确认/预览）、ChatRoomList（connSafeOf 连接兜底）。
 */
import { t } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { formatChatTime } from '../../services/AtData';
import { RoomMessage, emptyRoomMessage, senderShortName } from '../../services/AtChat';
import { FileRef } from '../../services/FileRefs';
import { accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { ChatThreadPanel } from '../ChatThreadPanel';
import { WorkerChatsPanel } from '../WorkerChatsPanel';
import { IosGroup, IosRow } from '../IosList';
import { ChatFileRefPicker } from '../ChatFileRefPicker';
import { GlassCard } from '../GlassCard';
import { RoomOpsCtx } from './ChatRoomCtx';
import { copyTextCore, msgSourceJsonOf } from './ChatRoomOps';
import { connSafeOf } from './ChatRoomList';
import {
  sendThreadMessageCore, retrySendCore, refreshWindowCore,
  openRefPreviewCore, refPickerConfirmCore
} from './ChatRoomMsgRepo';

// Worker 会话 sheet 袋（壳 openWorkerChats 开闸）
export class ChatsBag {
  workerName: string = '';
  conn: AtConnection | null = null;
  isDark: boolean = false;
}

// 话题线程 sheet 袋（roomId 经 ctx（wireCtx 与 this.roomId 同值单写者））
export class ThreadSheetBag {
  ctx: RoomOpsCtx = new RoomOpsCtx();
  activeThread: string = '';
  members: Record<string, Object> = {};
  isDark: boolean = false;
  sessionMap: Record<string, Object> = {};
  teamName: string = '';
  // 定位原消息 / 消息菜单 / 头像菜单 / 链接深链（壳出口闭包）
  onLocate: (eventId: string) => void = (eventId: string): void => {};
  onMsgMenu: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onMemberMenu: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onLink: (url: string) => void = (url: string): void => {};
}

// 文件引用选择 sheet 袋
export class RefPickerBag {
  ctx: RoomOpsCtx = new RoomOpsCtx();
  teamName: string = '';
  isDark: boolean = false;
  openSeq: number = 0;
}

// 文件预览 sheet 袋（内联体，不依赖面板组件）
export class RefPreviewBag {
  name: string = '';
  text: string = '';
  loading: boolean = false;
  error: string = '';
}

// 消息 JSON sheet 袋（内联体）
export class MsgSourceBag {
  ctx: RoomOpsCtx = new RoomOpsCtx();
  roomId: string = '';
  msgSource: RoomMessage = emptyRoomMessage();
  members: Record<string, Object> = {};
  isDark: boolean = false;
}

// Worker 会话半模态内容（只读面板，列表⇄详情两级导航与实时双通道自持；
// 统一形态同线程面板——sheet 顶部系统关闭叉，面板不画自带 X）
@Builder
export function chatsSheetOf(bag: ChatsBag) {
  WorkerChatsPanel({
    workerName: bag.workerName,
    conn: bag.conn,
    isDark: bag.isDark
  })
}

// 线程半模态内容（统一形态：sheet 顶部有系统关闭叉——面板不画自带 X、内容顶部让位）。
// 面板行形态对齐插件 ThreadPanelView：轻量回复行不带引用条/文件/工作流富卡，
// 对应回调面收窄；原消息定位走根卡（onLocate 关面板 + jump 链）。
@Builder
export function threadSheetOf(bag: ThreadSheetBag) {
  ChatThreadPanel({
    rootEventId: bag.activeThread,
    source: bag.ctx.threadSource,
    myUserId: bag.ctx.userId,
    roomId: bag.ctx.roomId,
    conn: connSafeOf(bag.ctx),
    members: bag.members,
    isDark: bag.isDark,
    sessionMap: bag.sessionMap,
    onSend: (text: string): Promise<boolean> => {
      return sendThreadMessageCore(bag.ctx, text);
    },
    onLocate: (eventId: string): void => {
      bag.onLocate(eventId);
    },
    onLongPress: (m: RoomMessage): void => {
      bag.onMsgMenu(m);
    },
    onAvatarMenu: (m: RoomMessage): void => {
      bag.onMemberMenu(m);
    },
    onRetry: (m: RoomMessage): void => {
      void retrySendCore(bag.ctx, m);
    },
    onLink: (url: string): void => {
      bag.onLink(url);
    },
    refTeam: bag.teamName,
    onRefClick: (ref: FileRef): void => {
      void openRefPreviewCore(bag.ctx, ref);
    },
    onReacted: (): void => {
      void refreshWindowCore(bag.ctx);
    }
  })
}

// 引用文件选择半模态：确认回 refs[]（按 key 去重合并进已选）
@Builder
export function refPickerSheetOf(bag: RefPickerBag) {
  ChatFileRefPicker({
    conn: connSafeOf(bag.ctx),
    team: bag.teamName,
    isDark: bag.isDark,
    openSeq: bag.openSeq,
    onClose: (): void => {
      bag.ctx.sinks.setRefPickerShown(false);
    },
    onConfirm: (refs: FileRef[]): void => {
      refPickerConfirmCore(bag.ctx, refs);
    }
  })
}

// 引用文本预览半模态：文件名片头 + 文本（加载/错误/正文三态）
@Builder
export function refPreviewSheetOf(bag: RefPreviewBag) {
  Column() {
    Text(bag.name)
      .fontSize(14)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_primary_strong'))
      .width('100%')
      .wordBreak(WordBreak.BREAK_WORD)
    if (bag.loading) {
      Row() {
        LoadingProgress()
          .width(16)
          .height(16)
          .color($r('app.color.text_tertiary'))
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .justifyContent(FlexAlign.Center)
      .padding({ top: 28, bottom: 28 })
    } else if (bag.error.length > 0) {
      Text(bag.error)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.status_error'))
        .wordBreak(WordBreak.BREAK_WORD)
        .padding({ left: 12, right: 12, top: 14, bottom: 14 })
    } else {
      Scroll() {
        Text(bag.text)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_primary_strong'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_WORD)
          .padding(12)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
      .border({ width: 1, color: $r('app.color.line') })
      .borderRadius(8)
      .margin({ top: 8 })
    }
  }
  .width('100%')
  .height('100%')
  .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 64, bottom: 20 })
  .backgroundColor($r('app.color.page_bg'))
}

// 消息详情（参照 Element ViewSource）：ID 行（点行复制）+ 原始 JSON（滚动 / 整体复制）。
// 行组件复用设置页同款 IosGroup/IosRow（沉浸材质白名单口径与其一致）。
@Builder
export function msgSourceSheetOf(bag: MsgSourceBag) {
  Column() {
    Text(t($r('app.string.at_msg_source_title')))
      .fontSize(16)
      .fontWeight(FontWeight.Bold)
      .fontColor($r('app.color.text_primary_strong'))
      .width('100%')
      .padding({ top: 56, left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, bottom: 10 })
    Scroll() {
      Column() {
        IosGroup({ title: '' }) {
          IosRow({
            showIcon: false,
            label: t($r('app.string.at_room_id')),
            subtitle: bag.roomId,
            trailing: t($r('app.string.common_copy')),
            tappable: true,
            showChevron: false,
            onPress: (): void => {
              copyTextCore(bag.ctx, bag.roomId);
            }
          })
          IosRow({
            showIcon: false,
            label: t($r('app.string.at_msg_source_event')),
            subtitle: bag.msgSource.eventId,
            trailing: t($r('app.string.common_copy')),
            tappable: true,
            showChevron: false,
            onPress: (): void => {
              copyTextCore(bag.ctx, bag.msgSource.eventId);
            }
          })
          IosRow({
            showIcon: false,
            label: t($r('app.string.at_msg_source_sender')),
            subtitle: senderShortName(bag.msgSource.sender, bag.members),
            trailing: t($r('app.string.common_copy')),
            tappable: true,
            showChevron: false,
            onPress: (): void => {
              copyTextCore(bag.ctx, bag.msgSource.sender);
            }
          })
          IosRow({
            showIcon: false,
            label: t($r('app.string.at_msg_source_time')),
            subtitle: formatChatTime(bag.msgSource.ts)
          })
        }
        IosGroup({ title: t($r('app.string.at_msg_source_json')) }) {
          Column() {
            Text(msgSourceJsonOf(bag.roomId, bag.msgSource))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .copyOption(CopyOptions.InApp)
              .padding({ top: 8, bottom: 4 })
            Row() {
              Text(t($r('app.string.common_copy')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor(accentColor(bag.isDark))
            }
            .width('100%')
            .padding({ top: 8, bottom: 8 })
            .onClick((): void => {
              copyTextCore(bag.ctx, msgSourceJsonOf(bag.roomId, bag.msgSource));
            })
          }
          .width('100%')
        }
      }
      .width('100%')
      .padding({ bottom: 16 })
    }
    .width('100%')
    .layoutWeight(1)
    .scrollable(ScrollDirection.Vertical)
    .scrollBar(BarState.Auto)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false, effectEdge: EffectEdge.START })
  }
  .width('100%')
  .height('100%')
}

// 状态卡袋（未连接 / 房间不存在 / 加载失败三态卡；build() 调用点 build 期快照）
export class StateCardBag {
  title: string = '';
  hint: string = '';
  actionLabel: string = '';
  isDark: boolean = false;
  onAction: () => void = (): void => {};
}

export function stateCardBagOf(title: string, hint: string, actionLabel: string,
  isDark: boolean, onAction: () => void): StateCardBag {
  const b: StateCardBag = new StateCardBag();
  b.title = title;
  b.hint = hint;
  b.actionLabel = actionLabel;
  b.isDark = isDark;
  b.onAction = onAction;
  return b;
}

// 房未就绪三态卡（玻璃卡 + 图标 + 标题 + 提示 + 主按钮；体 1:1 原壳 stateCard）
@Builder
export function stateCardOf(bag: StateCardBag) {
  GlassCard({ gapTop: 48 }) {
    Column({ space: 10 }) {
      Image($r('app.media.message_circle'))
        .width(40)
        .height(40)
        .fillColor($r('app.color.text_tertiary'))
      Text(bag.title)
        .fontSize(UiTokens.fsTitle)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
      if (bag.hint.length > 0) {
        Text(bag.hint)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .textAlign(TextAlign.Center)
          .wordBreak(WordBreak.BREAK_WORD)
      }
      // 空态主动作为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(bag.actionLabel)
          .fontColor(Color.White)
          .fontSize(UiTokens.fsBody)
      }
      .width(160)
      .height(40)
      .borderRadius(12)
      .backgroundColor(accentColor(bag.isDark))
      .onClick((): void => {
        bag.onAction();
      })
    }
  }
}
