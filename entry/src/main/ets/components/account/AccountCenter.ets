/*
 * 账号与服务器中心（微信/QQ 式「账号/服务器列表 + 一键切换」）。
 *
 * 恢复窗口级对话框承载（DialogFrame），
 * 「添加账号」表单整段迁 pages/AccountAddPage.ets 独立整页（路由 'accountadd'）——
 * 本组件列表底部给一行「添加账号」入口：点击 = 先关对话框、再推入添加页（宿主的
 * onAddAccount 回调负责关 + 推，避免对话框与页面推入叠层）。
 *
 * 入口：首页身份行「切换」胶囊（窗口级对话框，HomePane 承载）；「账号与服务器」页
 * （pages/AccountCenterPage.ets）顶部「切换账号」按钮（同对话框，页内承载）。
 * 本组件自持列表/当前账号/二次确认状态，不依赖宿主传入 conn。
 *
 * 功能：
 *   - 账号与服务器列表：一行 = 一个服务器 + 账号（头像首字母、本地名、服务器 host、
 *     级别 chip 仅 L1/L2——产品只保留 L1/L2，历史 L3 已下线并归一为 L2、最近使用时间/
 *     当前账号标记）；点非当前行 = 一键切换（当前行不切）；
 *   - 添加账号：底部「添加账号」行 → 关闭对话框 + 推入 pages/AccountAddPage.ets
 *     （表单 = 原本组件内添加表单逐字搬迁：服务器地址 + Matrix 账号 + 密码，
 *     地址填法统一入口/分地址 + 地址模式 + http(s) 自动识别；登录成功自动入库
 *     完整地址配置 + addressMode 并停在该账号）；
 *   - 移除账号：仅非当前行可移除，行内二次确认（不叠系统弹窗，避免 openCustomDialog
 *     上再弹 promptAction.showDialog 的层级不确定性）；移除后保留其余账号；
 *   - 退出当前账号：沿用 clearConnection 语义（清连接 + 当前 acct 缓存 + 内存 reset），
 *     账号列表保留，弹窗保持打开可直接点其他账号切回；行内二次确认；
 *   - 切换/失败：内联诚实错误（不假装成功、不回落上一账号数据）；
 *     切换成功：toast + 关闭对话框；首页/聊天/团队/身份行经
 *     CONN_STORE_EVENT 刷新到目标账号）。
 *
 * 列表状态：@State rows（AccountRowData[]）在 reload / busyId / confirm 变化时整体重建
 * （新数组 + 全量字段）；ForEach 的 key 把「当前/忙碌/确认/禁用」状态位一并编码
 * （rowKey：id|current|busy|confirming|disabled）—— 官方口径：ForEach 对 key 相同的
 * 旧 item 复用子组件、不再执行 itemGenerator，只换数组引用不会刷新既有行；把状态位
 * 放进 key 才能让 current/busy/confirm 标记与行内确认条即时重建（同 @Builder 按值
 * 传参不刷新）。
 */
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor, isDarkMode } from '../../theme/Accent';
import { t, tf } from '../../services/I18n';
import { DialogFrame } from '../DialogFrame';
import { showToast } from '../PromptUtil';
import {
  AccountActionResult,
  StoredAccount,
  accountLevelOf,
  currentAccountId,
  deployHostOf,
  listAccounts,
  logoutCurrentAccount,
  removeAccount,
  switchToAccount
} from '../../services/AccountStore';
import { formatChatTime } from '../../services/AtData';
import { errMsg } from '../../services/ErrorText';
import { roleLevelBadge } from '../../services/RoleLevel';

// 列表行视图模型：把「账号档案 + 当前/忙碌/确认态」拍平成不可变行数据，
// 任何状态变化都重建 rows（新数组引用）→ ForEach 重渲染（见文件头）。
class AccountRowData {
  id: string = '';
  label: string = '';
  host: string = '';
  level: number = 0;
  lastUsedText: string = '';
  current: boolean = false;
  busy: boolean = false;
  confirming: boolean = false;
  disabled: boolean = false;
}

// ── 行组件：单行账号卡（@Prop 动态字段；状态变化由父重建行数据驱动）──────────

