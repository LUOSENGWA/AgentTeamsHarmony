/*
 * 「账号与服务器」页（pages/AccountCenterPage.ets，路由 'accounts'）· 导出配置（含凭据）
 * + 落盘状态分区 + 自持导出弹窗（自 components/settings/SettingsBackupSections.ets
 * 拆出（导出 = 当前已配置
 * 部署的快照，属当前账号域；「添加账号与服务器」页还没填，无可导出））。
 *
 * 本文件 = 导出域（按钮 + sheet + 落盘状态），导入入口拆至 SettingsImportEntry（归「添加账号与服务器」页）。
 *
 * 「完整备份密码」分区随持久门（export_key.json）删除——改为**每次导出单独设密码**：
 * 导出弹窗内用户输入本次密码（≥8 位 + 二次确认）→ 本地路由生成自包含 v4 加密信封
 * （AES-256-GCM，salt/wrappedKey 在文件内，密码不落盘）→ 用户自行保存密文文件；导入该文件
 * 必须输入同一密码。
 *
 * 自持导出状态与动作：exportDone / exportPw /
 * exportPwConfirm / exportPwMsg / exportBusy / exportText / exportFilePath /
 * exportPwSecret / exportGate / exportDialogId；打开方式保持 openCustomDialog +
 * moduleDialogOptions(exportGate, wide, …) + DialogFrame 不变；导出加密仍走
 * exportFullConfig（v4 自包含信封）。
 * 沙箱导出文件命名与落盘在 services/settings/settingsBackup（行为与旧 writeExportFile 逐字节一致）。
 *
 * 与页面壳接口：
 *   - isDark：深色态（按钮 bg）；wide：宽屏居中形态（导出弹窗 moduleDialogOptions 参数）；
 *   - cfg：@Prop 状态（落盘状态三行数据源）；connOf：导出时取当前连接
 *     （「账号与服务器」页传已保存 conn 口径 = 该页 formConn()）。
 */
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { t } from '../../services/I18n';
import { AtConnection, connLabel, emptyConnection } from '../../services/ConnectionStore';
import { AtHttpError, AtWorkbenchConfig, exportFullConfig, formatEpochSeconds } from '../../services/AtConfig';
import { describeAtError } from '../../services/ConnectionService';
import { hostContext } from '../../services/HostContext';
import { EXPORT_PW_MIN_LEN } from '../../services/local/cfgExportGate';
import { showToast } from '../PromptUtil';
import { UiTokens } from '../../theme/UiTokens';
import { DialogFrame } from '../DialogFrame';
import { IosGroup, IosRow } from '../IosList';
import { LongActionButton } from './LongActionButton';
import { SheetGate, moduleDialogOptions } from '../SheetGate';
import { SheetDiag } from '../SheetDiag';
import { saveCachedFileWithPicker } from '../../services/MediaActions';
import { exportFileBaseNameOf, writeSandboxExportFile } from '../../services/settings/settingsBackup';

@Component
export struct SettingsExportSection {
  @Prop isDark: boolean = false;
  @Prop wide: boolean = false;
  @Prop cfg: AtWorkbenchConfig | null = null;
  connOf: () => AtConnection = (): AtConnection => emptyConnection();

  // 导出弹窗状态：输入本次密码（≥8 位 + 二次确认一致）才执行导出
  @State exportDone: boolean = false;
  @State exportPw: string = '';
  @State exportPwConfirm: string = '';
  @State exportPwMsg: string = '';
  @State exportBusy: boolean = false;
  @State exportText: string = '';
  // 导出文件落沙箱后的完整路径（空 = 写失败，降级剪贴板通道）
  @State exportFilePath: string = '';
  private exportGate: SheetGate = new SheetGate('settings.export');
  private exportDialogId: number = -1;
  // 本次导出的密码（仅内存、仅本次导出用；不落盘/不进日志/不进 @State 明文展示）
  private exportPwSecret: string = '';

  // 组件析构清理——页面 pop / 组件销毁时主动关闭仍开着的导出 sheet
  //（官方 aboutToDisappear 口径：closeExportSheet 同步、仅改普通字段 exportDialogId，
  // 不涉 @State 变更与 async，符合生命周期约束）
  aboutToDisappear(): void {
    this.closeExportSheet();
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private closeExportSheet(): void {
    if (this.exportDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.exportDialogId);
      this.exportDialogId = -1;
    }
  }

  private async doExport(): Promise<void> {
    if (this.exportBusy) {
      return;
    }
    // 无持久门——直接打开导出弹窗于「未导出」态：用户输入并确认本次密码后才执行导出
    this.exportPwSecret = '';
    this.exportDone = false;
    this.exportPw = '';
    this.exportPwConfirm = '';
    this.exportPwMsg = '';
    this.exportText = '';
    this.exportFilePath = '';
    try {
      const id: number = await this.getUIContext().getPromptAction().openCustomDialog(
        moduleDialogOptions(this.exportGate, this.wide, (): void => { this.exportSheetContent() })
      );
      this.exportDialogId = id;
      SheetDiag.log('dlg-opened', `settings.export id=${id}`);
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      SheetDiag.log('dlg-error:' + msg, 'settings.export');
      this.toast(t($r('app.string.at_settings_sheet_open_fail')));
    }
  }

