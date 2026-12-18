/*
 * ModelCandidateField —— 可搜索的模型候选下拉（对齐插件 ModelPicker / ModelEditModal）。
 *
 * 插件口径（frontend/src/components/ModelPicker.tsx + manage/ModelEditModal.tsx）：
 *   - 点击模型输入框弹出候选列表；候选按 Provider 分组（provider → models），
 *     无归属候选归「在服+在用」组；
 *   - 输入框本身即搜索框（showSearch）：输入关键字过滤候选；
 *   - 当前值高亮（选中行 accent 底色 + ✓）；
 *   - 点选回填模型与 Provider（插件 onChange 在目录模式按 alias 归属回填 provider）；
 *   - 允许清空（输入框尾部 ✕），清空后仍可手动输入自由值。
 *
 * 落点：候选面板是「大弹窗内内联下拉」（不新开窗口/二级弹窗）——本弹窗本身由
 * DialogFrame + openCustomDialog 承载，内联面板不依赖 bindSheet/bindPopup，
 * 避免本机 NavDestination 子树半模态失效问题。面板挂 THIN 沉浸材质。
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentBgColor, accentColor } from '../../theme/Accent';
import { immersivePanel } from '../../theme/Immersive';
import { t } from '../../services/I18n';

// 候选组：provider 为空 = 「在服+在用」（SGLang 在服 / 已用模型 / 无 provider 归属的 alias）
export class ModelCandidateGroup {
  provider: string = '';
  label: string = '';
  models: string[] = [];
}

// 面板行（组头 / 模型）：扁平化后单层 ForEach，每项只有一个根组件（组头与模型混排）
class CandidateRow {
  kind: string = 'model'; // 'group' | 'model'
  label: string = '';
  model: string = '';
  provider: string = '';
}

@Component
export struct ModelCandidateField {
  label: string = '';
  placeholder: string = '';
  @Prop value: string = '';
  @Prop isDark: boolean = false;
  @Prop disabled: boolean = false;
  @Prop loading: boolean = false;
  // 候选组由宿主每次渲染重建（provider 分组随 gateway 加载结果变化）→ @Prop 单向同步
  @Prop groups: ModelCandidateGroup[] = [];
  onInput: (v: string) => void = (v: string): void => {
    void v;
  };
  onPick: (model: string, provider: string) => void = (model: string, provider: string): void => {
    void model;
    void provider;
  };
  onClear: () => void = (): void => {
  };

  @State open: boolean = false;
  @State query: string = '';

  // 过滤：空关键字 = 全量；否则按模型名（大小写不敏感）或组名匹配，组内为空则整组隐藏
  private filteredGroups(): ModelCandidateGroup[] {
    const q: string = this.query.trim().toLowerCase();
    const out: ModelCandidateGroup[] = [];
    for (const g of this.groups) {
      const labelHit: boolean = q.length > 0 && g.label.toLowerCase().indexOf(q) >= 0;
      const models: string[] = [];
      for (const m of g.models) {
        if (q.length === 0 || labelHit || m.toLowerCase().indexOf(q) >= 0) {
          models.push(m);
        }
      }
      if (models.length > 0) {
        const n: ModelCandidateGroup = new ModelCandidateGroup();
        n.provider = g.provider;
        n.label = g.label;
        n.models = models;
        out.push(n);
      }
    }
    return out;
  }

  private candidateCount(): number {
    let n: number = 0;
    for (const g of this.filteredGroups()) {
      n += g.models.length;
    }
    return n;
  }

  // 组头/模型混排为单一列表：ForEach 每项一个根组件（嵌套 ForEach 双根在部分版本会错位）
  private filteredRows(): CandidateRow[] {
    const rows: CandidateRow[] = [];
    for (const g of this.filteredGroups()) {
      const head: CandidateRow = new CandidateRow();
      head.kind = 'group';
      head.label = g.label;
      rows.push(head);
      for (const m of g.models) {
        const row: CandidateRow = new CandidateRow();
        row.kind = 'model';
        row.model = m;
        row.provider = g.provider;
        rows.push(row);
      }
    }
    return rows;
  }

  // 面板高度：组头 26 + 行 34，钳在 260vp 内（超出在面板内滚动，外层弹窗内容不动）
  private panelHeight(): number {
    const groups: ModelCandidateGroup[] = this.filteredGroups();
    let h: number = 8;
    for (const g of groups) {
      h += 26 + g.models.length * 34;
    }
    return Math.min(260, Math.max(56, h));
  }

  private openPanel(): void {
    if (this.disabled) {
      return;
    }
    if (!this.open) {
      this.query = '';
    }
    this.open = true;
  }

  @Builder
  candidateRow(model: string, provider: string) {
    Row({ space: 8 }) {
      Text(model)
        .fontSize(UiTokens.fsSecondary)
        .fontColor(model === this.value
          ? accentColor(this.isDark) : $r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      if (model === this.value) {
        Text('✓')
          .fontSize(UiTokens.fsSecondary)
          .fontColor(accentColor(this.isDark))
      }
    }
    .width('100%')
    .height(34)
    .padding({ left: 8, right: 8 })
    .borderRadius(8)
    .backgroundColor(model === this.value
      ? accentBgColor(this.isDark) : Color.Transparent)
    .onClick((): void => {
      this.onPick(model, provider);
      this.open = false;
      this.query = '';
    })
  }

  build() {
    Column({ space: 6 }) {
      if (this.label.length > 0) {
        Text(this.label)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }
      Row({ space: 4 }) {
        TextInput({ text: this.value, placeholder: this.placeholder })
          .layoutWeight(1)
          .height(50)
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
          .backgroundColor($r('app.color.sheet_card_bg'))
          .borderRadius(UiTokens.cardRadius)
          .enabled(!this.disabled)
          .onClick((): void => {
            this.openPanel();
          })
          .onFocus((): void => {
            this.openPanel();
          })
          .onChange((v: string): void => {
            this.onInput(v);
            this.query = v;
            if (!this.disabled && !this.open) {
              this.open = true;
            }
          })
        if (this.value.length > 0 && !this.disabled) {
          Text('✕')
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .width(28)
            .height(44)
            .textAlign(TextAlign.Center)
            .accessibilityText(t($r('app.string.at_manage_model_clear')))
            .onClick((): void => {
              this.onClear();
              this.query = '';
            })
        }
        Text(this.open ? '▴' : '▾')
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .width(32)
          .height(44)
          .textAlign(TextAlign.Center)
          .enabled(!this.disabled)
          .onClick((): void => {
            if (this.open) {
              this.open = false;
            } else {
              this.openPanel();
            }
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.open && !this.disabled) {
        Column({ space: 2 }) {
          Row({ space: 6 }) {
            Text(t($r('app.string.at_manage_model_candidates')))
              .fontSize(UiTokens.fsChip)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_secondary'))
              .layoutWeight(1)
            Text(`${this.candidateCount()}`)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
          }
          .width('100%')
          .height(26)
          .padding({ left: 8, right: 8 })

          if (this.loading) {
            Text(t($r('app.string.at_manage_model_cands_loading')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ left: 8, top: 10, bottom: 10 })
          } else if (this.candidateCount() === 0) {
            Text(t($r('app.string.at_manage_model_no_match')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_tertiary'))
              .width('100%')
              .padding({ left: 8, top: 10, bottom: 10 })
          } else {
            Scroll() {
              Column({ space: 2 }) {
                ForEach(this.filteredRows(), (row: CandidateRow): void => {
                  if (row.kind === 'group') {
                    Text(row.label)
                      .fontSize(UiTokens.fsChip)
                      .fontColor($r('app.color.text_secondary'))
                      .width('100%')
                      .height(26)
                      .padding({ left: 8 })
                  } else {
                    this.candidateRow(row.model, row.provider)
                  }
                }, (row: CandidateRow, idx: number): string =>
                  `${row.kind}|${row.provider}|${row.model}|${idx}`)
              }
              .width('100%')
            }
            .width('100%')
            .height(this.panelHeight())
            .scrollBar(BarState.Auto)
            .edgeEffect(EdgeEffect.None)
            .nestedScroll({
              scrollForward: NestedScrollMode.SELF_FIRST,
              scrollBackward: NestedScrollMode.SELF_FIRST
            })
          }
        }
        .width('100%')
        .padding(6)
        .borderRadius(12)
        .backgroundColor($r('app.color.sheet_card_bg'))
        .systemMaterial(immersivePanel())
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
