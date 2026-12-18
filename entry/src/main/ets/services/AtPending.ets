/*
 * HITL 待办池（pending pool）数据层 —— 人工介入闭环的单一事实源。
 *
 * 三源统一：attention 决策 / workflow interrupt / 房间 @我，合并成同构
 * PendingItem（id 与插件 pending 契约同键），供聊天房顶栏（RoomPendingBar）、
 * 工作流中断横幅（WfInterruptsBlock 介入区）、通知中心待决策区三处消费。
 *
 * 移植源（1:1 对齐 Web 插件，引用 文件:行号）：
 *   - frontend/src/pending/types.ts   PendingItem/PendingOption/PendingResolution 契约
 *   - frontend/src/pending/parse.ts   parseOptions/detectMultiSelect（选项识别）
 *   - frontend/src/pending/tally.ts   selectPendingTally/selectCompanionIds
 *   - frontend/src/pending/store.tsx  upsert/resolve/expire/cap50 语义
 *   - frontend/src/.../WorkbenchPageData.ts  sync 三源（syncPendingInterrupts/Attention）
 *   - frontend/src/.../NotificationCenter.tsx  PendingPanel 聚合视图（mergePendingSources）
 *
 * 纯函数（parseOptions 套件 / detectMultiSelect / attentionPendingKind /
 *   selectPendingTally / selectCompanionIds / mergePendingSources）自测留痕：
 *   node 34 断言全过。
 *   正则统一用 exec 循环（不用 matchAll，ArkTS 无先例）；marker 分组拆成
 *   「括号形态 / 裸形态」两个单捕获组正则合并，规避非参与组运行时 undefined。
 *
 * 发送链单一事实源：sendInterventionReply（房间消息 + resolve 记账 + 同伴清理），
 *   聊天房顶栏与工作流中断横幅两处 UI 调用同一函数，不复制逻辑。
 */

import { kvGet, kvSet } from './db/AtCacheStore';
import { AtConnection, loadConnection } from './ConnectionStore';
import { storageAcctOf } from './AccountScope';
import { getCoreContext } from './local/AtLocalCore';
import { getStorageAcct } from './AtLive';
import { WorkflowEvent, TaskDetail, WfLoadResult, fetchWorkflowProjects } from './AtWorkflow';
import { AttentionData, AttentionItem, AttentionAnsweredRecord, attentionKeyOf, requestedTsOf, pendingOf, fetchAttention } from './AtAttention';
import { RoomMention, fetchRoomMentions } from './AtData';
import { sendRoomMessage } from './AtChat';
import { objOf, arrVal } from './JsonUtil';

// ==================== 模型（契约 1:1，types.ts） ====================

export class PendingOption {
  id: string = '';
  label: string = '';
  recommended: boolean = false;
}

export class PendingItem {
  id: string = '';
  source: string = ''; // 'attention' | 'interrupt' | 'room_message'
  kind: string = ''; // 'intervention' | 'approval' | 'interrupt' | 'mention'
  roomId: string = '';
  eventId: string = '';
  projectId: string = '';
  taskId: string = '';
  question: string = '';
  projectTitle: string = '';
  taskTitle: string = '';
  options: PendingOption[] = [];
  multiSelect: boolean = false;
  expiresAt: string = '';
  sender: string = '';
  createdAt: number = 0; // epoch ms
  raw: string = '';
}

export class PendingResolution {
  id: string = '';
  status: string = ''; // 'sent' | 'answered' | 'expired'
  actor: string = '';
  answer: string = '';
  at: number = 0;
}

export class PendingTally {
  interventions: number = 0;
  approvals: number = 0;
  interrupts: number = 0;
  mentionRooms: number = 0;
  total: number = 0;
}

// 内部匹配载体（不导出）
class OptionMatch {
  id: string = '';
  label: string = '';
  seq: number = 0;
}

class MarkerHit {
  index: number = 0;
  end: number = 0;
  value: string = '';
}

class CircledHit {
  index: number = 0;
  marker: string = '';
}

// ==================== 选项识别（parse.ts 移植，exec 循环版） ====================

