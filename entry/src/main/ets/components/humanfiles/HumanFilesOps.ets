/*
 * 个人文件行动作编排（非组件类；页面持有，经 UIContext 开窗口级对话框）。
 * 对齐插件 FilesSection / files/FileOpsDialogs / QuotaEditDialog：
 *   详情 / 编辑（文本判定 + 1 MiB 上限 + If-Match；412 → 覆盖保存 / 重新加载）
 *   重命名 / 移动到…（客户端拷贝-删除；目标冲突 → 覆盖确认；目录逐文件）
 *   下载（字节 → 缓存 → 系统「保存到…」）/ 预览（字节 → 缓存 → Preview Kit）
 *   覆盖上传（单文件 picker → 原路径上传）
 *   删除（取消 / 移入回收站 / 彻底删除；软删 → 撤销条）
 *   新建文件夹（写 {target}/{name}/.keep）
 *   回收站（恢复；409 → 覆盖确认；彻底删除 403 → 隐藏）
 *   配额（容量 + 文件数 + 清除配额；403 → 隐藏）
 * 对话框内容经独立 @Builder + 状态袋传入（无 this 的模块级 builder）。
 */
import { common } from '@kit.AbilityKit';
import { ComponentContent, UIContext, promptAction } from '@kit.ArkUI';
import { AtConnection } from '../../services/ConnectionStore';
import { t } from '../../services/I18n';
import { utf8FromBytes } from '../../services/local/AtLocalCore';
import { PickedFile, pickFiles, removeTemp } from '../../services/AttachmentPicker';
import { RequestRef } from '../../services/local/AtLocalCore';
import {
  saveBytesToCache,
  saveCachedFileWithPicker,
  canSystemPreview,
  openCachedFilePreview
} from '../../services/MediaActions';
import {
  HfEntry,
  HfError,
  HfListOpts,
  HfQuota,
  HfTrashEntry,
  hfFmtBytes,
  hfIsEditableExt,
  hfLooksLikeText,
  hfParentDir,
  hfRelBase,
  hfValidateDestDir,
  hfValidateName
} from '../../services/AtHumanFilesModels';
import {
  hfDeleteFile,
  hfEditFile,
  hfIsTimeoutError,
  hfListFiles,
  hfMoveDirectory,
  hfMoveFile,
  hfPurgeTrash,
  hfReadFileBytes,
  hfReadLocalFile,
  hfRestoreTrash,
  hfSetQuota,
  hfUploadFile,
  hfWriteFile
} from '../../services/AtHumanFiles';
import { SheetGate } from '../SheetGate';
import { SheetDiag } from '../SheetDiag';
import { showToast } from '../PromptUtil';
import { HumanFileEditorSheet } from './HumanFileEditorSheet';
import { HumanFileRenameSheet } from './HumanFileRenameSheet';
import { HumanFilesQuotaDialog } from './HumanFilesQuotaDialog';
import { HumanFilesNewFolderSheet } from './HumanFilesNewFolderSheet';
import {
  HF_TEXT_EDIT_MAX_BYTES,
  hfQuotaBytesOf,
  hfQuotaFilesOf
} from './HumanFilesLogic';

// 弹窗连点窗口（ms）：同一入口的第二次点击直接忽略
const HF_OPEN_GUARD_MS: number = 500;

// 页面宿主接口（回调袋；页面以类字段赋值接线，ArkTS 对象字面量须定型）
export class HumanFilesOpsHost {
  getConn: () => AtConnection | null = (): AtConnection | null => null;
  getHuman: () => string = (): string => '';
  isWide: () => boolean = (): boolean => false;
  // 某目录已加载条目（null = 未加载，ops 自行拉取）
  entriesOf: (dir: string) => HfEntry[] | null = (_dir: string): HfEntry[] | null => null;
  // 移动目标候选（根 + 已加载子目录）
  dirOptions: () => string[] = (): string[] => [''];
  // 新建文件夹目标（树选中目录 / 当前目录）
  targetDir: () => string = (): string => '';
  targetLabel: () => string = (): string => '';
  // 变更成功后刷新当前目录
  onChanged: () => void = (): void => {};
  // 目录改名/移动成功后：先修正当前目录引用，再刷新
  afterMove: (oldRel: string, newRel: string) => void = (_old: string, _new: string): void => {};
  // 回收站恢复 / 彻底删除成功后 → 重新拉取
  onTrashChanged: () => void = (): void => {};
  // 软删成功 → 撤销条
  onUndo: (trashId: string, name: string) => void = (_id: string, _n: string): void => {};
  // 彻底删除 / 配额 403（非 admin）→ 隐藏入口
  onPurgeForbidden: () => void = (): void => {};
  onQuotaForbidden: () => void = (): void => {};
  // 回收站弹窗入口
  onOpenTrash: () => void = (): void => {};
  // 行「详情」→ 页面打开详情抽屉
  onDetail: (e: HfEntry) => void = (_e: HfEntry): void => {};
  // 操作进度（重命名 / 移动逐文件）：name '' = 清空
  onOpProgress: (name: string, status: string) => void = (_n: string, _s: string): void => {};
}

