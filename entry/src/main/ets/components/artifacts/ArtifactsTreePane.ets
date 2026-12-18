/*
 * 团队产物左树（拆分自 pages/ArtifactsPage.ets）：
 * 项目产物（项目→任务→文件）/ 房间附件（类型→来源房间）两分支树。
 * 纯展示：数据以「新引用数组」（projectNodes / attachments）跨组件边界传入，
 * 选中/展开态与回调用 plain prop 传入，由页面持有状态并重渲驱动。
 * 节点外观与交互与拆分前 1:1（ellipsis+layoutWeight 体系、长按提示、点行选中+展开）。
 */
import { t, tf } from '../../services/I18n';
import { accentColor } from '../../theme/Accent';
import { UiTokens } from '../../theme/UiTokens';
import { truncateFilename } from '../../services/AtChat';
import {
  ArtProjectNode,
  ArtTaskNode,
  ArtSrcGroup,
  ArtFileEntry,
  KIND_ORDER,
  kindLabelOf,
  kindIconOf,
  kindColorOf,
  kindOf,
  kindFileCountOf,
  srcGroupsOf,
  projTooltipText,
  projSubText,
  baseNameOf
} from './ArtifactsModels';
import { WfStatusChip } from '../WfPanelsCommon';
import { ConfigurationConstant } from '@kit.AbilityKit';

@Component
export struct ArtifactsTreePane {
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  selectedKey: string = '';
  expandedKeys: string[] = [];
  projectNodes: ArtProjectNode[] = [];
  projectFilesCount: number = 0;
  attachments: ArtFileEntry[] = [];
  projectsLoadingMark: boolean = false;
  // 项目分支空态文案（页面传入：加载中 → 「加载中…」、已加载 → 「暂无项目」）
  projectsEmptyText: string = '';
  onSelect: (key: string) => void = (): void => {};
  onToggleExpand: (key: string) => void = (): void => {};

  private isExpanded(key: string): boolean {
    return this.expandedKeys.indexOf(key) >= 0;
  }

  private treeChromeSelected(key: string): boolean {
    return this.selectedKey === key;
  }

  private leafKind(ap: string): string {
    return kindOf(baseNameOf(ap));
  }

