/*
 * 个人文件网格视图（插件 GridArea / GridCard 1:1）——
 * 卡片 = 缩略区（目录/图片/文件图标）+ 名称（两行截断）+ 大小 + 操作菜单；
 * 多选模式下缩略区左上角叠勾选框（只切选择，不改焦点）。
 * 列数按可用宽：≥840 → 4 列 / ≥600 → 3 列 / 其余 2 列（插件 minmax(180px,1fr)
 * 的原生等价；不做逐张图片下载缩略）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { contextMenuOptions } from '../../theme/MenuMaterial';
import { HfEntry, hfFmtBytes, hfFmtTs } from '../../services/AtHumanFilesModels';
import { hfCanEditText, hfGridColumns } from './HumanFilesLogic';
import { hfMenuItem, hfRowMenu, HfRowMenuBag } from './HumanFilesRowMenu';

@Component
export struct HumanFilesGridPane {
  @Prop isDark: boolean = false;
  @Prop listW: number = 0;
  @Prop entries: HfEntry[] = [];
  @Prop loading: boolean = false;
  @Prop errorText: string = '';
  @Prop emptyText: string = '';
  @Prop multiSelect: boolean = false;
  @Prop selected: string[] = [];
  @Prop canLoadMore: boolean = false;
  @Prop loadingMore: boolean = false;
  private lpEntry: HfEntry | null = null;
  onToggleSelect: (rel: string) => void = (_rel: string): void => {};
  onRowTap: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onMenuAction: (e: HfEntry, action: string) => void = (_e: HfEntry, _a: string): void => {};
  onLoadMore: () => void = (): void => {};
  onRetry: () => void = (): void => {};
  onUploadCta: () => void = (): void => {};

  private isSel(rel: string): boolean {
    return this.selected.indexOf(rel) >= 0;
  }

  // ForEach key 须含多选/选中态：ArkUI V1 ForEach 按 key 复用项、key 不变则
  // 不重跑生成器——仅凭 rel 时 selected 变化后卡片勾选框/选中底停旧帧
  private rowKey(e: HfEntry): string {
    return `${e.rel}:${this.multiSelect ? 1 : 0}:${this.isSel(e.rel) ? 1 : 0}`;
  }

  private isImage(name: string): boolean {
    const dot: number = name.lastIndexOf('.');
    if (dot < 0) {
      return false;
    }
    const ext: string = name.slice(dot + 1).toLowerCase();
    return ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'svg'].indexOf(ext) >= 0;
  }

  private iconOf(e: HfEntry): Resource {
    if (e.isDir) {
      return $r('app.media.folder');
    }
    return this.isImage(e.name) ? $r('app.media.image') : $r('app.media.file');
  }

  private lpMenuBag(): HfRowMenuBag {
    const bag: HfRowMenuBag = new HfRowMenuBag();
    bag.entry = this.lpEntry;
    bag.onAction = (e: HfEntry, action: string): void => {
      this.onMenuAction(e, action);
    };
    return bag;
  }

  @Builder
  lpMenuBuilder() {
    hfRowMenu(this.lpMenuBag())
  }

  @Builder
  rowMenu(e: HfEntry) {
    Menu() {
      hfMenuItem({
        icon: $r('app.media.file_text'),
        label: t($r('app.string.at_files_action_detail')),
        danger: false,
        onTap: (): void => {
          this.onMenuAction(e, 'detail');
        }
      })
      if (!e.isDir && hfCanEditText(e.name, e.size)) {
        hfMenuItem({
          icon: $r('app.media.square_pen'),
          label: t($r('app.string.common_edit')),
          danger: false,
          onTap: (): void => {
            this.onMenuAction(e, 'edit');
          }
        })
      }
      hfMenuItem({
        icon: $r('app.media.file_text'),
        label: t($r('app.string.at_files_action_rename')),
        danger: false,
        onTap: (): void => {
          this.onMenuAction(e, 'rename');
        }
      })
      hfMenuItem({
        icon: $r('app.media.folder'),
        label: t($r('app.string.at_files_action_move')),
        danger: false,
        onTap: (): void => {
          this.onMenuAction(e, 'move');
        }
      })
      if (!e.isDir) {
        hfMenuItem({
          icon: $r('app.media.icon_add_file'),
          label: t($r('app.string.common_download')),
          danger: false,
          onTap: (): void => {
            this.onMenuAction(e, 'download');
          }
        })
        hfMenuItem({
          icon: $r('app.media.trash_2'),
          label: t($r('app.string.at_files_action_delete')),
          danger: true,
          onTap: (): void => {
            this.onMenuAction(e, 'delete');
          }
        })
      }
    }
    .width(170)
    .padding(6)
  }

  @Builder
  selBadge(e: HfEntry) {
    Row() {
      Row() {
        if (this.isSel(e.rel)) {
          Image($r('app.media.check'))
            .width(12)
            .height(12)
            .fillColor(Color.White)
        }
      }
      .width(18)
      .height(18)
      .borderRadius(4)
      .border({
        width: 1.5,
        color: this.isSel(e.rel) ? accentColor(this.isDark) : $r('app.color.line'),
        radius: 4
      })
      .backgroundColor(this.isSel(e.rel) ? accentColor(this.isDark) : $r('app.color.card_surface'))
      .justifyContent(FlexAlign.Center)
    }
    .width(44)
    .height(44)
    .justifyContent(FlexAlign.Center)
    .onClick((): void => {
      this.onToggleSelect(e.rel);
    })
  }

  @Builder
  card(e: HfEntry) {
    Column({ space: 6 }) {
      Stack({ alignContent: Alignment.TopStart }) {
        Column() {
          Image(this.iconOf(e))
            .width(34)
            .height(34)
            .fillColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .height(110)
        .borderRadius(8)
        .backgroundColor($r('app.color.card_bg'))
        .justifyContent(FlexAlign.Center)

        if (this.multiSelect) {
          this.selBadge(e)
        }
      }
      .width('100%')

      Text(e.isDir ? `${e.name} ›` : e.name)
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Row({ space: 4 }) {
        Text(e.isDir ? '' : hfFmtBytes(e.size))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .layoutWeight(1)
        Image($r('app.media.icon_card_more'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_secondary'))
          .padding(6)
          .bindMenu(this.rowMenu(e))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(8)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor(this.isSel(e.rel) ? $r('app.color.card_bg') : $r('app.color.card_surface'))
    .border({
      width: 1,
      color: this.isSel(e.rel) ? accentColor(this.isDark) : $r('app.color.line'),
      radius: UiTokens.cardRadius
    })
    .alignItems(HorizontalAlign.Start)
    .onTouch((ev: TouchEvent): void => {
      if (ev.type === TouchType.Down) {
        this.lpEntry = e;
      }
    })
    .onClick((): void => {
      this.onRowTap(e);
    })
    .bindContextMenu((): void => {
      this.lpMenuBuilder()
    }, ResponseType.LongPress, contextMenuOptions())
  }

  @Builder
  stateBlock() {
    if (this.errorText.length > 0) {
      Column({ space: 10 }) {
        Text(this.errorText)
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .textAlign(TextAlign.Center)
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.common_retry')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_primary_strong'))
        }
        .height(36)
        .padding({ left: 24, right: 24 })
        .borderRadius(18)
        .backgroundColor($r('app.color.card_surface'))
        .border({ width: 1, color: $r('app.color.line'), radius: 18 })
        .onClick((): void => {
          this.onRetry();
        })
      }
      .width('100%')
      .padding(20)
      .borderRadius(UiTokens.cardRadius)
      .backgroundColor($r('app.color.danger_bg'))
      .alignItems(HorizontalAlign.Center)
    } else if (this.loading && this.entries.length === 0) {
      Column({ space: 10 }) {
        LoadingProgress()
          .width(28)
          .height(28)
          .color(accentColor(this.isDark))
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      .padding({ top: 40, bottom: 40 })
      .justifyContent(FlexAlign.Center)
    } else if (this.entries.length === 0) {
      Column({ space: 6 }) {
        Text(this.emptyText)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
        Text(t($r('app.string.at_files_upload_one')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(accentColor(this.isDark))
          .padding({ top: 6, bottom: 6 })
          .onClick((): void => {
            this.onUploadCta();
          })
      }
      .width('100%')
      .padding({ top: 40, bottom: 40 })
      .alignItems(HorizontalAlign.Center)
    }
  }

  build() {
    Column({ space: 4 }) {
      Text(this.entries.length > 0 ? tf($r('app.string.at_files_count'), this.entries.length) : '')
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .height(18)

      this.stateBlock()

      if (this.entries.length > 0 && this.errorText.length === 0) {
        List({ space: 10 }) {
          ForEach(this.entries, (e: HfEntry): void => {
            ListItem() {
              this.card(e)
            }
          }, (e: HfEntry): string => this.rowKey(e))
          if (this.canLoadMore) {
            ListItem() {
              Row() {
                Text(this.loadingMore ? t($r('app.string.common_loading'))
                  : t($r('app.string.at_files_load_more')))
                  .fontSize(UiTokens.fsSecondary)
                  .fontColor(accentColor(this.isDark))
              }
              .width('100%')
              .height(44)
              .justifyContent(FlexAlign.Center)
              .borderRadius(10)
              .backgroundColor($r('app.color.card_bg'))
              .onClick((): void => {
                if (!this.loadingMore) {
                  this.onLoadMore();
                }
              })
            }
          }
        }
        .lanes(hfGridColumns(this.listW))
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
