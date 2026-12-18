/*
 * 「同步设置」弹窗（插件 SyncSettingsModal 1:1，适配本地引擎）——六分组卡：
 *   ① 状态：上次运行（相对时间 + 结果徽标；从未跑显「尚未运行」）/ 镜像目录 /
 *     属主 / 已镜像文件数；
 *   ② 操作：立即同步（busy 态 + 结果行 + toast）、取消同步（二次确认，只删
 *     本地镜像不碰远端）、暂停/恢复开关（暂停只停传输，不动文件）；
 *   ③ 进度：阶段 + 已同步字节 + 进度条（500ms 轮询读引擎状态）；
 *   ④ 同步范围：摘要行 + 「选择文件夹…」入口（嵌套范围弹窗：递归总开关 +
 *     逐文件夹开关 → 导出 include globs；对 files 根相对路径全串匹配、
 *     * 不跨目录、** 含目录、exclude 优先）+ 保存（立即裁剪越界本地镜像）；
 *   ⑤ 冲突：pull etag 分叉列表（本地旧副本已改名 .conflict-<ts>）+ 清空记录；
 *   ⑥ 高级：导出镜像索引到应用沙箱 JSON。
 * 数据源 = 本地同步引擎 FileSyncState（fsStateOf，全部落盘）——不依赖连接，
 * 仅「立即同步」需有效连接（无则提示 at_settings_no_conn）。
 * 轮询：aboutToAppear 起 setInterval(500ms)，新对象引用赋 @State snap 驱动
 * 重渲（旧版镜像两行同模式；旧实现已清理）；
 * aboutToDisappear 清 timer（关闭后轮询停止，无持续日志）。
 * 响应式：所有可变字段 @State/@Prop；各卡 builder 体内直读 this.snap
 * （基本类型形参传动态值会停旧帧，conflictRow 的形参在各自 ForEach
 * 项生命周期内恒定，安全）。
 * 范围弹窗：嵌套 ComponentContent 打开（ManageDialogs openNode 同款
 * seq/closer/dispose 幂等）；不触碰父弹窗（页面 syncSettingsDialogId）的 closer。
 */
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { ComponentContent, promptAction } from '@kit.ArkUI';
import { t, tf } from '../../services/I18n';
import { UiTokens } from '../../theme/UiTokens';
import { accentColor } from '../../theme/Accent';
import { DialogFrame } from '../DialogFrame';
import { HfScopeBag, hfScopeDialogBuilder } from './HumanFilesSyncScopeDialog';
import { showToast } from '../PromptUtil';
import { hostContext } from '../../services/HostContext';
import { AtConnection, loadConnectionSafe } from '../../services/ConnectionStore';
import { hfFmtBytes, hfFmtTs } from '../../services/AtHumanFilesModels';
import {
  FileSyncState,
  FsIndexEntry,
  fsFileExists,
  fsMirrorPath,
  fsRelSafe,
  fsUnlink,
  fsUserMirrorRoot
} from '../../services/local/FileSyncState';
import {
  fsPruneToScope,
  fsRoundInFlight,
  fsRunRound,
  fsStateOf
} from '../../services/local/FileSyncEngine';
import { fsEmitState, fsForceFullVerify } from '../../services/local/FileSyncParts';
import {
  UserDirAccess,
  UserDirReason,
  applyMirrorRoot,
  ensureUserDirAccess
} from '../../services/local/UserDir';

// ---------- 轮询快照（plain 类；refresh 每 500ms 拷贝出新引用驱动重渲） ----------

class FsSettingsSnap {
  user: string = '';
  mirrorRoot: string = '';
  // 当前镜像根是否已切到公共目录（true=公共 文档/AgentTeams）
  userRootOn: boolean = false;
  indexCount: number = 0;
  enabled: boolean = false;
  syncing: boolean = false;
  paused: boolean = false;
  lastRunAt: number = 0;
  lastResult: string = '';
  lastError: string = '';
  progressPhase: string = 'idle';
  progressScanned: number = 0;
  progressTotal: number = 0;
  progressBytes: number = 0;
  includeGlobs: string[] = [];
  excludeGlobs: string[] = [];
  scopeSelection: Map<string, boolean> = new Map();
  scopeRecursive: boolean = true;
  conflicts: string[] = [];
}

