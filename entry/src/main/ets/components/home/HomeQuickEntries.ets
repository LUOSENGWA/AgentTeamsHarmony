/*
 * 首页 · 快捷入口（发起任务 / 打开群聊 / 全局搜索 / 通知中心 / 快速配置；自 components/HomePane.ets 行为保持拆出）。
 *
 * 状态同步：未读合计/待办计数经 @Prop 传入；行构建口径——@Builder 以
 * 「单参数对象字面量」按引用传入（AlertRowParam/QuickRowParam/StatNumParam 同款），
 * 状态变化 → 组件重渲 → 重新以新值构造对象字面量 → 行内徽标/描述即时刷新；不得回退为按值传状态。
 * 动作（openNewTask/requestTab/pushRoute/requestInboxOpen/openDetail）统一回调上抛给页面壳。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { GlassCard } from '../GlassCard';
import { quickChatBadgeOf, quickChatDescOf, quickInboxBadgeOf } from '../../services/home/homeText';

class QuickRowParam {
  icon: Resource = $r('app.media.send');
  title: string = '';
  desc: string = '';
  badge: string = '';
  onTap: () => void = (): void => {};
}

@Component
export struct HomeQuickEntries {
  aboutToAppear(): void {
  }

  @Prop unreadTotal: number = 0;
  @Prop inboxPending: number = 0;
  @Prop isDark: boolean = false;
  onNewTask: () => void = (): void => {};
  onChat: () => void = (): void => {};
  onSearch: () => void = (): void => {};
  onInbox: () => void = (): void => {};
  onSettings: () => void = (): void => {};

  // 快捷入口行（全宽行式：图标 + 标题 + 描述 + 徽标/箭头）
  @Builder
  quickRow(p: QuickRowParam) {
    GlassCard({ gapTop: 12, gapBottom: 0, padV: 12, onTap: p.onTap }) {
      Row() {
        Image(p.icon)
          .width(24)
          .height(24)
          .fillColor(accentColor(this.isDark))
        Column() {
          Text(p.title)
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
          Text(p.desc)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 10 })
        if (p.badge.length > 0) {
          Text(p.badge)
            .fontSize(UiTokens.fsChip)
            .fontColor(Color.White)
            .backgroundColor(accentColor(this.isDark))
            .borderRadius(8)
            .padding({ left: 7, right: 7, top: 1, bottom: 1 })
            .margin({ right: 8 })
        }
        Image($r('app.media.chevron_right'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
  }

  build() {
    Column() {
      this.quickRow({
        icon: $r('app.media.send'),
        title: t($r('app.string.at_chat_start_task')),
        desc: t($r('app.string.at_home_qc_task_desc')),
        badge: '',
        onTap: (): void => {
          this.onNewTask();
        }
      })
      this.quickRow({
        icon: $r('app.media.message_circle'),
        title: t($r('app.string.at_home_qc_chat')),
        desc: quickChatDescOf(this.unreadTotal),
        badge: quickChatBadgeOf(this.unreadTotal),
        onTap: (): void => {
          this.onChat();
        }
      })
      this.quickRow({
        icon: $r('app.media.magnifyingglass'),
        title: t($r('app.string.at_home_qc_search')),
        desc: t($r('app.string.at_home_qc_search_desc')),
        badge: '',
        onTap: (): void => {
          this.onSearch();
        }
      })
      this.quickRow({
        icon: $r('app.media.bell'),
        title: t($r('app.string.at_home_qc_inbox')),
        desc: t($r('app.string.at_home_qc_inbox_desc')),
        badge: quickInboxBadgeOf(this.inboxPending),
        onTap: (): void => {
          this.onInbox();
        }
      })
      this.quickRow({
        icon: $r('app.media.gear'),
        title: t($r('app.string.at_home_qc_settings')),
        desc: t($r('app.string.at_home_qc_settings_desc')),
        badge: '',
        onTap: (): void => {
          this.onSettings();
        }
      })
    }
    .width('100%')
  }
}
