/*
 * 模型输入校验提示行（拆分自 TeamPage modelVerdictHint）：
 * verdict 三级着色（error 红 / warn 黄 / ok 绿）；
 * 留空 = 显式跟随集群默认（ok）不渲染；候选未定（gatewayLoaded=false）不渲染。
 * 建 Worker 卡与团队表单共用。
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { t } from '../../services/I18n';
import {
  ModelVerdict, validateModelValue, modelVerdictText
} from '../../services/ModelUnion';

@Component
export struct ModelVerdictHint {
  @Prop model: string = '';
  // 候选 = 模型并集平铺层（SGLang 在服 ∪ 在用 ∪ 网关 alias）
  candidates: string[] = [];
  @Prop gatewayLoaded: boolean = false;

  private verdictOf(): ModelVerdict {
    return validateModelValue(this.model, this.candidates);
  }

  private visible(): boolean {
    if (!this.gatewayLoaded) {
      return false;
    }
    const v: ModelVerdict = this.verdictOf();
    return !(v.level === 'ok' && this.model.trim().length === 0);
  }

  build() {
    if (this.visible()) {
      Text(modelVerdictText(this.verdictOf(), this.model, this.candidates))
        .fontSize(UiTokens.fsChip)
        .fontColor(this.verdictOf().level === 'error' ? $r('app.color.status_error')
          : this.verdictOf().level === 'warn' ? $r('app.color.status_warning')
            : $r('app.color.status_success'))
        .width('100%')
        .margin({ top: 4, bottom: 8 })
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
  }
}

// warn verdict（不在在服列表/无候选）→ 强写二次确认（Web doCreateWorker Modal.confirm 同款）
// 导出供 TeamFormSheet 复用
export function confirmModelWarn(uiContext: UIContext, isDark: boolean, verdictText: string,
  onOk: () => void): void {
  uiContext.showAlertDialog({
    title: t($r('app.string.at_model_warn_title')),
    message: verdictText,
    autoCancel: true,
    buttons: [
      {
        value: t($r('app.string.at_model_back_edit')),
        fontColor: $r('app.color.text_secondary'),
        action: (): void => {}
      },
      {
        value: t($r('app.string.at_model_force_write')),
        fontColor: accentColor(isDark),
        action: (): void => {
          onOk();
        }
      }
    ]
  });
}
