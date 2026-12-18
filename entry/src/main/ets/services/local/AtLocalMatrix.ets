/*
 * 本地插件 · Matrix 域（AtLocalMatrix）
 *
 * 移植插件 routers/matrix_api.py 的端点语义（1:1）：
 *   - POST /matrix/upload              multipart file 字段 → /_matrix/media/v3/upload（原样内容类型，
 *                                      60s；≠200 → 502「Matrix 上传失败 HTTP {code}」；单地址不切换）
 *   - GET  /docker-logs/{comp}?tail=N  经 Controller Docker API 反向代理拉容器日志（8 字节头流解析；
 *                                      组件名→容器名映射 + 白名单；401 无管理员 token 专项提示）
 *   - POST /dm                         create-or-reuse DM（m.direct 账号数据复用，否则 createRoom
 *                                      preset=trusted_private_chat；裸 localpart 补本机 server 段）
 *   - GET  /matrix/member/messages     /messages dir=b 翻页（每页 50、≤5 页）按 sender 收集最近消息
 *   - POST /matrix/mark-read           已读回执双写（m.read 事件级 + m.fully_read 读线；
 *                                      批量 room_ids 去重；best-effort 单房间失败不拖垮其余）
 *   - POST /matrix/search              /search 全文检索（Tuwunel 要求 filter 字段必带；
 *                                      房间名取 /sync 聚合缓存，miss 回退房间 ID 截断名）
 *   - GET  /media/{server}/{mediaId}   媒体下载双路径回退（旧 /_matrix/media/v3/download →
 *                                      新 /_matrix/client/v1/media/download；首条 <400 胜出；
 *                                      全 4xx 透传 errcode 诊断）
 *   - GET  /media/proxy?url=           直链代抓（仅 http(s)；服务端同网段可达，CORS/跨域下载兜底）
 *   - POST /notify                     宿主收件箱不存在 → 501
 *
 * 拨号口径与插件一致：单地址端点用 pickAddress（不切换）；多地址端点用 orderedAddresses
 * 逐地址 failover（传输层错误换址、确定性 4xx 立即透传、健康缓存 markWorking）。
 */

import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { AtAddress, AtConnection } from '../ConnectionStore';
import {
  AtResp,
  AtTransportError,
  DialOpts,
  DialResult,
  httpOnce,
  quote,
  baseUrlOf,
  headersForUrl,
  matrixHeaders,
  matrixGet,
  orderedAddresses,
  pickAddress,
  markWorking,
  pinnedNote,
  TIER_MID_MS,
  classifyError,
  utf8ToBytes,
  errorResp,
  jsonOk,
  queryParam,
  resolvedCtlToken
} from './AtLocalCore';
import { cachedRoomNames } from './AtLocalTeams';
import { recOf, arrVal, strVal, numVal } from '../JsonUtil';
import { t, tf } from '../I18n';

// ---------- matrix 拨号（Bearer + 该地址覆盖凭据替换） ----------

// 传输层失败 → null（调用方自行留底错误文案）
// POST/PUT JSON（matrix_client._request 语义：≥400 由调用方判 MatrixError）
async function matrixCall(hsUrl: string, conn: AtConnection, token: string, path: string,
  method: http.RequestMethod, body: string | null, readMs: number): Promise<DialResult | null> {
  try {
    return await httpOnce({
      url: `${baseUrlOf(hsUrl)}${path}`,
      method: method,
      body: body,
      rawBody: null,
      contentType: body !== null ? 'application/json' : null,
      headers: matrixHeaders(hsUrl, conn, token),
      // 插件 matrix_client 标量超时同时覆盖建连与读取（同 matrixGet 口径）
      connectMs: readMs,
      readMs: readMs,
      binary: false
    });
  } catch (e) {
    return null;
  }
}

// 查询串取参（FastAPI 查询参数自动解码语义）
// controller token（插件 _token_or_none 语义：'***'/空 = 未配置）
// ---------- multipart file 字段解析（doAtUpload 自产格式 → 插件 request.form() 语义） ----------

interface MultipartFile {
  filename: string;
  contentType: string;
  data: Uint8Array;
}

function findBytes(hay: Uint8Array, needle: Uint8Array, from: number): number {
  for (let i = from; i <= hay.length - needle.length; i++) {
    let ok: boolean = true;
    for (let j = 0; j < needle.length; j++) {
      if (hay[i + j] !== needle[j]) {
        ok = false;
        break;
      }
    }
    if (ok) {
      return i;
    }
  }
  return -1;
}

