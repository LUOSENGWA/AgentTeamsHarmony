/**
 * 组件层取宿主 Context 的统一出口，替代废弃的全局函数 getContext(this)。
 *
 * getContext(this) 自 API 12 起废弃，官方等价物是 UIContext.getHostContext()；
 * 后者返回 Context | undefined，可空。这里收口判空：undefined 时先打错误日志
 * 再抛出带上下文的错误，调用方沿用既有 try/catch 路径处理（调用点均为同步
 * 表达式位，替换后语义与取值时序不变）。
 */
import { UIContext } from '@kit.ArkUI';
import { Context } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const LOG_DOMAIN: number = 0xFF00;
const LOG_TAG: string = 'hostContext';


export function hostContext(ui: UIContext): Context {
  const ctx: Context | undefined = ui.getHostContext();
  if (ctx === undefined) {
    const msg: string = 'hostContext: UIContext.getHostContext() returned undefined';
    hilog.error(LOG_DOMAIN, LOG_TAG, '%{public}s', msg);
    throw new Error(msg);
  }
  return ctx;
}
