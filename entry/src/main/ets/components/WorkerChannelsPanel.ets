/*
 * WorkerChannelsPanel.ets —— per-Worker 频道接入折叠面板（Web
 * components/WorkerChannels.tsx 761 行移植；参照源只读；端点与表单纯函数
 * 正源 services/AtTeam.ets）。
 *
 * 契约（对齐 Web WorkerChannels.tsx 头注释 + api/domains/worker.ts L35-160）：
 * - 数据面：Controller 频道代理 10 端点（base = /workers/{name}/channels）；
 *   404 = Controller < 频道端点合并版本或无该 Worker 访问权 → 整节版本门占位。
 * - 表单策略（schema 驱动 + 零 per-channel 代码）：
 *   ① 插件频道（schemas 有 config_fields 元数据）→ 按元数据渲染
 *   （label/placeholder/type/secret→密码框，缺失元数据字段补空行）；
 *   ② 内置频道（无 schema 条目）→ 通用 KV 编辑器：类型推断
 *   bool→Toggle / number→数字框 / 凭据键（token/secret/password/… 子串匹配）
 *   →密码框 / 其余→普通框；支持增/删字段行。
 *   凭据不脱敏（设计决策照抄参照：表单回写需已存值；权限靠服务端 L2
 *   限本团队 + 403）。
 * - 写路径三步骤（Web save L357-370 同序）：conflict-check（冲突→二次确认
 *   「仍要保存？」，非硬拦截）→ PUT 全量 → GET 读回校验（关键字段比对，
 *   治 MinIO 丢 secret 类历史故）。
 * - 二维码授权（QwenPaw 同款流程）：GET qrcode → base64 PNG → PixelMap
 *   显示 + 2s status 轮询（单链 setTimeout）→ credentials 非空 → 停轮询 +
 *   自动回填表单 + 成功提示；404 = 频道不支持（提示后不重试）。
 *
 * 交互口径（段头家族，WorkerToolsPanel/WorkerMcpPanel 同款）：
 * - 惰性加载：默认收起，首次展开才拉（折叠态不发起 GET）；展开期间 30s
 *   静默刷新频道列表 + 健康（Web usePoller 30s 同节奏，active 门 = 面板
 *   展开态；收起/aboutToDisappear 双清理）。
 * - 门：404 版本门占位 / PUT 或 restart 403 → 该面板转只读（表单禁用 +
 *   提示，同工具开关 403 门）/ runtime !== 'qwenpaw'（如
 *   deepseek-harness）→ 写路径挡住（频道编辑器是 QwenPaw 独有面，Web
 *   isQwenpawOnlyDisabled 语义；只读列表/健康照显）。
 * - 非 L1 账号：只读（写入口禁用 + 标题注，WorkerMcpPanel 同口径）。
 * - 成功/失败走内联 msg 行（setMsg 模式，仓内一致，不用真 toast）。
 *
 * @Component 口径：有编辑态（@State formRows/saving/…）→ struct 合法。
 */

import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { AtPoller } from '../services/AtPoller';
import {
  WorkerChannelConfig, WorkerChannelEntry, ChannelSchema, ChannelFieldRow,
  ChannelQrcode, ChannelQrcodeStatus,
  fetchWorkerChannels, fetchWorkerChannelSchemas, fetchWorkerChannel,
  putWorkerChannel, fetchWorkerChannelHealth, restartWorkerChannel,
  conflictCheckWorkerChannel, fetchWorkerChannelQrcode, fetchWorkerChannelQrcodeStatus,
  httpStatusOf, channelLoadGateOf, channelWriteGateOf, channelLabel,
  channelConfigToRows, channelMergeSchema, channelBuildConfig, channelConfigToRecord,
  channelConflictDetected, channelPersistedCheck, channelQrStatusVerdict,
  channelInferType, channelValueToString, channelFieldLabel, channelFieldTip,
  channelHiddenKey, isSecretKey
} from '../services/AtTeam';
import { hostContext } from '../services/HostContext';

// 30s 静默刷新（Web usePoller intervalMs: 30000 同节奏）
const CHANNEL_POLL_MS: number = 30000;
// QR status 轮询间隔（Web pollQrStatus setTimeout(tick, 2000) 照抄）
const QR_POLL_MS: number = 2000;

// 行深拷贝（ArkTS 无 spread；整体重赋触发重渲染，MCP draft 同款口径）
function cloneRow(r: ChannelFieldRow): ChannelFieldRow {
  const c: ChannelFieldRow = new ChannelFieldRow();
  c.key = r.key;
  c.value = r.value;
  c.type = r.type;
  c.secret = r.secret;
  c.removed = r.removed;
  c.label = r.label;
  c.placeholder = r.placeholder;
  c.description = r.description;
  return c;
}

