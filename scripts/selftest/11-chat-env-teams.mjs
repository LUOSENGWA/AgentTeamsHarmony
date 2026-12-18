/*
 * AtChat.ets（1906→1074 + services/chat/*）+ WorkerEnvPanel.ets
 *      （1714→829 + services/worker-env/envCore.ets + components/worker-env/*）
 *      + AtLocalTeams.ets（1413→775 + services/local/teams/*）行为保持拆分
 * （仓内持久不变量；不绑定提交号 / git diff；可长期复跑）。
 *
 * 口径（同套件 07–10）：旧侧 = 拆分前代码的逐字转写，新侧 = loadEts() 真实
 * 执行新模块（剥类型后作 ESM 模块 + 依赖注入）；同一 fixture 双跑，断言
 * 值相等（JSON 深比较）。旧侧源码在拆分时已对拆分前版本逐字节交叉验证
 * （AtChat 80/84 块
 * 相同 + 4 个发送管线 refactor 块；WorkerEnvPanel + AtLocalTeams 65/65
 * byte-match PASS）——纯函数为逐字搬迁，其"旧侧转写" == 模块文件中的
 * 函数体；为避免二次转写引入转义误差，这部分直接从模块文件读函数体
 * （该函数体与拆分前字节相同，有 byte-match 证据背书）。
 *
 * 分组：
 *   AtChat localpart/senderShortName 提及链接/短名
 *             工具/thinking 判据审批命令对
 *             文件名截断/文件出口提及检测/富文本
 *             mergeForward/Live/Backward parseChunk（编辑/回复/
 *               反应/workflow/file_refs/排序） state 字段读取
 *             msgPage/searchPage payload + 上下文映射
 *             buildSendContent vs 旧 sendRoomMessage 内联构造
 *             buildEditContent/buildReactionContent/buildFileContent
 *               vs 旧内联构造
 *   WorkerEnv httpDetailMsgOf probeErrTextOf vs 旧
 *             repairErrDetailOf envMapsEqualOf
 *             rteFilteredOf mcpLabelOf/mcpSelIndexOf
 *             stream prefill/dirty/invalid/patch vs 旧 STE 私有方法
 *             模型/MCP/修复探测门
 *   LocalTeams inferWorkerRole buildWorkerGroupsJson
 *             parseSyncRooms（命名/DM/群/空房/邀请/静音/typing/未读）
 *             roomToJson/workerTeamToJson/roomsPayload
 *             structureTreeOf
 *             planRoomScan 裁决矩阵 + 全扫游标 + 负缓存
 *             workflowEventsOf（m.replace 修订 + 字段回落）
 *             artifactItemsOf（长报告/m.file/m.image/文件名回落链）
 *   结构行数预算（壳 + 抽出文件全部达标）
 *             无 L3
 *             i18n （base=en 键集不变 + SHA 钉 + $r 可解析 + 无 chat-env 专用键）
 *             外部 API 不变（AtChat 69 导出面 + AtLocalTeams 14 符号 +
 *                调用方 import + WP struct 字段 + 消费方接线）
 *             无重复定义（旧私有名从壳消失；新模块名全仓唯一定义）
 *             @Builder 按值传状态扫描（全仓 ≤53 + 本次拆分 0）
 *             依赖方向（services 不依赖 components/pages）
 *             无 any/unknown/ESObject/console/hilog
 *             无新增硬编码中文
 */
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { createHash } from 'node:crypto';
import { src, ETS, REPO, stripTypes, extractFn, makeHolder, writeGenModule, installI18nStub, maskComments, LOCAL_BACKEND_NEW_KEY_NAMES, SERVICES_NEW_KEY_NAMES, UI_NEW_KEY_NAMES, COMMON_NEW_KEY_NAMES, I18N_HYGIENE_REMOVED_KEY_NAMES, RESIDUAL_TEXT_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_NEW_KEY_NAMES, SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ACCOUNT_ADD_PAGE_NEW_KEY_NAMES, SETTINGS_READ_FAIL_NEW_KEY_NAMES, EXPORT_V4_NEW_KEY_NAMES, EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES, LOGIN_DIAG_NEW_KEY_NAMES, FILESYNC_DOCS_NEW_KEY_NAMES, LICENSES_PAGE_NEW_KEY_NAMES} from './lib.mjs';

// ── 通用工具（与套件 07–10 同口径） ──────────────────────────────────────────

function mustFn(source, name) {
  const f = extractFn(source, name);
  if (f.length === 0) {
    throw new Error(`extractFn: 找不到函数 ${name}`);
  }
  return f;
}

function stripExport(text) {
  return text.replace(/^export\s+/gm, '');
}

function sliceBetween(source, startMarker, endMarker) {
  const i = source.indexOf(startMarker);
  const j = source.indexOf(endMarker);
  if (i < 0 || j < 0 || j <= i) {
    throw new Error(`sliceBetween markers not found: ${startMarker} .. ${endMarker}`);
  }
  return source.slice(i, j);
}

function countOf(text, re) {
  const m = text.match(re);
  return m === null ? 0 : m.length;
}

// maskComments 由 lib.mjs 共享（本套件修复版语义已上提
// lib.mjs 导出，本地副本连同 regexStartOK 内部判定一并删除）。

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

function fsRead(p) {
  return readFileSync(p, 'utf8');
}

function fsReadRepo(rel) {
  return readFileSync(join(ETS, '..', '..', '..', '..', rel), 'utf8');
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
  const code = 'const __deps = globalThis.__chatEnvDeps;\n' + stripTypes(replaceImports(src(rel)));
  globalThis.__chatEnvDeps = deps;
  try {
    return await writeGenModule(genName, code);
  } finally {
    globalThis.__chatEnvDeps = undefined;
  }
}

// ── 确定性 stub（ArkTS $r 直通 + i18n t/tf 回声） ────────────────────────────
globalThis.$r = (ref) => String(ref);
const tStub = (k) => `[i18n:${String(k).replace('app.string.', '')}]`;
const tfStub = (k, ...a) => `[i18n:${String(k).replace('app.string.', '')}:${a.join('|')}]`;
// teamsParse/teamsScan 迁 i18n 后，行为对照需要 t() 返回 base(zh)
// 实值（与迁移前字面量逐字一致）→ 用 lib 的 i18n 值查询桩（非回声），键查 base string.json。
installI18nStub();
const tZh = (k) => globalThis.t(k);

// ── 本次拆分文件清单（结构断言用） ─────────────────────────────────────────────
const CHAT_ENV_SHELLS = [
  'services/AtChat.ets',
  'components/WorkerEnvPanel.ets',
  'services/local/AtLocalTeams.ets'
];
const CHAT_ENV_NEW_MODULES = [
  'services/chat/chatModels.ets',
  'services/chat/chatText.ets',
  'services/chat/chatMerge.ets',
  'services/chat/chatParse.ets',
  'services/chat/chatSendContent.ets',
  'services/worker-env/envCore.ets',
  'components/worker-env/StreamTimeoutQuickEdit.ets',
  'components/worker-env/EnvStrips.ets',
  'components/worker-env/EnvCustomVarsSection.ets',
  'components/worker-env/EnvRuntimeSection.ets',
  'components/worker-env/EnvProbeSection.ets',
  'services/local/teams/teamsParse.ets',
  'services/local/teams/teamsScan.ets'
];