function readSettingsSnap(): FsSettingsSnap {
  const s: FsSettingsSnap = new FsSettingsSnap();
  const st: FileSyncState | null = fsStateOf();
  if (st === null) {
    return s;
  }
  s.user = st.user;
  s.indexCount = st.index.size;
  s.enabled = st.enabled;
  s.syncing = st.syncing;
  s.paused = st.paused;
  s.lastRunAt = st.lastRunAt;
  s.lastResult = st.lastResult;
  s.lastError = st.lastError;
  s.progressPhase = st.progressPhase;
  s.progressScanned = st.progressScanned;
  s.progressTotal = st.progressTotal;
  s.progressBytes = st.progressBytes;
  s.includeGlobs = st.includeGlobs.slice();
  s.excludeGlobs = st.excludeGlobs.slice();
  s.scopeSelection = new Map(st.scopeSelection);
  s.scopeRecursive = st.scopeRecursive;
  s.conflicts = st.conflicts.slice();
  return s;
}

// ---------- 弹窗组件 ----------

@Component
export struct HumanFilesSyncSettingsSheet {
  @Prop isDark: boolean = false;
  // 老控制器不支持递归列表 → 「选择文件夹…」禁用（摘要仍显示生效 include 推导）
  @Prop canRecursive: boolean = false;
  onClose: () => void = (): void => {};

  @State private snap: FsSettingsSnap = new FsSettingsSnap();
  @State private runBusy: boolean = false;
  @State private runMsg: string = '';
  @State private runMsgTone: string = ''; // '' | ok | partial | fail
  @State private unsyncPath: string = '';
  @State private exportBusy: boolean = false;
  @State private exportPath: string = '';
  // 同步目录切换（公共文档）：busy 门 + 三分类错误文案
  @State private dirBusy: boolean = false;
  @State private dirErr: string = '';

  // TextInput 的 controller 形参类型是 TextInputController（本 SDK 的
  // TextController 缺该类型要求的成员）；清空用 deleteText()（无参=删全部）
  private unsyncCtrl: TextInputController = new TextInputController();
  private pollTimer: number = -1;
  // 范围弹窗（嵌套 ComponentContent；ManageDialogs.openNode 同款 seq/closer 幂等）
  private scopeSeq: number = 0;
  private scopeNode: ComponentContent<HfScopeBag> | null = null;
  private scopeCloser: (() => void) | null = null;

  aboutToAppear(): void {
    this.refresh();
    this.pollTimer = setInterval((): void => {
      this.refresh();
    }, 500);
  }

  aboutToDisappear(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
    // 父弹窗先关时收掉还开着的范围弹窗，不留孤儿窗口
    this.closeScopeDialog();
  }

