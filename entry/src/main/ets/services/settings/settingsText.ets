/*
 * 设置页 · 文案与展示派生。
 *
 * 只做「值 → 文案/Resource」：校验错误文案、保存前问题列表、保存后凭据不一致提示、
 * 验证失败 toast 短语、登录结果行（/me 身份档位）、连通性测试行文案与状态色、
 * 地址模式/外观模式标签、家族标题、连接副标题。
 *
 * 行为保持（与拆分前 SettingsPage 逐条等价）：
 *   - 统一入口校验（双槽）：内网入口/外网入口至少一个非空且各自合法；
 *     识别提示（http(s) 自动识别）统一由 addrDetectHintText 映射；
 *   - 登录结果行产品仅 L1/L2：历史 3 归一为 L2（normalizeRoleLevel），不得出现 L3；
 *   - 凭据不一致提示的位置文案 = `<族>·内网/外网`（FAMILY_LABELS / lan / wan）。
 */
import { t, tf } from '../I18n';
import { AtAddressTestResult, AtConnTest } from '../AtConfig';
import { AtConnection, AtMyIdentity, connLabel } from '../ConnectionStore';
import { normalizeRoleLevel } from '../RoleLevel';
import {
  AddressDetectResult,
  DETECT_VIA_FALLBACK_HTTP,
  DETECT_VIA_FALLBACK_HTTPS,
  DETECT_VIA_HTTP,
  DETECT_VIA_HTTPS
} from '../local/config/AddressDetect';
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
  addressProblem
} from '../../components/settings/AddrValidation';
import {
  FAMILY_LABELS,
  FormSlot,
  MismatchPos,
  SLOT_COUNT,
  entryAuthProblemCodeOf,
  matrixAddressCountOf,
  mismatchPositionsOf,
  slotProblemCodeOf
} from './settingsForm';

// 校验错误码 → 文案（位置前缀由调用方给）
export function slotErrTextOf(code: string): string {
  if (code === ADDR_ERR_SPACE) {
    return t($r('app.string.at_settings_v_err_space'));
  }
  if (code === ADDR_ERR_SCHEME) {
    return t($r('app.string.at_settings_v_err_scheme'));
  }
  if (code === ADDR_ERR_HOST) {
    return t($r('app.string.at_settings_v_err_host'));
  }
  if (code === ADDR_ERR_USERINFO) {
    return t($r('app.string.at_settings_v_err_userinfo'));
  }
  if (code === ADDR_ERR_PORT) {
    return t($r('app.string.at_settings_v_err_port'));
  }
  if (code === ADDR_ERR_CREDS_NO_URL) {
    return t($r('app.string.at_settings_v_err_creds_no_url'));
  }
  if (code === ADDR_ERR_BASIC_USER) {
    return t($r('app.string.at_settings_v_err_basic_user'));
  }
  if (code === ADDR_ERR_BASIC_PASS) {
    return t($r('app.string.at_settings_v_err_basic_pass'));
  }
  if (code === ADDR_ERR_BASIC_USER_CHANGED) {
    return t($r('app.string.at_settings_v_err_basic_user_changed'));
  }
  if (code === ADDR_ERR_BEARER_TOKEN) {
    return t($r('app.string.at_settings_v_err_bearer_token'));
  }
  return '';
}

// 单槽问题（含位置前缀）；'' = 通过
export function slotIssueText(slots: FormSlot[], i: number): string {
  if (i >= slots.length) {
    return '';
  }
  const code: string = slotProblemCodeOf(slots, i);
  if (code === ADDR_OK) {
    return '';
  }
  const pos: string =
    `${FAMILY_LABELS[Math.floor(i / 2)]}·${i % 2 === 0 ? t($r('app.string.at_settings_lan')) : t($r('app.string.at_settings_wan'))}`;
  return `${pos}：${slotErrTextOf(code)}`;
}

// 统一入口双槽校验（内网入口 + 外网入口）：至少一个非空，非空的各自可拨号（无协议按
// http 处理，与地址槽同口径；格式错误复用地址槽错误码文案）。返回问题列表（空 = 通过）。
export function entryIssueTexts(entryMode: string, entryUrl: string, entryUrlWan: string): string[] {
  const out: string[] = [];
  if (entryMode !== 'unified') {
    return out;
  }
  const lan: string = entryUrl.trim();
  const wan: string = entryUrlWan.trim();
  if (lan.length === 0 && wan.length === 0) {
    out.push(t($r('app.string.at_settings_entry_required')));
    return out;
  }
  const lanCode: string = addressProblem(lan);
  if (lanCode !== ADDR_OK) {
    out.push(`${t($r('app.string.at_settings_entry_lan'))}：${slotErrTextOf(lanCode)}`);
  }
  const wanCode: string = addressProblem(wan);
  if (wanCode !== ADDR_OK) {
    out.push(`${t($r('app.string.at_settings_entry_wan'))}：${slotErrTextOf(wanCode)}`);
  }
  return out;
}

