/*
 * 设置页（二级，路由 'settings'）——瘦身为：外观 / 账号与服务器
 * （行→推入 'accounts' 页）/ 当前连接（断开）/ 存储管理。
 * 配置备份域（完整备份门密码 + 导出/导入 + 落盘状态 + 损坏态横幅）已迁
 * pages/AccountAddPage.ets「添加账号与服务器」页（导入导出属于该页）；
 * 本页读失败专卡 = 重试 + 指针行（跳「添加账号与服务器」页导入恢复），不再持有导入动作。
 *
 * 历史：地址配置 + 自检并入 pages/AccountCenterPage.ets「账号与服务器」页；
 * Matrix 登录 / Controller 管理员 token（独立保存口）/ Higress 管理员验证 / 连通性测试 /
 * 保存按钮按语义整体恢复进「账号与服务器」页——
 * 本页不再持有任何表单输入与保存/测试/验证动作，不再调用 PUT /config。
 *
 * 拆分结构（行为保持；页面壳 = 本文件）：
 *   - services/settings/*  纯逻辑：settingsForm（槽位/回填/保存体/派生/校验输入/凭据开关）、
 *     settingsText（错误/验证/登录/测试文案与颜色）、settingsAccount（账号与服务器摘要）、
 *     settingsBackup（门密码/导入分档/导出沙箱文件）、settingsStorage（存储统计文案）；
 *   - components/settings/* 分区与弹窗：状态视图、外观、账号/连接、认证（登录/token/Higress）、
 *     备份导出、存储管理、测试结果、ImportDialog、GatePwDialog（备份域组件宿主现为
 *     pages/AccountAddPage.ets）；
 *   - 本壳持有 @State 与断开编排；分区组件以 @Prop 取值、回调上抛，
 *     不跨文件传 @Builder 参数袋（避免按值传参不刷新）。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { promptAction } from '@kit.ArkUI';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW, BP_LG } from '../theme/Breakpoints';
import { popSelfOnBack, pushRoute, slideCoverTransition } from '../services/NavPush';
import { CONN_STORE_EVENT, StackOnlyParam } from '../services/AppEvents';
import { t, tf } from '../services/I18n';
import { describeAtError } from '../services/ConnectionService';
import {
  AtConnection,
  clearConnection,
  connLabel,
  loadConnection
} from '../services/ConnectionStore';
import { AtWorkbenchConfig, fetchWorkbenchConfig } from '../services/AtConfig';
import { showToast } from '../components/PromptUtil';
import { hostContext } from '../services/HostContext';
import { accountSummaryOf } from '../services/settings/settingsAccount';
import { connSubtitleText } from '../services/settings/settingsText';
import {
  SettingsLoadFailCard,
  SettingsLoadingCard
} from '../components/settings/SettingsStateViews';
import { SettingsAppearanceSection } from '../components/settings/SettingsAppearanceSection';
import {
  SettingsLegalSection,
  SettingsAccountSection,
  SettingsConnSection,
} from '../components/settings/SettingsMiscSections';
import { SettingsStorageSection } from '../components/settings/SettingsStorageSection';
import { LongActionButton } from '../components/settings/LongActionButton';

@Builder
export function SettingsPageBuilder(_name: string, param: Object) {
  SettingsPage({ params: param })
}

@Component
export struct SettingsPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色写入在 EntryAbility.onConfigurationUpdate（struct 层同名方法不在 ArkUI
  // 生命周期内，死代码）；@Watch 初始订阅不触发，冷启动首帧靠 aboutToAppear 的赋值。
  @StorageLink('atColorMode') @Watch('onColorModeChanged')
  private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 外观模式（跟随系统/浅色/深色）：随主题快照同步刷新
  @State appearanceMode: string = 'system';
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;

  @State conn: AtConnection | null = null;
  // 三态之一：磁盘有值但读失败（≠ 从未保存）——专卡展示 + 重试，不得谎报「未配置」
  @State connReadErr: string = '';
  @State cfg: AtWorkbenchConfig | null = null;
  @State loading: boolean = false;
  // 首帧 + 首轮读取完成前不渲染整页分区（本页无表单可误存；首帧呈现半成品态无意义）
  @State initialLoad: boolean = true;
  // 本页是否成功取到过配置：决定「cfg 暂时为 null」是首载（显示加载占位）
  // 还是后台刷新窗口（保留表单，不闪空）
  private cfgLoaded: boolean = false;
  @State cfgErr: string = '';
  // 地址表单 / 登录 / token / admin 表单字段 + 保存/测试/验证动作态已整体迁
  // pages/AccountCenterPage.ets「账号与服务器」页；本页不持任何表单输入。
  // 断开执行中（清缓存 + 三份存储全清，可能耗时）
  @State disconnecting: boolean = false;
  // 导入/门密码窗口级对话框与壳宿主态（gatePwSet/gatePwLegacy/gatePwGate/
  // importGate/importDialogId/gatePwDialogId/importing + 8 编排方法 + 2 个 @Builder）整体迁
  // pages/AccountCenterPage.ets（备份域属于「账号与服务器」域）。

  private storeListener: Callback<emitter.EventData> = (): void => {
    this.reloadConn(true);
  };
  private themeListener: ThemeListener | null = null;

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
  };

  aboutToAppear(): void {
    const rec: Record<string, Object> = this.params as Record<string, Object>;
    const st: Object | undefined = rec['stack'];
    this.stack = (st === undefined || st === null) ? null : st as NavPathStack;
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx).then((): void => {
      const snap: ThemeSnapshot = ThemeManager.get().snapshot();
      this.theme = snap;
      this.appearanceMode = snap.colorMode;
    });
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.theme = snap;
      this.appearanceMode = snap.colorMode;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    this.reloadConn(false);
  }

  aboutToDisappear(): void {
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // atColorMode 写入（EntryAbility.onConfigurationUpdate）→ 同步本页 isDark
  private onColorModeChanged(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  private async reloadConn(reset: boolean): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    // 三态读取：读失败 ≠ 从未保存。失败给专属错误卡（带重试），不谎报「未配置」；
    // 从未保存（fresh）= 本页无空表单可误存（无表单），只呈现「未配置」态。
    try {
      this.conn = await loadConnection(ctx);
      this.connReadErr = '';
    } catch (e) {
      this.conn = null;
      this.connReadErr = (e as Error).message ? (e as Error).message : String(e);
      this.cfg = null;
      return;
    } finally {
      this.initialLoad = false;
    }
    if (this.conn === null) {
      this.cfg = null;
      this.cfgErr = '';
      this.cfgLoaded = false;
      return;
    }
    // 身份探测/测试态已迁「账号与服务器」页；健康横幅/备份分区同迁——
    // 本页只重取 cfg（账号摘要）
    if (reset || this.cfg === null) {
      this.cfg = null;
      await this.refreshConfig();
    }
  }

  // 取配置（本页不持任何表单输入 → rev 回填保护机制失去意义，纯重取；
  // 「账号与服务器」页仍用 rev 判据 + shouldApplyExternalConfig 保护未保存输入）。
  // 返回 false = 本次读取失败（调用方据此展示读失败卡）。
  private async refreshConfig(): Promise<boolean> {
    if (this.conn === null) {
      return false;
    }
    this.loading = true;
    try {
      const c: AtWorkbenchConfig = await fetchWorkbenchConfig(this.conn);
      this.cfg = c;
      this.cfgErr = '';
      this.cfgLoaded = true;
      return true;
    } catch (e) {
      // cfgErr 无条件记录（cfg 已加载时全量读取失败也要显形）
      this.cfgErr = describeAtError(connLabel(this.conn), e as Error);
      return false;
    } finally {
      this.loading = false;
    }
  }

  // 「当前连接」副标题（文案在 services/settings/settingsText.connSubtitleText）。
  private connSubtitle(): string {
    return connSubtitleText(this.conn);
  }

  // ===== 账号与服务器（行点击推入 'accounts' 页，不再窗口级弹窗）=====

  // 当前账号本地名 / 部署 host / 分区摘要：纯派生在 services/settings/settingsAccount。
  private accountSummary(): string {
    return accountSummaryOf(this.conn, this.cfg);
  }

  // 「账号与服务器」窗口级对话框（openCustomDialog/closeCustomDialog + accountSheetBuilder）
  // 移除——AccountCenter 已去壳为 pages/AccountCenterPage.ets 的页内区；本分区行直接推 'accounts'。
  private openAccountsPage(): void {
    if (this.stack === null) {
      return;
    }
    const p: StackOnlyParam = { stack: this.stack };
    pushRoute(this.stack, 'accounts', p);
  }

  // 导入/恢复在「添加账号与服务器」页（导入导出属于该页：
  // 导入导出属于该页）→ 本页读失败专卡的指针行推 'accountadd'
  private openAddAccountPage(): void {
    if (this.stack === null) {
      return;
    }
    const p: StackOnlyParam = { stack: this.stack };
    pushRoute(this.stack, 'accountadd', p);
  }

  // 开源许可页（内容 = 第三方组件清单 + 许可全文；rawfile/legal/licenses.{zh,en}.txt）
  private openLicensesPage(): void {
    if (this.stack === null) {
      return;
    }
    const p: StackOnlyParam = { stack: this.stack };
    pushRoute(this.stack, 'licenses', p);
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private confirmDialog(message: string): Promise<boolean> {
    return new Promise<boolean>((resolve): void => {
      this.getUIContext().getPromptAction().showDialog({
        message: message,
        buttons: [
          { text: t($r('app.string.common_cancel')), color: $r('app.color.text_secondary') },
          { text: t($r('app.string.at_common_confirm')), color: this.isDark ? this.theme.accentDark : this.theme.accent }
        ]
      }).then((ret: promptAction.ShowDialogSuccessResponse): void => {
        resolve(ret.index === 1);
      }).catch((): void => {
        resolve(false);
      });
    });
  }

  // ── 完整备份门密码 / 导入对话框编排 + 壳宿主态迁 pages/AccountCenterPage.ets
  //    （导入导出属于账号与服务器；此处不再有任何 gatePw/import 符号）──

  private async doDisconnect(): Promise<void> {
    // this.importing 重入闸随导入动作迁「账号与服务器」页而移除——导入只在该页发生，
    // 两页不会同帧显示，重入闸失去对象（断开与导入不再可能并发）。
    if (this.conn === null || this.disconnecting) {
      return;
    }
    const ok: boolean = await this.confirmDialog(t($r('app.string.at_settings_disconnect_confirm')));
    if (!ok) {
      return;
    }
    this.disconnecting = true;
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    try {
      await clearConnection(ctx);
      this.resetConfigState();
      this.toast(t($r('app.string.at_settings_disconnect_ok')));
    } catch (e) {
      // clearConnection 可能已删了主键但没走完（广播未发）——按磁盘真实态重新对账，
      // 不留下「界面还显示已连接、磁盘已空」的分裂态
      this.toast(tf($r('app.string.at_settings_disconnect_fail'),
        e instanceof Error ? e.message : String(e)));
      await this.reloadConn(true);
    } finally {
      this.disconnecting = false;
    }
  }

  // 断开后的整页状态复位（本页不持表单字段/动作结果 → 只清 conn/cfg 三态）：
  // 只清 conn/cfg 会让旧值留在界面（账号摘要的磁盘态镜像）。
  private resetConfigState(): void {
    this.conn = null;
    this.cfg = null;
    this.cfgLoaded = false;
    this.cfgErr = '';
    this.connReadErr = '';
    // 导出状态在 SettingsExportSection 内（宿主为「账号与服务器」页
    // pages/AccountCenterPage.ets）：每次 doExport
    // 打开前重置（旧 doExport 同口径），断开时无需跨组件清；存储管理状态在
    // SettingsStorageSection 内（打开时 loadStats 重取）。
  }

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(t($r('app.string.at_settings_title')))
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
          if (this.connReadErr.length > 0) {
            // 读失败专卡（三态之一）：磁盘有配置但读不到 ——导入/门密码恢复路径已迁
            // 「添加账号与服务器」页（导入导出属于该页）——本页保留
            // 重试按钮 + 指针行（推 'accountadd'），不再持有导入动作。
            Column({ space: 12 }) {
              Text(t($r('app.string.at_settings_read_fail')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.status_error'))
              Text(this.connReadErr)
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
                .textAlign(TextAlign.Center)
              // 长条按钮统一组件（与账号页简卡重试钮同规格：与卡片同宽 / 42·10 / 按压点光源+弹性反馈）
              LongActionButton({
                label: t($r('app.string.common_retry')),
                isDark: this.isDark,
                inset: false,
                marginTop: 0,
                marginBottom: 0,
                onTap: (): void => {
                  this.reloadConn(true);
                }
              })
              // 指针行：导入恢复在「添加账号与服务器」页（键值已改指向新页）
              Text(t($r('app.string.at_settings_read_fail_go_accounts')))
                .fontSize(UiTokens.fsBody)
                .fontColor(accentColor(this.isDark))
                .textAlign(TextAlign.Center)
                .onClick((): void => {
                  this.openAddAccountPage();
                })
            }
            .width('100%')
            // 错误态文案与长条按钮统一左右内缩 pageHMargin（按钮 inset=false，容器给统一内边距）
            .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 80 })
            .justifyContent(FlexAlign.Center)
          } else if (this.initialLoad ||
            (this.conn !== null && this.cfg === null && this.loading && !this.cfgLoaded)) {
            // 首帧 / 首轮配置读取中：cfg 读取完成前不渲染账号摘要/健康横幅/备份分区
            // （本页无表单；已成功读过一次后的后台刷新不显示占位——避免闪空）。
            SettingsLoadingCard()
          } else if (this.conn !== null && this.cfg === null && !this.loading && this.cfgErr.length > 0) {
            SettingsLoadFailCard({
              isDark: this.isDark,
              onRetry: (): void => {
                this.cfgErr = '';
                this.refreshConfig();
              }
            })
          } else {
            Scroll() {
              Column() {
                // 沉浸：内容从 y=0 起、滚到标题栏之下（平台 blur 罩住）；首占位 = 栏体 106
                Column()
                  .width('100%')
                  .height(UiTokens.secondaryTopInset)
                // 配置文件损坏态横幅（defaults-fallback / restored-from-backup）迁
                // 「账号与服务器」页顶部（备份相关的健康态属于该页域）
                // 外观（主题色色板 + 外观模式：跟随系统/深色/浅色）
                SettingsAppearanceSection({
                  theme: this.theme,
                  appearanceMode: this.appearanceMode,
                  isDark: this.isDark,
                  onAppearanceApplied: (mode: string, dark: boolean): void => {
                    this.appearanceMode = mode;
                    this.isDark = dark;
                  }
                })

                // 账号与服务器：显示当前 `账号 · 部署 host`，
                // 点开推入 'accounts' 页（AccountCenterPage = 账号列表 + 地址配置 + 自检，
                // 原 AccountCenter 窗口级弹窗去壳为页内区）；切换后本页由 CONN_STORE_EVENT →
                // reloadConn(true) 自动刷新账号与当前连接。
                SettingsAccountSection({
                  summary: this.accountSummary(),
                  onOpenAccounts: (): void => {
                    this.openAccountsPage();
                  }
                })

                // 当前连接（fresh 时副标题显「未配置」；断开行只在已有连接时给）
                SettingsConnSection({
                  subtitle: this.connSubtitle(),
                  connected: this.conn !== null,
                  disconnecting: this.disconnecting,
                  onDisconnect: (): void => {
                    this.doDisconnect();
                  }
                })

                // 存储管理（五表 + 媒体缓存统计；未登录显 0 值占位）：状态/弹窗在 SettingsStorageSection
                SettingsStorageSection({
                  wide: this.pageW >= BP_LG,
                  confirm: (message: string): Promise<boolean> => this.confirmDialog(message)
                })
                // 备份域已离本页——导出域（导出按钮 +
                // 落盘状态 + 自持导出弹窗）归「账号与服务器」页（pages/AccountCenterPage.ets）
                // SettingsExportSection 自持；导入入口归「添加账号与服务器」页
                //（pages/AccountAddPage.ets，表单之前，SettingsImportEntry）

                // 关于：开源许可（第三方组件清单 + 许可全文，独立页面 licenses）
                SettingsLegalSection({
                  onOpenLicenses: (): void => {
                    this.openLicensesPage();
                  }
                })

              }
              .width('100%')
              // 顶部不留白（106 占位是首项）；底部只留手势条 inset（二级页不用 bottomInset）
              .padding({ top: 0, bottom: UiTokens.secondaryEndInset })
            }
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Auto)
            .align(Alignment.Top)
          }
        }
        .width(wideClampW(this.pageW))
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
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }

}
