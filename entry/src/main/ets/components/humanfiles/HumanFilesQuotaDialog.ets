/*
 * 个人文件配额对话框（插件 files/QuotaEditDialog 1:1，窗口级半模态，DialogFrame 外壳）。
 * 插件起文件管理 / 人员管理共用同一份 QuotaEditDialog——本组件即其移植，
 * 文件页（HumanFilesOps）与人员详情「工作区容量」（ManageDialogs.openQuota）同享；
 * 表单 = 容量数值 + MB/GB 单位 + 文件数 + 实时换算 bytes。
 * 内容 = 已用 / 共（或 无限制）+ 进度条 + 编辑区（admin-only）+ 当前已用 +
 * footer（清除配额 / 取消 / 保存，对齐插件 footer 顺序）。
 * 十进制换算（1 MB = 1,000,000 bytes）——与插件 quotaEdit.ts 同口径。
 * 校验对齐插件 quotaFormValid：空或 ≥0 有限数；文件数还须整数（2.5 → 非法提示）。
 * 清除 = 先 showAlertDialog 二次确认（插件 Modal.confirm「清除配额？」同款）再 onClear。
 * 保存语义：onSave / onClear 返回 true = 关闭；抛错 = 保持打开
 * （toast 走 hfErrorText 统一映射，可再试）。
 */
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { UiTokens } from '../../theme/UiTokens';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { t, tf } from '../../services/I18n';
import { DialogFrame } from '../DialogFrame';
import { showToast } from '../PromptUtil';
import { HfQuota } from '../../services/AtHumanFilesModels';
import { hfErrorText } from '../../services/AtHumanFiles';
import {
  HfQuotaFormInit,
  hfQuotaBytesOf,
  hfQuotaExactText,
  hfQuotaFilesOf,
  hfQuotaFormInit,
  hfQuotaFormatValue,
  hfQuotaInputValue
} from './HumanFilesLogic';

@Component
export struct HumanFilesQuotaDialog {
  quota: HfQuota | null = null;
  // 设置控件可见性（admin-only；403 后宿主置 false 不再显示）
  canSet: boolean = true;
  onSave: (capacityText: string, unit: string, filesText: string) => Promise<boolean> =
    (_c: string, _u: string, _f: string): Promise<boolean> => Promise.resolve(true);
  onClear: () => Promise<boolean> = (): Promise<boolean> => Promise.resolve(true);
  onClose: () => void = (): void => {};
  @State private capacityText: string = '';
  @State private unit: string = 'MB';
  @State private filesText: string = '';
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
    const init: HfQuotaFormInit = hfQuotaFormInit(this.quota);
    this.capacityText = init.capacityText;
    this.unit = init.form.unit;
    this.filesText = init.filesText;
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private limited(): boolean {
    const q: HfQuota | null = this.quota;
    return q !== null && !q.unlimited;
  }

  private quotaLine(): string {
    const q: HfQuota | null = this.quota;
    if (q === null) {
      return '';
    }
    if (q.unlimited) {
      return tf($r('app.string.at_files_quota_used_unlimited'), hfQuotaFormatValue(q.usedBytes));
    }
    return tf($r('app.string.at_files_quota_used_of'),
      hfQuotaFormatValue(q.usedBytes), hfQuotaFormatValue(q.quotaBytes as number));
  }

  private percent(): number {
    const q: HfQuota | null = this.quota;
    if (q === null || q.quotaBytes === null || (q.quotaBytes as number) <= 0) {
      return 0;
    }
    const p: number = (q.usedBytes / (q.quotaBytes as number)) * 100;
    return p > 100 ? 100 : p;
  }

  private exactText(): string {
    const s: string = hfQuotaExactText(this.capacityText, this.unit);
    return s.length > 0 ? s : t($r('app.string.at_files_quota_hint'));
  }

  private filesHint(): string {
    const v: number = hfQuotaFilesOf(this.filesText);
    if (isNaN(v)) {
      return t($r('app.string.at_files_quota_hint'));
    }
    return tf($r('app.string.at_files_quota_files_n'), v);
  }

  private async save(): Promise<void> {
    if (this.saving) {
      return;
    }
    // 插件 quotaFormValid：空或 ≥0 有限数；文件数还须整数（hfQuotaFilesOf 会
    // 向下取整，取整前用 hfQuotaInputValue 判整——2.5 → 非法，与插件一致）
    const capOk: boolean = this.capacityText.trim().length === 0
      || !isNaN(hfQuotaBytesOf(this.capacityText, this.unit));
    let filesOk: boolean = this.filesText.trim().length === 0;
    if (!filesOk) {
      const fv: number = hfQuotaInputValue(this.filesText);
      filesOk = !isNaN(fv) && fv === Math.floor(fv);
    }
    if (!capOk || !filesOk) {
      this.toast(t($r('app.string.at_files_quota_invalid')));
      return;
    }
    this.saving = true;
    try {
      const ok: boolean = await this.onSave(this.capacityText, this.unit, this.filesText);
      if (ok) {
        this.onClose();
      }
    } catch (e) {
      this.toast(hfErrorText(e instanceof Error ? e : new Error(String(e))));
    } finally {
      this.saving = false;
    }
  }

