/*
 * 技能页 · 技能详情半模态（对齐 Web SkillCenterModals.tsx · SkillDetailModal）：
 * 纯展示组件——skill / catalog 由壳在开面板时构造期传入（普通字段，二选一）；
 * 字段口径：来源 / 版本 / 运行时（目录）/ 装载渠道（物化）/ 描述 / 使用方（目录）。
 * sheet 开关与竞态门仍由壳持有；sourceChip 复用上传卡导出的独立 @Builder。
 */
import { t, tf } from '../../services/I18n';
import { SkillCatalogItem } from '../../services/AtTeam';
import { WorkerRuntimeSkill } from '../../services/AtSkills';
import { UiTokens } from '../../theme/UiTokens';
import { DialogFrame } from '../DialogFrame';
import { sourceChip } from './SkillsCatalogCard';

@Component
export struct SkillsDetailSheet {
  skill: WorkerRuntimeSkill | null = null;
  catalog: SkillCatalogItem | null = null;

  private sheetTitle(): string {
    if (this.catalog !== null) {
      return this.catalog.name;
    }
    if (this.skill !== null) {
      return this.skill.name;
    }
    return '';
  }

  build() {
    // 纯展示详情（无底部按钮）→ 只传 content，actions 走空 builder
    DialogFrame({
      title: this.sheetTitle(),
      content: (): void => {
        if (this.catalog !== null) {
          this.detailCatalogBody(this.catalog)
        } else if (this.skill !== null) {
          this.detailBody(this.skill)
        }
      }
    })
  }

  @Builder
  descBlock(desc: string) {
    Column() {
      Text(t($r('app.string.at_skill_f_desc')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
        .margin({ bottom: 4 })
      Text(desc.length > 0 ? desc : t($r('app.string.at_skill_f_desc_none')))
        .fontSize(UiTokens.fsSecondary)
        .fontColor(desc.length > 0
          ? $r('app.color.text_primary_strong') : $r('app.color.text_tertiary'))
        .width('100%')
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 10 })
  }

  @Builder
  detailCatalogBody(c: SkillCatalogItem) {
    Column() {
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
        if (c.source.length > 0) {
          sourceChip(c.source)
        }
        if (c.version.length > 0) {
          Text(`${t($r('app.string.at_skill_f_version'))} ${c.version}`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 8 })
        }
        if (c.runtimes.length > 0) {
          Text(`${t($r('app.string.at_skill_f_runtimes'))} ${c.runtimes.join(', ')}`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 8 })
        }
      }
      .width('100%')
      this.descBlock(c.description)
      if (c.agents.length > 0) {
        Column() {
          Text(tf($r('app.string.at_skill_f_agents_n'), c.agents.length))
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            .width('100%')
            .margin({ bottom: 4 })
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(c.agents, (a: string) => {
              Text(a)
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_primary_strong'))
                .backgroundColor($r('app.color.card_bg'))
                .borderRadius(UiTokens.chipRadius)
                .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                .margin({ right: 4, bottom: 4 })
            }, (a: string) => a)
          }
          .width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .margin({ top: 10 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  detailBody(s: WorkerRuntimeSkill) {
    Column() {
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
        if (s.source.length > 0) {
          sourceChip(s.source)
        }
        if (s.versionText.length > 0) {
          Text(`${t($r('app.string.at_skill_f_version'))} ${s.versionText}`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 8 })
        }
        if (s.channels.length > 0) {
          Text(`${t($r('app.string.at_skill_f_channels'))} ${s.channels.join(', ')}`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .margin({ left: 8 })
        }
      }
      .width('100%')
      this.descBlock(s.description)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
