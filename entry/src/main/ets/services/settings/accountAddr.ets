/*
 * 添加账号 · 地址配置纯逻辑（统一地址也分内网和外网地址，固定内网/固定外网/自动
 * 模式全保留；每入口带地址鉴权）。
 *
 * 承载：添加账号表单的地址填法两档 + 地址模式 + 每地址鉴权，以及它们的归一/校验/预填：
 *   - 统一入口（默认）：内网入口 + 外网入口（entry_url / entry_url_wan，各可空、至少一个非空），
 *     每个入口各带地址鉴权（none 服务自身认证 / basic 用户名+密码 / bearer API Key）；
 *   - 分地址（高级）：Controller 内网/外网 + Matrix 内网/外网（[内网, 外网] 槽保序，空槽保留），
 *     每槽各带地址鉴权；
 *   - 地址模式：auto（自动，默认）/ lan（固定内网）/ wan（固定外网）——只影响选路，不影响 scope；
 *     地址鉴权同样不影响 scope（scope 只由地址集 + 账号决定）。
 * 地址校验复用设置页同一套 `components/settings/AddrValidation`（addressProblem 地址结构 +
 * authProblem 凭据规则：Basic 需用户名+密码、Bearer 需 token、凭据无地址报错；`***` 占位由
 * 服务端/表单 stored 标记承接）。与现有 `addressProblem` 允许无协议的口径兼容：本模块不补协议
 * （补协议由 services/local/config/AddressDetect 的 http(s) 自动识别在输入/提交前完成）。
 *
 * 零 ArkUI / 零 i18n：返回错误码，由 AccountCenter 映射 base/en 文案；AccountStore 只做
 * 防御性校验（非 UI 调用）并按错误码给中文兜底错误。
 */
import {
  AtAddress,
  AtConnection,
  normalizeAddressMode,
  normalizeEntryUrl
} from '../ConnectionStore';
import {
  ADDR_ERR_BASIC_PASS,
  ADDR_ERR_BASIC_USER,
  ADDR_ERR_BASIC_USER_CHANGED,
  ADDR_ERR_BEARER_TOKEN,
  ADDR_ERR_CREDS_NO_URL,
  ADDR_ERR_HOST,
  ADDR_ERR_PORT,
  ADDR_ERR_SCHEME,
  ADDR_ERR_SPACE,
  ADDR_ERR_USERINFO,
  ADDR_OK,
  SlotInput,
  addressProblem,
  authProblem
} from '../../components/settings/AddrValidation';

// 地址填法：默认统一入口；分地址（高级）= 旧四族双槽里的 Controller / Matrix 两族
export const ACC_FILL_UNIFIED: string = 'unified';
export const ACC_FILL_SPLIT: string = 'split';

// 校验错误码（'' = 通过）
export const ACC_ERR_NO_ENTRY: string = 'no-entry';     // 统一入口：内网/外网都空
export const ACC_ERR_NO_MATRIX: string = 'no-matrix';   // 分地址：Matrix 内网/外网都空（登录与同步依赖）

// 地址字段标识（错误码 `<field>|<AddrValidation code>` 的 field 段；AccountCenter 映射文案）
export const ACC_FIELD_ENTRY_LAN: string = 'entry-lan';
export const ACC_FIELD_ENTRY_WAN: string = 'entry-wan';
export const ACC_FIELD_CTRL_LAN: string = 'controller-lan';
export const ACC_FIELD_CTRL_WAN: string = 'controller-wan';
export const ACC_FIELD_MATRIX_LAN: string = 'matrix-lan';
export const ACC_FIELD_MATRIX_WAN: string = 'matrix-wan';

// 唯一入口/分地址的字段检查顺序（统一入口先内网后外网；分地址先 Matrix 后 Controller）
const UNIFIED_FIELDS: string[] = [ACC_FIELD_ENTRY_LAN, ACC_FIELD_ENTRY_WAN];
const SPLIT_FIELDS: string[] = [ACC_FIELD_MATRIX_LAN, ACC_FIELD_MATRIX_WAN, ACC_FIELD_CTRL_LAN, ACC_FIELD_CTRL_WAN];

