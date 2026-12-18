/*
 * 人员域 L1 面板（插件 PeopleSection PeopleList 1:1）：
 *   搜索（名字 / displayName / MXID，页面过滤）+ 「共 N 人」+ 行 = 头像 +
 *   名字/displayName + MXID + 可访问团队数；点行进详情。
 *   空/加载/鉴权/错误统一由 PeopleStateView 的等价状态机渲染——本面板不再
 *   写死「需要 Controller 管理员 token」门禁。
 * 滚动口径：本面板不自持滚动（无 List/height 100%），整列随宿主页面 Scroll
 *   滚动（插件 PeopleList 整列滚动同款）；尾部 24vp 占位保留末项呼吸。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { HumanInfo } from '../../services/team/teamTypes';
import { SearchPill } from '../SearchPill';
import {
  PeopleRowCard, PeopleStateMachine, PeopleStateView
} from '../people/PeopleAtoms';

@Component
export struct ManagePeoplePane {
  @Prop humans: HumanInfo[] = [];
  @Prop total: number = 0;
  @Link query: string;
  @Prop selectedName: string = '';
  @Prop isDark: boolean = false;
  @Prop viewState: string = PeopleStateMachine.LOADING;
  @Prop emptyHint: string = '';
  // 兼容旧调用（TeamMemberListPage 仍按 hasConn/loading/hasToken/failed 传参）：
  // viewState 显式为默认值时按旧四态派生（people pane 抽取前口径）
  @Prop loading: boolean = false;
  @Prop hasConn: boolean = true;
  @Prop hasToken: boolean = true;
  @Prop failed: boolean = false;
  // 「重置密码」行内动作：页面按身份优先的 L1 门传入（未知身份 = 旧 hasToken 口径）；
  // 行级再叠服务端 HumanResponse.passwordResetAvailable（老控制器无该字段 = 不渲染）。
  @Prop canResetPwd: boolean = false;
  onSelectHuman: (h: HumanInfo) => void = (_h: HumanInfo): void => {};
  // 旧调用兼容（配额入口由宿主页面另行提供；本 pane 只渲染人员行）
  onQuota: (h: HumanInfo) => void = (_h: HumanInfo): void => {};
  onResetPassword: (h: HumanInfo) => void = (_h: HumanInfo): void => {};
  onRetry: () => void = (): void => {};

  private stateOf(): string {
    if (this.viewState !== PeopleStateMachine.LOADING) {
      return this.viewState;
    }
    return PeopleStateMachine.resolve(this.hasConn, this.loading, !this.hasToken,
      this.failed, this.total);
  }

  build() {
    Column() {
      Row() {
        SearchPill({
          query: this.query,
          placeholder: $r('app.string.at_manage_search_people_ph'),
          inputId: 'manage_people_search'
        })
      }
      .width('100%')
      .padding({ left: 4, right: 4, bottom: 8 })

      if (this.stateOf() !== PeopleStateMachine.READY) {
        PeopleStateView({
          state: this.stateOf(),
          emptyHint: this.emptyHint,
          isDark: this.isDark,
          onRetry: (): void => {
            this.onRetry();
          }
        })
      } else {
        Text(tf($r('app.string.at_manage_humans_count'), this.total))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .padding({ left: 6, bottom: 6 })
        if (this.humans.length === 0) {
          Text(this.query.trim().length > 0
            ? t($r('app.string.at_people_no_match')) : t($r('app.string.at_manage_no_humans')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 24, bottom: 24 })
        } else {
          Column() {
            ForEach(this.humans, (h: HumanInfo) => {
              PeopleRowCard({
                name: h.name,
                displayName: h.displayName,
                mxid: h.matrixUserID,
                teamsCount: h.accessibleTeams.length,
                selected: h.name === this.selectedName,
                isDark: this.isDark,
                canReset: this.canResetPwd && h.passwordResetAvailable,
                onTap: (): void => {
                  this.onSelectHuman(h);
                },
                onReset: (): void => {
                  this.onResetPassword(h);
                }
              })
            }, (h: HumanInfo) => `mh:${h.name}`)
            Column().height(UiTokens.secondaryEndInset)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
