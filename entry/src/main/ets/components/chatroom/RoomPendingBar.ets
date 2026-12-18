/*
 * 房内项目阻塞处理条（插件 components/RoomPendingBar.tsx 1:1 移植）：
 * 当前房间 interrupt（paused/blocked）待办投影到聊天顶部——任务标题 + 原因 +
 * 就地填处理意见 +「查看工作流」直达。提交走 AtPending.sendInterventionReply
 * 单一发送链（房间消息【干预答复】前缀 + resolve 记账 + 同 taskId 同伴清理），
 * 提交后本地 resolve 不等 worker 回报（worker 未处理则下轮 sync 重现，池语义）。
 * 高度测量经 setBarH 回写壳 @State，List 首项 spacer 同量补偿防首条消息被遮挡。
 */
import { t, tf } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { PendingItem, sendInterventionReply } from '../../services/AtPending';
import { accentColor } from '../../theme/Accent';
import { EMPTY_CONN } from './ChatRoomOps';
import { ConfigurationConstant } from '@kit.AbilityKit';

// 单条 interrupt 行：标题行（状态 + 任务 + 项目）/ 原因行 / 输入行（意见 + 提交 + 查看工作流）
@Component
struct RoomPendingBarRow {
  item: PendingItem = new PendingItem();
  conn: AtConnection = EMPTY_CONN;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  onOpenProject: (runId: string) => void = (runId: string): void => {};
  onRefresh: () => void = (): void => {};
  toast: (msg: string) => void = (msg: string): void => {};
  @State text: string = '';
  @State busy: boolean = false;

  private titleOf(): string {
    if (this.item.taskTitle.length > 0) {
      return this.item.taskTitle;
    }
    if (this.item.taskId.length > 0) {
      return this.item.taskId;
    }
    return t($r('app.string.at_hitl_task'));
  }

  private questionOf(): string {
    const q: string = this.item.question;
    if (q.length > 0 && q !== this.item.raw) {
      return tf($r('app.string.at_hitl_reason'), q);
    }
    return t($r('app.string.at_hitl_no_reason'));
  }

  // 提交 = 单一发送链（无 roomId throw → catch 分支报错，不落假「已提交」）
  private submit(): void {
    const body: string = this.text.trim();
    if (body.length === 0 || this.busy) {
      return;
    }
    this.busy = true;
    void sendInterventionReply(this.conn, this.item.roomId, body, this.item.id)
      .then((): void => {
        this.text = '';
        this.toast(t($r('app.string.at_hitl_sent')));
      })
      .catch((): void => {
        this.toast(t($r('app.string.at_hitl_send_failed')));
      })
      .then((): void => {
        this.busy = false;
        this.onRefresh();
      });
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Column() {
      Row() {
        SymbolGlyph($r('sys.symbol.exclamationmark_triangle'))
          .fontSize(12)
          .fontColor([this.isDark ? '#faad14' : '#d46b08'])
        Text(this.item.raw === 'paused'
          ? t($r('app.string.at_hitl_paused')) : t($r('app.string.at_hitl_blocked')))
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.isDark ? '#faad14' : '#d46b08')
          .margin({ left: 4 })
        Text(`· ${this.titleOf()}`)
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.item.projectTitle.length > 0) {
          Text(this.item.projectTitle)
            .fontSize(11)
            .opacity(0.7)
            .fontColor($r('app.color.text_primary_strong'))
            .margin({ left: 6 })
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')
      Text(this.questionOf())
        .fontSize(12)
        .opacity(0.85)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 6 })
      Row() {
        TextInput({ text: this.text, placeholder: t($r('app.string.at_hitl_input_ph')) })
          .fontSize(12)
          .height(32)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .layoutWeight(1)
          .enterKeyType(EnterKeyType.Done)
          .onSubmit((): void => {
            this.submit();
          })
          .enabled(!this.busy)
        Button(t($r('app.string.at_hitl_submit')))
          .fontSize(12)
          .height(32)
          .padding({ left: 12, right: 12 })
          .margin({ left: 6 })
          .enabled(!this.busy)
          .onClick((): void => {
            this.submit();
          })
        if (this.item.projectId.length > 0) {
          Button(t($r('app.string.at_hitl_view_wf')))
            .fontSize(12)
            .height(32)
            .padding({ left: 12, right: 12 })
            .margin({ left: 6 })
            .backgroundColor(Color.Transparent)
            .fontColor(accentColor(this.isDark))
            .onClick((): void => {
              this.onOpenProject(this.item.projectId);
            })
        }
      }
      .width('100%')
      .margin({ top: 6 })
    }
    .width('100%')
    .padding(10)
    .borderRadius(8)
    .border({ width: 1, color: '#fa8c16' })
    .backgroundColor(this.isDark ? '#24FA8C16' : '#0FFA8C16')
  }
}

// 当前房间的项目 interrupt 条（调用方在无待办时不渲染本组件，不占位）
@Component
export struct RoomPendingBar {
  items: PendingItem[] = [];
  conn: AtConnection = EMPTY_CONN;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  setBarH: (h: number) => void = (h: number): void => {};
  onOpenProject: (runId: string) => void = (runId: string): void => {};
  onRefresh: () => void = (): void => {};
  toast: (msg: string) => void = (msg: string): void => {};

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Column() {
      Text(tf($r('app.string.at_hitl_count'), this.items.length))
        .fontSize(11)
        .opacity(0.65)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
      ForEach(this.items, (it: PendingItem): void => {
        RoomPendingBarRow({
          item: it,
          conn: this.conn,
          isDark: this.isDark,
          onOpenProject: this.onOpenProject,
          onRefresh: this.onRefresh,
          toast: this.toast
        })
          .margin({ top: 6 })
      }, (it: PendingItem): string => it.id)
    }
    .width('100%')
    // 实底背板：本条是 List 上的覆盖层（插件侧为流内布局），滚动内容从条下穿过时不透出
    .padding({ top: 6, left: 4, right: 4, bottom: 2 })
    .backgroundColor($r('app.color.page_bg'))
    .onAreaChange((_old: Area, now: Area): void => {
      const h: number = typeof now.height === 'number' ? now.height as number : 0;
      this.setBarH(h);
    })
  }
}
