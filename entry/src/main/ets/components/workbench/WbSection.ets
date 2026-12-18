/*
 * Collapsible section card for the workbench pages.
 *
 * Mirrors the web workbench pattern: a card whose header can be collapsed, with a
 * title, an optional summary, an optional trailing action and a chevron indicating
 * the current state. The body is supplied by the caller through a single
 * @BuilderParam so that each page keeps its own content and this component only
 * owns the chrome (padding, radius, surface, header interaction).
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';

@Component
export struct WbSection {
  @Prop title: string = '';
  @Prop summary: string = '';
  @Prop trailingText: string = '';
  @Prop expanded: boolean = true;
  @Prop isDark: boolean = false;
  @BuilderParam content: () => void = this.emptyContent;
  onToggle: () => void = (): void => {};
  onTrailingTap: () => void = (): void => {};

  @Builder
  emptyContent(): void {
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        Text(this.title)
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
        if (this.summary.length > 0) {
          Text(this.summary)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Blank()
        } else {
          Blank()
        }
        if (this.trailingText.length > 0) {
          Text(this.trailingText)
            .fontSize(UiTokens.fsCaption)
            .fontColor(accentColor(this.isDark))
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor($r('app.color.card_glass'))
            .onClick((): void => {
              this.onTrailingTap();
            })
        }
        Text(this.expanded ? '▾' : '▸')
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width(16)
          .textAlign(TextAlign.Center)
      }
      .width('100%')
      .height(40)
      .onClick((): void => {
        this.onToggle();
      })

      if (this.expanded) {
        this.content()
      }
    }
    .width('100%')
    .padding({
      left: UiTokens.cardPad,
      right: UiTokens.cardPad,
      top: 2,
      bottom: this.expanded ? UiTokens.cardPad : 2
    })
    .backgroundColor($r('app.color.card_glass'))
    .borderRadius(UiTokens.cardRadius)
  }
}
