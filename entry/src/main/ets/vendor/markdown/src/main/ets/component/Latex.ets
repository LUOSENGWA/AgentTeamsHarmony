/**
 * @Author : lidary
 * @CreateData : 2025/11/12
 * @Description:
 */
import { image } from '@kit.ImageKit';
import { Tokens } from '../../../../Index';
import { MarkdownOptionsClass } from '../Index';
import { latexToPixelMap } from '../utils';

@ComponentV2
export struct Latex {
  @Param @Require token: Tokens.Generic
  @Param @Require options: MarkdownOptionsClass
  @Local pixelMap: image.PixelMap = undefined!;

  aboutToAppear() {
    this.watchToken()
  }

  @Monitor('options.theme')
  watchTheme() {
    this.watchToken()
  }

  @Monitor('token')
  watchToken() {
    latexToPixelMap(this.token.text, this.getUIContext().fp2px(this.options.theme.latexStyle?.fontSize),
      this.options.theme.latexStyle?.fontColor ?? 0xffffffff, this.options.theme.latexStyle?.backgroundColor ?? 0xffffffff)
      .then((data) => {
        if (data) {
          this.pixelMap = data.pixelMap
        }
      })
  }

  build() {
    Row() {
      Image(this.pixelMap)
        .objectFit(ImageFit.Contain)
        // 宽公式封顶气泡宽：pixelmap 原尺寸可能超宽，不限宽时溢出气泡后被外层 List 裁切
        .constraintSize({ maxWidth: '100%' })
    }.width('100%')
    .justifyContent(FlexAlign.Center)
  }
}