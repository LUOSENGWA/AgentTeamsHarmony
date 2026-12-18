/*
 * Manager 详情 · 头部块 + 非 L1 警告卡（自 components/team/TeamManagerPane.ets 的
 * headerBlock/warnCard 行为保持拆出）。
 *
 * 状态同步：manager/managerName/l1 经 @Prop 传入（壳为唯一 @State 事实源）；纯展示无动作。
 * 显示名/状态点/状态词/运行时走 services/team-manager/managerCore；样式与旧 headerBlock/warnCard 同源。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { ManagerInfo } from '../../services/AtTeam';
import { phaseColor, runtimeLabel } from '../team/TeamHelpers';
import {
  managerHeaderNameOf,
  managerRuntimeOf,
  managerStateDotOf,
  managerStateTextOf
} from '../../services/team-manager/managerCore';

@Component
export struct ManagerHeader {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop manager: ManagerInfo | null = null;
  @Prop managerName: string = '';
  @Prop l1: boolean = false;
  @Prop isDark: boolean = false;

  private headerName(): string {
    return managerHeaderNameOf(this.manager, this.managerName);
  }

  private stateDot(): string {
    return managerStateDotOf(this.manager);
  }

  private stateText(): string {
    return managerStateTextOf(this.manager);
  }

  private runtime(): string {
    return managerRuntimeOf(this.manager);
  }

  build() {
    Column() {
      Row() {
        Stack() {
          Circle()
            .width(40)
            .height(40)
            .fill($r('app.color.card_bg'))
          Text('M')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_secondary'))
        }
        .width(40)
        .height(40)
        Column() {
          Row() {
            Text(this.headerName())
              .fontSize(UiTokens.fsBody)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary_strong'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(t($r('app.string.at_team_section_managers')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .backgroundColor($r('app.color.card_bg'))
              .borderRadius(UiTokens.chipRadius)
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .margin({ left: 6 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          Row() {
            Circle()
              .width(8)
              .height(8)
              .fill(phaseColor(this.stateDot()))
            Text(this.stateText())
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: 5 })
            Text(runtimeLabel(this.runtime()))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ left: 8 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .margin({ top: 3 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 10 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding(UiTokens.cardPad)
      .borderRadius(UiTokens.cardRadius)
      .backgroundColor($r('app.color.card_surface'))

      if (!this.l1) {
        Row() {
          Image($r('app.media.triangle_alert'))
            .width(16)
            .height(16)
            .fillColor($r('app.color.status_warning'))
            .flexShrink(0)
          Text(t($r('app.string.at_mgr_l2_warn')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_warning'))
            .layoutWeight(1)
            .wordBreak(WordBreak.BREAK_ALL)
            .margin({ left: 8 })
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .padding(UiTokens.cardPad)
        .borderRadius(UiTokens.cardRadius)
        .backgroundColor($r('app.color.warning_bg'))
        .margin({ top: UiTokens.cardVGap })
      }
    }
    .width('100%')
  }
}
