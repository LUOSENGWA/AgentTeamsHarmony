/*
 * 运行诊断行卡 —— 运行诊断页表格行（monitoring 快照 item）。
 * 行字段：kind 徽标 / name / runtime / phase / availability 四色徽标 /
 * CPU% / 内存 MB（limit 存在时显 x/limit）/ 重启次数（>0 红色）/ OOM 红色徽标 / 原因小字。
 * 可空指针字段未知显示「—」（字段缺省 ≠ 真实值 0）。
 * 行可点 → 打开「容器日志」半模态（onTap）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { MonitoringItem, ContainerMetrics, cpuTextOf, memTextOf } from '../../services/AtMonitoring';

@Component
export struct DiagRowCard {
  item: MonitoringItem = new MonitoringItem();
  @Prop isDark: boolean = false;
  onTap: () => void = (): void => {};

  private kindLabel(): string {
    const k: string = this.item.kind;
    if (k === 'worker') {
      return t($r('app.string.common_worker'));
    }
    if (k === 'manager') {
      return t($r('app.string.at_diag_kind_manager'));
    }
    if (k === 'component') {
      return t($r('app.string.at_diag_kind_component'));
    }
    return k.length > 0 ? k : '—';
  }

  private availLabel(): string {
    const a: string = this.item.availability;
    if (a === 'available') {
      return t($r('app.string.at_diag_avail_available'));
    }
    if (a === 'unsupported') {
      return t($r('app.string.at_diag_avail_unsupported'));
    }
    if (a === 'missing') {
      return t($r('app.string.at_diag_avail_missing'));
    }
    return t($r('app.string.at_diag_avail_error'));
  }

  // availability 四色：available = 绿 / unsupported = 中性灰 / missing = 琥珀 / error = 红
  private availColor(): Resource {
    const a: string = this.item.availability;
    if (a === 'available') {
      return $r('app.color.status_success');
    }
    if (a === 'unsupported') {
      return $r('app.color.text_secondary');
    }
    if (a === 'missing') {
      return $r('app.color.status_warning');
    }
    return $r('app.color.status_error');
  }

  private availBg(): Resource {
    const a: string = this.item.availability;
    if (a === 'available') {
      return $r('app.color.success_bg');
    }
    if (a === 'unsupported') {
      return $r('app.color.card_bg');
    }
    if (a === 'missing') {
      return $r('app.color.warning_bg');
    }
    return $r('app.color.danger_bg');
  }

  // 第二行：runtime · phase · agentStatus（空字段省略）
  private subLine(): string {
    const parts: string[] = [];
    if (this.item.runtime.length > 0) {
      parts.push(this.item.runtime);
    }
    if (this.item.phase.length > 0) {
      parts.push(this.item.phase);
    }
    if (this.item.agentStatus.length > 0) {
      parts.push(this.item.agentStatus);
    }
    return parts.join(' · ');
  }

  private cpuText(): string {
    const m: ContainerMetrics | null = this.item.metrics;
    return m !== null ? cpuTextOf(m.cpuPercent) : '—';
  }

  private memText(): string {
    const m: ContainerMetrics | null = this.item.metrics;
    return m !== null ? memTextOf(m.memoryUsageBytes, m.memoryLimitBytes) : '—';
  }

  private restartCountText(): string {
    const m: ContainerMetrics | null = this.item.metrics;
    return m !== null ? `${m.restartCount}` : '—';
  }

  private hasRestart(): boolean {
    const m: ContainerMetrics | null = this.item.metrics;
    return m !== null && m.restartCount > 0;
  }

  private oomKilled(): boolean {
    const m: ContainerMetrics | null = this.item.metrics;
    return m !== null && m.oomKilled;
  }

  // 原因小字色：error = 红 / missing = 琥珀 / 其余（unsupported）= 三级字
  private reasonColor(): Resource {
    const a: string = this.item.availability;
    if (a === 'error') {
      return $r('app.color.status_error');
    }
    if (a === 'missing') {
      return $r('app.color.status_warning');
    }
    return $r('app.color.text_tertiary');
  }

  private a11yText(): string {
    return `${this.item.name.length > 0 ? this.item.name : '—'} · ${this.kindLabel()} · ${this.availLabel()}`;
  }

  build() {
    Column({ space: 6 }) {
      Row() {
        // kind 徽标
        Text(this.kindLabel())
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .border({ width: 1, color: $r('app.color.line') })
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .maxLines(1)
        Text(this.item.name.length > 0 ? this.item.name : '—')
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 6 })
        // availability 四色徽标
        Text(this.availLabel())
          .fontSize(UiTokens.fsChip)
          .fontWeight(600)
          .fontColor(this.availColor())
          .backgroundColor(this.availBg())
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .maxLines(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.subLine().length > 0) {
        Text(this.subLine())
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }

      // 指标行：CPU / 内存 / 重启次数 / OOM 徽标
      Row({ space: 10 }) {
        Text(`${t($r('app.string.at_diag_cpu'))} ${this.cpuText()}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${t($r('app.string.at_diag_mem'))} ${this.memText()}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        // 重启次数 >0 红色
        Text(`${t($r('app.string.at_diag_restarts'))} ${this.restartCountText()}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor(this.hasRestart() ? $r('app.color.status_error') : $r('app.color.text_secondary'))
          .maxLines(1)
        if (this.oomKilled()) {
          Text(t($r('app.string.at_diag_oom')))
            .fontSize(UiTokens.fsChip)
            .fontWeight(600)
            .fontColor($r('app.color.status_error'))
            .backgroundColor($r('app.color.danger_bg'))
            .borderRadius(10)
            .padding({ left: 8, right: 8, top: 1, bottom: 1 })
            .maxLines(1)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.item.reason.length > 0) {
        Text(this.item.reason)
          .fontSize(UiTokens.fsChip)
          .fontColor(this.reasonColor())
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
      }
      if (this.item.localError) {
        Text(t($r('app.string.at_diag_local_error')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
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
