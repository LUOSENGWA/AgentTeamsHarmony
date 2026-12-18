/*
 * Worker 详情 · 状态信息行 / Skill·MCP 摘要（自 components/team/TeamWorkerDetail.ets 行为保持拆出）。
 *
 * 含 kvRow / kvRowTap / kvInline 三个行型 @Builder 与 detailInfoRows / mcpSection 装配：
 * 状态、团队、角色、容器态、休眠、重启中、loop 预算、心跳四行、Skill 摘要（点开半模态）、MCP 摘要。
 *
 * 状态同步：info/group/team/loopState/loopModeName 经 @Prop 传入；派生值走 workerDetailCore。
 * 存量按值传状态清理：旧页 `kvRow(roleTag(this.group.role))` / `kvRow(this.info.containerState)`
 * 两处直接传 @Prop 状态，现改为组件内方法读取（roleText()/containerState()），按值传状态 0 处；
 * 行值变化经 @Prop 同步 → 组件重渲 → builder 重新求值，刷新语义不回退。
 * 点按 Skill/MCP 回调上抛（半模态 openCustomDialog 栅栏仍在页面壳）。
 */
import { McpServerInfo, WorkerInfo, WorkerSpawnGroup } from '../../services/AtTeam';
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { hbTimeOf, roleTag } from '../team/TeamHelpers';
import {
  agentStatusOf,
  containerStateOf,
  heartbeatVisibleOf,
  loopBudgetOf,
  lastFinishOf,
  lastRunOf,
  mcpOf,
  mcpServersOf,
  phaseTextOf,
  runningCountOf,
  skillsListOf,
  skillsOf,
  sleepingOf,
  restartingOf,
  teamOf,
  inconsistentOf
} from '../../services/worker-detail/workerDetailCore';

@Component
export struct WorkerDetailInfoRows {
  aboutToAppear(): void {
  }

  @Prop info: WorkerInfo | null = null;
  @Prop group: WorkerSpawnGroup = new WorkerSpawnGroup();
  @Prop team: string = '';
  @Prop loopState: string = '';
  @Prop loopModeName: string = '';
  onOpenSkills: () => void = (): void => {};
  onOpenMcp: () => void = (): void => {};

  private phaseText(): string {
    return phaseTextOf(this.info, this.group.phase);
  }

  private inconsistent(): boolean {
    return inconsistentOf(this.info);
  }

  private teamText(): string {
    return teamOf(this.info, this.team);
  }

  private roleText(): string {
    return roleTag(this.group.role);
  }

  private containerState(): string {
    return containerStateOf(this.info);
  }

  private sleeping(): boolean {
    return sleepingOf(this.phaseText());
  }

  private restarting(): boolean {
    return restartingOf(this.containerState());
  }

  private loopBudget(): string {
    return loopBudgetOf(this.loopState, this.loopModeName);
  }

  private heartbeatVisible(): boolean {
    return heartbeatVisibleOf(this.info);
  }

  private agentStatus(): string {
    return agentStatusOf(this.info);
  }

  private runningCount(): number {
    return runningCountOf(this.info);
  }

  private lastRun(): string {
    return lastRunOf(this.info);
  }

  private lastFinish(): string {
    return lastFinishOf(this.info);
  }

  private skillsList(): string[] {
    return skillsListOf(this.info);
  }

  private skillsText(): string {
    return skillsOf(this.info);
  }

  private mcpServers(): McpServerInfo[] {
    return mcpServersOf(this.info);
  }

  private mcpText(): string {
    return mcpOf(this.info);
  }

  // maxLines：值行数（默认 1 = 状态类值保持截断现状；长说明型行显式传 2，
  // 超限仍省略号兜底）；多行时标签顶对齐避免居中错位
  @Builder
  kvRow(label: string, value: string, danger: boolean = false, maxLines: number = 1) {
    Row() {
      Text(label)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width(84)
      Text(value.length > 0 ? value : '–')
        .fontSize(UiTokens.fsCaption)
        .fontColor(danger ? $r('app.color.status_error') : $r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(maxLines)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .margin({ top: 6 })
    .alignItems(maxLines > 1 ? VerticalAlign.Top : VerticalAlign.Center)
  }

  // 可点按 kv 行（值截断预览 + 右向箭头；点按开半模态看全量；44vp 点按带）
  @Builder
  kvRowTap(label: string, value: string, onTap: () => void) {
    Row() {
      Text(label)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width(84)
      Text(value.length > 0 ? value : '–')
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .wordBreak(WordBreak.BREAK_ALL)
      Image($r('app.media.chevron_right'))
        .width(12)
        .height(12)
        .fillColor($r('app.color.text_tertiary'))
        .margin({ left: 6 })
    }
    .width('100%')
    .padding({ top: 14, bottom: 14 })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      onTap();
    })
  }

  @Builder
  kvInline(label: string, value: string, danger: boolean = false) {
    if (value.length > 0) {
      Text(`${label} ${value}`)
        .fontSize(UiTokens.fsCaption)
        .fontColor(danger ? $r('app.color.status_error') : $r('app.color.text_secondary'))
        .margin({ right: 18, bottom: 4 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
  }

  // MCP 区：内联只留摘要行（name 串截断），逐服务器明细（transport/url 全长）
  // 收进半模态——长 URL 不再逐行铺出撑长详情
  @Builder
  mcpSection() {
    this.kvRowTap('MCP', this.mcpText(), (): void => {
      this.onOpenMcp();
    })
  }

  build() {
    Column() {
      if (this.info !== null) {
        this.kvRow(t($r('app.string.at_team_worker_state')),
          this.phaseText(), this.inconsistent())
        this.kvRow(t($r('app.string.at_team_team')), this.teamText())
        this.kvRow(t($r('app.string.at_team_role')), this.roleText())
        this.kvRow(t($r('app.string.at_team_container_state')),
          this.containerState(), this.inconsistent())
        this.kvRow(t($r('app.string.at_team_sleeping')),
          this.sleeping() ? t($r('app.string.at_team_yes')) : t($r('app.string.at_team_no')))
        this.kvRow(t($r('app.string.at_team_restarting')),
          this.restarting() ? t($r('app.string.at_team_yes')) : t($r('app.string.at_team_no')),
          this.restarting())
        if (this.loopBudget().length > 0) {
          this.kvRow(t($r('app.string.at_team_loop_budget')), this.loopBudget())
        }
      }
      if (this.heartbeatVisible()) {
        Flex({ wrap: FlexWrap.Wrap, direction: FlexDirection.Row }) {
          this.kvInline(t($r('app.string.at_team_heartbeat_state')), this.agentStatus())
          this.kvInline(t($r('app.string.at_team_running_tasks')), `${this.runningCount()}`,
            this.runningCount() > 0)
          this.kvInline(t($r('app.string.at_team_last_run')), hbTimeOf(this.lastRun()))
          this.kvInline(t($r('app.string.at_team_last_finish')),
            hbTimeOf(this.lastFinish()))
        }
        .width('100%')
        .margin({ top: 6 })
      }
      if (this.skillsList().length > 0) {
        this.kvRowTap('Skill', this.skillsText(), (): void => {
          this.onOpenSkills();
        })
      } else {
        this.kvRow('Skill', '')
      }
      if (this.mcpServers().length > 0) {
        this.mcpSection()
      } else {
        // 无 MCP 摘要 = 静态长说明（53 字 ≈ 470vp > 395vp）→ 2 行
        this.kvRow('MCP', t($r('app.string.at_team_no_mcp')), false, 2)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
