/*
 * Manager 详情 · 容器日志卡（自 components/team/TeamManagerPane.ets 的 logsCard 行为保持拆出）。
 *
 * 状态同步：logsOpen/logsState/logsLines/logsMsg/isDark 经 @Prop（壳 @State 唯一事实源）；
 * 展开/收起、刷新、错误重试回调上抛（壳执行懒拨号 + 代际门 + 错误分档）。
 * 副标题 key 走 services/team-manager/managerText（managerLogsSubtitleKeyOf）；文案/样式与旧 logsCard 同源。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { LogLine, logTimeOf } from '../../services/AtOps';
import { managerLogsSubtitleKeyOf } from '../../services/team-manager/managerText';

@Component
export struct ManagerLogsCard {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop logsOpen: boolean = false;
  @Prop logsState: string = 'idle';
  @Prop logsLines: LogLine[] = [];
  @Prop logsMsg: string = '';
  @Prop isDark: boolean = false;

  // 动作回调上抛（壳执行 toggleLogs / refreshLogs / loadLogs）
  onToggle: () => void = (): void => {};
  onRefresh: () => void = (): void => {};
  onRetry: () => void = (): void => {};

  private subtitleKey(): Resource {
    return managerLogsSubtitleKeyOf(this.logsState);
  }

  build() {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Row() {
          Image($r('app.media.file_text'))
            .width(15)
            .height(15)
            .fillColor($r('app.color.text_secondary'))
            .flexShrink(0)
          Column({ space: 1 }) {
            Text(t($r('app.string.at_mgr_logs')))
              .fontSize(UiTokens.fsSecondary)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary_strong'))
            Text(t(this.subtitleKey()))
              .fontSize(11)
              .fontColor(this.logsState === 'forbidden'
                ? $r('app.color.status_error')
                : $r('app.color.text_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          .margin({ left: 8 })
          Image(this.logsOpen ? $r('app.media.chevron_down') : $r('app.media.chevron_right'))
            .width(14)
            .height(14)
            .fillColor($r('app.color.text_secondary'))
            .flexShrink(0)
        }
        .layoutWeight(1)
        .height(44)
        .padding({ left: 12, right: 12 })
        .borderRadius(8)
        .backgroundColor($r('app.color.card_bg'))
        .alignItems(VerticalAlign.Center)
        .onClick((): void => {
          this.onToggle();
        })
        Row() {
          Image($r('app.media.refresh_cw'))
            .width(15)
            .height(15)
            .fillColor($r('app.color.text_secondary'))
        }
        .width(44)
        .height(44)
        .borderRadius(8)
        .backgroundColor($r('app.color.card_bg'))
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.onRefresh();
        })
      }
      .width('100%')
      if (this.logsOpen) {
        if (this.logsState === 'loading') {
          Text(t($r('app.string.common_loading')))
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 4, right: 4, top: 2, bottom: 2 })
        } else if (this.logsState === 'missing') {
          Text(t($r('app.string.at_mgr_logs_missing')))
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 4, right: 4, top: 2, bottom: 2 })
        } else if (this.logsState === 'forbidden') {
          Text(t($r('app.string.at_mgr_logs_forbidden')))
            .fontSize(11)
            .fontColor($r('app.color.status_error'))
            .padding({ left: 4, right: 4, top: 2, bottom: 2 })
        } else if (this.logsState === 'error') {
          Row({ space: 8 }) {
            Row() {
              Text(`${t($r('app.string.at_mgr_logs_failed'))} · ${t($r('app.string.common_retry'))}`)
                .fontSize(UiTokens.fsChip)
                .fontColor(Color.White)
            }
            .height(34)
            .padding({ left: 12, right: 12 })
            .borderRadius(8)
            .backgroundColor(accentColor(this.isDark))
            .justifyContent(FlexAlign.Center)
            .onClick((): void => {
              this.onRetry();
            })
            Text(this.logsMsg)
              .fontSize(11)
              .fontColor($r('app.color.text_secondary'))
              .layoutWeight(1)
              .wordBreak(WordBreak.BREAK_ALL)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        } else if (this.logsLines.length === 0) {
          Text(t($r('app.string.at_mgr_logs_empty')))
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 4, right: 4, top: 2, bottom: 2 })
        } else {
          Column() {
            ForEach(this.logsLines, (l: LogLine) => {
              Text(`${logTimeOf(l.timestamp)} ${l.message}`)
                .fontSize(11)
                .fontFamily('monospace')
                .lineHeight(16)
                .fontColor(l.level === 'error' ? $r('app.color.status_error') : $r('app.color.text_secondary'))
                .width('100%')
                .wordBreak(WordBreak.BREAK_ALL)
            }, (l: LogLine, idx: number) => `lg:${idx}:${l.message}`)
          }
          .width('100%')
          .padding(8)
          .borderRadius(6)
          .backgroundColor($r('app.color.card_bg'))
        }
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
