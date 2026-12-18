/*
 * 运行时升级 · 单 Worker 紧凑模式视图（自 components/RuntimeUpgradePanel.ets 的
 * singleRoot/singleHeader/singleStatusChip/singleBody 行为保持拆出）。
 *
 * 状态同步：全部状态经 @Prop 由组件壳（唯一 @State 事实源）传入；数据面动作（节点版本探测 /
 * 检查更新 / 确认升级）回调上抛，请求与确认框栅栏仍在壳。派生走 services/upgrade/upgradeCore +
 * upgradeText（当前版真值 / 目标版本 / 兼容性 / 禁用判定 / 禁用原因）。UI 行序与旧
 * SingleWorkerBody 1:1（① 名+运行时版本 ② L1 门 ③ 检查更新行 ④ 目标版本+兼容性 ⑤ 升级钮+禁用原因
 * ⑥ 作业卡）；非 qwenpaw 确定性只读提示同旧 singleRoot。
 */
import { t, tf } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { UpgradeJob } from '../../services/upgrade/upgradeCore';
import {
  canPickOf,
  compatAssessOf,
  selPrereleaseOf,
  singleCurrentOf,
  singleJobActiveOf,
  singleTargetOf,
  upgradeDisabledOf
} from '../../services/upgrade/upgradeCore';
import { upgradeDisabledReasonOf } from '../../services/upgrade/upgradeText';
import { uiMaterial } from '@kit.ArkUI';
import { VersionTablePicker } from '../VersionTablePicker';
import { UiTokens } from '../../theme/UiTokens';
import { accentBgColor, accentColor, titleColorOn } from '../../theme/Accent';
import { immersiveControl } from '../../theme/Immersive';
import { UpgradeJobCard } from './UpgradeJobCard';

@Component
export struct UpgradeSingleView {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop conn: AtConnection | null = null;
  @Prop isDark: boolean = false;
  @Prop workerName: string = '';
  @Prop runtime: string = '';
  @Prop sChecking: boolean = false;
  @Prop sChecked: boolean = false;
  @Prop sUnsupported: boolean = false;
  @Prop sCurrent: string = '';
  @Prop sLatest: string = '';
  @Prop sStatus: string = '';
  @Prop sCheckErr: string = '';
  @Prop sCheckRowErr: string = '';
  @Prop sTriggering: boolean = false;
  @Prop sNodeVer: string = '';
  @Prop sNodeVerErr: string = '';
  @Prop sL1Denied: boolean = false;
  @Prop sVersionSel: string = '';
  @Prop job: UpgradeJob | null = null;

  // 动作回调上抛（壳执行请求/确认/重查）
  onProbe: (refresh: boolean) => void = (_refresh: boolean): void => {};
  onCheck: () => void = (): void => {};
  onVersionChange: (v: string) => void = (_v: string): void => {};
  onConfirm: () => void = (): void => {};

  private nonQwenpaw(): boolean {
    return this.runtime.length > 0 && this.runtime !== 'qwenpaw';
  }

  // 当前版真值（nodeVer 优先，check-all 行 current 兜底）
  private current(): string {
    return singleCurrentOf(this.sNodeVer, this.sCurrent);
  }

  private canPick(): boolean {
    return canPickOf(this.sChecked, this.sUnsupported, this.sLatest);
  }

  private target(): string {
    return singleTargetOf(this.sVersionSel, this.sLatest);
  }

  private compatKind(): string {
    return compatAssessOf(this.target(), this.current()).kind;
  }

  private compatFrom(): string {
    return compatAssessOf(this.target(), this.current()).fromMajor.toString();
  }

  private compatTo(): string {
    return compatAssessOf(this.target(), this.current()).toMajor.toString();
  }

  private selPrerelease(): boolean {
    return selPrereleaseOf(this.sVersionSel);
  }

  private jobActive(): boolean {
    return singleJobActiveOf(this.job);
  }

  private disabled(): boolean {
    return upgradeDisabledOf(this.sTriggering, this.jobActive(), this.canPick(), this.sStatus, this.compatKind());
  }

  private disabledReason(): string {
    return upgradeDisabledReasonOf(this.sTriggering, this.jobActive(), this.canPick(), this.sStatus,
      this.sCheckRowErr);
  }

  // 检查钮禁用（L1 门或检查中；实底铁律：不用框架 enabled(false)，onClick 拦截）
  private checkBtnDisabled(): boolean {
    return this.sL1Denied || this.sChecking;
  }

