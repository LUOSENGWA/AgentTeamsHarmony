/*
 * 添加账号与服务器页（独立整页，路由 'accountadd'）。
 *
 * 来源：原 components/account/AccountCenter.ets 内的「添加账号」表单整段逐字搬迁
 * （文件级 ADD_SLOT_* 常量 + initialAddSlots/noneAddrMeta/fillSlotAuth/slotAuthMeta/slotUrlOf
 * + 全部 add-* @State/private + 方法 + addForm builder）——行为零重写。
 *
 * 入口：账号与服务器对话框（AccountCenter）底部「添加账号」行 = 先关对话框再推入本页；
 * 「账号与服务器」页（pages/AccountCenterPage.ets）顶部亦有「添加账号」按钮同口径推入。
 *
 * 表单语义（与对话框版逐字节一致）：
 *   - 地址填法两档：统一入口（内网入口 + 外网入口，默认）/ 分地址（高级：Controller
 *     内网/外网 + Matrix 内网/外网）+ 地址模式（自动/固定内网/固定外网）；
 *   - 地址输入带 http(s) 自动识别（失焦/提交前探测并回填，探测不到按 IP/localhost→http、
 *     域名→https 兜底并提示）；至少一个有效地址；登录失败内联诚实（固定模式不可达
 *     不静默切换）；
 *   - 默认预填当前部署的地址配置（currentAddPrefill：entryUrl/entryUrlWan +
 *     fillSlotAuth(entryAuthLan/entryAuthWan) + controller/matrix 四槽；每槽带认证
 *     元数据；stored=hasSecret：留空凭据可沿用当前连接同槽已存密文）。
 *
 * 成功路径：addAccount（登录 + 自动入库完整地址配置 + addressMode + 停在目标账号）
 * 成功 → toast + popSelfOnBack 返回上一层（页语义；原对话框版是关弹窗回首页）。
 * 取消按钮 = 直接 pop（原对话框版 closeAddForm 关表单态；页面级无「打开表单」态）。
 *
 * 配置备份域自「账号与服务器」页（pages/AccountCenterPage.ets）平移至本页（导入导出属于本页）：
 *   - conn/connReadErr/cfg 三态 + reloadConn + CONN_STORE_EVENT 监听 + formConn()
 *     （未保存时导出以 emptyConnection 兜底——可导出当前空配置）；
 *   - 完整备份密码（持久门）随 export_key.json 删除 → 只剩导入一个窗口级对话框 +
 *     编排方法（open·close×2 / afterImportApplied）+ importSheetBuilder
 *     （SheetGate 日志标签 = accountadd.*，
 *     与本页路由一致）；
 *   - 页顶 = SettingsHealthBanner（配置文件损坏态）+ SettingsReadFailCard（读失败专卡，
 *     带导入恢复入口——恢复路径跟随导入动作页）；表单之前 =
 *     SettingsImportEntry（导入入口前置——「从备份文件开始，或手动填写」替代通道；
 *     导出域归「账号与服务器」页 SettingsExportSection：导出按钮 + 落盘状态 +
 *     自持导出弹窗——每次导出单独设密码，密码不落盘）；
  *   - afterImportApplied = reloadConn(true) + applyImportedCfgToForm（把导入后配置回填
  *     本页添加表单：服务器地址双槽 / 分地址槽 / 地址模式 / 每地址鉴权 / Matrix 账号名，
  *     密码永不落盘 → 密码框恒空）+ clearAddFeedback；
  */
import { HdsNavDestination, ScrollEffectType, BlurStrategy, hdsMaterial } from '@kit.UIDesignKit';
import { ConfigurationConstant, common } from '@kit.AbilityKit';
import { emitter } from '@kit.BasicServicesKit';
import { ThemeManager, ThemeSnapshot, ThemeListener } from '../theme/ThemeManager';
import { isDarkMode, accentColor } from '../theme/Accent';
import { UiTokens } from '../theme/UiTokens';
import { areaWidthOf, wideClampW, BP_LG } from '../theme/Breakpoints';
import { popSelfOnBack, slideCoverTransition } from '../services/NavPush';
import { CONN_STORE_EVENT } from '../services/AppEvents';
import { AtConnection, emptyConnection, loadConnection } from '../services/ConnectionStore';
import { AddrAuthDraft, AtWorkbenchConfig, fetchWorkbenchConfig } from '../services/AtConfig';
import { t, tf } from '../services/I18n';
import { showToast } from '../components/PromptUtil';
import { hostContext } from '../services/HostContext';
import {
  AccountActionResult,
  StoredAccount,
  StoredAddrAuth,
  addAccount,
  currentAccountId,
  listAccounts
} from '../services/AccountStore';
import { errMsg } from '../services/ErrorText';
import {
  ACC_ERR_NO_ENTRY,
  ACC_ERR_NO_MATRIX,
  ACC_FIELD_CTRL_LAN,
  ACC_FIELD_CTRL_WAN,
  ACC_FIELD_ENTRY_LAN,
  ACC_FIELD_ENTRY_WAN,
  ACC_FIELD_MATRIX_LAN,
  ACC_FIELD_MATRIX_WAN,
  ACC_FILL_SPLIT,
  ACC_FILL_UNIFIED,
  AccountAddrAuthInput,
  AccountAddressInput,
  accountAddrProblemOf,
  accountAddrSlotProblemOf,
  emptyAccountAddrAuthInput,
  emptyAccountAddressInput
} from '../services/settings/accountAddr';
import { FormSlot, slotCopy } from '../services/settings/settingsForm';
import {
  ADDR_CHANGE_ECHO,
  ADDR_CHANGE_NONE,
  addressChangeKind
} from '../services/settings/addressFormCore';
import { AddrSlotView } from '../components/settings/AddrSlotView';
import { SheetGate, moduleDialogOptions } from '../components/SheetGate';
import { SheetDiag } from '../components/SheetDiag';
import {
  SettingsHealthBanner,
  SettingsReadFailCard
} from '../components/settings/SettingsStateViews';
import { SettingsImportEntry } from '../components/settings/SettingsImportEntry';
import { LongActionButton } from '../components/settings/LongActionButton';
import { ImportDialog } from '../components/settings/ImportDialog';
import { addrDetectHintText, slotErrTextOf } from '../services/settings/settingsText';
import { AddressDetectResult, detectAddressInput } from '../services/local/config/AddressDetect';

// 添加账号地址槽（URL + 地址鉴权同槽；与 AddrSlotView/FormSlot 对齐）：
//   0 统一入口·内网 | 1 统一入口·外网 | 2 Controller·内网 | 3 Controller·外网 | 4 Matrix·内网 | 5 Matrix·外网
const ADD_SLOT_ENTRY_LAN: number = 0;
const ADD_SLOT_ENTRY_WAN: number = 1;
const ADD_SLOT_CTRL_LAN: number = 2;
const ADD_SLOT_CTRL_WAN: number = 3;
const ADD_SLOT_MATRIX_LAN: number = 4;
const ADD_SLOT_MATRIX_WAN: number = 5;

function initialAddSlots(): FormSlot[] {
  const out: FormSlot[] = [];
  for (let i = 0; i < 6; i++) {
    out.push(new FormSlot());
  }
  return out;
}

function noneAddrMeta(): StoredAddrAuth {
  const a: StoredAddrAuth = { type: 'none', username: '', hasSecret: false };
  return a;
}

