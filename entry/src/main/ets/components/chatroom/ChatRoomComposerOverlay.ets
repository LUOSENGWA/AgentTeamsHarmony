/*
 * ChatRoomPane 拆分：胶囊上方浮层族（Tabs.overlay 承载，自原 ChatRoomPane.ets 方法体搬运）：
 *   - typing 指示 / 活动轨（ChatActivityTrack）/ 引用条（replyBarOf）/ 编辑条（editBarOf）/
 *     @提及候选弹层（mentionPopupOf）/ 提及 chips（mentionChipsOf）/ 文件引用 chips（refChipsOf）/
 *     goal loop 芯片文案（loopChipTextOf；芯片展示自浮层迁至房间详情页任务条）
 *     + runtimeRowOf 整体布局
 *     （onAreaChange 测量高经 setOverlayH 写回壳 runtimeOverlayH，驱动 List 末占位 / 回底按钮 / 浮层偏移）。
 * 形态对齐 ChatRoomList 模块 builder 先例：OverlayBag 持 ctx + build 期 @State 快照 +
 * 动作闭包；关闭类动作经 ctx.sinks 回壳 @State（1:1 时序与原实现一致）。
 * 关联：ChatRoomCtx（几何 capsuleBarWOf / 草稿出口 setDraftValueCore）、ChatRoomOps（提及确认/移除）。
 */
import { uiMaterial, LengthMetrics } from '@kit.ArkUI';
import { t } from '../../services/I18n';
import { RoomMessage, senderShortName, mentionShortNames } from '../../services/AtChat';
import { StripMember, avatarInitial, stripColor } from '../ChatRoomData';
import { FileRef } from '../../services/FileRefs';
import { WorkflowEvent } from '../../services/AtWorkflow';
import { accentColor, accentBgColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { ChatActivityTrack } from '../ChatActivityTrack';
import { RoomOpsCtx, setDraftValueCore, capsuleBarWOf } from './ChatRoomCtx';
import { confirmMentionCore, removeMentionCore } from './ChatRoomOps';

// 浮层状态袋（壳 overlayBagOf 每次 build 重建；快照 + 测量高写回闭包）
export class OverlayBag {
  ctx: RoomOpsCtx = new RoomOpsCtx();
  isDark: boolean = false;
  pageW: number = 0;
  typingLabel: string = '';
  activityProject: WorkflowEvent | null = null;
  replyTo: RoomMessage | null = null;
  editing: RoomMessage | null = null;
  mentionCands: StripMember[] = [];
  // 提及候选弹层的入场进度（0=收起 1=展开；壳在候选出现/消失时用 animateTo 驱动）
  mentionAnim: number = 0;
  mentionTargets: string[] = [];
  // 当前高亮提及候选的 mxid（mentionIndexKeyOf 派生快照；弹层高亮判据）
  mentionIndexKey: string = '';
  fileRefs: FileRef[] = [];
  loopState: string = '';
  loopModeName: string = '';
  members: Record<string, Object> = {};
  btnMaterial: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN,
    interactive: true,
    lightEffect: {}
  });
  // 工作流卡点击 → 壳深链出口（requestWfProject 守卫）
  onOpenProject: (runId: string) => void = (runId: string): void => {};
  // 浮层测量高活读 / 写回（壳 @State runtimeOverlayH）
  getOverlayH: () => number = (): number => 0;
  setOverlayH: (h: number) => void = (h: number): void => {};
}

// 循环芯片文案（running 蓝 / awaiting_user 橙；有模式名时前缀「模式 · 状态」）
export function loopChipTextOf(loopState: string, loopModeName: string): string {
  const state: string = loopState === 'awaiting_user'
    ? t($r('app.string.at_chat_loop_awaiting')) : t($r('app.string.at_chat_loop_running'));
  if (loopModeName.length > 0) {
    return `${loopModeName} · ${state}`;
  }
  return state;
}

