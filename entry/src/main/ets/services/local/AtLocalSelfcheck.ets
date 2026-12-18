/*
 * 本地插件 · 自检域（AtLocalSelfcheck）
 *
 * 移植插件 selfcheck.py 的分层连通性自检（L0-L4/all，1:1 语义）：
 *   L0 本地环境      独立客户端口径——本地服务就绪 + App 版本（不依赖 QwenPaw，
 *                    无宿主版本门禁，版本行恒绿、只报真实版本）
 *   L1 连通性        逐地址（配置顺序）探测 Matrix /_matrix/client/versions 与
 *                    Controller /healthz（6s；401/403=已连通需鉴权，不是失败；
 *                    首个可达 = 当前生效 + markWorking）
 *   L2 认证与 API    whoami + MXID 一致性 + joined_rooms +（可选）Controller
 *                    projects 双路：L1 管理员 token 正源探测在前，L2 Matrix token
 *                    路径 401 && L1 正源可用 = 预期态（琥珀 ⚠️，不是失败）
 *   L3 房间实连检查  快照 joined_rooms + 基线 /sync 取 since → 逐房 ping
 *                    （[selfcheck] ping 固定文案）→ 单次 45s 长轮询 /sync 收全部回复
 *   L4 端到端        = L3 + 逐房最近 50 条产物消息计数（m.* + url）
 *   all              L0+L1+L2 聚合（L3/L4 涉及房间交互，按需单跑）
 *
 * L1 探测复用 AtLocalConfig 的 probeMatrix/probeController（与 /config/test
 * 同一份实现，不复制）；L2/L3 拨号走 matrix_client 同款语义（Bearer + 按地址
 * 覆盖凭据替换，超时 20s；/sync 长轮询 readTimeout = 轮询时长 + 10s）。
 *
 * 错误文案口径：传输层走 classifyError 中文诊断；Matrix HTTP ≥400 走
 * matrix_client.MatrixError 语义（插件 run_l2 的 except 分支 = 未知错误
 * repr 截 160 字——逐字对齐，不美化）。
 */

import { http } from '@kit.NetworkKit';
import { AtAddress, AtConnection } from '../ConnectionStore';
import {
  DialResult,
  httpOnce,
  quote,
  baseUrlOf,
  headersForUrl,
  matrixHeaders,
  markWorking,
  getWorking,
  classifyError,
  errorResp,
  jsonOk,
  AtResp,
  resolvedCtlToken,
  effectiveControllerToken
} from './AtLocalCore';
import { scopeIdentityOf, scopeLevelOf } from '../team/teamScope';
import {
  WireAuth,
  ProbeRow,
  probeMatrix,
  probeController
} from './AtLocalConfig';
import { recOf, arrVal, strVal } from '../JsonUtil';
// 应用版本单一事实源（与 AppScope/app.json5 versionName 同步）
import { APP_VERSION } from '../AppVersion';
import { t, tf } from '../I18n';

// L3 ping 固定文案（i18n at_self_ping：'[selfcheck] ping' 前缀两语言稳定，供 Agent
// allowlist 放行标记；延迟解析避免模块加载期 resourceManager 未就绪）
function pingText(): string {
  return t($r('app.string.at_self_ping'));
}
const L1_PROBE_TIMEOUT_MS: number = 6000;

// 检查项（hint/ok 缺省省略——FastAPI None 字段序列化同形）
function check(name: string, ok: boolean, detail: string, hint: string, warn: boolean): Record<string, Object> {
  const c: Record<string, Object> = { 'name': name, 'ok': ok, 'detail': detail };
  if (warn) {
    c['warn'] = true;
  }
  if (hint.length > 0) {
    c['hint'] = hint;
  }
  return c;
}

interface MatrixDial {
  code: number;
  text: string;
}

// matrix_client._request 语义：≥400 抛 MatrixError（文案 = 插件 repr 口径）
function matrixErr(method: string, path: string, code: number, text: string): Error {
  const msg: string = `Matrix ${method} ${path} -> ${code}: ${text.slice(0, 200)}`;
  return new Error(`MatrixError('${msg}')`);
}