const SEP: string = '[）).、:：=＝\\-–—|｜→]';
// 整行单选项：marker + label（两组均恒参与，无非参与组）
const DIGIT_LINE_BRACKET: RegExp = /^\s*[（(\[【]\s*(\d{1,2})\s*[）)\]】]\s*(.+?)\s*$/;
const DIGIT_LINE_BARE: RegExp = new RegExp(`^\\s*(?:选项\\s*)?(\\d{1,2})\\s*${SEP}\\s*(.+?)\\s*$`);
const ALPHA_LINE_BRACKET: RegExp = /^\s*[（(\[【]\s*([A-Fa-f])\s*[）)\]】]\s*(.+?)\s*$/;
const ALPHA_LINE_BARE: RegExp = new RegExp(`^\\s*(?:选项\\s*)?([A-Fa-f])\\s*${SEP}\\s*(.+?)\\s*$`);
const ALPHA_SPACE_LINE: RegExp = /^\s*([A-F])\s+(\S.*?)\s*$/;
// 整行多选项 marker（全局，单捕获组）
const DIGIT_M_BRACKET: RegExp = /[（(\[【]\s*(\d{1,2})\s*[）)\]】]/g;
const DIGIT_M_BARE: RegExp = new RegExp(`(?:(?:^|\\s))(?:选项\\s*)?(\\d{1,2})\\s*${SEP}`, 'g');
const ALPHA_M_BRACKET: RegExp = /[（(\[【]\s*([A-Fa-f])\s*[）)\]】]/g;
const ALPHA_M_BARE: RegExp = new RegExp(`(?:(?:^|\\s))(?:选项\\s*)?([A-Fa-f])\\s*${SEP}`, 'g');
const ALPHA_INDEX: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
const CIRCLED_INDEX: string = '①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳';
const CIRCLED_G: RegExp = /[①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳]/g;
const TRAIL_SEP: RegExp = new RegExp('[\\/／|｜;；]\\s*$');

function stripInlineMarkdown(line: string): string {
  let s: string = line.replace(/^\s*[-*+]\s+/, '');
  s = s.replace(/^\s*#{1,6}\s+/, '');
  s = s.replace(/\*\*/g, '');
  s = s.replace(/__/g, '');
  s = s.replace(/`/g, '');
  return s.trim();
}

// 代码围栏内 / 引用行置空（保行号），不参与选项识别
function stripNonContent(body: string): string[] {
  const lines: string[] = body.split('\n');
  const out: string[] = [];
  let inFence: boolean = false;
  for (const line of lines) {
    const trimmed: string = line.trim();
    if (trimmed.startsWith('```')) {
      inFence = !inFence;
      out.push('');
      continue;
    }
    out.push((inFence || trimmed.startsWith('>')) ? '' : line);
  }
  return out;
}

// 整行单选项匹配 → {id,label,seq} | null
function matchOption(line: string, kind: string): OptionMatch | null {
  const text: string = stripInlineMarkdown(line);
  if (text.length === 0) {
    return null;
  }
  if (kind === 'digit') {
    let m: RegExpExecArray | null = DIGIT_LINE_BRACKET.exec(text);
    if (m !== null) {
      const o: OptionMatch = new OptionMatch();
      o.id = m[1];
      o.label = m[2];
      o.seq = Number(m[1]);
      return o;
    }
    m = DIGIT_LINE_BARE.exec(text);
    if (m !== null) {
      const o: OptionMatch = new OptionMatch();
      o.id = m[1];
      o.label = m[2];
      o.seq = Number(m[1]);
      return o;
    }
    return null;
  }
  let m: RegExpExecArray | null = ALPHA_LINE_BRACKET.exec(text);
  if (m !== null) {
    const u: string = m[1].toUpperCase();
    const o: OptionMatch = new OptionMatch();
    o.id = u;
    o.label = m[2];
    o.seq = ALPHA_INDEX.indexOf(u) + 1;
    return o;
  }
  m = ALPHA_LINE_BARE.exec(text);
  if (m !== null) {
    const u: string = m[1].toUpperCase();
    const o: OptionMatch = new OptionMatch();
    o.id = u;
    o.label = m[2];
    o.seq = ALPHA_INDEX.indexOf(u) + 1;
    return o;
  }
  const space: RegExpExecArray | null = ALPHA_SPACE_LINE.exec(text);
  if (space !== null) {
    const o: OptionMatch = new OptionMatch();
    o.id = space[1];
    o.label = space[2];
    o.seq = ALPHA_INDEX.indexOf(space[1]) + 1;
    return o;
  }
  return null;
}

// 收集整行 marker 命中（括号 + 裸 两全局正则 exec 循环合并，按 index 升序）
function collectMarkerHits(t: string, reBracket: RegExp, reBare: RegExp): MarkerHit[] {
  const hits: MarkerHit[] = [];
  reBracket.lastIndex = 0;
  let m: RegExpExecArray | null = reBracket.exec(t);
  while (m !== null) {
    const h: MarkerHit = new MarkerHit();
    h.index = m.index;
    h.end = m.index + m[0].length;
    h.value = m[1];
    hits.push(h);
    if (m.index === reBracket.lastIndex) {
      reBracket.lastIndex += 1;
    }
    m = reBracket.exec(t);
  }
  reBare.lastIndex = 0;
  m = reBare.exec(t);
  while (m !== null) {
    const h: MarkerHit = new MarkerHit();
    h.index = m.index;
    h.end = m.index + m[0].length;
    h.value = m[1];
    hits.push(h);
    if (m.index === reBare.lastIndex) {
      reBare.lastIndex += 1;
    }
    m = reBare.exec(t);
  }
  hits.sort((a: MarkerHit, b: MarkerHit): number => a.index - b.index);
  return hits;
}