@Component
struct AccountRow {
  @Prop label: string = '';
  @Prop host: string = '';
  @Prop level: number = 0;
  @Prop lastUsedText: string = '';
  @Prop current: boolean = false;
  @Prop busy: boolean = false;
  @Prop confirming: boolean = false;
  @Prop disabled: boolean = false;
  onSwitch: () => void = (): void => {};
  onAskRemove: () => void = (): void => {};
  onCancelRemove: () => void = (): void => {};
  onConfirmRemove: () => void = (): void => {};
  @State dark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private onAppColorMode(): void {
    this.dark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.dark = isDarkMode(ctx);
  }

  private initial(): string {
    const s: string = this.label.trim();
    return s.length > 0 ? s.substring(0, 1).toUpperCase() : '?';
  }

  // 级别 chip 文案：产品仅 L1/L2；历史 3 已下线归一 L2（roleLevelBadge 兜底，绝不显 L3）。
  private levelText(): string {
    return roleLevelBadge(this.level);
  }

  private mainOnClick(): void {
    if (this.current || this.busy || this.confirming || this.disabled) {
      return;
    }
    this.onSwitch();
  }

  private removeOnClick(): void {
    if (this.current || this.busy || this.confirming || this.disabled) {
      return;
    }
    this.onAskRemove();
  }

