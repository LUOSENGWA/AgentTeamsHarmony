/*
 * 技能页 · Worker 技能分配矩阵卡（对齐 Web SkillCenterMatrix.tsx）：
 * 展开簿记（expanded @State）与分组/网格/来源派生内聚本地；
 * 物化层懒加载、分配层写前读门（#1477）、格勾选、重置/保存、preload 开关、
 * 技能包下载等数据侧动作经回调回壳。
 * WorkerRowState 为矩阵行状态（分配层 skills/base + 写前读 detailState +
 * 物化层 rt* + MCP mcp/mcpState），由壳整表换引用传入（本卡只读，写一律回壳）。
 */
import { t, tf } from '../../services/I18n';
import { SkillCatalogItem, McpServerInfo } from '../../services/AtTeam';
import { WorkerRuntimeSkill } from '../../services/AtSkills';
import { sourceChip } from './SkillsCatalogCard';
import { skillsEmptyHint } from './SkillsEmpty';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { BP_2COL } from '../../theme/Breakpoints';

// 矩阵行状态（分配层 skills = 可编辑；base = 保存基线；
// detailState = 写前读门 #1477：'' 未取 | loading | ok | error）
export class WorkerRowState {
  name: string = '';
  team: string = '';
  role: string = '';
  runtime: string = '';
  skills: string[] = [];
  base: string[] = [];
  mcp: McpServerInfo[] = [];
  // 物化层：'' = 未拉取；loading | error | ok
  rtState: string = '';
  rtError: string = '';
  rtSkills: WorkerRuntimeSkill[] = [];
  // 分配层写前读（GET /workers/{name}）
  detailState: string = '';
  detailError: string = '';
  // MCP 编辑写前读（同端点，按需懒拉）
  mcpState: string = '';

  dirty(): boolean {
    if (this.skills.length !== this.base.length) {
      return true;
    }
    const s: string[] = this.skills.slice().sort();
    const b: string[] = this.base.slice().sort();
    for (let i = 0; i < s.length; i++) {
      if (s[i] !== b[i]) {
        return true;
      }
    }
    return false;
  }

  rtDisabled(): boolean {
    const rt: string = this.runtime.trim().toLowerCase();
    return rt.length > 0 && rt !== 'qwenpaw';
  }
}

// 访问矩阵团队分组（team='' = 未分组兜底组）
class WorkerGroup {
  team: string = '';
  rows: WorkerRowState[] = [];
}

@Component
export struct SkillsMatrixCard {
  @Prop rows: WorkerRowState[] = [];
  @Prop catalog: SkillCatalogItem[] = [];
  @Prop isL2: boolean = false;
  @Prop isDark: boolean = false;
  @Prop pageW: number = 0;
  @Prop workersLoading: boolean = false;
  @Prop workersError: string = '';
  @Prop savingRow: string = '';
  @Prop busyKeys: string[] = [];
  @State expanded: string = '';
  onExpand: (name: string) => void = (): void => {};
  onRetryDetail: (name: string) => void = (): void => {};
  onOpenDetail: (s: WorkerRuntimeSkill) => void = (): void => {};
  onOpenCatalogDetail: (name: string) => void = (): void => {};
  onToggleGridSkill: (worker: string, skill: string) => void = (): void => {};
  onResetRow: (worker: string) => void = (): void => {};
  onSaveRow: (worker: string) => void = (): void => {};
  onTogglePreload: (worker: string, skill: string, next: boolean) => void = (): void => {};
  // 下载态（按「作用域×技能」键控）：ready | busy | gone（404/405 后隐藏）
  dlState: (name: string) => string = (): string => 'ready';
  onDownload: (name: string) => void = (): void => {};

  // 展开簿记本地；物化层/分配层拉取回壳（壳侧行态经 replaceRow 整表回传）
  private handleExpand(name: string): void {
    if (this.expanded === name) {
      this.expanded = '';
      return;
    }
    this.expanded = name;
    this.onExpand(name);
  }

