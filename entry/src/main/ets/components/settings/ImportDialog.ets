/*
 * 添加账号与服务器页（pages/AccountAddPage.ets）· 导入配置弹窗（自 pages/SettingsPage.ets
 * 原样移出）。
 *
 * 承载：窗口级对话框（openCustomDialog + moduleDialogOptions + SheetGate('accountadd.import')
 * + DialogFrame）；自持导入文本 / 导出密码 / 错误行 / importing。
 * v4 自包含信封无持久门、密码不落盘 → 导入必须输入导出时设置的同一密码（密码框恒渲染必填）。
 * 分档/文案/沙箱最近导出挑选纯逻辑在 services/settings/settingsBackup；落盘仍走
 * importFullConfig（路由解 v4 自包含信封；saveConnection 入 vault + 脱敏）。
 *
 * 与页面壳接口：
 *   - connOf：取当前连接（等价旧 this.formConn()：conn 为空用 emptyConnection 兜底）；
 *   - onClose：关闭窗口级对话框（页面壳持 dialogId）；onImported：导入成功后页面壳按旧顺序
 *     清表单脏标记/旧验证结果并 reloadConn(true)（整盘替换后回填与刷新）。
 * 读盘失败态也可从页面壳「读失败专卡」打开本弹窗（恢复路径），故本组件不依赖页面壳是否已加载配置。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { t, tf } from '../../services/I18n';
import { AtConnection, emptyConnection, validateConfigImportText } from '../../services/ConnectionStore';
import { AtHttpError, importFullConfig } from '../../services/AtConfig';
import { hostContext } from '../../services/HostContext';
import { showToast } from '../PromptUtil';
import { UiTokens } from '../../theme/UiTokens';
import { DialogFrame } from '../DialogFrame';
import { LongActionButton } from './LongActionButton';
import { readTextOrNull } from '../../services/db/AtomicFileStore';
import {
  ImportClassification,
  classifyImportText,
  importFailedText,
  latestExportNameOf,
} from '../../services/settings/settingsBackup';

@Component
export struct ImportDialog {
  connOf: () => AtConnection = (): AtConnection => emptyConnection();
  @Prop isDark: boolean = false;
  onClose: () => void = (): void => {};
  onImported: () => Promise<void> = (): Promise<void> => Promise.resolve();
  // 导入执行中镜像回写页面壳（旧 this.importing：断开动作的重入闸用）；不参与 UI 渲染
  onBusyChange: (busy: boolean) => void = (busy: boolean): void => {};

  @State importText: string = '';
  @State importMsg: string = '';
  @State importing: boolean = false;
  // 导入 sheet 导出密码输入（恒渲染必填——v4 自包含信封需导出时设置的同一密码）
  @State importPw: string = '';

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  // 导入 sheet 的「载入沙箱最近导出文件」：按文件名时间戳取最新一份导出
  private doLoadLatestExportFile(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    let names: string[] = [];
    try {
      names = fileIo.listFileSync(ctx.filesDir);
    } catch (e) {
      this.toast(t($r('app.string.at_import_sandbox_read_fail')));
      return;
    }
    const latest: string = latestExportNameOf(names);
    if (latest.length === 0) {
      this.toast(t($r('app.string.at_import_no_sandbox_export')));
      return;
    }
    const text: string | null = readTextOrNull(ctx.filesDir, latest);
    if (text === null) {
      this.toast(t($r('app.string.at_import_export_read_fail')));
      return;
    }
    this.importText = text;
    this.importMsg = '';
  }

  private async doImport(): Promise<void> {
    // 磁盘读失败时导入正是恢复路径（本地路由 bypassGuard 语义：先备份旧值再整盘替换）——
    // 不再以 connReadErr 为闸
    if (this.importing) {
      return;
    }
    const text: string = this.importText.trim();
    if (text.length === 0) {
      this.importMsg = t($r('app.string.at_settings_import_paste_first'));
      return;
    }
    // 密码必填（v4 自包含信封无持久门、密码不落盘——导入该文件必须输入导出时
    // 设置的同一密码；服务端侧对空密码也返回 400 at_impex_import_pw_missing）
    const pw: string = this.importPw;
    if (pw.length === 0) {
      this.importMsg = t($r('app.string.at_impex_import_pw_missing'));
      return;
    }
    await this.runImport(text, pw);
  }

  // 导入核心：按 envelope v 分派——
  //   v4 = 自包含加密信封（{v:4,alg,salt,iter,wrappedKey,iv,ct}，仅密文）→ 形状预校验后
  //        原样交本地路由解密（需导出密码；错密码/篡改 → 400）；
  //   bad-v4 = 信封形状错误 → 形状错误文案直接展示（零落盘）；
  //   old = 其余对象（v3/v2/v1 或裸配置）→ 旧版导出格式不再支持（可读错误，提示用新版 App 重导）；
  //   plain = 非对象 JSON / 解析失败 → validateConfigImportText 给可读错误。
  // v4 导入落盘经 saveConnection（凭据进 vault、wire 写 ***）。
  // 分档判定在 services/settings/settingsBackup.classifyImportText。
  private async runImport(text: string, pw: string): Promise<void> {
    const cls: ImportClassification = classifyImportText(text);
    if (cls.kind === 'bad-v4') {
      this.importMsg = tf($r('app.string.at_impex_shape_fail'), cls.shapeErr);
      return;
    }
    if (cls.kind === 'old') {
      // 旧版导出格式（v3/v2/v1/裸配置）：不再支持 → 零落盘，提示用新版 App 重新导出
      this.importMsg = t($r('app.string.at_impex_legacy_format'));
      return;
    }
    if (cls.kind === 'plain') {
      // 非 JSON / 非对象文本：走预校验给出可读错误
      const errs: string[] = validateConfigImportText(text);
      if (errs.length > 0) {
        this.importMsg = importFailedText(errs);
        return;
      }
    }
    // v4（自包含加密信封仅密文，内容无法预校验；形状已验）：路由用导出密码解包 CEK 并解密
    this.importing = true;
    this.onBusyChange(true);
    this.importMsg = '';
    try {
      const msg: string = await importFullConfig(this.connOf(), text, pw);
      this.importText = '';
      this.importPw = '';
      this.onClose();
      this.toast(msg);
      // 应用并刷新：saveConnection 已广播 CONN_STORE_EVENT，页面壳 onImported 置换 conn/cfg 并回填
      // 表单——本地 GET /config 零外发，杜绝「只写不刷」；整盘替换后旧表单编辑已作废 → 清脏标记，
      // 重载时强制以导入值全量回填；旧配置的验证结果/保存提示也不再成立，一并清掉。
      await this.onImported();
    } catch (e) {
      const he: AtHttpError | null = e instanceof AtHttpError ? e as AtHttpError : null;
      this.importMsg = he !== null && he.detail.length > 0
        ? he.detail
        : (e as Error).message;
    } finally {
      this.importing = false;
      this.onBusyChange(false);
    }
  }

  @Builder
  importBody() {
    Column() {
      Text(t($r('app.string.at_settings_import_hint')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ bottom: 12 })
        .wordBreak(WordBreak.BREAK_ALL)
      TextArea({ text: this.importText, placeholder: '' })
        .onChange((v: string): void => {
          this.importText = v;
        })
        .width('100%')
        .height(160)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.input_text'))
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(UiTokens.cardRadius)
        .padding(12)
      // 弹窗内长条按钮（弹窗类 → 沉浸光感材质；统一 42/10/内边距 12；与下方密码框间隔 10）
      LongActionButton({
        label: t($r('app.string.at_import_load_latest')),
        kind: 'secondary',
        isDark: this.isDark,
        inDialog: true,
        inset: false,
        marginTop: 10,
        marginBottom: 0,
        onTap: (): void => {
          this.doLoadLatestExportFile();
        }
      })
      // 导出密码：恒渲染必填——v4 自包含信封需导出时设置的同一密码（密码不落盘、
      // 无「已设置/未设置」状态，故无条件渲染）
      TextInput({ placeholder: t($r('app.string.at_import_pw_ph')), text: this.importPw })
        .type(InputType.Password)
        .onChange((v: string): void => {
          this.importPw = v;
        })
        .width('100%')
        .height(44)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.input_text'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(8)
        .padding({ left: 12, right: 12 })
        .margin({ top: 10 })
      if (this.importMsg.length > 0) {
        Text(this.importMsg)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .margin({ top: 8 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
    }
    .width('100%')
  }

  @Builder
  importActions() {
    // 弹窗 actions 区（DialogFrame 已给 12 顶距）：长条按钮统一组件 + 弹窗类沉浸材质
    LongActionButton({
      label: t($r('app.string.at_common_confirm')),
      busy: this.importing,
      isDark: this.isDark,
      inDialog: true,
      inset: false,
      marginTop: 0,
      marginBottom: 0,
      onTap: (): void => {
        this.doImport();
      }
    })
  }

  build() {
    DialogFrame({
      title: t($r('app.string.at_settings_import_title')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.importBody()
      },
      actions: (): void => {
        this.importActions()
      }
    })
  }
}
