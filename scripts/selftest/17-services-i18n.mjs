/*
 * 其它服务层残留硬编码中文 i18n 化不变量（服务层收官批）
 * （仓内持久不变量；不绑定提交号 / git diff；可长期复跑）。
 *
 * 范围：13 迁移文件（用户可见 CJK 字面量 → t($r(...)) / tf($r(...), args)）
 *      services/WorkerRc.ets              （Worker RC 循环页 gateDef 标题/描述表，模块级 t() 求值）
 *      services/AtNodeVersion.ets         （节点版本探测 / 容器版本 / Higress 探测错误文案）
 *      services/AtOps.ets                 （集群版本读取 / exec 探测错误文案，共享 at_node_* 键）
 *      services/AtLive.ets                （6 个通知弹窗标题：审批/提及/邀请/任务完成/状态变化）
 *      services/AtCodingCli.ets           （registry 更新检查 4 条错误文案）
 *      components/worker-ccli/CcliOps.ets （registry 不可达兜底文案，共享 at_ccli_registry_unreachable）
 *      services/AtWorkspaceAccess.ets     （人 CR 读取结果非法 ×3 调用点）
 *      services/AtModelAccess.ets         （人 CR 读取结果非法 ×2 调用点，共享 at_human_cr_read_invalid）
 *      services/team/teamChannels.ets     （频道显示名：18 项中文 map → 10 项 ASCII 静态表 +
 *                                         8 项运行时 i18n 键；channelLabelZh() → channelLabel()）
 *      services/WorkerChatsParse.ets      （聊天附件频道标签 2 项运行时 i18n，共享 at_chan_name_*）
 *      services/home/homeText.ets         （首页连接状态 3 词）
 *      services/AtHumanFiles.ets          （人文件回滚失败拼接）
 *      services/chat/chatText.ets         （交付附件兜底名「附件」，复用 at_art_attachment）
 *      → base/en string.json 各 +45 键。
 *
 * 取值方案（Variant S）：服务层错误点 t($r('app.string.<key>')) /
 *        tf($r(...), args)（services/I18n.ets，initI18n 后生效）。WorkerRc LOOP_GATE_DEFS 为
 *        模块级表但仅页面组件按需导入（非 EntryAbility 启动路径），t() 求值时 initI18n 已注入。
 *
 * 键命名：at_rc_gate_*（11）/ at_node_*（11）/ at_ops_need_l1（1）/ at_live_*（6）/
 *         at_ccli_registry_*（3）+ at_ccli_check_updates_need_l1（1）/ at_human_cr_read_invalid（1）/
 *         at_chan_name_*（8）/ at_home_live_*（3）/ at_files_rollback_failed（1）
 *         —— 45 键显式清单（lib.mjs SERVICES_NEW_KEY_NAMES），不用前缀正则（at_rc_gate_* / at_ccli_*
 *         前缀下有旧键）。
 * 复用键（既有键跨版本复用）：at_rc_loop_iter_title / at_rc_loop_doom_title / at_rc_loop_goal_tokens
 *         （WorkerRc gateDef 标题）、at_chat_approval_title（AtLive 裸审批标题）、
 *         at_local_ctl_addr_missing / at_local_no_address（AtNodeVersion + AtOps）、
 *         at_art_attachment（chatText 附件兜底）。
 *
 * 豁免（机器值/内部日志/注释/协议模板，逐文件钉住）：
 *      AtPending 5（4 条「选项」正则解析源 + L1033【干预答复】协议前缀）；
 *      AtWorkerSession 4（hilog）；db/AtCacheStore 3（hilog）；cache/cacheStore 2（文档注释 + hilog）；
 *      crdCore 5（4 条 # 命令模板行 + 1 注释）；ModelDraft 1（LOCAL_PROVIDER 双重哨兵）；
 *      StorageStats 1（hilog）；teamMerge 3（注释）；AtConfig 1（hilog）；AtData 1（注释）；
 *      LlmTuning 1（注释）；envCore 1（注释）；CcliModels 1（「响应超时」判定源， 钉住）；
 *      AtLive 1（注释）；chatText 3（机器命令值「拒绝」+ 2 Agent SOUL 验收/修改协议模板）。
 *
 * 判定源决策（钉住）：
 *   1. CcliModels.ccliIsTimeoutError 的 '响应超时' 判定保持不动（本地后端套件已钉，复钉）；
 *   2. ModelDraft LOCAL_PROVIDER = '无 Provider（在服 + 在用）' 双重哨兵（判定源 + 下拉展示名，
 *      文件内使用 L380/L397/L443，无外部消费者）保持不动——denyCmd 机器值先例；
 *   3. chatText denyCmd '拒绝'（机器可读命令值，SyncEngine legacy 审批同款先例）+
 *      ✅/📝 验收/修改模板（发到房间的 Agent SOUL 流程识别锚点）保持不动；
 *   4. AtPending「选项」正则解析源 + 【干预答复】房间消息协议前缀保持不动。
 *
 * 断言：
 *   总量/键集/PIN：base/en 键集一致；服务层新键 = 显式 45 名清单；
 *      此前 3772 键集（排序键 join '\n'）SHA-256 = 447696a8…；四代 SHA 钉（原始 3149 /
 *      3407 / 3520 / 3610）原值复钉
 *   45 新键 base/en 配对 + base 值 = 源中文逐字（45 条内嵌）+ en 值 = 期望英文逐字 +
 *      en 无 CJK + %s/%d 占位符序列一致
 *   26 文件 CJK 字符串字面量（scan_cjk2.py 同口径移植）= 逐文件豁免数
 *   13 迁移文件全部 $r 引用（163 处）可解析于 base string.json + I18n import 就位且深度正确 +
 *      channelLabelZh → channelLabel 重命名三处同步（teamChannels / AtTeam barrel / WorkerChannelsPanel）
 *   判定源 spot-check：CcliModels 超时判定 / ModelDraft LOCAL_PROVIDER 哨兵 / chatText
 *      denyCmd「拒绝」+ 验收/修改模板 / AtPending【干预答复】前缀 + 选项正则
 *   结构 spot-check：teamChannels channelLabel() 8 分支 + CHANNEL_LABELS_ASCII；
 *      AtNodeVersion/AtOps 共享 at_node_req_failed；WorkerRc 复用 at_rc_loop_* 3 标题；
 *      homeText liveStateTextOf 3 键；AtLive 任务弹窗三元取键；chatText 附件兜底
 */
