/*
 * 真机验证 3 个交互小缺陷修复的不变量（识别提示生命周期 / 外部配置干净表单回填 / 切模式清错）。
 *
 * 背景：
 *   ① http(s) 识别成功提示被 TextInput onChange 清掉（回填值正确、提示不显示；错误提示正常）；
 *   ② 设置页保持打开时从账号中心添加/登录后地址表单未回填（摘要/当前连接已刷新，外网槽仍空，
 *      退出重进才回填）；
 *   ③ 切地址模式/填法/鉴权后旧错误文案残留（固定外网失败文案切自动后仍挂着）。
 *
 * 修法（代码 `fix(settings): keep scheme-detection hints and refresh clean forms on external config changes`）：
 *   - `services/settings/addressFormCore.ets` 纯决策：`addressChangeKind`（no-op / echo / user）+
 *     `shouldApplyExternalConfig`（force 恒回填；外部事件仅表单干净 !formDirty && !saveGate &&
 *     !saving && !initialLoad 时全量回填，脏表单只同步 stored 标记）；
 *   - AccountCenter / SettingsPage：识别回填记 `detectAppliedValue`（应用检测结果守卫）+ onChange
 *     回显按 no-op/echo 处理（不清提示/stored/旧错/不标脏）；用户手输才清提示/旧错并标脏；
 *     切地址模式/填法/鉴权清旧校验/登录/验证/测试反馈；
 *   - 设置页外部配置事件（CONN_STORE_EVENT → reloadConn(true) → refreshConfig）在表单干净时全量
 *     回填（入口双槽/分地址/鉴权/模式），脏表单/保存闸内/保存中/初始加载不覆盖；forceBackfill
 *     （保存/登录/导入/409 取消/重试）恒回填。
 *
 * 测试全部读真实源码执行（Node 24 `stripTypeScriptTypes`；不联网/不碰设备/不绑提交号）：
 *   1) `addressFormCore` 纯决策矩阵（addressChangeKind / shouldApplyExternalConfig）；
 *   2) AccountCenter 真实处理器（从组件源码抽取方法 + 真实 slotCopy）：识别回填 → 提示保留 →
 *      onChange 回显不清提示/stored/旧错 → 用户手输清提示/stored/旧错；失败提示；切模式/填法/鉴权清错；
 *   3) SettingsPage 真实处理器（抽取方法 + 真实 formFillOfConfig/slotCopy/stored 同步）：
 *      - 识别回填提示生命周期（入口内/外网 + 分地址槽；echo 保留、手输清、失败提示、旧提示不误清）；
 *      - 外部配置变更：clean → 全量回填（入口双槽/分地址/鉴权/模式）；dirty/saveGate/saving/
 *        initialLoad → 不覆盖（只同步 stored）；rev 未变 → 不覆盖；forceBackfill → 恒回填；
 *        回填后的 onChange 回显不标脏（下一次外部变更仍能回填）；
 *      - 切地址模式（doQuickAddressMode）/填法/鉴权/URL 编辑清旧反馈，同值/同类型选择不清；
 *   4) 源码接线（守卫/方法/调用点/旧内联回调移除）+ i18n 键集未变。
 */
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import {
  src,
  ETS,
  stripImports,
  stripTypes,
  maskComments,
  makeHolder,
  writeGenModule
} from './lib.mjs';

// ── 通用工具 ────────────────────────────────────────────────────────────

const js = (s) => stripTypes(stripImports(s));

function constDecl(source, name) {
  const re = new RegExp(`^(?:export )?const ${name}\\b[^=]*=\\s*[\\s\\S]*?;\\s*$`, 'm');
  const m = re.exec(source);
  return m ? m[0].replace(/^export /, '') : '';
}

// 花括号配对（本地强化版：除字符串/注释外还跳过正则字面量——lib.matchBrace 不识别
// `/^https?:\/\//` 里的 `//`，会把 detectEntryField/detectSlotField 提前截断）。
function matchBraceSafe(source, braceIdx) {
  let depth = 0;
  let i = braceIdx;
  let prev = '';
  while (i < source.length) {
    const c = source[i];
    const n = source[i + 1];
    if (c === '/' && n === '/') {
      const nl = source.indexOf('\n', i);
      if (nl < 0) {
        return -1;
      }
      i = nl;
      continue;
    }
    if (c === '/' && n === '*') {
      const e = source.indexOf('*/', i + 2);
      if (e < 0) {
        return -1;
      }
      i = e + 2;
      continue;
    }
    if (c === "'" || c === '"' || c === '`') {
      const q = c;
      i++;
      while (i < source.length) {
        if (source[i] === '\\') {
          i += 2;
          continue;
        }
        if (source[i] === q) {
          i++;
          break;
        }
        i++;
      }
      prev = q;
      continue;
    }
    if (c === '/') {
      // 正则字面量仅出现在表达式起始位置（前一个非空字符属于运算符/分隔符集）
      if (prev === '' || '(=,:[!&|?{};+*-~%^'.indexOf(prev) >= 0) {
        i++;
        let inClass = false;
        while (i < source.length) {
          const ch = source[i];
          if (ch === '\\') {
            i += 2;
            continue;
          }
          if (ch === '[') {
            inClass = true;
          } else if (ch === ']') {
            inClass = false;
          } else if (ch === '/' && !inClass) {
            i++;
            break;
          } else if (ch === '\n') {
            break;
          }
          i++;
        }
        prev = 'r';
        continue;
      }
    }
    if (c === '{') {
      depth++;
      prev = '{';
      i++;
      continue;
    }
    if (c === '}') {
      depth--;
      i++;
      if (depth === 0) {
        return i - 1;
      }
      prev = '}';
      continue;
    }
    if (!/\s/.test(c)) {
      prev = c;
    }
    i++;
  }
  return -1;
}

// 从类里抽一个方法（private/public/async 均可；按花括号配对，跳过字符串/注释/正则）。
function extractMethod(source, name) {
  const re = new RegExp(`^[ \\t]*(?:private\\s+|public\\s+)?(?:async\\s+)?${name}\\s*\\(`, 'm');
  const m = re.exec(source);
  if (m === null) {
    return '';
  }
  const brace = source.indexOf('{', m.index);
  if (brace < 0) {
    return '';
  }
  const end = matchBraceSafe(source, brace);
  if (end < 0) {
    return '';
  }
  // 类方法 → 独立函数声明（makeHolder 的 Function body 里不能出现方法语法）
  let body = source.slice(m.index, end + 1).trim().replace(/^private\s+/, '').replace(/^public\s+/, '');
  if (body.startsWith('async ')) {
    body = 'async function ' + body.substring(6).trimStart();
  } else {
    body = 'function ' + body;
  }
  return body;
}

function mustMethod(source, name) {
  const f = extractMethod(source, name);
  if (!f) {
    throw new Error(`方法抽取失败：${name}`);
  }
  return f;
}

function methodsOf(source, names) {
  return names.map((n) => mustMethod(source, n));
}

// ── 加载：addressFormCore（真实模块）────────────────────────────────────

async function loadCore() {
  return writeGenModule('a8c-address-form-core.mjs', js(src('services/settings/addressFormCore.ets')));
}

// ── 加载：settingsForm 的槽位/回填/同步纯逻辑（真实源码切片）──────────────

async function loadFormCore() {
  const sf = src('services/settings/settingsForm.ets');
  const start = sf.indexOf('export class FormSlot');
  const end = sf.indexOf('export function slotDraftOf');
  if (start < 0 || end < 0 || end <= start) {
    throw new Error('settingsForm 切片失败');
  }
  const consts = [constDecl(sf, 'FAMILY_KEYS'), constDecl(sf, 'FAMILY_LABELS'), constDecl(sf, 'SLOT_COUNT')].join('\n');
  return writeGenModule('a8c-form-core.mjs', js(consts + '\n' + sf.slice(start, end)));
}

// ── 加载：AccountCenter 真实处理器（方法抽取 + 真实 slotCopy）──────────────

const ADD_METHODS = ['setAddSlotAt', 'addSlotIndex', 'addFieldOfSlot', 'addFieldValue', 'setAddFieldValue',
  'addFieldLabel', 'setAddSlotUrl', 'setAddAuthField', 'pickAddAuthType', 'pickAddMode', 'setAddFillMode',
  'setAddUser', 'setAddPass', 'probeAddField'];

