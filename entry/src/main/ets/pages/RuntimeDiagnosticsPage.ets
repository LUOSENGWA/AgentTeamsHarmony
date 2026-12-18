/*
 * 运行诊断（二级页）—— 容器指标快照 + 容器日志。契约以源码为准：
*   agentteams-controller internal/server/monitoring.go + internal/backend/docker_monitoring.go
*   GET /controller/api/v1/monitoring?page&limit&search        → 快照（模式/采样时间/分页）
 *   GET /controller/api/v1/monitoring/{kind}/{name}/logs?tail  → 容器日志（尾 N 行）
 * 权限门：仅 Controller 管理员或 Manager 可读——
 *   403 = 当前身份无运行诊断权限（整页诚实说明 + 指路「组件日志」入口）；
 *   405/501 = 当前部署不支持容器数据源（整页门，不伪造数据）；
 *   其他码 = 可重试错误态（保留上次数据）。
 * 可空指针字段（cpuPercent/memoryUsageBytes/memoryLimitBytes/...）缺省 = 未知 → 显「—」，
 * 不得以 0 冒充真实值。坏行不拖垮整表（单行缺 kind/name = localError，行内诚实提示）。
 * 行点开 →「容器日志」窗口级对话框：本机 NavDestination 子树内 bindSheet/bindContentCover
 *   全灭（见 SheetDiag.ets / ModelsPage.ets 注释），沿用 openCustomDialog + moduleDialogOptions
 *   + DialogFrame（窄屏贴底 = 半模态形态，宽屏居中）；日志失败 404/501/502 行内诚实文案。
 * 15s 静默刷新（AtPoller 前后台门控）；静默失败保留上次数据并标「可能已过期」。
 * 骨架同 AuditPage（HdsNavDestination + 标题栏渐变模糊 + 连接变化重取）。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { uiMaterial } from '@kit.ArkUI';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW, BP_LG } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { AtPoller } from '../services/AtPoller';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { describeAtError } from '../services/ConnectionService';
import { hostContext } from '../services/HostContext';
import {
  MonitoringItem, MonitoringPageData, MonitoringQuery, MonitoringLogs, MonitoringHttpError,
  fetchMonitoringPage, fetchMonitoringLogs, timeOfDayOf
} from '../services/AtMonitoring';
import { SheetGate, moduleDialogOptions } from '../components/SheetGate';
import { DialogFrame } from '../components/DialogFrame';
import { DiagRowCard } from '../components/monitoring/DiagTable';

const DIAG_POLL_MS: number = 15000;
const DIAG_LIMIT: number = 12;
const DIAG_LOG_TAIL: number = 300;
const DIAG_MONO: string = 'HarmonyOS Sans Mono';

@Builder
export function RuntimeDiagnosticsPageBuilder(_name: string, param: Object) {
  RuntimeDiagnosticsPage({ params: param })
}

@Component
export struct RuntimeDiagnosticsPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;

  @State conn: AtConnection | null = null;
  @State diagRefreshing: boolean = false;

  // 快照态
  @State mode: string = '';
  @State sampledAt: string = '';
  @State items: MonitoringItem[] = [];
  @State total: number = 0;
  @State page: number = 1;
  @State totalPages: number = 1;
  @State loading: boolean = false;
  @State stale: boolean = false;   // 静默刷新失败 → 保留上次数据并标「可能已过期」
  // 门态
  @State denied: boolean = false;     // 403 权限门
  @State unsupported: boolean = false; // 405/501 数据源门
  @State errText: string = '';        // 非门错误（可重试）
  // 搜索（服务端 search，回车 / 按钮触发）
  @State searchInput: string = '';
  @State search: string = '';

  private fetchInFlight: boolean = false;
  private poller: AtPoller | null = null;

  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
  };
  private themeListener: ThemeListener | null = null;

  // 容器日志对话框（窗口级；窄屏贴底 = 半模态形态）
  private logGate: SheetGate = new SheetGate('rtdiag.logs');
  private logDialogId: number = -1;
  @State logItem: MonitoringItem | null = null;
  @State logLoading: boolean = false;
  @State logText: string = '';
  @State logErr: string = '';
  @State logTruncated: boolean = false;
  @State logSampledAt: string = '';

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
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
    this.stopPolling();
    // 离屏时关未决的窗口级对话框（返回键/遮罩关闭由框架托管，这里兜底程序化关闭）
    if (this.logDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.logDialogId);
      this.logDialogId = -1;
    }
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    this.denied = false;
    this.unsupported = false;
    this.errText = '';
    this.stale = false;
    void this.fetchSnapshot(false);
    this.startPolling();
  }

  private startPolling(): void {
    this.stopPolling();
    this.poller = new AtPoller((): Promise<boolean> => {
      return this.pollTick();
    }, DIAG_POLL_MS);
    this.poller.start();
  }

  private stopPolling(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  // 轮询单拍：403/405/501 终态短路（守卫跳过 true；其余喂 AtPoller 退避）
  private async pollTick(): Promise<boolean> {
    if (this.denied || this.unsupported) {
      return true;
    }
    return this.fetchSnapshot(true);
  }

  // 取值（silent = 轮询静默刷新）。返回值喂 AtPoller 退避：
  // 守卫/终态跳过 true；手动触发的失败 → 错误态（true，不退避）；静默失败 → stale + false
  private async fetchSnapshot(silent: boolean): Promise<boolean> {
    if (this.fetchInFlight) {
      return true;
    }
    const c: AtConnection | null = this.conn;
    if (c === null || this.denied || this.unsupported) {
      this.loading = false;
      return true;
    }
    this.fetchInFlight = true;
    if (!silent) {
      this.loading = true;
      this.errText = '';
    }
    const q: MonitoringQuery = new MonitoringQuery();
    q.page = this.page;
    q.limit = DIAG_LIMIT;
    q.search = this.search;
    let ok: boolean = true;
    try {
      const data: MonitoringPageData = await fetchMonitoringPage(c, q);
      this.mode = data.mode;
      this.sampledAt = data.sampledAt;
      this.items = data.items;
      this.total = data.total;
      // 服务端权威分页值（越界页由服务端 clamp 到末页）
      this.page = data.page;
      this.totalPages = data.totalPages;
      this.stale = false;
    } catch (e) {
      const err: Error = e as Error;
      if (err instanceof MonitoringHttpError) {
        const code: number = err.code;
        if (code === 403) {
          // 权限门：整页诚实说明 + 指路「组件日志」入口
          this.denied = true;
          this.items = [];
        } else if (code === 405 || code === 501) {
          // 数据源门：当前部署不支持容器数据源（不伪造数据）
          this.unsupported = true;
          this.items = [];
        } else if (!silent) {
          // err 已被 instanceof 收窄为 MonitoringHttpError；显式按 Error 名义型上转（arkts-no-structural-typing）
          this.errText = describeAtError(t($r('app.string.at_diag_err_retry')), err as Error);
        } else {
          // 静默失败：保留上次数据，标「可能已过期」
          this.stale = true;
          ok = false;
        }
      } else if (!silent) {
        this.errText = describeAtError(t($r('app.string.at_diag_err_retry')), err);
      } else {
        this.stale = true;
        ok = false;
      }
    } finally {
      this.fetchInFlight = false;
      this.loading = false;
    }
    return ok;
  }

  // 搜索（服务端 search）：回车 / 按钮触发；条件变化 → 回到第一页
  private applySearch(): void {
    const s: string = this.searchInput.trim();
    if (s === this.search) {
      return;
    }
    this.search = s;
    this.page = 1;
    void this.fetchSnapshot(false);
  }

  private goPage(delta: number): void {
    const target: number = this.page + delta;
    if (target < 1 || target > this.totalPages || target === this.page) {
      return;
    }
    this.page = target;
    void this.fetchSnapshot(false);
  }

  private refreshNow(): void {
    this.stale = false;
    void this.fetchSnapshot(false);
  }

  // 行点开 → 「容器日志」窗口级对话框（本机 NavDestination 子树 bindSheet 全灭，
  // 见 SheetDiag.ets / ModelsPage.ets；窄屏贴底 = 半模态形态）
  private openLogs(item: MonitoringItem): void {
    this.logItem = item;
    this.logText = '';
    this.logErr = '';
    this.logTruncated = false;
    this.logSampledAt = '';
    // 行缺 kind/name：日志路径无法拼出，不发请求（对话框内诚实文案）
    if (item.localError) {
      this.logErr = t($r('app.string.at_diag_logs_fail_local'));
    } else {
      this.logLoading = true;
    }
    this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.logGate, this.pageW >= BP_LG, (): void => { this.logSheetBuilder() }
    )).then((id: number): void => {
      this.logDialogId = id;
    }).catch((e: Error): void => {
      this.logDialogId = -1;
    });
    if (!item.localError) {
      void this.loadLogs();
    }
  }

  private closeLogs(): void {
    if (this.logDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.logDialogId);
      this.logDialogId = -1;
    }
    this.logItem = null;
  }

  // 容器日志 tail 300（since 缺省 = 不传，服务端取最后 tail 行）；失败行内诚实文案
  private async loadLogs(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const it: MonitoringItem | null = this.logItem;
    if (c === null || it === null) {
      this.logLoading = false;
      return;
    }
    try {
      const logs: MonitoringLogs = await fetchMonitoringLogs(c, it.kind, it.name, DIAG_LOG_TAIL, '');
      this.logText = logs.text;
      this.logTruncated = logs.truncated;
      this.logSampledAt = logs.sampledAt;
      this.logErr = '';
    } catch (e) {
      const err: Error = e as Error;
      if (err instanceof MonitoringHttpError) {
        const code: number = err.code;
        if (code === 404) {
          this.logErr = t($r('app.string.at_diag_logs_fail_404'));
        } else if (code === 501) {
          this.logErr = t($r('app.string.at_diag_logs_fail_501'));
        } else if (code === 502) {
          this.logErr = t($r('app.string.at_diag_logs_fail_502'));
        } else {
          // 同上：收窄变量按 Error 名义型上转
          this.logErr = describeAtError(t($r('app.string.at_diag_logs_fail_other')), err as Error);
        }
      } else {
        this.logErr = describeAtError(t($r('app.string.at_diag_logs_fail_other')), err);
      }
    } finally {
      this.logLoading = false;
    }
  }

  private logTitle(): string {
    const it: MonitoringItem | null = this.logItem;
    if (it !== null && it.name.length > 0) {
      return tf($r('app.string.at_diag_logs_title'), it.name);
    }
    return t($r('app.string.at_diag_logs_plain'));
  }

  private modeLabel(): string {
    if (this.mode === 'embedded') {
      return t($r('app.string.at_diag_mode_embedded'));
    }
    if (this.mode === 'k8s') {
      return t($r('app.string.at_diag_mode_k8s'));
    }
    return this.mode.length > 0 ? this.mode : '—';
  }

  // ───────────────────────── 布局 ─────────────────────────

  // 门占位（403 权限门 / 405·501 数据源门，AuditPage gateCard 同款信息结构）
  @Builder
  gateCard(titleRes: Resource, descRes: Resource, icon: Resource, warn: boolean) {
    Column() {
      Row() {
        Image(icon)
          .width(18)
          .height(18)
          .fillColor(warn ? $r('app.color.status_warning') : $r('app.color.text_tertiary'))
        Text(t(titleRes))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 8 })
      }
      .alignItems(VerticalAlign.Center)
      Text(t(descRes))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 8 })
        .width('100%')
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(16)
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(8)
  }

  // 头部：部署模式 + 采样时间 + 手动刷新（静默失败时追加「可能已过期」）
  @Builder
  headerRow() {
    Row() {
      Column({ space: 2 }) {
        Row({ space: 6 }) {
          Text(this.modeLabel())
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line') })
            .borderRadius(UiTokens.chipRadius)
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.stale) {
            Text(t($r('app.string.at_diag_stale')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.status_warning'))
              .maxLines(1)
          }
        }
        if (this.sampledAt.length > 0) {
          Text(tf($r('app.string.at_diag_sampled_at'), timeOfDayOf(this.sampledAt)))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      // 刷新为瞬时动作 → 真按钮（带按压态）；busy 沿用既有 .enabled 门
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Image($r('app.media.refresh_cw'))
          .width(16)
          .height(16)
          .fillColor(accentColor(this.isDark))
      }
      .width(30)
      .height(30)
      .padding(7)
      .borderRadius(15)
      .backgroundColor($r('app.color.card_bg'))
      .systemMaterial(new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.THIN, interactive: true }))
      .enabled(!this.loading)
      .accessibilityText(t($r('app.string.at_diag_refresh_a11y')))
      .onClick((): void => {
        this.refreshNow();
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ bottom: 10 })
  }

  // 搜索行：服务端 search（对 name/kind/runtime/phase 小写子串匹配）
  @Builder
  searchRow() {
    Row({ space: 8 }) {
      TextInput({ placeholder: t($r('app.string.at_diag_search_ph')), text: $$this.searchInput })
        .fontSize(14)
        .fontColor($r('app.color.input_text'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(18)
        .height(36)
        .layoutWeight(1)
        .caretColor(this.isDark ? this.theme.accentDark : this.theme.accent)
        .onSubmit((): void => {
          this.applySearch();
        })
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.at_diag_search_btn')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(Color.White)
      }
      .height(36)
      .borderRadius(18)
      .padding({ left: 14, right: 14 })
      .backgroundColor(accentColor(this.isDark))
      .onClick((): void => {
        this.applySearch();
      })
    }
    .width('100%')
    .margin({ bottom: 10 })
  }

  // 分页行：上/下页 + page/totalPages（页边界由服务端 clamp，这里只防按钮越点）
  @Builder
  pagerRow() {
    Row() {
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.at_diag_prev')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .height(28)
      .padding({ left: 12, right: 12 })
      .borderRadius(UiTokens.chipRadius)
      .backgroundColor($r('app.color.card_bg'))
      .border({ width: 1, color: $r('app.color.line') })
      .enabled(this.page > 1 && !this.loading)
      .onClick((): void => {
        this.goPage(-1);
      })
      Text(tf($r('app.string.at_diag_page_of'), this.page, this.totalPages))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ left: 12, right: 12 })
        .maxLines(1)
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.at_diag_next')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .height(28)
      .padding({ left: 12, right: 12 })
      .borderRadius(UiTokens.chipRadius)
      .backgroundColor($r('app.color.card_bg'))
      .border({ width: 1, color: $r('app.color.line') })
      .enabled(this.page < this.totalPages && !this.loading)
      .onClick((): void => {
        this.goPage(1);
      })
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .margin({ bottom: 10 })
  }

  // 表格区：错误 banner / 加载 / 空态 / 行卡（行可点 → 容器日志）
  @Builder
  rowsSection() {
    Column() {
      if (this.errText.length > 0) {
        Text(this.errText)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .backgroundColor($r('app.color.danger_bg'))
          .borderRadius(8)
          .padding(10)
          .width('100%')
          .margin({ bottom: 8 })
      }
      if (this.loading && this.items.length === 0) {
        Row() {
          LoadingProgress()
            .width(18)
            .height(18)
            .color($r('app.color.text_tertiary'))
          Text(t($r('app.string.common_loading')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 8 })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 24, bottom: 24 })
      } else if (this.items.length === 0) {
        Column() {
          Text(this.total > 0 ? tf($r('app.string.at_diag_total'), this.total) : t($r('app.string.at_diag_empty')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .padding({ top: 24, bottom: 4 })
            .width('100%')
            .textAlign(TextAlign.Center)
          if (this.errText.length > 0) {
            // 数据空且有错误 → 重试按钮（错误 banner 保留在上方）
            Button({ type: ButtonType.Normal, stateEffect: true }) {
              Text(t($r('app.string.common_retry')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.status_error'))
            }
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor($r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line') })
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .margin({ top: 8 })
            .onClick((): void => {
              this.errText = '';
              void this.fetchSnapshot(false);
            })
          }
        }
        .width('100%')
      } else {
        ForEach(this.items, (item: MonitoringItem): void => {
          DiagRowCard({
            item: item,
            isDark: this.isDark,
            onTap: (): void => {
              this.openLogs(item);
            }
          })
        }, (item: MonitoringItem): string => `diag_${item.kind}_${item.name}`)
        Text(tf($r('app.string.at_diag_total'), this.total))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 4, bottom: 8 })
      }
    }
    .width('100%')
  }

  // ───────────────────────── 容器日志对话框 ─────────────────────────

  @Builder
  logSheetBuilder() {
    DialogFrame({
      title: this.logTitle(),
      onClose: (): void => {
        this.closeLogs();
      },
      content: (): void => {
        this.logBody();
      },
      actions: (): void => {
        this.logActions();
      }
    })
  }

  @Builder
  logBody() {
    if (this.logLoading) {
      Row() {
        LoadingProgress()
          .width(18)
          .height(18)
          .color($r('app.color.text_tertiary'))
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ left: 8 })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .padding({ top: 24, bottom: 24 })
    } else if (this.logErr.length > 0) {
      // 失败诚实态（404/501/502/传输层），不伪造内容
      Text(this.logErr)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.status_error'))
        .backgroundColor($r('app.color.danger_bg'))
        .borderRadius(8)
        .padding(10)
        .width('100%')
        .wordBreak(WordBreak.BREAK_ALL)
    } else if (this.logText.length === 0) {
      Text(t($r('app.string.at_diag_logs_empty')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .padding({ top: 24, bottom: 24 })
        .textAlign(TextAlign.Center)
    } else {
      Column({ space: 2 }) {
        Row() {
          Text(tf($r('app.string.at_diag_logs_tail'), DIAG_LOG_TAIL))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
          Blank()
          if (this.logSampledAt.length > 0) {
            Text(tf($r('app.string.at_diag_sampled_at'), timeOfDayOf(this.logSampledAt)))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .maxLines(1)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        if (this.logTruncated) {
          Text(t($r('app.string.at_diag_logs_truncated')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
            .width('100%')
        }
        // 等宽单色文本；配色口径同 OpsLogPage（深色 #c9d1d9 on #0d1117 / 浅色 #24292f on #f6f8fa）
        Text(this.logText)
          .fontSize(UiTokens.fsCaption)
          .lineHeight(18)
          .fontFamily(DIAG_MONO)
          .fontColor(this.isDark ? '#c9d1d9' : '#24292f')
          .backgroundColor(this.isDark ? '#0d1117' : '#f6f8fa')
          .padding(8)
          .borderRadius(8)
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
  }

  @Builder
  logActions() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Text(t($r('app.string.at_diag_logs_reload')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor(Color.White)
    }
    .height(36)
    .borderRadius(18)
    .padding({ left: 18, right: 18 })
    .backgroundColor(accentColor(this.isDark))
    .enabled(!this.logLoading)
    .onClick((): void => {
      void this.loadLogs();
    })
  }

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：
    // ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题
    // 实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(t($r('app.string.at_diag_title')))
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(56)
    .padding({ left: 80, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    HdsNavDestination() {
      Row() {
        if (this.conn === null || this.denied || this.unsupported) {
          Column() {
            // 沉浸：首占位 = 栏体 106（让门卡不被标题栏带遮住）
            Column()
              .width('100%')
              .height(UiTokens.secondaryTopInset)
            if (this.conn === null) {
              Text(t($r('app.string.at_settings_no_conn')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .textAlign(TextAlign.Center)
            } else if (this.denied) {
              this.gateCard($r('app.string.at_diag_denied_title'), $r('app.string.at_diag_denied_desc'),
                $r('app.media.triangle_alert'), true)
            } else {
              this.gateCard($r('app.string.at_diag_unsupported_title'), $r('app.string.at_diag_unsupported_desc'),
                $r('app.media.gauge'), false)
            }
          }
          .width(wideClampW(this.pageW))
          .height('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({
            left: UiTokens.pageHMargin,
            right: UiTokens.pageHMargin,
            bottom: UiTokens.secondaryEndInset
          })
          .backgroundColor($r('app.color.page_bg'))
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
        } else {
          Refresh({ refreshing: $$this.diagRefreshing }) {
            Scroll() {
              Column() {
                // 沉浸：内容从 y=0 起、滚到标题栏之下（平台 blur 罩住）；首占位 = 栏体 106
                Column()
                  .width('100%')
                  .height(UiTokens.secondaryTopInset)
                this.headerRow()
                this.searchRow()
                if (this.items.length > 0 && !this.loading) {
                  this.pagerRow()
                }
                this.rowsSection()
              }
              .width('100%')
              .constraintSize({ minHeight: '100%' })
            }
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Auto)
            .align(Alignment.Top)
            .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
            // 顶部不留白（106 占位是首项）；底部只留手势条 inset（二级页不用 bottomInset）
            .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 0, bottom: UiTokens.secondaryEndInset })
          }
          .width(wideClampW(this.pageW))
          .height('100%')
          .onRefreshing((): void => {
            this.stale = false;
            void this.fetchSnapshot(false).then((): void => {
              this.diagRefreshing = false;
            }).catch((): void => {
              this.diagRefreshing = false;
            });
          })
        }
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
    .onBackPressed((): boolean => popSelfOnBack(this.stack))
    .titleBar({
      style: {
        // enableScrollEffect=false：只生效 originalStyle（滚动不插值变色）；GRADIENT_BLUR 直接生效模糊，
        // 内容滚过标题栏时被栏底模糊 + 主题色罩住（沉浸光感）
        scrollEffectOpts: {
          enableScrollEffect: false,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        blurStrategy: BlurStrategy.ENABLE,
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            // 蒙层外扩必须落在生效态（enableScrollEffect=false → 只有 originalStyle 生效），
            // 否则平台默认外扩 32 会在栏底留中性灰带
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
        // 背景与模糊交给平台（沉浸 blur）；这里只接管标题文字，返回箭头由 HDS 托管
        stackBuilder: (): void => {
          this.customTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