@Component
export struct WorkerChannelsPanel {
  workerName: string = '';
  // runtime 门：非 qwenpaw（如 deepseek-harness）→ 写路径挡（只读列表/健康照显）
  runtime: string = '';
  // L1 账号可写；false = 只读（写入口禁用 + 标题注，WorkerMcpPanel 同口径）
  l1: boolean = false;
  // 保存成功后回调（TeamPage loadAll 刷新 worker 详情侧）
  onChanged: () => void = (): void => {};
  // 嵌入模式（Web WorkerResourcePanel 嵌入同语义）：true = 宿主于资源管理
  // 容器页签——隐藏自身段头（容器页签即标题），内容恒展开渲染（open 恒 true、
  // 无收起响应），卡片外框/缩进 margin 由容器接管（避免双框）。默认 false =
  // 原独立挂载行为不变（直接挂载路径退役但保留可用）。
  embedded: boolean = false;
  // 嵌入模式轮询 active 门（Web WorkerChannels active 门 L245-250 同语义）：
  // 轮询门从 open 改为 open && active——资源管理容器里页签隐藏（保活中）
  // 时停 30s 轮询（此前默认 active=true 恒跑）。默认 true = 原直接挂载
  // 行为不变。
  active: boolean = true;

  @State open: boolean = false;
  // ''(未加载) | 'loading' | '404'(版本门) | 'err'(加载失败) | 'ready'
  @State loadState: string = '';
  @State loadError: string = '';
  @State entries: WorkerChannelEntry[] = [];
  // 健康点：''(未查) | 'ok' | 'bad'
  @State health: Record<string, string> = {};
  @State healthBusy: boolean = false;
  // 403 → 转只读（表单禁用 + 提示）
  @State readOnly: boolean = false;

  // 编辑表单（Web Drawer 抽屉 → 面板内行内表单，窄屏下栏形态）
  @State selectedCh: string = '';
  @State formEnabled: boolean = false;
  @State formPrefix: string = '';
  @State formRows: ChannelFieldRow[] = [];
  @State newKey: string = '';
  @State newValue: string = '';
  @State saving: boolean = false;
  @State restartBusy: boolean = false;
  // '' | 'true' | 'false' | 'skipped'（读回校验徽章）
  @State persisted: string = '';

  // 二维码授权（PixelMap 放私有字段 + 标志位触发重渲染，避免 @State 持有
  // native 对象的观察歧义；释放纪律：替换/关闭/消失三处 release）
  @State qrBusy: boolean = false;
  @State qrPixelValid: boolean = false;
  private qrPixelMap: image.PixelMap | null = null;

  @State msgKind: string = '';   // '' | 'ok' | 'err'
  @State msgText: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private conn: AtConnection | null = null;
  private schemas: Record<string, ChannelSchema> = {};
  // 惰性加载：加载一次后不重拉（Web loadedRef 同款；刷新按钮手动重置）
  private loaded: boolean = false;
  private loading: boolean = false;
  private cancelled: boolean = false;
  private themeListener: ThemeListener | null = null;
  // 30s 静默刷新（AtPoller 化；active 门 = 面板展开态，门判定保留在 runFn 内——嵌入模式口径）
  private poller: AtPoller | null = null;
  // QR status 轮询（2s 单链）
  private qrTimer: number = -1;
  private qrToken: string = '';
  // 状态查询连续失败计数（Web qrFailCountRef/qrWarnedRef 同款：单次失败继续
  // 轮询；≥3 连续失败一次性警告——否则表现为「扫了没反应」）
  private qrFailCount: number = 0;
  private qrWarned: boolean = false;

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

  private async refreshConnection(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
  }

  // 初始化：conn 就绪后（refreshConnection 为 async，aboutToAppear 内同步
  // expand 会取到 null 直接空返回）——embedded 模式页签首挂即显，走原
  // expand 路径（惰性加载 + 起 30s 轮询器，是否实际拨号由 open && active
  // 门判定；Web WorkerResourcePanel 懒挂载首显才取数同语义）
  private async initPanel(): Promise<void> {
    await this.refreshConnection();
    if (this.embedded && !this.cancelled) {
      this.expand();
    }
  }

  aboutToDisappear(): void {
    this.cancelled = true;
    this.stopPolling();
    this.stopQrPoll();
    this.releaseQrPixel();
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // ---------- 加载（惰性 + 30s 静默刷新） ----------
  // 返回值喂 AtPoller 退避：守卫/404 版本门/cancelled 跳过 true；列表拉取网络失败 false
  //（schemas 侧拉失败不阻塞——主列表成功即 true）
  private async load(silent: boolean): Promise<boolean> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.loading || this.loadState === '404') {
      return true;
    }
    this.loading = true;
    if (!silent) {
      this.loadState = 'loading';
      this.loadError = '';
      this.setMsg('', '');
    }
    let ok: boolean = false;
    try {
      const list: WorkerChannelEntry[] = await fetchWorkerChannels(c, this.workerName);
      if (this.cancelled) {
        return true;
      }
      this.entries = list;
      // 刷新成功重置只读（权限恢复后写权回来；Web sel 变更清状态同款）
      this.readOnly = false;
      if (!silent) {
        this.health = {};
      }
      this.loadState = 'ready';
      this.loaded = true;
      ok = true;
    } catch (e) {
      if (this.cancelled) {
        return true;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      // 404 = 版本门（Controller < 频道端点合并版本 / 无该 Worker 访问权）
      if (httpStatusOf(err) === 404) {
        this.loadState = '404';
        this.entries = [];
        return true;
      }
      if (!silent) {
        this.loadState = channelLoadGateOf(httpStatusOf(err));
        this.loadError = err.message;
      }
      return false;
    } finally {
      this.loading = false;
    }
    if (!ok) {
      return false;
    }
    // schemas（Web Promise.allSettled 语义：失败不阻塞——全频道走 KV 编辑器）
    try {
      const sm: Record<string, ChannelSchema> = await fetchWorkerChannelSchemas(c, this.workerName);
      if (!this.cancelled) {
        this.schemas = sm;
      }
    } catch (e) {
      // schemas 不可用 = 内置频道处理（无条目）
    }
    // 30s 刷新同时更新健康点：列表 + 健康重拉
    if (silent) {
      void this.checkHealth();
    }
    return true;
  }

