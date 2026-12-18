/*
 * 通知中心 · 标题栏 / 工具条 / 未连接卡（自 pages/NotificationCenterPage.ets 拆出；行为保持）。
 *   - NotifTitleBar：沉浸标题文字（平台托管背景/返回键；左留 80vp，与旧页逐字节同源）；
 *   - NotifFilterStrip：标题栏底部工具条（可展开搜索条 + 分类分段器；@Link 接页面 query/category）；
 *   - NotifTopBar：内容区工具条（弱网缓存标记 + 刷新；缓存标记派生走 notifCore.showCacheStampOf）；
 *   - NotifUnconnectedCard：未连接提示卡（去主页 → requestTab(0)）。
 *
 * 状态同步：查询串与分类经 @Link 双向绑定（与页面壳 @State 同源）；其余值经 @Prop；
 * 刷新动作回调上抛。不跨组件按值传 @Builder 参数。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { SegChips } from '../workbench/SegChips';
import { ExpandableSearchBar } from '../common/ExpandableSearchBar';
import { GlassCard } from '../GlassCard';
import { requestTab } from '../../services/AppEvents';
import {
  CATS,
  catIndexOf,
  hhmmOf,
  showCacheStampOf
} from '../../services/notifications/notifCore';

// 分段器标签（SegChips 内容定宽 + 横向滚动：6 段在窄屏工具条内可读）
const CAT_SEG_LABELS: Resource[] = [
  $r('app.string.common_all'),
  $r('app.string.at_notify_seg_attn'),
  $r('app.string.at_notify_seg_appr'),
  $r('app.string.at_notify_seg_invites'),
  $r('app.string.at_notify_seg_wf'),
  $r('app.string.at_notify_seg_mentions')
];

@Component
export struct NotifTitleBar {
  aboutToAppear(): void {
  }

  build() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(t($r('app.string.at_inbox_title')))
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(56)
    .padding({ left: 80, right: 16 })
    .alignItems(VerticalAlign.Center)
  }
}

@Component
export struct NotifFilterStrip {
  aboutToAppear(): void {
  }

  @Link query: string;
  @Link category: string;
  @Prop isDark: boolean = false;

  build() {
    Column({ space: 6 }) {
      ExpandableSearchBar({
        query: this.query,
        placeholder: $r('app.string.at_notify_search_ph'),
        inputId: 'notify_search',
        isDark: this.isDark
      })

      // 搜索框下方的分类行：入场/退场淡入 + 位移（component-animation 参考：
      // TransitionEffect.OPACITY.combine(translate)，非对称 —— 进有位移、出只淡出）
      Column() {
      SegChips({
        labels: CAT_SEG_LABELS,
        selectedIndex: catIndexOf(this.category),
        isDark: this.isDark,
        minChipWidth: 68,
        onPick: (i: number): void => {
          this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, (): void => {
            this.category = CATS[i];
          });
        }
      })
      }
      .width('100%')
      .transition(TransitionEffect.asymmetric(
        TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: -6 }))
          .animation({ duration: 220, curve: Curve.EaseOut }),
        TransitionEffect.OPACITY.animation({ duration: 160, curve: Curve.EaseIn })))
    }
    .width('100%')
    .height(94)
    .padding({ left: 16, right: 16, top: 4, bottom: 4 })
    .justifyContent(FlexAlign.Center)
  }
}

@Component
export struct NotifTopBar {
  aboutToAppear(): void {
  }

  @Prop isDark: boolean = false;
  @Prop cacheTs: number = 0;
  @Prop mentionsError: string = '';
  @Prop approvalsError: string = '';
  @Prop attentionError: string = '';
  onRefresh: () => void = (): void => {};

  build() {
    // 内容区工具条（随内容滚动）：弱网缓存标记 + 刷新；页标题已归平台标题栏
    Row() {
      if (showCacheStampOf(this.cacheTs, this.mentionsError, this.approvalsError, this.attentionError)) {
        Text(tf($r('app.string.at_notify_cached'), hhmmOf(this.cacheTs)))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ left: 8 })
      }
      Blank()
      // 图标动作按钮（刷新）：瞬时动作 → 真按钮（带按压态）；口径同旧页 iconBtn
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Image($r('app.media.refresh_cw'))
          .width(16)
          .height(16)
          .fillColor(accentColor(this.isDark))
      }
      .width(34)
      .height(34)
      .padding(0)
      .borderRadius(10)
      .backgroundColor($r('app.color.card_bg'))
      .enabled(true)
      .onClick((): void => {
        this.onRefresh();
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: UiTokens.pageHMargin + 4, right: UiTokens.pageHMargin + 4, top: 4 })
  }
}

// 未连接提示卡
@Component
export struct NotifUnconnectedCard {
  aboutToAppear(): void {
  }

  @Prop isDark: boolean = false;

  build() {
    GlassCard({ gapTop: 48 }) {
      Column({ space: 10 }) {
        Image($r('app.media.bell'))
          .width(40)
          .height(40)
          .fillColor($r('app.color.text_tertiary'))
        Text(t($r('app.string.at_inbox_unconnected_title')))
          .fontSize(UiTokens.fsTitle)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
        Text(t($r('app.string.at_inbox_unconnected_hint')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .textAlign(TextAlign.Center)
        // 去主页为瞬时动作 → 真按钮（带按压态）
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.at_inbox_goto_home')))
            .fontColor(Color.White)
            .fontSize(UiTokens.fsBody)
        }
        .width(160)
        .height(42)
        .margin({ top: 6 })
        .padding(0)
        .borderRadius(10)
        .backgroundColor(accentColor(this.isDark))
        .onClick((): void => {
          requestTab(0);
        })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
    }
  }
}
