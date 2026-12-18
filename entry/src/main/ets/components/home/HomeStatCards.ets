/*
 * 首页 · 三张统计卡（团队 / 任务进展 / Worker；自 components/HomePane.ets 行为保持拆出）。
 *
 * 状态同步：rooms/workflows/wfTriage/workerTree 经 @Prop 传入（页面壳为唯一 @State 事实源）；
 * 派生值走 services/home/homeCore + homeText（未读合计/前二/分诊页脚/Worker 页脚）。
 * 卡片点按与房间行点按回调上抛：卡点按 = requestTab(1/2) 或 openDetail('team')（页面壳执行），
 * 房间行 = requestChatRoom + requestTab(1)（与拆分前同序）。
 * statNum 口径：@Builder 单参对象字面量按引用传参（状态变化 → 组件重渲 → 新对象刷新），
 * 不得回退为按值传状态；因此本文件保留 @Component + @Prop（aboutToAppear 守卫 warn 预算）。
 */
import { LengthMetrics } from '@kit.ArkUI';
import {
  TeamRoom,
  WorkerTreeTeam,
  WorkflowEvent,
  WorkflowTriage,
  formatChatTime,
  workflowStats,
  workerStats,
  WorkflowStats,
  WorkerStats
} from '../../services/AtData';
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { GlassCard } from '../GlassCard';
import { RoomStat, roomStatOf, topUnreadRoomsOf } from '../../services/home/homeCore';
import { wfFooterColorOf, wfFooterTextOf, workerFooterTextOf } from '../../services/home/homeText';

class StatNumParam {
  value: string = '';
  label: string = '';
  color: ResourceColor = $r('app.color.text_primary_strong');
}

@Component
export struct HomeStatCards {
  aboutToAppear(): void {
  }

  @Prop rooms: TeamRoom[] = [];
  @Prop workflows: WorkflowEvent[] = [];
  @Prop wfTriage: WorkflowTriage = { scanFailed: false, failedRooms: 0, totalRooms: 0 };
  @Prop workerTree: WorkerTreeTeam[] = [];
  @Prop isDark: boolean = false;
  onOpenChat: () => void = (): void => {};
  onOpenRoom: (roomId: string) => void = (): void => {};
  onOpenWorkflow: () => void = (): void => {};
  onOpenTeam: () => void = (): void => {};

  private roomStat(): RoomStat {
    return roomStatOf(this.rooms);
  }

  private topUnread(): TeamRoom[] {
    return topUnreadRoomsOf(this.rooms);
  }

  private wfStat(): WorkflowStats {
    return workflowStats(this.workflows);
  }

  private wStat(): WorkerStats {
    return workerStats(this.workerTree);
  }