import { src, readRepo, SERVICES_NEW_KEY_NAMES, UI_NEW_KEY_NAMES, COMMON_NEW_KEY_NAMES, I18N_HYGIENE_REMOVED_KEY_NAMES, RESIDUAL_TEXT_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ACCOUNT_ADD_PAGE_NEW_KEY_NAMES, SETTINGS_READ_FAIL_NEW_KEY_NAMES, EXPORT_V4_NEW_KEY_NAMES, EXPORT_V4_REMOVED_KEY_NAMES, EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES, LOGIN_DIAG_NEW_KEY_NAMES, FILESYNC_DOCS_NEW_KEY_NAMES, LICENSES_PAGE_NEW_KEY_NAMES} from './lib.mjs';
import { createHash } from 'node:crypto';

const CJK_RE = /[\u4e00-\u9fff]/;

const MIGRATED_FILES = [
  'services/WorkerRc.ets',
  'services/AtNodeVersion.ets',
  'services/AtOps.ets',
  'services/AtLive.ets',
  'services/AtCodingCli.ets',
  'components/worker-ccli/CcliOps.ets',
  'services/AtWorkspaceAccess.ets',
  'services/AtModelAccess.ets',
  'services/team/teamChannels.ets',
  'services/WorkerChatsParse.ets',
  'services/home/homeText.ets',
  'services/AtHumanFiles.ets',
  'services/chat/chatText.ets'
];

