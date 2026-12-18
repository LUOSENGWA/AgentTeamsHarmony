/*
 * 房内搜索子组件（搜索弹窗按业界做法重做的展示层）：
 *   - SearchTabChips：分类 tab（全部 / 消息 / 文件 / 成员）——横滚单行（手机单列，
 *     Scroll 横向 + BarState.Off，不换行）；vertical 变体供平板 / PC 两栏左列纵排；
 *   - SearchFileHitCard：文件命中卡（文件名命中高亮 + 项目 · 指派人副行）；
 *   - SearchMemberHitRow：成员命中行（色圆头像 + 名称命中高亮 + 角色 / 工作名副行）；
 *   - searchSectionTitle：「全部」tab 的分区标题（label + 命中数徽标）。
 * 纯展示：数据 / 动作经 props 传入，状态编排留在宿主（ChatRoomSearchSheet）。
 */
import { t } from '../services/I18n';
import { accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { HlPart, RoomFileHit, fileBaseNameOf, hlPartsOf } from './ChatSearchShared';
import { MemberListItem, avatarInitial, stripColor } from './ChatRoomData';
import { roleLabel } from './ChatMemberPanel';
import { ConfigurationConstant } from '@kit.AbilityKit';

// 单个分类 tab 条目（宿主每帧生成：label 走 i18n，count -1 = 未定不显数字）
export class SearchTabItem {
  key: string = '';
  label: string = '';
  count: number = -1;
}

// 分类 tab 条：horizontal = 横滚单行（手机）；vertical = 纵排列表（两栏左列）
@Component
export struct SearchTabChips {
  tabs: SearchTabItem[] = [];
  active: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  vertical: boolean = false;
  onSelect: (key: string) => void = (key: string): void => {};

  private labelOf(it: SearchTabItem): string {
    return it.count >= 0 ? `${it.label} ${it.count}` : it.label;
  }

  // 触控目标 44vp 口径：chip 自带 30/40 高 + 外层留白合计 ≥44
  @Builder
  chipOf(it: SearchTabItem) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Text(this.labelOf(it))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(this.active === it.key ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.active === it.key ? Color.White : $r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .height(30)
    .padding({ left: 14, right: 14 })
    .borderRadius(15)
    .backgroundColor(this.active === it.key ? accentColor(this.isDark) : $r('app.color.card_bg'))
    .onClick((): void => {
      this.onSelect(it.key);
    })
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    if (this.vertical) {
      Column({ space: 6 }) {
        ForEach(this.tabs, (it: SearchTabItem): void => {
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Row() {
              Text(this.labelOf(it))
                .fontSize(UiTokens.fsSecondary)
                .fontWeight(this.active === it.key ? FontWeight.Medium : FontWeight.Normal)
                .fontColor(this.active === it.key ? Color.White : $r('app.color.text_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .padding({ left: 14, right: 14 })
            .alignItems(VerticalAlign.Center)
          }
          .width('100%')
          .height(40)
          .borderRadius(10)
          .backgroundColor(this.active === it.key ? accentColor(this.isDark) : Color.Transparent)
          .onClick((): void => {
            this.onSelect(it.key);
          })
        }, (it: SearchTabItem): string => it.key)
      }
      .width('100%')
    } else {
      Scroll() {
        Row({ space: 8 }) {
          ForEach(this.tabs, (it: SearchTabItem): void => {
            this.chipOf(it)
          }, (it: SearchTabItem): string => it.key)
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.None)
      .width('100%')
    }
  }
}

// 文件命中卡：文件名（命中高亮）+ 项目 · 指派人副行；卡体点按 = 预览（宿主）
@Component
export struct SearchFileHitCard {
  hit: RoomFileHit = new RoomFileHit();
  query: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  onTap: () => void = (): void => {};

  private metaOf(): string {
    const bits: string[] = [];
    if (this.hit.projectTitle.length > 0) {
      bits.push(this.hit.projectTitle);
    }
    if (this.hit.assignee.length > 0) {
      bits.push(this.hit.assignee);
    }
    return bits.join(' · ');
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Column() {
      Row() {
        Image($r('app.media.file'))
          .width(20)
          .height(20)
          .fillColor($r('app.color.text_tertiary'))
        Text() {
          ForEach(hlPartsOf(fileBaseNameOf(this.hit.path), this.query), (p: HlPart): void => {
            Span(p.s)
              .fontColor(p.hit ? accentColor(this.isDark) : $r('app.color.text_primary_strong'))
              .fontWeight(p.hit ? FontWeight.Bold : FontWeight.Normal)
          }, (p: HlPart): string => `${p.pos}`)
        }
        .fontSize(UiTokens.fsBody)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .wordBreak(WordBreak.BREAK_ALL)
        .margin({ left: 10 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.metaOf().length > 0) {
        Text(this.metaOf())
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 4 })
          .padding({ left: 30 })
          .width('100%')
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor($r('app.color.card_bg'))
    .margin({ top: 8 })
    .onClick((): void => {
      this.onTap();
    })
  }
}

// 成员命中行：色圆头像 + 名称（命中高亮）+ 角色 / 工作名 / 「我」副行；点按 = 成员详情（宿主）
@Component
export struct SearchMemberHitRow {
  item: MemberListItem = new MemberListItem();
  query: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  onTap: () => void = (): void => {};

  private subOf(): string {
    const it: MemberListItem = this.item;
    if (it.isWorker && it.role.length > 0) {
      return roleLabel(it.role);
    }
    if (it.workerName.length > 0) {
      return it.workerName;
    }
    if (it.isSelf) {
      return t($r('app.string.at_me_suffix'));
    }
    return '';
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Row() {
      Stack() {
        Circle()
          .width(34)
          .height(34)
          .fill(stripColor(this.item.mxid))
        Text(avatarInitial(this.item.label.length > 0 ? this.item.label : this.item.mxid))
          .fontSize(13)
          .fontColor(Color.White)
      }
      Column({ space: 2 }) {
        Text() {
          ForEach(hlPartsOf(this.item.label, this.query), (p: HlPart): void => {
            Span(p.s)
              .fontColor(p.hit ? accentColor(this.isDark) : $r('app.color.text_primary_strong'))
              .fontWeight(p.hit ? FontWeight.Bold : FontWeight.Normal)
          }, (p: HlPart): string => `${p.pos}`)
        }
        .fontSize(UiTokens.fsBody)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.subOf().length > 0) {
          Text(this.subOf())
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 12 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .borderRadius(12)
    .backgroundColor($r('app.color.card_bg'))
    .margin({ top: 8 })
    .onClick((): void => {
      this.onTap();
    })
  }
}

// 「全部」tab 分区标题：label + 命中数徽标（count < 0 = 不显数字）
@Builder
export function searchSectionTitle(label: string, count: number) {
  Row() {
    Text(label)
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_primary_strong'))
    if (count >= 0) {
      Text(`${count}`)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
        .borderRadius(8)
        .backgroundColor($r('app.color.card_bg'))
    }
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
  .margin({ top: 14, bottom: 6 })
}