  // 段头（插件段标题行：粗体标题 + ⓘ 说明 + 右侧刷新；插件 tooltip 文案移动端适配为固定三行 caption）
  @Builder
  singleHeader() {
    Column({ space: 4 }) {
      Row() {
        Text(t($r('app.string.at_upgrade_title')))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
        Text('ⓘ')
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 6 })
        Blank()
        // 刷新 = 绕过 10min 缓存重拨节点版本
        Button() {
          Image($r('app.media.refresh_cw'))
            .width(16)
            .height(16)
            .fillColor($r('app.color.text_secondary'))
            .draggable(false)
        }
        .type(ButtonType.Normal)
        .width(32)
        .height(32)
        .padding(0)
        .backgroundColor(Color.Transparent)
        .stateEffect(false)
        .onClick((): void => {
          this.onProbe(true);
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Text(t($r('app.string.at_upgrade_header_info')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
  }

  // 检查更新结果 chip（插件 Tag 同判：可升级红 / 已是最新绿 / 请求级失败黄；
  // 行级降级不出 chip——插件 unknown 态无 tag，原因进禁用原因行）
  @Builder
  singleStatusChip() {
    if (this.sStatus === 'available' && this.sLatest.length > 0) {
      Text(tf($r('app.string.at_upgrade_single_available'), this.sLatest))
        .fontSize(UiTokens.fsChip)
        .fontColor(Color.White)
        .backgroundColor($r('app.color.status_error'))
        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        .borderRadius(UiTokens.chipRadius)
    } else if (this.sStatus === 'latest') {
      Text(t($r('app.string.at_upgrade_single_latest')))
        .fontSize(UiTokens.fsChip)
        .fontColor(Color.White)
        .backgroundColor($r('app.color.status_success'))
        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        .borderRadius(UiTokens.chipRadius)
    } else if (this.sCheckErr.length > 0) {
      Text(this.sCheckErr)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.status_warning'))
        .backgroundColor($r('app.color.warning_bg'))
        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        .borderRadius(UiTokens.chipRadius)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .wordBreak(WordBreak.BREAK_ALL)
    }
  }

  // 单 worker 主体（qwenpaw；插件 SingleWorkerBody 行序 ①-⑥）：
  // ① 名+运行时版本 ② L1 门 ③ 检查更新行 ④ 目标版本+兼容性 ⑤ 升级钮+禁用原因 ⑥ 作业卡
  @Builder
  singleBody() {
    Column({ space: 10 }) {
      // ① worker 名 + 运行时版本（节点版本探测容器内测量；check-all current 兜底；探测失败 → 黄色 chip）
      Row({ space: 8 }) {
        Text(this.workerName)
          .fontSize(UiTokens.fsSecondary)
          .fontFamily('monospace')
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.current().length > 0) {
          Text(tf($r('app.string.at_upgrade_runtime_ver'), this.current()))
            .fontSize(UiTokens.fsChip)
            .fontFamily('monospace')
            .fontColor(accentColor(this.isDark))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor(accentBgColor(this.isDark))
        } else if (this.sNodeVerErr.length > 0) {
          Text(t($r('app.string.at_upgrade_probe_fail')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor($r('app.color.warning_bg'))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // ② L1 只读门（插件 l1Denied Alert warning；检查/升级同门禁用，不整体替换 body）
      if (this.sL1Denied) {
        Text(t($r('app.string.at_upgrade_no_token')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .backgroundColor($r('app.color.warning_bg'))
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .borderRadius(UiTokens.chipRadius)
          .width('100%')
      }

      // ③ 检查更新行（按钮 + 口径说明 + 结果 chip）
      Row({ space: 8 }) {
        Button(t(this.sChecking ? $r('app.string.at_upgrade_checking') : $r('app.string.at_upgrade_check')))
          .fontSize(UiTokens.fsSecondary)
          .height(38)
          .padding({ left: 16, right: 16 })
          .borderRadius(UiTokens.chipRadius)
          .backgroundColor(this.checkBtnDisabled() ? $r('app.color.card_surface') : accentColor(this.isDark))
          .fontColor(this.checkBtnDisabled() ? $r('app.color.text_tertiary') : titleColorOn(this.isDark))
          .systemMaterial(this.checkBtnDisabled() ? uiMaterial.Material.empty : immersiveControl())
          .stateEffect(false)
          .onClick((): void => {
            if (!this.checkBtnDisabled()) {
              this.onCheck();
            }
          })
        Text(t($r('app.string.at_upgrade_single_check_note')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        // 结果/错误 chip（插件 check 结果 Tag + checkErr Tag 同位；
        // 不支持升级面也走 checkErr 人话说明）
        if (this.sChecked) {
          this.singleStatusChip()
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // ④ 目标版本（检查出 latest 后显示；插件 antd.Select → 仓内 VersionTablePicker，同源/同默认/同 yanked 排除）
      if (this.canPick()) {
        Column({ space: 6 }) {
          VersionTablePicker({
            worker: this.workerName,
            value: this.sVersionSel,
            onChange: (v: string): void => {
              this.onVersionChange(v);
            },
            conn: this.conn,
            isDark: this.isDark
          })
          if (this.selPrerelease() || this.compatKind() === 'same') {
            Row({ space: 6 }) {
              if (this.selPrerelease()) {
                Text(t($r('app.string.at_upgrade_v_prerelease')))
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.text_secondary'))
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .borderRadius(UiTokens.chipRadius)
                  .backgroundColor($r('app.color.card_surface'))
              }
              if (this.compatKind() === 'same') {
                Text(t($r('app.string.at_upgrade_compat_same')))
                  .fontSize(UiTokens.fsChip)
                  .fontColor(Color.White)
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                  .borderRadius(UiTokens.chipRadius)
                  .backgroundColor($r('app.color.status_success'))
              }
            }
            .alignItems(VerticalAlign.Center)
          }
          if (this.compatKind() === 'downgrade') {
            Text(tf($r('app.string.at_upgrade_compat_downgrade'), this.target(), this.current()))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.status_error'))
              .backgroundColor($r('app.color.danger_bg'))
              .padding({ left: 10, right: 10, top: 8, bottom: 8 })
              .borderRadius(UiTokens.chipRadius)
              .width('100%')
          }
          if (this.compatKind() === 'cross-major') {
            Text(tf($r('app.string.at_upgrade_compat_cross'), this.compatFrom(), this.compatTo()))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.status_warning'))
              .backgroundColor($r('app.color.warning_bg'))
              .padding({ left: 10, right: 10, top: 8, bottom: 8 })
              .borderRadius(UiTokens.chipRadius)
              .width('100%')
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }

      // ⑤ 升级（danger 实底；实底铁律：不用框架 disabled/opacity，弱化态不透明混色表达，
      // 材质显式关掉；触发中 = 红底 + 转圈；禁用时按钮下给原因行）
      Button() {
        Row({ space: 6 }) {
          if (this.sTriggering) {
            LoadingProgress()
              .width(14)
              .height(14)
              .color(Color.White)
          }
          Text(t($r('app.string.at_upgrade_single_btn')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor(this.disabled() && !this.sTriggering ? $r('app.color.text_tertiary') : Color.White)
        }
        .alignItems(VerticalAlign.Center)
      }
      .type(ButtonType.Normal)
      .width('100%')
      .height(44)
      .borderRadius(UiTokens.chipRadius)
      .backgroundColor(this.disabled() && !this.sTriggering ? $r('app.color.card_surface') : $r('app.color.status_error'))
      .systemMaterial(uiMaterial.Material.empty)
      .stateEffect(false)
      .onClick((): void => {
        if (!this.disabled()) {
          this.onConfirm();
        }
      })
      if (this.disabled() && !this.sTriggering) {
        Text(this.disabledReason())
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 4 })
      }

      // ⑥ 作业跟踪卡（复用批量 jobCard：相位详情 / 终态 / 失败原因）
      if (this.job !== null) {
        UpgradeJobCard({ name: this.workerName, job: this.job })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    // 单 worker 模式根（弹窗形态：容器接管卡片外框与内 padding——WorkerEnvPanel sheet 同款约定，
    // 不自绘卡；内容顶锚紧排，DialogFrame Scroll 内滚动，不留空白）
    Column({ space: 10 }) {
      this.singleHeader()
      if (this.nonQwenpaw()) {
        // 非 qwenpaw 运行时 → 确定性只读提示（免拨号，插件 nonQwenpaw 同门）
        Row({ space: 8 }) {
          Text(this.workerName)
            .fontSize(UiTokens.fsSecondary)
            .fontFamily('monospace')
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.runtime)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor($r('app.color.card_surface'))
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        Text(t($r('app.string.at_upgrade_qwenpaw_only')))
          .fontSize(UiTokens.fsCaption)
          .fontColor(accentColor(this.isDark))
          .backgroundColor(accentBgColor(this.isDark))
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .borderRadius(UiTokens.chipRadius)
          .width('100%')
      } else {
        this.singleBody()
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .justifyContent(FlexAlign.Start)
  }
}
