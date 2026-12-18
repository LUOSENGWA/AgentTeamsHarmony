/*
 * 管理工作台 · 配置类大弹窗调度（窗口级 openCustomDialog + ComponentContent）。
 *
 * 为什么用 ComponentContent 而不是把 builder 闭包塞进 CustomDialogOptions：
 *   本文件的弹窗由普通类（ManageDialogOps）打开，没有组件实例可取成员 @Builder。
 *   若把全局 @Builder 包进普通箭头函数再交给 openCustomDialog，CustomBuilder 的
 *   observeComponentCreation2 绑定会在编译期丢失，首次渲染即
 *   `TypeError: Cannot read property observeComponentCreation2 of undefined`（jscrash：
 *   ManageDialogs.ets humanSheetBuilder / accessBuilder 调用点）。
 *   官方正规入口 = ComponentContent + wrapBuilder(全局 @Builder) + openCustomDialog(content, options)：
 *   - ArkUI 官方文档（wrapBuilder）：wrapBuilder 返回 WrappedBuilder，
 *     专用于「全局 @Builder 赋值/传递」；WrappedBuilder.builder 仅限 struct 内部使用，故这里整体交给
 *     ComponentContent，不在类里直接调 .builder。
 *   - ArkUI 官方文档（openCustomDialog）：
 *     `openCustomDialog<T>(dialogContent: ComponentContent<T>, options?: BaseDialogOptions)`，
 *     并给出 `new ComponentContent(uiContext, wrapBuilder(BuilderDialog), new Params(...))` 官方示例。
 *
 * 尺寸口径不变（手机 92% 宽贴底 / 平板 720 / 2in1 960，高 80%）：
 *   ComponentContent 走 customStyle=true 语义（弹窗显示区域 = 屏幕，容器圆角 0 / 背景透明，
 *   不支持 options 侧 width/height），所以尺寸与容器装饰（20 圆角 + 玻璃材质）随内容根节点
 *   （SheetFrame 包装 Column）提供；百分比尺寸相对屏幕，对齐仍走 options.alignment。
 *   标题栏吸顶 / 内容独立滚动 / 返回键与遮罩可关由 DialogFrame + autoCancel 承接。
 */
import { ComponentContent, promptAction } from '@kit.ArkUI';
import { t } from '../../services/I18n';
import { AtConnection } from '../../services/ConnectionStore';
import { TeamAdmin, TeamInfo, HumanInfo, WorkerInfo } from '../../services/team/teamTypes';
import { ModelUnionState } from '../../services/ModelUnion';
import { HfQuota, HfError } from '../../services/AtHumanFilesModels';
import { hfGetQuota, hfSetQuota } from '../../services/AtHumanFiles';
import { hfQuotaBytesOf, hfQuotaFilesOf } from '../humanfiles/HumanFilesLogic';
import { SheetGate } from '../SheetGate';
import { SheetDiag } from '../SheetDiag';
import { TeamFormSheet } from '../team/TeamFormSheet';
import { TeamHumanSheet } from '../team/TeamHumanSheet';
import { TeamWorkerSheet } from '../team/TeamWorkerSheet';
import { HumanFilesQuotaDialog } from '../humanfiles/HumanFilesQuotaDialog';
import { ManageHumanAccessDialog } from './ManageHumanAccessDialog';
import { ManageHumanDeleteDialog } from './ManageHumanDeleteDialog';
import { ManageHumanPasswordDialog } from './ManageHumanPasswordDialog';
import { ManageModelAccessDialog } from './ManageModelAccessDialog';
import { ManageWsAccessDialog } from './ManageWsAccessDialog';
import { ManageMillforgeDialog } from './ManageMillforgeDialog';
import { ManageManagerConfigDialog } from './ManageManagerConfigDialog';
import { ManageWorkerConfigDialog } from './ManageConfigDialogs';
import { StandaloneWorkerModels } from './StandaloneWorkerModels';
import { manageDialogBaseOptions, manageDialogWidth } from './ManageLayout';

