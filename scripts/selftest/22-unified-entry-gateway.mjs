/*
 * 统一入口：Higress 单入口 + 单 Matrix 账号密码登录不变量（仓内耐久不变量，可长期复跑）。
 *
 * 口径（统一入口形态 = 一个入口承载 Controller / Matrix / 模型网关）：
 *   - 统一入口下模型网关经 Controller 网关 API（/api/v1/gateway/ai/{providers|routes}，Matrix 身份，
 *     L1 可写）读写——不再填 Higress 地址与管理员账密；旧 Higress Console 路径仅分地址高级保留；
 *   - 登录只需 Matrix 账号密码（无旧 Controller token / Higress Console 会话面）。
 *
 * 钉点：
 *   isUnifiedEntry 真值表（entryUrl/entryUrlWan 任一非空；均空 = 分地址；null 安全）
 *   fetchGateway 统一入口分支（真执行 AtModels：stub doAtRequest 模拟各响应）
 *      - 两路 200 → source=controller full=true，routes/providers 解析
 *      - 401/403 → noteCode=perm；两路 404/405 → 回退只读目录（200 → controller full=false；
 *        404 → old_version）；5xx → server；传输异常 → server
 *   fetchGateway 分地址分支不变：console 双路可写 → source=console full=true；
 *      不可用 → 只读目录回退（full=false）；目录 403 → perm
 *   写路径：统一入口 → /api/v1/gateway/ai/<providers|routes>[/{name}]；
 *      分地址 → /gateway/ai-providers|ai-routes[/{name}]（真实 gatewayWritePath 抽取执行）
 *   写操作真执行：统一入口 provider/route 保存/删除走 Controller 网关 API；403 错误体
 *      {"message"} 落到 failText；分地址仍走 Console 透传面
 *   UI 结构钉：统一入口下隐藏 Higress 地址族 / Higress Console 认证 / Controller token 段；
 *      凭据总览传 unified；首页隐藏网关会话/管理员 token 两行；模型页 canEdit=gw.full；
 *      ModelsRows 无 consoleMode 残留（prop 改名 full）；gwFromJson 读 full
 *   i18n 值钉（不加新键；键数仍 3508）：模型网关源/权限/旧版本三键新值 + 入口/未连接提示
 *      说明模型网关（保留地址鉴权关键词）
 *   导出面：connectionWire 导出 isUnifiedEntry + ConnectionStore 再导出
 */
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { src, ETS, stripTypes, extractFn, makeHolder, writeGenModule } from './lib.mjs';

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

function stripExport(text) {
  return text.replace(/^export\s+/gm, '');
}

function mustFn(source, name) {
  const f = extractFn(source, name);
  if (f.length === 0) {
    throw new Error(`extractFn: 找不到函数 ${name}`);
  }
  return f;
}

// 抽 connectionWire.isUnifiedEntry 真实函数体（纯函数）
function makeIsUnifiedEntry() {
  const wireSrc = src('services/connection-store/connectionWire.ets');
  return makeHolder([], stripExport(mustFn(wireSrc, 'isUnifiedEntry')) + '\nreturn isUnifiedEntry;')();
}

// 加载 AtModels.ets（剥类型 + 依赖注入）：deps 见 loadAtModels 调用处
let loadSeq = 0;

async function loadAtModels(stubDoAtRequest, isUnifiedEntry) {
  // 每次加载用唯一名：ESM 模块按 URL 缓存，复用同名会让后续 stub 失效（deps 在模块求值期绑定）
  const seq = loadSeq++;
  const jsonUtil = await writeGenModule('ue-jsonutil.mjs', stripTypes(src('services/JsonUtil.ets')));
  const code = 'const __deps = globalThis.__ueDeps;\n'
    + stripTypes(replaceImports(src('services/AtModels.ets')));
  const deps = {
    '@kit.NetworkKit': {
      http: { RequestMethod: { GET: 'GET', POST: 'POST', PUT: 'PUT', DELETE: 'DELETE', PATCH: 'PATCH', HEAD: 'HEAD' } }
    },
    './ConnectionService': {
      doAtRequest: stubDoAtRequest,
      okOf: (r) => r.responseCode >= 200 && r.responseCode < 300,
      jsonOf: (r) => JSON.parse(r.result),
      AtRequestError: class AtRequestError extends Error { constructor(m) { super(m); this.name = 'AtRequestError'; } }
    },
    './ConnectionStore': { isUnifiedEntry },
    './JsonUtil': {
      objOf: jsonUtil.objOf, strOf: jsonUtil.strOf, numOf: jsonUtil.numOf,
      boolOf: jsonUtil.boolOf, strArrOf: jsonUtil.strArrOf
    }
  };
  globalThis.__ueDeps = deps;
  try {
    return await writeGenModule(`ue-atmodels-${seq}.mjs`, code);
  } finally {
    globalThis.__ueDeps = undefined;
  }
}

