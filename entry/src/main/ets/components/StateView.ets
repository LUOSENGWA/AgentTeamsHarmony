/*
 * 统一加载状态视图（骨架 / 加载 / 慢 / 网络 / 鉴权 / 空 / 缓存过期）。
 *
 * 与 services/LoadState.ets 配套：页面只决定 state，文案与动作交给本组件。
 * compact=true 用于「已有旧数据」的行内横幅（慢 / 缓存过期），不遮挡内容；
 * compact=false 用于整块内容区（首屏加载 / 失败 / 空态）。
 *
 * 空态动作（上传等）由页面通过 actionLabel/onAction 注入；鉴权态的
 * 「去设置登录」由页面注入 onSettings。骨架只占位，不接收真实操作。
 */
import { t, tf } from '../services/I18n';
import { LoadState } from '../services/LoadState';
import { UiTokens } from '../theme/UiTokens';
import { accentColor, titleColorOn } from '../theme/Accent';

const SKELETON_ROWS: number[] = [0, 1, 2, 3, 4];

@Component
export struct StateView {
  @Prop state: LoadState = LoadState.LOADING;
  @Prop isDark: boolean = false;
  // 具体原因（classifyError 的 detail / 页面自定义说明）
  @Prop detail: string = '';
  // slow 态已用时（秒）
  @Prop elapsedSec: number = 0;
  // 有旧数据时的行内横幅
  @Prop compact: boolean = false;
  // loading 态用骨架屏（列表页首屏）
  @Prop skeleton: boolean = false;
  // slow 态用户已取消等待（仍停留 slow，展示重新加载）
  @Prop cancelled: boolean = false;
  @Prop emptyTitle: string = '';
  @Prop emptyHint: string = '';
  @Prop actionLabel: string = '';
  // network 态同时给「去设置」（未配置连接时）
  @Prop showSettings: boolean = false;
  onRetry: () => void = (): void => {};
  onCancel: () => void = (): void => {};
  onSettings: () => void = (): void => {};
  onAction: () => void = (): void => {};

  private titleOf(): string {
    if (this.state === LoadState.LOADING) {
      return t($r('app.string.common_loading'));
    }
    if (this.state === LoadState.SLOW) {
      return this.cancelled
        ? t($r('app.string.load_state_slow_cancelled'))
        : t($r('app.string.load_state_slow_title'));
    }
    if (this.state === LoadState.NETWORK) {
      return t($r('app.string.load_state_network_title'));
    }
    if (this.state === LoadState.AUTH) {
      return t($r('app.string.load_state_auth_title'));
    }
    if (this.state === LoadState.EMPTY) {
      return this.emptyTitle.length > 0 ? this.emptyTitle : t($r('app.string.load_state_empty_title'));
    }
    if (this.state === LoadState.STALE) {
      return t($r('app.string.load_state_stale_title'));
    }
    return '';
  }

  private hintOf(): string {
    if (this.detail.length > 0) {
      return this.detail;
    }
    if (this.state === LoadState.LOADING) {
      return t($r('app.string.load_state_loading_hint'));
    }
    if (this.state === LoadState.SLOW) {
      return this.cancelled
        ? t($r('app.string.load_state_slow_cancelled_hint'))
        : t($r('app.string.load_state_slow_hint'));
    }
    if (this.state === LoadState.NETWORK) {
      return t($r('app.string.load_state_network_hint'));
    }
    if (this.state === LoadState.AUTH) {
      return t($r('app.string.load_state_auth_hint'));
    }
    if (this.state === LoadState.EMPTY) {
      return this.emptyHint.length > 0 ? this.emptyHint : t($r('app.string.load_state_empty_hint'));
    }
    if (this.state === LoadState.STALE) {
      return t($r('app.string.load_state_stale_hint'));
    }
    return '';
  }

  private iconOf(): Resource {
    if (this.state === LoadState.NETWORK) {
      return $r('app.media.network');
    }
    if (this.state === LoadState.AUTH) {
      return $r('app.media.shield_check');
    }
    if (this.state === LoadState.EMPTY) {
      return $r('app.media.folder');
    }
    if (this.state === LoadState.SLOW) {
      return $r('app.media.pause');
    }
    if (this.state === LoadState.STALE) {
      return $r('app.media.exclamation');
    }
    return $r('app.media.exclamation');
  }

  private iconTintOf(): ResourceColor {
    if (this.state === LoadState.AUTH || this.state === LoadState.STALE) {
      return $r('app.color.status_warning');
    }
    if (this.state === LoadState.EMPTY || this.state === LoadState.SLOW) {
      return $r('app.color.text_tertiary');
    }
    return $r('app.color.status_error');
  }

  private bannerBgOf(): ResourceColor {
    if (this.state === LoadState.SLOW || this.state === LoadState.STALE) {
      return $r('app.color.warning_bg');
    }
    if (this.state === LoadState.EMPTY) {
      return $r('app.color.card_bg');
    }
    return $r('app.color.danger_bg');
  }

  private elapsedText(): string {
    return tf($r('app.string.load_state_slow_elapsed'), this.elapsedSec);
  }

