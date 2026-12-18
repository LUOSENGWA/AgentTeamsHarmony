/*
 * 中栏 · 团队拓扑面板（工作台插件 manage/TeamSection.tsx TeamTopologyPane:512-765 1:1 移植）。
 *
 * 区块序：团队头（名称 / 成员数 / 设置齿轮 44vp）→ 描述与元信息 → 千锻入口卡 →
 * 节点列表（Leader 置顶；头像 + 名字 + 角色 + 子会话徽标 + 状态灯 + 相位）→
 * Manager 摘要行（点击 → 右栏 Manager 详情）。
 *
 * 零裁切：中栏行内除「团队名 / Worker 名」这类单行语义标题外不使用省略号——
 * 角色、子会话数、状态文案均定宽短文本；模型不在此行显示（插件同款，避免 96vp
 * 截断 chip）。名字仍保留 maxLines(1) 省略，属于标题类单行例外。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import {
  WorkerInfo, WorkerSpawnGroup, WorkerTreeTeam, SpawnNode, SpawnsResult, ManagerInfo
} from '../../services/AtTeam';
import {
  phaseColor, roleTag, runtimeLabel,
  workerLifecycleBadgeVisible, workerLifecycleBadges, workerLifecycleKeyOf
} from './TeamHelpers';

@Component
export struct TeamTopologyPane {
  @Prop teamName: string = '';
  @Prop description: string = '';
  @Prop memberCount: number = 0;
  @Prop readyText: string = '';
  @Prop leaderText: string = '';
  @Prop heartbeatText: string = '';
  // 团队分组（room-fallback 时页面把 workerGroups 包一层无主团队块）
  @Prop sections: WorkerTreeTeam[] = [];
  @Prop workers: WorkerInfo[] = [];
  @Prop spawnData: SpawnsResult | null = null;
  @Prop selectedWorker: string = '';
  @Prop selectedManager: string = '';
  @Prop managers: ManagerInfo[] = [];
  @Prop l1: boolean = false;
  @Prop showConfig: boolean = false;
  @Prop emptyText: string = '';
  onGear: () => void = (): void => {};
  onWorker: (name: string) => void = (name: string): void => { void name; };
  onManager: (name: string) => void = (name: string): void => { void name; };
  onMillforge: () => void = (): void => {};

  private workerInfoOf(name: string): WorkerInfo | null {
    for (const w of this.workers) {
      if (w.name === name) {
        return w;
      }
    }
    return null;
  }

  private spawnsOf(name: string): SpawnNode[] {
    const d: SpawnsResult | null = this.spawnData;
    if (d === null) {
      return [];
    }
    for (const bw of d.byWorker) {
      if (bw.name === name) {
        return bw.roots;
      }
    }
    return [];
  }

  private spawnCount(g: WorkerSpawnGroup): number {
    let n: number = 0;
    for (const r of this.spawnsOf(g.worker_name)) {
      n += 1;
      for (const c of r.children) {
        n += 1;
      }
    }
    if (g.spawns.length > 0) {
      n = g.spawns.length;
    }
    return n;
  }

  private phaseOf(g: WorkerSpawnGroup): string {
    if (g.phase.length > 0) {
      return g.phase;
    }
    const w: WorkerInfo | null = this.workerInfoOf(g.worker_name);
    if (w !== null) {
      return w.phase.length > 0 ? w.phase : w.state;
    }
    return '';
  }

  private isLeader(g: WorkerSpawnGroup): boolean {
    return g.role === 'leader' || g.role === 'team_leader';
  }

  // 段重建关键帧：本段 worker 的生命周期状态（admin 的 updating/retrying/containerManaged
  // 等，经既有 helper 派生）汇总。admin 后到或轮询变化 → key 变化 → 段重建，行拿到最新
  // WorkerInfo（ForEach 同 key 不刷新 @Prop/闭包数据）；旧控制器正常态恒 `0000` → 稳定。
  private sectionLifecycleKey(tm: WorkerTreeTeam): string {
    let key: string = '';
    for (const g of tm.workers) {
      key += `${g.worker_name}=${workerLifecycleKeyOf(this.workerInfoOf(g.worker_name))};`;
    }
    return key;
  }

  // Leader 置顶，其余保序（插件 ordered sort 同款）
  private ordered(groups: WorkerSpawnGroup[]): WorkerSpawnGroup[] {
    const arr: WorkerSpawnGroup[] = groups.slice();
    arr.sort((a: WorkerSpawnGroup, b: WorkerSpawnGroup): number => {
      const al: number = this.isLeader(a) ? 0 : 1;
      const bl: number = this.isLeader(b) ? 0 : 1;
      return al - bl;
    });
    return arr;
  }

  private initialOf(name: string): string {
    return name.length > 0 ? name.slice(0, 1).toUpperCase() : '?';
  }

  @Builder
  avatarBadge(name: string, size: number) {
    Stack({ alignContent: Alignment.Center }) {
      Circle()
        .width(size)
        .height(size)
        .fill($r('app.color.card_bg'))
      Text(this.initialOf(name))
        .width(size)
        .height(size)
        .textAlign(TextAlign.Center)
        .fontSize(size >= 36 ? 14 : 12)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_secondary'))
    }
    .width(size)
    .height(size)
  }

  @Builder
  metaLine(label: string, value: string) {
    Row() {
      Text(label)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .flexShrink(0)
      Text(value)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 6 })
        .layoutWeight(1)
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ top: 4 })
  }

  @Builder
  headerBlock() {
    Column() {
      Row() {
        Image($r('app.media.users_round'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_secondary'))
          .flexShrink(0)
        Text(this.teamName)
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 6 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.memberCount >= 0
          ? tf($r('app.string.at_team_member_count'), this.memberCount) : '—')
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .flexShrink(0)
          .margin({ left: 8 })
        if (this.showConfig) {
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
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.description.length > 0) {
        Text(this.description)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 4 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      if (this.readyText.length > 0) {
        Text(this.readyText)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 6, right: 6, top: 1, bottom: 1 })
          .margin({ top: 6 })
      }
      if (this.leaderText.length > 0) {
        this.metaLine(t($r('app.string.at_team_col_leader')), this.leaderText)
      }
      if (this.heartbeatText.length > 0) {
        this.metaLine(t($r('app.string.at_team_meta_heartbeat')), this.heartbeatText)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
  }

  @Builder
  millforgeCard() {
    Row() {
      Image($r('app.media.millforge_logo'))
        .height(30)
        .constraintSize({ maxWidth: 56 })
        .objectFit(ImageFit.Contain)
      Column() {
        Text(t($r('app.string.at_millforge_entry')))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
        Text(t($r('app.string.at_millforge_entry_desc')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 2 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 10 })
      Image($r('app.media.chevron_right'))
        .width(16)
        .height(16)
        .fillColor($r('app.color.text_tertiary'))
        .margin({ left: 4 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: UiTokens.cardVGap })
    .onClick((): void => {
      this.onMillforge();
    })
  }

  @Builder
  workerRow(g: WorkerSpawnGroup) {
    Column() {
      Row() {
        this.avatarBadge(g.worker_name, 30)
        Text(g.worker_name)
          .fontSize(UiTokens.fsBody)
          .fontWeight(this.isLeader(g) ? FontWeight.Bold : FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 8 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(roleTag(g.role))
          .fontSize(UiTokens.fsChip)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_secondary'))
          .flexShrink(0)
          .margin({ left: 6 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row() {
        Circle()
          .width(8)
          .height(8)
          .fill(phaseColor(this.phaseOf(g)))
        Text(this.phaseOf(g).length > 0 ? this.phaseOf(g) : '–')
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .margin({ left: 5 })
          .maxLines(1)
        if (this.spawnCount(g) > 0) {
          Text(tf($r('app.string.at_team_spawn_count'), this.spawnCount(g)))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(UiTokens.chipRadius)
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            .margin({ left: 8 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 4, left: 38 })
      // 生命周期徽标行（#367）：与成员行共用 WorkerLifecycleBadges；仅
      // 更新中/重试中/失败/镜像拉取失败/外部托管有信号时渲染（旧控制器正常态零节点）。
      if (workerLifecycleBadgeVisible(this.workerInfoOf(g.worker_name))) {
        Row() {
          workerLifecycleBadges({ worker: this.workerInfoOf(g.worker_name) })
        }
        .width('100%')
        .padding({ left: 38 })
        .margin({ top: 4 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 8, bottom: 8, left: 4, right: 4 })
    .borderRadius(8)
    .backgroundColor(this.selectedWorker === g.worker_name
      ? $r('app.color.card_bg') : Color.Transparent)
    .onClick((): void => {
      this.onWorker(g.worker_name);
    })
  }

  @Builder
  sectionBlock(tm: WorkerTreeTeam) {
    Column() {
      if (tm.team_name.length > 0) {
        Row() {
          // 内层 Stack 居中首字母，外层仅承载右下角状态点（同团队列表行）
          Stack({ alignContent: Alignment.BottomEnd }) {
            Stack({ alignContent: Alignment.Center }) {
              Circle()
                .width(22)
                .height(22)
                .fill($r('app.color.card_bg'))
              Text(this.teamInitial(tm))
                .width(22)
                .height(22)
                .textAlign(TextAlign.Center)
                .fontSize(10)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.text_secondary'))
            }
            .width(22)
            .height(22)
            if (this.teamPhase(tm).length > 0) {
              Circle()
                .width(7)
                .height(7)
                .fill(phaseColor(this.teamPhase(tm)))
                .border({ width: 1.5, color: $r('app.color.page_bg') })
            }
          }
          .width(24)
          .height(24)
          Text(tm.team_name)
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 6 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(tf($r('app.string.at_team_member_count'), tm.workers.length))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ top: 6, bottom: 6 })
      }
      ForEach(this.ordered(tm.workers), (g: WorkerSpawnGroup) => {
        this.workerRow(g)
      }, (g: WorkerSpawnGroup) => `topo:${tm.team_name}:${g.worker_name}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // 团队首字母/Leader 相位（插件 TeamSection 团队行头像 + 状态灯同口径）
  private teamLeader(tm: WorkerTreeTeam): WorkerSpawnGroup | null {
    for (const g of tm.workers) {
      if (g.role === 'leader') {
        return g;
      }
    }
    return tm.workers.length > 0 ? tm.workers[0] : null;
  }

  private teamInitial(tm: WorkerTreeTeam): string {
    const g: WorkerSpawnGroup | null = this.teamLeader(tm);
    const src: string = g !== null && g.worker_name.length > 0 ? g.worker_name : tm.team_name;
    return src.length > 0 ? src.slice(0, 1).toUpperCase() : '?';
  }

  private teamPhase(tm: WorkerTreeTeam): string {
    const g: WorkerSpawnGroup | null = this.teamLeader(tm);
    return g !== null ? g.phase : '';
  }

  @Builder
  managerRow(m: ManagerInfo) {
    Row() {
      Stack() {
        Circle()
          .width(30)
          .height(30)
          .fill($r('app.color.card_bg'))
        Text('M')
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_secondary'))
      }
      .width(30)
      .height(30)
      Column() {
        Text(m.name)
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row() {
          Circle()
            .width(7)
            .height(7)
            .fill(phaseColor(m.state.length > 0 ? m.state : m.phase))
          Text(m.state.length > 0 ? m.state : (m.phase.length > 0 ? m.phase : '–'))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 5 })
          Text(runtimeLabel(m.runtime))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 8 })
        }
        .margin({ top: 2 })
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 8 })
      Image($r('app.media.chevron_right'))
        .width(14)
        .height(14)
        .fillColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 8, bottom: 8, left: 4, right: 4 })
    .borderRadius(8)
    .backgroundColor(this.selectedManager === m.name
      ? $r('app.color.card_bg') : Color.Transparent)
    .onClick((): void => {
      this.onManager(m.name);
    })
  }

  @Builder
  managersBlock() {
    Column() {
      Text(t($r('app.string.at_team_section_managers')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 12, bottom: 4 })
      ForEach(this.managers, (m: ManagerInfo) => {
        this.managerRow(m)
      }, (m: ManagerInfo) => `mgr:${m.name}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: UiTokens.cardVGap })
  }

  build() {
    Column() {
      this.headerBlock()
      this.millforgeCard()
      Column() {
        if (this.sections.length === 0) {
          Text(this.emptyText)
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 20, bottom: 20 })
        } else {
          ForEach(this.sections, (tm: WorkerTreeTeam) => {
            this.sectionBlock(tm)
          }, (tm: WorkerTreeTeam) => `toposec:${tm.team_name}:${this.sectionLifecycleKey(tm)}`)
          if (this.emptyText.length > 0) {
            Text(this.emptyText)
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 12, bottom: 12 })
          }
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(UiTokens.cardPad)
      .borderRadius(UiTokens.cardRadius)
      .backgroundColor($r('app.color.card_surface'))
      .margin({ top: UiTokens.cardVGap })
      if (this.managers.length > 0) {
        this.managersBlock()
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
