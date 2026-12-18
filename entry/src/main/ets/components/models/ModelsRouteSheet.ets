/*
 * 模型页 · 路由表单半模态（拆分自 ModelsPage routeSheet/routeForm）：
 * 自持路由草稿态（含上游行草稿）与保存；openRouteSheet 的草稿构建移入 aboutToAppear
 * （editing 普通字段传入，避开 @Prop 深拷贝），providerNames 由壳开面板时传入
 * （半模态打开期间 gw 不变），保存结果经 onSaved（壳回读刷新）/ onClose（壳关面板）
 * 回调接线，竞态门控仍由壳 SheetGate 持有。
 */
import { LengthMetrics } from '@kit.ArkUI';
import { AtConnection } from '../../services/ConnectionStore';
import {
  saveGatewayRoute,
  GatewayRouteRow,
  GatewayPredicate,
  RoutePayload,
  RouteUpstreamPayload,
  GatewayMutationResult
} from '../../services/AtModels';
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { immersiveControl } from '../../theme/Immersive';
import { DialogFrame } from '../DialogFrame';
import { showToast } from '../PromptUtil';
import { modelsFormLabel } from './ModelsFormBits';

// 路由上游草稿（半模态表单编辑单元；Web RouteFormState.upstreams 的逐行结构）
class RouteUpstreamDraft {
  id: number = 0;
  provider: string = '';
  weight: number = 100;
  mappingText: string = '';
}

@Component
export struct ModelsRouteSheet {
  // 编辑源行（null = 创建）；开面板时读取一次构建草稿
  editing: GatewayRouteRow | null = null;
  conn: AtConnection | null = null;
  // Provider 名集合（上游 chip 选择）；半模态打开期间不随 gw 变化
  providerNames: string[] = [];
  @Prop isDark: boolean = false;
  @State routeName: string = '';
  @State routePath: string = '/';
  @State routePreds: string = '';
  @State routeUps: RouteUpstreamDraft[] = [];
  @State routeAuth: boolean = true;
  // key-auth 凭据类型勾选（Web RouteCreateModal keyAuth state；编辑预填随源行）
  @State routeKeyAuth: boolean = true;
  @State routeConsumers: string = '';
  @State routeBusy: boolean = false;
  onClose: () => void = (): void => {};
  onSaved: () => void = (): void => {};
  private upSeq: number = 0;

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  aboutToAppear(): void {
    const editing: GatewayRouteRow | null = this.editing;
    if (editing !== null) {
      this.routeName = editing.name;
      // 路径预填随源 pathPredicate（对齐 Web L392），停硬编码
      this.routePath = editing.pathValue;
      const preds: string[] = [];
      for (const p of editing.predicates) {
        preds.push(`${p.matchType}:${p.matchValue}`);
      }
      this.routePreds = preds.join('\n');
      this.routeUps = [];
      if (editing.upstreams.length === 0) {
        const up: RouteUpstreamDraft = new RouteUpstreamDraft();
        up.id = ++this.upSeq;
        this.routeUps.push(up);
      } else {
        for (const up of editing.upstreams) {
          const d: RouteUpstreamDraft = new RouteUpstreamDraft();
          d.id = ++this.upSeq;
          d.provider = up.provider;
          d.weight = up.weight > 0 ? up.weight : 100;
          const lines: string[] = [];
          for (const k of Object.keys(up.mapping)) {
            lines.push(`${k}=${up.mapping[k]}`);
          }
          d.mappingText = lines.join('\n');
          this.routeUps.push(d);
        }
      }
      // 认证态预填随源数据（对齐 Web RouteCreateModal initial 预填：
      // enabled ?? true + allowedCredentialTypes 含 key-auth），停硬编码
      this.routeAuth = editing.authEnabled;
      this.routeKeyAuth = editing.keyAuth;
      this.routeConsumers = editing.allowedConsumers.join('\n');
    } else {
      this.routeName = '';
      this.routePath = '/';
      this.routePreds = '';
      const up: RouteUpstreamDraft = new RouteUpstreamDraft();
      up.id = ++this.upSeq;
      this.routeUps = [up];
      this.routeAuth = true;
      this.routeKeyAuth = true;
      this.routeConsumers = '';
    }
  }

  private upWeightChange(idx: number, text: string): void {
    const arr: RouteUpstreamDraft[] = this.routeUps;
    if (idx < 0 || idx >= arr.length) {
      return;
    }
    const old: RouteUpstreamDraft = arr[idx];
    const neu: RouteUpstreamDraft = new RouteUpstreamDraft();
    neu.id = old.id;
    neu.provider = old.provider;
    // 插件 InputNumber min=1 max=100：空串暂记 0（保存时由 AtModels 归一），其余夹到 1..100
    const n: number = parseInt(text, 10);
    neu.weight = Number.isNaN(n) ? 0 : Math.min(100, Math.max(1, n));
    neu.mappingText = old.mappingText;
    arr[idx] = neu;
    this.routeUps = arr.slice();
  }

