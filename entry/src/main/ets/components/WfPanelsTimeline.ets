/*
 * 工作台工作流域 UI 构件 · 时间线/事件流分片（WorkflowPanels 按视图拆分）。
 * 兄弟文件：WfPanelsCommon.ets（共享工具 + 状态胶囊/步骤/中断/loop）
 *          WfPanelsCard.ets（卡片 + 干预 + 看板卡 + 重规划）
 *          WfPanelsTaskSheet.ets（任务检查半模态 + 取消弹窗）
 *          WfPanelsTopo.ets（拓扑详情三区）
 *
 * 本文件：
 *   - WfTimeline    项目历史快照（可折叠，展开才取数；点击行取单快照明细）
 *   - WfEventStream 任务状态转换事件流（可折叠，展开才取数、展开期间 20s 轮询；
 *                   游标分页 ≤10 页 2000 上限；404 诚实占位）
 * 异步数据一律组件内自取（conn 为普通入参）；轮询随面板展开/收起或生命周期启停。
 */

import { LengthMetrics } from '@kit.ArkUI';
import { t, tf } from '../services/I18n';
import { AtConnection } from '../services/ConnectionStore';
import { AtPoller } from '../services/AtPoller';
import { objOf, strOf, numOf } from '../services/JsonUtil';
import { accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { getStorageAcct } from '../services/AtLive';
import {
  ProjectTransitionEvent,
  WfEventPage,
  ProjectSignalEvent,
  WfSignalPage,
  isoToMs,
  fetchProjectHistory,
  fetchProjectHistorySnapshot,
  fetchProjectTransitionEvents,
  fetchProjectSignalEvents
} from '../services/AtWorkflow';
import { kvGet, kvSet, kvDelete, wfEventsLoad, WfEventCacheRow } from '../services/db/AtCacheStore';
import { nanoToMs, clockSec, evChipColor } from './WfPanelsCommon';
import { ConfigurationConstant } from '@kit.AbilityKit';

// ==================== 项目历史快照 ====================

class HistSnap {
  tsNano: string = '';
  title: string = '';
  status: string = '';
}

@Component
export struct WfTimeline {
  conn: AtConnection | null = null;
  @Prop @Watch('onProjectChanged') projectId: string = '';
  teamId: string = '';
  @State open: boolean = false;
  @State loading: boolean = false;
  @State snaps: HistSnap[] = [];
  @State notDeployed: boolean = false;
  @State errMsg: string = '';
  @State openTs: string = '';
  @State detail: Record<string, Object> = {};
  @State hasDetail: boolean = false;
  @State detailLoading: boolean = false;

  /** 切项目（组件实例被复用）：清旧态，展开中则重取（Web [open, projectId] effect 同口径） */
  private onProjectChanged(): void {
    this.snaps = [];
    this.openTs = '';
    this.hasDetail = false;
    this.detail = {};
    this.notDeployed = false;
    this.errMsg = '';
    this.loading = false;
    if (this.open) {
      void this.load();
    }
  }

  private toggleOpen(): void {
    this.open = !this.open;
    if (this.open) {
      void this.load();
    }
  }

  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.loading) {
      return;
    }
    this.loading = true;
    this.notDeployed = false;
    this.errMsg = '';
    try {
      const rec: Record<string, Object> | null = await fetchProjectHistory(c, this.projectId, this.teamId);
      if (rec === null) {
        this.notDeployed = true;
        return;
      }
      const out: HistSnap[] = [];
      const list: Object = rec['snapshots'];
      if (Array.isArray(list)) {
        for (const item of list as Object[]) {
          const r: Record<string, Object> | null = objOf(item);
          if (r === null) {
            continue;
          }
          const s: HistSnap = new HistSnap();
          s.tsNano = strOf(r, 'timestamp', '');
          s.title = strOf(r, 'title', strOf(r, 'name', ''));
          s.status = strOf(r, 'status', '');
          if (s.tsNano.length > 0) {
            out.push(s);
          }
        }
      }
      this.snaps = out;
    } catch (e) {
      const msg: string = e instanceof Error ? (e as Error).message : String(e);
      if (msg.includes('404') || msg.includes('not found')) {
        this.notDeployed = true;
      } else {
        this.errMsg = msg;
      }
    }
    this.loading = false;
  }

  private async openSnap(s: HistSnap): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.detailLoading) {
      return;
    }
    this.openTs = s.tsNano;
    this.hasDetail = false;
    this.detailLoading = true;
    try {
      const rec: Record<string, Object> | null =
        await fetchProjectHistorySnapshot(c, this.projectId, s.tsNano, this.teamId);
      if (rec !== null) {
        this.detail = rec;
        this.hasDetail = true;
      }
    } catch (e) {
      this.errMsg = e instanceof Error ? (e as Error).message : String(e);
    }
    this.detailLoading = false;
  }

  // 快照明细任务数：显式 task_count 优先，否则数 tasks 数组
  private taskCountOf(): number {
    const explicit: number = numOf(this.detail, 'task_count', -1);
    if (explicit >= 0) {
      return explicit;
    }
    const tasks: Object = this.detail['tasks'];
    return Array.isArray(tasks) ? (tasks as Object[]).length : 0;
  }

  @Builder
  detailRow(label: string, value: string) {
    Row({ space: 8 }) {
      Text(label)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width(64)
      Text(value)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
  }

  build() {
    Column({ space: 6 }) {
      // 可折叠头部（Web ProjectTimeline 同口径：▾/▸ + 历史图标 + 「时间线」+ 灰色计数徽标）
      Row({ space: 6 }) {
        Image(this.open ? $r('app.media.chevron_down') : $r('app.media.chevron_right'))
          .width(14).height(14)
          .fillColor($r('app.color.text_tertiary'))
        Image($r('app.media.history'))
          .width(12)
          .height(12)
          .fillColor($r('app.color.text_primary_strong'))
        Text(t($r('app.string.at_wf_timeline')))
          .fontSize(UiTokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
        if (!this.loading && !this.notDeployed && this.errMsg.length === 0 && this.snaps.length > 0) {
          Text(`${this.snaps.length}`)
            .fontSize(10)
            .fontColor(Color.White)
            .backgroundColor($r('app.color.wf_count_badge'))
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .borderRadius(8)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.toggleOpen();
      })
      if (this.open) {
        if (this.loading) {
          Text(t($r('app.string.common_loading')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        } else if (this.notDeployed) {
          Text(t($r('app.string.at_wf_timeline_404')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        } else if (this.errMsg.length > 0) {
          Text(`${t($r('app.string.at_wf_timeline_load_fail'))}：${this.errMsg}`)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .width('100%')
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        } else if (this.snaps.length === 0) {
          Text(t($r('app.string.at_wf_timeline_empty')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        } else {
          ForEach(this.snaps, (s: HistSnap): void => {
            Column({ space: 3 }) {
              Row({ space: 8 }) {
                Circle({ width: 6, height: 6 })
                  .fill($r('app.color.text_tertiary'))
                Text(clockSec(nanoToMs(s.tsNano)))
                  .fontSize(UiTokens.fsChip)
                  .fontFamily('monospace')
                  .fontColor($r('app.color.text_secondary'))
                Text(s.title)
                  .fontSize(UiTokens.fsCaption)
                  .fontColor($r('app.color.text_primary_strong'))
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (s.status.length > 0) {
                  Text(s.status)
                    .fontSize(10)
                    .fontColor(evChipColor(s.status))
                    .backgroundColor(`${evChipColor(s.status)}1A`)
                    .padding({ left: 5, right: 5, top: 2, bottom: 2 })
                    .borderRadius(4)
                }
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              if (this.openTs === s.tsNano) {
                if (this.detailLoading) {
                  Text(t($r('app.string.common_loading')))
                    .fontSize(UiTokens.fsChip)
                    .fontColor($r('app.color.text_tertiary'))
                } else if (!this.hasDetail) {
                  Text(t($r('app.string.at_wf_timeline_snap_empty')))
                    .fontSize(UiTokens.fsChip)
                    .fontColor($r('app.color.text_tertiary'))
                } else {
                  Column({ space: 4 }) {
                    this.detailRow(t($r('app.string.common_status')), strOf(this.detail, 'status', ''));
                    this.detailRow(t($r('app.string.at_wf_snap_title')), strOf(this.detail, 'title', ''));
                    this.detailRow(t($r('app.string.at_wf_snap_by')), strOf(this.detail, 'updated_by', ''));
                    this.detailRow(t($r('app.string.at_wf_snap_at')),
                      clockSec(isoToMs(strOf(this.detail, 'updated_at', ''))));
                    this.detailRow(t($r('app.string.at_wf_snap_pause')), strOf(this.detail, 'pause_reason', ''));
                    this.detailRow(t($r('app.string.at_wf_snap_tasks')),
                      `${this.taskCountOf()}`);
                  }
                  .width('100%')
                  .padding({ top: 4, bottom: 2 })
                }
              }
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding({ left: 8, right: 8, top: 6, bottom: 6 })
            .borderRadius(8)
            .backgroundColor(this.openTs === s.tsNano ? $r('app.color.card_glass') : Color.Transparent)
            .onClick(() => {
              void this.openSnap(s);
            })
          }, (s: HistSnap): string => `snap:${s.tsNano}`)
        }
      }
    }
    .width('100%')
  }
}

// ==================== 任务状态转换事件流 ====================

// 本地缓存行 raw → 事件（反序列化保全字段；解析失败返回 null 跳过）
function localRowToEvent(row: WfEventCacheRow): ProjectTransitionEvent | null {
  let r: Record<string, Object> | null = null;
  try {
    r = objOf(JSON.parse(row.raw));
  } catch (e) {
    r = null;
  }
  if (r === null) {
    return null;
  }
  const ev: ProjectTransitionEvent = new ProjectTransitionEvent();
  ev.ts = strOf(r, 'ts', '');
  ev.taskId = strOf(r, 'task_id', '');
  ev.from = strOf(r, 'from', '');
  ev.to = strOf(r, 'to', '');
  ev.actor = strOf(r, 'actor', '');
  ev.action = strOf(r, 'action', '');
  ev.note = strOf(r, 'note', '');
  ev.seq = numOf(r, 'seq', 0);
  return ev;
}

// 事件签名（本地 raw 与网络帧同字段 → 可互判去重；action 参与签名以区分同 ts 异动作）
function wfEventSigOf(ev: ProjectTransitionEvent): string {
  return `${ev.ts}|${ev.taskId}|${ev.from}|${ev.to}|${ev.action}|${ev.seq}`;
}

// 本地首帧 + 网络增量合并：按签名去重、ts 降序（新→旧）、2000 上限
function mergeWfEvents(src: ProjectTransitionEvent[]): ProjectTransitionEvent[] {
  const seen: Set<string> = new Set();
  const uniq: ProjectTransitionEvent[] = [];
  for (const ev of src) {
    const s: string = wfEventSigOf(ev);
    if (!seen.has(s)) {
      seen.add(s);
      uniq.push(ev);
    }
  }
  uniq.sort((a: ProjectTransitionEvent, b: ProjectTransitionEvent): number => {
    return isoToMs(b.ts) - isoToMs(a.ts);
  });
  if (uniq.length > 2000) {
    return uniq.slice(0, 2000);
  }
  return uniq;
}

// 信号事件一行摘要（Web signalSummary 同口径：from→to/action/reason 优先，
// 再 ref 末两段，再 source_event.request_id；join ' · '）
function signalSummaryOf(ev: ProjectSignalEvent): string {
  const p: Record<string, Object> = ev.payload;
  const bits: string[] = [];
  const from: string = strOf(p, 'from_status', '');
  const to: string = strOf(p, 'to_status', '');
  if (from.length > 0 || to.length > 0) {
    bits.push(`${from.length > 0 ? from : '?'}→${to.length > 0 ? to : '?'}`);
  }
  const action: string = strOf(p, 'action', '');
  if (action.length > 0) {
    bits.push(action);
  }
  const reason: string = strOf(p, 'reason', '');
  if (reason.length > 0) {
    bits.push(reason.slice(0, 80));
  }
  if (bits.length === 0 && ev.ref.length > 0) {
    bits.push(ev.ref.split('/').slice(-2).join('/'));
  }
  if (bits.length === 0 && ev.sourceEvent !== null && ev.sourceEvent.requestId.length > 0) {
    bits.push(ev.sourceEvent.requestId);
  }
  return bits.join(' · ');
}

// 信号事件类型 → 颜色（Web SIGNAL_COLOR 同值；未知类型回退灰，新类型上线不炸 UI）
function sigColorOf(eventType: string): Resource {
  switch (eventType) {
    case 'SIG-DECISION':
      return $r('app.color.sig_decision');
    case 'SIG-VERDICT':
      return $r('app.color.sig_verdict');
    case 'SIG-MISMATCH':
      return $r('app.color.sig_mismatch');
    case 'SIG-COMPLETE':
      return $r('app.color.sig_complete');
    case 'SIG-ARTIFACT':
      return $r('app.color.sig_artifact');
    case 'SIG-ATTENTION':
      return $r('app.color.sig_attention');
    default:
      return $r('app.color.text_tertiary');
  }
}

@Component
export struct WfEventStream {
  conn: AtConnection | null = null;
  // 切项目时父重渲染传新值：清状态复位，展开中则重取（Web [open, projectId] effect 同口径）
  @Prop @Watch('onProjectChanged') projectId: string = '';
  teamId: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State open: boolean = false;
  @State rows: ProjectTransitionEvent[] = [];
  @State busy: boolean = false;
  @State notDeployed: boolean = false;
  @State truncated: boolean = false;
  @State errMsg: string = '';
  // 信号事件（SIG-*）：单页 200 条；404 = 端点未部署（独立状态，不影响转换面）
  @State sigRows: ProjectSignalEvent[] = [];
  @State sigNotDeployed: boolean = false;
  // 事件流兜底轮询（AtPoller 化；仅面板展开期间运行，toggleOpen 成对启停）
  private poller: AtPoller | null = null;

  private onProjectChanged(): void {
    this.rows = [];
    this.busy = false;
    this.notDeployed = false;
    this.truncated = false;
    this.errMsg = '';
    this.sigRows = [];
    this.sigNotDeployed = false;
    if (this.open) {
      void this.loadAll();
    }
  }

  aboutToDisappear(): void {
    this.stopPolling();
  }

  // 20s 轮询仅在面板展开期间（Web usePoller active=open）
  private startPolling(): void {
    this.stopPolling();
    this.poller = new AtPoller((): Promise<boolean> => {
      return this.loadAll();
    }, 20000);
    this.poller.start();
  }

  private stopPolling(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  private toggleOpen(): void {
    this.open = !this.open;
    if (this.open) {
      void this.loadAll();
      this.startPolling();
    } else {
      this.stopPolling();
    }
  }

  // 信号事件单页加载（200 条；端点 404 = 未部署，转换面不受影响）
  // Web loadSignals 同口径：失败静默吞（信号面与转换面独立数据源，不污染转换面报错）
  private async loadSignals(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      const page: WfSignalPage | null =
        await fetchProjectSignalEvents(c, this.projectId, this.teamId, 200, '');
      if (page === null) {
        this.sigNotDeployed = true;
        this.sigRows = [];
        return;
      }
      this.sigNotDeployed = false;
      this.sigRows = page.events;
    } catch (e) {
      // 信号面失败不影响转换事件面（两者独立数据源）
    }
  }

  // 数据持久化：本地首帧（wfEventsLoad 非空 → raw 反序列化即渲染）+ 持久化游标增量抓
  //（kvGet 起始游标；每页 nextCursor 落 kvSet；cursorExpired 清游标整段重头一次）；
  // 本地空 → 原全量网络路径；合并去重 ts 降序 ≤10 页 2000 上限（新→旧）
  // 返回值喂 AtPoller 退避：守卫/未部署跳过 true；网络异常计失败 false
  private async loadAll(): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy) {
      return true;
    }
    this.busy = true;
    this.notDeployed = false;
    this.errMsg = '';
    this.truncated = false;
    const acct: string = getStorageAcct();
    const key: string = `wf_cursor:${acct}:${this.projectId}`;
    const events: ProjectTransitionEvent[] = [];
    let cursor: string = '';
    // 本地首帧：非空即渲染（网络返回后增量合并），并从持久化游标增量取
    if (acct.length > 0) {
      try {
        const localRows: WfEventCacheRow[] = await wfEventsLoad(acct, this.projectId, 2000);
        if (localRows.length > 0) {
          for (const row of localRows) {
            const ev: ProjectTransitionEvent | null = localRowToEvent(row);
            if (ev !== null) {
              events.push(ev);
            }
          }
          if (events.length > 0) {
            const firstFrame: ProjectTransitionEvent[] = [];
            for (let i = events.length - 1; i >= 0; i--) {
              firstFrame.push(events[i]);
            }
            this.rows = firstFrame;
          }
          cursor = await kvGet(key);
        }
      } catch (e) {
        // 本地读失败 → 退回全量网络路径（cursor 保持 ''）
      }
    }
    let attempts: number = 0;
    let restarted: boolean = false;
    try {
      while (attempts < 10) {
        const page: WfEventPage | null =
          await fetchProjectTransitionEvents(c, this.projectId, this.teamId, 200, cursor);
        if (page === null) {
          // 端点未部署：有本地首帧则保留（不空屏），否则诚实占位
          if (events.length === 0) {
            this.notDeployed = true;
          }
          break;
        }
        // 游标过期：清持久化游标（下轮全量）+ 整段重头抓一次（限一次，防服务端恒过期死循环）
        if (page.cursorExpired && !restarted) {
          events.length = 0;
          cursor = '';
          attempts = 0;
          restarted = true;
          if (acct.length > 0) {
            void kvDelete(key);
          }
          continue;
        }
        for (const ev of page.events) {
          events.push(ev);
        }
        attempts++;
        if (page.nextCursor.length > 0 && acct.length > 0) {
          void kvSet(key, page.nextCursor);
        }
        if (events.length >= 2000) {
          this.truncated = true;
          break;
        }
        if (page.nextCursor.length === 0) {
          break;
        }
        cursor = page.nextCursor;
      }
    } catch (e) {
      this.errMsg = e instanceof Error ? (e as Error).message : String(e);
      this.busy = false;
      return false;
    }
    this.rows = mergeWfEvents(events);
    // 转换面落定后串行取信号面（Web refresh = loadAll → loadSignals 同口径；
    // 上面 catch 网络失败路径不走此处 = 插件同口径）
    await this.loadSignals();
    this.busy = false;
    return true;
  }

  // actor 展示：取首个 ':' 前段、去首 @（Web 同口径）
  private actorLabel(actor: string): string {
    const head: string = actor.split(':')[0];
    return head.startsWith('@') ? head.slice(1) : head;
  }

  @Builder
  statusChip(status: string) {
    Text(status.length > 0 ? status : '?')
      .fontSize(UiTokens.fsChip)
      .fontWeight(FontWeight.Medium)
      .fontColor(evChipColor(status))
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Column({ space: 6 }) {
      // 可折叠头部（Web WorkflowEventsTimeline 同口径：▾/▸ + 脉冲图标 + 「事件流」+ 条数）
      Row({ space: 6 }) {
        Image(this.open ? $r('app.media.chevron_down') : $r('app.media.chevron_right'))
          .width(14).height(14)
          .fillColor($r('app.color.text_tertiary'))
        Image($r('app.media.activity'))
          .width(13)
          .height(13)
          .fillColor($r('app.color.text_primary_strong'))
        Text(t($r('app.string.at_wf_event_stream')))
          .fontSize(UiTokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
        if (this.rows.length > 0) {
          Text(tf($r('app.string.at_wf_events_count'), this.rows.length))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
        }
        if (this.busy) {
          Text('…')
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.toggleOpen();
      })
      if (this.open) {
        if (this.notDeployed) {
          Text(t($r('app.string.at_wf_events_404')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        } else if (this.errMsg.length > 0) {
          Text(`${t($r('app.string.at_wf_events_load_fail'))}：${this.errMsg}`)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .width('100%')
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        } else if (this.rows.length === 0) {
          Text(this.busy ? t($r('app.string.common_loading')) : t($r('app.string.at_wf_events_empty')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .lineHeight(19)
            .width('100%')
        } else {
          // Web：max-height 320px，overflow auto
          Scroll() {
            Column({ space: 4 }) {
              if (this.truncated) {
                Text(t($r('app.string.at_wf_events_truncated')))
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.sig_attention'))
                  .width('100%')
              }
              ForEach(this.rows, (e: ProjectTransitionEvent): void => {
                // Web：单行 flex-wrap 基线行（time + action + from→to + task_id + by + note）
                Flex({
                  wrap: FlexWrap.Wrap,
                  space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(4) },
                  alignItems: ItemAlign.Baseline
                }) {
                  Text(clockSec(isoToMs(e.ts)))
                    .fontSize(UiTokens.fsChip)
                    .fontFamily('monospace')
                    .fontColor($r('app.color.text_tertiary'))
                  if (e.action.length > 0) {
                    Text(e.action)
                      .fontSize(UiTokens.fsChip)
                      .fontWeight(FontWeight.Bold)
                      .fontColor(accentColor(this.isDark))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  this.statusChip(e.from);
                  Text('→')
                    .fontSize(10)
                    .fontColor($r('app.color.text_tertiary'))
                  this.statusChip(e.to);
                  if (e.taskId.length > 0) {
                    Text(e.taskId)
                      .fontSize(10)
                      .fontFamily('monospace')
                      .fontColor($r('app.color.text_tertiary'))
                  }
                  if (e.actor.length > 0) {
                    Text(`by ${this.actorLabel(e.actor)}`)
                      .fontSize(10)
                      .fontColor($r('app.color.text_tertiary'))
                  }
                  if (e.note.length > 0) {
                    Text(e.note.length > 120 ? e.note.slice(0, 120) + '…' : e.note)
                      .fontSize(UiTokens.fsChip)
                      .fontColor($r('app.color.text_tertiary'))
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .constraintSize({ maxWidth: 420 })
                  }
                }
                .width('100%')
              }, (e: ProjectTransitionEvent, i: number): string => `ev:${i}:${e.seq}:${e.taskId}:${e.action}`)
            }
            .width('100%')
            .padding({ left: 14 })
          }
          .width('100%')
          .scrollable(ScrollDirection.Vertical)
          .scrollBar(BarState.Auto)
          .edgeEffect(EdgeEffect.None)
          .constraintSize({ maxHeight: 320 })
        }
        // 信号事件区（Web 同口径：信号非空 / 端点未部署 / 已正常加载（!loading && !error）时显示；
        // marginTop 12；头 600/12px + 灰色计数）
        if (this.sigRows.length > 0 || this.sigNotDeployed || (!this.busy && this.errMsg.length === 0)) {
          Column({ space: 4 }) {
            Row({ space: 4 }) {
              Text(t($r('app.string.at_wf_sig_section')))
                .fontSize(UiTokens.fsCaption)
                .fontWeight(600)
                .fontColor($r('app.color.text_primary_strong'))
              if (this.sigRows.length > 0) {
                Text(tf($r('app.string.at_wf_sig_count'), this.sigRows.length))
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.text_tertiary'))
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            if (this.sigNotDeployed) {
              Text(t($r('app.string.at_wf_sig_404')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_tertiary'))
                .lineHeight(19)
                .width('100%')
            } else if (this.sigRows.length === 0) {
              Text(t($r('app.string.at_wf_sig_empty')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_tertiary'))
                .lineHeight(19)
                .width('100%')
            } else {
              // Web：grid gap 4，maxHeight 240，overflow auto；行 flex gap 8 baseline wrap（新→旧）
              Scroll() {
                Column({ space: 4 }) {
                  ForEach(this.sigRows.slice().reverse(), (ev: ProjectSignalEvent): void => {
                    Flex({
                      wrap: FlexWrap.Wrap,
                      space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(4) },
                      alignItems: ItemAlign.Baseline
                    }) {
                      Text(clockSec(isoToMs(ev.occurredAt)))
                        .fontSize(UiTokens.fsChip)
                        .fontFamily('monospace')
                        .fontColor($r('app.color.text_tertiary'))
                      if (ev.eventType.length > 0) {
                        Text(ev.eventType)
                          .fontSize(UiTokens.fsChip)
                          .fontWeight(600)
                          .fontColor(sigColorOf(ev.eventType))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                      }
                      if (signalSummaryOf(ev).length > 0) {
                        Text(signalSummaryOf(ev))
                          .fontSize(UiTokens.fsChip)
                          .fontColor($r('app.color.text_secondary'))
                          .maxLines(2)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .constraintSize({ maxWidth: 460 })
                      }
                      if (ev.iterationIndex >= 0) {
                        Text(`#${ev.iterationIndex}`)
                          .fontSize(UiTokens.fsChip)
                          .fontColor($r('app.color.text_tertiary'))
                      }
                      if (ev.taskId.length > 0) {
                        Text(ev.taskId)
                          .fontSize(10)
                          .fontFamily('monospace')
                          .fontColor($r('app.color.text_tertiary'))
                      }
                    }
                    .width('100%')
                  }, (ev: ProjectSignalEvent, i: number): string => `sig:${i}:${ev.eventId}:${ev.eventType}`)
                }
                .width('100%')
                .padding({ left: 14 })
              }
              .width('100%')
              .scrollable(ScrollDirection.Vertical)
              .scrollBar(BarState.Auto)
              .edgeEffect(EdgeEffect.None)
              .constraintSize({ maxHeight: 240 })
            }
          }
          .width('100%')
          .margin({ top: 12 })
        }
      }
    }
    .width('100%')
  }
}
