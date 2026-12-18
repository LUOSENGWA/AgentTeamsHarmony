/*
 * EnvRuntimeSection.ets —— ② 运行时环境区（runtime-env 只读；自
 * components/WorkerEnvPanel.ets 行为保持拆出）。
 *
 * Web 1:1：Divider + 流式超时快捷编辑（门内）+ 折叠头行（▾/▸ + 标题 +
 * count + 点击展开/收起）+ 展开体（desc + 过滤行（过滤输入/分组 Select/
 * 刷新/显示明文）+ 错误条 + 加载行 + 列表 max320 滚动）。
 *
 * 状态同步模型（段组件同款）：过滤/展开/加载态全部 @Prop 自面板壳
 * 上提；交互经回调回壳（onToggleRte/onQuery/onGroupSelect/onReveal/
 * onRefresh/onEnvChanged）；分组选项与过滤逻辑走 services/worker-env/
 * envCore 纯函数（rteGroupLabel/rteFilteredOf）。
 */
import { LengthMetrics } from '@kit.ArkUI';
import { t } from '../../services/I18n';
import { RuntimeEnvEntry } from '../../services/LlmTuning';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { runtimeGated } from '../team/TeamHelpers';
import {
  RTE_GROUP_ORDER, rteGroupLabel, rteFilteredOf
} from '../../services/worker-env/envCore';
import { StreamTimeoutQuickEdit } from './StreamTimeoutQuickEdit';
import { EnvZoneDivider } from './EnvStrips';

@Component
export struct EnvRuntimeSection {
  aboutToAppear(): void {}

  @Prop workerName: string = '';
  // L1 账号（controller token）→ 流式快捷编辑可保存（组件内 l1 兜底层）
  @Prop l1: boolean = false;
  // Worker runtime：流式快捷编辑门（runtimeGated 同义 Web isQwenpawOnlyDisabled）
  @Prop runtime: string = '';
  @Prop rteOpen: boolean = false;
  @Prop rteEnv: RuntimeEnvEntry[] = [];
  @Prop rteLoaded: boolean = false;
  @Prop rteLoading: boolean = false;
  @Prop rteError: string = '';
  @Prop rteQuery: string = '';
  @Prop rteGroup: string = 'all';   // 'all' | 'qwenpaw' | 'platform' | 'other'
  @Prop rteReveal: boolean = false;
  @Prop hasSensitive: boolean = false;
  @Prop isDark: boolean = false;

  onToggleRte: () => void = (): void => {};
  onQuery: (v: string) => void = (v: string): void => {};
  onGroupSelect: (index: number) => void = (index: number): void => {};
  onReveal: (v: boolean) => void = (v: boolean): void => {};
  onRefresh: () => void = (): void => {};
  onEnvChanged: () => void = (): void => {};

  // Web options label 1:1（envCore rteGroupLabel）
  private groupOptions(): SelectOption[] {
    const out: SelectOption[] = [];
    for (const g of RTE_GROUP_ORDER) {
      out.push({ value: rteGroupLabel(g) });
    }
    return out;
  }

  private groupIndex(): number {
    const i: number = RTE_GROUP_ORDER.indexOf(this.rteGroup);
    return i >= 0 ? i : 0;
  }

  // Web 过滤 1:1：group 精确 + key 大小写不敏感子串（envCore 纯函数）
  private filtered(): RuntimeEnvEntry[] {
    return rteFilteredOf(this.rteQuery, this.rteGroup, this.rteEnv);
  }

