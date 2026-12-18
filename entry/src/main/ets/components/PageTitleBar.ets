/*
 * 二级页（HdsNavDestination）系统标题栏通用选项（人员域二级页与开源许可页共用）。
 * 只返回 typed options 对象，不创建/不包裹 HdsNavDestination —— 页面 build() 根仍是 HdsNavDestination。
 * GRADIENT_BLUR + 主题色底 + 平台自适应材质；enableScrollEffect=false（只生效 originalStyle）。
 */
import {
  HdsNavigationTitleBarOptions,
  ScrollEffectType,
  BlurStrategy,
  hdsMaterial
} from '@kit.UIDesignKit';

export function pageTitleBar(accentBg: string, titleBuilder: () => void): HdsNavigationTitleBarOptions {
  const opts: HdsNavigationTitleBarOptions = {
    style: {
      scrollEffectOpts: {
        enableScrollEffect: false,
        scrollEffectType: ScrollEffectType.GRADIENT_BLUR
      },
      blurStrategy: BlurStrategy.ENABLE,
      originalStyle: {
        backgroundStyle: {
          blurRadius: 12.0,
          maskExtraHeight: 0.0,
          backgroundColor: accentBg
        }
      },
      systemMaterialEffect: {
        materialType: hdsMaterial.MaterialType.ADAPTIVE,
        materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
      },
      scrollEffectStyle: {
        backgroundStyle: {
          blurRadius: 12.0,
          backgroundColor: accentBg
        }
      }
    },
    content: {
      stackBuilder: titleBuilder
    },
    avoidLayoutSafeArea: false,
    enableComponentSafeArea: false
  };
  return opts;
}
