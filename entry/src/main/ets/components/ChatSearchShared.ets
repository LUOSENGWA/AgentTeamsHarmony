/*
 * 消息搜索共享件（跨房间搜索页 ChatSearchPage 与房内搜索面板 ChatRoomSearchSheet 共用）：
 *   Web 插件 MessageSearch 为单组件两用（房内 / 跨房间），本文件收口其两端同构部分，
 *   避免两套平行实现：
 *   - hlPartsOf：关键词命中切分（大小写不敏感，≤9 个命中防长文本切爆）；
 *   - SearchResultCard：结果卡（房间名 / 发送者 + 时间 + 正文命中高亮 + 上下文预览
 *     展开（前后各 N 条 + 目标行 accent 底）+ 定位到聊天）；
 *   - 房内搜索纯逻辑：termHit / filterFileHits / filterMemberHits /
 *     tabCountsOf / 防抖状态机 / allEmptyOf。
 * 纯展示组件：数据由父组件传入，动作（展开 / 定位 / 卡体点按）以回调返回，
 * 状态编排留在宿主（页面 / 面板）。
 */
import { uiMaterial } from '@kit.ArkUI';
import { ThemeManager, ThemeSnapshot } from '../theme/ThemeManager';
import { accentColor, markBgColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t } from '../services/I18n';
import { RoomMessage, SearchResultItem, senderShortName } from '../services/AtChat';
import { formatChatTime } from '../services/AtData';
import { GlassCard } from './GlassCard';
import { ConfigurationConstant } from '@kit.AbilityKit';

// 高亮片段（pos = 序号，作 ForEach key）
export interface HlPart {
  s: string;
  hit: boolean;
  pos: number;
}

// 按查询词切分高亮片段（最多 9 个命中，避免长文本切爆）
export function hlPartsOf(text: string, query: string): HlPart[] {
  const out: HlPart[] = [];
  if (text.length === 0) {
    return out;
  }
  if (query.length === 0) {
    const p: HlPart = { s: text, hit: false, pos: 0 };
    out.push(p);
    return out;
  }
  const tl: string = text.toLowerCase();
  const ql: string = query.toLowerCase();
  let cursor: number = 0;
  let hits: number = 0;
  while (cursor < text.length && hits < 9) {
    const idx: number = tl.indexOf(ql, cursor);
    if (idx < 0) {
      break;
    }
    if (idx > cursor) {
      out.push({ s: text.substring(cursor, idx), hit: false, pos: out.length });
    }
    out.push({ s: text.substring(idx, idx + ql.length), hit: true, pos: out.length });
    cursor = idx + ql.length;
    hits++;
  }
  if (cursor < text.length) {
    out.push({ s: text.substring(cursor), hit: false, pos: out.length });
  }
  return out;
}

// ==================== 房内搜索纯逻辑（分类归并 / 客户端过滤 / 防抖判定） ====================

// 查询词命中：大小写不敏感、trim；多字段任一命中即命中（文件 / 成员客户端过滤共用）
export function termHit(fields: string[], term: string): boolean {
  const q: string = term.trim().toLowerCase();
  if (q.length === 0) {
    return false;
  }
  for (const f of fields) {
    if (f.toLowerCase().indexOf(q) >= 0) {
      return true;
    }
  }
  return false;
}

// 房内搜索「文件」分类命中条目（项目任务文件：与 ChatProjectFilesPanel 同源数据）
export class RoomFileHit {
  runId: string = '';
  taskId: string = '';
  // 'result' | 'spec' | 'deliverable'
  kind: string = '';
  path: string = '';
  projectTitle: string = '';
  assignee: string = '';
}

// 路径取文件名（末段；无 / 返回原串；空串返回空串）
export function fileBaseNameOf(path: string): string {
  const segs: string[] = path.split('/').filter((s: string): boolean => s.length > 0);
  return segs.length > 0 ? segs[segs.length - 1] : path;
}

// 文件列表客户端过滤：文件名 / 全路径 / 项目名 / 指派人任一命中（空词 = 零结果）
export function filterFileHits(hits: RoomFileHit[], term: string): RoomFileHit[] {
  const out: RoomFileHit[] = [];
  if (term.trim().length === 0) {
    return out;
  }
  for (const h of hits) {
    if (termHit([fileBaseNameOf(h.path), h.path, h.projectTitle, h.assignee], term)) {
      out.push(h);
    }
  }
  return out;
}