async function matrixRequest(addr: AtAddress, conn: AtConnection, token: string,
  method: http.RequestMethod, path: string, body: string | null, readMs: number): Promise<MatrixDial> {
  const r: DialResult = await httpOnce({
    url: `${baseUrlOf(addr.url)}${path}`,
    method: method,
    body: body,
    rawBody: null,
    contentType: body !== null ? 'application/json' : null,
    headers: matrixHeaders(addr.url, conn, token),
    // 插件 selfcheck 各 matrix 拨号为标量超时（TIMEOUT=20 / sync wait+10 等），覆盖建连与读取
    connectMs: readMs,
    readMs: readMs,
    binary: false
  });
  return { code: r.code, text: r.text };
}

// 插件 run_l2 except 分支的 detail 口径：_classify_error 对 MatrixError
// 落「未知错误：{repr}」截 160 字
function classifyPy(e: Error): string {
  const m: string = e.message;
  if (m.indexOf('MatrixError') === 0) {
    return tf($r('app.string.at_self_unknown_err'), m).slice(0, 160);
  }
  return classifyError(e);
}

// 生效 homeserver：working 缓存（在配置列表内）→ 首个非空（插件口径）
function workingHomeserver(conn: AtConnection): AtAddress | null {
  const list: AtAddress[] = conn.matrixHomeservers;
  const cached: string = getWorking('matrix');
  if (cached.length > 0) {
    for (const a of list) {
      if (a.url === cached) {
        return a;
      }
    }
  }
  for (const a of list) {
    if (a.url.trim().length > 0) {
      return a;
    }
  }
  return null;
}

function workingController(conn: AtConnection): AtAddress | null {
  const list: AtAddress[] = conn.controllerUrls;
  const cached: string = getWorking('controller');
  if (cached.length > 0) {
    for (const a of list) {
      if (a.url === cached) {
        return a;
      }
    }
  }
  for (const a of list) {
    if (a.url.trim().length > 0) {
      return a;
    }
  }
  return null;
}

// controller 管理员 token（'***'/空 = 未配置）
function txnId(): string {
  const r: number = Math.floor(Math.random() * 0xffffffff);
  return `wb-${Date.now()}-${r.toString(16).padStart(8, '0')}`;
}

// ---------- L0：本地环境（独立客户端诚实口径） ----------

function runL0(): Record<string, Object> {
  const checks: Record<string, Object>[] = [
    check(t($r('app.string.at_self_l0_service_name')), true, t($r('app.string.at_self_l0_service_detail')), '', false),
    check(t($r('app.string.at_self_l0_version_name')), true, tf($r('app.string.at_self_l0_version_detail'), APP_VERSION), '', false)
  ];
  const out: Record<string, Object> = { 'level': 'L0', 'ok': true, 'checks': checks };
  return out;
}

// ---------- L1：连通性（逐地址配置顺序；首个可达 = 当前生效） ----------

async function runL1(conn: AtConnection): Promise<Record<string, Object>> {
  const checks: Record<string, Object>[] = [];
  let allOk: boolean = true;
  const matrixList: AtAddress[] = conn.matrixHomeservers;
  const hsAddrs: AtAddress[] = [];
  for (const a of matrixList) {
    if (a.url.trim().length > 0) {
      hsAddrs.push(a);
    }
  }
  if (hsAddrs.length === 0) {
    checks.push(check(t($r('app.string.at_self_l1_matrix_name')), false, t($r('app.string.at_self_not_configured')),
      t($r('app.string.at_self_l1_matrix_hint')), false));
    allOk = false;
  } else {
    let effective: string = '';
    for (let i = 0; i < hsAddrs.length; i++) {
      const a: AtAddress = hsAddrs[i];
      const au: WireAuth | null = a.auth !== null ? a.auth as WireAuth : null;
      const row: ProbeRow = await probeMatrix(a.url, au, L1_PROBE_TIMEOUT_MS);
      if (row.ok && effective.length === 0) {
        effective = a.url;
        markWorking('matrix', a.url);
      }
      const suffix: string = row.ok && effective === a.url ? t($r('app.string.at_self_working_suffix')) : '';
      checks.push(check(tf($r('app.string.at_self_l1_matrix_row'), i + 1, a.url), row.ok, row.detail + suffix,
        row.ok ? '' : t($r('app.string.at_self_l1_unreachable_hint')), false));
    }
    if (effective.length === 0) {
      allOk = false;
    }
  }
  const cuAddrs: AtAddress[] = [];
  for (const a of conn.controllerUrls) {
    if (a.url.trim().length > 0) {
      cuAddrs.push(a);
    }
  }
  if (cuAddrs.length === 0) {
    checks.push(check('Controller', true, t($r('app.string.at_self_l1_ctl_optional')), '', false));
  } else {
    const token: string = resolvedCtlToken(conn);
    let effective: string = '';
    for (let i = 0; i < cuAddrs.length; i++) {
      const a: AtAddress = cuAddrs[i];
      const au: WireAuth | null = a.auth !== null ? a.auth as WireAuth : null;
      const row: ProbeRow = await probeController(a.url, token, au, L1_PROBE_TIMEOUT_MS);
      if (row.ok && effective.length === 0) {
        effective = a.url;
        markWorking('controller', a.url);
      }
      const suffix: string = row.ok && effective === a.url ? t($r('app.string.at_self_working_suffix')) : '';
      checks.push(check(tf($r('app.string.at_self_l1_ctl_row'), i + 1, a.url), row.ok, row.detail + suffix,
        row.ok ? '' : t($r('app.string.at_self_l1_unreachable_hint')), false));
    }
    if (effective.length === 0) {
      allOk = false;
    }
  }
  const out: Record<string, Object> = { 'level': 'L1', 'ok': allOk, 'checks': checks };
  return out;
}

