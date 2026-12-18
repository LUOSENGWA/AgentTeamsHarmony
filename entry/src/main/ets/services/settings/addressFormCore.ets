/*
 * 地址表单交互纯逻辑（真机验证 3 个交互小缺陷的修复支撑；零 ArkUI / 零 i18n / 零 IO）。
 *
 * 背景：
 *   ① http(s) 自动识别回填改值 → TextInput onChange 把「已自动识别协议并补全/兜底」提示清掉
 *      （错误提示因未改值保留）；用户手输仍应清提示。
 *   ② 设置页保持打开时从账号中心添加/登录（CONN_STORE_EVENT → reloadConn → refreshConfig 非保存
 *      路径）：表单本无未保存输入，却因程序化回填的回显把 `formDirty` 置脏（或保存闸/保存中），
 *      外部事件只同步 stored 标记 → 地址表单（外网槽等）不回填，退出重进才恢复。
 *   ③ 切地址模式/填法/鉴权后旧校验/登录错误文案残留（如固定外网失败文案切自动后仍挂着）。
 *
 * 本模块只收口「可判定的纯决策」，UI/状态操作仍在页面壳与 AccountCenter（便于真机一致）：
 *   - `addressChangeKind`：TextInput onChange 的值变更分类（无变化/识别回填回显/用户手输）；
 *     `no-op` 与 `echo` 都不清识别提示、不清 stored、不标脏；只有 `user` 才清提示/清旧错/标脏。
 *   - `shouldApplyExternalConfig`：外部配置变更（或刷新）是否全量回填——页面自身显式动作
 *     （forceBackfill=true）恒回填；外部事件仅当表单干净（无未保存输入、无保存闸/保存中、
 *     非初始加载）才回填；脏表单只同步 stored 标记（不抹未保存输入，不引入保存覆盖风险）。
 */

// 地址输入 onChange 变更分类（'' 以外的稳定字符串枚举）
export const ADDR_CHANGE_NONE: string = 'none'; // 新值 == 当前状态值 → 程序化回填/回显（无变化）
export const ADDR_CHANGE_ECHO: string = 'echo'; // 新值 == 刚回填的识别结果 → 回填回显（落值但不重置提示）
export const ADDR_CHANGE_USER: string = 'user'; // 用户改值 → 清识别提示/旧错误，标脏

// 地址输入变更分类：
//   - incoming === current：状态已反映的回显/无变化（no-op；不清提示/stored/错误/不标脏）；
//   - incoming === detectAppliedValue（非空）：识别回填的 onChange 回显先于状态反映（echo；
//     只落值，不清提示/stored/错误/不标脏）；
//   - 其它：用户手输/改值（user；清提示、清旧错、标脏，已存凭据按原地址规则失效）。
export function addressChangeKind(currentUrl: string, incomingUrl: string,
  detectAppliedValue: string): string {
  if (incomingUrl === currentUrl) {
    return ADDR_CHANGE_NONE;
  }
  if (detectAppliedValue.length > 0 && incomingUrl === detectAppliedValue) {
    return ADDR_CHANGE_ECHO;
  }
  return ADDR_CHANGE_USER;
}

// 外部配置变更 / 重读是否全量回填表单：
//   - forceBackfill=true：页面自身显式动作（保存/登录/导入/409 取消/重试）恒回填；
//   - 否则仅当表单干净：无未保存输入（!formDirty）、不在保存闸（!saveGate）、非保存中
//     （!saving）、非初始加载（!initialLoad）→ 全量回填（入口双槽/分地址/鉴权/模式/stored）；
//   - 脏表单/保存闸内/保存中/初始加载中 → 只同步 stored 标记（不抹未保存输入，不抢跑覆盖）。
export function shouldApplyExternalConfig(forceBackfill: boolean, formDirty: boolean,
  saveGate: boolean, saving: boolean, initialLoad: boolean): boolean {
  if (forceBackfill) {
    return true;
  }
  return !formDirty && !saveGate && !saving && !initialLoad;
}
