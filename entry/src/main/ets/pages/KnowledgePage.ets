/*
 * 知识库（工作台 → 知识库）—— 薄壳（拆分）：
 *   域1 连接 / 生命周期 / 轮询（reload / 30s 静默轮询 / probe）
 *   域2 远端取数（probe / loadMerged / runSearch / openRemoteFile + 文件预览态）
 *   域5 布局骨架（HdsNavDestination + Scroll + titleBar）
 * 全部 UI（Agent 卡 / 图谱 / 跨 Worker 搜索 / 文件面板 + 预览）在 components/kb
 *   （KbRemoteView → KbGraphCard / KbFilesPanel / KbParts / KbLayout2d / KbGraphPanel）。
 * 4-seq 触发协议（子件不 watch selAgent）：
 *   agentSeq 选 Agent → 卡+面板清派生态 + 非静默取数
 *   bundleSeq loadRemote 成功 → gated 检查 + 非静默取数
 *   pollSeq  30s 静默 → 静默取数（无 gated 检查，原口径）
 *   teamSeq  选聚合团队 → 卡重置节点聚焦（视图保至新数据，原口径）
 * 降级口径：远端 401 / 无 Agent → 整页错误说明（独立端不接宿主控制台，无本机视图）。
 * 轮询：30s 静默（页面在屏期间）；重新检测 / 进页 / 连接变化一律 force 重取。
 * loadMerged 留壳：silentPoll 退避依赖其 await 结果（mergedErr/mergedLast 判新失败）。
 */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { AtPoller } from '../services/AtPoller';
import { t, tf } from '../services/I18n';
import { AtConnection, connLabel, loadConnectionSafe } from '../services/ConnectionStore';
import { storageAcctOf } from '../services/AccountScope';
import { describeAtError } from '../services/ConnectionService';
import {
  KbAgent, KbFileContent, KbSearchResult, KbMergedGraph,
  fetchKbAgents, fetchKbFile, fetchKbSearch, fetchKbGraphMerged,
  KbPersistState, loadKbState, saveKbState
} from '../services/AtKnowledge';
import { SwrBlob, swrKey, mergeById, pruneById } from '../services/local/AtSwr';
import { objOf, strOf } from '../services/JsonUtil';
import { kgLastSegment } from '../components/kb/KbLayout2d';
import { KbRemoteView } from '../components/kb/KbRemoteView';
import { showToast } from '../components/PromptUtil';
import { hostContext } from '../services/HostContext';

const POLL_MS: number = 30000;
const MERGED_THROTTLE_MS: number = 30000;
const PREVIEW_MAX_CHARS: number = 100000;

@Builder
export function KnowledgePageBuilder(_name: string, param: Object) {
  KnowledgePage({ params: param })
}

@Component
export struct KnowledgePage {
  params: Object = new Object();
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  // ---- 连接 / 生命周期 ----
  @State conn: AtConnection | null = null; // @State：子件经 @Prop 接收更新（原为 private）
  private disposed: boolean = false;
  private poller: AtPoller | null = null;
  private swr: SwrBlob = new SwrBlob();
  private storeListener: Callback<emitter.EventData> = (): void => {
    void this.reload();
  };
  private themeListener: ThemeListener | null = null;

  // ---- 探测（/kb/agents 挂载探针） ----
  @State probing: boolean = false;
  @State remoteOk: boolean = false;
  @State remoteReason: string = ''; // 'unauth' | 'no-agents' | 'no-conn' | 原始错误
  @State kbRefreshing: boolean = false;   // 下拉刷新（Refresh $$ 双向绑定）

