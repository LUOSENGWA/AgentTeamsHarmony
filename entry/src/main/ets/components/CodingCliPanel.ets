/**
 * CodingCliPanel.ets —— 系统 tab 的 Coding CLI 面板（L1-only 区块）。
 *
 * CLI 探测 + provider/model picker + 连接测试。与
 * WorkerCodingCliSection（manage 弹窗内嵌、只列 installed、授权五态）的差异：
 *   - 列全部 3 个 CLI（CODING_CLI_IDS 固定序）：未装 = 未安装徽标 + 选择器不显，
 *     仍可「测试」探测（配置端点连通性诊断）；
 *   - 自持连接（loadConnectionSafe(hostContext)，宿主 WorkerRcPanel 不传 conn）；
 *   - 无 Model Access 授权徽标（L1 管理员豁免，面板仅 L1 可见）；
 *   - 卡片式布局（Card 口径：Column().borderRadius(12).padding(16)
 *     .backgroundColor($r('app.color.card_bg'))），容器左右 16vp、卡间距 12vp。
 *
 * 数据/保存语义（与 AtCodingCli 服务层 1:1）：
 *   - 探测 = listCodingCli（固定序 3 项含未装）→ 逐 installed getCliSettings
 *     （服务端脱敏）；草稿按 settings 复位（qwen-code providerId null = 跟随
 *     Worker；扁平形态无 provider 维度）；
 *   - qwen-code = 对象模型 {name, baseUrl}：Provider Select（'~follow~' 跟随
 *     Worker 首位 + cliModelEntries 目录）→ 换 provider 按 keepModelForProvider
 *     口径保留旧模型（不在新候选则取首个/空）；跟随 = Model 选择器禁用显主模型，
 *     保存写 {name: 主模型, 不带 baseUrl}；
 *   - opencode/qoder = 扁平 {model: name}：无 Provider，候选 = 集群候选并集
 *     （loadModelUnion）+ 当前值；
 *   - 连接测试 = getCliSettings 探测钮（成功 = 端点通 + 配置文件存在性 + 当前
 *     模型名；失败 = 错误文案）；
 *   - 保存 = isDirty（生效名/生效 baseUrl ≠ settings 现值）才显按钮 →
 *     buildCliModelPatch（对象形态保留 model 其余键、baseUrl 空不写键）→
 *     putCliSettings → 回读刷新（回读失败 = 全量重拉）→ toast + onChanged。
 *
 * 渲染回推：ArkTS 数组内对象属性变更不触发渲染 → 每行克隆 + 整行对象替换
 * （rows 整体换新引用）；ForEach key 含全部可变状态位（否则同 cli 行不复渲）；
 * reloadSeq 代数防 stale（异步写回按代数丢弃）。
 */
import { accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { t, tf } from '../services/I18n';
import { AtConnection, loadConnectionSafe } from '../services/ConnectionStore';
import { describeAtError } from '../services/ConnectionService';
import { WorkerLlmDetail, fetchWorkerDetail } from '../services/AtTeam';
import { ModelUnionState, loadModelUnion } from '../services/ModelUnion';
import {
  listCodingCli, getCliSettings, putCliSettings,
  cliModelEntries, cliCurrentModel, cliObjectModel,
  buildCliModelPatch, settingsModelName, codingCliLabel,
  CliModelEntry, CliCurrentModel
} from '../services/AtCodingCli';
import { hostContext } from '../services/HostContext';
import { showToast } from './PromptUtil';

// 「跟随 Worker（不指定 baseUrl）」的 Provider 哨兵（插件 FOLLOW_PROVIDER 同款）
const FOLLOW: string = '~follow~';

// 单 CLI 卡行状态（copy-replace 回推：异步写回克隆行 + 整体替换 rows 触发刷新）
class CcliRowState {
  cli: string = '';
  installed: boolean = false;
  version: string = '';
  authConfigured: boolean = false;
  settings: Record<string, Object> | null = null;
  // settings 拉取失败文案（'' = 无错；null settings + 无错 = 加载中）
  settingsError: string = '';
  // '~follow~' 或 providerId；扁平形态恒 ''（无 provider 维度）
  provider: string = '';
  // 草稿模型名（跟随 = 主模型值，选择器禁用）
  model: string = '';
  probing: boolean = false;
  probeText: string = '';
  probeOk: boolean = false;
  saving: boolean = false;
}

@Component
export struct CodingCliPanel {
  workerName: string = '';
  // L1 账号（controller token）——面板仅 L1 可见（宿主门控 + 本组件 fail-closed）
  l1: boolean = false;
  // 主题由宿主 WorkerRcPanel 持有（本面板无 ThemeManager 订阅）
  @Prop isDark: boolean = false;
  // 保存成功（宿主页面级静默重取）
  onChanged: () => void = (): void => {};

  @State loading: boolean = false;
  @State loadErr: string = '';
  @State rows: CcliRowState[] = [];
  // Worker 当前主模型（跟随写入源 + 候选回退）
  @State mainModel: string = '';
  // 集群模型候选并集（扁平形态 / 无 provider 条目的候选回退）
  @State unionCands: string[] = [];

  // 全量重拉代数（保存回读失败 / 刷新时 +1；旧异步写回按代数丢弃防 stale）
  private reloadSeq: number = 0;

  aboutToAppear(): void {
    void this.load();
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private errText(e: Error): string {
    return describeAtError('', e);
  }

  // 挂载拉取：连接 → detail（主模型基线）→ union → listCodingCli（全部 3 个）
  // → 逐 installed getCliSettings → 草稿复位 → rows 整体替换
  private async load(): Promise<void> {
    const seq: number = this.reloadSeq;
    this.loading = true;
    this.loadErr = '';
    try {
      const conn: AtConnection | null =
        await loadConnectionSafe(hostContext(this.getUIContext()));
      if (seq !== this.reloadSeq) {
        return;
      }
      if (conn === null) {
        this.loadErr = t($r('app.string.at_ccli_load_failed'));
        return;
      }
      const detail: WorkerLlmDetail = await fetchWorkerDetail(conn, this.workerName);
      if (seq !== this.reloadSeq) {
        return;
      }
      this.mainModel = detail.model;
      const used: string[] = [];
      if (detail.model.length > 0) {
        used.push(detail.model);
      }
      if (detail.subagentModel.length > 0) {
        used.push(detail.subagentModel);
      }
      // union 拉取失败 = 无候选降级（不阻塞面板；对象形态候选来自 settings 目录）
      let union: ModelUnionState;
      try {
        union = await loadModelUnion(conn, used);
      } catch (e) {
        union = new ModelUnionState();
      }
      if (seq !== this.reloadSeq) {
        return;
      }
      this.unionCands = union.candidates;
      const items = await listCodingCli(conn, this.workerName);
      if (seq !== this.reloadSeq) {
        return;
      }
      const out: CcliRowState[] = [];
      for (const it of items) {
        const row: CcliRowState = new CcliRowState();
        row.cli = it.cli;
        row.installed = it.installed;
        row.version = it.version;
        row.authConfigured = it.authConfigured;
        if (it.installed) {
          try {
            row.settings = await getCliSettings(conn, this.workerName, it.cli);
          } catch (e) {
            row.settingsError = e instanceof Error ? this.errText(e) : String(e);
          }
          if (seq !== this.reloadSeq) {
            return;
          }
        }
        this.initDraft(row);
        out.push(row);
      }
      this.rows = out;
    } catch (e) {
      if (seq !== this.reloadSeq) {
        return;
      }
      const raw: string = e instanceof Error ? this.errText(e) : String(e);
      if (raw.includes('404')) {
        this.loadErr = t($r('app.string.at_ccli_ctrl_unsupported'));
      } else if (raw.includes('503')) {
        this.loadErr = t($r('app.string.at_ccli_deploy_unsupported'));
      } else if (raw.includes('502')) {
        this.loadErr = t($r('app.string.at_ccli_worker_unreachable'));
      } else {
        this.loadErr = raw;
      }
    } finally {
      if (seq === this.reloadSeq) {
        this.loading = false;
      }
    }
  }

  private reload(): void {
    this.reloadSeq++;
    void this.load();
  }

  // ---------- copy-replace 回推（ArkTS 数组内对象属性变更不触发渲染） ----------

  private rowByCli(cli: string): CcliRowState | null {
    for (const r of this.rows) {
      if (r.cli === cli) {
        return r;
      }
    }
    return null;
  }

  private cloneRow(r: CcliRowState): CcliRowState {
    const n: CcliRowState = new CcliRowState();
    n.cli = r.cli;
    n.installed = r.installed;
    n.version = r.version;
    n.authConfigured = r.authConfigured;
    n.settings = r.settings;
    n.settingsError = r.settingsError;
    n.provider = r.provider;
    n.model = r.model;
    n.probing = r.probing;
    n.probeText = r.probeText;
    n.probeOk = r.probeOk;
    n.saving = r.saving;
    return n;
  }

  private replaceRow(cli: string, n: CcliRowState): void {
    const out: CcliRowState[] = [];
    for (const r of this.rows) {
      out.push(r.cli === cli ? n : r);
    }
    this.rows = out;
  }

  // 草稿复位（qwen-code providerId null = 跟随 Worker；扁平形态无 provider）
  private initDraft(row: CcliRowState): void {
    const s: Record<string, Object> | null = row.settings;
    if (cliObjectModel(row.cli)) {
      const cur: CliCurrentModel = cliCurrentModel(s);
      const pid: string = cur.providerId !== null ? cur.providerId : FOLLOW;
      row.provider = pid;
      row.model = pid === FOLLOW
        ? this.mainModel
        : (cur.name.length > 0 ? cur.name : '');
    } else {
      row.provider = '';
      row.model = s !== null ? settingsModelName(s) : '';
    }
  }

  // ---------- 派生（纯推导，无独立状态） ----------

  private entryOf(row: CcliRowState, id: string): CliModelEntry | null {
    for (const e of cliModelEntries(row.settings)) {
      if (e.id === id) {
        return e;
      }
    }
    return null;
  }

  // 生效写入值（dirty 判定 + 保存源）：跟随 = 主模型（不带 baseUrl）；
  // 其余 = 草稿模型名（扁平形态无 baseUrl 维度）
  private effectiveName(row: CcliRowState): string {
    if (cliObjectModel(row.cli) && row.provider === FOLLOW) {
      return this.mainModel;
    }
    return row.model.trim();
  }

  private effectiveBase(row: CcliRowState): string {
    if (!cliObjectModel(row.cli) || row.provider === FOLLOW) {
      return '';
    }
    const e: CliModelEntry | null = this.entryOf(row, row.provider);
    return e !== null ? e.baseUrl : '';
  }

  private isDirty(row: CcliRowState): boolean {
    if (!row.installed || row.settings === null) {
      return false;
    }
    const cur: CliCurrentModel = cliCurrentModel(row.settings);
    return this.effectiveName(row) !== cur.name || this.effectiveBase(row) !== cur.baseUrl;
  }

  // Provider 选项：'~follow~' 首位 + settings.modelProviders 条目（去重保序）
  private providerOptions(row: CcliRowState): string[] {
    const out: string[] = [FOLLOW];
    for (const e of cliModelEntries(row.settings)) {
      if (!out.includes(e.id)) {
        out.push(e.id);
      }
    }
    return out;
  }

  private providerLabel(row: CcliRowState, id: string): string {
    if (id === FOLLOW) {
      return t($r('app.string.at_cli_follow_worker'));
    }
    const e: CliModelEntry | null = this.entryOf(row, id);
    if (e !== null && e.baseUrl.length > 0) {
      return `${id} · ${e.baseUrl}`;
    }
    return id;
  }

  // 指定 provider 的模型候选：FOLLOW = 主模型；对象形态具体条目 = 条目声明
  // models（缺失/空 → 集群候选回退）；扁平形态 = 集群候选
  private candidatesFor(row: CcliRowState, pid: string): string[] {
    const out: string[] = [];
    if (cliObjectModel(row.cli)) {
      if (pid === FOLLOW) {
        if (this.mainModel.length > 0) {
          out.push(this.mainModel);
        }
        return out;
      }
      const e: CliModelEntry | null = this.entryOf(row, pid);
      if (e !== null && e.models.length > 0) {
        for (const m of e.models) {
          if (!out.includes(m)) {
            out.push(m);
          }
        }
        return out;
      }
    }
    for (const m of this.unionCands) {
      if (!out.includes(m)) {
        out.push(m);
      }
    }
    return out;
  }

  // 当前值尾部追加（防现值不在候选 → Select 空显）
  private modelOptions(row: CcliRowState): string[] {
    const out: string[] = this.candidatesFor(row, row.provider);
    const cur: string = this.modelValue(row);
    if (cur.length > 0 && !out.includes(cur)) {
      out.push(cur);
    }
    return out;
  }

  // 跟随 = 主模型值（选择器禁用）；其余 = 草稿值
  private modelValue(row: CcliRowState): string {
    if (cliObjectModel(row.cli) && row.provider === FOLLOW) {
      return this.mainModel;
    }
    return row.model;
  }

  private modelEnabled(row: CcliRowState): boolean {
    if (!row.installed || row.settings === null) {
      return false;
    }
    if (cliObjectModel(row.cli) && row.provider === FOLLOW) {
      return false;
    }
    return true;
  }

  // 当前配置行（已保存值，非草稿）：模型 · Provider（跟随 Worker）
  private currentText(row: CcliRowState): string {
    const s: Record<string, Object> | null = row.settings;
    if (s === null) {
      return '';
    }
    const cur: CliCurrentModel = cliCurrentModel(s);
    const name: string = cur.name.length > 0 ? cur.name : t($r('app.string.at_cli_not_set'));
    if (cliObjectModel(row.cli)) {
      return cur.providerId !== null
        ? `${name} · ${cur.providerId}`
        : `${name} · ${t($r('app.string.at_cli_follow_worker'))}`;
    }
    return name;
  }

  // ---------- 交互 ----------

  // 换 Provider → keepModelForProvider（旧模型在新候选 → 保留，否则取首个/空）
  private pickProvider(cli: string, index: number): void {
    const row: CcliRowState | null = this.rowByCli(cli);
    if (row === null) {
      return;
    }
    const opts: string[] = this.providerOptions(row);
    if (index < 0 || index >= opts.length) {
      return;
    }
    const pid: string = opts[index];
    const n: CcliRowState = this.cloneRow(row);
    n.provider = pid;
    if (pid === FOLLOW) {
      n.model = this.mainModel;
    } else {
      const cands: string[] = this.candidatesFor(n, pid);
      n.model = cands.includes(row.model)
        ? row.model
        : (cands.length > 0 ? cands[0] : '');
    }
    this.replaceRow(cli, n);
  }

  private pickModel(cli: string, index: number): void {
    const row: CcliRowState | null = this.rowByCli(cli);
    if (row === null) {
      return;
    }
    const opts: string[] = this.modelOptions(row);
    if (index < 0 || index >= opts.length) {
      return;
    }
    const n: CcliRowState = this.cloneRow(row);
    n.model = opts[index];
    this.replaceRow(cli, n);
  }

  // 连接测试 = getCliSettings 探测（端点连通性 + 配置文件存在性 + 当前模型名）
  private probe(cli: string): void {
    const row: CcliRowState | null = this.rowByCli(cli);
    if (row === null || row.probing) {
      return;
    }
    const seq: number = this.reloadSeq;
    const n1: CcliRowState = this.cloneRow(row);
    n1.probing = true;
    this.replaceRow(cli, n1);
    void (async (): Promise<void> => {
      let ok: boolean = false;
      let text: string = '';
      try {
        const conn: AtConnection | null =
          await loadConnectionSafe(hostContext(this.getUIContext()));
        if (conn === null) {
          text = t($r('app.string.at_ccli_load_failed'));
        } else {
          const s: Record<string, Object> = await getCliSettings(conn, this.workerName, cli);
          const has: boolean = Object.keys(s).length > 0;
          const mn: string = settingsModelName(s);
          ok = true;
          if (has && mn.length > 0) {
            text =
              `${t($r('app.string.at_ccli_probe_ok'))} · ${t($r('app.string.at_ccli_cfg_exists'))} · ${mn}`;
          } else if (has) {
            text = `${t($r('app.string.at_ccli_probe_ok'))} · ${t($r('app.string.at_ccli_cfg_exists'))}`;
          } else {
            text = `${t($r('app.string.at_ccli_probe_ok'))} · ${t($r('app.string.at_ccli_cfg_missing'))}`;
          }
        }
      } catch (e) {
        text = e instanceof Error ? this.errText(e) : String(e);
      }
      if (seq !== this.reloadSeq) {
        return;
      }
      const cur: CcliRowState | null = this.rowByCli(cli);
      if (cur === null) {
        return;
      }
      const n2: CcliRowState = this.cloneRow(cur);
      n2.probing = false;
      n2.probeOk = ok;
      n2.probeText = ok ? text : `${t($r('app.string.at_ccli_probe_fail'))}：${text}`;
      this.replaceRow(cli, n2);
    })();
  }

  // 保存门 = isDirty（防无谓 PUT）；patch 对象形态保留 model 其余键、
  // baseUrl 空不写键（buildCliModelPatch 内建）；回读失败 = 全量重拉
  private save(cli: string): void {
    const row: CcliRowState | null = this.rowByCli(cli);
    if (row === null || !row.installed || row.saving || !this.isDirty(row)) {
      return;
    }
    const s: Record<string, Object> | null = row.settings;
    if (s === null) {
      return;
    }
    const en: string = this.effectiveName(row);
    const eb: string = this.effectiveBase(row);
    const seq: number = this.reloadSeq;
    const n1: CcliRowState = this.cloneRow(row);
    n1.saving = true;
    this.replaceRow(cli, n1);
    void (async (): Promise<void> => {
      try {
        const conn: AtConnection | null =
          await loadConnectionSafe(hostContext(this.getUIContext()));
        if (conn === null) {
          throw new Error(t($r('app.string.at_ccli_load_failed')));
        }
        if (seq !== this.reloadSeq) {
          return;
        }
        const patch: Record<string, Object> = buildCliModelPatch(cli, s['model'], en, eb);
        await putCliSettings(conn, this.workerName, cli, patch);
        if (seq !== this.reloadSeq) {
          return;
        }
        this.toast(t($r('app.string.at_manage_model_saved')));
        try {
          const rs: Record<string, Object> = await getCliSettings(conn, this.workerName, cli);
          if (seq !== this.reloadSeq) {
            return;
          }
          const cur: CcliRowState | null = this.rowByCli(cli);
          if (cur === null) {
            return;
          }
          const n2: CcliRowState = this.cloneRow(cur);
          n2.settings = rs;
          n2.settingsError = '';
          n2.saving = false;
          n2.probeText = '';
          this.initDraft(n2);
          this.replaceRow(cli, n2);
          this.onChanged();
        } catch (e2) {
          if (seq !== this.reloadSeq) {
            return;
          }
          const cur: CcliRowState | null = this.rowByCli(cli);
          if (cur !== null) {
            const n3: CcliRowState = this.cloneRow(cur);
            n3.saving = false;
            this.replaceRow(cli, n3);
          }
          this.reloadSeq++;
          void this.load();
        }
      } catch (e) {
        if (seq !== this.reloadSeq) {
          return;
        }
        this.toast(e instanceof Error ? this.errText(e) : String(e));
        const cur: CcliRowState | null = this.rowByCli(cli);
        if (cur !== null) {
          const n3: CcliRowState = this.cloneRow(cur);
          n3.saving = false;
          this.replaceRow(cli, n3);
        }
      }
    })();
  }

  // settings 拉取失败 → 单行重试（清错显「加载中…」→ 重拉）
  private retryCli(cli: string): void {
    const row: CcliRowState | null = this.rowByCli(cli);
    if (row === null || !row.installed) {
      return;
    }
    const seq: number = this.reloadSeq;
    const n1: CcliRowState = this.cloneRow(row);
    n1.settings = null;
    n1.settingsError = '';
    this.replaceRow(cli, n1);
    void (async (): Promise<void> => {
      try {
        const conn: AtConnection | null =
          await loadConnectionSafe(hostContext(this.getUIContext()));
        if (conn === null) {
          throw new Error(t($r('app.string.at_ccli_load_failed')));
        }
        const s: Record<string, Object> = await getCliSettings(conn, this.workerName, cli);
        if (seq !== this.reloadSeq) {
          return;
        }
        const cur: CcliRowState | null = this.rowByCli(cli);
        if (cur === null) {
          return;
        }
        const n2: CcliRowState = this.cloneRow(cur);
        n2.settings = s;
        this.initDraft(n2);
        this.replaceRow(cli, n2);
      } catch (e) {
        if (seq !== this.reloadSeq) {
          return;
        }
        const cur: CcliRowState | null = this.rowByCli(cli);
        if (cur === null) {
          return;
        }
        const n2: CcliRowState = this.cloneRow(cur);
        n2.settingsError = e instanceof Error ? this.errText(e) : String(e);
        this.replaceRow(cli, n2);
      }
    })();
  }

  // ---------- 渲染派生（徽标） ----------

  private installedBadgeText(row: CcliRowState): string {
    if (!row.installed) {
      return t($r('app.string.at_ccli_not_installed'));
    }
    return row.version.length > 0
      ? `${t($r('app.string.at_ccli_installed'))} ${row.version}`
      : t($r('app.string.at_ccli_installed'));
  }

  private installedBadgeColor(row: CcliRowState): ResourceColor {
    return row.installed ? $r('app.color.tag_green_text') : $r('app.color.tag_red_text');
  }

  private installedBadgeBg(row: CcliRowState): ResourceColor {
    return row.installed ? $r('app.color.tag_green_bg') : $r('app.color.tag_red_bg');
  }

  private installedBadgeBorder(row: CcliRowState): ResourceColor {
    return row.installed ? $r('app.color.tag_green_border') : $r('app.color.tag_red_border');
  }

  // ForEach key 含全部可变状态位（同 cli 行状态变化才复渲）
  private rowKey(row: CcliRowState): string {
    return `${row.cli}:${row.provider}:${row.model}:${row.settings !== null ? '1' : '0'}` +
      `:${row.settingsError.length}:${row.probing ? '1' : '0'}:${row.probeText.length}` +
      `:${row.saving ? '1' : '0'}:${row.installed ? '1' : '0'}:${row.version}:${row.authConfigured ? '1' : '0'}`;
  }

  @Builder
  cliCard(row: CcliRowState) {
    Column({ space: 10 }) {
      // 头行：CLI 名 + 安装徽标 + 鉴权徽标
      Row({ space: 8 }) {
        Text(codingCliLabel(row.cli))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.installedBadgeText(row))
          .fontSize(UiTokens.fsChip)
          .fontColor(this.installedBadgeColor(row))
          .backgroundColor(this.installedBadgeBg(row))
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 7, right: 7, top: 2, bottom: 2 })
          .border({ width: 1, color: this.installedBadgeBorder(row) })
          .maxLines(1)
        if (row.installed && row.authConfigured) {
          Text(t($r('app.string.at_ccli_auth_configured')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.tag_blue_text'))
            .backgroundColor($r('app.color.tag_blue_bg'))
            .borderRadius(UiTokens.chipRadius)
            .padding({ left: 7, right: 7, top: 2, bottom: 2 })
            .border({ width: 1, color: $r('app.color.tag_blue_border') })
            .maxLines(1)
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (row.installed && row.settingsError.length > 0) {
        // settings 拉取失败 → 错误行 + 单行重试
        Row({ space: 8 }) {
          Text(row.settingsError)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(t($r('app.string.common_retry')))
            .fontSize(UiTokens.fsChip)
            .fontColor(accentColor(this.isDark))
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .onClick((): void => {
              this.retryCli(row.cli);
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      } else if (row.installed && row.settings === null) {
        // settings 加载中
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      } else if (row.installed) {
        // 当前配置行（已保存值）
        Text(this.currentText(row))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        // Provider 选择（qwen-code 对象形态 only）
        if (cliObjectModel(row.cli)) {
          Text(t($r('app.string.at_manage_provider')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
          Select(this.providerOptions(row).map((v: string): SelectOption => {
            return { value: this.providerLabel(row, v) };
          }))
            .value(this.providerLabel(row, row.provider))
            .font({ size: UiTokens.fsSecondary })
            .fontColor($r('app.color.text_primary_strong'))
            .optionFont({ size: UiTokens.fsSecondary })
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(8)
            .width('100%')
            .onSelect((index: number): void => {
              this.pickProvider(row.cli, index);
            })
        }
        // Model 选择（跟随 = 禁用显主模型）
        Text(t($r('app.string.common_model')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
        if (this.modelOptions(row).length > 0) {
          Select(this.modelOptions(row).map((m: string): SelectOption => {
            return { value: m };
          }))
            .value(this.modelValue(row))
            .font({ size: UiTokens.fsSecondary })
            .fontColor($r('app.color.text_primary_strong'))
            .optionFont({ size: UiTokens.fsSecondary })
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(8)
            .width('100%')
            .enabled(this.modelEnabled(row))
            .onSelect((index: number): void => {
              this.pickModel(row.cli, index);
            })
        } else {
          Text(t($r('app.string.at_cli_not_set')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        }
        // 扁平形态说明（无 Provider 维度）
        if (!cliObjectModel(row.cli)) {
          Text(t($r('app.string.at_cli_flat_note')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        }
      } else {
        // 未安装：选择器不显，仅提示
        Text(t($r('app.string.at_cli_not_set')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      }

      // 操作行：测试（探测，恒显）+ 保存（仅 dirty 显）
      Row({ space: 10 }) {
        Blank()
        Text(t($r('app.string.at_ccli_test')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(accentColor(this.isDark))
          .padding({ left: 14, right: 14, top: 6, bottom: 6 })
          .borderRadius(UiTokens.chipRadius)
          .border({ width: 1, color: $r('app.color.line') })
          .opacity(row.probing ? 0.5 : 1)
          .onClick((): void => {
            this.toast(tf($r('app.string.at_ccli_probe_fmt'), codingCliLabel(row.cli)));
            this.probe(row.cli);
          })
        if (this.isDirty(row)) {
          Text(row.saving ? t($r('app.string.at_manage_saving')) : t($r('app.string.common_save')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor(Color.White)
            .padding({ left: 18, right: 18, top: 6, bottom: 6 })
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor(accentColor(this.isDark))
            .opacity(row.saving ? 0.5 : 1)
            .onClick((): void => {
              this.save(row.cli);
            })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 探测结果行
      if (row.probing) {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      } else if (row.probeText.length > 0) {
        Text(row.probeText)
          .fontSize(UiTokens.fsChip)
          .fontColor(row.probeOk ? $r('app.color.status_success') : $r('app.color.status_error'))
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    .width('100%')
    .padding(16)
    .borderRadius(12)
    .backgroundColor($r('app.color.card_bg'))
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    if (!this.l1) {
      // fail-closed：非 L1 不渲染（宿主已门控，双保险）
      Column()
        .width('100%')
        .height(0)
    } else {
      Column({ space: 12 }) {
        // 头行：区块标题 + 刷新
        Row({ space: 8 }) {
          Text(t($r('app.string.at_cli_section_title')))
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            .layoutWeight(1)
          Text(t($r('app.string.common_refresh')))
            .fontSize(UiTokens.fsChip)
            .fontColor(accentColor(this.isDark))
            .padding({ left: 8, right: 8 })
            .onClick((): void => {
              this.toast(t($r('app.string.at_ccli_refreshing')));
              this.reload();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.loading) {
          Text(t($r('app.string.common_loading')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        } else if (this.loadErr.length > 0) {
          Row({ space: 8 }) {
            Text(this.loadErr)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.status_error'))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(t($r('app.string.common_retry')))
              .fontSize(UiTokens.fsChip)
              .fontColor(accentColor(this.isDark))
              .padding({ left: 8, right: 8, top: 4, bottom: 4 })
              .onClick((): void => {
                this.reload();
              })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        } else {
          ForEach(this.rows, (row: CcliRowState): void => {
            this.cliCard(row)
          }, (row: CcliRowState): string => this.rowKey(row))
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
      .margin({ top: 12 })
      .alignItems(HorizontalAlign.Start)
    }
  }
}