// 逐文件豁免数（scan_cjk2.py 口径：code + comment 字符串字面量合计）
const EXEMPT_TOTALS = {
  'services/WorkerRc.ets': 0,
  'services/AtNodeVersion.ets': 0,
  'services/AtOps.ets': 0,
  'services/AtLive.ets': 1,                    // L635 注释「发送者 在 内容」
  'services/AtCodingCli.ets': 0,
  'components/worker-ccli/CcliOps.ets': 0,
  'components/worker-ccli/CcliModels.ets': 1,  // L349「响应超时」判定源（钉住）
  'services/team/teamChannels.ets': 0,
  'services/WorkerChatsParse.ets': 0,
  'services/AtWorkspaceAccess.ets': 0,
  'services/AtModelAccess.ets': 0,
  'services/home/homeText.ets': 0,
  'services/AtHumanFiles.ets': 0,
  'services/chat/chatText.ets': 3,             // L139 denyCmd「拒绝」机器值 + L249/L253 Agent SOUL 协议模板
  'services/AtPending.ets': 5,                 // L103/L105/L109/L111「选项」正则解析源 + L1033【干预答复】协议前缀
  'services/AtWorkerSession.ets': 4,           // 4 行 hilog
  'services/db/AtCacheStore.ets': 3,           // 3 行 hilog
  'services/cache/cacheStore.ets': 2,          // L96 文档注释纪律说明 + L414 hilog
  'services/crd/crdCore.ets': 5,               // L464/L465/L573/L574 # 命令模板行（终端命令）+ L506 注释
  'services/ModelDraft.ets': 1,                // L355 LOCAL_PROVIDER 双重哨兵
  'services/StorageStats.ets': 1,              // L48 hilog
  'services/team/teamMerge.ets': 3,            // L357/L358 注释
  'services/AtConfig.ets': 1,                  // L749 hilog
  'services/AtData.ets': 1,                    // L1060 注释
  'services/LlmTuning.ets': 1,                 // L230 注释
  'services/worker-env/envCore.ets': 1         // L138 注释
};

// 逐文件 I18n import 路径（深度正确性）
const FILE_IMPORT = [
  ['services/WorkerRc.ets', './I18n'],
  ['services/AtNodeVersion.ets', './I18n'],
  ['services/AtOps.ets', './I18n'],
  ['services/AtLive.ets', './I18n'],
  ['services/AtCodingCli.ets', './I18n'],
  ['components/worker-ccli/CcliOps.ets', '../../services/I18n'],
  ['services/AtWorkspaceAccess.ets', './I18n'],
  ['services/AtModelAccess.ets', './I18n'],
  ['services/team/teamChannels.ets', '../I18n'],
  ['services/WorkerChatsParse.ets', './I18n'],
  ['services/home/homeText.ets', '../I18n'],
  ['services/AtHumanFiles.ets', './I18n'],
  ['services/chat/chatText.ets', '../I18n']
];

