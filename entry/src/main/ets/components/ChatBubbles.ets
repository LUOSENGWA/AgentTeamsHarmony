/* 聊天气泡组件（文本气泡 / 图片消息 / 文件卡）——自 ChatRoomRows 拆分 */

import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { LengthMetrics } from '@kit.ArkUI';
import { Markdown, MarkdownOptions, Token } from '../vendor/markdown/Index';
import { latexBlock, latexInline } from '../vendor/markdown/src/main/ets/core/plugins/latex';
import { t } from '../services/I18n';
import { AtConnection, emptyConnection } from '../services/ConnectionStore';
import {
  RoomMessage, emptyRoomMessage, FileTarget,
  resolveFileTarget, fetchBinary, fetchDirectUrl, truncateFilename,
  renderMentionsAsLinks
} from '../services/AtChat';
import { healStreamingMarkdown } from './StreamMarkdownHeal';
import { formatSize } from '../services/AtData';
import { accentColor } from '../theme/Accent';
import { FileRef } from '../services/FileRefs';
import { UiTokens } from '../theme/UiTokens';
import { PRESS_SCALE, PressLatch, pressTouch } from '../theme/PressFx';
import { saveBytesToCache } from '../services/MediaActions';

/* ==================== 文本气泡（markdown 渲染） ==================== */

@Component
export struct TextBubble {
  msg: RoomMessage = emptyRoomMessage();
  mine: boolean = false;
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  onLink: (url: string) => void = (url: string): void => {};
  // 引用工作区文件（#87）：refTeam 非空（Team 房）才渲染 chip 行；chip 点击回宿主开预览
  refTeam: string = '';
  onRefClick: (ref: FileRef) => void = (_ref: FileRef): void => {};
  // 房间成员表 + 自己的 mxid：正文 @提及 归一成短名链接 + 自己被打点时加粗
  members: Record<string, Object> = {};
  myUserId: string = '';
  // 宿主预解析的 Markdown token（见 ChatRoomRows.rowMdTokensOf：行级缓存，避免行重建时
  // 重跑主线程 lexer）；空=未接缓存（线程面板等），退回下方 content 解析路径
  mdTokens: Token[] = [];
  // options 一次性构造（每次渲染新建会让 Markdown 反复重解析 → 流式渲染卡顿）
  private mdOpts: MarkdownOptions = { darkMode: false };

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    // 注册 LaTeX 扩展（与 KB 预览同口径）：未注册的 $...$/$$...$$ 分词扩展会按纯文本渲染
    // linkClick：正文链接与 @提及（mention:<mxid>）统一交宿主 onLink 分流
    this.mdOpts = {
      darkMode: this.mine || this.isDark,
      extensions: [latexBlock(), latexInline()],
      linkClick: (url?: string): void => {
        if (url !== undefined && url.length > 0) {
          this.onLink(url);
        }
      }
    };
  }

  build() {
    Column() {
      // 水平留白挂内容侧（List 自身 padding 必扣内容区）：壳不挂水平 padding——
      // 100% 宽子不扣容器水平 padding 的右缘（genericBubble 同款怪癖），
      // 壳挂 padding 会让 markdown 文本右缘贴气泡边
      // @提及归一（完整 MXID → 短名链接）→ 流式 heal（平衡文本 no-op）：
      // 未闭合 ```/链接/粗体在流式期间不闪不错断
      // token 由宿主按行模型缓存传入（rowMdTokensOf）：直接走 Markdown 的 token 渲染路径，
      // 不再在每次组件重建时重复归一/heal 与主线程 lexer
      if (this.mdTokens.length > 0) {
        Markdown({
          token: this.mdTokens,
          options: this.mdOpts
        })
          .padding({ left: 12, right: 12 })
      } else {
        Markdown({
          content: healStreamingMarkdown(renderMentionsAsLinks(this.msg.body, this.members, this.myUserId)),
          options: this.mdOpts
        })
          .padding({ left: 12, right: 12 })
      }
      // 引用工作区文件 chip 行（对齐 Web：气泡正文下方；有正文时与正文留 6，chip 间 gap 4）
      if (this.msg.fileRefs.length > 0 && this.refTeam.length > 0) {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(4), cross: LengthMetrics.vp(4) } }) {
          ForEach(this.msg.fileRefs, (ref: FileRef): void => {
            Row() {
              Image($r('app.media.link'))
                .width(11)
                .height(11)
                .fillColor(this.mine ? '#FFFFFF' : accentColor(this.isDark))
              // 引用文件路径属消息内容：限宽但不截断，按宽换行
              Text(ref.name)
                .fontSize(UiTokens.fsChip)
                .fontColor(this.mine ? '#FFFFFF' : accentColor(this.isDark))
                .constraintSize({ maxWidth: 170 })
                .wordBreak(WordBreak.BREAK_ALL)
                .margin({ left: 4 })
            }
            .alignItems(VerticalAlign.Center)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .backgroundColor(this.mine ? 'rgba(255,255,255,0.16)' : $r('app.color.card_glass'))
            .border({
              width: 1,
              color: this.mine ? 'rgba(255,255,255,0.5)' : accentColor(this.isDark)
            })
            .borderRadius(UiTokens.chipRadius)
            .onClick((): void => {
              this.onRefClick(ref);
            })
          }, (ref: FileRef): string => ref.key)
        }
        .width('100%')
        .padding({ left: 12, right: 12 })
        .margin({ top: this.msg.body.length > 0 ? 6 : 0 })
      }
      if (this.msg.edited) {
        Text(t($r('app.string.at_chat_edited')))
          .fontSize(10)
          .fontColor(this.mine ? 'rgba(255,255,255,0.66)' : $r('app.color.text_tertiary'))
          .margin({ top: 3, right: 12 })
          .alignSelf(ItemAlign.End)
      }
    }
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor(this.mine ? accentColor(this.isDark) : $r('app.color.card_surface'))
    .padding({ top: 10, bottom: 10 })
  }
}