// ---------- L2：认证与 API ----------

async function runL2(conn: AtConnection): Promise<Record<string, Object>> {
  const token: string = conn.matrix.accessToken.trim();
  const userId: string = conn.matrix.userId.trim();
  const addr: AtAddress | null = workingHomeserver(conn);
  if (addr === null) {
    const out: Record<string, Object> = {
      'level': 'L2', 'ok': false,
      'checks': [check(t($r('app.string.at_self_l2_auth_name')), false, t($r('app.string.at_self_l2_no_addr')),
        t($r('app.string.at_self_l2_no_addr_hint')), false)]
    };
    return out;
  }
  if (token.length === 0) {
    const out: Record<string, Object> = {
      'level': 'L2', 'ok': false,
      'checks': [check(t($r('app.string.at_self_l2_login_name')), false, t($r('app.string.at_self_l2_not_logged_in')),
        t($r('app.string.at_self_l2_not_logged_in_hint')), false)]
    };
    return out;
  }
  const checks: Record<string, Object>[] = [];
  let allOk: boolean = true;

  // whoami + MXID 一致性
  try {
    const r: MatrixDial = await matrixRequest(addr, conn, token,
      http.RequestMethod.GET, '/_matrix/client/v3/account/whoami', null, 20000);
    if (r.code >= 400) {
      throw matrixErr('GET', '/_matrix/client/v3/account/whoami', r.code, r.text);
    }
    const data: Record<string, Object> | null = recOf(JSON.parse(r.text) as Object);
    const whoId: string = data !== null ? strVal(data['user_id'], '') : '';
    const ok: boolean = whoId.length > 0;
    allOk = allOk && ok;
    checks.push(check('Matrix whoami', ok, whoId.length > 0 ? whoId : t($r('app.string.at_self_none')),
      ok ? '' : t($r('app.string.at_self_l2_token_hint')), false));
    if (ok && userId.length > 0 && whoId !== userId) {
      checks.push(check(t($r('app.string.at_self_l2_mxid_name')), false,
        tf($r('app.string.at_self_l2_mxid_mismatch'), userId, whoId), t($r('app.string.at_self_l2_mxid_hint')), false));
      allOk = false;
    }
  } catch (e) {
    allOk = false;
    checks.push(check('Matrix whoami', false, classifyPy(e as Error), t($r('app.string.at_self_l2_tok_unreach_hint')), false));
  }

  // joined_rooms
  try {
    const r: MatrixDial = await matrixRequest(addr, conn, token,
      http.RequestMethod.GET, '/_matrix/client/v3/joined_rooms', null, 20000);
    if (r.code >= 400) {
      throw matrixErr('GET', '/_matrix/client/v3/joined_rooms', r.code, r.text);
    }
    const data: Record<string, Object> | null = recOf(JSON.parse(r.text) as Object);
    const joined: Object[] | null = data !== null ? arrVal(data['joined_rooms']) : null;
    const n: number = joined !== null ? joined.length : 0;
    checks.push(check('joined_rooms', true, tf($r('app.string.at_self_l2_rooms'), n), '', false));
  } catch (e) {
    allOk = false;
    checks.push(check('joined_rooms', false, classifyPy(e as Error), t($r('app.string.at_self_l2_tok_unreach_hint')), false));
  }

  // Controller projects（可选：配置了 Controller 地址才跑）
  const cuAddrs: AtAddress[] = [];
  for (const a of conn.controllerUrls) {
    if (a.url.trim().length > 0) {
      cuAddrs.push(a);
    }
  }
  if (cuAddrs.length > 0) {
    const cua: AtAddress | null = workingController(conn);
    const cuaAddr: AtAddress = cua !== null ? cua : cuAddrs[0];
    const base: string = baseUrlOf(cuaAddr);
    // 身份优先：L1 能力 = 管理员 token 在场 或 身份 ok 且 permissionLevel===1；
    // 有效凭据用 effectiveControllerToken（identity ok → Matrix token；旧控制器 → 管理员 token）。
    const rawAdmin: string = resolvedCtlToken(conn);
    const ctlToken: string = effectiveControllerToken(conn);
    const identityLevel: number = scopeLevelOf(scopeIdentityOf(conn));
    const l1Capable: boolean = rawAdmin.length > 0 || identityLevel === 1;
    const l1Label: string = rawAdmin.length > 0
      ? t($r('app.string.at_self_l2_ctl_l1_primary'))
      : t($r('app.string.at_self_l2_ctl_l1_identity'));
    let l1Ok: boolean = false;
    let l1AllOk: boolean = true;
    const l1Checks: Record<string, Object>[] = [];
    // 14.34：先探 L1 管理员 token 正源，L2 的 401 分支才能判「预期态」
    if (ctlToken.length > 0 && l1Capable) {
      const h1: Record<string, string> = { 'Authorization': `Bearer ${ctlToken}` };
      const ah1: Record<string, string> = headersForUrl(cuaAddr.url, conn);
      for (const k of Object.keys(ah1)) {
        h1[k] = ah1[k];
      }
      try {
        const r1: DialResult = await httpOnce({
          url: `${base}/api/v1/projects`,
          method: http.RequestMethod.GET,
          body: null,
          rawBody: null,
          contentType: null,
          headers: h1,
          connectMs: 15000,
          readMs: 15000,
          binary: false
        });
        const body2: string = r1.text.slice(0, 300);
        if (r1.code === 200) {
          l1Ok = true;
          l1Checks.push(check(l1Label, true,
            rawAdmin.length > 0
              ? t($r('app.string.at_self_l2_admin_ok'))
              : t($r('app.string.at_self_l2_l1_ok')), '', false));
        } else if (r1.code === 500 &&
          (body2.indexOf('mc ') >= 0 || body2.toLowerCase().indexOf('minio') >= 0)) {
          l1AllOk = false;
          l1Checks.push(check(l1Label, false, `HTTP 500: ${body2.slice(0, 200)}`,
            t($r('app.string.at_self_l2_minio_hint')),
            false));
        } else if (r1.code === 401 || r1.code === 403) {
          l1AllOk = false;
          l1Checks.push(check(l1Label, false, `HTTP ${r1.code}`,
            rawAdmin.length > 0
              ? t($r('app.string.at_self_l2_token_expired_hint'))
              : t($r('app.string.at_self_l2_l1_rejected_hint')), false));
        } else {
          l1AllOk = false;
          l1Checks.push(check(l1Label, false,
            `HTTP ${r1.code}: ${body2.slice(0, 200)}`, '', false));
        }
      } catch (e) {
        l1AllOk = false;
        l1Checks.push(check(l1Label, false, classifyPy(e as Error), t($r('app.string.at_self_l2_check_ctl')), false));
      }
    }
    // L2 访问：Matrix token 路径（复合鉴权）；404=接口未部署（区别于 403 权限）
    const h2: Record<string, string> = { 'Authorization': `Bearer ${token}` };
    const ah2: Record<string, string> = headersForUrl(cuaAddr.url, conn);
    for (const k of Object.keys(ah2)) {
      h2[k] = ah2[k];
    }
    try {
      const r2: DialResult = await httpOnce({
        url: `${base}/api/v1/projects`,
        method: http.RequestMethod.GET,
        body: null,
        rawBody: null,
        contentType: null,
        headers: h2,
        connectMs: 10000,
        readMs: 10000,
        binary: false
      });
      if (r2.code === 200) {
        checks.push(check('Controller projects (L2)', true, t($r('app.string.at_self_l2_token_ok')), '', false));
      } else if (r2.code === 404) {
        checks.push(check('Controller projects (L2)', true, t($r('app.string.at_self_l2_404_detail')), '', false));
      } else if (r2.code === 401 && l1Ok) {
        // 预期态：L1 正源已可用 → L2 的 401 是上游权限设计使然（level-1 管理员
        // 走 Matrix token 恒 401）——琥珀 ⚠️，不是失败
        checks.push(check('Controller projects (L2)', true,
          t($r('app.string.at_self_l2_401_expected')),
          t($r('app.string.at_self_l2_401_hint')),
          true));
      } else {
        allOk = false;
        checks.push(check('Controller projects (L2)', false, `HTTP ${r2.code}`,
          t($r('app.string.at_self_l2_403_hint')),
          false));
      }
    } catch (e) {
      allOk = false;
      checks.push(check('Controller projects (L2)', false, classifyPy(e as Error), t($r('app.string.at_self_l2_check_ctl')), false));
    }
    // L1 正源行显示在 L2 行后（探测在前、显示顺序不变）
    if (l1Checks.length > 0) {
      for (const c of l1Checks) {
        checks.push(c);
      }
      allOk = allOk && l1AllOk;
    }
  }
  const out: Record<string, Object> = { 'level': 'L2', 'ok': allOk, 'checks': checks };
  return out;
}

