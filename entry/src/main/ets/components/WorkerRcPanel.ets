/*
 * WorkerRcPanel.ets —— per-Worker 运行配置（runtime-config）折叠
 * 面板薄壳：壳持全部 @State + 数据流（load/save/refreshConnection/
 * loop CRUD + 参袋工厂），六个 tab 主体与 chrome 拆至 worker-rc/
 * 顶层单参 @Builder 组件：RcChrome（头行 / save 提示 / gate '400'
 * 占位 / 页签文字）、RcCfgRows（字段行共用控件）、RcBasicTab（basic
 * + retry）、RcRateTab、RcCtxTab、RcMemTab、RcLoopTmpl（模板区 +
 * 显示辅助访问器）、RcLoopGates（gate 卡族）、RcLoopModes（loop
 * 主体）、RcLoopOps（loop CRUD 网络操作，依赖袋 RcLoopOpsCtx）。
 * export 符号不变：export struct WorkerRcPanel（父组件 import
 * 面不动）。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { immersiveControl } from '../theme/Immersive';
import { UiTokens } from '../theme/UiTokens';
import { t } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { httpStatusOf } from '../services/AtTeam';
import {
  WorkerRcLoad, RcDraft, RcDiffResult, DoomStageV,
  WorkerLoopModeInfo, WorkerLoopCustomMode,
  fetchWorkerRuntimeConfig, updateWorkerRuntimeConfig, buildRcDiff
} from '../services/WorkerRc';
import {
  rcCollapsedHeader, RcCollapsedHeaderParam,
  rcExpandedHeader, RcExpandedHeaderParam,
  rcActionButtons, RcActionButtonsParam,
  rcMsgLine, RcMsgLineParam,
  rcGatePlaceholder, RcGatePlaceholderParam, rcGate404
} from './worker-rc/RcChrome';
import { DialogFrame } from './DialogFrame';
import { RcTabItem, RcTabStrip } from './worker-rc/RcTabStrip';
import {
  rcBasicTab, RcBasicParam, rcRetryTab, RcRetryParam
} from './worker-rc/RcBasicTab';
import { rcRateTab, RcRateParam } from './worker-rc/RcRateTab';
import { rcCtxTab, RcCtxParam, rcCtxBackendOptions } from './worker-rc/RcCtxTab';
import { rcMemTab, RcMemParam, rcMemBackendOptions } from './worker-rc/RcMemTab';
import {
  RcLoopTmplParam, RC_TMPL_IDS, rcTmplSeqOf, rcTmplPreviewGates, rcDoomStageList
} from './worker-rc/RcLoopTmpl';
import { RcGateBase } from './worker-rc/RcLoopGates';
import { rcLoopTab, RcLoopBodyParam, RcLoopTabParam } from './worker-rc/RcLoopModes';
import {
  RcLoopOpsCtx, rcLoadLoops, rcCreateCustom, rcCreateViaTemplate,
  rcToggleCustom, rcRemoveCustom, rcHumanize
} from './worker-rc/RcLoopOps';
import { TeamApprovalControl } from './team/TeamApprovalControl';
import { CodingCliPanel } from './CodingCliPanel';
import { hostContext } from '../services/HostContext';

// 页签键（序 = Web WorkerRuntimeConfigView items：basic / loop / retry /
// rate / ctx / mem / system；system = 审批四档（ApprovalControl 同源））
const RC_TAB_KEYS: string[] = ['basic', 'loop', 'retry', 'rate', 'ctx', 'mem', 'system'];

@Component
export struct WorkerRcPanel {
  workerName: string = '';
  // L1 账号（controller token）——basic/rate/ctx 三 tab 全 L1-only 键，
  // l1=false 时控件渲染只读值文本（Web `{l1 ? <控件> : <值>}` 同语义）
  l1: boolean = false;
  // Worker 运行时（system tab 审批四档的 QwenPaw-only 门）
  runtime: string = '';
  // 保存成功后回调（TeamPage loadAll 刷新 worker 详情侧）
  onChanged: () => void = (): void => {};
  // 弹窗承载（Web WorkerRuntimeConfig sheet 同语义）：打开即展开、隐藏收起抓手；
  // 默认 false = 原内联折叠卡片行为不变。sheet=true 时本面板自持 DialogFrame
  // （刷新/重置/保存经 titleAction 进标题栏、noScroll 让 7 页签条吸顶）——
  // 按钮状态（dirty/saving）在本面板 @State 内，宿主拿不到子组件状态，故
  // frame 由面板自持（HumanFilesTrashPanel 同先例），宿主只传标题与关闭
  @Prop sheet: boolean = false;
  // sheet=true 时的标题栏文案（宿主卡片标题，如 cardTitleOf('cfg')）
  sheetTitle: string = '';
  // sheet=true 时标题栏 ✕ 的关闭回调（宿主关卡片）
  sheetOnClose: () => void = (): void => {};

  // 可收起卡片（Web open 同语义；默认收起省屏）
  @State open: boolean = false;
  @State loading: boolean = false;
  // '' | '404' | '400'（gate 三分支）
  @State gate: string = '';
  @State gateMsg: string = '';
  // 全量运行配置（null = 未加载 / 契约外非对象响应）
  @State cfg: Record<string, Object> | null = null;
  // 乐观锁 token（GET ETag；PUT If-Match；#1522）
  @State etag: string = '';
  @State activeTab: string = 'basic';
  // 懒挂载（WorkerResourcePanel mounted 同语义）：首显才渲染，挂载后保活
  @State mounted: Record<string, boolean> = {};
  // 编辑草稿（null = 未改动；整体重赋触发重渲染，WorkerEnvPanel draft 同口径）
  @State draft: RcDraft = new RcDraft();
  // mem tab JSON 查看开关（Web memOpen 同语义）
  @State memJsonOpen: boolean = false;
  @State saving: boolean = false;
  @State msgKind: string = '';   // '' | 'ok' | 'err'
  @State msgText: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // ── loop tab（Web loop tab 状态组同语义）──
  // Loop 模式节（目录 + 自定义；null = 未加载 / 加载失败 → loopsErr）
  @State loops: WorkerLoopModeInfo[] | null = null;
  @State customs: WorkerLoopCustomMode[] | null = null;
  @State loopsErr: string = '';
  @State loopsLoading: boolean = false;
  @State creating: boolean = false;
  @State newJson: string = '';
  @State busyId: string = '';      // '' | modeId | '__create__'（按钮/开关置灰）
  @State loopMsgKind: string = '';   // '' | 'ok' | 'err'（loop 节独立提示）
  @State loopMsgText: string = '';
  // 模板区（Web Modal 展开态 → App 内联展开区；偏差注记）
  @State tmplOpen: boolean = false;
  @State tmplName: string = '';
  @State tmplCmd: string = '';
  @State tmplDesc: string = '';
  @State tmplSel: string = 'safe';
  // gate 勾选（Web gatesOn：!== false = 未点掉即保留；空 Record = 全勾）
  @State tmplGates: Record<string, boolean> = {};
  @State tmplBusy: boolean = false;
  // loop 整块 JSON 高级区（Web loopText null=未改动 → App 用 loopTextInit
  // 布尔模拟：false=未改动（显空），true=已改动（'' 亦参与整块替换判定））
  @State loopOpen: boolean = false;
  @State loopText: string = '';
  @State loopTextInit: boolean = false;
  // GateSection 组（Web 各 gate 卡 useState(false) open 提升；App @State）
  @State gateIterOpen: boolean = false;
  @State gateDoomOpen: boolean = false;
  @State gateRubricOpen: boolean = false;

  private conn: AtConnection | null = null;
  private cancelled: boolean = false;
  private loadSeq: number = 0;
  private themeListener: ThemeListener | null = null;
  // 页签条自绘（RcTabStrip）→ Tabs 只承载内容：点选条时经控制器切内容，
  // 内置 bar 高度置 0（避免 Fixed 等分裁字与 Scrollable 无指示器的旧缺陷）
  private tabsCtrl: TabsController = new TabsController();

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx);
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    if (this.sheet) {
      this.open = true;
      this.maybeLoad();
    }
  }

  aboutToDisappear(): void {
    this.cancelled = true;
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async refreshConnection(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
  }

  // 懒加载（Web open && !cfg && !loading 同语义）：首次展开才拉
  private maybeLoad(): void {
    if (this.cfg !== null || this.loading) {
      return;
    }
    void this.load();
  }

  // 拉取（刷新钮 = 强制重拉；loadSeq 防竞态：仅最新一轮写状态）
  private async load(): Promise<void> {
    const seq: number = this.loadSeq + 1;
    this.loadSeq = seq;
    this.loading = true;
    try {
      await this.refreshConnection();
      const conn: AtConnection | null = this.conn;
      if (conn === null || this.cancelled || seq !== this.loadSeq) {
        return;
      }
      const r: WorkerRcLoad = await fetchWorkerRuntimeConfig(conn, this.workerName);
      if (this.cancelled || seq !== this.loadSeq) {
        return;
      }
      this.gate = r.gate;
      this.gateMsg = r.gateMsg;
      this.etag = r.etag;
      if (r.cfg !== null) {
        this.cfg = r.cfg;
      }
      // loop 模式节随 cfg 首拉（Web L158 同位：cfg 成功后 loadLoops；
      // 失败不影响 cfg——loops=null + loopsErr 占位）
      void this.loadLoops();
    } finally {
      if (seq === this.loadSeq) {
        this.loading = false;
      }
    }
  }

  // save（Web Core save L699-712 同语义，四态见头注释）
  private async doSave(): Promise<void> {
    if (this.cfg === null || this.saving) {
      return;
    }
    const res: RcDiffResult = buildRcDiff(this.cfg, this.draft, this.l1);
    // ① invalid → 红字提示不发送（Web buildDiff invalid 同语义）
    if (res.invalid.length > 0) {
      this.setMsg('err', res.invalid);
      return;
    }
    // 空 diff（值全同当前）→ 不发（保存钮 dirty 门已挡，双保险）
    if (Object.keys(res.diff).length === 0) {
      return;
    }
    // #1522：无 ETag = 版本未就绪 → 重读，不盲写（Web cfgEtag 空同语义）
    if (this.etag.length === 0) {
      this.setMsg('err', t($r('app.string.at_rc_etag_missing')));
      void this.load();
      return;
    }
    this.saving = true;
    this.setMsg('', '');
    await this.refreshConnection();
    const conn: AtConnection | null = this.conn;
    try {
      if (conn === null) {
        this.setMsg('err', t($r('app.string.at_rc_save_failed')));
        return;
      }
      // ② ok：PUT diff（read-merge-write 契约：只发改动键；If-Match 乐观锁）
      await updateWorkerRuntimeConfig(conn, this.workerName, res.diff, this.etag);
      // read-back（Web L707-711 成功后 re-GET → setCfg → resetEdits；
      // App 软处理：read-back 失败保留旧 cfg，不误报保存失败——偏差注记）
      try {
        const rb: WorkerRcLoad = await fetchWorkerRuntimeConfig(conn, this.workerName);
        if (rb.cfg !== null) {
          this.cfg = rb.cfg;
        }
        this.etag = rb.etag;
      } catch (_e) {
        // 软处理：read-back 失败不影响保存成功态
      }
      this.resetEdits();
      // Web 同语义：diff 含 loop → loop 通知文案（变更将通知团队 Leader）
      this.setMsg('ok', res.diff['loop'] !== undefined
        ? t($r('app.string.at_rc_saved_loop')) : t($r('app.string.common_saved')));
      this.onChanged();
    } catch (e) {
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const st: number = httpStatusOf(err);
      if (st === 428) {
        // ③ 428 = 无/失效 If-Match：重读后让用户再保存（不盲写）
        this.setMsg('err', t($r('app.string.at_rc_etag_stale')));
        void this.load();
      } else if (st === 409 && err.message.indexOf('conflict') >= 0) {
        // ③ 409 conflict = 版本冲突：重读最新，保留用户编辑
        this.setMsg('err', t($r('app.string.at_rc_conflict_reload')));
        void this.load();
      } else if (st === 409) {
        // ③ 409 = Worker 执行任务中，配置锁定
        this.setMsg('err', t($r('app.string.at_rc_err_409')));
      } else if (st === 403) {
        // ④ 403 = L2 越权（App 侧文案：请求层无服务端 detail）
        this.setMsg('err', t($r('app.string.at_rc_err_403')));
      } else {
        // 人话化：HTTP {code}: {detail} → detail；裸 HTTP {code} → 兜底（禁裸码）
        this.setMsg('err', rcHumanize(err, t($r('app.string.at_rc_save_failed'))));
      }
    } finally {
      this.saving = false;
    }
  }

  // dirty（保存钮门）：diff 键数 > 0（不查 invalid，Web 同口径）
  private dirty(): boolean {
    if (this.cfg === null) {
      return false;
    }
    const res: RcDiffResult = buildRcDiff(this.cfg, this.draft, this.l1);
    return Object.keys(res.diff).length > 0;
  }

  // 重置（Web resetEdits）：清全部草稿 + 提示
  private resetEdits(): void {
    this.draft = new RcDraft();
    // loop 整块 JSON 高级区随重置回未改动（Web setLoopText(null) 同位）
    this.loopText = '';
    this.loopTextInit = false;
    this.setMsg('', '');
  }

  private setMsg(kind: string, text: string): void {
    this.msgKind = kind;
    this.msgText = text;
  }

  // 草稿变更（ArkTS @State class 整体重赋触发重渲染：拷 45 字段后改，
  // WorkerEnvPanel rows/draft 同口径）
  private patchDraft(f: (d: RcDraft) => void): void {
    const d: RcDraft = new RcDraft();
    d.retryOn = this.draft.retryOn;
    d.maxRetries = this.draft.maxRetries;
    d.backoffBase = this.draft.backoffBase;
    d.backoffCap = this.draft.backoffCap;
    d.memBackend = this.draft.memBackend;
    d.remeSummarize = this.draft.remeSummarize;
    d.remeInboxPush = this.draft.remeInboxPush;
    d.remeInterval = this.draft.remeInterval;
    d.remeDreamEnabled = this.draft.remeDreamEnabled;
    d.remeDreamCron = this.draft.remeDreamCron;
    d.shellTimeout = this.draft.shellTimeout;
    d.shellExecutable = this.draft.shellExecutable;
    d.autoTitle = this.draft.autoTitle;
    d.llmMaxConcurrent = this.draft.llmMaxConcurrent;
    d.llmMaxQpm = this.draft.llmMaxQpm;
    d.rateLimitPause = this.draft.rateLimitPause;
    d.rateLimitJitter = this.draft.rateLimitJitter;
    d.acquireTimeout = this.draft.acquireTimeout;
    d.ctxBackend = this.draft.ctxBackend;
    d.ctxDivisor = this.draft.ctxDivisor;
    d.ctxDialogPath = this.draft.ctxDialogPath;
    d.compactEnabled = this.draft.compactEnabled;
    d.compactRatio = this.draft.compactRatio;
    d.reserveRatio = this.draft.reserveRatio;
    d.pruningEnabled = this.draft.pruningEnabled;
    d.pruningRecentN = this.draft.pruningRecentN;
    d.pruningOldMax = this.draft.pruningOldMax;
    d.pruningRecentMax = this.draft.pruningRecentMax;
    d.offloadDays = this.draft.offloadDays;
    d.exemptExt = this.draft.exemptExt;
    d.exemptTool = this.draft.exemptTool;
    // loop tab（15 键；doomStages 数组整体引用拷——改时走不可变重建）
    d.iterEnabled = this.draft.iterEnabled;
    d.iterValue = this.draft.iterValue;
    d.doomEnabled = this.draft.doomEnabled;
    d.doomWindow = this.draft.doomWindow;
    d.doomThreshold = this.draft.doomThreshold;
    d.doomStages = this.draft.doomStages;
    d.rubricEnabled = this.draft.rubricEnabled;
    d.rubricPrompt = this.draft.rubricPrompt;
    d.rubricInterventions = this.draft.rubricInterventions;
    d.goalIters = this.draft.goalIters;
    d.goalTokens = this.draft.goalTokens;
    d.missionIters = this.draft.missionIters;
    d.missionRetries = this.draft.missionRetries;
    d.missionInstr = this.draft.missionInstr;
    d.missionCmd = this.draft.missionCmd;
    d.loopText = this.draft.loopText;
    f(d);
    this.draft = d;
  }

  // 切页签（WorkerResourcePanel showTab 同语义）：setTab + 首显 setMounted。
  // fromSwipe=true = Tabs 手势已切到目标页，勿再 changeIndex（避免动画重入）。
  private showTab(key: string, fromSwipe: boolean = false): void {
    const prev: string = this.activeTab;
    this.activeTab = key;
    const idx: number = RC_TAB_KEYS.indexOf(key);
    if (!fromSwipe && prev !== key && idx >= 0) {
      // 自绘页签条点选 → 同步 Tabs 内容
      this.tabsCtrl.changeIndex(idx);
    }
    if (this.mounted[key] === true) {
      return;
    }
    // Record 重建走空字面量 + 逐键赋值（6 固定键，arkts-no-untyped-obj-literals）
    const next: Record<string, boolean> = {};
    next['basic'] = this.mounted['basic'] === true;
    next['loop'] = this.mounted['loop'] === true;
    next['rate'] = this.mounted['rate'] === true;
    next['ctx'] = this.mounted['ctx'] === true;
    next['mem'] = this.mounted['mem'] === true;
    next['retry'] = this.mounted['retry'] === true;
    next['system'] = this.mounted['system'] === true;
    next[key] = true;
    this.mounted = next;
  }

  // 7 页签条文案（序 = RC_TAB_KEYS，与 Tabs 内容顺序一致）
  private tabItems(): RcTabItem[] {
    const out: RcTabItem[] = [];
    out.push(new RcTabItem('basic', t($r('app.string.at_rc_tab_basic'))));
    out.push(new RcTabItem('loop', t($r('app.string.at_rc_tab_loop'))));
    out.push(new RcTabItem('retry', t($r('app.string.at_rc_tab_retry'))));
    out.push(new RcTabItem('rate', t($r('app.string.at_rc_tab_rate'))));
    out.push(new RcTabItem('ctx', t($r('app.string.at_rc_tab_ctx'))));
    out.push(new RcTabItem('mem', t($r('app.string.at_rc_tab_mem'))));
    out.push(new RcTabItem('system', t($r('app.string.at_team_system'))));
    return out;
  }

  private onMemBackendSelect(index: number): void {
    const values: string[] = rcMemBackendOptions(this.draft, this.cfg);
    const v: string = values[index];
    if (v.length > 0) {
      this.patchDraft((d: RcDraft): void => {
        d.memBackend = v;
      });
    }
  }

  private onCtxBackendSelect(index: number): void {
    const values: string[] = rcCtxBackendOptions(this.draft, this.cfg);
    const v: string = values[index];
    if (v.length > 0) {
      this.patchDraft((d: RcDraft): void => {
        d.ctxBackend = v;
      });
    }
  }

  // 选模板（Web L410-416 同语义：setTmplSel + gatesOn 重置为模板全勾）
  private selectTmpl(id: string): void {
    const gs: Record<string, boolean> = {};
    for (const g of rcTmplSeqOf(id)) {
      gs[g] = true;
    }
    this.tmplSel = id;
    this.tmplGates = gs;
  }

  // gate 勾选（Web L425-429 同语义：gatesOn[g] = checked；!== false = 保留）
  private setTmplGate(g: string, on: boolean): void {
    const next: Record<string, boolean> = {};
    for (const k of Object.keys(this.tmplGates)) {
      next[k] = this.tmplGates[k] === true;
    }
    next[g] = on;
    this.tmplGates = next;
  }

  // stage 不可变重建（Web {...x, field} map 同语义；改一项整体新数组）
  private patchDoomStage(idx: number, f: (s: DoomStageV) => DoomStageV): void {
    const cur: DoomStageV[] = rcDoomStageList(this.draft, this.cfg);
    const next: DoomStageV[] = [];
    for (let i = 0; i < cur.length; i++) {
      next.push(i === idx ? f(cur[i]) : cur[i]);
    }
    this.patchDraft((d: RcDraft): void => {
      d.doomStages = next;
    });
  }

  private removeDoomStage(idx: number): void {
    const cur: DoomStageV[] = rcDoomStageList(this.draft, this.cfg);
    const next: DoomStageV[] = [];
    for (let i = 0; i < cur.length; i++) {
      if (i !== idx) {
        next.push(cur[i]);
      }
    }
    this.patchDraft((d: RcDraft): void => {
      d.doomStages = next;
    });
  }

  // 添加规则（Web L659-668：after 3 / modify_prompt / 空 prompt）
  private addDoomStage(): void {
    const cur: DoomStageV[] = rcDoomStageList(this.draft, this.cfg);
    const st: DoomStageV = new DoomStageV();
    st.after = 3;
    st.action = 'modify_prompt';
    st.prompt = '';
    const next: DoomStageV[] = [];
    for (const c of cur) {
      next.push(c);
    }
    next.push(st);
    this.patchDraft((d: RcDraft): void => {
      d.doomStages = next;
    });
  }

  // loop 整块 JSON 高级区展开（App 紧凑序列化——预填文本与现值
  // stringify 相等，展开即保存不产生 loop diff；偏差注记）
  private openLoopJson(): void {
    if (!this.loopTextInit) {
      const cl: Object | undefined = this.cfg === null ? undefined : this.cfg['loop'];
      this.loopText = cl === undefined ? 'null' : JSON.stringify(cl);
      this.loopTextInit = true;
    }
    this.loopOpen = true;
  }

  private setLoopMsg(kind: string, text: string): void {
    this.loopMsgKind = kind;
    this.loopMsgText = text;
  }

  // ── loop 模式节 CRUD（Web Core L132-158 / L729-828 同语义；网络
  // 操作拆至 RcLoopOps，壳统一前置 refreshConnection 后构依赖袋）──

  private async withLoopOps(op: (ctx: RcLoopOpsCtx) => Promise<void>): Promise<void> {
    await this.refreshConnection();
    const ctx: RcLoopOpsCtx = this.makeLoopOpsCtx();
    const run: (ctx: RcLoopOpsCtx) => Promise<void> = op;
    await run(ctx);
  }

  private loadLoops(): Promise<void> {
    return this.withLoopOps((ctx: RcLoopOpsCtx): Promise<void> => rcLoadLoops(ctx));
  }

  private createCustom(): Promise<void> {
    return this.withLoopOps((ctx: RcLoopOpsCtx): Promise<void> => rcCreateCustom(ctx));
  }

  private createViaTemplate(): Promise<void> {
    return this.withLoopOps((ctx: RcLoopOpsCtx): Promise<void> => rcCreateViaTemplate(ctx));
  }

  private toggleCustom(m: WorkerLoopCustomMode, enabled: boolean): Promise<void> {
    return this.withLoopOps((ctx: RcLoopOpsCtx): Promise<void> =>
      rcToggleCustom(ctx, m, enabled));
  }

  private removeCustom(m: WorkerLoopCustomMode): Promise<void> {
    return this.withLoopOps((ctx: RcLoopOpsCtx): Promise<void> =>
      rcRemoveCustom(ctx, m));
  }

  // loop CRUD 依赖袋（值快照 + setter 回调；父壳保留 @State 写回）
  private makeLoopOpsCtx(): RcLoopOpsCtx {
    const c: RcLoopOpsCtx = new RcLoopOpsCtx();
    c.conn = this.conn;
    c.workerName = this.workerName;
    c.customs = this.customs;
    c.newJson = this.newJson;
    c.tmplName = this.tmplName;
    c.tmplCmd = this.tmplCmd;
    c.tmplDesc = this.tmplDesc;
    c.previewGates = rcTmplPreviewGates(this.tmplSel, this.tmplGates);
    c.setLoopsLoading = (v: boolean): void => {
      this.loopsLoading = v;
    };
    c.setLoopsResult = (a: WorkerLoopModeInfo[] | null, b: WorkerLoopCustomMode[] | null,
      err: string): void => {
      this.loops = a;
      this.customs = b;
      this.loopsErr = err;
    };
    c.setBusy = (id: string): void => {
      this.busyId = id;
    };
    c.setMsg = (kind: string, text: string): void => {
      this.setLoopMsg(kind, text);
    };
    c.setCreating = (v: boolean): void => {
      this.creating = v;
    };
    c.setNewJson = (v: string): void => {
      this.newJson = v;
    };
    c.setTmplBusy = (v: boolean): void => {
      this.tmplBusy = v;
    };
    c.setTmplFormReset = (): void => {
      this.tmplOpen = false;
      this.tmplName = '';
      this.tmplCmd = '';
      this.tmplDesc = '';
    };
    return c;
  }

  // 删除确认（Web Popconfirm → App AlertDialog，WorkerEnvPanel 先例）
  private confirmDeleteCustom(m: WorkerLoopCustomMode): void {
    this.getUIContext().showAlertDialog({
      title: t($r('app.string.at_rc_loop_delete_q')),
      message: t($r('app.string.at_rc_loop_delete_msg')),
      autoCancel: true,
      buttons: [
        {
          value: t($r('app.string.common_cancel')),
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {}
        },
        {
          value: t($r('app.string.at_rc_loop_delete_ok')),
          fontColor: $r('app.color.status_error'),
          action: (): void => {
            void this.removeCustom(m);
          }
        }
      ]
    });
  }

  // ── 参袋工厂（每渲染构建；CCLI CcliSaveCtx 同模式）──

  private collapsedParam(): RcCollapsedHeaderParam {
    return new RcCollapsedHeaderParam((): void => {
      this.open = true;
      this.maybeLoad();
    }, this.dirty());
  }

  private expandedParam(): RcExpandedHeaderParam {
    return new RcExpandedHeaderParam(this.isDark, this.dirty(), this.saving,
      (): void => {
        this.open = false;
      }, (): void => {
        void this.load();
      }, (): void => {
        this.resetEdits();
      }, (): void => {
        void this.doSave();
      });
  }

  // 标题栏动作按钮组（sheet 形态 → DialogFrame titleAction；与内联头行
  // 共用 RcChrome.rcActionButtons → 状态/门控单源）
  private actionButtonsParam(): RcActionButtonsParam {
    return new RcActionButtonsParam(this.isDark, this.dirty(), this.saving,
      (): void => {
        void this.load();
      }, (): void => {
        this.resetEdits();
      }, (): void => {
        void this.doSave();
      });
  }

  @Builder
  private rcTitleButtons() {
    Row({ space: 8 }) {
      Button(t($r('app.string.common_refresh')))
        .fontSize(UiTokens.fsChip)
        .height(26)
        .padding({ left: 12, right: 12 })
        .borderRadius(13)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .systemMaterial(immersiveControl())
        .stateEffect(false)
        .onClick((): void => { void this.load(); })
      Button(t($r('app.string.at_rc_reset')))
        .fontSize(UiTokens.fsChip)
        .height(26)
        .padding({ left: 12, right: 12 })
        .borderRadius(13)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .systemMaterial(immersiveControl())
        .stateEffect(false)
        .onClick((): void => { this.resetEdits(); })
      Button(t($r('app.string.common_save')))
        .fontSize(UiTokens.fsChip)
        .height(26)
        .padding({ left: 14, right: 14 })
        .borderRadius(13)
        .fontColor(Color.White)
        .backgroundColor(accentColor(this.isDark))
        .enabled(this.dirty() && !this.saving)
        .stateEffect(false)
        .onClick((): void => { void this.doSave(); })
    }
  }

  private msgLineParam(): RcMsgLineParam {
    return new RcMsgLineParam(this.msgKind, this.msgText);
  }

  private gatePlaceholderParam(): RcGatePlaceholderParam {
    return new RcGatePlaceholderParam(this.gateMsg);
  }

  private basicParam(): RcBasicParam {
    return new RcBasicParam(this.l1, this.isDark, this.cfg, this.draft,
      (f: (d: RcDraft) => void): void => { this.patchDraft(f); },
      (index: number): void => { this.onMemBackendSelect(index); });
  }

  private rateParam(): RcRateParam {
    return new RcRateParam(this.l1, this.isDark, this.cfg, this.draft,
      (f: (d: RcDraft) => void): void => { this.patchDraft(f); });
  }

  private ctxParam(): RcCtxParam {
    return new RcCtxParam(this.l1, this.isDark, this.cfg, this.draft,
      (f: (d: RcDraft) => void): void => { this.patchDraft(f); },
      (index: number): void => { this.onCtxBackendSelect(index); });
  }

  private retryParam(): RcRetryParam {
    return new RcRetryParam(this.isDark, this.cfg, this.draft,
      (f: (d: RcDraft) => void): void => { this.patchDraft(f); });
  }

  private memParam(): RcMemParam {
    return new RcMemParam(this.isDark, this.cfg, this.draft, this.memJsonOpen,
      (f: (d: RcDraft) => void): void => { this.patchDraft(f); },
      (index: number): void => { this.onMemBackendSelect(index); },
      (): void => { this.memJsonOpen = !this.memJsonOpen; });
  }

  // gate 卡共用基（三门卡共 cfg/draft/写回回调；每渲染构建一次节内复用）
  private makeGateBase(): RcGateBase {
    const b: RcGateBase = new RcGateBase();
    b.isDark = this.isDark;
    b.cfg = this.cfg;
    b.draft = this.draft;
    b.onPatch = (f: (d: RcDraft) => void): void => {
      this.patchDraft(f);
    };
    b.onDoomStagePatch = (idx: number, f: (s: DoomStageV) => DoomStageV): void => {
      this.patchDoomStage(idx, f);
    };
    b.onDoomStageRemove = (idx: number): void => {
      this.removeDoomStage(idx);
    };
    b.onDoomStageAdd = (): void => {
      this.addDoomStage();
    };
    return b;
  }

  private tmplParam(): RcLoopTmplParam {
    const p: RcLoopTmplParam = new RcLoopTmplParam();
    p.isDark = this.isDark;
    p.tmplOpen = this.tmplOpen;
    p.tmplName = this.tmplName;
    p.tmplCmd = this.tmplCmd;
    p.tmplDesc = this.tmplDesc;
    p.tmplSel = this.tmplSel;
    p.tmplGates = this.tmplGates;
    p.tmplBusy = this.tmplBusy;
    p.onTmplOpenToggle = (): void => {
      this.tmplOpen = !this.tmplOpen;
    };
    p.onTmplName = (v: string): void => {
      this.tmplName = v;
    };
    p.onTmplCmd = (v: string): void => {
      this.tmplCmd = v;
    };
    p.onTmplDesc = (v: string): void => {
      this.tmplDesc = v;
    };
    p.onTmplSel = (index: number): void => {
      this.selectTmpl(RC_TMPL_IDS[index]);
    };
    p.onTmplGate = (g: string, on: boolean): void => {
      this.setTmplGate(g, on);
    };
    p.onSelectTmpl = (id: string): void => {
      this.selectTmpl(id);
    };
    p.onCreateViaTemplate = (): void => {
      void this.createViaTemplate();
    };
    p.onCancelForm = (): void => {
      this.tmplOpen = false;
    };
    return p;
  }

  private loopBodyParam(): RcLoopBodyParam {
    const p: RcLoopBodyParam = new RcLoopBodyParam();
    p.isDark = this.isDark;
    p.cfg = this.cfg;
    p.draft = this.draft;
    p.gateBase = this.makeGateBase();
    p.gateIterOpen = this.gateIterOpen;
    p.gateDoomOpen = this.gateDoomOpen;
    p.gateRubricOpen = this.gateRubricOpen;
    p.loopOpen = this.loopOpen;
    p.loopText = this.loopText;
    p.loopTextInit = this.loopTextInit;
    p.loops = this.loops;
    p.customs = this.customs;
    p.loopsErr = this.loopsErr;
    p.loopsLoading = this.loopsLoading;
    p.creating = this.creating;
    p.newJson = this.newJson;
    p.busyId = this.busyId;
    p.loopMsgKind = this.loopMsgKind;
    p.loopMsgText = this.loopMsgText;
    p.onPatch = (f: (d: RcDraft) => void): void => {
      this.patchDraft(f);
    };
    p.onGateIterOpen = (): void => {
      this.gateIterOpen = !this.gateIterOpen;
    };
    p.onGateDoomOpen = (): void => {
      this.gateDoomOpen = !this.gateDoomOpen;
    };
    p.onGateRubricOpen = (): void => {
      this.gateRubricOpen = !this.gateRubricOpen;
    };
    p.onLoopJsonOpen = (): void => {
      this.openLoopJson();
    };
    p.onLoopText = (v: string): void => {
      this.loopText = v;
      this.patchDraft((d: RcDraft): void => {
        d.loopText = v;
      });
    };
    p.onRefresh = (): void => {
      void this.loadLoops();
    };
    p.onNewToggle = (): void => {
      this.creating = !this.creating;
    };
    p.onNewJson = (v: string): void => {
      this.newJson = v;
    };
    p.onCreate = (): void => {
      void this.createCustom();
    };
    p.onToggleCustom = (m: WorkerLoopCustomMode, on: boolean): void => {
      void this.toggleCustom(m, on);
    };
    p.onDeleteCustom = (m: WorkerLoopCustomMode): void => {
      this.confirmDeleteCustom(m);
    };
    return p;
  }

  private loopTabParam(): RcLoopTabParam {
    return new RcLoopTabParam(this.tmplParam(), this.loopBodyParam());
  }

  // 7 页签节（自绘页签条 + Tabs 内容）：内联卡片展开分支与弹窗
  // sheetContent 共用 → 两形态页签条/页签内容结构同源。
  // 外层零间距 Column 把页签条与 Tabs 收拢为一件（无兄弟列间距）：
  // 页签条→首行间距 = 各页内容自身 top padding 8vp，对齐插件近 0 口径
  //（旧兄弟布局叠加父列 space 8 + bar 预留区 → 测量条下 ~65vp 空白）
  @Builder
  rcTabSection() {
    Column() {
      this.rcTabSectionInner()
    }
    .width('100%')
    .layoutWeight(this.sheet ? 1 : 0)
  }

  @Builder
  rcTabSectionInner() {
    // 自绘 7 页签条（横向 Scroll + 指示器 + 边缘渐隐）：任何宽度下
    // 7 个文案都按内容自然宽排布、可滑达；Tabs 只承载内容（内置 bar 塌缩为 0）
    RcTabStrip({
      tabs: this.tabItems(),
      activeKey: this.activeTab,
      isDark: this.isDark,
      onSelect: (key: string): void => {
        this.showTab(key);
      }
    })
    // 页签内容滚动（TabContent 官方约束：内容过长不滚动，需页内嵌套
    // 滚动容器；同 WorkerResourcePanel 批 7 scroll-fix 形态）：每页
    // TabContent 内嵌 Scroll（height 100% = 页签区视口）包一层 Column，
    // 内容页内自滚；页签条在 Tabs 之外 → 恒固定吸顶。
    // nestedScroll 统一 SELF_FIRST/SELF_FIRST（Scroll 文档默认 SELF_ONLY
    // 永不传给父）：内层滚到自身尽头后剩余手势交外层滚动容器。
    Tabs({
      index: RC_TAB_KEYS.indexOf(this.activeTab),
      controller: this.tabsCtrl,
      barPosition: BarPosition.Start
    }) {
      // ① ReAct 智能体（L1-only；最大迭代只读 + shell 2 键 + 自动标题
      // + 记忆后端可编辑 Select，L2 键与 mem tab 同源）
      TabContent() {
        Scroll() {
          Column() {
            if (this.mounted['basic'] === true || this.activeTab === 'basic') {
              rcBasicTab(this.basicParam())
            }
          }
          .width('100%')
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Auto)
        .nestedScroll({
          scrollForward: NestedScrollMode.SELF_FIRST,
          scrollBackward: NestedScrollMode.SELF_FIRST
        })
      }
      .tabBar(this.rcEmptyBar())
      // ② 智能体 Loop（模板区 / gate 管道 / JSON 高级 /
      // 模式节；loop + max_iters 全 L2 白名单 → 无 l1 门）
      TabContent() {
        Scroll() {
          Column() {
            if (this.mounted['loop'] === true || this.activeTab === 'loop') {
              rcLoopTab(this.loopTabParam())
            }
          }
          .width('100%')
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Auto)
        .nestedScroll({
          scrollForward: NestedScrollMode.SELF_FIRST,
          scrollBackward: NestedScrollMode.SELF_FIRST
        })
      }
      .tabBar(this.rcEmptyBar())
      // ③ LLM 自动重试（4 键全 L2 白名单，L1/L2 均可编辑）
      TabContent() {
        Scroll() {
          Column() {
            if (this.mounted['retry'] === true || this.activeTab === 'retry') {
              rcRetryTab(this.retryParam())
            }
          }
          .width('100%')
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Auto)
        .nestedScroll({
          scrollForward: NestedScrollMode.SELF_FIRST,
          scrollBackward: NestedScrollMode.SELF_FIRST
        })
      }
      .tabBar(this.rcEmptyBar())
      // ④ LLM 并发限流（L1-only 5 键）
      TabContent() {
        Scroll() {
          Column() {
            if (this.mounted['rate'] === true || this.activeTab === 'rate') {
              rcRateTab(this.rateParam())
            }
          }
          .width('100%')
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Auto)
        .nestedScroll({
          scrollForward: NestedScrollMode.SELF_FIRST,
          scrollBackward: NestedScrollMode.SELF_FIRST
        })
      }
      .tabBar(this.rcEmptyBar())
      // ⑤ 上下文管理（L1-only；light_context_config 嵌套 12 字段）
      TabContent() {
        Scroll() {
          Column() {
            if (this.mounted['ctx'] === true || this.activeTab === 'ctx') {
              rcCtxTab(this.ctxParam())
            }
          }
          .width('100%')
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Auto)
        .nestedScroll({
          scrollForward: NestedScrollMode.SELF_FIRST,
          scrollBackward: NestedScrollMode.SELF_FIRST
        })
      }
      .tabBar(this.rcEmptyBar())
      // ⑥ 长期记忆（memory_manager_backend + reme 5 键 + JSON 查看）
      TabContent() {
        Scroll() {
          Column() {
            if (this.mounted['mem'] === true || this.activeTab === 'mem') {
              rcMemTab(this.memParam())
            }
          }
          .width('100%')
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Auto)
        .nestedScroll({
          scrollForward: NestedScrollMode.SELF_FIRST,
          scrollBackward: NestedScrollMode.SELF_FIRST
        })
      }
      .tabBar(this.rcEmptyBar())
      // ⑦ 系统 = 审批四档选择器（Web system 页签内嵌 ApprovalControl；
      // 数据面仍走 #1216 审批端点，不双写 runtime-config）
      TabContent() {
        Scroll() {
          Column() {
            if (this.mounted['system'] === true || this.activeTab === 'system') {
              TeamApprovalControl({
                workerName: this.workerName,
                l1: this.l1,
                runtime: this.runtime,
                sheet: true
              })
              // Coding CLI 面板（L1-only：CLI 探测 + provider/model picker + 连接测试）
              if (this.l1) {
                CodingCliPanel({
                  workerName: this.workerName,
                  l1: this.l1,
                  isDark: this.isDark
                })
              }
            }
          }
          .width('100%')
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Auto)
        .nestedScroll({
          scrollForward: NestedScrollMode.SELF_FIRST,
          scrollBackward: NestedScrollMode.SELF_FIRST
        })
      }
      .tabBar(this.rcEmptyBar())
    }
    // 页签条已承载导航：内置 bar 塌缩为 0 + 无分割线，仅保留内容手势。
    // barHeight('auto', true) + 空 tabBar 占位：本 SDK 测量 barHeight(0) 仍预留
    // 默认 56vp bar 区（页签条下 ~65vp 空白）；'auto' 按 tabBar 子件高（0）
    // 自适应，noMinHeightLimit=true 可低于 56vp 默认下限
    .barHeight('auto', true)
    .divider(null)
    .scrollable(this.sheet)
    .width('100%')
    // 弹窗内撑满内容区剩余高度（头行 + 页签条固定，只有页签内容滚）；
    // 内联卡片保持内容自适应高（不占满页面）
    .layoutWeight(this.sheet ? 1 : 0)
    .padding({ left: 10, right: 10, bottom: 8 })
    .onChange((index: number): void => {
      this.showTab(RC_TAB_KEYS[index], true);
    })
  }

  // 内置 bar 塌缩占位：7 个 TabContent 共用此空 0 高 tabBar，
  // 使 barHeight('auto') 的自适应栏高 = 0（bar 区不占位）
  @Builder
  rcEmptyBar() {
    Column()
      .height(0)
  }

  // 弹窗内容（frame noScroll：内容区高度固定为视口；此 Column 撑满视口，
  // 页签条在滚动流之外 → 恒吸顶，页内 Scroll 自滚）
  @Builder
  sheetContent() {
    Column({ space: 8 }) {
      if (this.gate === '400') {
        // gate '400' = 不支持运行配置 / 其他错 → 占位（不渲染表单）
        rcGatePlaceholder(this.gatePlaceholderParam())
      } else if (this.loading && this.cfg === null) {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .padding({ left: 8, top: 8, bottom: 8 })
      } else if (this.cfg !== null) {
        rcMsgLine(this.msgLineParam())
        this.rcTabSection()
      }
    }
    .width('100%')
    .constraintSize({ minHeight: '100%' })
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    if (this.sheet) {
      // 弹窗承载：面板自持 DialogFrame（HumanFilesTrashPanel 先例——刷新/
      // 重置/保存 的 dirty/saving 在本面板 @State，宿主 build 期读不到子
      // 组件状态）：按钮经 titleAction 进标题栏（插件口径），noScroll 让
      // 7 页签条吸顶（各页自带 Scroll）；gate '404' = 内容改为提示、
      // 标题栏动作不渲染，frame 本体仍提供标题与 ✕ 关闭
      DialogFrame({
        title: this.sheetTitle,
        onClose: (): void => {
          this.sheetOnClose();
        },
        noScroll: true,
        titleAction: (): void => {
          if (this.gate !== '404') {
            this.rcTitleButtons()
          }
        },
        content: (): void => {
          if (this.gate === '404') {
            // gate '404' → 提示（Web View L255-265 Alert 同形）
            rcGate404()
          } else {
            this.sheetContent()
          }
        }
      })
    } else {
    Column() {
      if (this.gate === '404') {
        // gate '404' → 提示（Web View L255-265 Alert 同形）
        rcGate404()
      } else if (!this.open) {
        // 收起态（gate 未定 = 默认段头）
        rcCollapsedHeader(this.collapsedParam())
      } else {
        // 展开 = 卡片（Web L175-192 同款外框）
          Column({ space: 8 }) {
            rcExpandedHeader(this.expandedParam())
            if (this.gate === '400') {
              // gate '400' = 不支持运行配置 / 其他错 → 占位（不渲染表单）
              rcGatePlaceholder(this.gatePlaceholderParam())
            } else if (this.loading && this.cfg === null) {
              Text(t($r('app.string.common_loading')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .padding({ left: 8, top: 8, bottom: 8 })
            } else if (this.cfg !== null) {
              rcMsgLine(this.msgLineParam())
              this.rcTabSection()
            }
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .borderRadius(8)
          .border({ width: 1, color: $r('app.color.line') })
          .backgroundColor($r('app.color.card_bg'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 8, left: 22 })
    }
  }
}
