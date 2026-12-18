/*
 * RcChrome.ets —— 运行配置面板 chrome @Builder（续自
 * WorkerRcPanel.ets 拆出）：收起段头 / 展开头行
 * （刷新/重置/保存）/ save 提示行 / gate '400' 占位 / 页签文字。
 * 原 struct 方法读 this.isDark/dirty()/saving/activeTab → 值 + 回调
 * 打包进参袋，由父壳每渲染构建。
 */
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { immersiveControl } from '../../theme/Immersive';
import { t } from '../../services/I18n';

// 收起 = 段头行（▸ + 标题 + dirty 点；点击展开 + 懒加载，WorkerResourcePanel 同形）
export class RcCollapsedHeaderParam {
  // 有未保存改动 → 标题后显 7vp 橙点（Web 收起头同款）
  dirty: boolean = false;
  onExpand: () => void = (): void => {};

  constructor(onExpand: () => void, dirty: boolean) {
    this.onExpand = onExpand;
    this.dirty = dirty;
  }
}

@Builder
export function rcCollapsedHeader(p: RcCollapsedHeaderParam) {
  Row({ space: 6 }) {
    Text('▸')
      .fontSize(10)
      .fontColor($r('app.color.text_tertiary'))
    Text(t($r('app.string.at_rc_title')))
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_primary_strong'))
      .layoutWeight(1)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
    // 未保存改动点（Web 收起头 7×7 橙点；status_warning = #E6A23C）
    if (p.dirty) {
      Circle({ width: 7, height: 7 })
        .fill($r('app.color.status_warning'))
    }
  }
  .width('100%')
  .padding({ top: 6, bottom: 6, left: 10, right: 10 })
  .borderRadius(8)
  .border({ width: 1, color: $r('app.color.line') })
  .alignItems(VerticalAlign.Center)
  .onClick((): void => {
    p.onExpand();
  })
}

// 头部动作按钮组（刷新/重置/保存）：内联头行（rcExpandedHeader 尾部）与
// 弹窗标题栏（DialogFrame titleAction）共用同一组按钮 → 状态/文案/门控单源
export class RcActionButtonsParam {
  isDark: boolean = false;
  dirty: boolean = false;
  saving: boolean = false;
  onRefresh: () => void = (): void => {};
  onReset: () => void = (): void => {};
  onSave: () => void = (): void => {};

  constructor(isDark: boolean, dirty: boolean, saving: boolean,
    onRefresh: () => void, onReset: () => void, onSave: () => void) {
    this.isDark = isDark;
    this.dirty = dirty;
    this.saving = saving;
    this.onRefresh = onRefresh;
    this.onReset = onReset;
    this.onSave = onSave;
  }
}

@Builder
export function rcActionButtons(p: RcActionButtonsParam) {
  Row({ space: 8 }) {
    // 刷新（强制重拉；Web header 刷新钮同位）
    Button(t($r('app.string.common_refresh')))
      .fontSize(UiTokens.fsChip)
      .height(26)
      .padding({ left: 12, right: 12 })
      .borderRadius(13)
      .fontColor($r('app.color.text_secondary'))
      .backgroundColor($r('app.color.card_bg'))
      .systemMaterial(immersiveControl())
      .stateEffect(false)
      .onClick((): void => {
        p.onRefresh();
      })
    // 重置（Web resetEdits：永不置灰）
    Button(t($r('app.string.at_rc_reset')))
      .fontSize(UiTokens.fsChip)
      .height(26)
      .padding({ left: 12, right: 12 })
      .borderRadius(13)
      .fontColor($r('app.color.text_secondary'))
      .backgroundColor($r('app.color.card_bg'))
      .systemMaterial(immersiveControl())
      .stateEffect(false)
      .onClick((): void => {
        p.onReset();
      })
    Button(t($r('app.string.common_save')))
      .fontSize(UiTokens.fsChip)
      .height(26)
      .padding({ left: 14, right: 14 })
      .borderRadius(13)
      .fontColor(Color.White)
      .backgroundColor(accentColor(p.isDark))
      .systemMaterial(immersiveControl())
      .enabled(p.dirty && !p.saving)
      .stateEffect(false)
      .onClick((): void => {
        p.onSave();
      })
  }
  .alignItems(VerticalAlign.Center)
}

