/*
 * 个人文件目录树（插件 TreeArea / TreeRowView 1:1，文件 + 目录）——
 * 根 = 当前目录条目；目录首次展开懒加载（caret 位 spinner，失败「重试」），
 * 代数守卫（切目录在途响应丢弃）。caret 只切展开；行点击 = 目录进入 / 文件选中
 * （多选模式 = 切换；插件双击进入 → 触屏单击进入）。
 * 行操作菜单（长按）与列表 / 网格同源。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { contextMenuOptions } from '../../theme/MenuMaterial';
import { HfEntry, hfFmtBytes, hfFmtTs } from '../../services/AtHumanFilesModels';
import { hfCanEditText } from './HumanFilesLogic';
import { hfMenuItem, hfRowMenu, HfRowMenuBag } from './HumanFilesRowMenu';

// 树行（渲染模型）
class HfTreeItem {
  entry: HfEntry;
  depth: number;

  constructor(entry: HfEntry, depth: number) {
    this.entry = entry;
    this.depth = depth;
  }
}

const HF_TREE_INDENT: number = 18;

@Component
export struct HumanFilesTreePane {
  @Prop isDark: boolean = false;
  // 根目录（相对路径；页面切目录 → 本组件重置缓存）
  @Prop @Watch('onRootChanged') rootDir: string = '';
  @Prop rootEntries: HfEntry[] = [];
  @Prop loading: boolean = false;
  @Prop errorText: string = '';
  @Prop emptyText: string = '';
  @Prop multiSelect: boolean = false;
  @Prop selected: string[] = [];
  // 子目录懒加载（页面注入：conn + human 已闭包）
  fetchDir: (dir: string) => Promise<HfEntry[]> =
    (_dir: string): Promise<HfEntry[]> => Promise.resolve([]);
  onEnterDir: (dir: string) => void = (_dir: string): void => {};
  onRowTap: (e: HfEntry) => void = (_e: HfEntry): void => {};
  onToggleSelect: (rel: string) => void = (_rel: string): void => {};
  onMenuAction: (e: HfEntry, action: string) => void = (_e: HfEntry, _a: string): void => {};
  onRetryRoot: () => void = (): void => {};
  onUploadCta: () => void = (): void => {};

  @State private children: Map<string, HfEntry[]> = new Map();
  @State private expanded: string[] = [];
  @State private pending: string[] = [];
  @State private failed: string[] = [];
  private gen: number = 0;
  private lpEntry: HfEntry | null = null;

  aboutToAppear(): void {
    this.reset();
  }

  onRootChanged(): void {
    this.reset();
  }

  // 切目录 → 代数 +1、清缓存/展开/失败态（在途响应经 gen 丢弃）
  private reset(): void {
    this.gen += 1;
    this.children = new Map();
    this.expanded = [];
    this.pending = [];
    this.failed = [];
  }

  private isExpanded(rel: string): boolean {
    return this.expanded.indexOf(rel) >= 0;
  }

  private isPending(rel: string): boolean {
    return this.pending.indexOf(rel) >= 0;
  }

  private isFailed(rel: string): boolean {
    return this.failed.indexOf(rel) >= 0;
  }

  private isSel(rel: string): boolean {
    return this.selected.indexOf(rel) >= 0;
  }

  // ForEach key 须含多选/选中态：ArkUI V1 ForEach 按 key 复用行、key 不变则
  // 不重跑生成器——仅凭 rel 时 selected 变化后行内勾选框/选中底停旧帧
  private rowKey(item: HfTreeItem): string {
    return `${item.entry.rel}:${this.multiSelect ? 1 : 0}:${this.isSel(item.entry.rel) ? 1 : 0}`;
  }

  // caret 口径 = 有无「可展开内容」（插件 hasChildren 同义）：未加载 → 视为可能有；
  // 已加载 → 有任何子项（文件/子目录）即可，不要求含子目录
  private hasChildren(rel: string): boolean {
    const list: HfEntry[] | undefined = this.children.get(rel);
    if (list === undefined) {
      return true;
    }
    return list.length > 0;
  }

  // 扁平行（深度优先；目录恒在前，由页面排序后的 rootEntries + 子层原顺序保证）
  private rows(): HfTreeItem[] {
    const out: HfTreeItem[] = [];
    this.walk('', this.rootEntries, 0, out);
    return out;
  }

  private walk(dirRel: string, entries: HfEntry[], depth: number, out: HfTreeItem[]): void {
    for (const e of entries) {
      out.push(new HfTreeItem(e, depth));
      if (e.isDir && this.isExpanded(e.rel)) {
        const kids: HfEntry[] | undefined = this.children.get(e.rel);
        if (kids !== undefined) {
          this.walk(e.rel, kids, depth + 1, out);
        }
      }
    }
  }

  private loadChildren(e: HfEntry): void {
    const gen: number = this.gen;
    if (this.pending.indexOf(e.rel) < 0) {
      this.pending = this.pending.concat([e.rel]);
    }
    this.failed = this.failed.filter((r: string): boolean => r !== e.rel);
    this.fetchDir(e.rel).then((list: HfEntry[]): void => {
      if (gen !== this.gen) {
        return;
      }
      const next: Map<string, HfEntry[]> = new Map(this.children);
      next.set(e.rel, list);
      this.children = next;
      this.pending = this.pending.filter((r: string): boolean => r !== e.rel);
    }).catch((_err: Error): void => {
      if (gen !== this.gen) {
        return;
      }
      this.pending = this.pending.filter((r: string): boolean => r !== e.rel);
      if (this.failed.indexOf(e.rel) < 0) {
        this.failed = this.failed.concat([e.rel]);
      }
    });
  }

  private toggleExpand(e: HfEntry): void {
    if (this.isExpanded(e.rel)) {
      this.expanded = this.expanded.filter((r: string): boolean => r !== e.rel);
      return;
    }
    this.expanded = this.expanded.concat([e.rel]);
    if (!this.children.has(e.rel)) {
      this.loadChildren(e);
    }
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
  selBox(checked: boolean, rel: string) {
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
    .width(40)
    .height(40)
    .justifyContent(FlexAlign.Center)
    .onClick((): void => {
      this.onToggleSelect(rel);
    })
  }

  @Builder
  treeRow(item: HfTreeItem) {
    Row({ space: 4 }) {
      if (this.multiSelect) {
        this.selBox(this.isSel(item.entry.rel), item.entry.rel)
      }
      // caret（目录）：展开/收起；子项加载中 → 18vp spinner（不可点，防重复请求）；
      // 已加载且无任何子项 → 点状占位。命中区 28vp 宽 × 40vp 高（插件 16px + 触控余量，
      // 图标 18vp：「箭头太小」反馈，14→18 放大）。
      // 独立 onClick 命中：ArkUI 点击落在最内层带 onClick 的组件、不冒泡到行
      // onClick（等价插件 caret e.stopPropagation()：只切展开，不进目录/不选中）。
      Row() {
        if (item.entry.isDir) {
          if (this.isPending(item.entry.rel)) {
            LoadingProgress()
              .width(18)
              .height(18)
              .color(accentColor(this.isDark))
          } else if (!this.hasChildren(item.entry.rel)) {
            Text('·')
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
          } else {
            // 单张 chevron 旋转：▸=0° / ▾=90°（animateTo 150ms EaseOut 驱动）
            Image($r('app.media.chevron_right'))
              .width(18)
              .height(18)
              .fillColor($r('app.color.text_tertiary'))
              .rotate({ angle: this.isExpanded(item.entry.rel) ? 90 : 0 })
          }
        }
      }
      .width(28)
      .height(40)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => {
        if (!item.entry.isDir || this.isPending(item.entry.rel) || !this.hasChildren(item.entry.rel)) {
          return; // 非目录 / 加载中 / 已加载且无子项（点状占位）不可点
        }
        this.getUIContext().animateTo({ duration: 150, curve: Curve.EaseOut }, (): void => {
          this.toggleExpand(item.entry);
        });
      })

      // 树行文件夹图标：展开 = folder_open / 收起 = folder（插件同口径：只有树区分开合，
      // 列表/网格的文件夹行保持 folder）。颜色对齐插件 t.textSecondary（弃 accent 染色）。
      Image(item.entry.isDir
        ? (this.isExpanded(item.entry.rel) ? $r('app.media.folder_open') : $r('app.media.folder'))
        : $r('app.media.file'))
        .width(15)
        .height(15)
        .fillColor($r('app.color.text_secondary'))

      Column({ space: 1 }) {
        Text(item.entry.isDir ? `${item.entry.name} ›` : item.entry.name)
          .fontSize(UiTokens.fsBody)
          .fontWeight(item.entry.isDir ? FontWeight.Medium : FontWeight.Regular)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (!item.entry.isDir) {
          Text([hfFmtBytes(item.entry.size), hfFmtTs(item.entry.updatedAt)]
            .filter((s: string): boolean => s.length > 0).join(' · '))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.isFailed(item.entry.rel)) {
        Text(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsChip)
          .fontColor(accentColor(this.isDark))
          .padding({ left: 8, right: 8, top: 6, bottom: 6 })
          .onClick((): void => {
            this.loadChildren(item.entry);
          })
      }
      Image($r('app.media.icon_card_more'))
        .width(15)
        .height(15)
        .fillColor($r('app.color.text_secondary'))
        .padding(8)
        .bindMenu(this.rowMenu(item.entry))
    }
    .width('100%')
    .padding({ left: 2 + item.depth * HF_TREE_INDENT, right: 2, top: 2, bottom: 2 })
    .borderRadius(10)
    .backgroundColor(this.isSel(item.entry.rel) ? $r('app.color.card_bg') : Color.Transparent)
    .alignItems(VerticalAlign.Center)
    .onTouch((ev: TouchEvent): void => {
      if (ev.type === TouchType.Down) {
        this.lpEntry = item.entry;
      }
    })
    .onClick((): void => {
      if (this.multiSelect) {
        this.onToggleSelect(item.entry.rel);
        return;
      }
      if (item.entry.isDir) {
        this.onEnterDir(item.entry.rel);
      } else {
        this.onRowTap(item.entry);
      }
    })
    .bindContextMenu((): void => {
      this.lpMenuBuilder()
    }, ResponseType.LongPress, contextMenuOptions())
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
          this.onRetryRoot();
        })
      }
      .width('100%')
      .padding(20)
      .borderRadius(UiTokens.cardRadius)
      .backgroundColor($r('app.color.danger_bg'))
      .alignItems(HorizontalAlign.Center)
    } else if (this.loading && this.rootEntries.length === 0) {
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
    } else if (this.rootEntries.length === 0) {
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
      // 「共 N 个条目」计数已上移工具条细行（窄屏），不再在树顶重复
      this.stateBlock()

      if (this.rootEntries.length > 0 && this.errorText.length === 0) {
        List({ space: 2 }) {
          ForEach(this.rows(), (item: HfTreeItem): void => {
            ListItem() {
              this.treeRow(item)
            }
          }, (item: HfTreeItem): string => this.rowKey(item))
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
