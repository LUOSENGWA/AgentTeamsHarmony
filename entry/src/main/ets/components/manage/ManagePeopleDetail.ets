/*
 * 人员域内联详情（插件 PeopleSection PeopleDetail 1:1）：
 *   人员头卡（头像 + 名字/displayName/MXID + 权限档位/可访问团队数 chip）
 *   + 入口卡「访问与权限 / 工作区容量配额 / 模型授权 / 工作区访问」（插件同序）
 *   + 初始密码卡（仅传 conn 时渲染：插件 initialPassword 详情端点按需读，
 *     列表响应剥离该字段 #1481）
 *   + 危险区「删除人员」（输入名字二次确认，L1 可操作、非 L1 置灰）。
 *   配额副标题由页面按选中人员实时取数后传入（读取中/已用上限/失败可重试）。
 *   工作区访问入口（folder 卡，tap 弹大弹窗编辑 grants/restrictions，仅 L1 可保存）；
 *   端点复用现有 GET/PUT /humans/{name}（#1502）。
 */
import { pasteboard } from '@kit.BasicServicesKit';
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { HumanInfo } from '../../services/team/teamTypes';
import { AtConnection } from '../../services/ConnectionStore';
import { fetchHumanDetail, HumanDetail } from '../../services/crd/crdCore';
import { ManageChip, ManageEntryRow } from './ManageRowCards';
import { PeopleAvatar, peopleLevelLabel, peopleLevelOf } from '../people/PeopleAtoms';
import { showToast } from '../PromptUtil';

// 未接线哨兵：宿主未传 onWsAccess 时与默认值引用相同 → 不渲染工作区访问入口卡
// （TeamAccessPage 不传此回调 → 渲染与既有口径完全一致，零感知）
const WS_UNWIRED: () => void = (): void => {};

@Component
export struct ManageHumanDetail {
  // @Watch：切换选中人员时重置并重新按需拉取初始密码（reqSeq 防过期响应）
  @Prop @Watch('onHumanChange') human: HumanInfo | null = null;
  @Prop isDark: boolean = false;
  @Prop quotaSub: string = '';
  // L1（管理员 token）可删除；非 L1 危险区置灰不响应（插件 #1536 fail closed 同款）
  @Prop canDelete: boolean = false;
  // 访问与权限入口门控（非 L1 置灰不响应 + 行下小字提示；默认 true 保护
  // TeamAccessPage 既有口径）
  @Prop canControl: boolean = true;
  // 团队访问页口径 = false：配额入口与删除危险区归 TeamMemberListPage（人员列表页）
  // 所有，本页 detail 只承载插件 PeopleDetail 团队访问区块（访问与权限 + 模型授权）；
  // 默认 true，既有调用方（TeamMemberListPage）不受影响
  @Prop showQuota: boolean = true;
  @Prop showDelete: boolean = true;
  // 初始密码卡依赖详情端点，仅在传 conn 时渲染（不传 = 零拨号）
  conn: AtConnection | null = null;
  onAccess: () => void = (): void => {};
  onModelAccess: () => void = (): void => {};
  onQuota: () => void = (): void => {};
  onDelete: () => void = (): void => {};
  // 工作区访问大弹窗（未接线 = WS_UNWIRED → 入口卡不渲染）
  onWsAccess: () => void = WS_UNWIRED;

  // 初始密码卡状态（详情端点按需一次；reqSeq 作废旧响应）
  @State pwLoading: boolean = false;
  @State pwError: string = '';
  @State pwValue: string = '';
  private pwReqSeq: number = 0;

  aboutToAppear(): void {
    this.onHumanChange();
  }

  private onHumanChange(): void {
    this.pwReqSeq += 1;
    this.pwLoading = false;
    this.pwError = '';
    this.pwValue = '';
    const h: HumanInfo | null = this.human;
    if (h !== null && h.name.length > 0 && this.conn !== null) {
      void this.loadPw();
    }
  }

