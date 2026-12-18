/*
 * 人员模型授权大弹窗（插件 #1513 HumanModelAccessModal / ModelAccessEditor 管理面移植）。
 *
 * 数据层 AtModelAccess.ets（端点族与插件 modelAccess.ts 同语义）：
 *   GET  humans/{name}（+ ?resolve=1，resolve 失败 → caps null 降级）
 *   PUT  humans/{name} 读-改-写只动 spec.modelAccess（404/405 → PATCH merge-patch 兜底）
 *   GET  model-access-tables（404 / CRD 未装 → supported=false，隐藏表 chips）
 *
 * UI 契约（对齐插件 ModelAccessEditor）：
 *   - (provider, model) 成对必填：不完整对行内红字 + 门住保存；
 *   - spawn/CLI inherit=true → 本地 entries 不生效（提示行替代行列表）；
 *   - table = TextInput + 清单 chips 快捷填充（CR 里的表名可能不在清单，不用会丢值的 Select）；
 *   - 非 L1 或服务端 allLocked（全部面 canEdit=false）→ 只读（保存禁用）；
 *   - 未配置 modelAccess = fail-closed 全锁（空态提示）。
 *
 * 行级子组件活性：ArkTS ForEach 同 key 保留子组件不刷数据（数组项变更键值未变 →
 * 不渲染）+ @State 观察不到嵌套属性赋值 → 每行（pair/cli/scope）的输入态由子组件
 * 自持 @State，击键只重渲行自身（焦点不失、不完整对红字实时）；父级模型经回调链
 * copy-replace 同步（永不在原对象上改），保存载荷与 dirty 判定始终一致。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { immersiveControl } from '../../theme/Immersive';
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { connLabel } from '../../services/ConnectionStore';
import { describeAtError } from '../../services/ConnectionService';
import {
  ModelAccessPair,
  MaCliAccess,
  MaScope,
  nextMaUid,
  buildModelAccessPayload,
  incompletePairCount,
  getHumanModelAccess,
  saveHumanModelAccess,
  listModelAccessTables
} from '../../services/AtModelAccess';
import { ModelUnionState, loadModelUnion, providerForModel } from '../../services/ModelUnion';
import { ProviderOption, modelOptionsForProvider, keepModelForProvider } from '../../services/ModelDraft';
import { WorkerInfo } from '../../services/team/teamTypes';
import { DialogFrame } from '../DialogFrame';
import { hostContext } from '../../services/HostContext';

// 深拷贝（保 uid）：基线与重置都从副本取，行实例从独立副本初始化
function cloneMaPair(p: ModelAccessPair): ModelAccessPair {
  const np: ModelAccessPair = new ModelAccessPair();
  np.uid = p.uid;
  np.provider = p.provider;
  np.model = p.model;
  return np;
}

function cloneMaCli(c: MaCliAccess): MaCliAccess {
  const nc: MaCliAccess = new MaCliAccess();
  nc.uid = c.uid;
  nc.cli = c.cli;
  nc.inherit = c.inherit;
  nc.entries = c.entries.map((p: ModelAccessPair): ModelAccessPair => cloneMaPair(p));
  return nc;
}

function cloneMaScope(s: MaScope): MaScope {
  const ns: MaScope = new MaScope();
  ns.uid = s.uid;
  ns.role = s.role;
  ns.table = s.table;
  ns.spawnInherit = s.spawnInherit;
  ns.mainEntries = s.mainEntries.map((p: ModelAccessPair): ModelAccessPair => cloneMaPair(p));
  ns.spawnEntries = s.spawnEntries.map((p: ModelAccessPair): ModelAccessPair => cloneMaPair(p));
  ns.clis = s.clis.map((c: MaCliAccess): MaCliAccess => cloneMaCli(c));
  return ns;
}

function cloneMaScopes(list: MaScope[]): MaScope[] {
  return list.map((s: MaScope): MaScope => cloneMaScope(s));
}

// 成对行：自持 provider/model 选择态（Provider → Model 两级 Select，
// 候选 = 模型并集，modelOptionsForProvider/keepModelForProvider 复用模型
// 选择器草稿纯函数），每次点选向父级 copy-replace 回推
@Component
struct MaPairRow {
  // 初值仅在 aboutToAppear 读一次（稳定 key，行实例存活期内不切换）
  initPair: ModelAccessPair = new ModelAccessPair();
  // 模型并集（宿主快照；宿主未自载 = 空，弹窗内 loadModelUnion 补载后
  // 父级 @State 换引用 → @Prop 单向同步下行；普通成员只在创建时赋值、
  // 收不到后到的并集）。选项列表按当前值每帧计算，不缓存
  @Prop modelUnion: ModelUnionState = new ModelUnionState();
  @Prop isDark: boolean = false;
  onPair: (p: ModelAccessPair) => void = (): void => {};
  onRemove: () => void = (): void => {};

  @State provider: string = '';
  @State model: string = '';

  aboutToAppear(): void {
    this.provider = this.initPair.provider;
    this.model = this.initPair.model;
  }

  private bad(): boolean {
    return this.provider.trim().length === 0 || this.model.trim().length === 0;
  }

  private push(): void {
    const p: ModelAccessPair = new ModelAccessPair();
    p.uid = this.initPair.uid;
    p.provider = this.provider;
    p.model = this.model;
    this.onPair(p);
  }

  // 目录空（并集未加载 / 全不可用）→ 下拉禁用（弹窗顶部灰条提示）
  private catalogEmpty(): boolean {
    return this.modelUnion.providerNames.length === 0 && this.modelUnion.candidates.length === 0;
  }

  // Provider 目录（modelOptionsForProvider / keepModelForProvider 入参）：
  // 真实 provider = providerNames（models = 归属该 provider 的候选，网关
  // alias 归属 providerForModel 1:1 插件 modelsByProvider 口径）；另附
  // catchall 组（models = 无归属候选）——「空/未知 Provider = 全量候选」
  // 覆盖 SGLang 在服 + 在用模型（插件无归属映射 = 不过滤同款）
  private providerData(): ProviderOption[] {
    const u: ModelUnionState = this.modelUnion;
    const out: ProviderOption[] = [];
    for (const p of u.providerNames) {
      const opt: ProviderOption = new ProviderOption();
      opt.name = p;
      const arr: string[] = [];
      for (const m of u.candidates) {
        if (providerForModel(u.gatewayOptions, m) === p) {
          arr.push(m);
        }
      }
      opt.models = arr;
      out.push(opt);
    }
    const rest: ProviderOption = new ProviderOption();
    rest.name = '\u0000ma-catchall';
    const restArr: string[] = [];
    for (const m of u.candidates) {
      let hit: boolean = false;
      for (const o of out) {
        if (o.models.indexOf(m) >= 0) {
          hit = true;
          break;
        }
      }
      if (!hit) {
        restArr.push(m);
      }
    }
    rest.models = restArr;
    out.push(rest);
    return out;
  }

  // Provider 下拉候选 = providerNames；历史值不在列表（已离服）→ 置顶
  // 保留可显示（不改写用户值）
  private providerList(): string[] {
    const out: string[] = [];
    if (this.provider.length > 0 && this.modelUnion.providerNames.indexOf(this.provider) < 0) {
      out.push(this.provider);
    }
    for (const p of this.modelUnion.providerNames) {
      if (out.indexOf(p) < 0) {
        out.push(p);
      }
    }
    return out;
  }

  // Model 下拉候选 = modelOptionsForProvider（空 Provider = 全量）；
  // 历史值不在列表（已离服）→ 置顶（ModelSettingsFields 同款）
  private modelList(): string[] {
    const base: string[] = modelOptionsForProvider(this.providerData(), this.provider);
    const out: string[] = [];
    if (this.model.length > 0 && base.indexOf(this.model) < 0) {
      out.push(this.model);
    }
    for (const m of base) {
      if (out.indexOf(m) < 0) {
        out.push(m);
      }
    }
    return out;
  }

  private providerOptions(): SelectOption[] {
    return this.providerList().map((v: string): SelectOption => {
      return { value: v };
    });
  }

  private modelOptions(): SelectOption[] {
    return this.modelList().map((v: string): SelectOption => {
      return { value: v };
    });
  }

  private onProviderPick(index: number): void {
    const list: string[] = this.providerList();
    const next: string = index >= 0 && index < list.length ? list[index] : '';
    this.provider = next;
    // 成对不变量（ModelSettingsFields keepModelForProvider 同款）：换
    // Provider 后旧模型若不属于新 Provider → 清空（不悄悄保留）
    this.model = keepModelForProvider(this.providerData(), next, this.model);
    this.push();
  }

  private onModelPick(index: number): void {
    const list: string[] = this.modelList();
    this.model = index >= 0 && index < list.length ? list[index] : '';
    this.push();
  }

  // 候选空时的占位盒（Select 空选项列表不渲染，对齐 CodingCliPanel 口径）
  @Builder
  pairFieldPlaceholder(text: string, marginLeft: number) {
    Text(text)
      .fontSize(UiTokens.fsSecondary)
      .fontColor($r('app.color.placeholder'))
      .backgroundColor($r('app.color.card_surface'))
      .borderRadius(10)
      .height(36)
      .layoutWeight(1)
      .margin({ left: marginLeft })
      .padding({ left: 10, right: 10 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  build() {
    Column({ space: 4 }) {
      Row() {
        if (this.providerList().length > 0) {
          Select(this.providerOptions())
            .value(this.provider.length > 0 ? this.provider : t($r('app.string.at_ma_provider_ph')))
            .font({ size: UiTokens.fsSecondary })
            .fontColor($r('app.color.text_primary_strong'))
            .optionFont({ size: UiTokens.fsSecondary })
            .backgroundColor($r('app.color.card_surface'))
            .borderRadius(10)
            .height(36)
            .layoutWeight(1)
            .enabled(!this.catalogEmpty())
            .onSelect((index: number): void => {
              this.onProviderPick(index);
            })
        } else {
          this.pairFieldPlaceholder(t($r('app.string.at_ma_provider_ph')), 0)
        }
        if (this.modelList().length > 0) {
          Select(this.modelOptions())
            .value(this.model.length > 0 ? this.model : t($r('app.string.at_ma_model_ph')))
            .font({ size: UiTokens.fsSecondary })
            .fontColor($r('app.color.text_primary_strong'))
            .optionFont({ size: UiTokens.fsSecondary })
            .backgroundColor($r('app.color.card_surface'))
            .borderRadius(10)
            .height(36)
            .layoutWeight(1)
            .margin({ left: 8 })
            .enabled(!this.catalogEmpty())
            .onSelect((index: number): void => {
              this.onModelPick(index);
            })
        } else {
          this.pairFieldPlaceholder(t($r('app.string.at_ma_model_ph')), 8)
        }
        Row() {
          Image($r('app.media.x'))
            .width(14)
            .height(14)
            .fillColor($r('app.color.status_error'))
        }
        .width(32)
        .height(32)
        .justifyContent(FlexAlign.Center)
        .margin({ left: 4 })
        .onClick((): void => {
          this.onRemove();
        })
      }
      .width('100%')
      if (this.bad()) {
        Text(t($r('app.string.at_ma_pair_bad')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
      }
    }
    .width('100%')
  }
}

// 单 CLI 授权行：自持 CLI 名 / inherit / entries 结构态
@Component
struct MaCliRow {
  initCli: MaCliAccess = new MaCliAccess();
  // 模型并集（透传给 entries 成对行 Select；@Prop 收父级后到的并集）
  @Prop modelUnion: ModelUnionState = new ModelUnionState();
  @Prop isDark: boolean = false;
  onCli: (c: MaCliAccess) => void = (): void => {};
  onRemove: () => void = (): void => {};

  @State cliName: string = '';
  @State inherit: boolean = false;
  @State entries: ModelAccessPair[] = [];

  aboutToAppear(): void {
    this.cliName = this.initCli.cli;
    this.inherit = this.initCli.inherit;
    this.entries = this.initCli.entries.slice();
  }

  private pushCli(): void {
    const c: MaCliAccess = new MaCliAccess();
    c.uid = this.initCli.uid;
    c.cli = this.cliName;
    c.inherit = this.inherit;
    c.entries = this.entries.slice();
    this.onCli(c);
  }

  private pairChanged(np: ModelAccessPair): void {
    const arr: ModelAccessPair[] = this.entries.slice();
    for (let i = 0; i < arr.length; i++) {
      if (arr[i].uid === np.uid) {
        arr[i] = np;
        break;
      }
    }
    this.entries = arr;
    this.pushCli();
  }

  private pairRemoved(uid: number): void {
    this.entries = this.entries.filter((p: ModelAccessPair): boolean => p.uid !== uid);
    this.pushCli();
  }

  private addPair(): void {
    const p: ModelAccessPair = new ModelAccessPair();
    p.uid = nextMaUid();
    this.entries = this.entries.concat([p]);
    this.pushCli();
  }

  build() {
    Column({ space: 8 }) {
      Row() {
        TextInput({ placeholder: t($r('app.string.at_ma_cli_ph')), text: this.cliName })
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .placeholderColor($r('app.color.placeholder'))
          .backgroundColor($r('app.color.card_surface'))
          .borderRadius(10)
          .padding({ left: 10, right: 10 })
          .height(36)
          .layoutWeight(1)
          .onChange((v: string): void => {
            this.cliName = v;
            this.pushCli();
          })
        Toggle({ type: ToggleType.Switch, isOn: this.inherit })
          .switchPointColor(accentColor(this.isDark))
          .selectedColor(accentColor(this.isDark))
          .margin({ left: 8 })
          .onChange((on: boolean): void => {
            this.inherit = on;
            this.pushCli();
          })
        Row() {
          Image($r('app.media.x'))
            .width(14)
            .height(14)
            .fillColor($r('app.color.status_error'))
        }
        .width(32)
        .height(32)
        .justifyContent(FlexAlign.Center)
        .margin({ left: 4 })
        .onClick((): void => {
          this.onRemove();
        })
      }
      .width('100%')
      if (this.inherit) {
        Text(t($r('app.string.at_ma_inherit')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      } else {
        ForEach(this.entries, (p: ModelAccessPair): void => {
          MaPairRow({
            initPair: p,
            modelUnion: this.modelUnion,
            isDark: this.isDark,
            onPair: (np: ModelAccessPair): void => {
              this.pairChanged(np);
            },
            onRemove: (): void => {
              this.pairRemoved(p.uid);
            }
          })
        }, (p: ModelAccessPair): string => `p${p.uid}`)
        Row() {
          Button(t($r('app.string.at_ma_add')))
            .type(ButtonType.Normal)
            .height(26)
            .padding({ left: 10, right: 10 })
            .borderRadius(13)
            .fontSize(UiTokens.fsChip)
            .fontColor(Color.White)
            .backgroundColor(accentColor(this.isDark))
            .systemMaterial(immersiveControl())
            .onClick((): void => {
              this.addPair();
            })
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding(10)
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(10)
  }
}

// scope 块：自持 role/table/各授权面结构态；table 用输入框 + 清单 chips 快捷填充
@Component
struct MaScopeBlock {
  initScope: MaScope = new MaScope();
  // 共享表清单（对话框加载一次；空 = CRD 未装，隐藏 chips）
  tables: string[] = [];
  // 模型并集（透传给成对行 / CLI 行 Select；@Prop 收父级后到的并集）
  @Prop modelUnion: ModelUnionState = new ModelUnionState();
  @Prop isDark: boolean = false;
  onScope: (s: MaScope) => void = (): void => {};
  onRemove: () => void = (): void => {};

  @State role: string = '';
  @State table: string = '';
  @State mainEntries: ModelAccessPair[] = [];
  @State spawnInherit: boolean = false;
  @State spawnEntries: ModelAccessPair[] = [];
  @State clis: MaCliAccess[] = [];

  aboutToAppear(): void {
    this.role = this.initScope.role;
    this.table = this.initScope.table;
    this.mainEntries = this.initScope.mainEntries.slice();
    this.spawnInherit = this.initScope.spawnInherit;
    this.spawnEntries = this.initScope.spawnEntries.slice();
    this.clis = this.initScope.clis.slice();
  }

  private pushScope(): void {
    const s: MaScope = new MaScope();
    s.uid = this.initScope.uid;
    s.role = this.role;
    s.table = this.table;
    s.mainEntries = this.mainEntries.slice();
    s.spawnInherit = this.spawnInherit;
    s.spawnEntries = this.spawnEntries.slice();
    s.clis = this.clis.slice();
    this.onScope(s);
  }

  private mainPairChanged(np: ModelAccessPair): void {
    const arr: ModelAccessPair[] = this.mainEntries.slice();
    for (let i = 0; i < arr.length; i++) {
      if (arr[i].uid === np.uid) {
        arr[i] = np;
        break;
      }
    }
    this.mainEntries = arr;
    this.pushScope();
  }

  private mainPairRemoved(uid: number): void {
    this.mainEntries = this.mainEntries.filter((p: ModelAccessPair): boolean => p.uid !== uid);
    this.pushScope();
  }

  private addMainPair(): void {
    const p: ModelAccessPair = new ModelAccessPair();
    p.uid = nextMaUid();
    this.mainEntries = this.mainEntries.concat([p]);
    this.pushScope();
  }

  private spawnPairChanged(np: ModelAccessPair): void {
    const arr: ModelAccessPair[] = this.spawnEntries.slice();
    for (let i = 0; i < arr.length; i++) {
      if (arr[i].uid === np.uid) {
        arr[i] = np;
        break;
      }
    }
    this.spawnEntries = arr;
    this.pushScope();
  }

  private spawnPairRemoved(uid: number): void {
    this.spawnEntries = this.spawnEntries.filter((p: ModelAccessPair): boolean => p.uid !== uid);
    this.pushScope();
  }

  private addSpawnPair(): void {
    const p: ModelAccessPair = new ModelAccessPair();
    p.uid = nextMaUid();
    this.spawnEntries = this.spawnEntries.concat([p]);
    this.pushScope();
  }

  private cliChanged(nc: MaCliAccess): void {
    const arr: MaCliAccess[] = this.clis.slice();
    for (let i = 0; i < arr.length; i++) {
      if (arr[i].uid === nc.uid) {
        arr[i] = nc;
        break;
      }
    }
    this.clis = arr;
    this.pushScope();
  }

  private cliRemoved(uid: number): void {
    this.clis = this.clis.filter((c: MaCliAccess): boolean => c.uid !== uid);
    this.pushScope();
  }

  private addCli(): void {
    const c: MaCliAccess = new MaCliAccess();
    c.uid = nextMaUid();
    this.clis = this.clis.concat([c]);
    this.pushScope();
  }

  @Builder
  sectionLabel(key: Resource) {
    Text(t(key))
      .fontSize(UiTokens.fsSecondary)
      .fontColor($r('app.color.text_tertiary'))
      .width('100%')
  }

  @Builder
  addPairBtn(label: Resource, onAdd: () => void) {
    Row() {
      Button(t(label))
        .type(ButtonType.Normal)
        .height(26)
        .padding({ left: 10, right: 10 })
        .borderRadius(13)
        .fontSize(UiTokens.fsChip)
        .fontColor(Color.White)
        .backgroundColor(accentColor(this.isDark))
        .systemMaterial(immersiveControl())
        .onClick(onAdd)
    }
    .width('100%')
    .margin({ top: 6 })
  }

  build() {
    Column({ space: 10 }) {
      Row() {
        Text(t($r('app.string.at_ma_scope_label')))
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
        Row() {
          Image($r('app.media.trash_2'))
            .width(14)
            .height(14)
            .fillColor($r('app.color.status_error'))
        }
        .width(32)
        .height(32)
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.onRemove();
        })
      }
      .width('100%')
      TextInput({ placeholder: t($r('app.string.at_ma_role_ph')), text: this.role })
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.card_surface'))
        .borderRadius(10)
        .padding({ left: 10, right: 10 })
        .height(36)
        .width('100%')
        .onChange((v: string): void => {
          this.role = v;
          this.pushScope();
        })
      TextInput({ placeholder: t($r('app.string.at_ma_table_ph')), text: this.table })
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.card_surface'))
        .borderRadius(10)
        .padding({ left: 10, right: 10 })
        .height(36)
        .width('100%')
        .onChange((v: string): void => {
          this.table = v;
          this.pushScope();
        })
      if (this.tables.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.tables, (tb: string): void => {
            Row() {
              Text(tb)
                .fontSize(UiTokens.fsChip)
                .fontColor(this.table === tb ? Color.White : $r('app.color.text_secondary'))
            }
            .margin({ right: 6, bottom: 6 })
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .borderRadius(UiTokens.chipRadius)
            .backgroundColor(this.table === tb ? accentColor(this.isDark) : $r('app.color.card_bg'))
            .onClick((): void => {
              this.table = tb;
              this.pushScope();
            })
          }, (tb: string): string => `tb:${tb}`)
        }
        .width('100%')
      }
      this.sectionLabel($r('app.string.at_ma_main'))
      ForEach(this.mainEntries, (p: ModelAccessPair): void => {
        MaPairRow({
          initPair: p,
          modelUnion: this.modelUnion,
          isDark: this.isDark,
          onPair: (np: ModelAccessPair): void => {
            this.mainPairChanged(np);
          },
          onRemove: (): void => {
            this.mainPairRemoved(p.uid);
          }
        })
      }, (p: ModelAccessPair): string => `m${p.uid}`)
      this.addPairBtn($r('app.string.at_ma_add'), (): void => {
        this.addMainPair();
      })
      Row() {
        Text(t($r('app.string.at_ma_spawn')))
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.spawnInherit })
          .switchPointColor(accentColor(this.isDark))
          .selectedColor(accentColor(this.isDark))
          .onChange((on: boolean): void => {
            this.spawnInherit = on;
            this.pushScope();
          })
      }
      .width('100%')
      if (this.spawnInherit) {
        Text(t($r('app.string.at_ma_inherit')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      } else {
        ForEach(this.spawnEntries, (p: ModelAccessPair): void => {
          MaPairRow({
            initPair: p,
            modelUnion: this.modelUnion,
            isDark: this.isDark,
            onPair: (np: ModelAccessPair): void => {
              this.spawnPairChanged(np);
            },
            onRemove: (): void => {
              this.spawnPairRemoved(p.uid);
            }
          })
        }, (p: ModelAccessPair): string => `sp${p.uid}`)
        this.addPairBtn($r('app.string.at_ma_add'), (): void => {
          this.addSpawnPair();
        })
      }
      this.sectionLabel($r('app.string.at_ma_cli'))
      ForEach(this.clis, (c: MaCliAccess): void => {
        MaCliRow({
          initCli: c,
          modelUnion: this.modelUnion,
          isDark: this.isDark,
          onCli: (nc: MaCliAccess): void => {
            this.cliChanged(nc);
          },
          onRemove: (): void => {
            this.cliRemoved(c.uid);
          }
        })
      }, (c: MaCliAccess): string => `c${c.uid}`)
      this.addPairBtn($r('app.string.at_ma_add_cli'), (): void => {
        this.addCli();
      })
    }
    .width('100%')
    .padding(UiTokens.cardPad)
    .backgroundColor($r('app.color.card_bg'))
    .borderRadius(UiTokens.cardRadius)
  }
}

// 人员模型授权大弹窗：scopes 编辑 + 保存（L1 且非 allLocked 才放行）
@Component
export struct ManageModelAccessDialog {
  conn: AtConnection | null = null;
  // 人 CR 名（wire 键）
  name: string = '';
  // 显示名（仅标题）
  displayName: string = '';
  // 仅 L1 管理员可保存；false = 只读
  isL1: boolean = false;
  // 在服 Worker 已用模型（自载模型并集时的 used 集合）
  workers: WorkerInfo[] = [];
  onClose: () => void = (): void => {};
  // 保存成功后的页面级静默重取
  onSaved: () => void = (): void => {};

  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  @State scopes: MaScope[] = [];
  @State baseline: MaScope[] = [];
  @State baselineJson: string = '';
  @State tables: string[] = [];
  @State allLocked: boolean = false;
  @State loading: boolean = true;
  @State saving: boolean = false;
  @State failText: string = '';
  // 重置代：并入 scope 块 key → 整块重建、行从基线副本重新初始化
  @State resetRev: number = 0;
  // Provider/Model 下拉数据源：宿主页并集；宿主页为空时自载 loadModelUnion
  @State modelUnion: ModelUnionState = new ModelUnionState();
  @State unionLoaded: boolean = false;
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    void this.load();
    const u: ModelUnionState = this.modelUnion;
    if (u.providerNames.length > 0 || u.candidates.length > 0) {
      this.unionLoaded = true;
    } else {
      void this.loadUnion();
    }
  }

  aboutToDisappear(): void {
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.name.length === 0) {
      this.loading = false;
      return;
    }
    try {
      const v = await getHumanModelAccess(c, this.name);
      this.scopes = v.scopes;
      this.baseline = cloneMaScopes(v.scopes);
      this.baselineJson = JSON.stringify(buildModelAccessPayload(v.scopes));
      this.allLocked = v.allLocked;
      try {
        const tb = await listModelAccessTables(c);
        this.tables = tb.tables;
      } catch (e) {
        // 表清单失败不阻塞编辑（内联 entries 仍可用）
        this.tables = [];
      }
      this.failText = '';
    } catch (e) {
      this.failText = describeAtError(connLabel(c), e instanceof Error ? e : new Error(String(e)));
    }
    this.loading = false;
  }

  // 宿主页并集为空时自载模型并集（loadModelUnion 内部 try/catch，永不抛）
  private async loadUnion(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.unionLoaded = true;
      return;
    }
    const used: string[] = [];
    for (const w of this.workers) {
      const m: string = w.model.trim();
      if (m.length > 0) {
        used.push(m);
      }
    }
    this.modelUnion = await loadModelUnion(c, used);
    this.unionLoaded = true;
  }

  // 目录为空 = provider 与候选均无（两 Select 禁用 + 顶部提示）
  private catalogEmpty(): boolean {
    return this.modelUnion.providerNames.length === 0 && this.modelUnion.candidates.length === 0;
  }

  private dirty(): boolean {
    return JSON.stringify(buildModelAccessPayload(this.scopes)) !== this.baselineJson;
  }

  private pairIssueCount(): number {
    let n: number = 0;
    for (const s of this.scopes) {
      n += incompletePairCount(s.mainEntries);
      if (!s.spawnInherit) {
        n += incompletePairCount(s.spawnEntries);
      }
      for (const c of s.clis) {
        if (!c.inherit) {
          n += incompletePairCount(c.entries);
        }
      }
    }
    return n;
  }

  private canSave(): boolean {
    return this.isL1 && !this.allLocked && !this.loading && !this.saving &&
      this.dirty() && this.pairIssueCount() === 0;
  }

  // 按 uid 定位替换（不用 ForEach 闭包捕获的下标：删前序 scope 后下标陈旧）
  private scopeChanged(s: MaScope): void {
    const arr: MaScope[] = this.scopes.slice();
    for (let i = 0; i < arr.length; i++) {
      if (arr[i].uid === s.uid) {
        arr[i] = s;
        break;
      }
    }
    this.scopes = arr;
  }

  private scopeRemoved(uid: number): void {
    this.scopes = this.scopes.filter((s: MaScope): boolean => s.uid !== uid);
  }

  private addScope(): void {
    const s: MaScope = new MaScope();
    s.uid = nextMaUid();
    this.scopes = this.scopes.concat([s]);
  }

  private reset(): void {
    this.scopes = cloneMaScopes(this.baseline);
    this.resetRev++;
  }

  private async doSave(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || !this.canSave()) {
      return;
    }
    this.saving = true;
    try {
      const payload: Record<string, Object> | null = buildModelAccessPayload(this.scopes);
      await saveHumanModelAccess(c, this.name, payload);
      this.baseline = cloneMaScopes(this.scopes);
      this.baselineJson = JSON.stringify(payload);
      this.failText = '';
      this.onSaved();
      this.onClose();
    } catch (e) {
      this.failText = describeAtError(connLabel(c), e instanceof Error ? e : new Error(String(e)));
    }
    this.saving = false;
  }

  private titleOf(): string {
    const base: string = this.displayName.length > 0 ? `${this.displayName} (${this.name})` : this.name;
    return base.length > 0 ? base : t($r('app.string.at_ma_title'));
  }

  build() {
    DialogFrame({
      title: this.titleOf(),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.contentBuilder();
      },
      actions: (): void => {
        this.actionsBuilder();
      }
    })
  }

  @Builder
  contentBuilder() {
    if (this.loading) {
      Column() {
        Text(t($r('app.string.common_loading')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      .height(160)
      .justifyContent(FlexAlign.Center)
    } else {
      Column({ space: 12 }) {
        if (!this.isL1) {
          Text(t($r('app.string.at_ma_not_admin')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        }
        if (this.allLocked) {
          Text(t($r('app.string.at_ma_all_locked')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
        }
        if (this.unionLoaded && this.catalogEmpty()) {
          Text(t($r('app.string.at_ma_catalog_unavail')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.neutral_soft_bg'))
            .borderRadius(6)
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .width('100%')
        }
        ForEach(this.scopes, (s: MaScope): void => {
          MaScopeBlock({
            initScope: s,
            tables: this.tables,
            isDark: this.isDark,
            modelUnion: this.modelUnion,
            onScope: (ns: MaScope): void => {
              this.scopeChanged(ns);
            },
            onRemove: (): void => {
              this.scopeRemoved(s.uid);
            }
          })
        }, (s: MaScope): string => `s${s.uid}:${this.resetRev}`)
        if (this.scopes.length === 0) {
          Text(t($r('app.string.at_ma_empty')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 8, bottom: 8 })
        }
        Row() {
          Button(t($r('app.string.at_ma_add_scope')))
            .type(ButtonType.Normal)
            .height(26)
            .padding({ left: 10, right: 10 })
            .borderRadius(13)
            .fontSize(UiTokens.fsChip)
            .fontColor(Color.White)
            .backgroundColor(accentColor(this.isDark))
            .systemMaterial(immersiveControl())
            .onClick((): void => {
              this.addScope();
            })
        }
        .width('100%')
        if (this.failText.length > 0) {
          Text(this.failText)
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.status_error'))
            .width('100%')
        }
      }
      .width('100%')
    }
  }

  @Builder
  actionsBuilder() {
    Row({ space: 10 }) {
      if (this.dirty()) {
        Row() {
          Text(t($r('app.string.at_manage_reset')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
            .textAlign(TextAlign.Center)
        }
        .height(44)
        .padding({ left: 16, right: 16 })
        .borderRadius(22)
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.card_bg'))
        .onClick((): void => {
          this.reset();
        })
      }
      Row() {
        Text(this.saving ? t($r('app.string.at_manage_saving')) : t($r('app.string.common_save')))
          .fontSize(UiTokens.fsBody)
          .fontColor(Color.White)
          .textAlign(TextAlign.Center)
      }
      .layoutWeight(1)
      .height(44)
      .borderRadius(22)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(accentColor(this.isDark))
      .opacity(this.canSave() ? 1 : 0.5)
      .onClick((): void => {
        void this.doSave();
      })
    }
    .width('100%')
  }
}
