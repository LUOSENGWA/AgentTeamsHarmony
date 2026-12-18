// VersionTablePicker.ets —— 目标版本表选择（插件 frontend/src/components/VersionTablePicker.tsx 移植）
//
// PyPI ≤30 版本（后端已按 (upload_time, version) 倒排截断）；行内徽标：
//   最新（绿）/ 预发布（蓝）/ 已撤回（红）；yanked 行灰显；选中行高亮。
// 手机屏宽下 4 列 antd 表（版本/发布时间/大小/flags）压缩为双行卡：
//   行一 版本（mono）+ 徽标，行二 发布时间 · 体积（人读化）——数据无丢失。
// 首次展开懒加载（loaded 标记防重取），刷新按钮强制重取；自定义版本（高级）兜底。

import { t, tf } from '../services/I18n';
import { AtConnection } from '../services/ConnectionStore';
import { AtRequestError } from '../services/ConnectionService';
import { fetchUpgradeVersions, UpgradeVersionRow, fmtSize } from '../services/AtUpgrade';
import { UiTokens } from '../theme/UiTokens';
import { accentBgColor, accentColor } from '../theme/Accent';
import { ConfigurationConstant } from '@kit.AbilityKit';

const V_TABLE_H: number = 236;

@Component
export struct VersionTablePicker {
  worker: string = '';
  value: string = '';
  onChange: (v: string) => void = (v: string): void => {};
  conn: AtConnection | null = null;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  @State open: boolean = false;
  @State loading: boolean = false;
  @State loaded: boolean = false;
  @State rows: UpgradeVersionRow[] = [];
  @State latest: string = '';
  @State err: string = '';
  @State custom: string = '';
  private loadedWorker: string = '';

  private isKnown(v: string): boolean {
    const rows: UpgradeVersionRow[] = this.rows;
    for (const r of rows) {
      if (r.version === v) {
        return true;
      }
    }
    return false;
  }

  private async loadVersions(force: boolean): Promise<void> {
    const w: string = this.worker;
    if (this.conn === null || w.length === 0 || this.loading) {
      return;
    }
    if (!force && this.loaded && this.loadedWorker === w) {
      return;
    }
    const conn: AtConnection = this.conn;
    this.loading = true;
    this.err = '';
    try {
      const res = await fetchUpgradeVersions(conn, w);
      this.rows = res.versions;
      this.latest = res.latest;
      this.loaded = true;
      this.loadedWorker = w;
    } catch (e) {
      const err = e as Error;
      this.err = err instanceof AtRequestError ? err.message
        : (err.message.length > 0 ? err.message : t($r('app.string.at_upgrade_versions_load_fail')));
    } finally {
      this.loading = false;
    }
  }

  private toggleOpen(): void {
    this.open = !this.open;
    if (this.open) {
      void this.loadVersions(false);
    }
  }

  private pick(r: UpgradeVersionRow): void {
    // yanked（已撤回）版本不可选（插件 options 排除 yanked 同判）
    if (r.yanked) {
      return;
    }
    this.custom = '';
    this.onChange(r.version);
  }

  @Builder
  vBadge(label: string, colorRes: Resource) {
    Text(label)
      .fontSize(10)
      .fontColor(Color.White)
      .backgroundColor(colorRes)
      .padding({ left: 4, right: 4, top: 1, bottom: 1 })
      .borderRadius(4)
      .margin({ left: 4 })
  }

