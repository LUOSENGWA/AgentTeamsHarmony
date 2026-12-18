/*
 * 技能中心（Skills）数据层 —— 对齐 Web components/SkillCenter.tsx 的取数契约：
 *   - GET /controller/api/v1/skills[?team=]            技能目录（L2 必带 ?team=；404 = 版本门）
 *   - GET /controller/api/v1/workers/{n}/skills        运行时物化层技能（404 = 端点未含/无权限）
 *   - PUT /controller/api/v1/workers/{n}/skills/{s}/preload  预加载开关（403/404/502 分场景）
 *   - PUT /controller/api/v1/workers/{n}  {skills:[...]}  分配层整字段替换（PUT 合并语义）
 *   - PUT /controller/api/v1/workers/{n}  {mcpServers:[...]}  MCP 整字段替换（空 transport 不传）
 *   - POST /controller/api/v1/skills  (multipart: scope/team/file)  上传技能包（422 = skillscan 拦截）
 *   - GET /controller/api/v1/skills/{n}/download  下载技能包（zip；404 = 端点未合并）
 * 全部经 QwenPaw 插件代理（doAtRequest / doAtUpload），与 Web requestJson 同一契约。
 * 上传走 FormData（不是 JSON）；「新建自定义技能」在前端把 SKILL.md 打成 zip。
 */

import { http } from '@kit.NetworkKit';
import { doAtRequest, doAtUpload, doAtRequestBinary, okOf, jsonOf, AtRequestError } from './ConnectionService';
import { utf8ToBytes } from './local/AtLocalCore';
import { AtConnection } from './ConnectionStore';
import { objOf, strOf, boolOf, strArrOf } from './JsonUtil';
import { t } from './I18n';
import { McpServerInfo } from './AtTeam';
import { AT_CTRL } from './team/teamTypes';

// 运行时「物化层」技能（容器内实际装载；与 CRD 分配层 WorkerInfo.skills 可不同步）
export class WorkerRuntimeSkill {
  name: string = '';
  enabled: boolean = true;
  preload: boolean = false;
  description: string = '';
  versionText: string = '';
  source: string = '';
  emoji: string = '';
  channels: string[] = [];
}

function parseWorkerSkill(o: Record<string, Object>): WorkerRuntimeSkill {
  const s: WorkerRuntimeSkill = new WorkerRuntimeSkill();
  s.name = strOf(o, 'name', '');
  s.enabled = boolOf(o, 'enabled', true);
  s.preload = boolOf(o, 'preload', false);
  s.description = strOf(o, 'description', '');
  s.versionText = strOf(o, 'version_text', '');
  s.source = strOf(o, 'source', '');
  s.emoji = strOf(o, 'emoji', '');
  s.channels = strArrOf(o, 'channels');
  return s;
}

// 物化层结果三态：off = 404（端点未含 / 身份无权限 / Worker 未装载）；error = 其它失败
// （export = WorkerSkillMatrixPanel 面板侧按 off/error 分支消费；SkillsPage 不受影响）
export class WorkerSkillsResult {
  off: boolean = false;
  error: string = '';
  skills: WorkerRuntimeSkill[] = [];
}

// 与共享 HttpErrorText.httpDetailOf 语义不等价：除 `detail` 外还回退顶层 `message` /
// `error` 键（多形状错误体）；保留本地实现，不强行合并。
function detailOf(resp: http.HttpResponse): string {
  try {
    const data: Record<string, Object> = jsonOf(resp);
    for (const key of ['detail', 'message', 'error']) {
      const v: Object = data[key];
      if (typeof v === 'string' && (v as string).length > 0) {
        return v as string;
      }
    }
  } catch (e) {
    // 非 JSON 错误体
  }
  return '';
}

// GET /workers/{n}/skills（404 → off；其它非 2xx → error）
export async function fetchWorkerSkills(conn: AtConnection, name: string): Promise<WorkerSkillsResult> {
  const out: WorkerSkillsResult = new WorkerSkillsResult();
  let resp: http.HttpResponse;
  try {
    resp = await doAtRequest(`${AT_CTRL}/workers/${encodeURIComponent(name)}/skills`,
      http.RequestMethod.GET, null, conn);
  } catch (e) {
    out.error = e instanceof Error ? e.message : String(e);
    return out;
  }
  if (resp.responseCode === 404) {
    out.off = true;
    return out;
  }
  if (!okOf(resp)) {
    const detail: string = detailOf(resp);
    out.error = detail.length > 0 ? `HTTP ${resp.responseCode}: ${detail}` : `HTTP ${resp.responseCode}`;
    return out;
  }
  try {
    const data: Object = resp.result;
    const items: WorkerRuntimeSkill[] = [];
    if (typeof data === 'string') {
      const parsed: Object = JSON.parse(data as string);
      if (Array.isArray(parsed)) {
        for (const item of parsed as Object[]) {
          const rec: Record<string, Object> | null = objOf(item);
          if (rec !== null) {
            items.push(parseWorkerSkill(rec));
          }
        }
      } else {
        const rec: Record<string, Object> | null = objOf(parsed);
        if (rec !== null) {
          const raw: Object = rec['skills'];
          if (Array.isArray(raw)) {
            for (const item of raw as Object[]) {
              const r2: Record<string, Object> | null = objOf(item);
              if (r2 !== null) {
                items.push(parseWorkerSkill(r2));
              }
            }
          }
        }
      }
    }
    out.skills = items;
  } catch (e) {
    out.error = e instanceof Error ? e.message : String(e);
  }
  return out;
}

