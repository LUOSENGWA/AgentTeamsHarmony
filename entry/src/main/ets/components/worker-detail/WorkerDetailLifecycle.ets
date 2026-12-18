/*
 * Worker 详情 · 生命周期状态块与动作组（唤醒/休眠/重启/拉起就绪；自 TeamWorkerDetail.ets 行为保持拆出）。
 *
 * detailLifecycleState：更新中 / 重试中 / 生命周期失败 + 镜像拉取失败诊断 +
 * 外部托管说明；仅在 lifecycleSignalVisible 为真时渲染（无信号零节点，旧控制器零回归）。
 * detailLifecycle：sleeping → 唤醒；否则休眠（重启中禁用）；重启按钮；拉起就绪（旧控制器双 404 隐藏）。
 * 外部托管（#1824）→ 动作禁用 + 说明。
 *
 * 状态同步：info/group/l1/busy/ensureReadyUnsupported 经 @Prop 传入；判定走 workerDetailCore +
 * TeamHelpers/AtTeam 纯函数。动作回调上抛页面壳：onLifecycle(action) → wakeSleep(workerName, action)；
 * onRestart → confirmRestart()（系统确认框仍在壳）；onEnsureReady → ensureReady(workerName)。
 */
import {
  WorkerInfo,
  WorkerSpawnGroup,
  workerLifecycleFailed,
  workerLifecycleRetrying,
  workerLifecycleUpdating
} from '../../services/AtTeam';
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { chipTag } from '../team/TeamHelpers';
import {
  containerStateOf,
  externallyManagedOf,
  lifecycleSignalVisibleOf,
  phaseTextOf,
  restartingOf,
  showEnsureReadyOf,
  sleepingOf
} from '../../services/worker-detail/workerDetailCore';
import { lifecyclePullTextOf } from '../../services/worker-detail/workerDetailText';

@Component
export struct WorkerDetailLifecycle {
  aboutToAppear(): void {
  }

  @Prop info: WorkerInfo | null = null;
  @Prop group: WorkerSpawnGroup = new WorkerSpawnGroup();
  @Prop l1: boolean = false;
  @Prop busy: string = '';
  @Prop ensureReadyUnsupported: boolean = false;
  onLifecycle: (action: string) => void = (): void => {};
  onRestart: () => void = (): void => {};
  onEnsureReady: () => void = (): void => {};

  private phaseText(): string {
    return phaseTextOf(this.info, this.group.phase);
  }

  private externalManaged(): boolean {
    return externallyManagedOf(this.info);
  }

  private signalVisible(): boolean {
    return lifecycleSignalVisibleOf(this.info);
  }

  private pullText(): string {
    return lifecyclePullTextOf(this.info);
  }

  private sleeping(): boolean {
    return sleepingOf(this.phaseText());
  }

  private restarting(): boolean {
    return restartingOf(containerStateOf(this.info));
  }

  private ensureReadyVisible(): boolean {
    return showEnsureReadyOf(this.ensureReadyUnsupported, this.phaseText());
  }

  @Builder
  detailLifecycleState() {
    // 观测到的生命周期状态（#1805 updating/retrying + #367 展示口径 + #1824 外部托管）：
    // 更新中 / 重试中 / 生命周期失败（有则显示）+ 镜像拉取失败诊断 + 外部托管说明。
    // 仅在 lifecycleSignalVisible() 为真时由 build 调用 → 无信号零节点（旧控制器零回归）。
    Column() {
      Flex({ wrap: FlexWrap.Wrap, direction: FlexDirection.Row }) {
        if (workerLifecycleUpdating(this.info)) {
          chipTag(t($r('app.string.at_team_worker_updating')),
            $r('app.color.card_bg'), $r('app.color.status_warning'), 0)
        }
        if (workerLifecycleRetrying(this.info)) {
          chipTag(t($r('app.string.at_team_worker_retrying')),
            $r('app.color.card_bg'), $r('app.color.status_warning'),
            workerLifecycleUpdating(this.info) ? 6 : 0)
        }
        if (workerLifecycleFailed(this.info)) {
          chipTag(t($r('app.string.at_team_worker_lifecycle_failed')),
            $r('app.color.card_bg'), $r('app.color.status_error'),
            (workerLifecycleUpdating(this.info) || workerLifecycleRetrying(this.info)) ? 6 : 0)
        }
      }
      .width('100%')
      if (this.pullText().length > 0) {
        Text(this.pullText())
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .margin({ top: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      if (this.externalManaged()) {
        Text(t($r('app.string.at_team_worker_external_managed')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 10 })
  }

  @Builder
  detailLifecycle() {
    // 唤醒/休眠互斥 + 重启 + 拉起就绪（插件 WorkerDetailPane 状态卡动作组同款：
    // 重启 = POST /workers/{name}/restart；休眠中禁止重复休眠/重启；
    // #1824 外部托管 → 动作禁用 + detailLifecycleState 说明）
    Flex({ wrap: FlexWrap.Wrap, direction: FlexDirection.Row }) {
      if (this.sleeping()) {
        this.lifecycleBtn(t($r('app.string.at_team_wake')), 'wake')
      } else {
        this.lifecycleBtn(t($r('app.string.at_team_sleep')), 'sleep', this.restarting())
      }
      this.restartBtn()
      if (this.ensureReadyVisible()) {
        this.ensureReadyBtn()
      }
    }
    .width('100%')
    .margin({ top: 10 })
  }

  @Builder
  restartBtn() {
    Row() {
      Text(t($r('app.string.at_team_restart')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
    }
    .height(44)
    .padding({ left: 14, right: 14 })
    .borderRadius(22)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: 22 })
    .margin({ left: 6, bottom: 6 })
    .alignItems(VerticalAlign.Center)
    .enabled(this.busy.length === 0 && !this.restarting() && !this.externalManaged())
    .opacity(this.busy.length === 0 && !this.restarting() && !this.externalManaged() ? 1 : 0.5)
    .onClick((): void => {
      this.onRestart();
    })
  }

  @Builder
  ensureReadyBtn() {
    Row() {
      Text(t($r('app.string.at_team_ensure_ready')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
    }
    .height(44)
    .padding({ left: 14, right: 14 })
    .borderRadius(22)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: 22 })
    .margin({ left: 6, bottom: 6 })
    .alignItems(VerticalAlign.Center)
    .enabled(this.busy.length === 0 && !this.externalManaged())
    .opacity(this.busy.length === 0 && !this.externalManaged() ? 1 : 0.5)
    .onClick((): void => {
      this.onEnsureReady();
    })
  }

  @Builder
  lifecycleBtn(label: string, action: string, disabled: boolean = false) {
    Row() {
      Text(label)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
    }
    .height(44)
    .padding({ left: 14, right: 14 })
    .borderRadius(22)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: 22 })
    .margin({ bottom: 6 })
    .alignItems(VerticalAlign.Center)
    .enabled(this.busy.length === 0 && !disabled && !this.externalManaged())
    .opacity(this.busy.length === 0 && !disabled && !this.externalManaged() ? 1 : 0.5)
    .onClick((): void => {
      this.onLifecycle(action);
    })
  }

  build() {
    Column() {
      if (this.signalVisible()) {
        this.detailLifecycleState()
      }
      if (this.l1) {
        this.detailLifecycle()
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
