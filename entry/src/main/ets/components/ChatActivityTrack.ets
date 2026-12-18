/*
 * 房内项目活动轨（composer 上方）：当前房间匹配项目的任务进度 + HITL 内联轨。
 *
 * 数据面 = 既有 workflow API（零新请求）：宿主 pane 用 activityProjectFor
 * （三源匹配，与工作流页签同源 30s 缓存）把当前房间匹配的活动项目传进来，
 * 本组件纯渲染。宿主 @State 为 null（无匹配 / 项目终态）时整个组件不实例化。
 *
 * 显示语义（Web AgentActivityTrack 同口径）：
 * - 头行：状态色点 + 项目名 + 状态 + 任务 done/total + 迭代 cur/max +
 *   「等待人工介入（n）」琥珀 chip；
 * - 任务行：在办任务 chip（≤5，状态色点 + 摘要 + 执行者，超出 +N；
 *   全完成显「N 已完成」）；
 * - 点轨任意处 → onOpen(runId)（与消息工作流卡同一入口语义：打开该项目详情）。
 *
 * 状态色复用 AtWorkflow 词汇（wfStatusColor/wfTaskStatusColor，与工作流
 * 页签 / 看板同色；未知态回退灰，新态上线不炸 UI）。
 */

import { LengthMetrics } from '@kit.ArkUI';
import { UiTokens } from '../theme/UiTokens';
import { tf } from '../services/I18n';
import { ConfigurationConstant } from '@kit.AbilityKit';
import {
  WorkflowEvent, TaskDetail,
  wfGroup, wfStatusColor, wfTaskStatusColor
} from '../services/AtWorkflow';

// 在办任务状态集（Web OPEN_STATUSES 同口径）
const OPEN_STATUSES: string[] = ['planned', 'prepared', 'assigned', 'in_progress', 'submitted', 'revision', 'blocked'];

function shortNameOf(mxidOrName: string): string {
  const head: string = mxidOrName.split(':')[0];
  const a: string = (head.length > 0 ? head : mxidOrName).replace(/^@/, '');
  const b: string = a.split('@')[0];
  return b.length > 0 ? b : mxidOrName;
}

function isDoneTaskOf(status: string, resultStatus: string): boolean {
  const s: string = status.toLowerCase();
  const r: string = resultStatus.toLowerCase();
  return s === 'completed' || s === 'done' || r === 'completed' || r === 'done';
}

@Component
export struct ChatActivityTrack {
  project: WorkflowEvent = new WorkflowEvent();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  onOpen: (runId: string) => void = (runId: string): void => {};

  private runColor(): string {
    return wfStatusColor(wfGroup(this.project.status));
  }

  private titleText(): string {
    return this.project.title.length > 0 ? this.project.title : this.project.runId;
  }

  private doneCount(): number {
    let n: number = 0;
    for (const td of this.project.taskDetails) {
      if (isDoneTaskOf(td.status, td.resultStatus)) {
        n++;
      }
    }
    return n;
  }

  private openTasks(): TaskDetail[] {
    const out: TaskDetail[] = [];
    for (const td of this.project.taskDetails) {
      if (OPEN_STATUSES.includes(td.status)) {
        out.push(td);
      }
    }
    return out;
  }

  private shownTasks(): TaskDetail[] {
    const open: TaskDetail[] = this.openTasks();
    return open.slice(0, 5);
  }

  private extraCount(): number {
    return Math.max(0, this.openTasks().length - this.shownTasks().length);
  }

  private loopText(): string {
    const lp = this.project.loop;
    if (lp === null) {
      return '';
    }
    const max: string = lp.maxIterations > 0 ? String(lp.maxIterations) : '?';
    return tf($r('app.string.at_chat_track_iter'), String(lp.currentIteration), max);
  }

  @Builder
  taskChip(td: TaskDetail) {
    Row() {
      Circle()
        .width(7)
        .height(7)
        .fill(wfTaskStatusColor(td.status))
      Text(td.summary.length > 0 ? td.summary : td.taskId)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (td.assignedTo.length > 0) {
        Text(shortNameOf(td.assignedTo))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 2 })
      }
    }
    .alignItems(VerticalAlign.Center)
    .padding({ left: 8, right: 8, top: 1, bottom: 1 })
    .border({ width: 1, color: $r('app.color.line') })
    .borderRadius(10)
    .constraintSize({ maxWidth: 220 })
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Column({ space: 4 }) {
      // 头行：状态点 + 项目名 + 状态 + 任务进度 + 迭代 + HITL（窄屏可换行）
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(4) } }) {
        Circle()
          .width(8)
          .height(8)
          .fill(this.runColor())
        Text(this.titleText())
          .fontSize(UiTokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 240 })
        Text(this.project.status.length > 0 ? this.project.status : '?')
          .fontSize(UiTokens.fsChip)
          .fontColor(this.runColor())
        if (this.project.taskDetails.length > 0) {
          Text(tf($r('app.string.at_chat_track_tasks'), this.doneCount(), this.project.taskDetails.length))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
        }
        if (this.loopText().length > 0) {
          Text(this.loopText())
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
        }
        if (this.project.interrupts.length > 0) {
          Text(tf($r('app.string.at_chat_track_hitl'), this.project.interrupts.length))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            .backgroundColor($r('app.color.warning_bg'))
            .borderRadius(UiTokens.chipRadius)
        }
      }
      // 任务行：在办 chip（≤5）+ 溢出计数 / 全完成提示
      if (this.shownTasks().length > 0) {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
          ForEach(this.shownTasks(), (td: TaskDetail): void => {
            this.taskChip(td)
          }, (td: TaskDetail): string => {
            return td.taskId;
          })
          if (this.extraCount() > 0) {
            Text(tf($r('app.string.at_chat_track_more'), this.extraCount()))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
          }
        }
      } else if (this.project.taskDetails.length > 0) {
        Text(tf($r('app.string.at_chat_track_all_done'), this.project.taskDetails.length))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .backgroundColor($r('app.color.card_glass'))
    .border({ width: 1, color: $r('app.color.line') })
    .borderRadius(8)
    .margin({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, bottom: 8 })
    .onClick((): void => {
      this.onOpen(this.project.runId);
    })
  }
}
