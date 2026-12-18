/*
 * Manager 详情 · 状态卡 + L1 生命周期行（自 components/team/TeamManagerPane.ets 的
 * statusCard/lifecycleRow/kvRow 行为保持拆出）。
 *
 * 约束保留：kvRow 仍是「单参数对象字面量」@Builder（KvRowParams）——按引用传递，
 * 异步 @Prop manager 到达后行内容可刷新；不得回退为按值传状态。cfgField/configCard 同口径
 * 在 ManagerConfigSection 内保留。
 * 状态同步：manager/l1/isDark/acting 经 @Prop；唤醒/休眠/重启回调上抛（壳执行写请求 +
 * 重启确认框栅栏 + 代际门 + toast）。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { ManagerInfo } from '../../services/AtTeam';
import { managerSleepingOf } from '../../services/team-manager/managerCore';
import { runtimeLabel } from '../team/TeamHelpers';

// 状态卡键值行 @Builder 入参：单参数对象字面量 = 按引用传递，异步 @Prop manager
// 到达后行内容可刷新（官方《@Builder装饰器：自定义构建函数》「按引用传递参数」口径：
// 按值传参不随状态刷新；单参对象字面量按引用传递才刷新；仓内先例
// TeamHelpers.WorkerBadgeParams / workerLifecycleBadges）。
class KvRowParams {
  label: string = '';
  value: string = '';
}

@Component
export struct ManagerStatusCard {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop manager: ManagerInfo | null = null;
  @Prop l1: boolean = false;
  @Prop isDark: boolean = false;
  @Prop acting: string = '';

  // 动作回调上抛（壳执行 doState / 重启确认框）
  onState: (target: string) => void = (_target: string): void => {};
  onRestart: () => void = (): void => {};

  private sleeping(): boolean {
    return managerSleepingOf(this.manager);
  }

  @Builder
  kvRow(params: KvRowParams) {
    Row() {
      Text(params.label)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width(84)
        .flexShrink(0)
      Text(params.value.length > 0 ? params.value : '–')
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ top: 6 })
  }

  @Builder
  lifecycleRow() {
    Row({ space: 8 }) {
      if (this.sleeping()) {
        Row() {
          Text(t($r('app.string.at_mgr_wake')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor(Color.White)
        }
        .height(40)
        .padding({ left: 16, right: 16 })
        .borderRadius(8)
        .backgroundColor(accentColor(this.isDark))
        .justifyContent(FlexAlign.Center)
        .opacity(this.acting.length > 0 ? 0.5 : 1)
        .onClick((): void => {
          this.onState('Running');
        })
      } else {
        Row() {
          Text(t($r('app.string.at_mgr_sleep')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_primary_strong'))
        }
        .height(40)
        .padding({ left: 16, right: 16 })
        .borderRadius(8)
        .backgroundColor($r('app.color.card_bg'))
        .justifyContent(FlexAlign.Center)
        .opacity(this.acting.length > 0 ? 0.5 : 1)
        .onClick((): void => {
          this.onState('Sleeping');
        })
      }
      Row({ space: 6 }) {
        Image($r('app.media.refresh_cw'))
          .width(14)
          .height(14)
          .fillColor($r('app.color.status_error'))
        Text(t($r('app.string.at_mgr_restart')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.status_error'))
      }
      .height(40)
      .padding({ left: 16, right: 16 })
      .borderRadius(8)
      .backgroundColor($r('app.color.card_bg'))
      .justifyContent(FlexAlign.Center)
      .opacity(this.acting.length > 0 ? 0.5 : 1)
      .onClick((): void => {
        if (this.acting.length === 0) {
          this.onRestart();
        }
      })
    }
    .width('100%')
    .margin({ top: 10 })
  }

  build() {
    Column() {
      Text(t($r('app.string.common_status')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      this.kvRow({ label: 'Phase', value: this.manager !== null ? this.manager.phase : '' })
      this.kvRow({ label: 'State', value: this.manager !== null ? this.manager.state : '' })
      this.kvRow({
        label: t($r('app.string.at_team_worker_runtime')),
        value: runtimeLabel(this.manager !== null ? this.manager.runtime : '')
      })
      this.kvRow({ label: 'Image', value: this.manager !== null ? this.manager.image : '' })
      this.kvRow({ label: 'Matrix', value: this.manager !== null ? this.manager.matrixUserID : '' })
      this.kvRow({
        label: t($r('app.string.at_team_personal_room')),
        value: this.manager !== null ? this.manager.roomID : ''
      })
      this.kvRow({ label: 'Version', value: this.manager !== null ? this.manager.version : '' })
      if (this.l1) {
        this.lifecycleRow()
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: UiTokens.cardVGap })
  }
}