  private upMappingChange(idx: number, text: string): void {
    const arr: RouteUpstreamDraft[] = this.routeUps;
    if (idx < 0 || idx >= arr.length) {
      return;
    }
    const old: RouteUpstreamDraft = arr[idx];
    const neu: RouteUpstreamDraft = new RouteUpstreamDraft();
    neu.id = old.id;
    neu.provider = old.provider;
    neu.weight = old.weight;
    neu.mappingText = text;
    arr[idx] = neu;
    this.routeUps = arr.slice();
  }

  private upProviderChange(idx: number, text: string): void {
    const arr: RouteUpstreamDraft[] = this.routeUps;
    if (idx < 0 || idx >= arr.length) {
      return;
    }
    const old: RouteUpstreamDraft = arr[idx];
    const neu: RouteUpstreamDraft = new RouteUpstreamDraft();
    neu.id = old.id;
    neu.provider = text;
    neu.weight = old.weight;
    neu.mappingText = old.mappingText;
    arr[idx] = neu;
    this.routeUps = arr.slice();
  }

  private addUpstream(): void {
    const up: RouteUpstreamDraft = new RouteUpstreamDraft();
    up.id = ++this.upSeq;
    up.weight = 100;
    const arr: RouteUpstreamDraft[] = this.routeUps.slice();
    arr.push(up);
    this.routeUps = arr;
  }

  private removeUpstream(idx: number): void {
    if (this.routeUps.length <= 1) {
      return;
    }
    this.routeUps = this.routeUps.filter((_: RouteUpstreamDraft, i: number): boolean => i !== idx);
  }

  private routePayload(): RoutePayload | null {
    const editing: GatewayRouteRow | null = this.editing;
    const name: string = this.routeName.trim();
    if (name.length === 0) {
      this.toast(t($r('app.string.at_models_name_required')));
      return null;
    }
    const upstreams: RouteUpstreamPayload[] = [];
    let weightSum: number = 0;
    for (const d of this.routeUps) {
      const provider: string = d.provider.trim();
      if (provider.length === 0) {
        this.toast(t($r('app.string.at_models_up_required')));
        return null;
      }
      const up: RouteUpstreamPayload = new RouteUpstreamPayload();
      up.provider = provider;
      up.weight = d.weight;
      for (const raw of d.mappingText.split('\n')) {
        const line: string = raw.trim();
        if (line.length === 0) {
          continue;
        }
        const i: number = line.indexOf('=');
        if (i <= 0) {
          continue;
        }
        up.mapping[line.slice(0, i).trim()] = line.slice(i + 1).trim();
      }
      // 权重校验按原始值求和（对齐 Web：weight 0 按 0 计，不按 100；
      // 0→100 的归一只在 payload 侧 routeBody 做）
      weightSum += d.weight;
      upstreams.push(up);
    }
    if (upstreams.length === 0) {
      this.toast(t($r('app.string.at_models_up_required')));
      return null;
    }
    if (upstreams.length > 1 && weightSum !== 100) {
      this.toast(t($r('app.string.at_models_weight_100')));
      return null;
    }
    const r: RoutePayload = new RoutePayload();
    r.name = editing !== null && editing.name.length > 0 ? editing.name : name;
    r.pathValue = this.routePath.trim() === '' ? '/' : this.routePath.trim();
    // 谓词解析对齐 Web parsePredicates：每行 "TYPE:value"（TYPE∈EQUAL/PRE/EXACT，
    // 大小写不敏感，半角/全角冒号均可，EXACT 归一为 EQUAL）；裸值按 EQUAL 收
    const predRe: RegExp = /^(EQUAL|PRE|EXACT)\s*[:：]\s*(.+)$/i;
    for (const raw of this.routePreds.split('\n')) {
      const line: string = raw.trim();
      if (line.length === 0) {
        continue;
      }
      const m: RegExpExecArray | null = predRe.exec(line);
      const p: GatewayPredicate = new GatewayPredicate();
      if (m !== null) {
        p.matchType = m[1].toUpperCase() === 'PRE' ? 'PRE' : 'EQUAL';
        p.matchValue = m[2].trim();
      } else {
        p.matchType = 'EQUAL';
        p.matchValue = line;
      }
      if (p.matchValue.length > 0) {
        r.predicates.push(p);
      }
    }
    r.authEnabled = this.routeAuth;
    r.keyAuth = this.routeKeyAuth;
    r.consumers = this.routeConsumers.split('\n').map((s: string): string => s.trim())
      .filter((s: string): boolean => s.length > 0);
    r.upstreams = upstreams;
    // 校验对齐 Web：仅 authEnabled 且未勾选任何凭据类型才报错；consumers 可选
    if (r.authEnabled && !r.keyAuth) {
      this.toast(t($r('app.string.at_models_auth_type_required')));
      return null;
    }
    return r;
  }