  // 30s 静默刷新（Web usePoller 30s）；拨号门 = open && active（嵌入模式：原
  // 仅 open——资源管理容器页签隐藏（保活中）时 active=false 停轮询，
  // Web WorkerChannels active 门外部门控同语义；poller 保持在册，门判定
  // 在 runFn 内守卫跳过（不退避），prop 更新即时生效）
  private startPolling(): void {
    this.stopPolling();
    this.poller = new AtPoller(async (): Promise<boolean> => {
      if (this.open && this.active) {
        return this.load(true);
      }
      return true;
    }, CHANNEL_POLL_MS);
    this.poller.start();
  }

  private stopPolling(): void {
    if (this.poller !== null) {
      this.poller.stop();
      this.poller = null;
    }
  }

  private expand(): void {
    this.open = true;
    // 惰性：首次展开才拉（折叠态不发起 GET）
    if (!this.loaded) {
      void this.load(false);
    }
    this.startPolling();
  }

  private collapse(): void {
    this.open = false;
    this.stopPolling();
    // 收起停 QR 轮询 + 释放 PixelMap（轮询清理必检项）
    this.closeForm();
  }

  // ---------- 健康 ----------

  // 逐已配置频道 GET health（Web checkHealth 同款；单频道失败 = 未知灰点）
  private async checkHealth(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.healthBusy || this.entries.length === 0) {
      return;
    }
    this.healthBusy = true;
    try {
      const next: Record<string, string> = {};
      // 并发 4：逐频道串行 /health 在频道多时拖长（ArtifactsPage 分片同口径）；
      // 结果按 key→状态 映射，顺序无关；单频道失败 = 未知（空串灰点）语义不变
      const CONC: number = 4;
      for (let i = 0; i < this.entries.length; i += CONC) {
        const chunk: WorkerChannelEntry[] = this.entries.slice(i, i + CONC);
        await Promise.all(
          chunk.map(async (e: WorkerChannelEntry): Promise<void> => {
            try {
              const ok: boolean = await fetchWorkerChannelHealth(c, this.workerName, e.key);
              next[e.key] = ok ? 'ok' : 'bad';
            } catch (e2) {
              next[e.key] = '';
            }
          }));
      }
      if (!this.cancelled) {
        this.health = next;
      }
    } finally {
      this.healthBusy = false;
    }
  }

  // ---------- 表单（Web Drawer → 面板内行内） ----------

  // runtime 门：频道配置写 worker 容器 agent.json（QwenPaw 独有面），非
  // qwenpaw 拨号会 400/无数据 → 写路径挡；只读列表/健康照显
  private gated(): boolean {
    return this.runtime.length > 0 && this.runtime !== 'qwenpaw';
  }

  private writeAllowed(): boolean {
    return this.l1 && !this.readOnly && !this.gated();
  }

  private entryOf(ch: string): WorkerChannelEntry | null {
    for (const e of this.entries) {
      if (e.key === ch) {
        return e;
      }
    }
    return null;
  }

  private openForm(ch: string): void {
    if (this.gated()) {
      // Web openDrawer gated return 同款（非 qwenpaw 不展开编辑）
      this.setMsg('err', t($r('app.string.at_chan_runtime_gate')));
      return;
    }
    const entry: WorkerChannelEntry | null = this.entryOf(ch);
    const cfg: WorkerChannelConfig = entry !== null ? entry.cfg : new WorkerChannelConfig();
    this.selectedCh = ch;
    this.formEnabled = cfg.enabled;
    this.formPrefix = cfg.bot_prefix;
    this.formRows = channelMergeSchema(channelConfigToRows(cfg, ch), this.schemaOf(ch), ch);
    this.newKey = '';
    this.newValue = '';
    this.persisted = '';
    this.setMsg('', '');
    this.clearQr();
    // 读最新现值（Web fetchWorkerChannel fresh 同款，避免卡片数据陈旧）
    void this.refreshFormFromServer(ch);
  }

  private schemaOf(ch: string): ChannelSchema | null {
    return this.schemas[ch] !== undefined ? this.schemas[ch] : null;
  }

  private async refreshFormFromServer(ch: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      const fresh: WorkerChannelConfig = await fetchWorkerChannel(c, this.workerName, ch);
      if (this.cancelled || this.selectedCh !== ch) {
        return;
      }
      this.formEnabled = fresh.enabled;
      this.formPrefix = fresh.bot_prefix;
      this.formRows = channelMergeSchema(channelConfigToRows(fresh, ch), this.schemaOf(ch), ch);
    } catch (e) {
      // 现值读失败用卡片缓存（Web catch {} 同款）
    }
  }

  private closeForm(): void {
    this.selectedCh = '';
    this.persisted = '';
    this.setMsg('', '');
    this.clearQr();
  }

  private setRowValue(idx: number, value: string): void {
    const next: ChannelFieldRow[] = [];
    for (let i = 0; i < this.formRows.length; i++) {
      const r: ChannelFieldRow = cloneRow(this.formRows[i]);
      if (i === idx) {
        r.value = value;
      }
      next.push(r);
    }
    this.formRows = next;
    this.setMsg('', '');
  }

  private removeRow(idx: number): void {
    const next: ChannelFieldRow[] = [];
    for (let i = 0; i < this.formRows.length; i++) {
      const r: ChannelFieldRow = cloneRow(this.formRows[i]);
      if (i === idx) {
        r.removed = true;
      }
      next.push(r);
    }
    this.formRows = next;
    this.setMsg('', '');
  }

  // 加字段（Web「加字段」同款：恢复已删行 + 追加新行；新行类型按值推断，
  // 凭据键 → 密码框）
  private addRow(): void {
    const k: string = this.newKey.trim();
    if (k.length === 0) {
      return;
    }
    const next: ChannelFieldRow[] = [];
    for (const r of this.formRows) {
      const c: ChannelFieldRow = cloneRow(r);
      c.removed = false;
      next.push(c);
    }
    const nr: ChannelFieldRow = new ChannelFieldRow();
    nr.key = k;
    nr.value = this.newValue.trim();
    nr.type = channelInferType(nr.value);
    nr.secret = isSecretKey(k);
    nr.label = channelFieldLabel(k);
    next.push(nr);
    this.formRows = next;
    this.newKey = '';
    this.newValue = '';
    this.setMsg('', '');
  }

  // ---------- 保存（conflict-check → PUT 全量 → GET 读回校验） ----------

  private applyEntryConfig(ch: string, cfg: WorkerChannelConfig): void {
    const next: WorkerChannelEntry[] = [];
    for (const e of this.entries) {
      if (e.key === ch) {
        e.cfg = cfg;
      }
      next.push(e);
    }
    this.entries = next;
  }

  private async save(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const ch: string = this.selectedCh;
    if (c === null || this.saving || ch.length === 0 || !this.writeAllowed()) {
      return;
    }
    this.saving = true;
    this.setMsg('', '');
    try {
      const cfg: WorkerChannelConfig =
        channelBuildConfig(this.formEnabled, this.formPrefix, this.formRows);
      // 保存前冲突检查（非 mutating；404/501 = 端点不可用 → 跳过，Web catch {} 同款）
      try {
        const r: Record<string, Object> = await conflictCheckWorkerChannel(c, this.workerName, ch, cfg);
        if (this.cancelled || this.selectedCh !== ch) {
          return;
        }
        if (channelConflictDetected(r)) {
          // Web Modal.confirm 同款：冲突 ≠ 硬拦截——二次确认（仍要保存/取消）
          const proceed: boolean = await this.confirmConflict();
          if (this.cancelled || this.selectedCh !== ch) {
            return;
          }
          if (!proceed) {
            return;
          }
        }
      } catch (e) {
        // 端点不可用（版本差异）→ 跳过冲突检查，PUT 仍会成功或报错
      }
      await putWorkerChannel(c, this.workerName, ch, cfg);
      if (this.cancelled || this.selectedCh !== ch) {
        return;
      }
      // 读回校验（治 MinIO 丢 secret 类历史故）：关键字段比对
      let check: string = 'skipped';
      try {
        const back: WorkerChannelConfig = await fetchWorkerChannel(c, this.workerName, ch);
        check = channelPersistedCheck(channelConfigToRecord(cfg), channelConfigToRecord(back));
      } catch (e) {
        check = 'skipped';
      }
      if (this.cancelled || this.selectedCh !== ch) {
        return;
      }
      this.persisted = check;
      this.applyEntryConfig(ch, cfg);
      if (check === 'false') {
        this.setMsg('err', t($r('app.string.at_chan_saved_mismatch')));
      } else {
        this.setMsg('ok', t($r('app.string.at_chan_saved_ok')));
      }
      this.onChanged();
      void this.load(true);
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      if (channelWriteGateOf(httpStatusOf(err)) === 'readonly') {
        // 403 → 转只读（表单禁用 + 提示；同工具开关 403 门）
        this.readOnly = true;
        this.setMsg('err', t($r('app.string.at_chan_readonly')));
      } else {
        this.setMsg('err', `${t($r('app.string.at_chan_save_failed'))}：${err.message}`);
      }
    } finally {
      this.saving = false;
    }
  }

  // 冲突二次确认（Web Modal.confirm「检测到频道冲突 / 仍要保存？」同款；
  // getUIContext().showAlertDialog 仓内先例 WorkerCodingCliPanel.confirmDialog
  // 两钮形态。autoCancel=false——点外不关，必须显式选择，防 Promise 悬挂
  // 卡住 saving）
  private confirmConflict(): Promise<boolean> {
    return new Promise<boolean>((resolve: (v: boolean) => void): void => {
      this.getUIContext().showAlertDialog({
        title: t($r('app.string.at_chan_conflict_title')),
        message: t($r('app.string.at_chan_conflict_msg')),
        autoCancel: false,
        buttons: [
          {
            value: t($r('app.string.common_cancel')),
            fontColor: $r('app.color.text_secondary'),
            action: (): void => {
              resolve(false);
            }
          },
          {
            value: t($r('app.string.at_chan_conflict_ok')),
            fontColor: accentColor(this.isDark),
            action: (): void => {
              resolve(true);
            }
          }
        ]
      });
    });
  }

  private async doRestart(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const ch: string = this.selectedCh;
    if (c === null || this.restartBusy || ch.length === 0 || !this.writeAllowed()) {
      return;
    }
    this.restartBusy = true;
    this.setMsg('', '');
    try {
      await restartWorkerChannel(c, this.workerName, ch);
      if (this.cancelled) {
        return;
      }
      this.setMsg('ok', t($r('app.string.at_chan_restarted')));
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      if (channelWriteGateOf(httpStatusOf(err)) === 'readonly') {
        this.readOnly = true;
        this.setMsg('err', t($r('app.string.at_chan_readonly')));
      } else {
        this.setMsg('err', `${t($r('app.string.at_chan_restart_failed'))}：${err.message}`);
      }
    } finally {
      this.restartBusy = false;
    }
  }

  // ---------- 二维码授权（fetch → PixelMap 显示 → 2s 轮询 → 凭据回填） ----------

  private async decodeQrPixel(b64: string): Promise<image.PixelMap | null> {
    try {
      // 仓内 base64 先例（AtLocalKb.ets util.Base64Helper）+ markdown 仓
      // image.createImageSource 先例
      const bytes: Uint8Array = new util.Base64Helper().decodeSync(b64, util.Type.BASIC);
      const src: image.ImageSource = image.createImageSource(bytes.buffer as ArrayBuffer);
      const pm: image.PixelMap = src.createPixelMapSync();
      src.release();
      return pm;
    } catch (e) {
      return null;
    }
  }

  private releaseQrPixel(): void {
    if (this.qrPixelMap !== null) {
      try {
        this.qrPixelMap.release();
      } catch (e) {
        // 已释放
      }
      this.qrPixelMap = null;
    }
    this.qrPixelValid = false;
  }

  private clearQr(): void {
    this.stopQrPoll();
    this.qrToken = '';
    this.qrFailCount = 0;
    this.qrWarned = false;
    this.releaseQrPixel();
  }

  private stopQrPoll(): void {
    if (this.qrTimer >= 0) {
      clearTimeout(this.qrTimer);
      this.qrTimer = -1;
    }
  }

  private async startQr(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const ch: string = this.selectedCh;
    if (c === null || this.qrBusy || ch.length === 0 || !this.writeAllowed()) {
      return;
    }
    this.qrBusy = true;
    this.setMsg('', '');
    try {
      const r: ChannelQrcode = await fetchWorkerChannelQrcode(c, this.workerName, ch);
      if (this.cancelled || this.selectedCh !== ch) {
        return;
      }
      const pm: image.PixelMap | null = await this.decodeQrPixel(r.qrcodeImg);
      if (this.cancelled || this.selectedCh !== ch) {
        return;
      }
      if (pm === null) {
        this.setMsg('err', t($r('app.string.at_chan_qr_decode_failed')));
        return;
      }
      this.releaseQrPixel();
      this.qrPixelMap = pm;
      this.qrPixelValid = true;
      this.qrToken = r.pollToken;
      this.qrFailCount = 0;
      this.qrWarned = false;
      void this.qrTick(ch);
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      const err: Error = e instanceof Error ? e : new Error(String(e));
      if (httpStatusOf(err) === 404) {
        this.setMsg('err', t($r('app.string.at_chan_qr_unsupported')));
      } else {
        this.setMsg('err', `${t($r('app.string.at_chan_qr_fetch_failed'))}：${err.message}`);
      }
    } finally {
      this.qrBusy = false;
    }
  }

  // QR status 轮询（Web pollQrStatus 同节奏 2s 单链：单次失败继续轮询；
  // credentials 非空 → 停 + 回填；expired/fail/failed → 停 + 清图提示）
  private async qrTick(ch: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.cancelled || this.selectedCh !== ch) {
      return;
    }
    const token: string = this.qrToken;
    let wait: boolean = true;
    try {
      const r: ChannelQrcodeStatus = await fetchWorkerChannelQrcodeStatus(c, this.workerName, ch, token);
      if (this.cancelled || this.selectedCh !== ch) {
        return;
      }
      const verdict: string = channelQrStatusVerdict(r.status, r.credentials);
      if (verdict === 'done' && r.credentials !== null) {
        wait = false;
        this.stopQrPoll();
        this.mergeCredentials(ch, r.credentials);
        this.setMsg('ok', t($r('app.string.at_chan_qr_done')));
      } else if (verdict === 'dead') {
        wait = false;
        this.stopQrPoll();
        this.clearQr();
        this.setMsg('err', t($r('app.string.at_chan_qr_expired')));
      }
    } catch (e) {
      // 单次失败继续轮询；连续失败必须可见（Web qrFailCountRef ≥3 warn 一次同款）
      this.qrFailCount += 1;
      if (this.qrFailCount >= 3 && !this.qrWarned) {
        this.qrWarned = true;
        this.setMsg('err', tf($r('app.string.at_chan_qr_poll_fail'), this.qrFailCount));
      }
    }
    if (wait && !this.cancelled && this.selectedCh === ch) {
      this.qrTimer = setTimeout((): void => {
        void this.qrTick(ch);
      }, QR_POLL_MS);
    }
  }

  // 凭据回填（Web setRows findIndex 合并同款）：已存在行就地更新，新键追加；
  // 隐藏键跳过（Web isHiddenChannelKey continue 同形——wechat 只回填 bot_token，
  // base_url 等框架内部字段不进表单也不回写）
  private mergeCredentials(ch: string, credentials: Record<string, Object>): void {
    const next: ChannelFieldRow[] = [];
    for (const r of this.formRows) {
      next.push(cloneRow(r));
    }
    for (const k of Object.keys(credentials)) {
      if (channelHiddenKey(ch, k)) {
        continue;
      }
      const v: Object = credentials[k];
      let found: boolean = false;
      for (const r of next) {
        if (r.key === k && !r.removed) {
          r.value = channelValueToString(v);
          r.type = channelInferType(v);
          r.secret = r.secret || isSecretKey(k);
          found = true;
          break;
        }
      }
      if (!found) {
        const nr: ChannelFieldRow = new ChannelFieldRow();
        nr.key = k;
        nr.value = channelValueToString(v);
        nr.type = channelInferType(v);
        nr.secret = isSecretKey(k);
        nr.label = channelFieldLabel(k);
        nr.description = channelFieldTip(k);
        next.push(nr);
      }
    }
    this.formRows = next;
  }

  private setMsg(kind: string, text: string): void {
    this.msgKind = kind;
    this.msgText = text;
  }

  // ---------- UI ----------

  private titleText(): string {
    const base: string = t($r('app.string.at_chan_title'));
    return this.l1 ? base : `${base}${t($r('app.string.at_chan_l2_note'))}`;
  }

  private healthDotColor(key: string): ResourceStr {
    const h: string = this.health[key] !== undefined ? this.health[key] : '';
    if (h === 'ok') {
      return $r('app.color.status_success');
    }
    if (h === 'bad') {
      return $r('app.color.status_error');
    }
    return $r('app.color.text_tertiary');
  }

  // 卡描述行（Web 卡体同款：schema 描述 > 前缀 > 未配置）
  private channelDesc(e: WorkerChannelEntry): string {
    const s: ChannelSchema | null = this.schemaOf(e.key);
    if (s !== null && s.description.length > 0) {
      return s.description;
    }
    if (e.cfg.bot_prefix.length > 0) {
      return tf($r('app.string.at_chan_prefix_of'), e.cfg.bot_prefix);
    }
    return t($r('app.string.at_chan_not_configured'));
  }

  private persistedText(): string {
    if (this.persisted === 'true') {
      return t($r('app.string.at_chan_persisted_ok'));
    }
    if (this.persisted === 'skipped') {
      return t($r('app.string.at_chan_persisted_skip'));
    }
    return t($r('app.string.at_chan_persisted_bad'));
  }

  @Builder
  collapsedHeader() {
    Row({ space: 6 }) {
      Text('▸')
        .fontSize(10)
        .fontColor($r('app.color.text_tertiary'))
      Text(this.titleText())
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({ top: 6, bottom: 6, left: 10, right: 10 })
    .borderRadius(8)
    .border({ width: 1, color: $r('app.color.line') })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.expand();
    })
  }

  // 频道卡行（Web Card 压行式）：内置🧱/插件🔌 + 显示名 + 健康点 + 启用徽章
  @Builder
  channelRow(e: WorkerChannelEntry) {
    Column({ space: 2 }) {
      Row({ space: 6 }) {
        Text(e.cfg.isBuiltin ? '🧱' : '🔌')
          .fontSize(UiTokens.fsSecondary)
        Text(channelLabel(e.key))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        // 健康点：未查=灰 / 健康=绿 / 不健康=红
        Text('●')
          .fontSize(UiTokens.fsChip)
          .fontColor(this.healthDotColor(e.key))
        Text(e.cfg.enabled ? t($r('app.string.at_chan_enabled')) : t($r('app.string.at_chan_disabled')))
          .fontSize(UiTokens.fsChip)
          .fontColor(e.cfg.enabled ? $r('app.color.status_success') : $r('app.color.text_tertiary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Text(this.channelDesc(e))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(8)
    .borderRadius(6)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: this.selectedCh === e.key ? accentColor(this.isDark) : $r('app.color.line') })
    .onClick((): void => {
      if (this.selectedCh === e.key) {
        this.closeForm();
      } else {
        this.openForm(e.key);
      }
    })
  }

  // 表单字段行（label + 类型化输入 + 删行钮 + 描述行）
  @Builder
  fieldRow(r: ChannelFieldRow, i: number) {
    Column({ space: 2 }) {
      Row({ space: 6 }) {
        Text(r.label.length > 0 ? r.label : r.key)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width(130)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (r.type === 'bool') {
          Toggle({ type: ToggleType.Switch, isOn: r.value === 'true' })
            .selectedColor(accentColor(this.isDark))
            .enabled(this.writeAllowed())
            .onChange((on: boolean): void => {
              this.setRowValue(i, on ? 'true' : 'false');
            })
        } else if (r.type === 'number') {
          TextInput({ text: r.value })
            .type(InputType.Number)
            .fontSize(UiTokens.fsCaption)
            .height(40)
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .layoutWeight(1)
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(6)
            .border({ width: 1, color: $r('app.color.line') })
            .fontColor($r('app.color.text_primary_strong'))
            .enabled(this.writeAllowed())
            .onChange((v: string): void => {
              this.setRowValue(i, v);
            })
        } else {
          TextInput({ text: r.value, placeholder: r.placeholder.length > 0 ? r.placeholder : undefined })
            .type(r.secret ? InputType.Password : InputType.Normal)
            .fontSize(UiTokens.fsCaption)
            .height(40)
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .layoutWeight(1)
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(6)
            .border({ width: 1, color: $r('app.color.line') })
            .fontColor($r('app.color.text_primary_strong'))
            .enabled(this.writeAllowed())
            .onChange((v: string): void => {
              this.setRowValue(i, v);
            })
        }
        Button(t($r('app.string.at_chan_del')))
          .fontSize(UiTokens.fsChip)
          .height(30)
          .padding({ left: 8, right: 8 })
          .borderRadius(15)
          .fontColor($r('app.color.status_error'))
          .backgroundColor($r('app.color.danger_bg'))
          .stateEffect(false)
          .enabled(this.writeAllowed())
          .onClick((): void => {
            this.removeRow(i);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (r.description.length > 0) {
        Text(r.description)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // 编辑表单（Web Drawer 内容 → 面板内行内；窄屏下栏形态）
  @Builder
  formSection() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Text(`${t($r('app.string.common_edit'))}：${channelLabel(this.selectedCh)}`)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Button('✕')
          .fontSize(UiTokens.fsChip)
          .height(24)
          .padding({ left: 8, right: 8 })
          .borderRadius(12)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_surface'))
          .stateEffect(false)
          .onClick((): void => {
            this.closeForm();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 启用开关 + 读回校验徽章
      Row({ space: 6 }) {
        Toggle({ type: ToggleType.Switch, isOn: this.formEnabled })
          .selectedColor(accentColor(this.isDark))
          .enabled(this.writeAllowed())
          .onChange((on: boolean): void => {
            this.formEnabled = on;
            this.setMsg('', '');
          })
        Text(this.formEnabled ? t($r('app.string.at_chan_enable')) : t($r('app.string.at_chan_disable')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
        if (this.persisted.length > 0) {
          Text(this.persistedText())
            .fontSize(UiTokens.fsChip)
            .fontColor(this.persisted === 'true' ? $r('app.color.status_success')
              : (this.persisted === 'false' ? $r('app.color.status_warning') : $r('app.color.text_tertiary')))
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor($r('app.color.card_surface'))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 消息前缀 bot_prefix
      Row({ space: 6 }) {
        Text(t($r('app.string.at_chan_bot_prefix')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width(130)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        TextInput({ text: this.formPrefix, placeholder: t($r('app.string.at_chan_bot_prefix_ph')) })
          .fontSize(UiTokens.fsCaption)
          .height(40)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .layoutWeight(1)
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .border({ width: 1, color: $r('app.color.line') })
          .fontColor($r('app.color.text_primary_strong'))
          .enabled(this.writeAllowed())
          .onChange((v: string): void => {
            this.formPrefix = v;
            this.setMsg('', '');
          })
      }
      .width('100%')

      // 二维码（base64 PNG → PixelMap；授权中显示 + 轮询中）
      // build 内禁局部变量声明（arkts UI 语法）：非空由 qrPixelValid 门保证，
      // 用类型断言收窄（仓内 vendor Latex.ets 同款 non-null 断言先例）
      if (this.qrPixelValid && this.qrPixelMap !== null) {
        Column({ space: 4 }) {
          Image(this.qrPixelMap as image.PixelMap)
            .width(180)
            .height(180)
            .objectFit(ImageFit.Contain)
          Text(t($r('app.string.at_chan_qr_hint')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
      }

      // 字段行（removed 行跳过）
      ForEach(this.formRows, (r: ChannelFieldRow, i: number) => {
        if (!r.removed) {
          this.fieldRow(r, i)
        }
      }, (r: ChannelFieldRow, i: number): string => `wchf:${i}:${r.key}:${r.removed ? 'r' : 'k'}`)

      // 加字段（KV 编辑器；Web「加字段」行同款）
      Row({ space: 6 }) {
        TextInput({ text: this.newKey, placeholder: t($r('app.string.at_chan_ph_key')) })
          .fontSize(UiTokens.fsCaption)
          .height(40)
          .width(110)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .border({ width: 1, color: $r('app.color.line') })
          .fontColor($r('app.color.text_primary_strong'))
          .enabled(this.writeAllowed())
          .onChange((v: string): void => {
            this.newKey = v;
          })
        TextInput({ text: this.newValue, placeholder: t($r('app.string.at_chan_ph_value')) })
          .fontSize(UiTokens.fsCaption)
          .height(40)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .layoutWeight(1)
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .border({ width: 1, color: $r('app.color.line') })
          .fontColor($r('app.color.text_primary_strong'))
          .enabled(this.writeAllowed())
          .onChange((v: string): void => {
            this.newValue = v;
          })
        Button(t($r('app.string.at_chan_add_field')))
          .fontSize(UiTokens.fsChip)
          .height(30)
          .padding({ left: 10, right: 10 })
          .borderRadius(15)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_surface'))
          .stateEffect(false)
          .enabled(this.writeAllowed() && this.newKey.trim().length > 0)
          .onClick((): void => {
            this.addRow();
          })
      }
      .width('100%')

      // 动作：保存（热加载）/ 重启频道 / 扫码授权（QR 显示中隐藏）
      Row({ space: 6 }) {
        Button(t($r('app.string.common_save')))
          .fontSize(UiTokens.fsChip)
          .height(30)
          .padding({ left: 14, right: 14 })
          .borderRadius(15)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .stateEffect(false)
          .enabled(this.writeAllowed() && !this.saving)
          .onClick((): void => {
            void this.save();
          })
        Button(t($r('app.string.at_chan_restart')))
          .fontSize(UiTokens.fsChip)
          .height(30)
          .padding({ left: 12, right: 12 })
          .borderRadius(15)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_surface'))
          .stateEffect(false)
          .enabled(this.writeAllowed() && !this.restartBusy)
          .onClick((): void => {
            void this.doRestart();
          })
        if (!this.qrPixelValid) {
          Button(t($r('app.string.at_chan_qr')))
            .fontSize(UiTokens.fsChip)
            .height(30)
            .padding({ left: 12, right: 12 })
            .borderRadius(15)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.card_surface'))
            .stateEffect(false)
            .enabled(this.writeAllowed() && !this.qrBusy)
            .onClick((): void => {
              void this.startQr();
            })
        }
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(8)
    .borderRadius(8)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line') })
  }

  @Builder
  panelBody() {
    if (this.loadState.length === 0 || this.loadState === 'loading') {
      Text(t($r('app.string.common_loading')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
    }
    if (this.loadState === '404') {
      // 版本门占位（Web Alert info + description 同形；文案覆盖「版本较低」
      // 与「无该 Worker 访问权」两种不可区分情况）
      Column({ space: 4 }) {
        Text(t($r('app.string.at_chan_gate_404')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_primary_strong'))
        Text(t($r('app.string.at_chan_gate_404_sub')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(8)
      .borderRadius(8)
      .backgroundColor($r('app.color.card_surface'))
      .border({ width: 1, color: $r('app.color.line') })
    }
    if (this.loadState === 'err') {
      Column({ space: 6 }) {
        Text(`${t($r('app.string.at_chan_load_failed'))}：${this.loadError}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
        Button(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsChip)
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(13)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .stateEffect(false)
          .onClick((): void => {
            this.loaded = false;
            void this.load(false);
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(8)
      .borderRadius(8)
      .backgroundColor($r('app.color.danger_bg'))
    }
    if (this.loadState === 'ready') {
      // runtime 门提示（非 qwenpaw：写路径已挡；只读列表/健康照显）
      if (this.gated()) {
        Text(t($r('app.string.at_chan_runtime_gate')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
      }
      if (this.readOnly) {
        Text(t($r('app.string.at_chan_readonly')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
      }
      if (this.entries.length === 0) {
        Text(t($r('app.string.at_chan_none')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      } else {
        ForEach(this.entries, (e: WorkerChannelEntry): void => {
          this.channelRow(e)
        }, (e: WorkerChannelEntry): string => `wch:${e.key}`)
      }
      if (this.selectedCh.length > 0) {
        this.formSection()
      }
    }
    if (this.msgText.length > 0) {
      Text(this.msgText)
        .fontSize(UiTokens.fsCaption)
        .fontColor(this.msgKind === 'ok' ? $r('app.color.status_success') : $r('app.color.status_error'))
        .width('100%')
    }
  }

  build() {
    Column() {
      if (!this.embedded && !this.open) {
        this.collapsedHeader()
      } else {
        Column({ space: 8 }) {
          Row({ space: 6 }) {
            // embedded：隐藏 ▾ + 标题（容器页签即标题；Web sheet 去折叠标题行同语义）
            if (!this.embedded) {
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
            }
            // 单 Worker 上下文：定显名字（Web workers.length===1 同款，无选择器）
            Text(this.workerName)
              .fontSize(UiTokens.fsChip)
              .fontFamily('HarmonyOS Sans Mono')
              .fontColor($r('app.color.text_secondary'))
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(UiTokens.chipRadius)
              .backgroundColor($r('app.color.card_surface'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.loadState === 'ready') {
              Button(t($r('app.string.at_chan_health')))
                .fontSize(UiTokens.fsChip)
                .height(26)
                .padding({ left: 10, right: 10 })
                .borderRadius(13)
                .fontColor($r('app.color.text_secondary'))
                .backgroundColor($r('app.color.card_surface'))
                .stateEffect(false)
                .enabled(!this.healthBusy && !this.gated())
                .onClick((): void => {
                  void this.checkHealth();
                })
              Button(t($r('app.string.common_refresh')))
                .fontSize(UiTokens.fsChip)
                .height(26)
                .padding({ left: 10, right: 10 })
                .borderRadius(13)
                .fontColor(Color.White)
                .backgroundColor(accentColor(this.isDark))
                .stateEffect(false)
                .enabled(!this.loading)
                .onClick((): void => {
                  this.loaded = false;
                  void this.load(false);
                })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          this.panelBody()
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        // embedded：卡片外框/内 padding 由容器接管（避免双框）
        .padding(this.embedded ? 0 : 10)
        .borderRadius(this.embedded ? 0 : 8)
        .border({ width: this.embedded ? 0 : 1, color: this.embedded ? Color.Transparent : $r('app.color.line') })
        .backgroundColor(this.embedded ? Color.Transparent : $r('app.color.card_bg'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: this.embedded ? 0 : 8, left: this.embedded ? 0 : 22 })
  }
}