  @Builder
  mainRow() {
    Row() {
      Row() {
        Stack() {
          Text(this.initial())
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
        }
        .width(44)
        .height(44)
        .borderRadius(22)
        .backgroundColor(accentColor(this.dark))
        Column() {
          Row() {
            Text(this.label)
              .fontSize(UiTokens.fsBody)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary_strong'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            if (this.current) {
              Text(t($r('app.string.at_team_scope_account')))
                .fontSize(UiTokens.fsChip)
                .fontColor(accentColor(this.dark))
                .backgroundColor($r('app.color.accent_soft_bg'))
                .borderRadius(UiTokens.chipRadius)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .margin({ left: 6 })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          if (this.host.length > 0) {
            Text(this.host)
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 2 })
          }
          Row() {
            if (this.levelText().length > 0) {
              Text(this.levelText())
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_secondary'))
                .backgroundColor($r('app.color.card_bg'))
                .borderRadius(UiTokens.chipRadius)
                .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                .margin({ right: 6 })
            }
            if (this.lastUsedText.length > 0) {
              Text(`${t($r('app.string.at_accounts_last_used'))} ${this.lastUsedText}`)
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_tertiary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
          }
          .alignItems(VerticalAlign.Center)
          .margin({ top: 4 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 10 })
        if (this.busy) {
          LoadingProgress()
            .width(18)
            .height(18)
            .color($r('app.color.text_secondary'))
            .margin({ left: 6 })
        } else if (this.current) {
          Image($r('app.media.check'))
            .width(18)
            .height(18)
            .fillColor(accentColor(this.dark))
            .margin({ left: 6 })
        } else {
          Image($r('app.media.chevron_right'))
            .width(16)
            .height(16)
            .fillColor($r('app.color.text_tertiary'))
            .margin({ left: 4 })
        }
      }
      .layoutWeight(1)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.mainOnClick();
      })
      if (!this.current && !this.busy) {
        // trash 图标钮（40×40 透明、16px 灰——可发现性差）
        // →「移除账号」文本钮（中性色触发钮；破坏性强调留给行内确认条的红钮——iOS 口径；
        // 非当前行才渲染，行内二次确认模型不变，替换原 40×40 图标区、行高节奏不塌）
        Button({ type: ButtonType.Normal }) {
          Text(t($r('app.string.at_accounts_remove')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
        }
        .height(30)
        .padding({ left: 10, right: 10 })
        .borderRadius(8)
        .backgroundColor($r('app.color.card_bg'))
        .margin({ left: 4 })
        .opacity(this.disabled ? 0.4 : 1)
        .onClick((): void => {
          this.removeOnClick();
        })
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 68 })
    .padding({ left: 12, right: 8, top: 10, bottom: 10 })
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(12)
    .border({ width: this.current ? 1 : 0, color: accentColor(this.dark), radius: 12 })
  }

  @Builder
  confirmStrip() {
    Column() {
      Text(tf($r('app.string.at_accounts_remove_confirm'), this.label))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .wordBreak(WordBreak.BREAK_ALL)
      Row() {
        Button(t($r('app.string.common_cancel')))
          .layoutWeight(1)
          .height(38)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(9)
          .margin({ right: 8 })
          .onClick((): void => {
            this.onCancelRemove();
          })
        Button(t($r('app.string.at_accounts_remove')))
          .layoutWeight(1)
          .height(38)
          .fontSize(UiTokens.fsSecondary)
          .fontColor(Color.White)
          .backgroundColor($r('app.color.status_error'))
          .borderRadius(9)
          .onClick((): void => {
            this.onConfirmRemove();
          })
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('100%')
    .padding(12)
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(12)
  }

  build() {
    Column() {
      if (this.confirming) {
        this.confirmStrip()
      } else {
        this.mainRow()
      }
    }
    .width('100%')
  }
}

// ── 账号中心（窗口级对话框内容：DialogFrame 壳 + 列表 + 底部「添加账号」行）────

@Component
export struct AccountCenter {
  // 宿主回调（对话框语义）：onClose = 宿主关闭对话框；onAddAccount = 宿主先关闭对话框
  // 再推入 'accountadd' 页（先关后推，避免对话框与页面推入叠层；添加表单已迁
  // pages/AccountAddPage.ets 独立整页）
  onClose: () => void = (): void => {};
  onAddAccount: () => void = (): void => {};

  @State rows: AccountRowData[] = [];
  @State currentId: string = '';
  @State loading: boolean = true;
  @State busyId: string = '';
  @State opBusy: boolean = false;
  @State errMsg: string = '';
  // 移除二次确认（行内）
  @State confirmId: string = '';
  // 退出当前账号二次确认（行内）
  @State confirmLogout: boolean = false;
  private accounts: StoredAccount[] = [];
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.isDark = isDarkMode(ctx);
    void this.reload();
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private anyBusy(): boolean {
    return this.busyId.length > 0 || this.opBusy;
  }

  // 由 accounts + 当前/忙碌/确认状态重建行数据（新数组 → ForEach 重渲染）
  private syncRows(): void {
    const out: AccountRowData[] = [];
    const disabled: boolean = this.anyBusy();
    // 循环内先取本地快照（避免循环里反复读 @State：hp-arkui-no-state-var-access-in-loop）
    const currentId: string = this.currentId;
    const busyId: string = this.busyId;
    const confirmId: string = this.confirmId;
    for (const acc of this.accounts) {
      const row: AccountRowData = new AccountRowData();
      row.id = acc.scopeId;
      row.label = acc.label;
      const host: string = deployHostOf(acc);
      // 行内明确标出「服务器 · host」，让「这一行 = 服务器 + 账号」一眼可辨。
      row.host = host.length > 0
        ? `${t($r('app.string.at_accounts_server'))} · ${host}` : acc.matrixUserId;
      row.level = accountLevelOf(acc);
      row.lastUsedText = formatChatTime(acc.lastUsedAt);
      row.current = acc.scopeId === currentId;
      row.busy = acc.scopeId === busyId;
      row.confirming = acc.scopeId === confirmId;
      row.disabled = disabled;
      out.push(row);
    }
    this.rows = out;
  }

  private async reload(): Promise<void> {
    try {
      this.accounts = await listAccounts();
      this.currentId = await currentAccountId();
      this.loading = false;
      this.syncRows();
    } catch (e) {
      this.loading = false;
      this.errMsg = errMsg(e as Error);
      this.syncRows();
    }
  }

  // ── 切换 ──

  private async switchTo(acc: StoredAccount): Promise<void> {
    if (this.anyBusy() || acc.scopeId === this.currentId) {
      return;
    }
    this.errMsg = '';
    this.confirmId = '';
    this.confirmLogout = false;
    this.busyId = acc.scopeId;
    this.syncRows();
    try {
      const res: AccountActionResult = await switchToAccount(acc.scopeId);
      if (!res.ok) {
        this.busyId = '';
        this.syncRows();
        this.errMsg = tf($r('app.string.at_accounts_switch_fail'), res.error);
        return;
      }
      await this.reload();
      this.busyId = '';
      this.syncRows();
      if (res.switched) {
        this.toast(tf($r('app.string.at_accounts_switch_ok'),
          res.label.length > 0 ? res.label : acc.label));
      }
      // 切换成功 → 关闭对话框；首页/聊天/团队/身份行随
      // CONN_STORE_EVENT 刷新到目标账号
      this.onClose();
    } catch (e) {
      this.busyId = '';
      this.syncRows();
      this.errMsg = tf($r('app.string.at_accounts_switch_fail'), errMsg(e as Error));
    }
  }

  // ── 移除账号（非当前；行内二次确认）──

  private askRemove(acc: StoredAccount): void {
    if (this.anyBusy() || acc.scopeId === this.currentId) {
      return;
    }
    this.errMsg = '';
    this.confirmLogout = false;
    this.confirmId = acc.scopeId;
    this.syncRows();
  }

  private cancelRemove(): void {
    if (this.busyId.length > 0) {
      return;
    }
    this.confirmId = '';
    this.syncRows();
  }

  private async doRemove(acc: StoredAccount): Promise<void> {
    if (this.anyBusy() || acc.scopeId === this.currentId) {
      return;
    }
    this.errMsg = '';
    this.confirmId = '';
    this.busyId = acc.scopeId;
    this.syncRows();
    try {
      const res: AccountActionResult = await removeAccount(acc.scopeId);
      if (!res.ok) {
        this.busyId = '';
        this.syncRows();
        this.errMsg = res.error.length > 0 ? res.error : '';
        return;
      }
      await this.reload();
      this.busyId = '';
      this.syncRows();
      this.toast(t($r('app.string.at_accounts_remove_ok')));
    } catch (e) {
      this.busyId = '';
      this.syncRows();
      this.errMsg = errMsg(e as Error);
    }
  }

  // ── 退出当前账号（沿用 clearConnection；账号列表保留；行内二次确认）──

  private askLogout(): void {
    if (this.anyBusy() || this.currentId.length === 0) {
      return;
    }
    this.errMsg = '';
    this.confirmId = '';
    this.confirmLogout = true;
    this.syncRows();
  }

  private cancelLogout(): void {
    if (this.opBusy) {
      return;
    }
    this.confirmLogout = false;
  }

  private async doLogout(): Promise<void> {
    if (this.anyBusy()) {
      return;
    }
    this.errMsg = '';
    this.confirmLogout = false;
    this.opBusy = true;
    this.syncRows();
    try {
      const res: AccountActionResult = await logoutCurrentAccount();
      await this.reload();
      if (res.ok) {
        this.toast(t($r('app.string.at_settings_disconnect_ok')));
      } else {
        this.errMsg = res.error.length > 0 ? res.error : '';
      }
    } catch (e) {
      this.errMsg = errMsg(e as Error);
      await this.reload();
    } finally {
      this.opBusy = false;
      this.syncRows();
    }
  }

  // ── 视图 ──

  @Builder
  errorBanner() {
    if (this.errMsg.length > 0) {
      Text(this.errMsg)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.status_error'))
        .width('100%')
        .wordBreak(WordBreak.BREAK_ALL)
        .padding({ left: 10, right: 10, top: 8, bottom: 8 })
        .backgroundColor($r('app.color.error_soft_bg'))
        .borderRadius(8)
    }
  }

  // 底部「添加账号」行（通栏行式入口）= 关闭对话框 + 推入 'accountadd' 页
  // （宿主 onAddAccount 回调负责先关后推；原列表内添加表单整段迁 pages/AccountAddPage.ets）
  @Builder
  addAccountRow() {
    Row() {
      Stack() {
        Image($r('app.media.icon_add_file'))
          .width(18)
          .height(18)
          .fillColor(accentColor(this.isDark))
      }
      .width(44)
      .height(44)
      .borderRadius(22)
      .backgroundColor($r('app.color.accent_soft_bg'))
      Text(t($r('app.string.at_accounts_add')))
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .margin({ left: 10 })
        .layoutWeight(1)
      Image($r('app.media.chevron_right'))
        .width(16)
        .height(16)
        .fillColor($r('app.color.text_tertiary'))
        .margin({ right: 4 })
    }
    .width('100%')
    .constraintSize({ minHeight: 68 })
    .padding({ left: 12, right: 8, top: 10, bottom: 10 })
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(12)
    .opacity(this.anyBusy() ? 0.5 : 1)
    .onClick((): void => {
      if (!this.anyBusy()) {
        this.onAddAccount();
      }
    })
  }

  @Builder
  logoutSection() {
    if (this.confirmLogout) {
      Column() {
        Text(t($r('app.string.at_settings_disconnect_confirm')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
        Row() {
          Button(t($r('app.string.common_cancel')))
            .layoutWeight(1)
            .height(40)
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(9)
            .margin({ right: 8 })
            .opacity(this.opBusy ? 0.5 : 1)
            .onClick((): void => {
              this.cancelLogout();
            })
          Button(t($r('app.string.at_accounts_logout')))
            .layoutWeight(1)
            .height(40)
            .fontSize(UiTokens.fsSecondary)
            .fontColor(Color.White)
            .backgroundColor($r('app.color.status_error'))
            .borderRadius(9)
            .opacity(this.opBusy ? 0.5 : 1)
            .onClick((): void => {
              if (!this.opBusy) {
                void this.doLogout();
              }
            })
        }
        .width('100%')
        .margin({ top: 10 })
      }
      .width('100%')
      .padding(12)
      .backgroundColor($r('app.color.card_surface'))
      .borderRadius(12)
    } else {
      Button(t($r('app.string.at_accounts_logout')))
        .width('100%')
        .height(44)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.status_error'))
        .backgroundColor($r('app.color.card_surface'))
        .borderRadius(10)
        .opacity(this.anyBusy() ? 0.5 : 1)
        .onClick((): void => {
          this.askLogout();
        })
    }
  }

  @Builder
  body() {
    Column({ space: 10 }) {
      this.errorBanner()
      // 说明：每行 = 服务器 + 账号；点行一键切换；底部「添加账号」行进入添加页。
      Text(t($r('app.string.at_accounts_sub')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .lineHeight(18)
        .wordBreak(WordBreak.BREAK_ALL)
      if (this.loading) {
        Row() {
          LoadingProgress()
            .width(24)
            .height(24)
            .color($r('app.color.text_secondary'))
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ top: 24, bottom: 24 })
      } else {
        if (this.rows.length > 0) {
          ForEach(this.rows, (row: AccountRowData): void => {
            AccountRow({
              label: row.label,
              host: row.host,
              level: row.level,
              lastUsedText: row.lastUsedText,
              current: row.current,
              busy: row.busy,
              confirming: row.confirming,
              disabled: row.disabled,
              onSwitch: (): void => {
                this.switchRow(row.id);
              },
              onAskRemove: (): void => {
                this.askRemoveRow(row.id);
              },
              onCancelRemove: (): void => {
                this.cancelRemove();
              },
              onConfirmRemove: (): void => {
                this.confirmRemoveRow(row.id);
              }
            })
          }, (row: AccountRowData): string => `${row.id}|${row.current ? 'c' : 'n'}|${row.busy ? 'b' : ''}|${row.confirming ? 'q' : ''}|${row.disabled ? 'd' : ''}`)
        } else {
          Text(t($r('app.string.at_accounts_add_hint')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .wordBreak(WordBreak.BREAK_ALL)
            .padding({ top: 8, bottom: 8 })
        }
        this.addAccountRow()
        if (this.currentId.length > 0) {
          this.logoutSection()
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  private rowOf(id: string): StoredAccount | null {
    for (const acc of this.accounts) {
      if (acc.scopeId === id) {
        return acc;
      }
    }
    return null;
  }

  private switchRow(id: string): void {
    const acc: StoredAccount | null = this.rowOf(id);
    if (acc !== null) {
      void this.switchTo(acc);
    }
  }

  private askRemoveRow(id: string): void {
    const acc: StoredAccount | null = this.rowOf(id);
    if (acc !== null) {
      this.askRemove(acc);
    }
  }

  private confirmRemoveRow(id: string): void {
    const acc: StoredAccount | null = this.rowOf(id);
    if (acc !== null) {
      void this.doRemove(acc);
    }
  }

  build() {
    DialogFrame({
      title: t($r('app.string.at_accounts_title')),
      onClose: (): void => {
        if (!this.anyBusy()) {
          this.onClose();
        }
      },
      content: (): void => {
        this.body()
      }
    })
  }
}
