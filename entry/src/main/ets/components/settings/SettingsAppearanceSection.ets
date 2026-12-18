/*
 * 设置页 · 外观分区（自 pages/SettingsPage.ets 原样移出）：
 *   - 主题色色板（6 预设，只读展示数据；选中态 = 当前预设生效中；选预设即时生效 + 持久化）；
 *   - 外观模式（跟随系统/浅色/深色）：持久化 + 应用全应用色模式。
 *
 * 状态归属：theme / appearanceMode / isDark 仍由设置页壳持有（标题栏、按钮强调色共用），
 * 本组件 @Prop 接收快照；切外观模式成功后经 onAppearanceApplied 回写壳（含 isDark 先行置位，
 * 与拆分前 doAppearanceMode 的「显式档立即置位」口径一致）。选预设无需回写壳（主题快照经
 * ThemeManager 订阅刷新 theme）。
 *
 * 注：本文件各分区为 @Component（@Prop 状态同步单位）。保留 aboutToAppear 生命周期入口（当前无本地
 * 初始化）：仅 @Prop 的组件会被 codelinter avoid-overusing-custom-component-check 建议改 @Builder，
 * 而本仓 @Builder 多参/按值传参曾导致整页不刷新（决策：分区用自定义组件 + 单地址槽仍 AddrSlotView）。
 */
import { common } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemePreset, themePresets } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { menuOptions } from '../../theme/MenuMaterial';
import { IosGroup } from '../IosList';
import { t } from '../../services/I18n';
import { hostContext } from '../../services/HostContext';
import { appearanceModeLabelText } from '../../services/settings/settingsText';

@Component
export struct SettingsAppearanceSection {
  aboutToAppear(): void {
    // 生命周期入口（当前无本地初始化）：本组件是 @Prop 状态同步单位，非无状态展示（见文件头）。
  }

  @Prop theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @Prop appearanceMode: string = 'system';
  @Prop isDark: boolean = false;
  onAppearanceApplied: (mode: string, dark: boolean) => void = (mode: string, dark: boolean): void => {};

  // 主题色板（6 预设，只读展示数据）
  private presets: ThemePreset[] = themePresets();

  // 色板选中态：当前预设生效中（有自定义主色或控制台同步主色时不高亮任何预设，诚实反映生效色）
  private isPresetActive(presetId: string): boolean {
    if (this.theme.customAccent.length > 0) {
      return false;
    }
    if (ThemeManager.get().isSyncEnabled()) {
      return false;
    }
    return this.theme.presetId === presetId;
  }

  // 选预设：即时生效（notify → 快照刷新）+ 持久化（重启保持）
  private doSelectPreset(presetId: string): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    void ThemeManager.get().selectPreset(presetId, ctx);
  }

  private appearanceModeLabel(): string {
    return appearanceModeLabelText(this.appearanceMode);
  }

  private appearanceMenu(): MenuElement[] {
    const out: MenuElement[] = [];
    const modes: string[] = ['system', 'light', 'dark'];
    const labels: Resource[] = [
      $r('app.string.at_settings_appearance_system'),
      $r('app.string.at_settings_appearance_light'),
      $r('app.string.at_settings_appearance_dark')
    ];
    for (let i = 0; i < modes.length; i++) {
      const m: string = modes[i];
      const lb: Resource = labels[i];
      out.push({
        value: t(lb),
        action: (): void => {
          this.doAppearanceMode(m);
        }
      });
    }
    return out;
  }

  // 切外观模式：持久化 + 应用全应用色模式；显式档下 isDark 立即按选择置位
  // （框架色配置更新是异步的，这里先行置位保证本页首帧主题色叠加正确）
  private doAppearanceMode(mode: string): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    void ThemeManager.get().setColorModePref(mode, ctx).then((ok: boolean): void => {
      if (!ok) {
        return;
      }
      if (mode === 'dark') {
        this.onAppearanceApplied(mode, true);
      } else if (mode === 'light') {
        this.onAppearanceApplied(mode, false);
      } else {
        this.onAppearanceApplied(mode, isDarkMode(ctx));
      }
    });
  }

  build() {
    // 外观（主题色色板 + 外观模式：跟随系统/深色/浅色）
    IosGroup({ title: t($r('app.string.at_settings_appearance_title')) }) {
      Column() {
        Row() {
          Text(t($r('app.string.at_settings_theme_color')))
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
          Row({ space: 10 }) {
            ForEach(this.presets, (p: ThemePreset): void => {
              Stack() {
                Circle()
                  .width(22)
                  .height(22)
                  .fill(p.accent)
                if (this.isPresetActive(p.id)) {
                  Circle()
                    .width(22)
                    .height(22)
                    .fill(Color.Transparent)
                    .stroke(accentColor(this.isDark))
                    .strokeWidth(2)
                }
              }
              .onClick((): void => {
                this.doSelectPreset(p.id);
              })
            }, (p: ThemePreset): string => p.id)
          }
          .margin({ left: 12 })
        }
        .width('100%')
        .constraintSize({ minHeight: 60 })
        .alignItems(VerticalAlign.Center)
        .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 10, bottom: 10 })
        .backgroundColor($r('app.color.card_surface'))
        Divider()
          .color($r('app.color.line'))
          .strokeWidth(0.5)
        // 外观模式（行结构同「地址模式」行：标签 + 尾部当前值 + 箭头 + bindMenu）
        Row() {
          Text(t($r('app.string.at_settings_appearance_mode')))
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
            .layoutWeight(1)
          Text(this.appearanceModeLabel())
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ right: 4 })
          Image($r('app.media.chevron_right'))
            .width(16)
            .height(16)
            .fillColor($r('app.color.text_tertiary'))
        }
        .width('100%')
        .constraintSize({ minHeight: 60 })
        .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 10, bottom: 10 })
        .backgroundColor($r('app.color.card_surface'))
        .bindMenu(this.appearanceMenu(), menuOptions())
      }
      .width('100%')
    }
  }
}
