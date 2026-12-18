/*
 * 主题色取色口径（工作台模块页共用）
 *
 * 内容区沉浸材质不生效（官方《沉浸光感常见问题》）→ 模块页的强调色一律取主题色：
 * 浅色模式 accent / 深色模式 accentDark（与底部页签、标题栏同一口径）。
 * 深浅判定取当前 UIAbility 配置（ConfigurationConstant.ColorMode）。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot } from './ThemeManager';

export function isDarkMode(ctx: common.UIAbilityContext): boolean {
  return ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
}

export function accentColor(dark: boolean): ResourceColor {
  const snap: ThemeSnapshot = ThemeManager.get().snapshot();
  return dark ? snap.accentDark : snap.accent;
}

export function accentBgColor(dark: boolean): ResourceColor {
  const snap: ThemeSnapshot = ThemeManager.get().snapshot();
  return dark ? snap.accentBgDark : snap.accentBg;
}

// 消息搜索命中高亮 mark 底（Web MessageSearch <mark>：accent 22% + 透明，0x38 ≈ 56/255 = 22%）
export function markBgColor(dark: boolean): ResourceColor {
  const snap: ThemeSnapshot = ThemeManager.get().snapshot();
  const hex: string = (dark ? snap.accentDark : snap.accent).replace('#', '').slice(-6).toUpperCase();
  return `#38${hex}`;
}

// 十六进制色转 int（#RRGGBB）
function hexToInt(hex: string): number {
  const h: string = hex.replace('#', '').slice(-6).toLowerCase();
  let r: number = 0;
  let g: number = 0;
  let b: number = 0;
  for (let i = 0; i < 6; i++) {
    const d: number = h.charCodeAt(i) - (h.charAt(i) <= '9' ? 48 : 87);
    if (i < 2) {
      r = r * 16 + d;
    } else if (i < 4) {
      g = g * 16 + d;
    } else {
      b = b * 16 + d;
    }
  }
  return (r << 16) | (g << 8) | b;
}

// 两十六进制色 alpha 混合（实底按钮弱化态用不透明混色——alpha 会被底衬影响发虚）
export function blendHex(front: string, back: string, ratio: number): string {
  const f: number = hexToInt(front);
  const b: number = hexToInt(back);
  const fr: number = (f >> 16) & 0xff;
  const fg: number = (f >> 8) & 0xff;
  const fb: number = f & 0xff;
  const br: number = (b >> 16) & 0xff;
  const bg: number = (b >> 8) & 0xff;
  const bb: number = b & 0xff;
  const r: number = Math.round(fr * ratio + br * (1 - ratio));
  const g: number = Math.round(fg * ratio + bg * (1 - ratio));
  const bl: number = Math.round(fb * ratio + bb * (1 - ratio));
  return '#' + ((1 << 24) | (r << 16) | (g << 8) | bl).toString(16).slice(1);
}


/**
 * 主题色底上的标题文字色：按 WCAG 相对亮度决定黑/白。
 *
 * 标题栏底色是主题色（浅色 accent / 深色 accentDark），固定白字在浅色主题下对比不足
 * （Ayu #c56a00、Everforest 深色 #a7c080）。这里直接吃深浅态，调用方不必自己拼十六进制。
 */
export function titleColorOn(dark: boolean): ResourceColor {
  // 深色模式：标题栏被 ADAPTIVE 材质压暗，测量黑字对比度仅 2.02 → 恒用白字
  if (dark) {
    return Color.White;
  }
  const snap: ThemeSnapshot = ThemeManager.get().snapshot();
  const hex: string = dark ? snap.accentDark : snap.accent;
  const rgb: number[] = hexToInt(hex) >= 0
    ? [ (hexToInt(hex) >> 16) & 0xff, (hexToInt(hex) >> 8) & 0xff, hexToInt(hex) & 0xff ]
    : [47, 125, 75];
  const lin = (v: number): number => {
    const c: number = v / 255;
    return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
  };
  const lum: number = 0.2126 * lin(rgb[0]) + 0.7152 * lin(rgb[1]) + 0.0722 * lin(rgb[2]);
  // 阈值取 0.10：主题绿(#2f7d4b, L≈0.16)、Ayu(#c56a00) 等都用黑字；
  // 只有接近纯黑的底色（L<0.10）才切白字
  return lum >= 0.10 ? Color.Black : Color.White;
}
