/*
 * 运行时升级 · 批量模式视图（自 components/RuntimeUpgradePanel.ets 的 batchRoot +
 * statusChip/workerRow/groupHeader 行为保持拆出）。
 *
 * 状态同步：全部状态经 @Prop 由组件壳（唯一 @State 事实源）传入；勾选 / 整组全选 / 预检 /
 * 目标版本变更 / 批量触发 / 重查回调上抛，请求、四道门预检、确认框栅栏、作业轮询与汇总仍在壳。
 * 派生走 services/upgrade/upgradeCore + upgradeText（行态桶 / 行状态 chip / 组计数 / 门未过原因 /
 * 可勾选与禁用判定）。UI 结构、i18n 键与样式与旧 batchRoot 逐字节同源。
 */
import { t, tf } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { UpgradeCheckResult } from '../../services/AtUpgrade';
import {
  UpgradeJob,
  UpgradeRow,
  UpgradeTeamGroup,
  gateBlockedReasonOf,
  groupAllSelectedOf,
  groupSelectedCountOf,
  groupSelectableCountOf,
  groupUpgradeRows,
  jobNamesOf,
  jobOfMap,
  rowCurrentOf,
  rowEnabledOf
} from '../../services/upgrade/upgradeCore';
import { rowStatusColorOf, rowStatusKeyOf } from '../../services/upgrade/upgradeText';
import { VersionTablePicker } from '../VersionTablePicker';
import { UiTokens } from '../../theme/UiTokens';
import { accentBgColor, accentColor } from '../../theme/Accent';
import { UpgradeJobCard } from './UpgradeJobCard';

@Component
export struct UpgradeBatchView {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop conn: AtConnection | null = null;
  @Prop isDark: boolean = false;
  @Prop hasL1: boolean = false;
  @Prop checking: boolean = false;
  @Prop checked: boolean = false;
  @Prop unsupported: boolean = false;
  @Prop rows: UpgradeRow[] = [];
  @Prop latestAll: string = '';
  @Prop latestCached: boolean = false;
  @Prop checkErr: string = '';
  @Prop selected: string[] = [];
  @Prop targetVersion: string = '';
  @Prop gateChecking: boolean = false;
  @Prop gates: Record<string, UpgradeCheckResult> = {};
  @Prop gateNote: string = '';
  @Prop batchRunning: boolean = false;
  @Prop batchDone: boolean = false;
  @Prop okCount: number = 0;
  @Prop failLines: string[] = [];
  @Prop jobs: Record<string, UpgradeJob> = {};

  // 动作回调上抛（壳执行检查 / 预检 / 确认 / 选择簿记）
  onCheckAll: () => void = (): void => {};
  onPrecheck: () => void = (): void => {};
  onTargetChange: (v: string) => void = (_v: string): void => {};
  onConfirmAndBatch: () => void = (): void => {};
  onSetSelected: (name: string, on: boolean) => void = (_name: string, _on: boolean): void => {};
  onToggleGroup: (rows: UpgradeRow[], on: boolean) => void = (_rows: UpgradeRow[], _on: boolean): void => {};

  private isSelected(name: string): boolean {
    return this.selected.indexOf(name) >= 0;
  }

  private firstSelected(): string {
    return this.selected.length > 0 ? this.selected[0] : '';
  }

  private groups(): UpgradeTeamGroup[] {
    return groupUpgradeRows(this.rows);
  }

  @Builder
  statusChip(r: UpgradeRow) {
    Text(t(rowStatusKeyOf(r, this.latestAll)))
      .fontSize(10)
      .fontColor(Color.White)
      .backgroundColor(rowStatusColorOf(r, this.latestAll))
      .padding({ left: 4, right: 4, top: 1, bottom: 1 })
      .borderRadius(4)
      .margin({ left: 4 })
  }