  // 数字列（统计卡内三等分：大数字 + 小标签）
  @Builder
  statNum(p: StatNumParam) {
    Column() {
      Text(p.value)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(p.color)
      Text(p.label)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 2 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  statCardTeams() {
    GlassCard({
      gapTop: 12,
      onTap: (): void => {
        this.onOpenChat();
      }
    }) {
      Row() {
        Image($r('app.media.users'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_tertiary'))
        Text(t($r('app.string.at_home_stat_teams')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 6 })
      }
      .width('100%')
      Flex({ wrap: FlexWrap.NoWrap, space: { main: LengthMetrics.vp(20) } }) {
        this.statNum({
          value: `${this.roomStat().rooms}`,
          label: t($r('app.string.at_home_stat_rooms')),
          color: $r('app.color.text_primary_strong')
        })
        this.statNum({
          value: `${this.roomStat().unread}`,
          label: t($r('app.string.at_home_stat_unread')),
          color: this.roomStat().unread > 0 ? accentColor(this.isDark) : $r('app.color.text_tertiary')
        })
        this.statNum({
          value: `${this.roomStat().mention}`,
          label: t($r('app.string.at_home_stat_mention')),
          color: this.roomStat().mention > 0 ? $r('app.color.status_error') : $r('app.color.text_tertiary')
        })
      }
      .width('100%')
      .margin({ top: 8 })
      ForEach(this.topUnread(), (r: TeamRoom) => {
        Row() {
          Text(r.name)
            .fontSize(UiTokens.fsCaption)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 150 })
          Text(formatChatTime(r.lastTs))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .layoutWeight(1)
            .textAlign(TextAlign.End)
          Text(`${r.unread}`)
            .fontSize(UiTokens.fsChip)
            .fontColor(Color.White)
            .backgroundColor(accentColor(this.isDark))
            .borderRadius(8)
            .padding({ left: 6, right: 6, top: 0, bottom: 0 })
            .margin({ left: 8 })
        }
        .width('100%')
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .borderRadius(6)
        .margin({ top: 6 })
        .onClick((): void => {
          this.onOpenRoom(r.roomId);
        })
      }, (r: TeamRoom): string => r.roomId)
    }
  }

  @Builder
  statCardWorkflow() {
    // 整卡点按 = 切工作流页签（Web 首页卡同款行为）
    GlassCard({
      gapTop: 12,
      padV: 12,
      onTap: (): void => {
        this.onOpenWorkflow();
      }
    }) {
      Row() {
        Image($r('app.media.activity'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_tertiary'))
        Text(t($r('app.string.at_home_stat_workflow')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 6 })
      }
      .width('100%')
      Flex({ wrap: FlexWrap.NoWrap, space: { main: LengthMetrics.vp(20) } }) {
        this.statNum({
          value: `${this.wfStat().running}`,
          label: t($r('app.string.at_home_stat_running')),
          color: this.wfStat().running > 0 ? $r('app.color.stat_running') : $r('app.color.text_tertiary')
        })
        this.statNum({
          value: `${this.wfStat().blocked}`,
          label: t($r('app.string.at_home_stat_blocked')),
          color: this.wfStat().blocked > 0 ? $r('app.color.status_warning') : $r('app.color.text_tertiary')
        })
        this.statNum({
          value: `${this.wfStat().done}`,
          label: t($r('app.string.at_home_stat_done')),
          color: this.wfStat().done > 0 ? $r('app.color.status_success') : $r('app.color.text_tertiary')
        })
      }
      .width('100%')
      .margin({ top: 8 })
      // 分诊页脚：全扫成且 0 事件 → 真空态；有失败房间 → 降级态（橙色警示，与灰字空态区分）
      Text(wfFooterTextOf(this.workflows, this.wfTriage))
        .fontSize(UiTokens.fsChip)
        .fontColor(wfFooterColorOf(this.wfTriage))
        .margin({ top: 10 })
    }
  }

  @Builder
  statCardWorker() {
    // 整卡点按 = 开团队管理页（Web 首页卡同款行为；不用 requestWorkerDetail('')——空名不派发）
    GlassCard({
      gapTop: 12,
      padV: 12,
      onTap: (): void => {
        this.onOpenTeam();
      }
    }) {
      Row() {
        Image($r('app.media.bot'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_tertiary'))
        Text(t($r('app.string.common_worker')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 6 })
      }
      .width('100%')
      Flex({ wrap: FlexWrap.NoWrap, space: { main: LengthMetrics.vp(20) } }) {
        this.statNum({
          value: `${this.wStat().leaders}`,
          label: t($r('app.string.at_home_worker_leader')),
          color: this.wStat().leaders > 0 ? accentColor(this.isDark) : $r('app.color.text_tertiary')
        })
        this.statNum({
          value: `${this.wStat().workers}`,
          label: t($r('app.string.at_home_worker_worker')),
          color: this.wStat().workers > 0 ? $r('app.color.stat_running') : $r('app.color.text_tertiary')
        })
        this.statNum({
          value: `${this.wStat().critics}`,
          label: t($r('app.string.at_home_worker_critic')),
          color: this.wStat().critics > 0 ? $r('app.color.status_warning') : $r('app.color.text_tertiary')
        })
      }
      .width('100%')
      .margin({ top: 8 })
      Text(workerFooterTextOf(this.workerTree.length))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .margin({ top: 10 })
    }
  }

  build() {
    Column() {
      this.statCardTeams()
      this.statCardWorkflow()
      this.statCardWorker()
    }
    .width('100%')
  }
}