// PUT /workers/{n}/skills/{s}/preload；错误分场景由调用方按 AtRequestError 的 HTTP 码区分
export async function setWorkerSkillPreload(conn: AtConnection, worker: string, skill: string,
  preload: boolean): Promise<void> {
  const body: Record<string, Object> = {};
  body['preload'] = preload;
  const path: string = `${AT_CTRL}/workers/${encodeURIComponent(worker)}/skills/${encodeURIComponent(skill)}/preload`;
  const resp: http.HttpResponse =
    await doAtRequest(path, http.RequestMethod.PUT, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    const detail: string = detailOf(resp);
    throw new AtRequestError(detail.length > 0 ? `HTTP ${resp.responseCode}: ${detail}` : `HTTP ${resp.responseCode}`);
  }
}

// PUT /workers/{n} {mcpServers:[...]}（整字段替换；空 transport 字段剔除，服务端默认 http）
export async function updateWorkerMcp(conn: AtConnection, name: string,
  servers: McpServerInfo[]): Promise<void> {
  const items: Record<string, Object>[] = [];
  for (const m of servers) {
    if (m.name.trim().length === 0) {
      continue;
    }
    const item: Record<string, Object> = {};
    item['name'] = m.name;
    item['url'] = m.url;
    if (m.transport.length > 0) {
      item['transport'] = m.transport;
    }
    items.push(item);
  }
  const body: Record<string, Object> = {};
  body['mcpServers'] = items;
  const resp: http.HttpResponse = await doAtRequest(`${AT_CTRL}/workers/${encodeURIComponent(name)}`,
    http.RequestMethod.PUT, JSON.stringify(body), conn);
  if (!okOf(resp)) {
    const detail: string = detailOf(resp);
    throw new AtRequestError(detail.length > 0 ? `HTTP ${resp.responseCode}: ${detail}` : `HTTP ${resp.responseCode}`);
  }
}

// 技能包上传结果（Web: {ok,status,detail?,name?,files?,scan?}）
export class SkillUploadResult {
  ok: boolean = false;
  name: string = '';
  files: number = 0;
  scanStatus: string = '';
  failText: string = '';
}

// POST /skills（multipart: scope=team / team / file=zip）；422 = skillscan 拦截（detail 透出）
export async function uploadTeamSkill(conn: AtConnection, team: string,
  fileName: string, fileBytes: Uint8Array): Promise<SkillUploadResult> {
  const out: SkillUploadResult = new SkillUploadResult();
  const fields: Record<string, string> = {};
  fields['scope'] = 'team';
  if (team.length > 0) {
    fields['team'] = team;
  }
  let resp: http.HttpResponse;
  try {
    resp = await doAtUpload(`${AT_CTRL}/skills`, fields, fileName, fileBytes, 'application/zip', conn);
  } catch (e) {
    out.failText = e instanceof Error ? e.message : String(e);
    return out;
  }
  if (!okOf(resp)) {
    const detail: string = detailOf(resp);
    out.failText = detail.length > 0 ? `HTTP ${resp.responseCode}: ${detail}` : `HTTP ${resp.responseCode}`;
    return out;
  }
  try {
    const data: Record<string, Object> = jsonOf(resp);
    out.ok = boolOf(data, 'ok', true);
    out.name = strOf(data, 'name', '');
    const rawFiles: Object = data['files'];
    if (typeof rawFiles === 'number') {
      out.files = rawFiles as number;
    }
    const scan: Record<string, Object> | null = objOf(data['scan'] as Object);
    if (scan !== null) {
      out.scanStatus = strOf(scan, 'status', '');
    }
  } catch (e) {
    // 2xx 但响应体非 JSON（反代页/空体）= 假成功——如实报失败，ok 保持 false
    out.failText = e instanceof Error ? e.message : String(e);
  }
  return out;
}