// 账号档案的每地址认证元数据 → 表单槽预填（stored=hasSecret：留空凭据沿用当前连接同槽已存密文）
function fillSlotAuth(slot: FormSlot, meta: StoredAddrAuth | null): void {
  const m: StoredAddrAuth = meta !== null ? meta : noneAddrMeta();
  const type: string = (m.type === 'basic' || m.type === 'bearer') ? m.type : 'none';
  slot.type = type;
  slot.user = type === 'basic' ? m.username : '';
  slot.stored = type !== 'none' && m.hasSecret;
  slot.storedUser = slot.stored ? m.username : '';
  slot.secret = '';
}

function slotAuthMeta(list: StoredAddrAuth[], i: number): StoredAddrAuth | null {
  return i < list.length ? list[i] : null;
}

function slotUrlOf(list: string[], i: number): string {
  return i < list.length ? list[i] : '';
}

// 配置地址鉴权草稿（AddrAuthDraft，services/AtConfig）→ 添加表单槽回填。
// 铁律 1：secret 恒 ''（掩码值不进输入框）；stored/storedUser 只记录「同槽已有已存密文」
//（用户留空凭据可沿用已存——与 settingsForm.entryAuthSlotOf 同口径）。
function fillAddSlotAuthDraft(slot: FormSlot, d: AddrAuthDraft): void {
  slot.type = d.type;
  slot.user = d.username;
  slot.stored = d.stored;
  slot.storedUser = d.stored ? d.username : '';
  slot.secret = '';
}

@Builder
export function AccountAddPageBuilder(_name: string, param: Object) {
  AccountAddPage({ params: param })
}

@Component
export struct AccountAddPage {
  params: Object = new Object();
  @State theme: ThemeSnapshot = ThemeManager.get().snapshot();
  @State isDark: boolean = false;
  // 运行时深浅色写入在 EntryAbility.onConfigurationUpdate（struct 层同名方法不在 ArkUI
  // 生命周期内，死代码）；@Watch 初始订阅不触发，冷启动首帧靠 aboutToAppear 的赋值。
  @StorageLink('atColorMode') @Watch('onColorModeChanged')
  private appColorMode: number = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  private stack: NavPathStack | null = null;
  @State pageX: string = '0%';
  @State pageW: number = 0;

  // ── 添加账号表单（自 components/account/AccountCenter.ets 逐字搬迁）──────────
  // 地址填法（默认统一入口：内网入口 + 外网入口；可切分地址高级：Controller/Matrix 四槽）
  @State addFillMode: string = ACC_FILL_UNIFIED;
  // 地址模式（auto | lan | wan）——登录与后续请求都按此模式选路
  @State addMode: string = 'auto';
  // 6 个地址槽（URL + 地址鉴权）；整表重建换引用（FormSlot 类字段不可靠观察）
  @State addSlots: FormSlot[] = initialAddSlots();
  // http(s) 自动识别提示（探测回填/兜底提示；空 = 不渲染；addDetectSlot = 挂哪个槽）
  @State addAddrHint: string = '';
  @State addDetectSlot: number = -1;
  @State addUser: string = '';
  @State addPass: string = '';
  @State addErr: string = '';
  // 点过「登录/添加」后才展示槽内行内错误（与设置页 validateShown 同口径）
  @State addValidateShown: boolean = false;
  @State addBusy: boolean = false;
// 识别回填的「应用检测结果」守卫——记下刚回填的 URL；TextInput onChange 的回显
  // （等值/等于该值）不清提示、不清 stored，用户手输改值才清提示并清旧错。
  private detectAppliedValue: string = '';
  // 预填数据源（当前账号档案；页面进入时一次性加载，不随 CONN_STORE_EVENT 重读——
  // 添加页是短生命周期表单，保存成功后即 pop）
  private accounts: StoredAccount[] = [];
  private currentId: string = '';
  // ── 连接/配置三态 + 配置备份域壳宿主态（导入导出属于本页；
  //    自「账号与服务器」页（pages/AccountCenterPage.ets）平移）──
  // 三态连接（三态之一：磁盘有值但读失败 ≠ 从未保存）——读失败给页顶专卡（带导入恢复
  // 入口），不得谎报「未配置」
  @State conn: AtConnection | null = null;
  @State connReadErr: string = '';
  // 配置（备份分区落盘状态行 / 损坏态横幅 / 导入回填源）
  @State cfg: AtWorkbenchConfig | null = null;
  // 完整备份密码（持久门）已删除（export_key.json 不再存在）——导出改为每次导出
  // 单独设密码（SettingsExportSection 在「账号与服务器」页自持），本页不再持门状态镜像。
  // 导入为窗口级对话框（节点绑定的半模态在 NavDestination 子树内会被框架立即关闭）：
  // 这里 gate 实例保留仅取日志标签；对话框 id：openCustomDialog 返回、closeCustomDialog 用；-1 = 未打开
  private importGate: SheetGate = new SheetGate('accountadd.import');
  private importDialogId: number = -1;
  // 外部配置变更（切换账号 / 断开 / 导入整盘替换等，CONN_STORE_EVENT）→ 重读连接 + 配置
  //（不覆盖本页表单输入；表单回填只走 afterImportApplied 显式动作）
  private storeListener: Callback<emitter.EventData> = (): void => {
    this.reloadConn(true);
  };
  private themeListener: ThemeListener | null = null;

  private onPageArea = (_old: Area, now: Area): void => {
    this.pageW = areaWidthOf(now, this.pageW);
  };

  private onColorModeChanged(): void {
    this.isDark = this.appColorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
  }

  aboutToAppear(): void {
    const rec: Record<string, Object> = this.params as Record<string, Object>;
    const st: Object | undefined = rec['stack'];
    this.stack = (st === undefined || st === null) ? null : st as NavPathStack;
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    this.isDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    ThemeManager.get().load(ctx).then((): void => {
      this.theme = ThemeManager.get().snapshot();
    });
    this.themeListener = (snap: ThemeSnapshot): void => {
      this.theme = snap;
      this.isDark = isDarkMode(ctx);
    };
    ThemeManager.get().subscribe(this.themeListener);
    void this.initPrefill();
    // 连接/配置三态（备份域迁至本页；读失败专卡的导入恢复
    // 入口在本页）
    emitter.on(CONN_STORE_EVENT, this.storeListener);
    void this.reloadConn(false);
  }

  aboutToDisappear(): void {
    // 析构清理——页面 pop / 组件销毁时主动关闭仍开着的导入对话框
    //（官方 aboutToDisappear 口径：closeImportDialog 同步、仅改普通字段 importDialogId）
    this.closeImportDialog();
    emitter.off(CONN_STORE_EVENT, this.storeListener);
    if (this.themeListener !== null) {
      ThemeManager.get().unsubscribe(this.themeListener);
      this.themeListener = null;
    }
  }

  private toast(msg: string): void {
    showToast(this.getUIContext(), msg);
  }

  private anyBusy(): boolean {
    return this.addBusy;
  }

