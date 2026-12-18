/*
 * 团队共享文件浏览选择器（Web FileRefPicker.tsx 移植，#87 聊天引用工作区文件）：
 *   - 前缀导航：面包屑（根标签 / 返回上级 + 可点路径段回跳）/ 进目录；
 *   - dirs+files 分区：目录行点击下钻（computeRefPrefix 前缀拼接）/ 文件行勾选多选；
 *   - 确认回调返回 refs[]（key 为 shared 根相对键），宿主按 key 去重合并；
 *   - 数据面 = /team-files 端点（本地插件，services/AtTeamFiles）。
 * 宿主（ChatRoomPane）负责半模态挂载；每次打开重置导航与勾选（从团队共享根开始）。
 */
import { uiMaterial, LengthMetrics } from '@kit.ArkUI';
import { accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { PRESS_SCALE, PressLatch, pressEffect, pressTouch } from '../theme/PressFx';
import { t, tf } from '../services/I18n';
import { AtConnection, emptyConnection } from '../services/ConnectionStore';
import { fetchTeamFiles, TeamFileEntry } from '../services/AtTeamFiles';
import { ConfigurationConstant } from '@kit.AbilityKit';
import {
  FileRef,
  computeRefPrefix,
  parentRefPrefix,
  fmtFileSize
} from '../services/FileRefs';

@Component
export struct ChatFileRefPicker {
  conn: AtConnection = emptyConnection();
  team: string = '';
  @State isDark: boolean = false;
  // 运行时深浅色切换：AppStorage 单一事实源（Index 写入）；初始同步不触发 @Watch
  @StorageLink('atColorMode') @Watch('onAppColorMode') private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // 每次打开自增：面板实例复用时 @Watch 重置（实例重建则初始即干净）
  @Prop @Watch('onOpenSeqChange') openSeq: number = 0;

  onClose: () => void = (): void => {};
  onConfirm: (refs: FileRef[]) => void = (_refs: FileRef[]): void => {};

  @State prefix: string = '';
  @State loading: boolean = false;
  @State error: string = '';
  @State loaded: boolean = false;
  @State dirs: TeamFileEntry[] = [];
  @State files: TeamFileEntry[] = [];
  @State selected: FileRef[] = [];
  // 行/键按压（参照 FileTreeRow/IosList：行 = 点光源 + 按压底色；底栏键 = 跟手收缩）
  @State pressedKey: string = '';
  @State btnPressed: number = -1;
  private pressLatch: PressLatch = new PressLatch();
  private btnLatch: PressLatch = new PressLatch();

  private onRowTouch(key: string, e: TouchEvent): void {
    pressTouch(this.getUIContext(), e, this.pressLatch, (v: boolean): void => {
      this.pressedKey = v ? key : '';
    });
  }

  // 0 取消 / 1 插入
  private onBtnTouch(idx: number, e: TouchEvent): void {
    pressTouch(this.getUIContext(), e, this.btnLatch, (v: boolean): void => {
      this.btnPressed = v ? idx : -1;
    });
  }

  private seq: number = 0;
  private btnMaterial: uiMaterial.ImmersiveMaterial = new uiMaterial.ImmersiveMaterial({
    style: uiMaterial.ImmersiveStyle.THIN,
    interactive: true,
    lightEffect: {}
  });

  private onAppColorMode(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    this.resetAll();
    void this.load();
  }

  private onOpenSeqChange(): void {
    this.resetAll();
    void this.load();
  }

  // open 时重置导航与勾选（每次进选择器从团队共享根开始）
  private resetAll(): void {
    this.seq = this.seq + 1;
    this.prefix = '';
    this.selected = [];
    this.error = '';
    this.loaded = false;
    this.dirs = [];
    this.files = [];
    this.loading = false;
  }

  // 列取当前 prefix（open/导航变化触发；竞态以序号守卫）
  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      return;
    }
    const seq: number = this.seq + 1;
    this.seq = seq;
    this.loading = true;
    this.error = '';
    try {
      const list: TeamFileEntry[] = await fetchTeamFiles(c, this.team, this.prefix);
      if (seq !== this.seq) {
        return;
      }
      const ds: TeamFileEntry[] = [];
      const fs: TeamFileEntry[] = [];
      for (const e of list) {
        if (e.key.indexOf('//') >= 0) {
          continue; // safeEntries：键含 // 不渲染
        }
        if (e.isPrefix) {
          ds.push(e);
        } else {
          fs.push(e);
        }
      }
      this.dirs = ds;
      this.files = fs;
    } catch (e) {
      if (seq !== this.seq) {
        return;
      }
      this.dirs = [];
      this.files = [];
      this.error = (e as Error).message;
    }
    this.loaded = true;
    this.loading = false;
  }

  private enterDir(key: string): void {
    this.prefix = computeRefPrefix(this.prefix, key);
    void this.load();
  }

  private goUp(): void {
    this.prefix = parentRefPrefix(this.prefix);
    void this.load();
  }

  private isSelected(key: string): boolean {
    for (const r of this.selected) {
      if (r.key === key) {
        return true;
      }
    }
    return false;
  }

  private toggleFile(e: TeamFileEntry): void {
    if (this.isSelected(e.key)) {
      this.selected = this.selected.filter((r: FileRef): boolean => r.key !== e.key);
      return;
    }
    const ref: FileRef = { name: e.name, key: e.key };
    if (e.size > 0) {
      ref.size = e.size;
    }
    this.selected = this.selected.concat([ref]);
  }

  // 面包屑路径段（根 → 逐段；点段回跳到该层 prefix）
  private crumbSegs(): string[] {
    const parts: string[] = this.prefix.split('/');
    const out: string[] = [];
    for (const p of parts) {
      if (p.length > 0) {
        out.push(p);
      }
    }
    return out;
  }

  @Builder
  crumb() {
    Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(6), cross: LengthMetrics.vp(2) } }) {
      if (this.prefix.length === 0) {
        Text(t($r('app.string.at_filerefs_root')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
      } else {
        Row({ space: 4 }) {
          Image($r('app.media.chevron_right'))
            .width(12)
            .height(12)
            .fillColor($r('app.color.text_secondary'))
            .rotate({ angle: 180 })
          Text(t($r('app.string.at_filerefs_up')))
            .fontSize(UiTokens.fsCaption)
            .fontColor($r('app.color.text_secondary'))
        }
        .alignItems(VerticalAlign.Center)
        .onClick((): void => {
          this.goUp();
        })
      }
      ForEach(this.crumbSegs(), (seg: string, idx: number): void => {
        Text('/')
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .opacity(0.5)
        Text(seg)
          .fontSize(UiTokens.fsCaption)
          .fontColor(idx === this.crumbSegs().length - 1
            ? $r('app.color.text_primary_strong')
            : accentColor(this.isDark))
          .onClick((): void => {
            const head: string[] = this.crumbSegs().slice(0, idx + 1);
            this.prefix = `${head.join('/')}/`;
            void this.load();
          })
      }, (seg: string, idx: number): string => `${idx}:${seg}`)
    }
  }

  @Builder
  dirRow(d: TeamFileEntry) {
    Row() {
      Image($r('app.media.folder'))
        .width(16)
        .height(16)
        .fillColor($r('app.color.text_secondary'))
      Text(d.name)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ left: 8 })
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 12, right: 12, top: 7, bottom: 7 })
    .border({ width: { bottom: 1 }, color: $r('app.color.line') })
    .backgroundColor(this.pressedKey === d.key ? $r('app.color.card_glass') : Color.Transparent)
    .visualEffect(pressEffect(this.pressedKey === d.key))
    .onTouch((e: TouchEvent): void => {
      this.onRowTouch(d.key, e);
    })
    .onClick((): void => {
      this.enterDir(d.key);
    })
  }

  @Builder
  fileRow(f: TeamFileEntry) {
    Row() {
      Checkbox()
        .select(this.isSelected(f.key))
        .selectedColor(accentColor(this.isDark))
      Image($r('app.media.file_text'))
        .width(15)
        .height(15)
        .fillColor($r('app.color.text_secondary'))
        .margin({ left: 8 })
      Text(f.name)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ left: 8 })
      if (f.size > 0) {
        Text(fmtFileSize(f.size))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .flexShrink(0)
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: 12, right: 12, top: 7, bottom: 7 })
    .border({ width: { bottom: 1 }, color: $r('app.color.line') })
    .backgroundColor(this.pressedKey === f.key ? $r('app.color.card_glass') : Color.Transparent)
    .visualEffect(pressEffect(this.pressedKey === f.key))
    .onTouch((e: TouchEvent): void => {
      this.onRowTouch(f.key, e);
    })
    .onClick((): void => {
      this.toggleFile(f);
    })
  }

  build() {
    Column() {
      this.crumb()
      List({ space: 0 }) {
        if (this.loading) {
          ListItem() {
            Row() {
              LoadingProgress()
                .width(16)
                .height(16)
                .color($r('app.color.text_tertiary'))
              Text(t($r('app.string.common_loading')))
                .fontSize(UiTokens.fsSecondary)
                .fontColor($r('app.color.text_secondary'))
                .margin({ left: 8 })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            .justifyContent(FlexAlign.Center)
            .padding({ top: 28, bottom: 28 })
          }
        } else if (this.error.length > 0) {
          ListItem() {
            Text(this.error)
              .fontSize(UiTokens.fsCaption)
              .fontColor($r('app.color.status_error'))
              .wordBreak(WordBreak.BREAK_ALL)
              .padding({ left: 12, right: 12, top: 14, bottom: 14 })
          }
        } else if (!this.loading && this.loaded && this.dirs.length === 0 && this.files.length === 0) {
          ListItem() {
            Text(t($r('app.string.at_filerefs_empty')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 28, bottom: 28 })
          }
        }
        ForEach(this.dirs, (d: TeamFileEntry): void => {
          ListItem() {
            this.dirRow(d)
          }
        }, (d: TeamFileEntry): string => d.key)
        ForEach(this.files, (f: TeamFileEntry): void => {
          ListItem() {
            this.fileRow(f)
          }
        }, (f: TeamFileEntry): string => f.key)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true, effectEdge: EffectEdge.START })
      .border({ width: 1, color: $r('app.color.line') })
      .borderRadius(8)
      .margin({ top: 8 })
      Row() {
        Text(tf($r('app.string.at_filerefs_selected'), this.selected.length))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
        // 取消/插入为瞬时动作 → 真按钮；自绘 PressFx 按压保留（stateEffect 关，避免双重按压）
        Button({ type: ButtonType.Normal, stateEffect: false }) {
          Text(t($r('app.string.common_cancel')))
            .fontSize(UiTokens.fsBody)
            .fontColor($r('app.color.text_primary_strong'))
        }
        .height(32)
        .padding({ left: 14, right: 14 })
        .borderRadius(8)
        .backgroundColor($r('app.color.card_glass'))
        .scale({ x: this.btnPressed === 0 ? PRESS_SCALE : 1, y: this.btnPressed === 0 ? PRESS_SCALE : 1 })
        .onTouch((e: TouchEvent): void => {
          this.onBtnTouch(0, e);
        })
        .margin({ right: 8 })
        .onClick((): void => {
          this.onClose();
        })
        Button({ type: ButtonType.Normal, stateEffect: false }) {
          Text(t($r('app.string.at_filerefs_insert')))
            .fontSize(UiTokens.fsBody)
            .fontColor(this.selected.length > 0 ? Color.White : $r('app.color.text_tertiary'))
        }
        .height(32)
        .padding({ left: 14, right: 14 })
        .borderRadius(8)
        .backgroundColor(this.selected.length > 0 ? accentColor(this.isDark) : $r('app.color.card_glass'))
        .scale({ x: this.btnPressed === 1 ? PRESS_SCALE : 1, y: this.btnPressed === 1 ? PRESS_SCALE : 1 })
        .onTouch((e: TouchEvent): void => {
          this.onBtnTouch(1, e);
        })
        .onClick((): void => {
          if (this.selected.length > 0) {
            const refs: FileRef[] = this.selected.slice();
            this.onConfirm(refs);
            this.onClose();
          }
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 12 })
    }
    .width('100%')
    .height('100%')
    .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 64, bottom: 20 })
    .backgroundColor($r('app.color.page_bg'))
  }
}
