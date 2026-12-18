/*
 * 半模态开关闸门（bindSheet 专用）—— 只决定「何时开」，不持有业务字段。
 *
 * 为什么需要它：bindSheet 的 isShow 若用 $$ 双向绑定，用户以返回键 / 下拉 / 遮罩关闭面板时，
 * 框架会在**回退动画结束**时把 isShow 写回 false。若紧接着请求打开另一张面板，
 * 这次回写会把新面板关掉 —— 表现为「新弹窗弹一下就退出」
 * （日志实证：req-open 之后 286ms 出现一次非本组件发起的 shown=false）。
 *
 * 结构性做法（不靠延时兜底）：
 *   ① isShow 单向传入 bindSheet（框架不再回写组件状态）；
 *   ② 用框架回调维护「回退动画进行中」：onWillDisappear 置位、onDisappear 收尾；
 *      回退动画期间到来的打开请求只登记排队，等 onDisappear 再开；
 *   ③ 排队判据只用框架给的 closing，不依赖组件自己的 isShow 值，
 *      避免自置状态与真实面板不同步时把后续打开永久挡在队列里；
 *   ④ options 记忆化：同一 gate 反复渲染返回同一个 options 对象（闭包仅在创建时绑定一次）——
 *      「开了立刻被关」的根因：每次渲染生成全新 options（含全新闭包），bind* 重挂载，
 *      框架把刚打开的面板销毁（on-will-appear 后 0–6ms 即 on-will-disappear）。
 * 面板内容由组件自己的字段（editor / editingJob 等）承载：请求时先落字段，排队只影响打开时机。
 */

import { promptAction } from '@kit.ArkUI';

import { SheetDiag } from './SheetDiag';

export class SheetGate {
  // 门闩/面板的日志来源标签（SHEET_DBG 证据链定位是哪张面板）
  readonly label: string;
  private queued: boolean = false;
  private closing: boolean = false;
  private closingAt: number = 0;

  constructor(label?: string) {
    this.label = label === undefined ? 'sheet' : label;
  }

  // 回退动画开始：onWillDisappear（框架主导的返回键/下拉/遮罩关闭）与程序化关闭都走这里
  beginClose(): void {
    this.closing = true;
    this.closingAt = Date.now();
  }

  // 请求打开：true = 调用方可立即置 isShow=true；false = 已排队，等 onDisappear 再打开。
  // 宽限期自愈：「回退中」只为了避免在回退动画期间拉起新面板（测量框架回写约 286ms 后才到），
  // 而面板回退动画不会超过几百毫秒 —— 超过宽限期仍停在 closing，只可能是"关闭动画结束后又被置位"
  // 的残留（此时排队的打开请求永远等不到 onDisappear），按可开处理，不再把后续打开卡死。
  request(): boolean {
    if (this.closing && Date.now() - this.closingAt < CLOSE_GRACE_MS) {
      this.queued = true;
      SheetDiag.log('open-request:queued', this.label);
      return false;
    }
    this.closing = false;
    this.queued = false;
    SheetDiag.log('open-request:granted', this.label);
    return true;
  }

  // onDisappear：回退动画结束 → true = 有排队的打开请求（调用方置 isShow=true），false = 复位
  settled(): boolean {
    this.closing = false;
    const q: boolean = this.queued;
    this.queued = false;
    return q;
  }
}

// 回退宽限期（ms）：小于它才认为"回退动画可能还在跑"，超过即视为残留状态
const CLOSE_GRACE_MS: number = 700;

/*
 * options 记忆化条目：bind* 拿到同一个 options 对象即不重挂载（框架不销毁已打开面板），
 * 故同一 gate 的反复渲染必须返回同一对象；同 label 被新 gate 实例接管（宿主页面重建）时
 * 丢弃旧条目、按新闭包重建，避免旧组件的状态被写回。
 */
class SheetOptionsEntry {
  gate: SheetGate;
  options: SheetOptions;

  constructor(gate: SheetGate, options: SheetOptions) {
    this.gate = gate;
    this.options = options;
  }
}

class CoverOptionsEntry {
  gate: SheetGate;
  options: ContentCoverOptions;

  constructor(gate: SheetGate, options: ContentCoverOptions) {
    this.gate = gate;
    this.options = options;
  }
}

const sheetOptionsCache: Map<string, SheetOptionsEntry> = new Map();
const coverOptionsCache: Map<string, CoverOptionsEntry> = new Map();

