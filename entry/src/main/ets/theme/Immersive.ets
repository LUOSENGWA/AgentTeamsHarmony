/*
 * 沉浸光感材质统一出口（THIN 档）。
 *
 * 官方《组件适配沉浸光感》：弹窗/菜单/半模态等弹窗类组件与 Slider/Toggle/Select
 * 在整页生效；普通内容组件仅在标题栏 / barPosition=End 的 TabBar 内生效。
 * 运行配置与模型配置都承载在 openCustomDialog（见 SheetGate.moduleDialogOptions），
 * 属弹窗类，故这里统一的 THIN / THIN+interactive 档位在面板内全部生效。
 *
 * 注意：设了 systemMaterial 后 backgroundColor / borderColor / borderWidth / shadow
 * 会被材质覆盖（官方口径）；调用点仍保留 backgroundColor 作为降级底色与深浅色兜底。
 */
import { uiMaterial } from '@kit.ArkUI';

// 面板/卡片：静态 THIN（无按压光感）
export function immersivePanel(): uiMaterial.ImmersiveMaterial {
  return new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN
  });
}

// 按钮/页签/分段：THIN + interactive（按下有光感反馈）
export function immersiveControl(): uiMaterial.ImmersiveMaterial {
  return new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN,
    interactive: true
  });
}

// 非弹窗类宿主（内容区内联卡片）不挂材质，避免 Material inactive 日志与无效开销
export function immersiveIf(active: boolean): uiMaterial.Material {
  return active ? immersivePanel() : uiMaterial.Material.empty;
}
