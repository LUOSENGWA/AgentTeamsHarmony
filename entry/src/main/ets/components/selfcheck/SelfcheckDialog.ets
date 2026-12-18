/*
 * 账号 · 自检对话框：把自检区收进统一对话框框架（DialogFrame）的
 * 窗口级对话框（「账号与服务器」页段③「运行自检」按钮打开 → openCustomDialog +
 * moduleDialogOptions + SheetGate('accounts.selfcheck')，见 pages/AccountCenterPage.ets）。
 *
 * 内容 = SelfcheckSection 原样（六档芯片选择 + 运行 + 结果卡 + 房间实连检查卡 +
 * 尾部档位说明；深浅色自持——SelfcheckSection aboutToAppear 读 colorMode + 订阅
 * ThemeManager，不依赖宿主传值）。自检是即时动作、无二次确认 → 不传 actions
 *（DialogFrame 底部按钮区整栏不渲染）。
 *
 * 与宿主接口：onClose 关窗口级对话框（宿主持 dialogId）。
 */
import { t } from '../../services/I18n';
import { DialogFrame } from '../DialogFrame';
import { SelfcheckSection } from './SelfcheckSection';

@Component
export struct SelfcheckDialog {
  onClose: () => void = (): void => {};

  @Builder
  body() {
    SelfcheckSection()
  }

  build() {
    DialogFrame({
      title: t($r('app.string.at_selfcheck_title')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.body()
      }
    })
  }
}
