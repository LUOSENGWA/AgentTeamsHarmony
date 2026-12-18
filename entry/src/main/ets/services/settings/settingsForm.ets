/*
 * 设置页 · 表单与配置纯逻辑。
 *
 * 只做「值 → 值」：表单槽位模型、GET /config → 表单回填、stored 标记同步、
 * 保存体（PUT /config）与地址族派生、校验输入收集、凭据回读对表、凭据总览开关。
 * 零 ArkUI / 零 $r / 零 I18n（文案与资源渲染在 settingsText.ets；状态组织仍在设置页壳）。
 *
 * 行为保持约束（与拆分前 SettingsPage 逐条等价）：
 *   - 槽位不变量：formSlots 长度恒 = SLOT_COUNT（4 族 × 2 槽：0-1 Matrix / 2-3 Controller /
 *     4-5 SGLang / 6-7 Higress）；空表单由 initialFormSlots() 给出；
 *   - 凭据三条铁律：脱敏值 *** 永不进框（回填 secret 恒 ''）；空秘密框 = 保持不变
 *     （stored → 提交 *** 占位，由 buildAddrEntries 负责）；空 token = 不覆盖已存；
 *   - 统一入口（双槽）：entryMode='unified'
 *     时 Controller / Matrix 两族条目 = [内网, 外网] 双槽入口派生结果（UI 不散拼 /api 前缀），
 *     configBody 只提交 entry_url（内网入口）/ entry_url_wan（外网入口）；从统一入口切回分地址时
 *     若磁盘配置带入口字段则显式清空；旧单入口（外网空）保存体不带 entry_url_wan，与改造前一致；
 *   - 保存体键顺序与旧实现一致（matrix_homeservers/controller_urls[/entry_url]/sglang/
 *     gateway_admin_urls/address_mode/controller_token）。
 */
import {
  AddrAuthDraft,
  AtWorkbenchConfig,
  buildAuthObj,
  buildAddrEntries,
  entryIntentKind
} from '../AtConfig';
import {
  AtAddressAuth,
  EntryAddresses,
  addrListToWire,
  deriveEntryAddressesDualWithAuth,
  normalizeEntryUrl
} from '../ConnectionStore';
import {
  ADDR_ERR_CREDS_NO_URL,
  ADDR_OK,
  SlotInput,
  addressProblem,
  authProblem,
  slotProblem
} from '../../components/settings/AddrValidation';

// 地址族定义（顺序 = formSlots 索引段：0-1 Matrix / 2-3 Controller / 4-5 SGLang / 6-7 Higress）
export const FAMILY_KEYS: string[] = ['matrix', 'controller', 'sglang', 'gateway'];
export const FAMILY_LABELS: string[] = ['Matrix', 'Controller', 'SGLang', 'Higress'];
// 4 族 × 2 槽
export const SLOT_COUNT: number = 8;

// 单个地址槽的编辑草稿（url + 凭据三要素 + 已存标记；秘密字段只进框不进框回显）
export class FormSlot {
  url: string = '';
  type: string = 'none';   // none | basic | bearer
  user: string = '';
  secret: string = '';     // basic=密码 / bearer=API Key
  stored: boolean = false; // 该类型已有已存凭据（空框 = 保持不变）
  // 已存凭据的用户名（basic；非机密，用于识别「改了用户名却留空密码」——
  // 后端按位置继承旧密码，会把旧密码配到新用户名上）
  storedUser: string = '';
}

export function slotCopy(s: FormSlot): FormSlot {
  const c: FormSlot = new FormSlot();
  c.url = s.url;
  c.type = s.type;
  c.user = s.user;
  c.secret = s.secret;
  c.stored = s.stored;
  c.storedUser = s.storedUser;
  return c;
}

// 一次配置写入的结果：ok=false 时 saveMsg 已落（409 取消 / 强制仍冲突 / 网络或服务端错误）
export class ConfigWriteOutcome {
  ok: boolean = false;
  credentialCheck: Record<string, string[]> | null = null;
}

