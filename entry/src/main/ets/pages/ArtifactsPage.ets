/*
 * 团队产物（二级）—— 对齐 Web 工作台 Artifacts（Artifacts.tsx），重构版。
 *
 * 双数据源（与 Web 同源）：
 *   项目产物  —— Controller 正源：/projects 列表 + 每项目 workflow ?includeTasks=true
 *                的 tasks_detail（deliverables + result_path），按 project_id 去重
 *   房间附件  —— Matrix 扫描兜底：/artifacts 端点（m.file / m.image 聚合，30s 缓存）
 *
 * 布局断点（Breakpoints.ets 统一口径；系统横屏断点 sm<600 / md[600,840) / lg[840,1440) / xl≥1440vp）：
 *   - <800vp（手机竖屏/分屏）：文件树 ⇄ 文件列表 两屏导航（返回条，返回键先退列表）
 *   - ≥800vp（手机横屏/平板/2in1）：双栏 树 + 列表（树宽 200-480vp 可拖拽 + 持久化，
 *     并按可用宽钳制：右列表区恒 ≥320vp）
 *   - 列表列数按断点：手机 1 / 手机横屏·平板 2 / 2in1·PC 3；xl（≥1440vp）
 *     内容夹宽放宽到 1200vp，三列才可用。
 * 状态齐全：加载（LoadingProgress+文案）/ 每数据源降级横幅 / 列表空态 /
 *   预览半模态（加载·错误·重试·下载；高度按窗口高钳制 min(560, max(360, 0.8×窗高))）。
 * 长文件名：中间/末尾省略（truncateFilename 保扩展名），不撑破布局。
 *
 * 拆分（单文件 ≤800 行）：
 *   components/artifacts/ArtifactsModels.ets  —— 领域模型 + 纯函数 + 下载取字节
 *   components/artifacts/ArtifactsTreePane.ets —— 左文件树
 *   components/artifacts/ArtifactsFileListPane.ets —— 文件列表（List 复用 + 断点列数）
 *   components/artifacts/ArtifactsBanner.ets —— 降级横幅
 *   components/artifacts/ArtifactsPreviewSheet.ets —— 预览半模态内容
 *   components/artifacts/ArtifactsSplitPane.ets —— 宽屏双栏容器（拖宽 + 持久化）
 *   本文件：页面状态（数据/选中/预览）+ 取数编排 + 预览与下载动作。
 *
 * 降级：Controller 正源 401/403（token 无效）/ 404（未部署）/ 其它错误 →
 * 顶部琥珀横幅，房间附件仍可用（与 Web 横幅分类一致，错误分支带 detail +
 * MinIO 别名异常提示）。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { uiMaterial } from '@kit.ArkUI';
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import {
  areaWidthOf,
  areaHeightOf,
  wideClampW,
  CONTENT_MAX,
  BP_2COL,
  BP_LG,
  BP_2IN1,
  listLanesOf
} from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { t } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { getStorageAcct } from '../services/AtLive';
import { strOf } from '../services/JsonUtil';
import {
  ArtifactItem,
  ArtifactsFetchResult,
  TaskDetail,
  fetchProjectSummaries,
  loadProjectsLocal,
  fetchProjectWorkflowDetail,
  fetchArtifacts,
  parseTaskDetails
} from '../services/AtWorkflow';
import { projectKeyOf, ownerTeamIdOf } from '../services/workflow/wfKeys';
import {
  saveBytesToCache,
  saveCachedFileWithPicker,
  openCachedFilePreview,
  storageFailText
} from '../services/MediaActions';
import { SheetGate, moduleDialogOptions } from '../components/SheetGate';
import { SheetDiag } from '../components/SheetDiag';
import { showToast } from '../components/PromptUtil';
import {
  ArtFileEntry,
  ArtProjectMeta,
  ArtProjectNode,
  KIND_IMAGE,
  PREVIEW_IMAGE_MAX,
  PREVIEW_XLSX_MAX,
  PREVIEW_TEXT_MAX,
  PREVIEW_TEXT_CHARS,
  extOf,
  isTextPreviewExt,
  buildProjectNodes,
  projectFilesOf,
  attachmentFilesOf,
  visibleFilesOf,
  sortedProjectsOf,
  teamsOf,
  listTitleOf,
  emptyListTextOf,
  entryNameOf,
  rawUrlOf,
  findEntryOf,
  downloadEntryBytesOf,
  wfFailClass,
  wfFailDetail,
  ArtWfMeta
} from '../components/artifacts/ArtifactsModels';
import { ArtifactsBanner } from '../components/artifacts/ArtifactsBanner';
import { ArtifactsTreePane } from '../components/artifacts/ArtifactsTreePane';
import { ArtifactsFileListPane } from '../components/artifacts/ArtifactsFileListPane';
import { ArtifactsSplitPane } from '../components/artifacts/ArtifactsSplitPane';
import { ArtifactsPreviewSheet } from '../components/artifacts/ArtifactsPreviewSheet';
import { hostContext } from '../services/HostContext';

// xl（≥1440vp）内容列夹宽（vp）：双栏 + 三列列表在 840vp 夹宽下太挤，放宽到 1200
const ART_CONTENT_MAX_XL: number = 1200;

@Builder
export function ArtifactsPageBuilder(_name: string, param: Object) {
  ArtifactsPage({ params: param })
}

// 产物页逐项目明细并发取数的结果载体（ArkTS 不允许匿名结构/any，显式类）
class WfDetailOutcome {
  ok: boolean = false;
  pid: string = '';
  wf: Record<string, Object> | null = null;
  err: Object | null = null;
}

@Component
export struct ArtifactsPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  // 窗口宽/高（vp）：断点列数、内容夹宽、半模态高度钳制
  @State pageW: number = 0;
  @State pageH: number = 0;

  @State conn: AtConnection | null = null;
  @State projects: Record<string, Object>[] = [];
  @State items: ArtifactItem[] = [];
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  // '' | 'auth' | 'not_deployed' | 'error'（Controller 正源降级分类）
  @State o19Fail: string = '';
  @State o19FailDetail: string = '';
  // 树选中：projects / proj:{pid} / task:{pid}:{tid} / pf:... /
  //          attachments / kind:{k} / asrc:{k}:{src} / af:...
  @State selectedKey: string = 'projects';
  @State expandedKeys: string[] = ['projects'];
  // 窄屏钻取标记（点节点 → 文件列表；宽屏渲染不用此标记）
  @State listOpen: boolean = false;
  @State projSort: string = 'time_desc';
  @State teamFilter: string = 'all';
  // 正在预览/下载的文件键（'' = 空闲）
  @State busyKey: string = '';
  // 预览半模态（页内文本只读 / 错误面板；失败保留重试与下载出口）
  // 窗口级对话框：节点绑定的半模态在 NavDestination 子树内会被框架立即关闭；
  // gate 实例保留仅取日志标签；对话框 id：openCustomDialog 返回、closeCustomDialog 用；-1 = 未打开
  @State previewName: string = '';
  @State previewRawUrl: string = '';
  @State previewLoading: boolean = false;
  @State previewText: string = '';
  @State previewError: string = '';
  @State previewRetryKey: string = '';
  private previewGate: SheetGate = new SheetGate('artifacts.preview');
  private previewDialogId: number = -1;
  // 逐项目明细：@State + 每次整表换引用 —— 首屏先出，明细按分片到达后分批刷新（普通 Map 改内容不触发重渲染）
  @State tasksByProject: Map<string, TaskDetail[]> = new Map();
  // workflow 富化元数据（source_room_id / updated_at）——项目时间多源，Web metaByProject 同口径
  @State wfMetaByProject: Map<string, ArtWfMeta> = new Map();
  private themeListener: ThemeListener | null = null;

  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
  };
  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
    this.pageH = areaHeightOf(now, this.pageH);
    SheetDiag.log('page-area', `artifacts w=${this.pageW} h=${this.pageH}`);
  };

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const rec: Record<string, Object> = this.params as Record<string, Object>;
    const st: Object | undefined = rec['stack'];
    this.stack = (st === undefined || st === null) ? null : st as NavPathStack;
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx).then((): void => {
      this.theme = ThemeManager.get().snapshot();
    });
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.theme = snap;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    void this.reload();
  }

  aboutToDisappear(): void {
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    void this.load(false);
  }

  private tasksArrOf(rec: Record<string, Object>): Object[] {
    const v: Object = rec['tasks_detail'];
    return Array.isArray(v) ? v as Object[] : [];
  }

  private async load(force: boolean): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.loading = false;
      this.refreshing = false;
      this.projects = [];
      this.items = [];
      return;
    }
    if (force) {
      this.refreshing = true;
    } else if (this.projects.length === 0 && this.items.length === 0) {
      this.loading = true;
    }
    // 强刷失败保 stale：已有明细不从空表重建（批次并入旧 map，成功项覆盖、失败项留旧）
    if (!force || (this.projects.length === 0 && this.items.length === 0)) {
      this.tasksByProject = new Map<string, TaskDetail[]>();
      this.wfMetaByProject = new Map<string, ArtWfMeta>();
    }
    // 数据持久化：首帧本地渲染（projects 空才取本地，网络返回后权威覆盖；本地读失败走空）
    if (this.projects.length === 0) {
      const acct: string = getStorageAcct();
      if (acct.length > 0) {
        try {
          const local: Record<string, Object>[] = await loadProjectsLocal(acct);
          if (local.length > 0 && this.projects.length === 0) {
            this.projects = local;
          }
        } catch (e) {
          // 本地读失败 → 保持空，走网络
        }
      }
    }
    // 正源项目列表（404/401 → 降级横幅，房间附件仍可用）
    let projOk: boolean = false;
    try {
      this.projects = await fetchProjectSummaries(c, force);
      this.o19Fail = '';
      this.o19FailDetail = '';
      projOk = true;
      // 首屏不等慢调用：项目列表到手即撤 loading，逐项目明细/房间附件在后台补齐
      this.loading = false;
    } catch (e) {
      this.o19Fail = wfFailClass(e as Object);
      this.o19FailDetail = wfFailDetail(e as Object);
      if (!force) {
        this.projects = [];
      }
    }
    // 房间附件（fallback 数据源）：与正源同轮取数；失败只 toast（Web 同口径），
    // 全量扫描失败由 fetchArtifacts 抛错，部分失败仍展示已取条目。
    try {
      const res: ArtifactsFetchResult = await fetchArtifacts(c, force);
      this.items = res.items;
    } catch (e) {
      this.items = [];
      this.toast(t($r('app.string.at_art_attach_fail')));
    }
    // 每项目任务明细（单项目失败不影响整体）
    if (projOk) {
      let wfTotal: number = 0;
      let wfFail: number = 0;
      let firstWfErr: Object | null = null;
      // 并发 4：项目多时串行 N 次请求会把页面拖到十几秒（日志实证逐项目 /workflow 串行）
      const pids: string[] = [];
      const pteam: Map<string, string> = new Map<string, string>();
      for (const p of this.projects) {
        // 项目键归一 project_uid || project_id
        // 两键都缺 → ''，下方既有 length>0 跳过逻辑不变）
        const pid0: string = projectKeyOf(p);
        if (pid0.length > 0) {
          pids.push(pid0);
          pteam.set(pid0, ownerTeamIdOf(p));
        }
      }
      const CONC: number = 4;
      for (let i = 0; i < pids.length; i += CONC) {
        const chunk: string[] = pids.slice(i, i + CONC);
        const outcomes: WfDetailOutcome[] = await Promise.all(
          chunk.map(async (pid: string): Promise<WfDetailOutcome> => {
            const o: WfDetailOutcome = new WfDetailOutcome();
            o.pid = pid;
            try {
              const team: string | undefined = pteam.get(pid);
              o.wf = await fetchProjectWorkflowDetail(c, pid, team === undefined ? '' : team);
              o.ok = true;
            } catch (e) {
              o.err = e as Object;
            }
            return o;
          }));
        const baseMap: Map<string, TaskDetail[]> = this.tasksByProject;
        const baseMeta: Map<string, ArtWfMeta> = this.wfMetaByProject;
        let batchMap: Map<string, TaskDetail[]> | null = null;
        let batchMeta: Map<string, ArtWfMeta> | null = null;
        for (const o of outcomes) {
          wfTotal += 1;
          if (o.ok && o.wf !== null) {
            if (batchMap === null) {
              batchMap = new Map<string, TaskDetail[]>(baseMap);
            }
            batchMap.set(o.pid, parseTaskDetails(this.tasksArrOf(o.wf)));
            if (batchMeta === null) {
              batchMeta = new Map<string, ArtWfMeta>(baseMeta);
            }
            const wm: ArtWfMeta = new ArtWfMeta();
            wm.roomId = strOf(o.wf, 'source_room_id', '');
            wm.updatedAt = strOf(o.wf, 'updated_at', '');
            batchMeta.set(o.pid, wm);
          } else {
            // 单项目明细取数失败 → 该项目无交付物展示（与 Web 同款容错）
            wfFail += 1;
            if (firstWfErr === null && o.err !== null) {
              firstWfErr = o.err;
            }
          }
        }
        this.applyTaskBatch(batchMap, batchMeta);
      }
      // 系统性降级：全部项目明细取数失败（401/403/404/超时）→ 不是「无交付物」而是取数失败，
      // 复用正源横幅分类（单项目失败仍按 Web 容错不报）
      if (wfTotal > 0 && wfFail === wfTotal && firstWfErr !== null) {
        const cls: string = wfFailClass(firstWfErr);
        if (cls !== 'auth') {
          this.o19Fail = cls;
          this.o19FailDetail = wfFailDetail(firstWfErr);
        }
      }
    }
    this.loading = false;
    this.refreshing = false;
    this.pruneSelection();
  }

  // 批量回写：本轮取到的项目明细/富化元数据一次性并入（单次状态写入触发重渲染）
  private applyTaskBatch(batch: Map<string, TaskDetail[]> | null,
    meta: Map<string, ArtWfMeta> | null): void {
    if (batch !== null) {
      this.tasksByProject = batch;
    }
    if (meta !== null) {
      this.wfMetaByProject = meta;
    }
  }

  // 选中项目刷新后消失 → 复位选中，避免停在空列表回不去
  private pruneSelection(): void {
    const k: string = this.selectedKey;
    if (k.startsWith('proj:') || k.startsWith('task:') || k.startsWith('pf:')) {
      const ci: number = k.indexOf(':', 5);
      const pid: string = ci > 0 ? k.slice(5, ci) : k.slice(5);
      const exists: boolean = this.projects.some((p: Record<string, Object>): boolean =>
        projectKeyOf(p) === pid);
      if (!exists) {
        this.selectedKey = 'projects';
      }
    }
  }

  // ---------- 数据推导（模型纯函数的页面包装） ----------

  private sortedProjects(): ArtProjectMeta[] {
    return sortedProjectsOf(this.projects, this.teamFilter, this.projSort, this.wfMetaByProject);
  }

  private projectFiles(): ArtFileEntry[] {
    return projectFilesOf(this.sortedProjects(), this.tasksByProject);
  }

  private attachmentFiles(): ArtFileEntry[] {
    return attachmentFilesOf(this.items);
  }

  private visibleFiles(): ArtFileEntry[] {
    return visibleFilesOf(this.selectedKey, this.projects, this.teamFilter, this.projSort,
      this.tasksByProject, this.items, this.wfMetaByProject);
  }

  private teams(): string[] {
    return teamsOf(this.projects);
  }

  private projectNodes(): ArtProjectNode[] {
    return buildProjectNodes(this.projects, this.teamFilter, this.projSort, this.tasksByProject,
      this.wfMetaByProject);
  }

  // ---------- 树交互 ----------

  private isExpanded(key: string): boolean {
    return this.expandedKeys.indexOf(key) >= 0;
  }

  private toggleExpand(key: string): void {
    if (this.isExpanded(key)) {
      this.expandedKeys = this.expandedKeys.filter((k: string): boolean => k !== key);
    } else {
      this.expandedKeys = this.expandedKeys.concat([key]);
    }
  }

  private ensureExpand(key: string): void {
    if (!this.isExpanded(key)) {
      this.expandedKeys = this.expandedKeys.concat([key]);
    }
  }

  private selectNode(key: string): void {
    this.selectedKey = key;
    this.listOpen = true;
    if (key.startsWith('proj:')) {
      // 点行 = 选中 + 展开（与 Web onTreeSelect 同口径）
      this.ensureExpand(key);
    }
  }

  private listTitle(): string {
    return listTitleOf(this.selectedKey, this.sortedProjects(), this.visibleFiles());
  }

  private emptyListText(): string {
    return emptyListTextOf(this.selectedKey);
  }

  private projectsLoadingMark(): boolean {
    return this.refreshing || (this.loading && this.projects.length === 0);
  }

  // 项目分支空态文案（加载中 → 「加载中…」、已加载 → 「暂无项目」，与拆分前一致）
  private projectsEmptyText(): string {
    return this.loading ? t($r('app.string.common_loading')) : t($r('app.string.at_art_proj_empty'));
  }

  // ---------- 布局（断点 → 形态/列数/夹宽） ----------

  private wide(): boolean {
    return this.pageW >= BP_2COL;
  }

  // xl（≥1440vp）放宽夹宽到 1200vp 使三列列表可用；其余档位维持原夹宽
  private contentClampW(): Length {
    return this.pageW >= BP_2IN1 ? ART_CONTENT_MAX_XL : wideClampW(this.pageW);
  }

  // ---------- 横幅 / 工具条文案 ----------

  private o19SubText(): string {
    if (this.o19Fail === 'auth') {
      return t($r('app.string.at_art_fail_auth'));
    }
    if (this.o19Fail === 'not_deployed') {
      return t($r('app.string.at_art_fail_404'));
    }
    return t($r('app.string.at_art_fail_error'));
  }

  private o19DetailText(): string {
    if (this.o19Fail !== 'error' || this.o19FailDetail.length === 0) {
      return '';
    }
    const hint: string = this.o19FailDetail.match(/mc |minio|drive provided/i) !== null
      ? t($r('app.string.at_art_minio_hint')) : '';
    return this.o19FailDetail + hint;
  }



  private sortLabel(): string {
    if (this.projSort === 'time_asc') {
      return t($r('app.string.at_wf_sort_time_asc'));
    }
    if (this.projSort === 'name') {
      return t($r('app.string.common_name'));
    }
    return t($r('app.string.at_wf_sort_time_desc'));
  }

  private teamLabel(): string {
    return this.teamFilter === 'all' ? t($r('app.string.at_art_team_all')) : this.teamFilter;
  }

  // ---------- 预览 / 下载 ----------

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  // 大小护栏（Web FilePreview 同值：图片 8MB / xlsx 4MB / 文本 2MB）；
  // 返回非空 = 超限提示文案（未知大小 ≤0 跳过护栏，拉取后按实际字节数再验）
  private previewBigText(f: ArtFileEntry): string {
    if (f.size > 0) {
      if (f.kind === KIND_IMAGE && f.size > PREVIEW_IMAGE_MAX) {
        return t($r('app.string.at_art_preview_image_big'));
      }
      if (extOf(f.name) === 'xlsx' && f.size > PREVIEW_XLSX_MAX) {
        return t($r('app.string.at_art_preview_excel_big'));
      }
      if (isTextPreviewExt(f.name) && f.size > PREVIEW_TEXT_MAX) {
        return t($r('app.string.at_art_preview_text_big'));
      }
    }
    return '';
  }

  private async onFileView(f: ArtFileEntry): Promise<void> {
    if (this.busyKey !== '') {
      return;
    }
    const big: string = this.previewBigText(f);
    if (big.length > 0) {
      this.toast(big);
      return;
    }
    this.busyKey = f.key;
    this.previewName = entryNameOf(f);
    this.previewRawUrl = rawUrlOf(f);
    this.previewText = '';
    this.previewError = '';
    this.previewRetryKey = f.key;
    this.previewLoading = true;
    const id: number = await this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.previewGate, this.pageW >= BP_LG, (): void => { this.previewSheet() }
    ));
    this.previewDialogId = id;
    SheetDiag.log('dlg-opened', `artifacts.preview id=${id}`);
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const bytes: Uint8Array = await downloadEntryBytesOf(this.conn, f);
      if (isTextPreviewExt(f.name)) {
        // 页内文本：按实际字节数再验 → utf8 解码 → 只读渲染（前 200000 字符）
        if (bytes.byteLength > PREVIEW_TEXT_MAX) {
          this.previewLoading = false;
          this.closePreview();
          this.toast(t($r('app.string.at_art_preview_text_big')));
          return;
        }
        this.previewText = util.TextDecoder.create('utf-8').decodeToString(bytes);
        if (this.previewText.length > PREVIEW_TEXT_CHARS) {
          this.previewText = this.previewText.slice(0, PREVIEW_TEXT_CHARS);
        }
        this.previewLoading = false;
        return;
      }
      // 非文本类型：交系统预览（Preview Kit），成功后关页内面板
      const name: string = entryNameOf(f);
      const path: string = saveBytesToCache(ctx, bytes, name);
      await openCachedFilePreview(ctx, path, name);
      this.closePreview();
    } catch (e) {
      // 预览失败 → 页内错误面板（展示原始地址，保留重试/下载出口）
      this.previewLoading = false;
      this.previewError = e instanceof Error ? e.message : String(e);
    } finally {
      this.busyKey = '';
    }
  }

  private async onFileDownload(f: ArtFileEntry): Promise<void> {
    if (this.busyKey !== '') {
      return;
    }
    this.busyKey = f.key;
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const bytes: Uint8Array = await downloadEntryBytesOf(this.conn, f);
      const name: string = entryNameOf(f);
      const path: string = saveBytesToCache(ctx, bytes, name);
      // false = 用户取消保存（不提示）
      await saveCachedFileWithPicker(ctx, path, name);
    } catch (e) {
      this.toast(storageFailText(e as Error, t($r('app.string.at_art_download_failed'))));
    } finally {
      this.busyKey = '';
    }
  }

  private closePreview(): void {
    if (this.previewDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.previewDialogId);
      this.previewDialogId = -1;
    }
  }

  // ---------- 构建 ----------

  // 加载态：LoadingProgress + 文案（此前仅一行文字，首帧感知弱）
  @Builder
  loadingBlock() {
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
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  // 窄屏：未钻取 = 文件树；已钻取 = 返回条 + 文件列表
  @Builder
  narrowBody() {
    if (this.listOpen) {
      Column({ space: 12 }) {
        Row({ space: 8 }) {
          // 返回为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text('‹')
              .fontSize(20)
              .fontColor($r('app.color.text_primary_strong'))
          }
          .width(36)
          .height(36)
          .padding(0)
          .borderRadius(10)
          .backgroundColor($r('app.color.card_bg'))
          .systemMaterial(new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.THIN, interactive: true }))
          .onClick((): void => {
            this.listOpen = false;
          })
          Text(this.listTitle())
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        ArtifactsFileListPane({
          isDark: this.isDark,
          lanes: listLanesOf(this.pageW),
          files: this.visibleFiles(),
          emptyText: this.emptyListText(),
          busyKey: this.busyKey,
          onView: (f: ArtFileEntry): void => {
            void this.onFileView(f);
          },
          onDownload: (f: ArtFileEntry): void => {
            void this.onFileDownload(f);
          }
        })
      }
      .width('100%')
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    } else {
      // 窄屏树 = 主滚动容器 → 下拉刷新（Refresh 头）；force 与标题栏刷新按钮同路径（?force=true 绕缓存新鲜度）。
      // 钻取态与宽屏双栏的直接子非可滚动（组件文件不可改、无显式高度），不套 Refresh，保留标题栏按钮
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll() {
          Column() {
            ArtifactsTreePane({
              isDark: this.isDark,
              selectedKey: this.selectedKey,
              expandedKeys: this.expandedKeys,
              projectNodes: this.projectNodes(),
              projectFilesCount: this.projectFiles().length,
              attachments: this.attachmentFiles(),
              projectsLoadingMark: this.projectsLoadingMark(),
              projectsEmptyText: this.projectsEmptyText(),
              onSelect: (key: string): void => {
                this.selectNode(key);
              },
              onToggleExpand: (key: string): void => {
                this.toggleExpand(key);
              }
            })
          }
          .width('100%')
          .padding({ bottom: 20 })
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Auto)
        .align(Alignment.Top)
      }
      .width('100%')
      .layoutWeight(1)
      .onRefreshing((): void => {
        void this.load(true);
      })
    }
  }

  // 预览半模态内容（窗口级对话框承载，见 onFileView）
  @Builder
  previewSheet() {
    ArtifactsPreviewSheet({
      isDark: this.isDark,
      name: this.previewName,
      rawUrl: this.previewRawUrl,
      loading: this.previewLoading,
      error: this.previewError,
      text: this.previewText,
      onRetry: (): void => {
        const f: ArtFileEntry | null = findEntryOf(this.previewRetryKey, this.projects,
          this.teamFilter, this.projSort, this.tasksByProject, this.items, this.wfMetaByProject);
        if (f !== null) {
          void this.onFileView(f);
        }
      },
      onDownload: (): void => {
        const f: ArtFileEntry | null = findEntryOf(this.previewRetryKey, this.projects,
          this.teamFilter, this.projSort, this.tasksByProject, this.items, this.wfMetaByProject);
        if (f !== null) {
          void this.onFileDownload(f);
        }
      }
    })
  }

  @Builder
  sortMenu() {
    Menu() {
      MenuItem({ content: t($r('app.string.at_wf_sort_time_desc')) })
        .onClick((): void => { this.projSort = 'time_desc'; })
      MenuItem({ content: t($r('app.string.at_wf_sort_time_asc')) })
        .onClick((): void => { this.projSort = 'time_asc'; })
      MenuItem({ content: t($r('app.string.common_name')) })
        .onClick((): void => { this.projSort = 'name'; })
    }
  }

  @Builder
  teamMenu() {
    Menu() {
      MenuItem({ content: t($r('app.string.at_art_team_all')) })
        .onClick((): void => { this.teamFilter = 'all'; })
      ForEach(this.teams(), (tm: string): void => {
        MenuItem({ content: tm })
          .onClick((): void => { this.teamFilter = tm; })
      }, (tm: string): string => tm)
    }
  }

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（沉浸 blur）；字色不显式指定：ADAPTIVE 材质栏底在深色下
    // 压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，
    // 平台自适应才对——根 tab 同款口径，见 Index.ets 注释；chip 底色仍随 this.isDark
    Row({ space: 4 }) {
      Text(t($r('app.string.at_art_title')))
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      // 数据源说明（Web 顶栏 ⓘ 同文案；触屏无 hover → 点按弹窗）
      Text('ⓘ')
        .fontSize(UiTokens.fsBody)
        .opacity(0.75)
        .width(24)
        .height(28)
        .textAlign(TextAlign.Center)
        .onClick((): void => {
          this.getUIContext().getPromptAction().showDialog({ message: t($r('app.string.at_art_info')) });
        })
      // 排序 / 团队筛选 / 刷新：从内容区移到标题栏右侧（列表因此可整屏穿透）；
      // 与 Web 同口径：排序/团队仅项目就绪后显示，刷新恒在
      if (this.projects.length > 0) {
        Text(this.sortLabel())
          .fontSize(UiTokens.fsCaption)
          .padding({ left: 10, right: 10 })
          .height(28)
          .borderRadius(14)
          .backgroundColor(this.isDark ? '#40FFFFFF' : '#33000000')
          .border({ width: 1, color: this.isDark ? '#33FFFFFF' : '#1A000000', radius: 14 })
          .systemMaterial(new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.THIN, interactive: true }))
          .bindMenu(this.sortMenu())
        Text(this.teamLabel())
          .fontSize(UiTokens.fsCaption)
          .padding({ left: 10, right: 10 })
          .height(28)
          .borderRadius(14)
          .backgroundColor(this.isDark ? '#40FFFFFF' : '#33000000')
          .border({ width: 1, color: this.isDark ? '#33FFFFFF' : '#1A000000', radius: 14 })
          .systemMaterial(new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.THIN, interactive: true }))
          .bindMenu(this.teamMenu())
      }
      Text(this.refreshing ? t($r('app.string.common_loading')) : t($r('app.string.common_refresh')))
        .fontSize(UiTokens.fsCaption)
        .padding({ left: 10, right: 10 })
        .height(28)
        .borderRadius(14)
        .backgroundColor(this.isDark ? '#40FFFFFF' : '#33000000')
        .border({ width: 1, color: this.isDark ? '#33FFFFFF' : '#1A000000', radius: 14 })
        .systemMaterial(new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.THIN, interactive: true }))
        .onClick((): void => {
          if (this.refreshing) {
            return;
          }
          void this.load(true);
        })
    }
    .width('100%')
    .height(56)
    // 平台返回箭头测量右缘 72vp，留 8vp 间距 → 标题左让 80vp 不重叠
    .padding({ left: 80, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    HdsNavDestination() {
      Row() {
        Column() {
          if (this.conn === null) {
            Column() {
              Text(t($r('app.string.at_settings_no_conn')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.text_secondary'))
                .padding(20)
                .textAlign(TextAlign.Center)
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .layoutWeight(1)
          } else {
            Column({ space: 10 }) {
              // 真沉浸：列表紧贴标题栏下沿开始（占位=栏高），滚动即钻到栏下由平台 blur 呈现
              Column()
                .width('100%')
                .height(UiTokens.secondaryTopInset)
              if (this.o19Fail.length > 0) {
                ArtifactsBanner({
                  title: `${t($r('app.string.at_art_fail_banner'))}${this.o19SubText()}`,
                  detail: this.o19DetailText()
                })
                  .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
              }
              if (this.loading) {
                this.loadingBlock()
              } else if (this.wide()) {
                ArtifactsSplitPane({
                  contentW: this.pageW >= BP_LG ? CONTENT_MAX : this.pageW,
                  isDark: this.isDark,
                  selectedKey: this.selectedKey,
                  expandedKeys: this.expandedKeys,
                  projectNodes: this.projectNodes(),
                  projectFilesCount: this.projectFiles().length,
                  attachments: this.attachmentFiles(),
                  projectsLoadingMark: this.projectsLoadingMark(),
                  projectsEmptyText: this.projectsEmptyText(),
                  lanes: listLanesOf(this.pageW),
                  listFiles: this.visibleFiles(),
                  listEmptyText: this.emptyListText(),
                  listBusyKey: this.busyKey,
                  onSelect: (key: string): void => {
                    this.selectNode(key);
                  },
                  onToggleExpand: (key: string): void => {
                    this.toggleExpand(key);
                  },
                  onView: (f: ArtFileEntry): void => {
                    void this.onFileView(f);
                  },
                  onDownload: (f: ArtFileEntry): void => {
                    void this.onFileDownload(f);
                  }
                })
              } else {
                this.narrowBody()
              }
            }
            .width('100%')
            .height('100%')
            // 顶部留 topInset 非双算：本页 titleBar enableComponentSafeArea=false，标题栏不处理
            // 安全区、浮动在内容之上（ChatRoomPage 同款沉浸口径），内容须让位标题栏带
            // （enableComponentSafeArea=true 的页才用 top: 12，见 613d188）
            .padding({ top: 0, bottom: 24 })
          }
        }
        .width(this.contentClampW())
        .height('100%')
        .backgroundColor($r('app.color.page_bg'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.page_bg'))
      .onAreaChange(this.onPageArea)
    }
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .customTransition((op: NavigationOperation, isEnter: boolean)
      : Array<NavDestinationTransition> | undefined => slideCoverTransition(op, isEnter,
        (v: string): void => { this.pageX = v; }))
    .translate({ x: this.pageX })
    .onBackPressed((): boolean => {
      // 窄屏钻取时，返回先退文件列表
      if (!this.wide() && this.listOpen) {
        this.listOpen = false;
        return true;
      }
      return popSelfOnBack(this.stack);
    })
    .titleBar({
      style: {
        scrollEffectOpts: {
          enableScrollEffect: false,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        blurStrategy: BlurStrategy.ENABLE,
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            maskExtraHeight: 0.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        },
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.ADAPTIVE,
          materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
        },
        scrollEffectStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        },
      },
      content: {
        // 背景与模糊交给平台（沉浸 blur）；这里只接管标题/返回（字色平台自适应，见 customTitleBar 注释）
        stackBuilder: (): void => {
          this.customTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