  @Builder
  workerRow(r: UpgradeRow) {
    Row() {
      Checkbox()
        .select(this.isSelected(r.name))
        .selectedColor(accentColor(this.isDark))
        .enabled(rowEnabledOf(r, this.gates, this.batchRunning))
        .onChange((on: boolean): void => {
          this.onSetSelected(r.name, on);
        })
      Column() {
        Row() {
          Text(r.name)
            .fontSize(UiTokens.fsSecondary)
            .fontFamily('monospace')
            .fontWeight(this.isSelected(r.name) ? FontWeight.Bold : FontWeight.Medium)
            .fontColor(rowEnabledOf(r, this.gates, this.batchRunning) ? $r('app.color.text_primary_strong') : $r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          // 行内当前运行时版本（check-all 容器内测量 current）
          Text(rowCurrentOf(r))
            .fontSize(UiTokens.fsCaption)
            .fontFamily('monospace')
            .fontColor(rowCurrentOf(r).length > 1 ? $r('app.color.text_secondary') : $r('app.color.text_tertiary'))
            .margin({ left: 4 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          this.statusChip(r)
        }
        .width('100%')
        // 四道门未过 → 原因行（置灰不可选）
        if (gateBlockedReasonOf(this.gates, r.name).length > 0) {
          Text(gateBlockedReasonOf(this.gates, r.name))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_error'))
            .margin({ top: 2 })
            .width('100%')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 4 })
    }
    .width('100%')
    .padding({ left: 8, right: 8, top: 6, bottom: 6 })
    .borderRadius(UiTokens.chipRadius)
    .backgroundColor(this.isSelected(r.name) ? accentBgColor(this.isDark) : Color.Transparent)
    .onClick(() => {
      if (rowEnabledOf(r, this.gates, this.batchRunning)) {
        this.onSetSelected(r.name, !this.isSelected(r.name));
      }
    })
  }

  @Builder
  groupHeader(g: UpgradeTeamGroup) {
    Row() {
      // 团队全选（勾中组内全部可选项；无可选项时禁用）
      Checkbox()
        .select(groupAllSelectedOf(g, this.selected, this.gates, this.batchRunning))
        .selectedColor(accentColor(this.isDark))
        .enabled(groupSelectableCountOf(g, this.gates, this.batchRunning) > 0 && !this.batchRunning)
        .onChange((on: boolean): void => {
          this.onToggleGroup(g.rows, on);
        })
      Text(g.team.length > 0 ? g.team : t($r('app.string.at_upgrade_team_ungrouped')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .margin({ left: 8 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(tf($r('app.string.at_upgrade_team_count'), groupSelectedCountOf(g, this.selected),
        groupSelectableCountOf(g, this.gates, this.batchRunning)))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ left: 6 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ top: 12, bottom: 4 })
  }

  build() {
    Column() {
      // ── L1 门（无 Controller 管理员 token → 指引态，非红错） ──
      if (!this.hasL1) {
        Text(t($r('app.string.at_upgrade_no_token')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
          .padding({ left: 2, right: 2, top: 2, bottom: 4 })
      } else {
        // ── 检查更新 ──
        Row() {
          Button(t(this.checking ? $r('app.string.at_upgrade_checking') : $r('app.string.at_upgrade_check')))
            .fontSize(UiTokens.fsSecondary)
            .layoutWeight(1)
            .height(38)
            .borderRadius(UiTokens.chipRadius)
            .enabled(!this.checking)
            .onClick(() => { this.onCheckAll(); })
          if (this.checked && !this.unsupported && this.latestAll.length > 0) {
            Text(`${tf($r('app.string.at_upgrade_latest'), this.latestAll)}${this.latestCached ? t($r('app.string.at_upgrade_cached')) : ''}`)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ left: 8 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .width('100%')

        Text(t($r('app.string.at_upgrade_qwenpaw_only')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 6 })
          .width('100%')

        if (this.checkErr.length > 0) {
          Text(this.checkErr)
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.status_error'))
            .margin({ top: 8 })
            .width('100%')
        }
        if (this.unsupported) {
          Text(t($r('app.string.at_upgrade_unsupported')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 8 })
            .width('100%')
        }

        // ── 团队分组多选列表 ──
        if (this.checked && !this.unsupported && this.rows.length > 0) {
          Column() {
            ForEach(this.groups(), (g: UpgradeTeamGroup) => {
              Column() {
                this.groupHeader(g)
                ForEach(g.rows, (r: UpgradeRow) => {
                  this.workerRow(r)
                }, (r: UpgradeRow) => r.name)
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }, (g: UpgradeTeamGroup) => g.team.length > 0 ? g.team : '\u0000')
          }
          .width('100%')
          .margin({ top: 10 })
          .borderRadius(UiTokens.cardRadius)
          .backgroundColor($r('app.color.card_surface'))
          .padding({ left: 8, right: 8, top: 4, bottom: 8 })
        }
        if (this.checked && !this.unsupported && this.rows.length === 0 && this.checkErr.length === 0) {
          Text(t($r('app.string.at_upgrade_no_rows')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 10 })
        }

        // ── 目标版本 + 预检 + 批量触发（有选中时） ──
        if (this.selected.length > 0 && !this.batchRunning) {
          Column() {
            Row() {
              Text(tf($r('app.string.at_upgrade_batch_selected'), this.selected.length))
                .fontSize(UiTokens.fsSecondary)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.text_primary_strong'))
              Blank()
              Button(this.gateChecking ? t($r('app.string.at_upgrade_gate_checking')) : t($r('app.string.at_upgrade_gate_btn')))
                .fontSize(UiTokens.fsChip)
                .height(28)
                .padding({ left: 10, right: 10 })
                .borderRadius(UiTokens.chipRadius)
                .backgroundColor($r('app.color.card_surface'))
                .fontColor($r('app.color.text_secondary'))
                .enabled(!this.gateChecking && this.targetVersion.length > 0)
                .onClick(() => { this.onPrecheck(); })
            }
            .width('100%')
            .margin({ top: 12 })

            VersionTablePicker({
              worker: this.firstSelected(),
              value: this.targetVersion,
              onChange: (v: string): void => {
                this.onTargetChange(v);
              },
              conn: this.conn,
              isDark: this.isDark
            })
              .margin({ top: 8 })

            if (this.gateNote.length > 0) {
              Text(this.gateNote)
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_secondary'))
                .margin({ top: 4 })
                .width('100%')
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }

            Button(this.batchRunning ? t($r('app.string.at_upgrade_batch_running'))
              : tf($r('app.string.at_upgrade_batch_run'), this.selected.length))
              .fontSize(UiTokens.fsSecondary)
              .width('100%')
              .height(44)
              .borderRadius(UiTokens.chipRadius)
              .backgroundColor($r('app.color.danger_bg'))
              .fontColor(Color.White)
              .margin({ top: 10 })
              .enabled(this.targetVersion.length > 0 && !this.batchRunning)
              .onClick(() => { this.onConfirmAndBatch(); })
          }
          .width('100%')
        }

        // ── 批量作业卡（触发后 3s 轮询至全体终态） ──
        if (jobNamesOf(this.jobs).length > 0) {
          Column() {
            Text(tf($r('app.string.at_upgrade_batch_jobs'), jobNamesOf(this.jobs).length))
              .fontSize(UiTokens.fsSecondary)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary_strong'))
              .width('100%')
              .margin({ top: 12 })
            ForEach(jobNamesOf(this.jobs), (n: string) => {
              UpgradeJobCard({ name: n, job: jobOfMap(this.jobs, n) })
            }, (n: string) => n)
          }
          .width('100%')
        }

        // ── 批量汇总（成功 N / 失败 M + 失败原因列表） ──
        if (this.batchDone) {
          Column() {
            Text(tf($r('app.string.at_upgrade_batch_done'), this.okCount, this.failLines.length))
              .fontSize(UiTokens.fsSecondary)
              .fontWeight(FontWeight.Bold)
              .fontColor(this.failLines.length > 0 ? $r('app.color.status_warning') : $r('app.color.status_success'))
              .width('100%')
            ForEach(this.failLines, (line: string, idx: number) => {
              Text(line)
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.status_error'))
                .margin({ top: 2 })
                .width('100%')
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .wordBreak(WordBreak.BREAK_ALL)
            }, (line: string, idx: number) => `${idx}:${line.slice(0, 24)}`)
            if (this.okCount > 0) {
              Button(t($r('app.string.at_upgrade_batch_refresh')))
                .fontSize(UiTokens.fsChip)
                .height(30)
                .padding({ left: 12, right: 12 })
                .borderRadius(UiTokens.chipRadius)
                .backgroundColor($r('app.color.card_surface'))
                .fontColor($r('app.color.text_secondary'))
                .margin({ top: 8 })
                .onClick(() => { this.onCheckAll(); })
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 12, right: 12, top: 10, bottom: 10 })
          .borderRadius(UiTokens.cardRadius)
          .backgroundColor($r('app.color.card_surface'))
          .margin({ top: 10 })
        }
      }
    }
    .width('100%')
    .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: UiTokens.cardPad, bottom: UiTokens.cardPad })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_bg'))
  }
}