// 解析 name="file" 字段（缺 file 字段 / 非 multipart → null；文件名/内容类型缺省按插件口径）
function parseMultipartFile(rawBody: ArrayBuffer, contentType: string): MultipartFile | null {
  const ctLow: string = contentType.toLowerCase();
  if (ctLow.indexOf('multipart/form-data') < 0) {
    return null;
  }
  const bIdx: number = ctLow.indexOf('boundary=');
  if (bIdx < 0) {
    return null;
  }
  let boundary: string = contentType.slice(bIdx + 'boundary='.length).trim();
  if (boundary.length >= 2 && boundary.charAt(0) === '"' && boundary.charAt(boundary.length - 1) === '"') {
    boundary = boundary.slice(1, -1);
  }
  if (boundary.length === 0) {
    return null;
  }
  const bytes: Uint8Array = new Uint8Array(rawBody);
  const head: Uint8Array = utf8ToBytes(`--${boundary}`);
  const sep: Uint8Array = utf8ToBytes(`\r\n--${boundary}`);
  let pos: number = findBytes(bytes, head, 0);
  if (pos < 0) {
    return null;
  }
  pos += head.length;
  // 首部后紧跟 \r\n（标准）或 --（空表单）
  if (pos + 1 < bytes.length && bytes[pos] === 0x0D && bytes[pos + 1] === 0x0A) {
    pos += 2;
  } else {
    return null;
  }
  for (;;) {
    const partEnd: number = findBytes(bytes, sep, pos);
    if (partEnd < 0) {
      return null;
    }
    const part: Uint8Array = bytes.subarray(pos, partEnd);
    const hdrSep: Uint8Array = utf8ToBytes('\r\n\r\n');
    const hdrEnd: number = findBytes(part, hdrSep, 0);
    if (hdrEnd >= 0) {
      const headerText: string = util.TextDecoder.create('utf-8').decodeToString(part.subarray(0, hdrEnd));
      const name: string = formField(headerText, 'name');
      const filename: string = formField(headerText, 'filename');
      if (name === 'file') {
        // 与插件 `(fn or "file").strip() or "file"` 同口径：trim 后仍空（纯空白）= "file"
        const fnTrim: string = filename.trim();
        const data: Uint8Array = part.subarray(hdrEnd + 4).slice();
        return {
          filename: fnTrim.length > 0 ? fnTrim : 'file',
          contentType: partContentType(headerText),
          data: data
        };
      }
    }
    // 下一个 part 起点：分隔符后 -- = 结束；\r\n = 继续
    const after: number = partEnd + sep.length;
    if (after + 1 < bytes.length && bytes[after] === 0x2D && bytes[after + 1] === 0x2D) {
      return null;
    }
    if (after + 1 < bytes.length && bytes[after] === 0x0D && bytes[after + 1] === 0x0A) {
      pos = after + 2;
      continue;
    }
    return null;
  }
}

// Content-Disposition 参数值（name="file" / filename="a b.zip"）
function formField(headerText: string, key: string): string {
  const marker: string = `${key}="`;
  const i: number = headerText.indexOf(marker);
  if (i < 0) {
    return '';
  }
  const rest: string = headerText.slice(i + marker.length);
  const j: number = rest.indexOf('"');
  return j >= 0 ? rest.slice(0, j) : '';
}

// 文件 part 的 Content-Type 头（缺省 application/octet-stream）
function partContentType(headerText: string): string {
  const lines: string[] = headerText.split('\r\n');
  for (const line of lines) {
    if (line.toLowerCase().startsWith('content-type:')) {
      const v: string = line.slice(line.indexOf(':') + 1).trim();
      return v.length > 0 ? v : 'application/octet-stream';
    }
  }
  return 'application/octet-stream';
}

// ---------- docker 日志流解析（上游 Web parseDockerLogs 同款 8 字节头） ----------

const DOCKER_TS_RE = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z?)\s(.*)$/;

function decodeLenient(bytes: Uint8Array): string {
  try {
    const copy: Uint8Array = bytes.slice();
    return util.TextDecoder.create('utf-8').decodeToString(copy);
  } catch (e) {
    let out: string = '';
    for (let i = 0; i < bytes.length; i++) {
      out += String.fromCharCode(bytes[i]);
    }
    return out;
  }
}

function parseDockerStream(bytes: Uint8Array, component: string): Record<string, Object>[] {
  const lines: Record<string, Object>[] = [];
  const dv: DataView = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const n: number = bytes.length;
  let offset: number = 0;
  while (offset + 8 <= n) {
    const stream: number = bytes[offset];
    const size: number = dv.getUint32(offset + 4, false);
    if (size <= 0 || offset + 8 + size > n) {
      break;
    }
    const payload: string = decodeLenient(bytes.subarray(offset + 8, offset + 8 + size));
    const parts: string[] = payload.split('\n');
    for (const raw of parts) {
      if (raw.trim().length === 0) {
        continue;
      }
      const level: string = stream === 2 ? 'error' : 'info';
      const m: RegExpMatchArray | null = raw.match(DOCKER_TS_RE);
      if (m !== null) {
        lines.push({
          'timestamp': m[1],
          'level': level,
          'component': component,
          'message': m[2].replace(/\s+$/, '')
        });
      } else {
        lines.push({
          'timestamp': '',
          'level': level,
          'component': component,
          'message': raw.replace(/\s+$/, '')
        });
      }
    }
    offset += 8 + size;
  }
  return lines;
}

