/*
 * 组件日志独立窗口：日志 List 移入本页独立滚动，与主页面滚动链解耦；
 * 由 OpsPage「查看日志」入口 pushRoute('opslog', { compId, filter }) 入栈（携带组件/过滤预选）。
 *
 * 自动滚动三态（方向口径：新行在上，最新行恒在 index 0，跟随 = 保持顶部可见）：
 *   ON  —— 新行到达时 scrollTo(0,0) 跟随；
 *   OFF —— 停留当前位置，新行不拽动视口；
 *   回到最新 —— OFF 且离开顶部超 LOG_AWAY_PX 时可见，点击回顶并恢复 ON。
 *
 * 生命周期：aboutToDisappear 停轮询（AtPoller 出册幂等）；主页面不再持有日志轮询，返回不双跑。
 */

import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial, DividerShowType } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { SegmentedControl } from '../components/SegmentedControl';
import { SearchPill } from '../components/SearchPill';
import { areaWidthOf, wideClampW } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { AtPoller } from '../services/AtPoller';
import { t } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { LogLine, fetchDockerLogs, logTimeOf } from '../services/AtOps';
import { showToast } from '../components/PromptUtil';
import { hostContext } from '../services/HostContext';

const LOG_POLL_MS: number = 15000;
const LOG_AWAY_PX: number = 60;
const LOG_MONO: string = 'HarmonyOS Sans Mono';

const LOG_COMPONENTS: string[] = ['controller', 'manager', 'matrix', 'higress', 'minio'];
const LOG_COMPONENT_LABELS: Resource[] = [
  $r('app.string.at_ops_log_controller'),
  $r('app.string.at_ops_log_manager'),
  $r('app.string.at_ops_log_matrix'),
  $r('app.string.at_ops_log_higress'),
  $r('app.string.at_ops_log_minio')
];

@Builder
export function OpsLogPageBuilder(_name: string, param: Object) {
  OpsLogPage({ params: param })
}

