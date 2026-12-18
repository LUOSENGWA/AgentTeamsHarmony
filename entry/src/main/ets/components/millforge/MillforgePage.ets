/*
 * 千锻（Millforge）—— 团队维度二级页：模块更新 + 注入 双 tab。
 * 模块更新 tab 对齐工作台 ModuleUpdatesBody 团队面：发布索引（频道三选、atc 缓存，
 * 失败降级不阻塞已装列表）+ 已装行主轴（状态标签 + 单版本下拉 + 单按钮；
 * 仅 admin/manager 可安装，403 置灰；下发后 3s 轮询落地、5min 超时提示后台继续）。
 * 入参 { stack, team: <团队 id> }（与团队详情同源）。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { popSelfOnBack, slideCoverTransition } from '../../services/NavPush';
import { CONN_STORE_EVENT } from '../../services/AppEvents';
import { t, tf } from '../../services/I18n';
import { AtConnection, loadConnectionSafe } from '../../services/ConnectionStore';
import { describeAtError } from '../../services/ConnectionService';
import { showToast } from '../PromptUtil';
import {
  MfxIndex, MfxIndexModule, MfxIndexVersion, MfxInstallResult, MfxTeamModulesResult,
  MfxTeamModuleRow, MfxTeamMemberRow, MfxTeamError, MfxVersionOption,
  MFX_DEFAULT_CHANNEL, MFX_CHANNELS,
  fetchMfxIndex, fetchMfxTeamModules, mfxInstallTeamModule,
  mfxEntryFor, mfxRowCurrentVersion, mfxUpdateState, mfxVersionOptions, mfxPickDefaultVersion,
  mfxDirectionFor, mfxVersionOf, mfxLanded, mfxOptionLabel, mfxRowSubText,
  mfxStateTagText, mfxActionLabel
} from '../../services/AtMillforge';
import { MillforgeInjectTab } from './MillforgeInjectTab';
import { hostContext } from '../../services/HostContext';

// 安装落地轮询：3s 一轮，5min 超时（超时后指令仍在控制器侧继续，提示用户稍后查看）
const MFX_POLL_MS: number = 3000;
const MFX_POLL_TIMEOUT_MS: number = 5 * 60 * 1000;

@Builder
export function MillforgePageBuilder(_name: string, param: Object) {
  MillforgePage({ params: param })
}

@Component
export struct MillforgePage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State teamId: string = '';
  conn: AtConnection | null = null;

  // 双 tab：0 = 模块更新 / 1 = 注入
  @State tab: number = 0;

  // 发布索引
  @State channel: string = MFX_DEFAULT_CHANNEL;
  @State index: MfxIndex | null = null;
  @State indexLoading: boolean = false;
  @State indexError: string = '';

  // 已装列表
  @State modules: MfxTeamModulesResult | null = null;
  @State modulesLoading: boolean = false;
  @State modulesError: string = '';

  // 安装交互（单活跃安装；@State 只观测字段级重赋 → Map 换新实例触发刷新）
  @State picked: Map<string, string> = new Map<string, string>();
  @State installing: string = '';
  @State noInstallPerm: boolean = false;
  private pollTimer: number = 0;
  private pollTarget: string = '';
  private pollVersion: string = '';
  private pollDeadline: number = 0;

  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
  };
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const rec: Record<string, Object> = this.params as Record<string, Object>;
    const st: Object | undefined = rec['stack'];
    this.stack = (st === undefined || st === null) ? null : st as NavPathStack;
    const tm: Object | undefined = rec['team'];
    this.teamId = (tm === undefined || tm === null) ? '' : String(tm);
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

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    if (this.conn === null) {
      return;
    }
    void this.loadModules();
    void this.loadIndex(false);
  }

  // 已装列表（读面失败 = 错误卡 + 重试；已有旧数据时只降级为提示条）
  private async loadModules(): Promise<void> {
    if (this.conn === null) {
      return;
    }
    if (this.modules === null) {
      this.modulesLoading = true;
    }
    try {
      const r: MfxTeamModulesResult = await fetchMfxTeamModules(this.conn, this.teamId);
      this.modules = r;
      this.modulesError = '';
    } catch (e) {
      this.modulesError = describeAtError('', e instanceof Error ? e : new Error(String(e)));
    }
    this.modulesLoading = false;
  }

  // 发布索引（失败只降级：空态 + 重试，不影响已装列表）
  private async loadIndex(force: boolean): Promise<void> {
    if (this.conn === null) {
      return;
    }
    this.indexLoading = true;
    try {
      const idx: MfxIndex = await fetchMfxIndex(this.conn, this.channel, force);
      this.index = idx;
      this.indexError = '';
    } catch (e) {
      this.index = null;
      this.indexError = e instanceof Error ? e.message : String(e);
    }
    this.indexLoading = false;
  }

  private onChannelTap(ch: string): void {
    if (ch === this.channel) {
      return;
    }
    this.channel = ch;
    void this.loadIndex(true);
  }

  // ── 行 → 状态/选项 纯查询（渲染与交互共用同一套判定）─────────────

  private rowOf(module: string): MfxTeamModuleRow | null {
    const rows: MfxTeamModuleRow[] = this.modules !== null ? this.modules.rows : [];
    const found: MfxTeamModuleRow | undefined =
      rows.find((r: MfxTeamModuleRow): boolean => r.module === module);
    return found === undefined ? null : found;
  }

  private stateOf(row: MfxTeamModuleRow): string {
    const entry: MfxIndexModule | null = mfxEntryFor(row, this.index);
    return mfxUpdateState(entry, mfxRowCurrentVersion(row), row.members.length > 0, row.consistent);
  }

  private optionsFor(row: MfxTeamModuleRow): MfxVersionOption[] {
    const entry: MfxIndexModule | null = mfxEntryFor(row, this.index);
    if (entry === null) {
      return [];
    }
    // 已装且有更新时下拉只列比当前新的版本（newer 模式，对齐工作台）
    const mode: string = this.stateOf(row) === 'update-available' ? 'newer' : 'all';
    return mfxVersionOptions(entry, mfxRowCurrentVersion(row), mode);
  }

  // 仅未装/可更新/不一致三态给选择器，且须有至少一个可选项
  private canPick(row: MfxTeamModuleRow): boolean {
    const state: string = this.stateOf(row);
    if (state !== 'not-installed' && state !== 'update-available' && state !== 'inconsistent') {
      return false;
    }
    for (const o of this.optionsFor(row)) {
      if (!o.disabled) {
        return true;
      }
    }
    return false;
  }

  private selectedVersion(row: MfxTeamModuleRow): string {
    const opts: MfxVersionOption[] = this.optionsFor(row);
    const def: string = mfxPickDefaultVersion(opts);
    const p: string | undefined = this.picked.get(row.module);
    if (p !== undefined && p.length > 0) {
      for (const o of opts) {
        if (o.value === p && !o.disabled) {
          return p;
        }
      }
    }
    return def;
  }

  private selectedIndex(row: MfxTeamModuleRow): number {
    const opts: MfxVersionOption[] = this.optionsFor(row);
    const sel: string = this.selectedVersion(row);
    for (let i = 0; i < opts.length; i++) {
      if (opts[i].value === sel) {
        return i;
      }
    }
    for (let i = 0; i < opts.length; i++) {
      if (!opts[i].disabled) {
        return i;
      }
    }
    return Math.max(0, opts.length - 1);
  }

  private selectedLabel(row: MfxTeamModuleRow): string {
    const opts: MfxVersionOption[] = this.optionsFor(row);
    const sel: string = this.selectedVersion(row);
    for (const o of opts) {
      if (o.value === sel) {
        return mfxOptionLabel(o);
      }
    }
    return opts.length > 0 ? mfxOptionLabel(opts[0]) : '';
  }

  private setPicked(module: string, version: string): void {
    const m: Map<string, string> = new Map<string, string>(this.picked);
    m.set(module, version);
    this.picked = m;
  }

  private actionLabel(row: MfxTeamModuleRow): string {
    return mfxActionLabel(this.stateOf(row),
      mfxDirectionFor(this.selectedVersion(row), mfxRowCurrentVersion(row)),
      this.installing === row.module);
  }

  private installEnabled(row: MfxTeamModuleRow): boolean {
    if (this.noInstallPerm || this.installing.length > 0 || !this.canPick(row)) {
      return false;
    }
    const sel: string = this.selectedVersion(row);
    for (const o of this.optionsFor(row)) {
      if (o.value === sel) {
        return !o.disabled;
      }
    }
    return false;
  }

  // 状态标签配色：可更新/不一致 = 警示、已是最新 = 成功、其余中性
  private stateTagColor(row: MfxTeamModuleRow, bg: boolean): Resource {
    const s: string = this.stateOf(row);
    if (s === 'update-available' || s === 'inconsistent') {
      return bg ? $r('app.color.warning_bg') : $r('app.color.status_warning');
    }
    if (s === 'up-to-date') {
      return bg ? $r('app.color.success_bg') : $r('app.color.status_success');
    }
    return bg ? $r('app.color.card_bg') : $r('app.color.text_secondary');
  }

  private unsupportedText(): string {
    if (this.modules !== null && this.modules.reason === 'kube_mode') {
      return t($r('app.string.at_millforge_unsupported_kube'));
    }
    return t($r('app.string.at_millforge_unsupported_old'));
  }

  private doInstall(row: MfxTeamModuleRow): void {
    if (this.conn === null || this.noInstallPerm || this.installing.length > 0) {
      return;
    }
    const entry: MfxIndexModule | null = mfxEntryFor(row, this.index);
    if (entry === null) {
      return;
    }
    const v: string = this.selectedVersion(row);
    const ver: MfxIndexVersion | null = mfxVersionOf(entry, v);
    if (ver === null || ver.artifact.length === 0 || ver.sha256.length === 0) {
      return;
    }
    this.installing = row.module;
    void mfxInstallTeamModule(this.conn, this.teamId, row.module, this.channel, v, ver.artifact, ver.sha256)
      .then((r: MfxInstallResult): void => {
        if (r.forbidden) {
          // 403 = 仅 admin/manager 可安装：置灰全部安装入口 + 文案
          this.installing = '';
          this.noInstallPerm = true;
          this.toast(t($r('app.string.at_millforge_no_perm')));
          return;
        }
        if (r.failedWorker.length > 0) {
          // 逐成员分发、首个失败即停：如实回报失败成员，不启动落地轮询
          this.installing = '';
          this.toast(tf($r('app.string.at_millforge_install_partial'), r.failedWorker, r.failedError));
          void this.loadModules();
          return;
        }
        if (!r.ok) {
          this.installing = '';
          this.toast(tf($r('app.string.at_millforge_install_fail'), r.error));
          void this.loadModules();
          return;
        }
        this.startLandedPolling(row.module, r.targetVersion.length > 0 ? r.targetVersion : v);
      });
  }

  private startLandedPolling(module: string, version: string): void {
    this.stopPolling();
    this.pollTarget = module;
    this.pollVersion = version;
    this.pollDeadline = Date.now() + MFX_POLL_TIMEOUT_MS;
    this.pollOnce();
  }

  private pollOnce(): void {
    if (this.conn === null || this.pollTarget.length === 0) {
      this.stopPolling();
      return;
    }
    void fetchMfxTeamModules(this.conn, this.teamId).then((r: MfxTeamModulesResult): void => {
      this.modules = r;
      this.modulesError = '';
      const row: MfxTeamModuleRow | null = this.rowOf(this.pollTarget);
      if (mfxLanded(row, this.pollVersion)) {
        this.stopPolling();
        this.installing = '';
        this.toast(tf($r('app.string.at_millforge_install_done'), this.pollVersion));
        return;
      }
      if (Date.now() >= this.pollDeadline) {
        this.onPollTimeout();
        return;
      }
      this.pollTimer = setTimeout((): void => {
        this.pollOnce();
      }, MFX_POLL_MS);
    }).catch((): void => {
      // 轮询单次拉取失败（网络抖动）不中断：等到超时再提示
      if (Date.now() >= this.pollDeadline) {
        this.onPollTimeout();
        return;
      }
      this.pollTimer = setTimeout((): void => {
        this.pollOnce();
      }, MFX_POLL_MS);
    });
  }

  private onPollTimeout(): void {
    this.stopPolling();
    this.installing = '';
    // 指令仍在控制器侧逐成员下发，超时只提示不改口
    this.toast(t($r('app.string.at_millforge_install_timeout')));
  }

  private stopPolling(): void {
    if (this.pollTimer > 0) {
      clearTimeout(this.pollTimer);
      this.pollTimer = 0;
    }
    this.pollTarget = '';
    this.pollVersion = '';
  }

  @Builder
  customTitleBar() {
    // 标题字色不显式指定：ADAPTIVE 材质栏底随深浅色自适应（二级页同款口径，见 TeamDetailPage）
    Row() {
      Text(t($r('app.string.at_millforge_entry')))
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

  @Builder
  tabChip(idx: number, label: string) {
    Text(label)
      .fontSize(UiTokens.fsChip)
      .fontColor(this.tab === idx ? Color.White : $r('app.color.text_secondary'))
      .layoutWeight(1)
      .textAlign(TextAlign.Center)
      .height(40)
      .borderRadius(20)
      .backgroundColor(this.tab === idx ? accentColor(this.isDark) : $r('app.color.card_bg'))
      .margin({ right: idx === 0 ? 8 : 0 })
      .onClick((): void => {
        this.tab = idx;
      })
  }

  @Builder
  tabRow() {
    Row() {
      this.tabChip(0, t($r('app.string.at_millforge_tab_modules')))
      this.tabChip(1, t($r('app.string.at_millforge_tab_inject')))
    }
    .width('100%')
    .margin({ top: UiTokens.cardVGap, bottom: UiTokens.cardVGap })
  }

  @Builder
  channelChip(ch: string) {
    Text(ch)
      .fontSize(UiTokens.fsChip)
      .fontColor(this.channel === ch ? Color.White : $r('app.color.text_secondary'))
      .margin({ left: 8 })
      .padding({ left: 12, right: 12 })
      .height(28)
      .borderRadius(14)
      .backgroundColor(this.channel === ch ? accentColor(this.isDark) : $r('app.color.card_bg'))
      .onClick((): void => {
        this.onChannelTap(ch);
      })
  }

  @Builder
  indexCard() {
    Column() {
      Row() {
        Text(t($r('app.string.at_millforge_index')))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
        ForEach(MFX_CHANNELS, (ch: string): void => {
          this.channelChip(ch)
        }, (ch: string): string => ch)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Row() {
        if (this.indexLoading) {
          Text(t($r('app.string.at_millforge_index_loading')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
        } else if (this.indexError.length > 0) {
          Text(this.indexError)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(t($r('app.string.common_retry')))
            .fontSize(UiTokens.fsChip)
            .fontColor(Color.White)
            .margin({ left: 8 })
            .padding({ left: 12, right: 12 })
            .height(28)
            .borderRadius(14)
            .backgroundColor(accentColor(this.isDark))
            .onClick((): void => {
              void this.loadIndex(true);
            })
        } else if (this.index !== null) {
          Text(tf($r('app.string.at_millforge_index_fetched'), this.index.fetchedAt))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 10 })
    }
    .width('100%')
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
  }

  @Builder
  pickerRow(row: MfxTeamModuleRow) {
    Row() {
      Select(this.optionsFor(row).map((o: MfxVersionOption): SelectOption => {
        const so: SelectOption = { value: mfxOptionLabel(o) };
        return so;
      }))
        .value(this.selectedLabel(row))
        .selected(this.selectedIndex(row))
        .onSelect((index: number, _v: string): void => {
          const opts: MfxVersionOption[] = this.optionsFor(row);
          if (index >= 0 && index < opts.length) {
            this.setPicked(row.module, opts[index].value);
          }
        })
        .layoutWeight(1)
        .height(40)
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(10)
      Button(this.actionLabel(row))
        .fontSize(UiTokens.fsChip)
        .height(40)
        .padding({ left: 14, right: 14 })
        .borderRadius(20)
        .fontColor(Color.White)
        .backgroundColor(accentColor(this.isDark))
        .margin({ left: 8 })
        .stateEffect(false)
        .enabled(this.installEnabled(row))
        .onClick((): void => {
          this.doInstall(row);
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ top: 10 })
  }

  @Builder
  memberList(row: MfxTeamModuleRow) {
    Column() {
      Text(t($r('app.string.at_millforge_members')))
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 10, bottom: 4 })
      ForEach(row.members, (m: MfxTeamMemberRow): void => {
        Row() {
          Text(m.worker)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_primary_strong'))
          Text(m.version.length > 0 ? m.version : t($r('app.string.at_millforge_tag_not_installed')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
            .textAlign(TextAlign.End)
        }
        .width('100%')
      }, (m: MfxTeamMemberRow): string => m.worker)
    }
    .width('100%')
  }

  @Builder
  moduleCard(row: MfxTeamModuleRow) {
    Column() {
      Row() {
        Column() {
          Text(row.name.length > 0 ? row.name : row.module)
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
          Text(mfxRowSubText(row))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Row() {
          Text(mfxStateTagText(this.stateOf(row)))
            .fontSize(UiTokens.fsChip)
            .fontColor(this.stateTagColor(row, false))
        }
        .padding({ left: 8, right: 8 })
        .height(22)
        .borderRadius(11)
        .backgroundColor(this.stateTagColor(row, true))
        .justifyContent(FlexAlign.Center)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.canPick(row)) {
        this.pickerRow(row)
      }
      if (this.stateOf(row) === 'no-versions') {
        Text(t($r('app.string.at_millforge_note_no_versions')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 8 })
      }
      if (row.members.length > 0) {
        this.memberList(row)
      }
    }
    .width('100%')
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    // 索引外模块 = 虚线卡（本源无此模块，不可更新）
    .border(this.stateOf(row) === 'out-of-index'
      ? { width: 1, style: BorderStyle.Dashed, color: $r('app.color.line') }
      : { width: 0 })
    .margin({ top: UiTokens.cardVGap })
  }

  @Builder
  teamErrorsCard() {
    Column() {
      Text(t($r('app.string.at_millforge_members_error')))
        .fontSize(UiTokens.fsChip)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.status_error'))
        .width('100%')
      ForEach(this.modules !== null ? this.modules.errors : [], (e: MfxTeamError): void => {
        Text(`${e.worker}: ${e.error}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: 4 })
          .wordBreak(WordBreak.BREAK_ALL)
      }, (e: MfxTeamError): string => e.worker)
    }
    .width('100%')
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.danger_bg'))
    .margin({ top: UiTokens.cardVGap })
  }

  @Builder
  modulesSection() {
    Text(t($r('app.string.at_millforge_modules')))
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .margin({ top: 16, bottom: 8 })
    if (this.modulesLoading && this.modules === null) {
      Text(t($r('app.string.at_millforge_modules_loading')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({ top: 16 })
    } else if (this.modulesError.length > 0 && this.modules === null) {
      Text(this.modulesError)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.status_error'))
        .width('100%')
        .padding({ top: 8 })
        .wordBreak(WordBreak.BREAK_ALL)
      Row() {
        Text(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsChip)
          .fontColor(Color.White)
      }
      .height(44)
      .padding({ left: 14, right: 14 })
      .borderRadius(22)
      .backgroundColor(accentColor(this.isDark))
      .margin({ top: 10 })
      .justifyContent(FlexAlign.Center)
      .onClick((): void => {
        void this.loadModules();
      })
    } else if (this.modules !== null && !this.modules.supported) {
      Text(this.unsupportedText())
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({ top: 8 })
    } else if (this.modules !== null && this.modules.rows.length === 0) {
      Text(t($r('app.string.at_millforge_no_modules')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .textAlign(TextAlign.Center)
        .padding({ top: 24 })
    } else {
      if (this.modulesError.length > 0) {
        Text(this.modulesError)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
          .margin({ bottom: 4 })
      }
      ForEach(this.modules !== null ? this.modules.rows : [], (row: MfxTeamModuleRow): void => {
        this.moduleCard(row)
      }, (row: MfxTeamModuleRow): string => row.module)
      if (this.modules !== null && this.modules.errors.length > 0) {
        this.teamErrorsCard()
      }
    }
  }

  // 注入 tab（自包含组件：SOUL 注入 + 技能包上传 + 模板编译说明卡）
  @Builder
  injectTab() {
    MillforgeInjectTab({ team: this.teamId })
  }

  build() {
    HdsNavDestination() {
      Row() {
        Scroll() {
          Column() {
            // 沉浸：内容从 y=0 起、滚到标题栏之下（平台 blur 罩住）；首占位 = 栏体 106
            Column()
              .width('100%')
              .height(UiTokens.secondaryTopInset)
            this.tabRow()
            if (this.tab === 0) {
              this.indexCard()
              this.modulesSection()
            } else {
              this.injectTab()
            }
          }
          .width('100%')
          .constraintSize({ minHeight: '100%' })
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
      .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
      .backgroundColor($r('app.color.page_bg'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    }
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .customTransition((op: NavigationOperation, isEnter: boolean)
      : Array<NavDestinationTransition> | undefined => slideCoverTransition(op, isEnter,
        (v: string): void => { this.pageX = v; }))
    .translate({ x: this.pageX })
    .onBackPressed((): boolean => popSelfOnBack(this.stack))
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
        stackBuilder: (): void => {
          this.customTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
