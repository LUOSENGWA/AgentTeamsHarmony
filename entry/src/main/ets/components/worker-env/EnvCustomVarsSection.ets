/*
 * EnvCustomVarsSection.ets —— ① 自定义变量区（env 整块替换编辑；自
 * components/WorkerEnvPanel.ets 行为保持拆出）。
 *
 * 状态同步模型（受控输入先例）：rows/newKey/newValue/addErr/detailReady/
 * loading 全部 @Prop 自面板壳上提；输入 onChange 经 onNewKey/onNewValue
 * 回调回壳（壳写 @State → 重渲染回流 @Prop，一帧同步）；加行/删行经
 * onAddRow/onRemoveRow 回壳逻辑方法（校验/去重/dirty 语义在壳内不变）。
 * Web 1:1：desc + 行列表/空态 + 加行三件套全 disabled = detailState !== 'ready'。
 */
import { LengthMetrics } from '@kit.ArkUI';
import { t } from '../../services/I18n';
import { EnvRow } from '../../services/AtTeam';
import { UiTokens } from '../../theme/UiTokens';

@Component
export struct EnvCustomVarsSection {
  aboutToAppear(): void {}

  @Prop rows: EnvRow[] = [];
  @Prop newKey: string = '';
  @Prop newValue: string = '';
  @Prop addErr: string = '';
  @Prop detailReady: boolean = false;
  // loadState === 'loading'（空态区「正在读取 Worker 配置…」分支）
  @Prop loading: boolean = false;

  onNewKey: (v: string) => void = (v: string): void => {};
  onNewValue: (v: string) => void = (v: string): void => {};
  onAddRow: () => void = (): void => {};
  onRemoveRow: (i: number) => void = (i: number): void => {};

  build() {
    Column({ space: 6 }) {
      Text(t($r('app.string.at_env_desc_custom')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      if (this.rows.length === 0) {
        Column({ space: 2 }) {
          if (this.loading) {
            // Web `detailState === 'loading' → 正在读取 Worker 配置…」1:1
            Text(t($r('app.string.at_env_detail_loading')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
          } else {
            Text(t($r('app.string.at_env_empty')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_primary_strong'))
            // 实盘勘误提示（Web 同位同文案）：Controller 不回显已保存
            // 自定义变量 → 读到空 ≠ 未配置，正源 = 运行时环境区
            Text(t($r('app.string.at_env_empty_note')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      } else {
        ForEach(this.rows, (r: EnvRow, i: number) => {
          this.envRow(r, i)
        }, (r: EnvRow, i: number) => `wenv:${i}:${r.key}`)
      }
      Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(6) } }) {
        TextInput({ text: this.newKey, placeholder: t($r('app.string.at_env_key_ph')) })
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
          .enabled(this.detailReady)
          .onChange((v: string): void => {
            this.onNewKey(v);
          })
        TextInput({ text: this.newValue, placeholder: t($r('app.string.at_env_value_ph')) })
          .fontFamily('HarmonyOS Sans Mono')
          .fontSize(UiTokens.fsCaption)
          .placeholderFont({ size: UiTokens.fsCaption })
          .height(40)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .layoutWeight(1)
          .constraintSize({ minWidth: 120 })
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .border({ width: 1, color: $r('app.color.line') })
          .fontColor($r('app.color.text_primary_strong'))
          .enabled(this.detailReady)
          .onChange((v: string): void => {
            this.onNewValue(v);
          })
        Button(`＋ ${t($r('app.string.at_env_add'))}`)
          .fontSize(UiTokens.fsChip)
          .height(30)
          .padding({ left: 10, right: 10 })
          .borderRadius(15)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .border({ width: 1, color: $r('app.color.line') })
          .stateEffect(false)
          .enabled(this.detailReady)
          .onClick((): void => {
            this.onAddRow();
          })
      }
      .width('100%')
      if (this.addErr.length > 0) {
        Text(this.addErr)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // 自定义变量单行（Web 同形：key monospace 600 + value monospace 省略 +
  // × 删行 disabled = detailState !== 'ready'；值空显（空值）占位）
  @Builder
  envRow(r: EnvRow, i: number) {
    Row({ space: 6 }) {
      Text(r.key)
        .fontFamily('HarmonyOS Sans Mono')
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(r.value.length > 0 ? r.value : t($r('app.string.at_env_empty_value')))
        .fontFamily('HarmonyOS Sans Mono')
        .fontSize(UiTokens.fsCaption)
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .fontColor(r.value.length > 0 ? $r('app.color.text_secondary') : $r('app.color.text_tertiary'))
      Text('×')
        .fontSize(14)
        .fontColor(this.detailReady ? $r('app.color.status_error') : $r('app.color.text_tertiary'))
        .padding({ left: 4, right: 4 })
        .onClick((): void => {
          if (this.detailReady) {
            this.onRemoveRow(i);
          }
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 8, right: 8, top: 4, bottom: 4 })
    .borderRadius(6)
    .border({ width: 1, color: $r('app.color.line') })
  }
}
