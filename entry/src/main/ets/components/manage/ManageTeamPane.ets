/*
 * 团队域 L1 面板（唯一实现；页面只负责数据、栏宽与详情列装配）。
 *
 * 列表口径 1:1 工作台插件 TeamSection.listPane：
 *   - 顶部 Managers 段（App 无 Manager 详情页 → 仅展示不可点，文档化差异）；
 *   - 搜索（团队名 / 成员名；描述不参与）+ room-fallback「团队数据未接通」横幅；
 *   - 团队行（1:1 插件 TeamRow）+ 底部「未归属团队的 Worker（N）」虚线折叠行；
 *   - 空态三分：暂无团队（有 token → 创建团队按钮 / 无 → 加入房间提示）优先于
 *     搜索无匹配（「无匹配团队 / 成员」）。
 * 行卡复用 components/manage 共享组件（不复制域页实现）。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { SearchPill } from '../SearchPill';
import { WorkerSessionDot } from '../WorkerSessionDot';
import { TeamFallbackBanner } from '../team/TeamStatusViews';
import { ManagerInfo } from '../../services/AtTeam';
import { ManageEntryRow, ManageManagerRowCard, ManageTeamRowCard } from './ManageRowCards';
import { ManageLoadFail, ManageTeamRow } from './ManagePaneCommon';

@Component
export struct ManageTeamPane {
  @Prop rows: ManageTeamRow[] = [];
  @Link query: string;
  @Prop selectedKey: string = '';
  @Prop isDark: boolean = false;
  @Prop loading: boolean = false;
  @Prop hasConn: boolean = true;
  @Prop hasToken: boolean = false;
  @Prop failed: boolean = false;
  @Prop emptyHint: string = '';
  @Prop showMillforge: boolean = false;
  // Managers 段（插件 listPane 顶部 manager zone；1:1 展示，不可点）
  @Prop managers: ManagerInfo[] = [];
  // worker_name → 会话态（团队行取 leader 名、独立 Worker 行取自身名；
  // 空 = 未派生 → 不显灯，插件 SessionDot undefined 门控同款）
  @Prop sessionByName: Record<string, string> = {};
  // 结构树来源（'room-fallback' → 显「团队数据未接通」横幅，插件 Alert 同款）
  @Prop treeSource: string = '';
  // 全量团队数（不带搜索口径；空态三分判据，插件 noTeams = teams.length===0 同款）
  @Prop totalTeams: number = 0;
  // 「未归属团队的 Worker」独立段（插件 StandaloneWorkersRow 同款）：
  // 可展开列出名字，点名字进详情（宿主传到二级页）
  @Prop standalone: string[] = [];
  @State standaloneOpen: boolean = false;
  onSelectRow: (row: ManageTeamRow) => void = (_row: ManageTeamRow): void => {};
  onGear: (row: ManageTeamRow) => void = (_row: ManageTeamRow): void => {};
  onMillforge: () => void = (): void => {};
  onRetry: () => void = (): void => {};
  onWorkerTap: (name: string) => void = (name: string): void => { void name; };
  onGotoCrdCreate: () => void = (): void => {};

  // worker 名 → 会话态（Record 索引安全取；未派生 = ''）
  private sessionOf(name: string): string {
    if (name.length === 0) {
      return '';
    }
    const v: Object | undefined = this.sessionByName[name];
    return typeof v === 'string' ? v as string : '';
  }

  @Builder
  managersSection() {
    Column() {
      Text(t($r('app.string.at_team_section_managers')))
        .fontSize(UiTokens.fsChip)
        .fontWeight(600)
        .fontColor($r('app.color.text_secondary'))
        .padding({ top: 2, bottom: 2, left: 4, right: 4 })
      ForEach(this.managers, (m: ManagerInfo) => {
        ManageManagerRowCard({
          runtime: m.runtime,
          state: m.state,
          model: m.model,
          selected: false
        })
      }, (m: ManagerInfo) => `mgr:${m.name}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 4, bottom: 4, left: 8, right: 8 })
  }

  @Builder
  standaloneSection() {
    Column() {
      Row() {
        Text(`${t($r('app.string.at_team_standalone_workers'))}（${this.standalone.length}）`)
          .fontSize(UiTokens.fsCaption)
          .fontWeight(600)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.standaloneOpen ? '▾' : '▸')
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.standaloneOpen = !this.standaloneOpen;
      })
      if (this.standaloneOpen) {
        Column({ space: 4 }) {
          Text(t($r('app.string.at_team_standalone_list_hint')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
          ForEach(this.standalone, (name: string) => {
            Row() {
              // 灯在名字前（仅已派生时渲染；无 state 不留空位）
              if (this.sessionOf(name).length > 0) {
                WorkerSessionDot({ state: this.sessionOf(name), dotSize: 8 })
              }
              Text(name)
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_primary_strong'))
                .margin({ left: this.sessionOf(name).length > 0 ? 6 : 0 })
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(6)
            .onClick((): void => {
              this.onWorkerTap(name);
            })
          }, (name: string) => `standalone:${name}`)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .margin({ top: 6 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 6, bottom: 6, left: 10, right: 10 })
    .borderRadius(8)
    .border({ width: 1, color: $r('app.color.line'), style: BorderStyle.Dashed })
  }

  // 空态三分（插件 TeamListPane 同款优先级：noTeams 优先于搜索空态）
  @Builder
  emptyState() {
    if (this.totalTeams === 0) {
      Column() {
        Text(t($r('app.string.at_manage_no_teams')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
        if (this.hasToken) {
          Button(t($r('app.string.at_manage_goto_crd_create')))
            .fontSize(UiTokens.fsChip)
            .fontColor(Color.White)
            .backgroundColor(accentColor(this.isDark))
            .borderRadius(8)
            .height(28)
            .padding({ left: 14, right: 14 })
            .margin({ top: 10 })
            .stateEffect(false)
            .onClick((): void => {
              this.onGotoCrdCreate();
            })
        } else {
          Text(t($r('app.string.at_manage_join_room_hint')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .margin({ top: 8 })
            .maxLines(2)
            .textAlign(TextAlign.Center)
        }
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
      .padding({ top: 24, bottom: 24 })
    } else {
      Text(t($r('app.string.at_manage_no_match')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .textAlign(TextAlign.Center)
        .padding({ top: 24, bottom: 24 })
    }
  }

  build() {
    Column() {
      // Managers 段（插件 listPane 顶部；managers 为空不渲染）
      if (this.managers.length > 0) {
        this.managersSection()
      }
      Row() {
        SearchPill({
          query: this.query,
          placeholder: $r('app.string.at_manage_search_team_ph'),
          inputId: 'manage_team_search'
        })
      }
      .width('100%')
      .padding({ left: 4, right: 4, bottom: 8 })

      // 房间聚合兜底横幅（插件 Alert 同款；与加载态无关，恒按 treeSource 判定）
      if (this.treeSource === 'room-fallback') {
        TeamFallbackBanner()
      }

      if (this.showMillforge) {
        ManageEntryRow({
          icon: $r('app.media.millforge_logo'),
          brandIcon: true,
          title: t($r('app.string.at_manage_millforge_title')),
          sub: t($r('app.string.at_manage_millforge_full_sub')),
          isDark: this.isDark,
          onTap: (): void => {
            this.onMillforge();
          }
        })
      }

      if (!this.hasConn) {
        Text(t($r('app.string.at_manage_no_conn')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 32 })
      } else if (this.loading && this.rows.length === 0) {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 32 })
      } else if (this.failed && this.rows.length === 0) {
        ManageLoadFail({
          text: this.emptyHint,
          isDark: this.isDark,
          onRetry: (): void => {
            this.onRetry();
          }
        })
      } else if (this.rows.length === 0) {
        // 空态（三分）+ 独立 Worker 段（插件在 Empty 之下同样渲染）
        Column() {
          this.emptyState()
          if (this.standalone.length > 0) {
            this.standaloneSection()
          }
        }
        .width('100%')
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      } else {
        List() {
          ForEach(this.rows, (row: ManageTeamRow) => {
            ListItem() {
              ManageTeamRowCard({
                title: row.title,
                memberCount: row.memberCount,
                sleeping: row.sleeping,
                abnormal: row.abnormal,
                pending: row.pending,
                sessionState: this.sessionOf(row.leaderName),
                matched: row.matched,
                initial: row.initialOf(),
                selected: row.key === this.selectedKey,
                isDark: this.isDark,
                onGear: (): void => {
                  this.onGear(row);
                },
                onTap: (): void => {
                  this.onSelectRow(row);
                }
              })
            }
          }, (row: ManageTeamRow) => `mt:${row.key}`)
          if (this.standalone.length > 0) {
            ListItem() {
              this.standaloneSection()
            }
          }
          ListItem() {
            Column().height(UiTokens.secondaryEndInset)
          }
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
        .align(Alignment.Top)
      }
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
