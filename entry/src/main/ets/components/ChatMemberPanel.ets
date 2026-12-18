/*
 * 成员面板 + 成员详情卡（Web 插件 RoomChat 成员面板 / MemberDetail / ApprovalControl 移植）：
 *   - MemberPanel：全量成员行（色圆头像 + Worker 会话状态灯 + 名/（我）/MXID + @提及 + 详情）；
 *   - MemberDetailCard：身份/角色 + 私聊/@提及 + 工具执行安全（审批四档，
 *     与设置页同端点 /workers/{w}/approval，选档→应用两步确认）+ 房内最近消息。
 * 宿主（ChatRoomPane）负责半模态挂载与入口；数据走 AtChat/AtTeam 服务层，
 * 组件只持自身加载/选中态，不新增跨组件状态。
 */

import { AtConnection, emptyConnection } from '../services/ConnectionStore';
import { MemberMessage, fetchMemberMessages } from '../services/AtChat';
import { formatChatTime } from '../services/AtData';
import {
  fetchWorkerApprovalEffective, setWorkerApprovalEffective, approvalLabel
} from '../services/AtTeam';
import { MemberListItem, stripColor, avatarInitial } from './ChatRoomData';
import { WorkerSessionDot } from './WorkerSessionDot';
import { DialogFrame } from './DialogFrame';
import { accentColor } from '../theme/Accent';
import { PRESS_SCALE, PressLatch, pressEffect, pressTouch } from '../theme/PressFx';
import { t, tf } from '../services/I18n';
import { UiTokens } from '../theme/UiTokens';
import { ConfigurationConstant } from '@kit.AbilityKit';

// 审批四档（B ApprovalControl 同序）
const LEVEL_STRICT: string = 'STRICT';
const LEVEL_SMART: string = 'SMART';
const LEVEL_AUTO: string = 'AUTO';
const LEVEL_OFF: string = 'OFF';

// 审批档位色（B APPROVAL_COLOR 同款常量——数据驱动语义色，不走主题 token）
function approvalColor(lv: string): string {
  if (lv === LEVEL_OFF) {
    return '#52c41a';
  }
  if (lv === LEVEL_AUTO) {
    return '#1890ff';
  }
  if (lv === LEVEL_SMART) {
    return '#faad14';
  }
  if (lv === LEVEL_STRICT) {
    return '#ff4d4f';
  }
  return '#999';
}

function approvalDesc(lv: string): string {
  if (lv === LEVEL_STRICT) {
    return t($r('app.string.at_appr_desc_strict'));
  }
  if (lv === LEVEL_SMART) {
    return t($r('app.string.at_appr_desc_smart'));
  }
  if (lv === LEVEL_AUTO) {
    return t($r('app.string.at_appr_desc_auto'));
  }
  if (lv === LEVEL_OFF) {
    return t($r('app.string.at_appr_desc_off'));
  }
  return '';
}

// 角色徽（B MemberDetail ROLE_LABEL/ROLE_COLOR 同款）；导出供房间详情窗成员行复用
export function roleLabel(role: string): string {
  if (role === 'leader') {
    return t($r('app.string.at_role_leader'));
  }
  if (role === 'worker') {
    return t($r('app.string.at_role_worker'));
  }
  if (role === 'critic') {
    return t($r('app.string.at_role_critic'));
  }
  return t($r('app.string.at_role_unknown'));
}

export function roleColor(role: string): string {
  if (role === 'leader') {
    return '#fa8c16';
  }
  if (role === 'worker') {
    return '#1677ff';
  }
  if (role === 'critic') {
    return '#52c41a';
  }
  return '#999';
}

// 权限类错误判定（与 Web ApprovalControl isPermError 同 4 类关键字，大小写不敏感）
function isPermError(msg: string): boolean {
  const m: string = msg.toLowerCase();
  return m.indexOf('401') >= 0 || m.indexOf('403') >= 0
    || m.indexOf('forbidden') >= 0 || m.indexOf('unauthorized') >= 0;
}

@Component
export struct MemberPanel {
  roomName: string = '';
  memberCount: number = 0;
  items: MemberListItem[] = [];
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // Worker 三态灯快照（AtWorkerSession 派生，宿主每次打开面板传新引用）
  sessionMap: Record<string, Object> = {};
  // 真实成员拉取态（宿主进页补拉 GET joined_members）：加载 / 失败+重试 / 空
  loading: boolean = false;
  err: string = '';
  onRetry: () => void = (): void => {};

  onMention: (mxid: string) => void = (mxid: string): void => {};
  onDetail: (mxid: string) => void = (mxid: string): void => {};

