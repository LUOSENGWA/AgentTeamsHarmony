/**
 * @Author : lcc
 * @CreateData : 2024/7/4
 * @Description:
 */
import { Token } from '../core'
import { parseInlineToken } from '../core/parseInlineToken'
import { MarkdownOptionsClass } from '../Index'


@ComponentV2
export struct Inline {
  @Param @Require options: MarkdownOptionsClass
  @Param @Require token: Token[]
  inlineTextController = new TextController()

  aboutToAppear(): void {
    this.watchToken()
  }

  @Monitor('options.theme')
  watchTheme() {
    this.watchToken()
  }

  @Monitor('token')
  watchToken() {
    parseInlineToken({
      token: this.token,
      theme: this.options.theme,
      uiContext: this.getUIContext(),
      options: this.options
    }).then((data) => {
      this.inlineTextController.setStyledString(data)
    })

  }

  build() {
    Text(undefined, { controller: this.inlineTextController })
      .fontColor(this.options.theme.fontStyle?.fontColor)
      .fontSize(this.options.theme.fontStyle?.fontSize)
      .fontWeight(this.options.theme.fontStyle?.fontWeight)
      .maxLines(this.options.maxLines)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .lineSpacing(this.options.inlineLineSpacing)
      // 官方默认即 BREAK_WORD（ts-basic-components-text.md）：行内有破发点（空白等）优先
      // 按破发点换行、单词完整；整行无破发点（长 URL / 长 token）才任意字符断 → 不溢出
      .wordBreak(WordBreak.BREAK_WORD)
  }
}