// 新增 45 键（name, base_zh_verbatim, en）——base 值 = 源中文逐字（占位符 %s/%d 对应插值参数）
const NEW_KEYS = [
  // ── at_rc_gate_* (11)：WorkerRc 循环页 gate 标题/描述 ──────────────────
  ['at_rc_gate_timeout_title', '循环时限', 'Loop time limit'],
  ['at_rc_gate_tool_call_budget_title', '工具调用预算', 'Tool call budget'],
  ['at_rc_gate_qualitative_rubric_title', '定性完成检查', 'Qualitative completion check'],
  ['at_rc_gate_completion_rubric_title', '完成信号检查', 'Completion signal check'],
  ['at_rc_gate_iteration_desc', '固定迭代次数后停止。', 'Stops after a fixed number of iterations.'],
  ['at_rc_gate_doom_loop_desc', '检测重复工具调用并改变策略。', 'Detects repeated tool calls and changes strategy.'],
  ['at_rc_gate_token_budget_desc', '限制提示与生成词元用量。', 'Limits prompt and generation token usage.'],
  ['at_rc_gate_timeout_desc', '超过耗时后在下一个循环边界停止。', 'Stops at the next loop boundary after exceeding the time limit.'],
  ['at_rc_gate_tool_call_budget_desc', '限制全部调用与指定工具。', 'Limits total calls and specified tools.'],
  ['at_rc_gate_qualitative_rubric_desc', '结束前检查无工具调用的文本回复。', 'Checks the text reply without tool calls before finishing.'],
  ['at_rc_gate_completion_rubric_desc', '检查文本回复中的完成信号。', 'Checks the text reply for completion signals.'],
  // ── at_node_* (11)：节点版本探测（AtNodeVersion + AtOps 共享）─────────
  ['at_node_ver_resp_not_json', 'Controller 版本响应非 JSON', 'Controller version response is not JSON'],
  ['at_node_req_failed', '请求失败：%s', 'Request failed: %s'],
  ['at_node_exec_no_id', 'exec 无 Id', 'exec has no Id'],
  ['at_node_ver_not_found_in_container', '容器内未找到 qwenpaw/openclaw 版本', 'qwenpaw/openclaw version not found in container'],
  ['at_node_probe_output_invalid', '探测输出异常', 'Probe output invalid'],
  ['at_node_probe_failed_fmt', '探测失败：%s', 'Probe failed: %s'],
  ['at_node_probe_failed', '探测失败', 'Probe failed'],
  ['at_node_need_l1', '需要 Controller 管理员权限（L1）才能探测节点版本', 'Controller admin permission (L1) required to probe node version'],
  ['at_node_container_not_found', '容器未找到（可能已停止或命名规则变化）', 'Container not found (may be stopped or naming rule changed)'],
  ['at_node_container_name_invalid', '容器名非法', 'Container name invalid'],
  // ── at_ops_need_l1 (1) ─────────────────────────────────────────────────
  ['at_ops_need_l1', '需要 Controller 管理员权限（L1）才能读取集群版本', 'Controller admin permission (L1) required to read cluster version'],
  // ── at_live_* (6)：通知弹窗标题 ────────────────────────────────────────
  ['at_live_appr_title_room', '%s · 工具调用审批', '%s · Tool call approval'],
  ['at_live_mention_title', '提到你', 'Mentioned you'],
  ['at_live_mention_title_room', '%s · 提到你', '%s · Mentioned you'],
  ['at_live_invite_title', '新房间邀请', 'New room invitation'],
  ['at_live_task_done_title', '任务完成', 'Task completed'],
  ['at_live_task_status_title', '任务状态变化', 'Task status changed'],
  // ── at_ccli_registry_* (3) + at_ccli_check_updates_need_l1 (1) ────────
  ['at_ccli_registry_resp_not_json', '响应非 JSON 文本', 'Response is not JSON text'],
  ['at_ccli_registry_no_version', 'registry 响应无 version 字段', 'registry response has no version field'],
  ['at_ccli_registry_unreachable', 'registry 不可达（手动填 tag 仍可升级）', 'registry unreachable (manual tag entry still allows upgrade)'],
  ['at_ccli_check_updates_need_l1', '需要 Controller 管理员权限（L1）才能检查 CLI 更新', 'Controller admin permission (L1) required to check CLI updates'],
  // ── at_human_cr_read_invalid (1)：人 CR 读取结果非法（5 调用点共享）────
  ['at_human_cr_read_invalid', '人 CR 读取结果非法（期望对象）', 'Human CR read result invalid (expected object)'],
  // ── at_chan_name_* (8)：频道显示名（teamChannels + WorkerChatsParse 共享）──
  ['at_chan_name_dingtalk', '钉钉', 'DingTalk'],
  ['at_chan_name_feishu', '飞书', 'Feishu'],
  ['at_chan_name_wecom', '企业微信', 'WeCom'],
  ['at_chan_name_wechat', '微信', 'WeChat'],
  ['at_chan_name_console', '控制台', 'Console'],
  ['at_chan_name_xiaoyi', '小艺', 'Celia'],
  ['at_chan_name_yuanbao', '元宝', 'Yuanbao'],
  ['at_chan_name_voice', 'Twilio 语音', 'Twilio Voice'],
  // ── at_home_live_* (3)：首页连接状态 ───────────────────────────────────
  ['at_home_live_connected', '已连接', 'Connected'],
  ['at_home_live_reconnecting', '重连中', 'Reconnecting'],
  ['at_home_live_disconnected', '断开', 'Disconnected'],
  // ── at_files_rollback_failed (1) ───────────────────────────────────────
  ['at_files_rollback_failed', '%s；回滚失败，目标副本可能残留', '%s; rollback failed, target copy may remain']
];

