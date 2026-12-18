/*
 * 个人文件列表（插件 ListArea / FileRow 1:1）——
 * 共 n 个条目 / 出错+重试 / 加载中 / 空态 + 「上传一个文件」CTA；
 * 可排序表头（名称 / 大小 / 类型 / 修改 + 操作）+ 全选（多选模式）；
 * 行 = 勾选框（多选）+ 图标 + 名称（目录带 ›）+ 大小 + 类型 + 修改 + 操作菜单；
 * 末行「加载更多」（nextKey 游标分页）。
 *
 * 列按列表可用宽收列（插件 columnsFor）：≥900 五列 / 700–899 名称+大小+操作 /
 * <700 名称+「更多」。行点击：多选模式 = 切换；否则目录进入、文件选中（详情）。
 * 行操作 = 「更多」菜单 + 长按上下文菜单（同一动作集：详情 / 编辑 / 重命名 /
 * 移动到… / 下载 / 删除；目录删除置灰）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { contextMenuOptions } from '../../theme/MenuMaterial';
import { HfEntry, hfFmtBytes, hfFmtTs } from '../../services/AtHumanFilesModels';
import { hfCanEditText, hfEntryTypeValue } from './HumanFilesLogic';
import { hfMenuItem, hfRowMenu, HfRowMenuBag } from './HumanFilesRowMenu';

// 固定列宽（vp，与插件 COLUMN_TRACK 同口径）
const HF_COL_SIZE_W: number = 72;
const HF_COL_TYPE_W: number = 84;
const HF_COL_TIME_W: number = 120;
const HF_COL_ACTIONS_W: number = 34;

@Component
export struct HumanFilesListPane {
  @Prop isDark: boolean = false;
  // 列表区可用宽（vp）：列分档依据
  @Prop listW: number = 0;
  @Prop entries: HfEntry[] = [];
  @Prop loading: boolean = false;
  @Prop errorText: string = '';
  @Prop emptyText: string = '';
  @Prop sortKey: string = 'name';
  @Prop asc: boolean = true;
  @Prop multiSelect: boolean = false;
  @Prop selected: string[] = [];
  @Prop canLoadMore: boolean = false;
  @Prop loadingMore: boolean = false;
  // 长按目标行（菜单袋）
  private lpEntry: HfEntry | null = null;
  onSort: (key: string, asc: boolean) => void = (_key: string, _asc: boolean): void => {};
  onSelectAll: () => void = (): void => {};
  onToggleSelect: (rel: string) => void = (_rel: string): void => {};
  onRowTap: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onMenuAction: (e: HfEntry, action: string) => void = (_e: HfEntry, _a: string): void => {};
  onLoadMore: () => void = (): void => {};
  onRetry: () => void = (): void => {};
  onUploadCta: () => void = (): void => {};

  private showSize(): boolean {
    return this.listW >= 700;
  }

  private showType(): boolean {
    return this.listW >= 900;
  }

  private isSel(rel: string): boolean {
    return this.selected.indexOf(rel) >= 0;
  }

  // ForEach key 须含多选/选中态：ArkUI V1 ForEach 按 key 复用行、key 不变则
  // 不重跑生成器——仅凭 rel 时 selected 变化后行内勾选框/选中底停旧帧
  private rowKey(e: HfEntry): string {
    return `${e.rel}:${this.multiSelect ? 1 : 0}:${this.isSel(e.rel) ? 1 : 0}`;
  }

  private allSel(): boolean {
    if (this.entries.length === 0) {
      return false;
    }
    let n: number = 0;
    for (const e of this.entries) {
      if (this.isSel(e.rel)) {
        n += 1;
      }
    }
    return n === this.entries.length;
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

  // 勾选格（触控 44×44 命中区；18vp 内框）
  @Builder
  selBox(checked: boolean, onTap: () => void) {
    Row() {
      Row() {
        if (checked) {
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
        color: checked ? accentColor(this.isDark) : $r('app.color.line'),
        radius: 4
      })
      .backgroundColor(checked ? accentColor(this.isDark) : Color.Transparent)
      .justifyContent(FlexAlign.Center)
    }
    .width(44)
    .height(44)
    .justifyContent(FlexAlign.Center)
    .onClick((): void => {
      onTap();
    })
  }

  // 可排序表头（点击同列翻转 / 换列升序；箭头指示）
  @Builder
  sortHeader(label: string, key: string, alignEnd: boolean) {
    Row({ space: 2 }) {
      Text(label)
        .fontSize(UiTokens.fsCaption)
        .fontWeight(this.sortKey === key ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.sortKey === key ? accentColor(this.isDark) : $r('app.color.text_tertiary'))
        .maxLines(1)
      if (this.sortKey === key) {
        Image($r('app.media.chevron_down'))
          .width(12).height(12)
          .fillColor(accentColor(this.isDark))
          .rotate({ angle: this.asc ? 180 : 0 })
      }
    }
    .width('100%')
    .height(32)
    .justifyContent(alignEnd ? FlexAlign.End : FlexAlign.Start)
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.onSort(key, this.sortKey === key ? !this.asc : true);
    })
  }

  @Builder
  headerRow() {
    Row({ space: 8 }) {
      if (this.multiSelect) {
        this.selBox(this.allSel(), (): void => {
          this.onSelectAll();
        })
      }
      Column() {
        this.sortHeader(t($r('app.string.common_name')), 'name', false)
      }
      .layoutWeight(1)
      if (this.showSize()) {
        Column() {
          this.sortHeader(t($r('app.string.at_files_col_size')), 'size', true)
        }
        .width(HF_COL_SIZE_W)
      }
      if (this.showType()) {
        Column() {
          this.sortHeader(t($r('app.string.at_files_col_type')), 'type', false)
        }
        .width(HF_COL_TYPE_W)
        Column() {
          this.sortHeader(t($r('app.string.at_files_col_modified')), 'time', false)
        }
        .width(HF_COL_TIME_W)
      }
      Text(t($r('app.string.at_files_col_actions')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width(HF_COL_ACTIONS_W)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ left: 6, right: 6 })
    .alignItems(VerticalAlign.Center)
  }

  // 行操作菜单（⋮）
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

  // 数据行
  @Builder
  entryRow(e: HfEntry) {
    Row({ space: 8 }) {
      if (this.multiSelect) {
        this.selBox(this.isSel(e.rel), (): void => {
          this.onToggleSelect(e.rel);
        })
      }
      Row({ space: 6 }) {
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
          // 收列时名称列补副行摘要（大小 · 修改）
          if (!this.showSize() || !this.showType()) {
            Text([e.isDir ? '' : hfFmtBytes(e.size), hfFmtTs(e.updatedAt)]
              .filter((s: string): boolean => s.length > 0).join(' · '))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .alignItems(VerticalAlign.Center)

      if (this.showSize()) {
        Text(e.isDir ? '' : hfFmtBytes(e.size))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width(HF_COL_SIZE_W)
          .textAlign(TextAlign.End)
          .maxLines(1)
      }
      if (this.showType()) {
        Text(e.isDir ? t($r('app.string.at_files_kind_dir')) : hfEntryTypeValue(e))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width(HF_COL_TYPE_W)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(hfFmtTs(e.updatedAt))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width(HF_COL_TIME_W)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      Row() {
        Image($r('app.media.icon_card_more'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_secondary'))
      }
      .width(HF_COL_ACTIONS_W)
      .height(44)
      .justifyContent(FlexAlign.Center)
      .bindMenu(this.rowMenu(e))
    }
    .width('100%')
    .padding({ left: 6, right: 6 })
    .borderRadius(10)
    .backgroundColor(this.isSel(e.rel) ? $r('app.color.card_bg') : Color.Transparent)
    .alignItems(VerticalAlign.Center)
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
    Column({ space: 2 }) {
      Row() {
        Text(this.entries.length > 0 ? tf($r('app.string.at_files_count'), this.entries.length) : '')
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .layoutWeight(1)
      }
      .width('100%')
      .height(18)

      this.stateBlock()

      if (this.errorText.length === 0 && this.entries.length > 0) {
        this.headerRow()
      }

      if (this.entries.length > 0 && this.errorText.length === 0) {
        List({ space: 2 }) {
          ForEach(this.entries, (e: HfEntry): void => {
            ListItem() {
              this.entryRow(e)
            }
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
