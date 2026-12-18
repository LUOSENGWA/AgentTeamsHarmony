/*
 * EnvProbeSection.ets —— ③ 网关探测区（自 components/WorkerEnvPanel.ets
 * 行为保持拆出）。
 *
 * Web 1:1：Divider + desc + 单一 wrap 行【模型按钮（未设模型提示）→
 * 修复网关授权 → MCP 选择器+按钮 / 无 MCP 提示】+ 结果条（绿/红 +
 * sub {consumer} · {ms} ms + 可关）；按钮均 antd default 样式 →
 * App card_bg 底 + line 边框。
 *
 * 状态同步模型（段组件同款）：worker 源数据（model/mcpServers）/
 * 探测 busy/选中/结果/修复 busy 全部 @Prop 自面板壳上提；门控纯核走
 * services/worker-env/envCore（modelProbeEnabledOf/mcpProbeEnabledOf/
 * repairEnabledOf/mcpLabelOf/mcpSelIndexOf）；交互经回调回壳逻辑方法
 * （onProbeModel/onProbeMcp/onMcpSelect/onRepair/onClearRes）。
 */
import { LengthMetrics } from '@kit.ArkUI';
import { t } from '../../services/I18n';
import { McpServerInfo } from '../../services/AtTeam';
import { UiTokens } from '../../theme/UiTokens';
import {
  mcpLabelOf, mcpSelIndexOf, modelProbeEnabledOf, mcpProbeEnabledOf,
  repairEnabledOf
} from '../../services/worker-env/envCore';
import { EnvZoneDivider } from './EnvStrips';

@Component
export struct EnvProbeSection {
  aboutToAppear(): void {}

  @Prop workerModel: string = '';
  @Prop mcpList: McpServerInfo[] = [];
  // 'loading' | 'ready' | 'error'（诚实空态门：未 ready 不显「未设置模型/无 MCP」）
  @Prop loadState: string = 'loading';
  @Prop probeBusy: string = '';   // '' | 'model' | 'mcp'
  @Prop probeMcpSel: string = '';
  @Prop probeResOk: boolean = false;
  @Prop probeResText: string = '';
  @Prop probeResSub: string = '';
  @Prop authBusy: boolean = false;

  onProbeModel: () => void = (): void => {};
  onProbeMcp: () => void = (): void => {};
  onMcpSelect: (index: number) => void = (index: number): void => {};
  onRepair: () => void = (): void => {};
  onClearRes: () => void = (): void => {};

  // MCP 选择器选项（Web `name + (transport ? ' · ' + transport)` 同款）
  private mcpOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    for (const m of this.mcpList) {
      out.push({ value: mcpLabelOf(m) });
    }
    return out;
  }

  private selIndex(): number {
    return mcpSelIndexOf(this.mcpList, this.probeMcpSel);
  }

  build() {
    Column({ space: 6 }) {
      EnvZoneDivider({ title: t($r('app.string.at_env_probe_title')) })
      Text(t($r('app.string.at_env_probe_desc')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        Button(this.probeBusy === 'model'
          ? t($r('app.string.at_env_probe_busy')) : t($r('app.string.at_env_probe_model')))
          .fontSize(UiTokens.fsChip)
          .height(28)
          .padding({ left: 12, right: 12 })
          .borderRadius(14)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .border({ width: 1, color: $r('app.color.line') })
          .stateEffect(false)
          .enabled(modelProbeEnabledOf(this.workerModel, this.probeBusy))
          .onClick((): void => {
            this.onProbeModel();
          })
        // 诚实空态（App 惰性加载适配，Web worker prop 恒为实数据无此态）：
        // detail 未 ready 时 worker 是占位空记录——「未设置模型」尚不可知，
        // 误挂会误导排障；loading/error 由顶部条带说明状态
        if (this.loadState === 'ready' && this.workerModel.length === 0) {
          Text(t($r('app.string.at_env_probe_no_model')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
        }
        Button(this.authBusy ? t($r('app.string.at_env_repair_busy')) : t($r('app.string.at_env_repair')))
          .fontSize(UiTokens.fsChip)
          .height(28)
          .padding({ left: 12, right: 12 })
          .borderRadius(14)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .border({ width: 1, color: $r('app.color.line') })
          .stateEffect(false)
          .enabled(repairEnabledOf(this.workerModel, this.authBusy))
          .onClick((): void => {
            this.onRepair();
          })
        if (this.mcpList.length > 0) {
          Select(this.mcpOptions())
            .value(mcpLabelOf(this.mcpList[this.selIndex()]))
            .selected(this.selIndex())
            .onSelect((index: number): void => {
              this.onMcpSelect(index);
            })
            .width(180)
          Button(this.probeBusy === 'mcp'
            ? t($r('app.string.at_env_probe_busy')) : t($r('app.string.at_env_probe_mcp')))
            .fontSize(UiTokens.fsChip)
            .height(28)
            .padding({ left: 12, right: 12 })
            .borderRadius(14)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line') })
            .stateEffect(false)
            .enabled(mcpProbeEnabledOf(this.mcpList.length, this.probeBusy))
            .onClick((): void => {
              this.onProbeMcp();
            })
        } else if (this.loadState === 'ready') {
          // 诚实空态同上：未 ready 时「无用户自定义 MCP」尚不可知
          Text(t($r('app.string.at_env_probe_no_mcp')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
        }
      }
      .width('100%')
      if (this.probeResText.length > 0) {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text(this.probeResText)
              .fontSize(UiTokens.fsCaption)
              .fontColor(this.probeResOk ? $r('app.color.status_success') : $r('app.color.status_error'))
            if (this.probeResSub.length > 0) {
              Text(this.probeResSub)
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_secondary'))
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          Text('×')
            .fontSize(14)
            .fontColor(this.probeResOk ? $r('app.color.status_success') : $r('app.color.status_error'))
            .padding({ left: 4, right: 4 })
            .onClick((): void => {
              this.onClearRes();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ left: 10, right: 10, top: 8, bottom: 8 })
        .borderRadius(6)
        .backgroundColor(this.probeResOk ? $r('app.color.success_bg') : $r('app.color.danger_bg'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
