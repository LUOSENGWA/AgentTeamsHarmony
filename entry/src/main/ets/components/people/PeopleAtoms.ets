/*
 * 人员域共享原子件（components/people）：
 *   - PeopleStateMachine：空/加载/鉴权/错误/就绪的等价状态机。load-state-machine
 *     合入前先与共享 StateView 同构（kind 常量 + 单一 resolve 入口）；合入后
 *     只需把 PeopleStateView 换成 components/StateView.ets，页面状态来源不变。
 *   - PeopleAvatar：插件 MxcAvatar 的首字母兜底形态（App 管理面无房间头像源）。
 *   - PeopleSelectChip：chips 单模态里的多选 chip（36vp / 20 圆角 / 选中 accent）。
 *   - PeopleRowCard：L1 行（头像 + 名字/displayName + MXID + 可访问团队数）。
 *   - PeopleStateView：三态视图（loading / auth / error / empty / no-conn）。
 *
 * 规范引用：
 *   ArkUI 设计规范（list）：行高变体、单行省略；
 *   ArkUI 设计规范（chipstab）：chip 36/20/8、选中 accent 底白字。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { HumanInfo } from '../../services/team/teamTypes';
import { normalizeRoleLevel } from '../../services/RoleLevel';

export class PeopleStateMachine {
  static readonly NO_CONN: string = 'no-conn';
  static readonly LOADING: string = 'loading';
  static readonly AUTH: string = 'auth';
  static readonly ERROR: string = 'error';
  static readonly EMPTY: string = 'empty';
  static readonly READY: string = 'ready';

  // 顺序固定：无连接 > 首屏加载 > 鉴权（仅 401/403）> 错误 > 空 > 就绪。
  static resolve(hasConn: boolean, loading: boolean, authDenied: boolean,
    failed: boolean, total: number): string {
    if (!hasConn) {
      return PeopleStateMachine.NO_CONN;
    }
    if (loading) {
      return PeopleStateMachine.LOADING;
    }
    if (authDenied) {
      return PeopleStateMachine.AUTH;
    }
    if (failed) {
      return PeopleStateMachine.ERROR;
    }
    if (total <= 0) {
      return PeopleStateMachine.EMPTY;
    }
    return PeopleStateMachine.READY;
  }
}

@Component
export struct PeopleAvatar {
  @Prop name: string = '';
  @Prop avatarSize: number = 32;
  @Prop isDark: boolean = false;

  private initial(): string {
    const n: string = this.name.trim();
    return n.length > 0 ? n.slice(0, 1) : '?';
  }

  build() {
    Text(this.initial())
      .width(this.avatarSize)
      .height(this.avatarSize)
      .borderRadius(this.avatarSize / 2)
      .backgroundColor($r('app.color.card_bg'))
      .fontColor(accentColor(this.isDark))
      .fontSize(this.avatarSize * 0.45)
      .fontWeight(FontWeight.Medium)
      .textAlign(TextAlign.Center)
      .maxLines(1)
  }
}

@Component
export struct PeopleSelectChip {
  @Prop label: string = '';
  @Prop selected: boolean = false;
  @Prop isDark: boolean = false;
  onTap: () => void = (): void => {};

  build() {
    Text(this.label)
      .height(36)
      .fontSize(UiTokens.fsSecondary)
      .fontColor(this.selected ? Color.White : $r('app.color.text_secondary'))
      .backgroundColor(this.selected ? accentColor(this.isDark) : $r('app.color.card_bg'))
      .borderRadius(18)
      .padding({ left: 12, right: 12 })
      .margin({ right: 8, bottom: 8 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 220 })
      .onClick((): void => {
        this.onTap();
      })
  }
}

@Component
export struct PeopleRowCard {
  @Prop name: string = '';
  @Prop displayName: string = '';
  @Prop mxid: string = '';
  @Prop teamsCount: number = 0;
  @Prop selected: boolean = false;
  @Prop isDark: boolean = false;
  // 「重置密码」行内动作：调用侧 = L1 门 && 该人员 passwordResetAvailable；
  // 默认 false → 行渲染与改造前一致（老控制器列表无该字段，恒不渲染）
  @Prop canReset: boolean = false;
  onTap: () => void = (): void => {};
  onReset: () => void = (): void => {};

  build() {
    Row() {
      PeopleAvatar({
        name: this.name,
        avatarSize: 32,
        isDark: this.isDark
      })
      Column() {
        Row() {
          Text(this.name)
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.displayName.length > 0) {
            Text(this.displayName)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ left: 6 })
              .constraintSize({ maxWidth: 120 })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        Text(this.mxid.length > 0 ? this.mxid : '—')
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .fontFamily('monospace')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 2 })
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 10 })
      Text(tf($r('app.string.at_manage_teams_count'), this.teamsCount))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(UiTokens.chipRadius)
        .padding({ left: 6, right: 6, top: 1, bottom: 1 })
        .maxLines(1)
        .margin({ left: 8 })
      // 行内重置密码入口：只有 L1 + 服务端可重置时渲染；点按由本节点消费，
      // 不冒泡到整行（同 ManageRowCards 团队设置齿轮口径）
      if (this.canReset) {
        Text(t($r('app.string.at_people_reset_pwd')))
          .fontSize(UiTokens.fsChip)
          .fontColor(accentColor(this.isDark))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 8, right: 8, top: 1, bottom: 1 })
          .maxLines(1)
          .margin({ left: 6 })
          .onClick((): void => {
            this.onReset();
          })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .constraintSize({ minHeight: 64 })
    .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 10, bottom: 10 })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .borderWidth(this.selected ? 1 : 0)
    .borderColor(accentColor(this.isDark))
    .margin({ bottom: UiTokens.cardVGap })
    .onClick((): void => {
      this.onTap();
    })
  }
}

@Component
export struct PeopleStateView {
  @Prop state: string = PeopleStateMachine.LOADING;
  @Prop emptyHint: string = '';
  @Prop isDark: boolean = false;
  onRetry: () => void = (): void => {};

  @Builder
  retryRow() {
    Row() {
      Text(t($r('app.string.common_retry')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.status_error'))
    }
    .height(36)
    .padding({ left: 14, right: 14 })
    .borderRadius(18)
    .backgroundColor($r('app.color.danger_bg'))
    .margin({ top: 8 })
    .onClick((): void => {
      this.onRetry();
    })
  }

  @Builder
  centeredText(text: string) {
    Text(text)
      .fontSize(UiTokens.fsSecondary)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
      .textAlign(TextAlign.Center)
      .padding({ top: 32, bottom: 8 })
  }

  build() {
    Column() {
      if (this.state === PeopleStateMachine.NO_CONN) {
        this.centeredText(t($r('app.string.at_manage_no_conn')))
      } else if (this.state === PeopleStateMachine.LOADING) {
        Column({ space: 10 }) {
          LoadingProgress()
            .width(28)
            .height(28)
            .color(accentColor(this.isDark))
          Text(t($r('app.string.common_loading')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
        }
        .width('100%')
        .padding({ top: 36 })
        .alignItems(HorizontalAlign.Center)
      } else if (this.state === PeopleStateMachine.AUTH) {
        Column({ space: 6 }) {
          Image($r('app.media.shield_check'))
            .width(28)
            .height(28)
            .fillColor($r('app.color.text_tertiary'))
          Text(t($r('app.string.at_people_auth_title')))
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_secondary'))
          Text(t($r('app.string.at_people_auth_sub')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .textAlign(TextAlign.Center)
            .padding({ left: 24, right: 24 })
          this.retryRow()
        }
        .width('100%')
        .padding({ top: 28 })
        .alignItems(HorizontalAlign.Center)
      } else if (this.state === PeopleStateMachine.ERROR) {
        Column({ space: 4 }) {
          Text(this.emptyHint.length > 0 ? this.emptyHint : t($r('app.string.at_manage_load_fail')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .textAlign(TextAlign.Center)
            .width('100%')
          this.retryRow()
        }
        .width('100%')
        .padding({ top: 28 })
        .alignItems(HorizontalAlign.Center)
      } else if (this.state === PeopleStateMachine.EMPTY) {
        this.centeredText(this.emptyHint.length > 0
          ? this.emptyHint : t($r('app.string.at_manage_no_humans')))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}

// 供弹窗/详情复用的权限档位展示（产品仅 L1/L2；历史 L3 已下线，归一为 L2）。
export function peopleLevelOf(h: HumanInfo | null): number {
  if (h === null || !h.hasPermissionLevel) {
    return 2;
  }
  // 后端历史 3 归一为 L2（不再输出/展示 L3 档）。
  return normalizeRoleLevel(h.permissionLevel) === 1 ? 1 : 2;
}

export function peopleLevelLabel(level: number): Resource {
  if (normalizeRoleLevel(level) === 1) {
    return $r('app.string.at_people_level_l1');
  }
  return $r('app.string.at_people_level_l2');
}
