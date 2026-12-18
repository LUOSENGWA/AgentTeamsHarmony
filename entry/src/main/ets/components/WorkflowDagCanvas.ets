/*
 * 工作流依赖图（DAG）画布 —— Canvas 2D 直绘（对齐 Web DagTopo 的交互 SVG 版，原生重绘）。
 * 内聚：视口画布 + 标题/统计行 + 工具条（−/+/适配/100%/只看未完成/全部展开）+ 就绪图例
 * + 外部依赖清单。
 *
 * 重构：
 *   - 手势：弃手写 onTouch 状态机，改 GestureGroup(Parallel) 标准组合（skill SCENE-02/03）：
 *     PinchGesture({fingers:2}) 双指捏合以捏合中心为锚（pan′ = C − (C − pan)·(z′/z)，
 *     增量式 k = z′/z 逐帧跟手，平移+缩放同时成立）、PanGesture({fingers:1}) 单指拖动
 *     （基线绝对计算 pan = base + event.offset，不累加 delta 无漂移；pinch 期间抑制，
 *     pinch 后的新 pan 手势起始时重取基线续拖）；
 *     TapGesture count:1/2 并行识别 + 280ms 计时器手动互斥（skill 认可的替代方案）：
 *     单击延迟 280ms 落节点命中，双击取消单击并 fitView。
 *   - 视口：固定高 max(320, 0.62×屏高 vp)、宽 100%；打开即 fitView =
 *     min((cw−48)/gw, (ch−48)/gh, 1) 居中（24vp padding）——图在视口内平移，
 *     页面永不横向溢出（clip 裁切 + 内部 pan）。
 *   - 缩放区间 0.3–2.5；重绘合并 ≤1 次/帧（postFrameCallback 调度）。
 *   - LOD：zoom < 0.6 只画状态色块 + 状态点（不画字/按钮，避免糊成一团）。
 *   - 节点两行：ID + 状态点 / 标题（measureText 省略）；右上角 −/+ 折叠钮
 *     （hasDownstream 时画）；折叠根右侧画「N 个下游任务」虚线徽标。
 *   - 点击优先级：徽标 > 折叠钮 > 节点（节点 → 任务详情半模态，由宿主出口）。
 *   - 鼠标：滚轮 = onAxisEvent 光标锚定缩放（与 pinch/按钮同一 zoom/pan
 *     状态机，0.3–2.5 钳制不变）；左键按下拖动 = onMouse 绝对基线平移（SDK 左键会转
 *     touch，既有 PanGesture 同口径并发写同一结果，无双算）；双击 → 既有
 *     TapGesture(count:2) fitView（左键转 touch 天然覆盖）。SDK 无 cursor API，
 *     grab/grabbing 以描边高亮替代（onHover 细高亮 / 按下粗高亮）。
 *
 * 变换自持：zoom/pan 用普通私有字段（非 @State）——手势帧级变化只命令式重绘，
 * 不触发 build 重跑（重跑会重绑手势树、打断进行中的手势）。
 * 颜色：Canvas 2D 只收颜色串，统一取 theme/CanvasPalette（浅/深两档，与 resources 对齐），
 *       不在本文件出现裸色值。
 */

import { display, LengthMetrics, FrameCallback, uiMaterial } from '@kit.ArkUI';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  DagLayout, DagEdge, DagNode, DagBadge, DagNodeColor, dagNodeColor, shortIdOf
} from '../services/AtWorkflow';
import { t, tf } from '../services/I18n';
import { UiTokens } from '../theme/UiTokens';
import { accentColor } from '../theme/Accent';
import { canvasPalette, CanvasPalette } from '../theme/CanvasPalette';

// 缩放区间 0.4–2.0（与 Web DagTopo 0.4–2.0 同区间；1 = 原始尺寸）
const ZOOM_MIN: number = 0.4;
const ZOOM_MAX: number = 2.0;
// fitView 边距（业界 24–32 取 24）
const FIT_PAD: number = 24;
// LOD 文字阈值：低于此 zoom 只画色块 + 状态点
const LOD_TEXT: number = 0.6;
// 节点右上角折叠钮（r8 圆、命中半径放宽到 10 便于点按）
const NODE_BTN_R: number = 8;
const NODE_BTN_HIT: number = 10;
// 单击/双击互斥窗口（skill：Exclusive 单双击约 300ms 延迟的 Parallel 手动等价）
const TAP_GAP_MS: number = 280;
// 拖动后点击抑制窗口 / 单击位移容差（vp）：手指拖动结束 280ms 内、或本次手势位移超 8vp 一律不算点击
const TAP_AFTER_DRAG_GUARD_MS: number = 280;
const TAP_SLOP: number = 8;
// 滚轮轴值（vp）→ 指数缩放系数：1 notch ≈ 40vp → e^0.2 ≈ 1.22×（地图类画布手感）
const AXIS_ZOOM_GAIN: number = 0.005;
// 轴值符号约定：滚轮向自己（向后/下拉）= 放大。
// 设备测量：该符号让滚轮「向自己」为放大（+1 时方向相反）
const AXIS_ZOOM_SIGN: number = -1;
// 折叠徽标命中区屏上最小尺寸（vp）：低 zoom 下命中盒在布局坐标外扩，保证 ≥24vp 可点
const BADGE_HIT_MIN: number = 24;
// 视口高兜底（display/px2vp 瞬态不可用时，约 0.62×667vp）
const VIEW_H_FALLBACK: number = 414;

// 下一帧前执行一次的重绘回调（postFrameCallback 收 FrameCallback 抽象类实例，
// 须具名继承；持回调函数避开对组件 struct 类型的引用）
class DagDrawFrameCallback extends FrameCallback {
  private onDraw: () => void;

  constructor(onDraw: () => void) {
    super();
    this.onDraw = onDraw;
  }

  onFrame(frameTimeInNano: number): void {
    this.onDraw();
  }

  onIdle(timeLeftInNano: number): void {
  }
}