// ---------- L3/L4：房间实连检查（一次 ping 风暴 + 单次 45s 长轮询收全部回复） ----------

interface RoomEntry {
  roomId: string;
  members: number;          // -1 = 未取到
  membersError: string;
  pingOk: boolean;
  pingEventId: string;
  pingError: string;
  replyOk: boolean;
  replySender: string;
  replyBody: string;
  replyDetail: string;
  hasArtifact: boolean;
  artifactOk: boolean;
  artifactDetail: string;
}

function newRoomEntry(roomId: string): RoomEntry {
  const e: RoomEntry = {
    roomId: roomId, members: -1, membersError: '',
    pingOk: false, pingEventId: '', pingError: '',
    replyOk: false, replySender: '', replyBody: '', replyDetail: '',
    hasArtifact: false, artifactOk: false, artifactDetail: ''
  };
  return e;
}

function roomEntryToJson(e: RoomEntry): Record<string, Object> {
  const r: Record<string, Object> = {
    'room_id': e.roomId,
    'ping_ok': e.pingOk
  };
  if (e.members >= 0) {
    r['members'] = e.members;
  } else if (e.membersError.length > 0) {
    r['members_error'] = e.membersError;
  }
  if (e.pingOk) {
    r['ping_event_id'] = e.pingEventId;
  } else if (e.pingError.length > 0) {
    r['ping_error'] = e.pingError;
  }
  const reply: Record<string, Object> = { 'ok': e.replyOk };
  if (e.replyOk) {
    reply['sender'] = e.replySender;
    reply['body'] = e.replyBody;
  } else {
    reply['detail'] = e.replyDetail;
  }
  r['reply'] = reply;
  if (e.hasArtifact) {
    const art: Record<string, Object> = { 'ok': e.artifactOk, 'detail': e.artifactDetail };
    r['artifact'] = art;
  }
  return r;
}

