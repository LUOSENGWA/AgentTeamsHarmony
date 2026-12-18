/*
 * 项目文件面板（Web ProjectFiles.tsx 1:1 移植；聊天房 ⋯ 菜单入口，半模态形态）：
 * 数据源 = Controller 产物端点任务文件（workflow tasks_detail 声明的
 * result_path / spec_path / deliverables）——部署侧反代只暴露 Controller API，
 * 路由全表无房间/团队共享空间端点，房间级共享空间待上游文件 API PR。
 * 匹配 = roomMatchesProject 三源判据（与活动轨同源）；面板只显示当前房间项目
 * （聊天上下文只讲本群）。
 * 取数 = fetchWorkflowProjects（30s 模块缓存，刷新按钮 force 穿透）→ 逐项目
 * fetchProjectWorkflowDetail（?includeTasks=true&team= 防跨团队重名 409）→
 * parseTaskDetails 收集；单项目失败显形不静默（Web 旧版静默 continue = 黑盒）。
 * 下载/预览 = fetchBinary(artifactApiPath(...)) 带鉴权（与产物 tab 同源同通道）
 * → MediaActions 沙箱管线（系统预览 / 保存到 picker）。
 */

import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { t } from '../services/I18n';
import { AtConnection, emptyConnection } from '../services/ConnectionStore';
import { fetchBinary } from '../services/AtChat';
import {
  fetchWorkflowProjects,
  fetchProjectWorkflowDetail,
  parseTaskDetails,
  roomMatchesProject,
  artifactApiPath,
  wfStatusColor,
  WfLoadResult,
  TaskDetail
} from '../services/AtWorkflow';
import {
  safeNameOf,
  defaultNameOf,
  saveBytesToCache,
  canSystemPreview,
  saveCachedFileWithPicker,
  openCachedFilePreview,
  storageFailText
} from '../services/MediaActions';
import { accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { DialogFrame } from './DialogFrame';

/** 任务文件条目（产物端点 artifact 声明：result_path / spec_path / deliverables） */
class ProjectTaskFile {
  projectId: string = '';
  taskId: string = '';
  taskStatus: string = '';
  assignee: string = '';
  path: string = '';
  // 'result' | 'spec' | 'deliverable'
  kind: string = '';
}

/** 项目块（单项目拉取态 + 收集到的文件；换 groups 引用驱动行重渲） */
class ProjectFilesGroup {
  runId: string = '';
  title: string = '';
  status: string = '';
  teamId: string = '';
  files: ProjectTaskFile[] = [];
  err: string = '';
  loading: boolean = false;
  loaded: boolean = false;
}

/** 任务分组（项目内按 taskId 聚合渲染） */
class ProjectFileTaskGroup {
  taskId: string = '';
  assignee: string = '';
  status: string = '';
  files: ProjectTaskFile[] = [];
}

@Component
export struct ChatProjectFilesPanel {
  // 宿主参数（sheet 内容按宿主 build 重跑重赋）
  conn: AtConnection = emptyConnection();
  roomId: string = '';
  roomName: string = '';
  roomTopic: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;

  @State loading: boolean = false;
  @State groups: ProjectFilesGroup[] = [];
  @State busyKey: string = '';
  // 列表面信息（与 groups 同批落定，读侧同帧重建）：项目总数 / 失败分类与细节
  private eventsTotal: number = 0;
  private listErr: string = '';
  private listDetail: string = '';
  private gone: boolean = false;

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    this.gone = false;
    void this.load(false);
  }

  aboutToDisappear(): void {
    this.gone = true;
  }

  // ==================== 取数 ====================

  private async load(force: boolean): Promise<void> {
    this.loading = true;
    try {
      const res: WfLoadResult = await fetchWorkflowProjects(this.conn, force);
      if (this.gone) {
        return;
      }
      if (!res.apiOk) {
        this.listErr = res.failReason;
        this.listDetail = res.failDetail.length > 220 ? res.failDetail.slice(0, 220) : res.failDetail;
        this.eventsTotal = 0;
        this.groups = [];
        return;
      }
      this.listErr = '';
      this.listDetail = '';
      this.eventsTotal = res.events.length;
      // 只显示当前房间项目（Web 同口径：「其他项目」折叠区已移除）
      const next: ProjectFilesGroup[] = [];
      for (const ev of res.events) {
        if (!roomMatchesProject(this.roomId, this.roomName, this.roomTopic, ev)) {
          continue;
        }
        const prev: ProjectFilesGroup | null = this.findGroup(ev.runId);
        if (force || prev === null) {
          const g: ProjectFilesGroup = new ProjectFilesGroup();
          g.runId = ev.runId;
          g.title = ev.title.length > 0 ? ev.title : ev.runId;
          g.status = ev.status;
          g.teamId = ev.teamId;
          next.push(g);
        } else {
          next.push(prev);
        }
      }
      this.groups = next;
      for (const g of next) {
        if (!g.loaded && !g.loading) {
          void this.loadOne(g);
        }
      }
    } finally {
      if (!this.gone) {
        this.loading = false;
      }
    }
  }

  private findGroup(runId: string): ProjectFilesGroup | null {
    for (const g of this.groups) {
      if (g.runId === runId) {
        return g;
      }
    }
    return null;
  }

  private async loadOne(g: ProjectFilesGroup): Promise<void> {
    if (g.loading) {
      return;
    }
    g.loading = true;
    g.err = '';
    this.rebumpGroups();
    try {
      const wf: Record<string, Object> = await fetchProjectWorkflowDetail(this.conn, g.runId, g.teamId);
      const v: Object = wf['tasks_detail'];
      const details: TaskDetail[] = parseTaskDetails(Array.isArray(v) ? v as Object[] : []);
      const files: ProjectTaskFile[] = [];
      for (const d of details) {
        this.pushFile(files, g.runId, d, d.resultPath, 'result');
        this.pushFile(files, g.runId, d, d.specPath, 'spec');
        for (const p of d.deliverables) {
          this.pushFile(files, g.runId, d, p, 'deliverable');
        }
      }
      g.files = files;
      g.loaded = true;
    } catch (e) {
      // 单项目拉取失败显形（Web 同口径：Alert 展示原因，不再静默 continue）
      g.err = e instanceof Error ? e.message : String(e);
    }
    if (!this.gone) {
      g.loading = false;
      this.rebumpGroups();
    }
  }

  /** 组字段变更不可直接观察：换 groups 整引用驱动行重渲（主列表同款惯用法） */
  private rebumpGroups(): void {
    const arr: ProjectFilesGroup[] = [];
    for (const g of this.groups) {
      arr.push(g);
    }
    this.groups = arr;
  }

  private pushFile(out: ProjectTaskFile[], projectId: string, d: TaskDetail, path: string,
    kind: string): void {
    if (path.trim().length === 0 || d.taskId.length === 0) {
      return;
    }
    const f: ProjectTaskFile = new ProjectTaskFile();
    f.projectId = projectId;
    f.taskId = d.taskId;
    f.taskStatus = d.status;
    f.assignee = d.assignedTo;
    f.path = path;
    f.kind = kind;
    out.push(f);
  }

  // ==================== 文件出口（与产物 tab 同源：鉴权下载 → 沙箱 → 预览/保存） ====================

  private basenameOf(path: string): string {
    const seg: string[] = path.split('/').filter((s: string): boolean => s.length > 0);
    return seg.length > 0 ? seg[seg.length - 1] : path;
  }

  private fileNameOf(f: ProjectTaskFile): string {
    const base: string = this.basenameOf(f.path);
    return safeNameOf(base.length > 0 ? base : defaultNameOf('file'), 'file');
  }

  private fileKey(f: ProjectTaskFile): string {
    return `${f.projectId}/${f.taskId}/${f.kind}/${f.path}`;
  }

  // 主点击 = 预览（Web 同款：弹窗预览不直接跳外部应用；不支持的类型提示无预览）
  private async openPreview(f: ProjectTaskFile): Promise<void> {
    if (this.busyKey.length > 0) {
      return;
    }
    this.busyKey = this.fileKey(f);
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const bytes: Uint8Array = await fetchBinary(this.conn, artifactApiPath(f.projectId, f.taskId, f.path));
      const name: string = this.fileNameOf(f);
      const saved: string = saveBytesToCache(ctx, bytes, name);
      if (canSystemPreview(name)) {
        await openCachedFilePreview(ctx, saved, name);
      } else {
        this.getUIContext().getPromptAction().showToast({ message: t($r('app.string.at_chat_no_preview')) });
      }
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: storageFailText(e as Error, t($r('app.string.at_art_download_failed'))) });
    }
    this.busyKey = '';
  }

  // 独立下载 = 系统「保存到」picker（false = 用户取消，不提示）
  private async downloadFile(f: ProjectTaskFile): Promise<void> {
    if (this.busyKey.length > 0) {
      return;
    }
    this.busyKey = this.fileKey(f);
    const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const bytes: Uint8Array = await fetchBinary(this.conn, artifactApiPath(f.projectId, f.taskId, f.path));
      const name: string = this.fileNameOf(f);
      const saved: string = saveBytesToCache(ctx, bytes, name);
      await saveCachedFileWithPicker(ctx, saved, name);
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: storageFailText(e as Error, t($r('app.string.at_art_download_failed'))) });
    }
    this.busyKey = '';
  }

  // ==================== 视图辅助 ====================

  private listErrText(): string {
    if (this.listErr === 'auth') {
      return t($r('app.string.at_art_fail_auth'));
    }
    if (this.listErr === 'not_deployed') {
      return t($r('app.string.at_art_fail_404'));
    }
    return t($r('app.string.at_art_fail_error'));
  }

  // Web antd Tag 色同口径：结果=绿 / 任务书=蓝 / 交付物=紫
  private kindLabel(kind: string): string {
    if (kind === 'result') {
      return t($r('app.string.at_proj_files_kind_result'));
    }
    if (kind === 'spec') {
      return t($r('app.string.at_proj_files_kind_spec'));
    }
    return t($r('app.string.at_proj_files_kind_deliverable'));
  }

  private kindColor(kind: string): ResourceColor {
    if (kind === 'result') {
      return $r('app.color.status_success');
    }
    if (kind === 'spec') {
      return $r('app.color.stat_running');
    }
    return $r('app.color.wf_purple');
  }

  private indexOfTask(list: ProjectFileTaskGroup[], taskId: string): number {
    for (let i = 0; i < list.length; i++) {
      if (list[i].taskId === taskId) {
        return i;
      }
    }
    return -1;
  }

  private taskGroupsOf(g: ProjectFilesGroup): ProjectFileTaskGroup[] {
    const out: ProjectFileTaskGroup[] = [];
    for (const f of g.files) {
      const idx: number = this.indexOfTask(out, f.taskId);
      if (idx >= 0) {
        out[idx].files.push(f);
        continue;
      }
      const tg: ProjectFileTaskGroup = new ProjectFileTaskGroup();
      tg.taskId = f.taskId;
      tg.assignee = f.assignee;
      tg.status = f.taskStatus;
      tg.files.push(f);
      out.push(tg);
    }
    return out;
  }

  @Builder
  taskGroupBlock(tg: ProjectFileTaskGroup) {
    Column() {
      Row() {
        Text(tg.taskId)
          .fontSize(10.5)
          .fontFamily('monospace')
          .fontColor($r('app.color.text_secondary'))
        if (tg.assignee.length > 0) {
          Text(`· ${tg.assignee}`)
            .fontSize(10.5)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 4 })
        }
        if (tg.status.length > 0) {
          Text(`· ${tg.status}`)
            .fontSize(10.5)
            .fontColor($r('app.color.text_tertiary'))
            .margin({ left: 4 })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 8, bottom: 4 })
      ForEach(tg.files, (f: ProjectTaskFile): void => {
        this.fileRow(f)
      }, (f: ProjectTaskFile): string => this.fileKey(f))
    }
    .width('100%')
  }

  @Builder
  fileRow(f: ProjectTaskFile) {
    Row() {
      Text(this.kindLabel(f.kind))
        .fontSize(10)
        .fontColor(Color.White)
        .padding({ left: 5, right: 5, top: 1, bottom: 1 })
        .borderRadius(4)
        .backgroundColor(this.kindColor(f.kind))
      Text(this.basenameOf(f.path).length > 0 ? this.basenameOf(f.path) : f.path)
        .fontSize(11.5)
        .fontColor(accentColor(this.isDark))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ left: 6, right: 6 })
        .onClick((): void => {
          void this.openPreview(f);
        })
      Text(t($r('app.string.common_download')))
        .fontSize(10.5)
        .fontColor($r('app.color.btn_gray_text'))
        .padding({ left: 8, right: 8, top: 2, bottom: 2 })
        .borderRadius(6)
        .backgroundColor($r('app.color.card_bg'))
        .opacity(this.busyKey === this.fileKey(f) ? 0.5 : 1)
        .onClick((): void => {
          void this.downloadFile(f);
        })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ top: 3, bottom: 3, left: 6, right: 6 })
    .borderRadius(6)
  }

  @Builder
  groupCard(g: ProjectFilesGroup) {
    Column() {
      Row() {
        Text(g.title)
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(g.status.length > 0 ? g.status : '?')
          .fontSize(10)
          .fontColor(Color.White)
          .padding({ left: 6, right: 6, top: 1, bottom: 1 })
          .borderRadius(5)
          .backgroundColor(wfStatusColor(g.status))
        if (g.loading) {
          LoadingProgress()
            .width(13)
            .height(13)
            .margin({ left: 8 })
            .color(accentColor(this.isDark))
        } else if (g.loaded || g.err.length > 0) {
          Image($r('app.media.refresh_cw'))
            .width(12)
            .height(12)
            .fillColor($r('app.color.text_tertiary'))
            .margin({ left: 8 })
            .onClick((): void => {
              void this.loadOne(g);
            })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (g.err.length > 0) {
        Row() {
          Text(t($r('app.string.at_proj_files_load_failed')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
            .margin({ right: 6 })
          Text(g.err)
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .padding({ top: 8 })
      } else if (g.loaded && g.files.length === 0) {
        Text(t($r('app.string.at_proj_files_no_files')))
          .fontSize(11.5)
          .fontColor($r('app.color.text_secondary'))
          .padding({ top: 8 })
      } else if (g.files.length > 0) {
        ForEach(this.taskGroupsOf(g), (tg: ProjectFileTaskGroup): void => {
          this.taskGroupBlock(tg)
        }, (tg: ProjectFileTaskGroup): string => tg.taskId)
      }
    }
    .width('100%')
    .padding(10)
    .borderRadius(10)
    .border({ width: 1, color: $r('app.color.line') })
    .backgroundColor($r('app.color.card_glass'))
    .margin({ bottom: 10 })
  }

  // 标题栏动作：刷新（force 穿透 30s 模块缓存）——插件口径头部动作
  // 在标题栏 ✕ 左边，不再占内容区头行
  @Builder
  titleRefresh() {
    Image($r('app.media.refresh_cw'))
      .width(15)
      .height(15)
      .fillColor($r('app.color.text_secondary'))
      .onClick((): void => {
        void this.load(true);
      })
  }

  build() {
    // 取数态（groups/busyKey）在本组件 → frame 下推组件内；
    // 无 onClose 回调 → 不渲染 X；滚动由 frame 的内容区 Scroll 提供
    DialogFrame({
      title: t($r('app.string.at_proj_files_title')),
      titleAction: (): void => {
        this.titleRefresh()
      },
      content: (): void => {
        this.filesBody();
      }
    })
  }

  @Builder
  filesBody() {
    Column() {
      // 头行：房间名（刷新已进 frame 标题栏 titleAction；空房间名整行不显）
      if (this.roomName.length > 0) {
        Text(this.roomName)
          .fontSize(11.5)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 200 })
          .width('100%')
          .margin({ bottom: 10 })
      }

      if (this.loading) {
        // Scroll 内容高不定：占位留白代替 layoutWeight 垂直居中
        Column() {
          LoadingProgress()
            .width(28)
            .height(28)
            .color(accentColor(this.isDark))
        }
        .width('100%')
        .padding({ top: 40, bottom: 40 })
        .justifyContent(FlexAlign.Center)
      } else if (this.listErr.length > 0) {
        Column() {
          Text(this.listErrText())
            .fontSize(12.5)
            .fontColor($r('app.color.text_primary_strong'))
            .textAlign(TextAlign.Center)
          if (this.listDetail.length > 0) {
            Text(this.listDetail)
              .fontSize(UiTokens.fsChip)
              .fontColor($r('app.color.text_secondary'))
              .textAlign(TextAlign.Center)
              .margin({ top: 6 })
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          Text(t($r('app.string.common_refresh')))
            .fontSize(UiTokens.fsCaption)
            .fontColor(Color.White)
            .padding({ left: 16, right: 16, top: 6, bottom: 6 })
            .borderRadius(8)
            .backgroundColor(accentColor(this.isDark))
            .margin({ top: 12 })
        }
        .width('100%')
        .padding({ top: 40, bottom: 40, left: 24, right: 24 })
        .justifyContent(FlexAlign.Center)
      } else if (this.eventsTotal === 0) {
        Column() {
          Text(t($r('app.string.at_proj_files_empty_workflow')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .padding({ top: 40, bottom: 40, left: 24, right: 24 })
        .justifyContent(FlexAlign.Center)
      } else if (this.groups.length === 0) {
        Column() {
          Text(t($r('app.string.at_proj_files_no_room_project')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .padding({ top: 40, bottom: 40, left: 24, right: 24 })
        .justifyContent(FlexAlign.Center)
      } else {
        // 列表在 frame 内容区 Scroll 内自然展开（不用 layoutWeight/edgeEffect）
        List() {
          ForEach(this.groups, (g: ProjectFilesGroup): void => {
            ListItem() {
              this.groupCard(g)
            }
          }, (g: ProjectFilesGroup): string => g.runId)
        }
        .width('100%')
        .padding({ top: 10, bottom: 12 })
      }
    }
    .width('100%')
  }
}
