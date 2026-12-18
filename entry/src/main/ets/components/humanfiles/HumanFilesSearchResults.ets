/*
 * 全局搜索结果（插件 SearchResults / SearchResultRow 1:1）——
 * 搜索中 / 搜索失败 / 无匹配 / 结果行（图标 + 名称 + 上级路径 + 大小·时间 + 操作）/
 * 「仅显示前 N 条」/「结果基于前 N 项 + 加载更多」。
 * 目录行 = 进入并清搜索；文件行 = 选中详情（保留搜索结果）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { contextMenuOptions } from '../../theme/MenuMaterial';
import { HfEntry, hfFmtBytes, hfFmtTs } from '../../services/AtHumanFilesModels';
import { hfResultParent } from './HumanFilesLogic';
import { hfMenuItem, hfRowMenu, HfRowMenuBag } from './HumanFilesRowMenu';

@Component
export struct HumanFilesSearchResults {
  @Prop isDark: boolean = false;
  @Prop entries: HfEntry[] = [];
  @Prop matched: number = 0;
  @Prop capped: boolean = false;
  // 展示上限（页面常量：插件 SEARCH_CAP=200）
  capN: number = 200;
  @Prop loading: boolean = false;
  @Prop errorText: string = '';
  @Prop hasMore: boolean = false;
  @Prop loaded: number = 0;
  @Prop loadingMore: boolean = false;
  private lpEntry: HfEntry | null = null;
  onActivate: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onMenuAction: (e: HfEntry, action: string) => void = (_e: HfEntry, _a: string): void => {};
  onLoadMore: () => void = (): void => {};
  onRetry: () => void = (): void => {};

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
      if (e.isDir) {
        hfMenuItem({
          icon: $r('app.media.folder'),
          label: t($r('app.string.at_files_action_enter')),
          danger: false,
          onTap: (): void => {
            this.onMenuAction(e, 'enter');
          }
        })
      }
      hfMenuItem({
        icon: $r('app.media.file_text'),
        label: t($r('app.string.at_files_action_detail')),
        danger: false,
        onTap: (): void => {
          this.onMenuAction(e, 'detail');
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
  resultRow(e: HfEntry) {
    Row({ space: 8 }) {
      Image(e.isDir ? $r('app.media.folder') : $r('app.media.file'))
        .width(16)
        .height(16)
        .fillColor($r('app.color.text_secondary'))
      Column({ space: 1 }) {
        Text(e.isDir ? `${e.name} ›` : e.name)
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(hfResultParent(e.rel).length > 0 ? hfResultParent(e.rel)
          : t($r('app.string.at_files_root')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text([e.isDir ? '' : hfFmtBytes(e.size), hfFmtTs(e.updatedAt)]
        .filter((s: string): boolean => s.length > 0).join(' · '))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 150 })
      Image($r('app.media.icon_card_more'))
        .width(15)
        .height(15)
        .fillColor($r('app.color.text_secondary'))
        .padding(8)
        .bindMenu(this.rowMenu(e))
    }
    .width('100%')
    .padding({ left: 6, right: 2, top: 6, bottom: 6 })
    .borderRadius(10)
    .alignItems(VerticalAlign.Center)
    .onTouch((ev: TouchEvent): void => {
      if (ev.type === TouchType.Down) {
        this.lpEntry = e;
      }
    })
    .onClick((): void => {
      this.onActivate(e);
    })
    .bindContextMenu((): void => {
      this.lpMenuBuilder()
    }, ResponseType.LongPress, contextMenuOptions())
  }

  build() {
    Column({ space: 4 }) {
      if (this.loading) {
        Text(t($r('app.string.at_files_searching')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 24, bottom: 24 })
      } else if (this.errorText.length > 0) {
        Column({ space: 10 }) {
          Text(this.errorText)
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.status_error'))
            .width('100%')
            .textAlign(TextAlign.Center)
          Text(t($r('app.string.common_retry')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor(accentColor(this.isDark))
            .padding({ top: 6, bottom: 6 })
            .onClick((): void => {
              this.onRetry();
            })
        }
        .width('100%')
        .padding(16)
        .borderRadius(UiTokens.cardRadius)
        .backgroundColor($r('app.color.danger_bg'))
        .alignItems(HorizontalAlign.Center)
      } else if (this.matched === 0) {
        Text(t($r('app.string.at_files_search_none')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 24, bottom: 24 })
      } else {
        List({ space: 2 }) {
          ForEach(this.entries, (e: HfEntry): void => {
            ListItem() {
              this.resultRow(e)
            }
          }, (e: HfEntry): string => e.rel)
          if (this.capped) {
            ListItem() {
              Text(tf($r('app.string.at_files_search_capped'), this.capN))
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_tertiary'))
                .width('100%')
                .padding({ top: 6, bottom: 6 })
            }
          }
          if (this.hasMore) {
            ListItem() {
              Row({ space: 8 }) {
                Text(tf($r('app.string.at_files_search_based'), this.loaded))
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.text_tertiary'))
                  .layoutWeight(1)
                Text(this.loadingMore ? t($r('app.string.common_loading'))
                  : t($r('app.string.at_files_load_more')))
                  .fontSize(UiTokens.fsSecondary)
                  .fontColor(accentColor(this.isDark))
                  .padding({ left: 12, right: 12 })
                  .height(36)
                  .borderRadius(10)
                  .backgroundColor($r('app.color.card_bg'))
                  .onClick((): void => {
                    if (!this.loadingMore) {
                      this.onLoadMore();
                    }
                  })
              }
              .width('100%')
              .padding({ top: 6, bottom: 6 })
              .alignItems(VerticalAlign.Center)
            }
          }
        }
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
