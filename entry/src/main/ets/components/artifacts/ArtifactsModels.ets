/*
 * 团队产物页领域模块（拆分自 pages/ArtifactsPage.ets）：
 * 文件类型常量/扩展名集合、纯函数（扩展名/时间/大小/截断/派生列表）、
 * 数据类（项目元/文件条目/来源分组）、树列宽持久化、取数降级分类。
 * 无 UI 依赖（仅 i18n 文案与 service 类型），供页面与各部件组件共用。
 */
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { t, tf } from '../../services/I18n';
import { accentColor } from '../../theme/Accent';
import { strOf } from '../../services/JsonUtil';
import { projectKeyOf, ownerTeamIdOf } from '../../services/workflow/wfKeys';
import {
  TaskDetail,
  ArtifactItem,
  AtWfError,
  artifactApiPath,
  isoToMs,
  projectActivityTs
} from '../../services/AtWorkflow';
import { AtConnection } from '../../services/ConnectionStore';
import { getRooms } from '../../services/AtLive';
import { TeamRoom } from '../../services/AtData';
import { resolveFileTarget, fetchBinary, fetchDirectUrl, FileTarget } from '../../services/AtChat';
import { safeNameOf, defaultNameOf, canSystemPreview } from '../../services/MediaActions';

// ---------- 文件类型（与 Web Artifacts.tsx 扩展名集合一致） ----------

export const KIND_IMAGE: string = 'image';
export const KIND_DOCUMENT: string = 'document';
export const KIND_DATA: string = 'data';
export const KIND_CODE: string = 'code';
export const KIND_OTHER: string = 'other';
export const KIND_ORDER: string[] = [KIND_IMAGE, KIND_DOCUMENT, KIND_DATA, KIND_CODE, KIND_OTHER];

const IMAGE_EXTS: string[] = ['png', 'jpg', 'jpeg', 'gif', 'svg', 'webp', 'bmp'];
const DOC_EXTS: string[] = ['md', 'markdown', 'txt', 'log', 'pdf', 'doc', 'docx', 'xlsx',
  'xls', 'pptx', 'ppt', 'rtf', 'html', 'htm'];
const DATA_EXTS: string[] = ['json', 'csv', 'tsv', 'yaml', 'yml', 'xml', 'sql'];
const CODE_EXTS: string[] = ['py', 'ts', 'tsx', 'js', 'jsx', 'go', 'rs', 'sh', 'bash',
  'java', 'c', 'cpp', 'h', 'hpp', 'css', 'scss', 'toml', 'ini', 'conf'];

// 页内文本预览扩展集合（Web FilePreview TEXT_PREVIEW_EXT 同集合）：
// 命中 = 拉字节后 utf8 解码、页内只读渲染（不必交系统预览）；
// .md 先按纯文本展示（格式化渲染不在本次范围）
export const TEXT_PREVIEW_EXTS: string[] = ['md', 'markdown', 'txt', 'log', 'json', 'csv', 'tsv',
  'yaml', 'yml', 'xml', 'sql', 'html', 'htm', 'py', 'ts', 'js', 'tsx', 'jsx', 'go', 'rs', 'sh'];

// 预览大小护栏（Web FilePreview 同值：图片 8MB / xlsx 4MB / 文本 2MB）
export const PREVIEW_IMAGE_MAX: number = 8 * 1024 * 1024;
export const PREVIEW_XLSX_MAX: number = 4 * 1024 * 1024;
export const PREVIEW_TEXT_MAX: number = 2 * 1024 * 1024;
// 页内文本渲染字符上限（Web slice(0, 200000) 同值）
export const PREVIEW_TEXT_CHARS: number = 200000;

// 左树列宽（Web 拖拽列默认 260；拖拽范围 200-480vp，宽度持久化）
export const TREE_COL_W_DEFAULT: number = 260;
export const TREE_COL_W_MIN: number = 200;
export const TREE_COL_W_MAX: number = 480;
// 左栏宽持久化（AtDraftPersist 同契约：preferences + 防抖写）
const TREE_W_STORE: string = 'agentteams.ui';
const TREE_W_KEY: string = 'artifacts-tree-w';

