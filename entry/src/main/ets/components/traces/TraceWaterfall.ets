/*
 * Trace 观测页行卡 —— 列表行 / 瀑布行 / 单步详情体（纯展示组件；状态与取数都在 TracesPage）。
 * 列表行字段按契约 summary：name / 时间 / userId(Worker) / session 尾号 / latency / cost /
 * stats（模型·工具·失败·Token 聚合，不展开步骤）。
 * 瀑布行 = 时间比例条（left/width 由 AtTraces.waterfallRowsOf 算好）+ 层级缩进 + 状态色：
 *   ERROR → status_error / GENERATION → wf_purple（模型调用）/ 其他（TOOL 等）→ wf_ready_cyan。
 * Web 参照：上游 Web 工作台 tracing 瀑布区（父子关系 · timeline · duration 三列）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import {
  TraceSummaryItem, TraceStats, WaterfallRow,
  traceTimeOf, latencyTextOf, costTextOf, sessionTailOf
} from '../../services/AtTraces';

const TRACES_MONO: string = 'HarmonyOS Sans Mono';

// ───────────────────────── 列表行 ─────────────────────────

@Component
export struct TraceRowCard {
  item: TraceSummaryItem = new TraceSummaryItem();
  @Prop isDark: boolean = false;
  onTap: () => void = (): void => {};

  private statsLine(): string {
    const s: TraceStats | null = this.item.stats;
    if (s === null) {
      return '';
    }
    const parts: string[] = [];
    parts.push(tf($r('app.string.at_trace_model_count'), s.modelCalls));
    parts.push(tf($r('app.string.at_trace_tool_count'), s.toolCalls));
    const failed: number = s.failedModels + s.failedTools;
    if (failed > 0) {
      parts.push(tf($r('app.string.at_trace_fail_count'), failed));
    }
    if (s.tokens !== null) {
      parts.push(tf($r('app.string.at_trace_token_count'), s.tokens as number));
    }
    return parts.join(' · ');
  }

  private hasFail(): boolean {
    const s: TraceStats | null = this.item.stats;
    return s !== null && (s.failedModels > 0 || s.failedTools > 0);
  }

  private a11yText(): string {
    const name: string = this.item.name.length > 0 ? this.item.name : this.item.id;
    return `${name} · ${traceTimeOf(this.item.timestamp)} · ${latencyTextOf(this.item.latency)}`;
  }

  build() {
    Column({ space: 6 }) {
      Row() {
        Text(this.item.name.length > 0 ? this.item.name : this.item.id)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(latencyTextOf(this.item.latency))
          .fontSize(UiTokens.fsSecondary)
          .fontFamily(TRACES_MONO)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 10 }) {
        Text(traceTimeOf(this.item.timestamp))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
        if (this.item.userId.length > 0) {
          Text(this.item.userId)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        if (this.item.sessionId.length > 0) {
          Text(sessionTailOf(this.item.sessionId))
            .fontSize(UiTokens.fsCaption)
            .fontFamily(TRACES_MONO)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
        }
        Text(costTextOf(this.item.totalCost))
          .fontSize(UiTokens.fsCaption)
          .fontFamily(TRACES_MONO)
          .fontColor(this.item.totalCost !== null && this.item.totalCost > 0
            ? $r('app.color.text_secondary') : $r('app.color.text_tertiary'))
          .maxLines(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.statsLine().length > 0) {
        Text(this.statsLine())
          .fontSize(UiTokens.fsChip)
          .fontColor(this.hasFail() ? $r('app.color.status_error') : $r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding({ top: 10, right: 10, bottom: 10, left: 10 })
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(8)
    .margin({ bottom: 8 })
    .accessibilityText(this.a11yText())
    .onClick((): void => {
      this.onTap();
    })
  }
}

// ───────────────────────── 瀑布行 ─────────────────────────

@Component
export struct WaterfallRowCard {
  row: WaterfallRow = new WaterfallRow();
  @Prop isDark: boolean = false;
  onTap: () => void = (): void => {};

  private barColor(): Resource {
    const s = this.row.step;
    if (s.level === 'ERROR') {
      return $r('app.color.status_error');
    }
    if (s.type === 'GENERATION') {
      return $r('app.color.wf_purple');
    }
    return $r('app.color.wf_ready_cyan');
  }

  private metaLine(): string {
    const s = this.row.step;
    const parts: string[] = [];
    if (s.type.length > 0) {
      parts.push(s.type);
    }
    if (s.level.length > 0 && s.level !== 'DEFAULT') {
      parts.push(s.level);
    }
    if (s.model.length > 0) {
      parts.push(s.model);
    }
    if (s.tokens !== null) {
      parts.push(tf($r('app.string.at_trace_step_tokens'), s.tokens as number));
    }
    return parts.join(' · ');
  }

  private barLeft(): string {
    return `${Math.min(99.5, this.row.left)}%`;
  }

  private barWidth(): string {
    return `${Math.max(0.5, Math.min(this.row.width, 100))}%`;
  }

  private durationText(): string {
    const ms: number = this.row.durationMs;
    if (ms >= 1000) {
      return `${(ms / 1000).toFixed(2)}s`;
    }
    return `${Math.round(ms)}ms`;
  }

  private a11yText(): string {
    const s = this.row.step;
    const name: string = s.name.length > 0 ? s.name : s.id;
    return `${name} · ${this.durationText()}`;
  }

  build() {
    Row() {
      // 左列：name + meta（层级缩进，深度封顶 6 层）
      Column({ space: 2 }) {
        Text(`${this.row.depth > 0 ? '↳ ' : ''}${this.row.step.name.length > 0 ? this.row.step.name : '—'}`)
          .fontSize(UiTokens.fsCaption)
          .fontWeight(500)
          .fontColor(this.row.step.level === 'ERROR' ? $r('app.color.status_error')
            : $r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.metaLine().length > 0) {
          Text(this.metaLine())
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .padding({ left: Math.min(this.row.depth, 6) * 10 })
      .layoutWeight(3)
      .margin({ right: 8 })

      // 中列：时间比例条（轨道 + 条；left/width 百分比相对轨道宽）
      Row() {
        Row()
          .height(10)
          .width(this.barWidth())
          .backgroundColor(this.barColor())
          .borderRadius(2)
          .margin({ left: this.barLeft() })
      }
      .width('100%')
      .height(16)
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(3)
      .clip(true)
      .alignItems(VerticalAlign.Center)
      .layoutWeight(4)

      // 右列：duration
      Text(this.durationText())
        .fontSize(UiTokens.fsChip)
        .fontFamily(TRACES_MONO)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 8 })
        .maxLines(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 6, right: 8, bottom: 6, left: 8 })
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(8)
    .margin({ bottom: 6 })
    .accessibilityText(this.a11yText())
    .onClick((): void => {
      this.onTap();
    })
  }
}

// ───────────────────────── 单步详情体（span 对话框内容）─────────────────────────

@Component
export struct SpanDetailBody {
  @Prop metaLine: string = '';
  @Prop inputText: string = '';
  @Prop outputText: string = '';
  @Prop metaText: string = '';
  @Prop inputTrunc: boolean = false;
  @Prop outputTrunc: boolean = false;
  @Prop metaTrunc: boolean = false;
  @Prop isDark: boolean = false;
  @Prop loading: boolean = false;
  @Prop err: string = '';

  @Builder
  jsonSection(title: string, text: string, trunc: boolean) {
    Column({ space: 4 }) {
      Row() {
        Text(title)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
        if (trunc) {
          Text(t($r('app.string.at_trace_span_truncated')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
            .maxLines(1)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (text.length > 0) {
        // 等宽 JSON 块；配色口径同 OpsLogPage（深色 #c9d1d9 on #0d1117 / 浅色 #24292f on #f6f8fa）
        Text(text)
          .fontSize(UiTokens.fsCaption)
          .lineHeight(18)
          .fontFamily(TRACES_MONO)
          .fontColor(this.isDark ? '#c9d1d9' : '#24292f')
          .backgroundColor(this.isDark ? '#0d1117' : '#f6f8fa')
          .padding(8)
          .borderRadius(8)
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
      } else {
        Text(t($r('app.string.at_trace_span_none')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: 10 }) {
      if (this.loading) {
        Row() {
          LoadingProgress()
            .width(18)
            .height(18)
            .color($r('app.color.text_tertiary'))
          Text(t($r('app.string.at_trace_span_loading')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 8 })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 24, bottom: 24 })
      } else if (this.err.length > 0) {
        Text(this.err)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .backgroundColor($r('app.color.danger_bg'))
          .borderRadius(8)
          .padding(10)
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
      } else {
        if (this.metaLine.length > 0) {
          Text(this.metaLine)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        this.jsonSection(t($r('app.string.at_trace_span_input')), this.inputText, this.inputTrunc)
        this.jsonSection(t($r('app.string.at_trace_span_output')), this.outputText, this.outputTrunc)
        this.jsonSection(t($r('app.string.at_trace_span_meta')), this.metaText, this.metaTrunc)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
