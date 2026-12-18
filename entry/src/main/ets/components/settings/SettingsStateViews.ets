/*
 * 设置页 · 页面态视图（自 pages/SettingsPage.ets 原样移出）：
 *   - SettingsReadFailCard：读盘失败专卡（三态之一；导入恢复入口；门密码入口已删）；
 *   - SettingsLoadingCard：首帧 / 首轮配置读取占位；
 *   - SettingsLoadFailCard：配置读取失败 + 重试；
 *   - SettingsHealthBanner：配置文件损坏态横幅（defaults-fallback / restored-from-backup）。
 *
 * 纯展示：状态值经 @Prop 由页面壳传入，动作经回调上抛（重试 / 导入），
 * 不改页面壳 @State 归属与生命周期。
 *
 * 注：本文件各分区为 @Component（@Prop 状态同步单位）。保留 aboutToAppear 生命周期入口（当前无本地
 * 初始化）：仅 @Prop 的组件会被 codelinter avoid-overusing-custom-component-check 建议改 @Builder，
 * 而本仓 @Builder 多参/按值传参曾导致整页不刷新（决策：分区用自定义组件 + 单地址槽仍 AddrSlotView）。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { LongActionButton } from './LongActionButton';

// 读失败专卡（三态之一）：磁盘有配置但读不到 —— 不得渲染空表单（保存会拿默认值盖真数据）。
// 导入是官方恢复路径（本地路由 bypassGuard：先备份再整盘替换）——这张卡必须能进导入，
// 否则「可用导入强制恢复」只是文案（导入需要导出时设置的密码，在导入弹窗内输入，
// 无持久门可设置）。
@Component
export struct SettingsReadFailCard {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop connReadErr: string = '';
  @Prop isDark: boolean = false;
  onRetry: () => void = (): void => {};
  onImport: () => void = (): void => {};

  build() {
    Column({ space: 12 }) {
      Text(t($r('app.string.at_settings_read_fail')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.status_error'))
      Text(this.connReadErr)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
      // 长条按钮统一组件（页面级：与卡片同宽；容器 space=12 已是统一外边距，按钮自身上下 0）
      LongActionButton({
        label: t($r('app.string.common_retry')),
        isDark: this.isDark,
        inset: false,
        marginTop: 0,
        marginBottom: 0,
        onTap: (): void => {
          this.onRetry();
        }
      })
      LongActionButton({
        label: t($r('app.string.at_settings_read_fail_import')),
        kind: 'secondary',
        isDark: this.isDark,
        inset: false,
        marginTop: 0,
        marginBottom: 0,
        onTap: (): void => {
          this.onImport();
        }
      })
    }
    .width('100%')
    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 80 })
    .justifyContent(FlexAlign.Center)
  }
}

// 首帧 / 首轮配置读取中：不渲染初始空表单（空表单可被误存成「清空配置」）。
// 已成功读过一次后的后台刷新（保存广播触发）不显示占位——保留表单，避免闪空。
@Component
export struct SettingsLoadingCard {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  build() {
    Column({ space: 12 }) {
      LoadingProgress()
        .width(32)
        .height(32)
        .color($r('app.color.text_secondary'))
      Text(t($r('app.string.at_settings_loading_cfg')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 80 })
    .justifyContent(FlexAlign.Center)
  }
}

@Component
export struct SettingsLoadFailCard {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop isDark: boolean = false;
  onRetry: () => void = (): void => {};

  build() {
    Column({ space: 12 }) {
      Text(t($r('app.string.at_settings_load_fail')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.status_error'))
      LongActionButton({
        label: t($r('app.string.common_retry')),
        isDark: this.isDark,
        inset: false,
        marginTop: 0,
        marginBottom: 0,
        onTap: (): void => {
          this.onRetry();
        }
      })
    }
    .width('100%')
    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 80 })
    .justifyContent(FlexAlign.Center)
  }
}

// 配置文件损坏态横幅（defaults-fallback / restored-from-backup；插件 SettingsTabView 顶部警示卡）
@Component
export struct SettingsHealthBanner {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop healthState: string = '';

  build() {
    Column() {
      Text(this.healthState === 'defaults-fallback'
        ? t($r('app.string.at_settings_health_fallback'))
        : t($r('app.string.at_settings_health_restored')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.banner_danger_text'))
        .width('100%')
        .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 12, bottom: 12 })
    }
    .width('100%')
    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
    .margin({ bottom: 16 })
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.banner_danger_border'), radius: UiTokens.cardRadius })
  }
}