// 展开头行（Web L185-260 同款布局）：▾ + 标题 + 刷新/重置/保存
// （仅内联卡片使用；弹窗承载的按钮已移 DialogFrame 标题栏 titleAction）
export class RcExpandedHeaderParam {
  isDark: boolean = false;
  dirty: boolean = false;
  saving: boolean = false;
  onCollapse: () => void = (): void => {};
  onRefresh: () => void = (): void => {};
  onReset: () => void = (): void => {};
  onSave: () => void = (): void => {};

  constructor(isDark: boolean, dirty: boolean, saving: boolean,
    onCollapse: () => void, onRefresh: () => void, onReset: () => void,
    onSave: () => void) {
    this.isDark = isDark;
    this.dirty = dirty;
    this.saving = saving;
    this.onCollapse = onCollapse;
    this.onRefresh = onRefresh;
    this.onReset = onReset;
    this.onSave = onSave;
  }
}

@Builder
export function rcExpandedHeader(p: RcExpandedHeaderParam) {
  Row({ space: 6 }) {
    Text('▾')
      .fontSize(10)
      .fontColor($r('app.color.text_tertiary'))
      .onClick((): void => {
        p.onCollapse();
      })
    Text(t($r('app.string.at_rc_title')))
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_primary_strong'))
      .layoutWeight(1)
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
    Blank()
    rcActionButtons(new RcActionButtonsParam(p.isDark, p.dirty, p.saving,
      p.onRefresh, p.onReset, p.onSave))
  }
  .width('100%')
  .alignItems(VerticalAlign.Center)
  .padding({ top: 6, bottom: 2, left: 10, right: 10 })
}

// save 提示（WorkerEnvPanel msg 同口径：ok 绿 / err 红）
export class RcMsgLineParam {
  msgKind: string = '';
  msgText: string = '';

  constructor(msgKind: string, msgText: string) {
    this.msgKind = msgKind;
    this.msgText = msgText;
  }
}

@Builder
export function rcMsgLine(p: RcMsgLineParam) {
  if (p.msgText.length > 0) {
    Text(p.msgText)
      .fontSize(UiTokens.fsCaption)
      .fontColor(p.msgKind === 'ok' ? $r('app.color.status_success') : $r('app.color.status_error'))
      .width('100%')
      .padding({ left: 8 })
  }
}

// gate '400' 占位（Web gate Alert 同位：标题 + detail）
export class RcGatePlaceholderParam {
  gateMsg: string = '';

  constructor(gateMsg: string) {
    this.gateMsg = gateMsg;
  }
}

@Builder
export function rcGatePlaceholder(p: RcGatePlaceholderParam) {
  Column({ space: 4 }) {
    Text(t($r('app.string.at_rc_gate_title')))
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_primary_strong'))
      .width('100%')
    // 兜底 = Web gate 400 文案（service 恒给 gateMsg，此兜底仅防御）
    Text(p.gateMsg.length > 0 ? p.gateMsg : t($r('app.string.at_rc_gate_400')))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ left: 8, top: 12, bottom: 12 })
}

// gate '404' 提示（Web View L255-265 info Alert 同形：标题 + 说明）
@Builder
export function rcGate404() {
  Column({ space: 4 }) {
    Text(t($r('app.string.at_rc_gate_404_title')))
      .fontSize(UiTokens.fsSecondary)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_primary_strong'))
      .width('100%')
    Text(t($r('app.string.at_rc_gate_404_desc')))
      .fontSize(UiTokens.fsCaption)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
  .padding({ left: 8, top: 12, bottom: 12 })
}