@Component
export struct OpsLogPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;

  @State conn: AtConnection | null = null;

  // 日志窗口状态（三态机字段：autoScroll ON/OFF + away 离开顶部标记）
  @State logComponent: string = 'controller';
  @State logLines: LogLine[] = [];
  @State logLoading: boolean = false;
  @State logFilter: string = 'all';
  @State logAutoScroll: boolean = true;
  @State logAway: boolean = false;
  @State logQuery: string = '';
  private scroller: Scroller = new Scroller();
  private logPoller: AtPoller | null = null;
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
    // 入口预选（OpsPage 当前组件/过滤，pushRoute 参数带入）
    const comp: Object | undefined = rec['compId'];
    if (typeof comp === 'string' && LOG_COMPONENTS.indexOf(comp) >= 0) {
      this.logComponent = comp;
    }
    const flt: Object | undefined = rec['filter'];
    if (typeof flt === 'string' && (flt === 'all' || flt === 'error')) {
      this.logFilter = flt;
    }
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
    void this.reload();
  }

  aboutToDisappear(): void {
    // 停轮询：离屏后本窗不再拉日志；主页面不持有日志轮询，返回不双跑
    this.stopPolling();
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    void this.loadLogs(true);
    this.startPolling();
  }

  private startPolling(): void {
    this.stopPolling();
    this.logPoller = new AtPoller((): Promise<boolean> => {
      return this.loadLogs(true);
    }, LOG_POLL_MS);
    this.logPoller.start();
  }

  private stopPolling(): void {
    if (this.logPoller !== null) {
      this.logPoller.stop();
      this.logPoller = null;
    }
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  // 返回值喂 AtPoller 退避：守卫跳过 true；拉取失败 false（silent 静默保旧）
  private async loadLogs(silent: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.logLines = [];
      this.logLoading = false;
      return true;
    }
    try {
      const lines: LogLine[] = await fetchDockerLogs(c, this.logComponent);
      lines.reverse(); // 新行在上：最新行恒在 index 0（跟随口径见页首注释）
      this.logLines = lines;
      this.logLoading = false;
      // 三态·ON：新行到达 → 跟随到顶部（保持最新行可见）
      if (this.logAutoScroll) {
        this.scroller.scrollTo({ xOffset: 0, yOffset: 0, animation: false });
        this.logAway = false;
      }
      return true;
    } catch (e) {
      if (silent) {
        return false;
      }
      this.toast(t($r('app.string.at_ops_logs_fail')));
      this.logLines = [];
      return false;
    }
  }

  // 三态·开关：ON 立即跟随到顶；OFF 仅停留（不拽动视口）
  private setAutoScroll(on: boolean): void {
    this.logAutoScroll = on;
    if (on) {
      this.logAway = false;
      this.scroller.scrollTo({ xOffset: 0, yOffset: 0, animation: false });
    }
  }

  private filteredLogs(): LogLine[] {
    const out: LogLine[] = [];
    const lines: LogLine[] = this.logLines;
    const filter: string = this.logFilter;
    const q: string = this.logQuery.trim().toLowerCase();
    for (const l of lines) {
      if (filter === 'all' || l.level === 'error') {
        if (q.length === 0 || l.message.toLowerCase().indexOf(q) >= 0) {
          out.push(l);
        }
      }
    }
    return out;
  }

  private componentIndex(): number {
    const i: number = LOG_COMPONENTS.indexOf(this.logComponent);
    return i >= 0 ? i : 0;
  }

  // 标题栏工具条：组件切换（原页内 chips 迁入）+ 内容搜索
  @Builder
  filterStrip() {
    Row({ space: 10 }) {
      SegmentedControl({
        labels: LOG_COMPONENT_LABELS,
        selectedIndex: this.componentIndex(),
        onChange: (i: number): void => {
          if (LOG_COMPONENTS[i] !== this.logComponent) {
            this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, (): void => {
              this.logComponent = LOG_COMPONENTS[i];
              this.logLines = [];
              this.logLoading = true;
            });
            void this.loadLogs(false);
          }
        }
      })
        .layoutWeight(1)
      SearchPill({ query: this.logQuery, placeholder: $r('app.string.at_ops_logs_search_ph'), inputId: 'opslog_search' })
        .width(150)
    }
    .width('100%')
    .height(52)
    .padding({ left: 16, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  // 日志行（新行在上；错误行红字）
  @Builder
  logRow(line: LogLine) {
    Row() {
      Text(logTimeOf(line.timestamp))
        .fontSize(UiTokens.fsChip)
        .fontColor(this.isDark ? '#8b949e' : '#57606a')
        .fontFamily(LOG_MONO)
        .width(108)
      Text(line.message)
        .fontSize(UiTokens.fsCaption)
        .lineHeight(18)
        .fontFamily(LOG_MONO)
        .fontColor(line.level === 'error'
          ? (this.isDark ? '#ff7b72' : '#cf222e')
          : (this.isDark ? '#c9d1d9' : '#24292f'))
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 10, right: 10, top: 2, bottom: 2 })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.translate({ y: 6 })))
    .animation({ duration: 200, curve: Curve.EaseOut })
  }

  @Builder
  filterPill(flag: string, labelRes: Resource) {
    Toggle({ type: ToggleType.Button, isOn: this.logFilter === flag }) {
      Text(t(labelRes))
        .fontSize(UiTokens.fsCaption)
        .fontColor(this.logFilter === flag ? Color.White : $r('app.color.text_primary_strong'))
    }
    .borderRadius(UiTokens.chipRadius)
    .backgroundColor(this.logFilter === flag ? accentColor(this.isDark) : $r('app.color.card_bg'))
    .selectedColor(Color.Transparent)
    .margin({ left: 6 })
    .onChange((on: boolean): void => {
      if (on) {
        this.logFilter = flag;
      }
    })
  }

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(t($r('app.string.at_ops_logs_window')))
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
        if (this.conn === null) {
          Column() {
            // 沉浸：首子占位 = 栏体 106 + 工具条 52
            Column()
              .width('100%')
              .height(UiTokens.secondaryStripTopInset)
            Text(t($r('app.string.at_settings_no_conn')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .textAlign(TextAlign.Center)
          }
          .width(wideClampW(this.pageW))
          .height('100%')
          .padding({
            left: UiTokens.pageHMargin,
            right: UiTokens.pageHMargin,
            bottom: UiTokens.secondaryEndInset
          })
          .backgroundColor($r('app.color.page_bg'))
          .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
        } else {
          // 独立窗口：全页单个 List（控制行 + 日志行同体滚动），日志行可滚到标题栏下
          // （平台模糊罩住），与主页面滚动链解耦
          Stack({ alignContent: Alignment.TopEnd }) {
            List({ scroller: this.scroller }) {
              // 沉浸：首项占位 = 栏体 106 + 工具条 52
              ListItem() {
                Column()
                  .width('100%')
                  .height(UiTokens.secondaryStripTopInset)
              }
              ListItem() {
                Row() {
                  Text(t($r('app.string.at_ops_logs_sub')))
                    .fontSize(UiTokens.fsChip)
                    .fontColor($r('app.color.text_tertiary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                    .onClick(() => {
                      this.toast(t($r('app.string.at_ops_logs_info')));
                    })
                  this.filterPill('all', $r('app.string.common_all'))
                  this.filterPill('error', $r('app.string.at_ops_logs_error_only'))
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
                .padding({ top: 8 })
              }
              ListItem() {
                Row() {
                  Text(t(this.logAutoScroll ? $r('app.string.at_ops_logs_autoscroll') : $r('app.string.at_ops_logs_paused')))
                    .fontSize(UiTokens.fsCaption)
                    .fontColor($r('app.color.text_secondary'))
                    .margin({ right: 8 })
                  Toggle({ type: ToggleType.Switch, isOn: this.logAutoScroll })
                    .switchPointColor(accentColor(this.isDark))
                    .selectedColor(accentColor(this.isDark))
                    .onChange((on: boolean): void => {
                      this.setAutoScroll(on);
                    })
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
                .padding({ top: 6 })
              }
              if (this.logLoading && this.logLines.length === 0) {
                ListItem() {
                  Text(t($r('app.string.at_ops_logs_loading')))
                    .fontSize(UiTokens.fsCaption)
                    .fontColor(this.isDark ? '#8b949e' : '#57606a')
                    .padding({ top: 16 })
                }
              } else if (this.filteredLogs().length === 0) {
                ListItem() {
                  Text(this.logQuery.trim().length > 0
                    ? t($r('app.string.at_search_empty'))
                    : t($r('app.string.at_ops_logs_empty')))
                    .fontSize(UiTokens.fsCaption)
                    .fontColor(this.isDark ? '#8b949e' : '#57606a')
                    .padding({ top: 16 })
                }
              } else {
                ForEach(this.filteredLogs(), (line: LogLine, idx: number): void => {
                  ListItem() {
                    this.logRow(line)
                  }
                }, (line: LogLine, idx: number): string => `${idx}_${line.timestamp}_${line.message.length}`)
              }
            }
            .width('100%')
            .height('100%')
            // 控制台底跟随主题（浅色=GitHub-light 底）；硬编码深底会经 GRADIENT_BLUR/ADAPTIVE 把标题栏压暗、撞浅色自适应字色
            .backgroundColor(this.isDark ? '#0d1117' : '#f6f8fa')
            .borderRadius(8)
            .scrollBar(BarState.Auto)
            .onDidScroll((): void => {
              // 三态·离开判定：用距顶部绝对偏移（onDidScroll 的 offset 参数是当帧增量，稳态小增量会漏判）；> LOG_AWAY_PX 视为离开最新（只记 away，不自动关 ON）
              const off: number = this.scroller.currentOffset().yOffset;
              this.logAway = off > LOG_AWAY_PX;
            })

            // 三态·「回到最新」入口：仅 OFF 且离开时可见
            if (!this.logAutoScroll && this.logAway) {
              // 回到最新为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
              Button({ type: ButtonType.Normal, stateEffect: true }) {
                Text(t($r('app.string.at_ops_logs_back_top')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor(Color.White)
              }
              .borderRadius(14)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .backgroundColor(accentColor(this.isDark))
              .margin({ top: 14, right: 14 })
              .onClick((): void => {
                // 三态·回到最新：回顶并恢复 ON
                this.logAway = false;
                this.setAutoScroll(true);
              })
            }
          }
          .width(wideClampW(this.pageW))
          .height('100%')
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .padding({
        left: UiTokens.pageHMargin,
        right: UiTokens.pageHMargin,
        bottom: UiTokens.secondaryEndInset
      })
      .backgroundColor($r('app.color.page_bg'))
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .onAreaChange(this.onPageArea)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_bg'))
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .customTransition((op: NavigationOperation, isEnter: boolean)
      : Array<NavDestinationTransition> | undefined => slideCoverTransition(op, isEnter,
        (v: string): void => { this.pageX = v; }))
    .translate({ x: this.pageX })
    .onBackPressed((): boolean => popSelfOnBack(this.stack))
    .titleBar({
      style: {
        scrollEffectOpts: {
          // enableScrollEffect=false：只生效 originalStyle，避免滚动时切到 scrollEffectStyle 丢失模糊
          enableScrollEffect: false,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        blurStrategy: BlurStrategy.ENABLE,
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            // 蒙层外扩必须落在生效态（originalStyle），否则静止态穿透范围不足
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
        // 自绘标题栏：栏高/安全区仍由 HDS 托管，配色跟随页面（深浅色一致）
        stackBuilder: (): void => {
          this.customTitleBar()
        },
        bottomBuilder: {
          builder: (): void => {
            this.filterStrip()
          },
          height: 52
        },
        divider: {
          showType: DividerShowType.OFF
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
