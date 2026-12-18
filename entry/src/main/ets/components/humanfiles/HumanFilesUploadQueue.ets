/*
 * 个人文件上传队列（自持状态组件：队列 / 泵 / 每文件编排）——
 * picker 多选（stampNames=false 保原名）→ 队列（并发 2）→ 每文件
 * presign 直传 / 直写（hfUploadFile），可取消（在途 reqRef 打断）/ 重试，
 * 同名冲突 → 覆盖确认（覆盖 = 无 If-Match 直写语义，由 hfUploadFile 落）。
 *
 * 与页面解耦：
 *   - 上传目标 = 入队时刻的 targetDir（prop 快照）；
 *   - 触发 = 页面经 pickerNonce 自增（@Watch），不传方法引用；
 *   - 单文件终态 → onItemFinished（页面刷新当前目录列表）；
 *   - conn / humanName 每次动作时取最新（loadConnectionSafe / getHumanName），
 *     不持有页面状态。
 * 队列非空时渲染 HumanFilesUploadPanel；空时不渲染任何占位。
 */
import { common } from '@kit.AbilityKit';
import { AtConnection, loadConnectionSafe } from '../../services/ConnectionStore';
import { getHumanName } from '../../services/AtLive';
import { PickedFile, pickFiles, removeTemp } from '../../services/AttachmentPicker';
import { RequestRef } from '../../services/local/AtLocalCore';
import { t } from '../../services/I18n';
import { HfEntry, HfError, HfUploadItem } from '../../services/AtHumanFilesModels';
import { hfReadLocalFile, hfUploadFile } from '../../services/AtHumanFiles';
import { HumanFilesUploadPanel } from './HumanFilesUploadPanel';

// 队列并发上限（同时 2 个在途）
const HF_UPLOAD_CONC: number = 2;

@Component
export struct HumanFilesUploadQueue {
  @Prop isDark: boolean = false;
  // 上传目标目录（入队时刻快照；页面传当前目录）
  targetDir: string = '';
  // 目标目录当前条目（页面传已加载列表；同名冲突判定用）
  targetEntries: HfEntry[] = [];
  // 触发器：页面自增 → 打开 picker
  @Prop @Watch('onPickerNonce') pickerNonce: number = 0;
  // 单文件进入终态（成功 / 失败 / 取消）→ 页面刷新目录列表
  onItemFinished: () => void = (): void => {};
  // picker 选择期间置 true（页面禁用上传入口，防连点拉起多个选择器）
  onPickerBusy: (busy: boolean) => void = (_busy: boolean): void => {};
  // 窄屏（<BP_2COL）：队列面板默认收起
  @Prop compact: boolean = false;
  @State items: HfUploadItem[] = [];
  private seq: number = 0;
  // picker 在途（系统选择器不退，重复触发直接忽略）
  private picking: boolean = false;
  // 在途取消槽（id → reqRef；runUpload 结束即移除）
  private refs: Map<number, RequestRef> = new Map();

  private findItem(id: number): HfUploadItem | null {
    for (const it of this.items) {
      if (it.id === id) {
        return it;
      }
    }
    return null;
  }

  // 换数组新引用（项属性就地变更，靠新引用驱动面板重渲）
  private bump(): void {
    this.items = this.items.slice();
  }

  private onPickerNonce(): void {
    void this.openPicker();
  }

  // 选择文件入队（同名冲突 → 覆盖确认；取消覆盖 = 该文件不入队）
  private async openPicker(): Promise<void> {
    if (this.picking) {
      return;
    }
    this.picking = true;
    this.onPickerBusy(true);
    try {
      await this.pickAndEnqueue();
    } finally {
      this.picking = false;
      this.onPickerBusy(false);
    }
  }