// ── 状态袋（ComponentContent 的 args：捕获打开时的快照） ──────────

// 所有配置面共用的外框口径：宽随形态（92% / 720 / 960）、高窗口 80%
class SheetFrame {
  width: Length = '92%';
  height: Length = '80%';
  close: () => void = (): void => {};
}

class TeamSheetBag extends SheetFrame {
  mode: string = 'create';
  team: TeamInfo | null = null;
  conn: AtConnection | null = null;
  workers: WorkerInfo[] = [];
  humans: HumanInfo[] = [];
  modelUnion: ModelUnionState = new ModelUnionState();
  saved: () => void = (): void => {};
}

class HumanSheetBag extends SheetFrame {
  conn: AtConnection | null = null;
  saved: () => void = (): void => {};
}

class WorkerSheetBag extends SheetFrame {
  conn: AtConnection | null = null;
  saved: () => void = (): void => {};
}

class AccessBag extends SheetFrame {
  conn: AtConnection | null = null;
  human: HumanInfo | null = null;
  saved: () => void = (): void => {};
}

// 删除人员（危险区二次确认）：conn + 目标名；deleted = 删除成功后的宿主回调
// （清除选中 + 刷新管理面），弹窗自身负责关框
class HumanDeleteBag extends SheetFrame {
  conn: AtConnection | null = null;
  name: string = '';
  deleted: () => void = (): void => {};
}

// 重置人员密码：conn + 目标名；成功弹窗自关（toast 由弹窗发）
class HumanPwdBag extends SheetFrame {
  conn: AtConnection | null = null;
  name: string = '';
}

// export 供 TeamAccessPage 页内自持 opener 复用同一内容根节点
export class ModelAccessBag extends SheetFrame {
  conn: AtConnection | null = null;
  name: string = '';
  displayName: string = '';
  isL1: boolean = false;
  // 在服 Worker 已用模型（模型候选「在用」层；弹窗内自载模型并集用）
  workers: WorkerInfo[] = [];
  // 宿主页模型并集快照（宿主未自载时为空 → 弹窗内 loadModelUnion 补载）
  modelUnion: ModelUnionState = new ModelUnionState();
  saved: () => void = (): void => {};
}

// 工作区访问（#1502）：conn + 目标人员 + L1 门；保存弹窗自关 + 刷新宿主
class WsAccessBag extends SheetFrame {
  conn: AtConnection | null = null;
  human: HumanInfo | null = null;
  isL1: boolean = false;
  saved: () => void = (): void => {};
}

// 工作区容量（配额）：结构化表单（容量 + 单位 + 文件数），对齐插件共享
// QuotaEditDialog（文件面/人员面同一份）；save/clear = openQuota 注入的
// 闭包（成功 toast + 刷新宿主 + 返回 true 弹窗自关；错误 rethrow 由弹窗
// hfErrorText 提示，保持打开）
class QuotaBag extends SheetFrame {
  quota: HfQuota | null = null;
  canSet: boolean = true;
  save: (capacityText: string, unit: string, filesText: string) => Promise<boolean> =
    async (_c: string, _u: string, _f: string): Promise<boolean> => true;
  clear: () => Promise<boolean> = async (): Promise<boolean> => true;
}

// Manager 配置编辑（单弹窗 5 页签；kind = 打开时定位的页签）
class ManagerCfgBag extends SheetFrame {
  conn: AtConnection | null = null;
  managerName: string = '';
  kind: string = 'soul';
  saved: () => void = (): void => {};
}

class MillforgeBag extends SheetFrame {
  conn: AtConnection | null = null;
  teams: TeamInfo[] = [];
  initialTeam: string = '';
  stack: NavPathStack | null = null;
}

class WorkerCfgBag extends SheetFrame {
  conn: AtConnection | null = null;
  workerName: string = '';
  model: string = '';
  provider: string = '';
  subagentModel: string = '';
  runtime: string = '';
  l1: boolean = false;
  saved: () => void = (): void => {};
}

