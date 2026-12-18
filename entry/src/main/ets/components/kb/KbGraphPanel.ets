/*
 * 知识库 · 图谱选中节点面板（1:1 对齐插件 kb/GraphCardPanel.tsx）：
 *   色点 + 类型徽标（分类根紫 / 未解析琥珀 / 已索引绿）+ 名称 + 节点 id +
 *   打开 Markdown / 关闭 + 说明 + 出链/入链两列（点击可选节点）。
 * 链列表按全量（未聚焦）nodes/edges 计算；按目标去重（App #21 既有口径，
 * 出链保留首个非空标题锚点）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { KgEdge, KgLinkRef, KgNode, kgIsVirtual } from './KbLayout2d';

@Component
export struct KbGraphPanel {
  @Prop selNode: KgNode = new KgNode();
  @Prop nodes: KgNode[] = [];
  @Prop edges: KgEdge[] = [];
  @Prop isDark: boolean = false;
  onPick: (id: string) => void = (id: string): void => {};
  onOpenSelected: () => void = (): void => {};

  private kindOf(nd: KgNode): number { // 0 分类根 / 1 未解析 / 2 已索引
    if (kgIsVirtual(nd)) {
      return 0;
    }
    if (!nd.resolved) {
      return 1;
    }
    return 2;
  }

  private kindLabel(nd: KgNode): string {
    const k: number = this.kindOf(nd);
    if (k === 0) {
      return t($r('app.string.at_knowledge_kind_root'));
    }
    if (k === 1) {
      return t($r('app.string.at_knowledge_kind_unresolved'));
    }
    return t($r('app.string.at_knowledge_kind_file'));
  }

  private kindColor(nd: KgNode): ResourceColor {
    const k: number = this.kindOf(nd);
    if (k === 0) {
      return $r('app.color.wf_purple');
    }
    if (k === 1) {
      return $r('app.color.status_warning');
    }
    return $r('app.color.status_success');
  }

  private nodeColor(nd: KgNode): ResourceColor {
    if (kgIsVirtual(nd)) {
      return $r('app.color.kb_graph_root');
    }
    if (this.isDirect(nd)) {
      return $r('app.color.kb_graph_direct');
    }
    return $r('app.color.kb_graph_file');
  }

  private isDirect(nd: KgNode): boolean {
    for (const e of this.edges) {
      if (e.source.startsWith('virtual:') && e.target === nd.id) {
        return true;
      }
    }
    return false;
  }

  private nameOf(id: string): string {
    for (const nd of this.nodes) {
      if (nd.id === id) {
        return nd.name;
      }
    }
    return id;
  }

  private nodeExists(id: string): boolean {
    for (const nd of this.nodes) {
      if (nd.id === id) {
        return true;
      }
    }
    return false;
  }

  private linksOf(id: string, outgoing: boolean): KgLinkRef[] {
    const out: KgLinkRef[] = [];
    for (const e of this.edges) {
      const other: string = outgoing ? e.target : e.source;
      const self: string = outgoing ? e.source : e.target;
      if (self !== id || other === id || !this.nodeExists(other)) {
        continue;
      }
      let idx: number = -1;
      for (let i = 0; i < out.length; i++) {
        if (out[i].id === other) {
          idx = i;
          break;
        }
      }
      if (idx < 0) {
        const ref: KgLinkRef = new KgLinkRef();
        ref.id = other;
        ref.anchor = outgoing ? e.target_anchor : '';
        out.push(ref);
      } else if (outgoing && out[idx].anchor === '' && e.target_anchor !== '') {
        out[idx].anchor = e.target_anchor;
      }
    }
    return out;
  }

  private canOpen(): boolean {
    return !kgIsVirtual(this.selNode) && this.selNode.resolved;
  }

  build() {
    Column() {
      Row() {
        Row()
          .width(9)
          .height(9)
          .borderRadius(4.5)
          .backgroundColor(this.nodeColor(this.selNode))
        Text(this.kindLabel(this.selNode))
          .fontSize(10.5)
          .fontColor(this.kindColor(this.selNode))
          .border({ width: 1, color: this.kindColor(this.selNode) })
          .borderRadius(9)
          .padding({ left: 7, right: 7 })
          .margin({ left: 8 })
        Text(this.selNode.name)
          .fontSize(UiTokens.fsSecondary)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 220 })
          .margin({ left: 8 })
        Text(this.selNode.id)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 8 })
        if (this.canOpen()) {
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(t($r('app.string.at_knowledge_open_md')))
              .fontSize(UiTokens.fsChip)
              .fontColor(Color.White)
          }
          .height(28)
          .padding({ left: 10, right: 10 })
          .borderRadius(14)
          .backgroundColor(accentColor(this.isDark))
          .onClick((): void => {
            this.onOpenSelected();
          })
        }
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.at_knowledge_close')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
        }
        .height(28)
        .padding({ left: 10, right: 10 })
        .borderRadius(14)
        .backgroundColor($r('app.color.card_bg'))
        .margin({ left: 8 })
        .onClick((): void => {
          this.onPick('');
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.selNode.description !== '') {
        Text(this.selNode.description)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .margin({ top: 6 })
      }
      Row() {
        this.linkColumn(true)
        this.linkColumn(false)
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)
      .margin({ top: 6 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ top: 8, right: 12, bottom: 8, left: 12 })
    .border({ width: 1, color: $r('app.color.line') })
    .borderRadius(8)
    .backgroundColor($r('app.color.card_bg'))
    .margin({ top: 8 })
  }

  @Builder
  linkColumn(outgoing: boolean) {
    Column() {
      Text(outgoing
        ? tf($r('app.string.at_knowledge_out_links'), this.linksOf(this.selNode.id, true).length)
        : tf($r('app.string.at_knowledge_in_links'), this.linksOf(this.selNode.id, false).length))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
      ForEach(this.linksOf(this.selNode.id, outgoing), (ln: KgLinkRef): void => {
        Text(outgoing && ln.anchor !== ''
          ? `${this.nameOf(ln.id)} → #${ln.anchor}`
          : (outgoing ? `${this.nameOf(ln.id)} →` : `← ${this.nameOf(ln.id)}`))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .margin({ top: 3 })
          .onClick((): void => {
            this.onPick(ln.id);
          })
      }, (ln: KgLinkRef): string => `${ln.id}:${ln.anchor}`)
    }
    .width('50%')
    .alignItems(HorizontalAlign.Start)
    .padding({ right: 12 })
  }
}