function loadAddHandlers(Core, FormCore) {
  // 添加账号表单处理器 + ADD_SLOT_* 常量自 AccountCenter 内嵌表单迁独立整页。
  const ac = src('pages/AccountAddPage.ets');
  const acct = src('services/settings/accountAddr.ets');
  const consts = [
    'ADD_SLOT_ENTRY_LAN', 'ADD_SLOT_ENTRY_WAN', 'ADD_SLOT_CTRL_LAN', 'ADD_SLOT_CTRL_WAN',
    'ADD_SLOT_MATRIX_LAN', 'ADD_SLOT_MATRIX_WAN'
  ].map((n) => {
    const c = constDecl(ac, n);
    if (!c) {
      throw new Error(`常量缺失：${n}`);
    }
    return c;
  }).concat([
    'ACC_FIELD_ENTRY_LAN', 'ACC_FIELD_ENTRY_WAN', 'ACC_FIELD_CTRL_LAN', 'ACC_FIELD_CTRL_WAN',
    'ACC_FIELD_MATRIX_LAN', 'ACC_FIELD_MATRIX_WAN', 'ACC_FILL_UNIFIED', 'ACC_FILL_SPLIT'
  ].map((n) => {
    const c = constDecl(acct, n);
    if (!c) {
      throw new Error(`常量缺失：${n}`);
    }
    return c;
  })).join('\n');
  const body = [
    consts,
    ...methodsOf(ac, ADD_METHODS),
    `return { ${ADD_METHODS.join(', ')} };`
  ].join('\n');
  return makeHolder(['addressChangeKind', 'ADDR_CHANGE_NONE', 'ADDR_CHANGE_ECHO',
    'slotCopy', 't', '$r', 'slotErrTextOf', 'addrDetectHintText', 'detectAddressInput'], body)(
    Core.addressChangeKind, Core.ADDR_CHANGE_NONE, Core.ADDR_CHANGE_ECHO,
    FormCore.slotCopy,
    (v) => String(v),
    (v) => String(v),
    (c) => `ERR:${c}`,
    (r) => `HINT:${r.via}:${r.url}`,
    (raw) => globalThis.__A8C_DETECT(raw));
}

// ── 加载：地址表单真实处理器（方法抽取 + 真实 settingsForm 逻辑）────────────
// 地址表单宿主已从 SettingsPage 迁至 AccountCenterPage 整页；
// SETTINGS_METHODS 全部方法现居 AccountCenterPage.ets（逐字搬迁，行为不变）。

const SETTINGS_METHODS = ['clearDetectHints', 'clearAddressFeedback', 'markDirty', 'setEntryAuthAt',
  'pickEntryAuthType', 'setEntryAuthField', 'editEntryUrl', 'onEntryUrl', 'onEntryUrlWan', 'onEntryToggle',
  'setSlotAt', 'setSlotField', 'setAuthType', 'detectEntryField', 'detectSlotField', 'applyConfigToForm',
  'syncStoredFlags', 'refreshConfig', 'doQuickAddressMode'];

function loadSettingsHandlers(Core, FormCore) {
  const sp = src('pages/AccountCenterPage.ets'); // 地址表单宿主整页
  const body = [
    ...methodsOf(sp, SETTINGS_METHODS),
    `return { ${SETTINGS_METHODS.join(', ')} };`
  ].join('\n');
  return makeHolder([
    'ADDR_CHANGE_NONE', 'ADDR_CHANGE_ECHO', 'addressChangeKind', 'shouldApplyExternalConfig',
    'formFillOfConfig', 'slotCopy', 'syncSlotStoredFlags', 'syncEntryAuthStoredFlags',
    'fetchWorkbenchConfig', 'detectAddressInput', 'addrDetectHintText', 'slotErrTextOf',
    'describeAtError', 'connLabel', 't', '$r'
  ], body)(
    Core.ADDR_CHANGE_NONE, Core.ADDR_CHANGE_ECHO, Core.addressChangeKind, Core.shouldApplyExternalConfig,
    FormCore.formFillOfConfig, FormCore.slotCopy, FormCore.syncSlotStoredFlags, FormCore.syncEntryAuthStoredFlags,
    (conn) => globalThis.__A8C_FETCH(conn),
    (raw) => globalThis.__A8C_DETECT(raw),
    (r) => `HINT:${r.via}:${r.url}`,
    (c) => `ERR:${c}`,
    (label, e) => `${label}:${e && e.message ? e.message : String(e)}`,
    () => 'conn',
    (v) => String(v),
    (v) => String(v));
}

// ── 状态/配置构造 ────────────────────────────────────────────────────────

function makeAddState(H, over) {
  const slot = () => ({ url: '', type: 'none', user: '', secret: '', stored: false, storedUser: '' });
  const st = {
    addSlots: [slot(), slot(), slot(), slot(), slot(), slot()],
    addFillMode: 'unified',
    addMode: 'auto',
    addAddrHint: '',
    addDetectSlot: -1,
    addErr: '',
    addValidateShown: false,
    addBusy: false,
    addUser: '',
    addPass: '',
    detectAppliedValue: ''
  };
  for (const k of Object.keys(H)) {
    st[k] = H[k];
  }
  return Object.assign(st, over || {});
}

const D = (type = 'none', username = '', stored = false) => ({ type, username, stored });

function cfgOf(f) {
  return {
    matrixLan: '', matrixWan: '', controllerLan: '', controllerWan: '',
    sglangEnabled: false, sglangLan: '', sglangWan: '', gatewayLan: '', gatewayWan: '',
    addressMode: 'auto', entryUrl: '', entryUrlWan: '',
    entryAuthLan: D(), entryAuthWan: D(),
    controllerToken: '', controllerTokenSource: '', matrixUserId: '', adminUsername: '',
    adminPasswordSaved: false, configRev: null, healthState: 'ok', healthPath: '', healthWritable: true,
    savedAt: 0,
    matrixAuth: [D(), D()], controllerAuth: [D(), D()], sglangAuth: [D(), D()], gatewayAuth: [D(), D()],
    ...f
  };
}

function makeSettingsState(H, F, over) {
  const st = {
    conn: { matrix: { userId: '@u:ex', accessToken: 'tok', deviceId: 'd' } },
    cfg: null, cfgErr: '', cfgLoaded: false, loading: false,
    formSlots: F.initialFormSlots(), sglangEnabled: false, addressMode: 'auto',
    entryMode: 'unified', entryUrl: '', entryUrlWan: '',
    entryAuthLan: new F.FormSlot(), entryAuthWan: new F.FormSlot(),
    entryDetectHint: '', entryDetectSlot: 0, slotDetectIndex: -1, slotDetectHint: '',
    tokenSource: '', adminPassStored: false, adminUser: '', adminPass: '', ctrlToken: '',
    loginUser: '', loginPass: '',
    saveMsg: '', saveMsgErr: false, testRes: null, testErr: '',
    loginMsg: '', loginMsgErr: false, tokenVerifyRes: null, tokenVerifyErr: '',
    adminVerifyRes: null, adminVerifyErr: '', validateShown: false,
    formDirty: false, saveGate: false, saving: false, initialLoad: false,
    backfillKey: '', detectAppliedValue: '', connReadErr: '',
    putCalls: [],
    putConfig: async (body, force) => {
      st.putCalls.push({ body, force });
      return { ok: true, credentialCheck: null };
    }
  };
  for (const k of Object.keys(H)) {
    st[k] = H[k];
  }
  return Object.assign(st, over || {});
}

// ── 测试主体 ────────────────────────────────────────────────────────────

