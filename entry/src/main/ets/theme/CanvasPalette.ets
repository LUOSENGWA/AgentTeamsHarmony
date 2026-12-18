/**
 * Canvas 绘制用色板。
 *
 * 为什么单独一层：
 * 1) Canvas 2D 只接受颜色字符串（rgba(...) / #rrggbb），不能用 $r() 资源引用；
 * 2) 测量：深色模式下 `resourceManager.getColorSync()` 仍返回 base 限定符的值
 *    （页面 #0E0D0C，画布却拿到 #F1F3F5），本 SDK 的 getColorSync 也没有 colorMode 形参，
 *    因此画布侧不能依赖「按当前主题解析资源」这条路。
 *
 * 约定：画布用到的每个语义色都在这里定义浅/深两档，取值与
 * `resources/base|dark/element/color.json` 的同名 token 保持一致。
 * 新增画布颜色一律加在本文件，禁止在组件里直接写十六进制。
 */
export class CanvasPalette {
  /** 画布底色（对应 card_bg） */
  bg: string = '';
  /** 主文字（对应 text_primary_strong） */
  title: string = '';
  /** 次级文字（对应 text_secondary） */
  secondary: string = '';
  /** 依赖边（对应 text_tertiary，带透明度） */
  edge: string = '';
  /** 箭头（同 edge，稍不透明） */
  arrow: string = '';
  /** 就绪态青色（对应 wf_ready_cyan） */
  ready: string = '';
  /** 折叠徽标底（card_bg） */
  badgeBg: string = '';
  /** 折叠徽标描边（line） */
  badgeStroke: string = '';
}

/** 浅色档：取 resources/base/element/color.json 同名值 */
const LIGHT: CanvasPalette = (() => {
  const p: CanvasPalette = new CanvasPalette();
  p.bg = 'rgba(241,243,245,1)';          // card_bg #F1F3F5
  p.title = 'rgba(26,26,26,1)';          // text_primary_strong #1A1A1A
  p.secondary = 'rgba(102,102,102,1)';   // text_secondary #666666
  p.edge = 'rgba(153,153,153,0.55)';     // text_tertiary #999999 @0.55
  p.arrow = 'rgba(153,153,153,0.70)';
  p.ready = 'rgba(19,194,194,1)';        // wf_ready_cyan #13C2C2
  p.badgeBg = 'rgba(241,243,245,1)';
  p.badgeStroke = 'rgba(228,221,212,1)'; // line #E4DDD4
  return p;
})();

/** 深色档：取 resources/dark/element/color.json 同名值 */
const DARK: CanvasPalette = (() => {
  const p: CanvasPalette = new CanvasPalette();
  p.bg = 'rgba(38,38,38,1)';             // card_bg #262626
  p.title = 'rgba(250,250,250,1)';       // text_primary_strong #FAFAFA
  p.secondary = 'rgba(179,179,179,1)';   // text_secondary #B3B3B3
  p.edge = 'rgba(179,179,179,0.55)';
  p.arrow = 'rgba(179,179,179,0.70)';
  p.ready = 'rgba(19,194,194,1)';        // wf_ready_cyan 深浅同值
  p.badgeBg = 'rgba(38,38,38,1)';
  p.badgeStroke = 'rgba(55,51,46,1)';    // line #37332E
  return p;
})();

/** 取当前档位色板 */
export function canvasPalette(dark: boolean): CanvasPalette {
  return dark ? DARK : LIGHT;
}