// ---------- 端点 1：POST /matrix/upload ----------

// multipart file 字段 → Matrix media upload（原样内容类型；单地址不切换）
export async function handleMatrixUpload(conn: AtConnection, rawBody: ArrayBuffer | null,
  contentType: string): Promise<AtResp> {
  const token: string = conn.matrix.accessToken.trim();
  const addr: AtAddress | null = pickAddress(conn, 'matrix');
  if (addr === null) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  if (token.length === 0) {
    return errorResp(401, t($r('app.string.at_local_not_logged_in_settings')));
  }
  if (rawBody === null) {
    return errorResp(400, t($r('app.string.at_local_mx_upload_need_multipart')));
  }
  const part: MultipartFile | null = parseMultipartFile(rawBody, contentType);
  if (part === null) {
    return errorResp(400, t($r('app.string.at_local_mx_upload_no_file')));
  }
  if (part.data.length === 0) {
    return errorResp(400, t($r('app.string.at_local_mx_upload_empty')));
  }
  const url: string = `${baseUrlOf(addr)}/_matrix/media/v3/upload?filename=${quote(part.filename, '')}`;
  try {
    // 复制到独立 ArrayBuffer（不经 Uint8Array.buffer 属性，避免跨声明取缓冲的结构性类型告警）
    const raw: ArrayBuffer = new ArrayBuffer(part.data.length);
    new Uint8Array(raw).set(part.data);
    const hd: Record<string, string> = matrixHeaders(addr.url, conn, token);
    const opts: DialOpts = {
      url: url,
      method: http.RequestMethod.POST,
      body: null,
      rawBody: raw,
      contentType: part.contentType,
      headers: hd,
      connectMs: 60000,
      readMs: 60000,
      binary: false
    };
    const resp: DialResult = await httpOnce(opts);
    if (resp.code !== 200) {
      return errorResp(502, tf($r('app.string.at_local_mx_upload_fail'), resp.code));
    }
    const data: Record<string, Object> | null = recOf(JSON.parse(resp.text) as Object);
    const contentUri: string = data !== null ? strVal(data['content_uri'], '') : '';
    if (contentUri.length === 0) {
      return errorResp(502, t($r('app.string.at_local_mx_no_content_uri')));
    }
    const out: Record<string, Object> = {
      'ok': true,
      'content_uri': contentUri,
      'filename': part.filename
    };
    return jsonOk(out);
  } catch (e) {
    return errorResp(502, `${classifyError(e as Error)}${pinnedNote(conn, 'matrix')}`);
  }
}

// ---------- 端点 2：GET /docker-logs/{component}?tail=N ----------

// 组件 → 容器名（上游 Web resolveContainerName 同款映射）
const CONTAINER_MAP: Record<string, string> = {
  'controller': 'agentteams-controller',
  'manager': 'agentteams-manager',
  'matrix': 'agentteams-controller',
  'minio': 'agentteams-controller',
  'higress': 'agentteams-controller'
};