function resp(code, body) {
  return {
    responseCode: code,
    result: body === null || body === undefined ? '' : (typeof body === 'string' ? body : JSON.stringify(body)),
    header: {}, cookies: '', resultType: 0, performanceTiming: {}
  };
}

const UNIFIED = { entryUrl: 'http://entry:18080', entryUrlWan: '' };
const SPLIT = { entryUrl: '', entryUrlWan: '' };

// 文本块范围助手：needle 是否落在 `head` 起始的 {…} 块内（朴素花括号匹配）
function insideBlock(text, head, needle) {
  let i = 0;
  for (;;) {
    const at = text.indexOf(head, i);
    if (at < 0) {
      return false;
    }
    let depth = 0;
    let j = at;
    for (; j < text.length; j++) {
      if (text[j] === '{') {
        depth++;
      } else if (text[j] === '}') {
        depth--;
        if (depth === 0) {
          break;
        }
      }
    }
    const n = text.indexOf(needle, at);
    if (n > at && n < j) {
      return true;
    }
    i = at + 1;
  }
}

export async function run(t) {
  // ── isUnifiedEntry 真值表 ─────────────────────────────────
  const isUnifiedEntry = makeIsUnifiedEntry();
  t.eq('isUnifiedEntry: null → false', isUnifiedEntry(null), false);
  t.eq('isUnifiedEntry: 两槽皆空 → false（分地址）', isUnifiedEntry({ entryUrl: '', entryUrlWan: '' }), false);
  t.eq('isUnifiedEntry: 仅内网入口 → true', isUnifiedEntry({ entryUrl: 'https://at.example.com', entryUrlWan: '' }), true);
  t.eq('isUnifiedEntry: 仅外网入口 → true', isUnifiedEntry({ entryUrl: '', entryUrlWan: 'https://wan.example.com' }), true);
  t.eq('isUnifiedEntry: 双槽 → true', isUnifiedEntry({ entryUrl: 'http://a:18080', entryUrlWan: 'https://b.example.com' }), true);
  t.eq('isUnifiedEntry: 纯空白不算入口 → false', isUnifiedEntry({ entryUrl: '   ', entryUrlWan: '  ' }), false);

  // ── fetchGateway 分支（真执行） ────────────────────────
  const routesBody = {
    routes: [{
      name: 'r1',
      upstreams: [{ provider: 'p1', weight: 100, modelMapping: { 'qwen-max': 'qwen-3' } }],
      allowedConsumers: ['@alice:ex'],
      modelPredicates: [{ matchType: 'EQUAL', matchValue: 'qwen-max' }]
    }],
    fallbackConfigWritable: true
  };
  const providersBody = {
    providers: [{
      name: 'p1', type: 'openai', protocol: 'openai/v1', tokenCount: 2,
      rawConfigs: { openaiCustomUrl: 'https://api.example.com', pathPrefix: '/v2', modelMapping: { a: 'b' } }
    }]
  };
  const handlerOf = (map) => async (path) => {
    const h = map[path];
    if (h === undefined) {
      return resp(404, { message: 'not found' });
    }
    return typeof h === 'function' ? h() : resp(h[0], h[1]);
  };

  // 统一入口：两路 200 → controller full=true
  {
    const calls = [];
    const stub = async (path, method) => {
      calls.push(`${method} ${path}`);
      return handlerOf({
        '/api/v1/gateway/ai/routes': [200, routesBody],
        '/api/v1/gateway/ai/providers': [200, providersBody]
      })(path);
    };
    const mod = await loadAtModels(stub, isUnifiedEntry);
    const gw = await mod.fetchGateway(UNIFIED);
    t.eq('a 统一入口: source=controller', gw.source, 'controller');
    t.eq('a 统一入口: full=true（全量可写）', gw.full, true);
    t.eq('a 统一入口: routes 解析 1 条', gw.routes.length, 1);
    t.eq('a 统一入口: route.name', gw.routes[0].name, 'r1');
    t.eq('a 统一入口: upstream provider/weight', [gw.routes[0].upstreams[0].provider, gw.routes[0].upstreams[0].weight], ['p1', 100]);
    t.eq('a 统一入口: allowedConsumers', gw.routes[0].allowedConsumers, ['@alice:ex']);
    t.eq('a 统一入口: providers 解析 1 条', gw.providers.length, 1);
    t.eq('a 统一入口: provider name/baseUrl', [gw.providers[0].name, gw.providers[0].baseUrl], ['p1', 'https://api.example.com']);
    t.eq('a 统一入口: 请求路径（Controller 网关 API，非 Console 透传）',
      calls, ['GET /api/v1/gateway/ai/routes', 'GET /api/v1/gateway/ai/providers']);
  }

  // 统一入口：401/403 → perm（L2/未登录）
  for (const code of [401, 403]) {
    const stub = async (path) => handlerOf({
      '/api/v1/gateway/ai/routes': [code, { message: 'forbidden' }],
      '/api/v1/gateway/ai/providers': [code, { message: 'forbidden' }]
    })(path);
    const mod = await loadAtModels(stub, isUnifiedEntry);
    const gw = await mod.fetchGateway(UNIFIED);
    t.eq(`b 统一入口: ${code} → source=none noteCode=perm`, [gw.source, gw.noteCode, gw.full], ['none', 'perm', false]);
  }

  // 统一入口：两路 404 → 回退只读目录（200 → controller full=false）
  {
    const calls = [];
    const stub = async (path, method) => {
      calls.push(`${method} ${path}`);
      return handlerOf({
        '/api/v1/gateway/ai/routes': [404, { message: 'not found' }],
        '/api/v1/gateway/ai/providers': [404, { message: 'not found' }],
        '/api/v1/gateway/ai-routes': [200, { routes: [{ name: 'c1' }], total: 1 }]
      })(path);
    };
    const mod = await loadAtModels(stub, isUnifiedEntry);
    const gw = await mod.fetchGateway(UNIFIED);
    t.eq('c 统一入口旧控制器: 回退只读目录 source=controller full=false', [gw.source, gw.full], ['controller', false]);
    t.eq('c 统一入口旧控制器: 目录 routes 解析', gw.routes.map((r) => r.name), ['c1']);
    t.eq('c 统一入口旧控制器: 先试全量面再回退目录',
      calls, ['GET /api/v1/gateway/ai/routes', 'GET /api/v1/gateway/ai/providers', 'GET /api/v1/gateway/ai-routes']);
  }

  // 统一入口：404 + 目录 404 → old_version；405 视同旧控制器
  {
    const stub = async (path) => handlerOf({
      '/api/v1/gateway/ai/routes': [405, { message: 'method not allowed' }],
      '/api/v1/gateway/ai/providers': [405, { message: 'method not allowed' }],
      '/api/v1/gateway/ai-routes': [404, { message: 'not found' }]
    })(path);
    const mod = await loadAtModels(stub, isUnifiedEntry);
    const gw = await mod.fetchGateway(UNIFIED);
    t.eq('d 统一入口: 旧控制器 + 目录 404 → old_version', [gw.source, gw.noteCode], ['none', 'old_version']);
  }

  // 统一入口：5xx → server（不落只读目录）
  {
    const calls = [];
    const stub = async (path) => {
      calls.push(path);
      return handlerOf({
        '/api/v1/gateway/ai/routes': [500, { message: 'boom' }],
        '/api/v1/gateway/ai/providers': [500, { message: 'boom' }]
      })(path);
    };
    const mod = await loadAtModels(stub, isUnifiedEntry);
    const gw = await mod.fetchGateway(UNIFIED);
    t.eq('e 统一入口: 5xx → noteCode=server', gw.noteCode, 'server');
    t.ok('e 统一入口: 5xx 不再请求只读目录', calls.indexOf('/api/v1/gateway/ai-routes') < 0);
  }

  // 统一入口：传输异常 → server
  {
    const stub = async () => {
      throw new Error('dial fail');
    };
    const mod = await loadAtModels(stub, isUnifiedEntry);
    const gw = await mod.fetchGateway(UNIFIED);
    t.eq('f 统一入口: 传输异常 → noteCode=server', [gw.source, gw.noteCode], ['none', 'server']);
  }

  // 分地址：console 双路可写 → source=console full=true（不走 Controller 网关 API）
  {
    const calls = [];
    const stub = async (path, method) => {
      calls.push(`${method} ${path}`);
      return handlerOf({
        '/gateway/ai-routes': [200, { available: true, data: { routes: [{ name: 'r1', upstreams: [{ provider: 'p1', weight: 50 }] }] } }],
        '/gateway/ai-providers': [200, { available: true, data: { providers: [{ name: 'p1', type: 'openai', tokens: ['t1', 't2'] }] } }]
      })(path);
    };
    const mod = await loadAtModels(stub, isUnifiedEntry);
    const gw = await mod.fetchGateway(SPLIT);
    t.eq('a 分地址: console 可用 → source=console full=true', [gw.source, gw.full], ['console', true]);
    t.eq('a 分地址: routes/providers 解析', [gw.routes.length, gw.providers.length], [1, 1]);
    t.eq('a 分地址: 仍走 Console 透传面（旧行为）', calls, ['GET /gateway/ai-routes', 'GET /gateway/ai-providers']);
  }

  // 分地址：console 不可用 → 只读目录回退
  {
    const calls = [];
    const stub = async (path, method) => {
      calls.push(`${method} ${path}`);
      return handlerOf({
        '/gateway/ai-routes': [200, { available: false, reason: 'no_console_session' }],
        '/gateway/ai-providers': [200, { available: false, reason: 'no_console_session' }],
        '/api/v1/gateway/ai-routes': [200, { routes: [{ name: 'c1' }] }]
      })(path);
    };
    const mod = await loadAtModels(stub, isUnifiedEntry);
    const gw = await mod.fetchGateway(SPLIT);
    t.eq('b 分地址回退: source=controller full=false', [gw.source, gw.full], ['controller', false]);
    t.eq('b 分地址回退: 目录 routes 解析', gw.routes.map((r) => r.name), ['c1']);
  }

  // 分地址：console 不可用 + 目录 403 → perm
  {
    const stub = async (path) => handlerOf({
      '/gateway/ai-routes': [200, { available: false }],
      '/gateway/ai-providers': [200, { available: false }],
      '/api/v1/gateway/ai-routes': [403, { message: 'forbidden' }]
    })(path);
    const mod = await loadAtModels(stub, isUnifiedEntry);
    const gw = await mod.fetchGateway(SPLIT);
    t.eq('c 分地址回退: 目录 403 → perm', [gw.source, gw.noteCode], ['none', 'perm']);
  }

  // ── 写路径（真实 gatewayWritePath 抽取执行） ──────────────
  const atModelsSrc = src('services/AtModels.ets');
  const writePath = makeHolder(['isUnifiedEntry'],
    stripExport(mustFn(atModelsSrc, 'gatewayWritePath')) + '\nreturn gatewayWritePath;')(isUnifiedEntry);
  t.eq('统一入口: providers 集合 POST 路径',
    writePath(UNIFIED, 'providers', ''), '/api/v1/gateway/ai/providers');
  t.eq('统一入口: providers 单资源 PUT/DELETE 路径（name 编码）',
    writePath(UNIFIED, 'providers', 'p 1'), '/api/v1/gateway/ai/providers/p%201');
  t.eq('统一入口: routes 单资源路径',
    writePath(UNIFIED, 'routes', 'r1'), '/api/v1/gateway/ai/routes/r1');
  t.eq('分地址: providers 集合路径（旧 Console 面）',
    writePath(SPLIT, 'providers', ''), '/gateway/ai-providers');
  t.eq('分地址: providers 单资源路径',
    writePath(SPLIT, 'providers', 'p1'), '/gateway/ai-providers/p1');
  t.eq('分地址: routes 集合/单资源路径',
    [writePath(SPLIT, 'routes', ''), writePath(SPLIT, 'routes', 'r1')],
    ['/gateway/ai-routes', '/gateway/ai-routes/r1']);

  // ── 写操作真执行 ─────────────────────────────────────────
  {
    const calls = [];
    const stub = async (path, method) => {
      calls.push(`${method} ${path}`);
      return handlerOf({
        '/api/v1/gateway/ai/providers': [403, { message: '只有 L1 管理员可操作模型网关' }],
        '/api/v1/gateway/ai/providers/p1': [200, {}],
        '/api/v1/gateway/ai/routes': [200, {}],
        '/api/v1/gateway/ai/routes/r1': [200, {}],
        '/gateway/ai-providers': [200, { available: true }]
      })(path);
    };
    const mod = await loadAtModels(stub, isUnifiedEntry);
    const p = new mod.ProviderPayload();
    p.name = 'p1';
    const r = new mod.RoutePayload();
    r.name = 'r1';
    r.pathValue = '/v1';
    r.upstreams = [{ provider: 'p1', weight: 100, mapping: {} }];
    r.predicates = [];
    r.consumers = [];
    const deny = await mod.saveGatewayProvider(UNIFIED, p, false);
    t.eq('统一入口: provider 新增 403 → 错误体 message 进 failText',
      [deny.ok, deny.failText], [false, '只有 L1 管理员可操作模型网关']);
    t.eq('统一入口: provider 新增走 /api/v1/gateway/ai/providers',
      calls[0], 'POST /api/v1/gateway/ai/providers');
    await mod.saveGatewayProvider(UNIFIED, p, true);
    await mod.deleteGatewayProvider(UNIFIED, 'p1');
    await mod.saveGatewayRoute(UNIFIED, r, false);
    await mod.saveGatewayRoute(UNIFIED, r, true);
    await mod.deleteGatewayRoute(UNIFIED, 'r1');
    const splitOk = await mod.saveGatewayProvider(SPLIT, p, false);
    t.eq('统一入口: PUT/DELETE/POST 全走 Controller 网关 API', calls.slice(1), [
      'PUT /api/v1/gateway/ai/providers/p1',
      'DELETE /api/v1/gateway/ai/providers/p1',
      'POST /api/v1/gateway/ai/routes',
      'PUT /api/v1/gateway/ai/routes/r1',
      'DELETE /api/v1/gateway/ai/routes/r1',
      'POST /gateway/ai-providers'
    ]);
    t.eq('分地址: provider 新增仍走 Console 透传面', splitOk.ok, true);
  }

  // ── UI / 结构钉 ───────────────────────────────────────────
  const acctPage = src('pages/AccountCenterPage.ets');
  const UNIFIED_IF = "if (this.entryMode !== 'unified') {";
  t.ok('账号页: familySection(3)（Higress 地址族）在 entryMode!==unified 块',
    insideBlock(acctPage, UNIFIED_IF, 'this.familySection(3)'));
  t.ok('账号页: familySection(0)/(1) 在 entryMode!==unified 块',
    insideBlock(acctPage, UNIFIED_IF, 'this.familySection(0)') && insideBlock(acctPage, UNIFIED_IF, 'this.familySection(1)'));
  t.ok('账号页: familySection(2)（SGLang）不在 unified 块（两档保留）',
    !insideBlock(acctPage, UNIFIED_IF, 'this.familySection(2)'));
  t.ok('账号页: SettingsTokenSection 在 entryMode!==unified 块',
    insideBlock(acctPage, UNIFIED_IF, 'SettingsTokenSection({'));
  t.ok('账号页: SettingsAdminSection 在 entryMode!==unified 块',
    insideBlock(acctPage, UNIFIED_IF, 'SettingsAdminSection({'));
  t.ok('账号页: 登录区 SettingsLoginSection 不在 unified 块（两档都显示）',
    !insideBlock(acctPage, UNIFIED_IF, 'SettingsLoginSection({'));
  t.ok('账号页: 凭据总览传 unified（this.entryMode === \'unified\'）',
    /SettingsCredOverview\(\{[\s\S]*?unified:\s*this\.entryMode === 'unified'/.test(acctPage));
  const misc = src('components/settings/SettingsMiscSections.ets');
  t.ok('凭据总览: @Prop unified + 4 项旧凭据行仅在 !unified（6 项→2 项）',
    /@Prop unified: boolean = false;/.test(misc)
    && insideBlock(misc, 'if (!this.unified) {', 'at_settings_cred_ctrl_token')
    && insideBlock(misc, 'if (!this.unified) {', 'at_settings_cred_ctrl_auth')
    && insideBlock(misc, 'if (!this.unified) {', 'at_settings_cred_higress_account')
    && insideBlock(misc, 'if (!this.unified) {', 'at_settings_cred_higress_auth')
    && !insideBlock(misc, 'if (!this.unified) {', 'at_settings_cred_matrix_login')
    && !insideBlock(misc, 'if (!this.unified) {', 'at_settings_cred_sglang_auth'));

  const homePane = src('components/HomePane.ets');
  const homeGroup = src('components/home/HomeConnectionGroup.ets');
  t.ok('首页: HomePane 传 unified: isUnifiedEntry(this.conn) 且 import 该函数',
    /unified:\s*isUnifiedEntry\(this\.conn\)/.test(homePane)
    && /isUnifiedEntry[^\n]*from '\.\.\/services\/ConnectionStore'/.test(homePane.split('\n').filter((l) => l.includes("from '../services/ConnectionStore'")).join(' ')));
  t.ok('首页: HomeConnectionGroup @Prop unified + 网关会话/管理员 token 两行在 !unified 块',
    /@Prop unified: boolean = false;/.test(homeGroup)
    && insideBlock(homeGroup, 'if (!this.unified) {', 'at_home_console')
    && insideBlock(homeGroup, 'if (!this.unified) {', 'at_home_controller')
    && !insideBlock(homeGroup, 'if (!this.unified) {', 'at_home_matrix')
    && !insideBlock(homeGroup, 'if (!this.unified) {', 'at_home_disconnect'));

  const modelsPage = src('pages/ModelsPage.ets');
  t.ok('模型页: 无 isConsole 残留（canEdit = gw.full）',
    !modelsPage.includes('isConsole') && /private canEdit\(\): boolean \{\s*return this\.gw !== null && this\.gw\.full;/.test(modelsPage));
  t.ok('模型页: 徽章/行卡改传 full: this.canEdit()',
    (modelsPage.match(/full: this\.canEdit\(\)/g) || []).length === 3);
  t.ok('模型页: 只读告警仅 controller && !full；console 通知仅 source===\'console\'',
    /this\.gw !== null && this\.gw\.source === 'controller' && !this\.gw\.full/.test(modelsPage)
    && /this\.gw !== null && this\.gw\.source === 'console'/.test(modelsPage));
  t.ok('模型页: gwFromJson 读 full 字段（SWR 缓存兼容）',
    /res\.full = boolOf\(rec, 'full', false\);/.test(modelsPage));
  t.ok('模型页: 添加按钮与全量段门用 canEdit()',
    (modelsPage.match(/if \(this\.canEdit\(\)\) \{/g) || []).length >= 2);

  const modelsRows = src('components/models/ModelsRows.ets');
  t.ok('模型行卡: 无 consoleMode 残留；@Prop full 三处（徽章/路由卡/Provider 卡）',
    !modelsRows.includes('consoleMode')
    && (modelsRows.match(/@Prop full: boolean = false;/g) || []).length === 3
    && /this\.full \? \$r\('app\.string\.at_models_rw'\) : \$r\('app\.string\.at_models_ro'\)/.test(modelsRows));

  t.ok('数据层: GatewayLoadResult 含 full（默认 false）；fetchGatewayViaController 存在',
    /class GatewayLoadResult \{[\s\S]*?full: boolean = false;[\s\S]*?\}/.test(atModelsSrc)
    && atModelsSrc.includes('async function fetchGatewayViaController')
    && atModelsSrc.includes('gatewayWritePath('));
  t.ok('数据层: 写操作全走 gatewayWritePath（不再硬编码 Console 透传路径）',
    !/runMutation\(conn, `\/gateway\/ai-providers/.test(atModelsSrc)
    && !/runMutation\(conn, '\/gateway\/ai-providers'/.test(atModelsSrc)
    && !/runMutation\(conn, `\/gateway\/ai-routes/.test(atModelsSrc)
    && !/runMutation\(conn, '\/gateway\/ai-routes'/.test(atModelsSrc)
    && (atModelsSrc.match(/gatewayWritePath\(conn, /g) || []).length === 6);

  const wireSrc = src('services/connection-store/connectionWire.ets');
  const storeSrc = src('services/ConnectionStore.ets');
  t.ok('导出面: connectionWire 导出 isUnifiedEntry 且 ConnectionStore 再导出',
    /export function isUnifiedEntry\(c: AtConnection \| null\): boolean/.test(wireSrc)
    && /isUnifiedEntry, connectionAddrScope/.test(storeSrc));

  // ── i18n 值钉（不加新键；键数 3508 已由其它套件钉） ───────
  const baseRaw = JSON.parse(readFileSync(join(ETS, '..', 'resources/base/element/string.json'), 'utf8')).string;
  const enRaw = JSON.parse(readFileSync(join(ETS, '..', 'resources/en/element/string.json'), 'utf8')).string;
  const baseMap = new Map(baseRaw.map((s) => [s.name, s.value]));
  const enMap = new Map(enRaw.map((s) => [s.name, s.value]));
  t.eq('i18n: 键数不变 base=en=3508（只改值不加键）', [baseRaw.length, enRaw.length], [3508, 3508]);
  t.eq('i18n: at_models_src_controller 新值（base/en）',
    [baseMap.get('at_models_src_controller'), enMap.get('at_models_src_controller')],
    ['Controller 网关 API', 'Controller gateway API']);
  t.eq('i18n: at_models_note_perm 新值（仅 L1 可访问模型网关）',
    [baseMap.get('at_models_note_perm'), enMap.get('at_models_note_perm')],
    ['仅 L1 管理员可访问模型网关（当前会话无权限）',
      'Only L1 admins can access the model gateway (current session lacks permission)']);
  t.eq('i18n: at_models_note_old 新值（Controller 版本过旧，去 Console 专属描述）',
    [baseMap.get('at_models_note_old'), enMap.get('at_models_note_old')],
    ['模型网关数据不可用——Controller 版本过旧（缺网关管理端点，请升级 Controller）',
      'Model gateway data unavailable — the Controller is too old (missing gateway management endpoints; upgrade the Controller)']);
  t.ok('i18n: 入口 hint 说明模型网关且保留「地址鉴权」/「address auth」',
    String(baseMap.get('at_settings_entry_hint')).includes('模型网关')
    && String(baseMap.get('at_settings_entry_hint')).includes('地址鉴权')
    && String(enMap.get('at_settings_entry_hint')).includes('model gateway')
    && String(enMap.get('at_settings_entry_hint')).includes('address auth'));
  t.ok('i18n: 未连接卡 hint 说明统一入口 + Matrix 账号密码（base/en）',
    String(baseMap.get('at_home_connect_hint')).includes('统一入口')
    && String(baseMap.get('at_home_connect_hint')).includes('Matrix 账号密码')
    && String(enMap.get('at_home_connect_hint')).includes('unified-entry')
    && String(enMap.get('at_home_connect_hint')).includes('Matrix account'));
  t.ok('i18n: 入口 subtitle 含模型网关（base+en）',
    String(baseMap.get('at_settings_entry_subtitle')).includes('模型网关')
    && String(enMap.get('at_settings_entry_subtitle')).includes('model gateway'));
  t.ok('i18n: 分地址旧文案保留（note_controller / note_console 未改）',
    String(baseMap.get('at_models_note_controller')).includes('Console 会话')
    && String(baseMap.get('at_models_note_console')).includes('Higress Console'));
}
