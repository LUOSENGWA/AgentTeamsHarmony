/*
 * 模型页 · Provider 表单半模态（拆分自 ModelsPage provSheet/provForm）：
 * 自持 provider 草稿态与保存；openProvSheet 的草稿构建移入 aboutToAppear
 * （editing 普通字段传入，避开 @Prop 深拷贝），保存结果经 onSaved（壳回读刷新）
 * / onClose（壳关面板）回调接线，竞态门控仍由壳 SheetGate 持有。
 */
import { LengthMetrics } from '@kit.ArkUI';
import { AtConnection } from '../../services/ConnectionStore';
import {
  saveGatewayProvider,
  GatewayProviderRow,
  ProviderPayload,
  GatewayMutationResult
} from '../../services/AtModels';
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { immersiveControl } from '../../theme/Immersive';
import { DialogFrame } from '../DialogFrame';
import { showToast } from '../PromptUtil';
import { modelsFormLabel, modelsFormInput } from './ModelsFormBits';

@Component
export struct ModelsProviderSheet {
  // 编辑源行（null = 创建）；开面板时读取一次构建草稿
  editing: GatewayProviderRow | null = null;
  conn: AtConnection | null = null;
  @Prop isDark: boolean = false;
  @State provName: string = '';
  @State provType: string = 'openai';
  @State provProtocol: string = 'openai/v1';
  @State provTokens: string = '';
  @State provBaseUrl: string = '';
  @State provPathPrefix: string = '';
  @State provMapping: string = '';
  @State provFailover: boolean = false;
  @State provHcModel: string = '';
  @State provBusy: boolean = false;
  onClose: () => void = (): void => {};
  onSaved: () => void = (): void => {};
  private readonly PROV_TYPES: string[] = [
    'openai', 'azure', 'claude', 'qwen', 'deepseek', 'gemini', 'groq', 'grok',
    'openrouter', 'ollama', 'vllm', 'moonshot', 'baichuan', 'yi', 'zhipuai', 'baidu',
    'hunyuan', 'stepfun', 'minimax', 'spark', 'mistral', 'cohere', 'doubao',
    'together-ai', 'github', 'bedrock', 'vertex', 'cloudflare', 'coze'
  ];
  private readonly PROTOCOLS: string[] = ['openai/v1', 'original'];

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  aboutToAppear(): void {
    const editing: GatewayProviderRow | null = this.editing;
    if (editing !== null) {
      this.provName = editing.name;
      this.provType = editing.type;
      this.provProtocol = editing.protocol;
      this.provTokens = '';
      this.provBaseUrl = editing.baseUrl;
      this.provPathPrefix = editing.pathPrefix;
      const lines: string[] = [];
      for (const k of Object.keys(editing.mapping)) {
        lines.push(`${k}=${editing.mapping[k]}`);
      }
      this.provMapping = lines.join('\n');
      this.provFailover = editing.failoverEnabled;
      this.provHcModel = editing.healthCheckModel;
    } else {
      this.provName = '';
      this.provType = 'openai';
      this.provProtocol = 'openai/v1';
      this.provTokens = '';
      this.provBaseUrl = '';
      this.provPathPrefix = '';
      this.provMapping = '';
      this.provFailover = false;
      this.provHcModel = '';
    }
  }

  private provPayload(): ProviderPayload | null {
    const editing: GatewayProviderRow | null = this.editing;
    const name: string = this.provName.trim();
    if (name.length === 0) {
      this.toast(t($r('app.string.at_models_name_required')));
      return null;
    }
    const tokens: string[] = this.provTokens.split('\n').map((s: string): string => s.trim())
      .filter((s: string): boolean => s.length > 0);
    if (editing === null && tokens.length === 0) {
      this.toast(t($r('app.string.at_models_token_required')));
      return null;
    }
    const mapping: Record<string, string> = {};
    for (const raw of this.provMapping.split('\n')) {
      const line: string = raw.trim();
      if (line.length === 0) {
        continue;
      }
      const i: number = line.indexOf('=');
      if (i <= 0) {
        continue;
      }
      mapping[line.slice(0, i).trim()] = line.slice(i + 1).trim();
    }
    const p: ProviderPayload = new ProviderPayload();
    p.name = name;
    p.type = this.provType;
    p.protocol = this.provProtocol;
    p.tokens = tokens;
    p.baseUrl = this.provBaseUrl.trim();
    p.pathPrefix = this.provPathPrefix.trim();
    p.mapping = mapping;
    p.failover = this.provFailover;
    p.healthCheckModel = this.provHcModel.trim();
    return p;
  }

  private saveProv(): void {
    const c: AtConnection | null = this.conn;
    if (c === null || this.provBusy) {
      return;
    }
    const p: ProviderPayload | null = this.provPayload();
    if (p === null) {
      return;
    }
    this.provBusy = true;
    const editing: GatewayProviderRow | null = this.editing;
    saveGatewayProvider(c, p, editing !== null).then((res: GatewayMutationResult): void => {
      this.provBusy = false;
      if (res.ok) {
        this.onClose();
        this.toast(editing !== null
          ? tf($r('app.string.at_models_prov_updated'), p.name)
          : tf($r('app.string.at_models_prov_created'), p.name));
        this.onSaved();
      } else {
        this.toast(res.failText.length > 0 ? res.failText
          : (editing !== null ? t($r('app.string.at_models_prov_update_fail')) : t($r('app.string.at_models_prov_create_fail'))));
      }
    }).catch((e: Error): void => {
      this.provBusy = false;
      this.toast(e instanceof Error ? e.message : String(e));
    });
  }

