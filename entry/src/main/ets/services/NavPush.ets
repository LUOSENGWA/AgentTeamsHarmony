/*
 * 路由入栈的统一入口（同一目标去重）。
 *
 * 为什么不用平台自带的单例模式：SDK（ets/component/navigation.d.ts，since 12）的
 * pushPath(info, { launchMode }) 有 MOVE_TO_TOP_SINGLETON / POP_TO_SINGLETON 两种单例语义，
 * 但两者的判重键都只是 **路由名**（"栈中已存在同名 NavDestination 则移到栈顶 / 弹到该页"）。
 * 本工程所有会话共用同一个注册路由名（router_map 的 'chat'），按名判重会把 A 会话当成 B 会话的
 * 同一页 —— 点开另一个会话反而回到已打开的那个。故这里按「路由名 + 入栈参数」判重：
 *   · 同目标已在栈顶     → 忽略本次入栈（连点同一项不再叠出多份页面）；
 *   · 同目标在栈中更深处 → 弹回该页（等价平台单例语义，但多带了会话 id / 模块 key 这一维）；
 *   · 栈中没有该目标     → 正常入栈。
 * 判重位置与官方口径一致：FAQ《从系统卡片跳转app页面，重复多次进入导致需要多次才能返回》
 * (faqs-arkui-858) 给出的修改建议即"入栈前判断目标是否已在栈顶，在则不再 push 新的页面"。
 *
 * 判重键 = 路由名 + 参数中基本类型字段（见 routeKeyOf）。参数里常带 NavPathStack 这类运行时对象，
 * 它们不做键的一部分；键整体取不到时退化为只按路由名判重——对登录 / 部署这类"同页只应存在一份"
 * 的页面，按名判重仍是正确行为。
 */

/** 路由入栈（带同目标去重）。param 省略时按路由名判重。 */
export function pushRoute(stack: NavPathStack, name: string, param?: Object): void {
  const names: string[] = stack.getAllPathName();
  const key: string = routeKeyOf(name, param);
  for (let i = names.length - 1; i >= 0; i--) {
    if (names[i] !== name || routeKeyOf(names[i], paramAt(stack, i)) !== key) {
      continue;
    }
    if (i === names.length - 1) {
      return;
    }
    stack.popToIndex(i);
    return;
  }
  stack.pushPath({ name: name, param: param });
}

/*
 * 单实例路由「换窗」（分栏右栏换目标不换壳）：新目标先入栈覆盖，转场结束后再删同名旧页。
 *
 * 分栏下「点开另一个目标」应当是换窗口 —— 右栏换成新目标、返回直接回到空态；把新目标叠在旧目标
 * 之上会让窗口越堆越多、返回链路越走越长（现象：「切换逻辑不对」）。
 *
 * 为什么不是 pop 再 push（旧 pushRouteReplace）：删除旧页会让它先播一遍「退出」（向右滑走），
 * 而它此刻压在新页之上 —— 观感是「旧的往右跑、新的像在底下被加载」（现象：方向反了）。
 * 改成「新页先整个盖上去、补间走完再把旧页删掉」，看到的才是「新页覆盖旧页、旧页随后销毁」。
 *
 * 为什么不直接用 replacePath：它只替换栈顶页面的**路由信息**，同名页的 NavDestination 实例会被复用，
 * 页面取不到新参数（官方 NavDestination 文档：replacePath / replaceDestination 不触发 onNewParam，
 * 实例复用又不会再走 aboutToAppear）—— 现象即「点另一条内容，右栏不变」；
 * 官方 FAQ faqs-arkui-538《分栏模式下，页面切换无响应》同源。
 *
 * 判重与 pushRoute 同一口径（路由名 + 参数基本类型字段）：栈顶已是同一目标则不动。
 * 单栏（手机竖屏）下同样安全：同名家族只保留一份，返回直接回到列表页。
 */