// 空表单槽（4 族 × 2 槽全空）。不变量：formSlots 长度恒 = SLOT_COUNT——
// 由 @State 声明初始值保证，任何一轮 build（含 aboutToAppear 异步读取完成前的首帧）
// 都能安全按索引读槽，不依赖 reload 时序。
export function initialFormSlots(): FormSlot[] {
  const out: FormSlot[] = [];
  for (let i = 0; i < SLOT_COUNT; i++) {
    out.push(new FormSlot());
  }
  return out;
}

// GET /config → 表单全量回填（旧 SettingsPage.applyConfigToForm 的纯值部分）：
//   - 4 族 × 2 槽：url / auth(type/username/stored/storedUser)；铁律 1 = secret 恒 ''；
//   - 统一入口：entry_url 非空 = 单入口形态（开关打开 + 入口框回填归一后的地址）；
//     旧分地址配置（无 entry_url）= 分地址档，行为不变；
//   - token / admin 密码空 = 保持已存（框恒空）。
export class FormFill {
  slots: FormSlot[] = [];
  sglangEnabled: boolean = false;
  addressMode: string = 'auto';
  entryMode: string = 'split';
  entryUrl: string = '';
  entryUrlWan: string = '';
  // 统一入口内/外网入口的地址鉴权草稿（url 不在此重复存；secret 恒 ''，只记 stored）
  entryAuthLan: FormSlot = new FormSlot();
  entryAuthWan: FormSlot = new FormSlot();
  tokenSource: string = '';
  adminPassStored: boolean = false;
  adminUser: string = '';
}

// 鉴权草稿（AddrAuthDraft）→ 入口鉴权 FormSlot（铁律 1：secret 恒 ''；stored 只记标记）
function entryAuthSlotOf(d: AddrAuthDraft): FormSlot {
  const s: FormSlot = new FormSlot();
  s.type = d.type;
  s.user = d.username;
  s.stored = d.stored;
  s.storedUser = d.stored ? d.username : '';
  s.secret = '';
  return s;
}

// 入口鉴权 FormSlot → 提交用 AtAddressAuth（与 AtConfig.buildAuthObj 同语义：口令/token 明文 =
// 新输入；空 + stored = `***` 占位（后端继承旧同类型凭据）；未存且不全 = null）。
// 仅看鉴权本身；URL 是否非空由调用方/derive 决定（空 URL 的入口 auth 丢弃）。
export function entryAuthOfSlot(slot: FormSlot | null): AtAddressAuth | null {
  if (slot === null || slot === undefined) {
    return null;
  }
  if (slot.type === 'basic' && slot.user.trim().length > 0) {
    const pw: string = slot.secret.trim();
    if (pw.length > 0) {
      const a: AtAddressAuth = { type: 'basic', username: slot.user.trim(), secret: pw };
      return a;
    }
    if (slot.stored) {
      const a: AtAddressAuth = { type: 'basic', username: slot.user.trim(), secret: '***' };
      return a;
    }
    return null;
  }
  if (slot.type === 'bearer') {
    const tok: string = slot.secret.trim();
    if (tok.length > 0) {
      const a: AtAddressAuth = { type: 'bearer', username: '', secret: tok };
      return a;
    }
    if (slot.stored) {
      const a: AtAddressAuth = { type: 'bearer', username: '', secret: '***' };
      return a;
    }
  }
  return null;
}

export function formFillOfConfig(c: AtWorkbenchConfig): FormFill {
  const out: FormFill = new FormFill();
  const outSlots: FormSlot[] = [];
  const auth: AddrAuthDraft[][] = [c.matrixAuth, c.controllerAuth, c.sglangAuth, c.gatewayAuth];
  const urls: string[][] = [
    [c.matrixLan, c.matrixWan],
    [c.controllerLan, c.controllerWan],
    [c.sglangLan, c.sglangWan],
    [c.gatewayLan, c.gatewayWan]
  ];
  for (let f = 0; f < 4; f++) {
    for (let s = 0; s < 2; s++) {
      const slot: FormSlot = new FormSlot();
      slot.url = urls[f][s];
      const d: AddrAuthDraft = auth[f][s];
      slot.type = d.type;
      slot.user = d.username;
      slot.stored = d.stored;
      slot.storedUser = d.stored ? d.username : '';
      // 铁律 1：脱敏值永不进框
      slot.secret = '';
      outSlots.push(slot);
    }
  }
  out.slots = outSlots;
  out.sglangEnabled = c.sglangEnabled;
  out.addressMode = c.addressMode;
  // 统一入口 = 内网/外网任一非空（旧单入口配置只有内网槽 → 仍为 unified）
  out.entryMode = (c.entryUrl.length > 0 || c.entryUrlWan.length > 0) ? 'unified' : 'split';
  out.entryUrl = c.entryUrl;
  out.entryUrlWan = c.entryUrlWan;
  out.entryAuthLan = entryAuthSlotOf(c.entryAuthLan);
  out.entryAuthWan = entryAuthSlotOf(c.entryAuthWan);
  out.tokenSource = c.controllerTokenSource;
  out.adminPassStored = c.adminPasswordSaved;
  out.adminUser = c.adminUsername;
  return out;
}

