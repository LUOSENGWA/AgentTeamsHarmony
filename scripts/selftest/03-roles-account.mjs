/*
 * 角色档位与账号域关键不变量，迁入仓内可复跑：
 *   1) RoleLevel（真实）：1→L1；>=2（含历史 3）→L2；0/未知→0；badge 无 L3；
 *   2) teamScope（真实函数抽取）：L1/L2 门控、身份优先/旧启发式回退、身份漂移作废；
 *   3) AccountStore（真实函数抽取）：accountLevelOf 归一（3→2）、staleControllerTokenForIdentity
 *      仅 non-L1 清理、localPartOf/hostOfUrl；
 *   4) settingsText.identityLoginTextOf（真实）：登录结果行 3→L2、无 L3；
 *   5) settingsAccount（真实）：账号 · 部署 host 摘要；
 *   6) 源码/资源断言：全仓无 L3 门控/文案/键（selfcheck L0–L4 除外）；base/en 键集一致；
 *      归一接入 /me + 连接/账号读盘；账号文档无明文凭据（关键口径）。
 */
import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { src, ETS, stripImports, stripTypes, extractFn, makeHolder, writeGenModule } from './lib.mjs';

async function loadRoleLevel() {
  return writeGenModule('role-level.mjs', stripTypes(src('services/RoleLevel.ets')));
}

function connStoreHelpers() {
  // controllerAddrSignature/stripTailSlash/normalizeEntryUrl 迁至 connection-store/connectionWire.ets
  const cs = src('services/connection-store/connectionWire.ets');
  return {
    ctrlSig: extractFn(cs, 'controllerAddrSignature'),
    stripTail: extractFn(cs, 'stripTailSlash'),
    normEntry: extractFn(cs, 'normalizeEntryUrl')
  };
}

function connOf(userId, ctlSig, level, state) {
  return {
    entryUrl: '',
    matrixHomeservers: [{ url: 'http://mx:8008', auth: null }],
    controllerUrls: [{ url: ctlSig || 'http://ctl:18080', auth: null }],
    matrix: { userId, accessToken: 't', deviceId: 'd' },
    identity: {
      state: state || 'ok', name: 'n', permissionLevel: level, hasPermissionLevel: true,
      accessibleTeams: [], accessibleWorkers: [], capabilities: [],
      userId, controllerSignature: ctlSig || 'http://ctl:18080', error: '', resolvedAtMs: 1
    }
  };
}

function walkEts(dir, out) {
  for (const e of readdirSync(dir, { withFileTypes: true })) {
    const p = join(dir, e.name);
    if (e.isDirectory()) {
      walkEts(p, out);
    } else if (e.name.endsWith('.ets')) {
      out.push(p);
    }
  }
  return out;
}