export async function run(t) {
  const Core = await loadCore();
  const FormCore = await loadFormCore();
  const AddH = loadAddHandlers(Core, FormCore);
  const SetH = loadSettingsHandlers(Core, FormCore);

  const LAN = 'http://192.168.1.10:18080';
  const WAN = 'https://127.0.0.1:9';
  const ENTRY_LAN_FIELD = 'entry-lan';
  const ENTRY_WAN_FIELD = 'entry-wan';

  // ══════════════════════════════════════════════════════════════════════
  // 1. addressFormCore 纯决策
  // ══════════════════════════════════════════════════════════════════════
  t.eq('core: 导出 addressChangeKind / shouldApplyExternalConfig / 变更枚举', [
    typeof Core.addressChangeKind, typeof Core.shouldApplyExternalConfig,
    Core.ADDR_CHANGE_NONE, Core.ADDR_CHANGE_ECHO, Core.ADDR_CHANGE_USER
  ], ['function', 'function', 'none', 'echo', 'user']);
  t.eq('core: addressChangeKind —— 状态已反映的回显/等值 → none（no-op，不清提示/stored/不标脏）', [
    Core.addressChangeKind('http://a:1', 'http://a:1', 'http://a:1'),
    Core.addressChangeKind('http://a:1', 'http://a:1', ''),
    Core.addressChangeKind('', '', 'http://a:1')
  ], [Core.ADDR_CHANGE_NONE, Core.ADDR_CHANGE_NONE, Core.ADDR_CHANGE_NONE]);
  t.eq('core: addressChangeKind —— 识别回填回显（先于状态反映：incoming === 已回填期望值）→ echo', [
    Core.addressChangeKind('a:1', 'http://a:1', 'http://a:1'),
    Core.addressChangeKind('', 'https://example.com', 'https://example.com')
  ], [Core.ADDR_CHANGE_ECHO, Core.ADDR_CHANGE_ECHO]);
  t.eq('core: addressChangeKind —— 用户手输/改值 → user（清提示/标脏）', [
    Core.addressChangeKind('http://a:1', 'http://a:2', ''),
    Core.addressChangeKind('http://a:1', 'http://a:2', 'http://a:1'),
    Core.addressChangeKind('a:1', 'b:1', 'http://a:1'),
    Core.addressChangeKind('http://a:1', 'http://a:1 ', '') // 尾空格 = 用户改值（不等值）
  ], [Core.ADDR_CHANGE_USER, Core.ADDR_CHANGE_USER, Core.ADDR_CHANGE_USER, Core.ADDR_CHANGE_USER]);

  t.eq('core: shouldApplyExternalConfig —— 表单干净 → 回填', [
    Core.shouldApplyExternalConfig(false, false, false, false, false)
  ], [true]);
  t.eq('core: shouldApplyExternalConfig —— dirty / saveGate / saving / initialLoad 任一 → 不回填', [
    Core.shouldApplyExternalConfig(false, true, false, false, false),
    Core.shouldApplyExternalConfig(false, false, true, false, false),
    Core.shouldApplyExternalConfig(false, false, false, true, false),
    Core.shouldApplyExternalConfig(false, false, false, false, true),
    Core.shouldApplyExternalConfig(false, true, true, true, true)
  ], [false, false, false, false, false]);
  t.eq('core: shouldApplyExternalConfig —— forceBackfill（页面自身动作）恒回填（含脏/保存中/初始加载）', [
    Core.shouldApplyExternalConfig(true, true, false, false, false),
    Core.shouldApplyExternalConfig(true, false, true, true, true),
    Core.shouldApplyExternalConfig(true, true, true, true, true)
  ], [true, true, true]);

  // ══════════════════════════════════════════════════════════════════════
  // 2. AccountCenter：识别提示生命周期 + 切模式/填法/鉴权清错
  // ══════════════════════════════════════════════════════════════════════
  {
    // 2.1 识别成功：回填 + 提示保留 + onChange 回显不清提示/stored/旧错
    const st = makeAddState(AddH);
    st.addSlots[0].url = '192.168.1.10:18080';
    st.addSlots[0].stored = true;
    st.addSlots[0].storedUser = 'gate';
    st.addErr = '旧错误';
    globalThis.__A8C_DETECT = async () => ({ ok: true, url: LAN, via: 'http' });
    await st.probeAddField(ENTRY_LAN_FIELD, '192.168.1.10:18080');
    t.eq('add: 识别成功 → 回填 URL + 设置提示/挂槽 + 清旧错 + 记期望值', [
      st.addSlots[0].url, st.addAddrHint, st.addDetectSlot, st.addErr, st.detectAppliedValue
    ], [LAN, `HINT:http:${LAN}`, 0, '', LAN]);
    t.eq('add: 识别本身不清 stored（回填不伪造「已存」也不误清）', [st.addSlots[0].stored, st.addSlots[0].storedUser], [true, 'gate']);
    // TextInput onChange 回显（值已反映）：不清提示/不清 stored/不清错
    st.addErr = 'E2';
    st.setAddSlotUrl(0, LAN);
    t.eq('add: 回填后 onChange 回显（等值）→ 提示保持、stored 保持、旧错保持（不清）', [
      st.addSlots[0].url, st.addAddrHint, st.addDetectSlot, st.addSlots[0].stored, st.addErr
    ], [LAN, `HINT:http:${LAN}`, 0, true, 'E2']);
    // 用户手输：清提示、清旧错、按原地址清 stored
    st.setAddSlotUrl(0, 'http://192.168.1.10:18081');
    t.eq('add: 用户手输改值 → 清识别提示/挂槽/旧错；已存凭据绑定原地址 → 清 stored/storedUser；值更新', [
      st.addSlots[0].url, st.addAddrHint, st.addDetectSlot, st.addErr, st.addSlots[0].stored, st.addSlots[0].storedUser
    ], ['http://192.168.1.10:18081', '', -1, '', false, '']);
  }
  {
    // 2.2 echo 先于状态反映（应用检测结果守卫）：只落值，不清提示/stored/旧错
    const st = makeAddState(AddH);
    st.addSlots[1].url = 'example.com';
    st.addSlots[1].stored = true;
    st.addSlots[1].storedUser = 'u';
    st.addAddrHint = 'KEEP-HINT';
    st.addDetectSlot = 1;
    st.addErr = 'KEEP-ERR';
    st.detectAppliedValue = 'https://example.com';
    st.setAddSlotUrl(1, 'https://example.com');
    t.eq('add: 识别回填回显（echo 分支）→ 落值但不清提示/stored/旧错', [
      st.addSlots[1].url, st.addAddrHint, st.addDetectSlot, st.addSlots[1].stored, st.addErr, st.detectAppliedValue
    ], ['https://example.com', 'KEEP-HINT', 1, true, 'KEEP-ERR', '']);
  }
  {
    // 2.3 识别失败：错误提示挂槽（含位置），不改值；用户手输清错误提示
    const st = makeAddState(AddH);
    st.addSlots[1].url = 'ftp://x';
    st.addErr = '旧错';
    globalThis.__A8C_DETECT = async () => ({ ok: false, errorCode: 'scheme', url: '', via: 'empty' });
    await st.probeAddField(ENTRY_WAN_FIELD, 'ftp://x');
    t.eq('add: 识别失败（非法 scheme）→ 错误提示点名外网入口、值不变、清旧顶部错误', [
      st.addSlots[1].url, st.addAddrHint.includes('app.string.at_settings_entry_wan'),
      st.addAddrHint.includes('ERR:scheme'), st.addDetectSlot, st.addErr
    ], ['ftp://x', true, true, 1, '']);
    st.setAddSlotUrl(1, 'http://ok:1');
    t.eq('add: 失败提示后用户手输 → 清错误提示', [st.addAddrHint, st.addDetectSlot], ['', -1]);
  }
  {
    // 2.3b 分地址槽（6 槽同一处理）：识别回填 → 提示保留 → 回显不清提示 → 手输清提示
    const st = makeAddState(AddH, { addFillMode: 'split' });
    st.addSlots[5].url = '192.168.1.10:18080';
    globalThis.__A8C_DETECT = async () => ({ ok: true, url: LAN, via: 'http' });
    await st.probeAddField('matrix-wan', '192.168.1.10:18080');
    t.eq('add: 分地址槽（Matrix 外网）识别成功 → 回填 + 提示挂槽 5', [
      st.addSlots[5].url, st.addAddrHint, st.addDetectSlot
    ], [LAN, `HINT:http:${LAN}`, 5]);
    st.addErr = 'KEEP';
    st.setAddSlotUrl(5, LAN);
    t.eq('add: 分地址槽回填回显 → 提示/旧错保持', [st.addSlots[5].url, st.addAddrHint, st.addDetectSlot, st.addErr],
      [LAN, `HINT:http:${LAN}`, 5, 'KEEP']);
    st.setAddSlotUrl(5, 'http://192.168.1.10:18081');
    t.eq('add: 分地址槽用户手输 → 清提示/旧错', [st.addSlots[5].url, st.addAddrHint, st.addDetectSlot, st.addErr],
      ['http://192.168.1.10:18081', '', -1, '']);
  }
  {
    // 2.4 已存/同值回显无变化：不清提示/不清 stored/不清错
    const st = makeAddState(AddH);
    st.addSlots[0].url = 'http://x:1';
    st.addSlots[0].stored = true;
    st.addSlots[0].storedUser = 'u';
    st.addAddrHint = 'H';
    st.addDetectSlot = 0;
    st.addErr = 'E';
    st.setAddSlotUrl(0, 'http://x:1');
    t.eq('add: 同值 onChange（程序化回填/回显）→ 完全 no-op（提示/stored/旧错保留）', [
      st.addSlots[0].url, st.addSlots[0].stored, st.addSlots[0].storedUser, st.addAddrHint, st.addDetectSlot, st.addErr
    ], ['http://x:1', true, 'u', 'H', 0, 'E']);
  }
  {
    // 2.5 鉴权切换/回显：同类型不清凭据；换类型清凭据+清旧错；凭据回显不标脏/不清错
    const st = makeAddState(AddH);
    st.addSlots[0].type = 'basic';
    st.addSlots[0].user = 'gate';
    st.addSlots[0].secret = 'pw';
    st.addSlots[0].stored = true;
    st.addSlots[0].storedUser = 'gate';
    st.addErr = 'E';
    st.pickAddAuthType(0, 'basic');
    t.eq('add: 重选同鉴权类型 → 不清已填凭据、不清旧错', [
      st.addSlots[0].type, st.addSlots[0].user, st.addSlots[0].secret, st.addSlots[0].stored, st.addErr
    ], ['basic', 'gate', 'pw', true, 'E']);
    st.pickAddAuthType(0, 'bearer');
    t.eq('add: 切鉴权类型 → 清该槽凭据/stored + 清旧错（提示保留：地址未变）', [
      st.addSlots[0].type, st.addSlots[0].user, st.addSlots[0].secret, st.addSlots[0].stored,
      st.addSlots[0].storedUser, st.addErr
    ], ['bearer', '', '', false, '', '']);
    st.addErr = 'E2';
    st.setAddAuthField(0, 'secret', '');
    t.eq('add: 凭据回显同值 → 不清旧错', [st.addErr, st.addSlots[0].secret], ['E2', '']);
    st.setAddAuthField(0, 'secret', 'tok');
    t.eq('add: 凭据用户输入 → 更新并清旧错', [st.addErr, st.addSlots[0].secret], ['', 'tok']);
    st.addErr = 'E3';
    st.setAddAuthField(0, 'user', 'u');
    t.eq('add: Basic 用户名输入 → 更新并清旧错；回显同值不清', [
      (() => { st.setAddAuthField(0, 'user', 'u'); return st.addErr; })(),
      st.addSlots[0].user
    ], ['', 'u']);
  }
  {
    // 2.6 切地址模式清旧登录/校验错误；重选同模式不清；busy 时不动
    const st = makeAddState(AddH);
    st.addErr = '固定外网失败：失败不自动切换';
    st.addMode = 'auto';
    st.pickAddMode('auto');
    t.eq('add: 重选同地址模式 → 不清旧错（无变化）', st.addErr, '固定外网失败：失败不自动切换');
    st.pickAddMode('wan');
    t.eq('add: 切地址模式 → 更新模式 + 清旧登录/校验错误', [st.addMode, st.addErr], ['wan', '']);
    st.addErr = 'E';
    st.addBusy = true;
    st.pickAddMode('lan');
    t.eq('add: 添加中（busy）切模式被忽略', [st.addMode, st.addErr], ['wan', 'E']);
    st.addBusy = false;
    st.pickAddMode('lan');
    t.eq('add: 非 busy 切内网模式 → 清旧错', [st.addMode, st.addErr], ['lan', '']);
  }
  {
    // 2.7 切填法：清提示/校验展示/旧错/守卫；重选同填法不清；busy 不动；不自动改地址值
    const st = makeAddState(AddH);
    st.addAddrHint = 'H';
    st.addDetectSlot = 0;
    st.addValidateShown = true;
    st.addErr = 'E';
    st.detectAppliedValue = LAN;
    st.addSlots[0].url = LAN;
    st.addMode = 'wan';
    st.setAddFillMode('unified');
    t.eq('add: 重选同填法 → 完全 no-op', [
      st.addFillMode, st.addAddrHint, st.addDetectSlot, st.addValidateShown, st.addErr, st.detectAppliedValue
    ], ['unified', 'H', 0, true, 'E', LAN]);
    st.setAddFillMode('split');
    t.eq('add: 切分地址填法 → 清提示/校验展示/旧错/检测期望值，地址值保留，模式保留', [
      st.addFillMode, st.addAddrHint, st.addDetectSlot, st.addValidateShown, st.addErr, st.detectAppliedValue,
      st.addSlots[0].url, st.addMode
    ], ['split', '', -1, false, '', '', LAN, 'wan']);
    st.addErr = 'E2';
    st.addBusy = true;
    st.setAddFillMode('unified');
    t.eq('add: 添加中（busy）切填法被忽略', [st.addFillMode, st.addErr], ['split', 'E2']);
  }
  {
    // 2.8 账号/密码输入清旧登录错误；回显同值不清
    const st = makeAddState(AddH);
    st.addUser = 'u';
    st.addErr = '旧登录错误';
    st.setAddUser('u');
    t.eq('add: 账号回显同值 → 不清旧错', st.addErr, '旧登录错误');
    st.setAddUser('u2');
    t.eq('add: 改账号 → 清旧登录错误', [st.addUser, st.addErr], ['u2', '']);
    st.addErr = 'E2';
    st.addPass = 'p';
    st.setAddPass('p');
    t.eq('add: 密码回显同值 → 不清旧错', st.addErr, 'E2');
    st.setAddPass('p2');
    t.eq('add: 改密码 → 清旧登录错误', [st.addPass, st.addErr], ['p2', '']);
  }

  // ══════════════════════════════════════════════════════════════════════
  // 3. SettingsPage：识别提示生命周期
  // ══════════════════════════════════════════════════════════════════════
  {
    // 3.1 统一入口内网：识别成功 → 回填 + 提示；onChange 回显保留提示；手输清提示 + 清旧反馈
    const st = makeSettingsState(SetH, FormCore);
    st.entryUrl = '192.168.1.10:18080';
    st.saveMsg = '旧错误';
    st.saveMsgErr = true;
    globalThis.__A8C_DETECT = async () => ({ ok: true, url: LAN, via: 'http' });
    await st.detectEntryField(0, '192.168.1.10:18080');
    t.eq('settings: 入口识别成功 → 回填 + 提示挂槽 + 清旧反馈 + 标脏 + 记期望值', [
      st.entryUrl, st.entryDetectHint, st.entryDetectSlot, st.formDirty, st.saveMsg, st.saveMsgErr,
      st.detectAppliedValue, st.entryDetectHint.startsWith('HINT:http:')
    ], [LAN, `HINT:http:${LAN}`, 0, true, '', false, LAN, true]);
    // 回填触发的 onChange 回显（等值）：提示保留、不重复标脏、不清反馈
    st.saveMsg = 'KEEP';
    st.formDirty = false;
    st.onEntryUrl(LAN);
    t.eq('settings: 入口回填 onChange 回显 → 提示保留、不改值、不标脏、不清反馈', [
      st.entryUrl, st.entryDetectHint, st.entryDetectSlot, st.formDirty, st.saveMsg
    ], [LAN, `HINT:http:${LAN}`, 0, false, 'KEEP']);
    // 重复失焦（值已带协议）：不探测、不清提示（「提示保持」——直到用户手输改值）
    await st.detectEntryField(0, st.entryUrl);
    t.eq('settings: 识别回填后重复失焦（已带协议）→ 提示保持（不清）', [
      st.entryUrl, st.entryDetectHint, st.entryDetectSlot
    ], [LAN, `HINT:http:${LAN}`, 0]);
    // 用户手输：清提示、清旧反馈、标脏
    st.onEntryUrl('http://192.168.1.10:18081');
    t.eq('settings: 入口用户手输 → 改值 + 清提示 + 清旧反馈 + 标脏', [
      st.entryUrl, st.entryDetectHint, st.formDirty, st.saveMsg
    ], ['http://192.168.1.10:18081', '', true, '']);
  }
  {
    // 3.2 统一入口外网：兜底提示显示并保持；手输清；echo 先于状态反映只落值不清提示
    const st = makeSettingsState(SetH, FormCore);
    st.entryUrlWan = 'example.com';
    st.saveMsg = '旧错';
    globalThis.__A8C_DETECT = async () => ({ ok: true, url: 'https://example.com', via: 'fallback-https' });
    await st.detectEntryField(1, 'example.com');
    t.eq('settings: 外网入口兜底识别 → 回填 + 兜底提示（挂外网槽）+ 清旧反馈', [
      st.entryUrlWan, st.entryDetectHint, st.entryDetectSlot, st.saveMsg, st.formDirty
    ], ['https://example.com', 'HINT:fallback-https:https://example.com', 1, '', true]);
    st.onEntryUrlWan('https://example.com');
    t.eq('settings: 外网回填 onChange 回显 → 提示保持', [st.entryUrlWan, st.entryDetectHint, st.entryDetectSlot],
      ['https://example.com', 'HINT:fallback-https:https://example.com', 1]);
    // echo 分支（状态尚未反映）：只落值，不清提示/旧反馈/不标脏
    const st2 = makeSettingsState(SetH, FormCore);
    st2.entryUrl = 'a:1';
    st2.entryDetectHint = 'KEEP';
    st2.entryDetectSlot = 0;
    st2.saveMsg = 'KEEPMSG';
    st2.detectAppliedValue = 'http://a:1';
    st2.editEntryUrl(0, 'http://a:1');
    t.eq('settings: 入口回填回显（echo 分支）→ 落值但不清提示/旧反馈、不标脏', [
      st2.entryUrl, st2.entryDetectHint, st2.entryDetectSlot, st2.saveMsg, st2.formDirty, st2.detectAppliedValue
    ], ['http://a:1', 'KEEP', 0, 'KEEPMSG', false, '']);
    // 程序化回填后（无提示）等值 onChange 不标脏
    const st3 = makeSettingsState(SetH, FormCore);
    st3.entryUrl = LAN;
    st3.entryUrlWan = WAN;
    st3.onEntryUrl(LAN);
    st3.onEntryUrlWan(WAN);
    t.eq('settings: 程序化回填后等值 onChange（入口双槽）→ 不标脏', st3.formDirty, false);
  }
  {
    // 3.3 识别失败：错误提示挂槽、值不变；用户手输清提示
    const st = makeSettingsState(SetH, FormCore);
    st.entryUrlWan = 'ftp://x';
    globalThis.__A8C_DETECT = async () => ({ ok: false, errorCode: 'scheme', url: '', via: 'empty' });
    await st.detectEntryField(1, 'ftp://x');
    t.eq('settings: 入口识别失败 → 错误提示（挂外网槽）、值不变', [
      st.entryUrlWan, st.entryDetectHint, st.entryDetectSlot
    ], ['ftp://x', 'ERR:scheme', 1]);
    st.onEntryUrlWan('http://ok:1');
    t.eq('settings: 失败提示后手输 → 清错误提示', [st.entryDetectHint, st.entryUrlWan], ['', 'http://ok:1']);
  }
  {
    // 3.4 分地址槽：识别回填提示生命周期（真实 setSlotField/detectSlotField）
    const st = makeSettingsState(SetH, FormCore, { entryMode: 'split' });
    st.formSlots[0].url = '192.168.1.10:18080';
    st.saveMsg = '旧错';
    globalThis.__A8C_DETECT = async () => ({ ok: true, url: LAN, via: 'http' });
    await st.detectSlotField(0, '192.168.1.10:18080');
    t.eq('settings: 分地址槽识别成功 → 回填 + 提示 + 清旧反馈 + 标脏', [
      st.formSlots[0].url, st.slotDetectHint, st.slotDetectIndex, st.saveMsg, st.formDirty, st.detectAppliedValue
    ], [LAN, `HINT:http:${LAN}`, 0, '', true, LAN]);
    // 回填 onChange 回显：提示保留、不重复标脏
    st.formDirty = false;
    st.saveMsg = 'KEEP';
    st.setSlotField(0, 'url', LAN);
    t.eq('settings: 分地址槽回填 onChange 回显 → 提示保留、不标脏、不清反馈', [
      st.formSlots[0].url, st.slotDetectHint, st.slotDetectIndex, st.formDirty, st.saveMsg
    ], [LAN, `HINT:http:${LAN}`, 0, false, 'KEEP']);
    // 重复失焦（已带协议）：提示保持（不清）
    await st.detectSlotField(0, st.formSlots[0].url);
    t.eq('settings: 分地址槽识别回填后重复失焦（已带协议）→ 提示保持', [
      st.formSlots[0].url, st.slotDetectHint, st.slotDetectIndex
    ], [LAN, `HINT:http:${LAN}`, 0]);
    // 用户手输：清提示/旧反馈/标脏
    st.setSlotField(0, 'url', 'http://192.168.1.10:18081');
    t.eq('settings: 分地址槽用户手输 → 改值 + 清提示 + 清旧反馈 + 标脏', [
      st.formSlots[0].url, st.slotDetectHint, st.slotDetectIndex, st.saveMsg, st.formDirty
    ], ['http://192.168.1.10:18081', '', -1, '', true]);
    // 失败提示（另一槽）
    st.formSlots[1].url = 'ftp://x';
    globalThis.__A8C_DETECT = async () => ({ ok: false, errorCode: 'scheme', url: '', via: 'empty' });
    await st.detectSlotField(1, 'ftp://x');
    t.eq('settings: 分地址槽识别失败 → 错误提示挂该槽、值不变', [
      st.formSlots[1].url, st.slotDetectHint, st.slotDetectIndex
    ], ['ftp://x', 'ERR:scheme', 1]);
    st.setSlotField(1, 'url', 'http://ok:1');
    t.eq('settings: 分地址槽失败提示后手输 → 清提示', [st.slotDetectHint, st.slotDetectIndex], ['', -1]);
    // 分地址 user/secret 回显不标脏
    st.formDirty = false;
    st.formSlots[0].user = 'gate';
    st.setSlotField(0, 'user', 'gate');
    t.eq('settings: 分地址凭据回显同值 → 不标脏', st.formDirty, false);
    st.setSlotField(0, 'user', 'gate2');
    t.eq('settings: 分地址凭据改值 → 标脏 + 更新', [st.formDirty, st.formSlots[0].user], [true, 'gate2']);
  }

  // ══════════════════════════════════════════════════════════════════════
  // 4. SettingsPage：外部配置变更（clean → 全量回填 / dirty → 不覆盖）
  // ══════════════════════════════════════════════════════════════════════
  {
    const cfg1 = cfgOf({
      configRev: 'r1', entryUrl: LAN, entryUrlWan: '', addressMode: 'auto',
      matrixLan: LAN, controllerLan: LAN, adminUsername: 'higress-admin'
    });
    const cfg2 = cfgOf({
      configRev: 'r2', entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan',
      entryAuthLan: D('basic', 'gate', true), entryAuthWan: D('bearer', '', true),
      matrixLan: LAN, matrixWan: WAN, controllerLan: LAN, controllerWan: WAN,
      adminUsername: 'higress-admin-2'
    });
    const st = makeSettingsState(SetH, FormCore);
    // 初始载入 cfg1
    st.cfg = cfg1;
    st.applyConfigToForm(cfg1);
    st.backfillKey = 'r1';
    t.eq('refresh: 初始回填 cfg1（入口内网、外网空、auto）', [
      st.entryMode, st.entryUrl, st.entryUrlWan, st.addressMode, st.formDirty, st.backfillKey
    ], ['unified', LAN, '', 'auto', false, 'r1']);
    // 初始回填后的 onChange 回显（用户没改）不应把表单弄脏
    st.onEntryUrl(st.entryUrl);
    st.onEntryUrlWan(st.entryUrlWan);
    st.setSlotField(0, 'url', st.formSlots[0].url);
    st.setSlotField(0, 'user', st.formSlots[0].user);
    st.setEntryAuthField(0, 'user', st.entryAuthLan.user);
    st.setEntryAuthField(0, 'secret', '');
    st.pickEntryAuthType(0, st.entryAuthLan.type);
    st.setAuthType(0, st.formSlots[0].type);
    st.onEntryToggle(true);
    t.eq('refresh: 回填后的 onChange 回显（入口/分地址/鉴权/开关）不标脏 → 表单仍干净', [
      st.formDirty, st.entryUrl, st.entryUrlWan, st.entryDetectHint
    ], [false, LAN, '', '']);
    // 外部配置变更（账号中心添加/登录 → CONN_STORE_EVENT → reloadConn(true) → refreshConfig(false)）：
    // 表单干净 → 全量回填（外网槽/鉴权/模式/分地址槽/stored）
    st.cfg = null;
    st.backfillKey = '';
    st.testRes = { old: true };
    globalThis.__A8C_FETCH = () => cfg2;
    await st.refreshConfig();
    t.eq('refresh: 外部变更 + 表单干净 → 全量回填地址字段（外网槽/鉴权/模式/分地址槽；管理账号/凭证字段留在设置页，不在此回填）', [
      st.entryMode, st.entryUrl, st.entryUrlWan, st.addressMode,
      st.entryAuthLan.type, st.entryAuthLan.user, st.entryAuthLan.stored,
      st.entryAuthWan.type, st.entryAuthWan.stored,
      st.formSlots[0].url, st.formSlots[1].url, st.validateShown,
      st.backfillKey, st.formDirty, st.cfg.configRev
    ], ['unified', LAN, WAN, 'wan', 'basic', 'gate', true, 'bearer', true,
      LAN, WAN, false, 'r2', false, 'r2']);
    // 回填后的 onChange 回显仍不标脏（下一次外部变更还能回填）
    st.onEntryUrl(st.entryUrl);
    st.onEntryUrlWan(st.entryUrlWan);
    st.setSlotField(0, 'url', st.formSlots[0].url);
    st.setSlotField(1, 'url', st.formSlots[1].url);
    st.setEntryAuthField(0, 'user', st.entryAuthLan.user);
    st.pickEntryAuthType(0, st.entryAuthLan.type);
    t.eq('refresh: 外部回填后 onChange 回显（入口双槽/分地址槽/鉴权）不标脏', st.formDirty, false);

    // dirty → 外部变更不覆盖用户输入（只同步 stored 标记），backfillKey 不推进
    st.onEntryUrl('http://user-edit:18080');
    t.eq('refresh: 用户改入口 → 表单脏', [st.formDirty, st.entryUrl], [true, 'http://user-edit:18080']);
    const cfg3 = cfgOf({
      configRev: 'r3', entryUrl: LAN, entryUrlWan: 'https://new.example.com', addressMode: 'lan',
      entryAuthLan: D('basic', 'gate', true), entryAuthWan: D('bearer', '', true),
      matrixLan: LAN, matrixWan: 'https://new.example.com', controllerLan: LAN, controllerWan: 'https://new.example.com'
    });
    st.cfg = null;
    st.backfillKey = '';
    globalThis.__A8C_FETCH = () => cfg3;
    await st.refreshConfig();
    t.eq('refresh: 外部变更 + 表单脏 → 不抹用户输入（外网/模式/入口保持旧值；stored 标记同步；backfillKey 不推进）', [
      st.entryUrl, st.entryUrlWan, st.addressMode, st.formDirty, st.backfillKey, st.cfg.configRev
    ], ['http://user-edit:18080', WAN, 'wan', true, '', 'r3']);
    // rev 未变（同一磁盘态）→ 即便表单干净只同步 stored，不覆盖
    st.formDirty = false;
    st.entryUrl = 'http://kept:1';
    st.backfillKey = 'r3';
    globalThis.__A8C_FETCH = () => cfg3;
    await st.refreshConfig();
    t.eq('refresh: rev 未变（同一配置）→ 只同步 stored，不覆盖表单值', [
      st.entryUrl, st.backfillKey, st.formDirty
    ], ['http://kept:1', 'r3', false]);
    // 页面自身显式动作（forceBackfill=true，如保存后回读/409 取消/重试）：磁盘 rev 已变（写盘）
    // 时即便表单脏也全量回填到新磁盘态；清脏；backfillKey 推进
    const cfg4 = cfgOf({
      configRev: 'r4', entryUrl: LAN, entryUrlWan: 'https://new.example.com', addressMode: 'lan',
      entryAuthLan: D('basic', 'gate', true), entryAuthWan: D('bearer', '', true),
      matrixLan: LAN, matrixWan: 'https://new.example.com', controllerLan: LAN, controllerWan: 'https://new.example.com'
    });
    st.backfillKey = 'r3';
    st.formDirty = true;
    st.entryUrl = 'http://dirty:1';
    globalThis.__A8C_FETCH = () => cfg4;
    await st.refreshConfig(true);
    t.eq('refresh: forceBackfill（页面动作，磁盘 rev 变）→ 脏表单也回填到新磁盘态；清脏；backfillKey 推进', [
      st.entryUrl, st.entryUrlWan, st.addressMode, st.formDirty, st.backfillKey
    ], [LAN, 'https://new.example.com', 'lan', false, 'r4']);
    // rev 未变时仍只同步 stored（不回填；页面动作的正常路径是写盘后 rev 变）——防误覆盖
    st.backfillKey = 'r4';
    st.formDirty = true;
    st.entryUrl = 'http://keep-dirty:1';
    globalThis.__A8C_FETCH = () => cfg4;
    await st.refreshConfig(true);
    t.eq('refresh: rev 未变 + 脏表单（即使 force）→ 仍只同步 stored、不回填（rev 判据优先）', [
      st.entryUrl, st.backfillKey, st.formDirty
    ], ['http://keep-dirty:1', 'r4', true]);
  }
  {
    // 4.2 saveGate / saving / initialLoad 任一为真 → 外部事件不覆盖（防保存中被外部回填抢跑）
    const cfg1 = cfgOf({ configRev: 'r1', entryUrl: LAN });
    const cfg2 = cfgOf({ configRev: 'r2', entryUrl: LAN, entryUrlWan: WAN, addressMode: 'wan' });
    for (const [flag, expectWhy] of [['saveGate', '保存闸内'], ['saving', '保存中'], ['initialLoad', '初始加载中']]) {
      const st = makeSettingsState(SetH, FormCore);
      st.cfg = cfg1;
      st.applyConfigToForm(cfg1);
      st.backfillKey = 'r1';
      st[flag] = true;
      st.cfg = null;
      st.backfillKey = '';
      globalThis.__A8C_FETCH = () => cfg2;
      await st.refreshConfig();
      const blocked = st.entryUrlWan === '' && st.backfillKey === '' && st.cfg.configRev === 'r2';
      st[flag] = false;
      // 解除后再次外部事件（表单仍干净）→ 正常回填
      st.cfg = null;
      st.backfillKey = '';
      await st.refreshConfig();
      const applied = st.entryUrlWan === WAN && st.backfillKey === 'r2';
      t.eq(`refresh: ${expectWhy}（${flag}=true）→ 外部事件不回填；解除后干净事件正常回填`, [blocked, applied], [true, true]);
    }
  }
  {
    // 4.3 分地址形态外部回填 + 回填回显不标脏
    const cfgSplit = cfgOf({
      configRev: 's1', entryUrl: '', entryUrlWan: '', addressMode: 'lan',
      matrixLan: 'http://mx.lan:8008', matrixWan: 'http://mx.wan:8008',
      controllerLan: 'http://ctl.lan:18080', controllerWan: 'http://ctl.wan:18080'
    });
    const cfgSplit2 = cfgOf({
      configRev: 's2', entryUrl: '', entryUrlWan: '', addressMode: 'wan',
      matrixLan: 'http://mx.lan2:8008', matrixWan: 'http://mx.wan2:8008',
      controllerLan: 'http://ctl.lan2:18080', controllerWan: 'http://ctl.wan2:18080'
    });
    const st = makeSettingsState(SetH, FormCore);
    st.cfg = cfgSplit;
    st.applyConfigToForm(cfgSplit);
    st.backfillKey = 's1';
    t.eq('refresh: 分地址形态回填（entryMode=split；Matrix/Controller 四槽；entry 空）', [
      st.entryMode, st.entryUrl, st.entryUrlWan, st.formSlots[0].url, st.formSlots[1].url,
      st.formSlots[2].url, st.formSlots[3].url
    ], ['split', '', '', 'http://mx.lan:8008', 'http://mx.wan:8008', 'http://ctl.lan:18080', 'http://ctl.wan:18080']);
    st.setSlotField(0, 'url', st.formSlots[0].url);
    st.setSlotField(1, 'url', st.formSlots[1].url);
    st.setSlotField(2, 'url', st.formSlots[2].url);
    st.setEntryAuthField(0, 'user', '');
    t.eq('refresh: 分地址回填后 onChange 回显不标脏', st.formDirty, false);
    st.cfg = null;
    st.backfillKey = '';
    globalThis.__A8C_FETCH = () => cfgSplit2;
    await st.refreshConfig();
    t.eq('refresh: 分地址 + 表单干净外部变更 → 四槽/模式全量回填', [
      st.formSlots[0].url, st.formSlots[1].url, st.formSlots[2].url, st.formSlots[3].url,
      st.addressMode, st.backfillKey, st.formDirty
    ], ['http://mx.lan2:8008', 'http://mx.wan2:8008', 'http://ctl.lan2:18080', 'http://ctl.wan2:18080',
      'wan', 's2', false]);
  }

  // ══════════════════════════════════════════════════════════════════════
  // 5. AccountCenterPage（地址表单宿主整页）：切模式/填法/鉴权/编辑清保存类旧反馈；同值/同类型不清
  //    语义变更：连通性测试/登录/验证反馈字段随登录/token/管理员段一并迁到本页（SettingsPage 瘦身为壳），
  //    clearAddressFeedback 现清全部 10 个反馈字段（saveMsg/saveMsgErr + testRes/testErr + loginMsg/loginMsgErr
  //    + tokenVerifyRes/tokenVerifyErr + adminVerifyRes/adminVerifyErr）。
  // ══════════════════════════════════════════════════════════════════════
  {
    const st0 = makeSettingsState(SetH, FormCore);
    const armFeedback = (st) => {
      st.saveMsg = 'SAVE-ERR';
      st.saveMsgErr = true;
      st.testRes = { rows: [] };
      st.testErr = 'TEST-ERR';
      st.loginMsg = '固定外网失败：失败不自动切换';
      st.loginMsgErr = true;
      st.tokenVerifyRes = { ok: false };
      st.tokenVerifyErr = 'TOKEN-ERR';
      st.adminVerifyRes = { ok: false };
      st.adminVerifyErr = 'ADMIN-ERR';
    };
    const feedbackOf = (st) => [st.saveMsg, st.saveMsgErr, st.testRes, st.testErr, st.loginMsg, st.loginMsgErr,
      st.tokenVerifyRes, st.tokenVerifyErr, st.adminVerifyRes, st.adminVerifyErr];

    // 5.1 鉴权类型切换：同类型不清；换类型清凭据 + 清旧反馈
    armFeedback(st0);
    st0.entryAuthLan.type = 'basic';
    st0.entryAuthLan.user = 'gate';
    st0.entryAuthLan.secret = 'pw';
    st0.pickEntryAuthType(0, 'basic');
    t.eq('settings: 重选同鉴权类型 → 凭据与旧反馈均保留', [
      st0.entryAuthLan.type, st0.entryAuthLan.user, st0.entryAuthLan.secret, st0.loginMsg, st0.saveMsg
    ], ['basic', 'gate', 'pw', '固定外网失败：失败不自动切换', 'SAVE-ERR']);
    st0.pickEntryAuthType(0, 'bearer');
    t.eq('settings: 切鉴权类型 → 清该槽凭据/stored + 清全部旧反馈（保存/测试/登录/验证）+ 标脏（反馈字段同在整页）', [
      st0.entryAuthLan.type, st0.entryAuthLan.user, st0.entryAuthLan.secret, st0.entryAuthLan.stored,
      ...feedbackOf(st0), st0.formDirty
    ], ['bearer', '', '', false,
      '', false, null, '', '', false, null, '', null, '', true]);

    // 5.2 鉴权字段：回显同值不清；改值清旧反馈
    const st1 = makeSettingsState(SetH, FormCore);
    armFeedback(st1);
    st1.entryAuthLan.type = 'basic';
    st1.entryAuthLan.user = 'gate';
    st1.setEntryAuthField(0, 'user', 'gate');
    t.eq('settings: 鉴权用户名回显同值 → 不标脏、不清旧反馈', [st1.entryAuthLan.user, st1.loginMsg, st1.saveMsg], ['gate', '固定外网失败：失败不自动切换', 'SAVE-ERR']);
    st1.setEntryAuthField(0, 'user', 'gate2');
    t.eq('settings: 鉴权用户名改值 → 清全部旧反馈（保存/登录）+ 标脏（反馈字段同在整页）', [st1.entryAuthLan.user, st1.loginMsg, st1.saveMsg, st1.formDirty], ['gate2', '', '', true]);
    armFeedback(st1);
    st1.setEntryAuthField(0, 'secret', '');
    t.eq('settings: 鉴权密码回显空值 → 不清旧反馈', st1.saveMsg, 'SAVE-ERR');
    st1.setEntryAuthField(0, 'secret', 'pw');
    t.eq('settings: 鉴权密码输入 → 清旧反馈 + 标脏', [st1.saveMsg, st1.entryAuthLan.secret, st1.formDirty], ['', 'pw', true]);

    // 5.3 分地址鉴权类型切换：同类型不清；换类型清 + 清旧反馈
    const st2 = makeSettingsState(SetH, FormCore);
    armFeedback(st2);
    st2.formSlots[0].type = 'basic';
    st2.formSlots[0].user = 'u';
    st2.formSlots[0].secret = 'p';
    st2.setAuthType(0, 'basic');
    t.eq('settings: 分地址重选同鉴权类型 → 凭据/旧反馈保留', [st2.formSlots[0].user, st2.formSlots[0].secret, st2.saveMsg],
      ['u', 'p', 'SAVE-ERR']);
    st2.setAuthType(0, 'bearer');
    t.eq('settings: 分地址切鉴权类型 → 清凭据/stored + 清全部旧反馈（保存/登录）+ 标脏（反馈字段同在整页）', [
      st2.formSlots[0].type, st2.formSlots[0].user, st2.formSlots[0].secret, st2.formSlots[0].stored,
      st2.saveMsg, st2.loginMsg, st2.formDirty
    ], ['bearer', '', '', false, '', '', true]);

    // 5.4 统一入口开关（填法切换）：清提示/行内校验/旧反馈；重选同档不清
    const st3 = makeSettingsState(SetH, FormCore);
    st3.entryMode = 'unified';
    st3.entryDetectHint = 'HINT';
    st3.entryDetectSlot = 0;
    st3.slotDetectHint = 'SH';
    st3.slotDetectIndex = 0;
    st3.validateShown = true;
    st3.entryUrl = LAN;
    st3.entryUrlWan = WAN;
    armFeedback(st3);
    st3.onEntryToggle(true);
    t.eq('settings: 重选同入口填法 → 完全 no-op（提示/反馈/校验展示保留）', [
      st3.entryMode, st3.entryDetectHint, st3.validateShown, st3.loginMsg, st3.formDirty
    ], ['unified', 'HINT', true, '固定外网失败：失败不自动切换', false]);
    st3.onEntryToggle(false);
    t.eq('settings: 切分地址填法 → 清识别提示/行内校验展示/全部旧反馈 + 标脏；地址值保留（反馈字段同在整页）', [
      st3.entryMode, st3.entryDetectHint, st3.slotDetectHint, st3.slotDetectIndex,
      st3.validateShown, ...feedbackOf(st3), st3.entryUrl, st3.entryUrlWan, st3.formDirty
    ], ['split', '', '', -1, false,
      '', false, null, '', '', false, null, '', null, '', LAN, WAN, true]);

    // 5.5 地址模式切换（doQuickAddressMode）：成功清旧登录/校验/测试反馈；同模式不清；失败保留错误
    const st4 = makeSettingsState(SetH, FormCore);
    st4.addressMode = 'auto';
    st4.conn = { matrix: { userId: '@u:ex', accessToken: 'tok', deviceId: 'd' } };
    st4.cfg = cfgOf({ configRev: 'r1', entryUrl: LAN });
    armFeedback(st4);
    await st4.doQuickAddressMode('wan');
    t.eq('settings: 切地址模式（auto→wan）成功 → 清全部旧反馈 + 落模式 + 松开保存闸（反馈字段同在整页）', [
      st4.addressMode, st4.putCalls.length, JSON.stringify(st4.putCalls[0].body), st4.putCalls[0].force,
      ...feedbackOf(st4), st4.saveGate, st4.saving
    ], ['wan', 1, '{"address_mode":"wan"}', false,
      '', false, null, '', '', false, null, '', null, '', false, false]);
    st4.loginMsg = 'KEEP';
    st4.testRes = { keep: true };
    await st4.doQuickAddressMode('wan');
    t.eq('settings: 同模式再点 → 不写盘、不清旧反馈', [
      st4.putCalls.length, st4.loginMsg, st4.testRes === null
    ], [1, 'KEEP', false]);
    // 失败路径：putConfig 落 saveMsg 且 ok=false → 不改模式、保留错误、松闸
    st4.putConfig = async (body, force) => {
      st4.putCalls.push({ body, force });
      st4.saveMsg = 'PUT-FAIL';
      st4.saveMsgErr = true;
      return { ok: false, credentialCheck: null };
    };
    await st4.doQuickAddressMode('lan');
    t.eq('settings: 切地址模式写盘失败 → 模式不变、保留错误信息、松开保存闸', [
      st4.addressMode, st4.saveMsg, st4.saveMsgErr, st4.saveGate, st4.saving
    ], ['wan', 'PUT-FAIL', true, false, false]);

    // 5.6 编辑 URL / 增删凭据字段：清旧反馈（用户改值）；回显同值不清
    const st5 = makeSettingsState(SetH, FormCore);
    armFeedback(st5);
    st5.entryUrl = LAN;
    st5.onEntryUrl(LAN);
    t.eq('settings: 入口 URL 回显同值 → 不清旧反馈', st5.loginMsg, '固定外网失败：失败不自动切换');
    st5.onEntryUrl('http://other:1');
    t.eq('settings: 入口 URL 改值 → 清全部旧反馈（保存/登录）+ 标脏（反馈字段同在整页）', [st5.saveMsg, st5.loginMsg, st5.formDirty], ['', '', true]);
    armFeedback(st5);
    st5.formSlots[0].url = LAN;
    st5.setSlotField(0, 'url', LAN);
    t.eq('settings: 分地址 URL 回显同值 → 不清旧反馈', st5.saveMsg, 'SAVE-ERR');
    st5.setSlotField(0, 'url', 'http://other:1');
    t.eq('settings: 分地址 URL 改值 → 清全部旧反馈（保存/登录）+ 标脏（反馈字段同在整页）', [st5.saveMsg, st5.loginMsg], ['', '']);
  }

  // ══════════════════════════════════════════════════════════════════════
  // 6. 源码接线 / 结构 / i18n
  // ══════════════════════════════════════════════════════════════════════
  const spSrc = src('pages/SettingsPage.ets');
  const acctPageSrc = src('pages/AccountCenterPage.ets'); // 地址表单宿主整页
  const acSrc = src('pages/AccountAddPage.ets');   // 添加账号接线断言改指独立整页
  const coreSrc = src('services/settings/addressFormCore.ets');
  const entrySecSrc = src('components/settings/SettingsAddressSections.ets');
  const slotViewSrc = src('components/settings/AddrSlotView.ets');

  t.hasAll('接线: addressFormCore 纯模块（零 UI/i18n/IO 依赖）', coreSrc, [
    "export const ADDR_CHANGE_NONE: string = 'none';", "export const ADDR_CHANGE_ECHO: string = 'echo';",
    "export const ADDR_CHANGE_USER: string = 'user';",
    'export function addressChangeKind(', 'export function shouldApplyExternalConfig(',
    'return !formDirty && !saveGate && !saving && !initialLoad;', 'if (forceBackfill) {'
  ]);
  t.ok('接线: addressFormCore 不依赖 ArkUI/i18n/IO（无 import/资源/日志/网络）',
    !/^import /m.test(coreSrc) && !/\$r\(|hilog|http\.|preferences|@Component|@State/.test(coreSrc));
  t.hasAll('接线: AccountCenterPage（地址表单宿主）使用 addressFormCore（回填判定 + 变更分类守卫）', acctPageSrc, [
    "from '../services/settings/addressFormCore'", 'addressChangeKind', 'ADDR_CHANGE_NONE', 'ADDR_CHANGE_ECHO',
    'shouldApplyExternalConfig(forceBackfill, this.formDirty, this.saveGate,',
    'this.saving, this.initialLoad)', 'private detectAppliedValue: string = \'\'',
    'private editEntryUrl(slot: number, v: string): void', 'private onEntryUrl(v: string): void',
    'private onEntryUrlWan(v: string): void', 'private onEntryToggle(on: boolean): void',
    'private clearAddressFeedback(): void', 'this.detectAppliedValue = r.url;',
    'this.clearAddressFeedback();', 'this.detectAppliedValue = \'\''
  ]);
  t.hasAll('接线: AccountCenterPage 外部回填/清错路径（refreshConfig/门控/模式/提示/守卫）', acctPageSrc, [
    'shouldApplyExternalConfig(forceBackfill', 'this.applyConfigToForm(c);', 'this.syncStoredFlags(c);',
    '// 清地址相关旧反馈', 'this.addressMode = v;', 'this.clearAddressFeedback();',
    'this.detectAppliedValue = r.url;', 'this.entryDetectHint = addrDetectHintText(r);',
    'this.slotDetectHint = addrDetectHintText(r);', 'this.detectAppliedValue = \'\';',
    'addressChangeKind(cur, v, this.detectAppliedValue)', 'const cur: string = slot === 0 ? this.entryUrl : this.entryUrlWan;',
    'if (value === curVal) {', 'if (this.entryMode === next) {', 'if (this.entryMode === next) {'
  ]);
  t.hasAll('接线: 页面 builder 回调改走方法（地址表单 + 登录/凭证回显校验全部 → AccountCenterPage 整页；SettingsPage 瘦身为壳）', spSrc + '\n' + acctPageSrc, [
    'this.onEntryToggle(on);', 'this.onEntryUrl(v);', 'this.onEntryUrlWan(v);',
    'this.pickEntryAuthType(0, type);', 'this.setEntryAuthField(0, \'user\', v);',
    'this.setSlotField(index, field, value);', 'this.setAuthType(index, type);',
    'this.doQuickAddressMode(v);', 'if (v === this.loginUser) {', 'if (v === this.loginPass) {',
    'if (v === this.ctrlToken) {', 'if (v === this.adminUser) {', 'if (v === this.adminPass) {'
  ]);
  t.ok('接线: builder 无旧内联回调（entryUrl/entryUrlWan 直接赋值 + 清提示 + markDirty；宿主 = AccountCenterPage）',
    !acctPageSrc.includes("this.entryUrl = v;\n                    this.entryDetectHint = '';") &&
    !acctPageSrc.includes("this.entryMode = on ? 'unified' : 'split';") &&
    !acctPageSrc.includes("this.entryUrlWan = v;\n                    this.entryDetectHint = '';"));
  t.hasAll('接线: AccountAddPage 使用 addressFormCore（识别回填守卫 + 模式/填法/鉴权/账号清错；自 AccountCenter 迁独立整页，import 深度 +1）', acSrc, [
    "from '../services/settings/addressFormCore'", 'addressChangeKind', 'ADDR_CHANGE_NONE', 'ADDR_CHANGE_ECHO',
    'private detectAppliedValue: string = \'\'', 'private pickAddMode(mode: string): void',
    'private setAddFillMode(mode: string): void', 'private setAddUser(v: string): void',
    'private setAddPass(v: string): void', 'this.detectAppliedValue = r.url;',
    'this.addErr = \'\';', 'this.detectAppliedValue = \'\';', 'if (this.addSlots[idx].type === type) {'
  ]);
  t.hasAll('接线: AccountAddPage builder 回调改走方法（旧内联模式/填法切换已移除）', acSrc, [
    'this.pickAddMode(\'auto\');', 'this.pickAddMode(\'lan\');', 'this.pickAddMode(\'wan\');',
    'this.setAddFillMode(ACC_FILL_UNIFIED);', 'this.setAddFillMode(ACC_FILL_SPLIT);',
    'this.setAddUser(v);', 'this.setAddPass(v);'
  ]);
  t.ok('接线: AccountCenter 无旧内联模式/填法清错代码',
    !acSrc.includes("this.addMode = 'auto';\n            }") &&
    !acSrc.includes("this.addFillMode = ACC_FILL_SPLIT;\n              this.addAddrHint = '';"));
  t.ok('接线: 识别回填后提示赋值在回填之后（不立即被清）',
    acSrc.indexOf('this.detectAppliedValue = r.url;') > 0 &&
    acSrc.indexOf('this.addAddrHint = addrDetectHintText(r);') > acSrc.indexOf('this.setAddFieldValue(field, r.url);') &&
    acctPageSrc.indexOf('this.entryDetectHint = addrDetectHintText(r);') > acctPageSrc.indexOf('this.entryUrl = r.url;') &&
    acctPageSrc.indexOf('this.slotDetectHint = addrDetectHintText(r);') > acctPageSrc.indexOf('s.url = r.url;'));
  t.ok('接线: 回填/回显不清提示逻辑：echo/none 分支不触碰 hint/stored',
    /if \(kind === ADDR_CHANGE_NONE\) \{\s*return;\s*\}/.test(acSrc) &&
    /if \(kind === ADDR_CHANGE_ECHO\) \{[\s\S]*?return;\s*\}/.test(acSrc) &&
    /if \(kind === ADDR_CHANGE_NONE\) \{\s*return;\s*\}/.test(acctPageSrc) &&
    /if \(kind === ADDR_CHANGE_ECHO\) \{[\s\S]*?return;\s*\}/.test(acctPageSrc));
  t.ok('接线: SettingsAddressSections/AddrSlotView 未改协议（仍 @Prop + 回调；无新状态/Emitter）',
    !/CONN_STORE_EVENT|emitter\./.test(entrySecSrc) && !/applyingDetect|detectApplied/.test(slotViewSrc) &&
    entrySecSrc.includes('@Prop entryDetectHint') && slotViewSrc.includes('onUrlBlur'));
  t.ok('接线: 地址表单宿主未引入保存覆盖风险（= AccountCenterPage；外部回填只在 clean 或显式 force；applyConfigToForm 不改 cfg/saveGate）',
    /shouldApplyExternalConfig\(forceBackfill, this\.formDirty, this\.saveGate/.test(acctPageSrc) &&
    /private async refreshConfig\(forceBackfill: boolean = false\)/.test(acctPageSrc));
  // 配置备份域自 AccountCenterPage 迁 AccountAddPage
  // 持久门密码退役 → 导出改为每次导出自设密码的 v4 自包含信封；
  //   AccountAddPage 备份域删门密码镜像（gatePwSet/gatePwLegacy/gatePwGate/refreshGateStatus/
  //   openGatePwSheet/closeGatePwDialog/confirmDialog/gatePwSheetBuilder），导入对话框恒渲染密码输入框
  const acctNoComments = maskComments(acctPageSrc); // 注释屏蔽后的代码：AccountCenterPage 备份域符号缺席检查
  const addNoComments = maskComments(acSrc);        // AccountAddPage 门密码符号缺席检查（注释屏蔽）
  t.hasAll('接线: AccountAddPage 宿主配置备份域（三态 conn/cfg + 导入对话框 + 编排方法 + 渲染；门密码镜像已删；importing busy 镜像 @State 已删）', acSrc, [
    '@State conn: AtConnection | null = null;', '@State connReadErr: string = \'\'',
    '@State cfg: AtWorkbenchConfig | null = null;',
    "new SheetGate('accountadd.import')",
    'private importGate: SheetGate',
    'private formConn(): AtConnection', 'private async reloadConn(reset: boolean): Promise<void>',
    'private openImportSheet(): void',
    'private closeImportDialog(): void', 'private async afterImportApplied(): Promise<void>',
    'private applyImportedCfgToForm(c: AtWorkbenchConfig): void', 'private clearAddFeedback(): void',
    'importSheetBuilder()',
    'emitter.on(CONN_STORE_EVENT, this.storeListener);', 'emitter.off(CONN_STORE_EVENT, this.storeListener);',
    'this.formConn()', 'this.applyImportedCfgToForm(this.cfg);',
    'SettingsImportEntry({', 'SettingsReadFailCard({', 'SettingsHealthBanner({',
    'onOpenImport: (): void => {',
    'connOf: (): AtConnection => this.formConn(),',
    'onImported: (): Promise<void> => this.afterImportApplied()'
  ]);
  t.ok('接线: AccountAddPage 门密码符号缺席（v4 导出密码每次导出时输入、不落盘、无镜像状态）',
    !addNoComments.includes('gatePwSet') && !addNoComments.includes('gatePwLegacy') &&
    !addNoComments.includes('gatePwGate') && !addNoComments.includes('refreshGateStatus') &&
    !addNoComments.includes('openGatePwSheet') && !addNoComments.includes('closeGatePwDialog') &&
    !addNoComments.includes('confirmDialog') && !addNoComments.includes('gatePwSheetBuilder'));
  // 导出/导入域拆分——导入入口归「添加账号与服务器」页（表单之前），
  // 导出域（SettingsExportSection）回迁「账号与服务器」页（保存钮之后）
  t.ok('接线: AccountCenterPage 导入域符号缺席（maskComments 口径 = 注释屏蔽后的代码；口径含 SettingsImportEntry/at_settings_import_btn）',
    !acctNoComments.includes('gatePwSet') && !acctNoComments.includes('openImportSheet') &&
    !acctNoComments.includes('SettingsBackupSection') && !acctNoComments.includes('afterImportApplied') &&
    !acctNoComments.includes('refreshGateStatus') && !acctNoComments.includes('SettingsReadFailCard') &&
    !acctNoComments.includes('SettingsHealthBanner') &&
    !acctNoComments.includes('SettingsImportEntry') &&
    !acctNoComments.includes('at_settings_import_btn'));
  t.ok('接线: AccountCenterPage 宿主导出域 = SettingsExportSection（渲染于保存钮之后；connOf = 本页已保存 conn 口径 formConn()）',
    acctPageSrc.includes('SettingsExportSection({') &&
    acctPageSrc.includes('connOf: (): AtConnection => this.formConn()'));
  // 切换账号对话框 AccountRow 行尾 trash 图标钮（40×40 透明灰图标，可发现性差）
  // →「移除账号」文本钮（中性色触发钮；非当前行才渲染；行内二次确认 confirmStrip 红钮不变）
  t.ok('接线: AccountCenter 行尾「移除账号」文本钮（非当前行条件 !this.current && !this.busy；复用键 at_accounts_remove；二次确认条 at_accounts_remove_confirm 不变）',
    src('components/account/AccountCenter.ets').includes('if (!this.current && !this.busy)') &&
    src('components/account/AccountCenter.ets').includes("Text(t($r('app.string.at_accounts_remove')))") &&
    src('components/account/AccountCenter.ets').includes('this.removeOnClick();') &&
    src('components/account/AccountCenter.ets').includes("tf($r('app.string.at_accounts_remove_confirm'), this.label)"));
  t.ok('接线: SettingsPage 指针行推 \'accountadd\'（openAddAccountPage）；AccountCenterPage 简卡 + 指针行推 \'accountadd\'',
    spSrc.includes('openAddAccountPage()') && spSrc.includes("pushRoute(this.stack, 'accountadd', p);") &&
    acctPageSrc.includes("pushRoute(this.stack, 'accountadd', p);") &&
    acctPageSrc.includes('at_settings_read_fail_go_accounts'));
  // i18n：本套件不新增/不删键（base/en 键集一致）
  const baseRaw = JSON.parse(readFileSync(join(ETS, '..', 'resources/base/element/string.json'), 'utf8')).string;
  const enRaw = JSON.parse(readFileSync(join(ETS, '..', 'resources/en/element/string.json'), 'utf8')).string;
  t.eq('i18n: 键数 base=en=3508（终态）', [baseRaw.length, enRaw.length], [3508, 3508]);
  t.eq('i18n: base/en 键集完全一致',
    JSON.stringify(baseRaw.map((s) => s.name).sort()) === JSON.stringify(enRaw.map((s) => s.name).sort()), true);
}
