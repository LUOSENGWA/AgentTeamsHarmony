/*
 * 团队页状态横幅组（拆分自 TeamPage）：
 * 撤销横幅 / 未连接 / room-fallback 警示 / 结构树错误 / 结构树加载 /
 * 管理面加载 / 管理面失败卡（连续 ≥2 次取数失败 + 重试）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';

// 删队 6s 撤销横幅
@Component
export struct TeamUndoBanner {
  @Prop name: string = '';
  onUndo: () => void = (): void => {};

  build() {
    Row() {
      Text(tf($r('app.string.at_team_team_deleted'), this.name))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      // 撤销为瞬时动作 → Row+onClick（不挂 Toggle 内部开关态；44vp）
      Row() {
        Text(t($r('app.string.at_team_undo')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
      }
      .height(44)
      .padding({ left: 14, right: 14 })
      .borderRadius(22)
      .backgroundColor($r('app.color.danger_bg'))
      .onClick((): void => {
        this.onUndo();
      })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 8, bottom: 8 })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.warning_bg'))
    .margin({ top: 10 })
    .alignItems(VerticalAlign.Center)
  }
}

// 未连接任何 Controller
@Component
export struct TeamNoConnView {
  build() {
    Text(t($r('app.string.at_team_no_conn')))
      .fontSize(UiTokens.fsSecondary)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .textAlign(TextAlign.Center)
      .padding({ top: 48 })
  }
}

// room-fallback 警示（团队数据未接通、仅房间聚合）
@Component
export struct TeamFallbackBanner {
  build() {
    Column() {
      Text(t($r('app.string.at_team_fallback_title')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.status_warning'))
      Text(t($r('app.string.at_team_fallback_desc')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 6 })
        .lineHeight(18)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 16, right: 16, top: UiTokens.cardPad, bottom: UiTokens.cardPad })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.warning_bg'))
    .margin({ top: 8 })
  }
}

// 结构树拉取错误行（非静默失败才显）
@Component
export struct TeamTreeErrorView {
  @Prop message: string = '';

  build() {
    Text(this.message)
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.status_error'))
      .width('100%')
      .margin({ top: 8 })
      .wordBreak(WordBreak.BREAK_ALL)
  }
}

// 结构树加载中
@Component
export struct TeamTreeLoadingView {
  build() {
    Text(t($r('app.string.common_loading')))
      .fontSize(UiTokens.fsSecondary)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .textAlign(TextAlign.Center)
      .padding({ top: 24 })
  }
}

// 管理面加载中（首次且有 token）
@Component
export struct TeamAdminLoadingView {
  build() {
    Text(t($r('app.string.at_team_admin_loading')))
      .fontSize(UiTokens.fsSecondary)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .textAlign(TextAlign.Center)
      .padding({ top: 16 })
  }
}

// 管理面失败卡（连续 ≥2 次取数失败 + 重试）
@Component
export struct TeamAdminFailCard {
  @Prop failCount: number = 0;
  onRetry: () => void = (): void => {};

  build() {
    Column() {
      Text(tf($r('app.string.at_team_admin_fail'), this.failCount))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.status_error'))
      Text(t($r('app.string.at_team_admin_fail_desc')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 6 })
        .lineHeight(18)
      // 重试为瞬时动作 → Row+onClick（不挂 Toggle 内部开关态；44vp）
      Row() {
        Text(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsChip)
          .fontColor(Color.White)
      }
      .height(44)
      .padding({ left: 14, right: 14 })
      .borderRadius(22)
      .backgroundColor($r('app.color.status_error'))
      .margin({ top: 10 })
      .onClick((): void => {
        this.onRetry();
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.danger_bg'))
    .margin({ top: 8 })
  }
}