  @Builder
  provForm() {
    Column() {
      modelsFormLabel($r('app.string.common_name'),
        this.editing !== null ? t($r('app.string.at_models_name_ro')) : '')
      TextInput({ placeholder: 'deepseek-cloud', text: this.provName })
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.card_surface'))
        .borderRadius(10)
        .padding({ left: 12, right: 12 })
        .enabled(this.editing === null)
        .onChange((v: string): void => {
          this.provName = v;
        })
      // 类型 + 协议同行两列（插件 flex 1/1、gap 10）；
      // 插件为可搜索 Select（29 个类型）→ 原生 Select 下拉（单行字段，选项过多不适合 chip 铺开）
      Row({ space: 10 }) {
        Column() {
          modelsFormLabel($r('app.string.at_models_type'), '')
          Select(this.PROV_TYPES.map((v: string): SelectOption => {
            return { value: v };
          }))
            .value(this.provType)
            .selected(Math.max(0, this.PROV_TYPES.indexOf(this.provType)))
            .width('100%')
            .height(44)
            .font({ size: UiTokens.fsBody })
            .backgroundColor($r('app.color.card_surface'))
            .borderRadius(10)
            .onSelect((index: number, _v: string): void => {
              if (index >= 0 && index < this.PROV_TYPES.length) {
                this.provType = this.PROV_TYPES[index];
              }
            })
        }
        .layoutWeight(1)
        Column() {
          modelsFormLabel($r('app.string.at_models_protocol'), '')
          Select(this.PROTOCOLS.map((v: string): SelectOption => {
            return { value: v };
          }))
            .value(this.provProtocol)
            .selected(Math.max(0, this.PROTOCOLS.indexOf(this.provProtocol)))
            .width('100%')
            .height(44)
            .font({ size: UiTokens.fsBody })
            .backgroundColor($r('app.color.card_surface'))
            .borderRadius(10)
            .onSelect((index: number, _v: string): void => {
              if (index >= 0 && index < this.PROTOCOLS.length) {
                this.provProtocol = this.PROTOCOLS[index];
              }
            })
        }
        .layoutWeight(1)
      }
      .width('100%')
      Text(t(this.editing !== null
        ? $r('app.string.at_models_tokens_edit')
        : $r('app.string.at_models_tokens_create')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .margin({ top: 12, bottom: 6 })
      TextArea({ placeholder: 'sk-...', text: this.provTokens })
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.card_surface'))
        .borderRadius(10)
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .height(72)
        .onChange((v: string): void => {
          this.provTokens = v;
        })
      // Base URL + 路径前缀同行两列（插件 flex 1/1、gap 10）
      Row({ space: 10 }) {
        Column() {
          modelsFormLabel($r('app.string.at_models_baseurl'), '')
          modelsFormInput('https://api.deepseek.com', this.provBaseUrl, (v: string): void => {
            this.provBaseUrl = v;
          }, false)
        }
        .layoutWeight(1)
        Column() {
          modelsFormLabel($r('app.string.at_models_pathprefix'), '')
          modelsFormInput('/v1', this.provPathPrefix, (v: string): void => {
            this.provPathPrefix = v;
          }, false)
        }
        .layoutWeight(1)
      }
      .width('100%')
      modelsFormLabel($r('app.string.at_models_mapping'), '')
      TextArea({ placeholder: 'deepseek-v4-flash=deepseek-chat', text: this.provMapping })
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.card_surface'))
        .borderRadius(10)
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .height(60)
        .onChange((v: string): void => {
          this.provMapping = v;
        })
      // 令牌故障转移（插件同款单排：Switch + 标签 + 开启后内联输入框 w220；
      // 窄屏换行 = 插件 flexWrap: wrap）
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center, space: { main: LengthMetrics.vp(10), cross: LengthMetrics.vp(8) } }) {
        Toggle({ type: ToggleType.Switch, isOn: this.provFailover })
          .switchPointColor(accentColor(this.isDark))
          .selectedColor(accentColor(this.isDark))
          .onChange((on: boolean): void => {
            this.provFailover = on;
          })
        Text(t($r('app.string.at_models_failover')))
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
        if (this.provFailover) {
          TextInput({ placeholder: t($r('app.string.at_models_hc_model')), text: this.provHcModel })
            .width(220)
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
            .placeholderColor($r('app.color.placeholder'))
            .backgroundColor($r('app.color.card_surface'))
            .borderRadius(10)
            .padding({ left: 12, right: 12 })
            .onChange((v: string): void => {
              this.provHcModel = v;
            })
        }
      }
      .width('100%')
      .margin({ top: 14 })
    }
    .width('100%')
  }

  build() {
    // 草稿态（prov*）与保存路径在本组件 → frame 下推组件内；
    // 外壳经 moduleDialogOptions 传组件
    DialogFrame({
      title: t(this.editing !== null
        ? $r('app.string.at_models_prov_edit_title')
        : $r('app.string.at_models_prov_create_title')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.provForm();
      },
      actions: (): void => {
        this.provActions();
      }
    })
  }

  @Builder
  provActions() {
    Row() {
      Button(t($r('app.string.common_cancel')))
        .layoutWeight(1)
        .height(40)
        .borderRadius(10)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .systemMaterial(immersiveControl())
        .margin({ right: 10 })
        .onClick((): void => {
          this.onClose();
        })
      // 保存 busy 态：不写 .enabled（构建期禁用态会固化），saveProv 内实时拦截 + 降透明度
      Button(t(this.editing !== null ? $r('app.string.common_save') : $r('app.string.at_models_create')))
        .layoutWeight(1)
        .height(40)
        .borderRadius(10)
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
        .backgroundColor(accentColor(this.isDark))
        .systemMaterial(immersiveControl())
        .opacity(this.provBusy ? 0.5 : 1)
        .onClick((): void => {
          this.saveProv();
        })
    }
    .width('100%')
  }
}
