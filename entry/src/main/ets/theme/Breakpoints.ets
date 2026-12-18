/*
 * 响应式断点。宽度档位以官方 WidthBreakpoint 枚举（SDK 13+，getWindowWidthBreakpoint）
 * 为权威口径（窗口宽度 vp）：XS < 320 ≤ SM < 600 ≤ MD < 840 ≤ LG < 1440 ≤ XL；
 * 高度档位以官方 HeightBreakpoint 枚举（窗口高宽比 h/w）：SM < 0.8 ≤ MD < 1.2 ≤ LG。
 *
 * 大屏（平板 / PC）下把「手机里铺满整宽」的内容列约束到 CONTENT_MAX 并居中；
 * 标题栏工具条与主标题按同一偏移右移，与内容列左右对齐（否则大屏上搜索框铺满整屏、
 * 内容列却居中，两套左边界对不上）。列表 / 滚动容器仍保持全宽铺底：标题栏沉浸模糊
 * 需要内容能滚到标题栏之下，窗口两侧也要有页面底色托底。
 *
 * 窗口宽度由页面根节点 onAreaChange 实时读到（跟随窗口缩放，PC 上拖窗口同样生效），
 * 不用 mediaquery —— 同一个盒子既用于内容居中、也用于标题偏移，两边必然对齐。
 */

// —— 宽度档位（官方 WidthBreakpoint 阈值，vp）：每档取值 = 该档开区间上界 = 下一档下界 ——
// 官方 XS 档：窗口宽度 <320vp
export const BP_XS_MAX: number = 320;
// 官方 SM 档：320 ≤ w < 600vp
export const BP_SM_MAX: number = 600;
// 官方 MD 档：600 ≤ w < 840vp
export const BP_MD_MAX: number = 840;
// 官方 LG 档：840 ≤ w < 1440vp；w ≥ 1440vp 即官方 XL 档（不单设常量）
export const BP_LG_MAX: number = 1440;

// —— 兼容档常量（值与官方阈值同源，保留导出：大量调用点在用，不一次全改）——
// 横屏档断点（= 官方 MD 档下界，vp）：手机横屏 / 折叠半开起，重复布局升 2 列
export const BP_MD: number = 600;

// 大屏档断点（= 官方 LG 档下界，vp）：内容列限宽居中
export const BP_LG: number = 840;

// 2in1 / PC 档断点（= 官方 XL 档下界，vp）：重复布局升 3 列
export const BP_2IN1: number = 1440;

// 大屏内容列最大宽度（vp）：超出即居中，避免卡片/表单被拉到上千 vp 宽
export const CONTENT_MAX: number = 840;

// 大屏「主从两栏」内容最大宽度（vp）：与 CONTENT_MAX 的区别——CONTENT_MAX 服务单列
// 列表/详情页（内容自身定宽，夹窄只影响留白）；主从两栏（左列 320–480 + 右列详情
// layoutWeight 填余）共享宽度，按 840 夹时左列饱和 480、右列被压到 ~343vp，详情文本
// 溢出截断。取 1200 与仓内 ART_CONTENT_MAX_XL（ArtifactsPage.ets）双栏放宽先例同源。
export const CONTENT_MAX_DETAIL: number = 1200;

// 宽屏双栏断点（vp）：与 Web 前端的窄宽单一判据同源——WbViewportContext 的
// NARROW_MAX_W = 800（isNarrowLayout = w < 800，纯宽度无长宽比项），App 一律取 800，
// 保证「同一窗口宽度下 App 与 Web 的宽/窄判定一致」（平板竖屏 865vp / 手机横屏 809vp
// 都应进宽屏形态）。800 亦是双栏可用性下限：列表 160 + 详情 320 + 间隔仍有富余。
// 看板 / 工件树 / 技能格 / 知识库 / 运维卡的两列布局一律以它为准，勿再各自硬编码。
export const BP_2COL: number = 800;