function parseInlineLine(line: string, kind: string): PendingOption[] | null {
  const t: string = stripInlineMarkdown(line);
  if (t.length === 0) {
    return null;
  }
  const reBracket: RegExp = kind === 'digit' ? DIGIT_M_BRACKET : ALPHA_M_BRACKET;
  const reBare: RegExp = kind === 'digit' ? DIGIT_M_BARE : ALPHA_M_BARE;
  const hits: MarkerHit[] = collectMarkerHits(t, reBracket, reBare);
  if (hits.length < 2 || hits[0].index !== 0) {
    return null;
  }
  const maxItems: number = kind === 'digit' ? 9 : 6;
  const found: PendingOption[] = [];
  for (let i = 0; i < hits.length && i < maxItems; i++) {
    const value: string = hits[i].value;
    const seq: number = kind === 'digit' ? Number(value) : ALPHA_INDEX.indexOf(value.toUpperCase()) + 1;
    if (seq !== i + 1) {
      return null;
    }
    const labelStart: number = hits[i].end;
    const labelEnd: number = i + 1 < hits.length ? hits[i + 1].index : t.length;
    let label: string = t.slice(labelStart, labelEnd);
    label = label.replace(TRAIL_SEP, '').trim();
    if (label.length === 0) {
      return null;
    }
    const opt: PendingOption = new PendingOption();
    opt.id = kind === 'digit' ? value : value.toUpperCase();
    opt.label = label;
    found.push(opt);
  }
  return found;
}

function parseCircledLine(line: string): PendingOption[] | null {
  const t: string = stripInlineMarkdown(line);
  if (t.length === 0) {
    return null;
  }
  const hits: CircledHit[] = [];
  CIRCLED_G.lastIndex = 0;
  let m: RegExpExecArray | null = CIRCLED_G.exec(t);
  while (m !== null) {
    const h: CircledHit = new CircledHit();
    h.index = m.index;
    h.marker = m[0];
    hits.push(h);
    if (m.index === CIRCLED_G.lastIndex) {
      CIRCLED_G.lastIndex += 1;
    }
    m = CIRCLED_G.exec(t);
  }
  if (hits.length < 2 || hits[0].index !== 0) {
    return null;
  }
  const found: PendingOption[] = [];
  for (let i = 0; i < hits.length; i++) {
    if (CIRCLED_INDEX.indexOf(hits[i].marker) !== i) {
      return null;
    }
    const labelStart: number = hits[i].index + hits[i].marker.length;
    const labelEnd: number = i + 1 < hits.length ? hits[i + 1].index : t.length;
    const label: string = t.slice(labelStart, labelEnd).trim();
    if (label.length === 0) {
      return null;
    }
    const opt: PendingOption = new PendingOption();
    opt.id = hits[i].marker;
    opt.label = label;
    found.push(opt);
  }
  return found;
}

// 四轮：分行连续（数字/字母）→ 整行多选项 → 圈号。识别不出 → null
export function parseOptions(question: string): PendingOption[] | null {
  if (question.length === 0 || question.trim().length === 0) {
    return null;
  }
  const lines: string[] = stripNonContent(question);
  const kinds: string[] = ['digit', 'alpha'];
  for (const kind of kinds) {
    const maxItems: number = kind === 'digit' ? 9 : 6;
    for (let i = 0; i < lines.length; i++) {
      const first: OptionMatch | null = matchOption(lines[i], kind);
      if (first === null || first.seq !== 1) {
        continue;
      }
      const found: PendingOption[] = [];
      let cursor: number = i;
      let expected: number = first.seq;
      let blankGap: boolean = false;
      while (cursor < lines.length) {
        const trimmed: string = lines[cursor].trim();
        if (trimmed.length === 0) {
          if (blankGap) {
            break;
          }
          blankGap = true;
          cursor++;
          continue;
        }
        const mo: OptionMatch | null = matchOption(lines[cursor], kind);
        if (mo === null || mo.seq !== expected) {
          break;
        }
        const opt: PendingOption = new PendingOption();
        opt.id = mo.id;
        opt.label = mo.label;
        found.push(opt);
        expected++;
        blankGap = false;
        cursor++;
        if (found.length >= maxItems) {
          break;
        }
      }
      if (found.length >= 2) {
        return found;
      }
      i = Math.max(cursor, i + 1) - 1;
    }
  }
  for (let i = 0; i < lines.length; i++) {
    for (const kind of kinds) {
      const inline: PendingOption[] | null = parseInlineLine(lines[i], kind);
      if (inline !== null) {
        return inline;
      }
    }
  }
  for (let i = 0; i < lines.length; i++) {
    const circled: PendingOption[] | null = parseCircledLine(lines[i]);
    if (circled !== null) {
      return circled;
    }
  }
  return null;
}

