/*
 * ChatRoomPane 拆分：键盘 NONE 自管避让 + 输入胶囊磨砂背板
 *（自原 ChatRoomPane.ets 方法体搬运，1:1 时序）：
 *   - setupKeyboardAvoid：避让切 NONE（页级持有计数）+ 挂 avoidAreaChange（键盘升降弹簧
 *     跟随 kbBottomVp / 磨砂交叉淡变 / 贴底用户落底重同步）；
 *   - teardownKeyboardAvoid：退页计数减一（归零恢复进房前模式）+ 摘监听；
 *   - applyKeyboardFrost：磨砂档位边沿触发（动画期间逐帧事件只比对不驱动）。
 * 形态对齐 ChatRoomCtx 叶模块：无目录内依赖；壳 @State（kbBottomVp / kbFrost）经
 * KeyboardBag 闭包回写，窗口 / UIContext / gone / 贴底判据 / 落底动作经 bag 注入。
 */
import { common } from '@kit.AbilityKit';
import { curves, window, KeyboardAvoidMode } from '@kit.ArkUI';

// 房间页键盘避让持有计数：避让模式是「页」级配置，而钻取宿主换房是「入栈新房 + 删旧房」，
// 两房实例短暂并存 —— 只按计数归零时才恢复进房前的模式，否则旧房离场会把新房刚关掉的避让又打开。
let kbAvoidHolders: number = 0;
let kbAvoidDefault: KeyboardAvoidMode | null = null;

// 键盘域本地态（非响应式：磨砂边沿记忆 / 测量 px / 窗口句柄 / 监听引用）
export class KeyboardState {
  frostUp: boolean = false;
  hpx: number = 0;
  win: window.Window | null = null;
  listener: ((data: window.AvoidAreaOptions) => void) | null = null;
}

// 键盘袋（壳 aboutToAppear 接线：host 上下文 / UIContext / gone / 贴底判据 / 落底 /
// kbBottomVp 与 kbFrost 两个壳 @State 写回）
export class KeyboardBag {
  hostCtx: () => common.UIAbilityContext = (): common.UIAbilityContext => {
    throw new Error('no host ctx');
  };
  uiCtx: () => UIContext = (): UIContext => {
    throw new Error('no ui ctx');
  };
  state: KeyboardState = new KeyboardState();
  isGone: () => boolean = (): boolean => true;
  getAtBottom: () => boolean = (): boolean => true;
  landAtBottom: () => void = (): void => {};
  setKbBottomVp: (v: number) => void = (v: number): void => {};
  setKbFrost: (v: number) => void = (v: number): void => {};
}

// 键盘弹起时输入胶囊的磨砂背板淡入、收起时淡出（参照 ChatDetailPage 口径）。
// 官方口径：系统材质档位切换无动画接口（瞬切），但材质层位于 backgroundColor 之上、
// 不透明度可动画 → 基础材质常驻，键盘态在材质下交叉淡变一块同几何背板。
// 边沿触发：键盘动画期间的逐帧事件只比对不驱动，档位翻转才动画一次
export function applyKeyboardFrost(bag: KeyboardBag, up: boolean): void {
  const st: KeyboardState = bag.state;
  if (up === st.frostUp) {
    return;
  }
  st.frostUp = up;
  bag.uiCtx().animateTo({ duration: 260, curve: Curve.EaseInOut }, (): void => {
    bag.setKbFrost(up ? 1 : 0);
  });
}

// 键盘避让切 NONE 自管模式（参照 ChatDetailPage 定解）：HdsNavDestination 按窗口缓存
// 键盘 inset，从第二间房起会把页底压到旧高度上（胶囊下露缝）；NONE 窗口不随键盘压缩，
// 房页自量键盘高度，kbBottomVp 弹簧跟随上抬胶囊三件套 + List 末占位（RESIZE 压缩在
// 钻取宿主被压扁、OFFSET 上抬留黑缝，均已弃）。进页时键盘已弹则收起事件可能已丢失 →
// 挂事件流前先读窗口当前键盘避让区回填初始档
export function setupKeyboardAvoid(bag: KeyboardBag): void {
  const st: KeyboardState = bag.state;
  if (kbAvoidHolders === 0) {
    kbAvoidDefault = bag.uiCtx().getKeyboardAvoidMode();
    bag.uiCtx().setKeyboardAvoidMode(KeyboardAvoidMode.NONE);
  }
  kbAvoidHolders++;
  window.getLastWindow(bag.hostCtx()).then((w: window.Window): void => {
    if (bag.isGone()) {
      return;
    }
    st.win = w;
    const init: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_KEYBOARD);
    st.hpx = init.bottomRect.height;
    const initVp: number = bag.uiCtx().px2vp(st.hpx);
    bag.setKbBottomVp(initVp > 14 ? initVp : 0);
    applyKeyboardFrost(bag, st.hpx > 14);
    const cb = (data: window.AvoidAreaOptions): void => {
      if (data.type === window.AvoidAreaType.TYPE_KEYBOARD) {
        st.hpx = data.area.bottomRect.height;
        const vp: number = bag.uiCtx().px2vp(st.hpx);
        // 键盘前是否贴底（弹簧动画期间状态未重同步，此刻取到的是键盘前判据）：
        // 贴底用户末占位随键盘同量增高 → 被顶离底、按钮误现；弹簧落定后重落底
        //（landAtBottom 60ms 防抖 + settle 链 3×150ms 覆盖弹簧尾部）
        const wasAtBottom: boolean = bag.getAtBottom();
        bag.uiCtx().animateTo({ curve: curves.springMotion(0.4, 0.68) }, (): void => {
          bag.setKbBottomVp(vp > 14 ? vp : 0);
        });
        applyKeyboardFrost(bag, st.hpx > 14);
        if (wasAtBottom) {
          bag.landAtBottom();
        }
      }
    };
    st.listener = cb;
    w.on('avoidAreaChange', cb);
  });
}

// 退页：持有计数减一（归零才恢复进房前键盘避让模式）+ 摘除避让区监听
export function teardownKeyboardAvoid(bag: KeyboardBag): void {
  const st: KeyboardState = bag.state;
  kbAvoidHolders = kbAvoidHolders > 0 ? kbAvoidHolders - 1 : 0;
  if (kbAvoidHolders === 0 && kbAvoidDefault !== null) {
    bag.uiCtx().setKeyboardAvoidMode(kbAvoidDefault);
    kbAvoidDefault = null;
  }
  if (st.win !== null && st.listener !== null) {
    st.win.off('avoidAreaChange', st.listener);
    st.win = null;
    st.listener = null;
  }
}
