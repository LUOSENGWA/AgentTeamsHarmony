/*
 * 集群管理（二级页）—— 对齐 Web manage/ClusterSection.tsx + components/OpsPanel.tsx
 * （含 manage/ClusterMetaCard.tsx）的窄屏（1 栏）形态：
 *   控制器卡    部署模式 / Workers / Teams / Humans / Controller 版本（/status 401/403 整卡隐藏）
 *   集群状态    版本卡（AgentTeams 镜像 tag + Higress 探测，10min 缓存、静默降级）
 *                  + GET /controller/api/v1/status 键值卡（手动刷新）
 *   集群负载    GET /sglang/loads（每 DP rank 卡；自适应轮询 1s/5s；404 = 模块未启用整段隐藏）
 *   四入口卡    组件日志 / 审计 / 运行诊断 / 运行时批量升级（日志/审计/运行诊断进各自二级页；升级在本页详情态）
 * 轮询仅在页面在屏且概览态进行（aboutToAppear → aboutToDisappear；进升级详情停概览轮询）。
 * 宽屏（≥950vp）状态/负载/版本卡两列；窄屏单列。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { uiMaterial } from '@kit.ArkUI';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW, BP_2COL } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition, pushRoute } from '../services/NavPush';
import { CONN_STORE_EVENT, APP_FOREGROUND_EVENT } from '../services/AppEvents';
import { isAppForeground } from '../services/AtPoller';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { storageAcctOf } from '../services/AccountScope';
import { AtRequestError } from '../services/ConnectionService';
import {
  fetchClusterStatus, timeOfDay,
  ClusterInfo, fetchClusterInfo,
  ControllerVersion, fetchControllerVersion
} from '../services/AtOps';
import { SglangLoads, SglangRank, fetchSglangLoads } from '../services/AtData';
import { showToast } from '../components/PromptUtil';
import { RuntimeUpgradePanel } from '../components/RuntimeUpgradePanel';
import { WbSection } from '../components/workbench/WbSection';
import { StatusKvCard, SglangRankCard } from '../components/manage/ManageClusterOverview';
import { ClusterMetaCard } from '../components/ops/ClusterMetaCard';
import { OpsStatCard, OpsEntryCard } from '../components/ops/OpsCards';
import { SwrBlob, swrKey } from '../services/local/AtSwr';
import { objOf, strOf } from '../services/JsonUtil';
import { hostContext } from '../services/HostContext';

const SG_FAST_MS: number = 1000;
const SG_SLOW_MS: number = 5000;

@Builder
export function OpsPageBuilder(_name: string, param: Object) {
  OpsPage({ params: param })
}

@Component
export struct OpsPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;

  @State conn: AtConnection | null = null;
  @State refreshing: boolean = false; // 下拉刷新指示器（主 Scroll 外层 Refresh；完成/失败都复位）

  // 概览 / 升级详情（插件 ClusterSection 的 clusterView 窄屏形态：详情同页切换）
  @State view: string = 'overview';

  // 控制器卡（与「集群状态」同源；/status 401/403 = 整卡隐藏）
  @State statusHidden: boolean = false;

  // 集群状态
  @State status: Record<string, Object> | null = null;
  @State statusKeys: string[] = [];
  @State statusLoading: boolean = false;
  @State statusOpen: boolean = true;
  // 集群版本卡（慢变事实：不进轮询，仅进页 + 手动刷新；失败静默降级 null）
  @State cluster: ClusterInfo | null = null;
  @State clusterLoading: boolean = false;
  // 控制器服务版本（GET /api/v1/version；与 /status 同鉴权，无需 L1；失败静默降级 null）
  @State ctlVersion: ControllerVersion | null = null;

  // SGLang 负载
  @State sglang: SglangLoads | null = null;
  @State sglangOff: boolean = false;
  @State sglangOpen: boolean = true;
  @State sglangError: string = '';
  @State sgUpdatedAt: number = 0;
  @State sgLoading: boolean = false;
  // 刷新脉冲（插件绿点：每收到一帧负载快照亮一次）
  @State pulseScale: number = 1;
  @State pulseOpacity: number = 0.45;
  private prevKv: Map<number, number> = new Map<number, number>();
  private sgFingerprint: string = '';
  private sgStable: number = 0;
  private swr: SwrBlob = new SwrBlob();

  private sgTimerId: number = -1;
  private sgBusy: boolean = false;
  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
  };
  // 回前台重挂 SGLang 自适应链（后台断链后不自动重排）
  private appFgListener: Callback<emitter.EventData> = (): void => {
    this.scheduleSg();
  };
  private themeListener: ThemeListener | null = null;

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
    emitter.on(APP_FOREGROUND_EVENT, this.appFgListener);
    void this.reload();
  }

  aboutToDisappear(): void {
    this.stopPolling();
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    emitter.off(APP_FOREGROUND_EVENT, this.appFgListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async reload(force: boolean = false): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    this.seedStatus();
    // force = 下拉刷新：四路取数 force 透传绕缓存；等待完成再复位指示器（失败由各段既有提示承接）
    const jobs: Promise<void>[] = [
      this.loadStatus(!force), this.loadCluster(force), this.loadCtlVersion(force), this.loadSg(!force)
    ];
    this.startPolling();
    if (force) {
      try { await Promise.all(jobs); } finally { this.refreshing = false; }
    }
  }

  // SWR seed：进页先出本地缓存的集群状态键值表（命中则集群状态段不再转圈），后台由 loadStatus 刷新
  private seedStatus(): void {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const acct: string = storageAcctOf(c);
    this.swr.load('ops', acct, 'status').then((e): void => {
      if (e !== null && e.s.length > 0 && this.status === null) {
        const rec: Record<string, Object> | null = objOf(JSON.parse(e.s) as Object);
        if (rec !== null) {
          this.status = rec;
          this.statusKeys = Object.keys(rec);
          this.statusLoading = false;
        }
      }
    }).catch((): void => {});
  }

  private startPolling(): void {
    this.stopPolling();
    this.scheduleSg();
  }

  private stopPolling(): void {
    if (this.sgTimerId >= 0) {
      clearTimeout(this.sgTimerId);
      this.sgTimerId = -1;
    }
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private wide(): boolean {
    return this.pageW >= BP_2COL;
  }

  // 401/403 = 当前身份不可见控制器视图（插件 ClusterMetaCard 整卡隐藏口径）
  private deniedOf(e: Object): boolean {
    if (!(e instanceof AtRequestError)) {
      return false;
    }
    const msg: string = (e as AtRequestError).message;
    return msg === 'HTTP 401' || msg === 'HTTP 403';
  }

  // ───────────────────────── 控制器卡 ─────────────────────────

  private metaMode(): string {
    const st: Record<string, Object> | null = this.status;
    const fromStatus: string = st === null ? '' : strOf(st, 'kubeMode', '');
    if (fromStatus.length > 0) {
      return fromStatus;
    }
    const v: ControllerVersion | null = this.ctlVersion;
    return v !== null && v.kubeMode.length > 0 ? v.kubeMode : '—';
  }

  private metaCount(key: string): string {
    const st: Record<string, Object> | null = this.status;
    if (st === null) {
      return '—';
    }
    const v: Object = st[key];
    return typeof v === 'number' ? `${v as number}` : '—';
  }

  private controllerVersionText(): string {
    const v: ControllerVersion | null = this.ctlVersion;
    return v !== null && v.controller.length > 0 ? v.controller : '—';
  }

  private devNote(): string {
    const v: ControllerVersion | null = this.ctlVersion;
    return v !== null && v.controller === 'dev' ? t($r('app.string.at_ops_meta_dev')) : '';
  }

  // ───────────────────────── 集群状态 ─────────────────────────

  private async loadStatus(silent: boolean): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.status = null;
      this.statusKeys = [];
      this.statusLoading = false;
      return;
    }
    const dk: string = swrKey(['ops', storageAcctOf(c), 'status']);
    if (!this.swr.beginDedupe(dk)) {
      return;   // 去重：已有在途请求，合并跳过
    }
    if (this.status === null) {
      this.statusLoading = true;
    }
    try {
      const data: Record<string, Object> | null = await fetchClusterStatus(c);
      this.status = data;
      this.statusKeys = data === null ? [] : Object.keys(data);
      this.statusHidden = false;
      if (data !== null) {
        void this.swr.save('ops', storageAcctOf(c), 'status', JSON.stringify(data));
      }
    } catch (e) {
      this.statusHidden = this.deniedOf(e);
      if (!silent) {
        this.toast(t($r('app.string.at_ops_status_fail')));
      }
    } finally {
      this.statusLoading = false;
      this.swr.endDedupe(dk);
    }
  }

  private statusValue(v: Object): string {
    if (v === undefined || v === null) {
      return '—';
    }
    if (typeof v === 'object') {
      return JSON.stringify(v);
    }
    return String(v);
  }

  private agentteamsVersion(): string {
    const c: ClusterInfo | null = this.cluster;
    return c !== null && c.agentteamsVersion !== null ? c.agentteamsVersion as string : '';
  }

  private higressVersion(): string {
    const c: ClusterInfo | null = this.cluster;
    return c !== null && c.higressVersion !== null ? c.higressVersion as string : '';
  }

  // Higress 副标：来源（file=集群容器配置 / env=集群容器环境变量）；拿不到版本 → 探测失败
  private higressSub(): string {
    const c: ClusterInfo | null = this.cluster;
    if (c === null) {
      return '';
    }
    if (c.higressVersion !== null && c.higressSource.length > 0) {
      return tf($r('app.string.at_ops_ver_source'),
        t(c.higressSource === 'file' ? $r('app.string.at_ops_ver_src_file') : $r('app.string.at_ops_ver_src_env')));
    }
    return c.higressError.length > 0 ? t($r('app.string.at_ops_ver_probe_fail')) : '';
  }

  // 集群版本卡（refresh=true = 手动刷新强刷；静默降级——
  // 无 L1 token / 全链失败 → cluster=null，版本卡不渲染，不 toast）
  private async loadCluster(refresh: boolean = false): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.cluster = null;
      this.clusterLoading = false;
      return;
    }
    if (this.cluster === null) {
      this.clusterLoading = true;
    }
    try {
      this.cluster = await fetchClusterInfo(c, refresh);
    } catch (e) {
      // 静默降级（Web 同款：拿不到版本不阻塞集群管理页）
    } finally {
      this.clusterLoading = false;
    }
  }

  // 控制器服务版本（/api/v1/version，10min 缓存；refresh=true = 手动刷新强刷；
  // 静默降级——端点不可达 / 非 2xx → 显「—」，不 toast）
  private async loadCtlVersion(refresh: boolean = false): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.ctlVersion = null;
      return;
    }
    try {
      this.ctlVersion = await fetchControllerVersion(c, refresh);
    } catch (e) {
      // 静默降级（与集群版本卡同口径）
    }
  }

  // ───────────────────────── SGLang 负载 ─────────────────────────

  private sgFingerprintOf(l: SglangLoads): string {
    const parts: string[] = [];
    for (const r of l.ranks) {
      parts.push(`${r.dpRank}:${r.numRunningReqs}:${r.numWaitingReqs}:${r.numUsedTokens}:${r.tokenUsage}:${r.genThroughput}`);
    }
    return parts.join('|');
  }

  // 刷新脉冲：每收到一帧负载快照亮一次（插件 remount key 动画的鸿蒙等价）
  private pulseOnce(): void {
    this.pulseScale = 1.9;
    this.pulseOpacity = 1;
    this.getUIContext().animateTo({ duration: 900, curve: Curve.EaseOut }, (): void => {
      this.pulseScale = 1;
      this.pulseOpacity = 0.45;
    });
  }

  private scheduleSg(): void {
    if (this.view !== 'overview' || !isAppForeground()) {
      return;
    }
    if (this.sgTimerId >= 0) {
      clearTimeout(this.sgTimerId);
      this.sgTimerId = -1;
    }
    const ms: number = this.sgStable >= 2 ? SG_SLOW_MS : SG_FAST_MS;
    this.sgTimerId = setTimeout((): void => {
      void this.loadSg(true);
    }, ms);
  }

  private async loadSg(silent: boolean): Promise<void> {
    // 后台断链（不重排；回前台由 APP_FOREGROUND_EVENT 重挂）+ in-flight 合并（下拉不与轮询并发）
    if (!isAppForeground() || this.sgBusy) {
      return;
    }
    this.sgBusy = true;
    try {
      const c: AtConnection | null = this.conn;
      if (c === null) {
        this.sglang = null;
        this.sgLoading = false;
        return;
      }
      if (this.sglang === null) {
        this.sgLoading = true;
      }
      // fetchSglangLoads 不抛：off = 模块未启用（停轮询整段隐藏）；error = 非 2xx/传输错误
      const r = await fetchSglangLoads(c);
      if (r.off) {
        this.sglangOff = true;
        this.sglang = null;
        this.sglangError = '';
        this.sgLoading = false;
        return;
      }
      this.sglangOff = false;
      if (r.loads !== null) {
        this.sglangError = '';
        const fp: string = this.sgFingerprintOf(r.loads);
        if (fp === this.sgFingerprint) {
          this.sgStable += 1;
        } else {
          this.sgStable = 0;
        }
        this.sgFingerprint = fp;
        const nextPrev: Map<number, number> = new Map<number, number>();
        for (const rank of r.loads.ranks) {
          nextPrev.set(rank.dpRank, rank.numUsedTokens);
        }
        this.prevKv = nextPrev;
        this.sglang = r.loads;
        this.sgUpdatedAt = Date.now();
        this.pulseOnce();
      } else if (!silent) {
        this.sglangError = r.error;
      }
      this.sgLoading = false;
      this.scheduleSg();
    } finally {
      this.sgBusy = false;
    }
  }

  // 相对上一次轮询 KV 占用有变化（推理在跑）
  private rankKvChanged(rank: SglangRank): boolean {
    const prev: number | undefined = this.prevKv.get(rank.dpRank);
    return prev !== undefined && prev !== rank.numUsedTokens;
  }

  private sgVersion(): string {
    const l: SglangLoads | null = this.sglang;
    return l !== null ? l.version : '';
  }

  private sgAccelerators(): string {
    const l: SglangLoads | null = this.sglang;
    return l !== null && l.numAccelerators > 0 ? `${l.numAccelerators}` : '?';
  }

  // ───────────────────────── 入口 / 详情导航 ─────────────────────────

  // 日志详情：App 独立窗口（List 滚动 + 15s 轮询在 OpsLogPage，等同插件 OpsLogPane）
  private openLogWindow(): void {
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    const param: Record<string, Object> = { 'stack': st };
    pushRoute(st, 'opslog', param);
  }

  // 审计详情：审计二级页（AuditPage）
  private openAudit(): void {
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    const param: Record<string, Object> = { 'stack': st };
    pushRoute(st, 'audit', param);
  }

  // 运行诊断：运行诊断二级页（RuntimeDiagnosticsPage，monitoring 快照 + 容器日志）
  private openDiagnostics(): void {
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    const param: Record<string, Object> = { 'stack': st };
    pushRoute(st, 'rtdiag', param);
  }

  // 运行时批量升级：插件详情栏 → 本页详情态；概览轮询停（与插件详情态不挂概览一致）
  private openUpgrade(): void {
    this.view = 'upgrade';
    this.stopPolling();
  }

  private backToOverview(): void {
    this.view = 'overview';
    this.scheduleSg();
  }

  // ───────────────────────── 布局 ─────────────────────────

  @Builder
  iconBtn(icon: Resource, busy: boolean, onTap: () => void) {
    // 工具条图标为瞬时动作 → 真按钮（带按压态）；busy 沿用既有 .enabled 门
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Image(icon)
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
    .enabled(!busy)
    .onClick((): void => {
      onTap();
    })
  }

  // 状态键值卡（卡面与管理工作台共用 StatusKvCard）
  @Builder
  statusCard(key: string) {
    StatusKvCard({
      label: key,
      value: this.status !== null ? this.statusValue(this.status[key]) : ''
    })
  }

  // 单 rank 负载卡（卡面与管理工作台共用 SglangRankCard；kvChanged 的 prevKv 状态留在本页）
  @Builder
  rankCard(rank: SglangRank) {
    SglangRankCard({
      rank: rank,
      accelerator: this.sglang !== null ? this.sglang.accelerator : '',
      kvChanged: this.rankKvChanged(rank)
    })
  }

  // 控制器卡 + 集群状态（版本卡 + /status 键值卡）
  @Builder
  statusSection() {
    Column() {
      WbSection({
        title: t($r('app.string.at_ops_status')),
        // 插件 ⓘ 悬停提示 → 内联副标（触屏无 hover）
        summary: t($r('app.string.at_ops_status_info')),
        expanded: this.statusOpen,
        isDark: this.isDark,
        // string.json 无通用「刷新」串（仅各面板自有 at_*_refresh）→ 复用既有 at_rc_refresh（值同「刷新」）
        trailingText: t($r('app.string.common_refresh')),
        onToggle: (): void => {
          this.statusOpen = !this.statusOpen;
        },
        onTrailingTap: (): void => {
          // 插件刷新 = refreshStatus + refreshClusterInfo（控制器版本卡无手动刷新入口）
          void this.loadStatus(false);
          void this.loadCluster(true);
        }
      }) {
        Column() {
          if (this.cluster === null && this.statusKeys.length === 0) {
            Text(this.statusLoading
              ? t($r('app.string.common_loading'))
              : t($r('app.string.at_ops_status_empty')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ top: 24, bottom: 24 })
          } else {
            Grid() {
              // 集群版本卡（AgentTeams / Higress）：仅 /cluster-info 成功时出卡（插件同口径）
              if (this.cluster !== null) {
                GridItem() {
                  OpsStatCard({
                    label: t($r('app.string.at_ops_ver_agentteams')),
                    value: this.agentteamsVersion()
                  })
                }
                GridItem() {
                  OpsStatCard({
                    label: t($r('app.string.at_ops_ver_higress')),
                    value: this.higressVersion(),
                    sub: this.higressSub()
                  })
                }
              }
              ForEach(this.statusKeys, (key: string): void => {
                GridItem() {
                  this.statusCard(key)
                }
              }, (key: string): string => `kv:${key}`)
            }
            .columnsTemplate(this.wide() ? '1fr 1fr' : '1fr')
            .rowsGap(10)
            .columnsGap(10)
            .width('100%')
          }
        }
        .width('100%')
      }
    }
    .width('100%')
    .margin({ bottom: UiTokens.cardVGap })
  }

  // 集群负载（404 = 未启用，整段隐藏）
  @Builder
  loadSection() {
    if (!this.sglangOff) {
      Column() {
        WbSection({
          title: t($r('app.string.at_ops_load')),
          expanded: this.sglangOpen,
          isDark: this.isDark,
          onToggle: (): void => {
            this.sglangOpen = !this.sglangOpen;
          }
        }) {
          Column() {
            Row() {
              Row({ space: 6 }) {
                // 刷新脉冲（插件绿点：每收到一帧负载快照亮一次）
                if (this.sglang !== null) {
                  Column()
                    .width(8)
                    .height(8)
                    .borderRadius(4)
                    .backgroundColor($r('app.color.status_success'))
                    .scale({ x: this.pulseScale, y: this.pulseScale })
                    .opacity(this.pulseOpacity)
                }
                Text(t($r('app.string.at_ops_load_sub')))
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.text_secondary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                  .onClick(() => {
                    this.toast(t($r('app.string.at_ops_load_info')));
                  })
              }
              .layoutWeight(1)
              this.iconBtn($r('app.media.refresh_cw'), this.sgLoading, (): void => {
                void this.loadSg(false);
              })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .margin({ bottom: 10 })

            if (this.sglangError.length > 0) {
              Text(this.sglangError)
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.status_error'))
                .backgroundColor($r('app.color.danger_bg'))
                .borderRadius(8)
                .padding(10)
                .width('100%')
            } else if (this.sglang === null && this.sgLoading) {
              Text(t($r('app.string.common_loading')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.text_tertiary'))
                .padding({ top: 16, bottom: 16 })
            } else if (this.sglang === null) {
              Text(t($r('app.string.at_ops_load_empty')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.text_tertiary'))
                .padding({ top: 16, bottom: 16 })
            } else if (this.sglang.ranks.length === 0) {
              Text(t($r('app.string.at_ops_load_empty')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.text_tertiary'))
                .padding({ top: 16, bottom: 16 })
            } else {
              Grid() {
                ForEach(this.sglang.ranks, (rank: SglangRank): void => {
                  GridItem() {
                    this.rankCard(rank)
                  }
                }, (rank: SglangRank): string => `rank_${rank.dpRank}`)
              }
              .columnsTemplate(this.wide() ? '1fr 1fr' : '1fr')
              .rowsGap(8)
              .columnsGap(8)

              Row() {
                if (this.sgVersion().length > 0) {
                  Text(tf($r('app.string.at_ops_sg_footer'), this.sgVersion(), this.sgAccelerators()))
                    .fontSize(UiTokens.fsChip)
                    .fontColor($r('app.color.text_secondary'))
                }
                if (this.sgUpdatedAt > 0) {
                  Text(tf($r('app.string.at_ops_updated'), timeOfDay(this.sgUpdatedAt)))
                    .fontSize(UiTokens.fsChip)
                    .fontColor($r('app.color.text_secondary'))
                    .margin({ left: 10 })
                }
              }
              .width('100%')
              .margin({ top: 8 })
            }
          }
          .width('100%')
        }
      }
      .width('100%')
      .margin({ bottom: UiTokens.cardVGap })
    }
  }

  // 四入口卡（日志/审计两列；运行诊断 + 运行时批量升级整行）
  @Builder
  entrySection() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Column() {
          OpsEntryCard({
            icon: $r('app.media.activity'),
            title: t($r('app.string.at_manage_cluster_logs')),
            sub: t($r('app.string.at_manage_cluster_logs_sub')),
            a11y: t($r('app.string.at_ops_entry_logs_a11y')),
            onTap: (): void => {
              this.openLogWindow();
            }
          })
        }
        .layoutWeight(1)
        Column() {
          OpsEntryCard({
            icon: $r('app.media.history'),
            title: t($r('app.string.at_manage_cluster_audit')),
            sub: t($r('app.string.at_manage_cluster_audit_sub')),
            a11y: t($r('app.string.at_ops_entry_audit_a11y')),
            onTap: (): void => {
              this.openAudit();
            }
          })
        }
        .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      OpsEntryCard({
        icon: $r('app.media.gauge'),
        title: t($r('app.string.at_manage_cluster_diag')),
        sub: t($r('app.string.at_manage_cluster_diag_sub')),
        a11y: t($r('app.string.at_ops_entry_diag_a11y')),
        onTap: (): void => {
          this.openDiagnostics();
        }
      })

      OpsEntryCard({
        icon: $r('app.media.refresh_cw'),
        title: t($r('app.string.at_manage_cluster_upgrade')),
        sub: t($r('app.string.at_manage_cluster_upgrade_sub')),
        a11y: t($r('app.string.at_ops_entry_upgrade_a11y')),
        onTap: (): void => {
          this.openUpgrade();
        }
      })
    }
    .width('100%')
    .padding({ top: 4 })
  }

  @Builder
  overview() {
    Refresh({ refreshing: $$this.refreshing }) {
      Scroll() {
        Column() {
          // 沉浸：内容从 y=0 起、滚到标题栏之下（平台 blur 罩住）；首占位 = 栏体 106
          Column()
            .width('100%')
            .height(UiTokens.secondaryTopInset)

          // 控制器卡（与集群状态同源，401/403 整卡隐藏）
          ClusterMetaCard({
            hidden: this.statusHidden,
            loading: this.status === null && this.statusLoading,
            wide: this.wide(),
            kubeMode: this.metaMode(),
            workers: this.metaCount('totalWorkers'),
            teams: this.metaCount('totalTeams'),
            humans: this.metaCount('totalHumans'),
            controllerVersion: this.controllerVersionText(),
            devNote: this.devNote()
          })

          // 集群状态
          this.statusSection()

          // 集群负载
          this.loadSection()

          // 四入口卡
          this.entrySection()
        }
        .width('100%')
        .constraintSize({ minHeight: '100%' })
        // 顶部不留白（106 占位是首项）；底部只留手势条 inset（二级页不用 bottomInset）
        .padding({ top: 0, bottom: UiTokens.secondaryEndInset })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
    }
    .width('100%')
    .height('100%')
    .onRefreshing((): void => {
      void this.reload(true);
    })
  }

  // 运行时批量升级详情（插件详情栏 RuntimeUpgradePanel 的窄屏形态；返回回概览）
  @Builder
  upgradeDetail() {
    Column() {
      Column()
        .width('100%')
        .height(UiTokens.secondaryTopInset)
      Scroll() {
        Column() {
          Row({ space: 4 }) {
            Text('‹')
              .fontSize(20)
              .fontColor(accentColor(this.isDark))
            Text(t($r('app.string.at_ops_back_overview')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor(accentColor(this.isDark))
          }
          .width('100%')
          .height(44)
          .alignItems(VerticalAlign.Center)
          .onClick((): void => {
            this.backToOverview();
          })

          // 运行时升级（两阶段就地升级 + 失败自动回滚；生产变更 = 二次确认门）
          Column() {
            Row() {
              Column() {
                Text(t($r('app.string.at_upgrade_title')))
                  .fontSize(UiTokens.fsBody)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.text_primary_strong'))
                Text(t($r('app.string.at_upgrade_sub')))
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.text_tertiary'))
                  .margin({ top: 2 })
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .onClick(() => {
                    this.toast(t($r('app.string.at_upgrade_title_info')));
                  })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
            }
            .width('100%')
            .alignItems(VerticalAlign.Top)
            .margin({ bottom: 10 })
            RuntimeUpgradePanel({ conn: this.conn, isDark: this.isDark })
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ minHeight: '100%' })
        .padding({ top: 0, bottom: UiTokens.secondaryEndInset })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(t($r('app.string.at_ops_title')))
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
        Column() {
          if (this.conn === null) {
            Column() {
              // 沉浸：首子占位 = 栏体 106
              Column()
                .width('100%')
                .height(UiTokens.secondaryTopInset)
              Text(t($r('app.string.at_settings_no_conn')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .textAlign(TextAlign.Center)
            }
            .width('100%')
            .height('100%')
          } else if (this.view === 'upgrade') {
            this.upgradeDetail()
          } else {
            this.overview()
          }
        }
        .width(wideClampW(this.pageW))
        .height('100%')
        // 沉浸：标题栏悬浮在内容之上（平台 GRADIENT_BLUR 罩住滚动内容），内容 y=0 起 + 首项占位 106
        // 底部 inset 只在概览/详情内层内容 Column 给一次（secondaryEndInset），此处不重复
        .padding({
          left: UiTokens.pageHMargin,
          right: UiTokens.pageHMargin
        })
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
      // 升级详情态：系统返回先回概览（不直接离页）
      if (this.view === 'upgrade') {
        this.backToOverview();
        return true;
      }
      return popSelfOnBack(this.stack);
    })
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
        // 背景与模糊交给平台（沉浸 blur）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），返回箭头由 HDS 托管
        stackBuilder: (): void => {
          this.customTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
