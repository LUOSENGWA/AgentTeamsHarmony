/*
 * 个人文件回收站（插件 files/TrashDialog 1:1，工具条按钮打开的半模态）——
 * 标题 + 共 n 项 · 恢复后回到原路径；搜索（原路径 / 操作人）+ 排序（删除时间 /
 * 大小 / 名称 × 升降）+ 全部恢复（>1，二次确认，逐条失败汇总）；
 * 行 = 原路径 / 大小 · 删除时间 / 恢复 / 彻底删除（403 后隐藏）；
 * 加载中 / 空 / 错误 + 重试 / 无匹配 四态。
 *
 * 数据由弹窗自取（GET trash），恢复/彻底删后自刷新并回报条目数（页面徽标）。
 * 与插件的差别：插件由容器统一三腿取数、弹窗纯消费；对话框独立渲染树读不到
 * 页面态，故此处自取（同一端点）。
 */
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { DialogFrame } from '../DialogFrame';
import {
  HfError,
  HfTrashEntry,
  hfFmtBytes,
  hfFmtTs
} from '../../services/AtHumanFilesModels';
import {
  hfFilterTrashExt,
  hfSortTrashExt
} from './HumanFilesLogic';
import { AtConnection } from '../../services/ConnectionStore';
import { withTimeout } from '../../services/AtChat';
import {
  hfIsTimeoutError,
  hfListTrash,
  hfPurgeTrash,
  hfRestoreTrash
} from '../../services/AtHumanFiles';

// 弹窗自取的取数预算（ms）：传输层可能卡在名字解析上，面板不能无限转圈
const HF_TRASH_LIST_MS: number = 12000;
const HF_TRASH_OP_MS: number = 20000;

@Component
export struct HumanFilesTrashPanel {
  @Prop isDark: boolean = false;
  humanName: string = '';
  // 连接由宿主传入（打开时页面持有；为空 → 只渲染未连接提示）
  conn: AtConnection | null = null;
  onClose: () => void = (): void => {};
  // 条目数变化（页面徽标）
  onCount: (n: number) => void = (_n: number): void => {};

  @State private entries: HfTrashEntry[] = [];
  @State private loading: boolean = true;
  @State private errorText: string = '';
  @State private query: string = '';
  @State private sortKey: string = 'time';
  @State private sortAsc: boolean = false;
  // 彻底删除按钮可见性（403 后隐藏）
  @State private purgeVisible: boolean = true;
  @State private busy: boolean = false;

