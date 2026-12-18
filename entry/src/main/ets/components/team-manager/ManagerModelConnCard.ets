/*
 * Manager 详情 · 模型连通性卡（自 components/team/TeamManagerPane.ets 的
 * modelConnCard/connRetryPill 行为保持拆出；只读）。
 *
 * 状态同步：mconn* 13 个状态 + manager/full/isDark 经 @Prop（壳 @State 唯一事实源）；
 * 探测 / 重试回调上抛（壳执行异步 202 探测 + 轮询回执 + 代际门 + 403/missing 分档）。
 * 契约口径保留：404/405 旧控制器整卡隐藏（由壳 build 判断 mconnState !== 'hidden'）；
 * 403 = 卡可见无探测按钮 + 诚实文案；网错 = 卡内轻量错误 + 重试；未探测 ≠ 不通。
 * 文案派生走 services/team-manager/managerText。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { ManagerFullDetail, ManagerInfo } from '../../services/AtTeam';
import { logTimeOf } from '../../services/AtOps';
import { managerConnModelTextOf, managerConnStatusTextOf } from '../../services/team-manager/managerText';

@Component
export struct ManagerModelConnCard {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop mconnState: string = 'loading';
  @Prop mconnConfigured: boolean = false;
  @Prop mconnModel: string = '';
  @Prop mconnStatus: string = '';
  @Prop mconnReason: string = '';
  @Prop mconnCheckedRaw: string = '';
  @Prop mconnProbeForbidden: boolean = false;
  @Prop mconnProbing: boolean = false;
  @Prop mconnProbeNote: string = '';
  @Prop mconnMsg: string = '';
  @Prop mconnHealthErr: string = '';
  @Prop manager: ManagerInfo | null = null;
  @Prop full: ManagerFullDetail | null = null;
  @Prop isDark: boolean = false;

  // 动作回调上抛（壳执行 doProbe / loadModelConn）
  onProbe: () => void = (): void => {};
  onRetry: () => void = (): void => {};

  private modelText(): string {
    return managerConnModelTextOf(this.mconnModel, this.manager !== null ? this.manager.model : '',
      this.full === null ? '' : this.full.modelProvider, this.mconnConfigured);
  }

  private statusText(): string {
    return managerConnStatusTextOf(this.mconnStatus);
  }

  // 卡内轻量错误的「加载失败 · 重试」按钮（无参 @Builder：内容静态）
  @Builder
  connRetryPill() {
    Row() {
      Text(`${t($r('app.string.at_mgr_load_fail'))} · ${t($r('app.string.common_retry'))}`)
        .fontSize(UiTokens.fsChip)
        .fontColor(Color.White)
    }
    .height(30)
    .padding({ left: 12, right: 12 })
    .borderRadius(6)
    .backgroundColor(accentColor(this.isDark))
    .justifyContent(FlexAlign.Center)
    .onClick((): void => {
      this.onRetry();
    })
  }

  build() {
    Column({ space: 6 }) {
      Row() {
        Image($r('app.media.sparkles'))
          .width(14)
          .height(14)
          .fillColor($r('app.color.text_secondary'))
          .flexShrink(0)
        Text(t($r('app.string.at_mgr_conn')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .margin({ left: 8 })
        if (this.mconnState === 'ok' && !this.mconnProbeForbidden) {
          Row() {
            Text(this.mconnProbing
              ? t($r('app.string.at_mgr_conn_probing'))
              : t($r('app.string.at_mgr_conn_probe')))
              .fontSize(UiTokens.fsChip)
              .fontColor(Color.White)
          }
          .height(30)
          .padding({ left: 12, right: 12 })
          .borderRadius(6)
          .backgroundColor(accentColor(this.isDark))
          .justifyContent(FlexAlign.Center)
          .opacity(this.mconnProbing ? 0.5 : 1)
          .onClick((): void => {
            this.onProbe();
          })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.mconnState === 'loading') {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      } else if (this.mconnState === 'forbidden') {
        Text(this.mconnMsg.length > 0
          ? `${t($r('app.string.at_mgr_conn_forbidden'))} · ${this.mconnMsg}`
          : t($r('app.string.at_mgr_conn_forbidden')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
      } else if (this.mconnState === 'error') {
        Row({ space: 8 }) {
          this.connRetryPill()
          Text(this.mconnMsg)
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
            .wordBreak(WordBreak.BREAK_ALL)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      } else if (this.mconnState === 'ok') {
        // 注意：不能用「按值传参 @Builder」（多参数形式）承载异步结果——ArkUI
        // 按值参数不随状态刷新（首帧 full/health 未到会永久缺行；状态卡 kvRow 已改
        // 单参对象字面量按引用传递，见其定义注释）。
        // 这里直接在 build 里读 @Prop（由壳 @State 驱动），health 回执/探测结果到达即重建。
        Row() {
          Text(t($r('app.string.common_model')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width(84)
            .flexShrink(0)
          Text(this.modelText())
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_primary_strong'))
            .layoutWeight(1)
            .wordBreak(WordBreak.BREAK_ALL)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .margin({ top: 6 })
        Row() {
          Text(t($r('app.string.common_status')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width(84)
            .flexShrink(0)
          Text(this.statusText())
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_primary_strong'))
            .layoutWeight(1)
            .wordBreak(WordBreak.BREAK_ALL)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .margin({ top: 6 })
        if (this.mconnCheckedRaw.length > 0) {
          Text(t($r('app.string.at_ccli_probed_at')).replace('{t}', logTimeOf(this.mconnCheckedRaw)))
            .fontSize(11)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        }
        if (this.mconnReason.length > 0 && this.mconnStatus !== 'ok') {
          Text(this.mconnReason)
            .fontSize(11)
            .fontColor(this.mconnStatus === 'failed'
              ? $r('app.color.status_error')
              : $r('app.color.text_tertiary'))
            .width('100%')
            .wordBreak(WordBreak.BREAK_ALL)
        }
        if (this.mconnHealthErr.length > 0) {
          Row({ space: 8 }) {
            this.connRetryPill()
            Text(this.mconnHealthErr)
              .fontSize(11)
              .fontColor($r('app.color.text_secondary'))
              .layoutWeight(1)
              .wordBreak(WordBreak.BREAK_ALL)
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
        if (this.mconnProbeNote.length > 0) {
          Text(this.mconnProbeNote)
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .wordBreak(WordBreak.BREAK_ALL)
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