// 多选探测（parse.ts detectMultiSelect 同款）
export function detectMultiSelect(question: string): boolean {
  return question.length > 0 && /多选|可多选|多项选择/.test(question);
}

// attention 决策 → pending kind：有 question = 人工介入（intervention），无 = 审批（approval）
export function attentionPendingKind(question: string): string {
  return question.length > 0 ? 'intervention' : 'approval';
}

// ==================== tally / companion（tally.ts 移植） ====================

// 只计未 resolved 的 intervention/approval/interrupt；mention 项不进 items 计数
// （mentionRoomCount 由调用方按 distinct roomId 现算传入）。
export function selectPendingTally(items: PendingItem[], resolutions: PendingResolution[],
  mentionRoomCount: number): PendingTally {
  const resolved: Set<string> = new Set<string>();
  for (const r of resolutions) {
    resolved.add(r.id);
  }
  let interventions: number = 0;
  let approvals: number = 0;
  let interrupts: number = 0;
  for (const it of items) {
    if (resolved.has(it.id)) {
      continue;
    }
    if (it.kind === 'intervention') {
      interventions++;
    } else if (it.kind === 'approval') {
      approvals++;
    } else if (it.kind === 'interrupt') {
      interrupts++;
    }
  }
  const mentionRooms: number = Math.max(0, mentionRoomCount);
  const t: PendingTally = new PendingTally();
  t.interventions = interventions;
  t.approvals = approvals;
  t.interrupts = interrupts;
  t.mentionRooms = mentionRooms;
  t.total = interventions + approvals + interrupts + mentionRooms;
  return t;
}

// 同 taskId 的其它未答项 id（介入回复时一并 resolve，跨源同伴清理）
export function selectCompanionIds(items: PendingItem[], item: PendingItem): string[] {
  if (item.taskId.length === 0) {
    return [];
  }
  const out: string[] = [];
  for (const it of items) {
    if (it.id !== item.id && it.taskId === item.taskId) {
      out.push(it.id);
    }
  }
  return out;
}

// mentionRoomCount App 口径：池内 mention 项 distinct roomId（App 无 unread_highlight 数据面）
export function mentionRoomCountOf(items: PendingItem[]): number {
  const rooms: Set<string> = new Set<string>();
  for (const it of items) {
    if (it.kind === 'mention' && it.roomId.length > 0) {
      rooms.add(it.roomId);
    }
  }
  return rooms.size;
}

// 三源合并纯函数：同 id 去重 + attention 规范源吞同 taskId 同 kind 影子 + createdAt 升序
export function mergePendingSources(attention: PendingItem[], interrupt: PendingItem[],
  mention: PendingItem[]): PendingItem[] {
  const seen: Set<string> = new Set<string>();
  const out: PendingItem[] = [];
  const pushIfNew = (p: PendingItem): void => {
    if (p.id.length === 0 || seen.has(p.id)) {
      return;
    }
    seen.add(p.id);
    out.push(p);
  };
  for (const p of attention) {
    pushIfNew(p);
  }
  const attnByTask: Map<string, string> = new Map<string, string>();
  for (const p of attention) {
    if (p.taskId.length > 0) {
      attnByTask.set(p.taskId, p.kind);
    }
  }
  const shadowOfAttention = (p: PendingItem): boolean =>
    p.taskId.length > 0 && (p.kind === 'intervention' || p.kind === 'approval')
    && attnByTask.get(p.taskId) === p.kind;
  for (const p of interrupt) {
    if (shadowOfAttention(p)) {
      continue;
    }
    pushIfNew(p);
  }
  for (const p of mention) {
    if (shadowOfAttention(p)) {
      continue;
    }
    pushIfNew(p);
  }
  out.sort((a: PendingItem, b: PendingItem): number => a.createdAt - b.createdAt);
  return out;
}

// 便捷聚合：mentionRoomCount 从池内 mention 项现算，供三处计数同源
export function pendingTallyOf(items: PendingItem[], resolutions: PendingResolution[]): PendingTally {
  return selectPendingTally(items, resolutions, mentionRoomCountOf(items));
}

// ==================== 模块级 store（kv 持久化，store.tsx 语义） ====================

const KV_PENDING_ITEMS: string = 'at_pending_items_v1';
const KV_PENDING_RES: string = 'at_pending_res_v1';
const RESOLUTIONS_CAP: number = 50;

let items: PendingItem[] = [];
let resolutions: PendingResolution[] = [];
let storeReady: boolean = false;
let storeLoading: Promise<void> | null = null;
// 当前内存池所属账号（键尾带 acct；账号切换/登出后由 resetPendingStore 清空）
let storeAccount: string = '';
// 代际号：resetPendingStore 递增；旧代际异步加载不得回写旧账号 items
let pendingGen: number = 0;