  private ctx(): common.UIAbilityContext {
    return hostContext(this.getUIContext()) as common.UIAbilityContext;
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  // 轮询刷新：新对象引用赋 @State → 整树重渲（镜像根走模块态 fsUserMirrorRoot，
  // 沙箱时显既有文案；不在此取 ctx，避免轮询路径依赖宿主）
  private refresh(): void {
    const s: FsSettingsSnap = readSettingsSnap();
    const u: string = fsUserMirrorRoot();
    s.mirrorRoot = u.length > 0 ? u : t($r('app.string.at_filesync_dir_sandbox'));
    s.userRootOn = u.length > 0;
    this.snap = s;
  }

  // ---------- 同步目录（公共「文档/AgentTeams」↔ 应用沙箱） ----------

  private dirReasonText(r: UserDirReason): string {
    if (r === UserDirReason.UNSUPPORTED) {
      return t($r('app.string.at_filesync_dir_unsupported'));
    }
    if (r === UserDirReason.DENIED) {
      return t($r('app.string.at_filesync_dir_denied'));
    }
    return t($r('app.string.at_filesync_dir_io'));
  }

  // 切根 + 对齐镜像：偏好落盘 → 清游标触发一次全量校验（已开启镜像则立即跑一轮）
  private switchMirrorRoot(useUserDir: boolean): void {
    const ctx: common.UIAbilityContext = this.ctx();
    const on: boolean = applyMirrorRoot(useUserDir);
    const st: FileSyncState | null = fsStateOf();
    if (st !== null) {
      st.useUserDir = on;
      void st.save();
      fsForceFullVerify(ctx, st);
    }
    fsEmitState();
    this.refresh();
  }

  // 开启：申请「文档」目录权限（仅平板 / 2in1 等支持设备；手机入口不可达）→ 成功切根，失败三分类提示并保持沙箱
  private async enableUserDir(): Promise<void> {
    if (this.dirBusy) {
      return;
    }
    this.dirBusy = true;
    this.dirErr = '';
    try {
      const res: UserDirAccess = await ensureUserDirAccess(this.ctx());
      if (!res.ok) {
        this.dirErr = this.dirReasonText(res.reason);
        this.refresh();
        return;
      }
      this.switchMirrorRoot(true);
    } finally {
      this.dirBusy = false;
    }
  }

  private disableUserDir(): void {
    if (this.dirBusy) {
      return;
    }
    this.dirErr = '';
    this.switchMirrorRoot(false);
  }

  // ---------- 操作 ----------

  // 立即同步：busy 门 → 暂停/在跑/无连接提示 → 跑一轮 → 结果行 + toast
  private async doRun(): Promise<void> {
    if (this.runBusy) {
      return;
    }
    const st: FileSyncState | null = fsStateOf();
    if (st === null) {
      this.toast(t($r('app.string.at_filesync_set_no_state')));
      return;
    }
    if (st.paused) {
      this.toast(t($r('app.string.at_filesync_set_paused_hint')));
      return;
    }
    if (st.syncing || fsRoundInFlight()) {
      this.toast(t($r('app.string.at_filesync_set_busy')));
      return;
    }
    this.runBusy = true;
    this.runMsg = '';
    this.runMsgTone = '';
    try {
      const conn: AtConnection | null = await loadConnectionSafe(this.ctx());
      if (conn === null) {
        this.toast(t($r('app.string.at_settings_no_conn')));
        return;
      }
      const ok: boolean = await fsRunRound(conn, st.user, st, this.ctx());
      if (ok) {
        if (st.lastResult === 'partial') {
          this.runMsgTone = 'partial';
          this.runMsg = t($r('app.string.at_filesync_set_run_partial'));
        } else {
          this.runMsgTone = 'ok';
          this.runMsg = t($r('app.string.at_filesync_set_run_ok'));
        }
        this.toast(this.runMsg);
      } else {
        this.runMsgTone = 'fail';
        this.runMsg = `${t($r('app.string.at_filesync_set_run_fail'))}：${st.lastError}`;
        this.toast(this.runMsg);
      }
    } catch (e) {
      this.runMsgTone = 'fail';
      this.runMsg = e instanceof Error ? e.message : String(e);
      this.toast(this.runMsg);
    } finally {
      this.runBusy = false;
      this.refresh();
    }
  }

  // 取消同步：二次确认 → 只删本地镜像（index/local/deferred + 镜像文件），远端不动
  private async doUnsync(): Promise<void> {
    const p: string = this.unsyncPath.trim();
    if (p.length === 0) {
      return;
    }
    const st: FileSyncState | null = fsStateOf();
    if (st === null) {
      return;
    }
    const ok: boolean = await this.confirm(
      t($r('app.string.at_filesync_set_unsync_title')),
      tf($r('app.string.at_filesync_set_unsync_msg'), p),
      t($r('app.string.at_filesync_set_unsync')), true);
    if (!ok) {
      return;
    }
    if (!fsRelSafe(p)) {
      this.toast(t($r('app.string.at_filesync_set_unsync_bad')));
      return;
    }
    const had: boolean = st.index.has(p) || fsFileExists(fsMirrorPath(this.ctx(), p));
    fsUnlink(fsMirrorPath(this.ctx(), p));
    st.index.delete(p);
    st.local.delete(p);
    const di: number = st.deferred.indexOf(p);
    if (di >= 0) {
      st.deferred.splice(di, 1);
    }
    await st.save();
    fsEmitState();
    this.unsyncPath = '';
    this.unsyncCtrl.deleteText();
    this.refresh();
    this.toast(had ? t($r('app.string.at_filesync_set_unsync_done'))
      : t($r('app.string.at_filesync_set_unsync_absent')));
  }

  // 暂停/恢复：只停传输（fsRunRound 入口与轮内检查），不动任何文件
  private doTogglePause(v: boolean): void {
    const st: FileSyncState | null = fsStateOf();
    if (st === null) {
      return;
    }
    st.paused = v;
    void st.save().then((): void => {
      fsEmitState();
      this.refresh();
      this.toast(v ? t($r('app.string.at_filesync_set_paused_done'))
        : t($r('app.string.at_filesync_set_resumed_done')));
    });
  }

  // ---------- 同步范围 ----------

  // 嵌套打开范围弹窗（ComponentContent；不触碰父弹窗 closer）。连接获取失败
  // 仍打开（弹窗内空态），humanName 缺省 → 同样空态。
  private async openScopeDialog(): Promise<void> {
    if (this.scopeNode !== null) {
      return;
    }
    const st: FileSyncState | null = fsStateOf();
    if (st === null) {
      this.toast(t($r('app.string.at_filesync_set_no_state')));
      return;
    }
    let conn: AtConnection | null = null;
    try {
      conn = await loadConnectionSafe(this.ctx());
    } catch (e) {
      conn = null;
    }
    const seq: number = ++this.scopeSeq;
    const bag: HfScopeBag = new HfScopeBag();
    bag.isDark = this.isDark;
    bag.conn = conn;
    bag.humanName = st.user;
    bag.initialSelection = new Map(st.scopeSelection);
    bag.initialRecursive = st.scopeRecursive;
    bag.onClose = (): void => {
      this.closeScopeDialog();
    };
    bag.onSaved = (sel: Map<string, boolean>, recursive: boolean, inc: string[]): Promise<boolean> => {
      return this.applyScope(sel, recursive, inc);
    };
    const node: ComponentContent<HfScopeBag> =
      new ComponentContent(this.getUIContext(), wrapBuilder(hfScopeDialogBuilder), bag);
    this.scopeNode = node;
    let released: boolean = false;
    const release = (): void => {
      if (!released) {
        released = true;
        if (this.scopeNode === node) {
          this.scopeNode = null;
          this.scopeCloser = null;
        }
        node.dispose();
      }
    };
    this.scopeCloser = (): void => {
      void this.getUIContext().getPromptAction().closeCustomDialog(node).then((): void => {
        release();
      }).catch((e: Error): void => {
        release();
      });
    };
    const opts: promptAction.BaseDialogOptions = {
      autoCancel: true,
      onDidDisappear: (): void => {
        // 遮罩/返回键关掉：只清理本次弹窗的 closer（seq 匹配）
        if (seq === this.scopeSeq) {
          this.scopeCloser = null;
        }
        release();
      }
    };
    void this.getUIContext().getPromptAction().openCustomDialog(node, opts).catch((e: Error): void => {
      if (seq === this.scopeSeq) {
        this.scopeCloser = null;
      }
      release();
    });
  }

  private closeScopeDialog(): void {
    const c: (() => void) | null = this.scopeCloser;
    this.scopeCloser = null;
    if (c !== null) {
      c();
    }
  }

  // 保存范围：selection/recursive 写回 + include 导出落盘 + 立即裁剪越界本地
  // 镜像（越界路径不再被镜像）；成功关范围弹窗刷摘要，失败保持打开
  private async applyScope(sel: Map<string, boolean>, recursive: boolean,
    inc: string[]): Promise<boolean> {
    const st: FileSyncState | null = fsStateOf();
    if (st === null) {
      this.toast(t($r('app.string.at_filesync_set_no_state')));
      return false;
    }
    st.scopeSelection = new Map(sel);
    st.scopeRecursive = recursive;
    st.includeGlobs = inc.slice();
    // 全关（include 空）→ 用 exclude ** 表达「一个都不同步」（空 include = 引擎全量回退）
    st.excludeGlobs = inc.length === 0 ? ['**'] : [];
    try {
      await fsPruneToScope(this.ctx(), st);
      await st.save();
      fsEmitState();
      this.refresh();
      this.toast(t($r('app.string.at_filesync_set_scope_saved')));
      this.closeScopeDialog();
      return true;
    } catch (e) {
      this.toast(e instanceof Error ? e.message : String(e));
      return false;
    }
  }

  // 范围摘要（插件 scopeSummary 口径，引擎 glob 无 files/ 前缀）：
  // include 空 + exclude ** = 显式全关；include 空 = 全量回退；单条根 glob
  // 按字面语义；其余按 selection 开启条数 + 递归态拼后缀
  private scopeSummaryText(): string {
    const inc: string[] = this.snap.includeGlobs;
    if (inc.length === 0) {
      return this.snap.excludeGlobs.indexOf('**') >= 0
        ? t($r('app.string.at_filesync_scope_summary_none'))
        : t($r('app.string.at_filesync_scope_summary_all'));
    }
    if (inc.length === 1 && inc[0] === '**') {
      return t($r('app.string.at_filesync_scope_summary_all'));
    }
    if (inc.length === 1 && inc[0] === '*') {
      return t($r('app.string.at_filesync_scope_summary_root'));
    }
    let folders: number = 0;
    for (const k of this.snap.scopeSelection.keys()) {
      if (this.snap.scopeSelection.get(k) !== false) {
        folders += 1;
      }
    }
    const label: string = folders > 0
      ? tf($r('app.string.at_filesync_scope_folders_n'), folders)
      : tf($r('app.string.at_filesync_scope_rules_n'), inc.length);
    return this.snap.scopeRecursive
      ? tf($r('app.string.at_filesync_scope_suf_on'), label)
      : tf($r('app.string.at_filesync_scope_suf_off'), label);
  }

  // ---------- 冲突 ----------

  private doClearConflicts(): void {
    const st: FileSyncState | null = fsStateOf();
    if (st === null) {
      return;
    }
    st.clearConflicts();
    void st.save().then((): void => {
      fsEmitState();
      this.refresh();
      this.toast(t($r('app.string.at_filesync_set_conf_cleared')));
    });
  }

  // 冲突记录行格式 'ts|rel|copyPath'
  private confParts(c: string): string[] {
    return c.split('|');
  }

  private confTime(c: string): string {
    const p: string[] = this.confParts(c);
    const ts: number = Number(p[0]);
    if (!isFinite(ts) || ts <= 0) {
      return '';
    }
    return hfFmtTs(new Date(ts).toISOString());
  }

  private confPath(c: string): string {
    const p: string[] = this.confParts(c);
    return p.length > 1 ? p[1] : c;
  }

  private confCopy(c: string): string {
    const p: string[] = this.confParts(c);
    return p.length > 2 ? p.slice(2).join('|') : '';
  }

  // ---------- 高级：导出 ----------

  // 镜像索引导出为应用沙箱 JSON（沙箱路径无 UI 可见入口，弹窗内显示路径供 hdc 取用）
  private async doExport(): Promise<void> {
    if (this.exportBusy) {
      return;
    }
    const st: FileSyncState | null = fsStateOf();
    if (st === null) {
      this.toast(t($r('app.string.at_filesync_set_no_state')));
      return;
    }
    this.exportBusy = true;
    try {
      const entries: Record<string, Object> = {};
      for (const k of st.index.keys()) {
        const it: FsIndexEntry | undefined = st.index.get(k);
        if (it === undefined) {
          continue;
        }
        const o: Record<string, Object> = {};
        o['size'] = it.size;
        o['etag'] = it.etag;
        o['ts'] = it.ts;
        entries[k] = o;
      }
      const r: Record<string, Object> = {};
      r['user'] = st.user;
      r['generatedAt'] = Date.now();
      r['mirrorRoot'] = this.snap.mirrorRoot;
      r['count'] = st.index.size;
      r['entries'] = entries;
      const p: string = `${this.ctx().filesDir}/mirror-manifest-${Date.now()}.json`;
      const f: fileIo.File = fileIo.openSync(p,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify(r, null, 2));
      } finally {
        fileIo.closeSync(f);
      }
      this.exportPath = p;
      this.toast(t($r('app.string.at_filesync_set_export_ok')));
    } catch (e) {
      this.toast(t($r('app.string.at_filesync_set_export_fail')));
    } finally {
      this.exportBusy = false;
    }
  }

