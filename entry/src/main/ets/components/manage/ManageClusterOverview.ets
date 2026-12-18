/*
 * 集群域概览（管理工作台集群 tab L1 顶部）：
 *   集群状态键值卡 + 控制器/集群版本行；SGLang 负载 rank 卡。
 * 取数走共享数据层（fetchClusterStatus/fetchClusterInfo/fetchControllerVersion/fetchSglangLoads，
 * 与 OpsPage 同源，不复制 OpsPage 页内编排）；概览不做实时监控——激活态 15s 轮询 +
 * 手动刷新（OpsPage 仍是 1s/5s 自适应的实时运维页，入口可达）。
 *
 * 提取（原 OpsPage 同构 builder，OpsPage 改为调用本文件组件，行为不变）：
 *   - StatusKvCard ← OpsPage.statusCard；
 *   - SglangRankCard ← OpsPage.rankCard（rankTag 纯函数同源导出）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { AtConnection } from '../../services/ConnectionStore';
import { fetchClusterStatus, fetchClusterInfo, fetchControllerVersion, ClusterInfo, ControllerVersion } from '../../services/AtOps';
import { SglangLoads, SglangRank, fetchSglangLoads } from '../../services/AtData';

const OVERVIEW_POLL_MS: number = 15000;

// ── 提取：OpsPage.rankTagText / rankTagColor（纯函数，两页共用） ──

export function sglangRankTagText(rank: SglangRank): string {
  const busy: number = rank.numRunningReqs + rank.numWaitingReqs;
  if (busy === 0) {
    return t($r('app.string.at_ops_idle'));
  }
  if (rank.numWaitingReqs > 0) {
    return tf($r('app.string.at_ops_queued_tag'), rank.numWaitingReqs);
  }
  return tf($r('app.string.at_ops_running_tag'), rank.numRunningReqs);
}

// rank 状态标签三色（antd.Tag 预设 green/orange/blue 的 text/bg/border 三元组）
interface SglangRankTagStyle {
  text: Resource;
  bg: Resource;
  border: Resource;
}

export function sglangRankTagStyle(rank: SglangRank): SglangRankTagStyle {
  const busy: number = rank.numRunningReqs + rank.numWaitingReqs;
  if (busy === 0) {
    return {
      text: $r('app.color.tag_green_text'),
      bg: $r('app.color.tag_green_bg'),
      border: $r('app.color.tag_green_border')
    };
  }
  if (rank.numWaitingReqs > 0) {
    return {
      text: $r('app.color.tag_orange_text'),
      bg: $r('app.color.tag_orange_bg'),
      border: $r('app.color.tag_orange_border')
    };
  }
  return {
    text: $r('app.color.tag_blue_text'),
    bg: $r('app.color.tag_blue_bg'),
    border: $r('app.color.tag_blue_border')
  };
}

// 提取：OpsPage.statusCard（状态键值卡）；label 不用 key（CustomComponent 保留属性名）
@Component
export struct StatusKvCard {
  @Prop label: string = '';
  @Prop value: string = '';

  build() {
    Column() {
      Text(this.label)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.value.length > 0) {
        Text(this.value)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ top: 4 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding({ top: 10, right: 12, bottom: 10, left: 12 })
    .backgroundColor($r('app.color.card_bg'))
    .border({ width: 1, color: $r('app.color.line') })
    .borderRadius(8)
  }
}

// 提取：OpsPage.rankCard（SGLang 单 rank 负载卡；kvChanged = 相对上次轮询 KV 有变化）
@Component
export struct SglangRankCard {
  rank: SglangRank = {
    dpRank: 0, numRunningReqs: 0, numWaitingReqs: 0, numUsedTokens: 0, poolTotalTokens: 0,
    tokenUsage: 0, utilization: 0, cacheHitRate: 0, genThroughput: 0, maxRunningRequests: 0,
    memWeightGb: 0, memKvGb: 0, memGraphGb: 0
  };
  accelerator: string = '';
  kvChanged: boolean = false;

  build() {
    Column({ space: 4 }) {
      Row() {
        Text(`${(this.accelerator.length > 0) ? this.accelerator : 'GPU'} · DP ${this.rank.dpRank}`)
          .fontSize(UiTokens.fsCaption)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        // 状态标签 = antd.Tag 预设色（green 空闲 / orange 排队 / blue 运行中）
        Text(sglangRankTagText(this.rank))
          .fontSize(UiTokens.fsChip)
          .fontColor(sglangRankTagStyle(this.rank).text)
          .backgroundColor(sglangRankTagStyle(this.rank).bg)
          .border({ width: 1, color: sglangRankTagStyle(this.rank).border })
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .flexShrink(0)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row() {
        Text() {
          Span(`${t($r('app.string.at_ops_run'))} `)
          Span(`${this.rank.numRunningReqs}${this.rank.maxRunningRequests > 0 ? `/${this.rank.maxRunningRequests}` : ''}`)
            .fontWeight(FontWeight.Bold)
        }
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        Text() {
          Span(`${t($r('app.string.at_ops_queued'))} `)
          Span(`${this.rank.numWaitingReqs}`)
            .fontWeight(FontWeight.Bold)
        }
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 12 })
        Text() {
          Span(`${t($r('app.string.at_ops_throughput'))} `)
          Span(this.rank.genThroughput > 0 ? `${this.rank.genThroughput.toFixed(1)} tok/s` : '—')
            .fontWeight(FontWeight.Bold)
        }
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 12 })
      }
      .width('100%')

      Row() {
        if (this.kvChanged) {
          Column()
            .width(7)
            .height(7)
            .borderRadius(4)
            .backgroundColor($r('app.color.status_success'))
            .margin({ right: 5 })
        }
        Text(`${t($r('app.string.at_ops_kv'))} ${this.rank.numUsedTokens.toLocaleString()}${this.rank.poolTotalTokens > 0 ? `/${this.rank.poolTotalTokens.toLocaleString()}` : ''} tokens · ${t($r('app.string.at_ops_hit'))} ${Math.round(this.rank.cacheHitRate * 100)}%`)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.rank.memWeightGb > 0 || this.rank.memKvGb > 0) {
        Text(tf($r('app.string.at_ops_mem'),
          this.rank.memWeightGb.toFixed(1), this.rank.memKvGb.toFixed(1), this.rank.memGraphGb.toFixed(1)))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }

      Row() {
        Text(t($r('app.string.at_ops_kv_usage')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .width(64)
        Progress({ value: Math.min(Math.round(this.rank.tokenUsage * 100), 100), total: 100, type: ProgressType.Linear })
          .layoutWeight(1)
          .color(Math.round(this.rank.tokenUsage * 100) > 85 ? $r('app.color.status_error') : $r('app.color.status_success'))
          .backgroundColor($r('app.color.card_bg'))
        Text(`${Math.round(this.rank.tokenUsage * 100)}%`)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .width(38)
          .textAlign(TextAlign.End)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding({ top: 10, right: 12, bottom: 10, left: 12 })
    .backgroundColor($r('app.color.card_bg'))
    .border({ width: 1, color: $r('app.color.line') })
    .borderRadius(8)
  }
}

// 集群概览（激活才取数；激活态 15s 轮询）
@Component
export struct ManageClusterOverview {
  conn: AtConnection | null = null;
  @Prop isDark: boolean = false;
  @Prop wide: boolean = false;
  @Prop @Watch('onActiveChange') active: boolean = false;
  onRefresh: () => void = (): void => {};

  @State status: Record<string, Object> | null = null;
  @State statusKeys: string[] = [];
  @State cluster: ClusterInfo | null = null;
  @State ctlVersion: ControllerVersion | null = null;
  @State sglang: SglangLoads | null = null;
  @State sglangOff: boolean = false;
  @State sglangError: string = '';
  @State loading: boolean = false;
  private timerId: number = -1;

  aboutToAppear(): void {
    if (this.active) {
      void this.loadAll();
    }
  }

  aboutToDisappear(): void {
    this.stopTimer();
  }

  private onActiveChange(): void {
    if (this.active) {
      void this.loadAll();
      this.startTimer();
    } else {
      this.stopTimer();
    }
  }

  private startTimer(): void {
    this.stopTimer();
    this.timerId = setTimeout((): void => {
      void this.loadAll();
    }, OVERVIEW_POLL_MS);
  }

  private stopTimer(): void {
    if (this.timerId >= 0) {
      clearTimeout(this.timerId);
      this.timerId = -1;
    }
  }

  private statusValue(v: Object): string {
    if (v === undefined || v === null) {
      return '—';
    }
    if (typeof v === 'object') {
      return JSON.stringify(v);
    }
    return String(v);
  }

  private async loadAll(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.loading = false;
      return;
    }
    if (this.status === null && this.sglang === null) {
      this.loading = true;
    }
    // 四路并取（静默降级：单路失败不影响其余，与 OpsPage 同口径）
    const st: Promise<void> = (async (): Promise<void> => {
      try {
        const data: Record<string, Object> | null = await fetchClusterStatus(c);
        this.status = data;
        this.statusKeys = data === null ? [] : Object.keys(data);
      } catch (e) {
      }
    })();
    const ci: Promise<void> = (async (): Promise<void> => {
      try {
        this.cluster = await fetchClusterInfo(c, false);
      } catch (e) {
      }
    })();
    const cv: Promise<void> = (async (): Promise<void> => {
      try {
        this.ctlVersion = await fetchControllerVersion(c, false);
      } catch (e) {
      }
    })();
    const sg: Promise<void> = (async (): Promise<void> => {
      try {
        const r = await fetchSglangLoads(c);
        if (r.off) {
          this.sglangOff = true;
          this.sglang = null;
          this.sglangError = '';
        } else {
          this.sglangOff = false;
          if (r.loads !== null) {
            this.sglang = r.loads;
            this.sglangError = '';
          } else {
            this.sglangError = r.error;
          }
        }
      } catch (e) {
      }
    })();
    await Promise.all([st, ci, cv, sg]);
    this.loading = false;
    if (this.active) {
      this.startTimer();
    }
  }

  @Builder
  versionRow(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .width(96)
      Text(value.length > 0 ? value : '—')
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  build() {
    Column({ space: 8 }) {
      // 标题行（手动刷新）
      Row() {
        Text(t($r('app.string.at_manage_cluster_overview')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
        Image($r('app.media.refresh_cw'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_secondary'))
          .onClick((): void => {
            this.onRefresh();
            void this.loadAll();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.loading && this.status === null && this.sglang === null) {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 24, bottom: 24 })
      } else {
        // 状态键值卡（宽屏两列）
        if (this.statusKeys.length > 0) {
          Grid() {
            ForEach(this.statusKeys, (key: string) => {
              GridItem() {
                StatusKvCard({
                  label: key,
                  value: this.status !== null ? this.statusValue(this.status[key]) : '—'
                })
              }
            }, (key: string) => `kv:${key}`)
          }
          .columnsTemplate(this.wide ? '1fr 1fr' : '1fr')
          .rowsGap(8)
          .columnsGap(8)
          .width('100%')
          .scrollBar(BarState.Off)
        }
        // 版本行（控制器 / 集群 / 网关）
        Column({ space: 6 }) {
          this.versionRow(t($r('app.string.at_manage_ctl_version')),
            this.ctlVersion !== null ? `${this.ctlVersion.controller}${this.ctlVersion.kubeMode.length > 0 ? ` · ${this.ctlVersion.kubeMode}` : ''}` : '')
          this.versionRow(t($r('app.string.at_manage_cluster_version')),
            this.cluster !== null ? (this.cluster.agentteamsVersion !== null ? this.cluster.agentteamsVersion as string : '') : '')
          this.versionRow(t($r('app.string.at_manage_higress_version')),
            this.cluster !== null ? (this.cluster.higressVersion !== null ? this.cluster.higressVersion as string : (this.cluster.higressError.length > 0 ? this.cluster.higressError : '')) : '')
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .borderRadius(8)
        .backgroundColor($r('app.color.card_surface'))

        // SGLang 负载（off = 模块未启用整段隐藏，与 OpsPage 同口径）
        if (!this.sglangOff && this.sglang !== null) {
          ForEach(this.sglang.ranks, (rank: SglangRank) => {
            SglangRankCard({
              rank: rank,
              accelerator: this.sglang !== null ? this.sglang.accelerator : '',
              kvChanged: false
            })
          }, (rank: SglangRank) => `sg:${rank.dpRank}`)
        }
        if (!this.sglangOff && this.sglang === null && this.sglangError.length > 0) {
          Text(this.sglangError)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: UiTokens.cardVGap })
  }
}