// 经 Controller Docker API 反向代理拉容器日志并解析成行列表
export async function handleDockerLogs(conn: AtConnection, component: string,
  query: string): Promise<AtResp> {
  const ctlToken: string = resolvedCtlToken(conn);
  const token: string = conn.matrix.accessToken.trim();
  const baseHeaders: Record<string, string> = {};
  if (ctlToken.length > 0) {
    baseHeaders['Authorization'] = `Bearer ${ctlToken}`;
  } else if (token.length > 0) {
    baseHeaders['Authorization'] = `Bearer ${token}`;
  }
  const mapped: string | undefined = CONTAINER_MAP[component];
  const container: string = mapped !== undefined ? mapped : component;
  // 容器名白名单：仅字母数字._-（防注入）
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(container)) {
    return errorResp(400, t($r('app.string.at_local_docker_logs_bad_component')));
  }
  let tail: number = parseInt(queryParam(query, 'tail'), 10);
  if (isNaN(tail)) {
    tail = 300;
  }
  tail = Math.max(1, Math.min(tail, 2000));

  // path 与 query 分离：quote 只编码 path，query 原样拼接
  const rawPath: string = `/docker/v1.41/containers/${container}/logs`;
  const queryString: string = `stdout=1&stderr=1&timestamps=1&tail=${tail}`;
  const encoded: string = quote(rawPath, '/._-~');
  const bases: AtAddress[] = orderedAddresses(conn, 'controller');
  if (bases.length === 0) {
    return errorResp(502, t($r('app.string.at_local_ctl_addr_missing')));
  }
  let lastError: string = t($r('app.string.at_local_no_address'));
  for (const base of bases) {
    const h: Record<string, string> = {};
    for (const k of Object.keys(baseHeaders)) {
      h[k] = baseHeaders[k];
    }
    const authH: Record<string, string> = headersForUrl(base.url, conn);
    for (const k of Object.keys(authH)) {
      h[k] = authH[k];
    }
    try {
      const resp: DialResult = await httpOnce({
        url: `${baseUrlOf(base)}${encoded}?${queryString}`,
        method: http.RequestMethod.GET,
        body: null,
        rawBody: null,
        contentType: null,
        headers: h,
        // 超时分级：列表/扫描类中档（原 30s 统一超时降档；UI 15s 轮询兜底）
        connectMs: TIER_MID_MS,
        readMs: TIER_MID_MS,
        binary: true
      });
      if (resp.code === 401 && ctlToken.length === 0) {
        return errorResp(401, t($r('app.string.at_local_docker_logs_token_needed')));
      }
      if (resp.code !== 200) {
        const preview: string = resp.text.slice(0, 200);
        return errorResp(502, `Docker API ${resp.code}` + (preview.length > 0 ? `：${preview}` : ''));
      }
      markWorking('controller', base.url);
      const bytes: ArrayBuffer = resp.bytes !== null ? resp.bytes : new ArrayBuffer(0);
      const lines: Record<string, Object>[] = parseDockerStream(new Uint8Array(bytes), component);
      const out: Record<string, Object> = {
        'ok': true,
        'component': component,
        'container': container,
        'lines': lines
      };
      return jsonOk(out);
    } catch (e) {
      lastError = classifyError(e as Error);
    }
  }
  return errorResp(502, tf($r('app.string.at_local_docker_logs_fetch_fail'), lastError + pinnedNote(conn, 'controller')));
}

// ---------- 端点 3：POST /dm ----------

// m.direct 账号数据复用现有 DM 房间（best-effort：失败返回 ''）
async function existingDirectRoom(addr: AtAddress, conn: AtConnection, token: string,
  mxid: string): Promise<string> {
  try {
    const resp: DialResult | null = await matrixGet(
      addr.url, conn, token,
      `/_matrix/client/v3/user/${quote(mxid, '')}/account_data/m.direct`, 20000);
    if (resp === null || resp.code !== 200) {
      return '';
    }
    const data: Record<string, Object> | null = recOf(JSON.parse(resp.text) as Object);
    if (data === null) {
      return '';
    }
    const rooms: Object[] | null = arrVal(data[mxid]);
    if (rooms === null || rooms.length === 0) {
      return '';
    }
    return typeof rooms[0] === 'string' ? rooms[0] as string : '';
  } catch (e) {
    return '';
  }
}

// create-or-reuse DM（裸 localpart 用本机 server 段补 MXID）
export async function handleDm(conn: AtConnection, body: string): Promise<AtResp> {
  const token: string = conn.matrix.accessToken.trim();
  const addr: AtAddress | null = pickAddress(conn, 'matrix');
  if (addr === null) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  if (token.length === 0) {
    return errorResp(401, t($r('app.string.at_local_not_logged_in_settings')));
  }
  let user: string = '';
  try {
    const data: Record<string, Object> | null = recOf(JSON.parse(body) as Object);
    user = data !== null ? strVal(data['user'], '') : '';
  } catch (e) {
    return errorResp(400, t($r('app.string.at_local_body_json_required')));
  }
  if (user.length === 0) {
    return errorResp(422, t($r('app.string.at_local_dm_user_required')));
  }
  let target: string = user.trim();
  if (!target.startsWith('@')) {
    const me: string = conn.matrix.userId.trim();
    const ci: number = me.indexOf(':');
    const server: string = ci >= 0 ? me.slice(ci + 1) : '';
    if (server.length === 0) {
      return errorResp(400, t($r('app.string.at_local_dm_bad_mxid')));
    }
    target = `@${target}:${server}`;
  }
  try {
    const existing: string = await existingDirectRoom(addr, conn, token, target);
    let result: Record<string, Object>;
    if (existing.length > 0) {
      result = { 'room_id': existing, 'created': false };
    } else {
      const invite: Object[] = [target];
      const createBody: Record<string, Object> = {
        'preset': 'trusted_private_chat',
        'invite': invite,
        'is_direct': true
      };
      const resp: DialResult | null = await matrixCall(
        addr.url, conn, token, '/_matrix/client/v3/createRoom',
        http.RequestMethod.POST, JSON.stringify(createBody), 20000);
      if (resp === null) {
      throw new AtTransportError(0, t($r('app.string.at_local_transport_fail')));
      }
      if (resp.code >= 400) {
        return errorResp(502,
          `Matrix POST /_matrix/client/v3/createRoom -> ${resp.code}: ${resp.text.slice(0, 200)}`);
      }
      const data: Record<string, Object> | null = recOf(JSON.parse(resp.text) as Object);
      result = { 'room_id': data !== null ? strVal(data['room_id'], '') : '', 'created': true };
    }
    const out: Record<string, Object> = { 'ok': true, 'target': target };
    for (const k of Object.keys(result)) {
      out[k] = result[k];
    }
    return jsonOk(out);
  } catch (e) {
    return errorResp(502, `${classifyError(e as Error)}${pinnedNote(conn, 'matrix')}`);
  }
}

