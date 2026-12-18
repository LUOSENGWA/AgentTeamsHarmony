/*
 * 人类入伙表单（拆分自 TeamPage humanSheetBuilder/humanDefs/onHumanSave）：
 * FieldSheet 7 字段（名 / 显示名 / 邮箱 / 权限 select 3 档 / 可达团队 /
 * 可达 Worker / 备注）；createHuman 成功后 initialPassword 一次性展示
 * （复制 + 关闭）再关 sheet。表单定义与写路径内聚本组件。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { t } from '../../services/I18n';
import {
  HumanCreatePayload, createHuman
} from '../../services/AtTeam';
import { AtConnection } from '../../services/ConnectionStore';
import { FieldSheet, fieldDef, FieldDef } from '../FieldSheet';
import { showToast } from '../PromptUtil';
import { hostContext } from '../../services/HostContext';

@Component
export struct TeamHumanSheet {
  conn: AtConnection | null = null;
  onClose: () => void = (): void => {};
  // 保存成功后的页面级静默重取
  onSaved: () => void = (): void => {};

  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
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
  }

  aboutToDisappear(): void {
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private humanDefs(): FieldDef[] {
    const out: FieldDef[] = [];
    out.push(fieldDef('name', t($r('app.string.at_team_f_name')), 'text', true,
      'agent-a', t($r('app.string.at_team_name_invalid'))));
    out.push(fieldDef('displayName', t($r('app.string.at_team_f_display')), 'text', false, ''));
    out.push(fieldDef('email', t($r('app.string.at_team_f_email')), 'text', false, ''));
    // 产品仅 L1/L2：历史 L3 已下线，新建人员不再提供 L3 选项。
    out.push(fieldDef('permissionLevel', t($r('app.string.at_team_f_perm')), 'select', true, '', '', [
      t($r('app.string.at_team_f_perm1')), t($r('app.string.at_team_f_perm2'))
    ]));
    out.push(fieldDef('accessibleTeams', t($r('app.string.at_team_f_teams')), 'text', false, ''));
    out.push(fieldDef('accessibleWorkers', t($r('app.string.at_team_f_workers')), 'text', false, ''));
    out.push(fieldDef('note', t($r('app.string.at_team_f_note')), 'textarea', false, ''));
    return out;
  }

  private async onHumanSave(values: Record<string, Object>): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const name: string = typeof values['name'] === 'string' ? (values['name'] as string).trim() : '';
    if (name.length === 0 || name.indexOf('@') >= 0 || name.indexOf(':') >= 0 ||
      name.indexOf(' ') >= 0 || name.indexOf('　') >= 0) {
      throw new Error(t($r('app.string.at_team_name_invalid')));
    }
    const levelLabel: string = typeof values['permissionLevel'] === 'string'
      ? values['permissionLevel'] as string : '';
    const hp: HumanCreatePayload = new HumanCreatePayload();
    hp.name = name;
    hp.displayName = typeof values['displayName'] === 'string' ? values['displayName'] as string : '';
    hp.email = typeof values['email'] === 'string' ? values['email'] as string : '';
    // 产品仅 L1/L2：L1 管理员，其余（含历史 L3 文案的旧值）一律按 L2 团队成员。
    hp.permissionLevel = levelLabel.indexOf('L1') >= 0 ? 1 : 2;
    hp.accessibleTeams = typeof values['accessibleTeams'] === 'string'
      ? values['accessibleTeams'] as string : '';
    hp.accessibleWorkers = typeof values['accessibleWorkers'] === 'string'
      ? values['accessibleWorkers'] as string : '';
    hp.note = typeof values['note'] === 'string' ? values['note'] as string : '';
    const result = await createHuman(c, hp);
    this.toast(t($r('app.string.at_team_onboarded')));
    if (result.initialPassword.length > 0) {
      // 初始密码只显示一次（关掉就查不到了）
      this.getUIContext().showAlertDialog({
        message: `${t($r('app.string.at_team_initial_password'))}\n${result.initialPassword}`,
        autoCancel: true,
        buttons: [
          {
            value: t($r('app.string.common_cancel')),
            fontColor: $r('app.color.text_secondary'),
            action: (): void => {}
          },
          {
            value: t($r('app.string.common_copy')),
            fontColor: accentColor(this.isDark),
            action: (): void => {
              this.copyText(result.initialPassword);
            }
          }
        ]
      });
    }
    this.onSaved();
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private copyText(text: string): void {
    try {
      const unit: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(unit);
      this.toast(t($r('app.string.at_team_copied')));
    } catch (e) {
      this.toast(t($r('app.string.at_team_copy_fail')));
    }
  }

  build() {
    FieldSheet({
      title: t($r('app.string.at_team_onboard')),
      defs: this.humanDefs(),
      onSave: (values: Record<string, Object>): Promise<void> => this.onHumanSave(values),
      onClose: (): void => { this.onClose(); }
    })
  }
}