  // 矩阵分组（Web groupWorkersByTeam 同口径：按 worker 团队首现顺序，
  // 无团队 worker 走 '\u0000' 哨兵组、恒排最后）
  private workerGroups(): WorkerGroup[] {
    const byTeam: Map<string, WorkerRowState[]> = new Map();
    const order: string[] = [];
    for (const r of this.rows) {
      const key: string = r.team.length > 0 ? r.team : '\u0000';
      const list: WorkerRowState[] | undefined = byTeam.get(key);
      if (list === undefined) {
        byTeam.set(key, [r]);
        order.push(key);
      } else {
        list.push(r);
      }
    }
    order.sort((a: string, b: string): number => {
      if (a === '\u0000') {
        return 1;
      }
      if (b === '\u0000') {
        return -1;
      }
      return 0;
    });
    const out: WorkerGroup[] = [];
    for (const key of order) {
      const g: WorkerGroup = new WorkerGroup();
      g.team = key === '\u0000' ? '' : key;
      g.rows = byTeam.get(key) ?? [];
      out.push(g);
    }
    return out;
  }

  // 目录名 ∪ 所有 Worker 当前分配（localeCompare 排序；Web skillColumns 同口径：
  // 目录 + matrix 编辑态并集，目录外已分配技能不丢列）
  private gridSkills(): string[] {
    const seen: Record<string, boolean> = {};
    const out: string[] = [];
    for (const s of this.catalog) {
      if (seen[s.name] === undefined) {
        seen[s.name] = true;
        out.push(s.name);
      }
    }
    for (const r of this.rows) {
      for (const s of r.skills) {
        if (seen[s] === undefined) {
          seen[s] = true;
          out.push(s);
        }
      }
    }
    out.sort((a: string, b: string): number => a.localeCompare(b));
    return out;
  }

  private sourceOf(name: string): string {
    for (const s of this.catalog) {
      if (s.name === name) {
        return s.source;
      }
    }
    return 'custom';
  }

  private catalogOf(name: string): SkillCatalogItem | null {
    for (const s of this.catalog) {
      if (s.name === name) {
        return s;
      }
    }
    return null;
  }

  // Grid 行高估算（Grid 不支持自适应行高；格内=名称/来源/详情/下载单行）
  private gridHeight(n: number): number {
    const perCol: number = this.pageW >= BP_2COL ? 2 : 1;
    const rows: number = Math.ceil(n / perCol);
    return rows * 40;
  }

  private gridCount(): number {
    return this.gridSkills().length;
  }

  // 空态文案（build 内不做声明/三元传参：@Builder 参数用方法出口）
  private emptyWorkersText(): string {
    if (this.workersLoading) {
      return t($r('app.string.common_loading'));
    }
    return this.isL2 ? t($r('app.string.at_skills_no_workers_l2'))
      : t($r('app.string.at_skills_no_workers_l1'));
  }

  private preloadBusy(worker: string, skill: string): boolean {
    return this.busyKeys.indexOf(`${worker}::${skill}`) >= 0;
  }