  @Builder
  pill(label: string, primary: boolean, onTap: () => void) {
    Row() {
      Text(label)
        .fontSize(UiTokens.fsSecondary)
        .fontColor(primary ? titleColorOn(this.isDark) : $r('app.color.text_primary_strong'))
        .maxLines(1)
    }
    .height(44)
    .padding({ left: 18, right: 18 })
    .borderRadius(22)
    .backgroundColor(primary ? accentColor(this.isDark) : $r('app.color.card_surface'))
    .border({
      width: 1,
      color: primary ? accentColor(this.isDark) : $r('app.color.line'),
      radius: 22
    })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      onTap();
    })
  }

  @Builder
  compactAction(label: string, onTap: () => void) {
    Row() {
      Text(label)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
    }
    .height(36)
    .padding({ left: 12, right: 12 })
    .borderRadius(18)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: 18 })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      onTap();
    })
  }

  @Builder
  loadingIcon() {
    LoadingProgress()
      .width(32)
      .height(32)
      .color(accentColor(this.isDark))
  }

  @Builder
  statusIcon() {
    Column() {
      Image(this.iconOf())
        .width(26)
        .height(26)
        .fillColor(this.iconTintOf())
    }
    .width(56)
    .height(56)
    .borderRadius(28)
    .backgroundColor($r('app.color.card_bg'))
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  actions() {
    Row({ space: 10 }) {
      if (this.state === LoadState.SLOW && !this.cancelled) {
        this.pill(t($r('app.string.load_state_cancel')), false, (): void => {
          this.onCancel();
        })
      }
      if (this.state === LoadState.SLOW && this.cancelled) {
        this.pill(t($r('app.string.common_retry')), true, (): void => {
          this.onRetry();
        })
      }
      if (this.state === LoadState.NETWORK) {
        this.pill(t($r('app.string.common_retry')), true, (): void => {
          this.onRetry();
        })
        if (this.showSettings) {
          this.pill(t($r('app.string.load_state_settings')), false, (): void => {
            this.onSettings();
          })
        }
      }
      if (this.state === LoadState.AUTH) {
        this.pill(t($r('app.string.load_state_settings')), true, (): void => {
          this.onSettings();
        })
      }
      if (this.state === LoadState.EMPTY && this.actionLabel.length > 0) {
        this.pill(this.actionLabel, true, (): void => {
          this.onAction();
        })
      }
      if (this.state === LoadState.STALE) {
        this.pill(t($r('app.string.common_retry')), true, (): void => {
          this.onRetry();
        })
      }
    }
    .alignItems(VerticalAlign.Center)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  fullView() {
    Column({ space: 12 }) {
      if (this.state === LoadState.LOADING
        || (this.state === LoadState.SLOW && !this.cancelled)) {
        this.loadingIcon()
      } else {
        this.statusIcon()
      }
      Text(this.titleOf())
        .fontSize(UiTokens.fsTitle)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .textAlign(TextAlign.Center)
      if (this.state === LoadState.SLOW && !this.cancelled) {
        Text(this.elapsedText())
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.status_warning'))
      }
      Text(this.hintOf())
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
        .lineHeight(20)
        .padding({ left: 8, right: 8 })
      this.actions()
      if (this.state === LoadState.NETWORK) {
        Text(t($r('app.string.load_state_auto_retry')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 36, bottom: 36 })
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  skeletonRow(index: number) {
    Row({ space: 10 }) {
      Column()
        .width(30)
        .height(30)
        .borderRadius(8)
        .backgroundColor($r('app.color.card_bg'))
      Column({ space: 6 }) {
        Column()
          .width(index % 2 === 0 ? '78%' : '64%')
          .height(12)
          .borderRadius(6)
          .backgroundColor($r('app.color.card_bg'))
        Column()
          .width(index % 2 === 0 ? '46%' : '56%')
          .height(10)
          .borderRadius(5)
          .backgroundColor($r('app.color.card_bg'))
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
  }

  @Builder
  skeletonView() {
    Column({ space: 6 }) {
      Text(t($r('app.string.load_state_skeleton_hint')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ left: 4, bottom: 4 })
      ForEach(SKELETON_ROWS, (i: number): void => {
        this.skeletonRow(i)
      }, (i: number): string => `load-sk:${i}`)
    }
    .width('100%')
    .padding({ left: 4, right: 4, top: 8, bottom: 8 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  compactView() {
    Row({ space: 8 }) {
      if (this.state === LoadState.SLOW) {
        LoadingProgress()
          .width(16)
          .height(16)
          .color(accentColor(this.isDark))
      } else {
        Image(this.iconOf())
          .width(15)
          .height(15)
          .fillColor(this.iconTintOf())
      }
      Column({ space: 2 }) {
        Text(this.titleOf())
          .fontSize(UiTokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
        Text(this.state === LoadState.SLOW && !this.cancelled
          ? `${this.elapsedText()} · ${this.hintOf()}` : this.hintOf())
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.state === LoadState.SLOW && !this.cancelled) {
        this.compactAction(t($r('app.string.load_state_cancel')), (): void => {
          this.onCancel();
        })
      } else if (this.state === LoadState.AUTH) {
        this.compactAction(t($r('app.string.load_state_settings')), (): void => {
          this.onSettings();
        })
      } else if (this.state === LoadState.EMPTY) {
        if (this.actionLabel.length > 0) {
          this.compactAction(this.actionLabel, (): void => {
            this.onAction();
          })
        }
      } else {
        this.compactAction(t($r('app.string.common_retry')), (): void => {
          this.onRetry();
        })
      }
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .borderRadius(10)
    .backgroundColor(this.bannerBgOf())
    .alignItems(VerticalAlign.Center)
  }

  build() {
    if (this.compact) {
      this.compactView()
    } else if (this.state === LoadState.READY) {
      // 内容态由页面自己渲染
    } else if (this.state === LoadState.LOADING && this.skeleton) {
      this.skeletonView()
    } else if (this.state === LoadState.EMPTY) {
      this.fullView()
    } else {
      this.fullView()
    }
  }
}