// 单槽地址鉴权入参：none | basic（username+secret）| bearer（secret=API Key）；
// stored/storedUser = 同 server 添加时沿用当前连接同槽已存凭据的标记（secret 留空时用）。
export interface AccountAddrAuthInput {
  type: string;
  username: string;
  secret: string;
  stored: boolean;
  storedUser: string;
}

export function emptyAccountAddrAuthInput(): AccountAddrAuthInput {
  const out: AccountAddrAuthInput = { type: 'none', username: '', secret: '', stored: false, storedUser: '' };
  return out;
}

// 添加账号地址配置入参（统一入口 + 分地址两档字段同表提交，按 fillMode 取用；auth 字段可选，
// 缺省 = 服务自身认证 —— 保持调用方/测试字面量兼容）。
export interface AccountAddressInput {
  fillMode: string;       // unified | split
  entryUrlLan: string;    // 统一入口 · 内网入口
  entryUrlWan: string;    // 统一入口 · 外网入口
  addressMode: string;    // auto | lan | wan
  controllerLan: string;  // 分地址（高级）· Controller 内网
  controllerWan: string;  // 分地址（高级）· Controller 外网
  matrixLan: string;      // 分地址（高级）· Matrix 内网
  matrixWan: string;      // 分地址（高级）· Matrix 外网
  entryAuthLan?: AccountAddrAuthInput;
  entryAuthWan?: AccountAddrAuthInput;
  controllerAuthLan?: AccountAddrAuthInput;
  controllerAuthWan?: AccountAddrAuthInput;
  matrixAuthLan?: AccountAddrAuthInput;
  matrixAuthWan?: AccountAddrAuthInput;
}

export function emptyAccountAddressInput(): AccountAddressInput {
  const out: AccountAddressInput = {
    fillMode: ACC_FILL_UNIFIED,
    entryUrlLan: '',
    entryUrlWan: '',
    addressMode: 'auto',
    controllerLan: '',
    controllerWan: '',
    matrixLan: '',
    matrixWan: ''
  };
  return out;
}

// 鉴权入参归一（type 白名单 none/basic/bearer；basic 保留用户名；bearer/none 用户名空；
// 密码/token 去首尾空白——与 AddrValidation/buildEntry 的 trim 口径一致；stored 仅 basic/bearer 有效）
function normAuthInput(a: AccountAddrAuthInput | undefined | null): AccountAddrAuthInput {
  const out: AccountAddrAuthInput = emptyAccountAddrAuthInput();
  if (a === undefined || a === null) {
    return out;
  }
  const type: string = (a.type === 'basic' || a.type === 'bearer') ? a.type : 'none';
  out.type = type;
  if (type === 'none') {
    return out;
  }
  out.username = type === 'basic' ? a.username.trim() : '';
  out.secret = a.secret.trim();
  out.stored = !!a.stored;
  out.storedUser = type === 'basic' && out.stored ? a.storedUser.trim() : '';
  return out;
}

// 单族 2 槽（内网/外网）→ 槽数组：保序、空槽保留（内网空 + 外网有值 = ['', 外网]），
// 尾部空槽省略；不 trim 之外做任何归一（归一在 AccountAddrPlan 里做）。
function slotPairOf(lan: string, wan: string): string[] {
  const a: string = lan.trim();
  const b: string = wan.trim();
  if (b.length === 0) {
    return a.length > 0 ? [a] : [];
  }
  return [a, b];
}

// 单族 2 槽的鉴权数组（与 slotPairOf 的槽位一一对齐：槽位被省略则鉴权丢弃）
function authPairOf(slots: string[], lanAuth: AccountAddrAuthInput | undefined,
  wanAuth: AccountAddrAuthInput | undefined): AccountAddrAuthInput[] {
  if (slots.length === 0) {
    return [];
  }
  if (slots.length === 1) {
    return [normAuthInput(lanAuth)];
  }
  return [normAuthInput(lanAuth), normAuthInput(wanAuth)];
}

