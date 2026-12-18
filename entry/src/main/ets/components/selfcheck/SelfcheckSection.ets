/*
 * 自检区（pages/SelfcheckPage.ets 去壳移入「账号与服务器」页第三段，内容零行为变化；
 * 聊天布局诊断卡（纯客户端现场值测量）已整卡移除——自检回归「六档运行 + 结果」本体）。
 *
 * 六档：L0 本地环境 / L1 连通性 / L2 认证与 API / L3 房间实连检查 / L4 端到端 / 全部。
 * 原生把 Web 的六个直跑按钮收成「档位芯片选择 + 运行」：芯片点选即切换待跑级别，
 * 运行调 POST /selfcheck/{level}（L3 逐房间发 [selfcheck] ping 并等回复，每房间约 45s →
 * 300s 长超时）。结果 = 逐级别检查卡（状态字形 + 级别，警告 = 琥珀预期态）+ 房间实连检查卡
 * （发送/回复/产物）+ 尾部档位说明（插件 SelfCheckTab footer 逐字口径）。
 * 图标口径：界面不用 Emoji 当图标，状态用字形 ✓ / ! / ✕ + 语义色。
 *
 * 去壳口径：原页的 HdsNavDestination / customTitleBar / 沉浸首占位(栏体 106) / 整页 Scroll /
 * wideClampW 页宽钳 / params·stack 解析全部移除——本组件是宿主页（pages/AccountCenterPage.ets）
 * Scroll 内的一个分区 Column，宽度 100% 交给宿主。
 */
import { uiMaterial, LengthMetrics } from '@kit.ArkUI';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { CONN_STORE_EVENT } from '../../services/AppEvents';
import { t, tf } from '../../services/I18n';
import { describeAtError } from '../../services/ConnectionService';
import { AtConnection, connLabel, loadConnectionSafe } from '../../services/ConnectionStore';
import { storageAcctOf } from '../../services/AccountScope';
import {
  AtHttpError,
  AtSelfCheckItem,
  AtSelfCheckLevel,
  AtSelfCheckResult,
  AtSelfCheckRoom,
  fetchWorkbenchConfig,
  runSelfCheck
} from '../../services/AtConfig';
import { SwrBlob } from '../../services/local/AtSwr';
import { objOf, strOf, numOf, arrOf } from '../../services/JsonUtil';
import { hostContext } from '../../services/HostContext';
import { LongActionButton } from '../settings/LongActionButton';

@Component
export struct SelfcheckSection {
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State conn: AtConnection | null = null;
  @State matrixConfigured: boolean = false;
  @State level: string = 'l0';
  @State running: boolean = false;
  @State result: AtSelfCheckResult | null = null;
  @State runErr: string = '';

