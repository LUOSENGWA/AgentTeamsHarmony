/*
 * 首页 · 产物卡（自 components/HomePane.ets 行为保持拆出）。
 *
 * 状态同步：artifacts 经 @Prop 传入（延迟 4s 首拉 + 30s 轮询仍由页面壳负责）；
 * 最新一条判定走 homeCore.latestArtifactOf，名称/副题走 homeText（空名回退「图片」键）。
 * 整卡点按回调上抛 → 页面壳 openDetail('artifacts')（直达团队产物页，不经工作台 hub 绕行）。
 */
import { Artifact } from '../../services/AtData';
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { GlassCard } from '../GlassCard';
import { latestArtifactOf } from '../../services/home/homeCore';
import { latestArtifactNameOf, latestArtifactSubOf } from '../../services/home/homeText';

@Component
export struct HomeArtifactsCard {
  aboutToAppear(): void {
  }

  @Prop artifacts: Artifact[] = [];
  onOpen: () => void = (): void => {};

  build() {
    // 整卡点按 = 直达团队产物页（Web 首页卡同款；不经工作台 hub 绕行）
    GlassCard({
      gapTop: 12,
      onTap: (): void => {
        this.onOpen();
      }
    }) {
      Row() {
        Image($r('app.media.boxes'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_tertiary'))
        Text(t($r('app.string.at_home_artifacts')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 6 })
        Blank()
        Image($r('app.media.chevron_right'))
          .width(14)
          .height(14)
          .fillColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      Text(tf($r('app.string.at_home_artifact_count'), this.artifacts.length))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 6 })
      if (latestArtifactOf(this.artifacts) !== null) {
        Column() {
          Text(latestArtifactNameOf(this.artifacts))
            .fontSize(UiTokens.fsCaption)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(latestArtifactSubOf(this.artifacts))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 8, right: 8, top: 6, bottom: 6 })
        .margin({ top: 10 })
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
      }
    }
  }
}