// 引用条（胶囊上方浮层内；✕ 关引用）
// 单行截断（输入条引用属摘要，不是消息本体）：原先 maxLines(0) 不给行高 →
// 整条渲染成 0 高、看起来「不可见」。这里固定 1 行 + 省略号，并给淡底让它与页面分层。
@Builder
export function replyBarOf(bag: OverlayBag) {
  if (bag.replyTo !== null) {
    Row() {
      // 照 0.5.107：发送者 accent、正文 tertiary、整行无底色（材质只给 ✕ 按钮）
      Text(`${t($r('app.string.at_chat_replying_to'))} ${senderShortName(bag.replyTo.sender, bag.members)}`)
        .fontSize(UiTokens.fsCaption)
        .fontColor(accentColor(bag.isDark))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ right: 8 })
      Text(bag.replyTo.body)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Toggle({ type: ToggleType.Button, isOn: false }) {
        Image($r('app.media.x'))
          .width(12)
          .height(12)
          .fillColor($r('app.color.text_tertiary'))
      }
      .width(22)
      .height(22)
      .padding(0)
      .borderRadius(8)
      .backgroundColor($r('app.color.card_glass'))
      .selectedColor(Color.Transparent)
      .systemMaterial(new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.THIN,
        interactive: true,
        lightEffect: { color: accentColor(bag.isDark) }
      }))
      .onChange((_on: boolean): void => {
        bag.ctx.sinks.setReplyTo(null);
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 6, right: 10, bottom: 6, left: 10 })
    .borderRadius(8)
    .margin({ bottom: 8 })
  }
}

// 编辑条（胶囊上方浮层内；✕ 关编辑并回退草稿）
@Builder
export function editBarOf(bag: OverlayBag) {
  if (bag.editing !== null) {
    Row() {
      Image($r('app.media.square_pen'))
        .width(14)
        .height(14)
        .fillColor(accentColor(bag.isDark))
      Text(t($r('app.string.at_chat_editing')))
        .fontSize(UiTokens.fsCaption)
        .fontColor(accentColor(bag.isDark))
        .margin({ left: 8 })
        .layoutWeight(1)
      // 关编辑为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Image($r('app.media.x'))
          .width(12)
          .height(12)
          .fillColor($r('app.color.text_tertiary'))
      }
      .width(22)
      .height(22)
      .padding(0)
      .borderRadius(8)
      .backgroundColor($r('app.color.card_glass'))
      .onClick((): void => {
        bag.ctx.sinks.setEditing(null);
        setDraftValueCore(bag.ctx, '');
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 6, right: 10, bottom: 6, left: 10 })
    .borderRadius(8)
    .margin({ bottom: 8 })
  }
}

