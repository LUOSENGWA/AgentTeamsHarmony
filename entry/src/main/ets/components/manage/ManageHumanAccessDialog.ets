/*
 * 访问与权限大弹窗（三字段一次保存，插件 crdmanage/HumanAccessModal 1:1）：
 * 权限档位 chips（仅 L1/L2；历史 L3 已下线，归一为 L2）+
 * 可访问团队 chips + 可访问独立 Worker chips。
 * 数据/写路径全部走 crdCore：
 *   - 取数：fetchCrdList('teams'/'workers') → teamNamesOf +
 *     computeStandaloneWorkers（独立 Worker = 全部 − 任意团队成员，插件
 *     standalone.ts 单一实现移植）；
 *   - 保存：updateHumanAccess（PUT /humans/{name} 三字段，merge 语义，
 *     团队/Worker 数组整表替换）；
 *   - 404/405（旧 Controller 无 PUT /humans）→ 回落 buildHumanMergePatchCmd
 *     单人命令 + 复制（与 TeamAccessPage 同口径）；
 *   - 其余失败 → 保存失败: {detail||HTTP st||网络错误}（detail 提取 = 插件
 *     httpErrorDetail 锚定正则，不匹配回落完整 message）；
 *   - 成功 → 内联绿「已保存」+ onSaved，弹窗保持打开（插件 saveMsg 语义，
 *     无 dirty 门控、不 toast、不自动关窗）。
 * 移动端形态差异（文档化）：Select→chips 点选、WeChat 式 Tag+Select 逐个
 * 添加 → 候选 chip 网格点选。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { t, tf } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { strOf } from '../../services/JsonUtil';
import { HumanInfo } from '../../services/team/teamTypes';
import { httpStatusOf } from '../../services/team/teamFetch';
import {
  CrdListResult,
  fetchCrdList,
  teamNamesOf,
  HumanAccessDraft,
  updateHumanAccess,
  buildHumanMergePatchCmd,
  computeStandaloneWorkers
} from '../../services/crd/crdCore';
import { DialogFrame } from '../DialogFrame';
import { hostContext } from '../../services/HostContext';
import { showToast } from '../PromptUtil';
import { normalizeRoleLevel } from '../../services/RoleLevel';

// 团队/Worker 候选 chip 的 @Builder 参数袋：单参数 + 调用点直接对象字面量
// = 按引用传递（官方《@Builder装饰器》参数传递规则；按值传状态不随选中态刷新）。
class NameChipParam {
  name: string = '';
  selected: boolean = false;
  onPick: () => void = (): void => {};
}

@Component
export struct ManageHumanAccessDialog {
  conn: AtConnection | null = null;
  // 目标人员（行来源 admin.humans；null = 宿主未选中，仅渲染加载空态）
  human: HumanInfo | null = null;
  onClose: () => void = (): void => {};
  // 保存成功后的页面级静默重取
  onSaved: () => void = (): void => {};

  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State loading: boolean = true;
  @State saving: boolean = false;
  // 权限档位（初始化：行带 permissionLevel 用行值，否则 2——插件 toDraft 同款；
  // 产品仅 L1/L2：历史 3 归一为 2）
  @State level: number = 2;
  // 候选（取数结果）
  @State teams: string[] = [];
  @State standalone: string[] = [];
  // 覆盖层（选中项；插件无 dirty 门控，保存按钮常可点）
  @State overlayTeams: string[] = [];
  @State overlayWorkers: string[] = [];
  @State failText: string = '';
  // 插件 saveMsg.kind==='ok'：成功内联绿「已保存」，弹窗保持打开
  @State okText: string = '';
  @State fallbackCmd: string = '';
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
    void this.load();
  }

  aboutToDisappear(): void {
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.loading = false;
      return;
    }
    try {
      const pair: CrdListResult[] = await Promise.all([
        fetchCrdList(c, 'teams'),
        fetchCrdList(c, 'workers')
      ]);
      this.teams = teamNamesOf(pair[0]);
      const teamRaws: Record<string, Object>[] = [];
      for (const it of pair[0].items) {
        if (it.raw !== null) {
          teamRaws.push(it.raw);
        }
      }
      const workerNames: string[] = [];
      for (const it of pair[1].items) {
        const r: Record<string, Object> | null = it.raw;
        const n: string = r === null ? it.name : strOf(r, 'name', '');
        if (n.length > 0 && workerNames.indexOf(n) < 0) {
          workerNames.push(n);
        }
      }
      this.standalone = computeStandaloneWorkers(teamRaws, workerNames);
    } catch (e) {
      this.teams = [];
      this.standalone = [];
    }
    const h: HumanInfo | null = this.human;
    // 插件 toDraft：permissionLevel ?? 2 / accessibleTeams ?? [] /
    // accessibleWorkers ?? []（行带 hasPermissionLevel 才用行值）。
    // 产品仅 L1/L2：历史 L3（=3）已下线，读入即归一为 L2，
    // 弹窗只有 L1/L2 两档；编辑历史 L3 人员并保存会按 L2 写回（不再产生 L3 档）。
    const rawLevel: number = h !== null && h.hasPermissionLevel ? h.permissionLevel : 2;
    this.level = normalizeRoleLevel(rawLevel) === 1 ? 1 : 2;
    this.overlayTeams = h === null ? [] : h.accessibleTeams.slice();
    this.overlayWorkers = h === null ? [] : h.accessibleWorkers.slice();
    this.failText = '';
    this.okText = '';
    this.loading = false;
  }

  private currentDraft(): HumanAccessDraft {
    const d: HumanAccessDraft = new HumanAccessDraft();
    d.permissionLevel = this.level;
    d.accessibleTeams = this.overlayTeams.slice();
    d.accessibleWorkers = this.overlayWorkers.slice();
    return d;
  }

  // 插件 shared.ts httpErrorDetail 1:1：锚定 '^HTTP \d{3}: ' 取 detail 段；
  // 不匹配回落完整 message（上层再以 '' 判空 → HTTP st / 网络错误 兜底）
  private errDetailOf(err: Error): string {
    const m: RegExpExecArray | null = /^HTTP \d{3}: ([\s\S]*)$/.exec(err.message);
    return m !== null ? m[1] : err.message;
  }

  private toggle(list: string[], name: string): string[] {
    const next: string[] = list.slice();
    const i: number = next.indexOf(name);
    if (i >= 0) {
      next.splice(i, 1);
    } else {
      next.push(name);
    }
    return next;
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private generateCmd(): void {
    const h: HumanInfo | null = this.human;
    if (h === null || this.fallbackCmd.length > 0) {
      return;
    }
    this.fallbackCmd = buildHumanMergePatchCmd(h.name, this.currentDraft());
  }

  private async doSave(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const h: HumanInfo | null = this.human;
    // 插件 doSave 无 dirty 门控（loading 守卫为 App 侧基线未就绪前的必要保护）
    if (c === null || h === null || this.saving || this.loading) {
      return;
    }
    this.saving = true;
    this.failText = '';
    this.okText = '';
    try {
      const d: HumanAccessDraft = this.currentDraft();
      await updateHumanAccess(c, h.name, d);
      // 插件 1:1：内联绿「已保存」+ onSaved，弹窗保持打开（不 toast、不关窗）
      this.okText = t($r('app.string.common_saved'));
      this.onSaved();
    } catch (e) {
      const err: Error = e instanceof Error ? e : new Error(String(e));
      const st: number = httpStatusOf(err);
      if (st === 404 || st === 405) {
        // 端点不支持 → 降级单人命令（当前草稿全字段）
        this.fallbackCmd = buildHumanMergePatchCmd(h.name, this.currentDraft());
        this.failText = t($r('app.string.at_people_access_unsupported'));
      } else {
        const detail: string = this.errDetailOf(err);
        const tail: string = detail.length > 0
          ? detail
          : (st > 0 ? `HTTP ${st}` : t($r('app.string.at_mana_net_err')));
        this.failText = `${t($r('app.string.at_people_save_failed'))}: ${tail}`;
      }
    } finally {
      this.saving = false;
    }
  }

  private async copyCmd(): Promise<void> {
    if (this.fallbackCmd.length === 0) {
      return;
    }
    try {
      const unit: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.fallbackCmd);
      pasteboard.getSystemPasteboard().setData(unit);
      this.toast(t($r('app.string.at_manage_copied')));
    } catch (e) {
      this.toast(t($r('app.string.at_manage_copy_fail')));
    }
  }

  private levelHelpKey(): Resource {
    if (this.level === 1) {
      return $r('app.string.at_people_level_help_1');
    }
    return $r('app.string.at_people_level_help_2');
  }

  @Builder
  levelChip(lv: number, key: Resource) {
    Text(t(key))
      .fontSize(UiTokens.fsSecondary)
      .fontColor(this.level === lv ? Color.White : $r('app.color.text_secondary'))
      .backgroundColor(this.level === lv ? accentColor(this.isDark) : $r('app.color.card_bg'))
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .margin({ right: 8 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .onClick((): void => {
        this.level = lv;
      })
  }

  @Builder
  nameChip(p: NameChipParam) {
    Text(p.name)
      .fontSize(UiTokens.fsSecondary)
      .fontColor(p.selected ? Color.White : $r('app.color.text_secondary'))
      .backgroundColor(p.selected ? accentColor(this.isDark) : $r('app.color.card_bg'))
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .margin({ right: 8, bottom: 8 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 200 })
      .onClick(p.onPick)
  }

  @Builder
  sectionLabel(key: Resource) {
    Text(t(key))
      .fontSize(12)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
  }

  @Builder
  contentBuilder() {
    Column({ space: 12 }) {
      Text(t($r('app.string.at_people_access_hint')))
        .fontSize(11)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')

      if (this.loading) {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 24, bottom: 24 })
      } else {
        // 权限档位（插件 Select→chips 形态差异）
        Column({ space: 6 }) {
          Row() {
            Text(t($r('app.string.at_people_level')))
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
              .width(96)
            this.levelChip(1, $r('app.string.at_people_level_l1'))
            this.levelChip(2, $r('app.string.at_people_level_l2'))
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          Text(t(this.levelHelpKey()))
            .fontSize(11)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        // 可访问团队（插件 ChipPicker empty = 「未加入任何团队」，无候选区分）
        Column({ space: 6 }) {
          this.sectionLabel($r('app.string.at_people_teams_label'))
          if (this.teams.length === 0) {
            Text(t($r('app.string.at_people_teams_unselected')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
          } else {
            if (this.overlayTeams.length === 0) {
              Text(t($r('app.string.at_people_teams_unselected')))
                .fontSize(11)
                .fontColor($r('app.color.text_tertiary'))
            }
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start, alignContent: FlexAlign.Start }) {
              ForEach(this.teams, (team: string) => {
                this.nameChip({
                  name: team,
                  selected: this.overlayTeams.indexOf(team) >= 0,
                  onPick: (): void => {
                    this.overlayTeams = this.toggle(this.overlayTeams, team);
                  }
                })
                // key 含选中位：选中态变化 → key 变化 → 该项重建并重算 builder 参数
                // （ForEach key 不变时对应项不更新）。
              }, (team: string) => `ac:t:${team}:${this.overlayTeams.indexOf(team) >= 0 ? 1 : 0}`)
            }
            .width('100%')
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        // 可访问 Worker（独立 Worker 候选；插件 standalone 计算）
        Column({ space: 6 }) {
          this.sectionLabel($r('app.string.at_people_workers_label'))
          if (this.standalone.length === 0) {
            Text(t($r('app.string.at_people_no_standalone')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_tertiary'))
          } else {
            if (this.overlayWorkers.length === 0) {
              Text(t($r('app.string.at_people_workers_unselected')))
                .fontSize(11)
                .fontColor($r('app.color.text_tertiary'))
            }
            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start, alignContent: FlexAlign.Start }) {
              ForEach(this.standalone, (w: string) => {
                this.nameChip({
                  name: w,
                  selected: this.overlayWorkers.indexOf(w) >= 0,
                  onPick: (): void => {
                    this.overlayWorkers = this.toggle(this.overlayWorkers, w);
                  }
                })
              }, (w: string) => `ac:w:${w}:${this.overlayWorkers.indexOf(w) >= 0 ? 1 : 0}`)
            }
            .width('100%')
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }

      // 插件 saveMsg：成功内联绿（#389e0d 语义 = status_success）/ 失败红
      if (this.okText.length > 0) {
        Text(this.okText)
          .fontSize(12)
          .fontColor($r('app.color.status_success'))
          .width('100%')
      }
      if (this.failText.length > 0) {
        Text(this.failText)
          .fontSize(12)
          .fontColor($r('app.color.status_error'))
          .width('100%')
      }
      if (this.fallbackCmd.length > 0) {
        Column({ space: 6 }) {
          Text(t($r('app.string.at_people_cmd_hint')))
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
          Text(this.fallbackCmd)
            .fontSize(11)
            .fontColor($r('app.color.text_primary_strong'))
            .fontFamily('monospace')
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(8)
            .padding(10)
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
          Text(t($r('app.string.at_people_copy_cmd')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor(accentColor(this.isDark))
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .borderRadius(8)
            .backgroundColor($r('app.color.card_bg'))
            .onClick((): void => {
              void this.copyCmd();
            })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  actionsBuilder() {
    Row() {
      Row() {
        Text(t($r('app.string.at_team_acc_generate')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
      }
      .height(44)
      .padding({ left: 14, right: 14 })
      .borderRadius(22)
      .backgroundColor($r('app.color.card_bg'))
      .justifyContent(FlexAlign.Center)
      .opacity(this.fallbackCmd.length > 0 || this.loading ? 0.5 : 1)
      .onClick((): void => {
        this.generateCmd();
      })
      .margin({ right: 10 })
      Row() {
        Text(t($r('app.string.common_close')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
      }
      .height(44)
      .padding({ left: 16, right: 16 })
      .borderRadius(22)
      .backgroundColor($r('app.color.card_bg'))
      .justifyContent(FlexAlign.Center)
      .onClick((): void => {
        this.onClose();
      })
      .margin({ right: 10 })
      // 插件保存按钮仅 loading 态（saving）；App 另保留 loading（基线未就绪）守卫
      Row() {
        Text(this.saving ? t($r('app.string.at_manage_saving')) : t($r('app.string.common_save')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(Color.White)
      }
      .layoutWeight(1)
      .height(44)
      .borderRadius(22)
      .backgroundColor(accentColor(this.isDark))
      .opacity(!this.saving && !this.loading ? 1 : 0.5)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => {
        void this.doSave();
      })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  build() {
    DialogFrame({
      // 插件 1:1：title = 「访问与权限 · {name}」（用 name 不用 displayName）
      title: this.human !== null
        ? tf($r('app.string.at_people_access_title_fmt'), this.human.name)
        : '',
      onClose: (): void => { this.onClose(); },
      content: (): void => {
        this.contentBuilder()
      },
      actions: (): void => {
        this.actionsBuilder()
      }
    })
  }
}