// 成员命中最小字段（结构化约束，避免共享件反向依赖成员列表组件）
export interface MemberHitLike {
  mxid: string;
  label: string;
  workerName: string;
}

// 成员列表客户端过滤：显示名 / mxid / 工作名任一命中（空词 = 零结果）
export function filterMemberHits<T extends MemberHitLike>(items: T[], term: string): T[] {
  const out: T[] = [];
  if (term.trim().length === 0) {
    return out;
  }
  for (const it of items) {
    if (termHit([it.label, it.mxid, it.workerName], term)) {
      out.push(it);
    }
  }
  return out;
}

// 分类 tab 计数（all = 三类之和；负数 / 未知一律钳 0）
export interface SearchTabCounts {
  all: number;
  messages: number;
  files: number;
  members: number;
}

export function tabCountsOf(messageCount: number, fileCount: number, memberCount: number): SearchTabCounts {
  const c: SearchTabCounts = { all: 0, messages: 0, files: 0, members: 0 };
  c.messages = messageCount > 0 ? messageCount : 0;
  c.files = fileCount > 0 ? fileCount : 0;
  c.members = memberCount > 0 ? memberCount : 0;
  c.all = c.messages + c.files + c.members;
  return c;
}

// 输入防抖状态机（组件层用 setTimeout 调度，判定逻辑在此纯函数化）：
// 每次输入记时间戳；距最后一次输入 ≥ 窗口且无新输入 → 触发搜索
export class SearchDebounceState {
  lastChangeAt: number = 0;
}

export function debounceOnInput(state: SearchDebounceState, nowMs: number): void {
  state.lastChangeAt = nowMs;
}

export function debounceDueOf(state: SearchDebounceState, nowMs: number, timerMs: number): boolean {
  return state.lastChangeAt > 0 && nowMs - state.lastChangeAt >= timerMs;
}

// 分类取数态（「全部」tab 总空态判定输入）
export interface SearchCatState {
  // 取数完成（true = 可下「无命中」结论；false = 还没查过）
  known: boolean;
  hits: number;
  // 加载中（有在途请求时不给总空态）
  busy: boolean;
  // 取数失败（有错误行展示时不给总空态）
  err: boolean;
}

// 「全部」tab 总空态：三类均已知 + 零命中 + 无在途 + 无错误（成员纯客户端，无 unknown 态）
export function allEmptyOf(msg: SearchCatState, file: SearchCatState, memberHits: number): boolean {
  return msg.known && file.known && !msg.busy && !file.busy &&
    !msg.err && !file.err && msg.hits === 0 && file.hits === 0 && memberHits === 0;
}