// ---------- 端点 4：GET /matrix/member/messages ----------

// 成员最近消息：/messages dir=b 逐页扫（每页 50，≤5 页）按 sender 过滤
export async function handleMemberMessages(conn: AtConnection, roomId: string, sender: string,
  limitRaw: number, maxPagesRaw: number): Promise<AtResp> {
  const token: string = conn.matrix.accessToken.trim();
  const homeservers: AtAddress[] = orderedAddresses(conn, 'matrix');
  if (homeservers.length === 0) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  if (token.length === 0) {
    return errorResp(401, t($r('app.string.at_local_not_logged_in_settings')));
  }
  // 钳位口径与插件 matrix_api.py:393-397 一致：max(1, min(int(x), 上界))——
  // 0/负数收敛到 1（旧写法 `|| 5` 会把 0 当成缺省，与插件边界不符）
  const limitN: number = Math.floor(limitRaw);
  const limit: number = Math.max(1, Math.min(isNaN(limitN) ? 5 : limitN, 20));
  const maxPagesN: number = Math.floor(maxPagesRaw);
  const maxPages: number = Math.max(1, Math.min(isNaN(maxPagesN) ? 6 : maxPagesN, 5));
  const filterQ: string = quote('{"types":["m.room.message"]}', '');
  let fromToken: string = '';
  let lastError: string = t($r('app.string.at_local_no_address'));
  const found: Record<string, Object>[] = [];
  for (let page = 0; page < maxPages; page++) {
    let qs: string = `dir=b&limit=50&filter=${filterQ}`;
    if (fromToken.length > 0) {
      qs += `&from=${quote(fromToken, '')}`;
    }
    const path: string = `/_matrix/client/v3/rooms/${quote(roomId, '')}/messages?${qs}`;
    let payload: Record<string, Object> | null = null;
    for (const hs of homeservers) {
      let resp: DialResult | null = null;
      try {
        resp = await httpOnce({
          url: `${baseUrlOf(hs.url)}${path}`,
          method: http.RequestMethod.GET,
          body: null,
          rawBody: null,
          contentType: null,
          headers: matrixHeaders(hs.url, conn, token),
          connectMs: 12000,
          readMs: 12000,
          binary: false
        });
      } catch (e) {
        lastError = classifyError(e as Error);
        continue;
      }
      if (resp.code >= 400) {
        return errorResp(502,
          tf($r('app.string.at_local_mx_messages_fail'), resp.code, resp.text.slice(0, 200)));
      }
      try {
        payload = recOf(JSON.parse(resp.text) as Object);
      } catch (e) {
        lastError = t($r('app.string.at_local_resp_parse_fail'));
        continue;
      }
      markWorking('matrix', hs.url);
      break;
    }
    if (payload === null) {
      return errorResp(502, tf($r('app.string.at_local_mx_messages_req_fail'), lastError + pinnedNote(conn, 'matrix')));
    }
    const chunk: Object[] | null = arrVal(payload['chunk']);
    if (chunk !== null) {
      for (const evV of chunk) {
        const ev: Record<string, Object> | null = recOf(evV);
        if (ev === null || strVal(ev['type'], '') !== 'm.room.message') {
          continue;
        }
        if (strVal(ev['sender'], '') !== sender) {
          continue;
        }
        const content: Record<string, Object> | null = recOf(ev['content']);
        const body: string = content !== null ? strVal(content['body'], '') : '';
        if (body.length === 0) {
          continue;
        }
        const item: Record<string, Object> = {
          'event_id': strVal(ev['event_id'], ''),
          'sender': sender,
          'body': body.slice(0, 600),
          'origin_server_ts': numVal(ev['origin_server_ts'], 0)
        };
        found.push(item);
        if (found.length >= limit) {
          break;
        }
      }
    }
    if (found.length >= limit) {
      break;
    }
    const end: string = strVal(payload['end'], '');
    if (end.length === 0 || end === fromToken) {
      break;
    }
    fromToken = end;
  }
  const out: Record<string, Object> = { 'ok': true, 'messages': found };
  return jsonOk(out);
}

// ---------- 端点 5：POST /matrix/mark-read ----------