// 只同步 stored 标记（驱动占位符）——不碰 type/user/secret：
// 调用点两条（rev 未变 = 表单已呈现磁盘态，同步是 no-op；
// 表单脏跳过回填 = 同步 type/user 会抹用户正在输入的值）。
// storedUser 是「已存凭据」的元数据（不是输入值），随磁盘态同步。
export function syncSlotStoredFlags(slots: FormSlot[], c: AtWorkbenchConfig): FormSlot[] {
  const auth: AddrAuthDraft[][] = [c.matrixAuth, c.controllerAuth, c.sglangAuth, c.gatewayAuth];
  const next: FormSlot[] = [];
  for (let i = 0; i < slots.length; i++) {
    const copy: FormSlot = slotCopy(slots[i]);
    const d: AddrAuthDraft = auth[Math.floor(i / 2)][i % 2];
    copy.stored = d.stored;
    copy.storedUser = d.stored ? d.username : '';
    next.push(copy);
  }
  return next;
}

// 入口鉴权 stored 标记同步（不碰 type/user/secret；外部配置变更且表单脏时调用）
export function syncEntryAuthStoredFlags(lanSlot: FormSlot, wanSlot: FormSlot,
  c: AtWorkbenchConfig): FormSlot[] {
  const next: FormSlot[] = [];
  const src: AddrAuthDraft[] = [c.entryAuthLan, c.entryAuthWan];
  const cur: FormSlot[] = [lanSlot, wanSlot];
  for (let i = 0; i < 2; i++) {
    const copy: FormSlot = slotCopy(cur[i]);
    copy.stored = src[i].stored;
    copy.storedUser = src[i].stored ? src[i].username : '';
    next.push(copy);
  }
  return next;
}

export function slotDraftOf(s: FormSlot): AddrAuthDraft {
  const d: AddrAuthDraft = new AddrAuthDraft();
  d.type = s.type;
  d.username = s.user;
  d.secret = s.secret;
  d.stored = s.stored;
  return d;
}

// 单族（2 槽）→ wire 条目列表。统一入口形态（双槽）：Controller / Matrix 两族条目 =
// [内网, 外网] 入口派生结果（保存体、连通性测试、凭据回读快照三处同源；派生规则只在服务层，
// 不再由 UI 按槽位拼 /api 前缀）。
export function familyEntriesOf(f: number, slots: FormSlot[], entryMode: string, entryUrl: string,
  entryUrlWan: string = '', lanAuth: FormSlot | null = null, wanAuth: FormSlot | null = null): Object[] {
  if ((f === 0 || f === 1) && entryMode === 'unified') {
    // 派生条目带每入口鉴权（stored/留空 → `***` 占位；纯 URL 无 auth → 不写 auth 字段）
    const d: EntryAddresses = deriveEntryAddressesDualWithAuth(entryUrl, entryUrlWan,
      entryAuthOfSlot(lanAuth), entryAuthOfSlot(wanAuth));
    return addrListToWire(f === 0 ? d.matrixHomeservers : d.controllerUrls);
  }
  const a: number = f * 2;
  if (slots.length < SLOT_COUNT) {
    return [];
  }
  return buildAddrEntries(slots[a].url, slotDraftOf(slots[a]),
    slots[a + 1].url, slotDraftOf(slots[a + 1]));
}