// @ 提及候选弹层：头像+名字/MXID 双行、当前候选高亮（accent 10% 底）、窄屏限高 150
@Builder
export function mentionPopupOf(bag: OverlayBag) {
  // 成员选择器：行高 ≥44vp（触屏命中）、32 头像、名字/句柄两级、选中态 accent 底 + accent 文本；
  // 容器走沉浸材质（THIN）——栏目/弹层的毛玻璃效果用系统材质而不是纯色卡面
  Scroll() {
    Column({ space: 2 }) {
      ForEach(bag.mentionCands, (sm: StripMember): void => {
        Row() {
          Text(avatarInitial(sm.label))
            .fontSize(UiTokens.fsSecondary)
            .fontColor(Color.White)
            .width(32)
            .height(32)
            .borderRadius(16)
            .textAlign(TextAlign.Center)
            .backgroundColor(stripColor(sm.mxid))
          Column({ space: 1 }) {
            Text(sm.label)
              .fontSize(UiTokens.fsSecondary)
              .fontWeight(600)
              .fontColor(sm.mxid === bag.mentionIndexKey ? accentColor(bag.isDark) : $r('app.color.text_primary_strong'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(sm.mxid)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          .margin({ left: 10 })
        }
        .width('100%')
        .constraintSize({ minHeight: 44 })
        .alignItems(VerticalAlign.Center)
        .padding({ left: 10, right: 10, top: 6, bottom: 6 })
        .borderRadius(10)
        .backgroundColor(sm.mxid === bag.mentionIndexKey ? accentBgColor(bag.isDark) : Color.Transparent)
        .onClick((): void => {
          confirmMentionCore(bag.ctx, sm);
        })
      }, (sm: StripMember): string => sm.mxid)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding({ left: 4, right: 4, top: 4, bottom: 4 })
  }
  .width('100%')
  // Scroll 只有 maxHeight、无确定高度时会被压成 0 高（观察到：候选有 7 条但布局树里没有节点）
  // → 按行数给确定高度（每行 44vp 最小高 + 2vp 间隙，上限 264）
  .height(Math.min(bag.mentionCands.length * 48 + 8, 264))
  .scrollBar(BarState.Auto)
  .align(Alignment.Top)
  // 磨砂三层保险：半透明底（任何设备都可见）+ backgroundBlurStyle（标准模糊，
  // 模拟器稳定生效）+ systemMaterial（设备沉浸光感）。只挂 systemMaterial 时在
  // 模拟器上等于全透明，观感就是「没有磨砂」。
  .backgroundColor($r('app.color.card_glass'))
  .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
  .systemMaterial(new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN,
    interactive: true,
    lightEffect: { color: accentColor(bag.isDark) }
  }))
  .borderRadius(14)
  .margin({ bottom: 8 })
  .shadow({ radius: 16, color: '#26000000', offsetY: 4 })



}

// @ 提及 chip（输入行上方，已选中的 @）
@Builder
export function mentionChipsOf(bag: OverlayBag) {
  Row({ space: 6 }) {
    ForEach(bag.mentionTargets, (label: string): void => {
      Row() {
        Text('@' + label)
          .fontSize(UiTokens.fsChip)
          .fontColor(accentColor(bag.isDark))
        Image($r('app.media.x'))
          .width(10)
          .height(10)
          .fillColor($r('app.color.text_tertiary'))
          .margin({ left: 4 })
      }
      .alignItems(VerticalAlign.Center)
      .padding({ left: 8, right: 6, top: 4, bottom: 4 })
      .backgroundColor($r('app.color.card_glass'))
      .borderRadius(10)
      .onClick((): void => {
        removeMentionCore(bag.ctx, label);
      })
    }, (label: string): string => label)
  }
  .width('100%')
  .margin({ bottom: 8 })
}

// 已选文件引用 chip（对齐 Web：Tag blue + 文件名 + 关闭；整行点按即删）
@Builder
export function refChipsOf(bag: OverlayBag) {
  Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(4), cross: LengthMetrics.vp(4) } }) {
    ForEach(bag.fileRefs, (ref: FileRef): void => {
      Row() {
        Image($r('app.media.link'))
          .width(11)
          .height(11)
          .fillColor(accentColor(bag.isDark))
        Text(ref.name)
          .fontSize(UiTokens.fsChip)
          .fontColor(accentColor(bag.isDark))
          .constraintSize({ maxWidth: 120 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 4 })
        Image($r('app.media.x'))
          .width(10)
          .height(10)
          .fillColor($r('app.color.text_tertiary'))
          .margin({ left: 4 })
      }
      .alignItems(VerticalAlign.Center)
      .padding({ top: 4, right: 4, bottom: 0, left: 4 })
      .backgroundColor($r('app.color.card_glass'))
      .border({ width: 1, color: accentColor(bag.isDark) })
      .borderRadius(UiTokens.chipRadius)
      .onClick((): void => {
        bag.ctx.sinks.setFileRefs(bag.fileRefs.filter((r: FileRef): boolean => r.key !== ref.key));
      })
    }, (ref: FileRef): string => ref.key)
  }
  .width('100%')
  .margin({ bottom: 8 })
}

// 胶囊上方浮层整体（Tabs.overlay 承载；参照 runtimeRow 结构，A 侧含更多子项）
@Builder
export function runtimeRowOf(bag: OverlayBag) {
  Column() {
    Column() {
      if (bag.typingLabel.length > 0) {
        Text(`${bag.typingLabel} ${t($r('app.string.at_chat_typing'))}`)
          .fontSize(UiTokens.fsCaption)
          .fontStyle(FontStyle.Italic)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 4, right: 4, top: 2, bottom: 2 })
          .alignSelf(ItemAlign.Start)
      }
      // 运行态活动轨（工具步骤/项目名/等待人工介入）已从浮层移除：
      // 它会把输入框上方堆成一大块并盖住胶囊（0.5.107 起已撤掉），
      // 运行态信息统一进房间详情页展示。
      replyBarOf(bag)
      editBarOf(bag)
      if (bag.mentionCands.length > 0) {
        mentionPopupOf(bag)
      }
      if (bag.mentionTargets.length > 0) {
        mentionChipsOf(bag)
      }
      if (bag.fileRefs.length > 0) {
        refChipsOf(bag)
      }
    }
    .width(capsuleBarWOf(bag.pageW))
    .alignItems(HorizontalAlign.Start)
    .onAreaChange((_old: Area, now: Area): void => {
      const h: number = Number(now.height);
      if (h > 0 && h !== bag.getOverlayH()) {
        bag.setOverlayH(h);
      }
    })
  }
  .width('100%')
  .height('100%')
  .justifyContent(FlexAlign.End)
  .hitTestBehavior(HitTestMode.Transparent)
}