// 房间最新消息 event_id（空房间/无历史 = ''）
async function latestEventId(hsUrl: string, conn: AtConnection, token: string,
  roomId: string): Promise<string> {
  const resp: DialResult | null = await matrixGet(
    hsUrl, conn, token, `/_matrix/client/v3/rooms/${quote(roomId, '')}/messages?dir=b&limit=1`, 20000);
  if (resp === null || resp.code >= 400) {
    return '';
  }
  try {
    const data: Record<string, Object> | null = recOf(JSON.parse(resp.text) as Object);
    const chunk: Object[] | null = data !== null ? arrVal(data['chunk']) : null;
    if (chunk === null || chunk.length === 0) {
      return '';
    }
    const first: Record<string, Object> | null = recOf(chunk[0]);
    return first !== null ? strVal(first['event_id'], '') : '';
  } catch (e) {
    return '';
  }
}

// 已读回执双写：m.read（事件级）+ m.fully_read（读线，清未读 badge）；批量 best-effort
export async function handleMarkRead(conn: AtConnection, body: string): Promise<AtResp> {
  const token: string = conn.matrix.accessToken.trim();
  const userId: string = conn.matrix.userId.trim();
  const homeservers: AtAddress[] = orderedAddresses(conn, 'matrix');
  if (homeservers.length === 0) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  if (token.length === 0) {
    return errorResp(401, t($r('app.string.at_local_not_logged_in_settings')));
  }
  const hs: string = homeservers[0].url;
  let data: Record<string, Object> | null = null;
  try {
    data = recOf(JSON.parse(body) as Object);
  } catch (e) {
    return errorResp(400, t($r('app.string.at_local_body_json_required')));
  }
  const d: Record<string, Object> = data !== null ? data : {};
  // 目标清单：批量 room_ids（去重保序）优先；否则单 room_id（+可选 event_id）
  const targets: string[][] = [];
  const roomIds: Object[] | null = arrVal(d['room_ids']);
  if (roomIds !== null && roomIds.length > 0) {
    const seen: string[] = [];
    for (const v of roomIds) {
      const rid: string = typeof v === 'string' ? v as string : '';
      if (rid.length > 0 && seen.indexOf(rid) < 0) {
        seen.push(rid);
        targets.push([rid, '']);
      }
    }
  } else {
    const rid: string = strVal(d['room_id'], '');
    if (rid.length > 0) {
      targets.push([rid, strVal(d['event_id'], '')]);
    } else {
      return errorResp(400, t($r('app.string.at_local_markread_ids_required')));
    }
  }
  let marked: number = 0;
  let skipped: number = 0;
  const errors: string[] = [];
  for (const pair of targets) {
    const rid: string = pair[0];
    try {
      let eid: string = pair[1];
      if (eid.length === 0) {
        eid = await latestEventId(hs, conn, token, rid);
      }
      if (eid.length === 0) {
        skipped++;
        continue;
      }
      // 错误串带完整路径（插件 _request 口径：Matrix {method} {path} -> {code}: {text[:200]}）
      const readPath: string =
        `/_matrix/client/v3/rooms/${quote(rid, '')}/receipt/m.read/${quote(eid, '')}`;
      const r1: DialResult | null = await matrixCall(
        hs, conn, token, readPath, http.RequestMethod.POST, null, 20000);
      if (r1 === null) {
        throw new AtTransportError(0, t($r('app.string.at_local_transport_fail')));
      }
      if (r1.code >= 400) {
        throw new Error(`Matrix POST ${readPath} -> ${r1.code}: ${r1.text.slice(0, 200)}`);
      }
      if (userId.length > 0) {
        const frBody: Record<string, Object> = { 'event_id': eid };
        const frPath: string =
          `/_matrix/client/v3/user/${quote(userId, '')}/rooms/${quote(rid, '')}/account_data/m.fully_read`;
        const r2: DialResult | null = await matrixCall(
          hs, conn, token, frPath, http.RequestMethod.PUT, JSON.stringify(frBody), 20000);
        if (r2 === null) {
          throw new AtTransportError(0, t($r('app.string.at_local_transport_fail')));
        }
        if (r2.code >= 400) {
          throw new Error(`Matrix PUT ${frPath} -> ${r2.code}: ${r2.text.slice(0, 200)}`);
        }
      }
      marked++;
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      errors.push(`${rid}: ${msg.slice(0, 120)}`);
    }
  }
  const out: Record<string, Object> = {
    'ok': true,
    'marked': marked,
    'skipped': skipped,
    'errors': errors
  };
  return jsonOk(out);
}

// ---------- 端点 6：POST /matrix/search ----------

// 缓存未命中的房间名回退：房间 ID localpart 截断 16 字符
function fallbackRoomName(rid: string): string {
  const ci: number = rid.indexOf(':');
  const short: string = ci >= 0 ? rid.slice(0, ci) : rid;
  return short.length > 16 ? `${short.slice(0, 16)}…` : short;
}