function itemsKeyOf(acct: string): string {
  return `${KV_PENDING_ITEMS}:${acct.length > 0 ? acct : 'anon'}`;
}

function resKeyOf(acct: string): string {
  return `${KV_PENDING_RES}:${acct.length > 0 ? acct : 'anon'}`;
}

// 当前账号（优先 AtLive 同步态；冷启动 AtLive 尚未就位时从连接存储现读一次）
async function resolvePendingAccount(): Promise<string> {
  const live: string = getStorageAcct().trim();
  if (live.length > 0) {
    return live;
  }
  const ctx = getCoreContext();
  if (ctx !== null) {
    try {
      const c: AtConnection | null = await loadConnection(ctx);
      if (c !== null) {
        return storageAcctOf(c);
      }
    } catch (e) {
      // 读失败按未知账号处理
    }
  }
  return '';
}

// 账号切换/登出：立即清空待办池内存态（旧账号 room/project/task 标题不得展示给新账号）；
// 下一轮 ensureLoaded 按新账号键重新载入（旧账号持久化数据仍保留在各自键下）。
export function resetPendingStore(): void {
  pendingGen++;
  items = [];
  resolutions = [];
  storeReady = false;
  storeLoading = null;
  storeAccount = '';
}

function itemToPayload(it: PendingItem): Record<string, Object> {
  const opts: Object[] = [];
  for (const o of it.options) {
    const oRec: Record<string, Object> = {
      'id': o.id,
      'label': o.label,
      'recommended': o.recommended
    };
    opts.push(oRec);
  }
  const r: Record<string, Object> = {
    'id': it.id,
    'source': it.source,
    'kind': it.kind,
    'roomId': it.roomId,
    'eventId': it.eventId,
    'projectId': it.projectId,
    'taskId': it.taskId,
    'question': it.question,
    'projectTitle': it.projectTitle,
    'taskTitle': it.taskTitle,
    'options': opts,
    'multiSelect': it.multiSelect,
    'expiresAt': it.expiresAt,
    'sender': it.sender,
    'createdAt': it.createdAt,
    'raw': it.raw
  };
  return r;
}

function itemOfPayload(r: Record<string, Object>): PendingItem {
  const it: PendingItem = new PendingItem();
  it.id = typeof r['id'] === 'string' ? r['id'] as string : '';
  it.source = typeof r['source'] === 'string' ? r['source'] as string : '';
  it.kind = typeof r['kind'] === 'string' ? r['kind'] as string : '';
  it.roomId = typeof r['roomId'] === 'string' ? r['roomId'] as string : '';
  it.eventId = typeof r['eventId'] === 'string' ? r['eventId'] as string : '';
  it.projectId = typeof r['projectId'] === 'string' ? r['projectId'] as string : '';
  it.taskId = typeof r['taskId'] === 'string' ? r['taskId'] as string : '';
  it.question = typeof r['question'] === 'string' ? r['question'] as string : '';
  it.projectTitle = typeof r['projectTitle'] === 'string' ? r['projectTitle'] as string : '';
  it.taskTitle = typeof r['taskTitle'] === 'string' ? r['taskTitle'] as string : '';
  it.multiSelect = typeof r['multiSelect'] === 'boolean' ? r['multiSelect'] as boolean : false;
  it.expiresAt = typeof r['expiresAt'] === 'string' ? r['expiresAt'] as string : '';
  it.sender = typeof r['sender'] === 'string' ? r['sender'] as string : '';
  it.createdAt = typeof r['createdAt'] === 'number' ? r['createdAt'] as number : 0;
  it.raw = typeof r['raw'] === 'string' ? r['raw'] as string : '';
  const opts: PendingOption[] = [];
  const rawOpts: Object[] | null = arrVal(r['options']);
  if (rawOpts !== null) {
    for (const ov of rawOpts) {
      const oRec: Record<string, Object> | null = objOf(ov);
      if (oRec === null) {
        continue;
      }
      const opt: PendingOption = new PendingOption();
      opt.id = typeof oRec['id'] === 'string' ? oRec['id'] as string : '';
      opt.label = typeof oRec['label'] === 'string' ? oRec['label'] as string : '';
      opt.recommended = typeof oRec['recommended'] === 'boolean' ? oRec['recommended'] as boolean : false;
      opts.push(opt);
    }
  }
  it.options = opts;
  return it;
}

function itemsToPayload(list: PendingItem[]): string {
  const arr: Object[] = [];
  for (const it of list) {
    arr.push(itemToPayload(it));
  }
  return JSON.stringify(arr);
}

