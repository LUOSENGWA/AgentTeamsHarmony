/*
 * 技能页 · ① 技能上传卡（对齐 Web components/SkillCenter.tsx 的「① 技能上传」）：
 * 已删只读技能目录卡（与矩阵重复），插件该卡只剩两个入口按钮；
 * 目录数据层仍由壳拉取，供矩阵列/来源标签/详情弹窗消费。
 * sourceChip 为独立 @Builder，供本卡与矩阵卡、详情半模态共享
 * （颜色对齐 Web Tag：builtin=蓝、其余=紫）。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';

@Builder
export function sourceChip(value: string) {
  Text(value)
    .fontSize(UiTokens.fsChip)
    .fontColor(value === 'builtin' ? $r('app.color.stat_running') : $r('app.color.wf_purple'))
    .backgroundColor($r('app.color.card_bg'))
    .borderRadius(UiTokens.chipRadius)
    .padding({ left: 6, right: 6, top: 1, bottom: 1 })
    .maxLines(1)
    .constraintSize({ maxWidth: 72 })
    .textOverflow({ overflow: TextOverflow.Ellipsis })
}

@Component
export struct SkillsCatalogCard {
  @Prop isDark: boolean = false;
  onOpenUpload: (mode: string) => void = (): void => {};

  build() {
    Column() {
      Text(t($r('app.string.at_skills_upload_card_title')))
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Row() {
        // 上传/新建为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.at_skills_upload_zip')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_primary_strong'))
        }
        .height(32)
        .padding({ left: 12, right: 12 })
        .borderRadius(16)
        .backgroundColor($r('app.color.card_bg'))
        .onClick((): void => {
          this.onOpenUpload('zip');
        })
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.at_skills_new_skill')))
            .fontSize(UiTokens.fsChip)
            .fontColor(accentColor(this.isDark))
        }
        .height(32)
        .padding({ left: 12, right: 12 })
        .borderRadius(16)
        .border({ width: 1, color: accentColor(this.isDark) })
        .backgroundColor(Color.Transparent)
        .margin({ left: 8 })
        .onClick((): void => {
          this.onOpenUpload('new');
        })
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: 16 })
  }
}
