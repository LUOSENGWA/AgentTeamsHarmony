/*
 * 首页 · 集群负载卡（仅 SGLang 启用时显示；自 components/HomePane.ets 行为保持拆出）。
 *
 * 状态同步：sg / sgLocalAt 经 @Prop 传入（1s/5s 自适应轮询与降频状态机仍由页面壳负责）；
 * rank 状态文案/色走 homeText（0 空闲/1 排队/2 运行中）。
 * 整卡点按回调上抛 → 页面壳 openDetail('ops')（直达运维页，不经工作台 hub 绕行）。
 */
import { LengthMetrics } from '@kit.ArkUI';
import { SglangLoads, SglangRank } from '../../services/AtData';
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { GlassCard } from '../GlassCard';
import { sgStateColorOf, sgStateTextOf } from '../../services/home/homeText';

@Component
export struct HomeSglangCard {
  aboutToAppear(): void {
  }

  @Prop sg: SglangLoads | null = null;
  @Prop sgLocalAt: number = 0;
  onOpen: () => void = (): void => {};

  // 集群负载卡（每 rank 一个芯片）
  @Builder
  sgRankChip(r: SglangRank) {
    Column() {
      Row() {
        Text(`DP ${r.dpRank}`)
          .fontSize(UiTokens.fsChip)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
        Text(sgStateTextOf(r))
          .fontSize(10)
          .fontColor(Color.White)
          .backgroundColor(sgStateColorOf(r))
          .borderRadius(4)
          .padding({ left: 5, right: 5, top: 0, bottom: 1 })
          .margin({ left: 6 })
      }
      .width('100%')
      Text(tf($r('app.string.at_home_sg_rw'), r.numRunningReqs, r.numWaitingReqs))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 2 })
      Text(`${t($r('app.string.at_home_sg_throughput'))} ${r.genThroughput > 0 ? `${Math.round(r.genThroughput)} tok/s` : '—'}`)
        .fontSize(10)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 1 })
    }
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .borderRadius(8)
    .border({ width: 1, color: $r('app.color.line') })
    .backgroundColor($r('app.color.card_bg'))
  }

  build() {
    // 整卡点按 = 直达运维页（Web 首页卡同款；不经工作台 hub 绕行）
    GlassCard({
      gapTop: 12,
      onTap: (): void => {
        this.onOpen();
      }
    }) {
      Row() {
        Text(t($r('app.string.at_home_sg')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
        if (this.sg !== null) {
          // 每收到一帧负载重挂载一次 → 进场动画重放（"正在刷新"可感知信号，Web 同款）
          ForEach([this.sgLocalAt], (k: number) => {
            Circle()
              .width(8)
              .height(8)
              .fill($r('app.color.status_success'))
              .transition(TransitionEffect.OPACITY
                .animation({ duration: 900, curve: Curve.EaseOut }))
          }, (k: number): string => `sg-${k}`)
        }
        Blank()
        Image($r('app.media.chevron_right'))
          .width(14)
          .height(14)
          .fillColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      if (this.sg === null) {
        Text(t($r('app.string.at_home_sg_empty')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 6 })
      } else {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(16), cross: LengthMetrics.vp(16) } }) {
          ForEach(this.sg.ranks, (r: SglangRank) => {
            this.sgRankChip(r)
          }, (r: SglangRank): string => `dp-${r.dpRank}`)
        }
        .width('100%')
        .margin({ top: 8 })
        Text(t($r('app.string.at_home_sg_auto')))
          .fontSize(10)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 4 })
      }
    }
  }
}
