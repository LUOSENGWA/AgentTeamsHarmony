/*
 * 知识库 · 远端视图（1:1 对齐插件 kb/RemoteKbView.tsx 的页面编排）：
 *   ① Agent 卡（「团队 Agent」+ 副标题 + 刷新；Agent 选择；角色/团队/容器 + 知识文件/
 *      最近更新/工作区 两行状态芯片）
 *   ② 图谱模式（SegmentedControl）+ 聚合团队（bindMenu，全部团队置顶）+ 团队知识搜索
 *      （Search 原生搜索图标，busy 指示）
 *   ③ 搜索结果卡（命中数内联 / 空态 / 限高 260 滚动）
 *   ④ 图谱卡（KbGraphCard：图谱先于文件区，插件同序）
 *   ⑤ 文件 + 预览（KbFilesPanel：宽屏 10/24 + 14/24，窄屏上下堆叠）
 * 数据层归 KnowledgePage 壳（连接/探针/30s 轮询/持久化/预览取数）；本视图只做展示与菜单构建，
 * 用户动作经回调回壳。相对旧 KnowledgeCard 的 1:1 修正
 * （旧 KnowledgeCard 及旧知识库簇已清理）。
 */
import { t, tf } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { KbAgent, KbTree, KbSearchResult, KbMergedGraph } from '../../services/AtKnowledge';
import { UiTokens } from '../../theme/UiTokens';
import { BP_2COL } from '../../theme/Breakpoints';
import { accentColor } from '../../theme/Accent';
import { menuOptions } from '../../theme/MenuMaterial';
import { kgFmtDateTime } from './KbLayout2d';
import { kbErrLine, kbStatChip } from './KbParts';
import { KbGraphCard } from './KbGraphCard';
import { KbFilesPanel } from './KbFilesPanel';
import { SegmentedControl } from '../SegmentedControl';

class KbSearchRow {
  agent: string = '';
  path: string = '';
  line: number = 0;
  snippet: string = '';
}

@Component
export struct KbRemoteView {
  @Prop isDark: boolean = false;
  @Prop probing: boolean = false;
  @Prop remoteOk: boolean = false;
  @Prop remoteReason: string = '';
  @Prop agents: KbAgent[] = [];
  @Prop selAgent: string = '';
  @Prop graphMode: string = 'agent';
  @Prop mergedTeam: string = '';
  @Prop searchQ: string = '';
  @Prop searching: boolean = false;
  @Prop searchErr: string = '';
  @Prop searchRes: KbSearchResult | null = null;
  @Prop gated: boolean = false;
  @Prop agentRuntime: string = '';
  @Prop conn: AtConnection | null = null;
  @Prop pageW: number = 0;
  @Prop merged: KbMergedGraph | null = null;
  @Prop mergedErr: string = '';
  @Prop mergedLoading: boolean = false;
  @Prop pvLoading: boolean = false;
  @Prop pvErr: string = '';
  @Prop pvTitle: string = '';
  @Prop pvPath: string = '';
  @Prop pvText: string = '';
  @Prop agentSeq: number = 0;
  @Prop bundleSeq: number = 0;
  @Prop pollSeq: number = 0;
  @Prop teamSeq: number = 0;
  onSelectAgent: (name: string) => void = (name: string): void => {};
  onGraphMode: (mode: string) => void = (mode: string): void => {};
  onMergedTeam: (team: string) => void = (team: string): void => {};
  onRefresh: () => void = (): void => {};
  onSearch: () => void = (): void => {};
  onQueryChange: (q: string) => void = (q: string): void => {};
  onOpenFile: (agent: string, path: string) => void = (): void => {};

  @State treeErr: string = '';
  // 树数据由 KbFilesPanel 自取并上报（状态芯片与分组同源）
  @State treeData: KbTree | null = null;

  private isNarrow(): boolean {
    return this.pageW > 0 && this.pageW < BP_2COL;
  }

