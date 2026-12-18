/*
 * WorkerPluginsPanel.ets —— per-Worker「Worker 插件」只读卡面板
 * （插件 components/WorkerPluginsPanel.tsx 移植，参照源只读；
 * 端点正源 services/team/teamWorkerPlugins.ets，经 AtTeam 导出）。
 *
 * 契约（controller WorkerPlugins handler，只读代理）：
 * - GET /workers/{n}/plugins → 2xx {plugins:[{id,name,version,enabled,...}]}；
 *   字段直传（条目不含凭据），无脱敏、无写路径。
 * - 版本门：入口卡（TeamWorkerDetail resCards）已由 loadDetails 探针门控
 *   （2xx 出卡 / 404 其余隐藏）；面板内 404 兜底一行 info 提示（会话中途
 *   控制器降级时不弹错，Web Alert info 同款）。
 *
 * 交互口径（与 Web 面板同源）：打开即拉（弹窗承载，无折叠态）；
 * 头部计数「已装 N 个 · 已启用 M 个」+ 刷新按钮手动重拉；
 * 只读表 4 列（id / 名称 / 版本 / 启用）——Web 6 列中的 loaded /
 * plugin_type 不显；空态「未报告任何插件」区别于
 * 不可用 / 取数失败（「读不到」而非「为空」）；成功/失败走内联行。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { WorkerPluginInfo, fetchWorkerPlugins, httpStatusOf } from '../services/AtTeam';
import { hostContext } from '../services/HostContext';

// 表区最大高度 vp（Web 表 scroll x 560 的窄屏等价限高，wfiles 预览区同值）
const WP_LIST_MAX_H: number = 320;
// 版本列宽 vp（Web width 92 的窄屏压缩）
const WP_VERSION_W: number = 56;
// 启用列宽 vp（chip 定宽，列头对齐）
const WP_ENABLED_W: number = 64;

// 已启用计数（Web enabledCount 同判：仅 true 计）
function enabledCountOf(list: WorkerPluginInfo[]): number {
  let n: number = 0;
  for (const p of list) {
    if (p.enabled === true) {
      n += 1;
    }
  }
  return n;
}

@Component
export struct WorkerPluginsPanel {
  // 所属 Worker（单 Worker 上下文，无选择器——Web worker prop 同语义）
  workerName: string = '';
  // 宿主回调（只读面板无写路径，宿主静默重取钩子保持家族同形）
  onChanged: () => void = (): void => {};

  @State data: WorkerPluginInfo[] = [];
  // 'loading' | 'ready' | 'error'（WorkerEnvPanel 家族同机）
  @State loadState: string = 'loading';
  @State loadError: string = '';
  // 软错误（404 版本门兜底 → 次要色 info 行；硬错误 → 错误色）
  @State loadErrSoft: boolean = false;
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
      void this.load();
    }
  }

  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.loadState = 'loading';
    this.loadError = '';
    this.loadErrSoft = false;
    try {
      const list: WorkerPluginInfo[] = await fetchWorkerPlugins(c, this.workerName);
      if (this.cancelled) {
        return;
      }
      this.data = list;
      this.loadState = 'ready';
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const st: number = httpStatusOf(err);
      if (st === 404) {
        // 版本门兜底（入口探针已门控，这里只在会话中途降级时出现）
        this.loadError = t($r('app.string.at_wpl_nosupport'));
        this.loadErrSoft = true;
      } else {
        // 硬错误（401/403/5xx/网络）：行内提示，不弹窗
        this.loadError = err.message;
      }
      this.loadState = 'error';
    }
  }

  // ---------- UI ----------

  // 小胶囊按钮（WorkerWorkspaceFilesPanel miniBtn 同款）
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

  // 表头行（4 列对齐数据行）
  @Builder
  tableHeader() {
    Row({ space: 6 }) {
      Text(t($r('app.string.at_wpl_col_id')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .layoutWeight(1)
      Text(t($r('app.string.common_name')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .layoutWeight(1)
      Text(t($r('app.string.at_wpl_col_version')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width(WP_VERSION_W)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(t($r('app.string.at_wpl_col_enabled')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width(WP_ENABLED_W)
    }
    .width('100%')
    .padding({ left: 10, right: 10, bottom: 4 })
  }

  // 插件行（id 等宽 / 名称 / 版本等宽 / 启用 chip；Web 4 列同序）
  @Builder
  pluginRow(p: WorkerPluginInfo) {
    Row({ space: 6 }) {
      Text(p.id.length > 0 ? p.id : (p.name.length > 0 ? p.name : '—'))
        .fontSize(UiTokens.fsCaption)
        .fontFamily('monospace')
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(p.name.length > 0 ? p.name : (p.id.length > 0 ? p.id : '—'))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(p.version.length > 0 ? p.version : '—')
        .fontSize(UiTokens.fsCaption)
        .fontFamily('monospace')
        .fontColor(p.version.length > 0 ? $r('app.color.text_primary_strong') : $r('app.color.text_secondary'))
        .width(WP_VERSION_W)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(p.enabled === null ? '—'
        : (p.enabled ? t($r('app.string.at_wpl_enabled')) : t($r('app.string.at_wpl_disabled'))))
        .fontSize(UiTokens.fsChip)
        .fontColor(p.enabled === null ? $r('app.color.text_tertiary')
          : (p.enabled ? $r('app.color.status_success') : $r('app.color.text_secondary')))
        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        .borderRadius(UiTokens.chipRadius)
        .backgroundColor(p.enabled === null ? Color.Transparent : $r('app.color.card_bg'))
        .width(WP_ENABLED_W)
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
  }

  build() {
    Column({ space: 10 }) {
      // 头部行：计数（读成功后有意义）+ 刷新
      Row({ space: 8 }) {
        if (this.loadState === 'ready' && this.data.length > 0) {
          Text(tf($r('app.string.at_wpl_count'), this.data.length, enabledCountOf(this.data)))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
        }
        Blank()
        this.miniBtn(t($r('app.string.common_refresh')),
          this.loadState !== 'loading', false, (): void => {
            void this.load();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.loadError.length > 0) {
        Text(this.loadError)
          .fontSize(UiTokens.fsCaption)
          .fontColor(this.loadErrSoft ? $r('app.color.text_secondary') : $r('app.color.status_error'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
      }

      if (this.loadState === 'loading') {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .padding(8)
      } else if (this.loadState === 'ready' && this.data.length === 0) {
        // 空态：读成功且列表为空（区别于不可用 / 取数失败）
        Text(t($r('app.string.at_wpl_empty')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .padding(8)
      } else if (this.loadState === 'ready' && this.data.length > 0) {
        Scroll() {
          Column({ space: 0 }) {
            this.tableHeader()
            ForEach(this.data, (p: WorkerPluginInfo): void => {
              this.pluginRow(p)
            }, (p: WorkerPluginInfo, i: number): string =>
              `${p.id.length > 0 ? p.id : p.name}:${i}`)
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxHeight: WP_LIST_MAX_H })
        .borderRadius(8)
        .border({ width: 1, color: $r('app.color.line'), radius: 8 })
        .padding(4)
        .align(Alignment.Top)
        .scrollBar(BarState.Auto)
        .scrollBarColor($r('app.color.text_tertiary'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
