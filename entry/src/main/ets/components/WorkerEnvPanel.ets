/*
 * WorkerEnvPanel.ets —— per-Worker 环境变量 + 网关探测面板（Web
 * components/WorkerEnvPanel.tsx（上游 AgentTeams 1.2.5 #1306）1:1 移植；
 * 参照源只读；App 单 Worker 上下文）。
 *
 * 行为保持拆分：本文件 = 面板壳（唯一 @State 事实源）+ 全部逻辑方法
 * （惰性加载 / env 整块替换保存 / 修复网关授权 / runtime-env 懒拉 /
 * 网关探测）+ L2 遮蔽门；三区渲染 + 流式快捷编辑子组件移入
 * components/worker-env/*（@Prop 状态上提 + 回调回本壳逻辑方法，
 * 段组件同款同步模型）；判据/过滤/错误映射纯核移 services/worker-env/
 * envCore。对外 props（workerName/l1/runtime/embedded/sheet/sheetTitle/
 * sheetOnClose/onChanged）与渲染结构、交互口径不变。
 *
 * 契约（上游 v1.2.5 源码实读口径，参照头注释同款）：
 * - env 读：GET /workers/{name} 回 env + envEditable。仅 L2 被遮蔽（env=nil、
 *   envEditable=false）→ 不渲染本面板（不显空占位）；字段缺失（旧 Controller
 *   无字段 / 列表投影丢字段）→ 照常渲染、面板内降级（Web
 *   WorkerEnvPanel.tsx:373-376 `envEditable === false` return null 同）。
 *   ⚠️ 实盘勘误：detail GET 实际不回显 env（写路径 PUT 可用）→ 自定义变量
 *   区读到空 ≠ 未配置；「实际生效值」正源 = 运行时环境区（容器 PID 1）。
 *   Controller 不回显已保存自定义变量 → 空态区「注意」提示保留（同位同文案）。
 * - #1477 写前读门：loading → info 条「正在读取 Worker 配置…」+ 写控件
 *   disabled；error → error 条「读取 Worker 配置失败（{detail}）」+ 重试
 *   （不自动重试防循环）；未 ready 禁止提交（整块替换语义下盲写 = 清掉
 *   未知存量 env；禁列表行兜底）。
 * - env 写：PUT /workers/{name} 带 env = 整块替换（不发键=不动；{}=清空
 *   全部）。键须 ^[A-Za-z_][A-Za-z0-9_]*$；保留键 → 400；L2 → 403（内联
 *   at_env_err_403，Web save catch 403 分支同）。清空全部 = 二次确认
 *   （Web Modal.confirm → 仓内 AlertDialog 同家族）。
 * - 网关探测：POST /workers/{name}/gateway-probe {kind, server?} → 200
 *   {success, message, latencyMs, consumer, kind}；403 无权限 / 409 未设模型
 *   或身份不可用 / 501 provider 不支持 / 503 gateway 未配置 = 显式错误码照
 *   实呈现（不吞）。服务端只用 CRD 已持久化端点 + worker 持久身份拨号，
 *   前端不传 URL/token（无提权面）。
 * - 修复网关授权：POST /gateway/consumers/worker-{name}/bind（幂等，204）——
 *   Consumer 授权丢失 / 探测 403 时重新授权；403 无权限 / 404、501 老控制器
 *   无该端点 / 其余通用失败（Web repairGatewayAuth 四分支 1:1，仓口径
 *   antd.message → setMsg 内联）。
 * - 流式超时快捷编辑（components/worker-env/StreamTimeoutQuickEdit，Web
 *   同名组件 1:1）：stream 组两字段热生效无需重启；调用方门
 *   !runtimeGated(runtime)（Web isQwenpawOnlyDisabled 同义函数）+ 组件内
 *   l1 兜底；预填 = runtime-env 实读（仅非 masked 非空）；保存 = llmFields
 *   两键 trim → PUT → fresh 回读推 values（baseline 不推进，Web 1:1）。
 *
 * 三区（Web 同序）：① 自定义变量（env 整块替换编辑）② 运行时环境
 * （runtime-env 只读：来源分组过滤 / 刷新 / 显示明文 + 流式超时快捷编辑）
 * ③ 网关探测（model/mcp 两路 + 修复网关授权）。
 *
 * 交互口径（段头家族，WorkerMcpPanel 同款）：惰性加载（首次展开才拉）、
 * setMsg 内联提示（不用真 toast）、embedded 家族（嵌入模式：隐藏自身段头，卡片
 * 外框/缩进 margin 由容器接管；embedded 保留头部 重置/保存 动作行——Web
 * sheet 模式同款）。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import {
  WorkerInfo, McpServerInfo, EnvRow, GatewayProbeResult, WorkerRuntimeEnvInfo,
  WorkerUpdatePayload, TeamMutResult,
  fetchWorkerRecord, fetchWorkerRuntimeEnv,
  probeWorkerGateway, bindWorkerGatewayConsumer,
  cleanEnvRows, validateEnvKey, updateWorker
} from '../services/AtTeam';
import { hostContext } from '../services/HostContext';
import { DialogFrame } from './DialogFrame';
import {
  envMapsEqualOf, httpDetailMsgOf, probeErrTextOf, repairErrDetailOf,
  RTE_GROUP_ORDER
} from '../services/worker-env/envCore';
import {
  EnvCollapsedHeader, EnvHeaderActions, EnvDetailLoadingStrip,
  EnvDetailErrorStrip, EnvMsgStrip
} from './worker-env/EnvStrips';
import { EnvCustomVarsSection } from './worker-env/EnvCustomVarsSection';
import { EnvRuntimeSection } from './worker-env/EnvRuntimeSection';
import { EnvProbeSection } from './worker-env/EnvProbeSection';

@Component
export struct WorkerEnvPanel {
  workerName: string = '';
  // 保存成功后回调（TeamPage loadAll 刷新 worker 详情侧）
  onChanged: () => void = (): void => {};
  // L1 账号（controller token）：流式超时快捷编辑仅 L1 渲染（Web l1 1:1）
  l1: boolean = false;
  // Worker runtime：流式快捷编辑门（Web isQwenpawOnlyDisabled(worker.runtime)
  // 1:1 → 仓内 runtimeGated 同义函数）
  runtime: string = '';
  // 嵌入模式（Web WorkerResourcePanel 嵌入同语义）：true = 宿主于资源管理
  // 容器「环境」页签——隐藏自身段头（容器页签即标题），卡片外框/缩进 margin
  // 由容器接管（避免双框），保留头部 重置/保存 动作行（Web sheet 同语义）。
  // 默认 false = 原独立挂载行为不变。
  embedded: boolean = false;
  // 弹窗承载（Web WorkerEnvPanel sheet 同语义）：打开即展开、隐藏收起抓手；
  // 默认 false = 原内联折叠卡片行为不变。sheet=true 时本面板自持 DialogFrame
  // （重置/保存经 titleAction 进标题栏——dirty/detailReady 在本面板 @State，
  // 宿主 build 期读不到子组件状态；HumanFilesTrashPanel 同先例）
  @Prop sheet: boolean = false;
  // sheet=true 时的标题栏文案（宿主卡片标题）
  sheetTitle: string = '';
  // sheet=true 时标题栏 ✕ 的关闭回调（宿主关卡片）
  sheetOnClose: () => void = (): void => {};

  @State open: boolean = false;
  // 'loading' | 'ready' | 'error'（#1477 detailState 同义；App 无 idle——
  // 展开即拉，未展开走折叠头不渲染主体）
  @State loadState: string = 'loading';
  @State loadError: string = '';
  // detail 记录（env 门 + 探测 model/MCP 源；默认空记录 = 未加载）
  @State worker: WorkerInfo = new WorkerInfo();
  // 自定义变量草稿行（整体重赋触发重渲染，MCP 面板 draft 同款口径）
  @State rows: EnvRow[] = [];
  @State newKey: string = '';
  @State newValue: string = '';
  @State addErr: string = '';
  @State saving: boolean = false;
  @State msgKind: string = '';   // '' | 'ok' | 'err'
  @State msgText: string = '';
  // 网关探测（model/mcp 两路各自 busy；结果单行可关）
  @State probeBusy: string = '';   // '' | 'model' | 'mcp'
  @State probeMcpSel: string = '';
  @State probeResOk: boolean = false;
  @State probeResText: string = '';
  @State probeResSub: string = '';
  // 修复网关授权（Web authBusy 1:1）
  @State authBusy: boolean = false;
  // 运行时环境（runtime-env 只读；懒拉——有 exec 成本，首次展开才拉）
  @State rteOpen: boolean = false;
  @State rte: WorkerRuntimeEnvInfo = new WorkerRuntimeEnvInfo();
  @State rteLoaded: boolean = false;
  @State rteLoading: boolean = false;
  @State rteError: string = '';
  // 运行时环境过滤（Web rteQuery/rteGroup/rteReveal 1:1）
  @State rteQuery: string = '';
  @State rteGroup: string = 'all';   // 'all' | 'qwenpaw' | 'platform' | 'other'
  @State rteReveal: boolean = false;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  // 本地基准 env（初始 = detail 读回；保存后 = 当前提交值——PUT 响应无 body，
  // Web resp.env ?? current 同口径；防 admin 缓存滞后窗口 dirty 误挂）
  private baseEnv: Record<string, string> = {};
  private conn: AtConnection | null = null;
  // 惰性加载：加载一次后不重拉（保留编辑态；MCP 面板 loadedRef 同款）
  private loaded: boolean = false;
  private cancelled: boolean = false;
  private themeListener: ThemeListener | null = null;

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
    void this.initPanel();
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

  // 初始化：conn 就绪后（refreshConnection 为 async，aboutToAppear 内同步
  // expand 会取到 null 直接空返回）——embedded 模式页签首挂即显，走原
  // expand 惰性加载路径（Web WorkerResourcePanel 懒挂载首显才取数同语义）
  private async initPanel(): Promise<void> {
    await this.refreshConnection();
    if ((this.embedded || this.sheet) && !this.cancelled) {
      this.expand();
    }
  }

  // ---------- 加载（惰性） ----------

  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.loadState = 'loading';
    this.loadError = '';
    this.setMsg('', '');
    try {
      const w: WorkerInfo = await fetchWorkerRecord(c, this.workerName);
      if (this.cancelled) {
        return;
      }
      this.worker = w;
      // 基准 = detail 读回（实盘勘误：Controller 不回显 env → 通常 {}，
      // ≠ 未配置——生效正源 = 运行时环境区）
      this.baseEnv = w.env;
      this.rows = this.mapToRows(w.env);
      // MCP 探测选择器初始 = 首个（Web probeMcpSel 初始同）
      this.probeMcpSel = w.mcpServers.length > 0 ? w.mcpServers[0].name : '';
      this.loaded = true;
      this.loadState = 'ready';
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      // Web httpErrorDetail 1:1：'HTTP {code}: {detail}' 取 detail 段；
      // 无 detail = 原始 message（人话，不裸 HTTP 码）
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const detail: string = httpDetailMsgOf(err);
      this.loadError = detail.length > 0 ? detail : err.message;
      this.loadState = 'error';
    }
  }

  private expand(): void {
    this.open = true;
    // 惰性：首次展开才拉（折叠态不发起 GET；Web 懒拉同款）
    if (!this.loaded) {
      void this.load();
    }
  }

  private collapse(): void {
    this.open = false;
  }

  // L2 遮蔽门（Web WorkerEnvPanel.tsx:373-376 `envEditable === false`
  // return null 1:1）：仅 ready 且显式 false 不渲染（不显空占位）；字段
  // 缺失（旧 Controller / 列表投影）照常渲染、面板内降级
  private l2Hidden(): boolean {
    return this.loadState === 'ready'
      && this.worker.envEditableSet
      && this.worker.envEditable === false;
  }

  // 写控件门（Web detailState === 'ready' 1:1）：detail 加载成功才允许
  // 写（#1477 写前读门；loading/error 全禁）
  private detailReady(): boolean {
    return this.loadState === 'ready' && !this.l2Hidden();
  }

  // ---------- 自定义变量（env 整块替换编辑） ----------

  private mapToRows(m: Record<string, string>): EnvRow[] {
    const out: EnvRow[] = [];
    const keys: string[] = Object.keys(m);
    for (const k of keys) {
      const r: EnvRow = new EnvRow();
      r.key = k;
      r.value = m[k] ?? '';
      out.push(r);
    }
    return out;
  }

  private currentMap(): Record<string, string> {
    return cleanEnvRows(this.rows);
  }

  // diff 检测（与基准相同 → 保存禁用；Web `dirty = !sameMap(...)` 同）
  private dirty(): boolean {
    return !envMapsEqualOf(this.baseEnv, this.currentMap());
  }

  // 添加行（Web addRow 同款）：validateEnvKey 三项 + 重复检测（UI 层——
  // 需行上下文，非纯函数职责）；非法 → 行内红字拦截（addErr）
  private addRow(): void {
    const k: string = this.newKey.trim();
    const reason: string | null = validateEnvKey(k);
    if (reason === 'empty') {
      this.addErr = t($r('app.string.at_env_err_empty_key'));
      return;
    }
    if (reason === 'format') {
      this.addErr = t($r('app.string.at_env_err_bad_key'));
      return;
    }
    if (reason === 'reserved') {
      this.addErr = tf($r('app.string.at_env_err_reserved'), k);
      return;
    }
    let dup: boolean = false;
    for (const r of this.rows) {
      if (r.key === k) {
        dup = true;
        break;
      }
    }
    if (dup) {
      this.addErr = tf($r('app.string.at_env_err_dup'), k);
      return;
    }
    const next: EnvRow[] = [];
    for (const r of this.rows) {
      next.push(r);
    }
    const nr: EnvRow = new EnvRow();
    nr.key = k;
    nr.value = this.newValue;
    next.push(nr);
    this.rows = next;
    this.newKey = '';
    this.newValue = '';
    this.addErr = '';
  }

  private removeRow(index: number): void {
    const next: EnvRow[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      if (i !== index) {
        next.push(this.rows[i]);
      }
    }
    this.rows = next;
    this.setMsg('', '');
  }

  // 重置（Web resetEdits 同款）：草稿回基准，清加行/通知
  private resetEdits(): void {
    this.rows = this.mapToRows(this.baseEnv);
    this.newKey = '';
    this.newValue = '';
    this.addErr = '';
    this.setMsg('', '');
  }

  // 保存（Web save 1:1）：dirty 门 → #1477 写前读门（未 ready 禁提交 +
  // 人话提示）→ 清空全部 = 明示二次确认（整块替换语义下这是删除操作；
  // Web Modal.confirm 同语义 → 仓内 AlertDialog 同家族）
  private save(): void {
    if (this.saving || !this.dirty()) {
      return;
    }
    if (this.loadState !== 'ready') {
      if (this.loadState === 'error') {
        this.setMsg('err',
          tf($r('app.string.at_env_detail_retry'), this.loadError));
      } else {
        this.setMsg('err', t($r('app.string.at_env_detail_loading')));
      }
      return;
    }
    const baseKeys: string[] = Object.keys(this.baseEnv);
    // Record 无数组 .length（索引签名会把它推断成 string 值）→ Object.keys 计数
    if (baseKeys.length > 0 && Object.keys(this.currentMap()).length === 0) {
      this.confirmClearAll((): void => {
        void this.doSave();
      });
      return;
    }
    void this.doSave();
  }

  private confirmClearAll(onOk: () => void): void {
    this.getUIContext().showAlertDialog({
      title: t($r('app.string.at_env_clear_q')),
      message: t($r('app.string.at_env_clear_msg')),
      autoCancel: true,
      buttons: [
        {
          value: t($r('app.string.common_cancel')),
          fontColor: $r('app.color.text_secondary'),
          action: (): void => {}
        },
        {
          value: t($r('app.string.at_env_clear_ok')),
          fontColor: accentColor(this.isDark),
          action: (): void => {
            onOk();
          }
        }
      ]
    });
  }

  private async doSave(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.saving) {
      return;
    }
    this.saving = true;
    this.setMsg('', '');
    try {
      // 整块替换（hasEnv=true 发 env 键；{} = 清空全部）
      const current: Record<string, string> = cleanEnvRows(this.rows);
      const p: WorkerUpdatePayload = new WorkerUpdatePayload();
      p.hasEnv = true;
      p.env = current;
      const r: TeamMutResult = await updateWorker(c, this.workerName, p);
      if (this.cancelled) {
        return;
      }
      if (!r.ok) {
        // 403 = Controller 拒绝当前角色（L2；mutate failText 归一 'HTTP 403: ...'）
        // → 内联提示（Web save catch 403 分支同款）
        if (r.failText.startsWith('HTTP 403')) {
          this.setMsg('err', t($r('app.string.at_env_err_403')));
        } else {
          this.setMsg('err', r.failText.length > 0 ? r.failText : t($r('app.string.at_env_save_failed')));
        }
        return;
      }
      // 服务端已接受 = 新值 → 基准推进 + 草稿同步（Web setBaseEnv(saved) 同；
      // PUT 响应无 env 回显 → current 即权威）
      this.baseEnv = current;
      this.rows = this.mapToRows(current);
      this.newKey = '';
      this.newValue = '';
      this.addErr = '';
      this.setMsg('ok', t($r('app.string.at_env_saved_ok')));
      this.onChanged();
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      this.setMsg('err', e instanceof Error ? e.message : String(e));
    } finally {
      this.saving = false;
    }
  }

  private setMsg(kind: string, text: string): void {
    this.msgKind = kind;
    this.msgText = text;
  }

  private clearMsg(): void {
    this.setMsg('', '');
  }

  // ---------- 修复网关授权（Web repairGatewayAuth 1:1） ----------

  private repairGatewayAuth(): void {
    if (this.authBusy) {
      return;
    }
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    this.authBusy = true;
    void this.doRepair(c);
  }

  private async doRepair(c: AtConnection): Promise<void> {
    try {
      const r: TeamMutResult = await bindWorkerGatewayConsumer(c, this.workerName);
      if (this.cancelled) {
        return;
      }
      if (r.ok) {
        this.setMsg('ok', tf($r('app.string.at_env_repair_ok'), this.workerName));
      } else if (r.failText.startsWith('HTTP 403')) {
        this.setMsg('err', t($r('app.string.at_env_repair_403')));
      } else if (r.failText.startsWith('HTTP 404') || r.failText.startsWith('HTTP 501')) {
        this.setMsg('err', t($r('app.string.at_env_repair_unsupported')));
      } else {
        const err: Error = new Error(r.failText);
        this.setMsg('err', tf($r('app.string.at_env_repair_failed'), repairErrDetailOf(err)));
      }
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      this.setMsg('err', tf($r('app.string.at_env_repair_failed'), repairErrDetailOf(err)));
    } finally {
      this.authBusy = false;
    }
  }

  // Web loadRte(reveal) 1:1：reveal 敏感键明文（默认脱敏）；fresh=true
  // 绕 120s 缓存（保存后回读路径）
  private async loadRte(fresh: boolean, reveal: boolean): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.rteLoading) {
      return;
    }
    this.rteLoading = true;
    this.rteError = '';
    this.rteReveal = reveal;
    try {
      const r: WorkerRuntimeEnvInfo | null =
        await fetchWorkerRuntimeEnv(c, this.workerName, fresh, reveal);
      if (this.cancelled) {
        return;
      }
      if (r === null) {
        this.rteError = t($r('app.string.at_env_rte_unavailable'));
      } else {
        this.rte = r;
        this.rteLoaded = true;
      }
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      // Web `httpErrorDetail(e) || tr('读取运行时环境失败')` 1:1
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const detail: string = httpDetailMsgOf(err);
      this.rteError = detail.length > 0
        ? detail
        : (err.message.length > 0 ? err.message : t($r('app.string.at_env_rte_unavailable')));
    } finally {
      this.rteLoading = false;
    }
  }

  private toggleRte(): void {
    this.rteOpen = !this.rteOpen;
    // 首次展开 → 懒拉（Web useEffect `rteOpen && !rte && !rteLoading` 1:1；
    // 失败后再次展开重拉——rteLoaded 仅在成功置位）
    if (this.rteOpen && !this.rteLoaded && !this.rteLoading) {
      void this.loadRte(false, this.rteReveal);
    }
  }

  // Web `rte && rte.env.some(e => e.sensitive)` 1:1（无敏感键不显复选框）
  private hasSensitive(): boolean {
    for (const e of this.rte.env) {
      if (e.sensitive) {
        return true;
      }
    }
    return false;
  }

  // ---------- 网关探测 ----------

  private setProbeRes(ok: boolean, text: string, sub: string): void {
    this.probeResOk = ok;
    this.probeResText = text;
    this.probeResSub = sub;
  }

  private clearProbeRes(): void {
    this.probeResText = '';
    this.probeResSub = '';
    this.probeResOk = false;
  }

  private async probe(kind: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.probeBusy.length > 0) {
      return;
    }
    let server: string = kind === 'mcp' ? this.probeMcpSel : '';
    if (kind === 'mcp') {
      // 选择器值失效（数据源更新后无此端点）→ 回退首个（Web probeMcpSel
      // 初始首个 + onChange 跟随同意图）
      const list: McpServerInfo[] = this.worker.mcpServers;
      let found: boolean = false;
      for (const m of list) {
        if (m.name === server) {
          found = true;
          break;
        }
      }
      if (!found && list.length > 0) {
        server = list[0].name;
      }
    }
    if (kind === 'mcp' && server.length === 0) {
      this.setProbeRes(false, t($r('app.string.at_env_probe_no_server')), '');
      return;
    }
    this.probeBusy = kind;
    this.setProbeRes(false, '', '');
    try {
      const r: GatewayProbeResult = await probeWorkerGateway(c, this.workerName, kind, server);
      if (this.cancelled) {
        return;
      }
      const text: string = r.message.length > 0
        ? r.message
        : t(r.success ? $r('app.string.at_env_probe_ok') : $r('app.string.at_env_probe_failed'));
      // Web sub = `{consumer} · {ms} ms`（缺省 — 占位）
      const sub: string = tf($r('app.string.at_env_probe_sub'),
        r.consumer.length > 0 ? r.consumer : '—', String(r.latencyMs));
      this.setProbeRes(r.success, text, sub);
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      this.setProbeRes(false, probeErrTextOf(err), '');
    } finally {
      this.probeBusy = '';
    }
  }

  // ---------- UI ----------

  private titleText(): string {
    return t($r('app.string.at_env_title'));
  }

  // 头部动作行参数（Web headerExtra 1:1：重置/保存 disabled =
  // !dirty || detailState !== 'ready'；保存 loading = saving || loading）
  @Builder
  headerActionsBar() {
    EnvHeaderActions({
      showSavingLabel: this.saving || this.loadState === 'loading',
      resetEnabled: this.dirty() && this.detailReady(),
      saveEnabled: this.dirty() && this.detailReady() && !this.saving,
      isDark: this.isDark,
      onReset: (): void => {
        this.resetEdits();
      },
      onSave: (): void => {
        this.save();
      }
    })
  }

  // 面板主体（Web 子序 1:1：写前读门条 → msg → 自定义变量 → Divider →
  // 运行时环境 → Divider → 网关探测；loading/error 也渲染完整三段结构，
  // 写控件经 detailReady() 禁用）
  @Builder
  panelBodyComponent() {
    if (this.loadState === 'loading') {
      EnvDetailLoadingStrip()
    } else if (this.loadState === 'error') {
      EnvDetailErrorStrip({
        loadError: this.loadError,
        onRetry: (): void => {
          this.loaded = false;
          void this.load();
        }
      })
    }
    if (this.msgText.length > 0) {
      EnvMsgStrip({
        msgKind: this.msgKind,
        msgText: this.msgText,
        onClear: (): void => {
          this.clearMsg();
        }
      })
    }
    EnvCustomVarsSection({
      rows: this.rows,
      newKey: this.newKey,
      newValue: this.newValue,
      addErr: this.addErr,
      detailReady: this.detailReady(),
      loading: this.loadState === 'loading',
      onNewKey: (v: string): void => {
        this.newKey = v;
        this.addErr = '';
      },
      onNewValue: (v: string): void => {
        this.newValue = v;
        this.addErr = '';
      },
      onAddRow: (): void => {
        this.addRow();
      },
      onRemoveRow: (i: number): void => {
        this.removeRow(i);
      }
    })
    EnvRuntimeSection({
      workerName: this.workerName,
      l1: this.l1,
      runtime: this.runtime,
      rteOpen: this.rteOpen,
      rteEnv: this.rte.env,
      rteLoaded: this.rteLoaded,
      rteLoading: this.rteLoading,
      rteError: this.rteError,
      rteQuery: this.rteQuery,
      rteGroup: this.rteGroup,
      rteReveal: this.rteReveal,
      hasSensitive: this.hasSensitive(),
      isDark: this.isDark,
      onToggleRte: (): void => {
        this.toggleRte();
      },
      onQuery: (v: string): void => {
        this.rteQuery = v;
      },
      onGroupSelect: (index: number): void => {
        if (index >= 0 && index < RTE_GROUP_ORDER.length) {
          this.rteGroup = RTE_GROUP_ORDER[index];
        }
      },
      onReveal: (v: boolean): void => {
        void this.loadRte(false, v);
      },
      onRefresh: (): void => {
        void this.loadRte(false, this.rteReveal);
      },
      onEnvChanged: (): void => {
        this.onChanged();
      }
    })
    EnvProbeSection({
      workerModel: this.worker.model,
      mcpList: this.worker.mcpServers,
      loadState: this.loadState,
      probeBusy: this.probeBusy,
      probeMcpSel: this.probeMcpSel,
      probeResOk: this.probeResOk,
      probeResText: this.probeResText,
      probeResSub: this.probeResSub,
      authBusy: this.authBusy,
      onProbeModel: (): void => {
        void this.probe('model');
      },
      onProbeMcp: (): void => {
        void this.probe('mcp');
      },
      onMcpSelect: (index: number): void => {
        const list: McpServerInfo[] = this.worker.mcpServers;
        if (index >= 0 && index < list.length) {
          this.probeMcpSel = list[index].name;
        }
      },
      onRepair: (): void => {
        this.repairGatewayAuth();
      },
      onClearRes: (): void => {
        this.clearProbeRes();
      }
    })
  }

  build() {
    if (this.sheet) {
      // 弹窗承载：面板自持 DialogFrame（HumanFilesTrashPanel 先例）：重置/
      // 保存经 titleAction 进标题栏（插件口径——dirty/detailReady 在本面板
      // @State，宿主读不到）；无页签 → 内容区保持 frame 默认 Scroll 包裹。
      // L2 遮蔽（l2Hidden）→ 整面板不渲染（Web return null 1:1）→ frame 亦不渲染
      if (!this.l2Hidden()) {
        DialogFrame({
          title: this.sheetTitle,
          onClose: (): void => {
            this.sheetOnClose();
          },
          titleAction: (): void => {
            this.headerActionsBar()
          },
          content: (): void => {
            this.panelBodyComponent()
          }
        })
      }
    } else {
    Column() {
      if (!this.embedded && !this.open) {
        EnvCollapsedHeader({
          title: this.titleText(),
          onExpand: (): void => {
            this.expand();
          }
        })
      } else if (!this.l2Hidden()) {
        Column({ space: 8 }) {
          if (this.embedded) {
            // embedded：只保留头部动作行（容器页签即标题；Web sheet
            // headerExtra 同语义——去卡片外框/收起抓手/图标/标题）
            Row() {
              this.headerActionsBar()
            }
            .width('100%')
            .justifyContent(FlexAlign.End)
            .alignItems(VerticalAlign.Center)
          } else {
            Row({ space: 6 }) {
              Text('▾')
                .fontSize(10)
                .fontColor($r('app.color.text_tertiary'))
                .onClick((): void => {
                  this.collapse();
                })
              Text(this.titleText())
                .fontSize(UiTokens.fsSecondary)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary_strong'))
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              // count Tag（Web titleExtra 1:1：基准 env 键数；未 ready 时
              // baseEnv 空 → 0，Web 同值）
              Text(`${Object.keys(this.baseEnv).length}`)
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_secondary'))
                .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                .borderRadius(4)
                .border({ width: 1, color: $r('app.color.line') })
              this.headerActionsBar()
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          }
          this.panelBodyComponent()
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        // embedded：卡片外框/内 padding 由容器接管（避免双框，嵌入模式同款）
        .padding(this.embedded ? 0 : 10)
        .borderRadius(this.embedded ? 0 : 8)
        .border({ width: this.embedded ? 0 : 1,
          color: this.embedded ? Color.Transparent : $r('app.color.line') })
        .backgroundColor(this.embedded ? Color.Transparent : $r('app.color.card_bg'))
      }
      // ready && envEditable === false（L2 遮蔽）→ 不渲染（Web return null
      // 1:1；字段缺失 → 照常渲染、面板内降级）
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: this.embedded ? 0 : 8,
      left: this.embedded ? 0 : 22 })
    }
  }
}
