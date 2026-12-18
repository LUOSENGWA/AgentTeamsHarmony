/*
 * 二级页记忆（分栏下切走页签再切回来，把上次点进去的二级页放回右栏）。
 *
 * 为什么需要：换页签会把右栏的详情页一起退掉（口径同参照 App 的 Index.enterTab —— 换页签 = 换一栏内容，
 * 右栏不能留着上一个页签的详情），没有这层记忆，切回来右栏就是空的。
 *
 * 与会话页「最后打开的会话」同族语义，差别只有两点：
 *   ① 只在本次进程内有效 —— 产品口径是「打开过、点过才要记忆」，启动不恢复，故用进程内单例、不落盘；
 *   ② 只记「路由名 + 稳定标识 + 可选形态参数」，入栈参数由调用方按页面形态重建
 *      （NavPathStack 这类对象不能序列化，各页参数形态也不同）。
 */

export interface LastPage {
  route: string;  // router_map 里的页面名：chatroom / wfproject / 工作台模块页名
  key: string;    // 页面稳定标识：房间 id / 项目 runId / 模块页名
  extra: string;  // 可选形态参数：工作流详情的视图（card / topo）；其余页留空串
}

// tab = Index 页签序号：0 主页 / 1 聊天 / 2 工作流 / 3 工作台
let pages: Map<number, LastPage> = new Map<number, LastPage>();

// 账号切换/登出：清空二级页记忆（旧账号房间 id / 项目 runId 不得在切账号后自动恢复）
export function clearLastPages(): void {
  pages = new Map<number, LastPage>();
}

/** 记下某页签最后打开的二级页（key 为空视为无效，不覆盖已有记忆）。 */
export function rememberPage(tab: number, route: string, key: string, extra: string = ''): void {
  if (key.length === 0) {
    return;
  }
  pages.set(tab, { route: route, key: key, extra: extra });
}

export function recallPage(tab: number): LastPage | null {
  return pages.has(tab) ? pages.get(tab) as LastPage : null;
}
