/*
 * 人员工作区访问大弹窗（插件 #1502 HumanWorkspaceAccessModal +
 * WorkspaceAccessEditor 管理面移植）。
 *
 * 数据层 AtWorkspaceAccess.ets（端点族与插件 workspaceAccess.ts 同语义；复用现有
 * GET/PUT /humans/{name}，App 数据面已有该端点）：
 *   - 读：getHumanWorkspaceAccess（GET，flat/spec 双形状）+ fetchWsTeams（GET /teams，
 *     候选 + humanMembers 成员关系；404/403 → 团队降级自由输入）；
 *   - 保存：saveHumanWorkspaceAccess（读-改-写只动 workspaceAccess，PUT 404/405 →
 *     PATCH merge-patch 兜底；{} = 清空两列表，绝不发 null）；
 *   - 验证：verifyHumanWorkspaceAccessSaved（保存后 re-GET，silent-drop 检测；
 *     未回读 → 告警「当前控制器版本不支持工作区访问（保存未生效）」，
 *     弹窗保留、不断言保存失败——插件 verifyWorkspaceAccessSaved 1:1）。
 *
 * UI 契约（对齐插件 WorkspaceAccessEditor）：
 *   - 默认访问（只读：成员对 files/** 读写；defaultTeams = accessibleTeams ∪
 *     humanMembers 含该人员的团队；不写字段）；
 *   - Grants（read|readwrite，raise only）/ Restrictions（none|read，收窄默认）；
 *   - 每条规则 = 团队（自由输入）+ 路径 chips（* / ** 支持，添加/删除）+
 *     模式（按列表限定 chips）+ 删除；
 *   - 空列表 = 「未配置（继承默认）」；行内红字 = 该规则的结构化 issue；
 *   - 非 L1 → 只读（输入禁用 + 保存禁用）；保存门 = L1 + dirty + 无 issue；
 *   - 错误三态（插件 HumanWorkspaceAccessModal 1:1）：loadErr（加载失败 →
 *     只渲染错误、不渲染空编辑器）/ saveWarn（re-GET 未验证 → 告警保窗）/
 *     saveErr（保存失败 → 「保存失败」+ 描述）；标题 = 「工作区访问（{name}）」
 *     仅 wire 名（不带 displayName）。
 *
 * 移动端形态差异（文档化）：插件 antd.Select 团队下拉 → App TextInput 自由输入
 * （插件 teams 不可用时的降级形态，App 统一用之，避免多一套 Select）；插件
 * WorkspacePathPicker「浏览…」目录树未移植（仅手动输入路径，插件无 humanName
 * 同款降级）。行级子组件活性：同 modelAccess 口径——每行自持 @State，击键只重渲
 * 行自身（焦点不失、行内红字实时），父级经 onRule 回调 copy-replace 同步。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { HumanInfo, WorkspaceAccess, WorkspaceAccessRule } from '../../services/team/teamTypes';
import { hfErrorText } from '../../services/AtHumanFiles';
import {
  WS_GRANT_MODES,
  WS_RESTRICTION_MODES,
  WS_MAX_PATHS_PER_RULE,
  nextWsUid,
  validateWsAccessPath,
  validateWsAccess,
  buildWsAccessPayload,
  getHumanWorkspaceAccess,
  saveHumanWorkspaceAccess,
  verifyHumanWorkspaceAccessSaved,
  fetchWsTeams,
  WsTeams,
  WsAccessVerifyResult
} from '../../services/AtWorkspaceAccess';
import { DialogFrame } from '../DialogFrame';
import { hostContext } from '../../services/HostContext';
import { showToast } from '../PromptUtil';

// 深拷贝（保 uid）：重置从基线副本取，行实例从独立副本初始化
function cloneWsRules(list: WorkspaceAccessRule[]): WorkspaceAccessRule[] {
  return list.map((r: WorkspaceAccessRule): WorkspaceAccessRule => {
    const c: WorkspaceAccessRule = new WorkspaceAccessRule();
    c.uid = r.uid;
    c.team = r.team;
    c.paths = r.paths.slice();
    c.mode = r.mode;
    return c;
  });
}

// 一条规则行：自持 team/mode/paths/pathDraft 文本态，每次变更向父级 copy-replace 回推。
// 行内红字由本地 @State（空团队/无路径/超限/模式越界/非法路径）+ @Prop 跨行态
// （dupTeam/unknownTeam）实时合成；父级模型保存载荷与 dirty 判定始终一致。
@Component
struct WsRuleRow {
  initRule: WorkspaceAccessRule = new WorkspaceAccessRule();
  // 'grants' | 'restrictions'（决定模式值域 + 默认模式）
  list: string = 'grants';
  @Prop isDark: boolean = false;
  @Prop canEdit: boolean = true;
  // 跨行校验（父级按全列表计算，随击键更新）
  @Prop dupTeam: boolean = false;
  @Prop unknownTeam: boolean = false;
  onRule: (r: WorkspaceAccessRule) => void = (): void => {};
  onRemove: () => void = (): void => {};

  @State team: string = '';
  @State mode: string = 'read';
  @State paths: string[] = [];
  @State pathDraft: string = '';

  aboutToAppear(): void {
    this.team = this.initRule.team;
    this.mode = this.initRule.mode;
    this.paths = this.initRule.paths.slice();
  }

  private modeOptions(): string[] {
    return this.list === 'grants' ? WS_GRANT_MODES : WS_RESTRICTION_MODES;
  }

  private modeLabel(m: string): string {
    if (m === 'read') {
      return t($r('app.string.at_ws_mode_read'));
    }
    if (m === 'readwrite') {
      return t($r('app.string.at_ws_mode_readwrite'));
    }
    if (m === 'none') {
      return t($r('app.string.at_ws_mode_none'));
    }
    return m;
  }

  private allowedText(): string {
    return this.list === 'grants' ? 'read / readwrite' : 'none / read';
  }

  private push(): void {
    const r: WorkspaceAccessRule = new WorkspaceAccessRule();
    r.uid = this.initRule.uid;
    r.team = this.team;
    r.mode = this.mode;
    r.paths = this.paths.slice();
    this.onRule(r);
  }

  private addPath(): void {
    const p: string = this.pathDraft.trim();
    if (p.length === 0) {
      this.pathDraft = '';
      return;
    }
    if (this.paths.indexOf(p) >= 0) {
      this.pathDraft = '';
      return;
    }
    if (this.paths.length >= WS_MAX_PATHS_PER_RULE) {
      this.pathDraft = '';
      return;
    }
    this.paths = this.paths.concat([p]);
    this.pathDraft = '';
    this.push();
  }

  private removePath(idx: number): void {
    this.paths = this.paths.filter((_p: string, j: number): boolean => j !== idx);
    this.push();
  }

  // 行内红字：本地 @State 校验 + @Prop 跨行校验，逐条映射 i18n
  private issueTexts(): string[] {
    const out: string[] = [];
    const team: string = this.team.trim();
    if (team.length === 0) {
      out.push(t($r('app.string.at_ws_issue_empty_team')));
    } else if (this.dupTeam) {
      out.push(t($r('app.string.at_ws_issue_dup_team')));
    } else if (this.unknownTeam) {
      out.push(tf($r('app.string.at_ws_issue_unknown_team'), team));
    }
    const n: number = this.paths.length;
    if (n === 0) {
      out.push(t($r('app.string.at_ws_issue_no_paths')));
    } else if (n > WS_MAX_PATHS_PER_RULE) {
      out.push(tf($r('app.string.at_ws_issue_too_many_paths'), n));
    }
    if (this.modeOptions().indexOf(this.mode) < 0) {
      out.push(tf($r('app.string.at_ws_issue_bad_mode'), this.mode, this.allowedText()));
    }
    for (const p of this.paths) {
      if (validateWsAccessPath(p) !== null) {
        out.push(tf($r('app.string.at_ws_issue_bad_path'), p));
      }
    }
    return out;
  }

  @Builder
  modeChip(m: string) {
    Text(this.modeLabel(m))
      .fontSize(UiTokens.fsChip)
      .fontColor(this.mode === m ? Color.White : $r('app.color.text_secondary'))
      .backgroundColor(this.mode === m ? accentColor(this.isDark) : $r('app.color.card_bg'))
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 8, right: 8, top: 4, bottom: 4 })
      .margin({ left: 6 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 72 })
      .onClick((): void => {
        if (this.canEdit) {
          this.mode = m;
          this.push();
        }
      })
  }

  build() {
    Column({ space: 6 }) {
      // 首行：团队输入 + 模式 chips + 删除
      Row() {
        TextInput({ placeholder: t($r('app.string.at_ws_team_ph')), text: this.team })
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.card_surface'))
          .borderRadius(10)
          .padding({ left: 10, right: 10 })
          .height(36)
          .layoutWeight(1)
          .enabled(this.canEdit)
          .onChange((v: string): void => {
            this.team = v;
            this.push();
          })
        ForEach(this.modeOptions(), (m: string): void => {
          this.modeChip(m)
        }, (m: string): string => `mode:${m}`)
        if (this.canEdit) {
          Row() {
            Image($r('app.media.x'))
              .width(14)
              .height(14)
              .fillColor($r('app.color.status_error'))
          }
          .width(32)
          .height(32)
          .justifyContent(FlexAlign.Center)
          .margin({ left: 2 })
          .onClick((): void => {
            this.onRemove();
          })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 路径 chips + 输入 + 添加
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        ForEach(this.paths, (p: string, idx: number): void => {
          Row() {
            Text(p)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.canEdit) {
              Image($r('app.media.x'))
                .width(11)
                .height(11)
                .fillColor($r('app.color.text_tertiary'))
                .margin({ left: 4 })
            }
          }
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .borderRadius(UiTokens.chipRadius)
          .backgroundColor($r('app.color.card_bg'))
          .onClick((): void => {
            if (this.canEdit) {
              this.removePath(idx);
            }
          })
        }, (p: string, idx: number): string => `path:${p}:${idx}`)
        if (this.canEdit) {
          Row() {
            TextInput({ placeholder: t($r('app.string.at_ws_path_ph')), text: this.pathDraft })
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_primary_strong'))
              .placeholderColor($r('app.color.placeholder'))
              .backgroundColor($r('app.color.card_surface'))
              .borderRadius(10)
              .padding({ left: 10, right: 10 })
              .height(28)
              .width(150)
              .onChange((v: string): void => {
                this.pathDraft = v;
              })
              .onSubmit((): void => {
                this.addPath();
              })
            Row() {
              Text('+')
                .fontSize(16)
                .fontColor(Color.White)
            }
            .width(28)
            .height(28)
            .borderRadius(14)
            .backgroundColor(accentColor(this.isDark))
            .justifyContent(FlexAlign.Center)
            .margin({ left: 6 })
            .onClick((): void => {
              this.addPath();
            })
          }
          .alignItems(VerticalAlign.Center)
        }
      }
      .width('100%')

      // 行内红字
      ForEach(this.issueTexts(), (msg: string, idx: number): void => {
        Text(msg)
          .fontSize(11)
          .fontColor($r('app.color.status_error'))
          .width('100%')
      }, (msg: string, idx: number): string => `iss:${idx}:${msg}`)
    }
    .width('100%')
    .padding(10)
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(10)
  }
}

// 人员工作区访问大弹窗：默认访问说明 + grants/restrictions 规则编辑 + 保存（L1 才放行）
@Component
export struct ManageWsAccessDialog {
  conn: AtConnection | null = null;
  human: HumanInfo | null = null;
  // 仅 L1 管理员可保存；false = 只读
  isL1: boolean = false;
  onClose: () => void = (): void => {};
  // 保存成功后的页面级静默重取
  onSaved: () => void = (): void => {};

  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State loading: boolean = true;
  @State saving: boolean = false;
  // 错误三态（插件 1:1：loadErr = 加载失败描述 / saveErr = 保存失败描述 /
  // saveWarn = re-GET 未验证告警；文案经 hfErrorText 状态映射）
  @State loadErr: string = '';
  @State saveErr: string = '';
  @State saveWarn: string = '';
  // 覆盖层（未改动 = 基线副本；与基线不同 = dirty）
  @State grants: WorkspaceAccessRule[] = [];
  @State restrictions: WorkspaceAccessRule[] = [];
  @State baselineGrants: WorkspaceAccessRule[] = [];
  @State baselineRestrictions: WorkspaceAccessRule[] = [];
  @State baselineJson: string = '';
  // /teams 候选（null = 端点不可用 → 团队降级自由输入 + 跳过不存在校验）
  @State teamOptions: string[] | null = null;
  @State teamsUnavailable: boolean = false;
  // 默认团队（accessibleTeams ∪ humanMembers 含该人员的团队；只读展示）
  @State defaultTeams: string[] = [];
  // 重置代：并入规则行 key → 整块重建、行从基线副本重新初始化
  @State resetRev: number = 0;
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    void this.load();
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

  private computeDefaultTeams(humanName: string, membership: Record<string, string[]>): string[] {
    const out: string[] = [];
    const h: HumanInfo | null = this.human;
    if (h !== null) {
      for (const at of h.accessibleTeams) {
        if (out.indexOf(at) < 0) {
          out.push(at);
        }
      }
    }
    for (const team of Object.keys(membership)) {
      if (membership[team].indexOf(humanName) >= 0 && out.indexOf(team) < 0) {
        out.push(team);
      }
    }
    return out;
  }

  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const h: HumanInfo | null = this.human;
    if (c === null || h === null || h.name.length === 0) {
      this.loading = false;
      return;
    }
    try {
      const teamsP: Promise<WsTeams> = fetchWsTeams(c);
      const access: WorkspaceAccess | null = await getHumanWorkspaceAccess(c, h.name);
      const teams: WsTeams = await teamsP;
      const g: WorkspaceAccessRule[] = access !== null ? access.grants : [];
      const r: WorkspaceAccessRule[] = access !== null ? access.restrictions : [];
      this.grants = g;
      this.restrictions = r;
      this.baselineGrants = cloneWsRules(g);
      this.baselineRestrictions = cloneWsRules(r);
      const base: WorkspaceAccess = new WorkspaceAccess();
      base.grants = g;
      base.restrictions = r;
      this.baselineJson = JSON.stringify(buildWsAccessPayload(base));
      this.teamOptions = teams.unavailable ? null : teams.teams;
      this.teamsUnavailable = teams.unavailable;
      this.defaultTeams = this.computeDefaultTeams(h.name, teams.membership);
      this.loadErr = '';
    } catch (e) {
      // 插件 1:1：loadErr = hfErrorText(e)（状态 → 文案映射），只渲染错误、不渲染空编辑器
      this.loadErr = hfErrorText(e instanceof Error ? e : new Error(String(e)));
    }
    this.loading = false;
  }

  private currentAccess(): WorkspaceAccess {
    const a: WorkspaceAccess = new WorkspaceAccess();
    a.grants = this.grants;
    a.restrictions = this.restrictions;
    return a;
  }

  private dirty(): boolean {
    return JSON.stringify(buildWsAccessPayload(this.currentAccess())) !== this.baselineJson;
  }

  private issueCount(): number {
    return validateWsAccess(this.currentAccess(), this.teamOptions).length;
  }

  private canSave(): boolean {
    return this.isL1 && !this.loading && !this.saving && this.dirty() && this.issueCount() === 0;
  }

  private countTeam(rules: WorkspaceAccessRule[], target: string): number {
    let n: number = 0;
    for (const r of rules) {
      if (r.team.trim() === target) {
        n++;
      }
    }
    return n;
  }

  private isUnknown(team: string): boolean {
    const to: string[] | null = this.teamOptions;
    if (to === null || team.length === 0) {
      return false;
    }
    return to.indexOf(team) < 0;
  }

  private ruleChanged(list: string, nr: WorkspaceAccessRule): void {
    if (list === 'grants') {
      const arr: WorkspaceAccessRule[] = this.grants.slice();
      for (let i = 0; i < arr.length; i++) {
        if (arr[i].uid === nr.uid) {
          arr[i] = nr;
          break;
        }
      }
      this.grants = arr;
    } else {
      const arr: WorkspaceAccessRule[] = this.restrictions.slice();
      for (let i = 0; i < arr.length; i++) {
        if (arr[i].uid === nr.uid) {
          arr[i] = nr;
          break;
        }
      }
      this.restrictions = arr;
    }
  }

  private ruleRemoved(list: string, uid: number): void {
    if (list === 'grants') {
      this.grants = this.grants.filter((r: WorkspaceAccessRule): boolean => r.uid !== uid);
    } else {
      this.restrictions = this.restrictions.filter((r: WorkspaceAccessRule): boolean => r.uid !== uid);
    }
  }

  private addRule(list: string): void {
    const r: WorkspaceAccessRule = new WorkspaceAccessRule();
    r.uid = nextWsUid();
    r.team = '';
    r.paths = [];
    r.mode = list === 'grants' ? 'read' : 'none';
    if (list === 'grants') {
      this.grants = this.grants.concat([r]);
    } else {
      this.restrictions = this.restrictions.concat([r]);
    }
  }

  private reset(): void {
    this.grants = cloneWsRules(this.baselineGrants);
    this.restrictions = cloneWsRules(this.baselineRestrictions);
    this.resetRev++;
  }

  // 插件 doSave 1:1：issues>0 → warning 先修正红字（插件 ok 按钮同条件
  // disabled 不可达，App 按钮为 opacity 门仍可点 → 补提示）；保存成功 →
  // re-GET 验证 → verified 才更新基线 + toast + 关窗，未验证 → saveWarn
  // 告警保窗（不更新基线、不断言失败）；catch → saveErr = hfErrorText。
  private async doSave(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const h: HumanInfo | null = this.human;
    if (c === null || h === null || !this.isL1 || this.loading || this.saving || !this.dirty()) {
      return;
    }
    if (this.issueCount() > 0) {
      this.toast(t($r('app.string.at_ws_save_issues')));
      return;
    }
    this.saving = true;
    this.saveErr = '';
    this.saveWarn = '';
    try {
      await saveHumanWorkspaceAccess(c, h.name, this.currentAccess());
      const v: WsAccessVerifyResult = await verifyHumanWorkspaceAccessSaved(c, h.name, this.currentAccess());
      if (v.verified) {
        this.baselineJson = JSON.stringify(buildWsAccessPayload(this.currentAccess()));
        this.baselineGrants = cloneWsRules(this.grants);
        this.baselineRestrictions = cloneWsRules(this.restrictions);
        this.toast(t($r('app.string.at_ws_saved')));
        this.onSaved();
        this.onClose();
      } else {
        // silent-drop 检测：re-GET 未含所存内容 → 旧控制器静默丢弃未知字段，
        // 或 #1502 快照控制器不回显（同口径告警；保窗、不更新基线）
        this.saveWarn = t($r('app.string.at_ws_verify_fail'));
      }
    } catch (e) {
      this.saveErr = hfErrorText(e instanceof Error ? e : new Error(String(e)));
    }
    this.saving = false;
  }

  // 插件 1:1：title = tr("工作区访问（{name}）", {name: human.name})——仅 wire 名
  private titleOf(): string {
    const h: HumanInfo | null = this.human;
    return h !== null ? tf($r('app.string.at_ws_title_fmt'), h.name) : t($r('app.string.at_ws_title'));
  }

  @Builder
  defaultBox() {
    Column({ space: 6 }) {
      Row() {
        Text(t($r('app.string.at_ws_default_title')))
          .fontSize(12)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .flexShrink(0)
        Text(t($r('app.string.at_ws_default_rw')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 6, right: 6, top: 1, bottom: 1 })
          .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.defaultTeams.length > 0) {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(4), cross: LengthMetrics.vp(4) } }) {
          ForEach(this.defaultTeams, (nm: string): void => {
            Text(nm)
              .fontSize(UiTokens.fsChip)
              .fontColor(accentColor(this.isDark))
              .backgroundColor($r('app.color.card_bg'))
              .borderRadius(UiTokens.chipRadius)
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          }, (nm: string): string => `dt:${nm}`)
        }
        .width('100%')
      } else {
        Text(t($r('app.string.at_ws_default_empty')))
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }
      Text(t($r('app.string.at_ws_default_note')))
        .fontSize(11)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
    }
    .width('100%')
    .padding(10)
    .backgroundColor($r('app.color.card_bg'))
    .borderRadius(8)
    .border({ width: 1, color: $r('app.color.line') })
  }

  @Builder
  ruleSection(title: Resource, hint: Resource, rules: WorkspaceAccessRule[], list: string) {
    Column({ space: 8 }) {
      Row() {
        Text(t(title))
          .fontSize(12)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .flexShrink(0)
        Text(t(hint))
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .margin({ left: 8 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (rules.length === 0) {
        Text(t($r('app.string.at_ws_unconfigured')))
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
          .borderRadius(6)
          .padding(8)
          .width('100%')
          .border({ width: 1, color: $r('app.color.line') })
      } else {
        ForEach(rules, (rule: WorkspaceAccessRule): void => {
          WsRuleRow({
            initRule: rule,
            list: list,
            isDark: this.isDark,
            canEdit: this.isL1,
            dupTeam: this.countTeam(rules, rule.team.trim()) > 1,
            unknownTeam: this.isUnknown(rule.team.trim()),
            onRule: (nr: WorkspaceAccessRule): void => {
              this.ruleChanged(list, nr);
            },
            onRemove: (): void => {
              this.ruleRemoved(list, rule.uid);
            }
          })
        }, (rule: WorkspaceAccessRule): string => `ws:${list}:${rule.uid}:${this.resetRev}`)
        if (rules.length > 32) {
          Text(tf($r('app.string.at_ws_issue_too_many_rules'), rules.length))
            .fontSize(11)
            .fontColor($r('app.color.status_error'))
            .width('100%')
        }
      }

      if (this.isL1) {
        Button(list === 'grants' ? t($r('app.string.at_ws_add_grant')) : t($r('app.string.at_ws_add_restriction')))
          .type(ButtonType.Normal)
          .height(28)
          .padding({ left: 10, right: 10 })
          .borderRadius(14)
          .fontSize(UiTokens.fsChip)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .margin(0)
          .onClick((): void => {
            this.addRule(list);
          })
      }
    }
    .width('100%')
    .padding(10)
    .backgroundColor($r('app.color.card_bg'))
    .borderRadius(8)
    .border({ width: 1, color: $r('app.color.line') })
  }

  // 插件 1:1 三段：加载中 → 「读取工作区访问…」；loadErr → Alert error
  // 「读取工作区访问失败」+ 描述（不渲染空编辑器）；已加载 → [非 L1 info]
  // [团队不可用 warning] [saveWarn warning] [saveErr error「保存失败」+ 描述] + 编辑器
  @Builder
  contentBuilder() {
    Column({ space: 12 }) {
      if (this.loading) {
        Text(t($r('app.string.at_ws_loading')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 24, bottom: 24 })
      } else if (this.loadErr.length > 0) {
        Column({ space: 4 }) {
          Text(t($r('app.string.at_ws_load_fail')))
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(600)
            .fontColor($r('app.color.status_error'))
            .width('100%')
          Text(this.loadErr)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .width('100%')
        }
        .width('100%')
        .padding({ top: 12 })
      } else {
        if (!this.isL1) {
          Text(t($r('app.string.at_ws_not_admin')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        }
        if (this.teamsUnavailable) {
          Text(t($r('app.string.at_ws_teams_unavailable')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_warning'))
            .width('100%')
        }
        if (this.saveWarn.length > 0) {
          Text(this.saveWarn)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_warning'))
            .width('100%')
        }
        if (this.saveErr.length > 0) {
          Column({ space: 2 }) {
            Text(t($r('app.string.at_people_save_failed')))
              .fontSize(UiTokens.fsCaption)
              .fontWeight(600)
              .fontColor($r('app.color.status_error'))
              .width('100%')
            Text(this.saveErr)
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.status_error'))
              .width('100%')
          }
          .width('100%')
        }
        this.defaultBox()
        this.ruleSection($r('app.string.at_ws_grants_title'), $r('app.string.at_ws_grants_hint'), this.grants, 'grants')
        this.ruleSection($r('app.string.at_ws_restrictions_title'), $r('app.string.at_ws_restrictions_hint'), this.restrictions, 'restrictions')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  actionsBuilder() {
    Row({ space: 10 }) {
      if (this.dirty()) {
        Row() {
          Text(t($r('app.string.at_manage_reset')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .textAlign(TextAlign.Center)
        }
        .height(44)
        .padding({ left: 16, right: 16 })
        .borderRadius(22)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.card_bg'))
        .onClick((): void => {
          this.reset();
        })
      }
      Row() {
        Text(this.saving ? t($r('app.string.at_manage_saving')) : t($r('app.string.common_save')))
          .fontSize(UiTokens.fsBody)
          .fontColor(Color.White)
          .textAlign(TextAlign.Center)
      }
      .layoutWeight(1)
      .height(44)
      .borderRadius(22)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(accentColor(this.isDark))
      .opacity(this.canSave() ? 1 : 0.5)
      .onClick((): void => {
        void this.doSave();
      })
    }
    .width('100%')
  }

  build() {
    DialogFrame({
      title: this.titleOf(),
      onClose: (): void => {
        // 插件 onCancel：仅 !busy 可关（保存中禁关，防半程写）
        if (!this.saving) {
          this.onClose();
        }
      },
      content: (): void => {
        this.contentBuilder();
      },
      actions: (): void => {
        this.actionsBuilder();
      }
    })
  }
}
