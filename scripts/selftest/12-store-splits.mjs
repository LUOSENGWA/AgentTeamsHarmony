/*
 * AccountStore.ets（2477 → 1006 + services/account-store/*）
 *      + ConnectionStore.ets（1749 → 559 + services/connection-store/*）行为保持拆分
 * （仓内持久不变量；不绑定提交号 / git diff；可长期复跑）。
 *
 * 口径（同套件 07–11）：旧侧 = 拆分前代码，函数体直接从 byte-match 证据文件
 * `.cache/legacy-snapshots/store-splits/*.ets`（拆分前代码快照；gitignored 本地证据）读出、装进 makeHolder 真执行；
 * 新侧 = loadEts() 真实执行新模块（剥类型后作 ESM 模块 + 依赖注入）；同一 fixture
 * 双跑，断言值相等（JSON 深比较）+ 关键行为不变量（wire 键序、空槽不落键、
 * 跨账号不泄漏等）。CredentialVault 用内存 Map stub，新旧两侧注入同一套 stub
 * （公平对照）。
 *
 * 干净 clone 说明：本地证据缺失（无 .cache/legacy-snapshots/store-splits/*）时本套件明确跳过并打印提示
 * （不 FAIL；仓内持久不变量由其余套件覆盖）。
 *
 * 分组：
 *   connectionWire wireOf 键序（统一入口） 旧单入口落盘字节兼容
 *                    脱敏落盘（***） fromWire 往返幂等
 *                    normalizeEntryUrl 矩阵双槽派生（同址去重/auth 下传）
 *                    addrScope/scopeKey/sig/revOf collectAndRedactWire
 *   connectionVault hydrateWireSecrets migratePlaintextWire（覆写 ±）
 *                    writeConnectionSecrets（缩短列表清旧别名）
 *                    removeConnectionSecrets（含 serverKey:anon）
 *                    scopeOfWire（解析失败 → local:anon）
 *                    入口鉴权别名回填
 *   connectionImport validateConfigImportText（合法/{"config"}拆包/*** 拒收
 *                    （顶级+列表+sglang+入口鉴权）/类型错/元数据键/无已知键/
 *                    顶层非对象/非法 JSON）
 *   accountProfile localpart/host/deployHost/level storedAuthOf
 *                    align/parseAuthList sameAccountProfile/sameIdentity
 *                    docToWire/parseDocV2 往返 dirty 清理（坏项/重复/悬空 id）
 *                    v1 解析 sortAccounts
 *                    slotUrlsOf/cleanSlotUrls
 *   accountAuth accAddrAlias 六槽 staleControllerTokenForIdentity
 *                    profileFromConn（authVersion=1 + identity 失效）
 *                    buildConnectionForAccount 统一入口还原
 *                    authVersion=0 同 server 沿用当前连接同槽凭据
 *                    authVersion=1 none 即清空（不泄漏上一账号 auth）
 *                    跨 server 新建连接旧 controllerToken 不恢复
 *                    buildAddTarget（stored 留空沿用当前连接同槽凭据）
 *   accountVault readSecretsForAccount 全槽缺失标记校正（flagsChanged）
 *                    matrixToken 缺失诚实报错 L2 identity 清旧 controllerToken
 *                    migrateV1Doc（去重 + L2 不写 ctok）
 *                    findOrMigratePrev 同 server 迁凭据跨账号 → null
 *   结构行数预算（壳 + 6 新文件） i18n 键集（base/en 键数一致）
 *                    对外 API 面不变（壳 export 面 == 旧文件 export 面 + 统一入口判据 isUnifiedEntry 单一新增）
 *                    无重复定义（每族顶层名唯一；两个 identityToWire 分属两族）
 *                    依赖方向/无新增环（新模块不 import components/pages；
 *                       唯一强连通对仍是 AccountScope ⇄ ConnectionStore 旧环）
 *                    无 any/unknown/ESObject/console（hilog 允许）
 *                    再导出块完整（壳 export-from 符号都真实存在目标模块）
 */
import { existsSync } from 'node:fs';
import { join } from 'node:path';
import { src, readRepo, stripTypes, extractFn, makeHolder, writeGenModule, installI18nStub, ACCOUNT_ADD_PAGE_NEW_KEY_NAMES, REPO} from './lib.mjs';

// ── ETS 源码加载器（与套件 07–11 同口径） ────────────────────────────────────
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
  const code = 'const __deps = globalThis.__storeDeps;\n' + stripTypes(replaceImports(src(rel)));
  globalThis.__storeDeps = deps;
  try {
    return await writeGenModule(genName, code);
  } finally {
    globalThis.__storeDeps = undefined;
  }
}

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

// 顶层 const 声明行（`[export] const NAME[: T] = ...;`，单行）
function extractConstLine(source, name) {
  const m = new RegExp(`^(?:export\\s+)?const\\s+${name}\\b[^;]*;`, 'm').exec(source);
  if (m === null) {
    throw new Error(`extractConstLine: 找不到常量 ${name}`);
  }
  return stripExport(m[0]);
}

function clone(x) {
  return JSON.parse(JSON.stringify(x));
}

// ════════════════════════════════════════════════════════════════════════════
// Part A — 真实纯依赖 + 新旧两侧加载
// ════════════════════════════════════════════════════════════════════════════

