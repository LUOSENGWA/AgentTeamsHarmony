/*
 * 存储安全关键不变量，迁入仓内可复跑：
 *   1) AccountScope 作用域纯函数（真实源码块）：serverKey / storageAcct / vaultScopeOf；
 *   2) connectionScopeKey（真实源码块）：切账号/换地址 → 键变化；
 *   3) ScopeKeyRules（真实）：旧键识别、新键保留、设备级键不误删；
 *   4) LogRedact（真实）：URL 去 userinfo/query/fragment；
 *   5) cfgExportGate（真实源码 + Node crypto 实现 cryptoFramework stub）：
 *        v4 自包含信封 `{v:4,alg,salt,iter,wrappedKey,iv,ct}`（PBKDF2-SHA256 100k → KEK
 *        AES-256-GCM 包随机 CEK，内容 CEK 加密完整配置 JSON，仅密文；密码绝不落盘）、
 *        密码过短拒绝、roundtrip、错密码/ct/wrappedKey/iv/salt 篡改拒绝、
 *        validateV4EnvelopeShape 形状预校验（v3/v2/v1 旧格式由导入层拒绝，见上文第 6 项）；
 *   6) 源码断言：凭据只进 vault（wire `***` / 先写后删 / 缺值诚实报错）、RDB encrypt+S3+新库名、
 *        草稿 SecretBox 密文 (`sb1:`)、旧键/旧库启动清理、导出/导入 v4 自包含信封 + 旧格式可读拒绝、
 *        日志 URL 脱敏、账号库元数据无令牌、作用域键覆盖；
 *   7) 语义钉（行为级缺口的 Node 可行部分）：saveConnection 两段式调用序
 *        （put 阶段 → 备份键 flush → 主键 flush → remove 阶段 → 文件镜像）、handleExport/handleImport
 *        路由关键分支、classifyImportText 分档、latestExportNameOf 排序语义（ArkTS 真行为测试
 *        需真机 = 框架外，注释如实注记）。
 */
import { src, stripImports, stripTypes, writeGenModule, installI18nStub } from './lib.mjs';
import { stripComments } from './lib.mjs';

const SCOPE_PREAMBLE = `
function __stripTail(v) { let s = v; while (s.length > 0 && s.charAt(s.length - 1) === '/') { s = s.substring(0, s.length - 1); } return s; }
function normalizeEntryUrl(raw) {
  let s = __stripTail(String(raw || '').trim());
  const lower = s.toLowerCase();
  if (lower.endsWith('/api/v1')) { s = __stripTail(s.substring(0, s.length - 7)); }
  else if (lower.endsWith('/api')) { s = __stripTail(s.substring(0, s.length - 4)); }
  return s;
}
function deriveEntryAddresses(raw) {
  const entry = normalizeEntryUrl(raw);
  const out = { entryUrl: entry, controllerUrls: [], matrixHomeservers: [] };
  if (entry.length === 0) { return out; }
  out.controllerUrls.push({ url: entry, auth: null });
  out.matrixHomeservers.push({ url: entry, auth: null });
  return out;
}
`;

const GATE_STUBS = `
// ==== in-repo selftest stubs（追加在真实 cfgExportGate 源码后）====
function __g() { return globalThis.__GATE; }
function __storeOf(name) {
  const m = __g().prefs.get(name) || new Map();
  __g().prefs.set(name, m);
  return {
    get: async (k, d) => (m.has(k) ? m.get(k) : d),
    put: async (k, v) => { m.set(k, v); },
    delete: async (k) => { m.delete(k); },
    flush: async () => {},
    getAll: async () => { const o = {}; for (const [k, v] of m.entries()) { o[k] = v; } return o; }
  };
}
const preferences = { getPreferences: async (ctx, name) => __storeOf(name) };
function __logLine(args) { return args.map((a) => typeof a === 'string' ? a : JSON.stringify(a)).join(' '); }
const hilog = {
  info: (...a) => { __g().log.push(__logLine(a)); },
  warn: (...a) => { __g().log.push(__logLine(a)); },
  error: (...a) => { __g().log.push(__logLine(a)); },
  debug: (...a) => { __g().log.push(__logLine(a)); }
};
const util = {
  TextEncoder: class { encodeInto(s) { return new TextEncoder().encode(s); } },
  TextDecoder: { create(enc, opts) { return { decodeToString(b) { return new TextDecoder(enc, { ignoreBOM: opts && opts.ignoreBOM }).decode(b); } }; } }
};
const fileIo = {
  OpenMode: { READ_WRITE: 1, CREATE: 2, TRUNC: 4 },
  readTextSync(p) { if (!__g().files.has(p)) { throw new Error('ENOENT'); } return __g().files.get(p); },
  openSync(p, mode) { __g().files.set(p, ''); return { fd: p }; },
  writeSync(fd, text) { __g().files.set(fd, text); },
  closeSync(fd) {},
  renameSync(from, to) { if (!__g().files.has(from)) { throw new Error('ENOENT'); } __g().files.set(to, __g().files.get(from)); __g().files.delete(from); }
};
const cryptoFramework = {
  CryptoMode: { ENCRYPT_MODE: 1, DECRYPT_MODE: 2 },
  createRandom() {
    return { generateRandomSync(n) { return { data: new Uint8Array(globalThis.__nodeCrypto.randomBytes(n)) }; } };
  },
  createKdf(alg) {
    return {
      async generateSecret(spec) {
        const out = globalThis.__nodeCrypto.pbkdf2Sync(spec.password, Buffer.from(spec.salt), spec.iterations, spec.keySize, 'sha256');
        return { data: new Uint8Array(out) };
      }
    };
  },
  createSymKeyGenerator(alg) {
    return { async convertKey(blob) { return { data: new Uint8Array(blob.data) }; } };
  },
  createCipher(transformation) {
    let key = null; let iv = null; let aad = null; let tag = null; let enc = null;
    return {
      async init(mode, symKey, params) {
        key = Buffer.from(symKey.data); iv = Buffer.from(params.iv.data); aad = Buffer.from(params.aad.data);
        tag = params.authTag && params.authTag.data ? Buffer.from(params.authTag.data) : null;
        if (mode === cryptoFramework.CryptoMode.ENCRYPT_MODE) {
          enc = true;
          this._c = globalThis.__nodeCrypto.createCipheriv('aes-256-gcm', key, iv);
          this._c.setAAD(aad);
        } else {
          enc = false;
          this._d = globalThis.__nodeCrypto.createDecipheriv('aes-256-gcm', key, iv);
          this._d.setAAD(aad);
          if (tag) { this._d.setAuthTag(tag); }
        }
      },
      async update(blob) {
        if (enc) { return { data: new Uint8Array(this._c.update(Buffer.from(blob.data))) }; }
        return { data: new Uint8Array(this._d.update(Buffer.from(blob.data))) };
      },
      async doFinal(blob) {
        if (enc) {
          this._c.final();
          return { data: new Uint8Array(this._c.getAuthTag()) };
        }
        const fin = this._d.final();
        return fin && fin.length > 0 ? { data: new Uint8Array(fin) } : null;
      }
    };
  }
};
`;

