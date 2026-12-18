/*
 * 统一 UI token —— 全 tab 共用的间距/圆角/字号梯度。
 * 标题栏几何（测量口径，密度 3.5px/vp，屏幕坐标从 y=0 全出血起算）：
 *   HDS 标题栏本体 = 状态栏下沿 39vp + 标题栏 112vp → 下缘 151vp（测量值 528px）；
 *   topInset = 标题栏下缘 151 + 8 呼吸边距（其余 tab 内容起点；旧值 130 时
 *     页头内容顶压在标题栏下 21vp）；
 *   agentsTopInset = 标题栏下缘 151 + 搜索条区 52 + 8 呼吸边距（测量值搜索条底 710px=203vp，
 *     旧值 182vp 会让满宽搜索胶囊压住智能体卡顶部 21vp）。
 */

export class UiTokens {
  static readonly pageHMargin: number = 16;   // 页面水平边距（卡片左右留白）
  static readonly cardRadius: number = 14;    // 卡片圆角
  static readonly cardPad: number = 14;       // 卡片内边距
  static readonly cardVGap: number = 8;       // 卡片垂直间距
  static readonly chipRadius: number = 6;     // 小标签圆角
  static readonly topInset: number = 159;     // 其余 tab 内容起点 = 标题栏下缘 151 + 8 呼吸边距（vp 密度无关，手机/平板同值）
  // 二级页（HdsNavDestination）内容起点 = 状态栏高 + 栏体 56 + 11 呼吸；
  // 初值 106 = 状态栏 39 + 56 + 11（与 ArtifactsPage 106 spacer 同测量值，手机竖屏口径）。
  // 动态部分：状态栏/避让区高度随窗口模式切换（平板↔电脑）、旋转、折叠屏开合而变化
  //（官方 imm-03：getWindowAvoidArea 只是初始快照，必须 on('avoidAreaChange') 实时更新，
  // 否则内容被系统栏遮挡）→ EntryAbility 读初始快照 + 监听变化，px2vp 后写回
  //（refreshAvoidInsets / setInsets）。避让区变化必伴窗口尺寸变化，二级页 onAreaChange
  // 触发的重渲染会重读本 getter，取到新值。
  private static _secondaryTopInset: number = 106;
  static get secondaryTopInset(): number {
    return UiTokens._secondaryTopInset;
  }
  // 带标题栏搜索条（bottomBuilder 52）的二级页内容起点 = 106 + 52
  static readonly secondaryStripTopInset: number = 158;
  // 双行工具条（搜索行 + 分类连排行，栏高 94）的内容起点 = 栏体 106 + 94
  static readonly secondaryStripTopInsetTall: number = 200;
  // 二级页底部留白 = 导航指示器（手势条）避让区高度；初值 24 = 手机竖屏测量值。
  // 同 secondaryTopInset 由 EntryAbility 动态更新；无手势条形态（三键导航 / PC 窗口）为 0。
  // （二级页不用 bottomInset —— 那给根页悬浮 tab 栏让位）
  private static _secondaryEndInset: number = 24;
  static get secondaryEndInset(): number {
    return UiTokens._secondaryEndInset;
  }

