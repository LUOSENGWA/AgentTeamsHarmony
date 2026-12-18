/*
 * 房间详情 · 分区组组件（自 pages/RoomDetailPage.ets 的 build() 内九个 IosGroup 段
 * 行为保持拆出；任务条 / 基础信息 / 房间操作 / 设置 / 危险操作 / 刷新组）。
 *
 * 状态同步：全部状态经 @Prop 由页面壳（唯一 @State 事实源）传入；开关/打开弹窗/动作/重试
 * 回调上抛给壳（壳执行请求、弹窗栅栏、确认框与导航）。派生走 services/room-detail/
 * roomDetailCore + roomDetailText；行组件走 RoomDetailRows（infoValueRow/loadErrorRow 改
 * @Component，旧 loadErrorRow 按值传状态存量清除）。
 * 成员组（含 detailMemberRow/roleChip）另见 RoomDetailMembersGroup.ets；房间头另见 RoomDetailHeader.ets。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { RoomInfo } from '../../services/AtChat';
import { IosGroup, IosRow } from '../IosList';
import { loopChipTextOf } from '../chatroom/ChatRoomComposerOverlay';
import {
  roomCreatorOf,
  roomJoinRuleOf
} from '../../services/room-detail/roomDetailCore';
import { roomEncryptedTextOf, roomTopicTextOf } from '../../services/room-detail/roomDetailText';
import { RoomIdRow, RoomInfoValueRow, RoomLoadErrorRow } from './RoomDetailRows';

// 任务条（自输入区胶囊迁入）：loop 状态 + 模式名 + 活动项目入口；
// 加载 / 无任务均显式给行（不藏组）
@Component
export struct RoomDetailTaskGroup {
  aboutToAppear(): void {
  }

  @Prop taskLoading: boolean = false;
  @Prop taskState: string = '';
  @Prop taskMode: string = '';
  @Prop taskRunId: string = '';

  // 活动项目入口（壳 requestWfProject）
  onOpenProject: (runId: string) => void = (_runId: string): void => {};

  build() {
    IosGroup({ title: t($r('app.string.at_task_title')) }) {
      if (this.taskLoading) {
        IosRow({
          showIcon: false,
          label: t($r('app.string.common_loading')),
          tappable: false
        })
      } else if (this.taskState === 'running' || this.taskState === 'awaiting_user') {
        IosRow({
          showIcon: false,
          label: loopChipTextOf(this.taskState, this.taskMode),
          trailing: this.taskRunId.length > 0 ? t($r('app.string.common_view')) : '',
          tappable: this.taskRunId.length > 0,
          showChevron: this.taskRunId.length > 0,
          onPress: (): void => {
            this.onOpenProject(this.taskRunId);
          }
        })
      } else {
        IosRow({
          showIcon: false,
          label: t($r('app.string.at_task_none')),
          tappable: false
        })
      }
    }
  }
}

// 基础信息组：ID 行（整行可点复制）+ 主题（roomInfo 未取到时不显）+ 免打扰/隐藏工具开关
@Component
export struct RoomDetailBaseGroup {
  aboutToAppear(): void {
  }

  @Prop roomId: string = '';
  @Prop isDark: boolean = false;
  @Prop roomInfo: RoomInfo | null = null;
  @Prop muted: boolean = false;
  @Prop hideTools: boolean = false;

  onCopy: (text: string) => void = (_text: string): void => {};
  onToggleMuted: () => void = (): void => {};
  onToggleTools: () => void = (): void => {};

  build() {
    IosGroup({ title: '' }) {
      // ID 行自定义（插件 1:1：ID mono 主色而非 IosRow 的次色副标题）
      RoomIdRow({
        roomId: this.roomId,
        isDark: this.isDark,
        onCopy: (text: string): void => {
          this.onCopy(text);
        }
      })
      // 主题（对齐插件 RoomInfoDrawer 主题行；空显「—」；roomInfo 未取到时不显）
      if (this.roomInfo !== null) {
        RoomInfoValueRow({
          label: t($r('app.string.at_room_topic')),
          value: roomTopicTextOf(this.roomInfo),
          mono: false
        })
      }
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_chat_mute')),
        hasSwitch: true,
        switchOn: this.muted,
        onSwitch: (on: boolean): void => {
          if (on !== this.muted) {
            this.onToggleMuted();
          }
        }
      })
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_chat_hide_tools')),
        hasSwitch: true,
        switchOn: this.hideTools,
        onSwitch: (on: boolean): void => {
          if (on !== this.hideTools) {
            this.onToggleTools();
          }
        }
      })
    }
  }
}

// 房间操作组（对齐插件 RoomInfoDrawer「房间操作」块；静音/隐藏工具为 Harmony 扩展行，
// 插件侧对应「静音此房间」按钮，保留开关惯例）
@Component
export struct RoomDetailActionsGroup {
  aboutToAppear(): void {
  }

  @Prop memberCount: number = 0;

  onRename: () => void = (): void => {};
  onSearch: () => void = (): void => {};
  onMembers: () => void = (): void => {};
  onFiles: () => void = (): void => {};
  onStartTask: () => void = (): void => {};

  build() {
    IosGroup({ title: t($r('app.string.at_room_actions')) }) {
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_chat_rename_room')),
        tappable: true,
        onPress: (): void => {
          this.onRename();
        }
      })
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_chat_search_menu')),
        tappable: true,
        onPress: (): void => {
          this.onSearch();
        }
      })
      // 成员行常显（不再以 memberCount>0 门控）：冷启动缓存空表时行曾整行消失，
      // 是「成员不能用」的最直观形态；面板现带 加载/失败重试/空 三态，随时可开
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_members_menu')),
        tappable: true,
        onPress: (): void => {
          this.onMembers();
        }
      })
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_proj_files_title')),
        tappable: true,
        onPress: (): void => {
          this.onFiles();
        }
      })
      if (this.memberCount >= 1 && this.memberCount <= 2) {
        IosRow({
          showIcon: false,
          label: t($r('app.string.at_chat_start_task')),
          tappable: true,
          onPress: (): void => {
            this.onStartTask();
          }
        })
      }
    }
  }
}

// 设置组（对齐插件 RoomInfoDrawer 设置块：加入规则 / 加密 / 创建者；
// 未取到 roomInfo 时给 加载 / 失败重试 态）
@Component
export struct RoomDetailSettingsGroup {
  aboutToAppear(): void {
  }

  @Prop roomInfo: RoomInfo | null = null;
  @Prop infoErr: string = '';

  onRetry: () => void = (): void => {};

  build() {
    IosGroup({ title: t($r('app.string.at_room_settings')) }) {
      if (this.roomInfo === null) {
        if (this.infoErr.length > 0) {
          RoomLoadErrorRow({
            title: t($r('app.string.at_room_load_failed')),
            msg: this.infoErr
          })
          IosRow({
            showIcon: false,
            label: t($r('app.string.common_retry')),
            tappable: true,
            showChevron: false,
            onPress: (): void => {
              this.onRetry();
            }
          })
        } else {
          IosRow({
            showIcon: false,
            label: t($r('app.string.common_loading')),
            tappable: false
          })
        }
      } else {
        RoomInfoValueRow({
          label: t($r('app.string.at_room_join_rule')),
          value: roomJoinRuleOf(this.roomInfo),
          mono: true
        })
        RoomInfoValueRow({
          label: t($r('app.string.at_room_encrypted')),
          value: roomEncryptedTextOf(this.roomInfo),
          mono: false
        })
        if (roomCreatorOf(this.roomInfo).length > 0) {
          RoomInfoValueRow({
            label: t($r('app.string.at_room_creator')),
            value: roomCreatorOf(this.roomInfo),
            mono: true
          })
        }
      }
    }
  }
}

// 危险操作组（清除聊天记录 / 退出房间 / 退出并删除；确认框栅栏在壳）
@Component
export struct RoomDetailDangerGroup {
  aboutToAppear(): void {
  }

  onClear: () => void = (): void => {};
  onLeave: () => void = (): void => {};
  onLeaveForget: () => void = (): void => {};

  build() {
    IosGroup({ title: '' }) {
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_chat_clear_records')),
        destructive: true,
        tappable: true,
        onPress: (): void => {
          this.onClear();
        }
      })
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_chat_leave_room')),
        destructive: true,
        tappable: true,
        onPress: (): void => {
          this.onLeave();
        }
      })
      // 退出并删除（对齐插件 RoomInfoDrawer danger「退出并删除」：leave + forget）
      IosRow({
        showIcon: false,
        label: t($r('app.string.at_chat_leave_forget')),
        destructive: true,
        tappable: true,
        onPress: (): void => {
          this.onLeaveForget();
        }
      })
    }
  }
}

// 刷新组（对齐插件 RoomInfoDrawer footer 刷新钮：重取房间详情；加载中禁用）
@Component
export struct RoomDetailRefreshGroup {
  aboutToAppear(): void {
  }

  @Prop infoLoading: boolean = false;

  onRefresh: () => void = (): void => {};

  build() {
    IosGroup({ title: '' }) {
      IosRow({
        showIcon: false,
        label: t($r('app.string.common_refresh')),
        tappable: !this.infoLoading,
        showChevron: false,
        onPress: (): void => {
          if (!this.infoLoading) {
            this.onRefresh();
          }
        }
      })
    }
  }
}
