/*
 * 菜单/弹层的系统材质（统一出口）
 *
 * 官方《组件适配沉浸光感》：菜单与弹层（弹窗类）组件/接口，systemMaterial 在**整个页面**均生效
 * （不像普通组件只限标题栏与 End 位置 TabBar）。故所有 bindMenu / bindContextMenu / bindPopup
 * 统一走这里，档位取 THIN + interactive（按下有光感反馈）；注意设了 systemMaterial 后不要再设
 * backgroundColor / borderColor / borderWidth / shadow —— 它们会被材质覆盖（官方口径）。
 *
 * 半模态（bindSheet）另有统一出口 components/SheetGate.moduleSheetOptions
 * （材质统一口径：跟随 QwenPaw 主题卡色，不设材质）。
 */
import { uiMaterial } from '@kit.ArkUI';

// 弹窗类（菜单/上下文菜单/弹层）共用档位：THIN + interactive
function dialogMaterial(): uiMaterial.ImmersiveMaterial {
  return new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN,
    interactive: true
  });
}

export function menuOptions(): MenuOptions {
  return { systemMaterial: dialogMaterial() };
}

// bindContextMenu（长按/右键）同材质同档位；enableArrow 指向按压点。
// 未设 placement 时 bindContextMenu(8+) 菜单跟随点击（手指）位置弹出——官方《菜单控制》placement 条款。
export function contextMenuOptions(): ContextMenuOptions {
  return { enableArrow: true, systemMaterial: dialogMaterial() };
}

// bindPopup（自定义弹层）同属弹窗类：同样 THIN + interactive。
// CustomPopupOptions.systemMaterial API 26 起可用（本工程 targetSdk=26.0.0）；
// 圆角走缺省 20vp，已满足「系统材质+圆角」口径，不另覆写。
export function popupMaterial(): uiMaterial.ImmersiveMaterial {
  return dialogMaterial();
}
