/*
 * 个人文件工具条（插件 FilesToolbar 1:1；窄屏按「顶部太占地方」反馈压缩）——
 *   宽（≥700vp）：① 视图切换（列表 / 树 / 网格）+ 全局搜索（跨目录名称/路径）
 *     ② 配额行（进度 + 已用/共；无限制文案；获取失败；编辑配额 admin）
 *     ③ 动作行（上传文件 / 新建文件夹 / 回收站 + 徽标 / 刷新 / 多选 / 同步设置）；
 *   窄（<700vp）：压成 1 行 44vp（视图切换 + 搜索 flex1 + ⋯ 菜单；动作 chip 全部
 *     收进菜单、含编辑配额）+ 1 条细行 ≤28vp（配额文案 / 条目数 / 递归 toggle）。
 * 纯展示：状态以 @Prop 传入（父状态变更须触发本组件重绘；普通属性变更
 * 只更新成员值不重跑 build()，配额行会停在「加载中…」），动作回调交页面执行。
 */
import { LengthMetrics } from '@kit.ArkUI';
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor, accentBgColor } from '../../theme/Accent';
import { HfQuota } from '../../services/AtHumanFilesModels';
import { hfQuotaFormatValue } from './HumanFilesLogic';
import { hfMenuItem } from './HumanFilesRowMenu';

@Component
export struct HumanFilesToolbar {
  @Prop isDark: boolean = false;
  // 窄屏（页面 pageW < 600vp；插件 VIEW_SEG_CSS ≤600px 隐藏 label）→ 视图切换只显图标
  @Prop narrow: boolean = false;
  // 窄屏（页面 pageW < 700vp）→ 5 个动作收拢为单个「更多」菜单
  @Prop compactActions: boolean = false;
  // 视图（'list' | 'tree' | 'grid'）——@Prop：页面 @State view 变更须触发本组件
  // 重绘（普通属性变更不刷新 build()，分段高亮会停留在旧视图）
  @Prop view: string = 'list';
  // 搜索输入（原始值）+ 是否不足 2 字符
  @Prop @Watch('syncSearchText') searchRaw: string = '';
  @State private searchText: string = '';
  @Prop searchTooShort: boolean = false;
  @Prop quota: HfQuota | null = null;
  @Prop quotaFailed: boolean = false;
  // 配额「加载中…」的唯一来源（页面 quotaLoading = 配额请求在途）
  @Prop quotaLoading: boolean = false;
  @Prop canEditQuota: boolean = true;
  @Prop trashCount: number = 0;
  @Prop multiSelect: boolean = false;
  // 忙碌态：禁用入口 + 进度反馈（防重复提交）
  @Prop refreshing: boolean = false;
  @Prop uploadBusy: boolean = false;
  @Prop quotaBusy: boolean = false;
  // 窄屏细行（≤28vp）数据：条目数 / 递归（页面 @State → @Prop 保响应式）
  @Prop entryCount: number = 0;
  @Prop recursive: boolean = false;
  @Prop canRecursive: boolean = true;
  // 同步入口可见性：设备无 FolderObtain（手机）隐藏；默认 true 不影响其它调用方
  @Prop syncSupported: boolean = true;
  onView: (index: number) => void = (_index: number): void => {};
  onSearch: (raw: string) => void = (_raw: string): void => {};
  onSearchClear: () => void = (): void => {};
  onUpload: () => void = (): void => {};
  onNewFolder: () => void = (): void => {};
  onTrash: () => void = (): void => {};
  onSyncSettings: () => void = (): void => {};
  onRefresh: () => void = (): void => {};
  onMultiSelectToggle: () => void = (): void => {};
  onEditQuota: () => void = (): void => {};
  onRetryQuota: () => void = (): void => {};
  onRecursiveToggle: (v: boolean) => void = (_v: boolean): void => {};

  private viewLabels(): Resource[] {
    return [
      $r('app.string.at_files_view_list'),
      $r('app.string.at_files_view_tree'),
      $r('app.string.at_files_view_grid')
    ];
  }