async function runL3L4(conn: AtConnection, includeArtifact: boolean): Promise<Record<string, Object>> {
  const level: string = includeArtifact ? 'L4' : 'L3';
  const token: string = conn.matrix.accessToken.trim();
  const userId: string = conn.matrix.userId.trim();
  const addr: AtAddress | null = workingHomeserver(conn);
  if (addr === null || token.length === 0) {
    const out: Record<string, Object> = {
      'level': level, 'ok': false, 'rooms': [],
      'checks': [check(t($r('app.string.at_self_ping_prereq_name')), false, t($r('app.string.at_self_ping_prereq_detail')),
        t($r('app.string.at_self_ping_prereq_hint')), false)]
    };
    return out;
  }
  const base: string = baseUrlOf(addr);

  // 1. 快照房间 + 基线 sync token
  let rooms: string[] = [];
  let since: string = '';
  try {
    const rr: MatrixDial = await matrixRequest(addr, conn, token,
      http.RequestMethod.GET, '/_matrix/client/v3/joined_rooms', null, 20000);
    if (rr.code >= 400) {
      throw matrixErr('GET', '/_matrix/client/v3/joined_rooms', rr.code, rr.text);
    }
    const data: Record<string, Object> | null = recOf(JSON.parse(rr.text) as Object);
    const ids: Object[] | null = data !== null ? arrVal(data['joined_rooms']) : null;
    if (ids !== null) {
      for (const v of ids) {
        if (typeof v === 'string') {
          rooms.push(v as string);
        }
      }
    }
    const sb: MatrixDial = await matrixRequest(addr, conn, token,
      http.RequestMethod.GET, '/_matrix/client/v3/sync?timeout=0', null, 10000);
    if (sb.code >= 400) {
      throw matrixErr('GET', '/sync', sb.code, sb.text);
    }
    const sdata: Record<string, Object> | null = recOf(JSON.parse(sb.text) as Object);
    since = sdata !== null ? strVal(sdata['next_batch'], '') : '';
  } catch (e) {
    const out: Record<string, Object> = {
      'level': level, 'ok': false, 'rooms': [],
      'checks': [check(t($r('app.string.at_self_ping_preflight_name')), false, classifyPy(e as Error),
        t($r('app.string.at_self_ping_preflight_hint')), false)]
    };
    return out;
  }

  // 2. 逐房 ping（best-effort，逐房记状态）
  const entries: RoomEntry[] = [];
  for (const rid of rooms) {
    const entry: RoomEntry = newRoomEntry(rid);
    // 房间成员（joined 计数）
    try {
      const mr: MatrixDial = await matrixRequest(addr, conn, token,
        http.RequestMethod.GET, `/_matrix/client/v3/rooms/${rid}/joined_members`, null, 20000);
      if (mr.code >= 400) {
        throw matrixErr('GET', '/joined_members', mr.code, mr.text);
      }
      const mdata: Record<string, Object> | null = recOf(JSON.parse(mr.text) as Object);
      const joined: Record<string, Object> | null = mdata !== null ? recOf(mdata['joined']) : null;
      entry.members = joined !== null ? Object.keys(joined).length : 0;
    } catch (e) {
      entry.membersError = classifyPy(e as Error);
    }
    // ping
    try {
      const pr: MatrixDial = await matrixRequest(addr, conn, token,
        http.RequestMethod.PUT,
        `/_matrix/client/v3/rooms/${rid}/send/m.room.message/${txnId()}`,
        JSON.stringify({ 'msgtype': 'm.text', 'body': pingText() }), 20000);
      if (pr.code >= 400) {
        throw matrixErr('PUT', '/send/m.room.message', pr.code, pr.text);
      }
      const pdata: Record<string, Object> | null = recOf(JSON.parse(pr.text) as Object);
      entry.pingOk = true;
      entry.pingEventId = pdata !== null ? strVal(pdata['event_id'], '') : '';
    } catch (e) {
      entry.pingError = classifyPy(e as Error);
    }
    entries.push(entry);
  }

  // 3. 单次 45s 长轮询：一窗收全部房间回复（不逐房串行等待）
  try {
    let syncPath: string = '/_matrix/client/v3/sync?timeout=45000';
    if (since.length > 0) {
      syncPath += `&since=${quote(since, '')}`;
    }
    const sr: MatrixDial = await matrixRequest(addr, conn, token,
      http.RequestMethod.GET, syncPath, null, 55000);
    if (sr.code >= 400) {
      throw matrixErr('GET', '/sync', sr.code, sr.text);
    }
    const sdata: Record<string, Object> | null = recOf(JSON.parse(sr.text) as Object);
    const roomsRec: Record<string, Object> | null = sdata !== null ? recOf(sdata['rooms']) : null;
    const join: Record<string, Object> | null = roomsRec !== null ? recOf(roomsRec['join']) : null;
    for (const entry of entries) {
      const roomRec: Record<string, Object> | null = join !== null ? recOf(join[entry.roomId]) : null;
      const timeline: Record<string, Object> | null = roomRec !== null ? recOf(roomRec['timeline']) : null;
      const events: Object[] | null = timeline !== null ? arrVal(timeline['events']) : null;
      let last: Record<string, Object> | null = null;
      if (events !== null) {
        for (const evV of events) {
          const ev: Record<string, Object> | null = recOf(evV);
          if (ev === null) {
            continue;
          }
          if (strVal(ev['type'], '') !== 'm.room.message') {
            continue;
          }
          if (strVal(ev['sender'], '') === userId) {
            continue;
          }
          last = ev;
        }
      }
      if (last !== null) {
        const content: Record<string, Object> | null = recOf(last['content']);
        entry.replyOk = true;
        entry.replySender = strVal(last['sender'], '');
        entry.replyBody = (content !== null ? strVal(content['body'], '') : '').slice(0, 80);
      } else {
        entry.replyOk = false;
        entry.replyDetail = t($r('app.string.at_self_ping_no_reply'));
      }
    }
  } catch (e) {
    const msg: string = classifyPy(e as Error);
    for (const entry of entries) {
      entry.replyOk = false;
      entry.replyDetail = msg;
    }
  }

  // 4. L4 追加：逐房最近 50 条产物消息计数（m.* + url）
  if (includeArtifact) {
    for (const entry of entries) {
      try {
        const mr: MatrixDial = await matrixRequest(addr, conn, token,
          http.RequestMethod.GET,
          `/_matrix/client/v3/rooms/${entry.roomId}/messages?dir=b&limit=50`, null, 15000);
        if (mr.code === 200) {
          const data: Record<string, Object> | null = recOf(JSON.parse(mr.text) as Object);
          const chunk: Object[] | null = data !== null ? arrVal(data['chunk']) : null;
          let fileCount: number = 0;
          if (chunk !== null) {
            for (const evV of chunk) {
              const ev: Record<string, Object> | null = recOf(evV);
              if (ev === null || strVal(ev['type'], '') !== 'm.room.message') {
                continue;
              }
              const content: Record<string, Object> | null = recOf(ev['content']);
              if (content === null) {
                continue;
              }
              const msgtype: string = strVal(content['msgtype'], '');
              const url: string = strVal(content['url'], '');
              if (msgtype.startsWith('m.') && url.length > 0) {
                fileCount++;
              }
            }
          }
          entry.hasArtifact = true;
          entry.artifactOk = fileCount > 0;
          entry.artifactDetail = fileCount > 0
            ? tf($r('app.string.at_self_l4_artifacts'), fileCount)
            : t($r('app.string.at_self_l4_no_artifacts'));
        } else {
          entry.hasArtifact = true;
          entry.artifactOk = false;
          entry.artifactDetail = `messages API HTTP ${mr.code}`;
        }
      } catch (e) {
        entry.hasArtifact = true;
        entry.artifactOk = false;
        entry.artifactDetail = classifyPy(e as Error);
      }
    }
  }

  const roomsOut: Record<string, Object>[] = [];
  let overallOk: boolean = true;
  for (const entry of entries) {
    roomsOut.push(roomEntryToJson(entry));
    if (!entry.pingOk || !entry.replyOk) {
      overallOk = false;
    }
  }
  const out: Record<string, Object> = { 'level': level, 'ok': overallOk, 'rooms': roomsOut, 'checks': [] };
  return out;
}