/*
 * 工作台各模块半模态（bindSheet）的统一外观与回调（材质统一口径：半模态=跟随 QwenPaw 主题卡色）：
 *   - backgroundColor = $r('app.color.sheet_card_bg')：base/dark 双资源随深浅色解析、切换无残色；
 *   - 不再设 systemMaterial：官方口径是材质层自带背景、设了材质后背景属性不生效，二者不可同存；
 *     产品口径定「大面半模态用主题实底卡色、小弹窗/菜单才用系统材质」，故此处取卡色。
 * 同时把开关状态同步与排队回调收在一处，各模块只传高度与写状态的闭包。
 *
 * preferCenter：宽屏（平板/PC 横屏）用居中形态 —— 官方 preferType 口径：半模态在不同宽度设备上
 * 形态能力不同；底部形态在宽屏上会铺满整屏，既没有"窗外"可点，也不像弹窗。
 * 统一口径：调用方传 `pageW >= BP_LG`（theme/Breakpoints）——宽度驱动，窄屏恒底部、宽屏恒居中。
 */
export function moduleSheetOptions(height: SheetSize | Length, gate: SheetGate,
  setShown: (shown: boolean) => void, preferCenter: boolean = false): SheetOptions {
  // 记忆化键 = gate label + 高度 + 形态：同一 gate 反复渲染返回同一对象，
  // bind* 不随重渲染重挂载、已打开面板不被框架销毁（根因见文件头 ④）
  const key: string = `${gate.label}|${String(height)}|${preferCenter}`;
  const hit: SheetOptionsEntry | undefined = sheetOptionsCache.get(key);
  if (hit !== undefined && hit.gate === gate) {
    return hit.options;
  }
  // shown 写入与面板四生命周期事件全部进 SheetDiag（hilog SHEET_DBG + files/sheet-diag.log），
  // 供「面板是否打开 / 谁把 shown 写回 false」的证据链使用。闭包在创建时一次性绑定，调用方签名不变。
  const diagShown: (shown: boolean) => void = (shown: boolean): void => {
    SheetDiag.log(shown ? 'state-true' : 'state-false', gate.label);
    setShown(shown);
  };
  const options: SheetOptions = {
    height: height,
    preferType: SheetType.BOTTOM,
    dragBar: true,
    onWillAppear: (): void => {
      SheetDiag.log('on-will-appear', gate.label);
    },
    onAppear: (): void => {
      SheetDiag.log('on-appear', gate.label);
    },
    // 框架开始回退（返回键 / 下拉 / 遮罩）→ 只标记回退中，不写 isShow：
    // 框架对已打开面板的瞬时消失也会发此回调，此处写 false 会把刚打开的面板关掉且再也回不来
    onWillDisappear: (): void => {
      SheetDiag.log('on-will-disappear', gate.label);
      gate.beginClose();
    },
    // 回退动画结束：有排队的打开请求就在此刻重新打开（此时是真实的 0→1 边沿）；
    // 否则把真实状态同步到 false，保证下次打开存在真实的 false→true 边沿
    onDisappear: (): void => {
      SheetDiag.log('on-disappear', gate.label);
      if (gate.settled()) {
        diagShown(true);
      } else {
        diagShown(false);
      }
    }
  };
  const entry: SheetOptionsEntry = new SheetOptionsEntry(gate, options);
  sheetOptionsCache.set(key, entry);
  return options;
}

/*
 * 全屏模态（bindContentCover）选项：与 moduleSheetOptions 同语义的开关闸门。
 * bindSheet 点开不显示（探针证实点击到达、选项已砍到最小），
 * 改用另一套模态 API 做 A/B —— 能显示即说明 bindSheet 链路本身失效。
 */
export function moduleCoverOptions(gate: SheetGate, setShown: (shown: boolean) => void): ContentCoverOptions {
  // 记忆化口径与 moduleSheetOptions 相同（cover 无高度/形态参数，键 = gate label）
  const key: string = gate.label;
  const hit: CoverOptionsEntry | undefined = coverOptionsCache.get(key);
  if (hit !== undefined && hit.gate === gate) {
    return hit.options;
  }
  const diagShown: (shown: boolean) => void = (shown: boolean): void => {
    SheetDiag.log(shown ? 'state-true' : 'state-false', gate.label);
    setShown(shown);
  };
  const options: ContentCoverOptions = {
    modalTransition: ModalTransition.DEFAULT,
    onWillAppear: (): void => {
      SheetDiag.log('on-will-appear', gate.label);
    },
    onAppear: (): void => {
      SheetDiag.log('on-appear', gate.label);
    },
    // 与 moduleSheetOptions 同口径：瞬时消失回调只标记回退中，不写 isShow
    onWillDisappear: (): void => {
      SheetDiag.log('on-will-disappear', gate.label);
      gate.beginClose();
    },
    onDisappear: (): void => {
      SheetDiag.log('on-disappear', gate.label);
      if (gate.settled()) {
        diagShown(true);
      } else {
        diagShown(false);
      }
    }
  };
  const entry: CoverOptionsEntry = new CoverOptionsEntry(gate, options);
  coverOptionsCache.set(key, entry);
  return options;
}

