#!/usr/bin/env node
/*
 * 仓内自测入口：
 *   node scripts/selftest/run.mjs            # 跑全部套件（gate 调用）
 *   node scripts/selftest/run.mjs 01 03      # 只跑指定前缀（调试用）
 *
 * 口径：纯 Node 24、不联网、不需要设备；不绑定 git diff / 提交号。
 * 覆盖（关键不变量迁入仓内，另含回归）：
 *   01-request-scope    请求层作用域隔离（inflightGets 跨账号 / cancelTask 新路由唯一发送（EOL） / /me 迟到写）
 *   02-security-storage 存储作用域、凭据 vault wire、RDB 加密、导出 v3 真加密、日志脱敏
 *   03-roles-account    L1/L2 归一、teamScope 门控、AccountStore 级别/旧 token、账号摘要、i18n
 *   04-reuse-people     去重与共享核心不变量、@Builder 选中态回归
 *   05-account-address  统一入口内/外网双槽、地址模式、账号地址配置、http(s) 自动识别
 *   06-address-auth     每地址鉴权/认证模式、scope 口径（auth/mode 不改 scope）、账号按地址凭据
 *   07-pages-split      通知中心 + 个人文件两页拆分行为保持（old-vs-new 真执行 + 结构不变量）
 *   08-home-worker-split HomePane + TeamWorkerDetail 拆分行为保持（old-vs-new 真执行 + 结构不变量）
 *   09-address-mode-interactions 识别提示生命周期 / 外部配置干净表单回填 / 切模式清错（真处理器执行 + 接线）
 *   10-panels-split     RuntimeUpgradePanel + RoomDetailPage + WorkflowBoard + TeamManagerPane 拆分行为保持（old-vs-new 真执行 + 结构不变量）
 *   11-chat-env-teams   AtChat + WorkerEnvPanel + AtLocalTeams 拆分行为保持（old-vs-new 真执行 + 结构不变量）
 *   12-store-splits     AccountStore + ConnectionStore 拆分行为保持（old-vs-new 真执行 + 结构不变量）
 *   13-cli-i18n         CLI catalog/preset 文案 i18n 化不变量（键数 3508（终态）/ 258 新键配对 /
 *                       base 值逐字中文 / en 无 CJK / 服务文件 CJK 字面量归零 / $r 引用全可解析）
 *   14-account-security-i18n 安全/账密/导出/存储 9 服务文件 i18n 化不变量
 *                       （键数 3508（终态）/ 113 新键配对+逐字 / 此前 3407 键集 SHA 钉（经 I18N_HYGIENE_REMOVED_KEY_NAMES 还原 + RESIDUAL_TEXT_NEW_KEY_NAMES 排除）/
 *                       文件族 CJK 字面量 = 豁免数 20 / $r 引用全可解析 / L316 结构化修复）
 *   15-selfcheck-probe-i18n selfcheck/probe/verify 3 服务文件 i18n 化不变量
 *                       （键数 3508（终态）/ 90 新键配对+逐字 / 此前 3520 键集 SHA 钉（经 I18N_HYGIENE_REMOVED_KEY_NAMES 还原 + RESIDUAL_TEXT_NEW_KEY_NAMES 排除）/
 *                       3 文件 CJK 字面量归零 / $r 引用全可解析 /
 *                       verifyToastFailText 判定源结构化替换（zh 等价见套件 18））
 *   16-local-backend-i18n 本地后端 19 服务文件 i18n 化不变量
 *                       （键数 3508（终态）/ 162 新键显式清单配对+逐字 / 此前 3610 键集 SHA 钉（经 I18N_HYGIENE_REMOVED_KEY_NAMES 还原 + RESIDUAL_TEXT_NEW_KEY_NAMES 排除）/
 *                       19 文件 CJK 字面量 = 逐文件豁免数 11（EOL 后 AtLocalOps 6→4）/ $r 引用全可解析（235 处）/
 *                       判定源保持不动（teamsParse 同源迁移除外，已证等价；
 *                       verifyToastFailText 判定源结构化替换，zh 等价见套件 18））
 *   17-services-i18n    其它服务层残留硬编码中文 i18n 化不变量（服务层收官批）
 *                       （键数 3508（终态）/ 45 新键显式清单配对+逐字 / 此前 3772 键集 SHA 钉 +
 *                       四代 SHA 钉复钉（I18N_HYGIENE_REMOVED_KEY_NAMES 还原） / 26 文件 CJK 字面量 = 逐文件豁免数 /
 *                       $r 引用全可解析（163 处）/ channelLabelZh→channelLabel 重命名三处同步 /
 *                       判定源保持不动（LOCAL_PROVIDER 哨兵 / denyCmd「拒绝」/ 协议模板 / 超时判定））
 *   18-ui-i18n          UI 层（pages/** + components/**）残留硬编码中文 i18n 化 + 2 项遗留
 *                       （键数 3508（终态）/ 22 新键显式清单配对+逐字 / 此前 3817 键集 SHA 钉 +
 *                       五代 SHA 钉复钉（I18N_HYGIENE_REMOVED_KEY_NAMES 还原） / UI 文件 CJK 字面量 = 逐文件豁免数（总 42）/
 *                       5 条死 SHEET_PROBE 探针删除 + SHEET_PROBE 常量移除 /
 *                       verifyToastFailText 判定源结构化（键集锚定，zh 逐字等价 + en 改善））
 *   19-i18n-hygiene      i18n 卫生不变量（键数 3508（终态）/ 未用键 = 0（含 at_chat_week0-6 动态族白名单）/
 *                       17 组同值通用词收口后每值恰 1 键 / 长 en 计数 = 0 / 14 common_* 键值逐字 /
 *                       终态键集 SHA 双钉（当前 3508 全键 / 排除新增键的 3477）/ RESIDUAL_TEXT_NEW_KEY_NAMES 清单钉 /
 *                       六代历史键集 SHA 钉经 I18N_HYGIENE_REMOVED_KEY_NAMES 还原 + RESIDUAL_TEXT_NEW_KEY_NAMES 排除复算 = 原值）
 *   20-residual-text-i18n 残留用户可见文本补迁不变量（升级 4 / KB 11 / 导入失败 2）
 *                       （键数 3508（终态）配对+base 逐字+en 无 CJK / 原 17 字面量源码消失钉 / 4 文件 CJK
 *                       字面量 = 逐文件豁免数 / settingsBackup 两函数 zh join 等价钉 / i18n 卫生终态 3515 SHA 钉
 *                       （新键排除复算）+ 五代历史 SHA 钉（被删键还原 + 新键排除）/ accountAddr 21 字面量
 *                       防御路径豁免钉（UI 不可达：AccountCenter 前置校验 + AccountStore 单调用方））
 *   21-rup-gate-semantics  RUP 门表达式决策 C 固化：
 *                       teamScope 纯函数真值表（真实函数抽取执行，同 03 口径）——
 *                       scopeLevelOf（null/非 ok/无级别 → 0；ok 1→1 / 2→2 / legacy 3→归一 2）/
 *                       scopeAdmin 全组合（level 分支优先：L1→T；L2→F 即使 hasToken；level=0 回 hasToken）/
 *                       scopeIdentityOf 漂移作废（userId/地址指纹漂移 → null → 启发式兜底）/
 *                       scopeIsL1 同族组合 + RUP 三处门表达式不变（identity 感知启发式门）
 *   22-unified-entry-gateway  统一入口：Higress 单入口 + 单 Matrix 账号密码登录不变量
 *                       （isUnifiedEntry 真值表 / fetchGateway 统一入口分支真执行：Controller 网关 API
 *                       全量 → 401/403 perm、旧控制器回退只读目录、5xx server；分地址 console 分支不变 /
 *                       写路径统一入口→/api/v1/gateway/ai/*、分地址→旧 console 面 / 403 {message} 落 failText /
 *                       账号页隐藏 Higress 族+Console 认证+Controller token、首页隐藏两行、
 *                       模型页 canEdit=gw.full、i18n 三键新值（无新键 3508））
 *   23-selfcheck-chips  自检档位芯片「点一下即选中」不变量（@Component + @Prop selected；
 *                       + 字居中：Toggle 直接子节点用 Row 容器（避开 ToggleButtonPattern 的 label/marquee 语义）
 *                       无 @Builder 按值传参旧写法；Toggle 仅作材质外壳 isOn 固定 false；
 *                       pickLevel 切档即切结果区 + running 守卫）
 *   24-login-diagnostics 登录诊断不变量（对齐工作台插件登录分支）：429 限流秒数/文案、
 *                       登录 401/403 网关鉴权 vs 账密归因（versions 探针）、/me 401 三分、
 *                       verify-controller 改 /api/v1/audit（admin-only；400/401·403/404·5xx 分型）、
 *                       共享登录 matrixPasswordLogin（failover/确定性失败）；i18n 11 新键值钉（3508）
 *   25-room-row-refresh 聊天房间行刷新/按压不变量（RoomRow 行内 @State 按压 + 行展示签名
 *                       roomKeyOf 编进 ForEach key：未读/预览/时间/成员/收藏/展开/主题变化即重建行）
 *   26-filesync-docs-dir 个人文件同步·公共「文档/AgentTeams」目录开关不变量（同步设置弹窗开启/关闭、
 *                       三分类失败保持沙箱、applyMirrorRoot 真执行；手机不显示同步入口；键数 3508）
 *   27-licenses-page    应用内「开源许可」页（设置→关于→开源许可；rawfile/legal/licenses.{zh,en}.txt、
 *                       licenses 路由、PageTitleBar 共享件、键数 3508）+ 备份策略（allowToBackupRestore=false）
 *                       + vendor/markdown 死依赖清理
 *   28-long-buttons-immersive  连接配置页族长条按钮统一组件（LongActionButton：与卡片同宽 / 42·10 / 三态 / busy）
 *                       + 沉浸光感适配（内容区按压点光源/弹性；弹窗类 ImmersiveMaterial；IosRow 开关材质）
 *
 * 部分对照用例（套件 11/12）需本地旧版快照证据（gitignored `.cache/`）；
 * 干净 clone 无证据时这两套件明确跳过并提示，其余套件照跑。
 */