// ---------- 入口：POST /selfcheck/{level} ----------

export async function handleSelfcheck(conn: AtConnection, level: string): Promise<AtResp> {
  let data: Record<string, Object>;
  if (level === 'l0') {
    data = runL0();
  } else if (level === 'l1') {
    data = await runL1(conn);
  } else if (level === 'l2') {
    data = await runL2(conn);
  } else if (level === 'l3') {
    data = await runL3L4(conn, false);
  } else if (level === 'l4') {
    data = await runL3L4(conn, true);
  } else if (level === 'all') {
    const l0: Record<string, Object> = runL0();
    const l1: Record<string, Object> = await runL1(conn);
    const l2: Record<string, Object> = await runL2(conn);
    const ok: boolean = l0['ok'] === true && l1['ok'] === true && l2['ok'] === true;
    const summary: Record<string, Object> = {
      'L0': l0['ok'] === true ? '✅' : '❌',
      'L1': l1['ok'] === true ? '✅' : '❌',
      'L2': l2['ok'] === true ? '✅' : '❌'
    };
    const levels: Object[] = [l0, l1, l2];
    data = { 'ok': ok, 'levels': levels, 'summary': summary };
  } else {
    return errorResp(400, 'unknown level (l0-l4/all)');
  }
  return jsonOk(data);
}