  private selAgentObj(): KbAgent | null {
    const list: KbAgent[] = this.agents;
    const name: string = this.selAgent;
    for (const a of list) {
      if (a.name === name) {
        return a;
      }
    }
    return null;
  }

  private roleValue(a: KbAgent): string {
    if (a.kind === 'manager') {
      return t($r('app.string.at_knowledge_role_manager'));
    }
    if (a.role === 'leader') {
      return t($r('app.string.at_knowledge_role_leader'));
    }
    if (a.role === 'critic') {
      return t($r('app.string.at_knowledge_role_critic'));
    }
    return t($r('app.string.common_worker'));
  }

  private maxMtime(): number {
    let mx: number = 0;
    const tr: KbTree | null = this.treeData;
    if (tr !== null) {
      for (const f of tr.files) {
        if (f.mtime > mx) {
          mx = f.mtime;
        }
      }
    }
    return mx;
  }

  private treeCount(): number {
    return this.treeData !== null ? this.treeData.count : 0;
  }

  private treeWorkspace(): string {
    return this.treeData !== null ? this.treeData.workspace : '';
  }

  private remoteAlertDesc(): string {
    if (this.remoteReason === 'no-conn') {
      return t($r('app.string.at_knowledge_no_conn_alert'));
    }
    if (this.remoteReason === 'unauth') {
      return t($r('app.string.at_knowledge_unauth_alert'));
    }
    if (this.remoteReason === 'no-agents') {
      return t($r('app.string.at_knowledge_no_agents_alert'));
    }
    return this.remoteReason;
  }

  private agentRoleOrder(role: string): number {
    if (role === 'leader') {
      return 0;
    }
    if (role === 'worker') {
      return 1;
    }
    if (role === 'critic') {
      return 2;
    }
    return 3;
  }

  private pushAgentItem(out: MenuElement[], label: string, name: string): void {
    out.push({
      value: label,
      action: (): void => {
        this.onSelectAgent(name);
      }
    });
  }

  private agentMenuItems(): MenuElement[] {
    const out: MenuElement[] = [];
    for (const a of this.agents) {
      if (a.kind === 'manager') {
        this.pushAgentItem(out, `Manager · ${a.name}`, a.name);
      }
    }
    const teamOrder: string[] = [];
    const teamMembers: Map<string, KbAgent[]> = new Map<string, KbAgent[]>();
    const noTeam: KbAgent[] = [];
    for (const a of this.agents) {
      if (a.kind === 'manager') {
        continue;
      }
      if (a.team !== '') {
        if (!teamMembers.has(a.team)) {
          teamMembers.set(a.team, []);
          teamOrder.push(a.team);
        }
        const arr: KbAgent[] | undefined = teamMembers.get(a.team);
        if (arr !== undefined) {
          arr.push(a);
        }
      } else {
        noTeam.push(a);
      }
    }
    teamOrder.sort((x: string, y: string): number => x.localeCompare(y));
    for (const team of teamOrder) {
      const arr: KbAgent[] | undefined = teamMembers.get(team);
      if (arr === undefined) {
        continue;
      }
      arr.sort((x: KbAgent, y: KbAgent): number =>
        this.agentRoleOrder(x.role) - this.agentRoleOrder(y.role) || x.name.localeCompare(y.name));
      out.push({
        value: `— ${team} —`,
        enabled: false,
        action: (): void => {}
      });
      for (const a of arr) {
        const crown: string = a.role === 'leader' ? t($r('app.string.at_knowledge_leader_crown')) : '';
        this.pushAgentItem(out, `    ${crown}${a.name}`, a.name);
      }
    }
    noTeam.sort((x: KbAgent, y: KbAgent): number =>
      this.agentRoleOrder(x.role) - this.agentRoleOrder(y.role) || x.name.localeCompare(y.name));
    if (noTeam.length > 0) {
      out.push({
        value: `— ${t($r('app.string.at_knowledge_ungrouped'))} —`,
        enabled: false,
        action: (): void => {}
      });
      for (const a of noTeam) {
        const crown: string = a.role === 'leader' ? t($r('app.string.at_knowledge_leader_crown')) : '';
        this.pushAgentItem(out, `    ${crown}${a.name}`, a.name);
      }
    }
    return out;
  }