export function swapRoute(stack: NavPathStack, name: string, param?: Object): void {
  const names: string[] = stack.getAllPathName();
  const top: number = names.length - 1;
  if (top >= 0 && names[top] === name
    && routeKeyOf(name, paramAt(stack, top)) === routeKeyOf(name, param)) {
    return;
  }
  stack.pushPath({ name: name, param: param });
  setTimeout((): void => {
    dropSameNameBelowTop(stack, name);
  }, SLIDE_COVER_MS + 80);
}

// 删掉栈中「同名但不是栈顶」的页（栈顶是本轮刚入栈的新页，绝不能动）；从下往上删不影响前面索引。
function dropSameNameBelowTop(stack: NavPathStack, name: string): void {
  const names: string[] = stack.getAllPathName();
  const top: number = names.length - 1;
  for (let i = top - 1; i >= 0; i--) {
    if (names[i] === name) {
      stack.removeByIndexes([i]);
    }
  }
}

/*
 * 同层家族「跨路由名」换窗（分栏右栏只放一份该家族的详情页）。
 *
 * 与 swapRoute 的分工：swapRoute 只删**同名**页，适用于「同路由名家族」（聊天房间、工作流项目详情）；
 * 本函数用于**同层但不同路由名**的家族 —— 工作台的 6 个模块页（artifacts / team / skills /
 * knowledge / ops / models）、首页的设置与自检入口，业务上都是「一个 hub 的一层入口」，
 * 但本工程它们是 6 个独立路由名，按名换窗删不掉彼此（现象：左栏连点两个模块，右栏叠两层，
 * 返回要按两次）。
 *
 * 方向与 swapRoute 同配方（方向反了的修正）：**新页先入栈整个盖上去、
 * 转场补间走完再删掉栈中除栈顶外的全部旧页**——先 pop 再 push 会让旧页先播「退出」（向右滑走），
 * 观感是「旧的往右跑、新的像在底下被加载」。终态不变：右栏只剩该家族一份详情页，
 * 返回直接回到 hub / 根。
 *
 * 单栏（手机竖屏）下终态同样成立：栈里只剩该家族详情页一层，返回回根——
 * 与深链调用方「弹栈到根 + 压页」的预期一致。
 *
 * 判重（与 pushRoute / swapRoute 同一口径，路由名 + 参数基本类型字段）：**栈顶已是同一
 * 目标 → 直接返回（不 push、不 drop）**——管理页连点同一入口不再叠出多份页面实例、
 * 也不重复发数据请求（此前无条件 push 的「重复点击重发打开」根因）。栈中更深有同目标
 * 但栈顶不是它：仍按 swap 语义换窗（push 新页 + 整层 drop），不用 popToIndex——
 * swap 是换窗不是回退；dropLayerBelowTop 清掉栈顶之下整层，更深处的同名旧页随层
 * 删除、不会堆积。
 */
export function swapLayerRoute(stack: NavPathStack, name: string, param?: Object): void {
  const names: string[] = stack.getAllPathName();
  const top: number = names.length - 1;
  if (top >= 0 && names[top] === name
    && routeKeyOf(name, paramAt(stack, top)) === routeKeyOf(name, param)) {
    return;
  }
  stack.pushPath({ name: name, param: param });
  setTimeout((): void => {
    dropLayerBelowTop(stack);
  }, SLIDE_COVER_MS + 80);
}

// 删掉栈中「栈顶之下」的全部页（栈顶是本轮刚入栈的新页，绝不能动）；从下往上删不影响前面索引。
function dropLayerBelowTop(stack: NavPathStack): void {
  const top: number = stack.size() - 1;
  for (let i = top - 1; i >= 0; i--) {
    stack.removeByIndexes([i]);
  }
}

