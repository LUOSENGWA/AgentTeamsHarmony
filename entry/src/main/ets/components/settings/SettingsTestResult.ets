/*
 * 设置页 · 连通性测试结果（自 pages/SettingsPage.ets 原样移出）：
 *   - SettingsTestRows：单族地址列表（地址行 + 生效中/固定 chip + 文案/状态色 + 分步诊断展开）；
 *   - SettingsTestResult：四族结果 + 生效切换/应用横幅（applied+switched / applied 无变化 / 未应用）。
 *
 * 状态归属：testRes / diagExpanded 仍由设置页壳持有（doTest 写、resetConfigState 清）；
 * 本组件 @Prop 接收 + 回调上抛展开切换。文案/颜色/切换串在 services/settings/settingsText
 * （testRowColorOf/testRowTextOf/rowIsActiveOf/rowIsPinnedOf/switchedTargetsText）。
 * 行列表拆成自定义组件（@Prop 同步单位）替代原多参 @Builder testRows 按值传状态：
 * ForEach key 保持旧口径 `${url}|${ok}|${ms}`（行级编帧不变）。
 *
 * 注：本文件各分区为 @Component（@Prop 状态同步单位）。保留 aboutToAppear 生命周期入口（当前无本地
 * 初始化）：仅 @Prop 的组件会被 codelinter avoid-overusing-custom-component-check 建议改 @Builder，
 * 而本仓 @Builder 多参/按值传参曾导致整页不刷新（决策：分区用自定义组件 + 单地址槽仍 AddrSlotView）。
 */
import { t, tf } from '../../services/I18n';
import { AtAddressTestResult, AtConnTest, AtDiagStep } from '../../services/AtConfig';
import {
  rowIsActiveOf,
  rowIsPinnedOf,
  switchedTargetsText,
  testRowColorOf,
  testRowTextOf
} from '../../services/settings/settingsText';
import { UiTokens } from '../../theme/UiTokens';

// 单族测试结果列表（旧 testRows @Builder 的同形自定义组件）
@Component
export struct SettingsTestRows {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop rows: AtAddressTestResult[] = [];
  @Prop eff: string = '';
  @Prop pinned: string = '';
  keyPrefix: string = '';
  @Prop expanded: string[] = [];
  onToggleDiag: (key: string) => void = (key: string): void => {};

  private isDiagExpanded(key: string): boolean {
    return this.expanded.indexOf(key) >= 0;
  }

  private toggleDiag(key: string): void {
    this.onToggleDiag(key);
  }

  @Builder
  testChip(text: string, bg: Resource, border: Resource, fg: Resource) {
    Text(text)
      .fontSize(UiTokens.fsChip)
      .fontWeight(FontWeight.Medium)
      .fontColor(fg)
      .backgroundColor(bg)
      .border({ width: 1, radius: UiTokens.chipRadius, color: border })
      .padding({ left: 7, right: 7, top: 2, bottom: 2 })
      .margin({ left: 6 })
  }

  // 分步诊断详情（仅手动测试路径有数据；目标/步骤/环境锚点/时间来自插件侧 diag 字段）
  @Builder
  diagDetail(r: AtAddressTestResult) {
    Column() {
      Text(tf($r('app.string.at_settings_test_diag_target'), r.url))
        .fontSize(UiTokens.fsCaption)
        .fontFamily('HarmonyOS Sans Mono')
        .fontColor($r('app.color.text_primary_strong'))
      ForEach(r.diagSteps, (s: AtDiagStep): void => {
        Row() {
          Text(s.ok ? '✓' : '✗')
            .fontSize(UiTokens.fsCaption)
            .fontColor(s.ok ? $r('app.color.status_success') : $r('app.color.status_error'))
            .width(16)
          Text(`${s.name}  ${s.ms >= 0 ? `${s.ms}ms` : ''}`)
            .fontSize(UiTokens.fsCaption)
            .fontFamily('HarmonyOS Sans Mono')
            .fontColor($r('app.color.text_primary_strong'))
          Text(s.detail)
            .fontSize(UiTokens.fsCaption)
            .fontFamily('HarmonyOS Sans Mono')
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ left: 8 })
        }
        .width('100%')
        .padding({ top: 2, bottom: 2 })
      }, (s: AtDiagStep): string => `${s.name}|${s.ok}|${s.ms}|${s.detail}`)
      Text(tf($r('app.string.at_settings_test_diag_env'), r.diagEnv))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 4 })
      Text(tf($r('app.string.at_settings_test_diag_time'), r.diagAt))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 2 })
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .margin({ left: 12, bottom: 6 })
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(UiTokens.cardRadius)
  }

  build() {
    Column() {
      ForEach(this.rows, (r: AtAddressTestResult): void => {
        Column() {
          Row() {
            Text(r.url)
              .fontSize(UiTokens.fsCaption)
              .fontFamily('HarmonyOS Sans Mono')
              .fontColor($r('app.color.text_secondary'))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            // 插件 ConnRow 标签顺序：生效中（橙）在前、固定（蓝）在后
            if (rowIsActiveOf(r, this.eff)) {
              this.testChip(t($r('app.string.at_settings_test_active')),
                $r('app.color.tag_orange_bg'), $r('app.color.tag_orange_border'), $r('app.color.tag_orange_text'))
            }
            if (rowIsPinnedOf(r, this.pinned)) {
              this.testChip(t($r('app.string.at_settings_test_pinned')),
                $r('app.color.tag_blue_bg'), $r('app.color.tag_blue_border'), $r('app.color.tag_blue_text'))
            }
            Text(testRowTextOf(r))
              .fontSize(UiTokens.fsCaption)
              .fontColor(testRowColorOf(r))
              .margin({ left: 8 })
            if (r.diagSteps.length > 0) {
              Image(this.isDiagExpanded(this.keyPrefix + '|' + r.url)
                ? $r('app.media.chevron_down') : $r('app.media.chevron_right'))
                .width(14)
                .height(14)
                .fillColor($r('app.color.text_tertiary'))
                .margin({ left: 8 })
            }
          }
          .width('100%')
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .borderRadius(UiTokens.chipRadius)
          .backgroundColor(rowIsActiveOf(r, this.eff) ? $r('app.color.accent_faint_bg') : Color.Transparent)
          .onClick(() => {
            if (r.diagSteps.length > 0) {
              this.toggleDiag(this.keyPrefix + '|' + r.url);
            }
          })
          if (r.diagSteps.length > 0 && this.isDiagExpanded(this.keyPrefix + '|' + r.url)) {
            this.diagDetail(r)
          }
        }
        .width('100%')
      }, (r: AtAddressTestResult): string => `${r.url}|${r.ok}|${r.ms}`)
    }
    .width('100%')
  }
}

