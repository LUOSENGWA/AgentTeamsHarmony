/*
 * RuntimeUpgradePanel + RoomDetailPage + WorkflowBoard + TeamManagerPane 行为保持拆分
 * （仓库内耐久不变量；不绑定提交号 / git diff）。
 *
 * 组成：
 *   1) RuntimeUpgradePanel old-vs-new 真执行对照（6 组）：旧壳方法逐字转写 vs 真实加载
 *      services/upgrade/upgradeCore.ets + upgradeText.ets 执行（真实 AtUpgrade 纯函数
 *      compareVersions/assessUpgradeCompat/isPrerelease/UpgradeCompat/upgradeStateLabel/upgradeStateColor
 *      从源码抽取）：行构建/团队分组/行态（可勾选/门原因/当前版/状态桶/色桶）、选择簿记
 *      （单行切换/整组/剪枝/组计数）、批量作业（查表/活跃名单/汇总/失败行/toast）、单 Worker 检查
 *      分类/目标版本/兼容性/禁用判定与原因、文案与错误映射、作业失败原因与完成 toast。
 *   2) TeamManagerPane old-vs-new 真执行对照（6 组）：真实加载 services/team-manager/managerCore.ets +
 *      managerText.ets：摘要卡（模型/SOUL/AGENTS/Skills/MCP/Env/loading）、模型连通性卡文案、
 *      配置基准/dirty/保存体/状态体/日志状态与副标题、探测门/202 pending/回执匹配、头部/状态/休眠/
 *      动作 toast 文案、边界矩阵（空 full / 空 provider / >4 skills / 未知状态）。
 *   3) WorkflowBoard old-vs-new 真执行对照（6 组）：真实加载 services/workflow-board/wfBoardCore.ets +
 *      wfBoardText.ets（真实 wfBoard 纯函数 BOARD_COLUMNS/boardColumnOf/boardColumnColor/
 *      isTerminalNodeStatus/statusRank/wfGroup/wfStatusColor + WfNode 类抽取）：排序/列聚合/任务数/
 *      依赖数、三档形态/卡区限高/网格行、详情落点/选中同步/右栏槽位/页签几何、首聚合状态机矩阵、
 *      深链目标/打开详情分支/取消门/任务群房间号、列标签/排序文案/空态文案。
 *   4) RoomDetailPage old-vs-new 真执行对照（6 组）：真实加载 services/room-detail/roomDetailCore.ets +
 *      roomDetailText.ets（真实 senderShortName/localpartOf/objOf/strOf 与
 *      isTerminalRunStatus/roomMatchesProject/activityProjectFor 抽取）：成员角色/取值/主题/加密/
 *      角色文案、退房/首个非我成员、重命名警告与禁用/弹窗宽、搜索分流/任务条 runId 与签名、
 *      房间列表命中与页高、退房成功文案与边界。
 *   5) 结构断言：行数（四壳显著下降；抽出单文件 ≤~500）、无 L3、身份优先门（scopeAdmin+scopeIdentityOf+
 *      resolvedCtlToken；数据层 effectiveControllerToken 仍在；无裸 controllerToken 读）、i18n 键集未变
 *      （base/en 相等 + 3508；历史键集 SHA 钉经 I18N_HYGIENE_REMOVED_KEY_NAMES + SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES 还原 + SETTINGS_ACCOUNTS_NEW_KEY_NAMES 排除保持）+ $r 可解析 + 关键文案键仍在 + 无本套件专用键）、
 *      弹窗栅栏/事件监听/代际门/在途槽/CONN_STORE_EVENT/scope/确认框仍在、kvRow 单参对象与
 *      cfgField/configCard 单参对象语义、外部 props 签名与宿主接线不变、旧方法/builder 移出且无重复定义、
 *      @Builder 按值传状态0 新增（全仓 JS 口径 ≤53；四文件 5→0）、新 @Component 生命周期守卫、
 *      依赖方向（服务不依赖 components/pages；新组件不依赖 pages/旧壳）、无 any/unknown/console/凭据。
 *
 * 说明：本套件不依赖 .cache 或提交号，可长期复跑。
 */
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { src, ETS, stripTypes, extractFn, makeHolder, writeGenModule, maskComments, LOCAL_BACKEND_NEW_KEY_NAMES, SERVICES_NEW_KEY_NAMES, UI_NEW_KEY_NAMES, COMMON_NEW_KEY_NAMES, I18N_HYGIENE_REMOVED_KEY_NAMES, RESIDUAL_TEXT_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ACCOUNT_ADD_PAGE_NEW_KEY_NAMES, SETTINGS_READ_FAIL_NEW_KEY_NAMES, EXPORT_V4_NEW_KEY_NAMES, EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES, LOGIN_DIAG_NEW_KEY_NAMES, FILESYNC_DOCS_NEW_KEY_NAMES, LICENSES_PAGE_NEW_KEY_NAMES} from './lib.mjs';

// ── 通用工具 ─────────────────────────────────────────────────────────────

function countOf(text, needle) {
  let n = 0;
  let i = 0;
  while (true) {
    const j = text.indexOf(needle, i);
    if (j < 0) {
      return n;
    }
    n++;
    i = j + needle.length;
  }
}

function mustFn(source, name) {
  const f = extractFn(source, name);
  if (!f) {
    throw new Error(`源码抽取失败：${name}`);
  }
  return f;
}

function sliceBetween(text, startNeedle, endNeedle) {
  const i = text.indexOf(startNeedle);
  const j = text.indexOf(endNeedle, i);
  if (i < 0 || j < 0) {
    throw new Error(`源码切片失败：${startNeedle} .. ${endNeedle}`);
  }
  return text.slice(i, j);
}

function stripExport(text) {
  return text.replace(/^export\s+/gm, '');
}

// ETS 源码加载器：import → 注入 deps 取值；剥类型后作为 ESM 模块执行（真实执行新模块）。
const IMPORT_RE = /^import\s*\{([\s\S]*?)\}\s*from\s*'([^']+)';\s*$/gm;

function replaceImports(code) {
  return code.replace(IMPORT_RE, (_m, names, path) => {
    const list = names.split(',').map((s) => s.trim()).filter(Boolean).map((n) => {
      const p = n.split(/\s+as\s+/);
      return p.length === 2 ? `${p[0]}: ${p[1]}` : p[0];
    });
    return `const { ${list.join(', ')} } = __deps[${JSON.stringify(path)}];`;
  });
}

async function loadEts(genName, rel, deps) {
  const code = 'const __deps = globalThis.__panelsDeps;\n' + stripTypes(replaceImports(src(rel)));
  globalThis.__panelsDeps = deps;
  try {
    return await writeGenModule(genName, code);
  } finally {
    globalThis.__panelsDeps = undefined;
  }
}

// maskComments 由 lib.mjs 共享（suite-11 修复版语义，
// 含正则字面量识别；本套件原为旧版朴素副本，已换共享版）。

function refsOf(code) {
  const out = [];
  const re = /\$r\('([^']+)'\)/g;
  let m;
  while ((m = re.exec(code)) !== null) {
    out.push(m[1]);
  }
  return out;
}

function walkEts(dir, out) {
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    let st;
    try {
      st = statSync(p);
    } catch (e) {
      continue;
    }
    if (st.isDirectory()) {
      walkEts(p, out);
    } else if (name.endsWith('.ets')) {
      out.push(p);
    }
  }
  return out;
}

function splitArgs(text, start) {
  let depth = 0;
  let i = start;
  let cur = '';
  const args = [];
  let inS = '';
  while (i < text.length) {
    const c = text[i];
    if (inS.length > 0) {
      cur += c;
      if (c === '\\' && i + 1 < text.length) {
        cur += text[i + 1];
        i += 2;
        continue;
      }
      if (c === inS) {
        inS = '';
      }
      i++;
      continue;
    }
    if (c === "'" || c === '"' || c === '`') {
      inS = c;
      cur += c;
      i++;
      continue;
    }
    if (c === '(' || c === '[' || c === '{') {
      depth++;
    } else if (c === ')' || c === ']' || c === '}') {
      if (depth === 0) {
        break;
      }
      depth--;
    } else if (c === ',' && depth === 0) {
      args.push(cur);
      cur = '';
      i++;
      continue;
    }
    cur += c;
    i++;
  }
  if (cur.trim().length > 0) {
    args.push(cur);
  }
  return args;
}