// 兼容旧签名（单入口）：返回首个问题（'' = 通过）；外网槽缺省空。
export function entryIssueText(entryMode: string, entryUrl: string, entryUrlWan: string = ''): string {
  const list: string[] = entryIssueTexts(entryMode, entryUrl, entryUrlWan);
  return list.length > 0 ? list[0] : '';
}

// 统一入口每入口地址鉴权校验：Basic 需用户名+密码（留空仅在已存同用户名时合法）；
// Bearer 需 token（或已存）；填了凭据但入口为空 → 凭据无地址；错误点名「内网入口/外网入口」。
export function entryAuthIssueTexts(entryMode: string, entryUrl: string, entryUrlWan: string,
  lanAuth: FormSlot | null, wanAuth: FormSlot | null): string[] {
  const out: string[] = [];
  if (entryMode !== 'unified') {
    return out;
  }
  const lanCode: string = entryAuthProblemCodeOf(entryUrl, lanAuth);
  if (lanCode !== ADDR_OK) {
    out.push(`${t($r('app.string.at_settings_entry_lan'))}：${slotErrTextOf(lanCode)}`);
  }
  const wanCode: string = entryAuthProblemCodeOf(entryUrlWan, wanAuth);
  if (wanCode !== ADDR_OK) {
    out.push(`${t($r('app.string.at_settings_entry_wan'))}：${slotErrTextOf(wanCode)}`);
  }
  return out;
}

// 单入口槽行内鉴权错误文案（空 = 无错；不带位置前缀——挂在 AddrSlotView err 下）
export function entryAuthSlotIssueText(isWan: boolean, url: string, auth: FormSlot | null): string {
  const code: string = entryAuthProblemCodeOf(url, auth);
  return code === ADDR_OK ? '' : slotErrTextOf(code);
}

// 保存前校验（零网络）：返回问题列表（空 = 通过）。
// 统一入口形态：Controller / Matrix 两族由 [内网, 外网] 入口派生，槽位 0-3 不参与保存
// （旧表单残留无意义）→ 校验双槽入口本身（至少一个非空 + 各自合法）+ SGLang / Higress 高级槽位。
export function validateForSaveText(slots: FormSlot[], entryMode: string, entryUrl: string,
  entryUrlWan: string = '', lanAuth: FormSlot | null = null, wanAuth: FormSlot | null = null): string[] {
  const out: string[] = [];
  const unified: boolean = entryMode === 'unified';
  if (unified) {
    for (const issue of entryIssueTexts(entryMode, entryUrl, entryUrlWan)) {
      out.push(issue);
    }
    // 入口鉴权校验（URL 合法后再校验凭据；URL 非法时不重复报鉴权错）
    for (const issue of entryAuthIssueTexts(entryMode, entryUrl, entryUrlWan, lanAuth, wanAuth)) {
      out.push(issue);
    }
  }
  for (let i = unified ? 4 : 0; i < SLOT_COUNT; i++) {
    const issue: string = slotIssueText(slots, i);
    if (issue.length > 0) {
      out.push(issue);
    }
  }
  if (!unified && matrixAddressCountOf(slots) === 0) {
    out.push(t($r('app.string.at_settings_v_err_matrix_required')));
  }
  return out;
}

// http(s) 自动识别结果 → 提示文案（空 = 无需提示）：
//   - 探测到可达协议（https/http）→ 说明已自动识别并补全；
//   - 探测不到 → 兜底补全（IP/localhost → http、域名 → https），明确提示用户确认；
//   - 带协议 / 空输入 / 非法（非法由保存校验报错）→ 不额外提示。
export function addrDetectHintText(r: AddressDetectResult): string {
  if (r.via === DETECT_VIA_HTTPS || r.via === DETECT_VIA_HTTP) {
    return tf($r('app.string.at_addr_detect_hint_probed'), r.url);
  }
  if (r.via === DETECT_VIA_FALLBACK_HTTP) {
    return tf($r('app.string.at_addr_detect_hint_fallback_http'), r.url);
  }
  if (r.via === DETECT_VIA_FALLBACK_HTTPS) {
    return tf($r('app.string.at_addr_detect_hint_fallback_https'), r.url);
  }
  return '';
}

