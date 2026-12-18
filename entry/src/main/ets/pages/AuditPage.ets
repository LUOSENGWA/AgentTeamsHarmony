/*
 * 审计日志（二级页）—— 1:1 对齐 Web components/AuditLog.tsx（仅服务端过滤，无本地搜索，
 * Web 同款；三组过滤在窄屏展开为两行 chips：标题栏 kind + range，团队候选数量不定留列表头）：
 *   数据面 GET /controller/api/v1/audit（keyset 分页，时间倒序，limit 50）
 *   过滤：kind 4 类目 + 时间范围（1d/7d/30d/all）+ 团队（候选空=全部）
 *   列：时间 / 操作者 / 类型 / 对象（+团队）/ 动作 / 变更 / 详情（严重度徽标）；
 *      Web 七列宽表在手机上横向不可用 → 一条事件 = 一张卡，七字段全保留。
 * 双门占位（整页替换列表，Web 同款 early return）：
 *   404 = 当前 Controller 版本暂无审计端点（升级后自动可用）；
 *   403 = 当前身份无权读取（worker 默认拒绝；L1/L2 可读）。
 * 权限视图：无 Controller 管理员 token（!hasToken）= L2 口径——默认锁定首个
 * 可访问团队、团队 chips 禁用（「视图限定本团队」tag）。
 * 30s 自动刷新（Web usePoller 30s；AtPoller 前台门控）；「加载更多」按 cursor 续页。
 * 骨架与 OpsPage 同款（HdsNavDestination + 标题栏渐变模糊 + 连接变化重取）。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial, DividerShowType } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { uiMaterial } from '@kit.ArkUI';
import { UiTokens } from '../theme/UiTokens';
import { SegChips } from '../components/workbench/SegChips';
import { areaWidthOf, wideClampW } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { AtPoller } from '../services/AtPoller';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { scopeAdmin, scopeIdentityOf } from '../services/team/teamScope';
import { storageAcctOf } from '../services/AccountScope';
import {
  AuditEvent, AuditQuery, AuditPageData, AuditHttpError,
  fetchAuditEvents, fetchAuditTeams, rangeFromOf, fmtTsOf, severityOf, diffTextOf, auditRowKey, auditEventOf
} from '../services/AtAudit';
import { describeAtError } from '../services/ConnectionService';
import { resolvedCtlToken } from '../services/local/AtLocalCore';
import { SwrBlob, swrKey, mergeById } from '../services/local/AtSwr';
import { hostContext } from '../services/HostContext';

const AUDIT_POLL_MS: number = 30000;
const AUDIT_MONO: string = 'HarmonyOS Sans Mono';

// kind 过滤类目（'' = 全部类型；值域与 Web KIND_OPTIONS 一致）
const KIND_VALUES: string[] = ['', 'capability', 'approval_level', 'channel', 'source'];
const KIND_LABELS: Resource[] = [
  $r('app.string.at_audit_kind_all'),
  $r('app.string.at_audit_kind_capability'),
  $r('app.string.at_audit_kind_approval'),
  $r('app.string.at_audit_kind_channel'),
  $r('app.string.at_audit_kind_source')
];
// 时间范围（Web RANGE_OPTIONS 同值域）
const RANGE_VALUES: string[] = ['1d', '7d', '30d', 'all'];
const RANGE_LABELS: Resource[] = [
  $r('app.string.at_audit_range_1d'),
  $r('app.string.at_audit_range_7d'),
  $r('app.string.at_audit_range_30d'),
  $r('app.string.at_audit_range_all')
];

// 过滤 chip 参袋（单参 @Builder 按引用传递 → 动态刷新。
// 官方 @Builder 条款 3：两参以上按值传递 = 首帧快照，选中态永不移动（同款 bug 已坐实）；
// 故 selected/enabled 一律在调用点由 state 派生计算，body 只读 p.*，按引用传递可刷新）
class ChipParam {
  value: string = '';
  label: string = '';
  selected: boolean = false;
  enabled: boolean = true;
}

@Builder
export function AuditPageBuilder(_name: string, param: Object) {
  AuditPage({ params: param })
}

@Component
export struct AuditPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;

  @State conn: AtConnection | null = null;

  // 过滤条件（变化 → 重置游标重取首页；全部走服务端查询，与 Web 三 Select 同语义）
  @State kind: string = '';
  @State range: string = '7d';
  @State team: string = '';
  @State teamOptions: string[] = [];

  // 事件流
  @State events: AuditEvent[] = [];
  @State cursor: string = '';
  @State hasMore: boolean = false;
  @State loading: boolean = false;
  @State loadingMore: boolean = false;
  @State notFound: boolean = false;   // 404 版本门
  @State denied: boolean = false;     // 403 权限门
  @State errText: string = '';
  @State auditRefreshing: boolean = false;   // 下拉刷新（Refresh $$ 双向绑定）
  private fetchInFlight: boolean = false;
  // 在飞期间改过滤条件：Web 由 effect 依赖变化直接再取一次；这里记 pending，
  // 当前请求收尾后按最新过滤条件补取（否则新条件要等 30s 轮询才生效）
  private pendingRefetch: boolean = false;
  private poller: AtPoller | null = null;
  private swr: SwrBlob = new SwrBlob();

  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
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
    void this.reload();
  }

  aboutToDisappear(): void {
    this.stopPolling();
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // L1 判定（Web hasCtlToken 的鸿蒙等价；身份优先）：identity ok → permissionLevel===1；
  // 身份未知 → 旧口径（有管理员 token）。原裸看 controllerToken 会把 L1 admin 误判成 L2。
  private hasToken(): boolean {
    const c: AtConnection | null = this.conn;
    return c !== null && scopeAdmin(resolvedCtlToken(c).length > 0, scopeIdentityOf(c));
  }

  // L2 且团队候选多于一个 → 团队 chips 禁用（视图已限定本团队）
  private teamLocked(): boolean {
    return !this.hasToken() && this.teamOptions.length > 1;
  }

  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    this.notFound = false;
    this.denied = false;
    this.errText = '';
    this.cursor = '';
    this.hasMore = false;
    this.pendingRefetch = false;
    // 团队候选先落定再取首页：L2 缺 ?team= 会被 Controller 拒（Web 侧 setTeam 触发 effect 重取，
    // 这里没有依赖链，必须显式等待，否则首屏按 team='' 取数）
    await this.loadTeams();
    await this.fetchPage(false);
    this.startPolling();
  }

  private startPolling(): void {
    this.stopPolling();
    this.poller = new AtPoller((): Promise<boolean> => {
      return this.pollTick();
    }, AUDIT_POLL_MS);
    this.poller.start();
  }

  private stopPolling(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  // 轮询单拍：404/403 终态短路（守卫跳过 true；其余喂 AtPoller 退避）
  private async pollTick(): Promise<boolean> {
    if (this.notFound || this.denied) {
      return true;
    }
    return this.fetchPage(false);
  }

  // 过滤条件变化 → 重置游标重取首页（双门命中时停取，Web 同款短路）
  private refetch(): void {
    this.cursor = '';
    this.hasMore = false;
    if (this.notFound || this.denied) {
      return;
    }
    if (this.fetchInFlight) {
      // Web effect 依赖变化会另起一次取数；串行请求合并为「收尾后按最新条件补取」
      this.pendingRefetch = true;
      return;
    }
    void this.fetchPage(false);
  }

  private pickKind(v: string): void {
    if (v === this.kind) {
      return;
    }
    this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, (): void => {
      this.kind = v;
    });
    this.refetch();
  }

  private pickRange(v: string): void {
    if (v === this.range) {
      return;
    }
    this.range = v;
    this.refetch();
  }

  private pickTeam(v: string): void {
    if (v === this.team) {
      return;
    }
    this.team = v;
    this.refetch();
  }

  // kind string 态 → 分段器下标（选中态由 state 派生；父页重渲染时 @Prop 同步滑块）
  private kindIndex(): number {
    const i: number = KIND_VALUES.indexOf(this.kind);
    return i >= 0 ? i : 0;
  }

  // range string 态 → 分段器下标（同上）
  private rangeIndex(): number {
    const i: number = RANGE_VALUES.indexOf(this.range);
    return i >= 0 ? i : 1;
  }

  // 变更列显示值：无变更（前后皆空）=「—」（Web 同款占位）；
  // 文案单源在数据层 AtAudit.diffTextOf（Web 变更列逐字口径：全量 join ", " + 全角 ：）
  private diffLineOf(ev: AuditEvent): string {
    const s: string = diffTextOf(ev);
    return s.length > 0 ? s : '—';
  }

  // 团队候选（controller 按调用者作用域返回：L1=全部、L2=本团队；
  // 失败不阻塞——候选空即「全部」，事件流按现有 team 值继续）
  private async loadTeams(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      const names: string[] = await fetchAuditTeams(c);
      this.teamOptions = names;
      // 既有团队仍在候选中 → 保留；无 token（L2）→ 锁定首个可访问团队
      if (this.team.length > 0 && names.indexOf(this.team) >= 0) {
        return;
      }
      if (!this.hasToken()) {
        this.team = names.length > 0 ? names[0] : '';
      }
    } catch (e) {
      // 团队列表失败不阻塞
    }
  }

  // SWR：该过滤条件（kind/range/team）的缓存子键；登出经 accountClearAll 的 `:{acct}` 段按账号清
  private cacheSub(): string {
    return swrKey(['audit', this.kind, this.range, this.team]);
  }

  // 缓存 JSON → AuditEvent[]（复用 AtAudit.auditEventOf；解析失败 → [] 回落网络）
  private eventsFromJson(s: string): AuditEvent[] {
    try {
      const o: Object = JSON.parse(s) as Object;
      const out: AuditEvent[] = [];
      if (Array.isArray(o)) {
        for (const item of o as Object[]) {
          out.push(auditEventOf(item));
        }
      }
      return out;
    } catch (e) {
      return [];
    }
  }

  // 首屏先出本地缓存（命中且当前为空 → 立即渲染，不转圈）；后台 fetchPage 增量刷新覆盖
  private seedEvents(c: AtConnection): void {
    const sub: string = this.cacheSub();
    this.swr.load('audit', storageAcctOf(c), sub).then((e): void => {
      if (e !== null && e.s.length > 0 && this.events.length === 0) {
        const evs: AuditEvent[] = this.eventsFromJson(e.s);
        if (evs.length > 0) {
          this.events = evs;
          this.loading = false;
        }
      }
    }).catch((): void => {});
  }

  // 返回值喂 AtPoller 退避：守卫/终态跳过 true；传输失败 false（404/403 终态不计失败）
  private async fetchPage(isMore: boolean): Promise<boolean> {
    if (this.fetchInFlight) {
      return true;
    }
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.loading = false;
      this.loadingMore = false;
      return true;
    }
    if (!isMore) {
      this.seedEvents(c);   // SWR：首屏先出缓存
    }
    this.fetchInFlight = true;
    if (isMore) {
      this.loadingMore = true;
    } else {
      this.loading = true;
    }
    this.errText = '';
    const q: AuditQuery = new AuditQuery();
    q.team = this.team;
    q.kind = this.kind;
    q.from = rangeFromOf(this.range);
    q.cursor = isMore ? this.cursor : '';
    q.limit = 50;
    let ok: boolean = true;
    try {
      const page: AuditPageData = await fetchAuditEvents(c, q);
      this.cursor = page.cursor;
      this.hasMore = page.cursor.length > 0;
      const idOf: (ev: AuditEvent) => string = (ev: AuditEvent): string => auditRowKey(ev);
      if (isMore) {
        // 续页：增量合并（命中去重、更旧项追加），保既有时间倒序
        this.events = mergeById(this.events, page.events, idOf);
      } else {
        // 首页：服务端时间倒序权威，整页替换——已删项随替换不残留（减量同步）
        this.events = page.events;
      }
      this.notFound = false;
      this.denied = false;
      void this.swr.save('audit', storageAcctOf(c), this.cacheSub(), JSON.stringify(this.events));
    } catch (e) {
      const err: Error = e as Error;
      if (err instanceof AuditHttpError && err.code === 404) {
        this.notFound = true;
        this.events = [];
        this.cursor = '';
        this.hasMore = false;
      } else if (err instanceof AuditHttpError && err.code === 403) {
        this.denied = true;
        this.events = [];
        this.cursor = '';
        this.hasMore = false;
      } else {
        ok = false;
        this.errText = describeAtError(t($r('app.string.at_audit_refresh_fail')), err);
      }
    } finally {
      this.fetchInFlight = false;
      this.loading = false;
      this.loadingMore = false;
      // 在飞期间的过滤条件变化：收尾后按最新条件补取首页（Web effect 重跑的等价实现）
      if (this.pendingRefetch) {
        this.pendingRefetch = false;
        void this.fetchPage(false);
      }
    }
    return ok;
  }

  // 严重度三态 → 鸿蒙 token（Web SEV_META 的 info/warning/error）
  private sevColorOf(ev: AuditEvent): Resource {
    const s: string = severityOf(ev);
    if (s === 'error') {
      return $r('app.color.status_error');
    }
    if (s === 'warning') {
      return $r('app.color.status_warning');
    }
    return $r('app.color.status_success');
  }

  private sevBgOf(ev: AuditEvent): Resource {
    const s: string = severityOf(ev);
    if (s === 'error') {
      return $r('app.color.danger_bg');
    }
    if (s === 'warning') {
      return $r('app.color.warning_bg');
    }
    return $r('app.color.success_bg');
  }

  private sevLabelOf(ev: AuditEvent): string {
    const s: string = severityOf(ev);
    if (s === 'error') {
      return t($r('app.string.at_audit_sev_error'));
    }
    if (s === 'warning') {
      return t($r('app.string.at_audit_sev_warning'));
    }
    return t($r('app.string.at_audit_sev_info'));
  }

  // ───────────────────────── 布局 ─────────────────────────

  // 标题栏 bottomBuilder 工具条：两行过滤 chips（kind = 全类型 + 4 类目；range = 1d/7d/30d/all）。
  // Web 用三个 Select 横排；手机 360vp 放不下三组中文标签，改为常驻两行分段 chips
  // （设计 skill chipstab：chip 按内容定宽 + 横滚，不挤压截断）。
  @Builder
  filterStrip() {
    Column({ space: 6 }) {
      // 第一行：分类（Web KIND_OPTIONS）——行高定死，两行 chip 在 94vp 工具条内居中
      Row() {
        SegChips({
          labels: KIND_LABELS,
          selectedIndex: this.kindIndex(),
          isDark: this.isDark,
          minChipWidth: 76,
          onPick: (i: number): void => {
            this.pickKind(KIND_VALUES[i]);
          }
        })
      }
      .width('100%')
      .height(34)

      // 第二行：时间范围（Web RANGE_OPTIONS）
      Row() {
        SegChips({
          labels: RANGE_LABELS,
          selectedIndex: this.rangeIndex(),
          isDark: this.isDark,
          minChipWidth: 76,
          onPick: (i: number): void => {
            this.pickRange(RANGE_VALUES[i]);
          }
        })
      }
      .width('100%')
      .height(34)
    }
    .width('100%')
    .height(94)
    .padding({ left: 16, right: 16, top: 4, bottom: 4 })
    .justifyContent(FlexAlign.Center)
  }

  // 团队 chips（L2 锁定态禁用；value='' = 全部团队；label 为运行时团队名故为 string）
  @Builder
  teamChip(p: ChipParam) {
    Toggle({ type: ToggleType.Button, isOn: p.selected }) {
      Text(p.label)
        .fontSize(UiTokens.fsCaption)
        .fontColor(p.selected ? Color.White : $r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .borderRadius(UiTokens.chipRadius)
    .backgroundColor(p.selected ? accentColor(this.isDark) : $r('app.color.card_bg'))
    .selectedColor(Color.Transparent)
    .margin({ right: 6, bottom: 6 })
    .enabled(p.enabled)
    .onChange((on: boolean): void => {
      if (on) {
        this.pickTeam(p.value);
      }
    })
  }

  // 事件卡（Web 七列宽表的移动端等价：时间 / 操作者 / 类型 / 对象(+团队) / 动作 / 变更 / 详情）。
  // 七字段全部落地且空值同显「—」；「变更」不截断（Web 靠 hover tooltip 给全文，触屏没有 hover，
  // 改为换行全显）；严重度徽标随详情列（Web 详情单元格 = 徽标 + 文本）。
  @Builder
  eventCard(ev: AuditEvent) {
    Column() {
      Row() {
        Text(fmtTsOf(ev.ts))
          .fontSize(UiTokens.fsChip)
          .fontFamily(AUDIT_MONO)
          .fontColor($r('app.color.text_tertiary'))
          .width(96)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Column() {
          Row() {
            Text(ev.actor.length > 0 ? ev.actor : '—')
              .fontSize(UiTokens.fsSecondary)
              .fontWeight(600)
              .fontColor($r('app.color.text_primary_strong'))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            // 类型 = 插件默认 antd.Tag（中性：次级字 + 浅底 + 1px 边框，P 系 ModelsRows 同款口径）
            Text(ev.kind.length > 0 ? ev.kind : '—')
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .backgroundColor($r('app.color.card_bg'))
              .border({ width: 1, color: $r('app.color.line') })
              .borderRadius(UiTokens.chipRadius)
              .padding({ left: 7, right: 7, top: 2, bottom: 2 })
              .margin({ left: 6 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          Text(ev.target.length > 0 ? ev.target : '—')
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          if (ev.targetTeam.length > 0) {
            Text(tf($r('app.string.at_audit_team_of'), ev.targetTeam))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: 1 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      Text(ev.action.length > 0 ? ev.action : '—')
        .fontSize(UiTokens.fsChip)
        .fontFamily(AUDIT_MONO)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 4 })
        .wordBreak(WordBreak.BREAK_ALL)
        .width('100%')
      Text(this.diffLineOf(ev))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 2 })
        .wordBreak(WordBreak.BREAK_ALL)
        .width('100%')
      Row() {
        Text(this.sevLabelOf(ev))
          .fontSize(UiTokens.fsChip)
          .fontWeight(600)
          .fontColor(this.sevColorOf(ev))
          .backgroundColor(this.sevBgOf(ev))
          .borderRadius(10)
          .padding({ left: 8, right: 8, top: 1, bottom: 1 })
          .maxLines(1)
        Text(ev.detail.length > 0 ? ev.detail : '—')
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 8 })
          .wordBreak(WordBreak.BREAK_ALL)
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .margin({ top: 4 })
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding({ top: 8, right: 10, bottom: 8, left: 10 })
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(8)
    .margin({ bottom: 8 })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 6 })))
    .animation({ duration: 200, curve: Curve.EaseOut })
  }

  // 双门占位（404 版本门 / 403 权限门，Web Alert 同款信息结构）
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

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(t($r('app.string.at_audit_title')))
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
        if (this.conn === null || this.notFound || this.denied) {
          Column() {
            // 沉浸：首占位 = 栏体 106 + 工具条 94（让门卡不被标题栏带遮住）
            Column()
              .width('100%')
              .height(UiTokens.secondaryStripTopInsetTall)
            if (this.conn === null) {
              Text(t($r('app.string.at_settings_no_conn')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .textAlign(TextAlign.Center)
            } else if (this.notFound) {
              this.gateCard($r('app.string.at_audit_notfound_title'), $r('app.string.at_audit_notfound_desc'),
                $r('app.media.history'), false)
            } else {
              this.gateCard($r('app.string.at_audit_denied_title'), $r('app.string.at_audit_denied_desc'),
                $r('app.media.triangle_alert'), true)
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
          Refresh({ refreshing: $$this.auditRefreshing }) {
            List() {
              // 沉浸：首项占位 = 栏体 106 + 工具条 94；事件卡可滚到标题栏之下（平台 blur 罩住）
              ListItem() {
                Column()
                  .width('100%')
                  .height(UiTokens.secondaryStripTopInsetTall)
              }
              // 头行：L2 视图限定 tag + 刷新（页标题在标题栏；Web 同项在过滤行内）
              ListItem() {
                Row() {
                  if (!this.hasToken()) {
                    // L2 tag = 插件 antd.Tag color="blue"（tag_blue_* 三件套落地）
                    Text(t($r('app.string.at_audit_view_l2')))
                      .fontSize(UiTokens.fsChip)
                      .fontColor($r('app.color.tag_blue_text'))
                      .backgroundColor($r('app.color.tag_blue_bg'))
                      .border({ width: 1, color: $r('app.color.tag_blue_border') })
                      .borderRadius(UiTokens.chipRadius)
                      .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                  }
                  Blank()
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
                  .margin({ left: 8 })
                  .enabled(!this.loading && !this.loadingMore)
                  .accessibilityText(t($r('app.string.common_refresh')))
                  .onClick((): void => {
                    this.refetch();
                  })
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
              }
              // 团队 chips（服务端过滤；L2 锁定态禁用）——候选数量不定，单独一行可换行
              ListItem() {
                Flex({ wrap: FlexWrap.Wrap }) {
                  this.teamChip({ value: '', label: t($r('app.string.at_audit_team_all')),
                    selected: this.team === '', enabled: !this.teamLocked() })
                  ForEach(this.teamOptions, (n: string): void => {
                    this.teamChip({ value: n, label: n, selected: this.team === n, enabled: !this.teamLocked() })
                  }, (n: string): string => `t_${n}`)
                }
                .width('100%')
              }
              // 错误行（非门错误：保留旧列表，Web Alert 同位置）
              if (this.errText.length > 0) {
                ListItem() {
                  Text(this.errText)
                    .fontSize(UiTokens.fsCaption)
                    .fontColor($r('app.color.status_error'))
                    .backgroundColor($r('app.color.danger_bg'))
                    .borderRadius(8)
                    .padding(10)
                    .width('100%')
                    .margin({ bottom: 8 })
                }
              }
              if (this.loading && this.events.length === 0) {
                ListItem() {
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
                }
              } else if (this.events.length === 0) {
                ListItem() {
                  Column() {
                    Text(t($r('app.string.at_audit_empty')))
                      .fontSize(UiTokens.fsSecondary)
                      .fontColor($r('app.color.text_tertiary'))
                      .padding({ top: 24, bottom: 4 })
                    if (!this.hasToken()) {
                      Text(t($r('app.string.at_audit_empty_l2')))
                        .fontSize(UiTokens.fsCaption)
                        .fontColor($r('app.color.text_tertiary'))
                    }
                  }
                  .width('100%')
                }
              } else {
                ForEach(this.events, (ev: AuditEvent): void => {
                  ListItem() {
                    this.eventCard(ev)
                  }
                }, (ev: AuditEvent): string => auditRowKey(ev))
              }
              if (this.hasMore && this.events.length > 0) {
                ListItem() {
                  Row() {
                    // 加载更多为瞬时动作 → 真按钮；busy 沿用既有 .enabled 门
                    Button({ type: ButtonType.Normal, stateEffect: true }) {
                      Text(this.loadingMore ? t($r('app.string.common_loading')) : t($r('app.string.at_audit_load_more')))
                        .fontSize(UiTokens.fsCaption)
                        .fontColor(accentColor(this.isDark))
                    }
                    .borderRadius(UiTokens.chipRadius)
                    .backgroundColor($r('app.color.card_bg'))
                    .systemMaterial(new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.THIN, interactive: true }))
                    .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                    .enabled(!this.loadingMore)
                    .onClick((): void => {
                      void this.fetchPage(true);
                    })
                  }
                  .width('100%')
                  .justifyContent(FlexAlign.Center)
                  .padding({ top: 8, bottom: 8 })
                }
              }
            }
            .width(wideClampW(this.pageW))
            .height('100%')
            .scrollBar(BarState.Auto)
            .align(Alignment.Top)
            .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
            // 顶部不留白（secondaryStripTopInsetTall=200 占位是首项）；底部只留手势条 inset（二级页不用 bottomInset）
            // 水平边距同 gate 分支/其余二级页口径（此前整列贴边）
            .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 0, bottom: UiTokens.secondaryEndInset })
          }
          .width(wideClampW(this.pageW))
          .height('100%')
          .onRefreshing((): void => {
            void this.reload().then((): void => {
              this.auditRefreshing = false;
            }).catch((): void => {
              this.auditRefreshing = false;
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
        // 背景与模糊交给平台（沉浸 blur）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），返回箭头由 HDS 托管
        stackBuilder: (): void => {
          this.customTitleBar()
        },
        // 工具条：kind 分段器 + 搜索胶囊；divider 必须 OFF（默认 AUTO 会在 bottomBuilder 槽缘画淡线）
        bottomBuilder: {
          builder: (): void => {
            this.filterStrip()
          },
          height: 94
        },
        divider: { showType: DividerShowType.OFF }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
