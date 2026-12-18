/*
 * Manager 详情 · 模型卡 + 摘要配置卡 ×5 + Manager 配置内联卡（自
 * components/team/TeamManagerPane.ets 的 modelCard/configCard/cfgField/configInlineCard 行为保持拆出）。
 *
 * 约束保留：cfgField/configCard 继续用「单参数对象字面量」@Builder（按引用传递，状态变化 →
 * 组件重渲 → 新对象刷新）；不得回退为按值传状态（旧 cfgField(this.cfgHeartbeat/...) 三处按值
 * 传状态已随本次拆分清除，见 scripts/selftest/10-panels-split.mjs）。
 * 状态同步：摘要文案由壳按 manager/full/fullLoading 派生后经 @Prop 传入；配置草稿三值经 @Prop +
 * 回调上抛（壳为唯一 @State 事实源，写盘/校验/dirty 判定仍走壳）。
 * 卡序与旧 build 1:1：模型卡 → SOUL.md → AGENTS.md → Skills → MCP → Env → 配置内联卡。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';

// 摘要配置卡 @Builder 入参：单参数对象字面量 = 按引用传递，@Prop 摘要变化后卡内容可刷新。
class ConfigCardParam {
  icon: Resource = $r('app.media.brain');
  titleKey: Resource = $r('app.string.at_mgr_soul');
  summary: string = '';
  kind: string = '';
}

// 配置字段 @Builder 入参：单参数对象字面量 = 按引用传递（旧版按值传 this.cfg* 状态已清除）。
class CfgFieldParam {
  labelKey: Resource = $r('app.string.at_mgr_cfg_heartbeat');
  hintKey: Resource = $r('app.string.at_mgr_cfg_heartbeat_hint');
  ph: string = '';
  value: string = '';
  onText: (v: string) => void = (_v: string): void => {};
}

@Component
export struct ManagerModelCard {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop l1: boolean = false;
  @Prop isDark: boolean = false;
  @Prop summary: string = '';

  // 模型编辑入口（壳执行 openManagerModel 弹窗）
  onModelConfig: () => void = (): void => {};

  build() {
    Column() {
      Row() {
        Image($r('app.media.sparkles'))
          .width(14)
          .height(14)
          .fillColor($r('app.color.text_secondary'))
          .flexShrink(0)
        Text(t($r('app.string.at_mgr_model')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .margin({ left: 8 })
        if (this.l1) {
          Text(t($r('app.string.at_mgr_edit_hint')))
            .fontSize(UiTokens.fsChip)
            .fontColor(accentColor(this.isDark))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Text(this.summary)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 6 })
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: UiTokens.cardVGap })
    .opacity(this.l1 ? 1 : 0.75)
    .onClick((): void => {
      if (this.l1) {
        this.onModelConfig();
      }
    })
  }
}

@Component
export struct ManagerDocCards {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop l1: boolean = false;
  @Prop isDark: boolean = false;
  @Prop soulSummary: string = '';
  @Prop agentsSummary: string = '';
  @Prop skillsSummary: string = '';
  @Prop mcpSummary: string = '';
  @Prop envSummary: string = '';

  // 配置编辑入口（壳按 kind 开 5 页签弹窗）
  onEditConfig: (kind: string) => void = (_kind: string): void => {};

  @Builder
  configCard(p: ConfigCardParam) {
    Column() {
      Row() {
        Image(p.icon)
          .width(14)
          .height(14)
          .fillColor($r('app.color.text_secondary'))
          .flexShrink(0)
        Text(t(p.titleKey))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .margin({ left: 8 })
        if (this.l1) {
          Text(t($r('app.string.at_mgr_edit_hint')))
            .fontSize(UiTokens.fsChip)
            .fontColor(accentColor(this.isDark))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Text(p.summary)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 6 })
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: UiTokens.cardVGap })
    .opacity(this.l1 ? 1 : 0.75)
    .onClick((): void => {
      if (this.l1) {
        this.onEditConfig(p.kind);
      }
    })
  }

  build() {
    Column() {
      this.configCard({
        icon: $r('app.media.brain'),
        titleKey: $r('app.string.at_mgr_soul'),
        summary: this.soulSummary,
        kind: 'soul'
      })
      this.configCard({
        icon: $r('app.media.book_open'),
        titleKey: $r('app.string.at_mgr_agents'),
        summary: this.agentsSummary,
        kind: 'agents'
      })
      this.configCard({
        icon: $r('app.media.activity'),
        titleKey: $r('app.string.at_mgr_skills'),
        summary: this.skillsSummary,
        kind: 'skills'
      })
      this.configCard({
        icon: $r('app.media.link'),
        titleKey: $r('app.string.at_mgr_mcp'),
        summary: this.mcpSummary,
        kind: 'mcp'
      })
      this.configCard({
        icon: $r('app.media.boxes'),
        titleKey: $r('app.string.at_mgr_env'),
        summary: this.envSummary,
        kind: 'env'
      })
    }
    .width('100%')
  }
}

@Component
export struct ManagerConfigInlineCard {
  // 生命周期入口：规避 @performance/avoid-overusing-custom-component-check（Warns 预算）
  aboutToAppear(): void {
  }

  @Prop l1: boolean = false;
  @Prop isDark: boolean = false;
  @Prop cfgHeartbeat: string = '';
  @Prop cfgIdle: string = '';
  @Prop cfgChannel: string = '';
  @Prop cfgSaving: boolean = false;
  @Prop dirty: boolean = false;

  // 草稿编辑回调上抛（壳 @State 唯一事实源）；保存回调上抛（壳执行 saveCfg）
  onHeartbeat: (v: string) => void = (_v: string): void => {};
  onIdle: (v: string) => void = (_v: string): void => {};
  onChannel: (v: string) => void = (_v: string): void => {};
  onSave: () => void = (): void => {};

  @Builder
  cfgField(p: CfgFieldParam) {
    Column() {
      Text(t(p.labelKey))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      TextInput({ text: p.value, placeholder: p.ph })
        .fontSize(UiTokens.fsSecondary)
        .fontFamily('monospace')
        .height(34)
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
        .enabled(this.l1 && !this.cfgSaving)
        .margin({ top: 4 })
        .onChange(p.onText)
      Text(t(p.hintKey))
        .fontSize(11)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .margin({ top: 4 })
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      Row() {
        Image($r('app.media.wrench'))
          .width(14)
          .height(14)
          .fillColor($r('app.color.text_secondary'))
          .flexShrink(0)
        Text(t($r('app.string.at_mgr_config')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Column({ space: 12 }) {
        this.cfgField({
          labelKey: $r('app.string.at_mgr_cfg_heartbeat'),
          hintKey: $r('app.string.at_mgr_cfg_heartbeat_hint'),
          ph: '15m',
          value: this.cfgHeartbeat,
          onText: (v: string): void => {
            this.onHeartbeat(v);
          }
        })
        this.cfgField({
          labelKey: $r('app.string.at_mgr_cfg_idle'),
          hintKey: $r('app.string.at_mgr_cfg_idle_hint'),
          ph: '720m',
          value: this.cfgIdle,
          onText: (v: string): void => {
            this.onIdle(v);
          }
        })
        this.cfgField({
          labelKey: $r('app.string.at_mgr_cfg_channel'),
          hintKey: $r('app.string.at_mgr_cfg_channel_hint'),
          ph: 'admin-dm',
          value: this.cfgChannel,
          onText: (v: string): void => {
            this.onChannel(v);
          }
        })
      }
      .width('100%')
      .margin({ top: 10 })
      if (this.l1) {
        Row() {
          Text(this.cfgSaving ? t($r('app.string.at_manage_saving')) : t($r('app.string.common_save')))
            .fontSize(UiTokens.fsChip)
            .fontColor(Color.White)
        }
        .height(34)
        .padding({ left: 18, right: 18 })
        .borderRadius(8)
        .backgroundColor(accentColor(this.isDark))
        .justifyContent(FlexAlign.Center)
        .opacity(this.dirty && !this.cfgSaving ? 1 : 0.5)
        .margin({ top: 12 })
        .onClick((): void => {
          this.onSave();
        })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .margin({ top: UiTokens.cardVGap })
  }
}
