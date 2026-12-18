/*
 * 个人文件面包屑（插件 Breadcrumbs 1:1）——根层不渲染；非根 = 路径段（可点回上层）
 * + 「↑ 上级」。单行横滚，避免挤压列表。
 */
import { t } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { hfBreadcrumbParts } from './HumanFilesLogic';

@Component
export struct HumanFilesBreadcrumbs {
  @Prop isDark: boolean = false;
  @Prop dirRel: string = '';
  onEnter: (dir: string) => void = (_dir: string): void => {};

  private parts(): string[] {
    return hfBreadcrumbParts(this.dirRel);
  }

  private pathAt(index: number): string {
    return this.parts().slice(0, index + 1).join('/');
  }

  private parentPath(): string {
    const p: string[] = this.parts();
    return p.length > 1 ? p.slice(0, p.length - 1).join('/') : '';
  }

  build() {
    if (this.parts().length === 0) {
      Row()
        .width('100%')
        .height(0)
    } else {
      Scroll() {
        Row({ space: 2 }) {
          ForEach(this.parts(), (seg: string, i: number): void => {
            if (i > 0) {
              Text('/')
                .fontSize(UiTokens.fsCaption)
                .fontColor($r('app.color.text_tertiary'))
            }
            Text(seg)
              .fontSize(UiTokens.fsCaption)
              .fontWeight(i === this.parts().length - 1 ? FontWeight.Bold : FontWeight.Normal)
              .fontColor(i === this.parts().length - 1
                ? $r('app.color.text_primary_strong') : $r('app.color.text_secondary'))
              .padding({ left: 4, right: 4, top: 8, bottom: 8 })
              .onClick((): void => {
                if (i < this.parts().length - 1) {
                  this.onEnter(this.pathAt(i));
                }
              })
          }, (seg: string, i: number): string => `${i}-${seg}`)
          Row({ space: 2 }) {
            Text('↑')
              .fontSize(UiTokens.fsCaption)
              .fontColor(accentColor(this.isDark))
            Text(t($r('app.string.at_files_parent')))
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.text_secondary'))
          }
          .padding({ left: 8, right: 8, top: 8, bottom: 8 })
          .borderRadius(8)
          .backgroundColor($r('app.color.card_bg'))
          .margin({ left: 6 })
          .onClick((): void => {
            this.onEnter(this.parentPath());
          })
        }
        .width('100%')
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
      .height(36)
    }
  }
}
