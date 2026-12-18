/*
 * EnvStrips.ets —— 环境变量面板通用条/头组件（自 components/
 * WorkerEnvPanel.ets 行为保持拆出；builder 渲染逐字搬迁，状态改 @Prop
 * 上提 + 回调上抛——段组件同款状态同步模型；面板壳是唯一 @State
 * 事实源，交互经回调回到壳逻辑方法）。
 *
 * - EnvCollapsedHeader：折叠态段头（▸ + 标题，点击展开）
 * - EnvHeaderActions：头部动作行（重置/保存；Web headerExtra 1:1）
 * - EnvZoneDivider：区分隔（Web antd.Divider 带文字 → 线+文字+线 同形）
 * - EnvDetailLoadingStrip：#1477 写前读门 loading 态
 * - EnvDetailErrorStrip：#1477 写前读门 error 态（重试钮，不自动重试防循环）
 * - EnvMsgStrip：保存/修复结果通知（Web Alert success/error closable 1:1）
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';

@Component
export struct EnvCollapsedHeader {
  aboutToAppear(): void {}

  @Prop title: string = '';
  onExpand: () => void = (): void => {};

  build() {
    Row({ space: 6 }) {
      Text('▸')
        .fontSize(10)
        .fontColor($r('app.color.text_tertiary'))
      Text(this.title)
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({ top: 6, bottom: 6, left: 10, right: 10 })
    .borderRadius(8)
    .border({ width: 1, color: $r('app.color.line') })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.onExpand();
    })
  }
}

// 头部动作行（Web headerExtra 1:1：重置 + 保存；重置/保存
// 均 disabled = !dirty || detailState !== 'ready'；保存 loading =
// saving || loading → App 仓口径标签切换「保存中…」）
@Component
export struct EnvHeaderActions {
  aboutToAppear(): void {}

  @Prop showSavingLabel: boolean = false;
  @Prop resetEnabled: boolean = false;
  @Prop saveEnabled: boolean = false;
  @Prop isDark: boolean = false;
  onReset: () => void = (): void => {};
  onSave: () => void = (): void => {};

  build() {
    Row({ space: 8 }) {
      Button(t($r('app.string.at_env_reset')))
        .fontSize(UiTokens.fsChip)
        .height(26)
        .padding({ left: 12, right: 12 })
        .borderRadius(13)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .enabled(this.resetEnabled)
        .stateEffect(false)
        .onClick((): void => {
          this.onReset();
        })
      Button(this.showSavingLabel
        ? t($r('app.string.at_env_saving')) : t($r('app.string.common_save')))
        .fontSize(UiTokens.fsChip)
        .height(26)
        .padding({ left: 14, right: 14 })
        .borderRadius(13)
        .fontColor(Color.White)
        .backgroundColor(accentColor(this.isDark))
        .enabled(this.saveEnabled)
        .stateEffect(false)
        .onClick((): void => {
          this.onSave();
        })
    }
    .alignItems(VerticalAlign.Center)
  }
}

// 区分隔（Web antd.Divider 带文字 → App 线+文字+线 同形）
@Component
export struct EnvZoneDivider {
  aboutToAppear(): void {}

  @Prop title: string = '';

  build() {
    Row({ space: 8 }) {
      Divider()
        .vertical(true)
        .strokeWidth(1)
        .color($r('app.color.line'))
        .layoutWeight(1)
      Text(this.title)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
      Divider()
        .vertical(true)
        .strokeWidth(1)
        .color($r('app.color.line'))
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ top: 6, bottom: 6 })
  }
}

// #1477 写前读门 loading 态（Web Alert info「正在读取 Worker 配置…」1:1；
// 仓内无 info_bg token → card_bg 底 + line 边框中性条）
@Component
export struct EnvDetailLoadingStrip {
  aboutToAppear(): void {}

  build() {
    Text(t($r('app.string.at_env_detail_loading')))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(6)
      .backgroundColor($r('app.color.card_bg'))
      .border({ width: 1, color: $r('app.color.line') })
  }
}

// #1477 写前读门 error 态（Web Alert error + action 重试钮 1:1；
// 不自动重试防循环）
@Component
export struct EnvDetailErrorStrip {
  aboutToAppear(): void {}

  @Prop loadError: string = '';
  onRetry: () => void = (): void => {};

  build() {
    Row({ space: 8 }) {
      Text(`${t($r('app.string.at_env_detail_failed'))}（${this.loadError}）`)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.status_error'))
        .layoutWeight(1)
      Button(t($r('app.string.common_retry')))
        .fontSize(UiTokens.fsChip)
        .height(24)
        .padding({ left: 10, right: 10 })
        .borderRadius(12)
        .fontColor($r('app.color.status_error'))
        .backgroundColor(Color.Transparent)
        .border({ width: 1, color: $r('app.color.status_error') })
        .stateEffect(false)
        .onClick((): void => {
          this.onRetry();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .borderRadius(6)
    .backgroundColor($r('app.color.danger_bg'))
  }
}

// 保存/修复结果通知（Web Alert success/error closable 1:1）
@Component
export struct EnvMsgStrip {
  aboutToAppear(): void {}

  @Prop msgKind: string = '';   // '' | 'ok' | 'err'
  @Prop msgText: string = '';
  onClear: () => void = (): void => {};

  build() {
    Row({ space: 8 }) {
      Text(this.msgText)
        .fontSize(UiTokens.fsCaption)
        .fontColor(this.msgKind === 'ok' ? $r('app.color.status_success') : $r('app.color.status_error'))
        .layoutWeight(1)
      Text('×')
        .fontSize(14)
        .fontColor(this.msgKind === 'ok' ? $r('app.color.status_success') : $r('app.color.status_error'))
        .padding({ left: 4, right: 4 })
        .onClick((): void => {
          this.onClear();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .borderRadius(6)
    .backgroundColor(this.msgKind === 'ok' ? $r('app.color.success_bg') : $r('app.color.danger_bg'))
  }
}
