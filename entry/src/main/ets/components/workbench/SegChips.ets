/*
 * Horizontally scrollable segmented chips.
 *
 * The fixed-width segmented control squeezes five or six Chinese labels into equal
 * slices, which clips the text. These chips size themselves to their content and
 * scroll horizontally instead, so a long label stays readable and the row still
 * fits on a phone.
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { t } from '../../services/I18n';

@Component
export struct SegChips {
  @Prop labels: Resource[] = [];
  @Prop selectedIndex: number = 0;
  @Prop isDark: boolean = false;
  @Prop minChipWidth: number = 72;
  onPick: (index: number) => void = (index: number): void => {
    void index;
  };

  build() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.labels, (label: Resource, idx: number) => {
          Text(t(label))
            .fontSize(UiTokens.fsCaption)
            .fontWeight(this.selectedIndex === idx ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.selectedIndex === idx
              ? Color.White : $r('app.color.text_primary_strong'))
            .maxLines(1)
            .padding({ left: 14, right: 14, top: 8, bottom: 8 })
            .constraintSize({ minWidth: this.minChipWidth })
            .textAlign(TextAlign.Center)
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor(this.selectedIndex === idx
              ? accentColor(this.isDark) : $r('app.color.card_bg'))
            // 选中态切換：背景/字色由 animateTo 补间，选中项轻微放大（scale 1 -> 1.04）
            .scale({
              x: this.selectedIndex === idx ? 1.04 : 1,
              y: this.selectedIndex === idx ? 1.04 : 1
            })
            .animation({ duration: 200, curve: Curve.EaseOut })
            .onClick((): void => {
              this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, (): void => {
                this.onPick(idx);
              });
            })
        }, (label: Resource, idx: number) => `${idx}-${(label as Resource).id}`)
      }
      .padding({ left: 1, right: 1 })
    }
    .width('100%')
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .align(Alignment.Start)
  }
}