  // 导出弹窗「导出」：本次密码（≥8 位）且二次确认一致 → 执行导出
  private doExportNow(): void {
    if (this.exportBusy) {
      return;
    }
    const pw: string = this.exportPw;
    if (pw.length < EXPORT_PW_MIN_LEN) {
      this.exportPwMsg = t($r('app.string.at_export_pw_too_short'));
      this.toast(t($r('app.string.at_export_pw_too_short')));
      return;
    }
    if (this.exportPwConfirm !== pw) {
      this.exportPwMsg = t($r('app.string.at_export_pw_mismatch'));
      this.toast(t($r('app.string.at_export_pw_mismatch')));
      return;
    }
    // 密码通过（仅内存、仅本次 v4 加密用，不落盘）：执行导出
    this.exportPwSecret = pw;
    this.exportDone = true;
    this.exportPwMsg = '';
    void this.runExport();
  }

  // 导出执行体（零服务端依赖：本地路由直读 ConnectionStore，
  // 从未保存过也导出当前空配置；磁盘读失败 → 路由 503 带专属文案，走 catch 可见反馈）
  private async runExport(): Promise<void> {
    this.exportBusy = true;
    this.exportFilePath = '';
    this.exportText = '';
    const pwSecret: string = this.exportPwSecret;
    this.exportPwSecret = '';
    try {
      // 本地路由用本次密码生成自包含 v4 加密信封（仅密文；不含明文凭据；密码不落盘）
      this.exportText = await exportFullConfig(this.connOf(), pwSecret);
      try {
        this.exportFilePath = this.writeExportFile(this.exportText);
        this.toast(t($r('app.string.at_backup_done_encrypted')));
      } catch (we) {
        // 沙箱写失败不阻塞展示：剪贴板复制通道仍可用
        this.toast(t($r('app.string.at_backup_done_sandbox_fail')));
      }
    } catch (e) {
      // 失败回滚：不关弹窗、不留在「已导出空结果」态——退回输密码步并展示原因，
      // 用户可以重试（关掉弹窗会让用户重找入口、重新输密码，且丢失错误上下文）。
      // 已输入的密码保留不清（方便直接重试）。
      const he: AtHttpError | null = e instanceof AtHttpError ? e as AtHttpError : null;
      const msg: string = he !== null && he.detail.length > 0
        ? he.detail : describeAtError(connLabel(this.connOf()), e as Error);
      this.exportDone = false;
      this.exportPwMsg = msg;
      this.toast(msg);
    } finally {
      this.exportBusy = false;
    }
  }

  // 导出 JSON 落应用沙箱 files 目录（命名/落盘在 settingsBackup.writeSandboxExportFile；
  // 安全边界 = 沙箱隔离本身：open 的 mode 是访问位，0600 无 API 可设；
  // 文件不经用户主动「另存到」不离开设备）。
  private writeExportFile(text: string): string {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    return writeSandboxExportFile(ctx, text, Date.now());
  }

  // 「另存到」：系统保存对话框选位置后拷贝（官方 picker 免权限声明）；取消 = false 静默
  private doSaveExportPicked(): void {
    if (this.exportFilePath.length === 0) {
      return;
    }
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    const name: string = exportFileBaseNameOf(this.exportFilePath);
    void saveCachedFileWithPicker(ctx, this.exportFilePath, name).then((saved: boolean): void => {
      if (saved) {
        this.toast(t($r('app.string.at_wfs_download_ok')));
      }
    }).catch((): void => {
      this.toast(t($r('app.string.at_backup_save_fail')));
    });
  }

