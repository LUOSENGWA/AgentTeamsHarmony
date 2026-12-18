/*
 * 个人文件文本编辑器（插件 TextEditorDialog 1:1，窗口级半模态，DialogFrame 外壳）。
 * 内容 = 文件名/大小副行 + 多行输入区 + ETag 行；底部 取消 / 保存。
 * 语义：
 *   - 正文与 ETag 由宿主在打开前读取（同响应的 ETag，stat/列表 entry 兜底）；
 *   - 保存带 If-Match：onSave 返回 'saved' 关框 / 'conflict' 弹「内容冲突」
 *     （覆盖保存 → onOverwrite；重新加载（丢弃本地）→ onClose 由宿主重开）/
 *     'failed' 保持打开；
 *   - 未保存修改关闭 → 「放弃未保存的修改？」二次确认；
 *   - 上限 1 MiB 由宿主判定（超限不打开编辑器）。
 */
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { UiTokens } from '../../theme/UiTokens';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { t } from '../../services/I18n';
import { DialogFrame } from '../DialogFrame';
import { showToast } from '../PromptUtil';

// 编辑区固定高（vp；容器 80% 窗口高内的可视主体）
const HF_EDITOR_H: number = 340;

@Component
export struct HumanFileEditorSheet {
  // 文件名（标题区副行）
  fileName: string = '';
  // 副行信息（如大小）
  meta: string = '';
  // 初始文本（打开时载入）
  initial: string = '';
  // ETag 展示（空 = 无 If-Match）
  etag: string = '';
  // 'saved' | 'conflict' | 'failed'
  onSave: (text: string) => Promise<string> = (_text: string): Promise<string> => Promise.resolve('saved');
  // 冲突时强制覆盖（不带 If-Match）
  onOverwrite: (text: string) => Promise<string> = (_text: string): Promise<string> => Promise.resolve('saved');
  onClose: () => void = (): void => {};
  @State private text: string = '';
  @State private baseline: string = '';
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
    this.baseline = this.initial;
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private dirty(): boolean {
    return this.text !== this.baseline;
  }

  private etagLine(): string {
    if (this.etag.length === 0) {
      return t($r('app.string.at_files_etag_none'));
    }
    return `ETag: ${this.etag.length > 16 ? `${this.etag.slice(0, 16)}…` : this.etag}`;
  }

  // 冲突二次选择：覆盖保存 / 重新加载（丢弃本地）
  private showConflict(): void {
    this.getUIContext().showAlertDialog({
      title: t($r('app.string.at_files_edit_conflict_title')),
      message: t($r('app.string.at_files_edit_conflict_msg')),
      autoCancel: true,
      buttons: [
        {
          value: t($r('app.string.at_files_edit_reload')),
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {
            // 丢弃本地修改：关闭本框，由宿主在下次打开时重新读取
            this.onClose();
          }
        },
        {
          value: t($r('app.string.at_files_edit_overwrite')),
          fontColor: $r('app.color.status_error'),
          action: (): void => {
            void this.forceSave();
          }
        }
      ]
    });
  }

  private async forceSave(): Promise<void> {
    if (this.saving) {
      return;
    }
    this.saving = true;
    try {
      const r: string = await this.onOverwrite(this.text);
      if (r === 'saved') {
        this.baseline = this.text;
        this.toast(t($r('app.string.common_saved')));
        this.onClose();
      }
    } catch (e) {
      this.toast(e instanceof Error ? (e as Error).message : String(e));
    } finally {
      this.saving = false;
    }
  }

  private async save(): Promise<void> {
    if (this.saving) {
      return;
    }
    this.saving = true;
    try {
      const r: string = await this.onSave(this.text);
      if (r === 'saved') {
        this.baseline = this.text;
        this.onClose();
      } else if (r === 'conflict') {
        this.showConflict();
      }
      // 'failed'：保持打开（错误文案由宿主 toast）
    } catch (e) {
      this.toast(e instanceof Error ? (e as Error).message : String(e));
    } finally {
      this.saving = false;
    }
  }

  private close(): void {
    if (this.saving) {
      return;
    }
    if (!this.dirty()) {
      this.onClose();
      return;
    }
    this.getUIContext().showAlertDialog({
      title: t($r('app.string.at_files_edit_dirty_title')),
      message: t($r('app.string.at_files_edit_dirty_msg')),
      autoCancel: true,
      buttons: [
        {
          value: t($r('app.string.at_files_edit_continue')),
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {
          }
        },
        {
          value: t($r('app.string.at_files_edit_discard')),
          fontColor: $r('app.color.status_error'),
          action: (): void => {
            this.onClose();
          }
        }
      ]
    });
  }

  @Builder
  editorBody() {
    Column() {
      Row({ space: 8 }) {
        Text(this.fileName)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.meta.length > 0) {
          Text(this.meta)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
        }
      }
      .width('100%')
      .margin({ bottom: 6 })
      .alignItems(VerticalAlign.Center)
      TextArea({ text: this.text, placeholder: '' })
        .width('100%')
        .height(HF_EDITOR_H)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(UiTokens.cardRadius)
        .padding(12)
        .maxLength(4294967295)
        .onChange((v: string): void => {
          this.text = v;
        })
      Text(this.etagLine())
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: 6 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  editorActions() {
    Row() {
      Button($r('app.string.common_cancel'))
        .layoutWeight(1)
        .height(46)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.btn_gray_text'))
        .backgroundColor(Color.Transparent)
        .onClick((): void => {
          this.close();
        })
      // 保存中降为不透明混色并在处理内实时拦截（不写 .enabled：禁用态会被构建固化）
      Button(this.saving ? t($r('app.string.common_saving')) : t($r('app.string.common_save')))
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
      title: t($r('app.string.at_files_editor_title')),
      onClose: (): void => {
        this.close();
      },
      content: (): void => {
        this.editorBody();
      },
      actions: (): void => {
        this.editorActions();
      }
    })
  }
}