// 保存体输入（SETTINGS 壳只传当前状态快照，不在功能层读 this）。
export class ConfigBodyInput {
  entryMode: string = 'split';
  entryUrl: string = '';
  entryUrlWan: string = '';
  // 统一入口每入口鉴权草稿（FormSlot）；cfgEntryAuth* = 磁盘配置里的鉴权类型（'' = 无，
  // 用于判「显式清除」还是「旧形态不写键」）。
  entryAuthLan: FormSlot | null = null;
  entryAuthWan: FormSlot | null = null;
  cfgEntryAuthLan: string = '';
  cfgEntryAuthWan: string = '';
  // 磁盘配置里的 canonical entry_url（cfg!==null ? cfg.entryUrl : ''）：分地址保存时若它非空，
  // 需显式清 entry_url，否则服务端仍按入口派生、列表补丁被忽略。
  cfgEntryUrl: string = '';
  // 磁盘配置里的 canonical entry_url_wan（外网入口）；分地址保存/清空外网槽时用于显式清键。
  cfgEntryUrlWan: string = '';
  formSlots: FormSlot[] = [];
  sglangEnabled: boolean = false;
  addressMode: string = 'auto';
  ctrlToken: string = '';
}

// 单入口鉴权 PUT 意图：null = 不写键（旧形态逐字节兼容）；非 null = 提交值——
// basic/bearer 对象（含 `***`/留空继承占位）或 `{type:'none'}`（显式清除）。
export function entryAuthPatchOf(url: string, auth: FormSlot | null,
  cfgAuthType: string): Record<string, Object> | null {
  const hadAuth: boolean = cfgAuthType === 'basic' || cfgAuthType === 'bearer';
  let authObj: Object | null = null;
  if (auth !== null && auth !== undefined && url.trim().length > 0) {
    authObj = buildAuthObj(slotDraftOf(auth));
  }
  if (authObj !== null) {
    return authObj as Record<string, Object>;
  }
  if (hadAuth) {
    const clear: Record<string, Object> = { 'type': 'none' };
    return clear;
  }
  return null;
}

// PUT /config 保存体（与旧 SettingsPage.configBody 逐字节一致；原生不带 console_effects，
// Web 控制台动画档位无原生对应，后端保留旧值）。
export function configBodyOf(inp: ConfigBodyInput): Record<string, Object> {
  const body: Record<string, Object> = {};
  if (inp.entryMode === 'unified') {
    // 统一入口（双槽）：只提交入口；Controller / Matrix 两族 canonical
    // 地址由服务层按 [内网, 外网] 派生（PUT /config 的 entry_url/entry_url_wan 分支），
    // 入口带 /api 后缀先归一。旧单入口（外网槽空且磁盘也无外网槽）不带 entry_url_wan
    // → 保存体与改造前逐字节一致；清空/改写外网槽时带 entry_url_wan（空串 = 显式清）。
    const lan: string = normalizeEntryUrl(inp.entryUrl);
    const wan: string = normalizeEntryUrl(inp.entryUrlWan);
    body['entry_url'] = lan;
    if (wan.length > 0 || inp.cfgEntryUrlWan.length > 0) {
      body['entry_url_wan'] = wan;
    }
    // 每入口鉴权（旧形态无 auth → 不写键，保存体与旧形态逐字节一致；清除/改写鉴权时带
    // `{type:'none'}` 或 basic/bearer 对象；`***`/留空由服务端按同槽同类型继承）
    const lanPatch: Record<string, Object> | null =
      entryAuthPatchOf(inp.entryUrl, inp.entryAuthLan, inp.cfgEntryAuthLan);
    if (lanPatch !== null) {
      body['entry_auth_lan'] = lanPatch;
    }
    const wanPatch: Record<string, Object> | null =
      entryAuthPatchOf(inp.entryUrlWan, inp.entryAuthWan, inp.cfgEntryAuthWan);
    if (wanPatch !== null) {
      body['entry_auth_wan'] = wanPatch;
    }
  } else {
    body['matrix_homeservers'] = familyEntriesOf(0, inp.formSlots, inp.entryMode, inp.entryUrl, inp.entryUrlWan);
    body['controller_urls'] = familyEntriesOf(1, inp.formSlots, inp.entryMode, inp.entryUrl, inp.entryUrlWan);
    // 从统一入口切回分地址：显式清入口字段，否则服务端仍按入口派生、列表补丁被忽略。
    // 旧单入口（磁盘无外网槽）只清 entry_url，与改造前一致；磁盘带外网槽时两槽都清。
    if (inp.cfgEntryUrl.length > 0 || inp.cfgEntryUrlWan.length > 0) {
      body['entry_url'] = '';
    }
    if (inp.cfgEntryUrlWan.length > 0) {
      body['entry_url_wan'] = '';
    }
    // 从统一入口切回分地址：入口鉴权随入口 URL 清空（PUT 亦会在入口清空时自动清；这里在
    // 磁盘曾带入口鉴权时显式带 `{type:'none'}`；旧无鉴权配置不写键 → 保存体逐字节兼容）
    if (inp.cfgEntryAuthLan === 'basic' || inp.cfgEntryAuthLan === 'bearer') {
      const clearLan: Record<string, Object> = { 'type': 'none' };
      body['entry_auth_lan'] = clearLan;
    }
    if (inp.cfgEntryAuthWan === 'basic' || inp.cfgEntryAuthWan === 'bearer') {
      const clearWan: Record<string, Object> = { 'type': 'none' };
      body['entry_auth_wan'] = clearWan;
    }
  }
  const sg: Record<string, Object> = {
    'enabled': inp.sglangEnabled,
    'urls': familyEntriesOf(2, inp.formSlots, inp.entryMode, inp.entryUrl, inp.entryUrlWan)
  };
  body['sglang'] = sg;
  body['gateway_admin_urls'] = familyEntriesOf(3, inp.formSlots, inp.entryMode, inp.entryUrl, inp.entryUrlWan);
  body['address_mode'] = inp.addressMode;
  const tk: string = inp.ctrlToken.trim();
  if (tk.length > 0) {
    body['controller_token'] = tk;
  }
  return body;
}