// Matrix /search 全文检索（Tuwunel 要求 filter 字段必带；房间名取 /sync 聚合缓存）
export async function handleMatrixSearch(conn: AtConnection, body: string): Promise<AtResp> {
  const token: string = conn.matrix.accessToken.trim();
  const homeservers: AtAddress[] = orderedAddresses(conn, 'matrix');
  if (homeservers.length === 0) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  if (token.length === 0) {
    return errorResp(401, t($r('app.string.at_local_not_logged_in_settings')));
  }
  let d: Record<string, Object> | null = null;
  try {
    d = recOf(JSON.parse(body) as Object);
  } catch (e) {
    return errorResp(400, t($r('app.string.at_local_body_json_required')));
  }
  const dd: Record<string, Object> = d !== null ? d : {};
  const term: string = strVal(dd['term'], '').trim();
  if (term.length === 0) {
    return errorResp(422, t($r('app.string.at_local_search_term_empty')));
  }
  if (term.length > 200) {
    return errorResp(422, t($r('app.string.at_local_search_term_long')));
  }
  const roomId: string = strVal(dd['roomId'], '');
  const nextBatch: string = strVal(dd['nextBatch'], '');
  // 插件 SearchRequest.limit = Field(default=20, ge=1, le=50)——越界 422 校验失败（非静默钳位）
  const limitV: Object | undefined = dd['limit'];
  let limit: number = 20;
  if (limitV !== undefined) {
    const limitN: number = typeof limitV === 'number' ? limitV as number : NaN;
    if (isNaN(limitN) || !isFinite(limitN) || Math.floor(limitN) !== limitN ||
      limitN < 1 || limitN > 50) {
      return errorResp(422, t($r('app.string.at_local_search_limit_range')));
    }
    limit = limitN;
  }

  const filterRec: Record<string, Object> = roomId.length > 0 ? { 'rooms': [roomId] } : {};
  const groupByItem: Record<string, Object> = { 'key': 'room_id' };
  const groupings: Record<string, Object> = { 'group_by': [groupByItem] };
  const searchBody: Record<string, Object> = {
    'search_term': term,
    'filter': filterRec,
    'order_by': 'recent',
    'groupings': groupings,
    'include_profile': true,
    'limit': limit
  };
  if (nextBatch.length > 0) {
    searchBody['next_batch'] = nextBatch;
  }
  const searchCats: Record<string, Object> = { 'room_events': searchBody };
  const matrixBody: Record<string, Object> = { 'search_categories': searchCats };
  let lastError: string = t($r('app.string.at_local_no_address'));
  let payload: Record<string, Object> | null = null;
  for (const hs of homeservers) {
    let resp: DialResult | null = null;
    try {
      resp = await httpOnce({
        url: `${baseUrlOf(hs.url)}/_matrix/client/v3/search`,
        method: http.RequestMethod.POST,
        body: JSON.stringify(matrixBody),
        rawBody: null,
        contentType: 'application/json',
        headers: matrixHeaders(hs.url, conn, token),
        connectMs: 12000,
        readMs: 12000,
        binary: false
      });
    } catch (e) {
      lastError = classifyError(e as Error);
      continue;
    }
    if (resp.code >= 400) {
      // 404/405 = homeserver 不支持搜索端点——直接透传，不换路
      return errorResp(502,
        tf($r('app.string.at_local_mx_search_fail'), resp.code, resp.text.slice(0, 200)));
    }
    try {
      payload = recOf(JSON.parse(resp.text) as Object);
    } catch (e) {
      lastError = t($r('app.string.at_local_resp_parse_fail'));
      continue;
    }
    markWorking('matrix', hs.url);
    break;
  }
  if (payload === null) {
    return errorResp(502, tf($r('app.string.at_local_mx_search_req_fail'), lastError + pinnedNote(conn, 'matrix')));
  }
  const cats: Record<string, Object> | null = recOf(payload['search_categories']);
  const roomEvents: Record<string, Object> | null = cats !== null ? recOf(cats['room_events']) : null;
  const count: number = roomEvents !== null ? numVal(roomEvents['count'], 0) : 0;
  const next: string = roomEvents !== null ? strVal(roomEvents['next_batch'], '') : '';
  const roomNames: Record<string, string> = cachedRoomNames();
  const results: Record<string, Object>[] = [];
  const rawResults: Object[] | null = roomEvents !== null ? arrVal(roomEvents['results']) : null;
  if (rawResults !== null) {
    for (const itemV of rawResults) {
      const item: Record<string, Object> | null = recOf(itemV);
      const ev: Record<string, Object> | null = item !== null ? recOf(item['result']) : null;
      if (ev === null) {
        continue;
      }
      const content: Record<string, Object> | null = recOf(ev['content']);
      const body: string = content !== null ? strVal(content['body'], '') : '';
      const rid: string = strVal(ev['room_id'], '');
      if (rid.length === 0 || body.length === 0) {
        continue;
      }
      const cached: string | undefined = roomNames[rid];
      const out: Record<string, Object> = {
        'room_id': rid,
        'room_name': cached !== undefined && cached.length > 0 ? cached : fallbackRoomName(rid),
        'event_id': strVal(ev['event_id'], ''),
        'sender': strVal(ev['sender'], ''),
        'body': body.slice(0, 400),
        'origin_server_ts': numVal(ev['origin_server_ts'], 0)
      };
      results.push(out);
    }
  }
  const out: Record<string, Object> = {
    'ok': true,
    'count': count,
    'next_batch': next,
    'results': results
  };
  return jsonOk(out);
}