// GET /skills/{n}/download（zip 二进制；L2 带 ?team=）；404 = 端点未合并（调用方出 info 提示）
export async function downloadSkillZip(conn: AtConnection, name: string,
  team: string): Promise<Uint8Array> {
  const query: string = team.length > 0 ? `?team=${encodeURIComponent(team)}` : '';
  const path: string = `${AT_CTRL}/skills/${encodeURIComponent(name)}/download${query}`;
  const resp: http.HttpResponse = await doAtRequestBinary(path, conn);
  if (!okOf(resp)) {
    throw new AtRequestError(`HTTP ${resp.responseCode}`);
  }
  const buf: ArrayBuffer = resp.result as ArrayBuffer;
  return new Uint8Array(buf);
}

// ---------- 新建自定义技能：SKILL.md → stored zip（纯函数，无压缩） ----------

let crcTable: Uint32Array | null = null;

function crcTableOf(): Uint32Array {
  if (crcTable !== null) {
    return crcTable;
  }
  const table: Uint32Array = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c: number = n;
    for (let k = 0; k < 8; k++) {
      c = (c & 1) === 1 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[n] = c;
  }
  crcTable = table;
  return table;
}

function crc32Of(bytes: Uint8Array): number {
  const table: Uint32Array = crcTableOf();
  let c: number = 0xFFFFFFFF;
  for (let i = 0; i < bytes.length; i++) {
    c = table[(c ^ bytes[i]) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) >>> 0;
}

function u16le(buf: Uint8Array, at: number, v: number): void {
  buf[at] = v & 0xFF;
  buf[at + 1] = (v >>> 8) & 0xFF;
}

function u32le(buf: Uint8Array, at: number, v: number): void {
  buf[at] = v & 0xFF;
  buf[at + 1] = (v >>> 8) & 0xFF;
  buf[at + 2] = (v >>> 16) & 0xFF;
  buf[at + 3] = (v >>> 24) & 0xFF;
}

// 单文件 stored zip（SKILL.md）——Web 端 fflate zipSync 的无压缩等价物
export function buildSkillZip(skillMd: string): Uint8Array {
  const data: Uint8Array = utf8ToBytes(skillMd);
  const nameBytes: Uint8Array = utf8ToBytes('SKILL.md');
  const crc: number = crc32Of(data);
  // 本地文件头 30 + 名 + 数据 + 中央目录 46 + 名 + EOCD 22
  const total: number = 30 + nameBytes.length + data.length + 46 + nameBytes.length + 22;
  const out: Uint8Array = new Uint8Array(total);
  let p: number = 0;
  // 本地文件头（方法 0 = stored）
  u32le(out, p, 0x04034B50);
  u16le(out, p + 4, 20);
  u16le(out, p + 6, 0x0800);
  u16le(out, p + 8, 0);
  u16le(out, p + 10, 0);
  u16le(out, p + 12, 0);
  u32le(out, p + 14, crc);
  u32le(out, p + 18, data.length);
  u32le(out, p + 22, data.length);
  u16le(out, p + 26, nameBytes.length);
  u16le(out, p + 28, 0);
  p += 30;
  out.set(nameBytes, p);
  p += nameBytes.length;
  out.set(data, p);
  p += data.length;
  // 中央目录
  u32le(out, p, 0x02014B50);
  u16le(out, p + 4, 20);
  u16le(out, p + 6, 20);
  u16le(out, p + 8, 0x0800);
  u16le(out, p + 10, 0);
  u16le(out, p + 12, 0);
  u16le(out, p + 14, 0);
  u32le(out, p + 16, crc);
  u32le(out, p + 20, data.length);
  u32le(out, p + 24, data.length);
  u16le(out, p + 28, nameBytes.length);
  for (let i = 0; i < 12; i++) {
    out[p + 30 + i] = 0;
  }
  u32le(out, p + 42, 0);
  p += 46;
  out.set(nameBytes, p);
  p += nameBytes.length;
  // EOCD
  u32le(out, p, 0x06054B50);
  u16le(out, p + 4, 0);
  u16le(out, p + 6, 0);
  u16le(out, p + 8, 1);
  u16le(out, p + 10, 1);
  const cdSize: number = 46 + nameBytes.length;
  u32le(out, p + 12, cdSize);
  u32le(out, p + 16, 30 + nameBytes.length + data.length);
  u16le(out, p + 20, 0);
  return out;
}

// SKILL.md 文本拼装（Web buildSkillMd 同形状：description 空回退 name，
// body 空回退 `# {name}\n` 标题行）
export function buildSkillMd(name: string, description: string, body: string): string {
  const desc: string = description.length > 0 ? description : name;
  const content: string = body.trim().length > 0 ? body.trim() : `# ${name}\n`;
  return `---\nname: ${name}\ndescription: ${desc}\n---\n\n${content}\n`;
}

// 技能名校验（Web: /^[a-z0-9][a-z0-9-]{0,63}$/）
export function isValidSkillName(name: string): boolean {
  return /^[a-z0-9][a-z0-9-]{0,63}$/.test(name);
}

// ── 技能矩阵纯函数（WorkerSkillMatrixPanel 消费；node 镜像自测
// 与 toolToggleMessage 先例同款口径）──

// 编辑候选全集 = 已分配 ∪ 目录（Web SkillCenter skillColumns 同款并集口径：
// 已分配但不在目录里的技能必须出现在候选中，否则整字段替换保存会把它们弄丢）。
// 排序去重 → 稳定 diff/渲染序。
export function skillMatrixCandidates(assigned: string[], catalogNames: string[]): string[] {
  const seen: Set<string> = new Set<string>();
  const out: string[] = [];
  for (const n of assigned) {
    if (n.length > 0 && !seen.has(n)) {
      seen.add(n);
      out.push(n);
    }
  }
  for (const n of catalogNames) {
    if (n.length > 0 && !seen.has(n)) {
      seen.add(n);
      out.push(n);
    }
  }
  out.sort();
  return out;
}

// 分配层整字段替换 diff（保存成功后内联提示用：新增/删除/不变）。
// 整字段替换语义：next 是服务端将持有的全集，不是合并补丁。
export class SkillAssignDiff {
  added: string[] = [];
  removed: string[] = [];
  unchanged: string[] = [];
}

export function skillAssignDiff(oldSkills: string[], nextSkills: string[]): SkillAssignDiff {
  const out: SkillAssignDiff = new SkillAssignDiff();
  for (const n of nextSkills) {
    if (!oldSkills.includes(n)) {
      out.added.push(n);
    }
  }
  for (const n of oldSkills) {
    if (nextSkills.includes(n)) {
      out.unchanged.push(n);
    } else {
      out.removed.push(n);
    }
  }
  out.added.sort();
  out.removed.sort();
  out.unchanged.sort();
  return out;
}

// 保存成功摘要纯函数（新增/删除/不变三分支；零改动 = 单独文案，避免
// 「+0 −0 =0」噪声）
export function skillAssignDiffSummary(d: SkillAssignDiff): string {
  if (d.added.length === 0 && d.removed.length === 0) {
    return t($r('app.string.at_skmatrix_diff_none'));
  }
  return `${t($r('app.string.at_skmatrix_diff_prefix'))}`
    + `+${d.added.length} −${d.removed.length} =${d.unchanged.length}`;
}

// preload 终态文案（字段 × 终态严格一致，F3 口径「关 preload 不得显示已开启」；
// ArkTS t() 不做 {w} 替换 → `${skill} ${suffix}` 合成，与 Web 1:1）
export function preloadToggleMessage(skill: string, on: boolean): string {
  return `${skill} ${t(on ? $r('app.string.at_skmatrix_preload_on') : $r('app.string.at_skmatrix_preload_off'))}`;
}

// ── 保留值契约（1:1 移植插件 lib/workerDetailGate.ts，#1477 上游设计）：PUT 是整字段替换，提交列表 = merge(已读存量,
// 编辑值)——存量项不得丢。已知契约副作用：取消勾选存量项再保存，服务端
// 仍保留该项（并集/同名合并恢复），行保持 dirty 直至「重置」。
// 写前读门（detailState/mcpState 非 ready 禁写）由壳侧执行。──

// skills 合并：并集去重，existing 序在前
export function mergeSkillList(existing: string[], edited: string[]): string[] {
  const seen: Set<string> = new Set<string>();
  const out: string[] = [];
  for (const s of existing) {
    if (!seen.has(s)) {
      seen.add(s);
      out.push(s);
    }
  }
  for (const s of edited) {
    if (!seen.has(s)) {
      seen.add(s);
      out.push(s);
    }
  }
  return out;
}

function mcpNameOf(m: McpServerInfo): string {
  return m.name.trim();
}

// mcp 合并：按 name 去重——existing 序保留；同名项以 edited 覆盖（用户
// 编辑生效）；edited 新增项追加；无名条目原样保留（不参与去重）
export function mergeMcpList(existing: McpServerInfo[], edited: McpServerInfo[]): McpServerInfo[] {
  const out: McpServerInfo[] = [];
  const indexOfName: Map<string, number> = new Map<string, number>();
  for (const m of existing) {
    const n: string = mcpNameOf(m);
    if (n.length === 0) {
      out.push(m);
      continue;
    }
    if (indexOfName.has(n)) {
      continue;
    }
    indexOfName.set(n, out.length);
    out.push(m);
  }
  for (const m of edited) {
    const n: string = mcpNameOf(m);
    if (n.length === 0) {
      out.push(m);
      continue;
    }
    const i: number | undefined = indexOfName.get(n);
    if (i === undefined) {
      indexOfName.set(n, out.length);
      out.push(m);
    } else {
      out[i] = m;
    }
  }
  return out;
}
