/*
 * Worker 工具审批四档选择（工作台插件 components/ApprovalControl.tsx 移植）。
 *
 * 数据面走 #1216 审批端点（fetchWorkerApprovalEffective / setWorkerApprovalEffective，
 * 由 services/AtTeam 统一回退 404/502 诊断）；四档卡片 = OFF / AUTO / SMART / STRICT，
 * 选中只改草稿，点「应用」才写（与插件「读/写双路径回退 + 当前模式 + 应用钮」同语义）。
 * L2 只读：卡片不可点、应用钮隐藏；OFF 档附 approval_policy 权限提示（插件同文案）。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import {
  fetchWorkerApprovalEffective, setWorkerApprovalEffective,
  httpStatusOf, approvalUpstreamGone, approvalLabel
} from '../../services/AtTeam';
import { AtConnection, loadConnectionSafe } from '../../services/ConnectionStore';
import { showToast } from '../PromptUtil';
import { hostContext } from '../../services/HostContext';
import { runtimeGated } from './TeamHelpers';

const LEVELS: string[] = ['OFF', 'AUTO', 'SMART', 'STRICT'];

@Component
export struct TeamApprovalControl {
  workerName: string = '';
  @Prop l1: boolean = false;
  // 运行时（插件 ApprovalControl 的 runtimeGuard：非 qwenpaw 四档不可用）
  @Prop runtime: string = '';
  // 弹窗承载：去掉卡片外框（弹窗即容器）
  @Prop sheet: boolean = false;

  @State level: string = '';
  @State draft: string = '';
  @State loading: boolean = false;
  @State busy: boolean = false;
  @State note: string = '';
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
      void snap;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    if (!this.gated()) {
      void this.init();
    }
  }

  private gated(): boolean {
    return runtimeGated(this.runtime);
  }

  aboutToDisappear(): void {
    this.cancelled = true;
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async init(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    if (!this.cancelled) {
      void this.load();
    }
  }

  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.loading) {
      return;
    }
    this.loading = true;
    this.note = '';
    try {
      const lv: string = await fetchWorkerApprovalEffective(c, this.workerName);
      if (this.cancelled) {
        return;
      }
      this.level = lv;
      this.draft = lv;
    } catch (e) {
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const st: number = httpStatusOf(err);
      if (st === 401 || st === 403) {
        this.note = t($r('app.string.at_appr_perm_error'));
      } else if (approvalUpstreamGone(err)) {
        this.note = err.message;
      }
    } finally {
      this.loading = false;
    }
  }

  private async apply(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy || this.gated() ||
      this.draft.length === 0 || this.draft === this.level) {
      return;
    }
    this.busy = true;
    this.note = '';
    try {
      const lv: string = await setWorkerApprovalEffective(c, this.workerName, this.draft);
      const applied: string = lv.length > 0 ? lv : this.draft;
      this.level = applied;
      this.draft = applied;
      showToast(this.getUIContext(), tf($r('app.string.at_appr_set_done'),
        this.workerName, approvalLabel(applied)));
    } catch (e) {
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const st: number = httpStatusOf(err);
      if (st === 401 || st === 403) {
        this.note = t($r('app.string.at_appr_perm_error'));
      } else {
        showToast(this.getUIContext(), `${t($r('app.string.at_appr_set_failed'))}: ${err.message}`);
      }
    } finally {
      this.busy = false;
    }
  }

  private cardTitle(lv: string): ResourceStr {
    if (lv === 'STRICT') {
      return $r('app.string.at_appr_card_strict');
    }
    if (lv === 'SMART') {
      return $r('app.string.at_appr_card_smart');
    }
    if (lv === 'AUTO') {
      return $r('app.string.at_appr_card_auto');
    }
    return $r('app.string.at_appr_card_off');
  }

  private cardDesc(lv: string): ResourceStr {
    if (lv === 'STRICT') {
      return $r('app.string.at_appr_desc_strict');
    }
    if (lv === 'SMART') {
      return $r('app.string.at_appr_desc_smart');
    }
    if (lv === 'AUTO') {
      return $r('app.string.at_appr_desc_auto');
    }
    return $r('app.string.at_appr_desc_off');
  }

  @Builder
  levelCard(lv: string) {
    Column({ space: 3 }) {
      Row() {
        Circle()
          .width(14)
          .height(14)
          .fill(this.draft === lv ? accentColor(this.isDark) : Color.Transparent)
          .border({ width: 1.5, color: this.draft === lv
            ? accentColor(this.isDark) : $r('app.color.line') })
        Text(this.cardTitle(lv))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 8 })
        if (this.level === lv) {
          Text(t($r('app.string.at_appr_current')))
            .fontSize(UiTokens.fsChip)
            .fontColor(accentColor(this.isDark))
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(UiTokens.chipRadius)
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            .margin({ left: 6 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Text(this.cardDesc(lv))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor(this.draft === lv
      ? $r('app.color.card_bg') : $r('app.color.card_surface'))
    .borderWidth(this.draft === lv ? 1 : 0)
    .borderColor(accentColor(this.isDark))
    .margin({ bottom: 8 })
    .opacity(this.l1 ? 1 : 0.7)
    .onClick((): void => {
      if (this.l1) {
        this.draft = lv;
      }
    })
  }

  build() {
    Column() {
      Text(t($r('app.string.at_approval_info')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .wordBreak(WordBreak.BREAK_ALL)
      if (this.gated()) {
        Text(`${t($r('app.string.at_runtime_only_notice'))}（${this.runtime}）`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
          .margin({ top: 8 })
          .wordBreak(WordBreak.BREAK_ALL)
      } else {
      if (this.loading) {
        LoadingProgress()
          .width(18)
          .height(18)
          .color($r('app.color.text_tertiary'))
          .margin({ top: 12 })
      }
      if (this.note.length > 0) {
        Text(this.note)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
          .margin({ top: 8 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      Column() {
        ForEach(LEVELS, (lv: string) => {
          this.levelCard(lv)
        }, (lv: string) => `appr:${lv}`)
      }
      .width('100%')
      .margin({ top: 10 })
      if (this.draft === 'OFF' || this.level === 'OFF') {
        Text(t($r('app.string.at_appr_off_hint')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 2, bottom: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      if (this.l1) {
        Row() {
          Text(this.busy ? t($r('app.string.at_appr_applying'))
            : (this.draft === this.level
              ? t($r('app.string.at_appr_no_change'))
              : t($r('app.string.at_appr_apply'))))
            .fontSize(UiTokens.fsBody)
            .fontColor(this.draft !== this.level && !this.busy
              ? Color.White : $r('app.color.text_secondary'))
        }
        .width('100%')
        .height(46)
        .borderRadius(23)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.draft !== this.level && !this.busy
          ? accentColor(this.isDark) : $r('app.color.card_bg'))
        .margin({ top: 8 })
        .enabled(this.draft !== this.level && !this.busy)
        .onClick((): void => {
          void this.apply();
        })
      }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(this.sheet ? 0 : 10)
    .borderRadius(this.sheet ? 0 : UiTokens.cardRadius)
    .backgroundColor(this.sheet ? Color.Transparent : $r('app.color.card_surface'))
  }
}
