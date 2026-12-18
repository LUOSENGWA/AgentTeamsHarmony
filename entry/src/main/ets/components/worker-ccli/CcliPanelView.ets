/*
 * CcliPanelView.ets —— Coding CLI 面板 chrome 与行级 @Builder
 * （自 WorkerCodingCliPanel.ets 拆出）：
 * 展开头行（折叠键/标题/检查更新/刷新）+ 加载三态横幅 + ready 区
 * （CLI 行 ForEach / 版本输入 / settings 编辑区 / preset 行 / 建议卡）
 * + 消息行。PanelBodyParam 由父壳每渲染构建（值 + 回调）。
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { t } from '../../services/I18n';
import { CodingCliItem, codingCliLabel, settingsModelName } from '../../services/AtCodingCli';
import { CODING_CLI_PRESETS, CodingCliPreset } from '../../services/AtCodingCliPresets';
import { CliBtnParam, CliTagParam, ccliLatestInfoOf, ccliMakeLatestBadge, LatestInfo, LatestBadgeParam } from './CcliModels';
import { CcliEditorParam, ccliSettingsEditor } from './CcliSettingsEditor';

// CLI 行参袋（行内条件全按原 cliRow 逐字保留；写回经回调回壳）
export class CliRowParam {
  item: CodingCliItem;
  selected: string = '';
  settings: Record<string, Object> | null = null;
  isDark: boolean = false;
  busy: boolean = false;
  readOnly: boolean = false;
  latest: LatestInfo | null = null;
  onSelect: () => void = (): void => {};
  onEdit: () => void = (): void => {};
  onUpgrade: () => void = (): void => {};
  onUninstall: () => void = (): void => {};
  onInstall: () => void = (): void => {};

  constructor(item: CodingCliItem) {
    this.item = item;
  }
}

// preset 行参袋（CODING_CLI_PRESETS 常量表在 builder 内直引）
export class PresetRowParam {
  selected: string = '';
  installed: boolean = false;
  appliedPreset: string = '';
  busy: boolean = false;
  readOnly: boolean = false;
  isDark: boolean = false;
  onApply: (preset: CodingCliPreset) => void = (_preset: CodingCliPreset): void => {};
}

// 建议卡参袋（suggestion = null 时整卡不渲染）
export class SuggestionParam {
  suggestion: CodingCliPreset | null = null;
}

// 展开态主体参袋（头行/横幅/版本行/消息行 + 嵌套 editor/preset/suggestion）
export class PanelBodyParam {
  isDark: boolean = false;
  loadState: string = 'loading';
  loadError: string = '';
  items: CodingCliItem[] = [];
  readOnly: boolean = false;
  selected: string = '';
  versionTag: string = '';
  settingsOpen: boolean = false;
  settings: Record<string, Object> | null = null;
  latestInfos: LatestInfo[] = [];
  busy: boolean = false;
  msgKind: string = '';
  msgText: string = '';
  // 最近一次成功探测时间戳（0 = 未探过）
  probedAt: number = 0;
  editor: CcliEditorParam | null = null;   // null = 不渲染 settings 编辑区
  preset: PresetRowParam = new PresetRowParam();
  suggestion: SuggestionParam = new SuggestionParam();
  onCollapse: () => void = (): void => {};
  onCheckUpdates: () => void = (): void => {};
  onRefresh: () => void = (): void => {};
  onReprobe: () => void = (): void => {};
  onRetry: () => void = (): void => {};
  onVersionText: (v: string) => void = (_v: string): void => {};
  onItemSelect: (cli: string) => void = (_cli: string): void => {};
  onEditSettings: (cli: string) => void = (_cli: string): void => {};
  onUpgrade: (cli: string) => void = (_cli: string): void => {};
  onUninstall: (cli: string) => void = (_cli: string): void => {};
  onInstall: (cli: string) => void = (_cli: string): void => {};
}

// 探测时间戳 → "HH:MM:SS"（本地钟；插件 toLocaleTimeString 同口径）
function probedTimeHms(ts: number): string {
  const d: Date = new Date(ts);
  const p: (x: number) => string = (x: number): string => `${x}`.padStart(2, '0');
  return `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
}

// 行参袋构建（行级条件值从主体袋 + 条目派生；回调闭包捕获条目）
export function makeCliRowParam(b: PanelBodyParam, item: CodingCliItem): CliRowParam {
  const p: CliRowParam = new CliRowParam(item);
  p.selected = b.selected;
  p.settings = b.settings;
  p.isDark = b.isDark;
  p.busy = b.busy;
  p.readOnly = b.readOnly;
  p.latest = ccliLatestInfoOf(b.latestInfos, item.cli);
  p.onSelect = (): void => {
    b.onItemSelect(item.cli);
  };
  p.onEdit = (): void => {
    b.onEditSettings(item.cli);
  };
  p.onUpgrade = (): void => {
    b.onUpgrade(item.cli);
  };
  p.onUninstall = (): void => {
    b.onUninstall(item.cli);
  };
  p.onInstall = (): void => {
    b.onInstall(item.cli);
  };
  return p;
}

@Builder
export function ccliTag(p: CliTagParam) {
  Text(p.label)
    .fontSize(UiTokens.fsChip)
    .fontColor(p.ok ? $r('app.color.status_success') : $r('app.color.text_tertiary'))
    .padding({ left: 6, right: 6, top: 1, bottom: 1 })
    .borderRadius(8)
    .backgroundColor($r('app.color.card_bg'))
    .maxLines(1)
    .textOverflow({ overflow: TextOverflow.Ellipsis })
}

@Builder
export function ccliBtn(p: CliBtnParam) {
  Button(p.label)
    .fontSize(UiTokens.fsChip)
    .height(26)
    .padding({ left: 10, right: 10 })
    .borderRadius(13)
    .fontColor(p.primary ? Color.White : (p.danger ? $r('app.color.status_error') : $r('app.color.text_secondary')))
    .backgroundColor(p.primary ? accentColor(p.isDark) : $r('app.color.card_bg'))
    .enabled(p.enabled)
    .stateEffect(false)
    .margin({ left: 6 })
    .onClick((): void => {
      p.onTap();
    })
}

@Builder
export function ccliLatestBadge(p: LatestBadgeParam) {
  Text(p.text)
    .fontSize(UiTokens.fsChip)
    .fontColor(p.tone === 'new' ? $r('app.color.status_warning') : $r('app.color.text_tertiary'))
    .padding({ left: 6, right: 6, top: 1, bottom: 1 })
    .borderRadius(8)
    .backgroundColor($r('app.color.card_bg'))
    .maxLines(1)
    .textOverflow({ overflow: TextOverflow.Ellipsis })
}

@Builder
export function ccliCliRow(p: CliRowParam) {
  Row({ space: 6 }) {
    Text(codingCliLabel(p.item.cli))
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(FontWeight.Medium)
      .fontFamily('HarmonyOS Sans Mono')
      .fontColor($r('app.color.text_primary_strong'))
      .onClick((): void => {
        p.onSelect();
      })
    ccliTag(new CliTagParam(p.item.installed
      ? (p.item.version.length > 0 ? p.item.version : t($r('app.string.at_ccli_installed')))
      : t($r('app.string.at_ccli_not_installed')), p.item.installed))
    if (p.item.installed) {
      ccliLatestBadge(ccliMakeLatestBadge(p.item, p.latest))
    }
    if (p.item.authConfigured) {
      ccliTag(new CliTagParam(t($r('app.string.at_ccli_auth_configured')), false))
    }
    if (p.selected === p.item.cli && p.settings !== null
      && settingsModelName(p.settings as Record<string, Object>).length > 0) {
      Text(`${t($r('app.string.common_model'))} ${settingsModelName(p.settings as Record<string, Object>)}`)
        .fontSize(UiTokens.fsChip)
        .fontColor(accentColor(p.isDark))
        .padding({ left: 6, right: 6, top: 1, bottom: 1 })
        .borderRadius(8)
        .backgroundColor($r('app.color.card_bg'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    if (p.item.authConfigured && !p.item.installed) {
      Text(t($r('app.string.at_ccli_auth_kept')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.status_warning'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    Blank()
    if (p.item.installed) {
      ccliBtn(new CliBtnParam(t($r('app.string.at_ccli_edit_settings')), false, false,
        !p.busy && !p.readOnly, p.isDark, p.onEdit))
      ccliBtn(new CliBtnParam(t($r('app.string.at_ccli_upgrade')), false, false,
        !p.busy && !p.readOnly, p.isDark, p.onUpgrade))
      ccliBtn(new CliBtnParam(t($r('app.string.at_ccli_uninstall')), true, false,
        !p.busy && !p.readOnly, p.isDark, p.onUninstall))
    } else {
      ccliBtn(new CliBtnParam(t($r('app.string.at_ccli_install')), false, false,
        !p.busy && !p.readOnly, p.isDark, p.onInstall))
    }
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
  .padding({ top: 6, bottom: 6, left: 10, right: 10 })
  .borderRadius(8)
  .border({
    width: 1,
    color: p.selected === p.item.cli ? accentColor(p.isDark) : $r('app.color.line')
  })
}

@Builder
export function ccliPresetRow(p: PresetRowParam) {
  Column({ space: 4 }) {
    Text(t($r('app.string.at_ccli_preset_hint')).replace('{c}', codingCliLabel(p.selected)))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_secondary'))
    if (!p.installed) {
      Text(t($r('app.string.at_ccli_install_first')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
    }
    Flex({ wrap: FlexWrap.Wrap, direction: FlexDirection.Row, justifyContent: FlexAlign.Start }) {
      ForEach(CODING_CLI_PRESETS, (pr: CodingCliPreset) => {
        Button(pr.name)
          .fontSize(UiTokens.fsChip)
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(13)
          .fontColor(p.appliedPreset === pr.id ? Color.White : $r('app.color.text_secondary'))
          .backgroundColor(p.appliedPreset === pr.id ? accentColor(p.isDark) : $r('app.color.card_bg'))
          .enabled(!p.busy && !p.readOnly && p.installed)
          .stateEffect(false)
          .margin({ right: 6, bottom: 4 })
          .onClick((): void => {
            p.onApply(pr);
          })
      }, (pr: CodingCliPreset) => `preset:${pr.id}`)
    }
    .width('100%')
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
}

@Builder
export function ccliSuggestionCard(p: SuggestionParam) {
  if (p.suggestion !== null) {
    Column({ space: 3 }) {
      Text(t($r('app.string.at_ccli_suggest_title')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
      if (p.suggestion.toolchain.sharedVolume.length > 0) {
        Text(`${t($r('app.string.at_ccli_suggest_volume'))}：${p.suggestion.toolchain.sharedVolume}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      }
      if (p.suggestion.toolchain.install.length > 0) {
        Text(`${t($r('app.string.at_ccli_suggest_toolchain'))}：${p.suggestion.toolchain.install}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      }
      if (p.suggestion.toolchain.note.length > 0) {
        Text(`${t($r('app.string.at_ccli_suggest_toolchain_note'))}：${p.suggestion.toolchain.note}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      }
      if (Object.keys(p.suggestion.toolchain.env).length > 0) {
        Text(`${t($r('app.string.at_ccli_suggest_env'))}：${Object.keys(p.suggestion.toolchain.env).join('、')}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      }
      if (p.suggestion.mcp.suggested.length > 0) {
        Text(`${t($r('app.string.at_ccli_suggest_mcp'))}：${p.suggestion.mcp.suggested.join('；')}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      }
      if (p.suggestion.mcp.note.length > 0) {
        Text(`${t($r('app.string.at_ccli_suggest_mcp_note'))}：${p.suggestion.mcp.note}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      }
      if (p.suggestion.artifactNote.length > 0) {
        Text(`${t($r('app.string.at_ccli_suggest_artifact'))}：${p.suggestion.artifactNote}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      }
      if (p.suggestion.archNote.length > 0) {
        Text(`${t($r('app.string.at_ccli_suggest_arch'))}：${p.suggestion.archNote}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(8)
    .borderRadius(8)
    .border({ width: 1, color: $r('app.color.line') })
  }
}

// 折叠态头行参袋（build() if 分支；展开回调回壳）
export class CollapsedHeaderParam {
  onExpand: () => void = (): void => {};
}

@Builder
export function ccliCollapsedHeader(p: CollapsedHeaderParam) {
  Row({ space: 6 }) {
    Text('▸')
      .fontSize(10)
      .fontColor($r('app.color.text_tertiary'))
    Text(t($r('app.string.at_ccli_title')))
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_primary_strong'))
  }
  .width('100%')
  .padding({ top: 6, bottom: 6, left: 10, right: 10 })
  .borderRadius(8)
  .border({ width: 1, color: $r('app.color.line') })
  .onClick((): void => {
    p.onExpand();
  })
}

// 展开态主体（build() else 分支整体搬出；ForEach key 逐字保留）
@Builder
export function ccliPanelBody(p: PanelBodyParam) {
  Column({ space: 8 }) {
    Row({ space: 6 }) {
      Text('▾')
        .fontSize(10)
        .fontColor($r('app.color.text_tertiary'))
        .onClick((): void => {
          p.onCollapse();
        })
      Text(t($r('app.string.at_ccli_title')))
        .fontSize(UiTokens.fsSecondary)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Button(t($r('app.string.at_ccli_check_updates')))
        .fontSize(UiTokens.fsChip)
        .height(26)
        .padding({ left: 10, right: 10 })
        .borderRadius(13)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .enabled(p.loadState === 'ready' && !p.busy)
        .stateEffect(false)
        .onClick((): void => {
          p.onCheckUpdates();
        })
      Button(t($r('app.string.common_refresh')))
        .fontSize(UiTokens.fsChip)
        .height(26)
        .padding({ left: 10, right: 10 })
        .borderRadius(13)
        .fontColor($r('app.color.text_secondary'))
        .backgroundColor($r('app.color.card_bg'))
        .enabled(p.loadState === 'ready')
        .stateEffect(false)
        .onClick((): void => {
          p.onRefresh();
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)

    if (p.loadState === 'loading') {
      Text(t($r('app.string.at_ccli_probing')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
    }
    if (p.loadState === 'unavailable') {
      Text(t($r('app.string.at_ccli_unavailable')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.status_warning'))
        .padding(8)
        .borderRadius(8)
        .backgroundColor($r('app.color.warning_bg'))
        .width('100%')
    }
    if (p.loadState === 'error') {
      Column({ space: 6 }) {
        Text(`${t($r('app.string.at_ccli_load_failed'))}：${p.loadError}`)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
        Button(t($r('app.string.common_retry')))
          .fontSize(UiTokens.fsChip)
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(13)
          .fontColor(Color.White)
          .backgroundColor(accentColor(p.isDark))
          .stateEffect(false)
          .onClick((): void => {
            p.onRetry();
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(8)
      .borderRadius(8)
      .backgroundColor($r('app.color.danger_bg'))
    }
    if (p.loadState === 'ready') {
      // 容器语义说明（高频困惑点前置：容器重建后 CLI 安装丢失）
      Text(t($r('app.string.at_ccli_container_note')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
      // 探测时间戳 + 手动重探（App 每次展开/动作均实探，无 5min 缓存，故不标缓存）
      Row({ space: 6 }) {
        Blank()
        if (p.probedAt > 0) {
          Text(t($r('app.string.at_ccli_probed_at')).replace('{t}', probedTimeHms(p.probedAt)))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
        }
        Button(t($r('app.string.at_ccli_reprobe')))
          .fontSize(UiTokens.fsChip)
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(13)
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.card_bg'))
          .enabled(!p.busy)
          .stateEffect(false)
          .onClick((): void => {
            p.onReprobe();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (p.readOnly) {
        Text(t($r('app.string.at_ccli_readonly')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_warning'))
      }
      ForEach(p.items, (item: CodingCliItem) => {
        ccliCliRow(makeCliRowParam(p, item))
      }, (item: CodingCliItem) => `cli:${item.cli}`)

      Row({ space: 6 }) {
        Text(t($r('app.string.at_ccli_version_input')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
        TextInput({ text: p.versionTag, placeholder: t($r('app.string.at_ccli_version_latest')) })
          .fontSize(UiTokens.fsCaption)
          .height(40)
          .width(150)
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .fontFamily('HarmonyOS Sans Mono')
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(8)
          .enabled(!p.readOnly)
          .onChange((v: string): void => {
            p.onVersionText(v);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (p.settingsOpen && p.settings === null) {
        Text(t($r('app.string.at_ccli_settings_loading')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      }
      if (p.editor !== null) {
        ccliSettingsEditor(p.editor)
      }

      ccliPresetRow(p.preset)
      ccliSuggestionCard(p.suggestion)
    }
    if (p.msgText.length > 0) {
      Text(p.msgText)
        .fontSize(UiTokens.fsCaption)
        .fontColor(p.msgKind === 'ok' ? $r('app.color.status_success') : $r('app.color.status_error'))
        .width('100%')
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding(10)
  .borderRadius(8)
  .border({ width: 1, color: $r('app.color.line') })
}
