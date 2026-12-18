/*
 * 聊天 Tab 顶部工具栏与空态卡（自 ChatPane.ets 拆出）：
 * topBar（标题 + 未读角标 + 全部已读/刷新/搜索 + 三筛/双排序 pill）、segPill、iconBtn、
 * emptyCard（无房间）、unconnectedCard（未连接）。
 * 承载状态派生值的小件统一收单参对象（官方 @Builder「按引用传递」例，原文件头条款 3）；
 * 计数/使能/排序态由壳派生进袋，动作经袋内回调返回壳。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import { accentColor } from '../../theme/Accent';
import { requestTab } from '../../services/AppEvents';
import { GlassCard } from '../GlassCard';

class SegPillParam {
  active: boolean = false;
  label: string = '';
  isDark: boolean = false;
  onTap: () => void = (): void => {};
}

class IconBtnParam {
  icon: Resource = $r('app.media.folder');
  bg: ResourceColor = $r('app.color.card_bg');
  iconColor: ResourceColor = $r('app.color.text_tertiary');
  enabled: boolean = true;
  onTap: () => void = (): void => {};
}

// 顶栏状态袋（计数/排序/筛选由壳派生，动作经回调返回壳）
export class TopBarBag {
  isDark: boolean = false;
  totalUnread: number = 0;
  allReadBusy: boolean = false;
  roomsCount: number = 0;
  groupCount: number = 0;
  dmCount: number = 0;
  filter: number = 0;
  sortByTime: boolean = true;
  onMarkAll: () => void = (): void => {};
  onRefresh: () => void = (): void => {};
  onSearch: () => void = (): void => {};
  onFilterSet: (f: number) => void = (): void => {};
  onSortSet: (byTime: boolean) => void = (): void => {};
}

// 未连接卡参数袋（单参数 + 调用点对象字面量 = 按引用传递，主题切换时刷新底色）
export class UnconnectedCardParam {
  isDark: boolean = false;
}

// 顶部工具条：标题 + 未读徽标 + 筛选/排序 + 全部已读/刷新/搜索
@Builder
export function topBar(p: TopBarBag) {
  Column() {
    Row() {
      // 标题文字由标题栏承载（与根 tab 主标题同口径）：顶栏只留图标锚点 + 未读徽标 + 动作键
      Image($r('app.media.message_circle'))
        .width(18)
        .height(18)
        .fillColor(accentColor(p.isDark))
      if (p.totalUnread > 0) {
        Text(p.totalUnread > 99 ? '99+' : `${p.totalUnread}`)
          .fontSize(UiTokens.fsChip)
          .fontColor(Color.White)
          .backgroundColor(accentColor(p.isDark))
          .borderRadius(9)
          .height(18)
          .padding({ left: 6, right: 6 })
          .margin({ left: 6 })
      }
      Blank()
      iconBtn({
        icon: $r('app.media.circle_check'),
        bg: p.totalUnread > 0 ? accentColor(p.isDark) : $r('app.color.card_glass'),
        iconColor: p.totalUnread > 0 ? Color.White : $r('app.color.text_tertiary'),
        enabled: p.totalUnread > 0 && !p.allReadBusy,
        onTap: (): void => {
          p.onMarkAll();
        }
      })
      iconBtn({
        icon: $r('app.media.refresh_cw'),
        bg: $r('app.color.card_bg'),
        iconColor: accentColor(p.isDark),
        enabled: true,
        onTap: (): void => {
          p.onRefresh();
        }
      })
      iconBtn({
        icon: $r('app.media.magnifyingglass'),
        bg: $r('app.color.card_bg'),
        iconColor: accentColor(p.isDark),
        enabled: true,
        onTap: (): void => {
          p.onSearch();
        }
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: UiTokens.pageHMargin + 4, right: UiTokens.pageHMargin + 4, top: 4 })
    // 筛选与排序
    Row() {
      segPill({
        active: p.filter === 0,
        label: tf($r('app.string.at_chat_filter_all_c'), p.roomsCount),
        isDark: p.isDark,
        onTap: (): void => {
          p.onFilterSet(0);
        }
      })
      segPill({
        active: p.filter === 1,
        label: tf($r('app.string.at_chat_filter_team_c'), p.groupCount),
        isDark: p.isDark,
        onTap: (): void => {
          p.onFilterSet(1);
        }
      })
      segPill({
        active: p.filter === 2,
        label: tf($r('app.string.at_chat_filter_dm_c'), p.dmCount),
        isDark: p.isDark,
        onTap: (): void => {
          p.onFilterSet(2);
        }
      })
      Blank()
      segPill({
        active: p.sortByTime,
        label: t($r('app.string.at_chat_sort_time')),
        isDark: p.isDark,
        onTap: (): void => {
          p.onSortSet(true);
        }
      })
      segPill({
        active: !p.sortByTime,
        label: t($r('app.string.common_name')),
        isDark: p.isDark,
        onTap: (): void => {
          p.onSortSet(false);
        }
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: UiTokens.pageHMargin + 4, right: UiTokens.pageHMargin + 4, top: 8, bottom: 2 })
  }
  .width('100%')
}

@Builder
export function segPill(p: SegPillParam) {
  Text(p.label)
    .fontSize(UiTokens.fsCaption)
    .fontColor(p.active ? accentColor(p.isDark) : $r('app.color.text_secondary'))
    .fontWeight(p.active ? FontWeight.Medium : FontWeight.Normal)
    .padding({ left: 12, right: 12, top: 5, bottom: 5 })
    .backgroundColor(p.active ? $r('app.color.card_bg') : Color.Transparent)
    .borderRadius(12)
    .margin({ left: 6 })
    .onClick(p.onTap)
}

// 图标动作按钮：瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
@Builder
export function iconBtn(p: IconBtnParam) {
  Button({ type: ButtonType.Normal, stateEffect: true }) {
    Image(p.icon)
      .width(16)
      .height(16)
      .fillColor(p.iconColor)
  }
  .width(34)
  .height(34)
  .padding(0)
  .margin({ left: 8 })
  .borderRadius(10)
  .backgroundColor(p.bg)
  .enabled(p.enabled)
  .onClick((): void => {
    p.onTap();
  })
}

// 空态
@Builder
export function emptyCard() {
  GlassCard({ gapTop: 48 }) {
    Column({ space: 10 }) {
      Image($r('app.media.users'))
        .width(40)
        .height(40)
        .fillColor($r('app.color.text_tertiary'))
      Text(t($r('app.string.at_chat_no_rooms')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
    }
  }
}

// 未连接提示卡（点击回首页引导连接）
@Builder
export function unconnectedCard(p: UnconnectedCardParam) {
  GlassCard({ gapTop: 48 }) {
    Column({ space: 10 }) {
      Image($r('app.media.message_circle'))
        .width(40)
        .height(40)
        .fillColor($r('app.color.text_tertiary'))
      Text(t($r('app.string.at_chat_unconnected_title')))
        .fontSize(UiTokens.fsTitle)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
      Text(t($r('app.string.at_chat_unconnected_hint')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
      // 去主页为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.at_chat_goto_home')))
          .fontColor(Color.White)
          .fontSize(UiTokens.fsBody)
      }
      .width(160)
      .height(40)
      .borderRadius(12)
      .backgroundColor(accentColor(p.isDark))
      .onClick((): void => {
        requestTab(0);
      })
    }
  }
}
