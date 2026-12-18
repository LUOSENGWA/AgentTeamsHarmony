/*
 * 模型页行卡与源徽章（插件 ModelsTab 1:1）：
 *   路由行 / Provider 行卡 + srcTag/rwTag；读写门由壳以 full 传入
 *   （全量面 = 读写：分地址的 Console 双清单 / 统一入口的 Controller 网关 API；只读目录 = 只读），
 *   编辑/删除回调接壳的 openProvSheet/openRouteSheet
 *   与 confirmDelete 确认弹窗（对齐 Web Popconfirm 文案）。
 *
 * 表格列 → 行卡落点（1:1 对账）：
 *   路由 / 上游提供商（权重）/ 请求模型（alias）/ 授权 Consumer / 操作
 *   → 卡首行名称 + 操作按钮（全量面），下接三行 label+value；
 *   Provider 表（Provider = 名称（N 映射）+ 操作）→ 单行卡。
 * 文本派生统一走下面四个导出函数，页面（alias 全集聚合）与行卡共用同一口径。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { GatewayRouteRow, GatewayProviderRow } from '../../services/AtModels';

// 上游提供商（权重）：与插件同口径（u.weight != null → 带权重）——App 数据模型 weight
// 非空判断退化为 >0（Higress 权重域 1..100，0 只表示字段缺失）；空 = —
export function modelsUpstreamText(route: GatewayRouteRow): string {
  const parts: string[] = [];
  for (const up of route.upstreams) {
    parts.push(up.weight > 0 ? `${up.provider}（${up.weight}%）` : up.provider);
  }
  return parts.length > 0 ? parts.join('、') : '—';
}

// 请求模型（alias）列表：上游 modelMapping 键（排除含 * 的通配）+ 谓词（PRE 带「前缀:」）
export function modelsAliasList(route: GatewayRouteRow): string[] {
  const seen: Set<string> = new Set<string>();
  const out: string[] = [];
  const add = (v: string): void => {
    if (v.length > 0 && !seen.has(v)) {
      seen.add(v);
      out.push(v);
    }
  };
  for (const up of route.upstreams) {
    for (const k of Object.keys(up.mapping)) {
      if (k.length > 0 && k.indexOf('*') < 0) {
        add(k);
      }
    }
  }
  for (const p of route.predicates) {
    const v: string = p.matchValue.trim();
    if (v.length > 0) {
      add(p.matchType === 'PRE' ? `${t($r('app.string.at_models_alias_prefix'))}${v}` : v);
    }
  }
  return out;
}

// 请求模型（alias）展示串：全量面 = 列表 / （按路由匹配）/ —；只读目录源无 alias 数据
export function modelsAliasText(route: GatewayRouteRow, full: boolean): string {
  if (!full) {
    return t($r('app.string.at_models_alias_dash'));
  }
  const list: string[] = modelsAliasList(route);
  if (list.length > 0) {
    return list.join('、');
  }
  return route.predicates.length > 0
    ? t($r('app.string.at_models_alias_route'))
    : '—';
}

// 授权 Consumer：去掉 @ 前缀，空 = —
export function modelsConsumersText(route: GatewayRouteRow): string {
  const clean: string[] = route.allowedConsumers.map((c: string): string => c.replace(/^@/, ''));
  return clean.length > 0 ? clean.join('、') : '—';
}

// Provider 名（插件 providerRowName：有映射时「名称（N 映射）」）
export function modelsProviderName(p: GatewayProviderRow): string {
  let n: number = 0;
  for (const k of Object.keys(p.mapping)) {
    if (k.length > 0 && k.indexOf('*') < 0) {
      n++;
    }
  }
  return n > 0 ? `${p.name}${tf($r('app.string.at_models_prov_map'), n)}` : p.name;
}

@Component
export struct ModelsSrcRwTags {
  // 数据源文案（none/console/controller；壳把 this.gw === null 折算为 'none'）
  @Prop source: string = 'none';
  // 全量可写（Console 面或统一入口 Controller 网关 API）：true = 读写徽章 + 蓝色源徽章
  @Prop full: boolean = false;

  build() {
    Row({ space: 8 }) {
      // 数据源徽章 = antd Tag 预设色（blue/orange）：bg=palette[1]、边=palette[3]、字=palette[7]
      Text(t(this.source === 'console'
        ? $r('app.string.at_models_src_console')
        : (this.source === 'controller' ? $r('app.string.at_models_src_controller') : $r('app.string.at_models_src_none'))))
        .fontSize(UiTokens.fsCaption)
        .fontColor(this.full ? $r('app.color.tag_blue_text') : $r('app.color.tag_orange_text'))
        .backgroundColor(this.full ? $r('app.color.tag_blue_bg') : $r('app.color.tag_orange_bg'))
        .border({
          width: 1,
          color: this.full ? $r('app.color.tag_blue_border') : $r('app.color.tag_orange_border')
        })
        .borderRadius(UiTokens.chipRadius)
        .padding({ left: 7, right: 7, top: 2, bottom: 2 })
      // 读写徽章 = antd Tag 默认（中性：浅底/边框/次级字）
      Text(t(this.full ? $r('app.string.at_models_rw') : $r('app.string.at_models_ro')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .border({ width: 1, color: $r('app.color.line') })
        .borderRadius(UiTokens.chipRadius)
        .padding({ left: 7, right: 7, top: 2, bottom: 2 })
    }
  }
}

@Component
export struct ModelsRouteRowCard {
  route: GatewayRouteRow = new GatewayRouteRow();
  @Prop full: boolean = false;
  @Prop isDark: boolean = false;
  onEdit: (row: GatewayRouteRow) => void = (): void => {};
  onDelete: (row: GatewayRouteRow) => void = (): void => {};

  build() {
    Column() {
      Row() {
        Text(this.route.name)
          .fontSize(UiTokens.fsBody)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.full) {
          // 编辑/删除为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(t($r('app.string.common_edit')))
              .fontSize(UiTokens.fsChip)
              .fontColor(Color.White)
          }
          .height(24)
          .padding({ left: 10, right: 10 })
          .borderRadius(12)
          .backgroundColor(accentColor(this.isDark))
          .margin({ right: 6 })
          .onClick((): void => {
            this.onEdit(this.route);
          })
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(t($r('app.string.at_models_delete')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.status_error'))
          }
          .height(24)
          .padding({ left: 10, right: 10 })
          .borderRadius(12)
          .backgroundColor($r('app.color.danger_bg'))
          .onClick((): void => {
            this.onDelete(this.route);
          })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Row() {
        Text(t(this.full ? $r('app.string.at_models_col_up_console') : $r('app.string.at_models_col_up_controller')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width(128)
        Text(modelsUpstreamText(this.route))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
      }
      .width('100%')
      .margin({ top: 6 })
      Row() {
        Text(t($r('app.string.at_models_col_alias')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width(128)
        Text(modelsAliasText(this.route, this.full))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .margin({ top: 4 })
      Row() {
        Text(t($r('app.string.at_models_col_consumers')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width(128)
        Text(modelsConsumersText(this.route))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .margin({ top: 4 })
    }
    .width('100%')
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(UiTokens.cardRadius)
    .padding(UiTokens.cardPad)
    .margin({ top: 8 })
  }
}

@Component
export struct ModelsProviderRowCard {
  p: GatewayProviderRow = new GatewayProviderRow();
  @Prop full: boolean = false;
  @Prop isDark: boolean = false;
  onEdit: (row: GatewayProviderRow) => void = (): void => {};
  onDelete: (row: GatewayProviderRow) => void = (): void => {};

  build() {
    Row() {
      Text(modelsProviderName(this.p))
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.full) {
        // 编辑/删除为瞬时动作 → 真按钮（带按压态），不挂 Toggle 内部开关态
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.common_edit')))
            .fontSize(UiTokens.fsChip)
            .fontColor(Color.White)
        }
        .height(24)
        .padding({ left: 10, right: 10 })
        .borderRadius(12)
        .backgroundColor(accentColor(this.isDark))
        .margin({ right: 6 })
        .onClick((): void => {
          this.onEdit(this.p);
        })
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.at_models_delete')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_error'))
        }
        .height(24)
        .padding({ left: 10, right: 10 })
        .borderRadius(12)
        .backgroundColor($r('app.color.danger_bg'))
        .onClick((): void => {
          this.onDelete(this.p);
        })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(UiTokens.cardRadius)
    .padding(UiTokens.cardPad)
    .margin({ top: 8 })
  }
}
