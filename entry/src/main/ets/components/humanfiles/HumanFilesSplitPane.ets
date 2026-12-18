/*
 * 个人文件宽屏主从容器（插件 FilesSection mid split 1:1）——
 * 左 = 列表区（列表 / 树 / 网格，由页面以 BuilderParam 注入）；
 * 右 = 详情栏（定宽，选中文件时渲染；目录选中不占详情槽）。
 * 断点与宽度由页面决定（App 以 BP_2COL=800 起分栏、详情 320vp）。
 */
@Component
export struct HumanFilesSplitPane {
  @Prop isDark: boolean = false;
  // 详情栏宽 / 是否渲染（页面常量传参：恒 320 / true，非运行期状态）
  detailW: number = 320;
  showDetail: boolean = false;

  @Builder
  emptyArea() {
  }

  @BuilderParam listArea: () => void = this.emptyArea;
  @BuilderParam detailArea: () => void = this.emptyArea;

  build() {
    Row() {
      Column() {
        this.listArea()
      }
      .layoutWeight(1)
      .height('100%')
      .alignItems(HorizontalAlign.Start)

      if (this.showDetail) {
        Divider()
          .vertical(true)
          .strokeWidth(1)
          .color($r('app.color.line'))
          .height('100%')
        Column() {
          this.detailArea()
        }
        .width(this.detailW)
        .height('100%')
        .padding({ left: 10 })
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .layoutWeight(1)
    .alignItems(VerticalAlign.Top)
  }
}
