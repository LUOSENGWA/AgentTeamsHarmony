/*
 * 模型网关（Workbench /models）—— 按插件 ModelsTab.tsx 1:1 移植（models-parity）。
 *
 * 插件结构（自上而下单列，无分段/无搜索）：
 *   页头（标题「模型网关配置」+ 数据源/读写徽章 + 刷新 + 添加提供商 + 添加路由）
 *   → 写面/只读提示 Alert → note Alert → 加载 → 无数据空态
 *   → 「AI 路由（n）」表（路由 / 上游提供商（权重）/ 请求模型（alias）/ 授权 Consumer / 操作）
 *   → 全量面追加「可请求模型（alias 全集，n）」+「LLM Provider（n）」表。
 * 鸿蒙形态落点：表格 → List/ListItem 行卡（4 列表头做行内 label）；三段块标题与三处空态
 *   走 components/models/ModelsBits 统一小件；下拉刷新用 Refresh；表单仍走窗口级对话框
 *   （bindSheet/bindContentCover 在本机 NavDestination 子树 0.5.0.115 A/B 全灭，见
 *   components/SheetDiag.ets:3-6 与 components/CodingRunsPanel.ets:15，故沿用
 *   openCustomDialog + DialogFrame，不套 WebView）。
 * 数据面（双源）：
 *   统一入口形态：Controller 网关 API 全量面（/api/v1/gateway/ai/{providers|routes}，Matrix 身份，
 *     L1 可写；旧控制器缺端点回退只读目录）；
 *   分地址形态：Console 双清单可用 = 读写透传；否则 Controller 只读路由目录；
 *   都不可用 = 按错误码展示说明（401/403 无权限 / 旧版本无目录端点 / 5xx 后端异常）。
 * 首屏 SWR 缓存先出（插件每轮 load 都整页转圈；这里保留本地缓存，避免刷新闪空，
 *   属鸿蒙侧体验差异）。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { LengthMetrics } from '@kit.ArkUI';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW, BP_LG } from '../theme/Breakpoints';
import { t, tf } from '../services/I18n';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { storageAcctOf } from '../services/AccountScope';
import { fetchAuthStatus } from '../services/ConnectionService';
import {
  fetchGateway,
  deleteGatewayProvider,
  deleteGatewayRoute,
  GatewayLoadResult,
  GatewayRouteRow,
  GatewayProviderRow,
  GatewayPredicate,
  GatewayUpstream,
  GatewayMutationResult
} from '../services/AtModels';
import { SheetGate, moduleDialogOptions } from '../components/SheetGate';
import { SheetDiag } from '../components/SheetDiag';
import { showToast } from '../components/PromptUtil';
import { SwrBlob, swrKey } from '../services/local/AtSwr';
import { objOf, strOf, numOf, boolOf, strArrOf, arrOf, recOf } from '../services/JsonUtil';
import {
  ModelsSrcRwTags, ModelsRouteRowCard, ModelsProviderRowCard, modelsAliasList
} from '../components/models/ModelsRows';
import { modelsEmpty, modelsSectionTitle } from '../components/models/ModelsBits';
import { ModelsProviderSheet } from '../components/models/ModelsProviderSheet';
import { ModelsRouteSheet } from '../components/models/ModelsRouteSheet';

@Builder
export function ModelsPageBuilder(_name: string, param: Object) {
  ModelsPage({ params: param });
}

@Component
export struct ModelsPage {
  params: Object | null = null;
  stack: NavPathStack | null = null;
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State pageX: string = '0%';
  @State pageW: number = 360;
  @State conn: AtConnection | null = null;
  @State gw: GatewayLoadResult | null = null;
  @State loading: boolean = false;
  @State failText: string = '';
  @State ctlOk: boolean = true;
  @State modelsRefreshing: boolean = false;   // 下拉刷新（Refresh $$ 双向绑定）
  @State provEditing: GatewayProviderRow | null = null;
  @State routeEditing: GatewayRouteRow | null = null;
  // Provider / 路由表单改窗口级对话框（节点绑定的半模态在 NavDestination 子树内会被框架立即关闭）；
  // gate 实例保留仅作日志标签；对话框 id：openCustomDialog 返回、closeCustomDialog 用；-1 = 未打开
  private provDialogId: number = -1;
  private routeDialogId: number = -1;
  private themeListener: ThemeListener | null = null;
  private storeListener: Callback<emitter.EventData> = (): void => {
    this.load();
  };
  private provGate: SheetGate = new SheetGate('models.prov');
  private routeGate: SheetGate = new SheetGate('models.route');
  private swr: SwrBlob = new SwrBlob();

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const raw: Object | null = this.params;
    if (raw !== null) {
      const rec: Record<string, Object> = raw as Record<string, Object>;
      const s: Object | undefined = rec['stack'];
      this.stack = (s === undefined || s === null) ? null : (s as NavPathStack);
    }
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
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
    this.load();
  }

  aboutToDisappear(): void {
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private async load(): Promise<void> {
    const host: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const c: AtConnection | null = await loadConnectionSafe(host);
    this.conn = c;
    if (c === null) {
      return;
    }
    await this.refresh(c);
  }

  // SWR：首屏先出本地缓存（命中则不转圈），再后台刷新（in-flight 去重合并）；
  // 网络成功回写缓存并复位退避。缓存解析失败 → gwFromJson 返回 null，回落纯网络路径。
  private async refresh(c: AtConnection): Promise<void> {
    const acct: string = storageAcctOf(c);
    const dk: string = swrKey(['models', acct]);
    this.swr.load('models', acct, '').then((e): void => {
      if (e !== null && e.s.length > 0 && this.gw === null) {
        const g: GatewayLoadResult | null = this.gwFromJson(e.s);
        if (g !== null) {
          this.gw = g;
          this.loading = false;
        }
      }
    }).catch((): void => {});
    if (!this.swr.beginDedupe(dk)) {
      return;
    }
    this.loading = true;
    this.failText = '';
    const run: Promise<void> = fetchGateway(c).then((res: GatewayLoadResult): void => {
      this.gw = res;
      void this.swr.save('models', acct, '', JSON.stringify(res));
      this.swr.resetBackoff(dk);
    }).catch((e: Error): void => {
      this.failText = e instanceof Error ? e.message : String(e);
    });
    const auth: Promise<boolean> = fetchAuthStatus(c).then((s): boolean => {
      return s.controller_token === 'config' || s.controller_token === 'env' ||
        s.controller_token === 'identity';
    }).catch((): boolean => true);
    await run;
    this.swr.endDedupe(dk);
    this.ctlOk = await auth;
    this.loading = false;
  }

  // 缓存 JSON → GatewayLoadResult（按 JsonUtil 口径防御式重建；解析失败返回 null）
  private gwFromJson(s: string): GatewayLoadResult | null {
    try {
      const rec: Record<string, Object> | null = recOf(JSON.parse(s) as Object);
      if (rec === null) {
        return null;
      }
      const res: GatewayLoadResult = new GatewayLoadResult();
      res.source = strOf(rec, 'source', 'none');
      res.noteCode = strOf(rec, 'noteCode', '');
      res.full = boolOf(rec, 'full', false);
      for (const item of arrOf(rec, 'routes')) {
        const rr: Record<string, Object> | null = recOf(item);
        if (rr === null) {
          continue;
        }
        const row: GatewayRouteRow = new GatewayRouteRow();
        row.name = strOf(rr, 'name', '');
        row.allowedConsumers = strArrOf(rr, 'allowedConsumers');
        row.authEnabled = boolOf(rr, 'authEnabled', true);
        row.keyAuth = boolOf(rr, 'keyAuth', false);
        row.pathValue = strOf(rr, 'pathValue', '/');
        for (const ui of arrOf(rr, 'upstreams')) {
          const ur: Record<string, Object> | null = recOf(ui);
          if (ur === null) {
            continue;
          }
          const up: GatewayUpstream = new GatewayUpstream();
          up.provider = strOf(ur, 'provider', '');
          up.weight = numOf(ur, 'weight', 0);
          const um: Record<string, Object> | null = objOf(ur['mapping']);
          if (um !== null) {
            for (const k of Object.keys(um)) {
              const v: Object = um[k];
              if (typeof v === 'string') {
                up.mapping[k] = v as string;
              }
            }
          }
          row.upstreams.push(up);
        }
        for (const pi of arrOf(rr, 'predicates')) {
          const pr: Record<string, Object> | null = recOf(pi);
          if (pr === null) {
            continue;
          }
          const p: GatewayPredicate = new GatewayPredicate();
          p.matchType = strOf(pr, 'matchType', 'EQUAL');
          p.matchValue = strOf(pr, 'matchValue', '');
          row.predicates.push(p);
        }
        res.routes.push(row);
      }
      for (const item of arrOf(rec, 'providers')) {
        const prr: Record<string, Object> | null = recOf(item);
        if (prr === null) {
          continue;
        }
        const prow: GatewayProviderRow = new GatewayProviderRow();
        prow.name = strOf(prr, 'name', '');
        prow.type = strOf(prr, 'type', 'openai');
        prow.protocol = strOf(prr, 'protocol', 'openai/v1');
        prow.tokens = strArrOf(prr, 'tokens');
        prow.failoverEnabled = boolOf(prr, 'failoverEnabled', false);
        prow.healthCheckModel = strOf(prr, 'healthCheckModel', '');
        prow.baseUrl = strOf(prr, 'baseUrl', '');
        prow.pathPrefix = strOf(prr, 'pathPrefix', '');
        const pm: Record<string, Object> | null = objOf(prr['mapping']);
        if (pm !== null) {
          for (const k of Object.keys(pm)) {
            const v: Object = pm[k];
            if (typeof v === 'string') {
              prow.mapping[k] = v as string;
            }
          }
        }
        res.providers.push(prow);
      }
      return res;
    } catch (e) {
      return null;
    }
  }

  // ───────────────────────── 删除确认（Web Popconfirm 同款文案） ─────────────────────────

  private confirmDelete(message: string, onYes: () => void): void {
    this.getUIContext().showAlertDialog({
      message: message,
      autoCancel: true,
      buttons: [
        {
          value: t($r('app.string.common_cancel')),
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {}
        },
        {
          value: t($r('app.string.at_models_delete')),
          fontColor: $r('app.color.status_error'),
          action: onYes
        }
      ]
    });
  }

  private doDeleteRoute(name: string): void {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    deleteGatewayRoute(c, name).then((res: GatewayMutationResult): void => {
      if (res.ok) {
        this.toast(tf($r('app.string.at_models_deleted_route'), name));
        this.load();
      } else {
        this.toast(res.failText.length > 0 ? res.failText : t($r('app.string.at_models_del_fail')));
      }
    }).catch((e: Error): void => {
      this.toast(e instanceof Error ? e.message : String(e));
    });
  }

  private doDeleteProvider(name: string): void {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    deleteGatewayProvider(c, name).then((res: GatewayMutationResult): void => {
      if (res.ok) {
        this.toast(tf($r('app.string.at_models_deleted_provider'), name));
        this.load();
      } else {
        this.toast(res.failText.length > 0 ? res.failText : t($r('app.string.at_models_del_fail')));
      }
    }).catch((e: Error): void => {
      this.toast(e instanceof Error ? e.message : String(e));
    });
  }

  // ───────────────────────── 表单窗口级对话框开启（草稿态由子组件开面板时构建） ─────────────────────────

  private openProvSheet(editing: GatewayProviderRow | null): void {
    this.provEditing = editing;
    this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.provGate, this.pageW >= BP_LG, (): void => { this.provSheetBuilder() }
    )).then((id: number): void => {
      this.provDialogId = id;
      SheetDiag.log('dlg-opened', `${this.provGate.label} id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, this.provGate.label);
    });
  }

  private openRouteSheet(editing: GatewayRouteRow | null): void {
    this.routeEditing = editing;
    this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.routeGate, this.pageW >= BP_LG, (): void => { this.routeSheetBuilder() }
    )).then((id: number): void => {
      this.routeDialogId = id;
      SheetDiag.log('dlg-opened', `${this.routeGate.label} id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, this.routeGate.label);
    });
  }

  // 全量面：Provider 名集合（传入路由表单做上游 chip 选择）
  private providerNames(): string[] {
    const res: GatewayLoadResult | null = this.gw;
    if (res === null) {
      return [];
    }
    return res.providers.map((p: GatewayProviderRow): string => p.name);
  }

  // 全量面：全部路由的 alias 全集（与行卡同一派生口径：mapping 键 + 谓词值，去重排序）
  private aliasSet(): string[] {
    const seen: Set<string> = new Set<string>();
    const res: GatewayLoadResult | null = this.gw;
    if (res === null) {
      return [];
    }
    for (const route of res.routes) {
      for (const a of modelsAliasList(route)) {
        seen.add(a);
      }
    }
    return Array.from(seen).sort();
  }

  private routes(): GatewayRouteRow[] {
    const res: GatewayLoadResult | null = this.gw;
    return res === null ? [] : res.routes;
  }

  private providers(): GatewayProviderRow[] {
    const res: GatewayLoadResult | null = this.gw;
    return res === null ? [] : res.providers;
  }

  // ───────────────────────── 视图 ─────────────────────────

  // 插件 note Alert 文案：source=none 时按错误码/会话权限取说明
  // （403=仅 L1 可读 / 旧版本无目录端点 / 5xx 后端异常）
  private noteKey(): Resource {
    if (!this.ctlOk) {
      return $r('app.string.at_models_note_perm');
    }
    const code: string = this.gw === null ? '' : this.gw.noteCode;
    switch (code) {
      case 'perm':
        return $r('app.string.at_models_note_perm');
      case 'old_version':
        return $r('app.string.at_models_note_old');
      case 'server':
      default:
        return $r('app.string.at_models_note_server');
    }
  }

  // 全量可写门：分地址的 Console 双清单可用，或统一入口的 Controller 网关 API 全量面（gw.full）
  private canEdit(): boolean {
    return this.gw !== null && this.gw.full;
  }

  @Builder
  bannerRow(bg: Resource, msg: string) {
    Text(msg)
      .fontSize(UiTokens.fsCaption)
      .lineHeight(UiTokens.fsCaption + 6)
      .fontColor($r('app.color.text_secondary'))
      .backgroundColor(bg)
      .borderRadius(10)
      .padding({ left: 12, right: 12, top: 9, bottom: 9 })
      .width('100%')
      .margin({ bottom: 10 })
  }

  // 页头操作：刷新 / 添加提供商（主）/ 添加路由（次），插件同排（窄屏由 Flex 换行）
  @Builder
  headBtn(label: Resource, primary: boolean, busy: boolean, onTap: () => void) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 6 }) {
        if (busy) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color(primary ? Color.White : $r('app.color.text_secondary'))
        }
        Text(t(label))
          .fontSize(UiTokens.fsChip)
          .fontColor(primary ? Color.White : $r('app.color.text_primary_strong'))
      }
    }
    .height(30)
    .padding({ left: 12, right: 12 })
    .borderRadius(15)
    .backgroundColor(primary ? accentColor(this.isDark) : $r('app.color.card_bg'))
    .opacity(busy && !primary ? 0.6 : 1)
    .onClick((): void => {
      onTap();
    })
  }

  // 页头（插件同款单排换行：标题 + 数据源/读写徽章 + 刷新 + 添加按钮，gap 10）；
  // 标题 20px/600 → 本 App 字号梯度 fsTitle/Medium（600 无对应档，P 系口径 Medium）
  @Builder
  headerBlock() {
    Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(10), cross: LengthMetrics.vp(8) } }) {
      Text(t($r('app.string.at_models_cfg_title')))
        .fontSize(UiTokens.fsTitle)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
      ModelsSrcRwTags({
        source: this.gw === null ? 'none' : this.gw.source,
        full: this.canEdit()
      })
      this.headBtn($r('app.string.common_refresh'), false, this.loading, (): void => {
        if (this.loading) {
          return;
        }
        this.load();
      })
      if (this.canEdit()) {
        this.headBtn($r('app.string.at_models_add_provider'), true, false, (): void => {
          this.openProvSheet(null);
        })
        this.headBtn($r('app.string.at_models_add_route'), false, false, (): void => {
          this.openRouteSheet(null);
        })
      }
    }
    .width('100%')
    .margin({ bottom: 12 })
  }

  @Builder
  loadingBox() {
    Row({ space: 8 }) {
      LoadingProgress()
        .width(28)
        .height(28)
        .color(accentColor(this.isDark))
      Text(t($r('app.string.common_loading')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ top: 30, bottom: 30 })
  }

  // 路由段（全量面 = 读写；只读目录回退 = 只读，仍展示路由表）
  @Builder
  routesSection() {
    ListItem() {
      modelsSectionTitle(tf($r('app.string.at_models_routes'), this.routes().length), true)
    }
    if (this.routes().length === 0) {
      ListItem() {
        modelsEmpty(t($r('app.string.at_models_routes_empty')))
      }
    } else {
      ForEach(this.routes(), (route: GatewayRouteRow, idx: number): void => {
        ListItem() {
          ModelsRouteRowCard({
            route: route,
            full: this.canEdit(),
            isDark: this.isDark,
            onEdit: (row: GatewayRouteRow): void => {
              this.openRouteSheet(row);
            },
            onDelete: (row: GatewayRouteRow): void => {
              this.confirmDelete(tf($r('app.string.at_models_del_route'), row.name), (): void => {
                this.doDeleteRoute(row.name);
              });
            }
          })
        }
      }, (route: GatewayRouteRow, idx: number): string => `r${route.name}_${idx}`)
    }
  }

  // 全量面追加段：alias 全集 + LLM Provider（只读目录回退无此两面）
  @Builder
  consoleSections() {
    if (this.aliasSet().length > 0) {
      ListItem() {
        modelsSectionTitle(tf($r('app.string.at_models_alias_set'), this.aliasSet().length), false)
      }
      ListItem() {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.aliasSet(), (a: string, idx: number): void => {
            Text(a)
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
              .backgroundColor($r('app.color.card_bg'))
              .borderRadius(UiTokens.chipRadius)
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .margin({ top: 4, right: 4 })
          }, (a: string, idx: number): string => `a${a}_${idx}`)
        }
        .width('100%')
      }
    }
    ListItem() {
      modelsSectionTitle(tf($r('app.string.at_models_providers'), this.providers().length), false)
    }
    if (this.providers().length === 0) {
      ListItem() {
        modelsEmpty(t($r('app.string.at_models_providers_empty')))
      }
    } else {
      ForEach(this.providers(), (p: GatewayProviderRow, idx: number): void => {
        ListItem() {
          ModelsProviderRowCard({
            p: p,
            full: this.canEdit(),
            isDark: this.isDark,
            onEdit: (row: GatewayProviderRow): void => {
              this.openProvSheet(row);
            },
            onDelete: (row: GatewayProviderRow): void => {
              this.confirmDelete(tf($r('app.string.at_models_del_provider'), row.name), (): void => {
                this.doDeleteProvider(row.name);
              });
            }
          })
        }
      }, (p: GatewayProviderRow, idx: number): string => `p${p.name}_${idx}`)
    }
  }

  @Builder
  pageList() {
    List() {
      // 沉浸：内容从 y=0 起、可滚到标题栏之下（平台 GRADIENT_BLUR 罩住）；首占位 = 栏体 106
      ListItem() {
        Column()
          .width('100%')
          .height(UiTokens.secondaryTopInset)
      }
      ListItem() {
        this.headerBlock()
      }
      // 插件 Alert 栈（各 mb 14 → 行卡间距口径 10）：
      // ① 数据源通知：分地址 console=中性（info 无对应 token，WorkerEnvPanel 同款口径）/
      //    只读目录回退（controller 且非 full）= warning
      // ② 只读目录为空追加中性「目录为空」提示
      // ③ 错误横幅：原始错误文案（source=none → warning，其余中性）
      //    或 source=none 的说明横幅（权限/旧版本/5xx）
      if (this.gw !== null && this.gw.source === 'console') {
        ListItem() {
          this.bannerRow($r('app.color.card_bg'), t($r('app.string.at_models_note_console')))
        }
      } else if (this.gw !== null && this.gw.source === 'controller' && !this.gw.full) {
        ListItem() {
          this.bannerRow($r('app.color.warning_bg'), t($r('app.string.at_models_note_controller')))
        }
        if (this.gw.routes.length === 0) {
          ListItem() {
            this.bannerRow($r('app.color.card_bg'), t($r('app.string.at_models_note_empty_catalog')))
          }
        }
      }
      if (this.failText.length > 0) {
        ListItem() {
          // 首载失败 gw 尚未落值 → 与插件 setSource("none") 同口径按 warning 渲
          this.bannerRow(this.gw === null || this.gw.source === 'none'
            ? $r('app.color.warning_bg') : $r('app.color.card_bg'), this.failText)
        }
      } else if (this.gw !== null && this.gw.source === 'none') {
        ListItem() {
          this.bannerRow($r('app.color.warning_bg'), t(this.noteKey()))
        }
      }
      if (this.gw === null && this.loading) {
        ListItem() {
          this.loadingBox()
        }
      } else if (this.gw === null || this.gw.source === 'none') {
        ListItem() {
          modelsEmpty(t($r('app.string.at_models_empty')))
        }
      } else {
        this.routesSection()
        if (this.canEdit()) {
          this.consoleSections()
        }
      }
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Auto)
    .align(Alignment.Top)
    .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
  }

  @Builder
  provSheetBuilder() {
    ModelsProviderSheet({
      editing: this.provEditing,
      conn: this.conn,
      isDark: this.isDark,
      onClose: (): void => {
        if (this.provDialogId >= 0) {
          void this.getUIContext().getPromptAction().closeCustomDialog(this.provDialogId);
          this.provDialogId = -1;
        }
      },
      onSaved: (): void => {
        this.load();
      }
    })
  }

  @Builder
  routeSheetBuilder() {
    ModelsRouteSheet({
      editing: this.routeEditing,
      conn: this.conn,
      providerNames: this.providerNames(),
      isDark: this.isDark,
      onClose: (): void => {
        if (this.routeDialogId >= 0) {
          void this.getUIContext().getPromptAction().closeCustomDialog(this.routeDialogId);
          this.routeDialogId = -1;
        }
      },
      onSaved: (): void => {
        this.load();
      }
    })
  }

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(t($r('app.string.common_model')))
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
            Text(t($r('app.string.at_settings_no_conn')))
              .fontSize(UiTokens.fsBody)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .margin({ top: 120 })
          } else {
            Refresh({ refreshing: $$this.modelsRefreshing }) {
              this.pageList()
            }
            .width('100%')
            .height('100%')
            .onRefreshing((): void => {
              void this.load().then((): void => {
                this.modelsRefreshing = false;
              }).catch((): void => {
                this.modelsRefreshing = false;
              });
            })
          }
        }
        .width(wideClampW(this.pageW))
        .height('100%')
        // 顶部不留白：内容从 y=0 起、滚到标题栏之下（106 占位是 List 首项，见 pageList）；
        // 底部只留手势条 inset（二级页不用 bottomInset —— 那是根页悬浮 tab 栏的让位）
        .padding({
          left: UiTokens.pageHMargin,
          right: UiTokens.pageHMargin,
          top: 0,
          bottom: UiTokens.secondaryEndInset
        })
        .backgroundColor($r('app.color.page_bg'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.page_bg'))
      .onAreaChange((_old: Area, now: Area): void => {
        this.pageW = areaWidthOf(now, this.pageW);
      })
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