// 宽屏双栏几何：拖拽把手宽 + 右列表区可用宽下限（树宽钳制用）
export const PANE_HANDLE_W: number = 10;
export const LIST_PANE_MIN_W: number = 320;

export function extOf(name: string): string {
  const i: number = name.lastIndexOf('.');
  if (i < 0 || i === name.length - 1) {
    return '';
  }
  return name.slice(i + 1).toLowerCase();
}

export function isTextPreviewExt(name: string): boolean {
  return TEXT_PREVIEW_EXTS.indexOf(extOf(name)) >= 0;
}

export function baseNameOf(path: string): string {
  const i: number = path.lastIndexOf('/');
  return i >= 0 ? path.slice(i + 1) : path;
}

export function kindOf(name: string): string {
  const ext: string = extOf(name);
  if (IMAGE_EXTS.indexOf(ext) >= 0) {
    return KIND_IMAGE;
  }
  if (DOC_EXTS.indexOf(ext) >= 0) {
    return KIND_DOCUMENT;
  }
  if (DATA_EXTS.indexOf(ext) >= 0) {
    return KIND_DATA;
  }
  if (CODE_EXTS.indexOf(ext) >= 0) {
    return KIND_CODE;
  }
  return KIND_OTHER;
}

// 时间列（与 Web formatTime 同规则：同日 HH:mm，否则 M月D日 HH:mm）
export function artClock(ts: number): string {
  if (ts <= 0) {
    return '';
  }
  const d: Date = new Date(ts);
  const now: Date = new Date();
  const pad2 = (n: number): string => (n < 10 ? `0${n}` : `${n}`);
  const hm: string = `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
  if (d.getFullYear() === now.getFullYear() && d.getMonth() === now.getMonth()
    && d.getDate() === now.getDate()) {
    return hm;
  }
  return tf($r('app.string.at_art_date_md'), d.getMonth() + 1, d.getDate(), hm);
}

// 大小列（与 Web formatSize 同规则；≤0 = 未知 → 空串不显示）
export function artSizeLabel(size: number): string {
  if (size <= 0) {
    return '';
  }
  if (size < 1024) {
    return `${size} B`;
  }
  if (size < 1048576) {
    return `${(size / 1024).toFixed(1)} KB`;
  }
  return `${(size / 1048576).toFixed(1)} MB`;
}

// 发送者展示：去 `:domain` 后缀与首字符 @（与 Web sender 展示同规则）
export function displaySender(s: string): string {
  let out: string = s;
  const ci: number = out.indexOf(':');
  if (ci >= 0) {
    out = out.slice(0, ci);
  }
  while (out.startsWith('@')) {
    out = out.slice(1);
  }
  return out;
}

export function kindLabelOf(kind: string): Resource {
  if (kind === KIND_IMAGE) {
    return $r('app.string.at_art_kind_image');
  }
  if (kind === KIND_DOCUMENT) {
    return $r('app.string.at_art_kind_document');
  }
  if (kind === KIND_DATA) {
    return $r('app.string.at_art_kind_data');
  }
  if (kind === KIND_CODE) {
    return $r('app.string.at_art_kind_code');
  }
  return $r('app.string.at_art_kind_other');
}

// 类型色（与 Web 同口径：图片=主题色 / 文档=蓝 / 数据=绿 / 代码=紫 / 其它=灰）
export function kindColorOf(kind: string, isDark: boolean): ResourceColor {
  if (kind === KIND_IMAGE) {
    return accentColor(isDark);
  }
  if (kind === KIND_DOCUMENT) {
    return '#1677FF';
  }
  if (kind === KIND_DATA) {
    return '#52C41A';
  }
  if (kind === KIND_CODE) {
    return '#722ED1';
  }
  return $r('app.color.text_tertiary');
}

// 类型图标（Web KIND_META.icon 的工程内近似：media 无 database/code 图标，
// 数据=网格、代码=笔；其余一一对应）
export function kindIconOf(kind: string): Resource {
  if (kind === KIND_IMAGE) {
    return $r('app.media.image');
  }
  if (kind === KIND_DOCUMENT) {
    return $r('app.media.file_text');
  }
  if (kind === KIND_DATA) {
    return $r('app.media.layout_grid');
  }
  if (kind === KIND_CODE) {
    return $r('app.media.square_pen');
  }
  return $r('app.media.file');
}

// 文件卡次行：source · size · sender · time（空段跳过，' · ' 连接）
export function fileMetaOf(f: ArtFileEntry): string {
  const parts: string[] = [];
  if (f.source.length > 0) {
    parts.push(f.source);
  }
  const sz: string = artSizeLabel(f.size);
  if (sz.length > 0) {
    parts.push(sz);
  }
  if (f.sender.length > 0) {
    parts.push(f.sender);
  }
  const tm: string = artClock(f.time);
  if (tm.length > 0) {
    parts.push(tm);
  }
  return parts.join(' · ');
}

/** workflow 详情富化元数据（Web metaByProject 同口径：时间多源需要项目房间与真实更新时间） */
export class ArtWfMeta {
  roomId: string = '';
  updatedAt: string = '';
}

/** 项目元（正源记录 → 树行展示字段；ts 经 projectActivityTs 取真实/房间兜底时间） */
export class ArtProjectMeta {
  pid: string = '';
  name: string = '';
  teamId: string = '';
  status: string = '';
  roomId: string = '';
  ts: number = 0;
  // 时间来自真实字段或已缓存的项目房间（完整时间）；否则只是 id 内嵌日期近似（只显 MM-DD）
  tsReal: boolean = false;
  roomKnown: boolean = false;
}

/** 统一文件条目（项目交付物 / 房间附件共用；键规则与 Web FileEntry 一致） */
export class ArtFileEntry {
  key: string = '';
  name: string = '';
  kind: string = KIND_OTHER;
  // 0 = 未知
  size: number = 0;
  source: string = '';
  time: number = 0;
  sender: string = '';
  projectId: string = '';
  taskId: string = '';
  artifactPath: string = '';
  mxcUrl: string = '';
}

/** 房间附件按来源（房间）分组计数 */
export class ArtSrcGroup {
  source: string = '';
  count: number = 0;
}

// ---------- 左树渲染模型（跨组件边界传「新引用数组」，保证子组件随数据重渲） ----------

/** 树任务节点（taskId + 文件路径集；路径在节点内展开渲染） */
export class ArtTaskNode {
  taskId: string = '';
  paths: string[] = [];
}

/** 树项目节点（项目元 + 任务节点集） */
export class ArtProjectNode {
  meta: ArtProjectMeta = new ArtProjectMeta();
  tasks: ArtTaskNode[] = [];
}

export function buildProjectNodes(projects: Record<string, Object>[], team: string,
  sortKey: string, tasksByProject: Map<string, TaskDetail[]>,
  wfMeta?: Map<string, ArtWfMeta>): ArtProjectNode[] {
  const out: ArtProjectNode[] = [];
  for (const m of sortedProjectsOf(projects, team, sortKey, wfMeta)) {
    const pn: ArtProjectNode = new ArtProjectNode();
    pn.meta = m;
    const tasks: TaskDetail[] | undefined = tasksByProject.get(m.pid);
    if (tasks !== undefined) {
      for (const td of tasks) {
        const tn: ArtTaskNode = new ArtTaskNode();
        tn.taskId = td.taskId;
        tn.paths = taskPathsOf(td);
        pn.tasks.push(tn);
      }
    }
    out.push(pn);
  }
  return out;
}

// 某类型文件数（树节点计数 = 该类型实际文件数，不是来源房间数）
export function kindFileCountOf(attachments: ArtFileEntry[], kind: string): number {
  let n: number = 0;
  for (const f of attachments) {
    if (f.kind === kind) {
      n++;
    }
  }
  return n;
}

// 附件分支树：某类型按来源（房间）分组
export function srcGroupsOf(attachments: ArtFileEntry[], kind: string): ArtSrcGroup[] {
  const counts: Map<string, number> = new Map();
  for (const f of attachments) {
    if (f.kind !== kind) {
      continue;
    }
    const cur: number = counts.get(f.source) ?? 0;
    counts.set(f.source, cur + 1);
  }
  const out: ArtSrcGroup[] = [];
  counts.forEach((cnt: number, src: string): void => {
    const g: ArtSrcGroup = new ArtSrcGroup();
    g.source = src;
    g.count = cnt;
    out.push(g);
  });
  return out;
}

// ---------- 派生（选中节点 → 可见文件列表，与 Web visibleFiles 同规则） ----------

function roomKnownOf(roomId: string): boolean {
  if (roomId.length === 0) {
    return false;
  }
  const rooms: TeamRoom[] = getRooms();
  for (const r of rooms) {
    if (r.roomId === roomId) {
      return true;
    }
  }
  return false;
}

export function metaOf(p: Record<string, Object>, wfMeta?: ArtWfMeta): ArtProjectMeta {
  const m: ArtProjectMeta = new ArtProjectMeta();
// 项目主键统一 project_uid || project_id（
// 两键都缺 → ''，下游既有空态不变，不伪造）
  m.pid = projectKeyOf(p);
  m.name = strOf(p, 'title', '');
  if (m.name.length === 0) {
    m.name = strOf(p, 'name', '');
  }
  if (m.name.length === 0) {
    m.name = m.pid;
  }
  // 团队键归一 owner_team_id || team_id（team_id ← owner_team_id）
  m.teamId = ownerTeamIdOf(p);
  m.status = strOf(p, 'status', '');
  m.roomId = strOf(p, 'room_id', '');
  if (m.roomId.length === 0 && wfMeta !== undefined) {
    m.roomId = wfMeta.roomId;
  }
  const upd: string = strOf(p, 'updated_at', '');
  const cre: string = strOf(p, 'created_at', '');
  const wfUpd: string = wfMeta !== undefined ? wfMeta.updatedAt : '';
  const raw: string = upd.length > 0 ? upd : (cre.length > 0 ? cre : wfUpd);
  const real: number = isoToMs(raw);
  m.tsReal = real > 0;
  m.ts = projectActivityTs(real, m.roomId, m.pid);
  m.roomKnown = roomKnownOf(m.roomId);
  return m;
}

export function sortedProjectsOf(projects: Record<string, Object>[], team: string,
  sortKey: string, wfMeta?: Map<string, ArtWfMeta>): ArtProjectMeta[] {
  const out: ArtProjectMeta[] = [];
  for (const p of projects) {
    if (team !== 'all' && ownerTeamIdOf(p) !== team) {
      continue;
    }
    out.push(metaOf(p, wfMeta !== undefined ? wfMeta.get(projectKeyOf(p)) : undefined));
  }
  out.sort((a: ArtProjectMeta, b: ArtProjectMeta): number => {
    if (sortKey === 'name') {
      // 名称排序忽略大小写（Web name 排序 toLowerCase 同口径）
      return a.name.toLowerCase().localeCompare(b.name.toLowerCase());
    }
    if (sortKey === 'time_asc') {
      return a.ts - b.ts;
    }
    return b.ts - a.ts;
  });
  return out;
}

export function teamsOf(projects: Record<string, Object>[]): string[] {
  const out: string[] = [];
  for (const p of projects) {
    const tid: string = ownerTeamIdOf(p);
    if (tid.length > 0 && out.indexOf(tid) < 0) {
      out.push(tid);
    }
  }
  return out;
}

// 任务文件路径集（deliverables + result_path 去重，与 Web 同规则）
export function taskPathsOf(td: TaskDetail): string[] {
  const out: string[] = [];
  for (const d of td.deliverables) {
    if (d.length > 0 && out.indexOf(d) < 0) {
      out.push(d);
    }
  }
  if (td.resultPath.length > 0 && out.indexOf(td.resultPath) < 0) {
    out.push(td.resultPath);
  }
  return out;
}

export function mkProjectFile(m: ArtProjectMeta, td: TaskDetail, ap: string): ArtFileEntry {
  const e: ArtFileEntry = new ArtFileEntry();
  e.key = `pf:${m.pid}:${td.taskId}:${ap}`;
  e.name = baseNameOf(ap);
  e.kind = kindOf(e.name);
  e.source = m.name;
  e.sender = displaySender(td.assignedTo);
  e.projectId = m.pid;
  e.taskId = td.taskId;
  e.artifactPath = ap;
  return e;
}

export function projectFilesOf(sorted: ArtProjectMeta[],
  tasksByProject: Map<string, TaskDetail[]>): ArtFileEntry[] {
  const out: ArtFileEntry[] = [];
  for (const m of sorted) {
    const tasks: TaskDetail[] | undefined = tasksByProject.get(m.pid);
    if (tasks === undefined) {
      continue;
    }
    for (const td of tasks) {
      for (const ap of taskPathsOf(td)) {
        out.push(mkProjectFile(m, td, ap));
      }
    }
  }
  return out;
}

export function attachmentFilesOf(items: ArtifactItem[]): ArtFileEntry[] {
  const out: ArtFileEntry[] = [];
  for (const a of items) {
    const e: ArtFileEntry = new ArtFileEntry();
    e.key = `af:${a.eventId}`;
    e.name = a.filename.length > 0 ? a.filename
      : (a.body.length > 0 ? a.body : t($r('app.string.at_art_attachment')));
    e.kind = a.msgtype === 'm.image' ? KIND_IMAGE : kindOf(e.name);
    e.size = a.size;
    e.source = a.roomName.length > 0 ? a.roomName : a.roomId;
    e.time = a.ts;
    e.sender = displaySender(a.sender);
    e.mxcUrl = a.url;
    out.push(e);
  }
  return out;
}

export function visibleFilesOf(key: string, projects: Record<string, Object>[], team: string,
  sortKey: string, tasksByProject: Map<string, TaskDetail[]>,
  items: ArtifactItem[], wfMeta?: Map<string, ArtWfMeta>): ArtFileEntry[] {
  if (key === 'projects' || key === 'root') {
    return projectFilesOf(sortedProjectsOf(projects, team, sortKey, wfMeta), tasksByProject);
  }
  if (key === 'attachments') {
    return attachmentFilesOf(items);
  }
  const pf: ArtFileEntry[] | null = key.startsWith('proj:') || key.startsWith('task:')
    || key.startsWith('pf:') ? projectFilesOf(sortedProjectsOf(projects, team, sortKey, wfMeta),
      tasksByProject) : null;
  if (key.startsWith('proj:')) {
    const pid: string = key.slice(5);
    return (pf !== null ? pf : []).filter((e: ArtFileEntry): boolean => e.projectId === pid);
  }
  if (key.startsWith('task:')) {
    const parts: string[] = key.split(':');
    const pid: string = parts.length > 1 ? parts[1] : '';
    const tid: string = parts.length > 2 ? parts[2] : '';
    return (pf !== null ? pf : []).filter((e: ArtFileEntry): boolean =>
      e.projectId === pid && e.taskId === tid);
  }
  if (key.startsWith('pf:')) {
    return (pf !== null ? pf : []).filter((e: ArtFileEntry): boolean => e.key === key);
  }
  const af: ArtFileEntry[] | null = key.startsWith('kind:') || key.startsWith('asrc:')
    || key.startsWith('af:') ? attachmentFilesOf(items) : null;
  if (key.startsWith('kind:')) {
    const kind: string = key.slice(5);
    return (af !== null ? af : []).filter((e: ArtFileEntry): boolean => e.kind === kind);
  }
  if (key.startsWith('asrc:')) {
    const rest: string = key.slice(5);
    const i: number = rest.indexOf(':');
    const kind: string = i >= 0 ? rest.slice(0, i) : rest;
    const src: string = i >= 0 ? rest.slice(i + 1) : '';
    return (af !== null ? af : []).filter((e: ArtFileEntry): boolean =>
      e.kind === kind && e.source === src);
  }
  if (key.startsWith('af:')) {
    return (af !== null ? af : []).filter((e: ArtFileEntry): boolean => e.key === key);
  }
  return [];
}

// 列表标题（选中节点 → 展示名）
export function listTitleOf(key: string, sorted: ArtProjectMeta[], files: ArtFileEntry[]): string {
  if (key === 'projects' || key === 'root') {
    return t($r('app.string.at_art_projects'));
  }
  if (key === 'attachments') {
    return t($r('app.string.at_art_attachments'));
  }
  if (key.startsWith('proj:')) {
    const pid: string = key.slice(5);
    const m: ArtProjectMeta | null =
      sorted.find((x: ArtProjectMeta): boolean => x.pid === pid) ?? null;
    return m !== null ? m.name : pid;
  }
  if (key.startsWith('task:')) {
    const parts: string[] = key.split(':');
    return parts.length > 2 ? `${parts[2].slice(0, 12)}…` : key;
  }
  if (key.startsWith('kind:')) {
    return t(kindLabelOf(key.slice(5)));
  }
  if (key.startsWith('asrc:')) {
    const rest: string = key.slice(5);
    const i: number = rest.indexOf(':');
    return i >= 0 ? rest.slice(i + 1) : rest;
  }
  if (key.startsWith('pf:') || key.startsWith('af:')) {
    return files.length > 0 ? files[0].name : '';
  }
  return t($r('app.string.at_art_title'));
}

// 空列表提示（Web 同口径：仅「项目产物」根用长文案，其余分类统一通用文案）
export function emptyListTextOf(key: string): string {
  if (key === 'projects' || key === 'root') {
    return t($r('app.string.at_art_none'));
  }
  return t($r('app.string.at_art_none_class'));
}

// 项目节点悬停提示（Web WbTooltip 同口径：全名；name≠id 时附（project_id））
export function projTooltipText(m: ArtProjectMeta): string {
  if (m.pid.length > 0 && m.name !== m.pid) {
    return `${m.name}（${m.pid}）`;
  }
  return m.name;
}

// 项目时间标签（Web ArtifactsTree.tsx:63-67 同口径）：真实字段/已缓存项目房间 →
// 完整时间；仅 id 内嵌日期近似 → 只显日期段，不挂 00:00 噪音。
export function projTsLabelOf(m: ArtProjectMeta): string {
  const full: string = artClock(m.ts);
  if (full.length === 0 || m.tsReal || m.roomKnown) {
    return full;
  }
  const sp: number = full.indexOf(' ');
  return sp > 0 ? full.slice(0, sp) : full;
}

// 项目节点次行：teamId · 时间（空段跳过）
export function projSubText(m: ArtProjectMeta): string {
  const parts: string[] = [];
  if (m.teamId.length > 0) {
    parts.push(m.teamId);
  }
  const tm: string = projTsLabelOf(m);
  if (tm.length > 0) {
    parts.push(tm);
  }
  return parts.join(' · ');
}

// ---------- 文件出口判据（预览/下载可用性，页面与列表部件共用） ----------

export function entryNameOf(f: ArtFileEntry): string {
  const raw: string = f.name.length > 0 ? f.name : defaultNameOf(f.kind);
  return safeNameOf(raw, f.kind);
}

export function hasDownloadSourceOf(f: ArtFileEntry): boolean {
  if (f.mxcUrl.length > 0) {
    // Web 同口径：mxc/http 解析出可用出口才启用下载（裸路径 = 无效）
    const target: FileTarget = resolveFileTarget(f.mxcUrl);
    return target.proxyPath.length > 0 || target.directUrl.length > 0;
  }
  return f.projectId.length > 0 && f.taskId.length > 0 && f.artifactPath.length > 0;
}

export function canViewOf(f: ArtFileEntry): boolean {
  // 系统预览支持面 + 页内文本预览面（.md/.json/.log 等此前无预览出口）
  return hasDownloadSourceOf(f) &&
    (canSystemPreview(entryNameOf(f)) || isTextPreviewExt(f.name));
}

// 原始地址（Web FilePreview 错误面板「原始地址」展示）：
// 房间附件 = mxcUrl；项目交付物 = Controller 产物端点路径
export function rawUrlOf(f: ArtFileEntry): string {
  if (f.mxcUrl.length > 0) {
    return f.mxcUrl;
  }
  if (f.projectId.length > 0 && f.taskId.length > 0 && f.artifactPath.length > 0) {
    return artifactApiPath(f.projectId, f.taskId, f.artifactPath);
  }
  return '';
}

export function findEntryOf(key: string, projects: Record<string, Object>[], team: string,
  sortKey: string, tasksByProject: Map<string, TaskDetail[]>,
  items: ArtifactItem[], wfMeta?: Map<string, ArtWfMeta>): ArtFileEntry | null {
  for (const e of projectFilesOf(sortedProjectsOf(projects, team, sortKey, wfMeta), tasksByProject)) {
    if (e.key === key) {
      return e;
    }
  }
  for (const e of attachmentFilesOf(items)) {
    if (e.key === key) {
      return e;
    }
  }
  return null;
}

// ---------- 取数降级分类（Controller 正源 / 房间附件源共用；401·403 → auth，404 → not_deployed） ----------

export function wfFailClass(e: Object): string {
  const he: AtWfError | null = e instanceof AtWfError ? e as AtWfError : null;
  const status: number = he !== null ? he.status : 0;
  if (status === 401 || status === 403) {
    return 'auth';
  }
  if (status === 404) {
    return 'not_deployed';
  }
  return 'error';
}

export function wfFailDetail(e: Object): string {
  const he: AtWfError | null = e instanceof AtWfError ? e as AtWfError : null;
  const d: string = he !== null ? he.detail : (e as Error).message;
  return d.length > 220 ? d.slice(0, 220) : d;
}

// 房间附件源降级分类：401·403 → auth，其余 → error（无 not_deployed 类，与正源口径不同）
export function attFailClassOf(e: Object): string {
  const he: AtWfError | null = e instanceof AtWfError ? e as AtWfError : null;
  const status: number = he !== null ? he.status : 0;
  return (status === 401 || status === 403) ? 'auth' : 'error';
}

// 条目取字节（与聊天媒体同一出口，Web 同口径）：
// 房间附件 mxc → resolveFileTarget（代理优先、直连兜底 60s）；
// 项目交付物   → artifactApiPath（/projects/{pid}/tasks/{tid}/artifact?path=）
export async function downloadEntryBytesOf(conn: AtConnection | null,
  f: ArtFileEntry): Promise<Uint8Array> {
  const c: AtConnection | null = conn;
  if (c === null) {
    throw new Error('no connection');
  }
  if (f.mxcUrl.length > 0) {
    const target: FileTarget = resolveFileTarget(f.mxcUrl);
    if (target.proxyPath.length === 0 && target.directUrl.length === 0) {
      throw new Error(t($r('app.string.at_art_invalid_url')));
    }
    try {
      return await fetchBinary(c, target.proxyPath);
    } catch (e) {
      return await fetchDirectUrl(target.directUrl, 60000);
    }
  }
  if (f.projectId.length > 0 && f.taskId.length > 0 && f.artifactPath.length > 0) {
    return await fetchBinary(c, artifactApiPath(f.projectId, f.taskId, f.artifactPath));
  }
  throw new Error(t($r('app.string.at_art_invalid_url')));
}

// ---------- 左树列宽持久化（AtDraftPersist 同契约：进场读 / 拖拽结束防抖写 / 退场 flush） ----------

export class TreeColWPersist {
  static async load(ctx: common.Context): Promise<number> {
    try {
      const store: preferences.Preferences = await preferences.getPreferences(ctx, TREE_W_STORE);
      const raw: preferences.ValueType = await store.get(TREE_W_KEY, TREE_COL_W_DEFAULT);
      if (typeof raw === 'number' && raw >= TREE_COL_W_MIN && raw <= TREE_COL_W_MAX) {
        return raw as number;
      }
    } catch (e) {
      // 读失败回落默认宽
    }
    return TREE_COL_W_DEFAULT;
  }

  static async flush(ctx: common.Context, v: number): Promise<void> {
    try {
      const store: preferences.Preferences = await preferences.getPreferences(ctx, TREE_W_STORE);
      await store.put(TREE_W_KEY, v);
      await store.flush();
    } catch (e) {
      // 写失败保留内存宽（不阻断拖拽）
    }
  }
}