  // ---------- 展示辅助 ----------

  private relTime(ts: number): string {
    const d: number = Date.now() - ts;
    if (d < 60 * 1000) {
      return t($r('app.string.at_filesync_set_rel_now'));
    }
    if (d < 3600 * 1000) {
      return tf($r('app.string.at_filesync_set_rel_min'), Math.max(1, Math.round(d / 60000)));
    }
    if (d < 24 * 3600 * 1000) {
      return tf($r('app.string.at_filesync_set_rel_hour'), Math.round(d / 3600000));
    }
    if (d < 7 * 24 * 3600 * 1000) {
      return tf($r('app.string.at_filesync_set_rel_day'), Math.round(d / 86400000));
    }
    return new Date(ts).toLocaleString();
  }

  private resultLabel(): string {
    if (this.snap.lastResult === 'ok') {
      return t($r('app.string.at_filesync_set_res_ok'));
    }
    if (this.snap.lastResult === 'partial') {
      return t($r('app.string.at_filesync_set_res_partial'));
    }
    return t($r('app.string.at_filesync_set_res_failed'));
  }

  private resultColor(): ResourceColor {
    if (this.snap.lastResult === 'ok') {
      return $r('app.color.status_success');
    }
    if (this.snap.lastResult === 'partial') {
      return $r('app.color.status_warning');
    }
    return $r('app.color.status_error');
  }

