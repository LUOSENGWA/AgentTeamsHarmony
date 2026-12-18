/*
 * 房间详情 · 复用行组件（自 pages/RoomDetailPage.ets 的 roomIdRow/infoValueRow/
 * loadErrorRow/roleChip 四个 @Builder 行为保持拆出为 @Component）。
 *
 * 拆分动因：旧 loadErrorRow(title, msg) 在页面里被按值传入 this.infoErr / this.memberErr
 * （@Builder 按值传状态存量）；改为 @Component + @Prop 后按状态同步刷新，存量清除。
 * RoomIdRow 自持按压态（旧页面 @State idPressed + idLatch 迁入；复制动作回调上抛给壳的
 * copyText，粘贴板/toast 仍在壳）。roleChip 文案走 services/room-detail/roomDetailText。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { PressLatch, pressEffect, pressTouch } from '../../theme/PressFx';
import { roomRoleLabelOf } from '../../services/room-detail/roomDetailText';

// 设置值行（对齐插件 RoomInfoDrawer 设置块：标签 12 次色 + 值 13 主色；
// 机器可读字段（加入规则 / 创建者）mono 单行省略，主题等按宽换行）
@Component
export struct RoomInfoValueRow {
  aboutToAppear(): void {
  }

  @Prop label: string = '';
  @Prop value: string = '';
  @Prop mono: boolean = false;

  build() {
    Column() {
      Row() {
        Text(this.label)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .flexShrink(0)
        if (this.mono) {
          Text(this.value)
            .fontFamily('monospace')
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .margin({ left: 8 })
        } else {
          Text(this.value)
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_primary_strong'))
            .wordBreak(WordBreak.BREAK_ALL)
            .layoutWeight(1)
            .margin({ left: 8 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .constraintSize({ minHeight: 48 })
      .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 8, bottom: 8 })
      .backgroundColor($r('app.color.card_surface'))
      Divider()
        .color($r('app.color.line'))
        .strokeWidth(0.5)
    }
    .width('100%')
  }
}

// 加载失败行（对齐插件 RoomInfoDrawer 错误态：13/600 红标题 + 12 次色错误明细）
@Component
export struct RoomLoadErrorRow {
  aboutToAppear(): void {
  }

  @Prop title: string = '';
  @Prop msg: string = '';

  build() {
    Column() {
      Column({ space: 4 }) {
        Text(this.title)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor($r('app.color.status_error'))
          .width('100%')
        Text(this.msg)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .wordBreak(WordBreak.BREAK_ALL)
          .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 12, bottom: 12 })
      .backgroundColor($r('app.color.card_surface'))
      Divider()
        .color($r('app.color.line'))
        .strokeWidth(0.5)
    }
    .width('100%')
  }
}

// 成员 power 角色 chip（对齐插件 RoomInfoDrawer ROLE_COLOR antd Tag 三件套：
// owner 橙 / moderator 蓝，token 即 antd 预设值；member 不显，调用处门控）
@Component
export struct RoomRoleChip {
  aboutToAppear(): void {
  }

  @Prop role: string = 'member';

  build() {
    Text(roomRoleLabelOf(this.role))
      .fontSize(UiTokens.fsChip)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.role === 'owner' ? $r('app.color.tag_orange_text') : $r('app.color.tag_blue_text'))
      .backgroundColor(this.role === 'owner' ? $r('app.color.tag_orange_bg') : $r('app.color.tag_blue_bg'))
      .border({ width: 1, color: this.role === 'owner' ? $r('app.color.tag_orange_border') : $r('app.color.tag_blue_border') })
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 7, right: 7, top: 2, bottom: 2 })
      .margin({ left: 6 })
      .flexShrink(0)
  }
}

// 房间 ID 行（对齐插件 RoomInfoDrawer ID 行：标签 12 次色 + ID mono 12 主色 ellipsis
// + 复制 accent 文本钮；整行可点复制，IosRow 同款按压反馈）。
// 按压态自持（旧页面 @State idPressed + idLatch 迁入）；复制动作回调上抛给壳。
@Component
export struct RoomIdRow {
  aboutToAppear(): void {
  }

  @Prop roomId: string = '';
  @Prop isDark: boolean = false;

  onCopy: (text: string) => void = (_text: string): void => {};

  @State idPressed: boolean = false;
  private idLatch: PressLatch = new PressLatch();

  build() {
    Column() {
      Row() {
        Text(t($r('app.string.at_room_id')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .flexShrink(0)
        Text(this.roomId)
          .fontFamily('monospace')
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 8 })
        Text(t($r('app.string.common_copy')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(accentColor(this.isDark))
          .flexShrink(0)
          .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .constraintSize({ minHeight: 60 })
      .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 10, bottom: 10 })
      .backgroundColor(this.idPressed ? $r('app.color.card_bg') : $r('app.color.card_surface'))
      .visualEffect(pressEffect(this.idPressed))
      .onTouch((e: TouchEvent): void => {
        pressTouch(this.getUIContext(), e, this.idLatch, (v: boolean): void => {
          this.idPressed = v;
        });
      })
      .onClick((): void => {
        this.onCopy(this.roomId);
      })
      Divider()
        .color($r('app.color.line'))
        .strokeWidth(0.5)
    }
    .width('100%')
  }
}