async function loadScope() {
  const scopeSrc = src('services/AccountScope.ets');
  const start = scopeSrc.indexOf('export interface ServerAddressSets');
  const end = scopeSrc.indexOf('\n/**\n * 连接作用域变化统一处理');
  if (start < 0 || end <= start) {
    throw new Error('AccountScope 纯函数块定位失败');
  }
  const block = scopeSrc.slice(start, end);
  return writeGenModule('account-scope.mjs', stripTypes(SCOPE_PREAMBLE + block));
}

async function loadConnectionScopeKey() {
  // controllerAddrSignature/connectionAddrScope/connectionScopeKey 迁至
  // services/connection-store/connectionWire.ets（行为逐字节保持）
  const connStore = src('services/connection-store/connectionWire.ets');
  const start = connStore.indexOf('export function controllerAddrSignature');
  const end = connStore.indexOf('// 连接存储 raw → AtConnection');
  return writeGenModule('scope2.mjs', stripTypes(connStore.slice(start, end)));
}

async function loadGate() {
  const nodeCrypto = await import('node:crypto');
  globalThis.__nodeCrypto = nodeCrypto;
  const code = 'import __nodeCrypto from "node:crypto";\n' +
    stripTypes(stripImports(src('services/ErrorText.ets'))) + '\n' +
    stripTypes(stripImports(src('services/local/cfgExportGate.ets'))) + '\n' +
    GATE_STUBS;
  return writeGenModule('export-gate.mjs', code);
}

function connOf(entryUrl, matrixUrls, controllerUrls, userId) {
  return {
    entryUrl,
    matrixHomeservers: matrixUrls.map((u) => ({ url: u, auth: null })),
    controllerUrls: controllerUrls.map((u) => ({ url: u, auth: null })),
    matrix: { userId, accessToken: 'x', deviceId: '' }
  };
}

