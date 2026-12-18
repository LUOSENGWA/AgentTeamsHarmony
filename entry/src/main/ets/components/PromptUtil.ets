/**
 * 共享提示出口 —— 跨文件同文 toast 收口（11 页面/组件各持一份同文 private toast）。
 * 组件内保留 3 行委托（this.getUIContext() 需要组件实例），统一实现在这里。
 */
import { UIContext } from '@kit.ArkUI';

export function showToast(ui: UIContext, msg: string): void {
  ui.getPromptAction().showToast({ message: msg });
}