  @Builder
  versionRow(r: UpgradeVersionRow) {
    Row() {
      Column() {
        Row() {
          Image(this.value === r.version ? $r('app.media.circle_dot') : $r('app.media.circle'))
            .width(16).height(16)
            .fillColor(this.value === r.version ? $r('app.color.stat_running') : $r('app.color.text_tertiary'))
            .margin({ right: 6 })
          Text(r.version)
            .fontSize(UiTokens.fsCaption)
            .fontFamily('monospace')
            .fontWeight(this.value === r.version ? FontWeight.Bold : FontWeight.Normal)
            .fontColor(r.yanked ? $r('app.color.text_tertiary') : $r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (r.isLatest) {
            this.vBadge(t($r('app.string.at_upgrade_v_latest')), $r('app.color.status_success'))
          }
          if (r.prerelease) {
            this.vBadge(t($r('app.string.at_upgrade_v_prerelease')), $r('app.color.stat_running'))
          }
          if (r.yanked) {
            this.vBadge(t($r('app.string.at_upgrade_v_yanked')), $r('app.color.status_error'))
          }
        }
        .width('100%')
        Text(`${r.uploadTime} · ${fmtSize(r.size)}`)
          .fontSize(UiTokens.fsChip)
          .fontColor(r.yanked ? $r('app.color.text_tertiary') : $r('app.color.text_secondary'))
          .margin({ top: 2 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 8, right: 8, top: 6, bottom: 6 })
    .borderRadius(UiTokens.chipRadius)
    .backgroundColor(this.value === r.version ? accentBgColor(this.isDark) : Color.Transparent)
    .onClick(() => { this.pick(r); })
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Column() {
      // 目标版本行：标签 + 当前值（表内已知=蓝标；自定义带后缀）/ 未选择（建议 latest）
      Row() {
        Column() {
          Row() {
            Text(t($r('app.string.at_upgrade_target')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
            if (this.value.length > 0) {
              Row() {
                Text(this.value)
                  .fontSize(UiTokens.fsCaption)
                  .fontFamily('monospace')
                  .fontColor(accentColor(this.isDark))
                if (!this.isKnown(this.value)) {
                  Text(t($r('app.string.at_upgrade_custom')))
                    .fontSize(10)
                    .fontColor($r('app.color.text_tertiary'))
                    .margin({ left: 4 })
                }
              }
              .backgroundColor(accentBgColor(this.isDark))
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .borderRadius(UiTokens.chipRadius)
              .margin({ left: 6 })
            } else {
              Text(this.latest.length > 0
                ? tf($r('app.string.at_upgrade_not_selected'), this.latest)
                : t($r('app.string.at_upgrade_not_selected_none')))
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_tertiary'))
                .margin({ left: 6 })
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .width('100%')
          if (this.err.length > 0) {
            Text(this.err)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.status_warning'))
              .margin({ top: 2 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        if (this.open && this.loaded && this.rows.length > 0) {
          Button(t($r('app.string.common_refresh')))
            .fontSize(UiTokens.fsChip)
            .height(28)
            .padding({ left: 8, right: 8 })
            .backgroundColor($r('app.color.card_surface'))
            .fontColor($r('app.color.text_secondary'))
            .onClick(() => { void this.loadVersions(true); })
        }
        Button(this.open ? t($r('app.string.common_collapse')) : t($r('app.string.at_upgrade_table')))
          .fontSize(UiTokens.fsChip)
          .height(28)
          .padding({ left: 8, right: 8 })
          .backgroundColor($r('app.color.card_surface'))
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 6 })
          .onClick(() => { this.toggleOpen(); })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 版本表（展开后）
      if (this.open) {
        if (this.loading && this.rows.length === 0) {
          LoadingProgress()
            .width(22)
            .height(22)
            .margin({ top: 12, bottom: 12 })
        } else if (this.rows.length === 0) {
          Text(this.err.length > 0 ? this.err : t($r('app.string.at_upgrade_v_empty')))
            .fontSize(UiTokens.fsCaption)
            .fontColor(this.err.length > 0 ? $r('app.color.status_warning') : $r('app.color.text_tertiary'))
            .margin({ top: 12, bottom: 12 })
            .alignSelf(ItemAlign.Start)
        } else {
          List() {
            ForEach(this.rows, (r: UpgradeVersionRow) => {
              ListItem() {
                this.versionRow(r)
              }
            }, (r: UpgradeVersionRow) => r.version)
          }
          .height(V_TABLE_H)
          .width('100%')
          .margin({ top: 8 })
        }

        // 自定义版本（高级）
        Row() {
          Text(t($r('app.string.at_upgrade_v_custom_hint')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
          TextInput({ text: $$this.custom, placeholder: t($r('app.string.at_upgrade_v_custom_ph')) })
            .fontSize(UiTokens.fsCaption)
            .fontFamily('monospace')
            .width(130)
            .margin({ left: 8, right: 8 })
          Button(t($r('app.string.at_upgrade_v_custom_set')))
            .fontSize(UiTokens.fsChip)
            .height(28)
            .padding({ left: 10, right: 10 })
            .backgroundColor(this.custom.trim().length > 0 ? $r('app.color.stat_running') : $r('app.color.card_surface'))
            .fontColor($r('app.color.text_primary_strong'))
            .enabled(this.custom.trim().length > 0)
            .onClick(() => {
              const v: string = this.custom.trim();
              if (v.length > 0) {
                this.custom = '';
                this.onChange(v);
              }
            })
        }
        .width('100%')
        .margin({ top: 8 })
        .alignItems(VerticalAlign.Center)
      }
    }
    .width('100%')
  }
}