  private swr: SwrBlob = new SwrBlob();
  private storeListener: Callback<emitter.EventData> = (): void => {
    this.reload();
  };
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    this.reload();
  }

  aboutToDisappear(): void {
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  // 连接（含 Matrix 是否已配置）变化时重取
  private async reload(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    this.matrixConfigured = false;
    if (this.conn === null) {
      return;
    }
    try {
      const cfg = await fetchWorkbenchConfig(this.conn);
      this.matrixConfigured = cfg.matrixLan.length > 0 || cfg.matrixWan.length > 0;
    } catch (e) {
      this.matrixConfigured = false;
    }
    // SWR seed：无结果先出本档位上次运行缓存（再入页/切回档位秒出）
    void this.seedResult();
  }

  // SWR seed：result 为空时读本档位上次结果
  private async seedResult(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.result !== null) {
      return;
    }
    const acct: string = storageAcctOf(c);
    const e = await this.swr.load('selfcheck', acct, this.level);
    if (e !== null && this.result === null) {
      const got: AtSelfCheckResult | null = this.selfcheckFromJson(e.s);
      if (got !== null) {
        this.result = got;
      }
    }
  }

  private levelLabel(lv: string): string {
    if (lv === 'all') {
      return t($r('app.string.common_all'));
    }
    return lv.toUpperCase();
  }

  private async doRun(): Promise<void> {
    if (this.running || this.conn === null) {
      return;
    }
    const acct: string = storageAcctOf(this.conn);
    this.running = true;
    this.runErr = '';
    try {
      this.result = await runSelfCheck(this.conn, this.level);
      // SWR commit：本档位结果落 kv（再入页/切回档位可秒出上次结果）
      if (this.result !== null) {
        void this.swr.save('selfcheck', acct, this.level, JSON.stringify(this.result));
      }
    } catch (e) {
      const he: AtHttpError | null = e instanceof AtHttpError ? e as AtHttpError : null;
      this.runErr = he !== null && he.detail.length > 0
        ? he.detail
        : describeAtError(connLabel(this.conn), e as Error);
    } finally {
      this.running = false;
    }
  }

  // 选档（档位芯片点选）：第一下即生效——level 是父 @State，芯片是 @Component + @Prop
  // （状态同步单位）；不要退回「@Builder 按值传参 + Toggle isOn/onChange」旧写法
  // （官方 @Builder 文档：按值传参不参与状态刷新 → 第一次点击只改状态、视觉不刷新）。
  // 切档同时把结果区切到该档位：清空当前结果 → 读该档位 SWR 缓存（切回档位秒出；无缓存 = 空态）。
  private pickLevel(lv: string): void {
    if (this.running || this.level === lv) {
      return;
    }
    this.level = lv;
    this.runErr = '';
    this.result = null;
    void this.seedResult();
  }

  // ---- 结果 JSON → typed（对齐 AtConfig.runSelfCheck 的 parse 口径，wire 为 snake_case） ----
  private itemOf(rec: Record<string, Object>): AtSelfCheckItem {
    const out: AtSelfCheckItem = { name: '', ok: false, warn: false, detail: '', hint: '' };
    out.name = strOf(rec, 'name', '');
    out.ok = rec['ok'] === true;
    out.warn = rec['warn'] === true;
    out.detail = strOf(rec, 'detail', '');
    out.hint = strOf(rec, 'hint', '');
    return out;
  }

  private roomsOf(arr: Object[]): AtSelfCheckRoom[] {
    const out: AtSelfCheckRoom[] = [];
    for (let i = 0; i < arr.length; i++) {
      const v: Object = arr[i];
      if (v === null || typeof v !== 'object') {
        continue;
      }
      const rec: Record<string, Object> = v as Record<string, Object>;
      const outRoom: AtSelfCheckRoom = {
        roomId: strOf(rec, 'room_id', ''),
        members: numOf(rec, 'members', 0),
        membersError: strOf(rec, 'members_error', ''),
        pingOk: rec['ping_ok'] === true,
        pingEventId: strOf(rec, 'ping_event_id', ''),
        pingError: strOf(rec, 'ping_error', ''),
        hasReply: false,
        replyOk: false,
        replySender: '',
        replyDetail: '',
        hasArtifact: false,
        artifactOk: false,
        artifactDetail: ''
      };
      const members: Object | undefined = rec['members'];
      if (typeof members !== 'number') {
        outRoom.members = -1;
      }
      const reply: Record<string, Object> | null = objOf(rec['reply']);
      if (reply !== null) {
        outRoom.hasReply = true;
        outRoom.replyOk = reply['ok'] === true;
        outRoom.replySender = strOf(reply, 'sender', '');
        outRoom.replyDetail = strOf(reply, 'detail', '');
      }
      const artifact: Record<string, Object> | null = objOf(rec['artifact']);
      if (artifact !== null) {
        outRoom.hasArtifact = true;
        outRoom.artifactOk = artifact['ok'] === true;
        outRoom.artifactDetail = strOf(artifact, 'detail', '');
      }
      out.push(outRoom);
    }
    return out;
  }

  private levelOf(rec: Record<string, Object>): AtSelfCheckLevel {
    const list: AtSelfCheckItem[] = [];
    const checks: Object | undefined = rec['checks'];
    if (Array.isArray(checks)) {
      const arr: Object[] = checks as Object[];
      for (let i = 0; i < arr.length; i++) {
        if (arr[i] !== null && typeof arr[i] === 'object') {
          list.push(this.itemOf(arr[i] as Record<string, Object>));
        }
      }
    }
    const out: AtSelfCheckLevel = {
      level: strOf(rec, 'level', ''),
      ok: rec['ok'] === true,
      checks: list,
      rooms: this.roomsOf(arrOf(rec, 'rooms'))
    };
    return out;
  }

  // 结果 JSON → AtSelfCheckResult（JsonUtil 口径；解析失败 = null，页面据此不 seed）
  private selfcheckFromJson(s: string): AtSelfCheckResult | null {
    try {
      const o: Object = JSON.parse(s) as Object;
      const rec: Record<string, Object> | null = objOf(o);
      if (rec === null) {
        return null;
      }
      const out: AtSelfCheckResult = { ok: rec['ok'] === true, levels: [], summary: {}, rooms: [] };
      const levels: Object | undefined = rec['levels'];
      if (Array.isArray(levels)) {
        const arr: Object[] = levels as Object[];
        for (let i = 0; i < arr.length; i++) {
          if (arr[i] !== null && typeof arr[i] === 'object') {
            out.levels.push(this.levelOf(arr[i] as Record<string, Object>));
          }
        }
      }
      // 单级形态（无 levels，checks 直接在顶层）
      if (out.levels.length === 0 && Array.isArray(rec['checks'])) {
        out.levels.push(this.levelOf(rec));
      }
      const summary: Record<string, Object> | null = objOf(rec['summary']);
      if (summary !== null) {
        const keys: string[] = Object.keys(summary);
        for (let i = 0; i < keys.length; i++) {
          out.summary[keys[i]] = strOf(summary, keys[i], '');
        }
      }
      out.rooms = this.roomsOf(arrOf(rec, 'rooms'));
      return out;
    } catch (e) {
      return null;
    }
  }

  // 状态字形（✓ 通过 / ! 警告预期态 / ✕ 失败）
  private glyphColor(ok: boolean, warn: boolean): Resource {
    if (ok) {
      return $r('app.color.status_success');
    }
    if (warn) {
      return $r('app.color.status_warning');
    }
    return $r('app.color.status_error');
  }

  private glyphText(ok: boolean, warn: boolean): string {
    if (ok) {
      return '✓';
    }
    if (warn) {
      return '!';
    }
    return '✕';
  }

  @Builder
  checkRow(c: AtSelfCheckItem) {
    // 插件 CheckList 行 = 24px 图标列 + 名称 13/600 + detail 13 #666（inline）+ hint 12 琥珀
    Row() {
      Text(this.glyphText(c.ok, c.warn))
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.glyphColor(c.ok, c.warn))
        .width(24)
      Column() {
        Row() {
          Text(c.name)
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(600)
            .fontColor($r('app.color.text_primary_strong'))
          if (c.detail.length > 0) {
            Text(c.detail)
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
              .margin({ left: 8 })
              .layoutWeight(1)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        if (c.hint.length > 0) {
          Text(c.hint)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_warning'))
            .margin({ top: 2 })
            .wordBreak(WordBreak.BREAK_ALL)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ top: 5, bottom: 5 })
  }

  @Builder
  levelCard(lv: AtSelfCheckLevel) {
    // 插件 CheckList 级别卡 = 1px 边框 + 头部「状态字形 + 级别」（无右侧通过/失败标）
    Column() {
      Row() {
        Text(this.glyphText(lv.ok, false))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.glyphColor(lv.ok, false))
          .width(20)
        Text(this.levelLabel(lv.level))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
      }
      .width('100%')
      .margin({ bottom: 6 })
      ForEach(lv.checks, (c: AtSelfCheckItem): void => {
        this.checkRow(c)
      }, (c: AtSelfCheckItem): string => c.name)
    }
    .width('100%')
    .padding(UiTokens.cardPad)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line') })
    .borderRadius(UiTokens.cardRadius)
  }

  @Builder
  roomCard(r: AtSelfCheckRoom) {
    // 插件 RoomResultTable 房间卡 = 1px 边框 + 状态字形 + room_id 13/600 +
    // antd Tag 预设色（发送 green/red、回复 green/orange、人数中性 Tag）
    Column() {
      Row() {
        Text(this.glyphText(r.pingOk && r.replyOk, false))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.glyphColor(r.pingOk && r.replyOk, false))
          .width(20)
        Text(r.roomId)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(600)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .wordBreak(WordBreak.BREAK_ALL)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .margin({ bottom: 6 })

      Row() {
        if (r.members >= 0) {
          Text(tf($r('app.string.at_selfcheck_members'), r.members))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 8, right: 8, top: 2, bottom: 2 })
            .backgroundColor($r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line') })
            .borderRadius(UiTokens.chipRadius)
            .margin({ right: 6 })
        }
        Text(`${t($r('app.string.at_selfcheck_ping'))} ${this.glyphText(r.pingOk, false)}`)
          .fontSize(UiTokens.fsChip)
          .fontColor(r.pingOk ? $r('app.color.tag_green_text') : $r('app.color.tag_red_text'))
          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
          .backgroundColor(r.pingOk ? $r('app.color.tag_green_bg') : $r('app.color.tag_red_bg'))
          .border({ width: 1, color: r.pingOk ? $r('app.color.tag_green_border') : $r('app.color.tag_red_border') })
          .borderRadius(UiTokens.chipRadius)
          .margin({ right: 6 })
        Text(`${t($r('app.string.at_selfcheck_reply'))} ${this.glyphText(r.replyOk, false)}`)
          .fontSize(UiTokens.fsChip)
          .fontColor(r.replyOk ? $r('app.color.tag_green_text') : $r('app.color.tag_orange_text'))
          .backgroundColor(r.replyOk ? $r('app.color.tag_green_bg') : $r('app.color.tag_orange_bg'))
          .border({ width: 1, color: r.replyOk ? $r('app.color.tag_green_border') : $r('app.color.tag_orange_border') })
          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
          .borderRadius(UiTokens.chipRadius)
      }
      .width('100%')

      if (r.pingError.length > 0) {
        Text(tf($r('app.string.at_selfcheck_send_fail'), r.pingError))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .margin({ top: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      if (r.replyOk) {
        Text(`${r.replySender}：${r.replyDetail}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .margin({ top: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
      } else {
        Text(`${r.hasReply && r.replyDetail.length > 0 ? r.replyDetail : t($r('app.string.at_selfcheck_no_reply'))}—— ${t($r('app.string.at_selfcheck_reply_block_note'))}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
          .margin({ top: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
      if (r.hasArtifact) {
        Text(`${t($r('app.string.at_selfcheck_artifact'))}：${r.artifactDetail}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor(r.artifactOk ? $r('app.color.status_success') : $r('app.color.text_tertiary'))
          .margin({ top: 6 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line') })
    .borderRadius(UiTokens.cardRadius)
    .margin({ bottom: UiTokens.cardVGap })
  }

  @Builder
  resultView(res: AtSelfCheckResult) {
    Column({ space: 12 }) {
      ForEach(res.levels, (lv: AtSelfCheckLevel): void => {
        this.levelCard(lv)
      }, (lv: AtSelfCheckLevel): string => lv.level)

      if (res.rooms.length > 0) {
        Text(t($r('app.string.at_selfcheck_rooms')))
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .width('100%')
          .margin({ top: 18, bottom: 8 })
        // 列表盘点：joined_rooms 无代码上限，但本段是诊断子区
        //（自检全部就绪才展开）且位于页内滚动，保留 ForEach
        ForEach(res.rooms, (r: AtSelfCheckRoom): void => {
          this.roomCard(r)
        }, (r: AtSelfCheckRoom): string => r.roomId)
      }
    }
    .width('100%')
    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
    .margin({ top: 16 })
  }

  // 去壳 build：宿主页 Scroll 内的分区 Column（原整页 Scroll/页宽钳/沉浸占位/标题栏全部移除）
  build() {
    Column() {
      if (this.conn === null) {
        Text(t($r('app.string.at_settings_no_conn')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .padding(20)
          .textAlign(TextAlign.Center)
          .width('100%')
      } else {
        // 档位芯片（固定 6 个显式实例）：选中态 = 父 @State level 经 @Prop 下发 →
        // 点一下即选中（@Component 状态同步单位；不用 ForEach/按值 @Builder，避免不刷新）
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
          SelfcheckLevelChip({
            label: this.levelLabel('l0'), selected: this.level === 'l0', isDark: this.isDark,
            busy: this.running, onPick: (): void => { this.pickLevel('l0'); }
          })
          SelfcheckLevelChip({
            label: this.levelLabel('l1'), selected: this.level === 'l1', isDark: this.isDark,
            busy: this.running, onPick: (): void => { this.pickLevel('l1'); }
          })
          SelfcheckLevelChip({
            label: this.levelLabel('l2'), selected: this.level === 'l2', isDark: this.isDark,
            busy: this.running, onPick: (): void => { this.pickLevel('l2'); }
          })
          SelfcheckLevelChip({
            label: this.levelLabel('l3'), selected: this.level === 'l3', isDark: this.isDark,
            busy: this.running, onPick: (): void => { this.pickLevel('l3'); }
          })
          SelfcheckLevelChip({
            label: this.levelLabel('l4'), selected: this.level === 'l4', isDark: this.isDark,
            busy: this.running, onPick: (): void => { this.pickLevel('l4'); }
          })
          SelfcheckLevelChip({
            label: this.levelLabel('all'), selected: this.level === 'all', isDark: this.isDark,
            busy: this.running, onPick: (): void => { this.pickLevel('all'); }
          })
        }
        .width('100%')
        .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })

        Text(t($r('app.string.at_selfcheck_hint')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
          .margin({ top: 10 })
          .wordBreak(WordBreak.BREAK_ALL)

        // 运行：长条按钮统一组件（自检对话框属弹窗类 → 挂沉浸光感材质；42/10/内边距 12）
        LongActionButton({
          label: t($r('app.string.at_selfcheck_run')),
          busyLabel: t($r('app.string.at_selfcheck_running')),
          busy: this.running,
          isDark: this.isDark,
          inDialog: true,
          marginTop: 14,
          marginBottom: 12,
          onTap: (): void => {
            this.doRun();
          }
        })

        if (!this.matrixConfigured) {
          Text(t($r('app.string.at_selfcheck_no_matrix')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_warning'))
            .width('100%')
            .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
            .margin({ top: 10 })
            .wordBreak(WordBreak.BREAK_ALL)
        }
        if (this.runErr.length > 0) {
          Text(this.runErr)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .width('100%')
            .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
            .margin({ top: 10 })
            .wordBreak(WordBreak.BREAK_ALL)
        }

        // 结果
        if (this.result === null) {
          Text(t($r('app.string.at_selfcheck_no_result')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
            .margin({ top: 16 })
        } else {
          this.resultView(this.result)
        }

        // 尾部档位说明（插件 SelfCheckTab footer 逐字口径，恒显）
        Text(t($r('app.string.at_selfcheck_level_desc')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
          .margin({ top: 16 })
          .wordBreak(WordBreak.BREAK_ALL)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}

// 档位芯片（六档）：Toggle(ToggleType.Button) 只作沉浸材质外壳（官方：内容区只有 Toggle
// 外壳能让沉浸材质真生效；同 SegmentedControl 的模式）；选中态由父 @State level 经
// @Prop selected 下发（@Prop 单向同步 → 父状态变化即刷新，点一下即选中）。
// 点按走内层 Row 的 onClick（外层 Toggle 的 isOn 固定 false、selectedColor 透明：
// 选中视觉只由 selected 表达，不依赖 Toggle 自身开关态，避免第一次点按后状态/视觉不同步）。
//
// 字不居中根因（查 OpenHarmony ace_engine 源码确认）：ToggleButtonPattern 继承
// ButtonPattern，初始化时会把「直接子节点是 Text」当作按钮 label 处理——给该 Text 注入
// 主题 textMargin（左右各一段）并把 textOverflow 改成 MARQUEE（textTheme.isTextFadeOut 默认开），
// 还按按钮 label 规则覆写字号/颜色；此时 Text 自带 width('100%')/textAlign(Center) 会被
// marquee/边距语义覆盖 → 字偏向一侧。修法同 SegmentedControl：Toggle 的直接子节点改容器
// Row（ToggleButtonPattern 只在直接子节点是 Text 时介入，容器子节点不触发），由 Row 自己
// 做双轴居中（justifyContent/alignItems Center），字号/颜色仍由内层 Text 自持。
@Component
export struct SelfcheckLevelChip {
  @Prop label: string = '';
  @Prop selected: boolean = false;
  @Prop isDark: boolean = false;
  @Prop busy: boolean = false;
  onPick: () => void = (): void => {};

  build() {
    Toggle({ type: ToggleType.Button, isOn: false }) {
      Row() {
        Text(this.label)
          .fontSize(UiTokens.fsBody)
          .fontColor(this.selected ? Color.White : $r('app.color.text_primary_strong'))
          .maxLines(1)
          .textAlign(TextAlign.Center)
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        if (!this.busy) {
          this.onPick();
        }
      })
    }
    .width(56)
    .height(36)
    .padding(0)
    .borderRadius(10)
    .systemMaterial(new uiMaterial.ImmersiveMaterial({ style: uiMaterial.ImmersiveStyle.THIN, interactive: true }))
    .backgroundColor(this.selected ? accentColor(this.isDark) : $r('app.color.card_bg'))
    .selectedColor(Color.Transparent)
    .enabled(!this.busy)
  }
}