// 弹窗外框共性（ComponentContent 版 openCustomDialog 只接受 BaseDialogOptions：
// 尺寸 / 圆角 / 玻璃材质须由内容根节点提供，口径同 ManageDialogs.ets 的 SheetFrame）
class HfSheetFrame {
  width: Length = '92%';
  height: Length = '80%';
  close: () => void = (): void => {};
}

// 编辑器状态袋（打开时构建；动作闭包引用 ops 自身）
class HfEditorBag extends HfSheetFrame {
  fileName: string = '';
  meta: string = '';
  initial: string = '';
  etag: string = '';
  save: (text: string) => Promise<string> = (_text: string): Promise<string> => Promise.resolve('saved');
  overwrite: (text: string) => Promise<string> = (_text: string): Promise<string> => Promise.resolve('saved');
}

// 重命名 / 移动 状态袋
class HfNameBag extends HfSheetFrame {
  mode: string = 'rename';
  targetHint: string = '';
  initial: string = '';
  targetSize: number = 0;
  dirOptions: string[] = [];
  save: (text: string) => Promise<boolean> = (_text: string): Promise<boolean> => Promise.resolve(true);
}

// 配额卡状态袋
class HfQuotaBag extends HfSheetFrame {
  quota: HfQuota | null = null;
  canSet: boolean = true;
  save: (capacityText: string, unit: string, filesText: string) => Promise<boolean> =
    (_c: string, _u: string, _f: string): Promise<boolean> => Promise.resolve(true);
  clear: () => Promise<boolean> = (): Promise<boolean> => Promise.resolve(true);
}

// 新建文件夹状态袋
class HfFolderBag extends HfSheetFrame {
  targetLabel: string = '';
  save: (name: string) => Promise<boolean> = (_name: string): Promise<boolean> => Promise.resolve(true);
}

@Builder
function editorSheetBuilder(bag: HfEditorBag) {
  Column() {
    HumanFileEditorSheet({
      fileName: bag.fileName,
      meta: bag.meta,
      initial: bag.initial,
      etag: bag.etag,
      onSave: (text: string): Promise<string> => {
        return bag.save(text);
      },
      onOverwrite: (text: string): Promise<string> => {
        return bag.overwrite(text);
      },
      onClose: (): void => {
        bag.close();
      }
    })
  }
  .width(bag.width)
  .height(bag.height)
  .borderRadius(20)
  .clip(true)
  .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
}

@Builder
function nameSheetBuilder(bag: HfNameBag) {
  Column() {
    HumanFileRenameSheet({
      mode: bag.mode,
      targetHint: bag.targetHint,
      initial: bag.initial,
      dirOptions: bag.dirOptions,
      targetSize: bag.targetSize,
      onSave: (text: string): Promise<boolean> => {
        return bag.save(text);
      },
      onClose: (): void => {
        bag.close();
      }
    })
  }
  .width(bag.width)
  .height(bag.height)
  .borderRadius(20)
  .clip(true)
  .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
}

@Builder
function quotaSheetBuilder(bag: HfQuotaBag) {
  Column() {
    HumanFilesQuotaDialog({
      quota: bag.quota,
      canSet: bag.canSet,
      onSave: (capacityText: string, unit: string, filesText: string): Promise<boolean> => {
        return bag.save(capacityText, unit, filesText);
      },
      onClear: (): Promise<boolean> => {
        return bag.clear();
      },
      onClose: (): void => {
        bag.close();
      }
    })
  }
  .width(bag.width)
  .height(bag.height)
  .borderRadius(20)
  .clip(true)
  .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
}