// 凭据回读对表 -> 提示串列表：位置文案 `<族>·内网/外网`；位置推导在 settingsForm。
export function credentialMismatchesOf(sent: Object[][], cc: Record<string, string[]>): string[] {
  const out: string[] = [];
  const positions: MismatchPos[] = mismatchPositionsOf(sent, cc);
  for (let i = 0; i < positions.length; i++) {
    const p: MismatchPos = positions[i];
    out.push(`${FAMILY_LABELS[p.family]}·${p.slot === 0 ? t($r('app.string.at_settings_lan')) : t($r('app.string.at_settings_wan'))}`);
  }
  return out;
}

// 验证失败 → toast 短语（「点了认证却没有提示」：结果必须弹 toast，且错误可归类）。
// status: AtHttpError 的 HTTP 码；网络层失败 / 业务 200+ok:false = 0。
// detail: 行内展示的完整文案（原样保留，信息量更全；toast 只放分类短语）。
// 分类：凭据（401/403/无效 token）→ 超时 → 不可达 → 服务异常（5xx）→ 兜底。
//
// 判定源（结构化，替换原 5 个中文子串字面量）：插件把上游 401 包装成 200+ok:false，
// detail 是产出侧 i18n 键的当前 locale 渲染（key = 结构化码）。按「产出键集 → 分类」判定：
//   - 凭据类 = at_verify_token_invalid / at_verify_admin_failed；
//   - 超时类 = at_local_err_connect_timeout / at_local_err_read_timeout / conn_err_timeout；
//   - 不可达类 = at_verify_ctl_unreachable。
// 匹配锚 = 键当前 locale 渲染的前缀（到第一个 % 占位符为止；无占位符 = 全值）——detail 中的
// 嵌入渲染必含该前缀，语义由键集固定、不依赖任何语言的措辞。
// zh 逐字等价：5 个旧子串在 base 值中的键集成员与上述三集合恰好一致（base 值 = 原中文逐字）；
// 分支优先级（凭据→超时→不可达→兜底）不变。
// en 行为改善：detail 为英文时旧判定恒落兜底（全句），现按同一键集命中短分类短语。
const VERIFY_CRED_RES: Resource[] = [
  $r('app.string.at_verify_token_invalid'),
  $r('app.string.at_verify_admin_failed')
];
const VERIFY_TIMEOUT_RES: Resource[] = [
  $r('app.string.at_local_err_connect_timeout'),
  $r('app.string.at_local_err_read_timeout'),
  $r('app.string.conn_err_timeout')
];
const VERIFY_NO_REACH_RES: Resource[] = [
  $r('app.string.at_verify_ctl_unreachable')
];

// 匹配锚：当前 locale 渲染的前缀（到第一个 % 为止；占位符被产出侧实际值替换，前缀恒原样出现）
function verifyKeyAnchor(res: Resource): string {
  const full: string = t(res);
  const idx: number = full.indexOf('%');
  return idx >= 0 ? full.slice(0, idx) : full;
}

function verifyDetailIn(detail: string, keys: Resource[]): boolean {
  for (let i = 0; i < keys.length; i++) {
    const anchor: string = verifyKeyAnchor(keys[i]);
    if (anchor.length > 0 && detail.includes(anchor)) {
      return true;
    }
  }
  return false;
}

export function verifyToastFailText(kind: string, status: number, detail: string): string {
  const isToken: boolean = kind === 'token';
  if (status === 401 || status === 403) {
    return t(isToken ? $r('app.string.at_settings_verify_fail_credential_token')
      : $r('app.string.at_settings_verify_fail_credential_admin'));
  }
  if (status >= 500) {
    return t($r('app.string.at_settings_verify_fail_service'));
  }
  if (verifyDetailIn(detail, VERIFY_CRED_RES)) {
    return t(isToken ? $r('app.string.at_settings_verify_fail_credential_token')
      : $r('app.string.at_settings_verify_fail_credential_admin'));
  }
  if (verifyDetailIn(detail, VERIFY_TIMEOUT_RES) || /timeout/i.test(detail)) {
    return t($r('app.string.at_settings_verify_fail_timeout'));
  }
  if (verifyDetailIn(detail, VERIFY_NO_REACH_RES) || /refused|unreachable|no route|EHOSTUNREACH/i.test(detail)) {
    return t($r('app.string.at_settings_verify_fail_noreach'));
  }
  return detail.length > 0 ? detail : t($r('app.string.at_settings_verify_fail_unknown'));
}