/* ==================== 图片消息 ==================== */

@Component
export struct ImageMsg {
  msg: RoomMessage = emptyRoomMessage();
  conn: AtConnection = emptyConnection();
  onPreview: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  @State src: string = '';
  @State failed: boolean = false;

  aboutToAppear(): void {
    const u: string = this.msg.url;
    if (u.startsWith('http://') || u.startsWith('https://')) {
      this.src = u;
    } else {
      void this.loadMedia();
    }
  }

  // mxc → /media/{server}/{id} 代理二进制 → 落本地缓存 → Image(本地路径)
  private async loadMedia(): Promise<void> {
    try {
      const target: FileTarget = resolveFileTarget(this.msg.url);
      let bytes: Uint8Array;
      if (target.proxyPath.length > 0) {
        bytes = await fetchBinary(this.conn, target.proxyPath);
      } else if (target.directUrl.length > 0) {
        bytes = await fetchDirectUrl(target.directUrl);
      } else {
        this.failed = true;
        return;
      }
      const ctx: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.src = saveBytesToCache(ctx, bytes, this.mediaName());
    } catch (e) {
      this.failed = true;
    }
  }

  private mediaName(): string {
    let ext: string = '.img';
    const mime: string = this.msg.mimetype;
    if (mime.includes('png')) {
      ext = '.png';
    } else if (mime.includes('gif')) {
      ext = '.gif';
    } else if (mime.includes('webp')) {
      ext = '.webp';
    } else if (mime.includes('svg')) {
      ext = '.svg';
    } else if (mime.includes('jpeg') || mime.includes('jpg')) {
      ext = '.jpg';
    }
    return `atimg_${Date.now()}_${Math.floor(Math.random() * 100000).toString(36)}${ext}`;
  }

