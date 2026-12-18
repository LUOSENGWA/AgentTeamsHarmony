/*
 * 重命名 / 移动到…（插件 RenameMoveDialog 1:1，窗口级半模态，DialogFrame 外壳）。
 * - 重命名：初始值 = 当前名，单段新名；
 * - 移动到…：目标目录下拉（已加载目录）+ 手输相对路径 + 「只列出已加载目录」提示；
 * - >8 MiB 文件提示（读→写→删整文件较慢）；
 * - 保存语义：onSave(text) true = 关框；false = 用户取消覆盖（保持打开）；抛错 = 失败。
 */
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { UiTokens } from '../../theme/UiTokens';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { t } from '../../services/I18n';
import { DialogFrame } from '../DialogFrame';
import { showToast } from '../PromptUtil';

const HF_LARGE_FILE_BYTES: number = 8 * 1024 * 1024;

@Component
export struct HumanFileRenameSheet {
  // 'rename' | 'move'
  mode: string = 'rename';
  // 目标对象显示名（副行，如「目标：docs/a.md」由宿主拼）
  targetHint: string = '';
  // 初始值（重命名 = 当前名；移动 = 当前父目录）
  initial: string = '';
  // 移动目标候选（根 + 已加载子目录；重命名忽略）
  dirOptions: string[] = [];
  // >8 MiB 提示（文件大小）
  targetSize: number = 0;
  onSave: (text: string) => Promise<boolean> = (_text: string): Promise<boolean> => Promise.resolve(true);
  onClose: () => void = (): void => {};
  @State private text: string = '';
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
    this.text = this.initial;
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private title(): string {
    return this.mode === 'move'
      ? t($r('app.string.at_files_move_title'))
      : t($r('app.string.at_files_rename_title'));
  }

  private placeholder(): string {
    return this.mode === 'move'
      ? t($r('app.string.at_files_move_dir_manual_ph'))
      : t($r('app.string.at_files_name_ph'));
  }

  // 下拉值：手输可能不在候选里 → 下拉显示「根目录」占位
  private selectValue(): string {
    const hit: string = this.dirOptions.indexOf(this.text) >= 0 ? this.text : '';
    return hit.length === 0 ? t($r('app.string.at_files_root')) : hit;
  }

  private async save(): Promise<void> {
    if (this.saving) {
      return;
    }
    this.saving = true;
    try {
      const ok: boolean = await this.onSave(this.text);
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
  dirSelect() {
    Select(this.dirOptions.map((d: string): SelectOption => {
      const o: SelectOption = { value: d.length === 0 ? t($r('app.string.at_files_root')) : d };
      return o;
    }))
      .value(this.selectValue())
      .width('100%')
      .height(44)
      .font({ size: UiTokens.fsBody })
      .backgroundColor($r('app.color.sheet_card_bg'))
      .onSelect((index: number, _value?: string): void => {
        if (index >= 0 && index < this.dirOptions.length) {
          this.text = this.dirOptions[index];
        }
      })
  }

  @Builder
  nameBody() {
    Column({ space: 8 }) {
      if (this.targetHint.length > 0) {
        Text(this.targetHint)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      if (this.mode === 'move') {
        this.dirSelect()
      }
      TextInput({ text: this.text, placeholder: this.placeholder() })
        .type(InputType.Normal)
        .width('100%')
        .height(48)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(UiTokens.cardRadius)
        .enterKeyType(EnterKeyType.Done)
        .onSubmit((_enterKey: EnterKeyType): void => {
          void this.save();
        })
        .onChange((v: string): void => {
          this.text = v;
        })
      if (this.mode === 'move') {
        Text(t($r('app.string.at_files_move_dir_hint')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      }
      if (this.targetSize > HF_LARGE_FILE_BYTES) {
        Text(t($r('app.string.at_files_move_large_warn')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
          .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  nameActions() {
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
      // 保存中降为不透明混色并在处理内实时拦截（不写 .enabled：禁用态会被构建固化）
      Button(this.saving ? t($r('app.string.common_saving'))
        : t(this.mode === 'move' ? $r('app.string.at_files_action_move_do')
          : $r('app.string.at_files_action_rename')))
        .layoutWeight(1)
        .height(46)
        .margin({ left: 10 })
        .fontSize(UiTokens.fsBody)
        .fontColor(this.saving ? $r('app.color.btn_gray_text') : Color.White)
        .backgroundColor(this.saving ? $r('app.color.card_bg') : accentColor(this.dark))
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
      title: this.title(),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.nameBody();
      },
      actions: (): void => {
        this.nameActions();
      }
    })
  }
}