  private mergedTeams(): string[] {
    const out: string[] = [];
    for (const a of this.agents) {
      if (a.team !== '' && out.indexOf(a.team) < 0) {
        out.push(a.team);
      }
    }
    out.sort((x: string, y: string): number => x.localeCompare(y));
    return out;
  }

  private mergedTeamItems(): MenuElement[] {
    const out: MenuElement[] = [];
    out.push({
      value: t($r('app.string.at_knowledge_all_teams')),
      action: (): void => {
        this.onMergedTeam('');
      }
    });
    for (const tm of this.mergedTeams()) {
      out.push({
        value: tm,
        action: (): void => {
          this.onMergedTeam(tm);
        }
      });
    }
    return out;
  }

  private searchCount(): number {
    return this.searchRes !== null ? this.searchRes.count : 0;
  }

  private hasSel(): boolean {
    return this.selAgentObj() !== null;
  }

  private selRoleValue(): string {
    const a: KbAgent | null = this.selAgentObj();
    return a === null ? '' : this.roleValue(a);
  }

  private selTeamValue(): string {
    const a: KbAgent | null = this.selAgentObj();
    return a === null ? '' : a.team;
  }

  private selState(): string {
    const a: KbAgent | null = this.selAgentObj();
    if (a === null || a.state === '') {
      return '—';
    }
    return a.state;
  }

  private selRunning(): boolean {
    const a: KbAgent | null = this.selAgentObj();
    return a !== null && a.state === 'running';
  }

  private searchRows(): KbSearchRow[] {
    const out: KbSearchRow[] = [];
    if (this.searchRes !== null) {
      for (const m of this.searchRes.matches) {
        const row: KbSearchRow = new KbSearchRow();
        row.agent = m.agent;
        row.path = m.path;
        row.line = m.line;
        row.snippet = m.snippet;
        out.push(row);
      }
    }
    return out;
  }