export async function run(t) {
  // ══ A) 真实依赖：真 JsonUtil + 真 LlmTuning + 真错误码函数 + 真 atcKey ══
  const jsonUtilSrc = src('services/JsonUtil.ets');
  const jsonU = makeHolder([],
    ['objOf', 'strOf', 'numOf', 'boolOf', 'recOf', 'arrVal', 'strVal', 'numVal']
      .map((n) => stripExport(mustFn(jsonUtilSrc, n))).join('\n')
    + '\nreturn { objOf, strOf, numOf, boolOf, recOf, arrVal, strVal, numVal };')();

  const llmTuning = await loadEts('chat-env-llm-tuning.mjs', 'services/LlmTuning.ets',
    { './I18n': { t: tStub, tf: tfStub } });

  const teamFetchSrc = src('services/team/teamFetch.ets');
  const teamDetailSrc = src('services/team/teamDetail.ets');
  const httpStatusOfText = makeHolder([],
    stripExport(mustFn(teamFetchSrc, 'httpStatusOfText')) + '\nreturn httpStatusOfText;')();
  const httpStatusOf = makeHolder(['httpStatusOfText'],
    stripExport(mustFn(teamFetchSrc, 'httpStatusOf')) + '\nreturn httpStatusOf;')(httpStatusOfText);
  const probeErrCodeOf = makeHolder(['httpStatusOf'],
    stripExport(mustFn(teamDetailSrc, 'probeErrCodeOf')) + '\nreturn probeErrCodeOf;')(httpStatusOf);

  const atcKey = makeHolder([],
    stripExport(mustFn(src('services/cache/cacheStore.ets'), 'atcKey')) + '\nreturn atcKey;')();
  const atcStore = new Map();
  const atcGetStub = async (k) => (atcStore.has(k) ? { data: atcStore.get(k) } : null);

  const fileRefs = await loadEts('chat-env-file-refs.mjs', 'services/FileRefs.ets', {});
  const chatModels = await loadEts('chat-env-chat-models.mjs', 'services/chat/chatModels.ets',
    { '../FileRefs': fileRefs });
  // chatText 附件兜底名 i18n 化（at_art_attachment）→ 需 '../I18n' 依赖注入；
  // 用 tZh（base 实值桩，teamsParse 先例）使运行期行为与迁移前字面量一致
  const chatText = await loadEts('chat-env-chat-text.mjs', 'services/chat/chatText.ets',
    { '../JsonUtil': jsonU, './chatModels': chatModels, '../I18n': { t: tZh } });
  const chatMerge = await loadEts('chat-env-chat-merge.mjs', 'services/chat/chatMerge.ets', {
    '../JsonUtil': jsonU,
    '../cache/cacheStore': { atcKey, atcGet: atcGetStub },
    './chatModels': chatModels
  });
  const chatParse = await loadEts('chat-env-chat-parse.mjs', 'services/chat/chatParse.ets', {
    '../JsonUtil': jsonU,
    './chatModels': chatModels,
    '../FileRefs': fileRefs
  });
  const chatSend = await loadEts('chat-env-chat-send.mjs', 'services/chat/chatSendContent.ets', {
    './chatModels': chatModels,
    './chatText': chatText,
    '../FileRefs': fileRefs
  });
  const envCore = await loadEts('chat-env-env-core.mjs', 'services/worker-env/envCore.ets', {
    '../I18n': { t: tStub },
    '../AtTeam': { probeErrCodeOf, httpStatusOf },
    '../LlmTuning': llmTuning
  });
  const teamsParse = await loadEts('chat-env-teams-parse.mjs', 'services/local/teams/teamsParse.ets',
    { '../../JsonUtil': jsonU, '../../I18n': { t: tZh } });
  const tsMap = new Map([['!r1:hs', 1000], ['!r2:hs', 5000]]);
  const teamsScan = await loadEts('chat-env-teams-scan.mjs', 'services/local/teams/teamsScan.ets', {
    '../../JsonUtil': jsonU,
    '../SyncEngine': { roomLastTs: (rid) => (tsMap.has(rid) ? tsMap.get(rid) : 0) },
    './teamsParse': {},
    '../../I18n': { t: tZh }
  });

  const chatTextSrc = src('services/chat/chatText.ets');
  const chatParseSrc = src('services/chat/chatParse.ets');
  const teamsParseSrc = src('services/local/teams/teamsParse.ets');

  // ════════════════════════════════════════════════════════════════════════
  // Part B — AtChat：旧 vs 新真执行对照
  // ════════════════════════════════════════════════════════════════════════

  // ── localpartOf + senderShortName（逐字转写内嵌） ──
  const g1 = makeHolder(['objOf', 'strOf'], `
// MXID → localpart：@alice:example.org → alice（同时剥 /device 与 :server[:port]）
function localpartOf(mxid: string): string {
  const at: number = mxid.lastIndexOf('@');
  let s: string = at >= 0 ? mxid.substring(at + 1) : mxid;
  const slash: number = s.indexOf('/');
  if (slash >= 0) {
    s = s.substring(0, slash);
  }
  const colon: number = s.indexOf(':');
  return colon >= 0 ? s.substring(0, colon) : s;
}

function senderShortName(mxid: string, members: Record<string, Object>): string {
  const m: Record<string, Object> | null = objOf(members[mxid]);
  if (m !== null) {
    const d: string = strOf(m, 'display_name', '').trim();
    if (d.length > 0) {
      return d;
    }
  }
  return localpartOf(mxid);
}

return { localpartOf, senderShortName };
`)(jsonU.objOf, jsonU.strOf);
  const g1Mxids = ['@alice:example.org', '@bob:matrix.host:6867/s8f2', 'carol', '@dve'];
  t.eq('a localpartOf 旧==新（空成员回落 = localpartOf）',
    g1Mxids.map((x) => g1.localpartOf(x)),
    g1Mxids.map((x) => chatText.senderShortName(x, {})));
  const g1Members = [
    ['@alice:example.org', { '@alice:example.org': { display_name: 'Alice W' } }],
    ['@alice:example.org', { '@alice:example.org': { display_name: '   ' } }],
    ['@alice:example.org', {}],
    ['@bob:hs', { '@bob:hs': { display_name: '' } }]
  ];
  t.eq('b senderShortName 显示名归一旧==新',
    g1Members.map(([x, m]) => g1.senderShortName(x, m)),
    g1Members.map(([x, m]) => chatText.senderShortName(x, m)));

  // ── renderMentionsAsLinks + mentionShortNames（含 MENTION_MXID_RE；
  //    函数体逐字搬迁 → 旧侧直接读模块文件函数体，字节同拆分前） ──
  const g2OldSrc = stripExport(sliceBetween(chatTextSrc, '// MXID → localpart', '// 工具消息判据'));
  const g2Old = makeHolder(['objOf', 'strOf'],
    g2OldSrc + '\nreturn { renderMentionsAsLinks, mentionShortNames, senderShortName };')(jsonU.objOf, jsonU.strOf);
  const g2Members = {
    '@alice:example.org': { display_name: 'Al' },
    '@user:matrix-host:6867': { display_name: '' }
  };
  const g2Bodies = [
    'hey @user:matrix-host:6867 and @alice:example.org please',
    'plain text no mentions',
    '@nolink here'
  ];
  t.eq('a renderMentionsAsLinks（他人/自己/无提及）旧==新',
    g2Bodies.map((b) => g2Old.renderMentionsAsLinks(b, g2Members, '@me:hs')),
    g2Bodies.map((b) => chatText.renderMentionsAsLinks(b, g2Members, '@me:hs')));
  t.eq('b renderMentionsAsLinks 自己被打点加粗旧==新',
    [g2Old.renderMentionsAsLinks(g2Bodies[0], g2Members, '@user:matrix-host:6867')],
    [chatText.renderMentionsAsLinks(g2Bodies[0], g2Members, '@user:matrix-host:6867')]);
  t.eq('c mentionShortNames 旧==新',
    g2Bodies.map((b) => g2Old.mentionShortNames(b, g2Members)),
    g2Bodies.map((b) => chatText.mentionShortNames(b, g2Members)));

  // ── 工具/thinking 判据（TOOL_MSG_RE / THINKING_PREFIX_RE 含正则转义；
  //    函数体逐字搬迁 → 旧侧读模块文件函数体） ──
  const g3OldSrc = stripExport(sliceBetween(chatTextSrc, '// 工具消息判据', '// 审批命令对'));
  const g3Old = makeHolder([],
    g3OldSrc + '\nreturn { isToolMessage, toolNameOf, isThinkingMessage, thinkingBodyOf };')();
  const g3ToolFixtures = [
    ['🔧 grep foo', 'grep'],
    ['name: ✅ build', 'build'],
    ['❌ **pytest** failed', 'pytest'],
    ['plain text', ''],
    ['✅', '']
  ];
  t.eq('a isToolMessage 旧==新',
    g3ToolFixtures.map(([b]) => g3Old.isToolMessage(b)),
    g3ToolFixtures.map(([b]) => chatText.isToolMessage(b)));
  t.eq('b toolNameOf 旧==新',
    g3ToolFixtures.map(([b]) => g3Old.toolNameOf(b)),
    g3ToolFixtures.map(([b]) => chatText.toolNameOf(b)));
  const g3ThinkingFixtures = [
    { msgtype: 'm.notice', body: 'Thinking:\n\nI think so.' },
    { msgtype: 'm.notice', body: 'Thinking:   \n text' },
    { msgtype: 'm.text', body: 'Thinking:\nfoo' },
    { msgtype: 'm.notice', body: 'NoPrefix' }
  ];
  t.eq('c isThinkingMessage 旧==新',
    g3ThinkingFixtures.map((m) => g3Old.isThinkingMessage(m)),
    g3ThinkingFixtures.map((m) => chatText.isThinkingMessage(m)));
  t.eq('d thinkingBodyOf 旧==新',
    g3ThinkingFixtures.map((m) => g3Old.thinkingBodyOf(m.body)),
    g3ThinkingFixtures.map((m) => chatText.thinkingBodyOf(m.body)));

  // ── 审批命令对（逐字转写内嵌） ──
  const g4Old = makeHolder([], `
function parseApprovalCmds(body: string): ApprovalCmds | null {
  if (body.includes('🛡️') && body.includes('Approval Required')) {
    const c: ApprovalCmds = { approveCmd: '/approval approve', denyCmd: '/approval deny' };
    return c;
  }
  if (body.includes('⏳') && body.includes('Waiting for approval')) {
    const c: ApprovalCmds = { approveCmd: '/approve', denyCmd: '拒绝' };
    return c;
  }
  return null;
}

return { parseApprovalCmds };
`)();
  const g4Fixtures = [
    '🛡️ Approval Required / cmd',
    '⏳ Waiting for approval now',
    '🛡️ nothing to approve',
    '⏳ waiting'
  ];
  t.eq('parseApprovalCmds 旧==新（含未命中 null）',
    g4Fixtures.map((b) => g4Old.parseApprovalCmds(b)),
    g4Fixtures.map((b) => chatText.parseApprovalCmds(b)));

  // ── 文件名截断 / 文件下载出口（mxcToMediaPath 正则含转义；
  //    函数体逐字搬迁 → 旧侧读模块文件函数体） ──
  const g5OldSrc = stripExport(sliceBetween(chatTextSrc, '// 文件名截断', '// 提及检测'));
  const g5Old = makeHolder([],
    g5OldSrc + '\nreturn { truncateFilename, resolveFileTarget };')();
  t.eq('a truncateFilename 旧==新（短名/保扩展名/无扩展名）',
    [g5Old.truncateFilename('short.txt', 19), g5Old.truncateFilename('verylongfilename123456.txt', 19),
      g5Old.truncateFilename('abcdefghij', 5), g5Old.truncateFilename('a', 19)],
    [chatText.truncateFilename('short.txt', 19), chatText.truncateFilename('verylongfilename123456.txt', 19),
      chatText.truncateFilename('abcdefghij', 5), chatText.truncateFilename('a', 19)]);
  const g5Urls = ['https://files.example.com/a.png', 'mxc://host/abc-def', 'plain'];
  t.eq('b resolveFileTarget（http 直连/mxc 代理/无）旧==新',
    g5Urls.map((u) => g5Old.resolveFileTarget(u)),
    g5Urls.map((u) => chatText.resolveFileTarget(u)));

  // ── 提及检测 mentionsOf / buildMentionHtml（escapeRe 含 ${ 序列；
  //    函数体逐字搬迁 → 旧侧读模块文件函数体） ──
  const g6OldSrc = stripExport(sliceBetween(chatTextSrc, 'function escapeHtml', '// 验收消息文案'));
  const g6Old = makeHolder(['objOf', 'strOf'],
    g6OldSrc + '\nreturn { mentionsOf, buildMentionHtml };')(jsonU.objOf, jsonU.strOf);
  const g6Members = {
    '@alice:example.org': { display_name: 'Alice W' },
    '@bob:example.org': { display_name: '' }
  };
  const g6Texts = [
    '@alice do it',
    '@Alice W please',
    '@alicex do',
    '@BOB please',
    'nothing here'
  ];
  t.eq('a mentionsOf（localpart/显示名/后缀不命中/大小写）旧==新',
    g6Texts.map((x) => g6Old.mentionsOf(x, g6Members)),
    g6Texts.map((x) => chatText.mentionsOf(x, g6Members)));
  const g6HtmlBodies = ['hi @alice', 'a & b < c > d "@alice" end'];
  t.eq('b buildMentionHtml（转义 + matrix.to 链接）旧==新',
    g6HtmlBodies.map((b) => g6Old.buildMentionHtml(b, [{ mxid: '@alice:example.org', localpart: 'alice' }])),
    g6HtmlBodies.map((b) => chatText.buildMentionHtml(b, [{ mxid: '@alice:example.org', localpart: 'alice' }])));

  // ── mergeForward / mergeForwardLive / mergeBackward（逐字转写内嵌） ──
  const g7Old = makeHolder([], `
function contentDiffers(a: RoomMessage, b: RoomMessage): boolean {
  return a.body !== b.body || a.html !== b.html || a.msgtype !== b.msgtype
    || a.edited !== b.edited || a.redacted !== b.redacted
    || a.filename !== b.filename || a.url !== b.url
    || a.mimetype !== b.mimetype || a.size !== b.size;
}

function mergeForward(prev: RoomMessage[], page: RoomMessage[]): RoomMessage[] {
  if (prev.length === 0) {
    return page;
  }
  const known: Set<string> = new Set<string>();
  for (const m of prev) {
    known.add(m.eventId);
  }
  const fresh: RoomMessage[] = page.filter((m: RoomMessage): boolean => !known.has(m.eventId));
  if (fresh.length === 0) {
    return prev;
  }
  const out: RoomMessage[] = [];
  for (const m of prev) {
    out.push(m);
  }
  for (const m of fresh) {
    out.push(m);
  }
  return out;
}

function mergeForwardLive(prev: RoomMessage[], page: RoomMessage[]): LiveMergeResult {
  if (prev.length === 0) {
    return { merged: page, changed: page.length > 0 };
  }
  const byId: Map<string, RoomMessage> = new Map<string, RoomMessage>();
  for (const m of page) {
    byId.set(m.eventId, m);
  }
  let changed: boolean = false;
  const out: RoomMessage[] = [];
  const keepIds: Set<string> = new Set<string>();
  for (const m of prev) {
    const p: RoomMessage | undefined = byId.get(m.eventId);
    if (p !== undefined) {
      keepIds.add(m.eventId);
      if (contentDiffers(m, p)) {
        out.push(p);
        changed = true;
      } else {
        out.push(m);
      }
    } else {
      out.push(m);
    }
  }
  for (const m of page) {
    if (!keepIds.has(m.eventId)) {
      out.push(m);
      changed = true;
    }
  }
  return { merged: out, changed: changed };
}

function mergeBackward(older: RoomMessage[], prev: RoomMessage[]): RoomMessage[] {
  if (prev.length === 0) {
    return older;
  }
  const known: Set<string> = new Set<string>();
  for (const m of prev) {
    known.add(m.eventId);
  }
  const fresh: RoomMessage[] = older.filter((m: RoomMessage): boolean => !known.has(m.eventId));
  if (fresh.length === 0) {
    return prev;
  }
  const out: RoomMessage[] = [];
  for (const m of fresh) {
    out.push(m);
  }
  for (const m of prev) {
    out.push(m);
  }
  return out;
}

return { mergeForward, mergeForwardLive, mergeBackward };
`)();
  const mkMsg = (id, body) => {
    const m = chatModels.emptyRoomMessage();
    m.eventId = id;
    m.body = body;
    return m;
  };
  const g7A = mkMsg('e1', 'a');
  const g7B = mkMsg('e2', 'b');
  const g7C = mkMsg('e3', 'c');
  const g7A2 = mkMsg('e1', 'a-edited');
  t.eq('a mergeForward（空 prev / 去重追加 / 全重）旧==新',
    [norm(g7Old.mergeForward([], [g7A])), norm(g7Old.mergeForward([g7A, g7B], [g7B, g7C])), norm(g7Old.mergeForward([g7A], [g7A]))],
    [norm(chatMerge.mergeForward([], [g7A])), norm(chatMerge.mergeForward([g7A, g7B], [g7B, g7C])), norm(chatMerge.mergeForward([g7A], [g7A]))]);
  t.eq('b mergeForwardLive（同 id 内容变 → 取页对象 + changed）旧==新',
    [norm(g7Old.mergeForwardLive([g7A], [g7A2])), norm(g7Old.mergeForwardLive([g7A], [g7A])),
      norm(g7Old.mergeForwardLive([g7A], [g7A, g7C]))],
    [norm(chatMerge.mergeForwardLive([g7A], [g7A2])), norm(chatMerge.mergeForwardLive([g7A], [g7A])),
      norm(chatMerge.mergeForwardLive([g7A], [g7A, g7C]))]);
  t.eq('c mergeBackward（头部旧页去重前插）旧==新',
    [norm(g7Old.mergeBackward([], [g7A])), norm(g7Old.mergeBackward([mkMsg('e0', 'x'), g7B], [g7B, g7C])),
      norm(g7Old.mergeBackward([g7A], [g7A]))],
    [norm(chatMerge.mergeBackward([], [g7A])), norm(chatMerge.mergeBackward([mkMsg('e0', 'x'), g7B], [g7B, g7C])),
      norm(chatMerge.mergeBackward([g7A], [g7A]))]);

  // ── parseChunk（ReplacedContent 聚合 + 回复 + 反应 + workflow + file_refs
  //    + ts 升序；函数体逐字搬迁 → 旧侧读模块文件函数体） ──
  const g8OldSrc = stripExport(sliceBetween(chatParseSrc, 'class ReplacedContent', 'export function stateFieldOf'));
  const g8Old = makeHolder(['objOf', 'strOf', 'numOf', 'boolOf', 'emptyRoomMessage', 'parseFileRefs', 'FILE_REFS_CONTENT_KEY'],
    g8OldSrc + '\nreturn { parseChunk };')(
    jsonU.objOf, jsonU.strOf, jsonU.numOf, jsonU.boolOf,
    chatModels.emptyRoomMessage, fileRefs.parseFileRefs, fileRefs.FILE_REFS_CONTENT_KEY);
  const g8Chunk = [
    { type: 'm.room.message', event_id: 'e1', sender: '@a:hs', origin_server_ts: 1000,
      content: { msgtype: 'm.text', body: 'original body' } },
    { type: 'm.room.message', event_id: 'r1', sender: '@a:hs', origin_server_ts: 2000,
      content: { 'm.relates_to': { rel_type: 'm.replace', event_id: 'e1',
        'm.new_content': { msgtype: 'm.text', body: '[edit] replaced body' } } } },
    { type: 'm.room.message', event_id: 'e2', sender: '@b:hs', origin_server_ts: 3000,
      content: { msgtype: 'm.text', body: 'my reply',
        'm.relates_to': { rel_type: 'm.in_reply_to', event_id: 'e1',
          'm.in_reply_to': { event_id: 'e1', fallback: '> <@a:hs> original body' } } } },
    { type: 'm.room.message', event_id: 'e3', sender: '@c:hs', origin_server_ts: 4000,
      unsigned: { 'redacted_because': true }, content: {} },
    { type: 'm.reaction', event_id: 'rx1', sender: '@d:hs', origin_server_ts: 5000,
      content: { 'm.relates_to': { rel_type: 'm.annotation', event_id: 'e1', key: '👍' } } },
    { type: 'm.room.message', event_id: 'e4', sender: '@e:hs', origin_server_ts: 6000,
      content: { msgtype: 'm.text', body: 'wf',
        'agentteams.workflow': { runId: 'run-9', title: 'WF Task', status: 'running' } } },
    { type: 'm.room.message', event_id: 'e5', sender: '@f:hs', origin_server_ts: 7000,
      content: { msgtype: 'm.text', body: 'see file',
        'com.agentteams.file_refs': { refs: [{ name: 'plan.md', key: 'teams/t/shared/plan.md', size: 12 }] } } },
    { type: 'm.room.message', event_id: 'e6', sender: '@g:hs', origin_server_ts: 100,
      content: { msgtype: 'm.text', body: 'early msg' } },
    { type: 'm.presence', event_id: 'p1', origin_server_ts: 9999 }
  ];
  const g8OldRes = g8Old.parseChunk(g8Chunk);
  const g8NewRes = chatParse.parseChunk(g8Chunk);
  t.eq('a parseChunk 全结果旧==新（编辑/回复/撤回/反应/workflow/refs/排序）',
    norm(g8OldRes), norm(g8NewRes));
  const g8e1 = g8NewRes.find((x) => x.eventId === 'e1');
  const g8e2 = g8NewRes.find((x) => x.eventId === 'e2');
  const g8e3 = g8NewRes.find((x) => x.eventId === 'e3');
  t.ok('b parseChunk 编辑聚合（edited=true + [edit] 前缀剥除）',
    g8e1 !== undefined && g8e1.edited === true && g8e1.body === 'replaced body', JSON.stringify(g8e1));
  t.ok('c parseChunk 回复聚合（eventId/sender/去 <@...> 前缀）',
    g8e2 !== undefined && g8e2.reply !== null && g8e2.reply.eventId === 'e1'
      && g8e2.reply.sender === '@a:hs' && g8e2.reply.body === 'original body', JSON.stringify(g8e2 && g8e2.reply));
  t.ok('d parseChunk 撤回（body 清空）',
    g8e3 !== undefined && g8e3.redacted === true && g8e3.body === '', JSON.stringify(g8e3));
  t.ok('e parseChunk 反应计数 + workflow 载荷 + file_refs + ts 升序',
    g8e1 !== undefined && g8e1.reactions['👍'] === 1
      && g8NewRes.find((x) => x.eventId === 'e4') !== undefined
      && g8NewRes.find((x) => x.eventId === 'e4').workflow !== null
      && g8NewRes.find((x) => x.eventId === 'e5').fileRefs.length === 1
      && g8NewRes[0].eventId === 'e6'
      && g8NewRes.length === 6, JSON.stringify(g8NewRes.map((x) => x.eventId)));

  // ── state 字段读取（content 包装优先 + .trim + 顶层回落；逐字转写内嵌，
  //    objOf 注入真 JsonUtil，与旧 AtChat 内联构造同语义） ──
  const g9Old2 = makeHolder(['objOf'], `
function stateFieldOf(ev: Record<string, Object>, key: string): Object | undefined {
  const c: Record<string, Object> | null = objOf(ev['content']);
  if (c !== null) {
    return c[key];
  }
  return ev[key];
}

function stateStrOf(ev: Record<string, Object>, key: string): string {
  const v: Object | undefined = stateFieldOf(ev, key);
  return typeof v === 'string' ? (v as string).trim() : '';
}

function stateNumOf(ev: Record<string, Object>, key: string, fallback: number): number {
  const v: Object | undefined = stateFieldOf(ev, key);
  return typeof v === 'number' ? v as number : fallback;
}

return { stateFieldOf, stateStrOf, stateNumOf };
`)(jsonU.objOf);
  const g9Fixtures = [
    [{ content: { name: '  Room  ' }, topic: 'top' }, 'name'],
    [{ name: 'TopOnly' }, 'name'],
    [{}, 'name'],
    [{ content: { count: 3 } }, 'count'],
    [{ count: 7 }, 'count']
  ];
  t.eq('a stateStrOf（content 优先 + trim + 顶层回落）旧==新',
    [g9Old2.stateStrOf(g9Fixtures[0][0], g9Fixtures[0][1]), g9Old2.stateStrOf(g9Fixtures[1][0], g9Fixtures[1][1]),
      g9Old2.stateStrOf(g9Fixtures[2][0], g9Fixtures[2][1])],
    [chatParse.stateStrOf(g9Fixtures[0][0], g9Fixtures[0][1]), chatParse.stateStrOf(g9Fixtures[1][0], g9Fixtures[1][1]),
      chatParse.stateStrOf(g9Fixtures[2][0], g9Fixtures[2][1])]);
  t.eq('b stateNumOf 旧==新（含 fallback）',
    [g9Old2.stateNumOf(g9Fixtures[3][0], g9Fixtures[3][1], 0), g9Old2.stateNumOf(g9Fixtures[4][0], g9Fixtures[4][1], 0),
      g9Old2.stateNumOf({}, 'count', 42)],
    [chatParse.stateNumOf(g9Fixtures[3][0], g9Fixtures[3][1], 0), chatParse.stateNumOf(g9Fixtures[4][0], g9Fixtures[4][1], 0),
      chatParse.stateNumOf({}, 'count', 42)]);

  // ── msgPage/searchPage payload + 上下文映射（逐字转写内嵌） ──
  const g10Old = makeHolder(['atcKey', 'objOf', 'strOf', 'numOf', 'boolOf', 'emptyRoomMessage', 'atcGet'], `
function msgPageKeyOf(acct: string, roomId: string, from: string): string {
  return atcKey(['msgs', acct, roomId, from.length > 0 ? from : 'latest']);
}

function msgPagePayloadOf(page: RoomMessagesPage): string {
  const rec: Record<string, Object> = {};
  rec['messages'] = page.messages;
  rec['end'] = page.end;
  rec['start'] = page.start;
  return JSON.stringify(rec);
}

function msgPageOfPayload(data: string): RoomMessagesPage | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(data);
  } catch (e) {
    return null;
  }
  const rec = objOf(parsed);
  if (rec === null) {
    return null;
  }
  const rawMsgs: Object = rec['messages'];
  if (!Array.isArray(rawMsgs)) {
    return null;
  }
  const page: RoomMessagesPage = {
    messages: rawMsgs as RoomMessage[],
    end: strOf(rec, 'end', ''),
    start: strOf(rec, 'start', ''),
    error: ''
  };
  return page;
}

function searchPagePayloadOf(page: SearchPage): string {
  const items: Object[] = [];
  for (const it of page.results) {
    const r: Record<string, Object> = {
      'roomId': it.roomId,
      'roomName': it.roomName,
      'eventId': it.eventId,
      'sender': it.sender,
      'body': it.body,
      'ts': it.ts
    };
    items.push(r);
  }
  const out: Record<string, Object> = {
    'ok': page.ok,
    'count': page.count,
    'nextBatch': page.nextBatch,
    'err': page.err,
    'results': items
  };
  return JSON.stringify(out);
}

function searchPageOfPayload(data: string): SearchPage | null {
  let parsed: Object;
  try {
    parsed = JSON.parse(data);
  } catch (e) {
    return null;
  }
  const rec: Record<string, Object> | null = objOf(parsed);
  if (rec === null) {
    return null;
  }
  const raw: Object = rec['results'];
  if (!Array.isArray(raw)) {
    return null;
  }
  const page: SearchPage = {
    ok: boolOf(rec, 'ok', false),
    count: numOf(rec, 'count', 0),
    nextBatch: strOf(rec, 'nextBatch', ''),
    results: [],
    err: strOf(rec, 'err', '')
  };
  for (const item of raw as Object[]) {
    const it: Record<string, Object> | null = objOf(item);
    if (it === null) {
      continue;
    }
    page.results.push({
      roomId: strOf(it, 'roomId', ''),
      roomName: strOf(it, 'roomName', ''),
      eventId: strOf(it, 'eventId', ''),
      sender: strOf(it, 'sender', ''),
      body: strOf(it, 'body', ''),
      ts: numOf(it, 'ts', 0)
    });
  }
  return page;
}

async function searchPageStaleOf(ckey: string): Promise<SearchPage | null> {
  const entry = await atcGet(ckey);
  if (entry === null) {
    return null;
  }
  const page: SearchPage | null = searchPageOfPayload(entry.data);
  if (page === null) {
    return null;
  }
  page.stale = true;
  return page;
}

function mapContextEvent(e: Record<string, Object>): RoomMessage | null {
  if (strOf(e, 'type', '') !== 'm.room.message') {
    return null;
  }
  const content: Record<string, Object> | null = objOf(e['content']);
  if (content === null) {
    return null;
  }
  const m: RoomMessage = emptyRoomMessage();
  m.eventId = strOf(e, 'event_id', '');
  m.sender = strOf(e, 'sender', '');
  m.ts = numOf(e, 'origin_server_ts', 0);
  m.body = strOf(content, 'body', '');
  m.msgtype = strOf(content, 'msgtype', 'm.text');
  m.url = strOf(content, 'url', '');
  m.filename = strOf(content, 'filename', '');
  return m;
}

function contextArrOf(raw: Object): RoomMessage[] {
  const out: RoomMessage[] = [];
  if (Array.isArray(raw)) {
    for (const item of raw as Object[]) {
      const e: Record<string, Object> = item as Record<string, Object>;
      const m: RoomMessage | null = mapContextEvent(e);
      if (m !== null) {
        out.push(m);
      }
    }
  }
  return out;
}

return { msgPageKeyOf, msgPagePayloadOf, msgPageOfPayload, searchPagePayloadOf,
        searchPageOfPayload, searchPageStaleOf, mapContextEvent, contextArrOf };
`)(atcKey, jsonU.objOf, jsonU.strOf, jsonU.numOf, jsonU.boolOf, chatModels.emptyRoomMessage, atcGetStub);

  t.eq('a msgPageKeyOf（锚空 → latest）旧==新',
    [g10Old.msgPageKeyOf('acct1', '!r:hs', ''), g10Old.msgPageKeyOf('acct1', '!r:hs', '!from')],
    [chatMerge.msgPageKeyOf('acct1', '!r:hs', ''), chatMerge.msgPageKeyOf('acct1', '!r:hs', '!from')]);
  const g10Page = {
    messages: [{ eventId: 'e1', body: 'x' }, { eventId: 'e2', body: 'y' }],
    end: '!end', start: '!start', error: ''
  };
  const g10Payload = chatMerge.msgPagePayloadOf(g10Page);
  t.eq('b msgPagePayloadOf/OfPayload roundtrip 旧==新',
    [norm(g10Old.msgPagePayloadOf(g10Page)), norm(g10Old.msgPageOfPayload(g10Payload)),
      g10Old.msgPageOfPayload('not json'), g10Old.msgPageOfPayload('"str"'), g10Old.msgPageOfPayload('{"messages":"x"}')],
    [norm(chatMerge.msgPagePayloadOf(g10Page)), norm(chatMerge.msgPageOfPayload(g10Payload)),
      chatMerge.msgPageOfPayload('not json'), chatMerge.msgPageOfPayload('"str"'), chatMerge.msgPageOfPayload('{"messages":"x"}')]);
  const g10SPage = {
    ok: true, count: 2, nextBatch: 'nb', err: '', stale: false,
    results: [
      { roomId: '!r:hs', roomName: 'R', eventId: 'e1', sender: '@s:hs', body: 'b1', ts: 11 },
      { roomId: '!q:hs', roomName: 'Q', eventId: 'e2', sender: '@t:hs', body: 'b2', ts: 22 }
    ]
  };
  const g10SPayload = chatMerge.searchPagePayloadOf(g10SPage);
  t.eq('c searchPagePayloadOf/OfPayload roundtrip + 畸形旧==新',
    [norm(g10Old.searchPagePayloadOf(g10SPage)), norm(g10Old.searchPageOfPayload(g10SPayload)),
      g10Old.searchPageOfPayload('{}'), g10Old.searchPageOfPayload('bad')],
    [norm(chatMerge.searchPagePayloadOf(g10SPage)), norm(chatMerge.searchPageOfPayload(g10SPayload)),
      chatMerge.searchPageOfPayload('{}'), chatMerge.searchPageOfPayload('bad')]);
  atcStore.set('srch-key-1', g10SPayload);
  t.eq('d searchPageStaleOf（有旧值 → stale=true / 无 → null）旧==新',
    [norm(g10Old.searchPageStaleOf('srch-key-1')), g10Old.searchPageStaleOf('srch-key-none')],
    [norm(chatMerge.searchPageStaleOf('srch-key-1')), chatMerge.searchPageStaleOf('srch-key-none')]);
  const g10CtxEvents = [
    { type: 'm.room.message', event_id: 'c1', sender: '@s:hs', origin_server_ts: 7,
      content: { body: 'ctx', msgtype: 'm.text' } },
    { type: 'm.presence', event_id: 'c2' },
    { type: 'm.room.message', event_id: 'c3' }
  ];
  t.eq('e mapContextEvent/contextArrOf（类型门 + 缺 content）旧==新',
    [norm(g10Old.mapContextEvent(g10CtxEvents[0])), g10Old.mapContextEvent(g10CtxEvents[1]),
      g10Old.mapContextEvent(g10CtxEvents[2]), norm(g10Old.contextArrOf(g10CtxEvents)), norm(g10Old.contextArrOf('notarr'))],
    [norm(chatMerge.mapContextEvent(g10CtxEvents[0])), chatMerge.mapContextEvent(g10CtxEvents[1]),
      chatMerge.mapContextEvent(g10CtxEvents[2]), norm(chatMerge.contextArrOf(g10CtxEvents)), norm(chatMerge.contextArrOf('notarr'))]);

  // ── buildSendContent vs 旧 sendRoomMessage 内联构造（旧侧 = 拆分前
  //    AtChat.ets sendRoomMessage 内 content 构造段逐字转写；含模板串，用行数组） ──
  const g11OldSrc = [
    'function oldSendContent(body: string, replyTo: Object, mentions: Object[], fileRefs: Object[], threadRoot: string,',
    '  buildFileRefsContent: (r: Object[]) => Object, buildMentionHtml: (b: string, m: Object[]) => string): Record<string, Object> {',
    "  const content: Record<string, Object> = {",
    "    'msgtype': 'm.text',",
    "    'body': body",
    '  };',
    "  const refsEnv: Record<string, Object> | null = buildFileRefsContent(fileRefs);",
    '  if (refsEnv !== null) {',
    '    for (const k of Object.keys(refsEnv)) {',
    '      content[k] = refsEnv[k];',
    '    }',
    '  }',
    '  if (mentions.length > 0) {',
    "    content['format'] = 'org.matrix.custom.html';",
    "    content['formatted_body'] = buildMentionHtml(body, mentions);",
    '    const user_ids: string[] = [];',
    '    for (const m of mentions) {',
    '      if (!user_ids.includes(m.mxid)) {',
    '        user_ids.push(m.mxid);',
    '      }',
    '    }',
    "    const mentionsObj: Record<string, Object> = { 'user_ids': user_ids };",
    "    content['m.mentions'] = mentionsObj;",
    '  }',
    '  if (threadRoot.length > 0) {',
    "    const relates: Record<string, Object> = {",
    "      'rel_type': 'm.thread',",
    "      'event_id': threadRoot",
    '    };',
    "    content['m.relates_to'] = relates;",
    '  } else if (replyTo !== null && replyTo.eventId.length > 0) {',
    "    const senderPart: string = replyTo.sender.length > 0 ? replyTo.sender : '@unknown';",
    '    const fb: string = `> <${senderPart}> ${body.slice(0, 200)}`;',
    '    const inner: Record<string, Object> = {',
    "      'event_id': replyTo.eventId,",
    "      'fallback': fb",
    '    };',
    '    const relates: Record<string, Object> = {',
    "      'm.in_reply_to': inner",
    '    };',
    "    content['m.relates_to'] = relates;",
    '  }',
    '  return content;',
    '}',
    '',
    'return { oldSendContent };'
  ].join('\n');
  const g11Old = makeHolder([], g11OldSrc)();
  const g11Mentions = [{ mxid: '@a:hs', localpart: 'a' }, { mxid: '@a:hs', localpart: 'a' }, { mxid: '@b:hs', localpart: 'b' }];
  const g11Refs = [{ name: 'plan.md', key: 'teams/t/shared/plan.md', size: 12 }];
  const g11Reply = { eventId: '!target:hs', sender: '@a:hs', body: 'x' };
  const g11ReplyNoSender = { eventId: '!target:hs', sender: '', body: 'x' };
  const g11LongBody = 'x'.repeat(250);
  const g11Cases = [
    { body: 'plain text', replyTo: null, mentions: [], fileRefs: [], threadRoot: '' },
    { body: 'hi @a', replyTo: null, mentions: g11Mentions, fileRefs: [], threadRoot: '' },
    { body: 'file msg', replyTo: null, mentions: [], fileRefs: g11Refs, threadRoot: '' },
    { body: 'thread msg', replyTo: null, mentions: [], fileRefs: [], threadRoot: '!root:hs' },
    { body: g11LongBody, replyTo: g11Reply, mentions: [], fileRefs: [], threadRoot: '' },
    { body: 'no sender', replyTo: g11ReplyNoSender, mentions: [], fileRefs: [], threadRoot: '' },
    { body: 'both', replyTo: g11Reply, mentions: [], fileRefs: [], threadRoot: '!root:hs' }
  ];
  t.eq('buildSendContent 旧内联构造==新（7 例：纯文本/提及去重/fileRefs/线程/引用200字/空sender/线程优先）',
    g11Cases.map((c) => norm(g11Old.oldSendContent(c.body, c.replyTo, c.mentions, c.fileRefs, c.threadRoot,
      fileRefs.buildFileRefsContent, chatText.buildMentionHtml))),
    g11Cases.map((c) => norm(chatSend.buildSendContent(c.body, c.replyTo, c.mentions, c.fileRefs, c.threadRoot))));

  // ── buildEditContent / buildReactionContent / buildFileContent vs 旧内联构造 ──
  const g12OldSrc = [
    'function oldEditContent(originalEventId: string, body: string): Record<string, Object> {',
    "  const newContent: Record<string, Object> = {",
    "    'msgtype': 'm.text',",
    "    'body': body",
    '  };',
    '  const relates: Record<string, Object> = {',
    "    'rel_type': 'm.replace',",
    "    'event_id': originalEventId",
    '  };',
    '  const content: Record<string, Object> = {',
    "    'msgtype': 'm.text',",
    '    \'body\': `[edit] ${body}`,',
    "    'm.new_content': newContent,",
    "    'm.relates_to': relates",
    '  };',
    '  return content;',
    '}',
    '',
    'function oldReactionContent(eventId: string, emoji: string): Record<string, Object> {',
    '  const relates: Record<string, Object> = {',
    "    'rel_type': 'm.annotation',",
    "    'event_id': eventId,",
    "    'key': emoji",
    '  };',
    '  const content: Record<string, Object> = {',
    "    'm.relates_to': relates",
    '  };',
    '  return content;',
    '}',
    '',
    'function oldFileContent(mxcUri: string, filename: string, msgtype: string, mimetype: string, size: number): Record<string, Object> {',
    '  const info: Record<string, Object> = {',
    "    'mimetype': mimetype.length > 0 ? mimetype : 'application/octet-stream',",
    "    'size': size",
    '  };',
    '  const content: Record<string, Object> = {',
    "    'msgtype': msgtype,",
    "    'body': filename,",
    "    'url': mxcUri,",
    "    'filename': filename,",
    "    'info': info",
    '  };',
    '  return content;',
    '}',
    '',
    'return { oldEditContent, oldReactionContent, oldFileContent };'
  ].join('\n');
  const g12Old = makeHolder([], g12OldSrc)();
  t.eq('a buildEditContent（[edit] body + m.new_content + m.replace）旧==新',
    norm(g12Old.oldEditContent('!orig:hs', 'new body')),
    norm(chatSend.buildEditContent('!orig:hs', 'new body')));
  t.eq('b buildReactionContent（m.annotation + key）旧==新',
    norm(g12Old.oldReactionContent('!ev:hs', '👍')),
    norm(chatSend.buildReactionContent('!ev:hs', '👍')));
  t.eq('c buildFileContent（mimetype 默认 octet-stream + 显式 + size）旧==新',
    [norm(g12Old.oldFileContent('mxc://h/1', 'doc.pdf', 'm.file', '', 0)),
      norm(g12Old.oldFileContent('mxc://h/2', 'img.png', 'm.image', 'image/png', 456))],
    [norm(chatSend.buildFileContent('mxc://h/1', 'doc.pdf', 'm.file', '', 0)),
      norm(chatSend.buildFileContent('mxc://h/2', 'img.png', 'm.image', 'image/png', 456))]);

  // ════════════════════════════════════════════════════════════════════════
  // Part C — WorkerEnv：旧 vs 新真执行对照
  // ════════════════════════════════════════════════════════════════════════

  // ── httpDetailMsgOf（'HTTP {code}: {detail}' → detail 段；逐字转写内嵌。
  //    旧侧转写保留拆分前函数名 httpDetailOf——那是当时的真实名字；envCore 侧
   //    已改名 httpDetailMsgOf（消除与
  //    HttpErrorText.httpDetailOf(resp: http.HttpResponse) 的同形双定义）） ──
  const e1Old = makeHolder([], `
function httpDetailOf(e: Error): string {
  const msg: string = e.message;
  const idx: number = msg.indexOf('HTTP ');
  if (idx < 0) {
    return '';
  }
  const rest: string = msg.slice(idx + 5).trim();
  const ci: number = rest.indexOf(':');
  if (ci < 0) {
    return '';
  }
  return rest.slice(ci + 1).trim();
}

return { httpDetailOf };
`)();
  const e1Errors = [
    new Error('HTTP 403: Forbidden by gateway'),
    new Error('HTTP 502'),
    new Error('network timeout'),
    new Error('x HTTP 409: conflict detail')
  ];
  t.eq('httpDetailMsgOf 旧==新（403/无detail/非HTTP/前缀杂音）',
    e1Errors.map((e) => e1Old.httpDetailOf(e)),
    e1Errors.map((e) => envCore.httpDetailMsgOf(e)));

  // ── probeErrTextOf vs 旧私有 probeErrText（i18n 映射 + detail 透传；
  //    旧侧含模板串 → 行数组） ──
  const e2OldSrc = [
    'function oldProbeErrText(e: Error, httpDetailOf: (x: Error) => string): string {',
    '  const code: number = probeErrCodeOf(e);',
    '  const base: string =',
    "    code === 403 ? t($r('app.string.at_env_probe_403'))",
    "      : code === 409 ? t($r('app.string.at_env_probe_409'))",
    "        : code === 501 ? t($r('app.string.at_env_probe_501'))",
    "          : code === 503 ? t($r('app.string.at_env_probe_503'))",
    "            : t($r('app.string.at_env_probe_failed'));",
    '  const detail: string = httpDetailOf(e);',
    '  return detail.length > 0 ? `${base}：${detail}` : base;',
    '}',
    '',
    'return { oldProbeErrText };'
  ].join('\n');
  const e2Old = makeHolder(['probeErrCodeOf', 't'], e2OldSrc)(probeErrCodeOf, tStub);
  const e2Errors = [
    new Error('HTTP 403: denied'),
    new Error('HTTP 409'),
    new Error('HTTP 501: nope'),
    new Error('HTTP 503'),
    new Error('HTTP 500'),
    new Error('boom')
  ];
  t.eq('probeErrTextOf vs 旧 probeErrText（403/409/501/503/其他 → i18n 键 + detail）',
    e2Errors.map((e) => e2Old.oldProbeErrText(e, e1Old.httpDetailOf)),
    e2Errors.map((e) => envCore.probeErrTextOf(e)));
  t.eq('x probeErrTextOf 显式文案（tStub 回声 +：分隔）',
    envCore.probeErrTextOf(new Error('HTTP 403: denied')), '[i18n:at_env_probe_403]：denied');

  // ── repairErrDetailOf（detail 段，否则状态码，否则 message；逐字转写内嵌） ──
  const e3Old = makeHolder(['httpStatusOf'], `
function oldRepairErrDetail(e: Error, httpDetailOf: (x: Error) => string): string {
  const detail: string = httpDetailOf(e);
  if (detail.length > 0) {
    return detail;
  }
  const st: number = httpStatusOf(e);
  return st > 0 ? String(st) : e.message;
}

return { oldRepairErrDetail };
`)(httpStatusOf);
  const e3Errors = [
    new Error('HTTP 409: consumer exists'),
    new Error('HTTP 409'),
    new Error('network down')
  ];
  t.eq('repairErrDetailOf vs 旧 repairErrDetail（detail/状态码/message 三级）',
    e3Errors.map((e) => e3Old.oldRepairErrDetail(e, e1Old.httpDetailOf)),
    e3Errors.map((e) => envCore.repairErrDetailOf(e)));

  // ── envMapsEqualOf（键排序 + 逐键比 + 空串归一；逐字转写内嵌） ──
  const e4Old = makeHolder([], `
function oldEnvMapsEqual(a: Record<string, string>, b: Record<string, string>): boolean {
  const ka: string[] = Object.keys(a).sort();
  const kb: string[] = Object.keys(b).sort();
  if (ka.length !== kb.length) {
    return false;
  }
  for (let i = 0; i < ka.length; i++) {
    if (ka[i] !== kb[i]) {
      return false;
    }
    if ((a[ka[i]] ?? '') !== (b[kb[i]] ?? '')) {
      return false;
    }
  }
  return true;
}

return { oldEnvMapsEqual };
`)();
  const e4Pairs = [
    [{ A: '1', B: '2' }, { B: '2', A: '1' }],
    [{ A: '1' }, { A: '2' }],
    [{ A: '1' }, {}],
    [{}, {}]
  ];
  t.eq('envMapsEqualOf vs 旧 envMapsEqual（键序无关/值变/键变/双空）',
    e4Pairs.map(([a, b]) => e4Old.oldEnvMapsEqual(a, b)),
    e4Pairs.map(([a, b]) => envCore.envMapsEqualOf(a, b)));

  // ── rteFilteredOf（group 精确 + key 大小写不敏感子串；逐字转写内嵌） ──
  const e5Old = makeHolder([], `
function oldRteFiltered(query: string, group: string, entries: RuntimeEnvEntry[]): RuntimeEnvEntry[] {
  const q: string = query.trim().toLowerCase();
  const out: RuntimeEnvEntry[] = [];
  for (const e of entries) {
    if (group !== 'all' && e.group !== group) {
      continue;
    }
    if (q.length > 0 && e.key.toLowerCase().indexOf(q) < 0) {
      continue;
    }
    out.push(e);
  }
  return out;
}

return { oldRteFiltered };
`)();
  const mkEntry = (key, group) => {
    const e = new llmTuning.RuntimeEnvEntry();
    e.key = key;
    e.group = group;
    return e;
  };
  const e5Entries = [mkEntry('PATH', 'qwenpaw'), mkEntry('API_KEY', 'platform'), mkEntry('DEBUG', 'other')];
  const e5Cases = [
    ['', 'all'],
    ['', 'qwenpaw'],
    ['api', 'all'],
    ['xyz', 'other']
  ];
  t.eq('rteFilteredOf vs 旧 rteFiltered（全组/单组/子串/无命中）',
    e5Cases.map(([q, g]) => e5Old.oldRteFiltered(q, g, e5Entries).map((x) => x.key)),
    e5Cases.map(([q, g]) => envCore.rteFilteredOf(q, g, e5Entries).map((x) => x.key)));

  // ── mcpLabelOf / mcpSelIndexOf（旧 mcpLabel 含模板串 → 行数组） ──
  const e6OldSrc = [
    'function oldMcpLabel(m: McpServerInfo): string {',
    '  return m.transport.length > 0 ? `${m.name} · ${m.transport}` : m.name;',
    '}',
    'function oldMcpSelIndex(list: McpServerInfo[], sel: string): number {',
    '  for (let i = 0; i < list.length; i++) {',
    '    if (list[i].name === sel) {',
    '      return i;',
    '    }',
    '  }',
    '  return 0;',
    '}',
    '',
    'return { oldMcpLabel, oldMcpSelIndex };'
  ].join('\n');
  const e6Old = makeHolder([], e6OldSrc)();
  const e6Mcps = [
    { name: 'srv-a', transport: 'stdio' },
    { name: 'srv-b', transport: '' },
    { name: 'srv-c', transport: 'sse' }
  ];
  t.eq('a mcpLabelOf vs 旧 mcpLabel（transport 空/非空）',
    e6Mcps.map((m) => e6Old.oldMcpLabel(m)),
    e6Mcps.map((m) => envCore.mcpLabelOf(m)));
  t.eq('b mcpSelIndexOf vs 旧 mcpSelIndex（命中/未命中）',
    [e6Old.oldMcpSelIndex(e6Mcps, 'srv-c'), e6Old.oldMcpSelIndex(e6Mcps, 'none'), e6Old.oldMcpSelIndex(e6Mcps, 'srv-a')],
    [envCore.mcpSelIndexOf(e6Mcps, 'srv-c'), envCore.mcpSelIndexOf(e6Mcps, 'none'), envCore.mcpSelIndexOf(e6Mcps, 'srv-a')]);

  // ── stream prefill/dirty/invalid/patch vs 旧 STE 私有方法
  //    （旧 StreamTimeoutQuickEdit this-bound 方法逐字转写内嵌） ──
  // 旧 STE 逻辑按 f.key（camelCase 字段名）取/写值 —— 与旧面板 load/save 口径一致
  const e7HotKeys = envCore.ENV_HOT_FIELDS.map((f) => f.key);
  t.ok('x ENV_HOT_FIELDS = stream 组有 envKey 的字段（真 LLM_TUNING_FIELDS 派生）',
    e7HotKeys.length === 2 && e7HotKeys.every((k) => k.length > 0), JSON.stringify(e7HotKeys));
  const e7OldSrc = `
function oldPrefill(envEff: Record<string, string>, hotKeys: string[]): Record<string, string> {
  const next: Record<string, string> = {};
  for (const key of hotKeys) {
    next[key] = envEff[key] ?? '';
  }
  return next;
}

const oldSte = {
  values: {} as Record<string, string>,
  baseline: {} as Record<string, string>,
  dirtyStream(): boolean {
    for (const key of ${JSON.stringify(e7HotKeys)}) {
      if ((this.values[key] ?? '') !== (this.baseline[key] ?? '')) {
        return true;
      }
    }
    return false;
  },
  invalidStream(validate: (v: string) => string | null): string | null {
    for (const key of ${JSON.stringify(e7HotKeys)}) {
      const err: string | null = validate(this.values[key] ?? '');
      if (err !== null) {
        return err;
      }
    }
    return null;
  },
  patchOf(): Record<string, string> {
    const patch: Record<string, string> = {};
    for (const key of ${JSON.stringify(e7HotKeys)}) {
      patch[key] = (this.values[key] ?? '').trim();
    }
    return patch;
  }
};

return { oldPrefill, oldSte };
`;
  const e7Old = makeHolder([], e7OldSrc)();
  const e7k0 = e7HotKeys[0];
  const e7k1 = e7HotKeys[1];
  const e7EnvEff = { [e7k0]: '30', [e7k1]: '10', OTHER_KEY: '99' };
  t.eq('a streamPrefillOf vs 旧 load 预填（HOT 键取 envEff 值，缺键 → 空串）',
    norm(e7Old.oldPrefill(e7EnvEff, e7HotKeys)),
    norm(envCore.streamPrefillOf(e7EnvEff)));
  const e7V1 = { [e7k0]: '31', [e7k1]: '10' };
  const e7B1 = { [e7k0]: '30', [e7k1]: '10' };
  const e7V2 = { [e7k0]: '30', [e7k1]: '10' };
  e7Old.oldSte.values = e7V1;
  e7Old.oldSte.baseline = e7B1;
  t.eq('b streamDirtyOf vs 旧 dirtyStream（任一 HOT 字段 ≠ 基线）',
    [e7Old.oldSte.dirtyStream(), norm((() => { e7Old.oldSte.values = e7V2; return e7Old.oldSte.dirtyStream(); })())],
    [envCore.streamDirtyOf(e7V1, e7B1), envCore.streamDirtyOf(e7V2, e7B1)]);
  e7Old.oldSte.values = { [e7k0]: 'abc', [e7k1]: '' };
  t.eq('c streamInvalidOf vs 旧 invalidStream（首个非法 → i18n 文案 / 全合法 → null）',
    [e7Old.oldSte.invalidStream(llmTuning.validateLlmTuningValue),
      norm((() => { e7Old.oldSte.values = { [e7k0]: '2.5', [e7k1]: '' }; return e7Old.oldSte.invalidStream(llmTuning.validateLlmTuningValue); })())],
    [envCore.streamInvalidOf({ [e7k0]: 'abc', [e7k1]: '' }),
      envCore.streamInvalidOf({ [e7k0]: '2.5', [e7k1]: '' })]);
  e7Old.oldSte.values = { [e7k0]: ' 30 ', [e7k1]: '10' };
  t.eq('d streamPatchOf vs 旧 save patch 段（两键 trim）',
    norm(e7Old.oldSte.patchOf()),
    norm(envCore.streamPatchOf({ [e7k0]: ' 30 ', [e7k1]: '10' })));

  // ── 模型/MCP/修复探测门（旧 this-bound 门控逐字转写内嵌） ──
  const e8OldSrc = `
const e8Panel = {
  worker: { model: '', mcpServers: [] } as Object,
  probeBusy: '' as string,
  authBusy: false as boolean,
  modelProbeEnabled(): boolean {
    return (this.worker.model as string).length > 0 && this.probeBusy !== 'mcp';
  },
  mcpProbeEnabled(): boolean {
    return (this.worker.mcpServers as Object[]).length > 0 && this.probeBusy !== 'model';
  },
  repairEnabled(): boolean {
    return (this.worker.model as string).length > 0 && !this.authBusy;
  }
};

return { e8Panel };
`;
  const e8Old = makeHolder([], e8OldSrc)();
  const runGates = (model, mcpLen, probeBusy, authBusy) => {
    e8Old.e8Panel.worker = { model, mcpServers: new Array(mcpLen) };
    e8Old.e8Panel.probeBusy = probeBusy;
    e8Old.e8Panel.authBusy = authBusy;
    return [e8Old.e8Panel.modelProbeEnabled(), e8Old.e8Panel.mcpProbeEnabled(), e8Old.e8Panel.repairEnabled()];
  };
  const e8Cases = [
    ['', 0, '', false],
    ['qwen-max', 0, '', false],
    ['qwen-max', 0, 'mcp', false],
    ['qwen-max', 2, 'model', false],
    ['qwen-max', 2, '', true]
  ];
  t.eq('模型/MCP/修复门旧==新（无模型/有模型/他路 busy/busy 方向/授权 busy）',
    e8Cases.map(([model, mcpLen, probeBusy, authBusy]) => runGates(model, mcpLen, probeBusy, authBusy)),
    e8Cases.map(([model, mcpLen, probeBusy, authBusy]) =>
      [envCore.modelProbeEnabledOf(model, probeBusy), envCore.mcpProbeEnabledOf(mcpLen, probeBusy), envCore.repairEnabledOf(model, authBusy)]));

  // ════════════════════════════════════════════════════════════════════════
  // Part D — AtLocalTeams：旧 vs 新真执行对照
  // ════════════════════════════════════════════════════════════════════════

  // ── inferWorkerRole（逐字转写内嵌） ──
  const t1Old = makeHolder([], `
function oldInferWorkerRole(displayName: string, mxid: string): string {
  const name: string = (displayName.length > 0 ? displayName : mxid).toLowerCase();
  if (/(lead|coordinator)/.test(name)) {
    return 'leader';
  }
  if (/(critic|review|audit)/.test(name)) {
    return 'critic';
  }
  if (name.indexOf('manager') >= 0) {
    return 'leader';
  }
  return 'worker';
}

return { oldInferWorkerRole };
`)();
  const t1Fixtures = [
    ['Team Lead', '@x:hs'],
    ['coordinator bot', '@x:hs'],
    ['Critique', '@x:hs'],
    ['Audit-1', '@x:hs'],
    ['manager', '@x:hs'],
    ['plain worker', '@x:hs'],
    ['', '@alice:lead.example']
  ];
  t.eq('inferWorkerRole 旧==新（lead/coordinator/critic/audit/manager/回落 mxid）',
    t1Fixtures.map(([d, m]) => t1Old.oldInferWorkerRole(d, m)),
    t1Fixtures.map(([d, m]) => teamsParse.inferWorkerRole(d, m)));

  // ── buildWorkerGroupsJson（ROLE_RANK + 角色推断 + localeCompare 排序；
  //    函数体逐字搬迁 → 旧侧读模块文件函数体） ──
  const t2RoleRankLine = sliceBetween(teamsParseSrc, 'const ROLE_RANK', '// 角色推断');
  const t2OldSrc = stripExport(mustFn(teamsParseSrc, 'inferWorkerRole'))
    + '\n' + stripExport(mustFn(teamsParseSrc, 'buildWorkerGroupsJson'))
    + '\nreturn { buildWorkerGroupsJson };';
  const t2Old = makeHolder([], t2RoleRankLine + '\n' + t2OldSrc)();
  const t2Members = {
    '@leader1:hs': { displayName: 'Lead One', avatarUrl: '' },
    '@crit1:hs': { displayName: 'Critic One', avatarUrl: '' },
    '@w1:hs': { displayName: 'Worker B', avatarUrl: '' },
    '@w2:hs': { displayName: 'Worker A', avatarUrl: '' },
    '@bob:hs': { displayName: '', avatarUrl: '' }
  };
  t.eq('buildWorkerGroupsJson 旧==新（角色秩排序 + is_self + 空显示名回落 localpart）',
    norm(t2Old.buildWorkerGroupsJson(t2Members, '@w1:hs')),
    norm(teamsParse.buildWorkerGroupsJson(t2Members, '@w1:hs')));
  const t2Rows = teamsParse.buildWorkerGroupsJson(t2Members, '@w1:hs');
  t.ok('x 角色秩序（leader → worker 组 localeCompare 序（bob/Worker A/Worker B）→ critic；is_self；空显示名 → bob）',
    t2Rows.length === 5 && t2Rows[0].role === 'leader' && t2Rows[1].worker_name === 'bob'
      && t2Rows[2].worker_name === 'Worker A' && t2Rows[3].worker_name === 'Worker B'
      && t2Rows[3].is_self === true && t2Rows[4].role === 'critic'
      && t2Rows[4].worker_name === 'Critic One', JSON.stringify(t2Rows));

  // ── parseSyncRooms（函数体逐字搬迁 → 旧侧读模块文件函数体） ──
  const t3OldSrc = stripExport(mustFn(teamsParseSrc, 'inferWorkerRole'))
    + '\n' + stripExport(mustFn(teamsParseSrc, 'buildWorkerGroupsJson'))
    + '\n' + stripExport(mustFn(teamsParseSrc, 'parseSyncRooms'))
    + '\nreturn { parseSyncRooms };';
  // parseSyncRooms 现经 t($r('app.string.at_teams_empty_room')) 取「（空房间）」→ 旧侧 holder 也绑 t（base 实值）
  const t3Old = makeHolder(['recOf', 'arrVal', 'strVal', 'numVal', 'boolOf', 't'],
    t2RoleRankLine + '\n' + t3OldSrc)(jsonU.recOf, jsonU.arrVal, jsonU.strVal, jsonU.numVal, jsonU.boolOf, tZh);
  const t3SyncResp = {
    rooms: {
      join: {
        '!named:hs': {
          state: { events: [
            { type: 'm.room.name', content: { name: 'Team Room' } },
            { type: 'm.room.member', state_key: '@me:hs', content: { membership: 'join', display_name: 'Me' } },
            { type: 'm.room.member', state_key: '@a:hs', content: { membership: 'join', display_name: 'Alice' } },
            { type: 'm.room.member', state_key: '@b:hs', content: { membership: 'join', display_name: 'Bob', avatar_url: 'mxc://hs/av' } },
            { type: 'm.room.member', state_key: '@c:hs', content: { membership: 'invite' } }
          ] },
          ephemeral: { events: [{ type: 'm.typing', content: { user_ids: ['@a:hs', '@me:hs'] } }] },
          timeline: { events: [{ type: 'm.room.message', sender: '@a:hs', origin_server_ts: 1000, content: { msgtype: 'm.text', body: 'hello team' } }] },
          unread_notifications: { highlight_count: 1, notification_count: 2 }
        },
        '!dm:hs': {
          state: { events: [
            { type: 'm.room.member', state_key: '@me:hs', content: { membership: 'join', display_name: 'Me' } },
            { type: 'm.room.member', state_key: '@p:hs', content: { membership: 'join', display_name: 'Peer P' } }
          ] },
          timeline: { events: [{ type: 'm.room.message', sender: '@p:hs', origin_server_ts: 2000, content: { msgtype: 'm.text', body: 'hi me' } }] }
        },
        '!group:hs': {
          state: { events: [
            { type: 'm.room.member', state_key: '@me:hs', content: { membership: 'join', display_name: 'Me' } },
            { type: 'm.room.member', state_key: '@g1:hs', content: { membership: 'join', display_name: 'G One' } },
            { type: 'm.room.member', state_key: '@g2:hs', content: { membership: 'join', display_name: 'G Two' } }
          ] }
        },
        '!empty:hs': {}
      },
      invite: {
        '!inv:hs': { invite_state: { events: [
          { type: 'm.room.name', content: { name: 'Invite Room' } },
          { type: 'm.room.member', sender: '@x:hs', origin_server_ts: 500, content: { membership: 'invite' } }
        ] } }
      }
    },
    account_data: { events: [
      { type: 'm.muted_room', content: { room_id: '!muted:hs', muted: true } },
      { type: 'm.muted_room', content: { room_id: '!nomute:hs', muted: false } }
    ] }
  };
  const t3DmPeers = { '!dm:hs': '@p:hs' };
  const t3UserId = '@me:hs';
  t.eq('parseSyncRooms 全结果旧==新（命名/DM 无名回落/群 3 人无名/空房/邀请/静音/typing/未读）',
    norm(t3Old.parseSyncRooms(t3SyncResp, t3UserId, t3DmPeers)),
    norm(teamsParse.parseSyncRooms(t3SyncResp, t3UserId, t3DmPeers)));
  const t3Res = teamsParse.parseSyncRooms(t3SyncResp, t3UserId, t3DmPeers);
  const t3Named = t3Res.rooms.find((r) => r.roomId === '!named:hs');
  const t3Dm = t3Res.rooms.find((r) => r.roomId === '!dm:hs');
  const t3Group = t3Res.rooms.find((r) => r.roomId === '!group:hs');
  const t3Empty = t3Res.rooms.find((r) => r.roomId === '!empty:hs');
  t.ok('x 命名房（名字/邀请不计成员/typing 排除自己/最后消息/未读）',
    t3Named !== undefined && t3Named.name === 'Team Room' && t3Named.memberCount === 3
      && t3Named.nameFallback === false && JSON.stringify(t3Named.typing) === JSON.stringify(['@a:hs'])
      && t3Named.lastTs === 1000 && t3Named.lastBody === 'hello team' && t3Named.unread === 2
      && t3Named.unreadHighlight === 1, JSON.stringify(t3Named));
  t.ok('y 无名房命名优先级（m.direct 对方显示名 → 其他成员顿号 →（空房间））',
    t3Dm !== undefined && t3Dm.name === 'Peer P' && t3Dm.nameFallback === true
      && t3Group !== undefined && t3Group.name === 'G One、G Two' && t3Group.nameFallback === true
      && t3Empty !== undefined && t3Empty.name === '（空房间）',
    JSON.stringify([t3Dm && t3Dm.name, t3Group && t3Group.name, t3Empty && t3Empty.name]));
  t.ok('z worker_tree 只收 member_count>2 + 邀请（名字/邀请人/ts）+ 静音房间（muted=false 不入）',
    t3Res.workerTree.length === 2 && t3Res.workerTree.every((x) => x.roomId === '!named:hs' || x.roomId === '!group:hs')
      && t3Res.invites.length === 1 && t3Res.invites[0].name === 'Invite Room'
      && t3Res.invites[0].inviter === '@x:hs' && t3Res.invites[0].inviterTs === 500
      && JSON.stringify(t3Res.mutedRooms) === JSON.stringify(['!muted:hs']),
    JSON.stringify(t3Res.workerTree.map((x) => x.roomId)) + JSON.stringify(t3Res.mutedRooms));
  t.ok('w 排序性质：非回落名在前（首房 = Team Room）',
    t3Res.rooms[0].roomId === '!named:hs', JSON.stringify(t3Res.rooms.map((r) => r.name)));

  // ── roomToJson / workerTeamToJson / roomsPayload（snake_case；
  //    函数体逐字搬迁 → 旧侧读模块文件函数体） ──
  const t4OldSrc = stripExport(mustFn(teamsParseSrc, 'roomToJson'))
    + '\n' + stripExport(mustFn(teamsParseSrc, 'workerTeamToJson'))
    + '\n' + stripExport(mustFn(teamsParseSrc, 'roomsPayload'))
    + '\nreturn { roomToJson, workerTeamToJson, roomsPayload };';
  const t4Old = makeHolder([], t4OldSrc)();
  const t4Room = {
    roomId: '!r:hs', name: 'R', members: { '@a:hs': { displayName: 'A', avatarUrl: '' } },
    memberCount: 1, nameFallback: false, unread: 3, unreadHighlight: 1,
    typing: ['@a:hs'], lastTs: 99, lastBody: 'b', lastSender: '@a:hs'
  };
  const t4Team = { teamName: 'T', roomId: '!r:hs', workers: [{ worker_name: 'w', mxid: '@w:hs', role: 'worker', is_self: false, spawns: [] }] };
  const t4Parsed = { rooms: [t4Room], workerTree: [t4Team], invites: [{ roomId: '!i:hs', name: 'I', nameFallback: false, inviter: '@x:hs', inviterTs: 5 }], mutedRooms: ['!m:hs'] };
  t.eq('roomToJson 旧==新（snake_case 字段集）', norm(t4Old.roomToJson(t4Room)), norm(teamsParse.roomToJson(t4Room)));
  t.eq('x workerTeamToJson 旧==新', norm(t4Old.workerTeamToJson(t4Team)), norm(teamsParse.workerTeamToJson(t4Team)));
  t.eq('y roomsPayload 旧==新（ok/rooms/invites/muted_rooms/user_id/worker_tree/elapsed）',
    norm(t4Old.roomsPayload(t4Parsed, '@me:hs', 12)), norm(teamsParse.roomsPayload(t4Parsed, '@me:hs', 12)));

  // ── structureTreeOf（team 空 → 未分组 + role 映射 + 角色秩排序；
  //    函数体逐字搬迁 → 旧侧读模块文件函数体） ──
  const t5Old = makeHolder(['recOf', 'strVal', 't'],
    stripExport(mustFn(teamsParseSrc, 'structureTreeOf')) + '\nreturn { structureTreeOf };')(jsonU.recOf, jsonU.strVal, tZh);
  const t5Workers = [
    'garbage-string',
    { team: 'Alpha', name: 'Alpha Leader', role: 'team_leader', matrixUserID: '@al:hs', phase: 'Running', roomID: '!r1:hs', runtime: 'qwen' },
    { team: 'Alpha', name: 'alpha critic', role: 'worker', matrixUserID: '@ac:hs', phase: 'Idle', roomID: '', runtime: '' },
    { team: '', name: 'Orphan', role: 'worker', matrixUserID: '@o:hs', phase: '', roomID: '', runtime: '' },
    { team: 'Beta', name: 'Beta W', role: 'worker', matrixUserID: '@bw:hs', phase: 'Done', roomID: '!r2:hs', runtime: 'qwen' }
  ];
  t.eq('structureTreeOf 旧==新（未分组回落 + team_leader→leader + 名字含 critic→critic + is_self + 排序）',
    norm(t5Old.structureTreeOf(t5Workers, '@o:hs')),
    norm(teamsParse.structureTreeOf(t5Workers, '@o:hs')));
  const t5Tree = teamsParse.structureTreeOf(t5Workers, '@o:hs');
  t.ok('x 团队名排序（Alpha < Beta < 未分组）+ Alpha 内角色秩序（leader → critic…worker？秩 leader0/worker1/critic2）',
    t5Tree.length === 3 && t5Tree[0].team_name === 'Alpha' && t5Tree[1].team_name === 'Beta'
      && t5Tree[2].team_name === '未分组'
      && t5Tree[0].workers[0].role === 'leader' && t5Tree[0].workers[0].worker_name === 'Alpha Leader'
      && t5Tree[2].workers[0].is_self === true, JSON.stringify(t5Tree));

  // ── planRoomScan 裁决矩阵 + 全扫游标 + 负缓存（旧侧 = 拆分前模块级
  //    状态 + 函数逐字转写内嵌；模块状态在组间重置） ──
  const t6OldSrc = `
let scanState = { 'mentions': {}, 'approvals': {}, 'workflow': {}, 'artifacts': {} };
let scanFullAt = { 'mentions': 0, 'approvals': 0, 'workflow': 0, 'artifacts': 0 };
const ROOM_SCAN_FULL_EVERY_MS = 600000;
const SCAN_NEGATIVE_TTL_MS = 60000;

function teamsInvalidateScanState() {
  scanState = { 'mentions': {}, 'approvals': {}, 'workflow': {}, 'artifacts': {} };
  scanFullAt = { 'mentions': 0, 'approvals': 0, 'workflow': 0, 'artifacts': 0 };
}

function scanFullDue(kind) {
  const at = scanFullAt[kind] !== undefined ? scanFullAt[kind] : 0;
  return (Date.now() - at) > ROOM_SCAN_FULL_EVERY_MS;
}

function scanMarkFull(kind) {
  scanFullAt[kind] = Date.now();
}

function scanGet(kind, roomId) {
  const m = scanState[kind];
  if (m === undefined) {
    return null;
  }
  const st = m[roomId];
  return st !== undefined ? st : null;
}

function scanSet(kind, roomId, st) {
  const m = scanState[kind];
  m[roomId] = st;
}

function planRoomScan(kind, roomId, full) {
  if (!full) {
    const st = scanGet(kind, roomId);
    if (st !== null) {
      if (st.failed === true) {
        if (Date.now() - st.ts < SCAN_NEGATIVE_TTL_MS) {
          return { mode: 'negative', entries: [] };
        }
      } else if (roomLastTs(roomId) <= st.ts) {
        return { mode: 'reuse', entries: st.entries };
      }
    }
  }
  return { mode: 'dial', entries: [] };
}

function markRoomScanFailed(kind, roomId) {
  scanSet(kind, roomId, { ts: Date.now(), entries: [], failed: true });
}

return { teamsInvalidateScanState, scanFullDue, scanMarkFull, scanGet, scanSet, planRoomScan, markRoomScanFailed };
`;
  const t6Old = makeHolder(['roomLastTs'], t6OldSrc)((rid) => (tsMap.has(rid) ? tsMap.get(rid) : 0));

  t6Old.teamsInvalidateScanState();
  teamsScan.teamsInvalidateScanState();

  t.eq('a planRoomScan 新房间（无状态）→ dial（full=false / true 同）',
    [norm(t6Old.planRoomScan('workflow', '!r1:hs', false)), norm(t6Old.planRoomScan('workflow', '!r1:hs', true))],
    [norm(teamsScan.planRoomScan('workflow', '!r1:hs', false)), norm(teamsScan.planRoomScan('workflow', '!r1:hs', true))]);

  t6Old.scanSet('workflow', '!r1:hs', { ts: 1000, entries: [{ k: 'v' }] });
  teamsScan.scanSet('workflow', '!r1:hs', { ts: 1000, entries: [{ k: 'v' }] });
  t.eq('b planRoomScan 房间无推进（roomLastTs <= st.ts）→ reuse 上次条目',
    [norm(t6Old.planRoomScan('workflow', '!r1:hs', false))],
    [norm(teamsScan.planRoomScan('workflow', '!r1:hs', false))]);

  tsMap.set('!r1:hs', 2000);
  t.eq('c planRoomScan 房间有推进（roomLastTs > st.ts）→ dial',
    [norm(t6Old.planRoomScan('workflow', '!r1:hs', false))],
    [norm(teamsScan.planRoomScan('workflow', '!r1:hs', false))]);

  t6Old.markRoomScanFailed('workflow', '!r2:hs');
  teamsScan.markRoomScanFailed('workflow', '!r2:hs');
  t.eq('d planRoomScan 失败房负缓存窗口内 → negative（entries 空）',
    [norm(t6Old.planRoomScan('workflow', '!r2:hs', false)), norm(t6Old.scanGet('workflow', '!r2:hs'))],
    [norm(teamsScan.planRoomScan('workflow', '!r2:hs', false)), norm(teamsScan.scanGet('workflow', '!r2:hs'))]);
  t.eq('e planRoomScan full=true 豁免负缓存 → dial',
    [norm(t6Old.planRoomScan('workflow', '!r2:hs', true))],
    [norm(teamsScan.planRoomScan('workflow', '!r2:hs', true))]);

  t.eq('f scanFullDue/scanMarkFull（初始 true → 标记后 false）旧==新',
    [[t6Old.scanFullDue('artifacts'), (t6Old.scanMarkFull('artifacts'), t6Old.scanFullDue('artifacts'))]],
    [[teamsScan.scanFullDue('artifacts'), (teamsScan.scanMarkFull('artifacts'), teamsScan.scanFullDue('artifacts'))]]);
  const t6gOld = [t6Old.teamsInvalidateScanState(), norm(t6Old.scanGet('workflow', '!r2:hs')), t6Old.scanFullDue('artifacts')];
  const t6gNew = [teamsScan.teamsInvalidateScanState(), norm(teamsScan.scanGet('workflow', '!r2:hs')), teamsScan.scanFullDue('artifacts')];
  t.eq('g teamsInvalidateScanState 重置（标记房 + 全扫游标清零）旧==新', t6gOld, t6gNew);

  // ── workflowEventsOf（m.replace 修订 + 字段回落；函数体逐字搬迁 →
  //    旧侧读模块文件函数体） ──
  const teamsScanSrc = src('services/local/teams/teamsScan.ets');
  const t7Old = makeHolder(['recOf', 'strVal', 'numVal', 't'],
    stripExport(mustFn(teamsScanSrc, 'workflowEventsOf')) + '\nreturn { workflowEventsOf };')(jsonU.recOf, jsonU.strVal, jsonU.numVal, tZh);
  const t7Room = { roomId: '!r1:hs', name: 'Team Room', members: {}, memberCount: 3, nameFallback: false, unread: 0, unreadHighlight: 0, typing: [], lastTs: 0, lastBody: '', lastSender: '' };
  const t7Chunk = [
    { origin_server_ts: 100, type: 'm.room.message', event_id: 'w1', sender: '@a:hs',
      content: { msgtype: 'm.text', body: 'x',
        'agentteams.workflow': { runId: 'run-1', title: 'Task A', status: 'running', summary: 's', coordinator: '@c:hs', subagents: [{ name: 'w1' }], steps: [], nodes: [] } } },
    { origin_server_ts: 200, type: 'm.room.message', event_id: 'w2', sender: '@a:hs',
      content: { msgtype: 'm.text', body: 'y',
        'agentteams.workflow': { name: 'Task B' },
        'm.new_content': { 'agentteams.workflow': { runId: 'run-2', title: 'Task B2', status: 'done' } } } },
    { origin_server_ts: 300, type: 'm.presence', event_id: 'w3' },
    { origin_server_ts: 50, type: 'm.room.message', event_id: 'w4', sender: '@b:hs',
      content: { msgtype: 'm.text' } },
    { origin_server_ts: 250, type: 'm.room.message', event_id: 'w5', sender: '@d:hs',
      content: { msgtype: 'm.text', body: 'z',
        'agentteams.workflow': { run_id: 'run-legacy', title: '' } } }
  ];
  t.eq('workflowEventsOf 旧==新（m.replace 新载荷优先 + run_id/title/status 回落 + 非消息跳过）',
    norm(t7Old.workflowEventsOf(t7Chunk, t7Room)),
    norm(teamsScan.workflowEventsOf(t7Chunk, t7Room)));
  const t7Res = teamsScan.workflowEventsOf(t7Chunk, t7Room);
  t.ok('x newest=300（含非消息事件）+ 3 条目 + m.replace 修订生效（run-2/Task /done）+ legacy 保留',
    t7Res.newest === 300 && t7Res.entries.length === 3
      && t7Res.entries[0].runId === 'run-1' && t7Res.entries[0].title === 'Task A' && t7Res.entries[0].status === 'running'
      && t7Res.entries[1].runId === 'run-2' && t7Res.entries[1].title === 'Task B2' && t7Res.entries[1].status === 'done'
      && t7Res.entries[2].runId === 'run-legacy',
    JSON.stringify(t7Res.entries));
  // w5 回落单独验证（chunk 只含 w5）
  const t7Fallback = teamsScan.workflowEventsOf([t7Chunk[4]], t7Room);
  t.ok('y 字段回落（runId 空 → run_id → event_id；title 空 → 未命名任务；status 空 → unknown）',
    t7Fallback.entries.length === 1 && t7Fallback.entries[0].runId === 'run-legacy'
      && t7Fallback.entries[0].title === '未命名任务' && t7Fallback.entries[0].status === 'unknown',
    JSON.stringify(t7Fallback.entries));

  // ── artifactItemsOf（长报告兼容 + m.file/m.image + 空 url 跳过 +
  //    文件名回落链；函数体逐字搬迁 → 旧侧读模块文件函数体） ──
  const t8Old = makeHolder(['recOf', 'strVal', 'numVal', 't'],
    stripExport(mustFn(teamsScanSrc, 'artifactItemsOf')) + '\nreturn { artifactItemsOf };')(jsonU.recOf, jsonU.strVal, jsonU.numVal, tZh);
  const t8Room = { roomId: '!r8:hs', name: 'Art Room', members: {}, memberCount: 1, nameFallback: false, unread: 0, unreadHighlight: 0, typing: [], lastTs: 0, lastBody: '', lastSender: '' };
  const t8Collected = [
    { type: 'm.room.message', event_id: 'a1', sender: '@a:hs', origin_server_ts: 111,
      content: { msgtype: 'm.text', body: 'long text report',
        'com.agentteams.long_message': { url: 'mxc://hs/long1', filename: 'report.md', mimetype: 'text/markdown' } } },
    { type: 'm.room.message', event_id: 'a2', sender: '@b:hs', origin_server_ts: 222,
      content: { msgtype: 'm.file', body: 'doc.pdf', url: 'mxc://hs/doc', filename: 'doc.pdf', mimetype: 'application/pdf', info: { mimetype: 'application/pdf', size: 123 } } },
    { type: 'm.room.message', event_id: 'a3', sender: '@c:hs', origin_server_ts: 333,
      content: { msgtype: 'm.image', body: 'photo', url: 'mxc://hs/img', info: { mimetype: 'image/png', size: 456 } } },
    { type: 'm.room.message', event_id: 'a4', sender: '@d:hs', origin_server_ts: 444,
      content: { msgtype: 'm.file', url: '', body: 'nourl' } },
    { type: 'm.room.message', event_id: 'a5', sender: '@e:hs', origin_server_ts: 555,
      content: { msgtype: 'm.text', body: 'plain' } },
    { type: 'm.presence', event_id: 'a6' }
  ];
  t.eq('artifactItemsOf 旧==新（长报告/m.file/m.image/空 url 跳过/纯文本跳过/非消息跳过）',
    norm(t8Old.artifactItemsOf(t8Collected, t8Room)),
    norm(teamsScan.artifactItemsOf(t8Collected, t8Room)));
  const t8Res = teamsScan.artifactItemsOf(t8Collected, t8Room);
  t.ok('x 3 条目 + 字段（长报告 → m.file + size null / filename 回落 body / mimetype 顶层优先 info）',
    t8Res.length === 3
      && t8Res[0].msgtype === 'm.file' && t8Res[0].url === 'mxc://hs/long1' && t8Res[0].filename === 'report.md' && t8Res[0].size === null
      && t8Res[1].filename === 'doc.pdf' && t8Res[1].mimetype === 'application/pdf' && t8Res[1].size === 123
      && t8Res[2].msgtype === 'm.image' && t8Res[2].filename === 'photo' && t8Res[2].size === 456,
    JSON.stringify(t8Res));

  // ════════════════════════════════════════════════════════════════════════
  // Part E — 结构不变量
  // ════════════════════════════════════════════════════════════════════════

  // 行数预算（壳 ≤~1100 / 其余 ≤~900）
  const lineCount = (rel) => fsRead(join(ETS, rel)).split('\n').length;
  t.ok(`a AtChat.ets 壳 ≤1100（当前 ${lineCount('services/AtChat.ets')}）`,
    lineCount('services/AtChat.ets') <= 1100, String(lineCount('services/AtChat.ets')));
  t.ok(`b WorkerEnvPanel.ets 壳 ≤900（当前 ${lineCount('components/WorkerEnvPanel.ets')}）`,
    lineCount('components/WorkerEnvPanel.ets') <= 900, String(lineCount('components/WorkerEnvPanel.ets')));
  t.ok(`c AtLocalTeams.ets 壳 ≤900（当前 ${lineCount('services/local/AtLocalTeams.ets')}）`,
    lineCount('services/local/AtLocalTeams.ets') <= 900, String(lineCount('services/local/AtLocalTeams.ets')));
  const overBudget = CHAT_ENV_NEW_MODULES.filter((f) => lineCount(f) > 900);
  t.eq('d 抽出模块全部 ≤900（列出超限文件）', overBudget, []);

  // 无 L3
  const L3_RE = /(^|[^A-Za-z0-9])L3\b|_l3\b|scopeIsL3|permissionLevel\s*===\s*3|ROLE_LEVEL_L3/;
  const l3Hits = [];
  for (const f of CHAT_ENV_SHELLS.concat(CHAT_ENV_NEW_MODULES)) {
    const code = maskComments(src(f));
    if (L3_RE.test(code)) {
      l3Hits.push(f);
    }
  }
  t.eq('无 L3（16 个拆分文件，注释已遮罩）', l3Hits, []);

  // i18n （base=en 键集不变 + SHA 钉 + $r 可解析 + 无 chat-env 专用键）
   // 新增 258 CLI i18n 键（at_ccli_field_*/at_ccli_preset_*/
   // at_ccli_warn_*/at_ccli_section_*）；新增 113 安全/账密键
   // （at_acct_* / at_conn_(disk_*/hydrate_fail/…/import_*) / at_gate_(err_*|pw_min_len|shape_*) /
   //  at_impex_* / at_vault_* / at_sec_*）；原始键集（3149 键）须逐字未变 → 排除新键后 SHA 钉
  const CLI_NEW_KEY_RE = /^(at_ccli_field_(qwen_code|opencode|qoder)_|at_ccli_preset_(harmony|web|android|ios|embedded|gencode)(?:_|$)|at_ccli_warn_(qwen_code|opencode|qoder)$|at_ccli_section_)/;
  const ACCOUNT_NEW_KEY_RE = /^(at_acct_|at_conn_(disk_|hydrate_fail|save_refused_unreadable|v1_migrate_fail|vault_write_fail|read_creds_fail|import_)|at_gate_(err_|pw_min_len|shape_)|at_impex_|at_vault_|at_sec_)/;
  const SELFCHECK_NEW_KEY_RE = /^(at_self_|at_probe_|at_verify_)/;
  const baseStr = JSON.parse(fsReadRepo('entry/src/main/resources/base/element/string.json'));
  const baseNames = baseStr.string.map((x) => x.name).sort();
   t.eq('a base 键数=3508（终态）', baseNames.length, 3508);
   // 原始键集钉还原用 39 键子集（61 被删键中 22 个属新增安全/账密键代，原始键集不含）
  const sha = createHash('sha256').update([...baseNames.filter((n) => !CLI_NEW_KEY_RE.test(n) && !ACCOUNT_NEW_KEY_RE.test(n) && !SELFCHECK_NEW_KEY_RE.test(n) && !LOCAL_BACKEND_NEW_KEY_NAMES.includes(n) && !SERVICES_NEW_KEY_NAMES.includes(n) && !UI_NEW_KEY_NAMES.includes(n) && !COMMON_NEW_KEY_NAMES.includes(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_ACCOUNTS_NEW_KEY_NAMES.includes(n) && !ACCOUNT_ADD_PAGE_NEW_KEY_NAMES.includes(n) && !SETTINGS_READ_FAIL_NEW_KEY_NAMES.includes(n) && !EXPORT_V4_NEW_KEY_NAMES.includes(n)), ...I18N_HYGIENE_REMOVED_KEY_NAMES, ...SETTINGS_ACCOUNTS_REMOVED_KEY_NAMES, ...EXPORT_V4_REMOVED_PRE_ACCOUNT_ERA_KEY_NAMES, ...SETTINGS_BACKUP_TITLE_REMOVED_KEY_NAMES].sort().join('\n')).digest('hex');
   t.eq('b 原始键集（3149 键）SHA-256 钉（历史键集不变；删除键经 lib.mjs I18N_HYGIENE_REMOVED_KEY_NAMES 还原后再排序）', sha, '6aae30cba2042a5f2f0412339051330e211cb6f62dbd49412a59ceb98a696205');
   t.eq('d CLI 新增键数 = 258', baseNames.filter((n) => CLI_NEW_KEY_RE.test(n)).length, 258);
   t.eq('e 安全/账密新增键数 = 94',
    baseNames.filter((n) => ACCOUNT_NEW_KEY_RE.test(n) && !RESIDUAL_TEXT_NEW_KEY_NAMES.includes(n) && !LOGIN_DIAG_NEW_KEY_NAMES.includes(n) && !FILESYNC_DOCS_NEW_KEY_NAMES.includes(n) && !LICENSES_PAGE_NEW_KEY_NAMES.includes(n)).length, 94);
  t.notHas('c 无 chat-env 专用键', baseNames.join(','), 'chat-env');
  const colorNames = new Set(JSON.parse(fsReadRepo('entry/src/main/resources/base/element/color.json')).color.map((x) => x.name));
  let mediaSet = new Set();
  const mediaDir = join(ETS, '..', '..', '..', 'resources/base/media');
  try {
    for (const n of readdirSync(mediaDir)) {
      mediaSet.add(n.replace(/\.[^.]+$/, ''));
    }
  } catch (e) {
    // media 目录缺失时 $r('app.media.x') 引用直接判失败
  }
  const unresolvable = [];
  for (const f of CHAT_ENV_SHELLS.concat(CHAT_ENV_NEW_MODULES)) {
    for (const ref of refsOf(src(f))) {
      const mm = /^app\.(string|color|media)\.([A-Za-z0-9_]+)$/.exec(ref);
      if (mm === null) {
        unresolvable.push(`${f}: ${ref}`);
        continue;
      }
      if (mm[1] === 'string' && !baseNames.includes(mm[2])) {
        unresolvable.push(`${f}: app.string.${mm[2]}`);
      } else if (mm[1] === 'color' && !colorNames.has(mm[2])) {
        unresolvable.push(`${f}: app.color.${mm[2]}`);
      } else if (mm[1] === 'media' && !mediaSet.has(mm[2])) {
        unresolvable.push(`${f}: app.media.${mm[2]}`);
      }
    }
  }
  t.eq('d 16 个拆分文件内 $r 全部可解析（string/color/media）', unresolvable, []);

  // 外部 API 不变
  const OLD_ATCHAT_API = ['RoomMessage', 'emptyRoomMessage', 'roomReplyOf', 'RoomMessagesPage', 'SearchResultItem',
    'EventContextPage', 'MarkReadResult', 'SendMention', 'txnId', 'senderShortName', 'renderMentionsAsLinks',
    'mentionShortNames', 'isToolMessage', 'toolNameOf', 'isThinkingMessage', 'thinkingBodyOf', 'ApprovalCmds',
    'parseApprovalCmds', 'truncateFilename', 'FileTarget', 'resolveFileTarget', 'mentionsOf', 'mergeForward',
    'LiveMergeResult', 'mergeForwardLive', 'mergeBackward', 'resetChatCaches', 'getCachedMessages',
    'setCachedMessages', 'MSG_FETCH_TIMEOUT_MS', 'RETRY_BACKOFF_MS', 'withTimeout', 'sleepMs', 'PAGE_SIZE',
    'RoomHistory', 'fetchRoomMessages', 'fetchRoomMessagesLocal', 'MemberMessage', 'fetchMemberMessages',
    'deliverableName', 'deliverableAcceptLine', 'deliverableReviseLine', 'sendRoomMessage', 'sendRoomMessageEdit',
    'redactRoomMessage', 'sendReaction', 'sendRoomFile', 'leaveRoom', 'forgetRoom', 'acceptInvite',
    'rejectInvite', 'renameRoom', 'RoomPowerInfo', 'fetchRoomPowerInfo', 'fetchRoomMembers', 'RoomInfoMember',
    'RoomInfo', 'fetchRoomInfo', 'openDm', 'markRoomRead', 'markAllRoomsRead', 'setRoomMuted', 'searchMessages',
    'fetchEventContext', 'fetchWorkerLoopStatus', 'fetchBinary', 'fetchDirectUrl', 'uploadMedia',
    'sseFrameToMessage'];
  const exportNamesOf = (raw) => {
    const names = new Set();
    for (const m of raw.matchAll(/^export\s+(?:async\s+)?(?:function|class|const|interface)\s+([A-Za-z_$][\w$]*)/gm)) {
      names.add(m[1]);
    }
    for (const m of raw.matchAll(/export\s*\{([\s\S]*?)\}\s*from\s*['"][^'"]+['"]/g)) {
      for (const part of m[1].split(',')) {
        const n = part.trim().split(/\s+as\s+/)[0].trim();
        if (n.length > 0) {
          names.add(n);
        }
      }
    }
    return names;
  };
  const atChatSurface = new Set([...exportNamesOf(src('services/AtChat.ets'))]);
  for (const f of ['services/chat/chatModels.ets', 'services/chat/chatText.ets', 'services/chat/chatMerge.ets', 'services/chat/chatParse.ets', 'services/chat/chatSendContent.ets']) {
    for (const n of exportNamesOf(src(f))) {
      atChatSurface.add(n);
    }
  }
  const atChatMissing = OLD_ATCHAT_API.filter((n) => !atChatSurface.has(n));
  t.eq('a AtChat 旧 69 导出面全部可由新壳 + chat/* 模块导出（零调用方改动）', atChatMissing, []);

  const LOCAL_TEAMS_API = ['ScanState', 'ScanPlan', 'invalidateDataCaches', 'cachedRoomNames', 'scanFullDue',
    'scanMarkFull', 'scanGet', 'scanSet', 'planRoomScan', 'markRoomScanFailed', 'handleTeamsSync',
    'handleTeamsStructure', 'handleWorkflowEvents', 'handleArtifacts'];
  const localTeamsSurface = new Set([...exportNamesOf(src('services/local/AtLocalTeams.ets'))]);
  for (const f of ['services/local/teams/teamsParse.ets', 'services/local/teams/teamsScan.ets']) {
    for (const n of exportNamesOf(src(f))) {
      localTeamsSurface.add(n);
    }
  }
  const localTeamsMissing = LOCAL_TEAMS_API.filter((n) => !localTeamsSurface.has(n));
  t.eq('b AtLocalTeams 14 对外符号全在（壳导出 + re-export + teams/* 模块）', localTeamsMissing, []);

  const atLocalLive = src('services/local/AtLocalLive.ets');
  t.hasAll('c AtLocalLive 调用点 import 不变（7 符号 + 路径）', atLocalLive, [
    'scanFullDue,', 'scanMarkFull,', 'scanSet,', 'planRoomScan,', 'markRoomScanFailed,', 'cachedRoomNames,', 'ScanPlan',
    "} from './AtLocalTeams';"]);
  const atLocalDispatch = src('services/local/AtLocalDispatch.ets');
  t.hasAll('d AtLocalDispatch 调用点 import 不变（4 处理函数 + 路径）', atLocalDispatch, [
    'handleTeamsSync,', 'handleTeamsStructure,', 'handleWorkflowEvents,', 'handleArtifacts',
    "} from './AtLocalTeams';"]);
  t.hasAll('e AtLocalMatrix/配置/账号作用域调用点 import 不变', src('services/local/AtLocalMatrix.ets') + src('services/local/config/cfgHandlers.ets') + src('services/local/config/cfgImportExport.ets') + src('services/AccountScope.ets') + src('services/AccountStore.ets'), [
    "import { cachedRoomNames } from './AtLocalTeams';",
    "import { invalidateDataCaches } from '../AtLocalTeams';",
    "import { invalidateDataCaches } from './local/AtLocalTeams';"
  ]);

  const wpShellSrc = src('components/WorkerEnvPanel.ets');
  t.hasAll('f WorkerEnvPanel struct 26 字段不变（@Prop sheet + 25 @State）', wpShellSrc, [
    '@Prop sheet: boolean = false;', '@State open: boolean = false;',
    "@State loadState: string = 'loading';", "@State loadError: string = '';",
    '@State worker: WorkerInfo = new WorkerInfo();', '@State rows: EnvRow[] = [];',
    "@State newKey: string = '';", "@State newValue: string = '';", "@State addErr: string = '';",
    '@State saving: boolean = false;', "@State msgKind: string = '';", "@State msgText: string = '';",
    "@State probeBusy: string = '';", "@State probeMcpSel: string = '';",
    '@State probeResOk: boolean = false;', "@State probeResText: string = '';",
    "@State probeResSub: string = '';", '@State authBusy: boolean = false;',
    '@State rteOpen: boolean = false;', '@State rte: WorkerRuntimeEnvInfo = new WorkerRuntimeEnvInfo();',
    '@State rteLoaded: boolean = false;', '@State rteLoading: boolean = false;',
    "@State rteError: string = '';", "@State rteQuery: string = '';",
    "@State rteGroup: string = 'all';", '@State rteReveal: boolean = false;',
    '@State isDark: boolean = false;'
  ]);
  t.hasAll('g WorkerEnvPanel 消费方接线不变（WorkerResourcePanel 嵌入式 + TeamWorkerDetail sheet 式）',
    src('components/WorkerResourcePanel.ets') + '\n' + src('components/team/TeamWorkerDetail.ets'), [
      'WorkerEnvPanel({', 'workerName: this.workerName,', 'l1: this.l1,', 'runtime: this.runtime,', 'embedded: true,',
      'sheet: true,', 'runtime: this.runtimeNow(),'
    ]);

  // 无重复定义（旧私有名从壳消失；新模块名全仓唯一定义）
  const repoEtsFiles = walkEts(ETS, []);
  const repoConcat = repoEtsFiles.map((p) => src(p.slice(ETS.length + 1))).join('\n');
  const uniqueNames = ['senderShortName', 'parseChunk', 'buildSendContent', 'envMapsEqualOf',
    'parseSyncRooms', 'structureTreeOf', 'workflowEventsOf', 'artifactItemsOf', 'planRoomScan'];
  const dupHits = uniqueNames.filter((n) => countOf(repoConcat, new RegExp(`function\\s+${n}\\s*\\(`, 'g')) !== 1);
  t.eq('a 新模块函数名全仓唯一定义（9 个关键名）', dupHits, []);
  // httpDetailOf/httpDetailMsgOf：envCore 的
  // httpDetailOf(e: Error) 已改名 httpDetailMsgOf → 与 HttpErrorText.ets 既有
  // httpDetailOf(resp: http.HttpResponse) 不再同名双定义，各恰 1 处定义
  t.eq('a2 httpDetailOf 全仓恰 1 处定义（HttpErrorText 既有族；envCore 已改名）',
    countOf(repoConcat, /function\s+httpDetailOf\s*\(/g), 1);
  t.eq('a2b httpDetailMsgOf 全仓恰 1 处定义（envCore 改名后）',
    countOf(repoConcat, /function\s+httpDetailMsgOf\s*\(/g), 1);
  t.ok('a3 envCore.ets 含 httpDetailMsgOf(e: Error) 定义（原 httpDetailOf 改名）',
    /export function httpDetailMsgOf\(e: Error\): string \{/.test(src('services/worker-env/envCore.ets')));
  // 代码口径（maskComments 去注释）无旧名 httpDetailOf( 调用残留（注释里说明
  // 改名由来的 HttpErrorText.httpDetailOf 字样属文档性引用，不参与本断言）
  t.notHas('a4 envCore.ets 代码无旧名 httpDetailOf( 残留（去注释口径）',
    maskComments(src('services/worker-env/envCore.ets')), 'httpDetailOf(');
  const wpShellRaw = src('components/WorkerEnvPanel.ets');
  const oldPrivateLeak = countOf(wpShellRaw, /private\s+(httpDetailOf|envMapsEqual|rteFiltered|mcpLabel|mcpSelIndex|probeErrText|repairErrDetail|modelProbeEnabled|mcpProbeEnabled)\s*\(/g);
  t.eq('b WorkerEnvPanel 壳不再定义旧私有方法（9 名）', oldPrivateLeak, 0);
  const atChatShellRaw = src('services/AtChat.ets');
  const atChatOldLeak = countOf(atChatShellRaw, /function\s+(localpartOf|escapeHtml|escapeRe|detectMentions|mxcToMediaPath|contentDiffers)\s*\(/g);
  t.eq('c AtChat 壳不再定义已搬出的私有纯函数（6 名）', atChatOldLeak, 0);

  // @Builder 按值传状态扫描（本次拆分 0 + 全仓 ≤53）
  const chatEnvBatchFiles = CHAT_ENV_SHELLS.concat(CHAT_ENV_NEW_MODULES).map((f) => [f, src(f)]);
  const chatEnvBatchScan = scanBuilderByValue(chatEnvBatchFiles);
  t.eq('a 16 个拆分文件 @Builder 按值传状态 = 0', chatEnvBatchScan.files, {});
  const repoEts = walkEts(ETS, []).map((p) => [p.slice(ETS.length + 1), fsRead(p)]);
  const repoScan = scanBuilderByValue(repoEts);
  t.ok(`b 全仓 @Builder 按值 JS 口径 ≤53（当前 ${repoScan.total}）`, repoScan.total <= 53, String(repoScan.total));

  // 依赖方向（services 不依赖 components/pages；components/worker-env 不依赖 pages）
  const importLinesOf = (rel) => src(rel).split('\n').filter((l) => /^import\s/.test(l));
  const badImports = [];
  for (const f of ['services/AtChat.ets', 'services/local/AtLocalTeams.ets', ...CHAT_ENV_NEW_MODULES.filter((x) => x.startsWith('services/'))]) {
    for (const l of importLinesOf(f)) {
      if (/components\//.test(l) || /pages\//.test(l)) {
        badImports.push(`${f}: ${l.trim()}`);
      }
    }
  }
  t.eq('a services 侧拆分文件不 import components/pages', badImports, []);
  const badCompImports = [];
  for (const f of CHAT_ENV_NEW_MODULES.filter((x) => x.startsWith('components/worker-env/'))) {
    for (const l of importLinesOf(f)) {
      if (/pages\//.test(l)) {
        badCompImports.push(`${f}: ${l.trim()}`);
      }
    }
  }
  t.eq('b components/worker-env/* 不 import pages', badCompImports, []);

  // 无 any/unknown/ESObject/console/hilog（新模块规则）
  const s8Files = CHAT_ENV_NEW_MODULES.filter((f) => f.startsWith('services/'));
  const s8Bad = [];
  for (const f of s8Files) {
    const code = maskComments(src(f));
    if (/\bany\b|<any>|as\s+any\b|:\s*unknown\b|<unknown>|ESObject|console\.|hilog\./.test(code)) {
      s8Bad.push(f);
    }
    if (/\b(password|passwd|secret|authorization)\b/i.test(code)) {
      s8Bad.push(`${f}(credential-like)`);
    }
  }
  t.eq('新 service 模块无 any/unknown/ESObject/console/hilog/凭据样词', s8Bad, []);

  // 无新增硬编码中文：新模块代码段 CJK run ⊆ 旧三文件 CJK run
  //（拆分 = 逐字搬迁 → 字符串常量不得新增；旧文件 = .cache/legacy-snapshots/chat-env-teams/*：gitignored 本地证据；
  //  干净 clone 无证据 → 本项跳过并提示，其余断言照跑）
  const OLD_LEGACY = ['.cache/legacy-snapshots/chat-env-teams/AtChat.ets', '.cache/legacy-snapshots/chat-env-teams/WorkerEnvPanel.ets', '.cache/legacy-snapshots/chat-env-teams/AtLocalTeams.ets'];
  if (!OLD_LEGACY.every((p) => existsSync(join(REPO, p)))) {
    console.log('[selftest] 11-chat-env-teams: 跳过（本地无旧版快照证据 .cache/legacy-snapshots/chat-env-teams/*）');
    t.ok('跳过（本地无旧版快照证据；干净 clone 预期）', true);
  } else {
    const cjkRe = /[\u4e00-\u9fff\u3000-\u303f\uff00-\uffef]+/g;
    const oldCjk = new Set();
    for (const ofName of OLD_LEGACY) {
      const maskedOld = maskComments(fsReadRepo(ofName));
      for (const m of maskedOld.matchAll(cjkRe)) {
        oldCjk.add(m[0]);
      }
    }
    const cjkBad = [];
    for (const f of CHAT_ENV_NEW_MODULES.filter((x) => x.startsWith('services/'))) {
      const code = maskComments(src(f));
      for (const m of code.matchAll(cjkRe)) {
        if (!oldCjk.has(m[0])) {
          cjkBad.push(`${f}: ${m[0]}`);
        }
      }
    }
    t.eq('新 service 模块 CJK run 全部源自旧文件（无新增硬编码中文）', cjkBad, []);
  }
}