  private saveRoute(): void {
    const c: AtConnection | null = this.conn;
    if (c === null || this.routeBusy) {
      return;
    }
    const r: RoutePayload | null = this.routePayload();
    if (r === null) {
      return;
    }
    this.routeBusy = true;
    const editing: GatewayRouteRow | null = this.editing;
    saveGatewayRoute(c, r, editing !== null).then((res: GatewayMutationResult): void => {
      this.routeBusy = false;
      if (res.ok) {
        this.onClose();
        this.toast(editing !== null
          ? tf($r('app.string.at_models_route_updated'), r.name)
          : tf($r('app.string.at_models_route_created'), r.name));
        this.onSaved();
      } else {
        this.toast(res.failText.length > 0 ? res.failText
          : (editing !== null ? t($r('app.string.at_models_route_update_fail')) : t($r('app.string.at_models_route_create_fail'))));
      }
    }).catch((e: Error): void => {
      this.routeBusy = false;
      this.toast(e instanceof Error ? e.message : String(e));
    });
  }

  @Builder
  routeForm() {
    Column() {
      // 名称 + 路径匹配同行两列（插件 flex 1/1、gap 10）；编辑态锁名
      Row({ space: 10 }) {
        Column() {
          modelsFormLabel($r('app.string.common_name'),
            this.editing !== null ? t($r('app.string.at_models_name_ro')) : '')
          TextInput({ placeholder: 'deepseek-route', text: this.routeName })
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
            .placeholderColor($r('app.color.placeholder'))
            .backgroundColor($r('app.color.card_surface'))
            .borderRadius(10)
            .padding({ left: 12, right: 12 })
            .enabled(this.editing === null)
            .onChange((v: string): void => {
              this.routeName = v;
            })
        }
        .layoutWeight(1)
        Column() {
          modelsFormLabel($r('app.string.at_models_path_match'), '')
          TextInput({ placeholder: '/', text: this.routePath })
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
            .placeholderColor($r('app.color.placeholder'))
            .backgroundColor($r('app.color.card_surface'))
            .borderRadius(10)
            .padding({ left: 12, right: 12 })
            .onChange((v: string): void => {
              this.routePath = v;
            })
        }
        .layoutWeight(1)
      }
      .width('100%')
      // 字段顺序对齐插件 RouteCreateModal：名称 → 路径 → 请求模型匹配 → 上游 → 认证
      Text(t($r('app.string.at_models_pred_ph')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 12, bottom: 6 })
      TextArea({ placeholder: 'EQUAL:deepseek-v4-flash\nPRE:qwen-', text: this.routePreds })
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.card_surface'))
        .borderRadius(10)
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .height(56)
        .onChange((v: string): void => {
          this.routePreds = v;
        })
      modelsFormLabel($r('app.string.at_models_upstreams'), '')
      ForEach(this.routeUps, (up: RouteUpstreamDraft, idx: number): void => {
        Row() {
          // 插件 AutoComplete（可自由输入 + 候选）→ 输入框常驻，候选 provider 名以 chip 快捷填充
          TextInput({ placeholder: t($r('app.string.at_models_provider_ph')), text: up.provider })
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
            .placeholderColor($r('app.color.placeholder'))
            .backgroundColor($r('app.color.card_surface'))
            .borderRadius(10)
            .padding({ left: 10, right: 10 })
            .height(44)
            .layoutWeight(1)
            .onChange((v: string): void => {
              this.upProviderChange(idx, v);
            })
          TextInput({ placeholder: '100', text: `${up.weight}` })
            .type(InputType.Number)
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
            .placeholderColor($r('app.color.placeholder'))
            .backgroundColor($r('app.color.card_surface'))
            .borderRadius(10)
            .padding({ left: 10, right: 10 })
            .height(44)
            .width(56)
            .margin({ left: 8 })
            .onChange((v: string): void => {
              this.upWeightChange(idx, v);
            })
          // 插件删除钮：仅剩一行时禁用（弱化 + 点击不动作，removeUpstream 内再守一次）
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(t($r('app.string.at_models_delete')))
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.status_error'))
          }
          .height(44)
          .padding({ left: 10, right: 10 })
          .borderRadius(22)
          .backgroundColor($r('app.color.danger_bg'))
          .margin({ left: 8 })
          .opacity(this.routeUps.length > 1 ? 1 : 0.4)
          .onClick((): void => {
            this.removeUpstream(idx);
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .margin({ top: 6 })
        if (this.providerNames.length > 0) {
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.providerNames, (pn: string): void => {
              Toggle({ type: ToggleType.Button, isOn: up.provider === pn }) {
                Text(pn)
                  .fontSize(UiTokens.fsChip)
                  .fontColor(up.provider === pn ? Color.White : $r('app.color.text_secondary'))
              }
              .height(24)
              .padding({ left: 10, right: 10 })
              .borderRadius(12)
              .backgroundColor($r('app.color.card_bg'))
              .selectedColor(accentColor(this.isDark))
              .margin({ right: 6, bottom: 6 })
              .onChange((on: boolean): void => {
                if (on) {
                  this.upProviderChange(idx, pn);
                }
              })
            }, (pn: string): string => `pn${pn}`)
          }
          .width('100%')
          .margin({ top: 6 })
        }
        TextInput({ placeholder: t($r('app.string.at_models_up_mapping_ph')), text: up.mappingText })
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.card_surface'))
          .borderRadius(10)
          .padding({ left: 10, right: 10 })
          .width('100%')
          .margin({ top: 6 })
          .onChange((v: string): void => {
            this.upMappingChange(idx, v);
          })
      }, (up: RouteUpstreamDraft): string => `u${up.id}`)
      // 加上游为瞬时动作（无选中语义）→ 真 Button
      Row() {
        Button(t($r('app.string.at_models_add_upstream')))
          .type(ButtonType.Normal)
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(13)
          .fontSize(UiTokens.fsChip)
          .fontColor(Color.White)
          .backgroundColor(accentColor(this.isDark))
          .systemMaterial(immersiveControl())
          .onClick((): void => {
            this.addUpstream();
          })
      }
      .width('100%')
      .margin({ top: 10 })
      // 启用认证（插件同款单排：Switch + 标签 + 开启后行内 Checkbox "Key Auth"
      // + 单行 Consumer 输入 w240（换行分隔口径同插件 split(/\r?\n/)）；窄屏换行 = flexWrap: wrap）
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(10), cross: LengthMetrics.vp(8) } }) {
        Toggle({ type: ToggleType.Switch, isOn: this.routeAuth })
          .switchPointColor(accentColor(this.isDark))
          .selectedColor(accentColor(this.isDark))
          .onChange((on: boolean): void => {
            this.routeAuth = on;
          })
        Text(t($r('app.string.at_models_auth')))
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
        if (this.routeAuth) {
          Row({ space: 6 }) {
            Toggle({ type: ToggleType.Checkbox, isOn: this.routeKeyAuth })
              .onChange((on: boolean): void => {
                this.routeKeyAuth = on;
              })
            Text(t($r('app.string.at_models_key_auth')))
              .fontSize(UiTokens.fsBody)
              .fontColor($r('app.color.text_primary_strong'))
          }
          .alignItems(VerticalAlign.Center)
          TextInput({ placeholder: t($r('app.string.at_models_consumers_ph')), text: this.routeConsumers })
            .width(240)
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
            .placeholderColor($r('app.color.placeholder'))
            .backgroundColor($r('app.color.card_surface'))
            .borderRadius(10)
            .padding({ left: 12, right: 12 })
            .onChange((v: string): void => {
              this.routeConsumers = v;
            })
        }
      }
      .width('100%')
      .margin({ top: 14 })
    }
    .width('100%')
  }

  build() {
    // 草稿态（route*）与保存路径在本组件 → frame 下推组件内；
    // 外壳经 moduleDialogOptions 传组件
    DialogFrame({
      title: t(this.editing !== null
        ? $r('app.string.at_models_route_edit_title')
        : $r('app.string.at_models_route_create_title')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.routeForm();
      },
      actions: (): void => {
        this.routeActions();
      }
    })
  }

  @Builder
  routeActions() {
    Row() {
      Button(t($r('app.string.common_cancel')))
        .layoutWeight(1)
        .height(40)
        .borderRadius(10)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .margin({ right: 10 })
        .onClick((): void => {
          this.onClose();
        })
      // 保存 busy 态：不写 .enabled（构建期禁用态会固化），saveRoute 内实时拦截 + 降透明度
      Button(t(this.editing !== null ? $r('app.string.common_save') : $r('app.string.at_models_create')))
        .layoutWeight(1)
        .height(40)
        .borderRadius(10)
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .backgroundColor(accentColor(this.isDark))
        .systemMaterial(immersiveControl())
        .opacity(this.routeBusy ? 0.5 : 1)
        .onClick((): void => {
          this.saveRoute();
        })
    }
    .width('100%')
  }
}