  // 二级页两个 inset 的动态写入口（唯一调用方 = EntryAbility 的避让区刷新，单位 vp；
  // px→vp 由调用方经 UIContext.px2vp 完成，不手工除密度）。
  // top 非正数视为无效快照保留旧值；bottom 允许 0（无手势条形态）。
  static setInsets(topVp: number, bottomVp: number): void {
    if (topVp > 0) {
      UiTokens._secondaryTopInset = topVp;
    }
    if (bottomVp >= 0) {
      UiTokens._secondaryEndInset = bottomVp;
    }
  }
  // 聊天详情页底部避让：悬浮输入胶囊（本体 58vp）浮在消息层之上且贴底，
  // 故消息列表与 composer 上方的审批卡/待发附件/错误行都要按此留白，否则会被胶囊压住
  // （测量：胶囊顶 y2489px，屏幕底 2832px → 需 104vp，取 108vp 留呼吸）
  static readonly chatComposerInset: number = 108;
  // 消息列表末尾留白：除悬浮输入胶囊外，还要让出浮在胶囊**之上**的会话运行状态条（模型/循环/审批
  // 三枚芯片），否则滚到底时最后一行（例如回合末的文件清单卡）会被状态条压住
  //（测量：芯片带 y2482..2559px，末行下沿 2598px → 被盖住）
  static readonly chatListEndInset: number = 142;
  // 悬浮输入胶囊本体高度 = 内边距 8×2 + 控件 42（显式给高，视效组件按百分比取高时依赖父容器确定尺寸）
  static readonly chatComposerHeight: number = 58;
  // 悬浮页签栏内容区高（测量栏体 203px → 内容区 175px = 58 - 栏体自身 8vp 留白）
  static readonly chatComposerBarInner: number = 50;
  // 状态条与输入胶囊之间的间距（贴紧输入框：留 3vp）
  static readonly chatRuntimeRowGap: number = 3;
  // 输入胶囊底边距屏幕底的距离（barFloatingStyle.barBottomMargin，状态条定位需用到）
  static readonly chatComposerBottomMargin: number = 12;
  static readonly titleSearchStripH: number = 52;  // 智能体页标题栏搜索条区高度（bottomBuilder 叠加在 FREE 标题栏之上）
  // 智能体页内容起点 = 标题栏下缘 151 + 搜索条 52 + 8 呼吸边距（测量值：≤203vp 时搜索胶囊压住卡片）
  // 该值同时作为 List 首项占位（spacer）高度：内容可滚到标题栏/搜索条之下（沉浸 + 渐变模糊生效前提）
  static readonly searchStripTopInset: number = 211;
  // 智能体页标题栏进度映射：List 偏移 0→144vp 映射 p 0→1（用于收起键盘等）
  static readonly agentsHeaderScrollVp: number = 144;
  // —— 智能体页列表几何（测量口径，决定「首行卡碰到搜索框」的标题接管时刻）——
  static readonly agentsCardItemH: number = 120;   // 当前卡 item 高（卡 108 + 下边距 12）
  static readonly agentsSectionH: number = 38;     // 「全部智能体」段头 item 高（代码内显式定高，保证几何确定）
  static readonly agentsRowGap: number = 8;        // 行卡上边距（AgentRow margin top）
  // 首行卡可见顶（内容偏移 vp）= spacer 211 + 卡 item 120 + 段头 38 + 行上边距 8（测量值 377vp）
  static readonly agentsFirstRowTop: number = 211 + 120 + 38 + 8;
  // MINI 标题栏下缘（状态栏下沿 39 + MINI 标题 56 + 搜索条 52，测量值 514px=146.9vp）：
  // 首行卡顶越过此线 = 「碰到搜索框」→ 标题切换为智能体名称
  static readonly titleBarMiniBottom: number = 147;
  static readonly titleGap: number = 12;      // 页标题与内容间距
  static readonly bottomInset: number = 96;   // 底部悬浮 tab 栏（barBottomMargin 28 + 栏高 ~64 + 缓冲），滚动内容末项防遮挡
  // 根页页签 List 尾占位 = 悬浮 tab 栏顶（barBottomMargin 28 + 栏高 ~64 = 92）+ 28vp 底边回弹缓冲：
  // 底边 Spring 回弹时内容块整体下移，缓冲吸收位移使末卡不被顶入悬浮栏
  //（官方 faqs-arkui-1101 口径：底部 padding 大于 TabBar 高度；QwenPaw 参照 App 页签页同款留白公式）
  static readonly tabPaneBottomInset: number = 120;
  // 社区页标题栏工具条（bottomBuilder）：分段（推荐/最新）+ 发布 一行（52）+ 分类胶囊一行（44），容器透明
  static readonly communityStripH: number = 96;
  // 社区页内容起点 = 标题栏下缘 151 + 工具条 96 + 8 呼吸边距（List 首项 spacer 占位）
  static readonly communityTopInset: number = 151 + 96 + 8;

  // 标题接管判定（唯一口径，Index/AgentsTab 共用）：首行智能体卡可见顶越过 MINI 标题栏 + 搜索条下缘
  // = "列表第一个智能体卡片碰到搜索框"
  static nameTakeover(yOffsetVp: number): boolean {
    return (UiTokens.agentsFirstRowTop - yOffsetVp) <= UiTokens.titleBarMiniBottom;
  }

  // 字号梯度
  static readonly fsTitle: number = 18;
  static readonly fsBody: number = 15;
  static readonly fsSecondary: number = 13;
  static readonly fsCaption: number = 12;
  static readonly fsChip: number = 11;
}
