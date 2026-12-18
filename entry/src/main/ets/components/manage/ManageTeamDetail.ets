/*
 * 团队域内联详情（2 栏右列）：
 *   - ManageTeamBrief：团队概要（阶段/描述/负责人/就绪比）+ 设置齿轮 + 千锻 + 全详情钮
 *     + Leader 置顶的节点列表（点节点 → 现有 workerdetail；编辑钮 → 模型/SOUL 大弹窗）；
 *   - ManageWorkerDetailHost：Worker 详情 = 现有 TeamWorkerDetail 组件直接嵌入
 *     （与 TeamMemberListPage 二级页同源，不重复实现）。
 * 全详情（团队完整拓扑页 / Worker 独立详情页）= 现有路由，页面级行为不变。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { AtConnection } from '../../services/ConnectionStore';
import { TeamInfo, WorkerInfo, WorkerSpawnGroup, SpawnNode } from '../../services/team/teamTypes';
import { TeamWorkerDetail } from '../team/TeamWorkerDetail';
import { workerLifecycleKeyOf } from '../team/TeamHelpers';
import { ManageChip, ManageEntryRow, ManageWorkerRowCard } from './ManageRowCards';

// 团队概要卡（内联详情）
@Component
export struct ManageTeamBrief {
  @Prop team: TeamInfo | null = null;
  @Prop members: WorkerInfo[] = [];
  @Prop isDark: boolean = false;
  onGear: () => void = (): void => {};
  onMillforge: () => void = (): void => {};
  onFullDetail: () => void = (): void => {};
  // 节点行 = 现有 Worker 详情（插件：点节点 → 右栏详情）；编辑钮 = 模型配置 / SOUL 大弹窗
  onWorker: (name: string) => void = (_name: string): void => {};
  onWorkerEdit: (name: string) => void = (_name: string): void => {};

  build() {
    Column({ space: 8 }) {
      if (this.team !== null) {
        Column({ space: 6 }) {
          Row() {
            Text(this.team !== null ? (this.team.teamName.length > 0 ? this.team.teamName : this.team.name) : '')
              .fontSize(UiTokens.fsTitle)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary_strong'))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Row() {
              Image($r('app.media.gear'))
                .width(16)
                .height(16)
                .fillColor($r('app.color.text_secondary'))
            }
            .width(44)
            .height(44)
            .justifyContent(FlexAlign.Center)
            .onClick((): void => {
              this.onGear();
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          if (this.team !== null && this.team.description.length > 0) {
            Text(this.team.description)
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
          }
          Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
            if (this.team !== null && this.team.phase.length > 0) {
              ManageChip({ label: this.team.phase, gap: 0, maxWidth: 80 })
            }
            if (this.team !== null && this.team.leaderName.length > 0) {
              ManageChip({ label: tf($r('app.string.at_manage_leader'), this.team.leaderName), gap: 6 })
            }
            if (this.team !== null && this.team.totalWorkers > 0) {
              ManageChip({
                label: tf($r('app.string.at_team_ready_ratio'), this.team.readyWorkers, this.team.totalWorkers),
                gap: 6
              })
            }
          }
          .width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding(14)
        .borderRadius(UiTokens.cardRadius)
        .backgroundColor($r('app.color.card_surface'))

        ManageEntryRow({
          icon: $r('app.media.gear'),
          title: t($r('app.string.at_manage_team_settings')),
          sub: t($r('app.string.at_manage_team_settings_sub')),
          isDark: this.isDark,
          onTap: (): void => {
            this.onGear();
          }
        })
        ManageEntryRow({
          icon: $r('app.media.millforge_logo'),
          brandIcon: true,
          title: t($r('app.string.at_manage_millforge_title')),
          sub: t($r('app.string.at_manage_millforge_full_sub')),
          isDark: this.isDark,
          onTap: (): void => {
            this.onMillforge();
          }
        })
        ManageEntryRow({
          icon: $r('app.media.users_round'),
          title: t($r('app.string.at_manage_full_detail')),
          sub: t($r('app.string.at_manage_full_detail_sub')),
          isDark: this.isDark,
          onTap: (): void => {
            this.onFullDetail();
          }
        })

        if (this.members.length > 0) {
          Column({ space: 4 }) {
            Text(t($r('app.string.at_manage_members')))
              .fontSize(UiTokens.fsSecondary)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary_strong'))
              .width('100%')
            Text(t($r('app.string.at_manage_member_hint')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
            ForEach(this.members, (w: WorkerInfo) => {
              ManageWorkerRowCard({
                name: w.name,
                role: w.role,
                model: w.model,
                team: w.team,
                runtime: w.runtime,
                phase: w.phase.length > 0 ? w.phase : w.state,
                wide: true,
                showEdit: true,
                isDark: this.isDark,
                info: w,
                onEdit: (): void => {
                  this.onWorkerEdit(w.name);
                },
                onTap: (): void => {
                  this.onWorker(w.name);
                }
              })
              // key 含生命周期关键帧（workerLifecycleKeyOf）：updating/retrying/失败/外部托管/
              // 拉取诊断变化 → 行重建（ForEach 同 key 不刷新 @Prop）；无信号恒 `0000`，key 稳定。
            }, (w: WorkerInfo) => `tm:${w.name}:${workerLifecycleKeyOf(w)}`)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .margin({ top: 4 })
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 4, right: 4 })
  }
}

// Worker 内联详情（现有 TeamWorkerDetail 组件嵌入；props 与 TeamMemberListPage 二级页同款）
@Component
export struct ManageWorkerDetailHost {
  @Prop workerName: string = '';
  @Prop group: WorkerSpawnGroup = new WorkerSpawnGroup();
  @Prop info: WorkerInfo | null = null;
  @Prop team: string = '';
  @Prop l1: boolean = false;
  @Prop spawns: SpawnNode[] = [];
  @Prop pageW: number = 0;
  conn: AtConnection | null = null;
  onChanged: () => void = (): void => {};

  build() {
    Column() {
      TeamWorkerDetail({
        workerName: this.workerName,
        group: this.group,
        info: this.info,
        team: this.team,
        l1: this.l1,
        spawns: this.spawns,
        preferCenter: false,
        pageW: this.pageW,
        conn: this.conn,
        onChanged: (): void => { this.onChanged(); }
      })
    }
    .width('100%')
    .height('100%')
  }
}
