/*
 * Worker 详情 · 顶部（非 QwenPaw 提示 + 详情头部；自 components/team/TeamWorkerDetail.ets 行为保持拆出）。
 *
 * 详情头部（插件 WorkerDetailPane.tsx:445-540 四行口径）：头像 / 名称 / 角色；
 * 状态点 + 相位 + 容器态；运行时 / AgentTeams 镜像 tag / 运行时探测版本。
 * 名称单行省略属标题类例外；其余元信息均换行展示，不截断。
 *
 * 状态同步：info/group/nodeVer/l1 经 @Prop 传入（页面壳为唯一事实源；workerName 切换/轮询重取 → @Prop 同步）；
 * 派生值走 services/worker-detail/workerDetailCore + workerDetailText（runtimeLabel 由本组件从
 * TeamHelpers 传入回调，服务层不依赖 components）。纯展示，无动作回调。
 */
import { WorkerInfo, WorkerSpawnGroup } from '../../services/AtTeam';
import { NodeVersion } from '../../services/AtNodeVersion';
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { phaseColor, roleTag, runtimeGated, runtimeLabel } from '../team/TeamHelpers';
import {
  atVersionOf,
  containerStateOf,
  inconsistentOf,
  initialOf,
  phaseTextOf,
  runtimeOf
} from '../../services/worker-detail/workerDetailCore';
import { runtimeNoticeTextOf, runtimeVersionLineOf } from '../../services/worker-detail/workerDetailText';

@Component
export struct WorkerDetailHeader {
  aboutToAppear(): void {
  }

  @Prop workerName: string = '';
  @Prop group: WorkerSpawnGroup = new WorkerSpawnGroup();
  @Prop info: WorkerInfo | null = null;
  @Prop l1: boolean = false;
  @Prop nodeVer: NodeVersion | null = null;
  @Prop nodeVerErr: string = '';

  private runtimeText(): string {
    return runtimeOf(this.info, this.group.runtime);
  }

  private phaseText(): string {
    return phaseTextOf(this.info, this.group.phase);
  }

  private inconsistent(): boolean {
    return inconsistentOf(this.info);
  }

  private containerState(): string {
    return containerStateOf(this.info);
  }

  private atVersion(): string {
    return atVersionOf(this.info);
  }

  private runtimeVersionLine(): string {
    return runtimeVersionLineOf(this.l1, this.nodeVer, this.nodeVerErr,
      (rt: string): string => runtimeLabel(rt));
  }

  // 非 QwenPaw 运行时提示（插件 WorkerDetailPane 顶部 RuntimeNotice 同款）
  @Builder
  runtimeNotice() {
    Text(runtimeNoticeTextOf(this.runtimeText()))
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.status_warning'))
      .width('100%')
      .padding({ top: 8, bottom: 8, left: 10, right: 10 })
      .borderRadius(8)
      .backgroundColor($r('app.color.card_surface'))
      .margin({ bottom: 8 })
      .wordBreak(WordBreak.BREAK_ALL)
  }

  @Builder
  detailHeader() {
    Column() {
      Row() {
        Stack({ alignContent: Alignment.Center }) {
          Circle()
            .width(36)
            .height(36)
            .fill($r('app.color.card_bg'))
          Text(initialOf(this.workerName))
            .width(36)
            .height(36)
            .textAlign(TextAlign.Center)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_secondary'))
        }
        .width(36)
        .height(36)
        Text(this.workerName)
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 10 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(roleTag(this.group.role))
          .fontSize(UiTokens.fsChip)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_secondary'))
          .flexShrink(0)
          .margin({ left: 8 })
        if (this.info !== null && this.info.runtimeDeprecated) {
          Text(t($r('app.string.at_runtime_legacy')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(UiTokens.chipRadius)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .flexShrink(0)
            .margin({ left: 6 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Row() {
        Circle()
          .width(8)
          .height(8)
          .fill(phaseColor(this.phaseText()))
        Text(this.phaseText().length > 0 ? this.phaseText() : '–')
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 6 })
          .maxLines(1)
        if (this.inconsistent() && this.containerState().length > 0) {
          Text(t($r('app.string.at_team_container_state')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_error'))
            .margin({ left: 10 })
          Text(this.containerState())
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_error'))
            .margin({ left: 4 })
            .wordBreak(WordBreak.BREAK_ALL)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 6 })
      Flex({ direction: FlexDirection.Row, wrap: FlexWrap.Wrap, alignContent: FlexAlign.Start }) {
        Text(t($r('app.string.at_team_worker_runtime')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ right: 6 })
        Text(runtimeLabel(this.runtimeText()))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .margin({ right: 12 })
        Text(t($r('app.string.at_team_at_version')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ right: 6 })
        Text(this.atVersion().length > 0
          ? this.atVersion() : '–')
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .margin({ right: 12 })
        if (this.runtimeVersionLine().length > 0) {
          Text(`${t($r('app.string.at_team_runtime_version'))} ${this.runtimeVersionLine()}`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
        }
      }
      .width('100%')
      .margin({ top: 4 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
  }

  build() {
    Column() {
      if (runtimeGated(this.runtimeText())) {
        this.runtimeNotice()
      }
      this.detailHeader()
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
