/*
 * Worker 详情 · spawn 递归树（子会话；自 components/team/TeamWorkerDetail.ets 行为保持拆出）。
 *
 * 树节点：名称/状态点/状态 chip/创建与最近活跃时间 + allowedTools/skills 副行 + 递归 children；
 * 空 = 占位文案；标题行右侧计数 chip。spawns/workerName 经 @Prop 传入（workerName 参与 ForEach key：
 * 切换 Worker 时 key 变化重建子树，与拆分前同口径）。
 */
import { SpawnNode } from '../../services/AtTeam';
import { shortTimeOf } from '../../services/AtTeam';
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { chipTag, spawnStatusColor, spawnStatusTag } from '../team/TeamHelpers';

@Component
export struct WorkerDetailSpawns {
  aboutToAppear(): void {
  }

  @Prop spawns: SpawnNode[] = [];
  @Prop workerName: string = '';

  build() {
    Column() {
      Row() {
        Text(t($r('app.string.at_team_subsessions')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
        if (this.spawns.length > 0) {
          chipTag(`${this.spawns.length}`, $r('app.color.card_bg'),
            $r('app.color.text_tertiary'))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      ForEach(this.spawns, (node: SpawnNode) => {
        this.spawnNode(node, 0)
      }, (node: SpawnNode) => `sp:${this.workerName}:${node.session_id}`)
      if (this.spawns.length === 0) {
        Text(t($r('app.string.at_team_no_spawn')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 8 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 12 })
  }

  @Builder
  spawnNode(node: SpawnNode, depth: number) {
    Row() {
      if (depth > 0) {
        Text('└ ')
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
      }
      Circle()
        .width(7)
        .height(7)
        .fill(spawnStatusColor(node.status))
      Text(node.name.length > 0 ? node.name : node.session_id)
        .fontSize(UiTokens.fsCaption)
        .fontColor(node.status === 'done' ? $r('app.color.text_tertiary') : $r('app.color.text_primary_strong'))
        .margin({ left: 6 })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      chipTag(spawnStatusTag(node.status), $r('app.color.card_surface'),
        spawnStatusColor(node.status))
      if (node.createdAtMs > 0) {
        Text(shortTimeOf(node.createdAtMs))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ left: 6 })
      }
      if (node.lastActivityMs > 0) {
        Text(`active ${shortTimeOf(node.lastActivityMs)}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ left: 6 })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 3, bottom: 3, left: depth * 14 })
    if (node.allowedTools.length > 0) {
      this.spawnSubline(t($r('app.string.at_team_spawn_tools')), node.allowedTools, depth)
    }
    if (node.skills.length > 0) {
      this.spawnSubline(t($r('app.string.at_team_spawn_skills')), node.skills, depth)
    }
    ForEach(node.children, (child: SpawnNode) => {
      this.spawnNode(child, depth + 1)
    }, (child: SpawnNode) => `sps:${node.session_id}:${child.session_id}`)
  }

  @Builder
  spawnSubline(label: string, items: string[], depth: number) {
    Text(`${label}：${items.join(', ')}`)
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .margin({ left: depth * 14 + 13 })
      .maxLines(2)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }
}
