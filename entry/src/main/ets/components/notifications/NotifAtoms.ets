/*
 * 通知中心 · 基础展示原子（自 pages/NotificationCenterPage.ets 拆出）。
 * 分区标题行 / 错误行 / 空态文案 / 骨架行 / 未读角点 / 待处理与已答 kind chip / 待审批入口条。
 *
 * 纯展示：值经 @Prop 由分区组件传入（父状态变化 → @Prop 同步 → 本组件重绘）；
 * 无状态切换逻辑，动作随各自组件（入口条直接 requestTab(0)，与旧页一致）。
 *
 * 注：各组件保留 aboutToAppear 生命周期入口（当前无本地初始化）：仅 @Prop 的组件会被
 * codelinter avoid-overusing-custom-component-check 建议改 @Builder，而本仓跨组件按值传
 * @Builder 参数曾导致刷新事故（决策：用 @Component + @Prop 作状态同步单位）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { requestTab } from '../../services/AppEvents';
import {
  historyKindBgColor,
  historyKindBorderColor,
  historyKindLabelResource,
  historyKindTextColor,
  pendingKindBgColor,
  pendingKindBorderColor,
  pendingKindLabelResource,
  pendingKindTextColor
} from '../../services/notifications/notifText';

// 分区标题行（图标 + 标题 + 描述；插件分区头 1:1：图标 t.text / 标题 13/700 / 描述 11 次级色）
@Component
export struct NotifSectionHeader {
  aboutToAppear(): void {
  }

  // 图标由各分区传入（默认 null 不渲染；不占用任何 $r 资源引用，保持拆分前后资源多重集一致）
  icon: Resource | null = null;
  @Prop title: string = '';
  @Prop hint: string = '';

  build() {
    Row() {
      if (this.icon !== null) {
        Image(this.icon as Resource)
          .width(13)
          .height(13)
          .fillColor($r('app.color.text_primary_strong'))
      }
      Text(this.title)
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary_strong'))
        .margin({ left: 6 })
      Text(this.hint)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .layoutWeight(1)
        .margin({ left: 6 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 14 })
  }
}

// 加载失败行：muted = 插件分区错误口径（12 次级色，非红）；红色仅待处理区（无插件对应项，
// 保留告警语义）
@Component
export struct NotifErrorRow {
  aboutToAppear(): void {
  }

  @Prop msg: string = '';
  @Prop muted: boolean = false;

  build() {
    Row() {
      Image($r('app.media.triangle_alert'))
        .width(12)
        .height(12)
        .fillColor(this.muted ? $r('app.color.text_secondary') : $r('app.color.status_error'))
      Text(this.msg)
        .fontSize(UiTokens.fsCaption)
        .fontColor(this.muted ? $r('app.color.text_secondary') : $r('app.color.status_error'))
        .layoutWeight(1)
        .margin({ left: 6 })
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: UiTokens.pageHMargin + 4, right: UiTokens.pageHMargin + 4, top: 8 })
  }
}

@Component
export struct NotifEmptyText {
  aboutToAppear(): void {
  }

  @Prop msg: string = '';

  build() {
    Text(this.msg)
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_secondary'))
      .padding({ left: UiTokens.pageHMargin + 4, right: UiTokens.pageHMargin + 4, top: 4, bottom: 4 })
  }
}

@Component
export struct NotifSkeletonRow {
  aboutToAppear(): void {
  }

  build() {
    Column({ space: 8 }) {
      Row()
        .width('70%')
        .height(12)
        .borderRadius(6)
        .backgroundColor($r('app.color.card_surface'))
      Row()
        .width('45%')
        .height(12)
        .borderRadius(6)
        .backgroundColor($r('app.color.card_surface'))
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_glass'))
    .margin({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 8 })
  }
}

// 未读角点（已读态派生；行标题左缘）
@Component
export struct NotifUnreadDot {
  aboutToAppear(): void {
  }

  @Prop isDark: boolean = false;

  build() {
    Circle()
      .width(7)
      .height(7)
      .fill(accentColor(this.isDark))
      .margin({ right: 6 })
  }
}

// 待处理区 kind Tag（插件 PendingPanel：intervention 橙 / approval 蓝 / interrupt 火山红 / @你 紫）
@Component
export struct NotifPendingKindChip {
  aboutToAppear(): void {
  }

  @Prop kind: string = '';

  build() {
    Text(t(pendingKindLabelResource(this.kind)))
      .fontSize(UiTokens.fsChip)
      .fontWeight(FontWeight.Medium)
      .fontColor(pendingKindTextColor(this.kind))
      .backgroundColor(pendingKindBgColor(this.kind))
      .border({ width: 1, color: pendingKindBorderColor(this.kind) })
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 7, right: 7, top: 2, bottom: 2 })
      .flexShrink(0)
  }
}

// 已答历史 kind Tag（插件 AttentionHistoryList KIND_META：approval 橙 / escalation 红 /
// decision 蓝 / other 中性）
@Component
export struct NotifHistoryKindChip {
  aboutToAppear(): void {
  }

  @Prop kind: string = '';

  build() {
    Text(t(historyKindLabelResource(this.kind)))
      .fontSize(UiTokens.fsChip)
      .fontWeight(FontWeight.Medium)
      .fontColor(historyKindTextColor(this.kind))
      .backgroundColor(historyKindBgColor(this.kind))
      .border({ width: 1, color: historyKindBorderColor(this.kind) })
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 7, right: 7, top: 2, bottom: 2 })
      .flexShrink(0)
  }
}

// 待审批入口条（插件 appr entry 1:1：accent40 边 + accent8 底 / r10 / p10·14 /
// 图标 t.text / 文案 13/600 accent；点 → 首页审批卡）
@Component
export struct NotifApprEntry {
  aboutToAppear(): void {
  }

  @Prop count: number = 0;
  @Prop isDark: boolean = false;

  build() {
    Column() {
      Row() {
        Image($r('app.media.shield_check'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_primary_strong'))
        Text(tf($r('app.string.at_inbox_appr_entry'), this.count))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor(accentColor(this.isDark))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 8 })
        Text(`${t($r('app.string.at_inbox_appr_goto'))} ▸`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .backgroundColor($r('app.color.accent_soft_bg'))
    .border({ width: 1, color: $r('app.color.accent_soft_border') })
    .borderRadius(10)
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .margin({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 12 })
    .onClick((): void => {
      requestTab(0);
    })
  }
}