function stripComments(code) {
  return code.replace(/\/\*[\s\S]*?\*\//g, '').replace(/(^|[^:])\/\/.*$/gm, '$1');
}

export async function run(t) {
  // ── 1. RoleLevel ──────────────────────────────────────────────────────
  const RL = await loadRoleLevel();
  t.eq('role: ROLE_LEVEL_L1=1 / ROLE_LEVEL_L2=2', [RL.ROLE_LEVEL_L1, RL.ROLE_LEVEL_L2], [1, 2]);
  for (const [raw, want] of [[1, 1], [2, 2], [3, 2], [4, 2], [99, 2], [0, 0], [-1, 0], [0.5, 0], [NaN, 0]]) {
    t.eq(`role: normalizeRoleLevel(${raw}) → ${want}`, RL.normalizeRoleLevel(raw), want);
  }
  for (const [raw, want] of [[1, 'L1'], [2, 'L2'], [3, 'L2'], [4, 'L2'], [0, ''], [-1, '']]) {
    t.eq(`role: roleLevelBadge(${raw}) → '${want}'`, RL.roleLevelBadge(raw), want);
  }

  // ── 2. teamScope 真实执行 ─────────────────────────────────────────────
  const csH = connStoreHelpers();
  const teamScopeSrc = src('services/team/teamScope.ets');
  const teamScopeCode = [
    csH.ctrlSig,
    extractFn(teamScopeSrc, 'scopeIdentityOf'),
    extractFn(teamScopeSrc, 'scopeLevelOf'),
    extractFn(teamScopeSrc, 'scopeAdmin'),
    extractFn(teamScopeSrc, 'scopeIsL2'),
    extractFn(teamScopeSrc, 'scopeIsL1'),
    'return { scopeIdentityOf, scopeLevelOf, scopeAdmin, scopeIsL2, scopeIsL1 };'
  ].join('\n');
  const TS = makeHolder(['normalizeRoleLevel', 'ROLE_LEVEL_L2'], teamScopeCode)(RL.normalizeRoleLevel, RL.ROLE_LEVEL_L2);
  const c1 = connOf('@u:ex', 'http://ctl:18080', 1, 'ok');
  const c3 = connOf('@u:ex', 'http://ctl:18080', 3, 'ok');
  // 身份缓存来自旧控制器地址 / 旧账号：连接已换，身份必须作废（scopeIdentityOf → null）
  const cDrift = connOf('@u:ex', 'http://ctl.changed:18080', 1, 'ok');
  cDrift.identity.controllerSignature = 'http://ctl:18080';
  const cOther = connOf('@other:ex', 'http://ctl:18080', 1, 'ok');
  cOther.identity.userId = '@u:ex';
  t.eq('teamScope: 3 → 归一 L2（非管理员）', [TS.scopeLevelOf(TS.scopeIdentityOf(c3)), TS.scopeAdmin(true, TS.scopeIdentityOf(c3))], [2, false]);
  t.eq('teamScope: 1 → L1 管理员', [TS.scopeLevelOf(TS.scopeIdentityOf(c1)), TS.scopeAdmin(false, TS.scopeIdentityOf(c1))], [1, true]);
  t.eq('teamScope: 身份未知回旧启发式 hasToken', [TS.scopeAdmin(true, null), TS.scopeAdmin(false, null)], [true, false]);
  t.eq('teamScope: scopeIsL1 身份 3 → false（非 L1）', TS.scopeIsL1(true, null, TS.scopeIdentityOf(c3)), false);
  t.eq('teamScope: scopeIsL1 身份 1 → true', TS.scopeIsL1(false, null, TS.scopeIdentityOf(c1)), true);
  t.eq('teamScope: scopeIsL1 身份未知 → 旧启发式', [TS.scopeIsL1(true, null, null), TS.scopeIsL1(false, null, null)], [true, false]);
  t.eq('teamScope: controller 地址漂移 → 身份作废（回旧启发式）', TS.scopeIdentityOf(cDrift), null);
  t.eq('teamScope: userId 漂移 → 身份作废', TS.scopeIdentityOf(cOther), null);
  t.eq('teamScope: state 非 ok → 保持非 ok（级别 0）', [TS.scopeIdentityOf(connOf('@u:ex', 'http://ctl:18080', 1, 'legacy')).state, TS.scopeLevelOf(TS.scopeIdentityOf(connOf('@u:ex', 'http://ctl:18080', 1, 'legacy')))], ['legacy', 0]);
  t.eq('teamScope: scopeIsL2(人类级别 3) → true（L3 归一 L2）', TS.scopeIsL2({ hasPermissionLevel: true, permissionLevel: 3 }), true);

  // ── 3. AccountStore：accountLevelOf / staleControllerTokenForIdentity ──
  // expectedControllerSig/accountLevelOf/localPartOf/hostOfUrl 在 accountProfile.ets；
  // staleControllerTokenForIdentity 在 accountAuth.ets
  const acctSrc = src('services/account-store/accountProfile.ets') + '\n' + src('services/account-store/accountAuth.ets');
  const asCode = [
    csH.stripTail,
    csH.normEntry,
    extractFn(acctSrc, 'expectedControllerSig'),
    extractFn(acctSrc, 'staleControllerTokenForIdentity'),
    extractFn(acctSrc, 'accountLevelOf'),
    extractFn(acctSrc, 'localPartOf'),
    extractFn(acctSrc, 'hostOfUrl'),
    'return { staleControllerTokenForIdentity, accountLevelOf, localPartOf, hostOfUrl };'
  ].join('\n');
  const AS = makeHolder(['normalizeRoleLevel', 'ROLE_LEVEL_L2'], asCode)(RL.normalizeRoleLevel, RL.ROLE_LEVEL_L2);
  const idOf = (user, level, opt = {}) => ({
    state: opt.state || 'ok', name: 'n', permissionLevel: level, hasPermissionLevel: opt.has !== false,
    accessibleTeams: [], accessibleWorkers: [], capabilities: [],
    userId: opt.userId || user, controllerSignature: opt.sig || 'http://ctl:18080', error: '', resolvedAtMs: 1
  });
  const accOf = (id, opt = {}) => ({
    matrixUserId: opt.matrixUserId || '@u:ex',
    entryUrl: opt.entryUrl || '',
    controllerUrls: opt.entryUrl ? [] : [opt.controllerUrl || 'http://ctl:18080'],
    identity: id
  });
  t.eq('account: accountLevelOf(ok 1/2/3/4) → 1/2/2/2', [1, 2, 3, 4].map((lv) => AS.accountLevelOf(accOf(idOf('@u:ex', lv)))), [1, 2, 2, 2]);
  t.eq('account: accountLevelOf(无级别/none) → 0', [AS.accountLevelOf(accOf(idOf('@u:ex', 3, { has: false }))), AS.accountLevelOf(accOf(idOf('@u:ex', 3, { state: 'none' })))], [0, 0]);
  t.eq('account: accountLevelOf(userId 不匹配) → 0', AS.accountLevelOf(accOf(idOf('@other:ex', 1))), 0);
  t.eq('account: accountLevelOf(controller 指纹不匹配) → 0', AS.accountLevelOf(accOf(idOf('@u:ex', 1, { sig: 'http://other:1' }))), 0);
  t.eq('account: accountLevelOf(unified entry 归一后指纹匹配) → 1',
    AS.accountLevelOf(accOf(idOf('@u:ex', 1, { sig: 'http://hub:18080' }), { entryUrl: 'http://hub:18080/api/v1' })), 1);
  t.eq('account: staleControllerTokenForIdentity 仅 non-L1（2/3/4）清理', [1, 2, 3, 4].map((lv) => AS.staleControllerTokenForIdentity(idOf('@u:ex', lv))), [false, true, true, true]);
  t.eq('account: stale 清理保留 L1/未知（旧控制器回退）',
    [AS.staleControllerTokenForIdentity(idOf('@u:ex', 1, { has: false })), AS.staleControllerTokenForIdentity(idOf('@u:ex', 1, { state: 'legacy' }))], [false, false]);
  t.eq('account: localPartOf', [AS.localPartOf('@test-admin:matrix.local'), AS.localPartOf(''), AS.localPartOf('plain')], ['test-admin', '', 'plain']);
  t.eq('account: hostOfUrl', [AS.hostOfUrl('http://192.168.1.10:18080/x?y=1'), AS.hostOfUrl('https://u:p@host:8443/a')], ['192.168.1.10:18080', 'host:8443']);

  // ── 4. settingsText.identityLoginTextOf：登录结果行 3→L2 ──────────────
  const settingsTextSrc = src('services/settings/settingsText.ets');
  const loginCode = extractFn(settingsTextSrc, 'identityLoginTextOf');
  t.ok('settingsText: 抽出 identityLoginTextOf', loginCode.length > 0);
  const tStub = (k) => (String(k) === 'app.string.at_accounts_none' ? '未登录账号' : String(k));
  const rStub = (k) => String(k);
  const tfStub = (k, ...args) => `${k}:${args.join('|')}`;
  const loginText = makeHolder(['t', 'tf', '$r', 'normalizeRoleLevel'], `${loginCode}\nreturn identityLoginTextOf;`)(tStub, tfStub, rStub, RL.normalizeRoleLevel);
  const meOf = (state, level, has) => ({
    state, name: 'viewer', permissionLevel: level, hasPermissionLevel: has !== false,
    accessibleTeams: [], accessibleWorkers: [], capabilities: [], userId: '@viewer:ex', controllerSignature: '', error: '', resolvedAtMs: 1
  });
  const lv3 = loginText(meOf('ok', 3, true));
  t.ok('login text: 后端 3 → 登录结果行显示 L2（不出现 3）', lv3.endsWith('|2') && !lv3.endsWith('|3'), lv3);
  t.ok('login text: 后端 1 → L1', loginText(meOf('ok', 1, true)).endsWith('|1'));
  t.ok('login text: legacy/denied/unauthorized 诚实档位（不造假级别）',
    loginText(meOf('legacy', 0, false)).includes('at_identity_me_legacy') &&
    loginText(meOf('denied', 0, false)).includes('at_identity_me_denied') &&
    loginText(meOf('unauthorized', 0, false)).includes('at_identity_me_unauthorized'));
  t.ok('login text: 源码不再原样输出 me.permissionLevel', !loginCode.includes('who, me.permissionLevel'));

  // ── 5. settingsAccount：账号 · 部署 host 摘要 ─────────────────────────
  const saSrc = src('services/settings/settingsAccount.ets');
  const saCode = [
    extractFn(acctSrc, 'localPartOf'),
    extractFn(acctSrc, 'hostOfUrl'),
    extractFn(saSrc, 'firstUrlOf'),
    extractFn(saSrc, 'accountNameTextOf'),
    extractFn(saSrc, 'deployHostTextOf'),
    extractFn(saSrc, 'accountSummaryOf'),
    'return { accountSummaryOf };'
  ].join('\n');
  const SA = makeHolder(['t', '$r'], saCode)(tStub, rStub);
  t.eq('account summary: 无连接无配置 → 未登录账号', SA.accountSummaryOf(null, null), '未登录账号');
  t.eq('account summary: 统一入口 → 账号 · 部署 host',
    SA.accountSummaryOf({
      matrix: { userId: '@test-admin:matrix.local', accessToken: 'x', deviceId: 'd' },
      entryUrl: 'http://192.168.1.10:18080/', matrixHomeservers: [], controllerUrls: []
    }, null), 'test-admin · 192.168.1.10:18080');
  t.eq('account summary: 仅 cfg matrixUserId + entryUrl → 账号 · host',
    SA.accountSummaryOf(null, { matrixUserId: '@viewer:matrix.local', entryUrl: 'https://entry.example/', matrixLan: '', matrixWan: '', controllerLan: '', controllerWan: '' }), 'viewer · entry.example');
  t.eq('account summary: 已连接但未登录 → 未登录账号 · host',
    SA.accountSummaryOf({
      matrix: { userId: '', accessToken: '', deviceId: '' }, entryUrl: 'http://10.0.0.9:18080',
      matrixHomeservers: [], controllerUrls: []
    }, null), '未登录账号 · 10.0.0.9:18080');

  // ── 6. L3 下线口径 / i18n / 归一接入 ─────────────────────────────────
  const base = JSON.parse(readFileSync(join(ETS, '..', 'resources/base/element/string.json'), 'utf8')).string;
  const en = JSON.parse(readFileSync(join(ETS, '..', 'resources/en/element/string.json'), 'utf8')).string;
  const baseMap = new Map(base.map((s) => [s.name, s.value]));
  const enMap = new Map(en.map((s) => [s.name, s.value]));
  t.eq('i18n: base/en 键集一致', [...baseMap.keys()].sort(), [...enMap.keys()].sort());
  t.ok('i18n: 键数 ≥ 3137（基线；后续只增）', baseMap.size >= 3137, String(baseMap.size));
  for (const k of ['at_home_identity_l3', 'at_people_level_l3', 'at_people_level_help_3', 'at_team_perm_l3', 'at_team_f_perm3']) {
    t.ok(`i18n: L3 专用键 ${k} 已删除（base+en）`, !baseMap.has(k) && !enMap.has(k));
  }
  const l3KeyHits = [...baseMap.keys()].filter((k) => /(^|_)l3($|_)/i.test(k));
  t.eq('i18n: 无 l3 键名', l3KeyHits, []);
  for (const [lang, map] of [['base', baseMap], ['en', enMap]]) {
    const hits = [];
    for (const [k, v] of map) {
      if (k === 'at_selfcheck_level_desc') {
        continue;
      }
      if (String(v).includes('L3')) {
        hits.push(`${k}=${v}`);
      }
    }
    t.eq(`i18n: ${lang} 除 selfcheck 外无 L3 文案`, hits, []);
  }
  const files = walkEts(ETS, []);
  const scopeL3 = [];
  const level3 = [];
  const l3Refs = [];
  for (const f of files) {
    const rel = f.slice(ETS.length + 1);
    const raw = readFileSync(f, 'utf8');
    const code = stripComments(raw);
    if (/scopeIsL3|isL3\b/.test(code) && !rel.includes('Selfcheck') && !rel.includes('selfcheck')) {
      scopeL3.push(rel);
    }
    if (!rel.includes('Selfcheck') && !rel.includes('selfcheck') &&
      (/permissionLevel\s*===?\s*3/.test(code) || /[^A-Za-z0-9_]level\s*===?\s*3\b/.test(code))) {
      level3.push(rel);
    }
    if (/at_home_identity_l3|at_people_level_l3|at_people_level_help_3|at_team_perm_l3|at_team_f_perm3/.test(code)) {
      l3Refs.push(rel);
    }
  }
  t.eq('仓库: scopeIsL3/isL3 0 残留（非 selfcheck）', scopeL3, []);
  t.eq('仓库: 非 selfcheck 的 level/permissionLevel === 3 门控 0 残留', level3, []);
  t.eq('仓库: L3 专用 i18n 键 0 代码引用', l3Refs, []);
  t.hasAll('归一接入: /me 解析 + 连接/账号读盘 + 金标准单点', src('services/AtConfig.ets') + '\n' + src('services/ConnectionStore.ets') + '\n' + src('services/connection-store/connectionWire.ets') + '\n' + src('services/account-store/accountProfile.ets') + '\n' + src('services/account-store/accountAuth.ets') + '\n' + src('services/AccountStore.ets') + '\n' + src('services/RoleLevel.ets'), [
    'normalizeRoleLevel(lvl as number)',
    'out.permissionLevel = normalizeRoleLevel(numOf(rec, \'permissionLevel\', 0));',
    'return normalizeRoleLevel(id.permissionLevel) === ROLE_LEVEL_L2;',
    'export function normalizeRoleLevel(raw: number): number'
  ]);
  t.hasAll('selfcheck: L0–L4 探测级别保留（与本档位无关，未接入 RoleLevel）', src('services/local/AtLocalSelfcheck.ets'), [
    'L0 本地环境', 'L1 连通性', 'L2 认证与 API', 'L3 房间实连检查', 'L4 端到端', 'runL3L4'
  ]);
  t.notHas('selfcheck: 未引入 RoleLevel', src('services/local/AtLocalSelfcheck.ets'), 'RoleLevel');
  t.notHas('selfcheck: 未归一 L3 探测级别', src('services/local/AtLocalSelfcheck.ets'), 'normalizeRoleLevel');
}