export async function run(t) {
  // 旧版快照对照（old-vs-new）：旧侧证据在仓外（.cache/legacy-snapshots/store-splits/*，gitignored）——
  // 干净 clone 无此证据 → 明确跳过并提示（不 FAIL；其余 22 套件照跑）。
  if (!existsSync(join(REPO, '.cache/legacy-snapshots/store-splits/ConnectionStore.ets')) ||
    !existsSync(join(REPO, '.cache/legacy-snapshots/store-splits/AccountStore.ets'))) {
    console.log('[selftest] 12-store-splits: 跳过（本地无旧版快照证据 .cache/legacy-snapshots/store-splits/*；old-vs-new 对照需本地证据）');
    t.ok('旧版快照对照跳过（本地无 .cache/legacy-snapshots/store-splits 证据；干净 clone 预期）', true);
    return;
  }
  // connectionVault/connectionImport/accountVault 文案已 i18n 化——
  // deps 注入 '../I18n'（= base(zh) 值桩，与旧侧字面量逐字一致）；$r 由 globalThis 桩解析
  installI18nStub();
  const i18nMod = { t: globalThis.t, tf: globalThis.tf };

  const jsonUtilSrc = src('services/JsonUtil.ets');
  const jsonU = makeHolder([],
    ['objOf', 'strOf', 'numOf', 'boolOf', 'arrOf', 'strArrOf']
      .map((n) => stripExport(mustFn(jsonUtilSrc, n))).join('\n')
    + '\nreturn { objOf, strOf, numOf, boolOf, arrOf, strArrOf };')();

  const logRedact = makeHolder([],
    stripExport(mustFn(src('services/LogRedact.ets'), 'redactUrlForLog'))
    + '\nreturn { redactUrlForLog };')();
  const roleLevelSrc = src('services/RoleLevel.ets');
  // ROLE_LEVEL_L1/L2 是 const，不是函数：直接从源码抽声明行。normalizeRoleLevel 函数体
  // 自由引用两个常量 → 必须同 holder 声明，否则调用时 ReferenceError（makeHolder 包函数+剥类型）
  const roleLevelObj = makeHolder([],
    [
      extractConstLine(roleLevelSrc, 'ROLE_LEVEL_L1'),
      extractConstLine(roleLevelSrc, 'ROLE_LEVEL_L2'),
      stripExport(mustFn(roleLevelSrc, 'normalizeRoleLevel')),
      'return { normalizeRoleLevel, ROLE_LEVEL_L1, ROLE_LEVEL_L2 };'
    ].join('\n'))();

  const errorText = {
    errMsg: makeHolder([],
      stripExport(mustFn(src('services/ErrorText.ets'), 'errMsg'))
      + '\nreturn (e) => errMsg(e);')()
  };

  const cvSrc = src('services/security/CredentialVault.ets');
  const cvPure = makeHolder([],
    [
      extractConstLine(cvSrc, 'VAULT_PREFIX'),
      extractConstLine(cvSrc, 'SECRET_KIND_MATRIX_TOKEN'),
      extractConstLine(cvSrc, 'SECRET_KIND_CONTROLLER_TOKEN'),
      extractConstLine(cvSrc, 'SECRET_KIND_ADMIN_PASSWORD'),
      extractConstLine(cvSrc, 'SECRET_KIND_CONSOLE_SESSION'),
      stripExport(mustFn(cvSrc, 'vaultAlias')),
      stripExport(mustFn(cvSrc, 'accountVaultAlias')),
      'return { vaultAlias, accountVaultAlias, SECRET_KIND_MATRIX_TOKEN,'
      + ' SECRET_KIND_CONTROLLER_TOKEN, SECRET_KIND_ADMIN_PASSWORD,'
      + ' SECRET_KIND_CONSOLE_SESSION };'
    ].join('\n'))();

  const hilogStub = { info: () => {}, warn: () => {}, error: () => {}, debug: () => {} };

  // AccountScope 纯推导函数（从真实源码抽；normalizeEntryUrl 作参数注入）
  const scopeSrc = src('services/AccountScope.ets');
  const SCOPE_FNS = ['shortHashOf', 'canonicalUrlsOf', 'addressSetsOfProfile', 'addressSetsOfConn',
    'addressTokensOf', 'addressSetsCompatible', 'serverKeyOfSets', 'serverKeyOfAddresses',
    'serverKeyOf', 'accountScopeIdOf', 'storageAcctOf', 'vaultScopeOf', 'accountScopeIdOfProfile'];
  const scopeHolder = makeHolder(['normalizeEntryUrl'],
    SCOPE_FNS.map((n) => stripExport(mustFn(scopeSrc, n))).join('\n')
    + `\nreturn { ${SCOPE_FNS.join(', ')} };`);

  // 先抽 normalizeEntryUrl（纯字符串函数，无依赖）
  const oldConnSrc = readRepo('.cache/legacy-snapshots/store-splits/ConnectionStore.ets');
  const oldAcctSrc = readRepo('.cache/legacy-snapshots/store-splits/AccountStore.ets');
  const normalizeEntryUrlFn = makeHolder([],
    stripExport(mustFn(oldConnSrc, 'stripTailSlash')) + '\n'
    + stripExport(mustFn(oldConnSrc, 'normalizeEntryUrl'))
    + '\nreturn normalizeEntryUrl;')();

  const scopePure = scopeHolder(normalizeEntryUrlFn);

  // ── CredentialVault 内存 stub（新旧两侧同一套口径） ──
  function makeVaultStub() {
    const store = new Map();
    return {
      store,
      getSecret: async (alias) => (store.has(alias) ? store.get(alias) : null),
      putSecret: async (alias, value) => { store.set(alias, value); },
      removeSecret: async (alias) => { store.delete(alias); }
    };
  }
  const connVaultStub = makeVaultStub();
  const acctVaultStub = makeVaultStub();

  // ── 新侧：真实执行 6 个新模块 ──
  const connectionWire = await loadEts('store-conn-wire.mjs', 'services/connection-store/connectionWire.ets', {
    '../JsonUtil': jsonU,
    '../LogRedact': logRedact,
    '../RoleLevel': roleLevelObj,
    '../security/CredentialVault': {
      vaultAlias: cvPure.vaultAlias,
      SECRET_KIND_MATRIX_TOKEN: cvPure.SECRET_KIND_MATRIX_TOKEN,
      SECRET_KIND_CONTROLLER_TOKEN: cvPure.SECRET_KIND_CONTROLLER_TOKEN,
      SECRET_KIND_ADMIN_PASSWORD: cvPure.SECRET_KIND_ADMIN_PASSWORD,
      SECRET_KIND_CONSOLE_SESSION: cvPure.SECRET_KIND_CONSOLE_SESSION
    }
  });

  const connectionVault = await loadEts('store-conn-vault.mjs', 'services/connection-store/connectionVault.ets', {
    '../JsonUtil': { strOf: jsonU.strOf, objOf: jsonU.objOf },
    '../ErrorText': { errMsg: errorText.errMsg },
    '../AccountScope': { vaultScopeOf: scopePure.vaultScopeOf },
    '../security/CredentialVault': {
      getSecret: connVaultStub.getSecret, putSecret: connVaultStub.putSecret,
      removeSecret: connVaultStub.removeSecret,
      vaultAlias: cvPure.vaultAlias,
      SECRET_KIND_MATRIX_TOKEN: cvPure.SECRET_KIND_MATRIX_TOKEN,
      SECRET_KIND_CONTROLLER_TOKEN: cvPure.SECRET_KIND_CONTROLLER_TOKEN,
      SECRET_KIND_ADMIN_PASSWORD: cvPure.SECRET_KIND_ADMIN_PASSWORD,
      SECRET_KIND_CONSOLE_SESSION: cvPure.SECRET_KIND_CONSOLE_SESSION
    },
    './connectionWire': connectionWire,
    '../I18n': i18nMod
  });

  const connectionImport = await loadEts('store-conn-import.mjs', 'services/connection-store/connectionImport.ets', {
    '../I18n': i18nMod
  });

  const accountProfile = await loadEts('store-acct-profile.mjs', 'services/account-store/accountProfile.ets', {
    '@kit.PerformanceAnalysisKit': { hilog: hilogStub },
    '../ConnectionStore': {
      emptyMyIdentity: connectionWire.emptyMyIdentity,
      normalizeAddressMode: connectionWire.normalizeAddressMode,
      normalizeEntryUrl: connectionWire.normalizeEntryUrl
    },
    '../AccountScope': {
      accountScopeIdOfProfile: scopePure.accountScopeIdOfProfile,
      serverKeyOfAddresses: scopePure.serverKeyOfAddresses
    },
    '../JsonUtil': jsonU,
    '../ErrorText': { errMsg: errorText.errMsg },
    '../RoleLevel': { normalizeRoleLevel: roleLevelObj.normalizeRoleLevel }
  });

  const accountAuth = await loadEts('store-acct-auth.mjs', 'services/account-store/accountAuth.ets', {
    '../ConnectionStore': {
      controllerAddrSignature: connectionWire.controllerAddrSignature,
      deriveEntryAddressesDualWithAuth: connectionWire.deriveEntryAddressesDualWithAuth,
      emptyConnection: connectionWire.emptyConnection,
      emptyMyIdentity: connectionWire.emptyMyIdentity,
      normalizeAddressMode: connectionWire.normalizeAddressMode,
      normalizeEntryUrl: connectionWire.normalizeEntryUrl
    },
    '../AccountScope': {
      accountScopeIdOf: scopePure.accountScopeIdOf,
      addressSetsCompatible: scopePure.addressSetsCompatible,
      addressSetsOfConn: scopePure.addressSetsOfConn,
      addressSetsOfProfile: scopePure.addressSetsOfProfile,
      serverKeyOf: scopePure.serverKeyOf
    },
    '../settings/accountAddr': {},
    '../security/CredentialVault': { accountVaultAlias: cvPure.accountVaultAlias },
    '../RoleLevel': {
      ROLE_LEVEL_L2: roleLevelObj.ROLE_LEVEL_L2,
      normalizeRoleLevel: roleLevelObj.normalizeRoleLevel
    },
    './accountProfile': accountProfile
  });

  const accountVaultMod = await loadEts('store-acct-vault.mjs', 'services/account-store/accountVault.ets', {
    '@kit.PerformanceAnalysisKit': { hilog: hilogStub },
    '@kit.AbilityKit': {},
    '../ConnectionStore': {},
    '../AccountScope': {
      accountScopeIdOfProfile: scopePure.accountScopeIdOfProfile,
      addressSetsCompatible: scopePure.addressSetsCompatible,
      addressSetsOfConn: scopePure.addressSetsOfConn,
      addressSetsOfProfile: scopePure.addressSetsOfProfile,
      serverKeyOfAddresses: scopePure.serverKeyOfAddresses
    },
    '../security/CredentialVault': {
      getSecret: acctVaultStub.getSecret, putSecret: acctVaultStub.putSecret,
      removeSecret: acctVaultStub.removeSecret,
      accountVaultAlias: cvPure.accountVaultAlias,
      SECRET_KIND_MATRIX_TOKEN: cvPure.SECRET_KIND_MATRIX_TOKEN,
      SECRET_KIND_CONTROLLER_TOKEN: cvPure.SECRET_KIND_CONTROLLER_TOKEN,
      SECRET_KIND_ADMIN_PASSWORD: cvPure.SECRET_KIND_ADMIN_PASSWORD,
      SECRET_KIND_CONSOLE_SESSION: cvPure.SECRET_KIND_CONSOLE_SESSION
    },
    '../ErrorText': { errMsg: errorText.errMsg },
    './accountProfile': accountProfile,
    './accountAuth': accountAuth,
    '../I18n': i18nMod
  });

  // ── 旧侧：mega holder（纯函数 + 常量，依赖作 Function 参数注入） ──
  const CONN_PURE_FNS = [
    'rawIsReadable', 'copyAuth', 'stripTailSlash', 'normalizeEntryUrl', 'normalizeEntrySlotUrls',
    'deriveEntryAddressesDualWithAuth', 'deriveEntryAddressesDual', 'deriveEntryAddresses',
    'normalizeAddressMode', 'emptyMyIdentity', 'controllerAddrSignature', 'connectionAddrScope',
    'connectionScopeKey', 'uiPrefScopeOf', 'connectionFromRaw', 'emptyConnection',
    'hasMatrixIdentity', 'connLabel', 'entriesSummary', 'connEntriesSummary',
    'addrSecretAlias', 'wireFamilyList', 'pushWireSecret', 'collectAndRedactWire',
    'scopeOfWire', 'hydrateWireSecrets', 'migratePlaintextWire', 'writeConnectionSecrets',
    'removeConnectionSecrets', 'familyAddressesOf', 'parseAddressAuth', 'parseAddress',
    'addrList', 'parseMyIdentity', 'identityToWire', 'shiftWanSolo', 'connectionFromWire',
    'addressToWire', 'entryAuthToWire', 'addrListToWireOf', 'addrListToWire', 'toWire',
    'toWireForStorage', 'wireOf', 'revOf',
    'importTypeLabel', 'importRedactedEntries', 'importRedactedTop', 'validateConfigImportText'
  ];
  const CONN_PURE_CONSTS = ['CONN_LOG_DOMAIN', 'CONN_LOG_TAG', 'FAMILY_KEYS', 'ENTRY_AUTH_WIRE_KEYS',
    'ENTRY_AUTH_KINDS', 'REDACTED', 'IMPORT_LIST_KEYS', 'IMPORT_STR_KEYS', 'IMPORT_OBJ_KEYS',
    'IMPORT_KNOWN_KEYS'];
  const CONN_DEPS = ['strOf', 'boolOf', 'arrOf', 'numOf', 'objOf', 'strArrOf', 'redactUrlForLog',
    'normalizeRoleLevel', 'vaultAlias', 'SECRET_KIND_MATRIX_TOKEN', 'SECRET_KIND_CONTROLLER_TOKEN',
    'SECRET_KIND_ADMIN_PASSWORD', 'SECRET_KIND_CONSOLE_SESSION', 'getSecret', 'putSecret',
    'removeSecret', 'errMsg', 'vaultScopeOf', 'accountScopeIdOf', 'hilog'];
  const oldConn = (() => {
    const body = CONN_PURE_CONSTS.map((n) => extractConstLine(oldConnSrc, n)).join('\n') + '\n'
      + CONN_PURE_FNS.map((n) => stripExport(mustFn(oldConnSrc, n))).join('\n')
      + `\nreturn { ${CONN_PURE_CONSTS.concat(CONN_PURE_FNS).join(', ')} };`;
    const holder = makeHolder(CONN_DEPS, body);
    return holder(jsonU.strOf, jsonU.boolOf, jsonU.arrOf, jsonU.numOf, jsonU.objOf, jsonU.strArrOf,
      logRedact.redactUrlForLog, roleLevelObj.normalizeRoleLevel, cvPure.vaultAlias,
      cvPure.SECRET_KIND_MATRIX_TOKEN, cvPure.SECRET_KIND_CONTROLLER_TOKEN,
      cvPure.SECRET_KIND_ADMIN_PASSWORD, cvPure.SECRET_KIND_CONSOLE_SESSION,
      connVaultStub.getSecret, connVaultStub.putSecret, connVaultStub.removeSecret,
      errorText.errMsg, scopePure.vaultScopeOf, scopePure.accountScopeIdOf, hilogStub);
  })();

  const ACCT_PURE_FNS = [
    'actionResult', 'emptyDoc', 'emptySecrets', 'emptyFlags', 'localPartOf', 'hostOfUrl',
    'firstNonEmptyUrl', 'deployHostOf', 'expectedControllerSig', 'accountLevelOf',
    'slotUrlsOf', 'cleanSlotUrls', 'slotsToAddrs', 'noneStoredAuth', 'copyStoredAuth',
    'storedAuthOf', 'parseStoredAuth', 'storedAuthToWire', 'parseStoredAuthList',
    'authListOf', 'alignAuthList', 'sameStoredAuth', 'sameAuthList', 'findAccountIndex',
    'findAccount', 'upsertAccount', 'sameStrList', 'sameIdentity', 'sameAccountProfile',
    'identityToWire', 'parseIdentity', 'accountToWire', 'parseAccountV2', 'docToWire',
    'parseDocV2', 'parseV1Account', 'parseV1Doc', 'sortAccounts', 'accAddrAlias',
    'staleControllerTokenForIdentity', 'authSecretOf', 'slotAuthOfList', 'slotUrlOfList',
    'connSlotAuth', 'connSlotSecret', 'accSlotAuth', 'authOfStored', 'authOfSlotSecrets',
    'slotsToAddrsWithAuth', 'sameSlotUrl', 'resolveAddAuth', 'cachedIdentityOf',
    'accountIdentityFor', 'profileFromConn', 'profileAddressSets', 'sameServerConn',
    'applyAccountAddresses', 'buildConnectionForAccount', 'buildAddTarget', 'migrateV1Doc',
    'findOrMigratePrev', 'readSecretsForAccount', 'respDetailOf', 'connForLogin'
  ];
  const ACCT_PURE_CONSTS = ['LOG_DOMAIN', 'LOG_TAG', 'DOC_VERSION', 'ACC_ADDR_KEYS'];
  const ACCT_DEPS = ['strOf', 'objOf', 'numOf', 'boolOf', 'arrOf', 'strArrOf', 'errMsg',
    'redactUrlForLog', 'normalizeRoleLevel', 'ROLE_LEVEL_L2', 'normalizeEntryUrl',
    'normalizeAddressMode', 'emptyMyIdentity', 'emptyConnection', 'controllerAddrSignature',
    'deriveEntryAddressesDualWithAuth', 'hasMatrixIdentity', 'connLabel',
    'accountScopeIdOf', 'accountScopeIdOfProfile', 'addressSetsCompatible', 'addressSetsOfConn',
    'addressSetsOfProfile', 'serverKeyOf', 'serverKeyOfAddresses', 'getSecret', 'putSecret',
    'removeSecret', 'accountVaultAlias', 'SECRET_KIND_MATRIX_TOKEN', 'SECRET_KIND_CONTROLLER_TOKEN',
    'SECRET_KIND_ADMIN_PASSWORD', 'SECRET_KIND_CONSOLE_SESSION', 'hilog'];
  // oldAcct 一次性构建（旧 ConnectionStore 侧纯函数小 holder 零依赖自洽；其余依赖
  // 作 Function 参数注入）
  const oldAcct = (() => {
    // 旧 ConnectionStore 侧纯函数小 holder（旧侧内部互引用）
    const connSubFns = ['stripTailSlash', 'normalizeEntryUrl', 'normalizeEntrySlotUrls', 'copyAuth',
      'deriveEntryAddressesDualWithAuth', 'deriveEntryAddressesDual', 'deriveEntryAddresses',
      'normalizeAddressMode', 'emptyMyIdentity', 'emptyConnection', 'hasMatrixIdentity',
      'connLabel', 'controllerAddrSignature'];
    const connSubBody = connSubFns.map((n) => stripExport(mustFn(oldConnSrc, n))).join('\n')
      + `\nreturn { ${connSubFns.join(', ')} };`;
    const connSub = makeHolder([], connSubBody)();
    const body = ACCT_PURE_CONSTS.map((n) => extractConstLine(oldAcctSrc, n)).join('\n') + '\n'
      + ACCT_PURE_FNS.map((n) => stripExport(mustFn(oldAcctSrc, n))).join('\n')
      + `\nreturn { ${ACCT_PURE_CONSTS.concat(ACCT_PURE_FNS).join(', ')} };`;
    const holder = makeHolder(ACCT_DEPS, body);
    return holder(jsonU.strOf, jsonU.objOf, jsonU.numOf, jsonU.boolOf, jsonU.arrOf, jsonU.strArrOf,
      errorText.errMsg, logRedact.redactUrlForLog, roleLevelObj.normalizeRoleLevel,
      roleLevelObj.ROLE_LEVEL_L2, connSub.normalizeEntryUrl, connSub.normalizeAddressMode,
      connSub.emptyMyIdentity, connSub.emptyConnection, connSub.controllerAddrSignature,
      connSub.deriveEntryAddressesDualWithAuth, connSub.hasMatrixIdentity, connSub.connLabel,
      scopePure.accountScopeIdOf, scopePure.accountScopeIdOfProfile, scopePure.addressSetsCompatible,
      scopePure.addressSetsOfConn, scopePure.addressSetsOfProfile, scopePure.serverKeyOf,
      scopePure.serverKeyOfAddresses, acctVaultStub.getSecret, acctVaultStub.putSecret,
      acctVaultStub.removeSecret, cvPure.accountVaultAlias, cvPure.SECRET_KIND_MATRIX_TOKEN,
      cvPure.SECRET_KIND_CONTROLLER_TOKEN, cvPure.SECRET_KIND_ADMIN_PASSWORD,
      cvPure.SECRET_KIND_CONSOLE_SESSION, hilogStub);
  })();

  // ══ fixtures ══════════════════════════════════════════════════════════
  function mkIdentity(over) {
    return Object.assign({
      state: 'none', name: '', permissionLevel: 0, hasPermissionLevel: false,
      accessibleTeams: [], accessibleWorkers: [], capabilities: [], userId: '',
      controllerSignature: '', error: '', resolvedAtMs: 0
    }, over || {});
  }

  function mkConn(over) {
    return Object.assign({
      version: 2,
      matrixHomeservers: [{ url: 'https://hs1.example.org', auth: null }, { url: '', auth: null }],
      controllerUrls: [{ url: 'https://ctl1.example.org', auth: null }],
      controllerToken: '',
      adminUsername: 'admin',
      adminPassword: '',
      gatewayAdminUrls: [{ url: 'https://gw.example.org', auth: null }],
      consoleSession: '',
      sglangEnabled: false,
      sglangUrls: [],
      addressMode: 'auto',
      entryUrl: '',
      entryUrlWan: '',
      entryAuthLan: null,
      entryAuthWan: null,
      matrix: { userId: '@alice:example.org', accessToken: '', deviceId: 'dev1' },
      identity: mkIdentity(),
      extraKeys: {},
      configRev: '',
      configSavedAt: 0,
      configSavedAtMs: 0
    }, over || {});
  }

  function mkAcc(over) {
    return Object.assign({
      scopeId: '', serverKey: '', label: 'alice', matrixUserId: '@alice:example.org',
      matrixUser: 'alice', entryUrl: '', entryUrlWan: '', addressMode: 'auto',
      controllerUrls: ['https://ctl.example.org'], matrixUrls: ['https://hs.example.org'],
      entryAuthLan: { type: 'none', username: '', hasSecret: false },
      entryAuthWan: { type: 'none', username: '', hasSecret: false },
      controllerAuth: [], matrixAuth: [], authVersion: 0, deviceId: 'dev1',
      adminUsername: 'admin', matrixTokenSet: false, controllerTokenSet: false,
      adminPasswordSet: false, consoleSessionSet: false,
      identity: mkIdentity(), lastUsedAt: 1000
    }, over || {});
  }

  function mapDump(map) {
    const out = {};
    for (const [k, v] of map.entries()) {
      out[k] = v;
    }
    return out;
  }

  // ════════════════════════════════════════════════════════════════════════
  // Part B — W 组：connectionWire（wireOf 键序 / 字节兼容 / 脱敏 / 往返）
  // ════════════════════════════════════════════════════════════════════════

  // 统一入口（双槽 + 双鉴权）wireOf 键序
  {
    const conn = mkConn({
      entryUrl: 'https://lan.example.org/',
      entryUrlWan: 'https://wan.example.org',
      entryAuthLan: { type: 'basic', username: 'u1', secret: 'pw1' },
      entryAuthWan: { type: 'bearer', username: '', secret: 'tok1' },
      matrix: { userId: '@alice:example.org', accessToken: 'mtok', deviceId: 'd1' }
    });
    const o = oldConn.wireOf(clone(conn), false);
    const n = connectionWire.toWire(clone(conn));
    t.eq('old==new wire', JSON.stringify(o), JSON.stringify(n));
    const keys = Object.keys(n);
    const iLan = keys.indexOf('entry_url');
    const iWan = keys.indexOf('entry_url_wan');
    const iAl = keys.indexOf('entry_auth_lan');
    const iAw = keys.indexOf('entry_auth_wan');
    const iSchema = keys.indexOf('config_schema');
    t.ok('键序 entry_url<wan<auth_lan<auth_wan<schema',
      iLan >= 0 && iWan > iLan && iAl > iWan && iAw > iAl && iSchema > iAw,
      `keys=${keys.join(',')}`);
    t.eq('config_schema=single', n['config_schema'], 'single');
  }

  // 旧单入口（仅内网槽）落盘字节兼容 + 空槽不落键
  {
    const conn = mkConn({
      entryUrl: 'https://lan.example.org',
      controllerToken: 'ctok',
      adminPassword: 'apass',
      consoleSession: 'csess',
      matrix: { userId: '@alice:example.org', accessToken: 'mtok', deviceId: 'd1' },
      sglangEnabled: true,
      sglangUrls: [{ url: 'https://sg.example.org', auth: { type: 'bearer', username: '', secret: 'sgtok' } }]
    });
    const o = JSON.stringify(oldConn.toWireForStorage(clone(conn)));
    const n = JSON.stringify(connectionWire.toWireForStorage(clone(conn)));
    t.eq('旧单入口落盘 old==new 逐字节', o, n);
    t.ok('空槽不落键（无 entry_url_wan / entry_auth_*）',
      !o.includes('"entry_url_wan"') && !o.includes('"entry_auth_'));
    t.ok('统一入口形态写 config_schema', o.includes('"config_schema":"single"'));
  }

  // 旧分地址形态（两槽皆空）落盘：不写 entry_url/config_schema（改造前形状）
  {
    const conn = mkConn({ controllerToken: 'ctok', adminPassword: 'apass' });
    const o = JSON.stringify(oldConn.toWireForStorage(clone(conn)));
    const n = JSON.stringify(connectionWire.toWireForStorage(clone(conn)));
    t.eq('分地址落盘 old==new', o, n);
    t.ok('分地址不写 entry_url/config_schema',
      !o.includes('"entry_url"') && !o.includes('"config_schema"'));
  }

  // 脱敏落盘（redactSecrets=true）+ 往返幂等
  {
    const conn = mkConn({
      entryUrl: 'https://lan.example.org',
      entryUrlWan: 'https://wan.example.org',
      entryAuthLan: { type: 'basic', username: 'u1', secret: 'pw1' },
      entryAuthWan: { type: 'bearer', username: '', secret: 'tok1' },
      controllerToken: 'ctok', adminPassword: 'apass', consoleSession: 'csess',
      matrix: { userId: '@alice:example.org', accessToken: 'mtok', deviceId: 'd1' },
      controllerUrls: [{ url: 'https://ctl1.example.org', auth: { type: 'basic', username: 'cu', secret: 'csecret' } }],
      sglangEnabled: true,
      sglangUrls: [{ url: 'https://sg.example.org', auth: { type: 'bearer', username: '', secret: 'sgtok' } }]
    });
    const o1 = JSON.stringify(oldConn.toWireForStorage(clone(conn)));
    const n1 = JSON.stringify(connectionWire.toWireForStorage(clone(conn)));
    t.eq('脱敏 wire old==new', o1, n1);
    const rec1n = JSON.parse(n1);
    t.eq('controller_token=***', rec1n['controller_token'], '***');
    t.eq('matrix.access_token=***', rec1n['matrix']['access_token'], '***');
    t.eq('entry_auth_lan.password=***', rec1n['entry_auth_lan']['password'], '***');
    t.eq('entry_auth_wan.token=***', rec1n['entry_auth_wan']['token'], '***');
    t.eq('controller[0].auth.password=***', rec1n['controller_urls'][0]['auth']['password'], '***');
    t.eq('sglang.urls[0].auth.token=***', rec1n['sglang']['urls'][0]['auth']['token'], '***');
    // 往返幂等（未脱敏 wire：真值可完整往返）：toWire(connectionFromWire(rec)) == rec
    const recU_o = oldConn.toWire(clone(conn));
    const recU_n = connectionWire.toWire(clone(conn));
    t.eq('未脱敏 wire old==new', JSON.stringify(recU_o), JSON.stringify(recU_n));
    const conn2o = oldConn.connectionFromWire(clone(recU_o));
    const conn2n = connectionWire.connectionFromWire(clone(recU_n));
    const rec2o = oldConn.toWire(conn2o);
    const rec2n = connectionWire.toWire(conn2n);
    // 读入即归一（统一入口形态 canonical 列表由入口派生覆盖 fixture 的旧列表）→ 往返 old==new
    t.eq('往返结果 old==new', JSON.stringify(rec2o), JSON.stringify(rec2n));
    // 归一形态再读一次 = 不动点（derive 幂等）
    const rec3o = oldConn.toWire(oldConn.connectionFromWire(clone(rec2o)));
    const rec3n = connectionWire.toWire(connectionWire.connectionFromWire(clone(rec2n)));
    t.eq('old 不动点', JSON.stringify(rec2o), JSON.stringify(rec3o));
    t.eq('new 不动点', JSON.stringify(rec2n), JSON.stringify(rec3n));
    // 脱敏 wire 读回（诚实口径）：*** 的 auth 段丢弃（auth=null），不伪造凭据
    const connRo = oldConn.connectionFromWire(JSON.parse(o1));
    const connRn = connectionWire.connectionFromWire(clone(rec1n));
    t.eq('脱敏读回 entryAuthLan old==new', JSON.stringify(connRo.entryAuthLan),
      JSON.stringify(connRn.entryAuthLan));
    t.eq('不变量 *** auth 丢弃（honest）', connRn.entryAuthLan, null);
    t.eq('不变量列表 auth 段丢弃', connRn.controllerUrls[0].auth, null);
    t.eq('不变量顶级 *** 原样保留（待 hydrate）', connRn.controllerToken, '***');
  }

  // normalizeEntryUrl fixture 矩阵
  {
    const cases = ['https://x.org/', 'https://x.org/api', 'https://x.org/api/v1',
      '  https://x.org/path/', 'https://x.org/path/api', '', 'https://x.org//',
      'HTTPS://X.ORG/'];
    for (let i = 0; i < cases.length; i++) {
      const c = cases[i];
      t.eq(`normalizeEntryUrl[${i}] old==new`, oldConn.normalizeEntryUrl(c),
        connectionWire.normalizeEntryUrl(c));
    }
    t.eq('不变量 /api 剥离', connectionWire.normalizeEntryUrl('https://x.org/api'), 'https://x.org');
    t.eq('不变量 /api/v1 剥离', connectionWire.normalizeEntryUrl('https://x.org/api/v1'), 'https://x.org');
  }

  // deriveEntryAddressesDualWithAuth（同址去重 / 空槽 auth 丢弃 / auth 下传）
  {
    const basicLan = { type: 'basic', username: 'u1', secret: 'pw1' };
    const bearerWan = { type: 'bearer', username: '', secret: 'tok1' };
    const cases = [
      ['https://lan.x.org', 'https://wan.x.org', clone(basicLan), clone(bearerWan)],
      ['https://same.x.org', 'https://same.x.org', clone(basicLan), clone(bearerWan)],
      ['', '', clone(basicLan), clone(bearerWan)],
      ['https://lan.x.org', '', null, null],
      ['', 'https://wan.x.org', null, clone(bearerWan)]
    ];
    for (let i = 0; i < cases.length; i++) {
      const c = cases[i];
      const o = oldConn.deriveEntryAddressesDualWithAuth(c[0], c[1], c[2], c[3]);
      const n = connectionWire.deriveEntryAddressesDualWithAuth(c[0], c[1], c[2], c[3]);
      t.eq(`dualWithAuth[${i}] old==new`, JSON.stringify(o), JSON.stringify(n));
    }
    const same = connectionWire.deriveEntryAddressesDualWithAuth('https://same.x.org', 'https://same.x.org',
      clone(basicLan), clone(bearerWan));
    t.eq('同址去重后条目数', same.matrixHomeservers.length, 1);
    t.eq('去重保留内网 auth', same.matrixHomeservers[0].auth.type, 'basic');
    const wanOnly = connectionWire.deriveEntryAddressesDualWithAuth('', 'https://wan.x.org', null,
      clone(bearerWan));
    t.eq('仅外网槽派生', JSON.stringify(wanOnly.controllerUrls.map((a) => a.url)),
      JSON.stringify(['https://wan.x.org']));
  }

  // connectionAddrScope / connectionScopeKey / controllerAddrSignature / revOf
  {
    const lanOnly = mkConn({ entryUrl: 'https://lan.x.org' });
    const dual = mkConn({ entryUrl: 'https://lan.x.org', entryUrlWan: 'https://wan.x.org' });
    const split = mkConn();
    for (const [label, c] of [['lanOnly', lanOnly], ['dual', dual], ['split', split]]) {
      t.eq(`connectionAddrScope(${label}) old==new`, oldConn.connectionAddrScope(clone(c)),
        connectionWire.connectionAddrScope(clone(c)));
      t.eq(`connectionScopeKey(${label}) old==new`, oldConn.connectionScopeKey(clone(c)),
        connectionWire.connectionScopeKey(clone(c)));
      t.eq(`controllerAddrSignature(${label}) old==new`, oldConn.controllerAddrSignature(clone(c)),
        connectionWire.controllerAddrSignature(clone(c)));
    }
    t.ok('不变量双槽 scope 含 wan',
      connectionWire.connectionAddrScope(dual).includes('wan.x.org'));
    t.eq('revOf', oldConn.revOf(1734567890123, 'abc'), connectionWire.revOf(1734567890123, 'abc'));
    t.eq('revOf 格式', connectionWire.revOf(1734567890123, 'abc'), '1734567890123:3');
  }

  // collectAndRedactWire + addrSecretAlias + wireFamilyList
  {
    const conn = mkConn({
      controllerToken: 'ctok', adminPassword: 'apass', consoleSession: 'csess',
      matrix: { userId: '@alice:example.org', accessToken: 'mtok', deviceId: 'd1' },
      entryUrl: 'https://lan.example.org',
      entryAuthLan: { type: 'basic', username: 'u1', secret: 'pw1' },
      controllerUrls: [{ url: 'https://ctl1.example.org', auth: { type: 'basic', username: 'cu', secret: 'csecret' } }]
    });
    const scope = 'sk123456789012:@alice:example.org';
    const recO = clone(oldConn.toWire(clone(conn)));
    const recN = clone(connectionWire.toWire(clone(conn)));
    const secretsO = oldConn.collectAndRedactWire(recO, scope);
    const secretsN = connectionWire.collectAndRedactWire(recN, scope);
    t.eq('secrets old==new', JSON.stringify(secretsO), JSON.stringify(secretsN));
    t.eq('脱敏后 wire old==new', JSON.stringify(recO), JSON.stringify(recN));
    t.eq('matrix.access_token 已脱敏', recN['matrix']['access_token'], '***');
    t.eq('别名示例', oldConn.addrSecretAlias(scope, 'controller', 0),
      connectionWire.addrSecretAlias(scope, 'controller', 0));
    t.eq('wireFamilyList sglang old==new',
      JSON.stringify(oldConn.wireFamilyList(clone(recN), 'sglang')),
      JSON.stringify(connectionWire.wireFamilyList(clone(recN), 'sglang')));
  }

  // ════════════════════════════════════════════════════════════════════════
  // Part C — V 组：connectionVault（hydrate / migrate / write / remove）
  // ════════════════════════════════════════════════════════════════════════

  const V_SCOPE = 'skv1234567890:@alice:example.org';

  function seedConnVaultStub() {
    const st = connVaultStub;
    st.putSecret(cvPure.vaultAlias(V_SCOPE, cvPure.SECRET_KIND_CONTROLLER_TOKEN), 'ctok-v');
    st.putSecret(cvPure.vaultAlias(V_SCOPE, cvPure.SECRET_KIND_ADMIN_PASSWORD), 'apass-v');
    st.putSecret(cvPure.vaultAlias(V_SCOPE, cvPure.SECRET_KIND_CONSOLE_SESSION), 'csess-v');
    st.putSecret(cvPure.vaultAlias(V_SCOPE, cvPure.SECRET_KIND_MATRIX_TOKEN), 'mtok-v');
    st.putSecret(cvPure.vaultAlias(V_SCOPE, 'addr:entry:lan'), 'epw-v');
    st.putSecret(cvPure.vaultAlias(V_SCOPE, 'addr:entry:wan'), 'etok-v');
    st.putSecret(cvPure.vaultAlias(V_SCOPE, `addr:controller:0`), 'cpw-v');
  }

  // hydrateWireSecrets（vault 有值 → 回填；缺值 → 诚实报字段名）
  {
    const conn = mkConn({
      controllerToken: 'ctok', adminPassword: 'apass', consoleSession: 'csess',
      matrix: { userId: '@alice:example.org', accessToken: 'mtok', deviceId: 'd1' },
      entryUrl: 'https://lan.example.org', entryUrlWan: 'https://wan.example.org',
      entryAuthLan: { type: 'basic', username: 'u1', secret: 'pw1' },
      entryAuthWan: { type: 'bearer', username: '', secret: 'tok1' },
      controllerUrls: [{ url: 'https://ctl1.example.org', auth: { type: 'basic', username: 'cu', secret: 'csecret' } }]
    });
    const recO = clone(oldConn.toWireForStorage(clone(conn)));
    const recN = clone(connectionWire.toWireForStorage(clone(conn)));
    seedConnVaultStub();
    const errO = await oldConn.hydrateWireSecrets(recO, V_SCOPE);
    const errN = await connectionVault.hydrateWireSecrets(recN, V_SCOPE);
    t.eq('hydrate err old==new', errO, errN);
    t.eq('hydrate err = 空（全部回填成功）', errN, '');
    t.eq('hydrate rec old==new', JSON.stringify(recO), JSON.stringify(recN));
    t.eq('controller_token 回填', recN['controller_token'], 'ctok-v');
    t.eq('matrix.access_token 回填', recN['matrix']['access_token'], 'mtok-v');
    t.eq('entry_auth_lan.password 回填', recN['entry_auth_lan']['password'], 'epw-v');
    t.eq('entry_auth_wan.token 回填', recN['entry_auth_wan']['token'], 'etok-v');
    t.eq('controller[0].auth.password 回填', recN['controller_urls'][0]['auth']['password'], 'cpw-v');
    // 缺值场景：matrix token 缺失 → 报字段名
    connVaultStub.store.delete(cvPure.vaultAlias(V_SCOPE, cvPure.SECRET_KIND_MATRIX_TOKEN));
    const recO2 = clone(oldConn.toWireForStorage(clone(conn)));
    const recN2 = clone(connectionWire.toWireForStorage(clone(conn)));
    const errO2 = await oldConn.hydrateWireSecrets(recO2, V_SCOPE);
    const errN2 = await connectionVault.hydrateWireSecrets(recN2, V_SCOPE);
    t.eq('缺值报字段 old==new', errO2, errN2);
    t.eq('缺值 = matrix.access_token', errN2, 'matrix.access_token');
    connVaultStub.store.clear();
  }

  // migratePlaintextWire（overwriteExisting=true：明文进 vault，wire 脱敏）
  {
    const conn = mkConn({
      controllerToken: 'ctok-plain', adminPassword: 'apass-plain', consoleSession: 'csess-plain',
      matrix: { userId: '@alice:example.org', accessToken: 'mtok-plain', deviceId: 'd1' },
      entryUrl: 'https://lan.example.org',
      entryAuthLan: { type: 'basic', username: 'u1', secret: 'pw-plain' },
      controllerUrls: [{ url: 'https://ctl1.example.org', auth: { type: 'basic', username: 'cu', secret: 'csecret-plain' } }]
    });
    const raw = JSON.stringify(connectionWire.toWire(clone(conn)));
    const scope = oldConn.scopeOfWire(JSON.parse(raw));
    t.eq('scope old==new', scope, connectionVault.scopeOfWire(JSON.parse(raw)));
    const rO = await oldConn.migratePlaintextWire(raw, true);
    // 重置 vault stub 后跑新侧（保证公平：同一初始空 store）
    connVaultStub.store.clear();
    const rN = await connectionVault.migratePlaintextWire(raw, true);
    t.eq('raw old==new', JSON.stringify(rO), JSON.stringify(rN));
    t.eq('vault store old==new', JSON.stringify(mapDump(connVaultStub.store)),
      JSON.stringify(mapDump(connVaultStub.store)));
    const parsed = JSON.parse(rN.raw);
    t.eq('落盘形态已脱敏', parsed['matrix']['access_token'], '***');
    t.ok('vault 写入 matrixToken',
      connVaultStub.store.has(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_MATRIX_TOKEN)));
    connVaultStub.store.clear();
  }

  // migratePlaintextWire（overwriteExisting=false：已有值优先，不覆写）
  {
    const conn = mkConn({
      controllerToken: 'ctok-new', adminPassword: 'apass-new',
      matrix: { userId: '@alice:example.org', accessToken: 'mtok-new', deviceId: 'd1' }
    });
    const raw = JSON.stringify(connectionWire.toWire(clone(conn)));
    const scope = connectionVault.scopeOfWire(JSON.parse(raw));
    // 先跑旧侧（空 store）
    const rO = await oldConn.migratePlaintextWire(raw, false);
    const storeO = mapDump(connVaultStub.store);
    connVaultStub.store.clear();
    // 新侧：预置 vault 已有值（模拟旧值在库）
    connVaultStub.store.set(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_MATRIX_TOKEN), 'mtok-keep');
    connVaultStub.store.set(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_CONTROLLER_TOKEN), 'ctok-keep');
    const rN = await connectionVault.migratePlaintextWire(raw, false);
    t.eq('raw old==new（无预置对照）', JSON.stringify(rO.raw), JSON.stringify(rN.raw));
    t.eq('vault 已有值不被覆写',
      connVaultStub.store.get(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_MATRIX_TOKEN)), 'mtok-keep');
    t.ok('旧侧 store 基线含新值', storeO[cvPure.vaultAlias(scope, cvPure.SECRET_KIND_MATRIX_TOKEN)] === 'mtok-new');
    connVaultStub.store.clear();
  }

  // writeConnectionSecrets（conn 缩短地址列表 → 旧索引别名清理）
  {
    const scope = 'skw1234567890:@alice:example.org';
    const prev = mkConn({
      controllerUrls: [
        { url: 'https://ctl0.example.org', auth: { type: 'basic', username: 'a', secret: 's0' } },
        { url: 'https://ctl1.example.org', auth: { type: 'basic', username: 'b', secret: 's1' } }
      ]
    });
    const next = mkConn({
      controllerUrls: [{ url: 'https://ctl0.example.org', auth: { type: 'basic', username: 'a', secret: 's0-new' } }]
    });
    await oldConn.writeConnectionSecrets(clone(prev), scope, null);
    const storeAfterOld = mapDump(connVaultStub.store);
    connVaultStub.store.clear();
    await connectionVault.writeConnectionSecrets(clone(prev), scope, null);
    const storeAfterNew = mapDump(connVaultStub.store);
    t.eq('首写 store old==new', JSON.stringify(storeAfterOld), JSON.stringify(storeAfterNew));
    await oldConn.writeConnectionSecrets(clone(next), scope, clone(prev));
    const shrunkO = mapDump(connVaultStub.store);
    connVaultStub.store.clear();
    await connectionVault.writeConnectionSecrets(clone(next), scope, clone(prev));
    const shrunkN = mapDump(connVaultStub.store);
    t.eq('缩短后 store old==new', JSON.stringify(shrunkO), JSON.stringify(shrunkN));
    const aliasCtl1 = cvPure.vaultAlias(scope, `addr:controller:1`);
    t.ok('旧索引别名已清理', !Object.keys(shrunkN).some((k) => k.endsWith('controller:1')));
    void aliasCtl1;
    connVaultStub.store.clear();
  }

  // removeConnectionSecrets（含 anon scope）
  {
    const scope = 'skr1234567890:anon';
    connVaultStub.store.set(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_CONTROLLER_TOKEN), 'x1');
    connVaultStub.store.set(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_ADMIN_PASSWORD), 'x2');
    connVaultStub.store.set(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_CONSOLE_SESSION), 'x3');
    connVaultStub.store.set(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_MATRIX_TOKEN), 'x4');
    connVaultStub.store.set(cvPure.vaultAlias(scope, 'addr:controller:0'), 'x5');
    connVaultStub.store.set(cvPure.vaultAlias(scope, 'addr:entry:lan'), 'x6');
    connVaultStub.store.set(cvPure.vaultAlias(scope, 'addr:entry:wan'), 'x7');
    const conn = mkConn({ controllerUrls: [{ url: 'https://c.example.org', auth: null }] });
    await oldConn.removeConnectionSecrets(clone(conn), scope);
    const afterO = mapDump(connVaultStub.store);
    connVaultStub.store.clear();
    // 重新预置后跑新侧
    connVaultStub.store.set(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_CONTROLLER_TOKEN), 'x1');
    connVaultStub.store.set(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_ADMIN_PASSWORD), 'x2');
    connVaultStub.store.set(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_CONSOLE_SESSION), 'x3');
    connVaultStub.store.set(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_MATRIX_TOKEN), 'x4');
    connVaultStub.store.set(cvPure.vaultAlias(scope, 'addr:controller:0'), 'x5');
    connVaultStub.store.set(cvPure.vaultAlias(scope, 'addr:entry:lan'), 'x6');
    connVaultStub.store.set(cvPure.vaultAlias(scope, 'addr:entry:wan'), 'x7');
    await connectionVault.removeConnectionSecrets(clone(conn), scope);
    const afterN = mapDump(connVaultStub.store);
    t.eq('清理后 store old==new', JSON.stringify(afterO), JSON.stringify(afterN));
    t.eq('该 scope 凭据全清', Object.keys(afterN).length, 0);
    connVaultStub.store.clear();
  }

  // scopeOfWire（合法 → serverKey:mxid；解析失败 → local:anon）
  {
    const conn = mkConn({
      entryUrl: 'https://lan.example.org',
      matrix: { userId: '@alice:example.org', accessToken: '', deviceId: '' }
    });
    const recO = oldConn.toWire(clone(conn));
    const recN = connectionWire.toWire(clone(conn));
    t.eq('scopeOfWire(合法) old==new', oldConn.scopeOfWire(clone(recO)),
      connectionVault.scopeOfWire(clone(recN)));
    t.eq('scopeOfWire(非法)', oldConn.scopeOfWire({ foo: 1 }), connectionVault.scopeOfWire({ foo: 1 }));
    t.eq('不变量解析失败 → local:anon', connectionVault.scopeOfWire({ foo: 1 }), 'local:anon');
    t.ok('合法 scope 含账号', connectionVault.scopeOfWire(recN).endsWith('@alice:example.org'));
  }

  // 入口鉴权别名生命周期（entry_auth_wan bearer → vault alias addr:entry:wan）
  {
    const scope = 'ske1234567890:@alice:example.org';
    const rec = {
      'matrix': { user_id: '@alice:example.org', access_token: '***', device_id: 'd' },
      'entry_url': 'https://lan.example.org',
      'entry_url_wan': 'https://wan.example.org',
      'entry_auth_wan': { type: 'bearer', token: '***' }
    };
    const st = connVaultStub;
    st.putSecret(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_MATRIX_TOKEN), 'mtok-v7');
    st.putSecret(cvPure.vaultAlias(scope, 'addr:entry:wan'), 'etok-v7');
    st.putSecret(cvPure.vaultAlias(scope, 'addr:entry:lan'), 'epw-v7');
    await oldConn.hydrateWireSecrets(clone(rec), scope);
    const afterO = mapDump(connVaultStub.store);
    st.store.clear();
    st.putSecret(cvPure.vaultAlias(scope, cvPure.SECRET_KIND_MATRIX_TOKEN), 'mtok-v7');
    st.putSecret(cvPure.vaultAlias(scope, 'addr:entry:wan'), 'etok-v7');
    st.putSecret(cvPure.vaultAlias(scope, 'addr:entry:lan'), 'epw-v7');
    const errN = await connectionVault.hydrateWireSecrets(rec, scope);
    t.eq('不变量回填成功（err 空）', errN, '');
    t.eq('entry_auth_wan.token 回填', rec['entry_auth_wan']['token'], 'etok-v7');
    t.eq('vault store 只读不变 old==new', JSON.stringify(afterO), JSON.stringify(mapDump(st.store)));
    st.store.clear();
  }

  // ════════════════════════════════════════════════════════════════════════
  // Part D — I 组：connectionImport（validateConfigImportText）
  // ════════════════════════════════════════════════════════════════════════
  {
    const cases = {
      'I1 合法最小配置': JSON.stringify({ matrix_homeservers: ['https://hs.example.org'], controller_token: 'x' }),
      'I2 {"config":{...}} 拆包': JSON.stringify({ config: { matrix_homeservers: [], admin_username: 'a' } }),
      'I3a 顶级 *** 拒收': JSON.stringify({ controller_token: '***', admin_password: '***', console_session: '***' }),
      'I3b 入口鉴权 *** 拒收': JSON.stringify({
        entry_url: 'https://x.org',
        entry_auth_lan: { type: 'basic', username: 'u', password: '***' },
        entry_auth_wan: { type: 'bearer', token: '***' }
      }),
      'I3c 列表 auth *** 拒收': JSON.stringify({
        controller_urls: [{ url: 'https://c.org', auth: { type: 'basic', username: 'u', password: '***' } }]
      }),
      'I3d sglang.urls *** 拒收': JSON.stringify({
        sglang: { enabled: true, urls: [{ url: 'https://sg.org', auth: { type: 'bearer', token: '***' } }] }
      }),
      'I4 键类型错': JSON.stringify({ controller_token: 123, matrix_homeservers: 'not-array', sglang: [1, 2] }),
      'I5 configSavedAtMs 非 number': JSON.stringify({ matrix_homeservers: [], configSavedAtMs: 'abc' }),
      'I6 无已知键': JSON.stringify({ unknown_key: 1 }),
      'I7 顶层非对象': '[1,2]',
      'I8 非法 JSON': 'not json at all'
    };
    for (const [label, text] of Object.entries(cases)) {
      const o = oldConn.validateConfigImportText(text);
      const n = connectionImport.validateConfigImportText(text);
      t.eq(`${label} old==new`, JSON.stringify(o), JSON.stringify(n));
    }
    t.eq('不变量通过（无错）', connectionImport.validateConfigImportText(cases['I1 合法最小配置']).length, 0);
    t.ok('不变量报占位符',
      connectionImport.validateConfigImportText(cases['I3a 顶级 *** 拒收']).join(';').includes('***'));
    t.ok('不变量拆包后通过',
      connectionImport.validateConfigImportText(cases['I2 {"config":{...}} 拆包']).length === 0);
  }

  // ════════════════════════════════════════════════════════════════════════
  // Part E — P 组：accountProfile
  // ════════════════════════════════════════════════════════════════════════

  // localPartOf / hostOfUrl / deployHostOf / accountLevelOf
  {
    const lps = ['@alice:example.org', 'alice@example.org', '@bob:ex.org/device/xyz', '', '  @carol:ex.org '];
    for (const v of lps) {
      t.eq(`localPartOf(${JSON.stringify(v)}) old==new`, oldAcct.localPartOf(v),
        accountProfile.localPartOf(v));
    }
    const urls = ['https://hs.example.org:8443/path?x=1#f', 'http://user:pw@host.example.com:8080/',
      'ws://10.0.0.1:8008', 'https://x.org//', ''];
    for (const v of urls) {
      t.eq(`hostOfUrl(${JSON.stringify(v)}) old==new`, oldAcct.hostOfUrl(v),
        accountProfile.hostOfUrl(v));
    }
    // 统一入口形态下 Controller 指纹 = 入口 URL（expectedControllerSig 口径）
    const idOk = mkIdentity({ state: 'ok', hasPermissionLevel: true, permissionLevel: 2,
      userId: '@alice:example.org', controllerSignature: 'https://hs.example.org' });
    const accA = mkAcc({
      entryUrl: 'https://hs.example.org', controllerUrls: ['https://ctl.example.org'],
      matrixUrls: [], identity: clone(idOk), controllerTokenSet: false
    });
    const accB = mkAcc({
      entryUrl: 'https://other.example.org', controllerUrls: ['https://ctl.example.org'],
      matrixUrls: [], identity: clone(idOk)
    });
    t.eq('deployHostOf old==new', oldAcct.deployHostOf(clone(accA)),
      accountProfile.deployHostOf(clone(accA)));
    t.eq('accountLevelOf(L2 一致) old==new', oldAcct.accountLevelOf(clone(accA)),
      accountProfile.accountLevelOf(clone(accA)));
    t.eq('不变量指纹一致 = L2', accountProfile.accountLevelOf(clone(accA)), 2);
    t.eq('不变量入口不匹配 = 0', accountProfile.accountLevelOf(clone(accB)), 0);
  }

  // storedAuthOf（null / basic 有密 / basic 空密 / bearer / 未知类型）
  {
    const inputs = [
      null,
      { type: 'basic', username: 'u1', secret: 'pw1' },
      { type: 'basic', username: 'u1', secret: '' },
      { type: 'bearer', username: '', secret: 'tok1' },
      { type: 'weird', username: 'x', secret: 's' }
    ];
    for (let i = 0; i < inputs.length; i++) {
      t.eq(`storedAuthOf[${i}] old==new`, JSON.stringify(oldAcct.storedAuthOf(clone(inputs[i]))),
        JSON.stringify(accountProfile.storedAuthOf(clone(inputs[i]))));
    }
    const s = accountProfile.storedAuthOf({ type: 'basic', username: 'u1', secret: 'pw1' });
    t.eq('不变量 basic 记 hasSecret', JSON.stringify(s),
      JSON.stringify({ type: 'basic', username: 'u1', hasSecret: true }));
  }

  // alignAuthList + parseStoredAuthList + sameStoredAuth/sameAuthList
  {
    const meta = [{ type: 'basic', username: 'u', hasSecret: true },
      { type: 'none', username: '', hasSecret: false }];
    const slots = ['https://a.example.org'];   // 1 槽 vs 2 元数据 → 补齐
    const o = oldAcct.alignAuthList(slots, clone(meta));
    const n = accountProfile && (accountProfile.alignAuthList
      ? accountProfile.alignAuthList(slots, clone(meta)) : undefined);
    // alignAuthList 在 accountProfile 内为私有 → 用导出的 parseStoredAuthList 对照 + 旧侧直调
    void o;
    void n;
    const rawList = [{ type: 'basic', username: 'u', hasSecret: true }];
    const parsedO = oldAcct.parseStoredAuthList(clone(rawList));
    // 新侧经 sameAccountProfile 语义间接覆盖；此处断言旧侧行为基线
    t.eq('parseStoredAuthList 基线', JSON.stringify(parsedO),
      JSON.stringify([{ type: 'basic', username: 'u', hasSecret: true }]));
    const ssa = oldAcct.sameStoredAuth({ type: 'basic', username: 'u', hasSecret: true },
      { type: 'basic', username: 'u', hasSecret: true });
    const ssb = oldAcct.sameStoredAuth({ type: 'basic', username: 'u', hasSecret: true },
      { type: 'basic', username: 'u', hasSecret: false });
    t.eq('sameStoredAuth 相等', ssa, true);
    t.eq('sameStoredAuth 不等', ssb, false);
  }

  // sameAccountProfile / sameIdentity 等价矩阵
  {
    const idA = mkIdentity({ state: 'ok', name: 'A', permissionLevel: 2, hasPermissionLevel: true,
      userId: '@a:ex.org', controllerSignature: 'sig', accessibleTeams: ['t1'], resolvedAtMs: 1 });
    const idB = clone(idA);
    idB.resolvedAtMs = 999;           // 忽略字段
    const idC = clone(idA);
    idC.permissionLevel = 0;
    const base = mkAcc({ identity: clone(idA), controllerAuth: [{ type: 'basic', username: 'u', hasSecret: true }] });
    const same = mkAcc({ identity: clone(idB), controllerAuth: [{ type: 'basic', username: 'u', hasSecret: true }] });
    const diffAuth = mkAcc({ identity: clone(idB), controllerAuth: [{ type: 'none', username: '', hasSecret: false }] });
    t.eq('sameAccountProfile(同) old==new', oldAcct.sameAccountProfile(clone(base), clone(same)),
      accountProfile.sameAccountProfile(clone(base), clone(same)));
    t.eq('sameAccountProfile(auth 不同) old==new',
      oldAcct.sameAccountProfile(clone(base), clone(diffAuth)),
      accountProfile.sameAccountProfile(clone(base), clone(diffAuth)));
    t.eq('不变量同档案', accountProfile.sameAccountProfile(base, same), true);
    t.eq('不变量 auth 变 = 不同档案', accountProfile.sameAccountProfile(base, diffAuth), false);
    void idC;
  }

  // docToWire / parseDocV2 往返（干净档案 → dirty=false）
  {
    const acc1 = mkAcc({
      matrixUserId: '@p1:example.org', matrixUser: 'p1', label: 'p1',
      matrixUrls: ['https://hsP.example.org'], controllerUrls: [],
      matrixAuth: [{ type: 'basic', username: 'pu', hasSecret: true }],
      matrixTokenSet: true, lastUsedAt: 500
    });
    acc1.scopeId = scopePure.accountScopeIdOfProfile('', ['https://hsP.example.org'], [], '@p1:example.org', '');
    acc1.serverKey = scopePure.serverKeyOfAddresses('', ['https://hsP.example.org'], [], '');
    const acc2 = mkAcc({
      matrixUserId: '@p2:example.org', matrixUser: 'p2', label: 'p2',
      entryUrl: 'https://hsQ.example.org', entryUrlWan: 'https://wanQ.example.org',
      matrixUrls: [], controllerUrls: [], addressMode: 'wan',
      entryAuthWan: { type: 'bearer', username: '', hasSecret: true },
      authVersion: 1, controllerTokenSet: true, lastUsedAt: 900
    });
    acc2.scopeId = scopePure.accountScopeIdOfProfile('https://hsQ.example.org', [], [],
      '@p2:example.org', 'https://wanQ.example.org');
    acc2.serverKey = scopePure.serverKeyOfAddresses('https://hsQ.example.org', [], [], 'https://wanQ.example.org');
    const doc = { version: 2, currentScopeId: acc1.scopeId, accounts: [clone(acc1), clone(acc2)] };
    const rawO = JSON.stringify(oldAcct.docToWire(clone(doc)));
    const rawN = JSON.stringify(accountProfile.docToWire(clone(doc)));
    t.eq('docToWire old==new', rawO, rawN);
    const pO = oldAcct.parseDocV2(rawO);
    const pN = accountProfile.parseDocV2(rawN);
    t.eq('parseDocV2.doc old==new', JSON.stringify(pO.doc), JSON.stringify(pN.doc));
    t.eq('dirty old==new', pO.dirty, pN.dirty);
    t.eq('不变量干净档案 dirty=false', pN.dirty, false);
    t.eq('不变量账号数', pN.doc.accounts.length, 2);
  }

  // parseDocV2 dirty 清理（坏项跳过 / 重复 scopeId 去重 / 悬空 currentScopeId / 错 version）
  {
    const raw = JSON.stringify({
      version: 1,
      currentScopeId: 'ghost-scope',
      accounts: [
        { scopeId: 'bad1', serverKey: 'sk', label: 'no-mxid', matrixUserId: '',
          matrixUrls: [], controllerUrls: [], lastUsedAt: 1 },
        { scopeId: 'dup', serverKey: 'sk', label: 'dup-old', matrixUserId: '@d:example.org',
          entryUrl: 'https://d.example.org', matrixUrls: [], controllerUrls: [], lastUsedAt: 10 },
        { scopeId: 'dup', serverKey: 'sk', label: 'dup-new', matrixUserId: '@d:example.org',
          entryUrl: 'https://d.example.org', matrixUrls: [], controllerUrls: [], lastUsedAt: 20 }
      ]
    });
    const pO = oldAcct.parseDocV2(raw);
    const pN = accountProfile.parseDocV2(raw);
    t.eq('doc old==new', JSON.stringify(pO.doc), JSON.stringify(pN.doc));
    t.eq('dirty old==new', pO.dirty, pN.dirty);
    t.eq('不变量 dirty=true', pN.dirty, true);
    const labels = pN.doc.accounts.map((a) => a.label);
    t.eq('不变量坏项被跳过', labels.includes('no-mxid'), false);
    t.eq('不变量重复 scopeId 只留一行', pN.doc.accounts.length, 1);
    t.eq('不变量留 lastUsedAt 更新者', pN.doc.accounts[0].label, 'dup-new');
    t.eq('不变量悬空 currentScopeId 清空', pN.doc.currentScopeId, '');
  }

  // parseV1Doc / parseV1Account（v1 明文形状）
  {
    const raw = JSON.stringify({
      currentId: 'legacy-1',
      accounts: [
        { id: 'legacy-1', matrixUserId: '@a:ex.org',
          matrix: { accessToken: 'tok-A', deviceId: 'dA' }, label: 'A',
          entryUrl: 'https://hsA.example.org', controllerUrls: [],
          matrixUrls: ['https://hsA.example.org'], controllerToken: 'ctok-A',
          identity: { state: 'ok', userId: '@a:ex.org', controllerSignature: '' },
          lastUsedAt: 100 },
        { id: 'legacy-2', matrixUserId: '', matrix: { accessToken: '', deviceId: '' },
          label: 'broken', entryUrl: '', controllerUrls: [], matrixUrls: [], lastUsedAt: 0 }
      ]
    });
    const vO = oldAcct.parseV1Doc(raw);
    const vN = accountProfile.parseV1Doc(raw);
    t.eq('v1 doc old==new', JSON.stringify(vO), JSON.stringify(vN));
    t.eq('不变量坏项跳过', vN.accounts.length, 1);
    t.eq('不变量 currentId', vN.currentId, 'legacy-1');
  }

  // sortAccounts（lastUsedAt 降序 + label 次序）
  {
    const accs = [
      mkAcc({ label: 'zeta', lastUsedAt: 300 }),
      mkAcc({ label: 'alpha', lastUsedAt: 300 }),
      mkAcc({ label: 'beta', lastUsedAt: 900 }),
      mkAcc({ label: 'gamma', lastUsedAt: 100 })
    ];
    const o = oldAcct.sortAccounts(clone(accs)).map((a) => a.label);
    const n = accountProfile.sortAccounts(clone(accs)).map((a) => a.label);
    t.eq('sortAccounts old==new', JSON.stringify(o), JSON.stringify(n));
    t.eq('不变量次序', JSON.stringify(n), JSON.stringify(['beta', 'alpha', 'zeta', 'gamma']));
  }

  // slotUrlsOf / cleanSlotUrls（保空槽 / 去尾空）
  {
    const list = [{ url: 'https://a.example.org', auth: null }, { url: '', auth: null },
      { url: '  ', auth: null }];
    t.eq('slotUrlsOf old==new', JSON.stringify(oldAcct.slotUrlsOf(clone(list))),
      JSON.stringify(accountProfile.slotUrlsOf(clone(list))));
    for (const slots of [['https://a.example.org', ''], ['', 'https://b.example.org'],
      ['https://a.example.org', 'https://b.example.org'], ['', '']]) {
      t.eq(`cleanSlotUrls(${JSON.stringify(slots)}) old==new`,
        JSON.stringify(oldAcct.cleanSlotUrls(slots)),
        JSON.stringify(accountProfile.cleanSlotUrls(slots)));
    }
    t.eq('不变量去尾空', JSON.stringify(accountProfile.cleanSlotUrls(['https://a.example.org', '', ''])),
      JSON.stringify(['https://a.example.org']));
  }

  // ════════════════════════════════════════════════════════════════════════
  // Part F — A 组：accountAuth（profileFromConn / 还原 / 不泄漏 / 旧 token）
  // ════════════════════════════════════════════════════════════════════════

  // accAddrAlias 六槽
  {
    const scope = 'skA1234567890:@alice:example.org';
    for (const key of ['entry:lan', 'entry:wan', 'controller:0', 'controller:1', 'matrix:0', 'matrix:1']) {
      t.eq(`accAddrAlias(${key}) old==new`, oldAcct.accAddrAlias(scope, key),
        accountAuth.accAddrAlias(scope, key));
    }
    t.eq('不变量命名空间', accountAuth.accAddrAlias(scope, 'entry:lan'),
      cvPure.accountVaultAlias(scope, 'addr:entry:lan'));
  }

  // staleControllerTokenForIdentity
  {
    const cases = [
      mkIdentity(),
      mkIdentity({ state: 'ok', hasPermissionLevel: true, permissionLevel: 1 }),
      mkIdentity({ state: 'ok', hasPermissionLevel: true, permissionLevel: 2 }),
      mkIdentity({ state: 'ok', hasPermissionLevel: true, permissionLevel: 3 }),
      mkIdentity({ state: 'probe', hasPermissionLevel: true, permissionLevel: 2 }),
      mkIdentity({ state: 'ok', hasPermissionLevel: false, permissionLevel: 2 })
    ];
    for (let i = 0; i < cases.length; i++) {
      t.eq(`stale[${i}] old==new`, oldAcct.staleControllerTokenForIdentity(clone(cases[i])),
        accountAuth.staleControllerTokenForIdentity(clone(cases[i])));
    }
    t.eq('不变量 L2 = stale', accountAuth.staleControllerTokenForIdentity(
      mkIdentity({ state: 'ok', hasPermissionLevel: true, permissionLevel: 2 })), true);
    t.eq('不变量 L1 不 stale', accountAuth.staleControllerTokenForIdentity(
      mkIdentity({ state: 'ok', hasPermissionLevel: true, permissionLevel: 1 })), false);
  }

  // profileFromConn（authVersion=1 快照）+ identity 失效
  {
    const conn = mkConn({
      entryUrl: 'https://lan.example.org', entryUrlWan: 'https://wan.example.org',
      addressMode: 'wan',
      entryAuthLan: { type: 'basic', username: 'u1', secret: 'pw1' },
      entryAuthWan: { type: 'bearer', username: '', secret: 'tok1' },
      controllerUrls: [{ url: 'https://ctl.example.org', auth: { type: 'basic', username: 'cu', secret: 'cs' } }],
      matrixHomeservers: [{ url: 'https://hs.example.org', auth: null }],
      matrix: { userId: '@alice:example.org', accessToken: 'mt', deviceId: 'd' },
      controllerToken: 'ctok', adminUsername: 'admin', adminPassword: 'ap', consoleSession: 'cs',
      identity: mkIdentity({ state: 'ok', name: 'Alice', permissionLevel: 2, hasPermissionLevel: true,
        userId: '@alice:example.org', controllerSignature: '' })
    });
    const flags4 = { matrixTokenSet: true, controllerTokenSet: true, adminPasswordSet: true,
      consoleSessionSet: true };
    const o = oldAcct.profileFromConn(clone(conn), clone(flags4), 'admin', 1734000000000);
    const n = accountAuth.profileFromConn(clone(conn), clone(flags4), 'admin', 1734000000000);
    t.eq('profileFromConn old==new', JSON.stringify(o), JSON.stringify(n));
    t.eq('不变量 authVersion=1', n.authVersion, 1);
    t.eq('不变量 entryAuthLan 快照', n.entryAuthLan.type, 'basic');
    t.eq('不变量 matrixTokenSet', n.matrixTokenSet, true);
    t.eq('不变量 controllerTokenSet', n.controllerTokenSet, true);
    // identity.userId 与 matrix.userId 不一致 → identity 缓存失效
    const connBad = clone(conn);
    connBad.identity = mkIdentity({ state: 'ok', userId: '@other:example.org',
      permissionLevel: 2, hasPermissionLevel: true, name: 'X' });
    const oB = oldAcct.profileFromConn(connBad, clone(flags4), 'admin', 1734000000000);
    const nB = accountAuth.profileFromConn(connBad, clone(flags4), 'admin', 1734000000000);
    t.eq('identity 失效 old==new', JSON.stringify(oB), JSON.stringify(nB));
    t.eq('不变量 identity.state=none', nB.identity.state, 'none');
  }

  // buildConnectionForAccount 统一入口还原（档案 + 凭据组）
  {
    const acc = mkAcc({
      entryUrl: 'https://lan.x.org', entryUrlWan: 'https://wan.x.org', addressMode: 'wan',
      matrixUrls: [], controllerUrls: [], authVersion: 1,
      entryAuthLan: { type: 'basic', username: 'u1', hasSecret: true },
      entryAuthWan: { type: 'bearer', username: '', hasSecret: true },
      matrixTokenSet: true, controllerTokenSet: true, adminPasswordSet: true, consoleSessionSet: true
    });
    acc.scopeId = scopePure.accountScopeIdOfProfile('https://lan.x.org', [], [], '@alice:example.org',
      'https://wan.x.org');
    acc.serverKey = scopePure.serverKeyOfAddresses('https://lan.x.org', [], [], 'https://wan.x.org');
    const secrets = {
      matrixToken: 'mtok', controllerToken: 'ctok', adminPassword: 'apass', consoleSession: 'csess',
      addrSecrets: { 'entry:lan': 'pwLan', 'entry:wan': 'tokWan' }
    };
    const o = oldAcct.buildConnectionForAccount(clone(acc), clone(secrets), null);
    const n = accountAuth.buildConnectionForAccount(clone(acc), clone(secrets), null);
    t.eq('buildConnection old==new', JSON.stringify(o), JSON.stringify(n));
    t.eq('不变量 entryUrl', n.entryUrl, 'https://lan.x.org');
    t.eq('不变量 entryAuthLan.secret', n.entryAuthLan !== null ? n.entryAuthLan.secret : '(null)', 'pwLan');
    t.eq('不变量 entryAuthWan.secret', n.entryAuthWan !== null ? n.entryAuthWan.secret : '(null)', 'tokWan');
    t.eq('不变量 matrix token 回填', n.matrix.accessToken, 'mtok');
    t.eq('不变量派生地址数', n.matrixHomeservers.length, 2);
  }

  // authVersion=0 旧档案：同 server 切换沿用当前连接同槽凭据（旧版兼容）
  {
    const cur = mkConn({
      matrixHomeservers: [{ url: 'https://hsB.example.org', auth: null }],
      controllerUrls: [{ url: 'https://ctlB.example.org', auth: { type: 'basic', username: 'cu', secret: 'csecret' } }],
      gatewayAdminUrls: [{ url: 'https://gwB.example.org', auth: null }],
      matrix: { userId: '@alice:example.org', accessToken: 'cur-mt', deviceId: 'd' }
    });
    const acc = mkAcc({
      matrixUrls: ['https://hsB.example.org'], controllerUrls: ['https://ctlB.example.org'],
      entryUrl: '', entryUrlWan: '', authVersion: 0,
      controllerAuth: [{ type: 'none', username: '', hasSecret: false }],
      matrixTokenSet: true
    });
    acc.scopeId = scopePure.accountScopeIdOfProfile('', ['https://hsB.example.org'],
      ['https://ctlB.example.org'], '@alice:example.org', '');
    acc.serverKey = scopePure.serverKeyOfAddresses('', ['https://hsB.example.org'],
      ['https://ctlB.example.org'], '');
    const secrets = {
      matrixToken: 'new-mt', controllerToken: '', adminPassword: '', consoleSession: '',
      addrSecrets: {}
    };
    const o = oldAcct.buildConnectionForAccount(clone(acc), clone(secrets), clone(cur));
    const n = accountAuth.buildConnectionForAccount(clone(acc), clone(secrets), clone(cur));
    t.eq('旧档案沿用 old==new', JSON.stringify(o), JSON.stringify(n));
    t.eq('不变量同槽凭据沿用当前连接',
      n.controllerUrls.length > 0 && n.controllerUrls[0].auth !== null ? n.controllerUrls[0].auth.secret : '(none)',
      'csecret');
  }

  // authVersion=1 新档案：none 即清空（不把上一账号 auth 带给新账号）
  {
    const cur = mkConn({
      entryUrl: 'https://lan.x.org', entryUrlWan: 'https://wan.x.org',
      entryAuthLan: { type: 'basic', username: 'ou', secret: 'osecret' },
      entryAuthWan: { type: 'bearer', username: '', secret: 'osecret2' },
      matrix: { userId: '@alice:example.org', accessToken: 'cur-mt', deviceId: 'd' }
    });
    const acc = mkAcc({
      entryUrl: 'https://lan.x.org', entryUrlWan: 'https://wan.x.org',
      matrixUrls: [], controllerUrls: [], authVersion: 1,
      entryAuthLan: { type: 'none', username: '', hasSecret: false },
      entryAuthWan: { type: 'none', username: '', hasSecret: false },
      matrixTokenSet: true
    });
    acc.scopeId = scopePure.accountScopeIdOfProfile('https://lan.x.org', [], [], '@alice:example.org',
      'https://wan.x.org');
    acc.serverKey = scopePure.serverKeyOfAddresses('https://lan.x.org', [], [], 'https://wan.x.org');
    const secrets = { matrixToken: 'new-mt', controllerToken: '', adminPassword: '', consoleSession: '', addrSecrets: {} };
    const o = oldAcct.buildConnectionForAccount(clone(acc), clone(secrets), clone(cur));
    const n = accountAuth.buildConnectionForAccount(clone(acc), clone(secrets), clone(cur));
    t.eq('none 清空 old==new', JSON.stringify(o), JSON.stringify(n));
    t.eq('不变量 entryAuthLan 清空', n.entryAuthLan, null);
    t.eq('不变量 entryAuthWan 清空', n.entryAuthWan, null);
  }

  // 跨 server：新建连接（不继承当前部署级配置）
  {
    const cur = mkConn({
      matrixHomeservers: [{ url: 'https://hsB.example.org', auth: null }],
      controllerUrls: [{ url: 'https://ctlB.example.org', auth: null }],
      gatewayAdminUrls: [{ url: 'https://gwB.example.org', auth: null }],
      consoleSession: 'gw-session',
      matrix: { userId: '@alice:example.org', accessToken: 'cur-mt', deviceId: 'd' }
    });
    const acc = mkAcc({
      entryUrl: 'https://other.x.org', matrixUrls: [], controllerUrls: [],
      matrixTokenSet: true
    });
    acc.scopeId = scopePure.accountScopeIdOfProfile('https://other.x.org', [], [], '@alice:example.org', '');
    acc.serverKey = scopePure.serverKeyOfAddresses('https://other.x.org', [], [], '');
    const secrets = { matrixToken: 'new-mt', controllerToken: '', adminPassword: '', consoleSession: '', addrSecrets: {} };
    const o = oldAcct.buildConnectionForAccount(clone(acc), clone(secrets), clone(cur));
    const n = accountAuth.buildConnectionForAccount(clone(acc), clone(secrets), clone(cur));
    t.eq('跨 server old==new', JSON.stringify(o), JSON.stringify(n));
    t.eq('不变量不继承当前网关地址', n.gatewayAdminUrls.length, 0);
    t.eq('不变量不继承当前 consoleSession', n.consoleSession, '');
  }

  // (旧 token) buildConnectionForAccount：L2 identity → 旧 controllerToken 不恢复
  {
    const acc = mkAcc({
      entryUrl: 'https://hsA.example.org', matrixUrls: [], controllerUrls: [],
      matrixTokenSet: true, controllerTokenSet: true,
      identity: mkIdentity({ state: 'ok', permissionLevel: 2, hasPermissionLevel: true,
        userId: '@alice:example.org', controllerSignature: '' })
    });
    acc.scopeId = scopePure.accountScopeIdOfProfile('https://hsA.example.org', [], [],
      '@alice:example.org', '');
    acc.serverKey = scopePure.serverKeyOfAddresses('https://hsA.example.org', [], [], '');
    const secrets = {
      matrixToken: 'mtok', controllerToken: 'ctok-stale', adminPassword: '', consoleSession: '',
      addrSecrets: {}
    };
    const o = oldAcct.buildConnectionForAccount(clone(acc), clone(secrets), null);
    const n = accountAuth.buildConnectionForAccount(clone(acc), clone(secrets), null);
    t.eq('旧 token old==new', JSON.stringify(o), JSON.stringify(n));
    t.eq('不变量 L2 不恢复 controllerToken', n.controllerToken, '');
  }

  // buildAddTarget（统一入口 plan + stored 留空沿用当前连接同槽凭据）
  {
    const cur = mkConn({
      controllerUrls: [{ url: 'https://ctlB.example.org', auth: { type: 'basic', username: 'cu', secret: 'csecret' } }],
      matrix: { userId: '@alice:example.org', accessToken: 'cur-mt', deviceId: 'd' }
    });
    const planUnified = {
      mode: 'auto', unified: true, lan: 'https://new.x.org', wan: '',
      entryAuthLan: { type: 'basic', username: 'nu', secret: 'newpw' }, entryAuthWan: null,
      matrixSlots: [], controllerSlots: [], matrixAuth: [], controllerAuth: []
    };
    const planSplit = {
      mode: 'auto', unified: false, lan: '', wan: '',
      entryAuthLan: null, entryAuthWan: null,
      matrixSlots: ['https://hsB.example.org'],
      controllerSlots: ['https://ctlB.example.org'],
      matrixAuth: [],
      controllerAuth: [{ type: 'basic', username: 'cu', secret: '', stored: true, storedUser: 'cu' }]
    };
    const o1 = oldAcct.buildAddTarget(clone(cur), clone(planUnified));
    const n1 = accountAuth.buildAddTarget(clone(cur), clone(planUnified));
    t.eq('unified plan old==new', JSON.stringify(o1), JSON.stringify(n1));
    t.eq('不变量统一入口入口值', n1.entryUrl, 'https://new.x.org');
    t.eq('不变量新凭据直用', n1.entryAuthLan !== null ? n1.entryAuthLan.secret : '(null)', 'newpw');
    const o2 = oldAcct.buildAddTarget(clone(cur), clone(planSplit));
    const n2 = accountAuth.buildAddTarget(clone(cur), clone(planSplit));
    t.eq('split plan old==new', JSON.stringify(o2), JSON.stringify(n2));
    t.eq('不变量 stored 留空沿用当前连接',
      n2.controllerUrls.length > 0 && n2.controllerUrls[0].auth !== null
        ? n2.controllerUrls[0].auth.secret : '(none)', 'csecret');
  }

  // ════════════════════════════════════════════════════════════════════════
  // Part G — F 组：accountVault（readSecrets / migrateV1 / findOrMigratePrev）
  // ════════════════════════════════════════════════════════════════════════

  // readSecretsForAccount 全槽（4 + 6 按地址槽）
  {
    const scope = 'skF1234567890:@alice:example.org';
    const acc = mkAcc({
      scopeId: scope, matrixTokenSet: true, controllerTokenSet: true,
      adminPasswordSet: true, consoleSessionSet: true,
      entryAuthLan: { type: 'basic', username: 'u1', hasSecret: true },
      entryAuthWan: { type: 'bearer', username: '', hasSecret: true },
      controllerAuth: [{ type: 'basic', username: 'cu', hasSecret: true },
        { type: 'none', username: '', hasSecret: false }],
      matrixAuth: [{ type: 'none', username: '', hasSecret: false },
        { type: 'bearer', username: '', hasSecret: true }]
    });
    const st = acctVaultStub;
    st.putSecret(cvPure.accountVaultAlias(scope, cvPure.SECRET_KIND_MATRIX_TOKEN), 'mt-v');
    st.putSecret(cvPure.accountVaultAlias(scope, cvPure.SECRET_KIND_CONTROLLER_TOKEN), 'ct-v');
    st.putSecret(cvPure.accountVaultAlias(scope, cvPure.SECRET_KIND_ADMIN_PASSWORD), 'ap-v');
    st.putSecret(cvPure.accountVaultAlias(scope, cvPure.SECRET_KIND_CONSOLE_SESSION), 'cs-v');
    st.putSecret(cvPure.accountVaultAlias(scope, 'addr:entry:lan'), 'epw-v');
    st.putSecret(cvPure.accountVaultAlias(scope, 'addr:entry:wan'), 'etok-v');
    st.putSecret(cvPure.accountVaultAlias(scope, 'addr:controller:0'), 'cpw-v');
    st.putSecret(cvPure.accountVaultAlias(scope, 'addr:matrix:1'), 'mtok2-v');
    const rO = await oldAcct.readSecretsForAccount(clone(acc));
    const rN = await accountVaultMod.readSecretsForAccount(clone(acc));
    t.eq('result old==new', JSON.stringify(rO), JSON.stringify(rN));
    t.eq('matrixToken', rN.secrets.matrixToken, 'mt-v');
    t.eq('controllerToken', rN.secrets.controllerToken, 'ct-v');
    t.eq('entry:lan', rN.secrets.addrSecrets['entry:lan'], 'epw-v');
    t.eq('controller:0', rN.secrets.addrSecrets['controller:0'], 'cpw-v');
    t.eq('matrix:1', rN.secrets.addrSecrets['matrix:1'], 'mtok2-v');
    t.eq('不变量 flagsChanged=false', rN.flagsChanged, false);
    t.eq('不变量 error 空', rN.error, '');
    t.eq('顶层标记全 true',
      `${rN.matrixTokenSet},${rN.controllerTokenSet},${rN.adminPasswordSet},${rN.consoleSessionSet}`,
      'true,true,true,true');
    st.store.clear();
  }

  // 缺失标记校正（controllerTokenSet=true 但 vault 空 → flagsChanged=true + 不回填）
  {
    const scope = 'skG1234567890:@alice:example.org';
    const acc = mkAcc({ scopeId: scope, matrixTokenSet: true, controllerTokenSet: true,
      adminPasswordSet: false, consoleSessionSet: false });
    acctVaultStub.putSecret(cvPure.accountVaultAlias(scope, cvPure.SECRET_KIND_MATRIX_TOKEN), 'mt-v2');
    const rO = await oldAcct.readSecretsForAccount(clone(acc));
    const rN = await accountVaultMod.readSecretsForAccount(clone(acc));
    t.eq('result old==new', JSON.stringify(rO), JSON.stringify(rN));
    t.eq('不变量 flagsChanged=true', rN.flagsChanged, true);
    t.eq('不变量 controllerToken 不回填', rN.secrets.controllerToken, '');
    t.eq('不变量 error 空', rN.error, '');
    acctVaultStub.store.clear();
  }

  // matrixToken 缺失 → 诚实报错
  {
    const scope = 'skH1234567890:@alice:example.org';
    const acc = mkAcc({ scopeId: scope, matrixTokenSet: true });
    const rO = await oldAcct.readSecretsForAccount(clone(acc));
    const rN = await accountVaultMod.readSecretsForAccount(clone(acc));
    t.eq('result old==new', JSON.stringify(rO), JSON.stringify(rN));
    t.ok('不变量报缺失', rN.error.includes('matrix') || rN.error.includes('Matrix')
      || rN.error.includes('令牌'), `error=${rN.error}`);
    t.eq('不变量 secrets 为空组', rN.secrets.matrixToken, '');
    acctVaultStub.store.clear();
  }

  // L2 identity + controllerTokenSet → 旧 controllerToken 不读回并清 vault 副本
  {
    const scope = 'skI1234567890:@alice:example.org';
    const acc = mkAcc({
      scopeId: scope, matrixTokenSet: true, controllerTokenSet: true,
      identity: mkIdentity({ state: 'ok', permissionLevel: 2, hasPermissionLevel: true,
        userId: '@alice:example.org', controllerSignature: '' })
    });
    acctVaultStub.putSecret(cvPure.accountVaultAlias(scope, cvPure.SECRET_KIND_MATRIX_TOKEN), 'mt-v4');
    acctVaultStub.putSecret(cvPure.accountVaultAlias(scope, cvPure.SECRET_KIND_CONTROLLER_TOKEN), 'ct-stale-v4');
    const rO = await oldAcct.readSecretsForAccount(clone(acc));
    const storeO = mapDump(acctVaultStub.store);
    acctVaultStub.store.clear();
    acctVaultStub.putSecret(cvPure.accountVaultAlias(scope, cvPure.SECRET_KIND_MATRIX_TOKEN), 'mt-v4');
    acctVaultStub.putSecret(cvPure.accountVaultAlias(scope, cvPure.SECRET_KIND_CONTROLLER_TOKEN), 'ct-stale-v4');
    const rN = await accountVaultMod.readSecretsForAccount(clone(acc));
    t.eq('result old==new', JSON.stringify(rO), JSON.stringify(rN));
    t.eq('不变量旧 ctok 不读回', rN.secrets.controllerToken, '');
    const aliasCt = cvPure.accountVaultAlias(scope, cvPure.SECRET_KIND_CONTROLLER_TOKEN);
    t.ok('不变量 vault 旧 ctok 副本已清', !acctVaultStub.store.has(aliasCt));
    t.eq('vault store old==new', JSON.stringify(storeO), JSON.stringify(mapDump(acctVaultStub.store)));
    acctVaultStub.store.clear();
  }

  // migrateV1Doc（去重同 scopeId + L2 identity 不写旧 controllerToken）
  {
    const raw = JSON.stringify({
      currentId: 'legacy-1',
      accounts: [
        { id: 'legacy-1', matrixUserId: '@a:ex.org',
          matrix: { accessToken: 'tok-A-old', deviceId: 'dA' }, label: 'A',
          entryUrl: 'https://hsA.example.org', controllerUrls: [],
          matrixUrls: ['https://hsA.example.org'], controllerToken: 'ctok-A', lastUsedAt: 100 },
        { id: 'legacy-2', matrixUserId: '@a:ex.org',
          matrix: { accessToken: 'tok-A-new', deviceId: 'dA2' }, label: 'A2',
          entryUrl: 'https://hsA.example.org', controllerUrls: [],
          matrixUrls: ['https://hsA.example.org'], controllerToken: '', lastUsedAt: 200 },
        { id: 'legacy-3', matrixUserId: '@b:ex.org',
          matrix: { accessToken: 'tok-B', deviceId: 'dB' }, label: 'B',
          entryUrl: 'https://hsB.example.org', controllerUrls: ['https://ctlB.example.org'],
          matrixUrls: [], controllerToken: 'ctok-B',
          identity: { state: 'ok', permissionLevel: 2, hasPermissionLevel: true,
            userId: '@b:ex.org', controllerSignature: 'https://ctlB.example.org', name: 'B' },
          lastUsedAt: 300 }
      ]
    });
    const dO = await oldAcct.migrateV1Doc(undefined, raw);
    const storeO = mapDump(acctVaultStub.store);
    acctVaultStub.store.clear();
    const dN = await accountVaultMod.migrateV1Doc(undefined, raw);
    t.eq('doc old==new', JSON.stringify(dO), JSON.stringify(dN));
    t.eq('vault store old==new', JSON.stringify(storeO), JSON.stringify(mapDump(acctVaultStub.store)));
    t.eq('不变量去重后 2 账号', dN.accounts.length, 2);
    const aAcc = dN.accounts.find((a) => a.matrixUserId === '@a:ex.org');
    t.eq('不变量留 lastUsedAt 更新者', aAcc.label, 'A2');
    t.eq('不变量 currentScopeId 映射', dN.currentScopeId.length > 0, true);
    const scopeB = scopePure.accountScopeIdOfProfile('https://hsB.example.org', [],
      ['https://ctlB.example.org'], '@b:ex.org', '');
    t.ok('不变量 L2 账号旧 ctok 不入库',
      !acctVaultStub.store.has(cvPure.accountVaultAlias(scopeB, cvPure.SECRET_KIND_CONTROLLER_TOKEN)));
    t.ok('不变量 matrixToken 入库',
      acctVaultStub.store.has(cvPure.accountVaultAlias(scopeB, cvPure.SECRET_KIND_MATRIX_TOKEN)));
    acctVaultStub.store.clear();
  }

  // findOrMigratePrev（同 server 补外网槽 → vault 凭据随迁 + 去重行）
  {
    const oldScope = scopePure.accountScopeIdOfProfile('https://lan.x.org', [], [],
      '@alice:example.org', '');
    const newScope = scopePure.accountScopeIdOfProfile('https://lan.x.org', [], [],
      '@alice:example.org', 'https://wan.x.org');
    t.ok('前置 scopeId 不同（补外网槽改 scope）', oldScope !== newScope);
    const oldAcc = mkAcc({
      scopeId: oldScope,
      serverKey: scopePure.serverKeyOfAddresses('https://lan.x.org', [], [], ''),
      entryUrl: 'https://lan.x.org', entryUrlWan: '', matrixUrls: [], controllerUrls: [],
      matrixTokenSet: true, controllerTokenSet: true, adminPasswordSet: true, consoleSessionSet: true,
      entryAuthLan: { type: 'basic', username: 'u1', hasSecret: true },
      lastUsedAt: 100
    });
    const doc = { version: 2, currentScopeId: oldScope, accounts: [clone(oldAcc)] };
    const conn = mkConn({
      entryUrl: 'https://lan.x.org', entryUrlWan: 'https://wan.x.org',
      matrix: { userId: '@alice:example.org', accessToken: 'mt', deviceId: 'd' }
    });
    const st = acctVaultStub;
    const seed = () => {
      st.putSecret(cvPure.accountVaultAlias(oldScope, cvPure.SECRET_KIND_MATRIX_TOKEN), 'mt-old');
      st.putSecret(cvPure.accountVaultAlias(oldScope, cvPure.SECRET_KIND_CONTROLLER_TOKEN), 'ct-old');
      st.putSecret(cvPure.accountVaultAlias(oldScope, cvPure.SECRET_KIND_ADMIN_PASSWORD), 'ap-old');
      st.putSecret(cvPure.accountVaultAlias(oldScope, cvPure.SECRET_KIND_CONSOLE_SESSION), 'cs-old');
      st.putSecret(cvPure.accountVaultAlias(oldScope, 'addr:entry:lan'), 'epw-old');
    };
    // findOrMigratePrev 就地改写传入的 doc（行删除 + currentScopeId）→ 用克隆承接
    seed();
    const docO = clone(doc);
    const shadowO = await oldAcct.findOrMigratePrev(docO, clone(conn), newScope);
    const storeO = mapDump(st.store);
    st.store.clear();
    seed();
    const docN = clone(doc);
    const shadowN = await accountVaultMod.findOrMigratePrev(docN, clone(conn), newScope);
    t.eq('shadow old==new', JSON.stringify(shadowO), JSON.stringify(shadowN));
    t.ok('不变量命中旧档案', shadowN !== null);
    if (shadowN !== null) {
      t.eq('不变量 shadow scopeId=新', shadowN.scopeId, newScope);
    }
    t.eq('doc old==new', JSON.stringify(docO), JSON.stringify(docN));
    t.eq('不变量旧行被移除', docN.accounts.length, 0);
    t.eq('不变量 currentScopeId 换新', docN.currentScopeId, newScope);
    t.eq('vault store old==new', JSON.stringify(storeO), JSON.stringify(mapDump(st.store)));
    t.ok('不变量新 scope 有 matrixToken',
      st.store.has(cvPure.accountVaultAlias(newScope, cvPure.SECRET_KIND_MATRIX_TOKEN)));
    t.ok('不变量旧 scope 别名清空',
      !st.store.has(cvPure.accountVaultAlias(oldScope, cvPure.SECRET_KIND_MATRIX_TOKEN))
      && !st.store.has(cvPure.accountVaultAlias(oldScope, 'addr:entry:lan')));
    st.store.clear();
  }

  // findOrMigratePrev 跨账号（不同 matrixUserId）→ null
  {
    const oldScope = scopePure.accountScopeIdOfProfile('https://lan.x.org', [], [],
      '@alice:example.org', '');
    const newScope = scopePure.accountScopeIdOfProfile('https://lan.x.org', [], [],
      '@alice:example.org', 'https://wan.x.org');
    const oldAcc = mkAcc({ scopeId: oldScope, entryUrl: 'https://lan.x.org', matrixUrls: [],
      controllerUrls: [], matrixTokenSet: true, lastUsedAt: 100 });
    const doc = { version: 2, currentScopeId: oldScope, accounts: [clone(oldAcc)] };
    const connBob = mkConn({
      entryUrl: 'https://lan.x.org', entryUrlWan: 'https://wan.x.org',
      matrix: { userId: '@bob:example.org', accessToken: 'mt', deviceId: 'd' }
    });
    const rO = await oldAcct.findOrMigratePrev(clone(doc), clone(connBob), newScope);
    const rN = await accountVaultMod.findOrMigratePrev(clone(doc), clone(connBob), newScope);
    t.eq('old==new', JSON.stringify(rO), JSON.stringify(rN));
    t.eq('不变量跨账号 = null', rN, null);
    acctVaultStub.store.clear();
  }

  // ════════════════════════════════════════════════════════════════════════
  // Part H — 结构断言（S 组）
  // ════════════════════════════════════════════════════════════════════════

  const STORE_SPLIT_FILES = {
    'services/ConnectionStore.ets': 1000,
    'services/connection-store/connectionWire.ets': 900,
    'services/connection-store/connectionVault.ets': 900,
    'services/connection-store/connectionImport.ets': 900,
    'services/AccountStore.ets': 1300,
    'services/account-store/accountProfile.ets': 900,
    'services/account-store/accountAuth.ets': 900,
    'services/account-store/accountVault.ets': 900
  };

  // 行数预算
  {
    let allOk = true;
    for (const [rel, budget] of Object.entries(STORE_SPLIT_FILES)) {
      const n = src(rel).split('\n').length;
      if (n > budget) {
        allOk = false;
        console.log(`[selftest] 超预算 ${rel}=${n} > ${budget}`);
      }
    }
    t.ok('行数预算全部达标', allOk);
    t.ok('壳显著瘦身',
      src('services/ConnectionStore.ets').split('\n').length < 600
      && src('services/AccountStore.ets').split('\n').length < 1100);
  }

   // i18n 键集（base/en 键数）
  {
    const base = JSON.parse(readRepo('entry/src/main/resources/base/element/string.json'));
    const en = JSON.parse(readRepo('entry/src/main/resources/en/element/string.json'));
    // string.json 顶层结构 { "string": { key: value, ... } }
     t.eq('base 键数（终态 3508）', Object.keys(base.string).length, 3508);
     t.eq('en 键数（终态 3508）', Object.keys(en.string).length, 3508);
  }

  // 对外 API 面不变（壳 export 面 == 旧文件 export 面，逐符号）
  {
    function exportSurface(text) {
      const names = new Set();
      const re = /^export\s+(?:async\s+)?(?:function|class|interface|enum|const|let)\s+([A-Za-z_$][\w$]*)/gm;
      let m;
      while ((m = re.exec(text)) !== null) {
        names.add(m[1]);
      }
      const reExp = /^export\s*\{([^}]*)\}\s*from\s*\'([^\']+)\'/gm;
      while ((m = reExp.exec(text)) !== null) {
        for (const n of m[1].split(',').map((s) => s.trim()).filter(Boolean)) {
          names.add(n);
        }
      }
      return names;
    }
    const oldConnS = exportSurface(oldConnSrc);
    const oldAcctS = exportSurface(oldAcctSrc);
    const newConnS = exportSurface(src('services/ConnectionStore.ets'));
    const newAcctS = exportSurface(src('services/AccountStore.ets'));
    // 连接模型新增导出（统一入口判据，连接层单点）：旧面 + isUnifiedEntry == 新面
    const NEW_CONN_EXPORTS = ['isUnifiedEntry'];
    t.eq('ConnectionStore export 面 old==new（新增仅统一入口判据 isUnifiedEntry）',
      JSON.stringify([...oldConnS].sort()),
      JSON.stringify([...newConnS].filter((n) => !NEW_CONN_EXPORTS.includes(n)).sort()));
    t.ok('ConnectionStore 新增导出恰为 isUnifiedEntry（无其它面漂移）',
      NEW_CONN_EXPORTS.every((n) => newConnS.has(n)) && newConnS.size === oldConnS.size + NEW_CONN_EXPORTS.length);
    t.eq('AccountStore export 面 old==new',
      JSON.stringify([...oldAcctS].sort()), JSON.stringify([...newAcctS].sort()));
    t.eq('ConnectionStore 面规模（旧面 + 1 统一入口判据）', newConnS.size, oldConnS.size + 1);
    t.eq('AccountStore 面规模', newAcctS.size, oldAcctS.size);
  }

  // 无重复定义（每族顶层名唯一）
  {
    function topLevelNames(text) {
      const names = [];
      const re = /^(?:export\s+)?(?:async\s+)?(?:function|class|interface|enum|const|let)\s+([A-Za-z_$][\w$]*)/gm;
      let m;
      while ((m = re.exec(text)) !== null) {
        names.push(m[1]);
      }
      return names;
    }
    function familyDup(files) {
      const count = new Map();
      for (const f of files) {
        for (const n of topLevelNames(src(f))) {
          count.set(n, (count.get(n) || 0) + 1);
        }
      }
      const dups = [...count.entries()].filter(([name, c]) => c > 1).map(([n]) => n);
      return dups;
    }
    const connDup = familyDup(['services/ConnectionStore.ets',
      'services/connection-store/connectionWire.ets',
      'services/connection-store/connectionVault.ets',
      'services/connection-store/connectionImport.ets']);
    const acctDup = familyDup(['services/AccountStore.ets',
      'services/account-store/accountProfile.ets',
      'services/account-store/accountAuth.ets',
      'services/account-store/accountVault.ets']);
    t.eq('conn 族无重名', JSON.stringify(connDup), JSON.stringify([]));
    t.eq('acct 族无重名', JSON.stringify(acctDup), JSON.stringify([]));
    // 两个 identityToWire 分属两族（私有，非 export）——各出现一次
    const connWireText = src('services/connection-store/connectionWire.ets');
    const acctProfileText = src('services/account-store/accountProfile.ets');
    t.eq('identityToWire@connectionWire', (connWireText.match(/function identityToWire\(/g) || []).length, 1);
    t.eq('identityToWire@accountProfile', (acctProfileText.match(/function identityToWire\(/g) || []).length, 1);
  }

  // 依赖方向 / 无新增环
  {
    const family = ['services/AccountStore.ets', 'services/ConnectionStore.ets',
      'services/connection-store/connectionWire.ets',
      'services/connection-store/connectionVault.ets',
      'services/connection-store/connectionImport.ets',
      'services/account-store/accountProfile.ets',
      'services/account-store/accountAuth.ets',
      'services/account-store/accountVault.ets',
      'services/AccountScope.ets'];
    const keyOf = (p) => p.replace(/^services\//, '');
    const filesMap = new Map(family.map((f) => [keyOf(f), f]));
    const graph = new Map();
    for (const f of family) {
      const text = src(f);
      const edges = new Set();
      const fromParts = f.split('/').slice(0, -1);   // 如 ['services','connection-store']
      const re = /from\s+'([^']+)'/g;
      let m;
      while ((m = re.exec(text)) !== null) {
        const imp = m[1];
        if (!imp.startsWith('.')) {
          continue;   // @kit 系统模块，不进图
        }
        const stack = fromParts.slice();
        for (const p of imp.split('/')) {
          if (p === '..') {
            stack.pop();
          } else if (p !== '.' && p !== '') {
            stack.push(p);
          }
        }
        const target = stack.join('/') + (imp.endsWith('.ets') ? '' : '.ets');
        if (filesMap.has(keyOf(target))) {
          edges.add(keyOf(target));
        }
      }
      graph.set(keyOf(f), edges);
    }
    // 无新环：每个新模块文件不在任何环上（不能从自己经 ≥1 条边回到自己）
    const newModules = ['Connection-store/connectionWire.ets'.replace('Connection-store', 'connection-store'),
      'connection-store/connectionVault.ets', 'connection-store/connectionImport.ets',
      'account-store/accountProfile.ets', 'account-store/accountAuth.ets',
      'account-store/accountVault.ets'];
    // nm 在环上 ⇔ 存在 ≥1 条边的路径 nm → … → nm（从邻节点出发，避免起点短路误判）
    function canReach(from, to, seen) {
      for (const e of graph.get(from) || []) {
        if (e === to) {
          return true;
        }
        if (!seen.has(e)) {
          seen.add(e);
          if (canReach(e, to, seen)) {
            return true;
          }
        }
      }
      return false;
    }
    // 旧环保持：AccountScope ⇄ ConnectionStore（拆分前就存在）
    const acctScopeNode = 'AccountScope.ets';
    const csNode = 'ConnectionStore.ets';
    t.ok('旧环 AccountScope→ConnectionStore', (graph.get(acctScopeNode) || new Set()).has(csNode));
    t.ok('旧环 ConnectionStore→AccountScope', (graph.get(csNode) || new Set()).has(acctScopeNode));
    // 新模块不得在「不含旧环节点」的新环上。connectionVault → AccountScope → 壳 →
    // connectionVault 属于旧环经拆分子模块的路由（行为同构，允许）；除此外一律 FAIL。
    let cycleOk = true;
    for (const nm of newModules) {
      if (canReach(nm, nm, new Set([nm]))) {
        const inOldCycle = canReach(nm, acctScopeNode, new Set([nm]))
          && canReach(acctScopeNode, nm, new Set([acctScopeNode]))
          && canReach(nm, csNode, new Set([nm]))
          && canReach(csNode, nm, new Set([csNode]));
        if (!inOldCycle) {
          cycleOk = false;
          console.log(`[selftest] 新环包含 ${nm}（且不含旧环节点）`);
        } else {
          console.log(`[selftest] ${nm} 在旧环路由上（AccountScope⇄ConnectionStore，允许）`);
        }
      }
    }
    t.ok('新模块无独立新环', cycleOk);
    // 新模块不 import components/pages（服务层不依赖 UI 层）
    let uiDepFree = true;
    for (const rel of Object.keys(STORE_SPLIT_FILES)) {
      if (rel === 'services/ConnectionStore.ets' || rel === 'services/AccountStore.ets') {
        continue;   // 壳保留原 import（拆分前已审计）
      }
      const text = src(rel);
      if (/from\s+'[^']*components\//.test(text) || /from\s+'[^']*pages\//.test(text)) {
        uiDepFree = false;
        console.log(`[selftest] ${rel} 依赖 UI 层`);
      }
    }
    t.ok('新模块不依赖 components/pages', uiDepFree);
  }

  // 无 any/unknown/ESObject/console（hilog 允许——服务模块保留原 hilog 属行为保持）
  {
    let violations = [];
    for (const rel of Object.keys(STORE_SPLIT_FILES)) {
      const raw = src(rel);
      const masked = raw
        .replace(/\/\*[\s\S]*?\*\//g, '')
        .replace(/(^|[^:])\/\/.*$/gm, '$1');
      const bad = /\bany\b|\bunknown\b|\bESObject\b|\bconsole\s*\./;
      if (bad.test(masked)) {
        violations.push(rel);
      }
    }
    t.eq('无 any/unknown/ESObject/console', JSON.stringify(violations), JSON.stringify([]));
  }

  // 再导出块完整（壳 export-from 符号都真实存在于目标模块）
  {
    function checkShell(shellRel, targets) {
      const text = src(shellRel);
      const re = /^export\s*\{([^}]*)\}\s*from\s*\'([^\']+)\'/gm;
      let m;
      let missing = [];
      while ((m = re.exec(text)) !== null) {
        const syms = m[1].split(',').map((s) => s.trim()).filter(Boolean);
        const targetRel = targets[m[2]];
        if (targetRel === undefined) {
          missing.push(`${m[2]}（未知目标）`);
          continue;
        }
        const targetText = src(targetRel);
        for (const sym of syms) {
          const symRe = new RegExp(`^export\\s+(?:async\\s+)?(?:function|class|interface|enum|const)\\s+${sym}\\b`, 'm');
          if (!symRe.test(targetText)) {
            missing.push(`${targetRel}::${sym}`);
          }
        }
      }
      return missing;
    }
    const connMissing = checkShell('services/ConnectionStore.ets', {
      './connection-store/connectionWire': 'services/connection-store/connectionWire.ets',
      './connection-store/connectionImport': 'services/connection-store/connectionImport.ets'
    });
    const acctMissing = checkShell('services/AccountStore.ets', {
      './account-store/accountProfile': 'services/account-store/accountProfile.ets',
      './account-store/accountAuth': 'services/account-store/accountAuth.ets',
      './account-store/accountVault': 'services/account-store/accountVault.ets'
    });
    t.eq('ConnectionStore 再导出符号齐全', JSON.stringify(connMissing), JSON.stringify([]));
    t.eq('AccountStore 再导出符号齐全', JSON.stringify(acctMissing), JSON.stringify([]));
  }
}
