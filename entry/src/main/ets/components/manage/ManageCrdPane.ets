/*
 * CRD 域 L1 面板（唯一实现；页面只负责数据与弹窗调度）。
 *
 * 对齐工作台插件 CrdSection（1:1）：本域只保留创建入口 —— 员工入职 / 创建团队 /
 * 新建 Worker 三张入口卡 + 各自记录数；记录浏览在团队 / 人员域，本页不列表。
 * L1 门控 = 插件 `!(hasToken && admin)`：无 token 或管理面数据未就绪 →
 * antd Alert info 同款中性条（card_bg 底 + 1px 边，message + description 两行）；
 * !hasConn / loading 为鸿蒙侧适配态（插件无对应态，加载期间先显 loading 不闪条）。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { ManageCrdEntryCard } from './ManageRowCards';

@Component
export struct ManageCrdPane {
  @Prop hasConn: boolean = true;
  @Prop hasToken: boolean = false;
  // 管理面（L1）数据是否就绪（插件门控 data.admin；页面侧传 admin !== null，与 count 同源）
  @Prop adminOk: boolean = false;
  @Prop loading: boolean = false;
  @Prop teamCount: number = 0;
  @Prop humanCount: number = 0;
  @Prop workerCount: number = 0;
  onHuman: () => void = (): void => {};
  onTeam: () => void = (): void => {};
  onWorker: () => void = (): void => {};

  build() {
    Column() {
      if (!this.hasConn) {
        Text(t($r('app.string.at_manage_no_conn')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 32 })
      } else if (this.loading) {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 32 })
      } else if (!this.hasToken || !this.adminOk) {
        // antd Alert info → 中性 card_bg 条（bannerRow 先例）：message + description
        Column({ space: 4 }) {
          Text(t($r('app.string.at_manage_crd_need_token')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_primary_strong'))
            .width('100%')
          Text(t($r('app.string.at_manage_crd_need_token_sub')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .backgroundColor($r('app.color.card_bg'))
        .border({ width: 1, color: $r('app.color.line') })
        .borderRadius(10)
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .margin({ top: 12 })
      } else {
        ManageCrdEntryCard({
          icon: $r('app.media.user'),
          title: t($r('app.string.at_crd_new_human')),
          desc: t($r('app.string.at_crd_new_human_sub')),
          count: this.humanCount,
          onTap: (): void => {
            this.onHuman();
          }
        })
        ManageCrdEntryCard({
          icon: $r('app.media.users_round'),
          title: t($r('app.string.at_crd_new_team')),
          desc: t($r('app.string.at_crd_new_team_sub')),
          count: this.teamCount,
          onTap: (): void => {
            this.onTeam();
          }
        })
        ManageCrdEntryCard({
          icon: $r('app.media.bot'),
          title: t($r('app.string.at_crd_new_worker')),
          desc: t($r('app.string.at_crd_new_worker_sub')),
          count: this.workerCount,
          onTap: (): void => {
            this.onWorker();
          }
        })
      }
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 4, right: 4 })
  }
}
