/*
 * HomePane + TeamWorkerDetail 行为保持拆分（仓库内耐久不变量；不绑定提交号 / git diff）。
 *
 * 组成：
 *   1) HomePane old-vs-new 真执行对照（10 组）：旧页纯逻辑在测试内按拆分前方法/内联表达式逐字转写，
 *      新逻辑真实加载 services/home/homeCore.ets + homeText.ets 执行（真实 parseApprovalBody /
 *      senderShort / formatTimeShort / formatChatTime / workflow 无关；t/tf 用确定性桩），逐组 JSON 全等：
 *      身份短名/级别码/身份行、房间统计与排序、成员显示名与动态预览、产物最新一行、告警行模型、
 *      鉴权三态文案、事件流状态/文案/颜色、SGLang 指纹/状态、审批行派生与严重度色、快捷入口/页脚派生。
 *   2) TeamWorkerDetail old-vs-new 真执行对照（9 组）：真实加载 services/worker-detail/workerDetailCore.ets +
 *      workerDetailText.ets 执行（真实 imageTag / workerPullFailureOf / workerExternallyManaged /
 *      workerLifecycle* 由 teamTypes 源抽取；t/tf 用确定性桩），与拆分前方法/表达式逐组全等：
 *      头部基础派生与回退链、状态矛盾/容器态、心跳与 Skill/MCP 摘要、生命周期判定与信号、
 *      资源卡出卡/标题、模型摘要与运行时版本行、检查点派生（截取/错误分档/kind/标题）、
 *      生命周期与审批错误文案、loop 预算。
 *   3) 结构断言：
 *      - 行数目标（HomePane ≤1200；TeamWorkerDetail ≤1100；抽出单文件 ≤1000）与净减量；
 *      - 无 L3 残留（两壳 + 新模块）；i18n 键集守护（base/en 键集相等 + 数量 3508；历史键集 SHA 钉经 I18N_HYGIENE_REMOVED_KEY_NAMES + SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES 还原 + SETTINGS_ACCOUNTS_NEW_KEY_NAMES 排除保持）
 *        + 原始 3149 键集排序键 SHA-256 固化）；
 *        split 文件全部 $r 引用可解析；旧页关键文案键仍被引用；
 *      - HomePane：5 组事件监听/退订、subscribeSync、liveSetConnection/wsSetConnection 归属与次数/顺序
 *        （wsSetConnection 仍由 HomePane 在连接变化时统一调用，全仓唯一调用点）、openCustomDialog+SheetGate+
 *        AccountCenter 弹窗栅栏、scope 清理（scopeKey/connectionScopeKey/clearAccountScopedState/dataGen 门）、
 *        6 路 AtPoller + SGLang 自适应链 + 事件流显示钟、单参对象字面量 @Builder 刷新语义
 *        （alertRow/quickRow/statNum）、身份行/「切换」胶囊/账号与服务器入口；
 *      - TeamWorkerDetail：workerName @Watch 复位、代际门（迟到响应按 workerName 丢弃）、busy 在途互斥、
 *        检查点六态与懒拨号、探针门（surface/wfiles/plugins）、4 张窗口级弹窗栅栏（4 SheetGate +
 *        openCustomDialog/moduleDialogOptions/closeCustomDialog）、面板接线（10 个既有面板 +
 *        RuntimeHandoffCard/ModelEditDialog/CodingRunsPanel）、错误/空态/确认框，无 controllerToken / 无 L3；
 *      - 无重复定义（旧派生/旧 builder 不再在壳内重定义；新模块导出名唯一）；
 *      - @Builder 按值传状态：全部文件 = 0；全仓 JS 扫描口径 ≤58；
 *      - 每个新 @Component 都有 aboutToAppear 或 @State（Warns 不新增）；
 *      - 依赖方向：服务不依赖 components/pages；新组件不依赖 pages；组件不反向依赖旧壳；
 *      - 新模块无 any/unknown/ESObject、无 console/hilog、无凭据/token 字样；无 bindSheet/bindContentCover/
 *        promptAction.showToast。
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
  const code = 'const __deps = globalThis.__homeDeps;\n' + stripTypes(replaceImports(src(rel)));
  globalThis.__homeDeps = deps;
  try {
    return await writeGenModule(genName, code);
  } finally {
    globalThis.__homeDeps = undefined;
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

// @Builder 按值传状态扫描（返回 { total, files: {rel: count} }）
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

// ── HomePane：旧页逻辑转写（拆分前 HomePane 方法/内联表达式逐字）──────────────────

function makeOldHome(d) {
  const { t, tf, formatChatTime, formatTimeShort, senderShort, parseApprovalBody } = d;

  function sgFingerprint(loads) {
    const parts = [];
    for (const r of loads.ranks) {
      parts.push(`${r.dpRank}:${r.numRunningReqs}:${r.numWaitingReqs}:${r.numUsedTokens}:${r.genThroughput}`);
    }
    return parts.join('|');
  }

  function matrixShort(cfgMatrixUserId, userId) {
    const raw = cfgMatrixUserId !== null ? cfgMatrixUserId : userId;
    if (raw.length === 0) {
      return '';
    }
    return raw.split(':')[0].replace(/^@/, '');
  }

  function controllerLevelText(level, hasControllerToken, matrixShortStr) {
    if (level === 1) {
      return t('R:app.string.at_home_identity_l1');
    }
    if (level === 2) {
      return t('R:app.string.at_home_identity_l2');
    }
    if (hasControllerToken) {
      return t('R:app.string.at_home_identity_l1');
    }
    if (matrixShortStr.length > 0) {
      return t('R:app.string.at_home_identity_l2');
    }
    return t('R:app.string.at_home_identity_none');
  }

  function identityText(ms, levelText, versionName) {
    const base = ms.length === 0 ? levelText : `${ms} · ${levelText}`;
    return versionName.length > 0 ? `${base} · v${versionName}` : base;
  }

  function unreadTotal(rooms) {
    let n = 0;
    for (const r of rooms) {
      n += r.unread;
    }
    return n;
  }

  function highlightTotal(rooms) {
    let n = 0;
    for (const r of rooms) {
      n += r.unreadHighlight;
    }
    return n;
  }

  function topUnreadRooms(rooms) {
    const list = [];
    for (const r of rooms) {
      if (r.unread > 0) {
        list.push(r);
      }
    }
    list.sort((a, b) => {
      if (a.unread !== b.unread) {
        return b.unread - a.unread;
      }
      return b.lastTs - a.lastTs;
    });
    return list.slice(0, 2);
  }

  function roomsByActivity(rooms) {
    const list = [];
    for (const r of rooms) {
      list.push(r);
    }
    list.sort((a, b) => b.lastTs - a.lastTs);
    return list.slice(0, 4);
  }

  function memberName(r, mxid) {
    if (mxid.length === 0) {
      return '';
    }
    const v = r.members[mxid];
    if (typeof v === 'object' && v !== null) {
      const dn = v['display_name'];
      if (typeof dn === 'string' && dn.length > 0) {
        return dn;
      }
    }
    return senderShort(mxid);
  }

  function latestArtifact(artifacts) {
    let acc = null;
    for (const a of artifacts) {
      const prev = acc;
      if (prev === null || (a.ts || 0) > (prev.ts || 0)) {
        acc = a;
      }
    }
    return acc;
  }

  function latestArtifactName(artifacts) {
    const a = latestArtifact(artifacts);
    if (a === null) {
      return '';
    }
    return a.filename.length > 0 ? a.filename : t('R:app.string.at_home_artifact_image');
  }

  function latestArtifactSub(artifacts) {
    const a = latestArtifact(artifacts);
    if (a === null) {
      return '';
    }
    return `${a.roomName} · ${formatChatTime(a.ts)}`;
  }

  function inboxPendingCount(approvals, invites) {
    return approvals.length + invites.length;
  }

  function sgState(r) {
    if (r.numRunningReqs === 0 && r.numWaitingReqs === 0) {
      return 0;
    }
    return r.numWaitingReqs > 0 ? 1 : 2;
  }

  function sgStateText(r) {
    const st = sgState(r);
    if (st === 0) {
      return t('R:app.string.at_home_sg_idle');
    }
    return st === 1 ? t('R:app.string.at_home_sg_queued') : t('R:app.string.at_home_sg_running');
  }

  function sgStateColor(r) {
    const st = sgState(r);
    if (st === 0) {
      return 'R:app.color.status_success';
    }
    return st === 1 ? 'R:app.color.status_warning' : 'R:app.color.stat_running';
  }

  // 旧 liveStateOf：matrix 鉴权 invalid 直接断开；否则 now - lastLiveAt 分档
  function liveStateOf(authInvalid, lastLiveAt, now) {
    if (authInvalid) {
      return 2;
    }
    const el = now - lastLiveAt;
    if (el < 30000) {
      return 0;
    }
    return el < 120000 ? 1 : 2;
  }

  function liveStateText(state) {
    if (state === 0) {
      return '已连接';
    }
    return state === 1 ? '重连中' : '断开';
  }

  function liveStateColor(state) {
    if (state === 0) {
      return 'R:app.color.status_success';
    }
    return state === 1 ? 'R:app.color.status_warning' : 'R:app.color.status_error';
  }

  function sevColor(sev) {
    const s = sev.toUpperCase();
    if (s === 'CRITICAL' || s === 'HIGH') {
      return 'R:app.color.status_error';
    }
    if (s === 'LOW') {
      return 'R:app.color.status_success';
    }
    return 'R:app.color.status_warning';
  }

  function matrixText(auth) {
    const v = auth === null ? 'none' : auth.matrix_token;
    if (v === 'valid') {
      return t('R:app.string.at_st_valid');
    }
    if (v === 'invalid') {
      return t('R:app.string.at_st_invalid');
    }
    return t('R:app.string.at_st_none');
  }

  function consoleText(auth) {
    const v = auth === null ? 'none' : auth.console_session;
    if (v === 'active') {
      return t('R:app.string.at_st_active');
    }
    if (v === 'expired') {
      return t('R:app.string.at_st_expired');
    }
    return t('R:app.string.at_st_none');
  }

  function controllerText(auth) {
    const v = auth === null ? 'none' : auth.controller_token;
    if (v === 'config') {
      return t('R:app.string.at_st_config');
    }
    if (v === 'env') {
      return t('R:app.string.at_st_env');
    }
    if (v === 'identity') {
      return t('R:app.string.at_st_identity');
    }
    if (v === 'invalid') {
      return t('R:app.string.at_st_invalid');
    }
    return t('R:app.string.at_st_none');
  }

  // 旧 statCardWorkflow 页脚内联三元
  function wfFooterText(workflows, triage) {
    return triage.scanFailed && workflows.length === 0
      ? tf('R:app.string.at_home_wf_scan_failed', triage.failedRooms, triage.totalRooms)
      : (workflows.length > 0 ? tf('R:app.string.at_home_wf_total', workflows.length)
        : t('R:app.string.at_home_wf_empty'));
  }

  // 旧 statCardWorker 页脚内联三元
  function workerFooterText(teamCount) {
    return teamCount > 0 ? tf('R:app.string.at_home_worker_total', teamCount)
      : t('R:app.string.at_home_worker_empty');
  }

  // 旧 quickRow 动态 desc/badge 内联表达式
  function quickChatDesc(unread) {
    return unread > 0 ? tf('R:app.string.at_home_qc_chat_unread', unread)
      : t('R:app.string.at_home_qc_chat_desc');
  }

  function quickChatBadge(unread) {
    return unread > 0 ? `${unread}` : '';
  }

  function quickInboxBadge(inboxPending) {
    return inboxPending > 0 ? `${inboxPending}` : '';
  }

  // 旧 build 内联动态预览表达式
  function activityPreview(r) {
    if (r.lastSender.length > 0 || r.lastBody.length > 0) {
      return `${memberName(r, r.lastSender)}: ${r.lastBody.length > 0 ? r.lastBody : t('R:app.string.at_home_activity_notext')}`;
    }
    return t('R:app.string.at_home_activity_nomsg');
  }

  // 旧 build 内联告警行 if 条件（顺序/可关闭性/严重度）
  function alerts(auth, dismissed) {
    const out = [];
    if (auth !== null && auth.matrix_token === 'invalid') {
      out.push({ kind: 'matrix_invalid', msg: t('R:app.string.at_home_matrix_invalid'), danger: true, dismissible: false });
    }
    if (auth !== null && auth.console_session === 'expired') {
      out.push({ kind: 'console_expired', msg: t('R:app.string.at_home_console_expired'), danger: true, dismissible: false });
    }
    if (auth !== null && auth.matrix_token === 'none' && !dismissed) {
      out.push({ kind: 'not_logged', msg: t('R:app.string.at_home_not_logged'), danger: false, dismissible: true });
    }
    return out;
  }

  // 旧 build 内联审批表达式
  function approvalKey(item) {
    return item.eventId.length > 0 ? item.eventId : `${item.roomId}-${item.ts}`;
  }

  function approvalTitle(item) {
    const p = parseApprovalBody(item.body);
    return p.toolName.length > 0 ? p.toolName : item.roomName;
  }

  function approvalSeverity(item) {
    return parseApprovalBody(item.body).severity;
  }

  function approvalSummary(item) {
    return parseApprovalBody(item.body).summary;
  }

  function approvalMeta(item) {
    return `@${senderShort(item.sender)} · ${formatTimeShort(item.ts * 1000)}`;
  }

  return {
    sgFingerprint, matrixShort, controllerLevelText, identityText, unreadTotal, highlightTotal,
    topUnreadRooms, roomsByActivity, memberName, latestArtifact, latestArtifactName, latestArtifactSub,
    inboxPendingCount, sgState, sgStateText, sgStateColor, liveStateOf, liveStateText, liveStateColor,
    sevColor, matrixText, consoleText, controllerText, wfFooterText, workerFooterText, quickChatDesc,
    quickChatBadge, quickInboxBadge, activityPreview, alerts, approvalKey, approvalTitle,
    approvalSeverity, approvalSummary, approvalMeta
  };
}

// ── TeamWorkerDetail：旧页逻辑转写（拆分前方法/内联表达式逐字）──────────────────

function makeOldWorker(d) {
  const {
    t, tf, imageTag, workerPullFailureOf, workerExternallyManaged, workerLifecycleUpdating,
    workerLifecycleRetrying, workerLifecycleFailed
  } = d;

  function initialOf(name) {
    return name.length > 0 ? name.slice(0, 1).toUpperCase() : '?';
  }

  function detailPhaseText(info, groupPhase) {
    return info !== null ? info.phase : groupPhase;
  }

  function detailInconsistent(info) {
    const w = info;
    if (w === null || w.containerState.length === 0) {
      return false;
    }
    const c = w.containerState.toLowerCase();
    if (c !== 'running') {
      return true;
    }
    const s = (w.state.length > 0 ? w.state : '').toLowerCase();
    return !(s === '' || s === 'running' || s === 'ready' || s === 'active');
  }

  function detailTeam(info, fallbackTeam) {
    const w = info;
    if (w !== null && w.team.length > 0) {
      return w.team;
    }
    return fallbackTeam;
  }

  function detailModel(info) {
    return info !== null ? info.model : '';
  }

  function detailRuntime(info, fallbackRuntime) {
    const w = info;
    if (w !== null && w.runtime.length > 0) {
      return w.runtime;
    }
    return fallbackRuntime;
  }

  function detailContainerState(info) {
    return info !== null ? info.containerState : '';
  }

  function resPanelRuntime(info) {
    return info !== null ? (info.runtime.length > 0 ? info.runtime : 'qwenpaw') : 'qwenpaw';
  }

  function detailAtVersion(info) {
    const w = info;
    if (w === null || w.image.length === 0) {
      return '';
    }
    return imageTag(w.image);
  }

  function detailHeartbeatVisible(info) {
    const w = info;
    if (w === null) {
      return false;
    }
    return w.agentStatus.length > 0 || w.runningTaskCount > 0 ||
      w.lastRunAt.length > 0 || w.lastFinishAt.length > 0;
  }

  function detailAgentStatus(info) {
    return info !== null ? info.agentStatus : '';
  }

  function detailRunning(info) {
    return info !== null ? info.runningTaskCount : 0;
  }

  function detailLastRun(info) {
    return info !== null ? info.lastRunAt : '';
  }

  function detailLastFinish(info) {
    return info !== null ? info.lastFinishAt : '';
  }

  function detailSkills(info) {
    const w = info;
    if (w === null || w.skills.length === 0) {
      return '';
    }
    return w.skills.join(', ');
  }

  function detailSkillsList(info) {
    return info !== null ? info.skills : [];
  }

  function detailMcpServers(info) {
    return info !== null ? info.mcpServers : [];
  }

  function detailMcp(info) {
    const names = [];
    for (const m of detailMcpServers(info)) {
      names.push(m.name);
    }
    return names.join(', ');
  }

  function lifecycleSleeping(phase) {
    const p = phase.toLowerCase();
    return p === 'sleeping' || p === 'stopped';
  }

  function detailRestarting(containerState) {
    return containerState.toLowerCase() === 'restarting';
  }

  function showEnsureReady(unsupported, phase) {
    if (unsupported) {
      return false;
    }
    const p = phase.toLowerCase();
    return p.length > 0 && p !== 'running' && p !== 'ready';
  }

  function externalManaged(info) {
    return workerExternallyManaged(info);
  }

  function lifecycleSignalVisible(info) {
    return workerLifecycleUpdating(info) || workerLifecycleRetrying(info) ||
      workerLifecycleFailed(info) || externalManaged(info);
  }

  function lifecyclePullText(info) {
    const w = info;
    if (w === null) {
      return '';
    }
    const p = workerPullFailureOf(w.message);
    if (!p.found) {
      return '';
    }
    const target = p.status.length > 0 ? `${p.image} · HTTP ${p.status}` : p.image;
    return tf('R:app.string.at_team_worker_pull_failed', target);
  }

  function lifecycleActionFailText(failText) {
    const raw = failText.length > 0 ? failText : t('R:app.string.at_team_action_fail');
    if (raw.toLowerCase().indexOf('externally managed') >= 0) {
      return t('R:app.string.at_team_worker_external_managed');
    }
    return tf('R:app.string.at_team_worker_action_failed', raw);
  }

  function approvalLoadNote(status, gone, errMsg) {
    if (status === 401 || status === 403) {
      return t('R:app.string.at_appr_perm_error');
    }
    if (gone) {
      return errMsg;
    }
    return '';
  }

  function approvalSetFailToast(errMsg) {
    return `${t('R:app.string.at_appr_set_failed')}: ${errMsg}`;
  }

  function loopBudgetText(state, modeName) {
    if (state.length === 0) {
      return '';
    }
    return modeName.length > 0 ? `${state} · ${modeName}` : state;
  }

  function cpKindLabel(kind) {
    if (kind === 'auto') {
      return t('R:app.string.at_team_cp_auto');
    }
    if (kind === 'snap') {
      return t('R:app.string.at_team_cp_snap');
    }
    if (kind === 'safety') {
      return t('R:app.string.at_team_cp_safety');
    }
    return kind;
  }

  function cpSubject(n) {
    const s = n.query.length > 0 ? n.query : n.subject;
    return s.length > 40 ? s.slice(0, 40) + '…' : s;
  }

  // 旧 loadCheckpoint 内联：最多 5 条
  function topCheckpointNodes(nodes) {
    const top = [];
    const all = nodes;
    for (let i = 0; i < all.length && i < 5; i++) {
      top.push(all[i]);
    }
    return top;
  }

  function cpErrorState(msg) {
    if (msg.indexOf('QwenPaw 2.1') >= 0) {
      return 'unavailable';
    }
    if (msg.indexOf('HTTP 404') >= 0) {
      return 'upgrade';
    }
    return 'error';
  }

  function modelLine(info) {
    const model = detailModel(info);
    if (model.length === 0) {
      return t('R:app.string.at_st_none');
    }
    if (info !== null && info.modelProvider.length > 0) {
      return `${model} · ${info.modelProvider}`;
    }
    return model;
  }

  function runtimeVersionLine(l1, nodeVer, nodeVerErr, labelOf) {
    if (!l1) {
      return '';
    }
    if (nodeVer !== null) {
      if (nodeVer.runtimeVersion.length > 0) {
        return `${labelOf(nodeVer.runtime)} ${nodeVer.runtimeVersion}`;
      }
      return nodeVer.runtimeVersionError.length > 0 ? nodeVer.runtimeVersionError : '';
    }
    if (nodeVerErr.length > 0) {
      return nodeVerErr;
    }
    return '…';
  }

  function runtimeNotice(runtime) {
    return `${t('R:app.string.at_runtime_only_notice')}（${runtime}）`;
  }

  // 旧 resCards()（入参 = 旧页 this.runtimeGated(this.detailRuntime())/探针/workerEnvHidden(this.info)）
  function resCards(gated, surfaceReady, wfilesSupported, pluginsSupported, envHidden) {
    const out = [];
    if (!gated || surfaceReady) {
      out.push({
        id: 'cfg', title: t('R:app.string.at_rc_title'),
        desc: gated ? t('R:app.string.at_rc_surface_card_desc') : t('R:app.string.at_team_card_cfg_desc')
      });
    }
    out.push({ id: 'cli', title: t('R:app.string.at_team_card_cli'), desc: t('R:app.string.at_team_card_cli_desc') });
    if (!gated && wfilesSupported) {
      out.push({ id: 'wfiles', title: t('R:app.string.at_team_card_wfiles'), desc: t('R:app.string.at_team_card_wfiles_desc') });
    }
    if (!gated && pluginsSupported) {
      out.push({ id: 'plugins', title: t('R:app.string.at_team_card_plugins'), desc: t('R:app.string.at_team_card_plugins_desc') });
    }
    if (!envHidden) {
      out.push({ id: 'env', title: t('R:app.string.at_team_card_env'), desc: t('R:app.string.at_team_card_env_desc') });
    }
    if (!gated) {
      out.push({ id: 'llm', title: t('R:app.string.at_team_card_llm'), desc: t('R:app.string.at_team_card_llm_desc') });
      out.push({ id: 'upgrade', title: t('R:app.string.at_team_card_upgrade'), desc: t('R:app.string.at_team_card_upgrade_desc') });
    }
    out.push({ id: 'res', title: t('R:app.string.at_team_card_res'), desc: t('R:app.string.at_team_card_res_desc') });
    return out;
  }

  function cardTitleOf(gated, surfaceReady, wfilesSupported, pluginsSupported, envHidden, id) {
    for (const c of resCards(gated, surfaceReady, wfilesSupported, pluginsSupported, envHidden)) {
      if (c.id === id) {
        return c.title;
      }
    }
    return t('R:app.string.at_team_resource_cards');
  }

  return {
    initialOf, detailPhaseText, detailInconsistent, detailTeam, detailModel, detailRuntime,
    detailContainerState, resPanelRuntime, detailAtVersion, detailHeartbeatVisible, detailAgentStatus,
    detailRunning, detailLastRun, detailLastFinish, detailSkills, detailSkillsList, detailMcpServers,
    detailMcp, lifecycleSleeping, detailRestarting, showEnsureReady, externalManaged,
    lifecycleSignalVisible, lifecyclePullText, lifecycleActionFailText, approvalLoadNote,
    approvalSetFailToast, loopBudgetText, cpKindLabel, cpSubject, topCheckpointNodes, cpErrorState,
    modelLine, runtimeVersionLine, runtimeNotice, resCards, cardTitleOf
  };
}

// ── 主测试体 ──────────────────────────────────────────────────────────────

export async function run(t) {
  globalThis.$r = (k) => 'R:' + String(k);

  // 确定性 t/tf 桩（旧侧与新侧同桩；只比较「键 + 参数」映射是否一致）
  const tStub = (r) => 'T<' + String(r) + '>';
  const tfStub = (r, ...args) => 'TF<' + String(r) + '|' + args.join(',') + '>';

  // 真实依赖抽取：AtData 纯函数（审批解析/meta/瞬时格式）、AtNodeVersion.imageTag、teamTypes 生命周期/拉取诊断
  const atDataSrc = src('services/AtData.ets');
  const teamTypesSrc = src('services/team/teamTypes.ets');
  const nodeVerSrc = src('services/AtNodeVersion.ets');
  const parseApprovalBody = makeHolder([], stripExport(sliceBetween(atDataSrc, 'const SEVERITY_RE', 'export function parseApprovalBody')) +
    '\n' + mustFn(atDataSrc, 'parseApprovalBody') + '\nreturn parseApprovalBody;')();
  const senderShort = makeHolder([], mustFn(atDataSrc, 'senderShort') + '\nreturn senderShort;')();
  const formatTimeShort = makeHolder([], mustFn(atDataSrc, 'formatTimeShort') + '\nreturn formatTimeShort;')();
  const formatChatTime = makeHolder([], mustFn(atDataSrc, 'formatChatTime') + '\nreturn formatChatTime;')();
  const imageTag = makeHolder([], mustFn(nodeVerSrc, 'imageTag') + '\nreturn imageTag;')();
  const workerExternallyManaged = makeHolder([], mustFn(teamTypesSrc, 'workerExternallyManaged') + '\nreturn workerExternallyManaged;')();
  const workerLifecycleUpdating = makeHolder([], mustFn(teamTypesSrc, 'workerLifecycleUpdating') + '\nreturn workerLifecycleUpdating;')();
  const workerLifecycleRetrying = makeHolder([], mustFn(teamTypesSrc, 'workerLifecycleRetrying') + '\nreturn workerLifecycleRetrying;')();
  const workerLifecycleFailed = makeHolder([], mustFn(teamTypesSrc, 'workerLifecycleFailed') + '\nreturn workerLifecycleFailed;')();
  const pullHolder = makeHolder([], stripExport(sliceBetween(teamTypesSrc, 'export class WorkerPullFailure', 'export function workerPullFailureOf')) +
    '\n' + mustFn(teamTypesSrc, 'workerPullFailureOf') + '\nreturn { WorkerPullFailure, workerPullFailureOf };')();
  const WorkerPullFailure = pullHolder.WorkerPullFailure;
  const workerPullFailureOf = pullHolder.workerPullFailureOf;

  // 真实加载新模块（行为级执行，不是文本 grep）
  const homeCore = await loadEts('home-home-core.mjs', 'services/home/homeCore.ets', {
    '../AtData': { senderShort, formatTimeShort, parseApprovalBody, formatChatTime }
  });
  const homeText = await loadEts('home-home-text.mjs', 'services/home/homeText.ets', {
    '../I18n': { t: tStub, tf: tfStub },
    '../AtData': { formatChatTime },
    '../ConnectionService': {},
    './homeCore': homeCore
  });
  const workerCore = await loadEts('home-worker-core.mjs', 'services/worker-detail/workerDetailCore.ets', {
    '../AtTeam': { workerExternallyManaged, workerLifecycleUpdating, workerLifecycleRetrying, workerLifecycleFailed },
    '../AtNodeVersion': { imageTag }
  });
  const workerText = await loadEts('home-worker-text.mjs', 'services/worker-detail/workerDetailText.ets', {
    '../I18n': { t: tStub, tf: tfStub },
    '../AtTeam': { workerPullFailureOf, WorkerPullFailure },
    '../AtNodeVersion': {},
    './workerDetailCore': workerCore
  });

  const oldH = makeOldHome({ t: tStub, tf: tfStub, formatChatTime, formatTimeShort, senderShort, parseApprovalBody });
  const oldW = makeOldWorker({
    t: tStub, tf: tfStub, imageTag, workerPullFailureOf, workerExternallyManaged,
    workerLifecycleUpdating, workerLifecycleRetrying, workerLifecycleFailed
  });

  // ═══════════════════════ HomePane old-vs-new ═══════════════════════════

  // 身份：matrix 短名 + 级别码（身份优先 + 旧启发式）+ 身份行
  {
    const cfgVals = [null, '', 'dave:example.org', '@eve:example.org', ':weird'];
    const userVals = ['', 'alice:example.org', '@bob:example.org', 'carol', ':weird'];
    const msCases = [];
    for (const c of cfgVals) {
      for (const u of userVals) {
        msCases.push([c, u]);
      }
    }
    t.eq('home 身份短名 old===new（25 组合）',
      msCases.map(([c, u]) => oldH.matrixShort(c, u)),
      msCases.map(([c, u]) => homeCore.matrixShortOf(c, u)));
    const chains = [];
    for (const c of [null, 'dave:example.org', '@eve:example.org']) {
      for (const u of ['', 'alice:example.org', '@bob:example.org']) {
        for (const level of [0, 1, 2, 3]) {
          for (const hasCtrl of [false, true]) {
            for (const version of ['', '0.5.1.121']) {
              chains.push([c, u, level, hasCtrl, version]);
            }
          }
        }
      }
    }
    const oldChain = (c, u, level, hasCtrl, version) => {
      const ms = oldH.matrixShort(c, u);
      const lvl = oldH.controllerLevelText(level, hasCtrl, ms);
      return { ms, lvl, line: oldH.identityText(ms, lvl, version) };
    };
    const newChain = (c, u, level, hasCtrl, version) => {
      const ms = homeCore.matrixShortOf(c, u);
      const code = homeCore.identityLevelCodeOf(level, hasCtrl, ms.length > 0);
      const lvl = homeText.identityLevelTextOf(code);
      return { ms, lvl, line: homeCore.identityLineOf(ms, lvl, version) };
    };
    t.eq('home 身份级别/身份行 old===new（144 组合：级别 0-3 × token × 短名 × 版本）',
      chains.map((a) => oldChain(...a)), chains.map((a) => newChain(...a)));
    // 无 L3：级别 3 在身份未知时落回旧启发式（token → l1，短名 → l2，否则 none），不产出 l3
    const noL3 = chains.map((a) => newChain(...a)).filter((x) => /l3|L3/.test(x.lvl + x.line));
    t.eq('home 身份链绝不产出 L3', noL3, []);
    t.eq('home 级别 1/2 直出（身份优先）',
      [
        homeCore.identityLevelCodeOf(1, false, false),
        homeCore.identityLevelCodeOf(2, true, true),
        homeCore.identityLevelCodeOf(3, false, false),
        homeCore.identityLevelCodeOf(3, true, false),
        homeCore.identityLevelCodeOf(3, false, true)
      ],
      ['l1', 'l2', 'none', 'l1', 'l2']);
  }

  // 房间统计与排序
  {
    const mkRoom = (roomId, unread, hl, lastTs) => ({
      roomId, name: 'N-' + roomId, nameFallback: false, memberCount: 1, unread, unreadHighlight: hl,
      typing: [], lastTs, lastBody: '', lastSender: '', members: {}
    });
    const rooms = [
      mkRoom('r1', 3, 1, 1000), mkRoom('r2', 0, 0, 3000), mkRoom('r3', 5, 2, 2000),
      mkRoom('r4', 3, 0, 4000), mkRoom('r5', 1, 1, 5000), mkRoom('r6', 2, 0, 6000)
    ];
    const roomSets = [[], [rooms[0]], rooms, [rooms[1], rooms[1]]];
    const ids = (arr) => arr.map((r) => r.roomId);
    t.eq('home 未读/高亮合计 old===new（4 集合）',
      roomSets.map((rs) => [oldH.unreadTotal(rs), oldH.highlightTotal(rs)]),
      roomSets.map((rs) => [homeCore.unreadTotalOf(rs), homeCore.highlightTotalOf(rs)]));
    t.eq('home 未读前二 old===new（未读降序 → 活跃降序，含同分）',
      roomSets.map((rs) => ids(oldH.topUnreadRooms(rs))),
      roomSets.map((rs) => ids(homeCore.topUnreadRoomsOf(rs))));
    t.eq('home 活跃前四 old===new（last_ts 降序）',
      roomSets.map((rs) => ids(oldH.roomsByActivity(rs))),
      roomSets.map((rs) => ids(homeCore.roomsByActivityOf(rs))));
    t.eq('home 房间统计三元组 old===new',
      roomSets.map((rs) => ({ rooms: rs.length, unread: oldH.unreadTotal(rs), mention: oldH.highlightTotal(rs) })),
      roomSets.map((rs) => {
        const s = homeCore.roomStatOf(rs);
        return { rooms: s.rooms, unread: s.unread, mention: s.mention };
      }));
    t.eq('home 未读前二顺序（r3=5 → r4=3@4000，r1=3@1000 落选）', ids(homeCore.topUnreadRoomsOf(rooms)), ['r3', 'r4']);
  }

  // 成员显示名 + 最近动态预览
  {
    const rooms = [
      {
        roomId: 'a', name: 'A', unread: 1, unreadHighlight: 0, lastTs: 9000, lastBody: 'hello', lastSender: '@alice:ex.org',
        members: { '@alice:ex.org': { display_name: 'Alice W' }, '@bob:ex.org': { display_name: 42 } }
      },
      { roomId: 'b', name: 'B', unread: 0, unreadHighlight: 0, lastTs: 8000, lastBody: '', lastSender: '', members: {} },
      { roomId: 'c', name: 'C', unread: 0, unreadHighlight: 0, lastTs: 7000, lastBody: '', lastSender: '@carol:ex.org', members: {} },
      { roomId: 'd', name: 'D', unread: 0, unreadHighlight: 0, lastTs: 6000, lastBody: 'body only', lastSender: '', members: {} }
    ];
    const pairs = [
      ['@alice:ex.org', rooms[0]], ['@bob:ex.org', rooms[0]], ['@carol:ex.org', rooms[0]],
      ['', rooms[0]], ['@nobody:ex.org', rooms[0]], ['@alice:ex.org', rooms[1]]
    ];
    t.eq('home 成员显示名 old===new（6 组合：display_name/非串/缺失/空 mxid）',
      pairs.map(([mxid, r]) => oldH.memberName(r, mxid)),
      pairs.map(([mxid, r]) => homeCore.memberNameOf(r, mxid)));
    t.eq('home 最近动态预览 old===new（4 行：正文/无正文/仅发送者/空）',
      rooms.map((r) => oldH.activityPreview(r)), rooms.map((r) => homeText.activityPreviewOf(r)));
  }

  // 产物最新一行
  {
    const mkArt = (eventId, ts, filename, roomName) => ({
      eventId, roomId: 'r', roomName: roomName || 'Room', sender: '@a:x', ts,
      msgtype: 'file', url: '', filename, body: '', mimetype: 'text/plain', size: 1
    });
    const sets = [
      [],
      [mkArt('e1', 100, '', 'Alpha')],
      [mkArt('e1', 100, 'a.txt', 'Alpha'), mkArt('e2', 300, 'report.pdf', 'Beta'), mkArt('e3', 300, 'doc.txt', 'Gamma')],
      [mkArt('e1', 500, 'x.bin', 'Delta'), mkArt('e2', 500, '', 'Eps')]
    ];
    t.eq('home 最新产物判定 old===new（4 集合：空/单条/同 ts 保先/空名回退）',
      sets.map((s) => { const a = oldH.latestArtifact(s); return a === null ? null : a.eventId; }),
      sets.map((s) => { const a = homeCore.latestArtifactOf(s); return a === null ? null : a.eventId; }));
    t.eq('home 产物最新名称 old===new',
      sets.map((s) => oldH.latestArtifactName(s)), sets.map((s) => homeText.latestArtifactNameOf(s)));
    t.eq('home 产物最新副题 old===new',
      sets.map((s) => oldH.latestArtifactSub(s)), sets.map((s) => homeText.latestArtifactSubOf(s)));
  }

  // 告警行模型（auth 状态 × 已关闭）
  {
    const auths = [
      null,
      { matrix_token: 'valid', console_session: 'active', controller_token: 'config' },
      { matrix_token: 'invalid', console_session: 'active', controller_token: 'invalid' },
      { matrix_token: 'none', console_session: 'none', controller_token: 'none' },
      { matrix_token: 'none', console_session: 'expired', controller_token: 'env' },
      { matrix_token: 'invalid', console_session: 'expired', controller_token: 'invalid' },
      { matrix_token: 'valid', console_session: 'none', controller_token: 'identity' },
      { matrix_token: 'weird', console_session: 'weird', controller_token: 'weird' }
    ];
    const cases = [];
    for (const a of auths) {
      for (const dismissed of [false, true]) {
        cases.push([a, dismissed]);
      }
    }
    t.eq('home 告警行 old===new（8 鉴权态 × 已关闭/未关闭 = 16 组）',
      cases.map(([a, d]) => oldH.alerts(a, d)), cases.map(([a, d]) => homeText.alertsOf(a, d)));
    t.eq('home 告警模型字段 shape', Object.keys(homeText.alertsOf(auths[4], false)[0]).sort(),
      ['danger', 'dismissible', 'kind', 'msg']);
    t.eq('home 关闭后未登录告警消失', homeText.alertsOf(auths[3], true), []);
    t.eq('home 双向告警顺序（invalid+expired 两条）',
      homeText.alertsOf(auths[5], false).map((a) => a.kind), ['matrix_invalid', 'console_expired']);
  }

  // 鉴权三态文案
  {
    const auths = [
      null,
      { matrix_token: 'valid', console_session: 'active', controller_token: 'config' },
      { matrix_token: 'invalid', console_session: 'expired', controller_token: 'invalid' },
      { matrix_token: 'none', console_session: 'none', controller_token: 'none' },
      { matrix_token: 'valid', console_session: 'none', controller_token: 'env' },
      { matrix_token: 'valid', console_session: 'none', controller_token: 'identity' },
      { matrix_token: 'x', console_session: 'y', controller_token: 'z' }
    ];
    t.eq('home 鉴权三态文案 old===new（7 状态 × 3 行 = 21）',
      auths.map((a) => [oldH.matrixText(a), oldH.consoleText(a), oldH.controllerText(a)]),
      auths.map((a) => [homeText.matrixTextOf(a), homeText.consoleTextOf(a), homeText.controllerTextOf(a)]));
    t.eq('home controllerText 五档映射',
      ['config', 'env', 'identity', 'invalid', 'none'].map((v) =>
        homeText.controllerTextOf({ matrix_token: 'valid', console_session: 'active', controller_token: v })),
      ['T<R:app.string.at_st_config>', 'T<R:app.string.at_st_env>', 'T<R:app.string.at_st_identity>',
        'T<R:app.string.at_st_invalid>', 'T<R:app.string.at_st_none>']);
  }

  // 事件流状态（matrix invalid × 时间窗）
  {
    const elapsed = [-1, 0, 1, 29999, 30000, 30001, 119999, 120000, 200000];
    const cases = [];
    for (const invalid of [false, true]) {
      for (const el of elapsed) {
        cases.push([invalid, el]);
      }
    }
    t.eq('home 事件流状态桶 old===new（invalid × 9 时间窗 = 18 组）',
      cases.map(([inv, el]) => oldH.liveStateOf(inv, 1000, 1000 + el)),
      cases.map(([inv, el]) => homeCore.liveStateOf(inv, 1000, 1000 + el)));
    t.eq('home 状态桶边界（<30s=0 / <2min=1 / 其余=2）',
      elapsed.map((el) => homeCore.liveStateOf(false, 1000, 1000 + el)),
      [0, 0, 0, 0, 1, 1, 1, 2, 2]);
    // 新侧文案 i18n 化（at_home_live_* 3 键，base 值 = 旧字面量逐字，见 17 套件）→
    // old===new 字面量对比改为「state → i18n 键」映射对比（旧字面量仍冻结于 makeOldHome.liveStateText）
    t.eq('home 事件流文案（3 状态）= at_home_live_* 键映射（i18n 化）',
      [0, 1, 2].map((s) => homeText.liveStateTextOf(s)),
      ['T<R:app.string.at_home_live_connected>', 'T<R:app.string.at_home_live_reconnecting>', 'T<R:app.string.at_home_live_disconnected>']);
    t.eq('home 事件流配色 old===new（3 状态）',
      [0, 1, 2].map((s) => oldH.liveStateColor(s)), [0, 1, 2].map((s) => homeText.liveStateColorOf(s)));
  }

  // SGLang 指纹/状态
  {
    const mkRank = (dpRank, running, waiting, tokens, gen) => ({
      dpRank, numRunningReqs: running, numWaitingReqs: waiting, numUsedTokens: tokens,
      poolTotalTokens: 100, tokenUsage: 0, utilization: 0, cacheHitRate: 0, genThroughput: gen,
      maxRunningRequests: 8, memWeightGb: 0, memKvGb: 0, memGraphGb: 0
    });
    const loads = [
      { ok: true, timestamp: 1, accelerator: 'x', numAccelerators: 0, version: 'v', ranks: [] },
      { ok: true, timestamp: 2, accelerator: 'x', numAccelerators: 1, version: 'v', ranks: [mkRank(0, 0, 0, 0, 0)] },
      {
        ok: true, timestamp: 3, accelerator: 'x', numAccelerators: 2, version: 'v',
        ranks: [mkRank(0, 2, 1, 100, 12.5), mkRank(1, 0, 0, 0, 0)]
      }
    ];
    t.eq('home SGLang 帧指纹 old===new（3 负载）',
      loads.map((l) => oldH.sgFingerprint(l)), loads.map((l) => homeCore.sgFingerprintOf(l)));
    const ranks = [mkRank(0, 0, 0, 0, 0), mkRank(1, 0, 2, 0, 0), mkRank(2, 3, 0, 0, 0), mkRank(3, 1, 1, 0, 0), mkRank(4, 2, 0, 0, 0)];
    t.eq('home SGLang 状态桶 old===new（5 rank：空闲/排队/运行）',
      ranks.map((r) => oldH.sgState(r)), ranks.map((r) => homeCore.sgStateOf(r)));
    t.eq('home SGLang 状态文案 old===new', ranks.map((r) => oldH.sgStateText(r)), ranks.map((r) => homeText.sgStateTextOf(r)));
    t.eq('home SGLang 状态色 old===new', ranks.map((r) => oldH.sgStateColor(r)), ranks.map((r) => homeText.sgStateColorOf(r)));
  }

  // 审批行派生 + 严重度色
  {
    const approvals = [
      {
        roomId: 'r1', roomName: 'Ops Room', eventId: 'ev-1', sender: '@alice:ex.org',
        body: 'Severity: CRITICAL\nTool: `shell.exec`\n**Run** rm -rf /tmp/x', ts: 1710000000,
        kind: 'approval', approveCmd: '/approve', denyCmd: '/deny'
      },
      {
        roomId: 'r2', roomName: 'Dev Room', eventId: '', sender: 'bob', body: 'No severity here',
        ts: 1710000123, kind: 'approval', approveCmd: '', denyCmd: ''
      },
      {
        roomId: 'r1', roomName: 'Ops Room', eventId: '', sender: '@carol:ex.org',
        body: 'Severity: low\nTool: read_file\nsummary line', ts: 1710000200,
        kind: 'approval', approveCmd: '', denyCmd: ''
      },
      {
        roomId: 'r3', roomName: '高危房间', eventId: '', sender: '@dave:ex.org',
        body: 'Severity: HIGH\nTool: `danger.tool`\n***bold***   spaces', ts: 1710000300,
        kind: 'approval', approveCmd: '', denyCmd: ''
      }
    ];
    t.eq('home 审批键 old===new', approvals.map((a) => oldH.approvalKey(a)), approvals.map((a) => homeCore.approvalKeyOf(a)));
    t.eq('home 审批标题 old===new（Tool 优先/回退房间名）',
      approvals.map((a) => oldH.approvalTitle(a)), approvals.map((a) => homeCore.approvalTitleOf(a)));
    t.eq('home 审批严重度 old===new', approvals.map((a) => oldH.approvalSeverity(a)), approvals.map((a) => homeCore.approvalSeverityOf(a)));
    t.eq('home 审批摘要 old===new', approvals.map((a) => oldH.approvalSummary(a)), approvals.map((a) => homeCore.approvalSummaryOf(a)));
    t.eq('home 审批 meta old===new', approvals.map((a) => oldH.approvalMeta(a)), approvals.map((a) => homeCore.approvalMetaOf(a)));
    const sevs = ['CRITICAL', 'HIGH', 'LOW', 'MEDIUM', 'critical', 'high', 'low', 'unknown', ''];
    t.eq('home 严重度色 old===new（9 值）', sevs.map((s) => oldH.sevColor(s)), sevs.map((s) => homeText.sevColorOf(s)));
    t.eq('home 审批键回退（空 eventId → roomId-ts）',
      [homeCore.approvalKeyOf(approvals[1]), homeCore.approvalKeyOf(approvals[2])], ['r2-1710000123', 'r1-1710000200']);
  }

  // 快捷入口/页脚/未读入口派生
  {
    const unreads = [0, 1, 7, 99];
    t.eq('home 群聊快捷入口描述 old===new（0/1/7/99）',
      unreads.map((n) => oldH.quickChatDesc(n)), unreads.map((n) => homeText.quickChatDescOf(n)));
    t.eq('home 群聊/通知徽标 old===new',
      [unreads.map((n) => oldH.quickChatBadge(n)), [0, 2, 13].map((n) => oldH.quickInboxBadge(n))],
      [unreads.map((n) => homeText.quickChatBadgeOf(n)), [0, 2, 13].map((n) => homeText.quickInboxBadgeOf(n))]);
    const wfCases = [];
    for (const wfLen of [0, 2, 5]) {
      for (const scanFailed of [false, true]) {
        wfCases.push([wfLen, { scanFailed, failedRooms: 2, totalRooms: 9 }]);
      }
    }
    const wfList = wfCases.map(([n]) => Array.from({ length: n }, (_x, i) => ({ runId: 'w' + i })));
    t.eq('home 工作流页脚文案 old===new（3 长度 × 2 分诊 = 6 组）',
      wfCases.map(([n, tri], i) => oldH.wfFooterText(wfList[i], tri)),
      wfCases.map(([n, tri], i) => homeText.wfFooterTextOf(wfList[i], tri)));
    t.eq('home 工作流页脚色 old===new',
      wfCases.map(([, tri]) => tri.scanFailed ? 'R:app.color.status_warning' : 'R:app.color.text_tertiary'),
      wfCases.map(([, tri]) => homeText.wfFooterColorOf(tri)));
    t.eq('home Worker 页脚文案 old===new（0/1/3）',
      [0, 1, 3].map((n) => oldH.workerFooterText(n)), [0, 1, 3].map((n) => homeText.workerFooterTextOf(n)));
    t.eq('home 未读/待办入口计数 old===new',
      oldH.inboxPendingCount([1, 2, 3], [{}, {}]), homeCore.inboxPendingCountOf([1, 2, 3], [{}, {}]));
    t.eq('home 审批 badge 文本（>0 才出）',
      [homeText.approvalBadgeOf([]), homeText.approvalBadgeOf([1, 2])], ['', '2']);
  }

  // ═══════════════════════ TeamWorkerDetail old-vs-new ═══════════════════════

  const mkInfo = (over) => Object.assign({
    name: 'w1', phase: 'Running', state: 'running', model: 'qwen3-max', modelProvider: 'dashscope',
    runtime: 'qwenpaw', image: 'registry.example:5000/agentteams/worker:v1.2.3',
    containerState: 'running', team: 'TeamA', skills: ['skill-a', 'skill-b'],
    mcpServers: [{ name: 'mcp1', transport: 'stdio', url: 'http://x' }, { name: 'mcp2', transport: 'sse', url: 'http://y' }],
    agentStatus: 'busy', runningTaskCount: 2, lastRunAt: '2026-12-15T10:00:00Z',
    lastFinishAt: '2026-12-15T09:00:00Z', message: '', runtimeDeprecated: false,
    updating: false, retrying: false, containerManaged: true, containerManagedSet: true,
    envEditable: true, envEditableSet: true
  }, over || {});
  const emptyInfo = mkInfo({
    phase: '', state: '', model: '', modelProvider: '', runtime: '', image: '', containerState: '',
    team: '', skills: [], mcpServers: [], agentStatus: '', runningTaskCount: 0, lastRunAt: '', lastFinishAt: '',
    message: '', updating: false, retrying: false, containerManaged: true, containerManagedSet: false,
    envEditable: false, envEditableSet: false
  });
  const infoNoProv = mkInfo({ model: 'm-only', modelProvider: '', image: '' });
  const infoFallback = mkInfo({ team: '', runtime: '' });

  // 头部基础派生与回退链
  {
    const infos = [null, emptyInfo, infoFallback, infoNoProv, mkInfo()];
    const infos2 = infos.concat([mkInfo({ image: 'reg:5000/ns/worker' }), mkInfo({ image: 'worker' }), mkInfo({ image: '' })]);
    t.eq('worker 首字母/相位/团队/模型/运行时/容器态 old===new（5 info × 6 派生）',
      infos.map((i) => [
        oldW.initialOf('w1'), oldW.initialOf(''), oldW.initialOf('alice'),
        oldW.detailPhaseText(i, 'GroupPhase'), oldW.detailTeam(i, 'FallbackTeam'),
        oldW.detailModel(i), oldW.detailRuntime(i, 'fallback-rt'), oldW.detailContainerState(i)
      ]),
      infos.map((i) => [
        workerCore.initialOf('w1'), workerCore.initialOf(''), workerCore.initialOf('alice'),
        workerCore.phaseTextOf(i, 'GroupPhase'), workerCore.teamOf(i, 'FallbackTeam'),
        workerCore.modelOf(i), workerCore.runtimeOf(i, 'fallback-rt'), workerCore.containerStateOf(i)
      ]));
    t.eq('worker 镜像 tag 版本 old===new（8 info：含无 tag/纯仓库/空）',
      infos2.map((i) => oldW.detailAtVersion(i)), infos2.map((i) => workerCore.atVersionOf(i)));
    t.eq('worker 资源面板 runtime 透传 old===new',
      infos.map((i) => oldW.resPanelRuntime(i)), infos.map((i) => workerCore.resPanelRuntimeOf(i)));
  }

  // 状态矛盾/容器态
  {
    const states = ['', 'running', 'ready', 'active', 'failed', 'Running', 'Ready'];
    const cStates = ['', 'running', 'Running', 'restarting', 'exited', 'create_failed'];
    const cases = [];
    for (const st of states) {
      for (const cs of cStates) {
        cases.push(mkInfo({ state: st, containerState: cs }));
      }
    }
    t.eq('worker 状态矛盾 old===new（7 state × 6 containerState = 42 组）',
      cases.map((i) => oldW.detailInconsistent(i)), cases.map((i) => workerCore.inconsistentOf(i)));
    t.eq('worker 矛盾边界（非 running 直判矛盾；running 看 CR state）',
      [
        workerCore.inconsistentOf(mkInfo({ state: 'failed', containerState: 'exited' })),
        workerCore.inconsistentOf(mkInfo({ state: 'failed', containerState: 'running' })),
        workerCore.inconsistentOf(mkInfo({ state: 'active', containerState: 'running' })),
        workerCore.inconsistentOf(mkInfo({ state: '', containerState: '' }))
      ],
      [true, true, false, false]);
  }

  // 心跳 + Skill/MCP 摘要
  {
    const infos = [
      null, emptyInfo,
      mkInfo({ agentStatus: 'idle', runningTaskCount: 0, lastRunAt: '', lastFinishAt: '' }),
      mkInfo({ agentStatus: '', runningTaskCount: 1, lastRunAt: '', lastFinishAt: '' }),
      mkInfo({ agentStatus: '', runningTaskCount: 0, lastRunAt: 't', lastFinishAt: '' }),
      mkInfo({ agentStatus: '', runningTaskCount: 0, lastRunAt: '', lastFinishAt: 't' }),
      mkInfo({ skills: [], mcpServers: [] }),
      mkInfo({ skills: ['only'], mcpServers: [{ name: 'solo', transport: '', url: '' }] })
    ];
    t.eq('worker 心跳可见/字段派生 old===new（8 info）',
      infos.map((i) => [
        oldW.detailHeartbeatVisible(i), oldW.detailAgentStatus(i), oldW.detailRunning(i),
        oldW.detailLastRun(i), oldW.detailLastFinish(i)
      ]),
      infos.map((i) => [
        workerCore.heartbeatVisibleOf(i), workerCore.agentStatusOf(i), workerCore.runningCountOf(i),
        workerCore.lastRunOf(i), workerCore.lastFinishOf(i)
      ]));
    t.eq('worker Skill/MCP 摘要与列表 old===new（8 info）',
      infos.map((i) => [
        oldW.detailSkills(i), oldW.detailSkillsList(i), oldW.detailMcp(i),
        oldW.detailMcpServers(i).map((m) => m.name)
      ]),
      infos.map((i) => [
        workerCore.skillsOf(i), workerCore.skillsListOf(i), workerCore.mcpOf(i),
        workerCore.mcpServersOf(i).map((m) => m.name)
      ]));
    t.eq('worker 心跳可见判据（任一字段非空）',
      [emptyInfo, mkInfo({ agentStatus: 'x' }), mkInfo({ runningTaskCount: 1 }), mkInfo({ lastRunAt: 'a' }), mkInfo({ lastFinishAt: 'b' }), null]
        .map((i) => workerCore.heartbeatVisibleOf(i)),
      [false, true, true, true, true, false]);
  }

  // 生命周期判定
  {
    const phases = ['', 'Running', 'running', 'Ready', 'ready', 'Sleeping', 'Stopped', 'Failed', 'Pending', 'sleeping', 'stopped'];
    t.eq('worker 休眠判定 old===new（11 相位）',
      phases.map((p) => oldW.lifecycleSleeping(p)), phases.map((p) => workerCore.sleepingOf(p)));
    const cStates = ['', 'running', 'Restarting', 'restarting', 'exited', 'create_failed'];
    t.eq('worker 重启中判定 old===new（6 容器态）',
      cStates.map((c) => oldW.detailRestarting(c)), cStates.map((c) => workerCore.restartingOf(c)));
    const ensureCases = [];
    for (const unsupported of [false, true]) {
      for (const p of ['', 'Running', 'running', 'Ready', 'ready', 'Sleeping', 'Stopped', 'Failed', 'Pending']) {
        ensureCases.push([unsupported, p]);
      }
    }
    t.eq('worker 拉起就绪门 old===new（2 × 9 相位 = 18 组）',
      ensureCases.map(([u, p]) => oldW.showEnsureReady(u, p)),
      ensureCases.map(([u, p]) => workerCore.showEnsureReadyOf(u, p)));
    const sigInfos = [
      null, emptyInfo,
      mkInfo({ updating: true }), mkInfo({ retrying: true }), mkInfo({ updating: true, retrying: true }),
      mkInfo({ phase: 'Failed' }), mkInfo({ containerState: 'create_failed' }),
      mkInfo({ containerManaged: false, containerManagedSet: true }),
      mkInfo({ containerManaged: false, containerManagedSet: false }),
      mkInfo({ containerManaged: true, containerManagedSet: true }),
      mkInfo({ updating: true, containerManaged: false, containerManagedSet: true })
    ];
    t.eq('worker 外部托管 old===new（11 info：仅显式 false + set 才判）',
      sigInfos.map((i) => oldW.externalManaged(i)), sigInfos.map((i) => workerCore.externallyManagedOf(i)));
    t.eq('worker 生命周期信号可见性 old===new（11 info）',
      sigInfos.map((i) => oldW.lifecycleSignalVisible(i)), sigInfos.map((i) => workerCore.lifecycleSignalVisibleOf(i)));
    t.eq('worker 外部托管门（containerManaged=false 且 set=true → true；缺省/true → false）',
      [workerCore.externallyManagedOf(mkInfo({ containerManaged: false, containerManagedSet: true })),
        workerCore.externallyManagedOf(mkInfo({ containerManaged: false, containerManagedSet: false })),
        workerCore.externallyManagedOf(mkInfo({ containerManaged: true, containerManagedSet: true })),
        workerCore.externallyManagedOf(null)],
      [true, false, false, false]);
  }

  // 资源卡（32 组合 + 标题反查）
  {
    const combos = [];
    for (const gated of [false, true]) {
      for (const surfaceReady of [false, true]) {
        for (const wfiles of [false, true]) {
          for (const plugins of [false, true]) {
            for (const envHidden of [false, true]) {
              combos.push([gated, surfaceReady, wfiles, plugins, envHidden]);
            }
          }
        }
      }
    }
    const norm = (arr) => arr.map((c) => ({ id: c.id, title: c.title, desc: c.desc }));
    t.eq('worker 资源卡出卡/顺序/文案 old===new（32 组合）',
      combos.map((c) => norm(oldW.resCards(...c))),
      combos.map((c) => norm(workerText.resCardsOf(...c))));
    const ids = ['cfg', 'cli', 'wfiles', 'plugins', 'env', 'llm', 'upgrade', 'res', 'nope', ''];
    t.eq('worker 资源卡标题反查 old===new（10 id × 6 组合）',
      combos.slice(0, 12).map((c) => ids.map((id) => oldW.cardTitleOf(...c, id))),
      combos.slice(0, 12).map((c) => ids.map((id) => workerText.resCardTitleOf(...c, id))));
    t.eq('worker qwenpaw 全开卡序',
      workerText.resCardsOf(false, false, true, true, false).map((c) => c.id),
      ['cfg', 'cli', 'wfiles', 'plugins', 'env', 'llm', 'upgrade', 'res']);
    t.eq('worker 非 qwenpaw 无 surface（仅通用卡）',
      workerText.resCardsOf(true, false, true, true, true).map((c) => c.id), ['cli', 'res']);
    t.eq('worker 非 qwenpaw 有 surface + env 遮蔽',
      workerText.resCardsOf(true, true, true, true, true).map((c) => c.id), ['cfg', 'cli', 'res']);
  }

  // 模型摘要 + 运行时版本行
  {
    const infos = [null, emptyInfo, infoNoProv, mkInfo(), mkInfo({ model: 'm-only', modelProvider: '' })];
    t.eq('worker 模型摘要 old===new（5 info）',
      infos.map((i) => oldW.modelLine(i)), infos.map((i) => workerText.modelLineOf(i)));
    const nv = (runtime, runtimeVersion, runtimeVersionError) => ({ runtime, runtimeVersion, runtimeVersionError });
    const labelOf = (rt) => 'RL:' + rt;
    const cases = [
      [false, null, ''],
      [false, nv('qwenpaw', '2.1.0', ''), 'err'],
      [true, null, ''],
      [true, null, 'boom'],
      [true, null, ''],
      [true, nv('qwenpaw', '2.1.0', ''), ''],
      [true, nv('copaw', '1.0', ''), ''],
      [true, nv('qwenpaw', '', 'runtime error'), ''],
      [true, nv('qwenpaw', '', ''), ''],
      [true, nv('hermes', '', 'fetch failed'), 'boom']
    ];
    t.eq('worker 运行时版本行 old===new（10 组合：L1 门/探测中/成功/失败）',
      cases.map(([l1, v, e]) => oldW.runtimeVersionLine(l1, v, e, labelOf)),
      cases.map(([l1, v, e]) => workerText.runtimeVersionLineOf(l1, v, e, labelOf)));
    t.eq('worker 非 QwenPaw 提示 old===new（2 runtime）',
      ['copaw', 'hermes'].map((rt) => oldW.runtimeNotice(rt)),
      ['copaw', 'hermes'].map((rt) => workerText.runtimeNoticeTextOf(rt)));
  }

  // 检查点派生
  {
    const nodes = Array.from({ length: 7 }, (_x, i) => ({
      ref: 'ref-' + i, kind: ['auto', 'snap', 'safety', 'other'][i % 4],
      query: 'q'.repeat(i === 2 ? 41 : 10), subject: 'subject', timestampMs: i, isHead: i === 0
    }));
    const mkNode = (query, subject) => ({ ref: 'r', kind: 'auto', query, subject, timestampMs: 0, isHead: false });
    const nodeCases = [mkNode('', ''), mkNode('', 'subj'), mkNode('q'.repeat(40), ''), mkNode('q'.repeat(41), ''),
      mkNode('q'.repeat(30), 's' + 'x'.repeat(60)), mkNode('q'.repeat(42), 'ignored')];
    t.eq('worker 检查点标题截断 old===new（6 条）',
      nodeCases.map((n) => oldW.cpSubject(n)), nodeCases.map((n) => workerCore.cpSubjectOf(n)));
    t.eq('worker 检查点前 N 条 old===new（0/1/5/7 条 → 最多 5）',
      [0, 1, 5, 7].map((n) => oldW.topCheckpointNodes(nodes.slice(0, n)).map((x) => x.ref)),
      [0, 1, 5, 7].map((n) => workerCore.topCheckpointNodesOf(nodes.slice(0, n), 5).map((x) => x.ref)));
    const msgs = ['QwenPaw 2.1 required', 'HTTP 404', 'HTTP 500', 'network down', '', 'qwenpaw 2.1 lowercase', 'prefix HTTP 404 suffix'];
    t.eq('worker 检查点错误分档 old===new（7 消息）',
      msgs.map((m) => oldW.cpErrorState(m)), msgs.map((m) => workerCore.cpErrorStateOf(m)));
    const kinds = ['auto', 'snap', 'safety', 'other', '', 'AUTO'];
    t.eq('worker 检查点 kind 标签 old===new（6 kind）',
      kinds.map((k) => oldW.cpKindLabel(k)), kinds.map((k) => workerText.cpKindLabelOf(k)));
    t.eq('worker 错误分档结果（不可用/升级/可读错误）',
      ['QwenPaw 2.1 required', 'HTTP 404', 'HTTP 500'].map((m) => workerCore.cpErrorStateOf(m)),
      ['unavailable', 'upgrade', 'error']);
  }

  // 生命周期/审批错误文案 + loop 预算
  {
    const pullCases = [
      null, emptyInfo,
      mkInfo({ message: 'docker image pull registry.example:5000/agentteams/worker:v1 failed (status 500)' }),
      mkInfo({ message: 'failed to pull image "registry.example/ns/worker:v2"' }),
      mkInfo({ message: 'failed to pull image "registry.example/ns/worker:v2" failed (status 404)' }),
      mkInfo({ message: 'some unrelated message' }),
      mkInfo({ message: 'ImagePullBackOff for something' })
    ];
    t.eq('worker 镜像拉取失败诊断 old===new（7 info）',
      pullCases.map((i) => oldW.lifecyclePullText(i)), pullCases.map((i) => workerText.lifecyclePullTextOf(i)));
    const failTexts = ['', 'externally managed container', 'Externally Managed', '403 forbidden', 'HTTP 409 conflict', 'docker pull failed'];
    t.eq('worker 生命周期动作失败文案 old===new（6 文本）',
      failTexts.map((f) => oldW.lifecycleActionFailText(f)), failTexts.map((f) => workerText.lifecycleActionFailTextOf(f)));
    const loadCases = [];
    for (const st of [0, 401, 403, 404, 500]) {
      for (const gone of [false, true]) {
        loadCases.push([st, gone, `err-${st}-${gone}`]);
      }
    }
    t.eq('worker 审批加载错误提示 old===new（5 status × gone = 10 组）',
      loadCases.map(([st, g, m]) => oldW.approvalLoadNote(st, g, m)),
      loadCases.map(([st, g, m]) => workerText.approvalLoadNoteOf(st, g, m)));
    t.eq('worker 审批设置失败 toast old===new（2 文本）',
      ['boom', ''].map((m) => oldW.approvalSetFailToast(m)),
      ['boom', ''].map((m) => workerText.approvalSetFailToastOf(m)));
    const loopCases = [['', ''], ['running', ''], ['running', 'fast'], ['x', 'y'], ['', 'mode']];
    t.eq('worker loop 预算文案 old===new（5 组合）',
      loopCases.map(([s, m]) => oldW.loopBudgetText(s, m)),
      loopCases.map(([s, m]) => workerCore.loopBudgetOf(s, m)));
  }

  // ═══════════════════════ 结构断言：文件/行数/i18n/无 L3 ═══════════════════════

  const HOME_PAGE = 'components/HomePane.ets';
  const WORKER_PAGE = 'components/team/TeamWorkerDetail.ets';
  const HOME_NEW = [
    'services/home/homeCore.ets', 'services/home/homeText.ets',
    'components/home/HomeHeader.ets', 'components/home/HomeConnectCard.ets',
    'components/home/HomeQuickEntries.ets', 'components/home/HomeStatCards.ets',
    'components/home/HomeApprovalCard.ets', 'components/home/HomeActivityCard.ets',
    'components/home/HomeArtifactsCard.ets', 'components/home/HomeSglangCard.ets',
    'components/home/HomeConnectionGroup.ets'
  ];
  const WORKER_NEW = [
    'services/worker-detail/workerDetailCore.ets', 'services/worker-detail/workerDetailText.ets',
    'components/worker-detail/WorkerDetailHeader.ets', 'components/worker-detail/WorkerDetailModelCard.ets',
    'components/worker-detail/WorkerDetailInfoRows.ets', 'components/worker-detail/WorkerDetailLifecycle.ets',
    'components/worker-detail/WorkerDetailResourceCards.ets', 'components/worker-detail/WorkerDetailSpawns.ets',
    'components/worker-detail/WorkerDetailCheckpoint.ets', 'components/worker-detail/WorkerDetailApproval.ets'
  ];
  const ALL_SPLIT = [HOME_PAGE, WORKER_PAGE].concat(HOME_NEW, WORKER_NEW);
  const hp = src(HOME_PAGE);
  const wp = src(WORKER_PAGE);
  const hpCode = maskComments(hp);
  const wpCode = maskComments(wp);
  const homeAll = [HOME_PAGE].concat(HOME_NEW).map((f) => src(f)).join('\n');
  const workerAll = [WORKER_PAGE].concat(WORKER_NEW).map((f) => src(f)).join('\n');
  const allSplitText = homeAll + '\n' + workerAll;
  const linesOf = (f) => src(f).split('\n').length;

  // 行数
  const hpLines = linesOf(HOME_PAGE);
  const wpLines = linesOf(WORKER_PAGE);
  t.ok(`行数：HomePane=${hpLines} ≤ 1200（基线 1928）`, hpLines <= 1200, String(hpLines));
  t.ok(`行数：TeamWorkerDetail=${wpLines} ≤ 1100（基线 1917）`, wpLines <= 1100, String(wpLines));
  const tooBig = HOME_NEW.concat(WORKER_NEW).map((f) => [f, linesOf(f)]).filter(([, n]) => n > 1000);
  t.eq('抽出单文件均 ≤1000 行', tooBig, []);
  t.eq('HomePane 净减量（1928 → 当前）', hpLines - 1928 < -700, true);
  t.eq('TeamWorkerDetail 净减量（1917 → 当前）', wpLines - 1917 < -800, true);

  // 无 L3
  for (const f of ALL_SPLIT) {
    const text = maskComments(src(f));
    t.eq(`${f} 无 L3 残留`, /(^|[^A-Za-z0-9])L3\b|_l3\b|scopeIsL3|at_home_identity_l3|at_people_level_l3/.test(text), false);
  }
  t.eq('homeCore 级别码仅 l1/l2/none', /'l3'|"l3"/.test(maskComments(src('services/home/homeCore.ets'))), false);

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
  const criticalHomeKeys = [
    'at_home_identity_l1', 'at_home_identity_l2', 'at_home_identity_none', 'at_home_stat_teams',
    'at_home_stat_workflow', 'common_worker', 'at_home_approvals', 'at_home_activity',
    'at_home_artifacts', 'at_home_sg', 'at_home_qc_chat_unread', 'at_home_qc_inbox', 'at_home_matrix_invalid',
    'at_home_console_expired', 'at_home_not_logged', 'at_home_dismiss', 'at_accounts_switch',
    'at_accounts_title', 'at_home_connect_title', 'at_home_go_settings', 'at_wf_event_stream',
    'at_home_disconnect', 'at_home_matrix', 'at_home_console',
    'at_home_controller', 'at_home_approvals_empty', 'at_home_activity_empty', 'at_home_sg_empty',
    'at_home_sg_idle', 'at_home_sg_queued', 'at_home_sg_running', 'at_home_qc_chat', 'at_home_qc_settings'
  ];
  const criticalWorkerKeys = [
    'common_status', 'at_team_subsessions', 'at_team_checkpoint', 'at_team_approval',
    'at_team_worker_runtime', 'at_team_at_version', 'at_team_worker_state', 'at_team_heartbeat_state',
    'at_team_no_mcp', 'at_team_resource_cards', 'at_team_card_cfg_desc', 'at_team_card_wfiles',
    'at_team_card_plugins', 'at_team_card_env', 'at_team_card_llm', 'at_team_card_upgrade',
    'at_team_worker_external_managed', 'at_team_cp_auto_on', 'at_team_cp_fail', 'at_team_worker_updating',
    'at_appr_perm_error', 'at_runtime_only_notice', 'at_team_worker_pull_failed', 'at_team_action_fail',
    'at_team_worker_action_failed', 'at_team_wake', 'at_team_sleep', 'at_team_restart', 'at_team_ensure_ready',
    'at_team_cp_auto', 'at_team_cp_snap', 'at_team_cp_safety', 'at_team_cp_auto_off', 'at_team_cp_empty',
    'common_loading', 'at_team_cp_qwenpaw_only'
  ];
  const missHome = criticalHomeKeys.filter((k) => !homeAll.includes(`app.string.${k}`));
  const missWorker = criticalWorkerKeys.filter((k) => !workerAll.includes(`app.string.${k}`));
  t.eq('HomePane 关键文案键拆分后仍被引用', missHome, []);
  t.eq('TeamWorkerDetail 关键文案键拆分后仍被引用', missWorker, []);
  t.notHas('未新增 i18n 键（无本套件专用键）', baseNames.join(','), 'r2c');

  // ═══════════════════════ 结构断言：HomePane 接线/栅栏 ═══════════════════════

  t.hasAll('HomePane 5 组事件监听 + 5 组退订 + SyncEngine 订阅仍在', hp, [
    'emitter.on(CONN_STORE_EVENT, this.storeListener)', 'emitter.on(ATLIVE_ROOMS_EVENT, this.roomsListener)',
    'emitter.on(ATLIVE_NOTIFY_EVENT, this.notifyListener)', 'emitter.on(ATLIVE_WORKFLOW_EVENT, this.workflowListener)',
    'emitter.on(APP_FOREGROUND_EVENT, this.appFgListener)',
    'emitter.off(CONN_STORE_EVENT, this.storeListener)', 'emitter.off(ATLIVE_ROOMS_EVENT, this.roomsListener)',
    'emitter.off(ATLIVE_NOTIFY_EVENT, this.notifyListener)', 'emitter.off(ATLIVE_WORKFLOW_EVENT, this.workflowListener)',
    'emitter.off(APP_FOREGROUND_EVENT, this.appFgListener)', 'subscribeSync(this.syncFrameListener)',
    'this.lastLiveAt = Date.now()', 'private roomsListener', 'private notifyListener', 'private workflowListener',
    'private storeListener', 'private appFgListener'
  ]);
  t.eq('emitter.on/off 各 5 处', [countOf(hp, 'emitter.on('), countOf(hp, 'emitter.off(')], [5, 5]);

  // wsSetConnection 归属：HomePane 在连接变化时统一调用（2 次，null 对与 conn 对，顺序不变）；全仓唯一调用点
  // 计数走去注释代码（注释里会提到 liveSetConnection(null) 语义）
  const rc = hpCode.slice(hpCode.indexOf('private async refreshConnection'), hpCode.indexOf('private clearAccountScopedState'));
  t.eq('wsSetConnection 在 HomePane 的调用次数 = 2（null / conn）',
    [countOf(hpCode, 'wsSetConnection(null)'), countOf(hpCode, 'wsSetConnection(this.conn)'), countOf(hpCode, 'wsSetConnection(')], [1, 1, 2]);
  t.eq('wsSetConnection 仍在 refreshConnection 内且与 liveSetConnection 成对同序',
    (() => {
      const i1 = rc.indexOf('liveSetConnection(null)');
      const i2 = rc.indexOf('wsSetConnection(null)');
      const i3 = rc.indexOf('liveSetConnection(this.conn)');
      const i4 = rc.indexOf('wsSetConnection(this.conn)');
      return i1 >= 0 && i2 > i1 && i3 > i2 && i4 > i3 && countOf(rc, 'wsSetConnection(') === 2;
    })(), true);
  t.eq('liveSetConnection 调用次数 = 2（去注释）', countOf(hpCode, 'liveSetConnection('), 2);
  const otherWsCallers = [];
  for (const p of walkEts(ETS, [])) {
    const rel = p.slice(ETS.length + 1);
    if (rel.endsWith('AtWorkerSession.ets')) {
      continue;
    }
    if (fsRead(p).includes('wsSetConnection(')) {
      otherWsCallers.push(rel);
    }
  }
  t.eq('wsSetConnection 全仓唯一调用点仍是 HomePane（新模块零调用）', otherWsCallers, [HOME_PAGE]);
  t.eq('新 Home 模块不引用 AtWorkerSession/AtLive（连接归属不分散）',
    /AtWorkerSession|AtLive/.test(maskComments(HOME_NEW.map((f) => src(f)).join('\n'))), false);

  // scope 清理 + 代际门
  t.hasAll('HomePane scope 清理/代际门仍在', hp, [
    'connectionScopeKey(this.conn)', 'this.scopeKey', 'const nextScope: string', 'const scopeChanged: boolean',
    'nextScope !== this.scopeKey', 'this.clearAccountScopedState()', 'this.dataGen++', 'gen !== this.dataGen',
    'private clearAccountScopedState(): void', 'private scopeKey: string', 'private dataGen: number'
  ]);
  t.ok('dataGen 递增 ≥2 处、迟到响应丢弃 ≥6 处',
    countOf(hp, 'this.dataGen++') >= 2 && countOf(hp, 'gen !== this.dataGen') >= 6,
    `${countOf(hp, 'this.dataGen++')}/${countOf(hp, 'gen !== this.dataGen')}`);
  t.hasAll('clearAccountScopedState 全字段清空仍在（旧账号数据不残留）', hp, [
    'this.rooms = [];', 'this.invites = [];', 'this.userId = \'\';', 'this.workflows = [];',
    'this.wfTriage = { scanFailed: false, failedRooms: 0, totalRooms: 0 };', 'this.workerTree = [];',
    'this.treeSource = \'\';', 'this.approvals = [];', 'this.approvalBusy = \'\';', 'this.artifacts = [];',
    'this.artifactsFirstDone = false;', 'this.sg = null;', 'this.sgLocalAt = 0;', 'this.sgLastFp = \'\';',
    'this.sgStable = 0;', 'this.auth = null;', 'this.cfg = null;', 'this.liveState = 0;'
  ]);
  t.hasAll('conn=null 分支清态 + live/ws 复位', hp, [
    'if (this.conn === null) {', 'this.liveState = 0;', 'this.auth = null;', 'this.cfg = null;',
    'this.rooms = [];', 'this.invites = [];', 'this.userId = \'\';', 'this.workflows = [];',
    'this.workerTree = [];', 'this.treeSource = \'\';', 'this.approvals = [];', 'this.artifacts = [];',
    'this.sg = null;', 'liveSetConnection(null);', 'wsSetConnection(null);'
  ]);

  // 账号中心弹窗栅栏恢复进 HomePane——首页身份行「切换」胶囊开账号切换
  // 对话框（AccountCenter 对话框版）；「账号与服务器」行 / 未连接卡仍推 'accounts' 整页；
  // 对话框内「添加账号」先关对话框再推 'accountadd' 整页（先关后推，避免叠层）。
  t.hasAll('HomePane 账号中心弹窗栅栏已恢复（切换 = 对话框；壳内恰 1 窗口级弹窗）', hp, [
    "private accountGate: SheetGate = new SheetGate('home.accounts');",
    'private accountDialogId: number = -1;',
    'private openAccountCenter(): void',
    'private closeAccountCenter(): void',
    'accountSheetBuilder() {',
    'AccountCenter({',
    'onClose: (): void => {',
    'onAddAccount: (): void => {',
    "pushRoute(this.stack, 'accountadd', { stack: this.stack } as StackOnlyParam);"
  ]);
  t.eq('openCustomDialog/closeCustomDialog/SheetGate 在 HomePane 均为 1（壳内唯一窗口级弹窗 = 账号中心对话框）',
    [countOf(hp, 'openCustomDialog('), countOf(hp, 'closeCustomDialog('), countOf(hp, 'new SheetGate')], [1, 1, 1]);
  t.hasAll('身份行 + 切换胶囊 + 账号与服务器入口（头/未连接卡/回调接线）', allSplitText, [
    'at_accounts_switch', 'at_accounts_title', 'HomeHeader({', 'identityText: this.identityText()',
    'onOpenAccount: (): void => {', 'HomeConnectCard({', 'onOpenSettings: (): void => {',
    "openDetail('accounts')", 'openDetail(\'settings\')', 'identityLineOf(this.matrixShort(), this.controllerLevelText(), this.versionName)',
    'at_home_identity_l1', 'at_home_identity_l2'
  ]);
  t.hasAll('身份优先判定仍在壳（scopeIdentityOf/scopeLevelOf → identityLevelCodeOf）', hp, [
    'scopeIdentityOf(this.conn)', 'scopeLevelOf(scopeIdentityOf(this.conn))', 'identityLevelCodeOf(level,',
    'this.cfg !== null && this.cfg.controllerToken.length > 0', 'this.matrixShort().length > 0'
  ]);

  // 轮询/刷新/显示钟
  t.hasAll('HomePane 轮询链仍在（6 路 AtPoller + SGLang 自适应 + 事件流显示钟 + 下拉刷新）', hp, [
    'new AtPoller(', 'AUTH_POLL_MS', 'WORKFLOW_POLL_MS', 'STRUCTURE_POLL_MS', 'APPROVALS_POLL_MS',
    'ARTIFACTS_POLL_MS', 'ROOMS_POLL_MS', 'ARTIFACTS_FIRST_DELAY_MS', 'SG_FAST_MS', 'SG_SLOW_MS',
    'SG_STABLE_THRESHOLD', 'this.scheduleSg(SG_FAST_MS)', 'this.scheduleSg(SG_SLOW_MS)',
    'this.scheduleSg(this.sgStable >= SG_STABLE_THRESHOLD ? SG_SLOW_MS : SG_FAST_MS)',
    'private startAllPollers(): void', 'private stopAllPollers(): void', 'private async pollSg(): Promise<void>',
    'private tickLive(): void', 'private stopLiveClock(): void', 'private clearSgTimer(): void',
    'private async pollRooms()', 'private async fetchAuth()', 'private async refreshCfg()',
    'private async refreshWorkflows()', 'private async refreshStructure()', 'private async refreshApprovals()',
    'private async refreshArtifacts()', 'Refresh({ refreshing: $$this.pullRefreshing })', '.onRefreshing((): void => {',
    'isAppForeground()', 'this.syncLiveCache()', 'this.startAllPollers()', 'this.stopAllPollers()',
    'onActiveChange()', 'private onPageArea', 'areaWidthOf(now, this.pageW)', 'wideClampW(this.pageW)'
  ]);
  t.eq('6 路 AtPoller（auth/workflow/structure/approvals/artifacts/rooms）',
    countOf(hp, 'new AtPoller('), 6);
  t.hasAll('审批动作语义（乐观移除 + 立即单次补拉，不共用通知中心双强刷）', hp, [
    'private async handleApproval(item: RoomApproval, approve: boolean)', 'this.approvalBusy = key;',
    'sendApprovalDecision(this.conn, item.roomId, item.sender,', 'this.approvals = this.approvals.filter(',
    'void this.refreshApprovals();', 'this.approvalBusy = \'\';',
    'private async doDisconnect(): Promise<void>', 'await clearConnection(ctx);'
  ]);
  t.hasAll('新任务/断开/详情跳转编排仍在壳', hp, [
    'private async loadNewTaskTargets()', 'private async openNewTask()', 'private async confirmNewTask(',
    'openDm(c, tg.mxid)', 'NewTaskDialog({', 'requestChatRoom(r.roomId)', 'requestTab(1)',
    'private openDetail(name: string): void', 'swapLayerRoute(this.stack, name, p)', 'pushRoute(this.stack, name, p)',
    'private openDetail', 'inSplit: boolean = false;', 'HomePane'
  ]);

  // 卡片挂载 + 新组件接线
  t.hasAll('HomePane 挂载 9 个分区组件 + 告警 ForEach', hp, [
    'ForEach(alertsOf(this.auth, this.authDismissed), (a: HomeAlert) => {',
    'this.alertRow({ msg: a.msg, danger: a.danger, dismissible: a.dismissible })',
    'HomeHeader({', 'HomeQuickEntries({', 'HomeStatCards({', 'HomeApprovalCard({', 'HomeActivityCard({',
    'HomeArtifactsCard({', 'HomeSglangCard({', 'HomeConnectionGroup({', 'HomeConnectCard({',
    'onOpenRoom: (roomId: string): void => {', 'onDecision: (item: RoomApproval, approve: boolean): void => {',
    'requestInboxOpen()', "pushRoute(this.stack, 'chatsearch', { stack: this.stack } as StackOnlyParam)",
    'if (this.cfg !== null && this.cfg.sglangEnabled) {', 'onOpenAccounts: (): void => {',
    'onDisconnect: (): void => {', 'onOpenWorkflow', 'onOpenTeam', 'onOpenChat'
  ]);
  t.hasAll('新 Home 组件内容接线（卡片/回调/图标/样式要素）', HOME_NEW.map((f) => src(f)).join('\n'), [
    'HomeQuickEntries', 'HomeStatCards', 'HomeApprovalCard', 'HomeActivityCard', 'HomeArtifactsCard',
    'HomeSglangCard', 'HomeConnectionGroup', 'HomeConnectCard', 'HomeHeader',
    'at_home_qc_chat_unread', 'at_home_qc_inbox', 'at_home_sg_throughput', 'at_home_artifact_count',
    'at_home_worker_total', 'at_home_wf_scan_failed', 'at_home_sg_auto', 'at_home_subtitle',
    'at_home_connect_hint', 'at_home_approvals_empty', 'at_home_activity_empty', 'at_home_sg_empty',
    'at_home_approve', 'at_home_deny', 'at_home_go_settings', 'at_accounts_title',
    'at_accounts_switch', 'at_wf_event_stream', 'at_home_disconnect', 'at_home_matrix',
    'at_home_controller', 'at_home_console'
  ]);

  // 单参对象字面量 @Builder 刷新语义（alertRow 留在壳；quickRow/statNum 随卡片迁入组件，同口径）
  t.hasAll('刷新语义：alertRow 单参对象字面量仍在 HomePane', hp, [
    'class AlertRowParam {', 'msg: string = \'\';', 'danger: boolean = false;', 'dismissible: boolean = false;',
    '@Builder\n  alertRow(p: AlertRowParam)', 'this.alertRow({ msg: a.msg, danger: a.danger, dismissible: a.dismissible })'
  ]);
  t.hasAll('quickRow 单参对象字面量迁入 HomeQuickEntries（5 行）', src('components/home/HomeQuickEntries.ets'), [
    'class QuickRowParam {', '@Builder\n  quickRow(p: QuickRowParam)', 'this.quickRow({',
    'onNewTask: () => void', 'onChat: () => void', 'onSearch: () => void', 'onInbox: () => void', 'onSettings: () => void'
  ]);
  t.eq('HomeQuickEntries quickRow 对象字面量调用 = 5', countOf(src('components/home/HomeQuickEntries.ets'), 'this.quickRow({'), 5);
  t.hasAll('statNum 单参对象字面量迁入 HomeStatCards（3 卡 × 3 = 9 列）', src('components/home/HomeStatCards.ets'), [
    'class StatNumParam {', '@Builder\n  statNum(p: StatNumParam)', 'this.statNum({',
    'roomStatOf(this.rooms)', 'topUnreadRoomsOf(this.rooms)', 'workflowStats(this.workflows)',
    'workerStats(this.workerTree)', 'wfFooterTextOf(this.workflows, this.wfTriage)',
    'workerFooterTextOf(this.workerTree.length)'
  ]);
  t.eq('HomeStatCards statNum 对象字面量调用 = 9', countOf(src('components/home/HomeStatCards.ets'), 'this.statNum({'), 9);
  t.eq('HomePane 无 statNum/quickRow 定义（无重复定义）', /@Builder\s+statNum\s*\(|@Builder\s+quickRow\s*\(/.test(maskComments(hp)), false);
  t.eq('HomePane 无 statNum/quickRow 调用（已随卡片迁出）', [hp.includes('this.statNum({'), hp.includes('this.quickRow({')], [false, false]);

  // 旧派生/旧 builder 移出壳（无重复定义）
  const hpOldGone = [
    'function sgFingerprint(', 'private unreadTotal(', 'private highlightTotal(', 'private topUnreadRooms(',
    'private roomsByActivity(', 'private memberName(', 'private latestArtifact(', 'private latestArtifactName(',
    'private latestArtifactSub(', 'private wfStats(', 'private wStats(', 'private inboxPendingCount(',
    'private sgState(', 'private sgStateText(', 'private sgStateColor(', 'private liveStateText(',
    'private liveStateColor(', 'private sevColor(', 'private matrixText(', 'private consoleText(',
    'private controllerText(', 'private statCardTeams(', 'private statCardWorkflow(', 'private statCardWorker(',
    'private approvalCard(', 'private activityCard(', 'private artifactsCard(', 'private sglangCard(',
    'private liveStatusRow(', 'private connectionGroup(', 'private headerBlock(', 'private connectCard(',
    'private sgRankChip('
  ];
  t.eq('HomePane 旧纯派生/旧分区 builder 已移出（无重复定义）',
    hpOldGone.filter((n) => hp.includes(n)), []);
  t.eq('HomePane 仍保留告警行 builder 与薄派生包装', ['@Builder\n  alertRow(p: AlertRowParam)', 'private matrixShort(): string', 'private controllerLevelText(): string', 'private identityText(): string', 'private liveStateOf(now: number): number'].map((s) => hp.includes(s)), [true, true, true, true, true]);

  // ═══════════════════════ 结构断言：TeamWorkerDetail 接线/门/栅栏 ═══════════════════════

  t.hasAll('TeamWorkerDetail workerName @Watch 复位 + 代际门（迟到响应丢弃）仍在', wp, [
    "@Prop @Watch('onWorkerChange') workerName: string = ''", 'private onWorkerChange(): void',
    'this.cpOpen = false;', 'this.cpState = \'\';', 'this.loopState = \'\';', 'this.loopModeName = \'\';',
    'this.surfaceReady = false;', 'this.wfilesSupported = false;', 'this.pluginsSupported = false;',
    'void this.loadDetails();', 'const name: string = this.workerName;',
    'if (this.workerName !== name) {', 'if (this.workerName === name) {'
  ]);
  t.ok('b 代际门：workerName !== name ≥4 处、=== name ≥4 处',
    countOf(wp, 'this.workerName !== name') >= 4 && countOf(wp, 'this.workerName === name') >= 4,
    `${countOf(wp, 'this.workerName !== name')}/${countOf(wp, 'this.workerName === name')}`);
  t.hasAll('c 异步取数/探针/loop/版本/检查点均在壳（代际门后落 @State）', wp, [
    'private async loadDetails(): Promise<void>', 'fetchWorkerApprovalEffective(c, name)',
    'probeWorkspaceFilesSupported(c, name)', 'fetchWorkerPlugins(c, name)', 'fetchRuntimeSurface(c, rt)',
    'isGoneErr(e) ? false : true', 'private async loadLoopStatus(name: string)',
    'fetchWorkerLoopStatus(c, name, `matrix:${w.roomID}`)', 'private async fetchNodeVer(',
    'fetchNodeVersion(c, \'worker\', name, runtime, image, false)', 'private async loadCheckpoint(name: string)',
    'fetchCheckpointGraph(c, name, 100)', 'fetchCheckpointStatus(c, name)', 'this.cpAutoOn = st.autoEnabled;',
    'this.nodeVerErr = e instanceof Error ? e.message : String(e);'
  ]);

  // 在途槽：busy 写路径互斥 + 各动作
  t.hasAll('busy 写路径互斥仍在（审批/生命周期/重启/拉起就绪）', wp, [
    '@State busy: string = \'\';', 'this.busy = \'approval\';', 'this.busy = `lifecycle:${name}`;',
    'this.busy = \'restart\';', 'this.busy = \'ensureReady\';', 'this.busy.length > 0',
    'this.busy = \'\';', 'private async setApproval(level: string): Promise<void>',
    'private async wakeSleep(name: string, action: string): Promise<void>', 'private async doRestart(name: string): Promise<void>',
    'private async ensureReady(name: string): Promise<void>'
  ]);
  t.ok('b busy 置位 4 种 + 清空 ≥4 处', ['this.busy = \'approval\';', 'this.busy = `lifecycle:${name}`;', 'this.busy = \'restart\';', 'this.busy = \'ensureReady\';'].every((s) => wp.includes(s)) && countOf(wp, 'this.busy = \'\';') >= 4, String(countOf(wp, 'this.busy = \'\';')));
  t.hasAll('c 生命周期动作语义（外部托管 409 如实透出/确认框/ensure-ready 双 404 隐藏/onChanged）', wp, [
    'workerExternallyManaged(this.info)', 'if (workerExternallyManaged(this.info)) {',
    'lifecycleActionFailTextOf(r.failText)', 'lifecycleActionFailTextOf(r2.failText)',
    'private confirmRestart(): void', 'this.getUIContext().showAlertDialog({',
    'httpStatusOfText(r.failText) === 404', 'wakeWorker(c, name, \'ensure-ready\')',
    'wakeWorker(c, name, \'ready\')', 'this.ensureReadyUnsupported = true;', 'this.onChanged();',
    'approvalLabel(applied)', 'setWorkerApprovalEffective(c, name, level)', 'approvalSetFailToastOf(err.message)'
  ]);
  t.ok('d 生命周期失败文案统一走服务 helper（7 处）', countOf(wp, 'lifecycleActionFailTextOf(') === 7, String(countOf(wp, 'lifecycleActionFailTextOf(')));

  // 检查点状态 + 错误/空态
  t.hasAll('检查点六态/懒拨号/态迁移仍在（cp* @State + toggle + 错误分档）', wp, [
    '@State cpOpen: boolean = false;', '@State cpState: string = \'\';', '@State cpText: string = \'\';',
    '@State cpNodes: CheckpointNode[] = [];', '@State cpAutoOn: boolean = false;', '@State cpAutoN: number = 0;',
    '@State cpSnapN: number = 0;', '@State cpSafetyN: number = 0;', '@State cpTotalN: number = 0;',
    'private toggleCheckpoint(): void', "if (this.cpState === 'nonsupport') {", 'this.cpOpen = !this.cpOpen;',
    "if (this.cpOpen && this.cpState === '') {", 'void this.loadCheckpoint(this.workerName);',
    'topCheckpointNodesOf(graph.nodes, 5)', 'cpErrorStateOf(msg)', "this.cpState = 'nonsupport';",
    'this.cpState = \'error\';', 'this.cpText = msg;', 'private async loadCheckpoint(name: string): Promise<void>'
  ]);
  t.hasAll('b 审批状态（loading/note/level）与错误文案仍在', wp, [
    '@State approvalLevel: string = \'\';', '@State approvalLoading: boolean = false;', '@State approvalNote: string = \'\';',
    'approvalLoadNoteOf(st, approvalUpstreamGone(err), err.message)', 'this.approvalLoading = true;',
    'this.approvalLoading = false;', 'this.approvalLevel = applied;', 'this.approvalNote = \'\';',
    "this.approvalNote = t($r('app.string.at_appr_perm_error'));"
  ]);
  t.hasAll('c 运行时版本/loop 预算状态与代际守卫仍在', wp, [
    '@State loopState: string = \'\';', '@State loopModeName: string = \'\';', '@State nodeVer: NodeVersion | null = null;',
    '@State nodeVerErr: string = \'\';', '@State surfaceReady: boolean = false;', '@State wfilesSupported: boolean = false;',
    '@State pluginsSupported: boolean = false;', '@State ensureReadyUnsupported: boolean = false;',
    'this.loopState = s.state;', 'this.loopModeName = s.mode !== null ? s.mode.name : \'\';',
    'this.surfaceReady = isGoneErr(e) ? false : true;', 'this.wfilesSupported = ok;', 'this.pluginsSupported = true;'
  ]);

  // 弹窗栅栏（4 张窗口级弹窗）
  t.hasAll('四张窗口级弹窗栅栏仍在（4 SheetGate + openCustomDialog/moduleDialogOptions/closeCustomDialog）', wp, [
    "new SheetGate('team.worker.skills')", "new SheetGate('team.worker.mcp')",
    "new SheetGate('team.worker.res')", "new SheetGate('team.worker.modeledit')",
    'private skillsDialogId: number = -1;', 'private mcpDialogId: number = -1;', 'private resDialogId: number = -1;',
    'private modelEditDialogId: number = -1;', 'openCustomDialog(moduleDialogOptions(',
    'this.skillsGate, false', 'this.mcpGate, false', 'this.resGate, this.pageW >= BP_LG',
    'this.modelEditGate, this.pageW >= BP_LG', 'closeCustomDialog(this.resDialogId)',
    'closeCustomDialog(this.modelEditDialogId)', 'DialogFrame({', 'SheetDiag.log('
  ]);
  t.eq('b openCustomDialog=4、moduleDialogOptions=4、new SheetGate=4、closeCustomDialog=2',
    [countOf(wp, 'openCustomDialog('), countOf(wp, 'moduleDialogOptions('), countOf(wp, 'new SheetGate'), countOf(wp, 'closeCustomDialog(')],
    [4, 4, 4, 2]);
  t.hasAll('c 弹窗关闭方法仍在壳（skills/mcp/res/modeledit）', wp, [
    'private openSkillsSheet(): void', 'private openMcpSheet(): void', 'private openResCard(id: string): void',
    'private closeResCard(): void', 'private openModelEditCard(): void', 'private closeModelEditCard(): void',
    'this.skillsDialogId = id;', 'this.mcpDialogId = id;', 'this.resDialogId = dialogId;', 'this.modelEditDialogId = dialogId;'
  ]);

  // 面板接线
  t.hasAll('既有面板/弹窗组件接线仍在（12 个组件实例化）', wp, [
    'WorkerRcPanel({', 'WorkerSurfaceRcPanel({', 'WorkerLlmTuningPanel({', 'WorkerEnvPanel({',
    'WorkerCodingCliPanel({', 'WorkerWorkspaceFilesPanel({', 'WorkerPluginsPanel({', 'WorkerResourcePanel({',
    'RuntimeUpgradePanel({', 'CodingRunsPanel({', 'RuntimeHandoffCard({', 'ModelEditDialog({',
    'isQwenpawRuntime(this.runtimeNow())', 'resPanelRuntimeOf(this.info)', 'imageOf(this.info)',
    'teamOf(this.info, this.team)', 'skillsListOf(this.info)', 'mcpServersOf(this.info)',
    'resCardTitleOf(runtimeGated(this.runtimeNow()), this.surfaceReady,', 'resSheet()', 'resSheetPanel()',
    'resCardBody()', 'modelEditSheet()', 'skillsSheetContent()', 'mcpSheetContent()',
    'noScroll: this.resCard === \'res\',', 'sheet: true,', 'sheetOnClose: (): void => {',
    'workerName: this.workerName', 'l1: this.l1', 'isDark: this.isDark', 'conn: this.conn'
  ]);
  t.hasAll('b 8 个新分区组件已挂载进页面 build', wp, [
    'WorkerDetailHeader({', 'WorkerDetailModelCard({', 'WorkerDetailInfoRows({', 'WorkerDetailLifecycle({',
    'WorkerDetailResourceCards({', 'WorkerDetailSpawns({', 'WorkerDetailCheckpoint({', 'WorkerDetailApproval({',
    'if (this.l1) {', 'workerFilter: this.workerName', 'WorkerDetailHeader', 'ensureReadyUnsupported: this.ensureReadyUnsupported'
  ]);
  t.hasAll('c 新 worker 组件内容接线（回调/状态/派生）', WORKER_NEW.slice(2).map((f) => src(f)).join('\n'), [
    'runtimeGated', 'runtimeNoticeTextOf', 'initialOf', 'phaseTextOf', 'inconsistentOf', 'atVersionOf',
    'modelLineOf', 'roleText()', 'containerState()', 'heartbeatVisibleOf', 'skillsListOf', 'mcpServersOf',
    'onOpenSkills', 'onOpenMcp', 'lifecycleSignalVisibleOf', 'lifecyclePullTextOf', 'workerLifecycleUpdating',
    'showEnsureReadyOf', 'onLifecycle', 'onRestart', 'onEnsureReady', 'resCardsOf', 'onOpen', 'spawnStatusColor',
    'cpKindLabelOf', 'cpSubjectOf', 'shortTimeOf', 'onToggle', 'approvalChip', 'onPick'
  ]);
  t.eq('d 旧页 lifecycle 组件断言（仅新组件持有：状态/动作 builder）',
    ['detailLifecycleState()', 'detailLifecycle()', 'restartBtn()', 'ensureReadyBtn()', 'lifecycleBtn('].map((s) => src('components/worker-detail/WorkerDetailLifecycle.ets').includes(s)),
    [true, true, true, true, true]);
  t.eq('e 旧页 info 行组件断言（kvRow/kvRowTap/kvInline + 行装配）',
    ['kvRow(', 'kvRowTap(', 'kvInline(', 'mcpSection()', 'at_team_worker_state', 'at_team_heartbeat_state', 'at_team_no_mcp'].map((s) => src('components/worker-detail/WorkerDetailInfoRows.ets').includes(s)),
    [true, true, true, true, true, true, true]);

  // 按值传状态 2 处清除
  t.eq('按值传状态 2 处已清除（壳内无 kvRow 直接传 group/info 状态）',
    /this\.kvRow\([^)]*roleTag\(this\.group|this\.kvRow\([^)]*this\.info\.containerState/.test(wp), false);
  t.eq('b 壳内已无 kvRow 调用/定义与信息行 builder', ['this.kvRow(', 'kvRow(label:', 'kvRowTap(', 'kvInline(', 'detailInfoRows()', 'mcpSection()'].map((s) => wp.includes(s)), [false, false, false, false, false, false]);
  t.hasAll('c 信息行改为组件内方法读取（@Prop 同步 → 重渲 → builder 重新求值）', src('components/worker-detail/WorkerDetailInfoRows.ets'), [
    'this.kvRow(t($r(\'app.string.at_team_role\')), this.roleText())',
    'this.containerState(), this.inconsistent())', 'private roleText(): string', 'private containerState(): string',
    'this.phaseText(), this.inconsistent())', 'this.teamText()', 'this.loopBudget()'
  ]);

  // 旧派生/旧 builder 移出壳（无重复定义）
  const wpOldGone = [
    'private detailPhaseText(', 'private detailInconsistent(', 'private detailTeam(', 'private detailModel(',
    'private detailRuntime(', 'private detailContainerState(', 'private initialOf(', 'private detailModelLine(',
    'private detailAtVersion(', 'private detailRuntimeVersion(', 'private detailHeartbeatVisible(',
    'private detailAgentStatus(', 'private detailRunning(', 'private detailLastRun(', 'private detailLastFinish(',
    'private detailSkills(', 'private detailSkillsList(', 'private detailMcp(', 'private detailMcpServers(',
    'private lifecycleSleeping(', 'private detailRestarting(', 'private showEnsureReady(', 'private externalManaged(',
    'private lifecycleSignalVisible(', 'private lifecyclePullText(', 'private lifecycleActionFailText(',
    'private loopBudgetText(', 'private cpKindLabel(', 'private cpSubject(', 'private resCards(): ResCardDef[]',
    'class ResCardDef', 'private detailHeader()', 'private detailModelCard()', 'private detailInfoRows()',
    'private detailResourceCards()', 'private detailLifecycleState()', 'private detailLifecycle()',
    'private detailSpawns()', 'private detailCheckpoint()', 'private detailApproval()', 'private runtimeNotice()',
    'private spawnNode(', 'private spawnSubline(', 'private approvalChip(', 'private mcpSection()',
    'new ResCardDef('
  ];
  t.eq('TeamWorkerDetail 旧纯派生/旧 builder 已移出（无重复定义）', wpOldGone.filter((n) => wp.includes(n)), []);
  t.hasAll('b TeamWorkerDetail 仍保留薄包装（runtimeNow/toggleCheckpoint/cardTitleOf）+ 8 个弹窗 builder', wp, [
    'private runtimeNow(): string', 'private toggleCheckpoint(): void', 'private cardTitleOf(id: string): string',
    'resCardTitleOf(runtimeGated(this.runtimeNow()), this.surfaceReady,', 'resCardBody()',
    'resSheetPanel()', '@Builder\n  resSheet()', '@Builder\n  skillsSheetContent()', '@Builder\n  mcpSheetContent()',
    '@Builder\n  modelEditSheet()'
  ]);

  // 无控制器 token 门 / 无 L3 / 无凭据泄露 / 无危险 API
  t.eq('新 Worker 模块无 controllerToken/凭据/日志/L3', /controllerToken|matrixToken|adminPassword|password|Authorization|scopeIsL3|=== 3|console\.|hilog/.test(maskComments(WORKER_NEW.map((f) => src(f)).join('\n'))), false);
  t.eq('b TeamWorkerDetail 无 controllerToken/L3 门', /controllerToken|scopeIsL3|=== 3/.test(maskComments(wp)), false);
  t.eq('c 新 Home 模块无凭据/日志/L3', /controllerToken|matrixToken|adminPassword|password|Authorization|scopeIsL3|=== 3|console\.|hilog/.test(maskComments(HOME_NEW.map((f) => src(f)).join('\n'))), false);
  t.eq('d 所有新模块无 any/unknown/ESObject', /\b(any|unknown|ESObject)\b/.test(maskComments(HOME_NEW.concat(WORKER_NEW).map((f) => src(f)).join('\n'))), false);
  t.eq('e 两壳+新模块无 bindSheet/bindContentCover/promptAction.showToast', /bindSheet|bindContentCover|promptAction\.showToast/.test(allSplitText), false);

  // ═══════════════════════ 结构断言：通用（导出唯一/组件生命周期/依赖方向/@Builder 扫描）═══════════════════════

  // 导出名唯一
  const dup = [];
  const defs = {};
  for (const f of HOME_NEW.concat(WORKER_NEW)) {
    const code = maskComments(src(f));
    const re = /export\s+(?:async\s+)?(?:function|class|const|interface)\s+([A-Za-z_$][\w$]*)/g;
    let m;
    while ((m = re.exec(code)) !== null) {
      const name = m[1];
      if (defs[name] && defs[name] !== f) {
        dup.push(`${name}: ${defs[name]} + ${f}`);
      }
      defs[name] = f;
    }
  }
  t.eq('新模块导出名唯一（无重复定义）', dup, []);
  const homeExports = ['sgFingerprintOf', 'matrixShortOf', 'identityLevelCodeOf', 'identityLineOf', 'unreadTotalOf',
    'highlightTotalOf', 'topUnreadRoomsOf', 'roomsByActivityOf', 'memberNameOf', 'latestArtifactOf',
    'inboxPendingCountOf', 'sgStateOf', 'liveStateOf', 'approvalKeyOf', 'approvalTitleOf', 'approvalSeverityOf',
    'approvalSummaryOf', 'approvalMetaOf', 'roomStatOf', 'identityLevelTextOf', 'liveStateTextOf',
    'liveStateColorOf', 'sevColorOf', 'matrixTextOf', 'consoleTextOf', 'controllerTextOf', 'sgStateTextOf',
    'sgStateColorOf', 'wfFooterTextOf', 'wfFooterColorOf', 'workerFooterTextOf', 'quickChatDescOf',
    'quickChatBadgeOf', 'quickInboxBadgeOf', 'latestArtifactNameOf', 'latestArtifactSubOf', 'activityPreviewOf',
    'alertsOf', 'approvalBadgeOf'];
  const workerExports = ['initialOf', 'phaseTextOf', 'inconsistentOf', 'teamOf', 'modelOf', 'runtimeOf',
    'containerStateOf', 'imageOf', 'resPanelRuntimeOf', 'atVersionOf', 'heartbeatVisibleOf', 'agentStatusOf',
    'runningCountOf', 'lastRunOf', 'lastFinishOf', 'skillsOf', 'skillsListOf', 'mcpServersOf', 'mcpOf',
    'sleepingOf', 'restartingOf', 'showEnsureReadyOf', 'externallyManagedOf', 'lifecycleSignalVisibleOf',
    'loopBudgetOf', 'cpSubjectOf', 'topCheckpointNodesOf', 'cpErrorStateOf', 'ResCardDef', 'modelLineOf',
    'runtimeVersionLineOf', 'runtimeNoticeTextOf', 'cpKindLabelOf', 'lifecyclePullTextOf',
    'lifecycleActionFailTextOf', 'approvalLoadNoteOf', 'approvalSetFailToastOf', 'resCardsOf', 'resCardTitleOf'];
  t.eq('新模块导出齐备（Home 39 + Worker 39 个核心导出）',
    [homeExports.filter((n) => !(n in homeCore) && !(n in homeText)), workerExports.filter((n) => !(n in workerCore) && !(n in workerText))],
    [[], []]);
  t.eq('旧纯函数不再由页面定义（Home 旧 helper 全移出）',
    ['unreadTotalOf', 'topUnreadRoomsOf', 'sgFingerprintOf', 'alertsOf'].map((n) => new RegExp(`function\\s+${n}\\s*\\(`).test(hp)), [false, false, false, false]);
  t.eq('旧纯函数不再由页面定义（Worker 旧 helper 全移出）',
    ['inconsistentOf', 'resCardsOf', 'cpErrorStateOf', 'resCardTitleOf'].map((n) => new RegExp(`function\\s+${n}\\s*\\(`).test(wp)), [false, false, false, false]);

  // 每个新 @Component 都有 aboutToAppear 或 @State（Warns 不新增）
  const noLife = [];
  for (const f of HOME_NEW.concat(WORKER_NEW)) {
    const code = maskComments(src(f));
    const structs = [];
    let m;
    const re = /@Component\s+export\s+struct\s+([A-Za-z_$][\w$]*)/g;
    while ((m = re.exec(code)) !== null) {
      structs.push({ name: m[1], at: m.index });
    }
    for (let i = 0; i < structs.length; i++) {
      const end = i + 1 < structs.length ? structs[i + 1].at : code.length;
      const body = code.slice(structs[i].at, end);
      if (!/@State\b/.test(body) && !/aboutToAppear\s*\(/.test(body)) {
        noLife.push(`${f}:${structs[i].name}`);
      }
    }
  }
  t.eq('新 @Component 均有 @State 或 aboutToAppear（Warns 不新增）', noLife, []);
  t.eq('新组件数量（Home 9 + Worker 8）',
    [HOME_NEW.filter((f) => f.startsWith('components/')).length, WORKER_NEW.filter((f) => f.startsWith('components/')).length], [9, 8]);

  // @Builder 按值传状态：0；全仓 JS 扫描口径 ≤58
  const allEts = walkEts(ETS, []).map((p) => [p.slice(ETS.length + 1), readFileSync(p, 'utf8')]);
  const scan = scanBuilderByValue(allEts);
  const batchHits = {};
  for (const f of ALL_SPLIT) {
    if (scan.files[f]) {
      batchHits[f] = scan.files[f];
    }
  }
  t.eq('23 个文件 @Builder 按值传状态 = 0', batchHits, {});
  t.ok(`全仓 @Builder 按值传状态未新增（后 60；本扫描口径当前 ${scan.total} ≤ 58）`, scan.total <= 58, String(scan.total));
  t.eq('旧页 2 处历史命中模式已消失（去注释）',
    ['kvRow(roleTag(this.group.role)', 'kvRow(this.info.containerState'].filter((s) => maskComments(allSplitText).includes(s)), []);

  // 依赖方向
  const depBad = [];
  for (const f of HOME_NEW.concat(WORKER_NEW)) {
    if (!f.startsWith('services/')) {
      continue;
    }
    const imps = src(f).match(/from\s+'([^']+)'/g) || [];
    for (const imp of imps) {
      const p = imp.slice(6, -1);
      if (p.includes('components/') || p.includes('pages/')) {
        depBad.push(`${f} -> ${p}`);
      }
    }
  }
  t.eq('服务层（services/home|worker-detail 新模块）不依赖 components/pages', depBad, []);
  const compDepBad = [];
  for (const f of HOME_NEW.concat(WORKER_NEW)) {
    if (f.startsWith('services/')) {
      continue;
    }
    const imps = src(f).match(/from\s+'([^']+)'/g) || [];
    for (const imp of imps) {
      const p = imp.slice(6, -1);
      if (p.includes('/pages/') || p.startsWith('../pages')) {
        compDepBad.push(`${f} -> ${p}`);
      }
      if (p.includes('HomePane') || p.includes('TeamWorkerDetail')) {
        compDepBad.push(`${f} -> ${p}`);
      }
    }
  }
  t.eq('新组件不依赖 pages，也不反向依赖旧壳（无循环）', compDepBad, []);
  const crossBad = [];
  for (const f of HOME_NEW) {
    if (src(f).includes('worker-detail')) {
      crossBad.push(`${f} -> worker-detail`);
    }
  }
  for (const f of WORKER_NEW) {
    if (src(f).includes('services/home') || src(f).includes('components/home')) {
      crossBad.push(`${f} -> home`);
    }
  }
  t.eq('Home 与 Worker 新模块互不交叉依赖', crossBad, []);

  // 路由/Index 未动 + 旧宿主调用签名不变（只读检查）
  const indexSrc = src('pages/Index.ets');
  t.hasAll('Index 仍以原参数挂载 HomePane（路由/宿主未动）', indexSrc, [
    'HomePane({', 'stack: this.stack,', 'active: this.currentIndex === 0,', 'scroller: this.scrollerHome,', 'inSplit: this.isSplit()'
  ]);
  t.hasAll('TeamWorkerDetail 对外 props 签名不变（3 个宿主调用点零改动）', workerAll, [
    '@Prop @Watch(\'onWorkerChange\') workerName: string = \'\';', '@Prop group: WorkerSpawnGroup = new WorkerSpawnGroup();',
    '@Prop info: WorkerInfo | null = null;', '@Prop team: string = \'\';', '@Prop l1: boolean = false;',
    '@Prop spawns: SpawnNode[] = [];', '@Prop preferCenter: boolean = false;', '@Prop canConfigModel: boolean = false;',
    '@Prop pageW: number = 0;', 'onModelConfig: () => void = (): void => {};', 'conn: AtConnection | null = null;',
    'onChanged: () => void = (): void => {};'
  ]);
}

// 小工具：读文件（避免顶层 fs 名与 lib 冲突）
function fsRead(p) {
  return readFileSync(p, 'utf8');
}