export async function run(t) {
  // cfgExportGate 文案已 i18n 化（t/tf + $r）——Node 桩解析 base(zh) 值，行为断言口径不变
  installI18nStub();

  // ── 1. AccountScope 作用域纯函数 ──────────────────────────────────────
  const Scope = await loadScope();
  const connA = connOf('', ['http://mx.a:8008'], ['http://ctl.a:18080'], '@alice:example.org');
  const connA2 = connOf('', ['http://mx.a:8008/', 'http://mx.a:8008'], ['http://ctl.a:18080/'], '@alice:example.org');
  const connB = connOf('', ['http://mx.b:8008'], ['http://ctl.b:18080'], '@alice:example.org');
  const connUnified = connOf('http://hub.a:18080', [], [], '@alice:example.org');
  const connUnified2 = connOf('http://hub.a:18080/api/v1', [], [], '@alice:example.org');
  const connSplitEq = connOf('', ['http://hub.a:18080'], ['http://hub.a:18080'], '@alice:example.org');
  const skA = Scope.serverKeyOf(connA);
  const skB = Scope.serverKeyOf(connB);
  const scopeA = Scope.storageAcctOf(connA);
  const scopeB = Scope.storageAcctOf(connB);
  t.ok('scope: serverKey 形态 s+12hex', /^s[0-9a-f]{12}$/.test(skA), skA);
  t.eq('scope: 同部署地址顺序/重复/尾斜杠不漂移', Scope.serverKeyOf(connA2), skA);
  t.ok('scope: 同 mxid 异 server → serverKey 不同', skA !== skB, `${skA} vs ${skB}`);
  t.ok('scope: 同 mxid 异 server → storageAcct 不同', scopeA !== scopeB);
  t.eq('scope: storageAcct = serverKey:mxid', scopeA, `${skA}:@alice:example.org`);
  const skU = Scope.serverKeyOf(connUnified);
  t.eq('scope: unified 等价形式（尾斜杠/api/v1）同 serverKey', Scope.serverKeyOf(connUnified2), skU);
  t.eq('scope: unified 与等价分地址（同址）同 serverKey', Scope.serverKeyOf(connSplitEq), skU);
  t.ok('scope: 另一部署 unified 不同 serverKey', skU !== skB);
  t.eq('scope: vaultScopeOf 登录后 = storageAcct', Scope.vaultScopeOf(connA), scopeA);
  const anonConn = connOf('', ['http://mx.a:8008'], ['http://ctl.a:18080'], '');
  t.eq('scope: vaultScopeOf 未登录 = serverKey:anon', Scope.vaultScopeOf(anonConn), `${skA}:anon`);
  t.eq('scope: vaultScopeOf(null) = local:anon', Scope.vaultScopeOf(null), 'local:anon');
  t.eq('scope: 空地址无 mxid → storageAcct 空', Scope.storageAcctOf(connOf('', [], [], '')), '');

  // ── 2. connectionScopeKey ─────────────────────────────────────────────
  const CK = await loadConnectionScopeKey();
  const keyA = CK.connectionScopeKey(connA);
  // connectionScopeKey 保序/保原文（只去尾斜杠），不排序去重（那是 serverKey 的规范化口径）
  t.eq('connScopeKey: 同连接同键（仅尾斜杠归一）',
    CK.connectionScopeKey(connOf('', ['http://mx.a:8008/'], ['http://ctl.a:18080/'], '@alice:example.org')), keyA);
  t.ok('connScopeKey: 切账号 → 不同', CK.connectionScopeKey(connOf('', ['http://mx.a:8008'], ['http://ctl.a:18080'], '@bob:example.org')) !== keyA);
  t.ok('connScopeKey: 换控制器 → 不同', CK.connectionScopeKey(connOf('', ['http://mx.a:8008'], ['http://ctl.new:18080'], '@alice:example.org')) !== keyA);
  t.eq('connScopeKey: null → 空串', CK.connectionScopeKey(null), '');

  // ── 3. ScopeKeyRules（旧键识别 / 新键保留）────────────────────────────
  const Rules = await writeGenModule('scope-rules.mjs', stripTypes(stripImports(src('services/security/ScopeKeyRules.ets'))));
  const newFav = `favorites:${scopeA}`;
  const newPinned = `pinned:${scopeA}`;
  const newSort = `room-sort:${scopeA}`;
  const newDraft = `room-draft:${scopeA}:!room:server`;
  const newTools = `room-tools:${scopeA}:!room:server`;
  const newKb = `kb-state-v1:${scopeA}`;
  t.ok('rules: 新作用域键不算旧键（ui/draft/tools/kb）',
    !Rules.isLegacyUiPrefKey(newFav) && !Rules.isLegacyUiPrefKey(newPinned) &&
    !Rules.isLegacyUiPrefKey(newSort) && !Rules.isLegacyDraftKey(newDraft) &&
    !Rules.isLegacyRoomToolsKey(newTools) && !Rules.isLegacyKbStateKey(newKb));
  t.ok('rules: 旧裸 mxid/全局/无 serverKey 键判为旧键',
    Rules.isLegacyUiPrefKey('favorites:@alice:example.org@http://ctl.a:18080') &&
    Rules.isLegacyUiPrefKey('favorites') && Rules.isLegacyUiPrefKey('pinned:@alice:example.org') &&
    Rules.isLegacyDraftKey('room-draft:@alice:example.org:!room:server') &&
    Rules.isLegacyDraftKey('room-draft:!room:server') &&
    Rules.isLegacyRoomToolsKey('room-tools:!room:server') &&
    Rules.isLegacyKbStateKey('kb-state-v1:@alice:example.org') &&
    Rules.isLegacyKbStateKey('kb-state-v1:anon') && Rules.isLegacyKbStateKey('kb-state-v1'));
  t.ok('rules: 设备级 UI 键不误删（files-view / dag-* / chat_layout_mode）',
    !Rules.isLegacyUiPrefKey('files-view') && !Rules.isLegacyUiPrefKey('dag-collapse:run1') &&
    !Rules.isLegacyUiPrefKey('dag-only-incomplete:run1') && !Rules.isLegacyRoomToolsKey('chat_layout_mode') &&
    !Rules.isLegacyRoomToolsKey('room-tools:s0123456789ab:@u:d:!r:s'));
  t.ok('rules: 旧键与新键前缀相近但 serverKey 非法（长度/hex）→ 旧键',
    Rules.isLegacyUiPrefKey('favorites:s123:@u:d') && Rules.isLegacyUiPrefKey('favorites:sGGGGGGGGGGGG:@u:d'));

  // ── 4. LogRedact ──────────────────────────────────────────────────────
  const Redact = await writeGenModule('log-redact.mjs', stripTypes(stripImports(src('services/LogRedact.ets'))));
  t.eq('logredact: 剥 query/fragment/userinfo', Redact.redactUrlForLog('http://u:p@host:8080/path?token=abc#frag'), 'http://host:8080/path');
  t.eq('logredact: 无 query 保留 path', Redact.redactUrlForLog('https://host/a/b'), 'https://host/a/b');
  t.eq('logredact: 无 scheme userinfo 剥离', Redact.redactUrlForLog('user:pass@host:8080/x?k=v'), 'host:8080/x');
  t.eq('logredact: 空串', Redact.redactUrlForLog('  '), '');
  t.eq('logredact: 仅 host', Redact.redactUrlForLog('http://host'), 'http://host');

   // ── 5. cfgExportGate：v4 自包含信封（真实 AES-GCM / PBKDF2，Node crypto 后端）───
    // 持久门（v2 export_key.json 记录 / v3 信封 / v1 legacy 链）退役，
   //   改为「每次导出设密码」：v4 信封自包含（salt/iter/wrappedKey 全在文件内），
   //   密码仅进程内使用、绝不落盘；导入必须输入同一密码。
   const Gate = await loadGate();
   const crypto = await import('node:crypto');
   const freshGate = () => {
     globalThis.__GATE = { files: new Map(), prefs: new Map(), log: [] };
     return globalThis.__GATE;
   };
   const gateFiles = () => globalThis.__GATE.files;
   const PW = 'backup-password-123';
   const plain = JSON.stringify({ matrix: { user_id: '@alice:example.org', access_token: 'TOP_SECRET_MATRIX_TOKEN' }, controller_token: 'TOP_SECRET_CTL' });

   // 5.1 v4 信封形状 + 密码强度 + 不落盘
   freshGate();
   {
     let msg = '';
     try { await Gate.buildSelfContainedEnvelope('short-7', plain); } catch (e) { msg = e.message; }
     t.ok('v4: 密码低于最短长度（7 位）抛可读错误', msg.includes('8 位'), msg);
   }
   const envText = await Gate.buildSelfContainedEnvelope(PW, plain);
   const env = JSON.parse(envText);
   t.eq('v4: 字段集 = alg/ct/iv/iter/salt/v/wrappedKey', Object.keys(env).sort(), ['alg', 'ct', 'iv', 'iter', 'salt', 'v', 'wrappedKey'].sort());
   t.eq('v4: v=4', env.v, 4);
   t.eq('v4: alg=AES-256-GCM', env.alg, 'AES-256-GCM');
   t.ok('v4: salt 16B hex', /^[0-9a-f]{32}$/.test(env.salt), env.salt);
   t.eq('v4: iter=100000', env.iter, 100000);
   t.ok('v4: wrappedKey = iv12||ct32||tag16（120 hex）', /^[0-9a-f]{120}$/.test(env.wrappedKey), env.wrappedKey);
   t.ok('v4: iv 12B hex', /^[0-9a-f]{24}$/.test(env.iv), env.iv);
   t.ok('v4: ct 偶数 hex（≥34 = 密文 + tag16）', /^[0-9a-f]+$/.test(env.ct) && env.ct.length % 2 === 0 && env.ct.length >= 34, env.ct.length);
   t.ok('v4: 信封不含明文/凭据/密码值',
     !envText.includes('TOP_SECRET_MATRIX_TOKEN') && !envText.includes('@alice') && !envText.includes('controller_token') && !envText.includes(PW));
   t.eq('v4: 新函数不写文件/prefs（密码绝不落盘）', gateFiles().size, 0);

   // 5.2 roundtrip / 错密码 / 篡改
   {
     let msg = '';
     t.eq('v4: 正确密码解密 roundtrip', await Gate.decryptSelfContainedEnvelope(PW, envText), plain);
     msg = '';
     try { await Gate.decryptSelfContainedEnvelope('wrong-password-456', envText); } catch (e) { msg = e.message; }
     t.ok('v4: 错密码解密抛错（不返回明文）', msg.includes('解密失败') && !msg.includes('TOP_SECRET'), msg);
     const badCt = { ...env, ct: env.ct.slice(0, -2) + (env.ct.slice(-2) === '00' ? '01' : '00') };
     msg = '';
     try { await Gate.decryptSelfContainedEnvelope(PW, JSON.stringify(badCt)); } catch (e) { msg = e.message; }
     t.ok('v4: 篡改 ct 解密抛错（GCM tag 校验失败）', msg.includes('解密失败') && !msg.includes('TOP_SECRET'), msg);
     const badWk = { ...env, wrappedKey: env.wrappedKey.slice(0, 2) + (env.wrappedKey.slice(2, 4) === '00' ? '01' : '00') + env.wrappedKey.slice(4) };
     msg = '';
     try { await Gate.decryptSelfContainedEnvelope(PW, JSON.stringify(badWk)); } catch (e) { msg = e.message; }
     t.ok('v4: 篡改 wrappedKey 解密抛错（KEK 解包 tag 校验失败）', msg.includes('解密失败'), msg);
     const badIv = { ...env, iv: env.iv.slice(0, -2) + (env.iv.slice(-2) === '00' ? '01' : '00') };
     msg = '';
     try { await Gate.decryptSelfContainedEnvelope(PW, JSON.stringify(badIv)); } catch (e) { msg = e.message; }
     t.ok('v4: 篡改 iv 解密抛错', msg.length > 0, msg);
     const badSalt = { ...env, salt: '00'.repeat(16) };
     msg = '';
     try { await Gate.decryptSelfContainedEnvelope(PW, JSON.stringify(badSalt)); } catch (e) { msg = e.message; }
     t.ok('v4: 篡改 salt → KEK 派生不同 → 解密抛错', msg.length > 0, msg);
     const badAlg = { ...env, alg: 'AES-128-CBC' };
     msg = '';
     try { await Gate.decryptSelfContainedEnvelope(PW, JSON.stringify(badAlg)); } catch (e) { msg = e.message; }
     t.ok('v4: 错 alg 拒绝（形状预校验）', msg.includes('算法不是 AES-256-GCM'), msg);
     const env2 = await Gate.buildSelfContainedEnvelope(PW, plain);
     t.ok('v4: 同密码同明文两次信封不同（salt/CEK/iv 每次全新）', env2 !== envText);
     t.eq('v4: 各自信封独立可解', await Gate.decryptSelfContainedEnvelope(PW, env2), plain);
   }

   // 5.3 validateV4EnvelopeShape 预校验（不涉密码 / 不解密）
   {
     t.eq('v4-shape: 合法信封返回空', Gate.validateV4EnvelopeShape(envText), '');
     t.eq('v4-shape: 非合法 JSON', Gate.validateV4EnvelopeShape('not-json'), '不是合法 JSON');
     t.eq('v4-shape: 顶层是数组', Gate.validateV4EnvelopeShape('[1,2]'), '顶层必须是 JSON 对象');
     t.eq('v4-shape: 版本不是 v4（v3/v2/v1 旧格式在此被识别）', Gate.validateV4EnvelopeShape(JSON.stringify({ v: 3, alg: 'AES-256-GCM' })), '版本不是 v4');
     t.eq('v4-shape: alg 不符', Gate.validateV4EnvelopeShape(JSON.stringify({ v: 4, alg: 'AES-128-CBC' })), '算法不是 AES-256-GCM');
     t.eq('v4-shape: salt 缺失', Gate.validateV4EnvelopeShape(JSON.stringify({ v: 4, alg: 'AES-256-GCM' })), 'salt 缺失或长度异常');
     t.eq('v4-shape: iter 越界（防降级）', Gate.validateV4EnvelopeShape(JSON.stringify({ v: 4, alg: 'AES-256-GCM', salt: 'ab'.repeat(16), iter: 50000 })), 'iter 缺失或超出安全范围');
     t.eq('v4-shape: wrappedKey 长度异常', Gate.validateV4EnvelopeShape(JSON.stringify({ v: 4, alg: 'AES-256-GCM', salt: 'ab'.repeat(16), iter: 100000, wrappedKey: 'ab'.repeat(10) })), 'wrappedKey 缺失或长度异常');
     t.eq('v4-shape: iv 长度异常', Gate.validateV4EnvelopeShape(JSON.stringify({ v: 4, alg: 'AES-256-GCM', salt: 'ab'.repeat(16), iter: 100000, wrappedKey: 'ab'.repeat(60), iv: 'ab' })), 'iv 缺失或长度异常');
     t.eq('v4-shape: ct 长度异常', Gate.validateV4EnvelopeShape(JSON.stringify({ v: 4, alg: 'AES-256-GCM', salt: 'ab'.repeat(16), iter: 100000, wrappedKey: 'ab'.repeat(60), iv: 'ab'.repeat(12), ct: 'ab' })), 'ct 缺失或长度异常');
   }

    // 5.4 源码：cfgExportGate 无门文件/落盘代码（密码永不落盘）
   {
     // 注释屏蔽口径：文件头背景注释会提及旧 export_key.json 文件名（文档用途），只钉代码本体
     const gateCode = stripComments(src('services/local/cfgExportGate.ets'));
     t.notHas('v4 源码: export_key.json 门记录文件不存在（持久门已退役；maskComments 口径）', gateCode, 'export_key.json');
     t.notHas('v4 源码: 无 preferences/fileIo 落盘引用（maskComments 口径）', gateCode, 'preferences');
     t.notHas('v4 源码: 无 fileIo 落盘引用（maskComments 口径）', gateCode, 'fileIo');
   }

   // 5.5 旧格式拒绝语义：v3/v2/v1 文本不再被任何解密路径接受（导入层给可读错误，见上文第 6 项）
   {
     let msg = '';
     msg = '';
     try { await Gate.decryptSelfContainedEnvelope(PW, JSON.stringify({ v: 3, alg: 'AES-256-GCM', iv: 'ab'.repeat(12), ct: 'ab'.repeat(34) })); } catch (e) { msg = e.message; }
     t.ok('v4: v3 旧格式信封不解密（形状预校验拒绝）', msg.includes('版本不是 v4'), msg);
     msg = '';
     try { await Gate.decryptSelfContainedEnvelope(PW, JSON.stringify({ v: 1, salt: 'ab'.repeat(16), hash: 'cd'.repeat(32), iter: 100000 })); } catch (e) { msg = e.message; }
     t.ok('v4: v1 旧格式信封不解密', msg.length > 0, msg);
   }

  // ── 6. 源码断言：凭据 / 加密 / 导出导入 / 日志 / 作用域键 ────────────────
  const connStore = src('services/ConnectionStore.ets');
  const acctStore = src('services/AccountStore.ets');
  // 纯函数迁至子模块文件——涉及面宽的源码断言覆盖「壳 + 子模块」全族文本
  const connStoreAll = connStore + '\n' + src('services/connection-store/connectionWire.ets')
    + '\n' + src('services/connection-store/connectionVault.ets')
    + '\n' + src('services/connection-store/connectionImport.ets');
  const acctStoreAll = acctStore + '\n' + src('services/account-store/accountProfile.ets')
    + '\n' + src('services/account-store/accountAuth.ets')
    + '\n' + src('services/account-store/accountVault.ets');
  const impexp = src('services/local/config/cfgImportExport.ets');
  const secBox = src('services/security/SecretBox.ets');
  const draft = src('services/AtDraftPersist.ets');
  const atDb = src('services/db/AtDb.ets');
  const secMig = src('services/security/SecurityMigration.ets');
  const atCache = src('services/db/AtCacheStore.ets');

  t.hasAll('vault: ConnectionStore 落盘 wire 只写 *** + put 阶段先于写盘（两段式）', connStore, [
    'toWireForStorage',
    'await putConnectionSecrets(conn, scope);',
    'await removeStaleConnectionSecrets(conn, scope, prevConn);',
    'const rec: Record<string, Object> = toWireForStorage(conn);',
    'await store.put(KEY_V2, raw);',
    'await removeConnectionSecrets(prevConn, prevScope);'
  ]);
  // saveConnection 调用序钉：空值字段的 removeSecret 只能在
  // 主键 put+flush 成功之后执行（remove 阶段位于主键 flush 之后、文件镜像之前）；主键
  // flush 失败 throw 时旧 vault 值完整无损（磁盘旧配置仍可回填，凭据不丢）。
  {
    const connStoreCode = stripComments(connStore);
    const idxPutPhase = connStoreCode.indexOf('await putConnectionSecrets(conn, scope);');
    const idxBackupPut = connStoreCode.indexOf('await store.put(KEY_V2_BACKUP, prevForBackup);');
    const idxMainPut = connStoreCode.indexOf('await store.put(KEY_V2, raw);');
    const idxMainFlush = connStoreCode.indexOf('await store.flush();', idxMainPut);
    const idxRemovePhase = connStoreCode.indexOf('await removeStaleConnectionSecrets(conn, scope, prevConn);');
    const idxMirror = connStoreCode.indexOf('atomicWriteText(context.filesDir, MIRROR_FILE, raw);');
    t.ok('saveConnection 时序: put 阶段在备份键 put 之前', idxPutPhase >= 0 && idxPutPhase < idxBackupPut,
      `put=${idxPutPhase} backup=${idxBackupPut}`);
    t.ok('saveConnection 时序: 备份键 put+flush 在主键 put 之前',
      idxBackupPut >= 0 && idxBackupPut < idxMainPut, `backup=${idxBackupPut} main=${idxMainPut}`);
    t.ok('saveConnection 时序: remove 阶段在主键 put+flush 之后（主键 flush 失败 → 旧 vault 值无损）',
      idxRemovePhase >= 0 && idxMainFlush >= 0 && idxRemovePhase > idxMainFlush,
      `mainFlush=${idxMainFlush} remove=${idxRemovePhase}`);
    t.ok('saveConnection 时序: remove 阶段在文件镜像之前',
      idxRemovePhase >= 0 && idxMirror >= 0 && idxRemovePhase < idxMirror,
      `remove=${idxRemovePhase} mirror=${idxMirror}`);
    t.notHas('saveConnection 时序: 不再写阶段内联 removeSecret（空值字段删除已拆出为 remove 阶段）',
      connStoreCode, 'writeConnectionSecrets(conn, scope, prevConn)');
  }
  t.hasAll('vault: loadConnection 从 vault 回填 + 缺值诚实报错', connStoreAll, [
    'AtConfigReadError',
    'app.string.at_conn_disk_unreadable',
    'await getSecret(',
    'vaultAlias('
  ]);
  t.hasAll('vault: 连接级别名 / 账号库别名分开', connStore + '\n' + acctStore + '\n' + src('services/security/CredentialVault.ets'), [
    'export function accountVaultAlias(scopeId: string, kind: string): string {',
    'return `${VAULT_PREFIX}${scopeId}:account:${kind}`;',
    "SECRET_KIND_MATRIX_TOKEN", 'SECRET_KIND_CONTROLLER_TOKEN',
    'SECRET_KIND_ADMIN_PASSWORD', 'SECRET_KIND_CONSOLE_SESSION'
  ]);
  t.hasAll('account: 元数据 wire 无 token/密码值字段', acctStoreAll, [
    'function accountToWire',
    'matrixTokenSet: boolean;', 'controllerTokenSet: boolean;',
    'adminPasswordSet: boolean;', 'consoleSessionSet: boolean;'
  ]);
  {
    const acctProfileSrc = src('services/account-store/accountProfile.ets');
    const wireBlock = acctProfileSrc.split('function accountToWire')[1].split('function parseAccountV2')[0];
    t.ok('account: accountToWire 不含 accessToken/controllerToken/adminPassword/consoleSession 值',
      !wireBlock.includes('accessToken') && !wireBlock.includes("'controllerToken'") &&
      !wireBlock.includes("'adminPassword'") && !wireBlock.includes("'consoleSession'") && !wireBlock.includes("'matrix'"));
  }
  t.hasAll('account: v1 明文迁移（vault+删 v1 / 失败保留）+ 移除清 vault 4 类', acctStoreAll, [
    'app.string.at_acct_v1_migrate_fail',
    'legacy v1 account file removed',
    'await removeSecret(accountVaultAlias(',
    'app.string.at_acct_matrix_token_missing',
    'app.string.at_acct_remove_current_denied'
  ]);
  t.notHas('account: 不直接整库清（由 AccountScope 统一）', acctStoreAll, 'cacheClearAll');
  t.hasAll('RDB: atcache_v2 + encrypt:true + S3 + 旧明文库/旧 atc prefs 启动清理', atDb + '\n' + secMig, [
    "const DB_NAME: string = 'atcache_v2';",
    'securityLevel: relationalStore.SecurityLevel.S3,',
    'encrypt: true',
    'deleteRdbStore',
    "const LEGACY_ATC_PREFS: string = 'atc';",
    'deletePreferences(ctx, LEGACY_ATC_PREFS)',
    "const SEC_KEY_STORAGE: string = 'security.storage.v1';"
  ]);
  t.hasAll('RDB: 五表按 account 列 + accountClearAll 双形态 LIKE 清', atCache, [
    "equalTo('account', acct)",
    'DELETE FROM rooms WHERE account = ?',
    'DELETE FROM messages WHERE account = ?',
    'DELETE FROM wf_projects WHERE account = ?',
    'DELETE FROM wf_events WHERE account = ?',
    'escapeLikePattern(acct)',
    "escapeLikePattern(acct.replace(/:/g, '_'))"
  ]);
  t.hasAll('草稿: SecretBox 密文落盘（sb1:）+ 失败不落明文 + 旧明文/篡改丢弃', secBox + '\n' + draft, [
    "const BOX_PREFIX: string = 'sb1:';",
    'HUKS_BOX_KEY_ALIAS',
    'await store.put(keyOf(acct, roomId), sealed);',
    'seal FAIL',
    'await store.delete(legacyKeyOf(roomId));'
  ]);
  t.hasAll('导出/导入: v4 自包含信封（导出 = buildSelfContainedEnvelope(pw, toWire) / 导入 = decryptSelfContainedEnvelope(pw, body)，密码走 X-AT-Export-Password 头进程内传递）+ 旧格式可读拒绝 + *** 保留', impexp, [
    'await buildSelfContainedEnvelope(pw, JSON.stringify(toWire(c)));',
    'if (v === EXPORT_ENVELOPE_V)',
    'plain = await decryptSelfContainedEnvelope(pw, body);',
    'saveConnection(ctx, imported, true)',
    "out.error = t($r('app.string.at_impex_legacy_format'));",
    "out.error = t($r('app.string.at_impex_import_pw_missing'));",
    "return errorResp(400, t($r('app.string.at_impex_export_pw_missing')));",
    'const pw: string = exportPasswordOf(headers);'
  ]);
  t.notHas('导出/导入: 持久门链路已删（verifyExportPassword 不再存在）', impexp, 'verifyExportPassword');
  t.notHas('导出/导入: at_impex_pw_wrong 文案不残留（随门退役）', impexp, 'at_impex_pw_wrong');
  t.hasAll('日志: URL 脱敏接入 + 条目摘要仅长度', connStoreAll + '\n' + acctStoreAll, [
    'redactUrlForLog',
    'connEntriesSummary'
  ]);
  t.notHas('日志: ConnectionStore 摘要不拼 accessToken 值', connStoreAll, 'accessToken +');
  t.hasAll('作用域键: favorites/pinned/room-sort/room-tools/kb-state 按作用域键化', src('services/AtUiPrefs.ets') + '\n' + src('services/AtRoomPrefs.ets') + '\n' + src('services/AtKnowledge.ets'), [
    'uiPrefScopeOf(c)',
    'scopedKey(KEY_FAVORITES, scope)',
    'scopedKey(KEY_PINNED, scope)',
    'scopedKey(KEY_ROOM_SORT, scope)',
    "`${KEY_TOOLS_PREFIX}${scope.length > 0 ? scope : 'anon'}:${roomId}`",
    'function kbStateKeyOf()',
    '`${KB_PERSIST_KEY}:${acct.length > 0 ? acct : \'anon\'}`'
  ]);
  t.hasAll('作用域键: 旧键只清不迁（SecurityMigration 接 ScopeKeyRules）', secMig, [
    'ScopeKeyRules',
    'isLegacyUiPrefKey',
    'isLegacyDraftKey',
    'isLegacyRoomToolsKey',
    'isLegacyKbStateKey'
  ]);

  // ── 7. 语义钉：导出/导入路由关键分支 + 导入分档 + 导出文件名挑选 ──────
  // 注：ArkTS 函数真行为测试需真机 = 框架外（hdc 装机后可人工验证），此处只做源级结构
  // 钉（stripComments 口径：只钉代码本体 + 个别注释语义锚点）。
  const impexpCode = stripComments(impexp);
  const sbackup = src('services/settings/settingsBackup.ets');
  const sbackupCode = stripComments(sbackup);
  // 7.1 handleExport 路由关键分支
  t.hasAll('导出路由: 空配置也导出分支存在（conn===null → emptyConnection 仍走加密导出流程）', impexp, [
    'const c: AtConnection = conn !== null ? conn : emptyConnection();',
    '空配置也导出（与既有语义一致）。'
  ]);
  t.hasAll('导出路由: 导出密码缺失或<8位 → 4xx 分支（先于 loadConnection，不落盘）', impexpCode, [
    'if (pw.length < EXPORT_PW_MIN_LEN) {',
    "return errorResp(400, t($r('app.string.at_impex_export_pw_missing')));"
  ]);
  {
    const idxPwCheck = impexpCode.indexOf('pw.length < EXPORT_PW_MIN_LEN');
    const idxLoadConn = impexpCode.indexOf('await loadConnection(ctx)');
    t.ok('导出路由时序: 密码缺失/<8位 → 4xx 先于 loadConnection',
      idxPwCheck >= 0 && idxLoadConn > idxPwCheck, `pw=${idxPwCheck} load=${idxLoadConn}`);
  }
  t.hasAll('导出路由: ctx null → 5xx 分支', impexpCode, [
    'const ctx = getCoreContext();',
    "return errorResp(500, t($r('app.string.at_impex_ctx_unavailable')));"
  ]);
  // 7.2 handleImport 路由关键分支
  {
    const idxDec = impexpCode.indexOf('decryptSelfContainedEnvelope(pw, body)');
    const idxSave = impexpCode.indexOf('await saveConnection(ctx, imported, true)');
    t.ok('导入路由时序: v4 解密调用位于备份写入（saveConnection 备份键/主键）之前',
      idxDec >= 0 && idxSave > idxDec, `dec=${idxDec} save=${idxSave}`);
  }
  t.hasAll('导入路由: old 分类 → 400 + 零写入（unwrapped.data===null 分支先于 saveConnection 返回）', impexpCode, [
    "out.error = t($r('app.string.at_impex_legacy_format'));",
    'if (unwrapped.data === null) {',
    'const code: number = unwrapped.errorStatus > 0 ? unwrapped.errorStatus : 400;',
    'return errorResp(code, unwrapped.error);'
  ]);
  {
    const idxOldReturn = impexpCode.indexOf('return errorResp(code, unwrapped.error);');
    const idxSave2 = impexpCode.indexOf('await saveConnection(ctx, imported, true)');
    t.ok('导入路由时序: 400 零写入分支先于 saveConnection（旧格式不触发写入）',
      idxOldReturn >= 0 && idxSave2 > idxOldReturn, `return=${idxOldReturn} save=${idxSave2}`);
  }
  t.hasAll('导入路由: *** redacted-entry 拒绝（脱敏占位凭据不得进入导入体）', impexpCode, [
    "if (ar['password'] === '***') {",
    "if (ar['token'] === '***') {",
    'const red: string[] = findRedactedPlaceholders(data);',
    "errors.push(tf($r('app.string.at_impex_redacted_found'), shown.join(', ')));"
  ]);
  // 7.3 classifyImportText 分档（settingsBackup.ets）
  t.hasAll('导入分档: v === 4 严格比较 + shape 错 → bad-v4 + 非对象 JSON → plain + 其余对象 → old', sbackupCode, [
    'if (v === EXPORT_ENVELOPE_V) {',
    "out.kind = 'bad-v4';",
    "out.kind = 'v4';",
    "out.kind = 'old';",
    "kind: string = 'plain';"
  ]);
  t.notHas('导入分档: 无宽松 == 比较（v 字段严格 === EXPORT_ENVELOPE_V）', sbackupCode, 'v == EXPORT_ENVELOPE_V');
  t.match('导入分档: 信封版本常量 = 数字 4（严格数字比较口径）', src('services/local/cfgExportGate.ets'),
    /export const EXPORT_ENVELOPE_V: number = 4;/);
  // 7.4 latestExportNameOf 排序语义钉（settingsBackup.ets）
  t.hasAll('导出文件名挑选: 前缀过滤 + 后缀过滤 + 长度排序语义（等宽 ms 数字，更长=更新；同长=字典序）', sbackupCode, [
    'n.startsWith(EXPORT_FILE_PREFIX)',
    "n.endsWith('.json')",
    'latest.length === 0 || n.length > latest.length',
    '(n.length === latest.length && n > latest)'
  ]);
}