  // 当前账号档案 → 添加表单预填（统一入口取内/外网双槽；分地址槽同源预填；每槽带认证元数据；
  // 默认统一入口）。stored=hasSecret：留空凭据可沿用当前连接同槽已存密文（仅同 URL 生效）。
  private currentAddPrefill(): FormSlot[] {
    const out: FormSlot[] = initialAddSlots();
    const currentId: string = this.currentId;
    for (const acc of this.accounts) {
      if (acc.scopeId !== currentId) {
        continue;
      }
      out[ADD_SLOT_ENTRY_LAN].url = acc.entryUrl;
      fillSlotAuth(out[ADD_SLOT_ENTRY_LAN], acc.entryAuthLan);
      out[ADD_SLOT_ENTRY_WAN].url = acc.entryUrlWan;
      fillSlotAuth(out[ADD_SLOT_ENTRY_WAN], acc.entryAuthWan);
      out[ADD_SLOT_CTRL_LAN].url = slotUrlOf(acc.controllerUrls, 0);
      fillSlotAuth(out[ADD_SLOT_CTRL_LAN], slotAuthMeta(acc.controllerAuth, 0));
      out[ADD_SLOT_CTRL_WAN].url = slotUrlOf(acc.controllerUrls, 1);
      fillSlotAuth(out[ADD_SLOT_CTRL_WAN], slotAuthMeta(acc.controllerAuth, 1));
      out[ADD_SLOT_MATRIX_LAN].url = slotUrlOf(acc.matrixUrls, 0);
      fillSlotAuth(out[ADD_SLOT_MATRIX_LAN], slotAuthMeta(acc.matrixAuth, 0));
      out[ADD_SLOT_MATRIX_WAN].url = slotUrlOf(acc.matrixUrls, 1);
      fillSlotAuth(out[ADD_SLOT_MATRIX_WAN], slotAuthMeta(acc.matrixAuth, 1));
      break;
    }
    return out;
  }

  private currentAddMode(): string {
    const currentId: string = this.currentId;
    for (const acc of this.accounts) {
      if (acc.scopeId === currentId) {
        return acc.addressMode;
      }
    }
    return 'auto';
  }

  // 页面进入：读账号列表 + 当前账号 → 预填表单（失败降级空表单，仍可添加）
  private async initPrefill(): Promise<void> {
    try {
      this.accounts = await listAccounts();
      this.currentId = await currentAccountId();
      this.addSlots = this.currentAddPrefill();
      this.addMode = this.currentAddMode();
    } catch (e) {
      // 静默降级：空表单仍可手动填写添加
    }
  }

  // 当前表单 → 地址配置入参（与 @State 单源；校验/识别/提交都从它取；含每槽鉴权入参）
  private addAddrInput(): AccountAddressInput {
    const out: AccountAddressInput = emptyAccountAddressInput();
    out.fillMode = this.addFillMode;
    out.addressMode = this.addMode;
    out.entryUrlLan = this.addSlots[ADD_SLOT_ENTRY_LAN].url;
    out.entryUrlWan = this.addSlots[ADD_SLOT_ENTRY_WAN].url;
    out.controllerLan = this.addSlots[ADD_SLOT_CTRL_LAN].url;
    out.controllerWan = this.addSlots[ADD_SLOT_CTRL_WAN].url;
    out.matrixLan = this.addSlots[ADD_SLOT_MATRIX_LAN].url;
    out.matrixWan = this.addSlots[ADD_SLOT_MATRIX_WAN].url;
    out.entryAuthLan = this.authInputOf(this.addSlots[ADD_SLOT_ENTRY_LAN]);
    out.entryAuthWan = this.authInputOf(this.addSlots[ADD_SLOT_ENTRY_WAN]);
    out.controllerAuthLan = this.authInputOf(this.addSlots[ADD_SLOT_CTRL_LAN]);
    out.controllerAuthWan = this.authInputOf(this.addSlots[ADD_SLOT_CTRL_WAN]);
    out.matrixAuthLan = this.authInputOf(this.addSlots[ADD_SLOT_MATRIX_LAN]);
    out.matrixAuthWan = this.authInputOf(this.addSlots[ADD_SLOT_MATRIX_WAN]);
    return out;
  }

  private authInputOf(slot: FormSlot): AccountAddrAuthInput {
    const out: AccountAddrAuthInput = emptyAccountAddrAuthInput();
    out.type = slot.type;
    out.username = slot.user;
    out.secret = slot.secret;
    out.stored = slot.stored;
    out.storedUser = slot.storedUser;
    return out;
  }

  // 整表重建换引用（FormSlot 类字段不可靠观察；与设置页 setSlotAt 同法）
  private setAddSlotAt(index: number, mut: (s: FormSlot) => void): void {
    const next: FormSlot[] = [];
    for (let i = 0; i < this.addSlots.length; i++) {
      const copy: FormSlot = slotCopy(this.addSlots[i]);
      if (i === index) {
        mut(copy);
      }
      next.push(copy);
    }
    this.addSlots = next;
  }

  private addSlotIndex(field: string): number {
    if (field === ACC_FIELD_ENTRY_LAN) {
      return ADD_SLOT_ENTRY_LAN;
    }
    if (field === ACC_FIELD_ENTRY_WAN) {
      return ADD_SLOT_ENTRY_WAN;
    }
    if (field === ACC_FIELD_CTRL_LAN) {
      return ADD_SLOT_CTRL_LAN;
    }
    if (field === ACC_FIELD_CTRL_WAN) {
      return ADD_SLOT_CTRL_WAN;
    }
    if (field === ACC_FIELD_MATRIX_LAN) {
      return ADD_SLOT_MATRIX_LAN;
    }
    return ADD_SLOT_MATRIX_WAN;
  }

  private addFieldOfSlot(idx: number): string {
    if (idx === ADD_SLOT_ENTRY_LAN) {
      return ACC_FIELD_ENTRY_LAN;
    }
    if (idx === ADD_SLOT_ENTRY_WAN) {
      return ACC_FIELD_ENTRY_WAN;
    }
    if (idx === ADD_SLOT_CTRL_LAN) {
      return ACC_FIELD_CTRL_LAN;
    }
    if (idx === ADD_SLOT_CTRL_WAN) {
      return ACC_FIELD_CTRL_WAN;
    }
    if (idx === ADD_SLOT_MATRIX_LAN) {
      return ACC_FIELD_MATRIX_LAN;
    }
    return ACC_FIELD_MATRIX_WAN;
  }

  private addFieldValue(field: string): string {
    const idx: number = this.addSlotIndex(field);
    return this.addSlots[idx].url;
  }

  private setAddFieldValue(field: string, value: string): void {
    const idx: number = this.addSlotIndex(field);
    this.setAddSlotAt(idx, (s: FormSlot): void => {
      s.url = value;
    });
  }

  private addFieldLabel(field: string): string {
    if (field === ACC_FIELD_ENTRY_LAN) {
      return t($r('app.string.at_settings_entry_lan'));
    }
    if (field === ACC_FIELD_ENTRY_WAN) {
      return t($r('app.string.at_settings_entry_wan'));
    }
    if (field === ACC_FIELD_CTRL_LAN) {
      return `${t($r('app.string.at_accounts_split_controller'))}·${t($r('app.string.at_settings_lan'))}`;
    }
    if (field === ACC_FIELD_CTRL_WAN) {
      return `${t($r('app.string.at_accounts_split_controller'))}·${t($r('app.string.at_settings_wan'))}`;
    }
    if (field === ACC_FIELD_MATRIX_LAN) {
      return `${t($r('app.string.at_accounts_split_matrix'))}·${t($r('app.string.at_settings_lan'))}`;
    }
    if (field === ACC_FIELD_MATRIX_WAN) {
      return `${t($r('app.string.at_accounts_split_matrix'))}·${t($r('app.string.at_settings_wan'))}`;
    }
    return '';
  }