@Builder
function folderSheetBuilder(bag: HfFolderBag) {
  Column() {
    HumanFilesNewFolderSheet({
      targetLabel: bag.targetLabel,
      onSave: (name: string): Promise<boolean> => {
        return bag.save(name);
      },
      onClose: (): void => {
        bag.close();
      }
    })
  }
  .width(bag.width)
  .height(bag.height)
  .borderRadius(20)
  .clip(true)
  .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
}

// 批量删除结果（页面汇总提示）
export class HfBatchResult {
  ok: number = 0;
  failed: number = 0;
  firstError: string = '';
}

export class HumanFilesOps {
  private ui: UIContext;
  private host: HumanFilesOpsHost;
  private gateEditor: SheetGate = new SheetGate('hf.editor');
  private gateName: SheetGate = new SheetGate('hf.name');
  private gateQuota: SheetGate = new SheetGate('hf.quota');
  private gateFolder: SheetGate = new SheetGate('hf.folder');
  // 弹窗打开中 / 连点窗口：同一入口的重复点击不再叠开第二个框
  private dialogOpening: boolean = false;
  private lastOpenAt: number = 0;
  // 当前弹窗关闭器（ComponentContent 版：node 在 closer 闭包内）
  private closer: (() => void) | null = null;
  // 弹窗序号：用户从遮罩/返回键关掉时 onDidDisappear 只清理本次弹窗的状态
  private seq: number = 0;

  constructor(ui: UIContext, host: HumanFilesOpsHost) {
    this.ui = ui;
    this.host = host;
  }

  // ---------- 通用 ----------

  private toast(msg: string): void {
    showToast(this.ui, msg);
  }

  private noConn(): boolean {
    if (this.host.getConn() === null) {
      this.toast(t($r('app.string.at_settings_no_conn')));
      return true;
    }
    return false;
  }

  private mustConn(): AtConnection {
    const c: AtConnection | null = this.host.getConn();
    if (c === null) {
      throw new HfError(0, t($r('app.string.at_settings_no_conn')), '');
    }
    return c;
  }

  private human(): string {
    return this.host.getHuman();
  }

  private ctx(): common.UIAbilityContext {
    return this.ui.getHostContext() as common.UIAbilityContext;
  }

