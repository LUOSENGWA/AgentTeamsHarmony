/*
 * 集群管理域共用卡片（对齐工作台插件 manage/ClusterSection.tsx 入口卡 +
 * components/ClusterMetaCard.tsx / components/OpsPanel.tsx 的统计卡）：
 *   - OpsStatCard：统计卡（label 11 + value 13/600 + 可选副标 10），
 *     版本卡（AgentTeams/Higress）与控制器卡五格共用；
 *   - OpsEntryCard：入口卡（图标 16 + 标题 13/600 + 副题 11 单行 + 右 ›），
 *     日志 / 审计 / 运行时批量升级三入口共用。
 * 命中区 ≥44vp（插件 cardStyle minHeight 44）；卡面 1px line 边框 + card_bg
 * 底（与管理域卡片同口径，对齐插件 1px border + cardBg）。
 */
import { UiTokens } from '../../theme/UiTokens';

@Component
export struct OpsStatCard {
  @Prop label: string = '';
  @Prop value: string = '';
  @Prop sub: string = '';

  build() {
    Column() {
      Text(this.label)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      Row() {
        Text(this.value.length > 0 ? this.value : '—')
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.sub.length > 0) {
          Text(this.sub)
            .fontSize(10)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: '55%' })
            .margin({ left: 6 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 4 })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding({ top: 10, right: 12, bottom: 10, left: 12 })
    .backgroundColor($r('app.color.card_bg'))
    .border({ width: 1, color: $r('app.color.line') })
    .borderRadius(8)
  }
}

@Component
export struct OpsEntryCard {
  @Prop icon: Resource = $r('app.media.activity');
  @Prop title: string = '';
  @Prop sub: string = '';
  @Prop a11y: string = '';
  onTap: () => void = (): void => {};

  build() {
    Row({ space: 10 }) {
      Image(this.icon)
        .width(16)
        .height(16)
        .fillColor($r('app.color.text_secondary'))
        .flexShrink(0)
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (this.sub.length > 0) {
          Text(this.sub)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text('›')
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_secondary'))
        .flexShrink(0)
    }
    .width('100%')
    .constraintSize({ minHeight: 44 })
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(8)
    .border({ width: 1, color: $r('app.color.line') })
    .backgroundColor($r('app.color.card_bg'))
    .accessibilityText(this.a11y.length > 0 ? this.a11y : this.title)
    .onClick((): void => {
      this.onTap();
    })
  }
}
