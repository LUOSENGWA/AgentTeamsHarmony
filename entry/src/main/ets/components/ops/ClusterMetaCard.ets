/*
 * 控制器卡（对齐工作台插件 manage/ClusterMetaCard.tsx）：集群管理概览顶部
 * 「控制器」块 —— 部署模式 / Workers / Teams / Humans / Controller 版本 五格。
 *
 * 取数与 OpsPage「集群状态」共用同一次 /status（插件走域层 60s 缓存；本页
 * 仅进页 + 手动刷新取数，不额外发请求、也不会比 60s 缓存陈旧）。
 * `/status` 401/403 = 当前身份不可见控制器视图 → 整卡隐藏（不报错、不占位）；
 * 其余失败仅让对应格显「—」。Controller 版本 "dev" = 镜像未注入 build version，
 * 显式标注「dev（镜像未注入版本）」。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { OpsStatCard } from './OpsCards';

@Component
export struct ClusterMetaCard {
  @Prop hidden: boolean = false;
  @Prop loading: boolean = false;
  @Prop wide: boolean = false;
  @Prop kubeMode: string = '—';
  @Prop workers: string = '—';
  @Prop teams: string = '—';
  @Prop humans: string = '—';
  @Prop controllerVersion: string = '—';
  @Prop devNote: string = '';

  build() {
    Column() {
      if (!this.hidden) {
        Column({ space: 8 }) {
          Row({ space: 8 }) {
            Text(t($r('app.string.at_ops_meta_title')))
              .fontSize(UiTokens.fsBody)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary_strong'))
            Text(t($r('app.string.at_ops_meta_hint')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (this.loading) {
            Text(t($r('app.string.common_loading')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ top: 12, bottom: 12 })
          } else {
            Grid() {
              GridItem() {
                OpsStatCard({ label: t($r('app.string.at_ops_meta_mode')), value: this.kubeMode })
              }
              GridItem() {
                OpsStatCard({ label: t($r('app.string.at_ops_meta_workers')), value: this.workers })
              }
              GridItem() {
                OpsStatCard({ label: t($r('app.string.at_ops_meta_teams')), value: this.teams })
              }
              GridItem() {
                OpsStatCard({ label: t($r('app.string.at_ops_meta_humans')), value: this.humans })
              }
              GridItem() {
                OpsStatCard({
                  label: t($r('app.string.at_ops_meta_controller')),
                  value: this.controllerVersion,
                  sub: this.devNote
                })
              }
            }
            // 宽屏五格一行（插件 repeat(auto-fill, minmax(120px,1fr)) 在 ≥950vp 恒排满五列）
            .columnsTemplate(this.wide ? '1fr 1fr 1fr 1fr 1fr' : '1fr 1fr')
            .rowsGap(10)
            .columnsGap(10)
            .width('100%')
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .margin({ bottom: UiTokens.cardVGap })
      }
    }
    .width('100%')
  }
}