import { runSuites, cleanGenDir } from './lib.mjs';

const ALL = ['01-request-scope.mjs', '02-security-storage.mjs', '03-roles-account.mjs', '04-reuse-people.mjs',
  '05-account-address.mjs', '06-address-auth.mjs', '07-pages-split.mjs', '08-home-worker-split.mjs', '09-address-mode-interactions.mjs', '10-panels-split.mjs', '11-chat-env-teams.mjs', '12-store-splits.mjs', '13-cli-i18n.mjs', '14-account-security-i18n.mjs', '15-selfcheck-probe-i18n.mjs', '16-local-backend-i18n.mjs', '17-services-i18n.mjs', '18-ui-i18n.mjs', '19-i18n-hygiene.mjs', '20-residual-text-i18n.mjs', '21-rup-gate-semantics.mjs', '22-unified-entry-gateway.mjs', '23-selfcheck-chips.mjs', '24-login-diagnostics.mjs', '25-room-row-refresh.mjs', '26-filesync-docs-dir.mjs', '27-licenses-page.mjs', '28-long-buttons-immersive.mjs'];
const filters = process.argv.slice(2).filter((a) => !a.startsWith('-'));
const chosen = filters.length > 0 ? ALL.filter((m) => filters.some((f) => m.startsWith(f))) : ALL;

let result;
try {
  result = await runSuites(chosen);
} finally {
  cleanGenDir();
}
if (chosen.length === 0) {
  console.error('[selftest] no suite selected');
  process.exit(2);
}
console.log(`[selftest] TOTAL PASS=${result.pass} FAIL=${result.fail}`);
if (result.fail > 0) {
  console.log('[selftest] FAILURES:');
  for (const f of result.failures) {
    console.log(`${f}`);
  }
  process.exit(1);
}
console.log('[selftest] ALL PASS');
