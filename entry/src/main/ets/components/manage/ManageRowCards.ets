/*
 * 管理工作台行卡（components/manage 共享层）：
 *   - ManageChip：chip 基元（原 TeamMemberListPage chipText/modelChip 提取，两页共用）；
 *   - ManageTeamRowCard：团队行（1:1 插件 TeamSection TeamRow：minH 48 / r8 / gap 10 /
 *     名 600+会话灯+待决策徽章 / 副行 成员数+休眠+异常+匹配成员；opt-in 齿轮）；
 *   - ManageManagerRowCard：Manager 行（1:1 插件 listPane manager zone：M 渐变头像 +
 *     Manager 标题 + runtime·model 副行 + 8×8 灯 + 左 3px 紫条；仅展示无详情落点）；
 *   - ManageWorkerRowCard：Worker 行（原 TeamMemberListPage rowCard 提取；opt-in 编辑钮）；
 *   - ManageHumanRowCard：人员行（插件 PeopleSection 行口径：名 + MXID + 阶段 + 可访问团队数）；
 *   - ManageCrdEntryCard：CRD 三入口卡（原 CrdManagePage entryCard 提取）；
 *   - ManageEntryRow：通用入口行（集群三入口 / 千锻入口卡）。
 */
import { LengthMetrics } from '@kit.ArkUI';
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { WorkerInfo } from '../../services/AtTeam';
import {
  phaseColor, roleTag, runtimeLabel,
  workerLifecycleBadgeVisible, workerLifecycleBadges
} from '../team/TeamHelpers';
import { WorkerSessionDot } from '../WorkerSessionDot';

// opt-in 回调哨兵（DialogFrame ON_CLOSE_UNWIRED 同款）：默认引用 = 未接线 → 不渲染对应控件，
// 保证原页（不传回调）渲染与提取前一致
const GEAR_UNWIRED: () => void = (): void => {};
const QUOTA_UNWIRED: () => void = (): void => {};

// chip 基元（原 chipText：maxWidth 140；modelChip：maxWidth 96）
@Component
export struct ManageChip {
  @Prop label: string = '';
  @Prop gap: number = 0;
  @Prop maxWidth: number = 140;

  build() {
    Text(this.label)
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_secondary'))
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 6, right: 6, top: 1, bottom: 1 })
      .margin({ left: this.gap })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: this.maxWidth })
  }
}

// 团队行（1:1 插件 TeamSection TeamRow）：
//   容器 minH 48 / padding 6·10 / r8 / gap 10 / 边框恒 1px（选中 line，否则透明）；
//   首行 = 队名 600/13 + leader 会话灯（未派生/无 leader 不渲染，插件 SessionDot 门控同款）
//     + 待决策橙色徽章（pending>0）；
//   副行 11px textSecondary flexWrap gap 8 = 成员数纯文本 + 休眠/异常 chip
//     + 「匹配成员：x、y」accent 单段（搜索命中时）。
@Component
export struct ManageTeamRowCard {
  @Prop title: string = '';
  @Prop memberCount: number = 0;
  @Prop sleeping: number = 0;
  @Prop abnormal: number = 0;
  @Prop pending: number = 0;
  // leader 会话态（'' = 无 leader / 未派生 → 不显灯）
  @Prop sessionState: string = '';
  // 成员搜索命中名单（空 = 不显「匹配成员」段）
  @Prop matched: string[] = [];
  @Prop initial: string = '';
  @Prop selected: boolean = false;
  @Prop isDark: boolean = false;
  onGear: () => void = GEAR_UNWIRED;
  onTap: () => void = (): void => {};

  private matchedText(): string {
    return `${t($r('app.string.at_manage_matched_members'))}：${this.matched.join('、')}`;
  }