/*
 * 二级页转场：整页自右水平覆盖进来，退出时滑回右侧（push/pop 同向）。
 *
 * 为什么不用 systemTransition 的默认档：分栏下那套动的是"内容区左边缘 0 → 分栏位"，观感是从
 * 左侧摊过来（现象：「方向反了」；同一表单栏下（手机竖屏）方向是对的）。官方口径里系统转场不满意时
 * 应改用 customTransition（NavDestinationTransitionDelegate：delegate 里先把页面摆到入场位，
 * 再在 transition.event 内改状态，由框架按 duration/curve 补间）。
 * x 用百分比：入场 100% = 页面先停在右侧屏外 → 补间到 0（自右向左覆盖）；出场反向滑回右侧。
 * 每个二级页各自持有 @State pageX（页面私有状态），本函数只负责"何时摆到哪"，便于共用同一套方向。
 */
export function slideCoverTransition(op: NavigationOperation, isEnter: boolean,
  setX: (v: string) => void): Array<NavDestinationTransition> | undefined {
  const offscreen: string = '100%';
  const home: string = '0%';
  let from: string = home;
  let to: string = home;
  if (op === NavigationOperation.PUSH) {
    if (isEnter) {
      from = offscreen;
    }
  } else if (op === NavigationOperation.POP) {
    if (!isEnter) {
      to = offscreen;
    }
  }
  setX(from);
  const step: NavDestinationTransition = {
    duration: SLIDE_COVER_MS,
    delay: 0,
    curve: Curve.Friction,
    event: (): void => {
      setX(to);
    }
  };
  return [step];
}

// 二级页水平覆盖转场时长（ms）：与系统 push 同档（略快于 pop 的观感更利落）
const SLIDE_COVER_MS: number = 320;

/*
 * NavDestination 自己的返回处理：把本页出栈并消费返回事件（返回 true）。
 * 为什么每个二级页都要挂：HDS 标题栏左上角的返回按钮与系统侧滑都只投递到**当前 NavDestination 的
 * onBackPressed 回调**（官方 FAQ faqs-arkui-1117：该回调"支持拦截系统侧滑及 NavDestination 标题栏的
 * 返回事件"）。页面没挂它时，标题栏返回按钮点了没有反应（观察到：工作台/社区二级页），
 * 而根页的 onBackPress 只兜住系统返回键 —— 两条入口都要各归其位。
 */
export function popSelfOnBack(stack: NavPathStack | null): boolean {
  if (stack !== null && stack.size() > 0) {
    stack.pop();
  }
  return true;
}

function paramAt(stack: NavPathStack, index: number): Object | undefined {
  try {
    const raw: Object | undefined = stack.getParamByIndex(index) as Object | undefined;
    return raw;
  } catch (e) {
    return undefined;
  }
}

/*
 * 判重键 = 路由名 + 参数中**基本类型字段**的排序拼接。
 * 只用基本类型：入栈参数里常带 NavPathStack 这类运行时对象（页面拿它继续导航），它们不可序列化、
 * 每次也都是新引用；若把整个参数 JSON 化，键会在同一路由名下退化成相同值 —— 于是"点另一条内容"
 * 被判成"重复打开同一项"而不再入栈（分栏下即右栏不换内容）。基本类型字段恰好就是业务身份
 * （会话 id / 内容 id / 模块 key），用它做键才能把"同一目标"和"同路由名的不同目标"分开。
 */
function routeKeyOf(name: string, param: Object | undefined): string {
  if (param === undefined) {
    return name;
  }
  if (typeof param === 'string') {
    return `${name}|${param as string}`;
  }
  const parts: string[] = [];
  try {
    const rec: Record<string, Object> = param as Record<string, Object>;
    const keys: string[] = Object.keys(rec);
    for (let i = 0; i < keys.length; i++) {
      const v: Object = rec[keys[i]];
      if (typeof v === 'string') {
        parts.push(`${keys[i]}=${v as string}`);
      } else if (typeof v === 'number') {
        parts.push(`${keys[i]}=${(v as number).toString()}`);
      } else if (typeof v === 'boolean') {
        parts.push(`${keys[i]}=${(v as boolean).toString()}`);
      }
    }
  } catch (e) {
    return name;
  }
  parts.sort();
  return `${name}|${parts.join('&')}`;
}