  aboutToAppear(): void {
    void this.load();
  }

  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({ message: msg });
  }

  private async load(): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null) {
      this.loading = false;
      this.errorText = t($r('app.string.at_settings_no_conn'));
      return;
    }
    this.loading = true;
    this.errorText = '';
    try {
      const list: HfTrashEntry[] = await withTimeout(hfListTrash(c, this.humanName), HF_TRASH_LIST_MS);
      this.entries = list;
      this.onCount(list.length);
    } catch (e) {
      this.entries = [];
      this.errorText = this.errTextOf(e);
      this.onCount(0);
    } finally {
      this.loading = false;
    }
  }

  private errTextOf(e: Object): string {
    if (hfIsTimeoutError(e) ||
      (e instanceof Error && (e as Error).message.indexOf('request timeout after') === 0)) {
      return t($r('app.string.at_files_err_timeout'));
    }
    if (e instanceof HfError) {
      const he: HfError = e as HfError;
      if (he.status === 401) {
        return t($r('app.string.at_files_err_401'));
      }
      if (he.status === 403) {
        return t($r('app.string.at_files_err_403'));
      }
      if (he.status === 404) {
        return t($r('app.string.at_files_err_404'));
      }
      return he.message.length > 0 ? he.message : t($r('app.string.at_files_err_generic'));
    }
    return e instanceof Error ? (e as Error).message : String(e);
  }

  private visible(): HfTrashEntry[] {
    return hfSortTrashExt(hfFilterTrashExt(this.entries, this.query), this.sortKey, this.sortAsc);
  }

  private sortLabel(): string {
    // sort indicator rendered via Image below
    if (this.sortKey === 'size') {
      return t($r('app.string.at_files_sort_size'));
    }
    if (this.sortKey === 'name') {
      return t($r('app.string.common_name'));
    }
    return t($r('app.string.at_files_trash_col_time'));
  }

  private confirm(title: string, message: string, okText: string, danger: boolean): Promise<boolean> {
    return new Promise<boolean>((resolve: (v: boolean) => void): void => {
      this.getUIContext().showAlertDialog({
        title: title,
        message: message,
        autoCancel: true,
        buttons: [
          {
            value: t($r('app.string.common_cancel')),
            fontColor: $r('app.color.text_secondary'),
            action: (): void => {
              resolve(false);
            }
          },
          {
            value: okText,
            fontColor: danger ? $r('app.color.status_error') : accentColor(this.isDark),
            action: (): void => {
              resolve(true);
            }
          }
        ]
      });
    });
  }

  // 恢复（409 = 同名已存在 → 覆盖恢复二次确认；403 = 非管理员，仅提示）
  private async restore(e: HfTrashEntry): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy) {
      return;
    }
    this.busy = true;
    try {
      try {
        await withTimeout(hfRestoreTrash(c, this.humanName, e.id, false), HF_TRASH_OP_MS);
      } catch (err) {
        if (err instanceof HfError && (err as HfError).status === 409) {
          const ok: boolean = await this.confirm(t($r('app.string.at_files_trash_exists_title')),
            t($r('app.string.at_files_trash_exists_msg')),
            t($r('app.string.at_files_trash_cover')), false);
          if (!ok) {
            return;
          }
          await withTimeout(hfRestoreTrash(c, this.humanName, e.id, true), HF_TRASH_OP_MS);
        } else {
          throw err as Error;
        }
      }
      this.toast(t($r('app.string.at_files_trash_restored')));
      await this.load();
    } catch (err) {
      this.toast(this.errTextOf(err));
    } finally {
      this.busy = false;
    }
  }

  private async purge(e: HfTrashEntry): Promise<void> {
    const c: AtConnection | null = this.conn;
    if (c === null || this.busy || !this.purgeVisible) {
      return;
    }
    const ok: boolean = await this.confirm(t($r('app.string.at_files_trash_purge_title')),
      `${e.displayPath()}（${t($r('app.string.at_files_trash_not_recoverable'))}）`,
      t($r('app.string.at_files_trash_purge')), true);
    if (!ok) {
      return;
    }
    this.busy = true;
    try {
      await withTimeout(hfPurgeTrash(c, this.humanName, e.id), HF_TRASH_OP_MS);
      this.toast(t($r('app.string.at_files_trash_purged')));
      await this.load();
    } catch (err) {
      if (err instanceof HfError && (err as HfError).status === 403) {
        this.purgeVisible = false;
      }
      this.toast(this.errTextOf(err));
    } finally {
      this.busy = false;
    }
  }

  // 全部恢复（过滤后的可见行；逐条恢复，失败计数汇总）
  private async restoreAll(): Promise<void> {
    const c: AtConnection | null = this.conn;
    const targets: HfTrashEntry[] = this.visible();
    if (c === null || this.busy || targets.length < 2) {
      return;
    }
    const ok: boolean = await this.confirm(
      tf($r('app.string.at_files_trash_restore_all_title'), targets.length),
      t($r('app.string.at_files_trash_restore_all_msg')),
      t($r('app.string.at_files_trash_restore_all')), false);
    if (!ok) {
      return;
    }
    this.busy = true;
    let okN: number = 0;
    let failN: number = 0;
    for (const e of targets) {
      try {
        await withTimeout(hfRestoreTrash(c, this.humanName, e.id, false), HF_TRASH_OP_MS);
        okN += 1;
      } catch (err) {
        failN += 1;
      }
    }
    this.busy = false;
    if (failN > 0) {
      this.toast(tf($r('app.string.at_files_trash_restored_partial'), okN, failN));
    } else {
      this.toast(tf($r('app.string.at_files_trash_restored_n'), okN));
    }
    await this.load();
  }

  @Builder
  sortMenu() {
    Menu() {
      MenuItem({ content: `${t($r('app.string.at_files_trash_col_time'))} ↓` })
        .onClick((): void => {
          this.sortKey = 'time';
          this.sortAsc = false;
        })
      MenuItem({ content: `${t($r('app.string.at_files_trash_col_time'))} ↑` })
        .onClick((): void => {
          this.sortKey = 'time';
          this.sortAsc = true;
        })
      MenuItem({ content: `${t($r('app.string.at_files_sort_size'))} ↓` })
        .onClick((): void => {
          this.sortKey = 'size';
          this.sortAsc = false;
        })
      MenuItem({ content: `${t($r('app.string.at_files_sort_size'))} ↑` })
        .onClick((): void => {
          this.sortKey = 'size';
          this.sortAsc = true;
        })
      MenuItem({ content: `${t($r('app.string.common_name'))} ↑` })
        .onClick((): void => {
          this.sortKey = 'name';
          this.sortAsc = true;
        })
      MenuItem({ content: `${t($r('app.string.common_name'))} ↓` })
        .onClick((): void => {
          this.sortKey = 'name';
          this.sortAsc = false;
        })
    }
  }

  @Builder
  trashToolbar() {
    Row({ space: 8 }) {
      Search({ value: this.query, placeholder: t($r('app.string.at_files_trash_search_ph')) })
        .height(38)
        .textFont({ size: UiTokens.fsSecondary })
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(10)
        .layoutWeight(1)
        .onChange((v: string): void => {
          this.query = v;
        })
      Text(this.sortLabel())
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_primary_strong'))
        .padding({ left: 10, right: 10 })
        .height(38)
        .borderRadius(10)
        .backgroundColor($r('app.color.card_bg'))
        .border({ width: 1, color: $r('app.color.line'), radius: 10 })
        .bindMenu(this.sortMenu())
      if (this.visible().length > 1) {
        Text(t($r('app.string.at_files_trash_restore_all')))
          .fontSize(UiTokens.fsCaption)
          .fontColor(accentColor(this.isDark))
          .padding({ left: 10, right: 10 })
          .height(38)
          .borderRadius(10)
          .backgroundColor($r('app.color.card_bg'))
          .border({ width: 1, color: $r('app.color.line'), radius: 10 })
          .onClick((): void => {
            void this.restoreAll();
          })
      }
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  trashRow(e: HfTrashEntry) {
    Column({ space: 4 }) {
      Row({ space: 6 }) {
        Image($r('app.media.file'))
          .width(15)
          .height(15)
          .fillColor($r('app.color.text_secondary'))
        Text(e.displayPath())
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      Row({ space: 8 }) {
        Text([hfFmtBytes(e.size), hfFmtTs(e.deletedAt),
          e.caller.length > 0 ? e.caller : ''].filter((s: string): boolean => s.length > 0).join(' · '))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(t($r('app.string.at_files_trash_restore')))
          .fontSize(UiTokens.fsChip)
          .fontColor(accentColor(this.isDark))
          .padding({ left: 10, right: 10 })
          .height(32)
          .borderRadius(8)
          .backgroundColor($r('app.color.card_bg'))
          .onClick((): void => {
            void this.restore(e);
          })
        if (this.purgeVisible) {
          Text(t($r('app.string.at_files_trash_purge')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_error'))
            .padding({ left: 10, right: 10 })
            .height(32)
            .borderRadius(8)
            .backgroundColor($r('app.color.card_bg'))
            .onClick((): void => {
              void this.purge(e);
            })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .borderRadius(10)
    .backgroundColor($r('app.color.card_bg'))
  }

  @Builder
  body() {
    Column({ space: 8 }) {
      Row() {
        Text(tf($r('app.string.at_files_trash_sub'), this.entries.length))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .layoutWeight(1)
      }
      .width('100%')

      if (this.errorText.length > 0) {
        Column({ space: 10 }) {
          Text(this.errorText)
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.status_error'))
            .width('100%')
            .textAlign(TextAlign.Center)
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Text(t($r('app.string.common_retry')))
              .fontSize(UiTokens.fsSecondary)
              .fontColor($r('app.color.text_primary_strong'))
          }
          .height(36)
          .padding({ left: 24, right: 24 })
          .borderRadius(18)
          .backgroundColor($r('app.color.card_surface'))
          .border({ width: 1, color: $r('app.color.line'), radius: 18 })
          .onClick((): void => {
            void this.load();
          })
        }
        .width('100%')
        .padding(18)
        .borderRadius(UiTokens.cardRadius)
        .backgroundColor($r('app.color.danger_bg'))
        .alignItems(HorizontalAlign.Center)
      } else if (this.loading && this.entries.length === 0) {
        Column({ space: 8 }) {
          ForEach([0, 1, 2], (_i: number): void => {
            Row()
              .width('100%')
              .height(44)
              .borderRadius(8)
              .backgroundColor($r('app.color.card_bg'))
          }, (_i: number, idx: number): string => `sk:${idx}`)
        }
        .width('100%')
      } else if (this.entries.length === 0) {
        Column({ space: 8 }) {
          Image($r('app.media.trash_2'))
            .width(28)
            .height(28)
            .fillColor($r('app.color.text_tertiary'))
          Text(t($r('app.string.at_files_trash_empty')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .padding({ top: 30, bottom: 30 })
        .alignItems(HorizontalAlign.Center)
      } else {
        this.trashToolbar()
        if (this.visible().length === 0) {
          Text(t($r('app.string.at_files_trash_no_match')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 24, bottom: 24 })
        } else {
          Column({ space: 6 }) {
            ForEach(this.visible(), (e: HfTrashEntry): void => {
              this.trashRow(e)
            }, (e: HfTrashEntry): string => e.id)
          }
          .width('100%')
        }
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  footer() {
    Row() {
      Button(t($r('app.string.common_close')))
        .height(44)
        .fontSize(UiTokens.fsBody)
        .fontColor($r('app.color.text_primary_strong'))
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(10)
        .onClick((): void => {
          this.onClose();
        })
    }
    .width('100%')
    .justifyContent(FlexAlign.End)
  }

  build() {
    DialogFrame({
      title: t($r('app.string.at_files_trash_title')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.body();
      },
      actions: (): void => {
        this.footer();
      }
    })
  }
}