  private async pickAndEnqueue(): Promise<void> {
    const ctx: common.UIAbilityContext =
      this.getUIContext().getHostContext() as common.UIAbilityContext;
    const c: AtConnection | null = await loadConnectionSafe(ctx);
    if (c === null) {
      return;
    }
    let files: PickedFile[] = [];
    try {
      files = await pickFiles(ctx, false);
    } catch (e) {
      return; // 用户取消选择
    }
    if (files.length === 0) {
      return;
    }
    // 同名冲突（目标目录已有同名文件）→ 覆盖确认
    const conflicts: PickedFile[] = [];
    for (const f of files) {
      let dup: boolean = false;
      for (const e of this.targetEntries) {
        if (!e.isDir && e.name === f.name) {
          dup = true;
          break;
        }
      }
      if (dup) {
        conflicts.push(f);
      }
    }
    let all: PickedFile[] = files;
    if (conflicts.length > 0) {
      const ok: boolean = await new Promise<boolean>((resolve: (v: boolean) => void): void => {
        this.getUIContext().showAlertDialog({
          title: t($r('app.string.at_files_overwrite_title')),
          message: t($r('app.string.at_files_overwrite_msg')),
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
              value: t($r('app.string.at_files_overwrite_ok')),
              fontColor: $r('app.color.status_error'),
              action: (): void => {
                resolve(true);
              }
            }
          ]
        });
      });
      if (!ok) {
        all = files.filter((f: PickedFile): boolean => conflicts.indexOf(f) < 0);
        if (all.length === 0) {
          return;
        }
      }
    }
    const items: HfUploadItem[] = [];
    for (const f of all) {
      this.seq += 1;
      items.push(new HfUploadItem(this.seq, f.name, f.path, this.remotePathOf(f.name), 0));
    }
    this.items = this.items.concat(items);
    void this.pump();
  }

  private remotePathOf(name: string): string {
    return this.targetDir.length > 0 ? `${this.targetDir}/${name}` : name;
  }

  // 泵：在途 < 并发上限时取 waiting 项开传
  private pump(): void {
    let active: number = 0;
    for (const it of this.items) {
      if (it.status === 'uploading') {
        active += 1;
      }
    }
    for (const it of this.items) {
      if (active >= HF_UPLOAD_CONC) {
        break;
      }
      if (it.status !== 'waiting') {
        continue;
      }
      it.status = 'uploading';
      active += 1;
      void this.runUpload(it.id);
    }
    this.bump();
  }

  private async runUpload(id: number): Promise<void> {
    const ctx: common.UIAbilityContext =
      this.getUIContext().getHostContext() as common.UIAbilityContext;
    const c: AtConnection | null = await loadConnectionSafe(ctx);
    const it: HfUploadItem | null = this.findItem(id);
    if (it === null) {
      return;
    }
    if (c === null) {
      // 连接在排队期间丢失：落到终态，不能把项挂在「上传中」（泵会永久少一个槽位）
      it.status = 'failed';
      it.errorText = t($r('app.string.at_settings_no_conn'));
      this.bump();
      void this.pump();
      return;
    }
    const ref: RequestRef = { cancel: null };
    this.refs.set(id, ref);
    try {
      const bytes: Uint8Array = hfReadLocalFile(it.localPath);
      it.size = bytes.length;
      await hfUploadFile(c, getHumanName(), it.remotePath, bytes, it.name, ref);
      it.status = 'success';
      it.errorText = '';
      removeTemp(it.localPath);
    } catch (e) {
      if (it.cancelled) {
        it.status = 'cancelled';
        it.errorText = '';
      } else if (e instanceof HfError) {
        it.status = 'failed';
        it.errorText = (e as HfError).message;
      } else {
        it.status = 'failed';
        it.errorText = e instanceof Error ? e.message : String(e);
      }
    } finally {
      this.refs.delete(id);
      // 终态 → 页面刷新目录列表（新条目 / 大小 / 修改时间）
      this.onItemFinished();
      this.bump();
      void this.pump();
    }
  }

  private cancelUpload(id: number): void {
    const it: HfUploadItem | null = this.findItem(id);
    if (it === null) {
      return;
    }
    it.cancelled = true;
    if (it.status === 'waiting') {
      it.status = 'cancelled';
      this.bump();
      return;
    }
    if (it.status === 'uploading') {
      const r: RequestRef | undefined = this.refs.get(id);
      if (r !== undefined && r.cancel !== null) {
        r.cancel();
      }
    }
  }

  private retryUpload(id: number): void {
    const it: HfUploadItem | null = this.findItem(id);
    if (it === null || (it.status !== 'failed' && it.status !== 'cancelled')) {
      return;
    }
    it.status = 'waiting';
    it.errorText = '';
    it.cancelled = false;
    this.bump();
    void this.pump();
  }

  // 清除终态项（成功 / 失败 / 已取消；临时文件一并删除）
  private clearFinished(): void {
    const keep: HfUploadItem[] = [];
    for (const it of this.items) {
      if (it.status === 'waiting' || it.status === 'uploading') {
        keep.push(it);
      } else {
        removeTemp(it.localPath);
      }
    }
    this.items = keep;
  }

  build() {
    if (this.items.length > 0) {
      HumanFilesUploadPanel({
        isDark: this.isDark,
        items: this.items,
        compact: this.compact,
        onCancel: (id: number): void => {
          this.cancelUpload(id);
        },
        onRetry: (id: number): void => {
          this.retryUpload(id);
        },
        onClearFinished: (): void => {
          this.clearFinished();
        }
      })
    }
  }
}