function slotAt(list: AtAddress[], i: number): string {
  return i < list.length ? list[i].url.trim() : '';
}

// 当前部署地址 → 添加账号表单预填（默认统一入口；分地址槽同源预填，展开即可见；鉴权由
// AccountCenter 从账号档案元数据预填）。
export function accountAddressInputOfSlots(entryUrl: string, entryUrlWan: string, addressMode: string,
  controllerSlots: string[], matrixSlots: string[]): AccountAddressInput {
  const out: AccountAddressInput = emptyAccountAddressInput();
  out.fillMode = ACC_FILL_UNIFIED;
  out.entryUrlLan = entryUrl.trim();
  out.entryUrlWan = entryUrlWan.trim();
  out.addressMode = normalizeAddressMode(addressMode);
  out.controllerLan = controllerSlots.length > 0 ? controllerSlots[0].trim() : '';
  out.controllerWan = controllerSlots.length > 1 ? controllerSlots[1].trim() : '';
  out.matrixLan = matrixSlots.length > 0 ? matrixSlots[0].trim() : '';
  out.matrixWan = matrixSlots.length > 1 ? matrixSlots[1].trim() : '';
  return out;
}

// 当前连接 → 添加账号表单预填（统一入口取连接的双槽入口；分地址槽取当前两族列表槽位；
// 鉴权缺省 none；AccountCenter 以账号档案元数据单独预填 auth）。
export function accountAddressInputOfConn(conn: AtConnection | null): AccountAddressInput {
  if (conn === null) {
    return emptyAccountAddressInput();
  }
  const ctrl: string[] = [];
  for (const a of conn.controllerUrls) {
    ctrl.push(a.url.trim());
  }
  const mx: string[] = [];
  for (const a of conn.matrixHomeservers) {
    mx.push(a.url.trim());
  }
  return accountAddressInputOfSlots(conn.entryUrl, conn.entryUrlWan ? conn.entryUrlWan : '',
    conn.addressMode, ctrl, mx);
}

// 归一后的地址配置计划（AccountStore 据此构建目标连接；UI 不直接消费）
export class AccountAddrPlan {
  fillMode: string = ACC_FILL_UNIFIED;
  unified: boolean = true;
  lan: string = '';             // 统一入口·内网（归一）
  wan: string = '';             // 统一入口·外网（归一）
  mode: string = 'auto';        // auto | lan | wan
  controllerSlots: string[] = []; // 分地址槽（[内网, 外网] 保序；尾部空槽省略）
  matrixSlots: string[] = [];
  // 每槽鉴权入参（与 URL 槽对齐；unified 用 entryAuth*，split 用 controllerAuth/matrixAuth）
  entryAuthLan: AccountAddrAuthInput = emptyAccountAddrAuthInput();
  entryAuthWan: AccountAddrAuthInput = emptyAccountAddrAuthInput();
  controllerAuth: AccountAddrAuthInput[] = [];
  matrixAuth: AccountAddrAuthInput[] = [];
}

// 入参 → 执行计划（归一地址：去首尾空白/尾部斜杠/误填 /api 后缀；模式非法 → auto；鉴权归一）
export function accountAddrPlanOf(inp: AccountAddressInput): AccountAddrPlan {
  const plan: AccountAddrPlan = new AccountAddrPlan();
  plan.fillMode = inp.fillMode === ACC_FILL_SPLIT ? ACC_FILL_SPLIT : ACC_FILL_UNIFIED;
  plan.unified = plan.fillMode !== ACC_FILL_SPLIT;
  plan.mode = normalizeAddressMode(inp.addressMode);
  if (plan.unified) {
    plan.lan = normalizeEntryUrl(inp.entryUrlLan);
    plan.wan = normalizeEntryUrl(inp.entryUrlWan);
    plan.entryAuthLan = normAuthInput(inp.entryAuthLan);
    plan.entryAuthWan = normAuthInput(inp.entryAuthWan);
  } else {
    plan.controllerSlots = slotPairOf(inp.controllerLan, inp.controllerWan);
    plan.matrixSlots = slotPairOf(inp.matrixLan, inp.matrixWan);
    plan.controllerAuth = authPairOf(plan.controllerSlots, inp.controllerAuthLan, inp.controllerAuthWan);
    plan.matrixAuth = authPairOf(plan.matrixSlots, inp.matrixAuthLan, inp.matrixAuthWan);
  }
  return plan;
}