  private async doCopyExport(): Promise<void> {
    try {
      const data: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.exportText);
      const board: pasteboard.SystemPasteboard = pasteboard.getSystemPasteboard();
      await board.setData(data);
      this.toast(t($r('app.string.at_settings_copy_ok')));
    } catch (e) {
      this.toast(t($r('app.string.at_settings_copy_fail')));
    }
  }

  @Builder
  exportSheetContent() {
    DialogFrame({
      title: t($r('app.string.at_settings_export_title')),
      onClose: (): void => {
        this.closeExportSheet();
      },
      content: (): void => {
        this.exportBody()
      },
      actions: (): void => {
        this.exportActions()
      }
    })
  }

  @Builder
  exportBody() {
    Column() {
      if (this.exportDone) {
        // ── 已导出：导出结果 ──
        Text(t($r('app.string.at_settings_export_hint')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 6 })
        Scroll() {
          Text(this.exportText)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .wordBreak(WordBreak.BREAK_ALL)
            .padding(12)
        }
        .width('100%')
        .height(180)
        .margin({ top: 6 })
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(UiTokens.cardRadius)
        .scrollBar(BarState.Auto)
        if (this.exportFilePath.length > 0) {
          Text(t($r('app.string.at_backup_file_sandbox_title')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: 12 })
          Text(this.exportFilePath)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ top: 2 })
            .wordBreak(WordBreak.BREAK_ALL)
          Text(t($r('app.string.at_backup_sandbox_note')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .margin({ top: 6 })
        }
      } else {
        // ── 未导出：设置本次导出密码（≥8 位 + 二次确认），点「导出」执行 ──
        Text(t($r('app.string.at_export_pw_hint')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 6, bottom: 12 })
          .wordBreak(WordBreak.BREAK_ALL)
        TextInput({ placeholder: t($r('app.string.at_export_pw_ph')), text: this.exportPw })
          .type(InputType.Password)
          .onChange((v: string): void => {
            this.exportPw = v;
          })
          .width('100%')
          .height(44)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.input_text'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(8)
          .padding({ left: 12, right: 12 })
        TextInput({ placeholder: t($r('app.string.at_export_pw_confirm_ph')), text: this.exportPwConfirm })
          .type(InputType.Password)
          .onChange((v: string): void => {
            this.exportPwConfirm = v;
          })
          .width('100%')
          .height(44)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.input_text'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(8)
          .padding({ left: 12, right: 12 })
          .margin({ top: 8 })
        if (this.exportPwMsg.length > 0) {
          Text(this.exportPwMsg)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .width('100%')
            .margin({ top: 8 })
            .wordBreak(WordBreak.BREAK_ALL)
        }
      }
    }
    .width('100%')
  }

  @Builder
  exportActions() {
    // 弹窗 actions 区（DialogFrame 已给 12 顶距）：长条按钮统一组件 + 弹窗类沉浸材质（THIN + interactive）
    if (this.exportDone) {
      Column() {
        LongActionButton({
          label: t($r('app.string.common_copy')),
          isDark: this.isDark,
          inDialog: true,
          inset: false,
          marginTop: 0,
          marginBottom: 12,
          onTap: (): void => {
            this.doCopyExport();
          }
        })
        if (this.exportFilePath.length > 0) {
          LongActionButton({
            label: t($r('app.string.at_backup_save_as')),
            kind: 'secondary',
            isDark: this.isDark,
            inDialog: true,
            inset: false,
            marginTop: 0,
            marginBottom: 12,
            onTap: (): void => {
              this.doSaveExportPicked();
            }
          })
        }
      }
      .width('100%')
    } else {
      LongActionButton({
        label: t($r('app.string.at_export_btn')),
        busyLabel: t($r('app.string.at_exporting')),
        busy: this.exportBusy,
        isDark: this.isDark,
        inDialog: true,
        inset: false,
        marginTop: 0,
        marginBottom: 0,
        onTap: (): void => {
          this.doExportNow();
        }
      })
    }
  }

  build() {
    // 导出域 = 统一规格「导出配置（含凭据）」按钮 + 落盘状态分区 + 自持导出
    // 弹窗（原 SettingsBackupSection「备份与恢复」组拆半：导入行归「添加账号与服务器」页
    // SettingsImportEntry；组标题键 at_settings_backup_title 随之零消费删除）。
    Column() {
      // 导出配置（含凭据）：长条按钮统一组件（页面级：与卡片同宽 / 42·10 / 按压点光源+弹性反馈）
      LongActionButton({
        label: t($r('app.string.at_settings_export_btn')),
        busyLabel: t($r('app.string.at_exporting')),
        busy: this.exportBusy,
        isDark: this.isDark,
        onTap: (): void => {
          this.doExport();
        }
      })

      // 落盘状态（写盘状态 = 当前配置生命周期域，跟导出同页；行内容与拆分前逐字一致）
      IosGroup({ title: t($r('app.string.at_settings_status_title')) }) {
        if (this.cfg !== null) {
          IosRow({
            showIcon: false,
            label: t($r('app.string.at_settings_saved_at')),
            trailing: this.cfg.savedAt > 0
              ? formatEpochSeconds(this.cfg.savedAt)
              : t($r('app.string.at_settings_not_saved'))
          })
          IosRow({
            showIcon: false,
            label: t($r('app.string.at_settings_health')),
            trailing: this.cfg.healthState
          })
          IosRow({
            showIcon: false,
            label: t($r('app.string.at_settings_health_path')),
            subtitle: this.cfg.healthPath,
            trailing: this.cfg.healthWritable
              ? t($r('app.string.at_settings_writable'))
              : t($r('app.string.at_settings_not_writable'))
          })
        }
      }
    }
    .width('100%')
  }
}
