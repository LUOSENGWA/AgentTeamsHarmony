/*
 * ChatRoomPane 拆分：输入胶囊按钮族 + 输入键逻辑（自原 ChatRoomPane.ets 方法体搬运）。
 *   - 三键按压 @Builder 体（attachBtnOf / sendBtnOf / refToggleBtnOf，由壳 composerBar 骨架内联调用）；
 *   - 按压跟踪（onBtnTouchOf）/ 输入高度测量（refreshDraftHOf）/ Shift+Enter 换行（insertNewlineOf）；
 *   - 物理键盘键语义（handleKeyOf：Enter 发送 / Shift+Enter 换行 / Esc 三级关 / 提及候选切换确认）；
 *   - placeholder 三态文案（inputPlaceholderOf）。
 * 形态对齐 ChatRoomList 模块 builder 先例：ComposerBarBag 持 ctx + local（ComposerLocalState，
 * 非响应式输入域状态）+ build 期快照 + 写回闭包（壳 @State 活读活写）；逻辑函数收 bag 直操
 * ctx/sinks（读走 ctx 读闭包、写经 sinks，时序与原实现 1:1）。
 * 偏差说明：inputField TextArea 留壳——$$this.draft 双向绑定要求
 * struct 自身的 @State（bag 属性非反应式），其 onChange/onKeyEvent/onAreaChange 调本模块函数。
 * 关联：ChatRoomCtx（数据通道/几何）、ChatRoomOps（提及候选/草稿）、ChatRoomMsgRepo（发送/附件/引用选）。
 */
import { uiMaterial } from '@kit.ArkUI';
import { KeyCode } from '@kit.InputKit';
import { t } from '../../services/I18n';
import { RoomMessage } from '../../services/AtChat';
import { accentColor, blendHex } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { PRESS_SCALE, PressLatch, pressEffect, pressTouch } from '../../theme/PressFx';
import { RoomOpsCtx, setDraftValueCore } from './ChatRoomCtx';
import {
  closeMentionCore, moveMentionCore, confirmMentionAtIndexCore
} from './ChatRoomOps';
import {
  handleSendCore, handleAttachCore, openRefPickerCore
} from './ChatRoomMsgRepo';

// 输入域本地态（非响应式）：输入控制器 / 选区末端 / 测量宽度 / 按压闩 / Shift 键态
export class ComposerLocalState {
  // 输入行测量文本宽度（vp）：refreshDraftHOf 的 measureTextSize constraintWidth
  inputFieldW: number = 0;
  // 输入框控制器：长按系统选择菜单点「复制」后光标归位取消选中态（官方 FAQ faqs-1340）
  inputCtrl: TextAreaController = new TextAreaController();
  // 最近一次选区末端（onTextSelectionChange 记录）：复制后回到末端即选中态清零
  taSelEnd: number = 0;
  // 按压状态闩（三键共用）
  btnLatch: PressLatch = new PressLatch();
  // ArkUI KeyEvent 无 Shift 修饰字段——用 Shift 键按下/抬起事件跟踪（物理键盘换行）
  shiftHeld: boolean = false;
}

// 胶囊状态袋（壳 build 期 / 键事件期重建；快照 + 写回闭包，语义同 ListBag）
export class ComposerBarBag {
  ctx: RoomOpsCtx = new RoomOpsCtx();
  local: ComposerLocalState = new ComposerLocalState();
  isDark: boolean = false;
  btnPressed: number = -1;
  inputBlockH: number = 0;
  attachBusy: boolean = false;
  sendBusy: boolean = false;
  teamName: string = '';
  canSend: boolean = false;
  uiCtx: () => UIContext = (): UIContext => {
    throw new Error('no ui ctx');
  };
  getBlockH: () => number = (): number => 0;
  setBlockH: (h: number) => void = (h: number): void => {};
  setBtnPressed: (idx: number) => void = (idx: number): void => {};
  // 输入域镜像（ComposerTabBarView 的 TextArea 宿主在组件内，壳 @State 通过这两个字段同步）
  draft: string = '';
  setDraft: (v: string) => void = (v: string): void => {};
  editing: RoomMessage | null = null;
  replyTo: RoomMessage | null = null;
}

// placeholder 三态（编辑 / 回复 / 普通），文案对齐 Web
export function inputPlaceholderOf(editing: RoomMessage | null, replyTo: RoomMessage | null): string {
  if (editing !== null) {
    return t($r('app.string.at_chat_ph_editing'));
  }
  if (replyTo !== null) {
    return t($r('app.string.at_chat_ph_reply'));
  }
  return t($r('app.string.at_chat_ph_normal'));
}