  @Builder
  rootNode(key: string, icon: Resource, label: string, count: number, loadingMark: boolean) {
    Row({ space: 6 }) {
      Image(this.isExpanded(key) ? $r('app.media.chevron_down') : $r('app.media.chevron_right'))
        .width(14)
        .height(14)
        .fillColor($r('app.color.text_tertiary'))
        .onClick((): void => {
          this.onToggleExpand(key);
        })
      Image(icon)
        .width(14)
        .height(14)
        .fillColor(accentColor(this.isDark))
      Text(`${label}（${count}${loadingMark ? '…' : ''}）`)
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 4, right: 8, top: 9, bottom: 9 })
    .borderRadius(10)
    .backgroundColor(this.treeChromeSelected(key) ? $r('app.color.card_bg') : Color.Transparent)
    .onClick((): void => {
      this.onSelect(key);
    })
  }

  @Builder
  projNode(pn: ArtProjectNode) {
    Row({ space: 6 }) {
      Image(this.isExpanded(`proj:${pn.meta.pid}`) ? $r('app.media.chevron_down')
        : $r('app.media.chevron_right'))
        .width(14)
        .height(14)
        .fillColor($r('app.color.text_tertiary'))
        .onClick((): void => {
          this.onToggleExpand(`proj:${pn.meta.pid}`);
        })
      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text(pn.meta.name)
            .fontSize(UiTokens.fsSecondary)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          if (pn.meta.status.length > 0) {
            WfStatusChip({ status: pn.meta.status })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        if (projSubText(pn.meta).length > 0) {
          Text(projSubText(pn.meta))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 20, right: 8, top: 7, bottom: 7 })
    .borderRadius(10)
    .backgroundColor(this.treeChromeSelected(`proj:${pn.meta.pid}`) ? $r('app.color.card_bg')
      : Color.Transparent)
    .gesture(LongPressGesture().onAction((): void => {
      this.getUIContext().getPromptAction().showDialog({ message: projTooltipText(pn.meta) });
    }))
    .onClick((): void => {
      this.onSelect(`proj:${pn.meta.pid}`);
    })
  }

  @Builder
  taskNode(mPid: string, taskId: string, pathCount: number) {
    Row({ space: 6 }) {
      Image(this.isExpanded(`task:${mPid}:${taskId}`) ? $r('app.media.chevron_down')
        : $r('app.media.chevron_right'))
        .width(14)
        .height(14)
        .fillColor($r('app.color.text_tertiary'))
        .onClick((): void => {
          this.onToggleExpand(`task:${mPid}:${taskId}`);
        })
      Text(`${taskId.slice(0, 12)}…`)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Text(`（${pathCount}）`)
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
    }
    .width('100%')
    .padding({ left: 34, right: 8, top: 7, bottom: 7 })
    .borderRadius(10)
    .backgroundColor(this.treeChromeSelected(`task:${mPid}:${taskId}`)
      ? $r('app.color.card_bg') : Color.Transparent)
    .onClick((): void => {
      this.onSelect(`task:${mPid}:${taskId}`);
    })
  }

  @Builder
  fileLeaf(mPid: string, taskId: string, ap: string) {
    Row({ space: 6 }) {
      Image(kindIconOf(this.leafKind(ap)))
        .width(12)
        .height(12)
        .fillColor(kindColorOf(this.leafKind(ap), this.isDark))
      Text(truncateFilename(baseNameOf(ap)))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 50, right: 8, top: 6, bottom: 6 })
    .borderRadius(10)
    .backgroundColor(this.treeChromeSelected(`pf:${mPid}:${taskId}:${ap}`)
      ? $r('app.color.card_bg') : Color.Transparent)
    .onClick((): void => {
      this.onSelect(`pf:${mPid}:${taskId}:${ap}`);
    })
  }

  @Builder
  kindNode(k: string) {
    Row({ space: 6 }) {
      Image(this.isExpanded(`kind:${k}`) ? $r('app.media.chevron_down')
        : $r('app.media.chevron_right'))
        .width(14)
        .height(14)
        .fillColor($r('app.color.text_tertiary'))
        .onClick((): void => {
          this.onToggleExpand(`kind:${k}`);
        })
      Image(kindIconOf(k))
        .width(13)
        .height(13)
        .fillColor(kindColorOf(k, this.isDark))
      Text(`${t(kindLabelOf(k))}（${kindFileCountOf(this.attachments, k)}）`)
        .fontSize(UiTokens.fsBody)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary_strong'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 20, right: 8, top: 9, bottom: 9 })
    .borderRadius(10)
    .backgroundColor(this.treeChromeSelected(`kind:${k}`) ? $r('app.color.card_bg')
      : Color.Transparent)
    .onClick((): void => {
      this.onSelect(`kind:${k}`);
    })
  }

  @Builder
  srcNode(k: string, g: ArtSrcGroup) {
    Row({ space: 6 }) {
      Column({ space: 2 }) {
        Text(g.source)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(tf($r('app.string.at_art_src_files'), g.count))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 34, right: 8, top: 7, bottom: 7 })
    .borderRadius(10)
    .backgroundColor(this.treeChromeSelected(`asrc:${k}:${g.source}`) ? $r('app.color.card_bg')
      : Color.Transparent)
    .onClick((): void => {
      this.onSelect(`asrc:${k}:${g.source}`);
    })
  }

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  build() {
    Column({ space: 2 }) {
      this.rootNode('projects', $r('app.media.boxes'), t($r('app.string.at_art_projects')),
        this.projectFilesCount, this.projectsLoadingMark)
      if (this.isExpanded('projects')) {
        if (this.projectNodes.length === 0) {
          Text(this.projectsEmptyText.length > 0 ? this.projectsEmptyText
            : t($r('app.string.at_art_proj_empty')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_tertiary'))
            .padding({ left: 36, right: 8, top: 8, bottom: 8 })
            .alignSelf(ItemAlign.Start)
        } else {
          ForEach(this.projectNodes, (pn: ArtProjectNode): void => {
            this.projNode(pn)
            if (this.isExpanded(`proj:${pn.meta.pid}`)) {
              ForEach(pn.tasks, (tn: ArtTaskNode): void => {
                this.taskNode(pn.meta.pid, tn.taskId, tn.paths.length)
                if (this.isExpanded(`task:${pn.meta.pid}:${tn.taskId}`)) {
                  ForEach(tn.paths, (ap: string): void => {
                    this.fileLeaf(pn.meta.pid, tn.taskId, ap)
                  }, (ap: string): string => ap)
                }
              }, (tn: ArtTaskNode): string => tn.taskId)
            }
          }, (pn: ArtProjectNode): string => pn.meta.pid)
        }
      }
      this.rootNode('attachments', $r('app.media.archive'), t($r('app.string.at_art_attachments')),
        this.attachments.length, false)
      if (this.isExpanded('attachments')) {
        ForEach(KIND_ORDER, (k: string): void => {
          this.kindNode(k)
          if (this.isExpanded(`kind:${k}`)) {
            ForEach(srcGroupsOf(this.attachments, k), (g: ArtSrcGroup): void => {
              this.srcNode(k, g)
            }, (g: ArtSrcGroup): string => g.source)
          }
        }, (k: string): string => k)
      }
    }
    .width('100%')
  }
}