  private phaseLabel(): string {
    if (this.snap.progressPhase === 'scanning') {
      return t($r('app.string.at_filesync_set_scanning'));
    }
    if (this.snap.progressPhase === 'syncing') {
      return t($r('app.string.at_filesync_syncing'));
    }
    if (this.snap.progressPhase === 'done') {
      return t($r('app.string.at_filesync_set_done'));
    }
    return t($r('app.string.at_filesync_set_idle'));
  }

  private progressPercent(): number {
    if (this.snap.progressTotal > 0) {
      const p: number = Math.round(this.snap.progressScanned / this.snap.progressTotal * 100);
      return p > 100 ? 100 : p;
    }
    return this.snap.progressScanned > 0 ? 100 : 0;
  }

  private progressText(): string {
    if (this.snap.progressTotal > 0) {
      return tf($r('app.string.at_filesync_set_files_of'), this.snap.progressScanned, this.snap.progressTotal);
    }
    return tf($r('app.string.at_filesync_set_files_done'), this.snap.progressScanned);
  }

  private runMsgColor(): ResourceColor {
    if (this.runMsgTone === 'ok') {
      return $r('app.color.status_success');
    }
    if (this.runMsgTone === 'partial') {
      return $r('app.color.status_warning');
    }
    return $r('app.color.status_error');
  }

