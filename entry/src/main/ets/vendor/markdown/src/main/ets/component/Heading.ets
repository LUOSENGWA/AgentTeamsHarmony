import { Tokens } from '../core'
import { parseInlineToken } from '../core/parseInlineToken'
import { MarkdownOptionsClass } from '../Index'

@ComponentV2
export struct Heading {
  @Param @Require token: Tokens.Heading
  @Param @Require options: MarkdownOptionsClass
  inlineTextController = new TextController()
  inlineTextStyle = new MutableStyledString('')

  aboutToAppear(): void {
    this.watchToken()
  }

  @Monitor('options.theme')
  watchTheme() {
    this.watchToken()
  }

  @Monitor('token')
  watchToken() {
    if (this.token?.tokens) {
      let fontStyle = this.options.theme.headingStyle?.[this.token.depth - 1]!
      parseInlineToken({
        token: this.token?.tokens ?? [],
        uiContext: this.getUIContext(),
        theme: this.options.theme,
        options: this.options
        // fontStyle: this.options.theme.headingStyle?.[this.token.depth]!
      }).then((data) => {
        try {
          let style = data?.getStyles(0, data.getString().length, StyledStringKey.FONT)
          style?.forEach((e) => {
            // e.styledValue['fontColor'] = fontStyle.fontColor
            // e.styledValue['fontSize'] = fontStyle.fontSize
            // e.styledValue['fontWeight'] = fontStyle.fontWeight
            data?.replaceStyle({
              start: e.start,
              length: e.length,
              styledKey: StyledStringKey.FONT,
              styledValue:
              new TextStyle({
                fontWeight: fontStyle.fontWeight,
                fontColor: e.styledValue['fontColor'],
              })
            })
          })

        } catch (error) {
        }
        this.inlineTextController.setStyledString(data)
      })

    }
  }

  build() {
    Text(undefined, { controller: this.inlineTextController })
      .fontColor(this.options.theme.headingStyle?.[(this.token?.depth ?? 1) - 1]?.fontColor)
      .fontSize(this.options.theme.headingStyle?.[(this.token?.depth ?? 1) - 1]?.fontSize)
      .fontWeight(this.options.theme.headingStyle?.[(this.token?.depth ?? 1) - 1]?.fontWeight)
      .lineSpacing(this.options.inlineLineSpacing)
      // 与 Inline 同口径：BREAK_WORD（官方默认）——有破发点保单词完整，
      // 整行无破发点才任意字符断，不溢出气泡
      .wordBreak(WordBreak.BREAK_WORD)
  }
}