// ---------- 端点 7：GET /media/{server}/{mediaId} ----------

// 媒体下载双路径回退（Tuwunel 媒体路由构建间漂移：旧 media/v3 → 新 client/v1/media）
export async function handleMediaDownload(conn: AtConnection, server: string,
  mediaId: string): Promise<AtResp> {
  const token: string = conn.matrix.accessToken.trim();
  const addr: AtAddress | null = pickAddress(conn, 'matrix');
  if (addr === null) {
    return errorResp(502, t($r('app.string.at_local_matrix_addr_missing')));
  }
  if (token.length === 0) {
    return errorResp(401, t($r('app.string.at_local_not_logged_in')));
  }
  const base: string = baseUrlOf(addr);
  const encodedMedia: string = quote(mediaId, '/._-~');
  const mediaPaths: string[] = [
    `${base}/_matrix/media/v3/download/${server}/${encodedMedia}`,
    `${base}/_matrix/client/v1/media/download/${server}/${encodedMedia}`
  ];
  const attempts: string[] = [];
  let resp: DialResult | null = null;
  try {
    for (const url of mediaPaths) {
      const r: DialResult = await httpOnce({
        url: url,
        method: http.RequestMethod.GET,
        body: null,
        rawBody: null,
        contentType: null,
        headers: matrixHeaders(addr.url, conn, token),
        connectMs: 60000,
        readMs: 60000,
        binary: true
      });
      if (r.code < 400) {
        resp = r;
        break;
      }
      let errcode: string = '';
      try {
        const j: Record<string, Object> | null = recOf(JSON.parse(r.text) as Object);
        errcode = j !== null ? strVal(j['errcode'], '') : '';
      } catch (e) {
        errcode = '';
      }
      attempts.push(`${url.replace(base, '')}→${r.code}` + (errcode.length > 0 ? ` ${errcode}` : ''));
      resp = r; // 兜底：末次响应（全失败时透传）
    }
  } catch (e) {
    return errorResp(502, tf($r('app.string.at_local_media_download_fail'), classifyError(e as Error) + pinnedNote(conn, 'matrix')));
  }
  if (resp === null || resp.code >= 400) {
    const detail: string =
      tf($r('app.string.at_local_media_dl_detail_prefix'), `${server}/${mediaId.slice(0, 24)}`) +
      attempts.join('；') +
      t($r('app.string.at_local_media_dl_errcode_legend'));
    return errorResp(resp === null ? 502 : resp.code, detail);
  }
  if (resp.bytes !== null) {
    return { responseCode: resp.code, result: resp.bytes, contentType: resp.contentType };
  }
  return { responseCode: resp.code, result: resp.text, contentType: resp.contentType };
}

// ---------- 端点 8：GET /media/proxy?url= ----------

// 直链代抓（仅 http(s)；状态码原样透传——调用方按非 2xx 判错）
export async function handleMediaProxy(conn: AtConnection, query: string): Promise<AtResp> {
  const url: string = queryParam(query, 'url');
  if (!url.startsWith('http://') && !url.startsWith('https://')) {
    return errorResp(400, t($r('app.string.at_local_media_proxy_http_only')));
  }
  try {
    const resp: DialResult = await httpOnce({
      url: url,
      method: http.RequestMethod.GET,
      body: null,
      rawBody: null,
      contentType: null,
      headers: {},
      connectMs: 60000,
      readMs: 60000,
      binary: true
    });
    if (resp.bytes !== null) {
      return { responseCode: resp.code, result: resp.bytes, contentType: resp.contentType };
    }
    return { responseCode: resp.code, result: resp.text, contentType: resp.contentType };
  } catch (e) {
    return errorResp(502, tf($r('app.string.at_local_media_proxy_fail'), classifyError(e as Error)));
  }
}

// ---------- 端点 9：POST /notify ----------

// 宿主收件箱不存在（独立客户端）——前端静默降级
export function handleNotify(): AtResp {
  return errorResp(501, t($r('app.string.at_local_notify_unavailable')));
}