// Shift+Enter：在光标处插入换行（官方 addText 在 caret 位置插入并移动光标）
export function insertNewlineOf(bag: ComposerBarBag): void {
  bag.local.inputCtrl.addText('\n');
}

// 三键按压（发送=0 / 附件=1 / 引用=2）：scale 动画与点光源由 pressTouch/pressEffect 统一驱动
export function onBtnTouchOf(bag: ComposerBarBag, idx: number, e: TouchEvent): void {
  pressTouch(bag.uiCtx(), e, bag.local.btnLatch, (v: boolean): void => {
    bag.setBtnPressed(v ? idx : -1);
  });
}

// 按文本换行测量算输入内容区高度（每次输入变化 / 宽度变化时调用）。
// 官方口径：带布局约束（constraintWidth）的文本测量用 MeasureUtils.measureTextSize
//（静态 measureText 只测单行宽，约束不生效），返回值单位 px → px2vp 换算。
// 高度公式：单行 = 基线 50，每多一行加一个测量行高，封顶 5 行（maxLines(5, SCROLL)
// 同口径）；160ms EaseOut 过渡：栏体（barHeight）、磨砂背板、列表留白、回底按钮、
// 胶囊上方浮层偏移随 inputBlockH 同一状态量联动，一次过渡全部跟手
export function refreshDraftHOf(bag: ComposerBarBag, value: string): void {
  const base: number = UiTokens.chatComposerBarInner;
  if (value.length === 0 || bag.local.inputFieldW <= 0) {
    if (bag.getBlockH() !== base) {
      bag.setBlockH(base);
    }
    return;
  }
  const oneVal: Length | undefined = bag.uiCtx().getMeasureUtils().measureTextSize({
    textContent: '测',
    constraintWidth: bag.local.inputFieldW,
    fontSize: UiTokens.fsBody
  }).height;
  const totalVal: Length | undefined = bag.uiCtx().getMeasureUtils().measureTextSize({
    textContent: value,
    constraintWidth: bag.local.inputFieldW,
    fontSize: UiTokens.fsBody
  }).height;
  const oneVp: number = typeof oneVal === 'number' ? bag.uiCtx().px2vp(oneVal) : 0;
  const totalVp: number = typeof totalVal === 'number' ? bag.uiCtx().px2vp(totalVal) : 0;
  const per: number = oneVp > 0 ? oneVp : totalVp;
  const lines: number = per > 0 ? Math.max(1, Math.round(totalVp / per)) : 1;
  const capped: number = Math.min(lines, 5);
  const next: number = base + per * (capped - 1);
  if (Math.abs(next - bag.getBlockH()) < 0.5) {
    return;
  }
  bag.uiCtx().animateTo({ duration: 160, curve: Curve.EaseOut }, (): void => {
    bag.setBlockH(next);
  });
}

// 物理键盘键语义（onKeyEvent since 15）：返回 true = 已消费（不再交给输入法）。
// 键语义对齐 Web RoomChat handleKeyDown：Enter 发送 / Shift+Enter 换行；Esc 按
// 优先级 关提及弹层 → 取消回复 → 取消编辑（清稿）；提及弹层开启时 Enter/Tab 确认
// 当前候选、↑/↓ 切换候选
export function handleKeyOf(bag: ComposerBarBag, e: KeyEvent): boolean {
  const code: number = e.keyCode;
  if (code === KeyCode.KEYCODE_SHIFT_LEFT || code === KeyCode.KEYCODE_SHIFT_RIGHT) {
    bag.local.shiftHeld = e.type === KeyType.Down;
    return false;
  }
  // 仅物理键盘产生 KeyEvent（软键盘按键不经过本分支）；其余按键只在抬起时
  // 处理，防按下/抬起双触发
  if (e.type !== KeyType.Up) {
    return false;
  }
  const shifted: boolean = bag.local.shiftHeld;
  if (bag.ctx.getMentionCands().length > 0) {
    if (code === KeyCode.KEYCODE_DPAD_UP) {
      moveMentionCore(bag.ctx, -1);
      return true;
    }
    if (code === KeyCode.KEYCODE_DPAD_DOWN) {
      moveMentionCore(bag.ctx, 1);
      return true;
    }
    if (code === KeyCode.KEYCODE_TAB) {
      confirmMentionAtIndexCore(bag.ctx);
      return true;
    }
    if (code === KeyCode.KEYCODE_ESCAPE) {
      closeMentionCore(bag.ctx);
      return true;
    }
    if (code === KeyCode.KEYCODE_ENTER) {
      if (shifted) {
        insertNewlineOf(bag);
      } else {
        confirmMentionAtIndexCore(bag.ctx);
      }
      return true;
    }
  }
  if (code === KeyCode.KEYCODE_ESCAPE) {
    if (bag.ctx.getReplyTo() !== null) {
      bag.ctx.sinks.setReplyTo(null);
      return true;
    }
    if (bag.ctx.getEditing() !== null) {
      bag.ctx.sinks.setEditing(null);
      setDraftValueCore(bag.ctx, '');
      return true;
    }
  }
  if (code === KeyCode.KEYCODE_ENTER) {
    if (shifted) {
      insertNewlineOf(bag);
      return true;
    }
    void handleSendCore(bag.ctx);
    return true;
  }
  return false;
}