  // 地址校验错误码 → 内联文案（'' = 通过）
  private addProblemText(code: string): string {
    if (code === ACC_ERR_NO_ENTRY) {
      return t($r('app.string.at_accounts_addr_no_entry'));
    }
    if (code === ACC_ERR_NO_MATRIX) {
      return t($r('app.string.at_accounts_addr_no_matrix'));
    }
    const sep: number = code.indexOf('|');
    const field: string = sep >= 0 ? code.substring(0, sep) : '';
    const reason: string = sep >= 0 ? code.substring(sep + 1) : code;
    const why: string = slotErrTextOf(reason);
    const label: string = this.addFieldLabel(field);
    return label.length > 0 ? `${label}：${why}` : why;
  }

  // 单槽行内错误（仅点过提交后展示；URL 或鉴权错误都按槽挂在 AddrSlotView err 下）
  private addSlotErrText(idx: number): string {
    if (!this.addValidateShown || this.addBusy) {
      return '';
    }
    const unified: boolean = this.addFillMode === ACC_FILL_UNIFIED;
    const active: boolean = unified ? (idx === ADD_SLOT_ENTRY_LAN || idx === ADD_SLOT_ENTRY_WAN)
      : (idx >= ADD_SLOT_CTRL_LAN);
    if (!active) {
      return '';
    }
    const code: string = accountAddrSlotProblemOf(this.addAddrInput(), this.addFieldOfSlot(idx));
    if (code.length === 0) {
      return '';
    }
    const sep: number = code.indexOf('|');
    return slotErrTextOf(sep >= 0 ? code.substring(sep + 1) : code);
  }

  // URL 编辑：URL 变更 → 清该槽 stored/storedUser（已存凭据绑定原地址，不能错配到新地址）；
  // 清识别提示与顶部错误；凭据输入保留（用户显式输入可继续用）。
  // 识别回填触发的 TextInput onChange 回显（值与当前/刚回填值相同）按 no-op 处理——
  // 不清提示、不清 stored、不清顶部错误；提示在回填后设置并保持；用户手输仍清提示。
  private setAddSlotUrl(idx: number, v: string): void {
    const kind: string = addressChangeKind(this.addSlots[idx].url, v, this.detectAppliedValue);
    if (kind === ADDR_CHANGE_NONE) {
      return;
    }
    if (kind === ADDR_CHANGE_ECHO) {
      // 回填回显先于状态反映：只落值（回填自身不清提示/stored/顶部错误）
      this.detectAppliedValue = '';
      this.setAddSlotAt(idx, (s: FormSlot): void => {
        s.url = v;
      });
      return;
    }
    this.detectAppliedValue = '';
    this.setAddSlotAt(idx, (s: FormSlot): void => {
      if (s.url.trim() !== v.trim()) {
        s.stored = false;
        s.storedUser = '';
      }
      s.url = v;
    });
    this.addAddrHint = '';
    this.addDetectSlot = -1;
    this.addErr = '';
  }

  private setAddAuthField(idx: number, field: string, v: string): void {
    const cur: string = field === 'user' ? this.addSlots[idx].user : this.addSlots[idx].secret;
    if (v === cur) {
      // 程序化回填（stored 同步/回显）不标脏、不清顶部错误
      return;
    }
    this.setAddSlotAt(idx, (s: FormSlot): void => {
      if (field === 'user') {
        s.user = v;
      } else {
        s.secret = v;
      }
    });
    this.addErr = '';
  }

  private pickAddAuthType(idx: number, type: string): void {
    if (this.addSlots[idx].type === type) {
      // 重选同类型不清已填凭据、不清旧错
      return;
    }
    this.setAddSlotAt(idx, (s: FormSlot): void => {
      s.type = type;
      s.user = '';
      s.secret = '';
      s.stored = false;
      s.storedUser = '';
    });
    this.addErr = '';
  }

  // 切地址模式清旧校验/登录错误（如固定外网失败文案切自动后不再残留）；
  // 模式不改地址/鉴权，检测提示与行内校验（按当前输入实时派生）保持。
  private pickAddMode(mode: string): void {
    if (this.addBusy || this.addMode === mode) {
      return;
    }
    this.addMode = mode;
    this.addErr = '';
  }

  // 切地址填法（统一入口 ↔ 分地址）：清旧错误/旧校验展示/识别提示；不自动改地址值。
  private setAddFillMode(mode: string): void {
    const next: string = mode === ACC_FILL_SPLIT ? ACC_FILL_SPLIT : ACC_FILL_UNIFIED;
    if (this.addBusy || this.addFillMode === next) {
      return;
    }
    this.addFillMode = next;
    this.addAddrHint = '';
    this.addDetectSlot = -1;
    this.addValidateShown = false;
    this.addErr = '';
    this.detectAppliedValue = '';
  }

  // 账号/密码编辑清旧登录错误（如错密码/缺账号提示）
  private setAddUser(v: string): void {
    if (v === this.addUser) {
      return;
    }
    this.addUser = v;
    this.addErr = '';
  }

  private setAddPass(v: string): void {
    if (v === this.addPass) {
      return;
    }
    this.addPass = v;
    this.addErr = '';
  }

  // http(s) 自动识别（失焦）：无协议才探测；结果回填输入框 + 提示；迟到结果丢弃
  private async detectAddField(field: string, value: string): Promise<void> {
    if (this.addBusy) {
      return;
    }
    const raw: string = value.trim();
    if (raw.length === 0 || /^https?:\/\//i.test(raw)) {
      return;
    }
    await this.probeAddField(field, raw);
  }

  // 单个地址字段的识别探测（失焦/提交前共用；无 addBusy 门——提交前由 doAdd 统一管重入）
  private async probeAddField(field: string, raw: string): Promise<void> {
    const idx: number = this.addSlotIndex(field);
    const r: AddressDetectResult = await detectAddressInput(raw);
    if (idx < 0 || this.addFieldValue(field).trim() !== raw) {
      return;
    }
    // 识别（成功/失败）都是地址维度的新反馈 → 清掉顶部旧校验/登录错误；提示见下
    this.addErr = '';
    if (!r.ok) {
      this.addAddrHint = `${this.addFieldLabel(field)}：${slotErrTextOf(r.errorCode)}`;
      this.addDetectSlot = idx;
      return;
    }
    // 记下刚回填的 URL：其 onChange 回显不清提示（setAddSlotUrl 识别）
    this.detectAppliedValue = r.url;
    this.setAddFieldValue(field, r.url);
    this.addAddrHint = addrDetectHintText(r);
    this.addDetectSlot = idx;
  }

  // http(s) 自动识别（提交前）：当前填法下无协议的非空地址并行探测并回填；兜底提示保留。
  // 带协议/空/非法输入不探测（非法由地址校验给出明确错误）；各字段并行发起（多地址不累加时延）。
  private async detectAddAddresses(): Promise<void> {
    const fields: string[] = this.addFillMode === ACC_FILL_SPLIT
      ? [ACC_FIELD_CTRL_LAN, ACC_FIELD_CTRL_WAN, ACC_FIELD_MATRIX_LAN, ACC_FIELD_MATRIX_WAN]
      : [ACC_FIELD_ENTRY_LAN, ACC_FIELD_ENTRY_WAN];
    const tasks: Promise<void>[] = [];
    for (const f of fields) {
      const raw: string = this.addFieldValue(f).trim();
      if (raw.length === 0 || /^https?:\/\//i.test(raw)) {
        continue;
      }
      tasks.push(this.probeAddField(f, raw));
    }
    await Promise.all(tasks);
  }