@Component
export struct WorkflowDagCanvas {
  layout: DagLayout = new DagLayout();
  // 主题深浅档（canvas 文字/就绪色从 theme token 重解析；@Prop 同步宿主重传值）
  @Prop @Watch('onIsDarkChanged') isDark: boolean = false;
  // 布局签名（宿主格式 `${runId}:${数据修订}`）：runId 段变化 = 换项目 → fitView 复位；
  // 仅数据修订变化（轮询/折叠/过滤）→ 保留用户缩放平移，只重绘
  @Prop @Watch('onSigChange') sig: string = '';
  onNodeTap: (id: string) => void = (_id: string): void => {};
  onToggleCollapse: (id: string) => void = (_id: string): void => {};
  onExpandAll: () => void = (): void => {};
  // 鼠标是否悬停在画布上（宿主据此禁用外层页面滚动，保证滚轮只缩放）
  onHoverChange: (inside: boolean) => void = (_inside: boolean): void => {};

  // ---- 变换自持（普通字段：手势帧级变化走命令式重绘，不触发 build 重绑手势） ----
  private zoom: number = 1;
  private panX: number = 0;
  private panY: number = 0;
  // 用户手动变换过（pinch/按钮）→ 换项目前 auto-fit 不再覆盖
  private userZoomed: boolean = false;
  // 视口测量宽（vp）
  private viewW: number = 0;
  // Canvas 出生门控（@State：翻 true 触发 build 重绑，Canvas 以非零宽 surface 出生）
  @State canvasReady: boolean = false;
  // 固定视口高（vp）：max(320, 0.62×屏高)，onReady 后测量
  // 视口高（@State：展开/收起要改高度 → 必须触发重建，普通字段不会重新布局）
  @State private viewH: number = VIEW_H_FALLBACK;
  // 画布收起态：收起 = 整块 DAG 不渲染（不是改高度，也不是节点级折叠）
  @State private canvasCollapsed: boolean = false;
  // 上次签名 runId 段（区分「换项目」与「数据修订」）
  private lastRun: string = '';

  // ---- 手势状态（Parallel 组内互斥由字段门控） ----
  // pinch 进行中：pan 更新抑制
  private pinchActive: boolean = false;
  private pinchStartZoom: number = 1;
  // 最近一次拖动/捏合结束时间戳（点击抑制用）
  private lastDragEndAt: number = 0;
  // pinch 上一帧中心点（双指平移增量）
  private pinchLastCx: number = 0;
  private pinchLastCy: number = 0;
  // pan 基线（skill SCENE-02 绝对口径：pan = base + event.offsetX，offsetX = 本次手势
  // 首指相对手势起始的总偏移——不累加 delta 无漂移；每次 pan 手势开始重取基线，
  // 与 pinch 结束后的当前 pan 天然连续）
  private panBaseX: number = 0;
  private panBaseY: number = 0;
  // pan 世代：pinch 开始即递增——pinch 前已识别、pinch 后仍存活的旧 pan 手势
  // （指数变化边缘场景）其偏移含 pinch 位移，直接套用会双算跳变 → 世代不符即忽略，
  // 只认 pinch 后新起始的 pan 手势
  private panGen: number = 0;
  private panGenAtStart: number = 0;
  // 单击/双击手动互斥（skill Parallel 替代方案）：单击记 280ms 计时器，
  // 双击到达则取消单击并 fitView
  private tapTimer: number = -1;
  private pendingTapX: number = 0;
  private pendingTapY: number = 0;

  // ---- 鼠标路径 ----
  // SDK 无 cursor 控制 API（无 setCursor grab/grabbing 等价物），以描边高亮替代：
  // hover = 细高亮（可抓），按下 = 粗高亮（抓着）；仅鼠标设备触发，触屏路径零影响
  @State mouseHover: boolean = false;
  @State mouseDown: boolean = false;
  // 左键拖动基线（与 touch pan 同一「基线 + 总位移」绝对口径；左键转 touch 的
  // PanGesture 与本路径并发时两者写同一 pan 值，收敛无双算）
  private mouseDrag: boolean = false;

  // ---- 重绘调度（≤1 次/帧：帧内多次手势更新合并为一帧一绘） ----
  private drawPending: boolean = false;
  private drawPosted: boolean = false;

  // ---- 渲染设施 ----
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private renderContext: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  // surface 就绪守卫：@Prop @Watch 会在 Canvas onReady 前触发（首帧布局期），
  // 此时 UIContext 尚未绑定 surface，vp2px/postFrameCallback 会抛（历史崩溃根因）
  private surfaceReady: boolean = false;
  private dprCached: number = 3.5;
  // 上次解析时的系统深色态（绘制前比对，变了就重解析 token 颜色）
  private resolvedDark: boolean = false;

  // 主题色缓存（onReady/主题切换时从 token 解析）
  // 画布用色统一来自 theme/CanvasPalette（Canvas 只吃颜色字符串，见该文件说明）
  private pal: CanvasPalette = canvasPalette(false);
  // 色板是否已按当前系统主题初始化过
  private palResolved: boolean = false;
  // draw 失败只记一次（高频路径不重复打日志）
  private drawErrLogged: boolean = false;

  // 必须用箭头函数字段：本方法作为回调传给 .onAreaChange（帧内以函数指针调用，不绑 this，
  // 普通方法会变成 this=undefined → TypeError 杀进程，同 WfProjectDetail.onContentArea 的写法）
  // 宽度门控：首帧布局期容器宽可能尚为 0——Canvas 此时出生会拿到 0 宽 surface（backing 不
  // 随 0→W 重建，之后所有绘制被裁剪 → 整图空白，10/26 记录根因）。挂在外层 Column 上先
  // 量宽，量到非零宽才放行 Canvas 出生（@State 触发重绑），surface 以真实宽度创建。
  private onWrapArea = (_old: Area, now: Area): void => {
    const w: number = typeof now.width === 'number' ? now.width as number : 0;
    if (w <= 0 || Math.abs(w - this.viewW) <= 0.5) {
      return;
    }
    const first: boolean = this.viewW <= 0;
    this.viewW = w;
    if (first) {
      this.canvasReady = true;
      return;
    }
    // 后续变宽（折叠/分屏）：未手动缩放 → fit 复位；已手动缩放 → 跟随重绘
    if (!this.canvasReady || !this.surfaceReady) {
      return;
    }
    if (!this.userZoomed) {
      this.fitView();
    } else {
      this.scheduleDraw();
    }
  };

