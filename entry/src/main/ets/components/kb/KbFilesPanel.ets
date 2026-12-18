/*
 * 知识库 · 文件浏览 + 预览（1:1 对齐插件 kb/RemoteKbView.tsx 文件区 + kb/parts.tsx）：
 *   左栏（宽屏 10/24）= 四分组（档案/日记/知识库/文件，恒显示，empty 显示「—」）+
 *     工作区目录树（懒加载一级 kb/{a}/ls，深度 6，扁平化渲染）+
 *     空态「该 Agent 暂无知识文件」/ gated 说明；
 *   右栏（14/24）= 预览卡（标题=文件名 / 下载 / 加载中 / 错误 / 空 / Markdown）。
 * 取数归本面板（树/目录），经 onTreeChange / onTreeErr 上报外壳（状态芯片 + 错误行）；
 * 预览内容由壳 openRemoteFile 下发（pv*）。重取触发（壳 seq）：
 *   agentSeq=换 Agent（清树+目录缓存后取）；bundleSeq=刷新/进页/连接变化；pollSeq=30s 静默。
 */
import { common } from '@kit.AbilityKit';
import { t, tf } from '../../services/I18n';
import { AtConnection, connLabel } from '../../services/ConnectionStore';
import { describeAtError } from '../../services/ConnectionService';
import { KbTree, KbFileItem, KbDirItem, fetchKbTree, fetchKbDir } from '../../services/AtKnowledge';
import { UiTokens } from '../../theme/UiTokens';
import { BP_2COL } from '../../theme/Breakpoints';
import { accentBgColor, accentColor } from '../../theme/Accent';
import { Markdown, MarkdownOptions } from '../../vendor/markdown/Index';
import { latexBlock, latexInline } from '../../vendor/markdown/src/main/ets/core/plugins/latex';
import { saveBytesToCache, saveCachedFileWithPicker, safeNameOf, storageFailText } from '../../services/MediaActions';
import { utf8ToBytes } from '../../services/local/AtLocalCore';
import { kbPathSeg2 } from './KbLayout2d';
import { KbFileGroup, kbErrLine } from './KbParts';
import { showToast } from '../PromptUtil';

const DIR_MAX_DEPTH: number = 6;

class KbDirEntry {
  loading: boolean = false;
  error: string = '';
  files: KbFileItem[] = [];
  dirs: KbDirItem[] = [];
}

class KbFileGroupModel {
  key: string = '';
  label: string = '';
  color: ResourceColor = $r('app.color.text_secondary');
  files: KbFileItem[] = [];
  limit: number = 0;
}

// 目录树扁平化行（避免递归自定义组件）：0=目录 1=文件 3=空 4=错误
class KbDirRow {
  kind: number = 0;
  depth: number = 0;
  path: string = '';
  label: string = '';
  symlink: boolean = false;
  expanded: boolean = false;
  openable: boolean = true;
  selected: boolean = false;
  error: string = '';
}

@Component
export struct KbFilesPanel {
  @Prop conn: AtConnection | null = null;
  @Prop selAgent: string = '';
  @Prop isDark: boolean = false;
  @Prop pageW: number = 0;
  @Prop gated: boolean = false;
  @Prop agentRuntime: string = '';
  @Prop pvLoading: boolean = false;
  @Prop pvErr: string = '';
  @Prop pvTitle: string = '';
  @Prop pvPath: string = '';
  @Prop pvText: string = '';
  @Prop @Watch('onAgentSeq') agentSeq: number = 0;
  @Prop @Watch('onBundleSeq') bundleSeq: number = 0;
  @Prop @Watch('onPollSeq') pollSeq: number = 0;
  onOpenFile: (agent: string, path: string) => void = (): void => {};
  onTreeChange: (tree: KbTree | null) => void = (tr: KbTree | null): void => {};
  onTreeErr: (msg: string) => void = (msg: string): void => {};

  @State tree: KbTree | null = null;
  @State treeLoading: boolean = true;
  @State dirCache: Record<string, KbDirEntry> = {};
  @State expandedDirs: string[] = [];
  private disposed: boolean = false;