  build() {
    Column({ space: 6 }) {
      EnvZoneDivider({ title: t($r('app.string.at_env_rte_title')) })
      // 流式超时快捷编辑（Web `!isQwenpawOnlyDisabled(runtime)` 门 1:1；
      // 组件内 l1 + HOT_FIELDS 兜底不渲染）
      if (!runtimeGated(this.runtime)) {
        StreamTimeoutQuickEdit({
          workerName: this.workerName,
          l1: this.l1,
          onChanged: (): void => {
            this.onEnvChanged();
          }
        })
      }
      // 区头（点击展开/收起；Web 同行：▸/▾ + 标题 + count + 提示）
      Row({ space: 6 }) {
        Text(this.rteOpen ? '▾' : '▸')
          .fontSize(10)
          .fontColor($r('app.color.text_tertiary'))
        Text(t($r('app.string.at_env_rte_head')))
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.rteLoaded) {
          Text(`${this.rteEnv.length}`)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .padding({ left: 6, right: 6, top: 1, bottom: 1 })
            .borderRadius(4)
            .border({ width: 1, color: $r('app.color.line') })
        }
        Text(t($r('app.string.at_env_rte_toggle')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .onClick((): void => {
        this.onToggleRte();
      })
      if (this.rteOpen) {
        Column({ space: 6 }) {
          Text(t($r('app.string.at_env_rte_desc')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
          // 过滤行（Web 1:1：过滤输入 + 分组 Select + 刷新 + 显示明文）
          Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
            TextInput({ text: this.rteQuery, placeholder: t($r('app.string.at_env_rte_filter_ph')) })
              .fontFamily('HarmonyOS Sans Mono')
              .fontSize(UiTokens.fsCaption)
              .placeholderFont({ size: UiTokens.fsCaption })
              .height(40)
              .width(190)
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .backgroundColor($r('app.color.card_bg'))
              .borderRadius(6)
              .border({ width: 1, color: $r('app.color.line') })
              .fontColor($r('app.color.text_primary_strong'))
              .onChange((v: string): void => {
                this.onQuery(v);
              })
            Select(this.groupOptions())
              .value(rteGroupLabel(this.rteGroup))
              .selected(this.groupIndex())
              .onSelect((index: number): void => {
                this.onGroupSelect(index);
              })
              .width(130)
            Button(t($r('app.string.common_refresh')))
              .fontSize(UiTokens.fsChip)
              .height(28)
              .padding({ left: 10, right: 10 })
              .borderRadius(14)
              .fontColor($r('app.color.text_secondary'))
              .backgroundColor($r('app.color.card_bg'))
              .border({ width: 1, color: $r('app.color.line') })
              .stateEffect(false)
              .enabled(!this.rteLoading)
              .onClick((): void => {
                // Web 刷新按钮 loadRte(rteReveal) 默认 fresh 空（不绕缓存）1:1
                this.onRefresh();
              })
            if (this.hasSensitive) {
              Row({ space: 4 }) {
                Checkbox()
                  .select(this.rteReveal)
                  .selectedColor(accentColor(this.isDark))
                  .onChange((value: boolean): void => {
                    this.onReveal(value);
                  })
                Text(t($r('app.string.at_env_rte_reveal')))
                  .fontSize(UiTokens.fsCaption)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(VerticalAlign.Center)
            }
          }
          .width('100%')
          if (this.rteError.length > 0) {
            Text(this.rteError)
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.status_error'))
              .width('100%')
              .padding({ left: 8, right: 8, top: 6, bottom: 6 })
              .borderRadius(6)
              .backgroundColor($r('app.color.danger_bg'))
          }
          // Web `rteLoading && !rte` → Skeleton 4 行；App 用诚实加载行
          // 替代（无骨架伪元素，避免「竖长空白矩形」观感）
          if (this.rteLoading && !this.rteLoaded) {
            Text(t($r('app.string.common_loading')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
          } else if (this.rteLoaded && !this.rteLoading) {
            if (this.filtered().length === 0) {
              Text(t($r('app.string.at_env_rte_no_match')))
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .padding(6)
            } else {
              List({ space: 3 }) {
                ForEach(this.filtered(), (e: RuntimeEnvEntry) => {
                  ListItem() {
                    this.rteRow(e)
                  }
                }, (e: RuntimeEnvEntry) => `wrte:${e.key}`)
              }
              .width('100%')
              .constraintSize({ maxHeight: 320 })
              .padding(6)
              .borderRadius(6)
              .border({ width: 1, color: $r('app.color.line') })
            }
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // 运行时环境单行（Web 同形：key monospace 600 max45% 省略 + = + value
  // flex1 省略；masked → 红字（App 硬掩码 ••••，比 Web 服务端掩码串更严）；
  // 空值 → 占位）
  @Builder
  rteRow(e: RuntimeEnvEntry) {
    Row({ space: 6 }) {
      Text(e.key)
        .fontFamily('HarmonyOS Sans Mono')
        .fontSize(UiTokens.fsChip)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .constraintSize({ maxWidth: '45%' })
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text('=')
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
      Text(e.masked ? '••••' : (e.value.length > 0 ? e.value : t($r('app.string.at_env_empty_value'))))
        .fontFamily('HarmonyOS Sans Mono')
        .fontSize(UiTokens.fsChip)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .fontColor(e.masked ? $r('app.color.status_error')
          : (e.value.length > 0 ? $r('app.color.text_primary_strong') : $r('app.color.text_tertiary')))
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }
}