/*
 * 窗口级对话框（openCustomDialog）统一选项：与 moduleSheetOptions / moduleCoverOptions 同口径的
 * 外观与诊断入口（对话框内容外壳统一用 components/DialogFrame）。
 *
 * 本 SDK（API 26）的 CustomDialogOptions 没有 customStyle 字段，外观全部由 options 自身字段
 * 控制（d.ts @ohos.promptAction：backgroundColor 默认透明、backgroundBlurStyle 默认
 * COMPONENT_ULTRA_THICK、cornerRadius 默认 32vp、宽高默认按内容自适应且各有上限），且
 * 「blur 非 NONE 时不可同时设 backgroundColor」——因此玻璃材质/圆角/宽高在此处一次定死，
 * DialogFrame 只做布局，不再自绘背景：
 *   - width / height：容器显式定尺寸（窄屏 92% 宽、宽屏 60% 宽；高 = 窗口去安全区后的 80%）。
 *     高度必须显式定死：DialogFrame 的内容区靠 Scroll + layoutWeight(1) 收缩滚动，
 *     父容器高度不定（按内容自适应）时权重无剩余空间可分，长内容仍会被裁切不滚动；
 *   - cornerRadius 20：统一圆角（替换默认 32vp 与各页自绘圆角）；
 *   - keyboardAvoidMode：本 SDK 的全局枚举（KeyboardAvoidMode）只有 DEFAULT / NONE，取 DEFAULT
 *     （官方语义 = 键盘弹起自动避让，达到上限时压缩高度）——对话框被压缩进可见区，
 *     与 DialogFrame「内容可滚动 + 底部按钮固定」配合，保证键盘弹起时底部按钮可见可点；
 *   - alignment：窄屏贴底（手机主形态）、宽屏居中（同 moduleSheetOptions preferCenter 口径，
 *     调用方传 `pageW >= BP_LG`）；
 *   - 不注册 onWillDismiss：官方口径注册后框架须等回调内调 dismiss 才关闭，不注册 =
 *     保留默认「点窗外 / 返回键关闭」行为。
 * 与 moduleSheetOptions 不同：openCustomDialog 是命令式调用（每次打开都是新的一次），
 * 无需记忆化 options 对象。
 */
export function moduleDialogOptions(gate: SheetGate, wide: boolean, builder: () => void): promptAction.CustomDialogOptions {
  return {
    builder: builder,
    alignment: wide ? DialogAlignment.Center : DialogAlignment.Bottom,
    width: wide ? '60%' : '92%',
    height: '80%',
    cornerRadius: 20,
    backgroundBlurStyle: BlurStyle.COMPONENT_ULTRA_THICK,
    keyboardAvoidMode: KeyboardAvoidMode.DEFAULT,
    autoCancel: true,
    onWillAppear: (): void => {
      SheetDiag.log('dlg-will-appear', gate.label);
    },
    onWillDisappear: (): void => {
      SheetDiag.log('dlg-will-disappear', gate.label);
    }
  };
}

/*
 * 全屏灯箱（openCustomDialog）选项：媒体全屏浏览的窗口级全屏形态（同 SDK 无
 * customStyle 字段，外观全部由 options 自身字段控制）：
 *   - width / height '100%' + cornerRadius 0 = 铺满窗口无圆角（内容自绘黑底）；
 *   - backgroundBlurStyle NONE：全屏形态下玻璃 blur 无意义且会拖慢手势帧，
 *     置 NONE 后才可同时设 backgroundColor（官方口径：blur 非 NONE 时不可同设）；
 *   - autoCancel true：保留默认「返回键关闭」（全屏无窗外可点，点窗外不成立）。
 */
export function moduleLightboxOptions(gate: SheetGate, builder: () => void): promptAction.CustomDialogOptions {
  return {
    builder: builder,
    alignment: DialogAlignment.Center,
    width: '100%',
    height: '100%',
    cornerRadius: 0,
    backgroundColor: '#FF000000',
    backgroundBlurStyle: BlurStyle.NONE,
    autoCancel: true,
    onWillAppear: (): void => {
      SheetDiag.log('dlg-will-appear', gate.label);
    },
    onWillDisappear: (): void => {
      SheetDiag.log('dlg-will-disappear', gate.label);
    }
  };
}
