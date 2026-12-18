/*
 * 「同步范围」目录选择弹窗（插件 SyncScopeDialog 移植，适配本地引擎）。
 *
 * 交互对齐业界选择性同步（Dropbox Selective sync / OneDrive Choose folders）：
 * **只列文件夹**、每个文件夹一个开关，关掉 = 该文件夹不再同步到本机、云端
 * 文件保留；顶上一个「递归同步子文件夹」总开关（默认开），关掉后只同步所选
 * 文件夹内的直接文件（不进子目录）。任一祖先被关 → 本行显示为关且禁改。
 *
 * 数据源 = 本地引擎：hfListFiles 递归拉取（limit 1000 + cursor 分页，至多 5 页），
 * 条目 rel 推导目录集（fsScopeEntriesToDirs，语义同插件 entriesToDirs）；
 * 不走控制器 /sync/config。
 *
 * 落盘：保存时把目录开关**导出为 include glob**（引擎权威判定在 fsInScope：
 * files 根相对路径全串匹配、* 不跨目录、** 含目录，无 files/ 前缀），
 * selection/recursive 由宿主写回 FileSyncState 供回显。
 *
 * 入口 = 模块级 @Builder + ComponentContent（先例 ManageDialogs.ets）；宿主
 * HumanFilesSyncSettingsSheet 在「同步设置」弹窗内嵌套打开，seq/closer/
 * dispose 幂等由宿主持有（不触碰父弹窗 closer）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { DialogFrame } from '../DialogFrame';
import { AtConnection } from '../../services/ConnectionStore';
import { hfListFiles } from '../../services/AtHumanFiles';
import { HfListOpts, HfListResult } from '../../services/AtHumanFilesModels';
import {
  FsScopeDirNode,
  fsScopeBuildTree,
  fsScopeEntriesToDirs,
  fsScopeFlattenTree,
  fsScopeSelectionToInclude
} from '../../services/local/FileSyncScopeModel';

// ---------- 状态袋（ComponentContent 的 args：捕获打开时的快照） ----------

export class HfScopeBag {
  isDark: boolean = false;
  conn: AtConnection | null = null;
  humanName: string = '';
  // 尺寸口径：比父弹窗（92% / 80%）小一圈，百分比相对屏幕（ComponentContent 语义）
  width: Length = '88%';
  height: Length = '76%';
  // 打开时快照（仅 aboutToAppear 边沿初始化；打开期间宿主重渲染不重置用户改动）
  initialSelection: Map<string, boolean> = new Map();
  initialRecursive: boolean = true;
  onClose: () => void = (): void => {};
  // 保存：目录开关 + 递归 + 导出的 include glob（宿主落盘 + 裁剪 + toast；
  // true = 成功且宿主已关框，false = 失败保持打开）
  onSaved: (selection: Map<string, boolean>, recursive: boolean, include: string[]) => Promise<boolean> =
    async (_s: Map<string, boolean>, _r: boolean, _i: string[]): Promise<boolean> => true;
}

// 内容根节点：尺寸/圆角/玻璃材质随根节点提供（BaseDialogOptions 无这些字段），
// 内部表单走 DialogFrame（标题吸顶、内容滚动、底部按钮固定）。
@Builder
export function hfScopeDialogBuilder(bag: HfScopeBag) {
  Column() {
    HumanFilesSyncScopeDialog({
      isDark: bag.isDark,
      conn: bag.conn,
      humanName: bag.humanName,
      initialSelection: bag.initialSelection,
      initialRecursive: bag.initialRecursive,
      onClose: (): void => {
        bag.onClose();
      },
      onSaved: (s: Map<string, boolean>, r: boolean, i: string[]): Promise<boolean> => {
        return bag.onSaved(s, r, i);
      }
    })
  }
  .width(bag.width)
  .height(bag.height)
  .borderRadius(20)
  .clip(true)
  .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
}

// ---------- 行模型（@State 数组引用替换驱动重渲） ----------

class ScopeRowModel {
  path: string;
  name: string;
  depth: number;
  on: boolean;
  disabled: boolean;
  isRoot: boolean;

  constructor(path: string, name: string, depth: number, on: boolean, disabled: boolean, isRoot: boolean) {
    this.path = path;
    this.name = name;
    this.depth = depth;
    this.on = on;
    this.disabled = disabled;
    this.isRoot = isRoot;
  }
}

// ---------- 弹窗组件 ----------

@Component
export struct HumanFilesSyncScopeDialog {
  @Prop isDark: boolean = false;
  conn: AtConnection | null = null;
  humanName: string = '';
  initialSelection: Map<string, boolean> = new Map();
  initialRecursive: boolean = true;
  onClose: () => void = (): void => {};
  onSaved: (selection: Map<string, boolean>, recursive: boolean, include: string[]) => Promise<boolean> =
    async (_s: Map<string, boolean>, _r: boolean, _i: string[]): Promise<boolean> => true;

  @State private rows: ScopeRowModel[] = [];
  @State private loading: boolean = true;
  @State private selection: Map<string, boolean> = new Map();
  @State private recursive: boolean = true;
  @State private saving: boolean = false;

  // 目录树（dirs 变化时同步重建；非响应式，rows 才是重渲载体）
  private tree: FsScopeDirNode[] = [];
  private nodeIndex: Map<string, FsScopeDirNode> = new Map();
  private live: boolean = true;

  aboutToAppear(): void {
    // 只在打开边沿用配置初始化（插件 wasOpen 同语义）
    this.selection = new Map(this.initialSelection);
    this.recursive = this.initialRecursive;
    this.rebuildRows();
    void this.loadDirs();
  }

  aboutToDisappear(): void {
    this.live = false;
  }

  // ---------- 数据 ----------

  // 递归拉取（limit 1000 + cursor 续传，至多 5 页 = 5000 条目上限）→ 目录集
  private async loadDirs(): Promise<void> {
    if (this.conn === null || this.humanName.length === 0) {
      this.loading = false;
      this.rebuildRows();
      return;
    }
    this.loading = true;
    const rels: string[] = [];
    let cursor: string = '';
    try {
      for (let page = 0; page < 5; page += 1) {
        const o: HfListOpts = new HfListOpts();
        o.recursive = true;
        o.limit = 1000;
        o.cursor = cursor;
        const r: HfListResult = await hfListFiles(this.conn, this.humanName, '', o);
        for (const e of r.entries) {
          rels.push(e.rel);
        }
        cursor = r.nextKey;
        if (cursor.length === 0) {
          break;
        }
      }
      if (!this.live) {
        return;
      }
      const dirs: string[] = fsScopeEntriesToDirs(rels);
      this.tree = fsScopeBuildTree(dirs);
      this.nodeIndex = new Map<string, FsScopeDirNode>();
      this.indexTree(this.tree);
      this.loading = false;
      this.rebuildRows();
    } catch (e) {
      if (!this.live) {
        return;
      }
      this.tree = [];
      this.nodeIndex = new Map<string, FsScopeDirNode>();
      this.loading = false;
      this.rebuildRows();
    }
  }

  private indexTree(nodes: FsScopeDirNode[]): void {
    for (const n of nodes) {
      this.nodeIndex.set(n.path, n);
      this.indexTree(n.children);
    }
  }

  private allDirPaths(): string[] {
    return fsScopeFlattenTree(this.tree);
  }

  // 键缺失 = 开（旧配置空 Map = 全选）
  private isOn(p: string): boolean {
    return this.selection.get(p) !== false;
  }

  /** 任一祖先被关 → 本行显示为关且禁改（父级已不同步）。 */
  private ancestorOff(p: string): boolean {
    if (p !== '' && !this.isOn('')) {
      return true;
    }
    const segs: string[] = p.split('/');
    for (let i = 1; i < segs.length; i += 1) {
      if (!this.isOn(segs.slice(0, i).join('/'))) {
        return true;
      }
    }
    return false;
  }

  private rebuildRows(): void {
    const out: ScopeRowModel[] = [];
    out.push(new ScopeRowModel('', t($r('app.string.at_filesync_scope_root')), 0,
      this.isOn(''), false, true));
    for (const d of this.allDirPaths()) {
      const node: FsScopeDirNode | undefined = this.nodeIndex.get(d);
      const off: boolean = this.ancestorOff(d);
      out.push(new ScopeRowModel(d,
        node !== undefined ? node.name : d,
        node !== undefined ? node.depth : 0,
        this.isOn(d) && !off, off, false));
    }
    this.rows = out;
  }

  // ---------- 交互 ----------

  // 整枝开关：本行 + 该子树全部 = next（新 Map 引用驱动重渲）
  private onRowToggle(row: ScopeRowModel, v: boolean): void {
    if (row.disabled) {
      return;
    }
    const out: Map<string, boolean> = new Map(this.selection);
    out.set(row.path, v);
    if (row.isRoot) {
      for (const d of this.allDirPaths()) {
        out.set(d, v);
      }
    } else {
      const node: FsScopeDirNode | undefined = this.nodeIndex.get(row.path);
      if (node !== undefined) {
        for (const d of fsScopeFlattenTree([node])) {
          out.set(d, v);
        }
      }
    }
    this.selection = out;
    this.rebuildRows();
  }

  private doSave(): void {
    if (this.saving) {
      return;
    }
    this.saving = true;
    const inc: string[] = fsScopeSelectionToInclude(this.selection, this.recursive, this.allDirPaths());
    void this.onSaved(this.selection, this.recursive, inc).then((ok: boolean): void => {
      if (!ok) {
        this.saving = false;
      }
    }).catch((): void => {
      this.saving = false;
    });
  }

  private onCount(): number {
    let n: number = 0;
    for (const d of this.allDirPaths()) {
      if (this.isOn(d)) {
        n += 1;
      }
    }
    return n;
  }

  // ---------- 视图 ----------

  @Builder
  scopeRow(row: ScopeRowModel) {
    Row({ space: 8 }) {
      Text(row.name)
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(row.isRoot ? FontWeight.Bold : FontWeight.Regular)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: row.on })
        .selectedColor(accentColor(this.isDark))
        .enabled(!row.disabled)
        .onChange((v: boolean): void => {
          this.onRowToggle(row, v);
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 8 + row.depth * 16, right: 8, top: 6, bottom: 6 })
    .constraintSize({ minHeight: 44 })
    .border({ width: { bottom: 1 }, color: $r('app.color.line') })
  }

  @Builder
  body() {
    Column({ space: 12 }) {
      // 递归总开关 + 说明
      Row({ space: 12 }) {
        Column({ space: 2 }) {
          Text(t($r('app.string.at_filesync_scope_recursive')))
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary_strong'))
          Text(this.recursive ? t($r('app.string.at_filesync_scope_recursive_on'))
            : t($r('app.string.at_filesync_scope_recursive_off')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Toggle({ type: ToggleType.Switch, isOn: this.recursive })
          .selectedColor(accentColor(this.isDark))
          .onChange((v: boolean): void => {
            this.recursive = v;
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      // 统计行
      Text(this.loading ? t($r('app.string.at_filesync_scope_loading'))
        : tf($r('app.string.at_filesync_scope_count'), this.allDirPaths().length, this.onCount()))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      // 树列表（独立滚动，上限 384vp ≈ 插件 52vh）
      Scroll() {
        Column() {
          if (!this.loading && this.allDirPaths().length === 0) {
            Text(t($r('app.string.at_filesync_scope_empty')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .padding(8)
              .width('100%')
          }
          ForEach(this.rows, (row: ScopeRowModel): void => {
            this.scopeRow(row)
          }, (row: ScopeRowModel): string =>
            `s:${row.path}:${row.on ? 1 : 0}:${row.disabled ? 1 : 0}`)
        }
        .width('100%')
      }
      .scrollBar(BarState.Auto)
      .constraintSize({ maxHeight: 384 })
      .width('100%')
      .padding({ left: 4, right: 4, top: 6, bottom: 6 })
      .borderRadius(8)
      .border({ width: 1, color: $r('app.color.line'), radius: 8 })
      // 底部说明
      Text(t($r('app.string.at_filesync_scope_hint')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  footer() {
    Row({ space: 12 }) {
      Button(t($r('app.string.common_cancel')))
        .layoutWeight(1)
        .height(44)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(10)
        .onClick((): void => {
          this.onClose();
        })
      Button(t($r('app.string.common_save')))
        .layoutWeight(1)
        .height(44)
        .fontSize(UiTokens.fsBody)
        .fontColor('#FFFFFF')
        .backgroundColor(accentColor(this.isDark))
        .borderRadius(10)
        .enabled(!this.saving)
        .onClick((): void => {
          this.doSave();
        })
    }
    .width('100%')
  }

  build() {
    DialogFrame({
      title: t($r('app.string.at_filesync_scope_title')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.body();
      },
      actions: (): void => {
        this.footer();
      }
    })
  }
}
