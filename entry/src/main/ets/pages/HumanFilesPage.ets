/*
 * 个人文件（二级）—— 1:1 对齐工作台插件 manage/FilesSection.tsx（含 files/* 子面板）。
 *
 * 结构（插件同构）：
 *   工具条（视图切换 / 全局搜索 / 配额 / 上传 / 新建文件夹 / 回收站 / 刷新 / 多选）
 *   → 上传队列 → 重命名/移动进度 → 「文件管理」标题 + 递归开关
 *   → 面包屑（或搜索结果标题）→ 未连接/404 提示 → 撤销条 → 批量操作条
 *   → 列表 / 树 / 网格（当前目录条目）→ 宽屏右侧详情槽（split）→ 详情抽屉（窄屏）
 * 回收站 = 工具条按钮打开的弹窗（自取数）；配额 = 半模态；离线镜像引擎初始化保留
 * （旧版「离线镜像两行」展示已清理；同步目录入口在「同步设置」弹窗）。
 *
 * 拆分：components/humanfiles/*：Toolbar / Breadcrumbs / List|Grid|TreePane /
 * SearchResults / BatchBar / DetailPane / TrashPanel / UploadQueue+Panel /
 * Ops（对话框编排）/ Logic（纯函数）。
 *
 * 拆分结构（行为保持；页面壳 = 本文件）：
 *   - services/files/* 纯逻辑：humanFilesPageLogic（宽屏/列表宽、选择、详情反查、搜索失败分档、
 *     列表选项/视图记忆、afterMove 目录修正、轮询守卫、批量分拣）、humanFilesMirror（镜像绑定）；
 *   - components/files/* 展示/弹窗：HumanFilesChrome（工具条/上传队列/进度/搜索头/面包屑/撤销/批量条）、
 *     HumanFilesBars（提示条/进度条/搜索头/未连接块）、HumanFilesContentArea（搜索结果/六态/宽屏分栏/
 *     三视图列表/详情槽）、HumanFilesDialogs（详情/回收站/同步设置三个弹窗壳 + 状态袋）；
 *   - 本壳保留全部 @State（53 个）、取数/六态/慢加载/自动重试/轮询/搜索防抖/选择/批量/撤销/配额、
 *     弹窗打开与关闭（openCustomDialog 必须在页面 @Builder 闭包内，见 HumanFilesDialogs 注释）、
 *     离线镜像重绑与切换账号编排（scope：换 humanName / 清旧列表 / 重绑镜像；数据层按
 *     humanName 做属主校验）、连接/主题/返回键与标题栏接线。
 *   - 不跨文件传 @Builder 参数袋：页面 build 上半段/内容区/弹窗拆为 @Component + @Prop + 回调；
 *     页面内 @Builder 仅保留弹窗壳包装与标题栏（无状态参数）。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { deviceInfo, emitter } from '@kit.BasicServicesKit';
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { areaWidthOf, areaHeightOf } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition, pushRoute } from '../services/NavPush';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { t, tf } from '../services/I18n';
import {
  LoadState, LoadFailure, classifyError, isCancelledError, withTimeout,
  LOAD_SLOW_MS, LOAD_TIMEOUT_MS
} from '../services/LoadState';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { getHumanName } from '../services/AtLive';
import {
  HfEntry,
  HfListResult,
  HfListOpts,
  HfQuota,
  HfTrashEntry,
  HfViewState
} from '../services/AtHumanFilesModels';
import {
  hfGetQuota,
  hfListFiles,
  hfListTrash,
  hfLoadView,
  hfRestoreTrash,
  hfSaveView
} from '../services/AtHumanFiles';
import { userDirSupported } from '../services/local/UserDir';
import { hostContext } from '../services/HostContext';
import { SheetGate, moduleDialogOptions } from '../components/SheetGate';
import { HumanFilesOps, HumanFilesOpsHost, HfBatchResult } from '../components/humanfiles/HumanFilesOps';
import { HumanFilesTitleBar } from '../components/humanfiles/HumanFilesTitleBar';
import { showToast } from '../components/PromptUtil';
import { loadFilesView, saveFilesView } from '../components/humanfiles/HumanFilesPrefs';
import {
  hfDirOptions,
  hfResolveTargetDir,
  hfSortEntriesBy,
  hfTargetDirLabel,
  hfViewOfIndex
} from '../components/humanfiles/HumanFilesLogic';
import {
  HF_HPAD,
  hfAfterMoveDirOf,
  hfBatchFilesOf,
  hfContentClampWOf,
  hfListOptsOf,
  hfPrunedSelectedOf,
  hfSearchActiveOf,
  hfSelectedDirsOf,
  hfSelectedEntriesOf,
  hfShouldPollOf,
  hfToggleSelectedOf,
  hfViewStateOf,
  hfWideOf
} from '../services/files/humanFilesPageLogic';
import { hfBindMirrorFor } from '../services/files/humanFilesMirror';
import { HfSearchHost, HumanFilesSearchCtl } from '../components/files/HumanFilesSearchCtl';
import { HumanFilesChrome } from '../components/files/HumanFilesChrome';
import { HumanFilesContentArea } from '../components/files/HumanFilesContentArea';
import { HumanFilesNoConnBlock } from '../components/files/HumanFilesBars';
import {
  HfDetailBag,
  HfSyncSettingsBag,
  HfTrashBag,
  HumanFilesDetailDialog,
  HumanFilesSyncSettingsDialog,
  HumanFilesTrashDialog,
  hfDetailBagOf,
  hfSyncSettingsBagOf,
  hfTrashBagOf
} from '../components/files/HumanFilesDialogs';

// 轮询间隔（插件 FilesSection:30000）
const HF_POLL_MS: number = 30000;
// 撤销条存活（插件 8000）
const HF_UNDO_MS: number = 8000;

@Builder
export function HumanFilesPageBuilder(_name: string, param: Object) {
  HumanFilesPage({ params: param })
}

@Component
export struct HumanFilesPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  // 窗口宽/高（vp）：断点、内容夹宽
  @State pageW: number = 0;
  @State pageH: number = 0;

  @State conn: AtConnection | null = null;
  @State humanName: string = '';
  @State loading: boolean = true;
  // 刷新忙碌态（工具条刷新按钮「刷新中」的唯一来源；loadDir 在途置 true）
  @State refreshing: boolean = false;
  @State errorText: string = '';
  // 加载状态机（六态 + READY；见 services/LoadState.ets）
  @State loadState: LoadState = LoadState.LOADING;
  @State loadDetail: string = '';
  @State slowElapsed: number = 0;
  @State slowCancelled: boolean = false;
  @State refreshSlow: boolean = false;
  @State refreshElapsed: number = 0;
  @State stale: boolean = false;
  @State staleDetail: string = '';
  // 当前目录（'' = 根）；entries = 当前目录一层（原始，渲染前按排序派生）
  @State currentDir: string = '';
  @State entries: HfEntry[] = [];
  // 视图（list / tree / grid；偏好持久化）
  @State view: string = 'list';
  // 排序（名称 / 大小 / 类型 / 时间；目录恒在前）
  @State sortKey: string = 'name';
  @State sortAsc: boolean = true;
  // 游标分页 + 递归平铺（老控制器探测 → 禁用）
  @State nextKey: string = '';
  @State loadingMore: boolean = false;
  @State recursive: boolean = false;
  @State canRecursive: boolean = false;
  // 全局搜索
  @State searchRaw: string = '';
  @State searchTerm: string = '';
  @State searchLoading: boolean = false;
  @State searchLoadingMore: boolean = false;
  @State searchError: string = '';
  @State searchUnavailable: boolean = false;
  @State searchEntries: HfEntry[] = [];
  @State searchNextKey: string = '';
  // 批量选择（与焦点分离；rel 路径集合）
  @State selected: string[] = [];
  @State multiSelect: boolean = false;
  // 详情（宽屏右栏 / 窄屏弹窗）
  @State detailRel: string = '';
  @State detailIsDir: boolean = false;
  // 配额（工具条 + 半模态）
  @State quota: HfQuota | null = null;
  @State quotaFailed: boolean = false;
  // 配额请求在途（工具条「加载中…」的唯一来源）
  @State quotaLoading: boolean = false;
  @State canEditQuota: boolean = true;
  // 回收站（弹窗 + 徽标）
  @State trashOpen: boolean = false;
  @State trashCount: number = 0;
  // 撤销条（软删后 8s）
  @State undoId: string = '';
  @State undoName: string = '';
  // 重命名/移动进度
  @State opName: string = '';
  @State opStatus: string = '';
  // 批量下载进度（-1 = 未在下载）
  @State dlDone: number = -1;
  @State dlTotal: number = 0;
  @State batchBusy: boolean = false;
  // 上传触发器（标题/空态 CTA → 队列组件）
  @State uploadNonce: number = 0;

  private ops: HumanFilesOps | null = null;
  private themeListener: ThemeListener | null = null;
  private reqSeq: number = 0;
  private lastSuccess: number = 0;
  private pollTimer: number = -1;
  private slowTimer: number = -1;
  private slowTicker: number = -1;
  private retryTimer: number = -1;
  private retryAttempt: number = 0;
  private undoTimer: number = -1;
  private searchCtl: HumanFilesSearchCtl | null = null;
  private detailDialogId: number = -1;
  private trashDialogId: number = -1;
  private syncSettingsDialogId: number = -1;
  private gateDetail: SheetGate = new SheetGate('hf.detail');
  private gateTrash: SheetGate = new SheetGate('hf.trash');
  private gateSyncSettings: SheetGate = new SheetGate('hf.syncSettings');
  // 同步入口门控：能力(FolderObtain) + 形态(非 phone) 双判；模拟器能力集=系统全量，必须叠加 deviceType；静态值，初始化求值一次
  private syncSupported: boolean = userDirSupported() && deviceInfo.deviceType !== 'phone';

  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload(true);
  };
  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
    this.pageH = areaHeightOf(now, this.pageH);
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
    void this.init();
  }

  aboutToDisappear(): void {
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
    this.stopPoll();
    this.stopSlowWatch();
    this.clearRetryTimer();
    if (this.undoTimer >= 0) {
      clearTimeout(this.undoTimer);
      this.undoTimer = -1;
    }
    if (this.searchCtl !== null) {
      this.searchCtl.dispose();
    }
  }

  // 回前台：距上次成功 > 10s → 静默重取（插件 F-V3-3 焦点新鲜度）
  onPageShow(): void {
    if (this.conn === null || this.lastSuccess === 0) {
      return;
    }
    if (Date.now() - this.lastSuccess > 10000) {
      void this.reload(true);
    }
  }

  // ---------- 取数编排 ----------

  private async init(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    this.humanName = getHumanName();
    // 离线镜像：注册引擎单例（同属主复用活实例）+ 恢复开关（按属主+作用域重绑）
    await hfBindMirrorFor(ctx, this.humanName);
    // 视图偏好（列表/树/网格）+ 视图记忆（排序 / 上次目录）
    this.view = await loadFilesView(ctx);
    const vm: HfViewState = await hfLoadView();
    this.sortKey = vm.sortKey;
    this.sortAsc = vm.asc;
    this.currentDir = vm.lastDir;
    if (this.conn === null) {
      this.loading = false;
      return;
    }
    await this.loadDir(this.currentDir, true, false, false);
    await this.loadTrashCount();
    await this.loadQuota();
    this.probeRecursive();
    this.startPoll();
  }

  private async reload(silent: boolean): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    if (this.conn === null) {
      this.loading = false;
      this.entries = [];
      this.searchEntries = [];
      this.trashCount = 0;
      this.quota = null;
      this.selected = [];
      return;
    }
    // 账号切换：本页可能仍驻留在栈上（设置页登录/切号后返回）→ 立刻换 humanName 并清
    // 旧账号列表/搜索/选择/回收站/配额，再按新账号重载；离线镜像状态同步重绑（scope）。
    const nextName: string = getHumanName();
    if (nextName !== this.humanName) {
      this.humanName = nextName;
      this.entries = [];
      this.searchEntries = [];
      this.trashCount = 0;
      this.quota = null;
      this.selected = [];
      this.currentDir = '';
      this.detailRel = '';
      this.detailIsDir = false;
      this.searchRaw = '';
      this.searchTerm = '';
      this.searchEntries = [];
      this.multiSelect = false;
      this.trashOpen = false;
      if (nextName.length > 0) {
        await hfBindMirrorFor(ctx, nextName);
      }
    }
    if (this.humanName.length === 0) {
      this.humanName = getHumanName();
    }
    await this.loadDir(this.currentDir, false, silent, true);
    await this.loadTrashCount();
    await this.loadQuota();
  }

  // 加载当前目录（成功才更新条目并记忆视图；失败 → 状态机 / 有旧数据则 stale 横幅）
  private async loadDir(dir: string, initial: boolean, keepStale: boolean, force: boolean): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.loading = false;
      this.loadState = LoadState.NETWORK;
      this.loadDetail = t($r('app.string.at_settings_no_conn'));
      return;
    }
    const seq: number = ++this.reqSeq;
    const hadData: boolean = this.entries.length > 0;
    // 已确认空目录的轮询不要把 EMPTY 闪回 loading
    const showLoading: boolean = !hadData && this.loadState !== LoadState.EMPTY;
    if (showLoading) {
      this.loading = true;
      this.loadState = LoadState.LOADING;
      this.loadDetail = '';
      this.slowCancelled = false;
    }
    this.currentDir = dir;
    if (!keepStale) {
      this.errorText = '';
    }
    this.startSlowWatch(seq, hadData);
    try {
      const res: HfListResult = await withTimeout(
        hfListFiles(c, this.humanName, dir, hfListOptsOf(this.recursive, '')), LOAD_TIMEOUT_MS);
      if (seq !== this.reqSeq) {
        return; // 过期响应（目录/身份已切换）
      }
      this.stopSlowWatch();
      this.entries = res.entries;
      this.nextKey = res.nextKey;
      this.loadingMore = false;
      this.errorText = '';
      if (res.paginated) {
        this.canRecursive = true;
      }
      this.lastSuccess = Date.now();
      this.saveView();
      this.pruneSelection();
      this.loadState = res.entries.length === 0 ? LoadState.EMPTY : LoadState.READY;
      this.loadDetail = '';
      this.refreshSlow = false;
      this.stale = false;
      this.staleDetail = '';
      this.resetRetry();
    } catch (e) {
      if (seq !== this.reqSeq) {
        return;
      }
      this.stopSlowWatch();
      this.refreshSlow = false;
      if (isCancelledError(e as Object)) {
        this.loading = false;
        return;
      }
      const f: LoadFailure = classifyError(e as Object);
      if (this.entries.length > 0) {
        // 有缓存：保留旧数据 + 过期提示（超时/不可达不吞掉列表）
        this.stale = true;
        this.staleDetail = f.detail;
        this.loadState = LoadState.READY;
        this.errorText = '';
        if (keepStale) {
          this.toast(f.detail);
        }
        this.scheduleAutoRetry(f.state);
      } else {
        this.entries = [];
        this.nextKey = '';
        this.errorText = f.detail;
        this.loadDetail = f.detail;
        this.loadState = f.state;
        this.scheduleAutoRetry(f.state);
      }
    }
    this.loading = false;
    if (force) {
      this.loadingMore = false;
    }
  }

  // ── 状态机：loading / slow / network / auth / empty / stale ──

  private startSlowWatch(seq: number, hadData: boolean): void {
    this.stopSlowWatch();
    this.slowElapsed = 0;
    this.refreshElapsed = 0;
    this.slowTimer = setTimeout((): void => {
      this.slowTimer = -1;
      if (seq !== this.reqSeq) {
        return;
      }
      if (hadData) {
        this.refreshSlow = true;
        this.refreshElapsed = LOAD_SLOW_MS / 1000;
      } else {
        this.loadState = LoadState.SLOW;
        this.slowElapsed = LOAD_SLOW_MS / 1000;
      }
      this.slowTicker = setInterval((): void => {
        if (seq !== this.reqSeq) {
          this.stopSlowWatch();
          return;
        }
        if (hadData) {
          this.refreshElapsed += 1;
        } else {
          this.slowElapsed += 1;
        }
      }, 1000);
    }, LOAD_SLOW_MS);
  }

  private stopSlowWatch(): void {
    if (this.slowTimer >= 0) {
      clearTimeout(this.slowTimer);
      this.slowTimer = -1;
    }
    if (this.slowTicker >= 0) {
      clearInterval(this.slowTicker);
      this.slowTicker = -1;
    }
  }

  // 取消等待：丢弃迟到的响应（seq 自增），保留旧数据
  private cancelSlowLoad(): void {
    this.reqSeq += 1;
    this.stopSlowWatch();
    this.loading = false;
    this.refreshSlow = false;
    this.slowCancelled = true;
    this.loadState = this.entries.length > 0 ? LoadState.READY : LoadState.SLOW;
  }

  private retryLoad(): void {
    this.slowCancelled = false;
    this.stale = false;
    this.staleDetail = '';
    this.refreshSlow = false;
    this.resetRetry();
    void this.loadDir(this.currentDir, true, false, true);
  }

  private scheduleAutoRetry(state: LoadState): void {
    if (state !== LoadState.NETWORK) {
      return;
    }
    this.clearRetryTimer();
    const delay: number = Math.min(2000 * Math.pow(2, this.retryAttempt), 30000);
    this.retryAttempt += 1;
    this.retryTimer = setTimeout((): void => {
      this.retryTimer = -1;
      void this.loadDir(this.currentDir, false, true, true);
    }, delay);
  }

  private clearRetryTimer(): void {
    if (this.retryTimer >= 0) {
      clearTimeout(this.retryTimer);
      this.retryTimer = -1;
    }
  }

  private resetRetry(): void {
    this.clearRetryTimer();
    this.retryAttempt = 0;
  }

  private openSettings(): void {
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    const p: Record<string, Object> = {};
    p['stack'] = st;
    pushRoute(st, 'settings', p);
  }

  // 加载更多（游标；仅按钮触发）
  private async loadMore(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.nextKey.length === 0 || this.loadingMore) {
      return;
    }
    this.loadingMore = true;
    const seq: number = ++this.reqSeq;
    try {
      const opts: HfListOpts = hfListOptsOf(this.recursive, this.nextKey);
      const res: HfListResult = await withTimeout(
        hfListFiles(c, this.humanName, this.currentDir, opts), LOAD_TIMEOUT_MS);
      if (seq !== this.reqSeq) {
        return;
      }
      this.entries = this.entries.concat(res.entries);
      this.nextKey = res.nextKey;
    } catch (e) {
      this.toast(classifyError(e as Object).detail);
    } finally {
      this.loadingMore = false;
    }
  }

  // 老控制器探测：带 recursive 参数 → 301 回一层列表（paginated=false）
  private probeRecursive(): void {
    const c: AtConnection | null = this.conn;
    if (c === null || this.humanName.length === 0) {
      return;
    }
    const opts: HfListOpts = new HfListOpts();
    opts.recursive = true;
    opts.limit = 1;
    withTimeout(hfListFiles(c, this.humanName, '', opts), LOAD_TIMEOUT_MS)
      .then((r: HfListResult): void => {
        this.canRecursive = r.paginated;
        if (!r.paginated && this.recursive) {
          this.recursive = false;
        }
      }).catch((_e: Object): void => {
        this.canRecursive = false;
      });
  }

  private async loadTrashCount(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      const list: HfTrashEntry[] = await withTimeout(
        hfListTrash(c, this.humanName), LOAD_TIMEOUT_MS);
      this.trashCount = list.length;
    } catch (e) {
      this.trashCount = 0;
    }
  }

  // 配额（工具条进度 / 文案）：随列表与刷新静默取数，失败 → 「配额获取失败」
  private async loadQuota(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.quotaLoading = true;
    try {
      this.quota = await withTimeout(hfGetQuota(c, this.humanName), LOAD_TIMEOUT_MS);
      this.quotaFailed = false;
    } catch (e) {
      this.quotaFailed = true;
    } finally {
      this.quotaLoading = false;
    }
  }

  // ---------- 轮询 ----------

  private startPoll(): void {
    this.stopPoll();
    this.pollTimer = setInterval((): void => {
      // 404 / 加载更多中 / 搜索态：不打扰（插件 shouldPoll 同口径）
      if (!hfShouldPollOf(this.conn !== null, this.loadingMore, this.searchActive(), this.errorText)) {
        return;
      }
      void this.reload(true);
    }, HF_POLL_MS);
  }

  private stopPoll(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  // ---------- 视图 / 排序 ----------

  private async onViewChange(index: number): Promise<void> {
    const v: string = hfViewOfIndex(index);
    if (v === this.view) {
      return;
    }
    this.detailRel = '';
    this.clearSelection();
    this.view = v;
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    await saveFilesView(ctx, v);
  }

  private onSort(key: string, asc: boolean): void {
    this.sortKey = key;
    this.sortAsc = asc;
    this.saveView();
  }

  private toggleRecursive(v: boolean): void {
    if (v === this.recursive) {
      return;
    }
    this.clearSelection();
    this.detailRel = '';
    this.entries = [];
    this.nextKey = '';
    this.recursive = v;
    void this.loadDir(this.currentDir, false, false, true);
  }

  // ---------- 导航 ----------

  private enterDir(dir: string): void {
    this.clearSelection();
    this.detailRel = '';
    this.clearSearch();
    this.entries = [];
    this.nextKey = '';
    void this.loadDir(dir, true, false, false);
  }

  // ---------- 全局搜索 ----------

  private searchActive(): boolean {
    return hfSearchActiveOf(this.searchTerm, this.searchUnavailable);
  }

  // 搜索编排在 HumanFilesSearchCtl（防抖/序号门/分页/清空；状态仍落本页 @State）
  private ensureSearchCtl(): HumanFilesSearchCtl {
    if (this.searchCtl !== null) {
      return this.searchCtl;
    }
    const host: HfSearchHost = new HfSearchHost();
    host.getConn = (): AtConnection | null => this.conn;
    host.getHuman = (): string => this.humanName;
    host.getRaw = (): string => this.searchRaw;
    host.getEntries = (): HfEntry[] => this.searchEntries;
    host.getNextKey = (): string => this.searchNextKey;
    host.getLoadingMore = (): boolean => this.searchLoadingMore;
    host.setRaw = (v: string): void => { this.searchRaw = v; };
    host.setTerm = (v: string): void => { this.searchTerm = v; };
    host.setEntries = (v: HfEntry[]): void => { this.searchEntries = v; };
    host.setNextKey = (v: string): void => { this.searchNextKey = v; };
    host.setLoading = (v: boolean): void => { this.searchLoading = v; };
    host.setLoadingMore = (v: boolean): void => { this.searchLoadingMore = v; };
    host.setError = (v: string): void => { this.searchError = v; };
    host.setUnavailable = (v: boolean): void => { this.searchUnavailable = v; };
    host.toast = (msg: string): void => { this.toast(msg); };
    this.searchCtl = new HumanFilesSearchCtl(host);
    return this.searchCtl;
  }

  private onSearch(raw: string): void {
    this.searchRaw = raw;
    this.ensureSearchCtl().schedule();
  }

  private clearSearch(): void {
    this.ensureSearchCtl().clear();
  }

  private applySearch(): void {
    this.ensureSearchCtl().apply();
  }

  private searchLoadMore(): void {
    this.ensureSearchCtl().loadMore();
  }

  private onSearchActivate(e: HfEntry): void {
    if (e.isDir) {
      this.enterDir(e.rel.replace(/\/+$/, ''));
      return;
    }
    this.openDetail(e);
  }

  // ---------- 选择 ----------

  private toggleSel(rel: string): void {
    this.selected = hfToggleSelectedOf(this.selected, rel);
  }

  private selectAll(): void {
    if (this.selected.length >= this.entries.length) {
      this.selected = [];
      return;
    }
    this.selected = this.entries.map((e: HfEntry): string => e.rel);
    this.multiSelect = true;
  }

  private clearSelection(): void {
    this.selected = [];
    this.multiSelect = false;
  }

  // 刷新 / 切目录后剔除已消失的路径
  private pruneSelection(): void {
    this.selected = hfPrunedSelectedOf(this.selected, this.entries);
  }

  private onRowTap(e: HfEntry): void {
    if (this.multiSelect) {
      this.toggleSel(e.rel);
      return;
    }
    if (e.isDir) {
      this.enterDir(e.rel);
      return;
    }
    this.openDetail(e);
  }

  private onMultiSelectToggle(): void {
    if (this.multiSelect) {
      this.clearSelection();
      return;
    }
    this.multiSelect = true;
  }

  // ---------- 详情 ----------

  private openDetail(e: HfEntry): void {
    this.detailRel = e.rel;
    this.detailIsDir = e.isDir;
    if (hfWideOf(this.pageW)) {
      return; // 宽屏右栏内联；目录不占详情槽（页面下方判断）
    }
    const bag: HfDetailBag = hfDetailBagOf(e, this.entries, this.isDark, this.ensureOps(), (): void => {
      this.closeDetailDialog();
      this.detailRel = '';
    });
    void this.getUIContext().getPromptAction().openCustomDialog(
      moduleDialogOptions(this.gateDetail, hfWideOf(this.pageW), (): void => {
        this.detailSheet(bag);
      })).then((id: number): void => {
      this.detailDialogId = id;
    }).catch((err: Error): void => {
      this.toast(err.message);
    });
  }

  private closeDetailDialog(): void {
    if (this.detailDialogId >= 0) {
      this.getUIContext().getPromptAction().closeCustomDialog(this.detailDialogId);
      this.detailDialogId = -1;
    }
  }

  // ---------- 回收站 / 配额 ----------

  private openTrash(): void {
    if (this.conn === null) {
      this.toast(t($r('app.string.at_settings_no_conn')));
      return;
    }
    const bag: HfTrashBag = hfTrashBagOf(this.isDark, this.humanName, this.conn, (): void => {
      this.closeTrashDialog();
    }, (n: number): void => {
      this.trashCount = n;
    });
    void this.getUIContext().getPromptAction().openCustomDialog(
      moduleDialogOptions(this.gateTrash, hfWideOf(this.pageW), (): void => {
        this.trashSheet(bag);
      })).then((id: number): void => {
      this.trashDialogId = id;
    }).catch((err: Error): void => {
      this.toast(err.message);
    });
  }

  private closeTrashDialog(): void {
    if (this.trashDialogId >= 0) {
      this.getUIContext().getPromptAction().closeCustomDialog(this.trashDialogId);
      this.trashDialogId = -1;
    }
    void this.loadTrashCount();
  }

  // 同步设置弹窗——不门 conn：数据源是本地同步引擎（落盘态），离线也可看状态/
  // 范围/冲突/导出；「立即同步」在弹窗内判连接并提示（at_settings_no_conn）
  private openSyncSettings(): void {
    if (!this.syncSupported) {
      return;
    }
    const bag: HfSyncSettingsBag = hfSyncSettingsBagOf(this.isDark, this.canRecursive, (): void => {
      this.closeSyncSettingsDialog();
    });
    void this.getUIContext().getPromptAction().openCustomDialog(
      moduleDialogOptions(this.gateSyncSettings, hfWideOf(this.pageW), (): void => {
        this.syncSettingsSheet(bag);
      })).then((id: number): void => {
      this.syncSettingsDialogId = id;
    }).catch((err: Error): void => {
      this.toast(err.message);
    });
  }

  private closeSyncSettingsDialog(): void {
    if (this.syncSettingsDialogId >= 0) {
      this.getUIContext().getPromptAction().closeCustomDialog(this.syncSettingsDialogId);
      this.syncSettingsDialogId = -1;
    }
  }

  private openQuota(): void {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.toast(t($r('app.string.at_settings_no_conn')));
      return;
    }
    void withTimeout(hfGetQuota(c, this.humanName), LOAD_TIMEOUT_MS).then((q: HfQuota): void => {
      this.quota = q;
      this.quotaFailed = false;
      this.ensureOps().openQuotaSheet(q, this.canEditQuota);
    }).catch((e: Object): void => {
      this.quotaFailed = true;
      this.toast(classifyError(e as Object).detail);
    });
  }

  // ---------- 批量 ----------

  private async batchDownload(): Promise<void> {
    const picked: HfEntry[] = hfSelectedEntriesOf(this.entries, this.selected);
    const items: HfEntry[] = hfBatchFilesOf(picked);
    const dirs: number = hfSelectedDirsOf(picked);
    if (dirs > 0) {
      this.toast(tf($r('app.string.at_files_batch_dir_skip'), dirs));
    }
    if (items.length === 0) {
      return;
    }
    this.dlTotal = items.length;
    this.dlDone = 0;
    for (const e of items) {
      await this.ensureOps().downloadEntry(e);
      this.dlDone = this.dlDone + 1;
    }
    this.dlDone = -1;
    this.dlTotal = 0;
  }

  private async batchDelete(): Promise<void> {
    const all: HfEntry[] = hfSelectedEntriesOf(this.entries, this.selected);
    const files: HfEntry[] = hfBatchFilesOf(all);
    const dirs: number = all.length - files.length;
    if (dirs > 0) {
      this.toast(tf($r('app.string.at_files_batch_dir_delete_skip'), dirs));
    }
    if (files.length === 0) {
      return;
    }
    const ok: boolean = await new Promise<boolean>((resolve: (v: boolean) => void): void => {
      this.getUIContext().showAlertDialog({
        title: tf($r('app.string.at_files_delete_batch_title'), files.length),
        message: t($r('app.string.at_files_delete_batch_msg')),
        autoCancel: true,
        buttons: [
          {
            value: t($r('app.string.common_cancel')),
            fontColor: $r('app.color.text_secondary'),
            action: (): void => {
              resolve(false);
            }
          },
          {
            value: t($r('app.string.at_files_action_delete')),
            fontColor: $r('app.color.status_error'),
            action: (): void => {
              resolve(true);
            }
          }
        ]
      });
    });
    if (!ok) {
      return;
    }
    this.batchBusy = true;
    const r: HfBatchResult = await this.ensureOps().batchDelete(files);
    this.batchBusy = false;
    if (r.failed > 0) {
      this.toast(tf($r('app.string.at_files_batch_failed'), r.ok, r.failed));
    } else {
      this.toast(tf($r('app.string.at_files_batch_deleted'), r.ok));
    }
    this.clearSelection();
    this.detailRel = '';
    void this.reload(true);
  }

  // ---------- 撤销 ----------

  private showUndo(trashId: string, name: string): void {
    this.undoId = trashId;
    this.undoName = name;
    if (this.undoTimer >= 0) {
      clearTimeout(this.undoTimer);
    }
    this.undoTimer = setTimeout((): void => {
      this.undoId = '';
      this.undoName = '';
      this.undoTimer = -1;
    }, HF_UNDO_MS);
  }

  private async onUndo(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.undoId.length === 0) {
      return;
    }
    const id: string = this.undoId;
    try {
      await hfRestoreTrash(c, this.humanName, id, false);
      this.toast(t($r('app.string.at_files_trash_restored')));
      this.undoId = '';
      this.undoName = '';
      if (this.undoTimer >= 0) {
        clearTimeout(this.undoTimer);
        this.undoTimer = -1;
      }
      await this.reload(true);
      await this.loadTrashCount();
    } catch (e) {
      this.toast(e instanceof Error ? (e as Error).message : String(e));
    }
  }

  // ---------- 行操作（ops） ----------

  private ensureOps(): HumanFilesOps {
    if (this.ops !== null) {
      return this.ops;
    }
    const host: HumanFilesOpsHost = new HumanFilesOpsHost();
    host.getConn = (): AtConnection | null => this.conn;
    host.getHuman = (): string => this.humanName;
    host.isWide = (): boolean => hfWideOf(this.pageW);
    host.entriesOf = (dir: string): HfEntry[] | null => dir === this.currentDir ? this.entries : null;
    host.dirOptions = (): string[] => hfDirOptions(this.entries, this.currentDir);
    host.targetDir = (): string => hfResolveTargetDir('', this.currentDir);
    host.targetLabel = (): string => hfTargetDirLabel(this.currentDir, t($r('app.string.at_files_my_files')));
    host.onChanged = (): void => { void this.loadDir(this.currentDir, false, true, true); };
    host.afterMove = (oldRel: string, newRel: string): void => {
      this.currentDir = hfAfterMoveDirOf(this.currentDir, oldRel, newRel);
      this.detailRel = '';
      void this.loadDir(this.currentDir, false, true, true);
      this.saveView();
    };
    host.onTrashChanged = (): void => { void this.loadTrashCount(); };
    host.onUndo = (trashId: string, name: string): void => { this.showUndo(trashId, name); };
    host.onDetail = (e: HfEntry): void => { this.openDetail(e); };
    host.onPurgeForbidden = (): void => {
      // 弹窗内已自行隐藏；这里只保留页面态一致性
    };
    host.onQuotaForbidden = (): void => { this.canEditQuota = false; };
    host.onOpenTrash = (): void => { this.openTrash(); };
    host.onOpProgress = (name: string, status: string): void => { this.opName = name; this.opStatus = status; };
    this.ops = new HumanFilesOps(this.getUIContext(), host);
    return this.ops;
  }

  private onMenuAction(e: HfEntry, action: string): void {
    if (action === 'enter') {
      this.enterDir(e.rel.replace(/\/+$/, ''));
      return;
    }
    this.ensureOps().onMenuAction(e, action);
  }

  // ---------- 视图记忆 / 文案 ----------

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private saveView(): void {
    hfSaveView(hfViewStateOf(this.sortKey, this.sortAsc, this.currentDir));
  }

  private async fetchDir(dir: string): Promise<HfEntry[]> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return [];
    }
    const res: HfListResult = await withTimeout(
      hfListFiles(c, this.humanName, dir, hfListOptsOf(this.recursive, '')), LOAD_TIMEOUT_MS);
    // 树逐层同排序口径（插件 sortTreeLevels）
    return hfSortEntriesBy(res.entries, this.sortKey, this.sortAsc);
  }

  // ---------- 子组件绑定回调（箭头字段：保住页面 this；等价旧页内联箭头，build 只传引用） ----------

  private cbView = (index: number): void => { void this.onViewChange(index); };
  private cbSearch = (raw: string): void => { this.onSearch(raw); };
  private cbSearchClear = (): void => { this.clearSearch(); };
  private cbUpload = (): void => { this.uploadNonce += 1; };
  private cbNewFolder = (): void => { this.ensureOps().openNewFolder(); };
  private cbTrash = (): void => { this.openTrash(); };
  private cbSyncSettings = (): void => { this.openSyncSettings(); };
  private cbRefresh = (): void => {
    this.clearSearch();
    this.refreshing = true;
    void this.loadDir(this.currentDir, false, false, true).finally((): void => {
      this.refreshing = false;
    });
  };
  private cbMultiSelectToggle = (): void => { this.onMultiSelectToggle(); };
  private cbEditQuota = (): void => { this.openQuota(); };
  private cbRecursive = (v: boolean): void => { this.toggleRecursive(v); };
  private cbOpDismiss = (): void => { this.opName = ''; this.opStatus = ''; };
  private cbUndo = (): void => { void this.onUndo(); };
  private cbEnterDir = (dir: string): void => { this.enterDir(dir); };
  private cbBatchDownload = (): void => { void this.batchDownload(); };
  private cbBatchDelete = (): void => { void this.batchDelete(); };
  private cbClearSelection = (): void => { this.clearSelection(); };
  private cbItemFinished = (): void => { void this.loadDir(this.currentDir, false, true, true); };
  private cbSearchHeaderClear = (): void => { this.clearSearch(); this.detailRel = ''; };
  private cbActivate = (e: HfEntry): void => { this.onSearchActivate(e); };
  private cbMenuAction = (e: HfEntry, action: string): void => { this.onMenuAction(e, action); };
  private cbSearchLoadMore = (): void => { this.searchLoadMore(); };
  private cbSearchRetry = (): void => { this.applySearch(); };
  private cbCancelSlow = (): void => { this.cancelSlowLoad(); };
  private cbRetry = (): void => { this.retryLoad(); };
  private cbSettings = (): void => { this.openSettings(); };
  private cbReloadCurrent = (): void => { void this.loadDir(this.currentDir, false, false, true); };
  private cbRowTap = (e: HfEntry): void => { this.onRowTap(e); };
  private cbToggleSelect = (rel: string): void => { this.toggleSel(rel); };
  private cbSort = (key: string, asc: boolean): void => { this.onSort(key, asc); };
  private cbSelectAll = (): void => { this.selectAll(); };
  private cbLoadMore = (): void => { void this.loadMore(); };
  private cbDetailPreview = (e: HfEntry): void => { void this.ensureOps().previewEntry(e); };
  private cbDetailDownload = (e: HfEntry): void => { void this.ensureOps().downloadEntry(e); };
  private cbDetailOverwrite = (e: HfEntry): void => { void this.ensureOps().overwriteUpload(e); };
  private cbDetailDelete = (e: HfEntry): void => { void this.ensureOps().deleteEntry(e); };
  private cbFetchDir = (dir: string): Promise<HfEntry[]> => { return this.fetchDir(dir); };

  // ---------- 构建片段 ----------

  // 三个弹窗（详情/回收站/同步设置）的 sheet builder 必须走本页 @Builder 方法：
  // openCustomDialog 的 builder 闭包是裸函数，其内调用全局 @Builder 函数
  // 不经编译器组件化注册路径，运行时缺 observeComponentCreation2 静态 →
  // 点弹窗 100% 崩进程（两条独立 jscrash；根因同
  // customTitleBar 注释 7cb9ea5 双设备复现）。组件壳见 components/files/HumanFilesDialogs。
  @Builder
  detailSheet(bag: HfDetailBag) {
    HumanFilesDetailDialog({ bag: bag })
  }

  @Builder
  trashSheet(bag: HfTrashBag) {
    HumanFilesTrashDialog({ bag: bag })
  }

  @Builder
  syncSettingsSheet(bag: HfSyncSettingsBag) {
    HumanFilesSyncSettingsDialog({ bag: bag })
  }

  // 标题栏内容走本页 @Builder：stackBuilder 闭包是裸函数，其内直接实例化 @Component
  // 不经编译器组件化转换，运行时裸 class 调用即崩（7cb9ea5 双设备复现）。
  @Builder
  customTitleBar() {
    HumanFilesTitleBar({ isDark: this.isDark })
  }

  build() {
    HdsNavDestination() {
      Row() {
        Column() {
          if (this.conn === null) {
            HumanFilesNoConnBlock()
          } else {
            // 窄屏（<700vp）间距 10→6：配合工具条压缩，首行上移进 30% 屏高
            Column({ space: (this.pageW > 0 && this.pageW < 700) ? 6 : 10 }) {
              // 顶部编排区：沉浸占位 → 工具条 → 上传队列 → 进度/搜索头/面包屑/提示条 → 批量条
              HumanFilesChrome({
                isDark: this.isDark,
                pageW: this.pageW,
                view: this.view,
                searchRaw: this.searchRaw,
                quota: this.quota,
                quotaFailed: this.quotaFailed,
                quotaLoading: this.quotaLoading,
                canEditQuota: this.canEditQuota,
                trashCount: this.trashCount,
                multiSelect: this.multiSelect,
                refreshing: this.refreshing,
                syncSupported: this.syncSupported,
                entries: this.entries,
                recursive: this.recursive,
                canRecursive: this.canRecursive,
                currentDir: this.currentDir,
                searchActive: this.searchActive(),
                searchEntries: this.searchEntries,
                searchUnavailable: this.searchUnavailable,
                opName: this.opName,
                opStatus: this.opStatus,
                undoId: this.undoId,
                undoName: this.undoName,
                selected: this.selected,
                dlDone: this.dlDone,
                dlTotal: this.dlTotal,
                batchBusy: this.batchBusy,
                uploadNonce: this.uploadNonce,
                onView: this.cbView,
                onSearch: this.cbSearch,
                onSearchClear: this.cbSearchClear,
                onUpload: this.cbUpload,
                onNewFolder: this.cbNewFolder,
                onTrash: this.cbTrash,
                onSyncSettings: this.cbSyncSettings,
                onRefresh: this.cbRefresh,
                onMultiSelectToggle: this.cbMultiSelectToggle,
                onEditQuota: this.cbEditQuota,
                onRecursiveToggle: this.cbRecursive,
                onOpDismiss: this.cbOpDismiss,
                onUndo: this.cbUndo,
                onEnterDir: this.cbEnterDir,
                onBatchDownload: this.cbBatchDownload,
                onBatchDelete: this.cbBatchDelete,
                onClearSelection: this.cbClearSelection,
                onItemFinished: this.cbItemFinished,
                onSearchHeaderClear: this.cbSearchHeaderClear
              })
              // 内容区：搜索结果 / 六态 / 宽屏主从分栏 / 三视图列表 / 详情槽
              HumanFilesContentArea({
                isDark: this.isDark,
                pageW: this.pageW,
                entries: this.entries,
                selected: this.selected,
                multiSelect: this.multiSelect,
                view: this.view,
                sortKey: this.sortKey,
                sortAsc: this.sortAsc,
                loading: this.loading,
                errorText: this.errorText,
                nextKey: this.nextKey,
                loadingMore: this.loadingMore,
                currentDir: this.currentDir,
                searchRaw: this.searchRaw,
                searchTerm: this.searchTerm,
                searchEntries: this.searchEntries,
                searchLoading: this.searchLoading,
                searchLoadingMore: this.searchLoadingMore,
                searchError: this.searchError,
                searchUnavailable: this.searchUnavailable,
                searchNextKey: this.searchNextKey,
                loadState: this.loadState,
                loadDetail: this.loadDetail,
                refreshSlow: this.refreshSlow,
                refreshElapsed: this.refreshElapsed,
                stale: this.stale,
                staleDetail: this.staleDetail,
                slowElapsed: this.slowElapsed,
                slowCancelled: this.slowCancelled,
                showSettings: this.conn === null,
                detailRel: this.detailRel,
                detailIsDir: this.detailIsDir,
                onActivate: this.cbActivate,
                onMenuAction: this.cbMenuAction,
                onSearchLoadMore: this.cbSearchLoadMore,
                onSearchRetry: this.cbSearchRetry,
                onCancelSlow: this.cbCancelSlow,
                onRetry: this.cbRetry,
                onSettings: this.cbSettings,
                onUploadCta: this.cbUpload,
                onReloadCurrent: this.cbReloadCurrent,
                onEnterDir: this.cbEnterDir,
                onRowTap: this.cbRowTap,
                onToggleSelect: this.cbToggleSelect,
                onSort: this.cbSort,
                onSelectAll: this.cbSelectAll,
                onLoadMore: this.cbLoadMore,
                onDetailPreview: this.cbDetailPreview,
                onDetailDownload: this.cbDetailDownload,
                onDetailOverwrite: this.cbDetailOverwrite,
                onDetailDelete: this.cbDetailDelete,
                fetchDir: this.cbFetchDir
              })
            }
            .width('100%')
            .height('100%')
            .padding({ top: 0, left: HF_HPAD, right: HF_HPAD, bottom: 24 })
          }
        }
        .width(hfContentClampWOf(this.pageW))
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
      if (this.searchRaw.length > 0) {
        this.clearSearch();
        return true;
      }
      if (this.multiSelect || this.selected.length > 0) {
        this.clearSelection();
        return true;
      }
      if (this.detailRel.length > 0) {
        this.detailRel = '';
        this.closeDetailDialog();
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
        }
      },
      content: {
        stackBuilder: (): void => {
          this.customTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