  // 打开窗口级对话框：ComponentContent + wrapBuilder(全局 @Builder) 官方入口。
  // 不能把全局 @Builder 包进裸闭包塞进 CustomDialogOptions.builder：CustomBuilder 的
  // observeComponentCreation2 绑定在编译期丢失，首次渲染即 jscrash
  // （TypeError: Cannot read property observeComponentCreation2 of undefined；
  // ManageDialogs.ets 同款修复先例）。
  // ComponentContent 版只接受 BaseDialogOptions：尺寸/圆角/玻璃材质由 builder 根节点提供
  // （HfSheetFrame.width/height + Column 外框）；对齐形态/键盘避让口径同 manageDialogBaseOptions。
  // 不注册 onWillDismiss（注册后框架须等回调内调 dismiss 才关闭；不注册 = 默认点窗外/返回键关闭）。
  private openDialog<T extends Object>(gate: SheetGate, node: ComponentContent<T>): void {
    const now: number = Date.now();
    if (this.dialogOpening || now - this.lastOpenAt < HF_OPEN_GUARD_MS) {
      node.dispose();
      return;
    }
    this.dialogOpening = true;
    this.lastOpenAt = now;
    this.seq++;
    const token: number = this.seq;
    // 同一时刻只保留一张：开新的前先收掉上一张
    const prev: (() => void) | null = this.closer;
    this.closer = null;
    if (prev !== null) {
      prev();
    }
    let released: boolean = false;
    const release = (): void => {
      if (!released) {
        released = true;
        node.dispose();
      }
    };
    const opts: promptAction.BaseDialogOptions = {
      alignment: this.host.isWide() ? DialogAlignment.Center : DialogAlignment.Bottom,
      keyboardAvoidMode: KeyboardAvoidMode.DEFAULT,
      autoCancel: true,
      onDidDisappear: (): void => {
        SheetDiag.log('dlg-disappeared', gate.label);
        if (this.seq === token) {
          this.closer = null;
          this.dialogOpening = false;
        }
        release();
      }
    };
    this.closer = (): void => {
      void this.ui.getPromptAction().closeCustomDialog(node).then((): void => {
        release();
      }).catch((e: Error): void => {
        SheetDiag.log('dlg-close:' + e.message, gate.label);
        release();
      });
    };
    void this.ui.getPromptAction().openCustomDialog(node, opts).then((): void => {
      SheetDiag.log('dlg-opened', gate.label);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, gate.label);
      this.toast(e.message);
      if (this.seq === token) {
        this.closer = null;
        this.dialogOpening = false;
      }
      release();
    });
  }

  private closeDialog(): void {
    const c: (() => void) | null = this.closer;
    this.closer = null;
    if (c !== null) {
      c();
    }
  }

  private errText(e: Object): string {
    if (hfIsTimeoutError(e)) {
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

  // 覆盖确认（复用上传同名确认文案）
  private confirmOverwrite(): Promise<boolean> {
    return new Promise<boolean>((resolve: (v: boolean) => void): void => {
      this.ui.showAlertDialog({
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
  }

  // 删除确认（插件 useDeleteConfirm 的勾选框 → 系统弹窗三按钮显式选择：
  // 取消 / 移入回收站（可恢复）/ 彻底删除（不可恢复））
  private confirmDelete(e: HfEntry): Promise<string> {
    return new Promise<string>((resolve: (v: string) => void): void => {
      this.ui.showAlertDialog({
        title: t($r('app.string.at_files_delete_title')),
        message: `${e.name}\n${t($r('app.string.at_files_delete_msg'))}`,
        autoCancel: true,
        buttons: [
          {
            value: t($r('app.string.common_cancel')),
            fontColor: $r('app.color.text_secondary'),
            action: (): void => {
              resolve('');
            }
          },
          {
            value: t($r('app.string.at_files_delete_recycle')),
            fontColor: $r('app.color.text_primary_strong'),
            action: (): void => {
              resolve('soft');
            }
          },
          {
            value: t($r('app.string.at_files_delete_purge')),
            fontColor: $r('app.color.status_error'),
            action: (): void => {
              resolve('purge');
            }
          }
        ]
      });
    });
  }

  private confirmForever(): Promise<boolean> {
    return new Promise<boolean>((resolve: (v: boolean) => void): void => {
      this.ui.showAlertDialog({
        title: t($r('app.string.at_files_trash_purge_title')),
        message: t($r('app.string.at_files_trash_purge_msg')),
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
            value: t($r('app.string.at_files_trash_purge')),
            fontColor: $r('app.color.status_error'),
            action: (): void => {
              resolve(true);
            }
          }
        ]
      });
    });
  }

  // 目标目录内查找同名条目（排除自身；未加载目录自行拉取，失败按无冲突放行）
  private async findEntry(dir: string, base: string, excludeRel: string): Promise<HfEntry | null> {
    let list: HfEntry[] | null = this.host.entriesOf(dir);
    if (list === null) {
      const c: AtConnection | null = this.host.getConn();
      if (c === null) {
        return null;
      }
      try {
        const res = await hfListFiles(c, this.human(), dir, new HfListOpts());
        list = res.entries;
      } catch (e) {
        return null;
      }
    }
    for (const it of list) {
      if (it.rel !== excludeRel && it.name === base) {
        return it;
      }
    }
    return null;
  }

  // ---------- 编辑 ----------

  // 点文件行 = 打开编辑器（后缀白名单 + ≤1 MiB + 前 8KB 无 NUL）
  async onFileTap(e: HfEntry): Promise<void> {
    if (this.noConn()) {
      return;
    }
    if (e.isDir) {
      return;
    }
    if (!hfIsEditableExt(e.name)) {
      this.toast(t($r('app.string.at_files_not_editable')));
      return;
    }
    if (e.size > HF_TEXT_EDIT_MAX_BYTES) {
      this.toast(t($r('app.string.at_files_edit_too_large')));
      return;
    }
    const c: AtConnection | null = this.host.getConn();
    if (c === null) {
      return;
    }
    let text: string;
    try {
      const bytes: ArrayBuffer = await hfReadFileBytes(c, this.human(), e.rel);
      const u8: Uint8Array = new Uint8Array(bytes);
      if (!hfLooksLikeText(u8)) {
        this.toast(t($r('app.string.at_files_not_editable')));
        return;
      }
      text = utf8FromBytes(bytes);
    } catch (err) {
      this.toast(t($r('app.string.at_files_read_fail')));
      return;
    }
    const bag: HfEditorBag = new HfEditorBag();
    bag.fileName = e.name;
    bag.meta = hfFmtBytes(e.size);
    bag.initial = text;
    bag.etag = e.etag;
    bag.save = this.editorSave(e, false);
    bag.overwrite = this.editorSave(e, true);
    bag.close = (): void => {
      this.closeDialog();
    };
    this.openDialog(this.gateEditor, new ComponentContent(this.ui, wrapBuilder(editorSheetBuilder), bag));
  }

  // 保存：'saved' | 'conflict'（412）| 'failed'（toast）；force = 不带 If-Match 覆盖
  private editorSave(e: HfEntry, force: boolean): (text: string) => Promise<string> {
    return async (text: string): Promise<string> => {
      try {
        const c: AtConnection = this.mustConn();
        await hfEditFile(c, this.human(), e.rel, force ? '' : e.etag, text);
        this.toast(t($r('app.string.common_saved')));
        this.host.onChanged();
        return 'saved';
      } catch (err) {
        if (err instanceof HfError && (err as HfError).status === 412) {
          this.host.onChanged();
          return 'conflict';
        }
        this.toast(this.errText(err));
        return 'failed';
      }
    };
  }

  // ---------- 重命名 / 移动 ----------

  // 页面 / 详情抽屉入口（'rename' | 'move'）
  openRename(e: HfEntry, mode: string): void {
    if (this.noConn()) {
      return;
    }
    this.openNameSheet(e, mode);
  }

  private openNameSheet(e: HfEntry, mode: string): void {
    const isRename: boolean = mode === 'rename';
    const bag: HfNameBag = new HfNameBag();
    bag.mode = mode;
    bag.targetHint = e.rel;
    bag.initial = isRename ? e.name : hfParentDir(e.rel);
    bag.targetSize = e.isDir ? 0 : e.size;
    bag.dirOptions = isRename ? [] : this.host.dirOptions();
    bag.save = isRename ? this.renameSave(e) : this.moveSave(e);
    bag.close = (): void => {
      this.closeDialog();
    };
    this.openDialog(this.gateName, new ComponentContent(this.ui, wrapBuilder(nameSheetBuilder), bag));
  }

  // 重命名（同目录换名；文件 / 目录同走 拷贝-删除）
  private renameSave(e: HfEntry): (text: string) => Promise<boolean> {
    return async (text: string): Promise<boolean> => {
      const newBase: string = text.trim();
      if (hfValidateName(newBase).length > 0) {
        throw new HfError(0, t($r('app.string.at_files_name_invalid')), '');
      }
      if (newBase === e.name) {
        throw new HfError(0, t($r('app.string.at_files_same_name')), '');
      }
      const c: AtConnection = this.mustConn();
      const parent: string = hfParentDir(e.rel);
      const dst: string = parent.length > 0 ? `${parent}/${newBase}` : newBase;
      const hit: HfEntry | null = await this.findEntry(parent, newBase, e.rel);
      if (hit !== null) {
        if (!e.isDir && !hit.isDir) {
          const ok: boolean = await this.confirmOverwrite();
          if (!ok) {
            return false;
          }
        } else {
          throw new HfError(0, t($r('app.string.at_files_dest_exists')), '');
        }
      }
      this.host.onOpProgress(e.name, 'renaming');
      if (e.isDir) {
        await hfMoveDirectory(c, this.human(), e.rel, dst);
        this.toast(t($r('app.string.at_files_move_ok')));
      } else {
        await hfMoveFile(c, this.human(), e.rel, dst);
        this.toast(t($r('app.string.at_files_rename_ok')));
      }
      this.host.onOpProgress('', '');
      this.host.afterMove(e.rel, dst);
      return true;
    };
  }

  // 移动（目标目录可多段；文件同名 → 覆盖确认，目录目标已存在 → 拒绝）
  private moveSave(e: HfEntry): (text: string) => Promise<boolean> {
    return async (text: string): Promise<boolean> => {
      const destDir: string = text.trim().replace(/^\/+/, '').replace(/\/+$/, '');
      if (hfParentDir(e.rel) === destDir) {
        throw new HfError(0, t($r('app.string.at_files_same_dir')), '');
      }
      if (destDir.length > 0 && hfValidateDestDir(destDir).length > 0) {
        throw new HfError(0, t($r('app.string.at_files_dest_invalid')), '');
      }
      const parent: string = hfParentDir(e.rel);
      const base: string = hfRelBase(e.rel);
      const dst: string = destDir.length > 0 ? `${destDir}/${base}` : base;
      if (dst === e.rel) {
        return true; // 移回原位 = 无操作
      }
      if (e.isDir && dst.startsWith(`${e.rel}/`)) {
        throw new HfError(0, t($r('app.string.at_files_move_into_self')), '');
      }
      const c: AtConnection = this.mustConn();
      const hit: HfEntry | null = await this.findEntry(destDir, base, e.rel);
      if (hit !== null) {
        if (!e.isDir && !hit.isDir) {
          const ok: boolean = await this.confirmOverwrite();
          if (!ok) {
            return false;
          }
        } else {
          throw new HfError(0, t($r('app.string.at_files_dest_exists')), '');
        }
      }
      this.host.onOpProgress(e.name, 'copying');
      if (e.isDir) {
        await hfMoveDirectory(c, this.human(), e.rel, dst);
      } else {
        await hfMoveFile(c, this.human(), e.rel, dst);
      }
      this.host.onOpProgress('', '');
      this.toast(t($r('app.string.at_files_move_ok')));
      this.host.afterMove(e.rel, dst);
      return true;
    };
  }

  // ---------- 删除（→ 回收站 / 彻底删） ----------

  async deleteEntry(e: HfEntry): Promise<void> {
    if (this.noConn()) {
      return;
    }
    if (e.isDir) {
      this.toast(t($r('app.string.at_files_dir_delete_unsupported')));
      return;
    }
    const mode: string = await this.confirmDelete(e);
    if (mode.length === 0) {
      return;
    }
    const c: AtConnection | null = this.host.getConn();
    if (c === null) {
      return;
    }
    try {
      const trashId: string = await hfDeleteFile(c, this.human(), e.rel);
      if (mode === 'purge' && trashId.length > 0) {
        await hfPurgeTrash(c, this.human(), trashId);
        this.toast(t($r('app.string.at_files_deleted_purged')));
      } else {
        this.toast(t($r('app.string.at_files_deleted')));
        if (trashId.length > 0) {
          this.host.onUndo(trashId, e.name);
        }
      }
      this.host.onChanged();
      this.host.onTrashChanged();
    } catch (err) {
      if (err instanceof HfError && (err as HfError).status === 403 && mode === 'purge') {
        this.host.onPurgeForbidden();
      }
      this.toast(this.errText(err));
    }
  }

  // 批量删除（恒软删；串行，部分失败不中断）
  async batchDelete(items: HfEntry[]): Promise<HfBatchResult> {
    const res: HfBatchResult = new HfBatchResult();
    const c: AtConnection | null = this.host.getConn();
    if (c === null) {
      return res;
    }
    for (const it of items) {
      try {
        await hfDeleteFile(c, this.human(), it.rel);
        res.ok += 1;
      } catch (err) {
        res.failed += 1;
        if (res.firstError.length === 0) {
          res.firstError = this.errText(err);
        }
      }
    }
    this.host.onChanged();
    this.host.onTrashChanged();
    return res;
  }

  // ---------- 下载 / 预览 / 覆盖上传 ----------

  // 下载：字节 → 缓存 → 系统「保存到…」（用户取消静默）
  async downloadEntry(e: HfEntry): Promise<boolean> {
    if (this.noConn() || e.isDir) {
      return false;
    }
    const c: AtConnection | null = this.host.getConn();
    if (c === null) {
      return false;
    }
    try {
      const bytes: ArrayBuffer = await hfReadFileBytes(c, this.human(), e.rel);
      const path: string = saveBytesToCache(this.ctx(), new Uint8Array(bytes), e.name);
      const ok: boolean = await saveCachedFileWithPicker(this.ctx(), path, e.name);
      if (!ok) {
        return true; // 用户取消不算失败
      }
      this.toast(t($r('app.string.at_files_download_ok')));
      return true;
    } catch (err) {
      this.toast(`${t($r('app.string.at_files_download_fail'))}：${this.errText(err)}`);
      return false;
    }
  }

  // 预览：字节 → 缓存 → Preview Kit（未命中支持面 → toast 不支持）
  async previewEntry(e: HfEntry): Promise<void> {
    if (this.noConn() || e.isDir) {
      return;
    }
    if (!canSystemPreview(e.name)) {
      this.toast(t($r('app.string.at_files_preview_unsupported')));
      return;
    }
    const c: AtConnection | null = this.host.getConn();
    if (c === null) {
      return;
    }
    try {
      const bytes: ArrayBuffer = await hfReadFileBytes(c, this.human(), e.rel);
      const path: string = saveBytesToCache(this.ctx(), new Uint8Array(bytes), e.name);
      await openCachedFilePreview(this.ctx(), path, e.name);
    } catch (err) {
      this.toast(`${t($r('app.string.at_files_preview_fail'))}：${this.errText(err)}`);
    }
  }

  // 覆盖上传（单文件 picker → 原路径；presign 直传，失败回退直写）
  async overwriteUpload(e: HfEntry): Promise<void> {
    if (this.noConn() || e.isDir) {
      return;
    }
    const c: AtConnection | null = this.host.getConn();
    if (c === null) {
      return;
    }
    let files: PickedFile[] = [];
    try {
      files = await pickFiles(this.ctx(), false);
    } catch (err) {
      return; // 用户取消
    }
    if (files.length === 0) {
      return;
    }
    const f: PickedFile = files[0];
    const ref: RequestRef = { cancel: null };
    try {
      const bytes: Uint8Array = hfReadLocalFile(f.path);
      await hfUploadFile(c, this.human(), e.rel, bytes, f.name, ref);
      this.toast(t($r('app.string.at_files_upload_ok')));
      this.host.onChanged();
    } catch (err) {
      this.toast(this.errText(err));
    } finally {
      removeTemp(f.path);
    }
  }

  // ---------- 新建文件夹 ----------

  openNewFolder(): void {
    if (this.noConn()) {
      return;
    }
    const bag: HfFolderBag = new HfFolderBag();
    bag.targetLabel = this.host.targetLabel();
    bag.save = this.folderSave();
    bag.close = (): void => {
      this.closeDialog();
    };
    this.openDialog(this.gateFolder, new ComponentContent(this.ui, wrapBuilder(folderSheetBuilder), bag));
  }

  private folderSave(): (name: string) => Promise<boolean> {
    return async (name: string): Promise<boolean> => {
      if (hfValidateName(name).length > 0) {
        throw new HfError(0, t($r('app.string.at_files_name_invalid')), '');
      }
      const c: AtConnection = this.mustConn();
      const target: string = this.host.targetDir().replace(/\/+$/, '');
      const rel: string = target.length > 0 ? `${target}/${name}/.keep` : `${name}/.keep`;
      const empty: Uint8Array = new Uint8Array(0);
      await hfWriteFile(c, this.human(), rel, empty, '');
      this.toast(t($r('app.string.at_files_folder_created')));
      this.host.onChanged();
      return true;
    };
  }

  // ---------- 回收站 ----------

  openTrash(): void {
    this.host.onOpenTrash();
  }

  // 恢复（先不带 overwrite；409 = 目标已存在 → 覆盖确认 → 带 overwrite 重试）
  async restoreTrash(e: HfTrashEntry): Promise<void> {
    if (this.noConn()) {
      return;
    }
    const c: AtConnection | null = this.host.getConn();
    if (c === null) {
      return;
    }
    try {
      try {
        await hfRestoreTrash(c, this.human(), e.id, false);
      } catch (err) {
        if (err instanceof HfError && (err as HfError).status === 409) {
          const ok: boolean = await this.confirmOverwrite();
          if (!ok) {
            return;
          }
          await hfRestoreTrash(c, this.human(), e.id, true);
        } else {
          throw err as Error;
        }
      }
      this.toast(t($r('app.string.at_files_trash_restored')));
      this.host.onTrashChanged();
    } catch (err) {
      this.toast(this.errText(err));
    }
  }

  // 彻底删除（admin-only；403 → 隐藏按钮 + 提示）
  async purgeTrash(e: HfTrashEntry): Promise<void> {
    if (this.noConn()) {
      return;
    }
    const ok: boolean = await this.confirmForever();
    if (!ok) {
      return;
    }
    const c: AtConnection | null = this.host.getConn();
    if (c === null) {
      return;
    }
    try {
      await hfPurgeTrash(c, this.human(), e.id);
      this.toast(t($r('app.string.at_files_trash_purged')));
      this.host.onTrashChanged();
    } catch (err) {
      if (err instanceof HfError && (err as HfError).status === 403) {
        this.host.onPurgeForbidden();
      }
      this.toast(this.errText(err));
    }
  }

  // ---------- 配额 ----------

  // 打开配额卡（数据由页面取好传入；canSet = 设置控件可见性）
  openQuotaSheet(quota: HfQuota, canSet: boolean): void {
    const bag: HfQuotaBag = new HfQuotaBag();
    bag.quota = quota;
    bag.canSet = canSet;
    bag.save = this.quotaSave();
    bag.clear = this.quotaClear();
    bag.close = (): void => {
      this.closeDialog();
    };
    this.openDialog(this.gateQuota, new ComponentContent(this.ui, wrapBuilder(quotaSheetBuilder), bag));
  }

  // 保存配额（容量空 / 文件数空 = 不限；0 = 零额度；403 → 隐藏控件）
  private quotaSave(): (capacityText: string, unit: string, filesText: string) => Promise<boolean> {
    return async (capacityText: string, unit: string, filesText: string): Promise<boolean> => {
      const c: AtConnection = this.mustConn();
      const bytes: number = hfQuotaBytesOf(capacityText, unit);
      const files: number = hfQuotaFilesOf(filesText);
      const hasBytes: boolean = capacityText.trim().length > 0;
      const hasFiles: boolean = filesText.trim().length > 0;
      if ((hasBytes && isNaN(bytes)) || (hasFiles && isNaN(files))) {
        throw new HfError(0, t($r('app.string.at_files_quota_invalid')), '');
      }
      // 数据层（hfSetQuota）在 quotaBytes=null 时只发容量字段，文件数会被丢弃 →
      // 单独设置文件数无落点，明确提示而不是静默无效（改数据层超出本文件范围）。
      if (!hasBytes && hasFiles) {
        throw new HfError(0, t($r('app.string.at_files_quota_files_only')), '');
      }
      try {
        await hfSetQuota(c, this.human(), hasBytes ? bytes : null, hasFiles ? files : null);
        this.toast(t($r('app.string.at_files_quota_set_ok')));
        return true;
      } catch (err) {
        if (err instanceof HfError && (err as HfError).status === 403) {
          this.host.onQuotaForbidden();
        }
        throw err as Error;
      }
    };
  }

  // 清除配额（quotaBytes = null = 无限制）
  private quotaClear(): () => Promise<boolean> {
    return async (): Promise<boolean> => {
      const c: AtConnection = this.mustConn();
      try {
        await hfSetQuota(c, this.human(), null, null);
        this.toast(t($r('app.string.at_files_quota_cleared')));
        return true;
      } catch (err) {
        if (err instanceof HfError && (err as HfError).status === 403) {
          this.host.onQuotaForbidden();
        }
        throw err as Error;
      }
    };
  }

  // ---------- 菜单分发 ----------

  onMenuAction(e: HfEntry, action: string): void {
    if (action === 'detail') {
      this.host.onDetail(e);
    } else if (action === 'edit') {
      void this.onFileTap(e);
    } else if (action === 'rename') {
      this.openNameSheet(e, 'rename');
    } else if (action === 'move') {
      this.openNameSheet(e, 'move');
    } else if (action === 'download') {
      void this.downloadEntry(e);
    } else if (action === 'delete') {
      void this.deleteEntry(e);
    }
  }
}
