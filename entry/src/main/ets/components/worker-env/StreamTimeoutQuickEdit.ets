/*
 * StreamTimeoutQuickEdit.ets —— 流式超时快捷编辑（自 components/WorkerEnvPanel.ets
 * 行为保持拆出；struct 逐字搬迁，仅 ENV_HOT_FIELDS 改自
 * services/worker-env/envCore 引入，判据/预填/dirty/保存语义不变）。
 *
 * 只针对 QwenPaw 两个流式 env（QWENPAW_LLM_STREAM_FIRST_CONTENT_TIMEOUT /
 * QWENPAW_LLM_STREAM_IDLE_TIMEOUT）：保存 = 写 Worker spec llmStream* 覆盖
 * → Controller 对 qwenpaw 容器 PATCH /api/envs 热生效（无需重启）；清空 =
 * 清除覆盖（回继承）。数据源 = 容器 PID 1 runtime-env 实读（脱敏不覆盖）。
 * Web StreamTimeoutQuickEdit.tsx 1:1（上游 AgentTeams 1.2.5 #1306）。
 */
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../../theme/ThemeManager';
import { isDarkMode, accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { t } from '../../services/I18n';
import { AtConnection, loadConnectionSafe } from '../../services/ConnectionStore';
import {
  WorkerRuntimeEnvInfo, WorkerUpdatePayload, TeamMutResult,
  fetchWorkerRuntimeEnv, updateWorker
} from '../../services/AtTeam';
import {
  LlmTuningField, llmTuningFieldLabel, validateLlmTuningValue, pickEnvEffective
} from '../../services/LlmTuning';
import { hostContext } from '../../services/HostContext';
import { ENV_HOT_FIELDS } from '../../services/worker-env/envCore';

@Component
export struct StreamTimeoutQuickEdit {
  workerName: string = '';
  // L1 账号（controller token）→ 可保存；false 不渲染（Web l1 兜底层 1:1）
  l1: boolean = false;
  // 保存成功后回调（失效 admin 缓存，让列表侧同步刷新；Web onChanged 同）
  onChanged: () => void = (): void => {};

  // 按字段 key 存值（Web values/faseline Record[f.key] 1:1）
  @State values: Record<string, string> = {};
  @State baseline: Record<string, string> = {};
  @State loaded: boolean = false;
  @State saving: boolean = false;
  @State msgKind: string = '';   // '' | 'ok' | 'err'
  @State msgText: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  private conn: AtConnection | null = null;
  private cancelled: boolean = false;
  private themeListener: ThemeListener | null = null;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx);
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    void this.init();
  }

  aboutToDisappear(): void {
    this.cancelled = true;
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private async init(): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.conn = await loadConnectionSafe(ctx);
    if (!this.cancelled) {
      await this.load();
    }
  }

  // Web load 1:1：runtime-env（fresh=false, reveal=false）→ HOT 字段按
  // envKey 命中、value 非空、非 masked 才预填；失败也 loaded=true（Web
  // finally setLoaded(true) 同——重读钮可用、保存由 dirty 门兜底）
  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    try {
      const res: WorkerRuntimeEnvInfo | null =
        await fetchWorkerRuntimeEnv(c, this.workerName, false, false);
      if (this.cancelled) {
        return;
      }
      const envEff: Record<string, string> = res !== null ? pickEnvEffective(res.env) : {};
      const next: Record<string, string> = {};
      for (const f of ENV_HOT_FIELDS) {
        next[f.key] = envEff[f.key] ?? '';
      }
      this.values = next;
      this.baseline = next;
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      this.values = {};
      this.baseline = {};
    } finally {
      this.loaded = true;
    }
  }

  private setStreamValue(key: string, v: string): void {
    const next: Record<string, string> = {};
    for (const f of ENV_HOT_FIELDS) {
      next[f.key] = f.key === key ? v : (this.values[f.key] ?? '');
    }
    this.values = next;
  }

  // Web dirty 1:1（任一 HOT 字段 ≠ 基线）
  private dirtyStream(): boolean {
    for (const f of ENV_HOT_FIELDS) {
      if ((this.values[f.key] ?? '') !== (this.baseline[f.key] ?? '')) {
        return true;
      }
    }
    return false;
  }

  // Web invalid 1:1（按字段序取首个非法）
  private invalidStream(): string | null {
    for (const f of ENV_HOT_FIELDS) {
      const err: string | null = validateLlmTuningValue(this.values[f.key] ?? '');
      if (err !== null) {
        return err;
      }
    }
    return null;
  }

  // Web save 1:1：!l1 || saving 门 → patch 两键 trim → PUT llmFields →
  // fresh=true 回读推 values（baseline 不推进——保存后仍 dirty 属预期，
  // Web 同款）→ ok 提示 + onChanged
  private save(): void {
    if (!this.l1 || this.saving) {
      return;
    }
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const patch: Record<string, string> = {};
    for (const f of ENV_HOT_FIELDS) {
      patch[f.key] = (this.values[f.key] ?? '').trim();
    }
    this.saving = true;
    this.setMsg('', '');
    void this.doSave(c, patch);
  }

  private async doSave(c: AtConnection, patch: Record<string, string>): Promise<void> {
    try {
      const p: WorkerUpdatePayload = new WorkerUpdatePayload();
      p.llmFields = patch;
      const r: TeamMutResult = await updateWorker(c, this.workerName, p);
      if (this.cancelled) {
        return;
      }
      if (!r.ok) {
        this.setMsg('err', r.failText.length > 0 ? r.failText : t($r('app.string.at_env_save_failed')));
        return;
      }
      // 保存后实读一次真值（fresh=true 绕 120s 缓存），确认 hot-apply 生效
      const res: WorkerRuntimeEnvInfo | null =
        await fetchWorkerRuntimeEnv(c, this.workerName, true, false);
      if (this.cancelled) {
        return;
      }
      const envEff: Record<string, string> = res !== null ? pickEnvEffective(res.env) : {};
      const next: Record<string, string> = {};
      for (const f of ENV_HOT_FIELDS) {
        next[f.key] = envEff[f.key] ?? '';
      }
      this.values = next;
      this.setMsg('ok', t($r('app.string.at_env_stream_saved')));
      this.onChanged();
    } catch (e) {
      if (this.cancelled) {
        return;
      }
      this.setMsg('err', e instanceof Error ? e.message : t($r('app.string.at_env_save_failed')));
    } finally {
      this.saving = false;
    }
  }

  private setMsg(kind: string, text: string): void {
    this.msgKind = kind;
    this.msgText = text;
  }

  build() {
    // Web `if (!l1 || HOT_FIELDS.length === 0) return null` 1:1
    if (this.l1 && ENV_HOT_FIELDS.length > 0) {
      Column({ space: 6 }) {
        Text(t($r('app.string.at_env_stream_title')))
          .fontSize(UiTokens.fsCaption)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary_strong'))
        Row({ space: 8 }) {
          ForEach(ENV_HOT_FIELDS, (f: LlmTuningField): void => {
            Column({ space: 3 }) {
              Text(llmTuningFieldLabel(f))
                .fontSize(UiTokens.fsChip)
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .textAlign(TextAlign.Start)
              TextInput({ text: this.values[f.key] ?? '', placeholder: t($r('app.string.at_env_stream_ph')) })
                .type(InputType.Number)
                .fontFamily('HarmonyOS Sans Mono')
                .fontSize(UiTokens.fsCaption)
                .placeholderFont({ size: UiTokens.fsCaption })
                .height(40)
                .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                .backgroundColor($r('app.color.card_bg'))
                .borderRadius(6)
                .border({ width: 1, color: $r('app.color.line') })
                .fontColor($r('app.color.text_primary_strong'))
                .enabled(this.loaded && !this.saving)
                .onChange((v: string): void => {
                  this.setStreamValue(f.key, v);
                })
              Text(f.envKey)
                .fontSize(10)
                .fontFamily('HarmonyOS Sans Mono')
                .fontColor($r('app.color.text_secondary'))
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }, (f: LlmTuningField, i: number): string => `stq:${i}:${f.key}`)
        }
        .width('100%')
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(6) } }) {
          Button(this.saving ? t($r('app.string.at_env_saving')) : t($r('app.string.at_env_stream_save')))
            .fontSize(UiTokens.fsChip)
            .height(28)
            .padding({ left: 12, right: 12 })
            .borderRadius(14)
            .fontColor(Color.White)
            .backgroundColor(accentColor(this.isDark))
            .stateEffect(false)
            .enabled(this.loaded && this.dirtyStream() && this.invalidStream() === null && !this.saving)
            .onClick((): void => {
              this.save();
            })
          Button(t($r('app.string.at_env_stream_reload')))
            .fontSize(UiTokens.fsChip)
            .height(28)
            .padding({ left: 12, right: 12 })
            .borderRadius(14)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line') })
            .stateEffect(false)
            .enabled(!this.saving)
            .onClick((): void => {
              void this.load();
            })
          if (this.invalidStream() !== null) {
            Text(this.invalidStream() ?? '')
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.status_error'))
          }
          if (this.msgText.length > 0) {
            Text(this.msgText)
              .fontSize(UiTokens.fsCaption)
              .fontColor(this.msgKind === 'ok' ? $r('app.color.status_success') : $r('app.color.status_error'))
          }
        }
        .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(8)
      .borderRadius(6)
      .border({ width: 1, color: $r('app.color.line') })
    }
  }
}