export function gatewayUrlsOf(slots: FormSlot[]): string[] {
  if (slots.length < SLOT_COUNT) {
    return [];
  }
  const out: string[] = [];
  const a: string = slots[6].url.trim();
  const b: string = slots[7].url.trim();
  if (a.length > 0) {
    out.push(a);
  }
  if (b.length > 0) {
    out.push(b);
  }
  return out;
}

// 凭据回读对表的提交快照：4 族的 wire 条目（familyEntries 同源）。
export function entriesSnapshotOf(slots: FormSlot[], entryMode: string, entryUrl: string,
  entryUrlWan: string = '', lanAuth: FormSlot | null = null, wanAuth: FormSlot | null = null): Object[][] {
  const out: Object[][] = [];
  for (let f = 0; f < 4; f++) {
    out.push(familyEntriesOf(f, slots, entryMode, entryUrl, entryUrlWan, lanAuth, wanAuth));
  }
  return out;
}

export function slotCheckInputOf(s: FormSlot): SlotInput {
  const inp: SlotInput = new SlotInput();
  inp.url = s.url;
  inp.type = s.type;
  inp.user = s.user;
  inp.secret = s.secret;
  inp.stored = s.stored;
  inp.storedUser = s.storedUser;
  return inp;
}

// 单槽校验（原始错误码；'' = 通过）。位置前缀 + 文案由 settingsText.slotIssueText 负责。
export function slotProblemCodeOf(slots: FormSlot[], i: number): string {
  if (i >= slots.length) {
    return ADDR_OK;
  }
  return slotProblem(slotCheckInputOf(slots[i]));
}

// 统一入口单槽鉴权校验（原始错误码；'' = 通过）：
//   - 入口 URL 为空：仅当填了凭据（用户名/密码/token）时报「凭据无地址」；只选类型无凭据按旧槽语义忽略；
//   - 入口 URL 非空：Basic 需用户名+密码（留空仅在已存同用户名时合法）；Bearer 需 token（或已存）；
//   - URL 格式错误由 entryIssueTexts 负责，这里不重复报。
export function entryAuthProblemCodeOf(url: string, auth: FormSlot | null): string {
  if (auth === null || auth === undefined) {
    return ADDR_OK;
  }
  const u: string = url.trim();
  if (u.length === 0) {
    if (auth.user.trim().length > 0 || auth.secret.trim().length > 0) {
      return ADDR_ERR_CREDS_NO_URL;
    }
    return ADDR_OK;
  }
  if (addressProblem(u) !== ADDR_OK) {
    return ADDR_OK;
  }
  return authProblem(slotCheckInputOf(auth));
}

