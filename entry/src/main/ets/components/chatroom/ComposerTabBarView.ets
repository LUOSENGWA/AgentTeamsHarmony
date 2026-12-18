/*
 * 输入胶囊页签栏（Tabs.tabBar 内容）
 *
 * 为什么是 @Component 而不是 @Builder：@Builder 只有在 build / 其他 @Builder 的声明式上下文里
 * 被「直接调用」时才由编译器按声明式渲染处理。把它经 bag 字段（哪怕包一层闭包）交给 .tabBar()
 * 时只剩栏体外壳：胶囊在、输入框与三个按钮全不渲染（空胶囊）。
 * 组件实例不依赖 builder 变换，因此在这里用 @Component 承载整条栏，由壳在闭包里实例化。
 *
 * draft 由组件自身 @State 承载（TextArea 双向绑定的宿主），变更时回写 bag.setDraft 让壳 @State 同步；
 * 其余语义（placeholder 三态 / 行高测量 / 回车语义 / 选区与复制光标归位）与原 inputField 1:1。
 */
import { deviceInfo } from '@kit.BasicServicesKit';
import { UiTokens } from '../../theme/UiTokens';
import { ComposerBarBag, attachBtnOf, sendBtnOf, refToggleBtnOf, refreshDraftHOf, handleKeyOf, inputPlaceholderOf } from './ChatRoomComposerBar';
import { capsuleBarHOf } from './ChatRoomCtx';
import { draftChangedCore } from './ChatRoomOps';
import { handleSendCore } from './ChatRoomMsgRepo';

// 软键盘回车语义按机型分：手机/平板（触摸输入）= NEW_LINE 换行；2in1 保留 Send
const COMPOSER_ENTER_KEY: EnterKeyType =
  deviceInfo.deviceType === '2in1' ? EnterKeyType.Send : EnterKeyType.NEW_LINE;

@Component
export struct ComposerTabBarView {
  bag: ComposerBarBag = new ComposerBarBag();
  // 输入域宿主 @State（$$ 双向绑定要求的 struct 自身状态）
  @State draft: string = '';

  aboutToAppear(): void {
    this.draft = this.bag.draft;
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Row() {
        attachBtnOf(this.bag)
        TextArea({
          placeholder: inputPlaceholderOf(this.bag.editing, this.bag.replyTo),
          text: $$this.draft,
          controller: this.bag.local.inputCtrl
        })
          .layoutWeight(1)
          .minLines(1)
          .textOverflow(TextOverflow.None)
          .maxLines(5, { overflowMode: MaxLinesMode.SCROLL })
          // 长按弹系统选择菜单（复制/剪切/全选），复制走本应用内剪贴板（免读权限）
          .copyOption(CopyOptions.LocalDevice)
          .fontSize(UiTokens.fsBody)
          .fontColor($r('app.color.text_primary_strong'))
          // 透明：让胶囊的材质层连续透出，而不是被一层实底盖住
          .backgroundColor(Color.Transparent)
          .borderRadius(21)
          .enterKeyType(COMPOSER_ENTER_KEY)
          .onChange((v: string): void => {
            this.bag.setDraft(v);
            draftChangedCore(this.bag.ctx, v);
            refreshDraftHOf(this.bag, v);
          })
          .onSubmit((): void => { void handleSendCore(this.bag.ctx); })
          .onKeyEvent((e: KeyEvent): boolean => { return handleKeyOf(this.bag, e); })
          .onTextSelectionChange((start: number, end: number): void => {
            if (end >= start) { this.bag.local.taSelEnd = end; }
          })
          .onCopy((): void => { this.bag.local.inputCtrl.caretPosition(this.bag.local.taSelEnd); })
          // 测量文本宽度（vp）：宽度变化（分栏拖拽/旋转）时换行行数随之重算
          .onAreaChange((_old: Area, now: Area): void => {
            const w: number = Number(now.width);
            if (w > 0 && w !== this.bag.local.inputFieldW) {
              this.bag.local.inputFieldW = w;
              refreshDraftHOf(this.bag, this.draft);
            }
          })
        refToggleBtnOf(this.bag)
        sendBtnOf(this.bag)
      }
      .width('100%')
      .padding({ left: 3, right: 3, bottom: 8 })
      .alignItems(VerticalAlign.Center)
      .height(this.bag.inputBlockH)
    }
    .width('100%')
    .height(capsuleBarHOf(this.bag.inputBlockH))
    // 胶囊外观（原 Tabs.barFloatingStyle 材质位已随 tabBar 一起移除）：玻璃底 + 圆角 + 外留白
    .margin({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin })
    .backgroundColor($r('app.color.sheet_card_bg'))
    .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
    .borderRadius(26)
    .shadow({ radius: 12, color: '#22000000', offsetY: 4 })
  }
}