  build() {
    Row({ space: 10 }) {
      // 首字母头像（App 既定口径 card_bg 底 + 首字母；插件 MgAvatar name = leader 名 → 队名）
      Stack({ alignContent: Alignment.Center }) {
        Circle()
          .width(30)
          .height(30)
          .fill($r('app.color.card_bg'))
        Text(this.initial.length > 0 ? this.initial : '?')
          .width(30)
          .height(30)
          .textAlign(TextAlign.Center)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_secondary'))
      }
      .width(30)
      .height(30)
      .flexShrink(0)
      Column() {
        // 首行：队名 + 会话灯（leader 态）+ 待决策徽章
        Row({ space: 6 }) {
          Text(this.title)
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(600)
            .fontColor($r('app.color.text_primary_strong'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.sessionState.length > 0) {
            WorkerSessionDot({ state: this.sessionState, dotSize: 8 })
          }
          if (this.pending > 0) {
            Text(tf($r('app.string.at_manage_pending'), this.pending))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.status_warning'))
              .backgroundColor($r('app.color.warning_bg'))
              .borderRadius(UiTokens.chipRadius)
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
              .flexShrink(0)
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        // 副行（插件 flexWrap gap 8）：成员数纯文本 + 休眠/异常 chip + 匹配成员 accent 段
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(2) } }) {
          Text(tf($r('app.string.at_team_member_count'), this.memberCount))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
          if (this.sleeping > 0) {
            Text(tf($r('app.string.at_manage_sleeping_count'), this.sleeping))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .backgroundColor($r('app.color.card_bg'))
              .borderRadius(UiTokens.chipRadius)
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
          }
          if (this.abnormal > 0) {
            Text(tf($r('app.string.at_manage_abnormal'), this.abnormal))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.status_error'))
              .backgroundColor($r('app.color.danger_bg'))
              .borderRadius(UiTokens.chipRadius)
              .padding({ left: 6, right: 6, top: 1, bottom: 1 })
          }
          if (this.matched.length > 0) {
            Text(this.matchedText())
              .fontSize(UiTokens.fsChip)
              .fontColor(accentColor(this.isDark))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .width('100%')
        .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      // 团队设置齿轮（App IA opt-in，哨兵判未接线；点按由 ArkUI 事件消费不冒泡到整行）
      if (this.onGear !== GEAR_UNWIRED) {
        Row() {
          Image($r('app.media.gear'))
            .width(16)
            .height(16)
            .fillColor($r('app.color.text_secondary'))
        }
        .width(32)
        .height(32)
        .justifyContent(FlexAlign.Center)
        .borderRadius(16)
        .backgroundColor($r('app.color.card_bg'))
        .flexShrink(0)
        .onClick((): void => {
          this.onGear();
        })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .constraintSize({ minHeight: 48 })
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .borderRadius(8)
    .backgroundColor(this.selected ? $r('app.color.card_bg') : Color.Transparent)
    .border({ width: 1, color: this.selected ? $r('app.color.line') : Color.Transparent })
    .margin({ bottom: UiTokens.cardVGap })
    .onClick((): void => {
      this.onTap();
    })
  }
}

// Manager 行（1:1 插件 listPane manager zone：padding 10·12 / r8 / gap 8 / mb 4；
// 左 3px 紫条 + M 渐变头像 28·r6（wf_purple→wf_purple_end 135°）+ 固定「Manager」标题
// + `{runtime||qwenpaw} · {model||-}` 副行 + 8×8 灯（Running 绿 / Sleeping 黄 / 其余灰）。
// Manager 详情页在 TeamDetailPage 右栏（TeamManagerPane）；本工作台 listPane
// manager 行仍仅展示不可点（与插件 listPane 同款）。
@Component
export struct ManageManagerRowCard {
  @Prop runtime: string = '';
  @Prop state: string = '';
  @Prop model: string = '';
  @Prop selected: boolean = false;

  private subText(): string {
    const rt: string = this.runtime.length > 0 ? this.runtime : 'qwenpaw';
    const md: string = this.model.length > 0 ? this.model : '-';
    return `${rt} · ${md}`;
  }

  private dotColor(): ResourceColor {
    if (this.state === 'Running') {
      return $r('app.color.status_success');
    }
    if (this.state === 'Sleeping') {
      return $r('app.color.status_warning');
    }
    return $r('app.color.status_idle');
  }

  build() {
    Row() {
      // 左 3px 紫条（插件 borderLeft 3px #722ed1；内嵌条 + 外层 clip 保圆角）
      Column()
        .width(3)
        .height(28)
        .backgroundColor($r('app.color.wf_purple'))
      Row() {
        Stack({ alignContent: Alignment.Center }) {
          Text('M')
            .fontSize(13)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
        }
        .width(28)
        .height(28)
        .borderRadius(6)
        .clip(true)
        .linearGradient({
          angle: 135,
          colors: [[ $r('app.color.wf_purple'), 0 ], [ $r('app.color.wf_purple_end'), 1 ]]
        })
        .flexShrink(0)
        Column() {
          Text(t($r('app.string.at_manage_manager_title')))
            .fontSize(UiTokens.fsCaption)
            .fontWeight(600)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.subText())
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 8 })
        Circle()
          .width(8)
          .height(8)
          .fill(this.dotColor())
          .flexShrink(0)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 9, right: 12, top: 10, bottom: 10 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .borderRadius(8)
    .clip(true)
    .backgroundColor(this.selected ? $r('app.color.wf_purple_tint') : $r('app.color.card_bg'))
    .border({ width: 1, color: this.selected ? $r('app.color.wf_purple') : $r('app.color.line') })
    .margin({ bottom: 4 })
  }
}

// Worker 行（原 TeamMemberListPage.rowCard 提取 + opt-in 编辑钮）
@Component
export struct ManageWorkerRowCard {
  @Prop name: string = '';
  @Prop role: string = '';
  @Prop model: string = '';
  @Prop team: string = '';
  @Prop runtime: string = '';
  @Prop phase: string = '';
  @Prop wide: boolean = false; // 宽屏（pageW ≥ BP_MD）：首行模型 chip；窄屏：第二行
  @Prop selected: boolean = false;
  @Prop isDark: boolean = false;
  @Prop showEdit: boolean = false; // opt-in 44vp 编辑钮（原 TeamMemberListPage 恒显）
  // 生命周期徽标数据源：缺省 null → 不渲染任何徽标（TeamListPage
  // 旧调用点不传 → 渲染与改造前一致）；仅 ManageTeamBrief 成员行传入 WorkerInfo。
  @Prop info: WorkerInfo | null = null;
  onEdit: () => void = (): void => {};
  onTap: () => void = (): void => {};

  private secondLineVisible(): boolean {
    if (!this.wide && this.model.length > 0) {
      return true;
    }
    return this.team.length > 0 || this.runtime.length > 0;
  }

  build() {
    Column() {
      // 首行：状态点 + 角色chip + 名字(弹性) [+ 模型chip(宽屏)] + 编辑钮(opt-in 44vp)
      Row() {
        Circle()
          .width(10)
          .height(10)
          .fill(phaseColor(this.phase))
        ManageChip({ label: roleTag(this.role), gap: 6 })
        Text(this.name)
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 6 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.wide && this.model.length > 0) {
          ManageChip({ label: this.model, gap: 6, maxWidth: 96 })
        }
        if (this.showEdit) {
          Row() {
            Image($r('app.media.square_pen'))
              .width(15)
              .height(15)
              .fillColor($r('app.color.text_secondary'))
          }
          .width(44)
          .height(44)
          .justifyContent(FlexAlign.Center)
          .onClick((): void => {
            this.onEdit();
          })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      // 第二行：窄屏模型 chip + 所属团队 / 运行时
      if (this.secondLineVisible()) {
        Row() {
          if (!this.wide && this.model.length > 0) {
            ManageChip({ label: this.model, gap: 22, maxWidth: 96 })
          }
          if (this.team.length > 0) {
            ManageChip({ label: this.team, gap: this.wide ? 0 : 22 })
          }
          if (this.runtime.length > 0) {
            ManageChip({ label: runtimeLabel(this.runtime), gap: 6 })
          }
        }
        .width('100%')
        .margin({ top: 4 })
        .alignItems(VerticalAlign.Center)
      }
      // 生命周期徽标行（#367）：仅更新中/重试中/失败/镜像拉取失败/外部托管
      // 有信号时渲染（旧控制器正常态零节点 → 行高与既有内容不变）。
      if (workerLifecycleBadgeVisible(this.info)) {
        Row() {
          workerLifecycleBadges({ worker: this.info })
        }
        .width('100%')
        .margin({ top: 4 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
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

// 人员行（插件 PeopleSection 行口径：名 + MXID 副行 + 阶段 + 可访问团队数 chip）
@Component
export struct ManageHumanRowCard {
  @Prop name: string = '';
  @Prop mxid: string = '';
  @Prop phase: string = '';
  @Prop teamsCount: number = 0;
  @Prop selected: boolean = false;
  @Prop isDark: boolean = false;
  onTap: () => void = (): void => {};
  // opt-in 配额钮（单栏形态：详情列不可见时仍可打开工作区配额）
  onQuota: () => void = QUOTA_UNWIRED;

  build() {
    Row() {
      Image($r('app.media.users'))
        .width(18)
        .height(18)
        .fillColor(accentColor(this.isDark))
      Column() {
        Row() {
          Text(this.name)
            .fontSize(UiTokens.fsBody)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          ManageChip({ label: tf($r('app.string.at_manage_teams_count'), this.teamsCount), gap: 6 })
        }
        .width('100%')
        // 副行：MXID + 阶段
        if (this.mxid.length > 0 || this.phase.length > 0) {
          Row() {
            if (this.phase.length > 0) {
              ManageChip({ label: this.phase, gap: 0, maxWidth: 80 })
            }
            if (this.mxid.length > 0) {
              Text(this.mxid)
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_tertiary'))
                .margin({ left: 6 })
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
            }
          }
          .width('100%')
          .margin({ top: 2 })
          .alignItems(VerticalAlign.Center)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 12 })
      if (this.onQuota !== QUOTA_UNWIRED) {
        Row() {
          Image($r('app.media.folder'))
            .width(16)
            .height(16)
            .fillColor($r('app.color.text_secondary'))
        }
        .width(44)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.onQuota();
        })
      }
      Image($r('app.media.chevron_right'))
        .width(14)
        .height(14)
        .fillColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 12, bottom: 12 })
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

// CRD 三入口卡（1:1 插件 CrdSection renderEntries 卡）：
//   容器 Row gap10 / center / minH44 / padding 10·12 / r8 / 1px line 边 / bg card_bg，
//   点击行为由宿主决定（管理工作台 = 窗口级大弹窗，插件桌面选中态切右栏 = 适配项）；
//   左 icon 16 textSecondary；中列 layoutWeight1 grid gap2 =
//   标题行 13/600（插件 12.5/600）+ gap6 + antd.Tag 默认中性「%d 条记录」（10.5→fsChip）
//   + desc 11 textSecondary 单行省略；右「›」15 textSecondary。
@Component
export struct ManageCrdEntryCard {
  @Prop icon: Resource = $r('app.media.user');
  @Prop title: string = '';
  @Prop desc: string = '';
  @Prop count: number = 0;
  onTap: () => void = (): void => {};

  build() {
    Row({ space: 10 }) {
      Image(this.icon)
        .width(16)
        .height(16)
        .fillColor($r('app.color.text_secondary'))
        .flexShrink(0)
      Column({ space: 2 }) {
        Row({ space: 6 }) {
          Text(this.title)
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(600)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(tf($r('app.string.at_crd_entry_count'), this.count))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line') })
            .borderRadius(UiTokens.chipRadius)
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            .flexShrink(0)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        Text(this.desc)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text('›')
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_secondary'))
        .flexShrink(0)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .constraintSize({ minHeight: 44 })
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .borderRadius(8)
    .border({ width: 1, color: $r('app.color.line') })
    .backgroundColor($r('app.color.card_bg'))
    .margin({ bottom: UiTokens.cardVGap })
    .onClick((): void => {
      this.onTap();
    })
  }
}

// 通用入口行（集群三入口 / 千锻入口卡：图标 + 标题 + 副题 + 箭头）
@Component
export struct ManageEntryRow {
  @Prop icon: Resource = $r('app.media.file_text');
  @Prop title: string = '';
  @Prop sub: string = '';
  @Prop isDark: boolean = false;
  // 品牌图标（彩色横版 SVG，viewBox 474×337）不做主题染色：24×18 槽位
  // Contain + 居中，按宽度铺满且不拉伸（18×18 方框会被横版 logo 的留白挤小）
  @Prop brandIcon: boolean = false;
  onTap: () => void = (): void => {};

  build() {
    Row() {
      if (this.brandIcon) {
        Stack({ alignContent: Alignment.Center }) {
          Image(this.icon)
            .width(24)
            .height(18)
            .objectFit(ImageFit.Contain)
        }
        .width(24)
        .height(18)
        .flexShrink(0)
      } else {
        Image(this.icon)
          .width(18)
          .height(18)
          .fillColor(accentColor(this.isDark))
      }
      Column() {
        Text(this.title)
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.sub.length > 0) {
          Text(this.sub)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 2 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 12 })
      Image($r('app.media.chevron_right'))
        .width(14)
        .height(14)
        .fillColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: UiTokens.cardPad, right: UiTokens.cardPad, top: 14, bottom: 14 })
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ bottom: UiTokens.cardVGap })
    .onClick((): void => {
      this.onTap();
    })
  }
}