// 页面尺寸上报：窗口变化时返回应写入的宽度（未变化则原值返回——赋值同值不触发刷新）
export function areaWidthOf(now: Area, cur: number): number {
  const w: number = typeof now.width === 'number' ? now.width as number : 0;
  return (w > 0 && Math.abs(w - cur) > 0.5) ? w : cur;
}

// 页面尺寸上报：窗口变化时返回应写入的高度（同 areaWidthOf 口径，服务半模态高度钳制）
export function areaHeightOf(now: Area, cur: number): number {
  const h: number = typeof now.height === 'number' ? now.height as number : 0;
  return (h > 0 && Math.abs(h - cur) > 0.5) ? h : cur;
}

// 大屏内容列宽度（官方缩进布局）：未到 lg 档退回 '100%'
export function wideClampW(pageW: number): Length {
  return pageW >= BP_LG ? CONTENT_MAX : '100%';
}

// 主从两栏内容列宽度：未到 lg 档退回 '100%'；到 lg 档取 min(窗口内容区, CONTENT_MAX_DETAIL)。
// hPad = 页面根左右 padding（onAreaChange 的 Area.width 含 padding，先扣再取 min，
// 否则 pageW ≥ BP_LG 时容器宽于父内容区、居中后两侧顶边）。
export function wideDetailClampW(pageW: number, hPad: number): Length {
  return pageW >= BP_LG ? Math.min(pageW - hPad * 2, CONTENT_MAX_DETAIL) : '100%';
}

// 重复布局列数（RESP-01 列数递增）：手机 1 / 手机横屏·平板 2 / 2in1·PC 3
export function listLanesOf(pageW: number): number {
  if (pageW >= BP_2IN1) {
    return 3;
  }
  if (pageW >= BP_MD) {
    return 2;
  }
  return 1;
}

// —— 高度档（官方 HeightBreakpoint，SDK 13+，getWindowHeightBreakpoint）——
// 口径 = 窗口高宽比 pageH/pageW：SM < 0.8（横屏/扁窗）≤ MD < 1.2（近正方）≤ LG（竖屏）
export type HeightClass = 'SM' | 'MD' | 'LG';

export function heightClassOf(pageW: number, pageH: number): HeightClass {
  const ratio: number = pageW > 0 ? pageH / pageW : 0;
  if (ratio < 0.8) {
    return 'SM';
  }
  if (ratio < 1.2) {
    return 'MD';
  }
  return 'LG';
}

// —— 设备形态（窗口形态判据，非物理设备判据）——
// 注意：这是「窗口形态」而非「物理设备」判定 —— PC 上把窗口缩小到平板宽度同样走
// tablet 档，这是正确的响应式语义（布局跟随窗口尺寸，而非设备型号）。
export type DeviceForm = 'phone' | 'foldable' | 'tablet' | 'pc';

/*
 * 判据（以官方宽度/高度档位组合，依据为各形态的典型窗口尺寸）：
 *   · w ≥ 1440vp（XL）                          → pc（2in1 / PC 窗口档）
 *   · SM/MD 宽（320≤w<840）且高宽比 <0.8（横屏） → foldable（折叠屏展开态或手机横屏）
 *   · MD/LG 宽（600≤w<1440）且高宽比 ≥0.8       → tablet
 *   · 其余窄窗（XS/SM 宽且高宽比 ≥0.8）          → phone（含 <320vp 窄横窗兜底）
 * 未覆盖的边角（如 LG 宽横屏 840≤w<1440 且 <0.8）按宽档归 tablet：窗口仍属宽形态，
 * 保持「宽窗口走宽布局」的响应式一致性。
 */
export function deviceFormOf(pageW: number, pageH: number): DeviceForm {
  const ratio: number = pageW > 0 ? pageH / pageW : 0;
  if (pageW >= BP_LG_MAX) {
    return 'pc';
  }
  if (ratio < 0.8 && pageW >= BP_XS_MAX && pageW < BP_MD_MAX) {
    return 'foldable';
  }
  if (pageW >= BP_SM_MAX) {
    return 'tablet';
  }
  return 'phone';
}