// Matrix 族有效地址数（槽 0/1 非空计数；统一入口形态下不参与校验，分地址形态判「至少一个」）。
export function matrixAddressCountOf(slots: FormSlot[]): number {
  if (slots.length < SLOT_COUNT) {
    return 0;
  }
  let n: number = 0;
  if (slots[0].url.trim().length > 0) {
    n += 1;
  }
  if (slots[1].url.trim().length > 0) {
    n += 1;
  }
  return n;
}

// 统一入口双槽有效地址数（内网/外网非空计数；校验「至少一个非空」用；分地址形态不参与）。
export function entryAddressCountOf(entryUrl: string, entryUrlWan: string): number {
  let n: number = 0;
  if (entryUrl.trim().length > 0) {
    n += 1;
  }
  if (entryUrlWan.trim().length > 0) {
    n += 1;
  }
  return n;
}

// 任一地址条目带已存凭据（凭据记忆状态总览「地址凭据」开关口径）。
export function anyAuthCredOf(list: AddrAuthDraft[]): boolean {
  for (let i = 0; i < list.length; i++) {
    if (list[i].type !== 'none' && list[i].stored) {
      return true;
    }
  }
  return false;
}

// 凭据记忆状态总览（插件「访问地址」卡头部 6 项；绿点=已保存 / 灰点=未保存）。
// 适配：插件用 admin_username && console_session；Harmony 无 console_session 字段，
// 以「账号 + 密码已存」等价表示 Console 会话凭据已保存。
export class CredFlags {
  matrixLogin: boolean = false;
  ctrlToken: boolean = false;
  ctrlAuth: boolean = false;
  higressAccount: boolean = false;
  higressAuth: boolean = false;
  sglangAuth: boolean = false;
}

export function credFlagsOf(cfg: AtWorkbenchConfig | null, tokenSource: string): CredFlags {
  const out: CredFlags = new CredFlags();
  out.matrixLogin = cfg !== null && cfg.matrixUserId.length > 0;
  out.ctrlToken = tokenSource.length > 0 && tokenSource !== 'invalid';
  out.ctrlAuth = cfg !== null && anyAuthCredOf(cfg.controllerAuth);
  out.higressAccount = cfg !== null && cfg.adminUsername.length > 0 && cfg.adminPasswordSaved;
  out.higressAuth = cfg !== null && anyAuthCredOf(cfg.gatewayAuth);
  out.sglangAuth = cfg !== null && anyAuthCredOf(cfg.sglangAuth);
  return out;
}

// 凭据回读对表：提交前的表单意图（str/basic/bearer）与后端回读不一致的位置。
// 用提交快照而非当前表单：保存期间用户若仍在输入，实时表单已不是本次提交的内容。
// 文案涉及 LAN/WAN 本地化 → 位置到文案的渲染在 settingsText.credentialMismatchesOf。
export class MismatchPos {
  family: number = 0;
  slot: number = 0;
}

export function mismatchPositionsOf(sent: Object[][], cc: Record<string, string[]>): MismatchPos[] {
  const out: MismatchPos[] = [];
  for (let f = 0; f < 4; f++) {
    const got: Object | undefined = cc[FAMILY_KEYS[f]];
    const gotArr: string[] = Array.isArray(got) ? got as string[] : [];
    const want: Object[] = f < sent.length ? sent[f] : [];
    for (let i = 0; i < want.length; i++) {
      const wk: string = entryIntentKind(want[i]);
      // 缺位/空串按 str 处理（空槽 = 无凭据），避免把「后端没回该位置」误报成不一致
      const gk: string = i < gotArr.length && gotArr[i].length > 0 ? gotArr[i] : 'str';
      if (wk !== gk) {
        const pos: MismatchPos = new MismatchPos();
        pos.family = f;
        pos.slot = i;
        out.push(pos);
      }
    }
  }
  return out;
}