  // 二次确认（TrashPanel 同款：showAlertDialog + Promise）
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

  // ---------- 卡片 builders（体内直读 this.snap；动态值不走基本类型形参） ----------

  @Builder
  statusCard() {
    Column({ space: 8 }) {
      Text(t($r('app.string.common_status')))
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_secondary'))
      Row({ space: 8 }) {
        Text(t($r('app.string.at_filesync_set_last_run')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
        if (this.snap.lastRunAt > 0) {
          Text(this.relTime(this.snap.lastRunAt))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_primary_strong'))
          if (this.snap.lastResult.length > 0) {
            Text(this.resultLabel())
              .fontSize(UiTokens.fsChip)
              .fontColor(this.resultColor())
              .padding({ left: 8, right: 8, top: 2, bottom: 2 })
              .borderRadius(9)
              .backgroundColor($r('app.color.card_bg'))
              .border({ width: 1, color: $r('app.color.line'), radius: 9 })
          }
        } else {
          Text(t($r('app.string.at_filesync_set_never')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_tertiary'))
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Row() {
        Text(t($r('app.string.at_filesync_set_mirror_dir')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
        Text(this.snap.mirrorRoot)
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: 12 })
      }
      .width('100%')
      // 同步目录（仅平板 / 2in1 等支持设备的本弹窗可达；手机页内无同步入口）：
      // 未开启公共目录 →「开启同步到个人目录」（申请 Documents 权限）；已开启 →「关闭（回沙箱）」
      Row({ space: 8 }) {
        Text(t($r('app.string.at_filesync_dir')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(this.snap.userRootOn ? t($r('app.string.at_filesync_dir_disable'))
            : t($r('app.string.at_filesync_dir_enable')))
            .fontSize(UiTokens.fsChip)
            .fontColor(this.snap.userRootOn ? $r('app.color.text_secondary') : accentColor(this.isDark))
        }
        .height(30)
        .padding({ left: 12, right: 12 })
        .borderRadius(15)
        .backgroundColor($r('app.color.card_surface'))
        .border({ width: 1, color: $r('app.color.line'), radius: 15 })
        .enabled(!this.dirBusy)
        .onClick((): void => {
          if (this.snap.userRootOn) {
            this.disableUserDir();
          } else {
            void this.enableUserDir();
          }
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.dirErr.length > 0) {
        Text(this.dirErr)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.status_error'))
          .width('100%')
      }
      if (this.snap.user.length > 0) {
        Row() {
          Text(t($r('app.string.at_filesync_set_owner')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_secondary'))
          Text(this.snap.user)
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_primary_strong'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .margin({ left: 12 })
        }
        .width('100%')
      }
      Row() {
        Text(t($r('app.string.at_filesync_set_files_count')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
        Text(tf($r('app.string.at_filesync_set_files_count_of'), this.snap.indexCount))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .layoutWeight(1)
          .margin({ left: 12 })
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
  }

  @Builder
  actionsCard() {
    Column({ space: 10 }) {
      Text(t($r('app.string.at_filesync_set_actions')))
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_secondary'))
      // 立即同步（busy：spinner + 「同步中…」）
      Row({ space: 8 }) {
        if (this.runBusy) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color(accentColor(this.isDark))
          Text(t($r('app.string.at_filesync_syncing')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_primary_strong'))
        } else {
          Image($r('app.media.refresh_cw'))
            .width(15)
            .height(15)
            .fillColor($r('app.color.text_secondary'))
          Text(t($r('app.string.at_filesync_set_run')))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_primary_strong'))
        }
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .borderRadius(10)
      .backgroundColor($r('app.color.card_bg'))
      .border({ width: 1, color: $r('app.color.line'), radius: 10 })
      .alignItems(VerticalAlign.Center)
      .enabled(!this.runBusy)
      .onClick((): void => {
        void this.doRun();
      })
      if (this.runMsg.length > 0) {
        Text(this.runMsg)
          .fontSize(UiTokens.fsChip)
          .fontColor(this.runMsgColor())
          .maxLines(3)
          .width('100%')
      }
      // 取消同步（只删本地镜像）
      Row({ space: 6 }) {
        TextInput({ controller: this.unsyncCtrl, placeholder: t($r('app.string.at_filesync_set_unsync_ph')) })
          .height(36)
          .fontSize(UiTokens.fsSecondary)
          .backgroundColor($r('app.color.card_bg'))
          .borderRadius(10)
          .layoutWeight(1)
          .onChange((v: string): void => {
            this.unsyncPath = v;
          })
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(t($r('app.string.at_filesync_set_unsync')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_error'))
        }
        .height(36)
        .padding({ left: 12, right: 12 })
        .borderRadius(10)
        .backgroundColor($r('app.color.card_bg'))
        .border({ width: 1, color: $r('app.color.line'), radius: 10 })
        .onClick((): void => {
          void this.doUnsync();
        })
      }
      .width('100%')
      Text(t($r('app.string.at_filesync_set_unsync_hint')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
      // 暂停/恢复
      Row({ space: 8 }) {
        Text(t($r('app.string.at_filesync_set_pause')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
        if (this.snap.paused) {
          Text(t($r('app.string.at_filesync_set_paused')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.status_warning'))
        }
        Toggle({ type: ToggleType.Switch, isOn: this.snap.paused })
          .selectedColor(accentColor(this.isDark))
          .onChange((v: boolean): void => {
            this.doTogglePause(v);
          })
      }
      .width('100%')
      Text(t($r('app.string.at_filesync_set_pause_hint')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
  }

  @Builder
  progressCard() {
    Column({ space: 8 }) {
      Text(t($r('app.string.at_filesync_set_progress')))
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_secondary'))
      Row() {
        Text(this.phaseLabel())
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
        if (this.snap.progressPhase !== 'idle') {
          Text(tf($r('app.string.at_filesync_set_bytes_done'), hfFmtBytes(this.snap.progressBytes)))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
        }
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
      .alignItems(VerticalAlign.Center)
      if (this.snap.progressPhase !== 'idle') {
        Progress({ value: this.progressPercent(), total: 100, type: ProgressType.Linear })
          .width('100%')
          .color(accentColor(this.isDark))
        Text(this.progressText())
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
  }

  @Builder
  scopeCard() {
    Column({ space: 8 }) {
      Text(t($r('app.string.at_filesync_set_scope')))
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_secondary'))
      // 摘要行（插件 scopeSummary 口径；由生效 include + selection + 递归态推导）
      Text(this.scopeSummaryText())
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.text_primary_strong'))
        .width('100%')
      // 「选择文件夹…」入口（嵌套范围弹窗；老控制器不支持递归列表 → 禁用 + 说明）
      Button({ type: ButtonType.Normal, stateEffect: true }) {
        Text(t($r('app.string.at_filesync_scope_pick')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor(accentColor(this.isDark))
      }
      .height(38)
      .padding({ left: 16, right: 16 })
      .borderRadius(10)
      .backgroundColor($r('app.color.card_bg'))
      .border({ width: 1, color: $r('app.color.line'), radius: 10 })
      .enabled(this.canRecursive)
      .onClick((): void => {
        void this.openScopeDialog();
      })
      if (!this.canRecursive) {
        Text(t($r('app.string.at_filesync_scope_ctl_unsupported')))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
      }
      Text(t($r('app.string.at_filesync_set_scope_empty')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
      Text(t($r('app.string.at_filesync_set_glob_hint')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
  }

  @Builder
  conflictRow(c: string) {
    Column({ space: 2 }) {
      Row({ space: 8 }) {
        Text(this.confPath(c))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_primary_strong'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.confTime(c))
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
      }
      .width('100%')
      Text(`${t($r('app.string.at_filesync_set_conf_copy'))} ${this.confCopy(c)}`)
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 8 })
    .borderRadius(8)
    .backgroundColor($r('app.color.card_bg'))
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  conflictsCard() {
    Column({ space: 8 }) {
      if (this.snap.conflicts.length > 0) {
        Row() {
          Text(tf($r('app.string.at_filesync_set_conflicts_n'), this.snap.conflicts.length))
            .fontSize(UiTokens.fsSecondary)
            .fontColor($r('app.color.text_primary_strong'))
          Text(t($r('app.string.at_filesync_set_conf_clear')))
            .fontSize(UiTokens.fsChip)
            .fontColor($r('app.color.text_tertiary'))
            .padding({ left: 10, right: 10, top: 4, bottom: 4 })
            .borderRadius(10)
            .backgroundColor($r('app.color.card_bg'))
            .border({ width: 1, color: $r('app.color.line'), radius: 10 })
            .onClick((): void => {
              this.doClearConflicts();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceBetween)
        .alignItems(VerticalAlign.Center)
        ForEach(this.snap.conflicts, (c: string): void => {
          this.conflictRow(c)
        }, (c: string): string => c)
      } else {
        Text(t($r('app.string.at_filesync_set_no_conflicts')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_tertiary'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
  }

  @Builder
  advancedCard() {
    Column({ space: 8 }) {
      Text(t($r('app.string.at_filesync_set_advanced')))
        .fontSize(UiTokens.fsCaption)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_secondary'))
      Row({ space: 8 }) {
        Text(t($r('app.string.at_filesync_set_export')))
          .fontSize(UiTokens.fsSecondary)
          .fontColor($r('app.color.text_secondary'))
          .layoutWeight(1)
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Text(this.exportBusy ? t($r('app.string.at_filesync_set_exporting'))
            : t($r('app.string.at_filesync_set_export')))
            .fontSize(UiTokens.fsChip)
            .fontColor(accentColor(this.isDark))
        }
        .height(36)
        .padding({ left: 12, right: 12 })
        .borderRadius(10)
        .backgroundColor($r('app.color.card_bg'))
        .border({ width: 1, color: $r('app.color.line'), radius: 10 })
        .enabled(!this.exportBusy)
        .onClick((): void => {
          void this.doExport();
        })
      }
      .width('100%')
      if (this.exportPath.length > 0) {
        Text(this.exportPath)
          .fontSize(UiTokens.fsChip)
          .fontColor($r('app.color.text_tertiary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      Text(t($r('app.string.at_filesync_set_export_hint')))
        .fontSize(UiTokens.fsChip)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding(UiTokens.cardPad)
    .borderRadius(UiTokens.cardRadius)
    .backgroundColor($r('app.color.card_surface'))
    .border({ width: 1, color: $r('app.color.line'), radius: UiTokens.cardRadius })
  }

  @Builder
  body() {
    Column({ space: UiTokens.cardVGap }) {
      this.statusCard()
      this.actionsCard()
      this.progressCard()
      this.scopeCard()
      this.conflictsCard()
      this.advancedCard()
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  // 无底部按钮：DialogFrame 不传 actions → actions 栏不渲染（标题栏 ✕ 仍可关）
  build() {
    DialogFrame({
      title: t($r('app.string.at_filesync_set_title')),
      onClose: (): void => {
        this.onClose();
      },
      content: (): void => {
        this.body();
      }
    })
  }
}