  aboutToAppear(): void {
    this.searchText = this.searchRaw;
  }

  // 父侧清空（刷新 / 面包屑 / 返回键）→ 输入框同步清空
  syncSearchText(): void {
    if (this.searchText !== this.searchRaw) {
      this.searchText = this.searchRaw;
    }
  }

  private viewIndex(): number {
    if (this.view === 'tree') {
      return 1;
    }
    if (this.view === 'grid') {
      return 2;
    }
    return 0;
  }

  // 视图段图标（插件 ListIcon / TreeIcon / GridIcon；网格复用仓内 layout_grid）
  private viewIcon(index: number): Resource {
    if (index === 1) {
      return $r('app.media.ic_view_tree');
    }
    if (index === 2) {
      return $r('app.media.layout_grid');
    }
    return $r('app.media.ic_view_list');
  }

  // 视图分段按钮（插件 viewSegBtnStyle 1:1：44 触控盒、1px 边框 r6、gap 6；
  // 激活 = accentBg 浅底 + 加粗主文本；窄屏隐藏 label 只显图标）
  @Builder
  viewSegBtn(index: number) {
    Row({ space: 6 }) {
      Image(this.viewIcon(index))
        .width(16)
        .height(16)
        .fillColor(this.viewIndex() === index ? $r('app.color.text_primary_strong')
          : $r('app.color.text_secondary'))
      if (!this.narrow) {
        Text(t(this.viewLabels()[index]))
          .fontSize(UiTokens.fsCaption)
          .fontWeight(this.viewIndex() === index ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(this.viewIndex() === index ? $r('app.color.text_primary_strong')
            : $r('app.color.text_secondary'))
          .maxLines(1)
      }
    }
    .height(44)
    .constraintSize({ minWidth: 44 })
    .padding({ left: 10, right: 10 })
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .borderRadius(6)
    .backgroundColor(this.viewIndex() === index ? accentBgColor(this.isDark) : Color.Transparent)
    .border({ width: 1, color: $r('app.color.line'), radius: 6 })
    .onClick((): void => {
      this.onView(index);
    })
  }

  // 视图切换组（插件 role=group 1:1：3 按钮 gap 4，宽度随内容、不固定 150）
  @Builder
  viewSegGroup() {
    Row({ space: 4 }) {
      this.viewSegBtn(0)
      this.viewSegBtn(1)
      this.viewSegBtn(2)
    }
    .alignItems(VerticalAlign.Center)
  }

  // 全局搜索框（跨目录名称/路径；<2 字符只提示不触发由页面 query() 判定）
  @Builder
  searchField() {
    Search({ value: this.searchText, placeholder: t($r('app.string.at_files_search_ph')) })
      .height(40)
      .width('100%')
      .textFont({ size: UiTokens.fsSecondary })
      .fontColor($r('app.color.text_primary_strong'))
      .placeholderColor($r('app.color.placeholder'))
      .backgroundColor($r('app.color.card_bg'))
      .borderRadius(10)
      .onChange((v: string): void => {
        if (v.length === 0 && this.searchText.length > 0) {
          this.searchText = '';
          this.onSearchClear();
        } else {
          this.searchText = v;
          this.onSearch(v);
        }
      })
  }

  private hasLimit(): boolean {
    return this.quota !== null && this.quota.quotaBytes !== null && (this.quota.quotaBytes as number) > 0;
  }

  private percent(): number {
    if (!this.hasLimit() || this.quota === null) {
      return 0;
    }
    const p: number = (this.quota.usedBytes / (this.quota.quotaBytes as number)) * 100;
    return p > 100 ? 100 : Math.round(p);
  }

  private quotaText(): string {
    const q: HfQuota | null = this.quota;
    if (this.quotaFailed) {
      return t($r('app.string.at_files_quota_fail'));
    }
    if (this.quotaLoading || q === null) {
      return t($r('app.string.common_loading'));
    }
    if (this.hasLimit()) {
      return tf($r('app.string.at_files_quota_used_of'), hfQuotaFormatValue(q.usedBytes),
        hfQuotaFormatValue(q.quotaBytes as number));
    }
    return tf($r('app.string.at_files_quota_used_unlimited'), hfQuotaFormatValue(q.usedBytes));
  }

  // 动作 chip（图标 + 文字；36vp 高 + 10 内边距 → 命中区 ≥44vp）
  // 忙碌 = 内嵌 14vp spinner + 文字替换；禁用 = 0.4 透明度且不响应点击
  // 动态状态必须在 builder 体内直接读本组件成员（按 kind 查表）：
  // 基本类型形参传动态值时，参数变化不触发 builder 体重新求值
  // （刷新 chip 整个刷新周期停在旧帧；同为 @Builder 的 viewSegBtn 因体内
  // 直读 this.view 而即时生效），故不按 label/enabled/busy 传参
  @Builder
  actionChip(icon: Resource, kind: number, onTap: () => void) {
    Row({ space: 6 }) {
      if (this.chipBusy(kind)) {
        LoadingProgress()
          .width(14)
          .height(14)
          .color(accentColor(this.isDark))
      } else {
        Image(icon)
          .width(15)
          .height(15)
          .fillColor(this.chipActive(kind) ? accentColor(this.isDark) : $r('app.color.text_secondary'))
      }
      Text(this.chipLabel(kind))
        .fontSize(UiTokens.fsCaption)
        .fontColor(this.chipActive(kind) ? accentColor(this.isDark) : $r('app.color.text_primary_strong'))
        .maxLines(1)
    }
    .height(36)
    .padding({ left: 10, right: 10 })
    .borderRadius(10)
    .backgroundColor($r('app.color.card_bg'))
    .border({
      width: 1,
      color: this.chipActive(kind) ? accentColor(this.isDark) : $r('app.color.line'),
      radius: 10
    })
    .alignItems(VerticalAlign.Center)
    .opacity(this.chipEnabled(kind) ? 1 : 0.4)
    .enabled(this.chipEnabled(kind))
    .onClick((): void => {
      onTap();
    })
  }

  // chip 种类：0=上传 1=新建文件夹 3=刷新 4=多选 5=同步设置（回收站 chip 独立，不走此表）
  private chipLabel(kind: number): string {
    if (kind === 0) {
      return this.uploadBusy ? t($r('app.string.at_files_upload_picking')) : t($r('app.string.at_files_upload'));
    }
    if (kind === 1) {
      return t($r('app.string.at_files_new_folder'));
    }
    if (kind === 3) {
      return this.refreshing ? t($r('app.string.at_files_refreshing')) : t($r('app.string.common_refresh'));
    }
    if (kind === 5) {
      return t($r('app.string.at_filesync_set_title'));
    }
    return t($r('app.string.at_files_multi'));
  }

  private chipBusy(kind: number): boolean {
    if (kind === 0) {
      return this.uploadBusy;
    }
    if (kind === 3) {
      return this.refreshing;
    }
    return false;
  }

  private chipActive(kind: number): boolean {
    return kind === 4 && this.multiSelect;
  }

  private chipEnabled(kind: number): boolean {
    if (kind === 0) {
      return !this.uploadBusy;
    }
    if (kind === 3) {
      return !this.refreshing;
    }
    // kind 4（多选）无门：插件多选按钮无 disabled 条件（原 canMulti 门
    // 因页面未传参导致宽屏 chip 恒禁用，已删）
    return true;
  }

  @Builder
  trashChip() {
    Row({ space: 6 }) {
      Image($r('app.media.trash_2'))
        .width(15)
        .height(15)
        .fillColor($r('app.color.text_secondary'))
      Text(t($r('app.string.at_files_trash_title')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
      if (this.trashCount > 0) {
        Text(`${this.trashCount}`)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_primary_strong'))
          .padding({ left: 6, right: 6 })
          .borderRadius(9)
          .backgroundColor($r('app.color.card_surface'))
      }
    }
    .height(36)
    .padding({ left: 10, right: 10 })
    .borderRadius(10)
    .backgroundColor($r('app.color.card_bg'))
    .border({ width: 1, color: $r('app.color.line'), radius: 10 })
    .alignItems(VerticalAlign.Center)
    .onClick((): void => {
      this.onTrash();
    })
  }

  // 「更多」菜单内容（窄屏收拢后的 5 项动作，顺序与动作行一致；菜单项复用行菜单样式）
  @Builder
  moreMenu() {
    Menu() {
      hfMenuItem({
        icon: $r('app.media.icon_add_file'),
        label: t($r('app.string.at_files_upload')),
        danger: false,
        onTap: (): void => {
          this.onUpload();
        }
      })
      hfMenuItem({
        icon: $r('app.media.folder'),
        label: t($r('app.string.at_files_new_folder')),
        danger: false,
        onTap: (): void => {
          this.onNewFolder();
        }
      })
      hfMenuItem({
        icon: $r('app.media.trash_2'),
        label: t($r('app.string.at_files_trash_title')),
        danger: false,
        onTap: (): void => {
          this.onTrash();
        }
      })
      hfMenuItem({
        icon: $r('app.media.refresh_cw'),
        label: t($r('app.string.common_refresh')),
        danger: false,
        onTap: (): void => {
          this.onRefresh();
        }
      })
      hfMenuItem({
        icon: $r('app.media.check'),
        label: t($r('app.string.at_files_multi')),
        danger: false,
        onTap: (): void => {
          this.onMultiSelectToggle();
        }
      })
      // 编辑配额：原独立按钮（宽屏配额行保留），窄屏收进本菜单（onClick 逻辑不变）
      hfMenuItem({
        icon: $r('app.media.folder'),
        label: t($r('app.string.at_files_quota_edit')),
        danger: false,
        onTap: (): void => {
          this.onEditQuota();
        }
      })
      if (this.syncSupported) {
        hfMenuItem({
          icon: $r('app.media.gear'),
          label: t($r('app.string.at_filesync_set_title')),
          danger: false,
          onTap: (): void => {
            this.onSyncSettings();
          }
        })
      }
    }
  }

  // 窄屏 ① 行右侧 ⋯ 入口（44×44 触控盒；菜单 = 动作 chip 全集 + 编辑配额）
  @Builder
  moreIconButton() {
    Row() {
      Image($r('app.media.icon_card_more'))
        .width(18)
        .height(18)
        .fillColor($r('app.color.text_secondary'))
    }
    .width(44)
    .height(44)
    .justifyContent(FlexAlign.Center)
    .borderRadius(10)
    .backgroundColor($r('app.color.card_bg'))
    .border({ width: 1, color: $r('app.color.line'), radius: 10 })
    .bindMenu(this.moreMenu())
  }

  // 窄屏细行（≤28vp）：配额文案（左）/ 条目数（中）/ 递归 toggle（右）。
  // 与宽屏配额行同一 quotaText() 口径；获取失败只显「配额获取失败」
  // （重试走 ⋯ 菜单「刷新」，细行不放按钮保 28vp 上限）。
  // 体内直读本组件 @Prop（动态值传参会停旧帧，见 actionChip 注释）。
  @Builder
  thinRow() {
    Row() {
      Column() {
        Text(this.quotaText())
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .textAlign(TextAlign.Start)
      }
      .layoutWeight(1)
      Column() {
        Text(this.entryCount > 0 ? tf($r('app.string.at_files_count'), this.entryCount) : '')
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .textAlign(TextAlign.Center)
      }
      .layoutWeight(1)
      Row({ space: 6 }) {
        // 小号 switch（40×20）：默认 28vp 高会把细行撑破 28vp 上限
        Toggle({ type: ToggleType.Switch, isOn: this.recursive })
          .width(40)
          .height(20)
          .selectedColor(accentColor(this.isDark))
          .enabled(this.canRecursive || this.recursive)
          .onChange((v: boolean): void => {
            this.onRecursiveToggle(v);
          })
        Text(t($r('app.string.at_files_recursive')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_secondary'))
      }
      .layoutWeight(1)
      .justifyContent(FlexAlign.End)
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height(22)
    .alignItems(VerticalAlign.Center)
  }

  build() {
    // 窄屏收紧间距（padding 8 / space 6）压高度；宽屏保持 12/10 现状不劣化
    Column({ space: this.compactActions ? 6 : 10 }) {
      if (this.compactActions) {
        // 窄屏（<700vp，含 <600vp 视图按钮只显图标）：① 行 1 行 44vp——
        // 视图切换 + 搜索 flex1 + ⋯ 菜单（动作 chip 全收进菜单，含编辑配额）
        Row({ space: 8 }) {
          this.viewSegGroup()

          Column() {
            this.searchField()
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          this.moreIconButton()
        }
        .width('100%')
        .height(44)
        .alignItems(VerticalAlign.Center)
        // ② 细行（≤28vp）：配额文案 / 条目数 / 递归 toggle
        this.thinRow()
      } else {
        // 宽屏（≥700vp）：① 视图切换 + 搜索同行（保持现状）
        Row({ space: 10 }) {
          this.viewSegGroup()

          Column({ space: 2 }) {
            this.searchField()
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)

        // ② 配额行（宽屏保留进度条 / 重试 / 编辑配额按钮；窄屏改由上方细行承担）
        Row({ space: 8 }) {
          Image($r('app.media.folder'))
            .width(15)
            .height(15)
            .fillColor($r('app.color.text_secondary'))
          if (this.hasLimit()) {
            Progress({ value: this.percent(), total: 100, type: ProgressType.Linear })
              .width(110)
              .color(accentColor(this.isDark))
              .backgroundColor($r('app.color.card_bg'))
          }
          Text(this.quotaText())
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (this.quotaFailed) {
            Text(t($r('app.string.common_retry')))
              .fontSize(UiTokens.fsChip)
              .fontColor(accentColor(this.isDark))
              .padding({ left: 10, right: 10 })
              .height(30)
              .borderRadius(15)
              .backgroundColor($r('app.color.card_bg'))
              .border({ width: 1, color: $r('app.color.line'), radius: 15 })
              .onClick((): void => {
                this.onRetryQuota();
              })
          }
          if (this.canEditQuota) {
            Text(t($r('app.string.at_files_quota_edit')))
              .fontSize(UiTokens.fsChip)
              .fontColor(accentColor(this.isDark))
              .padding({ left: 10, right: 10 })
              .height(30)
              .borderRadius(15)
              .backgroundColor($r('app.color.card_bg'))
              .border({ width: 1, color: $r('app.color.line'), radius: 15 })
              .opacity(this.quotaBusy ? 0.4 : 1)
              .enabled(!this.quotaBusy)
              .onClick((): void => {
                this.onEditQuota();
              })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }

      if (this.searchTooShort) {
        Text(t($r('app.string.at_files_search_too_short')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      }

      // ③ 动作行：宽屏保持 chip 行（自动换行）；窄屏动作全收进 ① 行 ⋯ 菜单
      if (!this.compactActions) {
        Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross: LengthMetrics.vp(8) } }) {
          this.actionChip($r('app.media.icon_add_file'), 0, (): void => {
            this.onUpload();
          })
          this.actionChip($r('app.media.folder'), 1, (): void => {
            this.onNewFolder();
          })
          this.trashChip()
          this.actionChip($r('app.media.refresh_cw'), 3, (): void => {
            this.onRefresh();
          })
          this.actionChip($r('app.media.check'), 4, (): void => {
            this.onMultiSelectToggle();
          })
          if (this.syncSupported) {
            this.actionChip($r('app.media.gear'), 5, (): void => {
              this.onSyncSettings();
            })
          }
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding(this.compactActions ? 8 : 12)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
    .alignItems(HorizontalAlign.Start)
  }
}