  aboutToAppear(): void {
    this.onBundleSeq();
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  onAgentSeq(): void {
    // 换 Agent：清树 + 目录缓存（插件 [agent] effect 同口径）
    this.tree = null;
    this.treeLoading = true;
    this.dirCache = {};
    this.expandedDirs = [];
    this.onTreeChange(null);
    this.onTreeErr('');
    this.bundleLoad();
  }

  onBundleSeq(): void {
    const c: AtConnection | null = this.conn;
    if (c === null || this.selAgent === '') {
      return;
    }
    if (this.gated) {
      this.clearGated();
      return;
    }
    void this.loadTree(c, this.selAgent, false);
  }

  onPollSeq(): void {
    const c: AtConnection | null = this.conn;
    if (c === null || this.selAgent === '') {
      return;
    }
    void this.loadTree(c, this.selAgent, true);
  }

  private clearGated(): void {
    this.tree = null;
    this.treeLoading = false;
    this.onTreeChange(null);
    this.onTreeErr('');
  }

  private bundleLoad(): void {
    const c: AtConnection | null = this.conn;
    if (c === null || this.selAgent === '' || this.gated) {
      return;
    }
    void this.loadTree(c, this.selAgent, false);
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private errText(c: AtConnection | null, e: Error): string {
    if (c === null) {
      return String(e);
    }
    return describeAtError(connLabel(c), e instanceof Error ? e : new Error(String(e)));
  }

  private async loadTree(c: AtConnection, agent: string, silent: boolean): Promise<void> {
    if (!silent) {
      this.treeLoading = true;
    }
    try {
      const tr: KbTree = await fetchKbTree(c, agent);
      if (this.disposed || agent !== this.selAgent) {
        return;
      }
      this.tree = tr;
      this.treeLoading = false;
      this.onTreeErr('');
      this.onTreeChange(tr);
    } catch (e) {
      if (this.disposed || agent !== this.selAgent) {
        return;
      }
      this.tree = null;
      this.treeLoading = false;
      const msg: string = this.errText(c, e as Error);
      this.onTreeErr(msg);
      if (!silent) {
        this.toast(msg);
      }
      this.onTreeChange(null);
    }
  }

  private async loadDir(path: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.selAgent === '') {
      return;
    }
    const agent: string = this.selAgent;
    const next: Record<string, KbDirEntry> = {};
    for (const k of Object.keys(this.dirCache)) {
      next[k] = this.dirCache[k];
    }
    const entry: KbDirEntry = new KbDirEntry();
    entry.loading = true;
    next[path] = entry;
    this.dirCache = next;
    try {
      const dl = await fetchKbDir(c, agent, path);
      if (this.disposed || agent !== this.selAgent) {
        return;
      }
      entry.loading = false;
      entry.files = dl.files;
      entry.dirs = dl.dirs;
      this.dirCache = next;
    } catch (e) {
      if (this.disposed || agent !== this.selAgent) {
        return;
      }
      entry.loading = false;
      entry.error = this.errText(c, e as Error);
      this.dirCache = next;
    }
  }

  private entryOf(path: string): KbDirEntry | null {
    const e: KbDirEntry | undefined = this.dirCache[path];
    return e === undefined ? null : e;
  }

  private isExpanded(path: string): boolean {
    return this.expandedDirs.indexOf(path) >= 0;
  }

  private dirLoading(path: string): boolean {
    const e: KbDirEntry | null = this.entryOf(path);
    return e !== null && e.loading;
  }

  private toggleDir(path: string, depth: number): void {
    if (depth >= DIR_MAX_DEPTH) {
      return;
    }
    if (this.isExpanded(path)) {
      const out: string[] = [];
      for (const p of this.expandedDirs) {
        if (p !== path) {
          out.push(p);
        }
      }
      this.expandedDirs = out;
      return;
    }
    const out: string[] = this.expandedDirs.slice();
    out.push(path);
    this.expandedDirs = out;
    if (this.entryOf(path) === null) {
      void this.loadDir(path);
    }
  }

  // ---------- 分组（插件四分类口径） ----------

  private fileGroups(): KbFileGroupModel[] {
    const out: KbFileGroupModel[] = [];
    const profile: KbFileGroupModel = new KbFileGroupModel();
    profile.key = 'profile';
    profile.label = t($r('app.string.at_knowledge_group_profile'));
    profile.color = $r('app.color.status_warning');
    const files: KbFileGroupModel = new KbFileGroupModel();
    files.key = 'file';
    files.label = t($r('app.string.at_knowledge_group_file'));
    files.color = $r('app.color.status_idle');
    files.limit = 40;
    const dailyMap: Map<string, KbFileGroupModel> = new Map<string, KbFileGroupModel>();
    const digestMap: Map<string, KbFileGroupModel> = new Map<string, KbFileGroupModel>();
    const tr: KbTree | null = this.tree;
    if (tr !== null) {
      for (const f of tr.files) {
        if (f.category === 'profile') {
          profile.files.push(f);
        } else if (f.category === 'daily') {
          const key: string = kbPathSeg2(f.path);
          if (!dailyMap.has(key)) {
            const g: KbFileGroupModel = new KbFileGroupModel();
            g.key = key;
            g.label = key === 'top'
              ? tf($r('app.string.at_knowledge_group_daily'), t($r('app.string.at_knowledge_group_daily_top')))
              : tf($r('app.string.at_knowledge_group_daily'), key);
            g.color = $r('app.color.stat_running');
            g.limit = 80;
            dailyMap.set(key, g);
          }
          const dg: KbFileGroupModel | undefined = dailyMap.get(key);
          if (dg !== undefined) {
            dg.files.push(f);
          }
        } else if (f.category === 'digest') {
          const key: string = kbPathSeg2(f.path).toLowerCase();
          if (!digestMap.has(key)) {
            const g: KbFileGroupModel = new KbFileGroupModel();
            g.key = key;
            g.label = key === 'top'
              ? tf($r('app.string.at_knowledge_group_digest'), t($r('app.string.at_knowledge_group_daily_top')))
              : tf($r('app.string.at_knowledge_group_digest'), key);
            g.color = $r('app.color.wf_purple');
            digestMap.set(key, g);
          }
          const gg: KbFileGroupModel | undefined = digestMap.get(key);
          if (gg !== undefined) {
            gg.files.push(f);
          }
        } else {
          files.files.push(f);
        }
      }
    }
    out.push(profile);
    const dailyKeys: string[] = Array.from(dailyMap.keys());
    dailyKeys.sort((a: string, b: string): number => b.localeCompare(a));
    for (const k of dailyKeys) {
      const gv: KbFileGroupModel | undefined = dailyMap.get(k);
      if (gv !== undefined) {
        out.push(gv);
      }
    }
    const digestKeys: string[] = Array.from(digestMap.keys());
    digestKeys.sort((a: string, b: string): number => a.localeCompare(b));
    for (const k of digestKeys) {
      const gw: KbFileGroupModel | undefined = digestMap.get(k);
      if (gw !== undefined) {
        out.push(gw);
      }
    }
    out.push(files);
    return out;
  }

  // ---------- 目录树扁平化 ----------

  private dirRows(): KbDirRow[] {
    const out: KbDirRow[] = [];
    const tr: KbTree | null = this.tree;
    if (tr === null) {
      return out;
    }
    for (const d of tr.dirs) {
      this.appendDirRows(out, d, 0);
    }
    return out;
  }

  private appendDirRows(out: KbDirRow[], dir: KbDirItem, depth: number): void {
    const row: KbDirRow = new KbDirRow();
    row.kind = 0;
    row.depth = depth;
    row.path = dir.path;
    row.label = dir.name;
    row.symlink = dir.symlink;
    row.expanded = this.isExpanded(dir.path);
    const child: KbDirEntry | null = this.entryOf(dir.path);
    out.push(row);
    if (!row.expanded) {
      return;
    }
    if (child === null) {
      return;
    }
    if (child.loading) {
      return;
    }
    if (child.error !== '') {
      const er: KbDirRow = new KbDirRow();
      er.kind = 4;
      er.depth = depth;
      er.error = child.error;
      out.push(er);
      return;
    }
    if (child.dirs.length === 0 && child.files.length === 0) {
      const em: KbDirRow = new KbDirRow();
      em.kind = 3;
      em.depth = depth;
      out.push(em);
      return;
    }
    for (const cd of child.dirs) {
      this.appendDirRows(out, cd, depth + 1);
    }
    const selected: string = this.pvPath;
    for (const f of child.files) {
      const fr: KbDirRow = new KbDirRow();
      fr.kind = 1;
      fr.depth = depth;
      fr.path = f.path;
      fr.label = f.name;
      fr.openable = f.openable;
      fr.selected = selected === f.path;
      out.push(fr);
    }
  }

  private dirCount(): number {
    return this.tree !== null ? this.tree.dirs.length : 0;
  }

  private treeFileCount(): number {
    return this.tree !== null ? this.tree.files.length : 0;
  }

  // ---------- UI ----------

  build() {
    if (this.pageW >= BP_2COL) {
      Row() {
        Column() {
          this.filesCard()
        }
        .layoutWeight(10)
        .alignItems(HorizontalAlign.Start)
        Column() {
          this.previewCard()
        }
        .layoutWeight(14)
        .margin({ left: 12 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
    } else {
      Column() {
        this.filesCard()
        this.previewCard()
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  filesCard() {
    Column() {
      Text(t($r('app.string.at_knowledge_chip_files')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
      if (this.gated) {
        Column() {
          // 插件 RuntimeNotice（antd Alert info；仓内无 info_bg token，同 WorkerEnvPanel 口径
          // 用 card_bg 底 + line 边框中性条）
          Text(tf($r('app.string.at_knowledge_runtime_only'), this.agentRuntime !== '' ? this.agentRuntime : '—'))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .padding({ left: 10, right: 10, top: 8, bottom: 8 })
            .borderRadius(6)
            .backgroundColor($r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line') })
            .margin({ bottom: 8 })
          // 插件 antd.Empty（simple 图 + 居中 description，margin 24 0）
          Text(tf($r('app.string.at_knowledge_gated'), this.agentRuntime !== '' ? this.agentRuntime : '—'))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .margin({ top: 24, bottom: 24 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .margin({ top: 8 })
      } else if (this.tree === null && this.treeLoading) {
        Row() {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(accentColor(this.isDark))
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 30, bottom: 30 })
      } else {
        ForEach(this.fileGroups(), (g: KbFileGroupModel): void => {
          KbFileGroup({
            groupTitle: g.label,
            groupColor: g.color,
            files: g.files,
            selectedPath: this.pvPath,
            limit: g.limit,
            onSelect: (path: string): void => {
              this.onOpenFile(this.selAgent, path);
            }
          })
        }, (g: KbFileGroupModel): string => g.key)
        if (this.tree !== null && this.dirCount() > 0) {
          Row() {
            Row()
              .width(7)
              .height(7)
              .borderRadius(3.5)
              .backgroundColor($r('app.color.status_idle'))
            Text(t($r('app.string.at_knowledge_dirs')))
              .fontSize(UiTokens.fsSecondary)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: 5 })
            Text(`(${this.dirCount()})`)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ left: 4 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .margin({ bottom: 4 })
          ForEach(this.dirRows(), (row: KbDirRow): void => {
            this.dirRowView(row)
          }, (row: KbDirRow): string => `${row.kind}#${row.path}#${row.depth}#${row.label}`)
        }
        if (this.tree !== null && this.treeFileCount() === 0) {
          Text(t($r('app.string.at_knowledge_no_files')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .margin({ top: 30, bottom: 30 })
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
  }

  @Builder
  dirRowView(row: KbDirRow) {
    if (row.kind === 0) {
      Row() {
        Image(row.expanded ? $r('app.media.chevron_down') : $r('app.media.chevron_right'))
          .width(10)
          .height(10)
          .fillColor($r('app.color.text_tertiary'))
        Image(row.symlink ? $r('app.media.link') : $r('app.media.folder'))
          .width(12)
          .height(12)
          .fillColor($r('app.color.text_tertiary'))
          .margin({ left: 4 })
        Text(row.label)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 4 })
        if (this.dirLoading(row.path)) {
          Text(' …')
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: row.depth * 14 + 4, right: 4, top: 2, bottom: 2 })
      .onClick((): void => {
        this.toggleDir(row.path, row.depth);
      })
    } else if (row.kind === 1) {
      Row() {
        Row()
          .width(10)
        if (row.openable) {
          Image($r('app.media.file_text'))
            .width(12)
            .height(12)
            .fillColor($r('app.color.text_tertiary'))
        } else {
          Text('✕')
            .fontSize(10)
            .fontColor($r('app.color.status_error'))
            .width(12)
            .textAlign(TextAlign.Center)
        }
        Text(row.label)
          .fontSize(UiTokens.fsCaption)
          .fontColor(row.selected ? accentColor(this.isDark) : $r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 4 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: row.depth * 14 + 18, right: 4, top: 2, bottom: 2 })
      .backgroundColor(row.selected ? accentBgColor(this.isDark) : Color.Transparent)
      .opacity(row.openable ? 1 : 0.55)
      .onClick((): void => {
        if (row.openable) {
          this.onOpenFile(this.selAgent, row.path);
        }
      })
    } else if (row.kind === 3) {
      Text(t($r('app.string.at_knowledge_dir_empty')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ left: row.depth * 14 + 18, top: 2, bottom: 2 })
    } else {
      Row() {
        kbErrLine(row.error)
      }
      .width('100%')
      .padding({ left: row.depth * 14 + 18 })
    }
  }

  @Builder
  previewCard() {
    Column() {
      Row() {
        Text(this.pvTitle !== '' ? this.pvTitle : t($r('app.string.at_knowledge_preview')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.pvTitle !== '' && !this.pvLoading && this.pvErr === '' && this.pvText !== '') {
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(t($r('app.string.common_download')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
          }
          .height(28)
          .padding({ left: 10, right: 10 })
          .borderRadius(14)
          .backgroundColor($r('app.color.card_bg'))
          .onClick((): void => {
            void this.downloadPreview();
          })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.pvLoading) {
        Row() {
          LoadingProgress()
            .width(18)
            .height(18)
            .color(accentColor(this.isDark))
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 40, bottom: 40 })
      } else if (this.pvErr !== '') {
        Row() {
          kbErrLine(this.pvErr)
        }
        .width('100%')
        .margin({ top: 8 })
      } else if (this.pvText === '') {
        Text(t($r('app.string.at_knowledge_preview_empty')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 40, bottom: 40 })
      } else {
        Scroll() {
          Markdown({ content: this.pvText, options: this.kbMdOptionsOf() })
            .width('100%')
        }
        .width('100%')
        .constraintSize({ maxHeight: 420 })
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
        .margin({ top: 8 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: this.pageW >= BP_2COL ? 0 : 12 })
  }

  private kbMdOptionsOf(): MarkdownOptions {
    const o: MarkdownOptions = {
      darkMode: this.isDark,
      extensions: [latexBlock(), latexInline()]
    };
    return o;
  }

  private async downloadPreview(): Promise<void> {
    if (this.pvText === '' || this.pvTitle === '') {
      return;
    }
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const name: string = safeNameOf(this.pvTitle, 'file');
      const saved: string = saveBytesToCache(ctx, utf8ToBytes(this.pvText), name);
      await saveCachedFileWithPicker(ctx, saved, name);
    } catch (e) {
      this.toast(storageFailText(e as Error, t($r('app.string.at_chat_action_failed'))));
    }
  }
}