// ── 校验（错误码；UI 映射 i18n，服务层映射中文兜底）────────────────────────

function fieldUrlOf(inp: AccountAddressInput, field: string): string {
  if (field === ACC_FIELD_ENTRY_LAN) {
    return inp.entryUrlLan;
  }
  if (field === ACC_FIELD_ENTRY_WAN) {
    return inp.entryUrlWan;
  }
  if (field === ACC_FIELD_CTRL_LAN) {
    return inp.controllerLan;
  }
  if (field === ACC_FIELD_CTRL_WAN) {
    return inp.controllerWan;
  }
  if (field === ACC_FIELD_MATRIX_LAN) {
    return inp.matrixLan;
  }
  return inp.matrixWan;
}

function fieldAuthOf(inp: AccountAddressInput, field: string): AccountAddrAuthInput {
  if (field === ACC_FIELD_ENTRY_LAN) {
    return normAuthInput(inp.entryAuthLan);
  }
  if (field === ACC_FIELD_ENTRY_WAN) {
    return normAuthInput(inp.entryAuthWan);
  }
  if (field === ACC_FIELD_CTRL_LAN) {
    return normAuthInput(inp.controllerAuthLan);
  }
  if (field === ACC_FIELD_CTRL_WAN) {
    return normAuthInput(inp.controllerAuthWan);
  }
  if (field === ACC_FIELD_MATRIX_LAN) {
    return normAuthInput(inp.matrixAuthLan);
  }
  return normAuthInput(inp.matrixAuthWan);
}

function fieldActiveOf(fillMode: string, field: string): boolean {
  if (fillMode === ACC_FILL_SPLIT) {
    return SPLIT_FIELDS.indexOf(field) >= 0;
  }
  return UNIFIED_FIELDS.indexOf(field) >= 0;
}

// 单字段校验（原始错误码 `<field>|<AddrValidation code>`；'' = 通过；字段不属当前填法 → ''）：
//   1) URL 非空 → addressProblem（空格/scheme/host/userinfo/port）；
//   2) URL 为空：填了凭据（用户名/密码/token）→「凭据无地址」；只选类型无凭据按旧槽语义忽略；
//   3) URL 非空：authProblem（Basic 需用户名+密码、留空仅在已存同用户名时合法；Bearer 需 token/已存）。
// 同时供 AccountCenter 行内错误（按槽）与 accountAddrProblemOf（首个错误）使用，避免两套口径。
export function accountAddrSlotProblemOf(inp: AccountAddressInput, field: string): string {
  if (!fieldActiveOf(inp.fillMode, field)) {
    return '';
  }
  const url: string = fieldUrlOf(inp, field).trim();
  if (url.length > 0) {
    const code: string = addressProblem(url);
    if (code !== ADDR_OK) {
      return `${field}|${code}`;
    }
  }
  const auth: AccountAddrAuthInput = fieldAuthOf(inp, field);
  if (url.length === 0) {
    if (auth.username.length > 0 || auth.secret.length > 0) {
      return `${field}|${ADDR_ERR_CREDS_NO_URL}`;
    }
    return '';
  }
  const s: SlotInput = new SlotInput();
  s.url = url;
  s.type = auth.type;
  s.user = auth.username;
  s.secret = auth.secret;
  s.stored = auth.stored;
  s.storedUser = auth.storedUser;
  const acode: string = authProblem(s);
  return acode === ADDR_OK ? '' : `${field}|${acode}`;
}

