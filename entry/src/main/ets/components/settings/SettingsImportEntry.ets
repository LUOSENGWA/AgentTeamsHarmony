/*
 * 「添加账号与服务器」页（pages/AccountAddPage.ets，路由 'accountadd'）·「导入配置（含凭据）」
 * 统一规格按钮（自 components/settings/SettingsBackupSections.ets「备份与恢复」组
 * 的导入行拆出（导入 = 拿备份文件来配置本设备，属配置输入域））。
 *
 * 本文件 = 导入入口（渲染于添加表单之前：从备份文件开始，或手动填写），导出域归
 * 「账号与服务器」页 SettingsExportSection。
 *
 * 定位：「导入配置（含凭据）」按钮置于添加表单之前（页顶横幅 / 读失败卡之后、
 * 表单 Column 之前）——「从备份文件开始，或手动填写」的替代通道。
 *
 * 与页面壳接口：
 *   - isDark：深色态（按钮 bg）；onOpenImport：回调页壳开导入弹窗
 *     （窗口级 ImportDialog 宿主 = 页壳 openImportSheet，本组件不持弹窗态）。
 */
import { t } from '../../services/I18n';
import { LongActionButton } from './LongActionButton';

@Component
export struct SettingsImportEntry {
  @Prop isDark: boolean = false;
  onOpenImport: () => void = (): void => {};

  build() {
    // 导入配置（含凭据）：长条按钮统一组件（页面级：与卡片同宽 / 42·10 / 按压点光源+弹性反馈）；
    // 点按 → 页壳 openImportSheet（导入弹窗宿主保持不动）
    LongActionButton({
      label: t($r('app.string.at_settings_import_btn')),
      isDark: this.isDark,
      onTap: (): void => {
        this.onOpenImport();
      }
    })
  }
}
