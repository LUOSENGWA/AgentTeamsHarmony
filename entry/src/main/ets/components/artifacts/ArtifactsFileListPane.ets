/*
 * 团队产物文件列表（拆分自 pages/ArtifactsPage.ets，含响应式修复）：
 * List 承接重复布局（List 项虚拟化复用，替代 Scroll+Column 一次性构建）；
 *      lanes 按断点 1/2/2/3（Breakpoints.listLanesOf：手机 1 / 手机横屏·平板 2 / 2in1·PC 3）。
 * 卡内操作芯片行改 Flex 折行：窄卡（双/三列）下 预览·下载 自动换行不溢出。
 * 长文件名：卡名 maxLines(2)+末尾省略（不撑破列宽）；元信息行单行省略。
 * 纯展示：files 以新引用数组跨组件边界传入；busyKey 驱动下载/预览按钮「加载中…」态。
 */
import { t } from '../../services/I18n';
import { uiMaterial, LengthMetrics } from '@kit.ArkUI';
import { UiTokens } from '../../theme/UiTokens';
import { ConfigurationConstant } from '@kit.AbilityKit';
import {
  ArtFileEntry,
  fileMetaOf,
  kindLabelOf,
  kindIconOf,
  kindColorOf,
  canViewOf,
  hasDownloadSourceOf
} from './ArtifactsModels';

@Component
export struct ArtifactsFileListPane {
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  lanes: number = 1;
  files: ArtFileEntry[] = [];
  emptyText: string = '';
  busyKey: string = '';
  onView: (f: ArtFileEntry) => void = (_f: ArtFileEntry): void => {};
  onDownload: (f: ArtFileEntry) => void = (_f: ArtFileEntry): void => {};

  // enabled=false = 置灰禁用（无下载源时下载按钮，Web disabled 同口径）；
  // 瞬时动作 → 真按钮（带按压态），busy 沿用既有 .enabled 门
  @Builder
  actionChip(label: string, color: ResourceColor, onTap: () => void, enabled: boolean) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Text(label)
        .fontSize(UiTokens.fsCaption)
        .fontColor(enabled ? color : $r('app.color.text_tertiary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .padding({ left: 10, right: 10 })
    .height(30)
    .borderRadius(15)
    .backgroundColor($r('app.color.card_bg'))
    .enabled(enabled)
    .onClick((): void => {
      onTap();
    })
  }

  @Builder
  fileCard(f: ArtFileEntry) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Image(kindIconOf(f.kind))
          .width(14)
          .height(14)
          .fillColor(kindColorOf(f.kind, this.isDark))
        Text(t(kindLabelOf(f.kind)))
          .fontSize(UiTokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor(kindColorOf(f.kind, this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(f.name)
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (fileMetaOf(f).length > 0) {
        Text(fileMetaOf(f))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      // 芯片行 Flex 折行 —— 极窄卡（多列）下按钮自动换行，不溢出卡面
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
        if (canViewOf(f)) {
          this.actionChip(t($r('app.string.common_view')), $r('app.color.stat_running'),
            (): void => {
              this.onView(f);
            }, true)
        }
        // 无下载源（本地插值条目等）→ 下载按钮置灰禁用
        this.actionChip(this.busyKey === f.key ? t($r('app.string.common_loading'))
          : t($r('app.string.common_download')), $r('app.color.text_primary_strong'),
            (): void => {
              this.onDownload(f);
            }, hasDownloadSourceOf(f))
      }
      .width('100%')
    }
    .width('100%')
    .padding(12)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Column() {
      if (this.files.length === 0) {
        Column() {
          Text(this.emptyText)
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 48 })
        }
        .width('100%')
        .layoutWeight(1)
      } else {
        // List 承接重复布局 + lanes 断点列数（项虚拟化复用，滚动不掉帧）
        List({ space: 8 }) {
          ForEach(this.files, (f: ArtFileEntry): void => {
            ListItem() {
              this.fileCard(f)
            }
          }, (f: ArtFileEntry): string => f.key)
        }
        .lanes(this.lanes, 8)
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false, effectEdge: EffectEdge.END })
      }
    }
    .width('100%')
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
  }
}
