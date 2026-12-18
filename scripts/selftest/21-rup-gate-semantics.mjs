/*
 * RUP 门语义钉（仓内耐久不变量，可长期复跑）。
 *
 * 口径：RUP 门表达式 = identity 感知启发式门（identity ok → 仅 level===1
 * 显 admin 面；identity 未定 → hasToken 启发式；identity 未定窗口 + 已配 admin
 * token 的「先显后纠」抖动 = 已知残余风险，后续版本处理）。
 * 本套件把门表达式 + teamScope 纯函数真值表一起钉住，
 * 防止门表达式或级别归一口径被悄悄改动。
 *
 * 口径（同套件 03 teamScope 段先例）：teamScope.ets 是 ArkTS 源文件，node 不能
 * 直接跑 → extractFn 抽出真实函数体 + makeHolder + 真实 RoleLevel 注入执行
 * （行为级断言，非文本钉）。controllerAddrSignature 取自
 * services/connection-store/connectionWire.ets（连接 wire 纯函数单点）。
 *
 * 钉点（services/team/teamScope.ets 纯函数语义真值表）：
 *   门表达式：RUP 三处门（RuntimeUpgradePanel / AuditPage / AtCodingCli）
 *      保持 scopeAdmin(resolvedCtlToken(conn).length > 0, scopeIdentityOf(conn))
 *      （identity 感知启发式门）。
 *   scopeLevelOf(identity)：
 *      null / state≠ok / ok 但 !hasPermissionLevel → 0（级别未知，调用方必须回
 *      旧启发式，不得把 0 当级别）；ok+permissionLevel=1 → 1；=2 → 2；
 *      legacy =3 → normalizeRoleLevel 归一为 2；>=2 一律 2。
 *   scopeAdmin(hasToken, identity) 全组合（level>0 分支优先）：
 *      L1 → true（不依赖 hasToken）；L2 → false 即使 hasToken=true；
 *      level=0（未定）→ 回 hasToken：(T,T)→T / (T,F)→F / (F,T)→T / (F,F)→F。
 *   scopeIdentityOf(conn) 漂移作废：
 *      conn=null → null；state≠ok → 原样返回（保持 state，非 null；级别源 0）；
 *      ok + userId 漂移 → null；ok + controllerAddrSignature 漂移 → null
 *      （换账号/换控制器后不得拿上一个账号的级别门控）→ 回启发式。
 *   scopeIsL1(hasToken, user, identity) 同族组合：
 *      level>0 → level===1（历史 3 归一为 2 → 非 L1）；
 *      level=0 → hasToken && !scopeIsL2(user)（旧启发式）。
 *
 * 已知残余风险（本套件不改变行为）：identity 未定（首启动 /
 * /me 探针未完成）+ 已配 admin token → UI 先显示 admin 面，数据层实际发
 * Matrix-token-first 请求（L2 端点可能 401/403，/me 探针解析后自纠）=「先显
 * 后纠」抖动；后续版本处理。
 */
import { src, stripTypes, extractFn, makeHolder, writeGenModule } from './lib.mjs';

async function loadRoleLevel() {
  return writeGenModule('rup-role-level.mjs', stripTypes(src('services/RoleLevel.ets')));
}

const SIG = 'http://ctl:18080';

// AtMyIdentity fixture（state/level/hasPermissionLevel + 定界 userId/controllerSignature）
function idOf(state, level, opt = {}) {
  return {
    state, name: 'n', permissionLevel: level, hasPermissionLevel: opt.has !== false,
    accessibleTeams: [], accessibleWorkers: [], capabilities: [],
    userId: opt.userId !== undefined ? opt.userId : '@u:ex',
    controllerSignature: opt.sig !== undefined ? opt.sig : SIG,
    error: '', resolvedAtMs: 1
  };
}

// AtConnection fixture（controllerUrls = controllerAddrSignature 的来源）
function connOf(matrixUserId, controllerUrls, identity) {
  return {
    entryUrl: '',
    matrixHomeservers: [{ url: 'http://mx:8008', auth: null }],
    controllerUrls,
    matrix: { userId: matrixUserId, accessToken: 't', deviceId: 'd' },
    identity
  };
}

