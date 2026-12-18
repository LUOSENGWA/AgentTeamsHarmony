/*
 * Worker 详情 · 资源卡网格（运行配置 / Coding CLI / 工作区文件 / 插件 / 环境变量 / LLM 调优 /
 * 运行时升级 / 资源管理；自 TeamWorkerDetail.ets 行为保持拆出）。
 *
 * 出卡门控与顺序走 services/worker-detail/workerDetailText.resCardsOf（cfg → cli → wfiles → plugins
 * → env → llm → upgrade → res；qwenpawOnly 卡 gated 隐藏；cfg 非 qwenpaw 由 surfaceReady 驱动；
 * env 仅显式 false 隐藏）。gated/envHidden 由页面壳判定后经 @Prop 传入，探针结果三项同为 @Prop。
 * 点卡回调上抛 → 页面壳 openResCard(id)（窗口级大弹窗 openCustomDialog 栅栏仍在页面壳）。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { ResCardDef, resCardsOf } from '../../services/worker-detail/workerDetailText';

@Component
export struct WorkerDetailResourceCards {
  aboutToAppear(): void {
  }

  @Prop gated: boolean = false;
  @Prop envHidden: boolean = false;
  @Prop surfaceReady: boolean = false;
  @Prop wfilesSupported: boolean = false;
  @Prop pluginsSupported: boolean = false;
  onOpen: (id: string) => void = (): void => {};

  private resCardList(): ResCardDef[] {
    return resCardsOf(this.gated, this.surfaceReady, this.wfilesSupported,
      this.pluginsSupported, this.envHidden);
  }

  build() {
    Column() {
      Text(t($r('app.string.at_team_resource_cards')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 14, bottom: 4 })
      ForEach(this.resCardList(), (c: ResCardDef) => {
        Column() {
          Row() {
            Text(c.title)
              .fontSize(UiTokens.fsBody)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary_strong'))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Image($r('app.media.chevron_right'))
              .width(14)
              .height(14)
              .fillColor($r('app.color.text_tertiary'))
              .margin({ left: 6 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          Text(c.desc)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ top: 2 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .borderRadius(UiTokens.cardRadius)
        .backgroundColor($r('app.color.card_surface'))
        .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
        .margin({ bottom: 6 })
        .onClick((): void => {
          this.onOpen(c.id);
        })
      }, (c: ResCardDef) => `res:${c.id}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