// —— 结果卡：跨房间页 / 房内面板共用（B MessageSearch 结果卡同构）——
@Component
export struct SearchResultCard {
  r: SearchResultItem = { roomId: '', roomName: '', eventId: '', sender: '', body: '', ts: 0 };
  query: string = '';
  // 跨房间页显房间名；房内面板隐（房间即当前页）
  showRoom: boolean = true;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  theme: ThemeSnapshot = ThemeManager.get().snapshot();
  members: Record<string, Object> = {};
  btnMaterial: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN,
    interactive: true,
    lightEffect: {}
  });
  expanded: boolean = false;
  ctxLoading: boolean = false;
  ctxEvent: RoomMessage | null = null;
  ctxBefore: RoomMessage[] = [];
  ctxAfter: RoomMessage[] = [];
  // 卡体点按（宿主语义：跨房间=直达房间并定位；房内=定位并展开上下文）
  onTap: () => void = (): void => {};
  // 「定位到聊天」按钮（只定位，不切换展开态）
  onGoto: () => void = (): void => {};
  // 「上下文预览 / 收起」按钮
  onToggle: () => void = (): void => {};

  // 上下文预览行：目标行 accent 底 + ● + 词高亮；非目标行浅显（B ContextPreview msgRow 同构）
  @Builder
  previewRow(m: RoomMessage, target: boolean) {
    Row() {
      Column() {
        Row() {
          Text(senderShortName(m.sender, this.members))
            .fontSize(UiTokens.fsChip)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary_strong'))
          Text(formatChatTime(m.ts))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 6 })
          if (target) {
            Circle()
              .width(5)
              .height(5)
              .fill(accentColor(this.isDark))
              .margin({ left: 4 })
          }
        }
        .alignItems(VerticalAlign.Center)
        if (target) {
          Text() {
            ForEach(hlPartsOf(m.body, this.query), (p: HlPart): void => {
              // 命中 = Web <mark>：字色继承 + accent 22% 底
              Span(p.s)
                .fontColor($r('app.color.text_primary_strong'))
                .textBackgroundStyle(p.hit
                  ? { color: markBgColor(this.isDark), radius: 3 }
                  : { color: Color.Transparent, radius: 0 })
            }, (p: HlPart): string => `${p.pos}`)
          }
          .fontSize(UiTokens.fsSecondary)
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .wordBreak(WordBreak.BREAK_ALL)
          .margin({ top: 2 })
        } else {
          Text(m.body)
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .wordBreak(WordBreak.BREAK_ALL)
            .margin({ top: 2 })
        }
      }
      .alignItems(HorizontalAlign.Start).layoutWeight(1)
    }
    .width('100%')
    .padding({ top: 6, right: 10, bottom: 6, left: 10 })
    .margin({ top: 4 })
    .borderRadius(8)
    // Web 目标行 accent 1px 描边（非目标行同宽透明描边占位，行宽对齐）
    .border({ width: 1, color: target ? accentColor(this.isDark) : Color.Transparent })
    .backgroundColor(target ? (this.isDark ? this.theme.accentBgDark : this.theme.accentBg) : $r('app.color.card_bg'))
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    GlassCard({ onTap: (): void => { this.onTap(); } }) {
      Column() {
        Row() {
          if (this.showRoom && this.r.roomName.length > 0) {
            Text(this.r.roomName)
              .fontSize(UiTokens.fsCaption)
              .fontColor(accentColor(this.isDark))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          Text(senderShortName(this.r.sender, this.members))
            .fontSize(UiTokens.fsCaption)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary_strong'))
            .margin({ left: this.showRoom ? 6 : 0 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(formatChatTime(this.r.ts))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 6 })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        Text() {
          ForEach(hlPartsOf(this.r.body, this.query), (p: HlPart): void => {
            // 命中 = Web <mark>：字色继承 + accent 22% 底（非 accent 字色加粗）
            Span(p.s)
              .fontColor($r('app.color.text_primary_strong'))
              .textBackgroundStyle(p.hit
                ? { color: markBgColor(this.isDark), radius: 3 }
                : { color: Color.Transparent, radius: 0 })
          }, (p: HlPart): string => `${p.pos}`)
        }
        .fontSize(UiTokens.fsBody)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .wordBreak(WordBreak.BREAK_ALL)
        .width('100%')
        .margin({ top: 3 })
        Row({ space: 8 }) {
          // 展开上下文/跳转为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(this.expanded
              ? t($r('app.string.common_collapse'))
              : t($r('app.string.at_chat_search_ctx')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
          }
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(8)
          .backgroundColor($r('app.color.card_bg'))
          .onClick((): void => {
            this.onToggle();
          })
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(t($r('app.string.at_chat_goto_chat')))
              .fontSize(UiTokens.fsChip)
              .fontColor(accentColor(this.isDark))
          }
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(8)
          .backgroundColor($r('app.color.card_bg'))
          .onClick((): void => {
            this.onGoto();
          })
        }
        .width('100%')
        .margin({ top: 8 })
        if (this.expanded) {
          if (this.ctxLoading) {
            Row() {
              LoadingProgress()
                .width(14)
                .height(14)
                .color($r('app.color.text_tertiary'))
              Text(t($r('app.string.common_loading')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_tertiary'))
                .margin({ left: 8 })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .margin({ top: 8 })
          } else if (this.ctxEvent === null && this.ctxBefore.length === 0 && this.ctxAfter.length === 0) {
            Text(t($r('app.string.at_chat_search_ctx_unavailable')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: 8 })
          } else {
            ForEach(this.ctxBefore, (m: RoomMessage): void => {
              this.previewRow(m, false)
            }, (m: RoomMessage): string => `b-${m.eventId}`)
            if (this.ctxEvent !== null) {
              this.previewRow(this.ctxEvent, true)
            }
            ForEach(this.ctxAfter, (m: RoomMessage): void => {
              this.previewRow(m, false)
            }, (m: RoomMessage): string => `a-${m.eventId}`)
          }
        }
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
    }
  }
}