  build() {
    Column({ space: 12 }) {
      if (!this.remoteOk) {
        this.downgradeCard()
      } else {
        this.agentCard()
        this.modeSearchRow()
        if (this.searchRes !== null) {
          this.searchCard()
        }
        if (this.searchErr !== '') {
          kbErrLine(this.searchErr)
        }
        KbGraphCard({
          conn: this.conn,
          selAgent: this.selAgent,
          graphMode: this.graphMode,
          mergedTeam: this.mergedTeam,
          isDark: this.isDark,
          gated: this.gated,
          pageW: this.pageW,
          merged: this.merged,
          mergedErr: this.mergedErr,
          mergedLoading: this.mergedLoading,
          agentSeq: this.agentSeq,
          bundleSeq: this.bundleSeq,
          pollSeq: this.pollSeq,
          teamSeq: this.teamSeq,
          onOpenFile: (agent: string, path: string): void => {
            this.onOpenFile(agent, path);
          }
        })
        if (this.treeErr !== '') {
          kbErrLine(this.treeErr)
        }
        KbFilesPanel({
          conn: this.conn,
          selAgent: this.selAgent,
          isDark: this.isDark,
          pageW: this.pageW,
          gated: this.gated,
          agentRuntime: this.agentRuntime,
          pvLoading: this.pvLoading,
          pvErr: this.pvErr,
          pvTitle: this.pvTitle,
          pvPath: this.pvPath,
          pvText: this.pvText,
          agentSeq: this.agentSeq,
          bundleSeq: this.bundleSeq,
          pollSeq: this.pollSeq,
          onOpenFile: (agent: string, path: string): void => {
            this.onOpenFile(agent, path);
          },
          onTreeChange: (tr: KbTree | null): void => {
            this.treeData = tr;
            this.treeErr = '';
          },
          onTreeErr: (msg: string): void => {
            this.treeErr = msg;
          }
        })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  downgradeCard() {
    Column() {
      Text(t($r('app.string.at_knowledge_downgrade_alert')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
      Text(this.probing ? t($r('app.string.at_knowledge_probing')) : this.remoteAlertDesc())
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .margin({ top: 4 })
        .maxLines(4)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.warning_bg'))
  }

  @Builder
  agentCard() {
    Column() {
      Row() {
        Text(t($r('app.string.at_knowledge_agent_card_title')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
        Text(t($r('app.string.at_knowledge_agent_card_sub')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 8 })
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row() {
            Image($r('app.media.refresh_cw'))
              .width(12)
              .height(12)
              .fillColor($r('app.color.text_secondary'))
            Text(t($r('app.string.common_refresh')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: 4 })
          }
          .alignItems(VerticalAlign.Center)
        }
        .height(28)
        .padding({ left: 10, right: 10 })
        .borderRadius(14)
        .backgroundColor($r('app.color.card_bg'))
        .margin({ left: 8 })
        .onClick((): void => {
          this.onRefresh();
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      // Agent 选择（原生无分组 Select：bindMenu 组头 + 成员缩进）
      Row() {
        Text(this.selAgent !== '' ? this.selAgent : t($r('app.string.at_knowledge_select_agent')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(this.selAgent !== '' ? $r('app.color.text_primary_strong') : $r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 180 })
        Image($r('app.media.chevron_down'))
          .width(12)
          .height(12)
          .fillColor($r('app.color.text_tertiary'))
          .margin({ left: 4 })
      }
      .height(32)
      .constraintSize({ minWidth: 240 })
      .padding({ left: 12, right: 8 })
      .borderRadius(16)
      .backgroundColor($r('app.color.card_bg'))
      .alignItems(VerticalAlign.Center)
      .margin({ top: 10 })
      .bindMenu(this.agentMenuItems(), menuOptions())
      // 状态芯片行 1：角色 / 团队 / 容器
      Flex({ wrap: FlexWrap.Wrap, direction: FlexDirection.Row }) {
        if (this.hasSel()) {
          kbStatChip(t($r('app.string.at_knowledge_chip_role')), this.selRoleValue(), true)
          if (this.selTeamValue() !== '') {
            kbStatChip(t($r('app.string.at_knowledge_chip_team')), this.selTeamValue(), true)
          }
          kbStatChip(t($r('app.string.at_knowledge_chip_container')), this.selState(), this.selRunning())
        }
      }
      .width('100%')
      .margin({ top: 10 })
      // 状态芯片行 2：知识文件 / 最近更新（mtime>0 才显示）/ 工作区：code
      Flex({ wrap: FlexWrap.Wrap, direction: FlexDirection.Row, alignItems: ItemAlign.Center }) {
        if (this.hasSel()) {
          kbStatChip(t($r('app.string.at_knowledge_chip_files')), `${this.treeCount()}`, true)
          if (this.maxMtime() > 0) {
            kbStatChip(t($r('app.string.at_knowledge_chip_updated')),
              kgFmtDateTime(this.maxMtime() * 1000), true)
          }
          if (this.treeWorkspace() !== '') {
            Row() {
              Text(`${t($r('app.string.at_knowledge_chip_workspace'))}：`)
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_tertiary'))
              Text(this.treeWorkspace())
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .constraintSize({ maxWidth: 220 })
                .backgroundColor($r('app.color.card_bg'))
                .borderRadius(4)
                .padding({ left: 4, right: 4 })
                .margin({ left: 4 })
            }
            .alignItems(VerticalAlign.Center)
            .margin({ right: 12, bottom: 6 })
          }
        }
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
  }

  @Builder
  modeSearchRow() {
    if (this.isNarrow()) {
      Column() {
        Row() {
          this.modeSwitch(220)
          if (this.graphMode === 'merged' && this.mergedTeams().length > 0) {
            this.teamTrigger()
          }
        }
        .width('100%')
        Row() {
          this.searchField('100%')
        }
        .width('100%')
        .margin({ top: 8 })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    } else {
      Row() {
        this.modeSwitch(240)
        if (this.graphMode === 'merged' && this.mergedTeams().length > 0) {
          this.teamTrigger()
        }
        Blank()
        this.searchField(280)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
  }

  @Builder
  modeSwitch(w: number) {
    Row() {
      SegmentedControl({
        labels: [$r('app.string.at_knowledge_graph_agent'), $r('app.string.at_knowledge_graph_merged')],
        selectedIndex: this.graphMode === 'agent' ? 0 : 1,
        segHeight: 26,
        onChange: (index: number): void => {
          this.onGraphMode(index === 0 ? 'agent' : 'merged');
        }
      })
    }
    .width(w)
  }

  @Builder
  teamTrigger() {
    Row() {
      Text(this.mergedTeam !== '' ? this.mergedTeam : t($r('app.string.at_knowledge_all_teams')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ maxWidth: 120 })
      Image($r('app.media.chevron_down'))
        .width(12)
        .height(12)
        .fillColor($r('app.color.text_tertiary'))
        .margin({ left: 4 })
    }
    .height(28)
    .padding({ left: 10, right: 8 })
    .borderRadius(14)
    .backgroundColor($r('app.color.card_bg'))
    .alignItems(VerticalAlign.Center)
    .margin({ left: 8 })
    .bindMenu(this.mergedTeamItems(), menuOptions())
  }

  @Builder
  searchField(w: Length) {
    Row() {
      Search({ value: this.searchQ, placeholder: t($r('app.string.at_knowledge_search_ph')) })
        .layoutWeight(1)
        .height(36)
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(10)
        .placeholderColor($r('app.color.text_tertiary'))
        .placeholderFont({ size: UiTokens.fsSecondary })
        .textFont({ size: UiTokens.fsSecondary })
        .searchButton(t($r('app.string.at_knowledge_search_btn')),
          { fontSize: UiTokens.fsChip, fontColor: $r('app.color.text_secondary') })
        .onChange((v: string): void => {
          this.onQueryChange(v);
        })
        .onSubmit((v: string): void => {
          this.onQueryChange(v);
          this.onSearch();
        })
      if (this.searching) {
        LoadingProgress()
          .width(16)
          .height(16)
          .color(accentColor(this.isDark))
          .margin({ left: 8 })
      }
    }
    .width(w)
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  searchCard() {
    Column() {
      Row() {
        Text(t($r('app.string.at_knowledge_search_title')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
        if (this.searchCount() > 0) {
          Text(tf($r('app.string.at_knowledge_search_count'), `${this.searchCount()}`))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.searchRes !== null && this.searchRes.matches.length === 0) {
        Text(t($r('app.string.at_knowledge_search_empty')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 8 })
      } else if (this.searchRes !== null) {
        List({ space: 6 }) {
          ForEach(this.searchRows(), (m: KbSearchRow): void => {
            ListItem() {
              Row() {
                Text(m.agent)
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.status_warning'))
                  .backgroundColor($r('app.color.warning_bg'))
                  .borderRadius(UiTokens.chipRadius)
                  .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                  .maxLines(1)
                  .constraintSize({ maxWidth: 110 })
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(`${m.path}:${m.line}`)
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.text_secondary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .constraintSize({ maxWidth: 200 })
                  .margin({ left: 8 })
                Text(m.snippet)
                  .fontSize(UiTokens.fsCaption)
                  .fontColor($r('app.color.text_primary_strong'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                  .margin({ left: 8 })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .padding({ left: 8, right: 8, top: 6, bottom: 6 })
              .borderRadius(UiTokens.chipRadius)
              .backgroundColor($r('app.color.card_bg'))
              .onClick((): void => {
                this.onOpenFile(m.agent, m.path);
              })
            }
          }, (m: KbSearchRow): string => `${m.agent}#${m.path}#${m.line}`)
        }
        .width('100%')
        .constraintSize({ maxHeight: 260 })
        .scrollBar(BarState.Auto)
        .margin({ top: 8 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
  }
}