// 地址配置校验（'' = 通过；否则错误码）：
//   统一入口：内网/外网至少一个非空；每个激活槽 URL+鉴权合法（先内网后外网）；
//   分地址：Matrix 内网/外网至少一个非空（登录/同步依赖 Matrix）；四槽 URL+鉴权合法（先 Matrix 后 Controller）。
export function accountAddrProblemOf(inp: AccountAddressInput): string {
  const unified: boolean = inp.fillMode !== ACC_FILL_SPLIT;
  if (unified) {
    if (inp.entryUrlLan.trim().length === 0 && inp.entryUrlWan.trim().length === 0) {
      return ACC_ERR_NO_ENTRY;
    }
    for (const f of UNIFIED_FIELDS) {
      const p: string = accountAddrSlotProblemOf(inp, f);
      if (p.length > 0) {
        return p;
      }
    }
    return '';
  }
  if (inp.matrixLan.trim().length === 0 && inp.matrixWan.trim().length === 0) {
    return ACC_ERR_NO_MATRIX;
  }
  for (const f of SPLIT_FIELDS) {
    const p: string = accountAddrSlotProblemOf(inp, f);
    if (p.length > 0) {
      return p;
    }
  }
  return '';
}

// 错误码 → 中文兜底错误（AccountStore 非 UI 调用防御性校验用；UI 侧用 i18n 映射）。
export function accountAddrProblemTextZh(code: string): string {
  if (code === ACC_ERR_NO_ENTRY) {
    return '统一入口至少填写内网入口或外网入口地址';
  }
  if (code === ACC_ERR_NO_MATRIX) {
    return '分地址至少填写一个 Matrix 地址（内网或外网）';
  }
  const sep: number = code.indexOf('|');
  if (sep < 0) {
    return '地址配置不合法';
  }
  const field: string = code.substring(0, sep);
  const reason: string = code.substring(sep + 1);
  let label: string = '地址';
  if (field === ACC_FIELD_ENTRY_LAN) {
    label = '内网入口';
  } else if (field === ACC_FIELD_ENTRY_WAN) {
    label = '外网入口';
  } else if (field === ACC_FIELD_CTRL_LAN) {
    label = 'Controller 内网地址';
  } else if (field === ACC_FIELD_CTRL_WAN) {
    label = 'Controller 外网地址';
  } else if (field === ACC_FIELD_MATRIX_LAN) {
    label = 'Matrix 内网地址';
  } else if (field === ACC_FIELD_MATRIX_WAN) {
    label = 'Matrix 外网地址';
  }
  let why: string = '格式不合法';
  if (reason === ADDR_ERR_SPACE) {
    why = '不能包含空格';
  } else if (reason === ADDR_ERR_SCHEME) {
    why = '协议只支持 http:// 或 https://';
  } else if (reason === ADDR_ERR_HOST) {
    why = '缺少主机名';
  } else if (reason === ADDR_ERR_USERINFO) {
    why = '不能内嵌账号密码（user@host）';
  } else if (reason === ADDR_ERR_PORT) {
    why = '端口必须是 1–65535 的数字';
  } else if (reason === ADDR_ERR_CREDS_NO_URL) {
    why = '填了凭据但没有地址——请填地址，或把地址鉴权改回「服务自身认证」';
  } else if (reason === ADDR_ERR_BASIC_USER) {
    why = 'Basic 认证需要用户名';
  } else if (reason === ADDR_ERR_BASIC_PASS) {
    why = 'Basic 认证需要密码（该地址还没有已存密码）';
  } else if (reason === ADDR_ERR_BASIC_USER_CHANGED) {
    why = '用户名已修改，请重新输入密码（留空只会沿用原用户名的已存密码）';
  } else if (reason === ADDR_ERR_BEARER_TOKEN) {
    why = 'API Key 不能为空（该地址还没有已存 Key）';
  }
  return `${label}${why}`;
}
