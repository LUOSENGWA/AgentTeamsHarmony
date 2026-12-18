/*
 * 聊天 Tab 行长按系统上下文菜单（自 ChatPane.ets 拆出）：
 * bindContextMenu 自定义内容体（行长按 = 置顶/收藏/免打扰/详情/清除会话）。
 * 菜单属弹层族，systemMaterial 全页生效（官方“组件适配沉浸式光感”）；
 * 不设置 placement → 跟随手指弹出并自动避让屏幕边缘；
 * 长按成菜单后松手不触发行 onClick（框架手势互斥，官方 Menu 条款）。
 * 自定义 builder 按 SDK CustomBuilder 类型收单参袋（无 this 的独立 @Builder，
 * 行/动态文案/动作由列表组件在菜单读取时构建 LpMenuBag 传入，保持按引用传递惯例）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { TeamRoom } from '../../services/AtData';

// 行长按菜单条目（系统 bindContextMenu 自定义内容行：图标 + 动态文案 + 动作）
export class LpMenuItemParam {
  icon: Resource = $r('app.media.star');
  label: string = '';
  onTap: () => void = (): void => {};
}

// 菜单状态袋（列表组件在菜单读取时构建：当前行 + 菜单项三态动态文案 + 动作回调）
export class LpMenuBag {
  room: TeamRoom | null = null;
  pinLabel: string = '';
  favLabel: string = '';
  muteLabel: string = '';
  // 聊天布局行（全局偏好随行菜单承载：当前态文案 + 循环切换动作，与当前行无关）
  layoutModeValue: string = '';
  onPin: (roomId: string) => void = (): void => {};
  onFav: (roomId: string) => void = (): void => {};
  onMute: (roomId: string) => void = (): void => {};
  onDetail: (roomId: string) => void = (): void => {};
  onClear: (roomId: string) => void = (): void => {};
  onLayoutMode: () => void = (): void => {};
}

// 聊天布局行参（44vp 行：图标 + 行名 + 当前态右对齐；点按循环 自动→并排→单栏）
export class LayoutModeMenuItemParam {
  label: string = '';
  value: string = '';
  onTap: () => void = (): void => {};
}

@Builder
export function roomLpMenu(b: LpMenuBag) {
  if (b.room !== null) {
    Column() {
      lpMenuItem({
        icon: $r('app.media.pin'),
        label: b.pinLabel,
        onTap: (): void => {
          const r: TeamRoom | null = b.room;
          if (r !== null) {
            b.onPin(r.roomId);
          }
        }
      })
      lpMenuItem({
        icon: $r('app.media.star'),
        label: b.favLabel,
        onTap: (): void => {
          const r: TeamRoom | null = b.room;
          if (r !== null) {
            b.onFav(r.roomId);
          }
        }
      })
      lpMenuItem({
        icon: $r('app.media.bell'),
        label: b.muteLabel,
        onTap: (): void => {
          const r: TeamRoom | null = b.room;
          if (r !== null) {
            b.onMute(r.roomId);
          }
        }
      })
      lpMenuItem({
        icon: $r('app.media.message_square'),
        label: t($r('app.string.at_chat_menu_detail')),
        onTap: (): void => {
          const r: TeamRoom | null = b.room;
          if (r !== null) {
            b.onDetail(r.roomId);
          }
        }
      })
      lpMenuItem({
        icon: $r('app.media.trash_2'),
        label: t($r('app.string.at_chat_menu_clear')),
        onTap: (): void => {
          const r: TeamRoom | null = b.room;
          if (r !== null) {
            b.onClear(r.roomId);
          }
        }
      })
      // 聊天布局（全局三态：自动/并排/单栏；点按循环切换，覆盖自动判定）
      layoutModeMenuItem({
        label: t($r('app.string.at_chat_menu_layout')),
        value: b.layoutModeValue,
        onTap: (): void => {
          b.onLayoutMode();
        }
      })
    }
    .width(160)
    .padding(6)
  }
}

@Builder
export function lpMenuItem(p: LpMenuItemParam) {
  Row() {
    Image(p.icon)
      .width(15)
      .height(15)
      .fillColor($r('app.color.text_secondary'))
    Text(p.label)
      .fontSize(UiTokens.fsBody)
      .fontColor($r('app.color.text_primary_strong'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .layoutWeight(1)
      .margin({ left: 10 })
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
  .padding({ left: 12, right: 12, top: 10, bottom: 10 })
  .borderRadius(10)
  .onClick((): void => {
    p.onTap();
  })
}

// 聊天布局行（44vp 显式高：图标 + 行名 + 当前态右对齐；全 resource 颜色 token，深浅色自适应）
@Builder
export function layoutModeMenuItem(p: LayoutModeMenuItemParam) {
  Row() {
    Image($r('app.media.layout_grid'))
      .width(15)
      .height(15)
      .fillColor($r('app.color.text_secondary'))
    Text(p.label)
      .fontSize(UiTokens.fsBody)
      .fontColor($r('app.color.text_primary_strong'))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .layoutWeight(1)
      .margin({ left: 10 })
    Text(p.value)
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_tertiary'))
      .maxLines(1)
  }
  .width('100%')
  .height(44)
  .alignItems(VerticalAlign.Center)
  .padding({ left: 12, right: 12 })
  .borderRadius(10)
  .onClick((): void => {
    p.onTap();
  })
}
