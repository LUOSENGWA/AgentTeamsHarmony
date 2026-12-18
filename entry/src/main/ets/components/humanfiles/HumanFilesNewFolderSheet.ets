/*
 * 新建文件夹（插件 FilesToolbar 内联 Modal 1:1，窗口级半模态）。
 * 标题 / 提示 = 「在 {dir} 下新建」；输入文件夹名（单段），保存 → 宿主写
 * `{目标}/{name}/.keep`（控制器无 mkdir 端点，与插件同法）。
 */
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { UiTokens } from '../../theme/UiTokens';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { t, tf } from '../../services/I18n';
import { DialogFrame } from '../DialogFrame';
import { showToast } from '../PromptUtil';

@Component
export struct HumanFilesNewFolderSheet {
  // 目标目录展示标签（根 = 「我的文件」，其余带尾斜杠）
  targetLabel: string = '';
  onSave: (name: string) => Promise<boolean> = (_name: string): Promise<boolean> => Promise.resolve(true);
  onClose: () => void = (): void => {};
  @State private name: string = '';
  @State private saving: boolean = false;
  @State dark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private onAppColorMode(): void {
    this.dark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext =
      this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.dark = isDarkMode(ctx);
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private async save(): Promise<void> {
    if (this.saving) {
      return;
    }
    if (this.name.trim().length === 0) {
      this.toast(t($r('app.string.at_files_folder_name_required')));
      return;
    }
    this.saving = true;
    try {
      const ok: boolean = await this.onSave(this.name.trim());
      if (ok) {
        this.onClose();
      }
    } catch (e) {
      this.toast(e instanceof Error ? (e as Error).message : String(e));
    } finally {
      this.saving = false;
    }
  }

  @Builder
  body() {
    Column({ space: 8 }) {
      Text(tf($r('app.string.at_files_new_folder_title'), this.targetLabel))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      TextInput({ text: this.name, placeholder: t($r('app.string.at_files_folder_name_ph')) })
        .type(InputType.Normal)
        .width('100%')
        .height(48)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(UiTokens.cardRadius)
        .enterKeyType(EnterKeyType.Done)
        .enabled(!this.saving)
        .onSubmit((_enterKey: EnterKeyType): void => {
          void this.save();
        })
        .onChange((v: string): void => {
          this.name = v;
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  actions() {
    Row() {
      Button($r('app.string.common_cancel'))
        .layoutWeight(1)
        .height(46)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.btn_gray_text'))
        .backgroundColor(Color.Transparent)
        .onClick((): void => {
          this.onClose();
        })
      Button(this.saving ? t($r('app.string.common_saving')) : t($r('app.string.common_save')))
        .layoutWeight(1)
        .height(46)
        .margin({ left: 10 })
        .fontSize(UiTokens.fsBody)
        .fontColor(this.saving ? $r('app.color.btn_gray_text') : Color.White)
        .backgroundColor(this.saving ? $r('app.color.card_bg') : accentColor(this.dark))
        .enabled(!this.saving)
        .onClick((): void => {
          if (!this.saving) {
            void this.save();
          }
        })
    }
    .width('100%')
  }

  build() {
    DialogFrame({
      title: tf($r('app.string.at_files_new_folder_title'), this.targetLabel),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.body();
      },
      actions: (): void => {
        this.actions();
      }
    })
  }
}