  // 指定成员三态灯（''=非 worker / 无状态）
  private dotOf(mxid: string): string {
    const v: Object = this.sessionMap[mxid];
    return typeof v === 'string' ? v as string : '';
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    // 加载/选中态在本组件 → frame 下推组件内；无 onClose 回调 → 不渲染 X
    DialogFrame({
      title: tf($r('app.string.at_members_title'), this.roomName, this.memberCount),
      content: (): void => {
        this.panelBody();
      }
    })
  }

  @Builder
  panelBody() {
    Column() {
      if (this.loading) {
        Row() {
          LoadingProgress()
            .width(18)
            .height(18)
            .color($r('app.color.text_tertiary'))
          Text(t($r('app.string.common_loading')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 8 })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 40, bottom: 40 })
      } else if (this.err.length > 0) {
        Column({ space: 10 }) {
          Text(this.err)
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.status_error'))
            .width('100%')
            .wordBreak(WordBreak.BREAK_ALL)
            .textAlign(TextAlign.Center)
            .padding({ left: 24, right: 24 })
          Button(t($r('app.string.common_retry')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor(Color.White)
            .backgroundColor(accentColor(this.isDark))
            .borderRadius(8)
            .height(32)
            .padding({ left: 24, right: 24 })
            .onClick((): void => {
              this.onRetry();
            })
        }
        .width('100%')
        .padding({ top: 32, bottom: 32 })
      } else if (this.items.length === 0) {
        Text(t($r('app.string.at_team_no_members')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 40, bottom: 40 })
      } else {
        // 列表在 frame 内容区 Scroll 内自然展开（Scroll 内容高不定，不用 layoutWeight）
        List({ space: 6 }) {
          ForEach(this.items, (it: MemberListItem): void => {
            this.memberRow(it)
          }, (it: MemberListItem): string => it.mxid + '|' + this.dotOf(it.mxid))
        }
        .width('100%')
        .padding({ left: 8, right: 8, bottom: 12 })
      }
    }
    .width('100%')
  }

  @Builder
  memberRow(it: MemberListItem) {
    Row({ space: 8 }) {
      Stack() {
        Circle()
          .width(30)
          .height(30)
          .fill(stripColor(it.mxid))
        Text(avatarInitial(it.label))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(Color.White)
        if (it.isWorker && this.dotOf(it.mxid).length > 0) {
          Row() {
            WorkerSessionDot({
              state: this.dotOf(it.mxid),
              dotSize: 8,
              ring: this.isDark ? '#1a1a1a' : '#ffffff'
            })
          }
          .align(Alignment.BottomEnd)
        }
      }
      Column({ space: 1 }) {
        Row({ space: 4 }) {
          Text(it.label)
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (it.isSelf) {
            Text(t($r('app.string.at_me_suffix')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
          }
        }
        .width('100%')
        Text(it.mxid)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (!it.isSelf) {
        Text(t($r('app.string.at_mention_btn')))
          .fontSize(UiTokens.fsCaption)
          .fontColor(accentColor(this.isDark))
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .borderRadius(6)
          .backgroundColor($r('app.color.card_glass'))
          .onClick((): void => {
            this.onMention(it.mxid);
          })
      }
      Text(t($r('app.string.at_detail_btn')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .borderRadius(6)
        .backgroundColor($r('app.color.card_glass'))
        .onClick((): void => {
          this.onDetail(it.mxid);
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 8, right: 8, top: 6, bottom: 6 })
    .borderRadius(8)
    .backgroundColor($r('app.color.card_glass'))
  }
}

@Component
export struct MemberDetailCard {
  conn: AtConnection = emptyConnection();
  mxid: string = '';
  // 成员条目单参袋（构造点一次派生，本卡内只读 label/role/workerName）
  item: MemberListItem = new MemberListItem();
  roomId: string = '';
  roomName: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  onDm: (mxid: string) => void = (mxid: string): void => {};
  onMention: (mxid: string) => void = (mxid: string): void => {};

  @State msgs: MemberMessage[] = [];
  @State msgsLoading: boolean = true;
  @State msgsErr: string = '';
  @State apLevel: string = '';
  @State apSel: string = '';
  @State apErr: string = '';
  @State apBusy: boolean = false;
  // 操作键按压（参照 ApprovalCard：scale + 点光源，实底键点光源生效）
  @State btnPressed: number = -1;
  private btnLatch: PressLatch = new PressLatch();

  // 0 DM / 1 提及 / 2 应用审批
  private onBtnTouch(idx: number, e: TouchEvent): void {
    pressTouch(this.getUIContext(), e, this.btnLatch, (v: boolean): void => {
      this.btnPressed = v ? idx : -1;
    });
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    this.loadMessages();
    if (this.item.workerName.length > 0) {
      void this.loadApproval();
    }
  }

  private loadMessages(): void {
    this.msgsLoading = true;
    this.msgsErr = '';
    void fetchMemberMessages(this.conn, this.roomId, this.mxid, 5)
      .then((r: MemberMessage[]): void => {
        this.msgsLoading = false;
        this.msgs = r;
      })
      .catch((e: Error): void => {
        this.msgsLoading = false;
        this.msgsErr = e.message;
      });
  }

  private loadApproval(): void {
    this.apErr = '';
    void fetchWorkerApprovalEffective(this.conn, this.item.workerName)
      .then((lv: string): void => {
        this.apLevel = lv;
      })
      .catch((e: Error): void => {
        this.apLevel = '';
        this.apErr = e.message;
      });
  }

  // 两步确认（B 同款）：点卡=选中，再点「应用」才提交
  private applyApproval(): void {
    const target: string = this.apSel;
    if (target.length === 0 || target === this.apLevel || this.apBusy) {
      return;
    }
    this.apBusy = true;
    this.apErr = '';
    void setWorkerApprovalEffective(this.conn, this.item.workerName, target)
      .then((lv: string): void => {
        this.apLevel = lv;
        this.apSel = '';
      })
      .catch((e: Error): void => {
        this.apErr = `${t($r('app.string.at_appr_set_failed'))}: ${e.message}`;
      })
      .finally((): void => {
        this.apBusy = false;
      });
  }

  // 生效选中档：未手动选过=当前档（B sel||level）
  private effectiveSel(): string {
    return this.apSel.length > 0 ? this.apSel : this.apLevel;
  }

  build() {
    // 加载态（msgs/apLevel）与两步审批在本组件 → frame 下推组件内；
    // 无 onClose 回调 → 不渲染 X
    DialogFrame({
      title: t($r('app.string.at_member_detail_title')),
      content: (): void => {
        this.detailBody();
      }
    })
  }

  @Builder
  detailBody() {
    Column({ space: 12 }) {
      // 身份区
      Row({ space: 12 }) {
        Stack() {
          Circle()
            .width(48)
            .height(48)
            .fill(stripColor(this.mxid))
          Text(avatarInitial(this.item.label))
            .fontSize(UiTokens.fsTitle)
            .fontColor(Color.White)
        }
        Column({ space: 2 }) {
          Row({ space: 8 }) {
            Text(this.item.label)
              .fontSize(UiTokens.fsBody)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary_strong'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (this.item.role.length > 0) {
              Text(roleLabel(this.item.role))
                .fontSize(UiTokens.fsChip)
                .fontColor(Color.White)
                .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                .borderRadius(4)
                .backgroundColor(roleColor(this.item.role))
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          Text(this.mxid)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      // 操作行
      Row({ space: 8 }) {
        Button(t($r('app.string.at_dm_btn')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .borderRadius(8)
          .height(32)
          .padding({ left: 16, right: 16 })
          .stateEffect(false)
          .scale({ x: this.btnPressed === 0 ? PRESS_SCALE : 1, y: this.btnPressed === 0 ? PRESS_SCALE : 1 })
          .visualEffect(pressEffect(this.btnPressed === 0))
          .onTouch((e: TouchEvent): void => {
            this.onBtnTouch(0, e);
          })
          .onClick((): void => {
            this.onDm(this.mxid);
          })
        Button(t($r('app.string.at_mention_btn')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(accentColor(this.isDark))
          .backgroundColor($r('app.color.card_glass'))
          .borderRadius(8)
          .height(32)
          .padding({ left: 16, right: 16 })
          .stateEffect(false)
          .scale({ x: this.btnPressed === 1 ? PRESS_SCALE : 1, y: this.btnPressed === 1 ? PRESS_SCALE : 1 })
          .visualEffect(pressEffect(this.btnPressed === 1))
          .onTouch((e: TouchEvent): void => {
            this.onBtnTouch(1, e);
          })
          .onClick((): void => {
            this.onMention(this.mxid);
          })
      }
      .width('100%')
      // 工具执行安全（worker 才显）
      if (this.item.workerName.length > 0) {
        this.approvalSection()
      }
      // 房内最近消息
      Column({ space: 6 }) {
        Row({ space: 4 }) {
          Text(t($r('app.string.at_recent_msgs')))
            .fontSize(UiTokens.fsCaption)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_secondary'))
          Text(this.roomName)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        if (this.msgsLoading) {
          Text(t($r('app.string.common_loading')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .padding({ top: 8, bottom: 8 })
        } else if (this.msgsErr.length > 0) {
          Text(this.msgsErr)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .padding({ top: 4, bottom: 4 })
        } else if (this.msgs.length === 0) {
          Text(t($r('app.string.at_no_msgs')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .padding({ top: 8, bottom: 8 })
        } else {
          ForEach(this.msgs, (m: MemberMessage): void => {
            this.msgRow(m)
          }, (m: MemberMessage): string => m.eventId)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
    }
    .width('100%')
  }

  @Builder
  approvalSection() {
    Column({ space: 6 }) {
      Text(t($r('app.string.at_approval_title')))
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
      Text(t($r('app.string.at_approval_info')))
        .fontSize(UiTokens.fsChip)
        .fontColor(accentColor(this.isDark))
      if (this.apLevel.length > 0) {
        Row({ space: 6 }) {
          this.levelCard(LEVEL_STRICT)
          this.levelCard(LEVEL_SMART)
        }
        .width('100%')
        Row({ space: 6 }) {
          this.levelCard(LEVEL_AUTO)
          this.levelCard(LEVEL_OFF)
        }
        .width('100%')
        .margin({ top: 6 })
        Text(t($r('app.string.at_appr_off_hint')))
          .fontSize(10.5)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ top: 4 })
          .lineHeight(14)
        Row({ space: 8 }) {
          Circle()
            .width(8)
            .height(8)
            .fill(approvalColor(this.apLevel))
          Text(`${t($r('app.string.at_appr_current'))}: ${approvalLabel(this.apLevel)}（${this.apLevel}）`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
          if (this.apSel.length > 0 && this.apSel !== this.apLevel) {
            Button(`${t($r('app.string.at_appr_apply'))}: ${approvalLabel(this.apSel)}`)
              .fontSize(UiTokens.fsCaption)
              .fontColor(Color.White)
              .backgroundColor(accentColor(this.isDark))
              .borderRadius(6)
              .height(28)
              .padding({ left: 10, right: 10 })
              .enabled(!this.apBusy)
              .stateEffect(false)
              .scale({ x: this.btnPressed === 2 ? PRESS_SCALE : 1, y: this.btnPressed === 2 ? PRESS_SCALE : 1 })
              .visualEffect(pressEffect(this.btnPressed === 2))
              .onTouch((e: TouchEvent): void => {
                this.onBtnTouch(2, e);
              })
              .onClick((): void => {
                this.applyApproval();
              })
          } else {
            Text(this.apBusy
              ? t($r('app.string.at_appr_applying'))
              : t($r('app.string.at_appr_no_change')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 6 })
      } else if (this.apErr.length > 0) {
        Text(isPermError(this.apErr) ? t($r('app.string.at_appr_perm_error')) : this.apErr)
          .fontSize(11.5)
          .fontColor(isPermError(this.apErr) ? $r('app.color.status_warning') : $r('app.color.status_error'))
          .padding({ top: 4, bottom: 4 })
          .lineHeight(15)
      } else {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
      }
      if (this.apLevel.length > 0 || this.apErr.length > 0) {
        Row() {
          Text(t($r('app.string.common_retry')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(6)
            .backgroundColor($r('app.color.card_glass'))
            .onClick((): void => {
              this.loadApproval();
            })
        }
        .margin({ top: 4 })
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
    .padding(10)
    .borderRadius(8)
    .backgroundColor($r('app.color.card_glass'))
  }

  @Builder
  levelCard(lv: string) {
    Row({ space: 8 }) {
      Circle()
        .width(8)
        .height(8)
        .fill(approvalColor(lv))
      Column({ space: 2 }) {
        Text(approvalLabel(lv))
          .fontSize(UiTokens.fsCaption)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
        Text(approvalDesc(lv))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .alignItems(VerticalAlign.Top)
    .layoutWeight(1)
    .padding({ top: 7, right: 9, bottom: 7, left: 9 })
    .borderRadius(8)
    .backgroundColor($r('app.color.card_glass'))
    .borderWidth(this.effectiveSel() === lv ? 2 : 1)
    .borderColor(this.effectiveSel() === lv ? approvalColor(lv) : $r('app.color.line'))
    .onClick((): void => {
      if (lv !== this.apLevel) {
        this.apSel = lv;
      }
    })
  }

  @Builder
  msgRow(m: MemberMessage) {
    Row({ space: 8 }) {
      Text(formatChatTime(m.ts))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width(72)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(m.body.length > 300 ? `${m.body.slice(0, 300)}…` : m.body)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .borderRadius(8)
    .backgroundColor($r('app.color.card_glass'))
  }
}