  private async loadPw(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const h: HumanInfo | null = this.human;
    if (c === null || h === null || h.name.length === 0) {
      return;
    }
    const name: string = h.name;
    const req: number = ++this.pwReqSeq;
    this.pwLoading = true;
    this.pwError = '';
    this.pwValue = '';
    try {
      const d: HumanDetail = await fetchHumanDetail(c, name);
      if (req !== this.pwReqSeq) {
        return;
      }
      this.pwValue = d.initialPassword;
      this.pwLoading = false;
    } catch (e) {
      if (req !== this.pwReqSeq) {
        return;
      }
      this.pwError = e instanceof Error ? e.message : String(e);
      this.pwLoading = false;
    }
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private copyPw(): void {
    if (this.pwValue.length === 0) {
      return;
    }
    try {
      const unit: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.pwValue);
      pasteboard.getSystemPasteboard().setData(unit);
      this.toast(t($r('app.string.at_pw_copied')));
    } catch (e) {
      this.toast(t($r('app.string.at_pw_copy_fail')));
    }
  }

  build() {
    Column({ space: 8 }) {
      if (this.human === null) {
        Text(t($r('app.string.at_people_pick_hint')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 48 })
      } else {
        Column({ space: 8 }) {
          Row() {
            PeopleAvatar({
              name: this.human !== null ? this.human.name : '',
              avatarSize: 40,
              isDark: this.isDark
            })
            Column({ space: 2 }) {
              Row() {
                Text(this.human !== null && this.human.name.length > 0 ? this.human.name : '—')
                  .fontSize(UiTokens.fsTitle)
                  .fontWeight(FontWeight.Bold)
                  .fontColor($r('app.color.text_primary_strong'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                if (this.human !== null && this.human.displayName.length > 0) {
                  Text(this.human.displayName)
                    .fontSize(UiTokens.fsChip)
                    .fontColor($r('app.color.text_tertiary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .margin({ left: 6 })
                    .constraintSize({ maxWidth: 140 })
                }
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              Text(this.human !== null && this.human.matrixUserID.length > 0
                ? this.human.matrixUserID : '—')
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_tertiary'))
                .fontFamily('monospace')
                .width('100%')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .copyOption(CopyOptions.LocalDevice)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            .margin({ left: 10 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)

          Row() {
            ManageChip({
              label: t(peopleLevelLabel(peopleLevelOf(this.human))),
              gap: 0
            })
            ManageChip({
              label: tf($r('app.string.at_manage_teams_count'),
                this.human !== null ? this.human.accessibleTeams.length : 0),
              gap: 6
            })
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding(14)
        .borderRadius(UiTokens.cardRadius)
        .backgroundColor($r('app.color.card_surface'))

        // 入口卡组：组内间距由行卡自身 margin 8vp 提供（8-12vp 硬约束；
        // 不再叠加外层 space，避免 16vp 超差）
        Column() {
          ManageEntryRow({
            icon: $r('app.media.shield_check'),
            title: t($r('app.string.at_manage_access_title')),
            sub: t($r('app.string.at_people_access_sub')),
            isDark: this.isDark,
            onTap: (): void => {
              if (this.canControl) {
                this.onAccess();
              }
            }
          })
          .opacity(this.canControl ? 1 : 0.65)
          if (!this.canControl) {
            Text(t($r('app.string.at_people_denied')))
              .fontSize(11)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .margin({ bottom: 8 })
          }
          if (this.showQuota) {
            ManageEntryRow({
              icon: $r('app.media.folder'),
              title: t($r('app.string.at_people_quota_title')),
              sub: this.quotaSub.length > 0
                ? this.quotaSub : t($r('app.string.at_people_quota_reading')),
              isDark: this.isDark,
              onTap: (): void => {
                this.onQuota();
              }
            })
          }
          ManageEntryRow({
            icon: $r('app.media.brain'),
            title: t($r('app.string.at_ma_title')),
            sub: t($r('app.string.at_ma_sub')),
            isDark: this.isDark,
            onTap: (): void => {
              this.onModelAccess();
            }
          })
          if (this.onWsAccess !== WS_UNWIRED) {
            ManageEntryRow({
              icon: $r('app.media.folder'),
              title: t($r('app.string.at_ws_title')),
              sub: t($r('app.string.at_ws_sub')),
              isDark: this.isDark,
              onTap: (): void => {
                this.onWsAccess();
              }
            })
          }

          // 初始密码卡（插件 PeopleDetail initialPassword 区：仅传 conn 渲染，
          // 详情端点按需读；列表响应不携带该字段 #1481）
          if (this.conn !== null) {
            Column({ space: 8 }) {
              Row({ space: 6 }) {
                Image($r('app.media.shield_check'))
                  .width(14)
                  .height(14)
                  .fillColor($r('app.color.text_secondary'))
                Text(t($r('app.string.at_pw_title')))
                  .fontSize(UiTokens.fsSecondary)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary_strong'))
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              if (this.pwLoading) {
                Text(t($r('app.string.at_pw_loading')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor($r('app.color.text_secondary'))
                  .width('100%')
              } else if (this.pwError.length > 0) {
                Row({ space: 8 }) {
                  Text(tf($r('app.string.at_pw_fail'), this.pwError))
                    .fontSize(UiTokens.fsCaption)
                    .fontColor($r('app.color.status_error'))
                    .layoutWeight(1)
                    .wordBreak(WordBreak.BREAK_ALL)
                  Row() {
                    Text(t($r('app.string.common_retry')))
                      .fontSize(UiTokens.fsChip)
                      .fontColor(Color.White)
                  }
                  .height(30)
                  .padding({ left: 10, right: 10 })
                  .borderRadius(6)
                  .backgroundColor(accentColor(this.isDark))
                  .justifyContent(FlexAlign.Center)
                  .onClick((): void => {
                    this.pwReqSeq += 1;
                    void this.loadPw();
                  })
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
              } else if (this.pwValue.length > 0) {
                Row({ space: 8 }) {
                  Text(this.pwValue)
                    .fontSize(UiTokens.fsCaption)
                    .fontFamily('monospace')
                    .fontColor($r('app.color.text_primary_strong'))
                    .layoutWeight(1)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .copyOption(CopyOptions.LocalDevice)
                  Row() {
                    Text(t($r('app.string.common_copy')))
                      .fontSize(UiTokens.fsChip)
                      .fontColor(Color.White)
                  }
                  .height(30)
                  .padding({ left: 10, right: 10 })
                  .borderRadius(6)
                  .backgroundColor(accentColor(this.isDark))
                  .justifyContent(FlexAlign.Center)
                  .onClick((): void => {
                    this.copyPw();
                  })
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
              } else {
                Text(t($r('app.string.at_pw_empty')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor($r('app.color.text_tertiary'))
                  .width('100%')
              }
              Text(t($r('app.string.at_pw_note')))
                .fontSize(11)
                .fontColor($r('app.color.text_tertiary'))
                .width('100%')
                .wordBreak(WordBreak.BREAK_ALL)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding(UiTokens.cardPad)
            .borderRadius(UiTokens.cardRadius)
            .backgroundColor($r('app.color.card_surface'))
            .margin({ bottom: 8 })
          }

          if (this.showDelete) {
          // 危险区（插件 PeopleDetail 同款：红标 + 危险按钮 + 不可撤销提示；
          // 非 L1 置灰不响应，不隐藏）
          Column({ space: 6 }) {
            Text(t($r('app.string.at_people_danger')))
              .fontSize(UiTokens.fsChip)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.status_error'))
              .width('100%')
            Button(t($r('app.string.at_people_delete')))
              .width('100%')
              .height(44)
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.status_error'))
              .backgroundColor($r('app.color.danger_bg'))
              .borderRadius(UiTokens.cardRadius)
              .margin(0)
              .padding(0)
              .opacity(this.canDelete ? 1 : 0.65)
              .onClick((): void => {
                if (this.canDelete) {
                  this.onDelete();
                }
              })
            Text(t($r('app.string.at_people_delete_hint')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 4, right: 4 })
  }
}