  private resetAddAddrFields(): void {
    this.addSlots = initialAddSlots();
    this.addAddrHint = '';
    this.addDetectSlot = -1;
    this.addValidateShown = false;
    this.detectAppliedValue = '';
  }

  private async doAdd(): Promise<void> {
    if (this.anyBusy()) {
      return;
    }
    const user: string = this.addUser.trim();
    const pass: string = this.addPass;
    if (user.length === 0 || pass.length === 0) {
      this.addErr = t($r('app.string.at_settings_login_first'));
      return;
    }
    this.addErr = '';
    this.addBusy = true;
    try {
      // 1) http(s) 自动识别（提交前；无协议才探测）→ 回填 + 兜底提示
      await this.detectAddAddresses();
      // 2) 地址配置 + 每槽地址鉴权校验（至少一个有效地址；各自合法；错误内联诚实）
      const input: AccountAddressInput = this.addAddrInput();
      const problem: string = accountAddrProblemOf(input);
      if (problem.length > 0) {
        this.addValidateShown = true;
        this.addErr = this.addProblemText(problem);
        this.addBusy = false;
        return;
      }
      // 3) 登录 + 自动入库（完整地址配置 + 每地址认证 + addressMode）；固定模式不可达诚实报错不静默切换
      const res: AccountActionResult = await addAccount(input.entryUrlLan, user, pass, input);
      if (!res.ok) {
        this.addErr = res.error.length > 0 ? res.error : tf($r('app.string.at_accounts_switch_fail'), '');
        this.addBusy = false;
        return;
      }
      // 登录成功 + 自动入库 + 停在目标账号；清密码框
      this.addPass = '';
      this.addUser = '';
      this.addErr = '';
      this.resetAddAddrFields();
      this.addBusy = false;
      this.toast(t($r('app.string.at_settings_login_ok')));
      // 页语义：添加成功（addAccount 已登录 + 入库 + 切换到目标账号）→ 返回上一层
      popSelfOnBack(this.stack);
    } catch (e) {
      this.addBusy = false;
      this.addErr = errMsg(e as Error);
    }
  }

  // ── 配置备份域编排（导入导出属于本页；
  //    编排方法 + 窗口级对话框自「账号与服务器」页平移；SheetGate 日志标签改
  //    accountadd.* 以匹配本页路由）──

  // 本页动作（导出 / 导入）所用连接：未保存时兜底空配置（导出可导出当前空配置；
  // 与 AccountCenterPage.formConn 同口径）
  private formConn(): AtConnection {
    return this.conn !== null ? this.conn : emptyConnection();
  }

  // 三态读取：读失败 ≠ 从未保存。失败给页顶专卡（带重试 + 导入恢复入口）；
  // 从未保存（fresh）= conn 为 null，表单 / 备份分区用 emptyConnection 兜底。
  // 本页不持表单回填保护机制（rev / shouldApplyExternalConfig 属「账号与服务器」页
  // 地址表单语义）：外部 CONN_STORE_EVENT 只重读 conn/cfg，不覆盖本页表单输入。
  private async reloadConn(reset: boolean): Promise<void> {
    const ctx: common.UIAbilityContext = hostContext(this.getUIContext()) as common.UIAbilityContext;
    try {
      this.conn = await loadConnection(ctx);
      this.connReadErr = '';
    } catch (e) {
      this.conn = null;
      this.connReadErr = (e as Error).message ? (e as Error).message : String(e);
      this.cfg = null;
      return;
    }
    if (this.conn === null) {
      this.cfg = null;
      return;
    }
    // reset = 本页显式动作（重试 / 导入后）→ 必重读配置；首次进入 cfg 为 null 同读
    if (reset || this.cfg === null) {
      try {
        this.cfg = await fetchWorkbenchConfig(this.conn);
      } catch (e) {
        // 全量读取失败：保留旧 cfg（落盘状态行 / 横幅仍显最后一次成功态）；
        // 本页不渲染 cfgErr 占位卡（该语义属「账号与服务器」页段②）
      }
    }
  }

  // 打开导入配置对话框（窗口级；导入 = 官方恢复路径：本地路由先备份再整盘替换）。
  private openImportSheet(): void {
    void this.getUIContext().getPromptAction().openCustomDialog(moduleDialogOptions(
      this.importGate, this.pageW >= BP_LG, (): void => { this.importSheetBuilder(); }
    )).then((id: number): void => {
      this.importDialogId = id;
      SheetDiag.log('dlg-opened', `accountadd.import id=${id}`);
    }).catch((e: Error): void => {
      SheetDiag.log('dlg-error:' + e.message, 'accountadd.import');
    });
  }

  private closeImportDialog(): void {
    if (this.importDialogId >= 0) {
      void this.getUIContext().getPromptAction().closeCustomDialog(this.importDialogId);
      this.importDialogId = -1;
    }
  }

  // 导入成功（整盘替换）后：按磁盘态重载 + 把导入后配置回填本页添加表单
  //（「账号与服务器」页版 afterImportApplied = applyConfigToForm + backfillKey +
  // clearAddressFeedback（10 字段）属该页自有表单语义；本页表单字段 = 服务器地址双槽 /
  // 分地址槽 / 地址模式 / 每地址鉴权 / Matrix 账号密码 → applyImportedCfgToForm）
  // + 清本页反馈字段（门密码镜像已删，导入后无需刷门状态）。
  private async afterImportApplied(): Promise<void> {
    await this.reloadConn(true);
    if (this.cfg !== null) {
      this.applyImportedCfgToForm(this.cfg);
    }
    this.clearAddFeedback();
  }

  // 把导入后配置回填本页添加表单（整盘替换 → 表单同步磁盘态）：
  //   - 服务器地址双槽：entryUrl / entryUrlWan + entryAuthLan / entryAuthWan（统一入口形态）；
  //   - 分地址槽：Controller 内网/外网 + Matrix 内网/外网（四槽 + 每槽地址鉴权）；
  //   - 地址填法：内/外网入口任一非空 → 统一入口，否则分地址（与 settingsForm.formFillOfConfig 同判据）；
  //   - 地址模式 = cfg.addressMode（空值兜底 'auto'）；
  //   - Matrix 账号 = cfg.matrixUserId（磁盘态登录账号，非机密标识符）；密码永不落盘 →
  //     密码框恒空（用户添加时再输）。
  private applyImportedCfgToForm(c: AtWorkbenchConfig): void {
    const out: FormSlot[] = initialAddSlots();
    out[ADD_SLOT_ENTRY_LAN].url = c.entryUrl;
    fillAddSlotAuthDraft(out[ADD_SLOT_ENTRY_LAN], c.entryAuthLan);
    out[ADD_SLOT_ENTRY_WAN].url = c.entryUrlWan;
    fillAddSlotAuthDraft(out[ADD_SLOT_ENTRY_WAN], c.entryAuthWan);
    out[ADD_SLOT_CTRL_LAN].url = c.controllerLan;
    fillAddSlotAuthDraft(out[ADD_SLOT_CTRL_LAN], c.controllerAuth[0]);
    out[ADD_SLOT_CTRL_WAN].url = c.controllerWan;
    fillAddSlotAuthDraft(out[ADD_SLOT_CTRL_WAN], c.controllerAuth[1]);
    out[ADD_SLOT_MATRIX_LAN].url = c.matrixLan;
    fillAddSlotAuthDraft(out[ADD_SLOT_MATRIX_LAN], c.matrixAuth[0]);
    out[ADD_SLOT_MATRIX_WAN].url = c.matrixWan;
    fillAddSlotAuthDraft(out[ADD_SLOT_MATRIX_WAN], c.matrixAuth[1]);
    this.addSlots = out;
    this.addFillMode = (c.entryUrl.length > 0 || c.entryUrlWan.length > 0) ? ACC_FILL_UNIFIED : ACC_FILL_SPLIT;
    this.addMode = c.addressMode.length > 0 ? c.addressMode : 'auto';
    this.addUser = c.matrixUserId;
    this.addPass = '';
  }