  // 技能名标签（Web 分配行 antd.Tag 同形：中性底，名称优先显示）
  @Builder
  nameChip(value: string) {
    Text(value)
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_primary_strong'))
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 6, right: 6, top: 1, bottom: 1 })
      .maxLines(1)
      .constraintSize({ maxWidth: 120 })
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .margin({ left: 6 })
  }

  @Builder
  groupHeader(team: string, list: WorkerRowState[]) {
    Row() {
      Text(team)
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary_strong'))
      Text(tf($r('app.string.at_skills_workers_count'), list.length))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .margin({ left: 6 })
      Divider()
        .layoutWeight(1)
        .strokeWidth(0.5)
        .color($r('app.color.line'))
        .margin({ left: 6 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .margin({ top: 12, bottom: 4 })
  }

  @Builder
  matrixRow(r: WorkerRowState) {
    Column() {
      // 行头：Web flex-wrap（名称 / 团队·角色 / 已分配标签 / 未保存 / 编辑）
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
        Text(r.name)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 200 })
        Text(`${r.team.length > 0 ? r.team : '—'} · ${r.role}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ left: 8 })
        if (r.skills.length > 0) {
          ForEach(r.skills.slice(0, 3), (s: string) => {
            this.nameChip(s)
          }, (s: string) => s)
          if (r.skills.length > 3) {
            Text(`+${r.skills.length - 3}`)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .backgroundColor($r('app.color.card_bg'))
              .borderRadius(UiTokens.chipRadius)
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .margin({ left: 6 })
          }
        } else if (r.rtState === 'ok' && r.rtSkills.length > 0) {
          // 分配层空但物化层非空——「未分配但可调用」的可视化真相
          Text(tf($r('app.string.at_skills_runtime_loaded'), r.rtSkills.length))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.wf_ready_cyan'))
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(UiTokens.chipRadius)
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            .margin({ left: 6 })
        } else {
          Text(t($r('app.string.at_skills_no_assign')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 8 })
        }
        if (r.dirty()) {
          Text(t($r('app.string.at_skills_unsaved')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
            .backgroundColor($r('app.color.warning_bg'))
            .borderRadius(UiTokens.chipRadius)
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            .margin({ left: 6 })
        }
        // 展开/收起为瞬时动作 → 真按钮（带按压态）
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(`${this.expanded === r.name ? t($r('app.string.common_collapse'))
            : t($r('app.string.at_skills_edit'))} ${this.expanded === r.name ? '▴' : '▾'}`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_primary_strong'))
        }
        .height(28)
        .padding({ left: 10, right: 10 })
        .borderRadius(14)
        .backgroundColor($r('app.color.card_bg'))
        .margin({ left: 8 })
        .onClick((): void => {
          this.handleExpand(r.name);
        })
      }
      .width('100%')
      .padding({ top: 7, right: 10, bottom: 7, left: 10 })

      if (this.expanded === r.name) {
        Column() {
          // 写前读门（#1477）：loading / error + 重试（插件 toast 之外的可视化落点）
          if (r.detailState === 'loading') {
            Text(t($r('app.string.at_skills_detail_loading')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ bottom: 6 })
          } else if (r.detailState === 'error') {
            Row() {
              Text(r.detailError.length > 0 ? r.detailError
                : t($r('app.string.at_skills_detail_fail')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.status_error'))
                .layoutWeight(1)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Button({ type: ButtonType.Normal, stateEffect: true }) {
                Text(t($r('app.string.common_retry')))
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.text_primary_strong'))
              }
              .height(26)
              .padding({ left: 10, right: 10 })
              .borderRadius(13)
              .backgroundColor($r('app.color.card_bg'))
              .margin({ left: 8 })
              .onClick((): void => {
                this.onRetryDetail(r.name);
              })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .margin({ bottom: 6 })
          }

          // 物化层（Web：仅数组非空时渲染整块；loading/err 各自占位）
          if (r.rtState === 'loading') {
            Text(t($r('app.string.at_skills_runtime_loading')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ bottom: 8 })
          } else if (r.rtState === 'error') {
            Text(r.rtError)
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .margin({ bottom: 8 })
              .wordBreak(WordBreak.BREAK_ALL)
          } else if (r.rtState === 'ok' && r.rtSkills.length > 0) {
            Column() {
              Text(t($r('app.string.at_skills_materialized_head')))
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .margin({ bottom: 6 })
                .wordBreak(WordBreak.BREAK_ALL)
              ForEach(r.rtSkills, (s: WorkerRuntimeSkill) => {
                Row() {
                  Circle()
                    .width(8)
                    .height(8)
                    .fill(s.enabled ? $r('app.color.status_success') : $r('app.color.status_idle'))
                  if (s.emoji.length > 0) {
                    Text(s.emoji)
                      .fontSize(UiTokens.fsSecondary)
                      .margin({ left: 6 })
                  }
                  Text(s.name)
                    .fontSize(UiTokens.fsSecondary)
                    .fontColor($r('app.color.text_primary_strong'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                    .margin({ left: 6 })
                  // 详情为瞬时动作 → 真按钮（带按压态）
                  Button({ type: ButtonType.Normal, stateEffect: true }) {
                    Text(t($r('app.string.at_skill_btn_detail')))
                      .fontSize(UiTokens.fsChip)
                      .fontColor($r('app.color.text_secondary'))
                  }
                  .height(24)
                  .padding({ left: 8, right: 8 })
                  .borderRadius(12)
                  .backgroundColor($r('app.color.card_bg'))
                  .margin({ left: 6 })
                  .onClick((): void => {
                    this.onOpenDetail(s);
                  })
                  if (s.source.length > 0) {
                    sourceChip(s.source)
                  }
                  Text(r.skills.indexOf(s.name) >= 0 ? t($r('app.string.at_skills_assigned'))
                    : t($r('app.string.at_skills_materialized_only')))
                    .fontSize(UiTokens.fsChip)
                    .fontColor(r.skills.indexOf(s.name) >= 0
                      ? $r('app.color.stat_running') : $r('app.color.text_tertiary'))
                    .backgroundColor($r('app.color.card_bg'))
                    .borderRadius(UiTokens.chipRadius)
                    .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                    .margin({ left: 6 })
                  Text(t($r('app.string.at_skills_preload')))
                    .fontSize(UiTokens.fsChip)
                    .fontColor($r('app.color.text_tertiary'))
                    .margin({ left: 6 })
                  if (this.preloadBusy(r.name, s.name)) {
                    LoadingProgress()
                      .width(16)
                      .height(16)
                      .color($r('app.color.text_tertiary'))
                      .margin({ left: 2 })
                  } else {
                    Toggle({ type: ToggleType.Switch, isOn: s.preload })
                      .selectedColor(accentColor(this.isDark))
                      .scale({ x: 0.7, y: 0.7 })
                      .enabled(!r.rtDisabled())
                      .onChange((on: boolean): void => {
                        this.onTogglePreload(r.name, s.name, on);
                      })
                  }
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
                .padding({ top: 3, bottom: 3, left: 6, right: 6 })
                .borderRadius(6)
                .backgroundColor($r('app.color.card_bg'))
                .border({ width: 1, color: $r('app.color.line') })
                .margin({ top: 4 })
              }, (s: WorkerRuntimeSkill) => s.name)
            }
            .width('100%')
            .padding({ top: 6, bottom: 6, left: 8, right: 8 })
            .borderRadius(6)
            .backgroundColor($r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line') })
            .margin({ bottom: 10 })
          }

          // 分配层编辑网格
          Text(t($r('app.string.at_skills_edit')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .margin({ top: 4 })
          if (this.gridCount() === 0) {
            Text(t($r('app.string.at_skills_no_grid')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .margin({ top: 8 })
              .wordBreak(WordBreak.BREAK_ALL)
          } else {
            Grid() {
              ForEach(this.gridSkills(), (skill: string) => {
                GridItem() {
                  Row() {
                    Checkbox()
                      .select(r.skills.indexOf(skill) >= 0)
                      .selectedColor(accentColor(this.isDark))
                    Column() {
                      Row() {
                        Text(skill)
                          .fontSize(UiTokens.fsSecondary)
                          .fontColor($r('app.color.text_primary_strong'))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                          .layoutWeight(1)
                        sourceChip(this.sourceOf(skill))
                      }
                      .width('100%')
                      .alignItems(VerticalAlign.Center)
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    .margin({ left: 8 })
                    // 详情：目录命中才给入口（Web 未命中为 no-op 按钮，App 直接隐藏）
                    if (this.catalogOf(skill) !== null) {
                      Button({ type: ButtonType.Normal, stateEffect: true }) {
                        Text(t($r('app.string.at_skill_btn_detail')))
                          .fontSize(UiTokens.fsChip)
                          .fontColor($r('app.color.text_secondary'))
                      }
                      .height(24)
                      .padding({ left: 8, right: 8 })
                      .borderRadius(12)
                      .backgroundColor($r('app.color.card_bg'))
                      .margin({ left: 6 })
                      .onClick((): void => {
                        this.onOpenCatalogDetail(skill);
                      })
                    }
                    // 下载技能包（404/405 → gone 隐藏；busy → 文案降级）
                    if (this.dlState(skill) !== 'gone') {
                      Button({ type: ButtonType.Normal, stateEffect: true }) {
                        Text(this.dlState(skill) === 'busy'
                          ? t($r('app.string.at_skills_downloading'))
                          : t($r('app.string.common_download')))
                          .fontSize(UiTokens.fsChip)
                          .fontColor($r('app.color.text_secondary'))
                      }
                      .height(24)
                      .constraintSize({ minWidth: 44 })
                      .padding({ left: 6, right: 6 })
                      .borderRadius(12)
                      .backgroundColor($r('app.color.card_bg'))
                      .margin({ left: 6 })
                      .onClick((): void => {
                        if (this.dlState(skill) === 'ready') {
                          this.onDownload(skill);
                        }
                      })
                    }
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Center)
                  .padding({ top: 5, bottom: 5, left: 8, right: 8 })
                  .borderRadius(6)
                  .border({ width: 1, color: r.skills.indexOf(skill) >= 0
                    ? $r('app.color.skill_cell_on_border') : $r('app.color.line') })
                  .backgroundColor(r.skills.indexOf(skill) >= 0
                    ? $r('app.color.skill_cell_on_bg') : $r('app.color.card_bg'))
                  .onClick((): void => {
                    this.onToggleGridSkill(r.name, skill);
                  })
                }
              }, (skill: string) => skill)
            }
            .columnsTemplate(this.pageW >= BP_2COL ? '1fr 1fr' : '1fr')
            .rowsGap(6)
            .columnsGap(6)
            .width('100%')
            .height(this.gridHeight(this.gridCount()))
            .margin({ top: 8 })
          }

          if (r.dirty()) {
            Row() {
              // 重置/保存为瞬时动作 → 真按钮（带按压态）；busy 沿用既有底色降级
              Button({ type: ButtonType.Normal, stateEffect: true }) {
                Text(t($r('app.string.at_skills_reset')))
                  .fontSize(UiTokens.fsChip)
                  .fontColor($r('app.color.text_primary_strong'))
              }
              .height(32)
              .padding({ left: 12, right: 12 })
              .borderRadius(16)
              .backgroundColor($r('app.color.card_bg'))
              .onClick((): void => {
                this.onResetRow(r.name);
              })
              Button({ type: ButtonType.Normal, stateEffect: true }) {
                Text(this.savingRow === r.name ? t($r('app.string.common_saving'))
                  : t($r('app.string.common_save')))
                  .fontSize(UiTokens.fsChip)
                  .fontColor(this.savingRow === r.name
                    ? $r('app.color.btn_gray_text') : $r('app.color.text_primary_strong'))
              }
              .height(32)
              .padding({ left: 16, right: 16 })
              .borderRadius(16)
              .backgroundColor(this.savingRow === r.name
                ? $r('app.color.card_bg') : accentColor(this.isDark))
              .margin({ left: 10 })
              .onClick((): void => {
                this.onSaveRow(r.name);
              })
            }
            .width('100%')
            .justifyContent(FlexAlign.End)
            .margin({ top: 10 })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding(10)
        .border({ width: { top: 0, right: 1, bottom: 1, left: 1 }, color: $r('app.color.line') })
        .backgroundColor($r('app.color.sheet_card_bg'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .border({ width: 1, color: $r('app.color.line') })
    .borderRadius(8)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ bottom: 6 })
  }

  build() {
    Column() {
      Text(this.isL2 ? t($r('app.string.at_skills_matrix_title_l2'))
        : t($r('app.string.at_skills_matrix_title_l1')))
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })

      if (this.workersError.length > 0) {
        Text(this.workersError)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .margin({ top: 10 })
          .wordBreak(WordBreak.BREAK_ALL)
      } else if (this.workersLoading || this.rows.length === 0) {
        skillsEmptyHint(this.emptyWorkersText())
      } else {
        ForEach(this.workerGroups(), (g: WorkerGroup) => {
          Column() {
            this.groupHeader(g.team.length > 0 ? g.team : t($r('app.string.at_skills_ungrouped')), g.rows)
            ForEach(g.rows, (r: WorkerRowState) => {
              this.matrixRow(r)
            }, (r: WorkerRowState) => r.name)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }, (g: WorkerGroup) => g.team)
      }
    }
    .width('100%')
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: 16 })
  }
}
