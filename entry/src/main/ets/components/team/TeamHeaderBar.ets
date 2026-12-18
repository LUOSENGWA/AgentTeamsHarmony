/*
 * 团队页头行（拆分自 TeamPage headerRow）：
 * 自动刷新提示 + 版本徽章 + 刷新钮。
 * 原 L1 三键（创建团队/员工入职/导出 CRD）已下沉各卡片落地页（teamentry-129）。
 * 刷新钮 1:1 对齐插件 ManagePage 页头（antd Button type="text" + ReloadIcon +
 * loading：无底色、刷新中 spinner 替代图标并禁用；静默轮询同走 loading 口径）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';

@Component
export struct TeamHeaderBar {
  // 版本徽章文本（页面按 managers[0]→workers[0]→Controller 自报口径算好；空=不显）
  @Prop versionText: string = '';
  // 刷新往返在途（插件 antd Button loading：spinner 替代图标 + 禁用）
  @Prop refreshing: boolean = false;
  onRefresh: () => void = (): void => {};

  build() {
    Row() {
      Text(t($r('app.string.at_team_autorefresh')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.versionText.length > 0) {
        Text(this.versionText)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 8, right: 8 })
      } else {
        Blank()
      }
      this.toolBtn($r('app.media.refresh_cw'), t($r('app.string.common_refresh')),
        $r('app.color.text_secondary'), (): void => {
          this.onRefresh();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  // 刷新钮（插件 antd Button type="text"：无底色，图标+文字；44vp 触控；
  // loading = spinner 替代图标 + 禁用，antd loading opacity 0.65 取 0.6 口径）
  @Builder
  toolBtn(icon: Resource, label: string, fg: ResourceColor, onTap: () => void) {
    Row({ space: 4 }) {
      if (this.refreshing) {
        LoadingProgress()
          .width(14)
          .height(14)
          .color(fg)
      } else {
        Image(icon)
          .width(14)
          .height(14)
          .fillColor(fg)
      }
      Text(label)
        .fontSize(UiTokens.fsSecondary)
        .fontColor(fg)
    }
    .height(44)
    .padding({ left: 14, right: 14 })
    .borderRadius(22)
    .alignItems(VerticalAlign.Center)
    .enabled(!this.refreshing)
    .opacity(this.refreshing ? 0.6 : 1)
    .onClick((): void => {
      onTap();
    })
  }
}