// 登录结果行：按 /me 身份档位给诚实文案（ok 显示级别；老控制器/无权限按服务端结论提示）
export function identityLoginTextOf(me: AtMyIdentity): string {
  if (me.state === 'ok') {
    const who: string = me.name.length > 0
      ? me.name
      : (me.userId.length > 0 ? me.userId : t($r('app.string.at_identity_unknown_actor')));
    if (me.hasPermissionLevel) {
      // 产品仅 L1/L2：后端历史 3 归一为 L2，登录结果行不得出现 L3。
      return tf($r('app.string.at_identity_me_ok_level'), who, normalizeRoleLevel(me.permissionLevel));
    }
    return tf($r('app.string.at_identity_me_ok_nolevel'), who);
  }
  if (me.state === 'legacy') {
    return t($r('app.string.at_identity_me_legacy'));
  }
  if (me.state === 'denied') {
    return t($r('app.string.at_identity_me_denied'));
  }
  if (me.state === 'unauthorized') {
    // 401 已按 /me 三分归因给了可操作文案（网关认证 / 每槽鉴权覆盖 Bearer / 被拒）；
    // 无分类细节（如旧/直造身份）落通用「身份被拒绝」。
    return me.error.length > 0 ? me.error : t($r('app.string.at_identity_me_unauthorized'));
  }
  return me.error.length > 0 ? me.error : t($r('app.string.at_identity_me_error_generic'));
}

export function familyTitleText(fi: number): string {
  if (fi === 0) {
    return t($r('app.string.at_settings_matrix_title'));
  }
  if (fi === 1) {
    return t($r('app.string.at_settings_ctrl_title'));
  }
  if (fi === 2) {
    return t($r('app.string.at_settings_sglang_title'));
  }
  return t($r('app.string.at_settings_gateway_title'));
}

// 「当前连接」副标题：connLabel 只认 Matrix 地址；只有 Controller 的配置会得到空串，
// 空副标题看起来像坏数据——如实说明缺的是 Matrix（登录/同步不可用），不显示假的「未配置」。
export function connSubtitleText(conn: AtConnection | null): string {
  if (conn === null) {
    return t($r('app.string.at_st_none'));
  }
  const label: string = connLabel(conn);
  return label.length > 0 ? label : t($r('app.string.at_settings_conn_no_matrix'));
}

export function testRowColorOf(r: AtAddressTestResult): Resource {
  if (!r.ok) {
    return $r('app.color.status_error');
  }
  if (r.httpOk === false) {
    return $r('app.color.status_warning');
  }
  return $r('app.color.status_success');
}

export function testRowTextOf(r: AtAddressTestResult): string {
  if (!r.ok) {
    return r.detail.length > 0 ? `${t($r('app.string.at_settings_test_fail'))}（${r.detail}）`
      : t($r('app.string.at_settings_test_fail'));
  }
  if (r.httpOk === false) {
    return t($r('app.string.at_settings_test_authfail'));
  }
  return r.ms > 0 ? tf($r('app.string.at_settings_test_ms'), r.ms) : t($r('app.string.at_settings_test_ok'));
}

export function rowIsActiveOf(r: AtAddressTestResult, eff: string): boolean {
  return eff.length > 0 && r.url === eff;
}

export function rowIsPinnedOf(r: AtAddressTestResult, pinned: string): boolean {
  return pinned.length > 0 && r.url === pinned;
}

// 插件 connTest.switched {matrix, controller}：本次测试后哪些类型的生效地址变了
export function switchedTargetsText(testRes: AtConnTest | null): string {
  const parts: string[] = [];
  if (testRes !== null && testRes.switchedMatrix) {
    parts.push(`Matrix → ${testRes.effectiveMatrix}`);
  }
  if (testRes !== null && testRes.switchedController) {
    parts.push(`Controller → ${testRes.effectiveController}`);
  }
  return parts.join('；');
}

// 插件 alias 盒绿态的灰尾「 — a、b、c」
export function aliasListSuffix(aliases: string[]): string {
  return ' — ' + aliases.join('、');
}

export function addressModeLabelText(mode: string): string {
  if (mode === 'lan') {
    return t($r('app.string.at_settings_addrmode_lan'));
  }
  if (mode === 'wan') {
    return t($r('app.string.at_settings_addrmode_wan'));
  }
  return t($r('app.string.at_settings_addrmode_auto'));
}

export function appearanceModeLabelText(mode: string): string {
  if (mode === 'dark') {
    return t($r('app.string.at_settings_appearance_dark'));
  }
  if (mode === 'light') {
    return t($r('app.string.at_settings_appearance_light'));
  }
  return t($r('app.string.at_settings_appearance_system'));
}
