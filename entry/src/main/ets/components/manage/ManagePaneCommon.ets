/*
 * 管理域面板共享态：团队行模型 + 取数失败卡（团队 / 人员域共用）。
 * 只含展示与数据形状，不含任何域专属取数逻辑 —— 三域 pane 互不 import。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';

// 团队行（插件 buildTeamRows 1:1：行源恒 = /teams/structure workerTree；
// 「未分组」= 后端伪团队行（team_name 空或 "未分组"），固定置底）
export class ManageTeamRow {
  key: string = '';
  title: string = '';
  desc: string = '';
  memberCount: number = 0;
  readyCount: number = 0;
  totalWorkers: number = 0;
  showReady: boolean = false;
  isCr: boolean = false;
  isUngrouped: boolean = false;
  matched: string[] = [];
  // 团队首字母头像（Leader 名；无 leader 回退团队名——插件 MgAvatar name 同款）
  leaderName: string = '';
  phase: string = '';
  // 插件 TeamRow 字段：会话灯键（leader 名）/ 状态摘要 / 待决策数 / 排序键 / 成员名单
  roomId: string = '';
  sleeping: number = 0;
  abnormal: number = 0;
  pending: number = 0;
  sortName: string = '';
  memberNames: string[] = [];

  constructor(key: string, title: string, desc: string, memberCount: number,
    readyCount: number, totalWorkers: number, showReady: boolean, isCr: boolean) {
    this.key = key;
    this.title = title;
    this.desc = desc;
    this.memberCount = memberCount;
    this.readyCount = readyCount;
    this.totalWorkers = totalWorkers;
    this.showReady = showReady;
    this.isCr = isCr;
  }

  // 首字母（插件 MgAvatar name = leader 名 → 团队名；未分组行 = "未分组" 首字）
  initialOf(): string {
    const src: string = this.leaderName.length > 0 ? this.leaderName : this.title;
    return src.length > 0 ? src.slice(0, 1).toUpperCase() : '?';
  }
}

// 未选中占位（2 栏详情列）
@Component
export struct ManageDetailPlaceholder {
  hint: string = '';

  build() {
    Column() {
      Text(this.hint.length > 0 ? this.hint : t($r('app.string.at_manage_detail_placeholder')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_tertiary'))
        .textAlign(TextAlign.Center)
        .width('100%')
        .padding({ top: 48 })
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .justifyContent(FlexAlign.Start)
  }
}

// 取数失败态（结构树/管理面都没拿到数据，与「真 0 条」空态区分）
@Component
export struct ManageLoadFail {
  @Prop text: string = '';
  @Prop isDark: boolean = false;
  onRetry: () => void = (): void => {};

  build() {
    Column({ space: 6 }) {
      Text(this.text.length > 0 ? this.text : t($r('app.string.at_manage_load_failed')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .textAlign(TextAlign.Center)
      Row() {
        Text(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
      }
      .height(32)
      .padding({ left: 14, right: 14 })
      .borderRadius(16)
      .backgroundColor($r('app.color.danger_bg'))
      .onClick((): void => {
        this.onRetry();
      })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({ top: 24, bottom: 24 })
  }
}
