/*
 * WorkerWorkspaceFilesPanel.ets —— per-Worker「工作区文件」卡面板（知识库；
 * 插件 components/WorkerWorkspaceFilesPanel.tsx 1:1 移植，参照源只读；
 * 端点与版本门正源 services/team/teamWorkspaceFiles.ets，经 AtTeam 导出）。
 *
 * 契约（上游 controller worker_workspace_files.go）：
 * - 允许列表（validateKbPath）：仅 MEMORY.md / memory/** / digest/** 可达
 *   （路径 ≤ 4 段；点路径 / 绝对路径 / ".." 上游 400 透传）。
 * - 版本门：入口卡（TeamWorkerDetail resCards）已由 probeWorkspaceFilesSupported
 *   门控；面板内 404 兜底降级为一行提示（会话内控制器降级 / 越权时不弹错）。
 * - 502 = worker 容器不可达（未就绪）→ 提示先拉起 worker。
 * - 写：现有文件带 If-Match（读回的 ETag），409 = 读后被改 → 提示重读；
 *   L2 无 readwrite 权 → 403 原样提示。
 *
 * 交互口径（与 Web 面板同源）：
 * - 根目录本地合成三项（MEMORY.md / memory / digest，controller validateKbPath
 *   拒空 path → 400，见 wfRootEntries），不发空 path 请求；进子目录才请求
 *   （path 相对、无前导 "/"）；
 * - 面包屑（根目录 + 逐级目录）+ 刷新；列表分页（PAGE_SIZE=200）滚动 + 加载更多；
 * - 选中文件：文本（text/csv/缺省 preview_kind）预览 / 编辑（TextArea）；
 *   其余 kind（image/pdf/binary）只给下载；
 * - 保存后 ETag 接棒（连续保存用新值，否则必 409）+ 刷新目录；
 * - 下载（Web Blob→objectURL→a.click 换成仓内先例）：字节落缓存
 *   （saveBytesToCache 空间预检）→ picker 系统保存对话框
 *   （saveCachedFileWithPicker，ArtifactsPage onFileDownload 同形；
 *   false = 用户取消不提示）。
 * - 成功/失败走内联 msg 行（WorkerToolsPanel setMsg 同款，不用真 toast）。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import {
  WfEntry, WfTreePage, WfFileContent, WfWriteResult,
  listWorkspaceFiles, readWorkspaceFile, writeWorkspaceFile,
  downloadWorkspaceFile, httpStatusOf, wfRootEntries
} from '../services/AtTeam';
import { saveBytesToCache, saveCachedFileWithPicker, storageFailText } from '../services/MediaActions';
import { hostContext } from '../services/HostContext';

// 目录分页步长（Web PAGE_SIZE 同值；上限 500 由服务侧 clamp）
const WF_PAGE_SIZE: number = 200;
// 预览区最大高度 vp（Web pre maxHeight 320 同值）
const WF_PREVIEW_MAX_H: number = 320;
// 列表区最大高度 vp（Web 列表 maxHeight 280 同值）
const WF_LIST_MAX_H: number = 280;
// 编辑区高度 vp（Web textarea rows=12 同视觉量级）
const WF_EDIT_H: number = 180;

// 文本可读/可编辑的 preview_kind（Web isEditableKind 同判：text|csv|缺失）
function isEditableKind(k: string): boolean {
  return k === 'text' || k === 'csv' || k.length === 0;
}

// 大小显示（Web fmtSize 同口径；缺失不显）
function fmtSize(size: number, sizeSet: boolean): string {
  if (!sizeSet) {
    return '';
  }
  if (size < 1024) {
    return `${size} B`;
  }
  if (size < 1024 * 1024) {
    return `${(size / 1024).toFixed(1)} KB`;
  }
  return `${(size / 1024 / 1024).toFixed(1)} MB`;
}

@Component
export struct WorkerWorkspaceFilesPanel {
  // 所属 Worker（单 Worker 上下文，无选择器——Web worker prop 同语义）
  workerName: string = '';
  // 写成功后回调（宿主页面静默重取）
  onChanged: () => void = (): void => {};

  // 当前目录（'' = 根：MEMORY.md / memory/ / digest/）
  @State dir: string = '';
  @State entries: WfEntry[] = [];
  @State hasMore: boolean = false;
  @State cursor: string = '';
  @State loading: boolean = false;
  @State loadError: string = '';
  // 选中条目（预览/编辑/下载；directory = 仅作面包屑态，文件区不渲染）
  @State selected: WfEntry | null = null;
  // 选中文件内容（文本类；二进制恒空 = 只给下载）
  @State content: string = '';
  @State etag: string = '';
  @State fileLoading: boolean = false;
  @State fileError: string = '';
  @State editing: boolean = false;
  @State draft: string = '';
  // '' | 'save'（在途互斥；Web 单 busy 标志同语义——仅保存/取消受其约束）
  @State busy: string = '';
  @State msgKind: string = '';   // '' | 'ok' | 'err'
  @State msgText: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private conn: AtConnection | null = null;
  private cancelled: boolean = false;
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx);
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    void this.initPanel();
  }

  aboutToDisappear(): void {
    this.cancelled = true;
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async initPanel(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    if (!this.cancelled) {
      void this.loadDir(false);
    }
  }

  private setMsg(kind: string, text: string): void {
    this.msgKind = kind;
    this.msgText = text;
  }

  // 错误 → 人话（禁裸码）。st = httpStatusOf：0 = 网络/本地错误（classifyError
  // 已给友好文案，直用）；预期外状态码给通用重试文案。
  // site：'load' = 目录列表 / 'file' = 文件读 / 'save' = 保存 / 'download' = 下载
  private failText(st: number, site: string, err: Error): string {
    if (st === 0) {
      return err.message.length > 0 ? err.message : t($r('app.string.at_chat_action_failed'));
    }
    if (st === 502) {
      // worker 容器不可达（未就绪）→ 提示先拉起 worker
      return t($r('app.string.at_wfs_err_unreachable'));
    }
    if (site === 'save') {
      if (st === 400) {
        return t($r('app.string.at_wfs_err_save_bad'));
      }
      if (st === 403) {
        return t($r('app.string.at_wfs_err_noperm'));
      }
      if (st === 409) {
        return t($r('app.string.at_wfs_err_conflict'));
      }
      return t($r('app.string.at_chat_action_failed'));
    }
    if (st === 400) {
      // 路径越允许列表（memory/、digest/）或分页游标过期
      return t($r('app.string.at_wfs_err_badreq'));
    }
    if (st === 404) {
      // 列表 404 = 版本门兜底（会话中途降级）；文件/下载 404 = 文件不存在
      return site === 'load' ? t($r('app.string.at_wfs_err_nosupport'))
        : t($r('app.string.at_wfs_err_notfound'));
    }
    return t($r('app.string.at_chat_action_failed'));
  }

  // ---------- 目录（分页） ----------

  private async loadDir(append: boolean): Promise<void> {
    // 根目录：本地合成三项（controller validateKbPath 拒空 path → 400，
    // 见 wfRootEntries）——不发空 path 请求；刷新 = 重合成。子目录才走网络
    // （path 相对、无前导 "/"）。
    if (this.dir.length === 0) {
      if (!append) {
        this.loadError = '';
      }
      this.entries = wfRootEntries();
      this.hasMore = false;
      this.cursor = '';
      return;
    }
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.loading = true;
    if (!append) {
      this.loadError = '';
      this.entries = [];
      this.hasMore = false;
      this.cursor = '';
    }
    try {
      const page: WfTreePage =
        await listWorkspaceFiles(c, this.workerName, this.dir, this.cursor, WF_PAGE_SIZE);
      if (this.cancelled) {
        return;
      }
      if (append) {
        const next: WfEntry[] = [];
        for (const e of this.entries) {
          next.push(e);
        }
        for (const e of page.entries) {
          next.push(e);
        }
        this.entries = next;
      } else {
        this.entries = page.entries;
      }
      this.hasMore = page.hasMore;
      this.cursor = page.nextCursor;
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      this.loadError = this.failText(httpStatusOf(err), 'load', err);
    } finally {
      if (!this.cancelled) {
        this.loading = false;
      }
    }
  }

  private goToDir(dir: string): void {
    if (dir === this.dir) {
      return;
    }
    this.dir = dir;
    void this.loadDir(false);
  }

  // 面包屑段（'' = 根 → 无段；Web crumbs 同形）
  private crumbsOf(): string[] {
    const out: string[] = [];
    if (this.dir.length > 0) {
      const parts: string[] = this.dir.split('/');
      for (const p of parts) {
        if (p.length > 0) {
          out.push(p);
        }
      }
    }
    return out;
  }

  private crumbPathOf(i: number): string {
    return this.crumbsOf().slice(0, i + 1).join('/');
  }

  // ---------- 选中文件（目录导航 / 文本预览·编辑 / 二进制下载） ----------

  private async openFile(entry: WfEntry): Promise<void> {
    this.selected = entry;
    this.editing = false;
    this.draft = '';
    this.fileError = '';
    this.setMsg('', '');
    if (entry.kind === 'directory') {
      // 进子目录：切 dir 并重拉列表（Web setDir → effect loadDir 同语义）
      this.goToDir(entry.path);
      return;
    }
    if (!isEditableKind(entry.previewKind)) {
      // 二进制：不读内容，只给下载（Web 同分支）
      this.content = '';
      this.etag = '';
      return;
    }
    this.content = '';
    this.etag = '';
    this.fileLoading = true;
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.fileLoading = false;
      return;
    }
    try {
      const f: WfFileContent = await readWorkspaceFile(c, this.workerName, entry.path);
      if (this.cancelled) {
        return;
      }
      this.content = f.content;
      this.etag = f.etag;
      this.draft = f.content;
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      this.fileError = this.failText(httpStatusOf(err), 'file', err);
    } finally {
      if (!this.cancelled) {
        this.fileLoading = false;
      }
    }
  }

  private startEdit(): void {
    this.draft = this.content;
    this.editing = true;
    this.setMsg('', '');
  }

  private cancelEdit(): void {
    this.editing = false;
    this.draft = this.content;
    this.setMsg('', '');
  }

  private async saveFile(): Promise<void> {
    const sel: WfEntry | null = this.selected;
    const c: AtConnection | null = this.conn;
    if (sel === null || c === null || this.busy.length > 0) {
      return;
    }
    this.busy = 'save';
    this.setMsg('', '');
    try {
      // If-Match = 读回的 ETag（新建文件传空 = 不带；controller 校验，违例 400）
      const r: WfWriteResult =
        await writeWorkspaceFile(c, this.workerName, sel.path, this.draft, this.etag);
      if (this.cancelled) {
        return;
      }
      this.setMsg('ok', t($r('app.string.common_saved')));
      this.editing = false;
      this.content = this.draft;
      // 新 ETag 接棒（连续保存用新值，否则必 409）
      this.etag = r.etag;
      void this.loadDir(false);
      this.onChanged();
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      this.setMsg('err', this.failText(httpStatusOf(err), 'save', err));
    } finally {
      this.busy = '';
    }
  }

  // 下载（Web 无 busy 互斥、按钮恒可点，同语义；连点 = 多次下载，与 Web 一致）
  private async downloadFile(entry: WfEntry): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.setMsg('', '');
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    try {
      const bytes: Uint8Array = await downloadWorkspaceFile(c, this.workerName, entry.path);
      const name: string = entry.name.length > 0 ? entry.name : 'qwenpaw-file';
      const path: string = saveBytesToCache(ctx, bytes, name);
      // false = 用户取消保存（不提示，ArtifactsPage onFileDownload 同口径）
      const saved: boolean = await saveCachedFileWithPicker(ctx, path, name);
      if (this.cancelled) {
        return;
      }
      if (saved) {
        this.setMsg('ok', t($r('app.string.at_wfs_download_ok')));
      }
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const st: number = httpStatusOf(err);
      if (st > 0) {
        // HTTP 错误（400/404/502…）：人话，禁裸码
        this.setMsg('err', this.failText(st, 'download', err));
      } else {
        // 本地落盘 / picker 错误：存储口径文案（ArtifactsPage 同形）
        this.setMsg('err',
          storageFailText(err, `${t($r('app.string.at_wfs_download_failed'))}：${err.message}`));
      }
    }
  }

  // ---------- UI ----------

  // 小胶囊按钮（primary = 强调色底；中性 = 面底色 + 描边）
  @Builder
  miniBtn(label: string, enabled: boolean, primary: boolean, onTap: () => void) {
    Button(label)
      .fontSize(UiTokens.fsChip)
      .height(26)
      .padding({ left: 10, right: 10 })
      .borderRadius(13)
      .fontColor(primary ? Color.White : $r('app.color.text_primary_strong'))
      .backgroundColor(primary ? accentColor(this.isDark) : $r('app.color.card_surface'))
      .border({ width: 1, color: primary ? Color.Transparent : $r('app.color.line'), radius: 13 })
      .stateEffect(false)
      .enabled(enabled)
      .opacity(enabled ? 1 : 0.5)
      .onClick(onTap)
  }

  // 目录/文件行（Web 行式：图标 + 名称 + 大小；选中态高亮）。
  // 图标与插件同义：目录 = TreeIcon（🌳 树/层级形）、文件 = BoxIcon（📦 箱形；
  // 仓内先例 WorkerSkillMatrixPanel 同映射）
  @Builder
  entryRow(e: WfEntry) {
    Row({ space: 8 }) {
      Text(e.kind === 'directory' ? '🌳' : '📦')
        .fontSize(UiTokens.fsSecondary)
      Text(e.name + (e.kind === 'directory' ? '/' : ''))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (e.kind === 'file') {
        Text(fmtSize(e.size, e.sizeSet))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .borderRadius(6)
    .backgroundColor(this.selected !== null && this.selected.path === e.path
      ? $r('app.color.card_bg') : Color.Transparent)
    .onClick((): void => {
      void this.openFile(e);
    })
  }

  // 选中文件区（文本预览/编辑 或 二进制下载；Web selected 段同形）
  @Builder
  selectedSection(sel: WfEntry) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(sel.path)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (isEditableKind(sel.previewKind)) {
          if (this.editing) {
            this.miniBtn(this.busy === 'save' ? t($r('app.string.at_wfs_saving')) : t($r('app.string.common_save')),
              this.busy.length === 0, true, (): void => {
                void this.saveFile();
              })
            this.miniBtn(t($r('app.string.common_cancel')), this.busy.length === 0, false, (): void => {
              this.cancelEdit();
            })
          } else {
            this.miniBtn(t($r('app.string.common_edit')),
              !this.fileLoading && this.fileError.length === 0, false, (): void => {
                this.startEdit();
              })
          }
        } else {
          // 下载（Web 按钮无 disabled，恒可点；同语义）
          this.miniBtn(t($r('app.string.common_download')), true, false, (): void => {
            void this.downloadFile(sel);
          })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.fileError.length > 0) {
        Text(this.fileError)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
      }
      if (isEditableKind(sel.previewKind) && this.fileError.length === 0) {
        if (this.editing) {
          TextArea({ text: this.draft, placeholder: '' })
            .onChange((v: string): void => {
              this.draft = v;
            })
            .width('100%')
            .height(WF_EDIT_H)
            .fontSize(UiTokens.fsCaption)
            .fontFamily('monospace')
            .fontColor($r('app.color.input_text'))
            .backgroundColor($r('app.color.card_surface'))
            .borderRadius(6)
            .border({ width: 1, color: $r('app.color.line'), radius: 6 })
            .padding(8)
        } else if (this.fileLoading) {
          Text(t($r('app.string.common_loading')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .padding(8)
        } else {
          Scroll() {
            Text(this.content.length > 0 ? this.content : t($r('app.string.at_wfs_empty')))
              .fontSize(UiTokens.fsCaption)
              .fontFamily('monospace')
              .fontColor($r('app.color.text_primary_strong'))
              .width('100%')
              .padding(8)
          }
          .width('100%')
          .constraintSize({ maxHeight: WF_PREVIEW_MAX_H })
          .borderRadius(6)
          .border({ width: 1, color: $r('app.color.line'), radius: 6 })
          .backgroundColor($r('app.color.card_surface'))
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: 10 }) {
      // 面包屑 + 刷新（Web 头部行同形）
      Row({ space: 6 }) {
        this.miniBtn(t($r('app.string.at_wfs_root')), true, false, (): void => {
          this.goToDir('');
        })
        ForEach(this.crumbsOf(), (c: string, i: number): void => {
          Text('/')
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
          this.miniBtn(c, true, false, (): void => {
            this.goToDir(this.crumbPathOf(i));
          })
        }, (c: string, i: number): string => this.crumbPathOf(i))
        Blank()
        // 刷新（Web 按钮无 disabled 恒可点，同语义：重复点击 = 重新拉取）
        this.miniBtn(t($r('app.string.common_refresh')), true, false, (): void => {
          void this.loadDir(false);
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.msgText.length > 0) {
        Text(this.msgText)
          .fontSize(UiTokens.fsCaption)
          .fontColor(this.msgKind === 'ok' ? $r('app.color.status_success') : $r('app.color.status_error'))
          .width('100%')
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .borderRadius(6)
          .backgroundColor($r('app.color.card_bg'))
          .wordBreak(WordBreak.BREAK_ALL)
      }

      if (this.loadError.length > 0) {
        Text(this.loadError)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
      } else {
        Scroll() {
          Column({ space: 2 }) {
            if (this.loading && this.entries.length === 0) {
              Text(t($r('app.string.common_loading')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
                .padding(8)
            }
            // 空目录明确文案（根恒为合成三项，实际只出现在子目录）
            if (!this.loading && this.entries.length === 0) {
              Text(t($r('app.string.at_files_empty')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
                .padding(8)
            }
            ForEach(this.entries, (e: WfEntry): void => {
              this.entryRow(e)
            }, (e: WfEntry): string => e.path)
            if (this.hasMore && !this.loading) {
              Button(t($r('app.string.at_wfs_load_more')))
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_secondary'))
                .backgroundColor(Color.Transparent)
                .stateEffect(false)
                .width('100%')
                .height(30)
                .margin({ top: 4 })
                .onClick((): void => {
                  void this.loadDir(true);
                })
            }
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxHeight: WF_LIST_MAX_H })
        .borderRadius(8)
        .border({ width: 1, color: $r('app.color.line'), radius: 8 })
        .padding(4)
        .align(Alignment.Top)
        .scrollBar(BarState.Auto)
        .scrollBarColor($r('app.color.text_tertiary'))
      }

      // 选中文件（仅 file kind 渲染文件区；directory = 仅面包屑态）
      if (this.selected !== null && this.selected.kind === 'file') {
        this.selectedSection(this.selected)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
