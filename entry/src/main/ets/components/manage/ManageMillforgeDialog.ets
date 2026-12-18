/*
 * 千锻大弹窗（插件 MillforgeModal 960 四 tab 的 App 落地）：
 *   - 团队选择 chips（默认 = 当前选中团队）；
 *   - 注入 tab：内嵌现有 MillforgeInjectTab（roster 选人 + SOUL 注入 + 技能包，
 *     组件自持取数，路由页 MillforgePage 不可改白名单 → 直接复用其注入 tab 组件）；
 *   - 模块更新 / 注入历史：deep-link 现有 'millforge' 路由（全功能页，行为不变）。
 * 弹窗尺寸按形态走宿主管理弹窗的 ComponentContent 内容根节点（2in1 = 960vp 与插件同款）。
 */
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { TeamInfo } from '../../services/team/teamTypes';
import { MillforgeInjectTab } from '../millforge/MillforgeInjectTab';
import { ManageEntryRow } from './ManageRowCards';
import { DialogFrame } from '../DialogFrame';
import { hostContext } from '../../services/HostContext';
import { pushRoute } from '../../services/NavPush';
import { common, ConfigurationConstant } from '@kit.AbilityKit';

@Component
export struct ManageMillforgeDialog {
  conn: AtConnection | null = null;
  // 团队候选（admin.teams；空 = 无团队，仅渲染空态）
  teams: TeamInfo[] = [];
  // 默认选中团队（宿主当前选中行；不在候选中时回落首个）
  initialTeam: string = '';
  stack: NavPathStack | null = null;
  onClose: () => void = (): void => {};

  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State selTeam: string = '';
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
    this.selTeam = this.initialTeam;
    if (this.teams.length > 0) {
      let found: boolean = false;
      for (const tm of this.teams) {
        if (tm.name === this.selTeam) {
          found = true;
          break;
        }
      }
      if (!found) {
        this.selTeam = this.teams[0].name;
      }
    }
  }

  aboutToDisappear(): void {
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private openMillforgePage(): void {
    const st: NavPathStack | null = this.stack;
    if (st === null) {
      return;
    }
    const p: Record<string, Object> = {};
    p['stack'] = st;
    p['team'] = this.selTeam;
    this.onClose();
    pushRoute(st, 'millforge', p);
  }

  @Builder
  teamChip(tm: TeamInfo) {
    Text(tm.teamName.length > 0 ? tm.teamName : tm.name)
      .fontSize(UiTokens.fsSecondary)
      .fontColor(this.selTeam === tm.name ? Color.White : $r('app.color.text_secondary'))
      .backgroundColor(this.selTeam === tm.name ? accentColor(this.isDark) : $r('app.color.card_bg'))
      .borderRadius(UiTokens.chipRadius)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .margin({ right: 8, bottom: 8 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .constraintSize({ maxWidth: 200 })
      .onClick((): void => {
        this.selTeam = tm.name;
      })
  }

  build() {
    DialogFrame({
      title: t($r('app.string.at_manage_millforge_title')),
      onClose: (): void => { this.onClose(); },
      content: (): void => {
        this.contentBuilder()
      }
    })
  }

  @Builder
  contentBuilder() {
    Column({ space: 12 }) {
      if (this.teams.length === 0) {
        Text(t($r('app.string.at_manage_no_teams')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 24, bottom: 24 })
      } else {
        // 团队选择
        Column({ space: 6 }) {
          Text(t($r('app.string.at_manage_millforge_team')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
          Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start, alignContent: FlexAlign.Start }) {
            ForEach(this.teams, (tm: TeamInfo) => {
              this.teamChip(tm)
            }, (tm: TeamInfo) => `mf:${tm.name}`)
          }
          .width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        // 注入 tab（组件自持 roster / SOUL / 技能包取数）
        MillforgeInjectTab({ team: this.selTeam, conn: this.conn })

        // 模块更新 / 注入历史 → 现有千锻页（全功能）
        ManageEntryRow({
          icon: $r('app.media.millforge_logo'),
          brandIcon: true,
          title: t($r('app.string.at_manage_millforge_full')),
          sub: t($r('app.string.at_manage_millforge_full_sub')),
          isDark: this.isDark,
          onTap: (): void => {
            this.openMillforgePage();
          }
        })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
