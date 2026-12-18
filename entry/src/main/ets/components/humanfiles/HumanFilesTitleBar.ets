/*
 * 个人文件标题栏（沉浸 titleBar 的 stackBuilder 内容）——
 * 仅页面标题（插件文件页无标题栏动作；上传 / 排序 / 回收站 / 配额等
 * 全部在页内工具条，1:1 对齐 FilesToolbar）。
 */
import { t } from '../../services/I18n';

@Component
export struct HumanFilesTitleBar {
  @Prop isDark: boolean = false;

  build() {
    // 背景与模糊交给平台（沉浸 blur）；字色不显式指定：ADAPTIVE 材质栏底在深色下
    // 压到接近页面底色，titleColorOn 按纯 accent 算的字色在标题实际位置对比度崩溃，
    // 平台自适应才对——根 tab 同款口径，见 Index.ets 注释
    Row() {
      Text(t($r('app.string.at_files_title')))
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(56)
    // 平台返回箭头右缘 72vp，留 8vp 间距 → 标题左让 80vp 不重叠
    .padding({ left: 80, right: 16 })
    .alignItems(VerticalAlign.Center)
  }
}