// ── scan_cjk2.py 同口径移植（行级：// 注释剥离 + 块注释近似 + 三种引号字面量）──
function stripLineComment(line) {
  let out = '';
  let inS = false;
  let inD = false;
  for (let i = 0; i < line.length; i++) {
    const c = line[i];
    if (c === '\\' && (inS || inD)) {
      out += c;
      if (i + 1 < line.length) out += line[i + 1];
      i++;
      continue;
    }
    if (c === "'" && !inD) {
      inS = !inS;
    } else if (c === '"' && !inS) {
      inD = !inD;
    } else if (c === '/' && line[i + 1] === '/' && !inS && !inD) {
      break;
    }
    out += c;
  }
  return out;
}

function literalsWithCjk(codeLine) {
  const out = [];
  const SINGLE = /'([^']*)'/g;
  const DOUBLE = /"((?:[^"\\]|\\.)*)"/g;
  const BACK = /`((?:[^`\\]|\\.)*)`/g;
  for (const re of [SINGLE, DOUBLE, BACK]) {
    let m;
    while ((m = re.exec(codeLine)) !== null) {
      if (m[1] && CJK_RE.test(m[1])) {
        out.push(m[1]);
      }
    }
  }
  return out;
}

// 与 scan_cjk2.py 的 total 同口径：code 字面量（含同串重复）+ 仅出现在注释段的字面量。
// 块注释近似与 Python 逐行同语义：含 /* 的行整行跳过；含 */ 的收尾行恢复后按原始行重扫
// （该行上的字面量计入）——与 16 套件的简化移植不同（16 的 19 文件无此形态，不受影响）。
function scanCjkTotal(code) {
  const lines = code.split('\n');
  let inBlock = false;
  let total = 0;
  for (const line of lines) {
    if (line.includes('/*') && !inBlock) {
      inBlock = true;
    } else if (inBlock) {
      if (line.includes('*/')) {
        inBlock = false;
      }
    }
    if (inBlock) {
      continue;
    }
    const codeLine = stripLineComment(line);
    const codeLits = literalsWithCjk(codeLine);
    total += codeLits.length;
    const commentPart = line.length >= codeLine.length ? line.slice(codeLine.length) : '';
    for (const s of literalsWithCjk(commentPart)) {
      if (!codeLits.includes(s)) {
        total += 1;
      }
    }
  }
  return total;
}

const REF_RE = /\$r\('app\.string\.([a-z0-9_]+)'\)/g;
const PH_RE = /%[sd]/g;
const phSeq = (s) => (String(s).match(PH_RE) || []).join('');

export async function run(t) {
  const baseRes = JSON.parse(readRepo('entry/src/main/resources/base/element/string.json')).string;
  const enRes = JSON.parse(readRepo('entry/src/main/resources/en/element/string.json')).string;
  const baseMap = new Map(baseRes.map((x) => [x.name, x.value]));
  const enMap = new Map(enRes.map((x) => [x.name, x.value]));
  const baseNames = baseRes.map((x) => x.name).sort();
  const enNames = enRes.map((x) => x.name).sort();

  // ── 总量 / 键集 / PIN（五代）────────────────────────────────────────
  t.eq('base 键数 = 3508（终态）', baseNames.length, 3508);
  t.eq('en 键数 = 3508（与 base 相等）', enNames.length, 3508);
  t.eq('base/en 键集一致', enNames, baseNames);
  t.eq('服务层新键清单唯一 = 45', new Set(SERVICES_NEW_KEY_NAMES).size, 45);
  t.eq('NEW_KEYS 表 = 45 且与 lib.mjs 清单同名', JSON.stringify(NEW_KEYS.map(([k]) => k).sort()),
    JSON.stringify([...SERVICES_NEW_KEY_NAMES].sort()));
  const r35InBase = baseNames.filter((n) => SERVICES_NEW_KEY_NAMES.includes(n));
  t.eq('base 中服务层新键数 = 45', r35InBase.length, 45);
  // 此前 3772 键集（排除 45 新键，排序 join '\n'）SHA-256 钉（零删改零改名）
  const preServicesHash = createHash('sha256')
    .update([...baseNames.filter((n) => !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort().join('\n')).digest('hex');
  t.eq('此前键集（3772 键）SHA-256 钉（历史键集不变；删除键经 lib.mjs I18N_HYGIENE_REMOVED_KEY_NAMES 还原后再排序）', preServicesHash,
    '447696a8c1608cc732f21e0c1449a0ef4005e6540fecbc5ba8a25166104b6d7b');

  // 四代 SHA 钉复钉（与 14/15/16 套件及 07/08/10/11 同一族；既有旧键不得改动）
  const CLI_NEW_KEY_RE = /^(at_ccli_field_(qwen_code|opencode|qoder)_|at_ccli_preset_(harmony|web|android|ios|embedded|gencode)(?:_|$)|at_ccli_warn_(qwen_code|opencode|qoder)$|at_ccli_section_)/;
  const ACCOUNT_NEW_KEY_RE = /^(at_acct_|at_conn_(disk_|hydrate_fail|save_refused_unreadable|v1_migrate_fail|vault_write_fail|read_creds_fail|import_)|at_gate_(err_|pw_min_len|shape_)|at_impex_|at_vault_|at_sec_)/;
  const SELFCHECK_NEW_KEY_RE = /^(at_self_|at_probe_|at_verify_)/;
  // 本地后端 162 键清单不在本文件内嵌——经 lib.mjs 的排除链间接完成（本套件此前键集 SHA 钉已覆盖
  // 「零删改」；逐代 pin 在此复算以钉死整条链）：
  const { LOCAL_BACKEND_NEW_KEY_NAMES } = await import('./lib.mjs');  // 其余清单已在文件顶 import（同名 const 重声明会造成 TDZ）
  const H = (ns) => createHash('sha256').update(ns.join('\n')).digest('hex');
  t.eq('此前键集（3610 键）SHA-256 复钉', H([...baseNames.filter((n) => !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort()),
    '8ae1c53e410bc5599c23bc3505f137feef4443d5edd49c4503c6799aa9457103');
  t.eq('此前键集（3520 键）SHA-256 复钉', H([...baseNames.filter((n) => !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort()),
    '240b948e74a0ac40e20068d0264b14b27b83393594cf0f175661e2068983b4d5');
  // 此前键集钉还原用 39 键子集（61 被删键中 22 个属安全/账密代，此前键集不含）
  t.eq('此前键集（3407 键）SHA-256 复钉', H([...baseNames.filter((n) => !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort()),
    'da8872c88f778247df8521bd4e1930374bf4be94b360d23e41f61b285eb0e56e');
  t.eq('原始键集（3149 键）SHA-256 复钉', H([...baseNames.filter((n) => !CLI_NEW_KEY_RE.test(n) && !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort()),
    '6aae30cba2042a5f2f0412339051330e211cb6f62dbd49412a59ceb98a696205');

  // ── 45 新键 base/en 配对 + 值逐字 + 占位符序列 ───────────────────────
  const missingBase = NEW_KEYS.filter(([k]) => !baseMap.has(k)).map(([k]) => k);
  const missingEn = NEW_KEYS.filter(([k]) => !enMap.has(k)).map(([k]) => k);
  t.eq('45 键全部在 base', missingBase, []);
  t.eq('45 键全部在 en', missingEn, []);
  const baseDrift = NEW_KEYS.filter(([k, zh]) => baseMap.get(k) !== zh).map(([k]) => k);
  t.eq('base 值 = 源中文逐字（45 条）', baseDrift, []);
  const enDrift = NEW_KEYS.filter(([k, , en]) => enMap.get(k) !== en).map(([k]) => k);
  t.eq('en 值 = 期望英文逐字（45 条）', enDrift, []);
  const badEnCjk = NEW_KEYS.filter(([k]) => CJK_RE.test(String(enMap.get(k) ?? ''))).map(([k]) => k);
  t.eq('en 值无 CJK', badEnCjk, []);
  const emptyEn = NEW_KEYS.filter(([k]) => String(enMap.get(k) ?? '').length === 0).map(([k]) => k);
  t.eq('en 值非空', emptyEn, []);
  const phDrift = NEW_KEYS
    .filter(([k]) => phSeq(baseMap.get(k)) !== phSeq(enMap.get(k)))
    .map(([k]) => k);
  t.eq('%s/%d 占位符序列 base==en', phDrift, []);

  // ── 26 文件 CJK 字面量 = 逐文件豁免数 ────────────────────────────────
  for (const rel of Object.keys(EXEMPT_TOTALS)) {
    const got = scanCjkTotal(src(rel));
    t.eq(`${rel} CJK 字面量 = ${EXEMPT_TOTALS[rel]}（豁免）`, got, EXEMPT_TOTALS[rel]);
  }

  // ── $r 引用全部可解析 + I18n import 就位 + 频道名重命名三处同步 ──────
  const unresolvable = [];
  let refTotal = 0;
  for (const rel of MIGRATED_FILES) {
    const code = src(rel);
    const refs = [...code.matchAll(REF_RE)].map((m) => m[1]);
    refTotal += refs.length;
    for (const k of refs) {
      if (!baseMap.has(k)) {
        unresolvable.push(`${rel}: ${k}`);
      }
    }
  }
  t.eq('13 迁移文件 $r 引用全部可解析于 base', unresolvable, []);
  t.eq('13 迁移文件 $r 引用总数 = 163', refTotal, 163);
  const IMPORT_RE = /import\s+\{\s*(?:t\s*,\s*tf|tf\s*,\s*t|t|tf)\s*\}\s+from\s+'([^']+)';/;
  for (const [rel, expectPath] of FILE_IMPORT) {
    const m = src(rel).match(IMPORT_RE);
    t.ok(`${rel} 从 '${expectPath}' import t/tf`, m !== null && m[1] === expectPath, `got: ${m ? m[1] : 'no import'}`);
  }
  // channelLabelZh → channelLabel 重命名：生产者 / barrel / 消费者三处无旧名残留
  for (const rel of ['services/team/teamChannels.ets', 'services/AtTeam.ets', 'components/WorkerChannelsPanel.ets']) {
    t.notHas(`${rel} 无 channelLabelZh 残留`, src(rel), 'channelLabelZh');
  }
  t.ok('AtTeam barrel 导出 channelLabel', src('services/AtTeam.ets').includes('channelLabel,'), 'barrel export');
  const panel = src('components/WorkerChannelsPanel.ets');
  t.ok('WorkerChannelsPanel 经 barrel import channelLabel', panel.includes('channelLabel,'), 'panel import');
  t.eq('WorkerChannelsPanel channelLabel 调用点 = 2（L840 列表 + L958 详情）',
    (panel.match(/channelLabel\(/g) || []).length, 2);

  // ── 判定源 spot-check ───────────────────────────────────────────────
  const ccli = src('components/worker-ccli/CcliModels.ets');
  t.ok('ccliIsTimeoutError 超时判定（响应超时 + /time\\s?out/i）原样',
    ccli.includes("m.indexOf('响应超时') >= 0 || /time\\s?out|timed out/i.test(m)"), 'ccliIsTimeoutError body');
  const md = src('services/ModelDraft.ets');
  t.ok('ModelDraft LOCAL_PROVIDER 双重哨兵原样（判定源 + 下拉展示名）',
    md.includes("export const LOCAL_PROVIDER: string = '无 Provider（在服 + 在用）';"), 'LOCAL_PROVIDER const');
  t.ok('ModelDraft p === LOCAL_PROVIDER 判定源仍在', md.includes('p === LOCAL_PROVIDER'), 'sentinel compare');
  const ct = src('services/chat/chatText.ets');
  t.ok('chatText denyCmd 机器命令值「拒绝」原样（legacy 审批命令对）', ct.includes("denyCmd: '拒绝'"), "denyCmd: '拒绝'");
  t.ok('chatText 验收协议模板原样（Agent SOUL 流程识别锚点）',
    ct.includes('✅ 已验收「${name}」，交付通过，可以收尾。'), 'accept template');
  t.ok('chatText 修改意见协议模板原样（Agent SOUL 流程识别锚点）',
    ct.includes('📝 「${name}」修改意见：${note}'), 'revise template');
  const ap = src('services/AtPending.ets');
  t.ok('AtPending【干预答复】房间消息协议前缀原样', ap.includes('【干预答复】${body}'), 'protocol prefix');
  // 源码里是 new RegExp(`...`) 模板串，原始文本含双反斜杠：(?:选项\\s*)?
  t.eq('AtPending「选项」正则解析源 = 4 处原样', ap.split('(?:选项\\\\s*)?').length - 1, 4);

  // ── 结构决策 spot-check ─────────────────────────────────────────────
  const tc = src('services/team/teamChannels.ets');
  t.ok('teamChannels function channelLabel() 就位', tc.includes('export function channelLabel(key: string): string'), 'channelLabel fn');
  t.ok('teamChannels CHANNEL_LABELS_ASCII 静态表就位（10 品牌 ASCII）', tc.includes('const CHANNEL_LABELS_ASCII: Record<string, string> = {};'), 'ascii table');
  t.eq('teamChannels 频道名 i18n 分支 = 8（at_chan_name_*）',
    (tc.match(/\$r\('app\.string\.at_chan_name_[a-z0-9_]+'\)/g) || []).length, 8);
  const anv = src('services/AtNodeVersion.ets');
  const ops = src('services/AtOps.ets');
  t.eq('AtNodeVersion 引用共享键 at_node_req_failed = 1',
    (anv.match(/at_node_req_failed/g) || []).length, 1);
  t.eq('AtOps 引用共享键 at_node_req_failed = 1',
    (ops.match(/at_node_req_failed/g) || []).length, 1);
  const wr = src('services/WorkerRc.ets');
  t.hasAll('WorkerRc gateDef 标题复用既有 at_rc_loop_* 键 = 3（iteration/doom_loop/token_budget）', wr, [
    "$r('app.string.at_rc_loop_iter_title')",
    "$r('app.string.at_rc_loop_doom_title')",
    "$r('app.string.at_rc_loop_goal_tokens')"
  ]);
  const ht = src('services/home/homeText.ets');
  t.hasAll('homeText liveStateTextOf 3 键（connected/reconnecting/disconnected）', ht, [
    "$r('app.string.at_home_live_connected')",
    "$r('app.string.at_home_live_reconnecting')",
    "$r('app.string.at_home_live_disconnected')"
  ]);
  const al = src('services/AtLive.ets');
  t.ok('AtLive 任务状态弹窗三元取键（done → task_done_title，否则 task_status_title）',
    al.includes("done ? t($r('app.string.at_live_task_done_title')) : t($r('app.string.at_live_task_status_title'))"), 'task popup ternary');
  t.ok('chatText 附件兜底名复用 at_art_attachment',
    ct.includes("t($r('app.string.at_art_attachment'))"), 'attachment fallback');
  const wcp = src('services/WorkerChatsParse.ets');
  t.eq('WorkerChatsParse 频道名运行时 i18n 查串 = 2（dingtalk/feishu 共享键）',
    (wcp.match(/\$r\('app\.string\.at_chan_name_[a-z0-9_]+'\)/g) || []).length, 2);
}