  build() {
    if (this.failed) {
      Row() {
        Text(t($r('app.string.at_chat_image_fallback')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
      }
      .width(150)
      .height(90)
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.card_glass'))
      .borderRadius(UiTokens.cardRadius)
    } else if (this.src.length > 0) {
      Image(this.src)
        .objectFit(ImageFit.Contain)
        .borderRadius(UiTokens.cardRadius)
        .constraintSize({ maxWidth: 280, maxHeight: 280 })
        .onClick((): void => {
          this.onPreview(this.msg);
        })
    } else {
      Row() {
        LoadingProgress()
          .width(22)
          .height(22)
          .color($r('app.color.text_tertiary'))
      }
      .width(150)
      .height(90)
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.card_glass'))
      .borderRadius(UiTokens.cardRadius)
    }
  }
}

/* ==================== 文件卡片 ==================== */

@Component
export struct FileCard {
  msg: RoomMessage = emptyRoomMessage();
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  mine: boolean = false;
  onDownload: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onView: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onAccept: (m: RoomMessage) => void = (m: RoomMessage): void => {};
  onReviseSend: (m: RoomMessage, note: string) => void = (m: RoomMessage, note: string): void => {};
  // 验收态（行 key 不变即保留；对齐 Web 侧 MessageBody 组件内 accepted 态）
  @State accepted: boolean = false;
  @State revising: boolean = false;
  @State note: string = '';
  // 卡内按键跟手收缩（共用单 PressLatch；小并排键不挂点光源，光由栏材质 lightEffect 承载）
  @State btnPressed: number = -1;
  private btnLatch: PressLatch = new PressLatch();

  // 0 查看 / 1 下载 / 2 提交修改 / 3 取消修改 / 4 接受 / 5 修改意见
  private onBtnTouch(idx: number, e: TouchEvent): void {
    pressTouch(this.getUIContext(), e, this.btnLatch, (v: boolean): void => {
      this.btnPressed = v ? idx : -1;
    });
  }

  private metaText(): string {
    let meta: string = formatSize(this.msg.size);
    if (this.msg.mimetype.length > 0) {
      meta = `${meta} · ${this.msg.mimetype}`;
    }
    return meta;
  }

  private submitRevise(): void {
    const note: string = this.note.trim();
    this.revising = false;
    this.note = '';
    this.onReviseSend(this.msg, note);
  }

  // 验收行（对齐 Web RoomChat 文件卡验收区：接受 / 修改意见 / 已接受 三态）
  @Builder
  deliverableRow() {
    if (this.accepted) {
      Row() {
        Image($r('app.media.check'))
          .width(12)
          .height(12)
          .fillColor('#52c41a')
        Text(t($r('app.string.at_chat_dlv_accepted')))
          .fontSize(11.5)
          .fontColor('#52c41a')
          .margin({ left: 4 })
      }
      .alignItems(VerticalAlign.Center)
      .padding({ left: 12, right: 12, bottom: 10 })
    } else if (this.revising) {
      Row() {
        TextInput({ text: $$this.note, placeholder: t($r('app.string.at_chat_dlv_note_ph')) })
          .layoutWeight(1)
          .height(28)
          .fontSize(UiTokens.fsCaption)
          .backgroundColor($r('app.color.card_glass'))
          .borderRadius(8)
          .padding({ left: 10, right: 10 })
          .enterKeyType(EnterKeyType.Send)
          .onSubmit((): void => {
            this.submitRevise();
          })
        // 发送/取消为瞬时动作 → 真按钮；自绘 PressFx 按压保留（stateEffect 关，避免双重按压）
        Button({ type: ButtonType.Normal, stateEffect: false }) {
          Text(t($r('app.string.at_chat_dlv_send')))
            .fontSize(UiTokens.fsCaption)
            .fontColor(Color.White)
        }
        .height(28)
        .padding({ left: 10, right: 10 })
        .borderRadius(8)
        .margin({ left: 6 })
        .backgroundColor(accentColor(this.isDark))
        .scale({ x: this.btnPressed === 2 ? PRESS_SCALE : 1, y: this.btnPressed === 2 ? PRESS_SCALE : 1 })
        .onTouch((e: TouchEvent): void => {
          this.onBtnTouch(2, e);
        })
        .onClick((): void => {
          this.submitRevise();
        })
        Button({ type: ButtonType.Normal, stateEffect: false }) {
          Text(t($r('app.string.common_cancel')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_primary_strong'))
        }
        .height(28)
        .padding({ left: 10, right: 10 })
        .borderRadius(8)
        .margin({ left: 6 })
        .scale({ x: this.btnPressed === 3 ? PRESS_SCALE : 1, y: this.btnPressed === 3 ? PRESS_SCALE : 1 })
        .onTouch((e: TouchEvent): void => {
          this.onBtnTouch(3, e);
        })
        .onClick((): void => {
          this.revising = false;
          this.note = '';
        })
      }
      .alignItems(VerticalAlign.Center)
      .padding({ left: 12, right: 12, bottom: 10 })
    } else {
      Row() {
        // 验收/修改为瞬时动作 → 真按钮；自绘 PressFx 按压保留（stateEffect 关，避免双重按压）
        Toggle({ type: ToggleType.Button, isOn: false }) {
          Text(t($r('app.string.at_chat_dlv_accept')))
            .fontSize(UiTokens.fsCaption)
            .fontColor(Color.White)
        }
        .height(28)
        .padding({ left: 12, right: 12 })
        .borderRadius(8)
        .backgroundColor('#52c41a')
        .scale({ x: this.btnPressed === 4 ? PRESS_SCALE : 1, y: this.btnPressed === 4 ? PRESS_SCALE : 1 })
        .onTouch((e: TouchEvent): void => {
          this.onBtnTouch(4, e);
        })
        .onClick((): void => {
          this.accepted = true;
          this.onAccept(this.msg);
        })
        Toggle({ type: ToggleType.Button, isOn: false }) {
          Text(t($r('app.string.at_chat_dlv_revise')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_primary_strong'))
        }
        .height(28)
        .padding({ left: 12, right: 12 })
        .borderRadius(8)
        .margin({ left: 6 })
        .scale({ x: this.btnPressed === 5 ? PRESS_SCALE : 1, y: this.btnPressed === 5 ? PRESS_SCALE : 1 })
        .onTouch((e: TouchEvent): void => {
          this.onBtnTouch(5, e);
        })
        .onClick((): void => {
          this.revising = true;
        })
      }
      .alignItems(VerticalAlign.Center)
      .padding({ left: 12, right: 12, bottom: 10 })
    }
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Column() {
      Row() {
        Image($r('app.media.file'))
          .width(40)
          .height(40)
          .fillColor($r('app.color.text_secondary'))
        Column() {
          // 文件名是消息内容：完整展示、按宽换行（不截断/不省略）；树形列表仍用 truncateFilename
          Text(this.msg.filename.length > 0 ? this.msg.filename :
            t($r('app.string.at_chat_file')))
            .fontSize(14)
            .fontColor($r('app.color.text_primary_strong'))
            .wordBreak(WordBreak.BREAK_ALL)
          Text(this.metaText())
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ top: 2 })
            .wordBreak(WordBreak.BREAK_ALL)
        }
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 10 })
        .layoutWeight(1)
      }
      .alignItems(VerticalAlign.Center)
      .padding({ left: 12, right: 12, top: 10, bottom: 8 })
      Row() {
        // 查看/下载为瞬时动作 → 真按钮；自绘 PressFx 按压保留（stateEffect 关，避免双重按压）
        Toggle({ type: ToggleType.Button, isOn: false }) {
          Text(t($r('app.string.common_view')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_primary_strong'))
        }
        .height(28)
        .padding({ left: 12, right: 12 })
        .borderRadius(8)
        // Toggle 载体：内容区只有「全页面生效」名单内的组件吃组件级材质；
        // 这里再叠一层手绘玻璃（渐变+高光描边）保证模拟器上也有质感
        .selectedColor(Color.Transparent)
        .border({ width: 1, color: '#33FFFFFF' })
        .scale({ x: this.btnPressed === 0 ? PRESS_SCALE : 1, y: this.btnPressed === 0 ? PRESS_SCALE : 1 })
        .onTouch((e: TouchEvent): void => {
          this.onBtnTouch(0, e);
        })
        .onClick((): void => {
          this.onView(this.msg);
        })
        Toggle({ type: ToggleType.Button, isOn: false }) {
          Text(t($r('app.string.common_download')))
            .fontSize(UiTokens.fsCaption)
            .fontColor(Color.White)
        }
        .height(28)
        .padding({ left: 12, right: 12 })
        .borderRadius(8)
        .margin({ left: 6 })
        .backgroundColor(accentColor(this.isDark))
        .scale({ x: this.btnPressed === 1 ? PRESS_SCALE : 1, y: this.btnPressed === 1 ? PRESS_SCALE : 1 })
        .onTouch((e: TouchEvent): void => {
          this.onBtnTouch(1, e);
        })
        .onClick((): void => {
          this.onDownload(this.msg);
        })
      }
      .justifyContent(FlexAlign.End)
      .padding({ left: 12, right: 12, bottom: this.mine ? 10 : 8 })
      // 产物验收行：Agent 交付的文件消息才有（本人的文件不验收）
      if (!this.mine) {
        this.deliverableRow()
      }
    }
    .constraintSize({ maxWidth: 300 })
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(UiTokens.cardRadius)
  }
}