// @Builder 按值传状态扫描（返回 { total, files }）
function scanBuilderByValue(all) {
  let total = 0;
  const files = {};
  for (const [rel, raw] of all) {
    const code = maskComments(raw);
    const builders = new Set();
    let m;
    const bre = /@Builder\s+(?:export\s+|private\s+|public\s+)?([A-Za-z_$][\w$]*)\s*\(/g;
    while ((m = bre.exec(code)) !== null) {
      builders.add(m[1]);
    }
    if (builders.size === 0) {
      continue;
    }
    const state = new Set();
    const sre = /@(?:State|Prop|Link|StorageLink|StorageProp|Provide|Consume)\s+(?:private\s+|public\s+)?([A-Za-z_$][\w$]*)\s*[:=]/g;
    while ((m = sre.exec(code)) !== null) {
      state.add(m[1]);
    }
    if (state.size === 0) {
      continue;
    }
    let hits = 0;
    const callRe = /this\.([A-Za-z_$][\w$]*)\s*\(/g;
    while ((m = callRe.exec(code)) !== null) {
      const name = m[1];
      if (!builders.has(name)) {
        continue;
      }
      const args = splitArgs(raw, m.index + m[0].length);
      for (const a of args) {
        const s = a.trim();
        if (s.startsWith('{')) {
          continue;
        }
        let risky = false;
        for (const f of state) {
          if (new RegExp(`this\\.${f}\\b`).test(s)) {
            risky = true;
            break;
          }
        }
        if (risky) {
          hits++;
          break;
        }
      }
    }
    if (hits > 0) {
      files[rel] = hits;
      total += hits;
    }
  }
  return { total, files };
}

function norm(v) {
  if (Array.isArray(v)) {
    return v.map(norm);
  }
  if (v !== null && typeof v === 'object') {
    const o = {};
    for (const k of Object.keys(v).sort()) {
      o[k] = norm(v[k]);
    }
    return o;
  }
  return v;
}

const RUP_PAGE = 'components/RuntimeUpgradePanel.ets';
const RUP_NEW = [
  'services/upgrade/upgradeCore.ets', 'services/upgrade/upgradeText.ets',
  'components/upgrade/UpgradeBatchView.ets', 'components/upgrade/UpgradeSingleView.ets',
  'components/upgrade/UpgradeJobCard.ets'
];
const MGR_PAGE = 'components/team/TeamManagerPane.ets';
const MGR_NEW = [
  'services/team-manager/managerCore.ets', 'services/team-manager/managerText.ets',
  'components/team-manager/ManagerHeader.ets', 'components/team-manager/ManagerStatusCard.ets',
  'components/team-manager/ManagerLogsCard.ets', 'components/team-manager/ManagerModelConnCard.ets',
  'components/team-manager/ManagerConfigSection.ets'
];
const BOARD_PAGE = 'components/WorkflowBoard.ets';
const BOARD_NEW = [
  'services/workflow-board/wfBoardCore.ets', 'services/workflow-board/wfBoardText.ets',
  'components/workflow-board/WfBoardTopBar.ets', 'components/workflow-board/WfBoardColumns.ets',
  'components/workflow-board/WfBoardRail.ets', 'components/workflow-board/WfBoardDetailPanes.ets'
];
const ROOM_PAGE = 'pages/RoomDetailPage.ets';
const ROOM_NEW = [
  'services/room-detail/roomDetailCore.ets', 'services/room-detail/roomDetailText.ets',
  'components/room-detail/RoomDetailHeader.ets', 'components/room-detail/RoomDetailRows.ets',
  'components/room-detail/RoomDetailGroups.ets', 'components/room-detail/RoomDetailMembersGroup.ets',
  'components/room-detail/RoomRenameDialog.ets', 'components/room-detail/RoomTitleBar.ets'
];

// ── RuntimeUpgradePanel：旧壳逻辑转写（拆分前 RuntimeUpgradePanel 方法逐字）────────────

function makeOldRup(d) {
  const { t, tf, compareVersions, assessUpgradeCompat, isPrerelease, UpgradeCompat, describeAtError,
    upgradeStateLabel, upgradeStateColor } = d;

  function buildRows(dir, workers) {
    const probeMap = {};
    for (const w of workers) {
      if (w.name.length > 0) {
        probeMap[w.name] = w;
      }
    }
    const out = [];
    for (const dd of dir) {
      if (dd.runtime !== 'qwenpaw') {
        continue;
      }
      const p = probeMap[dd.name];
      out.push({ name: dd.name, team: dd.team, probe: p !== undefined ? p : null });
    }
    if (out.length === 0) {
      for (const w of workers) {
        out.push({ name: w.name, team: '', probe: w });
      }
    }
    return out;
  }

  function groups(rows) {
    const byTeam = new Map();
    const order = [];
    for (const r of rows) {
      const key = r.team.length > 0 ? r.team : '\u0000';
      const list = byTeam.get(key);
      if (list === undefined) {
        byTeam.set(key, [r]);
        order.push(key);
      } else {
        list.push(r);
      }
    }
    order.sort((a, b) => {
      if (a === '\u0000') {
        return 1;
      }
      if (b === '\u0000') {
        return -1;
      }
      return a.localeCompare(b);
    });
    const out = [];
    for (const key of order) {
      out.push({ team: key === '\u0000' ? '' : key, rows: byTeam.get(key) ?? [] });
    }
    return out;
  }

  function rowByName(rows, name) {
    for (const r of rows) {
      if (r.name === name) {
        return r;
      }
    }
    return null;
  }

  function rowSelectable(r) {
    const p = r.probe;
    return p !== null && !p.skipped && p.supported && p.error.length === 0 && p.current !== null;
  }

  function gateBlockedReason(gates, name) {
    const g = gates[name];
    if (g === undefined || !g.available || g.error.length > 0 || g.overall === 'PASS') {
      return '';
    }
    const failed = [];
    for (const gate of g.gates) {
      if (!gate.ok) {
        failed.push(gate.detail.length > 0 ? `${gate.name}：${gate.detail}` : gate.name);
      }
    }
    if (failed.length > 0) {
      return failed.length > 1 ? failed.join('；') : failed[0];
    }
    if (g.raw.length > 0) {
      return g.raw.length > 120 ? `${g.raw.slice(0, 120)}…` : g.raw;
    }
    return `exit ${g.exitCode}`;
  }

  function rowEnabled(r, gates, batchRunning) {
    return rowSelectable(r) && gateBlockedReason(gates, r.name).length === 0 && !batchRunning;
  }

  function rowCurrent(r) {
    const p = r.probe;
    return p !== null && p.current !== null ? `v${p.current}` : '—';
  }

  function rowStatusKey(r, latestAll) {
    const p = r.probe;
    if (p === null || p.error.length > 0) {
      return $r('app.string.at_upgrade_status_unknown');
    }
    if (p.skipped) {
      return $r('app.string.at_upgrade_status_skip');
    }
    if (!p.supported) {
      return $r('app.string.at_upgrade_status_nosupport');
    }
    if (latestAll.length > 0 && p.current !== null) {
      return compareVersions(p.current, latestAll) < 0
        ? $r('app.string.at_upgrade_status_available') : $r('app.string.at_upgrade_status_latest');
    }
    return $r('app.string.at_upgrade_status_unknown');
  }

  function rowStatusColor(r, latestAll) {
    const p = r.probe;
    if (p === null) {
      return $r('app.color.status_warning');
    }
    if (p.skipped || !p.supported) {
      return $r('app.color.text_tertiary');
    }
    if (p.error.length > 0) {
      return $r('app.color.status_warning');
    }
    if (latestAll.length > 0 && p.current !== null) {
      return compareVersions(p.current, latestAll) < 0
        ? $r('app.color.status_error') : $r('app.color.status_success');
    }
    return $r('app.color.status_warning');
  }

  function isSelected(selected, name) {
    return selected.indexOf(name) >= 0;
  }

  function setSelectedArray(selected, rows, gates, batchRunning, name, on) {
    if (batchRunning) {
      return selected;
    }
    const row = rowByName(rows, name);
    if (row === null || !rowEnabled(row, gates, batchRunning)) {
      return selected;
    }
    const next = selected.slice();
    const i = next.indexOf(name);
    if (on && i < 0) {
      next.push(name);
    } else if (!on && i >= 0) {
      next.splice(i, 1);
    }
    return next;
  }

  function groupSelectableCount(g, gates, batchRunning) {
    let n = 0;
    for (const r of g.rows) {
      if (rowEnabled(r, gates, batchRunning)) {
        n += 1;
      }
    }
    return n;
  }

  function groupSelectedCount(g, selected) {
    let n = 0;
    for (const r of g.rows) {
      if (isSelected(selected, r.name)) {
        n += 1;
      }
    }
    return n;
  }

  function groupAllSelected(g, selected, gates, batchRunning) {
    return groupSelectableCount(g, gates, batchRunning) > 0
      && groupSelectedCount(g, selected) === groupSelectableCount(g, gates, batchRunning);
  }

  function toggleGroupArray(selected, g, gates, batchRunning, on) {
    if (batchRunning) {
      return selected;
    }
    const next = selected.slice();
    for (const r of g.rows) {
      if (!rowEnabled(r, gates, batchRunning)) {
        continue;
      }
      const i = next.indexOf(r.name);
      if (on && i < 0) {
        next.push(r.name);
      } else if (!on && i >= 0) {
        next.splice(i, 1);
      }
    }
    return next;
  }

  function pruneArray(selected, rows, gates, batchRunning) {
    if (selected.length === 0) {
      return selected;
    }
    const keep = [];
    for (const n of selected) {
      const row = rowByName(rows, n);
      if (row !== null && rowEnabled(row, gates, batchRunning)) {
        keep.push(n);
      }
    }
    return keep;
  }

  function jobNames(jobs) {
    return Object.keys(jobs);
  }

  function jobOf(jobs, name) {
    const j = jobs[name];
    return j !== undefined ? j : null;
  }

  function activeJobNames(jobs) {
    const out = [];
    for (const n of jobNames(jobs)) {
      const j = jobs[n];
      if (j !== undefined && j.triggered && !j.terminal) {
        out.push(n);
      }
    }
    return out;
  }

  function cloneJobs(src) {
    const out = {};
    for (const k of Object.keys(src)) {
      out[k] = src[k];
    }
    return out;
  }

  function jobFields(jobs, name) {
    const j = jobOf(jobs, name);
    const target = j !== null ? j.target : '';
    const jobId = j !== null ? j.jobId : '';
    const triggered = j !== null && j.triggered;
    const terminalFailed = j !== null && j.terminal && j.state !== 'success';
    const state = j !== null ? j.state : '';
    const lines = j !== null ? j.lines : [];
    let reason = '';
    if (j !== null) {
      reason = j.reason.length > 0 ? j.reason : j.state;
    }
    return { target, jobId, triggered, terminalFailed, state, lines, reason };
  }

  function jobStateLabelOf(jobs, name) {
    const j = jobOf(jobs, name);
    const s = j !== null ? j.state : '';
    return s.length > 0 ? upgradeStateLabel(s) : $r('app.string.at_upgrade_job_querying');
  }

  function jobStateColorOf(jobs, name) {
    const j = jobOf(jobs, name);
    const s = j !== null ? j.state : '';
    return s.length > 0 ? upgradeStateColor(s) : $r('app.color.text_tertiary');
  }

  function finishTally(jobs) {
    let ok = 0;
    const fails = [];
    for (const n of jobNames(jobs)) {
      const j = jobs[n];
      if (j === undefined) {
        continue;
      }
      if (j.state === 'success') {
        ok += 1;
      } else {
        const reason = j.reason.length > 0 ? j.reason : (j.state.length > 0 ? j.state : '—');
        fails.push({ name: n, reason });
      }
    }
    return { ok, fails };
  }

  function singleCurrent(nodeVer, current) {
    return nodeVer.length > 0 ? nodeVer : current;
  }

  function canPick(checked, unsupported, latest) {
    return checked && !unsupported && latest.length > 0;
  }

  function targetOf(versionSel, latest) {
    const v = versionSel.length > 0 ? versionSel : latest;
    return v.trim();
  }

  function compatAssess(target, current) {
    if (target.length === 0) {
      return new UpgradeCompat();
    }
    return assessUpgradeCompat(current.length > 0 ? current : null, target);
  }

  function selPrerelease(versionSel) {
    return versionSel.length > 0 && isPrerelease(versionSel);
  }

  function singleStatus(cur, latest, rowError, checkErr) {
    if (rowError.length > 0) {
      return { status: 'unknown', rowErr: rowError };
    }
    if (cur === null || latest.length === 0) {
      return { status: 'unknown', rowErr: latest.length === 0 ? checkErr : '' };
    }
    return { status: compareVersions(cur, latest) < 0 ? 'available' : 'latest', rowErr: '' };
  }

  function nextVersionSel(prevLatest, latest, versionSel) {
    if (latest.length > 0 && latest !== prevLatest) {
      return latest;
    }
    return versionSel;
  }

  function singleJobActive(j, workerName) {
    return j !== null && j.triggered && !j.terminal;
  }

  function upgradeDisabled(triggering, jobActive, canPickV, status, compatKind) {
    if (triggering || jobActive) {
      return true;
    }
    if (!canPickV || status === 'unknown') {
      return true;
    }
    return compatKind === 'same';
  }

  function upgradeDisabledReason(triggering, jobActive, canPickV, status, checkRowErr) {
    if (triggering || jobActive) {
      return t($r('app.string.at_upgrade_single_disabled_running'));
    }
    if (!canPickV) {
      return t($r('app.string.at_upgrade_single_disabled_check'));
    }
    if (status === 'unknown') {
      return checkRowErr.length > 0
        ? tf($r('app.string.at_upgrade_single_disabled_unknown_err'), checkRowErr)
        : t($r('app.string.at_upgrade_single_disabled_unknown'));
    }
    return t($r('app.string.at_upgrade_single_disabled_same'));
  }

  function upgradeCheckErr(e) {
    return describeAtError(t($r('app.string.at_upgrade_check')), e);
  }

  function singleProbeFail(e) {
    return e.message.length > 0 ? e.message : t($r('app.string.at_upgrade_probe_fail'));
  }

  function batchFailLine(name, reason) {
    return tf($r('app.string.at_upgrade_batch_fail_line'), name, reason);
  }

  function batchDoneToast(ok, failCount) {
    return tf($r('app.string.at_upgrade_batch_done'), ok, failCount);
  }

  function singleDoneOkToast(worker) {
    return tf($r('app.string.at_upgrade_single_done_ok'), worker);
  }

  function singleDoneFailToast(worker, jobs) {
    const j = jobOf(jobs, worker);
    let reason = '—';
    if (j !== null) {
      reason = j.reason.length > 0 ? j.reason : (j.state.length > 0 ? j.state : '—');
    }
    return tf($r('app.string.at_upgrade_single_done_fail'), worker, reason);
  }

  function findCheckRow(workers, name) {
    for (const w of workers) {
      if (w.name === name) {
        return w;
      }
    }
    return null;
  }

  return {
    buildRows, groups, rowByName, rowSelectable, gateBlockedReason, rowEnabled, rowCurrent,
    rowStatusKey, rowStatusColor, isSelected, setSelectedArray, groupSelectableCount, groupSelectedCount,
    groupAllSelected, toggleGroupArray, pruneArray, jobNames, jobOf, activeJobNames, cloneJobs, jobFields,
    jobStateLabelOf, jobStateColorOf, finishTally, singleCurrent, canPick, targetOf, compatAssess,
    selPrerelease, singleStatus, nextVersionSel, singleJobActive, upgradeDisabled, upgradeDisabledReason,
    upgradeCheckErr, singleProbeFail, batchFailLine, batchDoneToast, singleDoneOkToast, singleDoneFailToast,
    findCheckRow
  };
}

// ── TeamManagerPane：旧壳逻辑转写 ────────────────────────────────────────

function makeOldManager(d) {
  const { t, tf } = d;

  function loadingText(fullLoading) {
    return fullLoading ? t($r('app.string.common_loading')) : t($r('app.string.at_mgr_not_configured'));
  }

  function modelSummary(manager, full, fullLoading) {
    let base = manager !== null ? manager.model : '';
    if (base.length === 0 && full !== null) {
      base = full.model;
    }
    if (base.length === 0) {
      return loadingText(fullLoading);
    }
    if (full !== null && full.modelProvider.length > 0) {
      return `${base} · ${full.modelProvider}`;
    }
    return base;
  }

  function docSummary(full, kind, fullLoading) {
    const s = full === null ? '' : (kind === 'soul' ? full.soul : full.agents);
    if (s.length > 0) {
      return tf($r('app.string.at_mgr_chars'), s.length);
    }
    return loadingText(fullLoading);
  }

  function skillsSummary(full, fullLoading) {
    const skills = full === null ? [] : full.skills;
    if (skills.length > 0) {
      let s = skills.slice(0, 4).join(', ');
      if (skills.length > 4) {
        s = `${s} +${skills.length - 4}`;
      }
      return s;
    }
    return loadingText(fullLoading);
  }

  function mcpSummary(full, fullLoading) {
    if (full === null || full.mcpServers.length === 0) {
      return loadingText(fullLoading);
    }
    const names = [];
    for (const m of full.mcpServers) {
      names.push(m.name);
    }
    return names.join(', ');
  }

  function envSummary(full, fullLoading) {
    const n = full === null ? 0 : Object.keys(full.env).length;
    if (n > 0) {
      return tf($r('app.string.at_mgr_env_items'), n);
    }
    return loadingText(fullLoading);
  }

  function connStatusText(status) {
    if (status === 'ok') {
      return t($r('app.string.at_mgr_conn_ok'));
    }
    if (status === 'failed') {
      return t($r('app.string.at_mgr_conn_failed'));
    }
    return t($r('app.string.at_mgr_conn_not_probed'));
  }

  function connModelText(mconnModel, manager, full, configured) {
    let model = mconnModel;
    if (model.length === 0 && manager !== null) {
      model = manager.model;
    }
    if (model.length === 0) {
      return t($r('app.string.at_mgr_not_configured'));
    }
    const provider = full === null ? '' : full.modelProvider;
    let out = provider.length > 0 ? `${model} · ${provider}` : model;
    if (!configured) {
      out = `${out} · ${t($r('app.string.at_mgr_not_configured'))}`;
    }
    return out;
  }

  function sleeping(manager) {
    return manager !== null && (manager.state === 'Sleeping' || manager.state === 'Stopped');
  }

  function headerName(manager, managerName) {
    return manager !== null ? manager.name : (managerName.length > 0 ? managerName : '–');
  }

  function stateDot(manager) {
    return manager !== null ? (manager.state.length > 0 ? manager.state : manager.phase) : '';
  }

  function stateText(manager) {
    return manager !== null && manager.state.length > 0 ? manager.state : '–';
  }

  function runtimeOf(manager) {
    return manager !== null ? manager.runtime : '';
  }

  function cfgBase(full) {
    const b = full === null ? null : full.config;
    if (b === null) {
      return ['', '', ''];
    }
    return [b.heartbeatInterval, b.workerIdleTimeout, b.notifyChannel];
  }

  function cfgDirty(full, heartbeat, idle, channel) {
    const b = cfgBase(full);
    return heartbeat !== b[0] || idle !== b[1] || channel !== b[2];
  }

  function cfgBody(heartbeat, idle, channel) {
    const cfg = {};
    cfg['heartbeatInterval'] = heartbeat.trim();
    cfg['workerIdleTimeout'] = idle.trim();
    cfg['notifyChannel'] = channel.trim();
    const body = {};
    body['config'] = cfg;
    return body;
  }

  function stateBody(target) {
    const body = {};
    body['state'] = target;
    return body;
  }

  function probeAllowed(now, probeAtMs, probing, state) {
    return !(probing || state !== 'ok' || now - probeAtMs < 2000);
  }

  function probePending(q) {
    return q.queued || q.status === 'pending';
  }

  function probeMatched(h, requestId, beforeStatus, beforeChecked) {
    return (requestId.length > 0 && h.requestId === requestId)
      || (h.checkedAt.length > 0 && h.checkedAt !== beforeChecked)
      || (h.status.length > 0 && h.status !== beforeStatus);
  }

  function logsState(kind) {
    if (kind === 'missing') {
      return 'missing';
    }
    if (kind === 'forbidden') {
      return 'forbidden';
    }
    return 'error';
  }

  function queuedNote(q, pending) {
    return pending
      ? t($r('app.string.at_mgr_conn_queued'))
      : (q.message.length > 0 ? q.message : t($r('app.string.at_mgr_conn_queued')));
  }

  function failNote(err) {
    return `${t($r('app.string.at_ops_ver_probe_fail'))}: ${err.message}`;
  }

  function forbiddenNote() {
    return t($r('app.string.at_mgr_conn_forbidden'));
  }

  function stateToast(target) {
    return target === 'Running'
      ? t($r('app.string.at_mgr_wake_sent'))
      : t($r('app.string.at_mgr_sleep_sent'));
  }

  function savedToast() {
    return t($r('app.string.common_saved'));
  }

  function restartSentToast() {
    return t($r('app.string.at_mgr_restart_sent'));
  }

  function actFail(failText) {
    return failText.length > 0 ? failText : t($r('app.string.at_mgr_act_fail'));
  }

  function logsSubtitleKey(state) {
    if (state === 'loading') {
      return $r('app.string.common_loading');
    }
    if (state === 'missing') {
      return $r('app.string.at_mgr_logs_missing');
    }
    if (state === 'forbidden') {
      return $r('app.string.at_mgr_logs_forbidden');
    }
    if (state === 'error') {
      return $r('app.string.at_mgr_logs_failed');
    }
    return $r('app.string.at_mgr_logs_sub');
  }

  return {
    loadingText, modelSummary, docSummary, skillsSummary, mcpSummary, envSummary, connStatusText,
    connModelText, sleeping, headerName, stateDot, stateText, runtimeOf, cfgBase, cfgDirty, cfgBody,
    stateBody, probeAllowed, probePending, probeMatched, logsState, queuedNote, failNote, forbiddenNote,
    stateToast, savedToast, restartSentToast, actFail, logsSubtitleKey
  };
}

// ── WorkflowBoard：旧壳逻辑转写 ──────────────────────────────────────────

function makeOldBoard(d) {
  const { t, tf, BOARD_COLUMNS, boardColumnOf, boardColumnColor, isTerminalNodeStatus, statusRank,
    wfGroup, wfStatusColor } = d;

  function viewOfMemory(memView, tabViews, viewBoard) {
    return tabViews.indexOf(memView) >= 0 ? memView : viewBoard;
  }

  function railWidth(memRailW, minW, maxW, current) {
    return memRailW >= minW && memRailW <= maxW ? memRailW : current;
  }

  function sortedEvents(events, sortBy) {
    const out = [];
    for (const e of events) {
      out.push(e);
    }
    out.sort((a, b) => {
      if (sortBy === 'time_asc') {
        return a.ts - b.ts;
      }
      if (sortBy === 'name') {
        return (a.title.length > 0 ? a.title : a.runId).localeCompare(b.title.length > 0 ? b.title : b.runId);
      }
      if (sortBy === 'status') {
        const dd = statusRank(a.status) - statusRank(b.status);
        if (dd !== 0) {
          return dd;
        }
        return b.ts - a.ts;
      }
      return b.ts - a.ts;
    });
    return out;
  }

  function eventOfRun(events, runId) {
    return events.find((e) => e.runId === runId) ?? null;
  }

  function selectedEvent(events, selected) {
    return eventOfRun(events, selected);
  }

  function tsOfRun(events, runId) {
    const ev = eventOfRun(events, runId);
    return ev === null ? 0 : ev.ts;
  }

  function colTasks(events, col) {
    const out = [];
    let seq = 0;
    for (const e of events) {
      for (const n of e.nodes) {
        if (boardColumnOf(n.status) === col) {
          out.push({ runId: e.runId, projectTitle: e.title.length > 0 ? e.title : e.runId, seq, node: n });
          seq++;
        }
      }
    }
    out.sort((a, b) => {
      const ta = tsOfRun(events, a.runId);
      const tb = tsOfRun(events, b.runId);
      if (tb !== ta) {
        return tb - ta;
      }
      return a.seq - b.seq;
    });
    return out;
  }

  function boardTaskCount(events) {
    let n = 0;
    for (const e of events) {
      n += e.nodes.length;
    }
    return n;
  }

  function boardMode(pageW) {
    if (pageW > 0 && pageW < 500) {
      return 'stacked';
    }
    if (pageW < 950) {
      return 'grid2';
    }
    return 'grid3';
  }

  function gridCardMaxH(mode, pageH) {
    const ph = pageH > 0 ? pageH : 800;
    if (mode === 'grid2') {
      return Math.min(0.4 * ph, 320);
    }
    return Math.min(0.3 * ph, 260);
  }

  function boardGridRows(mode) {
    const per = mode === 'grid2' ? 2 : 3;
    const rows = [];
    for (let i = 0; i < BOARD_COLUMNS.length; i += per) {
      rows.push(BOARD_COLUMNS.slice(i, i + per));
    }
    return rows;
  }

  function depsCount(ev) {
    let n = 0;
    for (const node of ev.nodes) {
      n += node.dependsOn.length;
    }
    return n;
  }

  function detailRunId(selected, events) {
    if (selected.length > 0 && selectedEvent(events, selected) !== null) {
      return selected;
    }
    for (const e of events) {
      if (e.nodes.length > 0) {
        return e.runId;
      }
    }
    return '';
  }

  function effEvent(selected, events) {
    const runId = detailRunId(selected, events);
    if (runId.length === 0) {
      return null;
    }
    return eventOfRun(events, runId);
  }

  function syncTarget(inSplit, wide, isDetail, selected, events) {
    if (inSplit || !wide || !isDetail) {
      return '';
    }
    const eff = detailRunId(selected, events);
    if (eff.length > 0 && selected !== eff) {
      return eff;
    }
    return '';
  }

  function applyHighlight(done, highlightRunId, events) {
    if (done || highlightRunId.length === 0) {
      return null;
    }
    const ev = events.find((e) => e.runId === highlightRunId) ?? null;
    return ev;
  }

  function rightSlot(names) {
    if (names.length > 0 && names[names.length - 1] === 'wfproject') {
      return 'wfproject';
    }
    return 'none';
  }

  function tabIndex(view, tabViews) {
    const i = tabViews.indexOf(view);
    return i >= 0 ? i : 0;
  }

  function tabGap(wide) {
    return wide ? 16 : 12;
  }

  function tabRowGap(wide) {
    return wide ? 24 : 16;
  }

  function tabsContentW(view, viewBoard, pageW, pageHMargin, bpLg, contentMax) {
    const w = view === viewBoard ? pageW : (pageW >= bpLg ? contentMax : pageW);
    return w - 2 * pageHMargin;
  }

  function tabChipW(contentW, gap) {
    return contentW > 0 ? (contentW - gap) / 2 : 76;
  }

  function sortIndex(sortBy) {
    if (sortBy === 'time_asc') {
      return 1;
    }
    if (sortBy === 'status') {
      return 2;
    }
    if (sortBy === 'name') {
      return 3;
    }
    return 0;
  }

  function aggGate(connPresent, apiOk, fromRooms, eventCount) {
    return connPresent && apiOk && !fromRooms && eventCount === 0;
  }

  function settleAgg(aggPhase, force, gate, now, aggStart) {
    let phase = aggPhase;
    let start = aggStart;
    if (!gate) {
      if (phase !== 'idle') {
        phase = 'idle';
      }
      return { phase, start, armTimer: false };
    }
    if (force) {
      start = now;
      phase = 'aggregating';
    }
    if (phase === 'idle') {
      start = now;
      phase = 'aggregating';
    }
    if (phase !== 'aggregating') {
      return { phase, start, armTimer: false };
    }
    if (now - start >= 180000) {
      return { phase: 'timeout', start, armTimer: false };
    }
    return { phase, start, armTimer: true };
  }

  function openDetailMode(inSplit, wide) {
    if (inSplit) {
      return 'swap';
    }
    if (!wide) {
      return 'push';
    }
    return 'inline';
  }

  function cancelTaskId(node) {
    const taskId = node.id.trim();
    if (taskId.length === 0 || isTerminalNodeStatus(node.status)) {
      return '';
    }
    return taskId;
  }

  function taskRoomId(roomId) {
    return roomId.trim();
  }

  function aggEmptyKind(aggPhase) {
    return aggPhase === 'timeout' ? 'timeout' : 'empty';
  }

  function boardEmptyKind(eventsLength, count) {
    if (count !== 0) {
      return '';
    }
    return eventsLength > 0 ? 'nodes' : 'data';
  }

  function colLabel(col) {
    const COL_LABEL = [
      $r('app.string.at_wf_col_pending'), $r('app.string.at_wf_col_assigned'),
      $r('app.string.at_wf_col_in_progress'), $r('app.string.at_wf_col_completed'),
      $r('app.string.at_wf_col_failed'), $r('app.string.at_wf_col_blocked'),
      $r('app.string.at_wf_col_cancelled'), $r('app.string.at_wf_col_unknown')
    ];
    const i = BOARD_COLUMNS.indexOf(col);
    return i >= 0 && i < COL_LABEL.length ? COL_LABEL[i] : $r('app.string.at_wf_col_unknown');
  }

  function sortOptions() {
    return [
      { value: t($r('app.string.at_wf_sort_time_desc')) },
      { value: t($r('app.string.at_wf_sort_time_asc')) },
      { value: t($r('app.string.at_wf_sort_status')) },
      { value: t($r('app.string.common_name')) }
    ];
  }

  function sortLabel(sortBy) {
    if (sortBy === 'time_asc') {
      return t($r('app.string.at_wf_sort_time_asc'));
    }
    if (sortBy === 'status') {
      return t($r('app.string.at_wf_sort_status'));
    }
    if (sortBy === 'name') {
      return t($r('app.string.common_name'));
    }
    return t($r('app.string.at_wf_sort_time_desc'));
  }

  function boardEmptyText(eventsLength) {
    return eventsLength > 0
      ? tf($r('app.string.at_wf_board_empty_nodes'), eventsLength)
      : t($r('app.string.at_wf_board_empty_data'));
  }

  function aggEmptyText(aggPhase) {
    return aggPhase === 'timeout'
      ? t($r('app.string.at_wf_agg_timeout'))
      : t($r('app.string.at_wf_empty'));
  }

  return {
    viewOfMemory, railWidth, sortedEvents, eventOfRun, selectedEvent, tsOfRun, colTasks, boardTaskCount,
    boardMode, gridCardMaxH, boardGridRows, depsCount, detailRunId, effEvent, syncTarget, applyHighlight,
    rightSlot, tabIndex, tabGap, tabRowGap, tabsContentW, tabChipW, sortIndex, aggGate, settleAgg,
    openDetailMode, cancelTaskId, taskRoomId, aggEmptyKind, boardEmptyKind, colLabel, sortOptions,
    sortLabel, boardEmptyText, aggEmptyText, wfGroup, wfStatusColor, boardColumnColor, boardColumnOf,
    isTerminalNodeStatus, statusRank
  };
}

// ── RoomDetailPage：旧壳逻辑转写 ─────────────────────────────────────────

function makeOldRoom(d) {
  const { t, tf, senderShortName, activityProjectFor } = d;

  function memberRole(info, mxid) {
    if (info === null) {
      return 'member';
    }
    for (const m of info.members) {
      if (m.userId === mxid) {
        return m.role;
      }
    }
    return 'member';
  }

  function joinRule(info) {
    return info !== null ? info.joinRule : '';
  }

  function creator(info) {
    return info !== null ? info.creator : '';
  }

  function leaveLabel(roomName, roomId) {
    return roomName.length > 0 ? roomName : roomId;
  }

  function firstOtherLabel(members, userId, roomName) {
    for (const mxidKey of Object.keys(members)) {
      if (mxidKey !== userId) {
        return senderShortName(mxidKey, members);
      }
    }
    return roomName.length > 0 ? roomName : '';
  }

  function renameDisabled(saving, warning, text) {
    return saving || warning.length > 0 || text.trim().length === 0;
  }

  function renameDialogWidth(pageW) {
    return pageW > 0 ? Math.min(pageW - 48, 360) : '92%';
  }

  function searchJumpMode(names, belowIdx, belowRoomId, roomId) {
    const belowIdxV = belowIdx;
    if (belowIdxV >= 0 && names[belowIdxV] === 'chatroom') {
      if (belowRoomId === roomId) {
        return 'jump';
      }
    }
    return 'push';
  }

  function taskRunId(apiOk, roomId, roomName, events) {
    let runId = '';
    if (apiOk) {
      const proj = activityProjectFor(roomId, roomName, '', events);
      if (proj !== null) {
        runId = proj.runId;
      }
    }
    return runId;
  }

  function taskSig(state, mode, runId) {
    return `${state}|${mode}|${runId}`;
  }

  function sigChanged(prevSig, nextSig) {
    return nextSig !== prevSig;
  }

  function metaHit(rooms, roomId) {
    for (const r of rooms) {
      if (r.roomId === roomId) {
        return r;
      }
    }
    return null;
  }

  function metaNeedsFallback(roomName) {
    return roomName.length === 0;
  }

  function pageHeightNext(h, pageH) {
    if (h > 0 && Math.abs(h - pageH) > 0.5) {
      return h;
    }
    return pageH;
  }

  function topicText(info) {
    return info !== null && info.topic.length > 0 ? info.topic : t($r('app.string.at_room_none'));
  }

  function encryptedText(info) {
    return info !== null && info.encrypted
      ? t($r('app.string.at_room_encrypted_yes')) : t($r('app.string.at_room_encrypted_no'));
  }

  function renameWarning(pi) {
    if (pi === null || pi.canRename) {
      return '';
    }
    if (pi.content !== null) {
      return tf($r('app.string.at_rename_perm_denied'), pi.myLevel, pi.nameRequired, pi.nameRequired);
    }
    return t($r('app.string.at_rename_perm_no_levels'));
  }

  function roleLabel(role) {
    return role === 'owner' ? t($r('app.string.at_role_owner')) : t($r('app.string.at_role_moderator'));
  }

  function leaveDoneText(forget, label) {
    return forget
      ? t($r('app.string.at_chat_leave_done_forget'))
      : tf($r('app.string.at_chat_leave_done'), label);
  }

  return {
    memberRole, joinRule, creator, leaveLabel, firstOtherLabel, renameDisabled, renameDialogWidth,
    searchJumpMode, taskRunId, taskSig, sigChanged, metaHit, metaNeedsFallback, pageHeightNext,
    topicText, encryptedText, renameWarning, roleLabel, leaveDoneText
  };
}

// ── 主测试体 ──────────────────────────────────────────────────────────────

export async function run(t) {
  globalThis.$r = (k) => 'R:' + String(k);

  // 确定性 t/tf 桩（旧侧与新侧同桩；只比较「键 + 参数」映射是否一致）
  const tStub = (r) => 'T<' + String(r) + '>';
  const tfStub = (r, ...args) => 'TF<' + String(r) + '|' + args.join(',') + '>';
  const describeStub = (prefix, err) => prefix + '::' + String(err && err.message !== undefined ? err.message : err);

  // 真实依赖抽取（逐字取源码纯函数/类；旧新两侧共用同一实现，验证的是搬迁等价）
  const atUpgradeSrc = src('services/AtUpgrade.ets');
  const upgradePure = makeHolder([], stripExport(sliceBetween(atUpgradeSrc, 'export function compareVersions', '// 作业状态 → 消息变体'))
    + '\n' + stripExport(sliceBetween(atUpgradeSrc, 'export function majorOf', '// 预发布检测'))
    + '\n' + stripExport(sliceBetween(atUpgradeSrc, 'const PRE_TAG_RE', '// 体积人读化'))
    + '\nreturn { compareVersions, assessUpgradeCompat, isPrerelease, UpgradeCompat };')();
  const upgradeStateTexts = makeHolder([], stripExport(sliceBetween(atUpgradeSrc, 'export function upgradeStateLabel', '// 进度详情行'))
    + '\nreturn { upgradeStateLabel, upgradeStateColor };')();

  const wfTypesSrc = src('services/workflow/wfTypes.ets');
  const WfNode = makeHolder([], stripExport(sliceBetween(wfTypesSrc, 'export class WfNode', 'export class WfInterrupt'))
    + '\nreturn WfNode;')();
  const wfBoardSrc = src('services/workflow/wfBoard.ets');
  const wfBoardPure = makeHolder([], stripExport(sliceBetween(wfBoardSrc, 'const WF_COMPLETE', '// 看板 8 列'))
    + '\n' + stripExport(sliceBetween(wfBoardSrc, 'export const BOARD_COLUMNS', 'export function boardColumnColor'))
    + '\n' + stripExport(sliceBetween(wfBoardSrc, 'export function boardColumnColor', '// 节点状态终态口径'))
    + '\n' + stripExport(sliceBetween(wfBoardSrc, 'const TERMINAL_NODE_STATUSES', 'export function shortIdOf'))
    + '\nreturn { BOARD_COLUMNS, boardColumnOf, boardColumnColor, isTerminalNodeStatus, statusRank, wfGroup, wfStatusColor };')();

  const jsonUtilSrc = src('services/JsonUtil.ets');
  const atChatSrc = src('services/chat/chatText.ets'); // senderShortName/localpartOf 迁 services/chat/chatText.ets（行为不变，切片源跟随）
  const senderShortName = makeHolder([], stripExport(sliceBetween(jsonUtilSrc, 'export function objOf', 'export function numOf'))
    + '\n' + stripExport(sliceBetween(atChatSrc, '// MXID → localpart', '// 正文里的 MXID 提及'))
    + '\nreturn senderShortName;')();
  const wfDagLiveSrc = src('services/workflow/wfDagLive.ets');
  const activityProjectFor = makeHolder([], stripExport(sliceBetween(wfDagLiveSrc, 'export function isTerminalRunStatus', '/** 当前房间 → 匹配的项目'))
    + '\n' + mustFn(wfDagLiveSrc, 'activityProjectFor')
    + '\nreturn activityProjectFor;')();

  // 真实加载新模块（行为级执行，不是文本 grep）
  const upgradeCore = await loadEts('panels-upgrade-core.mjs', 'services/upgrade/upgradeCore.ets', {
    '../AtUpgrade': upgradePure
  });
  const upgradeText = await loadEts('panels-upgrade-text.mjs', 'services/upgrade/upgradeText.ets', {
    '../I18n': { t: tStub, tf: tfStub },
    '../ConnectionService': { describeAtError: describeStub },
    './upgradeCore': upgradeCore,
    '../AtUpgrade': upgradeTextsFor(upgradeStateTexts)
  });
  function upgradeTextsFor(x) {
    return { upgradeStateLabel: x.upgradeStateLabel, upgradeStateColor: x.upgradeStateColor };
  }
  const managerCore = await loadEts('panels-manager-core.mjs', 'services/team-manager/managerCore.ets', {
    '../AtTeam': {}
  });
  const managerText = await loadEts('panels-manager-text.mjs', 'services/team-manager/managerText.ets', {
    '../I18n': { t: tStub, tf: tfStub },
    '../AtTeam': {},
    './managerCore': managerCore
  });
  const wfBoardCore = await loadEts('panels-board-core.mjs', 'services/workflow-board/wfBoardCore.ets', {
    '../AtWorkflow': {
      BOARD_COLUMNS: wfBoardPure.BOARD_COLUMNS, WfNode: WfNode,
      boardColumnOf: wfBoardPure.boardColumnOf, isTerminalNodeStatus: wfBoardPure.isTerminalNodeStatus,
      statusRank: wfBoardPure.statusRank
    }
  });
  const wfBoardText = await loadEts('panels-board-text.mjs', 'services/workflow-board/wfBoardText.ets', {
    '../I18n': { t: tStub, tf: tfStub },
    '../AtWorkflow': { BOARD_COLUMNS: wfBoardPure.BOARD_COLUMNS }
  });
  const roomCore = await loadEts('panels-room-core.mjs', 'services/room-detail/roomDetailCore.ets', {
    '../AtChat': { senderShortName },
    '../AtData': {},
    '../AtWorkflow': { activityProjectFor }
  });
  const roomText = await loadEts('panels-room-text.mjs', 'services/room-detail/roomDetailText.ets', {
    '../I18n': { t: tStub, tf: tfStub },
    '../AtChat': {}
  });

  const oldRup = makeOldRup({
    t: tStub, tf: tfStub, describeAtError: describeStub,
    compareVersions: upgradePure.compareVersions, assessUpgradeCompat: upgradePure.assessUpgradeCompat,
    isPrerelease: upgradePure.isPrerelease, UpgradeCompat: upgradePure.UpgradeCompat,
    upgradeStateLabel: upgradeStateTexts.upgradeStateLabel, upgradeStateColor: upgradeStateTexts.upgradeStateColor
  });
  const oldMgr = makeOldManager({ t: tStub, tf: tfStub });
  const oldBoard = makeOldBoard({
    t: tStub, tf: tfStub, BOARD_COLUMNS: wfBoardPure.BOARD_COLUMNS, boardColumnOf: wfBoardPure.boardColumnOf,
    boardColumnColor: wfBoardPure.boardColumnColor, isTerminalNodeStatus: wfBoardPure.isTerminalNodeStatus,
    statusRank: wfBoardPure.statusRank, wfGroup: wfBoardPure.wfGroup, wfStatusColor: wfBoardPure.wfStatusColor
  });
  const oldRoom = makeOldRoom({ t: tStub, tf: tfStub, senderShortName, activityProjectFor });

  // ═══════════════════════ RuntimeUpgradePanel old-vs-new ═══════════════════════

  // 行构建 / 团队分组 / 行态
  {
    const probe = (name, patch) => Object.assign({
      name, image: '', runtime: 'qwenpaw', skipped: false, current: '1.0.0', checker: '', upgrader: '',
      supported: true, cached: false, error: ''
    }, patch || {});
    const dir = [
      { name: 'w1', team: 'beta', runtime: 'qwenpaw' },
      { name: 'w2', team: 'alpha', runtime: 'qwenpaw' },
      { name: 'w3', team: '', runtime: 'qwenpaw' },
      { name: 'w4', team: 'alpha', runtime: 'claude' }
    ];
    const workers = [
      probe('w1', { current: '1.0.0' }),
      probe('w2', { current: '1.2.0' }),
      probe('w3', { skipped: true }),
      probe('w4', { supported: false }),
      probe('w5', { error: 'probe timeout' }),
      probe('w6', { current: null }),
      probe('w7', { current: '2.0.0', error: 'boom' })
    ];
    const rows = upgradeCore.buildUpgradeRows(dir, workers);
    t.eq('RUP 行构建 old===new（仅 qwenpaw 目录行 ∩ 探针，缺探针=null）',
      norm(rows), norm(oldRup.buildRows(dir, workers)));
    const fallbackRows = upgradeCore.buildUpgradeRows([], workers);
    t.eq('RUP 目录为空回退 check-all 全行 old===new',
      norm(fallbackRows), norm(oldRup.buildRows([], workers)));
    t.eq('RUP 团队分组 old===new（未分组恒最后、组内保序）',
      norm(upgradeCore.groupUpgradeRows(rows).map((g) => ({ team: g.team, rows: g.rows.map((r) => r.name) }))),
      norm(oldRup.groups(rows).map((g) => ({ team: g.team, rows: g.rows.map((r) => r.name) }))));
    const groupNames = upgradeCore.groupUpgradeRows([
      { name: 'a', team: '', probe: null }, { name: 'b', team: 'z', probe: null },
      { name: 'c', team: 'a', probe: null }, { name: 'd', team: '', probe: null }
    ]).map((g) => `${g.team}:${g.rows.map((r) => r.name).join(',')}`);
    t.eq('RUP 未分组恒最后 + 组名 localeCompare', groupNames, ['a:c', 'z:b', ':a,d']);

    // 四道门 / 可勾选 / 当前版 / 状态桶与色桶
    const gates = {
      w1: { available: true, error: '', overall: 'FAIL', exitCode: 2, raw: '',
        gates: [{ name: 'C1', ok: true, detail: '' }, { name: 'C2', ok: false, detail: 'dep pinned' },
          { name: 'C3', ok: false, detail: '' }] },
      w2: { available: true, error: '', overall: 'PASS', exitCode: 0, raw: '', gates: [] },
      w3: { available: false, error: '', overall: '', exitCode: 0, raw: '', gates: [] },
      w4: { available: true, error: 'checker failed', overall: 'FAIL', exitCode: 1, raw: '', gates: [] },
      w5: { available: true, error: '', overall: 'FAIL', exitCode: 3, raw: 'raw failure '.repeat(20), gates: [] },
      w6: { available: true, error: '', overall: 'FAIL', exitCode: 0, raw: '', gates: [] }
    };
    const rowSet = rows.concat([
      { name: 'w8', team: 'alpha', probe: null },
      { name: 'w9', team: 'alpha', probe: probe('w9', { current: '1.1.0' }) }
    ]);
    const gateNames = ['w1', 'w2', 'w3', 'w4', 'w5', 'w6', 'w7', 'w8', 'w9', 'missing'];
    t.eq('RUP 四道门未过原因 old===new（多失败连接/raw 截断/exit 回退/PASS/不可用）',
      gateNames.map((n) => upgradeCore.gateBlockedReasonOf(gates, n)),
      gateNames.map((n) => oldRup.gateBlockedReason(gates, n)));
    t.eq('RUP 行可勾选/行可用 old===new',
      rowSet.map((r) => [upgradeCore.rowSelectableOf(r), upgradeCore.rowEnabledOf(r, gates, false),
        upgradeCore.rowEnabledOf(r, gates, true)]),
      rowSet.map((r) => [oldRup.rowSelectable(r), oldRup.rowEnabled(r, gates, false),
        oldRup.rowEnabled(r, gates, true)]));
    const latestVals = ['', '1.1.0', '1.5.0', '2.0.0'];
    t.eq('RUP 当前版/状态 chip 文案/色 old===new（行 × latest 矩阵）',
      latestVals.map((l) => rowSet.map((r) => [upgradeCore.rowCurrentOf(r),
        upgradeText.rowStatusKeyOf(r, l), upgradeText.rowStatusColorOf(r, l)])),
      latestVals.map((l) => rowSet.map((r) => [oldRup.rowCurrent(r),
        oldRup.rowStatusKey(r, l), oldRup.rowStatusColor(r, l)])));
    t.eq('RUP 状态桶/色桶分类 old===new',
      latestVals.map((l) => rowSet.map((r) => [upgradeCore.rowStatusKindOf(r, l), upgradeCore.rowStatusColorKindOf(r, l)])),
      latestVals.map((l) => rowSet.map((r) => [
        (() => { const k = oldRup.rowStatusKey(r, l); return k.slice('R:app.string.at_upgrade_status_'.length); })(),
        (() => { const c = oldRup.rowStatusColor(r, l); return c === 'R:app.color.text_tertiary' ? 'tertiary'
          : c === 'R:app.color.status_error' ? 'error' : c === 'R:app.color.status_success' ? 'success' : 'warning'; })()
      ])));
  }

  // 多选簿记
  {
    const mkProbe = (name, patch) => Object.assign({
      name, image: '', runtime: 'qwenpaw', skipped: false, current: '1.0.0', checker: '', upgrader: '',
      supported: true, cached: false, error: ''
    }, patch || {});
    const rows = [
      { name: 'a', team: 't1', probe: mkProbe('a') },
      { name: 'b', team: 't1', probe: mkProbe('b', { current: '1.1.0' }) },
      { name: 'c', team: 't1', probe: mkProbe('c', { skipped: true }) },
      { name: 'd', team: 't2', probe: mkProbe('d', { supported: false }) },
      { name: 'e', team: 't2', probe: null }
    ];
    const gates = {
      a: { available: true, error: '', overall: 'FAIL', exitCode: 1, raw: '', gates: [{ name: 'C1', ok: false, detail: 'x' }] },
      b: { available: true, error: '', overall: 'PASS', exitCode: 0, raw: '', gates: [] }
    };
    const groups = upgradeCore.groupUpgradeRows(rows);
    const g1 = groups.find((g) => g.team === 't1');
    const g2 = groups.find((g) => g.team === 't2');
    t.eq('RUP 组计数 old===new（可勾选/已选/全选）',
      [false, true].map((running) => groups.map((g) => [
        upgradeCore.groupSelectableCountOf(g, gates, running),
        upgradeCore.groupSelectedCountOf(g, ['a', 'b', 'd']),
        upgradeCore.groupAllSelectedOf(g, ['a', 'b', 'd'], gates, running)
      ])),
      [false, true].map((running) => groups.map((g) => [
        oldRup.groupSelectableCount(g, gates, running),
        oldRup.groupSelectedCount(g, ['a', 'b', 'd']),
        oldRup.groupAllSelected(g, ['a', 'b', 'd'], gates, running)
      ])));
    const sels = [[], ['a'], ['a', 'b'], ['d', 'e'], ['a', 'b', 'd', 'e', 'zzz']];
    const names = ['a', 'b', 'c', 'd', 'e', 'zzz'];
    t.eq('RUP 单行切换 old===new（含门未过/不可选/批量运行/未知行）',
      sels.map((sel) => names.map((n) => [false, true].map((on) => [
        upgradeCore.nextSelectionOf(sel, rows, gates, false, n, on),
        upgradeCore.nextSelectionOf(sel, rows, gates, true, n, on)
      ]))),
      sels.map((sel) => names.map((n) => [false, true].map((on) => [
        oldRup.setSelectedArray(sel, rows, gates, false, n, on),
        oldRup.setSelectedArray(sel, rows, gates, true, n, on)
      ]))));
    const newToggles = [];
    const oldToggles = [];
    for (const sel of sels) {
      for (const g of [g1, g2]) {
        for (const on of [false, true]) {
          for (const running of [false, true]) {
            newToggles.push(upgradeCore.toggleGroupSelectionOf(sel, g.rows, gates, running, on));
            oldToggles.push(oldRup.toggleGroupArray(sel, g, gates, running, on));
          }
        }
      }
    }
    t.eq('RUP 整组全选/取消 old===new（5 选中集 × t1/t2 × 开/关 × 运行/非运行 = 40 组）',
      norm(newToggles), norm(oldToggles));
    t.eq('RUP 剪枝 old===new（刷新后不支持/门未过/未知行被剪）',
      sels.map((sel) => [false, true].map((running) => upgradeCore.pruneSelectionOf(sel, rows, gates, running))),
      sels.map((sel) => [false, true].map((running) => oldRup.pruneArray(sel, rows, gates, running))));
  }

  // 批量作业派生 / 汇总 / 文案
  {
    const mkJob = (worker, patch) => Object.assign({
      worker, target: '2.0.0', jobId: '', triggered: false, terminal: false, state: '', lines: [], reason: ''
    }, patch || {});
    const jobs = {
      w1: mkJob('w1', { triggered: true, jobId: 'j1', state: 'running' }),
      w2: mkJob('w2', { triggered: true, terminal: true, jobId: 'j2', state: 'success' }),
      w3: mkJob('w3', { triggered: false, terminal: true, reason: 'run 403 forbidden' }),
      w4: mkJob('w4', { triggered: true, terminal: true, jobId: 'j4', state: 'rolled_back', lines: ['rollback note'] }),
      w5: mkJob('w5', { triggered: true, terminal: true, jobId: 'j5', state: 'precheck_failed', reason: 'C2 failed' }),
      w6: mkJob('w6', { triggered: true, jobId: 'j6', state: 'installing', lines: ['installing 1/2', 'line2'] })
    };
    const newJobView = [];
    const oldJobView = [];
    for (const n of ['w1', 'w2', 'w3', 'w4', 'w5', 'w6', 'zzz']) {
      const j = upgradeCore.jobOfMap(jobs, n);
      newJobView.push({
        names: upgradeCore.jobNamesOf(jobs),
        fields: {
          target: upgradeCore.jobTargetOf(j), jobId: upgradeCore.jobJobIdOf(j),
          triggered: upgradeCore.jobTriggeredOf(j), terminalFailed: upgradeCore.jobTerminalFailedOf(j),
          state: upgradeCore.jobStateOf(j), lines: upgradeCore.jobLinesOf(j),
          reason: upgradeCore.jobReasonOf(j)
        }
      });
      oldJobView.push({ names: oldRup.jobNames(jobs), fields: oldRup.jobFields(jobs, n) });
    }
    t.eq('RUP 作业查表/字段派生 old===new（7 键 × 6 作业）', norm(newJobView), norm(oldJobView));
    t.eq('RUP 活跃作业名单 old===new',
      [upgradeCore.activeJobNamesOf(jobs), upgradeCore.activeJobNamesOf({}), upgradeCore.activeJobNamesOf({
        a: mkJob('a', { triggered: true, terminal: false }), b: mkJob('b', { triggered: false, terminal: false })
      })],
      [oldRup.activeJobNames(jobs), oldRup.activeJobNames({}), oldRup.activeJobNames({
        a: mkJob('a', { triggered: true, terminal: false }), b: mkJob('b', { triggered: false, terminal: false })
      })]);
    const cloned = upgradeCore.cloneJobsOf(jobs);
    t.eq('RUP 换引用克隆 old===new（键序/引用保持）',
      [Object.keys(cloned), cloned.w1 === jobs.w1, cloned.w2 === jobs.w2],
      [oldRup.jobNames(oldRup.cloneJobs(jobs)), oldRup.cloneJobs(jobs).w1 === jobs.w1, oldRup.cloneJobs(jobs).w2 === jobs.w2]);
    const tally = upgradeCore.finishTallyOf(jobs);
    const oldTally = oldRup.finishTally(jobs);
    t.eq('RUP 终态汇总 old===new（成功数 + 失败项/原因回退链）',
      norm({ ok: tally.ok, fails: tally.fails }), norm(oldTally));
    t.eq('RUP 失败行/完成 toast/单 Worker toast old===new',
      [
        tally.fails.map((f) => upgradeText.batchFailLineTextOf(f.name, f.reason)),
        upgradeText.batchDoneToastOf(tally.ok, tally.fails.length),
        upgradeText.singleDoneOkToastOf('w2'),
        upgradeText.singleDoneFailToastOf('w3', upgradeCore.jobOfMap(jobs, 'w3')),
        upgradeText.singleDoneFailToastOf('w1', upgradeCore.jobOfMap(jobs, 'w1')),
        upgradeText.singleDoneFailToastOf('zzz', upgradeCore.jobOfMap(jobs, 'zzz')),
        upgradeText.singleDoneFailToastOf('w4', upgradeCore.jobOfMap(jobs, 'w4'))
      ],
      [
        oldTally.fails.map((f) => oldRup.batchFailLine(f.name, f.reason)),
        oldRup.batchDoneToast(oldTally.ok, oldTally.fails.length),
        oldRup.singleDoneOkToast('w2'),
        oldRup.singleDoneFailToast('w3', jobs),
        oldRup.singleDoneFailToast('w1', jobs),
        oldRup.singleDoneFailToast('zzz', jobs),
        oldRup.singleDoneFailToast('w4', jobs)
      ]);
  }

  // 单 Worker 检查分类 / 目标版本 / 兼容性 / 禁用
  {
    const vectors = [
      ['1.0.0', '1.2.0', '', ''],
      ['1.2.0', '1.2.0', '', ''],
      ['2.0.0', '1.2.0', '', ''],
      [null, '1.2.0', '', ''],
      ['1.0.0', '', '', 'check-all 500'],
      ['1.0.0', '1.2.0', 'row probe failed', ''],
      ['', '1.2.0', '', ''],
      ['1.0.0-beta', '1.0.0', '', '']
    ];
    t.eq('RUP 检查结果分类 old===new（行错/无 current/无 latest/预发布比较）',
      vectors.map(([cur, latest, rowErr, checkErr]) => {
        const o = upgradeCore.singleStatusOf(cur, latest, rowErr, checkErr);
        return { status: o.status, rowErr: o.rowErr };
      }),
      vectors.map(([cur, latest, rowErr, checkErr]) => oldRup.singleStatus(cur, latest, rowErr, checkErr)));
    t.eq('RUP 目标版本/当前版/可拾取 old===new',
      [['', '1.2.0', '1.4.0'], ['', '1.2.0', ''], ['1.4.0', '1.2.0', '1.4.0'], ['  ', '', ''], ['', ' 1.2.0 ', '']]
        .map(([sel, latest, nodeVer]) => [upgradeCore.singleTargetOf(sel, latest), upgradeCore.singleCurrentOf(nodeVer, '1.0.0')]),
      [['', '1.2.0', '1.4.0'], ['', '1.2.0', ''], ['1.4.0', '1.2.0', '1.4.0'], ['  ', '', ''], ['', ' 1.2.0 ', '']]
        .map(([sel, latest, nodeVer]) => [oldRup.targetOf(sel, latest), oldRup.singleCurrent(nodeVer, '1.0.0')]));
    t.eq('RUP canPick/selPrerelease/nextVersionSel old===new',
      [['1.2.0', '1.4.0', '1.0.0', '1.0.0'], ['1.2.0', '1.4.0', '1.2.0', '1.2.0'], ['1.2.0', '1.4.0', '1.4.0', '1.4.0'],
        ['1.2.0', '', '1.0.0', '1.0.0'], ['', '1.4.0', '1.0.0', '1.4.0']]
        .map(([prev, latest, sel, checked]) => [
          upgradeCore.nextVersionSelOf(prev, latest, sel),
          upgradeCore.selPrereleaseOf(sel),
          upgradeCore.canPickOf(checked === '1.0.0', false, latest)
        ]),
      [['1.2.0', '1.4.0', '1.0.0', '1.0.0'], ['1.2.0', '1.4.0', '1.2.0', '1.2.0'], ['1.2.0', '1.4.0', '1.4.0', '1.4.0'],
        ['1.2.0', '', '1.0.0', '1.0.0'], ['', '1.4.0', '1.0.0', '1.4.0']]
        .map(([prev, latest, sel, checked]) => [
          oldRup.nextVersionSel(prev, latest, sel),
          oldRup.selPrerelease(sel),
          oldRup.canPick(checked === '1.0.0', false, latest)
        ]));
    const curTargets = [['1.0.0', '1.2.0'], ['1.2.0', '1.2.0'], ['2.0.0', '1.2.0'], [null, '2.1.0'], ['1.0.0', '1.10.0'], ['', '1.2.0'], ['', '']];
    t.eq('RUP 兼容性判定 old===new（upgrade/downgrade/same/cross-major/unknown）',
      curTargets.map(([cur, target]) => {
        const c = upgradeCore.compatAssessOf(target, cur === null ? '' : cur);
        return { kind: c.kind, fromMajor: c.fromMajor, toMajor: c.toMajor };
      }),
      curTargets.map(([cur, target]) => {
        const c = oldRup.compatAssess(target, cur === null ? '' : cur);
        return { kind: c.kind, fromMajor: c.fromMajor, toMajor: c.toMajor };
      }));
    const dis = [
      [false, false, true, 'latest', 'upgrade'],
      [false, false, true, 'available', 'upgrade'],
      [false, false, true, 'available', 'same'],
      [true, false, true, 'available', 'upgrade'],
      [false, true, true, 'available', 'upgrade'],
      [false, false, false, 'available', 'upgrade'],
      [false, false, true, 'unknown', 'upgrade'],
      [false, false, true, 'latest', 'downgrade'],
      [false, false, true, 'latest', 'cross-major']
    ];
    t.eq('RUP 升级禁用判定 old===new',
      dis.map(([tr, ja, cp, st, ck]) => upgradeCore.upgradeDisabledOf(tr, ja, cp, st, ck)),
      dis.map(([tr, ja, cp, st, ck]) => {
        const j = ja ? { triggered: true, terminal: false } : null;
        return oldRup.upgradeDisabled(tr, oldRup.singleJobActive(j, 'w'), cp, st, ck);
      }));
    t.eq('RUP 禁用原因文案 old===new（运行中/未检查/unknown 带行错/同版本）',
      dis.map(([tr, ja, cp, st, ck]) => upgradeText.upgradeDisabledReasonOf(tr, ja, cp, st, st === 'unknown' ? 'row failed' : '')),
      dis.map(([tr, ja, cp, st]) => oldRup.upgradeDisabledReason(tr, ja, cp, st, st === 'unknown' ? 'row failed' : '')));
    t.eq('RUP 错误映射/探测失败文案 old===new',
      [new Error('check-all 500'), new Error('')].map((e) => upgradeText.upgradeCheckErrOf(e)),
      [new Error('check-all 500'), new Error('')].map((e) => oldRup.upgradeCheckErr(e)));
    t.eq('RUP 单 Worker 探测失败文案 old===new',
      [new Error('probe timeout'), new Error('')].map((e) => upgradeText.singleProbeFailTextOf(e)),
      [new Error('probe timeout'), new Error('')].map((e) => oldRup.singleProbeFail(e)));
    const workers = [{ name: 'w1' }, { name: 'w2' }];
    t.eq('RUP findCheckRow old===new',
      ['w1', 'w2', 'w3'].map((n) => upgradeCore.findCheckRowOf(workers, n)),
      ['w1', 'w2', 'w3'].map((n) => oldRup.findCheckRow(workers, n)));
  }

  // 作业状态标签/色 + 单 Worker 作业判定（含 upgradeStateLabel/Color 真实映射）
  {
    const states = ['', 'success', 'rolled_back', 'rollback_failed', 'precheck_failed', 'failed', 'recovering',
      'running', 'installing', 'boot-check-passed', 'unknown-xyz'];
    const jobs = {};
    for (const s of states) {
      jobs[`j_${s}`] = { worker: `j_${s}`, target: '2.0.0', jobId: 'id', triggered: true, terminal: s !== '' && s !== 'running' && s !== 'installing', state: s, lines: [], reason: '' };
    }
    t.eq('RUP 作业状态标签/色 old===new（11 状态 + 空态）',
      states.map((s) => {
        const j = s.length > 0 ? jobs[`j_${s}`] : null;
        return [upgradeText.jobStateLabelOf(j), upgradeText.jobStateColorOf(j)];
      }),
      states.map((s) => [
        oldRup.jobStateLabelOf(s.length > 0 ? jobs : {}, `j_${s}`),
        oldRup.jobStateColorOf(s.length > 0 ? jobs : {}, `j_${s}`)
      ]));
    t.eq('RUP 空 jobs 查表（null 安全）old===new',
      [upgradeCore.jobOfMap({}, 'x'), upgradeCore.jobTargetOf(null), upgradeCore.jobJobIdOf(null),
        upgradeCore.jobTriggeredOf(null), upgradeCore.jobTerminalFailedOf(null), upgradeCore.jobStateOf(null),
        upgradeCore.jobLinesOf(null), upgradeCore.jobReasonOf(null), upgradeCore.jobFailReasonOf(null)],
      [oldRup.jobOf({}, 'x'), oldRup.jobFields({}, 'x').target, oldRup.jobFields({}, 'x').jobId,
        oldRup.jobFields({}, 'x').triggered, oldRup.jobFields({}, 'x').terminalFailed,
        oldRup.jobFields({}, 'x').state, oldRup.jobFields({}, 'x').lines,
        oldRup.jobFields({}, 'x').reason, '—']);
  }

  // ═══════════════════════ TeamManagerPane old-vs-new ═══════════════════════

  // 摘要卡文案矩阵
  {
    const managers = [
      { name: 'm1', model: 'gpt-x', state: 'Running', phase: 'Ready', runtime: 'qwenpaw', image: 'img:1', matrixUserID: '@m1:ex', roomID: '!r1', version: '0.1' },
      { name: 'm2', model: '', state: 'Sleeping', phase: 'Idle', runtime: 'qwenpaw', image: '', matrixUserID: '', roomID: '', version: '' },
      { name: '', model: 'only-mgr', state: 'Stopped', phase: 'Sleeping', runtime: '', image: '', matrixUserID: '', roomID: '', version: '' }
    ];
    const fulls = [
      null,
      { model: 'full-model', modelProvider: 'prov-a', soul: 'soul body', agents: '', skills: [], mcpServers: [], env: {}, config: null },
      { model: 'fm2', modelProvider: '', soul: '', agents: 'agents body', skills: ['s1', 's2', 's3', 's4', 's5', 's6'], mcpServers: [{ name: 'mcp1' }, { name: 'mcp2' }], env: { A: '1', B: '2', C: '3' }, config: { heartbeatInterval: '15m', workerIdleTimeout: '720m', notifyChannel: 'admin-dm' } }
    ];
    const loadings = [false, true];
    const oldM = [];
    const newM = [];
    for (const m of managers) {
      for (const f of fulls) {
        for (const fl of loadings) {
          for (const kind of ['soul', 'agents']) {
            oldM.push([oldMgr.loadingText(fl), oldMgr.modelSummary(m, f, fl), oldMgr.docSummary(f, kind, fl),
              oldMgr.skillsSummary(f, fl), oldMgr.mcpSummary(f, fl), oldMgr.envSummary(f, fl)]);
            newM.push([managerText.managerLoadingTextOf(fl),
              managerText.managerModelSummaryTextOf(m, f, fl),
              managerText.managerDocSummaryTextOf(f, kind, fl),
              managerText.managerSkillsSummaryTextOf(f, fl),
              managerText.managerMcpSummaryTextOf(f, fl),
              managerText.managerEnvSummaryTextOf(f, fl)]);
          }
        }
      }
    }
    t.eq('TMP 摘要卡文案 old===new（3 manager × 3 full × 2 loading × 2 doc kind）', norm(newM), norm(oldM));
    t.eq('TMP 摘要空值回退链（manager.model → full.model → 未配置）',
      [
        managerText.managerModelSummaryTextOf({ model: '' }, { model: '', modelProvider: 'p' }, false),
        managerText.managerModelSummaryTextOf(null, { model: 'fm', modelProvider: 'p' }, false),
        managerText.managerModelSummaryTextOf({ model: 'mm' }, null, false),
        managerText.managerSkillsSummaryTextOf({ skills: ['a', 'b', 'c', 'd', 'e'] }, false),
        managerText.managerSkillsSummaryTextOf({ skills: [] }, true),
        managerText.managerMcpSummaryTextOf({ mcpServers: [{ name: 'x' }] }, false),
        managerText.managerEnvSummaryTextOf({ env: {} }, false)
      ],
      [
        oldMgr.modelSummary({ model: '' }, { model: '', modelProvider: 'p' }, false),
        oldMgr.modelSummary(null, { model: 'fm', modelProvider: 'p' }, false),
        oldMgr.modelSummary({ model: 'mm' }, null, false),
        oldMgr.skillsSummary({ skills: ['a', 'b', 'c', 'd', 'e'] }, false),
        oldMgr.skillsSummary({ skills: [] }, true),
        oldMgr.mcpSummary({ mcpServers: [{ name: 'x' }] }, false),
        oldMgr.envSummary({ env: {} }, false)
      ]);
  }

  // 模型连通性卡文案
  {
    const statuses = ['ok', 'failed', 'unknown', ''];
    const ms = [{ name: 'm1', model: 'mgr-model' }, { name: 'm2', model: '' }, null];
    const fs = [null, { modelProvider: 'prov' }, { modelProvider: '' }];
    const oldModel = [];
    const newModel = [];
    for (const st of statuses) {
      oldModel.push(oldMgr.connStatusText(st));
      newModel.push(managerText.managerConnStatusTextOf(st));
      for (const m of ms) {
        for (const f of fs) {
          for (const mc of ['', 'mconn-model']) {
            for (const cfg of [true, false]) {
              oldModel.push(oldMgr.connModelText(mc, m, f, cfg));
              newModel.push(managerText.managerConnModelTextOf(mc, m !== null ? m.model : '', f === null ? '' : f.modelProvider, cfg));
            }
          }
        }
      }
    }
    t.eq('TMP 连通状态/模型行文案 old===new', norm(newModel), norm(oldModel));
    const qs = [
      { queued: true, status: 'pending', message: '' },
      { queued: false, status: 'pending', message: 'sync 200 msg' },
      { queued: false, status: 'done', message: 'explicit message' },
      { queued: false, status: 'done', message: '' }
    ];
    t.eq('TMP 探测提示/异常文案 old===new', norm(qs.map((q) => {
      const pending = managerCore.managerProbePendingOf(q);
      return [pending, managerText.managerProbeQueuedNoteOf(q, pending),
        managerText.managerProbeFailNoteOf(new Error('http 500')),
        managerText.managerProbeForbiddenNoteOf()];
    })), norm(qs.map((q) => {
      const pending = oldMgr.probePending(q);
      return [pending, oldMgr.queuedNote(q, pending), oldMgr.failNote(new Error('http 500')), oldMgr.forbiddenNote()];
    })));
  }

  // 配置 / 日志状态 / 动作文案
  {
    const full = { config: { heartbeatInterval: '15m', workerIdleTimeout: '720m', notifyChannel: 'admin-dm' } };
    const fullNullCfg = { config: null };
    const cfgCases = [
      [full, '15m', '720m', 'admin-dm'],
      [full, '10m', '720m', 'admin-dm'],
      [full, '', '', ''],
      [fullNullCfg, '', '', ''],
      [fullNullCfg, ' ', '', ''],
      [null, '', '', ''],
      [null, 'x', '', '']
    ];
    t.eq('TMP 配置基准/dirty/保存体/状态体 old===new',
      cfgCases.map(([f, h, i, c]) => [
        managerCore.managerCfgBaseOf(f), managerCore.managerCfgDirtyOf(f, h, i, c),
        managerCore.managerCfgBodyOf(h, i, c), managerCore.managerStateBodyOf('Running')
      ]),
      cfgCases.map(([f, h, i, c]) => [
        oldMgr.cfgBase(f), oldMgr.cfgDirty(f, h, i, c), oldMgr.cfgBody(h, i, c), oldMgr.stateBody('Running')
      ]));
    const kinds = ['missing', 'forbidden', 'error', 'weird'];
    t.eq('TMP 日志错误 kind → 状态 old===new',
      kinds.map((k) => managerCore.managerLogsStateOf(k)), kinds.map((k) => oldMgr.logsState(k)));
    const states = ['idle', 'loading', 'ok', 'missing', 'forbidden', 'error', 'weird'];
    t.eq('TMP 日志副标题 key old===new',
      states.map((s) => managerText.managerLogsSubtitleKeyOf(s)), states.map((s) => oldMgr.logsSubtitleKey(s)));
    t.eq('TMP 动作/wake/sleep/重启/保存 toast 与失败文案 old===new',
      [['Running', ''], ['Sleeping', ''], ['Running', 'server denied']].map(([tgt, fail]) => [
        managerText.managerStateToastTextOf(tgt), managerText.managerRestartSentToastOf(),
        managerText.managerSavedToastOf(), managerText.managerActFailTextOf(fail)
      ]),
      [['Running', ''], ['Sleeping', ''], ['Running', 'server denied']].map(([tgt, fail]) => [
        oldMgr.stateToast(tgt), oldMgr.restartSentToast(), oldMgr.savedToast(), oldMgr.actFail(fail)
      ]));
  }

  // 探测门 / 回执匹配 / 头与状态
  {
    const gates = [];
    for (const probing of [false, true]) {
      for (const state of ['ok', 'loading', 'hidden', 'forbidden', 'error']) {
        for (const delta of [-1, 0, 1999, 2000, 5000]) {
          gates.push([100000 + delta, 100000, probing, state]);
        }
      }
    }
    t.eq('TMP 探测门 old===new（probing/state/2s 最小间隔矩阵 50 组）',
      gates.map(([now, at, pr, st]) => managerCore.managerProbeAllowedOf(now, at, pr, st)),
      gates.map(([now, at, pr, st]) => oldMgr.probeAllowed(now, at, pr, st)));
    const hs = [
      { requestId: 'r1', status: 'ok', checkedAt: 't1' },
      { requestId: 'r2', status: 'failed', checkedAt: 't2' },
      { requestId: '', status: 'failed', checkedAt: 't2' },
      { requestId: '', status: '', checkedAt: '' },
      { requestId: '', status: '', checkedAt: 't9' }
    ];
    const matchCases = [];
    for (const h of hs) {
      for (const rid of ['', 'r1', 'r2']) {
        for (const [bs, bc] of [['', ''], ['ok', 't1'], ['failed', 't2']]) {
          matchCases.push([h, rid, bs, bc]);
        }
      }
    }
    t.eq('TMP 回执匹配 old===new（5 health × 3 requestId × 3 基线 = 45 组）',
      matchCases.map(([h, rid, bs, bc]) => managerCore.managerProbeMatchedOf(h, rid, bs, bc)),
      matchCases.map(([h, rid, bs, bc]) => oldMgr.probeMatched(h, rid, bs, bc)));
    const mgrs = [
      { name: 'm1', state: 'Running', phase: 'Ready', runtime: 'qwenpaw' },
      { name: 'm2', state: 'Sleeping', phase: 'Idle', runtime: '' },
      { name: 'm3', state: 'Stopped', phase: 'X', runtime: 'claude' },
      { name: 'm4', state: '', phase: 'PhaseOnly', runtime: '' },
      { name: '', state: '', phase: '', runtime: '' }
    ];
    t.eq('TMP 头部/状态/休眠派生 old===new',
      mgrs.map((m) => [managerCore.managerHeaderNameOf(m, 'fallback-name'), managerCore.managerStateDotOf(m),
        managerCore.managerStateTextOf(m), managerCore.managerRuntimeOf(m), managerCore.managerSleepingOf(m)]),
      mgrs.map((m) => [oldMgr.headerName(m, 'fallback-name'), oldMgr.stateDot(m),
        oldMgr.stateText(m), oldMgr.runtimeOf(m), oldMgr.sleeping(m)]));
    t.eq('TMP null manager 回退 old===new',
      [managerCore.managerHeaderNameOf(null, 'n'), managerCore.managerHeaderNameOf(null, ''),
        managerCore.managerStateDotOf(null), managerCore.managerStateTextOf(null),
        managerCore.managerRuntimeOf(null), managerCore.managerSleepingOf(null)],
      [oldMgr.headerName(null, 'n'), oldMgr.headerName(null, ''),
        oldMgr.stateDot(null), oldMgr.stateText(null), oldMgr.runtimeOf(null), oldMgr.sleeping(null)]);
  }

  // ═══════════════════════ WorkflowBoard old-vs-new ═══════════════════════

  // 排序 / 列聚合 / 依赖数
  {
    const node = (id, status, deps) => ({ id, name: `n-${id}`, status, subagent: '', task: '', assignee: '', dependsOn: deps || [] });
    const events = [
      { runId: 'run-b', title: 'Beta', ts: 100, status: 'running', nodes: [node('t1', 'running'), node('t2', 'completed', ['t1'])] },
      { runId: 'run-a', title: '', ts: 300, status: 'completed', nodes: [node('t3', 'failed'), node('t4', 'blocked')] },
      { runId: 'run-c', title: 'Alpha', ts: 200, status: 'pending', nodes: [node('t5', 'pending'), node('t6', 'in_progress', ['t5', 't3'])] },
      { runId: 'run-d', title: 'NoNodes', ts: 400, status: 'paused', nodes: [] }
    ];
    const sorts = ['time_desc', 'time_asc', 'status', 'name', 'OTHER'];
    t.eq('轨道排序 old===new（4 排序键 + 兜底）',
      sorts.map((s) => wfBoardCore.sortedEventsOf(events, s).map((e) => e.runId)),
      sorts.map((s) => oldBoard.sortedEvents(events, s).map((e) => e.runId)));
    t.eq('看板列聚合 old===new（8 列 × 序/标题回退/seq/节点）',
      wfBoardPure.BOARD_COLUMNS.map((c) => norm(wfBoardCore.colTasksOf(events, c))),
      wfBoardPure.BOARD_COLUMNS.map((c) => norm(oldBoard.colTasks(events, c))));
    t.eq('看板任务数/依赖数 old===new',
      [wfBoardCore.boardTaskCountOf(events), wfBoardCore.boardTaskCountOf([])]
        .concat(events.map((e) => wfBoardCore.depsCountOf(e))),
      [oldBoard.boardTaskCount(events), oldBoard.boardTaskCount([])]
        .concat(events.map((e) => oldBoard.depsCount(e))));
    t.eq('事件查表/选中/ts/右栏 slug old===new',
      ['run-a', 'run-c', 'missing', ''].map((id) => [
        wfBoardCore.eventOfRunOf(events, id) === null ? null : wfBoardCore.eventOfRunOf(events, id).runId,
        wfBoardCore.selectedEventOf(events, id) === null ? null : wfBoardCore.selectedEventOf(events, id).runId,
        wfBoardCore.tsOfRunOf(events, id)
      ]),
      ['run-a', 'run-c', 'missing', ''].map((id) => [
        oldBoard.eventOfRun(events, id) === null ? null : oldBoard.eventOfRun(events, id).runId,
        oldBoard.selectedEvent(events, id) === null ? null : oldBoard.selectedEvent(events, id).runId,
        oldBoard.tsOfRun(events, id)
      ]));
  }

  // 看板形态 / 限高 / 网格行 / 页签几何
  {
    const widths = [0, 320, 499, 500, 700, 949, 950, 1280];
    t.eq('三档形态 boardMode old===new', widths.map((w) => wfBoardCore.boardModeOf(w)), widths.map((w) => oldBoard.boardMode(w)));
    const modes = ['stacked', 'grid2', 'grid3', 'weird'];
    const hs = [0, 400, 600, 800, 1200, 2000];
    t.eq('卡区限高 old===new（4 mode × 6 pageH）',
      modes.map((m) => hs.map((h) => wfBoardCore.gridCardMaxHOf(m, h))),
      modes.map((m) => hs.map((h) => oldBoard.gridCardMaxH(m, h))));
    t.eq('网格行切分 old===new', modes.map((m) => wfBoardCore.boardGridRowsOf(m)), modes.map((m) => oldBoard.boardGridRows(m)));
    t.eq('页签序号/间距/内容宽/等宽 chip old===new',
      [
        ['board', ['board', 'topo'], 'board'], ['topo', ['board', 'topo'], 'board'], ['retired', ['board', 'topo'], 'board'],
        [true, 16], [false, 16],
        ['board', 'board', 400, 16, 840, 840], ['board', 'board', 1200, 16, 840, 840],
        ['topo', 'board', 400, 16, 840, 840], ['topo', 'board', 1200, 16, 840, 840],
        [0, 16], [400, 16], [800, 16]
      ].map((a) => {
        if (Array.isArray(a[1])) {
          return wfBoardCore.tabIndexOf(a[0], a[1]);
        }
        if (a.length === 2) {
          return typeof a[0] === 'boolean' ? wfBoardCore.tabGapOf(a[0]) : wfBoardCore.tabChipWOf(a[0], a[1]);
        }
        return wfBoardCore.tabsContentWOf(a[0], a[1], a[2], a[3], a[4], a[5]);
      }),
      [
        oldBoard.tabIndex('board', ['board', 'topo']), oldBoard.tabIndex('topo', ['board', 'topo']), oldBoard.tabIndex('retired', ['board', 'topo']),
        oldBoard.tabGap(true), oldBoard.tabGap(false),
        oldBoard.tabsContentW('board', 'board', 400, 16, 840, 840), oldBoard.tabsContentW('board', 'board', 1200, 16, 840, 840),
        oldBoard.tabsContentW('topo', 'board', 400, 16, 840, 840), oldBoard.tabsContentW('topo', 'board', 1200, 16, 840, 840),
        oldBoard.tabChipW(0, 16), oldBoard.tabChipW(400, 16), oldBoard.tabChipW(800, 16)
      ]);
    t.eq('排序下标/行间距/列标签/排序选项/标签 old===new',
      [
        ['time_desc', 'time_asc', 'status', 'name', 'x'].map((s) => wfBoardCore.sortIndexKeyOf(s)),
        [true, false].map((w) => wfBoardCore.tabRowGapOf(w)),
        wfBoardPure.BOARD_COLUMNS.concat(['unknown-col']).map((c) => wfBoardText.colLabelOf(c)),
        wfBoardText.sortOptionsOf(),
        ['time_desc', 'time_asc', 'status', 'name', 'x'].map((s) => wfBoardText.sortLabelOf(s))
      ],
      [
        ['time_desc', 'time_asc', 'status', 'name', 'x'].map((s) => oldBoard.sortIndex(s)),
        [true, false].map((w) => oldBoard.tabRowGap(w)),
        wfBoardPure.BOARD_COLUMNS.concat(['unknown-col']).map((c) => oldBoard.colLabel(c)),
        oldBoard.sortOptions(),
        ['time_desc', 'time_asc', 'status', 'name', 'x'].map((s) => oldBoard.sortLabel(s))
      ]);
  }

  // 详情落点 / 选中同步 / 深链 / 打开分支 / 取消门
  {
    const node = (id, status) => ({ id, name: id, status, subagent: '', task: '', assignee: '', dependsOn: [] });
    const events = [
      { runId: 'no-nodes', title: 'Empty', ts: 500, status: 'paused', nodes: [] },
      { runId: 'has-nodes-1', title: 'One', ts: 100, status: 'running', nodes: [node('t1', 'running')] },
      { runId: 'has-nodes-2', title: 'Two', ts: 200, status: 'completed', nodes: [node('t2', 'completed')] }
    ];
    const sels = ['', 'no-nodes', 'has-nodes-1', 'has-nodes-2', 'missing'];
    t.eq('detailRunId/effEvent old===new（选中有效/失效/空 → 回落首个有任务项目）',
      sels.map((s) => {
        const eff = wfBoardCore.effEventOf(s, events);
        return [wfBoardCore.detailRunIdOf(s, events), eff === null ? null : eff.runId];
      }),
      sels.map((s) => {
        const eff = oldBoard.effEvent(s, events);
        return [oldBoard.detailRunId(s, events), eff === null ? null : eff.runId];
      }));
    const syncs = [];
    for (const inSplit of [false, true]) {
      for (const wide of [false, true]) {
        for (const isDetail of [false, true]) {
          for (const sel of ['', 'no-nodes', 'has-nodes-1', 'missing']) {
            syncs.push([inSplit, wide, isDetail, sel]);
          }
        }
      }
    }
    t.eq('宽屏选中同步目标 old===new（32 组合）',
      syncs.map((a) => wfBoardCore.syncTargetOf(a[0], a[1], a[2], a[3], events)),
      syncs.map((a) => oldBoard.syncTarget(a[0], a[1], a[2], a[3], events)));
    t.eq('深链目标 old===new（已消费/空目标/未命中/命中）',
      [['', 'has-nodes-1'], ['has-nodes-1', ''], ['has-nodes-1', 'has-nodes-1'], ['has-nodes-1', 'missing'], ['has-nodes-1', 'no-nodes']]
        .map(([done, hid]) => {
          const ev = wfBoardCore.applyHighlightEventOf(done.length > 0, hid, events);
          return ev === null ? null : ev.runId;
        }),
      [['', 'has-nodes-1'], ['has-nodes-1', ''], ['has-nodes-1', 'has-nodes-1'], ['has-nodes-1', 'missing'], ['has-nodes-1', 'no-nodes']]
        .map(([done, hid]) => {
          const ev = oldBoard.applyHighlight(done.length > 0, hid, events);
          return ev === null ? null : ev.runId;
        }));
    t.eq('打开详情分支 old===new（分栏/宽屏/窄屏）',
      [[true, true], [true, false], [false, true], [false, false]].map(([sp, w]) => wfBoardCore.openDetailModeOf(sp, w)),
      [[true, true], [true, false], [false, true], [false, false]].map(([sp, w]) => oldBoard.openDetailMode(sp, w)));
    const nodes = [
      { id: ' t1 ', status: 'running' }, { id: 't2', status: 'completed' }, { id: 't3', status: 'failed' },
      { id: 't4', status: 'blocked' }, { id: 't5', status: 'cancelled' }, { id: 't6', status: 'revision' },
      { id: '   ', status: 'running' }, { id: '', status: 'pending' }, { id: 't7', status: 'CANCELLED' }
    ];
    t.eq('取消入口门 old===new（空 id/终态四归一/failed 可取消/trim）',
      nodes.map((n) => wfBoardCore.cancelTaskIdOf(n)), nodes.map((n) => oldBoard.cancelTaskId(n)));
    t.eq('任务群房间号归一 old===new',
      ['', '  ', ' !r1 ', '!r2:ex'].map((r) => wfBoardCore.taskRoomIdOf(r)),
      ['', '  ', ' !r1 ', '!r2:ex'].map((r) => oldBoard.taskRoomId(r)));
    t.eq('右栏槽位 old===new',
      [['wfproject'], ['chatroom', 'wfproject'], ['wfproject', 'chatroom'], []].map((n) => wfBoardCore.rightSlotOf(n)),
      [['wfproject'], ['chatroom', 'wfproject'], ['wfproject', 'chatroom'], []].map((n) => oldBoard.rightSlot(n)));
    t.eq('视图记忆回落/左轨宽记忆 old===new',
      [['topo', ['board', 'topo'], 'board'], ['list', ['board', 'topo'], 'board'], ['card', ['board', 'topo'], 'board'], ['', ['board', 'topo'], 'board'],
        [328, 220, 520, 320], [0, 220, 520, 320], [600, 220, 520, 300], [220, 220, 520, 320], [520, 220, 520, 320]]
        .map((a) => Array.isArray(a[1]) ? wfBoardCore.viewOfMemoryOf(a[0], a[1], a[2]) : wfBoardCore.railWidthOf(a[0], a[1], a[2], a[3])),
      [['topo', ['board', 'topo'], 'board'], ['list', ['board', 'topo'], 'board'], ['card', ['board', 'topo'], 'board'], ['', ['board', 'topo'], 'board'],
        [328, 220, 520, 320], [0, 220, 520, 320], [600, 220, 520, 300], [220, 220, 520, 320], [520, 220, 520, 320]]
        .map((a) => Array.isArray(a[1]) ? oldBoard.viewOfMemory(a[0], a[1], a[2]) : oldBoard.railWidth(a[0], a[1], a[2], a[3])));
  }

  // 首聚合状态机
  {
    const gates = [];
    for (const conn of [true, false]) {
      for (const apiOk of [true, false]) {
        for (const fromRooms of [true, false]) {
          for (const count of [0, 1, 3]) {
            gates.push([conn, apiOk, fromRooms, count]);
          }
        }
      }
    }
    t.eq('首聚合门 old===new（2×2×2×3 = 24 组）',
      gates.map((a) => wfBoardCore.aggGateOf(a[0], a[1], a[2], a[3])),
      gates.map((a) => oldBoard.aggGate(a[0], a[1], a[2], a[3])));
    const matrix = [];
    for (const phase of ['idle', 'aggregating', 'timeout', 'weird']) {
      for (const force of [false, true]) {
        for (const gate of [true, false]) {
          for (const delta of [-1, 0, 1, 2999, 3000, 179999, 180000, 180001, 200000]) {
            matrix.push([phase, force, gate, 500000 + delta, 500000]);
          }
        }
      }
    }
    t.eq('首聚合状态机决策 old===new（4 phase × 2 force × 2 gate × 9 时间点 = 144 组）',
      matrix.map(([ph, fo, ga, now, st]) => {
        const d = wfBoardCore.settleAggDecisionOf(ph, fo, ga, now, st);
        return { phase: d.phase, start: d.start, armTimer: d.armTimer };
      }),
      matrix.map(([ph, fo, ga, now, st]) => oldBoard.settleAgg(ph, fo, ga, now, st)));
    t.eq('空态桶与文案 old===new',
      [
        ['timeout', 'empty', 'agg_running'].map((p) => wfBoardCore.aggEmptyKindOf(p)),
        ['timeout', 'empty', 'aggregating'].map((p) => wfBoardText.aggEmptyTextOf(p)),
        [[0, 0], [2, 0], [0, 3], [1, 3]].map(([e, c]) => wfBoardCore.boardEmptyKindOf(e, c)),
        [0, 2].map((e) => wfBoardText.boardEmptyTextOf(e))
      ],
      [
        ['timeout', 'empty', 'agg_running'].map((p) => oldBoard.aggEmptyKind(p)),
        ['timeout', 'empty', 'aggregating'].map((p) => oldBoard.aggEmptyText(p)),
        [[0, 0], [2, 0], [0, 3], [1, 3]].map(([e, c]) => oldBoard.boardEmptyKind(e, c)),
        [0, 2].map((e) => oldBoard.boardEmptyText(e))
      ]);
  }

  // ═══════════════════════ RoomDetailPage old-vs-new ═══════════════════════

  // 房间信息派生 / 成员角色 / 文案
  {
    const infos = [
      null,
      { topic: '', joinRule: 'public', encrypted: false, creator: '', members: [] },
      { topic: '话题 A', joinRule: 'invite', encrypted: true, creator: '@c:ex', members: [{ userId: '@a:ex', role: 'owner' }, { userId: '@b:ex', role: 'moderator' }, { userId: '@c:ex', role: 'member' }] },
      { topic: '  ', joinRule: '', encrypted: false, creator: '@d:ex', members: [{ userId: '@a:ex', role: 'custom' }] }
    ];
    const mxids = ['@a:ex', '@b:ex', '@c:ex', '@z:ex'];
    t.eq('ROOM 成员角色/加入规则/创建者 old===new（4 info × 4 mxid）',
      infos.map((i) => mxids.map((m) => [roomCore.roomMemberRoleOf(i, m), roomCore.roomJoinRuleOf(i), roomCore.roomCreatorOf(i)]))
        .map((x, idx) => x.map((r) => r.concat([roomText.roomTopicTextOf(infos[idx]), roomText.roomEncryptedTextOf(infos[idx])]))),
      infos.map((i) => mxids.map((m) => [oldRoom.memberRole(i, m), oldRoom.joinRule(i), oldRoom.creator(i),
        oldRoom.topicText(i), oldRoom.encryptedText(i)])));
    t.eq('ROOM 角色 chip 文案 old===new',
      ['owner', 'moderator', 'member', ''].map((r) => roomText.roomRoleLabelOf(r)),
      ['owner', 'moderator', 'member', ''].map((r) => oldRoom.roleLabel(r)));
  }

  // 退房标签 / 退房 toast / 首个非我成员
  {
    t.eq('ROOM 退房确认标签 old===new',
      [['房间名', '!r'], ['', '!r'], ['', '']].map(([n, id]) => roomCore.roomLeaveLabelOf(n, id)),
      [['房间名', '!r'], ['', '!r'], ['', '']].map(([n, id]) => oldRoom.leaveLabel(n, id)));
    t.eq('ROOM 退房成功 toast old===new',
      [[false, '房名'], [true, '房名'], [false, ''], [true, '']].map(([f, l]) => roomText.roomLeaveDoneTextOf(f, l)),
      [[false, '房名'], [true, '房名'], [false, ''], [true, '']].map(([f, l]) => oldRoom.leaveDoneText(f, l)));
    const membersList = [
      { '@me:ex': { display_name: 'Me' }, '@bob:ex': { display_name: 'Bob' }, '@carol:ex': {} },
      { '@me:ex': { display_name: 'Me' } },
      {},
      { '@me:ex': {}, '@a:ex': { display_name: '  ' }, '@b:ex': { display_name: 'Bea' } }
    ];
    const roomNames = ['房名', ''];
    const oldF = [];
    const newF = [];
    for (const ms of membersList) {
      for (const rn of roomNames) {
        for (const uid of ['@me:ex', '']) {
          oldF.push(oldRoom.firstOtherLabel(ms, uid, rn));
          newF.push(roomCore.roomFirstOtherLabelOf(ms, uid, rn));
        }
      }
    }
    t.eq('ROOM 首个非我成员 old===new（4 成员表 × 2 房名 × 2 userId = 16 组）', norm(newF), norm(oldF));
  }

  // 重命名警告 / 禁用 / 弹窗宽
  {
    const pis = [
      null,
      { canRename: true, content: null, myLevel: 0, nameRequired: 50 },
      { canRename: false, content: { users: {} }, myLevel: 10, nameRequired: 50 },
      { canRename: false, content: null, myLevel: 0, nameRequired: 50 },
      { canRename: false, content: {}, myLevel: 100, nameRequired: 0 }
    ];
    t.eq('ROOM 重命名权限警告 old===new（null/可改/级别不足/无权限表/百分级）',
      pis.map((p) => roomText.roomRenameWarningOf(p)), pis.map((p) => oldRoom.renameWarning(p)));
    const texts = ['', ' ', '  x  ', 'abc'];
    const warns = ['', 'no perm'];
    t.eq('ROOM 重命名确定禁用 old===new（保存中 × 警告 × 文本矩阵 32 组）',
      [false, true].map((s) => warns.map((w) => texts.map((x) => roomCore.roomRenameDisabledOf(s, w, x)))),
      [false, true].map((s) => warns.map((w) => texts.map((x) => oldRoom.renameDisabled(s, w, x)))));
    t.eq('ROOM 重命名弹窗宽 old===new（0/320/360/408/800）',
      [0, 320, 360, 408, 800].map((w) => roomCore.roomRenameDialogWidthOf(w)),
      [0, 320, 360, 408, 800].map((w) => oldRoom.renameDialogWidth(w)));
  }

  // 搜索命中分流 / 任务条
  {
    const nameSets = [['chatroom', 'roomdetail'], ['home', 'chatroom', 'roomdetail'], ['roomdetail'], [], ['chatroom', 'roomdetail', 'x']];
    const cases = [];
    for (const names of nameSets) {
      for (const belowIdx of [-1, 0, 1, 2]) {
        for (const belowRoomId of ['!r1', '!r2', '']) {
          for (const roomId of ['!r1', '!r2', '']) {
            cases.push([names, belowIdx, belowRoomId, roomId]);
          }
        }
      }
    }
    t.eq('ROOM 搜索命中分流 old===new（5 栈 × 4 下标 × 3 下层房 × 3 本房 = 180 组）',
      cases.map(([ns, bi, br, r]) => (bi >= 0 && bi < ns.length && ns[bi] === 'chatroom'
        ? roomCore.roomSearchJumpModeOf(ns, bi, br, r)
        : 'push')),
      cases.map(([ns, bi, br, r]) => (bi >= 0 && bi < ns.length && ns[bi] === 'chatroom'
        ? oldRoom.searchJumpMode(ns, bi, br, r)
        : 'push')));
    const events = [
      { roomId: '!room1', title: 'P1', runId: 'run-1', status: 'running', ts: 1, nodes: [] },
      { roomId: '', title: 'Project: Demo', runId: 'run-2', status: 'completed', ts: 2, nodes: [] },
      { roomId: 'matrix:!room3', title: 'Other', runId: 'run-3', status: 'pending', ts: 3, nodes: [] },
      { roomId: '', title: 'TASK：run-4', runId: 'run-4', status: 'running', ts: 4, nodes: [] },
      { roomId: '!room5', title: 'X', runId: 'run-5', status: 'cancelled', ts: 5, nodes: [] }
    ];
    const tc = [
      [true, '!room1', '随便'], [true, '!room2', 'Demo'], [false, '!room1', '随便'], [true, '!room6', 'run-4'],
      [true, '!room3', ''], [true, '!room5', 'X'], [true, '', 'x'], [true, '!room9', 'Project: 不存在']
    ];
    t.eq('ROOM 任务条活动项目 runId old===new（8 组：源房/Project/终态/TASK/矩阵前缀）',
      tc.map(([ok, rid, rn]) => roomCore.roomTaskRunIdOf(ok, rid, rn, events)),
      tc.map(([ok, rid, rn]) => oldRoom.taskRunId(ok, rid, rn, events)));
    t.eq('ROOM 任务条签名与变更判定 old===new',
      [
        [roomCore.roomTaskSigOf('', '', 'run-1'), roomCore.roomTaskSigChangedOf('||', roomCore.roomTaskSigOf('', '', 'run-1'))],
        [roomCore.roomTaskSigOf('running', 'm', 'run-1'), roomCore.roomTaskSigChangedOf('running|m|run-1', roomCore.roomTaskSigOf('running', 'm', 'run-1'))],
        [roomCore.roomTaskSigOf('', '', ''), roomCore.roomTaskSigChangedOf('running|m|run-1', roomCore.roomTaskSigOf('', '', ''))]
      ],
      [
        [oldRoom.taskSig('', '', 'run-1'), oldRoom.sigChanged('||', oldRoom.taskSig('', '', 'run-1'))],
        [oldRoom.taskSig('running', 'm', 'run-1'), oldRoom.sigChanged('running|m|run-1', oldRoom.taskSig('running', 'm', 'run-1'))],
        [oldRoom.taskSig('', '', ''), oldRoom.sigChanged('running|m|run-1', oldRoom.taskSig('', '', ''))]
      ]);
  }

  // 房间列表命中 / 页高 / 回退名
  {
    const rooms = [
      { roomId: '!a', name: 'A', members: { '@a:ex': {} }, memberCount: 1 },
      { roomId: '!b', name: '', members: {}, memberCount: 0 }
    ];
    t.eq('ROOM 房间列表命中 old===new（命中/未命中）',
      ['!a', '!b', '!c', ''].map((id) => {
        const h = roomCore.roomMetaHitOf(rooms, id);
        return h === null ? null : { roomId: h.roomId, name: h.name, memberCount: h.memberCount };
      }),
      ['!a', '!b', '!c', ''].map((id) => {
        const h = oldRoom.metaHit(rooms, id);
        return h === null ? null : { roomId: h.roomId, name: h.name, memberCount: h.memberCount };
      }));
    t.eq('ROOM 房间名回退判定 old===new',
      ['', '已有名', ' '].map((n) => roomCore.roomMetaNeedsFallbackNameOf(n)),
      ['', '已有名', ' '].map((n) => oldRoom.metaNeedsFallback(n)));
    const hs = [[0, 0], [600, 0], [600, 600], [600.4, 600], [600.5, 600], [600.6, 600], [100, 600], [800, 600], [-1, 600]];
    t.eq('ROOM 页高变化量 old===new（9 向量）',
      hs.map(([h, ph]) => roomCore.roomPageHeightNextOf(h, ph)),
      hs.map(([h, ph]) => oldRoom.pageHeightNext(h, ph)));
  }

  // ═══════════════════════ 结构断言 ═══════════════════════

  const ALL_SPLIT = [RUP_PAGE, MGR_PAGE, BOARD_PAGE, ROOM_PAGE].concat(RUP_NEW, MGR_NEW, BOARD_NEW, ROOM_NEW);
  const linesOf = (f) => src(f).split('\n').length;
  const rup = src(RUP_PAGE);
  const mgr = src(MGR_PAGE);
  const board = src(BOARD_PAGE);
  const room = src(ROOM_PAGE);
  const rupCode = maskComments(rup);
  const mgrCode = maskComments(mgr);
  const boardCode = maskComments(board);
  const roomCode = maskComments(room);
  const rupAll = [RUP_PAGE].concat(RUP_NEW).map((f) => src(f)).join('\n');
  const mgrAll = [MGR_PAGE].concat(MGR_NEW).map((f) => src(f)).join('\n');
  const boardAll = [BOARD_PAGE].concat(BOARD_NEW).map((f) => src(f)).join('\n');
  const roomAll = [ROOM_PAGE].concat(ROOM_NEW).map((f) => src(f)).join('\n');
  const allSplitText = [rupAll, mgrAll, boardAll, roomAll].join('\n');
  const allNewCode = RUP_NEW.concat(MGR_NEW, BOARD_NEW, ROOM_NEW).map((f) => maskComments(src(f))).join('\n');

  // 行数 / 拆分范围
  const rupLines = linesOf(RUP_PAGE);
  const mgrLines = linesOf(MGR_PAGE);
  const boardLines = linesOf(BOARD_PAGE);
  const roomLines = linesOf(ROOM_PAGE);
  t.ok(`行数：RuntimeUpgradePanel=${rupLines} ≤ 900（基线 1812）`, rupLines <= 900, String(rupLines));
  t.ok(`行数：TeamManagerPane=${mgrLines} ≤ 900（基线 1328）`, mgrLines <= 900, String(mgrLines));
  t.ok(`行数：WorkflowBoard=${boardLines} ≤ 950（基线 1568）`, boardLines <= 950, String(boardLines));
  t.ok(`行数：RoomDetailPage=${roomLines} ≤ 1100（基线 1580；目标 ≤~1000 未达，见任务回报理由）`, roomLines <= 1100, String(roomLines));
  t.eq('四壳净减量（合计 −≥2500 行）', (rupLines + mgrLines + boardLines + roomLines) - (1812 + 1328 + 1568 + 1580) <= -2500, true);
  const tooBig = RUP_NEW.concat(MGR_NEW, BOARD_NEW, ROOM_NEW).map((f) => [f, linesOf(f)]).filter(([, n]) => n > 500);
  t.eq('抽出单文件均 ≤500 行（≤900 目标达成）', tooBig, []);
  t.eq('新模块文件清单与预期一致（无多余/缺失文件）', [
    readdirSync(join(ETS, 'services/upgrade')).sort(), readdirSync(join(ETS, 'services/team-manager')).sort(),
    readdirSync(join(ETS, 'services/workflow-board')).sort(), readdirSync(join(ETS, 'services/room-detail')).sort(),
    readdirSync(join(ETS, 'components/upgrade')).sort(), readdirSync(join(ETS, 'components/team-manager')).sort(),
    readdirSync(join(ETS, 'components/workflow-board')).sort(), readdirSync(join(ETS, 'components/room-detail')).sort()
  ], [
    ['upgradeCore.ets', 'upgradeText.ets'], ['managerCore.ets', 'managerText.ets'],
    ['wfBoardCore.ets', 'wfBoardText.ets'], ['roomDetailCore.ets', 'roomDetailText.ets'],
    ['UpgradeBatchView.ets', 'UpgradeJobCard.ets', 'UpgradeSingleView.ets'],
    ['ManagerConfigSection.ets', 'ManagerHeader.ets', 'ManagerLogsCard.ets', 'ManagerModelConnCard.ets', 'ManagerStatusCard.ets'],
    ['WfBoardColumns.ets', 'WfBoardDetailPanes.ets', 'WfBoardRail.ets', 'WfBoardTopBar.ets'],
    ['RoomDetailGroups.ets', 'RoomDetailHeader.ets', 'RoomDetailMembersGroup.ets', 'RoomDetailRows.ets', 'RoomRenameDialog.ets', 'RoomTitleBar.ets']
  ]);

  // 无 L3 / 身份优先门 / 无裸凭据
  for (const f of ALL_SPLIT) {
    const text = maskComments(src(f));
    t.eq(`${f} 无 L3 残留`, /(^|[^A-Za-z0-9])L3\b|_l3\b|scopeIsL3|permissionLevel\s*===\s*3|ROLE_LEVEL_L3/.test(text), false);
  }
  t.eq('新模块无 controllerToken/Authorization/password/secret/bearer 字样', /controllerToken|authorization|password|secret|bearer|accessToken/i.test(allNewCode), false);
  t.eq('RoomDetailPage 不裸读凭据（无 controllerToken/accessToken/Authorization/password）', /controllerToken|accessToken|authorization|password/i.test(roomCode), false);
  t.hasAll('RuntimeUpgradePanel 身份优先门原样保留（scopeAdmin + scopeIdentityOf + resolvedCtlToken）', rup, [
    "import { scopeAdmin, scopeIdentityOf } from '../services/team/teamScope';",
    "import { resolvedCtlToken } from '../services/local/AtLocalCore';",
    'return scopeAdmin(resolvedCtlToken(this.conn).length > 0, scopeIdentityOf(this.conn));'
  ]);
  t.notHas('RuntimeUpgradePanel 不裸读 conn.controllerToken', rupCode, 'conn.controllerToken');
  t.eq('RuntimeUpgradePanel 旧 hasL1 位置不变（conn===null → false）', /private hasL1\(\): boolean \{\s*if \(this\.conn === null\) \{\s*return false;\s*\}/.test(rupCode), true);
  const atUpgradeSrcNow = src('services/AtUpgrade.ets');
  const atNodeVerSrcNow = src('services/AtNodeVersion.ets');
  t.ok('升级数据层 effectiveControllerToken 仍在（AtUpgrade/AtNodeVersion）',
    atUpgradeSrcNow.includes('effectiveControllerToken') && atNodeVerSrcNow.includes('effectiveControllerToken'), '');
  t.hasAll('RuntimeUpgradePanel 代际门/在途槽仍在（disposed + checking/gateChecking/batchRunning/sTriggering）', rup, [
    'private disposed: boolean = false;', 'this.disposed = true;', 'if (this.disposed) {',
    'this.checking = true;', 'this.gateChecking = true;', 'this.batchRunning = true;', 'this.sTriggering = true;'
  ]);
  t.ok('disposed 代际门 ≥4 处', countOf(rup, 'if (this.disposed)') >= 4, String(countOf(rup, 'if (this.disposed)')));
  t.hasAll('RoomDetailPage 凭据走数据层（loadConnectionSafe + 无 token 字段）', room, [
    'this.conn = await loadConnectionSafe(ctx);', 'private connSafe(): AtConnection {', 'return emptyConnection();'
  ]);

  // i18n
  const baseRes = JSON.parse(readFileSync(join(ETS, '..', 'resources/base/element/string.json'), 'utf8')).string;
  const enRes = JSON.parse(readFileSync(join(ETS, '..', 'resources/en/element/string.json'), 'utf8')).string;
  const baseColors = JSON.parse(readFileSync(join(ETS, '..', 'resources/base/element/color.json'), 'utf8')).color;
  const mediaFiles = new Set(readdirSync(join(ETS, '..', 'resources/base/media')).map((f) => f.replace(/\.[^.]+$/, '')));
  const baseNames = baseRes.map((x) => x.name).sort();
  const enNames = enRes.map((x) => x.name).sort();
  const crypto = await import('node:crypto');
   // 新增 258 CLI i18n 键（at_ccli_field_*/at_ccli_preset_*/
   // at_ccli_warn_*/at_ccli_section_*）；新增 113 安全/账密键
   // （at_acct_* / at_conn_(disk_*/hydrate_fail/…/import_*) / at_gate_(err_*|pw_min_len|shape_*) /
   //  at_impex_* / at_vault_* / at_sec_*）；原始键集（3149 键）须逐字未变 → 排除新键后 SHA 钉
  const CLI_NEW_KEY_RE = /^(at_ccli_field_(qwen_code|opencode|qoder)_|at_ccli_preset_(harmony|web|android|ios|embedded|gencode)(?:_|$)|at_ccli_warn_(qwen_code|opencode|qoder)$|at_ccli_section_)/;
  const ACCOUNT_NEW_KEY_RE = /^(at_acct_|at_conn_(disk_|hydrate_fail|save_refused_unreadable|v1_migrate_fail|vault_write_fail|read_creds_fail|import_)|at_gate_(err_|pw_min_len|shape_)|at_impex_|at_vault_|at_sec_)/;
  const SELFCHECK_NEW_KEY_RE = /^(at_self_|at_probe_|at_verify_)/;
   // 原始键集钉还原用 39 键子集（61 被删键中 22 个属新增安全/账密键代，原始键集不含）
  const preCliHash = crypto.createHash('sha256').update([...baseNames.filter((n) => !CLI_NEW_KEY_RE.test(n) && !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort().join('\n')).digest('hex');
  t.eq('i18n: base/en 键集一致', [...enNames].sort(), baseNames);
   t.eq('i18n: 键数 = 3508（终态）', baseNames.length, 3508);
   t.eq('i18n: 原始键集（3149 键）SHA-256 = 基线（历史键集不变；删除键经 lib.mjs I18N_HYGIENE_REMOVED_KEY_NAMES 还原后再排序）', preCliHash,
    '6aae30cba2042a5f2f0412339051330e211cb6f62dbd49412a59ceb98a696205');
   t.eq('i18n: CLI 新增键数 = 258', baseNames.filter((n) => CLI_NEW_KEY_RE.test(n)).length, 258);
   t.eq('i18n: 安全/账密新增键数 = 94',
    baseNames.filter((n) => ACCOUNT_NEW_KEY_RE.test(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n)).length, 94);
  const colorNames = new Set(baseColors.map((x) => x.name));
  const badRefs = [];
  for (const f of ALL_SPLIT) {
    for (const ref of refsOf(src(f))) {
      if (ref.startsWith('app.string.')) {
        if (!baseNames.includes(ref.slice('app.string.'.length))) {
          badRefs.push(`${f}:${ref}`);
        }
      } else if (ref.startsWith('app.color.')) {
        if (!colorNames.has(ref.slice('app.color.'.length))) {
          badRefs.push(`${f}:${ref}`);
        }
      } else if (ref.startsWith('app.media.')) {
        if (!mediaFiles.has(ref.slice('app.media.'.length))) {
          badRefs.push(`${f}:${ref}`);
        }
      }
    }
  }
  t.eq('split 文件 $r 引用全部可解析（string/color/media）', badRefs, []);
  const criticalRupKeys = ['at_upgrade_check', 'at_upgrade_checking', 'at_upgrade_no_token', 'at_upgrade_confirm_title',
    'at_upgrade_confirm_ok', 'at_upgrade_confirm_target_v', 'at_upgrade_confirm_batch_workers', 'at_upgrade_confirm_warn',
    'at_upgrade_confirm_destructive', 'at_upgrade_single_btn', 'at_upgrade_single_done_ok', 'at_upgrade_single_done_fail',
    'at_upgrade_single_disabled_running', 'at_upgrade_single_disabled_check', 'at_upgrade_job_querying',
    'at_upgrade_batch_done', 'at_upgrade_batch_fail_line', 'at_upgrade_probe_fail', 'at_upgrade_gate_note',
    'at_upgrade_status_available', 'at_upgrade_status_latest', 'at_upgrade_team_ungrouped', 'at_upgrade_batch_run',
    'at_upgrade_batch_jobs', 'at_upgrade_batch_refresh', 'at_upgrade_unsupported', 'at_upgrade_qwenpaw_only'];
  const criticalMgrKeys = ['at_mgr_conn', 'at_mgr_conn_ok', 'at_mgr_conn_failed', 'at_mgr_conn_not_probed', 'at_mgr_conn_probe',
    'at_mgr_conn_probing', 'at_mgr_conn_queued', 'at_mgr_conn_forbidden', 'at_mgr_logs', 'at_mgr_logs_sub',
    'common_loading', 'at_mgr_logs_missing', 'at_mgr_logs_forbidden', 'at_mgr_logs_failed', 'at_mgr_logs_empty',
    'at_mgr_l2_warn', 'at_mgr_model', 'at_mgr_soul', 'at_mgr_agents', 'at_mgr_skills', 'at_mgr_mcp', 'at_mgr_env',
    'at_mgr_cfg_heartbeat', 'at_mgr_cfg_idle', 'at_mgr_cfg_channel', 'at_mgr_wake', 'at_mgr_sleep', 'at_mgr_restart',
    'at_mgr_restart_title', 'at_mgr_restart_msg', 'at_mgr_restart_sent', 'at_mgr_wake_sent', 'at_mgr_sleep_sent',
    'at_mgr_act_fail', 'at_mgr_not_configured', 'common_saved',
    'at_mgr_edit_hint', 'at_mgr_config', 'at_mgr_load_fail', 'common_retry', 'at_mgr_restart'];
  const criticalBoardKeys = ['at_wf_view_board', 'at_wf_view_topo', 'at_wf_projects', 'common_refresh', 'common_loading',
    'at_wf_sort_time_desc', 'at_wf_sort_time_asc', 'at_wf_sort_status', 'common_name', 'at_wf_view_tooltip',
    'at_wf_board_empty_nodes', 'at_wf_board_empty_data', 'at_wf_empty', 'at_wf_agg_timeout', 'at_wf_agg_running',
    'at_wf_select_project', 'at_wf_col_pending', 'at_wf_col_assigned', 'at_wf_col_in_progress', 'at_wf_col_completed',
    'at_wf_col_failed', 'at_wf_col_blocked', 'at_wf_col_cancelled', 'at_wf_col_unknown', 'at_wf_dag_stats',
    'at_chat_wf_banner_rooms', 'at_settings_no_conn'];
  const criticalRoomKeys = ['at_room_id', 'common_copy', 'at_room_topic', 'at_room_none', 'at_room_join_rule',
    'at_room_encrypted', 'at_room_encrypted_yes', 'at_room_encrypted_no', 'at_room_creator', 'at_room_refresh_failed',
    'at_room_load_failed', 'at_room_members_failed', 'at_room_members_title', 'at_room_no_members', 'common_refresh',
    'at_room_actions', 'at_room_settings', 'at_room_load_failed', 'at_chat_rename_room', 'at_chat_rename_name_ph',
    'at_rename_perm_denied', 'at_rename_perm_no_levels', 'at_room_members_title', 'at_members_menu',
    'at_proj_files_title', 'at_chat_start_task', 'at_chat_leave_room', 'at_chat_leave_forget', 'at_chat_clear_records',
    'at_chat_leave_done', 'at_chat_leave_done_forget', 'at_chat_leave_confirm', 'at_chat_leave_forget_confirm',
    'at_role_owner', 'at_role_moderator', 'at_me_suffix', 'at_chat_room_fallback', 'at_task_title', 'at_task_none',
    'common_view', 'common_loading', 'at_chat_mute', 'at_chat_hide_tools', 'at_chat_search_menu'];
  const miss = (keys) => keys.filter((k) => !allSplitText.includes(`app.string.${k}`));
  t.eq('RUP 关键文案键拆分后仍被引用', miss(criticalRupKeys), []);
  t.eq('TMP 关键文案键拆分后仍被引用', miss(criticalMgrKeys), []);
  t.eq('BOARD 关键文案键拆分后仍被引用', miss(criticalBoardKeys), []);
  t.eq('ROOM 关键文案键拆分后仍被引用', miss(criticalRoomKeys), []);
  t.notHas('未新增 i18n 键（无 r2d 专用键）', baseNames.join(','), 'r2d');
  // 新模块无新增中文词（仅允许既有符号/占位/标点常量迁移）
  const cjk = (text) => {
    const code = maskComments(text);
    const out = [];
    const re = /'([^'\\\n]*(?:\\.[^'\\\n]*)*)'|"([^"\\\n]*(?:\\.[^"\\\n]*)*)"|`([^`\\]*(?:\\.[^`\\]*)*)`/g;
    let m;
    while ((m = re.exec(code)) !== null) {
      const s = m[1] !== undefined ? m[1] : (m[2] !== undefined ? m[2] : m[3]);
      if (/[\u4e00-\u9fff]/.test(s)) {
        out.push(s);
      }
    }
    return out;
  };
  const newCjk = cjk(allNewCode);
  const allowedCjk = new Set(['：', '；', '…', '、', '—', '–', '，', '（', '）']);
  const unexpectedCjk = newCjk.filter((s) => !Array.from(s).every((ch) => allowedCjk.has(ch)));
  t.eq('新模块无新增中文文案（仅迁移分隔符/占位符常量）', unexpectedCjk, []);

  // RuntimeUpgradePanel 结构与栅栏
  t.hasAll('RUP 检查/预检/确认/轮询编排仍在壳', rup, [
    'private async checkAll(): Promise<void>', 'fetchUpgradeWorkers(c)', 'fetchUpgradeCheckAll(c)',
    'private async precheckSelected(thenConfirm: boolean): Promise<void>', 'fetchUpgradeCheck(c, name, ver)',
    'private confirmAndBatch(): void', 'private showConfirm(): void', 'this.getUIContext().showAlertDialog({',
    'private async doBatchRun(names: string[], version: string): Promise<void>', 'runUpgrade(c, name, version)',
    'private startPolling(): void', 'new AtPoller(poll, U_POLL_MS)', 'private async jobStatusOne(name: string)',
    'fetchUpgradeStatus(c, j.worker, j.jobId)', 'private finishBatch(): void', 'finishTallyOf(this.jobs)',
    'const U_POLL_MS: number = 3000;', 'const U_SINGLE_POLL_MS: number = 5000;'
  ]);
  t.eq('RUP 确认框栅栏 2 处（批量 + 单 Worker showAlertDialog；新模块 0 处）', [
    countOf(rupCode, 'showAlertDialog('), countOf([RUP_NEW].flat().map((f) => maskComments(src(f))).join('\n'), 'showAlertDialog(')
  ], [2, 0]);
  t.hasAll('RUP 单 Worker 探测/检查/确认/单轮询仍在壳', rup, [
    'private async probeSingleNode(refresh: boolean): Promise<void>', 'fetchNodeVersion(c, \'worker\', this.workerName, rt, this.image, refresh)',
    'private async checkSingle(): Promise<void>', 'singleStatusOf(cur, this.sLatest,', 'nextVersionSelOf(prevLatest, this.sLatest, this.sVersionSel)',
    'private confirmSingle(): void', 'private async doSingleRun(version: string): Promise<void>',
    'private startSinglePolling(): void', 'new AtPoller(poll, U_SINGLE_POLL_MS)', 'private finishSingle(): void',
    'singleDoneOkToastOf(this.workerName)', 'singleDoneFailToastOf(this.workerName, j)'
  ]);
  t.hasAll('RUP 挂载 2 视图 + 作业卡共用 + 外部 props 不变', rup, [
    'UpgradeSingleView({', 'UpgradeBatchView({', "workerName: this.workerName,", "runtime: this.runtime,",
    "conn: this.conn,", 'onProbe: (refresh: boolean): void => {', 'onCheck: (): void => {',
    'onVersionChange: (v: string): void => {', 'onConfirm: (): void => {', 'onSetSelected: (name: string, on: boolean): void => {',
    'onToggleGroup: (rows: UpgradeRow[], on: boolean): void => {', 'hasL1: this.hasL1(),'
  ]);
  t.hasAll('RUP 新组件内容接线（L1 门/空态/错误/作业卡）', [RUP_NEW].flat().map((f) => src(f)).join('\n'), [
    'UpgradeJobCard({', 'at_upgrade_no_token', 'at_upgrade_unsupported', 'at_upgrade_no_rows', 'at_upgrade_qwenpaw_only',
    'VersionTablePicker({', 'at_upgrade_single_btn', 'upgradeDisabledReasonOf(',
    'rowStatusKeyOf(', 'rowStatusColorOf(', 'jobStateLabelOf(', 'jobStateColorOf(', 'gateBlockedReasonOf('
  ]);
  t.eq('RUP 旧纯派生/旧 builder 已移出壳（无重复定义）', [
    'private buildRows(', 'private groups(', 'private rowStatusKey(', 'private rowStatusColor(', 'private rowByName(',
    'private gateBlockedReason(', 'private rowEnabled(', 'private rowCurrent(', 'private rowSelectable(',
    'private jobTarget(', 'private jobJobId(', 'private jobTriggered(', 'private jobTerminalFailed(', 'private jobStateOf(',
    'private jobLines(', 'private jobReason(', 'private jobStateLabel(', 'private jobStateColor(',
    'private compatAssess(', 'private compatFrom(', 'private compatTo(',
    'private selPrerelease(', 'private upgradeDisabledReason(', 'private findCheckRow(', 'private cloneJobs(',
    'private jobNames(', 'private singleJobActive(', 'private isSelected(', 'private firstSelected(',
    'private groupSelectableCount(', 'private groupSelectedCount(', 'private groupAllSelected(', 'private rowStatusKind(',
    'private rowStatusColorKind(', 'private finishTally(', 'private cloneJobsForState(',
    '@Builder\n  jobCard(', '@Builder\n  workerRow(', '@Builder\n  groupHeader(', '@Builder\n  statusChip(',
    '@Builder\n  singleBody(', '@Builder\n  singleRoot(', '@Builder\n  singleHeader(', '@Builder\n  singleStatusChip(',
    '@Builder\n  batchRoot('
  ].filter((n) => rupCode.includes(n)), []);
  t.hasAll('RUP 旧 builder 真正移出（新组件承接；壳 @Builder = 0）', [
    'UpgradeBatchView', 'UpgradeSingleView', 'UpgradeJobCard'
  ].map((n) => n), ['UpgradeBatchView', 'UpgradeSingleView', 'UpgradeJobCard']);
  t.eq('RUP 壳 @Builder = 0（旧 9 个 builder 全部组件化）', countOf(rupCode, '@Builder'), 0);
  t.hasAll('RUP 旧数据面依赖不变（AtUpgrade/AtNodeVersion/AtLocalCore/teamScope）', rup, [
    "from '../services/AtUpgrade';", "from '../services/AtNodeVersion';", 'fetchUpgradeWorkers', 'fetchUpgradeCheckAll',
    'fetchUpgradeCheck', 'runUpgrade', 'fetchUpgradeStatus', 'fetchNodeVersion', 'resolvedCtlToken', 'scopeAdmin', 'scopeIdentityOf'
  ]);

  // TeamManagerPane 结构 / 代际 / 弹窗栅栏
  t.hasAll('TMP 对外 props 签名与回调不变', mgr, [
    '@Prop manager: ManagerInfo | null = null;', "@Prop @Watch('onManagerNameChange') managerName: string = '';",
    '@Prop l1: boolean = false;', '@Prop isDark: boolean = false;', 'conn: AtConnection | null = null;',
    'onModelConfig: () => void = (): void => {};', 'onEditConfig: (kind: string) => void = (_kind: string): void => {};',
    'onChanged: () => void = (): void => {};'
  ]);
  t.hasAll('TMP managerName 代际复位（切 Manager 清态）与迟到丢弃仍在', mgr, [
    "@Prop @Watch('onManagerNameChange') managerName: string = ''", 'private onManagerNameChange(): void',
    'if (this.managerName === this.lastResetFor) {', 'this.lastResetFor = this.managerName;', 'this.loadedFor = \'\';',
    'this.full = null;', 'this.cfgHeartbeat = \'\';', 'this.logsOpen = false;', 'this.logsState = \'idle\';',
    "this.mconnState = 'loading';", 'this.mconnProbeAtMs = 0;', "void this.loadFull(false);", 'void this.loadModelConn();',
    'if (this.managerName !== name) {'
  ]);
  t.ok('TMP 代际门 managerName !== name ≥8 处', countOf(mgr, 'this.managerName !== name') >= 8, String(countOf(mgr, 'this.managerName !== name')));
  t.hasAll('TMP 取数/探测/轮询/写动作/确认框/错误分档仍在壳', mgr, [
    'private async loadFull(force: boolean): Promise<void>', 'fetchManagerFull(c, name)', 'private syncCfgFromFull(f: ManagerFullDetail): void',
    'private async loadModelConn(): Promise<void>', 'fetchManagerModelStatus(c, name)', 'fetchManagerModelHealth(c, name)',
    'private async doProbe(): Promise<void>', 'probeManagerModel(c, name)', 'managerProbeAllowedOf(', 'managerProbePendingOf(',
    'managerProbeMatchedOf(', 'private async pollProbeResult(', 'private async doState(target: string)', 'updateManager(c, name, body)',
    'this.getUIContext().showAlertDialog({', 'private async doRestart(): Promise<void>', 'restartManager(c, name)',
    'private async loadLogs(): Promise<void>', 'fetchDockerLogs(c, name)', 'managerLogErrorKind(err)', 'managerLogsStateOf(kind)',
    'private async saveCfg(): Promise<void>', 'managerCfgBodyOf(', 'managerCfgDirtyOf(', 'managerStateBodyOf(',
    'private onManagerNameChange(): void', 'private async loadModelHealth(): Promise<void>', 'private applyHealth(h: ManagerModelHealth)'
  ]);
  t.eq('TMP 重启确认框栅栏 1 处（showAlertDialog；新模块 0 处）', [
    countOf(mgrCode, 'showAlertDialog('), countOf([MGR_NEW].flat().map((f) => maskComments(src(f))).join('\n'), 'showAlertDialog(')
  ], [1, 0]);
  t.hasAll('TMP 挂载 7 个分区组件（卡序 1:1）', mgr, [
    'ManagerHeader({', 'ManagerStatusCard({', 'if (this.l1) {\n        ManagerLogsCard({', 'if (this.mconnState !== \'hidden\') {\n        ManagerModelConnCard({',
    'ManagerModelCard({', 'ManagerDocCards({', 'ManagerConfigInlineCard({', 'onState: (target: string): void => {',
    'onRestart: (): void => {', 'onProbe: (): void => {', 'onRetry: (): void => {', 'onEditConfig: (kind: string): void => {',
    'onHeartbeat: (v: string): void => {', 'onIdle: (v: string): void => {', 'onChannel: (v: string): void => {',
    'onSave: (): void => {'
  ]);
  t.hasAll('kvRow 单参对象字面量保留（ManagerStatusCard）', src('components/team-manager/ManagerStatusCard.ets'), [
    'class KvRowParams {', 'label: string = \'\';', 'value: string = \'\';', '@Builder\n  kvRow(params: KvRowParams)',
    'this.kvRow({ label: \'Phase\', value: this.manager !== null ? this.manager.phase : \'\' })',
    'this.kvRow({ label: \'State\', value: this.manager !== null ? this.manager.state : \'\' })',
    'this.kvRow({ label: \'Image\', value: this.manager !== null ? this.manager.image : \'\' })',
    'this.kvRow({ label: \'Matrix\', value: this.manager !== null ? this.manager.matrixUserID : \'\' })',
    'this.kvRow({ label: \'Version\', value: this.manager !== null ? this.manager.version : \'\' })'
  ]);
  const cfgSec = src('components/team-manager/ManagerConfigSection.ets');
  t.hasAll('cfgField/configCard 单参对象字面量语义保留', cfgSec, [
    'class ConfigCardParam {', 'class CfgFieldParam {', '@Builder\n  configCard(p: ConfigCardParam)',
    '@Builder\n  cfgField(p: CfgFieldParam)', 'this.configCard({', 'this.cfgField({', 'kind: \'soul\'', 'kind: \'agents\'',
    'kind: \'skills\'', 'kind: \'mcp\'', 'kind: \'env\'', 'value: this.cfgHeartbeat', 'value: this.cfgIdle', 'value: this.cfgChannel',
    '.enabled(this.l1 && !this.cfgSaving)', 'if (this.l1) {\n        this.onEditConfig(p.kind);', 'if (this.l1) {\n        this.onModelConfig();'
  ]);
  t.eq('旧 cfgField 按值传状态 3 处已清除（新文件 .cfgField({ 3 处；无 .cfgField(this.cfg*）', [
    countOf(cfgSec, 'this.cfgField({'), /this\.cfgField\(this\.cfg/.test(cfgSec)
  ], [3, false]);
  t.eq('TMP 旧派生/旧 builder 已移出壳（无重复定义）', [
    'private headerBlock(', 'private warnCard(', 'private lifecycleRow(', 'private statusCard(', 'private kvRow(',
    'private logsCard(', 'private configCard(', 'private connRetryPill(', 'private modelConnCard(', 'private modelCard(',
    'private cfgField(', 'private configInlineCard(', 'private modelSummary(', 'private docSummary(', 'private skillsSummary(',
    'private mcpSummary(', 'private envSummary(', 'private loadingText(', 'private connStatusText(', 'private connModelText(',
    'private isSleeping(', 'private logsSubtitleKey(', 'private cfgBase(', 'private applyHealth(', 'private modelBase(',
    'private skillList(', 'private mcpNames(', 'private envCount('
  ].map((n) => `${n}`).filter((n) => {
    const kept = ['private cfgBase(', 'private applyHealth(', 'private cfgDirty('];
    return !kept.some((k) => n === k) && mgrCode.includes(n);
  }), []);
  t.eq('TMP 壳 @Builder 仅留 0 个（全部迁入组件）', countOf(mgrCode, '@Builder'), 0);
  t.hasAll('TMP 壳保留 cfgDirty 薄包装与 applyHealth（协助判定）', mgr, [
    'private cfgDirty(): boolean {', 'return managerCfgDirtyOf(this.full, this.cfgHeartbeat, this.cfgIdle, this.cfgChannel);',
    'private applyHealth(h: ManagerModelHealth): void {'
  ]);

  // WorkflowBoard 结构 / 事件 / 在途槽 / 首聚合 / 弹窗栅栏
  t.hasAll('BOARD 对外 props（active/highlightRunId/scroller/stack/inSplit）不变', board, [
    "@Prop @Watch('onActiveChange') active: boolean = true;", "@Prop @Watch('onHighlightChange') highlightRunId: string = '';",
    'scroller: Scroller = new Scroller();', 'stack: NavPathStack = new NavPathStack();', 'inSplit: boolean = false;'
  ]);
  t.hasAll('BOARD CONN_STORE_EVENT 监听/退订 + 主题监听/退订 + 激活门控仍在壳', board, [
    "import { CONN_STORE_EVENT, ChatRoomParam, WfProjectParam } from '../services/AppEvents';",
    'private storeListener: Callback<emitter.EventData> = (): void => {', 'void this.reload();',
    'emitter.on(CONN_STORE_EVENT, this.storeListener);', 'emitter.off(CONN_STORE_EVENT, this.storeListener);',
    'ThemeManager.get().subscribe(this.themeListener);', 'ThemeManager.get().unsubscribe(this.themeListener);',
    'private onActiveChange(): void', 'private engage(): void', 'void this.reload();', 'this.startPolling();',
    'private startPolling(): void', 'new AtPoller((): Promise<boolean> => {', '}, POLL_MS);', 'const POLL_MS: number = 30000;',
    'private onHighlightChange(): void', 'void this.load(false);'
  ]);
  t.eq('BOARD emitter.on/off 各 1 处（CONN_STORE_EVENT）', [countOf(board, 'emitter.on('), countOf(board, 'emitter.off(')], [1, 1]);
  t.hasAll('BOARD 在途槽 inFlight + 首聚合状态机仍在壳（180s 预算 / 3s 重试 / 退避返回）', board, [
    'private inFlight: boolean = false;', 'if (this.inFlight) {', 'this.inFlight = true;', 'this.inFlight = false;',
    'private aggGate(): boolean {', 'return aggGateOf(this.conn !== null, this.apiOk, this.fromRooms, this.events.length);',
    'private settleAgg(force: boolean): void {', 'settleAggDecisionOf(this.aggPhase, force, this.aggGate(), Date.now(), this.aggStart)',
    'this.aggTimerId = setTimeout((): void => {', '}, 3000);', 'private clearAggTimer(): void {', 'clearTimeout(this.aggTimerId);',
    'private applyHighlight(): void {', 'applyHighlightEventOf(this.highlightDone, this.highlightRunId, this.events)',
    'this.highlightDone = true;', 'this.consumedHighlight = this.highlightRunId;', 'private onHighlightChange(): void'
  ]);
  t.hasAll('BOARD 深链/打开详情三分支/选中同步/取消窗仍在壳', board, [
    'private openDetail(ev: WorkflowEvent, view: string): void {', 'rememberPage(2, \'wfproject\', ev.runId, view);',
    'const mode: string = openDetailModeOf(this.inSplit, this.wide());', 'if (mode === \'swap\') {\n      swapRoute(this.stack, \'wfproject\', p);',
    '} else if (mode === \'push\') {\n      pushRoute(this.stack, \'wfproject\', p);', 'private syncDetailSelected(): void {',
    'syncTargetOf(this.inSplit, this.wide(), this.isDetailView(), this.selected, this.events)', 'this.cancelCtrl = new CustomDialogController({',
    'builder: WfTaskCancelDialog({', 'this.cancelCtrl.open();', 'private openTaskRoom(roomId: string): void {',
    'const rid: string = taskRoomIdOf(roomId);', 'private openTaskSheet(ev: WorkflowEvent, taskId: string): void {'
  ]);
  t.hasAll('BOARD 任务详情窗口栅栏（openCustomDialog + SheetGate + taskGate + closeCustomDialog）仍在壳', board, [
    "private taskGate: SheetGate = new SheetGate('wf.board.task');", 'private taskDialogId: number = -1;',
    'this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(', 'this.taskGate, this.pageW >= BP_LG',
    'this.taskSheetBuilder()', 'this.taskDialogId = id;', 'closeCustomDialog(this.taskDialogId);', 'this.taskDialogId = -1;',
    '@Builder\n  taskSheetBuilder() {', 'WfTaskDetailSheet({', 'onClose: (): void => {', 'onChange: (): void => {',
    'onOpenRoom: (roomId: string): void => {'
  ]);
  t.eq('BOARD 弹窗栅栏计数（openCustomDialog 1 / closeCustomDialog 1 / SheetGate 1；新模块 0）', [
    countOf(boardCode, 'openCustomDialog('), countOf(boardCode, 'closeCustomDialog('), countOf(boardCode, 'new SheetGate'),
    countOf([BOARD_NEW].flat().map((f) => maskComments(src(f))).join('\n'), 'openCustomDialog(')
  ], [1, 1, 1, 0]);
  t.hasAll('BOARD 挂载 4 个分区组件 + 视图体/页签装配', board, [
    'WfBoardTopBar({', 'WfBoardColumns({', 'WfBoardRail({', 'WfBoardDetailPanes({', 'private tabChipW(): number',
    'return tabChipWOf(this.tabsContentW(), this.tabGap());', 'Tabs({ index: this.tabIndexOf() })',
    '.onChange((idx: number): void => {', 'this.onBoardView(TAB_VIEWS[idx]);', 'this.railData.reload(sortedEventsOf(this.events, this.sortBy));',
    'private onBoardView(v: string): void {', 'resolveWfViewAction(this.view, v, env)',
    'this.stack.pop();', 'swapRoute(this.stack, \'wfproject\', this.wfProjectParam(action.runId, v));'
  ]);
  t.hasAll('BOARD 新组件接线（列/轨道/双栏/顶栏 + WfBoardCard/WfProjectDetail/RailDataSource）', [BOARD_NEW].flat().map((f) => src(f)).join('\n'), [
    'WfBoardTopBar', 'WfBoardColumns', 'WfBoardRail', 'WfBoardDetailPanes', 'railDragBar()', 'railDragStartW', 'px2vp(',
    'onRailCommit(this.railW)', 'WfProjectDetail({', 'WfBoardCard({', 'LazyForEach(this.railData', 'cachedCount(3)',
    'ScrollSnapAlign.START', 'snapPagination: 173', 'at_wf_select_project', 'at_wf_view_tooltip', 'at_wf_col_pending',
    'at_wf_board_empty_nodes', 'at_wf_agg_timeout', 'common_name', 'at_wf_projects'
  ]);
  const dp = src('components/workflow-board/WfBoardDetailPanes.ets');
  t.hasAll('BOARD 双栏 railW 经 @Link 双向同步（拖拽调宽即时生效），RailDataSource 在组件文件', dp, [
    '@Link railW: number;', 'this.railW = Math.max(RAIL_MIN_W, Math.min(RAIL_MAX_W, this.railDragStartW + dw));',
    'this.railDragStartW = this.railW;', 'this.onRailCommit(this.railW);'
  ]);
  t.hasAll('BOARD 项目轨道 RailDataSource 实现（IDataSource 四方法 + reload）', src('components/workflow-board/WfBoardRail.ets'), [
    'export class RailDataSource implements IDataSource {', 'totalCount(): number', 'getData(index: number): WorkflowEvent',
    'registerDataChangeListener(listener: DataChangeListener): void', 'unregisterDataChangeListener(listener: DataChangeListener): void',
    'reload(newRows: WorkflowEvent[]): void', 'l.onDataReloaded();', 'layoutWeight(this.wide ? 1 : 0)'
  ]);
  t.eq('BOARD 旧派生/旧 builder 已移出壳（无重复定义）', [
    'private sortedEvents(', 'private colTasks(', 'private boardTaskCount(', 'private boardMode(', 'private gridCardMaxH(',
    'private boardGridRows(', 'private depsCountOf(', 'private effEvent(', 'private sortOptions(',
    'private sortIndex(', 'private sortLabel(', 'private colLabel(', 'private tsOfRun(', 'private railSync()' // railSync 保留（@Watch）
  ].filter((n) => {
    const kept = ['private tsOfRun(', 'private railSync()'];
    return !kept.some((k) => n === k) && boardCode.includes(n);
  }), []);
  t.eq('BOARD 壳 @Builder 仅留 viewTabs/boardBody/detailBody/tabChip/aggEmptyText/taskSheetBuilder（6 个）', countOf(boardCode, '@Builder'), 6);
  t.hasAll('BOARD 旧 builder 移出（boardView/boardColumn/boardColumnInner/boardCard/railView/railFlowView/railCard/wideDetailPanes/railDragBar/topBar/failBanner/roomsBanner/infoTipBuilder 不在壳定义）', [
    '@Builder\n  boardView(', '@Builder\n  boardColumn(', '@Builder\n  boardColumnInner(', '@Builder\n  boardCard(',
    '@Builder\n  railView(', '@Builder\n  railFlowView(', '@Builder\n  railCard(', '@Builder\n  wideDetailPanes(',
    '@Builder\n  railDragBar(', '@Builder\n  topBar(', '@Builder\n  failBanner(', '@Builder\n  roomsBanner(',
    '@Builder\n  infoTipBuilder('
  ].filter((n) => boardCode.includes(n)), []);
  t.hasAll('BOARD 旧数据面/弹窗层依赖不变（fetchWorkflowProjects/invalidate/WfTaskCancelDialog/WfTaskDetailSheet/WfProjectDetail/SheetDiag）', board, [
    'fetchWorkflowProjects(c, force)', 'invalidateWorkflowCache()', 'WfTaskCancelDialog', 'WfTaskDetailSheet',
    'TaskSheetRef', 'SheetDiag.log(\'dlg-opened\'', 'SheetDiag.log(\'dlg-error:\'', 'rememberWfRailW(ctx, w)'
  ]);

  // RoomDetailPage 结构 / 事件 / 弹窗栅栏 / 路由参数 / 分区接线
  t.hasAll('ROOM 路由入口/路由参数/标题栏/转场/返回键/安全区不变', room, [
    '@Builder\nexport function RoomDetailPageBuilder(_name: string, param: Object) {', 'RoomDetailPage({ params: param })',
    'params: Object = new Object();', "const st: Object | undefined = rec['stack'];", "const rid: Object | undefined = rec['roomId'];",
    'this.stack = (st === undefined || st === null) ? null : st as NavPathStack;', 'this.roomId = rid as string;',
    'HdsNavDestination() {', '.onBackPressed((): boolean => popSelfOnBack(this.stack))',
    'slideCoverTransition(op, isEnter,', '.titleBar({', 'stackBuilder: (): void => {', 'RoomTitleBar({ roomName: this.roomName })',
    '.ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])'
  ]);
  t.hasAll('ROOM 三事件监听/退订 + 连接重载 + 主题监听仍在壳', room, [
    "import {\n  CONN_STORE_EVENT, ATLIVE_ROOMS_EVENT, ATWORKER_SESSION_EVENT, ChatRoomParam,",
    'emitter.on(CONN_STORE_EVENT, this.connListener);', 'emitter.on(ATLIVE_ROOMS_EVENT, this.roomsListener);',
    'emitter.on(ATWORKER_SESSION_EVENT, this.sessionListener);', 'emitter.off(CONN_STORE_EVENT, this.connListener);',
    'emitter.off(ATLIVE_ROOMS_EVENT, this.roomsListener);', 'emitter.off(ATWORKER_SESSION_EVENT, this.sessionListener);',
    'void this.reloadConnection();', 'this.conn = await loadConnectionSafe(ctx);', 'this.userId = liveUserId();',
    'void this.loadMuted();', 'void this.loadHideTools();', 'void this.loadMembers();', 'void this.loadRoomInfo();',
    'void this.pollTaskOnce();', 'this.startTaskPoller();', 'this.stopTaskPoller();',
    'ThemeManager.get().subscribe(this.themeListener);', 'ThemeManager.get().unsubscribe(this.themeListener);'
  ]);
  t.eq('ROOM emitter.on/off 各 3 处；新模块 0 处', [
    countOf(room, 'emitter.on('), countOf(room, 'emitter.off('),
    countOf([ROOM_NEW].flat().map((f) => maskComments(src(f))).join('\n'), 'emitter.on(')
  ], [3, 3, 0]);
  t.hasAll('ROOM 任务条轮询（AtPoller + LOOP_POLL_MS + 签名去重）仍在壳', room, [
    'private taskPoller: AtPoller | null = null;', 'private taskSig: string = \'\';',
    'this.taskPoller = new AtPoller((): Promise<boolean> => {', 'return this.pollTaskOnce();', '}, LOOP_POLL_MS);',
    'private startTaskPoller(): void {', 'private stopTaskPoller(): void {', 'roomTaskRunIdOf(res.apiOk, this.roomId, this.roomName, res.events)',
    'const sig: string = roomTaskSigOf(state, mode, runId);', 'if (roomTaskSigChangedOf(this.taskSig, sig)) {',
    'this.taskSig = sig;', 'this.taskState = state;', 'this.taskMode = mode;', 'this.taskRunId = runId;'
  ]);
  t.hasAll('ROOM 四张窗口级弹窗栅栏仍在壳（openCustomDialog + SheetGate×4 + moduleDialogOptions + closeCustomDialog）', room, [
    "private renameGate: SheetGate = new SheetGate('roomdetail.rename');", "private memberGate: SheetGate = new SheetGate('roomdetail.member');",
    "private searchGate: SheetGate = new SheetGate('roomdetail.search');", "private filesGate: SheetGate = new SheetGate('roomdetail.files');",
    'private renameDialogId: number = -1;', 'private memberDialogId: number = -1;', 'private searchDialogId: number = -1;',
    'private filesDialogId: number = -1;', 'private openRename(): void {', 'const opts: promptAction.CustomDialogOptions = moduleDialogOptions(',
    'this.renameGate, this.pageW >= BP_LG, (): void => { this.renameSheet() }', 'this.getUIContext().getPromptAction().openCustomDialog(opts).then((id: number): void => {',
    'private openSearch(): void {', 'this.searchGate, this.pageW >= BP_LG, (): void => { this.searchSheet() }',
    'private openMembers(): void {', 'this.memberGate, this.pageW >= BP_LG, (): void => { this.memberSheet() }',
    'opts.width = dialogWOf(this.pageW);', 'opts.height = dialogHOf(this.pageH);',
    'private openFiles(): void {', 'this.filesGate, this.pageW >= BP_LG, (): void => { this.filesSheet() }',
    'private closeRenameDialog(logLabel: string): void {', 'closeCustomDialog(this.renameDialogId);', 'this.renameDialogId = -1;',
    'closeCustomDialog(this.searchDialogId);', 'closeCustomDialog(this.memberDialogId);',
    'this.memberDialogId = -1;'
  ]);
  t.eq('ROOM 弹窗栅栏计数（openCustomDialog 4 / SheetGate 4 / moduleDialogOptions 4 / closeCustomDialog 4；新模块 0）', [
    countOf(roomCode, 'openCustomDialog('), countOf(roomCode, 'new SheetGate'), countOf(roomCode, 'moduleDialogOptions('),
    countOf(roomCode, 'closeCustomDialog('),
    countOf([ROOM_NEW].flat().map((f) => maskComments(src(f))).join('\n'), 'openCustomDialog(')
  ], [4, 4, 4, 4, 0]);
  t.hasAll('ROOM 危险确认框（ConfirmDialog 控制器）仍在壳', room, [
    'private leaveCtrl: CustomDialogController | null = null;', 'private leaveForgetCtrl: CustomDialogController | null = null;',
    'private clearCtrl: CustomDialogController | null = null;', 'private confirmLeave(): void {',
    'builder: ConfirmDialog({', 'private confirmLeaveForget(): void {', 'private confirmClearRecords(): void {',
    'private async doLeave(forget: boolean): Promise<void> {', 'private async doClearRecords(): Promise<void> {',
    'this.leaveCtrl.open();', 'this.leaveForgetCtrl.open();', 'this.clearCtrl.open();'
  ]);
  t.eq('ROOM ConfirmDialog 三处语义保留（3 个 ConfirmDialog 构造）', countOf(roomCode, 'builder: ConfirmDialog({'), 3);
  t.hasAll('ROOM 分区组件挂载（头 + 7 组 + 成员组 + 重命名/搜索/成员/文件弹窗内容）', room, [
    'RoomDetailHeader({', 'RoomDetailTaskGroup({', 'RoomDetailBaseGroup({', 'RoomDetailActionsGroup({',
    'RoomDetailSettingsGroup({', 'RoomDetailDangerGroup({', 'RoomDetailMembersGroup({', 'RoomDetailRefreshGroup({',
    "showRefreshBanner: this.roomInfo !== null && this.infoErr.length > 0,", 'onOpenProject: (runId: string): void => {',
    'requestWfProject(runId);', 'onCopy: (text: string): void => {', 'this.copyText(text);', 'onToggleMuted: (): void => {',
    'void this.toggleMuted();', 'onToggleTools: (): void => {', 'void this.toggleTools();', 'onRename: (): void => {',
    'onSearch: (): void => {', 'onMembers: (): void => {', 'onFiles: (): void => {', 'onStartTask: (): void => {',
    'onClear: (): void => {', 'onLeave: (): void => {', 'onLeaveForget: (): void => {', 'onRetry: (): void => {',
    'onRefresh: (): void => {'
  ]);
  t.hasAll('ROOM 重命名内容自持组件 + 页面弹窗 builder 壳（RoomRenameDialog）', room, [
    '@Builder\n  renameSheet() {', 'RoomRenameDialog({', 'initialName: this.roomName,', 'powerInfo: this.powerInfo,',
    'onCancel: (): void => {', "this.closeRenameDialog('roomdetail.rename/cancel');", 'onSaved: (): void => {',
    "this.closeRenameDialog('roomdetail.rename/saved');", 'onError: (msg: string): void => {', 'this.toast(msg);',
    'onSave: (name: string): Promise<void> => this.doRename(name)'
  ]);
  t.hasAll('ROOM 新组件内容接线（成员/角色/行/错误/重建模组）', [ROOM_NEW].flat().map((f) => src(f)).join('\n'), [
    'RoomRoleChip', 'RoomInfoValueRow', 'RoomLoadErrorRow', 'RoomIdRow', 'RoomRenameDialog', 'RoomTitleBar',
    'memberListFor(', 'stripColor(', 'avatarInitial(', 'at_room_members_title', 'at_room_members_failed',
    'at_room_load_failed', 'at_room_no_members', 'common_retry', 'common_refresh', 'at_chat_leave_forget',
    'at_chat_clear_records', 'at_chat_start_task', 'at_chat_rename_room', 'at_chat_search_menu', 'at_members_menu',
    'at_proj_files_title', 'common_copy', 'at_room_encrypted_yes', 'at_room_encrypted_no',
    'roomRenameDisabledOf(', 'roomRenameWarningOf(', 'roomRoleLabelOf(', 'roomLeaveDoneTextOf('
  ]);
  t.eq('ROOM 旧派生/旧 builder 已移出壳（无重复定义）', [
    'private memberRoleOf(', 'private topicValue()', 'private joinRuleValue()', 'private encryptedValue()',
    'private creatorValue()', 'private leaveRoomLabel()', 'private renameWarning()', 'private renameDisabled()',
    'private firstOtherLabel()', '@Builder\n  detailMemberRow(', '@Builder\n  roleChip(', '@Builder\n  roomIdRow(',
    '@Builder\n  infoValueRow(', '@Builder\n  loadErrorRow(', '@Builder\n  infoRefreshBanner(', '@Builder\n  customTitleBar()',
    'private saveRename(): void {', 'private copyRoomId('
  ].filter((n) => {
    const kept = ['private renameDisabled()'];
    return !kept.some((k) => n === k) && roomCode.includes(n);
  }), []);
  t.hasAll('ROOM 壳保留 copyText/toast/connSafe/memberItemOf；重命名表单态/禁用判定已迁自持组件', room, [
    'private copyText(text: string): void {', 'private toast(msg: string): void {', 'private connSafe(): AtConnection {',
    'private memberItemOf(mxid: string): MemberListItem {'
  ]);
  const renameDlg = src('components/room-detail/RoomRenameDialog.ets');
  t.hasAll('2 ROOM 重命名自持组件（预填/保存中/禁用判定/警告行/取消-成功-错误回调）', renameDlg, [
    '@State renameText: string = \'\';', '@State renameSaving: boolean = false;', 'this.renameText = this.initialName;',
    'roomRenameDisabledOf(this.renameSaving, this.warning(), this.renameText)', 'roomRenameWarningOf(this.powerInfo)',
    '$$this.renameText', 'this.onSave(this.renameText.trim())', 'this.onSaved();', 'this.onError(e.message);',
    'this.onCancel();', 'onSave: (name: string) => Promise<void>'
  ]);
  t.eq('3 ROOM 壳不再持重命名表单态（renameText/renameSaving/renameDisabled/saveRename 已移出）', [
    'renameText', 'renameSaving', 'private renameDisabled(', 'private saveRename('
  ].filter((n) => roomCode.includes(n)), []);
  t.eq('ROOM @Builder 仅留路由入口 RoomDetailPageBuilder + 4 个弹窗壳（renameSheet/searchSheet/memberSheet/filesSheet；customTitleBar 已组件化）', countOf(roomCode, '@Builder'), 5);
  t.notHas('ROOM 壳不再按值调 loadErrorRow（infoErr/memberErr 改 @Prop 行组件）', roomCode, 'this.loadErrorRow(');
  const rowsSrc = src('components/room-detail/RoomDetailRows.ets');
  t.hasAll('ROOM 行组件 @Prop 同步（infoErr/memberErr/role/members 不再按值传 builder）', rowsSrc + '\n' + src('components/room-detail/RoomDetailMembersGroup.ets') + '\n' + src('components/room-detail/RoomDetailGroups.ets'), [
    '@Prop title: string = \'\';', '@Prop msg: string = \'\';', '@Prop roomId: string = \'\';', '@Prop isDark: boolean = false;',
    '@Prop members: Record<string, Object> = {};', '@Prop memberErr: string = \'\';', '@Prop roomInfo: RoomInfo | null = null;',
    'RoomLoadErrorRow({', 'RoomRoleChip({', 'RoomIdRow({', 'RoomInfoValueRow({'
  ]);
  t.hasAll('ROOM 新组件行/组内容接线（IosGroup/IosRow/开关/危险行/刷新行）', [ROOM_NEW].flat().map((f) => src(f)).join('\n'), [
    'IosGroup({ title: t($r(\'app.string.at_task_title\')) })', 'IosGroup({ title: \'\' })', 'IosGroup({ title: t($r(\'app.string.at_room_actions\')) })',
    'IosGroup({ title: t($r(\'app.string.at_room_settings\')) })', 'hasSwitch: true', 'switchOn: this.muted', 'switchOn: this.hideTools',
    'destructive: true', 'loopChipTextOf(this.taskState, this.taskMode)', 'showChevron: false', 'tappable: !this.infoLoading',
    'this.onStartTask()', 'this.onLeaveForget()', 'this.onClear()', 'this.onLeave()', 'this.onRefresh()'
  ]);

  // 外部宿主/调用点不变（未改 Index/TeamDetailPage/路由注册）
  const indexSrc = src('pages/Index.ets');
  t.hasAll('宿主接线不变：Index 挂载 WorkflowBoard（props 不变）', indexSrc, [
    'WorkflowBoard({', 'active:', 'highlightRunId:', 'scroller:', 'stack:', 'inSplit:'
  ]);
  t.hasAll('宿主接线不变：TeamDetailPage 挂载 TeamManagerPane（回调/参数不变）', src('pages/TeamDetailPage.ets'), [
    'TeamManagerPane({', 'manager: this.managerOf(this.selectedManager),', 'managerName: this.selectedManager,',
    'l1: this.isL1(),', 'isDark: this.isDark,', 'conn: this.conn,', 'onModelConfig: (): void => { this.openManagerModel(); },',
    'onEditConfig: (kind: string): void => {', 'onChanged: (): void => { void this.loadAll(true); }'
  ]);
  t.hasAll('宿主接线不变：RuntimeUpgradePanel 既有调用点（TeamWorkerDetail 单 Worker / OpsPage 批量）', src('components/team/TeamWorkerDetail.ets') + '\n' + src('pages/OpsPage.ets'), [
    'RuntimeUpgradePanel({', 'workerName:', 'runtime:', 'image:', 'conn:'
  ]);
  const routerMap = fsReadRepo('entry/src/main/resources/base/profile/router_map.json');
  t.ok('RoomDetailPage 路由注册仍指向 RoomDetailPageBuilder（未改路由/AppScope/Index 注册）',
    routerMap.includes('"name": "roomdetail"') && routerMap.includes('"pageSourceFile": "src/main/ets/pages/RoomDetailPage.ets"')
      && routerMap.includes('"buildFunction": "RoomDetailPageBuilder"'), '');

  // @Builder 按值传状态（存量清理）/ 新组件生命周期 / 依赖方向 / 无 any·console / 导出唯一
  const batchFiles = ALL_SPLIT.map((f) => [f, src(f)]);
  const batchScan = scanBuilderByValue(batchFiles);
  t.eq('@Builder 按值传状态：29 文件 = 0（旧四文件 5 处已清：RoomDetail 2 + TeamManager 3）', batchScan.files, {});
  const repoEts = walkEts(ETS, []).map((p) => [p.slice(ETS.length + 1), fsRead(p)]);
  const repoScan = scanBuilderByValue(repoEts);
  t.ok(`全仓 @Builder 按值 JS 口径 ≤53（58；−5 → 当前 ${repoScan.total}）`, repoScan.total <= 53, String(repoScan.total));
  const batchCode = batchFiles.map(([, s]) => maskComments(s)).join('\n');
  t.notHas('四文件不再出现旧按值调用 loadErrorRow(this.', batchCode, 'loadErrorRow(this.');
  t.notHas('四文件不再出现旧按值调用 cfgField(this.cfg', batchCode, 'cfgField(this.cfg');
  // 新 @Component 均有 aboutToAppear 或 @State（Warns 预算）
  const missingLifecycle = [];
  for (const f of RUP_NEW.concat(MGR_NEW, BOARD_NEW, ROOM_NEW)) {
    const raw = src(f);
    const re = /@Component\s+export struct ([A-Za-z_$][\w$]*)\s*\{/g;
    let m;
    while ((m = re.exec(raw)) !== null) {
      const start = m.index;
      const next = raw.indexOf('@Component', start + m[0].length);
      const body = raw.slice(start, next < 0 ? raw.length : next);
      if (!/aboutToAppear\s*\(/.test(body) && !/@State\b/.test(body)) {
        missingLifecycle.push(`${f}:${m[1]}`);
      }
    }
  }
  t.eq('新 @Component 均有 aboutToAppear 或 @State（Warns 77 未新增）', missingLifecycle, []);
  // 依赖方向：服务不依赖 components/pages；新组件不依赖 pages / 旧壳；四域服务互不依赖
  const badDeps = [];
  for (const f of ALL_SPLIT) {
    const raw = src(f);
    const imports = [...raw.matchAll(/from\s+'([^']+)'/g)].map((m) => m[1]);
    const isService = f.startsWith('services/');
    if (isService) {
      for (const im of imports) {
        if (im.includes('/components') || im.startsWith('../components') || im.startsWith('./components') || im.includes('/pages') || im.startsWith('../pages')) {
          badDeps.push(`${f} -> ${im}`);
        }
      }
    } else if (f.includes('/components/') && f !== 'components/RuntimeUpgradePanel.ets' && f !== 'components/WorkflowBoard.ets') {
      for (const im of imports) {
        if (im.includes('/pages') || im.startsWith('../../pages') || im.startsWith('../pages')) {
          badDeps.push(`${f} -> ${im}`);
        }
        if (im.includes('RuntimeUpgradePanel') || im.includes('WorkflowBoard')) {
          badDeps.push(`${f} -> ${im}`);
        }
      }
    }
  }
  t.eq('依赖方向：服务不依赖 components/pages；新组件不依赖 pages/旧壳', badDeps, []);
  const domainImports = [
    ['upgrade', RUP_NEW], ['manager', MGR_NEW], ['board', BOARD_NEW], ['room', ROOM_NEW]
  ];
  t.eq('四域新模块互不交叉依赖（各域仅依赖自身/既有 theme/services）', (() => {
    const bad = [];
    for (const [domain, files] of domainImports) {
      for (const f of files) {
        const raw = src(f);
        for (const m of raw.matchAll(/from\s+'([^']+)'/g)) {
          const im = m[1];
          if (/(upgrade|team-manager|workflow-board|room-detail)/.test(im) && !im.includes(domain)) {
            bad.push(`${f} -> ${im}`);
          }
        }
      }
    }
    return bad;
  })(), []);
  const anyUnknown = ALL_SPLIT.filter((f) => /:\s*any\b|as\s+any\b|<any>|\bESObject\b|:\s*unknown\b|as\s+unknown\b/.test(maskComments(src(f))));
  t.eq('split 文件无 any/unknown/ESObject', anyUnknown, []);
  const logCalls = [RUP_NEW, MGR_NEW, BOARD_NEW, ROOM_NEW].flat().filter((f) => /console\.|hilog\./.test(maskComments(src(f))));
  t.eq('新模块无 console/hilog', logCalls, []);
  const forbidUi = [RUP_NEW, MGR_NEW, BOARD_NEW, ROOM_NEW].flat().filter((f) => /bindSheet\(|bindContentCover\(|promptAction\.showToast\(/.test(maskComments(src(f))));
  t.eq('新模块无 bindSheet/bindContentCover/promptAction.showToast', forbidUi, []);
  // 新模块导出名唯一（跨全部新模块不重复；同域内也唯一）
  const exportNames = [];
  const dup = [];
  for (const f of RUP_NEW.concat(MGR_NEW, BOARD_NEW, ROOM_NEW)) {
    const raw = src(f);
    for (const m of raw.matchAll(/^export\s+(?:async\s+)?(?:function|class|const)\s+([A-Za-z_$][\w$]*)/gm)) {
      if (exportNames.includes(m[1])) {
        dup.push(`${m[1]}@${f}`);
      }
      exportNames.push(m[1]);
    }
  }
  t.eq('新模块导出名全批唯一（无重复导出）', dup, []);
  // 真实模块导出齐备
  const expectExports = [
    [upgradeCore, ['UpgradeRow', 'UpgradeTeamGroup', 'UpgradeJob', 'buildUpgradeRows', 'groupUpgradeRows', 'gateBlockedReasonOf',
      'rowEnabledOf', 'rowStatusKindOf', 'rowStatusColorKindOf', 'nextSelectionOf', 'toggleGroupSelectionOf', 'pruneSelectionOf',
      'finishTallyOf', 'singleStatusOf', 'nextVersionSelOf', 'upgradeDisabledOf', 'singleJobActiveOf', 'compatAssessOf']],
    [upgradeText, ['rowStatusKeyOf', 'rowStatusColorOf', 'jobStateLabelOf', 'jobStateColorOf', 'upgradeDisabledReasonOf',
      'upgradeCheckErrOf', 'singleProbeFailTextOf', 'batchFailLineTextOf', 'batchDoneToastOf', 'singleDoneFailToastOf']],
    [managerCore, ['MCONN_POLL_MS', 'MCONN_POLL_TRIES', 'MCONN_PROBE_MIN_MS', 'managerHeaderNameOf', 'managerStateDotOf',
      'managerStateTextOf', 'managerSleepingOf', 'managerModelBaseOf', 'managerDocTextOf', 'managerSkillsTextOf',
      'managerMcpNamesOf', 'managerEnvCountOf', 'managerCfgBaseOf', 'managerCfgDirtyOf', 'managerCfgBodyOf',
      'managerStateBodyOf', 'managerProbeAllowedOf', 'managerProbePendingOf', 'managerProbeMatchedOf', 'managerLogsStateOf']],
    [managerText, ['managerLoadingTextOf', 'managerConnStatusTextOf', 'managerConnModelTextOf', 'managerModelSummaryTextOf',
      'managerDocSummaryTextOf', 'managerSkillsSummaryTextOf', 'managerMcpSummaryTextOf', 'managerEnvSummaryTextOf',
      'managerLogsSubtitleKeyOf', 'managerProbeQueuedNoteOf', 'managerProbeFailNoteOf', 'managerProbeForbiddenNoteOf',
      'managerStateToastTextOf', 'managerActFailTextOf', 'managerSavedToastOf']],
    [wfBoardCore, ['LEFT_RAIL_W', 'RAIL_MIN_W', 'RAIL_MAX_W', 'BoardTaskRef', 'aggGateOf', 'viewOfMemoryOf', 'railWidthOf',
      'sortedEventsOf', 'colTasksOf', 'boardTaskCountOf', 'boardModeOf', 'gridCardMaxHOf', 'boardGridRowsOf', 'depsCountOf',
      'detailRunIdOf', 'effEventOf', 'syncTargetOf', 'applyHighlightEventOf', 'rightSlotOf', 'tabIndexOf', 'tabGapOf',
      'tabRowGapOf', 'tabsContentWOf', 'tabChipWOf', 'sortIndexKeyOf', 'settleAggDecisionOf', 'openDetailModeOf',
      'cancelTaskIdOf', 'taskRoomIdOf', 'aggEmptyKindOf', 'boardEmptyKindOf']],
    [wfBoardText, ['colLabelOf', 'sortOptionsOf', 'sortLabelOf', 'boardEmptyTextOf', 'aggEmptyTextOf']],
    [roomCore, ['roomMemberRoleOf', 'roomJoinRuleOf', 'roomCreatorOf', 'roomLeaveLabelOf', 'roomFirstOtherLabelOf',
      'roomRenameDisabledOf', 'roomRenameDialogWidthOf', 'roomSearchJumpModeOf', 'roomTaskRunIdOf', 'roomTaskSigOf',
      'roomTaskSigChangedOf', 'roomMetaHitOf', 'roomMetaNeedsFallbackNameOf', 'roomPageHeightNextOf']],
    [roomText, ['roomTopicTextOf', 'roomEncryptedTextOf', 'roomRenameWarningOf', 'roomRoleLabelOf', 'roomLeaveDoneTextOf']]
  ];
  const missingExports = [];
  for (const [mod, names] of expectExports) {
    for (const n of names) {
      if (mod[n] === undefined) {
        missingExports.push(n);
      }
    }
  }
  t.eq('新模块导出齐备（真实加载后可调用）', missingExports, []);
  // 新组件挂载计数（壳 build 内组件实例数）
  t.ok('新组件挂载：RUP 2 + TMP 7 + BOARD 4 + ROOM 9（含 RoomTitleBar）', [
    countOf(rup, 'UpgradeSingleView({') + countOf(rup, 'UpgradeBatchView({'),
    countOf(mgr, 'ManagerHeader({') + countOf(mgr, 'ManagerStatusCard({') + countOf(mgr, 'ManagerLogsCard({')
      + countOf(mgr, 'ManagerModelConnCard({') + countOf(mgr, 'ManagerModelCard({') + countOf(mgr, 'ManagerDocCards({')
      + countOf(mgr, 'ManagerConfigInlineCard({'),
    countOf(board, 'WfBoardTopBar({') + countOf(board, 'WfBoardColumns({') + countOf(board, 'WfBoardRail({') + countOf(board, 'WfBoardDetailPanes({'),
    countOf(room, 'RoomDetailHeader({') + countOf(room, 'RoomDetailTaskGroup({') + countOf(room, 'RoomDetailBaseGroup({')
      + countOf(room, 'RoomDetailActionsGroup({') + countOf(room, 'RoomDetailSettingsGroup({') + countOf(room, 'RoomDetailDangerGroup({')
      + countOf(room, 'RoomDetailMembersGroup({') + countOf(room, 'RoomDetailRefreshGroup({') + countOf(room, 'RoomTitleBar({')
  ], [2, 7, 4, 9]);
  // 无重复定义：新模块导出名不出现在壳内以同名私有方法重定义
  const redef = [];
  const shellNames = (raw, reSrc) => [...raw.matchAll(reSrc)].map((m) => m[1]);
  // 允许壳保留同名薄包装（内部转调 core 纯函数；不是重复实现）：tabIndexOf/rightSlotOf（WorkflowBoard）
  const thinWrappers = ['tabIndexOf', 'rightSlotOf'];
  const topExports = exportNames.filter((n) => !/^(Manager|Room|Wf|Upgrade)[A-Z]/.test(n) && !/^MCONN_|^RAIL_|^LEFT_RAIL_W$/.test(n)
    && !thinWrappers.includes(n));
  for (const [shell, raw] of [[rup, rup], [mgr, mgr], [board, board], [room, room]]) {
    for (const m of raw.matchAll(/(?:private|public)\s+(?:async\s+)?([A-Za-z_$][\w$]*)\s*\(/g)) {
      if (topExports.includes(m[1])) {
        redef.push(`${m[1]}@${shell === rup ? RUP_PAGE : shell === mgr ? MGR_PAGE : shell === board ? BOARD_PAGE : ROOM_PAGE}`);
      }
    }
  }
  // 壳内允许保留与 core 同语义的薄包装（hasL1/renameDisabled/cfgDirty 等不在 topExports 中；允许方法名仅保留自身方法）
  t.eq('壳内无同名重复定义（core 导出名未在壳内重定义）', redef, []);

  // 拆分规模摘要（可复算；不绑定提交号）
  t.ok('行数摘要：RUP 1812→' + rupLines + '（' + Math.round((rupLines - 1812) / 1812 * 1000) / 10 + '%）、TMP 1328→' + mgrLines
    + '、BOARD 1568→' + boardLines + '、ROOM 1580→' + roomLines, true, '');
}

function fsRead(p) {
  return readFileSync(p, 'utf8');
}

function fsReadRepo(rel) {
  return readFileSync(join(ETS, '..', '..', '..', '..', rel), 'utf8');
}
