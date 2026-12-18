/*
 * CcliTreeEditor.ets —— settings 结构化树编辑器（自
 * WorkerCodingCliPanel.ets 拆出）：节点参袋
 * （TreeNodeParam/RouteCardParam）+ 节点/路由卡构造 + 树节点分发/
 * 叶/组/路由列表/路由卡 @Builder。CcliTreeCtx 由父壳每渲染构建
 * （treeGen 拼进 ForEach key，键串逐字保留原样）。
 * 字段目录驱动（插件 renderNode 1:1）：spec 命中 → 类型化控件
 * （bool/number/enum+候选/text·path）；目录前缀键未设置 → 空对象
 * 展开；目录字段未设置 → 空态控件；enum = 自由输入 + 候选 Select
 * （插件 AutoComplete 等价）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { isRedactedValue, redactedHasValue } from '../../services/AtCodingCli';
import { ccliSectionLabel } from '../../services/AtCodingCliPresets';
import {
  ccliCatalogChildKeys, ccliCatalogHasDeeper, ccliCatalogLeafSpec, CcliFieldSpec
} from '../../services/AtCodingCliCatalog';
import { objOf } from '../../services/JsonUtil';
import {
  ccliEnumSelectValue, ccliHasContentValue, ccliLeafSummary, ccliSecretText
} from './CcliModels';

// 树编辑依赖袋（父组件每渲染构建；写回一律经回调回壳）
export class CcliTreeCtx {
  treeGen: number = 0;
  // 字段目录 CLI（spec 查询/空态展开口径）
  cli: string = '';
  // 顶层分组未保存改动键集（壳按 diffSettings 口径预计算；组头橙点）
  dirtyTopKeys: string[] = [];
  readOnly: boolean = false;
  isDark: boolean = false;
  fieldTexts: Record<string, string> = {};
  secrets: Record<string, string> = {};
  collapsedGroups: Record<string, boolean> = {};
  onString: (path: string[], v: string) => void = (_path: string[], _v: string): void => {};
  onSecret: (path: string[], v: string) => void = (_path: string[], _v: string): void => {};
  onBool: (path: string[], v: boolean) => void = (_path: string[], _v: boolean): void => {};
  onFieldText: (path: string[], v: string) => void = (_path: string[], _v: string): void => {};
  onToggle: (path: string[]) => void = (_path: string[]): void => {};
  onRouteAdd: (path: string[]) => void = (_path: string[]): void => {};
  onRouteRemove: (path: string[], index: number) => void = (_path: string[], _index: number): void => {};
}

// 树编辑器节点参袋（@Builder 条款 3：单参 typed 对象；递归经 ccliMakeTreeNode 重建）
export class TreeNodeParam {
  ctx: CcliTreeCtx = new CcliTreeCtx();
  path: string[] = [];          // 相对 settings 根的绝对键路径
  value: Object = '';           // 节点现值（redacted 占位/数组/标量按 type 分发）
  present: boolean = true;      // 键在 draft 中（false = 目录空态补键）
  isJsonNull: boolean = false;
  kind: string = 'string';      // secret/array/bool/number/enum/string（ccliMakeTreeNode 分类）
  text: string = '';            // array/number 字段原文（输入中可能暂不合法）
  placeholder: string = '';
  secretValue: string = '';
  hasSecretValue: boolean = false;
  collapsed: boolean = false;
  readOnly: boolean = false;
  isDark: boolean = false;
  // 字段目录 spec（空态/类型化控件/本地化标签/占位提示）
  specLabel: string = '';
  hint: string = '';
  enumOptions: string[] = [];
  enumSelectOptions: SelectOption[] = [];
  enumSelectValue: string = '';
  // 语音顶层标量（目录 voiceModel）→ 说明行
  isVoice: boolean = false;
  // 目录补子键（组展开时渲染空态子节点）
  catChildKeys: string[] = [];
  // modelProviders[provider] 路由数组 → 结构化卡（非 JSON TextArea）
  isRouteList: boolean = false;
  // 顶层组头（path.length===1）标签 + 当前值摘要（壳预计算）
  sectionTitle: string = '';
  sectionSummary: string = '';
  onString: (path: string[], v: string) => void = (): void => {};
  onSecret: (path: string[], v: string) => void = (): void => {};
  onBool: (path: string[], v: boolean) => void = (): void => {};
  onFieldText: (path: string[], v: string) => void = (): void => {};
  onToggle: (path: string[]) => void = (): void => {};
  onRouteAdd: () => void = (): void => {};
  onRouteRemove: (index: number) => void = (): void => {};
}

// 路由卡参袋（@Builder 条款 3 同款单参传袋；每卡一袋，父级重渲染
// 时经 ccliMakeRouteCardParam 重建驱动刷新）
export class RouteCardParam {
  ctx: CcliTreeCtx = new CcliTreeCtx();
  item: Object | null = null;
  fieldKeys: string[] = [];       // 条目字段键（展示 + 子树路径末段）
  fieldPaths: string[][] = [];    // 每字段绝对键路径（袋每次渲染重建，无别名）
  header: string = '';
  canRemove: boolean = false;
  onRemove: () => void = (): void => {};
}

// spec 类型 → 叶控件 kind（text/path 归 string）
function ccliSpecLeafKind(spec: CcliFieldSpec): string {
  if (spec.type === 'bool') {
    return 'bool';
  }
  if (spec.type === 'number') {
    return 'number';
  }
  if (spec.type === 'enum') {
    return 'enum';
  }
  return 'string';
}

// 节点参袋构造（value = 现值，present=false 时 value 必为 null——
// 目录空态补键；回调闭包经 ctx 回父壳活状态）
export function ccliMakeTreeNode(ctx: CcliTreeCtx, value: Object | null,
  path: string[], present: boolean): TreeNodeParam {
  const p: TreeNodeParam = new TreeNodeParam();
  p.ctx = ctx;
  p.path = path;
  p.present = present;
  // 仅顶层组算标签 + 摘要（model 分区 name 由专行管，skipKey 同款）；
  // 目录空态补键（present=false）按插件 undefined 口径 → 无摘要
  if (path.length === 1) {
    p.sectionTitle = ccliSectionLabel(path[0]);
    p.sectionSummary = present
      ? ccliLeafSummary(value, path[0] === 'model' ? 'name' : '')
      : '';
  }
  const key: string = path.join('.');
  const spec: CcliFieldSpec | null = ccliCatalogLeafSpec(ctx.cli, key);
  if (spec !== null) {
    p.specLabel = spec.label;
    p.hint = spec.hint;
    if (spec.type === 'enum') {
      p.enumOptions = spec.options;
    }
  }
  if (value === null) {
    if (!present && ccliCatalogHasDeeper(ctx.cli, key)) {
      // 目录前缀键文件未设置 → 空对象展开（渲染子字段空态，插件
      // renderNode undefined+hasDeeper 分支 1:1）
      const fresh: Record<string, Object> = {};
      p.value = fresh;
    } else if (spec !== null) {
      // 目录字段未设置（空态）/ 显式 null：按 spec 类型给空控件
      // （插件 leafSpec 先于 null 兜底）
      p.kind = ccliSpecLeafKind(spec);
      if (spec.type === 'bool') {
        const b: Object = false;
        p.value = b;
      }
    } else {
      p.isJsonNull = true;
    }
  } else {
    p.value = value;
    if (isRedactedValue(value)) {
      p.kind = 'secret';
    } else if (Array.isArray(value)) {
      p.kind = 'array';
      // modelProviders[provider] 路由数组 → 结构化卡
      p.isRouteList = path.length === 2 && path[0] === 'modelProviders';
    } else if (spec !== null && (spec.type === 'bool' || spec.type === 'number' || spec.type === 'enum')) {
      p.kind = spec.type;
    } else if (typeof value === 'boolean') {
      p.kind = 'bool';
    } else if (typeof value === 'number') {
      p.kind = 'number';
    } else {
      p.kind = 'string';
    }
    const ft: string | undefined = ctx.fieldTexts[key];
    if (ft !== undefined) {
      p.text = ft;
    } else if (typeof value === 'number') {
      p.text = String(value as number);
    } else if (Array.isArray(value)) {
      p.text = JSON.stringify(value, null, 2);
    }
    if (isRedactedValue(value)) {
      p.secretValue = ccliSecretText(ctx.secrets, key);
      p.hasSecretValue = redactedHasValue(value);
      p.placeholder = p.hasSecretValue
        ? t($r('app.string.at_ccli_secret_ph_keep'))
        : t($r('app.string.at_ccli_secret_ph_new'));
    }
  }
  // enum 候选下拉（插件 AutoComplete 等价：自由输入 + 候选 Select）
  if (p.kind === 'enum') {
    for (const o of p.enumOptions) {
      const so: SelectOption = { value: o };
      p.enumSelectOptions.push(so);
    }
    const cur: string = p.value !== null && typeof p.value === 'string' ? (p.value as string) : '';
    p.enumSelectValue = ccliEnumSelectValue(cur, p.enumOptions);
  }
  // 语音顶层标量（目录有 spec）→ 默认展开 + 说明行
  p.isVoice = path.length === 1 && path[0] === 'voiceModel' && spec !== null;
  const isGroup: boolean =
    !p.isJsonNull && !isRedactedValue(p.value) && objOf(p.value) !== null && !p.isRouteList;
  const cg: boolean | undefined = ctx.collapsedGroups[key];
  if (cg !== undefined) {
    p.collapsed = cg;
  } else if (path.length === 1 && isGroup) {
    // 顶层分组默认收放（插件有内容展开、纯目录空分区收起）
    p.collapsed = !ccliHasContentValue(p.value);
  } else {
    p.collapsed = false;
  }
  if (isGroup) {
    const rec: Record<string, Object> | null = objOf(p.value);
    const dk: string[] = rec !== null ? Object.keys(rec) : [];
    p.catChildKeys = ccliCatalogChildKeys(ctx.cli, key, dk);
  }
  p.readOnly = ctx.readOnly;
  p.isDark = ctx.isDark;
  p.onString = (path2: string[], v: string): void => {
    ctx.onString(path2, v);
  };
  p.onSecret = (path2: string[], v: string): void => {
    ctx.onSecret(path2, v);
  };
  p.onBool = (path2: string[], v: boolean): void => {
    ctx.onBool(path2, v);
  };
  p.onFieldText = (path2: string[], v: string): void => {
    ctx.onFieldText(path2, v);
  };
  p.onToggle = (path2: string[]): void => {
    ctx.onToggle(path2);
  };
  p.onRouteAdd = (): void => {
    ctx.onRouteAdd(path);
  };
  p.onRouteRemove = (index: number): void => {
    ctx.onRouteRemove(path, index);
  };
  return p;
}

// 路由卡参袋构造（ForEach 表达式内调用；单参 @Builder 条款 3 规避）
export function ccliMakeRouteCardParam(ctx: CcliTreeCtx, p: TreeNodeParam,
  item: Object, idx: number): RouteCardParam {
  const cp: RouteCardParam = new RouteCardParam();
  cp.ctx = ctx;
  cp.item = item;
  const ip: string[] = [];
  for (const seg of p.path) {
    ip.push(seg);
  }
  ip.push(String(idx));
  cp.header = t($r('app.string.at_ccli_route_header'))
    .replace('{provider}', p.path.length > 1 ? p.path[1] : '')
    .replace('{n}', String(idx + 1));
  const rec: Record<string, Object> | null = objOf(item);
  if (rec !== null) {
    const fk: string[] = Object.keys(rec);
    cp.fieldKeys = fk;
    for (const k of fk) {
      const fp: string[] = [];
      for (const seg of ip) {
        fp.push(seg);
      }
      fp.push(k);
      cp.fieldPaths.push(fp);
    }
  }
  const itemsLen: number = Array.isArray(p.value) ? (p.value as Object[]).length : 0;
  cp.canRemove = !p.readOnly && itemsLen > 1;
  const index: number = idx;
  cp.onRemove = (): void => {
    p.onRouteRemove(index);
  };
  return cp;
}

// 树节点分发：路由数组 = 结构化卡；对象 = 可折叠组；
// 其余（null/redacted/array/bool/number/enum/string）= 叶
@Builder
export function ccliTreeNode(p: TreeNodeParam) {
  if (p.isRouteList) {
    ccliRouteList(p)
  } else if (!p.isJsonNull && !isRedactedValue(p.value) && objOf(p.value) !== null) {
    ccliTreeGroup(p)
  } else {
    ccliTreeLeaf(p)
  }
}

@Builder
export function ccliTreeLeaf(p: TreeNodeParam) {
  // 语音顶层标量说明行
  if (p.isVoice) {
    Text(t($r('app.string.at_ccli_voice_note')))
      .fontSize(UiTokens.fsChip)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
  }
  Row({ space: 6 }) {
    // 目录字段：本地化标签 + mono 键副行；无 spec：裸 mono 键（插件 labelFor 口径）
    if (p.specLabel.length > 0) {
      Column({ space: 0 }) {
        Text(p.specLabel)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(p.path.length > 0 ? p.path[p.path.length - 1] : '')
          .fontSize(9)
          .fontColor($r('app.color.text_tertiary'))
          .fontFamily('HarmonyOS Sans Mono')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    } else {
      Text(p.path.length > 0 ? p.path[p.path.length - 1] : '')
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .fontFamily('HarmonyOS Sans Mono')
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    if (p.isJsonNull) {
      Text('null')
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
    } else if (p.kind === 'secret') {
      TextInput({ text: p.secretValue, placeholder: p.placeholder })
        .type(InputType.Password)
        .fontSize(UiTokens.fsCaption)
        .height(40)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .fontFamily('HarmonyOS Sans Mono')
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
        .enabled(!p.readOnly)
        .layoutWeight(2)
        .onChange((v: string): void => {
          p.onSecret(p.path, v);
        })
    } else if (p.kind === 'array') {
      TextArea({ text: p.text, placeholder: '[]' })
        .fontSize(UiTokens.fsCaption)
        .fontFamily('HarmonyOS Sans Mono')
        .height(72)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
        .enabled(!p.readOnly)
        .layoutWeight(2)
        .onChange((v: string): void => {
          p.onFieldText(p.path, v);
        })
    } else if (p.kind === 'bool') {
      Toggle({ type: ToggleType.Switch, isOn: p.value as boolean })
        .enabled(!p.readOnly)
        .onChange((isOn: boolean): void => {
          p.onBool(p.path, isOn);
        })
    } else if (p.kind === 'number') {
      TextInput({ text: p.text, placeholder: p.hint.length > 0 ? p.hint : '0' })
        .type(InputType.Number)
        .fontSize(UiTokens.fsCaption)
        .height(40)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .fontFamily('HarmonyOS Sans Mono')
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
        .enabled(!p.readOnly)
        .layoutWeight(2)
        .onChange((v: string): void => {
          p.onFieldText(p.path, v);
        })
    } else if (p.kind === 'enum') {
      // 自由输入 + 候选下拉（插件 AutoComplete 等价）
      Row({ space: 4 }) {
        TextInput({ text: p.value as string, placeholder: p.hint })
          .fontSize(UiTokens.fsCaption)
          .height(40)
          .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          .fontFamily('HarmonyOS Sans Mono')
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(6)
          .enabled(!p.readOnly)
          .layoutWeight(1)
          .onChange((v: string): void => {
            p.onString(p.path, v);
          })
        if (p.enumSelectOptions.length > 0) {
          Select(p.enumSelectOptions)
            .value(p.enumSelectValue)
            .font({ size: UiTokens.fsCaption })
            .fontColor($r('app.color.text_secondary'))
            .optionFont({ size: UiTokens.fsCaption })
            .backgroundColor($r('app.color.card_bg'))
            .borderRadius(6)
            .enabled(!p.readOnly)
            .onSelect((index: number): void => {
              const v: string = index >= 0 && index < p.enumOptions.length ? p.enumOptions[index] : '';
              if (v.length > 0) {
                p.onString(p.path, v);
              }
            })
        }
      }
      .width('100%')
      .layoutWeight(2)
      .alignItems(VerticalAlign.Center)
    } else {
      TextInput({ text: p.value as string, placeholder: p.hint })
        .fontSize(UiTokens.fsCaption)
        .height(40)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .fontFamily('HarmonyOS Sans Mono')
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(6)
        .enabled(!p.readOnly)
        .layoutWeight(2)
        .onChange((v: string): void => {
          p.onString(p.path, v);
        })
    }
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
}

@Builder
export function ccliTreeGroup(p: TreeNodeParam) {
  Column({ space: 2 }) {
    Row({ space: 4 }) {
      Text(p.collapsed ? '▸' : '▾')
        .fontSize(9)
        .fontColor($r('app.color.text_tertiary'))
      Text(p.sectionTitle.length > 0
        ? p.sectionTitle
        : (p.path.length > 0 ? p.path[p.path.length - 1] : ''))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontFamily('HarmonyOS Sans Mono')
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      // 当前值摘要（≤2 对 + "+N"；收起状态一瞥可知现状）
      if (p.sectionSummary.length > 0) {
        Text(p.sectionSummary)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .fontFamily('HarmonyOS Sans Mono')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      } else {
        Blank()
      }
      // 分区级未保存改动点（顶层组；插件 8px 橙点同口径）
      if (p.path.length === 1 && p.ctx.dirtyTopKeys.indexOf(p.path[0]) >= 0) {
        Text('')
          .width(8)
          .height(8)
          .borderRadius(4)
          .backgroundColor($r('app.color.status_warning'))
      }
      // 计数 = draft 子键 + 目录补子键（空态分区也显示目录字段数）
      Text(t($r('app.string.at_ccli_group_count'))
        .replace('{n}',
          String(Object.keys(objOf(p.value) as Record<string, Object>).length + p.catChildKeys.length)))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 3, bottom: 3 })
    .onClick((): void => {
      p.onToggle(p.path);
    })
    if (!p.collapsed) {
      if (Object.keys(objOf(p.value) as Record<string, Object>).length === 0 && p.catChildKeys.length === 0) {
        Text(t($r('app.string.at_ccli_empty_object')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .padding({ left: 14 })
      } else {
        Column({ space: 4 }) {
          ForEach(Object.keys(objOf(p.value) as Record<string, Object>), (k: string) => {
            ccliTreeNode(ccliMakeTreeNode(p.ctx, (objOf(p.value) as Record<string, Object>)[k], [...p.path, k], true))
          }, (k: string) => `g${p.ctx.treeGen}:${p.path.join('\u001f')}:${k}`)
          // 目录补子键（文件未设置项 → 空态控件/空对象展开）
          ForEach(p.catChildKeys, (k: string) => {
            ccliTreeNode(ccliMakeTreeNode(p.ctx, null, [...p.path, k], false))
          }, (k: string) => `gc${p.ctx.treeGen}:${p.path.join('\u001f')}:${k}`)
        }
        .width('100%')
        .padding({ left: 10 })
        .border({
          width: { left: 2 },
          color: $r('app.color.line')
        })
      }
    }
  }
  .width('100%')
}

// modelProviders[provider] 路由数组 → 结构化卡列表（插件
// renderModelProviderList 同款：空态引导 + 每条目卡 + 添加钮）
@Builder
export function ccliRouteList(p: TreeNodeParam) {
  Column({ space: 4 }) {
    if ((p.value as Object[]).length === 0) {
      Text(t($r('app.string.at_ccli_route_empty')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
    }
    ForEach(p.value as Object[], (item: Object, idx: number) => {
      ccliRouteCard(ccliMakeRouteCardParam(p.ctx, p, item, idx))
    }, (item: Object, idx: number) =>
    `rt${p.ctx.treeGen}:${p.path.join('\u001f')}:${idx}`)
    if (!p.readOnly) {
      Text(`＋ ${t($r('app.string.at_ccli_route_add'))}`)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_secondary'))
        .padding({ left: 12, right: 12, top: 4, bottom: 4 })
        .borderRadius(14)
        .backgroundColor($r('app.color.card_bg'))
        .onClick((): void => {
          p.onRouteAdd();
        })
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ left: 10 })
  .border({
    width: { left: 2 },
    color: $r('app.color.line')
  })
}

// 路由卡条目对象化（条目非对象 = 非法，提示走 JSON 补丁修正）
export function ccliRouteRec(cp: RouteCardParam): Record<string, Object> | null {
  return cp.item === null ? null : objOf(cp.item);
}

// 单条路由卡（头行「{provider} · N 号路由」+ 删除钮 + 字段子树）
@Builder
export function ccliRouteCard(cp: RouteCardParam) {
  Column({ space: 4 }) {
    Row({ space: 6 }) {
      Text(cp.header)
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (cp.canRemove) {
        Text(t($r('app.string.at_ccli_route_del')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
          .onClick((): void => {
            cp.onRemove();
          })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    if (ccliRouteRec(cp) === null) {
      Text(t($r('app.string.at_ccli_route_invalid')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
    } else {
      Column({ space: 4 }) {
        ForEach(cp.fieldKeys, (k: string, i: number) => {
          ccliTreeNode(ccliMakeTreeNode(cp.ctx, (ccliRouteRec(cp) as Record<string, Object>)[k], cp.fieldPaths[i], true))
        }, (k: string, i: number) =>
        `rct${cp.ctx.treeGen}:${cp.header}:${i}:${k}`)
      }
      .width('100%')
    }
  }
  .width('100%')
  .padding(6)
  .border({
    width: 1,
    style: BorderStyle.Dashed,
    color: $r('app.color.line')
  })
  .borderRadius(6)
}
