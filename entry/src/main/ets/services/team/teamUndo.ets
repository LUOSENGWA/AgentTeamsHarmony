/*
 * 团队域 · 删队 6s 快照撤销（teamrefactor-123 入口管理区与团队详情页共用）：
 * 原 TeamPage doDeleteTeam/undoTeam 状态机平移为独立类（快照 = TeamPayload，
 * 撤销 = 按快照 createTeam 重建，非恢复）。页面侧负责确认弹窗与 toast。
 */
import { AtConnection } from '../ConnectionStore';
import { TeamInfo, TeamPayload, TeamMemberPayload } from './teamTypes';
import { deleteTeam, createTeam } from './teamMutate';

export class TeamDeleteUndo {
  // 撤销中的团队名（非空 = 页面渲染撤销横幅）
  name: string = '';
  // 最近一次删队失败原因（页面 toast 用）
  lastError: string = '';
  // 状态变化通知（横幅显隐）
  onChanged: () => void = (): void => {};
  private snap: TeamPayload | null = null;
  private timerId: number = -1;

  // 删队 + 落快照（6s 后撤销窗失效）；失败原因落 lastError（返回 false）
  async deleteAndSnapshot(c: AtConnection, team: TeamInfo): Promise<boolean> {
    try {
      await deleteTeam(c, team.name);
    } catch (e) {
      this.lastError = e instanceof Error ? e.message : String(e);
      return false;
    }
    const snap: TeamPayload = new TeamPayload();
    snap.name = team.name;
    snap.teamName = team.teamName;
    snap.description = team.description;
    // 管理员随快照重建（#1873 起新控制器建队必填 admin.name；不带则撤销重建 400）
    snap.admin = team.admin;
    snap.heartbeatEvery = team.heartbeatEvery;
    snap.peerMentions = team.peerMentions;
    snap.subagentModel = team.subagentModel;
    for (const m of team.workerMembers) {
      const mp: TeamMemberPayload = new TeamMemberPayload();
      mp.name = m.name;
      mp.role = m.role;
      snap.members.push(mp);
    }
    this.snap = snap;
    this.name = team.name;
    if (this.timerId >= 0) {
      clearTimeout(this.timerId);
    }
    this.timerId = setTimeout((): void => {
      this.name = '';
      this.snap = null;
      this.timerId = -1;
      this.onChanged();
    }, 6000);
    this.onChanged();
    return true;
  }

  // 撤销（按快照重建）；成功返回被重建的团队名，失败返回 ''
  async undo(c: AtConnection): Promise<string> {
    const snap: TeamPayload | null = this.snap;
    if (snap === null) {
      return '';
    }
    const name: string = snap.name;
    this.name = '';
    this.snap = null;
    if (this.timerId >= 0) {
      clearTimeout(this.timerId);
      this.timerId = -1;
    }
    this.onChanged();
    try {
      await createTeam(c, snap);
      return name;
    } catch (e) {
      return '';
    }
  }

  clear(): void {
    if (this.timerId >= 0) {
      clearTimeout(this.timerId);
      this.timerId = -1;
    }
    this.name = '';
    this.snap = null;
  }
}