// 连通性测试结果（四族 + 应用横幅）
@Component
export struct SettingsTestResult {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop testRes: AtConnTest | null = null;
  @Prop expanded: string[] = [];
  onToggleDiag: (key: string) => void = (key: string): void => {};

  build() {
    if (this.testRes !== null) {
      Column() {
        Column() {
          Text(t($r('app.string.at_settings_matrix_title')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ bottom: 4 })
          SettingsTestRows({
            rows: this.testRes.matrix,
            eff: this.testRes.effectiveMatrix,
            pinned: this.testRes.pinnedMatrix,
            keyPrefix: 'matrix',
            expanded: this.expanded,
            onToggleDiag: (key: string): void => {
              this.onToggleDiag(key);
            }
          })
        }
        .width('100%')
        .margin({ bottom: 6 })

        Column() {
          Text(t($r('app.string.at_settings_ctrl_title')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ bottom: 4 })
          SettingsTestRows({
            rows: this.testRes.controller,
            eff: this.testRes.effectiveController,
            pinned: this.testRes.pinnedController,
            keyPrefix: 'controller',
            expanded: this.expanded,
            onToggleDiag: (key: string): void => {
              this.onToggleDiag(key);
            }
          })
        }
        .width('100%')
        .margin({ bottom: 6 })

        if (this.testRes.sglang.length > 0) {
          Column() {
            Text(t($r('app.string.at_settings_sglang_title')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ bottom: 4 })
            SettingsTestRows({
              rows: this.testRes.sglang,
              eff: '',
              pinned: '',
              keyPrefix: 'sglang',
              expanded: this.expanded,
              onToggleDiag: (key: string): void => {
                this.onToggleDiag(key);
              }
            })
          }
          .width('100%')
          .margin({ bottom: 6 })
        }
        if (this.testRes.gateway.length > 0) {
          Column() {
            Text(t($r('app.string.at_settings_gateway_title')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ bottom: 4 })
            SettingsTestRows({
              rows: this.testRes.gateway,
              eff: '',
              pinned: '',
              keyPrefix: 'gateway',
              expanded: this.expanded,
              onToggleDiag: (key: string): void => {
                this.onToggleDiag(key);
              }
            })
          }
          .width('100%')
          .margin({ bottom: 6 })
        }
        // 插件 connTest 横幅三态：applied+switched（accent 8%）/ applied 无变化（绿 8%）/ 未应用（灰 8%）
        if (this.testRes.applied && switchedTargetsText(this.testRes).length > 0) {
          Text(tf($r('app.string.at_settings_test_switched'), switchedTargetsText(this.testRes)))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_primary_strong'))
            .width('100%')
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .backgroundColor($r('app.color.accent_soft_bg'))
            .borderRadius(UiTokens.chipRadius)
            .margin({ top: 8 })
        } else if (this.testRes.applied) {
          Text(t($r('app.string.at_settings_test_applied_nochange')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_primary_strong'))
            .width('100%')
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .backgroundColor($r('app.color.ok_soft_bg'))
            .borderRadius(UiTokens.chipRadius)
            .margin({ top: 8 })
        } else {
          Text(t($r('app.string.at_settings_test_unapplied')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_primary_strong'))
            .width('100%')
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .backgroundColor($r('app.color.neutral_soft_bg'))
            .borderRadius(UiTokens.chipRadius)
            .margin({ top: 8 })
        }
      }
      .width('100%')
      .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: UiTokens.cardPad, bottom: UiTokens.cardPad })
      .backgroundColor($r('app.color.card_surface'))
      .borderRadius(UiTokens.cardRadius)
    }
  }
}