// 附件键：透明底、不挂点光源——按压反馈 = 跟手 scale 收缩 + 胶囊材质 lightEffect 光斑
@Builder
export function attachBtnOf(bag: ComposerBarBag) {
  Button() {
    if (bag.attachBusy) {
      LoadingProgress()
        .width(20)
        .height(20)
        .color(accentColor(bag.isDark))
    } else {
      Image($r('app.media.icon_add_file'))
        .width(20)
        .height(20)
        .fillColor($r('app.color.text_secondary'))
        .draggable(false)
    }
  }
  .type(ButtonType.Normal)
  .width(40)
  .height(40)
  .padding(0)
  .backgroundColor(Color.Transparent)
  .borderRadius(20)
  .stateEffect(false)
  .scale({ x: bag.btnPressed === 1 ? PRESS_SCALE : 1, y: bag.btnPressed === 1 ? PRESS_SCALE : 1 })
  .onTouch((e: TouchEvent): void => {
    onBtnTouchOf(bag, 1, e);
  })
  .onClick((): void => {
    if (!bag.attachBusy && !bag.sendBusy) {
      void handleAttachCore(bag.ctx);
    }
  })
  .margin({ right: 8 })
}

// 发送键（保留 A 原样式：40 圆钮 + accent 图标 + 不可发时弱化底；不采用参照文字按钮）。
// 实底一律不透明——不用 enabled(false)（框架禁用态压到约 48%）、不用 opacity
//（alpha 被底衬影响发虚），弱化态用不透明混色表达；显式关掉沉浸材质（Material.empty），
// 材质层不盖在实底上；按压 = scale + 点光源
@Builder
export function sendBtnOf(bag: ComposerBarBag) {
  Button() {
    Image($r('app.media.send'))
      .width(18)
      .height(18)
      .fillColor(Color.White)
  }
  .type(ButtonType.Normal)
  .width(40)
  .height(40)
  .padding(0)
  .borderRadius(20)
  .backgroundColor(bag.canSend
    ? accentColor(bag.isDark)
    : blendHex(accentColor(bag.isDark) as string, '#000000', 0.55))
  .systemMaterial(uiMaterial.Material.empty)
  .stateEffect(false)
  .scale({ x: bag.btnPressed === 0 ? PRESS_SCALE : 1, y: bag.btnPressed === 0 ? PRESS_SCALE : 1 })
  .visualEffect(pressEffect(bag.btnPressed === 0))
  .onTouch((e: TouchEvent): void => {
    onBtnTouchOf(bag, 0, e);
  })
  .onClick((): void => {
    if (bag.canSend) {
      void handleSendCore(bag.ctx);
    }
  })
  .margin({ left: 8 })
}

// 引用工作区文件入口（仅 Team 房显示；胶囊内小键，与附件键同按压口径）
@Builder
export function refToggleBtnOf(bag: ComposerBarBag) {
  if (bag.teamName.length > 0) {
    Button() {
      Image($r('app.media.link'))
        .width(20)
        .height(20)
        .fillColor($r('app.color.text_secondary'))
    }
    .type(ButtonType.Normal)
    .width(40)
    .height(40)
    .padding(0)
    .backgroundColor(Color.Transparent)
    .borderRadius(20)
    .stateEffect(false)
    .scale({ x: bag.btnPressed === 2 ? PRESS_SCALE : 1, y: bag.btnPressed === 2 ? PRESS_SCALE : 1 })
    .onTouch((e: TouchEvent): void => {
      onBtnTouchOf(bag, 2, e);
    })
    .onClick((): void => {
      if (!bag.attachBusy && !bag.sendBusy) {
        openRefPickerCore(bag.ctx);
      }
    })
  }
}