  build() {
    if (this.layout.nodes.length > 0) {
      this.canvasBody()
      // 外部依赖清单（Web DagTopo 图下同位置：外部依赖（非本项目）：a, b）
      if (this.layout.externalDeps.length > 0) {
        Text(tf($r('app.string.at_wf_ext_deps_list'), this.layout.externalDeps.join(', ')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
          .margin({ top: 8 })
      }
    } else {
      Text(t($r('app.string.at_wf_dag_empty')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .height(120)
        .textAlign(TextAlign.Center)
        .padding({ top: 16 })
        .border({ width: 1, color: $r('app.color.line'), radius: 8 })
    }
  }

  // 画布体：统计/图例行（左右同行修叠字）+ 工具条 + 固定视口画布
  @Builder
  canvasBody() {
    Column({ space: 8 }) {
      // 行 1：标题+统计（左，单行省略）· 就绪图例（右）——同左右布局，修旧版两行叠字
      Row({ space: 8 }) {
        // 「依赖图」标题加粗（Web span fontWeight 600），统计段常规
        Text() {
          Span(t($r('app.string.at_wf_dag_graph'))).fontWeight(600)
          Span(` ${this.statsRest()}`)
        }
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        Text() {
          Span('◌').fontColor($r('app.color.wf_ready_cyan'))
          Span(' ' + t($r('app.string.at_wf_topo_dep_ready'))).fontColor($r('app.color.text_secondary'))
        }
        .fontSize(UiTokens.fsChip)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 200 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      // 行 2：工具条（−/+/适配/100%/只看未完成/全部展开；窄屏自动换行两排）
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center,
        space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        this.toolBtn('−', this.zoom <= ZOOM_MIN + 0.001, false, (): void => {
          this.stepZoom(-0.2);
        })
        this.toolBtn('+', this.zoom >= ZOOM_MAX - 0.001, false, (): void => {
          this.stepZoom(0.2);
        })
        this.toolBtn(t($r('app.string.at_wf_dag_btn_fit')), false, false, (): void => {
          this.fitView();
        })
        this.toolBtn('100%', false, false, (): void => {
          this.zoomAboutCenter(1);
        })
                // 展开 / 收起：控制整块 DAG 的显示与隐藏（非节点级折叠）
        // 用 if/else 分支渲染（条件渲染会随状态重建；直接写在 toolBtn 实参里的三元不会被追踪）
        if (this.canvasCollapsed) {
          this.toolBtn(t($r('app.string.at_wf_dag_btn_expand')), false, false, (): void => {
            this.toggleCanvasCollapse();
          })
        } else {
          this.toolBtn(t($r('app.string.common_collapse')), false, true, (): void => {
            this.toggleCanvasCollapse();
          })
        }
      }
      .width('100%')
      // 固定视口：宽 100% × 高 max(320, 0.62×屏高)；图在内部平移，页面不横向溢出
      // 宽度门控：外层 Column 先量到非零宽（onWrapArea）才创建 Canvas，
      // 避免首帧 0 宽出生 → surface 永不重建 → 整图空白（10/26 记录根因）
      // 收起态不创建画布（真正的展开/收起，不是改高度）；展开时 Canvas 重新出生 → onReady 重排
      if (this.canvasReady && !this.canvasCollapsed) {
      Canvas(this.renderContext)
        .width('100%')
        .height(this.viewH)
        // grab/grabbing 视觉反馈（SDK 无 cursor API，见鼠标路径注释）：
        // hover 细高亮 / 左键按住粗高亮；触屏设备永不进入这两态
        .border({
          width: this.mouseDown ? 2 : 1,
          color: (this.mouseHover || this.mouseDown)
            ? $r('app.color.wf_ready_cyan') : $r('app.color.line'),
          radius: 8
        })
        .clip(true)
        .onReady((): void => {
          this.surfaceReady = true;
          this.dprCached = this.safeDpr();
          // 展开态下重排（surface 重建会再次触发 onReady）必须保留展开高度，
          // 否则改高 → 重建 → onReady 又改回紧凑值，表现为「点了没反应」
          this.viewH = this.measureViewportH();
          this.palResolved = true;
          this.refreshPalette();
          // 宽度门控保证此处 viewW 必 >0（见 onWrapArea）：fit 后首绘
          this.fitView();
          this.draw();
        })
        // 手势：Parallel 并行组（skill SCENE-02 口径）——pinch/pan/tap 同时识别，
        // 互斥逻辑在回调内手动门控（pinchActive 抑制 pan；tap 计时器单双击互斥）
        .gesture(
          GestureGroup(GestureMode.Parallel,
            PinchGesture({ fingers: 2 })
              .onActionStart((e: GestureEvent): void => {
                this.pinchStart(e);
              })
              .onActionUpdate((e: GestureEvent): void => {
                this.pinchUpdate(e);
              })
              .onActionEnd((e: GestureEvent): void => {
                this.pinchEnd(e);
              }),
            // 平移：全向 —— SDK 会把鼠标左键拖动转成 touch 事件，
            // 按 allowedTypes 分流拦不住鼠标，故触摸与鼠标共用一条全向 pan。
            // 页面滚动：画布已收窄到 0.46 屏高，从画布上/下方空白处滚动
            PanGesture({ fingers: 1, distance: 4, direction: PanDirection.All })
              .onActionStart((e: GestureEvent): void => {
                this.panStart(e);
              })
              .onActionUpdate((e: GestureEvent): void => {
                this.panUpdate(e);
              }),
            TapGesture({ count: 2, fingers: 1 })
              .onAction((): void => {
                this.onDoubleTap();
              }),
            TapGesture({ count: 1, fingers: 1 })
              .onAction((e: GestureEvent): void => {
                this.onSingleTap(e);
              })
          )
        )
        // 鼠标轴（滚轮/触控板，API 17+）：光标锚定缩放；无鼠标设备不触发，触屏零影响
        .onAxisEvent((e: AxisEvent): void => {
          this.onAxis(e);
        })
        // 鼠标左键按下拖动平移（绝对基线口径，与 PanGesture 收敛；
        // 左键 click 经 touch 转化仍走既有 TapGesture 单双击互斥 → 双击 fitView 不变）
        .onMouse((e: MouseEvent): void => {
          this.handleMouse(e);
        })
        // grab 视觉反馈（SDK 无 cursor API 的替代，见字段注释）
        .onHover((isHover: boolean, _e: HoverEvent): void => {
          this.mouseHover = isHover;
          this.onHoverChange(isHover);
        })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    // 宽度门控探针挂外层（Canvas 出生前它已布局，首帧 0 宽不建 surface，见 onWrapArea）
    .onAreaChange(this.onWrapArea)
  }

  // 统计段（「依赖图」标题已拆为独立加粗 Span；N 任务 · M 依赖 · K 外部依赖）
  private statsRest(): string {
    let s: string = tf($r('app.string.at_wf_dag_stats'), this.layout.nodes.length, this.layout.edges.length);
    if (this.layout.externalDeps.length > 0) {
      s += tf($r('app.string.at_wf_dag_ext'), this.layout.externalDeps.length);
    }
    return s;
  }


  // 工具条钮（紧凑 30vp 高 chip；active = 开关态高亮；颜色全 theme token）
  @Builder
  toolBtn(label: string, disabled: boolean, active: boolean, onTap: () => void) {
    // 与全局按钮口径一致：高 36 / 圆角 10 / fsBody / 沉浸光感材质（ImmersiveMaterial）
    Text(label)
      .height(36)
      .fontSize(UiTokens.fsBody)
      .fontWeight(active ? FontWeight.Medium : FontWeight.Regular)
      .fontColor(active ? Color.White : $r('app.color.text_primary_strong'))
      .backgroundColor(active ? accentColor(this.isDark) : $r('app.color.card_bg'))
      .borderRadius(10)
      .padding({ left: 12, right: 12 })
      .systemMaterial(new uiMaterial.ImmersiveMaterial({
        style: uiMaterial.ImmersiveStyle.THIN,
        interactive: true
      }))
      .enabled(!disabled)
      .opacity(disabled ? 0.4 : 1)
      .onClick((): void => {
        onTap();
      })
  }


  // ==================== 视口 / fit ====================

  // 固定视口高（vp）：max(320, 0.62×屏高)——display 密度换算，瞬态失败回兜底值
  private measureViewportH(): number {
    try {
      const d = display.getDefaultDisplaySync();
      const h: number = this.getUIContext().px2vp(d.height);
      // 0.62 屏高在手机上过高（画布外几乎没有可滚动区域）。
      // 收紧到 0.46 屏高并限幅 260–400，上下留出页面滚动空间
      return Math.round(Math.min(400, Math.max(260, 0.46 * h)));
    } catch (e) {
      return VIEW_H_FALLBACK;
    }
  }

  // 展开 / 收起：收起时不渲染 Canvas（surface 随之释放），展开时重新出生并 fit
  private toggleCanvasCollapse(): void {
    this.canvasCollapsed = !this.canvasCollapsed;
    if (this.canvasCollapsed) {
      this.surfaceReady = false;
      return;
    }
    // 展开：Canvas 重建后 onReady 会 set surfaceReady + fitView + draw
    this.userZoomed = false;
  }

  // fitView：min((cw−2×pad)/gw, (ch−2×pad)/gh, 1) 居中（24vp padding；上限 1.0 不放大）
  private fitView(): void {
    const cw: number = this.viewW;
    const ch: number = this.viewH;
    const gw: number = this.layout.width;
    const gh: number = this.layout.height;
    if (cw <= 0 || ch <= 0 || gw <= 0 || gh <= 0) {
      return;
    }
    // fit 上限 1.0：不放大，保证文字清晰（画布展开/收起是显隐语义，不靠缩放实现）
    let f: number = Math.min((cw - 2 * FIT_PAD) / gw, (ch - 2 * FIT_PAD) / gh, 1);
    f = Math.max(f, 0.05);
    this.zoom = f;
    this.panX = (cw - gw * f) / 2;
    this.panY = (ch - gh * f) / 2;
    this.userZoomed = false;
    this.scheduleDraw();
  }

  // 围绕锚点 (px,py)（vp，组件坐标）缩放到 z：锚点下内容点保持不动
  // pan′ = C − (C − pan)·k，k = z/z′（pinch 同式）。按钮/滚轮/100% 共用
  private zoomAbout(px: number, py: number, z: number): void {
    if (z === this.zoom || this.viewW <= 0) {
      return;
    }
    const k: number = z / this.zoom;
    this.panX = px - (px - this.panX) * k;
    this.panY = py - (py - this.panY) * k;
    this.zoom = z;
    this.userZoomed = true;
    this.scheduleDraw();
  }

  // 围绕视口中心缩放（按钮 100% / 步进共用；锚点 = 视口中心）
  private zoomAboutCenter(z: number): void {
    this.zoomAbout(this.viewW / 2, this.viewH / 2, z);
  }

  // 步进缩放（0.2 步进、0.1 取整、0.3–2.5 区间）
  private stepZoom(d: number): void {
    const target: number = Math.min(ZOOM_MAX, Math.max(ZOOM_MIN,
      Math.round((this.zoom + d) * 10) / 10));
    this.zoomAboutCenter(target);
  }

  // ==================== 手势回调（Parallel 组，手动互斥门控） ====================

  private pinchStart(e: GestureEvent): void {
    this.pinchActive = true;
    this.pinchStartZoom = this.zoom;
    // [10/27] 单指改为仅横向平移后，纵向看图靠双指：记录中心点，按下帧中心位移并进 pan
    this.pinchLastCx = e.pinchCenterX;
    this.pinchLastCy = e.pinchCenterY;
    this.userZoomed = true;
    // 旧 pan 手势世代作废（见 panGen 注释）
    this.panGen = this.panGen + 1;
  }

  // 焦点锚定（skill SCENE-03 同式，增量 k = z′/z 逐帧）：
  // 捏合中心 C 下的内容点保持不动 → pan′ = C − (C − pan)·k
  private pinchUpdate(e: GestureEvent): void {
    if (!this.pinchActive) {
      return;
    }
    const s: number = Math.min(ZOOM_MAX, Math.max(ZOOM_MIN,
      this.pinchStartZoom * (e.scale > 0 ? e.scale : 1)));
    const cx: number = e.pinchCenterX;
    const cy: number = e.pinchCenterY;
    const k: number = s / this.zoom;
    // 先按缩放锚定，再叠加双指中心位移（等价于同帧的两指拖动平移）
    let nx: number = cx - (cx - this.panX) * k;
    let ny: number = cy - (cy - this.panY) * k;
    nx = nx + (cx - this.pinchLastCx);
    ny = ny + (cy - this.pinchLastCy);
    this.pinchLastCx = cx;
    this.pinchLastCy = cy;
    this.panX = nx;
    this.panY = ny;
    this.zoom = s;
    this.scheduleDraw();
  }

  // pinch 结束：解除 pan 抑制（剩指的续拖由新 pan 手势起始时重取基线无缝续接）
  private pinchEnd(e: GestureEvent): void {
    this.pinchActive = false;
    this.lastDragEndAt = Date.now();
  }

  private panStart(e: GestureEvent): void {
    // 基线 = 当前 pan（绝对计算起点；含 pinch 刚改完的 pan，天然连续）
    this.panBaseX = this.panX;
    this.panBaseY = this.panY;
    this.panGenAtStart = this.panGen;
  }

  private panUpdate(e: GestureEvent): void {
    if (this.pinchActive || this.panGenAtStart !== this.panGen) {
      // pinch 期间双指由捏合锚点公式接管；pinch 前的旧 pan 手势偏移含 pinch 位移
      // → 两者都不套用（见 panGen 注释）
      return;
    }
    // skill SCENE-02 同口径：当前 = 基线 + 本次手势总偏移（不累加 delta 无漂移）
    this.panX = this.panBaseX + e.offsetX;
    this.panY = this.panBaseY + e.offsetY;
    this.userZoomed = true;
    this.lastDragEndAt = Date.now();
    this.scheduleDraw();
  }

  // 单击：记 280ms 计时器（窗口内到达双击则取消，skill Parallel 单双击互斥口径）
  private onSingleTap(e: GestureEvent): void {
    const fl: FingerInfo[] = e.fingerList;
    if (fl === undefined || fl.length === 0) {
      return;
    }
    // 拖动画布后不应判定为点击：最近一次拖动结束 <280ms 或本次手势位移超阈值则忽略
    if (Date.now() - this.lastDragEndAt < TAP_AFTER_DRAG_GUARD_MS) {
      return;
    }
    if (Math.abs(e.offsetX) > TAP_SLOP || Math.abs(e.offsetY) > TAP_SLOP) {
      return;
    }
    this.pendingTapX = fl[0].localX;
    this.pendingTapY = fl[0].localY;
    if (this.tapTimer >= 0) {
      clearTimeout(this.tapTimer);
    }
    this.tapTimer = setTimeout((): void => {
      this.tapTimer = -1;
      this.hitTestTap(this.pendingTapX, this.pendingTapY);
    }, TAP_GAP_MS);
  }

  // 双击：取消待决单击 → fitView 复位
  private onDoubleTap(): void {
    if (this.tapTimer >= 0) {
      clearTimeout(this.tapTimer);
      this.tapTimer = -1;
    }
    this.fitView();
  }

  // 点击命中（布局坐标）：优先级 徽标 > 折叠钮 > 节点
  private hitTestTap(x: number, y: number): void {
    const lx: number = (x - this.panX) / this.zoom;
    const ly: number = (y - this.panY) / this.zoom;
    for (const b of this.layout.badges) {
      // 命中盒外扩保证屏上 ≥24vp（见 badgeHitBox）
      const box: number[] = this.badgeHitBox(b);
      if (lx >= box[0] && lx <= box[0] + box[2] && ly >= box[1] && ly <= box[1] + box[3]) {
        this.onToggleCollapse(b.rootId);
        return;
      }
    }
    if (this.zoom >= LOD_TEXT) {
      for (const n of this.layout.nodes) {
        if (!n.hasDownstream) {
          continue;
        }
        const dx: number = lx - (n.x + n.w - 12);
        const dy: number = ly - (n.y + 12);
        if (dx * dx + dy * dy <= NODE_BTN_HIT * NODE_BTN_HIT) {
          this.onToggleCollapse(n.id);
          return;
        }
      }
    }
    for (const n of this.layout.nodes) {
      if (lx >= n.x && lx <= n.x + n.w && ly >= n.y && ly <= n.y + n.h) {
        this.onNodeTap(n.id);
        return;
      }
    }
  }

  // 折叠徽标命中盒（布局坐标 [x,y,w,h]）：徽标本体 + 低 zoom 外扩——
  // 屏上短边 = 布局尺寸 × zoom，外扩 pad = max(0, 24/zoom − 边长)/2，
  // 保证屏上命中区 ≥ BADGE_HIT_MIN(24)vp（触屏最小目标口径）
  private badgeHitBox(b: DagBadge): number[] {
    const padX: number = Math.max(0, BADGE_HIT_MIN / this.zoom - b.w) / 2;
    const padY: number = Math.max(0, BADGE_HIT_MIN / this.zoom - b.h) / 2;
    return [b.x - padX, b.y - padY, b.w + 2 * padX, b.h + 2 * padY];
  }

  // ==================== 鼠标输入（滚轮 / 左键拖动 / grab 反馈） ====================

  // 滚轮缩放（onAxisEvent，API 17+）：垂直轴值（vp）→ 指数系数，光标 (e.x, e.y)
  // 为锚点（组件坐标 vp，内容点不动）；与 pinch/按钮同一 zoom 状态机与 0.3–2.5 钳制
  private onAxis(e: AxisEvent): void {
    if (!this.surfaceReady || this.viewW <= 0) {
      return;
    }
    const v: number = e.getVerticalAxisValue();
    if (v === 0) {
      return;
    }
    // 鼠标停在画布上滚轮只缩放、不滚页面：本 SDK 的 AxisEvent 无 stopPropagation，
    // 改由外层页面在「鼠标悬停画布」期间禁用 Scroll（见 onHoverChange / WfProjectPage）
    // 符号约定见 AXIS_ZOOM_SIGN 注释（设备相反翻单点即可）
    const target: number = Math.min(ZOOM_MAX, Math.max(ZOOM_MIN,
      this.zoom * Math.exp(AXIS_ZOOM_SIGN * v * AXIS_ZOOM_GAIN)));
    // AxisEvent.x/y 即组件坐标系（官方 d.ts 口径），直接作缩放锚点
    this.zoomAbout(e.x, e.y, target);
  }

  // 左键按下拖动平移：基线 + 总位移绝对口径（与 touch pan 同式）。
  // SDK 左键事件转 touch 后既有 PanGesture 也会跑，两条路径写同一 pan 值
  //（同一物理位移、同一组件坐标原点）→ 收敛无双算；无鼠标设备不触发
  // 方法名避开组件通用属性名 onMouse（同名会让 builder 链上的 .onMouse 解析到
  // 本方法而非属性 → 类型错配；仓内惯例同 onPageArea）
  private handleMouse(e: MouseEvent): void {
    if (e.action === MouseAction.Press) {
      if (e.button === MouseButton.Left) {
        this.mouseDrag = true;
        this.mouseDown = true;
      }
    } else if (e.action === MouseAction.Move) {
      // [10/27] 不再在这里写 pan：SDK 会把左键拖动转成 touch 事件，PanGesture 是平移的
      // 唯一写者；两条路径各用自己的基线会互相覆盖 → 表现为「拖动偶尔跳一下」
    } else if (e.action === MouseAction.Release || e.action === MouseAction.CANCEL) {
      if (e.button === MouseButton.Left) {
        this.mouseDrag = false;
        this.mouseDown = false;
      }
    }
  }

  // ==================== 签名 / 主题 / 渲染 ====================

  // 签名变化：runId 段变化 = 换项目 → fit 复位；仅数据修订（轮询/折叠/过滤）→ 保留变换重绘
  private onSigChange(): void {
    const run: string = this.sig.split(':')[0];
    if (run.length > 0 && run !== this.lastRun) {
      this.lastRun = run;
      if (this.viewW > 0 && this.surfaceReady) {
        this.fitView();
        return;
      }
      this.zoom = 1;
      this.panX = 0;
      this.panY = 0;
      this.userZoomed = false;
    }
    if (this.surfaceReady) {
      this.scheduleDraw();
    }
  }

  // 主题档变化：换色板 + 重绘
  private onIsDarkChanged(): void {
    this.refreshPalette();
    if (this.surfaceReady) {
      this.scheduleDraw();
    }
  }

  // dpr：surface 就绪后取 onReady 缓存值（未绑定 surface 的 UIContext 上 vp2px 会抛）
  private safeDpr(): number {
    try {
      return this.getUIContext().vp2px(1);
    } catch (e) {
      return 3.5;
    }
  }

  // theme token → canvas 颜色串（Canvas 2D 只收字符串；resourceManager 按当前深浅色主题解析）
  // 读系统 config 判定当前是否深色（与 resources/dark 限定符实际生效一致）
  private systemDarkNow(): boolean {
    try {
      const host: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      return host.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    } catch (e) {
      return this.isDark;
    }
  }

  // 系统深浅色变化 → 重解析颜色并重绘
  private refreshThemeIfSystemChanged(): void {
    const dark: boolean = this.systemDarkNow();
    if (dark === this.resolvedDark) {
      return;
    }
    this.resolvedDark = dark;
    this.pal = canvasPalette(dark);
  }

  private refreshPalette(): void {
    this.resolvedDark = this.systemDarkNow();
    this.pal = canvasPalette(this.resolvedDark);
  }

  // ≤1 次/帧重绘调度：帧内多次手势更新合并（postFrameCallback 下一帧前执行一次）

  private scheduleDraw(): void {
    if (!this.surfaceReady) {
      return;
    }
    this.drawPending = true;
    if (this.drawPosted) {
      return;
    }
    this.drawPosted = true;
    try {
      this.getUIContext().postFrameCallback(new DagDrawFrameCallback((): void => {
        this.drawPosted = false;
        if (this.drawPending) {
          this.drawPending = false;
          this.draw();
        }
      }));
    } catch (e) {
      // postFrame 瞬态不可用（surface 重绑定期）→ 当帧直绘兜底
      hilog.error(0x0000, 'DagCanvas', `scheduleDraw failed: ${JSON.stringify(e)}`);
      this.drawPosted = false;
      this.draw();
    }
  }

  private draw(): void {
    // 双重守卫：onReady 前（@Watch 路径）不绘图
    if (!this.surfaceReady) {
      return;
    }
    // 主题色：未解析过 → 解析；系统深浅色变了 → 重解析。
    // 不能只靠 isDark 传入（ArkUI 属性经多层传递不保证刷新），
    // 这里每次绘制前直接读系统 config 的 colorMode 自判
    if (!this.palResolved) {
      this.palResolved = true;
      this.refreshPalette();
    } else {
      this.refreshThemeIfSystemChanged();
    }
    try {
      const ctx: CanvasRenderingContext2D = this.renderContext;
      ctx.setTransform(1, 0, 0, 1, 0, 0);
      // [根因 10/27 实证] 本环境 Canvas 绘制坐标以 VP 为单位、由渲染管线拉伸 ×dpr 上屏：
      // 一切绘制直接用 vp，不得再 scale(dpr)（叠加后 ×dpr²=×9，节点整体飞出屏幕——标尺实验实证）
      ctx.clearRect(0, 0, this.viewW, this.viewH);
      // 画布不挂组件级 backgroundColor（统一底色来源）→ 全幅 fillRect 铺卡底色兼清屏
      ctx.fillStyle = this.pal.bg;
      ctx.fillRect(0, 0, this.viewW, this.viewH);
      // pan/zoom 在 tx/ty/ts 里手算进绘制坐标，CTM 只做单位变换（不依赖 CTM 平移/缩放语义）
      this.drawEdges(ctx);
      this.drawBadges(ctx);
      this.drawNodes(ctx);
    } catch (e) {
      // surface 瞬态异常（detach/重绑定）不向上传播，避免整 tab 崩溃；留痕不静默
      // 只在首次失败时留痕：draw 会在手势帧里反复调用，逐帧打日志会被高频日志检查拦下
      if (!this.drawErrLogged) {
        this.drawErrLogged = true;
        hilog.error(0x0000, 'DagCanvas', `draw failed: ${JSON.stringify(e)}`);
      }
    }
  }

  // ---- 屏幕坐标变换（布局 vp → 画布 vp；替代原 CTM translate+scale）----
  private tx(x: number): number {
    return this.panX + this.zoom * x;
  }

  private ty(y: number): number {
    return this.panY + this.zoom * y;
  }

  // 尺寸/偏移随 zoom 缩放（线宽下限保证可见）
  private ts(v: number, minV: number = 0): number {
    const s: number = v * this.zoom;
    return s > minV ? s : minV;
  }

  // 圆角矩形 path：四角用 arc（本画布已验证可绘的原语）拼装，
  // 不依赖 roundRect/arcTo 的实现差异
  private rectPath(ctx: CanvasRenderingContext2D, x: number, y: number,
    w: number, h: number, r: number): void {
    const rr: number = Math.max(0, Math.min(r, Math.min(w, h) / 2));
    if (rr <= 0.01) {
      ctx.beginPath();
      ctx.moveTo(x, y);
      ctx.lineTo(x + w, y);
      ctx.lineTo(x + w, y + h);
      ctx.lineTo(x, y + h);
      ctx.closePath();
      return;
    }
    ctx.beginPath();
    ctx.moveTo(x + rr, y);
    ctx.lineTo(x + w - rr, y);
    ctx.arc(x + w - rr, y + rr, rr, -Math.PI / 2, 0);
    ctx.lineTo(x + w, y + h - rr);
    ctx.arc(x + w - rr, y + h - rr, rr, 0, Math.PI / 2);
    ctx.lineTo(x + rr, y + h);
    ctx.arc(x + rr, y + h - rr, rr, Math.PI / 2, Math.PI);
    ctx.lineTo(x, y + rr);
    ctx.arc(x + rr, y + rr, rr, Math.PI, Math.PI * 1.5);
    ctx.closePath();
  }

  // 三次贝塞尔采样为折线（本设备 bezierCurveTo 未验证——按 G3D 原语集降级为 lineTo 串）
  private bezierPolyline(ctx: CanvasRenderingContext2D, x1: number, y1: number,
    c1x: number, c1y: number, c2x: number, c2y: number, x2: number, y2: number): void {
    const STEPS: number = 12;
    for (let i = 1; i <= STEPS; i++) {
      const t: number = i / STEPS;
      const mt: number = 1 - t;
      const bx: number = mt * mt * mt * x1 + 3 * mt * mt * t * c1x + 3 * mt * t * t * c2x + t * t * t * x2;
      const by: number = mt * mt * mt * y1 + 3 * mt * mt * t * c1y + 3 * mt * t * t * c2y + t * t * t * y2;
      ctx.lineTo(bx, by);
    }
  }

  private drawEdges(ctx: CanvasRenderingContext2D): void {
    const edges: DagEdge[] = this.layout.edges;
    // 边色 = theme token（text_tertiary）解析串；解析失败回退中性灰（无硬编码 hex）
    const stroke: string = this.pal.edge;
    const fill: string = this.pal.arrow;
    ctx.lineCap = 'round';
    ctx.lineWidth = this.ts(1.2, 0.5);
    ctx.strokeStyle = stroke;
    for (const e of edges) {
      if (e.dashed) {
        ctx.setLineDash([this.ts(4, 2), this.ts(3, 1.5)]);
      }
      ctx.beginPath();
      ctx.moveTo(this.tx(e.x1), this.ty(e.y1));
      this.bezierPolyline(ctx, this.tx(e.x1), this.ty(e.y1),
        this.tx(e.c1x), this.ty(e.c1y), this.tx(e.c2x), this.ty(e.c2y),
        this.tx(e.x2), this.ty(e.y2));
      ctx.stroke();
      ctx.setLineDash([]);
      // 箭头：普通边指向节点顶部（向下三角）；折叠虚线边指向徽标左缘（向左三角）
      const x2: number = this.tx(e.x2);
      const y2: number = this.ty(e.y2);
      ctx.beginPath();
      if (e.dashed) {
        ctx.moveTo(x2, y2);
        ctx.lineTo(x2 + this.ts(7), y2 - this.ts(3.5));
        ctx.lineTo(x2 + this.ts(7), y2 + this.ts(3.5));
      } else {
        ctx.moveTo(x2 - this.ts(3.5), y2 - this.ts(7));
        ctx.lineTo(x2 + this.ts(3.5), y2 - this.ts(7));
        ctx.lineTo(x2, y2);
      }
      ctx.closePath();
      ctx.fillStyle = fill;
      ctx.fill();
    }
  }

  // 折叠徽标（pill「N 个下游任务」；LOD 低档只画 pill 不画字）
  private drawBadges(ctx: CanvasRenderingContext2D): void {
    const lod: boolean = this.zoom >= LOD_TEXT;
    const fill: string = this.pal.badgeBg;
    const stroke: string = this.pal.badgeStroke;
    const text: string = this.pal.secondary;
    for (const b of this.layout.badges) {
      const bx: number = this.tx(b.x);
      const by: number = this.ty(b.y);
      const bw: number = this.ts(b.w);
      const bh: number = this.ts(b.h);
      // 胶囊形（半径 = 半高）
      this.rectPath(ctx, bx, by, bw, bh, bh / 2);
      ctx.fillStyle = fill;
      ctx.fill();
      ctx.strokeStyle = stroke;
      ctx.lineWidth = this.ts(1, 0.5);
      ctx.stroke();
      if (lod) {
        ctx.font = `${Math.max(5, this.ts(10, 5))}vp sans-serif`;
        ctx.textAlign = 'center';
        ctx.textBaseline = 'middle';
        ctx.fillStyle = text;
        ctx.fillText(tf($r('app.string.at_wf_dag_downstream'), b.count),
          bx + bw / 2, by + bh / 2 + 0.5, bw - this.ts(8));
      }
    }
  }

  private drawNodes(ctx: CanvasRenderingContext2D): void {
    // 文字/就绪色 = theme token 解析串（随深浅色自动解析）；解析失败回退中性 CSS 关键字色
    const titleColor: string = this.pal.title;
    const subColor: string = this.pal.secondary;
    const readyColor: string = this.pal.ready;
    // LOD：zoom < 0.6 只画状态色块 + 状态点（不画字/按钮，缩得很小不糊）
    const lod: boolean = this.zoom >= LOD_TEXT;
    for (const n of this.layout.nodes) {
      const c: DagNodeColor = dagNodeColor(n.status);
      const nx: number = this.tx(n.x);
      const ny: number = this.ty(n.y);
      const nw: number = this.ts(n.w);
      const nh: number = this.ts(n.h);
      // 圆角随缩放（下限 2 保证小倍率下仍是圆角而非直角）
      this.rectPath(ctx, nx, ny, nw, nh, this.ts(7, 2));
      ctx.fillStyle = c.fill;
      ctx.fill();
      if (n.collapsed) {
        // 折叠态：虚线描边与正常节点（实线）/ 就绪节点（青色虚线）区分
        ctx.strokeStyle = c.stroke;
        ctx.lineWidth = this.ts(1.4, 0.5);
        ctx.setLineDash([this.ts(6, 3), this.ts(4, 2)]);
      } else if (n.ready) {
        ctx.strokeStyle = readyColor;
        ctx.lineWidth = this.ts(1.8, 0.5);
        ctx.setLineDash([this.ts(5, 2.5), this.ts(3, 1.5)]);
      } else {
        ctx.strokeStyle = c.stroke;
        ctx.lineWidth = this.ts(1.2, 0.5);
        ctx.setLineDash([]);
      }
      ctx.stroke();
      ctx.setLineDash([]);
      // 状态点（行 1 左侧，状态色饱和环）
      ctx.beginPath();
      ctx.arc(this.tx(n.x + 10), this.ty(n.y + 14), this.ts(3, 1.5), 0, Math.PI * 2);
      ctx.fillStyle = c.stroke;
      ctx.fill();
      if (!lod) {
        continue;
      }
      const reserve: number = n.hasDownstream ? 20 : 0;
      const maxW: number = this.ts(Math.max(n.w - 26 - reserve, 20), 10);
      // 行 1：短 ID
      ctx.font = `${Math.max(6, this.ts(10, 6))}vp sans-serif`;
      ctx.textAlign = 'left';
      ctx.textBaseline = 'middle';
      ctx.fillStyle = subColor;
      ctx.fillText(shortIdOf(n.id), this.tx(n.x + 18), this.ty(n.y + 14), maxW);
      // 行 2：标题（measureText 省略号）
      ctx.font = `${Math.max(6, this.ts(11, 6))}vp sans-serif`;
      ctx.fillStyle = titleColor;
      ctx.fillText(this.ellipsisOf(ctx, n.title, maxW), this.tx(n.x + 18), this.ty(n.y + 30), maxW);
      // 折叠钮（右上角 −/+；LOD 高档才画）
      if (n.hasDownstream) {
        const cx: number = this.tx(n.x + n.w - 12);
        const cy: number = this.ty(n.y + 12);
        ctx.beginPath();
        ctx.arc(cx, cy, this.ts(NODE_BTN_R, 4), 0, Math.PI * 2);
        ctx.fillStyle = c.fill;
        ctx.fill();
        ctx.strokeStyle = c.stroke;
        ctx.lineWidth = this.ts(1, 0.5);
        ctx.stroke();
        ctx.font = `${Math.max(6, this.ts(12, 6))}vp sans-serif`;
        ctx.textAlign = 'center';
        ctx.textBaseline = 'middle';
        ctx.fillStyle = titleColor;
        ctx.fillText(n.collapsed ? '+' : '−', cx, cy + 0.5);
      }
    }
  }

  // measureText 前缀二分省略（超出 maxW 截断 + …）
  private ellipsisOf(ctx: CanvasRenderingContext2D, s: string, maxW: number): string {
    if (s.length === 0) {
      return s;
    }
    if (ctx.measureText(s).width <= maxW) {
      return s;
    }
    let lo: number = 0;
    let hi: number = s.length;
    while (lo < hi) {
      const mid: number = (lo + hi + 1) >> 1;
      if (ctx.measureText(s.slice(0, mid) + '…').width <= maxW) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return s.slice(0, lo) + '…';
  }
}
