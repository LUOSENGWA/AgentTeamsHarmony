/*
 * 通知中心 · 待决策回答对话框（自 pages/NotificationCenterPage.ets 的
 * answerSheetBuilder / answerSheetContent / answerOptionRow / answerSheetActions 拆出；行为保持）。
 *
 * 形态与旧页逐字节同源：DialogFrame 壳（标题 = taskTitle || 回答）、题干/过期提示/选项单选或
 * 自由文本 + 补充说明 + 依据 + 内联错误；底部「取消 / 提交」。
 *
 * 状态归属（自持组件，口径同 AccountCenter / HumanFilesTrashPanel）：
 *   - 表单态（选项/自由文本/补充/依据/错误/busy）改由本组件 @State 持有（旧页是页面 @State）；
 *     输入即时回显与错误行由本组件自身重绘驱动，弹窗内容不依赖页面重建；
 *   - 页面壳只持 answerItem / 弹窗 id / 网关与前置预填（深链 prefill），并负责提交编排
 *     （answerAttention → markRead → 关框 → toast → 立即+3s 双补拉）；失败文案经 Promise 返回。
 *   - 选项行 @Builder 只接数据参数 (o)，选中/建议态经 this.* 读取（不按值传状态）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { DialogFrame } from '../DialogFrame';
import { AttentionItem, AttentionOption } from '../../services/AtAttention';

@Component
export struct NotifAnswerDialog {
  @Prop isDark: boolean = false;
  @Prop item: AttentionItem | null = null;
  // 深链快速回复回传文本（页面在打开前按题型落位：选项题→补充说明；自由题→回答框）
  prefillSupp: string = '';
  prefillFree: string = '';
  onClose: () => void = (): void => {};
  // 提交编排（页面壳）：返回 '' 表示成功（页面已关框/toast/补拉）；非空字符串 = 可读错误文案
  onSubmit: (item: AttentionItem, answer: string, supp: string, basis: string) => Promise<string> =
    (_item: AttentionItem, _answer: string, _supp: string, _basis: string): Promise<string> => Promise.resolve('');

  @State answerChoice: string = '';
  @State answerFree: string = '';
  @State answerSupp: string = '';
  @State answerBasis: string = '';
  @State answerBusy: boolean = false;
  @State answerError: string = '';

  aboutToAppear(): void {
    // 预填一次（等价旧页 openAnswerDialog 重置表单后由 consumeFocus 写回 prefill）
    this.answerSupp = this.prefillSupp;
    this.answerFree = this.prefillFree;
  }

  // 提交回答：选项题 = 选中 option id；自由题 = 文本（后端二次校验：选项 id 白名单 / ≤500）
  private async doSubmit(): Promise<void> {
    const item: AttentionItem | null = this.item;
    if (item === null || this.answerBusy) {
      return;
    }
    const answer: string = item.options.length > 0 ? this.answerChoice : this.answerFree.trim();
    if (answer.length === 0) {
      this.answerError = t($r('app.string.at_notify_attn_need_answer'));
      return;
    }
    this.answerBusy = true;
    this.answerError = '';
    try {
      const err: string = await this.onSubmit(item, answer, this.answerSupp.trim(), this.answerBasis.trim());
      if (err.length > 0) {
        // 400/409/502 可读反馈（本地插件 detail 原样展示；由页面壳 describeAtError 产出）
        this.answerError = err;
      }
    } catch (e) {
      this.answerError = e instanceof Error ? (e as Error).message : String(e);
    } finally {
      this.answerBusy = false;
    }
  }

  build() {
    DialogFrame({
      title: this.item !== null && this.item.taskTitle.length > 0
        ? this.item.taskTitle : t($r('app.string.at_notify_attn_answer')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.answerSheetContent();
      },
      actions: (): void => {
        this.answerSheetActions();
      }
    })
  }

  @Builder
  answerSheetContent() {
    if (this.item !== null) {
      Column() {
        if (this.item.question.length > 0) {
          Text(this.item.question)
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
            .width('100%')
            .maxLines(4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .wordBreak(WordBreak.BREAK_ALL)
        }
        if (this.item.expiresAt.length > 0) {
          Row() {
            Image($r('app.media.triangle_alert'))
              .width(12)
              .height(12)
              .fillColor($r('app.color.status_warning'))
            Text(tf($r('app.string.at_notify_attn_expires'), this.item.expiresAt))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.status_warning'))
              .margin({ left: 4 })
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
          .margin({ top: 8 })
          .alignItems(VerticalAlign.Center)
        }
        if (this.item.options.length > 0) {
          Text(t($r('app.string.at_notify_attn_select_hint')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ top: 12 })
          Column({ space: 8 }) {
            ForEach(this.item.options, (o: AttentionOption) => {
              this.answerOptionRow(o)
            }, (o: AttentionOption): string => o.id)
          }
          .width('100%')
          .margin({ top: 8 })
        } else {
          TextArea({
            text: this.answerFree,
            placeholder: t($r('app.string.at_notify_attn_free_hint'))
          })
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
            .placeholderFont({ size: UiTokens.fsBody })
            .placeholderColor($r('app.color.text_tertiary'))
            .height(96)
            .borderRadius(10)
            .backgroundColor($r('app.color.card_bg'))
            .margin({ top: 12 })
            .onChange((v: string): void => {
              this.answerFree = v;
            })
        }
        TextInput({
          text: this.answerSupp,
          placeholder: t($r('app.string.at_notify_attn_supp'))
        })
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .placeholderFont({ size: UiTokens.fsSecondary })
          .placeholderColor($r('app.color.text_tertiary'))
          .height(40)
          .borderRadius(10)
          .backgroundColor($r('app.color.card_bg'))
          .margin({ top: 10 })
          .onChange((v: string): void => {
            this.answerSupp = v;
          })
        TextInput({
          text: this.answerBasis,
          placeholder: t($r('app.string.at_notify_attn_basis'))
        })
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .placeholderFont({ size: UiTokens.fsSecondary })
          .placeholderColor($r('app.color.text_tertiary'))
          .height(40)
          .borderRadius(10)
          .backgroundColor($r('app.color.card_bg'))
          .margin({ top: 8 })
          .onChange((v: string): void => {
            this.answerBasis = v;
          })
        if (this.answerError.length > 0) {
          Text(this.answerError)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .width('100%')
            .margin({ top: 10 })
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .wordBreak(WordBreak.BREAK_ALL)
        }
      }
      .width('100%')
    }
  }

  // 选项行（单选 radio 形态；建议项带角标 —— 仅提示，不自动选中/提交）
  @Builder
  answerOptionRow(o: AttentionOption) {
    Row() {
      Circle()
        .width(16)
        .height(16)
        .fill(this.answerChoice === o.id ? accentColor(this.isDark) : Color.Transparent)
        .strokeWidth(1.5)
        .stroke(this.answerChoice === o.id ? accentColor(this.isDark) : $r('app.color.text_tertiary'))
      Text(o.label)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .margin({ left: 8 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (o.id.length > 0 && o.id === (this.item !== null ? this.item.suggested : '')) {
        Text(t($r('app.string.at_notify_attn_suggested')))
          .fontSize(UiTokens.fsChip)
          .fontColor(accentColor(this.isDark))
          .margin({ left: 8 })
      }
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .borderRadius(10)
    .backgroundColor($r('app.color.card_bg'))
    .onClick((): void => {
      this.answerChoice = o.id;
    })
  }

  @Builder
  answerSheetActions() {
    Row() {
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.common_cancel')))
          .fontColor($r('app.color.text_secondary'))
          .fontSize(UiTokens.fsBody)
      }
      .height(38)
      .padding({ left: 18, right: 18 })
      .borderRadius(10)
      .backgroundColor($r('app.color.card_bg'))
      .onClick((): void => {
        this.onClose();
      })
      Blank()
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.at_notify_attn_submit')))
          .fontColor(Color.White)
          .fontSize(UiTokens.fsBody)
      }
      .height(38)
      .padding({ left: 24, right: 24 })
      .borderRadius(10)
      .backgroundColor(this.answerBusy ? $r('app.color.card_bg') : accentColor(this.isDark))
      .enabled(!this.answerBusy)
      .onClick((): void => {
        void this.doSubmit();
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }
}