  // 清本页反馈字段（导入前旧错/校验展示/识别提示已不对应回填后的值；
  // resetAddAddrFields 会重置槽值，不能用于此处）
  private clearAddFeedback(): void {
    this.addErr = '';
    this.addValidateShown = false;
    this.addAddrHint = '';
    this.addDetectSlot = -1;
    this.detectAppliedValue = '';
  }

  @Builder
  importSheetBuilder() {
    ImportDialog({
      connOf: (): AtConnection => this.formConn(),
      isDark: this.isDark,
      onClose: (): void => {
        this.closeImportDialog();
      },
      onImported: (): Promise<void> => this.afterImportApplied()
    })
  }

  @Builder
  customTitleBar() {
    // 背景与模糊交给平台（GRADIENT_BLUR 沉浸）；这里只接管标题文字（字色不显式指定：
    // ADAPTIVE 材质栏底在深色下压到接近页面底色，titleColorOn 按纯 accent 算的字色在
    // 标题实际位置对比度崩溃，平台自适应才对——根 tab 同款口径，见 Index.ets 注释），
    // 返回箭头由 HDS 托管；左留 80vp 让开平台返回键（右缘 72vp，留 8vp 间距）
    Row() {
      Text(t($r('app.string.at_accountadd_title')))
        .fontSize(20)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(56)
    .padding({ left: 80, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  addForm() {
    Column({ space: 8 }) {
      Text(t($r('app.string.at_accounts_add_hint')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .wordBreak(WordBreak.BREAK_ALL)
      // ── 地址填法：统一入口（内网入口 + 外网入口，默认）| 分地址（高级）──
      Row() {
        Text(t($r('app.string.at_accounts_addr_fill')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .margin({ right: 8 })
        Text(t($r('app.string.at_accounts_addr_unified')))
          .fontSize(UiTokens.fsCaption)
          .fontColor(this.addFillMode === ACC_FILL_UNIFIED ? Color.White : $r('app.color.text_secondary'))
          .backgroundColor(this.addFillMode === ACC_FILL_UNIFIED
            ? accentColor(this.isDark) : $r('app.color.card_bg'))
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .margin({ right: 6 })
          .onClick((): void => {
            this.setAddFillMode(ACC_FILL_UNIFIED);
          })
        Text(t($r('app.string.at_accounts_addr_split')))
          .fontSize(UiTokens.fsCaption)
          .fontColor(this.addFillMode === ACC_FILL_SPLIT ? Color.White : $r('app.color.text_secondary'))
          .backgroundColor(this.addFillMode === ACC_FILL_SPLIT
            ? accentColor(this.isDark) : $r('app.color.card_bg'))
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 10, right: 10, top: 5, bottom: 5 })
          .onClick((): void => {
            this.setAddFillMode(ACC_FILL_SPLIT);
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      if (this.addFillMode === ACC_FILL_UNIFIED) {
        // 统一入口：内网入口 + 外网入口（各带地址鉴权：服务自身认证 / Basic / API Key；
        // 至少一个入口非空；失焦/提交前 http(s) 自动识别）——复用 AddrSlotView（与设置页同一套
        // UI/校验/文案语义，不再重复造输入框）
        AddrSlotView({
          si: 0,
          label: t($r('app.string.at_settings_entry_lan')),
          labelWidth: 64,
          placeholder: t($r('app.string.at_settings_entry_lan_ph')),
          url: this.addSlots[ADD_SLOT_ENTRY_LAN].url,
          authType: this.addSlots[ADD_SLOT_ENTRY_LAN].type,
          user: this.addSlots[ADD_SLOT_ENTRY_LAN].user,
          secret: this.addSlots[ADD_SLOT_ENTRY_LAN].secret,
          stored: this.addSlots[ADD_SLOT_ENTRY_LAN].stored,
          err: this.addSlotErrText(ADD_SLOT_ENTRY_LAN),
          hint: this.addDetectSlot === ADD_SLOT_ENTRY_LAN ? this.addAddrHint : '',
          busy: this.addBusy,
          onUrl: (v: string): void => {
            this.setAddSlotUrl(ADD_SLOT_ENTRY_LAN, v);
          },
          onUrlBlur: (v: string): void => {
            void this.detectAddField(ACC_FIELD_ENTRY_LAN, v);
          },
          onUser: (v: string): void => {
            this.setAddAuthField(ADD_SLOT_ENTRY_LAN, 'user', v);
          },
          onSecret: (v: string): void => {
            this.setAddAuthField(ADD_SLOT_ENTRY_LAN, 'secret', v);
          },
          onTypePick: (type: string): void => {
            this.pickAddAuthType(ADD_SLOT_ENTRY_LAN, type);
          }
        })
        AddrSlotView({
          si: 1,
          label: t($r('app.string.at_settings_entry_wan')),
          labelWidth: 64,
          placeholder: t($r('app.string.at_settings_entry_wan_ph')),
          url: this.addSlots[ADD_SLOT_ENTRY_WAN].url,
          authType: this.addSlots[ADD_SLOT_ENTRY_WAN].type,
          user: this.addSlots[ADD_SLOT_ENTRY_WAN].user,
          secret: this.addSlots[ADD_SLOT_ENTRY_WAN].secret,
          stored: this.addSlots[ADD_SLOT_ENTRY_WAN].stored,
          err: this.addSlotErrText(ADD_SLOT_ENTRY_WAN),
          hint: this.addDetectSlot === ADD_SLOT_ENTRY_WAN ? this.addAddrHint : '',
          busy: this.addBusy,
          onUrl: (v: string): void => {
            this.setAddSlotUrl(ADD_SLOT_ENTRY_WAN, v);
          },
          onUrlBlur: (v: string): void => {
            void this.detectAddField(ACC_FIELD_ENTRY_WAN, v);
          },
          onUser: (v: string): void => {
            this.setAddAuthField(ADD_SLOT_ENTRY_WAN, 'user', v);
          },
          onSecret: (v: string): void => {
            this.setAddAuthField(ADD_SLOT_ENTRY_WAN, 'secret', v);
          },
          onTypePick: (type: string): void => {
            this.pickAddAuthType(ADD_SLOT_ENTRY_WAN, type);
          }
        })
      } else {
        // 分地址（高级）：Controller 内网/外网 + Matrix 内网/外网（[内网, 外网] 槽保序；每槽带地址鉴权）
        Text(t($r('app.string.at_accounts_split_controller')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
        AddrSlotView({
          si: 0,
          label: t($r('app.string.at_settings_lan')),
          labelWidth: 36,
          placeholder: t($r('app.string.at_settings_url_ph')),
          url: this.addSlots[ADD_SLOT_CTRL_LAN].url,
          authType: this.addSlots[ADD_SLOT_CTRL_LAN].type,
          user: this.addSlots[ADD_SLOT_CTRL_LAN].user,
          secret: this.addSlots[ADD_SLOT_CTRL_LAN].secret,
          stored: this.addSlots[ADD_SLOT_CTRL_LAN].stored,
          err: this.addSlotErrText(ADD_SLOT_CTRL_LAN),
          hint: this.addDetectSlot === ADD_SLOT_CTRL_LAN ? this.addAddrHint : '',
          busy: this.addBusy,
          onUrl: (v: string): void => {
            this.setAddSlotUrl(ADD_SLOT_CTRL_LAN, v);
          },
          onUrlBlur: (v: string): void => {
            void this.detectAddField(ACC_FIELD_CTRL_LAN, v);
          },
          onUser: (v: string): void => {
            this.setAddAuthField(ADD_SLOT_CTRL_LAN, 'user', v);
          },
          onSecret: (v: string): void => {
            this.setAddAuthField(ADD_SLOT_CTRL_LAN, 'secret', v);
          },
          onTypePick: (type: string): void => {
            this.pickAddAuthType(ADD_SLOT_CTRL_LAN, type);
          }
        })
        AddrSlotView({
          si: 1,
          label: t($r('app.string.at_settings_wan')),
          labelWidth: 36,
          placeholder: t($r('app.string.at_settings_url_ph')),
          url: this.addSlots[ADD_SLOT_CTRL_WAN].url,
          authType: this.addSlots[ADD_SLOT_CTRL_WAN].type,
          user: this.addSlots[ADD_SLOT_CTRL_WAN].user,
          secret: this.addSlots[ADD_SLOT_CTRL_WAN].secret,
          stored: this.addSlots[ADD_SLOT_CTRL_WAN].stored,
          err: this.addSlotErrText(ADD_SLOT_CTRL_WAN),
          hint: this.addDetectSlot === ADD_SLOT_CTRL_WAN ? this.addAddrHint : '',
          busy: this.addBusy,
          onUrl: (v: string): void => {
            this.setAddSlotUrl(ADD_SLOT_CTRL_WAN, v);
          },
          onUrlBlur: (v: string): void => {
            void this.detectAddField(ACC_FIELD_CTRL_WAN, v);
          },
          onUser: (v: string): void => {
            this.setAddAuthField(ADD_SLOT_CTRL_WAN, 'user', v);
          },
          onSecret: (v: string): void => {
            this.setAddAuthField(ADD_SLOT_CTRL_WAN, 'secret', v);
          },
          onTypePick: (type: string): void => {
            this.pickAddAuthType(ADD_SLOT_CTRL_WAN, type);
          }
        })
        Text(t($r('app.string.at_accounts_split_matrix')))
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.text_tertiary'))
          .width('100%')
        AddrSlotView({
          si: 0,
          label: t($r('app.string.at_settings_lan')),
          labelWidth: 36,
          placeholder: t($r('app.string.at_settings_url_ph')),
          url: this.addSlots[ADD_SLOT_MATRIX_LAN].url,
          authType: this.addSlots[ADD_SLOT_MATRIX_LAN].type,
          user: this.addSlots[ADD_SLOT_MATRIX_LAN].user,
          secret: this.addSlots[ADD_SLOT_MATRIX_LAN].secret,
          stored: this.addSlots[ADD_SLOT_MATRIX_LAN].stored,
          err: this.addSlotErrText(ADD_SLOT_MATRIX_LAN),
          hint: this.addDetectSlot === ADD_SLOT_MATRIX_LAN ? this.addAddrHint : '',
          busy: this.addBusy,
          onUrl: (v: string): void => {
            this.setAddSlotUrl(ADD_SLOT_MATRIX_LAN, v);
          },
          onUrlBlur: (v: string): void => {
            void this.detectAddField(ACC_FIELD_MATRIX_LAN, v);
          },
          onUser: (v: string): void => {
            this.setAddAuthField(ADD_SLOT_MATRIX_LAN, 'user', v);
          },
          onSecret: (v: string): void => {
            this.setAddAuthField(ADD_SLOT_MATRIX_LAN, 'secret', v);
          },
          onTypePick: (type: string): void => {
            this.pickAddAuthType(ADD_SLOT_MATRIX_LAN, type);
          }
        })
        AddrSlotView({
          si: 1,
          label: t($r('app.string.at_settings_wan')),
          labelWidth: 36,
          placeholder: t($r('app.string.at_settings_url_ph')),
          url: this.addSlots[ADD_SLOT_MATRIX_WAN].url,
          authType: this.addSlots[ADD_SLOT_MATRIX_WAN].type,
          user: this.addSlots[ADD_SLOT_MATRIX_WAN].user,
          secret: this.addSlots[ADD_SLOT_MATRIX_WAN].secret,
          stored: this.addSlots[ADD_SLOT_MATRIX_WAN].stored,
          err: this.addSlotErrText(ADD_SLOT_MATRIX_WAN),
          hint: this.addDetectSlot === ADD_SLOT_MATRIX_WAN ? this.addAddrHint : '',
          busy: this.addBusy,
          onUrl: (v: string): void => {
            this.setAddSlotUrl(ADD_SLOT_MATRIX_WAN, v);
          },
          onUrlBlur: (v: string): void => {
            void this.detectAddField(ACC_FIELD_MATRIX_WAN, v);
          },
          onUser: (v: string): void => {
            this.setAddAuthField(ADD_SLOT_MATRIX_WAN, 'user', v);
          },
          onSecret: (v: string): void => {
            this.setAddAuthField(ADD_SLOT_MATRIX_WAN, 'secret', v);
          },
          onTypePick: (type: string): void => {
            this.pickAddAuthType(ADD_SLOT_MATRIX_WAN, type);
          }
        })
      }
      // ── 地址模式：自动/固定内网/固定外网，登录与后续请求都按此模式选路 ──
      // 标签独占一行、chips 独立一行（窄屏/手机 3 个 chip + 标签同行会挤出弹窗宽度）
      Text(t($r('app.string.at_settings_addrmode_title')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
      Row() {
        Text(t($r('app.string.at_settings_addrmode_auto')))
          .fontSize(UiTokens.fsCaption)
          .fontColor(this.addMode === 'auto' ? Color.White : $r('app.color.text_secondary'))
          .backgroundColor(this.addMode === 'auto' ? accentColor(this.isDark) : $r('app.color.card_bg'))
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 8, right: 8, top: 5, bottom: 5 })
          .margin({ right: 6 })
          .onClick((): void => {
            this.pickAddMode('auto');
          })
        Text(t($r('app.string.at_settings_addrmode_lan')))
          .fontSize(UiTokens.fsCaption)
          .fontColor(this.addMode === 'lan' ? Color.White : $r('app.color.text_secondary'))
          .backgroundColor(this.addMode === 'lan' ? accentColor(this.isDark) : $r('app.color.card_bg'))
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 8, right: 8, top: 5, bottom: 5 })
          .margin({ right: 6 })
          .onClick((): void => {
            this.pickAddMode('lan');
          })
        Text(t($r('app.string.at_settings_addrmode_wan')))
          .fontSize(UiTokens.fsCaption)
          .fontColor(this.addMode === 'wan' ? Color.White : $r('app.color.text_secondary'))
          .backgroundColor(this.addMode === 'wan' ? accentColor(this.isDark) : $r('app.color.card_bg'))
          .borderRadius(UiTokens.chipRadius)
          .padding({ left: 8, right: 8, top: 5, bottom: 5 })
          .onClick((): void => {
            this.pickAddMode('wan');
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      Text(t($r('app.string.at_accounts_add_mode_hint')))
        .fontSize(UiTokens.fsCaption)
        .fontColor($r('app.color.text_tertiary'))
        .width('100%')
        .lineHeight(18)
        .wordBreak(WordBreak.BREAK_ALL)
      TextInput({ placeholder: t($r('app.string.at_settings_login_user_ph')), text: this.addUser })
        .type(InputType.Normal)
        .width('100%')
        .height(42)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.input_text'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(8)
        .padding({ left: 12, right: 12 })
        .onChange((v: string): void => {
          this.setAddUser(v);
        })
      TextInput({ placeholder: t($r('app.string.at_settings_login_pass_ph')), text: this.addPass })
        .type(InputType.Password)
        .width('100%')
        .height(42)
        .fontSize(UiTokens.fsSecondary)
        .fontColor($r('app.color.input_text'))
        .placeholderColor($r('app.color.placeholder'))
        .backgroundColor($r('app.color.card_bg'))
        .borderRadius(8)
        .padding({ left: 12, right: 12 })
        .onChange((v: string): void => {
          this.setAddPass(v);
        })
      if (this.addErr.length > 0) {
        Text(this.addErr)
          .fontSize(UiTokens.fsCaption)
          .fontColor($r('app.color.status_error'))
          .width('100%')
          .wordBreak(WordBreak.BREAK_ALL)
      }
      Row() {
        Column() {
          // 提交行双钮（保持分半布局）：同一长条按钮组件（neutral 取消 / primary 登录），42/10 + 按压反馈
          LongActionButton({
            label: t($r('app.string.common_cancel')),
            kind: 'neutral',
            isDark: this.isDark,
            inset: false,
            marginTop: 0,
            marginBottom: 0,
            busy: this.addBusy,
            onTap: (): void => {
              // 页语义：取消 = 直接返回上一层（原对话框版 closeAddForm 关表单态）
              popSelfOnBack(this.stack);
            }
          })
        }
        .layoutWeight(1)
        .margin({ right: 8 })
        Column() {
          LongActionButton({
            label: t($r('app.string.at_settings_login_btn')),
            isDark: this.isDark,
            inset: false,
            marginTop: 0,
            marginBottom: 0,
            busy: this.addBusy,
            onTap: (): void => {
              void this.doAdd();
            }
          })
        }
        .layoutWeight(1)
      }
      .width('100%')
      .margin({ top: 2 })
    }
    .width('100%')
    .padding(12)
    .backgroundColor($r('app.color.card_surface'))
    .borderRadius(12)
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    HdsNavDestination() {
      Row() {
        Column() {
          Scroll() {
            Column() {
              // 沉浸：内容从 y=0 起、滚到标题栏之下（平台 blur 罩住）；首占位 = 栏体 106
              Column()
                .width('100%')
                .height(UiTokens.secondaryTopInset)
              // 配置文件损坏态横幅（defaults-fallback / restored-from-backup；
              // 自「账号与服务器」页迁至本页顶部——备份相关的健康态属于本页域）
              if (this.cfg !== null && (this.cfg.healthState === 'defaults-fallback' ||
                this.cfg.healthState === 'restored-from-backup')) {
                SettingsHealthBanner({ healthState: this.cfg.healthState })
              }
              // 读失败专卡（三态之一：磁盘有值但读失败 ≠ 从未保存）：导入恢复入口在
              // 本页（导入是官方恢复路径；导入导出属于本页）——
              // 重试 reloadConn(true) / 导入 openImportSheet
              if (this.connReadErr.length > 0) {
                SettingsReadFailCard({
                  connReadErr: this.connReadErr,
                  isDark: this.isDark,
                  onRetry: (): void => {
                    this.reloadConn(true);
                  },
                  onImport: (): void => {
                    this.openImportSheet();
                  }
                })
              }
              // 导入入口置于添加表单之前（「从备份文件开始，或手动填写」
              // 替代通道；添加页只留导入——还没填无可导出）。导入弹窗宿主
              // 保持不动 = 本页壳 openImportSheet / importSheetBuilder（窗口级 ImportDialog）。
              // 导出域（导出配置含凭据 + 落盘状态 + 自持导出弹窗）归「账号与服务器」页
              // SettingsExportSection（保存钮之后渲染）。
              SettingsImportEntry({
                isDark: this.isDark,
                onOpenImport: (): void => {
                  this.openImportSheet();
                }
              })
              // 「添加账号与服务器」独立整页——原 AccountCenter 添加表单整段搬入
              // （@Builder 调用返回 void，不能链式挂属性 → 包一层 Column 承载 padding）
              Column() {
                this.addForm()
              }
              .width('100%')
              .padding({ left: UiTokens.pageHMargin, right: UiTokens.pageHMargin, top: 8 })
            }
            .width('100%')
            // 顶部不留白（106 占位是首项）；底部只留手势条 inset（二级页不用 bottomInset）
            .padding({ top: 0, bottom: UiTokens.secondaryEndInset })
          }
          .width('100%')
          .height('100%')
          .scrollBar(BarState.Auto)
          .align(Alignment.Top)
        }
        .width(wideClampW(this.pageW))
        .height('100%')
        .backgroundColor($r('app.color.page_bg'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor($r('app.color.page_bg'))
      .onAreaChange(this.onPageArea)
    }
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .customTransition((op: NavigationOperation, isEnter: boolean)
      : Array<NavDestinationTransition> | undefined => slideCoverTransition(op, isEnter,
        (v: string): void => { this.pageX = v; }))
    .translate({ x: this.pageX })
    .onBackPressed((): boolean => popSelfOnBack(this.stack))
    .titleBar({
      style: {
        // enableScrollEffect=false：只生效 originalStyle（滚动不插值变色）；GRADIENT_BLUR 直接生效模糊，
        // 内容滚过标题栏时被栏底模糊 + 主题色罩住（沉浸光感）
        scrollEffectOpts: {
          enableScrollEffect: false,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR
        },
        blurStrategy: BlurStrategy.ENABLE,
        originalStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            // 蒙层外扩必须落在生效态（enableScrollEffect=false → 只有 originalStyle 生效），
            // 否则平台默认外扩 32 会在栏底留中性灰带
            maskExtraHeight: 0.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        },
        systemMaterialEffect: {
          materialType: hdsMaterial.MaterialType.ADAPTIVE,
          materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
        },
        scrollEffectStyle: {
          backgroundStyle: {
            blurRadius: 12.0,
            backgroundColor: this.isDark ? this.theme.accentDark : this.theme.accent
          }
        },
      },
      content: {
        stackBuilder: (): void => {
          this.customTitleBar()
        }
      },
      avoidLayoutSafeArea: false,
      enableComponentSafeArea: false
    })
  }
}