// 未分组 Worker 模型批量弹窗（逐行保存 → saved 只刷新不关，区别于单表单弹窗）
class StandaloneBag extends SheetFrame {
  conn: AtConnection | null = null;
  workers: WorkerInfo[] = [];
  modelUnion: ModelUnionState = new ModelUnionState();
  saved: () => void = (): void => {};
}

// 内容根节点：尺寸/圆角/玻璃材质由这里提供（BaseDialogOptions 无这些字段），
// 内部各表单仍走 DialogFrame（标题吸顶、内容滚动、底部按钮固定）。
@Builder
function teamSheetBuilder(bag: TeamSheetBag) {
  Column() {
    TeamFormSheet({
      mode: bag.mode,
      team: bag.team,
      conn: bag.conn,
      workers: bag.workers,
      humans: bag.humans,
      modelUnion: bag.modelUnion,
      onClose: (): void => {
        bag.close();
      },
      onSaved: (): void => {
        bag.saved();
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
function humanSheetBuilder(bag: HumanSheetBag) {
  Column() {
    TeamHumanSheet({
      conn: bag.conn,
      onClose: (): void => {
        bag.close();
      },
      onSaved: (): void => {
        bag.saved();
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
function workerSheetBuilder(bag: WorkerSheetBag) {
  Column() {
    TeamWorkerSheet({
      conn: bag.conn,
      onClose: (): void => {
        bag.close();
      },
      onSaved: (): void => {
        bag.saved();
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
function accessBuilder(bag: AccessBag) {
  Column() {
    ManageHumanAccessDialog({
      conn: bag.conn,
      human: bag.human,
      onClose: (): void => {
        bag.close();
      },
      onSaved: (): void => {
        bag.saved();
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
function humanDeleteBuilder(bag: HumanDeleteBag) {
  Column() {
    ManageHumanDeleteDialog({
      conn: bag.conn,
      name: bag.name,
      onClose: (): void => {
        bag.close();
      },
      onDeleted: (): void => {
        bag.deleted();
      }
    })
  }
  .width(bag.width)
  .height(bag.height)
  .borderRadius(20)
  .clip(true)
  .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
}

// 重置密码：成功/老控制器降级都由弹窗自己关框
@Builder
function humanPwdBuilder(bag: HumanPwdBag) {
  Column() {
    ManageHumanPasswordDialog({
      conn: bag.conn,
      name: bag.name,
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
export function modelAccessBuilder(bag: ModelAccessBag) {
  Column() {
    ManageModelAccessDialog({
      conn: bag.conn,
      name: bag.name,
      displayName: bag.displayName,
      isL1: bag.isL1,
      workers: bag.workers,
      modelUnion: bag.modelUnion,
      onClose: (): void => {
        bag.close();
      },
      onSaved: (): void => {
        bag.saved();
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
function wsAccessBuilder(bag: WsAccessBag) {
  Column() {
    ManageWsAccessDialog({
      conn: bag.conn,
      human: bag.human,
      isL1: bag.isL1,
      onClose: (): void => {
        bag.close();
      },
      onSaved: (): void => {
        bag.saved();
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
function quotaBuilder(bag: QuotaBag) {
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
function managerCfgBuilder(bag: ManagerCfgBag) {
  Column() {
    ManageManagerConfigDialog({
      conn: bag.conn,
      managerName: bag.managerName,
      initialKind: bag.kind,
      onClose: (): void => {
        bag.close();
      },
      onSaved: (): void => {
        bag.saved();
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
function millforgeBuilder(bag: MillforgeBag) {
  Column() {
    ManageMillforgeDialog({
      conn: bag.conn,
      teams: bag.teams,
      initialTeam: bag.initialTeam,
      stack: bag.stack,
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
function workerCfgBuilder(bag: WorkerCfgBag) {
  Column() {
    ManageWorkerConfigDialog({
      conn: bag.conn,
      workerName: bag.workerName,
      model: bag.model,
      provider: bag.provider,
      subagentModel: bag.subagentModel,
      runtime: bag.runtime,
      l1: bag.l1,
      onClose: (): void => {
        bag.close();
      },
      onSaved: (): void => {
        bag.saved();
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
function standaloneBuilder(bag: StandaloneBag) {
  Column() {
    StandaloneWorkerModels({
      conn: bag.conn,
      workers: bag.workers,
      modelUnion: bag.modelUnion,
      onClose: (): void => {
        bag.close();
      },
      onSaved: (): void => {
        bag.saved();
      }
    })
  }
  .width(bag.width)
  .height(bag.height)
  .borderRadius(20)
  .clip(true)
  .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK)
}

// ── 调度器 ───────────────────────────────────────────────────

export class ManageDialogOps {
  private uiOf: () => UIContext;
  private connOf: () => AtConnection | null;
  private pageWOf: () => number;
  private adminOf: () => TeamAdmin | null;
  private modelOf: () => ModelUnionState;
  private stackOf: () => NavPathStack | null;
  private hasTokenOf: () => boolean;
  private onSaved: () => void;
  private onToast: (msg: string) => void;

  // 关闭动作闭包（ComponentContent 泛型因弹窗而异，统一用闭包持有，避免异型字段）
  private closer: (() => void) | null = null;
  // 当前弹窗序号：用户从遮罩/返回键关掉时 onDidDisappear 只清理本次弹窗的 closer
  private seq: number = 0;

  private gateTeam: SheetGate = new SheetGate('manage.team');
  private gateHuman: SheetGate = new SheetGate('manage.human');
  private gateWorker: SheetGate = new SheetGate('manage.worker');
  private gateAccess: SheetGate = new SheetGate('manage.access');
  private gateHumanDelete: SheetGate = new SheetGate('manage.humandelete');
  private gateHumanPwd: SheetGate = new SheetGate('manage.humanpwd');
  private gateModelAccess: SheetGate = new SheetGate('manage.modelaccess');
  private gateWsAccess: SheetGate = new SheetGate('manage.wsaccess');
  private gateQuota: SheetGate = new SheetGate('manage.quota');
  private gateMillforge: SheetGate = new SheetGate('manage.millforge');
  private gateWorkerCfg: SheetGate = new SheetGate('manage.workercfg');
  private gateManagerCfg: SheetGate = new SheetGate('manage.managercfg');
  private gateStandalone: SheetGate = new SheetGate('manage.standalone');

  constructor(uiOf: () => UIContext, connOf: () => AtConnection | null, pageWOf: () => number,
    adminOf: () => TeamAdmin | null, modelOf: () => ModelUnionState,
    stackOf: () => NavPathStack | null, hasTokenOf: () => boolean,
    onSaved: () => void, onToast: (msg: string) => void) {
    this.uiOf = uiOf;
    this.connOf = connOf;
    this.pageWOf = pageWOf;
    this.adminOf = adminOf;
    this.modelOf = modelOf;
    this.stackOf = stackOf;
    this.hasTokenOf = hasTokenOf;
    this.onSaved = onSaved;
    this.onToast = onToast;
  }

  // 打开一张 ComponentContent 弹窗：先收掉上一张（同一时刻只保留一张配置面）
  private openNode<T extends Object>(gate: SheetGate, node: ComponentContent<T>): void {
    this.seq++;
    const token: number = this.seq;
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
    const opts: promptAction.BaseDialogOptions = manageDialogBaseOptions(gate, this.pageWOf());
    opts.onDidDisappear = (): void => {
      SheetDiag.log('dlg-disappeared', gate.label);
      if (this.seq === token) {
        this.closer = null;
      }
      release();
    };
    this.closer = (): void => {
      void this.uiOf().getPromptAction().closeCustomDialog(node).then((): void => {
        release();
      }).catch((e: Error): void => {
        SheetDiag.log('dlg-close:' + e.message, gate.label);
        release();
      });
    };
    void this.uiOf().getPromptAction().openCustomDialog(node, opts).then((): void => {
      SheetDiag.log('dlg-opened', gate.label);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, gate.label);
      if (this.seq === token) {
        this.closer = null;
      }
      release();
    });
  }

  private close(): void {
    const c: (() => void) | null = this.closer;
    this.closer = null;
    if (c !== null) {
      c();
    }
  }

  private saved(): void {
    this.close();
    this.onSaved();
  }

  // 弹窗宽度按当前页面形态取（92% / 720 / 960）
  private frameWidth(): Length {
    return manageDialogWidth(this.pageWOf());
  }

  openTeamCreate(): void {
    const bag: TeamSheetBag = new TeamSheetBag();
    bag.width = this.frameWidth();
    bag.mode = 'create';
    bag.team = null;
    bag.conn = this.connOf();
    const a: TeamAdmin | null = this.adminOf();
    bag.workers = a === null ? [] : a.workers;
    bag.humans = a === null ? [] : a.humans;
    bag.modelUnion = this.modelOf();
    bag.close = (): void => { this.close(); };
    bag.saved = (): void => { this.saved(); };
    this.openNode(this.gateTeam, new ComponentContent(this.uiOf(), wrapBuilder(teamSheetBuilder), bag));
  }

  openTeamSettings(team: TeamInfo): void {
    const bag: TeamSheetBag = new TeamSheetBag();
    bag.width = this.frameWidth();
    bag.mode = 'config';
    bag.team = team;
    bag.conn = this.connOf();
    const a: TeamAdmin | null = this.adminOf();
    bag.workers = a === null ? [] : a.workers;
    bag.humans = a === null ? [] : a.humans;
    bag.modelUnion = this.modelOf();
    bag.close = (): void => { this.close(); };
    bag.saved = (): void => { this.saved(); };
    this.openNode(this.gateTeam, new ComponentContent(this.uiOf(), wrapBuilder(teamSheetBuilder), bag));
  }

  openHumanCreate(): void {
    const bag: HumanSheetBag = new HumanSheetBag();
    bag.width = this.frameWidth();
    bag.conn = this.connOf();
    bag.close = (): void => { this.close(); };
    bag.saved = (): void => { this.saved(); };
    this.openNode(this.gateHuman, new ComponentContent(this.uiOf(), wrapBuilder(humanSheetBuilder), bag));
  }

  openWorkerCreate(): void {
    const bag: WorkerSheetBag = new WorkerSheetBag();
    bag.width = this.frameWidth();
    bag.conn = this.connOf();
    bag.close = (): void => { this.close(); };
    bag.saved = (): void => { this.saved(); };
    this.openNode(this.gateWorker, new ComponentContent(this.uiOf(), wrapBuilder(workerSheetBuilder), bag));
  }

  openAccess(human: HumanInfo): void {
    const bag: AccessBag = new AccessBag();
    bag.width = this.frameWidth();
    bag.conn = this.connOf();
    bag.human = human;
    bag.close = (): void => { this.close(); };
    bag.saved = (): void => { this.onSaved(); };
    this.openNode(this.gateAccess, new ComponentContent(this.uiOf(), wrapBuilder(accessBuilder), bag));
  }

  // Manager 配置编辑（5 页签单弹窗；kind = 打开时定位的页签，
  // 'soul'|'agents'|'skills'|'mcp'|'env'）。保存成功弹窗自关 + 刷新宿主
  // （同 openAccess 口径：saved 只刷新、关框由弹窗 onClose 触发）。
  openManagerConfig(managerName: string, kind: string): void {
    const bag: ManagerCfgBag = new ManagerCfgBag();
    bag.width = this.frameWidth();
    bag.conn = this.connOf();
    bag.managerName = managerName;
    bag.kind = kind;
    bag.close = (): void => { this.close(); };
    bag.saved = (): void => { this.onSaved(); };
    this.openNode(this.gateManagerCfg,
      new ComponentContent(this.uiOf(), wrapBuilder(managerCfgBuilder), bag));
  }

  // 删除人员（危险区二次确认）。门控（非 L1 置灰不打开）在调用侧；
  // onDeleted 由宿主传入：删除成功后清除选中 + 刷新管理面（本方法不关框，
  // 关框由弹窗 onDeleted 之后触发；onSaved 语义 = 关框 + 刷新）。
  openHumanDelete(human: HumanInfo, onDeleted: () => void): void {
    const bag: HumanDeleteBag = new HumanDeleteBag();
    bag.width = this.frameWidth();
    bag.conn = this.connOf();
    bag.name = human.name;
    bag.close = (): void => { this.close(); };
    bag.deleted = (): void => {
      onDeleted();
      this.onSaved();
    };
    this.openNode(this.gateHumanDelete,
      new ComponentContent(this.uiOf(), wrapBuilder(humanDeleteBuilder), bag));
  }

  // 重置人员密码（端点/校验/降级见 ManageHumanPasswordDialog 头注释）。
  // 门控在调用侧（行内入口仅 L1 + passwordResetAvailable 时渲染）；这里再做一次
  // fail-closed 兜底：非 L1 身份不打开（默认 = 旧 hasToken 口径，身份未知不变化）。
  openResetPassword(human: HumanInfo): void {
    if (!this.hasTokenOf()) {
      return;
    }
    const bag: HumanPwdBag = new HumanPwdBag();
    bag.width = this.frameWidth();
    bag.conn = this.connOf();
    bag.name = human.name;
    bag.close = (): void => { this.close(); };
    this.openNode(this.gateHumanPwd,
      new ComponentContent(this.uiOf(), wrapBuilder(humanPwdBuilder), bag));
  }

  openModelAccess(human: HumanInfo): void {
    const bag: ModelAccessBag = new ModelAccessBag();
    bag.width = this.frameWidth();
    bag.conn = this.connOf();
    bag.name = human.name;
    bag.displayName = human.displayName;
    bag.isL1 = this.hasTokenOf();
    const a: TeamAdmin | null = this.adminOf();
    bag.workers = a === null ? [] : a.workers;
    bag.modelUnion = this.modelOf();
    bag.close = (): void => { this.close(); };
    bag.saved = (): void => { this.onSaved(); };
    this.openNode(this.gateModelAccess,
      new ComponentContent(this.uiOf(), wrapBuilder(modelAccessBuilder), bag));
  }

  // 工作区访问（#1502）：打开 grants/restrictions 编辑器。仅 L1 可保存（弹窗内门控）；
  // 保存成功弹窗自关 + 刷新宿主（同 openModelAccess 口径）。
  openWsAccess(human: HumanInfo): void {
    const bag: WsAccessBag = new WsAccessBag();
    bag.width = this.frameWidth();
    bag.conn = this.connOf();
    bag.human = human;
    bag.isL1 = this.hasTokenOf();
    bag.close = (): void => { this.close(); };
    bag.saved = (): void => { this.onSaved(); };
    this.openNode(this.gateWsAccess,
      new ComponentContent(this.uiOf(), wrapBuilder(wsAccessBuilder), bag));
  }

  async openQuota(human: HumanInfo): Promise<void> {
    const c: AtConnection | null = this.connOf();
    if (c === null) {
      this.onToast(t($r('app.string.at_manage_no_conn')));
      return;
    }
    const bag: QuotaBag = new QuotaBag();
    bag.width = this.frameWidth();
    bag.canSet = this.hasTokenOf();
    bag.close = (): void => { this.close(); };
    try {
      bag.quota = await hfGetQuota(c, human.name);
    } catch (e) {
      this.onToast(t($r('app.string.at_manage_load_fail')));
    }
    // 插件 QuotaEditDialog save 1:1：校验（镜像 quotaFormValid）→ setQuota({bytes, files})
    // 双维 → 成功 message.success「已保存」+ onSaved + 关闭；错 → hfErrorText（弹窗侧映射）
    bag.save = async (capacityText: string, unit: string, filesText: string): Promise<boolean> => {
      const conn: AtConnection | null = this.connOf();
      if (conn === null) {
        return false;
      }
      const bytes: number = hfQuotaBytesOf(capacityText, unit);
      const files: number = hfQuotaFilesOf(filesText);
      const hasBytes: boolean = capacityText.trim().length > 0;
      const hasFiles: boolean = filesText.trim().length > 0;
      if ((hasBytes && isNaN(bytes)) || (hasFiles && isNaN(files))) {
        throw new HfError(0, t($r('app.string.at_files_quota_invalid')), '');
      }
      // 数据层（hfSetQuota）在 quotaBytes=null 时只发容量字段，文件数会被丢弃 →
      // 单独设置文件数无落点，明确提示而不是静默无效（与文件区同款口径）。
      if (!hasBytes && hasFiles) {
        throw new HfError(0, t($r('app.string.at_files_quota_files_only')), '');
      }
      await hfSetQuota(conn, human.name, hasBytes ? bytes : null, hasFiles ? files : null);
      this.onToast(t($r('app.string.common_saved')));
      this.onSaved();
      return true;
    };
    // 插件 QuotaEditDialog clear 1:1：setQuota(name, null)（quotaBytes=null = 无限制）
    // → 成功「已保存」+ onSaved + 关闭；错 → hfErrorText
    bag.clear = async (): Promise<boolean> => {
      const conn: AtConnection | null = this.connOf();
      if (conn === null) {
        return false;
      }
      await hfSetQuota(conn, human.name, null, null);
      this.onToast(t($r('app.string.common_saved')));
      this.onSaved();
      return true;
    };
    this.openNode(this.gateQuota, new ComponentContent(this.uiOf(), wrapBuilder(quotaBuilder), bag));
  }

  openMillforge(teamKey: string): void {
    const bag: MillforgeBag = new MillforgeBag();
    bag.width = this.frameWidth();
    bag.conn = this.connOf();
    const a: TeamAdmin | null = this.adminOf();
    bag.teams = a === null ? [] : a.teams;
    bag.initialTeam = teamKey;
    bag.stack = this.stackOf();
    bag.close = (): void => { this.close(); };
    this.openNode(this.gateMillforge, new ComponentContent(this.uiOf(), wrapBuilder(millforgeBuilder), bag));
  }

  openWorkerConfig(worker: WorkerInfo): void {
    const bag: WorkerCfgBag = new WorkerCfgBag();
    bag.width = this.frameWidth();
    bag.conn = this.connOf();
    bag.workerName = worker.name;
    bag.model = worker.model;
    bag.provider = worker.modelProvider;
    bag.subagentModel = worker.subagentModel;
    bag.runtime = worker.runtime;
    bag.l1 = this.hasTokenOf();
    bag.close = (): void => { this.close(); };
    bag.saved = (): void => { this.onSaved(); };
    this.openNode(this.gateWorkerCfg, new ComponentContent(this.uiOf(), wrapBuilder(workerCfgBuilder), bag));
  }

  // 未分组 Worker 模型批量设置（TeamListPage 未分组内联详情入口；
  // 插件 TeamSettingsPane StandaloneEntry 同款）。逐行保存 → saved 只刷新
  // 宿主 admin 数据（同 openAccess 口径），不关弹窗。
  openStandaloneWorkerModels(): void {
    const bag: StandaloneBag = new StandaloneBag();
    bag.width = this.frameWidth();
    bag.conn = this.connOf();
    const a: TeamAdmin | null = this.adminOf();
    bag.workers = a === null ? [] : a.workers;
    bag.modelUnion = this.modelOf();
    bag.close = (): void => { this.close(); };
    bag.saved = (): void => { this.onSaved(); };
    this.openNode(this.gateStandalone, new ComponentContent(this.uiOf(), wrapBuilder(standaloneBuilder), bag));
  }
}
