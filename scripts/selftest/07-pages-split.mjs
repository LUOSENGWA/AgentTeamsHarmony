/*
 * 通知中心 + 个人文件两页行为保持拆分（仓库内耐久不变量；不绑定提交号 / git diff）。
 *
 * 组成：
 *   1) 通知中心 old-vs-new 真执行对照（≥13 组）：旧页纯逻辑在测试内按拆分前方法逐字转写，
 *      新逻辑真实加载 services/notifications/notifCore.ets + notifText.ets 执行，逐组 JSON 全等：
 *      行键 / 缓存 JSON 往返与缺省容忍 / 已读键 / 分类索引 / 弱网标记 / 已答时间 / 工作流状态桶 /
 *      搜索匹配 / 五分区过滤 / 三源待办行模型 / 待办 tally / 文案与配色（时间、邀请 meta、状态副标题、
 *      kind 标签与四件套、聚合卡标题）。
 *   2) 个人文件 old-vs-new 真执行对照（≥13 组）：真实加载 JsonUtil / AtHumanFilesModels /
 *      Breakpoints / LoadState / services/files/humanFilesPageLogic.ets 执行，与旧页方法转写逐组全等：
 *      宽屏门槛 / 内容夹宽 / 列表可用宽 / 选择（判定/切换/剪除/选中条目/字节/目录）/ 批量文件分拣 /
 *      详情反查与占位 / 搜索激活 / 搜索失败分档（404/403/501 不可用 vs 可读错误）/ 列表请求选项 /
 *      视图记忆 / afterMove 目录修正 / 轮询守卫。
 *   3) 结构断言：
 *      - 行数目标（NotificationCenterPage ≤1200；HumanFilesPage ≤1300（软目标 ~1200，理由见 05 文档）；
 *        抽出单文件 ≤1000）；
 *      - 无 L3 残留；i18n 键集守护（base/en 键集相等 + 数量 3508；历史键集 SHA 钉经 I18N_HYGIENE_REMOVED_KEY_NAMES + SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES 还原 + SETTINGS_ACCOUNTS_NEW_KEY_NAMES 排除保持）
 *        + 原始 3149 键集排序键 SHA-256 固化）；
 *        split 文件全部 $r 引用可解析；旧页关键文案键仍被引用；
 *      - scope/代际/在途槽/缓存键仍在（通知：connectionScopeKey/storageAcctOf/scopeKey/loadGen/
 *        resetState/inbox:{acct}/inbox_read:{acct}/syncPendingSources/已读键；文件：getHumanName/
 *        getStorageAcct/FileSyncState.load(human, scope)/hfBindMirrorFor/humanName 属主传参/
 *        reqSeq 在途槽/账号切换清旧态）；
 *      - 弹窗栅栏：通知回答框与文件三弹窗仍由页面 openCustomDialog + moduleDialogOptions 关闭/打开，
 *        无 bindSheet/bindContentCover；文件详情/回收站/同步设置壳走 components/files/HumanFilesDialogs；
 *      - 无重复定义：旧纯函数不再在页面内重定义；split 导出名唯一；文件页不再直接实例化旧 pane；
 *      - @Builder 按值传状态：本两页 + 新目录 0 处；全仓总量不高于基线 63（应下降）；
 *      - 每个新 @Component 要么 @State 要么 aboutToAppear（避免新增 avoid-overusing 告警）；
 *      - 无 any/unknown/ESObject、无 console/hilog、无凭据/token 字样进入本页/新模块；无新增
 *        危险 API（bindSheet/bindContentCover/promptAction.showToast）。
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

// ETS 源码加载器：把 `import { a, b as c } from 'x';` 换成从注入依赖取值，再剥类型后作为 ESM 导入。
// 每条 import 路径对应的真实模块/桩由调用方传入（真实执行新模块；不依赖网络/设备）。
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
  const code = 'const __deps = globalThis.__pagesDeps;\n' + stripTypes(replaceImports(src(rel)));
  globalThis.__pagesDeps = deps;
  try {
    return await writeGenModule(genName, code);
  } finally {
    globalThis.__pagesDeps = undefined;
  }
}

// maskComments 由 lib.mjs 共享（suite-11 修复版语义，
// 含正则字面量识别；本套件原为旧版朴素副本，已换共享版）。

// ── 通知中心：旧页逻辑转写（拆分前 NotificationCenterPage 方法逐字）────────────────

function makeOldNotif(deps) {
  const {
    attentionRowKeyOf, parseAttentionItem, attentionItemToPayload, senderShort,
    getPendingItems, getPendingResolutions, mergePendingSources, pendingTallyOf, t,
    objOf, arrOf, strOf, numOf, boolOf, formatChatTime
  } = deps;
  const CATS = ['all', 'attention', 'appr', 'invites', 'wf', 'mentions'];

  function apprKeyOf(a) {
    return a.eventId.length > 0 ? a.eventId : a.roomId;
  }
  function mentionKeyOf(m) {
    return m.eventId.length > 0 ? m.eventId : `${m.roomId}-${m.ts}`;
  }
  function hhmmOf(ts) {
    const d = new Date(ts);
    const h = d.getHours();
    const m = d.getMinutes();
    return `${h < 10 ? '0' + h : h}:${m < 10 ? '0' + m : m}`;
  }
  function parseInboxCache(raw) {
    if (raw.length === 0) {
      return null;
    }
    let parsed;
    try {
      parsed = JSON.parse(raw);
    } catch (e) {
      return null;
    }
    const rec = objOf(parsed);
    if (rec === null) {
      return null;
    }
    const mentions = [];
    for (const item of arrOf(rec, 'mentions')) {
      const o = objOf(item);
      if (o === null) {
        continue;
      }
      mentions.push({
        roomId: strOf(o, 'roomId', ''), roomName: strOf(o, 'roomName', ''),
        eventId: strOf(o, 'eventId', ''), sender: strOf(o, 'sender', ''),
        body: strOf(o, 'body', ''), ts: numOf(o, 'ts', 0)
      });
    }
    const approvals = [];
    for (const item of arrOf(rec, 'approvals')) {
      const o = objOf(item);
      if (o === null) {
        continue;
      }
      approvals.push({
        roomId: strOf(o, 'roomId', ''), roomName: strOf(o, 'roomName', ''),
        eventId: strOf(o, 'eventId', ''), sender: strOf(o, 'sender', ''),
        body: strOf(o, 'body', ''), ts: numOf(o, 'ts', 0), kind: strOf(o, 'kind', ''),
        approveCmd: strOf(o, 'approveCmd', ''), denyCmd: strOf(o, 'denyCmd', '')
      });
    }
    const workflows = [];
    for (const item of arrOf(rec, 'workflows')) {
      const o = objOf(item);
      if (o === null) {
        continue;
      }
      workflows.push({
        runId: strOf(o, 'runId', ''), title: strOf(o, 'title', ''),
        status: strOf(o, 'status', ''), summary: strOf(o, 'summary', ''),
        roomName: strOf(o, 'roomName', ''), roomId: strOf(o, 'roomId', ''),
        ts: numOf(o, 'ts', 0)
      });
    }
    const attention = [];
    for (const item of arrOf(rec, 'attention')) {
      const o = objOf(item);
      if (o === null) {
        continue;
      }
      attention.push(parseAttentionItem(o));
    }
    return {
      ts: numOf(rec, 'ts', 0), mentions, approvals, workflows, attention,
      attentionDeployed: boolOf(rec, 'attention_deployed', false)
    };
  }
  function buildInboxCachePayload(ts, mentions, approvals, workflows, attention, attentionDeployed) {
    const mArr = mentions.map((m) => ({
      roomId: m.roomId, roomName: m.roomName, eventId: m.eventId,
      sender: m.sender, body: m.body, ts: m.ts
    }));
    const aArr = approvals.map((a) => ({
      roomId: a.roomId, roomName: a.roomName, eventId: a.eventId, sender: a.sender,
      body: a.body, ts: a.ts, kind: a.kind, approveCmd: a.approveCmd, denyCmd: a.denyCmd
    }));
    const wArr = workflows.map((w) => ({
      runId: w.runId, title: w.title, status: w.status, summary: w.summary,
      roomName: w.roomName, roomId: w.roomId, ts: w.ts
    }));
    const atArr = attention.map((it) => attentionItemToPayload(it));
    return JSON.stringify({
      ts, mentions: mArr, approvals: aArr, workflows: wArr,
      attention: atArr, attention_deployed: attentionDeployed
    });
  }
  function parseReadKeys(raw) {
    if (raw.length === 0) {
      return [];
    }
    let parsed;
    try {
      parsed = JSON.parse(raw);
    } catch (e) {
      return [];
    }
    if (!Array.isArray(parsed)) {
      return [];
    }
    const out = [];
    for (const item of parsed) {
      if (typeof item === 'string') {
        out.push(item);
      }
    }
    return out;
  }
  function catIndex(category) {
    const i = CATS.indexOf(category);
    return i >= 0 ? i : 0;
  }
  function topWorkflows() {
    return arguments[0].slice(0, 5);
  }
  function wfStateBucket(st) {
    const s = st.toLowerCase();
    if (s === 'running' || s === 'in_progress' || s === 'in-progress') {
      return 0;
    }
    if (s === 'blocked') {
      return 1;
    }
    if (s === 'completed' || s === 'done') {
      return 2;
    }
    return 3;
  }
  function showCacheStamp(cacheTs, mentionsError, approvalsError, attentionError) {
    return cacheTs > 0 && (mentionsError.length > 0 || approvalsError.length > 0 ||
      attentionError.length > 0);
  }
  function fmtFullTime(iso) {
    if (iso.length === 0) {
      return '';
    }
    const ts = Date.parse(iso);
    if (isNaN(ts)) {
      return iso;
    }
    const d = new Date(ts);
    const p2 = (n) => n < 10 ? `0${n}` : `${n}`;
    return `${d.getFullYear()}-${p2(d.getMonth() + 1)}-${p2(d.getDate())} ` +
      `${p2(d.getHours())}:${p2(d.getMinutes())}:${p2(d.getSeconds())}`;
  }
  function qTrim(query) {
    return query.trim().toLowerCase();
  }
  function matchAny(query, fields) {
    const q = qTrim(query);
    if (q.length === 0) {
      return true;
    }
    for (const f of fields) {
      if (f.length > 0 && f.toLowerCase().indexOf(q) >= 0) {
        return true;
      }
    }
    return false;
  }
  function computePendingRows(attention) {
    const attn = [];
    const ints = [];
    const mts = [];
    for (const p of getPendingItems()) {
      if (p.source === 'attention') {
        attn.push(p);
      } else if (p.source === 'interrupt') {
        ints.push(p);
      } else {
        mts.push(p);
      }
    }
    const merged = mergePendingSources(attn, ints, mts);
    const rows = [];
    for (const p of merged) {
      let found = null;
      if (p.source === 'attention') {
        for (const it of attention) {
          if (attentionRowKeyOf(it) === p.id) {
            found = it;
            break;
          }
        }
      }
      rows.push({ pool: p, attention: found });
    }
    return rows;
  }
  function pendingTallyTotal() {
    return pendingTallyOf(getPendingItems(), getPendingResolutions()).total;
  }
  function pendingRowsVisible(rows, query) {
    const out = [];
    for (const row of rows) {
      const a = row.attention;
      const p = row.pool;
      const fields = a !== null
        ? [a.taskTitle, a.worker, a.taskId, a.question]
        : (p.source === 'room_message'
          ? [p.projectTitle, p.roomId, p.sender, p.question]
          : [p.taskTitle, p.projectTitle, p.projectId, p.question]);
      if (matchAny(query, fields)) {
        out.push(row);
      }
    }
    return out;
  }
  function answeredVisible(records, query) {
    return records.filter((rec) => matchAny(query, [rec.taskId, rec.answer, rec.basis]));
  }
  function invitesVisible(invites, query) {
    return invites.filter((inv) => matchAny(query, [inv.name, inv.roomId]));
  }
  function approvalsVisible(approvals, query) {
    return approvals.filter((a) => matchAny(query, [a.roomName, a.roomId, senderShort(a.sender), a.body]));
  }
  function workflowsVisible(workflows, query) {
    const out = [];
    for (const ev of topWorkflows(workflows)) {
      if (matchAny(query, [ev.title, ev.runId, ev.roomName, ev.summary])) {
        out.push(ev);
      }
    }
    return out;
  }
  function mentionsVisible(mentions, query) {
    return mentions.filter((m) => matchAny(query, [m.roomName, m.roomId, senderShort(m.sender), m.body]));
  }
  function mTime(m) {
    return formatChatTime(m.ts * 1000);
  }
  function aTime(a) {
    return formatChatTime(a.ts * 1000);
  }
  function inviteMeta(inv) {
    const who = inv.inviter.length > 0 ? senderShort(inv.inviter) : '—';
    let s = `${t($r('app.string.at_inbox_inviter'))}${who}`;
    if (inv.inviterTs > 0) {
      s += ` · ${formatChatTime(inv.inviterTs)}`;
    }
    return s;
  }
  function wfStateColor(st) {
    const b = wfStateBucket(st);
    if (b === 0) {
      return $r('app.color.stat_running');
    }
    if (b === 1) {
      return $r('app.color.status_warning');
    }
    if (b === 2) {
      return $r('app.color.status_success');
    }
    return $r('app.color.text_tertiary');
  }
  function wfStateSub(ev) {
    const b = wfStateBucket(ev.status);
    const label = b === 0 ? t($r('app.string.at_home_stat_running'))
      : (b === 1 ? t($r('app.string.at_home_stat_blocked'))
        : (b === 2 ? t($r('app.string.at_home_stat_done')) : ''));
    if (ev.roomName.length === 0) {
      return label;
    }
    return label.length > 0 ? `${ev.roomName} · ${label}` : ev.roomName;
  }
  function historyKindLabelResource(kind) {
    if (kind === 'approval') {
      return $r('app.string.at_notify_attn_kind_approval');
    }
    if (kind === 'escalation') {
      return $r('app.string.at_notify_attn_kind_escalation');
    }
    if (kind === 'decision') {
      return $r('app.string.at_notify_attn_kind_decision');
    }
    return $r('app.string.at_notify_attn_kind_other');
  }
  function historyKindTextColor(kind) {
    if (kind === 'approval') {
      return $r('app.color.tag_orange_text');
    }
    if (kind === 'escalation') {
      return $r('app.color.tag_red_text');
    }
    if (kind === 'decision') {
      return $r('app.color.tag_blue_text');
    }
    return $r('app.color.text_secondary');
  }
  function historyKindBgColor(kind) {
    if (kind === 'approval') {
      return $r('app.color.tag_orange_bg');
    }
    if (kind === 'escalation') {
      return $r('app.color.tag_red_bg');
    }
    if (kind === 'decision') {
      return $r('app.color.tag_blue_bg');
    }
    return $r('app.color.card_bg');
  }
  function historyKindBorderColor(kind) {
    if (kind === 'approval') {
      return $r('app.color.tag_orange_border');
    }
    if (kind === 'escalation') {
      return $r('app.color.tag_red_border');
    }
    if (kind === 'decision') {
      return $r('app.color.tag_blue_border');
    }
    return $r('app.color.line');
  }
  function pendingKindLabelResource(kind) {
    if (kind === 'intervention') {
      return $r('app.string.at_notify_pending_tag_intervention');
    }
    if (kind === 'approval') {
      return $r('app.string.at_notify_attn_kind_approval');
    }
    if (kind === 'interrupt') {
      return $r('app.string.at_notify_pending_tag_interrupt');
    }
    return $r('app.string.at_notify_pending_tag_mention');
  }
  function pendingKindTextColor(kind) {
    if (kind === 'intervention') {
      return $r('app.color.tag_orange_text');
    }
    if (kind === 'approval') {
      return $r('app.color.tag_blue_text');
    }
    if (kind === 'interrupt') {
      return $r('app.color.tag_volcano_text');
    }
    return $r('app.color.tag_purple_text');
  }
  function pendingKindBgColor(kind) {
    if (kind === 'intervention') {
      return $r('app.color.tag_orange_bg');
    }
    if (kind === 'approval') {
      return $r('app.color.tag_blue_bg');
    }
    if (kind === 'interrupt') {
      return $r('app.color.tag_volcano_bg');
    }
    return $r('app.color.tag_purple_bg');
  }
  function pendingKindBorderColor(kind) {
    if (kind === 'intervention') {
      return $r('app.color.tag_orange_border');
    }
    if (kind === 'approval') {
      return $r('app.color.tag_blue_border');
    }
    if (kind === 'interrupt') {
      return $r('app.color.tag_volcano_border');
    }
    return $r('app.color.tag_purple_border');
  }
  function pendingTitleOf(p) {
    if (p.question.length > 0) {
      return p.question;
    }
    if (p.source === 'attention') {
      if (p.taskId.length > 0) {
        return p.taskId;
      }
    } else {
      if (p.projectId.length > 0) {
        return p.projectId;
      }
      if (p.taskId.length > 0) {
        return p.taskId;
      }
    }
    return t($r('app.string.at_notify_pending_item'));
  }
  return {
    apprKeyOf, mentionKeyOf, hhmmOf, parseInboxCache, buildInboxCachePayload, parseReadKeys,
    catIndex, topWorkflows, wfStateBucket, showCacheStamp, fmtFullTime, matchAny,
    computePendingRows, pendingTallyTotal, pendingRowsVisible, answeredVisible, invitesVisible,
    approvalsVisible, workflowsVisible, mentionsVisible, mTime, aTime, inviteMeta, wfStateColor,
    wfStateSub, historyKindLabelResource, historyKindTextColor, historyKindBgColor,
    historyKindBorderColor, pendingKindLabelResource, pendingKindTextColor, pendingKindBgColor,
    pendingKindBorderColor, pendingTitleOf
  };
}

// ── 个人文件：旧页逻辑转写（拆分前 HumanFilesPage 方法逐字）──────────────────────

function makeOldFiles(deps) {
  const { HfError, classifyError, breakpoints } = deps;
  const HF_DETAIL_W = 320;
  const HF_SPLIT_MIN_W = 1320;
  const HF_HPAD = 12;
  function wide(pageW) {
    return pageW >= HF_SPLIT_MIN_W;
  }
  function contentClampW(pageW) {
    return breakpoints.wideDetailClampW(pageW, 0);
  }
  function listW(pageW) {
    const w = pageW > 0 ? pageW : 360;
    const contentW = w >= breakpoints.BP_LG ? Math.min(w, breakpoints.CONTENT_MAX_DETAIL) : w;
    if (wide(pageW)) {
      return contentW - HF_HPAD * 2 - HF_DETAIL_W - 1;
    }
    return contentW - HF_HPAD * 2;
  }
  function isSel(selected, rel) {
    return selected.indexOf(rel) >= 0;
  }
  function toggleSel(selected, rel) {
    if (isSel(selected, rel)) {
      return selected.filter((p) => p !== rel);
    }
    return selected.concat([rel]);
  }
  function pruneSelection(selected, entries) {
    if (selected.length === 0) {
      return selected;
    }
    const keep = [];
    for (const p of selected) {
      for (const e of entries) {
        if (e.rel === p) {
          keep.push(p);
          break;
        }
      }
    }
    return keep.length !== selected.length ? keep : selected;
  }
  function selectedEntries(entries, selected) {
    const out = [];
    for (const e of entries) {
      if (isSel(selected, e.rel)) {
        out.push(e);
      }
    }
    return out;
  }
  function selectedBytes(entries, selected) {
    let n = 0;
    for (const e of selectedEntries(entries, selected)) {
      n += e.size;
    }
    return n;
  }
  function selectedDirs(entries, selected) {
    let n = 0;
    for (const e of selectedEntries(entries, selected)) {
      if (e.isDir) {
        n += 1;
      }
    }
    return n;
  }
  function detailEntry(entries, searchEntries, rel) {
    if (rel.length === 0) {
      return null;
    }
    for (const e of entries) {
      if (e.rel === rel) {
        return e;
      }
    }
    for (const e of searchEntries) {
      if (e.rel === rel) {
        return e;
      }
    }
    return null;
  }
  function paneEntry(detailIsDir, entry) {
    if (detailIsDir) {
      return null;
    }
    return entry;
  }
  function searchActive(term, unavailable) {
    return term.length > 0 && !unavailable;
  }
  function searchFailure(e) {
    const he = e instanceof HfError ? e : null;
    if (he !== null && (he.status === 404 || he.status === 403 || he.status === 501)) {
      return { unavailable: true, detail: '' };
    }
    return { unavailable: false, detail: classifyError(e).detail };
  }
  function listOpts(recursive, cursor) {
    return { recursive, limit: recursive ? 1000 : 0, cursor };
  }
  function viewState(sortKey, asc, lastDir) {
    return { sortKey, asc, lastDir };
  }
  function afterMove(currentDir, oldRel, newRel) {
    if (currentDir === oldRel) {
      return newRel;
    }
    if (currentDir.startsWith(`${oldRel}/`)) {
      return newRel + currentDir.slice(oldRel.length);
    }
    return currentDir;
  }
  function shouldPoll(connected, loadingMore, searchActive, errorText) {
    if (!connected || loadingMore || searchActive) {
      return false;
    }
    return errorText.length === 0;
  }
  function batchDownloadPlan(entries, selected) {
    const picked = selectedEntries(entries, selected);
    const items = picked.filter((e) => !e.isDir);
    const dirs = selectedDirs(entries, selected);
    return { items, dirs };
  }
  function batchDeletePlan(entries, selected) {
    const all = selectedEntries(entries, selected);
    const files = all.filter((e) => !e.isDir);
    const dirs = all.length - files.length;
    return { files, dirs };
  }
  return {
    wide, contentClampW, listW, toggleSel, pruneSelection, selectedEntries, selectedBytes,
    selectedDirs, detailEntry, paneEntry, searchActive, searchFailure, listOpts, viewState,
    afterMove, shouldPoll, batchDownloadPlan, batchDeletePlan
  };
}

// ── 资源引用与 @Builder 扫描 ──────────────────────────────────────────────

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

// ── 主测试体 ──────────────────────────────────────────────────────────────

export async function run(t) {
  globalThis.$r = (k) => 'R:' + String(k);

  // 共享可复跑依赖：JsonUtil 真实执行；AtData / AtAttention 纯函数真实抽取
  const jsonUtil = await loadEts('pages-json-util.mjs', 'services/JsonUtil.ets', {});
  const atDataSrc = src('services/AtData.ets');
  const attSrc = src('services/AtAttention.ets');
  const wfKeysSrc = src('services/workflow/wfKeys.ets');
  const senderShort = makeHolder([], mustFn(atDataSrc, 'senderShort') + '\nreturn senderShort;')();
  const projectKeyOf = makeHolder(['strOf'], mustFn(wfKeysSrc, 'projectKeyOf') + '\nreturn projectKeyOf;')(jsonUtil.strOf);
  const attFns = makeHolder(
    ['strOf', 'numOf', 'boolOf', 'arrOf', 'objOf', 'projectKeyOf'],
    [
      mustFn(attSrc, 'parseOptionArr'),
      mustFn(attSrc, 'parseAttentionItem'),
      mustFn(attSrc, 'attentionKeyOf'),
      mustFn(attSrc, 'attentionRowKeyOf'),
      mustFn(attSrc, 'attentionItemToPayload'),
      'return { parseAttentionItem, attentionItemToPayload, attentionRowKeyOf, attentionKeyOf };'
    ].join('\n')
  )(jsonUtil.strOf, jsonUtil.numOf, jsonUtil.boolOf, jsonUtil.arrOf, jsonUtil.objOf, projectKeyOf);

  // 固定时钟 stub：仅验证「×1000 换算 / 原值透传」映射与旧页一致（避免跨日边界抖动）
  const formatChatTimeStub = (ts) => 'CT@' + ts;
  const tStub = (r) => 'T<' + String(r) + '>';
  const tfStub = (r, ...args) => 'TF<' + String(r) + '|' + args.join(',') + '>';

  // 三源待办池桩（语义同 AtPending：同 id 去重 + attention 规范源吞同 taskId 同 kind 影子 + createdAt 升序）
  let pendingItems = [];
  let pendingResolutions = [];
  const pendingStub = {
    getPendingItems: () => pendingItems,
    getPendingResolutions: () => pendingResolutions,
    mergePendingSources: (attention, interrupt, mention) => {
      const seen = new Set();
      const out = [];
      const pushIfNew = (p) => {
        if (p.id.length === 0 || seen.has(p.id)) {
          return;
        }
        seen.add(p.id);
        out.push(p);
      };
      for (const p of attention) {
        pushIfNew(p);
      }
      const attnByTask = new Map();
      for (const p of attention) {
        if (p.taskId.length > 0) {
          attnByTask.set(p.taskId, p.kind);
        }
      }
      const shadowOfAttention = (p) => p.taskId.length > 0 &&
        (p.kind === 'intervention' || p.kind === 'approval') && attnByTask.get(p.taskId) === p.kind;
      for (const p of interrupt) {
        if (shadowOfAttention(p)) {
          continue;
        }
        pushIfNew(p);
      }
      for (const p of mention) {
        if (shadowOfAttention(p)) {
          continue;
        }
        pushIfNew(p);
      }
      out.sort((a, b) => a.createdAt - b.createdAt);
      return out;
    },
    pendingTallyOf: (items, resolutions) => {
      const resolved = new Set(resolutions.filter((r) => r.status !== 'expired').map((r) => r.id));
      let total = 0;
      const rooms = new Set();
      for (const it of items) {
        if (resolved.has(it.id)) {
          continue;
        }
        if (it.kind === 'mention' && it.roomId.length > 0) {
          if (!rooms.has(it.roomId)) {
            rooms.add(it.roomId);
            total += 1;
          }
        } else {
          total += 1;
        }
      }
      return { total };
    }
  };

  // ── 1) 通知中心 old-vs-new 真执行对照 ──────────────────────────────────

  const notifCore = await loadEts('pages-notif-core.mjs', 'services/notifications/notifCore.ets', {
    '../AtData': {
      senderShort,
      formatChatTime: formatChatTimeStub
    },
    '../AtAttention': attFns,
    '../AtPending': pendingStub,
    '../JsonUtil': jsonUtil
  });
  const notifText = await loadEts('pages-notif-text.mjs', 'services/notifications/notifText.ets', {
    '../I18n': { t: tStub, tf: tfStub },
    '../AtData': {
      formatChatTime: formatChatTimeStub,
      senderShort
    },
    '../AtPending': {},
    './notifCore': notifCore
  });
  const oldN = makeOldNotif({
    ...attFns, senderShort, formatChatTime: formatChatTimeStub, t: tStub,
    ...pendingStub, ...jsonUtil
  });

  const ATT = (over = {}) => ({
    taskId: 't1', taskTitle: 'Rollout check', taskStatus: 'open', kind: 'approval',
    question: 'Approve deploy?', attempt: 1, requestedAt: '2026-12-15T10:00:00Z',
    resolved: false, options: [{ id: 'yes', label: 'Yes' }, { id: 'no', label: 'No' }],
    suggested: 'yes', expiresAt: '2026-12-15T12:00:00Z', projectId: 'p1', worker: 'w1',
    roomId: 'r1', answeredLocally: false, ...over
  });
  const MENTIONS = [
    { roomId: 'r1', roomName: 'Room One', eventId: 'm-e1', sender: '@alice:hs', body: 'hello world', ts: 1000 },
    { roomId: 'r2', roomName: '', eventId: '', sender: 'bob:hs', body: 'ping', ts: 2000 }
  ];
  const APPROVALS = [
    {
      roomId: 'r1', roomName: 'Room One', eventId: 'ap-e1', sender: '@alice:hs',
      body: 'run rm -rf', ts: 3000, kind: 'approval', approveCmd: 'allow', denyCmd: 'deny'
    },
    {
      roomId: 'r2', roomName: '', eventId: '', sender: 'bob:hs', body: 'deploy?',
      ts: 3500, kind: 'approval', approveCmd: 'ok', denyCmd: 'no'
    }
  ];
  const WORKFLOWS = [
    { runId: 'w1', title: 'Flow One', status: 'running', summary: 'steps', roomName: 'Room One', roomId: 'r1', ts: 4000 },
    { runId: 'w2', title: 'Flow Two', status: 'blocked', summary: '', roomName: '', roomId: 'r2', ts: 4100 },
    { runId: 'w3', title: 'Flow Three', status: 'completed', summary: 'done', roomName: 'Room Two', roomId: 'r2', ts: 4200 },
    { runId: 'w4', title: 'Flow Four', status: 'in_progress', summary: '', roomName: 'Room Three', roomId: 'r3', ts: 4300 },
    { runId: 'w5', title: 'Flow Five', status: 'unknown-x', summary: '', roomName: 'Room Four', roomId: 'r4', ts: 4400 },
    { runId: 'w6', title: 'Flow Six', status: 'done', summary: '', roomName: '', roomId: 'r5', ts: 4500 },
    { runId: '', title: '', status: 'blocked', summary: '', roomName: 'Room Six', roomId: 'r6', ts: 4600 }
  ];
  const ATTENTION = [
    ATT(),
    ATT({ taskId: 't2', kind: 'intervention', taskTitle: 'Intervene', question: '', attempt: 2, projectId: 'p2', worker: 'w2', roomId: '' })
  ];
  const ANSWERED = [
    { key: 't1:approval:1', taskId: 't1', kind: 'approval', attempt: 1, answer: 'yes', basis: 'ok', roomId: 'r1', answeredAt: '2026-12-15T10:05:00Z', eventId: 'e1' },
    { key: 't3:decision:1', taskId: 't3', kind: 'decision', attempt: 1, answer: '', basis: '', roomId: '', answeredAt: 'bad-ts', eventId: '' }
  ];
  const INVITES = [
    { roomId: 'r9', name: 'Team Nine', inviter: '@carol:hs', inviterTs: 0 },
    { roomId: 'r8', name: '', inviter: '', inviterTs: 1234 }
  ];
  const PENDING_POOL = () => [
    { id: 't1:approval:1', source: 'attention', kind: 'approval', taskId: 't1', projectId: 'p1', roomId: 'r1', question: 'Approve deploy?', taskTitle: 'Rollout check', projectTitle: 'Proj 1', sender: 'alice', eventId: 'e1', createdAt: 300 },
    { id: 't2:intervention:2', source: 'attention', kind: 'intervention', taskId: 't2', projectId: 'p2', roomId: '', question: '', taskTitle: 'Intervene', projectTitle: 'Proj 2', sender: '', eventId: '', createdAt: 500 },
    { id: 'i1', source: 'interrupt', kind: 'interrupt', taskId: 't9', projectId: 'p9', roomId: 'r9', question: 'stuck', taskTitle: 'T9', projectTitle: 'P9', sender: '', eventId: '', createdAt: 100 },
    { id: 'i1', source: 'interrupt', kind: 'interrupt', taskId: 't8', projectId: 'p8', roomId: 'r8', question: 'dup', taskTitle: 'T8', projectTitle: 'P8', sender: '', eventId: '', createdAt: 150 },
    { id: 'm1', source: 'room_message', kind: 'mention', taskId: '', projectId: '', roomId: 'r3', question: 'hey there', projectTitle: 'Proj 3', sender: 'alice', eventId: 'em1', createdAt: 200 },
    { id: 'm2', source: 'room_message', kind: 'mention', taskId: '', projectId: '', roomId: 'r3', question: '', projectTitle: '', sender: 'bob', eventId: 'em2', createdAt: 250 }
  ];
  pendingItems = PENDING_POOL();
  pendingResolutions = [{ id: 'i1', status: 'sent', actor: '', answer: '', at: 1 }];

  {
    const vecs = [
      { eventId: 'e1', roomId: 'r1' }, { eventId: '', roomId: 'r2' }, { eventId: '', roomId: '' }
    ];
    t.eq('notif 行键 apprKeyOf old===new', vecs.map((v) => oldN.apprKeyOf(v)), vecs.map((v) => notifCore.apprKeyOf(v)));
    t.eq('notif 行键 mentionKeyOf old===new',
      [{ eventId: 'e1', roomId: 'r1', ts: 9 }, { eventId: '', roomId: 'r2', ts: 7 }].map((v) => oldN.mentionKeyOf(v)),
      [{ eventId: 'e1', roomId: 'r1', ts: 9 }, { eventId: '', roomId: 'r2', ts: 7 }].map((v) => notifCore.mentionKeyOf(v)));
  }
  {
    const tsList = [0, 60 * 1000, 9 * 3600 * 1000 + 5 * 60 * 1000];
    t.eq('notif hhmmOf old===new（3 向量）', tsList.map((x) => oldN.hhmmOf(x)), tsList.map((x) => notifCore.hhmmOf(x)));
  }
  {
    const raws = ['', '[]', 'not-json', '{"x":1}', '["a","b",1,null,"c"]', '["r1:approval:1","a:t1:approval:1"]'];
    t.eq('notif parseReadKeys old===new（6 向量）', raws.map((r) => oldN.parseReadKeys(r)), raws.map((r) => notifCore.parseReadKeys(r)));
  }
  {
    const payloadOld = oldN.buildInboxCachePayload(123, MENTIONS, APPROVALS, WORKFLOWS, ATTENTION, true);
    const payloadNew = notifCore.buildInboxCachePayload(123, MENTIONS, APPROVALS, WORKFLOWS, ATTENTION, true);
    t.eq('notif 缓存载荷 build old===new（逐字节）', payloadOld, payloadNew);
    t.eq('notif 缓存 parse old===new（roundtrip）', oldN.parseInboxCache(payloadOld), notifCore.parseInboxCache(payloadNew));
    const oldStyle = JSON.stringify({
      ts: 55,
      mentions: [MENTIONS[0]],
      approvals: [APPROVALS[0]],
      workflows: [WORKFLOWS[0]]
    });
    t.eq('notif 旧缓存缺 attention 字段 old===new（空数组/未部署）', oldN.parseInboxCache(oldStyle), notifCore.parseInboxCache(oldStyle));
    for (const raw of ['', 'null', '[]', '{bad', '{"mentions":[null,{"roomId":"r1"}],"approvals":[1],"workflows":[{"ts":"x"}],"attention":[null],"attention_deployed":true}']) {
      t.eq(`notif 缓存容错 old===new :: ${raw.slice(0, 24)}`, oldN.parseInboxCache(raw), notifCore.parseInboxCache(raw));
    }
  }
  {
    const cats = ['all', 'attention', 'appr', 'invites', 'wf', 'mentions', 'nope', ''];
    t.eq('notif 分类索引 catIndex old===new（8 向量）', cats.map((c) => oldN.catIndex(c)), cats.map((c) => notifCore.catIndexOf(c)));
  }
  {
    const ts = [0, 1, 2, 10];
    const vecs = [];
    for (const cacheTs of ts) {
      for (const mErr of ['', 'e']) {
        for (const aErr of ['', 'e']) {
          for (const atErr of ['', 'e']) {
            vecs.push([cacheTs, mErr, aErr, atErr]);
          }
        }
      }
    }
    t.eq('notif 弱网缓存标记 showCacheStamp old===new（32 向量）',
      vecs.map((v) => oldN.showCacheStamp(...v)), vecs.map((v) => notifCore.showCacheStampOf(...v)));
  }
  {
    const isos = ['', 'bad', '2026-12-15T10:05:00Z', '2026-01-02T03:04:05+08:00', '2026-12-15T10:05:00'];
    t.eq('notif 已答时间 fmtFullTime old===new（5 向量）', isos.map((x) => oldN.fmtFullTime(x)), isos.map((x) => notifCore.fmtFullTimeOf(x)));
  }
  {
    t.eq('notif topWorkflows old===new（0/3/7 条）',
      [[], WORKFLOWS.slice(0, 3), WORKFLOWS].map((w) => oldN.topWorkflows(w)),
      [[], WORKFLOWS.slice(0, 3), WORKFLOWS].map((w) => notifCore.topWorkflowsOf(w)));
    const sts = ['running', 'in_progress', 'in-progress', 'RUNNING', 'blocked', 'BLOCKED', 'completed', 'done', 'failed', ''];
    t.eq('notif wfStateBucket old===new（10 状态）', sts.map((s) => oldN.wfStateBucket(s)), sts.map((s) => notifCore.wfStateBucket(s)));
  }
  {
    const queries = ['', '  ', 'room', 'ALICE', 'deploy', 'zzz'];
    const fields = [['Room One', 'r1', '@alice:hs', 'hello world'], ['', '', '', ''], ['Flow', 'w1', 'Room', 'summary']];
    const oldOut = [];
    const newOut = [];
    for (const q of queries) {
      for (const f of fields) {
        oldOut.push(oldN.matchAny(q, f));
        newOut.push(notifCore.matchAnyOf(q, f));
      }
    }
    t.eq('notif 搜索匹配 matchAny old===new（18 向量）', oldOut, newOut);
  }
  {
    const queries = ['', 'room', 'alice', 'zzz', 'hey'];
    const oldN_ = [], newN_ = [];
    for (const q of queries) {
      oldN_.push({
        answers: oldN.answeredVisible(ANSWERED, q),
        invites: oldN.invitesVisible(INVITES, q),
        approvals: oldN.approvalsVisible(APPROVALS, q),
        workflows: oldN.workflowsVisible(WORKFLOWS, q),
        mentions: oldN.mentionsVisible(MENTIONS, q)
      });
      newN_.push({
        answers: notifCore.answeredVisibleOf(ANSWERED, q),
        invites: notifCore.invitesVisibleOf(INVITES, q),
        approvals: notifCore.approvalsVisibleOf(APPROVALS, q),
        workflows: notifCore.workflowsVisibleOf(WORKFLOWS, q),
        mentions: notifCore.mentionsVisibleOf(MENTIONS, q)
      });
    }
    t.eq('notif 五分区过滤 old===new（5 查询 × 5 分区）', oldN_, newN_);
  }
  {
    const oldRows = oldN.computePendingRows(ATTENTION);
    const newRows = notifCore.computePendingRowsOf(ATTENTION);
    t.eq('notif 三源池行模型 computePendingRows old===new', oldRows.map((r) => ({ id: r.pool.id, src: r.pool.source, a: r.attention !== null ? r.attention.taskId : null })), newRows.map((r) => ({ id: r.pool.id, src: r.pool.source, a: r.attention !== null ? r.attention.taskId : null })));
    t.eq('notif 三源池排序/去重/影子规则（旧页口径）', newRows.map((r) => r.pool.id), ['i1', 'm1', 'm2', 't1:approval:1', 't2:intervention:2']);
    t.eq('notif 待决策计数 tally old===new', oldN.pendingTallyTotal(), notifCore.pendingTallyTotalOf());
    t.eq('notif 待决策计数 = 未解决项（i1 已 sent 剔除 + mention 房间去重）', notifCore.pendingTallyTotalOf(), 3);
    const qs = ['', 'approve', 'hey', 'alice', 'r3', 'zzz'];
    t.eq('notif 待处理行搜索过滤 old===new（6 查询）',
      qs.map((q) => oldN.pendingRowsVisible(oldRows, q).map((r) => r.pool.id)),
      qs.map((q) => notifCore.pendingRowsVisibleOf(newRows, q).map((r) => r.pool.id)));
  }
  {
    // 文案 / 配色（t、tf、$r、formatChatTime 均为固定桩；真实模块执行）
    t.eq('notif 时间映射 mTime/aTime old===new',
      [oldN.mTime(MENTIONS[0]), oldN.aTime(APPROVALS[0])],
      [notifText.mTimeOf(MENTIONS[0]), notifText.aTimeOf(APPROVALS[0])]);
    t.eq('notif 邀请 meta old===new（3 向量）',
      INVITES.concat([{ roomId: 'r7', name: 'x', inviter: 'dave:hs', inviterTs: 99 }]).map((i) => oldN.inviteMeta(i)),
      INVITES.concat([{ roomId: 'r7', name: 'x', inviter: 'dave:hs', inviterTs: 99 }]).map((i) => notifText.inviteMetaOf(i)));
    t.eq('notif 工作流状态色/副标题 old===new（7 事件）',
      WORKFLOWS.map((ev) => ({ c: oldN.wfStateColor(ev.status), s: oldN.wfStateSub(ev) })),
      WORKFLOWS.map((ev) => ({ c: notifText.wfStateColorOf(ev.status), s: notifText.wfStateSubOf(ev) })));
    const kinds = ['approval', 'escalation', 'decision', 'other', ''];
    t.eq('notif 已答 kind 标签+四件套 old===new（5 kind）',
      kinds.map((k) => [oldN.historyKindLabelResource(k), oldN.historyKindTextColor(k), oldN.historyKindBgColor(k), oldN.historyKindBorderColor(k)]),
      kinds.map((k) => [notifText.historyKindLabelResource(k), notifText.historyKindTextColor(k), notifText.historyKindBgColor(k), notifText.historyKindBorderColor(k)]));
    const pkinds = ['intervention', 'approval', 'interrupt', 'mention', ''];
    t.eq('notif 待处理 kind 标签+四件套 old===new（5 kind）',
      pkinds.map((k) => [oldN.pendingKindLabelResource(k), oldN.pendingKindTextColor(k), oldN.pendingKindBgColor(k), oldN.pendingKindBorderColor(k)]),
      pkinds.map((k) => [notifText.pendingKindLabelResource(k), notifText.pendingKindTextColor(k), notifText.pendingKindBgColor(k), notifText.pendingKindBorderColor(k)]));
    const titles = [
      { question: 'Q?', source: 'attention', taskId: 't1', projectId: 'p1' },
      { question: '', source: 'attention', taskId: 't1', projectId: 'p1' },
      { question: '', source: 'attention', taskId: '', projectId: 'p1' },
      { question: '', source: 'interrupt', taskId: 't2', projectId: 'p2' },
      { question: '', source: 'interrupt', taskId: 't2', projectId: '' },
      { question: '', source: 'room_message', taskId: '', projectId: '' }
    ];
    t.eq('notif 聚合卡标题 pendingTitleOf old===new（6 向量）',
      titles.map((p) => oldN.pendingTitleOf(p)), titles.map((p) => notifText.pendingTitleOf(p)));
  }

  // ── 2) 个人文件 old-vs-new 真执行对照 ──────────────────────────────────

  const breakpoints = await loadEts('pages-breakpoints.mjs', 'theme/Breakpoints.ets', {});
  const i18nStub = {
    t: (r) => 'T<' + String(r) + '>',
    tf: (r, ...args) => 'TF<' + String(r) + '|' + args.join(',') + '>'
  };
  const models = await loadEts('pages-hf-models.mjs', 'services/AtHumanFilesModels.ets', {
    './JsonUtil': jsonUtil
  });
  const loadState = await loadEts('pages-load-state.mjs', 'services/LoadState.ets', {
    './I18n': i18nStub
  });
  const fileLogic = await loadEts('pages-files-logic.mjs', 'services/files/humanFilesPageLogic.ets', {
    '../AtHumanFilesModels': models,
    '../LoadState': loadState,
    '../../theme/Breakpoints': breakpoints
  });
  const oldF = makeOldFiles({ HfError: models.HfError, classifyError: loadState.classifyError, breakpoints });

  const E = (name, rel, isDir, size = 0) => new models.HfEntry(name, rel, isDir, size, '2026-12-15T00:00:00Z', '');
  const ENTRIES = [
    E('a.txt', 'a.txt', false, 10),
    E('docs', 'docs', true, 0),
    E('b.md', 'b.md', false, 20),
    E('docs/x.txt', 'docs/x.txt', false, 5)
  ];
  const SEARCH_ENTRIES = [E('z.txt', 'z.txt', false, 7), E('docs/y.txt', 'docs/y.txt', false, 3)];

  {
    const widths = [0, 320, 599, 600, 699, 700, 839, 840, 1200, 1319, 1320, 1440, 2000];
    t.eq('files 宽屏门槛 wide old===new（13 宽度）', widths.map((w) => oldF.wide(w)), widths.map((w) => fileLogic.hfWideOf(w)));
    t.eq('files 内容夹宽 contentClampW old===new（13 宽度）',
      widths.map((w) => oldF.contentClampW(w)), widths.map((w) => fileLogic.hfContentClampWOf(w)));
    t.eq('files 列表可用宽 listW old===new（13 宽度）', widths.map((w) => oldF.listW(w)), widths.map((w) => fileLogic.hfListWOf(w)));
    t.eq('files 宽屏列表区口径（1320 → 1200-24-320-1=855）', fileLogic.hfListWOf(1320), 855);
    t.eq('files 窄屏列表区口径（600 → 600-24=576）', fileLogic.hfListWOf(600), 576);
  }
  {
    const selSets = [[], ['a.txt'], ['docs'], ['a.txt', 'b.md'], ['docs', 'docs/x.txt'], ['ghost.txt'], ['a.txt', 'ghost.txt', 'docs']];
    for (const sel of selSets) {
      t.eq(`files 选择派生 old===new :: [${sel.join(',')}]`, {
        toggleA: oldF.toggleSel(sel, 'a.txt'),
        toggleDocs: oldF.toggleSel(sel, 'docs'),
        toggleGhost: oldF.toggleSel(sel, 'ghost.txt'),
        pruned: oldF.pruneSelection(sel, ENTRIES),
        entries: oldF.selectedEntries(ENTRIES, sel).map((e) => e.rel),
        bytes: oldF.selectedBytes(ENTRIES, sel),
        dirs: oldF.selectedDirs(ENTRIES, sel),
        dl: {
          items: oldF.batchDownloadPlan(ENTRIES, sel).items.map((e) => e.rel),
          dirs: oldF.batchDownloadPlan(ENTRIES, sel).dirs
        },
        del: {
          files: oldF.batchDeletePlan(ENTRIES, sel).files.map((e) => e.rel),
          dirs: oldF.batchDeletePlan(ENTRIES, sel).dirs
        }
      }, {
        toggleA: fileLogic.hfToggleSelectedOf(sel, 'a.txt'),
        toggleDocs: fileLogic.hfToggleSelectedOf(sel, 'docs'),
        toggleGhost: fileLogic.hfToggleSelectedOf(sel, 'ghost.txt'),
        pruned: fileLogic.hfPrunedSelectedOf(sel, ENTRIES),
        entries: fileLogic.hfSelectedEntriesOf(ENTRIES, sel).map((e) => e.rel),
        bytes: fileLogic.hfSelectedBytesOf(fileLogic.hfSelectedEntriesOf(ENTRIES, sel)),
        dirs: fileLogic.hfSelectedDirsOf(fileLogic.hfSelectedEntriesOf(ENTRIES, sel)),
        dl: {
          items: fileLogic.hfBatchFilesOf(fileLogic.hfSelectedEntriesOf(ENTRIES, sel)).map((e) => e.rel),
          dirs: fileLogic.hfSelectedDirsOf(fileLogic.hfSelectedEntriesOf(ENTRIES, sel))
        },
        del: {
          files: fileLogic.hfBatchFilesOf(fileLogic.hfSelectedEntriesOf(ENTRIES, sel)).map((e) => e.rel),
          dirs: fileLogic.hfSelectedEntriesOf(ENTRIES, sel).length -
            fileLogic.hfBatchFilesOf(fileLogic.hfSelectedEntriesOf(ENTRIES, sel)).length
        }
      });
    }
  }
  {
    const cases = [
      ['', false], ['a.txt', false], ['docs', false], ['docs/x.txt', false],
      ['docs', true], ['z.txt', false], ['docs/y.txt', false], ['nope', false]
    ];
    t.eq('files 详情反查/占位 old===new（8 向量）',
      cases.map(([rel, isDir]) => {
        const e = oldF.detailEntry(ENTRIES, SEARCH_ENTRIES, rel);
        const p = oldF.paneEntry(isDir, e);
        return { rel: e !== null ? e.rel : null, pane: p !== null ? p.rel : null };
      }),
      cases.map(([rel, isDir]) => {
        const e = fileLogic.hfDetailEntryOf(ENTRIES, SEARCH_ENTRIES, rel);
        const p = fileLogic.hfPaneEntryOf(isDir, e);
        return { rel: e !== null ? e.rel : null, pane: p !== null ? p.rel : null };
      }));
  }
  {
    const combos = [['', false], ['', true], ['x', false], ['x', true]];
    t.eq('files 搜索激活判据 old===new（4 向量）',
      combos.map(([term, un]) => oldF.searchActive(term, un)),
      combos.map(([term, un]) => fileLogic.hfSearchActiveOf(term, un)));
  }
  {
    const errs = [
      new models.HfError(404, 'not found', ''),
      new models.HfError(403, 'forbidden', ''),
      new models.HfError(501, 'not implemented', ''),
      new models.HfError(409, 'conflict', ''),
      new models.HfError(500, 'server error', ''),
      new Error('network down'),
      new Error('timeout'),
      new Error('cancelled')
    ];
    t.eq('files 搜索失败分档 old===new（8 错误）',
      errs.map((e) => oldF.searchFailure(e)),
      errs.map((e) => {
        const f = fileLogic.hfSearchFailureOf(e);
        return { unavailable: f.unavailable, detail: f.detail };
      }));
    t.eq('files 404/403/501 → 不可用（不报错）',
      errs.slice(0, 3).map((e) => fileLogic.hfSearchFailureOf(e).unavailable), [true, true, true]);
    t.eq('files 409/500/网络错误 → 可读错误',
      errs.slice(3).map((e) => fileLogic.hfSearchFailureOf(e).unavailable), [false, false, false, false, false]);
  }
  {
    const cases = [[false, ''], [false, 'c1'], [true, ''], [true, 'c2']];
    t.eq('files 列表请求选项 old===new（4 组合）',
      cases.map(([r, c]) => oldF.listOpts(r, c)),
      cases.map(([r, c]) => {
        const o = fileLogic.hfListOptsOf(r, c);
        return { recursive: o.recursive, limit: o.limit, cursor: o.cursor };
      }));
    const vcases = [['name', true, ''], ['size', false, 'docs'], ['time', true, 'a/b']];
    t.eq('files 视图记忆 old===new（3 组合）',
      vcases.map(([k, a, d]) => oldF.viewState(k, a, d)),
      vcases.map(([k, a, d]) => {
        const v = fileLogic.hfViewStateOf(k, a, d);
        return { sortKey: v.sortKey, asc: v.asc, lastDir: v.lastDir };
      }));
  }
  {
    const cases = [
      ['', '', 'root'], ['a', 'a', 'b'], ['a/x', 'a', 'b'], ['a/x/y', 'a', 'b'],
      ['a', 'a/x', 'b'], ['c', 'a', 'b'], ['docs', 'docs', 'notes'], ['ab', 'a', 'b']
    ];
    t.eq('files afterMove 目录修正 old===new（8 向量）',
      cases.map(([cur, oldRel, newRel]) => oldF.afterMove(cur, oldRel, newRel)),
      cases.map(([cur, oldRel, newRel]) => fileLogic.hfAfterMoveDirOf(cur, oldRel, newRel)));
  }
  {
    const combos = [];
    for (const connected of [true, false]) {
      for (const loadingMore of [true, false]) {
        for (const searching of [true, false]) {
          for (const err of ['', 'boom']) {
            combos.push([connected, loadingMore, searching, err]);
          }
        }
      }
    }
    t.eq('files 轮询守卫 old===new（16 向量）',
      combos.map((c) => oldF.shouldPoll(...c)),
      combos.map((c) => fileLogic.hfShouldPollOf(...c)));
  }

  // ── 3) 结构断言 ────────────────────────────────────────────────────────

  const NOTIF_PAGE = 'pages/NotificationCenterPage.ets';
  const HF_PAGE = 'pages/HumanFilesPage.ets';
  const NOTIF_NEW = [
    'services/notifications/notifCore.ets',
    'services/notifications/notifText.ets',
    'components/notifications/NotifAtoms.ets',
    'components/notifications/NotifAnswerDialog.ets',
    'components/notifications/NotifAttentionSection.ets',
    'components/notifications/NotifChrome.ets',
    'components/notifications/NotifFeed.ets',
    'components/notifications/NotifListSections.ets'
  ];
  const HF_NEW = [
    'services/files/humanFilesMirror.ets',
    'services/files/humanFilesPageLogic.ets',
    'components/files/HumanFilesBars.ets',
    'components/files/HumanFilesChrome.ets',
    'components/files/HumanFilesContentArea.ets',
    'components/files/HumanFilesDialogs.ets',
    'components/files/HumanFilesSearchCtl.ets'
  ];
  const ALL_SPLIT = [NOTIF_PAGE, HF_PAGE].concat(NOTIF_NEW, HF_NEW);
  const notifPage = src(NOTIF_PAGE);
  const hfPage = src(HF_PAGE);
  const notifAll = [NOTIF_PAGE].concat(NOTIF_NEW).map((f) => src(f)).join('\n');
  const hfAll = [HF_PAGE].concat(HF_NEW).map((f) => src(f)).join('\n');
  const allSplitText = notifAll + '\n' + hfAll;
  const linesOf = (f) => src(f).split('\n').length;

  // 3.1 行数目标
  const nLines = linesOf(NOTIF_PAGE);
  const hLines = linesOf(HF_PAGE);
  t.ok(`行数：NotificationCenterPage=${nLines} ≤ 1200`, nLines <= 1200, String(nLines));
  t.ok(`行数：HumanFilesPage=${hLines} ≤ 1300（软目标 ~1200；留 53 @State + 六态/轮询 + 弹窗打开约束）`, hLines <= 1300, String(hLines));
  const big = NOTIF_NEW.concat(HF_NEW).map((f) => [f, linesOf(f)]).filter(([, n]) => n > 1000);
  t.eq('抽出单文件均 ≤1000 行', big, []);
  t.eq('Notification 拆分净减量（2488 → 当前）', nLines - 2488 < -1000, true);
  t.eq('HumanFiles 拆分净减量（2021 → 当前）', hLines - 2021 < -600, true);

  // 3.2 无 L3
  for (const f of ALL_SPLIT) {
    const text = maskComments(src(f));
    t.eq(`${f} 无 L3 残留`, /(^|[^A-Za-z0-9])L3\b|_l3\b|scopeIsL3|at_people_level_l3|at_home_identity_l3/.test(text), false);
  }

  // 3.3 i18n 键集未变 + 引用可解析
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
   // 原始键集钉还原用 39 键子集（61 被删键中 22 个属安全/账密代，原始键集不含）
  const preCliHash = crypto.createHash('sha256').update([...baseNames.filter((n) => !CLI_NEW_KEY_RE.test(n) && !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort().join('\n')).digest('hex');
  t.eq('i18n: base/en 键集一致', [...enNames].sort(), baseNames);
   t.eq('i18n: 键数 = 3508（终态）', baseNames.length, 3508);
   t.eq('i18n: 原始键集（3149 键）SHA-256 = 基线（历史键集不变；被删键经 lib.mjs I18N_HYGIENE_REMOVED_KEY_NAMES 还原后再排序）', preCliHash,
    '6aae30cba2042a5f2f0412339051330e211cb6f62dbd49412a59ceb98a696205');
   t.eq('i18n: CLI 新增键数 = 258', baseNames.filter((n) => CLI_NEW_KEY_RE.test(n)).length, 258);
   t.eq('i18n: 安全/账密新增键数 = 94（被删 22 代键（19 at_gate_err_*/at_gate_shape_* + 3 at_impex_gate_*），新增 3 at_impex_* 键被正则计入；排除残留文本 at_impex_* 2 键）',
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
  const criticalKeys = [
    'at_notify_attn_title', 'at_notify_attn_hint', 'at_notify_attn_answer', 'at_notify_attn_answered',
    'at_notify_attn_kind_approval', 'at_notify_pending_tag_intervention', 'at_inbox_appr_title',
    'at_inbox_invites', 'at_home_stat_workflow', 'at_inbox_mentions', 'at_inbox_unconnected_title',
    'common_all', 'at_notify_seg_mentions', 'at_notify_search_ph', 'at_notify_cached',
    'at_files_search_results', 'at_files_undo_msg', 'at_files_detail_title', 'at_files_empty',
    'at_files_search_unavailable_title', 'at_files_upload', 'at_settings_no_conn', 'at_files_clear'
  ];
  const missingKeys = criticalKeys.filter((k) => !notifAll.includes(`app.string.${k}`) && !hfAll.includes(`app.string.${k}`));
  t.eq('旧页关键文案键在拆分后仍被引用', missingKeys, []);
  t.notHas('未新增 i18n 键（string.json 无 r2b 专用键）', baseNames.join(','), 'r2b');

  // 3.4 通知中心 /代际/在途/作用域/弹窗栅栏
  t.hasAll('通知壳：scopeKey/loadGen/连接作用域/账号作用域键仍在', notifPage, [
    'connectionScopeKey(this.conn)', 'this.scopeKey', 'nextScope !== this.scopeKey',
    'const scopeChanged: boolean', 'this.loadGen++', 'gen !== this.loadGen', 'storageAcctOf(c)',
    '`inbox:${acct}`', '`inbox_read:${acct}`', 'resetState(): void', 'resetState()'
  ]);
  t.ok('通知壳：代际门 ≥3 处', countOf(notifPage, 'gen !== this.loadGen') >= 3 && countOf(notifPage, 'gen === this.loadGen') >= 3,
    `${countOf(notifPage, 'gen !== this.loadGen')}/${countOf(notifPage, 'gen === this.loadGen')}`);
  t.hasAll('通知壳：scope 变化清空旧账号数据（resetState 全字段）', notifPage, [
    'this.mentions = [];', 'this.approvals = [];', 'this.workflows = [];', 'this.invites = [];',
    'this.attention = [];', 'this.answeredRecords = [];', 'this.pendingRows = [];', 'this.cacheTs = 0;',
    'this.readKeys = [];', 'this.answerItem = null;'
  ]);
  t.hasAll('通知壳：三源待办池/已读/操作键/深链仍在', notifPage, [
    'syncPendingSources(conn)', 'computePendingRowsOf(this.attention)', 'markRead(key: string)',
    'this.readKeys.concat([key])', 'apprKeyOf(item)', 'mentionKeyOf(m)',
    '`a:${attentionRowKeyOf(it)}`', '`w:${ev.runId}`', '`i:${inv.roomId}`',
    'requestChatRoom(', 'requestWfProject(', 'requestTab(', 'focusTaskId', 'consumeFocus()'
  ]);
  t.hasAll('通知壳：弹窗栅栏（answerGate/moduleDialogOptions/open/close）仍在页面', notifPage, [
    "new SheetGate('notify.attn-answer')", 'moduleDialogOptions(', 'openCustomDialog(', 'closeCustomDialog(',
    'NotifAnswerDialog({', 'answerSheetBuilder()', 'pageW >= BP_LG'
  ]);
  t.hasAll('通知壳：Feed/Chrome/Answer 挂载 + readKeys 传入', notifPage, [
    'NotifFeed({', 'NotifTopBar({', 'NotifFilterStrip({', 'NotifTitleBar()', 'NotifUnconnectedCard({',
    'readKeys: this.readKeys', 'category: this.category', 'query: this.query'
  ]);
  t.hasAll('通知服务：缓存解析/读取键/三源/过滤/文案分档齐备', notifAll, [
    'export function parseInboxCache(', 'export function buildInboxCachePayload(', 'export function parseReadKeys(',
    'export function computePendingRowsOf(', 'export function pendingRowsVisibleOf(',
    'export function pendingTallyTotalOf(', 'export function showCacheStampOf(', 'export function wfStateBucket(',
    'export function pendingTitleOf(', 'getPendingItems', 'mergePendingSources', 'pendingTallyOf'
  ]);
  t.notHas('通知壳：旧纯函数不再在页面重定义（无重复实现）', notifPage,
    'function parseInboxCache(');
  for (const oldFn of ['apprKeyOf', 'mentionKeyOf', 'hhmmOf', 'wfStateBucket', 'pendingTitleOf', 'fmtFullTimeOf', 'inviteMeta', 'showCacheStamp']) {
    const def = new RegExp(`function\\s+${oldFn}\\s*\\(`).test(notifPage);
    t.eq(`通知壳不再内联定义 ${oldFn}`, def, false);
  }
  t.eq('通知：旧 @Builder 展示方法已移出页面', ['topBar()', 'approvalRow(', 'attentionSection()', 'answerSheetContent()', 'unconnectedCard()', 'inviteRow(', 'mentionRow(', 'taskProgressRow(', 'allSections()', 'categoryList()'].map((n) => notifPage.includes(n)), [false, false, false, false, false, false, false, false, false, false]);
  t.eq('通知：新模块无凭据/日志字样（脱敏）', /controllerToken|matrixToken|adminPassword|password|Authorization|console\.|hilog/.test(maskComments(notifAll)), false);
  t.eq('通知：新模块无 bindSheet/bindContentCover/promptAction.showToast', /bindSheet|bindContentCover|promptAction\.showToast/.test(notifAll), false);
  t.eq('通知：新模块无 any/unknown/ESObject', /\b(any|unknown|ESObject)\b/.test(maskComments(notifAll)), false);

  // 3.5 文件页 /属主/镜像/在途槽/弹窗栅栏
  t.hasAll('文件壳：切号/属主/作用域/镜像重绑仍在（scope）', hfAll, [
    'getHumanName()', 'nextName !== this.humanName', 'this.humanName = nextName',
    'this.entries = [];', 'this.searchEntries = [];', 'this.trashCount = 0;', 'this.quota = null;',
    'this.selected = [];', 'this.currentDir = \'\';', 'this.detailRel = \'\';', 'this.multiSelect = false;',
    'this.trashOpen = false;', 'hfBindMirrorFor(ctx, this.humanName)', 'hfBindMirrorFor(ctx, nextName)',
    'getStorageAcct()', 'FileSyncState.load(humanName, scope)', 'live.user === humanName',
    'live.scope === scope', 'fsStateSet(fs)', 'applyMirrorRoot(fs.useUserDir)', 'fsToggleEnabled(ctx, fs.enabled)'
  ]);
  t.hasAll('文件壳：属主 humanName 传入所有文件接口（数据层属主校验前提）', hfPage, [
    'hfListFiles(c, this.humanName, dir, hfListOptsOf(this.recursive, \'\'))',
    'hfListFiles(c, this.humanName, dir, hfListOptsOf(this.recursive, \'\'))',
    'hfListTrash(c, this.humanName)', 'hfGetQuota(c, this.humanName)',
    'hfRestoreTrash(c, this.humanName, id, false)',
    'host.getHuman = (): string => this.humanName;',
    'host.targetLabel = (): string => hfTargetDirLabel(this.currentDir, t($r(\'app.string.at_files_my_files\')));',
    'hfTrashBagOf(this.isDark, this.humanName, this.conn'
  ]);
  t.ok('文件壳：在途槽 reqSeq（加载/加载更多/取消/过期丢弃）仍在', countOf(hfPage, '++this.reqSeq') >= 2 && countOf(hfPage, 'seq !== this.reqSeq') >= 2 && hfPage.includes('this.reqSeq += 1'), 'reqSeq');
  t.hasAll('文件搜索：搜索序号门/防抖/失败分档在 HumanFilesSearchCtl', src('components/files/HumanFilesSearchCtl.ets'), [
    'HF_SEARCH_DEBOUNCE_MS', 'clearTimeout(this.timer)', '++this.seq', 'seq !== this.seq',
    'hfSearchFailureOf(e)', '!r.paginated', 'HF_SEARCH_FETCH_LIMIT', 'classifyError(e as Object).detail'
  ]);
  t.hasAll('文件壳：弹窗打开仍在页面（openCustomDialog/moduleDialogOptions/三个 gate）', hfPage, [
    "new SheetGate('hf.detail')", "new SheetGate('hf.trash')", "new SheetGate('hf.syncSettings')",
    'moduleDialogOptions(this.gateDetail', 'moduleDialogOptions(this.gateTrash', 'moduleDialogOptions(this.gateSyncSettings',
    'openCustomDialog(', 'closeCustomDialog(', 'detailSheet(bag: HfDetailBag)',
    'trashSheet(bag: HfTrashBag)', 'syncSettingsSheet(bag: HfSyncSettingsBag)'
  ]);
  t.hasAll('文件壳：Chrome/ContentArea/Dialogs 挂载 + 弹窗壳走新组件', hfAll, [
    'HumanFilesChrome({', 'HumanFilesContentArea({', 'HumanFilesNoConnBlock()',
    'HumanFilesDetailDialog({ bag: bag })', 'HumanFilesTrashDialog({ bag: bag })',
    'HumanFilesSyncSettingsDialog({ bag: bag })', 'hfDetailBagOf(', 'hfTrashBagOf(', 'hfSyncSettingsBagOf('
  ]);
  t.eq('文件壳：不再直接实例化旧 pane/工具条（已由 Chrome/ContentArea 承接）',
    ['HumanFilesToolbar({', 'HumanFilesUploadQueue({', 'HumanFilesBreadcrumbs({', 'HumanFilesBatchBar({',
      'HumanFilesListPane({', 'HumanFilesGridPane({', 'HumanFilesTreePane({', 'HumanFilesSearchResults({',
      'HumanFilesSplitPane({', 'HumanFilesDetailPane({', 'HumanFilesTrashPanel({', 'HumanFilesSyncSettingsSheet({'
    ].map((n) => hfPage.includes(n)), [false, false, false, false, false, false, false, false, false, false, false, false]);
  t.hasAll('文件：旧展示/弹窗 @Builder 已移入新组件', hfAll, [
    'detailBody()', 'detailActions()', 'HumanFilesOpProgressBar', 'HumanFilesSearchHeader',
    'HumanFilesUndoBar', 'listArea()', 'detailPane()'
  ]);
  t.eq('文件壳：旧纯函数不再在页面重定义（选择/宽屏/详情反查/搜索失败）',
    ['function hfWideOf(', 'function hfListWOf(', 'function hfToggleSelectedOf(', 'function hfDetailEntryOf(',
      'function hfSearchFailureOf(', 'function hfShouldPollOf('].map((n) => hfPage.includes(n)),
    [false, false, false, false, false, false]);
  t.eq('文件页：旧 @Builder 方法体已全部移出（页面仅留薄弹窗壳/标题栏）',
    ['detailBody(', 'detailActions(', 'undoBar()', 'opProgressBar()', 'searchHeader()', 'listArea()',
      'contentArea()', 'HumanFilesTrashPanel({', 'HumanFilesDetailPane({'].map((n) => hfPage.includes(n)),
    [false, false, false, false, false, false, false, false, false]);
  t.eq('文件：新模块无凭据/token/日志字样（脱敏）', /controllerToken|matrixToken|adminPassword|password|Authorization|console\.|hilog/.test(maskComments(hfAll)), false);
  t.eq('文件：新模块无 getUserId 存储键误用/无 bindSheet/bindContentCover/showToast 旧调用', /getUserId\(|bindSheet|bindContentCover|promptAction\.showToast/.test(maskComments(hfAll)), false);
  t.eq('文件：新模块无 any/unknown/ESObject', /\b(any|unknown|ESObject)\b/.test(maskComments(hfAll)), false);
  t.hasAll('文件弹窗壳：详情动作走 ops、回收站/同步透传 humanName/conn/onCount', src('components/files/HumanFilesDialogs.ets'), [
    'bag.ops.previewEntry(e)', 'bag.ops.downloadEntry(e)', 'bag.ops.overwriteUpload(e)',
    'bag.ops.deleteEntry(e)', 'bag.ops.onFileTap(e)', "bag.ops.openRename(e, 'rename')",
    "bag.ops.openRename(e, 'move')", 'humanName: this.bag.humanName', 'conn: this.bag.conn',
    'onCount: (n: number): void =>', 'this.bag.onClose()'
  ]);

  // 3.6 循环依赖方向：服务层不得依赖 components/pages；组件不得依赖 pages
  const depBad = [];
  for (const f of NOTIF_NEW.concat(HF_NEW)) {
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
  t.eq('服务层（services/notifications|files 新模块）不依赖 components/pages', depBad, []);
  const pageDepBad = [];
  for (const f of NOTIF_NEW.concat(HF_NEW)) {
    if (f.startsWith('pages/')) {
      continue;
    }
    const imps = src(f).match(/from\s+'([^']+)'/g) || [];
    for (const imp of imps) {
      const p = imp.slice(6, -1);
      if (p.includes('/pages/') || p.startsWith('../pages')) {
        pageDepBad.push(`${f} -> ${p}`);
      }
    }
  }
  t.eq('新拆组件/服务不反向依赖 pages', pageDepBad, []);

  // 3.7 @Builder 按值传状态（新文件 0；全仓不高于基线 63）
  const allEts = walkEts(ETS, []).map((p) => [p.slice(ETS.length + 1), readFileSync(p, 'utf8')]);
  const scan = scanBuilderByValue(allEts);
  const splitHits = {};
  for (const f of ALL_SPLIT) {
    if (scan.files[f]) {
      splitHits[f] = scan.files[f];
    }
  }
  t.eq('本两页 + 新文件 @Builder 按值传状态 = 0（旧页 9 处已消除）', splitHits, {});
  // 旧页 9 处已全部消除（python 扫描器复跑：63 → 54；
  // 本 JS 扫描器口径略宽（多 6 处既有命中），拆分前同口径约 69 → 当前 60，同样净减 9）
  t.ok(`全仓 @Builder 按值传状态未新增（基线 63；本扫描口径当前 ${scan.total}，应 ≤63）`, scan.total <= 63, String(scan.total));
  const notifNewHits = {};
  for (const f of NOTIF_NEW) {
    if (scan.files[f]) {
      notifNewHits[f] = scan.files[f];
    }
  }
  t.eq('通知新模块无按值传状态', notifNewHits, {});
  const hfNewHits = {};
  for (const f of HF_NEW) {
    if (scan.files[f]) {
      hfNewHits[f] = scan.files[f];
    }
  }
  t.eq('文件新模块无按值传状态', hfNewHits, {});

  // 3.8 所有新 @Component：有 @State 或 aboutToAppear（避免 avoid-overusing 新告警）
  const noLife = [];
  for (const f of NOTIF_NEW.concat(HF_NEW)) {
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

  // 3.9 模块导出不重复（同名导出函数/类在各新模块只定义一次）
  const dup = [];
  const defs = {};
  for (const f of NOTIF_NEW.concat(HF_NEW)) {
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

  // 3.10 范围纪律（页面保持路由入口与标题栏）
  t.hasAll('路由入口/标题栏/转场仍在两页', notifPage + hfPage, [
    'export function NotificationCenterPageBuilder', 'export function HumanFilesPageBuilder',
    'HdsNavDestination()', 'slideCoverTransition', 'popSelfOnBack', 'customTitleBar()'
  ]);
  t.hasAll('文件标题栏走 HumanFilesTitleBar；通知标题栏走 NotifTitleBar', hfPage + notifPage, [
    'HumanFilesTitleBar({ isDark: this.isDark })', 'NotifTitleBar()'
  ]);
}
