/*
 * 通知中心 · 分类内容装配（自 pages/NotificationCenterPage.ets 的 allSections/categoryList
 * 两个 @Builder 拆出；行为保持）。
 *
 * 分类过滤键（CAT_ALL/ATT/APPR/INVITES/WF/MENTIONS）与分段器下标同源（services/notifications/notifCore）。
 * 全量堆叠 = 待决策区置顶 + 待审批入口条（仅 approvals 非空）+ 邀请 + 待审批 + 任务进展 + 房间通知；
 * 单分类 = 只渲染对应分区。分区组件以 @Prop 接收数据、回调上抛，页面壳仍是 @State 唯一事实源。
 */
import { AttentionAnsweredRecord, AttentionItem } from '../../services/AtAttention';
import { PendingRowModel } from '../../services/notifications/notifCore';
import {
  CAT_ALL,
  CAT_APPR,
  CAT_ATT,
  CAT_INVITES,
  CAT_MENTIONS,
  CAT_WF
} from '../../services/notifications/notifCore';
import { InviteRoom, RoomApproval, RoomMention, WorkflowEvent } from '../../services/AtData';
import { NotifApprEntry } from './NotifAtoms';
import { NotifAttentionSection } from './NotifAttentionSection';
import {
  NotifApprovalsSection,
  NotifInvitesSection,
  NotifMentionsSection,
  NotifWorkflowSection
} from './NotifListSections';

@Component
export struct NotifFeed {
  aboutToAppear(): void {
  }

  @Prop isDark: boolean = false;
  @Prop category: string = CAT_ALL;
  @Prop query: string = '';
  @Prop mentions: RoomMention[] = [];
  @Prop mentionsLoading: boolean = true;
  @Prop mentionsError: string = '';
  @Prop approvals: RoomApproval[] = [];
  @Prop approvalsError: string = '';
  @Prop approvalBusy: string = '';
  @Prop workflows: WorkflowEvent[] = [];
  @Prop invites: InviteRoom[] = [];
  @Prop readKeys: string[] = [];
  @Prop attentionLoading: boolean = true;
  @Prop attentionError: string = '';
  @Prop attentionDeployed: boolean = false;
  @Prop answeredRecords: AttentionAnsweredRecord[] = [];
  @Prop pendingRows: PendingRowModel[] = [];
  onInviteTap: (inv: InviteRoom) => void = (_inv: InviteRoom): void => {};
  onApproval: (item: RoomApproval, approve: boolean) => void =
    (_item: RoomApproval, _approve: boolean): void => {};
  onApprovalGoRoom: (item: RoomApproval) => void = (_item: RoomApproval): void => {};
  onMentionTap: (m: RoomMention) => void = (_m: RoomMention): void => {};
  onWorkflowTap: (ev: WorkflowEvent) => void = (_ev: WorkflowEvent): void => {};
  onAnswer: (it: AttentionItem) => void = (_it: AttentionItem): void => {};
  onAttentionRoom: (it: AttentionItem) => void = (_it: AttentionItem): void => {};
  onProject: (projectId: string) => void = (_projectId: string): void => {};
  onPendingRoom: (roomId: string, eventId: string) => void =
    (_roomId: string, _eventId: string): void => {};

  build() {
    Column() {
      if (this.category === CAT_ALL) {
        NotifAttentionSection({
          isDark: this.isDark,
          query: this.query,
          attentionLoading: this.attentionLoading,
          attentionError: this.attentionError,
          attentionDeployed: this.attentionDeployed,
          pendingRows: this.pendingRows,
          answeredRecords: this.answeredRecords,
          readKeys: this.readKeys,
          onAnswer: this.onAnswer,
          onAttentionRoom: this.onAttentionRoom,
          onProject: this.onProject,
          onPendingRoom: this.onPendingRoom
        })
        if (this.approvals.length > 0) {
          NotifApprEntry({ count: this.approvals.length, isDark: this.isDark })
        }
        NotifInvitesSection({
          isDark: this.isDark,
          query: this.query,
          invites: this.invites,
          readKeys: this.readKeys,
          onInviteTap: this.onInviteTap
        })
        NotifApprovalsSection({
          isDark: this.isDark,
          query: this.query,
          approvals: this.approvals,
          approvalsError: this.approvalsError,
          approvalBusy: this.approvalBusy,
          readKeys: this.readKeys,
          onApproval: this.onApproval,
          onApprovalGoRoom: this.onApprovalGoRoom
        })
        NotifWorkflowSection({
          isDark: this.isDark,
          query: this.query,
          workflows: this.workflows,
          onWorkflowTap: this.onWorkflowTap
        })
        NotifMentionsSection({
          isDark: this.isDark,
          query: this.query,
          mentions: this.mentions,
          mentionsLoading: this.mentionsLoading,
          mentionsError: this.mentionsError,
          readKeys: this.readKeys,
          onMentionTap: this.onMentionTap
        })
      } else if (this.category === CAT_ATT) {
        NotifAttentionSection({
          isDark: this.isDark,
          query: this.query,
          attentionLoading: this.attentionLoading,
          attentionError: this.attentionError,
          attentionDeployed: this.attentionDeployed,
          pendingRows: this.pendingRows,
          answeredRecords: this.answeredRecords,
          readKeys: this.readKeys,
          onAnswer: this.onAnswer,
          onAttentionRoom: this.onAttentionRoom,
          onProject: this.onProject,
          onPendingRoom: this.onPendingRoom
        })
      } else if (this.category === CAT_APPR) {
        NotifApprovalsSection({
          isDark: this.isDark,
          query: this.query,
          approvals: this.approvals,
          approvalsError: this.approvalsError,
          approvalBusy: this.approvalBusy,
          readKeys: this.readKeys,
          onApproval: this.onApproval,
          onApprovalGoRoom: this.onApprovalGoRoom
        })
      } else if (this.category === CAT_INVITES) {
        NotifInvitesSection({
          isDark: this.isDark,
          query: this.query,
          invites: this.invites,
          readKeys: this.readKeys,
          onInviteTap: this.onInviteTap
        })
      } else if (this.category === CAT_WF) {
        NotifWorkflowSection({
          isDark: this.isDark,
          query: this.query,
          workflows: this.workflows,
          onWorkflowTap: this.onWorkflowTap
        })
      } else {
        NotifMentionsSection({
          isDark: this.isDark,
          query: this.query,
          mentions: this.mentions,
          mentionsLoading: this.mentionsLoading,
          mentionsError: this.mentionsError,
          readKeys: this.readKeys,
          onMentionTap: this.onMentionTap
        })
      }
    }
    .width('100%')
  }
}
