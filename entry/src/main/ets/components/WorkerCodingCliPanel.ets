/*
 * WorkerCodingCliPanel.ets —— per-Worker Coding CLI 管理折叠卡（插件
 * WorkerCodingCliPanel.tsx 移植；消费上游 AgentTeams 1.2.5 #1360）。
 * 拆分后壳：@State/生命周期/加载/保存编排/弹窗留壳，
 * 纯模型（worker-ccli/CcliModels）、网络写操作（CcliOps）、任务轮询
 * （CcliTaskPoller）、树编辑（CcliTreeEditor）、settings 编辑区
 * （CcliSettingsEditor）、chrome/行级 UI（CcliPanelView）已拆出。
 * 交互口径与 Web 同源：惰性探测 / 404/403/502/503 降级 / 安装 1.5s
 * 轮询（5min 封顶）/ 检查更新逐 CLI 降级 / settings 结构化树（redacted
 * 哨兵、保存前复核、dirty 保存门、空 diff 不发请求）/ 场景 preset 只写
 * settings patch（工具链/环境变量/MCP 只生成建议清单，绝不自动执行）。
 * @Builder 口径：动态参数一律模块层 typed 参袋类 + 单参 builder（官方
 * 条款 3——两参以上非回调传递不触发动态渲染）。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { httpStatusOf } from '../services/AtTeam';
import {
  CodingCliItem, listCodingCli, getCliSettings, startCodingCliInstall,
  codingCliLabel, settingsModelName, assignSettingsPath,
  deepCopySettings, getSettingsAtPath, diffSettings
} from '../services/AtCodingCli';
import {
  CodingCliPreset, CODING_CLI_WARNINGS, qwenDeprecatedAuthFields
} from '../services/AtCodingCliPresets';
import { ccliCatalogTopKeys, CcliSeed, ccliSeedOf } from '../services/AtCodingCliCatalog';
import {
  ModelUnionState, ModelOptionGroup, ModelVerdict,
  modelVerdictText
} from '../services/ModelUnion';
import {
  LatestInfo, ccliModelDropdownVisible, ccliModelIsCustom,
  ccliModelSelectValue, ccliModelVerdict, ccliModelVerdictVisible, ccliPreviewDraftJson,
  ccliWithLatestInfo
} from './worker-ccli/CcliModels';
import {
  CcliApplyCtx, CcliCheckCtx, CcliSaveCtx, CcliUnionCtx,
  ccliApplyPreset, ccliCheckUpdates, ccliLoadModelUnion, ccliSaveSettings
} from './worker-ccli/CcliOps';
import { CcliPollDeps, CcliTaskPoller } from './worker-ccli/CcliTaskPoller';
import { CcliTreeCtx } from './worker-ccli/CcliTreeEditor';
import { CcliEditorParam, CcliTopEntry } from './worker-ccli/CcliSettingsEditor';
import {
  CollapsedHeaderParam, PanelBodyParam, PresetRowParam, SuggestionParam,
  ccliCollapsedHeader, ccliPanelBody
} from './worker-ccli/CcliPanelView';
import { hostContext } from '../services/HostContext';

// modelProviders[provider] 新增路由骨架 envKey 推荐默认（官方文档；插件同款）
const ROUTE_ENV_KEY: Record<string, string> = {
  'openai': 'OPENAI_API_KEY',
  'anthropic': 'ANTHROPIC_API_KEY',
  'gemini': 'GEMINI_API_KEY'
};

// ---------- 模型候选 Select 纯函数（对齐 Web buildModelOptionGroups 三组渲染口径；
// Select 无原生分组 → 分组模式用「组名：value」前缀 ----------

// 选项标签：分组模式 = `${组名}：${label 或 value}`；平铺模式（网关不可用）= 候选原值
export function modelSelectLabels(groups: ModelOptionGroup[], flat: string[]): string[] {
  const out: string[] = [];
  if (groups.length > 0) {
    for (const g of groups) {
      for (const o of g.options) {
        out.push(`${g.label}：${o.label.length > 0 ? o.label : o.value}`);
      }
    }
  } else {
    for (const m of flat) {
      out.push(m);
    }
  }
  return out;
}

// 选中索引 → 底层候选值（分组按顺序平铺计数；越界 = ''）
export function modelCandidateAt(groups: ModelOptionGroup[], flat: string[], index: number): string {
  if (groups.length > 0) {
    let i: number = index;
    for (const g of groups) {
      if (i >= 0 && i < g.options.length) {
        return g.options[i].value;
      }
      i -= g.options.length;
    }
    return '';
  }
  if (index >= 0 && index < flat.length) {
    return flat[index];
  }
  return '';
}

@Component
export struct WorkerCodingCliPanel {
  workerName: string = '';
  // Worker 运行时（插件仅 QwenPaw 显示 QwenCode 桥；其余 CLI 配置通用）
  runtime: string = '';
  onChanged: () => void = (): void => {};
  // 弹窗承载（Web WorkerCodingCliPanel sheet 同语义）：打开即展开
  @Prop sheet: boolean = false;

  @State open: boolean = false;
  @State loadState: string = 'loading';   // loading / ready / unavailable / error
  @State items: CodingCliItem[] = [];
  @State loadError: string = '';
  @State readOnly: boolean = false;
  @State selected: string = 'qwen-code';
  @State settingsOpen: boolean = false;
  @State settings: Record<string, Object> | null = null;
  @State modelName: string = '';
  @State secrets: Record<string, string> = {};
  @State versionTag: string = '';
  @State busy: boolean = false;
  @State msgKind: string = '';
  @State msgText: string = '';
  @State appliedPreset: string = '';
  @State suggestion: CodingCliPreset | null = null;
  @State jsonPatch: string = '';
  @State dirty: boolean = false;
  @State draft: Record<string, Object> | null = null;
  @State fieldTexts: Record<string, string> = {};
  @State collapsedGroups: Record<string, boolean> = {};
  @State advOpen: boolean = false;
  @State latestInfos: LatestInfo[] = [];
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 最近一次成功探测时间戳（同口径；行内显「探测于 HH:MM:SS」+ 重探键）
  @State probedAt: number = 0;
  // 模型并集候选（首次展开 settings 懒加载一次；gatewayLoaded=false = 未加载，
  // 下拉/verdict 均不显示；加载器失败一律降级不抛）
  @State modelUnion: ModelUnionState = new ModelUnionState();

  private conn: AtConnection | null = null;
  private poller: CcliTaskPoller | null = null;
  private settingsReqId: number = 0;
  private cancelled: boolean = false;
  private themeListener: ThemeListener | null = null;
  // 树代际计数：载入/保存后 +1，拼进 ForEach key 强制整树重建（ArkUI ForEach 官方口径）
  private treeGen: number = 0;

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
    this.initPoller();
    this.refreshConnection();
  }

  // 任务轮询器（1.5s 轮询、5min 封顶；依赖袋回调回壳写状态）
  private initPoller(): void {
    const pd: CcliPollDeps = new CcliPollDeps();
    pd.conn = (): AtConnection | null => this.conn;
    pd.workerName = this.workerName;
    pd.isCancelled = (): boolean => this.cancelled;
    pd.setMsg = (kind: string, text: string): void => {
      this.setMsg(kind, text);
    };
    pd.setBusy = (busy: boolean): void => {
      this.busy = busy;
    };
    pd.onDone = async (): Promise<void> => {
      await this.load();
    };
    this.poller = new CcliTaskPoller(pd);
  }

  private async refreshConnection(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    if (!this.cancelled) {
      if (this.sheet) {
        this.expand();
      }
      // 已展开但 loadState 还卡在 loading/error（conn 未就绪时展开）→ 重拉
      if (this.sheet && this.conn !== null &&
        (this.loadState === 'loading' || this.loadState === 'error')) {
        void this.load();
      }
    }
  }

  // API 调用超时包装（Controller 端 docker exec 可能 30s+，不无限等）
  private async withTimeout<T>(p: Promise<T>, ms: number, msg: string): Promise<T> {
    let timerId: number = -1;
    const timeoutP: Promise<never> = new Promise<never>((_resolve, reject): void => {
      timerId = setTimeout((): void => reject(new Error(msg)), ms);
    });
    try {
      return await Promise.race([p, timeoutP]);
    } finally {
      if (timerId >= 0) {
        clearTimeout(timerId);
      }
    }
  }

  aboutToDisappear(): void {
    this.cancelled = true;
    this.stopPoll();
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // 探测（惰性：展开首拉 + 动作后重拉）
  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      // 连接未就绪（refreshConnection 未完成）→ 显式 error，不卡 loading 态
      this.loadState = 'error';
      this.loadError = t($r('app.string.at_ccli_conn_not_ready'));
      return;
    }
    try {
      const raw: CodingCliItem[] = await this.withTimeout(
        listCodingCli(c, this.workerName), 20000, t($r('app.string.at_ccli_list_timeout')));
      if (this.cancelled) {
        return;
      }
      this.items = raw;
      this.loadState = 'ready';
      this.loadError = '';
      this.probedAt = Date.now();
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      const st: number = httpStatusOf(e instanceof Error ? e : new Error(String(e)));
      if (st === 404) {
        this.loadState = 'unavailable';
        return;
      }
      this.loadState = 'error';
      this.loadError = e instanceof Error ? e.message : String(e);
    }
  }

  private expand(): void {
    this.open = true;
    if (this.loadState === 'loading' && this.items.length === 0) {
      void this.load();
    }
  }

  private collapse(): void {
    this.open = false;
  }

  // ---------- settings ----------

  private async loadSettings(cli: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const reqId: number = ++this.settingsReqId;
    this.selected = cli;
    this.settingsOpen = true;
    this.settings = null;
    this.modelName = '';
    this.secrets = {};
    this.jsonPatch = '';
    try {
      const json: Record<string, Object> = await getCliSettings(c, this.workerName, cli);
      if (this.cancelled || reqId !== this.settingsReqId) {
        return;
      }
      this.settings = json;
      this.modelName = settingsModelName(json);
      this.loadModelUnionOnce();
      // 种子预填（插件 CODING_CLI_SEEDS 1:1）：base 空 + 模板非空 →
      // draft = 深拷模板（dirty = seed 即待保存改动，插件 dirty 含 seed diff）；
      // model 键保留在 draft（渲染层摘出，插件 hideModel 同款——seed 的
      // model 子字段经 diff 随保存写盘，专行只管 name）
      const seed: CcliSeed | null = ccliSeedOf(cli);
      const tpl: Record<string, Object> | null = seed !== null ? seed.template : null;
      const baseEmpty: boolean = Object.keys(json).length === 0;
      const seedApplied: boolean = baseEmpty && tpl !== null && Object.keys(tpl).length > 0;
      const src: Record<string, Object> = seedApplied && tpl !== null ? tpl : json;
      this.draft = deepCopySettings(src);
      this.fieldTexts = {};
      this.collapsedGroups = {};
      this.dirty = seedApplied;
      this.treeGen += 1;
    } catch (e) {
      if (this.cancelled || reqId !== this.settingsReqId) {
        return;
      }
      const st: number = httpStatusOf(e instanceof Error ? e : new Error(String(e)));
      if (st === 403) {
        this.readOnly = true;
        this.settingsOpen = false;
        this.setMsg('err', t($r('app.string.at_ccli_readonly')));
        return;
      }
      this.settingsOpen = false;
      this.setMsg('err', e instanceof Error ? e.message : String(e));
    }
  }

  // 模型并集懒加载（首次展开 settings 触发一次；used = 当前 model.name 非空才含；
  // gatewayLoaded 作已加载标记，切 CLI 不重拉）
  private loadModelUnionOnce(): void {
    const ctx: CcliUnionCtx = new CcliUnionCtx();
    ctx.conn = this.conn;
    ctx.gatewayLoaded = this.modelUnion.gatewayLoaded;
    const m: string = this.modelName.trim();
    if (m.length > 0) {
      ctx.used.push(m);
    }
    ctx.onLoaded = (s: ModelUnionState): void => {
      if (!this.cancelled) {
        this.modelUnion = s;
      }
    };
    ccliLoadModelUnion(ctx);
  }

  // 二次确认对话框（强写/卸载同款两钮形态：左取消右动作；getUIContext 留壳）
  private confirmDialog(title: string, message: string, cancelText: string, okText: string,
    okColor: ResourceColor, onOk: () => void): void {
    this.getUIContext().showAlertDialog({
      title: title,
      message: message,
      autoCancel: true,
      buttons: [
        {
          value: cancelText,
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {}
        },
        {
          value: okText,
          fontColor: okColor,
          action: (): void => {
            onOk();
          }
        }
      ]
    });
  }

  // warn verdict（不在候选/无候选）→ 强写二次确认（TeamPage 同模式；Web Modal.confirm 同款交互）
  private confirmModelWarn(verdictText: string, onOk: () => void): void {
    this.confirmDialog(t($r('app.string.at_model_warn_title')), verdictText,
      t($r('app.string.at_model_back_edit')), t($r('app.string.at_model_force_write')),
      accentColor(this.isDark), onOk);
  }

  // 保存入口（依赖袋打包后交 CcliOps；verdict 门与强写确认经回调留壳）
  private saveSettings(): void {
    const ctx: CcliSaveCtx = new CcliSaveCtx();
    ctx.conn = this.conn;
    ctx.workerName = this.workerName;
    ctx.selected = this.selected;
    ctx.base = this.settings;
    ctx.draft = this.draft;
    ctx.modelName = this.modelName;
    ctx.candidates = this.modelUnion.candidates;
    ctx.fieldTexts = this.fieldTexts;
    ctx.secrets = this.secrets;
    ctx.jsonPatch = this.jsonPatch;
    ctx.busy = this.busy;
    ctx.readOnly = this.readOnly;
    // 模型行写盘形态：qwen-code = 对象 {name}（合并不丢子字段）；
    // 其余 CLI = 扁平字符串（插件 objectModel 口径）
    ctx.objectModel = this.selected === 'qwen-code';
    ctx.setMsg = (kind: string, text: string): void => {
      this.setMsg(kind, text);
    };
    ctx.setBusy = (busy: boolean): void => {
      this.busy = busy;
    };
    ctx.setDirty = (dirty: boolean): void => {
      this.dirty = dirty;
    };
    ctx.setReadOnly = (readOnly: boolean): void => {
      this.readOnly = readOnly;
    };
    ctx.confirmWarn = (text: string, onOk: () => void): void => {
      this.confirmModelWarn(text, onOk);
    };
    ctx.onSaved = async (): Promise<void> => {
      await this.loadSettings(this.selected);
      this.onChanged();
    };
    void ccliSaveSettings(ctx);
  }

  // 检查更新（registry latest；逐 CLI 降级）
  private checkUpdates(): void {
    const ctx: CcliCheckCtx = new CcliCheckCtx();
    ctx.conn = this.conn;
    ctx.busy = this.busy;
    ctx.items = this.items;
    ctx.isCancelled = (): boolean => this.cancelled;
    ctx.updateLatest = (cli: string, mutate: (info: LatestInfo) => void): void => {
      this.withLatestInfo(cli, mutate);
    };
    void ccliCheckUpdates(ctx);
  }

  // 单 CLI 状态更新（整体重赋 @State 数组触发重渲染；同构克隆避免引用别名）
  private withLatestInfo(cli: string, mutate: (info: LatestInfo) => void): void {
    this.latestInfos = ccliWithLatestInfo(this.latestInfos, cli, mutate);
  }

  // ---------- 结构化树编辑（工作副本 draft + 叶子级 diff） ----------

  // 写工作副本（整树深拷后按路径赋值 → 新引用整体重赋，触发重渲染）
  private setDraftValue(path: string[], value: Object): void {
    const dr: Record<string, Object> | null = this.draft;
    if (dr === null) {
      return;
    }
    const next: Record<string, Object> = deepCopySettings(dr);
    assignSettingsPath(next, path, value);
    this.draft = next;
    this.dirty = true;
  }

  // array/number 原文输入：解析成功才写工作副本（失败保留上次有效值；保存前复核拦截）
  private onTreeFieldText(path: string[], raw: string): void {
    const key: string = path.join('.');
    const next: Record<string, string> = {};
    for (const k of Object.keys(this.fieldTexts)) {
      next[k] = this.fieldTexts[k];
    }
    next[key] = raw;
    this.fieldTexts = next;
    const dr: Record<string, Object> | null = this.draft;
    if (dr === null) {
      return;
    }
    const value: Object | null = getSettingsAtPath(dr, path);
    const trimmed: string = raw.trim();
    if (value !== null && Array.isArray(value)) {
      if (trimmed.length === 0) {
        const emptyArr: Object[] = [];
        const empty: Object = emptyArr;
        this.setDraftValue(path, empty);
      } else {
        try {
          const parsed: Object = JSON.parse(trimmed);
          if (Array.isArray(parsed)) {
            this.setDraftValue(path, parsed);
          }
        } catch (e) {
          // 非法 JSON：保留上次有效值
        }
      }
    } else if (typeof value === 'number' || value === null) {
      // 未设置目录 number 字段（value=null 空态）同样：解析成功才写
      if (trimmed.length > 0) {
        const n: number = Number(trimmed);
        if (!isNaN(n) && Number.isFinite(n)) {
          const val: Object = n;
          this.setDraftValue(path, val);
        }
      }
    }
  }

  // 顶层分组未保存改动键集（插件 secDirty 口径）——draft 叶子级 diff
  // ∪ 密钥字段顶层键（redacted 被 diff 跳过，但已输值即改动）∪ model 专行改动。
  // 树 draft 已摘顶层 model 键 → base 同摘，避免 model 假脏
  private dirtyTopKeys(): string[] {
    const out: string[] = [];
    const base: Record<string, Object> | null = this.settings;
    const dr: Record<string, Object> | null = this.draft;
    if (base !== null && dr !== null) {
      const baseNoModel: Record<string, Object> = {};
      for (const k of Object.keys(base)) {
        if (k !== 'model') {
          baseNoModel[k] = base[k];
        }
      }
      const diff: Record<string, Object> = diffSettings(baseNoModel, dr);
      for (const k of Object.keys(diff)) {
        out.push(k);
      }
      for (const sk of Object.keys(this.secrets)) {
        if (this.secrets[sk].length > 0) {
          const top: string = sk.split('.')[0];
          if (out.indexOf(top) < 0) {
            out.push(top);
          }
        }
      }
    }
    if (base !== null && this.modelName !== settingsModelName(base)) {
      if (out.indexOf('model') < 0) {
        out.push('model');
      }
    }
    return out;
  }

  // 树编辑依赖袋（每渲染构建；写回闭包捕获壳活状态，treeGen 拼 ForEach key）
  private treeCtx(): CcliTreeCtx {
    const ctx: CcliTreeCtx = new CcliTreeCtx();
    ctx.treeGen = this.treeGen;
    ctx.cli = this.selected;
    ctx.dirtyTopKeys = this.dirtyTopKeys();
    ctx.readOnly = this.readOnly;
    ctx.isDark = this.isDark;
    ctx.fieldTexts = this.fieldTexts;
    ctx.secrets = this.secrets;
    ctx.collapsedGroups = this.collapsedGroups;
    ctx.onString = (path: string[], v: string): void => {
      const val: Object = v;
      this.setDraftValue(path, val);
    };
    ctx.onSecret = (path: string[], v: string): void => {
      const k: string = path.join('.');
      const next: Record<string, string> = {};
      for (const sk of Object.keys(this.secrets)) {
        next[sk] = this.secrets[sk];
      }
      next[k] = v;
      this.secrets = next;
      this.dirty = true;
    };
    ctx.onBool = (path: string[], v: boolean): void => {
      const val: Object = v;
      this.setDraftValue(path, val);
    };
    ctx.onFieldText = (path: string[], v: string): void => {
      this.onTreeFieldText(path, v);
    };
    ctx.onToggle = (path: string[]): void => {
      const k: string = path.join('.');
      const cur: boolean | undefined = this.collapsedGroups[k];
      const isCollapsed: boolean = cur !== undefined ? cur : false;
      const next: Record<string, boolean> = {};
      for (const gk of Object.keys(this.collapsedGroups)) {
        next[gk] = this.collapsedGroups[gk];
      }
      next[k] = !isCollapsed;
      this.collapsedGroups = next;
    };
    ctx.onRouteAdd = (path: string[]): void => {
      this.addRouteAt(path);
    };
    ctx.onRouteRemove = (path: string[], index: number): void => {
      this.removeRouteAt(path, index);
    };
    return ctx;
  }

  // ---------- modelProviders 路由卡（结构化 array 特化） ----------

  // 新增路由骨架（插件同款：envKey 按 provider 推荐默认；openai 多 wireApi 字段）
  private routeSkeleton(providerId: string): Record<string, Object> {
    const skel: Record<string, Object> = {};
    skel['id'] = '';
    skel['name'] = '';
    const ek: string | undefined = ROUTE_ENV_KEY[providerId];
    skel['envKey'] = ek !== undefined ? ek : 'API_KEY';
    skel['baseUrl'] = '';
    if (providerId === 'openai') {
      skel['wireApi'] = '';
    }
    return skel;
  }

  // 「＋ 添加模型路由」：追加骨架条目（整数组重赋 → setDraftValue，dirty 联动）
  private addRouteAt(path: string[]): void {
    const dr: Record<string, Object> | null = this.draft;
    if (dr === null) {
      return;
    }
    const cur: Object | null = getSettingsAtPath(dr, path);
    const items: Object[] = Array.isArray(cur) ? cur as Object[] : [];
    const next: Object[] = [];
    for (const it of items) {
      next.push(it);
    }
    next.push(this.routeSkeleton(path.length > 1 ? path[1] : ''));
    const val: Object = next;
    this.setDraftValue(path, val);
  }

  // 路由删除（整数组重赋；单条目不显删除钮=canRemove 门）
  private removeRouteAt(path: string[], index: number): void {
    const dr: Record<string, Object> | null = this.draft;
    if (dr === null) {
      return;
    }
    const cur: Object | null = getSettingsAtPath(dr, path);
    if (!Array.isArray(cur)) {
      return;
    }
    const items: Object[] = cur as Object[];
    const next: Object[] = [];
    for (let i: number = 0; i < items.length; i++) {
      if (i !== index) {
        next.push(items[i]);
      }
    }
    const val: Object = next;
    this.setDraftValue(path, val);
  }

  // ---------- 安装 / 卸载（1.5s 轮询、5min 封顶） ----------

  private stopPoll(): void {
    const pl: CcliTaskPoller | null = this.poller;
    if (pl !== null) {
      pl.stop();
    }
  }

  private async pollTask(cli: string, taskId: string): Promise<void> {
    const pl: CcliTaskPoller | null = this.poller;
    if (pl === null) {
      this.busy = false;
      return;
    }
    await pl.poll(cli, taskId);
  }

  private async runInstall(cli: string, action: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy || this.readOnly) {
      return;
    }
    this.selected = cli;
    this.busy = true;
    this.setMsg('', '');
    try {
      const tag: string = this.versionTag.trim();
      const version: string = (action === 'install' && tag.length > 0) ? tag : '';
      const taskId: string = await startCodingCliInstall(c, this.workerName, cli, action, version);
      if (taskId.length > 0) {
        await this.pollTask(cli, taskId);
      } else {
        this.busy = false;
        this.setMsg('err', t($r('app.string.at_ccli_no_task_id')));
      }
    } catch (e) {
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const st: number = httpStatusOf(err);
      if (st === 403) {
        this.readOnly = true;
        this.setMsg('err', t($r('app.string.at_ccli_readonly')));
      } else if (st === 409) {
        this.setMsg('err', t($r('app.string.at_ccli_task_running')));
      } else if (st === 503) {
        this.setMsg('err', t($r('app.string.at_ccli_not_embedded')));
      } else if (st === 502) {
        this.setMsg('err', t($r('app.string.at_ccli_unreachable')));
      } else {
        this.setMsg('err', err.message);
      }
      this.busy = false;
    }
  }

  // 卸载二次确认（确认后走 runInstall 'uninstall'）
  private confirmUninstall(cli: string): void {
    this.confirmDialog(t($r('app.string.at_ccli_uninstall_title')),
      t($r('app.string.at_ccli_uninstall_body')).replace('{cli}', codingCliLabel(cli)),
      t($r('app.string.common_cancel')), t($r('app.string.at_ccli_uninstall_title')),
      $r('app.color.status_error'), (): void => {
        void this.runInstall(cli, 'uninstall');
      });
  }

  // 场景 preset 套用（依赖袋打包后交 CcliOps；建议卡只生成清单不自动执行）
  private applyPreset(preset: CodingCliPreset): void {
    const ctx: CcliApplyCtx = new CcliApplyCtx();
    ctx.conn = this.conn;
    ctx.workerName = this.workerName;
    ctx.selected = this.selected;
    ctx.settingsOpen = this.settingsOpen;
    ctx.busy = this.busy;
    ctx.readOnly = this.readOnly;
    ctx.setMsg = (kind: string, text: string): void => {
      this.setMsg(kind, text);
    };
    ctx.setBusy = (busy: boolean): void => {
      this.busy = busy;
    };
    ctx.setReadOnly = (readOnly: boolean): void => {
      this.readOnly = readOnly;
    };
    ctx.setAppliedPreset = (id: string): void => {
      this.appliedPreset = id;
    };
    ctx.setSuggestion = (sug: CodingCliPreset | null): void => {
      this.suggestion = sug;
    };
    ctx.onLoaded = async (): Promise<void> => {
      await this.loadSettings(this.selected);
    };
    ctx.onChanged = (): void => {
      this.onChanged();
    };
    void ccliApplyPreset(ctx, preset);
  }

  private setMsg(kind: string, text: string): void {
    this.msgKind = kind;
    this.msgText = text;
  }

  // ---------- 参袋构建（每渲染打包值+回调交 worker-ccli/ builder） ----------

  private makeEditorParam(): CcliEditorParam | null {
    if (!this.settingsOpen || this.settings === null) {
      return null;
    }
    const p: CcliEditorParam = new CcliEditorParam();
    p.selected = this.selected;
    // 已知坑告警（选中 CLI 词条直取）
    const warn: string | undefined = CODING_CLI_WARNINGS[this.selected];
    p.warningText = warn !== undefined ? warn : '';
    // 废弃字段检测（qwen-code only；以本卡已载 settings 为源）
    if (this.selected === 'qwen-code') {
      const dep: string[] = qwenDeprecatedAuthFields(this.settings);
      if (dep.length > 0) {
        p.deprecatedAuth = t($r('app.string.at_ccli_deprecated_auth'))
          .replace('{fields}', dep.join(', '));
      }
    }
    p.readOnly = this.readOnly;
    p.isDark = this.isDark;
    p.modelName = this.modelName;
    p.modelIsCustom = ccliModelIsCustom(this.modelName, this.modelUnion.candidates,
      this.modelUnion.gatewayLoaded);
    if (ccliModelDropdownVisible(this.modelUnion.candidates, this.modelUnion.gatewayLoaded)) {
      p.modelOptions = modelSelectLabels(this.modelUnion.options, this.modelUnion.candidates)
        .map((lb: string): SelectOption => {
          return { value: lb };
        });
    }
    p.modelSelectValue = ccliModelSelectValue(this.modelName, this.modelUnion.candidates);
    p.modelVerdictVisible = ccliModelVerdictVisible(this.modelName, this.modelUnion.candidates,
      this.modelUnion.gatewayLoaded);
    if (p.modelVerdictVisible) {
      const mv: ModelVerdict = ccliModelVerdict(this.modelName, this.modelUnion.candidates);
      p.modelVerdictText = modelVerdictText(mv, this.modelName, this.modelUnion.candidates);
      p.modelVerdictIsError = mv.level === 'error';
    }
    p.draft = this.draft;
    // 顶层条目 = draft 键（排 model——模型由专行统一管理，
    // 插件 hideModel 渲染口径）+ 目录补键（文件未设置项 → 空态控件）
    const entries: CcliTopEntry[] = [];
    const dr: Record<string, Object> | null = this.draft;
    if (dr !== null) {
      for (const k of Object.keys(dr)) {
        if (k !== 'model') {
          entries.push(new CcliTopEntry(k, true));
        }
      }
    }
    const drKeys: string[] = [];
    for (const e of entries) {
      drKeys.push(e.key);
    }
    const catKeys: string[] = ccliCatalogTopKeys(this.selected, drKeys);
    for (const k of catKeys) {
      entries.push(new CcliTopEntry(k, false));
    }
    p.topEntries = entries;
    // 空配置引导（插件两分支：seed 预填表单 / 无配置文件提示）
    const baseEmpty: boolean = this.settings !== null && Object.keys(this.settings).length === 0;
    const draftNonEmpty: boolean = dr !== null && Object.keys(dr).length > 0;
    if (baseEmpty && draftNonEmpty) {
      p.emptyHint = t($r('app.string.at_ccli_empty_form'));
    } else if (baseEmpty) {
      p.emptyHint = t($r('app.string.at_ccli_no_file'));
    }
    const seed2: CcliSeed | null = ccliSeedOf(this.selected);
    p.patchPlaceholder = seed2 !== null ? seed2.patchPlaceholder : '';
    p.ctx = this.treeCtx();
    // JSON 预览（draft 叠加模型专行当前值；与提交口径一致的所见即所得）
    p.previewJson = ccliPreviewDraftJson(this.draft, this.settings, this.modelName,
      this.selected === 'qwen-code');
    p.advOpen = this.advOpen;
    p.jsonPatch = this.jsonPatch;
    p.busy = this.busy;
    p.dirty = this.dirty;
    p.onModelText = (v: string): void => {
      this.modelName = v;
      this.dirty = true;
    };
    p.onSelectCandidate = (index: number): void => {
      const v: string = modelCandidateAt(this.modelUnion.options, this.modelUnion.candidates, index);
      if (v.length > 0) {
        this.modelName = v;
        this.dirty = true;
      }
    };
    p.onToggleAdv = (): void => {
      this.advOpen = !this.advOpen;
    };
    p.onPatchText = (v: string): void => {
      this.jsonPatch = v;
      this.dirty = true;
    };
    p.onSave = (): void => {
      this.saveSettings();
    };
    return p;
  }

  private makePresetParam(): PresetRowParam {
    const p: PresetRowParam = new PresetRowParam();
    p.selected = this.selected;
    let installed: boolean = false;
    for (const it of this.items) {
      if (it.cli === p.selected) {
        installed = it.installed;
        break;
      }
    }
    p.installed = installed;
    p.appliedPreset = this.appliedPreset;
    p.busy = this.busy;
    p.readOnly = this.readOnly;
    p.isDark = this.isDark;
    p.onApply = (preset: CodingCliPreset): void => {
      this.applyPreset(preset);
    };
    return p;
  }

  private makeSuggestionParam(): SuggestionParam {
    const p: SuggestionParam = new SuggestionParam();
    p.suggestion = this.suggestion;
    return p;
  }

  private panelBody(): PanelBodyParam {
    const p: PanelBodyParam = new PanelBodyParam();
    p.isDark = this.isDark;
    p.loadState = this.loadState;
    p.loadError = this.loadError;
    p.items = this.items;
    p.readOnly = this.readOnly;
    p.selected = this.selected;
    p.versionTag = this.versionTag;
    p.settingsOpen = this.settingsOpen;
    p.settings = this.settings;
    p.latestInfos = this.latestInfos;
    p.busy = this.busy;
    p.msgKind = this.msgKind;
    p.msgText = this.msgText;
    p.probedAt = this.probedAt;
    p.editor = this.makeEditorParam();
    p.preset = this.makePresetParam();
    p.suggestion = this.makeSuggestionParam();
    p.onCollapse = (): void => {
      this.collapse();
    };
    p.onCheckUpdates = (): void => {
      this.checkUpdates();
    };
    p.onRefresh = (): void => {
      void this.load();
    };
    p.onReprobe = (): void => {
      void this.load();
    };
    p.onRetry = (): void => {
      void this.load();
    };
    p.onVersionText = (v: string): void => {
      this.versionTag = v;
    };
    p.onItemSelect = (cli: string): void => {
      this.selected = cli;
      this.setMsg('', '');
    };
    p.onEditSettings = (cli: string): void => {
      void this.loadSettings(cli);
    };
    p.onUpgrade = (cli: string): void => {
      void this.runInstall(cli, 'install');
    };
    p.onUninstall = (cli: string): void => {
      this.confirmUninstall(cli);
    };
    p.onInstall = (cli: string): void => {
      void this.runInstall(cli, 'install');
    };
    return p;
  }

  // 折叠态头行参袋（展开回调回壳）
  private collapsedParam(): CollapsedHeaderParam {
    const p: CollapsedHeaderParam = new CollapsedHeaderParam();
    p.onExpand = (): void => {
      this.expand();
    };
    return p;
  }

  private runtimeGated(): boolean {
    const r: string = this.runtime.trim().toLowerCase();
    return r.length > 0 && r !== 'qwenpaw';
  }

  build() {
    Column() {
      if (!this.open && !this.sheet) {
        ccliCollapsedHeader(this.collapsedParam())
      } else {
        if (this.runtimeGated()) {
          Text(`${t($r('app.string.at_ccli_bridge_only'))}（${this.runtime}）`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .padding({ left: 10, right: 10, bottom: 6 })
            .wordBreak(WordBreak.BREAK_ALL)
        }
        // loadState 直接用于 build() 条件 → ArkUI 追踪 @State 变更 → 强制重渲染
        // （@Builder 通过对象参数不追踪内部属性，必须在此处用 if/else 切分支）
        if (this.loadState === 'loading') {
          Text(t($r('app.string.at_ccli_probing')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        } else {
          ccliPanelBody(this.panelBody())
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: this.sheet ? 0 : 8, left: this.sheet ? 0 : 22 })
  }
}