  // ---- 远端数据（树/图视图态在卡；此处只数据 + 加载标志） ----
  @State agents: KbAgent[] = [];
  @State selAgent: string = '';
  @State graphMode: string = 'agent'; // 'agent' | 'merged'
  @State mergedTeam: string = '';
  @State merged: KbMergedGraph | null = null;
  @State mergedErr: string = '';
  @State mergedLoading: boolean = false; // 聚合图加载（silentPoll 退避依赖；卡 graphLoadingState = Agent 模式）
  private mergedGen: number = 0;
  private mergedLast: number = 0;
  @State searchQ: string = '';
  @State searching: boolean = false;
  @State searchErr: string = '';
  @State searchRes: KbSearchResult | null = null;

  // ---- 4-seq 触发协议（子件不 watch selAgent） ----
  @State agentSeq: number = 0; // 选 Agent：卡+面板清派生态 + 非静默取数
  @State bundleSeq: number = 0; // loadRemote：gated 检查 + 非静默取数
  @State pollSeq: number = 0; // 30s 静默：静默取数（无 gated 检查）
  @State teamSeq: number = 0; // 选聚合团队：卡重置节点聚焦

  // ---- 预览 ----
  @State pvLoading: boolean = false;
  @State pvErr: string = '';
  @State pvTitle: string = '';
  @State pvPath: string = '';
  @State pvText: string = '';
  private pvSeq: number = 0;

