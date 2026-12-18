/**
 * @Author : lcc
 * @CreateData : 2024/7/4
 * @Description:
 * 代码块：顶部语言栏（lang || 'code'，复制钮在栏右——对齐 Web CodeBlock 灰语言栏布局）
 * + 等宽字体 + 横滚（前提见 Scroll 注释）。深浅主题代码底同色 #303236，语言栏配套 #3a3d42。
 */
import { Tokens } from '../core'
import { CodeToken, highlightCodeAnalyzer } from '../core/analyzer/HighlightAnalyzer'
import { MarkdownOptionsClass } from '../Index'
import { copyToPasteboard } from '../utils'


@ComponentV2
export struct Code {
  @Param @Require token: Tokens.Code
  @Param @Require options: MarkdownOptionsClass
  private codeLineHeight: number = 25

  // 直接由 @Param 派生（不缓存）：Repeat 节点复用不重跑 aboutToAppear
  //（官方 faqs-arkui-609），缓存会在流式下让代码块停在首帧
  get codes(): string[] {
    return this.token?.text.split("\n") ?? []
  }

  private langLabel(): string {
    const l: string = this.token?.lang ?? ''
    return l.length > 0 ? l : 'code'
  }

  // 栏只圆上两角：BorderRadiuses 的角只收 Length，而 theme.code?.borderRadius
  // 是 Length|BorderRadiuses 联合（可选链再叠 undefined），对象字面量装不下 → 取 number
  private barRadius(): number {
    const br: Length | BorderRadiuses | LocalizedBorderRadiuses | undefined =
      this.options.theme.code?.borderRadius
    return typeof br === 'number' ? br : 4
  }

  @Builder
  codeLine(code: string) {
    Text() {
      ForEach(highlightCodeAnalyzer(code), (token: CodeToken, index: number) => {
        Span(token.text)
          .fontColor(this.options.theme?.code?.fontColor?.[token.type])
          .fontSize(this.options.theme.code?.fontSize)
      }, (token: CodeToken, index: number): string => `${index}:${token.type}:${token.text}`)
    }
    .fontFamily('monospace')
    .textAlign(TextAlign.Start)
  }

  build() {
    Column() {
      // 语言栏（Web 同构：语言标签左、复制钮右；触屏常显）
      Row() {
        Text(this.langLabel())
          .fontSize(11)
          .fontFamily('monospace')
          .fontColor('#9a9da3')
          .margin({ left: 10 })
        Row()
          .layoutWeight(1)
        Image($r('app.media.ic_copy'))
          .width(20)
          .margin({ right: 10 })
          .onClick(() => {
            copyToPasteboard(this.getUIContext(), this.token?.text)
          })
      }
      .width('100%')
      .padding({ top: 6, bottom: 6 })
      .backgroundColor('#3a3d42')
      .borderRadius({
        topLeft: this.barRadius(),
        topRight: this.barRadius()
      })
      .alignItems(VerticalAlign.Center)

      Scroll() {
        Column() {
          ForEach(this.codes, (code: string, index: number) => {
            Row() {
              this.codeLine(code)
            }
            .height(this.codeLineHeight)
          }, (code: string, index: number): string => `${index}:${code}`)
        }.alignItems(HorizontalAlign.Start)
        .padding({
          top: 15,
          bottom: 15,
          left: 10,
          right: 5
        })
      }
      // 横滚前提 = Scroll 自身主轴尺寸小于内容（官方《Scroll》滚动前提节）：
      // 不设宽时 Scroll 随最宽行撑大、溢出气泡后被外层 List（clip 默认开）裁掉，
      // 宽行不可达；设 100% 后窄内容不变、宽内容在气泡内横向可滚
      .scrollable(ScrollDirection.Horizontal)
      .width('100%')
    }
    .width('100%')
    .borderRadius(this.options.theme.code?.borderRadius)
    .backgroundColor(this.options.theme.code?.backgroundColor)
  }
}
