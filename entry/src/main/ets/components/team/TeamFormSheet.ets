/*
 * 团队创建/配置半模态（拆分自 TeamPage teamSheetBuilder/openTeamSheet）：
 * 基础字段 + peerMentions 开关 + 团队默认层 LLM 调优（config 段，字段网格
 * 复用 LlmTuningFields）+ 成员行（Worker Select / 角色三选 / 模型）；
 * 保存=TeamPayload + llmFields 字段级 diff（config）+ 成员模型 diff
 * updateWorker（config）。表单 ts* 状态与写路径内聚本组件；
 * 页面 openTeamSheet 只负责传 team 引用 + 刷候选 + gate。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import {
  TeamInfo, WorkerInfo, HumanInfo, TeamPayload, TeamMemberPayload, WorkerUpdatePayload,
  createTeam, updateTeam, updateWorker, fetchTeamDetail, TeamLlmDetail
} from '../../services/AtTeam';
import { AtConnection } from '../../services/ConnectionStore';
import {
  emptyLlmTuning, diffLlmTuning, findLlmTuningError, LlmTuningError
} from '../../services/LlmTuning';
import { LlmTuningFields, LlmTuningFieldsParam } from '../LlmTuningFields';
import { DialogFrame } from '../DialogFrame';
import {
  ModelUnionState, ModelVerdict, validateModelValue, modelVerdictText
} from '../../services/ModelUnion';
import {
  ModelDraft, ModelFeatures, ModelRowValue, ProviderOption,
  rowFromDraft, buildLocalProviderOptions
} from '../../services/ModelDraft';
import { showToast } from '../PromptUtil';
import { ModelVerdictHint, confirmModelWarn } from './ModelVerdictHint';
import { ModelSettingsFields } from './ModelSettingsFields';
import { hostContext } from '../../services/HostContext';

// 团队创建/配置 sheet 的成员行（name/role/model/provider；provider =
// 统一模型面板 rowFromDraft 写回值，保存时成对下发 diff）
export class MemberRow {
  name: string = '';
  role: string = 'worker'; // team_leader | worker | critic
  model: string = '';
  provider: string = '';
}

@Component
export struct TeamFormSheet {
  // 'create' | 'config'（页面 openTeamSheet 传入，sheet 打开期间不变）
  @Prop mode: string = 'create';
  // config 模式的被配置团队（create 模式为 null；@Prop：sheet 打开期间
  // 轮询重取也要同步，成员行回填不显旧数据）
  @Prop team: TeamInfo | null = null;
  conn: AtConnection | null = null;
  // 在服 Worker（成员行选项源 + 保存时 model diff 基线）
  @Prop workers: WorkerInfo[] = [];
  // 团队管理员候选（现有 Human 列表；宿主从管理面快照传入，沿用现有选择器风格）
  @Prop humans: HumanInfo[] = [];
  // 模型并集候选（页面 openTeamSheet 时已刷新）
  @Prop modelUnion: ModelUnionState = new ModelUnionState();
  // 关 sheet（页面 teamShown=false）/ 保存成功后页面静默重取
  onClose: () => void = (): void => {};
  onSaved: () => void = (): void => {};
  // 内联设置面板（右栏）可选区块：危险区删队 + 未归属 Worker 一键加入
  // （窗口对话框不传 → 不渲染，行为不变）
  @Prop showDanger: boolean = false;
  @Prop deleteBusy: boolean = false;
  onDelete: () => void = (): void => {};
  @Prop standaloneWorkers: string[] = [];
  onAddWorker: (name: string) => void = (name: string): void => { void name; };
  // 内联设置面板标题覆盖（空 = 沿用 create/config 默认标题）
  @Prop sheetTitle: string = '';

  @State tsTeamId: string = '';
  // 团队管理员 Human 资源名（create 必选；config 回填 team.admin）
  @State tsAdmin: string = '';
  @State tsTeamName: string = '';
  @State tsDesc: string = '';
  @State tsHeartbeat: string = '';
  @State tsPeerMentions: boolean = false;
  @State tsSubModel: string = '';
  @State tsHumanMembers: string = '';
  @State tsRows: MemberRow[] = [];
  @State tsSaving: boolean = false;
  // 统一模型面板展开目标（''=收起；'sub'=子代理字段；`row:${idx}`=成员行）。
  // 展开翻转 = ModelSettingsFields 重建 = 草稿重置（插件 open 翻转重置同款）
  @State tsModelEdit: string = '';
  @State tsLlm: Record<string, string> = {};
  // LLM 调优 diff 基线（普通字段：不参与重渲，仅作 diff 源）
  tsLlmBase: Record<string, string> = {};
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx);
    this.themeListener = (snap: ThemeSnapshot): void => {
      void snap;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    this.initSheet();
  }

  aboutToDisappear(): void {
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private workerOf(name: string): WorkerInfo | null {
    for (const w of this.workers) {
      if (w.name === name) {
        return w;
      }
    }
    return null;
  }

  private humanOf(name: string): HumanInfo | null {
    for (const h of this.humans) {
      if (h.name === name) {
        return h;
      }
    }
    return null;
  }

  // 管理员候选：空位（未选）+ 现有 Human 列表；配置模式当前管理员不在列表
  // （人员被删/权限过滤）时保留原名，避免回填显示丢失（保存时由服务端裁定）
  private humanOptions(): string[] {
    const out: string[] = [''];
    for (const h of this.humans) {
      if (h.name.length > 0 && out.indexOf(h.name) < 0) {
        out.push(h.name);
      }
    }
    const cur: string = this.tsAdmin.trim();
    if (cur.length > 0 && out.indexOf(cur) < 0) {
      out.push(cur);
    }
    return out;
  }

  // 选项标签：显示名（账号名）优先，缺显示名用账号名；空位 = 未选占位
  private humanOptionLabel(name: string): string {
    if (name.length === 0) {
      return t($r('app.string.at_team_admin_ph'));
    }
    const h: HumanInfo | null = this.humanOf(name);
    if (h !== null && h.displayName.length > 0) {
      return `${h.displayName}（${name}）`;
    }
    return name;
  }

  // 打开时预填（平移自页面 openTeamSheet：config 回填团队现值 + 成员行 +
  // 团队 LLM 现值异步取；create 单行 team_leader 空表）
  private initSheet(): void {
    if (this.mode === 'config' && this.team !== null) {
      const team: TeamInfo = this.team;
      this.tsTeamId = team.name;
      this.tsTeamName = team.teamName;
      this.tsAdmin = team.admin;
      this.tsDesc = team.description;
      this.tsHeartbeat = team.heartbeatEvery;
      this.tsPeerMentions = team.peerMentions;
      this.tsSubModel = team.subagentModel;
      const rows: MemberRow[] = [];
      for (const m of team.workerMembers) {
        const r: MemberRow = new MemberRow();
        r.name = m.name;
        r.role = m.role;
        const w: WorkerInfo | null = this.workerOf(m.name);
        r.model = w !== null ? w.model : '';
        // provider 基线 = Worker CR 现值（列表投影可能丢 → ''；写回侧
        // 空 provider 永不下发，投影缺失不产生误写）
        r.provider = w !== null ? w.modelProvider : '';
        rows.push(r);
      }
      this.tsRows = rows;
      // 团队默认层 LLM 调优：先落空记录（registry 兜底语义），再异步取
      // 团队现值回填（失败静默降级，Web openCfg pickLlmTuning(team) 同源）
      this.tsLlm = emptyLlmTuning();
      this.tsLlmBase = emptyLlmTuning();
      void this.loadTeamLlm(team.name);
    } else {
      this.tsTeamId = '';
      this.tsAdmin = '';
      this.tsTeamName = '';
      this.tsDesc = '';
      this.tsHeartbeat = '';
      this.tsPeerMentions = false;
      this.tsSubModel = '';
      this.tsHumanMembers = '';
      const row: MemberRow = new MemberRow();
      row.role = 'team_leader';
      this.tsRows = [row];
      this.tsLlm = emptyLlmTuning();
      this.tsLlmBase = emptyLlmTuning();
    }
    this.tsSaving = false;
  }

  // 团队默认层 LLM 调优预填（GET /teams/{name} 顶层 llm*；读失败静默降级
  // 空记录=registry 兜底语义，不阻塞弹窗——WorkerLlmTuningPanel 团队读
  // 失败同款）。仅当 sheet 仍在同一团队 config 态才回填（防跨团队竞态覆盖
  // 编辑态）
  private async loadTeamLlm(teamName: string): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      const d: TeamLlmDetail = await fetchTeamDetail(c, teamName);
      if (this.mode !== 'config' || this.tsTeamId !== teamName) {
        return;
      }
      this.tsLlm = d.llm;
      this.tsLlmBase = d.llm;
    } catch (e) {
      // 降级=保持空记录（成员继承 registry 默认）
    }
  }

  // 团队 LLM 调优草稿回写（整体重赋 @State 触发重渲染，仓内同款模式）
  private setTsLlm(key: string, value: string): void {
    const next: Record<string, string> = {};
    for (const k of Object.keys(this.tsLlm)) {
      next[k] = this.tsLlm[k];
    }
    next[key] = value;
    this.tsLlm = next;
  }

  // 团队 LLM 调优校验行（空串合法=回退默认；非法=「{label}：{message}」）
  private teamLlmErrorText(): string {
    const le: LlmTuningError | null = findLlmTuningError(this.tsLlm);
    if (le === null) {
      return '';
    }
    return `${le.label}：${le.message}`;
  }

  private setRowText(idx: number, field: string, value: string): void {
    const next: MemberRow[] = [];
    for (let i = 0; i < this.tsRows.length; i++) {
      const copy: MemberRow = new MemberRow();
      copy.name = this.tsRows[i].name;
      copy.role = this.tsRows[i].role;
      copy.model = this.tsRows[i].model;
      copy.provider = this.tsRows[i].provider;
      if (i === idx) {
        if (field === 'name') {
          copy.name = value;
        } else {
          copy.model = value;
        }
      }
      next.push(copy);
    }
    this.tsRows = next;
  }

  // 成员行 Worker 选项：候选 = 在服 Worker（排除其它行已选）；行当前名不在候选
  // （配置模式的断引用行）时保留原名可显示——保存时由 missing-ref 校验拦截
  private memberNamesFor(idx: number): string[] {
    const out: string[] = [''];
    const taken: string[] = [];
    for (let i = 0; i < this.tsRows.length; i++) {
      if (i !== idx) {
        const n: string = this.tsRows[i].name.trim();
        if (n.length > 0) {
          taken.push(n);
        }
      }
    }
    for (const w of this.workers) {
      if (taken.indexOf(w.name) < 0 && out.indexOf(w.name) < 0) {
        out.push(w.name);
      }
    }
    const cur: string = this.tsRows[idx].name.trim();
    if (cur.length > 0 && out.indexOf(cur) < 0) {
      out.push(cur);
    }
    return out;
  }

  // 选项标签 = 名字 + 现况（所属团队 · 现用模型），Web workerOptionLabel 同款
  private workerOptionLabel(name: string): string {
    if (name.length === 0) {
      return t($r('app.string.at_team_worker_select_ph'));
    }
    const w: WorkerInfo | null = this.workerOf(name);
    const parts: string[] = [];
    if (w !== null) {
      if (w.team.length > 0) {
        parts.push(w.team);
      }
      if (w.model.length > 0) {
        parts.push(w.model);
      }
    }
    return parts.length > 0 ? `${name} (${parts.join(' · ')})` : name;
  }

  // 选中即预填该 Worker CR 现模型 + provider（diff 基线，Web 同款）
  private setRowWorker(idx: number, name: string): void {
    const w: WorkerInfo | null = this.workerOf(name);
    const model: string = w !== null ? w.model : '';
    const provider: string = w !== null ? w.modelProvider : '';
    const next: MemberRow[] = [];
    for (let i = 0; i < this.tsRows.length; i++) {
      const copy: MemberRow = new MemberRow();
      copy.name = this.tsRows[i].name;
      copy.role = this.tsRows[i].role;
      copy.model = this.tsRows[i].model;
      copy.provider = this.tsRows[i].provider;
      if (i === idx) {
        copy.name = name;
        copy.model = model;
        copy.provider = provider;
      }
      next.push(copy);
    }
    this.tsRows = next;
    // 行身份变化 → 展开中的该行面板基线失效，收起（防旧值写回新行）
    if (this.tsModelEdit === `row:${idx}`) {
      this.tsModelEdit = '';
    }
  }

  private setRowRole(idx: number, role: string): void {
    const next: MemberRow[] = [];
    for (let i = 0; i < this.tsRows.length; i++) {
      const copy: MemberRow = new MemberRow();
      copy.name = this.tsRows[i].name;
      copy.role = this.tsRows[i].role;
      copy.model = this.tsRows[i].model;
      copy.provider = this.tsRows[i].provider;
      if (i === idx) {
        copy.role = role;
      }
      next.push(copy);
    }
    this.tsRows = next;
  }

  private addRow(): void {
    const next: MemberRow[] = [];
    for (const r of this.tsRows) {
      const copy: MemberRow = new MemberRow();
      copy.name = r.name;
      copy.role = r.role;
      copy.model = r.model;
      copy.provider = r.provider;
      next.push(copy);
    }
    const row: MemberRow = new MemberRow();
    next.push(row);
    this.tsRows = next;
  }

  private removeRow(idx: number): void {
    const next: MemberRow[] = [];
    for (let i = 0; i < this.tsRows.length; i++) {
      if (i !== idx) {
        const copy: MemberRow = new MemberRow();
        copy.name = this.tsRows[i].name;
        copy.role = this.tsRows[i].role;
        copy.model = this.tsRows[i].model;
        copy.provider = this.tsRows[i].provider;
        next.push(copy);
      }
    }
    this.tsRows = next;
    // 行移除 → 行索引位移，展开中的行面板基线失效，收起
    if (this.tsModelEdit.length > 0 && this.tsModelEdit.startsWith('row:')) {
      this.tsModelEdit = '';
    }
  }

  // ── 统一模型设置内联面板（插件 CrdCfgModal 11.7 接线：ModelPanelTarget
  // {subagent|row}；保存只写回本表单本地状态，**不发请求**——落盘由 sheet
  // 「保存」统一提交：子代理 → p.subagentModel；成员行 → 逐行 updateWorker
  // 模型对下发（model 非空才发 + provider 非空且异于基线才发）────────────
  private toggleModelEdit(target: string): void {
    if (this.tsSaving) {
      return;
    }
    this.tsModelEdit = this.tsModelEdit === target ? '' : target;
  }

  // 面板 Provider 目录（插件 panelProviders 同源）：真实 Higress provider
  // （modelMapping 键 + 路由绑定 alias）+ 哨兵组（原 AutoComplete 候选
  // 并集 = 在服∪在用∪网关 alias，保自由选能力）
  private panelProviders(): ProviderOption[] {
    return buildLocalProviderOptions(this.modelUnion.gatewayProviders,
      this.modelUnion.gatewayOptions, this.modelUnion.candidates);
  }

  // 成员行写回（rowFromDraft 产物：哨兵 → alias 绑定 / 空；真实 provider
  // 透传）——只改表单状态
  private setRowModel(target: string, model: string, provider: string): void {
    const idx: number = Number(target.substring(4));
    const next: MemberRow[] = [];
    for (let i = 0; i < this.tsRows.length; i++) {
      const copy: MemberRow = new MemberRow();
      copy.name = this.tsRows[i].name;
      copy.role = this.tsRows[i].role;
      copy.model = this.tsRows[i].model;
      copy.provider = this.tsRows[i].provider;
      if (i === idx) {
        copy.model = model;
        copy.provider = provider;
      }
      next.push(copy);
    }
    this.tsRows = next;
  }

  @Builder
  modelPanel(model: string, provider: string, target: string, title: string) {
    ModelSettingsFields({
      model: model,
      provider: provider,
      gateway: this.modelUnion.gatewayOptions,
      features: new ModelFeatures(),
      providers: this.panelProviders(),
      isDark: this.isDark,
      busy: this.tsSaving,
      allowEmptyMain: true,
      title: title,
      runtime: 'qwenpaw',
      onApply: (patch: ModelDraft): void => {
        const back: ModelRowValue = rowFromDraft(patch, this.modelUnion.gatewayOptions);
        if (target === 'sub') {
          // 子代理 = 单模型字符串字段（无 provider 维度；"" = 继承/清空）
          this.tsSubModel = back.model;
        } else {
          this.setRowModel(target, back.model, back.provider);
        }
        this.tsModelEdit = '';
      },
      onCancel: (): void => {
        this.tsModelEdit = '';
      }
    })
  }

  // 未归属 Worker 一键加入（插件 TeamSettingsPane → AddStandaloneWorkers）：
  // 数据层无独立端点，复用 updateTeam 成员全量语义（页面拼当前成员 + 新人）。
  @Builder
  standaloneSection() {
    Column() {
      Text(t($r('app.string.at_team_standalone_section')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
        .margin({ bottom: 4 })
      Text(t($r('app.string.at_team_standalone_hint')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ bottom: 6 })
        .wordBreak(WordBreak.BREAK_ALL)
      ForEach(this.standaloneWorkers, (name: string) => {
        Row() {
          Text(name)
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Row() {
            Text(t($r('app.string.at_team_standalone_add')))
              .fontSize(UiTokens.fsChip)
              .fontColor(Color.White)
          }
          .height(44)
          .padding({ left: 12, right: 12 })
          .borderRadius(22)
          .backgroundColor(accentColor(this.isDark))
          .justifyContent(FlexAlign.Center)
          .enabled(!this.tsSaving)
          .onClick((): void => {
            if (!this.tsSaving) {
              this.onAddWorker(name);
            }
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .padding({ top: 2, bottom: 2 })
      }, (name: string) => `sa:${name}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 16 })
  }

  // 危险区（插件 TeamSettingsPane danger zone）：删队确认 + 6s 撤销由页面承接。
  @Builder
  dangerZone() {
    Column() {
      Text(t($r('app.string.at_team_danger_zone')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.status_error'))
        .width('100%')
      Text(t($r('app.string.at_team_delete_team_hint')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: 4 })
        .wordBreak(WordBreak.BREAK_ALL)
      Row() {
        Text(this.deleteBusy
          ? t($r('app.string.common_saving')) : t($r('app.string.at_team_delete')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
      }
      .height(44)
      .padding({ left: 14, right: 14 })
      .borderRadius(22)
      .backgroundColor($r('app.color.danger_bg'))
      .margin({ top: 8 })
      .justifyContent(FlexAlign.Center)
      .enabled(!this.deleteBusy)
      .onClick((): void => {
        if (!this.deleteBusy) {
          this.onDelete();
        }
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(12)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.danger_bg'))
    .margin({ top: 18 })
  }

  // 校验链：团队 ID 非空 → ≥1 worker 名 → 不重复 → ≥1 team_leader →
  // 模型 verdict=error（路径/URL/空格形态）→ 引用 Worker CR 存在（create + config 双模式）。
  // 模型校验走 ModelUnion 共享版 validateModelValue（候选 = 在服∪在用∪网关 alias）
  private validateTeam(): string {
    if (this.mode === 'create' && this.tsTeamId.trim().length === 0) {
      return t($r('app.string.at_team_team_id_empty'));
    }
    // 团队管理员必选（#1873 新控制器建队强制 admin.name；未选 → 提示且不提交）
    if (this.mode === 'create' && this.tsAdmin.trim().length === 0) {
      return t($r('app.string.at_team_need_admin'));
    }
    // 团队默认层 LLM 调优校验（config 模式段可见时；空串合法=回退默认）
    if (this.mode === 'config') {
      const le: string = this.teamLlmErrorText();
      if (le.length > 0) {
        return le;
      }
    }
    const names: string[] = [];
    const badRows: string[] = [];
    for (const r of this.tsRows) {
      if (r.name.trim().length === 0) {
        return t($r('app.string.at_team_worker_name_empty'));
      }
      if (names.indexOf(r.name.trim()) >= 0) {
        return t($r('app.string.at_team_worker_dup'));
      }
      names.push(r.name.trim());
      const mv: ModelVerdict = validateModelValue(r.model, this.modelUnion.candidates);
      if (mv.level === 'error') {
        badRows.push(`${r.name.trim()}=${r.model.trim()}`);
      }
    }
    if (badRows.length > 0) {
      return tf($r('app.string.at_model_team_bad_rows'), badRows.join('、'));
    }
    if (names.length === 0) {
      return t($r('app.string.at_team_need_leader'));
    }
    let leader: number = 0;
    for (const r of this.tsRows) {
      if (r.role === 'team_leader') {
        leader++;
      }
    }
    if (leader < 1) {
      return t($r('app.string.at_team_need_leader'));
    }
    const missing: string[] = [];
    for (const r of this.tsRows) {
      let found: boolean = false;
      for (const w of this.workers) {
        if (w.name === r.name.trim()) {
          found = true;
          break;
        }
      }
      if (!found) {
        missing.push(r.name.trim());
      }
    }
    if (missing.length > 0) {
      return tf($r('app.string.at_team_worker_missing'), missing.join('、'));
    }
    return '';
  }

  private async saveTeam(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.tsSaving) {
      return;
    }
    const err: string = this.validateTeam();
    if (err.length > 0) {
      this.toast(err);
      return;
    }
    // warn verdict（非空模型不在候选/候选不可用）→ 强写二次确认（Web doCreateTeam warnRows 同款）
    const warnRows: MemberRow[] = [];
    for (const r of this.tsRows) {
      const m: string = r.model.trim();
      if (m.length > 0 && validateModelValue(m, this.modelUnion.candidates).level === 'warn') {
        warnRows.push(r);
      }
    }
    if (warnRows.length > 0) {
      const v: ModelVerdict = validateModelValue(warnRows[0].model.trim(), this.modelUnion.candidates);
      confirmModelWarn(this.getUIContext(), this.isDark,
        tf($r('app.string.at_model_warn_rows'), warnRows.map((r: MemberRow): string => r.name.trim()).join('、'))
          + '\n' + modelVerdictText(v, warnRows[0].model.trim(), this.modelUnion.candidates),
        (): void => {
          void this.saveTeamCore();
        });
      return;
    }
    void this.saveTeamCore();
  }

  private async saveTeamCore(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.tsSaving) {
      return;
    }
    this.tsSaving = true;
    try {
      const p: TeamPayload = new TeamPayload();
      p.name = this.tsTeamId.trim();
      p.admin = this.tsAdmin.trim();
      p.teamName = this.tsTeamName.trim();
      p.description = this.tsDesc.trim();
      p.heartbeatEvery = this.tsHeartbeat.trim();
      p.peerMentions = this.tsPeerMentions;
      p.subagentModel = this.tsSubModel.trim();
      const hm: string[] = this.tsHumanMembers.split(',').map((s: string): string => s.trim());
      for (const s of hm) {
        if (s.length > 0) {
          p.humanMembers.push(s);
        }
      }
      for (const r of this.tsRows) {
        const m: TeamMemberPayload = new TeamMemberPayload();
        m.name = r.name.trim();
        m.role = r.role;
        m.model = r.model.trim();
        p.members.push(m);
      }
      // 团队默认层 LLM 调优：字段级 diff（未改不发；""=清除；非空=覆盖）——
      // 一次配置全团队生效（成员未单独设置时继承，双层口径）
      if (this.mode === 'config') {
        p.llmFields = diffLlmTuning(this.tsLlmBase, this.tsLlm);
      }
      let modelUpdated: number = 0;
      if (this.mode === 'create') {
        await createTeam(c, p);
        this.toast(t($r('app.string.at_team_created')));
      } else {
        await updateTeam(c, p.name, p);
        // 成员模型对 diff（diff 非空才发）：model 非空才发（合并语义，
        // 空 = 不改）；provider 非空且异于基线才发（空 provider 永不
        // 下发，防列表投影基线缺失时误清空——WorkerUpdatePayload 同款）
        for (const r of this.tsRows) {
          const w: WorkerInfo | null = this.workerOf(r.name.trim());
          if (w === null) {
            continue;
          }
          const nextModel: string = r.model.trim();
          const nextProvider: string = r.provider.trim();
          const modelChanged: boolean = w.model !== nextModel;
          const providerChanged: boolean = nextProvider.length > 0 && w.modelProvider !== nextProvider;
          if (!modelChanged && !providerChanged) {
            continue;
          }
          try {
            const wp: WorkerUpdatePayload = new WorkerUpdatePayload();
            wp.model = nextModel;
            if (providerChanged) {
              wp.provider = nextProvider;
              wp.hasProvider = true;
            }
            const up = await updateWorker(c, r.name.trim(), wp);
            void up;
            modelUpdated++;
          } catch (e) {
            this.toast(t($r('app.string.at_team_save_fail')));
          }
        }
        if (modelUpdated > 0) {
          this.toast(tf($r('app.string.at_team_saved_models'), modelUpdated));
        } else {
          this.toast(t($r('app.string.common_saved')));
        }
      }
      this.onClose();
      this.onSaved();
      if (this.mode === 'create') {
        // 建队自检：容器数分钟就绪，5s 后静默回读一次
        setTimeout((): void => {
          this.onSaved();
        }, 5000);
      }
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : String(e);
      this.toast(msg);
    } finally {
      this.tsSaving = false;
    }
  }

  build() {
    // 表单态（ts*）与写路径在本组件 → frame 下推组件内；外壳经 moduleDialogOptions 传组件
    if (this.mode === 'config') {
      // 插件 TeamSettingsPane PaneHeader 口径：保存固定栏头（标题栏 ✕ 左边），
      // 无底部按钮行（返回 = 栏头 backBar / ✕ 关闭）
      DialogFrame({
        title: this.sheetTitle.length > 0 ? this.sheetTitle
          : t($r('app.string.at_team_config_team')),
        onClose: (): void => {
          this.onClose();
        },
        content: (): void => {
          this.formBody();
        },
        titleAction: (): void => {
          this.settingsSaveAction();
        }
      })
    } else {
      DialogFrame({
        title: this.sheetTitle.length > 0 ? this.sheetTitle
          : t($r('app.string.at_team_create_team')),
        onClose: (): void => {
          this.onClose();
        },
        content: (): void => {
          this.formBody();
        },
        actions: (): void => {
          this.sheetButtons(this.tsSaving, (): void => { this.onClose(); },
            (): void => { void this.saveTeam(); })
        }
      })
    }
  }

  // 栏头保存（titleAction；WorkerLlmTuningPanel 同款按钮几何）
  @Builder
  settingsSaveAction() {
    Button(this.tsSaving ? t($r('app.string.common_saving')) : t($r('app.string.common_save')))
      .fontSize(UiTokens.fsChip)
      .height(30)
      .padding({ left: 16, right: 16 })
      .borderRadius(15)
      .fontColor(Color.White)
      .backgroundColor(accentColor(this.isDark))
      .enabled(!this.tsSaving)
      .stateEffect(false)
      .onClick((): void => {
        if (!this.tsSaving) {
          void this.saveTeam();
        }
      })
  }

  @Builder
  formBody() {
    // 滚动由 frame 内容区 Scroll 提供（此处不再自持 Scroll，避免嵌套滚动）
    Column() {
          if (this.mode === 'create') {
            this.teamField(t($r('app.string.at_team_f_team_id')), 'teamId')
            this.teamAdminField()
            this.teamField(t($r('app.string.at_team_f_human_members')), 'humanMembers')
          } else {
            this.teamAdminField()
          }
          this.teamField(t($r('app.string.at_team_f_team_name')), 'teamName')
          this.teamField(t($r('app.string.at_team_f_desc')), 'desc')
          this.teamField(t($r('app.string.at_team_f_heartbeat')), 'heartbeat')
          this.teamField(t($r('app.string.at_team_f_submodel')), 'submodel')
          Row() {
            Text(t($r('app.string.at_team_f_peerm')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
              .layoutWeight(1)
            Toggle({ type: ToggleType.Switch, isOn: this.tsPeerMentions })
              .selectedColor(accentColor(this.isDark))
              .onChange((on: boolean): void => {
                this.tsPeerMentions = on;
              })
          }
          .width('100%')
          .padding({ left: 14, right: 14 })
          .borderRadius(UiTokens.cardRadius)
          .backgroundColor($r('app.color.sheet_card_bg'))
          .margin({ bottom: 18 })
          // 团队默认层 LLM 调优（双层口径；字段网格复用 LlmTuningFields
          // 与 Worker 面板同源同序；保存=字段级 diff 随 updateTeam 落盘）
          if (this.mode === 'config') {
            Text(t($r('app.string.at_team_llm_section')))
              .fontSize(UiTokens.fsSecondary)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary_strong'))
              .width('100%')
              .margin({ bottom: 8 })
            LlmTuningFields(new LlmTuningFieldsParam(this.tsLlm, this.tsSaving,
              (key: string, value: string): void => {
                this.setTsLlm(key, value);
              }))
            if (this.teamLlmErrorText().length > 0) {
              Text(this.teamLlmErrorText())
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.status_error'))
                .width('100%')
                .margin({ top: 6 })
            }
            Text(t($r('app.string.at_team_llm_note')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ top: 6, bottom: 10 })
          }
          Text(t($r('app.string.at_team_f_members')))
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ bottom: 6 })
          ForEach(this.tsRows, (r: MemberRow, idx: number) => {
            this.memberRow(r, idx)
          }, (r: MemberRow, idx: number) => `row:${idx}:${r.name}`)
          // 加成员为瞬时动作 → Row+onClick（不挂 Toggle 内部开关态；44vp）
          Row() {
            Text(`＋ ${t($r('app.string.at_team_add_member'))}`)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
          }
          .height(44)
          .padding({ left: 12, right: 12 })
          .borderRadius(22)
          .backgroundColor($r('app.color.card_bg'))
          .margin({ top: 4 })
          .onClick((): void => {
            this.addRow();
          })
          if (this.mode === 'config' && this.standaloneWorkers.length > 0) {
            this.standaloneSection()
          }
          if (this.mode === 'config' && this.showDanger) {
            this.dangerZone()
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
  }

  @Builder
  teamAdminField() {
    Column() {
      Text(this.mode === 'create'
        ? `${t($r('app.string.at_team_f_admin'))} *`
        : t($r('app.string.at_team_f_admin')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ bottom: 6 })
      Select(this.humanOptions().map((n: string): SelectOption => {
        return { value: this.humanOptionLabel(n) };
      }))
        .value(this.humanOptionLabel(this.tsAdmin.trim()))
        .selected(Math.max(0, this.humanOptions().indexOf(this.tsAdmin.trim())))
        .width('100%')
        .height(50)
        .font({ size: UiTokens.fsBody })
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(UiTokens.cardRadius)
        .onSelect((index: number, _v: string): void => {
          const names: string[] = this.humanOptions();
          this.tsAdmin = index >= 0 && index < names.length ? names[index] : '';
        })
      if (this.humans.length === 0) {
        Text(t($r('app.string.at_team_admin_no_humans')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .margin({ top: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 16 })
  }

  @Builder
  teamField(label: string, key: string) {
    Column() {
      Text(label)
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ bottom: 6 })
      if (key === 'teamId') {
        TextInput({ text: this.tsTeamId, placeholder: 'team-a' })
          .type(InputType.Normal)
          .width('100%')
          .height(50)
          .fontSize(UiTokens.fsBody)
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(UiTokens.cardRadius)
          .onChange((v: string): void => {
            this.tsTeamId = v;
          })
      } else if (key === 'teamName') {
        TextInput({ text: this.tsTeamName, placeholder: '' })
          .type(InputType.Normal)
          .width('100%')
          .height(50)
          .fontSize(UiTokens.fsBody)
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(UiTokens.cardRadius)
          .onChange((v: string): void => {
            this.tsTeamName = v;
          })
      } else if (key === 'desc') {
        TextArea({ text: this.tsDesc, placeholder: '' })
          .width('100%')
          .height(88)
          .fontSize(UiTokens.fsBody)
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(UiTokens.cardRadius)
          .onChange((v: string): void => {
            this.tsDesc = v;
          })
      } else if (key === 'heartbeat') {
        TextInput({ text: this.tsHeartbeat, placeholder: '30m' })
          .type(InputType.Normal)
          .width('100%')
          .height(50)
          .fontSize(UiTokens.fsBody)
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(UiTokens.cardRadius)
          .onChange((v: string): void => {
            this.tsHeartbeat = v;
          })
      } else if (key === 'humanMembers') {
        TextInput({ text: this.tsHumanMembers,
          placeholder: t($r('app.string.at_team_f_human_members')) })
          .type(InputType.Normal)
          .width('100%')
          .height(50)
          .fontSize(UiTokens.fsBody)
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(UiTokens.cardRadius)
          .onChange((v: string): void => {
            this.tsHumanMembers = v;
          })
      } else {
        TextInput({ text: this.tsSubModel, placeholder: '' })
          .type(InputType.Normal)
          .width('100%')
          .height(50)
          .fontSize(UiTokens.fsBody)
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(UiTokens.cardRadius)
          .margin({ bottom: 2 })
          .onChange((v: string): void => {
            this.tsSubModel = v;
          })
        ModelVerdictHint({
          model: this.tsSubModel,
          candidates: this.modelUnion.candidates,
          gatewayLoaded: this.modelUnion.gatewayLoaded
        })
        // 统一模型面板入口（插件 CrdCfgModal subagent 目标「改模型」）
        Row() {
          Text(t($r('app.string.at_model_panel_edit')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
        }
        .height(32)
        .padding({ left: 10, right: 10 })
        .borderRadius(16)
        .backgroundColor($r('app.color.card_bg'))
        .margin({ top: 4 })
        .justifyContent(FlexAlign.Center)
        .enabled(!this.tsSaving)
        .onClick((): void => {
          this.toggleModelEdit('sub');
        })
        if (this.tsModelEdit === 'sub') {
          this.modelPanel(this.tsSubModel, '', 'sub',
            t($r('app.string.at_model_panel_title_subagent')))
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 16 })
  }

  @Builder
  memberRow(r: MemberRow, idx: number) {
    Column() {
      // Worker 名 + 删除钮一行（溢出修复：原三芯片+输入同行 320vp 紧张）
      Row() {
        Select(this.memberNamesFor(idx).map((n: string): SelectOption => {
          return { value: this.workerOptionLabel(n) };
        }))
          .value(this.workerOptionLabel(r.name.trim()))
          .selected(Math.max(0, this.memberNamesFor(idx).indexOf(r.name.trim())))
          .layoutWeight(1)
          .height(44)
          .font({ size: UiTokens.fsBody })
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(10)
          .onSelect((index: number, _v: string): void => {
            const names: string[] = this.memberNamesFor(idx);
            const nm: string = index >= 0 && index < names.length ? names[index] : '';
            this.setRowWorker(idx, nm);
          })
        // 删行为瞬时动作 → Row+onClick（不挂 Toggle 内部开关态；44vp）
        Row() {
          Text(t($r('app.string.at_team_delete')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_error'))
        }
        .height(44)
        .padding({ left: 12, right: 12 })
        .borderRadius(22)
        .backgroundColor($r('app.color.card_bg'))
        .margin({ left: 8 })
        .onClick((): void => {
          this.removeRow(idx);
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      // 角色三选独立一行
      Row({ space: 6 }) {
        this.roleChip(r, idx, 'team_leader', t($r('app.string.at_team_role_leader')))
        this.roleChip(r, idx, 'worker', t($r('app.string.at_team_role_worker')))
        this.roleChip(r, idx, 'critic', t($r('app.string.at_team_role_critic')))
      }
      .width('100%')
      .margin({ top: 6 })
      .alignItems(VerticalAlign.Center)
      // 模型输入独立一行（占满，长模型名不挤压角色芯片）
      TextInput({ text: r.model, placeholder: t($r('app.string.at_team_model_blank')) })
        .type(InputType.Normal)
        .width('100%')
        .height(38)
        .fontSize(UiTokens.fsChip)
        // 小输入框 padding 口径与 input-fix（WfInterruptActions 同款 28vp）一致
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .backgroundColor($r('app.color.sheet_card_bg'))
        .borderRadius(14)
        .margin({ top: 6 })
        .onChange((v: string): void => {
          this.setRowText(idx, 'model', v);
        })
      ModelVerdictHint({
        model: r.model,
        candidates: this.modelUnion.candidates,
        gatewayLoaded: this.modelUnion.gatewayLoaded
      })
      // 统一模型面板入口（插件 CrdCfgModal row 目标「改模型」）
      Row() {
        Text(t($r('app.string.at_model_panel_edit')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .height(32)
      .padding({ left: 10, right: 10 })
      .borderRadius(16)
      .backgroundColor($r('app.color.card_bg'))
      .margin({ top: 4 })
      .justifyContent(FlexAlign.Center)
      .enabled(!this.tsSaving)
      .onClick((): void => {
        this.toggleModelEdit(`row:${idx}`);
      })
      if (this.tsModelEdit === `row:${idx}`) {
        this.modelPanel(r.model, r.provider, `row:${idx}`,
          t($r('app.string.at_model_panel_title_member')) + ' · '
            + (r.name.trim().length > 0 ? r.name.trim() : t($r('app.string.at_model_panel_title_unselected'))))
      }
    }
    .width('100%')
    .padding({ bottom: 10 })
  }

  @Builder
  roleChip(r: MemberRow, idx: number, role: string, label: string) {
    // 状态芯片：选中态底色 = accent（不挂 Toggle 内部开关态；44vp）
    Row() {
      Text(label)
        .fontSize(UiTokens.fsChip)
        .fontColor(r.role === role ? Color.White : $r('app.color.text_secondary'))
    }
    .height(44)
    .padding({ left: 10, right: 10 })
    .borderRadius(22)
    .backgroundColor(r.role === role ? accentColor(this.isDark) : $r('app.color.card_bg'))
    .justifyContent(FlexAlign.Center)
    .onClick((): void => {
      if (r.role !== role) {
        this.setRowRole(idx, role);
      }
    })
  }

  @Builder
  sheetButtons(saving: boolean, onCancel: () => void, onSave: () => void) {
    Row() {
      // 瞬时动作 → Row+onClick（不挂 Toggle 内部开关态）
      Row() {
        Text(t($r('app.string.common_cancel')))
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_secondary'))
      }
      .layoutWeight(1)
      .height(46)
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.card_bg'))
      .onClick((): void => {
        onCancel();
      })
      Row() {
        Text(saving ? t($r('app.string.common_saving')) : t($r('app.string.common_save')))
          .fontSize(UiTokens.fsBody)
          .fontColor(saving ? $r('app.color.text_secondary') : Color.White)
      }
      .layoutWeight(1)
      .height(46)
      .margin({ left: 10 })
      .justifyContent(FlexAlign.Center)
      .backgroundColor(saving ? $r('app.color.card_bg') : accentColor(this.isDark))
      .enabled(!saving)
      .onClick((): void => {
        if (!saving) {
          onSave();
        }
      })
    }
    .width('100%')
    .margin({ top: 12 })
  }
}