  // ---- 选择态记忆（#23：读回后参与默认选择，用户选择时同步） ----
  private memAgent: string = '';
  private memTeam: string = '';
  private memMode: string = '';
  private kbStateReady: Promise<void> = Promise.resolve();

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
  };

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const rec: Record<string, Object> = this.params as Record<string, Object>;
    const st: Object | undefined = rec['stack'];
    this.stack = (st === undefined || st === null) ? null : st as NavPathStack;
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx).then((): void => {
      this.theme = ThemeManager.get().snapshot();
    });
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.theme = snap;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    // 选择态持久化读回（probe 内 await，保证默认 Agent 采用记忆→leader→首个次序）
    this.kbStateReady = this.loadKbStateMem(ctx);
    void this.reload();
  }

  /** 读回选择态（#23；失败按空态） */
  private async loadKbStateMem(ctx: common.Context): Promise<void> {
    try {
      const st: KbPersistState = await loadKbState(ctx);
      this.memAgent = st.agent;
      this.memTeam = st.mergedTeam;
      this.memMode = st.graphMode;
    } catch (e) {
      // 读失败按空态
    }
  }

  /** 持久化选择态（#23；上下文异常静默） */
  private saveKbStateNow(): void {
    try {
      const ctx: common.Context = hostContext(this.getUIContext()) as common.Context;
      saveKbState(ctx, this.selAgent, this.mergedTeam, this.graphMode);
    } catch (e) {
      // 静默
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.stopPolling();
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private errText(c: AtConnection | null, e: Error): string {
    if (c === null) {
      return String(e);
    }
    return describeAtError(connLabel(c), e instanceof Error ? e : new Error(String(e)));
  }

  // ---------- 连接 / 轮询 ----------

  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    this.stopPolling();
    await this.enterPage();
    this.startPolling();
  }

  private startPolling(): void {
    this.stopPolling();
    this.poller = new AtPoller((): Promise<boolean> => {
      return this.silentPoll();
    }, POLL_MS);
    this.poller.start();
  }

  private stopPolling(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  // ---------- 探测 ----------

  private async enterPage(): Promise<void> {
    await this.probe();
    if (this.remoteOk) {
      await this.loadRemote();
    }
    // 探针失败（401 / 无 Agent / 未连接）：整页错误说明（remoteReason 已置）
  }

  private async probe(): Promise<void> {
    // 等选择态读回完成，默认 Agent 才按 记忆→leader→首个 取值
    await this.kbStateReady;
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.remoteOk = false;
      this.remoteReason = 'no-conn';
      this.probing = false;
      return;
    }
    this.probing = true;
    const acct: string = storageAcctOf(c);
    const dk: string = swrKey(['kb', acct]);
    // SWR seed：agents 空先出本地缓存（再入页选择器秒出）
    if (this.agents.length === 0) {
      const e = await this.swr.load('kb', acct, 'agents');
      if (e !== null) {
        const got: KbAgent[] = this.agentsFromJson(e.s);
        if (got.length > 0) {
          this.agents = got;
        }
      }
    }
    // 去重：本账号 kb agents 已有在途 probe → 跳过
    if (!this.swr.beginDedupe(dk)) {
      this.probing = false;
      return;
    }
    try {
      const r = await fetchKbAgents(c);
      if (this.disposed) {
        return;
      }
      this.agents = this.mergeAgents(r.agents);
      this.remoteOk = !r.unauth && r.agents.length > 0;
      // Web probe 同口径：失败 = 透出原始错误（不吞成 no-agents）
      this.remoteReason = r.unauth
        ? 'unauth'
        : (r.agents.length > 0 ? '' : (r.error.length > 0 ? r.error : 'no-agents'));
      // 默认 Agent（#3/#23，Web 同次序）：仍有效的当前选择 → 记忆 → leader → 首个
      if (this.selAgent !== '' && this.agentExists(this.selAgent)) {
        // 保留现有选择
      } else {
        this.selAgent = this.pickRemoteAgent();
      }
      this.syncMergedTeamOf();
      if (this.memTeam !== '' && this.mergedTeams().indexOf(this.memTeam) >= 0) {
        this.mergedTeam = this.memTeam;
      }
      if (this.memMode !== '') {
        this.graphMode = this.memMode;
      }
      this.memAgent = this.selAgent;
      this.memTeam = this.mergedTeam;
      this.memMode = this.graphMode;
      this.saveKbStateNow();
      // SWR commit：权威全量落 kv（mergeById/pruneById 增量+减量已在 mergeAgents）
      void this.swr.save('kb', acct, 'agents', JSON.stringify(r.agents));
      this.swr.resetBackoff(dk);
    } catch (e) {
      if (!this.disposed) {
        this.remoteOk = false;
        this.remoteReason = this.errText(c, e as Error);
      }
    } finally {
      this.swr.endDedupe(dk);
    }
    if (!this.disposed) {
      this.probing = false;
    }
  }

  // agents 权威全量：mergeById 增量（保序原位更新 / 追加）+ pruneById 减量（移除服务端已删项）
  private mergeAgents(next: KbAgent[]): KbAgent[] {
    const idOf = (a: KbAgent): string => a.name;
    const merged: KbAgent[] = mergeById(this.agents, next, idOf);
    const present: string[] = [];
    for (const a of next) {
      present.push(a.name);
    }
    return pruneById(merged, present, idOf);
  }

  // agents JSON → KbAgent[]（JsonUtil 口径，对齐 AtKnowledge.parseKbAgent；缺省/解析失败 = []）
  private agentsFromJson(s: string): KbAgent[] {
    const out: KbAgent[] = [];
    try {
      const arr: Object = JSON.parse(s) as Object;
      if (!Array.isArray(arr)) {
        return out;
      }
      for (const it of arr as Object[]) {
        const rec: Record<string, Object> | null = objOf(it);
        if (rec === null) {
          continue;
        }
        const a: KbAgent = new KbAgent();
        a.name = strOf(rec, 'name', '');
        a.state = strOf(rec, 'state', '');
        a.kind = strOf(rec, 'kind', 'worker');
        a.team = strOf(rec, 'team', '');
        a.role = strOf(rec, 'role', '');
        a.runtime = strOf(rec, 'runtime', '');
        if (a.name.length === 0) {
          continue;
        }
        out.push(a);
      }
    } catch (e) {
      return [];
    }
    return out;
  }

  private agentExists(name: string): boolean {
    const list: KbAgent[] = this.agents;
    for (const a of list) {
      if (a.name === name) {
        return true;
      }
    }
    return false;
  }

  /** 默认 Agent（#3，Web 次序）：记忆 → leader → 首个 */
  private pickRemoteAgent(): string {
    const list: KbAgent[] = this.agents;
    if (this.memAgent !== '') {
      for (const a of list) {
        if (a.name === this.memAgent) {
          return a.name;
        }
      }
    }
    for (const a of list) {
      if (a.role === 'leader') {
        return a.name;
      }
    }
    return list.length > 0 ? list[0].name : '';
  }

  /** 聚合团队跟随当前 Agent 的 home team（Web effect 同次序：记忆团队仍在列表则保留） */
  private syncMergedTeamOf(): void {
    if (this.mergedTeam !== '' && this.mergedTeams().indexOf(this.mergedTeam) >= 0) {
      return;
    }
    const a: KbAgent | null = this.selAgentObj();
    this.mergedTeam = a === null ? '' : a.team;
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

  // ---------- 远端取数 ----------

  private async loadRemote(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || !this.remoteOk) {
      return;
    }
    await this.probe();
    if (!this.remoteOk) {
      return;
    }
    if (this.selAgent !== '') {
      this.bundleSeq = this.bundleSeq + 1;
    }
    if (this.graphMode === 'merged') {
      void this.loadMerged(false);
    }
  }

  // 聚合团队：取 agents 里 team 相同的 worker（Manager 不参与检索口径，防全集群）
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

  private mergedCsv(): string {
    const team: string = this.mergedTeam;
    if (team === '') {
      // 全部团队 → csv 空，后端默认全集群（上限 8）（#6）
      return '';
    }
    const out: string[] = [];
    const list: KbAgent[] = this.agents;
    for (const a of list) {
      if (a.kind === 'worker' && a.team === team) {
        out.push(a.name);
      }
    }
    return out.join(',');
  }

  private async loadMerged(silent: boolean): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || !this.remoteOk || this.graphMode !== 'merged') {
      return;
    }
    // mergedTeam 空 = 全部团队（csv 空，后端默认上限 8）（#6）
    const csv: string = this.mergedCsv();
    if (silent && this.mergedLast > 0 && Date.now() - this.mergedLast < MERGED_THROTTLE_MS) {
      return;
    }
    if (!silent) {
      this.mergedLoading = true;
    }
    const gen: number = this.mergedGen + 1;
    this.mergedGen = gen;
    try {
      const g: KbMergedGraph = await fetchKbGraphMerged(c, csv);
      if (this.disposed || gen !== this.mergedGen || this.graphMode !== 'merged') {
        return;
      }
      this.merged = g;
      this.mergedErr = '';
      this.mergedLast = Date.now();
      this.mergedLoading = false;
    } catch (e) {
      if (this.disposed || gen !== this.mergedGen) {
        return;
      }
      this.merged = null;
      this.mergedErr = this.errText(c, e as Error);
      this.mergedLoading = false;
      if (!silent) {
        this.toast(this.mergedErr);
      }
    }
  }

  private async runSearch(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const q: string = this.searchQ.trim();
    if (c === null || q === '' || !this.remoteOk) {
      return;
    }
    this.searching = true;
    this.searchErr = '';
    try {
      const r: KbSearchResult = await fetchKbSearch(c, q, '');
      if (this.disposed) {
        return;
      }
      this.searchRes = r;
    } catch (e) {
      if (!this.disposed) {
        this.searchRes = null;
        this.searchErr = this.errText(c, e as Error);
      }
    }
    if (!this.disposed) {
      this.searching = false;
    }
  }

  private async openRemoteFile(agent: string, path: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || path === '') {
      return;
    }
    const seq: number = this.pvSeq + 1;
    this.pvSeq = seq;
    this.pvLoading = true;
    this.pvErr = '';
    this.pvTitle = kgLastSegment(path);
    this.pvPath = path;
    try {
      const fc: KbFileContent = await fetchKbFile(c, agent, path);
      if (seq !== this.pvSeq || this.disposed) {
        return;
      }
      this.pvText = fc.content.length > PREVIEW_MAX_CHARS ? fc.content.substring(0, PREVIEW_MAX_CHARS) : fc.content;
    } catch (e) {
      if (seq !== this.pvSeq || this.disposed) {
        return;
      }
      this.pvText = '';
      this.pvErr = tf($r('app.string.at_knowledge_file_open_fail'), this.errText(c, e as Error));
    }
    if (!this.disposed) {
      this.pvLoading = false;
    }
  }

  // ---------- 30s 静默轮询 ----------

  // 返回值喂 AtPoller 退避：守卫跳过 true；探针/合并图拉取失败 false（保旧数据）
  private async silentPoll(): Promise<boolean> {
    if (this.disposed) {
      return true;
    }
    const c: AtConnection | null = this.conn;
    if (c === null || !this.remoteOk) {
      return true;
    }
    let ok: boolean = true;
    if (this.selAgent !== '') {
      try {
        await this.probe();
      } catch (e) {
        ok = false;
      }
      if (this.remoteOk && this.selAgent !== '') {
        this.pollSeq = this.pollSeq + 1;
      } else {
        ok = false; // 探针失败（remoteOk 翻转）
      }
    }
    if (this.remoteOk && this.graphMode === 'merged') {
      const last: number = this.mergedLast;
      await this.loadMerged(true);
      if (this.mergedErr.length > 0 && this.mergedLast === last) {
        ok = false; // 本拍合并图拉取失败（新失败；上次快照不计）
      }
    }
    return ok;
  }

  // ---------- 用户动作 ----------

  private isGated(): boolean {
    const a: KbAgent | null = this.selAgentObj();
    if (a === null) {
      return false;
    }
    return a.runtime !== '' && a.runtime.toLowerCase() !== 'qwenpaw';
  }

  // 选中 Agent：重置全部派生视图态（卡/面板经 agentSeq 清）+ 持久化 + 重新取数
  private selectAgentAction(name: string): void {
    if (this.selAgent === name) {
      return;
    }
    this.selAgent = name;
    this.memAgent = name;
    this.merged = null;
    this.mergedErr = '';
    this.searchRes = null;
    this.pvText = '';
    this.pvTitle = '';
    this.pvPath = '';
    this.pvErr = '';
    this.agentSeq = this.agentSeq + 1;
    this.syncMergedTeamOf();
    this.saveKbStateNow();
    if (this.graphMode === 'merged') {
      void this.loadMerged(false);
    }
  }

  // 选中聚合团队（原无同值守卫）
  private selectMergedTeamAction(team: string): void {
    this.mergedTeam = team;
    this.memTeam = team;
    this.merged = null;
    this.mergedErr = '';
    this.teamSeq = this.teamSeq + 1;
    this.saveKbStateNow();
    void this.loadMerged(false);
  }

  // 图谱模式切换（节点聚焦重置由卡 onGraphMode watch 承担）
  private graphModeAction(mode: string): void {
    if (this.graphMode === mode) {
      return;
    }
    this.graphMode = mode;
    this.memMode = mode;
    this.saveKbStateNow();
    if (mode === 'merged') {
      void this.loadMerged(false);
    }
  }

  /** 当前 Agent 运行时（gated 空态文案用） */
  private selAgentRuntime(): string {
    const a: KbAgent | null = this.selAgentObj();
    return a === null ? '' : a.runtime;
  }

  @Builder
  customTitleBar() {
    Row() {
      Text(t($r('app.string.at_knowledge_title')))
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(56)
    // 平台返回箭头测量右缘 72vp，留 8vp 间距 → 标题左让 80vp 不重叠（返回按钮由 HDS 托管，不自绘）
    .padding({ left: 80, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  build() {
    HdsNavDestination() {
      Row() {
        Column() {
          Refresh({ refreshing: $$this.kbRefreshing }) {
            Scroll() {
              Column() {
                // 真沉浸：占位=标题栏带（栏浮动在内容之上），滚动时卡片钻到栏下由平台 GRADIENT_BLUR 呈现
                Column()
                  .width('100%')
                  .height(UiTokens.secondaryTopInset)
                KbRemoteView({
                  isDark: this.isDark,
                  probing: this.probing,
                  remoteOk: this.remoteOk,
                  remoteReason: this.remoteReason,
                  agents: this.agents,
                  selAgent: this.selAgent,
                  graphMode: this.graphMode,
                  mergedTeam: this.mergedTeam,
                  searchQ: this.searchQ,
                  searching: this.searching,
                  searchErr: this.searchErr,
                  searchRes: this.searchRes,
                  gated: this.isGated(),
                  agentRuntime: this.selAgentRuntime(),
                  conn: this.conn,
                  pageW: this.pageW,
                  merged: this.merged,
                  mergedErr: this.mergedErr,
                  mergedLoading: this.mergedLoading,
                  pvLoading: this.pvLoading,
                  pvErr: this.pvErr,
                  pvTitle: this.pvTitle,
                  pvPath: this.pvPath,
                  pvText: this.pvText,
                  agentSeq: this.agentSeq,
                  bundleSeq: this.bundleSeq,
                  pollSeq: this.pollSeq,
                  teamSeq: this.teamSeq,
                  onSelectAgent: (name: string): void => {
                    this.selectAgentAction(name);
                  },
                  onGraphMode: (mode: string): void => {
                    this.graphModeAction(mode);
                  },
                  onMergedTeam: (team: string): void => {
                    this.selectMergedTeamAction(team);
                  },
                  onRefresh: (): void => {
                    void this.loadRemote();
                  },
                  onSearch: (): void => {
                    void this.runSearch();
                  },
                  onQueryChange: (q: string): void => {
                    this.searchQ = q;
                  },
                  onOpenFile: (agent: string, path: string): void => {
                    void this.openRemoteFile(agent, path);
                  }
                })
              }
              .width('100%')
              .padding({
                left: UiTokens.pageHMargin,
                right: UiTokens.pageHMargin,
                bottom: UiTokens.secondaryEndInset
              })
            }
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Auto)
            .align(Alignment.Top)
            .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
          }
          .width('100%')
          .height('100%')
          .onRefreshing((): void => {
            void this.reload().then((): void => {
              this.kbRefreshing = false;
            }).catch((): void => {
              this.kbRefreshing = false;
            });
          })
        }
        .width(wideClampW(this.pageW))
        .height('100%')
        .backgroundColor($r('app.color.page_bg'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.page_bg'))
      .onAreaChange(this.onPageArea)
    }
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .customTransition((op: NavigationOperation, isEnter: boolean)
      : Array<NavDestinationTransition> | undefined => slideCoverTransition(op, isEnter,
        (v: string): void => { this.pageX = v; }))
    .translate({ x: this.pageX })
    .onBackPressed((): boolean => popSelfOnBack(this.stack))
    .titleBar({
      style: {
        // enableScrollEffect=false：只生效 originalStyle（滚动不插值变色）；GRADIENT_BLUR 直接生效模糊，
        // 内容滚过标题栏时被栏底模糊 + 主题色罩住（沉浸光感）
        scrollEffectOpts: {
          enableScrollEffect: false,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        blurStrategy: BlurStrategy.ENABLE,
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            // 蒙层外扩必须落在生效态（enableScrollEffect=false → 只有 originalStyle 生效），
            // 否则平台默认外扩 32 会在栏底留中性灰带
            maskExtraHeight: 0.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        },
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.ADAPTIVE,
          materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
        },
        scrollEffectStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        },
      },
      content: {
        // 背景与模糊交给平台（沉浸 blur）；这里只接管标题文字（字色不显式指定：ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），返回箭头由 HDS 托管
        stackBuilder: (): void => {
          this.customTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
