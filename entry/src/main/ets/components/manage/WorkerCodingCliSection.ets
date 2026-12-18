/*
 * WorkerCodingCliSection —— Worker 模型配置弹窗内的「CodingCLI 模型」区块。
 *
 * 插件口径（frontend/src/manage/ModelEditModal.tsx CodingCliModelSection +
 * CliModelEditDialog，仅 Worker 详情 + L1 渲染；Manager 无 workerName 不渲染）：
 *   - 数据 = listCodingCli（探针，固定序、只列 installed）→ 逐个 getCliSettings；
 *   - 行 = CLI 名 + `model · providerId|跟随 Worker` + 跟随 Switch + 状态 +
 *     授权徽标（五态）+ 修改/重试；
 *   - 跟随开 = buildCliModelPatch(cli, settings.model, 主模型, "") → putCliSettings；
 *     跟随关 = 「本地待定」（开关立即变关、不弹回）+ 打开内联编辑器；
 *   - 编辑器（插件是二级 Modal；App 窗口弹窗单例约束 → 内联展开形态）：
 *     Provider chips（「跟随 Worker」哨兵仅 qwen-code 对象形态）+ 模型候选，
 *     授予集非空时候选只列授予的 (provider, model) 对（#1513）；
 *     pairOk = 对象形态须显式 provider 且成对在授予集 / 扁平形态 model 在授予对。
 * 错误口径：App 的 AtRequestError 只带 "HTTP {status}"（响应体 detail 在请求层
 * 已丢），故按 App 约定 describeAtError 原文提示，不做插件 #1514 的分类文案。
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { immersiveControl, immersivePanel } from '../../theme/Immersive';
import { t, tf } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { describeAtError } from '../../services/ConnectionService';
import {
  listCodingCli, getCliSettings, putCliSettings,
  cliModelEntries, cliCurrentModel, cliObjectModel, buildCliModelPatch,
  CliModelEntry, CliCurrentModel
} from '../../services/AtCodingCli';
import {
  MaWorkerPayload, MaSurfaceCap, maSurfaceBadge, maPairAllowed, maLockedAll,
  ModelAccessPair
} from '../../services/AtModelAccess';
import { ModelCandidateField, ModelCandidateGroup } from './ModelCandidateField';
import { showToast } from '../PromptUtil';
import { ConfigurationConstant } from '@kit.AbilityKit';

// 「跟随 Worker（不指定 baseUrl）」的 Provider 哨兵（插件 FOLLOW_PROVIDER 同款）
const FOLLOW_PROVIDER: string = '~follow~';

// 单个 CLI 的设置行（copy-replace 回推：异步写回整体替换 rows 数组触发刷新）
class CliCfgRow {
  cli: string = '';
  settings: Record<string, Object> | null = null;
  error: string = '';
}

@Component
export struct WorkerCodingCliSection {
  conn: AtConnection | null = null;
  workerName: string = '';
  // 已保存的主模型（插件传 currentModel 保存值，非草稿——跟随写入以此为源）
  mainModel: string = '';
  // worker 级授权视图（null = 无授权信息 → 现状行为；插件 fetchModelAccess 404 降级同口径）
  access: MaWorkerPayload | null = null;
  // 弹窗级 fail-closed（已含 L1 豁免：maLockedAll(access) && !l1）
  locked: boolean = false;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  @State rows: CliCfgRow[] = [];
  @State listState: string = 'loading';   // loading | ready | error
  @State listErr: string = '';
  @State editing: string = '';
  @State pendingIndep: string[] = [];
  @State editProvider: string = FOLLOW_PROVIDER;
  @State editModel: string = '';
  @State cliSaving: boolean = false;
  // 全量重拉代数（保存后回读失败 / 重试时 +1；旧异步写回按代数丢弃防 stale）
  private reloadSeq: number = 0;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    void this.load();
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private errText(e: Error): string {
    return describeAtError('', e);
  }

  // 挂载拉取（= 弹窗打开）：探针 → 逐 CLI 设置（串行；最多 3 个 CLI，
  // 串行换取写回确定性——插件并行 + alive 标志，App 用重载代数等价防 stale）
  private load(): void {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.listState = 'error';
      this.listErr = t($r('app.string.at_manage_load_fail'));
      return;
    }
    const seq: number = this.reloadSeq;
    this.listState = 'loading';
    this.listErr = '';
    this.rows = [];
    void (async (): Promise<void> => {
      try {
        const items = await listCodingCli(c, this.workerName);
        if (seq !== this.reloadSeq) {
          return;
        }
        const out: CliCfgRow[] = [];
        for (const it of items) {
          if (!it.installed) {
            continue;   // 探针只列 installed（插件同口径）
          }
          const row: CliCfgRow = new CliCfgRow();
          row.cli = it.cli;
          try {
            row.settings = await getCliSettings(c, this.workerName, it.cli);
          } catch (e) {
            row.error = e instanceof Error ? this.errText(e) : String(e);
          }
          if (seq !== this.reloadSeq) {
            return;
          }
          out.push(row);
        }
        this.listState = 'ready';
        this.rows = out;
      } catch (e) {
        if (seq !== this.reloadSeq) {
          return;
        }
        this.listState = 'error';
        this.listErr = e instanceof Error ? this.errText(e) : String(e);
      }
    })();
  }

  private reload(): void {
    this.reloadSeq++;
    void this.load();
  }

  private rowByCli(cli: string): CliCfgRow | null {
    for (const r of this.rows) {
      if (r.cli === cli) {
        return r;
      }
    }
    return null;
  }

  // copy-replace 回推行数据（ArkTS 数组内对象属性变更不触发渲染）
  private setRowSettings(cli: string, settings: Record<string, Object> | null, error: string): void {
    const out: CliCfgRow[] = [];
    let found: boolean = false;
    for (const r of this.rows) {
      const n: CliCfgRow = new CliCfgRow();
      n.cli = r.cli;
      if (r.cli === cli) {
        n.settings = settings;
        n.error = error;
        found = true;
      } else {
        n.settings = r.settings;
        n.error = r.error;
      }
      out.push(n);
    }
    if (!found) {
      const n: CliCfgRow = new CliCfgRow();
      n.cli = cli;
      n.settings = settings;
      n.error = error;
      out.push(n);
    }
    this.rows = out;
  }

  // 保存成功后回读该 CLI（putCliSettings 已失效 coding-cli 缓存 → 回源）；
  // 回读失败 → 全量重拉（插件 refreshCli catch → setReload 同位）
  private refreshCli(cli: string): void {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const seq: number = this.reloadSeq;
    void (async (): Promise<void> => {
      try {
        const s: Record<string, Object> = await getCliSettings(c, this.workerName, cli);
        if (seq !== this.reloadSeq) {
          return;
        }
        this.setRowSettings(cli, s, '');
      } catch (e) {
        if (seq !== this.reloadSeq) {
          return;
        }
        this.reloadSeq++;
        void this.load();
      }
    })();
  }

  private retryCli(cli: string): void {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const seq: number = this.reloadSeq;
    this.setRowSettings(cli, null, '');   // 清错误 → 呈现「加载中…」（插件 retryCli 同位）
    void (async (): Promise<void> => {
      try {
        const s: Record<string, Object> = await getCliSettings(c, this.workerName, cli);
        if (seq !== this.reloadSeq) {
          return;
        }
        this.setRowSettings(cli, s, '');
      } catch (e) {
        if (seq !== this.reloadSeq) {
          return;
        }
        this.setRowSettings(cli, null, e instanceof Error ? this.errText(e) : String(e));
      }
    })();
  }

  private rowCap(cli: string): MaSurfaceCap | null {
    const a: MaWorkerPayload | null = this.access;
    if (a === null) {
      return null;
    }
    return a.cliCaps.get(cli) ?? null;
  }

  private rowStatus(row: CliCfgRow): string {
    const s: Record<string, Object> | null = row.settings;
    if (s === null) {
      return 'none';
    }
    const cur: CliCurrentModel = cliCurrentModel(s);
    if (cur.name.length === 0) {
      return 'none';
    }
    return cur.name === this.mainModel ? 'follow' : 'indep';
  }

  // 跟随开关：开 = 写主模型（不带 baseUrl = 跟随 Worker 的 provider）；
  // 关 = 本地待定（pendingIndep 立即显示为关）+ 打开编辑器。
  private setFollow(cli: string, follow: boolean): void {
    if (!follow) {
      if (!this.pendingIndep.includes(cli)) {
        const next: string[] = this.pendingIndep.slice();
        next.push(cli);
        this.pendingIndep = next;
      }
      this.openEditor(cli);
      return;
    }
    if (this.pendingIndep.includes(cli)) {
      this.pendingIndep = this.pendingIndep.filter((x: string): boolean => x !== cli);
    }
    const row: CliCfgRow | null = this.rowByCli(cli);
    if (row === null || row.settings === null || this.mainModel.length === 0) {
      return;
    }
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const s: Record<string, Object> = row.settings;
    void (async (): Promise<void> => {
      try {
        const patch: Record<string, Object> = buildCliModelPatch(cli, s['model'], this.mainModel, '');
        await putCliSettings(c, this.workerName, cli, patch);
        this.toast(t($r('app.string.at_cli_follow_ok')));
        this.refreshCli(cli);
      } catch (e) {
        this.toast(e instanceof Error ? this.errText(e) : String(e));
      }
    })();
  }

  private followOn(row: CliCfgRow): boolean {
    return this.rowStatus(row) === 'follow' && !this.pendingIndep.includes(row.cli);
  }

  // 禁用门（插件 Switch disabled 同款）：无设置 / 弹窗级锁定 /
  // 该 CLI 授权 inherit 或 !canEdit / 未配置且无主模型可跟随
  private followDisabled(row: CliCfgRow): boolean {
    if (row.settings === null || this.locked) {
      return true;
    }
    const cap: MaSurfaceCap | null = this.rowCap(row.cli);
    if (cap !== null && (cap.inherit || !cap.canEdit)) {
      return true;
    }
    return this.rowStatus(row) === 'none' && this.mainModel.length === 0;
  }

  private editDisabled(row: CliCfgRow): boolean {
    if (row.settings === null || this.locked) {
      return true;
    }
    const cap: MaSurfaceCap | null = this.rowCap(row.cli);
    return cap !== null && (cap.inherit || !cap.canEdit);
  }

  private openEditor(cli: string): void {
    const row: CliCfgRow | null = this.rowByCli(cli);
    if (row === null || row.settings === null) {
      return;
    }
    const cur: CliCurrentModel = cliCurrentModel(row.settings);
    this.editProvider = cur.providerId !== null ? cur.providerId : FOLLOW_PROVIDER;
    this.editModel = cur.name;
    this.editing = cli;
  }

  // 编辑器关（取消/保存）→ 清 editing + 全部 pendingIndep（插件 onClose 同位）
  private closeEditor(): void {
    this.editing = '';
    this.pendingIndep = [];
  }

  // ---------- 编辑器派生（插件 CliModelEditDialog 同款纯推导，无独立状态） ----------

  private editSettings(): Record<string, Object> | null {
    const row: CliCfgRow | null = this.rowByCli(this.editing);
    return row !== null ? row.settings : null;
  }

  private editEntries(): CliModelEntry[] {
    return cliModelEntries(this.editSettings());
  }

  private editPairs(): ModelAccessPair[] {
    const a: MaWorkerPayload | null = this.access;
    if (a === null) {
      return [];
    }
    return a.cliPairs.get(this.editing) ?? [];
  }

  private entryById(id: string): CliModelEntry | null {
    for (const e of this.editEntries()) {
      if (e.id === id) {
        return e;
      }
    }
    return null;
  }

  private allEntryModels(): string[] {
    const out: string[] = [];
    for (const e of this.editEntries()) {
      for (const m of e.models) {
        if (!out.includes(m)) {
          out.push(m);
        }
      }
    }
    return out;
  }

  // 孤儿 baseUrl：有值但反查不到 provider 条目（手工改过）→ 提示条目由面板维护
  private editOrphaned(): boolean {
    const s: Record<string, Object> | null = this.editSettings();
    if (s === null) {
      return false;
    }
    const cur: CliCurrentModel = cliCurrentModel(s);
    return cur.baseUrl.length > 0 && cur.providerId === null;
  }

  private editChipIds(): string[] {
    const out: string[] = [];
    if (cliObjectModel(this.editing)) {
      out.push(FOLLOW_PROVIDER);
    }
    if (this.editPairs().length > 0) {
      for (const p of this.editPairs()) {
        if (!out.includes(p.provider)) {
          out.push(p.provider);
        }
      }
    } else {
      for (const e of this.editEntries()) {
        if (!out.includes(e.id)) {
          out.push(e.id);
        }
      }
    }
    return out;
  }

  // 所选 Provider 的候选（插件 modelOptionsFor 1:1）：
  // 授予模式 = 授予对的 model（FOLLOW 哨兵 = 全部授予 model）；
  // 目录模式 = 该条目声明的 models（条目缺失/空 → 全部并集）
  private editModelsFor(pid: string): string[] {
    const pairs: ModelAccessPair[] = this.editPairs();
    if (pairs.length > 0) {
      const out: string[] = [];
      for (const p of pairs) {
        const m: string = pid === FOLLOW_PROVIDER ? p.model : (p.provider === pid ? p.model : '');
        if (m.length > 0 && !out.includes(m)) {
          out.push(m);
        }
      }
      return out;
    }
    const e: CliModelEntry | null = this.entryById(pid);
    if (e !== null && e.models.length > 0) {
      return e.models;
    }
    return this.allEntryModels();
  }

  private providerLabel(id: string): string {
    if (id === FOLLOW_PROVIDER) {
      return t($r('app.string.at_cli_follow_worker'));
    }
    const e: CliModelEntry | null = this.entryById(id);
    if (e !== null && e.baseUrl.length > 0) {
      return `${id} · ${e.baseUrl}`;
    }
    return id;
  }

  // 换 Provider → 旧模型不属于新候选则清空（插件 ModelPicker keepModelForProvider 口径）
  private pickEditProvider(id: string): void {
    this.editProvider = id;
    const cur: string = this.editModel;
    if (cur.length === 0) {
      return;
    }
    const opts: string[] = this.editModelsFor(id);
    this.editModel = opts.includes(cur) ? cur : '';
  }

  private editCandidateGroups(): ModelCandidateGroup[] {
    const out: ModelCandidateGroup[] = [];
    for (const id of this.editChipIds()) {
      const g: ModelCandidateGroup = new ModelCandidateGroup();
      g.provider = id;
      g.label = this.providerLabel(id);
      g.models = this.editModelsFor(id);
      out.push(g);
    }
    return out;
  }

  // 保存门（插件 pairOk 1:1）：授予集非空时，对象形态须显式 provider 且
  // (provider, model) 成对在授予集；扁平形态 model 出现在授予对即可
  private editPairOk(): boolean {
    const pairs: ModelAccessPair[] = this.editPairs();
    if (pairs.length === 0) {
      return true;
    }
    const name: string = this.editModel.trim();
    if (cliObjectModel(this.editing)) {
      return this.editProvider !== FOLLOW_PROVIDER && maPairAllowed(pairs, this.editProvider, name);
    }
    return pairs.some((p: ModelAccessPair): boolean => p.model === name);
  }

  private chosenEntry(): CliModelEntry | null {
    if (this.editProvider === FOLLOW_PROVIDER) {
      return null;
    }
    return this.entryById(this.editProvider);
  }

  private saveEdit(): void {
    const cli: string = this.editing;
    const name: string = this.editModel.trim();
    const c: AtConnection | null = this.conn;
    const s: Record<string, Object> | null = this.editSettings();
    if (cli.length === 0 || name.length === 0 || c === null || s === null ||
      this.cliSaving || !this.editPairOk()) {
      return;
    }
    const chosen: CliModelEntry | null = this.chosenEntry();
    this.cliSaving = true;
    void (async (): Promise<void> => {
      try {
        const patch: Record<string, Object> =
          buildCliModelPatch(cli, s['model'], name, chosen !== null ? chosen.baseUrl : '');
        await putCliSettings(c, this.workerName, cli, patch);
        this.toast(t($r('app.string.at_manage_model_saved')));
        this.refreshCli(cli);
        this.closeEditor();
      } catch (e) {
        this.toast(e instanceof Error ? this.errText(e) : String(e));
      } finally {
        this.cliSaving = false;
      }
    })();
  }

  // ---------- 渲染派生 ----------

  private badgeText(cli: string): string {
    const b = maSurfaceBadge(this.rowCap(cli));
    if (b.kind === 'editable') {
      return t($r('app.string.at_cli_badge_editable'));
    }
    if (b.kind === 'inherited') {
      return tf($r('app.string.at_cli_badge_inherited'), b.from.length > 0 ? b.from : '—');
    }
    if (b.kind === 'not_granted') {
      return t($r('app.string.at_cli_badge_not_granted'));
    }
    if (b.kind === 'byok') {
      return t($r('app.string.at_cli_badge_byok'));
    }
    return t($r('app.string.at_cli_badge_readonly'));
  }

  // 徽标色（插件 Tag 颜色映射：green/blue/red/orange/default；blue = 主题 accent）
  private badgeColor(cli: string): ResourceColor {
    const b = maSurfaceBadge(this.rowCap(cli));
    if (b.kind === 'editable') {
      return $r('app.color.status_success');
    }
    if (b.kind === 'inherited') {
      return accentColor(this.isDark);
    }
    if (b.kind === 'not_granted') {
      return $r('app.color.status_error');
    }
    if (b.kind === 'byok') {
      return $r('app.color.status_warning');
    }
    return $r('app.color.text_tertiary');
  }

  private statusLabel(row: CliCfgRow): string {
    const st: string = this.rowStatus(row);
    if (st === 'follow') {
      return t($r('app.string.at_cli_follow_main'));
    }
    if (st === 'indep') {
      return t($r('app.string.at_cli_status_indep'));
    }
    return t($r('app.string.at_cli_not_set'));
  }

  // 开关禁用原因（插件 Switch title 口径；accessibilityText 承载）
  private followHint(row: CliCfgRow): string {
    if (row.settings === null) {
      return t($r('app.string.at_cli_not_installed'));
    }
    if (this.locked) {
      return t($r('app.string.at_cli_locked_hint'));
    }
    const cap: MaSurfaceCap | null = this.rowCap(row.cli);
    if (cap !== null && cap.inherit) {
      return t($r('app.string.at_cli_follow_hint'));
    }
    if (cap !== null && !cap.canEdit) {
      return t($r('app.string.at_cli_no_perm'));
    }
    return '';
  }

  @Builder
  cliRow(row: CliCfgRow) {
    Row({ space: 8 }) {
      Text(row.cli)
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .constraintSize({ minWidth: 76, maxWidth: 96 })
      if (row.error.length > 0) {
        Text(row.error)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      } else if (row.settings === null) {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .layoutWeight(1)
      } else {
        Text(`${this.rowStatusText(row)} · ${this.rowProviderText(row)}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      Toggle({ type: ToggleType.Switch, isOn: this.followOn(row) })
        .selectedColor(accentColor(this.isDark))
        .enabled(!this.followDisabled(row))
        .accessibilityText(this.followHint(row).length > 0
          ? this.followHint(row) : t($r('app.string.at_cli_follow_main')))
        .onChange((on: boolean): void => {
          this.setFollow(row.cli, on);
        })
      Text(this.statusLabel(row))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
      if (this.rowCap(row.cli) !== null) {
        Text(this.badgeText(row.cli))
          .fontSize(UiTokens.fsChip)
          .fontColor(this.badgeColor(row.cli))
          .backgroundColor(this.isDark ? 'rgba(255,255,255,0.08)' : 'rgba(0,0,0,0.05)')
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 7, right: 7, top: 3, bottom: 3 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 110 })
      }
      if (row.error.length > 0) {
        Text(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsChip)
          .fontColor(accentColor(this.isDark))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .onClick((): void => {
            this.retryCli(row.cli);
          })
      } else {
        Text(t($r('app.string.at_cli_edit')))
          .fontSize(UiTokens.fsChip)
          .fontColor(this.editDisabled(row) ? $r('app.color.text_tertiary') : accentColor(this.isDark))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .onClick((): void => {
            if (!this.editDisabled(row)) {
              this.openEditor(row.cli);
            }
          })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  private rowStatusText(row: CliCfgRow): string {
    const s: Record<string, Object> | null = row.settings;
    if (s === null) {
      return '';
    }
    const cur: CliCurrentModel = cliCurrentModel(s);
    return cur.name.length > 0 ? cur.name : t($r('app.string.at_cli_not_set'));
  }

  private rowProviderText(row: CliCfgRow): string {
    const s: Record<string, Object> | null = row.settings;
    if (s === null) {
      return '';
    }
    const cur: CliCurrentModel = cliCurrentModel(s);
    return cur.providerId !== null ? cur.providerId : t($r('app.string.at_cli_follow_worker'));
  }

  @Builder
  providerChip(id: string) {
    Text(this.providerLabel(id))
      .fontSize(UiTokens.fsChip)
      .fontColor(this.editProvider === id ? Color.White : $r('app.color.text_secondary'))
      .backgroundColor(this.editProvider === id
        ? accentColor(this.isDark) : $r('app.color.card_bg'))
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 190 })
      .margin({ right: 6, bottom: 6 })
      .onClick((): void => {
        this.pickEditProvider(id);
      })
  }

  @Builder
  editPanel() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text(`${this.editing} · ${t($r('app.string.at_cli_section_title'))}`)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
        Text(t($r('app.string.common_cancel')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 6, right: 6 })
          .onClick((): void => {
            this.closeEditor();
          })
      }
      .width('100%')
      if (!cliObjectModel(this.editing)) {
        Text(t($r('app.string.at_cli_flat_note')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
      }
      if (cliObjectModel(this.editing) &&
        (this.editEntries().length === 0 || this.editOrphaned())) {
        Text(t($r('app.string.at_cli_entries_managed')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }
      // Provider 只用于候选过滤 + 写 model.baseUrl（消歧键），不提交独立字段
      if (this.editChipIds().length > 0) {
        Text(t($r('app.string.at_manage_provider')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
        Flex({ direction: FlexDirection.Row, wrap: FlexWrap.Wrap,
          justifyContent: FlexAlign.Start, alignItems: ItemAlign.Center }) {
          ForEach(this.editChipIds(), (id: string): void => {
            this.providerChip(id)
          }, (id: string): string => id)
        }
        .width('100%')
      }
      Text(t($r('app.string.at_manage_model_label')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      ModelCandidateField({
        label: '',
        value: this.editModel,
        placeholder: t($r('app.string.at_manage_model_ph')),
        groups: this.editCandidateGroups(),
        isDark: this.isDark,
        onInput: (v: string): void => {
          this.editModel = v;
        },
        onPick: (m: string, p: string): void => {
          if (p.length > 0 && p !== this.editProvider) {
            this.editProvider = p;
          }
          this.editModel = m;
        },
        onClear: (): void => {
          this.editModel = '';
        }
      })
      if (!this.editPairOk()) {
        Text(t($r('app.string.at_cli_pair_not_allowed')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_warning'))
          .width('100%')
      }
      Row({ space: 10 }) {
        Blank()
        Text(this.cliSaving ? t($r('app.string.at_manage_saving')) : t($r('app.string.common_save')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(Color.White)
          .padding({ left: 18, right: 18, top: 8, bottom: 8 })
          .borderRadius(UiTokens.chipRadius)
          .backgroundColor(accentColor(this.isDark))
          .systemMaterial(immersiveControl())
          .opacity(this.cliSaving || this.editModel.trim().length === 0 || !this.editPairOk() ? 0.5 : 1)
          .onClick((): void => {
            this.saveEdit();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding(10)
    .borderRadius(10)
    .backgroundColor($r('app.color.sheet_card_bg'))
    .systemMaterial(immersivePanel())
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    if (this.listState === 'ready' && this.rows.length === 0) {
      // 未装任何 CLI → 不渲染区块（build 必须有根节点）
      Column()
        .width('100%')
        .height(0)
    } else {
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Text(t($r('app.string.at_cli_section_title')))
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
          Blank()
          Text(t($r('app.string.common_refresh')))
            .fontSize(UiTokens.fsChip)
            .fontColor(accentColor(this.isDark))
            .padding({ left: 8, right: 8 })
            .onClick((): void => {
              this.reload();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (this.listState === 'loading') {
          Text(t($r('app.string.common_loading')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        } else if (this.listState === 'error') {
          Row({ space: 8 }) {
            Text(this.listErr)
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
          ForEach(this.rows, (row: CliCfgRow): void => {
            this.cliRow(row)
          }, (row: CliCfgRow): string =>
            `${row.cli}:${row.settings !== null ? '1' : '0'}:${row.error.length}`)
        }

        if (this.editing.length > 0 && this.editSettings() !== null) {
          this.editPanel()
        }
      }
      .width('100%')
      .padding(12)
      .borderRadius(12)
      .backgroundColor($r('app.color.card_bg'))
      .systemMaterial(immersivePanel())
      .alignItems(HorizontalAlign.Start)
    }
  }
}