export async function run(t) {
  // ── 真实执行装配（套件 03 先例：extractFn + makeHolder + 真实 RoleLevel） ──
  const RL = await loadRoleLevel();
  t.eq('setup: ROLE_LEVEL_L1=1 / L2=2（真实 RoleLevel 执行）', [RL.ROLE_LEVEL_L1, RL.ROLE_LEVEL_L2], [1, 2]);
  const wireSrc = src('services/connection-store/connectionWire.ets');
  const teamScopeSrc = src('services/team/teamScope.ets');
  const teamScopeCode = [
    extractFn(wireSrc, 'controllerAddrSignature'),
    extractFn(teamScopeSrc, 'scopeIdentityOf'),
    extractFn(teamScopeSrc, 'scopeLevelOf'),
    extractFn(teamScopeSrc, 'scopeAdmin'),
    extractFn(teamScopeSrc, 'scopeIsL2'),
    extractFn(teamScopeSrc, 'scopeIsL1'),
    'return { scopeIdentityOf, scopeLevelOf, scopeAdmin, scopeIsL2, scopeIsL1 };'
  ].join('\n');
  t.ok('setup: teamScope 5 纯函数 + controllerAddrSignature 抽取非空',
    teamScopeCode.split('function ').length - 1 >= 6, String(teamScopeCode.split('function ').length - 1));
  const TS = makeHolder(['normalizeRoleLevel', 'ROLE_LEVEL_L2'], teamScopeCode)(RL.normalizeRoleLevel, RL.ROLE_LEVEL_L2);

  // ── RUP 门表达式（保持 identity 感知启发式门） ──────────────
  t.hasAll('RuntimeUpgradePanel RUP 门 = scopeAdmin(resolvedCtlToken 长度, scopeIdentityOf)',
    src('components/RuntimeUpgradePanel.ets'),
    ['scopeAdmin(resolvedCtlToken(this.conn).length > 0, scopeIdentityOf(this.conn))']);
  t.hasAll('AuditPage 审计门 = 同表达式（不变）',
    src('pages/AuditPage.ets'),
    ['scopeAdmin(resolvedCtlToken(c).length > 0, scopeIdentityOf(c))']);
  t.hasAll('AtCodingCli L1 判定 = 同表达式（不变）',
    src('services/AtCodingCli.ets'),
    ['scopeAdmin(resolvedCtlToken(conn).length > 0, scopeIdentityOf(conn))']);

  // ── scopeLevelOf 真值表 ─────────────────────────────────────────────
  t.eq('scopeLevelOf(null) → 0（identity null = 级别未知）', TS.scopeLevelOf(null), 0);
  t.eq('scopeLevelOf(state≠ok：none/legacy/denied/unauthorized/error) → 0',
    ['none', 'legacy', 'denied', 'unauthorized', 'error'].map((s) => TS.scopeLevelOf(idOf(s, 1, { has: true }))),
    [0, 0, 0, 0, 0]);
  t.eq('scopeLevelOf(ok 但 !hasPermissionLevel) → 0（不得把 0 当级别用）',
    TS.scopeLevelOf(idOf('ok', 1, { has: false })), 0);
  t.eq('scopeLevelOf(ok level1) → 1（L1 管理员）', TS.scopeLevelOf(idOf('ok', 1)), 1);
  t.eq('scopeLevelOf(ok level2) → 2（L2 授权范围）', TS.scopeLevelOf(idOf('ok', 2)), 2);
  t.eq('scopeLevelOf(ok legacy level3) → 2（L3 已下线，归一 L2）', TS.scopeLevelOf(idOf('ok', 3)), 2);
  t.eq('scopeLevelOf(ok level4/99) → 2（>=2 一律归一）',
    [TS.scopeLevelOf(idOf('ok', 4)), TS.scopeLevelOf(idOf('ok', 99))], [2, 2]);

  // ── scopeAdmin(hasToken, identity) 全组合 ──────────────────────────
  const idL1 = idOf('ok', 1);
  const idL2 = idOf('ok', 2);
  const idL3 = idOf('ok', 3);
  const idLegacyState = idOf('legacy', 1, { has: true });
  const idNoLevel = idOf('ok', 1, { has: false });
  t.eq('identity 未定 (null) → 回 hasToken：(T)→T (F)→F',
    [TS.scopeAdmin(true, null), TS.scopeAdmin(false, null)], [true, false]);
  t.eq('identity state≠ok (legacy) → 回 hasToken（不猜级别）',
    [TS.scopeAdmin(true, idLegacyState), TS.scopeAdmin(false, idLegacyState)], [true, false]);
  t.eq('identity ok 但 !hasPermissionLevel → 回 hasToken',
    [TS.scopeAdmin(true, idNoLevel), TS.scopeAdmin(false, idNoLevel)], [true, false]);
  t.eq('identity ok L1 → 显 admin 面（level 分支优先，不依赖 hasToken）',
    [TS.scopeAdmin(true, idL1), TS.scopeAdmin(false, idL1)], [true, true]);
  t.eq('identity ok L2 → 不显 admin 面（hasToken=true 亦 false）',
    [TS.scopeAdmin(true, idL2), TS.scopeAdmin(false, idL2)], [false, false]);
  t.eq('identity ok legacy L3 → 归一 L2 → 不显 admin 面（hasToken=true 亦 false）',
    [TS.scopeAdmin(true, idL3), TS.scopeAdmin(false, idL3)], [false, false]);

  // ── scopeIdentityOf(conn) 漂移作废 ─────────────────────────────────
  const cMatch = connOf('@u:ex', [{ url: SIG, auth: null }], idOf('ok', 1));
  const cUserDrift = connOf('@other:ex', [{ url: SIG, auth: null }], idOf('ok', 1, { userId: '@u:ex', sig: SIG }));
  const cAddrDrift = connOf('@u:ex', [{ url: 'http://ctl2:18080', auth: null }], idOf('ok', 1, { sig: SIG }));
  const cBothDrift = connOf('@other:ex', [{ url: 'http://ctl2:18080', auth: null }], idOf('ok', 1, { userId: '@u:ex', sig: SIG }));
  const cEmptyUid = connOf('@u:ex', [{ url: SIG, auth: null }], idOf('ok', 1, { userId: '', sig: SIG }));
  const cLegacyState = connOf('@u:ex', [{ url: SIG, auth: null }], idOf('legacy', 1));
  t.eq('conn=null → null', TS.scopeIdentityOf(null), null);
  t.eq('state≠ok → 身份原样返回（保持 state，非 null；级别源 0）',
    [TS.scopeIdentityOf(cLegacyState).state, TS.scopeLevelOf(TS.scopeIdentityOf(cLegacyState))], ['legacy', 0]);
  t.eq('ok + userId/地址匹配 → 身份有效', TS.scopeIdentityOf(cMatch), idOf('ok', 1));
  t.eq('userId 漂移 → 身份作废 null（回启发式）', TS.scopeIdentityOf(cUserDrift), null);
  t.eq('controllerAddrSignature 漂移 → 身份作废 null', TS.scopeIdentityOf(cAddrDrift), null);
  t.eq('双漂移（userId + 地址）→ null', TS.scopeIdentityOf(cBothDrift), null);
  t.eq('旧缓存空 userId 不构成漂移（len>0 守卫）→ 身份有效',
    TS.scopeIdentityOf(cEmptyUid) !== null, true);
  t.eq('→ 链：漂移作废后 scopeAdmin 回 hasToken',
    [TS.scopeAdmin(true, TS.scopeIdentityOf(cAddrDrift)), TS.scopeAdmin(false, TS.scopeIdentityOf(cAddrDrift))],
    [true, false]);

  // ── scopeIsL1(hasToken, user, identity) 同族组合 ───────────────────
  const userL2 = { hasPermissionLevel: true, permissionLevel: 2 };
  const userL3Legacy = { hasPermissionLevel: true, permissionLevel: 3 };
  const userNoLevel = { hasPermissionLevel: false, permissionLevel: 2 };
  t.eq('identity ok L1 → L1 入口（不依赖 hasToken / user 记录）',
    [TS.scopeIsL1(true, userL2, idL1), TS.scopeIsL1(false, null, idL1)], [true, true]);
  t.eq('identity ok L2 / legacy L3 → 非 L1 入口（hasToken=true 亦 false）',
    [TS.scopeIsL1(true, null, idL2), TS.scopeIsL1(true, null, idL3)], [false, false]);
  t.eq('identity 未定 → 旧启发式 hasToken && !scopeIsL2(user)',
    [
      TS.scopeIsL1(true, null, null),          // (T, 无 user 记录) → T
      TS.scopeIsL1(false, null, null),         // (F) → F
      TS.scopeIsL1(true, userL2, null),        // (T, L2 user 记录) → F
      TS.scopeIsL1(true, userL3Legacy, null),  // (T, legacy L3 记录归一 L2) → F
      TS.scopeIsL1(true, userNoLevel, null)    // (T, user 记录无级别) → T
    ], [true, false, false, false, true]);
}