  // 清除二次确认（插件 Modal.confirm「清除配额？/ 清除后该人员文件存储无限制。」
  // 同款；getUIContext().showAlertDialog 仓内先例 WorkerChannelsPanel.confirmConflict。
  // autoCancel=false——点外不关，必须显式选择，防 Promise 悬挂卡住 saving）
  private confirmClear(): Promise<boolean> {
    return new Promise<boolean>((resolve: (v: boolean) => void): void => {
      this.getUIContext().showAlertDialog({
        title: t($r('app.string.at_files_quota_clear_title')),
        message: t($r('app.string.at_files_quota_clear_msg')),
        autoCancel: false,
        buttons: [
          {
            value: t($r('app.string.common_cancel')),
            fontColor: $r('app.color.text_secondary'),
            action: (): void => {
              resolve(false);
            }
          },
          {
            value: t($r('app.string.at_files_quota_clear')),
            fontColor: accentColor(this.dark),
            action: (): void => {
              resolve(true);
            }
          }
        ]
      });
    });
  }

  private async clearQuota(): Promise<void> {
    if (this.saving) {
      return;
    }
    const confirmed: boolean = await this.confirmClear();
    if (!confirmed) {
      return;
    }
    this.saving = true;
    try {
      const ok: boolean = await this.onClear();
      if (ok) {
        this.onClose();
      }
    } catch (e) {
      this.toast(hfErrorText(e instanceof Error ? e : new Error(String(e))));
    } finally {
      this.saving = false;
    }
  }

  @Builder
  unitSelect() {
    Select([{ value: 'MB' }, { value: 'GB' }])
      .selected(this.unit === 'GB' ? 1 : 0)
      .value(this.unit)
      .width(92)
      .height(44)
      .font({ size: UiTokens.fsBody })
      .backgroundColor($r('app.color.sheet_card_bg'))
      .onSelect((index: number, _value?: string): void => {
        this.unit = index === 1 ? 'GB' : 'MB';
      })
  }

  @Builder
  quotaBody() {
    Column({ space: 12 }) {
      Text(this.quotaLine())
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
        .textAlign(TextAlign.Center)
      if (this.limited()) {
        Progress({ value: this.percent(), total: 100, type: ProgressType.Linear })
          .width('100%')
          .color(accentColor(this.dark))
          .backgroundColor($r('app.color.card_bg'))
      }
      if (this.canSet) {
        Divider().strokeWidth(1).color($r('app.color.line'))
        Text(t($r('app.string.at_files_quota_exact_title')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
        Row({ space: 8 }) {
          TextInput({ text: this.capacityText, placeholder: t($r('app.string.at_files_quota_capacity')) })
            .type(InputType.Normal)
            .height(44)
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
            .backgroundColor($r('app.color.sheet_card_bg'))
            .borderRadius(UiTokens.cardRadius)
            .layoutWeight(1)
            .onChange((v: string): void => {
              this.capacityText = v;
            })
          this.unitSelect()
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        Text(this.exactText())
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
        Row({ space: 8 }) {
          Text(t($r('app.string.at_files_quota_files')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .width(64)
          TextInput({ text: this.filesText, placeholder: t($r('app.string.at_files_quota_files')) })
            .type(InputType.Number)
            .height(44)
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
            .backgroundColor($r('app.color.sheet_card_bg'))
            .borderRadius(UiTokens.cardRadius)
            .layoutWeight(1)
            .onChange((v: string): void => {
              this.filesText = v;
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        Text(this.filesHint())
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
        if (this.quota !== null) {
          Text(tf($r('app.string.at_files_quota_current'),
            hfQuotaFormatValue((this.quota as HfQuota).usedBytes)))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        }
      }
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
  }

  @Builder
  quotaActions() {
    if (this.canSet) {
      // 插件 footer 顺序：[清除配额(danger small)] [spacer] [取消] [保存(primary)]
      Row({ space: 10 }) {
        // 清除配额（danger small；保存中在处理内拦截，不写 .enabled——禁用态会被构建固化）
        Text(t($r('app.string.at_files_quota_clear')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.status_error'))
          .padding({ left: 12, right: 12 })
          .height(40)
          .borderRadius(10)
          .backgroundColor($r('app.color.card_bg'))
          .border({ width: 1, color: $r('app.color.line'), radius: 10 })
          .onClick((): void => {
            if (!this.saving) {
              void this.clearQuota();
            }
          })
        Blank()
        Button($r('app.string.common_cancel'))
          .width(110)
          .height(46)
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.btn_gray_text'))
          .backgroundColor(Color.Transparent)
          .onClick((): void => {
            this.onClose();
          })
        Button(this.saving ? t($r('app.string.common_saving')) : t($r('app.string.common_save')))
          .width(110)
          .height(46)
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
    } else {
      Row() {
        Button($r('app.string.common_close'))
          .layoutWeight(1)
          .height(46)
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
          .backgroundColor($r('app.color.card_bg'))
          .onClick((): void => {
            this.onClose();
          })
      }
      .width('100%')
    }
  }

  build() {
    DialogFrame({
      // 插件 QuotaEditDialog title = 「编辑配额」（非「配额」）
      title: t($r('app.string.at_files_quota_edit')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.quotaBody();
      },
      actions: (): void => {
        this.quotaActions();
      }
    })
  }
}