function parseItemsPayload(raw: string): PendingItem[] {
  if (raw.length === 0) {
    return [];
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (e) {
    return [];
  }
  const arr: Object[] | null = arrVal(parsed);
  if (arr === null) {
    return [];
  }
  const out: PendingItem[] = [];
  for (const ov of arr) {
    const r: Record<string, Object> | null = objOf(ov);
    if (r === null) {
      continue;
    }
    out.push(itemOfPayload(r));
  }
  return out;
}

function resToPayload(r: PendingResolution): Record<string, Object> {
  return {
    'id': r.id,
    'status': r.status,
    'actor': r.actor,
    'answer': r.answer,
    'at': r.at
  };
}

function resOfPayload(r: Record<string, Object>): PendingResolution {
  const o: PendingResolution = new PendingResolution();
  o.id = typeof r['id'] === 'string' ? r['id'] as string : '';
  o.status = typeof r['status'] === 'string' ? r['status'] as string : '';
  o.actor = typeof r['actor'] === 'string' ? r['actor'] as string : '';
  o.answer = typeof r['answer'] === 'string' ? r['answer'] as string : '';
  o.at = typeof r['at'] === 'number' ? r['at'] as number : 0;
  return o;
}

function resolutionsToPayload(list: PendingResolution[]): string {
  const arr: Object[] = [];
  for (const r of list) {
    arr.push(resToPayload(r));
  }
  return JSON.stringify(arr);
}

function parseResPayload(raw: string): PendingResolution[] {
  if (raw.length === 0) {
    return [];
  }
  let parsed: Object;
  try {
    parsed = JSON.parse(raw) as Object;
  } catch (e) {
    return [];
  }
  const arr: Object[] | null = arrVal(parsed);
  if (arr === null) {
    return [];
  }
  const out: PendingResolution[] = [];
  for (const ov of arr) {
    const r: Record<string, Object> | null = objOf(ov);
    if (r === null) {
      continue;
    }
    out.push(resOfPayload(r));
  }
  return out;
}

async function ensureLoaded(): Promise<void> {
  const acct: string = await resolvePendingAccount();
  if (storeReady && storeAccount === acct) {
    return;
  }
  if (storeLoading !== null) {
    const inFlight: Promise<void> = storeLoading;
    await inFlight;
    const acctAfter: string = await resolvePendingAccount();
    if (storeReady && storeAccount === acctAfter) {
      return;
    }
  }
  const gen: number = pendingGen;
  const load: Promise<void> = (async (): Promise<void> => {
    let loadedItems: PendingItem[] = [];
    let loadedRes: PendingResolution[] = [];
    try {
      const rawItems: string = await kvGet(itemsKeyOf(acct));
      loadedItems = parseItemsPayload(rawItems);
      const rawRes: string = await kvGet(resKeyOf(acct));
      loadedRes = parseResPayload(rawRes);
    } catch (e) {
      loadedItems = [];
      loadedRes = [];
    }
    if (gen === pendingGen) {
      items = loadedItems;
      resolutions = loadedRes;
      storeAccount = acct;
      storeReady = true;
      storeLoading = null;
    }
  })();
  storeLoading = load;
  await load;
}

async function persist(): Promise<void> {
  try {
    const acct: string = storeAccount;
    await kvSet(itemsKeyOf(acct), itemsToPayload(items));
    await kvSet(resKeyOf(acct), resolutionsToPayload(resolutions));
  } catch (e) {
    // 持久化失败不阻塞内存态（下次 sync 从源重建）
  }
}

// cap50：按 at 降序留最近 50 条
function capResolutions(): void {
  if (resolutions.length > RESOLUTIONS_CAP) {
    resolutions.sort((a: PendingResolution, b: PendingResolution): number => b.at - a.at);
    resolutions = resolutions.slice(0, RESOLUTIONS_CAP);
  }
}

// applyResolution：已记 id → 只清 items 残留；新记 → 移出 items + append + cap
function applyResolution(id: string, status: string, actor: string, answer: string): void {
  const existing: PendingResolution | undefined = resolutions.find((r: PendingResolution): boolean => r.id === id);
  items = items.filter((it: PendingItem): boolean => it.id !== id);
  if (existing === undefined) {
    const r: PendingResolution = new PendingResolution();
    r.id = id;
    r.status = status;
    r.actor = actor;
    r.answer = answer;
    r.at = Date.now();
    resolutions.push(r);
  }
  capResolutions();
}

// upsertOne：仅 answered/expired 永久跳过；sent 允许重现；同 id 更新字段保最初 createdAt
async function upsertOne(item: PendingItem): Promise<void> {
  for (const r of resolutions) {
    if (r.id === item.id && (r.status === 'answered' || r.status === 'expired')) {
      return;
    }
  }
  const idx: number = items.findIndex((it: PendingItem): boolean => it.id === item.id);
  if (idx >= 0) {
    const old: PendingItem = items[idx];
    item.createdAt = old.createdAt;
    items[idx] = item;
  } else {
    items.push(item);
  }
}

async function upsertMany(list: PendingItem[]): Promise<void> {
  for (const item of list) {
    await upsertOne(item);
  }
}

// expire(ids)：仅池内项记 expired（移出池 + 未记过则 append），不在池内不动
async function expireMany(ids: string[]): Promise<void> {
  for (const id of ids) {
    const inPool: boolean = items.some((it: PendingItem): boolean => it.id === id);
    if (!inPool) {
      continue;
    }
    applyResolution(id, 'expired', '', '');
  }
}

// ==================== 对外 store 操作 ====================

export function getPendingItems(): PendingItem[] {
  return items;
}

export function getPendingResolutions(): PendingResolution[] {
  return resolutions;
}

// 幂等：先 ensureLoaded 再取（页面在 await 后用 @State 拷贝）
export async function ensurePendingLoaded(): Promise<void> {
  await ensureLoaded();
}

export async function resolvePending(id: string, status: string, actor: string, answer: string): Promise<void> {
  await ensureLoaded();
  applyResolution(id, status, actor, answer);
  await persist();
}

export async function expirePending(ids: string[]): Promise<void> {
  await ensureLoaded();
  await expireMany(ids);
  await persist();
}

export async function clearPending(): Promise<void> {
  await ensureLoaded();
  items = [];
  resolutions = [];
  await persist();
}

// ==================== 三源 sync 入口 ====================

function taskTitleOfTask(details: TaskDetail[], taskId: string): string {
  for (const td of details) {
    if (td.taskId === taskId) {
      return td.summary.length > 0 ? td.summary : td.taskId;
    }
  }
  return '';
}

// workflow interrupt 源：仅 apiOk 时由调用方跑（取数失败不 sync，保旧待办）。
// 逐 ev 逐 it 构造 live 项 → upsert → live 中消失的 interrupt 项 expire。
export async function syncPendingFromWorkflow(events: WorkflowEvent[], acct: string = ''): Promise<void> {
  await ensureLoaded();
  if (acct.length > 0 && storeAccount !== acct) {
    return; // 数据属旧账号（切换窗口内旧响应迟到）→ 丢弃，不写入新账号待办池
  }
  const live: PendingItem[] = [];
  for (const ev of events) {
    for (const it of ev.interrupts) {
      const q: string = it.description.length > 0 ? it.description : it.value;
      const item: PendingItem = new PendingItem();
      item.id = `${ev.runId}:${it.id}:${it.value}`;
      item.source = 'interrupt';
      item.kind = 'interrupt';
      item.roomId = ev.roomId;
      item.projectId = ev.runId;
      item.taskId = it.id;
      item.projectTitle = ev.title;
      item.taskTitle = taskTitleOfTask(ev.taskDetails, it.id);
      item.question = q;
      item.raw = it.value;
      item.createdAt = ev.ts > 0 ? ev.ts : Date.now();
      const opts: PendingOption[] | null = parseOptions(q);
      item.options = opts !== null ? opts : [];
      item.multiSelect = detectMultiSelect(q);
      live.push(item);
    }
  }
  await upsertMany(live);
  const liveIds: Set<string> = new Set<string>();
  for (const item of live) {
    liveIds.add(item.id);
  }
  const gone: string[] = [];
  for (const it of items) {
    if (it.source === 'interrupt' && !liveIds.has(it.id)) {
      gone.push(it.id);
    }
  }
  if (gone.length > 0) {
    await expireMany(gone);
    await persist();
  }
}

// attention 决策源：skip resolved/answered_locally/无 taskId；消失项 answered_history
// 命中 → resolve answered（带 answer, actor 'attention'），否则 expire。
export async function syncPendingFromAttention(data: AttentionData, acct: string = ''): Promise<void> {
  await ensureLoaded();
  if (acct.length > 0 && storeAccount !== acct) {
    return;
  }
  const live: PendingItem[] = [];
  const pending: AttentionItem[] = pendingOf(data.items);
  for (const a of pending) {
    if (a.taskId.length === 0) {
      continue;
    }
    const item: PendingItem = new PendingItem();
    item.id = attentionKeyOf(a.taskId, a.kind, a.attempt);
    item.source = 'attention';
    item.kind = attentionPendingKind(a.question);
    item.roomId = a.roomId;
    item.projectId = a.projectId;
    item.taskId = a.taskId;
    item.taskTitle = a.taskTitle;
    item.question = a.question;
    const opts: PendingOption[] = [];
    for (const o of a.options) {
      const opt: PendingOption = new PendingOption();
      opt.id = o.id;
      opt.label = o.label;
      opt.recommended = a.suggested.length > 0 && o.id === a.suggested;
      opts.push(opt);
    }
    item.options = opts;
    item.multiSelect = detectMultiSelect(a.question);
    item.expiresAt = a.expiresAt;
    const reqTs: number = requestedTsOf(a.requestedAt);
    item.createdAt = reqTs > 0 ? reqTs : Date.now();
    live.push(item);
  }
  await upsertMany(live);
  const liveIds: Set<string> = new Set<string>();
  for (const item of live) {
    liveIds.add(item.id);
  }
  const gone: string[] = [];
  for (const it of items) {
    if (it.source === 'attention' && !liveIds.has(it.id)) {
      gone.push(it.id);
    }
  }
  for (const id of gone) {
    // answered_history 命中 → resolve answered（带 answer, actor 'attention'）
    const hist: AttentionAnsweredRecord | undefined =
      data.answeredHistory.find((h: AttentionAnsweredRecord): boolean => h.key === id);
    if (hist !== undefined) {
      applyResolution(id, 'answered', 'attention', hist.answer);
    } else {
      applyResolution(id, 'expired', '', '');
    }
  }
  await persist();
}

// 房间 @我源：mention 项进池供展示；tally 用 distinct roomId（mentionRoomCountOf）。
export async function syncPendingFromMentions(mentions: RoomMention[], acct: string = ''): Promise<void> {
  await ensureLoaded();
  if (acct.length > 0 && storeAccount !== acct) {
    return;
  }
  const live: PendingItem[] = [];
  for (const m of mentions) {
    const item: PendingItem = new PendingItem();
    item.id = `${m.roomId}:${m.eventId}:mention`;
    item.source = 'room_message';
    item.kind = 'mention';
    item.roomId = m.roomId;
    item.eventId = m.eventId;
    item.projectTitle = m.roomName;
    item.sender = m.sender;
    item.question = m.body;
    item.raw = m.body;
    item.createdAt = m.ts > 0 ? m.ts * 1000 : Date.now();
    live.push(item);
  }
  await upsertMany(live);
  const liveIds: Set<string> = new Set<string>();
  for (const item of live) {
    liveIds.add(item.id);
  }
  const gone: string[] = [];
  for (const it of items) {
    if (it.source === 'room_message' && !liveIds.has(it.id)) {
      gone.push(it.id);
    }
  }
  if (gone.length > 0) {
    await expireMany(gone);
    await persist();
  }
}

// 三源统一 sync 入口（通知中心页 / 系统通知 tick / 首页角标同一事实源）：
// attention → syncPendingFromAttention；interrupt → 仅 apiOk 时 syncPendingFromWorkflow
// （取数失败回退旧缓存，不 sync 保旧待办）；@我 → syncPendingFromMentions。
// 三源各有 30s 缓存，同窗口重复调用 = 缓存命中；单源失败吞错不影响其余源。
// 返回 attention 原始数据（null = 取数失败，调用方据此决定是否可发布 attention 通知）。
export async function syncPendingSources(c: AtConnection): Promise<AttentionData | null> {
  const acct: string = storageAcctOf(c);
  let attn: AttentionData | null = null;
  try {
    const data: AttentionData = await fetchAttention(c, false);
    attn = data;
    await syncPendingFromAttention(data, acct);
  } catch (e) {
    // attention 取数失败（无 stale 快照）→ 保旧池
  }
  try {
    const res: WfLoadResult = await fetchWorkflowProjects(c, false);
    if (res.apiOk) {
      await syncPendingFromWorkflow(res.events, acct);
    }
  } catch (e) {
    // interrupt 取数失败 → 保旧池
  }
  try {
    const ms: RoomMention[] = await fetchRoomMentions(c, 30);
    await syncPendingFromMentions(ms, acct);
  } catch (e) {
    // mention 取数失败 → 保旧池
  }
  return attn;
}

// ==================== 单一发送链（【干预答复】） ====================

// 聊天房顶栏 + 工作流中断横幅共用：拼前缀 → 发房间消息 → resolve 记账（sent,
// answer 截 200）→ 同 taskId 同伴一并 resolve answered。无 roomId throw。
// 提交后本地 resolve，不等 worker 回报。
export async function sendInterventionReply(conn: AtConnection, roomId: string, body: string,
  pendingId: string): Promise<void> {
  if (roomId.length === 0) {
    throw new Error('sendInterventionReply requires roomId');
  }
  await ensureLoaded();
  const item: PendingItem | undefined = items.find((it: PendingItem): boolean => it.id === pendingId);
  const companions: string[] = item !== undefined ? selectCompanionIds(items, item) : [];
  await sendRoomMessage(conn, roomId, `【干预答复】${body}`, null, []);
  const answer: string = body.length > 200 ? body.slice(0, 200) : body;
  applyResolution(pendingId, 'sent', '', answer);
  for (const cid of companions) {
    applyResolution(cid, 'answered', '', '');
  }
  await persist();
}
